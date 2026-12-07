import XCTest

@testable import TarwinSync

/// Interrupt-safe forms of the sleeping mutex, reader-writer lock and
/// sequence lock. These tests pin the observable edge ordering: architecture
/// masking surrounds the complete gate critical section, including donation,
/// wake and owner-evidence publications, and the exact token is restored only
/// after the gate is released.
final class LockInterruptTests: XCTestCase {
  private func withMutex(_ body: (borrowing KernelMutex) throws -> Void) rethrows {
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: 4)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    defer {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
    }
    guard let mutex = KernelMutex(waiters: waiters, state: state) else {
      return XCTFail("mutex setup")
    }
    try body(mutex)
  }

  private func withRwLock(_ body: (borrowing KernelRwLock) throws -> Void) rethrows {
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: 4)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: 4)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    defer {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
    }
    guard let lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      return XCTFail("reader-writer lock setup")
    }
    try body(lock)
  }

  /// Mutex acquisition, cancellation, handoff and inheritance evidence are
  /// the same operations through the interrupt forms, with the mask and exact
  /// restore token bracketing every gate critical section.
  func testMutexInterruptFormsPreserveHandoffAndCancellation() {
    withMutex { mutex in
      var events: [String] = []
      XCTAssertEqual(
        mutex.lockInterrupts(
          thread: 1, context: 101, precedence: 5, ownerRunning: false,
          mask: {
            events.append("mask")
            return 11
          },
          restore: { token in events.append("restore:\(token)") }),
        .acquired)
      XCTAssertEqual(events, ["mask", "restore:11"])

      events.removeAll()
      XCTAssertEqual(
        mutex.ownerStateInterrupts(
          thread: 1,
          mask: {
            events.append("mask-owner")
            return 17
          },
          restore: { token in events.append("restore-owner:\(token)") }),
        MutexOwnerState(
          thread: 1, context: 101, basePrecedence: 5,
          inheritedContext: 101, inheritedPrecedence: 5))
      XCTAssertEqual(events, ["mask-owner", "restore-owner:17"])
      XCTAssertNil(mutex.ownerStateInterrupts(thread: 2, mask: { 0 }, restore: { _ in }))

      var queued: MutexTicket?
      switch mutex.lockInterrupts(
        thread: 2, context: 202, precedence: 8, ownerRunning: false,
        mask: {
          events.append("mask2")
          return 12
        },
        restore: { token in events.append("restore2:\(token)") }) {
      case .queued(let ticket, let donation):
        queued = ticket
        XCTAssertEqual(donation, MutexDonation(owner: 1, context: 202, precedence: 8))
      default:
        return XCTFail("second thread did not queue")
      }
      XCTAssertEqual(events.suffix(2), ["mask2", "restore2:12"])

      events.removeAll()
      switch mutex.unlockInterrupts(
        thread: 1,
        mask: {
          events.append("mask")
          return 13
        },
        restore: { token in events.append("restore:\(token)") }) {
      case .handedOff(let handoff):
        XCTAssertEqual(handoff.thread, 2)
        XCTAssertEqual(handoff.inheritedPrecedence, 8)
      default:
        return XCTFail("missing interrupt-form handoff")
      }
      XCTAssertEqual(events, ["mask", "restore:13"])

      guard let ticket = queued else { return XCTFail("missing ticket") }
      XCTAssertFalse(mutex.cancelInterrupts(ticket, mask: { 0 }, restore: { _ in }))

      events.removeAll()
      XCTAssertEqual(
        mutex.currentInheritedPrecedenceInterrupts(
          mask: {
            events.append("mask")
            return 14
          },
          restore: { token in events.append("restore:\(token)") }),
        8)
      XCTAssertEqual(events, ["mask", "restore:14"])
      XCTAssertEqual(mutex.unlock(thread: 2), .unlocked)
    }
  }

  /// A cancelled mutex waiter is removed inside the masked section and the
  /// owner's inherited precedence is recomputed before the interrupt state
  /// returns.
  func testMutexInterruptCancellationRecomputesInheritanceInsideMask() throws {
    try withMutex { mutex in
      XCTAssertEqual(mutex.lock(thread: 1, context: 101, precedence: 3, ownerRunning: false), .acquired)
      var low: MutexTicket?
      var high: MutexTicket?
      for item: (thread: UInt64, context: UInt64, precedence: UInt32) in [
        (2, 202, 4), (3, 303, 9),
      ] {
        guard case .queued(let ticket, _) = mutex.lock(
          thread: item.thread, context: item.context,
          precedence: item.precedence, ownerRunning: false)
        else { return XCTFail("thread did not queue") }
        if item.thread == 2 { low = ticket } else { high = ticket }
      }
      XCTAssertEqual(mutex.currentInheritedPrecedence(), 9)

      var events: [String] = []
      var publications: [MutexOwnerState] = []
      XCTAssertTrue(mutex.cancelInterrupts(
        try XCTUnwrap(high),
        publishInheritance: {
          publications.append($0)
          events.append("publish:\($0.thread)")
        },
        mask: {
          events.append("mask")
          return 21
        },
        restore: { token in events.append("restore:\(token)") }))
      XCTAssertEqual(events, ["mask", "publish:1", "restore:21"])
      XCTAssertEqual(publications, [
        MutexOwnerState(
          thread: 1, context: 101, basePrecedence: 3,
          inheritedContext: 202, inheritedPrecedence: 4)
      ])
      XCTAssertEqual(mutex.currentInheritedPrecedence(), 4)
      XCTAssertEqual(mutex.currentInheritedContext(), 202)

      XCTAssertTrue(mutex.cancel(try XCTUnwrap(low)))
      XCTAssertEqual(mutex.unlock(thread: 1), .unlocked)
    }
  }

  /// Reader-writer donation and wake publications are observable callbacks;
  /// they must occur after masking and before restore, because they are part
  /// of the same atomic state mutation as the queue and owner updates.
  func testRwLockInterruptFormsKeepDonationAndWakeInsideMask() {
    withRwLock { lock in
      var events: [String] = []
      XCTAssertEqual(
        lock.readLockInterrupts(
          thread: 1, context: 101, precedence: 4,
          mask: {
            events.append("mask")
            return 31
          },
          restore: { token in events.append("restore:\(token)") }),
        .acquired)
      XCTAssertEqual(events, ["mask", "restore:31"])

      var writer: RwTicket?
      events.removeAll()
      switch lock.writeLockInterrupts(
        thread: 2, context: 202, precedence: 9,
        donate: { donation in events.append("donate:\(donation.owner)") },
        mask: {
          events.append("mask")
          return 32
        },
        restore: { token in events.append("restore:\(token)") }) {
      case .queued(let ticket): writer = ticket
      default: return XCTFail("writer did not queue")
      }
      XCTAssertEqual(events, ["mask", "donate:1", "restore:32"])

      events.removeAll()
      var wakes: [RwWake] = []
      XCTAssertEqual(
        lock.unlockReadInterrupts(
          thread: 1,
          wake: { wake in
            events.append("wake:\(wake.thread)")
            wakes.append(wake)
          },
          mask: {
            events.append("mask")
            return 33
          },
          restore: { token in events.append("restore:\(token)") }),
        .handedOff)
      XCTAssertEqual(wakes.map(\.thread), [2])
      XCTAssertEqual(events, ["mask", "wake:2", "restore:33"])

      // The handed-off writer ticket is consumed by ownership transfer, so
      // interrupt cancellation correctly refuses the stale generation.
      if let writer {
        XCTAssertFalse(lock.cancelInterrupts(writer, mask: { 0 }, restore: { _ in }))
      }
      XCTAssertEqual(lock.unlockWrite(thread: 2), .unlocked)
    }
  }

  /// Cancellation of a writer can grant the readers that writer preference
  /// had held back; in the interrupt form those grants stay inside the mask.
  func testRwLockInterruptCancellationPublishesReaderGrantsInsideMask() throws {
    try withRwLock { lock in
      XCTAssertEqual(lock.readLock(thread: 1, context: 101, precedence: 4), .acquired)
      var writer: RwTicket?
      guard case .queued(let writerTicket) = lock.writeLock(thread: 2, context: 202, precedence: 8)
      else { return XCTFail("writer did not queue") }
      writer = writerTicket
      guard case .queued = lock.readLock(thread: 3, context: 303, precedence: 5)
      else { return XCTFail("reader did not queue behind writer") }

      var events: [String] = []
      var woken: [UInt64] = []
      var publications: [RwOwnerState] = []
      XCTAssertTrue(lock.cancelInterrupts(
        try XCTUnwrap(writer),
        wake: { wake in
          events.append("wake:\(wake.thread)")
          woken.append(wake.thread)
        },
        publishInheritance: {
          publications.append($0)
          events.append("publish:\($0.thread)")
        },
        mask: {
          events.append("mask")
          return 41
        },
        restore: { token in events.append("restore:\(token)") }))
      XCTAssertEqual(woken, [3])
      XCTAssertEqual(events, ["mask", "publish:1", "publish:3", "wake:3", "restore:41"])
      XCTAssertEqual(publications, [
        RwOwnerState(
          thread: 1, context: 101, basePrecedence: 4,
          inheritedContext: 101, inheritedPrecedence: 4),
        RwOwnerState(
          thread: 3, context: 303, basePrecedence: 5,
          inheritedContext: 303, inheritedPrecedence: 5),
      ])

      events.removeAll()
      var owners: [UInt64] = []
      lock.forEachOwnerInterrupts(
        { owner in
          events.append("owner:\(owner.thread)")
          owners.append(owner.thread)
        },
        mask: {
          events.append("mask")
          return 42
        },
        restore: { token in events.append("restore:\(token)") })
      XCTAssertEqual(owners, [1, 3])
      XCTAssertEqual(events, ["mask", "owner:1", "owner:3", "restore:42"])

      XCTAssertEqual(
        lock.ownerStateInterrupts(
          thread: 3,
          mask: {
            events.append("mask3")
            return 43
          },
          restore: { token in events.append("restore3:\(token)") })?.thread,
        3)
      XCTAssertEqual(events.suffix(2), ["mask3", "restore3:43"])
      XCTAssertEqual(lock.unlockRead(thread: 1), .unlocked)
      XCTAssertEqual(lock.unlockRead(thread: 3), .unlocked)
    }
  }

  /// A sequence-lock writer's body and both sequence publications are inside
  /// the masked writer-gate section; readers remain lock-free.
  func testSeqLockInterruptWriteKeepsBodyInsideMaskAndRestoresExactToken() throws {
    let lock = KernelSeqLock()
    var events: [String] = []
    var protected = 0
    lock.withWriteInterrupts(
      mask: {
        events.append("mask")
        return 51
      },
      restore: { token in events.append("restore:\(token)") }
    ) {
      events.append("body")
      protected = 17
    }
    XCTAssertEqual(events, ["mask", "body", "restore:51"])
    XCTAssertEqual(lock.read { protected }, 17)

    events.removeAll()
    let ticket = lock.writeBeginInterrupts(mask: {
      events.append("mask")
      return 52
    })
    XCTAssertNil(lock.readBegin())
    lock.writeEndInterrupts(ticket, restore: { token in events.append("restore:\(token)") })
    XCTAssertEqual(events, ["mask", "restore:52"])
    XCTAssertNotNil(lock.readBegin())
  }
}
