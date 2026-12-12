import Dispatch
import Foundation
import Synchronization
import TarwinSync
import TarwinSyncHosted
import XCTest

/// Host instrumentation for MCS mutual exclusion. The atomic depth is outside
/// the lock under test, so overlapping critical sections remain observable;
/// the protected count is mutated only while the primitive owns the section.
private final class HostedMcsCriticalProbe: @unchecked Sendable {
  private let depth = Atomic<Int>(0)
  private let maximumDepth = Atomic<Int>(0)
  private(set) var protectedCount = 0

  func enter() {
    depth.wrappingAdd(1, ordering: .sequentiallyConsistent)
    let current = depth.load(ordering: .sequentiallyConsistent)
    while true {
      let maximum = maximumDepth.load(ordering: .sequentiallyConsistent)
      guard current > maximum else { break }
      if maximumDepth.compareExchange(
        expected: maximum, desired: current, ordering: .sequentiallyConsistent
      ).exchanged { break }
    }
  }

  func mutate() {
    protectedCount += 1
  }

  func exit() {
    depth.wrappingSubtract(1, ordering: .sequentiallyConsistent)
  }

  var maximumObservedDepth: Int {
    maximumDepth.load(ordering: .sequentiallyConsistent)
  }
}

final class HostedSpinLockOwnerTests: XCTestCase {
  /// Zero node storage cannot represent even one execution context. Positive
  /// storage is adopted exactly and invalid node evidence remains the
  /// primitive's rather than being reinterpreted by the owner.
  func testHostedMcsSpinLockConstructionAndExactNodeAdmission() throws {
    XCTAssertNil(HostedMcsSpinLock(capacity: 0))
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 2))
    XCTAssertEqual(owner.capacity, 2)
    XCTAssertEqual(owner.lock.capacity(), 2)
    XCTAssertEqual(owner.lock.lock(node: -1), .invalid)
    XCTAssertEqual(owner.lock.lock(node: 2), .invalid)
    XCTAssertEqual(owner.lock.tryLock(node: 2), .invalid)
  }

  /// The owner keeps the execution-context node live across exact ticketed
  /// ownership and reuse. A second overlapping use of that same node is a
  /// typed refusal rather than recursive or corrupt queue admission.
  func testHostedMcsSpinLockOwnerPreservesExactNodeLifecycle() throws {
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: 1))
    guard case .acquired(let first) = owner.lock.lock(node: 0) else {
      return XCTFail("initial MCS acquisition failed")
    }
    XCTAssertEqual(owner.lock.lock(node: 0), .contextBusy)
    XCTAssertEqual(owner.lock.tryLock(node: 0), .contextBusy)
    XCTAssertEqual(owner.lock.unlock(first), .released)
    XCTAssertEqual(owner.lock.unlock(first), .stale)

    guard case .acquired(let second) = owner.lock.tryLock(node: 0) else {
      return XCTFail("node reuse after release failed")
    }
    XCTAssertEqual(owner.lock.unlock(second), .released)
  }

  /// Concurrent host workers use distinct fixed nodes through the owner. The
  /// primitive's local-node queue must preserve mutual exclusion while every
  /// worker eventually acquires and releases without copying node storage.
  func testHostedMcsSpinLockOwnerConcurrentMutualExclusion() throws {
    let workerCount = 4
    let iterations = 500
    let owner = try XCTUnwrap(HostedMcsSpinLock(capacity: workerCount))
    let probe = HostedMcsCriticalProbe()

    DispatchQueue.concurrentPerform(iterations: workerCount) { node in
      for _ in 0..<iterations {
        guard case .acquired(let ticket) = owner.lock.lock(node: node) else {
          XCTFail("worker MCS acquisition failed")
          continue
        }
        probe.enter()
        probe.mutate()
        probe.exit()
        XCTAssertEqual(owner.lock.unlock(ticket), .released)
      }
    }

    XCTAssertEqual(probe.protectedCount, workerCount * iterations)
    XCTAssertEqual(probe.maximumObservedDepth, 1)
  }
}
