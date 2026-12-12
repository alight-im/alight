import Dispatch
import Foundation
import XCTest

@testable import TarwinSyncAdvanced

/// Host pinning box for one single-producer/single-consumer ring. The ring
/// itself remains noncopyable fixed storage; the object only keeps the test's
/// allocation alive.
private final class SpscRingFixture: @unchecked Sendable {
  let values: UnsafeMutableBufferPointer<UInt64>
  let ring: KernelSpscWordRing

  init?(capacity: Int) {
    let values = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
    values.initialize(repeating: 0)
    guard let ring = KernelSpscWordRing(values: values) else {
      values.deinitialize()
      values.deallocate()
      return nil
    }
    self.values = values
    self.ring = ring
  }

  deinit {
    values.deinitialize()
    values.deallocate()
  }
}

/// Shared allocation owner for the cell rings. Cells are initialized one at a
/// time because they contain noncopyable atomics.
private final class CellRingStorage: @unchecked Sendable {
  let cells: UnsafeMutableBufferPointer<KernelMpmcCell>

  init(capacity: Int) {
    let cells = UnsafeMutableBufferPointer<KernelMpmcCell>.allocate(capacity: capacity)
    if let base = cells.baseAddress {
      for index in 0..<capacity {
        base.advanced(by: index).initialize(to: KernelMpmcCell())
      }
    }
    self.cells = cells
  }

  deinit {
    if let base = cells.baseAddress {
      for index in cells.indices { base.advanced(by: index).deinitialize(count: 1) }
    }
    cells.deallocate()
  }
}

/// Host pinning box for one multi-producer/single-consumer ring.
private final class MpscRingFixture: @unchecked Sendable {
  let storage: CellRingStorage
  let ring: KernelMpscWordRing

  init?(capacity: Int) {
    let storage = CellRingStorage(capacity: capacity)
    guard let ring = KernelMpscWordRing(cells: storage.cells) else { return nil }
    self.storage = storage
    self.ring = ring
  }
}

/// Host pinning box for one multi-producer/multi-consumer ring.
private final class MpmcRingFixture: @unchecked Sendable {
  let storage: CellRingStorage
  let ring: KernelMpmcWordRing

  init?(capacity: Int) {
    let storage = CellRingStorage(capacity: capacity)
    guard let ring = KernelMpmcWordRing(cells: storage.cells) else { return nil }
    self.storage = storage
    self.ring = ring
  }
}

/// Exactly-once evidence recorder for concurrent ring tests. The lock is
/// host-test instrumentation only; production ring operations never take it.
private final class WordRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var counts: [Int]
  private(set) var observed = 0
  private(set) var invalid = 0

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
    let value = observed
    lock.unlock()
    return value
  }

  func validateExactlyOnce(expectedValues: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return invalid == 0 && counts.count == expectedValues && counts.allSatisfy { $0 == 1 }
  }
}

/// Thread-safe invocation evidence for caller-shaped ring contention pauses.
/// The production primitive passes only the per-call invocation number; this
/// host object merely makes concurrent invocation observable.
private final class RingPauseRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  private var malformed = 0

  func record(_ invocation: UInt32) {
    lock.lock()
    count += 1
    if invocation == 0 { malformed += 1 }
    lock.unlock()
  }

  var invocationCount: Int {
    lock.lock()
    let value = count
    lock.unlock()
    return value
  }

  var malformedCount: Int {
    lock.lock()
    let value = malformed
    lock.unlock()
    return value
  }
}

private struct ScopedRingFailure: Error {}

final class LockFreeRingTests: XCTestCase {
  func testPowerOfTwoCapacityShapeIsRequired() {
    XCTAssertNil(SpscRingFixture(capacity: 1))
    XCTAssertNil(SpscRingFixture(capacity: 3))
    XCTAssertNotNil(SpscRingFixture(capacity: 2))
    XCTAssertNil(MpscRingFixture(capacity: 1))
    XCTAssertNil(MpscRingFixture(capacity: 6))
    XCTAssertNotNil(MpscRingFixture(capacity: 4))
    XCTAssertNil(MpmcRingFixture(capacity: 1))
    XCTAssertNil(MpmcRingFixture(capacity: 6))
    XCTAssertNotNil(MpmcRingFixture(capacity: 4))
  }

  /// Shaped contention is not ordinary work: immediate publication,
  /// immediate consumption, a capacity refusal and an empty answer are all
  /// terminal edges rather than retries. The hint must remain silent on every
  /// one of them so architecture backoff cannot delay an uncontended fast
  /// path or manufacture evidence of contention that never occurred.
  func testRingContentionPausesAreSilentWithoutRetriedContention() throws {
    let mpsc = try XCTUnwrap(MpscRingFixture(capacity: 2))
    var producerPauses = 0
    XCTAssertEqual(
      mpsc.ring.enqueue(1, pause: { _ in producerPauses += 1 }), .enqueued)
    XCTAssertEqual(
      mpsc.ring.enqueue(2, pause: { _ in producerPauses += 1 }), .enqueued)
    XCTAssertEqual(
      mpsc.ring.enqueue(3, pause: { _ in producerPauses += 1 }), .full)
    XCTAssertEqual(producerPauses, 0)
    XCTAssertEqual(mpsc.ring.dequeue(), .value(1))
    XCTAssertEqual(mpsc.ring.dequeue(), .value(2))
    XCTAssertEqual(mpsc.ring.dequeue(), .empty)

    let mpmc = try XCTUnwrap(MpmcRingFixture(capacity: 2))
    var consumerPauses = 0
    XCTAssertEqual(
      mpmc.ring.dequeue(pause: { _ in consumerPauses += 1 }), .empty)
    XCTAssertEqual(
      mpmc.ring.enqueue(1, pause: { _ in producerPauses += 1 }), .enqueued)
    XCTAssertEqual(
      mpmc.ring.enqueue(2, pause: { _ in producerPauses += 1 }), .enqueued)
    XCTAssertEqual(
      mpmc.ring.enqueue(3, pause: { _ in producerPauses += 1 }), .full)
    XCTAssertEqual(mpmc.ring.dequeue(pause: { _ in consumerPauses += 1 }), .value(1))
    XCTAssertEqual(mpmc.ring.dequeue(pause: { _ in consumerPauses += 1 }), .value(2))
    XCTAssertEqual(mpmc.ring.dequeue(pause: { _ in consumerPauses += 1 }), .empty)
    XCTAssertEqual(producerPauses, 0)
    XCTAssertEqual(consumerPauses, 0)
  }

  func testSpscFillDrainIsFifoAndFullEmptyAreNonDestructive() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 4))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
    for value in UInt64(1)...UInt64(4) {
      XCTAssertEqual(fixture.ring.enqueue(value), .enqueued)
    }
    XCTAssertEqual(fixture.ring.enqueue(99), .full)
    XCTAssertEqual(fixture.ring.positions().outstanding, 4)
    for value in UInt64(1)...UInt64(4) {
      XCTAssertEqual(fixture.ring.dequeue(), .value(value))
    }
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
    XCTAssertEqual(fixture.ring.positions().outstanding, 0)
  }

  func testSpscPositionsWrapWithoutLosingSlotOwnership() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 4))
    let operations = UInt64(20_000)
    for value in 0..<operations {
      XCTAssertEqual(fixture.ring.enqueue(value), .enqueued)
      XCTAssertEqual(fixture.ring.dequeue(), .value(value))
    }
    XCTAssertEqual(fixture.ring.positions().producer, operations)
    XCTAssertEqual(fixture.ring.positions().consumer, operations)
  }

  func testSpscConcurrentTransferDeliversEveryWordExactlyOnceAtScale() throws {
    let operations = 20_000
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 64))
    let recorder = WordRecorder(expectedValues: operations)

    DispatchQueue.concurrentPerform(iterations: 2) { role in
      if role == 0 {
        for value in 0..<operations {
          while fixture.ring.enqueue(UInt64(value)) != .enqueued {}
        }
      } else {
        var consumed = 0
        while consumed < operations {
          if case .value(let value) = fixture.ring.dequeue() {
            recorder.record(value)
            consumed += 1
          }
        }
      }
    }

    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
  }

  /// Single-producer batches consume an exact input prefix and become visible
  /// through one producer-position publication. The residual input order and
  /// every capacity edge are observable without inspecting private storage.
  func testSpscEnqueueBatchConsumesExactPrefixAtCapacity() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 4))
    XCTAssertEqual(fixture.ring.enqueue(10), .enqueued)
    let input: [UInt64] = [11, 12, 13, 14]
    let report = input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) }
    XCTAssertEqual(report, KernelRingEnqueueBatchReport(accepted: 3, stop: .full))
    XCTAssertEqual(fixture.ring.positions().outstanding, 4)

    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    XCTAssertEqual(
      fixture.ring.enqueueBatch(empty),
      KernelRingEnqueueBatchReport(accepted: 0, stop: .complete))

    var output = [UInt64](repeating: .max, count: 5)
    let drained = output.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) }
    XCTAssertEqual(drained, KernelRingDequeueBatchReport(dequeued: 4, stop: .empty))
    XCTAssertEqual(Array(output.prefix(4)), [10, 11, 12, 13])
    XCTAssertEqual(output[4], .max)
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// Drain batches publish every copied slot free together. This exercises
  /// wraparound and proves that a producer cannot overwrite a value before
  /// the consumer-side batch edge that releases its slot.
  func testSpscDequeueBatchCopiesBeforeReleasingSlotsAcrossWraparound() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 4))
    for round in UInt64(0)..<UInt64(64) {
      let input = [round * 4, round * 4 + 1, round * 4 + 2, round * 4 + 3]
      XCTAssertEqual(
        input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) },
        KernelRingEnqueueBatchReport(accepted: 4, stop: .complete))
      var output = [UInt64](repeating: .max, count: 4)
      XCTAssertEqual(
        output.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
        KernelRingDequeueBatchReport(dequeued: 4, stop: .complete))
      XCTAssertEqual(output, input)
    }
    XCTAssertEqual(fixture.ring.positions().producer, fixture.ring.positions().consumer)
  }

  /// Concurrent batch transfer is still singular-owner SPSC behavior: every
  /// generation is published once, copied once and never overwritten before
  /// the consumer's copy. Batch boundaries deliberately differ on the two
  /// sides so partial visibility would be caught by ordering or count loss.
  func testSpscConcurrentBatchesDeliverEveryWordExactlyOnceAtScale() throws {
    let operations = 20_000
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 64))
    let recorder = WordRecorder(expectedValues: operations)

    DispatchQueue.concurrentPerform(iterations: 2) { role in
      if role == 0 {
        var next = 0
        while next < operations {
          let count = min(17, operations - next)
          let input = (0..<count).map { UInt64(next + $0) }
          let report = input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) }
          next += report.accepted
        }
      } else {
        var consumed = 0
        var output = [UInt64](repeating: 0, count: 23)
        while consumed < operations {
          let report = output.withUnsafeMutableBufferPointer {
            fixture.ring.dequeueBatch(into: $0)
          }
          for value in output.prefix(report.dequeued) { recorder.record(value) }
          consumed += report.dequeued
        }
      }
    }

    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
  }

  /// Batch turnover replaces one position publication per word with one per
  /// caller-selected batch while retaining exactly-once ring ownership. The
  /// benchmark catches accidental per-word fallback or scanning behavior.
  func testSpscBatchTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 256))
    let input = [UInt64](0..<256)
    var output = [UInt64](repeating: 0, count: 256)
    measure {
      for _ in 0..<256 {
        _ = input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) }
        _ = output.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) }
      }
    }
  }

  func testMpscFillDrainIsFifoWhenQuiescentAndFullEmptyAreNonDestructive() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 4))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
    for value in UInt64(20)..<UInt64(24) {
      XCTAssertEqual(fixture.ring.enqueue(value), .enqueued)
    }
    XCTAssertEqual(fixture.ring.enqueue(99), .full)
    XCTAssertEqual(fixture.ring.positions().outstanding, 4)
    for value in UInt64(20)..<UInt64(24) {
      XCTAssertEqual(fixture.ring.dequeue(), .value(value))
    }
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
    XCTAssertEqual(fixture.ring.positions().outstanding, 0)
  }

  func testMpscGenerationReusePreservesQuiescentFifoOrder() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 8))
    let rounds = 512
    for round in 0..<rounds {
      let base = UInt64(round * 8)
      for offset in UInt64(0)..<UInt64(8) {
        XCTAssertEqual(fixture.ring.enqueue(base + offset), .enqueued)
      }
      XCTAssertEqual(fixture.ring.enqueue(.max), .full)
      for offset in UInt64(0)..<UInt64(8) {
        XCTAssertEqual(fixture.ring.dequeue(), .value(base + offset))
      }
      XCTAssertEqual(fixture.ring.dequeue(), .empty)
    }
    XCTAssertEqual(fixture.ring.positions().producer, UInt64(rounds * 8))
    XCTAssertEqual(fixture.ring.positions().consumer, UInt64(rounds * 8))
  }

  /// Many producers race position claims while one consumer drains in position
  /// order. Producer-thread ordering is deliberately not a contract under
  /// contention; exactly-once generation ownership is. The test uses distinct
  /// producer ranges so duplicated consumption, a lost publication or a foreign
  /// value are all observable in the recorder.
  func testMpscConcurrentTransferDeliversEveryWordExactlyOnceAtScale() throws {
    let producers = 4
    let perProducer = 4_096
    let operations = producers * perProducer
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 64))
    let recorder = WordRecorder(expectedValues: operations)

    DispatchQueue.concurrentPerform(iterations: producers + 1) { index in
      if index < producers {
        let base = index * perProducer
        for local in 0..<perProducer {
          let value = UInt64(base + local)
          while fixture.ring.enqueue(value) != .enqueued {}
        }
      } else {
        while recorder.observedCount < operations {
          if case .value(let value) = fixture.ring.dequeue() {
            recorder.record(value)
          }
        }
      }
    }

    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
  }

  /// Caller-shaped producer contention is part of the admission protocol,
  /// not a semantic token: every compare-exchange retry still publishes its
  /// word exactly once, while full edges remain non-destructive. The pause
  /// recorder proves the contended path really entered the shaped loop under
  /// producer racing rather than merely compiling the closure through.
  func testMpscShapedProducerContentionDeliversEveryWordExactlyOnceAtScale() throws {
    let pauses = RingPauseRecorder()
    var observedContention = false

    for _ in 0..<4 where !observedContention {
      let producers = 8
      let perProducer = 1_024
      let operations = producers * perProducer
      let fixture = try XCTUnwrap(MpscRingFixture(capacity: 64))
      let recorder = WordRecorder(expectedValues: operations)

      DispatchQueue.concurrentPerform(iterations: producers + 1) { index in
        if index < producers {
          let base = index * perProducer
          for local in 0..<perProducer {
            let value = UInt64(base + local)
            while fixture.ring.enqueue(
              value,
              pause: { invocation in pauses.record(invocation) }
            ) != .enqueued {}
          }
        } else {
          while recorder.observedCount < operations {
            if case .value(let value) = fixture.ring.dequeue() {
              recorder.record(value)
            }
          }
        }
      }

      XCTAssertEqual(recorder.observedCount, operations)
      XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
      observedContention = pauses.invocationCount != 0
    }

    XCTAssertTrue(observedContention, "the contended producer runs never entered a retry")
    XCTAssertEqual(pauses.malformedCount, 0)
  }

  /// An empty edge must not consume or skip the generation that later becomes
  /// visible at the next position. Fill the ring, drain only part of it and
  /// then turn the cells over repeatedly so generation reuse exercises this
  /// edge in the fixed positions rather than only in the initial state.
  func testMpscEmptyEdgeNeverSkipsAGenerationAcrossWraparound() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 8))
    var next = UInt64(0)
    for _ in 0..<256 {
      while fixture.ring.enqueue(next) == .enqueued {
        next &+= 1
      }
      XCTAssertEqual(fixture.ring.positions().outstanding, 8)
      for _ in 0..<4 {
        guard case .value = fixture.ring.dequeue() else {
          XCTFail("a live generation was skipped")
          return
        }
      }
      XCTAssertEqual(fixture.ring.positions().outstanding, 4)
    }
    var drained = UInt64(0)
    while case .value = fixture.ring.dequeue() {
      drained &+= 1
    }
    XCTAssertEqual(
      fixture.ring.positions().producer,
      fixture.ring.positions().consumer,
      "every published generation must remain consumable exactly once; final drain=\(drained)")
  }

  /// Multi-producer batches consume the exact free contiguous prefix at a
  /// capacity edge and publish that prefix in position order. The first live
  /// cell limits the batch without destroying input ownership: the residual
  /// words can be published after drainage and must follow the earlier prefix
  /// exactly.
  func testMpscEnqueueBatchConsumesExactFreePrefixAndPublishesFifo() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 4))
    XCTAssertEqual(fixture.ring.enqueue(10), .enqueued)

    let input: [UInt64] = [11, 12, 13, 14]
    XCTAssertEqual(
      input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) },
      KernelRingEnqueueBatchReport(accepted: 3, stop: .full))
    XCTAssertEqual(fixture.ring.positions().outstanding, 4)
    XCTAssertEqual(fixture.ring.enqueue(99), .full)

    for value in UInt64(10)..<UInt64(14) {
      XCTAssertEqual(fixture.ring.dequeue(), .value(value))
    }
    XCTAssertEqual(fixture.ring.dequeue(), .empty)

    XCTAssertEqual(
      input.withUnsafeBufferPointer {
        fixture.ring.enqueueBatch(UnsafeBufferPointer(
          start: $0.baseAddress?.advanced(by: 3), count: 1))
      },
      KernelRingEnqueueBatchReport(accepted: 1, stop: .complete))
    XCTAssertEqual(fixture.ring.dequeue(), .value(14))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// Empty input is trivially complete and a full ring is non-destructive.
  /// Both edges matter to drain loops: neither may consume a position, invoke
  /// contention shaping or mutate input ownership evidence.
  func testMpscEnqueueBatchEmptyInputAndFullRingAreNonDestructive() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 2))
    var pauses = 0
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    XCTAssertEqual(
      fixture.ring.enqueueBatch(empty, pause: { _ in pauses += 1 }),
      KernelRingEnqueueBatchReport(accepted: 0, stop: .complete))
    XCTAssertEqual(fixture.ring.enqueue(1), .enqueued)
    XCTAssertEqual(fixture.ring.enqueue(2), .enqueued)
    let input: [UInt64] = [3]
    XCTAssertEqual(
      input.withUnsafeBufferPointer {
        fixture.ring.enqueueBatch($0, pause: { _ in pauses += 1 })
      },
      KernelRingEnqueueBatchReport(accepted: 0, stop: .full))
    XCTAssertEqual(pauses, 0)
    XCTAssertEqual(fixture.ring.positions().producer, 2)
    XCTAssertEqual(fixture.ring.positions().consumer, 0)
  }

  /// Batched producers race one another while the singular consumer drains
  /// with a different batch width. Range claiming must not duplicate or lose
  /// positions, reverse sequence publication must not expose torn payload
  /// ownership, and full-edge partial reports must retain exact input order.
  func testMpscConcurrentProducerBatchesDeliverEveryWordExactlyOnceAtScale() throws {
    let producers = 4
    let perProducer = 4_096
    let operations = producers * perProducer
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 64))
    let recorder = WordRecorder(expectedValues: operations)

    DispatchQueue.concurrentPerform(iterations: producers + 1) { index in
      if index < producers {
        let base = index * perProducer
        var local = 0
        while local < perProducer {
          let width = min(7, perProducer - local)
          let input = (0..<width).map { UInt64(base + local + $0) }
          let accepted = input.withUnsafeBufferPointer {
            fixture.ring.enqueueBatch($0).accepted
          }
          local += accepted
        }
      } else {
        var output = [UInt64](repeating: 0, count: 19)
        while recorder.observedCount < operations {
          let report = output.withUnsafeMutableBufferPointer {
            fixture.ring.dequeueBatch(into: $0)
          }
          for value in output.prefix(report.dequeued) { recorder.record(value) }
        }
      }
    }

    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
  }

  /// Quiescent producer and consumer batches are indistinguishable from a
  /// bounded FIFO reference through a deterministic mixture of single-word
  /// and batch operations. This pins capacity arithmetic, residual-input
  /// order, output prefixes and stop evidence independently of concurrency.
  func testMpscProducerAndConsumerBatchesAgreeWithBoundedFifoReferenceModel() throws {
    let capacity = 8
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: capacity))
    var model = [UInt64]()
    var lcg = UInt64(0x9E3779B97F4A7C15)
    func random(_ bound: UInt64) -> UInt64 {
      lcg = lcg &* 6364136223846793005 &+ 1442695040888963407
      return (lcg >> 33) % bound
    }
    var nextValue = UInt64(0)
    var output = [UInt64](repeating: .max, count: 12)

    for step in 0..<20_000 {
      switch random(4) {
      case 0:
        let result = fixture.ring.enqueue(nextValue)
        if model.count == capacity {
          XCTAssertEqual(result, .full, "step \(step): full edge must agree")
        } else {
          XCTAssertEqual(result, .enqueued, "step \(step): enqueue must agree")
          model.append(nextValue)
          nextValue &+= 1
        }
      case 1:
        let width = Int(random(13))
        let input = (0..<width).map { nextValue &+ UInt64($0) }
        let report = input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) }
        let expectedAccepted = min(width, capacity - model.count)
        XCTAssertEqual(report.accepted, expectedAccepted, "step \(step): accepted prefix")
        XCTAssertEqual(
          report.accepted == width ? KernelRingBatchStop.complete : .full,
          report.stop, "step \(step): publication stop evidence")
        for index in 0..<expectedAccepted { model.append(input[index]) }
        nextValue &+= UInt64(expectedAccepted)
      case 2:
        let result = fixture.ring.dequeue()
        if let expected = model.first {
          XCTAssertEqual(result, .value(expected), "step \(step): FIFO value")
          model.removeFirst()
        } else {
          XCTAssertEqual(result, .empty, "step \(step): empty edge")
        }
      default:
        let width = Int(random(13))
        let report = output.withUnsafeMutableBufferPointer {
          fixture.ring.dequeueBatch(into: UnsafeMutableBufferPointer(
            start: $0.baseAddress, count: width))
        }
        let expectedCount = min(width, model.count)
        XCTAssertEqual(report.dequeued, expectedCount, "step \(step): dequeued prefix")
        for index in 0..<expectedCount {
          XCTAssertEqual(output[index], model[index], "step \(step): FIFO batch order")
        }
        XCTAssertEqual(
          report.dequeued == width ? KernelRingBatchStop.complete : .empty,
          report.stop, "step \(step): consumption stop evidence")
        model.removeFirst(expectedCount)
      }
    }
  }

  /// Quiescent batch drainage copies the exact published prefix in position
  /// order across wraparound. Output larger than the visible prefix stops
  /// with `.empty` and leaves the remainder unwritten; output exactly tiled
  /// to the batch size reports `.complete` even when the ring is drained,
  /// because the batch cannot know emptiness it did not probe.
  func testMpscDequeueBatchDrainsExactFifoPrefixAcrossWraparound() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 8))
    var produced = UInt64(0)
    var expected = UInt64(0)
    for _ in 0..<128 {
      for _ in 0..<6 {
        XCTAssertEqual(fixture.ring.enqueue(produced), .enqueued)
        produced &+= 1
      }
      var output = [UInt64](repeating: .max, count: 4)
      XCTAssertEqual(
        output.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
        KernelRingDequeueBatchReport(dequeued: 4, stop: .complete))
      for value in output {
        XCTAssertEqual(value, expected, "batch consumption must preserve position order")
        expected &+= 1
      }
      var wide = [UInt64](repeating: .max, count: 8)
      XCTAssertEqual(
        wide.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
        KernelRingDequeueBatchReport(dequeued: 2, stop: .empty))
      XCTAssertEqual(wide[0], expected)
      XCTAssertEqual(wide[1], expected + 1)
      XCTAssertEqual(wide[2], .max, "positions past the dequeued prefix are never written")
      expected &+= 2
    }
    XCTAssertEqual(
      fixture.ring.positions().producer, fixture.ring.positions().consumer)
  }

  /// A completely full ring drains its entire capacity as one batch in exact
  /// position order, and the cells freed by that batch are reusable by the
  /// next generation without losing ownership. This is the capacity edge of
  /// the consumer-batch contract: outstanding equals capacity, so a batch
  /// that confused full with empty would return nothing here.
  func testMpscDequeueBatchDrainsAFullRingExactlyAcrossGenerations() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 8))
    var expected = UInt64(0)
    for _ in 0..<64 {
      for offset in UInt64(0)..<8 {
        XCTAssertEqual(fixture.ring.enqueue(expected &+ offset), .enqueued)
      }
      XCTAssertEqual(fixture.ring.enqueue(.max), .full)
      var output = [UInt64](repeating: .max, count: 8)
      XCTAssertEqual(
        output.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
        KernelRingDequeueBatchReport(dequeued: 8, stop: .complete))
      for value in output {
        XCTAssertEqual(value, expected)
        expected &+= 1
      }
    }
    XCTAssertEqual(
      fixture.ring.positions().producer, fixture.ring.positions().consumer)
  }

  /// A batch that finds nothing published consumes nothing and does not move
  /// the consumer position; a zero-length output is trivially complete and
  /// writes nothing. Both edges must be non-destructive because batch callers
  /// use them inside drain loops that cannot distinguish a slow producer
  /// from a permanently empty ring.
  func testMpscDequeueBatchEmptyAndZeroOutputEdgesAreNonDestructive() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 8))
    var output = [UInt64](repeating: .max, count: 4)
    XCTAssertEqual(
      output.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
      KernelRingDequeueBatchReport(dequeued: 0, stop: .empty))
    XCTAssertEqual(output, [UInt64](repeating: .max, count: 4))
    var empty = [UInt64]()
    XCTAssertEqual(
      empty.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
      KernelRingDequeueBatchReport(dequeued: 0, stop: .complete))
    XCTAssertEqual(fixture.ring.positions().consumer, 0)
    XCTAssertEqual(fixture.ring.enqueue(77), .enqueued)
    XCTAssertEqual(
      output.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
      KernelRingDequeueBatchReport(dequeued: 1, stop: .empty))
    XCTAssertEqual(output[0], 77)
  }

  /// Concurrent producers interleave single-word publications against one
  /// batched consumer. Exactly-once delivery is the batch contract: every
  /// published generation is copied exactly once, never overwritten before
  /// its copy and never skipped behind a pending generation. The consumer
  /// batch size deliberately differs from the ring capacity so wraparound
  /// boundaries fall inside batches.
  func testMpscConcurrentProducersWithBatchedConsumerDeliverEveryWordExactlyOnceAtScale() throws {
    let producers = 4
    let perProducer = 4_096
    let operations = producers * perProducer
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 64))
    let recorder = WordRecorder(expectedValues: operations)

    DispatchQueue.concurrentPerform(iterations: producers + 1) { index in
      if index < producers {
        let base = index * perProducer
        for local in 0..<perProducer {
          let value = UInt64(base + local)
          while fixture.ring.enqueue(value) != .enqueued {}
        }
      } else {
        var output = [UInt64](repeating: 0, count: 19)
        while recorder.observedCount < operations {
          let report = output.withUnsafeMutableBufferPointer {
            fixture.ring.dequeueBatch(into: $0)
          }
          for value in output.prefix(report.dequeued) { recorder.record(value) }
        }
      }
    }

    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
  }

  /// Differential parity against an independent bounded-FIFO reference
  /// model. Quiescently the ring must be indistinguishable from a plain
  /// fixed-capacity queue through any interleaving of single and batch
  /// operations: full and empty edges, exact FIFO values, batch counts and
  /// stop evidence all agree operation for operation. The sequence is
  /// deterministic so a divergence is a reproducible protocol violation,
  /// never a flaky scheduling artifact.
  func testMpscBatchAndSingleOperationsAgreeWithBoundedFifoReferenceModel() throws {
    let capacity = 8
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: capacity))
    var model = [UInt64]()
    var lcg = UInt64(0x243F6A8885A308D3)
    func random(_ bound: UInt64) -> UInt64 {
      lcg = lcg &* 6364136223846793005 &+ 1442695040888963407
      return (lcg >> 33) % bound
    }
    var nextValue = UInt64(0)
    var output = [UInt64](repeating: .max, count: 12)

    for step in 0..<20_000 {
      switch random(3) {
      case 0:
        let result = fixture.ring.enqueue(nextValue)
        if model.count == capacity {
          XCTAssertEqual(result, .full, "step \(step): full edge must agree with the model")
        } else {
          XCTAssertEqual(result, .enqueued, "step \(step): enqueue must agree with the model")
          model.append(nextValue)
          nextValue &+= 1
        }
      case 1:
        let result = fixture.ring.dequeue()
        if let expected = model.first {
          XCTAssertEqual(result, .value(expected), "step \(step): FIFO value must agree")
          model.removeFirst()
        } else {
          XCTAssertEqual(result, .empty, "step \(step): empty edge must agree with the model")
        }
      default:
        let width = Int(random(13))
        let report = output.withUnsafeMutableBufferPointer {
          fixture.ring.dequeueBatch(into: UnsafeMutableBufferPointer(
            start: $0.baseAddress, count: width))
        }
        let expectedCount = min(width, model.count)
        XCTAssertEqual(report.dequeued, expectedCount, "step \(step): batch count must agree")
        for index in 0..<expectedCount {
          XCTAssertEqual(output[index], model[index], "step \(step): batch order must agree")
        }
        XCTAssertEqual(
          report.dequeued == width ? KernelRingBatchStop.complete : .empty,
          report.stop, "step \(step): stop evidence must agree")
        model.removeFirst(expectedCount)
      }
    }
    XCTAssertEqual(
      fixture.ring.positions().producer &- fixture.ring.positions().consumer,
      UInt64(model.count))
  }

  /// Batch turnover replaces one consumer-position publication per word with
  /// one per caller-selected batch while every cell generation edge remains
  /// exact. The benchmark catches accidental per-word position writes,
  /// scanning behavior or a fallback to repeated single-word consumption.
  func testMpscBatchConsumerTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 256))
    var output = [UInt64](repeating: 0, count: 256)
    measure {
      for round in UInt64(0)..<256 {
        for offset in UInt64(0)..<256 {
          while fixture.ring.enqueue(round &<< 8 | offset) != .enqueued {}
        }
        _ = output.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) }
      }
    }
  }

  func testMpmcFillDrainIsFifoWhenQuiescentAndFullEmptyAreNonDestructive() throws {
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 4))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
    for value in UInt64(10)..<UInt64(14) {
      XCTAssertEqual(fixture.ring.enqueue(value), .enqueued)
    }
    XCTAssertEqual(fixture.ring.enqueue(99), .full)
    XCTAssertEqual(fixture.ring.positions().outstanding, 4)
    for value in UInt64(10)..<UInt64(14) {
      XCTAssertEqual(fixture.ring.dequeue(), .value(value))
    }
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
    XCTAssertEqual(fixture.ring.positions().outstanding, 0)
  }

  func testMpmcGenerationReusePreservesQuiescentFifoOrder() throws {
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 8))
    let rounds = 512
    for round in 0..<rounds {
      let base = UInt64(round * 8)
      for offset in UInt64(0)..<UInt64(8) {
        XCTAssertEqual(fixture.ring.enqueue(base + offset), .enqueued)
      }
      XCTAssertEqual(fixture.ring.enqueue(.max), .full)
      for offset in UInt64(0)..<UInt64(8) {
        XCTAssertEqual(fixture.ring.dequeue(), .value(base + offset))
      }
      XCTAssertEqual(fixture.ring.dequeue(), .empty)
    }
    XCTAssertEqual(fixture.ring.positions().producer, UInt64(rounds * 8))
    XCTAssertEqual(fixture.ring.positions().consumer, UInt64(rounds * 8))
  }

  /// Four producers and four consumers race full/empty outcomes. The ring is
  /// not thread-fair and need not preserve producer-thread order under that
  /// contention; the behavioral contract under test is stronger and more
  /// important: every published generation is consumed exactly once and no
  /// foreign or duplicated value appears.
  func testMpmcConcurrentTransferDeliversEveryWordExactlyOnceAtScale() throws {
    let producers = 4
    let consumers = 4
    let perProducer = 2_048
    let operations = producers * perProducer
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 64))
    let recorder = WordRecorder(expectedValues: operations)

    DispatchQueue.concurrentPerform(iterations: producers + consumers) { index in
      if index < producers {
        let base = index * perProducer
        for local in 0..<perProducer {
          let value = UInt64(base + local)
          while fixture.ring.enqueue(value) != .enqueued {}
        }
      } else {
        while recorder.observedCount < operations {
          if case .value(let value) = fixture.ring.dequeue() {
            recorder.record(value)
          }
        }
      }
    }

    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
  }

  /// Producer and consumer claim retries in the general ring use the same
  /// caller-shaped contention surface without changing ownership. The test
  /// deliberately races both sides: a lost producer claim, a lost consumer
  /// claim and an obsolete position sample are all implementation states
  /// rather than user-visible loss, duplication or reordering of ownership.
  func testMpmcShapedContentionDeliversEveryWordExactlyOnceAtScale() throws {
    let pauses = RingPauseRecorder()
    var observedContention = false

    for _ in 0..<4 where !observedContention {
      let producers = 4
      let consumers = 4
      let perProducer = 1_024
      let operations = producers * perProducer
      let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 64))
      let recorder = WordRecorder(expectedValues: operations)

      DispatchQueue.concurrentPerform(iterations: producers + consumers) { index in
        if index < producers {
          let base = index * perProducer
          for local in 0..<perProducer {
            let value = UInt64(base + local)
            while fixture.ring.enqueue(
              value,
              pause: { invocation in pauses.record(invocation) }
            ) != .enqueued {}
          }
        } else {
          while recorder.observedCount < operations {
            if case .value(let value) = fixture.ring.dequeue(
              pause: { invocation in pauses.record(invocation) }
            ) {
              recorder.record(value)
            }
          }
        }
      }

      XCTAssertEqual(recorder.observedCount, operations)
      XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
      observedContention = pauses.invocationCount != 0
    }

    XCTAssertTrue(observedContention, "the contended ring runs never entered a retry")
    XCTAssertEqual(pauses.malformedCount, 0)
  }

  /// General-ring batches consume exact free and published prefixes in
  /// position order across wraparound. Quiescent behavior must be the bounded
  /// FIFO reference even though both positions are claimed by compare
  /// exchange in the concurrent form.
  func testMpmcBatchesAgreeWithBoundedFifoReferenceModel() throws {
    let capacity = 8
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: capacity))
    var model = [UInt64]()
    var lcg = UInt64(0xD1B54A32D192ED03)
    func random(_ bound: UInt64) -> UInt64 {
      lcg = lcg &* 6364136223846793005 &+ 1442695040888963407
      return (lcg >> 33) % bound
    }
    var nextValue = UInt64(0)
    var input = [UInt64](repeating: 0, count: 12)
    var output = [UInt64](repeating: .max, count: 12)

    for step in 0..<20_000 {
      switch random(4) {
      case 0:
        let result = fixture.ring.enqueue(nextValue)
        if model.count == capacity {
          XCTAssertEqual(result, .full, "step \(step): full edge must agree")
        } else {
          XCTAssertEqual(result, .enqueued, "step \(step): enqueue must agree")
          model.append(nextValue)
          nextValue &+= 1
        }
      case 1:
        let width = Int(random(13))
        for index in 0..<width { input[index] = nextValue &+ UInt64(index) }
        let report = input.withUnsafeBufferPointer {
          fixture.ring.enqueueBatch(UnsafeBufferPointer(
            start: $0.baseAddress, count: width))
        }
        let expectedAccepted = min(width, capacity - model.count)
        XCTAssertEqual(report.accepted, expectedAccepted, "step \(step): accepted prefix")
        XCTAssertEqual(
          report.accepted == width ? KernelRingBatchStop.complete : .full,
          report.stop, "step \(step): publication stop evidence")
        for index in 0..<expectedAccepted { model.append(input[index]) }
        nextValue &+= UInt64(expectedAccepted)
      case 2:
        let result = fixture.ring.dequeue()
        if let expected = model.first {
          XCTAssertEqual(result, .value(expected), "step \(step): FIFO value")
          model.removeFirst()
        } else {
          XCTAssertEqual(result, .empty, "step \(step): empty edge")
        }
      default:
        let width = Int(random(13))
        let report = output.withUnsafeMutableBufferPointer {
          fixture.ring.dequeueBatch(into: UnsafeMutableBufferPointer(
            start: $0.baseAddress, count: width))
        }
        let expectedCount = min(width, model.count)
        XCTAssertEqual(report.dequeued, expectedCount, "step \(step): dequeued prefix")
        for index in 0..<expectedCount {
          XCTAssertEqual(output[index], model[index], "step \(step): FIFO batch order")
        }
        XCTAssertEqual(
          report.dequeued == width ? KernelRingBatchStop.complete : .empty,
          report.stop, "step \(step): consumption stop evidence")
        model.removeFirst(expectedCount)
      }
    }
    XCTAssertEqual(
      fixture.ring.positions().producer &- fixture.ring.positions().consumer,
      UInt64(model.count))
  }

  /// Full-ring and empty-ring batch answers are exact non-destructive edges
  /// for the general ring as well. Zero-width input and output are trivially
  /// complete and never move either position.
  func testMpmcBatchFullEmptyAndZeroWidthEdgesAreNonDestructive() throws {
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 2))
    var output = [UInt64](repeating: .max, count: 3)
    XCTAssertEqual(
      output.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
      KernelRingDequeueBatchReport(dequeued: 0, stop: .empty))
    XCTAssertEqual(output, [UInt64](repeating: .max, count: 3))

    let input: [UInt64] = [41, 42, 43]
    XCTAssertEqual(
      input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) },
      KernelRingEnqueueBatchReport(accepted: 2, stop: .full))
    XCTAssertEqual(
      input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) },
      KernelRingEnqueueBatchReport(accepted: 0, stop: .full))
    XCTAssertEqual(fixture.ring.positions().outstanding, 2)

    var wide = [UInt64](repeating: .max, count: 3)
    XCTAssertEqual(
      wide.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
      KernelRingDequeueBatchReport(dequeued: 2, stop: .empty))
    XCTAssertEqual(Array(wide.prefix(2)), [41, 42])
    XCTAssertEqual(wide[2], .max)

    let emptyInput = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    XCTAssertEqual(
      fixture.ring.enqueueBatch(emptyInput),
      KernelRingEnqueueBatchReport(accepted: 0, stop: .complete))
    var emptyOutput = [UInt64]()
    XCTAssertEqual(
      emptyOutput.withUnsafeMutableBufferPointer { fixture.ring.dequeueBatch(into: $0) },
      KernelRingDequeueBatchReport(dequeued: 0, stop: .complete))
    XCTAssertEqual(fixture.ring.positions().producer, fixture.ring.positions().consumer)
  }

  /// Batched producers and batched consumers race in the general ring. The
  /// range compare exchanges must preserve exactly-once generation ownership
  /// without depending on thread FIFO service; the population recorder is the
  /// authoritative evidence because position order under contention is not a
  /// producer-thread ordering promise.
  func testMpmcConcurrentBatchesDeliverEveryWordExactlyOnceAtScale() throws {
    let producers = 4
    let consumers = 4
    let perProducer = 2_048
    let operations = producers * perProducer
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 64))
    let recorder = WordRecorder(expectedValues: operations)

    DispatchQueue.concurrentPerform(iterations: producers + consumers) { index in
      if index < producers {
        let base = index * perProducer
        var local = 0
        while local < perProducer {
          let width = min(5, perProducer - local)
          let values = (0..<width).map { UInt64(base + local + $0) }
          let accepted = values.withUnsafeBufferPointer {
            fixture.ring.enqueueBatch($0).accepted
          }
          local += accepted
        }
      } else {
        var output = [UInt64](repeating: 0, count: 11)
        while recorder.observedCount < operations {
          let report = output.withUnsafeMutableBufferPointer {
            fixture.ring.dequeueBatch(into: $0)
          }
          for value in output.prefix(report.dequeued) { recorder.record(value) }
        }
      }
    }

    XCTAssertEqual(recorder.observedCount, operations)
    XCTAssertTrue(recorder.validateExactlyOnce(expectedValues: operations))
  }

  /// Shaped batch forms keep fast terminal edges silent: empty output,
  /// non-retried empty evidence and non-retried full evidence are not
  /// contention. The invocation contract is the same one-based retry evidence
  /// as the single-word forms when racing claims do occur.
  func testMpmcBatchContentionPausesAreSilentWithoutRetriedContention() throws {
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 2))
    var pauses: [UInt32] = []
    var output = [UInt64](repeating: 0, count: 2)
    XCTAssertEqual(
      output.withUnsafeMutableBufferPointer {
        fixture.ring.dequeueBatch(into: $0, pause: { pauses.append($0) })
      },
      KernelRingDequeueBatchReport(dequeued: 0, stop: .empty))
    let input: [UInt64] = [51, 52, 53]
    XCTAssertEqual(
      input.withUnsafeBufferPointer {
        fixture.ring.enqueueBatch($0, pause: { pauses.append($0) })
      },
      KernelRingEnqueueBatchReport(accepted: 2, stop: .full))
    XCTAssertEqual(
      input.withUnsafeBufferPointer {
        fixture.ring.enqueueBatch($0, pause: { pauses.append($0) })
      },
      KernelRingEnqueueBatchReport(accepted: 0, stop: .full))
    XCTAssertTrue(pauses.isEmpty)
  }

  /// Scoped single-word publication is completion assistance around the
  /// ring's exact atomic edge: the producing body observes the word still
  /// unpublished, zero remains an ordinary payload, and capacity refusal
  /// carries the completed body result rather than mutating the ring.
  func testSpscScopedSinglePublicationRunsBodyBeforeEdgeAndCarriesFullEvidence() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 2))
    var bodySawOutstanding = UInt64.max

    let published: KernelRingScopedPublicationResult<Int> =
      fixture.ring.withPublication(0) {
        bodySawOutstanding = fixture.ring.positions().outstanding
        return 5
      }
    guard case .enqueued(let publicationValue) = consume published else {
      return XCTFail("scoped single publication did not enqueue its word")
    }
    XCTAssertEqual(publicationValue, 5)
    XCTAssertEqual(bodySawOutstanding, 0)
    XCTAssertEqual(fixture.ring.enqueue(1), .enqueued)

    let full: KernelRingScopedPublicationResult<Int> =
      fixture.ring.withPublication(.max) { 9 }
    guard case .full(let fullValue) = consume full else {
      return XCTFail("scoped single publication did not preserve full evidence")
    }
    XCTAssertEqual(fullValue, 9)
    XCTAssertEqual(fixture.ring.positions().outstanding, 2)
    XCTAssertEqual(fixture.ring.dequeue(), .value(0))
    XCTAssertEqual(fixture.ring.dequeue(), .value(1))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// A throwing single-word producer composition still publishes the word
  /// whose work ended before the error escapes. The deferred edge is exactly
  /// one publication, not a replay or a hidden retry loop.
  func testSpscScopedSinglePublicationPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 2))
    var bodyRuns = 0

    do {
      let result: KernelRingScopedPublicationResult<Int> =
        try fixture.ring.withPublication(17) { () -> Int in
          bodyRuns += 1
          throw ScopedRingFailure()
        }
      _ = consume result
      XCTFail("throwing scoped single publication returned normally")
    } catch {
      XCTAssertTrue(error is ScopedRingFailure)
    }

    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.ring.dequeue(), .value(17))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// Scoped single-word consumption runs its body only after exactly-once
  /// removal wins. Empty evidence runs no body, and a throwing consumer body
  /// cannot reinsert or duplicate the transferred word.
  func testSpscScopedSingleConsumptionRunsOnlyAfterExactRemoval() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 2))
    var emptyBodies = 0
    let empty: KernelRingScopedConsumptionResult<Int> =
      fixture.ring.withConsumption { word in
        emptyBodies += 1
        return Int(word)
      }
    guard case .empty = consume empty else {
      return XCTFail("empty scoped single consumption ran as a value edge")
    }
    XCTAssertEqual(emptyBodies, 0)

    XCTAssertEqual(fixture.ring.enqueue(42), .enqueued)
    let consumed: KernelRingScopedConsumptionResult<Int> =
      fixture.ring.withConsumption { word in
        XCTAssertEqual(word, 42)
        return 6
      }
    guard case .value(let value, word: let word) = consume consumed else {
      return XCTFail("scoped single consumption lost its exact word")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(word, 42)
    XCTAssertEqual(fixture.ring.dequeue(), .empty)

    XCTAssertEqual(fixture.ring.enqueue(43), .enqueued)
    do {
      let result: KernelRingScopedConsumptionResult<Int> =
        try fixture.ring.withConsumption { _ -> Int in
          throw ScopedRingFailure()
        }
      _ = consume result
      XCTFail("throwing scoped single consumption returned normally")
    } catch {
      XCTAssertTrue(error is ScopedRingFailure)
    }
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// The multi-producer single-word scope forwards the relaxation shape and
  /// keeps terminal full evidence non-destructive. The body result is carried
  /// on both outcomes because the producing work completed before admission.
  func testMpscScopedSinglePublicationCarriesExactAdmissionEvidence() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 2))
    var pauses: [UInt32] = []
    XCTAssertEqual(fixture.ring.enqueue(70), .enqueued)

    let published: KernelRingScopedPublicationResult<Int> =
      fixture.ring.withPublication(71, pause: { pauses.append($0) }) { 4 }
    guard case .enqueued(let publicationValue) = consume published else {
      return XCTFail("multi-producer scoped single publication did not enqueue")
    }
    XCTAssertEqual(publicationValue, 4)

    let full: KernelRingScopedPublicationResult<Int> =
      fixture.ring.withPublication(72, pause: { pauses.append($0) }) { 8 }
    guard case .full(let fullValue) = consume full else {
      return XCTFail("multi-producer scoped single publication lost full evidence")
    }
    XCTAssertEqual(fullValue, 8)
    XCTAssertTrue(pauses.isEmpty)
    XCTAssertEqual(fixture.ring.dequeue(), .value(70))
    XCTAssertEqual(fixture.ring.dequeue(), .value(71))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// General-ring single-word scopes preserve the arbitrary-word contract
  /// and exact removal ordering while forwarding the caller's relaxation
  /// shape only to lock-free position-claim retries.
  func testMpmcScopedSingleWordTransferPreservesExactEvidence() throws {
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 2))
    var publicationPauses: [UInt32] = []
    var consumptionPauses: [UInt32] = []
    var emptyBodies = 0

    let empty: KernelRingScopedConsumptionResult<Int> =
      fixture.ring.withConsumption(pause: { consumptionPauses.append($0) }) { word in
        emptyBodies += 1
        return Int(word)
      }
    guard case .empty = consume empty else {
      return XCTFail("general-ring empty scoped consumption ran a body")
    }
    XCTAssertEqual(emptyBodies, 0)

    let published: KernelRingScopedPublicationResult<Int> =
      fixture.ring.withPublication(0, pause: { publicationPauses.append($0) }) { 3 }
    guard case .enqueued(let publicationValue) = consume published else {
      return XCTFail("general-ring scoped publication did not enqueue zero")
    }
    XCTAssertEqual(publicationValue, 3)

    let consumed: KernelRingScopedConsumptionResult<Int> =
      fixture.ring.withConsumption(pause: { consumptionPauses.append($0) }) { word in
        XCTAssertEqual(word, 0)
        return 10
      }
    guard case .value(let consumptionValue, word: let consumedWord) = consume consumed else {
      return XCTFail("general-ring scoped consumption lost zero")
    }
    XCTAssertEqual(consumptionValue, 10)
    XCTAssertEqual(consumedWord, 0)
    XCTAssertTrue(publicationPauses.isEmpty)
    XCTAssertTrue(consumptionPauses.isEmpty)
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// Scoped single-word composition must not become a batch or hidden retry
  /// loop. This fixed turnover measures one body/publication/consumption
  /// triple per word for each ownership shape at fixed power-of-two capacity.
  func testScopedRingSingleTurnoverBenchmarkAtFixedScale() throws {
    let spsc = try XCTUnwrap(SpscRingFixture(capacity: 64))
    let mpsc = try XCTUnwrap(MpscRingFixture(capacity: 64))
    let mpmc = try XCTUnwrap(MpmcRingFixture(capacity: 64))

    measure {
      for value in UInt64(0)..<UInt64(2_000) {
        let sp: KernelRingScopedPublicationResult<Int> =
          spsc.ring.withPublication(value) { 0 }
        guard case .enqueued = consume sp else {
          XCTFail("SPSC scoped single publication became full at fixed scale")
          return
        }
        let sc: KernelRingScopedConsumptionResult<Int> =
          spsc.ring.withConsumption { _ in 0 }
        guard case .value = consume sc else {
          XCTFail("SPSC scoped single consumption lost a word")
          return
        }

        let mp: KernelRingScopedPublicationResult<Int> =
          mpsc.ring.withPublication(value) { 0 }
        guard case .enqueued = consume mp else {
          XCTFail("MPSC scoped single publication became full at fixed scale")
          return
        }
        let mc: KernelRingScopedConsumptionResult<Int> =
          mpsc.ring.withConsumption { _ in 0 }
        guard case .value = consume mc else {
          XCTFail("MPSC scoped single consumption lost a word")
          return
        }

        let gp: KernelRingScopedPublicationResult<Int> =
          mpmc.ring.withPublication(value) { 0 }
        guard case .enqueued = consume gp else {
          XCTFail("MPMC scoped single publication became full at fixed scale")
          return
        }
        let gc: KernelRingScopedConsumptionResult<Int> =
          mpmc.ring.withConsumption { _ in 0 }
        guard case .value = consume gc else {
          XCTFail("MPMC scoped single consumption lost a word")
          return
        }
      }
    }
  }

  /// Scoped publication is completion assistance around the ring's exact
  /// batch edge: the producing body observes the batch still unpublished, and
  /// the normal result carries both its value and the exact accepted-prefix
  /// report rather than a second racy sample.
  func testSpscScopedPublicationBatchRunsBodyBeforeExactEdge() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 4))
    let input: [UInt64] = [21, 22]
    var bodySawOutstanding = UInt64.max

    let outcome: (Int, KernelRingEnqueueBatchReport) = input.withUnsafeBufferPointer { buffer in
      let result: KernelRingScopedBatchPublicationResult<Int> =
        fixture.ring.withPublicationBatch(words: buffer) {
          bodySawOutstanding = fixture.ring.positions().outstanding
          return 7
        }
      guard case .published(let value, report: let report) = consume result else {
        XCTFail("scoped ring publication did not produce publication evidence")
        return (0, KernelRingEnqueueBatchReport(accepted: 0, stop: .full))
      }
      return (value, report)
    }

    XCTAssertEqual(bodySawOutstanding, 0)
    XCTAssertEqual(outcome.0, 7)
    XCTAssertEqual(outcome.1, KernelRingEnqueueBatchReport(accepted: 2, stop: .complete))
    XCTAssertEqual(fixture.ring.dequeue(), .value(21))
    XCTAssertEqual(fixture.ring.dequeue(), .value(22))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// A throwing producer composition still publishes the batch whose work
  /// ended before the error escapes. The scope performs the same edge in the
  /// deferred path rather than silently dropping words the composition had
  /// represented as output.
  func testSpscScopedPublicationBatchPublishesAcrossThrow() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 4))
    let input: [UInt64] = [23, 24]
    var bodyRuns = 0

    do {
      try input.withUnsafeBufferPointer { buffer in
        let result: KernelRingScopedBatchPublicationResult<Int> =
          try fixture.ring.withPublicationBatch(words: buffer) { () -> Int in
            bodyRuns += 1
            throw ScopedRingFailure()
          }
        _ = consume result
      }
      XCTFail("throwing scoped ring publication body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedRingFailure)
    }

    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(fixture.ring.dequeue(), .value(23))
    XCTAssertEqual(fixture.ring.dequeue(), .value(24))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// Scoped consumption passes exactly the report-length FIFO prefix to the
  /// body. Once that removal edge has won, a throwing consumer body cannot
  /// reinsert or duplicate the words; the ring remains empty.
  func testSpscScopedConsumptionBatchPassesExactPrefixAndNeverReinsertsOnThrow() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 4))
    let input: [UInt64] = [31, 32]
    XCTAssertEqual(
      input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) },
      KernelRingEnqueueBatchReport(accepted: 2, stop: .complete))
    var output = [UInt64](repeating: .max, count: 4)

    let outcome: ([UInt64], KernelRingDequeueBatchReport) =
      output.withUnsafeMutableBufferPointer { buffer in
        let result: KernelRingScopedBatchConsumptionResult<[UInt64]> =
          fixture.ring.withConsumptionBatch(into: buffer) { words in
            Array(words)
          }
        guard case .consumed(let value, report: let report) = consume result else {
          XCTFail("scoped ring consumption did not produce consumption evidence")
          return ([], KernelRingDequeueBatchReport(dequeued: 0, stop: .empty))
        }
        return (value, report)
      }
    XCTAssertEqual(outcome.0, [31, 32])
    XCTAssertEqual(outcome.1, KernelRingDequeueBatchReport(dequeued: 2, stop: .empty))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)

    XCTAssertEqual(
      input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) },
      KernelRingEnqueueBatchReport(accepted: 2, stop: .complete))
    do {
      try output.withUnsafeMutableBufferPointer { buffer in
        let result: KernelRingScopedBatchConsumptionResult<Int> =
          try fixture.ring.withConsumptionBatch(into: buffer) { _ -> Int in
            throw ScopedRingFailure()
          }
        _ = consume result
      }
      XCTFail("throwing scoped ring consumption body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedRingFailure)
    }
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// A partial multi-producer publication remains exact evidence rather than
  /// hidden retry: the body result is carried, only the accepted input prefix
  /// becomes visible and the unaccepted suffix remains unpublished caller
  /// input. The scope forwards the caller's relaxation shape without invoking
  /// it on this non-retried edge.
  func testMpscScopedPublicationBatchCarriesPartialEvidence() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 2))
    XCTAssertEqual(fixture.ring.enqueue(40), .enqueued)
    let input: [UInt64] = [41, 42]
    var pauses: [UInt32] = []

    let outcome: (Int, KernelRingEnqueueBatchReport) = input.withUnsafeBufferPointer { buffer in
      let result: KernelRingScopedBatchPublicationResult<Int> =
        fixture.ring.withPublicationBatch(
          words: buffer, pause: { pauses.append($0) }
        ) { 8 }
      guard case .published(let value, report: let report) = consume result else {
        XCTFail("scoped multi-producer publication did not produce evidence")
        return (0, KernelRingEnqueueBatchReport(accepted: 0, stop: .full))
      }
      return (value, report)
    }

    XCTAssertEqual(outcome.0, 8)
    XCTAssertEqual(outcome.1, KernelRingEnqueueBatchReport(accepted: 1, stop: .full))
    XCTAssertTrue(pauses.isEmpty)
    XCTAssertEqual(fixture.ring.dequeue(), .value(40))
    XCTAssertEqual(fixture.ring.dequeue(), .value(41))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// The single-consumer cell-ring scope drains the contiguous published
  /// prefix before invoking the body. `.empty` here means the output was
  /// wider than that prefix, not a failure to run the consumption work.
  func testMpscScopedConsumptionBatchPassesContiguousPrefix() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 4))
    let input: [UInt64] = [51, 52]
    XCTAssertEqual(
      input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) },
      KernelRingEnqueueBatchReport(accepted: 2, stop: .complete))
    var output = [UInt64](repeating: .max, count: 4)

    let outcome: ([UInt64], KernelRingDequeueBatchReport) =
      output.withUnsafeMutableBufferPointer { buffer in
        let result: KernelRingScopedBatchConsumptionResult<[UInt64]> =
          fixture.ring.withConsumptionBatch(into: buffer) { words in
            Array(words)
          }
        guard case .consumed(let value, report: let report) = consume result else {
          XCTFail("scoped multi-producer consumption did not produce evidence")
          return ([], KernelRingDequeueBatchReport(dequeued: 0, stop: .empty))
        }
        return (value, report)
      }

    XCTAssertEqual(outcome.0, [51, 52])
    XCTAssertEqual(outcome.1, KernelRingDequeueBatchReport(dequeued: 2, stop: .empty))
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// The general ring's scoped consumption forwards the relaxation shape and
  /// still keeps terminal uncontended evidence silent. Exact FIFO order and
  /// consumption count come from the report-length prefix rather than output
  /// capacity.
  func testMpmcScopedConsumptionBatchPassesExactPrefixWithoutRetriedContention() throws {
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 4))
    let input: [UInt64] = [61, 62]
    XCTAssertEqual(
      input.withUnsafeBufferPointer { fixture.ring.enqueueBatch($0) },
      KernelRingEnqueueBatchReport(accepted: 2, stop: .complete))
    var output = [UInt64](repeating: .max, count: 3)
    var pauses: [UInt32] = []

    let outcome: ([UInt64], KernelRingDequeueBatchReport) =
      output.withUnsafeMutableBufferPointer { buffer in
        let result: KernelRingScopedBatchConsumptionResult<[UInt64]> =
          fixture.ring.withConsumptionBatch(
            into: buffer, pause: { pauses.append($0) }
          ) { words in
            Array(words)
          }
        guard case .consumed(let value, report: let report) = consume result else {
          XCTFail("scoped general-ring consumption did not produce evidence")
          return ([], KernelRingDequeueBatchReport(dequeued: 0, stop: .empty))
        }
        return (value, report)
      }

    XCTAssertEqual(outcome.0, [61, 62])
    XCTAssertEqual(outcome.1, KernelRingDequeueBatchReport(dequeued: 2, stop: .empty))
    XCTAssertTrue(pauses.isEmpty)
    XCTAssertEqual(fixture.ring.dequeue(), .empty)
  }

  /// Zero-width scoped batches are complete empty edges and still run their
  /// bodies once: the body is the composition's work, while the exact report
  /// is what carries admission evidence. Neither ring position moves.
  func testMpmcScopedZeroWidthBatchesRunBodyWithoutMovingPositions() throws {
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 2))
    let input: [UInt64] = []
    var output: [UInt64] = []
    var publicationBodies = 0
    var consumptionBodies = 0

    let publication: (Int, KernelRingEnqueueBatchReport) =
      input.withUnsafeBufferPointer { buffer in
        let result: KernelRingScopedBatchPublicationResult<Int> =
          fixture.ring.withPublicationBatch(words: buffer) {
            publicationBodies += 1
            return 3
          }
        guard case .published(let value, report: let report) = consume result else {
          XCTFail("zero-width scoped publication did not produce evidence")
          return (0, KernelRingEnqueueBatchReport(accepted: 1, stop: .full))
        }
        return (value, report)
      }
    let consumption: (Int, KernelRingDequeueBatchReport) =
      output.withUnsafeMutableBufferPointer { buffer in
        let result: KernelRingScopedBatchConsumptionResult<Int> =
          fixture.ring.withConsumptionBatch(into: buffer) { words in
            consumptionBodies += 1
            return words.count
          }
        guard case .consumed(let value, report: let report) = consume result else {
          XCTFail("zero-width scoped consumption did not produce evidence")
          return (1, KernelRingDequeueBatchReport(dequeued: 1, stop: .empty))
        }
        return (value, report)
      }

    XCTAssertEqual(publication.0, 3)
    XCTAssertEqual(publication.1, KernelRingEnqueueBatchReport(accepted: 0, stop: .complete))
    XCTAssertEqual(consumption.0, 0)
    XCTAssertEqual(consumption.1, KernelRingDequeueBatchReport(dequeued: 0, stop: .complete))
    XCTAssertEqual(publicationBodies, 1)
    XCTAssertEqual(consumptionBodies, 1)
    XCTAssertEqual(fixture.ring.positions().producer, fixture.ring.positions().consumer)
  }

  /// An empty nonzero-width consumption is exact evidence too: the body runs
  /// with a zero-length prefix rather than being skipped, and the report is
  /// what distinguishes that empty edge from a complete zero-width output.
  func testMpmcScopedConsumptionEmptyEdgeRunsBodyWithEmptyPrefix() throws {
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 2))
    var output = [UInt64](repeating: .max, count: 1)
    var bodyRuns = 0

    let outcome: (Int, KernelRingDequeueBatchReport) =
      output.withUnsafeMutableBufferPointer { buffer in
        let result: KernelRingScopedBatchConsumptionResult<Int> =
          fixture.ring.withConsumptionBatch(into: buffer) { words in
            bodyRuns += 1
            return words.count
          }
        guard case .consumed(let value, report: let report) = consume result else {
          XCTFail("empty scoped consumption did not produce evidence")
          return (1, KernelRingDequeueBatchReport(dequeued: 1, stop: .complete))
        }
        return (value, report)
      }

    XCTAssertEqual(outcome.0, 0)
    XCTAssertEqual(outcome.1, KernelRingDequeueBatchReport(dequeued: 0, stop: .empty))
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(output, [.max])
  }

  /// Scoped batch composition must not turn the ring data path into hidden
  /// repeated single-word operations. This fixed turnover measures complete
  /// publication/consumption batch pairs for all three ownership shapes with
  /// batches as wide as their fixed power-of-two capacity rather than a small
  /// non-representative prefix.
  func testScopedRingBatchTurnoverBenchmarkAtFixedScale() throws {
    let spsc = try XCTUnwrap(SpscRingFixture(capacity: 64))
    let mpsc = try XCTUnwrap(MpscRingFixture(capacity: 64))
    let mpmc = try XCTUnwrap(MpmcRingFixture(capacity: 64))
    let input = [UInt64](0..<64)
    var output = [UInt64](repeating: 0, count: 64)

    measure {
      for _ in 0..<256 {
        for ring in 0..<3 {
          let published = input.withUnsafeBufferPointer { buffer -> Bool in
            switch ring {
            case 0:
              let result: KernelRingScopedBatchPublicationResult<Int> =
                spsc.ring.withPublicationBatch(words: buffer) { 0 }
              guard case .published(_, report: let report) = consume result else { return false }
              return report.accepted == buffer.count
            case 1:
              let result: KernelRingScopedBatchPublicationResult<Int> =
                mpsc.ring.withPublicationBatch(words: buffer) { 0 }
              guard case .published(_, report: let report) = consume result else { return false }
              return report.accepted == buffer.count
            default:
              let result: KernelRingScopedBatchPublicationResult<Int> =
                mpmc.ring.withPublicationBatch(words: buffer) { 0 }
              guard case .published(_, report: let report) = consume result else { return false }
              return report.accepted == buffer.count
            }
          }
          guard published else {
            XCTFail("scoped ring publication batch did not accept the fixed input")
            return
          }
          let consumed = output.withUnsafeMutableBufferPointer { buffer -> Bool in
            switch ring {
            case 0:
              let result: KernelRingScopedBatchConsumptionResult<Int> =
                spsc.ring.withConsumptionBatch(into: buffer) { $0.count }
              guard case .consumed(let count, report: let report) = consume result else { return false }
              return count == buffer.count && report.dequeued == buffer.count
            case 1:
              let result: KernelRingScopedBatchConsumptionResult<Int> =
                mpsc.ring.withConsumptionBatch(into: buffer) { $0.count }
              guard case .consumed(let count, report: let report) = consume result else { return false }
              return count == buffer.count && report.dequeued == buffer.count
            default:
              let result: KernelRingScopedBatchConsumptionResult<Int> =
                mpmc.ring.withConsumptionBatch(into: buffer) { $0.count }
              guard case .consumed(let count, report: let report) = consume result else { return false }
              return count == buffer.count && report.dequeued == buffer.count
            }
          }
          guard consumed else {
            XCTFail("scoped ring consumption batch did not drain the fixed output")
            return
          }
        }
      }
    }
  }

  /// The singular-role ring must remain two word writes/reads around a slot
  /// transfer in the uncontended case; this benchmark catches accidental
  /// compare-exchange or scanning regressions rather than asserting a time.
  func testSpscUncontendedTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(SpscRingFixture(capacity: 1024))
    measure {
      for value in UInt64(0)..<UInt64(20_000) {
        while fixture.ring.enqueue(value) != .enqueued {}
        guard case .value = fixture.ring.dequeue() else {
          XCTFail("single-consumer turnover lost a value")
          return
        }
      }
    }
  }

  /// The single-consumer form's uncontended path must retain its ownership
  /// split: the producer still uses one position claim and the consumer has no
  /// compare-exchange or capacity scan. Measuring uncontended turnover catches
  /// a regression that quietly copies the multi-consumer claim protocol into
  /// the hot single-consumer edge.
  func testMpscUncontendedTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 1024))
    measure {
      for value in UInt64(0)..<UInt64(20_000) {
        while fixture.ring.enqueue(value) != .enqueued {}
        guard case .value = fixture.ring.dequeue() else {
          XCTFail("single-consumer ring turnover lost a value")
          return
        }
      }
    }
  }

  /// Contended producer claims are the reason this form exists. The singular
  /// consumer drains the same fixed population after every measurement round,
  /// so the measured shape remains concurrent position admission plus exact
  /// generation turnover rather than unbounded accumulation.
  func testMpscContendedTransferBenchmarkAtFixedScale() throws {
    let fixture = try XCTUnwrap(MpscRingFixture(capacity: 128))
    let producers = 8
    let perProducer = 256
    let operations = producers * perProducer
    measure {
      DispatchQueue.concurrentPerform(iterations: producers + 1) { index in
        if index < producers {
          let base = index * perProducer
          for local in 0..<perProducer {
            let value = UInt64(base + local)
            while fixture.ring.enqueue(value) != .enqueued {}
          }
        } else {
          var consumed = 0
          while consumed < operations {
            if case .value = fixture.ring.dequeue() {
              consumed += 1
            }
          }
        }
      }
    }
  }

  /// The general ring's uncontended path is the per-cell generation protocol:
  /// one position claim, one payload write/read and one sequence publication
  /// on each side. The benchmark proves that path remains turnover-shaped at
  /// fixed capacity rather than becoming capacity-scanning.
  func testMpmcUncontendedTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(MpmcRingFixture(capacity: 1024))
    measure {
      for value in UInt64(0)..<UInt64(20_000) {
        while fixture.ring.enqueue(value) != .enqueued {}
        guard case .value = fixture.ring.dequeue() else {
          XCTFail("multi-consumer turnover lost a value")
          return
        }
      }
    }
  }
}
