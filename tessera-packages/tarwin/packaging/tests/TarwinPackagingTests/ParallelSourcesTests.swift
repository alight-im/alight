import Foundation
import XCTest

@testable import TarwinPackaging

private enum ParallelSourcesTestError: Error, Equatable {
  case work(Int)
  case context
}

private final class ParallelSourcesTestContext {}

private final class ParallelSourcesTestState: @unchecked Sendable {
  private let lock = NSLock()
  private var started: [Int: ObjectIdentifier] = [:]
  private var finishedContexts: [Int: ObjectIdentifier] = [:]
  private var finishOrder: [Int] = []
  private var partnerReleased = false

  func start(_ index: Int, context: ParallelSourcesTestContext) {
    lock.lock()
    started[index] = ObjectIdentifier(context)
    lock.unlock()
  }

  var distinctStartedContextCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return Set(started.values).count
  }

  func hasStarted(_ index: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return started[index] != nil
  }

  func hasFinished(_ index: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return finishedContexts[index] != nil
  }

  var startedCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return started.count
  }

  func releasePartner() {
    lock.lock()
    partnerReleased = true
    lock.unlock()
  }

  var partnerIsReleased: Bool {
    lock.lock()
    defer { lock.unlock() }
    return partnerReleased
  }

  func finish(_ index: Int, context: ParallelSourcesTestContext) {
    lock.lock()
    finishedContexts[index] = ObjectIdentifier(context)
    finishOrder.append(index)
    lock.unlock()
  }

  func context(after index: Int) -> ObjectIdentifier? {
    lock.lock()
    defer { lock.unlock() }
    return finishedContexts[index]
  }

  func completionIsBefore(_ first: Int, _ second: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard let firstPosition = finishOrder.firstIndex(of: first),
      let secondPosition = finishOrder.firstIndex(of: second)
    else { return false }
    return firstPosition < secondPosition
  }
}

final class ParallelSourcesTests: XCTestCase {
  func testEmptyContextualMapNeedsNoWorkerContext() throws {
    let values: [Int] = try parallelSourceMapWithContext(
      count: 0, workerLimit: 2,
      makeContext: { () throws -> ParallelSourcesTestContext in
        throw ParallelSourcesTestError.context
      }
    ) { (_: ParallelSourcesTestContext, index: Int) in
      index
    }
    XCTAssertEqual(values, [])
  }

  func testContextualMapPreservesCanonicalOrderAndLowestFailure() throws {
    let values = try parallelSourceMapWithContext(
      count: 17, workerLimit: 3,
      makeContext: { ParallelSourcesTestContext() }
    ) { _, index in
      index * 3
    }
    XCTAssertEqual(values, (0..<17).map { $0 * 3 })

    XCTAssertThrowsError(
      try parallelSourceMapWithContext(
        count: 17, workerLimit: 3,
        makeContext: { ParallelSourcesTestContext() }
      ) { _, index -> Int in
        if index == 4 || index == 9 { throw ParallelSourcesTestError.work(index) }
        return index
      }
    ) {
      XCTAssertEqual($0 as? ParallelSourcesTestError, .work(4))
    }
  }

  func testContextualMapDoesNotStartLaterObjectsAfterFailure() throws {
    let state = ParallelSourcesTestState()
    XCTAssertThrowsError(
      try parallelSourceMapWithContext(
        count: 8, workerLimit: 2,
        makeContext: { ParallelSourcesTestContext() }
      ) { context, index -> Int in
        state.start(index, context: context)
        if index == 0 {
          // Both initial claims must be active before index zero fails. Once
          // it does, a later object cannot change the canonical first failure
          // and must never consume transfer time.
          for _ in 0..<50_000 where !state.hasStarted(1) {
            Thread.sleep(forTimeInterval: 0.0001)
          }
          state.releasePartner()
          throw ParallelSourcesTestError.work(index)
        }
        if index == 1 {
          for _ in 0..<50_000 where !state.partnerIsReleased {
            Thread.sleep(forTimeInterval: 0.0001)
          }
          // Leave the failure enough time to publish before this worker can
          // claim again; the assertion below is about the scheduler's gate,
          // not about a race with in-flight cleanup.
          Thread.sleep(forTimeInterval: 0.02)
        }
        state.finish(index, context: context)
        return index
      }
    ) {
      XCTAssertEqual($0 as? ParallelSourcesTestError, .work(0))
    }
    XCTAssertEqual(state.startedCount, 2)
  }

  func testContextualMapBalancesSlowObjectsAcrossWorkers() throws {
    let state = ParallelSourcesTestState()
    let values = try parallelSourceMapWithContext(
      count: 6, workerLimit: 2,
      makeContext: { ParallelSourcesTestContext() }
    ) { context, index in
      state.start(index, context: context)
      // Give both workers a bounded opportunity to start before either first
      // item completes. Then make index zero the large object. A fixed
      // contiguous partition would leave index two behind it on the same
      // worker; the shared queue must let the other worker claim it.
      for _ in 0..<50_000 where state.distinctStartedContextCount < 2 {
        Thread.sleep(forTimeInterval: 0.0001)
      }
      if index == 0 {
        // Once worker one has finished index two, the scheduling evidence is
        // already established; the large object need not sleep for a wall-clock
        // estimate of that independent work.
        for _ in 0..<50_000 where !state.hasFinished(2) {
          Thread.sleep(forTimeInterval: 0.0001)
        }
      } else {
        Thread.sleep(forTimeInterval: 0.001)
      }
      state.finish(index, context: context)
      return index
    }
    XCTAssertEqual(values, Array(0..<6))
    XCTAssertTrue(state.completionIsBefore(2, 0))
    XCTAssertNotEqual(state.context(after: 2), state.context(after: 0))
  }

  func testContextualMapFailsWhenNoContextCanBeConstructed() throws {
    XCTAssertThrowsError(
      try parallelSourceMapWithContext(
        count: 2, workerLimit: 2,
        makeContext: { () throws -> ParallelSourcesTestContext in
          throw ParallelSourcesTestError.context
        }
      ) { (_: ParallelSourcesTestContext, index: Int) in
        index
      }
    ) {
      XCTAssertEqual($0 as? ParallelSourcesTestError, .context)
    }
  }

  func testContextualMapDegradesAroundOneContextConstructionFailure() throws {
    let creations = NSLock()
    var created = 0
    let values = try parallelSourceMapWithContext(
      count: 32, workerLimit: 4,
      makeContext: {
        creations.lock()
        created += 1
        let first = created == 1
        creations.unlock()
        if first { throw ParallelSourcesTestError.context }
        return ParallelSourcesTestContext()
      }
    ) { _, index in
      index
    }
    XCTAssertEqual(values, Array(0..<32))
  }

  func testContextualMapMaximumObjectQueueBenchmark() throws {
    let count = 16_384
    let started = ContinuousClock.now
    let values = try parallelSourceMapWithContext(
      count: count, workerLimit: max(2, min(8, ProcessInfo.processInfo.activeProcessorCount)),
      makeContext: { ParallelSourcesTestContext() }
    ) { _, index in
      index ^ (index >> 3)
    }
    let elapsed = ContinuousClock.now - started
    print(
      "contextual parallel object benchmark: \(count) objects completed "
        + "in \(elapsed)")
    XCTAssertEqual(values.count, count)
    XCTAssertEqual(try XCTUnwrap(values.last), (count - 1) ^ ((count - 1) >> 3))
  }
}
