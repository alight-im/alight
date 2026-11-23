import TarwinPower
import TarwinSched
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class IdleStateTests: XCTestCase {
  private let all = IdleCapabilities(wakesWithoutLocalTimer: true, restoresContext: true)
  private let none = IdleCapabilities(wakesWithoutLocalTimer: false, restoresContext: false)

  /// A phone-like cluster: WFI, a retention state and a power-down state.
  private func cluster() -> [CPUIdleState] {
    [
      .architectural,
      CPUIdleState(
        deviceTree: .firmwareCall(0x0000_0001), entryLatencyUS: 40, exitLatencyUS: 60,
        minResidencyUS: 500, localTimerStops: false,
        losesContext: psciSuspendLosesContext(powerState: 0x0000_0001, extendedFormat: true))!,
      CPUIdleState(
        deviceTree: .firmwareCall(0x4000_0003), entryLatencyUS: 300, exitLatencyUS: 700,
        minResidencyUS: 5_000, localTimerStops: true,
        losesContext: psciSuspendLosesContext(powerState: 0x4000_0003, extendedFormat: true))!,
    ]
  }

  private func withSet<R>(
    _ states: [CPUIdleState], _ ranges: [CPUIdleRange], _ body: (borrowing CPUIdleStateSet) -> R
  ) -> R? {
    states.withUnsafeBufferPointer { stateBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        guard let set = CPUIdleStateSet(states: stateBuffer, ranges: rangeBuffer) else {
          return nil
        }
        return body(set)
      }
    }
  }

  func testDeviceTreeStateTakesWakeLatencyFromEntryAndExitUnlessStated() {
    let summed = cluster()[2]
    XCTAssertEqual(summed.wakeLatency, summed.entryLatency + 700_000)
    let stated = CPUIdleState(
      deviceTree: .firmwareCall(7), entryLatencyUS: 300, exitLatencyUS: 700,
      minResidencyUS: 5_000, wakeupLatencyUS: 200, localTimerStops: false, losesContext: false)!
    // The stated wake latency is the whole delay; entry is never more.
    XCTAssertEqual(stated.wakeLatency, 200_000)
    XCTAssertLessThanOrEqual(stated.entryLatency, stated.wakeLatency)
    XCTAssertNil(
      CPUIdleState(
        deviceTree: .architectural, entryLatencyUS: 1, exitLatencyUS: 1, minResidencyUS: 1,
        localTimerStops: false, losesContext: false))
  }

  func testFirmwareParametersSayWhetherContextIsLost() {
    XCTAssertTrue(psciSuspendLosesContext(powerState: 1 << 30, extendedFormat: true))
    XCTAssertFalse(psciSuspendLosesContext(powerState: 1 << 16, extendedFormat: true))
    XCTAssertTrue(psciSuspendLosesContext(powerState: 1 << 16, extendedFormat: false))
    XCTAssertFalse(psciSuspendLosesContext(powerState: 1 << 30, extendedFormat: false))
    XCTAssertTrue(sbiSuspendLosesContext(suspendType: 0x8000_0000))
    XCTAssertFalse(sbiSuspendLosesContext(suspendType: 0))
    XCTAssertTrue(cluster()[2].losesContext)
    XCTAssertFalse(cluster()[1].losesContext)
  }

  func testAcpiLowPowerIdleStates() {
    XCTAssertNil(
      CPUIdleState(
        lowPowerIdle: .firmwareCall(1), minResidencyUS: 100, worstCaseWakeLatencyUS: 10,
        flags: 0, contextLostFlags: 0, localTimerStops: false),
      "a disabled state is no state")
    XCTAssertNil(
      CPUIdleState(
        lowPowerIdle: .architectural, minResidencyUS: 1, worstCaseWakeLatencyUS: 1, flags: 1,
        contextLostFlags: 1, localTimerStops: false),
      "the wait instruction cannot lose context")
    let deep = CPUIdleState(
      lowPowerIdle: .firmwareCall(0x4000_0002), minResidencyUS: 3_000,
      worstCaseWakeLatencyUS: 1_500, flags: 1, contextLostFlags: 0b1, localTimerStops: true)!
    XCTAssertTrue(deep.losesContext)
    XCTAssertEqual(deep.wakeLatency, 1_500_000)
    XCTAssertEqual(deep.minResidency, 3_000_000)
  }

  func testAcpiCStates() {
    XCTAssertNil(
      CPUIdleState(
        cState: .monitorWait(0), type: 0, latencyUS: 1, residencyFactor: 2,
        timerAlwaysRuns: true))
    XCTAssertNil(
      CPUIdleState(
        cState: .monitorWait(0), type: 4, latencyUS: 1, residencyFactor: 2,
        timerAlwaysRuns: true))
    XCTAssertNil(
      CPUIdleState(
        cState: .monitorWait(0x20), type: 2, latencyUS: 1, residencyFactor: 0,
        timerAlwaysRuns: true),
      "the board must say how residency follows from latency")
    XCTAssertNil(
      CPUIdleState(
        cState: .architectural, type: 3, latencyUS: 1, residencyFactor: 2,
        timerAlwaysRuns: true),
      "HLT is C1 only")
    let c1 = CPUIdleState(
      cState: .monitorWait(0), type: 1, latencyUS: 2, residencyFactor: 3, timerAlwaysRuns: false)!
    XCTAssertFalse(c1.localTimerStops)
    let c3 = CPUIdleState(
      cState: .portRead(0x415), type: 3, latencyUS: 100, residencyFactor: 3,
      timerAlwaysRuns: false)!
    XCTAssertTrue(c3.localTimerStops)
    XCTAssertFalse(c3.losesContext)
    XCTAssertEqual(c3.minResidency, c3.wakeLatency * 3)
    let c3WithRunningTimer = CPUIdleState(
      cState: .portRead(0x415), type: 3, latencyUS: 100, residencyFactor: 3,
      timerAlwaysRuns: true)!
    XCTAssertFalse(c3WithRunningTimer.localTimerStops)
  }

  func testSetServesEachCpuItsOwnStates() {
    var states = cluster()
    states.append(.architectural)  // a CPU with no firmware idle states
    let ranges = [
      CPUIdleRange(start: 0, count: 3)!, CPUIdleRange(start: 0, count: 3)!,
      CPUIdleRange(start: 3, count: 1)!,
    ]
    let checked: Void? = withSet(states, ranges) { set in
      XCTAssertEqual(set.cpuCount, 3)
      XCTAssertEqual(set.widestCount, 3)
      XCTAssertEqual(set.count(cpu: 1), 3)
      XCTAssertEqual(set.count(cpu: 2), 1)
      XCTAssertEqual(set.count(cpu: 3), 0)
      XCTAssertEqual(set.state(cpu: 1, index: 2), states[2])
      XCTAssertEqual(set.state(cpu: 2, index: 0), .architectural)
      XCTAssertNil(set.state(cpu: 2, index: 1))
      XCTAssertNil(set.state(cpu: -1, index: 0))
    }
    XCTAssertNotNil(checked)
  }

  func testMalformedTablesAreRefused() {
    let good = cluster()
    func refused(
      _ states: [CPUIdleState], _ ranges: [CPUIdleRange], line: UInt = #line
    ) {
      XCTAssertNil(withSet(states, ranges) { _ in true }, line: line)
    }
    refused(good, [])
    refused(good, [CPUIdleRange(start: 1, count: 3)!])  // runs past the table
    refused(good, [CPUIdleRange(start: 4, count: 1)!])
    // A CPU must always have a state that needs nothing from the machine.
    refused(good, [CPUIdleRange(start: 2, count: 1)!])
    // Two states with one entry method cannot be told apart.
    refused([good[0], good[1], good[1]], [CPUIdleRange(start: 0, count: 3)!])
    XCTAssertNil(CPUIdleRange(start: 0, count: 0))
    XCTAssertNil(CPUIdleRange(start: -1, count: 1))
  }

  func testSuspendParksInTheDeepestStateTheMachineCanLeave() {
    let states = cluster()
    let ranges = [CPUIdleRange(start: 0, count: 3)!]
    let checked: Void? = withSet(states, ranges) { set in
      XCTAssertEqual(set.suspendState(cpu: 0, capabilities: all), 2)
      // Without a timer outside the CPU, or without context restore, the
      // power-down state cannot be left; the retention state can.
      XCTAssertEqual(
        set.suspendState(
          cpu: 0,
          capabilities: IdleCapabilities(wakesWithoutLocalTimer: false, restoresContext: true)),
        1)
      XCTAssertEqual(
        set.suspendState(
          cpu: 0,
          capabilities: IdleCapabilities(wakesWithoutLocalTimer: true, restoresContext: false)),
        1)
      XCTAssertEqual(set.suspendState(cpu: 0, capabilities: none), 1)
      XCTAssertNil(set.suspendState(cpu: 1, capabilities: all))
    }
    XCTAssertNotNil(checked)
  }

  /// The scheduler's own governor, selecting from the states this set gives
  /// it, picks a state whose index names the firmware entry to use.
  func testSchedulerGovernorSelectsFromTheSetAtTheSameIndices() {
    let states = cluster()
    let ranges = [CPUIdleRange(start: 0, count: 3)!]
    let buffer = UnsafeMutableBufferPointer<IdleState>.allocate(capacity: 3)
    defer { buffer.deallocate() }
    buffer.initialize(
      repeating: IdleState(power: 0, entryLatency: 0, exitLatency: 0, targetResidency: 0))
    let governed = UnsafeBufferPointer(buffer)
    // The governor's index is the set's index, so it names the entry.
    func pick(idle: UInt64, tolerance: UInt64) -> IdleEntry? {
      selectIdleState(governed, predictedIdleNS: idle, wakeLatencyToleranceNS: tolerance)
        .map { states[$0].entry }
    }
    let written: [Int]? = withSet(states, ranges) { set in
      [
        set.schedulerStates(
          cpu: 0, capabilities: all,
          into: UnsafeMutableBufferPointer(start: buffer.baseAddress, count: 2)),
        set.schedulerStates(cpu: 0, capabilities: all, into: buffer),
      ]
    }
    XCTAssertEqual(written, [0, 3], "a short buffer gets nothing")
    // A long idle period with no latency limit goes to the deepest state.
    XCTAssertEqual(pick(idle: 1_000_000_000, tolerance: .max), .firmwareCall(0x4000_0003))
    // A latency limit below the deep state's wake latency keeps retention.
    XCTAssertEqual(pick(idle: 1_000_000_000, tolerance: 500_000), .firmwareCall(1))
    // An idle period shorter than the retention residency stays in WFI.
    XCTAssertEqual(pick(idle: 100_000, tolerance: .max), .architectural)
    XCTAssertEqual(pick(idle: 1_000_000_000, tolerance: 0), .architectural)

    // A machine that cannot wake the CPU without its timer never gets the
    // timer-stopping state, however long the idle period.
    let timerless = IdleCapabilities(wakesWithoutLocalTimer: false, restoresContext: true)
    XCTAssertEqual(
      withSet(states, ranges) { $0.schedulerStates(cpu: 0, capabilities: timerless, into: buffer) },
      3)
    XCTAssertEqual(pick(idle: .max, tolerance: .max), .firmwareCall(1))
  }

  private func withBook<R>(
    cpus: Int, states: Int, _ body: (borrowing IdleResidencyBook) -> R
  ) -> R? {
    guard let bytes = IdleResidencyBook.byteCount(cpuCount: cpus, widestCount: states) else {
      return nil
    }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { memory.deallocate() }
    guard let book = IdleResidencyBook(initializing: memory, cpuCount: cpus, widestCount: states)
    else { return nil }
    return body(book)
  }

  func testResidencyCountsCompletedStaysPerCpuAndState() {
    let checked: Void? = withBook(cpus: 2, states: 3) { book in
      XCTAssertNil(book.leave(cpu: 0, at: 5), "a CPU that is not idle leaves nothing")
      XCTAssertTrue(book.enter(cpu: 0, state: 2, at: 100))
      XCTAssertFalse(book.enter(cpu: 0, state: 1, at: 110), "already idle")
      XCTAssertTrue(book.enter(cpu: 1, state: 0, at: 120))
      XCTAssertEqual(book.residency(cpu: 0, state: 2)?.entries, 0, "the stay is not over")
      XCTAssertEqual(book.leave(cpu: 0, at: 400), 2)
      XCTAssertTrue(book.enter(cpu: 0, state: 2, at: 500))
      XCTAssertEqual(book.leave(cpu: 0, at: 550), 2)
      XCTAssertEqual(book.leave(cpu: 1, at: 130), 0)
      XCTAssertEqual(book.residency(cpu: 0, state: 2)?.nanoseconds, 350)
      XCTAssertEqual(book.residency(cpu: 0, state: 2)?.entries, 2)
      XCTAssertEqual(book.residency(cpu: 1, state: 0)?.nanoseconds, 10)
      XCTAssertEqual(book.residency(cpu: 1, state: 2)?.entries, 0)
      // A clock that went backwards adds a stay and no time.
      XCTAssertTrue(book.enter(cpu: 1, state: 0, at: 900))
      XCTAssertEqual(book.leave(cpu: 1, at: 800), 0)
      XCTAssertEqual(book.residency(cpu: 1, state: 0)?.nanoseconds, 10)
      XCTAssertEqual(book.residency(cpu: 1, state: 0)?.entries, 2)
      XCTAssertFalse(book.enter(cpu: 2, state: 0, at: 1))
      XCTAssertFalse(book.enter(cpu: 0, state: 3, at: 1))
      XCTAssertNil(book.residency(cpu: 0, state: 3))
    }
    XCTAssertNotNil(checked)
  }

  func testResidencyBookNeedsEnoughAlignedMemory() {
    XCTAssertNil(IdleResidencyBook.byteCount(cpuCount: 0, widestCount: 1))
    XCTAssertNil(IdleResidencyBook.byteCount(cpuCount: .max, widestCount: 4))
    XCTAssertNil(IdleResidencyBook.byteCount(cpuCount: 1, widestCount: .max))
    let bytes = IdleResidencyBook.byteCount(cpuCount: 4, widestCount: 3)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { memory.deallocate() }
    var accepted = false
    if let book = IdleResidencyBook(
      initializing: UnsafeMutableRawBufferPointer(rebasing: memory[..<(bytes - 8)]), cpuCount: 4,
      widestCount: 3)
    {
      _ = book.residency(cpu: 0, state: 0)
      accepted = true
    }
    XCTAssertFalse(accepted)
  }

  // MARK: Scale

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// What an idle CPU does on its way in and out (the governor's states, the
  /// suspend state, the residency record) touches that CPU's slice and row
  /// only: it costs the same on 16 CPUs and on 4,096.
  func testIdlePathCostDoesNotGrowWithCPUCount() {
    func measure(_ cpus: Int) -> UInt64 {
      let states = cluster()
      let ranges = [CPUIdleRange](repeating: CPUIdleRange(start: 0, count: 3)!, count: cpus)
      let capabilities = all
      guard let bytes = IdleResidencyBook.byteCount(cpuCount: cpus, widestCount: 3) else {
        XCTFail()
        return 0
      }
      let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
      let buffer = UnsafeMutableBufferPointer<IdleState>.allocate(capacity: 3)
      defer {
        memory.deallocate()
        buffer.deallocate()
      }
      buffer.initialize(
        repeating: IdleState(power: 0, entryLatency: 0, exitLatency: 0, targetResidency: 0))
      let time: UInt64? = withSet(states, ranges) { set in
        guard
          let book = IdleResidencyBook(
            initializing: memory, cpuCount: cpus, widestCount: set.widestCount)
        else { return 0 }
        var failures = 0
        var best = UInt64.max
        for round in 0..<8 {
          let start = Self.nanoseconds()
          for step in 0..<20_000 {
            let iteration = round * 20_000 + step
            let cpu = (iteration &* 31) % cpus
            guard set.schedulerStates(cpu: cpu, capabilities: capabilities, into: buffer) == 3,
              let chosen = selectIdleState(
                UnsafeBufferPointer(buffer), predictedIdleNS: UInt64(iteration % 7) * 1_000_000,
                wakeLatencyToleranceNS: .max),
              set.suspendState(cpu: cpu, capabilities: capabilities) == 2,
              book.enter(cpu: cpu, state: chosen, at: UInt64(iteration)),
              book.leave(cpu: cpu, at: UInt64(iteration) + 1) == chosen
            else {
              failures &+= 1
              continue
            }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(failures, 0)
        return best
      }
      guard let time, time != 0 else {
        XCTFail("idle tables for \(cpus) CPUs were refused")
        return 0
      }
      return time
    }
    let small = measure(16)
    let large = measure(4_096)
    print("idle path: \(Double(large) / 20_000) ns per idle entry and exit on 4,096 CPUs")
    print("idle path batch times (ns per 20000): 16 CPUs \(small), 4096 CPUs \(large)")
    XCTAssertLessThanOrEqual(large, small * 3 + 1_000_000)
  }
}
