import Foundation
import TarwinDevice
import XCTest

/// A PCI function and the bridge above it, as configuration space behaves
/// under the resets of PCI Express r6 §6.6: a reset clears the header, and
/// the function is not to be touched for 100 ms afterwards.
private final class ResetMachine {
  var clock: UInt64 = 1_000
  var function = [UInt32](repeating: 0, count: 64)
  var bridge = [UInt32](repeating: 0, count: 64)
  /// Offsets of the capabilities in the function, 0 when it has none.
  var express: UInt32 = 0, advanced: UInt32 = 0
  /// The function has transactions pending until this instant.
  var pendingUntil: UInt64 = 0
  /// The function does not answer until this long after a reset.
  var deafFor: UInt64 = 0
  /// The identity the function answers with once it has been reset.
  var identityAfterReset: UInt32?
  var present = true

  var resets = 0
  var resetAt: UInt64 = 0
  var resetWhilePending = false
  var touchedTooEarly = false
  var assertedAt: UInt64?
  var shortestAssertion = UInt64.max
  var functionWrites = 0, bridgeWrites = 0
  var masteringDuringReset = false

  init(express: Bool = true, advanced: Bool = false) {
    function[0] = 0x1040_1af4
    function[1] = 0x0010_0006  // capabilities list; memory decode, bus mastering
    function[3] = 0x0000_0010
    function[4] = 0xfe00_0000
    function[5] = 0xfe10_000c
    function[6] = 0x0000_0080
    function[15] = 0x0000_0123
    var next: UInt32 = 0
    if advanced {
      self.advanced = 0x60
      function[0x60 / 4] = 0x0300_0013 | next << 8
      next = 0x60
    }
    if express {
      self.express = 0x40
      function[0x40 / 4] = 0x0002_0010 | next << 8
      function[0x44 / 4] = 1 << 28
      function[0x48 / 4] = 0x0000_2810
      next = 0x40
    }
    function[0x34 / 4] = next
    bridge[0] = 0x000c_1b36
    bridge[3] = 0x0001_0000
    bridge[6] = 0x0001_0100
    bridge[15] = 0x0002_0100
  }

  private func reset() {
    if clock < pendingUntil { resetWhilePending = true }
    resets += 1
    resetAt = clock
    if let identityAfterReset { function[0] = identityAfterReset }
    function[1] &= 0xffff_0000
    function[3] &= 0x00ff_0000
    for index in 4..<10 { function[index] = 0 }
    function[12] = 0
    function[15] &= 0xff00
    if express != 0 { function[Int(express) / 4 + 2] = 0 }
  }
  private var settling: Bool { resets > 0 && clock < resetAt + 100_000_000 }
  private var deaf: Bool { resets > 0 && clock < resetAt + deafFor }

  func read(_ target: PciResetTarget, _ offset: UInt32) -> UInt32? {
    precondition(offset & 3 == 0 && offset < 256)
    guard target == .function else { return bridge[Int(offset) / 4] }
    if settling { touchedTooEarly = true }
    guard present, !deaf else { return nil }
    var word = function[Int(offset) / 4]
    if express != 0, offset == express + 8, clock < pendingUntil { word |= 1 << 21 }
    if advanced != 0, offset == advanced + 4, clock < pendingUntil { word |= 1 << 8 }
    return word
  }

  func write(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt32, bytes: UInt32) {
    precondition(offset % bytes == 0 && offset < 256)
    let shift = (offset & 3) * 8
    let mask: UInt32 = bytes == 4 ? .max : 0xffff << shift
    let index = Int(offset) / 4
    if target == .bridge {
      bridgeWrites += 1
      let old = bridge[index]
      bridge[index] = old & ~mask | value << shift & mask
      if offset == 0x3e {
        let was = old >> 16 & 0x40 != 0, now = bridge[index] >> 16 & 0x40 != 0
        if !was, now {
          assertedAt = clock
          reset()
        }
        if was, !now, let assertedAt {
          shortestAssertion = min(shortestAssertion, clock - assertedAt)
          resetAt = clock
        }
      }
      return
    }
    functionWrites += 1
    if settling { touchedTooEarly = true }
    guard present, !deaf else { return }
    if express != 0, offset == express + 8, value & 0x8000 != 0 {
      if function[1] & 4 != 0 { masteringDuringReset = true }
      reset()
      return
    }
    if advanced != 0, offset == advanced + 4, value & 1 != 0 {
      if function[1] & 4 != 0 { masteringDuringReset = true }
      reset()
      return
    }
    // Identity, class and the capability pointer are read-only.
    guard index != 0, index != 2, index != 13 else { return }
    function[index] = function[index] & ~mask | value << shift & mask
  }
}

private struct ResetBus: PciResetBus {
  let machine: ResetMachine
  func now() -> UInt64 { machine.clock }
  mutating func read32(_ target: PciResetTarget, _ offset: UInt32) -> UInt32? {
    machine.read(target, offset)
  }
  mutating func write32(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt32) {
    machine.write(target, offset, value, bytes: 4)
  }
  mutating func write16(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt16) {
    machine.write(target, offset, UInt32(value), bytes: 2)
  }
}

final class PciResetTests: XCTestCase {
  private func routes(_ machine: ResetMachine, exclusiveBus: Bool = false) -> PciResetRoutes {
    PciResetRoutes.discover(exclusiveBus: exclusiveBus) { machine.read(.function, $0) }!
  }

  /// Poll until the reset is over, the clock moving `step` between polls.
  private func finish(
    _ reset: inout PciFunctionReset<ResetBus>, _ kind: DeviceResetKind, _ machine: ResetMachine,
    first: DeviceControlCompletion, step: UInt64 = 1_000_000, limit: Int = 200_000
  ) -> DeviceControlCompletion {
    var result = first
    var polls = 0
    while result == .uncertain, polls < limit {
      machine.clock += step
      result = reset.pollReset(kind)
      polls += 1
    }
    return result
  }

  func testAFunctionLevelResetLeavesTheFunctionWhereItWasDecodedWithBusMasteringOff() {
    let machine = ResetMachine()
    let before = machine.function
    var reset = PciFunctionReset(bus: ResetBus(machine: machine), routes: routes(machine))
    let first = reset.startReset(.function)
    XCTAssertEqual(first, .uncertain)
    XCTAssertTrue(reset.inProgress)
    XCTAssertEqual(finish(&reset, .function, machine, first: first), .complete)
    XCTAssertFalse(reset.inProgress)
    XCTAssertEqual(machine.resets, 1)
    XCTAssertFalse(machine.touchedTooEarly)
    XCTAssertFalse(machine.masteringDuringReset)
    for index in [3, 4, 5, 6, 7, 8, 9, 12, 15] {
      XCTAssertEqual(machine.function[index], before[index], "dword \(index)")
    }
    // Decoding as before; the next instance turns bus mastering on.
    XCTAssertEqual(machine.function[1] & 0xffff, 0x0002)
    // Device Control is the driver's and enumeration's again, without the
    // reset bit.
    XCTAssertEqual(machine.function[0x48 / 4] & 0xffff, 0x2810)
    XCTAssertEqual(machine.bridgeWrites, 0)
  }

  func testTheResetWaitsForPendingTransactionsAndDoesNotWaitForeverForThem() {
    let draining = ResetMachine()
    draining.pendingUntil = draining.clock + 40_000_000
    var reset = PciFunctionReset(bus: ResetBus(machine: draining), routes: routes(draining))
    XCTAssertEqual(
      finish(&reset, .function, draining, first: reset.startReset(.function)), .complete)
    XCTAssertEqual(draining.resets, 1)
    XCTAssertFalse(draining.resetWhilePending)

    // A function that never drains is reset all the same.
    let stuck = ResetMachine()
    stuck.pendingUntil = .max
    var second = PciFunctionReset(bus: ResetBus(machine: stuck), routes: routes(stuck))
    XCTAssertEqual(
      finish(&second, .function, stuck, first: second.startReset(.function)), .complete)
    XCTAssertEqual(stuck.resets, 1)
    XCTAssertFalse(stuck.masteringDuringReset)
  }

  func testAnAdvancedFeaturesFunctionIsResetThroughThatCapability() {
    let machine = ResetMachine(express: false, advanced: true)
    let found = routes(machine)
    XCTAssertEqual(found.express, 0)
    XCTAssertNotEqual(found.advanced, 0)
    let before = machine.function
    var reset = PciFunctionReset(bus: ResetBus(machine: machine), routes: found)
    XCTAssertEqual(
      finish(&reset, .function, machine, first: reset.startReset(.function)), .complete)
    XCTAssertEqual(machine.resets, 1)
    XCTAssertFalse(machine.touchedTooEarly)
    XCTAssertEqual(machine.function[4], before[4])
    XCTAssertEqual(machine.function[5], before[5])
  }

  func testAFunctionWithoutTheRouteIsNotTouched() {
    let machine = ResetMachine(express: false)
    let found = routes(machine)
    XCTAssertFalse(found.functionLevel)
    var reset = PciFunctionReset(bus: ResetBus(machine: machine), routes: found)
    XCTAssertEqual(reset.startReset(.function), .unsupported)
    // Other functions share the bus: no bus reset either.
    XCTAssertEqual(reset.startReset(.bus), .unsupported)
    XCTAssertEqual(reset.startReset(.platform), .unsupported)
    XCTAssertEqual(machine.functionWrites, 0)
    XCTAssertEqual(machine.bridgeWrites, 0)
    XCTAssertEqual(machine.resets, 0)
  }

  func testABusResetHoldsTheBridgeSignalAndRestoresTheFunction() {
    let machine = ResetMachine(express: false)
    let before = machine.function
    let bridgeBefore = machine.bridge
    var reset = PciFunctionReset(
      bus: ResetBus(machine: machine), routes: routes(machine, exclusiveBus: true))
    XCTAssertEqual(
      finish(&reset, .bus, machine, first: reset.startReset(.bus), step: 250_000), .complete)
    XCTAssertEqual(machine.resets, 1)
    // PCI-to-PCI bridge r1.2: the signal is held at least 1 ms.
    XCTAssertGreaterThanOrEqual(machine.shortestAssertion, 1_000_000)
    XCTAssertFalse(machine.touchedTooEarly)
    XCTAssertEqual(machine.bridge, bridgeBefore)
    for index in [4, 5, 6, 15] { XCTAssertEqual(machine.function[index], before[index]) }
    XCTAssertEqual(machine.function[1] & 0xffff, 0x0002)
  }

  func testABusResetAlsoRestoresWhatTheFunctionHadInDeviceControl() {
    let machine = ResetMachine()
    let before = machine.function
    var reset = PciFunctionReset(
      bus: ResetBus(machine: machine), routes: routes(machine, exclusiveBus: true))
    XCTAssertEqual(
      finish(&reset, .bus, machine, first: reset.startReset(.bus), step: 250_000), .complete)
    XCTAssertEqual(machine.resets, 1)
    XCTAssertFalse(machine.touchedTooEarly)
    XCTAssertEqual(machine.function[18] & 0xffff, before[18] & 0xffff)
  }

  func testAFunctionThatComesBackLateIsWaitedForAndOneThatNeverDoesIsAFault() {
    let late = ResetMachine()
    late.deafFor = 900_000_000
    var reset = PciFunctionReset(bus: ResetBus(machine: late), routes: routes(late))
    XCTAssertEqual(
      finish(&reset, .function, late, first: reset.startReset(.function)), .complete)
    XCTAssertEqual(late.function[4], 0xfe00_0000)

    let gone = ResetMachine()
    gone.deafFor = .max / 2
    var second = PciFunctionReset(bus: ResetBus(machine: gone), routes: routes(gone))
    let result = finish(
      &second, .function, gone, first: second.startReset(.function), step: 500_000_000)
    XCTAssertEqual(result, .fault)
    XCTAssertFalse(second.inProgress)
  }

  func testAnotherFunctionAnsweringAfterTheResetIsNotWrittenOver() {
    let machine = ResetMachine()
    machine.identityAfterReset = 0x0001_8086
    var reset = PciFunctionReset(bus: ResetBus(machine: machine), routes: routes(machine))
    let first = reset.startReset(.function)
    let writes = machine.functionWrites
    XCTAssertEqual(finish(&reset, .function, machine, first: first), .fault)
    XCTAssertEqual(machine.functionWrites, writes)
    XCTAssertEqual(machine.function[4], 0)
  }

  func testAnAbsentFunctionFaultsBeforeAnythingIsWritten() {
    let machine = ResetMachine()
    let found = routes(machine)
    machine.present = false
    var reset = PciFunctionReset(bus: ResetBus(machine: machine), routes: found)
    XCTAssertEqual(reset.startReset(.function), .fault)
    XCTAssertFalse(reset.inProgress)
    XCTAssertEqual(machine.resets, 0)
  }

  func testASecondKindIsRefusedWhileAResetRuns() {
    let machine = ResetMachine()
    machine.pendingUntil = machine.clock + 10_000_000
    var reset = PciFunctionReset(
      bus: ResetBus(machine: machine), routes: routes(machine, exclusiveBus: true))
    XCTAssertEqual(reset.startReset(.function), .uncertain)
    XCTAssertEqual(reset.startReset(.bus), .busy)
    XCTAssertEqual(reset.pollReset(.bus), .busy)
    XCTAssertEqual(
      finish(&reset, .function, machine, first: reset.startReset(.function)), .complete)
    XCTAssertEqual(machine.resets, 1)
    XCTAssertEqual(machine.bridgeWrites, 0)
  }

  func testTheSlotResetControllerDrivesTheSequenceToItsEnd() {
    let machine = ResetMachine()
    var hardware = PciFunctionReset(bus: ResetBus(machine: machine), routes: routes(machine))
    var controller = DeviceResetController()
    XCTAssertEqual(controller.reset(.function, hardware: &hardware), .uncertain)
    XCTAssertEqual(controller.pending, .function)
    XCTAssertEqual(controller.reset(.bus, hardware: &hardware), .busy)
    var result = DeviceControlCompletion.uncertain
    while result == .uncertain {
      machine.clock += 5_000_000
      result = controller.reset(.function, hardware: &hardware)
    }
    XCTAssertEqual(result, .complete)
    XCTAssertNil(controller.pending)
    XCTAssertEqual(machine.resets, 1)
  }

  func testDiscoveryRefusesAMalformedCapabilityList() {
    let machine = ResetMachine(express: true, advanced: true)
    let found = routes(machine)
    XCTAssertEqual(found.express, 0x40)
    XCTAssertEqual(found.advanced, 0x60)

    // The express capability without the FLR bit is no route.
    machine.function[0x44 / 4] = 0
    XCTAssertEqual(routes(machine).express, 0)
    XCTAssertEqual(routes(machine).advanced, 0x60)

    // A list that loops, and one that points into the header.
    machine.function[0x60 / 4] = 0x0300_4013
    XCTAssertNil(PciResetRoutes.discover(exclusiveBus: false) { machine.read(.function, $0) })
    machine.function[0x60 / 4] = 0x0300_2013
    XCTAssertNil(PciResetRoutes.discover(exclusiveBus: false) { machine.read(.function, $0) })

    // No capability list at all.
    let plain = ResetMachine(express: false)
    plain.function[1] &= ~0x0010_0000
    XCTAssertEqual(
      PciResetRoutes.discover(exclusiveBus: true) { plain.read(.function, $0) },
      PciResetRoutes(express: 0, advanced: 0, exclusiveBus: true))
    plain.present = false
    XCTAssertNil(PciResetRoutes.discover(exclusiveBus: true) { plain.read(.function, $0) })
  }

  /// A reset is a fixed number of configuration accesses however often it is
  /// polled while it waits: a poll that has nothing to do reads the clock,
  /// and at most one register while the function drains.
  func testBenchmarkAResetCostsTheSameHoweverLongItWaits() {
    func accesses(step: UInt64) -> (writes: Int, nanoseconds: Double) {
      var best = Double.infinity
      var writes = 0
      for _ in 0..<5 {
        let machine = ResetMachine()
        var reset = PciFunctionReset(bus: ResetBus(machine: machine), routes: routes(machine))
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        let started = UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
        let result = finish(
          &reset, .function, machine, first: reset.startReset(.function), step: step,
          limit: 2_000_000)
        clock_gettime(CLOCK_MONOTONIC, &ts)
        let ended = UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
        XCTAssertEqual(result, .complete)
        writes = machine.functionWrites
        best = min(best, Double(ended - started))
      }
      return (writes, best)
    }
    let coarse = accesses(step: 10_000_000)
    let fine = accesses(step: 100)
    XCTAssertEqual(coarse.writes, fine.writes)
    // A million idle polls: each stays far below a microsecond of work.
    let polls = 100_000_000.0 / 100
    print(
      "pci reset: \(coarse.writes) writes; \(coarse.nanoseconds) ns at 10 ms polls,"
        + " \(fine.nanoseconds / polls) ns per idle poll")
    XCTAssertLessThan(fine.nanoseconds / polls, 1_000)
  }
}
