import HIDInput
import TarwinDeviceKit
import TarwinIPC
import XCTest

// DeviceKit.md section 13.2 item 4: precision touchpads, multi-touch screens
// with palm and contact data, pens with pressure, tilt, rotation and hover,
// and game controllers, one conformance test per kind. Each runs a device of
// that kind, described the way such hardware describes itself, through the
// driver and the Input ring, and reads what the input service would read.

private enum Usage {
  static let x = HIDUsage(page: 0x01, id: 0x30)
  static let y = HIDUsage(page: 0x01, id: 0x31)
  static let z = HIDUsage(page: 0x01, id: 0x32)
  static let rz = HIDUsage(page: 0x01, id: 0x35)
  static let hat = HIDUsage(page: 0x01, id: 0x39)
  static let brake = HIDUsage(page: 0x02, id: 0xc5)
  static let accelerator = HIDUsage(page: 0x02, id: 0xc4)
  static let finger = HIDUsage(page: 0x0d, id: 0x22)
  static let pressure = HIDUsage(page: 0x0d, id: 0x30)
  static let inRange = HIDUsage(page: 0x0d, id: 0x32)
  static let invert = HIDUsage(page: 0x0d, id: 0x3c)
  static let xTilt = HIDUsage(page: 0x0d, id: 0x3d)
  static let yTilt = HIDUsage(page: 0x0d, id: 0x3e)
  static let azimuth = HIDUsage(page: 0x0d, id: 0x3f)
  static let twist = HIDUsage(page: 0x0d, id: 0x41)
  static let tip = HIDUsage(page: 0x0d, id: 0x42)
  static let barrel = HIDUsage(page: 0x0d, id: 0x44)
  static let eraser = HIDUsage(page: 0x0d, id: 0x45)
  static let confidence = HIDUsage(page: 0x0d, id: 0x47)
  static let width = HIDUsage(page: 0x0d, id: 0x48)
  static let height = HIDUsage(page: 0x0d, id: 0x49)
  static let contactID = HIDUsage(page: 0x0d, id: 0x51)
  static let deviceIdentifier = HIDUsage(page: 0x0d, id: 0x53)
  static let contactCount = HIDUsage(page: 0x0d, id: 0x54)
  static let scanTime = HIDUsage(page: 0x0d, id: 0x56)
  static let manualTrigger = HIDUsage(page: 0x0e, id: 0x21)
  static let intensity = HIDUsage(page: 0x0e, id: 0x23)
  static let enableActuators = HIDUsage(page: 0x0f, id: 0x97)
  static let magnitude = HIDUsage(page: 0x0f, id: 0x70)
  static let duration = HIDUsage(page: 0x0f, id: 0x50)
  static func button(_ number: UInt16) -> HIDUsage { HIDUsage(page: 0x09, id: number) }
}

private enum Kinds {
  /// The mouse a touchpad or touch screen imitates until told otherwise.
  static let fallbackMouse: [UInt8] = [
    0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x85, 0x01, 0x09, 0x01, 0xa1, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x02, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x02, 0x81, 0x02,
    0x95, 0x06, 0x81, 0x03,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x02, 0x81, 0x06,
    0xc0, 0xc0,
  ]

  /// One touchpad contact, five bytes: confidence, tip, a two-bit contact
  /// identifier, then X (0...1279) and Y (0...767) in hundredths of an inch.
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

  /// A precision touchpad: the fallback mouse (report 1), the touchpad
  /// (report 4: two contacts, scan time, contact count, the button), its
  /// contact-count and certification features (5, 6), and the configuration
  /// collection with Input Mode (3) and selective reporting (7).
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

  /// One touch-screen contact, eleven bytes: tip and confidence, an
  /// eight-bit contact identifier, X and Y (0...4095), the contact's width
  /// and height, its pressure and its azimuth (0...359 degrees).
  static let screenFinger: [UInt8] = [
    0x05, 0x0d, 0x09, 0x22, 0xa1, 0x02,
    0x15, 0x00, 0x25, 0x01, 0x09, 0x42, 0x09, 0x47, 0x75, 0x01, 0x95, 0x02, 0x81, 0x02,
    0x95, 0x06, 0x81, 0x03,
    0x75, 0x08, 0x95, 0x01, 0x25, 0x7f, 0x09, 0x51, 0x81, 0x02,
    0x05, 0x01, 0x26, 0xff, 0x0f, 0x75, 0x10, 0x09, 0x30, 0x09, 0x31, 0x95, 0x02, 0x81, 0x02,
    0x05, 0x0d, 0x26, 0xff, 0x00, 0x75, 0x08, 0x09, 0x48, 0x09, 0x49, 0x09, 0x30, 0x95, 0x03,
    0x81, 0x02,
    0x26, 0x67, 0x01, 0x75, 0x10, 0x95, 0x01, 0x09, 0x3f, 0x81, 0x02,
    0xc0,
  ]

  /// A multi-touch screen: report 4 with two contacts, scan time and contact
  /// count; feature 2 with the contact count maximum; and a configuration
  /// collection whose feature 3 holds Input Mode next to a device identifier
  /// the driver must leave alone. A fallback mouse follows.
  static let touchScreen: [UInt8] =
    [0x05, 0x0d, 0x09, 0x04, 0xa1, 0x01, 0x85, 0x04]
    + screenFinger + screenFinger
    + [
      0x05, 0x0d, 0x27, 0xff, 0xff, 0x00, 0x00, 0x75, 0x10, 0x95, 0x01, 0x09, 0x56, 0x81, 0x02,
      0x09, 0x54, 0x25, 0x7f, 0x75, 0x08, 0x81, 0x02,
      0x85, 0x02, 0x09, 0x55, 0x25, 0x0a, 0xb1, 0x02,
      0xc0,
      0x05, 0x0d, 0x09, 0x0e, 0xa1, 0x01, 0x85, 0x03, 0x09, 0x23, 0xa1, 0x02,
      0x09, 0x52, 0x09, 0x53, 0x15, 0x00, 0x25, 0x0a, 0x75, 0x08, 0x95, 0x02, 0xb1, 0x02,
      0xc0, 0xc0,
    ] + fallbackMouse

  /// A pen: tip, barrel, eraser, invert and in-range switches, X and Y,
  /// 12-bit pressure, signed tilts in degrees and twist; and an output
  /// report driving its haptic motor (manual trigger and intensity).
  static let pen: [UInt8] = [
    0x05, 0x0d, 0x09, 0x02, 0xa1, 0x01, 0x85, 0x01, 0x09, 0x20, 0xa1, 0x00,
    0x09, 0x42, 0x09, 0x44, 0x09, 0x45, 0x09, 0x3c, 0x09, 0x32,
    0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x05, 0x81, 0x02, 0x95, 0x03, 0x81, 0x03,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x26, 0xff, 0x7f, 0x75, 0x10, 0x95, 0x02, 0x81, 0x02,
    0x05, 0x0d, 0x09, 0x30, 0x26, 0xff, 0x0f, 0x95, 0x01, 0x81, 0x02,
    0x09, 0x3d, 0x09, 0x3e, 0x15, 0xa6, 0x25, 0x5a, 0x75, 0x08, 0x95, 0x02, 0x81, 0x02,
    0x09, 0x41, 0x15, 0x00, 0x26, 0x67, 0x01, 0x75, 0x10, 0x95, 0x01, 0x81, 0x02,
    0xc0,
    0x05, 0x0e, 0x09, 0x01, 0xa1, 0x02, 0x85, 0x02,
    0x09, 0x21, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08, 0x95, 0x01, 0x91, 0x02,
    0x09, 0x23, 0x25, 0x64, 0x91, 0x02,
    0xc0, 0xc0,
  ]

  /// A game controller: two sticks, two 10-bit triggers, a hat switch with a
  /// null state, twelve buttons; a rumble output report (2: which actuators,
  /// four magnitudes, a duration) and a vendor report (3) of eight bytes for
  /// trigger effects.
  static let gameController: [UInt8] = [
    0x05, 0x01, 0x09, 0x05, 0xa1, 0x01, 0x85, 0x01,
    0x09, 0x30, 0x09, 0x31, 0x09, 0x32, 0x09, 0x35,
    0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08, 0x95, 0x04, 0x81, 0x02,
    0x05, 0x02, 0x09, 0xc5, 0x09, 0xc4, 0x26, 0xff, 0x03, 0x75, 0x0a, 0x95, 0x02, 0x81, 0x02,
    0x75, 0x04, 0x95, 0x01, 0x81, 0x03,
    0x05, 0x01, 0x09, 0x39, 0x15, 0x01, 0x25, 0x08, 0x35, 0x00, 0x46, 0x3b, 0x01, 0x65, 0x14,
    0x75, 0x04, 0x95, 0x01, 0x81, 0x42,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x0c, 0x15, 0x00, 0x25, 0x01, 0x35, 0x00, 0x45, 0x00, 0x65, 0x00,
    0x75, 0x01, 0x95, 0x0c, 0x81, 0x02,
    0x05, 0x0f, 0x09, 0x21, 0xa1, 0x02, 0x85, 0x02,
    0x09, 0x97, 0x25, 0x01, 0x75, 0x04, 0x95, 0x01, 0x91, 0x02, 0x91, 0x03,
    0x09, 0x70, 0x25, 0x64, 0x75, 0x08, 0x95, 0x04, 0x91, 0x02,
    0x09, 0x50, 0x26, 0xff, 0x00, 0x95, 0x01, 0x91, 0x02,
    0xc0,
    0x06, 0x00, 0xff, 0x85, 0x03, 0x09, 0x01, 0x26, 0xff, 0x00, 0x75, 0x08, 0x95, 0x08, 0x91, 0x02,
    0xc0,
  ]
}

/// A device behind the transport boundary that holds feature reports and
/// records what the host sets.
private struct KindDevice: HIDTransport {
  var vendor: UInt16 = 0x0a5c
  var product: UInt16 = 0x0021
  var descriptor: [UInt8]
  var features: [UInt8: [UInt8]] = [:]
  var featuresAreWriteOnly = false
  var refusesFeatures = false
  var removedAfterDescriptor = false
  var set: [(kind: HIDReportKind, bytes: [UInt8])] = []

  var reportDescriptorLength: Int { descriptor.count }
  mutating func readReportDescriptor() -> Result<[UInt8], DriverError> { .success(descriptor) }
  mutating func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int)
    -> Result<[UInt8], DriverError>
  {
    if removedAfterDescriptor { return .failure(.deviceRemoved) }
    guard !featuresAreWriteOnly, kind == .feature, let bytes = features[reportID] else {
      return .failure(.hardware(4, "stall"))
    }
    return .success(bytes)
  }
  mutating func setReport(_ kind: HIDReportKind, reportID: UInt8, _ bytes: [UInt8])
    -> Result<Void, DriverError>
  {
    if removedAfterDescriptor { return .failure(.deviceRemoved) }
    if refusesFeatures, kind == .feature { return .failure(.hardware(4, "stall")) }
    set.append((kind, bytes))
    if kind == .feature { features[reportID] = bytes }
    return .success(())
  }
  mutating func setIdleIndefinite() -> Result<Void, DriverError> { .success(()) }
  mutating func selectReportProtocol() -> Result<Void, DriverError> { .success(()) }
}

/// The controls of one report as the input service reads them: values by
/// usage, kept apart per enclosing collection so each contact stays whole.
private struct Decoded {
  var top: [HIDUsage: Int64] = [:]
  /// One entry per collection named `usage`, in descriptor order.
  var groups: [[HIDUsage: Int64]] = []

  init(_ bytes: [UInt8], _ descriptor: HIDReportDescriptor, groupedBy usage: HIDUsage? = nil)
    throws
  {
    let report = try HIDReport(bytes, kind: .input, descriptor: descriptor)
    var order: [Int] = []
    var byCollection: [Int: [HIDUsage: Int64]] = [:]
    report.forEachControl(in: descriptor) { control, value, field in
      if let usage, descriptor.collections[field.collection].usage == usage {
        if byCollection[field.collection] == nil { order.append(field.collection) }
        byCollection[field.collection, default: [:]][control] = value
      } else {
        top[control] = value
      }
    }
    groups = order.map { byCollection[$0]! }
  }
}

final class KindTests: XCTestCase {
  /// Sends `reports` through the driver and returns what the input service
  /// takes off the ring.
  private func deliver(
    _ reports: [[UInt8]], through device: inout HIDInputDevice<KindDevice>, _ memory: RingMemory
  ) -> [InputEvent] {
    var consumer = memory.consumer()
    var reader = InputReportReader(stride: memory.stride)
    var events: [InputEvent] = []
    for (index, report) in reports.enumerated() {
      guard case .success = device.received(report, timestampNanoseconds: UInt64(1000 + index))
      else {
        XCTFail("report \(index) was refused")
        continue
      }
      var record = RingRecord()
      while case .transferred = consumer.pop(into: &record) {
        if let event = reader.accept(record) { events.append(event) }
      }
    }
    return events
  }

  private func word(_ value: Int) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8)] }

  // MARK: Precision touchpad

  func testAPrecisionTouchpadIsSwitchedToContactsAndReportsPalmsAndFingers() throws {
    let memory = RingMemory(stride: 64)
    var scripted = KindDevice(descriptor: Kinds.touchpad)
    scripted.features = [3: [3, 0], 7: [7, 0], 5: [5, 0x35]]
    var device = try HIDInputDevice(transport: scripted, writer: memory.writer())

    // It powered up as a mouse; the driver asked for contacts, with the
    // surface and the button both reporting.
    XCTAssertEqual(device.nativeMode, .selected)
    XCTAssertEqual(device.transport.features[3], [3, 3])
    XCTAssertEqual(device.transport.features[7], [7, 0b11])
    XCTAssertEqual(device.transport.features[5], [5, 0x35], "a feature it does not own was written")
    XCTAssertEqual(device.descriptor.kinds, [.mouse, .touchpad, .configuration])
    let properties = Dictionary(uniqueKeysWithValues: device.nodeProperties)
    XCTAssertEqual(properties["hid.usagePage"], .u64(0x0d))
    XCTAssertEqual(properties["hid.usage"], .u64(0x05), "named by the mouse it imitates")

    // A palm resting (contact 0, not confident) while a finger moves
    // (contact 1) and the pad is pressed.
    let palm: [UInt8] = [0b0000_0010] + word(100) + word(700)
    let finger: [UInt8] = [0b0000_0111] + word(1279) + word(5)
    let report: [UInt8] = [4] + palm + finger + word(4321) + [2, 1]
    // The finger lifts: its slot says so, the palm is still there.
    let lifted: [UInt8] = [4] + palm + [0b0000_0101] + word(1279) + word(5) + word(4400) + [2, 0]
    let events = deliver([report, lifted], through: &device, memory)
    XCTAssertEqual(events.map(\.report), [report, lifted])
    XCTAssertEqual(events.map(\.timestampNanoseconds), [1000, 1001])

    let first = try Decoded(events[0].report, device.descriptor, groupedBy: Usage.finger)
    XCTAssertEqual(first.groups.count, 2)
    XCTAssertEqual(first.groups[0][Usage.confidence], 0)
    XCTAssertEqual(first.groups[0][Usage.tip], 1)
    XCTAssertEqual(first.groups[0][Usage.contactID], 0)
    XCTAssertEqual(first.groups[0][Usage.x], 100)
    XCTAssertEqual(first.groups[0][Usage.y], 700)
    XCTAssertEqual(first.groups[1][Usage.confidence], 1)
    XCTAssertEqual(first.groups[1][Usage.contactID], 1)
    XCTAssertEqual(first.groups[1][Usage.x], 1279)
    XCTAssertEqual(first.groups[1][Usage.y], 5)
    XCTAssertEqual(first.top[Usage.scanTime], 4321)
    XCTAssertEqual(first.top[Usage.contactCount], 2)
    XCTAssertEqual(first.top[Usage.button(1)], 1)
    let second = try Decoded(events[1].report, device.descriptor, groupedBy: Usage.finger)
    XCTAssertEqual(second.groups[1][Usage.tip], 0)
    XCTAssertEqual(second.top[Usage.button(1)], 0)

    // A coordinate off the pad is no position at all.
    let beyond: [UInt8] = [4] + [0b0000_0011] + word(1280) + word(0) + finger + word(1) + [2, 0]
    let outside = try Decoded(beyond, device.descriptor, groupedBy: Usage.finger)
    XCTAssertNil(outside.groups[0][Usage.x])
    XCTAssertEqual(outside.groups[0][Usage.y], 0)

    // The input service narrows reporting to the buttons through the family.
    guard case .success = device.send([7, 0b10], kind: .feature) else {
      return XCTFail("selective reporting was refused")
    }
    XCTAssertEqual(device.transport.features[7], [7, 0b10])
    withExtendedLifetime(memory) {}
  }

  func testATouchpadThatWillNotLeaveMouseModeStillWorksAsTheMouse() throws {
    let memory = RingMemory(stride: 64)
    var scripted = KindDevice(descriptor: Kinds.touchpad)
    scripted.refusesFeatures = true
    var device = try HIDInputDevice(transport: scripted, writer: memory.writer())
    XCTAssertEqual(device.nativeMode, .refused)
    let motion: [UInt8] = [1, 0b01, 0x05, 0xfb]
    XCTAssertEqual(deliver([motion], through: &device, memory).map(\.report), [motion])

    // A device whose features cannot be read is configured from zeroes.
    var writeOnly = KindDevice(descriptor: Kinds.touchpad)
    writeOnly.featuresAreWriteOnly = true
    let other = RingMemory(stride: 64)
    let second = try HIDInputDevice(transport: writeOnly, writer: other.writer())
    XCTAssertEqual(second.nativeMode, .selected)
    XCTAssertEqual(second.transport.features[3], [3, 3])
    XCTAssertEqual(second.transport.features[7], [7, 0b11])

    // One unplugged while being configured is not published.
    var gone = KindDevice(descriptor: Kinds.touchpad)
    gone.removedAfterDescriptor = true
    let third = RingMemory(stride: 64)
    do {
      _ = try HIDInputDevice(transport: gone, writer: third.writer())
      XCTFail("a device that left was published")
    } catch {
      XCTAssertEqual(error, .deviceRemoved)
    }
    withExtendedLifetime(third) {}
    withExtendedLifetime(memory) {}
    withExtendedLifetime(other) {}
  }

  func testATouchpadThatLostItsSettingsIsSwitchedAgain() throws {
    let memory = RingMemory(stride: 64)
    var scripted = KindDevice(descriptor: Kinds.touchpad)
    scripted.features = [3: [3, 0], 7: [7, 0]]
    var device = try HIDInputDevice(transport: scripted, writer: memory.writer())
    // The input service had narrowed reporting; then the pad lost power.
    guard case .success = device.send([7, 0b01], kind: .feature) else { return XCTFail() }
    guard case .success = device.send([3, 0], kind: .feature) else { return XCTFail() }
    guard case .success = device.selectNativeMode() else { return XCTFail() }
    XCTAssertEqual(device.transport.features[3], [3, 3])
    XCTAssertEqual(device.nativeMode, .selected)
    withExtendedLifetime(memory) {}
  }

  /// The benchmark of mode selection: what it costs, and that it costs the
  /// same however often the device has been configured before.
  func testModeSelectionCostStaysFlat() throws {
    let memory = RingMemory(stride: 64)
    var scripted = KindDevice(descriptor: Kinds.touchpad)
    scripted.features = [3: [3, 0], 7: [7, 0]]
    var device = try HIDInputDevice(transport: scripted, writer: memory.writer())
    func run(_ count: Int) -> Double {
      let elapsed = ContinuousClock().measure {
        for _ in 0..<count {
          _ = device.selectNativeMode()
        }
      }
      return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
    }
    _ = run(200)
    let early = run(2_000)
    _ = run(20_000)
    let late = run(2_000)
    print("mode selection: \(Int(late / 2_000 * 1e9)) ns per device (two feature reports)")
    XCTAssertLessThan(late, early * 3 + 0.05, "selecting the mode grew with history")
    XCTAssertEqual(device.nativeMode, .selected)
    withExtendedLifetime(memory) {}
  }

  // MARK: Multi-touch screen

  func testAMultiTouchScreenReportsEveryContactWithItsShapeAndPressure() throws {
    let memory = RingMemory(stride: 64)
    var scripted = KindDevice(descriptor: Kinds.touchScreen)
    scripted.features = [3: [3, 0, 7], 2: [2, 10]]
    var device = try HIDInputDevice(transport: scripted, writer: memory.writer())
    XCTAssertEqual(device.nativeMode, .selected)
    XCTAssertEqual(
      device.transport.features[3], [3, 2, 7], "the device identifier beside the mode changed")
    XCTAssertEqual(device.descriptor.kinds, [.touchScreen, .configuration, .mouse])
    let properties = Dictionary(uniqueKeysWithValues: device.nodeProperties)
    XCTAssertEqual(properties["hid.usage"], .u64(0x04))
    XCTAssertEqual(try device.read(.feature, reportID: 2).get(), [2, 10])

    func contact(
      tip: Bool, confident: Bool, id: UInt8, x: Int, y: Int, width: UInt8, height: UInt8,
      pressure: UInt8, azimuth: Int
    ) -> [UInt8] {
      [(tip ? 1 : 0) | (confident ? 2 : 0), id] + word(x) + word(y) + [width, height, pressure]
        + word(azimuth)
    }
    let thumb = contact(
      tip: true, confident: true, id: 17, x: 4095, y: 0, width: 40, height: 61, pressure: 200,
      azimuth: 359)
    let palm = contact(
      tip: true, confident: false, id: 18, x: 2000, y: 3000, width: 255, height: 250, pressure: 90,
      azimuth: 45)
    let report: [UInt8] = [4] + thumb + palm + word(65535) + [2]
    let events = deliver([report], through: &device, memory)
    XCTAssertEqual(events.map(\.report), [report])
    let decoded = try Decoded(report, device.descriptor, groupedBy: Usage.finger)
    XCTAssertEqual(decoded.groups.count, 2)
    XCTAssertEqual(decoded.groups[0][Usage.contactID], 17)
    XCTAssertEqual(decoded.groups[0][Usage.x], 4095)
    XCTAssertEqual(decoded.groups[0][Usage.y], 0)
    XCTAssertEqual(decoded.groups[0][Usage.width], 40)
    XCTAssertEqual(decoded.groups[0][Usage.height], 61)
    XCTAssertEqual(decoded.groups[0][Usage.pressure], 200)
    XCTAssertEqual(decoded.groups[0][Usage.azimuth], 359)
    XCTAssertEqual(decoded.groups[0][Usage.confidence], 1)
    XCTAssertEqual(decoded.groups[1][Usage.contactID], 18)
    XCTAssertEqual(decoded.groups[1][Usage.confidence], 0, "the palm was not marked")
    XCTAssertEqual(decoded.groups[1][Usage.width], 255)
    XCTAssertEqual(decoded.groups[1][Usage.x], 2000)
    XCTAssertEqual(decoded.top[Usage.scanTime], 65535)
    XCTAssertEqual(decoded.top[Usage.contactCount], 2)

    // A report cut short of its second contact never reaches the service.
    XCTAssertEqual(
      device.received(Array(report.prefix(14)), timestampNanoseconds: 5),
      .failure(.malformed(.truncated)))
    withExtendedLifetime(memory) {}
  }

  // MARK: Pen

  func testAPenReportsPressureTiltRotationAndHoverAndTakesHaptics() throws {
    let memory = RingMemory(stride: 64)
    var device = try HIDInputDevice(
      transport: KindDevice(descriptor: Kinds.pen), writer: memory.writer())
    XCTAssertEqual(device.nativeMode, .notNeeded)
    XCTAssertTrue(device.transport.set.isEmpty, "a pen was sent a mode it does not have")
    XCTAssertEqual(device.descriptor.kinds, [.pen])

    func pen(
      switches: UInt8, x: Int, y: Int, pressure: Int, xTilt: Int8, yTilt: Int8, twist: Int
    ) -> [UInt8] {
      [1, switches] + word(x) + word(y) + word(pressure)
        + [UInt8(bitPattern: xTilt), UInt8(bitPattern: yTilt)] + word(twist)
    }
    // Hovering (in range, not touching), then pressed hard and leaning, then
    // turned over to erase.
    let hover = pen(switches: 0b1_0000, x: 100, y: 200, pressure: 0, xTilt: 0, yTilt: 0, twist: 0)
    let drawing = pen(
      switches: 0b1_0011, x: 32767, y: 1, pressure: 4095, xTilt: -90, yTilt: 37, twist: 359)
    let erasing = pen(
      switches: 0b1_1100, x: 5, y: 6, pressure: 1024, xTilt: 90, yTilt: -1, twist: 180)
    let events = deliver([hover, drawing, erasing], through: &device, memory)
    XCTAssertEqual(events.map(\.report), [hover, drawing, erasing])

    let hovering = try Decoded(hover, device.descriptor)
    XCTAssertEqual(hovering.top[Usage.inRange], 1)
    XCTAssertEqual(hovering.top[Usage.tip], 0)
    XCTAssertEqual(hovering.top[Usage.pressure], 0)
    let down = try Decoded(drawing, device.descriptor)
    XCTAssertEqual(down.top[Usage.tip], 1)
    XCTAssertEqual(down.top[Usage.barrel], 1)
    XCTAssertEqual(down.top[Usage.x], 32767)
    XCTAssertEqual(down.top[Usage.pressure], 4095)
    XCTAssertEqual(down.top[Usage.xTilt], -90)
    XCTAssertEqual(down.top[Usage.yTilt], 37)
    XCTAssertEqual(down.top[Usage.twist], 359)
    let flipped = try Decoded(erasing, device.descriptor)
    XCTAssertEqual(flipped.top[Usage.eraser], 1)
    XCTAssertEqual(flipped.top[Usage.invert], 1)
    XCTAssertEqual(flipped.top[Usage.tip], 0)
    XCTAssertEqual(flipped.top[Usage.xTilt], 90)
    XCTAssertEqual(flipped.top[Usage.yTilt], -1)
    XCTAssertEqual(flipped.top[Usage.twist], 180)
    // A tilt the pen cannot have is the null state, not an angle.
    let impossible = pen(
      switches: 0b1_0001, x: 0, y: 0, pressure: 1, xTilt: 91, yTilt: -90, twist: 360)
    let null = try Decoded(impossible, device.descriptor)
    XCTAssertNil(null.top[Usage.xTilt])
    XCTAssertEqual(null.top[Usage.yTilt], -90)
    XCTAssertNil(null.top[Usage.twist])

    // Pen haptics: an output report built against the descriptor.
    var haptics = try XCTUnwrap(HIDReportBuilder(.output, reportID: 2, descriptor: device.descriptor))
    try haptics.set(Usage.manualTrigger, to: 4, descriptor: device.descriptor)
    try haptics.set(Usage.intensity, to: 100, descriptor: device.descriptor)
    XCTAssertThrowsError(try haptics.set(Usage.intensity, to: 101, descriptor: device.descriptor))
    guard case .success = device.send(haptics.bytes) else { return XCTFail("haptics were refused") }
    XCTAssertEqual(device.transport.set.map(\.bytes), [[2, 4, 100]])
    XCTAssertEqual(device.transport.set.first?.kind, .output)
    withExtendedLifetime(memory) {}
  }

  // MARK: Game controller

  func testAGameControllerReportsSticksTriggersHatAndButtonsAndTakesRumble() throws {
    let memory = RingMemory(stride: 64)
    var device = try HIDInputDevice(
      transport: KindDevice(descriptor: Kinds.gameController), writer: memory.writer())
    XCTAssertEqual(device.nativeMode, .notNeeded)
    XCTAssertEqual(device.descriptor.kinds, [.gameController])
    let properties = Dictionary(uniqueKeysWithValues: device.nodeProperties)
    XCTAssertEqual(properties["hid.usagePage"], .u64(1))
    XCTAssertEqual(properties["hid.usage"], .u64(5))

    func pad(sticks: [UInt8], brake: Int, accelerator: Int, hat: UInt8, buttons: Int) -> [UInt8] {
      let triggers = brake | accelerator << 10
      // Twenty trigger bits, four of padding, the hat's four, twelve buttons.
      let tail = UInt64(triggers) | UInt64(hat) << 24 | UInt64(buttons) << 28
      return [1] + sticks + (0..<5).map { UInt8(truncatingIfNeeded: tail >> (8 * UInt64($0))) }
    }
    let idle = pad(sticks: [128, 128, 128, 128], brake: 0, accelerator: 0, hat: 0, buttons: 0)
    let busy = pad(
      sticks: [0, 255, 7, 200], brake: 1023, accelerator: 513, hat: 3,
      buttons: 0b1000_0000_0101)
    let events = deliver([idle, busy], through: &device, memory)
    XCTAssertEqual(events.map(\.report), [idle, busy])

    let resting = try Decoded(idle, device.descriptor)
    XCTAssertNil(resting.top[Usage.hat], "a centred hat points nowhere")
    XCTAssertEqual(resting.top[Usage.x], 128)
    XCTAssertEqual(resting.top[Usage.brake], 0)
    XCTAssertEqual(resting.top[Usage.button(1)], 0)
    let playing = try Decoded(busy, device.descriptor)
    XCTAssertEqual(playing.top[Usage.x], 0)
    XCTAssertEqual(playing.top[Usage.y], 255)
    XCTAssertEqual(playing.top[Usage.z], 7)
    XCTAssertEqual(playing.top[Usage.rz], 200)
    XCTAssertEqual(playing.top[Usage.brake], 1023)
    XCTAssertEqual(playing.top[Usage.accelerator], 513)
    XCTAssertEqual(playing.top[Usage.hat], 3)
    XCTAssertEqual(
      (1...12).filter { playing.top[Usage.button($0)] == 1 }, [1, 3, 12])
    // The hat's direction in degrees comes from its physical range.
    let hat = try XCTUnwrap(
      device.descriptor.fields.first { $0.usage(ofElement: 0) == Usage.hat })
    XCTAssertEqual(hat.physicalMaximum, 315)
    XCTAssertTrue(hat.flags.contains(.nullState))

    // Rumble: both large motors at different strengths for a duration.
    var rumble = try XCTUnwrap(HIDReportBuilder(.output, reportID: 2, descriptor: device.descriptor))
    try rumble.set(Usage.enableActuators, to: 1, descriptor: device.descriptor)
    try rumble.set(Usage.magnitude, to: 80, descriptor: device.descriptor)
    try rumble.set(Usage.duration, to: 255, descriptor: device.descriptor)
    guard case .success = device.send(rumble.bytes) else { return XCTFail("rumble was refused") }
    // Trigger effects travel as the vendor's own report, whole or not at all.
    let effect: [UInt8] = [3, 0x21, 0xff, 0x04, 0x00, 0x10, 0x80, 0x00, 0x7f]
    guard case .success = device.send(effect) else { return XCTFail("the effect was refused") }
    guard case .failure(.invalidRequest) = device.send(Array(effect.dropLast())) else {
      return XCTFail("a short effect report reached the controller")
    }
    XCTAssertEqual(device.transport.set.map(\.bytes), [[2, 1, 80, 0, 0, 0, 255], effect])
    withExtendedLifetime(memory) {}
  }
}
