import HIDInput
import HIDSensors
import HIDSensorsSimulation
import I2CBus
import I2CHID
import I2CHIDSimulation
import Synchronization
import TarwinDeviceKit
import TarwinIPC

enum Fixtures {
  /// HID 1.11 Appendix E.6: a keyboard without report IDs, eight bytes in
  /// and one byte of LEDs out.
  static let keyboard: [UInt8] = [
    0x05, 0x01, 0x09, 0x06, 0xa1, 0x01, 0x05, 0x07, 0x19, 0xe0, 0x29, 0xe7, 0x15, 0x00, 0x25,
    0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02, 0x95, 0x01, 0x75, 0x08, 0x81, 0x01, 0x95, 0x05,
    0x75, 0x01, 0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x91, 0x02, 0x95, 0x01, 0x75, 0x03, 0x91,
    0x01, 0x95, 0x06, 0x75, 0x08, 0x15, 0x00, 0x25, 0x65, 0x05, 0x07, 0x19, 0x00, 0x29, 0x65,
    0x81, 0x00, 0xc0,
  ]

  static let fallbackMouse: [UInt8] = [
    0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x85, 0x01, 0x09, 0x01, 0xa1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x02, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x02, 0x81, 0x02,
    0x95, 0x06, 0x81, 0x03,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x02, 0x81, 0x06,
    0xc0, 0xc0,
  ]

  static let padFinger: [UInt8] = [
    0x05, 0x0d, 0x09, 0x22, 0xa1, 0x02,
    0x15, 0x00, 0x25, 0x01, 0x09, 0x47, 0x09, 0x42, 0x95, 0x02, 0x75, 0x01, 0x81, 0x02,
    0x95, 0x01, 0x75, 0x02, 0x25, 0x02, 0x09, 0x51, 0x81, 0x02,
    0x75, 0x01, 0x95, 0x04, 0x81, 0x03,
    0x05, 0x01, 0x15, 0x00, 0x26, 0xff, 0x04, 0x75, 0x10, 0x55, 0x0e, 0x65, 0x13,
    0x09, 0x30, 0x35, 0x00, 0x46, 0x90, 0x01, 0x95, 0x01, 0x81, 0x02,
    0x46, 0x13, 0x01, 0x26, 0xff, 0x02, 0x09, 0x31, 0x81, 0x02,
    0xc0,
  ]

  /// A precision touchpad: the mouse it imitates (report 1, three bytes),
  /// the touchpad (report 4, fourteen bytes), contact-count and
  /// certification features (5, 6), and the configuration collection with
  /// Input Mode (feature 3) and selective reporting (feature 7).
  static let touchpad: [UInt8] =
    fallbackMouse
    + [0x05, 0x0d, 0x09, 0x05, 0xa1, 0x01, 0x85, 0x04]
    + padFinger + padFinger
    + [
      0x05, 0x0d, 0x55, 0x0c, 0x66, 0x01, 0x10, 0x47, 0xff, 0xff, 0x00, 0x00,
      0x27, 0xff, 0xff, 0x00, 0x00, 0x75, 0x10, 0x95, 0x01, 0x09, 0x56, 0x81, 0x02,
      0x09, 0x54, 0x25, 0x7f, 0x95, 0x01, 0x75, 0x08, 0x81, 0x02,
      0x05, 0x09, 0x09, 0x01, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02,
      0x95, 0x07, 0x81, 0x03,
      0x05, 0x0d, 0x85, 0x05, 0x09, 0x55, 0x09, 0x59, 0x75, 0x04, 0x95, 0x02, 0x25, 0x0f,
      0xb1, 0x02,
      0x06, 0x00, 0xff, 0x85, 0x06, 0x09, 0xc5, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08,
      0x96, 0x00, 0x01, 0xb1, 0x02,
      0xc0,
      0x05, 0x0d, 0x09, 0x0e, 0xa1, 0x01, 0x85, 0x03,
      0x09, 0x22, 0xa1, 0x02, 0x09, 0x52, 0x15, 0x00, 0x25, 0x0a, 0x75, 0x08, 0x95, 0x01,
      0xb1, 0x02, 0xc0,
      0x09, 0x22, 0xa1, 0x00, 0x85, 0x07, 0x09, 0x57, 0x09, 0x58, 0x75, 0x01, 0x95, 0x02,
      0x25, 0x01, 0xb1, 0x02, 0x95, 0x06, 0xb1, 0x03, 0xc0,
      0xc0,
    ]

  /// A vendor's device whose report IDs are all above 14: two bytes in
  /// (0x20), a three-byte feature (0x21) and two bytes out (0x22).
  static let vendor: [UInt8] = [
    0x06, 0x00, 0xff, 0x09, 0x01, 0xa1, 0x01,
    0x85, 0x20, 0x09, 0x02, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08, 0x95, 0x02, 0x81, 0x02,
    0x85, 0x21, 0x09, 0x03, 0x95, 0x03, 0xb1, 0x02,
    0x85, 0x22, 0x09, 0x04, 0x95, 0x02, 0x91, 0x02,
    0xc0,
  ]

  static func keyboardDevice(outputRegister: Bool = true) -> SimulatedI2CHIDConfiguration {
    var configuration = SimulatedI2CHIDConfiguration(
      reportDescriptor: keyboard, maxInputLength: 10, maxOutputLength: outputRegister ? 3 : 0)
    configuration.defaults = [
      SimulatedI2CHIDConfiguration.key(type: 1, reportID: 0): [UInt8](repeating: 0, count: 8)
    ]
    return configuration
  }

  static func touchpadDevice() -> SimulatedI2CHIDConfiguration {
    var configuration = SimulatedI2CHIDConfiguration(
      reportDescriptor: touchpad, maxInputLength: 17, usesReportIDs: true)
    configuration.defaults = [
      SimulatedI2CHIDConfiguration.key(type: 3, reportID: 3): [3, 0],
      SimulatedI2CHIDConfiguration.key(type: 3, reportID: 7): [7, 0],
      SimulatedI2CHIDConfiguration.key(type: 3, reportID: 5): [5, 0x52],
      SimulatedI2CHIDConfiguration.key(type: 3, reportID: 6): [6] + [UInt8](repeating: 0x5a, count: 256),
      SimulatedI2CHIDConfiguration.key(type: 1, reportID: 1): [1, 0, 0, 0],
      SimulatedI2CHIDConfiguration.key(type: 1, reportID: 4): [4] + [UInt8](repeating: 0, count: 14),
    ]
    return configuration
  }

  static func vendorDevice() -> SimulatedI2CHIDConfiguration {
    var configuration = SimulatedI2CHIDConfiguration(
      reportDescriptor: vendor, maxInputLength: 5, usesReportIDs: true)
    configuration.defaults = [
      SimulatedI2CHIDConfiguration.key(type: 3, reportID: 0x21): [0x21, 1, 2, 3],
      SimulatedI2CHIDConfiguration.key(type: 1, reportID: 0x20): [0x20, 7, 8],
    ]
    return configuration
  }

  /// A sensor hub: an accelerometer that can wake the system, a light
  /// sensor and an orientation sensor, as the firmware leaves them.
  static func sensorHubDevice() -> SimulatedI2CHIDConfiguration {
    var configuration = SimulatedI2CHIDConfiguration(
      reportDescriptor: SensorHubFixture.hub(wake: true), maxInputLength: 14, usesReportIDs: true)
    for (id, report) in SensorHubFixture.featureDefaults {
      configuration.defaults[SimulatedI2CHIDConfiguration.key(type: 3, reportID: id)] = report
    }
    return configuration
  }

  /// A touchpad report with one finger down at `x`, `y`.
  static func touch(x: UInt16, y: UInt16, scan: UInt16) -> [UInt8] {
    [4, 0x03, UInt8(x & 0xff), UInt8(x >> 8), UInt8(y & 0xff), UInt8(y >> 8)]
      + [0, 0, 0, 0, 0] + [UInt8(scan & 0xff), UInt8(scan >> 8), 1, 0]
  }
}

/// An Input ring and both of its ends.
final class RingMemory: @unchecked Sendable {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  let count: UInt32 = 64
  var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }

  init() {
    let bytes = Int(RingFormat.records) + 2 * Int(count) * 64
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = .init(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
    cells[0].store(RingFormat.magic, ordering: .relaxed)
    cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(64, ordering: .relaxed)
  }
  deinit {
    cells.deinitialize()
    raw.deallocate()
  }
  func writer(device: UInt16 = 0) -> InputReportWriter {
    InputReportWriter(
      ring: RingEndpoint(fresh: view, completion: false, producer: true)!, count: count,
      stride: 64, device: device)
  }
  func consumer() -> RingEndpoint { RingEndpoint(fresh: view, completion: false, producer: false)! }
  func sensorWriter() -> SensorSampleWriter {
    SensorSampleWriter(ring: RingEndpoint(fresh: view, completion: false, producer: true)!, hub: 0)
  }
}

/// What the input service sees of one device: its ring, read to the end.
final class Listener {
  let memory: RingMemory
  var consumer: RingEndpoint
  var reader = InputReportReader(stride: 64)
  init() {
    memory = RingMemory()
    consumer = memory.consumer()
  }
  func events() -> [InputEvent] {
    var seen: [InputEvent] = []
    var record = RingRecord()
    while case .transferred = consumer.pop(into: &record) {
      if let event = reader.accept(record) { seen.append(event) }
    }
    return seen
  }
}

/// The driver's wait for the reset to be over, against the model: time
/// passes a millisecond at a time until the device raises its line.
struct Wire: I2CHIDBringUp {
  let model: SimulatedI2CHIDDevice
  func awaitInterrupt(milliseconds: UInt32) -> Bool {
    var left = milliseconds
    while !model.interruptAsserted {
      guard left > 0 else { return false }
      model.advance(milliseconds: 1)
      left -= 1
    }
    return true
  }
  func interruptHandled() {}
  func nanoseconds() -> UInt64 { model.milliseconds * 1_000_000 }
}

/// A deterministic generator, so a failing case can be replayed.
struct Lehmer: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state >> 11 | state << 53
  }
}
