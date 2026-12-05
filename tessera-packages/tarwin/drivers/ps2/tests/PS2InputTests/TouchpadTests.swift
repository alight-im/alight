import HIDInput
import TarwinDeviceKit
import XCTest

@testable import PS2Input

/// A scripted 8042 with a Synaptics touchpad on its auxiliary port. It
/// answers the controller and the touchpad's sliced queries at byte level,
/// so the controller test below proves the probe, query order and mode
/// command rather than reimplementing them in the expectation.
private final class SynapticsChip: PS2PortBackend, PS2Delay, @unchecked Sendable {
  struct Queued {
    let byte: UInt8
    let auxiliary: Bool
  }

  var configuration: UInt8 = 0x45
  var queue: [Queued] = []
  var accesses = 0
  private var pendingController: UInt8?
  private var routeAuxiliary = false
  private var expectArgument: UInt8?
  private var zeroResolutions = 0
  private var slicing = false
  private var sliceNibbles = 0
  private var slicedValue: UInt8 = 0
  private var lastSliced: UInt8 = 0
  private(set) var mode: UInt8?
  private(set) var scanning = false

  private let queryAnswers: [UInt8: [UInt8]] = [
    0: [5, 0x47, 7],  // version 7.5, a Synaptics
    1: [0, 0, 0],
    2: [0xc0, 0x00, 0x03],  // extended, four queries, multifinger and palm
    3: [0, 0, 0x80],  // new absolute packets
    8: [12, 0x80, 12],
    9: [0, 0, 0],
    0x0a: [0, 0, 1],
    0x0c: [0, 0, 0],
  ]

  func wait(microseconds: UInt64) { accesses += 1 }

  func load8(port: UInt16) -> Result<UInt8, DriverError> {
    accesses += 1
    if port == 0x64 {
      guard let first = queue.first else { return .success(0x04) }
      return .success(0x05 | (first.auxiliary ? 0x20 : 0))
    }
    guard !queue.isEmpty else { return .success(0) }
    return .success(queue.removeFirst().byte)
  }

  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    accesses += 1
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
      // A controller without a multiplexer does not answer loopback.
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

  private func touchpad(_ value: UInt8) {
    if let command = expectArgument {
      expectArgument = nil
      answer([0xfa])
      argument(value, of: command)
      return
    }
    answer([0xfa])
    switch value {
    case 0xff:
      zeroResolutions = 0
      slicing = false
      scanning = false
      answer([0xaa, 0x00])
    case 0xf2: answer([0x00])
    case 0xe6:
      slicing = true
      sliceNibbles = 0
      slicedValue = 0
    case 0xe8, 0xf3: expectArgument = value
    case 0xe9:
      if zeroResolutions >= 4 {
        answer(queryAnswers[0]!)
        zeroResolutions = 0
      } else {
        answer(queryAnswers[lastSliced] ?? [0, 0, 0])
      }
    case 0xf4: scanning = true
    case 0xf5: scanning = false
    case 0xf6:
      zeroResolutions = 0
      slicing = false
      mode = nil
    default: break
    }
  }

  private func argument(_ value: UInt8, of command: UInt8) {
    switch command {
    case 0xe8:
      if slicing {
        slicedValue |= (value & 3) << UInt8(6 - 2 * sliceNibbles)
        sliceNibbles += 1
        if sliceNibbles == 4 {
          slicing = false
          lastSliced = slicedValue
        }
      } else {
        zeroResolutions = value == 0 ? zeroResolutions + 1 : 0
      }
    case 0xf3:
      if value == 0x14 { mode = lastSliced }
    default: break
    }
  }
}

/// Synaptics absolute-mode packets and the precision-touchpad HID reports
/// they become. The packet bytes here are bit-exact strict new absolute
/// packets, so validation, coordinate assembly and contact semantics are all
/// exercised rather than constants being restated.
final class TouchpadTests: XCTestCase {
  private func info(capabilities0c: UInt32 = 0, capabilities: UInt32? = nil) -> PS2SynapticsTouchpadInfo {
    PS2SynapticsTouchpadInfo(
      identity: 5 << 16 | 0x4700 | 7,
      model: 0x80,
      firmware: 1,
      board: 0,
      capabilities: capabilities ?? (1 << 23 | 4 << 20 | 1 << 1 | 1),
      extendedCapabilities: 0,
      capabilities0c: capabilities0c,
      capabilities10: 0,
      xResolution: 12,
      yResolution: 12,
      xMinimum: 0,
      xMaximum: 0,
      yMinimum: 0,
      yMaximum: 0)
  }

  private func packet(
    x: Int, y: Int, z: Int, w: Int, left: Bool = false, right: Bool = false
  ) -> [UInt8] {
    var bytes: [UInt8] = [0x80, 0, UInt8(truncatingIfNeeded: z), 0xc0, 0, 0]
    bytes[4] = UInt8(truncatingIfNeeded: x)
    bytes[1] |= UInt8(truncatingIfNeeded: (x >> 8) & 0x0f)
    if x & 0x1000 != 0 { bytes[3] |= 0x10 }
    bytes[5] = UInt8(truncatingIfNeeded: y)
    bytes[1] |= UInt8(truncatingIfNeeded: ((y >> 8) & 0x0f) << 4)
    if y & 0x1000 != 0 { bytes[3] |= 0x20 }
    if w & 4 != 0 { bytes[0] |= 0x10 }
    if w & 8 != 0 { bytes[0] |= 0x20 }
    if w & 2 != 0 { bytes[0] |= 0x04 }
    if w & 1 != 0 { bytes[3] |= 0x04 }
    if left { bytes[0] |= 1 }
    if right { bytes[0] |= 2 }
    return bytes
  }

  /// An advanced-gesture packet carrying one half-resolution contact.
  private func gesturePacket(x: Int, y: Int, z: Int) -> [UInt8] {
    var bytes: [UInt8] = [0x84, 0, 0, 0xc0, 0, 0x10]
    let halfX = x >> 1, halfY = y >> 1, halfZ = z >> 1
    bytes[1] = UInt8(truncatingIfNeeded: halfX)
    bytes[4] |= UInt8(truncatingIfNeeded: (halfX >> 8) & 0x0f)
    bytes[2] = UInt8(truncatingIfNeeded: halfY)
    bytes[4] |= UInt8(truncatingIfNeeded: ((halfY >> 8) & 0x0f) << 4)
    bytes[3] |= UInt8(truncatingIfNeeded: halfZ & 0x30)
    bytes[5] |= UInt8(truncatingIfNeeded: halfZ & 0x0f)
    return bytes
  }

  private func feed(_ decoder: inout PS2SynapticsDecoder, _ bytes: [UInt8]) -> PS2DecoderEvent? {
    var event: PS2DecoderEvent?
    for byte in bytes { event = decoder.accept(byte) ?? event }
    return event
  }

  private func report(_ event: PS2DecoderEvent?) -> [UInt8] {
    guard case .report(let bytes)? = event else { return [] }
    return bytes
  }

  func testTheControllerFindsTheTouchpadAndStartsAbsoluteMode() throws {
    let chip = SynapticsChip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .synapticsTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no Synaptics touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.xResolution, 12)
    XCTAssertEqual(information.yResolution, 12)
    XCTAssertTrue(information.newAbsolutePackets)
    XCTAssertTrue(information.countsFingers)
    // Absolute, high rate, firmware gestures off and width reporting on.
    XCTAssertEqual(chip.mode, 0xc5)
    XCTAssertTrue(chip.scanning)
    XCTAssertEqual(controller.identities[.second], information.product)
  }

  func testAnAbsoluteTouchPacketBecomesACheckedTouchpadContact() throws {
    let information = info()
    var decoder = PS2SynapticsDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2TouchpadFormat.descriptor(information))
    XCTAssertEqual(layout.kinds, [.touchpad])

    let down = report(feed(&decoder, packet(x: 3000, y: 2000, z: 40, w: 4, left: true)))
    XCTAssertEqual(down.count, PS2TouchpadFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    XCTAssertEqual(down[1], 3)  // confident tip, contact zero
    XCTAssertEqual(Int(down[2]) | Int(down[3]) << 8, 3000)
    XCTAssertEqual(Int(down[4]) | Int(down[5]) << 8, 3856)  // Y runs the other way
    XCTAssertEqual(down[6], 40)
    XCTAssertEqual(down[7], 4)
    XCTAssertEqual(down[8], 1)  // one contact
    XCTAssertEqual(down[9] & 3, 1)  // left down, right up

    // Pressure between the two thresholds keeps the tip down; pressure below
    // the low one lifts it and the contact count goes to zero.
    _ = feed(&decoder, packet(x: 3001, y: 2001, z: 27, w: 4, left: true))
    let held = report(feed(&decoder, packet(x: 3001, y: 2001, z: 27, w: 4, left: true)))
    XCTAssertEqual(held[1] & 2, 2)
    let up = report(feed(&decoder, packet(x: 3001, y: 2001, z: 0, w: 4)))
    XCTAssertEqual(up[1] & 3, 0)
    XCTAssertEqual(up[8], 0)
    XCTAssertEqual(up[9] & 3, 0)
  }

  func testAdvancedGesturePacketsSupplyTheSecondContact() throws {
    let information = info(capabilities0c: 1 << 19)
    var decoder = PS2SynapticsDecoder(info: information)
    XCTAssertNil(feed(&decoder, gesturePacket(x: 4200, y: 1800, z: 50)))
    let two = report(feed(&decoder, packet(x: 2600, y: 2500, z: 45, w: 0)))
    XCTAssertEqual(two.count, PS2TouchpadFormat.reportBytes(information))
    let layout = try HIDReportDescriptor(bytes: PS2TouchpadFormat.descriptor(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, two.count - 1)

    // Semi-multi-touch cannot pair coordinates: it is the opposing corners
    // of the box around the contacts, each with a stable contact number.
    XCTAssertEqual(two[1], 3)
    XCTAssertEqual(Int(two[2]) | Int(two[3]) << 8, 2600)
    XCTAssertEqual(Int(two[4]) | Int(two[5]) << 8, 4056)
    XCTAssertEqual(two[8], 7)
    XCTAssertEqual(Int(two[9]) | Int(two[10]) << 8, 4200)
    XCTAssertEqual(Int(two[11]) | Int(two[12]) << 8, 3356)
    XCTAssertEqual(two[15], 2)
  }

  func testMultifingerWidthBecomesTheContactCountAndPalmWidth() throws {
    var decoder = PS2SynapticsDecoder(info: info())
    let three = report(feed(&decoder, packet(x: 3000, y: 2000, z: 45, w: 1)))
    XCTAssertEqual(three[8], 3)
    XCTAssertEqual(three[7], 5)
    let palm = report(feed(&decoder, packet(x: 3000, y: 2000, z: 45, w: 11)))
    XCTAssertEqual(palm[8], 1)
    XCTAssertEqual(palm[7], 11)
  }

  func testAByteThatBreaksThePacketFormCostsThePartialPacket() throws {
    var decoder = PS2SynapticsDecoder(info: info())
    let good = packet(x: 2600, y: 1800, z: 40, w: 4)
    for byte in good.dropLast(3) { XCTAssertNil(decoder.accept(byte)) }
    // Byte three must have its two high bits set. This one cannot be the
    // packet's fourth byte, so no report is made from the shifted tail.
    XCTAssertNil(decoder.accept(0))
    XCTAssertNil(decoder.accept(good[4]))
    XCTAssertNil(decoder.accept(good[5]))
    let whole = report(feed(&decoder, packet(x: 2601, y: 1801, z: 40, w: 4)))
    XCTAssertEqual(Int(whole[2]) | Int(whole[3]) << 8, 2601)
  }

  func testResumeReportsEveryContactAndButtonUpOnce() throws {
    var decoder = PS2SynapticsDecoder(info: info())
    _ = feed(&decoder, packet(x: 3000, y: 2000, z: 40, w: 4, left: true))
    let lifted = report(decoder.releaseAll())
    XCTAssertFalse(lifted.isEmpty)
    XCTAssertEqual(lifted[1] & 3, 0)
    XCTAssertEqual(lifted[8], 0)
    XCTAssertEqual(lifted[9], 0)
    XCTAssertNil(decoder.releaseAll())
  }
}
