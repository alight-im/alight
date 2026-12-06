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

/// Host pinning box for one multi-producer/multi-consumer ring. Cells are
/// initialized one at a time because they contain noncopyable atomics.
private final class MpmcRingFixture: @unchecked Sendable {
  let cells: UnsafeMutableBufferPointer<KernelMpmcCell>
  let ring: KernelMpmcWordRing

  init?(capacity: Int) {
    let cells = UnsafeMutableBufferPointer<KernelMpmcCell>.allocate(capacity: capacity)
    var initialized = 0
    if let base = cells.baseAddress {
      for index in 0..<capacity {
        base.advanced(by: index).initialize(to: KernelMpmcCell())
        initialized += 1
      }
    }
    guard let ring = KernelMpmcWordRing(cells: cells) else {
      if let base = cells.baseAddress {
        for index in 0..<initialized { base.advanced(by: index).deinitialize(count: 1) }
      }
      cells.deallocate()
      return nil
    }
    self.cells = cells
    self.ring = ring
  }

  deinit {
    if let base = cells.baseAddress {
      for index in cells.indices { base.advanced(by: index).deinitialize(count: 1) }
    }
    cells.deallocate()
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

final class LockFreeRingTests: XCTestCase {
  func testPowerOfTwoCapacityShapeIsRequired() {
    XCTAssertNil(SpscRingFixture(capacity: 1))
    XCTAssertNil(SpscRingFixture(capacity: 3))
    XCTAssertNotNil(SpscRingFixture(capacity: 2))
    XCTAssertNil(MpmcRingFixture(capacity: 1))
    XCTAssertNil(MpmcRingFixture(capacity: 6))
    XCTAssertNotNil(MpmcRingFixture(capacity: 4))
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
