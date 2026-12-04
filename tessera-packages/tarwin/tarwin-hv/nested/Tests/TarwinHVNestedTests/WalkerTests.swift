import XCTest
@testable import TarwinHVNested

final class WalkerTests: XCTestCase {
  private func x64Entry(_ physical: UInt64, write: Bool = true, user: Bool = true, leaf: Bool = false) -> UInt64 {
    physical | 1 | (write ? 2 : 0) | (user ? 4 : 0) | (leaf ? 1 << 7 : 0)
  }

  func testX64FourLevelWalkAndAccessDirtyUpdates() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let pdpt: UInt64 = 0x11000
    let pd: UInt64 = 0x12000
    let pt: UInt64 = 0x13000
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x123456

    func index(_ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    _ = memory.store64(root + index(3) * 8, x64Entry(pdpt))
    _ = memory.store64(pdpt + index(2) * 8, x64Entry(pd))
    _ = memory.store64(pd + index(1) * 8, x64Entry(pt))
    _ = memory.store64(pt + index(0) * 8, x64Entry(data))

    let walker = X64StageOneWalker(configuration: X64StageOneConfiguration())
    let read = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .read,
      privilege: .user, stage2: stage2, memory: memory)
    XCTAssertEqual(
      read,
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: .all))

    XCTAssertTrue(memory.readWord(root + index(3) * 8) & (1 << 5) != 0)
    XCTAssertTrue(memory.readWord(pdpt + index(2) * 8) & (1 << 5) != 0)
    XCTAssertTrue(memory.readWord(pd + index(1) * 8) & (1 << 5) != 0)
    XCTAssertTrue(memory.readWord(pt + index(0) * 8) & (1 << 5) != 0)
    XCTAssertTrue(memory.readWord(pt + index(0) * 8) & (1 << 6) == 0)

    _ = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .write,
      privilege: .user, stage2: stage2, memory: memory)
    XCTAssertTrue(memory.readWord(pt + index(0) * 8) & (1 << 6) != 0)
  }

  func testX64ReadOnlyWriteFaultLeavesDirtyClear() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let pdpt: UInt64 = 0x11000
    let pd: UInt64 = 0x12000
    let pt: UInt64 = 0x13000
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x3456
    func index(_ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    _ = memory.store64(root + index(3) * 8, x64Entry(pdpt))
    _ = memory.store64(pdpt + index(2) * 8, x64Entry(pd))
    _ = memory.store64(pd + index(1) * 8, x64Entry(pt))
    _ = memory.store64(pt + index(0) * 8, x64Entry(data, write: false))

    let walker = X64StageOneWalker(configuration: X64StageOneConfiguration())
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Permission(va, .write)))
    XCTAssertTrue(memory.readWord(pt + index(0) * 8) & (1 << 6) == 0)
  }

  private func armTable(_ next: UInt64) -> UInt64 { next | 3 }
  private func armLeaf(_ physical: UInt64, ap: UInt64, af: Bool, dbm: Bool = false, xn: Bool = false) -> UInt64 {
    physical | 3 | (ap & 3) << 6 | (af ? 1 << 10 : 0) | (dbm ? 1 << 51 : 0)
      | (xn ? 1 << 54 : 0)
  }

  func testArm16KWalkUsesArchitecturalLevelsAndUpdatesOnlyLeafAccessFlag() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x14000
    let level2: UInt64 = 0x18000
    let level3: UInt64 = 0x1c000
    let data: UInt64 = 0x40000
    let va: UInt64 = 0x345678
    let stride = 11

    func index(_ level: Int) -> UInt64 {
      let low = UInt64(14 + stride * (3 - level))
      return (va >> low) & 2047
    }
    _ = memory.store64(root + index(0) * 8, armTable(level1))
    _ = memory.store64(level1 + index(1) * 8, armTable(level2))
    _ = memory.store64(level2 + index(2) * 8, armTable(level3))
    _ = memory.store64(level3 + index(3) * 8, armLeaf(data, ap: 1, af: false))

    let configuration = ArmStageOneConfiguration(granuleShift: 14)
    let walker = ArmStageOneWalker(configuration: configuration)
    let result = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .read,
      privilege: .user, stage2: stage2, memory: memory)
    XCTAssertEqual(
      result,
      .translated(
        hostAddress: data + (va & 0x3fff), intermediateAddress: data + (va & 0x3fff),
        permissions: .all))

    // AF exists on leaf descriptors only. The intermediate table descriptors
    // keep bit ten clear even when hardware access-flag update is enabled.
    XCTAssertTrue(memory.readWord(level3 + index(3) * 8) & (1 << 10) != 0)
    XCTAssertTrue(memory.readWord(root + index(0) * 8) & (1 << 10) == 0)
    XCTAssertTrue(memory.readWord(level1 + index(1) * 8) & (1 << 10) == 0)
    XCTAssertTrue(memory.readWord(level2 + index(2) * 8) & (1 << 10) == 0)
  }

  func testArmDirtyBitManagementClearsLeafReadOnlyBitOnWrite() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x14000
    let level2: UInt64 = 0x18000
    let level3: UInt64 = 0x1c000
    let data: UInt64 = 0x40000
    let va: UInt64 = 0x6789
    func index(_ level: Int) -> UInt64 {
      let low = UInt64(14 + 11 * (3 - level))
      return (va >> low) & 2047
    }
    _ = memory.store64(root + index(0) * 8, armTable(level1))
    _ = memory.store64(level1 + index(1) * 8, armTable(level2))
    _ = memory.store64(level2 + index(2) * 8, armTable(level3))
    let leafAddress = level3 + index(3) * 8
    _ = memory.store64(leafAddress, armLeaf(data, ap: 3, af: true, dbm: true))

    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(granuleShift: 14, dirtyBitManagement: true))
    let result = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .write,
      privilege: .user, stage2: stage2, memory: memory)
    guard case .translated(_, _, let permissions) = result else {
      XCTFail("expected DBM write translation, got \(result)")
      return
    }
    XCTAssertTrue(permissions.contains(.write))
    XCTAssertTrue(memory.readWord(leafAddress) & (1 << 7) == 0)
  }

  func testArmHierarchicalExecuteNeverDeniesLeafExecution() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x14000
    let level2: UInt64 = 0x18000
    let level3: UInt64 = 0x1c000
    let data: UInt64 = 0x40000
    let va: UInt64 = 0x2000
    func index(_ level: Int) -> UInt64 {
      let low = UInt64(14 + 11 * (3 - level))
      return (va >> low) & 2047
    }
    _ = memory.store64(root + index(0) * 8, armTable(level1))
    _ = memory.store64(level1 + index(1) * 8, armTable(level2) | 1 << 60)
    _ = memory.store64(level2 + index(2) * 8, armTable(level3))
    _ = memory.store64(level3 + index(3) * 8, armLeaf(data, ap: 1, af: true))

    let walker = ArmStageOneWalker(configuration: ArmStageOneConfiguration(granuleShift: 14))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .execute,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Permission(va, .execute)))
  }
}
