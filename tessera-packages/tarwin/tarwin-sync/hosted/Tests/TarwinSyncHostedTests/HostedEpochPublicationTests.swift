import Foundation
import Synchronization
import TarwinSync
import TarwinSyncHosted
import XCTest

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

/// Reconstruct one handed-back node's box payload without disturbing
/// ownership, then perform the universal release. Recording before release
/// is exact because the publication-edge reference still owns the object at
/// that point.
private func recordAndReclaim(
  _ node: UnsafeMutablePointer<EpochRetired>,
  into log: EpochHandbackLog
) {
  let raw = UnsafeMutableRawPointer(node)
  let bitsOffset = (MemoryLayout<EpochRetired>.stride + MemoryLayout<UInt>.alignment - 1)
    & ~(MemoryLayout<UInt>.alignment - 1)
  let bits = raw.load(fromByteOffset: bitsOffset, as: UInt.self)
  if let opaque = UnsafeRawPointer(bitPattern: bits) {
    let box = Unmanaged<HostedEpochPublicationBox<Int>>.fromOpaque(opaque)
      .takeUnretainedValue()
    log.append(box.payload)
  }
  HostedEpochReclamation.reclaimBox(node)
}

final class HostedEpochPublicationTests: XCTestCase {
  /// A host thread inside a bound read scope keeps the replaced box out of
  /// reclamation until it leaves, and the universal handback closure then
  /// releases exactly the publication edge's reference.
  func testReaderPinsReplacedBoxUntilItLeaves() throws {
    let reclaimer = try XCTUnwrap(HostedEpochReclaimer(participantCount: 4))
    let cell = try XCTUnwrap(
      HostedEpochPublication<Int>(reclaimer: reclaimer))
    var first: HostedEpochPublicationBox<Int>? = .init(payload: 11)
    weak var weakFirst = first
    XCTAssertTrue(cell.publish(first).isPublished)
    first = nil

    let entered = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let observed = Atomic<Int>(0)

    let reader = Thread {
      guard reclaimer.bindCurrentThread() != nil else {
        finished.signal()
        return
      }
      _ = cell.withCurrentRead { box in
        entered.signal()
        _ = leave.wait(timeout: .now() + 10)
        // The scope is still open after the replacement below: the box the
        // reader entered with must remain exact observable storage.
        if box?.payload == 11 { observed.store(1, ordering: .releasing) }
      }
      _ = reclaimer.unbindCurrentThread()
      finished.signal()
    }
    reader.start()
    XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)

    let second = HostedEpochPublicationBox<Int>(payload: 22)
    XCTAssertTrue(cell.publish(second).isPublished)
    XCTAssertEqual(reclaimer.report().pendingCount, 1)
    var reclaimed = 0
    _ = reclaimer.advance(limit: 4) { _ in reclaimed += 1 }
    XCTAssertEqual(reclaimed, 0, "open read scope must hold the grace period")
    XCTAssertNotNil(weakFirst)

    leave.signal()
    XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(observed.load(ordering: .acquiring), 1)

    var drained = 0
    for _ in 0..<8 where drained == 0 {
      drained += reclaimer.advance(limit: 4) { node in
        HostedEpochReclamation.reclaimBox(node)
      }
    }
    XCTAssertEqual(drained, 1)
    XCTAssertNil(weakFirst, "handback must release the publication reference")
  }

  /// Republishing the identical box is the primitive's `.unchanged` edge:
  /// nothing is queued and no ownership moves, exactly as a word-identical
  /// kernel publication.
  func testRepublicationOfSameBoxIsUnchanged() throws {
    let reclaimer = try XCTUnwrap(HostedEpochReclaimer(participantCount: 2))
    let cell = try XCTUnwrap(
      HostedEpochPublication<Int>(reclaimer: reclaimer))
    let box = HostedEpochPublicationBox<Int>(payload: 7)
    XCTAssertTrue(cell.publish(box).isPublished)
    XCTAssertEqual(cell.publish(box), .unchanged)
    XCTAssertEqual(reclaimer.report().pendingCount, 0)
    XCTAssertTrue(cell.diagnosticBox === box)
  }

  /// Clearing the cell publishes the empty word and retires the predecessor
  /// through the exact same chain as a replacement.
  func testClearingRetiresPredecessor() throws {
    let reclaimer = try XCTUnwrap(HostedEpochReclaimer(participantCount: 2))
    let cell = try XCTUnwrap(
      HostedEpochPublication<Int>(reclaimer: reclaimer))
    var box: HostedEpochPublicationBox<Int>? = .init(payload: 5)
    weak var weakBox = box
    XCTAssertTrue(cell.publish(box).isPublished)
    box = nil

    XCTAssertTrue(cell.publish(nil).isPublished)
    XCTAssertNil(cell.diagnosticBox)
    var drained = 0
    for _ in 0..<8 where drained == 0 {
      drained += reclaimer.advance(limit: 4) { node in
        HostedEpochReclamation.reclaimBox(node)
      }
    }
    XCTAssertEqual(drained, 1)
    XCTAssertNil(weakBox)

    // Clearing an already empty cell is the zero-word unchanged edge.
    XCTAssertEqual(cell.publish(nil), .unchanged)
    XCTAssertEqual(reclaimer.report().pendingCount, 0)
  }

  /// Conditional publication compares exact serialized object identity: a
  /// mismatched expectation publishes nothing and returns the current word,
  /// while the matching expectation replaces atomically.
  func testConditionalPublicationIdentity() throws {
    let reclaimer = try XCTUnwrap(HostedEpochReclaimer(participantCount: 2))
    let cell = try XCTUnwrap(
      HostedEpochPublication<Int>(reclaimer: reclaimer))
    let first = HostedEpochPublicationBox<Int>(payload: 1)
    let other = HostedEpochPublicationBox<Int>(payload: 2)
    let successor = HostedEpochPublicationBox<Int>(payload: 3)
    XCTAssertTrue(cell.publish(first).isPublished)

    let mismatch = cell.publishIfCurrent(expected: other, successor)
    guard case .notCurrent(let current) = mismatch else {
      XCTFail("mismatched expectation must not publish")
      return
    }
    XCTAssertEqual(current, UInt64(UInt(bitPattern: Unmanaged.passUnretained(first).toOpaque())))
    XCTAssertTrue(cell.diagnosticBox === first)
    XCTAssertEqual(reclaimer.report().pendingCount, 0)

    XCTAssertTrue(cell.publishIfCurrent(expected: first, successor).isPublished)
    XCTAssertTrue(cell.diagnosticBox === successor)
    XCTAssertEqual(reclaimer.report().pendingCount, 1)
    XCTAssertEqual(cell.publishIfCurrent(expected: successor, successor), .unchanged)
  }

  /// Replacement order is the exact FIFO retirement order of the primitive:
  /// three successive boxes come back oldest first through one quantum, and
  /// universal reclamation releases each publication reference.
  func testReplacementHandbackOrderIsFifo() throws {
    let reclaimer = try XCTUnwrap(HostedEpochReclaimer(participantCount: 2))
    let cell = try XCTUnwrap(
      HostedEpochPublication<Int>(reclaimer: reclaimer))
    let log = EpochHandbackLog()
    for payload in [31, 32, 33] {
      XCTAssertTrue(cell.publish(HostedEpochPublicationBox<Int>(payload: payload)).isPublished)
    }
    XCTAssertEqual(reclaimer.report().pendingCount, 2)
    var drained = 0
    for _ in 0..<8 where drained < 2 {
      drained += reclaimer.advance(limit: 1) { node in recordAndReclaim(node, into: log) }
    }
    XCTAssertEqual(drained, 2)
    XCTAssertEqual(log.snapshot(), [31, 32])
  }

  /// The driver path drains replacement chains without any writer waiting:
  /// retirement kicks schedule bounded passes and synchronous stop leaves no
  /// callback in flight, with every replaced box released.
  func testDriverDrainsReplacedBoxes() throws {
    let reclaimer = try XCTUnwrap(HostedEpochReclaimer(participantCount: 4))
    let cell = try XCTUnwrap(
      HostedEpochPublication<Int>(reclaimer: reclaimer))
    let log = EpochHandbackLog()
    XCTAssertTrue(
      reclaimer.startReclamationDriver(
        intervalNanoseconds: 500_000, quantum: 2
      ) { node in recordAndReclaim(node, into: log) })

    for payload in [41, 42, 43, 44] {
      XCTAssertTrue(cell.publish(HostedEpochPublicationBox<Int>(payload: payload)).isPublished)
    }
    let deadline = Date().addingTimeInterval(10)
    while log.snapshot().count < 3, Date() < deadline {
      Thread.sleep(forTimeInterval: 0.005)
    }
    XCTAssertTrue(reclaimer.stopReclamationDriver())
    XCTAssertEqual(log.snapshot(), [41, 42, 43])
    XCTAssertEqual(reclaimer.outstandingCount, 0)
  }

  /// A box still current when the cell is destroyed was never queued; the
  /// destructor releases the publication-edge reference directly rather than
  /// leaking it or routing it through the reclaimer.
  func testDestructorReleasesCurrentBox() throws {
    let reclaimer = try XCTUnwrap(HostedEpochReclaimer(participantCount: 2))
    weak var weakBox: HostedEpochPublicationBox<Int>?
    do {
      let cell = try XCTUnwrap(
        HostedEpochPublication<Int>(reclaimer: reclaimer))
      var box: HostedEpochPublicationBox<Int>? = .init(payload: 9)
      weakBox = box
      XCTAssertTrue(cell.publish(box).isPublished)
      box = nil
      XCTAssertNotNil(weakBox)
    }
    XCTAssertNil(weakBox)
    XCTAssertEqual(reclaimer.outstandingCount, 0)
  }

  /// Explicit-slot reads compose with the primitive's slot discipline: an
  /// initial box is visible through every participant slot and nested reads
  /// on one slot observe the same publication.
  func testExplicitSlotAndNestedReads() throws {
    let reclaimer = try XCTUnwrap(HostedEpochReclaimer(participantCount: 3))
    let box = HostedEpochPublicationBox<Int>(payload: 17)
    let cell = try XCTUnwrap(
      HostedEpochPublication<Int>(reclaimer: reclaimer, initial: box))
    XCTAssertTrue(cell.diagnosticBox === box)
    let observed = cell.withRead(slot: 0) { outer in
      cell.withRead(slot: 0) { inner in
        (outer?.payload, inner?.payload)
      }
    }
    XCTAssertEqual(observed.0, 17)
    XCTAssertEqual(observed.1, 17)
  }
}

private extension EpochPublicationResult {
  var isPublished: Bool {
    if case .published = self { return true }
    return false
  }
}

private extension EpochConditionalPublicationResult {
  var isPublished: Bool {
    if case .published = self { return true }
    return false
  }
}
