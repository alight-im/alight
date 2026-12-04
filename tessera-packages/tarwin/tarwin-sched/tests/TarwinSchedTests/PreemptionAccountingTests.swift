import KCore
import XCTest

@testable import TarwinSched

/// A CPU's interrupt mask as nesting depth, the way an architecture's token
/// is its prior mask state.
private final class TestCPU {
  var masked = 0
  var clock: UInt64 = 0
  var clockReads = 0
  var monitor = PreemptionBudgetMonitor()
  var windows: [PreemptionWindow] = []
}

private struct TestMask: KernelInterruptMask, PreemptionMaskSource {
  let cpu: TestCPU
  func maskInterrupts() -> Int {
    cpu.masked += 1
    return cpu.masked - 1
  }
  func restoreInterrupts(_ token: Int) { cpu.masked = token }
}

private struct TestAccounting: PreemptionAccounting {
  let cpu: TestCPU
  func now() -> UInt64 {
    cpu.clockReads += 1
    return cpu.clock
  }
  func withMonitor<Result>(_ body: (inout PreemptionBudgetMonitor) -> Result) -> Result {
    XCTAssertGreaterThan(cpu.masked, 0, "the monitor is touched with interrupts masked")
    return body(&cpu.monitor)
  }
  func closed(_ window: PreemptionWindow) { cpu.windows.append(window) }
}

// The composition's one line: the accounted mask is kcore's lock mask.
extension PreemptionAccountedMask: KernelInterruptMask {}

/// Section 12.9: the time preemption stays off is measured where it is
/// turned off, under the kernel's own spin locks.
final class PreemptionAccountingTests: XCTestCase {
  private func mask(_ cpu: TestCPU) -> PreemptionAccountedMask<TestMask, TestAccounting> {
    PreemptionAccountedMask(base: TestMask(cpu: cpu), accounting: TestAccounting(cpu: cpu))
  }

  func testASpinLockHoldIsOneWindow() {
    let cpu = TestCPU()
    let lock = InterruptMaskingSpinLock(mask: mask(cpu))
    cpu.clock = 1_000
    let token = lock.lock(pause: {})
    XCTAssertEqual(cpu.masked, 1)
    cpu.clock = 6_000
    lock.unlock(token)
    XCTAssertEqual(cpu.masked, 0)
    XCTAssertEqual(
      cpu.windows,
      [PreemptionWindow(kind: .spinlock, enteredAt: 1_000, exitedAt: 6_000, status: .withinBudget)])
    XCTAssertEqual(cpu.windows[0].length, 5_000)
  }

  func testNestedLocksAndPerCPUSectionsAreOneWindowFromTheOutermostEntry() {
    let cpu = TestCPU()
    let accounted = mask(cpu)
    let outer = InterruptMaskingTicketSpinLock(mask: accounted)
    let inner = InterruptMaskingSpinLock(mask: accounted)
    cpu.clock = 100
    let section = accounted.enterPerCPUSection()
    cpu.clock = 200
    let outerToken = outer.lock(pause: {})
    cpu.clock = 300
    inner.withCritical(pause: {}) { cpu.clock = 400 }
    XCTAssertTrue(cpu.windows.isEmpty)
    cpu.clock = 500
    outer.unlock(outerToken)
    XCTAssertTrue(cpu.windows.isEmpty)
    XCTAssertEqual(cpu.masked, 1)
    cpu.clock = 100 + PreemptionCriticalSection.limitNS + 1
    accounted.leavePerCPUSection(section)
    XCTAssertEqual(cpu.masked, 0)
    XCTAssertEqual(cpu.windows.count, 1)
    XCTAssertEqual(cpu.windows[0].enteredAt, 100)
    XCTAssertEqual(cpu.windows[0].status, .exceeded)
    XCTAssertEqual(cpu.windows[0].kind, .perCPU)
    // The clock is read where the window opens and where it closes only.
    XCTAssertEqual(cpu.clockReads, 2)
  }

  func testAFailedTryLockLeavesNoWindowOpen() {
    let cpu = TestCPU()
    let lock = InterruptMaskingSpinLock(mask: mask(cpu))
    cpu.clock = 10
    let token = lock.lock(pause: {})
    cpu.clock = 20
    XCTAssertNil(lock.tryLock())
    XCTAssertEqual(cpu.masked, 1)
    XCTAssertTrue(cpu.windows.isEmpty)
    cpu.clock = 30
    lock.unlock(token)
    XCTAssertEqual(cpu.windows.map(\.length), [20])
    XCTAssertNil(cpu.monitor.openedAt)
    // The next hold is a window of its own.
    cpu.clock = 1_000_000
    lock.withCritical(pause: {}) { cpu.clock += 7 }
    XCTAssertEqual(cpu.windows.map(\.length), [20, 7])
    XCTAssertEqual(cpu.windows.map(\.status), [.withinBudget, .withinBudget])
  }

  func testAClockThatRunsBackwardsFailsTheWindow() {
    let cpu = TestCPU()
    let lock = InterruptMaskingSpinLock(mask: mask(cpu))
    cpu.clock = 500
    let token = lock.lock(pause: {})
    cpu.clock = 499
    lock.unlock(token)
    XCTAssertEqual(cpu.masked, 0)
    XCTAssertEqual(cpu.windows.map(\.status), [.nonMonotonicClock])
    XCTAssertEqual(cpu.windows[0].length, 0)
    // The locks keep working on a CPU whose monitor has failed.
    lock.withCritical(pause: {}) { XCTAssertEqual(cpu.masked, 1) }
    XCTAssertEqual(cpu.masked, 0)
    XCTAssertEqual(cpu.windows.count, 1)
  }

  /// Mean cost of one accounted lock and unlock with `depth` sections
  /// already open on the CPU.
  private func holdCost(depth: Int) -> Double {
    let cpu = TestCPU()
    let accounted = mask(cpu)
    let lock = InterruptMaskingSpinLock(mask: accounted)
    var tokens: [Int] = []
    for _ in 0..<depth { tokens.append(accounted.enterPerCPUSection()) }
    let rounds = 20_000
    var best = Double.infinity
    for _ in 0..<20 {
      cpu.windows.removeAll(keepingCapacity: true)
      let clock = ContinuousClock()
      let start = clock.now
      for _ in 0..<rounds { lock.unlock(lock.lock(pause: {})) }
      let elapsed = clock.now - start
      let ns =
        Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
      best = min(best, ns / Double(rounds))
    }
    for token in tokens.reversed() { accounted.leavePerCPUSection(token) }
    return best
  }

  func testAccountingCostIsIndependentOfNestingDepth() {
    let shallow = holdCost(depth: 0)
    let deep = holdCost(depth: 10_000)
    print("accounted lock and unlock: \(shallow) ns at depth 0, \(deep) ns at depth 10,000")
    XCTAssertLessThan(deep, shallow * 4 + 1_000)
  }
}

/// Section 12.9's CI gate: completed windows are checked as trace evidence,
/// in constant time per record, without rescanning the run.
final class PreemptionTraceCheckerTests: XCTestCase {
  private func window(
    _ enteredAt: UInt64, _ exitedAt: UInt64,
    status: PreemptionBudgetStatus = .withinBudget
  ) -> PreemptionWindow {
    PreemptionWindow(kind: .spinlock, enteredAt: enteredAt, exitedAt: exitedAt, status: status)
  }

  private func makeChecker(
    storage: UnsafeMutableBufferPointer<PreemptionTraceCPUState>
  ) -> PreemptionTraceChecker? {
    unsafe PreemptionTraceChecker(storage: storage)
  }

  func testInterleavedCPUsAreIndependentAndAdjacentWindowsAreClean() {
    var backing = Array(repeating: PreemptionTraceCPUState(), count: 2)
    backing.withUnsafeMutableBufferPointer { storage in
      guard var checker = makeChecker(storage: storage) else {
        XCTFail("valid fixed storage refused")
        return
      }
      XCTAssertNil(checker.record(window(0, 100), on: 0))
      XCTAssertNil(checker.record(window(50, 150), on: 1))
      XCTAssertNil(checker.record(window(100, 200), on: 0))
      XCTAssertNil(checker.record(window(150, 260), on: 1))
      XCTAssertTrue(checker.verdict.passes)
      XCTAssertEqual(checker.verdict.windows, 4)
      XCTAssertEqual(checker.verdict.longestWindow, 110)
    }
  }

  func testBudgetAndClockFailuresCloseTheVerdict() {
    var backing = Array(repeating: PreemptionTraceCPUState(), count: 1)
    backing.withUnsafeMutableBufferPointer { storage in
      guard var checker = makeChecker(storage: storage) else {
        XCTFail("valid fixed storage refused")
        return
      }
      XCTAssertNil(checker.record(window(0, 100, status: .exceeded), on: 0))
      XCTAssertFalse(checker.verdict.passes)
      XCTAssertEqual(checker.verdict.overBudget, 1)
      XCTAssertNil(checker.record(window(100, 200, status: .nonMonotonicClock), on: 0))
      XCTAssertEqual(checker.verdict.nonMonotonicClock, 1)
      XCTAssertFalse(checker.verdict.passes)
    }
  }

  func testALateNonOverlappingWindowIsOutOfOrderNotOverlapping() {
    var backing = Array(repeating: PreemptionTraceCPUState(), count: 1)
    backing.withUnsafeMutableBufferPointer { storage in
      guard var checker = makeChecker(storage: storage) else {
        XCTFail("valid fixed storage refused")
        return
      }
      XCTAssertNil(checker.record(window(100, 200), on: 0))
      XCTAssertEqual(checker.record(window(0, 60), on: 0), .outOfOrder)
      XCTAssertEqual(checker.verdict.outOfOrder, 1)
      XCTAssertEqual(checker.verdict.overlapping, 0)
      XCTAssertFalse(checker.verdict.passes)
    }
  }

  func testOverlappingExecutionOnOneCPUIsImpossibleEvidence() {
    var backing = Array(repeating: PreemptionTraceCPUState(), count: 1)
    backing.withUnsafeMutableBufferPointer { storage in
      guard var checker = makeChecker(storage: storage) else {
        XCTFail("valid fixed storage refused")
        return
      }
      XCTAssertNil(checker.record(window(100, 200), on: 0))
      XCTAssertEqual(checker.record(window(150, 250), on: 0), .overlapping)
      XCTAssertEqual(checker.verdict.overlapping, 1)
      XCTAssertEqual(checker.verdict.outOfOrder, 0)
      XCTAssertFalse(checker.verdict.passes)
    }
  }

  func testAnUnknownCPUIsNotEvidence() {
    var backing = Array(repeating: PreemptionTraceCPUState(), count: 1)
    backing.withUnsafeMutableBufferPointer { storage in
      guard var checker = makeChecker(storage: storage) else {
        XCTFail("valid fixed storage refused")
        return
      }
      XCTAssertEqual(checker.record(window(0, 100), on: 1), .unknownCPU)
      XCTAssertEqual(checker.verdict.windows, 0)
      XCTAssertEqual(checker.verdict.unknownCPUs, 1)
      XCTAssertFalse(checker.verdict.passes)
    }
  }

  /// Mean recording cost with the given processor count and existing trace
  /// length. Both must be irrelevant to one record: the checker keeps its
  /// verdict incrementally and indexes processor state directly.
  private func recordCost(cpus: Int, existing: Int) -> Double {
    var backing = Array(repeating: PreemptionTraceCPUState(), count: cpus)
    return backing.withUnsafeMutableBufferPointer { storage in
      guard var checker = makeChecker(storage: storage) else { return .infinity }
      var at: UInt64 = 0
      for i in 0..<existing {
        _ = checker.record(window(at, at + 10), on: i % cpus)
        at += 1_000
      }
      let rounds = 20_000
      var best = Double.infinity
      for _ in 0..<12 {
        let clock = ContinuousClock()
        let start = clock.now
        for i in 0..<rounds {
          _ = checker.record(window(at, at + 10), on: i % cpus)
          at += 1_000
        }
        let elapsed = clock.now - start
        let ns = Double(elapsed.components.seconds) * 1e9
          + Double(elapsed.components.attoseconds) / 1e9
        best = min(best, ns / Double(rounds))
      }
      return best
    }
  }

  func testRecordingCostIsIndependentOfTraceAndMachineSize() {
    let small = recordCost(cpus: 4, existing: 0)
    let long = recordCost(cpus: 4, existing: 20_000)
    let wide = recordCost(cpus: PreemptionTraceChecker.maximumCPUs, existing: 20_000)
    print("preemption trace record: \(small) ns fresh/4 CPUs, \(long) ns long/4, \(wide) ns long/4096")
    XCTAssertLessThan(long, small * 4 + 1_000)
    XCTAssertLessThan(wide, small * 4 + 1_000)
  }
}
