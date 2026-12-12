import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private final class CompletionResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?

  func store(_ value: Value) {
    lock.lock()
    stored = value
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

private final class CompletionAsyncResult<Value>: @unchecked Sendable {
  let box = CompletionResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runCompletionAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> CompletionAsyncResult<Value> {
  let result = CompletionAsyncResult<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func waitForCompletionCondition(
  _ condition: () -> Bool, nanoseconds: UInt64 = 1_000_000_000
) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

private func finishCompletion<Value>(
  _ result: CompletionAsyncResult<Value>, file: StaticString = #filePath, line: UInt = #line
) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish", file: file, line: line)
    return nil
  }
  return result.box.load()
}

final class HostedCompletionEvidenceTests: XCTestCase {
  /// Permanent completion drains the whole parked population in one edge:
  /// every already committed waiter resumes with `.complete` regardless of
  /// arrival order or precedence, because completion is a broadcast rather
  /// than a handoff.
  func testCompletionReleasesWholeParkedPopulation() throws {
    let fixture = try XCTUnwrap(HostedCompletion())
    let machine = HostedBlockingMachine()

    let first = runCompletionAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(81))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.completion.waitBlocking(thread: 81, context: 810, machine: &machine)
    }
    XCTAssertTrue(waitForCompletionCondition { machine.isParked(thread: 81) })
    let second = runCompletionAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(82))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.completion.waitBlocking(thread: 82, context: 820, machine: &machine)
    }
    XCTAssertTrue(waitForCompletionCondition { machine.isParked(thread: 82) })

    var mainMachine = machine
    XCTAssertEqual(fixture.completion.completeBlocking(machine: &mainMachine), 2)
    XCTAssertEqual(finishCompletion(first), .complete)
    XCTAssertEqual(finishCompletion(second), .complete)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Completion is permanent: a wait admitted after the edge observes it in
  /// the admission predicate inside the queue gate and returns `.complete`
  /// without ever committing a scheduler block edge.
  func testCompletionWaitAfterEdgeNeverParks() throws {
    let fixture = try XCTUnwrap(HostedCompletion())
    var machine = HostedBlockingMachine()

    XCTAssertEqual(fixture.completion.completeBlocking(machine: &machine), 0)
    XCTAssertEqual(
      fixture.completion.waitBlocking(thread: 1, context: 11, machine: &machine), .complete)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    XCTAssertFalse(machine.events().contains { event in
      if case .waitWake = event { return true }
      return false
    })
  }

  /// A timeout that loses to the completion edge still reports `.complete`:
  /// permanent completion had already removed the exact ticket inside the
  /// queue's serialization before the scheduler edge resumed the waiter, so
  /// the outcome is the completion the thread was waiting for rather than a
  /// spurious timeout.
  func testCompletionTimeoutLosingToCompletionEdgeReportsComplete() throws {
    let fixture = try XCTUnwrap(HostedCompletion())
    let machine = HostedBlockingMachine()

    let waiter = runCompletionAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(83))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.completion.waitBlocking(
        thread: 83, context: 830,
        deadline: HostedBlockingMachine.monotonicNow() + 20_000_000,
        machine: &machine)
    }
    XCTAssertTrue(waitForCompletionCondition { machine.isParked(thread: 83) })

    // Complete before the deadline: the wake publication wins in order even
    // though the park's own deadline is what may resume the host thread.
    var mainMachine = machine
    XCTAssertEqual(fixture.completion.completeBlocking(machine: &mainMachine), 1)
    XCTAssertEqual(finishCompletion(waiter), .complete)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A cancellation that wins before completion retracts exactly one wait:
  /// the completion afterwards drains nobody, and the completion itself is
  /// still published for any later waiter population.
  func testCompletionCancellationBeforeEdgeRetractsWait() throws {
    let fixture = try XCTUnwrap(HostedCompletion())
    let machine = HostedBlockingMachine()

    let waiter = runCompletionAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(84))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.completion.waitBlocking(thread: 84, context: 840, machine: &machine)
    }
    XCTAssertTrue(waitForCompletionCondition { machine.isParked(thread: 84) })

    machine.cancelPark(thread: 84)
    XCTAssertEqual(finishCompletion(waiter), .cancelled)
    XCTAssertEqual(machine.parkedThreadCount, 0)

    var mainMachine = machine
    XCTAssertEqual(fixture.completion.completeBlocking(machine: &mainMachine), 0)
    // The cancellation consumed nothing of the completion edge itself: a
    // wait admitted after it still observes permanent completion.
    XCTAssertEqual(
      fixture.completion.waitBlocking(thread: 1, context: 11, machine: &mainMachine), .complete)
  }

  /// Repeating completion is a harmless no-op rather than a second edge:
  /// completion is permanent state, so the second publication wakes nobody
  /// and the exact count of released waiters belongs to the first edge.
  func testCompletionSecondCompleteWakesNobody() throws {
    let fixture = try XCTUnwrap(HostedCompletion())
    let machine = HostedBlockingMachine()

    let waiter = runCompletionAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(85))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.completion.waitBlocking(thread: 85, context: 850, machine: &machine)
    }
    XCTAssertTrue(waitForCompletionCondition { machine.isParked(thread: 85) })

    var mainMachine = machine
    XCTAssertEqual(fixture.completion.completeBlocking(machine: &mainMachine), 1)
    XCTAssertEqual(finishCompletion(waiter), .complete)
    XCTAssertEqual(fixture.completion.completeBlocking(machine: &mainMachine), 0)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }
}
