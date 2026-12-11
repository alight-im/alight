import Foundation
import Synchronization
import TarwinSync
import TarwinSyncHosted
import XCTest

private func makeEpochNode() -> UnsafeMutablePointer<EpochRetired> {
  let node = UnsafeMutablePointer<EpochRetired>.allocate(capacity: 1)
  node.initialize(to: EpochRetired())
  return node
}

private func destroyEpochNode(_ node: UnsafeMutablePointer<EpochRetired>) {
  node.deinitialize(count: 1)
  node.deallocate()
}

private func nodeKey(_ node: UnsafeMutablePointer<EpochRetired>) -> UInt {
  UInt(bitPattern: node)
}

private final class EpochHandbackLog: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [Int] = []

  func append(_ value: Int) {
    lock.lock()
    values.append(value)
    lock.unlock()
  }

  func snapshot() -> [Int] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

final class HostedEpochReclaimerTests: XCTestCase {
  /// The binding owns the storage lifetime problem rather than changing the
  /// primitive's grace rule: a real host thread inside its bound slot keeps
  /// an already unpublished node out of the reclaim callback until it leaves.
  func testBoundHostReaderHoldsReclaimableNodeUntilItLeaves() throws {
    let epochs = try XCTUnwrap(HostedEpochReclaimer(participantCount: 4))
    let entered = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let readerFailed = Atomic<Bool>(false)
    let boundSlot = Atomic<Int>(-1)

    let reader = Thread {
      guard let slot = epochs.bindCurrentThread() else {
        readerFailed.store(true, ordering: .releasing)
        finished.signal()
        return
      }
      boundSlot.store(slot, ordering: .releasing)
      let answer = epochs.withCurrentRead { () -> Int in
        entered.signal()
        _ = leave.wait(timeout: .now() + 10)
        return 41
      }
      if answer != 41 || !epochs.unbindCurrentThread() {
        readerFailed.store(true, ordering: .releasing)
      }
      finished.signal()
    }
    reader.start()
    XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)
    let slot = boundSlot.load(ordering: .acquiring)
    XCTAssertGreaterThanOrEqual(slot, 0)

    let node = makeEpochNode()
    var reclaimed = 0
    epochs.retire(node)
    XCTAssertEqual(epochs.report().pendingCount, 1)
    XCTAssertEqual(
      epochs.advance(limit: 1) { handed in
        XCTAssertEqual(handed, node)
        reclaimed += 1
        destroyEpochNode(handed)
      }, 0)

    var lagging: [EpochReaderLag] = []
    let lag = epochs.inspectLag { lagging.append($0) }
    guard case .active(_, let laggingSlots, let readers) = lag else {
      XCTFail("expected active lag evidence, got \(lag)")
      leave.signal()
      XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
      return
    }
    XCTAssertEqual(laggingSlots, 1)
    XCTAssertEqual(readers, 1)
    XCTAssertEqual(lagging, [EpochReaderLag(slot: slot, readers: 1)])

    XCTAssertEqual(
      epochs.advance(limit: 1) { handed in
        XCTAssertEqual(handed, node)
        reclaimed += 1
        destroyEpochNode(handed)
      }, 0)
    XCTAssertEqual(reclaimed, 0)
    XCTAssertEqual(epochs.outstandingCount, 1)

    leave.signal()
    XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
    XCTAssertFalse(readerFailed.load(ordering: .acquiring))

    XCTAssertEqual(
      epochs.advance(limit: 1) { handed in
        XCTAssertEqual(handed, node)
        reclaimed += 1
        destroyEpochNode(handed)
      }, 1)
    XCTAssertEqual(reclaimed, 1)
    XCTAssertEqual(epochs.outstandingCount, 0)
    XCTAssertEqual(epochs.report(), EpochReclaimReport(
      pendingCount: 0, graceCount: 0, readyCount: 0, outstandingCount: 0, graceTicket: 0))
  }

  /// Batch order and the bounded handback quantum are the primitive's exact
  /// ownership evidence. The hosted wrapper preserves both while reclaim
  /// callbacks actually destroy the manually allocated nodes they receive.
  func testRetireBatchPreservesOrderAndAdvanceQuantumExactly() throws {
    let epochs = try XCTUnwrap(HostedEpochReclaimer(participantCount: 2))
    var identifiers: [UInt: Int] = [:]
    var nodes: [UnsafeMutablePointer<EpochRetired>] = []
    for index in 0..<4 {
      let node = makeEpochNode()
      identifiers[nodeKey(node)] = index
      nodes.append(node)
    }

    nodes.withUnsafeBufferPointer { epochs.retireBatch($0) }
    XCTAssertEqual(epochs.report(), EpochReclaimReport(
      pendingCount: 4, graceCount: 0, readyCount: 0, outstandingCount: 4, graceTicket: 0))

    var order: [Int] = []
    XCTAssertEqual(
      epochs.advance(limit: 4) { node in
        order.append(identifiers[nodeKey(node)]!)
        destroyEpochNode(node)
      }, 0)
    XCTAssertEqual(order, [])
    let duringGrace = epochs.report()
    XCTAssertEqual(duringGrace.pendingCount, 0)
    XCTAssertEqual(duringGrace.graceCount, 4)
    XCTAssertEqual(duringGrace.readyCount, 0)
    XCTAssertNotEqual(duringGrace.graceTicket, 0)

    XCTAssertEqual(
      epochs.advance(limit: 2) { node in
        order.append(identifiers[nodeKey(node)]!)
        destroyEpochNode(node)
      }, 2)
    XCTAssertEqual(order, [0, 1])
    XCTAssertEqual(epochs.report(), EpochReclaimReport(
      pendingCount: 0, graceCount: 0, readyCount: 2, outstandingCount: 2, graceTicket: 0))

    XCTAssertEqual(
      epochs.advance(limit: 8) { node in
        order.append(identifiers[nodeKey(node)]!)
        destroyEpochNode(node)
      }, 2)
    XCTAssertEqual(order, [0, 1, 2, 3])
    XCTAssertEqual(epochs.outstandingCount, 0)
  }

  /// Binding is machine evidence, not merely a caller convention: one host
  /// thread cannot occupy two slots, one slot cannot have two owners, and an
  /// unbind is refused while the convenience read entry is still active.
  func testThreadBindingOwnershipAndUnbindDepthAreExact() throws {
    let epochs = try XCTUnwrap(HostedEpochReclaimer(participantCount: 3))
    XCTAssertNil(epochs.currentBoundSlot())
    XCTAssertTrue(epochs.bindCurrentThread(slot: 2))
    XCTAssertTrue(epochs.bindCurrentThread(slot: 2))
    XCTAssertFalse(epochs.bindCurrentThread(slot: 1))
    XCTAssertEqual(epochs.currentBoundSlot(), 2)

    var unbindInsideRead = true
    let answer = epochs.withCurrentRead { () -> Int in
      unbindInsideRead = epochs.unbindCurrentThread()
      return 17
    }
    XCTAssertEqual(answer, 17)
    XCTAssertFalse(unbindInsideRead)
    XCTAssertEqual(epochs.currentBoundSlot(), 2)

    let attempted = DispatchSemaphore(value: 0)
    let otherFinished = DispatchSemaphore(value: 0)
    let otherFailedToSteal = Atomic<Bool>(false)
    let other = Thread {
      otherFailedToSteal.store(!epochs.bindCurrentThread(slot: 2), ordering: .releasing)
      attempted.signal()
      otherFinished.signal()
    }
    other.start()
    XCTAssertEqual(attempted.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(otherFinished.wait(timeout: .now() + 10), .success)
    XCTAssertTrue(otherFailedToSteal.load(ordering: .acquiring))

    XCTAssertTrue(epochs.unbindCurrentThread())
    XCTAssertNil(epochs.currentBoundSlot())
    XCTAssertEqual(epochs.bindCurrentThread(), 0)
    XCTAssertTrue(epochs.unbindCurrentThread())
  }

  /// POSIX may reuse a numeric thread identifier. Binding therefore has a
  /// thread-exit destructor: a thread that terminates without an explicit
  /// unbind still releases its slot before a later thread can own it.
  func testThreadExitRecyclesAnUnunboundSlot() throws {
    let epochs = try XCTUnwrap(HostedEpochReclaimer(participantCount: 1))
    let bound = DispatchSemaphore(value: 0)
    let boundSlot = Atomic<Int>(-1)
    let thread = Thread {
      if let slot = epochs.bindCurrentThread() {
        boundSlot.store(slot, ordering: .releasing)
      }
      bound.signal()
    }
    thread.start()
    XCTAssertEqual(bound.wait(timeout: .now() + 10), .success)
    let slot = boundSlot.load(ordering: .acquiring)
    XCTAssertEqual(slot, 0)

    var recycled = false
    for _ in 0..<500 {
      if epochs.bindCurrentThread(slot: slot) {
        recycled = true
        break
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertTrue(recycled)
    XCTAssertEqual(epochs.currentBoundSlot(), slot)
    XCTAssertTrue(epochs.unbindCurrentThread())
  }

  /// Retirement itself kicks the hosted driver and each timer pass performs
  /// one bounded primitive step. The worker therefore reclaims without a
  /// writer calling `advance`, while preserving node FIFO order and the
  /// configured handback quantum.
  func testReclamationDriverDrainsRetirementsInOrderWithQuantum() throws {
    let epochs = try XCTUnwrap(HostedEpochReclaimer(participantCount: 2))
    var identifiers: [UInt: Int] = [:]
    var nodes: [UnsafeMutablePointer<EpochRetired>] = []
    for index in 0..<3 {
      let node = makeEpochNode()
      identifiers[nodeKey(node)] = index
      nodes.append(node)
    }
    let log = EpochHandbackLog()
    let handed = DispatchSemaphore(value: 0)

    XCTAssertFalse(epochs.startReclamationDriver(
      intervalNanoseconds: 1_000_000, quantum: 0) { _ in })
    XCTAssertFalse(epochs.startReclamationDriver(
      intervalNanoseconds: 0, quantum: 1) { _ in })
    XCTAssertTrue(epochs.startReclamationDriver(
      intervalNanoseconds: 1_000_000, quantum: 1) { node in
        log.append(identifiers[nodeKey(node)]!)
        destroyEpochNode(node)
        handed.signal()
      })
    XCTAssertTrue(epochs.isReclamationDriverRunning)
    XCTAssertFalse(epochs.startReclamationDriver(
      intervalNanoseconds: 1_000_000, quantum: 1) { _ in })

    epochs.retire(nodes[0])
    XCTAssertEqual(handed.wait(timeout: .now() + 10), .success)
    Array(nodes.dropFirst()).withUnsafeBufferPointer { epochs.retireBatch($0) }
    XCTAssertEqual(handed.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(handed.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(log.snapshot(), [0, 1, 2])
    XCTAssertEqual(epochs.outstandingCount, 0)
    XCTAssertTrue(epochs.stopReclamationDriver())
    XCTAssertFalse(epochs.isReclamationDriverRunning)
    XCTAssertFalse(epochs.stopReclamationDriver())
    XCTAssertTrue(epochs.startReclamationDriver(
      intervalNanoseconds: 1_000_000, quantum: 1) { _ in })
    XCTAssertTrue(epochs.stopReclamationDriver())
  }

  /// Driver stop is synchronous lifetime evidence: it cannot return while a
  /// reclaim callback still owns node storage, because destroying the hosted
  /// object after stop must not race that callback.
  func testReclamationDriverStopJoinsAnInFlightReclaimCallback() throws {
    let epochs = try XCTUnwrap(HostedEpochReclaimer(participantCount: 2))
    let node = makeEpochNode()
    let callbackEntered = DispatchSemaphore(value: 0)
    let releaseCallback = DispatchSemaphore(value: 0)
    let stopFinished = DispatchSemaphore(value: 0)
    let stopResult = Atomic<Bool>(false)

    XCTAssertTrue(epochs.startReclamationDriver(
      intervalNanoseconds: 1_000_000, quantum: 1) { handed in
        XCTAssertEqual(handed, node)
        callbackEntered.signal()
        _ = releaseCallback.wait(timeout: .now() + 10)
        destroyEpochNode(handed)
      })
    epochs.retire(node)
    XCTAssertEqual(callbackEntered.wait(timeout: .now() + 10), .success)

    let stopper = Thread {
      stopResult.store(epochs.stopReclamationDriver(), ordering: .releasing)
      stopFinished.signal()
    }
    stopper.start()
    XCTAssertEqual(stopFinished.wait(timeout: .now() + 0.02), .timedOut)
    releaseCallback.signal()
    XCTAssertEqual(stopFinished.wait(timeout: .now() + 10), .success)
    XCTAssertTrue(stopResult.load(ordering: .acquiring))
    XCTAssertEqual(epochs.outstandingCount, 0)
  }

  /// Explicit slots remain the primitive's operation. A hosted user can
  /// enter nested reads through caller-selected slots without claiming the
  /// binding table, and the slot table size is the only admission boundary.
  func testExplicitSlotReadsComposeWithoutBinding() throws {
    let epochs = try XCTUnwrap(HostedEpochReclaimer(participantCount: 2))
    XCTAssertNil(epochs.currentBoundSlot())
    var nested = 0
    let answer = epochs.withRead(slot: 97) { () -> Int in
      epochs.withRead(slot: 98) {
        nested += 1
      }
      return nested
    }
    XCTAssertEqual(answer, 1)
    XCTAssertNil(epochs.currentBoundSlot())
    XCTAssertNil(epochs.withCurrentRead { 1 })
    XCTAssertNil(HostedEpochReclaimer(participantCount: 0))
  }
}
