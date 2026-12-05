import XCTest

@testable import HostedConformance

final class BootRecoveryExecutionTests: XCTestCase {
  func testRecoveryReinstallationRepairAndPowerCutsHold() {
    guard let kase = allHostedCases().first(where: { $0.key == "boot.recovery" }) else {
      XCTFail("no boot.recovery case in the registry")
      return
    }
    let result = HostedRunner().run(kase)
    XCTAssertEqual(
      result.outcome.status, .pass, "recovery wrong: \(result.outcome.summary)")
    XCTAssertEqual(
      result.outcome.rows.last,
      "boot-update-behavior\trecovery\tcompleted-passed")
    XCTAssertTrue(
      result.outcome.rows.contains(
        "boot-recovery\tpower-cut-reinstall-atomicity\tcompleted-passed"))
    XCTAssertTrue(
      result.outcome.rows.contains(
        "boot-recovery\trepair-writes-only-damage\tcompleted-passed"))
  }
}
