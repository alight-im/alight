import TarwinDeviceKit
import XCTest

final class DriverAPIVersioningTests: XCTestCase {
  private func version(_ year: UInt16, _ month: UInt16) -> DriverAPIVersion {
    DriverAPIVersion(year: year, month: month)!
  }

  func testTwelveVersionWindowCrossesYearBoundaryExactly() {
    let end = version(27, 2)
    XCTAssertEqual(admitDriverAPI(version(26, 3), windowEnd: end), .admit)
    XCTAssertEqual(admitDriverAPI(version(27, 2), windowEnd: end), .admit)
    XCTAssertEqual(admitDriverAPI(version(26, 2), windowEnd: end), .refuseOutsideWindow)
    XCTAssertEqual(admitDriverAPI(version(27, 3), windowEnd: end), .refuseOutsideWindow)
  }

  func testTrainUpdateReportsEveryRequiredDriverOutsideTheNewWindow() {
    let oldA = RequiredDriverAPI(package: "a", driver: "storage", version: version(26, 1))
    let oldB = RequiredDriverAPI(package: "b", driver: "display", version: version(26, 2))
    let current = RequiredDriverAPI(package: "c", driver: "network", version: version(26, 3))
    XCTAssertEqual(
      admitTrainUpdate(requiredDrivers: [oldA, oldB, current], newWindowEnd: version(27, 2)),
      .blocked([oldA, oldB]))
    XCTAssertEqual(
      admitTrainUpdate(requiredDrivers: [current], newWindowEnd: version(27, 2)), .allow)
  }
}
