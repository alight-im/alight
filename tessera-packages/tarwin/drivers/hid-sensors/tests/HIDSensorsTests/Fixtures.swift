import HIDInput
import HIDSensors
import Synchronization
import TarwinDeviceKit
import TarwinIPC

/// Writes report descriptors item by item (HID 1.11 section 6.2.2).
struct DescriptorWriter {
  var bytes: [UInt8] = []

  private mutating func item(_ tag: UInt8, _ value: Int64, unsigned: Bool) {
    let size: Int
    if unsigned {
      size = value <= 0xff ? 1 : value <= 0xffff ? 2 : 4
    } else {
      size = (-128...127).contains(value) ? 1 : (-32768...32767).contains(value) ? 2 : 4
    }
    bytes.append(tag | (size == 4 ? 3 : UInt8(size)))
    for index in 0..<size { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * Int64(index)))) }
  }

  mutating func usagePage(_ page: Int64) { item(0x04, page, unsigned: true) }
  mutating func usage(_ id: Int64) { item(0x08, id, unsigned: true) }
  mutating func range(_ minimum: Int64, _ maximum: Int64) {
    item(0x14, minimum, unsigned: false)
    item(0x24, maximum, unsigned: minimum >= 0 && maximum > 0x7fff)
  }
  mutating func size(_ bits: Int64, count: Int64 = 1) {
    item(0x74, bits, unsigned: true)
    item(0x94, count, unsigned: true)
  }
  mutating func reportID(_ id: Int64) { item(0x84, id, unsigned: true) }
  mutating func unit(_ unit: Int64, exponent: Int64 = 0) {
    item(0x64, unit, unsigned: true)
    bytes += [0x55, UInt8(truncatingIfNeeded: exponent) & 0x0f]
  }
  mutating func input(_ flags: Int64 = 0x02) { item(0x80, flags, unsigned: true) }
  mutating func feature(_ flags: Int64 = 0x02) { item(0xb0, flags, unsigned: true) }
  mutating func collection(_ kind: Int64) { item(0xa0, kind, unsigned: true) }
  mutating func end() { bytes.append(0xc0) }

  /// An enumerated property the way the usage tables' examples write it: a
  /// one-byte array inside a logical collection that lists the selectors.
  mutating func selectors(_ property: Int64, _ listed: [Int64], input isInput: Bool = false) {
    usage(property)
    range(0, Int64(listed.count - 1))
    size(8)
    unit(0)
    collection(0x02)
    for selector in listed { usage(selector) }
    if isInput { input(0x00) } else { feature(0x00) }
    end()
  }
}

enum Fixtures {
  static let accelerometerReport: UInt8 = 1
  static let lightReport: UInt8 = 2
  static let orientationReport: UInt8 = 3

  /// A hub with three sensors.
  ///
  /// The accelerometer (report 1) has the full set of properties, written
  /// as named arrays. Feature body: reporting state, power state, report
  /// interval (32 bits, ms), minimum report interval (16, ms), report
  /// latency (32, ms), change sensitivity (16), range maximum and minimum
  /// (16, signed), resolution (16); readings in hundredths of a g. Input
  /// body: sensor state, X, Y, Z (16, signed), time stamp (32, ms).
  ///
  /// The light sensor (report 2) writes its reporting state the old way,
  /// as a plain number, and has no power state. Feature body: reporting
  /// state, report interval (16, ms). Input body: illuminance (16, tenths
  /// of a lux).
  ///
  /// The orientation sensor (report 3) has no properties. Input body: a
  /// quaternion, four signed 16-bit values in ten-thousandths.
  static func hub(accelerationUnit: Int64 = 0x1a, lastType: Int64 = 0x8a) -> [UInt8] {
    var d = DescriptorWriter()
    d.usagePage(0x20)
    d.usage(0x01)
    d.collection(0x01)

    d.reportID(Int64(accelerometerReport))
    d.usage(0x73)
    d.collection(0x00)
    d.selectors(0x316, [0x840, 0x841])
    d.selectors(0x319, [0x850, 0x851, 0x852, 0x853, 0x854, 0x855])
    d.usage(0x30e)
    d.range(0, 0x7fff_ffff)
    d.size(32)
    d.unit(0x19)
    d.feature()
    d.usage(0x304)
    d.range(0, 0xffff)
    d.size(16)
    d.feature()
    d.usage(0x31b)
    d.range(0, 0x7fff_ffff)
    d.size(32)
    d.feature()
    d.usage(0x1452)
    d.range(0, 0xffff)
    d.size(16)
    d.unit(accelerationUnit, exponent: -2)
    d.feature()
    d.usage(0x2452)
    d.range(-32767, 32767)
    d.feature()
    d.usage(0x3452)
    d.feature()
    d.usage(0x5452)
    d.range(0, 0xffff)
    d.feature()
    d.selectors(0x201, [0x800, 0x801, 0x802, 0x803, 0x804, 0x805, 0x806], input: true)
    d.usage(0x453)
    d.usage(0x454)
    d.usage(0x455)
    d.range(-32767, 32767)
    d.size(16, count: 3)
    d.unit(accelerationUnit, exponent: -2)
    d.input()
    d.usage(0x529)
    d.range(0, 0xffff_ffff)
    d.size(32)
    d.unit(0x19)
    d.input()
    d.end()

    d.reportID(Int64(lightReport))
    d.usage(0x41)
    d.collection(0x00)
    d.usage(0x316)
    d.range(0, 5)
    d.size(8)
    d.unit(0)
    d.feature()
    d.usage(0x30e)
    d.range(0, 0xffff)
    d.size(16)
    d.feature()
    d.usage(0x4d1)
    d.range(0, 0xffff)
    d.size(16)
    d.unit(0x0100_00e1, exponent: -1)
    d.input()
    d.end()

    d.reportID(Int64(orientationReport))
    d.usage(lastType)
    d.collection(0x00)
    d.usage(0x483)
    d.range(-10000, 10000)
    d.size(16, count: 4)
    d.unit(0, exponent: -4)
    d.input()
    d.end()

    d.end()
    return d.bytes
  }

  static func little(_ value: Int, bytes count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
  }

  /// An accelerometer input report: the readings in hundredths of a g.
  static func acceleration(
    _ x: Int, _ y: Int, _ z: Int, state: UInt8 = 1, milliseconds: Int = 0
  ) -> [UInt8] {
    [accelerometerReport, state] + little(x, bytes: 2) + little(y, bytes: 2) + little(z, bytes: 2)
      + little(milliseconds, bytes: 4)
  }

  static func illuminance(_ tenths: Int) -> [UInt8] { [lightReport] + little(tenths, bytes: 2) }
}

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
    features = [
      Fixtures.accelerometerReport:
        [Fixtures.accelerometerReport, 1, 1] + Fixtures.little(50, bytes: 4)
        + Fixtures.little(4, bytes: 2) + Fixtures.little(0, bytes: 4)
        + Fixtures.little(25, bytes: 2) + Fixtures.little(1600, bytes: 2)
        + Fixtures.little(-1600, bytes: 2) + Fixtures.little(1, bytes: 2),
      Fixtures.lightReport: [Fixtures.lightReport, 1] + Fixtures.little(1000, bytes: 2),
    ]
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
    var taken = bytes
    if reportID == Fixtures.accelerometerReport {
      var interval = 0
      for index in 0..<4 { interval |= Int(bytes[3 + index]) << (8 * index) }
      interval = max(4, (interval + intervalStep - 1) / intervalStep * intervalStep)
      taken.replaceSubrange(3..<7, with: Fixtures.little(interval, bytes: 4))
      // The batching limit: two seconds.
      var latency = 0
      for index in 0..<4 { latency |= Int(bytes[9 + index]) << (8 * index) }
      taken.replaceSubrange(9..<13, with: Fixtures.little(min(latency, 2000), bytes: 4))
    }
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
