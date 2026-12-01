import TarwinDeviceKit
import XCTest

final class DriverUpdateCoordinatorTests: XCTestCase {
  private func offer(_ version: String, api: DriverAPIVersion? = nil) -> DriverUpdateOffer {
    DriverUpdateOffer(
      package: "com.tessera.virtio-block", driver: "VirtioBlock", version: version,
      packageDigest: 99, driverAPI: api ?? DriverAPIVersion(year: 26, month: 11)!)
  }

  func testIdlePointIsContinuousAndExactlyOneHundredMilliseconds() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.install(offer("2"), currentVersion: "1", outstandingRequests: 1, at: 1_000))
    XCTAssertNil(c.outstandingRequests(0, at: 1_010))
    XCTAssertNil(c.idleTimer(at: 1_109))
    let instruction = c.idleTimer(at: 1_110)
    XCTAssertEqual(instruction?.offer.version, "2")
    XCTAssertEqual(instruction?.stopReason, .update)
    XCTAssertTrue(instruction?.zeroRestartState == true)
  }

  func testRepeatedZeroDoesNotRestartAndNonzeroDoesRestartIdleInterval() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.install(offer("2"), currentVersion: "1", outstandingRequests: 1, at: 0))
    XCTAssertNil(c.outstandingRequests(0, at: 10))
    XCTAssertNil(c.outstandingRequests(0, at: 50))
    XCTAssertNil(c.outstandingRequests(3, at: 100))
    XCTAssertNil(c.outstandingRequests(0, at: 120))
    XCTAssertNil(c.idleTimer(at: 219))
    XCTAssertNotNil(c.idleTimer(at: 220))
  }

  func testSameVersionKeepsRestartStateAndInstallWhileAlreadyIdleStartsAtOnce() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.install(offer("1"), currentVersion: "1", outstandingRequests: 1, at: 0))
    XCTAssertNil(c.outstandingRequests(0, at: 10))
    // A superseding same-version installation uses the already continuous idle
    // interval; at 110 ms it reaches the section 8.8 point immediately.
    let instruction = c.install(offer("1"), currentVersion: "1", outstandingRequests: 0, at: 110)
    XCTAssertEqual(instruction?.offer.version, "1")
    XCTAssertFalse(instruction?.zeroRestartState == true)
  }

  func testLatestInstallationSupersedesPendingOffer() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.install(offer("2"), currentVersion: "1", outstandingRequests: 1, at: 0))
    XCTAssertNil(c.outstandingRequests(0, at: 10))
    XCTAssertNil(c.install(offer("3"), currentVersion: "1", outstandingRequests: 0, at: 20))
    let instruction = c.idleTimer(at: 110)
    XCTAssertEqual(instruction?.offer.version, "3")
  }

  func testNewOfferDuringReplacementGetsNoReplacementTimeAsIdleTime() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.outstandingRequests(0, at: 0))
    let first = c.install(offer("2"), currentVersion: "1", outstandingRequests: 0, at: 100)
    XCTAssertNotNil(first)
    // The first replacement is in flight. A newer offer installed during it
    // must wait for a new continuous idle interval after that replacement.
    XCTAssertNil(c.install(offer("3"), currentVersion: "2", outstandingRequests: 0, at: 150))
    XCTAssertNil(c.idleTimer(at: 249))
    XCTAssertNil(c.replacementFinished(outstandingRequests: 0, at: 250))
    XCTAssertNil(c.idleTimer(at: 349))
    let second = c.idleTimer(at: 350)
    XCTAssertEqual(second?.offer.version, "3")
  }

  func testOutstandingRequestsAtReplacementEndPreventTheNextIdlePoint() {
    var c = DriverUpdateCoordinator()
    XCTAssertNil(c.outstandingRequests(0, at: 0))
    XCTAssertNotNil(c.install(offer("2"), currentVersion: "1", outstandingRequests: 0, at: 100))
    XCTAssertNil(c.install(offer("3"), currentVersion: "2", outstandingRequests: 0, at: 150))
    XCTAssertNil(c.replacementFinished(outstandingRequests: 2, at: 200))
    XCTAssertNil(c.idleTimer(at: 1_000))
    XCTAssertNil(c.outstandingRequests(0, at: 1_010))
    XCTAssertNil(c.idleTimer(at: 1_109))
    XCTAssertEqual(c.idleTimer(at: 1_110)?.offer.version, "3")
  }
}
