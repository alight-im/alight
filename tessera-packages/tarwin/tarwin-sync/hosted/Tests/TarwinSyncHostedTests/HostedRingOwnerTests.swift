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
}
