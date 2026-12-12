import Dispatch
import Foundation
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

/// Exactly-once word evidence for hosted concurrent ring tests. The lock is
/// test instrumentation only; the owned ring never allocates or takes it.
private final class HostedRingRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var counts: [Int]
  private var invalid = 0
  private var observed = 0

  init(expectedValues: Int) {
    counts = Array(repeating: 0, count: expectedValues)
  }

  func record(_ value: UInt64) {
    lock.lock()
    observed += 1
    if value < UInt64(counts.count) {
      counts[Int(value)] += 1
    } else {
      invalid += 1
    }
    lock.unlock()
  }

  var observedCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return observed
  }

  func validateExactlyOnce() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return invalid == 0 && counts.allSatisfy { $0 == 1 }
  }
}

private struct HostedScopedRingFailure: Error {}

private final class HostedRingResultBox<Value>: @unchecked Sendable {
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

/// Run one short-lived host thread. As with the other hosted binding tests,
/// pthread body completion and TLS teardown are adjacent rather than one
/// edge, so destructor-sensitive assertions poll after this helper returns.
private func runHostedRingThread<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> Value? {
  let box = HostedRingResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
  let thread = Thread {
    box.store(body())
    done.signal()
  }
  thread.start()
  guard done.wait(timeout: .now() + 10) == .success else { return nil }
  return box.load()
}

final class HostedRingOwnerTests: XCTestCase {
  /// Ring capacities are part of the fixed position-generation encoding.
  /// The owner refuses the same incomplete shapes before storage adoption.
  func testRingOwnerConstructionRejectsInvalidPowerOfTwoShapes() throws {
    XCTAssertNil(HostedSpscWordRing(capacity: 0))
    XCTAssertNil(HostedSpscWordRing(capacity: 1))
    XCTAssertNil(HostedSpscWordRing(capacity: 3))
    XCTAssertEqual(try XCTUnwrap(HostedSpscWordRing(capacity: 2)).capacity, 2)

    XCTAssertNil(HostedMpscWordRing(capacity: 0))
    XCTAssertNil(HostedMpscWordRing(capacity: 1))
    XCTAssertNil(HostedMpscWordRing(capacity: 6))
    XCTAssertEqual(try XCTUnwrap(HostedMpscWordRing(capacity: 4)).capacity, 4)

    XCTAssertNil(HostedMpmcWordRing(capacity: 0))
    XCTAssertNil(HostedMpmcWordRing(capacity: 1))
    XCTAssertNil(HostedMpmcWordRing(capacity: 6))
    XCTAssertEqual(try XCTUnwrap(HostedMpmcWordRing(capacity: 4)).capacity, 4)
  }

  /// The SPSC owner supplies live value storage to the complete primitive:
  /// single-word FIFO transfer, exact batch-prefix admission and one batch
  /// drainage edge all operate through the owned noncopyable ring.
  func testHostedSpscRingOwnerTransfersAndBatchesThroughPinnedStorage() throws {
    let owner = try XCTUnwrap(HostedSpscWordRing(capacity: 4))
    XCTAssertEqual(owner.ring.dequeue(), .empty)
    XCTAssertEqual(owner.ring.enqueue(10), .enqueued)

    let input: [UInt64] = [11, 12, 13, 14]
    let published = input.withUnsafeBufferPointer { owner.ring.enqueueBatch($0) }
    XCTAssertEqual(published, KernelRingEnqueueBatchReport(accepted: 3, stop: .full))
    XCTAssertEqual(owner.ring.enqueue(15), .full)
    XCTAssertEqual(owner.ring.positions().outstanding, 4)

    var output = [UInt64](repeating: .max, count: 5)
    let drained = output.withUnsafeMutableBufferPointer {
      owner.ring.dequeueBatch(into: $0)
    }
    XCTAssertEqual(drained, KernelRingDequeueBatchReport(dequeued: 4, stop: .empty))
    XCTAssertEqual(Array(output.prefix(4)), [10, 11, 12, 13])
    XCTAssertEqual(output[4], .max)
    XCTAssertEqual(owner.ring.dequeue(), .empty)
  }

  /// A real host producer and consumer can use the owned SPSC ring across
  /// the position release/acquire edges. Exactly-once evidence proves the
  /// owner kept one live value slab beneath the whole concurrent transfer.
  func testHostedSpscRingOwnerConcurrentTransferIsExactlyOnce() throws {
    let owner = try XCTUnwrap(HostedSpscWordRing(capacity: 64))
    let operations = 2_000
    let recorder = HostedRingRecorder(expectedValues: operations)

    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())
    let producerDone = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      XCTAssertTrue(owner.bindCurrentThreadAsProducer())
      for value in 0..<operations {
        while true {
          switch owner.enqueueCurrentThread(UInt64(value)) {
          case .enqueued:
            break
          case .full:
            continue
          case .unbound:
            XCTFail("bound producer lost its singular role")
            return
          }
          break
        }
      }
      XCTAssertTrue(owner.unbindCurrentThreadAsProducer())
      producerDone.signal()
    }

    var consumed = 0
    while consumed < operations {
      if case .value(let value) = owner.dequeueCurrentThread() {
        recorder.record(value)
        consumed += 1
      }
    }

    XCTAssertEqual(producerDone.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce())
    XCTAssertEqual(owner.ring.dequeue(), .empty)
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
  }

  /// Multiple real host producers can contend for the owned MPSC ring while
  /// its one consumer drains caller-selected batches. Every published word
  /// arrives exactly once even though publication order is contention order.
  func testHostedMpscRingOwnerConcurrentProducersDrainExactlyOnce() throws {
    let owner = try XCTUnwrap(HostedMpscWordRing(capacity: 64))
    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())
    let producerCount = 4
    let wordsPerProducer = 500
    let total = producerCount * wordsPerProducer
    let recorder = HostedRingRecorder(expectedValues: total)
    let group = DispatchGroup()

    for producer in 0..<producerCount {
      DispatchQueue.global().async(group: group) {
        for index in 0..<wordsPerProducer {
          let value = UInt64(producer * wordsPerProducer + index)
          while owner.ring.enqueue(value) != .enqueued {}
        }
      }
    }

    var consumed = 0
    var output = [UInt64](repeating: 0, count: 29)
    while consumed < total {
      let result = output.withUnsafeMutableBufferPointer {
        owner.dequeueBatchCurrentThread(into: $0)
      }
      guard case .report(let report) = result else {
        return XCTFail("bound consumer lost its singular role")
      }
      for value in output.prefix(report.dequeued) { recorder.record(value) }
      consumed += report.dequeued
    }

    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(recorder.observedCount, total)
    XCTAssertTrue(recorder.validateExactlyOnce())
    XCTAssertEqual(owner.ring.dequeue(), .empty)
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
  }

  /// The MPMC owner keeps cell storage pinned while concurrent producers and
  /// consumers claim independent positions. Losing consumers are ordinary
  /// lock-free contention, not duplication or loss: the union of their exact
  /// word evidence is one observation of every published value.
  func testHostedMpmcRingOwnerConcurrentTransferIsExactlyOnce() throws {
    let owner = try XCTUnwrap(HostedMpmcWordRing(capacity: 32))
    let producerCount = 4
    let consumerCount = 3
    let wordsPerProducer = 400
    let total = producerCount * wordsPerProducer
    let recorder = HostedRingRecorder(expectedValues: total)
    let group = DispatchGroup()

    for producer in 0..<producerCount {
      DispatchQueue.global().async(group: group) {
        for index in 0..<wordsPerProducer {
          let value = UInt64(producer * wordsPerProducer + index)
          while owner.ring.enqueue(value) != .enqueued {}
        }
      }
    }
    for _ in 0..<consumerCount {
      DispatchQueue.global().async(group: group) {
        while recorder.observedCount < total {
          if case .value(let value) = owner.ring.dequeue() {
            recorder.record(value)
          }
        }
      }
    }

    XCTAssertEqual(group.wait(timeout: .now() + 3), .success)
    XCTAssertEqual(recorder.observedCount, total)
    XCTAssertTrue(recorder.validateExactlyOnce())
    XCTAssertEqual(owner.ring.dequeue(), .empty)
  }

  /// Singular role binding is machine-checked rather than caller discipline:
  /// a second live producer or consumer cannot bind, unbound operations do
  /// not touch ring state, and explicit unbinding makes the role available
  /// exactly once for a successor execution context.
  func testHostedSpscRoleBindingRejectsSecondOwnersAndUnboundOperations() throws {
    struct ProbeResult: Sendable {
      var producer: Bool
      var consumer: Bool
    }

    let owner = try XCTUnwrap(HostedSpscWordRing(capacity: 4))
    XCTAssertEqual(owner.enqueueCurrentThread(1), .unbound)
    XCTAssertEqual(owner.dequeueCurrentThread(), .unbound)
    let input: [UInt64] = [1]
    XCTAssertEqual(
      input.withUnsafeBufferPointer { owner.enqueueBatchCurrentThread($0) },
      .unbound)
    var output = [UInt64](repeating: .max, count: 1)
    XCTAssertEqual(
      output.withUnsafeMutableBufferPointer { owner.dequeueBatchCurrentThread(into: $0) },
      .unbound)
    XCTAssertEqual(output[0], .max)
    XCTAssertTrue(owner.bindCurrentThreadAsProducer())
    XCTAssertTrue(owner.bindCurrentThreadAsProducer())

    let workerReady = DispatchSemaphore(value: 0)
    let releaseWorker = DispatchSemaphore(value: 0)
    let workerDone = DispatchSemaphore(value: 0)
    let probeResult = HostedRingResultBox<ProbeResult>()
    let worker = Thread {
      let producer = owner.bindCurrentThreadAsProducer()
      let consumer = owner.bindCurrentThreadAsConsumer()
      probeResult.store(ProbeResult(producer: producer, consumer: consumer))
      workerReady.signal()
      _ = releaseWorker.wait(timeout: .now() + 2)
      if consumer { XCTAssertTrue(owner.unbindCurrentThreadAsConsumer()) }
      workerDone.signal()
    }
    worker.start()
    XCTAssertEqual(workerReady.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(probeResult.load()?.producer, false)
    XCTAssertEqual(probeResult.load()?.consumer, true)
    XCTAssertFalse(owner.unbindCurrentThreadAsConsumer())
    XCTAssertEqual(owner.dequeueCurrentThread(), .unbound)

    releaseWorker.signal()
    XCTAssertEqual(workerDone.wait(timeout: .now() + 2), .success)
    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
    XCTAssertTrue(owner.unbindCurrentThreadAsProducer())
    XCTAssertEqual(owner.enqueueCurrentThread(1), .unbound)
    XCTAssertEqual(owner.ring.positions().outstanding, 0)
  }

  /// Bound-role operations forward exact single-word and batch primitive
  /// evidence. One host thread may deliberately own both roles; that is a
  /// serial one-context composition, not a second publication or consumption
  /// context.
  func testHostedSpscCurrentThreadOperationsPreserveExactTransferEvidence() throws {
    let owner = try XCTUnwrap(HostedSpscWordRing(capacity: 4))
    XCTAssertTrue(owner.bindCurrentThreadAsProducer())
    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())
    XCTAssertTrue(owner.currentThreadIsProducer())
    XCTAssertTrue(owner.currentThreadIsConsumer())

    XCTAssertEqual(owner.enqueueCurrentThread(10), .enqueued)
    let input: [UInt64] = [11, 12, 13, 14]
    let published = input.withUnsafeBufferPointer {
      owner.enqueueBatchCurrentThread($0)
    }
    XCTAssertEqual(
      published,
      .report(KernelRingEnqueueBatchReport(accepted: 3, stop: .full)))
    XCTAssertEqual(owner.enqueueCurrentThread(15), .full)

    XCTAssertEqual(owner.dequeueCurrentThread(), .value(10))
    var output = [UInt64](repeating: .max, count: 4)
    let drained = output.withUnsafeMutableBufferPointer {
      owner.dequeueBatchCurrentThread(into: $0)
    }
    XCTAssertEqual(
      drained,
      .report(KernelRingDequeueBatchReport(dequeued: 3, stop: .empty)))
    XCTAssertEqual(Array(output.prefix(3)), [11, 12, 13])
    XCTAssertEqual(output[3], .max)
    XCTAssertEqual(owner.dequeueCurrentThread(), .empty)

    XCTAssertTrue(owner.unbindCurrentThreadAsProducer())
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
  }

  /// Binding ownership ends with the host thread even without explicit
  /// unbinds. This closes numeric POSIX thread-identifier reuse for both
  /// singular SPSC roles rather than only for explicitly disciplined callers.
  func testHostedSpscThreadExitReleasesUnunboundRoles() throws {
    let owner = try XCTUnwrap(HostedSpscWordRing(capacity: 4))
    guard case .some(let bound) = runHostedRingThread({
      owner.bindCurrentThreadAsProducer() && owner.bindCurrentThreadAsConsumer()
    }) else {
      return XCTFail("binding thread did not finish")
    }
    XCTAssertTrue(bound)

    var recycled = false
    for _ in 0..<500 {
      if owner.bindCurrentThreadAsProducer(), owner.bindCurrentThreadAsConsumer() {
        recycled = true
        break
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertTrue(recycled)
    XCTAssertTrue(owner.unbindCurrentThreadAsProducer())
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
  }

  /// A live role binding owns the hosted ring object as execution-context
  /// state. Dropping the creator reference cannot unpin ring storage beneath
  /// the bound thread; explicit unbind ends that ownership.
  func testHostedSpscLiveBindingRetainsOwnerUntilUnbind() throws {
    var owner: HostedSpscWordRing? = try XCTUnwrap(HostedSpscWordRing(capacity: 4))
    weak let weakOwner = owner
    XCTAssertTrue(try XCTUnwrap(owner).bindCurrentThreadAsProducer())
    owner = nil

    let retained = try XCTUnwrap(weakOwner)
    XCTAssertEqual(retained.enqueueCurrentThread(41), .enqueued)
    XCTAssertTrue(retained.unbindCurrentThreadAsProducer())
  }

  /// The MPSC owner machine-checks only the singular side. Producer use
  /// remains deliberately unbound because the primitive admits any number of
  /// producers, while consumer operations through the convenience surface
  /// require the one live consumer role and preserve exact batch evidence.
  func testHostedMpscConsumerBindingRejectsSecondOwnerAndPreservesEvidence() throws {
    let owner = try XCTUnwrap(HostedMpscWordRing(capacity: 8))
    XCTAssertEqual(owner.dequeueCurrentThread(), .unbound)
    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())
    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())

    guard case .some(let duplicate) = runHostedRingThread({
      owner.bindCurrentThreadAsConsumer()
    }) else {
      return XCTFail("duplicate-binding probe thread did not finish")
    }
    XCTAssertFalse(duplicate)

    XCTAssertEqual(owner.ring.enqueue(20), .enqueued)
    XCTAssertEqual(owner.ring.enqueue(21), .enqueued)
    XCTAssertEqual(owner.dequeueCurrentThread(), .value(20))
    var output = [UInt64](repeating: .max, count: 2)
    let drained = output.withUnsafeMutableBufferPointer {
      owner.dequeueBatchCurrentThread(into: $0)
    }
    XCTAssertEqual(
      drained,
      .report(KernelRingDequeueBatchReport(dequeued: 1, stop: .empty)))
    XCTAssertEqual(output[0], 21)
    XCTAssertEqual(output[1], .max)
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
    XCTAssertEqual(owner.dequeueCurrentThread(), .unbound)
  }

  /// A live MPSC consumer binding owns the hosted object exactly as the
  /// SPSC role binding does: object destruction cannot retire pinned cell
  /// storage while the singular consumer identity remains installed.
  func testHostedMpscLiveBindingRetainsOwnerUntilUnbind() throws {
    var owner: HostedMpscWordRing? = try XCTUnwrap(HostedMpscWordRing(capacity: 4))
    weak let weakOwner = owner
    XCTAssertTrue(try XCTUnwrap(owner).bindCurrentThreadAsConsumer())
    owner = nil

    let retained = try XCTUnwrap(weakOwner)
    XCTAssertEqual(retained.ring.enqueue(42), .enqueued)
    XCTAssertEqual(retained.dequeueCurrentThread(), .value(42))
    XCTAssertTrue(retained.unbindCurrentThreadAsConsumer())
  }

  /// Normal host-thread exit recycles an ununbound MPSC consumer role. The
  /// ring has no live ticket to preserve after return, so teardown is exact
  /// role retirement rather than cancellation of consumption ownership.
  func testHostedMpscThreadExitReleasesUnunboundConsumer() throws {
    let owner = try XCTUnwrap(HostedMpscWordRing(capacity: 4))
    guard case .some(let bound) = runHostedRingThread({
      owner.bindCurrentThreadAsConsumer()
    }) else {
      return XCTFail("binding thread did not finish")
    }
    XCTAssertTrue(bound)

    var recycled = false
    for _ in 0..<500 {
      if owner.bindCurrentThreadAsConsumer() {
        recycled = true
        break
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertTrue(recycled)
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
  }

  /// Scoped SPSC batches use the same machine-checked singular roles as the
  /// unscoped batch surface. An unbound thread runs neither the caller body
  /// nor a ring edge; after binding, publication and consumption preserve
  /// the exact report and FIFO prefix through the hosted forwarding layer,
  /// while body-time unbind is refused until scoped use ends.
  func testHostedSpscScopedBatchesRequireRolesAndPreserveExactEvidence() throws {
    let owner = try XCTUnwrap(HostedSpscWordRing(capacity: 4))
    let input: [UInt64] = [71, 72]
    var output = [UInt64](repeating: .max, count: 2)
    var publicationBodies = 0
    var consumptionBodies = 0
    var producerUnbindInBody: Bool?
    var consumerUnbindInBody: Bool?

    let unboundPublication = input.withUnsafeBufferPointer { buffer -> Bool in
      let result: HostedRingScopedBatchPublicationResult<Int> =
        owner.withPublicationBatchCurrentThread(words: buffer) {
          publicationBodies += 1
          return 1
        }
      guard case .unbound = consume result else { return false }
      return true
    }
    let unboundConsumption = output.withUnsafeMutableBufferPointer { buffer -> Bool in
      let result: HostedRingScopedBatchConsumptionResult<Int> =
        owner.withConsumptionBatchCurrentThread(into: buffer) { words in
          consumptionBodies += 1
          return words.count
        }
      guard case .unbound = consume result else { return false }
      return true
    }
    XCTAssertTrue(unboundPublication)
    XCTAssertTrue(unboundConsumption)
    XCTAssertEqual(publicationBodies, 0)
    XCTAssertEqual(consumptionBodies, 0)
    XCTAssertEqual(owner.ring.positions().outstanding, 0)
    XCTAssertEqual(output, [.max, .max])

    XCTAssertTrue(owner.bindCurrentThreadAsProducer())
    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())
    let publication: (Int, KernelRingEnqueueBatchReport) =
      input.withUnsafeBufferPointer { buffer in
        let result: HostedRingScopedBatchPublicationResult<Int> =
          owner.withPublicationBatchCurrentThread(words: buffer) {
            publicationBodies += 1
            producerUnbindInBody = owner.unbindCurrentThreadAsProducer()
            return 11
          }
        guard case .published(let value, report: let report) = consume result else {
          XCTFail("bound scoped ring publication was unbound")
          return (0, KernelRingEnqueueBatchReport(accepted: 0, stop: .full))
        }
        return (value, report)
      }
    XCTAssertEqual(publication.0, 11)
    XCTAssertEqual(publication.1, KernelRingEnqueueBatchReport(accepted: 2, stop: .complete))

    let consumption: ([UInt64], KernelRingDequeueBatchReport) =
      output.withUnsafeMutableBufferPointer { buffer in
        let result: HostedRingScopedBatchConsumptionResult<[UInt64]> =
          owner.withConsumptionBatchCurrentThread(into: buffer) { words in
            consumptionBodies += 1
            consumerUnbindInBody = owner.unbindCurrentThreadAsConsumer()
            return Array(words)
          }
        guard case .consumed(let value, report: let report) = consume result else {
          XCTFail("bound scoped ring consumption was unbound")
          return ([], KernelRingDequeueBatchReport(dequeued: 0, stop: .empty))
        }
        return (value, report)
      }
    XCTAssertEqual(consumption.0, [71, 72])
    XCTAssertEqual(consumption.1, KernelRingDequeueBatchReport(dequeued: 2, stop: .complete))
    XCTAssertEqual(publicationBodies, 1)
    XCTAssertEqual(consumptionBodies, 1)
    XCTAssertEqual(producerUnbindInBody, false)
    XCTAssertEqual(consumerUnbindInBody, false)
    XCTAssertEqual(owner.ring.dequeue(), .empty)
    XCTAssertTrue(owner.unbindCurrentThreadAsProducer())
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
  }

  /// A throwing hosted scoped body cannot strand producer use-depth: the
  /// advanced edge still publishes before the error escapes, and the hosted
  /// role can retire normally after the scope.
  func testHostedSpscThrowingScopedPublicationReleasesRoleUseAfterEdge() throws {
    let owner = try XCTUnwrap(HostedSpscWordRing(capacity: 4))
    let input: [UInt64] = [91]
    XCTAssertTrue(owner.bindCurrentThreadAsProducer())

    do {
      try input.withUnsafeBufferPointer { buffer in
        let result: HostedRingScopedBatchPublicationResult<Int> =
          try owner.withPublicationBatchCurrentThread(words: buffer) { () -> Int in
            throw HostedScopedRingFailure()
          }
        _ = consume result
      }
      XCTFail("throwing hosted scoped ring publication returned normally")
    } catch {
      XCTAssertTrue(error is HostedScopedRingFailure)
    }

    XCTAssertEqual(owner.ring.dequeue(), .value(91))
    XCTAssertEqual(owner.ring.dequeue(), .empty)
    XCTAssertTrue(owner.unbindCurrentThreadAsProducer())
  }

  /// Scoped MPSC consumption machine-checks only the singular consumer role:
  /// producers remain deliberately unbound, an unbound consumer runs no body
  /// and removes nothing, and the bound consumer receives the exact contiguous
  /// FIFO prefix published into the owned ring while body-time unbind is
  /// refused until scoped use ends.
  func testHostedMpscScopedConsumptionRequiresConsumerRoleAndPreservesEvidence() throws {
    let owner = try XCTUnwrap(HostedMpscWordRing(capacity: 4))
    var output = [UInt64](repeating: .max, count: 3)
    var bodies = 0
    var unbindInBody: Bool?

    let unbound = output.withUnsafeMutableBufferPointer { buffer -> Bool in
      let result: HostedRingScopedBatchConsumptionResult<Int> =
        owner.withConsumptionBatchCurrentThread(into: buffer) { words in
          bodies += 1
          return words.count
        }
      guard case .unbound = consume result else { return false }
      return true
    }
    XCTAssertTrue(unbound)
    XCTAssertEqual(bodies, 0)
    XCTAssertEqual(output, [.max, .max, .max])
    XCTAssertEqual(owner.ring.dequeue(), .empty)

    let input: [UInt64] = [81, 82]
    XCTAssertEqual(
      input.withUnsafeBufferPointer { owner.ring.enqueueBatch($0) },
      KernelRingEnqueueBatchReport(accepted: 2, stop: .complete))
    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())
    let consumption: ([UInt64], KernelRingDequeueBatchReport) =
      output.withUnsafeMutableBufferPointer { buffer in
        let result: HostedRingScopedBatchConsumptionResult<[UInt64]> =
          owner.withConsumptionBatchCurrentThread(into: buffer) { words in
            bodies += 1
            unbindInBody = owner.unbindCurrentThreadAsConsumer()
            return Array(words)
          }
        guard case .consumed(let value, report: let report) = consume result else {
          XCTFail("bound scoped MPSC consumption was unbound")
          return ([], KernelRingDequeueBatchReport(dequeued: 0, stop: .empty))
        }
        return (value, report)
      }

    XCTAssertEqual(consumption.0, [81, 82])
    XCTAssertEqual(consumption.1, KernelRingDequeueBatchReport(dequeued: 2, stop: .empty))
    XCTAssertEqual(bodies, 1)
    XCTAssertEqual(unbindInBody, false)
    XCTAssertEqual(owner.ring.dequeue(), .empty)
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
  }

  /// Scoped SPSC single-word sections use the same machine-checked singular
  /// roles as the batch surface. An unbound thread runs neither body nor ring
  /// edge; after binding, exact zero-word transfer and body-time unbind
  /// refusal prove the hosted forwarding layer preserves both role custody
  /// and the advanced exactly-once edge.
  func testHostedSpscScopedSinglesRequireRolesAndPreserveExactEvidence() throws {
    let owner = try XCTUnwrap(HostedSpscWordRing(capacity: 4))
    var publicationBodies = 0
    var consumptionBodies = 0
    var producerUnbindInBody: Bool?
    var consumerUnbindInBody: Bool?

    let unboundPublication: HostedRingScopedPublicationResult<Int> =
      owner.withPublicationCurrentThread(0) {
        publicationBodies += 1
        return 1
      }
    guard case .unbound = consume unboundPublication else {
      return XCTFail("unbound scoped single publication touched the ring")
    }
    let unboundConsumption: HostedRingScopedConsumptionResult<Int> =
      owner.withConsumptionCurrentThread { word in
        consumptionBodies += 1
        return Int(word)
      }
    guard case .unbound = consume unboundConsumption else {
      return XCTFail("unbound scoped single consumption touched the ring")
    }
    XCTAssertEqual(publicationBodies, 0)
    XCTAssertEqual(consumptionBodies, 0)
    XCTAssertEqual(owner.ring.positions().outstanding, 0)

    XCTAssertTrue(owner.bindCurrentThreadAsProducer())
    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())
    let publication: HostedRingScopedPublicationResult<Int> =
      owner.withPublicationCurrentThread(0) {
        publicationBodies += 1
        producerUnbindInBody = owner.unbindCurrentThreadAsProducer()
        return 11
      }
    guard case .enqueued(let publicationValue) = consume publication else {
      return XCTFail("bound scoped single publication was not enqueued")
    }
    XCTAssertEqual(publicationValue, 11)

    let consumption: HostedRingScopedConsumptionResult<Int> =
      owner.withConsumptionCurrentThread { word in
        consumptionBodies += 1
        consumerUnbindInBody = owner.unbindCurrentThreadAsConsumer()
        XCTAssertEqual(word, 0)
        return 12
      }
    guard case .value(let consumptionValue, word: let consumedWord) = consume consumption else {
      return XCTFail("bound scoped single consumption lost its word")
    }
    XCTAssertEqual(consumptionValue, 12)
    XCTAssertEqual(consumedWord, 0)
    XCTAssertEqual(publicationBodies, 1)
    XCTAssertEqual(consumptionBodies, 1)
    XCTAssertEqual(producerUnbindInBody, false)
    XCTAssertEqual(consumerUnbindInBody, false)
    XCTAssertEqual(owner.ring.dequeue(), .empty)
    XCTAssertTrue(owner.unbindCurrentThreadAsProducer())
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
  }

  /// A throwing hosted scoped single-word body cannot strand producer
  /// use-depth: the advanced edge still publishes before the error escapes,
  /// and the hosted role can retire normally after the scope.
  func testHostedSpscThrowingScopedSinglePublicationReleasesRoleUseAfterEdge() throws {
    let owner = try XCTUnwrap(HostedSpscWordRing(capacity: 4))
    XCTAssertTrue(owner.bindCurrentThreadAsProducer())

    do {
      let result: HostedRingScopedPublicationResult<Int> =
        try owner.withPublicationCurrentThread(91) { () -> Int in
          throw HostedScopedRingFailure()
        }
      _ = consume result
      XCTFail("throwing hosted scoped single publication returned normally")
    } catch {
      XCTAssertTrue(error is HostedScopedRingFailure)
    }

    XCTAssertEqual(owner.ring.dequeue(), .value(91))
    XCTAssertEqual(owner.ring.dequeue(), .empty)
    XCTAssertTrue(owner.unbindCurrentThreadAsProducer())
  }

  /// Scoped MPSC single-word consumption machine-checks only the singular
  /// consumer role. An unbound consumer runs no body and removes nothing,
  /// while the bound consumer receives the exact word and remains incapable
  /// of unbinding until the consumption body has ended.
  func testHostedMpscScopedSingleConsumptionRequiresConsumerRoleAndPreservesEvidence() throws {
    let owner = try XCTUnwrap(HostedMpscWordRing(capacity: 4))
    var bodies = 0
    var unbindInBody: Bool?

    let unbound: HostedRingScopedConsumptionResult<Int> =
      owner.withConsumptionCurrentThread { word in
        bodies += 1
        return Int(word)
      }
    guard case .unbound = consume unbound else {
      return XCTFail("unbound scoped MPSC single consumption touched the ring")
    }
    XCTAssertEqual(bodies, 0)
    XCTAssertEqual(owner.ring.dequeue(), .empty)

    XCTAssertEqual(owner.ring.enqueue(81), .enqueued)
    XCTAssertTrue(owner.bindCurrentThreadAsConsumer())
    let consumption: HostedRingScopedConsumptionResult<Int> =
      owner.withConsumptionCurrentThread { word in
        bodies += 1
        unbindInBody = owner.unbindCurrentThreadAsConsumer()
        XCTAssertEqual(word, 81)
        return 9
      }
    guard case .value(let value, word: let consumedWord) = consume consumption else {
      return XCTFail("bound scoped MPSC single consumption lost its word")
    }

    XCTAssertEqual(value, 9)
    XCTAssertEqual(consumedWord, 81)
    XCTAssertEqual(bodies, 1)
    XCTAssertEqual(unbindInBody, false)
    XCTAssertEqual(owner.ring.dequeue(), .empty)
    XCTAssertTrue(owner.unbindCurrentThreadAsConsumer())
  }

}
