import TarwinObject
import XCTest

@testable import TarwinObjectCoverage

final class ObjectCoverageTests: XCTestCase {
  func testPopulationIsTheCompleteObjectRightAndSignalNumbering() {
    XCTAssertEqual(ObjectCoveragePopulation.types.count, 257)
    XCTAssertEqual(ObjectCoveragePopulation.types.first, 0)
    XCTAssertEqual(ObjectCoveragePopulation.types.last, 256)
    XCTAssertEqual(ObjectCoveragePopulation.rights, Array(0...63))
    XCTAssertEqual(ObjectCoveragePopulation.signals, Array(0...31))
    XCTAssertEqual(ObjectCoveragePopulation.expectedTypeOutcome(33), "reserved-rejected")
    XCTAssertEqual(ObjectCoveragePopulation.expectedTypeOutcome(255), "reserved-rejected")
    XCTAssertEqual(ObjectCoveragePopulation.expectedTypeOutcome(256), "unknown-rejected")
    XCTAssertEqual(ObjectCoveragePopulation.expectedRightOutcome(0), "enforced")
    XCTAssertEqual(ObjectCoveragePopulation.expectedRightOutcome(15), "enforced")
    XCTAssertEqual(ObjectCoveragePopulation.expectedRightOutcome(16), "enforced")
    XCTAssertEqual(ObjectCoveragePopulation.expectedRightOutcome(31), "enforced")
    XCTAssertEqual(ObjectCoveragePopulation.expectedRightOutcome(32), "reserved-rejected")
    XCTAssertEqual(ObjectCoveragePopulation.expectedRightOutcome(63), "reserved-rejected")
    XCTAssertEqual(ObjectCoveragePopulation.expectedSignalOutcome(7), "undefined-rejected")
    XCTAssertEqual(ObjectCoveragePopulation.expectedSignalOutcome(15), "undefined-rejected")
    XCTAssertEqual(ObjectCoveragePopulation.expectedSignalOutcome(16), "reserved-rejected")
    XCTAssertEqual(ObjectCoveragePopulation.expectedSignalOutcome(23), "reserved-rejected")
    XCTAssertEqual(ObjectCoveragePopulation.expectedSignalOutcome(24), "observed")
  }

  func testRightRowsProveTypeSpecificEnforcementAndReservedRejection() {
    XCTAssertEqual(objectRightOutcome(bit: 0), "enforced")
    XCTAssertEqual(objectRightOutcome(bit: 15), "enforced")
    XCTAssertEqual(objectRightOutcome(bit: 16), "enforced")
    XCTAssertEqual(objectRightOutcome(bit: 31), "enforced")
    XCTAssertEqual(objectRightOutcome(bit: 32), "reserved-rejected")
    XCTAssertEqual(objectRightOutcome(bit: 63), "reserved-rejected")
  }

  func testSignalRowsProveBothDeliveryAndKindSpecificRefusal() {
    XCTAssertEqual(objectSignalOutcome(bit: 0), "observed")
    XCTAssertEqual(objectSignalOutcome(bit: 6), "observed")
    XCTAssertEqual(objectSignalOutcome(bit: 7), "undefined-rejected")
    XCTAssertEqual(objectSignalOutcome(bit: 16), "reserved-rejected")
    XCTAssertEqual(objectSignalOutcome(bit: 31), "observed")
    XCTAssertTrue(objectSignalRefused(kind: TarwinKind.event, bit: 0))
    XCTAssertTrue(objectSignalObserved(kind: TarwinKind.port, bit: 0))
  }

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
    XCTAssertTrue(lines.contains("object-type\t33\treserved-rejected"))
    XCTAssertTrue(lines.contains("object-type\t255\treserved-rejected"))
    XCTAssertTrue(lines.contains("object-type\t256\tunknown-rejected"))
    for bit in ObjectCoveragePopulation.rights {
      XCTAssertTrue(lines.contains(
        "object-right\t\(bit)\t\(ObjectCoveragePopulation.expectedRightOutcome(bit))"))
    }
    for bit in ObjectCoveragePopulation.signals {
      XCTAssertTrue(lines.contains(
        "object-signal\t\(bit)\t\(ObjectCoveragePopulation.expectedSignalOutcome(bit))"))
    }
    XCTAssertEqual(lines.dropLast().last, "end\ttarwin-object-coverage")
  }
}
