import HostedConformance
import XCTest

final class BootSoftRebootExecutionTests: XCTestCase {
  func testSoftRebootEntryAndArrivalHold() {
    guard let kase = allHostedCases().first(where: { $0.key == "boot.soft-reboot" }) else {
      XCTFail("no boot.soft-reboot case in the registry")
      return
    }
    let result = HostedRunner().run(kase)
    XCTAssertEqual(
      result.outcome.status, .pass, "soft reboot wrong: \(result.outcome.summary)")
    XCTAssertEqual(
      result.outcome.rows,
      ["boot-update-behavior\tsoft-reboot\tcompleted-passed"])
  }
}
