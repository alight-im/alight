import Darwin
import TarwinArchHostedMachine
import TarwinPower
import XCTest

@testable import TarwinArchHostedPower

private enum IdleTestError: Error {
  case expectedFirmwareCall
}

/// tarwin-power's production idle entry path running through the hosted
/// machine's real idle firmware rather than a scripted `IdleEntryPort`.
final class HostedIdlePortTests: XCTestCase {
  private func hostedMachine() throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 1, counter: .manual(start: 1_000)))
    let retention = try XCTUnwrap(HostedIdleState(
      entryLatency: 1_000, wakeLatency: 3_000, minResidency: 10_000,
      localTimerStops: false, losesContext: false))
    let deep = try XCTUnwrap(HostedIdleState(
      entryLatency: 10_000, wakeLatency: 50_000, minResidency: 500_000,
      localTimerStops: true, losesContext: true))
    XCTAssertTrue(machine.installIdleStates([.architectural, retention, deep], cpus: 0..<2))
    return machine
  }

  private func powerParameter(_ entry: HostedIdleEntry?) throws -> UInt32 {
    guard case .firmwareCall(let powerState) = entry else { throw IdleTestError.expectedFirmwareCall }
    return powerState
  }

  /// The power table corresponding to the hosted firmware table, plus the
  /// pinned production bookkeeping objects, for the duration of `body`.
  private func withPowerMachine<R>(
    _ machine: HostedMachine,
    extraStates: [CPUIdleState] = [],
    _ body: (borrowing CPUIdleStateSet, borrowing IdleResidencyBook, borrowing IdleStateWithdrawals) throws -> R
  ) throws -> R? {
    let deep = try powerParameter(machine.idleEntry(cpu: 0, index: 2))
    var states: [CPUIdleState] = [
      .architectural,
      try XCTUnwrap(CPUIdleState(
        deviceTree: .firmwareCall(deep), entryLatencyUS: 10, exitLatencyUS: 40,
        minResidencyUS: 500, localTimerStops: true, losesContext: true)),
    ]
    states.append(contentsOf: extraStates)
    let ranges = try [CPUIdleRange](
      repeating: XCTUnwrap(CPUIdleRange(start: 0, count: states.count)), count: 2)
    return try states.withUnsafeBufferPointer { stateBuffer in
      try ranges.withUnsafeBufferPointer { rangeBuffer in
        guard let set = CPUIdleStateSet(states: stateBuffer, ranges: rangeBuffer),
          let bookBytes = IdleResidencyBook.byteCount(cpuCount: 2, widestCount: set.widestCount),
          let withdrawalBytes = IdleStateWithdrawals.byteCount(cpuCount: 2)
        else { return nil }
        let bookMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: bookBytes, alignment: 8)
        let withdrawalMemory = UnsafeMutableRawBufferPointer.allocate(
          byteCount: withdrawalBytes, alignment: 8)
        defer {
          bookMemory.deallocate()
          withdrawalMemory.deallocate()
        }
        guard let book = IdleResidencyBook(
          initializing: bookMemory, cpuCount: 2, widestCount: set.widestCount),
          let withdrawals = IdleStateWithdrawals(initializing: withdrawalMemory, cpuCount: 2)
        else { return nil }
        return try body(set, book, withdrawals)
      }
    }
  }

  func testProductionIdlePathReachesHostedFirmwareAndAccountsThePass() throws {
    let machine = try hostedMachine()
    let port = HostedIdleEntryPort(machine: machine)
    let report = try withPowerMachine(machine) { set, book, withdrawals in
      machine.run(cpu: 0) {
        // A pending wake makes the firmware entry answer immediately while
        // still passing through the machine's firmware-call boundary.
        machine.sendReschedule(to: 0)
        return set.enterIdle(
          cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
          bootNow: { machine.counter() })
      }
    }
    guard let outer = report, let runResult = outer, let entered = runResult else {
      return XCTFail("the hosted production idle pass did not complete")
    }
    XCTAssertEqual(entered.state, 1)
    XCTAssertEqual(entered.stay, .woken)
    XCTAssertFalse(entered.waitedInstead)
    XCTAssertFalse(entered.withdrew)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 0)?.made, 1)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 0)?.invalid, 0)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 1)?.made, 0)
  }

  func testProductionAdmissionWithdrawsOnlyStatesHostedFirmwareCannotEnter() throws {
    let machine = try hostedMachine()
    let port = HostedIdleEntryPort(machine: machine)
    let unsupported = try XCTUnwrap(CPUIdleState(
      deviceTree: .monitorWait(0x20), entryLatencyUS: 1, exitLatencyUS: 2,
      minResidencyUS: 4, localTimerStops: false, losesContext: false))
    let withdrawn = try withPowerMachine(machine, extraStates: [unsupported]) { set, _, withdrawals in
      machine.run(cpu: 0) {
        let count = set.withdrawUnenterable(cpu: 0, port: port, withdrawals: withdrawals)
        return (
          count,
          withdrawals.isWithdrawn(cpu: 0, state: 1),
          withdrawals.isWithdrawn(cpu: 0, state: 2)
        )
      }
    }
    guard let outer = withdrawn, let evidence = outer else {
      return XCTFail("the hosted withdrawal pass did not complete")
    }
    XCTAssertEqual(evidence.0, 1)
    XCTAssertFalse(evidence.1)
    XCTAssertTrue(evidence.2)
  }

  func testHostedFirmwareRejectionDrivesProductionWithdrawalAndArchitecturalFallback() throws {
    let machine = try hostedMachine()
    let port = HostedIdleEntryPort(machine: machine)
    XCTAssertTrue(machine.setIdleFirmwareRejects(cpu: 0, index: 2, true))
    let report = try withPowerMachine(machine) { set, book, withdrawals in
      machine.run(cpu: 0) {
        machine.sendReschedule(to: 0)
        return set.enterIdle(
          cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
          bootNow: { machine.counter() })
      }
    }
    guard let outer = report, let runResult = outer, let entered = runResult else {
      return XCTFail("the hosted rejection fallback did not complete")
    }
    XCTAssertEqual(entered.state, 1)
    XCTAssertEqual(entered.stay, .woken)
    XCTAssertTrue(entered.waitedInstead)
    XCTAssertTrue(entered.withdrew)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 0)?.made, 1)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 0)?.invalid, 1)
  }

  /// A one-shot firmware denial is transient: the production path falls
  /// back to the architectural wait for that stay but withdraws nothing,
  /// so the next entry of the same state reaches the firmware again.
  func testHostedFirmwareDenialFallsBackWithoutWithdrawingTheState() throws {
    let machine = try hostedMachine()
    let port = HostedIdleEntryPort(machine: machine)
    XCTAssertTrue(machine.denyIdleFirmwareCalls(cpu: 0, count: 1))
    let report = try withPowerMachine(machine) { set, book, withdrawals in
      let denied = machine.run(cpu: 0) {
        machine.sendReschedule(to: 0)
        return set.enterIdle(
          cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
          bootNow: { machine.counter() })
      }
      let retried = machine.run(cpu: 0) {
        machine.sendReschedule(to: 0)
        return set.enterIdle(
          cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
          bootNow: { machine.counter() })
      }
      return (denied, retried, withdrawals.isWithdrawn(cpu: 0, state: 1))
    }
    guard let evidence = report,
      let deniedRun = evidence.0, let deniedReport = deniedRun,
      let retriedRun = evidence.1, let retriedReport = retriedRun
    else {
      return XCTFail("the hosted denial fallback did not complete")
    }
    XCTAssertEqual(deniedReport.state, 1)
    XCTAssertEqual(deniedReport.stay, .woken)
    XCTAssertTrue(deniedReport.waitedInstead)
    XCTAssertFalse(deniedReport.withdrew, "a transient denial withdraws nothing")
    XCTAssertFalse(evidence.2)
    XCTAssertEqual(retriedReport.stay, .woken)
    XCTAssertFalse(retriedReport.waitedInstead, "the retry entered the state itself")
    XCTAssertFalse(retriedReport.withdrew)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 0)?.made, 2)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 0)?.denied, 1)
    XCTAssertEqual(machine.idleFirmwareCalls(cpu: 0)?.invalid, 0)
  }

  /// Production suspend-state selection over the hosted machine's firmware
  /// tables: the port's capabilities decide how deep a suspended CPU may
  /// go, so a missing broadcast wake or a missing context restore — not the
  /// harness — is what keeps the CPU out of the states that need them.
  func testProductionSuspendStateSelectionFollowsHostedCapabilities() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 1, counter: .manual(start: 1_000)))
    let powerDown = try XCTUnwrap(HostedIdleState(
      entryLatency: 5_000, wakeLatency: 20_000, minResidency: 100_000,
      localTimerStops: false, losesContext: true))
    let deepBoth = try XCTUnwrap(HostedIdleState(
      entryLatency: 10_000, wakeLatency: 50_000, minResidency: 500_000,
      localTimerStops: true, losesContext: true))
    XCTAssertTrue(machine.installIdleStates([.architectural, powerDown, deepBoth], cpus: 0..<2))

    let powerDownState = try powerParameter(machine.idleEntry(cpu: 0, index: 1))
    let deepPowerState = try powerParameter(machine.idleEntry(cpu: 0, index: 2))
    let states: [CPUIdleState] = [
      .architectural,
      try XCTUnwrap(CPUIdleState(
        deviceTree: .firmwareCall(powerDownState), entryLatencyUS: 5, exitLatencyUS: 15,
        minResidencyUS: 100, localTimerStops: false, losesContext: true)),
      try XCTUnwrap(CPUIdleState(
        deviceTree: .firmwareCall(deepPowerState), entryLatencyUS: 10, exitLatencyUS: 40,
        minResidencyUS: 500, localTimerStops: true, losesContext: true)),
    ]
    let range = try XCTUnwrap(CPUIdleRange(start: 0, count: 3))
    let ranges = [CPUIdleRange](repeating: range, count: 2)
    let selected = states.withUnsafeBufferPointer { stateBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer -> (Int?, Int?, Int?)? in
        guard let set = CPUIdleStateSet(states: stateBuffer, ranges: rangeBuffer) else { return nil }
        let full = idleCapabilities(HostedIdleCapabilities())
        let noBroadcast = IdleCapabilities(wakesWithoutLocalTimer: false, restoresContext: true)
        let noRestore = IdleCapabilities(wakesWithoutLocalTimer: true, restoresContext: false)
        return (
          set.suspendState(cpu: 0, capabilities: full),
          set.suspendState(cpu: 0, capabilities: noBroadcast),
          set.suspendState(cpu: 0, capabilities: noRestore)
        )
      }
    }
    guard let answers = selected, let full = answers.0, let noBroadcast = answers.1,
      let noRestore = answers.2
    else {
      return XCTFail("the suspend-state composition could not be constructed")
    }
    XCTAssertEqual(full, 2, "the hosted machine wakes without the local timer and keeps context")
    XCTAssertEqual(noBroadcast, 1, "the timer-stopping state is out without a broadcast wake")
    XCTAssertEqual(noRestore, 0, "every power-down state is out without context restore")
  }

  func testProductionIdleEntryCostDoesNotGrowWithResidencyHistory() throws {
    let machine = try hostedMachine()
    let port = HostedIdleEntryPort(machine: machine)
    let measured = try withPowerMachine(machine) { set, book, withdrawals in
      var smallElapsed: UInt64 = 0
      machine.run(cpu: 0) {
        let begin = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        for _ in 0..<128 {
          machine.sendReschedule(to: 0)
          _ = set.enterIdle(
            cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
            bootNow: { machine.counter() })
        }
        smallElapsed = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - begin
      }
      var largeElapsed: UInt64 = 0
      machine.run(cpu: 0) {
        let begin = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        for _ in 0..<1024 {
          machine.sendReschedule(to: 0)
          _ = set.enterIdle(
            cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
            bootNow: { machine.counter() })
        }
        largeElapsed = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - begin
      }
      return (smallElapsed / 128, largeElapsed / 1024)
    }
    guard let costs = measured else {
      return XCTFail("the hosted idle benchmark did not complete")
    }
    print("benchmark hosted idle entry: \(costs.0) ns at 128, \(costs.1) ns at 1024")
    XCTAssertLessThan(
      costs.1, costs.0 * 8 + 1_000,
      "fixed residency bookkeeping and one firmware state must not be scanned as history grows")
  }
}
