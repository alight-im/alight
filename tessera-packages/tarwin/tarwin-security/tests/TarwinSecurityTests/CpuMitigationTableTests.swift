import XCTest

@testable import TarwinSecurity

private func mitigationTable(train: UInt32 = 26, rows: [CpuMitigationRow]) -> CpuMitigationTable {
  var table = CpuMitigationTable(train: train)
  for row in rows { XCTAssertTrue(table.append(row)) }
  return table
}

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
    // A commercial rv64 vendor has no row: its CPUs are unsupported.
    XCTAssertNil(table.model(for: .rv64(vendor: 0x489, architecture: 1, implementation: 1)))
    // An aarch64 part with no row is unsupported, as is a listed part number
    // under another implementer.
    XCTAssertNil(
      table.model(for: .aarch64(implementer: 0x41, part: 0x999, variant: 0, revision: 0)))
    XCTAssertNil(
      table.model(for: .aarch64(implementer: 0x42, part: 0xD0B, variant: 0, revision: 0)))
    // An x64 vendor the table does not name is unsupported.
    XCTAssertNil(table.model(for: .x64(vendor: 0x6F67_7948, family: 6, model: 0x9A, stepping: 0)))
  }

  func testEveryResolvedSeedModelRequiresTheWholeUserBoundary() {
    let table = seedMitigationTable(train: 26)
    let boundary: SpeculativeMitigations = [
      .branchHistoryClearOnEntry, .enhancedBranchIsolation, .returnStackFill,
      .processPredictorBarrier, .userIndexMasking, .guestEntryFlush, .guestExitFlush,
    ]
    let cpus: [CpuModelIdentifier] = [
      .x64(vendor: x64VendorIntel, family: 6, model: 0x55, stepping: 7),
      .x64(vendor: x64VendorAMD, family: 0x1A, model: 0x44, stepping: 0),
      .aarch64(implementer: 0x41, part: 0xD49, variant: 0, revision: 3),
      .aarch64(implementer: 0xC0, part: 0xAC3, variant: 0, revision: 0),
      .aarch64(implementer: 0x00, part: 0x051, variant: 0, revision: 0),
      .rv64(vendor: 0, architecture: 0x0008_0200, implementation: 0x0008_0200),
    ]
    for cpu in cpus {
      guard let model = table.model(for: cpu) else {
        XCTFail("no row for \(cpu)")
        continue
      }
      XCTAssertTrue(model.required.isSuperset(of: boundary), "\(cpu)")
      // Leaving any one class inactive is an incomplete CPU.
      for bit in 0..<7 {
        let missing = boundary.subtracting(SpeculativeMitigations(rawValue: 1 << UInt64(bit)))
        XCTAssertFalse(mitigationsComplete(model, active: missing.union(.coreScheduling)))
      }
    }
  }

  func testThreadedCoresRequireCoreSchedulingAndSingleThreadedOnesDoNot() {
    let table = seedMitigationTable(train: 26)
    let everything = SpeculativeMitigations(rawValue: 0x7F)
    // Neoverse E1 runs two threads per core; Neoverse N1 runs one.
    let threaded = table.model(
      for: .aarch64(implementer: 0x41, part: 0xD4A, variant: 1, revision: 1))!
    let single = table.model(
      for: .aarch64(implementer: 0x41, part: 0xD0C, variant: 4, revision: 1))!
    XCTAssertFalse(mitigationsComplete(threaded, active: everything))
    XCTAssertTrue(mitigationsComplete(threaded, active: everything.union(.coreScheduling)))
    XCTAssertTrue(mitigationsComplete(single, active: everything))
    XCTAssertFalse(siblingPairAllowed(model: threaded, firstJob: 1, secondJob: 2))
    XCTAssertTrue(siblingPairAllowed(model: single, firstJob: 1, secondJob: 2))
  }

  func testRiscvRowsMatchPinnedFieldsAndTreatUnpinnedOnesAsAny() {
    let line = CpuMitigationRow(
      architecture: .rv64, rvVendor: 0x489, rvArchitecture: 0x8000_0000_0000_0007,
      required: [.branchHistoryClearOnEntry], vulnerableToSiblingLeak: false)
    let table = mitigationTable(rows: [line])
    XCTAssertNotNil(
      table.model(
        for: .rv64(vendor: 0x489, architecture: 0x8000_0000_0000_0007, implementation: 0x2021_0001)))
    XCTAssertNotNil(
      table.model(
        for: .rv64(vendor: 0x489, architecture: 0x8000_0000_0000_0007, implementation: 9)))
    XCTAssertNil(
      table.model(for: .rv64(vendor: 0x489, architecture: 1, implementation: 0x2021_0001)))
    XCTAssertNil(
      table.model(
        for: .rv64(vendor: 0x5B7, architecture: 0x8000_0000_0000_0007, implementation: 9)))
    // A vendor is always pinned: a row without one matches nothing.
    let unpinned = mitigationTable(rows: [
      CpuMitigationRow(
        architecture: .rv64, required: [.branchHistoryClearOnEntry],
        vulnerableToSiblingLeak: false)
    ])
    XCTAssertNil(unpinned.model(for: .rv64(vendor: 0, architecture: 0, implementation: 0)))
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
    let table = mitigationTable(rows: [pinned, wide])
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
    let table = mitigationTable(rows: [anyRevision])
    XCTAssertNotNil(
      table.model(for: .aarch64(implementer: 0x41, part: 0xD0C, variant: 1, revision: 2)))
    XCTAssertNil(
      table.model(for: .aarch64(implementer: 0x42, part: 0xD0C, variant: 1, revision: 2)))
  }

  func testFixedCapacityIsExactAndOverflowIsRejected() {
    var table = CpuMitigationTable(train: 26)
    for model in 0..<CpuMitigationTable.rowCapacity {
      XCTAssertTrue(
        table.append(
          CpuMitigationRow(
            architecture: .x64,
            x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: UInt32(model),
            required: [.processPredictorBarrier], vulnerableToSiblingLeak: false)))
    }
    XCTAssertEqual(table.rowCount, CpuMitigationTable.rowCapacity)
    XCTAssertFalse(
      table.append(
        CpuMitigationRow(
          architecture: .x64,
          x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: 0xff,
          required: [.processPredictorBarrier], vulnerableToSiblingLeak: false)))
    XCTAssertEqual(table.rowCount, CpuMitigationTable.rowCapacity)
    XCTAssertEqual(table.row(at: 0)?.x64ModelLow, 0)
    XCTAssertEqual(table.row(at: CpuMitigationTable.rowCapacity - 1)?.x64ModelLow, UInt32(CpuMitigationTable.rowCapacity - 1))
    XCTAssertNil(table.row(at: CpuMitigationTable.rowCapacity))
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
