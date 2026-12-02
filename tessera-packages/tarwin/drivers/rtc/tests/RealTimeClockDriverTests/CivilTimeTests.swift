import Foundation
import RealTimeClockDriver
import XCTest

/// Parity with Foundation's Gregorian calendar.
final class CivilTimeTests: XCTestCase {
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }

  func testAgreesWithFoundationAcrossFiveCenturies() throws {
    // A stride coprime to the day, the week and the four-year cycle visits
    // every month length, leap rule and time of day.
    var instant: Int64 = -2_208_988_800  // 1900
    let end: Int64 = 13_569_465_600  // 2400
    var checked = 0
    while instant < end {
      let civil = try XCTUnwrap(CivilTime(unixSeconds: instant))
      let parts = calendar.dateComponents(
        [.year, .month, .day, .hour, .minute, .second, .weekday],
        from: Date(timeIntervalSince1970: TimeInterval(instant)))
      XCTAssertEqual(
        [civil.year, civil.month, civil.day, civil.hour, civil.minute, civil.second, civil.weekday],
        [parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!, parts.weekday!],
        "at \(instant)")
      XCTAssertEqual(civil.unixSeconds, instant)
      instant += 86_400 * 13 + 3_607
      checked += 1
    }
    XCTAssertGreaterThan(checked, 10_000)
  }

  func testFieldsOutsideTheCalendarAreRefused() {
    XCTAssertNotNil(CivilTime(year: 2028, month: 2, day: 29, hour: 0, minute: 0, second: 0))
    XCTAssertNil(CivilTime(year: 2027, month: 2, day: 29, hour: 0, minute: 0, second: 0))
    XCTAssertNil(CivilTime(year: 2100, month: 2, day: 29, hour: 0, minute: 0, second: 0))
    XCTAssertNotNil(CivilTime(year: 2400, month: 2, day: 29, hour: 0, minute: 0, second: 0))
    XCTAssertNil(CivilTime(year: 2030, month: 4, day: 31, hour: 0, minute: 0, second: 0))
    XCTAssertNil(CivilTime(year: 2030, month: 13, day: 1, hour: 0, minute: 0, second: 0))
    XCTAssertNil(CivilTime(year: 2030, month: 1, day: 0, hour: 0, minute: 0, second: 0))
    XCTAssertNil(CivilTime(year: 2030, month: 1, day: 1, hour: 24, minute: 0, second: 0))
    XCTAssertNil(CivilTime(year: 2030, month: 1, day: 1, hour: 0, minute: 60, second: 0))
    XCTAssertNil(CivilTime(year: 2030, month: 1, day: 1, hour: 0, minute: 0, second: 60))
    XCTAssertNil(CivilTime(unixSeconds: 253_402_300_800))
    XCTAssertNil(CivilTime(unixSeconds: .min))
  }

  /// Conversion is constant-time arithmetic: prints its cost, and checks only
  /// that far dates cost what near ones do.
  func testConversionCostDoesNotDependOnTheDate() {
    func cost(from start: Int64) -> Double {
      let clock = ContinuousClock()
      var sum: Int64 = 0
      let elapsed = clock.measure {
        for offset in 0..<Int64(300_000) {
          if let civil = CivilTime(unixSeconds: start + offset * 7919) { sum &+= civil.unixSeconds }
        }
      }
      XCTAssertNotEqual(sum, 0)
      return Double(elapsed.components.attoseconds) * 1e-18 + Double(elapsed.components.seconds)
    }
    _ = cost(from: 0)
    let near = cost(from: 0)
    let far = cost(from: 200_000_000_000)
    print("civil time round trip: \(Int(near / 300_000 * 1e9)) ns near 1970, \(Int(far / 300_000 * 1e9)) ns near year 8300")
    XCTAssertLessThan(far, near * 3 + 0.05)
  }
}
