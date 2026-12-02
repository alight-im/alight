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
  private var disableRun = 0
  private(set) var commands: [UInt8] = []
  private(set) var absoluteModeSelections = 0
  private(set) var scanning = false

  let e7: [UInt8]
  let ec: [UInt8]

  init(e7: [UInt8] = [0x73, 0x02, 0x0a], ec: [UInt8] = [0x88, 0x07, 0x90]) {
    self.e7 = e7
    self.ec = ec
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

  private func touchpad(_ value: UInt8) {
    commands.append(value)
    if let command = expectArgument {
      expectArgument = nil
      answer([0xfa])
      if command == 0xe8 { resolutionZero = value == 0 }
      return
    }
    answer([0xfa])
    switch value {
    case 0xff:
      resetReports()
      disableRun = 0
      scanning = false
      answer([0xaa, 0x00])
    case 0xf2:
      answer([0x00])
    case 0xe8, 0xf3:
      expectArgument = value
    case 0xe6, 0xe7, 0xec:
      if resolutionZero {
        if reportCommand == value {
          reportRepetitions += 1
        } else {
          reportCommand = value
          reportRepetitions = 1
        }
      }
      disableRun = 0
    case 0xe9:
      if reportRepetitions >= 3, let command = reportCommand {
        switch command {
        case 0xe6: answer([0x00, 0x00, 100])
        case 0xe7: answer(e7)
        default: answer(ec)
        }
      } else {
        answer([0x00, 0x00, 100])
      }
      resetReports()
    case 0xf5:
      disableRun += 1
      scanning = false
    case 0xf4:
      if disableRun >= 4 { absoluteModeSelections += 1 }
      disableRun = 0
      scanning = true
    case 0xf6:
      resetReports()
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

  private func infoV6() -> PS2ALPSTouchpadInfo {
    PS2ALPSTouchpadInfo(
      protocolVersion: 6, deviceID: 0x730014, firmwareVersion: 0x880790,
      byte0: 0xff, mask0: 0xff, hasDualPoint: true,
      xMaximum: 2047, yMaximum: 1535)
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
}
