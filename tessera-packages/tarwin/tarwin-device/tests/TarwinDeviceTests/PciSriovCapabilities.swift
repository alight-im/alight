import TarwinDevice
import TarwinDeviceKit
import XCTest

final class PciSriovCapabilitiesTests: XCTestCase {
  private func header(_ next: UInt32 = 0, version: UInt32 = 1) -> UInt32 {
    0x0010 | version << 16 | next << 20
  }

  private func validSpace(next: UInt32 = 0) -> [UInt32: UInt32] {
    var words: [UInt32: UInt32] = [0x100: header(next)]
    words[0x104] = 0x2  // ARI Capable Hierarchy Preserved, no migration.
    words[0x108] = 0x10  // ARI Capable Hierarchy enabled, no stale status.
    words[0x10c] = 4 | 4 << 16  // InitialVFs == TotalVFs == 4.
    words[0x110] = 0  // NumVFs zero while disabled; dependency link function zero.
    words[0x114] = 0x10 | 2 << 16  // First VF Offset 16, VF Stride 2.
    words[0x118] = 0x1042 << 16  // VF Device ID, low half reserved zero.
    words[0x11c] = 0x11  // 4 KiB and 64 KiB page sizes.
    words[0x120] = 0  // System Page Size not programmed while VFs are disabled.
    for offset in stride(from: UInt32(0x124), through: 0x138, by: 4) { words[offset] = 0 }
    words[0x13c] = 0
    return words
  }

  private func discover(
    _ words: [UInt32: UInt32]
  ) -> Result<PciSriovConfigurationFacts, PciSriovDiscoveryRejection> {
    PciSriovConfigurationFacts.discover { words[$0] ?? 0 }
  }

  func testValidDiscoveryPreservesExactGeometryControlAndBars() {
    var words = validSpace()
    words[0x110] = 2 | 3 << 16  // NumVFs 2, dependency link function 3.
    words[0x120] = 0x10
    words[0x124] = 0x8000_000c  // 64-bit prefetchable VF BAR 0.
    words[0x128] = 0x0000_0043  // Upper base dword; its low bits are address bits.

    switch discover(words) {
    case .success(let facts):
      guard let capability = facts.capability else { return XCTFail("SR-IOV capability absent") }
      XCTAssertEqual(capability.offset, 0x100)
      XCTAssertFalse(capability.migrationCapable)
      XCTAssertTrue(capability.ariCapableHierarchyPreserved)
      XCTAssertTrue(capability.ariCapableHierarchyEnabled)
      XCTAssertFalse(capability.vfEnabled)
      XCTAssertEqual(capability.initialVFs, 4)
      XCTAssertEqual(capability.totalVFs, 4)
      XCTAssertEqual(capability.numVFs, 2)
      XCTAssertEqual(capability.functionDependencyLink, 3)
      XCTAssertEqual(capability.firstVFOffset, 0x10)
      XCTAssertEqual(capability.vfStride, 2)
      XCTAssertEqual(capability.vfDeviceID, 0x1042)
      XCTAssertEqual(capability.supportedPageSizes, 0x11)
      XCTAssertEqual(capability.systemPageSize, 0x10)
      XCTAssertEqual(capability.vfBars.bar0, 0x8000_000c)
      XCTAssertEqual(capability.vfBars.bar1, 0x43)
      guard let layout = capability.vfBars.layout else { return XCTFail("valid VF BAR layout rejected") }
      XCTAssertEqual(layout.memoryMask, 0x3d)
      XCTAssertEqual(layout.wideMask, 0x01)
      XCTAssertEqual(layout.prefetchableMask, 0x01)
      XCTAssertEqual(layout.highDwordMask, 0x02)
      XCTAssertTrue(layout.memory(barIndex: 0))
      XCTAssertTrue(layout.wide(barIndex: 0))
      XCTAssertTrue(layout.prefetchable(barIndex: 0))
      XCTAssertFalse(layout.memory(barIndex: 1))
      XCTAssertTrue(layout.highDword(barIndex: 1))
      XCTAssertTrue(layout.memory(barIndex: 2))
      XCTAssertFalse(layout.wide(barIndex: 2))
      XCTAssertFalse(layout.prefetchable(barIndex: 2))
      XCTAssertFalse(layout.memory(barIndex: 6))
      XCTAssertEqual(facts.policyCapability?.totalVFs, 4)
    case .failure(let rejection):
      XCTFail("valid SR-IOV capability rejected: \(rejection)")
    }
  }

  func testAbsentCapabilityIsExactEmptyEvidence() {
    switch PciSriovConfigurationFacts.discover(read: { offset in
      offset == 0x100 ? 0x0001_000d : 0
    }) {
    case .success(let facts): XCTAssertNil(facts.capability)
    case .failure(let rejection): XCTFail("ACS-only chain rejected: \(rejection)")
    }
  }

  func testMalformedVfBarShapeIsRejectedWithoutInterpretingHighDwords() {
    for (offset, value) in [
      (UInt32(0x124), UInt32(1)),  // VF BARs are memory-only.
      (UInt32(0x124), UInt32(2)),  // Reserved memory type 01.
      (UInt32(0x124), UInt32(6)),  // Reserved memory type 11.
      (UInt32(0x138), UInt32(4)),  // A 64-bit BAR cannot start at BAR 5.
    ] {
      var words = validSpace()
      words[offset] = value
      switch discover(words) {
      case .success: XCTFail("malformed VF BAR shape accepted")
      case .failure(let rejection): XCTAssertEqual(rejection, .malformedSriovCapability)
      }
    }

    var validHighDword = validSpace()
    validHighDword[0x124] = 4
    validHighDword[0x128] = 0x43
    switch discover(validHighDword) {
    case .success(let facts):
      XCTAssertEqual(facts.capability?.vfBars.layout?.highDwordMask, 0x02)
    case .failure(let rejection):
      XCTFail("upper VF BAR dword interpreted as type evidence: \(rejection)")
    }
  }

  func testMalformedReservedControlAndContradictoryGeometryAreRejected() {
    for mutate in [
      { (words: inout [UInt32: UInt32]) in words[0x108] = 0x20 },
      { (words: inout [UInt32: UInt32]) in words[0x10c] = 3 | 4 << 16 },
      { (words: inout [UInt32: UInt32]) in words[0x118] = 1 },
      { (words: inout [UInt32: UInt32]) in words[0x11c] = 0 },
      { (words: inout [UInt32: UInt32]) in words[0x120] = 0x12 },
    ] {
      var words = validSpace()
      mutate(&words)
      switch discover(words) {
      case .success: XCTFail("malformed SR-IOV register evidence accepted")
      case .failure(let rejection): XCTAssertEqual(rejection, .malformedSriovCapability)
      }
    }
  }

  func testNumvfsDependentGeometryIsPreservedEvenWhenNotYetUsable() {
    var words = validSpace()
    words[0x114] = 0
    switch discover(words) {
    case .success(let facts):
      XCTAssertEqual(facts.capability?.firstVFOffset, 0)
      XCTAssertEqual(facts.capability?.vfStride, 0)
    case .failure(let rejection):
      XCTFail("NumVFs-dependent geometry sample rejected: \(rejection)")
    }
  }

  func testEnabledVfsRequireACountAndPageSelection() {
    var missingCount = validSpace()
    missingCount[0x108] = 1
    missingCount[0x120] = 1
    switch discover(missingCount) {
    case .success: XCTFail("enabled SR-IOV with NumVFs zero accepted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedSriovCapability)
    }

    var missingPage = validSpace()
    missingPage[0x108] = 1
    missingPage[0x110] = 1
    switch discover(missingPage) {
    case .success: XCTFail("enabled SR-IOV without a system page size accepted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedSriovCapability)
    }
  }

  func testMigrationControlsAreValidOnlyForMigrationCapableFunctions() {
    var validMigration = validSpace()
    validMigration[0x104] = 0x3
    validMigration[0x108] = 0x10 | 6
    validMigration[0x13c] = 2
    switch discover(validMigration) {
    case .success(let facts):
      XCTAssertTrue(facts.capability?.migrationCapable == true)
      XCTAssertTrue(facts.capability?.vfMigrationEnabled == true)
      XCTAssertTrue(facts.capability?.vfMigrationInterruptEnabled == true)
      XCTAssertEqual(facts.capability?.migrationStateArray, 2)
    case .failure(let rejection):
      XCTFail("valid migration evidence rejected: \(rejection)")
    }

    for mutate in [
      { (words: inout [UInt32: UInt32]) in words[0x108] = 0x10 | 2 },
      { (words: inout [UInt32: UInt32]) in words[0x108] = 0x10 | 4 },
      { (words: inout [UInt32: UInt32]) in words[0x108] = 0x10 | 1 << 16 },
      { (words: inout [UInt32: UInt32]) in words[0x13c] = 2 },
    ] {
      var words = validSpace()
      mutate(&words)
      switch discover(words) {
      case .success: XCTFail("migration evidence without migration capability accepted")
      case .failure(let rejection): XCTAssertEqual(rejection, .malformedSriovCapability)
      }
    }

    var reservedArrayEncoding = validMigration
    reservedArrayEncoding[0x13c] = 6
    switch discover(reservedArrayEncoding) {
    case .success: XCTFail("reserved migration-state BAR encoding accepted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedSriovCapability)
    }
  }

  func testDuplicateCapabilitiesAreAmbiguousEvidence() {
    var words = validSpace(next: 0x140)
    for (offset, value) in validSpace() where offset != 0x100 {
      words[offset + 0x40] = value
    }
    words[0x140] = header()
    switch discover(words) {
    case .success: XCTFail("duplicate SR-IOV capabilities accepted")
    case .failure(let rejection): XCTAssertEqual(rejection, .duplicateCapabilities)
    }
  }

  func testAHeaderInsideTheFixedSriovRegisterBlockRejectsTheChain() {
    var words = validSpace(next: 0x120)
    words[0x120] = 0x0001_000f
    switch discover(words) {
    case .success: XCTFail("capability header inside the SR-IOV block accepted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedExtendedCapabilityList)
    }
  }
}
