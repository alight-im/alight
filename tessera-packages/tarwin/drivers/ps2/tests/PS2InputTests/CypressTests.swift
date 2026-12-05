import HIDInput
import TarwinDeviceKit
import XCTest

@testable import PS2Input

/// A scripted 8042 with a Cypress touchpad on its auxiliary port. It
/// answers the four-nibble extension-command conversation at byte level,
/// so the controller test proves probe order, metrics use, absolute-mode
/// selection and resume redetection rather than restating them as constants.
private final class CypressChip: PS2PortBackend, PS2Delay, @unchecked Sendable {
  struct Queued {
    let byte: UInt8
    let auxiliary: Bool
  }

  var configuration: UInt8 = 0x45
  var queue: [Queued] = []
  private var pendingController: UInt8?
  private var routeAuxiliary = false
  private var expectArgument: UInt8?
  private var extensionNibbles: [UInt8] = []
  private(set) var commands: [UInt8] = []
  private(set) var extensionCommands: [UInt8] = []
  private(set) var absoluteModeSelections = 0
  private(set) var scanning = false

  let firmware: UInt8
  let metrics: Bool

  init(firmware: UInt8 = 8, metrics: Bool = true) {
    self.firmware = firmware
    self.metrics = metrics
  }

  func wait(microseconds: UInt64) {}

  func load8(port: UInt16) -> Result<UInt8, DriverError> {
    if port == 0x64 {
      guard let first = queue.first else { return .success(0x04) }
      return .success(0x05 | (first.auxiliary ? 0x20 : 0))
    }
    guard !queue.isEmpty else { return .success(0) }
    return .success(queue.removeFirst().byte)
  }

  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    if port == 0x64 {
      switch value {
      case 0x20: queue.append(Queued(byte: configuration, auxiliary: false))
      case 0x60, 0xd3: pendingController = value
      case 0xaa: queue.append(Queued(byte: 0x55, auxiliary: false))
      case 0xa8: configuration &= ~0x20
      case 0xa7: configuration |= 0x20
      case 0xab, 0xa9: queue.append(Queued(byte: 0, auxiliary: false))
      case 0xd4: routeAuxiliary = true
      default: break
      }
      return .success(())
    }
    if let pending = pendingController {
      pendingController = nil
      if pending == 0x60 { configuration = value }
      return .success(())
    }
    guard routeAuxiliary else { return .success(()) }
    routeAuxiliary = false
    touchpad(value)
    return .success(())
  }

  private func answer(_ bytes: [UInt8]) {
    queue += bytes.map { Queued(byte: $0, auxiliary: true) }
  }

  private func resetTouchpadState() {
    extensionNibbles = []
  }

  private func extensionAnswer(_ command: UInt8) -> [UInt8] {
    switch command {
    case 0x00:
      return [0x33, 0xcc, firmware | (metrics ? 0x80 : 0)]
    case 0x01:
      // X 1800, Y 1000, pressure 5 through 200, then the two bytes of
      // device-characteristic data the driver does not use.
      return [0x08, 0x07, 0xe8, 0x03, 5, 200, 0, 0]
    case 0x11:
      return [0x00, 0x00, 100]
    default:
      return [0x00, 0x00, 100]
    }
  }

  private func touchpad(_ value: UInt8) {
    commands.append(value)
    if let command = expectArgument {
      expectArgument = nil
      answer([0xfa])
      if command == 0xe8 {
        extensionNibbles.append(value & 3)
      }
      return
    }
    answer([0xfa])
    switch value {
    case 0xff:
      resetTouchpadState()
      scanning = false
      answer([0xaa, 0x00])
    case 0xf2:
      answer([0x00])
    case 0xe8:
      expectArgument = value
    case 0xe9:
      if extensionNibbles.count >= 4 {
        let nibbles = extensionNibbles.prefix(4)
        let command = nibbles[nibbles.startIndex]
          | nibbles[nibbles.index(nibbles.startIndex, offsetBy: 1)] << 2
          | nibbles[nibbles.index(nibbles.startIndex, offsetBy: 2)] << 4
          | nibbles[nibbles.index(nibbles.startIndex, offsetBy: 3)] << 6
        extensionNibbles.removeAll()
        extensionCommands.append(command)
        if command == 0x11 { absoluteModeSelections += 1 }
        answer(extensionAnswer(command))
      } else {
        answer([0x00, 0x00, 100])
      }
    case 0xe6, 0xf6:
      resetTouchpadState()
      scanning = false
    case 0xf4:
      scanning = true
    case 0xf5:
      scanning = false
    default:
      break
    }
  }
}

/// Cypress absolute packets and the precision-touchpad HID reports they
/// become. Packet bytes are assembled with the header count and split high
/// coordinate bits of the real format, so validation, variable packet
/// lengths, slot stability and release semantics are exercised.
final class CypressTests: XCTestCase {
  private func info() -> PS2CypressTouchpadInfo {
    PS2CypressTouchpadInfo(
      firmwareVersion: 8, metricsSupported: true, width: 97, height: 59,
      xMaximum: 1800, yMaximum: 1000, pressureMinimum: 5, pressureMaximum: 200,
      xResolution: 18, yResolution: 16)
  }

  private func one(
    x: Int, y: Int, pressure: Int, buttons: UInt8 = 0, tap: Bool = false
  ) -> [UInt8] {
    var header: UInt8 = 0x40 | buttons
    if tap { header |= 0x04 }
    return [
      header,
      UInt8((x >> 8 & 0x07) << 4 | (y >> 8 & 0x07)),
      UInt8(truncatingIfNeeded: x),
      UInt8(truncatingIfNeeded: y),
      UInt8(truncatingIfNeeded: pressure),
    ]
  }

  private func two(
    _ first: (x: Int, y: Int), _ second: (x: Int, y: Int), pressure: Int,
    buttons: UInt8 = 0
  ) -> [UInt8] {
    [
      0x80 | buttons,
      UInt8((first.x >> 8 & 0x07) << 4 | (first.y >> 8 & 0x07)),
      UInt8(truncatingIfNeeded: first.x),
      UInt8(truncatingIfNeeded: first.y),
      UInt8(truncatingIfNeeded: pressure),
      UInt8((second.x >> 8 & 0x0f) << 4 | (second.y >> 8 & 0x0f)),
      UInt8(truncatingIfNeeded: second.x),
      UInt8(truncatingIfNeeded: second.y),
    ]
  }

  private func feed(_ decoder: inout PS2CypressDecoder, _ bytes: [UInt8]) -> PS2DecoderEvent? {
    var event: PS2DecoderEvent?
    for byte in bytes { event = decoder.accept(byte) ?? event }
    return event
  }

  private func report(_ event: PS2DecoderEvent?) -> [UInt8] {
    guard case .report(let bytes)? = event else { return [] }
    return bytes
  }

  private func contact(_ report: [UInt8], _ slot: Int) -> ArraySlice<UInt8> {
    report[(1 + slot * PS2CypressFormat.contactBytes)..<(1 + (slot + 1) * PS2CypressFormat.contactBytes)]
  }

  func testTheControllerFindsTheTouchpadAndSelectsAbsoluteMode() throws {
    let chip = CypressChip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .cypressTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no Cypress touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.xMaximum, 1800)
    XCTAssertEqual(information.yMaximum, 1000)
    XCTAssertEqual(information.pressureMinimum, 5)
    XCTAssertEqual(information.pressureMaximum, 200)
    XCTAssertEqual(information.xResolution, 18)
    XCTAssertEqual(information.product, 0x4308)
    XCTAssertEqual(chip.absoluteModeSelections, 1)
    XCTAssertTrue(chip.scanning)
    XCTAssertEqual(controller.identities[.second], 0x4308)
  }

  func testFirmwareElevenDoesNotTrustItsMetricsAnswer() throws {
    let chip = CypressChip(firmware: 11)
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .cypressTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no Cypress touchpad: \(controller.devices)")
    }
    XCTAssertFalse(information.metricsSupported)
    XCTAssertEqual(information.xMaximum, 1600)
    XCTAssertEqual(information.yMaximum, 900)
    XCTAssertEqual(information.pressureMaximum, 255)
  }

  func testResumeRedetectsTheSameTouchpadAndSelectsAbsoluteModeAgain() throws {
    let chip = CypressChip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .cypressTouchpad(let before)? = controller.devices[.second] else {
      return XCTFail("no Cypress touchpad: \(controller.devices)")
    }
    try controller.suspend(wake: []).get()
    let selectionsBeforeSleep = chip.absoluteModeSelections
    let commandsBeforeSleep = chip.commands.count
    XCTAssertEqual(try controller.resume().get(), [])
    let resumedCommands = chip.commands.dropFirst(commandsBeforeSleep)
    guard let reset = resumedCommands.firstIndex(of: 0xff),
      let firstResolution = resumedCommands.firstIndex(of: 0xe8)
    else { return XCTFail("resume did not reset and redetect the touchpad") }
    XCTAssertLessThan(reset, firstResolution)
    XCTAssertEqual(controller.devices[.second], .cypressTouchpad(before))
    XCTAssertEqual(chip.absoluteModeSelections, selectionsBeforeSleep + 1)
    XCTAssertTrue(chip.scanning)
  }

  func testAOneContactPacketBecomesACheckedContact() throws {
    let information = info()
    var decoder = PS2CypressDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2CypressFormat.descriptor(information))
    XCTAssertEqual(layout.kinds, [.touchpad])

    let down = report(feed(&decoder, one(x: 1000, y: 800, pressure: 144, buttons: 1)))
    XCTAssertEqual(down.count, PS2CypressFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    let finger = Array(contact(down, 0))
    XCTAssertEqual(finger[0], 3)
    XCTAssertEqual(Int(finger[1]) | Int(finger[2]) << 8, 1000)
    XCTAssertEqual(Int(finger[3]) | Int(finger[4]) << 8, 800)
    XCTAssertEqual(finger[5], 144)
    XCTAssertEqual(down[13], 1)
    XCTAssertEqual(down[14], 1)
  }

  func testTwoContactPacketsUseBothSlotsAndTrackCrossingContacts() throws {
    var decoder = PS2CypressDecoder(info: info())
    let first = report(feed(&decoder, two((100, 100), (700, 100), pressure: 90)))
    XCTAssertEqual(Array(contact(first, 0))[1...2], [100, 0])
    XCTAssertEqual(Array(contact(first, 1))[1...2], [188, 2])
    XCTAssertEqual(first[13], 2)

    // The positions cross. Nearest-neighbour slot assignment keeps each
    // identity with the contact it was already tracking rather than with
    // the packet field it happened to arrive in.
    let crossed = report(feed(&decoder, two((680, 110), (120, 110), pressure: 91)))
    XCTAssertEqual(Array(contact(crossed, 0))[1...2], [120, 0])
    XCTAssertEqual(Array(contact(crossed, 1))[1...2], [168, 2])
    XCTAssertEqual(crossed[13], 2)
  }

  func testAZeroHeaderIsTheOneByteFingerLeavePacket() throws {
    var decoder = PS2CypressDecoder(info: info())
    _ = feed(&decoder, one(x: 1000, y: 800, pressure: 144, buttons: 1))
    let lifted = report(feed(&decoder, [0]))
    XCTAssertEqual(lifted.count, PS2CypressFormat.reportBytes(info()))
    XCTAssertEqual((contact(lifted, 0).first ?? 0) & 3, 0)
    XCTAssertEqual(lifted[13], 0)
    XCTAssertEqual(lifted[14], 0)
  }

  func testAHeaderWithTheForbiddenBitIsDroppedWhole() throws {
    var decoder = PS2CypressDecoder(info: info())
    XCTAssertNil(feed(&decoder, [0x48]))
    let good = report(feed(&decoder, one(x: 1001, y: 801, pressure: 50)))
    XCTAssertFalse(good.isEmpty)
    let finger = Array(contact(good, 0))
    XCTAssertEqual(Int(finger[1]) | Int(finger[2]) << 8, 1001)
  }

  func testAMultiFingerTapInAButtonZoneIsNotAWiredClick() throws {
    var decoder = PS2CypressDecoder(info: info())
    let tapOnly = report(feed(&decoder, one(x: 1000, y: 800, pressure: 144, tap: true)))
    XCTAssertEqual(tapOnly[14], 0)
    let tapped = report(feed(&decoder, one(x: 1000, y: 800, pressure: 144, buttons: 3, tap: true)))
    XCTAssertEqual(tapped[13], 1)
    XCTAssertEqual(tapped[14], 2)
  }

  func testResumeReportsEveryContactAndButtonUpOnce() throws {
    var decoder = PS2CypressDecoder(info: info())
    _ = feed(&decoder, two((100, 100), (700, 100), pressure: 90, buttons: 3))
    let lifted = report(decoder.releaseAll())
    XCTAssertFalse(lifted.isEmpty)
    XCTAssertEqual((contact(lifted, 0).first ?? 0) & 3, 0)
    XCTAssertEqual((contact(lifted, 1).first ?? 0) & 3, 0)
    XCTAssertEqual(lifted[13], 0)
    XCTAssertEqual(lifted[14], 0)
    XCTAssertNil(decoder.releaseAll())
  }
}
