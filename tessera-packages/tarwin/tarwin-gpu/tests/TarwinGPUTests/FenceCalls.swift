import Foundation
import Synchronization
import TarwinABI
import TarwinGPU
import TarwinObject
import TarwinSyscall
import XCTest

// The fence system calls against the real handle table and the real pool,
// with threads of the host standing in for kernel threads: a waiter really
// sleeps in `park` until the pool names it ready.

final class FenceWorld: @unchecked Sendable {
  let koids = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
  var fences: KernelFences!
  let wake: [DispatchSemaphore]
  let lock = NSLock()
  var donations: [UInt32] = []
  var blocks = 0
  var parks = 0
  /// Every fence-signal trace event the pool reported: (koid, value).
  var signals: [(koid: UInt64, value: UInt64)] = []
  var destroyed = 0
  var foreign: [UnsafePointer<ObjectHeader>] = []
  var keepDestroyed = false
  /// Stands in for the scheduler running someone else while a waiter sleeps.
  var whileParked: (() -> Void)? = nil
  private var buffers: [UnsafeMutableRawPointer] = []

  private func buffer<T: ~Copyable>(_ count: Int) -> UnsafeMutableBufferPointer<T> {
    let b = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    buffers.append(UnsafeMutableRawPointer(b.baseAddress!))
    return b
  }

  init(fences count: Int, waiters: Int, threads: Int, owners: Int = 2) {
    koids.initialize(to: KoidSource())
    wake = (0..<threads).map { _ in DispatchSemaphore(value: 0) }
    var index = 2
    while index < waiters * 2 { index *= 2 }
    var sleepIndex = 2
    while sleepIndex < threads * 2 { sleepIndex *= 2 }
    let state = UnsafeMutablePointer<FencePoolState>.allocate(capacity: 1)
    buffers.append(UnsafeMutableRawPointer(state))
    fences = KernelFences(
      koids: koids,
      storage: FencePoolStorage(
        state: state, slots: buffer(count), headers: buffer(count),
        waiters: buffer(count * waiters), priorities: buffer(count * waiters),
        waiterIndex: buffer(count * index), owners: buffer(owners), sleeps: buffer(threads),
        sleepIndex: buffer(sleepIndex)))
  }
  deinit {
    for b in buffers { b.deallocate() }
    koids.deallocate()
  }

  func machine(thread: Int, priority: UInt32 = 0) -> Machine {
    Machine(world: self, threadSlot: thread, waitPriority: priority)
  }

  struct Machine: FenceMachine {
    let world: FenceWorld
    let threadSlot: Int
    let waitPriority: UInt32
    func critical<R>(_ body: () -> R) -> R { body() }
    func withHandleEpoch<R: ~Copyable>(_ body: () -> R) -> R { body() }
    func blocked(thread slot: Int) { world.lock.withLock { world.blocks += 1 } }
    func ready(thread slot: Int) { world.wake[slot].signal() }
    func donate(fence koid: UInt64, index: Int, priority: UInt32) {
      world.lock.withLock { world.donations.append(priority) }
    }
    func signaled(fence koid: UInt64, value: UInt64) {
      world.lock.withLock { world.signals.append((koid, value)) }
    }
    func park(thread slot: Int) {
      world.lock.withLock { world.parks += 1 }
      world.whileParked?()
      world.wake[slot].wait()
    }
    func retire(_ header: UnsafePointer<ObjectHeader>) {
      if world.fences.destroyed(header, machine: self) {
        world.lock.withLock { world.destroyed += 1 }
        if !world.keepDestroyed { XCTAssertTrue(world.fences.recycle(header, machine: self)) }
      } else {
        world.lock.withLock { world.foreign.append(header) }
      }
    }
  }
}

final class FenceProcess {
  let cells: UnsafeMutableBufferPointer<HandleCell>
  var table: HandleTable
  init(handles: Int, salt: UInt8) {
    cells = .allocate(capacity: handles)
    table = HandleTable(storage: cells, salt: salt)!
  }
  deinit {
    cells.deinitialize()
    cells.deallocate()
  }
  func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    guard case .installed(let name) = table.install(header, rights: rights) else {
      XCTFail("install failed")
      return 0
    }
    return name
  }
  func call(
    _ world: FenceWorld, _ number: UInt64, _ name: UInt64, _ value: UInt64, thread: Int = 0,
    priority: UInt32 = 0
  ) -> CallResult {
    var calls = FenceCalls(
      KernelFenceContext(
        fences: world.fences, table: table.reader,
        machine: world.machine(thread: thread, priority: priority)))
    guard calls.argumentCount(for: number) == 2 else { return CallResult(status: .max) }
    return [name, value].withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }
}

private let waitCall = TarwinCall.fenceWait, signalCall = TarwinCall.fenceSignal
private let driverRights = TarwinRights.signal | TarwinRights.wait | TarwinRights.duplicate
  | TarwinRights.transfer

final class FenceCallTests: XCTestCase {
  private func word() -> UnsafeMutablePointer<Atomic<UInt64>> {
    nonisolated(unsafe) let w = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1)
    w.initialize(to: Atomic(0))
    addTeardownBlock { w.deallocate() }
    return w
  }

  /// Start a wait on its own thread; the returned closure joins it.
  private func sleeper(
    _ world: FenceWorld, _ process: FenceProcess, _ name: UInt64, _ value: UInt64, thread: Int,
    priority: UInt32 = 0
  ) -> () -> CallResult {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result = CallResult(status: .max)
    nonisolated(unsafe) let process = process
    let t = Thread {
      result = process.call(world, waitCall, name, value, thread: thread, priority: priority)
      done.signal()
    }
    let before = world.lock.withLock { world.parks }
    t.start()
    // The thread has left the fence's lock and is asleep in the scheduler.
    while world.lock.withLock({ world.parks }) == before { usleep(200) }
    return {
      done.wait()
      return result
    }
  }

  func testAWaiterSleepsUntilTheDriverSignalsItsValue() {
    let world = FenceWorld(fences: 4, waiters: 4, threads: 4)
    let m = world.machine(thread: 0)
    let output = word()
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    guard
      let header = world.fences.create(
        owner: 0, job: 2, rights: driverRights, word: output, initialValue: 3, machine: m)
    else { return XCTFail("no fence") }
    let driver = FenceProcess(handles: 4, salt: 1), client = FenceProcess(handles: 4, salt: 2)
    let signal = driver.install(header, rights: driverRights)
    let waitOnly = client.install(header, rights: TarwinRights.wait)
    XCTAssertEqual(header.pointee.release(), .stillLive)
    XCTAssertEqual(output.pointee.load(ordering: .acquiring), 3)

    // A value already reached does not sleep; a client cannot signal.
    XCTAssertEqual(client.call(world, waitCall, waitOnly, 3).status, 0)
    XCTAssertEqual(world.blocks, 0)
    XCTAssertEqual(client.call(world, signalCall, waitOnly, 9).code, 4)
    XCTAssertEqual(output.pointee.load(ordering: .acquiring), 3)

    let late = sleeper(world, client, waitOnly, 9, thread: 1, priority: 4)
    let early = sleeper(world, client, waitOnly, 5, thread: 2, priority: 7)
    XCTAssertEqual(world.lock.withLock { world.donations.last }, 7)

    XCTAssertEqual(driver.call(world, signalCall, signal, 5).status, 0)
    XCTAssertEqual(early().status, 0)
    XCTAssertTrue(world.fences.sleeping(thread: 1))
    XCTAssertEqual(output.pointee.load(ordering: .acquiring), 5)
    XCTAssertEqual(world.lock.withLock { world.donations.last }, 4)

    // The timeline never goes back.
    XCTAssertEqual(driver.call(world, signalCall, signal, 4).code, 1)
    XCTAssertEqual(driver.call(world, signalCall, signal, 9).status, 0)
    XCTAssertEqual(late().status, 0)
    XCTAssertEqual(world.lock.withLock { world.donations.last }, 0)

    // Section 28.2: the two signals that advanced the timeline are the
    // trace's fence signals, each with the fence and its value; the waits,
    // the refused signal and the one behind the timeline are not.
    let events = world.lock.withLock { world.signals }
    XCTAssertEqual(events.map(\.value), [5, 9])
    XCTAssertEqual(events.map(\.koid), [header.pointee.koid, header.pointee.koid])

    XCTAssertTrue(client.table.close(waitOnly, retire: { m.retire($0) }))
    XCTAssertEqual(world.destroyed, 0)
    XCTAssertTrue(driver.table.close(signal, retire: { m.retire($0) }))
    XCTAssertEqual(world.destroyed, 1)
    XCTAssertEqual(world.fences.count, 0)
  }

  func testTheCallsRefuseWhatIsNotAFenceOfThePool() {
    let world = FenceWorld(fences: 2, waiters: 2, threads: 2)
    let m = world.machine(thread: 0)
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    let process = FenceProcess(handles: 8, salt: 3)
    let presence = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    presence.initialize(
      to: ObjectHeader(
        source: world.koids.pointee, ownerJob: 2, kind: TarwinKind.presence,
        maximumRights: TarwinRights.wait)!)
    // A fence object that lives outside the pool.
    let stray = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    stray.initialize(
      to: ObjectHeader(
        source: world.koids.pointee, ownerJob: 2, kind: TarwinKind.fence,
        maximumRights: driverRights)!)
    defer {
      presence.deallocate()
      stray.deallocate()
    }
    let notFence = process.install(presence, rights: TarwinRights.wait)
    let outside = process.install(stray, rights: driverRights)
    XCTAssertEqual(process.call(world, waitCall, 0, 1).code, 2)
    XCTAssertEqual(process.call(world, waitCall, 0x7777, 1).code, 2)
    XCTAssertEqual(process.call(world, waitCall, notFence, 1).code, 3)
    XCTAssertEqual(process.call(world, signalCall, outside, 1).code, 2)
    XCTAssertEqual(process.call(world, waitCall, outside, 1).subsystem, 5)
    XCTAssertEqual(world.blocks, 0)
    XCTAssertTrue(world.signals.isEmpty)

    var calls = FenceCalls(
      KernelFenceContext(fences: world.fences, table: process.table.reader, machine: m))
    XCTAssertNil(calls.argumentCount(for: TarwinCall.interruptComplete))
    XCTAssertNotEqual(
      [outside, 1].withUnsafeBufferPointer {
        calls.invoke(number: TarwinCall.interruptComplete, words: $0)
      }.status, 0)
    XCTAssertNotEqual(
      [outside].withUnsafeBufferPointer { calls.invoke(number: waitCall, words: $0) }.status, 0)
    process.table.drain { _ in }
  }

  func testCancellationEndsOnlyThatThreadsWait() {
    let world = FenceWorld(fences: 2, waiters: 4, threads: 4)
    let m = world.machine(thread: 0)
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    let header = world.fences.create(
      owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m)!
    let process = FenceProcess(handles: 4, salt: 4)
    let name = process.install(header, rights: driverRights)
    XCTAssertEqual(header.pointee.release(), .stillLive)

    XCTAssertFalse(world.fences.cancel(thread: 1, machine: m))
    let cancelled = sleeper(world, process, name, 8, thread: 1, priority: 9)
    let kept = sleeper(world, process, name, 8, thread: 2, priority: 2)
    XCTAssertTrue(world.fences.cancel(thread: 1, machine: m))
    XCTAssertEqual(cancelled().code, 26)
    XCTAssertFalse(world.fences.cancel(thread: 1, machine: m))
    XCTAssertEqual(world.lock.withLock { world.donations.last }, 2)
    XCTAssertTrue(world.fences.sleeping(thread: 2))

    // The cancelled thread can wait again, and both wake on the signal.
    let again = sleeper(world, process, name, 6, thread: 1)
    XCTAssertEqual(process.call(world, signalCall, name, 8).status, 0)
    XCTAssertEqual(kept().status, 0)
    XCTAssertEqual(again().status, 0)
    XCTAssertFalse(world.fences.cancel(thread: 2, machine: m))
    process.table.drain { m.retire($0) }
    XCTAssertEqual(world.fences.count, 0)
  }

  func testAWaiterKeepsTheFenceAfterItsLastHandleCloses() {
    let world = FenceWorld(fences: 1, waiters: 2, threads: 2)
    let m = world.machine(thread: 0)
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    let header = world.fences.create(
      owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m)!
    let process = FenceProcess(handles: 4, salt: 5)
    let name = process.install(header, rights: driverRights)
    XCTAssertEqual(header.pointee.release(), .stillLive)
    let waiter = sleeper(world, process, name, 4, thread: 1)
    XCTAssertTrue(process.table.close(name, retire: { m.retire($0) }))
    XCTAssertEqual(world.destroyed, 0)
    XCTAssertEqual(process.call(world, signalCall, name, 4).code, 2)
    // The pool is full while the sleeping waiter holds its only fence.
    XCTAssertNil(
      world.fences.create(
        owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m))
    XCTAssertTrue(world.fences.cancel(thread: 1, machine: m))
    XCTAssertEqual(waiter().code, 26)
    XCTAssertEqual(world.destroyed, 1)
    // Its slot serves a new fence, which the old name does not reach.
    let second = world.fences.create(
      owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m)
    XCTAssertNotNil(second)
    XCTAssertEqual(process.call(world, waitCall, name, 0).code, 2)
    XCTAssertEqual(second?.pointee.release(), .destroy)
    m.retire(second!)
    XCTAssertEqual(world.fences.count, 0)
  }

  func testADestroyedFenceKeepsItsSlotUntilTheEpochDrains() {
    let world = FenceWorld(fences: 1, waiters: 2, threads: 1)
    world.keepDestroyed = true
    let m = world.machine(thread: 0)
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    let header = world.fences.create(
      owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m)!
    XCTAssertFalse(world.fences.recycle(header, machine: m))
    XCTAssertEqual(header.pointee.release(), .destroy)
    m.retire(header)
    XCTAssertFalse(world.fences.destroyed(header, machine: m))
    XCTAssertNil(
      world.fences.create(
        owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m))
    XCTAssertTrue(world.fences.recycle(header, machine: m))
    XCTAssertFalse(world.fences.recycle(header, machine: m))
    XCTAssertNotNil(
      world.fences.create(
        owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m))
  }

  func testRevokingTheDriversSlotWakesItsWaitersAndLeavesOtherSlotsAlone() {
    let world = FenceWorld(fences: 4, waiters: 2, threads: 4)
    let m = world.machine(thread: 0)
    XCTAssertFalse(world.fences.open(owner: 9, machine: m))
    XCTAssertNil(
      world.fences.create(
        owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m))
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    XCTAssertTrue(world.fences.open(owner: 1, machine: m))
    XCTAssertFalse(world.fences.open(owner: 1, machine: m))
    let process = FenceProcess(handles: 8, salt: 6)
    var names: [UInt64] = []
    for owner in [0, 0, 1] {
      let h = world.fences.create(
        owner: owner, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m)!
      names.append(process.install(h, rights: driverRights))
      XCTAssertEqual(h.pointee.release(), .stillLive)
    }
    let first = sleeper(world, process, names[0], 5, thread: 1, priority: 3)
    let second = sleeper(world, process, names[1], 5, thread: 2)
    let other = sleeper(world, process, names[2], 5, thread: 3)

    world.fences.disconnect(owner: 0, machine: m)
    XCTAssertEqual(first().code, 70)
    XCTAssertEqual(second().code, 70)
    XCTAssertTrue(world.fences.sleeping(thread: 3))
    XCTAssertEqual(process.call(world, waitCall, names[0], 1).code, 70)
    XCTAssertEqual(process.call(world, signalCall, names[1], 1).code, 70)
    XCTAssertNil(
      world.fences.create(
        owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m))
    world.fences.disconnect(owner: 0, machine: m)

    XCTAssertEqual(process.call(world, signalCall, names[2], 5).status, 0)
    XCTAssertEqual(other().status, 0)

    // The slot's next holder starts with no fences of the old one.
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    let fresh = world.fences.create(
      owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m)!
    let name = process.install(fresh, rights: driverRights)
    XCTAssertEqual(fresh.pointee.release(), .stillLive)
    XCTAssertEqual(process.call(world, signalCall, name, 2).status, 0)
    XCTAssertEqual(process.call(world, waitCall, names[0], 0).code, 70)
    process.table.drain { m.retire($0) }
    XCTAssertEqual(world.fences.count, 0)
    XCTAssertEqual(world.destroyed, 4)
  }

  func testAFullWaitQueueRefusesTheWaitWithoutSleeping() {
    let world = FenceWorld(fences: 1, waiters: 1, threads: 4)
    let m = world.machine(thread: 0)
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    let header = world.fences.create(
      owner: 0, job: 2, rights: driverRights, word: word(), initialValue: 0, machine: m)!
    let process = FenceProcess(handles: 4, salt: 7)
    let name = process.install(header, rights: driverRights)
    XCTAssertEqual(header.pointee.release(), .stillLive)
    let only = sleeper(world, process, name, 2, thread: 1)
    XCTAssertNotEqual(process.call(world, waitCall, name, 2, thread: 2).status, 0)
    XCTAssertFalse(world.fences.sleeping(thread: 2))
    XCTAssertEqual(process.call(world, signalCall, name, 2).status, 0)
    XCTAssertEqual(only().status, 0)
    process.table.drain { m.retire($0) }
  }

  func testSignalsAndWaitsFromManyThreadsLoseNoWake() {
    let threads = 8, rounds = 400
    let world = FenceWorld(fences: 2, waiters: threads, threads: threads + 1)
    let m = world.machine(thread: 0)
    XCTAssertTrue(world.fences.open(owner: 0, machine: m))
    nonisolated(unsafe) let output = word()
    let header = world.fences.create(
      owner: 0, job: 2, rights: driverRights, word: output, initialValue: 0, machine: m)!
    let process = FenceProcess(handles: 4, salt: 8)
    let name = process.install(header, rights: driverRights)
    XCTAssertEqual(header.pointee.release(), .stillLive)
    let failures = Atomic<Int>(0)
    let group = DispatchGroup()
    nonisolated(unsafe) let shared = process
    for t in 1...threads {
      group.enter()
      Thread {
        for round in 1...rounds {
          let r = shared.call(world, waitCall, name, UInt64(round), thread: t)
          if r.status != 0 || output.pointee.load(ordering: .acquiring) < UInt64(round) {
            failures.add(1, ordering: .relaxed)
          }
        }
        group.leave()
      }.start()
    }
    for round in 1...rounds {
      if round % 3 == 0 { usleep(50) }
      XCTAssertEqual(process.call(world, signalCall, name, UInt64(round)).status, 0)
    }
    XCTAssertEqual(group.wait(timeout: .now() + 60), .success)
    XCTAssertEqual(failures.load(ordering: .relaxed), 0)
    process.table.drain { m.retire($0) }
    XCTAssertEqual(world.fences.count, 0)
  }
}
