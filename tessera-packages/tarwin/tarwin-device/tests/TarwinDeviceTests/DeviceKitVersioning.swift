import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DriverAPIVersioningTests: XCTestCase {
  private func version(_ year: UInt16, _ month: UInt16) -> DriverAPIVersion {
    DriverAPIVersion(year: year, month: month)!
  }

  func testTwelveVersionWindowCrossesYearBoundaryExactly() {
    let end = version(28, 2)
    XCTAssertEqual(admitDriverAPI(version(27, 3), windowEnd: end), .admit)
    XCTAssertEqual(admitDriverAPI(version(28, 2), windowEnd: end), .admit)
    XCTAssertEqual(admitDriverAPI(version(27, 2), windowEnd: end), .refuseOutsideWindow)
    XCTAssertEqual(admitDriverAPI(version(28, 3), windowEnd: end), .refuseOutsideWindow)
  }

  func testFirstDriverAPIVersionIsExact() {
    XCTAssertNil(DriverAPIVersion(year: 25, month: 12))
    XCTAssertNil(DriverAPIVersion(year: 26, month: 10))
    XCTAssertNil(DriverAPIVersion(year: 100, month: 1))
    XCTAssertNotNil(DriverAPIVersion(year: 26, month: 11))
    XCTAssertNil(DriverAPIVersion(text: "26.10"))
  }

  func testTrainUpdateReportsEveryRequiredDriverOutsideTheNewWindow() {
    let oldA = RequiredDriverAPI(package: "a", driver: "storage", version: version(26, 12))
    let oldB = RequiredDriverAPI(package: "b", driver: "display", version: version(27, 2))
    let current = RequiredDriverAPI(package: "c", driver: "network", version: version(27, 3))
    XCTAssertEqual(
      admitTrainUpdate(requiredDrivers: [oldA, oldB, current], newWindowEnd: version(28, 2)),
      .blocked([oldA, oldB]))
    XCTAssertEqual(
      admitTrainUpdate(requiredDrivers: [current], newWindowEnd: version(28, 2)), .allow)
  }

  func testSunsetNotificationIsExactlyThreeMonthlyTrainsBeforeWindowExit() {
    let schedule = DriverAPISunsetSchedule(target: version(26, 11))!
    XCTAssertEqual(schedule.makerNotification, version(27, 8))
    XCTAssertEqual(schedule.leavesWindow, version(27, 11))
    XCTAssertEqual(schedule.phase(at: version(27, 7)), .beforeNotice)
    XCTAssertEqual(schedule.phase(at: version(27, 8)), .noticeMonth)
    XCTAssertEqual(schedule.phase(at: version(27, 10)), .afterNoticeBeforeExit)
    XCTAssertEqual(schedule.phase(at: version(27, 11)), .outsideWindow)

    // The calculation crosses year boundaries rather than comparing month
    // numbers in isolation.
    let december = DriverAPISunsetSchedule(target: version(26, 12))!
    XCTAssertEqual(december.makerNotification, version(27, 9))
    XCTAssertEqual(december.leavesWindow, version(27, 12))
    XCTAssertEqual(december.phase(at: version(27, 11)), .afterNoticeBeforeExit)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// Sunset scheduling is constant-time calendar arithmetic. Evaluating a
  /// larger batch must scale with the number of requested schedules, never
  /// with the square of that batch or with version-history length.
  func testSunsetScheduleBenchmarkIsLinearInRequestedWork() {
    func measure(_ iterations: Int) -> UInt64 {
      var observed = 0
      let start = Self.nanoseconds()
      for index in 0..<iterations {
        let target = version(UInt16(27 + (index % 60)), UInt16(index % 12 + 1))
        guard let schedule = DriverAPISunsetSchedule(target: target) else { continue }
        if schedule.phase(at: schedule.makerNotification) == .noticeMonth { observed += 1 }
      }
      XCTAssertEqual(observed, iterations)
      return Self.nanoseconds() - start
    }

    let small = measure(2_000)
    let large = measure(16_000)
    print("driver API sunset benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 2_000_000,
      "sunset scheduling grew faster than the requested number of schedules")
  }
}
