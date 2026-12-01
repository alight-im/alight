import XCTest

@testable import TarwinSecurity

final class CpuMitigationTableTests: XCTestCase {
  func testSeedTableCoversDocumentedX64Lines() {
    let table = seedMitigationTable(train: 26)
    // An Intel family 6 model within the covered range resolves.
    let model = table.model(for: .x64(vendor: x64VendorIntel, family: 6, model: 0x9A, stepping: 0))
    XCTAssertNotNil(model)
    XCTAssertTrue(model!.required.contains(.branchHistoryClearOnEntry))
    XCTAssertTrue(model!.required.contains(.processPredictorBarrier))
    XCTAssertTrue(model!.vulnerableToSiblingLeak)
    // An AMD family 0x19 CPU resolves; an unknown family does not.
    XCTAssertNotNil(
      table.model(for: .x64(vendor: x64VendorAMD, family: 0x19, model: 0x21, stepping: 0)))
    XCTAssertNil(table.model(for: .x64(vendor: x64VendorAMD, family: 0x15, model: 0, stepping: 0)))
  }

  func testUnknownCpuIsUnsupportedNeverWeakened() {
    let table = seedMitigationTable(train: 26)
    // No rv64 rows ship in the seed: any rv64 CPU is unsupported.
    XCTAssertNil(table.model(for: .rv64(vendor: 0x489, architecture: 1, implementation: 1)))
    // An aarch64 part with no row is unsupported.
    XCTAssertNil(
      table.model(for: .aarch64(implementer: 0x41, part: 0x999, variant: 0, revision: 0)))
  }

  func testModelRangeAndSteppingPinning() {
    let wide = CpuMitigationRow(
      architecture: .x64,
      x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: 0xA0, x64ModelHigh: 0xAF,
      required: [.processPredictorBarrier], vulnerableToSiblingLeak: false)
    let pinned = CpuMitigationRow(
      architecture: .x64,
      x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: 0xA5, x64Stepping: 3,
      required: [.processPredictorBarrier, .returnStackFill], vulnerableToSiblingLeak: true)
    let table = CpuMitigationTable(train: 26, rows: [pinned, wide])
    // Stepping 3 of model 0xA5 takes the tighter first row.
    let hit = table.model(
      for: .x64(vendor: x64VendorIntel, family: 6, model: 0xA5, stepping: 3))!
    XCTAssertTrue(hit.required.contains(.returnStackFill))
    XCTAssertTrue(hit.vulnerableToSiblingLeak)
    // Other steppings fall through to the range row.
    let range = table.model(
      for: .x64(vendor: x64VendorIntel, family: 6, model: 0xA5, stepping: 1))!
    XCTAssertFalse(range.required.contains(.returnStackFill))
    // Outside the range there is no match at all.
    XCTAssertNil(
      table.model(for: .x64(vendor: x64VendorIntel, family: 6, model: 0xB0, stepping: 0)))
  }

  func testArmVariantAndRevisionPinning() {
    let anyRevision = CpuMitigationRow(
      architecture: .aarch64,
      armImplementer: 0x41, armPart: 0xD0C,
      required: [.branchHistoryClearOnEntry], vulnerableToSiblingLeak: false)
    let table = CpuMitigationTable(train: 26, rows: [anyRevision])
    XCTAssertNotNil(
      table.model(for: .aarch64(implementer: 0x41, part: 0xD0C, variant: 1, revision: 2)))
    XCTAssertNil(
      table.model(for: .aarch64(implementer: 0x42, part: 0xD0C, variant: 1, revision: 2)))
  }

  func testTableOfAnotherTrainIsNeverConsulted() {
    let table = seedMitigationTable(train: 26)
    let id = CpuModelIdentifier.x64(vendor: x64VendorIntel, family: 6, model: 0x9A, stepping: 0)
    XCTAssertNotNil(table.model(for: id, runningTrain: 26))
    XCTAssertNil(table.model(for: id, runningTrain: 27))
    XCTAssertNil(table.model(for: id, runningTrain: 25))
  }

  func testResolvedModelDrivesCompleteMitigationCheck() {
    let table = seedMitigationTable(train: 26)
    let model = table.model(
      for: .x64(vendor: x64VendorIntel, family: 6, model: 0x9A, stepping: 0), runningTrain: 26)!
    // Everything the row requires plus mandatory index masking and core
    // scheduling on a sibling-leak model must be active.
    XCTAssertFalse(mitigationsComplete(model, active: model.required))
    var active = model.required.union(.userIndexMasking)
    XCTAssertFalse(mitigationsComplete(model, active: active))
    active.insert(.coreScheduling)
    XCTAssertTrue(mitigationsComplete(model, active: active))
  }
}
