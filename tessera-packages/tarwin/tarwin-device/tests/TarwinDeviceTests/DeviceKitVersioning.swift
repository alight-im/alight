import TarwinDeviceKit
import XCTest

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
}
