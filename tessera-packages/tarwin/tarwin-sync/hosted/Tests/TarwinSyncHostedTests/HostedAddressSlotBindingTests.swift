import Dispatch
import Foundation
import Synchronization
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private final class HostedAddressResultBox<Value>: @unchecked Sendable {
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

private final class HostedAddressAsyncResult<Value>: @unchecked Sendable {
  let box = HostedAddressResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runHostedAddressAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> HostedAddressAsyncResult<Value> {
  let result = HostedAddressAsyncResult<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func finishHostedAddress<Value>(
  _ result: HostedAddressAsyncResult<Value>,
  file: StaticString = #filePath,
  line: UInt = #line
) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish", file: file, line: line)
    return nil
  }
  return result.box.load()
}

private func waitForHostedAddressCondition(
  _ condition: () -> Bool,
  nanoseconds: UInt64 = 1_000_000_000
) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

/// Run one short-lived host thread. TLS teardown is adjacent to rather than
/// simultaneous with body completion, so destructor-sensitive assertions poll
/// after this helper returns.
private func runHostedAddressThread<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> Value? {
  let box = HostedAddressResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
  let thread = Thread {
    box.store(body())
    done.signal()
  }
  thread.start()
  guard done.wait(timeout: .now() + 2) == .success else { return nil }
  return box.load()
}

private final class HostedAddressWord: @unchecked Sendable {
  let value = Atomic<UInt64>(0)
}

private struct HostedAddressScopedFailure: Error {}

final class HostedAddressSlotBindingTests: XCTestCase {
  /// Sleeper slots are fixed execution-context storage. The hosted owner
  /// machine-checks one live owner per slot and one slot per live host thread,
  /// while unbound convenience operations return before touching the table.
  func testSleeperSlotBindingRejectsCollisionsAndUnboundOperations() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 2))
    var machine = HostedBlockingMachine()
    let key = WaitAddress(frame: 9, offset: 0)
    XCTAssertNil(
      owner.waitCurrentThreadBlocking(
        key: key, width: 4, expected: 0, machine: &machine,
        load: {
          XCTFail("unbound wait sampled the pinned word")
          return nil
        },
        now: { HostedBlockingMachine.monotonicNow() }))
    XCTAssertNil(
      owner.objectWaitCurrentThreadBlocking(
        key: key, objectMask: 1, machine: &machine,
        load: {
          XCTFail("unbound object wait sampled the signal word")
          return nil
        },
        now: { HostedBlockingMachine.monotonicNow() }))
    XCTAssertNil(
      owner.sleepCurrentThreadBlocking(
        deadline: .max, machine: &machine,
        now: { HostedBlockingMachine.monotonicNow() }))
    var unboundScopedBodyRuns = 0
    let unboundScopedWait: HostedBlockingScopedAddressWaitResult<Int> =
      owner.withWaitCurrentThreadBlocking(
        key: key, width: 4, expected: 0, machine: &machine,
        load: {
          XCTFail("unbound scoped wait sampled the pinned word")
          return nil
        },
        now: { HostedBlockingMachine.monotonicNow() }
      ) {
        unboundScopedBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundScopedWait else {
      return XCTFail("unbound scoped address wait did not answer unbound")
    }
    let unboundScopedObjectWait: HostedBlockingScopedObjectWaitResult<Int> =
      owner.withObjectWaitCurrentThreadBlocking(
        key: key, objectMask: 1, machine: &machine,
        load: {
          XCTFail("unbound scoped object wait sampled the signal word")
          return nil
        },
        now: { HostedBlockingMachine.monotonicNow() }
      ) { _ in
        unboundScopedBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundScopedObjectWait else {
      return XCTFail("unbound scoped object wait did not answer unbound")
    }
    let unboundScopedSleep: HostedBlockingScopedSleepResult<Int> =
      owner.withSleepCurrentThreadBlocking(
        deadline: .max, machine: &machine,
        now: { HostedBlockingMachine.monotonicNow() }
      ) {
        unboundScopedBodyRuns += 1
        return 1
      }
    guard case .unbound = consume unboundScopedSleep else {
      return XCTFail("unbound scoped private sleep did not answer unbound")
    }
    XCTAssertEqual(unboundScopedBodyRuns, 0)

    XCTAssertTrue(owner.bindCurrentThread(slot: 0))
    XCTAssertTrue(owner.bindCurrentThread(slot: 0))
    XCTAssertEqual(owner.currentBoundSlot(), 0)
    XCTAssertFalse(owner.bindCurrentThread(slot: 1))

    let probe = runHostedAddressAsync {
      let sameSlot = owner.bindCurrentThread(slot: 0)
      let otherSlot = owner.bindCurrentThread(slot: 1)
      return (
        sameSlot: sameSlot,
        otherSlot: otherSlot,
        unbound: otherSlot ? owner.unbindCurrentThread() : false
      )
    }
    let collision = finishHostedAddress(probe)
    XCTAssertEqual(collision?.sameSlot, false)
    XCTAssertEqual(collision?.otherSlot, true)
    XCTAssertEqual(collision?.unbound, true)
    XCTAssertTrue(owner.unbindCurrentThread())
    XCTAssertNil(owner.currentBoundSlot())
    XCTAssertTrue(owner.bindCurrentThread(slot: 1))
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// Automatic binding chooses the lowest free fixed slot, reports exhaustion
  /// exactly, and recycles a slot only after its owner explicitly unbinds.
  func testAutomaticSleeperSlotBindingIsLowestFreeAndRecyclesAfterUnbind() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    XCTAssertEqual(owner.bindCurrentThread(), 0)
    XCTAssertEqual(owner.bindCurrentThread(), 0)

    let probe = runHostedAddressAsync { owner.bindCurrentThread() ?? -1 }
    XCTAssertEqual(finishHostedAddress(probe), -1)

    XCTAssertTrue(owner.unbindCurrentThread())
    let recycled = runHostedAddressAsync {
      let slot = owner.bindCurrentThread() ?? -1
      return (slot: slot, unbound: slot >= 0 ? owner.unbindCurrentThread() : false)
    }
    let recycledResult = finishHostedAddress(recycled)
    XCTAssertEqual(recycledResult?.slot, 0)
    XCTAssertEqual(recycledResult?.unbound, true)
    XCTAssertEqual(owner.bindCurrentThread(), 0)
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// Host-thread exit is itself the end of slot ownership. POSIX numeric
  /// thread reuse cannot inherit fixed sleeper storage belonging to the dead
  /// execution context.
  func testThreadExitReleasesUnunboundSleeperSlot() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    let bound = runHostedAddressThread { owner.bindCurrentThread() ?? -1 }
    XCTAssertEqual(bound, 0)

    var recycled = false
    for _ in 0..<500 {
      if owner.bindCurrentThread() == 0 {
        recycled = true
        break
      }
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertTrue(recycled)
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// A live slot binding owns the hosted table as execution-context state.
  /// Dropping the creator reference cannot unpin bucket or sleeper storage
  /// beneath the bound thread; explicit unbind ends that ownership.
  func testLiveSleeperSlotBindingRetainsOwnerUntilUnbind() throws {
    var owner: HostedAddressQueue? = try XCTUnwrap(
      HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    weak let weakOwner = owner
    XCTAssertEqual(try XCTUnwrap(owner).bindCurrentThread(), 0)
    owner = nil

    let retained = try XCTUnwrap(weakOwner)
    XCTAssertEqual(retained.currentBoundSlot(), 0)
    XCTAssertTrue(retained.unbindCurrentThread())
  }

  /// The convenience depth is part of admission ownership: even a load closure
  /// running inside the table's atomic admission edge cannot unbind the slot
  /// whose storage the operation is using.
  func testAdmissionClosureCannotUnbindSleeperSlotInUse() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    var machine = HostedBlockingMachine()
    XCTAssertEqual(owner.bindCurrentThread(), 0)
    var unbindDuringAdmission: Bool?
    let end = owner.waitCurrentThreadBlocking(
      key: WaitAddress(frame: 9, offset: 0), width: 4, expected: 0,
      machine: &machine,
      load: {
        unbindDuringAdmission = owner.unbindCurrentThread()
        return 1
      },
      now: { HostedBlockingMachine.monotonicNow() })
    XCTAssertEqual(end, .badState)
    XCTAssertEqual(unbindDuringAdmission, false)
    XCTAssertTrue(owner.unbindCurrentThread())
  }

  /// The bound-slot physical wait composes real host-thread parking with the
  /// exact queue wake: the publisher's ready edge resumes the waiter and the
  /// waiter reports ownership of that admission rather than a stale sample.
  func testBoundPhysicalWaitUsesSleeperSlotAndRealHostedWake() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    let machine = HostedBlockingMachine()
    let word = HostedAddressWord()
    let key = WaitAddress(frame: 9, offset: 0)

    let waiter = runHostedAddressAsync { () -> BlockingAddressWaitEnd in
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(31))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      XCTAssertEqual(owner.bindCurrentThread(), 0)
      defer { XCTAssertTrue(owner.unbindCurrentThread()) }
      guard let end = owner.waitCurrentThreadBlocking(
        key: key, width: 4, expected: 0, machine: &machine,
        load: { word.value.load(ordering: .acquiring) },
        now: { HostedBlockingMachine.monotonicNow() })
      else {
        XCTFail("bound physical wait lost its sleeper slot")
        return .invalid
      }
      return end
    }

    XCTAssertTrue(waitForHostedAddressCondition { machine.isParked(thread: 31) })
    word.value.store(1, ordering: .releasing)
    var mainMachine = machine
    XCTAssertEqual(
      owner.queue.pointee.wakeBlocking(key, count: 1, machine: &mainMachine), 1)
    XCTAssertEqual(finishHostedAddress(waiter), .woken)
  }

  /// Object waits through the bound slot preserve the frozen publication
  /// word. Clearing the live object after publication cannot erase the exact
  /// signal snapshot returned to the woken host thread.
  func testBoundObjectWaitReturnsFrozenPublicationSnapshot() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    let machine = HostedBlockingMachine()
    let signals = HostedAddressWord()
    let key = WaitAddress(frame: 21, offset: 0)

    let waiter = runHostedAddressAsync { () -> BlockingObjectWaitEnd in
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(32))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      XCTAssertEqual(owner.bindCurrentThread(), 0)
      defer { XCTAssertTrue(owner.unbindCurrentThread()) }
      guard let end = owner.objectWaitCurrentThreadBlocking(
        key: key, objectMask: 0x8, machine: &machine,
        load: { signals.value.load(ordering: .acquiring) },
        now: { HostedBlockingMachine.monotonicNow() })
      else {
        XCTFail("bound object wait lost its sleeper slot")
        return .invalid
      }
      return end
    }

    XCTAssertTrue(waitForHostedAddressCondition { machine.isParked(thread: 32) })
    signals.value.store(0x8, ordering: .releasing)
    var mainMachine = machine
    XCTAssertEqual(
      owner.queue.pointee.wakeObjectBlocking(key, signals: 0x8, machine: &mainMachine), 1)
    signals.value.store(0, ordering: .releasing)
    XCTAssertEqual(finishHostedAddress(waiter), .signaled(0x8))
  }

  /// The scoped bound physical wait resolves exact hosted wake evidence
  /// before running its body. Slot ownership remains occupied for the whole
  /// observation scope: even the body cannot unbind the storage it is using,
  /// while the deferred unbind after the scope succeeds normally.
  func testBoundScopedPhysicalWaitRunsBodyAfterRealHostedWake() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    let machine = HostedBlockingMachine()
    let word = HostedAddressWord()
    let key = WaitAddress(frame: 31, offset: 0)

    let waiter = runHostedAddressAsync { () -> Int in
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(41))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      XCTAssertEqual(owner.bindCurrentThread(), 0)
      defer { XCTAssertTrue(owner.unbindCurrentThread()) }
      let result: HostedBlockingScopedAddressWaitResult<Int> =
        owner.withWaitCurrentThreadBlocking(
          key: key, width: 4, expected: 0, machine: &machine,
          load: { word.value.load(ordering: .acquiring) },
          now: { HostedBlockingMachine.monotonicNow() }
        ) {
          XCTAssertFalse(owner.unbindCurrentThread())
          return 52
        }
      guard case .woken(let value) = consume result else { return -1 }
      return value
    }

    XCTAssertTrue(waitForHostedAddressCondition { machine.isParked(thread: 41) })
    word.value.store(1, ordering: .releasing)
    var mainMachine = machine
    XCTAssertEqual(
      owner.queue.pointee.wakeBlocking(key, count: 1, machine: &mainMachine), 1)
    XCTAssertEqual(finishHostedAddress(waiter), 52)
  }

  /// The scoped bound object wait carries the real frozen publication word
  /// into its body. Clearing live object state after publication cannot
  /// change the evidence the consumer body or result observes.
  func testBoundScopedObjectWaitBodyReceivesRealFrozenSignals() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    let machine = HostedBlockingMachine()
    let signals = HostedAddressWord()
    let key = WaitAddress(frame: 32, offset: 0)

    let waiter = runHostedAddressAsync { () -> Int in
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(42))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      XCTAssertEqual(owner.bindCurrentThread(), 0)
      defer { XCTAssertTrue(owner.unbindCurrentThread()) }
      let result: HostedBlockingScopedObjectWaitResult<Int> =
        owner.withObjectWaitCurrentThreadBlocking(
          key: key, objectMask: 0x8, machine: &machine,
          load: { signals.value.load(ordering: .acquiring) },
          now: { HostedBlockingMachine.monotonicNow() }
        ) { frozen in
          XCTAssertEqual(frozen, 0x8)
          return Int(frozen) + 1
        }
      guard case .signaled(let value, signals: let snapshot) = consume result,
        snapshot == 0x8
      else { return -1 }
      return value
    }

    XCTAssertTrue(waitForHostedAddressCondition { machine.isParked(thread: 42) })
    signals.value.store(0x8, ordering: .releasing)
    var mainMachine = machine
    XCTAssertEqual(
      owner.queue.pointee.wakeObjectBlocking(key, signals: 0x8, machine: &mainMachine), 1)
    signals.value.store(0, ordering: .releasing)
    XCTAssertEqual(finishHostedAddress(waiter), 0x9)
  }

  /// A scoped interrupt-safe bound wait keeps primitive admission masked but
  /// restores the host interruption state before the consumer body runs. The
  /// immediately satisfied word needs no parking and therefore makes that
  /// interval directly observable.
  func testBoundScopedInterruptWaitRestoresMaskBeforeBody() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    var machine = HostedBlockingMachine()
    let key = WaitAddress(frame: 33, offset: 0)
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 88
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertTrue(machine.bindCurrentThread(43))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    XCTAssertEqual(owner.bindCurrentThread(), 0)
    defer { XCTAssertTrue(owner.unbindCurrentThread()) }
    let result: HostedBlockingScopedAddressWaitResult<Int> =
      owner.withWaitCurrentThreadBlockingInterrupts(
        key: key, width: 4, expected: 0, machine: &machine,
        mask: mask, restore: restore, load: { 1 },
        now: { HostedBlockingMachine.monotonicNow() }
      ) {
        events.append("body")
        return 7
      }
    guard case .woken(let value) = consume result else {
      return XCTFail("scoped interrupt wait lost immediate satisfaction")
    }
    XCTAssertEqual(value, 7)

    let objectResult: HostedBlockingScopedObjectWaitResult<Int> =
      owner.withObjectWaitCurrentThreadBlockingInterrupts(
        key: key, objectMask: 0x8, machine: &machine,
        mask: mask, restore: restore, load: { 0x8 },
        now: { HostedBlockingMachine.monotonicNow() }
      ) { frozen in
        events.append("objectBody")
        return Int(frozen)
      }
    guard case .signaled(let objectValue, signals: 0x8) = consume objectResult else {
      return XCTFail("scoped interrupt object wait lost immediate satisfaction")
    }
    XCTAssertEqual(objectValue, 8)
    XCTAssertEqual(
      events,
      ["mask", "restore:88", "body", "mask", "restore:88", "objectBody"])
  }

  /// Private sleep uses the same owned sleeper slot and resolves its monotonic
  /// deadline through the hosted machine without any address publication.
  func testBoundPrivateSleepTimesOutThroughHostedMachine() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    let machine = HostedBlockingMachine()

    let sleeper = runHostedAddressAsync { () -> BlockingSleepEnd in
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(33))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      XCTAssertEqual(owner.bindCurrentThread(), 0)
      defer { XCTAssertTrue(owner.unbindCurrentThread()) }
      let deadline = HostedBlockingMachine.monotonicNow() + 50_000_000
      guard let end = owner.sleepCurrentThreadBlocking(
        deadline: deadline, machine: &machine,
        now: { HostedBlockingMachine.monotonicNow() })
      else {
        XCTFail("bound private sleep lost its sleeper slot")
        return .invalid
      }
      return end
    }

    XCTAssertTrue(waitForHostedAddressCondition { machine.isParked(thread: 33) })
    XCTAssertEqual(finishHostedAddress(sleeper), .timeout)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// The scoped bound private sleep runs its body only after the hosted
  /// monotonic deadline wins and exact ticket retraction is complete. Slot
  /// ownership remains occupied for the body even though the sleep ticket is
  /// already finished, then becomes unbindable when the scope ends.
  func testBoundScopedPrivateSleepRunsBodyAfterRealDeadline() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    let machine = HostedBlockingMachine()

    let sleeper = runHostedAddressAsync { () -> Int in
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(44))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      XCTAssertEqual(owner.bindCurrentThread(), 0)
      defer { XCTAssertTrue(owner.unbindCurrentThread()) }
      let machineRead = machine
      let deadline = HostedBlockingMachine.monotonicNow() + 50_000_000
      let result: HostedBlockingScopedSleepResult<Int> =
        owner.withSleepCurrentThreadBlocking(
          deadline: deadline, machine: &machine,
          now: { HostedBlockingMachine.monotonicNow() }
        ) {
          XCTAssertEqual(machineRead.parkedThreadCount, 0)
          XCTAssertFalse(owner.unbindCurrentThread())
          return 53
        }
      guard case .elapsed(let value) = consume result else { return -1 }
      return value
    }

    XCTAssertTrue(waitForHostedAddressCondition { machine.isParked(thread: 44) })
    XCTAssertEqual(finishHostedAddress(sleeper), 53)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Scheduler cancellation is not elapsed time even when it is published by
  /// another host thread while the scoped sleep is parked. The body does not
  /// run, and the primitive cancellation still retracts the exact ticket.
  func testBoundScopedPrivateSleepCancellationRunsNoBody() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    let machine = HostedBlockingMachine()

    let sleeper = runHostedAddressAsync { () -> Int in
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(45))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      XCTAssertEqual(owner.bindCurrentThread(), 0)
      defer { XCTAssertTrue(owner.unbindCurrentThread()) }
      let result: HostedBlockingScopedSleepResult<Int> =
        owner.withSleepCurrentThreadBlocking(
          deadline: .max, machine: &machine,
          now: { HostedBlockingMachine.monotonicNow() }
        ) {
          return 77
        }
      guard case .cancelled = consume result else { return -1 }
      return 1
    }

    XCTAssertTrue(waitForHostedAddressCondition { machine.isParked(thread: 45) })
    machine.cancelPark(thread: 45)
    XCTAssertEqual(finishHostedAddress(sleeper), 1)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A throwing elapsed-time body escapes after exact ticket retraction.
  /// Ending the scoped slot use still makes the fixed sleeper storage
  /// unbindable; no synthetic sleeper is left behind to preserve the error.
  func testBoundScopedPrivateSleepThrowingBodyReleasesSlotUse() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    var machine = HostedBlockingMachine()
    XCTAssertTrue(machine.bindCurrentThread(46))
    defer { XCTAssertTrue(machine.unbindCurrentThread()) }
    XCTAssertEqual(owner.bindCurrentThread(), 0)
    var ownerUnbound = false
    defer {
      if !ownerUnbound { XCTAssertTrue(owner.unbindCurrentThread()) }
    }

    do {
      let result: HostedBlockingScopedSleepResult<Int> =
        try owner.withSleepCurrentThreadBlocking(
          deadline: HostedBlockingMachine.monotonicNow() + 1_000_000,
          machine: &machine,
          now: { HostedBlockingMachine.monotonicNow() }
        ) { () -> Int in
          throw HostedAddressScopedFailure()
        }
      _ = consume result
      XCTFail("throwing scoped private sleep returned normally")
    } catch {
      XCTAssertTrue(error is HostedAddressScopedFailure)
    }

    XCTAssertTrue(owner.unbindCurrentThread())
    ownerUnbound = true
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Interrupt-safe bound forms retain the primitive's exact mask intervals.
  /// Immediate admission results never enter the scheduler, yet each form
  /// still masks before the bucket edge and restores the exact token after it.
  func testBoundInterruptBlockingFormsPreserveAdmissionMaskIntervals() throws {
    let owner = try XCTUnwrap(HostedAddressQueue(bucketCount: 2, sleeperCount: 1))
    var machine = HostedBlockingMachine()
    let key = WaitAddress(frame: 25, offset: 0)
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertNil(
      owner.waitCurrentThreadBlockingInterrupts(
        key: key, width: 4, expected: 0, machine: &machine,
        mask: mask, restore: restore,
        load: { 1 }, now: { HostedBlockingMachine.monotonicNow() }))
    XCTAssertEqual(events, [])
    XCTAssertEqual(owner.bindCurrentThread(), 0)

    XCTAssertEqual(
      owner.waitCurrentThreadBlockingInterrupts(
        key: key, width: 4, expected: 0, machine: &machine,
        mask: mask, restore: restore,
        load: { 1 }, now: { HostedBlockingMachine.monotonicNow() }),
      .badState)
    XCTAssertEqual(
      owner.objectWaitCurrentThreadBlockingInterrupts(
        key: key, objectMask: 0x8, machine: &machine,
        mask: mask, restore: restore,
        load: { 0x8 }, now: { HostedBlockingMachine.monotonicNow() }),
      .signaled(0x8))
    XCTAssertEqual(
      owner.sleepCurrentThreadBlockingInterrupts(
        deadline: 0, machine: &machine,
        mask: mask, restore: restore,
        now: { 1 }),
      .timeout)

    let scopedSleep: HostedBlockingScopedSleepResult<Int> =
      owner.withSleepCurrentThreadBlockingInterrupts(
        deadline: 0, machine: &machine,
        mask: mask, restore: restore,
        now: { 1 }
      ) {
        events.append("sleepBody")
        return 6
      }
    guard case .elapsed(let scopedSleepValue) = consume scopedSleep else {
      return XCTFail("scoped interrupt private sleep lost immediate expiry")
    }
    XCTAssertEqual(scopedSleepValue, 6)

    XCTAssertEqual(events, [
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91", "sleepBody",
    ])
    XCTAssertTrue(owner.unbindCurrentThread())
  }
}
