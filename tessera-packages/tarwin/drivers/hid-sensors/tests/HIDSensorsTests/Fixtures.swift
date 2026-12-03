import HIDInput
import HIDSensors
import HIDSensorsSimulation
import Synchronization
import TarwinDeviceKit
import TarwinIPC

typealias Fixtures = SensorHubFixture
typealias DescriptorWriter = HIDDescriptorWriter

/// The hub behind the transport boundary: it holds each sensor's feature
/// report and, like a real sensor, takes a report interval only in steps.
struct SimulatedHub: HIDTransport {
  var vendor: UInt16 = 0x1234
  var product: UInt16 = 0x5678
  var descriptor: [UInt8]
  var declaredLength: Int?
  var removed = false
  /// The device stalls every Get_Report.
  var cannotBeRead = false
  var features: [UInt8: [UInt8]]
  /// The accelerometer's report interval is kept a multiple of this.
  var intervalStep = 4
  var writes = 0

  init(descriptor: [UInt8] = Fixtures.hub()) {
    self.descriptor = descriptor
    // The accelerometer as the firmware leaves it: reporting, at full
    // power, every 50 ms; shortest interval 4 ms, up to 2 s of batching, a
    // change of 0.25 g before a report, a range of ±16 g, a resolution of
    // one count.
    features = Fixtures.featureDefaults
  }

  var reportDescriptorLength: Int { declaredLength ?? descriptor.count }
  mutating func readReportDescriptor() -> Result<[UInt8], DriverError> {
    removed ? .failure(.deviceRemoved) : .success(descriptor)
  }
  mutating func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int)
    -> Result<[UInt8], DriverError>
  {
    if removed { return .failure(.deviceRemoved) }
    if cannotBeRead { return .failure(.hardware(4, "stall")) }
    guard kind == .feature, let report = features[reportID] else {
      return .failure(.hardware(4, "stall"))
    }
    return .success(Array(report.prefix(length)))
  }
  mutating func setReport(_ kind: HIDReportKind, reportID: UInt8, _ bytes: [UInt8])
    -> Result<Void, DriverError>
  {
    if removed { return .failure(.deviceRemoved) }
    guard kind == .feature, let held = features[reportID], held.count == bytes.count else {
      return .failure(.hardware(4, "stall"))
    }
    let taken = Fixtures.held(reportID: reportID, bytes, intervalStep: intervalStep)
    features[reportID] = taken
    writes += 1
    return .success(())
  }
  mutating func setIdleIndefinite() -> Result<Void, DriverError> { .success(()) }
  mutating func selectReportProtocol() -> Result<Void, DriverError> { .success(()) }

  // What the tests look at in the accelerometer's feature report.
  var reporting: UInt8 { features[Fixtures.accelerometerReport]![1] }
  var power: UInt8 { features[Fixtures.accelerometerReport]![2] }
  var intervalMilliseconds: Int {
    let report = features[Fixtures.accelerometerReport]!
    return (0..<4).reduce(0) { $0 | Int(report[3 + $1]) << (8 * $1) }
  }
  var sensitivity: Int {
    let report = features[Fixtures.accelerometerReport]!
    return Int(report[13]) | Int(report[14]) << 8
  }
  var lightReporting: UInt8 { features[Fixtures.lightReport]![1] }
}

/// Ring memory as two processes would share it.
final class RingMemory: @unchecked Sendable {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }

  init(count: UInt32 = 64) {
    let stride = 64
    let bytes = max(4096, Int(RingFormat.records) + 2 * Int(count) * stride)
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = .init(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
    cells[0].store(RingFormat.magic, ordering: .relaxed)
    cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(UInt32(stride), ordering: .relaxed)
  }
  deinit {
    cells.deinitialize()
    raw.deallocate()
  }

  func writer(hub: UInt16 = 0) -> SensorSampleWriter {
    SensorSampleWriter(
      ring: RingEndpoint(fresh: view, completion: false, producer: true)!, hub: hub)
  }
  func consumer() -> RingEndpoint {
    RingEndpoint(fresh: view, completion: false, producer: false)!
  }
}

struct Lehmer {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state >> 33
  }
  mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}
