import HIDInput
import TarwinDeviceKit
import XCTest

@testable import PS2Input

/// A standard PS/2 mouse behind the touchpad's pass-through port: a state
/// machine for the bytes tunnelled to it, answering as a directly attached
/// mouse would. `capable` says the stick unlocks the wheel and five-button
/// forms for the rate sequences; a plain stick never does.
final class StickMouse {
  var scanning = false
  private(set) var identity: UInt8 = 0
  let capable: Bool
  private var rates: [UInt8] = []
  private var expectArgument: UInt8?

  init(capable: Bool) { self.capable = capable }

  /// The packet form the probe leaves the stick in: four bytes once a
  /// wheel form answered, three otherwise.
  var packetBytes: Int { identity == 0 ? 3 : 4 }

  /// One byte tunnelled to the stick; what it answers, in order.
  func write(_ byte: UInt8) -> [UInt8] {
    if let command = expectArgument {
      expectArgument = nil
      if command == 0xf3 {
        rates.append(byte)
        if rates.count > 3 { rates.removeFirst() }
        if capable, rates == [200, 100, 80] { identity = 3 }
        if capable, rates == [200, 200, 80], identity == 3 { identity = 4 }
      }
      return [0xfa]
    }
    switch byte {
    case 0xff:
      rates = []
      identity = 0
      scanning = false
      return [0xfa, 0xaa, 0x00]
    case 0xf2: return [0xfa, identity]
    case 0xf3, 0xe8:
      expectArgument = byte
      return [0xfa]
    case 0xf4:
      scanning = true
      return [0xfa]
    case 0xf5:
      scanning = false
      return [0xfa]
    case 0xf6:
      rates = []
      identity = 0
      scanning = false
      return [0xfa]
    default: return [0xfa]
    }
  }
}

/// A scripted 8042 with a Synaptics touchpad on its auxiliary port. It
/// answers the controller and the touchpad's sliced queries at byte level,
/// so the controller test below proves the probe, query order and mode
/// command rather than reimplementing them in the expectation. With
/// `stick` set the pad has the pass-through capability and the stick
/// behind it: the sliced byte of a client-command rate is tunnelled to the
/// stick, whose answers arrive bare while the pad is in its relative mode
/// and wrapped in pass-through packets once absolute.
private final class SynapticsChip: PS2PortBackend, PS2Delay, @unchecked Sendable {
  struct Queued {
    let byte: UInt8
    let auxiliary: Bool
  }

  var configuration: UInt8 = 0x45
  var queue: [Queued] = []
  var accesses = 0
  /// The pad's pass-through capability; `stick` is what is plugged into it,
  /// which can be nothing.
  var passThrough = false
  var stick: StickMouse?
  private var stickPending: [UInt8] = []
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

  private var queryAnswers: [UInt8: [UInt8]] {
    var answers: [UInt8: [UInt8]] = [
      0: [5, 0x47, 7],  // version 7.5, a Synaptics
      1: [0, 0, 0],
      2: [0xc0, 0x00, 0x03],  // extended, four queries, multifinger and palm
      3: [0, 0, 0x80],  // new absolute packets
      8: [12, 0x80, 12],
      9: [0, 0, 0],
      0x0a: [0, 0, 1],
      0x0c: [0, 0, 0],
    ]
    if passThrough { answers[2] = [0xc0, 0x00, 0x83] }  // pass-through bit
    return answers
  }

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
      // The client-command rate tunnels the sliced byte to the stick.
      if value == 0x28, let stick {
        for byte in stick.write(lastSliced) { emitStick(byte) }
      }
    default: break
    }
  }

  /// One byte the stick sends. While the pad is in its relative mode the
  /// byte is bare in the stream; the absolute mode wraps every whole guest
  /// packet in one pass-through packet.
  private func emitStick(_ byte: UInt8) {
    guard let stick, mode != nil, mode! & 0x80 != 0 else {
      answer([byte])
      return
    }
    stickPending.append(byte)
    guard stickPending.count == stick.packetBytes else { return }
    wrapStickPacket(stickPending)
    stickPending = []
  }

  /// One whole guest packet wrapped in the absolute stream: the first byte
  /// at position 1, the second and third at positions 4 and 5, the fourth
  /// of a four-byte client at position 2.
  private func wrapStickPacket(_ guest: [UInt8]) {
    var wrapped: [UInt8] = [0x84, guest[0], 0, 0xc4, guest[1], guest[2]]
    if guest.count > 3 { wrapped[2] = guest[3] }
    answer(wrapped)
  }

  /// Injects one stick movement, as the hardware would send it: bare in
  /// the pad's relative mode, wrapped once absolute.
  func moveStick(dx: Int, dy: Int, buttons: UInt8 = 0, wheel: Int = 0) {
    guard let stick else { return }
    var first: UInt8 = 0x08 | (buttons & 7)
    var x = dx, y = dy
    if x < 0 { first |= 0x10; x += 256 }
    if y < 0 { first |= 0x20; y += 256 }
    if x > 255 { first |= 0x40; x = 0 }
    if y > 255 { first |= 0x80; y = 0 }
    var guest: [UInt8] = [first, UInt8(truncatingIfNeeded: x), UInt8(truncatingIfNeeded: y)]
    if stick.packetBytes == 4 {
      var fourth = UInt8(bitPattern: Int8(truncatingIfNeeded: wheel))
      if stick.identity == 4 {
        fourth = UInt8(truncatingIfNeeded: wheel & 0x0f)
      }
      guest.append(fourth)
    }
    if mode != nil, mode! & 0x80 != 0 {
      wrapStickPacket(guest)
    } else {
      answer(guest)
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

  // MARK: The pass-through pointing stick

  /// Pass-through capability bit set in the info the decoder tests use.
  private func passThroughInfo() -> PS2SynapticsTouchpadInfo {
    PS2SynapticsTouchpadInfo(
      identity: 5 << 16 | 0x4700 | 7,
      model: 0x80,
      firmware: 1,
      board: 0,
      capabilities: 1 << 23 | 4 << 20 | 1 << 7 | 1 << 1 | 1,
      extendedCapabilities: 0,
      capabilities0c: 0,
      capabilities10: 0,
      xResolution: 12,
      yResolution: 12,
      xMinimum: 0,
      xMaximum: 0,
      yMinimum: 0,
      yMaximum: 0)
  }

  /// One pass-through packet wrapping the given guest bytes, padded to the
  /// three positions a three-byte client uses.
  private func passThroughPacket(_ guest: [UInt8]) -> [UInt8] {
    var wrapped: [UInt8] = [0x84, guest[0], 0, 0xc4, guest[1], guest[2]]
    if guest.count > 3 { wrapped[2] = guest[3] }
    return wrapped
  }

  func testTheControllerProbesTheStickAndNamesItsFormInTheClientBit() throws {
    let chip = SynapticsChip()
    chip.passThrough = true
    chip.stick = StickMouse(capable: true)
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .synapticsTouchpad = controller.devices[.second] else {
      return XCTFail("no Synaptics touchpad: \(controller.devices)")
    }
    // A capable stick answers the wheel sequence and then the five-button
    // one: its form is four bytes, which the pad's mode must say.
    XCTAssertEqual(
      controller.sticks[.second],
      PS2PassThroughStick(wheel: true, extraButtons: true, identity: 4))
    XCTAssertEqual(chip.mode, 0xc5 | 0x02)
    XCTAssertTrue(chip.stick?.scanning == true)
  }

  func testAPlainStickKeepsTheModeByteOfAThreeByteClient() throws {
    let chip = SynapticsChip()
    chip.passThrough = true
    chip.stick = StickMouse(capable: false)
    let controller = try I8042Controller(ports: chip, delay: chip)
    XCTAssertEqual(
      controller.sticks[.second],
      PS2PassThroughStick(wheel: false, extraButtons: false, identity: 0))
    XCTAssertEqual(chip.mode, 0xc5)
  }

  func testThePadComesUpAloneWhenNothingAnswersOnThePassThroughPort() throws {
    let chip = SynapticsChip()
    chip.passThrough = true
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .synapticsTouchpad = controller.devices[.second] else {
      return XCTFail("no Synaptics touchpad: \(controller.devices)")
    }
    XCTAssertNil(controller.sticks[.second])
    XCTAssertEqual(chip.mode, 0xc5)
    XCTAssertTrue(chip.scanning)
  }

  func testAPadWithoutTheCapabilityIsNotProbedForAStick() throws {
    let chip = SynapticsChip()
    let accesses = chip.accesses
    let controller = try I8042Controller(ports: chip, delay: chip)
    XCTAssertNil(controller.sticks[.second])
    // No client-command rate ever went to the pad: its mode commit is the
    // one plain form the stickless path has always used.
    XCTAssertEqual(chip.mode, 0xc5)
    XCTAssertGreaterThan(chip.accesses, accesses)
  }

  func testPassThroughPacketsAreUnwrappedInGuestOrder() throws {
    var decoder = PS2SynapticsDecoder(info: passThroughInfo())
    // A three-byte guest packet: positions 1, 4 and 5 in guest order.
    XCTAssertNil(feed(&decoder, passThroughPacket([0x0b, 0x05, 0xfa])))
    var bytes: [UInt8] = []
    while let byte = decoder.drainStick() { bytes.append(byte) }
    XCTAssertEqual(bytes, [0x0b, 0x05, 0xfa])
    XCTAssertNil(decoder.drainStick())
    // The wrapped bytes are never a touch contact of the pad's own.
  }

  func testAFourByteClientUnwrapsItsFourthByteFromPositionTwo() throws {
    var decoder = PS2SynapticsDecoder(info: passThroughInfo(), fourByteClient: true)
    XCTAssertNil(feed(&decoder, passThroughPacket([0x09, 0x02, 0x03, 0x71])))
    var bytes: [UInt8] = []
    while let byte = decoder.drainStick() { bytes.append(byte) }
    XCTAssertEqual(bytes, [0x09, 0x02, 0x03, 0x71])
  }

  func testASticklessPadNeverUnwrapsPassThroughBytes() throws {
    // Without the capability the same bytes are the pad's own noise rather
    // than a stick: nothing is ever unwrapped for a stick that cannot exist.
    var decoder = PS2SynapticsDecoder(info: info())
    _ = feed(&decoder, passThroughPacket([0x0b, 0x05, 0xfa]))
    XCTAssertNil(decoder.drainStick())
  }

  func testStickMovementReachesItsOwnRingAsMouseReports() throws {
    let chip = SynapticsChip()
    chip.passThrough = true
    chip.stick = StickMouse(capable: true)
    let controller = try I8042Controller(ports: chip, delay: chip)
    var padListener = Listener()
    var stickListener = Listener()
    var driver = try PS2HIDDriver(
      controller: controller, port: .second, writer: padListener.memory.writer(device: 1))
    _ = try driver.attachStick(writer: stickListener.memory.writer(device: 2))

    // Movement with the left button down: one wrapped packet in, one mouse
    // report on the stick's ring and nothing on the touchpad's.
    chip.moveStick(dx: 5, dy: -3, buttons: 1)
    let polled = try controller.poll().get()
    XCTAssertFalse(polled.isEmpty)
    for (port, byte) in polled {
      XCTAssertEqual(port, .second)
      _ = try driver.received(byte, timestampNanoseconds: 1).get()
    }
    let shape = try HIDReportDescriptor(bytes: PS2MouseFormat.descriptor)
    var mouseReports: [[UInt32: Int64]] = []
    for event in stickListener.events() {
      let parsed = try HIDReport(event.report, kind: .input, descriptor: shape)
      var values: [UInt32: Int64] = [:]
      parsed.forEachControl(in: shape) { usage, value, _ in values[usage.rawValue] = Int64(value) }
      mouseReports.append(values)
    }
    XCTAssertEqual(mouseReports.count, 1)
    XCTAssertEqual(mouseReports.first?[HIDUsage(page: 1, id: 0x30).rawValue], 5)
    XCTAssertEqual(mouseReports.first?[HIDUsage(page: 1, id: 0x31).rawValue], 3)
    XCTAssertEqual(mouseReports.first?[HIDUsage(page: 9, id: 1).rawValue], 1)
    XCTAssertTrue(padListener.events().isEmpty)
  }

  func testAWheeledStickCarriesItsWheelByteThroughTheWrap() throws {
    let chip = SynapticsChip()
    chip.passThrough = true
    chip.stick = StickMouse(capable: true)
    let controller = try I8042Controller(ports: chip, delay: chip)
    var stickListener = Listener()
    var driver = try PS2HIDDriver(
      controller: controller, port: .second, writer: RingMemory().writer(device: 1))
    _ = try driver.attachStick(writer: stickListener.memory.writer(device: 2))
    chip.moveStick(dx: 0, dy: 0, buttons: 1, wheel: -1)
    for (port, byte) in try controller.poll().get() where port == .second {
      _ = try driver.received(byte, timestampNanoseconds: 1).get()
    }
    let shape = try HIDReportDescriptor(bytes: PS2MouseFormat.descriptor)
    var wheels: [Int64] = []
    for event in stickListener.events() {
      let parsed = try HIDReport(event.report, kind: .input, descriptor: shape)
      parsed.forEachControl(in: shape) { usage, value, _ in
        if usage == HIDUsage(page: 1, id: 0x38) { wheels.append(Int64(value)) }
      }
    }
    XCTAssertEqual(wheels, [1])
  }

  func testResumeDropsAHalfReadPassThroughPacket() throws {
    let chip = SynapticsChip()
    chip.passThrough = true
    chip.stick = StickMouse(capable: false)
    let controller = try I8042Controller(ports: chip, delay: chip)
    var stickListener = Listener()
    var driver = try PS2HIDDriver(
      controller: controller, port: .second, writer: RingMemory().writer(device: 1))
    _ = try driver.attachStick(writer: stickListener.memory.writer(device: 2))
    // Three bytes of one wrapping packet, then sleep: the partial packet
    // must not join the movement the stick sends after it.
    chip.moveStick(dx: 9, dy: 9)
    let first = try controller.poll().get()
    XCTAssertEqual(first.count, 6)
    for (port, byte) in first.prefix(3) where port == .second {
      _ = try driver.received(byte, timestampNanoseconds: 1).get()
    }
    _ = driver.resumed(timestampNanoseconds: 1)
    // The sleep switched the port off: the rest of the partial packet
    // never arrives.
    chip.queue = []
    chip.moveStick(dx: 2, dy: 0)
    for (port, byte) in try controller.poll().get() where port == .second {
      _ = try driver.received(byte, timestampNanoseconds: 1).get()
    }
    let shape = try HIDReportDescriptor(bytes: PS2MouseFormat.descriptor)
    var positions: [Int64] = []
    for event in stickListener.events() {
      let parsed = try HIDReport(event.report, kind: .input, descriptor: shape)
      parsed.forEachControl(in: shape) { usage, value, _ in
        if usage == HIDUsage(page: 1, id: 0x30) { positions.append(Int64(value)) }
      }
    }
    // The only movement ever reported is the whole post-sleep packet's two.
    XCTAssertEqual(positions, [2])
  }
  /// The whole controller driver, as DeviceKit runs it: the stick behind a
  /// pass-through touchpad is published as a second Input device whose ring
  /// carries its movement while the pad's ring stays clean of it.
  func testTheDriverPublishesTheStickAsAnInputDeviceOfItsOwn() async throws {
    let chip = SynapticsChip()
    chip.passThrough = true
    chip.stick = StickMouse(capable: true)
    let environment = DriverTests.Environment(backend: chip, waiter: chip)
    let manager = DriverTests.Manager()
    let driver = PS2ControllerDriver(environment: environment, port: 70, firstKey: 71, secondKey: 72)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()

    // The pad and the stick are both Input children of the controller, on
    // distinct addresses of the same port, each with a ring of its own.
    let padNode = try XCTUnwrap(manager.child("touchpad"))
    let stickNode = try XCTUnwrap(manager.child("mouse"))
    XCTAssertEqual(manager.families[padNode], "Input")
    XCTAssertEqual(manager.families[stickNode], "Input")
    XCTAssertEqual(manager.children[padNode]?.busLocalAddress, [1])
    XCTAssertEqual(manager.children[stickNode]?.busLocalAddress, [1, 1])
    XCTAssertEqual(environment.streams[.second]?.count, 2)
    _ = try manager.endpoint("mouse")
    // Reading the empty stick ring first leaves its consumer idle, so the
    // report below proves the driver wakes the input service rather than
    // only leaving bytes for a poll.
    XCTAssertTrue(environment.streams[.second]![1].events().isEmpty)

    chip.moveStick(dx: 5, dy: -3, buttons: 1)
    var quiet = 0
    while quiet < 3 {
      let status = try chip.load8(port: 0x64).get()
      guard status & 1 != 0 else {
        quiet += 1
        continue
      }
      driver.interruptDelivered(port: status & 0x20 != 0 ? .second : .first)
      quiet = 0
    }

    let padEvents = environment.streams[.second]![0].events()
    let stickEvents = environment.streams[.second]![1].events()
    XCTAssertTrue(padEvents.isEmpty)
    XCTAssertFalse(stickEvents.isEmpty)
    let shape = try HIDReportDescriptor(bytes: PS2MouseFormat.descriptor)
    var positions: [Int64] = []
    var downs: [Int64] = []
    for event in stickEvents {
      let parsed = try HIDReport(event.report, kind: .input, descriptor: shape)
      parsed.forEachControl(in: shape) { usage, value, _ in
        if usage == HIDUsage(page: 1, id: 0x30) { positions.append(Int64(value)) }
        if usage == HIDUsage(page: 9, id: 1) { downs.append(Int64(value)) }
      }
    }
    XCTAssertEqual(positions.first, 5)
    XCTAssertEqual(downs.first, 1)
    XCTAssertGreaterThan(environment.signals[.second] ?? 0, 0)
  }
}
