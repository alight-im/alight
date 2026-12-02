import XCTest

@testable import TarwinObjectCoverage

final class ObjectCoverageTests: XCTestCase {
  func testBehavioralProbePassesTheSealedPopulation() {
    let report = ObjectCoverageReport()
    XCTAssertTrue(report.healthy)
    XCTAssertEqual(report.typeOutcomes.count, ObjectCoveragePopulation.types.count)
    XCTAssertEqual(report.rightOutcomes.count, ObjectCoveragePopulation.rights.count)
    XCTAssertEqual(report.signalOutcomes.count, ObjectCoveragePopulation.signals.count)
  }

  func testRenderIsTheStrictCoveragePrefixAndReflectsBehavioralRows() {
    let report = ObjectCoverageReport()
    let text = report.render(
      collection: "00000000-0000-0000-0000-000000000001", arch: "x64", build: "build")
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    XCTAssertEqual(lines.first, "tarwin-object-coverage\tv1\t26.11.1")
    XCTAssertTrue(lines.contains("collection\t00000000-0000-0000-0000-000000000001"))
    XCTAssertTrue(lines.contains("key\tobjects.types-rights-signals"))
    XCTAssertTrue(lines.contains("arch\tx64"))
    XCTAssertTrue(lines.contains("build\tbuild"))
    XCTAssertTrue(lines.contains("object-type\t0\tdefined-pass"))
    XCTAssertTrue(lines.contains("object-type\t17\treserved-rejected"))
    XCTAssertTrue(lines.contains("object-type\t18\treserved-rejected"))
    for bit in ObjectCoveragePopulation.rights {
      XCTAssertTrue(lines.contains("object-right\t\(bit)\tenforced"))
    }
    for bit in ObjectCoveragePopulation.signals {
      XCTAssertTrue(lines.contains("object-signal\t\(bit)\tobserved"))
    }
    XCTAssertEqual(lines.dropLast().last, "end\ttarwin-object-coverage")
  }
}
