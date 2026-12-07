import XCTest

@testable import TarwinPanic

final class CriticalServiceTests: XCTestCase {
  private let initProcess: UInt64 = 1

  private func withTable(
    capacity: Int = 8, policy: CriticalServicePolicy = .standard,
    _ body: (inout CriticalServiceTable) -> Void
  ) {
    let storage = UnsafeMutableBufferPointer<CriticalServiceSlot>.allocate(capacity: capacity)
    defer { storage.deallocate() }
    var table = CriticalServiceTable(storage: storage, policy: policy)!
    XCTAssertTrue(table.registerSupervisor(process: initProcess))
    body(&table)
  }

  func testLosingTheSupervisorPanics() {
    withTable { table in
      XCTAssertEqual(
        table.processLost(process: initProcess, reason: 11, now: 5, cpu: 3),
        .panic(.criticalProcessExited(cpu: 3, process: initProcess, terminationReason: 11)))
    }
  }

  func testALostServiceIsHandedToTheSupervisorAndRestarted() {
    withTable { table in
      XCTAssertEqual(table.register(service: 7, process: 100, caller: initProcess, now: 0), .registered)
      XCTAssertNil(table.nextDeadline)
      guard case .restart(let service, let deadline) =
        table.processLost(process: 100, reason: 9, now: 1_000, cpu: 0)
      else { return XCTFail("not handed to the supervisor") }
      XCTAssertEqual(service, 7)
      XCTAssertEqual(deadline, 1_000 + table.policy.restartDeadlineNanoseconds)
      XCTAssertEqual(table.nextDeadline, deadline)
      XCTAssertEqual(table.poll(now: deadline - 1, cpu: 0), .none)
      XCTAssertEqual(table.register(service: 7, process: 101, caller: initProcess, now: 1_000), .restarted)
      XCTAssertNil(table.nextDeadline)
      XCTAssertEqual(table.poll(now: deadline + 1, cpu: 0), .none)
      // The old process is no longer the service; the new one is.
      guard case .restart = table.processLost(process: 101, reason: 9, now: deadline + 2, cpu: 0)
      else { return XCTFail("replacement not supervised") }
    }
  }

  func testAServiceNotRestartedInTimePanics() {
    withTable { table in
      XCTAssertEqual(table.register(service: 7, process: 100, caller: initProcess, now: 0), .registered)
      XCTAssertEqual(table.register(service: 8, process: 200, caller: initProcess, now: 0), .registered)
      guard case .restart(_, let deadline) =
        table.processLost(process: 200, reason: 9, now: 50, cpu: 0)
      else { return XCTFail() }
      guard case .panic(let cause) = table.poll(now: deadline, cpu: 2) else {
        return XCTFail("deadline passed without a panic")
      }
      XCTAssertEqual(cause.code, .systemCriticalProcessLost)
      XCTAssertEqual(cause.reason, .criticalServiceNotRestarted)
      XCTAssertEqual(cause.subject, 8)
      XCTAssertEqual(cause.cpu, 2)
    }
  }

  func testAReplacementAtOrAfterItsDeadlineIsNotWithinIt() {
    let policy = CriticalServicePolicy(
      restartDeadlineNanoseconds: 100, maximumLosses: 3, windowNanoseconds: 1_000)!
    withTable(policy: policy) { table in
      XCTAssertEqual(table.register(service: 7, process: 100, caller: initProcess, now: 0), .registered)
      guard case .restart(_, let deadline) =
        table.processLost(process: 100, reason: 9, now: 50, cpu: 0)
      else { return XCTFail() }
      XCTAssertEqual(deadline, 150)
      XCTAssertEqual(
        table.register(service: 7, process: 101, caller: initProcess, now: deadline - 1),
        .restarted)
    }

    withTable(policy: policy) { table in
      XCTAssertEqual(table.register(service: 7, process: 100, caller: initProcess, now: 0), .registered)
      guard case .restart(_, let deadline) =
        table.processLost(process: 100, reason: 9, now: 50, cpu: 0)
      else { return XCTFail() }
      XCTAssertEqual(
        table.register(service: 7, process: 101, caller: initProcess, now: deadline),
        .refused,
        "the deadline instant is already a miss")
      XCTAssertEqual(table.nextDeadline, deadline)
      XCTAssertEqual(
        table.register(service: 7, process: 102, caller: initProcess, now: deadline + 1),
        .refused)
      guard case .panic(let cause) = table.poll(now: deadline, cpu: 2) else {
        return XCTFail("a refused late replacement cleared the outstanding deadline")
      }
      XCTAssertEqual(cause.reason, .criticalServiceNotRestarted)
      XCTAssertEqual(cause.subject, 7)
    }
  }

  func testTheEarliestOutstandingDeadlineIsTheOneArmed() {
    withTable { table in
      for service in 1...4 as ClosedRange<UInt64> {
        XCTAssertEqual(
          table.register(service: service, process: 100 + service, caller: initProcess, now: 0),
          .registered)
      }
      guard case .restart(_, let first) = table.processLost(process: 102, reason: 0, now: 10, cpu: 0),
        case .restart(_, let second) = table.processLost(process: 104, reason: 0, now: 20, cpu: 0)
      else { return XCTFail() }
      XCTAssertEqual(table.nextDeadline, first)
      XCTAssertEqual(table.register(service: 2, process: 900, caller: initProcess, now: 20), .restarted)
      XCTAssertEqual(table.nextDeadline, second)
      XCTAssertEqual(table.poll(now: first, cpu: 0), .none, "service 2 was restarted")
      guard case .panic(let cause) = table.poll(now: second, cpu: 0) else { return XCTFail() }
      XCTAssertEqual(cause.subject, 4)
    }
  }

  func testTheSupervisorsOwnReportThatItCannotRestartPanics() {
    withTable { table in
      XCTAssertEqual(table.register(service: 7, process: 100, caller: initProcess, now: 0), .registered)
      // Only meaningful for a service that is actually down, from the supervisor.
      XCTAssertEqual(table.restartFailed(service: 7, caller: initProcess, cpu: 0), .none)
      _ = table.processLost(process: 100, reason: 9, now: 1, cpu: 0)
      XCTAssertEqual(table.restartFailed(service: 7, caller: 555, cpu: 0), .none)
      guard case .panic(let cause) = table.restartFailed(service: 7, caller: initProcess, cpu: 1)
      else { return XCTFail() }
      XCTAssertEqual(cause.reason, .criticalServiceNotRestarted)
      XCTAssertEqual(cause.subject, 7)
    }
  }

  func testAServiceThatKeepsDyingCannotBeRestarted() {
    let policy = CriticalServicePolicy(
      restartDeadlineNanoseconds: 100, maximumLosses: 3, windowNanoseconds: 1_000)!
    withTable(policy: policy) { table in
      var process: UInt64 = 100
      XCTAssertEqual(table.register(service: 7, process: process, caller: initProcess, now: 0), .registered)
      var now: UInt64 = 0
      for _ in 0..<2 {
        guard case .restart = table.processLost(process: process, reason: 0, now: now, cpu: 0)
        else { return XCTFail("panicked early") }
        process += 1
        now += 10
        XCTAssertEqual(table.register(service: 7, process: process, caller: initProcess, now: now), .restarted)
      }
      guard case .panic(let cause) = table.processLost(process: process, reason: 0, now: now, cpu: 0)
      else { return XCTFail("crash loop not stopped") }
      XCTAssertEqual(cause.reason, .criticalServiceNotRestarted)
      XCTAssertEqual(cause.subject, 7)
    }
  }

  func testLossesFarApartAreNotACrashLoop() {
    let policy = CriticalServicePolicy(
      restartDeadlineNanoseconds: 100, maximumLosses: 2, windowNanoseconds: 1_000)!
    withTable(policy: policy) { table in
      var process: UInt64 = 100
      XCTAssertEqual(table.register(service: 7, process: process, caller: initProcess, now: 0), .registered)
      var now: UInt64 = 0
      for _ in 0..<50 {
        guard case .restart = table.processLost(process: process, reason: 0, now: now, cpu: 0)
        else { return XCTFail("isolated loss treated as a loop") }
        process += 1
        XCTAssertEqual(table.register(service: 7, process: process, caller: initProcess, now: now), .restarted)
        now += 1_000
      }
    }
  }

  func testOnlyTheSupervisorRegistersServices() {
    withTable(capacity: 2) { table in
      XCTAssertEqual(table.register(service: 7, process: 100, caller: 100, now: 0), .refused)
      XCTAssertEqual(table.register(service: 7, process: initProcess, caller: initProcess, now: 0), .refused)
      XCTAssertEqual(table.register(service: 7, process: 100, caller: initProcess, now: 0), .registered)
      XCTAssertEqual(
        table.register(service: 7, process: 101, caller: initProcess, now: 0), .refused,
        "a running service is not replaced")
      XCTAssertEqual(
        table.register(service: 8, process: 100, caller: initProcess, now: 0), .refused,
        "one process backs one service")
      XCTAssertEqual(table.register(service: 8, process: 102, caller: initProcess, now: 0), .registered)
      XCTAssertEqual(
        table.register(service: 9, process: 103, caller: initProcess, now: 0), .refused, "table full")
      XCTAssertFalse(table.registerSupervisor(process: 2), "the supervisor is never replaced")
    }
  }

  func testACriticalProcessNobodySupervisesPanicsWhenLost() {
    withTable { table in
      XCTAssertEqual(
        table.processLost(process: 4242, reason: 6, now: 0, cpu: 1),
        .panic(.criticalProcessExited(cpu: 1, process: 4242, terminationReason: 6)))
    }
  }

  func testNothingRegistersBeforeTheSupervisorExists() {
    let storage = UnsafeMutableBufferPointer<CriticalServiceSlot>.allocate(capacity: 2)
    defer { storage.deallocate() }
    var table = CriticalServiceTable(storage: storage)!
    XCTAssertEqual(table.register(service: 7, process: 100, caller: 0, now: 0), .refused)
    XCTAssertFalse(table.registerSupervisor(process: 0))
    XCTAssertEqual(table.poll(now: .max, cpu: 0), .none)
  }

  /// The timer path with nothing lost, and the loss path with a full table:
  /// the first is constant, the second bounded by the table's fixed size.
  func testSupervisionBenchmarkWithAFullTable() {
    let storage = UnsafeMutableBufferPointer<CriticalServiceSlot>.allocate(capacity: 256)
    defer { storage.deallocate() }
    let tableMemory = UnsafeMutablePointer<CriticalServiceTable>.allocate(capacity: 1)
    defer {
      tableMemory.deinitialize(count: 1)
      tableMemory.deallocate()
    }
    tableMemory.initialize(to: CriticalServiceTable(storage: storage)!)
    XCTAssertTrue(tableMemory.pointee.registerSupervisor(process: initProcess))
    for service in 1...256 as ClosedRange<UInt64> {
      XCTAssertEqual(
        tableMemory.pointee.register(service: service, process: 1_000 + service, caller: initProcess, now: 0),
        .registered)
    }
    var generation: UInt64 = 1_256
    var now: UInt64 = 0
    // The measurement closure captures the copyable pointer, never the
    // noncopyable table itself; it runs synchronously while the table lives.
    measure {
      for _ in 0..<2_000 {
        now += tableMemory.pointee.policy.windowNanoseconds
        XCTAssertEqual(tableMemory.pointee.poll(now: now, cpu: 0), .none)
        guard case .restart = tableMemory.pointee.processLost(
          process: generation, reason: 0, now: now, cpu: 0)
        else { return XCTFail() }
        generation += 1
        XCTAssertEqual(
          tableMemory.pointee.register(
            service: 256, process: generation, caller: initProcess, now: now), .restarted)
      }
    }
  }
}
