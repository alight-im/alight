import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

typealias Context = KernelCallContext<Host.Machine>
typealias Composed = CallProviderRouter<
  HandleCalls<Context>,
  CallProviderRouter<
    EventCalls<Context>, CallProviderRouter<ObjectWaitCalls<Context>, WaitCalls<Context>>
  >
>

/// The providers composed over the kernel context the way a kernel composes
/// them, for one call of one thread.
func calls(
  _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0
) -> Composed {
  let context = host.context(process, thread: thread)
  return CallProviderRouter(
    first: HandleCalls(context: context),
    second: CallProviderRouter(
      first: EventCalls(context: context),
      second: CallProviderRouter(
        first: ObjectWaitCalls(context: context), second: WaitCalls(context: context))))
}

/// Run `body` on its own thread and wait for its result.
final class Running<T>: @unchecked Sendable {
  private let done = DispatchSemaphore(value: 0)
  private var value: T?
  private struct Body: @unchecked Sendable { let run: () -> T }
  /// The body shares kernel storage with the test thread on purpose: that
  /// sharing is what the kernel's own locks and epochs serialize.
  init(_ body: @escaping () -> T) {
    let job = Body(run: body)
    Thread.detachNewThread {
      self.value = job.run()
      self.done.signal()
    }
  }
  func result(file: StaticString = #filePath, line: UInt = #line) -> T? {
    guard done.wait(timeout: .now() + 20) == .success else {
      XCTFail("the thread never returned", file: file, line: line)
      return nil
    }
    return value
  }
}

func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
  let limit = Date(timeIntervalSinceNow: 20)
  while !condition() {
    guard Date() < limit else { return XCTFail("never happened", file: file, line: line) }
    usleep(200)
  }
}

final class CallKernelTests: XCTestCase {
  /// The realistic nested provider composition used by these kernel-call
  /// tests carries recursive ownership evidence across public calls and the
  /// private object-wait bank. Boot validation can therefore prove every
  /// intended row exactly without allocations or type erasure.
  func testNestedKernelProviderCompositionValidatesExactly() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    let kernel = calls(host, process)
    let expected: [UInt64] = [
      TarwinCall.handleClose, TarwinCall.handleCloseMany, TarwinCall.handleDuplicate,
      TarwinCall.handleReplace, TarwinCall.handleInfo, TarwinCall.eventCreate,
      TarwinCall.eventPairCreate, TarwinCall.objectSignal, TarwinCall.objectWait,
      TarwinCall.syncWait32, TarwinCall.syncWait64, TarwinCall.syncWake, TarwinCall.syncRequeue,
    ]
    var scratch = [UInt64](repeating: 0, count: TarwinCallInventory.uniquenessWords)
    var rows = 0
    let inventory = expected.withUnsafeBufferPointer { numbers in
      scratch.withUnsafeMutableBufferPointer { bits in
        CallProviderCompositionInventory.inspect(
          expected: numbers, provider: kernel, uniquenessWords: bits
        ) { _ in rows += 1 }
      }
    }

    XCTAssertTrue(inventory.scratchSufficient)
    XCTAssertTrue(inventory.exact)
    XCTAssertEqual(rows, expected.count)
    XCTAssertEqual(inventory.uniqueProviderCount, UInt64(expected.count))
    XCTAssertEqual(inventory.missingProviderCount, 0)
    XCTAssertEqual(inventory.duplicatedProviderCount, 0)
    XCTAssertEqual(inventory.unassignedExpectationCount, 0)
    XCTAssertEqual(inventory.repeatedExpectationCount, 0)
  }

  /// Tarwin §9: an event made by Event.create is signalled, waited on and
  /// closed through the composed providers, and its storage returns to the
  /// pool.
  func testAnEventLivesAndDiesThroughTheCalls() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var kernel = calls(host, process)

    let created = kernel.call(TarwinCall.eventCreate, [0])
    XCTAssertEqual(created.status, 0)
    let name = created.first
    XCTAssertEqual(host.space.pointee.eventCount, 1)

    // A refused resolution unlinks the thread's pre-resolution reservation:
    // the same thread can immediately pin another wait.
    XCTAssertEqual(kernel.call(TarwinCall.objectWait, [77, UInt64(TarwinSignal.signaled), 1]).code, 2)
    // Nothing is signalled yet: a wait whose deadline has passed times out.
    XCTAssertEqual(
      kernel.call(TarwinCall.objectWait, [name, UInt64(TarwinSignal.signaled), 1]).status, timedOut)
    XCTAssertEqual(kernel.call(TarwinCall.objectSignal, [name, UInt64(TarwinSignal.signaled), 0]).status, 0)
    let waited = kernel.call(TarwinCall.objectWait, [name, UInt64(TarwinSignal.signaled), .max])
    XCTAssertEqual(waited.status, 0)
    XCTAssertEqual(UInt32(waited.first) & TarwinSignal.signaled, TarwinSignal.signaled)
    XCTAssertGreaterThan(host.counts().changes, 0)

    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [name]).status, 0)
    XCTAssertNotEqual(kernel.call(TarwinCall.objectSignal, [name, UInt64(TarwinSignal.signaled), 0]).status, 0)
    XCTAssertEqual(host.counts().invalidated, [name])
    // The event was the call layer's own: no other package is told.
    XCTAssertTrue(host.counts().destroyed.isEmpty)
    XCTAssertTrue(host.counts().lastClosed.isEmpty)
    while host.space.pointee.reclaimer.outstandingCount != 0 { host.space.pointee.reclaim(limit: 4) }
    XCTAssertEqual(host.space.pointee.eventCount, 0)
  }

  /// Tarwin §9.6: closing the last handle to one end of a pair asserts
  /// PEER_CLOSED on the other end and wakes a thread sleeping on it.
  func testClosingAnEndWakesTheSleepingPeer() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var kernel = calls(host, process)
    let pair = kernel.call(TarwinCall.eventPairCreate, [])
    XCTAssertEqual(pair.status, 0)

    let sleeper = Running {
      var kernel = calls(host, process, thread: 1)
      return kernel.call(TarwinCall.objectWait, [pair.second, UInt64(TarwinSignal.peerClosed), .max])
    }
    waitUntil { host.isBlocked(1) }
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [pair.first]).status, 0)
    guard let woken = sleeper.result() else { return }
    XCTAssertEqual(woken.status, 0)
    XCTAssertEqual(UInt32(woken.first) & TarwinSignal.peerClosed, TarwinSignal.peerClosed)
    // The survivor can no longer signal its peer.
    XCTAssertNotEqual(
      kernel.call(TarwinCall.objectSignal, [pair.second, UInt64(TarwinSignal.user0), 0]).status, 0)

    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [pair.second]).status, 0)
    while host.space.pointee.reclaimer.outstandingCount != 0 { host.space.pointee.reclaim(limit: 4) }
    XCTAssertEqual(host.space.pointee.eventCount, 0)
  }

  /// Tarwin §10, §12: a call that cannot complete sleeps, and another
  /// thread's call wakes it with the signals that satisfied it. Waiters for
  /// other bits stay asleep.
  func testAWaitSleepsUntilAnotherThreadSignals() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var kernel = calls(host, process)
    let name = kernel.call(TarwinCall.eventCreate, [0]).first

    let first = Running {
      var kernel = calls(host, process, thread: 1)
      return kernel.call(TarwinCall.objectWait, [name, UInt64(TarwinSignal.signaled), .max])
    }
    let other = Running {
      var kernel = calls(host, process, thread: 2)
      return kernel.call(TarwinCall.objectWait, [name, UInt64(TarwinSignal.user0), .max])
    }
    waitUntil { host.isBlocked(1) && host.isBlocked(2) }
    XCTAssertEqual(kernel.call(TarwinCall.objectSignal, [name, UInt64(TarwinSignal.signaled), 0]).status, 0)
    guard let woken = first.result() else { return }
    XCTAssertEqual(woken.status, 0)
    XCTAssertEqual(UInt32(woken.first) & TarwinSignal.signaled, TarwinSignal.signaled)
    XCTAssertTrue(host.isBlocked(2))

    XCTAssertEqual(kernel.call(TarwinCall.objectSignal, [name, UInt64(TarwinSignal.user0), 0]).status, 0)
    XCTAssertEqual(other.result()?.status, 0)
  }

  /// Tarwin §9.1: closing the name a thread waits through cancels the wait,
  /// and the object lives until the sleeper has let go of it.
  func testClosingTheNameCancelsTheWait() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var kernel = calls(host, process)
    let name = kernel.call(TarwinCall.eventCreate, [0]).first
    let copy = kernel.call(TarwinCall.handleDuplicate, [name, UInt64(TarwinRights.wait)])
    XCTAssertEqual(copy.status, 0)

    let sleeper = Running {
      var kernel = calls(host, process, thread: 3)
      return kernel.call(TarwinCall.objectWait, [name, UInt64(TarwinSignal.signaled), .max])
    }
    let bystander = Running {
      var kernel = calls(host, process, thread: 4)
      return kernel.call(TarwinCall.objectWait, [copy.first, UInt64(TarwinSignal.signaled), .max])
    }
    waitUntil { host.isBlocked(3) && host.isBlocked(4) }
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [name]).status, 0)
    XCTAssertEqual(sleeper.result()?.status, cancelled)
    // A wait through another name of the same object is not disturbed.
    XCTAssertTrue(host.isBlocked(4))
    XCTAssertEqual(host.space.pointee.eventCount, 1)

    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [copy.first]).status, 0)
    XCTAssertEqual(bystander.result()?.status, cancelled)
    while host.space.pointee.reclaimer.outstandingCount != 0 { host.space.pointee.reclaim(limit: 4) }
    XCTAssertEqual(host.space.pointee.eventCount, 0)
  }

  /// Tarwin §3.3 and §3.5: replacement does not cancel a synchronous wait
  /// whose Wait right survives. The survivor's cancellation ownership moves
  /// to the replacement generation, while withdrawing Wait cancels it.
  func testReplacementMigratesSurvivingWaitsAndWithdrawnWaitCancels() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var kernel = calls(host, process)
    let name = kernel.call(TarwinCall.eventCreate, [0]).first

    let satisfied = Running {
      var kernel = calls(host, process, thread: 3)
      return kernel.call(TarwinCall.objectWait, [name, UInt64(TarwinSignal.signaled), .max])
    }
    let inherited = Running {
      var kernel = calls(host, process, thread: 4)
      return kernel.call(TarwinCall.objectWait, [name, UInt64(TarwinSignal.user0), .max])
    }
    waitUntil { host.isBlocked(3) && host.isBlocked(4) }
    let replacement = kernel.call(
      TarwinCall.handleReplace, [name, UInt64(TarwinRights.defaultCreated)])
    XCTAssertEqual(replacement.status, 0)
    XCTAssertTrue(host.isBlocked(3))
    XCTAssertTrue(host.isBlocked(4))

    XCTAssertEqual(
      kernel.call(TarwinCall.objectSignal, [replacement.first, UInt64(TarwinSignal.signaled), 0])
        .status, 0)
    XCTAssertEqual(satisfied.result()?.status, 0)
    XCTAssertTrue(host.isBlocked(4))
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [replacement.first]).status, 0)
    XCTAssertEqual(inherited.result()?.status, cancelled)

    let narrowedSource = kernel.call(TarwinCall.eventCreate, [0]).first
    let withdrawn = Running {
      var kernel = calls(host, process, thread: 5)
      return kernel.call(
        TarwinCall.objectWait, [narrowedSource, UInt64(TarwinSignal.user0), .max])
    }
    waitUntil { host.isBlocked(5) }
    let narrowed = kernel.call(
      TarwinCall.handleReplace,
      [narrowedSource, UInt64(TarwinRights.defaultCreated & ~TarwinRights.wait)])
    XCTAssertEqual(narrowed.status, 0)
    XCTAssertEqual(withdrawn.result()?.status, cancelled)
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [narrowed.first]).status, 0)

    while host.space.pointee.reclaimer.outstandingCount != 0 { host.space.pointee.reclaim(limit: 4) }
    XCTAssertEqual(host.space.pointee.eventCount, 0)
  }

  /// A sleeping wait whose deadline arrives returns Timeout, and the object
  /// it pinned is released.
  func testASleepingWaitTimesOut() {
    let host = Host(events: 2)
    let process = host.process(handles: 4)
    var kernel = calls(host, process)
    let name = kernel.call(TarwinCall.eventCreate, [0]).first
    let deadline = DispatchTime.now().uptimeNanoseconds + 30_000_000
    XCTAssertEqual(
      kernel.call(TarwinCall.objectWait, [name, UInt64(TarwinSignal.signaled), deadline]).status,
      timedOut)
    XCTAssertGreaterThanOrEqual(DispatchTime.now().uptimeNanoseconds, deadline)
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [name]).status, 0)
    while host.space.pointee.reclaimer.outstandingCount != 0 { host.space.pointee.reclaim(limit: 4) }
    XCTAssertEqual(host.space.pointee.eventCount, 0)
  }

  /// The split non-parking entry reaches the same terminal lifetime edge as
  /// a parked wait: completing its ticket releases the object reference the
  /// wait pinned, so a later final close destroys the event instead of
  /// leaving it behind the thread's forgotten pin.
  func testSplitObjectWaitCompletionReleasesPinnedObject() {
    let host = Host(events: 1)
    let process = host.process(handles: 4)
    var kernel = calls(host, process)
    let name = kernel.call(TarwinCall.eventCreate, [0]).first
    let context = host.context(process, thread: 3)
    let objectWait = ObjectWaitCalls(context: context)

    let begun = [name, UInt64(TarwinSignal.signaled), UInt64.max].withUnsafeBufferPointer {
      objectWait.begin(number: TarwinCall.objectWait, words: $0)
    }
    guard case .blocked(let ticket) = begun else {
      XCTFail("the unsignalled object wait did not block")
      return
    }
    XCTAssertTrue(host.isBlocked(3))
    XCTAssertEqual(
      kernel.call(TarwinCall.objectSignal, [name, UInt64(TarwinSignal.signaled), 0]).status, 0)

    let completed = objectWait.complete(ticket, reason: .woken)
    XCTAssertEqual(completed.status, 0)
    XCTAssertEqual(UInt32(completed.first) & TarwinSignal.signaled, TarwinSignal.signaled)
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [name]).status, 0)
    while host.space.pointee.reclaimer.outstandingCount != 0 { host.space.pointee.reclaim(limit: 4) }
    XCTAssertEqual(host.space.pointee.eventCount, 0)
  }

  /// A split wait cancelled by closing its name reaches the same terminal
  /// lifetime edge. Completion consumes the cancellation, drops the pin's
  /// object reference and leaves no event storage behind.
  func testSplitObjectWaitCancellationReleasesPinnedObject() {
    let host = Host(events: 1)
    let process = host.process(handles: 4)
    var kernel = calls(host, process)
    let name = kernel.call(TarwinCall.eventCreate, [0]).first
    let context = host.context(process, thread: 4)
    let objectWait = ObjectWaitCalls(context: context)

    let begun = [name, UInt64(TarwinSignal.signaled), UInt64.max].withUnsafeBufferPointer {
      objectWait.begin(number: TarwinCall.objectWait, words: $0)
    }
    guard case .blocked(let ticket) = begun else {
      XCTFail("the unsignalled object wait did not block")
      return
    }
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [name]).status, 0)
    XCTAssertEqual(objectWait.complete(ticket, reason: .cancelled).status, cancelled)
    while host.space.pointee.reclaimer.outstandingCount != 0 { host.space.pointee.reclaim(limit: 4) }
    XCTAssertEqual(host.space.pointee.eventCount, 0)
  }

  /// Tarwin §15.2: Sync.wait sleeps on the word's physical address while it
  /// holds the expected value and Sync.wake wakes it; a changed word does
  /// not sleep.
  func testSyncWaitSleepsUntilWoken() {
    let host = Host(events: 1)
    let process = host.process(handles: 2)
    let word = Host.userBase + 64
    host.words[8] = 7

    let sleeper = Running {
      var kernel = calls(host, process, thread: 5)
      return kernel.call(TarwinCall.syncWait32, [word, 7, .max])
    }
    waitUntil { host.isBlocked(5) }
    var kernel = calls(host, process)
    XCTAssertNotEqual(kernel.call(TarwinCall.syncWait32, [word, 8, .max]).status, 0)
    let woke = kernel.call(TarwinCall.syncWake, [word, 1])
    XCTAssertEqual(woke.status, 0)
    XCTAssertEqual(woke.first, 1)
    XCTAssertEqual(sleeper.result()?.status, 0)
    // A word outside what the process may read is refused, not followed.
    XCTAssertNotEqual(kernel.call(TarwinCall.syncWake, [0x8000_0000_0000, 1]).status, 0)
  }

  /// Tarwin §9.3, §15.1: a destroyed event's storage is not reused while a
  /// handle lookup that could have seen it is still inside the read epoch.
  func testStorageWaitsForReadersBeforeReuse() {
    let host = Host(events: 1)
    let process = host.process(handles: 4)
    var kernel = calls(host, process)
    let name = kernel.call(TarwinCall.eventCreate, [0]).first

    let entered = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let reader = Running {
      host.space.pointee.reclaimer.domain.withRead(slot: 6) {
        entered.signal()
        leave.wait()
        return true
      }
    }
    entered.wait()
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [name]).status, 0)
    // The only slot is waiting for the reader: creation is refused.
    XCTAssertNotEqual(kernel.call(TarwinCall.eventCreate, [0]).status, 0)
    XCTAssertEqual(host.space.pointee.eventCount, 1)
    leave.signal()
    XCTAssertEqual(reader.result(), true)
    // Creation itself drives the epoch; a grace period takes two steps.
    var again = kernel.call(TarwinCall.eventCreate, [0])
    if again.status != 0 { again = kernel.call(TarwinCall.eventCreate, [0]) }
    XCTAssertEqual(again.status, 0)
    XCTAssertEqual(host.space.pointee.eventCount, 1)
  }

  /// Objects of other packages go to their owner: the last handle and the
  /// last reference are both reported, once.
  func testOtherObjectsReachTheirOwner() {
    let host = Host(events: 1)
    let process = host.process(handles: 4)
    let node = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    defer { node.deallocate() }
    node.initialize(
      to: ObjectHeader(
        source: host.koids.pointee, ownerJob: 1, kind: TarwinKind.node,
        maximumRights: TarwinRights.defaultCreated)!)
    let koid = node.pointee.koid
    let machine = Host.Machine(host: host, threadSlot: 0, cpuSlot: 0)
    let name = process.pointee.withTable(space: UnsafePointer(host.space), machine: machine) {
      table, retirement -> UInt64 in
      guard case .installed(let name) = table.install(UnsafePointer(node), rights: TarwinRights.defaultCreated)
      else { return 0 }
      // The creator's reference ends; the handle keeps the object.
      if node.pointee.release() == .destroy { retirement.retire(UnsafePointer(node)) }
      return name
    }
    XCTAssertNotEqual(name, 0)
    var kernel = calls(host, process)
    // Not an event: Object.signal refuses it.
    XCTAssertNotEqual(kernel.call(TarwinCall.objectSignal, [name, UInt64(TarwinSignal.signaled), 0]).status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [name]).status, 0)
    XCTAssertEqual(host.counts().destroyed, [koid])
    XCTAssertEqual(host.counts().lastClosed, [koid])
  }

  /// Many threads create, signal, wait on and close events at once while
  /// the pool is small enough to be recycled constantly: every call
  /// succeeds or reports exhaustion, and nothing is left behind.
  func testConcurrentChurnLeavesNothingBehind() {
    let host = Host(events: 6)
    let process = host.process(handles: 64)
    let workers = (0..<4).map { worker in
      Running { () -> Int in
        var kernel = calls(host, process, thread: worker)
        var wrong = 0
        for round in 0..<4000 {
          let pair = round % 2 == 0
          let made = pair
            ? kernel.call(TarwinCall.eventPairCreate, [])
            : kernel.call(TarwinCall.eventCreate, [0])
          guard made.status == 0 else {
            host.space.pointee.reclaim(limit: 4)
            continue
          }
          let target = pair ? made.second : made.first
          if kernel.call(TarwinCall.objectSignal, [made.first, UInt64(TarwinSignal.user0), 0]).status != 0 {
            wrong += 1
          }
          let seen = kernel.call(TarwinCall.objectWait, [target, UInt64(TarwinSignal.user0), .max])
          if seen.status != 0 || UInt32(seen.first) & TarwinSignal.user0 == 0 { wrong += 1 }
          if kernel.call(TarwinCall.handleClose, [made.first]).status != 0 { wrong += 1 }
          if pair {
            let closed = kernel.call(TarwinCall.objectWait, [made.second, UInt64(TarwinSignal.peerClosed), .max])
            if closed.status != 0 { wrong += 1 }
            if kernel.call(TarwinCall.handleClose, [made.second]).status != 0 { wrong += 1 }
          }
        }
        return wrong
      }
    }
    for worker in workers { XCTAssertEqual(worker.result(), 0) }
    while host.space.pointee.reclaimer.outstandingCount != 0 { host.space.pointee.reclaim(limit: 8) }
    XCTAssertEqual(host.space.pointee.eventCount, 0)
  }
}
