import XCTest

@testable import HostedConformance

final class BootLiveUpdateExecutionTests: XCTestCase {
  func testLiveUpdateActivationAndFailureDispositionsHold() {
    guard let kase = allHostedCases().first(where: { $0.key == "boot.live-update" }) else {
      XCTFail("no boot.live-update case in the registry")
      return
    }
    let result = HostedRunner().run(kase)
    XCTAssertEqual(
      result.outcome.status, .pass, "live update wrong: \(result.outcome.summary)")
    XCTAssertEqual(
      result.outcome.rows.last,
      "boot-update-behavior\tlive-update\tcompleted-passed")
    XCTAssertTrue(
      result.outcome.rows.contains(
        "boot-live-update\tmeasured-activation-and-retirement\tcompleted-passed"))
  }
}
