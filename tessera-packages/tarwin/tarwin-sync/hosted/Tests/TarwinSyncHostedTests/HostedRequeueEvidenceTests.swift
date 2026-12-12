import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private final class RequeueResultBox<Value>: @unchecked Sendable {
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

private final class RequeueAsyncResult<Value>: @unchecked Sendable {
  let box = RequeueResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runRequeueAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> RequeueAsyncResult<Value> {
  let result = RequeueAsyncResult<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func waitForRequeueCondition(
  _ condition: () -> Bool, nanoseconds: UInt64 = 1_000_000_000
) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

private func finishRequeue<Value>(
  _ result: RequeueAsyncResult<Value>, file: StaticString = #filePath, line: UInt = #line
) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish", file: file, line: line)
    return nil
  }
  return result.box.load()
}

/// Park one physical-address waiter on its own host thread. The closure form
/// keeps admission, parking and unbinding inside the exact binding lifecycle
/// the machine requires.
private func parkAddressWaiter(
  _ fixture: HostedAddressQueue,
  machine: HostedBlockingMachine,
  thread: UInt64,
  slot: Int,
  key: WaitAddress,
  width: UInt32,
  expected: UInt64,
  owner: UInt64 = 0
) -> RequeueAsyncResult<BlockingAddressWaitEnd> {
  runRequeueAsync {
    var machine = machine
    XCTAssertTrue(machine.bindCurrentThread(thread))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    return fixture.queue.pointee.waitBlocking(
      slot: slot, key: key, width: width, expected: expected, owner: owner,
      machine: &machine,
      load: { expected }, now: { HostedBlockingMachine.monotonicNow() })
  }
}

private func moveEvents(
  of machine: HostedBlockingMachine
) -> [(ticket: SleepTicket, from: WaitAddress, to: WaitAddress, oldOwner: UInt64, newOwner: UInt64)] {
  machine.events().compactMap { event in
    if case .addressChange(.move(let ticket, from: let from, to: let to, oldOwner: let old, newOwner: let new)) = event {
      return (ticket, from, to, old, new)
    }
    return nil
  }
}

private func readyEvents(
  of machine: HostedBlockingMachine
) -> [(ticket: SleepTicket, from: WaitAddress, owner: UInt64, reason: WaitEnd)] {
  machine.events().compactMap { event in
    if case .addressChange(.ready(let ticket, from: let from, owner: let owner, reason: let reason)) = event {
      return (ticket, from, owner, reason)
    }
    return nil
  }
}

final class HostedRequeueEvidenceTests: XCTestCase {
  /// A 64-bit waiter inside the exact FIFO move selection constrains the
  /// target to natural 64-bit alignment. A target that satisfies only the
  /// 32-bit rule fails the complete requeue before any wake or move: the
  /// operation is atomic, so neither the leading woken selection nor any
  /// move is performed and both waiters remain exactly parked at the source.
  func testRequeueWidthViolationInsideMoveSelectionIsAtomic() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 60, offset: 0)
    // Offset 4 is naturally aligned for a 32-bit word but not for a 64-bit
    // word, so it is a valid requeue key that cannot host a wide waiter.
    let narrowTarget = WaitAddress(frame: 61, offset: 4)

    let first = parkAddressWaiter(
      fixture, machine: machine, thread: 51, slot: 0, key: source, width: 4, expected: 1)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 51) })
    let second = parkAddressWaiter(
      fixture, machine: machine, thread: 52, slot: 1, key: source, width: 8, expected: 1)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 52) })

    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 1, to: narrowTarget, move: 1, machine: &publisher)
    XCTAssertNil(counts)
    // Atomic failure: nobody was woken, nobody was moved, and the exact FIFO
    // population still occupies the source bucket.
    XCTAssertTrue(machine.isParked(thread: 51))
    XCTAssertTrue(machine.isParked(thread: 52))
    XCTAssertTrue(moveEvents(of: machine).isEmpty)
    XCTAssertTrue(readyEvents(of: machine).isEmpty)

    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(source, count: 2, machine: &publisher), 2)
    XCTAssertEqual(finishRequeue(first), .woken)
    XCTAssertEqual(finishRequeue(second), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    // FIFO order is exact even for the cleanup wake: the 32-bit waiter armed
    // first is woken before the wide waiter behind it.
    let readies = readyEvents(of: machine)
    XCTAssertEqual(readies.count, 2)
    XCTAssertEqual(readies.map { $0.ticket.slot }, [0, 1])
  }

  /// Width constrains only the move selection. A 64-bit waiter consumed by
  /// the wake count imposes no target constraint at all, so a requeue whose
  /// leading wide waiter is woken may still move a later 32-bit waiter to a
  /// merely 32-bit-aligned target. The wake edge is published before the move
  /// edge inside one execution.
  func testRequeueWideWaiterInsideWakeSelectionDoesNotConstrainTarget() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 62, offset: 0)
    let narrowTarget = WaitAddress(frame: 63, offset: 4)

    let wide = parkAddressWaiter(
      fixture, machine: machine, thread: 53, slot: 0, key: source, width: 8, expected: 3)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 53) })
    let narrow = parkAddressWaiter(
      fixture, machine: machine, thread: 54, slot: 1, key: source, width: 4, expected: 3)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 54) })

    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 1, to: narrowTarget, move: 1, machine: &publisher)
    XCTAssertEqual(counts?.woken, 1)
    XCTAssertEqual(counts?.moved, 1)
    XCTAssertEqual(finishRequeue(wide), .woken)
    XCTAssertTrue(machine.isParked(thread: 54))

    // The exact edge order inside one requeue is every wake before any move.
    let events = machine.events()
    let readyIndex = events.firstIndex { event in
      if case .addressChange(.ready(_, from: source, owner: 0, reason: .woken)) = event {
        return true
      }
      return false
    }
    let moveIndex = events.firstIndex { event in
      if case .addressChange(.move(_, from: source, to: narrowTarget, oldOwner: 0, newOwner: 0)) = event {
        return true
      }
      return false
    }
    XCTAssertNotNil(readyIndex)
    XCTAssertNotNil(moveIndex)
    if let readyIndex, let moveIndex {
      XCTAssertLessThan(readyIndex, moveIndex)
    }

    XCTAssertEqual(
      fixture.queue.pointee.wakeBlocking(narrowTarget, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(narrow), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Waiters beyond the move count are outside the exact FIFO selection and
  /// never constrain the target. A wide waiter parked behind the selection
  /// boundary does not fail a requeue that cannot move it, and it remains
  /// exactly parked at the source afterwards.
  func testRequeueWideWaiterBeyondMoveCountDoesNotConstrainTarget() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 64, offset: 0)
    let narrowTarget = WaitAddress(frame: 65, offset: 4)

    let moved = parkAddressWaiter(
      fixture, machine: machine, thread: 55, slot: 0, key: source, width: 4, expected: 7)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 55) })
    let wide = parkAddressWaiter(
      fixture, machine: machine, thread: 56, slot: 1, key: source, width: 8, expected: 7)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 56) })

    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 0, to: narrowTarget, move: 1, machine: &publisher)
    XCTAssertEqual(counts?.woken, 0)
    XCTAssertEqual(counts?.moved, 1)
    // The wide waiter was outside the selection: it is still asleep on the
    // source key rather than woken, moved or failed.
    XCTAssertTrue(machine.isParked(thread: 56))
    XCTAssertEqual(moveEvents(of: machine).count, 1)

    // The moved waiter answers only the target key now; a source wake finds
    // exactly the wide waiter that never left.
    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(source, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(wide), .woken)
    XCTAssertTrue(machine.isParked(thread: 55))
    XCTAssertEqual(
      fixture.queue.pointee.wakeBlocking(narrowTarget, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(moved), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Object waits are a separate level-triggered key space even when their
  /// numeric key collides with a physical frame/offset pair. A physical
  /// requeue neither wakes nor moves them; only an object publication
  /// releases them, with the frozen signal word.
  func testRequeueNeverWakesOrMovesObjectWaiters() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 66, offset: 0)
    let target = WaitAddress(frame: 67, offset: 0)

    let objectWaiter = runRequeueAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(57))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.pointee.objectWaitBlocking(
        slot: 0, key: source, objectMask: 0x4, machine: &machine,
        load: { 0 }, now: { HostedBlockingMachine.monotonicNow() })
    }
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 57) })
    let physical = parkAddressWaiter(
      fixture, machine: machine, thread: 58, slot: 1, key: source, width: 4, expected: 9)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 58) })

    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 0, to: target, move: 1, machine: &publisher)
    XCTAssertEqual(counts?.woken, 0)
    XCTAssertEqual(counts?.moved, 1)
    // The object waiter shares scheduler storage but not the physical key
    // space: it is untouched by the move of its numerically colliding
    // neighbour and remains parked on the object wait.
    XCTAssertTrue(machine.isParked(thread: 57))

    // A physical wake of either key can never release it; only the object
    // publication can, and it carries the complete frozen signal word.
    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(source, count: 1, machine: &publisher), 0)
    XCTAssertEqual(
      fixture.queue.pointee.wakeObjectBlocking(source, signals: 0x1e, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(objectWaiter), .signaled(0x1e))
    XCTAssertEqual(
      fixture.queue.pointee.wakeBlocking(target, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(physical), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Moved waiters append behind the target bucket's existing FIFO rather
  /// than jumping ahead of older target waiters, and they preserve their own
  /// source FIFO order among themselves. Three single wakes therefore release
  /// target-existing, first-moved and second-moved waiters in exactly that
  /// order.
  func testRequeueAppendsBehindExistingTargetFifoInSourceOrder() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 68, offset: 0)
    let target = WaitAddress(frame: 69, offset: 0)

    let existing = parkAddressWaiter(
      fixture, machine: machine, thread: 59, slot: 0, key: target, width: 4, expected: 2)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 59) })
    let firstMoved = parkAddressWaiter(
      fixture, machine: machine, thread: 60, slot: 1, key: source, width: 4, expected: 2)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 60) })
    let secondMoved = parkAddressWaiter(
      fixture, machine: machine, thread: 61, slot: 2, key: source, width: 4, expected: 2)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 61) })

    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 0, to: target, move: 2, machine: &publisher)
    XCTAssertEqual(counts?.woken, 0)
    XCTAssertEqual(counts?.moved, 2)
    // The move edges themselves publish in source FIFO order.
    XCTAssertEqual(moveEvents(of: machine).map { $0.ticket.slot }, [1, 2])

    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(target, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(existing), .woken)
    XCTAssertTrue(machine.isParked(thread: 60))
    XCTAssertTrue(machine.isParked(thread: 61))

    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(target, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(firstMoved), .woken)
    XCTAssertTrue(machine.isParked(thread: 61))

    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(target, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(secondMoved), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// The requeue donation edge is read once with both bucket gates held and
  /// applied to every moved 32-bit waiter, while a moved 64-bit waiter never
  /// manufactures a donation because the PI owner encoding exists only in
  /// 32-bit wait words. Exact move evidence carries each waiter's old and new
  /// owner in source FIFO order.
  func testRequeueDonationSamplingIsLazySingleAndWidthExact() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 70, offset: 0)
    let target = WaitAddress(frame: 71, offset: 0)

    // Owner 5 in the low 31 bits of the PI wait word. Both 32-bit waiters
    // carry it as their donation edge into the source queue.
    let first = parkAddressWaiter(
      fixture, machine: machine, thread: 62, slot: 0, key: source, width: 4,
      expected: 5, owner: 5)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 62) })
    let second = parkAddressWaiter(
      fixture, machine: machine, thread: 63, slot: 1, key: source, width: 4,
      expected: 5, owner: 5)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 63) })
    let wide = parkAddressWaiter(
      fixture, machine: machine, thread: 64, slot: 2, key: source, width: 8, expected: 5)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 64) })

    var samples = 0
    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 0, to: target, move: 3, machine: &publisher,
      newOwner: {
        samples += 1
        return 77
      })
    XCTAssertEqual(counts?.woken, 0)
    XCTAssertEqual(counts?.moved, 3)
    // Two 32-bit waiters moved, but the target word is read exactly once for
    // the whole execution rather than once per waiter.
    XCTAssertEqual(samples, 1)

    let moves = moveEvents(of: machine)
    XCTAssertEqual(moves.count, 3)
    XCTAssertEqual(moves.map { $0.ticket.slot }, [0, 1, 2])
    XCTAssertEqual(moves.map { $0.oldOwner }, [5, 5, 0])
    XCTAssertEqual(moves.map { $0.newOwner }, [77, 77, 0])

    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(target, count: 3, machine: &publisher), 3)
    XCTAssertEqual(finishRequeue(first), .woken)
    XCTAssertEqual(finishRequeue(second), .woken)
    XCTAssertEqual(finishRequeue(wide), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A requeue with no waiters selected to move never samples the target
  /// owner word at all: the read is lazy rather than speculative, so a
  /// requeue that only wakes cannot fault or publish donation evidence for a
  /// target nobody joins.
  func testRequeueWithoutMovesNeverSamplesTargetOwner() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 72, offset: 0)
    let target = WaitAddress(frame: 73, offset: 0)

    let waiter = parkAddressWaiter(
      fixture, machine: machine, thread: 65, slot: 0, key: source, width: 4,
      expected: 5, owner: 5)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 65) })

    var samples = 0
    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 1, to: target, move: 0, machine: &publisher,
      newOwner: {
        samples += 1
        return 88
      })
    XCTAssertEqual(counts?.woken, 1)
    XCTAssertEqual(counts?.moved, 0)
    XCTAssertEqual(samples, 0)
    XCTAssertEqual(finishRequeue(waiter), .woken)
    XCTAssertTrue(moveEvents(of: machine).isEmpty)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A requeue whose source and target name the same key is invalid rather
  /// than a degenerate move, and a key that fails even the 32-bit validation
  /// is invalid in either position. Neither shape disturbs a parked waiter.
  func testRequeueRejectsSameKeyAndInvalidKeys() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 74, offset: 0)
    // Offset 2 is not naturally aligned even for a 32-bit wait word.
    let misaligned = WaitAddress(frame: 75, offset: 2)

    let waiter = parkAddressWaiter(
      fixture, machine: machine, thread: 66, slot: 0, key: source, width: 4, expected: 4)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 66) })

    var publisher = machine
    XCTAssertNil(
      fixture.queue.pointee.requeueBlocking(
        from: source, wake: 0, to: source, move: 1, machine: &publisher))
    XCTAssertNil(
      fixture.queue.pointee.requeueBlocking(
        from: misaligned, wake: 0, to: source, move: 1, machine: &publisher))
    XCTAssertNil(
      fixture.queue.pointee.requeueBlocking(
        from: source, wake: 0, to: misaligned, move: 1, machine: &publisher))
    XCTAssertTrue(machine.isParked(thread: 66))
    XCTAssertTrue(moveEvents(of: machine).isEmpty)

    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(source, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(waiter), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Cancellation of a moved waiter is exact against the target bucket: the
  /// ticket carries no bucket of its own, so the finish path follows the
  /// sleeper's current bucket word published by the move. A cancellation
  /// after the move retracts the live ticket on the target queue and a later
  /// target wake finds nobody.
  func testRequeueMovedWaiterCancelsAgainstTargetBucket() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 78, offset: 0)
    let target = WaitAddress(frame: 79, offset: 0)

    let waiter = parkAddressWaiter(
      fixture, machine: machine, thread: 68, slot: 0, key: source, width: 4, expected: 8)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 68) })

    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 0, to: target, move: 1, machine: &publisher)
    XCTAssertEqual(counts?.moved, 1)
    XCTAssertTrue(machine.isParked(thread: 68))

    machine.cancelPark(thread: 68)
    XCTAssertEqual(finishRequeue(waiter), .cancelled)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    // Cancellation removed the exact ticket from the target queue, so neither
    // key holds a sleeper any more.
    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(target, count: 1, machine: &publisher), 0)
    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(source, count: 1, machine: &publisher), 0)
    XCTAssertTrue(
      readyEvents(of: machine).contains { $0.from == target && $0.reason == .cancelled })
  }

  /// The interrupt-safe requeue covers the ordered acquisition of both bucket
  /// gates, the width preflight and every publication inside one mask: the
  /// exact token is taken once and restored once per execution rather than
  /// once per bucket, so no intermediate window can re-enter either bucket
  /// while the opposing gate remains held. The move it performs is exactly
  /// the unmasked operation's.
  func testRequeueInterruptsFormMasksBothBucketsAsOneEdge() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 80, offset: 0)
    let target = WaitAddress(frame: 81, offset: 0)

    let waiter = parkAddressWaiter(
      fixture, machine: machine, thread: 69, slot: 0, key: source, width: 4, expected: 3)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 69) })

    var masks = 0
    var restores = 0
    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlockingInterrupts(
      from: source, wake: 0, to: target, move: 1, machine: &publisher,
      mask: {
        masks += 1
        return UInt64(masks)
      },
      restore: { _ in restores += 1 })
    XCTAssertEqual(counts?.woken, 0)
    XCTAssertEqual(counts?.moved, 1)
    XCTAssertEqual(masks, 1)
    XCTAssertEqual(restores, 1)
    XCTAssertTrue(machine.isParked(thread: 69))

    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(target, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(waiter), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A requeue that selects nobody is an exact successful no-op: its counts
  /// are zero rather than a failure, and the parked population is unchanged.
  func testRequeueEmptySelectionIsSuccessfulNoOp() throws {
    let fixture = try XCTUnwrap(HostedAddressQueue())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 76, offset: 0)
    let target = WaitAddress(frame: 77, offset: 0)

    let waiter = parkAddressWaiter(
      fixture, machine: machine, thread: 67, slot: 0, key: source, width: 4, expected: 6)
    XCTAssertTrue(waitForRequeueCondition { machine.isParked(thread: 67) })

    var publisher = machine
    let counts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 0, to: target, move: 0, machine: &publisher)
    XCTAssertEqual(counts?.woken, 0)
    XCTAssertEqual(counts?.moved, 0)
    XCTAssertTrue(machine.isParked(thread: 67))
    XCTAssertTrue(moveEvents(of: machine).isEmpty)
    XCTAssertTrue(readyEvents(of: machine).isEmpty)

    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(source, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finishRequeue(waiter), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }
}
