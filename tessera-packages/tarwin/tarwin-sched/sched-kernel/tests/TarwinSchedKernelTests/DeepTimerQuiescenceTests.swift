import Foundation
import KCore
import TarwinSchedKernel
import XCTest

final class DeepTimerQuiescenceTests: XCTestCase {
  private typealias RemoteCalls = KernelSchedulerDeepTimerRemoteCalls<HostPlatform>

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
