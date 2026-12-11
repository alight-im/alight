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

  private func makeX64ShadowStackWalk(
    memory: inout FlatMemory, leafExtra: UInt64 = 0
  ) -> (root: UInt64, leafEntryAddress: UInt64, va: UInt64, data: UInt64) {
    let root: UInt64 = 0x10000
    let pdpt: UInt64 = 0x11000
    let pd: UInt64 = 0x12000
    let pt: UInt64 = 0x13000
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x4567
    func index(_ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    // The hierarchy is writable end to end: only the leaf's own R/W clear
    // with D set can be the shadow-stack encoding, so every write refusal
    // the tests observe is the encoding's rather than an ordinary hierarchical
    // read-only fault.
    _ = memory.store64(root + index(3) * 8, x64Entry(pdpt))
    _ = memory.store64(pdpt + index(2) * 8, x64Entry(pd))
    _ = memory.store64(pd + index(1) * 8, x64Entry(pt))
    let leafAddress = pt + index(0) * 8
    _ = memory.store64(leafAddress, x64Entry(data, write: false) | (1 << 6) | leafExtra)
    return (root, leafAddress, va, data)
  }

  func testX64ShadowStackPageRefusesOrdinaryWritesInEveryRing() {
    var (memory, stage2) = makeIdentityMachine()
    let (root, leafAddress, va, data) = makeX64ShadowStackWalk(memory: &memory)
    // CR0.WP clear would let a supervisor write an ordinary read-only page;
    // shadow-stack memory admits no ordinary store in either ring because
    // the forms that could write it are outside TVISA.
    let walker = X64StageOneWalker(
      configuration: X64StageOneConfiguration(writeProtect: false, shadowStack: true))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .write,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .fault(.stage1Permission(va, .write)))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Permission(va, .write)))
    // Ordinary reads of a shadow-stack page are legal, but the translation
    // never reports an ordinary write right a reused translation could
    // store through. The set D is the encoding itself, so the walk leaves
    // every table entry without adding dirtiness anywhere.
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: [.read, .execute]))
    XCTAssertTrue(memory.readWord(leafAddress) & (1 << 6) != 0)
  }

  func testX64ShadowStackEncodingIsOrdinaryReadOnlyPageWithoutEvidence() {
    var (memory, stage2) = makeIdentityMachine()
    let (root, _, va, data) = makeX64ShadowStackWalk(memory: &memory)
    // Without CR4.CET evidence the same bits are an ordinary read-only page
    // whose D means ordinary dirtiness: a supervisor with CR0.WP clear may
    // write it and the translation reports the write right.
    let walker = X64StageOneWalker(
      configuration: X64StageOneConfiguration(writeProtect: false))
    guard case .translated = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .write,
      privilege: .supervisor, stage2: stage2, memory: memory)
    else {
      XCTFail("a read-only dirty leaf without CET evidence is ordinary memory")
      return
    }
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: .all))
  }

  func testX64ShadowStackEncodingIsTheLeafEntryAlone() {
    var (memory, stage2) = makeIdentityMachine()
    let (root, leafAddress, va, data) = makeX64ShadowStackWalk(memory: &memory)
    // Dirty state of the hierarchy is ordinary access state, never part of
    // the encoding: only the leaf's own R/W/D pair marks shadow-stack
    // memory, so a writable leaf below dirty non-leaf entries is ordinary
    // memory a supervisor with CR0.WP clear may write even with CET on.
    _ = memory.store64(leafAddress, x64Entry(data, write: true) | (1 << 6))
    let walker = X64StageOneWalker(
      configuration: X64StageOneConfiguration(writeProtect: false, shadowStack: true))
    guard case .translated = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .write,
      privilege: .supervisor, stage2: stage2, memory: memory)
    else {
      XCTFail("a writable leaf is ordinary memory however its hierarchy is marked")
      return
    }
    // A read-only leaf whose D is clear is ordinary clean memory, not the
    // encoding: without the D half of the pair nothing is shadow-stack.
    _ = memory.store64(leafAddress, x64Entry(data, write: false))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: .all))
  }

  func testX64ShadowStackLargeLeafIsEncodingAtEveryLeafSize() {
    var (memory, stage2) = makeIdentityMachine(memorySize: 1 << 22, limit: 1 << 22)
    let root: UInt64 = 0x10000
    let pdpt: UInt64 = 0x11000
    let pd: UInt64 = 0x12000
    let data: UInt64 = 0x200000
    let va: UInt64 = 0x201234
    func index(_ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    _ = memory.store64(root + index(3) * 8, x64Entry(pdpt))
    _ = memory.store64(pdpt + index(2) * 8, x64Entry(pd))
    _ = memory.store64(
      pd + index(1) * 8, x64Entry(data, write: false, leaf: true) | (1 << 6))

    let walker = X64StageOneWalker(
      configuration: X64StageOneConfiguration(writeProtect: false, shadowStack: true))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .write,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .fault(.stage1Permission(va, .write)))
    guard case .translated(_, _, let permissions) = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .read,
      privilege: .supervisor, stage2: stage2, memory: memory)
    else {
      XCTFail("ordinary reads of a large-leaf shadow-stack page are legal")
      return
    }
    XCTAssertFalse(permissions.contains(.write))
  }

  func testX64PermissionFaultPublishesAccessedButNotDirtyState() {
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
    XCTAssertTrue(memory.readWord(root + index(3) * 8) & (1 << 5) != 0)
    XCTAssertTrue(memory.readWord(pdpt + index(2) * 8) & (1 << 5) != 0)
    XCTAssertTrue(memory.readWord(pd + index(1) * 8) & (1 << 5) != 0)
    let leaf = memory.readWord(pt + index(0) * 8)
    XCTAssertTrue(leaf & (1 << 5) != 0)
    XCTAssertTrue(leaf & (1 << 6) == 0)
  }

  func testX64SoftwareManagedAccessStateFaultsBeforeUse() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let pdpt: UInt64 = 0x11000
    let pd: UInt64 = 0x12000
    let pt: UInt64 = 0x13000
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x3456
    func index(_ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    let addresses = [
      root + index(3) * 8,
      pdpt + index(2) * 8,
      pd + index(1) * 8,
      pt + index(0) * 8,
    ]
    _ = memory.store64(addresses[0], x64Entry(pdpt))
    _ = memory.store64(addresses[1], x64Entry(pd))
    _ = memory.store64(addresses[2], x64Entry(pt))
    _ = memory.store64(addresses[3], x64Entry(data))

    let walker = X64StageOneWalker(
      configuration: X64StageOneConfiguration(accessAndDirtyBits: false))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1AccessState(va, .read)))

    // Accessed state is hierarchical on x64: the guest hypervisor's software
    // walk must mark every table entry before the address can be used.
    for slot in 0..<3 {
      _ = memory.store64(addresses[slot], memory.readWord(addresses[slot]) | 1 << 5)
    }
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1AccessState(va, .read)))

    _ = memory.store64(addresses[3], memory.readWord(addresses[3]) | 1 << 5)
    guard case .translated = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .read,
      privilege: .user, stage2: stage2, memory: memory)
    else {
      XCTFail("a fully accessed read did not translate")
      return
    }

    // A write additionally needs the leaf's dirty state when the hardware
    // update contract is off. Software-state faults never mutate the tables.
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1AccessState(va, .write)))
    XCTAssertTrue(memory.readWord(addresses[3]) & (1 << 6) == 0)
    _ = memory.store64(addresses[3], memory.readWord(addresses[3]) | 1 << 6)
    guard case .translated = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .write,
      privilege: .user, stage2: stage2, memory: memory)
    else {
      XCTFail("a fully accessed dirty write did not translate")
      return
    }
  }

  private func makeX64LargeLeafWalk(
    _ memory: FlatMemory, root: UInt64, pdpt: UInt64, pd: UInt64, leaf: UInt64, va: UInt64
  ) {
    func index(_ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    _ = memory.store64(root + index(3) * 8, x64Entry(pdpt))
    _ = memory.store64(pdpt + index(2) * 8, x64Entry(pd))
    _ = memory.store64(pd + index(1) * 8, leaf)
  }

  func testX64LargeLeafPATBitIsMetadataNotPhysicalAddress() {
    var (memory, stage2) = makeIdentityMachine(memorySize: 1 << 22, limit: 1 << 22)
    let root: UInt64 = 0x10000
    let pdpt: UInt64 = 0x11000
    let pd: UInt64 = 0x12000
    let data: UInt64 = 0x20_0000
    let va: UInt64 = 0x123456
    makeX64LargeLeafWalk(
      memory, root: root, pdpt: pdpt, pd: pd,
      leaf: x64Entry(data, leaf: true) | 1 << 12, va: va)

    let walker = X64StageOneWalker(configuration: X64StageOneConfiguration())
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + (va & 0x1f_ffff), intermediateAddress: data + (va & 0x1f_ffff),
        permissions: .all))
  }

  func testX64LargeLeafRejectsLowAddressBitsOutsidePAT() {
    var (memory, stage2) = makeIdentityMachine(memorySize: 1 << 22, limit: 1 << 22)
    let root: UInt64 = 0x10000
    let pdpt: UInt64 = 0x11000
    let pd: UInt64 = 0x12000
    let data: UInt64 = 0x20_0000
    let va: UInt64 = 0x123456
    makeX64LargeLeafWalk(
      memory, root: root, pdpt: pdpt, pd: pd,
      leaf: x64Entry(data, leaf: true) | 1 << 13, va: va)

    let walker = X64StageOneWalker(configuration: X64StageOneConfiguration())
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }

  func testX64SoftwareMetadataBitsDoNotAlterTranslation() {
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
    _ = memory.store64(pt + index(0) * 8, x64Entry(data) | 1 << 52)

    let walker = X64StageOneWalker(configuration: X64StageOneConfiguration())
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: .all))
  }

  func testX64ProtectionKeysRestrictUserPageDataButNotExecute() {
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
    let leafAddress = pt + index(0) * 8
    // Protection key three occupies bits 62...59 of the leaf.
    _ = memory.store64(leafAddress, x64Entry(data) | UInt64(3) << 59)

    let walker = X64StageOneWalker(
      configuration: X64StageOneConfiguration(protectionKeys: true))
    // AD of key three is bit six of PKRU. It blocks read and write data
    // accesses, including supervisor data accesses, but not instruction use.
    let accessDisable = UInt32(1) << 6
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory,
        protectionKey: accessDisable),
      .fault(.stage1Permission(va, .read)))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .write,
        privilege: .supervisor, stage2: stage2, memory: memory,
        protectionKey: accessDisable),
      .fault(.stage1Permission(va, .write)))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .execute,
        privilege: .user, stage2: stage2, memory: memory,
        protectionKey: accessDisable),
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: [.execute]))

    // WD alone leaves reads available while writes fault before dirty state.
    let writeDisable = UInt32(1) << 7
    guard case .translated(_, _, let readRights) = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .read,
      privilege: .user, stage2: stage2, memory: memory,
      protectionKey: writeDisable)
    else {
      XCTFail("a key with only WD set must still read")
      return
    }
    XCTAssertEqual(readRights, [.read, .execute])
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory,
        protectionKey: writeDisable),
      .fault(.stage1Permission(va, .write)))
    XCTAssertTrue(memory.readWord(leafAddress) & (1 << 6) == 0)

    // Without CR4.PKE evidence the architectural key bits are inert metadata;
    // no permission can be invented from them.
    let disabled = X64StageOneWalker(configuration: X64StageOneConfiguration())
    XCTAssertEqual(
      disabled.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory,
        protectionKey: accessDisable),
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: .all))

    // Keys do not restrict supervisor-only pages at all: PKU is the user-page
    // facility, while supervisor protection keys are the separate PKS/PKRS
    // architecture and are not admitted by bit twenty-one.
    _ = memory.store64(
      leafAddress, x64Entry(data, user: false) | UInt64(3) << 59)
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .write,
        privilege: .supervisor, stage2: stage2, memory: memory,
        protectionKey: accessDisable),
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: .all))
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

  func testArmAccessFlagFaultIsAccessStateNotPermission() {
    let (memory, stage2) = makeIdentityMachine()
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
    _ = memory.store64(level1 + index(1) * 8, armTable(level2))
    _ = memory.store64(level2 + index(2) * 8, armTable(level3))
    _ = memory.store64(level3 + index(3) * 8, armLeaf(data, ap: 1, af: false))

    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(granuleShift: 14, accessFlagUpdate: false))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1AccessState(va, .read)))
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

  private func rvTable(_ next: UInt64) -> UInt64 { ((next >> 12) << 10) | 1 }
  private func rvLeaf(_ physical: UInt64, flags: UInt64) -> UInt64 {
    ((physical >> 12) << 10) | 1 | flags
  }

  private func makeRVTables(
    _ memory: FlatMemory, leaf: UInt64, va: UInt64 = 0x678
  ) -> (root: UInt64, leafEntryAddress: UInt64) {
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x11000
    let level0: UInt64 = 0x12000
    func index(_ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    _ = memory.store64(root + index(2) * 8, rvTable(level1))
    _ = memory.store64(level1 + index(1) * 8, rvTable(level0))
    let leafEntryAddress = level0 + index(0) * 8
    _ = memory.store64(leafEntryAddress, leaf)
    return (root, leafEntryAddress)
  }

  private func rvNapotLeaf(_ physical: UInt64, flags: UInt64) -> UInt64 {
    let basePPN = (physical >> 12) & ~UInt64(0xf)
    return (((basePPN | 8) << 10) | 1 | flags) | UInt64(1) << 63
  }

  private func makeRVNapotTables(
    _ memory: FlatMemory, leaf: UInt64, va: UInt64
  ) -> (root: UInt64, leafTable: UInt64) {
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x11000
    let level0: UInt64 = 0x12000
    func index(_ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    _ = memory.store64(root + index(2) * 8, rvTable(level1))
    _ = memory.store64(level1 + index(1) * 8, rvTable(level0))
    for copy in 0..<UInt64(16) {
      _ = memory.store64(level0 + copy * 8, leaf)
    }
    return (root, level0)
  }

  func testRVWritableLeafTranslatesAndUpdatesAccessDirtyState() {
    let (memory, stage2) = makeIdentityMachine()
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x678
    let leaf = rvLeaf(data, flags: 1 << 1 | 1 << 2 | 1 << 4)
    let table = makeRVTables(memory, leaf: leaf, va: va)
    let walker = RVStageOneWalker(configuration: RVStageOneConfiguration(levels: 3))

    let result = walker.translate(
      virtualAddress: va, rootIntermediateAddress: table.root, operation: .write,
      privilege: .user, stage2: stage2, memory: memory)

    XCTAssertEqual(
      result,
      .translated(hostAddress: data + va, intermediateAddress: data + va, permissions: [.read, .write]))
    XCTAssertTrue(memory.readWord(table.leafEntryAddress) & (1 << 6 | 1 << 7) == (1 << 6 | 1 << 7))
  }

  func testRVWithoutHardwareAccessDirtyUpdatesFaultsOnlyOnMissingMarks() {
    let (memory, stage2) = makeIdentityMachine()
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x678
    let unmarked = rvLeaf(data, flags: 1 << 1 | 1 << 2 | 1 << 4)
    let table = makeRVTables(memory, leaf: unmarked, va: va)
    let walker = RVStageOneWalker(
      configuration: RVStageOneConfiguration(levels: 3, accessAndDirtyBits: false))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1AccessState(va, .read)))
    XCTAssertEqual(memory.readWord(table.leafEntryAddress), unmarked)

    let accessedOnly = unmarked | 1 << 6
    _ = memory.store64(table.leafEntryAddress, accessedOnly)
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1AccessState(va, .write)))
    XCTAssertEqual(memory.readWord(table.leafEntryAddress), accessedOnly)

    let marked = accessedOnly | 1 << 7
    _ = memory.store64(table.leafEntryAddress, marked)
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory),
      .translated(hostAddress: data + va, intermediateAddress: data + va, permissions: [.read, .write]))
    XCTAssertEqual(memory.readWord(table.leafEntryAddress), marked)
  }

  func testRVTableEncodingAtLeafLevelIsReserved() {
    let (memory, stage2) = makeIdentityMachine()
    let va: UInt64 = 0x678
    let table = makeRVTables(memory, leaf: rvTable(0x13000), va: va)
    let walker = RVStageOneWalker(configuration: RVStageOneConfiguration(levels: 3))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }

  func testRVShadowStackEncodingReadsButRefusesOrdinaryWriteAndExecute() {
    let (memory, stage2) = makeIdentityMachine()
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x678
    // R=0/W=1/X=0 at the leaf level is the Zicfiss shadow-stack encoding.
    // It is not ordinary write permission: Zicfiss keeps ordinary reads legal
    // and ordinary stores out, while TVISA has no shadow-stack store form.
    let leaf = rvLeaf(data, flags: 1 << 2 | 1 << 4)
    let table = makeRVTables(memory, leaf: leaf, va: va)
    let walker = RVStageOneWalker(
      configuration: RVStageOneConfiguration(levels: 3, shadowStack: true))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .translated(hostAddress: data + va, intermediateAddress: data + va, permissions: [.read]))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Permission(va, .write)))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .execute,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Permission(va, .execute)))
    // The successful read publishes the hardware accessed mark; the refused
    // ordinary write and execute neither clear it nor manufacture a dirty mark.
    XCTAssertEqual(memory.readWord(table.leafEntryAddress), leaf | 1 << 6)
  }

  func testRVShadowStackEncodingIsReservedWithoutZicfissEvidence() {
    let (memory, stage2) = makeIdentityMachine()
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x678
    let leaf = rvLeaf(data, flags: 1 << 2 | 1 << 4)
    let table = makeRVTables(memory, leaf: leaf, va: va)
    let walker = RVStageOneWalker(configuration: RVStageOneConfiguration(levels: 3))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }

  func testRVWriteWithoutReadWithExecuteOrAboveLeafIsReserved() {
    let (memory, stage2) = makeIdentityMachine()
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x678
    let executableWriteOnly = rvLeaf(data, flags: 1 << 2 | 1 << 3 | 1 << 4)
    let table = makeRVTables(memory, leaf: executableWriteOnly, va: va)
    let walker = RVStageOneWalker(configuration: RVStageOneConfiguration(levels: 3))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }

  func testX64SupervisorUserPageRightsIncludeProtectionRingFilters() {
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
    _ = memory.store64(pt + index(0) * 8, x64Entry(data))

    let smepWalker = X64StageOneWalker(
      configuration: X64StageOneConfiguration(smep: true, smap: false))
    XCTAssertEqual(
      smepWalker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: [.read, .write]))

    let smapWalker = X64StageOneWalker(
      configuration: X64StageOneConfiguration(smep: false, smap: true))
    XCTAssertEqual(
      smapWalker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .execute,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + (va & 0xfff), intermediateAddress: data + (va & 0xfff),
        permissions: [.execute]))
  }

  func testArmWriteExecuteNeverIsAbsentFromSupervisorRights() {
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
    _ = memory.store64(level1 + index(1) * 8, armTable(level2))
    _ = memory.store64(level2 + index(2) * 8, armTable(level3))
    _ = memory.store64(level3 + index(3) * 8, armLeaf(data, ap: 1, af: true))

    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(granuleShift: 14, writeExecuteNever: true))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + (va & 0x3fff), intermediateAddress: data + (va & 0x3fff),
        permissions: [.read, .write]))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + (va & 0x3fff), intermediateAddress: data + (va & 0x3fff),
        permissions: .all))
  }

  func testRVSupervisorNeverReceivesExecuteRightOnUserPage() {
    let (memory, stage2) = makeIdentityMachine()
    let data: UInt64 = 0x20000
    let va: UInt64 = 0x678
    let leaf = rvLeaf(
      data,
      flags: 1 << 1 | 1 << 2 | 1 << 3 | 1 << 4 | 1 << 6 | 1 << 7)
    let table = makeRVTables(memory, leaf: leaf, va: va)
    let walker = RVStageOneWalker(
      configuration: RVStageOneConfiguration(
        levels: 3, supervisorUserMemoryAccess: true))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .translated(
        hostAddress: data + va, intermediateAddress: data + va,
        permissions: [.read, .write]))
  }

  func testArm16KDescriptorAddressHoleIsReservedNotOutputAddress() {
    let (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x14000
    let va: UInt64 = 0x2000
    // With a 16 KiB granule the next-table output field starts at bit 14.
    // Bits 12 and 13 are holes in the descriptor, not low physical-address
    // bits, so this encoding must not be walked as level1 + 0x2000.
    _ = memory.store64(root, armTable(level1) | 0x2000)
    let walker = ArmStageOneWalker(configuration: ArmStageOneConfiguration(granuleShift: 14))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }


  /// Encode an LPA2 output address as a table or leaf descriptor does: the
  /// low field remains contiguous through bit 49 while output bits 51:50 are
  /// carried in descriptor bits 9:8. This is deliberately not the same bit
  /// layout as a non-LPA2 descriptor, where those positions are shareability.
  private func armLPA2Output(_ intermediate: UInt64) -> UInt64 {
    (intermediate & ((UInt64(1) << 50) - 1)) | (((intermediate >> 50) & 3) << 8)
  }

  private func armLPA2Leaf(_ intermediate: UInt64, ap: UInt64, af: Bool, dbm: Bool = false) -> UInt64 {
    armLPA2Output(intermediate) | 3 | (ap & 3) << 6 | (af ? 1 << 10 : 0)
      | (dbm ? 1 << 51 : 0)
  }

  private func assertArmLPA2HighOutputWalk(granuleShift: UInt8) {
    var (memory, stage2) = makeIdentityMachine()
    let granule = UInt64(1) << UInt64(granuleShift)
    let stride = UInt64(granuleShift) - 3
    let root: UInt64 = 0x10000
    let tableHost: UInt64 = granuleShift == 14 ? 0x20000 : 0x1c000
    let tableIPA = (UInt64(1) << 50) + granule
    let dataIPA = (UInt64(1) << 51) + granule * 4
    let dataHost: UInt64 = 0x80000
    let virtualBits: UInt8 = granuleShift == 14 ? 26 : 25
    let va: UInt64 = granuleShift == 14 ? 0x234567 : 0x123456

    stage2.map(intermediate: tableIPA, host: tableHost, length: granule)
    stage2.map(intermediate: dataIPA, host: dataHost, length: granule)

    func index(_ level: Int) -> UInt64 {
      let low = UInt64(granuleShift) + stride * UInt64(3 - level)
      return (va >> low) & ((UInt64(1) << stride) - 1)
    }
    // The configured widths start this walk at level 2. Both the next-table
    // descriptor and the final leaf use the high-output encoding, proving the
    // walker does not reserve the format only to leaves.
    _ = memory.store64(root + index(2) * 8, armLPA2Output(tableIPA) | 3)
    _ = memory.store64(tableHost + index(3) * 8, armLPA2Leaf(dataIPA, ap: 1, af: true))

    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(
        virtualBits: virtualBits, physicalBits: 52, granuleShift: granuleShift,
        largePhysicalAddresses: true))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .translated(
        hostAddress: dataHost + (va & (granule - 1)),
        intermediateAddress: dataIPA + (va & (granule - 1)), permissions: .all))
  }

  func testArmLPA2FourKWalkDecodesHighOutputBitsInTableAndLeaf() {
    assertArmLPA2HighOutputWalk(granuleShift: 12)
  }

  func testArmLPA2SixteenKWalkDecodesHighOutputBitsInTableAndLeaf() {
    assertArmLPA2HighOutputWalk(granuleShift: 14)
  }

  func testArmLPA2OutputWidthIsEvidenceGated() {
    XCTAssertFalse(
      ArmStageOneConfiguration(physicalBits: 52, largePhysicalAddresses: false).valid)
    XCTAssertTrue(
      ArmStageOneConfiguration(physicalBits: 52, largePhysicalAddresses: true).valid)
    XCTAssertFalse(
      ArmStageOneConfiguration(physicalBits: 53, largePhysicalAddresses: true).valid)
  }

  func testArmLPA2RejectsEncodedOutputAboveConfiguredWidth() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let tableIPA = UInt64(1) << 50
    let dataIPA = UInt64(1) << 51
    let va: UInt64 = 0x3456
    stage2.map(intermediate: tableIPA, host: 0x1c000, length: 4096)
    stage2.map(intermediate: dataIPA, host: 0x80000, length: 4096)
    _ = memory.store64(root, armLPA2Output(tableIPA) | 3)
    _ = memory.store64(0x1c000 + (va >> 12) * 8, armLPA2Leaf(dataIPA, ap: 1, af: true))

    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(
        virtualBits: 25, physicalBits: 51, granuleShift: 12,
        largePhysicalAddresses: true))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }

  func testArmLPA2DirtyBitModifierRemainsBit51NotOutputAddress() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let tableIPA = UInt64(1) << 50
    let dataIPA = (UInt64(1) << 50) + 0x20000
    let dataHost: UInt64 = 0x80000
    let va: UInt64 = 0x3456
    let leafHost: UInt64 = 0x1c000
    stage2.map(intermediate: tableIPA, host: leafHost, length: 4096)
    stage2.map(intermediate: dataIPA, host: dataHost, length: 4096)
    _ = memory.store64(root, armLPA2Output(tableIPA) | 3)
    let leafAddress = leafHost + (va >> 12) * 8
    _ = memory.store64(leafAddress, armLPA2Leaf(dataIPA, ap: 3, af: true, dbm: true))

    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(
        virtualBits: 25, physicalBits: 52, granuleShift: 12,
        dirtyBitManagement: true, largePhysicalAddresses: true))
    let result = walker.translate(
      virtualAddress: va, rootIntermediateAddress: root, operation: .write,
      privilege: .user, stage2: stage2, memory: memory)
    guard case .translated(let host, let intermediate, let permissions) = result else {
      XCTFail("expected an LPA2 DBM write translation, got \(result)")
      return
    }
    XCTAssertEqual(host, dataHost + (va & 0xfff))
    XCTAssertEqual(intermediate, dataIPA + (va & 0xfff))
    XCTAssertTrue(permissions.contains(.write))
    XCTAssertTrue(memory.readWord(leafAddress) & (1 << 7) == 0)
  }

  func testArmLPA2SixteenKDescriptorAddressHoleRemainsReserved() {
    let (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x14000
    let va: UInt64 = 0x2000
    _ = memory.store64(root, armTable(level1) | 0x2000)
    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(
        granuleShift: 14, largePhysicalAddresses: true))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }


  func testArmSixteenKLevelOneBlockIsReservedInBaseFormatAndAdmittedByLPA2() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x14000
    let blockIPA = UInt64(1) << 36
    let va: UInt64 = 0x12000
    let dataHost: UInt64 = 0x80000
    _ = memory.store64(root, armTable(level1))
    // A level-one 16 KiB-granule block descriptor: type 0b01, user read/write
    // AP[2:1]=1 and AF set. Its output is exactly the 64 GiB span base.
    let block = blockIPA | 1 | 1 << 6 | 1 << 10
    _ = memory.store64(level1 + ((va >> 36) & 2047) * 8, block)
    stage2.map(intermediate: blockIPA + va, host: dataHost, length: 4096)

    let base = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(granuleShift: 14))
    XCTAssertEqual(
      base.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))

    let lpa2 = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(
        granuleShift: 14, largePhysicalAddresses: true))
    XCTAssertEqual(
      lpa2.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .translated(
        hostAddress: dataHost + (va & 0xfff), intermediateAddress: blockIPA + va,
        permissions: .all))
  }

  func testArmGuardedPageLeafEncodingIsEvidenceGatedMetadata() {
    var (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x14000
    let level2: UInt64 = 0x18000
    let level3: UInt64 = 0x1c000
    let data: UInt64 = 0x40000
    let va: UInt64 = 0x2678
    let guarded = UInt64(1) << 50
    func index(_ level: Int) -> UInt64 {
      let low = UInt64(14 + 11 * (3 - level))
      return (va >> low) & 2047
    }
    _ = memory.store64(root + index(0) * 8, armTable(level1))
    _ = memory.store64(level1 + index(1) * 8, armTable(level2))
    _ = memory.store64(level2 + index(2) * 8, armTable(level3))
    let leafAddress = level3 + index(3) * 8
    _ = memory.store64(leafAddress, armLeaf(data, ap: 1, af: true) | guarded)

    let unexposed = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(granuleShift: 14))
    XCTAssertEqual(
      unexposed.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))

    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(granuleShift: 14, guardedPages: true))
    let translated: NestedTranslation = .translated(
      hostAddress: data + (va & 0x3fff), intermediateAddress: data + (va & 0x3fff),
      permissions: .all)
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory), translated)
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .execute,
        privilege: .user, stage2: stage2, memory: memory), translated)
    XCTAssertEqual(
      memory.readWord(leafAddress) & guarded, guarded,
      "the metadata bit is validated in place, not stripped or rewritten by translation")
  }

  func testArmGuardedPageBitInATableDescriptorRemainsReserved() {
    let (memory, stage2) = makeIdentityMachine()
    let root: UInt64 = 0x10000
    let level1: UInt64 = 0x14000
    let va: UInt64 = 0x2000
    _ = memory.store64(root, armTable(level1) | UInt64(1) << 50)
    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(granuleShift: 14, guardedPages: true))
    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }

  func testArmRootOutsideAdmittedOutputWidthFaultsBeforeTableUse() {
    let (memory, stage2) = makeIdentityMachine()
    let root = UInt64(1) << 48
    let walker = ArmStageOneWalker(
      configuration: ArmStageOneConfiguration(physicalBits: 48, granuleShift: 12))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: 0, rootIntermediateAddress: root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(root)))
  }

  func testX64AndRVRootsOutsidePhysicalWidthFaultBeforeTableUse() {
    let (memory, stage2) = makeIdentityMachine()
    let x64Root = UInt64(1) << 48
    XCTAssertEqual(
      X64StageOneWalker(configuration: X64StageOneConfiguration(physicalBits: 48)).translate(
        virtualAddress: 0, rootIntermediateAddress: x64Root, operation: .read,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(x64Root)))

    let rvRoot = UInt64(1) << 50
    XCTAssertEqual(
      RVStageOneWalker(configuration: RVStageOneConfiguration(physicalBits: 50)).translate(
        virtualAddress: 0, rootIntermediateAddress: rvRoot, operation: .read,
        privilege: .supervisor, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(rvRoot)))
  }

  func testStageOnePackedDescriptionsRoundTripAndRejectReservedBits() {
    let armConfiguration = ArmStageOneConfiguration(
      virtualBits: 48, physicalBits: 52, granuleShift: 14,
      accessFlagUpdate: true, dirtyBitManagement: true, writeExecuteNever: true,
      largePhysicalAddresses: true, guardedPages: true)
    let arm = NestedStageOneDescription.arm(
      configuration: armConfiguration, rootIntermediateAddress: 0x10000)
    XCTAssertEqual(
      NestedStageOneDescription(
        mode: arm.mode, packedConfiguration: arm.packedConfiguration,
        rootIntermediateAddress: arm.rootIntermediateAddress),
      arm)
    for bit in [UInt64(29), 63] {
      XCTAssertNil(
        NestedStageOneDescription(
          mode: arm.mode, packedConfiguration: arm.packedConfiguration | 1 << bit,
          rootIntermediateAddress: arm.rootIntermediateAddress),
        "aarch64 configuration bit \(bit) is reserved")
    }
    let invalidWidth = (arm.packedConfiguration & ~(UInt64(0xff) << 8)) | UInt64(64) << 8
    XCTAssertNil(
      NestedStageOneDescription(
        mode: arm.mode, packedConfiguration: invalidWidth,
        rootIntermediateAddress: arm.rootIntermediateAddress),
      "an impossible physical width is malformed before root preflight shifts it")

    let x64Configuration = X64StageOneConfiguration(
      levels: 5, physicalBits: 52, nxe: true, writeProtect: true,
      smep: true, smap: true, protectionKeys: true, shadowStack: true,
      accessAndDirtyBits: true)
    let x64 = NestedStageOneDescription.x64(
      configuration: x64Configuration, rootIntermediateAddress: 0x11000)
    XCTAssertEqual(
      NestedStageOneDescription(
        mode: x64.mode, packedConfiguration: x64.packedConfiguration,
        rootIntermediateAddress: x64.rootIntermediateAddress),
      x64)
    XCTAssertNil(
      NestedStageOneDescription(
        mode: x64.mode, packedConfiguration: x64.packedConfiguration | 1 << 23,
        rootIntermediateAddress: x64.rootIntermediateAddress),
      "x64 configuration bit 23 is reserved")

    let rvConfiguration = RVStageOneConfiguration(
      levels: 4, physicalBits: 56,
      supervisorUserMemoryAccess: true, accessAndDirtyBits: true,
      shadowStack: true, svnapot: true, svpbmt: true, softwareBits60To59: true)
    let rv = NestedStageOneDescription.rv64(
      configuration: rvConfiguration, rootIntermediateAddress: 0x12000)
    XCTAssertEqual(
      NestedStageOneDescription(
        mode: rv.mode, packedConfiguration: rv.packedConfiguration,
        rootIntermediateAddress: rv.rootIntermediateAddress),
      rv)
    XCTAssertNil(
      NestedStageOneDescription(
        mode: rv.mode, packedConfiguration: rv.packedConfiguration | 1 << 22,
        rootIntermediateAddress: rv.rootIntermediateAddress),
      "rv64 configuration bit 22 is reserved")
    XCTAssertNil(
      NestedStageOneDescription(
        mode: 0, packedConfiguration: 0, rootIntermediateAddress: 0x1000))
  }

  func testStageOneDescriptionsRejectUnalignedRootsBeforeWalking() {
    let arm4K = NestedStageOneDescription.arm(
      configuration: ArmStageOneConfiguration(granuleShift: 12),
      rootIntermediateAddress: 0x1000)
    let arm16K = NestedStageOneDescription.arm(
      configuration: ArmStageOneConfiguration(granuleShift: 14),
      rootIntermediateAddress: 0x4000)
    XCTAssertNotNil(
      NestedStageOneDescription(
        mode: arm4K.mode, packedConfiguration: arm4K.packedConfiguration,
        rootIntermediateAddress: 0x1000))
    XCTAssertNotNil(
      NestedStageOneDescription(
        mode: arm16K.mode, packedConfiguration: arm16K.packedConfiguration,
        rootIntermediateAddress: 0x4000))
    XCTAssertNil(
      NestedStageOneDescription(
        mode: arm16K.mode, packedConfiguration: arm16K.packedConfiguration,
        rootIntermediateAddress: 0x1000),
      "a 16 KiB granule root cannot be merely 4 KiB aligned")

    for description in [
      NestedStageOneDescription.x64(
        configuration: X64StageOneConfiguration(), rootIntermediateAddress: 0x1000),
      NestedStageOneDescription.rv64(
        configuration: RVStageOneConfiguration(), rootIntermediateAddress: 0x1000),
    ] {
      XCTAssertNil(
        NestedStageOneDescription(
          mode: description.mode, packedConfiguration: description.packedConfiguration,
          rootIntermediateAddress: 0x801))
      XCTAssertNotNil(
        NestedStageOneDescription(
          mode: description.mode, packedConfiguration: description.packedConfiguration,
          rootIntermediateAddress: 0x1000))
    }
  }


  func testStageOneDescriptionsRejectRootsOutsidePhysicalWidth() {
    let arm = NestedStageOneDescription.arm(
      configuration: ArmStageOneConfiguration(physicalBits: 48),
      rootIntermediateAddress: 0x1000)
    let x64 = NestedStageOneDescription.x64(
      configuration: X64StageOneConfiguration(physicalBits: 48),
      rootIntermediateAddress: 0x1000)
    let rv = NestedStageOneDescription.rv64(
      configuration: RVStageOneConfiguration(physicalBits: 50),
      rootIntermediateAddress: 0x1000)
    for (description, root) in [
      (arm, UInt64(1) << 48),
      (x64, UInt64(1) << 48),
      (rv, UInt64(1) << 50),
    ] {
      XCTAssertNil(
        NestedStageOneDescription(
          mode: description.mode, packedConfiguration: description.packedConfiguration,
          rootIntermediateAddress: root))
    }

    let lpa2 = NestedStageOneDescription.arm(
      configuration: ArmStageOneConfiguration(
        physicalBits: 52, largePhysicalAddresses: true),
      rootIntermediateAddress: 0x1000)
    XCTAssertNotNil(
      NestedStageOneDescription(
        mode: lpa2.mode, packedConfiguration: lpa2.packedConfiguration,
        rootIntermediateAddress: UInt64(1) << 50))
  }

  func testRVSvnapotEncodingIsReservedWithoutEvidence() {
    let (memory, stage2) = makeIdentityMachine()
    let frame: UInt64 = 0x40000
    let va: UInt64 = 0x4678
    let leaf = rvNapotLeaf(frame, flags: 1 << 1 | 1 << 2 | 1 << 4)
    let table = makeRVNapotTables(memory, leaf: leaf, va: va)
    let walker = RVStageOneWalker(configuration: RVStageOneConfiguration(levels: 3))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
    XCTAssertEqual(memory.readWord(table.leafTable), leaf)
  }

  func testRVSvnapotReplicationTranslatesAcrossTheContiguousRange() {
    let (memory, stage2) = makeIdentityMachine()
    let frame: UInt64 = 0x40000
    let firstVA: UInt64 = 0x4678
    let lastVA: UInt64 = 0xf000
    let leaf = rvNapotLeaf(frame, flags: 1 << 1 | 1 << 2 | 1 << 4)
    let table = makeRVNapotTables(memory, leaf: leaf, va: firstVA)
    // RSW state is software-owned and does not make one copy a different
    // translation. Hardware access-state updates are likewise per 4 KiB copy.
    _ = memory.store64(table.leafTable, leaf | 1 << 8)
    let walker = RVStageOneWalker(
      configuration: RVStageOneConfiguration(levels: 3, svnapot: true))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: firstVA, rootIntermediateAddress: table.root, operation: .write,
        privilege: .user, stage2: stage2, memory: memory),
      .translated(
        hostAddress: frame + firstVA, intermediateAddress: frame + firstVA,
        permissions: [.read, .write]))

    let firstIndex = (firstVA >> 12) & 511
    XCTAssertEqual(memory.readWord(table.leafTable + firstIndex * 8), leaf | 1 << 6 | 1 << 7)
    XCTAssertEqual(memory.readWord(table.leafTable), leaf | 1 << 8)

    // Accessed/dirty divergence across aliases is normal hardware state; the
    // direct walk consumes the PTE its own index selects.
    XCTAssertEqual(
      walker.translate(
        virtualAddress: lastVA, rootIntermediateAddress: table.root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .translated(
        hostAddress: frame + lastVA, intermediateAddress: frame + lastVA,
        permissions: [.read, .write]))
  }

  func testRVSvnapotRejectsWrongShapeEvenWithEvidence() {
    let (memory, stage2) = makeIdentityMachine()
    let va: UInt64 = 0x678
    // The low-PPN pattern is 1 rather than the architecture's 64 KiB marker 8.
    let leaf = rvLeaf(0x41000, flags: 1 << 1 | 1 << 2 | 1 << 4) | UInt64(1) << 63
    let table = makeRVTables(memory, leaf: leaf, va: va)
    let walker = RVStageOneWalker(
      configuration: RVStageOneConfiguration(levels: 3, svnapot: true))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }

  func testRVPBMTIsReservedWithoutSvpbmtEvidence() {
    let (memory, stage2) = makeIdentityMachine()
    let va: UInt64 = 0x678
    let leaf = rvLeaf(0x20000, flags: 1 << 1 | 1 << 2 | 1 << 4) | UInt64(1) << 61
    let table = makeRVTables(memory, leaf: leaf, va: va)
    let walker = RVStageOneWalker(configuration: RVStageOneConfiguration(levels: 3))

    XCTAssertEqual(
      walker.translate(
        virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
        privilege: .user, stage2: stage2, memory: memory),
      .fault(.stage1Reserved(va)))
  }

  func testRVPBMTThreeAndUpperExtensionBitsAreReservedWithSvpbmtEvidence() {
    for metadata in [UInt64(3) << 61, UInt64(1) << 59, UInt64(1) << 60] {
      let (memory, stage2) = makeIdentityMachine()
      let va: UInt64 = 0x678
      let leaf = rvLeaf(0x20000, flags: 1 << 1 | 1 << 2 | 1 << 4) | metadata
      let table = makeRVTables(memory, leaf: leaf, va: va)
      let walker = RVStageOneWalker(
        configuration: RVStageOneConfiguration(levels: 3, svpbmt: true))

      XCTAssertEqual(
        walker.translate(
          virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
          privilege: .user, stage2: stage2, memory: memory),
        .fault(.stage1Reserved(va)))
    }
  }

  func testRVUpperSoftwareBitsTranslateOnlyWithSvrswEvidence() {
    let metadata = UInt64(1) << 59 | UInt64(1) << 60
    for softwareBits in [false, true] {
      let (memory, stage2) = makeIdentityMachine()
      let data: UInt64 = 0x20000
      let va: UInt64 = 0x678
      let leaf = rvLeaf(data, flags: 1 << 1 | 1 << 2 | 1 << 4) | metadata
      let table = makeRVTables(memory, leaf: leaf, va: va)
      // Svrsw60t59b applies to every PTE, including table references. This
      // virtual address selects index zero at both upper levels.
      _ = memory.store64(table.root, memory.readWord(table.root) | metadata)
      _ = memory.store64(0x11000, memory.readWord(0x11000) | metadata)
      let walker = RVStageOneWalker(
        configuration: RVStageOneConfiguration(
          levels: 3, physicalBits: 56, softwareBits60To59: softwareBits))

      XCTAssertEqual(
        walker.translate(
          virtualAddress: va, rootIntermediateAddress: table.root, operation: .read,
          privilege: .user, stage2: stage2, memory: memory),
        softwareBits
          ? .translated(
            hostAddress: data + va, intermediateAddress: data + va,
            permissions: [.read, .write])
          : .fault(.stage1Reserved(va)))
    }
  }

  func testRVPBMTMetadataDoesNotBecomePhysicalAddressOrFaultTranslation() {
    for pbmt in [UInt64(1), 2] {
      let (memory, stage2) = makeIdentityMachine()
      let data: UInt64 = 0x20000
      let va: UInt64 = 0x678
      let leaf = rvLeaf(data, flags: 1 << 1 | 1 << 2 | 1 << 4) | pbmt << 61
      let table = makeRVTables(memory, leaf: leaf, va: va)
      let walker = RVStageOneWalker(
        configuration: RVStageOneConfiguration(levels: 3, physicalBits: 56, svpbmt: true))

      XCTAssertEqual(
        walker.translate(
          virtualAddress: va, rootIntermediateAddress: table.root, operation: .write,
          privilege: .user, stage2: stage2, memory: memory),
        .translated(hostAddress: data + va, intermediateAddress: data + va, permissions: [.read, .write]),
        "PBMT \(pbmt) is cache metadata, not a high physical-address bit")
    }
  }


  func testArmHighHalfBankSelectsIndependentBanksAndFaultsTheCanonicalHole() {
    var (memory, stage2) = makeIdentityMachine()
    let lowRoot: UInt64 = 0x10000
    let lowLevel2: UInt64 = 0x14000
    let lowLevel3: UInt64 = 0x18000
    let lowData: UInt64 = 0x40000
    let highRoot: UInt64 = 0x20000
    let highLevel2: UInt64 = 0x24000
    let highLevel3: UInt64 = 0x28000
    let highData: UInt64 = 0x50000
    let lowVA: UInt64 = 0x2000

    _ = memory.store64(lowRoot, armTable(lowLevel2))
    _ = memory.store64(lowLevel2, armTable(lowLevel3))
    _ = memory.store64(lowLevel3, armLeaf(lowData, ap: 1, af: true))
    _ = memory.store64(highRoot, armTable(highLevel2))
    _ = memory.store64(highLevel2, armTable(highLevel3))
    _ = memory.store64(highLevel3, armLeaf(highData, ap: 1, af: true))

    let lowConfiguration = ArmStageOneConfiguration(
      virtualBits: 37, granuleShift: 14)
    let highConfiguration = ArmStageOneConfiguration(
      virtualBits: 38, granuleShift: 14)
    guard let low = NestedStageOneDescription(
      mode: 1, packedConfiguration: NestedStageOneDescription.arm(
        configuration: lowConfiguration, rootIntermediateAddress: lowRoot).packedConfiguration,
      rootIntermediateAddress: lowRoot),
      let high = NestedStageOneDescription(
        mode: 1, packedConfiguration: NestedStageOneDescription.arm(
          configuration: highConfiguration, rootIntermediateAddress: highRoot).packedConfiguration,
        rootIntermediateAddress: highRoot),
      let bank = ArmStageOneBank(low: low, high: high)
    else {
      XCTFail("valid aarch64 banks must construct")
      return
    }

    let highVA = (UInt64.max << 38) | lowVA
    let hole = (UInt64(1) << 37) | lowVA
    XCTAssertEqual(
      bank.translate(
        virtualAddress: lowVA, operation: .read, privilege: .user,
        stage2: stage2, memory: memory),
      .translated(
        hostAddress: lowData + lowVA, intermediateAddress: lowData + lowVA,
        permissions: .all))
    XCTAssertEqual(
      bank.translate(
        virtualAddress: highVA, operation: .read, privilege: .user,
        stage2: stage2, memory: memory),
      .translated(
        hostAddress: highData + lowVA, intermediateAddress: highData + lowVA,
        permissions: .all),
      "the TTBR1 canonical form must select the independent high table")
    XCTAssertEqual(
      bank.translate(
        virtualAddress: hole, operation: .read, privilege: .user,
        stage2: stage2, memory: memory),
      .fault(.nonCanonical(hole)),
      "the hole between TTBR0 and TTBR1 is neither table's input")
  }


}
