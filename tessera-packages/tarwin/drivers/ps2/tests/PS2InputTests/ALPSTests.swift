import HIDInput
import TarwinDeviceKit
import XCTest

@testable import PS2Input

/// A scripted 8042 with an ALPS touchpad on its auxiliary port. It answers
/// the report and mode conversations at byte level, so the controller test
/// exercises the real probe order and mode knock rather than a description
/// of them.
private final class ALPSChip: PS2PortBackend, PS2Delay, @unchecked Sendable {
  struct Queued {
    let byte: UInt8
    let auxiliary: Bool
  }

  var configuration: UInt8 = 0x45
  var queue: [Queued] = []
  private var pendingController: UInt8?
  private var routeAuxiliary = false
  private var expectArgument: UInt8?
  private var resolutionZero = false
  private var reportCommand: UInt8?
  private var reportRepetitions = 0
  private var otpPollRepetitions = 0
  private var otpStreamRepetitions = 0
  private var disableRun = 0
  private var commandMode = false
  private var nibbles: [UInt8] = []
  private var currentAddress: UInt16 = 0
  private var registers: [UInt16: UInt8] = [:]
  private(set) var registerWrites: [(address: UInt16, value: UInt8)] = []
  private(set) var commands: [UInt8] = []
  private(set) var absoluteModeSelections = 0
  private(set) var scanning = false

  let e7: [UInt8]
  let ec: [UInt8]
  let version4: Bool
  let otp0: [UInt8]
  let otp1: [UInt8]

  init(
    e7: [UInt8] = [0x73, 0x02, 0x0a], ec: [UInt8] = [0x88, 0x07, 0x90],
    trackstick: Bool = false, version4: Bool = false,
    otp0: [UInt8] = [0, 0, 0], otp1: [UInt8] = [0, 0, 0]
  ) {
    self.e7 = e7
    self.ec = ec
    self.version4 = version4
    self.otp0 = otp0
    self.otp1 = otp1
    let stick: UInt8 = trackstick ? 0x80 : 0
    registers[0x0008] = stick
    registers[0xc2c8] = stick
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

  private func resetReports() {
    resolutionZero = false
    reportCommand = nil
    reportRepetitions = 0
  }

  private func resetOTPKnocks() {
    otpPollRepetitions = 0
    otpStreamRepetitions = 0
  }

  private func encodedNibble(_ command: UInt8, argument: UInt8? = nil) -> UInt8? {
    switch command {
    case 0xf0: return version4 ? nil : 0
    case 0xf4: return version4 ? 0 : nil
    case 0xf6: return 1
    case 0xe7: return 2
    case 0xf3:
      guard let argument else { return nil }
      let rates: [UInt8] = [0x0a, 0x14, 0x28, 0x3c, 0x50, 0x64, 0xc8]
      guard let index = rates.firstIndex(of: argument) else { return nil }
      return UInt8(index + 3)
    case 0xf2: return 0x0a
    case 0xe8:
      guard let argument, argument <= 3 else { return nil }
      return 0x0b + argument
    case 0xe6: return 0x0f
    default: return nil
    }
  }

  private func commandModeNibble(_ nibble: UInt8) {
    nibbles.append(nibble)
    if nibbles.count == 4 {
      currentAddress = nibbles.reduce(UInt16(0)) { $0 << 4 | UInt16($1) }
    } else if nibbles.count == 6 {
      let value = nibbles[4] << 4 | nibbles[5]
      registers[currentAddress] = value
      registerWrites.append((currentAddress, value))
      nibbles = []
    }
  }

  private func commandModeCommand(_ value: UInt8) {
    if value == (version4 ? 0xf5 : 0xec) {
      nibbles = []
      return
    }
    if value == 0xea {
      commandMode = false
      nibbles = []
      return
    }
    guard let nibble = encodedNibble(value) else { return }
    commandModeNibble(nibble)
  }

  private func touchpad(_ value: UInt8) {
    commands.append(value)
    if let command = expectArgument {
      expectArgument = nil
      answer([0xfa])
      if commandMode {
        if let nibble = encodedNibble(command, argument: value) { commandModeNibble(nibble) }
      } else if command == 0xe8 {
        resolutionZero = value == 0
      }
      return
    }
    answer([0xfa])
    if commandMode {
      if value == 0xe9 {
        if e7 == [0x73, 0x03, 0x50], ec[0] == 0x73 {
          // Dolphin's geometry query: twenty-three X electrodes and
          // twelve Y electrodes after the fixed offsets are added.
          answer([0x00, 0x00, 0xbf])
        } else {
          let high = UInt8(truncatingIfNeeded: currentAddress >> 8)
          let low = UInt8(truncatingIfNeeded: currentAddress)
          answer([high, low, registers[currentAddress] ?? 0])
        }
      } else {
        commandModeCommand(value)
      }
      if value == 0xe8 || value == 0xf3 { expectArgument = value }
      if value == 0xf2 { answer([0x00]) }
      return
    }
    switch value {
    case 0xff:
      resetReports()
      resetOTPKnocks()
      disableRun = 0
      scanning = false
      commandMode = false
      answer([0xaa, 0x00])
    case 0xf2:
      answer([0x00])
    case 0xe8, 0xf3:
      expectArgument = value
    case 0xf0:
      otpPollRepetitions += 1
      otpStreamRepetitions = 0
    case 0xe6, 0xe7, 0xec:
      resetOTPKnocks()
      if reportCommand == value {
        reportRepetitions += 1
      } else {
        reportCommand = value
        reportRepetitions = 1
      }
      disableRun = 0
    case 0xe9:
      if otpPollRepetitions >= 2 {
        answer(otp1)
      } else if otpStreamRepetitions >= 2 {
        answer(otp0)
      } else if reportRepetitions >= 3, let command = reportCommand {
        switch command {
        case 0xe6: answer([0x00, 0x00, 100])
        case 0xe7: answer(e7)
        default:
          answer(ec)
          commandMode = true
          nibbles = []
        }
      } else {
        answer([0x00, 0x00, 100])
      }
      resetReports()
      resetOTPKnocks()
    case 0xea:
      commandMode = false
      otpStreamRepetitions += 1
      otpPollRepetitions = 0
    case 0xf5:
      resetOTPKnocks()
      disableRun += 1
      scanning = false
    case 0xf4:
      resetOTPKnocks()
      if disableRun >= 4 { absoluteModeSelections += 1 }
      disableRun = 0
      scanning = true
    case 0xf6:
      resetReports()
      resetOTPKnocks()
      disableRun = 0
      scanning = false
    default:
      if value != 0xf0 { disableRun = 0 }
    }
  }
}

/// ALPS version 1 and 2 absolute packets and the precision-touchpad HID
/// reports they become.
final class ALPSTests: XCTestCase {
  private func info(version: Int = 2, hasWheel: Bool = false) -> PS2ALPSTouchpadInfo {
    PS2ALPSTouchpadInfo(
      protocolVersion: version, deviceID: 0x73020a, firmwareVersion: 0x880790,
      byte0: version == 1 ? 0x88 : 0xf8, mask0: 0xf8, hasWheel: hasWheel)
  }

  private func packetV2(
    x: Int, y: Int, z: Int, buttons: UInt8 = 0, gesture: Bool = false,
    finger: Bool = false, first: UInt8 = 0xf8
  ) -> [UInt8] {
    [
      first,
      UInt8(truncatingIfNeeded: x & 0x7f),
      UInt8((x >> 7 & 0x0f) << 3) | (finger ? 2 : 0) | (gesture ? 1 : 0),
      0x08 | UInt8((y >> 7 & 0x07) << 4) | buttons,
      UInt8(truncatingIfNeeded: y & 0x7f),
      UInt8(truncatingIfNeeded: z),
    ]
  }

  private func packetV1(x: Int, y: Int, z: Int, buttons: UInt8 = 0) -> [UInt8] {
    [
      0x88 | UInt8((x >> 7) & 0x07),
      UInt8(truncatingIfNeeded: x & 0x7f),
      UInt8((buttons & 1) << 4) | UInt8((buttons & 2) << 2),
      UInt8((y >> 7) & 0x07),
      UInt8(truncatingIfNeeded: y & 0x7f),
      UInt8(truncatingIfNeeded: z),
    ]
  }

  private func packetV6(x: Int, y: Int, z: Int, buttons: UInt8 = 0) -> [UInt8] {
    [
      0xff,
      UInt8(truncatingIfNeeded: x & 0x7f),
      UInt8(truncatingIfNeeded: y & 0x7f),
      UInt8((x >> 4) & 0x78) | buttons,
      UInt8((y >> 4) & 0x78),
      UInt8(truncatingIfNeeded: z),
    ]
  }

  private func infoV3(rushmore: Bool = false, hasDualPoint: Bool = false) -> PS2ALPSTouchpadInfo {
    PS2ALPSTouchpadInfo(
      protocolVersion: 3, deviceID: 0x730264, firmwareVersion: rushmore ? 0x880800 : 0x880790,
      byte0: 0x8f, mask0: 0x8f, hasDualPoint: hasDualPoint,
      xMaximum: 2000, yMaximum: 1400, usesRushmore: rushmore,
      xBitmapBits: rushmore ? 16 : 15, yBitmapBits: rushmore ? 12 : 11)
  }

  private func packetV3Position(
    x: Int, y: Int, z: Int, buttons: UInt8 = 0, firstMultiPacket: Bool = false
  ) -> [UInt8] {
    [
      0x8f | UInt8((x & 0x03) << 4),
      UInt8((x >> 4) & 0x7f),
      UInt8((y >> 4) & 0x7f),
      0x08 | buttons,
      UInt8(y & 0x0f) | UInt8((x >> 2 & 0x03) << 4) | (firstMultiPacket ? 0x40 : 0),
      UInt8(truncatingIfNeeded: z),
    ]
  }

  private func packetV3Bitmap(xMap: Int, yMap: Int, fingers: Int) -> [UInt8] {
    [
      0xcf | UInt8((xMap & 0x03) << 4),
      UInt8((xMap >> 2) & 0x7f),
      UInt8((yMap >> 1) & 0x7f),
      0x0f | UInt8((yMap >> 8 & 0x07) << 4),
      UInt8((xMap >> 9 & 0x3f) << 1) | UInt8(yMap & 0x01),
      0x40 | UInt8(fingers - 1),
    ]
  }

  private func infoV4() -> PS2ALPSTouchpadInfo {
    PS2ALPSTouchpadInfo(
      protocolVersion: 4, deviceID: 0x730264, firmwareVersion: 0x88078a,
      byte0: 0x8f, mask0: 0x8f, xMaximum: 2000, yMaximum: 1400,
      xBitmapBits: 15, yBitmapBits: 11)
  }

  /// One compressed eight-byte version 4 packet. `fragment` is the packet's
  /// index in the three-packet bitmap cycle; the first carries the sync bit.
  private func packetV4(
    x: Int, y: Int, z: Int, buttons: UInt8 = 0, xMap: Int = 0, yMap: Int = 0,
    fragment: Int = 0
  ) -> [UInt8] {
    let bitmap = [
      UInt8((xMap >> 2) & 0x3f),
      UInt8((xMap & 0x03) << 5) | UInt8(yMap & 0x1f),
      UInt8((xMap >> 10) & 0x1f),
      UInt8((xMap >> 8 & 0x03) << 5) | UInt8((yMap >> 5) & 0x1f),
      0,
      UInt8((yMap >> 10) & 0x01),
    ]
    return [
      0x8f | UInt8((x & 0x03) << 4),
      UInt8((x >> 4) & 0x7f),
      UInt8((y >> 4) & 0x7f),
      UInt8((x >> 2 & 0x03) << 4) | UInt8(y & 0x0f),
      buttons,
      UInt8(truncatingIfNeeded: z),
      bitmap[2 * fragment] | (fragment == 0 ? 0x40 : 0),
      bitmap[2 * fragment + 1],
    ]
  }

  private func infoV5() -> PS2ALPSTouchpadInfo {
    PS2ALPSTouchpadInfo(
      protocolVersion: 5, deviceID: 0x730350, firmwareVersion: 0x730100,
      byte0: 0xc8, mask0: 0xd8, xMaximum: 1408, yMaximum: 704,
      xBitmapBits: 23, yBitmapBits: 12)
  }

  /// One version 5 position packet. The header's bit 1 starts a two-packet
  /// semi-multi-touch sequence and its bit 2 forcefully zeroes pressure.
  private func packetV5Position(
    x: Int, y: Int, z: Int, buttons: UInt8 = 0, firstMultiPacket: Bool = false,
    pressureZero: Bool = false
  ) -> [UInt8] {
    var first: UInt8 = 0xc8
    if firstMultiPacket { first |= 0x02 }
    if pressureZero { first |= 0x04 }
    return [
      first,
      UInt8(x & 0x7f),
      UInt8(y & 0x7f),
      buttons,
      UInt8((x >> 7) & 0x0f) | UInt8(((y >> 7) & 0x0f) << 4),
      UInt8(truncatingIfNeeded: z),
    ]
  }

  /// One version 5 bitmap packet, compressed into the palm image's 35
  /// bits. The low bits are the Y profile and the following bits the X
  /// profile, matching the geometry `infoV5` carries.
  private func packetV5Bitmap(xMap: Int, yMap: Int, fingers: Int) -> [UInt8] {
    let palm = yMap | xMap << 12
    var first: UInt8 = 0xc8 | 0x20
    first |= UInt8((fingers & 0x03) << 1)
    first |= UInt8((fingers & 0x04) << 2)
    first |= UInt8((palm >> 34) & 1)
    return [
      first,
      UInt8(palm & 0x7f),
      UInt8((palm >> 7) & 0x7f),
      UInt8((palm >> 28) & 0x07) | UInt8(((palm >> 31) & 0x07) << 4),
      UInt8((palm >> 14) & 0x7f),
      UInt8((palm >> 21) & 0x7f),
    ]
  }

  private func infoV6() -> PS2ALPSTouchpadInfo {
    PS2ALPSTouchpadInfo(
      protocolVersion: 6, deviceID: 0x730014, firmwareVersion: 0x880790,
      byte0: 0xff, mask0: 0xff, hasDualPoint: true,
      xMaximum: 2047, yMaximum: 1535)
  }

  private func infoV7(buttonPad: Bool = false, hasDualPoint: Bool = false) -> PS2ALPSTouchpadInfo {
    PS2ALPSTouchpadInfo(
      protocolVersion: 7, deviceID: 0x73030a, firmwareVersion: 0x88b000,
      byte0: 0x48, mask0: 0x48, hasDualPoint: hasDualPoint,
      xMaximum: 0xfff, yMaximum: 0x7ff, usesButtonPad: buttonPad)
  }

  /// One version 7 TWO packet. The second contact's low four coordinate
  /// bits are not carried in that form, so the test positions that use one
  /// are multiples of sixteen. `buttons` uses the HID order: bit 0 left,
  /// bit 1 right and bit 2 middle.
  private func packetV7Two(
    x0: Int, y0: Int, x1: Int = 0, y1: Int = 0, buttons: UInt8 = 0
  ) -> [UInt8] {
    let rawY0 = 0x7ff - y0
    let rawY1 = 0x7ff - y1
    var first: UInt8 = 0x48 | UInt8(rawY0 & 0x07)
    if buttons & 1 != 0 { first |= 0x80 }
    if buttons & 2 != 0 { first |= 0x20 }
    if buttons & 4 != 0 { first |= 0x10 }
    return [
      first,
      UInt8(rawY0 >> 3),
      0x40 | UInt8((x0 & 0x800) >> 4) | UInt8((x0 >> 5) & 0x3f),
      0x48 | UInt8((x1 & 0x800) >> 4) | UInt8((x0 << 1) & 0x30) | UInt8(x0 & 0x07),
      0x40 | UInt8((x1 & 0x400) >> 3) | UInt8((x1 >> 4) & 0x3f),
      UInt8((rawY1 & 0x400) >> 3) | UInt8((rawY1 >> 4) & 0x3f),
    ]
  }

  /// Turns the single-contact helper into a MULTI packet carrying the
  /// firmware count and, on a clickpad, the button-area contact bits.
  private func packetV7Multi(fingers: Int, buttonAreaBits: UInt8 = 0) -> [UInt8] {
    var packet = packetV7Two(x0: 1000, y0: 500)
    packet[0] |= buttonAreaBits
    packet[4] = (packet[4] & ~0x40) | 0x01
    packet[5] = (packet[5] & ~0x03) | UInt8(fingers - 3)
    return packet
  }

  private func infoV8(
    plus: Bool = false, buttonPad: Bool = false, hasDualPoint: Bool = false
  ) -> PS2ALPSTouchpadInfo {
    PS2ALPSTouchpadInfo(
      protocolVersion: 8, deviceID: plus ? 0x730328 : 0x730314,
      firmwareVersion: 0x730200, byte0: 0x18, mask0: 0x18,
      hasDualPoint: hasDualPoint, xMaximum: 3584, yMaximum: 2560,
      usesButtonPad: buttonPad)
  }

  /// One version 8 one-finger packet, encoded back into the bit fields the
  /// decoder reads. Pressure in this form is always even.
  private func packetV8One(
    x: Int, y: Int, pressure: Int, buttons: UInt8 = 0
  ) -> [UInt8] {
    let raw = pressure / 2
    return [
      0x18 | UInt8(x & 0x07) | buttons << 5,
      UInt8((x >> 3) & 0x0f) | UInt8((x >> 2) & 0xe0),
      UInt8(y & 0x0f) | UInt8((x >> 5) & 0xe0),
      0x08 | UInt8((y << 2) & 0xc0),
      UInt8((y >> 6) & 0x0f) | UInt8((y >> 5) & 0x60) | UInt8((raw & 0x80)),
      UInt8(raw & 0x0f) | UInt8((raw << 1) & 0xe0),
    ]
  }

  /// One standard (not buttonless, not SS4+) version 8 multi-contact packet.
  /// The packet kind is in byte 3; coordinates in this form are coarse in
  /// their low bits because the hardware does not carry those bits.
  private func packetV8Contacts(
    _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, kind: UInt8,
    firstMultiPacket: Bool = false, buttons: UInt8 = 0, pressure: Bool = true
  ) -> [UInt8] {
    func first(_ x: Int, base: UInt8) -> UInt8 {
      base | UInt8((x >> 5) & 0x07)
    }
    func second(_ x: Int, _ y: Int, contact: Int) -> UInt8 {
      var value = UInt8((x >> 5) & 0xf8)
      if y & 0x10 != 0 { value |= 0x02 }
      if contact == 0, pressure { value |= 0x01 }
      return value
    }
    func third(_ y: Int, continuation: Bool = false) -> UInt8 {
      UInt8((y >> 5) & 0x0f) | UInt8((y >> 4) & 0xe0) | (continuation ? 0x10 : 0)
    }
    return [
      first(x0, base: 0x18 | buttons << 5),
      second(x0, y0, contact: 0),
      third(y0, continuation: firstMultiPacket),
      first(x1, base: 0x08 | kind),
      second(x1, y1, contact: 1),
      third(y1),
    ]
  }

  private func packetV8Stick(buttons: UInt8) -> [UInt8] {
    [0x18 | buttons << 5, 0x20, 0x20, 0x28, 0x30, 0]
  }

  private func feed(_ decoder: inout PS2ALPSDecoder, _ bytes: [UInt8]) -> PS2DecoderEvent? {
    var event: PS2DecoderEvent?
    for byte in bytes { event = decoder.accept(byte) ?? event }
    return event
  }

  private func report(_ event: PS2DecoderEvent?) -> [UInt8] {
    guard case .report(let bytes)? = event else { return [] }
    return bytes
  }

  private func firstOccurrence(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
    guard needle.count <= haystack.count else { return nil }
    for index in 0...(haystack.count - needle.count) {
      if Array(haystack[index..<(index + needle.count)]) == needle { return index }
    }
    return nil
  }

  func testTheControllerFindsTheTouchpadAndSelectsAbsoluteMode() throws {
    let chip = ALPSChip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 2)
    XCTAssertEqual(information.deviceID, 0x73020a)
    XCTAssertEqual(information.firmwareVersion, 0x880790)
    XCTAssertEqual(information.xMaximum, 1023)
    XCTAssertEqual(information.yMaximum, 767)
    XCTAssertEqual(chip.absoluteModeSelections, 1)
    XCTAssertTrue(chip.scanning)
    XCTAssertEqual(controller.identities[.second], 0x020a)
  }

  func testResumeRedetectsTheSameTouchpadAndSelectsAbsoluteModeAgain() throws {
    let chip = ALPSChip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let before)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    try controller.suspend(wake: []).get()
    let selectionsBeforeSleep = chip.absoluteModeSelections
    let commandsBeforeSleep = chip.commands.count
    XCTAssertEqual(try controller.resume().get(), [])
    let resumedCommands = chip.commands.dropFirst(commandsBeforeSleep)
    guard let reset = resumedCommands.firstIndex(of: 0xff),
      let resolution = resumedCommands.firstIndex(of: 0xe8)
    else { return XCTFail("resume did not reset and redetect the touchpad") }
    XCTAssertLessThan(reset, resolution)
    XCTAssertEqual(controller.devices[.second], .alpsTouchpad(before))
    XCTAssertEqual(chip.absoluteModeSelections, selectionsBeforeSleep + 1)
    XCTAssertTrue(chip.scanning)
  }

  func testAVersionTwoPacketBecomesACheckedContact() throws {
    let information = info()
    var decoder = PS2ALPSDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2ALPSFormat.descriptor(information))
    XCTAssertEqual(layout.kinds, [.touchpad])

    let down = report(feed(&decoder, packetV2(x: 800, y: 500, z: 40, buttons: 1)))
    XCTAssertEqual(down.count, PS2ALPSFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 800)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 500)
    XCTAssertEqual(down[6], 40)
    XCTAssertEqual(down[7], 1)
    XCTAssertEqual(down[8], 1)
  }

  func testAVersionOnePacketUsesItsOwnButtonAndCoordinateLayout() throws {
    var decoder = PS2ALPSDecoder(info: info(version: 1))
    let down = report(feed(&decoder, packetV1(x: 700, y: 300, z: 60, buttons: 3)))
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 700)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 300)
    XCTAssertEqual(down[6], 60)
    XCTAssertEqual(down[8], 3)
  }

  func testPressureHysteresisMovesTheTipWhilePresenceStaysConfident() throws {
    var decoder = PS2ALPSDecoder(info: info())
    let light = report(feed(&decoder, packetV2(x: 100, y: 100, z: 20)))
    XCTAssertEqual(light[1], 1)
    XCTAssertEqual(light[7], 1)
    let firm = report(feed(&decoder, packetV2(x: 100, y: 100, z: 31)))
    XCTAssertEqual(firm[1], 3)
    let held = report(feed(&decoder, packetV2(x: 100, y: 100, z: 28)))
    XCTAssertEqual(held[1], 3)
    let lifted = report(feed(&decoder, packetV2(x: 100, y: 100, z: 20)))
    XCTAssertEqual(lifted[1], 1)
    let gone = report(feed(&decoder, packetV2(x: 500, y: 600, z: 0)))
    XCTAssertEqual(gone[1], 0)
    XCTAssertEqual(Int(gone[2]) | Int(gone[3]) << 8, 100,
      "a release keeps the last position instead of adopting the packet's noise")
    XCTAssertEqual(Int(gone[4]) | Int(gone[5]) << 8, 100)
  }

  func testTapAndDragInsertsTheHardwareBreakWithoutWaitingForMotion() throws {
    var decoder = PS2ALPSDecoder(info: info())
    _ = feed(&decoder, packetV2(x: 200, y: 200, z: 0, gesture: true))
    let lifted = report(feed(&decoder, packetV2(x: 200, y: 200, z: 50, gesture: true, finger: true)))
    XCTAssertEqual(lifted[1], 0)
    XCTAssertEqual(lifted[6], 0)
    XCTAssertEqual(lifted[7], 0)
    guard case .report(let pressed)? = decoder.drain() else {
      return XCTFail("the tap-and-drag press was not queued")
    }
    XCTAssertEqual(pressed[1], 3)
    XCTAssertEqual(pressed[6], 50)
    XCTAssertEqual(pressed[7], 1)
    XCTAssertNil(decoder.drain())
  }

  func testAWheelModelReportsItsSignedWheelDelta() throws {
    let information = PS2ALPSTouchpadInfo(
      protocolVersion: 2, deviceID: 0x63023c, firmwareVersion: 0x880790,
      byte0: 0x8f, mask0: 0x8f, hasWheel: true)
    var decoder = PS2ALPSDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2ALPSFormat.descriptor(information))
    let forward = report(feed(
      &decoder,
      packetV2(x: 100, y: 100, z: 40, first: 0x8f)
        .enumerated().map { index, byte in index == 2 ? byte | 4 : byte }))
    XCTAssertEqual(forward.count, PS2ALPSFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, forward.count - 1)
    XCTAssertEqual(Int8(bitPattern: forward[8]), 8)
    XCTAssertEqual(forward[9], 0)
    let back = report(feed(&decoder, packetV2(x: 100, y: 100, z: 40, first: 0x8f | 0x30)))
    XCTAssertEqual(Int8(bitPattern: back[8]), -3)
  }

  func testABarePassThroughPacketIsDroppedWhole() throws {
    var decoder = PS2ALPSDecoder(info: info())
    XCTAssertNil(feed(&decoder, [0x08, 0x7f, 0x7f]))
    let down = report(feed(&decoder, packetV2(x: 300, y: 400, z: 45)))
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 300)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 400)
  }

  private func interleavedInfo() -> PS2ALPSTouchpadInfo {
    PS2ALPSTouchpadInfo(
      protocolVersion: 2, deviceID: 0x620214, firmwareVersion: 0x880790,
      byte0: 0xff, mask0: 0xff, hasPassThrough: true, hasDualPoint: true,
      usesInterleavedPackets: true)
  }

  private func packetV2Interleaved(
    x: Int, y: Int, z: Int, buttons: UInt8 = 0, stickX: Int = 0, stickY: Int = 0
  ) -> [UInt8] {
    // The nine bytes of the interleaved form: the touchpad's first two,
    // the stick's whole three-byte PS/2 packet, then the touchpad's true
    // byte 3 and its last two.
    [
      0xff,
      UInt8(truncatingIfNeeded: x & 0x7f),
      UInt8((x >> 7 & 0x0f) << 3) | 0x02,
      0x0f,
      UInt8(truncatingIfNeeded: stickX),
      UInt8(truncatingIfNeeded: stickY),
      0x08 | UInt8((y >> 7 & 0x07) << 4) | buttons,
      UInt8(truncatingIfNeeded: y & 0x7f),
      UInt8(truncatingIfNeeded: z),
    ]
  }

  func testABarePacketMergesDualPointStickButtonsButNotMovement() throws {
    var decoder = PS2ALPSDecoder(info: interleavedInfo())
    // The stick's bare packet carries buttons in its first byte and
    // signed motion after. Motion is not a touch; the buttons are the
    // combined state the hardware means them to be.
    var events: [[UInt8]] = []
    for byte in [UInt8(0x09), 0xf0, 0x10] {
      if case .report(let bytes)? = decoder.accept(byte) { events.append(bytes) }
    }
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0][8], 1, "left and the always-set bit 3 make 0x09: only left is a button")
    XCTAssertEqual(events[0][1], 0, "no contact is down")
    // A repeated identical packet is no news.
    XCTAssertNil(feed(&decoder, [0x09, 0xf0, 0x10]))
    // Right and middle joining are one change; the pad's own buttons
    // survive in the high bits of nothing here because there are none.
    let merged = report(feed(&decoder, [0x0f, 0x00, 0x00]))
    XCTAssertEqual(merged[8], 7)
    let released = report(feed(&decoder, [0x08, 0x00, 0x00]))
    XCTAssertEqual(released[8], 0)
  }

  func testAnInterleavedPacketDecodesItsTouchpadHalf() throws {
    var decoder = PS2ALPSDecoder(info: interleavedInfo())
    // Motion bytes with their top bits set must not break the packet's
    // framing once byte 3 can be the stick packet's first.
    let bytes = packetV2Interleaved(x: 800, y: 500, z: 40, buttons: 1, stickX: 0xf0, stickY: 0x90)
    var events: [[UInt8]] = []
    for byte in bytes {
      if case .report(let report)? = decoder.accept(byte) { events.append(report) }
    }
    XCTAssertEqual(events.count, 1)
    let down = events[0]
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 800)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 500)
    XCTAssertEqual(down[6], 40)
    XCTAssertEqual(down[8], 1, "the touchpad half's own byte 3 carries the buttons")
  }

  func testAmbiguousSixBytesProcessWhenTheNextPacketStarts() throws {
    var decoder = PS2ALPSDecoder(info: interleavedInfo())
    // A complete absolute packet with every button down is byte-for-byte
    // the start of the interleaved form, so it cannot process until the
    // byte after it. The next packet's first byte proves it whole.
    XCTAssertNil(feed(&decoder, packetV2(x: 800, y: 500, z: 40, buttons: 7, first: 0xff)))
    // The proving byte is the next packet's first; that packet's own
    // buttons are partial so it completes without waiting itself.
    let next = packetV2(x: 810, y: 500, z: 40, buttons: 1, first: 0xff)
    var events: [[UInt8]] = []
    for byte in next {
      if case .report(let bytes)? = decoder.accept(byte) { events.append(bytes) }
    }
    XCTAssertEqual(events.count, 2)
    XCTAssertEqual(Int(events[0][2]) | Int(events[0][3]) << 8, 800)
    XCTAssertEqual(Int(events[1][2]) | Int(events[1][3]) << 8, 810)
    XCTAssertEqual(events[0][8], 7)
  }

  func testTheControllerSelectsAnInterleavedModel() throws {
    let chip = ALPSChip(e7: [0x62, 0x02, 0x14])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 2)
    XCTAssertTrue(information.usesInterleavedPackets)
    XCTAssertTrue(information.hasDualPoint)
    XCTAssertEqual(information.byte0, 0xcf)
    XCTAssertEqual(chip.absoluteModeSelections, 1)
  }

  func testResumeReportsTheContactAndButtonsUpOnce() throws {
    var decoder = PS2ALPSDecoder(info: info())
    _ = feed(&decoder, packetV2(x: 300, y: 400, z: 45, buttons: 3))
    let lifted = report(decoder.releaseAll())
    XCTAssertFalse(lifted.isEmpty)
    XCTAssertEqual(lifted[1], 0)
    XCTAssertEqual(lifted[7], 0)
    XCTAssertEqual(lifted[8], 0)
    XCTAssertNil(decoder.releaseAll())
  }

  func testTheControllerFindsAVersionSixTouchpadAndWritesItsModeRegister() throws {
    let chip = ALPSChip(e7: [0x73, 0x00, 0x14])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 6)
    XCTAssertEqual(information.xMaximum, 2047)
    XCTAssertEqual(information.yMaximum, 1535)

    let entry: [UInt8] = [0xec, 0xe9, 0xf5, 0xf5, 0xe7, 0xe6, 0xe7, 0xe9]
    guard let entryStart = firstOccurrence(entry, in: chip.commands)
    else { return XCTFail("monitor mode was not entered") }
    let write = Array(chip.commands.dropFirst(entryStart + entry.count))
    let expectedWrite: [UInt8] = [
      0xf4,
      0xf4, 0xe8, 0x00, 0xf4,
      0xf4, 0xf4, 0xf4,
      0xf3, 0x0a, 0xf2, 0xf3, 0x0a,
      0xf5, 0xec,
    ]
    XCTAssertEqual(Array(write.prefix(expectedWrite.count)), expectedWrite)
  }

  func testAVersionSixPacketUsesItsOwnCoordinateLayout() throws {
    let information = infoV6()
    var decoder = PS2ALPSDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2ALPSFormat.descriptor(information))
    let down = report(feed(&decoder, packetV6(x: 1500, y: 1200, z: 45, buttons: 7)))
    XCTAssertEqual(down.count, PS2ALPSFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 1500)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 1200)
    XCTAssertEqual(down[6], 45)
    XCTAssertEqual(down[7], 1)
    XCTAssertEqual(down[8], 3, "version 6 has left and right buttons but no middle button")
  }

  func testAVersionSixTrackstickPacketMovesNoContactButReportsItsButtons() throws {
    var decoder = PS2ALPSDecoder(info: infoV6())
    _ = feed(&decoder, packetV6(x: 500, y: 600, z: 45))
    let stick = report(feed(&decoder, [0xff, 0x20, 0x20, 0x01, 0x30, 0x7f]))
    XCTAssertEqual(Int(stick[2]) | Int(stick[3]) << 8, 500)
    XCTAssertEqual(Int(stick[4]) | Int(stick[5]) << 8, 600)
    XCTAssertEqual(stick[6], 45)
    XCTAssertEqual(stick[8], 1)
    XCTAssertNil(feed(&decoder, [0xff, 0x7f, 0x7f, 0x00, 0x7f, 0x7f]))
  }

  func testResumeRewritesVersionSixAbsoluteMode() throws {
    let chip = ALPSChip(e7: [0x73, 0x00, 0x14])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let before)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    try controller.suspend(wake: []).get()
    let commandsBeforeSleep = chip.commands.count
    XCTAssertEqual(try controller.resume().get(), [])
    XCTAssertEqual(controller.devices[.second], .alpsTouchpad(before))
    let resumed = Array(chip.commands.dropFirst(commandsBeforeSleep))
    let entry: [UInt8] = [0xec, 0xe9, 0xf5, 0xf5, 0xe7, 0xe6, 0xe7, 0xe9]
    XCTAssertNotNil(firstOccurrence(entry, in: resumed), "resume did not rewrite monitor mode")
  }

  func testTheControllerFindsAVersionEightTouchpadAndProgramsItsMode() throws {
    // OTP row 1: fifteen X electrodes and eleven Y electrodes after the
    // fixed offsets are added; the buttonless bit is clear.
    let chip = ALPSChip(
      e7: [0x73, 0x03, 0x14], ec: [0x73, 0x02, 0x00],
      otp1: [0x48, 0x00, 0x00])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 8)
    XCTAssertEqual(information.xMaximum, 3584)
    XCTAssertEqual(information.yMaximum, 2560)
    XCTAssertFalse(information.usesButtonPad)
    XCTAssertFalse(information.hasDualPoint)
    XCTAssertTrue(chip.scanning)
    XCTAssertTrue(chip.registerWrites.contains { $0.address == 0x001d && $0.value == 0x20 })
  }

  func testTheControllerReadsVersionEightPlusGeometryAndDualPointFacts() throws {
    // SS4+ row 0: twenty-four X electrodes and ten Y electrodes after the
    // fixed offsets, with the DualPoint bit. Row 1's bit 1 names a clickpad.
    let chip = ALPSChip(
      e7: [0x73, 0x03, 0x28], ec: [0x73, 0x02, 0x00],
      otp0: [0x10, 0x00, 0x58], otp1: [0x02, 0x00, 0x00])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 8)
    XCTAssertEqual(information.xMaximum, 2944)
    XCTAssertEqual(information.yMaximum, 1152)
    XCTAssertTrue(information.usesButtonPad)
    XCTAssertTrue(information.hasDualPoint)
  }

  func testAVersionEightOneFingerPacketBecomesACheckedContact() throws {
    let information = infoV8()
    var decoder = PS2ALPSDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2ALPSFormat.descriptor(information))
    let down = report(feed(&decoder, packetV8One(x: 1200, y: 900, pressure: 48, buttons: 3)))
    XCTAssertEqual(down.count, PS2ALPSFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 1200)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 900)
    XCTAssertEqual(down[6], 48)
    XCTAssertEqual(down[25], 1)
    XCTAssertEqual(down[26], 3)
  }

  func testAVersionEightTwoFingerPacketTracksBothPositions() throws {
    var decoder = PS2ALPSDecoder(info: infoV8())
    let down = report(feed(
      &decoder, packetV8Contacts(0x120, 0x260, 0x4a0, 0x1a0, kind: 0x10, buttons: 1)))
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 0x120)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 0x260)
    XCTAssertEqual(down[6], 0x30)
    XCTAssertEqual(down[7], 0x07)
    XCTAssertEqual(Int(down[8]) | Int(down[9]) << 8, 0x4a0)
    XCTAssertEqual(Int(down[10]) | Int(down[11]) << 8, 0x1a0)
    XCTAssertEqual(down[12], 0x30)
    XCTAssertEqual(down[25], 2)
    XCTAssertEqual(down[26], 1)
  }

  func testAVersionEightMultiSequenceCarriesFourPositionsAndAFiveFingerCount() throws {
    var decoder = PS2ALPSDecoder(info: infoV8())
    XCTAssertNil(feed(
      &decoder, packetV8Contacts(
        0x100, 0x200, 0x300, 0x400, kind: 0x10, firstMultiPacket: true)))
    var multi = packetV8Contacts(0x500, 0x600, 0x700, 0x800, kind: 0x30)
    multi[2] |= 0x10
    let down = report(feed(&decoder, multi))
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 0x100)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 0x200)
    XCTAssertEqual(down[7], 0x07)
    XCTAssertEqual(Int(down[8]) | Int(down[9]) << 8, 0x300)
    XCTAssertEqual(Int(down[10]) | Int(down[11]) << 8, 0x400)
    XCTAssertEqual(down[13], 0x0b)
    XCTAssertEqual(Int(down[14]) | Int(down[15]) << 8, 0x500)
    XCTAssertEqual(Int(down[16]) | Int(down[17]) << 8, 0x600)
    XCTAssertEqual(down[19], 0x0f)
    XCTAssertEqual(Int(down[20]) | Int(down[21]) << 8, 0x700)
    XCTAssertEqual(Int(down[22]) | Int(down[23]) << 8, 0x800)
    XCTAssertEqual(down[25], 5)
  }

  func testAVersionEightMultiPacketWithoutItsFirstHalfIsNoise() throws {
    var decoder = PS2ALPSDecoder(info: infoV8())
    XCTAssertNil(feed(&decoder, packetV8Contacts(0x500, 0x600, 0, 0, kind: 0x30)))
    let down = report(feed(&decoder, packetV8One(x: 700, y: 800, pressure: 40)))
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 700)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 800)
  }

  func testAVersionEightIdlePacketLiftsContactsAndButtons() throws {
    var decoder = PS2ALPSDecoder(info: infoV8())
    _ = feed(&decoder, packetV8One(x: 700, y: 800, pressure: 40, buttons: 1))
    let idle = report(feed(&decoder, [0x18, 0x10, 0x00, 0x08, 0x10, 0x00]))
    XCTAssertEqual(idle[1], 0)
    XCTAssertEqual(idle[25], 0)
    XCTAssertEqual(idle[26], 0)
    XCTAssertEqual(Int(idle[2]) | Int(idle[3]) << 8, 700,
      "an inactive contact keeps its last position in the fixed HID report")
  }

  func testAVersionEightTrackstickPacketMovesNoContactButReportsItsButtons() throws {
    var decoder = PS2ALPSDecoder(info: infoV8(hasDualPoint: true))
    _ = feed(&decoder, packetV8One(x: 700, y: 800, pressure: 40))
    let stick = report(feed(&decoder, packetV8Stick(buttons: 1)))
    XCTAssertEqual(Int(stick[2]) | Int(stick[3]) << 8, 700)
    XCTAssertEqual(Int(stick[4]) | Int(stick[5]) << 8, 800)
    XCTAssertEqual(stick[25], 1)
    XCTAssertEqual(stick[26], 1)
    XCTAssertNil(feed(&decoder, packetV8Stick(buttons: 1)))
    let released = report(feed(&decoder, packetV8Stick(buttons: 0)))
    XCTAssertEqual(released[26], 0)
  }

  func testAVersionEightPacketWithBrokenFixedBitsIsDropped() throws {
    var decoder = PS2ALPSDecoder(info: infoV8())
    var broken = packetV8One(x: 700, y: 800, pressure: 40)
    broken[3] &= ~0x08
    XCTAssertNil(feed(&decoder, broken))
    let down = report(feed(&decoder, packetV8One(x: 701, y: 801, pressure: 40)))
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 701)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 801)
  }

  func testTheControllerFindsAVersionSevenTouchpadAndProgramsItsRegisters() throws {
    let chip = ALPSChip(e7: [0x73, 0x03, 0x0a], ec: [0x88, 0xb0, 0x42])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 7)
    XCTAssertEqual(information.xMaximum, 0xfff)
    XCTAssertEqual(information.yMaximum, 0x7ff)
    XCTAssertTrue(information.usesButtonPad)
    XCTAssertFalse(information.hasDualPoint)
    XCTAssertTrue(chip.scanning)
    let written = chip.registerWrites.map(\.address)
    for address in [0xc2c9, 0xc2c4] {
      XCTAssertTrue(written.contains(UInt16(address)), "register \(String(address, radix: 16)) was not written")
    }
  }

  func testAVersionFourSignatureWinsOverVersionSevenFirmwareBits() throws {
    let chip = ALPSChip(e7: [0x73, 0x02, 0x64], ec: [0x88, 0xb0, 0x8a], version4: true)
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 4)
  }

  func testAVersionSevenPacketBecomesATrackedContact() throws {
    let information = infoV7()
    var decoder = PS2ALPSDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2ALPSFormat.descriptor(information))
    let down = report(feed(&decoder, packetV7Two(x0: 1000, y0: 500, buttons: 3)))
    XCTAssertEqual(down.count, PS2ALPSFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 1000)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 500)
    XCTAssertEqual(down[6], 0, "version 7 carries no pressure")
    XCTAssertEqual(down[7], 0x04, "the second contact is absent but keeps its identity")
    XCTAssertEqual(down[25], 1)
    XCTAssertEqual(down[26], 3)
  }

  func testVersionSevenContactIdentitiesFollowPositionsAcrossPacketOrder() throws {
    var decoder = PS2ALPSDecoder(info: infoV7())
    _ = feed(&decoder, packetV7Two(x0: 100, y0: 100, x1: 512, y1: 512))
    let moved = report(feed(&decoder, packetV7Two(x0: 528, y0: 528, x1: 128, y1: 128)))
    XCTAssertEqual(Int(moved[2]) | Int(moved[3]) << 8, 128)
    XCTAssertEqual(Int(moved[4]) | Int(moved[5]) << 8, 128)
    XCTAssertEqual(moved[7], 0x07)
    XCTAssertEqual(Int(moved[8]) | Int(moved[9]) << 8, 528)
    XCTAssertEqual(Int(moved[10]) | Int(moved[11]) << 8, 528)
    XCTAssertEqual(moved[25], 2)
  }

  func testAVersionSevenPoorlyMatchingPositionStartsInAnUnusedSlot() throws {
    var decoder = PS2ALPSDecoder(info: infoV7())
    _ = feed(&decoder, packetV7Two(x0: 64, y0: 64, x1: 64, y1: 448))
    let moved = report(feed(&decoder, packetV7Two(x0: 128, y0: 512, x1: 64, y1: 576)))
    XCTAssertEqual(moved[1], 0, "the first contact ends rather than being force-matched")
    XCTAssertEqual(moved[7], 0x07)
    XCTAssertEqual(Int(moved[8]) | Int(moved[9]) << 8, 64)
    XCTAssertEqual(Int(moved[10]) | Int(moved[11]) << 8, 576)
    XCTAssertEqual(moved[13], 0x0b, "the replacement contact uses the first unused identity")
    XCTAssertEqual(Int(moved[14]) | Int(moved[15]) << 8, 128)
    XCTAssertEqual(Int(moved[16]) | Int(moved[17]) << 8, 512)
    XCTAssertEqual(moved[25], 2)
  }

  func testAVersionSevenIdlePacketLiftsContactsAndButtons() throws {
    var decoder = PS2ALPSDecoder(info: infoV7())
    _ = feed(&decoder, packetV7Two(x0: 1000, y0: 500, buttons: 3))
    let idle = report(feed(&decoder, [0x48, 0x00, 0x40, 0x48, 0x00, 0x00]))
    XCTAssertEqual(idle[1], 0)
    XCTAssertEqual(idle[7], 0x04)
    XCTAssertEqual(idle[25], 0)
    XCTAssertEqual(idle[26], 0)
    XCTAssertEqual(Int(idle[2]) | Int(idle[3]) << 8, 1000,
      "an inactive contact keeps its last position in the fixed HID report")
  }

  func testAVersionSevenNewOrUnknownPacketDoesNotInventAContact() throws {
    var decoder = PS2ALPSDecoder(info: infoV7())
    _ = feed(&decoder, packetV7Two(x0: 1000, y0: 500))
    XCTAssertNil(feed(&decoder, [0x58, 0x20, 0x40, 0x48, 0x00, 0x00]))
    XCTAssertNil(feed(&decoder, [0x48, 0x20, 0x40, 0x48, 0x04, 0x00]))
  }

  func testAVersionSevenMaximumSecondPositionIsAFalsePositive() throws {
    var decoder = PS2ALPSDecoder(info: infoV7())
    let down = report(feed(&decoder, packetV7Two(x0: 1000, y0: 500, x1: 0xff0, y1: 0)))
    XCTAssertEqual(down[7], 0x04)
    XCTAssertEqual(down[25], 1)
  }

  func testAVersionSevenClickpadCountsButtonAreaContactsSeparately() throws {
    var decoder = PS2ALPSDecoder(info: infoV7(buttonPad: true))
    let down = report(feed(&decoder, packetV7Multi(fingers: 4, buttonAreaBits: 0x30)))
    XCTAssertEqual(down[25], 6)
    XCTAssertEqual(down[26] & 0x06, 0, "the button-area bits are not right and middle buttons")
  }

  func testAVersionSevenTrackstickPacketMovesNoContactButReportsItsButtons() throws {
    var decoder = PS2ALPSDecoder(info: infoV7(hasDualPoint: true))
    _ = feed(&decoder, packetV7Two(x0: 1000, y0: 500))
    let stick = report(feed(&decoder, [0x48, 0xc9, 0x40, 0x48, 0x06, 0x00]))
    XCTAssertEqual(Int(stick[2]) | Int(stick[3]) << 8, 1000)
    XCTAssertEqual(Int(stick[4]) | Int(stick[5]) << 8, 500)
    XCTAssertEqual(stick[25], 1)
    XCTAssertEqual(stick[26], 1)
  }

  func testResumeRewritesVersionSevenRegisters() throws {
    let chip = ALPSChip(e7: [0x73, 0x03, 0x0a], ec: [0x88, 0xb0, 0x42])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let before)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    try controller.suspend(wake: []).get()
    let writesBeforeSleep = chip.registerWrites.count
    XCTAssertEqual(try controller.resume().get(), [])
    XCTAssertEqual(controller.devices[.second], .alpsTouchpad(before))
    XCTAssertGreaterThan(chip.registerWrites.count, writesBeforeSleep)
    XCTAssertTrue(chip.scanning)
  }

  func testTheControllerFindsAPinnacleTouchpadAndProgramsItsRegisters() throws {
    let chip = ALPSChip(e7: [0x73, 0x02, 0x64], ec: [0x88, 0x07, 0x90])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 3)
    XCTAssertFalse(information.usesRushmore)
    XCTAssertFalse(information.hasDualPoint)
    XCTAssertEqual(information.xMaximum, 2000)
    XCTAssertEqual(information.yMaximum, 1400)
    XCTAssertEqual(information.xBitmapBits, 15)
    XCTAssertEqual(information.yBitmapBits, 11)
    XCTAssertTrue(chip.scanning)
    let written = chip.registerWrites.map { $0.address }
    for address in [0x0004, 0x0006, 0x0007, 0x0144, 0x0159, 0x0163, 0x0162] {
      XCTAssertTrue(written.contains(UInt16(address)), "register \(String(address, radix: 16)) was not written")
    }
  }

  func testTheControllerFindsARushmoreTouchpadAtItsOwnRegisterBase() throws {
    let chip = ALPSChip(e7: [0x73, 0x02, 0x64], ec: [0x88, 0x08, 0x33])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 3)
    XCTAssertTrue(information.usesRushmore)
    XCTAssertEqual(information.xBitmapBits, 16)
    XCTAssertEqual(information.yBitmapBits, 12)
    XCTAssertTrue(chip.scanning)
    let written = chip.registerWrites.map { $0.address }
    for address in [0xc2cb, 0xc2c6, 0xc2c9, 0xc2c4] {
      XCTAssertTrue(written.contains(UInt16(address)), "register \(String(address, radix: 16)) was not written")
    }
  }

  func testAVersionThreePositionPacketBecomesACheckedContact() throws {
    let information = infoV3()
    var decoder = PS2ALPSDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2ALPSFormat.descriptor(information))
    let down = report(feed(&decoder, packetV3Position(x: 1234, y: 987, z: 55, buttons: 3)))
    XCTAssertEqual(down.count, PS2ALPSFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 1234)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 987)
    XCTAssertEqual(down[6], 55)
    XCTAssertEqual(down[7], 0x04, "the second contact is absent but keeps its identity")
    XCTAssertEqual(down[13], 1)
    XCTAssertEqual(down[14], 3)
  }

  func testAVersionThreeBitmapPacketSuppliesTheSecondContact() throws {
    let information = infoV3()
    var decoder = PS2ALPSDecoder(info: information)
    XCTAssertNil(report(feed(
      &decoder, packetV3Position(x: 100, y: 100, z: 45, firstMultiPacket: true))).first)
    let down = report(feed(
      &decoder, packetV3Bitmap(xMap: 1 << 2 | 1 << 10, yMap: 1 << 1 | 1 << 8, fingers: 2)))
    XCTAssertFalse(down.isEmpty)
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 100)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 100)
    XCTAssertEqual(down[7], 0x07, "the second contact is active in slot one")
    XCTAssertEqual(Int(down[8]) | Int(down[9]) << 8, 1428)
    XCTAssertEqual(Int(down[10]) | Int(down[11]) << 8, 1260)
    XCTAssertEqual(down[13], 2)
  }

  func testAVersionThreeZeroPressureFlukeIsIgnoredButARealReleaseIsNot() throws {
    var decoder = PS2ALPSDecoder(info: infoV3())
    _ = feed(&decoder, packetV3Position(x: 300, y: 400, z: 45))
    var event: PS2DecoderEvent?
    for byte in packetV3Position(x: 350, y: 450, z: 0) {
      if let next = decoder.accept(byte) { event = next }
    }
    XCTAssertNil(event)
    let lifted = report(feed(&decoder, packetV3Position(x: 0, y: 0, z: 0)))
    XCTAssertEqual(lifted[1], 0)
    XCTAssertEqual(lifted[13], 0)
    XCTAssertEqual(Int(lifted[2]) | Int(lifted[3]) << 8, 300)
    XCTAssertEqual(Int(lifted[4]) | Int(lifted[5]) << 8, 400)
  }

  func testResumeRewritesVersionThreeRegisters() throws {
    let chip = ALPSChip(e7: [0x73, 0x02, 0x64], ec: [0x88, 0x07, 0x90])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let before)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    try controller.suspend(wake: []).get()
    let writesBeforeSleep = chip.registerWrites.count
    XCTAssertEqual(try controller.resume().get(), [])
    XCTAssertEqual(controller.devices[.second], .alpsTouchpad(before))
    XCTAssertGreaterThan(chip.registerWrites.count, writesBeforeSleep)
    XCTAssertTrue(chip.scanning)
  }

  func testTheControllerFindsAVersionFourTouchpadAndProgramsItsRegisters() throws {
    let chip = ALPSChip(e7: [0x73, 0x02, 0x64], ec: [0x88, 0x07, 0x8a], version4: true)
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 4)
    XCTAssertEqual(information.xMaximum, 2000)
    XCTAssertEqual(information.yMaximum, 1400)
    XCTAssertTrue(chip.scanning)
    let written = chip.registerWrites.map(\.address)
    for address in [0x0004, 0x0007, 0x0149, 0x0160, 0x017f, 0x0151, 0x0168, 0x014a, 0x0161] {
      XCTAssertTrue(written.contains(UInt16(address)), "register \(String(address, radix: 16)) was not written")
    }
    let compression: [UInt8] = [0xf3, 0xc8, 0xf3, 0x64, 0xf3, 0x50, 0xf2, 0xf3, 0x64, 0xf4]
    XCTAssertNotNil(firstOccurrence(compression, in: chip.commands), "the eight-byte packet form was not selected")
  }

  func testAVersionFourBitmapCycleSuppliesTheSecondContact() throws {
    let information = infoV4()
    var decoder = PS2ALPSDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2ALPSFormat.descriptor(information))
    let first = report(feed(&decoder, packetV4(
      x: 100, y: 100, z: 45, xMap: 1 << 2 | 1 << 10, yMap: 1 << 1 | 1 << 8, fragment: 0)))
    XCTAssertEqual(first[1], 3)
    XCTAssertEqual(first[7], 0x04, "no bitmap is complete yet, so the second contact is absent")
    _ = feed(&decoder, packetV4(
      x: 100, y: 100, z: 45, xMap: 1 << 2 | 1 << 10, yMap: 1 << 1 | 1 << 8, fragment: 1))
    let down = report(feed(
      &decoder,
      packetV4(x: 100, y: 100, z: 45, xMap: 1 << 2 | 1 << 10, yMap: 1 << 1 | 1 << 8, fragment: 2)))
    XCTAssertEqual(down.count, PS2ALPSFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 100)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 100)
    XCTAssertEqual(down[7], 0x07, "the completed bitmap activates the second contact")
    XCTAssertEqual(Int(down[8]) | Int(down[9]) << 8, 1428)
    XCTAssertEqual(Int(down[10]) | Int(down[11]) << 8, 1260)
    XCTAssertEqual(down[13], 2)
    XCTAssertEqual(down[14], 0)
  }

  func testAVersionFourBitmapResultStaysInForceWhileTheNextCycleAssembles() throws {
    var decoder = PS2ALPSDecoder(info: infoV4())
    _ = feed(&decoder, packetV4(
      x: 100, y: 100, z: 45, xMap: 1 << 2 | 1 << 10, yMap: 1 << 1 | 1 << 8, fragment: 0))
    _ = feed(&decoder, packetV4(
      x: 100, y: 100, z: 45, xMap: 1 << 2 | 1 << 10, yMap: 1 << 1 | 1 << 8, fragment: 1))
    let complete = report(feed(
      &decoder,
      packetV4(x: 100, y: 100, z: 45, xMap: 1 << 2 | 1 << 10, yMap: 1 << 1 | 1 << 8, fragment: 2)))
    XCTAssertEqual(complete[7], 0x07)
    let moving = report(feed(&decoder, packetV4(x: 300, y: 200, z: 45, fragment: 0)))
    XCTAssertEqual(Int(moving[2]) | Int(moving[3]) << 8, 100)
    XCTAssertEqual(Int(moving[4]) | Int(moving[5]) << 8, 100)
    XCTAssertEqual(moving[7], 0x07, "the previous bitmap remains until the next one is whole")
    XCTAssertEqual(Int(moving[8]) | Int(moving[9]) << 8, 1428)
  }

  func testResumeRewritesVersionFourRegisters() throws {
    let chip = ALPSChip(e7: [0x73, 0x02, 0x64], ec: [0x88, 0x07, 0x8a], version4: true)
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let before)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    try controller.suspend(wake: []).get()
    let writesBeforeSleep = chip.registerWrites.count
    XCTAssertEqual(try controller.resume().get(), [])
    XCTAssertEqual(controller.devices[.second], .alpsTouchpad(before))
    XCTAssertGreaterThan(chip.registerWrites.count, writesBeforeSleep)
    XCTAssertTrue(chip.scanning)
  }

  func testTheControllerFindsAVersionFiveTouchpadAndReadsItsGeometry() throws {
    let chip = ALPSChip(e7: [0x73, 0x03, 0x50], ec: [0x73, 0x01, 0x00])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.protocolVersion, 5)
    XCTAssertEqual(information.xMaximum, 1408)
    XCTAssertEqual(information.yMaximum, 704)
    XCTAssertEqual(information.xBitmapBits, 23)
    XCTAssertEqual(information.yBitmapBits, 12)
    XCTAssertTrue(chip.scanning)
    let query: [UInt8] = [0xec, 0xf0, 0xf0, 0xf3, 0x0a, 0xf3, 0x0a, 0xe9]
    XCTAssertNotNil(firstOccurrence(query, in: chip.commands), "the geometry query did not run")
    let start: [UInt8] = [0xea, 0xf3, 0x64, 0xf3, 0x28]
    XCTAssertNotNil(firstOccurrence(start, in: chip.commands), "absolute mode was not selected")
  }

  func testAVersionFivePositionPacketBecomesACheckedContact() throws {
    let information = infoV5()
    var decoder = PS2ALPSDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2ALPSFormat.descriptor(information))
    let down = report(feed(&decoder, packetV5Position(x: 800, y: 200, z: 55, buttons: 3)))
    XCTAssertEqual(down.count, PS2ALPSFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 800)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 200)
    XCTAssertEqual(down[6], 55)
    XCTAssertEqual(down[7], 0x04, "the second contact is absent but keeps its identity")
    XCTAssertEqual(down[13], 1)
    XCTAssertEqual(down[14], 3)
  }

  func testAVersionFivePressureZeroBitOverridesThePressureByte() throws {
    var decoder = PS2ALPSDecoder(info: infoV5())
    _ = feed(&decoder, packetV5Position(x: 300, y: 200, z: 45))
    let lifted = report(feed(
      &decoder, packetV5Position(x: 0, y: 0, z: 45, pressureZero: true)))
    XCTAssertEqual(lifted[1], 0)
    XCTAssertEqual(lifted[13], 0)
    XCTAssertEqual(Int(lifted[2]) | Int(lifted[3]) << 8, 300)
    XCTAssertEqual(Int(lifted[4]) | Int(lifted[5]) << 8, 200)
  }

  func testAVersionFiveBitmapPacketSuppliesTheSecondContactWithReversedX() throws {
    var decoder = PS2ALPSDecoder(info: infoV5())
    XCTAssertNil(report(feed(
      &decoder, packetV5Position(x: 800, y: 400, z: 45, buttons: 1, firstMultiPacket: true))).first)
    let down = report(feed(
      &decoder, packetV5Bitmap(xMap: 1 << 2 | 1 << 15 | 1 << 16, yMap: 1 << 1 | 1 << 11, fingers: 2)))
    XCTAssertFalse(down.isEmpty)
    XCTAssertEqual(down[1], 3)
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 800)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 400)
    XCTAssertEqual(down[7], 0x07, "the bitmap activates the second contact")
    XCTAssertEqual(Int(down[8]) | Int(down[9]) << 8, 1280)
    XCTAssertEqual(Int(down[10]) | Int(down[11]) << 8, 64)
    XCTAssertEqual(down[13], 2)
    XCTAssertEqual(down[14], 1)
  }

  func testResumeRewritesVersionFiveAbsoluteMode() throws {
    let chip = ALPSChip(e7: [0x73, 0x03, 0x50], ec: [0x73, 0x01, 0x00])
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .alpsTouchpad(let before)? = controller.devices[.second] else {
      return XCTFail("no ALPS touchpad: \(controller.devices)")
    }
    try controller.suspend(wake: []).get()
    let commandsBeforeSleep = chip.commands.count
    XCTAssertEqual(try controller.resume().get(), [])
    XCTAssertEqual(controller.devices[.second], .alpsTouchpad(before))
    let resumed = Array(chip.commands.dropFirst(commandsBeforeSleep))
    let start: [UInt8] = [0xea, 0xf3, 0x64, 0xf3, 0x28]
    XCTAssertNotNil(firstOccurrence(start, in: resumed), "resume did not rewrite absolute mode")
    XCTAssertTrue(chip.scanning)
  }
}
