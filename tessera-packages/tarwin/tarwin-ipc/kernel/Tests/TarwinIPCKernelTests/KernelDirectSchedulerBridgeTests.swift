import TarwinSched
import TarwinSchedKernel
import XCTest

@testable import TarwinIPCKernel

final class KernelDirectSchedulerBridgeTests: XCTestCase {
  func testReplyAndWaitOutcomePreservesTerminalAndParkedStates() {
    if case .failed = kernelDirectReplyWait(.failed) {} else {
      XCTFail("a failed fused reply must remain failed")
    }
    if case .replied = kernelDirectReplyWait(.replied) {} else {
      XCTFail("an ordinary fused reply must remain a reply")
    }

    var cpu = BootstrapCPU(now: 0, identity: 1)
    XCTAssertTrue(cpu.create(id: 7, qos: 1))
    XCTAssertTrue(cpu.wake(7, now: 0))
    XCTAssertEqual(cpu.select(now: 0), 7)
    guard let receiver = cpu.waitForService(42, now: 0) else {
      XCTFail("the production scheduler could not park its receiver")
      return
    }

    switch kernelDirectReplyWait(.parked(receiver)) {
    case .parked(let converted):
      XCTAssertEqual(converted.service, 42)
      XCTAssertEqual(converted.thread, 7)
    case .failed, .replied:
      XCTFail("a fused reply-and-receive must keep the server parked")
    }
  }

  func testDirectOperationEndBecomesTheServiceResumeItNames() {
    XCTAssertEqual(kernelServiceResume(.resumed), .resumed)
    XCTAssertEqual(kernelServiceResume(.deadline), .timeout)
    XCTAssertEqual(kernelServiceResume(.cancelled), .cancelled)
  }
}
