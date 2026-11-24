import TarwinPower
import TarwinSched
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A CPU whose firmware takes some states and not others, and which records
/// what it was asked to enter.
private final class ModelPort: IdleEntryPort {
  var unenterable: [IdleEntry] = []
  var answers: [IdleEntry: IdleStay] = [:]
  var entered: [IdleEntry] = []

  func admits(_ entry: IdleEntry) -> Bool { !unenterable.contains(entry) }

  func enter(_ entry: IdleEntry) -> IdleStay {
    entered.append(entry)
    if entry == .architectural { return answers[entry] ?? .stayed(contextLost: false) }
    return answers[entry] ?? .stayed(contextLost: false)
  }
}

extension IdleEntry: Hashable {
  public func hash(into hasher: inout Hasher) {
    switch self {
    case .architectural: hasher.combine(0)
    case .firmwareCall(let value): hasher.combine(1); hasher.combine(value)
    case .monitorWait(let value): hasher.combine(2); hasher.combine(value)
    case .portRead(let value): hasher.combine(3); hasher.combine(value)
    }
  }
}

final class IdleEntryPathTests: XCTestCase {
  private let retention = IdleEntry.firmwareCall(0x0000_0001)
  private let powerDown = IdleEntry.firmwareCall(0x4000_0003)
  private let all = IdleCapabilities(wakesWithoutLocalTimer: true, restoresContext: true)

  private func cluster() -> [CPUIdleState] {
    [
      .architectural,
      CPUIdleState(
        deviceTree: retention, entryLatencyUS: 40, exitLatencyUS: 60, minResidencyUS: 500,
        localTimerStops: false, losesContext: false)!,
      CPUIdleState(
        deviceTree: powerDown, entryLatencyUS: 300, exitLatencyUS: 700, minResidencyUS: 5_000,
        localTimerStops: true, losesContext: true)!,
    ]
  }

  /// A machine of `cpus` CPUs that share the cluster's table, with its
  /// residency book and withdrawals.
  private func withMachine<R>(
    cpus: Int = 2, states: [CPUIdleState]? = nil,
    _ body: (
      borrowing CPUIdleStateSet, borrowing IdleResidencyBook, borrowing IdleStateWithdrawals
    ) -> R
  ) -> R? {
    let states = states ?? cluster()
    let ranges = [CPUIdleRange](
      repeating: CPUIdleRange(start: 0, count: states.count)!, count: cpus)
    return states.withUnsafeBufferPointer { stateBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer -> R? in
        guard let set = CPUIdleStateSet(states: stateBuffer, ranges: rangeBuffer),
          let bookBytes = IdleResidencyBook.byteCount(
            cpuCount: cpus, widestCount: set.widestCount),
          let withdrawalBytes = IdleStateWithdrawals.byteCount(cpuCount: cpus)
        else { return nil }
        let bookMemory = UnsafeMutableRawBufferPointer.allocate(
          byteCount: bookBytes, alignment: 8)
        let withdrawalMemory = UnsafeMutableRawBufferPointer.allocate(
          byteCount: withdrawalBytes, alignment: 8)
        defer {
          bookMemory.deallocate()
          withdrawalMemory.deallocate()
        }
        guard
          let book = IdleResidencyBook(
            initializing: bookMemory, cpuCount: cpus, widestCount: set.widestCount),
          let withdrawals = IdleStateWithdrawals(
            initializing: withdrawalMemory, cpuCount: cpus)
        else { return nil }
        return body(set, book, withdrawals)
      }
    }
  }

  func testChosenStateIsEnteredAndItsStayCounted() {
    let port = ModelPort()
    port.answers[powerDown] = .stayed(contextLost: true)
    var clock: UInt64 = 1_000
    let done: Bool? = withMachine { set, book, withdrawals in
      let deep = set.enterIdle(
        cpu: 1, index: 2, port: port, book: book, withdrawals: withdrawals,
        bootNow: {
          clock += 250
          return clock
        })
      XCTAssertEqual(deep?.state, 2)
      XCTAssertEqual(deep?.stay, .stayed(contextLost: true))
      XCTAssertEqual(deep?.contextLost, true)
      XCTAssertEqual(deep?.waitedInstead, false)
      XCTAssertEqual(deep?.withdrew, false)
      let shallow = set.enterIdle(
        cpu: 1, index: 1, port: port, book: book, withdrawals: withdrawals,
        bootNow: {
          clock += 100
          return clock
        })
      XCTAssertEqual(shallow?.state, 1)
      XCTAssertEqual(shallow?.contextLost, false)
      XCTAssertEqual(port.entered, [powerDown, retention])
      // The time between the two clock readings of each pass is the stay.
      XCTAssertEqual(book.residency(cpu: 1, state: 2)?.nanoseconds, 250)
      XCTAssertEqual(book.residency(cpu: 1, state: 2)?.entries, 1)
      XCTAssertEqual(book.residency(cpu: 1, state: 1)?.nanoseconds, 100)
      XCTAssertEqual(book.residency(cpu: 0, state: 2)?.entries, 0)
      return true
    }
    XCTAssertEqual(done, true)
  }

  func testRejectedStateIsWithdrawnAndTheCPUStillWaits() {
    let port = ModelPort()
    port.answers[powerDown] = .rejected
    let done: Bool? = withMachine { set, book, withdrawals in
      let first = set.enterIdle(
        cpu: 0, index: 2, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 })
      XCTAssertEqual(first?.withdrew, true)
      XCTAssertEqual(first?.waitedInstead, true)
      XCTAssertEqual(first?.stay, .stayed(contextLost: false))
      // The CPU waited: firmware's refusal did not turn idle into a spin.
      XCTAssertEqual(port.entered, [powerDown, .architectural])
      XCTAssertTrue(withdrawals.isWithdrawn(cpu: 0, state: 2))
      XCTAssertFalse(withdrawals.isWithdrawn(cpu: 1, state: 2))

      // The same request now gets the next state down; firmware is not
      // asked for the rejected one again.
      port.entered = []
      let second = set.enterIdle(
        cpu: 0, index: 2, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 })
      XCTAssertEqual(second?.state, 1)
      XCTAssertEqual(second?.waitedInstead, false)
      XCTAssertEqual(port.entered, [retention])
      // Another CPU of the cluster still has it.
      port.entered = []
      port.answers[powerDown] = .stayed(contextLost: true)
      XCTAssertEqual(
        set.enterIdle(
          cpu: 1, index: 2, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 })?
          .state, 2)

      // The governor stops choosing it for that CPU.
      let table = UnsafeMutableBufferPointer<IdleState>.allocate(capacity: 3)
      defer { table.deallocate() }
      table.initialize(
        repeating: IdleState(power: 0, entryLatency: 0, exitLatency: 0, targetResidency: 0))
      XCTAssertEqual(
        set.schedulerStates(cpu: 0, capabilities: all, withdrawals: withdrawals, into: table), 3)
      XCTAssertEqual(
        selectIdleState(
          UnsafeBufferPointer(table), predictedIdleNS: .max, wakeLatencyToleranceNS: .max), 1)
      XCTAssertEqual(
        set.schedulerStates(cpu: 1, capabilities: all, withdrawals: withdrawals, into: table), 3)
      XCTAssertEqual(
        selectIdleState(
          UnsafeBufferPointer(table), predictedIdleNS: .max, wakeLatencyToleranceNS: .max), 2)

      withdrawals.reinstate(cpu: 0)
      XCTAssertEqual(withdrawals.withdrawnCount(cpu: 0), 0)
      XCTAssertEqual(
        set.enterIdle(
          cpu: 0, index: 2, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 })?
          .state, 2)
      return true
    }
    XCTAssertEqual(done, true)
  }

  func testRefusalWaitsThisOnceAndKeepsTheState() {
    let port = ModelPort()
    port.answers[retention] = .refused
    let done: Bool? = withMachine { set, book, withdrawals in
      let report = set.enterIdle(
        cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 })
      XCTAssertEqual(report?.waitedInstead, true)
      XCTAssertEqual(report?.withdrew, false)
      XCTAssertEqual(port.entered, [retention, .architectural])
      XCTAssertEqual(withdrawals.withdrawnCount(cpu: 0), 0)
      port.answers[retention] = nil
      port.entered = []
      _ = set.enterIdle(
        cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 })
      XCTAssertEqual(port.entered, [retention])
      return true
    }
    XCTAssertEqual(done, true)
  }

  func testWakeAlreadySentEndsThePassWithoutAnotherWait() {
    let port = ModelPort()
    port.answers[retention] = .woken
    let done: Bool? = withMachine { set, book, withdrawals in
      let report = set.enterIdle(
        cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 })
      XCTAssertEqual(report?.stay, .woken)
      XCTAssertEqual(report?.waitedInstead, false)
      XCTAssertEqual(port.entered, [retention])
      // The CPU is not left marked idle.
      XCTAssertNotNil(
        set.enterIdle(
          cpu: 0, index: 0, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 }))
      return true
    }
    XCTAssertEqual(done, true)
  }

  func testStatesThePortCannotEnterAreWithdrawnAtBoot() {
    let port = ModelPort()
    port.unenterable = [powerDown]
    let done: Bool? = withMachine { set, book, withdrawals in
      XCTAssertEqual(set.withdrawUnenterable(cpu: 0, port: port, withdrawals: withdrawals), 1)
      XCTAssertNil(set.withdrawUnenterable(cpu: 2, port: port, withdrawals: withdrawals))
      let report = set.enterIdle(
        cpu: 0, index: 2, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 })
      XCTAssertEqual(report?.state, 1)
      XCTAssertEqual(port.entered, [retention])
      return true
    }
    XCTAssertEqual(done, true)
  }

  func testCPUWithNoStateLeftWaitsArchitecturally() {
    // An ACPI x64 table can start with an MWAIT state instead of the halt.
    let states = [
      CPUIdleState(
        cState: .monitorWait(0x00), type: 1, latencyUS: 1, residencyFactor: 2,
        timerAlwaysRuns: true)!,
      CPUIdleState(
        cState: .monitorWait(0x20), type: 3, latencyUS: 100, residencyFactor: 2,
        timerAlwaysRuns: true)!,
    ]
    let port = ModelPort()
    port.unenterable = [.monitorWait(0x00), .monitorWait(0x20)]
    let done: Bool? = withMachine(states: states) { set, book, withdrawals in
      XCTAssertEqual(set.withdrawUnenterable(cpu: 0, port: port, withdrawals: withdrawals), 2)
      let report = set.enterIdle(
        cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 })
      XCTAssertEqual(report?.state, 0)
      XCTAssertEqual(report?.waitedInstead, true)
      XCTAssertEqual(report?.withdrew, false)
      XCTAssertEqual(port.entered, [.architectural])
      XCTAssertEqual(book.residency(cpu: 0, state: 0)?.entries, 1)
      return true
    }
    XCTAssertEqual(done, true)
  }

  func testRequestsOutsideTheTablesEnterNothing() {
    let port = ModelPort()
    let done: Bool? = withMachine { set, book, withdrawals in
      for (cpu, index) in [(2, 0), (-1, 0), (0, 3), (0, -1)] {
        XCTAssertNil(
          set.enterIdle(
            cpu: cpu, index: index, port: port, book: book, withdrawals: withdrawals,
            bootNow: { 0 }))
      }
      // A CPU the book already has idle is not entered a second time.
      XCTAssertTrue(book.enter(cpu: 0, state: 0, at: 0))
      XCTAssertNil(
        set.enterIdle(
          cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals, bootNow: { 0 }))
      XCTAssertEqual(port.entered, [])
      XCTAssertFalse(withdrawals.withdraw(cpu: 0, state: 64))
      XCTAssertFalse(withdrawals.withdraw(cpu: 2, state: 0))
      return true
    }
    XCTAssertEqual(done, true)
    XCTAssertNil(IdleStateWithdrawals.byteCount(cpuCount: 0))
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  /// A pass touches the CPU's own slice, row and word only: it costs the
  /// same on 16 CPUs and on 4,096, with some of each CPU's states withdrawn.
  func testEntryPathCostDoesNotGrowWithCPUCount() {
    struct QuietPort: IdleEntryPort {
      func admits(_ entry: IdleEntry) -> Bool { true }
      func enter(_ entry: IdleEntry) -> IdleStay { .stayed(contextLost: false) }
    }
    func measure(_ cpus: Int) -> UInt64 {
      let time: UInt64? = withMachine(cpus: cpus) { set, book, withdrawals in
        for cpu in stride(from: 0, to: cpus, by: 3) {
          _ = withdrawals.withdraw(cpu: cpu, state: 2)
        }
        let port = QuietPort()
        var failures = 0
        var best = UInt64.max
        for round in 0..<8 {
          let start = Self.nanoseconds()
          for step in 0..<20_000 {
            let iteration = round * 20_000 + step
            let cpu = (iteration &* 31) % cpus
            let report = set.enterIdle(
              cpu: cpu, index: iteration % 3, port: port, book: book, withdrawals: withdrawals,
              bootNow: { UInt64(iteration) })
            if report == nil { failures &+= 1 }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(failures, 0)
        return best
      }
      return time ?? 0
    }
    let small = measure(16)
    let large = measure(4_096)
    XCTAssertNotEqual(small, 0)
    XCTAssertNotEqual(large, 0)
    print("idle entry path: \(Double(large) / 20_000) ns per pass on 4,096 CPUs")
    print("idle entry path batch times (ns per 20000): 16 CPUs \(small), 4096 CPUs \(large)")
    XCTAssertLessThanOrEqual(large, small * 3 + 1_000_000)
  }
}
