import Foundation
import KCore
import TarwinSched
import TarwinSchedKernel
import XCTest

final class DeepTimerQuiescenceTests: XCTestCase {
  private typealias RemoteCalls = KernelSchedulerDeepTimerRemoteCalls<HostPlatform>
  private typealias TestRemoteCalls = KernelSchedulerDeepTimerRemoteCalls<QuiescenceTestPlatform>

  /// A posted owner-local quiescence call travels through the architecture's
  /// remote-call interrupt, runs only on the named processor, disarms its
  /// comparator and retires with the exact idle evidence the hotplug
  /// controller waits for. Reposting while the first call is in flight is
  /// busy evidence rather than a duplicate hardware operation.
  func testRemoteCallQuiescenceRunsOnOwnerAndRetiresOnce() throws {
    let world = HostWorld(cpus: 2)
    let queues = UnsafeMutablePointer<KernelRemoteCallQueue>.allocate(capacity: 2)
    let calls = UnsafeMutablePointer<KernelRemoteCall>.allocate(capacity: 2)
    let storage = UnsafeMutablePointer<RemoteCalls>.allocate(capacity: 1)
    var initialized = false
    defer {
      if initialized { storage.deinitialize(count: 1) }
      storage.deallocate()
      queues.deinitialize(count: 2)
      queues.deallocate()
      calls.deinitialize(count: 2)
      calls.deallocate()
    }

    guard let remoteCalls = unsafe RemoteCalls(
      initializingQueues: UnsafeMutableBufferPointer(start: queues, count: 2),
      quiesceCalls: UnsafeMutableBufferPointer(start: calls, count: 2))
    else {
      XCTFail("valid remote-call storage refused composition")
      return
    }
    unsafe storage.initialize(to: consume remoteCalls)
    initialized = true
    nonisolated(unsafe) let pinnedRemoteCalls = storage
    world.remoteCallDrain = { cpu in
      _ = unsafe pinnedRemoteCalls.pointee.interrupt(on: cpu)
    }
    let armedProcessor = world.processors[1]
    armedProcessor.wake.lock()
    armedProcessor.deadline = .max
    armedProcessor.wake.unlock()

    let completed = AtomicTestFlag()
    world.boot { world in
      XCTAssertEqual(unsafe pinnedRemoteCalls.pointee.postQuiescence(on: -1), .unavailable)
      XCTAssertEqual(unsafe pinnedRemoteCalls.pointee.postQuiescence(on: 2), .unavailable)
      XCTAssertNil(unsafe pinnedRemoteCalls.pointee.hasPendingCalls(on: 2))
      XCTAssertEqual(
        unsafe pinnedRemoteCalls.pointee.postQuiescence(on: 1), .queued(interruptTarget: true))
      XCTAssertEqual(unsafe pinnedRemoteCalls.pointee.postQuiescence(on: 1), .busy)
      XCTAssertEqual(unsafe pinnedRemoteCalls.pointee.hasPendingCalls(on: 1), true)
      XCTAssertTrue(unsafe pinnedRemoteCalls.pointee.sendQuiescenceInterrupt(on: 1))
      XCTAssertTrue(world.spin { unsafe pinnedRemoteCalls.pointee.quiesced(on: 1) })
      completed.store(true)
      world.done.signal()
    }

    XCTAssertTrue(world.finish())
    XCTAssertTrue(completed.load())
    XCTAssertEqual(world.deepQuiescences, [1])
    let processor = world.processors[1]
    processor.wake.lock()
    XCTAssertNil(processor.deadline)
    processor.wake.unlock()
  }

  /// The bounded wait owns transport retry for the poster that owes it. A
  /// transient refusal is retried inside the same budget; once transport is
  /// accepted, the owner-local drain retires the pinned call and the exact
  /// outcome is positive quiescence rather than a retry-shaped failure.
  func testWaitRetriesRefusedTransportUntilAccepted() throws {
    let queues = UnsafeMutablePointer<KernelRemoteCallQueue>.allocate(capacity: 1)
    let calls = UnsafeMutablePointer<KernelRemoteCall>.allocate(capacity: 1)
    let storage = UnsafeMutablePointer<TestRemoteCalls>.allocate(capacity: 1)
    var initialized = false
    defer {
      if initialized { storage.deinitialize(count: 1) }
      storage.deallocate()
      queues.deinitialize(count: 1)
      queues.deallocate()
      calls.deinitialize(count: 1)
      calls.deallocate()
    }
    guard let remoteCalls = unsafe TestRemoteCalls(
      initializingQueues: UnsafeMutableBufferPointer(start: queues, count: 1),
      quiesceCalls: UnsafeMutableBufferPointer(start: calls, count: 1))
    else {
      XCTFail("valid remote-call storage refused composition")
      return
    }
    unsafe storage.initialize(to: consume remoteCalls)
    initialized = true

    var ticks: UInt64 = 0
    var sends = 0
    let outcome = unsafe storage.pointee.waitForQuiescence(
      on: 0, interruptPolicy: .firstEmptyOnly, timeoutTicks: 20,
      now: { ticks },
      send: { cpu in
        sends += 1
        guard sends == 3 else { return false }
        _ = unsafe storage.pointee.interrupt(on: cpu)
        return true
      },
      spin: { ticks += 1 })
    XCTAssertEqual(outcome, .quiesced)
    XCTAssertEqual(sends, 3)
    XCTAssertTrue(unsafe storage.pointee.quiesced(on: 0))
  }

  /// Transport refusal and owner-timeout evidence stay distinct, and a
  /// refused send never cancels the pinned call. The queued operation can
  /// still be drained later; meanwhile a send that was accepted but whose
  /// owner never retires is `.expired`, not `.transportRefused`.
  func testWaitDistinguishesTransportRefusalFromOwnerExpiry() throws {
    let queues = UnsafeMutablePointer<KernelRemoteCallQueue>.allocate(capacity: 2)
    let calls = UnsafeMutablePointer<KernelRemoteCall>.allocate(capacity: 2)
    let storage = UnsafeMutablePointer<TestRemoteCalls>.allocate(capacity: 1)
    var initialized = false
    defer {
      if initialized { storage.deinitialize(count: 1) }
      storage.deallocate()
      queues.deinitialize(count: 2)
      queues.deallocate()
      calls.deinitialize(count: 2)
      calls.deallocate()
    }
    guard let remoteCalls = unsafe TestRemoteCalls(
      initializingQueues: UnsafeMutableBufferPointer(start: queues, count: 2),
      quiesceCalls: UnsafeMutableBufferPointer(start: calls, count: 2))
    else {
      XCTFail("valid remote-call storage refused composition")
      return
    }
    unsafe storage.initialize(to: consume remoteCalls)
    initialized = true

    var refusedTicks: UInt64 = 0
    let refused = unsafe storage.pointee.waitForQuiescence(
      on: 0, interruptPolicy: .firstEmptyOnly, timeoutTicks: 4,
      now: { refusedTicks },
      send: { _ in false },
      spin: { refusedTicks += 1 })
    XCTAssertEqual(refused, .transportRefused)
    XCTAssertFalse(unsafe storage.pointee.quiesced(on: 0))
    // Refusal did not cancel or corrupt ownership: the same pinned call is
    // still the receiver's work and retires exactly once when drained.
    XCTAssertEqual(unsafe storage.pointee.interrupt(on: 0), 1)
    XCTAssertTrue(unsafe storage.pointee.quiesced(on: 0))

    var expiredTicks: UInt64 = 0
    var acceptedSends = 0
    let expired = unsafe storage.pointee.waitForQuiescence(
      on: 1, interruptPolicy: .firstEmptyOnly, timeoutTicks: 4,
      now: { expiredTicks },
      send: { _ in
        acceptedSends += 1
        return true
      },
      spin: { expiredTicks += 1 })
    XCTAssertEqual(expired, .expired)
    XCTAssertEqual(acceptedSends, 1)
    XCTAssertFalse(unsafe storage.pointee.quiesced(on: 1))
    XCTAssertEqual(unsafe storage.pointee.interrupt(on: 1), 1)
  }

  /// The two retransmission policies are exact rather than stylistic. A
  /// waiter behind `.busy` on a dedicated architectural interrupt must not
  /// send another one while the earlier poster owns transport evidence that
  /// this waiter cannot observe; closure/message transport may re-present
  /// the still-pending queue and therefore complete the same pinned
  /// operation without a second hardware action.
  func testBusyWaiterFollowsTheMachineRetransmissionPolicy() throws {
    let queues = UnsafeMutablePointer<KernelRemoteCallQueue>.allocate(capacity: 1)
    let calls = UnsafeMutablePointer<KernelRemoteCall>.allocate(capacity: 1)
    let storage = UnsafeMutablePointer<TestRemoteCalls>.allocate(capacity: 1)
    var initialized = false
    defer {
      if initialized { storage.deinitialize(count: 1) }
      storage.deallocate()
      queues.deinitialize(count: 1)
      queues.deallocate()
      calls.deinitialize(count: 1)
      calls.deallocate()
    }
    guard let remoteCalls = unsafe TestRemoteCalls(
      initializingQueues: UnsafeMutableBufferPointer(start: queues, count: 1),
      quiesceCalls: UnsafeMutableBufferPointer(start: calls, count: 1))
    else {
      XCTFail("valid remote-call storage refused composition")
      return
    }
    unsafe storage.initialize(to: consume remoteCalls)
    initialized = true

    XCTAssertEqual(
      unsafe storage.pointee.postQuiescence(on: 0), .queued(interruptTarget: true))
    var dedicatedTicks: UInt64 = 0
    var dedicatedSends = 0
    let dedicated = unsafe storage.pointee.waitForQuiescence(
      on: 0, interruptPolicy: .firstEmptyOnly, timeoutTicks: 3,
      now: { dedicatedTicks },
      send: { _ in
        dedicatedSends += 1
        return true
      },
      spin: { dedicatedTicks += 1 })
    XCTAssertEqual(dedicated, .expired)
    XCTAssertEqual(dedicatedSends, 0)

    var closureTicks: UInt64 = 0
    var closureSends = 0
    let closureTransport = unsafe storage.pointee.waitForQuiescence(
      on: 0, interruptPolicy: .everyPendingPost, timeoutTicks: 20,
      now: { closureTicks },
      send: { cpu in
        closureSends += 1
        _ = unsafe storage.pointee.interrupt(on: cpu)
        return true
      },
      spin: { closureTicks += 1 })
    XCTAssertEqual(closureTransport, .quiesced)
    XCTAssertEqual(closureSends, 1)
    XCTAssertTrue(unsafe storage.pointee.quiesced(on: 0))
  }

  /// Storage shape is validated before any queue or call is initialized:
  /// mismatched or empty processor sets cannot become half-owned remote
  /// memory that later posts through the wrong element.
  func testCompositionRefusesMismatchedStorageBeforeInitializing() {
    let queues = UnsafeMutablePointer<KernelRemoteCallQueue>.allocate(capacity: 2)
    let calls = UnsafeMutablePointer<KernelRemoteCall>.allocate(capacity: 1)
    defer {
      queues.deallocate()
      calls.deallocate()
    }
    if case .some = unsafe RemoteCalls(
      initializingQueues: UnsafeMutableBufferPointer(start: queues, count: 2),
      quiesceCalls: UnsafeMutableBufferPointer(start: calls, count: 1))
    { XCTFail("mismatched remote-call storage composed") }
    if case .some = unsafe RemoteCalls(
      initializingQueues: UnsafeMutableBufferPointer(start: queues, count: 0),
      quiesceCalls: UnsafeMutableBufferPointer(start: calls, count: 0))
    { XCTFail("empty remote-call storage composed") }
  }
}

/// A thread-independent platform for the transport-state unit tests. The
/// production host platform correctly requires a processor context; these
/// tests drain pinned calls synchronously only to exercise post, retry and
/// retirement state, so the owner hook is an exact no-op comparator disarm.
private enum QuiescenceTestPlatform: KernelSchedulerPlatform {
  typealias Machine = HostMachine

  static func counterTicks() -> UInt64 { 0 }
  static func maskInterrupts() -> UInt64 { 0 }
  static func restoreInterrupts(_ state: UInt64) {}
  static func enableInterrupts() {}
  static func currentCPU() -> Int { 0 }
  static func setDeadline(_ monotonic: UInt64?) -> Bool { true }
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {}
  static func sendReschedule(to cpu: Int) -> Bool { true }
  static func quiesceDeepTimerComparatorOnOwner(_ cpu: Int) {}
  static func spinHint() {}
  static func waitForInterrupt() {}
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? { nil }
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true)
  }
  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("quiescence test platform fault \(fault)")
  }
}

/// A small atomic pass/fail word for state crossing the host-world threads.
private final class AtomicTestFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  func store(_ newValue: Bool) {
    lock.lock()
    value = newValue
    lock.unlock()
  }

  func load() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}
