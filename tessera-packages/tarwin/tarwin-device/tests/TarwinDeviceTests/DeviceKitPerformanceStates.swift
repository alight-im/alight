import TarwinDeviceKit
import XCTest

final class DeviceKitPerformanceStatesTests: XCTestCase {
  private let points = [OperatingPoint(level: 100), OperatingPoint(level: 300), OperatingPoint(level: 500)]

  func testSelectsHighestAdmissiblePoint() {
    XCTAssertEqual(
      selectOperatingPoint(published: points, policyCeiling: 400, thermalCap: 500),
      .select(OperatingPoint(level: 300)))
    XCTAssertEqual(
      selectOperatingPoint(published: points, policyCeiling: 500, thermalCap: 500),
      .select(OperatingPoint(level: 500)))
  }

  func testThermalCapTightensBelowPolicy() {
    XCTAssertEqual(
      selectOperatingPoint(published: points, policyCeiling: 500, thermalCap: 250),
      .select(OperatingPoint(level: 100)))
  }

  func testPolicyTightensBelowThermalCap() {
    XCTAssertEqual(
      selectOperatingPoint(published: points, policyCeiling: 99, thermalCap: 500),
      // Even the lowest point exceeds the policy ceiling: the device cannot
      // run slower than its slowest published point.
      .select(OperatingPoint(level: 100)))
  }

  func testExactCeilingAdmitsThePoint() {
    XCTAssertEqual(
      selectOperatingPoint(published: points, policyCeiling: 300, thermalCap: 300),
      .select(OperatingPoint(level: 300)))
  }

  func testUnsortedPublicationSelectsByLevelNotOrder() {
    let shuffled = [OperatingPoint(level: 500), OperatingPoint(level: 100), OperatingPoint(level: 300)]
    XCTAssertEqual(
      selectOperatingPoint(published: shuffled, policyCeiling: 400, thermalCap: 500),
      .select(OperatingPoint(level: 300)))
  }

  func testEmptyPublicationHasNoSelection() {
    XCTAssertEqual(
      selectOperatingPoint(published: [], policyCeiling: 500, thermalCap: 500),
      .noPublishedPoints)
  }

  func testDuplicateLevelsAreAmbiguous() {
    let duplicate = [OperatingPoint(level: 100), OperatingPoint(level: 100)]
    XCTAssertEqual(
      selectOperatingPoint(published: duplicate, policyCeiling: 500, thermalCap: 500),
      .ambiguousPublication)
  }
}
