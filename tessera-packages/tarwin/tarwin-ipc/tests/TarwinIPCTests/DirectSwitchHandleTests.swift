import XCTest

@testable import TarwinIPCChannels

final class DirectSwitchHandleTests: XCTestCase {
  /// A copyable handle over pinned scheduler state forwards the explicit
  /// terminal-cause forms rather than degrading them to ordinary resumes.
  func testHandleForwardsExplicitTerminalCauses() {
    var backing = DirectSwitchHarness(now: 0, identity: 1)
    XCTAssertTrue(backing.create(id: 1, qos: 5))
    XCTAssertTrue(backing.create(id: 2, qos: 1))
    XCTAssertTrue(backing.wake(1, now: 0))
    XCTAssertTrue(backing.wake(2, now: 0))
    XCTAssertEqual(backing.select(now: 0), 1)

    withUnsafeMutablePointer(to: &backing) { state in
      var cpu = DirectSwitchCPUHandle<DirectSwitchHarness>(state: state)
      guard let firstWait = cpu.waitForService(77, now: 1)
      else { return XCTFail("the receiver did not park") }
      XCTAssertTrue(cpu.withdraw(firstWait, now: 2, end: .deadline))
      XCTAssertEqual(
        state.pointee.terminalEvents,
        [DirectSwitchHarness.TerminalEvent(thread: 1, end: .deadline)])

      XCTAssertEqual(cpu.select(now: 3), 1)
      guard let wait = cpu.waitForService(77, now: 4)
      else { return XCTFail("the receiver did not park again") }
      XCTAssertEqual(cpu.select(now: 5), 2)
      guard let loan = cpu.call(77, waiting: wait, now: 6, deliver: { true })
      else { return XCTFail("the call did not switch") }
      XCTAssertTrue(cpu.revoke(loan, now: 7, end: .cancelled))
      XCTAssertEqual(
        state.pointee.terminalEvents,
        [
          DirectSwitchHarness.TerminalEvent(thread: 1, end: .deadline),
          DirectSwitchHarness.TerminalEvent(thread: 2, end: .cancelled),
        ])
    }
  }
}
