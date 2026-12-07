import TarwinPower
import XCTest

final class GPIOPowerOffPulseTests: XCTestCase {
  func testPulseDrivesActiveInactiveActiveThenTimesOutAtExactDeadlines() {
    var pulse = SystemPowerGPIOPulse(
      activeDelayMilliseconds: 20, inactiveDelayMilliseconds: 30, timeoutMilliseconds: 40)
    let first = pulse.begin(at: 1_000)
    XCTAssertEqual(first.drive, .active)
    XCTAssertEqual(first.nextDeadline, 20_001_000)
    XCTAssertFalse(first.timedOut)

    let second = pulse.advance()
    XCTAssertEqual(second?.drive, .inactive)
    XCTAssertEqual(second?.nextDeadline, 50_001_000)
    XCTAssertEqual(second?.timedOut, false)

    let third = pulse.advance()
    XCTAssertEqual(third?.drive, .active)
    XCTAssertEqual(third?.nextDeadline, 90_001_000)
    XCTAssertEqual(third?.timedOut, false)

    let timeout = pulse.advance()
    XCTAssertNil(timeout?.drive)
    XCTAssertNil(timeout?.nextDeadline)
    XCTAssertEqual(timeout?.timedOut, true)
    XCTAssertTrue(pulse.timedOut)
    XCTAssertNil(pulse.advance())
  }

  func testZeroDelaysStillPreserveEveryEdgeAndTimeoutStep() {
    var pulse = SystemPowerGPIOPulse(
      activeDelayMilliseconds: 0, inactiveDelayMilliseconds: 0, timeoutMilliseconds: 0)
    XCTAssertEqual(pulse.begin(at: 7).nextDeadline, 7)
    XCTAssertEqual(pulse.advance()?.drive, .inactive)
    XCTAssertEqual(pulse.advance()?.drive, .active)
    XCTAssertEqual(pulse.advance()?.timedOut, true)
  }

  func testDeadlineAdditionSaturatesRatherThanWrapping() {
    var pulse = SystemPowerGPIOPulse(
      activeDelayMilliseconds: .max, inactiveDelayMilliseconds: 0, timeoutMilliseconds: 0)
    XCTAssertEqual(pulse.begin(at: .max).nextDeadline, .max)
  }
}
