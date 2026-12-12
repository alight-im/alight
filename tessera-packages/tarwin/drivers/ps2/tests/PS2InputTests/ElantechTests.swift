import HIDInput
import TarwinDeviceKit
import XCTest

@testable import PS2Input

/// A scripted 8042 with a hardware-version-4 Elantech touchpad on its
/// auxiliary port. It answers the magic knock, sliced and fast queries and
/// register-write conversation at byte level, so the controller test proves
/// the probe and bring-up order rather than reimplementing it in the
/// expectation.
private final class ElantechChip: PS2PortBackend, PS2Delay, @unchecked Sendable {
  struct Queued {
    let byte: UInt8
    let auxiliary: Bool
  }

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
  private var customNext = false
  private var customSequence: [UInt8] = []
  private(set) var commands: [UInt8] = []
  private(set) var registerWrite: [UInt8]?
  private(set) var registerWriteCount = 0
  private(set) var scanning = false
  var trackpoint = false

  private let slicedAnswers: [UInt8: [UInt8]] = [
    1: [0x06, 0x00, 0x01],  // integrated-circuit generation 6
  ]
  private let fastAnswers: [UInt8: [UInt8]] = [
    0: [0x7b, 0xff, 0xff],  // X 3071, Y 2047
    2: [0x00, 20, 12],  // 20 column traces, 12 row traces
    3: [0x12, 0x34, 0x00],  // product 0x34 for pattern zero
    4: [0x00, 0x22, 0x00],  // 31 units a millimetre each way, PS/2 only
  ]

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
    customNext = false
    customSequence = []
    registerWrite = nil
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
      scalingKnock += 1
      slicing = true
      sliceNibbles = 0
      slicedValue = 0
      if customSequence == [0x00, 0x07, 0x00, 0x01] {
        registerWrite = customSequence
        registerWriteCount += 1
        customSequence = []
      }
    case 0xe8, 0xf3: expectArgument = value
    case 0xe9:
      if scalingKnock >= 3 {
        answer([0x3c, 0x03, 0xc8])
        scalingKnock = 0
      } else if zeroResolutions >= 4 {
        answer([0x00, 0x00, 0x00])
        zeroResolutions = 0
      } else if customSequence.count == 1, let query = customSequence.first {
        if query == 2 {
          answer([trackpoint ? 0x80 : 0, 20, 12])
        } else {
          answer(fastAnswers[query] ?? [0, 0, 0])
        }
        customSequence = []
      } else {
        answer(slicedAnswers[lastSliced] ?? [0, 0, 0])
      }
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
          lastSliced = slicedValue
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

/// Version-4 Elantech packets and the precision-touchpad HID reports they
/// become. Packet bytes are assembled with the constant signature bits of
/// the real format, so validation, contact slots, weighted deltas and
/// release semantics are exercised rather than constants being restated.
final class ElantechTests: XCTestCase {
  private func info(
    clickpad: Bool = false, trackpoint: Bool = false, hardwareVersion: Int = 4
  ) -> PS2ElantechTouchpadInfo {
    PS2ElantechTouchpadInfo(
      firmwareVersion: clickpad ? 0x061001 : 0x060001,
      icVersion: 6,
      productID: 0x34,
      capabilities: 20 << 8 | 12,
      samples: 0x123400,
      crcEnabled: false,
      xResolution: 31,
      yResolution: 31,
      xMaximum: 3071,
      yMaximum: 2047,
      width: 161,
      xTraces: 20,
      yTraces: 12,
      bus: 0,
      clickpad: clickpad,
      hasMiddleButton: false,
      hasTrackpoint: trackpoint,
      hardwareVersion: hardwareVersion)
  }

  private func head(
    slot: Int, x: Int, y: Int, pressure: Int, traces: Int, buttons: UInt8 = 0
  ) -> [UInt8] {
    let rawY = 2047 - y
    return [
      UInt8(traces << 4) | buttons,
      UInt8(truncatingIfNeeded: (pressure & 0xf0) | ((x >> 8) & 0x0f)),
      UInt8(truncatingIfNeeded: x),
      UInt8((slot + 1) << 5 | 0x10 | 0x01),
      UInt8(truncatingIfNeeded: ((pressure & 0x0f) << 4) | ((rawY >> 8) & 0x0f)),
      UInt8(truncatingIfNeeded: rawY),
    ]
  }

  private func motion(
    slot: Int, dx: Int8, dy: Int8, secondSlot: Int? = nil, dx2: Int8 = 0, dy2: Int8 = 0,
    weight5: Bool = false, buttons: UInt8 = 0
  ) -> [UInt8] {
    var first = UInt8((slot + 1) << 5) | buttons
    if weight5 { first |= 0x10 }
    return [
      first,
      UInt8(bitPattern: dx),
      UInt8(bitPattern: dy),
      UInt8((secondSlot.map { $0 + 1 } ?? 0) << 5 | 0x10 | 0x02),
      UInt8(bitPattern: dx2),
      UInt8(bitPattern: dy2),
    ]
  }

  private func status(_ fingers: UInt8, buttons: UInt8 = 0) -> [UInt8] {
    [buttons, fingers, 0, 0x10, 0, 0]
  }

  /// One embedded trackpoint packet. `serviceY` is positive in the input
  /// service's screen-down direction; the sensor's own Y sign is opposite.
  /// Byte 0 carries X's sign in bit 4 and Y's in bit 5, the order the
  /// packet signatures enforce.
  private func trackpoint(dx: Int, serviceY: Int, buttons: UInt8 = 0) -> [UInt8] {
    let sensorY = -serviceY
    let xNegative = dx < 0
    let yNegative = sensorY < 0
    return [
      (xNegative ? 0x10 : 0) | (yNegative ? 0x20 : 0) | buttons,
      xNegative ? 0 : 0x80,
      yNegative ? 0 : 0x80,
      (yNegative ? 0 : 0x20) | (xNegative ? 0 : 0x10) | 0x06,
      UInt8(bitPattern: Int8(truncatingIfNeeded: dx)),
      UInt8(bitPattern: Int8(truncatingIfNeeded: sensorY)),
    ]
  }

  private func feed(_ decoder: inout PS2ElantechDecoder, _ bytes: [UInt8]) -> PS2DecoderEvent? {
    var event: PS2DecoderEvent?
    for byte in bytes { event = decoder.accept(byte) ?? event }
    return event
  }

  private func report(_ event: PS2DecoderEvent?) -> [UInt8] {
    guard case .report(let bytes)? = event else { return [] }
    return bytes
  }

  private func contact(_ report: [UInt8], _ slot: Int) -> ArraySlice<UInt8> {
    report[(1 + slot * PS2ElantechFormat.contactBytes)..<(1 + (slot + 1) * PS2ElantechFormat.contactBytes)]
  }

  func testTheControllerFindsTheTouchpadAndWritesAbsoluteMode() throws {
    let chip = ElantechChip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .elantechTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no Elantech touchpad: \(controller.devices)")
    }
    XCTAssertEqual(information.xMaximum, 3071)
    XCTAssertEqual(information.yMaximum, 2047)
    XCTAssertEqual(information.xResolution, 31)
    XCTAssertEqual(information.width, 161)
    XCTAssertEqual(information.productID, 0x34)
    XCTAssertEqual(chip.registerWrite, [0x00, 0x07, 0x00, 0x01])
    XCTAssertTrue(chip.scanning)
    XCTAssertEqual(controller.identities[.second], 0x34)
  }

  func testResumeRedetectsTheSameTouchpadAndRewritesAbsoluteMode() throws {
    let chip = ElantechChip()
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .elantechTouchpad(let before)? = controller.devices[.second] else {
      return XCTFail("no Elantech touchpad: \(controller.devices)")
    }
    try controller.suspend(wake: []).get()
    let writesBeforeSleep = chip.registerWriteCount
    let commandsBeforeSleep = chip.commands.count
    XCTAssertEqual(try controller.resume().get(), [])
    let resumedCommands = chip.commands.dropFirst(commandsBeforeSleep)
    guard let reset = resumedCommands.firstIndex(of: 0xff),
      let knock = resumedCommands.firstIndex(of: 0xe6)
    else { return XCTFail("resume did not reset and redetect the touchpad") }
    XCTAssertLessThan(reset, knock)
    XCTAssertEqual(controller.devices[.second], .elantechTouchpad(before))
    XCTAssertEqual(chip.registerWrite, [0x00, 0x07, 0x00, 0x01])
    XCTAssertEqual(chip.registerWriteCount, writesBeforeSleep + 1)
    XCTAssertTrue(chip.scanning)
  }

  func testAHeadPacketBecomesACheckedContactInItsSlot() throws {
    let information = info()
    var decoder = PS2ElantechDecoder(info: information)
    let layout = try HIDReportDescriptor(bytes: PS2ElantechFormat.descriptor(information))
    XCTAssertEqual(layout.kinds, [.touchpad])

    let down = report(feed(&decoder, head(slot: 2, x: 1000, y: 800, pressure: 0x64, traces: 4, buttons: 1)))
    XCTAssertEqual(down.count, PS2ElantechFormat.reportBytes(information))
    XCTAssertEqual(layout.shape(.input, reportID: 1)?.byteLength, down.count - 1)
    let finger = Array(contact(down, 2))
    XCTAssertEqual(finger[0], 3 | (2 << 2))
    XCTAssertEqual(Int(finger[1]) | Int(finger[2]) << 8, 1000)
    XCTAssertEqual(Int(finger[3]) | Int(finger[4]) << 8, 800)
    XCTAssertEqual(finger[5], 0x64)
    XCTAssertEqual(Int(finger[6]) | Int(finger[7]) << 8, 644)
    XCTAssertEqual(down[41], 1)
    XCTAssertEqual(down[42], 1)
  }

  func testMotionPacketsMoveOneOrTwoContactsAndStatusLiftsThem() throws {
    var decoder = PS2ElantechDecoder(info: info())
    _ = feed(&decoder, head(slot: 0, x: 1000, y: 800, pressure: 50, traces: 2))
    _ = feed(&decoder, head(slot: 1, x: 1200, y: 900, pressure: 60, traces: 3))

    // The weight bit multiplies both signed deltas by five. Positive Y
    // deltas move towards the sensor's origin, so the digitizer coordinate
    // decreases.
    let moved = report(feed(&decoder, motion(
      slot: 0, dx: 2, dy: -3, secondSlot: 1, dx2: -2, dy2: 1, weight5: true)))
    XCTAssertEqual(moved.count, PS2ElantechFormat.reportBytes(info()))
    let first = Array(contact(moved, 0))
    let second = Array(contact(moved, 1))
    XCTAssertEqual(Int(first[1]) | Int(first[2]) << 8, 1010)
    XCTAssertEqual(Int(first[3]) | Int(first[4]) << 8, 815)
    XCTAssertEqual(Int(second[1]) | Int(second[2]) << 8, 1190)
    XCTAssertEqual(Int(second[3]) | Int(second[4]) << 8, 895)
    XCTAssertEqual(moved[41], 2)

    // A status packet does not activate the contacts its mask names; head
    // packets do that. It lifts every contact absent from the mask.
    var fresh = PS2ElantechDecoder(info: info())
    let noContactYet = report(feed(&fresh, status(1)))
    XCTAssertEqual(noContactYet[41], 0)
    let lifted = report(feed(&decoder, status(1 << 1)))
    XCTAssertEqual(contact(lifted, 0).first, 0)
    XCTAssertEqual(contact(lifted, 1).first, 3 | (1 << 2))
    XCTAssertEqual(lifted[41], 1)
  }

  func testAPacketWithoutTheSignatureIsDroppedWhole() throws {
    var decoder = PS2ElantechDecoder(info: info())
    var broken = head(slot: 0, x: 1000, y: 800, pressure: 50, traces: 2)
    broken[3] = 0x21
    XCTAssertNil(feed(&decoder, broken))
    let good = report(feed(&decoder, head(slot: 0, x: 1001, y: 801, pressure: 50, traces: 2)))
    XCTAssertFalse(good.isEmpty)
    let finger = Array(contact(good, 0))
    XCTAssertEqual(Int(finger[1]) | Int(finger[2]) << 8, 1001)
  }

  func testResumeReportsEveryContactAndButtonUpOnce() throws {
    var decoder = PS2ElantechDecoder(info: info(clickpad: true))
    _ = feed(&decoder, head(slot: 3, x: 1000, y: 800, pressure: 50, traces: 2, buttons: 2))
    let lifted = report(decoder.releaseAll())
    XCTAssertFalse(lifted.isEmpty)
    XCTAssertEqual((contact(lifted, 3).first ?? 0) & 3, 0)
    XCTAssertEqual(lifted[41], 0)
    XCTAssertEqual(lifted[42], 0)
    XCTAssertNil(decoder.releaseAll())
  }

  func testATrackpointPacketBecomesOnePlainMousePacketAndNoTouchReport() throws {
    var decoder = PS2ElantechDecoder(info: info(trackpoint: true, hardwareVersion: 3))
    XCTAssertNil(feed(&decoder, trackpoint(dx: 5, serviceY: -3, buttons: 1)))
    var mouseBytes: [UInt8] = []
    while let byte = decoder.drainStick() { mouseBytes.append(byte) }
    // X positive five, Y positive three in the PS/2 wire direction, which
    // is negative three in the input service's screen-down direction.
    XCTAssertEqual(mouseBytes, [0x09, 5, 3])

    var mouse = PS2MouseDecoder(wheel: false, extraButtons: false)
    var event: PS2DecoderEvent?
    for byte in mouseBytes { event = mouse.accept(byte) ?? event }
    guard case .report(let report)? = event else { return XCTFail("no mouse report") }
    XCTAssertEqual(report, [1, 5, 0, 0xfd, 0xff, 0])
  }

  func testEveryTrackpointMovementQuadrantPassesThePacketSignatureCheck() throws {
    var decoder = PS2ElantechDecoder(info: info(trackpoint: true))
    for (dx, serviceY) in [(5, 3), (5, -3), (-5, 3), (-5, -3)] {
      XCTAssertNil(feed(&decoder, trackpoint(dx: dx, serviceY: serviceY)))
      var mouseBytes: [UInt8] = []
      while let byte = decoder.drainStick() { mouseBytes.append(byte) }
      let wireY = -serviceY
      var first: UInt8 = 0x08
      if dx < 0 { first |= 0x10 }
      if wireY < 0 { first |= 0x20 }
      XCTAssertEqual(mouseBytes, [
        first,
        UInt8(bitPattern: Int8(dx)),
        UInt8(bitPattern: Int8(wireY)),
      ])
    }
  }

  func testAContradictoryOrOutOfRangeTrackpointMovementIsDiscarded() throws {
    var decoder = PS2ElantechDecoder(info: info(trackpoint: true))
    var contradictory = trackpoint(dx: 5, serviceY: -3)
    contradictory[4] |= 0x80
    XCTAssertNil(feed(&decoder, contradictory))
    var negativeEdge = trackpoint(dx: 5, serviceY: -3)
    negativeEdge[4] = 0x80
    negativeEdge[1] = 0
    negativeEdge[0] |= 0x10
    negativeEdge[3] = 0x26
    XCTAssertNil(feed(&decoder, negativeEdge))
    var contradictoryY = trackpoint(dx: 5, serviceY: -3)
    contradictoryY[5] |= 0x80
    XCTAssertNil(feed(&decoder, contradictoryY))
    var negativeYEdge = trackpoint(dx: 5, serviceY: -3)
    negativeYEdge[5] = 0x80
    negativeYEdge[2] = 0
    negativeYEdge[0] |= 0x20
    negativeYEdge[3] = 0x16
    XCTAssertNil(feed(&decoder, negativeYEdge))
    var foreign = trackpoint(dx: 5, serviceY: -3)
    foreign[3] = 0x16
    XCTAssertNil(feed(&decoder, foreign))
    XCTAssertNil(decoder.drainStick())
  }

  func testTheControllerPublishesAnIntegratedTrackpointWhenFirmwareSaysSo() throws {
    let chip = ElantechChip()
    chip.trackpoint = true
    let controller = try I8042Controller(ports: chip, delay: chip)
    guard case .elantechTouchpad(let information)? = controller.devices[.second] else {
      return XCTFail("no Elantech touchpad: \(controller.devices)")
    }
    XCTAssertTrue(information.hasTrackpoint)
    XCTAssertEqual(
      controller.sticks[.second],
      PS2PassThroughStick(wheel: false, extraButtons: false, identity: 0))
  }

  func testTrackpointMovementReachesItsOwnRingAsMouseReports() throws {
    let chip = ElantechChip()
    chip.trackpoint = true
    let controller = try I8042Controller(ports: chip, delay: chip)
    var padListener = Listener()
    var stickListener = Listener()
    var driver = try PS2HIDDriver(
      controller: controller, port: .second, writer: padListener.memory.writer(device: 1))
    _ = try driver.attachStick(writer: stickListener.memory.writer(device: 2))

    for byte in trackpoint(dx: -20, serviceY: 7, buttons: 2) {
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
    XCTAssertEqual(mouseReports.first?[HIDUsage(page: 1, id: 0x30).rawValue], -20)
    XCTAssertEqual(mouseReports.first?[HIDUsage(page: 1, id: 0x31).rawValue], 7)
    XCTAssertEqual(mouseReports.first?[HIDUsage(page: 9, id: 2).rawValue], 1)
    XCTAssertTrue(padListener.events().isEmpty)
  }

  func testSleepLiftsAHeldTrackpointButtonOnTheStickRing() throws {
    let chip = ElantechChip()
    chip.trackpoint = true
    let controller = try I8042Controller(ports: chip, delay: chip)
    var padListener = Listener()
    var stickListener = Listener()
    var driver = try PS2HIDDriver(
      controller: controller, port: .second, writer: padListener.memory.writer(device: 1))
    _ = try driver.attachStick(writer: stickListener.memory.writer(device: 2))

    for byte in trackpoint(dx: 0, serviceY: 0, buttons: 1) {
      _ = try driver.received(byte, timestampNanoseconds: 1).get()
    }
    _ = driver.resumed(timestampNanoseconds: 2)

    let shape = try HIDReportDescriptor(bytes: PS2MouseFormat.descriptor)
    var leftButtons: [Int64] = []
    for event in stickListener.events() {
      let parsed = try HIDReport(event.report, kind: .input, descriptor: shape)
      parsed.forEachControl(in: shape) { usage, value, _ in
        if usage == HIDUsage(page: 9, id: 1) { leftButtons.append(Int64(value)) }
      }
    }
    XCTAssertEqual(leftButtons, [1, 0])
    XCTAssertTrue(padListener.events().isEmpty)
  }

  /// The whole controller driver, as DeviceKit runs it: the integrated
  /// trackpoint is published as a second Input device whose ring carries
  /// its movement while the touchpad's ring stays clean of it.
  func testTheDriverPublishesTheTrackpointAsAnInputDeviceOfItsOwn() async throws {
    let chip = ElantechChip()
    chip.trackpoint = true
    let environment = DriverTests.Environment(backend: chip, waiter: chip)
    let manager = DriverTests.Manager()
    let driver = PS2ControllerDriver(environment: environment, port: 70, firstKey: 71, secondKey: 72)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()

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

    for byte in trackpoint(dx: 5, serviceY: -3, buttons: 1) {
      chip.queue.append(ElantechChip.Queued(byte: byte, auxiliary: true))
    }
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
    var vertical: [Int64] = []
    var downs: [Int64] = []
    for event in stickEvents {
      let parsed = try HIDReport(event.report, kind: .input, descriptor: shape)
      parsed.forEachControl(in: shape) { usage, value, _ in
        if usage == HIDUsage(page: 1, id: 0x30) { positions.append(Int64(value)) }
        if usage == HIDUsage(page: 1, id: 0x31) { vertical.append(Int64(value)) }
        if usage == HIDUsage(page: 9, id: 1) { downs.append(Int64(value)) }
      }
    }
    XCTAssertEqual(positions.first, 5)
    XCTAssertEqual(vertical.first, -3)
    XCTAssertEqual(downs.first, 1)
    XCTAssertGreaterThan(environment.signals[.second] ?? 0, 0)
  }
}
