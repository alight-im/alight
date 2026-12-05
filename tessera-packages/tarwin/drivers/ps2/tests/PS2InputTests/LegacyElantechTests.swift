import HIDInput
import TarwinDeviceKit
import XCTest

@testable import PS2Input

/// A scripted 8042 with an Elantech touchpad of hardware version 1, 2 or
/// 3 on its auxiliary port. The model answers the sliced and custom
/// command forms at byte level and keeps the registers the driver writes,
/// so the controller tests prove the real probe, mode and readback order.
private final class LegacyElantechChip: PS2PortBackend, PS2Delay, @unchecked Sendable {
  struct Queued {
    let byte: UInt8
    let auxiliary: Bool
  }

  let hardwareVersion: Int
  let firmware: [UInt8]
  let capabilities: [UInt8]
  let samples: [UInt8]
  let identity: [UInt8]

  var configuration: UInt8 = 0x45
  var queue: [Queued] = []
  private var pendingController: UInt8?
  private var routeAuxiliary = false
  private var expectArgument: UInt8?
  private var zeroResolutions = 0
  private var scalingKnock = 0
  private var slicing = false
  private var sliceNibbles = 0
  private var slicedValue: UInt8 = 0
  private var lastSliced: UInt8 = 0
  private var slicedSequence: [UInt8] = []
  private var customNext = false
  private var customSequence: [UInt8] = []
  private var registers: [UInt8: UInt8] = [:]
  private(set) var registerWrites: [(register: UInt8, value: UInt8)] = []
  private(set) var commands: [UInt8] = []
  private(set) var scanning = false

  init(hardwareVersion: Int) {
    self.hardwareVersion = hardwareVersion
    switch hardwareVersion {
    case 1:
      firmware = [0x02, 0x00, 0x20]
      capabilities = [0, 0, 0]
      samples = [0, 0, 0]
      identity = [0, 0, 0]
    case 2:
      firmware = [0x02, 0x08, 0x00]
      capabilities = [0, 18, 12]
      samples = [0x12, 0x34, 0x56]
      identity = [0, 0, 0]
    default:
      firmware = [0x05, 0x0f, 0x00]
      capabilities = [0, 18, 12]
      samples = [0x12, 0x34, 0x56]
      identity = [0x7b, 0xff, 0xff]
    }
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
    zeroResolutions = 0
    scalingKnock = 0
    slicing = false
    slicedSequence = []
    customNext = false
    customSequence = []
    registers = [:]
  }

  private func query(_ number: UInt8) -> [UInt8] {
    switch number {
    case 0: return identity
    case 1: return firmware
    case 2: return capabilities
    case 3: return samples
    default: return [0, 0, 0]
    }
  }

  private func commitRegisterWrite() {
    if hardwareVersion == 1 {
      guard slicedSequence.count >= 3 else { return }
      let tail = slicedSequence.suffix(3)
      guard tail.first == 0x11 else { return }
      let write = Array(tail)
      registers[write[1]] = write[2]
      registerWrites.append((write[1], write[2]))
      slicedSequence.removeAll()
    } else {
      guard customSequence.count == 3 else { return }
      let command = customSequence[0]
      guard command == (hardwareVersion == 2 ? 0x11 : 0x00) else { return }
      registers[customSequence[1]] = customSequence[2]
      registerWrites.append((customSequence[1], customSequence[2]))
      customSequence.removeAll()
    }
  }

  private func finishSlice(_ value: UInt8) {
    lastSliced = value
    slicedSequence.append(value)
    if slicedSequence.count > 8 { slicedSequence.removeFirst() }
  }

  private func getInfo() {
    if scalingKnock >= 3 {
      answer([0x3c, 0x03, 0xc8])
      scalingKnock = 0
      return
    }
    if zeroResolutions >= 4 {
      answer([0, 0, 0])
      zeroResolutions = 0
      return
    }
    if hardwareVersion >= 3, !customSequence.isEmpty {
      if customSequence.count == 2, customSequence[0] == 0 {
        answer([registers[customSequence[1]] ?? 0, 0, 0])
      } else if customSequence.count == 1, let number = customSequence.first {
        answer(query(number))
      } else {
        answer([0, 0, 0])
      }
      customSequence = []
      return
    }
    if hardwareVersion == 1, slicedSequence.count >= 2 {
      let tail = slicedSequence.suffix(2)
      if tail.first == 0x10, let register = tail.last {
        answer([registers[register] ?? 0, 0, 0])
        return
      }
    }
    answer(query(lastSliced))
  }

  private func touchpad(_ value: UInt8) {
    commands.append(value)
    if let command = expectArgument {
      expectArgument = nil
      answer([0xfa])
      argument(value, of: command)
      return
    }
    answer([0xfa])
    if customNext {
      customNext = false
      customSequence.append(value)
      return
    }
    switch value {
    case 0xff:
      resetTouchpadState()
      scanning = false
      answer([0xaa, 0x00])
    case 0xf2: answer([0x00])
    case 0xf8: customNext = true
    case 0xe6:
      commitRegisterWrite()
      scalingKnock += 1
      slicing = true
      sliceNibbles = 0
      slicedValue = 0
    case 0xe8, 0xf3: expectArgument = value
    case 0xe9: getInfo()
    case 0xf4: scanning = true
    case 0xf5: scanning = false
    case 0xf6:
      resetTouchpadState()
      scanning = false
    default: break
    }
  }

  private func argument(_ value: UInt8, of command: UInt8) {
    switch command {
    case 0xe8:
      scalingKnock = 0
      if slicing {
        slicedValue |= (value & 3) << UInt8(6 - 2 * sliceNibbles)
        sliceNibbles += 1
        if sliceNibbles == 4 {
          slicing = false
          finishSlice(slicedValue)
        }
      } else {
        zeroResolutions = value == 0 ? zeroResolutions + 1 : 0
      }
    case 0xf3:
      scalingKnock = 0
    default: break
    }
  }
}

/// Hardware versions 1 through 3: their register conversations at
/// bring-up, and their absolute packets as precision-touchpad reports.
final class LegacyElantechTests: XCTestCase {
  private func info(
    hardwareVersion: Int,
    firmware: UInt32? = nil,
    xMaximum: Int? = nil,
    yMaximum: Int? = nil,
    clickpad: Bool = false
  ) -> PS2ElantechTouchpadInfo {
    let version = firmware ?? (hardwareVersion == 1 ? 0x020020 : hardwareVersion == 2 ? 0x020800 : 0x050f00)
    return PS2ElantechTouchpadInfo(
      firmwareVersion: version,
      icVersion: hardwareVersion == 2 ? 2 : hardwareVersion == 3 ? 5 : 1,
      productID: 0x34,
      capabilities: 0,
      samples: 0x123456,
      crcEnabled: false,
      xResolution: 0,
      yResolution: 0,
      xMaximum: xMaximum ?? (hardwareVersion == 1 ? 544 : 1152),
      yMaximum: yMaximum ?? (hardwareVersion == 1 ? 352 : 768),
      width: 1,
      xTraces: 0,
      yTraces: 0,
      bus: 0,
      clickpad: clickpad,
      hasMiddleButton: false,
      hasTrackpoint: false,
      hardwareVersion: hardwareVersion)
  }

  private func report(_ event: PS2DecoderEvent?) -> [UInt8] {
    guard case .report(let bytes)? = event else { return [] }
    return bytes
  }

  private func feed(_ decoder: inout PS2ElantechDecoder, _ bytes: [UInt8]) -> PS2DecoderEvent? {
    var event: PS2DecoderEvent?
    for byte in bytes { event = decoder.accept(byte) ?? event }
    return event
  }

  private func evenParity(_ byte: UInt8) -> UInt8 {
    byte.nonzeroBitCount & 1 == 0 ? 1 : 0
  }

  private func v1Packet(fingers: Int, x: Int, y: Int, buttons: UInt8 = 0) -> [UInt8] {
    let rawY = 352 - y
    var bytes: [UInt8] = [
      UInt8(fingers << 6) | 0x08 | (buttons & 3),
      UInt8(((x >> 8) & 3) << 2 | ((rawY >> 8) & 3)),
      UInt8(truncatingIfNeeded: x),
      UInt8(truncatingIfNeeded: rawY),
    ]
    bytes[0] |= evenParity(bytes[1]) << 4
    bytes[0] |= evenParity(bytes[2]) << 5
    bytes[0] |= evenParity(bytes[3]) << 2
    return bytes
  }

  private func pressurePacket(
    fingers: Int, x: Int, y: Int, pressure: Int = 0x64, width: Int = 5,
    buttons: UInt8 = 0, tail: Bool = false
  ) -> [UInt8] {
    let rawY = 768 - y
    let constant: UInt8 = tail ? 0x0c : 0x04
    let thirdConstant: UInt8 = tail ? 0x0c : 0x02
    return [
      UInt8(fingers << 6) | UInt8((width & 0x0c) << 2) | constant | (buttons & 3),
      UInt8((pressure & 0xf0) | ((x >> 8) & 0x0f)),
      UInt8(truncatingIfNeeded: x),
      UInt8((width & 3) << 4) | thirdConstant,
      UInt8(((pressure & 0x0f) << 4) | ((rawY >> 8) & 0x0f)),
      UInt8(truncatingIfNeeded: rawY),
    ]
  }

  private func v2Pair(x1: Int, y1: Int, x2: Int, y2: Int) -> [UInt8] {
    let firstX = x1 / 4, firstY = (768 - y1) / 4
    let secondX = x2 / 4, secondY = (768 - y2) / 4
    return [
      0x80 | UInt8((firstX >> 8) << 4) | UInt8((firstY >> 8) << 5) | 0x04,
      UInt8(truncatingIfNeeded: firstX),
      UInt8(truncatingIfNeeded: firstY),
      UInt8((secondX >> 8) << 4) | UInt8((secondY >> 8) << 5) | 0x02,
      UInt8(truncatingIfNeeded: secondX),
      UInt8(truncatingIfNeeded: secondY),
    ]
  }

  private func contact(_ report: [UInt8], _ slot: Int) -> [UInt8] {
    let start = 1 + slot * PS2ElantechFormat.contactBytes
    return Array(report[start..<start + PS2ElantechFormat.contactBytes])
  }

  private func position(_ contact: [UInt8]) -> (x: Int, y: Int) {
    (Int(contact[1]) | Int(contact[2]) << 8, Int(contact[3]) | Int(contact[4]) << 8)
  }

  func testTheControllerBringsUpEveryLegacyGeneration() throws {
    for version in 1...3 {
      let chip = LegacyElantechChip(hardwareVersion: version)
      let controller = try I8042Controller(ports: chip, delay: chip)
      guard case .elantechTouchpad(let information)? = controller.devices[.second] else {
        XCTFail("no Elantech touchpad for version \(version): \(controller.devices), writes \(chip.registerWrites), commands \(chip.commands)")
        continue
      }
      XCTAssertEqual(information.hardwareVersion, version)
      XCTAssertTrue(chip.scanning)
      switch version {
      case 1:
        XCTAssertEqual(information.xMaximum, 544)
        XCTAssertEqual(information.yMaximum, 352)
        XCTAssertEqual(chip.registerWrites.map(\.register), [0x10, 0x11])
        XCTAssertEqual(chip.registerWrites.map(\.value), [0x16, 0x8f])
      case 2:
        XCTAssertEqual(information.xMaximum, 1152)
        XCTAssertEqual(information.yMaximum, 768)
        XCTAssertEqual(chip.registerWrites.map(\.register), [0x10, 0x11, 0x21])
        XCTAssertEqual(chip.registerWrites.map(\.value), [0x54, 0x88, 0x60])
      default:
        XCTAssertEqual(information.xMaximum, 3071)
        XCTAssertEqual(information.yMaximum, 2047)
        XCTAssertEqual(chip.registerWrites.map(\.register), [0x10])
        XCTAssertEqual(chip.registerWrites.map(\.value), [0x0b])
      }
    }
  }

  func testLegacyDescriptorsMatchTheirReportShapes() throws {
    for version in 1...3 {
      let information = info(hardwareVersion: version)
      let layout = try HIDReportDescriptor(bytes: PS2ElantechFormat.descriptor(information))
      XCTAssertEqual(layout.kinds, [.touchpad])
      XCTAssertEqual(
        layout.shape(.input, reportID: 1)?.byteLength,
        PS2ElantechFormat.reportBytes(information) - 1)
    }
  }

  func testVersionOnePacketBecomesOneAbsoluteContact() throws {
    let information = info(hardwareVersion: 1)
    var decoder = PS2ElantechDecoder(info: information)
    let down = report(feed(&decoder, v1Packet(fingers: 1, x: 300, y: 200, buttons: 1)))
    XCTAssertEqual(down.count, PS2ElantechFormat.reportBytes(information))
    let finger = contact(down, 0)
    XCTAssertEqual(finger[0], 3)
    XCTAssertEqual(position(finger).x, 300)
    XCTAssertEqual(position(finger).y, 200)
    XCTAssertEqual(down[9], 1)
    XCTAssertEqual(down[10], 1)

    let lifted = report(feed(&decoder, v1Packet(fingers: 0, x: 300, y: 200)))
    XCTAssertEqual(contact(lifted, 0)[0], 0)
    XCTAssertEqual(lifted[9], 0)
  }

  func testTheFirmwareFingerCountIsReportedEvenWithoutThatManyPositions() throws {
    var one = PS2ElantechDecoder(info: info(hardwareVersion: 1))
    XCTAssertEqual(report(feed(&one, v1Packet(fingers: 3, x: 300, y: 200)))[9], 3)

    var two = PS2ElantechDecoder(info: info(hardwareVersion: 2))
    XCTAssertEqual(report(feed(&two, pressurePacket(fingers: 3, x: 300, y: 200)))[17], 3)

    var three = PS2ElantechDecoder(info: info(hardwareVersion: 3, xMaximum: 1152, yMaximum: 768))
    XCTAssertEqual(report(feed(&three, pressurePacket(fingers: 3, x: 300, y: 200)))[17], 3)
  }

  func testVersionOneJumpyFirmwareDropsOnlyTheFirstTwoOneFingerReports() throws {
    let information = info(hardwareVersion: 1, firmware: 0x020022)
    var decoder = PS2ElantechDecoder(info: information)
    let packet = v1Packet(fingers: 1, x: 300, y: 200)
    XCTAssertNil(feed(&decoder, packet))
    XCTAssertNil(feed(&decoder, packet))
    XCTAssertFalse(report(feed(&decoder, packet)).isEmpty)
  }

  func testVersionTwoPairBecomesTwoHalfResolutionContacts() throws {
    let information = info(hardwareVersion: 2)
    var decoder = PS2ElantechDecoder(info: information)
    let down = report(feed(&decoder, v2Pair(x1: 400, y1: 300, x2: 800, y2: 500)))
    XCTAssertEqual(down.count, PS2ElantechFormat.reportBytes(information))
    let first = contact(down, 0)
    let second = contact(down, 1)
    XCTAssertEqual(first[0], 3)
    XCTAssertEqual(second[0], 3 | 1 << 2)
    XCTAssertEqual(position(first).x, 400)
    XCTAssertEqual(position(first).y, 300)
    XCTAssertEqual(position(second).x, 800)
    XCTAssertEqual(position(second).y, 500)
    XCTAssertEqual(first[5], 127)
    XCTAssertEqual(Int(first[6]) | Int(first[7]) << 8, 7)
    XCTAssertEqual(down[17], 2)
  }

  func testVersionThreeTwoContactReportWaitsForItsTail() throws {
    let information = info(hardwareVersion: 3, xMaximum: 1152, yMaximum: 768)
    var decoder = PS2ElantechDecoder(info: information)
    let head = pressurePacket(fingers: 2, x: 300, y: 200, pressure: 0x64, width: 5)
    let tail = pressurePacket(fingers: 2, x: 700, y: 500, pressure: 0x92, width: 9, tail: true)
    XCTAssertNil(feed(&decoder, head))
    let down = report(feed(&decoder, tail))
    XCTAssertFalse(down.isEmpty)
    XCTAssertEqual(position(contact(down, 0)).x, 300)
    XCTAssertEqual(position(contact(down, 0)).y, 200)
    XCTAssertEqual(position(contact(down, 1)).x, 700)
    XCTAssertEqual(position(contact(down, 1)).y, 500)
    XCTAssertEqual(contact(down, 0)[5], 0x64)
    XCTAssertEqual(Int(contact(down, 0)[6]) | Int(contact(down, 0)[7]) << 8, 5)
    XCTAssertEqual(contact(down, 1)[5], 0x92)
    XCTAssertEqual(Int(contact(down, 1)[6]) | Int(contact(down, 1)[7]) << 8, 9)
    XCTAssertEqual(down[17], 2)
  }

  func testLegacyPacketsWithBrokenSignaturesAreDroppedWhole() throws {
    var two = PS2ElantechDecoder(info: info(hardwareVersion: 2))
    var brokenTwo = pressurePacket(fingers: 1, x: 300, y: 200)
    brokenTwo[3] = 0
    XCTAssertNil(feed(&two, brokenTwo))

    var three = PS2ElantechDecoder(info: info(hardwareVersion: 3, xMaximum: 1152, yMaximum: 768))
    var brokenThree = pressurePacket(fingers: 1, x: 300, y: 200)
    brokenThree[3] = 0x03
    XCTAssertNil(feed(&three, brokenThree))
  }
}
