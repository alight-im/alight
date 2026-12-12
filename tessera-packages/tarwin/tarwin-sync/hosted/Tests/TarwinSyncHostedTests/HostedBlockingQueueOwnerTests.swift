import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private struct QueueOwnerScopedFailure: Error {}

private final class QueueOwnerResultBox<Value>: @unchecked Sendable {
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

private final class QueueOwnerAsync<Value>: @unchecked Sendable {
  let box = QueueOwnerResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private struct QueueOwnerScopedEdgeEvidence: Equatable, Sendable {
  let value: Int
  let snapshot: UInt64
}

private func runQueueOwnerAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> QueueOwnerAsync<Value> {
  let result = QueueOwnerAsync<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func waitForQueueOwner(_ condition: () -> Bool, nanoseconds: UInt64 = 1_000_000_000) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

private func finishQueueOwner<Value>(_ result: QueueOwnerAsync<Value>) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish")
    return nil
  }
  return result.box.load()
}

final class HostedBlockingQueueOwnerTests: XCTestCase {
  /// Every current-thread form answers nil before touching primitive state
  /// when the calling host thread owns no machine binding. Direct primitive
  /// use of the same objects remains possible unchanged.
  func testUnboundFormsDoNotMutate() throws {
    let machine = HostedBlockingMachine()

    let waitQueue = try XCTUnwrap(HostedWaitQueue(capacity: 2))
    XCTAssertNil(waitQueue.prepareCurrentThreadBlocking(context: 1, machine: machine))
    XCTAssertNil(
      waitQueue.prepareUnlessCurrentThreadBlocking(
        context: 1, machine: machine, exclude: { false }))
    var unboundWaitBodyRuns = 0
    let unboundWait: HostedBlockingScopedWaitResult<Int> =
      waitQueue.withWaitUnlessCurrentThreadBlocking(
        context: 1, machine: machine, exclude: { false }
      ) {
        unboundWaitBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundWait else {
      return XCTFail("unbound scoped wait did not answer unbound")
    }
    XCTAssertEqual(unboundWaitBodyRuns, 0)
    XCTAssertEqual(waitQueue.queue.queuedCount(), 0)

    let completion = try XCTUnwrap(HostedCompletion(capacity: 2))
    XCTAssertNil(completion.waitCurrentThreadBlocking(context: 1, machine: machine))
    var unboundCompletionBodyRuns = 0
    let unboundCompletion: HostedBlockingScopedCompletionWaitResult<Int> =
      completion.withWaitCurrentThreadBlocking(context: 1, machine: machine) {
        unboundCompletionBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundCompletion else {
      return XCTFail("unbound scoped completion wait did not answer unbound")
    }
    XCTAssertEqual(unboundCompletionBodyRuns, 0)
    XCTAssertFalse(completion.completion.isComplete())

    let edgeQueue = try XCTUnwrap(HostedEdgeWaitQueue(capacity: 2))
    XCTAssertNil(
      edgeQueue.prepareCurrentThreadBlocking(context: 1, machine: machine, sample: { nil }))
    var unboundEdgeBodyRuns = 0
    let unboundEdge: HostedBlockingScopedEdgeWaitResult<Int> =
      edgeQueue.withWaitCurrentThreadBlocking(
        context: 1, machine: machine, sample: { nil }
      ) { snapshot in
        unboundEdgeBodyRuns += 1
        return Int(snapshot)
      }
    guard case .unbound = consume unboundEdge else {
      return XCTFail("unbound scoped edge wait did not answer unbound")
    }
    XCTAssertEqual(unboundEdgeBodyRuns, 0)
    XCTAssertEqual(edgeQueue.queue.queuedCount(), 0)

    let parker = try XCTUnwrap(HostedThreadParker(capacity: 2))
    XCTAssertNil(parker.parkCurrentThreadBlocking(context: 1, machine: machine))
    XCTAssertNil(
      parker.parkTimedCurrentThreadBlocking(
        context: 1, deadline: .max, machine: machine,
        now: { HostedBlockingMachine.monotonicNow() }))
    var unboundParkBodyRuns = 0
    let unboundPark: HostedBlockingScopedThreadParkResult<Int> =
      parker.withParkCurrentThreadBlocking(context: 1, machine: machine) {
        unboundParkBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundPark else {
      return XCTFail("unbound scoped park did not answer unbound")
    }
    let unboundTimedPark: HostedBlockingScopedThreadParkResult<Int> =
      parker.withTimedParkCurrentThreadBlocking(
        context: 1, deadline: .max, machine: machine,
        now: { HostedBlockingMachine.monotonicNow() }
      ) {
        unboundParkBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundTimedPark else {
      return XCTFail("unbound timed scoped park did not answer unbound")
    }
    XCTAssertEqual(unboundParkBodyRuns, 0)
    XCTAssertEqual(parker.parker.queuedCount(), 0)
    XCTAssertFalse(parker.parker.hasToken())

    let wordQueue = try XCTUnwrap(HostedBoundedWordQueue(capacity: 2))
    XCTAssertNil(wordQueue.enqueueCurrentThreadBlocking(1, context: 1, machine: machine))
    XCTAssertNil(wordQueue.dequeueCurrentThreadBlocking(context: 1, machine: machine))
  }

  /// A completion wait through the bound form parks on the exact bound
  /// identity and permanent completion releases it; a post-completion wait
  /// never parks.
  func testCompletionBoundWaitAndComplete() throws {
    let completion = try XCTUnwrap(HostedCompletion(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runQueueOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return completion.waitCurrentThreadBlocking(context: 21, machine: machine)
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(completion.completion.completeBlocking(machine: &boundary), 1)
    XCTAssertEqual(finishQueueOwner(waiter), .complete)

    XCTAssertEqual(
      completion.waitCurrentThreadBlocking(context: 11, machine: machine), .complete)
  }

  /// The bound scoped completion-observation form resolves the waiter
  /// identity once, parks on that exact identity and runs its body only
  /// after the real permanent-completion edge completes the wait.
  func testCompletionBoundScopedObservationRunsAfterComplete() throws {
    let completion = try XCTUnwrap(HostedCompletion(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runQueueOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedCompletionWaitResult<Int> =
        completion.withWaitCurrentThreadBlocking(context: 21, machine: machine) {
          XCTAssertTrue(completion.completion.isComplete())
          return 73
        }
      guard case .complete(let value) = consume result else { return -1 }
      return value
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(completion.completion.completeBlocking(machine: &boundary), 1)
    XCTAssertEqual(finishQueueOwner(waiter), 73)
  }

  /// An exclusion predicate already satisfied at insertion answers excluded
  /// without any park; an unsatisfied admission is woken by the exact queue
  /// wake forwarded through the machine.
  func testWaitQueueBoundUnlessAndWake() throws {
    let waitQueue = try XCTUnwrap(HostedWaitQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    // Already satisfied: no admission, no parking, no state change.
    XCTAssertEqual(
      waitQueue.prepareUnlessCurrentThreadBlocking(
        context: 11, machine: machine, exclude: { true }),
      .excluded)
    XCTAssertEqual(waitQueue.queue.queuedCount(), 0)

    let waiter = runQueueOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return waitQueue.prepareUnlessCurrentThreadBlocking(
        context: 21, machine: machine, exclude: { false })
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(waitQueue.queue.wakeBlocking(count: 1, machine: &boundary), 1)
    XCTAssertEqual(finishQueueOwner(waiter), .woken)
  }

  /// The bound scoped wait form resolves the waiter identity once, parks on
  /// that exact identity and runs its body only after the real queue wake
  /// edge completes the wait.
  func testWaitQueueBoundScopedObservationRunsAfterWake() throws {
    let waitQueue = try XCTUnwrap(HostedWaitQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runQueueOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedWaitResult<Int> =
        waitQueue.withWaitUnlessCurrentThreadBlocking(
          context: 21, machine: machine, exclude: { false }
        ) { 91 }
      guard case .woken(let value) = consume result else { return -1 }
      return value
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(waitQueue.queue.wakeBlocking(count: 1, machine: &boundary), 1)
    XCTAssertEqual(finishQueueOwner(waiter), 91)
  }

  /// A satisfying edge sample never parks; an unsatisfied admission parks
  /// and its winning wake is consumed before return, carrying the frozen
  /// publication snapshot.
  func testEdgeQueueBoundSampleAndWake() throws {
    let edgeQueue = try XCTUnwrap(HostedEdgeWaitQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    XCTAssertEqual(
      edgeQueue.prepareCurrentThreadBlocking(
        context: 11, machine: machine, sample: { 77 }),
      .satisfied(77))

    let waiter = runQueueOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return edgeQueue.prepareCurrentThreadBlocking(
        context: 21, machine: machine, sample: { nil })
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    var boundary = machine
    _ = edgeQueue.queue.wakeBlocking(count: 1, snapshot: 55, machine: &boundary)
    guard case .satisfied(let snapshot)?? = finishQueueOwner(waiter) else {
      return XCTFail("bound edge wait did not complete satisfied")
    }
    XCTAssertEqual(snapshot, 55)
  }

  /// The bound scoped edge-wait form consumes the real winning wake before
  /// invoking its body, then returns the body's value beside the frozen
  /// publication snapshot.
  func testEdgeQueueBoundScopedObservationConsumesBeforeBody() throws {
    let edgeQueue = try XCTUnwrap(HostedEdgeWaitQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runQueueOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedEdgeWaitResult<Int> =
        edgeQueue.withWaitCurrentThreadBlocking(
          context: 21, machine: machine, sample: { nil }
        ) { snapshot in
          XCTAssertEqual(snapshot, 63)
          XCTAssertEqual(edgeQueue.queue.queuedCount(), 0)
          return Int(snapshot) + 1
        }
      guard case .satisfied(let value, snapshot: let snapshot) = consume result else {
        return QueueOwnerScopedEdgeEvidence(value: -1, snapshot: 0)
      }
      return QueueOwnerScopedEdgeEvidence(value: value, snapshot: snapshot)
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    var boundary = machine
    XCTAssertEqual(edgeQueue.queue.wakeBlocking(count: 1, snapshot: 63, machine: &boundary), 1)
    XCTAssertEqual(
      finishQueueOwner(waiter),
      QueueOwnerScopedEdgeEvidence(value: 64, snapshot: 63))
  }

  /// Parking through the bound form blocks until an unpark publication
  /// reaches the exact parked ticket; a second park consumes the coalesced
  /// token edge exactly once.
  func testThreadParkerBoundParkAndUnpark() throws {
    let parker = try XCTUnwrap(HostedThreadParker(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runQueueOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return parker.parkCurrentThreadBlocking(context: 21, machine: machine)
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    var boundary = machine
    _ = parker.parker.unparkBlocking(machine: &boundary)
    XCTAssertEqual(finishQueueOwner(waiter), .notified)
  }

  /// The bound scoped park form resolves the waiter identity once, parks on
  /// that exact host thread and invokes consumer work only after the real
  /// unpark edge has completed exact token and edge-slot consumption.
  func testThreadParkerBoundScopedObservationRunsAfterUnpark() throws {
    let parker = try XCTUnwrap(HostedThreadParker(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let waiter = runQueueOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let result: HostedBlockingScopedThreadParkResult<Int> =
        parker.withParkCurrentThreadBlocking(context: 21, machine: machine) {
          XCTAssertEqual(parker.parker.queuedCount(), 0)
          XCTAssertFalse(parker.parker.hasToken())
          return 47
        }
      guard case .notified(let value) = consume result else { return -1 }
      return value
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    var boundary = machine
    let outcome = parker.parker.unparkBlocking(machine: &boundary)
    XCTAssertEqual(outcome.woken, 1)
    XCTAssertEqual(finishQueueOwner(waiter), 47)
  }

  /// Timed and interrupt-safe hosted scoped forms preserve the same positive
  /// edge over an already-published token without reaching the host parker.
  func testThreadParkerBoundTimedAndInterruptScopedFastToken() throws {
    let parker = try XCTUnwrap(HostedThreadParker(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    var boundary = machine
    _ = parker.parker.unparkBlocking(machine: &boundary)
    var bodyRuns = 0
    let timed: HostedBlockingScopedThreadParkResult<Int> =
      parker.withTimedParkCurrentThreadBlocking(
        context: 11,
        deadline: HostedBlockingMachine.monotonicNow() + 1_000_000_000,
        machine: machine,
        now: { HostedBlockingMachine.monotonicNow() }
      ) {
        bodyRuns += 1
        XCTAssertFalse(parker.parker.hasToken())
        return 61
      }
    guard case .notified(let timedValue) = consume timed else {
      return XCTFail("timed hosted scoped park did not report notification")
    }
    XCTAssertEqual(timedValue, 61)
    XCTAssertFalse(machine.isParked(thread: 1))

    _ = parker.parker.unparkBlocking(machine: &boundary)
    var depth = 0
    let interrupt: HostedBlockingScopedThreadParkResult<Int> =
      parker.withParkCurrentThreadBlockingInterrupts(
        context: 11,
        machine: machine,
        mask: {
          depth += 1
          return UInt64(depth)
        },
        restore: { _ in depth -= 1 }
      ) {
        bodyRuns += 1
        XCTAssertEqual(depth, 0)
        XCTAssertFalse(parker.parker.hasToken())
        return 62
      }
    guard case .notified(let interruptValue) = consume interrupt else {
      return XCTFail("interrupt hosted scoped park did not report notification")
    }
    XCTAssertEqual(interruptValue, 62)
    XCTAssertEqual(bodyRuns, 2)
    XCTAssertEqual(depth, 0)
  }

  /// A bounded word queue producer and consumer pair through the bound
  /// forms: the consumer parks on empty storage and the producer's exact
  /// transfer edge wakes it with the published word.
  func testWordQueueBoundTransfer() throws {
    let wordQueue = try XCTUnwrap(HostedBoundedWordQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let consumer = runQueueOwnerAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return wordQueue.dequeueCurrentThreadBlocking(context: 21, machine: machine)
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    XCTAssertEqual(
      wordQueue.enqueueCurrentThreadBlocking(42, context: 11, machine: machine),
      .enqueued)
    guard case .value(let word)?? = finishQueueOwner(consumer) else {
      return XCTFail("bound dequeue did not deliver the word")
    }
    XCTAssertEqual(word, 42)
  }

  /// A consumer waiting on an empty closed queue answers closed through the
  /// bound form once the close edge is published, and a timeout retracts the
  /// exact ticket when no publication ever arrives.
  func testWordQueueBoundTimeout() throws {
    let wordQueue = try XCTUnwrap(HostedBoundedWordQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let end = wordQueue.dequeueCurrentThreadBlocking(
      context: 11,
      deadline: HostedBlockingMachine.monotonicNow() + 20_000_000,
      machine: machine)
    XCTAssertEqual(end, .timeout)
    XCTAssertFalse(machine.isParked(thread: 1))
  }

  /// Interrupt-safe bound forms pair every mask with its exact restore token
  /// on an uncontended wait-queue admission that never reaches a park.
  func testBoundInterruptFormsBalance() throws {
    let completion = try XCTUnwrap(HostedCompletion(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    var boundary = machine
    XCTAssertEqual(completion.completion.completeBlocking(machine: &boundary), 0)

    final class MaskLog: @unchecked Sendable {
      private let lock = NSLock()
      private var depth: UInt64 = 0
      private var masks = 0
      private var restores = 0

      func mask() -> UInt64 {
        lock.lock()
        depth += 1
        masks += 1
        let token = depth
        lock.unlock()
        return token
      }

      func restore(_ token: UInt64) {
        lock.lock()
        depth -= 1
        restores += 1
        lock.unlock()
      }

      func snapshot() -> (Int, Int, UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (masks, restores, depth)
      }
    }

    let log = MaskLog()
    XCTAssertEqual(
      completion.waitCurrentThreadBlockingInterrupts(
        context: 11, machine: machine,
        mask: { log.mask() }, restore: { log.restore($0) }),
      .complete)
    let (masks, restores, depth) = log.snapshot()
    XCTAssertEqual(depth, 0)
    XCTAssertEqual(masks, restores)
    XCTAssertGreaterThan(masks, 0)
  }
  /// Unbound scoped publication and consumption run no body and do not
  /// touch primitive state.
  func testScopedWordFormsUnboundRunNoBody() throws {
    let machine = HostedBlockingMachine()
    let wordQueue = try XCTUnwrap(HostedBoundedWordQueue(capacity: 2))
    var bodyRuns = 0

    let publication: HostedBlockingScopedWordPublicationResult<Int> =
      wordQueue.withPublicationCurrentThreadBlocking(word: 1, context: 1, machine: machine) {
        bodyRuns += 1
        return 1
      }
    guard case .unbound = consume publication else {
      return XCTFail("unbound scoped publication was not refused")
    }
    let consumption: HostedBlockingScopedWordConsumptionResult<Int> =
      wordQueue.withConsumptionCurrentThreadBlocking(context: 1, machine: machine) { word in
        bodyRuns += 1
        return Int(word)
      }
    guard case .unbound = consume consumption else {
      return XCTFail("unbound scoped consumption was not refused")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(wordQueue.queue.snapshot().occupancy, 0)
  }

  /// A bound scoped publication runs its body before the publication edge,
  /// pairs the normal result with exact enqueued evidence and leaves the
  /// exact word drainable in circular order.
  func testScopedWordPublicationBoundPublishesExactWord() throws {
    let wordQueue = try XCTUnwrap(HostedBoundedWordQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    let result: HostedBlockingScopedWordPublicationResult<Int> =
      wordQueue.withPublicationCurrentThreadBlocking(word: 42, context: 11, machine: machine) {
        XCTAssertEqual(wordQueue.queue.snapshot().occupancy, 0)
        return 7
      }
    guard case .enqueued(let value) = consume result else {
      return XCTFail("bound scoped publication was not enqueued")
    }
    XCTAssertEqual(value, 7)
    XCTAssertEqual(wordQueue.queue.snapshot().occupancy, 1)
    XCTAssertEqual(wordQueue.queue.tryDequeue(), .value(42))
  }

  /// A throwing bound producer still publishes its exact word before the
  /// error escapes, so a consumer waiting on the work's continuation cannot
  /// be stranded by producer failure.
  func testScopedWordPublicationBoundPublishesAcrossThrow() throws {
    let wordQueue = try XCTUnwrap(HostedBoundedWordQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    var bodyRuns = 0

    do {
      let throwing: HostedBlockingScopedWordPublicationResult<Int> =
        try wordQueue.withPublicationCurrentThreadBlocking(
          word: 43, context: 11, machine: machine
        ) { () -> Int in
          bodyRuns += 1
          throw QueueOwnerScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped publication body returned normally")
    } catch {
      XCTAssertTrue(error is QueueOwnerScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(wordQueue.queue.tryDequeue(), .value(43))
  }

  /// A bound scoped consumption parking in another host thread receives the
  /// exact published word in its body and pairs the body result with that
  /// word; the consuming thread's identity is its own binding.
  func testScopedWordConsumptionBoundReceivesExactWordAcrossThreads() throws {
    let wordQueue = try XCTUnwrap(HostedBoundedWordQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }

    // The scoped result is noncopyable composition evidence, so the
    // consuming thread extracts its exact payload before answering.
    let consumer = runQueueOwnerAsync { () -> (Int, UInt64)? in
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let outcome: HostedBlockingScopedWordConsumptionResult<Int> =
        wordQueue.withConsumptionCurrentThreadBlocking(context: 21, machine: machine) { word in
          Int(word) + 1
        }
      guard case .value(let value, let word) = consume outcome else { return nil }
      return (value, word)
    }

    XCTAssertTrue(waitForQueueOwner { machine.isParked(thread: 2) })
    let publication: HostedBlockingScopedWordPublicationResult<Int> =
      wordQueue.withPublicationCurrentThreadBlocking(word: 61, context: 11, machine: machine) {
        return 5
      }
    guard case .enqueued = consume publication else {
      return XCTFail("scoped publication did not enqueue")
    }

    guard let end = finishQueueOwner(consumer), let (value, word) = end else {
      return XCTFail("scoped consumption did not deliver the published word")
    }
    XCTAssertEqual(word, 61)
    XCTAssertEqual(value, 62)
    XCTAssertEqual(wordQueue.queue.snapshot().occupancy, 0)
  }

  /// A throwing consuming body still consumes exactly once: the word leaves
  /// the stream with no compensating publication.
  func testScopedWordConsumptionBoundThrowingConsumesExactlyOnce() throws {
    let wordQueue = try XCTUnwrap(HostedBoundedWordQueue(capacity: 2))
    let machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(1))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    XCTAssertEqual(wordQueue.queue.tryEnqueue(71), .stored)
    XCTAssertEqual(wordQueue.queue.tryEnqueue(72), .stored)
    var bodyRuns = 0

    do {
      let throwing: HostedBlockingScopedWordConsumptionResult<Int> =
        try wordQueue.withConsumptionCurrentThreadBlocking(context: 11, machine: machine) { word -> Int in
          bodyRuns += 1
          XCTAssertEqual(word, 71)
          throw QueueOwnerScopedFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped consumption body returned normally")
    } catch {
      XCTAssertTrue(error is QueueOwnerScopedFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(wordQueue.queue.tryDequeue(), .value(72))
    XCTAssertEqual(wordQueue.queue.tryDequeue(), .empty)
  }

}
