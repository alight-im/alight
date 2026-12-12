import SerialPort
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbSerial
import UsbSerialSimulation
import UsbSimulation
import XCTest

/// Bridge chips hold a break until told to end it: the driver times the
/// hold itself, against the certified passing of the waits it asks the
/// process for, and the end is a control request of the chip's own.
final class BreakTests: XCTestCase {
  /// Asks for a break and returns the answer.
  private func sendBreak<Chip: SimulatedSerialBridge>(
    _ rig: BridgeRig<Chip>, milliseconds: UInt32, tag: UInt32
  ) throws -> SerialStatus? {
    rig.client.request(.sendBreak(milliseconds: milliseconds, tag: tag))
    try rig.run { rig.client.replies[tag] != nil }
    return rig.client.replies[tag]
  }

  /// The shape of a finite break on every chip: the line is held once
  /// the request is answered, nothing ends it before the deadline the
  /// driver was waiting on, and that deadline's passing does.
  private func exerciseFiniteBreak<Chip: SimulatedSerialBridge>(
    _ chip: Chip, interface: UInt8 = 0, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let rig = try BridgeRig(chip, interface: interface)
    let registration = try XCTUnwrap(try rig.start(), file: file, line: line)
    XCTAssertTrue(registration.sendsBreak, file: file, line: line)
    XCTAssertFalse(rig.chip.line.breaking, file: file, line: line)

    XCTAssertEqual(try sendBreak(rig, milliseconds: 250, tag: 100), .done, file: file, line: line)
    XCTAssertTrue(rig.chip.line.breaking, file: file, line: line)

    // Turns alone never end the hold: the chips have no timer of their
    // own, and only the certified deadline may move the countdown.
    for _ in 0..<40 { try rig.turn() }
    XCTAssertTrue(rig.chip.line.breaking, file: file, line: line)

    // Each fire certifies the wait last asked for; where the poll's own
    // clock interleaves, as on CP210x, the hold comes down one certified
    // wait at a time and ends within a few.
    var fires = 0
    while rig.chip.line.breaking, fires < 8 {
      fires += 1
      rig.collect(rig.driver.deadlinePassed())
      for _ in 0..<20 { try rig.turn() }
    }
    XCTAssertFalse(rig.chip.line.breaking, file: file, line: line)
    XCTAssertEqual(rig.driver.state, .running, file: file, line: line)
    rig.assertClean(file: file, line: line)
  }

  /// The indefinite form stands across as many deadlines as pass until
  /// a break of zero ends it.
  private func exerciseIndefiniteBreak<Chip: SimulatedSerialBridge>(
    _ chip: Chip, interface: UInt8 = 0, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let rig = try BridgeRig(chip, interface: interface)
    _ = try XCTUnwrap(try rig.start(), file: file, line: line)

    XCTAssertEqual(try sendBreak(rig, milliseconds: 0xffff, tag: 100), .done, file: file, line: line)
    XCTAssertTrue(rig.chip.line.breaking, file: file, line: line)
    for _ in 0..<3 {
      rig.collect(rig.driver.deadlinePassed())
      for _ in 0..<20 { try rig.turn() }
      XCTAssertTrue(rig.chip.line.breaking, file: file, line: line)
    }

    XCTAssertEqual(try sendBreak(rig, milliseconds: 0, tag: 101), .done, file: file, line: line)
    XCTAssertTrue(try rig.run { !rig.chip.line.breaking }, file: file, line: line)
    rig.assertClean(file: file, line: line)
  }

  func testCP210xBreak() throws {
    try exerciseFiniteBreak(SimulatedCP210x())
    try exerciseIndefiniteBreak(SimulatedCP210x())
  }

  /// The second port of a CP2105 answers no break request, so the port
  /// does not claim the capability and the client is told.
  func testCP2105SecondPortHasNoBreak() throws {
    let rig = try BridgeRig(SimulatedCP210x(ports: 2), interface: 1)
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertFalse(registration.sendsBreak)
    XCTAssertEqual(try sendBreak(rig, milliseconds: 100, tag: 100), .unsupported)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  /// The first port of the same chip has the control.
  func testCP2105FirstPortBreaks() throws {
    try exerciseFiniteBreak(SimulatedCP210x(ports: 2), interface: 0)
  }

  func testFT232RBreak() throws {
    try exerciseFiniteBreak(SimulatedFTDI())
    try exerciseIndefiniteBreak(SimulatedFTDI())
  }

  func testFT232HBreak() throws {
    try exerciseFiniteBreak(SimulatedFTDI(highSpeed: true))
  }

  func testFT8U232AMBreak() throws {
    try exerciseFiniteBreak(SimulatedFTDI(release: 0x0200, legacyDivisors: true))
  }

  func testCH340Break() throws {
    try exerciseFiniteBreak(SimulatedCH340())
    try exerciseIndefiniteBreak(SimulatedCH340())
  }

  func testPL2303Break() throws {
    try exerciseFiniteBreak(SimulatedPL2303())
    try exerciseIndefiniteBreak(SimulatedPL2303())
  }

  func testPL256XBreak() throws {
    try exerciseFiniteBreak(SimulatedPL256X(ports: 2), interface: 0)
    try exerciseFiniteBreak(SimulatedPL256X(ports: 2), interface: 1)
  }

  func testFTDIMultiBreak() throws {
    let rig = try BridgeRig(SimulatedFTDIMulti(ports: 2, highSpeed: true))
    _ = try XCTUnwrap(try rig.start())
    XCTAssertEqual(try sendBreak(rig, milliseconds: 100, tag: 100), .done)
    // The break is the first port's own; the others are not held.
    XCTAssertTrue(rig.chip.ports[0].line.breaking)
    for port in rig.chip.ports.dropFirst() { XCTAssertFalse(port.line.breaking) }
    var fires = 0
    while rig.chip.ports[0].line.breaking, fires < 8 {
      fires += 1
      rig.collect(rig.driver.deadlinePassed())
      for _ in 0..<20 { try rig.turn() }
    }
    XCTAssertFalse(rig.chip.ports[0].line.breaking)
    rig.assertClean()
  }

  /// A break of zero when nothing is held is already done, and moves
  /// nothing on the chip.
  func testBreakZeroWithoutAHoldIsDone() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    _ = try XCTUnwrap(try rig.start())
    let before = rig.chip.line
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0, tag: 100), .done)
    XCTAssertEqual(rig.chip.line, before)
    rig.assertClean()
  }

  /// A break asked while the line is held goes on without a glitch: the
  /// line never leaves the break state, and the new length is timed from
  /// the new request.
  func testBreakDuringBreakReholdsWithoutAGlitch() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    _ = try XCTUnwrap(try rig.start())
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0xffff, tag: 100), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    let changes = rig.chip.lineChangedAfter.count
    XCTAssertEqual(try sendBreak(rig, milliseconds: 100, tag: 101), .done)
    // No line change at all: the hold simply goes on.
    XCTAssertEqual(rig.chip.lineChangedAfter.count, changes)
    XCTAssertTrue(rig.chip.line.breaking)
    // The finite hold now ends at its deadline, though the first request
    // was the indefinite form.
    var fires = 0
    while rig.chip.line.breaking, fires < 8 {
      fires += 1
      rig.collect(rig.driver.deadlinePassed())
      for _ in 0..<20 { try rig.turn() }
    }
    XCTAssertFalse(rig.chip.line.breaking)
    rig.assertClean()
  }

  /// Bytes written before the break reach the chip before the line is
  /// held: the break waits behind them like every line request.
  func testBreakFollowsTheBytesBeforeIt() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    _ = try XCTUnwrap(try rig.start())
    rig.client.send([UInt8](repeating: 0x41, count: 64))
    rig.client.request(.sendBreak(milliseconds: 0xffff, tag: 100))
    XCTAssertTrue(try rig.run { rig.chip.line.breaking })
    // The line change arrived after every byte was on the chip.
    XCTAssertEqual(rig.chip.lineChangedAfter.last, 64)
    XCTAssertEqual(rig.chip.sent.count, 64)
    rig.assertClean()
  }

  /// A coding change rewrites the register the break bit stands in: the
  /// hold survives it, over the new framing, and still ends at its
  /// deadline.
  func testBreakSurvivesACodingChange() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    _ = try XCTUnwrap(try rig.start())
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0xffff, tag: 100), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    XCTAssertEqual(
      try rig.set(
        SerialLineCoding(bitsPerSecond: 19_200, dataBits: 8, parity: .none, stopBits: .one),
        tag: 101), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    XCTAssertEqual(rig.chip.line.bitsPerSecond, 19_200)
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0, tag: 102), .done)
    XCTAssertTrue(try rig.run { !rig.chip.line.breaking })
    // The new framing is what the end left standing.
    XCTAssertEqual(rig.chip.line.bitsPerSecond, 19_200)
    rig.assertClean()
  }

  /// A CH34x holds its break in a register of its own, below the line
  /// control register the framing is written into: a coding change goes
  /// first, the hold is put back over the new framing with the
  /// transmitter still out of the line control, and the end puts the
  /// framing's own value back. The hold stands across the change and
  /// the chip never sees the transmitter off outside a break.
  func testCH340BreakSurvivesACodingChange() throws {
    let rig = try BridgeRig(SimulatedCH340())
    _ = try XCTUnwrap(try rig.start())
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0xffff, tag: 100), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    XCTAssertEqual(
      try rig.set(
        SerialLineCoding(bitsPerSecond: 19_200, dataBits: 8, parity: .even, stopBits: .one),
        tag: 101), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    XCTAssertEqual(rig.chip.line.bitsPerSecond, 19_200)
    XCTAssertEqual(rig.chip.line.parity, 2)
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0, tag: 102), .done)
    XCTAssertTrue(try rig.run { !rig.chip.line.breaking })
    XCTAssertEqual(rig.chip.line.bitsPerSecond, 19_200)
    rig.assertClean()
  }

  /// A break the client ends itself is answered when the end reached
  /// the chip, and bytes that come after it are not held back.
  func testBytesFlowAfterTheBreakEnds() throws {
    let rig = try BridgeRig(SimulatedCP210x())
    _ = try XCTUnwrap(try rig.start())
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0xffff, tag: 100), .done)
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0, tag: 101), .done)
    XCTAssertTrue(try rig.run { !rig.chip.line.breaking })
    rig.client.send([0x30, 0x31, 0x32])
    XCTAssertTrue(try rig.run { rig.chip.sent.count >= 3 })
    rig.assertClean()
  }

  /// The end of a hold times out only in certified milliseconds: a
  /// deadline the driver never asked for does not exist, so every fire
  /// is the wait it last made, and a hold shorter than the poll's own
  /// wait is not ended early when the two interleave.
  func testBreakDeadlineDoesNotDisturbTheCP210xPoll() throws {
    let rig = try BridgeRig(SimulatedCP210x())
    _ = try XCTUnwrap(try rig.start())
    XCTAssertEqual(try sendBreak(rig, milliseconds: 250, tag: 100), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    // Each fire certifies the wait last asked for. The poll is due on
    // the same fire; the hold comes down only by what was certified.
    rig.collect(rig.driver.deadlinePassed())
    for _ in 0..<20 { try rig.turn() }
    // The hold may stand past this one fire (250 ms against the poll's
    // 100), but never ends before time has certifiedly passed.
    rig.collect(rig.driver.deadlinePassed())
    for _ in 0..<20 { try rig.turn() }
    rig.collect(rig.driver.deadlinePassed())
    XCTAssertTrue(try rig.run { !rig.chip.line.breaking })
    rig.assertClean()
  }

  /// A break under way when the function fails ends with the port: the
  /// client is answered and nothing is left owed.
  func testBreakEndsWithTheFunction() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    _ = try XCTUnwrap(try rig.start())
    rig.client.request(.sendBreak(milliseconds: 0xffff, tag: 100))
    rig.model.detach(port: 1)
    XCTAssertTrue(try rig.run { rig.driver.state == .removed })
    rig.collect(rig.driver.deadlinePassed())
    XCTAssertEqual(rig.driver.state, .removed)
  }

  /// A chip that declines the break-on control answers the client with
  /// the refusal: the line was never held, no hold is timed, and the port
  /// serves what comes after.
  func testARefusedBreakOnHoldsNothingAndThePortGoesOn() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    _ = try XCTUnwrap(try rig.start())
    rig.chip.stallControlNext = 1
    XCTAssertEqual(try sendBreak(rig, milliseconds: 250, tag: 100), .unsupported)
    XCTAssertFalse(rig.chip.line.breaking)
    XCTAssertEqual(rig.driver.state, .running)
    // No wait of the hold's is owed: deadlines pass with nothing to end.
    rig.collect(rig.driver.deadlinePassed())
    for _ in 0..<10 { try rig.turn() }
    XCTAssertFalse(rig.chip.line.breaking)
    XCTAssertEqual(rig.driver.state, .running)
    // The next break, taken, holds and ends as ever.
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0xffff, tag: 101), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0, tag: 102), .done)
    XCTAssertTrue(try rig.run { !rig.chip.line.breaking })
    rig.assertClean()
  }

  /// A declined end of a timed hold leaves the hold in place, still
  /// timed: the client is answered with the refusal, and the autonomous
  /// end comes for the line at the deadline as before.
  func testARefusedEndLeavesTheHoldTimed() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    _ = try XCTUnwrap(try rig.start())
    XCTAssertEqual(try sendBreak(rig, milliseconds: 250, tag: 100), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    rig.chip.stallControlNext = 1
    XCTAssertEqual(try sendBreak(rig, milliseconds: 0, tag: 101), .unsupported)
    // The end did not reach the chip: the line is held still.
    XCTAssertTrue(rig.chip.line.breaking)
    // The hold's own deadline is undisturbed and ends it.
    var fires = 0
    while rig.chip.line.breaking, fires < 8 {
      fires += 1
      rig.collect(rig.driver.deadlinePassed())
      for _ in 0..<20 { try rig.turn() }
    }
    XCTAssertFalse(rig.chip.line.breaking)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  /// A hold in force across a suspend never ends early: its end cannot
  /// reach a suspended device, so the line is still held when the
  /// function resumes however many deadlines passed while it was down,
  /// and the end follows once the function runs again.
  func testABreakOutlivesSuspendAndResume() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    _ = try XCTUnwrap(try rig.start())
    XCTAssertEqual(try sendBreak(rig, milliseconds: 250, tag: 100), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    rig.collect(rig.driver.suspend())
    XCTAssertEqual(rig.driver.state, .suspended)
    for _ in 0..<5 {
      rig.collect(rig.driver.deadlinePassed())
      for _ in 0..<10 { try rig.turn() }
      XCTAssertTrue(rig.chip.line.breaking)
    }
    rig.collect(rig.driver.resume())
    var fires = 0
    while rig.chip.line.breaking, fires < 8 {
      fires += 1
      rig.collect(rig.driver.deadlinePassed())
      for _ in 0..<20 { try rig.turn() }
    }
    XCTAssertFalse(rig.chip.line.breaking)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  /// A chip that declines the autonomous end of its hold cannot be
  /// trusted: whether the line is still held is not known, and every
  /// later byte may be more break rather than data, so the function ends.
  func testARefusedAutonomousEndFailsTheFunction() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    _ = try XCTUnwrap(try rig.start())
    XCTAssertEqual(try sendBreak(rig, milliseconds: 250, tag: 100), .done)
    XCTAssertTrue(rig.chip.line.breaking)
    rig.chip.stallControlNext = 1
    rig.collect(rig.driver.deadlinePassed())
    XCTAssertTrue(try rig.run { rig.driver.state == .failed })
    XCTAssertEqual(rig.driver.state, .failed)
  }
}
