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

    let producerDone = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      for value in 0..<operations {
        while owner.ring.enqueue(UInt64(value)) != .enqueued {}
      }
      producerDone.signal()
    }

    var consumed = 0
    while consumed < operations {
      if case .value(let value) = owner.ring.dequeue() {
        recorder.record(value)
        consumed += 1
      }
    }

    XCTAssertEqual(producerDone.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce())
    XCTAssertEqual(owner.ring.dequeue(), .empty)
  }

  /// Multiple real host producers can contend for the owned MPSC ring while
  /// its one consumer drains caller-selected batches. Every published word
  /// arrives exactly once even though publication order is contention order.
  func testHostedMpscRingOwnerConcurrentProducersDrainExactlyOnce() throws {
    let owner = try XCTUnwrap(HostedMpscWordRing(capacity: 64))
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
      let report = output.withUnsafeMutableBufferPointer {
        owner.ring.dequeueBatch(into: $0)
      }
      for value in output.prefix(report.dequeued) { recorder.record(value) }
      consumed += report.dequeued
    }

    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(recorder.observedCount, total)
    XCTAssertTrue(recorder.validateExactlyOnce())
    XCTAssertEqual(owner.ring.dequeue(), .empty)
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
}
