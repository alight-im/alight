import KCore
import XCTest

@testable import TarwinIPCKernel

final class ServiceNotificationRouterTests: XCTestCase {
  private func storage(
    cpus: Int
  ) -> (
    queues: UnsafeMutableBufferPointer<KernelRemoteCallQueue>,
    calls: UnsafeMutableBufferPointer<KernelRemoteCall>
  ) {
    (
      UnsafeMutableBufferPointer<KernelRemoteCallQueue>.allocate(capacity: cpus),
      UnsafeMutableBufferPointer<KernelRemoteCall>.allocate(capacity: cpus * 2)
    )
  }

  private func destroy(
    queues: UnsafeMutableBufferPointer<KernelRemoteCallQueue>,
    calls: UnsafeMutableBufferPointer<KernelRemoteCall>
  ) {
    queues.deinitialize()
    queues.deallocate()
    calls.deinitialize()
    calls.deallocate()
  }

  func testTwoPinnedRequestsCoalesceWithoutNeedingAThird() {
    let storage = storage(cpus: 2)
    defer { destroy(queues: storage.queues, calls: storage.calls) }
    let router = KernelServiceNotificationRouter(
      initializingQueues: storage.queues, serviceCalls: storage.calls)!

    XCTAssertEqual(router.cpuCount, 2)
    XCTAssertEqual(router.post(on: 2), .unavailable)
    XCTAssertEqual(router.post(on: 1), .queued(interruptTarget: true))
    XCTAssertEqual(router.post(on: 1), .queued(interruptTarget: false))
    XCTAssertEqual(router.post(on: 1), .covered)
    XCTAssertEqual(router.hasPendingCalls(on: 1), true)

    var worked = 0
    XCTAssertEqual(router.interrupt(on: 1, work: { worked += 1 }), 2)
    XCTAssertEqual(worked, 2)
    XCTAssertEqual(router.hasPendingCalls(on: 1), false)
    XCTAssertEqual(router.post(on: 1), .queued(interruptTarget: true))
    XCTAssertEqual(router.interrupt(on: 1, work: {}), 1)
    XCTAssertEqual(router.hasPendingCalls(on: 1), false)
  }

  func testPostMadeFromInsideTheDrainIsCoveredByTheNextInterrupt() {
    let storage = storage(cpus: 1)
    defer { destroy(queues: storage.queues, calls: storage.calls) }
    let router = KernelServiceNotificationRouter(
      initializingQueues: storage.queues, serviceCalls: storage.calls)!

    XCTAssertEqual(router.post(on: 0), .queued(interruptTarget: true))
    var firstDrain = true
    var nested: KernelServiceNotificationPost? = nil
    XCTAssertEqual(
      router.interrupt(
        on: 0,
        work: {
          if firstDrain {
            firstDrain = false
            nested = router.post(on: 0)
          }
        }), 1)
    XCTAssertEqual(nested, .queued(interruptTarget: true))

    var second = 0
    XCTAssertEqual(router.interrupt(on: 0, work: { second += 1 }), 1)
    XCTAssertEqual(second, 1)
    XCTAssertEqual(router.hasPendingCalls(on: 0), false)
  }

  func testInitializerRequiresOneQueueAndTwoCallsPerCPU() {
    let queues = UnsafeMutableBufferPointer<KernelRemoteCallQueue>.allocate(capacity: 1)
    let one = UnsafeMutableBufferPointer<KernelRemoteCall>.allocate(capacity: 1)
    defer {
      queues.deallocate()
      one.deallocate()
    }
    if case .some = KernelServiceNotificationRouter(
      initializingQueues: queues, serviceCalls: one)
    {
      XCTFail("service notification storage accepted one request per CPU")
    }
  }
}
