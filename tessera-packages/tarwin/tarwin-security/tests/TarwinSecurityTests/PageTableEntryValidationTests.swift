import XCTest

@testable import TarwinSecurity

// Builders spell each architecture's entry from its hardware fields so the
// tests state mappings, not magic words.
private func arm(
  address: UInt64, table: Bool = false, block: Bool = false, userAccess: Bool = false,
  readOnly: Bool = false, uxn: Bool = true, pxn: Bool = true, shareability: UInt64 = 3
) -> UInt64 {
  var word: UInt64 = address | 1 | (1 << 10) | shareability << 8
  if !block { word |= 2 }
  if table { return address | 3 }
  if userAccess { word |= 1 << 6; word |= 1 << 11 }
  if readOnly { word |= 1 << 7 }
  if uxn { word |= 1 << 54 }
  if pxn { word |= 1 << 53 }
  if (userAccess && !uxn) || !pxn { word |= 1 << 50 }
  return word
}

private func x64(
  address: UInt64, writable: Bool = false, user: Bool = false, large: Bool = false,
  noExecute: Bool = true
) -> UInt64 {
  var word: UInt64 = address | 1
  if writable { word |= 2 }
  if user { word |= 4 }
  if large { word |= 1 << 7 }
  if noExecute { word |= 1 << 63 }
  return word
}

private func rv(
  address: UInt64, r: Bool = false, w: Bool = false, x: Bool = false, user: Bool = false
) -> UInt64 {
  var word: UInt64 = ((address >> 12) << 10) | 1
  if r { word |= 2 }
  if w { word |= 4 }
  if x { word |= 8 }
  if user { word |= 16 }
  return word
}

private func allowed(
  _ word: UInt64, _ architecture: CpuArchitecture, depth: UInt8 = 0,
  space: PageTableSpace, role: PageRole?, format: ProtectedPageTableFormat? = nil,
  entryIndex: UInt16? = nil
) -> Bool {
  pageTableEntryWriteAllowed(
    word, architecture: architecture, depthFromLeaf: depth, space: space,
    targetRole: { _, _ in role }, format: format, entryIndex: entryIndex)
}

/// The exact final-level aarch64 GCS leaf constructors of the guarded
/// permission-indirection layout. In the 52-bit descriptor format the high
/// output bits occupy descriptor bits [9:8]; in the 48-bit format those
/// positions are the fixed inner-shareable encoding.
private func armGCS(address: UInt64, user: Bool, lpa2: Bool = false) -> UInt64 {
  let output: UInt64
  if lpa2 {
    output = (address & ((UInt64(1) << 50) - 1)) | ((address >> 50) << 8)
  } else {
    output = address | (UInt64(3) << 8)
  }
  return output | 3 | (UInt64(1) << 10) | (UInt64(1) << 54)
    | (user
      ? (UInt64(1) << 11) | (UInt64(1) << 51) | (UInt64(1) << 53)
      : UInt64(1) << 6)
}

/// The 52-bit aarch64 descriptor form of the test entry builder: output bits
/// [49:14] remain in place and output bits [51:50] occupy descriptor bits
/// [9:8]. These tests use small attribute encodings, so moving the high output
/// bits is the only format difference that matters here.
private func arm52(
  address: UInt64, table: Bool = false, block: Bool = false, userAccess: Bool = false,
  readOnly: Bool = false, uxn: Bool = true, pxn: Bool = true
) -> UInt64 {
  let low = address & ((UInt64(1) << 50) - 1)
  let high = (address >> 50) << 8
  return arm(
    address: low, table: table, block: block, userAccess: userAccess,
    readOnly: readOnly, uxn: uxn, pxn: pxn, shareability: 0) | high
}

final class PageTableEntryValidationTests: XCTestCase {
  func testOrdinaryMappingsOfEachKindAreAdmittedOnEveryArchitecture() {
    let page: UInt64 = 0x4000_0000
    // User read-write data.
    XCTAssertTrue(allowed(arm(address: page, userAccess: true), .aarch64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(
        x64(address: page, writable: true, user: true) | 0x60,
        .x64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(
        rv(address: page, r: true, w: true, user: true) | 0xc0,
        .rv64, space: .user, role: .anonymous))
    // User read-execute signed code.
    XCTAssertTrue(
      allowed(
        arm(address: page, userAccess: true, readOnly: true, uxn: false), .aarch64,
        space: .user, role: .signedImageCode))
    XCTAssertTrue(
      allowed(x64(address: page, user: true, noExecute: false), .x64, space: .user, role: .signedImageCode))
    XCTAssertTrue(
      allowed(rv(address: page, r: true, x: true, user: true), .rv64, space: .user, role: .sealedCompileCode))
    // Kernel code and kernel data.
    XCTAssertTrue(
      allowed(arm(address: page, readOnly: true, pxn: false), .aarch64, space: .kernel, role: .kernelCode))
    XCTAssertTrue(allowed(x64(address: page, noExecute: false), .x64, space: .kernel, role: .kernelCode))
    XCTAssertTrue(allowed(rv(address: page, r: true, x: true), .rv64, space: .kernel, role: .kernelCode))
    XCTAssertTrue(allowed(arm(address: page), .aarch64, space: .kernel, role: .kernelData))
    XCTAssertTrue(allowed(x64(address: page, writable: true), .x64, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        rv(address: page, r: true, w: true) | (UInt64(1) << 7),
        .rv64, space: .kernel, role: .kernelData))
    // Removing a translation needs no role at all.
    for architecture in [CpuArchitecture.aarch64, .x64, .rv64] {
      XCTAssertTrue(allowed(0, architecture, space: .user, role: nil))
      XCTAssertTrue(allowed(0, architecture, depth: 2, space: .kernel, role: nil))
    }
  }

  func testNotPresentPublicationIsExactlyZeroOnEveryArchitecture() {
    // Zero is the one removal word. Hardware may architecturally ignore other
    // bits while the present/valid bit is clear, but no Tarwin constructor or
    // break-before-make step publishes them: backing ownership lives in memory
    // metadata, not as unvalidated noise in protected page-table storage.
    let aarch64NonzeroInvalid = UInt64(1) << 10
    let x64NonzeroInvalid = UInt64(1) << 63
    let rv64NonzeroInvalid = UInt64(1) << 8
    let rv64ExtendedInvalid = UInt64(1) << 59
    let rv64Extended = ProtectedPageTableFormat.rv64(sv57: false, extendedSoftwareBits: true)

    for depth in UInt8(0)...UInt8(3) {
      XCTAssertTrue(allowed(0, .aarch64, depth: depth, space: .user, role: nil))
      XCTAssertFalse(
        allowed(aarch64NonzeroInvalid, .aarch64, depth: depth, space: .user, role: nil))
      XCTAssertTrue(allowed(0, .x64, depth: depth, space: .kernel, role: nil))
      XCTAssertFalse(
        allowed(x64NonzeroInvalid, .x64, depth: depth, space: .kernel, role: nil))
      XCTAssertTrue(allowed(0, .rv64, depth: depth, space: .user, role: nil))
      XCTAssertFalse(
        allowed(rv64NonzeroInvalid, .rv64, depth: depth, space: .user, role: nil))
      XCTAssertFalse(
        allowed(
          rv64NonzeroInvalid, .rv64, depth: depth, space: .user, role: nil,
          format: rv64Extended))
      XCTAssertFalse(
        allowed(
          rv64ExtendedInvalid, .rv64, depth: depth, space: .user, role: nil,
          format: rv64Extended))
    }

    XCTAssertEqual(
      decodePageTableEntry(0, architecture: .aarch64, depthFromLeaf: 0, space: .user),
      .notPresent)
    XCTAssertNil(
      decodePageTableEntry(
        aarch64NonzeroInvalid, architecture: .aarch64, depthFromLeaf: 0, space: .user))
    XCTAssertEqual(
      decodePageTableEntry(0, architecture: .x64, depthFromLeaf: 0, space: .kernel),
      .notPresent)
    XCTAssertNil(
      decodePageTableEntry(
        x64NonzeroInvalid, architecture: .x64, depthFromLeaf: 0, space: .kernel))
    XCTAssertEqual(
      decodePageTableEntry(0, architecture: .rv64, depthFromLeaf: 0),
      .notPresent)
    XCTAssertNil(
      decodePageTableEntry(rv64NonzeroInvalid, architecture: .rv64, depthFromLeaf: 0))
  }

  func testWritableExecutableIsRefusedWhateverTheRole() {
    let page: UInt64 = 0x8000_0000
    for role in [PageRole.anonymous, .signedImageCode, .sealedCompileCode, .kernelCode, .kernelData] {
      XCTAssertFalse(
        allowed(arm(address: page, userAccess: true, uxn: false), .aarch64, space: .user, role: role))
      XCTAssertFalse(
        allowed(
          x64(address: page, writable: true, user: true, noExecute: false), .x64, space: .user,
          role: role))
      XCTAssertFalse(
        allowed(rv(address: page, r: true, w: true, x: true, user: true), .rv64, space: .user, role: role))
      XCTAssertFalse(allowed(arm(address: page, pxn: false), .aarch64, space: .kernel, role: role))
      XCTAssertFalse(
        allowed(x64(address: page, writable: true, noExecute: false), .x64, space: .kernel, role: role))
      XCTAssertFalse(
        allowed(rv(address: page, r: true, w: true, x: true), .rv64, space: .kernel, role: role))
    }
    // AArch64 can split the two halves of W^X across modes: writable by the
    // kernel, execute-only for user mode. That is still one writable,
    // executable page.
    XCTAssertFalse(allowed(arm(address: page, uxn: false), .aarch64, space: .user, role: .signedImageCode))
  }

  func testCodePagesAreNeverMappedWritable() {
    let page: UInt64 = 0x8000_0000
    for role in [PageRole.signedImageCode, .sealedCompileCode] {
      XCTAssertFalse(allowed(arm(address: page, userAccess: true), .aarch64, space: .user, role: role))
      XCTAssertFalse(
        allowed(x64(address: page, writable: true, user: true), .x64, space: .user, role: role))
      XCTAssertFalse(
        allowed(rv(address: page, r: true, w: true, user: true), .rv64, space: .user, role: role))
    }
    XCTAssertFalse(allowed(arm(address: page), .aarch64, space: .kernel, role: .kernelCode))
    XCTAssertFalse(allowed(x64(address: page, writable: true), .x64, space: .kernel, role: .kernelCode))
    XCTAssertFalse(allowed(rv(address: page, r: true, w: true), .rv64, space: .kernel, role: .kernelCode))
  }

  func testRv64HostStageOneLeavesAreReadCapable() {
    let page: UInt64 = 0x4000_0000

    // rv64 hardware has an execute-only encoding, but Tarwin's memory-object
    // contract requires read permission before publication, the rv64 user
    // constructors set R in every ordinary leaf and the rv64 translation
    // format decodes only user+readable leaves. Execute-only is a guest
    // second-stage permission contract, not host stage-one publication state.
    let userExecuteOnly = rv(address: page, x: true, user: true)
    XCTAssertFalse(allowed(userExecuteOnly, .rv64, space: .user, role: .signedImageCode))
    XCTAssertNil(decodePageTableEntry(userExecuteOnly, architecture: .rv64, depthFromLeaf: 0))
    let kernelExecuteOnly = rv(address: page, x: true)
    XCTAssertFalse(allowed(kernelExecuteOnly, .rv64, space: .kernel, role: .kernelCode))
    XCTAssertFalse(
      allowed(
        rv(address: 0x4200_0000, x: true, user: true), .rv64, depth: 1,
        space: .user, role: .signedImageCode))
    let napotExecuteOnly = rv(address: 0x4001_8000, x: true, user: true) | (UInt64(1) << 63)
    XCTAssertFalse(allowed(napotExecuteOnly, .rv64, space: .user, role: .signedImageCode))

    // Read-execute remains the exact code form in both halves, and the
    // W-without-R Zicfiss control-flow encoding is not treated as an
    // ordinary unreadable data leaf.
    XCTAssertTrue(
      allowed(rv(address: page, r: true, x: true, user: true), .rv64, space: .user, role: .signedImageCode))
    XCTAssertTrue(allowed(rv(address: page, r: true, x: true), .rv64, space: .kernel, role: .kernelCode))
    XCTAssertTrue(
      allowed(rv(address: page, w: true, user: true), .rv64, space: .user, role: .anonymous))
  }

  func testKernelMemoryNeverReachesUserMode() {
    let page: UInt64 = 0x8000_0000
    for role in [PageRole.kernelCode, .kernelData, .pageTable, .protectedRecord] {
      XCTAssertFalse(
        allowed(arm(address: page, userAccess: true, readOnly: true), .aarch64, space: .user, role: role))
      XCTAssertFalse(allowed(x64(address: page, user: true), .x64, space: .user, role: role))
      XCTAssertFalse(allowed(rv(address: page, r: true, user: true), .rv64, space: .user, role: role))
      // Execute-only reach counts as reach.
      XCTAssertFalse(
        allowed(arm(address: page, readOnly: true, uxn: false), .aarch64, space: .user, role: role))
    }
    // A user-reachable entry has no place in the kernel half, and a
    // kernel-only entry none in a process's half.
    XCTAssertFalse(allowed(arm(address: page, userAccess: true), .aarch64, space: .kernel, role: .anonymous))
    XCTAssertFalse(allowed(x64(address: page, user: true), .x64, space: .kernel, role: .anonymous))
    XCTAssertFalse(allowed(rv(address: page, r: true, user: true), .rv64, space: .kernel, role: .anonymous))
    XCTAssertFalse(allowed(arm(address: page), .aarch64, space: .user, role: .kernelData))
    XCTAssertFalse(allowed(x64(address: page, writable: true), .x64, space: .user, role: .kernelData))
    XCTAssertFalse(allowed(rv(address: page, r: true), .rv64, space: .user, role: .kernelData))
    // UXN never grants user access by itself: with AP user access clear the
    // mapping is kernel-only whether or not the user execute-never bit is
    // set. That behavioral fact does not make both encodings produced state,
    // though: Tarwin's kernel constructors always set UXN, so the clear form
    // is foreign permission-word state even though it remains kernel-only.
    XCTAssertFalse(
      allowed(arm(address: page, uxn: false), .aarch64, space: .kernel, role: .kernelData))
  }

  func testAarch64DirectKernelLeavesCarryConstructorUXNExactly() {
    let page: UInt64 = 0x4000_0000

    // The direct-layout kernel leaf constructors set UXN on every kernel-half
    // leaf and PXN according to execute authority. Clearing UXN cannot widen
    // a user-inaccessible leaf, but no constructor, hardware update or
    // protection edit produces the clear form; accepting it would launder
    // foreign permission-bit state because its access result happens to
    // coincide with the constructor encoding.
    let writable = arm(address: page)
    XCTAssertTrue(allowed(writable, .aarch64, space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(writable & ~(UInt64(1) << 54), .aarch64, space: .kernel, role: .kernelData))

    let readOnly = arm(address: page, readOnly: true)
    XCTAssertTrue(allowed(readOnly, .aarch64, space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(readOnly & ~(UInt64(1) << 54), .aarch64, space: .kernel, role: .kernelData))

    let code = arm(address: page, readOnly: true, pxn: false)
    XCTAssertTrue(allowed(code, .aarch64, space: .kernel, role: .kernelCode))
    XCTAssertFalse(
      allowed(code & ~(UInt64(1) << 54), .aarch64, space: .kernel, role: .kernelCode))

    let device = arm(address: page, shareability: 2) | (UInt64(1) << 2)
    XCTAssertTrue(allowed(device, .aarch64, space: .kernel, role: .deviceMemory))
    XCTAssertFalse(
      allowed(device & ~(UInt64(1) << 54), .aarch64, space: .kernel, role: .deviceMemory))

    // The same constructor bit is exact at block depth. A user executable
    // leaf still clears UXN as its permission meaning requires; the rule is
    // not that bit 54 is universally set.
    let block = arm(address: page, block: true)
    XCTAssertTrue(allowed(block, .aarch64, depth: 1, space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(
        block & ~(UInt64(1) << 54), .aarch64, depth: 1,
        space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        arm(address: page, userAccess: true, readOnly: true, uxn: false), .aarch64,
        space: .user, role: .signedImageCode))

    // Under permission indirection bit 54 is part of the architectural
    // PIIndex rather than a separate constructor invariant. The valid kernel
    // read-write index remains admitted there, while clearing UXN changes the
    // index to an unassigned one and is already refused as malformed rather
    // than as harmless ignored state.
    let guarded = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true)
    XCTAssertTrue(
      allowed(writable, .aarch64, space: .kernel, role: .kernelData, format: guarded))
    XCTAssertFalse(
      allowed(
        writable & ~(UInt64(1) << 54), .aarch64,
        space: .kernel, role: .kernelData, format: guarded))
  }

  func testKernelExecutesOnlyKernelCodeAndNeverUserReachablePages() {
    let page: UInt64 = 0x8000_0000
    // A user code page the kernel could also execute (PXN clear).
    XCTAssertFalse(
      allowed(
        arm(address: page, userAccess: true, readOnly: true, uxn: false, pxn: false), .aarch64,
        space: .user, role: .signedImageCode))
    XCTAssertFalse(
      allowed(
        arm(address: page, userAccess: true, readOnly: true, pxn: false), .aarch64,
        space: .user, role: .anonymous))
    // Kernel-executable mappings of anything but kernel code.
    for role in [PageRole.anonymous, .kernelData, .signedImageCode, .guestRam, .deviceMemory, .pageTable] {
      XCTAssertFalse(
        allowed(arm(address: page, readOnly: true, pxn: false), .aarch64, space: .kernel, role: role))
      XCTAssertFalse(allowed(x64(address: page, noExecute: false), .x64, space: .kernel, role: role))
      XCTAssertFalse(allowed(rv(address: page, r: true, x: true), .rv64, space: .kernel, role: role))
    }
  }

  func testNextLevelPointersNameOnlyPageTablePages() {
    let table: UInt64 = 0x4000_0000
    let words: [(UInt64, CpuArchitecture)] = [
      (arm(address: table, table: true), .aarch64), (x64(address: table, writable: true, user: true, noExecute: false), .x64),
      (rv(address: table), .rv64),
    ]
    for (word, architecture) in words {
      XCTAssertTrue(allowed(word, architecture, depth: 1, space: .user, role: .pageTable))
      for role in [PageRole.anonymous, .kernelData, .protectedRecord, .signedImageCode] {
        XCTAssertFalse(allowed(word, architecture, depth: 1, space: .user, role: role))
      }
      XCTAssertFalse(allowed(word, architecture, depth: 1, space: .user, role: nil))
    }
  }

  func testRoleIsReadForTheExactExtentTheEntryNames() {
    var seen: [(UInt64, UInt64)] = []
    let record: (UInt64, UInt64) -> PageRole? = { address, bytes in
      seen.append((address, bytes))
      return .anonymous
    }
    let x64With1GiB = ProtectedPageTableFormat.x64(la57: false, page1GiB: true)
    let cases: [(UInt64, CpuArchitecture, UInt8, UInt64, UInt64, ProtectedPageTableFormat?)] = [
      (arm(address: 0x4000_C000, userAccess: true), .aarch64, 0, 0x4000_C000, 16_384, nil),
      (arm(address: 0x4200_0000, block: true, userAccess: true), .aarch64, 1, 0x4200_0000, 32 << 20, nil),
      (x64(address: 0x4000_3000, user: true), .x64, 0, 0x4000_3000, 4_096, nil),
      (x64(address: 0x4020_0000, user: true, large: true), .x64, 1, 0x4020_0000, 2 << 20, nil),
      (x64(address: 0x8000_0000, user: true, large: true), .x64, 2, 0x8000_0000, 1 << 30, x64With1GiB),
      (rv(address: 0x4000_3000, r: true, user: true), .rv64, 0, 0x4000_3000, 4_096, nil),
      (rv(address: 0x4020_0000, r: true, user: true), .rv64, 1, 0x4020_0000, 2 << 20, nil),
      // Contiguous 64 KiB range.
      (rv(address: 0x4001_8000, r: true, user: true) | (1 << 63), .rv64, 0, 0x4001_0000, 65_536, nil),
    ]
    for (word, architecture, depth, address, bytes, format) in cases {
      seen.removeAll()
      XCTAssertTrue(
        pageTableEntryWriteAllowed(
          word, architecture: architecture, depthFromLeaf: depth, space: .user,
          targetRole: record, format: format))
      XCTAssertEqual(seen.count, 1)
      XCTAssertEqual(seen.first?.0, address)
      XCTAssertEqual(seen.first?.1, bytes)
    }
    // An extent of unknown or mixed role is refused.
    XCTAssertFalse(allowed(x64(address: 0x4020_0000, user: true, large: true), .x64, depth: 1, space: .user, role: nil))
  }

  func testReservedAndUnproducedEncodingsAreRefused() {
    // AArch64: level 3 block encoding; blocks above level 2; misaligned block.
    XCTAssertFalse(allowed(arm(address: 0x4000_0000, block: true), .aarch64, depth: 0, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(arm(address: 0x4000_0000, block: true), .aarch64, depth: 2, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(arm(address: 0x4202_0000, block: true), .aarch64, depth: 1, space: .kernel, role: .kernelData))
    // FEAT_BBM's block-translation hint is not one the kernel produces, and
    // the decoder has no evidence that the CPU defines the bit; the entry is
    // unproduced here rather than a valid alias of the aligned block.
    XCTAssertFalse(
      allowed(
        arm(address: 0x4200_0000, block: true) | (UInt64(1) << 16), .aarch64,
        depth: 1, space: .kernel, role: .kernelData))
    // x64: page-size bit in an upper level; misaligned large page.
    XCTAssertFalse(allowed(x64(address: 0x4000_0000, large: true), .x64, depth: 3, space: .kernel, role: .pageTable))
    XCTAssertFalse(allowed(x64(address: 0x4020_2000, large: true), .x64, depth: 1, space: .kernel, role: .kernelData))
    // rv64: write-plus-execute without read; a write-only encoding above the
    // last level; pointer at the last level; misaligned superpage; reserved
    // high bits; pointer carrying the user bit; undefined contiguous pattern.
    XCTAssertFalse(allowed(rv(address: 0x4000_0000, w: true, x: true), .rv64, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(rv(address: 0x4000_0000, w: true), .rv64, depth: 1, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(rv(address: 0x4000_0000), .rv64, depth: 0, space: .kernel, role: .pageTable))
    XCTAssertFalse(allowed(rv(address: 0x4000_1000, r: true), .rv64, depth: 1, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(rv(address: 0x4000_0000, r: true) | (1 << 54), .rv64, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(rv(address: 0x4000_0000, user: true), .rv64, depth: 1, space: .user, role: .pageTable))
    XCTAssertFalse(allowed(rv(address: 0x4000_0000) | (1 << 5), .rv64, depth: 1, space: .user, role: .pageTable))
    XCTAssertFalse(allowed(rv(address: 0x4000_1000, r: true) | (1 << 63), .rv64, space: .kernel, role: .kernelData))
    // Depths the architecture does not have.
    XCTAssertFalse(allowed(arm(address: 0x4000_0000), .aarch64, depth: 4, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(x64(address: 0x4000_0000), .x64, depth: 5, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(rv(address: 0x4000_0000, r: true), .rv64, depth: 4, space: .kernel, role: .kernelData))
  }

  func testMachineFormatEvidenceControlsOptionalFormats() {
    // A five-level x64 root slot exists only with LA57 evidence.
    let x64RootPointer = x64(address: 0x1_0000_0000, writable: true, user: true, noExecute: false)
    XCTAssertFalse(allowed(x64RootPointer, .x64, depth: 4, space: .user, role: .pageTable))
    XCTAssertTrue(
      allowed(
        x64RootPointer, .x64, depth: 4, space: .user, role: .pageTable,
        format: .x64(
          la57: true, page1GiB: false,
          addressing: .architecturalMaximumUnencrypted)))

    // A 1 GiB x64 leaf is an optional processor encoding, not part of the
    // unconditional four-level profile.
    let x64OneGiB = x64(address: 0x4000_0000, user: true, large: true)
    XCTAssertFalse(allowed(x64OneGiB, .x64, depth: 2, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(
        x64OneGiB, .x64, depth: 2, space: .user, role: .anonymous,
        format: .x64(la57: false, page1GiB: true)))

    // The 64 GiB aarch64 level-one block exists only in the FEAT_LPA2
    // descriptor format, and only in the kernel half: section 13.2 reserves
    // that translation grain for the direct map, so no machine evidence
    // admits it in a user table.
    let arm64GiBUser = arm52(address: UInt64(1) << 36, block: true, userAccess: true)
    XCTAssertFalse(allowed(arm64GiBUser, .aarch64, depth: 2, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(
        arm64GiBUser, .aarch64, depth: 2, space: .user, role: .anonymous,
        format: .aarch64(
          lpa2: true, permissionIndirection: false,
          addressing: .architecturalMaximum)))
    let arm64GiBKernel = arm52(address: UInt64(1) << 36, block: true)
    XCTAssertFalse(allowed(arm64GiBKernel, .aarch64, depth: 2, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        arm64GiBKernel, .aarch64, depth: 2, space: .kernel, role: .kernelData,
        format: .aarch64(
          lpa2: true, permissionIndirection: false,
          addressing: .architecturalMaximum)))

    // Sv57 has one more level than Sv48. A table pointer at depth 4 is
    // malformed in Sv48 and valid with exact Sv57 evidence.
    let rv57RootPointer = rv(address: 0x4000_0000)
    XCTAssertFalse(allowed(rv57RootPointer, .rv64, depth: 4, space: .kernel, role: .pageTable))
    XCTAssertTrue(
      allowed(
        rv57RootPointer, .rv64, depth: 4, space: .kernel, role: .pageTable,
        format: .rv64(
          sv57: true, extendedSoftwareBits: false,
          addressing: .architecturalMaximum)))

    // Evidence for one architecture is malformed evidence for another.
    XCTAssertFalse(
      allowed(
        rv(address: 0x4000_0000, r: true), .rv64, space: .kernel, role: .kernelData,
        format: .aarch64(lpa2: false, permissionIndirection: false)))
  }

  func testAarch64PhysicalWidthAndExtentAreExact() throws {
    // The width is one of the PARange values Tarwin's translation-control
    // constructor programs, not an arbitrary integer or an assumption from
    // the descriptor container.
    XCTAssertNil(Aarch64PageTableAddressing(physicalAddressBits: 31))
    XCTAssertNil(Aarch64PageTableAddressing(physicalAddressBits: 33))
    XCTAssertNil(Aarch64PageTableAddressing(physicalAddressBits: 54))
    let admittedWidths: [UInt8] = [32, 36, 40, 42, 44, 48, 52]
    for width in admittedWidths {
      XCTAssertNotNil(Aarch64PageTableAddressing(physicalAddressBits: width))
    }

    // Omission is the fail-closed 32-bit profile rather than an assumption
    // that the 48-bit descriptor format is implemented in full.
    let firstAbove32Bit = arm(address: 0x1_0000_0000, userAccess: true)
    XCTAssertFalse(allowed(firstAbove32Bit, .aarch64, space: .user, role: .anonymous))
    let width40 = try XCTUnwrap(Aarch64PageTableAddressing(physicalAddressBits: 40))
    let format40 = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, addressing: width40)
    XCTAssertTrue(
      allowed(firstAbove32Bit, .aarch64, space: .user, role: .anonymous, format: format40))
    XCTAssertFalse(
      allowed(
        arm(address: UInt64(1) << 40, userAccess: true), .aarch64,
        space: .user, role: .anonymous, format: format40))

    // The final 16 KiB frame below 4 GiB ends exactly at the minimum-width
    // boundary and remains valid in that profile.
    let last32BitFrame = arm(address: 0xffff_c000, userAccess: true)
    XCTAssertTrue(allowed(last32BitFrame, .aarch64, space: .user, role: .anonymous))

    // Branch pointers use the same output-width boundary because the walker
    // must be able to read the child table they name.
    let highBranch = arm(address: 0x1_0000_0000, table: true)
    XCTAssertFalse(
      allowed(highBranch, .aarch64, depth: 1, space: .user, role: .pageTable))
    XCTAssertTrue(
      allowed(
        highBranch, .aarch64, depth: 1, space: .user, role: .pageTable,
        format: format40))

    // FEAT_LPA2 widens the descriptor container; it does not widen the
    // machine's proved output width. The frame at 2^48 is representable in
    // the 52-bit encoding but is admitted only with 52-bit output evidence.
    let at48 = arm52(address: UInt64(1) << 48, userAccess: true)
    let width48 = try XCTUnwrap(Aarch64PageTableAddressing(physicalAddressBits: 48))
    let lpa2Width48 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: false, addressing: width48)
    let lpa2Width52 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: false, addressing: .architecturalMaximum)
    XCTAssertFalse(
      allowed(at48, .aarch64, space: .user, role: .anonymous, format: lpa2Width48))
    XCTAssertTrue(
      allowed(at48, .aarch64, space: .user, role: .anonymous, format: lpa2Width52))

    // Large-leaf byte count is part of the same boundary. A 64 GiB level-one
    // block at physical zero starts inside every width but fits only the
    // architectural maximum; a narrower proved width must not publish a tail
    // outside the memory owner's physical vocabulary. The grain exists only
    // in the kernel half (section 13.2 reserves it for the direct map), so
    // the width boundary is proved there.
    let hugeLeaf = arm52(address: 0, block: true)
    XCTAssertFalse(
      allowed(hugeLeaf, .aarch64, depth: 2, space: .kernel, role: .kernelData, format: lpa2Width48))
    XCTAssertTrue(
      allowed(hugeLeaf, .aarch64, depth: 2, space: .kernel, role: .kernelData, format: lpa2Width52))
    // In a user table the same word is foreign translation-grain state in
    // every width, even the architectural maximum.
    let hugeUserLeaf = arm52(address: 0, block: true, userAccess: true)
    XCTAssertFalse(
      allowed(hugeUserLeaf, .aarch64, depth: 2, space: .user, role: .anonymous, format: lpa2Width52))
  }

  func testRv64PhysicalWidthAndExtentAreExact() throws {
    XCTAssertNil(Rv64PageTableAddressing(physicalAddressBits: 31))
    XCTAssertNil(Rv64PageTableAddressing(physicalAddressBits: 57))
    XCTAssertNotNil(Rv64PageTableAddressing(physicalAddressBits: 32))
    XCTAssertNotNil(Rv64PageTableAddressing(physicalAddressBits: 56))

    // As on x64, omission is the fail-closed 32-bit profile rather than an
    // assumption that the architectural PPN field is implemented in full.
    let firstAbove32Bit = rv(address: 0x1_0000_0000, r: true, user: true)
    XCTAssertFalse(allowed(firstAbove32Bit, .rv64, space: .user, role: .anonymous))
    let width40 = try XCTUnwrap(Rv64PageTableAddressing(physicalAddressBits: 40))
    let format40 = ProtectedPageTableFormat.rv64(
      sv57: false, extendedSoftwareBits: false, addressing: width40)
    XCTAssertTrue(
      allowed(firstAbove32Bit, .rv64, space: .user, role: .anonymous, format: format40))
    XCTAssertFalse(
      allowed(
        rv(address: UInt64(1) << 40, r: true, user: true), .rv64,
        space: .user, role: .anonymous, format: format40))

    // Branch pointers use the same implemented-width boundary because the
    // walker must be able to read the child table they name.
    let highBranch = rv(address: 0x1_0000_0000)
    XCTAssertFalse(
      allowed(highBranch, .rv64, depth: 1, space: .user, role: .pageTable))
    XCTAssertTrue(
      allowed(
        highBranch, .rv64, depth: 1, space: .user, role: .pageTable,
        format: format40))

    // Extent validity is exact through the top byte. A 64 KiB NAPOT leaf
    // ending exactly at 4 GiB fits the minimum width; one frame later does
    // not. The constructor's low-PPN pattern places the base 32 KiB before
    // the address spelling used here.
    let napotAtEnd = rv(address: 0xffff_8000, r: true, user: true) | (UInt64(1) << 63)
    XCTAssertTrue(allowed(napotAtEnd, .rv64, space: .user, role: .anonymous))
    let napotPastEnd = rv(address: 0x1_0000_8000, r: true, user: true) | (UInt64(1) << 63)
    XCTAssertFalse(allowed(napotPastEnd, .rv64, space: .user, role: .anonymous))

    // Large-leaf physical extent is part of the same boundary. A 1 GiB leaf
    // starting at 4 GiB is outside the minimum width even though the same
    // word is a valid shape with wider machine evidence.
    let gibLeafPastEnd = rv(address: 0x1_0000_0000, r: true)
    XCTAssertFalse(
      allowed(gibLeafPastEnd, .rv64, depth: 2, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        gibLeafPastEnd, .rv64, depth: 2, space: .kernel, role: .kernelData,
        format: .rv64(
          sv57: false, extendedSoftwareBits: false,
          addressing: .architecturalMaximum)))
  }

  func testRv64LeavesNeverExceedTheOneGiBPublicationGrain() throws {
    // Tarwin's rv64 host vocabulary ends at the 1 GiB grain: transparent
    // user promotion has only the 2 MiB and 1 GiB kinds, and the kernel
    // direct map publishes 1 GiB leaves at most. A leaf at depth three or
    // four is foreign translation-grain state in both halves, in both
    // translation modes, over every backing role and with complete machine
    // evidence, even though the architecture can encode it.
    let leaf512GiB = rv(address: 0, r: true)
    for depth in [UInt8(3), UInt8(4)] {
      for space in [PageTableSpace.user, .kernel] {
        for role in [PageRole.anonymous, .kernelData, .signedImageCode, .guestRam] {
          XCTAssertFalse(allowed(leaf512GiB, .rv64, depth: depth, space: space, role: role))
          XCTAssertFalse(
            allowed(
              leaf512GiB, .rv64, depth: depth, space: space, role: role,
              format: .rv64(
                sv57: true, extendedSoftwareBits: true,
                addressing: .architecturalMaximum)))
        }
      }
    }
    // The user variant of the same grain is no more admissible than the
    // supervisor one, in either mode.
    let userLeaf512GiB = rv(address: 0, r: true, user: true)
    XCTAssertFalse(allowed(userLeaf512GiB, .rv64, depth: 3, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(
        userLeaf512GiB, .rv64, depth: 4, space: .user, role: .anonymous,
        format: .rv64(
          sv57: true, extendedSoftwareBits: false,
          addressing: .architecturalMaximum)))
    // The 1 GiB depth-two grain keeps its user and kernel forms in both
    // modes exactly as before.
    let gibLeaf = rv(address: 0x4000_0000, r: true)
    XCTAssertTrue(allowed(gibLeaf, .rv64, depth: 2, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        gibLeaf, .rv64, depth: 2, space: .kernel, role: .kernelData,
        format: .rv64(
          sv57: true, extendedSoftwareBits: false,
          addressing: .architecturalMaximum)))
    let userGibLeaf = rv(address: 0x4000_0000, r: true, user: true)
    XCTAssertTrue(allowed(userGibLeaf, .rv64, depth: 2, space: .user, role: .anonymous))
    // Table pointers at the upper depths remain valid branch publication:
    // they are how the walk reaches the lower levels at all.
    let tablePointer = rv(address: 0x4000_0000)
    XCTAssertTrue(allowed(tablePointer, .rv64, depth: 3, space: .kernel, role: .pageTable))
    XCTAssertTrue(
      allowed(
        tablePointer, .rv64, depth: 4, space: .kernel, role: .pageTable,
        format: .rv64(
          sv57: true, extendedSoftwareBits: false,
          addressing: .architecturalMaximum)))
    // Spaceless inspection decodes no larger grain either: the refusal is a
    // property of the publication vocabulary, not of the write's half.
    XCTAssertNil(
      decodePageTableEntry(
        leaf512GiB, architecture: .rv64, depthFromLeaf: 3,
        format: .rv64(
          sv57: false, extendedSoftwareBits: false,
          addressing: .architecturalMaximum)))
  }

  func testX64PhysicalWidthAndEncryptionGeometryAreExact() throws {
    // Without width evidence the fail-closed profile reaches only the low
    // 4 GiB. Exact host-width evidence admits addresses inside that width and
    // still rejects the first bit above it.
    let bit32 = x64(address: 0x1_0000_0000, user: true)
    XCTAssertFalse(allowed(bit32, .x64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(
        bit32, .x64, space: .user, role: .anonymous,
        format: .x64(
          la57: false, page1GiB: false,
          addressing: .architecturalMaximumUnencrypted)))

    let width36 = try XCTUnwrap(X64PageTableAddressing(hostAddressBits: 36))
    let width36Format = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: width36)
    XCTAssertTrue(
      allowed(
        x64(address: 0x8_0000_0000, user: true), .x64, space: .user, role: .anonymous,
        format: width36Format))
    XCTAssertFalse(
      allowed(
        x64(address: 0x10_0000_0000, user: true), .x64, space: .user, role: .anonymous,
        format: width36Format))

    // The C-bit is an encryption control inside the descriptor field, not
    // part of the data frame number. The role lookup receives the reduced
    // data address with that control bit removed.
    let encrypted = try XCTUnwrap(
      X64PageTableAddressing(
        hostAddressBits: 48, amdEncryptedDataAddressBits: 43, amdEncryptionBitPosition: 46))
    let encryptedFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: encrypted)
    var seen: [(UInt64, UInt64)] = []
    let dataAddress = UInt64(1) << 42
    let encryptedEntry = x64(address: dataAddress, user: true) | (UInt64(1) << 46)
    XCTAssertTrue(
      pageTableEntryWriteAllowed(
        encryptedEntry, architecture: .x64, depthFromLeaf: 0, space: .user,
        targetRole: { address, bytes in
          seen.append((address, bytes))
          return .anonymous
        }, format: encryptedFormat))
    XCTAssertEqual(seen.first?.0, dataAddress)
    XCTAssertEqual(seen.first?.1, 4_096)
    XCTAssertFalse(
      allowed(encryptedEntry, .x64, space: .user, role: .deviceMemory, format: encryptedFormat))

    // Bits in the encryption-reduced gap other than the C-bit, and bits
    // elsewhere outside the data width, remain reserved rather than aliases.
    XCTAssertFalse(
      allowed(
        encryptedEntry | (UInt64(1) << 45), .x64, space: .user, role: .anonymous,
        format: encryptedFormat))
    XCTAssertFalse(
      allowed(
        x64(address: dataAddress * 2, user: true) | (UInt64(1) << 46), .x64,
        space: .user, role: .anonymous, format: encryptedFormat))

    // Intel's contiguous KeyID field is likewise metadata rather than data
    // address bits. Every value inside the activated width is representable;
    // ownership of individual KeyIDs remains memory-composition evidence.
    let intel = try XCTUnwrap(X64PageTableAddressing(hostAddressBits: 48, intelKeyIDBits: 5))
    XCTAssertEqual(intel.dataAddressBits, 43)
    let intelFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: intel)
    let keyedEntry = x64(address: dataAddress, user: true) | (UInt64(3) << 43)
    seen.removeAll()
    XCTAssertTrue(
      pageTableEntryWriteAllowed(
        keyedEntry, architecture: .x64, depthFromLeaf: 0, space: .user,
        targetRole: { address, bytes in
          seen.append((address, bytes))
          return .anonymous
        }, format: intelFormat))
    XCTAssertEqual(seen.first?.0, dataAddress)
    XCTAssertEqual(seen.first?.1, 4_096)
    XCTAssertFalse(
      allowed(keyedEntry, .x64, space: .user, role: .deviceMemory, format: intelFormat))
    XCTAssertFalse(
      allowed(
        keyedEntry | (UInt64(1) << 48), .x64, space: .user, role: .anonymous,
        format: intelFormat))

    XCTAssertNil(X64PageTableAddressing(hostAddressBits: 31))
    XCTAssertNil(X64PageTableAddressing(hostAddressBits: 53))
    XCTAssertNil(
      X64PageTableAddressing(
        hostAddressBits: 48, amdEncryptedDataAddressBits: 46, amdEncryptionBitPosition: 45))
    XCTAssertNil(
      X64PageTableAddressing(
        hostAddressBits: 46, amdEncryptedDataAddressBits: 43, amdEncryptionBitPosition: 46))
    XCTAssertNil(
      X64PageTableAddressing(
        hostAddressBits: 48, amdEncryptedDataAddressBits: 43, amdEncryptionBitPosition: 11))
    XCTAssertNil(X64PageTableAddressing(hostAddressBits: 48, intelKeyIDBits: 16))
    XCTAssertNil(X64PageTableAddressing(hostAddressBits: 40, intelKeyIDBits: 9))
  }

  func testX64ProtectionKeysRequirePrivilegeSpecificEvidence() throws {
    let key = UInt64(1) << 59
    let userLeaf = x64(address: 0x4000_0000, user: true) | key
    let kernelLeaf = x64(address: 0x4000_0000) | key
    let userKeys = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, userProtectionKeys: true)
    let supervisorKeys = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, supervisorProtectionKeys: true)
    let bothKeys = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false,
      userProtectionKeys: true, supervisorProtectionKeys: true)

    XCTAssertFalse(allowed(userLeaf, .x64, space: .user, role: .anonymous))
    XCTAssertFalse(allowed(kernelLeaf, .x64, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(userLeaf, .x64, space: .user, role: .anonymous, format: userKeys))
    XCTAssertFalse(
      allowed(userLeaf, .x64, space: .user, role: .anonymous, format: supervisorKeys))

    // A nonzero supervisor key is protected-storage ownership, not an
    // ordinary kernel-memory attribute. Mechanism evidence alone does not say
    // which nonzero key the gate owns, so nonzero-key publication fails closed
    // until the exact key is part of the format evidence.
    XCTAssertFalse(
      allowed(kernelLeaf, .x64, space: .kernel, role: .kernelData, format: supervisorKeys))
    XCTAssertFalse(
      allowed(kernelLeaf, .x64, space: .kernel, role: .kernelData, format: userKeys))
    let exactSupervisorKeys = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false,
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    let keyedProtected = x64(address: 0x4000_0000, writable: true) | key
    XCTAssertTrue(
      allowed(
        keyedProtected, .x64, space: .kernel, role: .protectedRecord,
        format: exactSupervisorKeys))
    XCTAssertTrue(
      allowed(
        keyedProtected, .x64, space: .kernel, role: .pageTable,
        format: exactSupervisorKeys))
    // Memory encryption geometry is orthogonal to the reduced frame-number
    // lookup, while the keyed writable publication also carries exact
    // encryption-domain ownership evidence. This format is the composition
    // whose protected alias is AMD-encrypted.
    let encrypted = try XCTUnwrap(
      X64PageTableAddressing(
        hostAddressBits: 48, amdEncryptedDataAddressBits: 43,
        amdEncryptionBitPosition: 46))
    let exactEncryptedKeys = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: encrypted,
      protectedMemoryEncryption: .amdEncrypted,
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    XCTAssertTrue(
      allowed(
        keyedProtected | (UInt64(1) << 46), .x64, space: .kernel,
        role: .protectedRecord, format: exactEncryptedKeys))
    XCTAssertFalse(
      allowed(
        keyedProtected, .x64, space: .kernel, role: .kernelData,
        format: exactSupervisorKeys))
    let wrongKey = (keyedProtected & ~(UInt64(0xF) << 59)) | (UInt64(2) << 59)
    XCTAssertFalse(
      allowed(
        wrongKey, .x64, space: .kernel,
        role: .protectedRecord, format: exactSupervisorKeys))
    XCTAssertFalse(
      allowed(
        x64(address: 0x4000_0000, writable: true), .x64, space: .kernel,
        role: .protectedRecord, format: exactSupervisorKeys))
    // Exact keyed-composition evidence does not outlaw a genuinely read-only
    // unkeyed inspection mapping of protected storage. The keyed exception is
    // only the port's writable publication shape.
    XCTAssertTrue(
      allowed(
        x64(address: 0x4000_0000), .x64, space: .kernel,
        role: .protectedRecord, format: exactSupervisorKeys))
    XCTAssertFalse(
      allowed(
        kernelLeaf, .x64, space: .kernel, role: .protectedRecord,
        format: exactSupervisorKeys))
    XCTAssertFalse(
      allowed(
        keyedProtected | (UInt64(1) << 7) | (UInt64(1) << 4), .x64, space: .kernel,
        role: .protectedRecord, format: exactSupervisorKeys))
    // CET's W-clear/D-set shadow-stack encoding has control-flow write
    // authority, but it is not the ordinary writable leaf the keyed port
    // publishes for protected storage.
    let keyedShadowStack = (keyedProtected & ~UInt64(2)) | (UInt64(1) << 6)
    XCTAssertFalse(
      allowed(
        keyedShadowStack, .x64, space: .kernel, role: .protectedRecord,
        format: exactSupervisorKeys))

    // The architectural key field exists only in leaves. Even with both
    // mechanisms admitted, a table pointer carrying it is not a Tarwin
    // encoding and must not be silently masked away.
    let keyedTable = x64(address: 0x4000_0000, writable: true, user: true, noExecute: false) | key
    XCTAssertFalse(
      allowed(
        keyedTable, .x64, depth: 1, space: .user, role: .pageTable, format: bothKeys))
  }

  func testX64KeyedProtectedMemoryEncryptionDomainIsExact() throws {
    let key = UInt64(1) << 59
    let keyedProtected = x64(address: 0x4000_0000, writable: true) | key

    // AMD's C-bit is binary alias ownership. With exact encrypted-alias
    // evidence the keyed port leaf must carry the bit; with exact
    // unencrypted-alias evidence it must not. Neither form is a weaker or
    // equivalent spelling of the other memory context.
    let amdAddressing = try XCTUnwrap(
      X64PageTableAddressing(
        hostAddressBits: 48, amdEncryptedDataAddressBits: 43,
        amdEncryptionBitPosition: 46))
    let amdEncrypted = keyedProtected | (UInt64(1) << 46)
    let amdFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: amdAddressing,
      protectedMemoryEncryption: .amdEncrypted,
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    XCTAssertTrue(
      allowed(
        amdEncrypted, .x64, space: .kernel, role: .protectedRecord,
        format: amdFormat))
    XCTAssertTrue(
      allowed(
        amdEncrypted, .x64, space: .kernel, role: .pageTable,
        format: amdFormat))
    XCTAssertFalse(
      allowed(
        keyedProtected, .x64, space: .kernel, role: .protectedRecord,
        format: amdFormat))
    let amdUnencryptedFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: amdAddressing,
      protectedMemoryEncryption: .unencrypted,
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    XCTAssertTrue(
      allowed(
        keyedProtected, .x64, space: .kernel, role: .protectedRecord,
        format: amdUnencryptedFormat))
    XCTAssertFalse(
      allowed(
        amdEncrypted, .x64, space: .kernel, role: .protectedRecord,
        format: amdUnencryptedFormat))
    let wrongVendor = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: amdAddressing,
      protectedMemoryEncryption: .intelKeyID(1),
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    XCTAssertFalse(
      allowed(
        amdEncrypted, .x64, space: .kernel, role: .protectedRecord,
        format: wrongVendor))

    // Intel's KeyID is a numeric encryption context inside the activated
    // contiguous field. The exact owned key must match; zero remains the
    // architectural unencrypted alias and can itself be exact composition
    // evidence while the KeyID reduction still governs data-address width.
    let intelAddressing = try XCTUnwrap(
      X64PageTableAddressing(hostAddressBits: 48, intelKeyIDBits: 4))
    let intelKeyFive = keyedProtected | (UInt64(5) << 44)
    let intelKeyFiveFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: intelAddressing,
      protectedMemoryEncryption: .intelKeyID(5),
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    XCTAssertTrue(
      allowed(
        intelKeyFive, .x64, space: .kernel, role: .protectedRecord,
        format: intelKeyFiveFormat))
    XCTAssertFalse(
      allowed(
        keyedProtected | (UInt64(6) << 44), .x64, space: .kernel,
        role: .protectedRecord, format: intelKeyFiveFormat))
    XCTAssertFalse(
      allowed(
        keyedProtected, .x64, space: .kernel, role: .protectedRecord,
        format: intelKeyFiveFormat))
    let intelKeyZeroFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: intelAddressing,
      protectedMemoryEncryption: .intelKeyID(0),
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    XCTAssertTrue(
      allowed(
        keyedProtected, .x64, space: .kernel, role: .protectedRecord,
        format: intelKeyZeroFormat))
    XCTAssertFalse(
      allowed(
        intelKeyFive, .x64, space: .kernel, role: .protectedRecord,
        format: intelKeyZeroFormat))
    let outOfRangeKeyFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: intelAddressing,
      protectedMemoryEncryption: .intelKeyID(16),
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    XCTAssertFalse(
      allowed(
        keyedProtected | (UInt64(15) << 44), .x64, space: .kernel,
        role: .protectedRecord, format: outOfRangeKeyFormat))
  }

  func testX64ProtectedStorageEncryptionDomainAppliesToLeavesAndBranches() throws {
    let amdAddressing = try XCTUnwrap(
      X64PageTableAddressing(
        hostAddressBits: 48, amdEncryptedDataAddressBits: 43,
        amdEncryptionBitPosition: 46))
    let amdFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: amdAddressing,
      protectedMemoryEncryption: .amdEncrypted,
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    let amdUnencryptedFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: amdAddressing,
      protectedMemoryEncryption: .unencrypted,
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    let amdBit = UInt64(1) << 46

    // Encryption-domain exactness is not limited to the keyed writable
    // publication. A read-only inspection leaf with the wrong metadata reads
    // another memory context rather than the protected bytes.
    let readOnlyProtected = x64(address: 0x4000_0000)
    XCTAssertFalse(
      allowed(
        readOnlyProtected, .x64, space: .kernel, role: .protectedRecord,
        format: amdFormat))
    XCTAssertTrue(
      allowed(
        readOnlyProtected | amdBit, .x64, space: .kernel, role: .protectedRecord,
        format: amdFormat))
    XCTAssertTrue(
      allowed(
        readOnlyProtected | amdBit, .x64, space: .kernel, role: .pageTable,
        format: amdFormat))
    XCTAssertTrue(
      allowed(
        readOnlyProtected, .x64, space: .kernel, role: .protectedRecord,
        format: amdUnencryptedFormat))
    XCTAssertFalse(
      allowed(
        readOnlyProtected | amdBit, .x64, space: .kernel, role: .protectedRecord,
        format: amdUnencryptedFormat))

    // The rule is independent of leaf grain: the protected run may be
    // published in a keyed large leaf, and a read-only large inspection
    // mapping names the same protected memory context. A 2 MiB leaf moves
    // the high PAT selector to bit 12 without changing the encryption bits.
    let readOnlyLargeProtected = x64(address: 0x4000_0000, large: true)
    XCTAssertFalse(
      allowed(
        readOnlyLargeProtected, .x64, depth: 1, space: .kernel,
        role: .protectedRecord, format: amdFormat))
    XCTAssertTrue(
      allowed(
        readOnlyLargeProtected | amdBit, .x64, depth: 1, space: .kernel,
        role: .protectedRecord, format: amdFormat))
    let keyedLargeProtected = x64(address: 0x4000_0000, writable: true, large: true)
      | (UInt64(1) << 59) | amdBit
    XCTAssertTrue(
      allowed(
        keyedLargeProtected, .x64, depth: 1, space: .kernel,
        role: .protectedRecord, format: amdFormat))

    // Intermediate-table entries carry the same encryption-control encoding
    // because the walker uses it to read the child protected table. A correct
    // reduced frame number with the wrong memory context is still the wrong
    // table memory.
    let userBranch = x64(
      address: 0x4000_0000, writable: true, user: true, noExecute: false)
    XCTAssertFalse(
      allowed(
        userBranch, .x64, depth: 1, space: .user, role: .pageTable,
        format: amdFormat))
    XCTAssertTrue(
      allowed(
        userBranch | amdBit, .x64, depth: 1, space: .user, role: .pageTable,
        format: amdFormat))
    XCTAssertFalse(
      allowed(
        userBranch | amdBit, .x64, depth: 1, space: .user, role: .pageTable,
        format: amdUnencryptedFormat))
    let kernelBranch = x64(address: 0x4000_0000, writable: true, noExecute: false)
    XCTAssertTrue(
      allowed(
        kernelBranch | amdBit, .x64, depth: 1, space: .kernel, role: .pageTable,
        format: amdFormat))

    // Intel KeyIDs are numeric contexts for branches exactly as for leaves:
    // the owned key matches, another nonzero key does not, and key zero is
    // the unencrypted context even where KeyID reduction narrows data
    // addressing.
    let intelAddressing = try XCTUnwrap(
      X64PageTableAddressing(hostAddressBits: 48, intelKeyIDBits: 4))
    let intelKeyFiveFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: intelAddressing,
      protectedMemoryEncryption: .intelKeyID(5),
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    let intelKeyZeroFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: intelAddressing,
      protectedMemoryEncryption: .intelKeyID(0),
      supervisorProtectionKeys: true, protectedSupervisorKey: 1)
    XCTAssertTrue(
      allowed(
        readOnlyProtected | (UInt64(5) << 44), .x64, space: .kernel,
        role: .protectedRecord, format: intelKeyFiveFormat))
    XCTAssertFalse(
      allowed(
        readOnlyProtected | (UInt64(6) << 44), .x64, space: .kernel,
        role: .protectedRecord, format: intelKeyFiveFormat))
    XCTAssertFalse(
      allowed(
        readOnlyProtected, .x64, space: .kernel, role: .protectedRecord,
        format: intelKeyFiveFormat))
    XCTAssertTrue(
      allowed(
        userBranch | (UInt64(5) << 44), .x64, depth: 1, space: .user,
        role: .pageTable, format: intelKeyFiveFormat))
    XCTAssertFalse(
      allowed(
        userBranch | (UInt64(6) << 44), .x64, depth: 1, space: .user,
        role: .pageTable, format: intelKeyFiveFormat))
    XCTAssertTrue(
      allowed(
        readOnlyProtected, .x64, space: .kernel, role: .protectedRecord,
        format: intelKeyZeroFormat))
    XCTAssertFalse(
      allowed(
        readOnlyProtected | (UInt64(5) << 44), .x64, space: .kernel,
        role: .protectedRecord, format: intelKeyZeroFormat))
  }

  func testAarch64OutputAddressIsNotTruncatedToAnotherFrame() {
    let aligned = arm(address: 0x4000_0000, userAccess: true)
    // Bits [13:12] are not spare bits in the mandatory 16 KiB-granule
    // encoding. Masking them would reinterpret the descriptor as a different
    // frame, so any nonzero value is malformed even when the result after
    // truncation would name admitted memory.
    XCTAssertFalse(
      allowed(aligned | 0x1000, .aarch64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(aligned | 0x2000, .aarch64, space: .user, role: .anonymous))

    // Bits [49:48] are reserved in the 48-bit format, not silently
    // zero-extended; they become in-place output bits only in the LPA2
    // format.
    XCTAssertFalse(
      allowed(aligned | (UInt64(1) << 48), .aarch64, space: .user, role: .anonymous))

    // Bit 5 is not an attribute bit in this regime: where output security
    // spaces exist it selects the other space. Tarwin never sets it, and the
    // validator must not approve one physical role while hardware resolves
    // another. The unallocated upper descriptor bits are likewise refused
    // rather than laundered into a canonical entry.
    XCTAssertFalse(allowed(aligned | 0x20, .aarch64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(aligned | (UInt64(1) << 55), .aarch64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(aligned | (UInt64(1) << 63), .aarch64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(
        arm52(address: UInt64(1) << 48, userAccess: true), .aarch64, space: .user,
        role: .anonymous,
        format: .aarch64(
          lpa2: true, permissionIndirection: false,
          addressing: .architecturalMaximum)))
  }

  func testLpa2OutputAddressBitsAreDecodedInPlace() {
    var seen: [(UInt64, UInt64)] = []
    let record: (UInt64, UInt64) -> PageRole? = { address, bytes in
      seen.append((address, bytes))
      return .anonymous
    }
    let address = (UInt64(1) << 50) + 0x4000_0000
    let word = arm52(address: address, userAccess: true)
    XCTAssertTrue(
      pageTableEntryWriteAllowed(
        word, architecture: .aarch64, depthFromLeaf: 0, space: .user,
        targetRole: record,
        format: .aarch64(
          lpa2: true, permissionIndirection: false,
          addressing: .architecturalMaximum)))
    XCTAssertEqual(seen.count, 1)
    XCTAssertEqual(seen.first?.0, address)
    XCTAssertEqual(seen.first?.1, 16_384)
  }

  func testRv64ExtendedSoftwareMetadataRequiresEvidenceAndIsExactUserLeafPublication() {
    let metadata = UInt64(1) << 59
    let extended = ProtectedPageTableFormat.rv64(sv57: false, extendedSoftwareBits: true)
    let page: UInt64 = 0x4000_0000
    let leaf = rv(address: page, r: true, user: true) | metadata
    XCTAssertFalse(allowed(leaf, .rv64, space: .user, role: .anonymous))
    XCTAssertTrue(allowed(leaf, .rv64, space: .user, role: .anonymous, format: extended))

    // The publication operations are ordinary final-level user leaves. That
    // includes both the plain readable forms and the dirty-tracked writable
    // form whose low RSW marker owns exact first-write evidence; A/D remain
    // live machine state beside the opaque metadata payload.
    let writable = rv(address: page, r: true, w: true, user: true) | 0xc0 | metadata
    XCTAssertTrue(allowed(writable, .rv64, space: .user, role: .anonymous, format: extended))
    let tracked = rv(address: page, r: true, w: true, user: true)
      | (UInt64(1) << 8) | (UInt64(1) << 6) | metadata
    XCTAssertTrue(allowed(tracked, .rv64, space: .user, role: .anonymous, format: extended))
    XCTAssertTrue(
      allowed(
        tracked | (UInt64(1) << 7), .rv64, space: .user, role: .anonymous,
        format: extended))
    let executable = rv(address: page, r: true, x: true, user: true) | metadata
    XCTAssertTrue(
      allowed(executable, .rv64, space: .user, role: .signedImageCode, format: extended))

    // Even with the extension, branch entries carry no leaf-local metadata.
    let branch = rv(address: 0x1_0000_0000) | metadata
    XCTAssertFalse(
      allowed(branch, .rv64, depth: 1, space: .user, role: .pageTable, format: extended))

    // Hardware ignoring the bits does not make every leaf shape a metadata
    // owner. No publication operation constructs a kernel, execute-only,
    // large-leaf or NAPOT metadata leaf; those words are foreign ownership
    // evidence rather than harmless software state. Shadow-stack memory is
    // already control-flow state and is excluded by its exact publication
    // shape as well.
    let kernel = rv(address: page, r: true) | metadata
    XCTAssertFalse(allowed(kernel, .rv64, space: .kernel, role: .kernelData, format: extended))
    let executeOnly = rv(address: page, x: true, user: true) | metadata
    XCTAssertFalse(
      allowed(executeOnly, .rv64, space: .user, role: .signedImageCode, format: extended))
    let large = rv(address: page, r: true, user: true) | metadata
    XCTAssertFalse(
      allowed(large, .rv64, depth: 1, space: .user, role: .anonymous, format: extended))
    let napot = rv(address: 0x4001_8000, r: true, user: true)
      | (UInt64(1) << 63) | metadata
    XCTAssertFalse(allowed(napot, .rv64, space: .user, role: .anonymous, format: extended))

    // Bits 58:54 remain reserved in every feature state.
    XCTAssertFalse(
      allowed(
        leaf | (UInt64(1) << 58), .rv64, space: .user, role: .anonymous,
        format: extended))
  }

  func testAarch64PermissionOverlayIndexRequiresEvidenceAndDoesNotGrantAuthority() {
    let page: UInt64 = 0x4000_0000
    let indexOne = UInt64(1) << 60
    let overlay = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, userPermissionOverlay: true)
    let kernelOverlay = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, kernelPermissionOverlay: true)
    let indexedData = arm(address: page, userAccess: true) | indexOne

    // Bits [62:60] are a POIndex only with machine-wide FEAT_S1POE and an
    // enabled translation regime. Without that evidence they remain reserved
    // upper descriptor bits rather than benign software metadata.
    XCTAssertFalse(allowed(indexedData, .aarch64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(indexedData, .aarch64, space: .user, role: .anonymous, format: overlay))
    XCTAssertFalse(
      allowed(indexedData, .aarch64, space: .user, role: .anonymous, format: kernelOverlay))
    let indexedKernelData = arm(address: page) | indexOne
    XCTAssertFalse(
      allowed(
        indexedKernelData, .aarch64, space: .kernel, role: .kernelData,
        format: kernelOverlay))
    XCTAssertFalse(
      allowed(
        indexedKernelData, .aarch64, space: .kernel, role: .kernelData,
        format: overlay))

    // In the kernel half a nonzero POIndex is protected-storage ownership.
    // The exact composition evidence must name the gate's index, the backing
    // must be protected records or page-table memory, and the leaf must be
    // the port's writable, never-executable write-back publication.
    let exactKernelOverlay = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false,
      kernelPermissionOverlay: true, protectedOverlayIndex: 1)
    XCTAssertTrue(
      allowed(
        indexedKernelData, .aarch64, space: .kernel, role: .protectedRecord,
        format: exactKernelOverlay))
    XCTAssertTrue(
      allowed(
        indexedKernelData, .aarch64, space: .kernel, role: .pageTable,
        format: exactKernelOverlay))
    XCTAssertFalse(
      allowed(
        indexedKernelData, .aarch64, space: .kernel, role: .kernelData,
        format: exactKernelOverlay))
    let wrongOverlay = arm(address: page) | (UInt64(2) << 60)
    XCTAssertFalse(
      allowed(
        wrongOverlay, .aarch64, space: .kernel, role: .protectedRecord,
        format: exactKernelOverlay))
    XCTAssertFalse(
      allowed(
        arm(address: page), .aarch64, space: .kernel, role: .protectedRecord,
        format: exactKernelOverlay))
    // A genuinely read-only unkeyed inspection mapping remains ordinary
    // read-only protected storage; exact overlay evidence is not a claim that
    // every protected-storage alias uses the gate's writable publication.
    XCTAssertTrue(
      allowed(
        arm(address: page, readOnly: true), .aarch64, space: .kernel,
        role: .protectedRecord, format: exactKernelOverlay))
    XCTAssertFalse(
      allowed(
        arm(address: page, readOnly: true) | indexOne, .aarch64, space: .kernel,
        role: .protectedRecord, format: exactKernelOverlay))
    XCTAssertFalse(
      allowed(
        indexedKernelData | (UInt64(2) << 2), .aarch64, space: .kernel,
        role: .protectedRecord, format: exactKernelOverlay))
    let guardedOverlay = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true,
      kernelPermissionOverlay: true, protectedOverlayIndex: 1)
    XCTAssertTrue(
      allowed(
        indexedKernelData, .aarch64, space: .kernel, role: .protectedRecord,
        format: guardedOverlay))
    // Guarded-layout index 9 is kernel guarded-control-stack authority. It is
    // mutable memory for backing-policy purposes, but not the ordinary
    // read-write publication through which the keyed protected-memory port
    // stores records.
    let keyedControlStack =
      ((arm(address: page, pxn: false) & ~(UInt64(1) << 50)) | (UInt64(1) << 6))
      | indexOne
    XCTAssertFalse(
      allowed(
        keyedControlStack, .aarch64, space: .kernel, role: .protectedRecord,
        format: guardedOverlay))
    // Every value of the three-bit field is an architected index; bit 59 is
    // outside the field and stays reserved even with the feature.
    XCTAssertTrue(
      allowed(
        arm(address: page, userAccess: true) | (UInt64(7) << 60), .aarch64,
        space: .user, role: .anonymous, format: overlay))
    XCTAssertFalse(
      allowed(
        indexedData | (UInt64(1) << 59), .aarch64, space: .user, role: .anonymous,
        format: overlay))

    // The overlay masks permissions; it never adds them. A leaf whose own
    // permissions violate W^X remains refused even when its overlay index is
    // valid, and a table descriptor cannot carry the leaf-local index field.
    XCTAssertFalse(
      allowed(
        arm(address: page, userAccess: true, uxn: false) | indexOne, .aarch64,
        space: .user, role: .signedImageCode, format: overlay))
    XCTAssertFalse(
      allowed(
        arm(address: page, table: true) | indexOne, .aarch64, depth: 1,
        space: .user, role: .pageTable, format: overlay))
  }

  func testX64TableDescriptorsAreExactPublicationState() throws {
    let table: UInt64 = 0x4000_0000
    let userTable = x64(address: table, writable: true, user: true, noExecute: false)
    let kernelTable = x64(address: table, writable: true, noExecute: false)

    // Tarwin publishes user-walk tables with exactly P+RW+U and kernel or
    // transition tables with exactly P+RW. A user root also carries imported
    // kernel-half branches with their P+RW construction flags; word-local
    // validation cannot distinguish those root slots from lower-half slots,
    // so only root depth admits the union. Below the root every branch of a
    // user table is constructed with user flags: no import writes a
    // kernel-only branch there. The kernel-only half never carries the
    // hierarchical User bit.
    XCTAssertTrue(allowed(userTable, .x64, depth: 1, space: .user, role: .pageTable))
    XCTAssertTrue(allowed(kernelTable, .x64, depth: 1, space: .kernel, role: .pageTable))
    XCTAssertFalse(allowed(kernelTable, .x64, depth: 1, space: .user, role: .pageTable))
    XCTAssertFalse(allowed(userTable, .x64, depth: 1, space: .kernel, role: .pageTable))
    // Four-level root depth is 3. There the imported upper-half kernel
    // branches are exact publication state even though the root's own flag
    // constructor is the user vocabulary. Without positional evidence the
    // word-local decode keeps that union for compatibility with inspection.
    XCTAssertTrue(allowed(userTable, .x64, depth: 3, space: .user, role: .pageTable))
    XCTAssertTrue(allowed(kernelTable, .x64, depth: 3, space: .user, role: .pageTable))

    // Exact root-slot evidence separates the two halves. Slots 0...255 are
    // lower-half user branches and must carry the user constructor flags;
    // slots 256...511 are imported kernel-half branches and must carry the
    // kernel flags. The upper-half refusal is security significant rather
    // than tidiness: a user-permissive imported branch would make the kernel
    // half's hierarchy user reachable, while a kernel-only lower branch would
    // detach the process's mappings through foreign hierarchy state.
    XCTAssertTrue(
      allowed(
        userTable, .x64, depth: 3, space: .user, role: .pageTable, entryIndex: 0))
    XCTAssertTrue(
      allowed(
        userTable, .x64, depth: 3, space: .user, role: .pageTable, entryIndex: 255))
    XCTAssertFalse(
      allowed(
        userTable, .x64, depth: 3, space: .user, role: .pageTable, entryIndex: 256))
    XCTAssertFalse(
      allowed(
        userTable, .x64, depth: 3, space: .user, role: .pageTable, entryIndex: 511))
    XCTAssertFalse(
      allowed(
        kernelTable, .x64, depth: 3, space: .user, role: .pageTable, entryIndex: 0))
    XCTAssertFalse(
      allowed(
        kernelTable, .x64, depth: 3, space: .user, role: .pageTable, entryIndex: 255))
    XCTAssertTrue(
      allowed(
        kernelTable, .x64, depth: 3, space: .user, role: .pageTable, entryIndex: 256))
    XCTAssertTrue(
      allowed(
        kernelTable, .x64, depth: 3, space: .user, role: .pageTable, entryIndex: 511))
    // Positional evidence is itself exact. An x64 table has 512 entries, so
    // index 512 cannot be the slot whose word is being written.
    XCTAssertFalse(
      allowed(
        kernelTable, .x64, depth: 3, space: .user, role: .pageTable, entryIndex: 512))

    // The x64 walker sets the accessed bit in paging-structure entries it
    // uses. Imported or copied live state may therefore carry it, just as
    // constructors may publish it clear; both values are exact branch state.
    // Accessed state does not change which hierarchical position may carry
    // imported kernel flags.
    let accessed = UInt64(1) << 5
    XCTAssertTrue(allowed(userTable | accessed, .x64, depth: 1, space: .user, role: .pageTable))
    XCTAssertFalse(
      allowed(kernelTable | accessed, .x64, depth: 1, space: .user, role: .pageTable))
    XCTAssertTrue(allowed(kernelTable | accessed, .x64, depth: 3, space: .user, role: .pageTable))
    XCTAssertTrue(allowed(kernelTable | accessed, .x64, depth: 1, space: .kernel, role: .pageTable))
    XCTAssertFalse(
      allowed(userTable | accessed, .x64, depth: 1, space: .kernel, role: .pageTable))

    // LA57 moves the root one level higher. Depth 3 is then an ordinary
    // lower user-table position rather than the importing root.
    let la57 = ProtectedPageTableFormat.x64(la57: true, page1GiB: false)
    XCTAssertFalse(
      allowed(kernelTable, .x64, depth: 3, space: .user, role: .pageTable, format: la57))
    XCTAssertTrue(
      allowed(kernelTable, .x64, depth: 4, space: .user, role: .pageTable, format: la57))
    XCTAssertTrue(
      allowed(userTable, .x64, depth: 3, space: .user, role: .pageTable, format: la57))
    // LA57 moves the boundary to depth 4 but not the 256-slot split: each
    // half still has exactly half of the root's nine-bit index space.
    XCTAssertFalse(
      allowed(
        kernelTable, .x64, depth: 4, space: .user, role: .pageTable,
        format: la57, entryIndex: 0))
    XCTAssertTrue(
      allowed(
        kernelTable, .x64, depth: 4, space: .user, role: .pageTable,
        format: la57, entryIndex: 256))
    XCTAssertFalse(
      allowed(
        userTable, .x64, depth: 4, space: .user, role: .pageTable,
        format: la57, entryIndex: 256))

    // Spaceless inspection has no target-half evidence at all. It therefore
    // still decodes either produced branch vocabulary even below the root;
    // the positional refusal belongs to the write decision, not to a claim
    // that the word cannot be a valid kernel table branch.
    guard case .table(let inspectedTable)? = decodePageTableEntry(
      kernelTable, architecture: .x64, depthFromLeaf: 1)
    else {
      XCTFail("spaceless inspection must decode a produced kernel branch")
      return
    }
    XCTAssertEqual(inspectedTable, table)

    // Read-only table hierarchies, hierarchical NX, cache controls, dirty,
    // globalness and ignored software bits are all outside the constructors'
    // publication vocabulary. Even bits hardware may ignore are ownership
    // evidence in a protected write, not noise to launder.
    let withoutWritable = userTable & ~UInt64(2)
    XCTAssertFalse(allowed(withoutWritable, .x64, depth: 1, space: .user, role: .pageTable))
    for bit in [3, 4, 6, 8, 9, 10, 11, 52, 58, 63] {
      XCTAssertFalse(
        allowed(
          userTable | (UInt64(1) << UInt64(bit)), .x64, depth: 1,
          space: .user, role: .pageTable))
    }

    // Table memory encryption metadata remains part of the exact machine
    // geometry rather than a permission flag. With evidence it is admitted in
    // the physical field while the low publication flags stay exact.
    let encrypted = try XCTUnwrap(
      X64PageTableAddressing(
        hostAddressBits: 48, amdEncryptedDataAddressBits: 43, amdEncryptionBitPosition: 46))
    let encryptedFormat = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: encrypted,
      protectedMemoryEncryption: .amdEncrypted)
    let encryptedTable = userTable | (UInt64(1) << 46)
    XCTAssertFalse(allowed(encryptedTable, .x64, depth: 1, space: .user, role: .pageTable))
    XCTAssertTrue(
      allowed(
        encryptedTable, .x64, depth: 1, space: .user, role: .pageTable,
        format: encryptedFormat))
  }

  func testAarch64RootSlotsAreExactPublicationState() {
    let table = arm(address: 0x1_0000_0000, table: true)
    let width = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, addressing: .architecturalMaximum)
    let lpa2 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: false, addressing: .architecturalMaximum)

    // Without slot evidence root validation keeps the union needed by
    // inspection. A table descriptor is otherwise the same branch encoding
    // in either half because aarch64 table entries carry no hierarchical
    // permission bits.
    XCTAssertTrue(allowed(table, .aarch64, depth: 3, space: .user, role: .pageTable, format: width))
    XCTAssertTrue(allowed(table, .aarch64, depth: 3, space: .kernel, role: .pageTable, format: width))

    // Tarwin's user range is below 2^47 in both descriptor formats. One
    // 16 KiB root page has 2,048 cells, but that range reaches only root
    // slot zero. Every other nonzero branch in a user root is foreign
    // publication state even though cells outside the input width are never
    // architecturally walked.
    XCTAssertTrue(
      allowed(
        table, .aarch64, depth: 3, space: .user, role: .pageTable,
        format: width, entryIndex: 0))
    XCTAssertFalse(
      allowed(
        table, .aarch64, depth: 3, space: .user, role: .pageTable,
        format: width, entryIndex: 1))
    XCTAssertFalse(
      allowed(
        table, .aarch64, depth: 3, space: .user, role: .pageTable,
        format: width, entryIndex: 2047))
    XCTAssertTrue(
      allowed(
        table, .aarch64, depth: 3, space: .user, role: .pageTable,
        format: lpa2, entryIndex: 0))
    XCTAssertFalse(
      allowed(
        table, .aarch64, depth: 3, space: .user, role: .pageTable,
        format: lpa2, entryIndex: 31))

    // In the 48-bit regime Tarwin's kernel range is the upper 2^47 bytes of
    // a 48-bit upper input half, exactly root slot one. Slot zero is the
    // lower half of that input range, which the kernel composition never
    // uses for kernel objects, devices or the direct map.
    XCTAssertFalse(
      allowed(
        table, .aarch64, depth: 3, space: .kernel, role: .pageTable,
        format: width, entryIndex: 0))
    XCTAssertTrue(
      allowed(
        table, .aarch64, depth: 3, space: .kernel, role: .pageTable,
        format: width, entryIndex: 1))
    XCTAssertFalse(
      allowed(
        table, .aarch64, depth: 3, space: .kernel, role: .pageTable,
        format: width, entryIndex: 2))

    // FEAT_LPA2 widens the kernel input half to 52 bits and Tarwin uses the
    // whole upper half, so its thirty-two architectural root slots are all
    // valid branch positions. The remaining cells of the 2,048-entry root
    // page stay outside the machine's publication vocabulary.
    XCTAssertTrue(
      allowed(
        table, .aarch64, depth: 3, space: .kernel, role: .pageTable,
        format: lpa2, entryIndex: 0))
    XCTAssertTrue(
      allowed(
        table, .aarch64, depth: 3, space: .kernel, role: .pageTable,
        format: lpa2, entryIndex: 31))
    XCTAssertFalse(
      allowed(
        table, .aarch64, depth: 3, space: .kernel, role: .pageTable,
        format: lpa2, entryIndex: 32))
    XCTAssertFalse(
      allowed(
        table, .aarch64, depth: 3, space: .kernel, role: .pageTable,
        format: lpa2, entryIndex: 2047))

    // The restriction is positional root evidence, not a narrower branch
    // rule: lower levels use every one of their 2,048 cells, and writing
    // zero remains the canonical way to remove foreign or retired state
    // even in a slot no constructor publishes.
    XCTAssertTrue(
      allowed(
        table, .aarch64, depth: 2, space: .user, role: .pageTable,
        format: width, entryIndex: 2047))
    XCTAssertTrue(
      allowed(
        0, .aarch64, depth: 3, space: .user, role: nil,
        format: width, entryIndex: 2047))

    // Spaceless inspection with exact position but no target half decodes
    // the union of slots produced in either half. In the 48-bit format that
    // is slots zero and one; in LPA2 the kernel half's zero through
    // thirty-one already includes the user slot.
    XCTAssertNotNil(
      decodePageTableEntry(
        table, architecture: .aarch64, depthFromLeaf: 3,
        format: width, entryIndex: 0))
    XCTAssertNotNil(
      decodePageTableEntry(
        table, architecture: .aarch64, depthFromLeaf: 3,
        format: width, entryIndex: 1))
    XCTAssertNil(
      decodePageTableEntry(
        table, architecture: .aarch64, depthFromLeaf: 3,
        format: width, entryIndex: 2))
    XCTAssertNotNil(
      decodePageTableEntry(
        table, architecture: .aarch64, depthFromLeaf: 3,
        format: lpa2, entryIndex: 31))
    XCTAssertNil(
      decodePageTableEntry(
        table, architecture: .aarch64, depthFromLeaf: 3,
        format: lpa2, entryIndex: 32))
  }

  func testAarch64TableDescriptorsAreExact() {
    let table = arm(address: 0x1_0000_0000, table: true)
    let width = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, addressing: .architecturalMaximum)
    XCTAssertTrue(
      allowed(table, .aarch64, depth: 1, space: .user, role: .pageTable, format: width))
    // The FEAT_HAFT table access flag is aging evidence, not a permission,
    // and is reserved until the machine feature is proved.
    let haft = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, hardwareTableAccessFlag: true,
      addressing: .architecturalMaximum)
    XCTAssertFalse(
      allowed(
        table | (UInt64(1) << 10), .aarch64, depth: 1, space: .user, role: .pageTable,
        format: width))
    XCTAssertTrue(
      allowed(
        table | (UInt64(1) << 10), .aarch64, depth: 1, space: .user, role: .pageTable,
        format: haft))
    // Hierarchical controls are not encodings Tarwin's table construction
    // produces; the validator must not silently mask them away.
    XCTAssertFalse(
      allowed(table | (UInt64(1) << 11), .aarch64, depth: 1, space: .user, role: .pageTable))
    XCTAssertFalse(
      allowed(table | (UInt64(1) << 59), .aarch64, depth: 1, space: .user, role: .pageTable))

    // In the 52-bit format output bits [51:50] live in descriptor bits
    // [9:8]. Reconstructing the table descriptor must use that in-place
    // encoding, not the extracted contiguous output address, or every high
    // LPA2 table is refused as malformed.
    let lpa2 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: false, addressing: .architecturalMaximum)
    let highTable = arm52(address: UInt64(1) << 50, table: true)
    XCTAssertTrue(
      allowed(highTable, .aarch64, depth: 1, space: .user, role: .pageTable, format: lpa2))
    XCTAssertFalse(
      allowed(highTable, .aarch64, depth: 1, space: .user, role: .pageTable))
  }

  func testAarch64PermissionIndirectionAndDirtyWriteAuthorityAreDecoded() {
    let page: UInt64 = 0x4000_0000
    let guarded = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true, guardedControlStack: true)

    // DBM with the direct read-only bit is the writable-clean dirty-tracking
    // encoding. It is already backing-store write authority even though the
    // first write has not yet happened.
    let tracked = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, dirtyTracking: true)
    let writableClean = arm(address: page, userAccess: true, readOnly: true) | (UInt64(1) << 51)
    XCTAssertTrue(
      allowed(writableClean, .aarch64, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(writableClean, .aarch64, space: .user, role: .signedImageCode, format: tracked))

    // Under the guarded layout bit 7 is outside the permission index but
    // remains exact software ownership rather than noise.
    // The scattered index bits of a direct read-only data shape decode as
    // index 13, but that publication is valid only once the read-only marker
    // is removed; with the marker it is foreign writable state, while adding
    // DBM and keeping the marker is the exact sealed index-15 shape.
    let directReadOnly = arm(address: page, userAccess: true, readOnly: true)
    let guardedReadWrite = directReadOnly & ~(UInt64(1) << 7)
    let guardedReadOnly = directReadOnly | (UInt64(1) << 51)
    XCTAssertTrue(allowed(directReadOnly, .aarch64, space: .user, role: .signedImageCode))
    XCTAssertFalse(
      allowed(directReadOnly, .aarch64, space: .user, role: .anonymous, format: guarded))
    XCTAssertTrue(
      allowed(guardedReadWrite, .aarch64, space: .user, role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(guardedReadWrite, .aarch64, space: .user, role: .signedImageCode, format: guarded))
    XCTAssertTrue(
      allowed(guardedReadOnly, .aarch64, space: .user, role: .signedImageCode, format: guarded))
    XCTAssertFalse(
      allowed(
        guardedReadOnly & ~(UInt64(1) << 7), .aarch64, space: .user,
        role: .signedImageCode, format: guarded))

    // Index 14 is a user guarded-control-stack leaf: control-flow write
    // authority, no execution. Index 9 is the same authority in the kernel
    // half. Neither may be backed by immutable code.
    let userGCS = arm(address: page) | (UInt64(1) << 51) | (UInt64(1) << 11)
    XCTAssertTrue(
      allowed(userGCS, .aarch64, space: .user, role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(userGCS, .aarch64, space: .user, role: .signedImageCode, format: guarded))
    let kernelGCS = (arm(address: page, pxn: false) & ~(UInt64(1) << 50)) | (UInt64(1) << 6)
    XCTAssertTrue(
      allowed(kernelGCS, .aarch64, space: .kernel, role: .kernelData, format: guarded))
    XCTAssertFalse(
      allowed(kernelGCS, .aarch64, space: .kernel, role: .signedImageCode, format: guarded))

    // Kernel indices have the same marker split: read-only index 10 carries
    // the constructor/sealing bit, while writable index 12 does not.
    let kernelReadOnly =
      (arm(address: page, readOnly: true) & ~(UInt64(1) << 53)) | (UInt64(1) << 51)
    XCTAssertTrue(
      allowed(kernelReadOnly, .aarch64, space: .kernel, role: .kernelData, format: guarded))
    XCTAssertFalse(
      allowed(
        kernelReadOnly & ~(UInt64(1) << 7), .aarch64, space: .kernel,
        role: .kernelData, format: guarded))
    XCTAssertFalse(
      allowed(
        arm(address: page) | (UInt64(1) << 7), .aarch64, space: .kernel,
        role: .kernelData, format: guarded))
  }

  func testAarch64DirectDirtyTrackingIsExactUserDataOwnership() {
    let page: UInt64 = 0x4000_0000
    let dbm = UInt64(1) << 51
    let tracked = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, dirtyTracking: true)
    let writableClean = arm(address: page, userAccess: true, readOnly: true) | dbm
    let writableDirty = arm(address: page, userAccess: true) | dbm

    // DBM is composition-owned exact dirty evidence, not an optional stronger
    // bit. Without machine evidence the encoding is absent even over otherwise
    // valid anonymous backing.
    XCTAssertFalse(allowed(writableClean, .aarch64, space: .user, role: .anonymous))

    // Both the initial clean form and the post-write form are valid only for
    // anonymous user backing. Guest RAM and immutable or kernel-owned frames
    // are not memory-object writeback/copy-out ownership.
    XCTAssertTrue(
      allowed(writableClean, .aarch64, space: .user, role: .anonymous, format: tracked))
    XCTAssertTrue(
      allowed(writableDirty, .aarch64, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(writableClean, .aarch64, space: .user, role: .guestRam, format: tracked))
    XCTAssertFalse(
      allowed(writableClean, .aarch64, space: .user, role: .signedImageCode, format: tracked))
    XCTAssertFalse(
      allowed(writableClean, .aarch64, space: .user, role: .sealedCompileCode, format: tracked))
    XCTAssertFalse(
      allowed(writableClean, .aarch64, space: .kernel, role: .kernelData, format: tracked))

    // In the tracked composition every writable anonymous memory-object leaf
    // outside the device cache policy carries DBM. The untracked form remains
    // valid without that composition evidence, for guest RAM outside object
    // writeback ownership, and for device-policy memory whose constructor is
    // deliberately untracked.
    let untracked = arm(address: page, userAccess: true)
    XCTAssertTrue(allowed(untracked, .aarch64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(untracked, .aarch64, space: .user, role: .anonymous, format: tracked))
    XCTAssertTrue(
      allowed(untracked, .aarch64, space: .user, role: .guestRam, format: tracked))
    let uncachedUntracked = (untracked & ~(UInt64(7) << 2)) | (UInt64(3) << 2)
    XCTAssertFalse(
      allowed(uncachedUntracked, .aarch64, space: .user, role: .anonymous, format: tracked))
    let deviceUntracked = (untracked & ~(UInt64(7) << 2)) | (UInt64(1) << 2)
    XCTAssertTrue(
      allowed(deviceUntracked, .aarch64, space: .user, role: .deviceMemory, format: tracked))
    XCTAssertTrue(
      allowed(deviceUntracked, .aarch64, space: .user, role: .anonymous, format: tracked))

    // Tagged ordinary memory has explicit dirty-tracked constructors once the
    // tagged memory type itself is evidenced; a large user block carries the
    // same lifecycle for its whole translation extent.
    let taggedFormat = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, taggedMemory: true, dirtyTracking: true)
    let taggedDirty = (writableDirty & ~(UInt64(7) << 2)) | (UInt64(4) << 2)
    XCTAssertFalse(
      allowed(taggedDirty, .aarch64, space: .user, role: .anonymous, format: tracked))
    XCTAssertTrue(
      allowed(taggedDirty, .aarch64, space: .user, role: .anonymous, format: taggedFormat))
    let blockUntracked = arm(address: 0x200_0000, block: true, userAccess: true)
    XCTAssertFalse(
      allowed(blockUntracked, .aarch64, depth: 1, space: .user, role: .anonymous, format: tracked))
    let blockDirty = arm(address: 0x200_0000, block: true, userAccess: true) | dbm
    XCTAssertTrue(
      allowed(blockDirty, .aarch64, depth: 1, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(blockDirty, .aarch64, depth: 1, space: .user, role: .guestRam, format: tracked))
    // The 128-entry contiguous hint is orthogonal TLB state on the same
    // dirty-tracked small-page lifecycle.
    XCTAssertTrue(
      allowed(
        writableDirty | (UInt64(1) << 52), .aarch64,
        space: .user, role: .anonymous, format: tracked))

    // Device memory has no ordinary dirty-data lifecycle even when its leaf is
    // otherwise writable. Under the guarded permission-indirection layout bit
    // 51 is instead part of the architectural permission index, so the dirty
    // ownership conclusion does not apply there.
    let deviceDirty = (writableDirty & ~(UInt64(7) << 2)) | (UInt64(1) << 2)
    XCTAssertFalse(
      allowed(deviceDirty, .aarch64, space: .user, role: .deviceMemory, format: tracked))
    let guarded = ProtectedPageTableFormat.aarch64(lpa2: false, permissionIndirection: true)
    let guardedIndex = arm(address: page, userAccess: true, readOnly: true) | dbm
    XCTAssertTrue(
      allowed(guardedIndex, .aarch64, space: .user, role: .signedImageCode, format: guarded))
  }

  func testX64DirtyTrackingMarkerIsExactLeafOwnership() {
    let page: UInt64 = 0x4000_0000
    let marker = UInt64(1) << 11
    let accessed = UInt64(1) << 5
    let dirty = UInt64(1) << 6
    let tracked = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, dirtyTracking: true)
    let writableClean = x64(address: page, writable: true, user: true) | accessed | marker
    let writableDirty = writableClean | dirty

    // Bit 11 is composition-owned exact dirty evidence, not an optional stronger
    // annotation. Without machine evidence the encoding is absent even over
    // otherwise valid anonymous backing.
    XCTAssertFalse(allowed(writableClean, .x64, space: .user, role: .anonymous))

    // Bit 11 distinguishes exact machine dirty evidence from the conservative
    // already-dirty form of untracked writable memory. Both writable epochs and
    // a sealed tracked leaf retain anonymous user-data ownership.
    XCTAssertTrue(allowed(writableClean, .x64, space: .user, role: .anonymous, format: tracked))
    XCTAssertTrue(allowed(writableDirty, .x64, space: .user, role: .anonymous, format: tracked))

    // Without the marker there is no exact clean-evidence owner. Publication
    // of untracked writable anonymous memory is the conservative dirty form;
    // hardware can set D but no untracked owner ever clears it. A read-only
    // leaf remains outside the rule because sealing removes write authority.
    let untrackedDirty = x64(address: page, writable: true, user: true) | accessed | dirty
    let untrackedClean = x64(address: page, writable: true, user: true) | accessed
    XCTAssertTrue(allowed(untrackedDirty, .x64, space: .user, role: .anonymous))
    XCTAssertFalse(allowed(untrackedClean, .x64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(untrackedDirty, .x64, space: .user, role: .anonymous, format: tracked))
    XCTAssertTrue(
      allowed(x64(address: page, user: true), .x64, space: .user, role: .anonymous))
    let largeUntrackedDirty = x64(address: 0x4020_0000, writable: true, user: true, large: true)
      | accessed | dirty
    XCTAssertTrue(
      allowed(largeUntrackedDirty, .x64, depth: 1, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(largeUntrackedDirty, .x64, depth: 1, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(
        largeUntrackedDirty & ~dirty, .x64, depth: 1,
        space: .user, role: .anonymous))

    // The conservative already-dirty publication form is not anonymous-only
    // ownership: the translation format publishes every untracked writable
    // user leaf with D set whatever its backing, hardware never clears the
    // bit, and the only re-arming edit is defined for a marked leaf. A
    // writable unmarked user leaf with D clear is foreign state over guest
    // RAM and device backing exactly as over anonymous memory. The exact
    // device memory type is still required for device backing.
    XCTAssertTrue(allowed(untrackedDirty, .x64, space: .user, role: .guestRam))
    XCTAssertFalse(allowed(untrackedClean, .x64, space: .user, role: .guestRam))
    XCTAssertTrue(
      allowed(untrackedDirty, .x64, space: .user, role: .guestRam, format: tracked))
    // x64 uncached RAM and device-policy memory share the UC encoding, so a
    // word-local gate cannot tell an untracked uncached object from the
    // device-policy form the constructors deliberately leave untracked. The
    // unambiguous write-combining encoding remains positively exact.
    let uncachedOrDeviceUntrackedDirty = (untrackedDirty & ~UInt64(0x98))
      | (UInt64(1) << 4) | (UInt64(1) << 3)
    XCTAssertTrue(
      allowed(
        uncachedOrDeviceUntrackedDirty, .x64, space: .user,
        role: .anonymous, format: tracked))
    let writeCombiningUntrackedDirty = untrackedDirty | UInt64(0x90)
    XCTAssertFalse(
      allowed(
        writeCombiningUntrackedDirty, .x64, space: .user,
        role: .anonymous, format: tracked))
    let deviceUntrackedDirty = uncachedOrDeviceUntrackedDirty
    XCTAssertTrue(allowed(deviceUntrackedDirty, .x64, space: .user, role: .deviceMemory))
    XCTAssertTrue(
      allowed(deviceUntrackedDirty, .x64, space: .user, role: .deviceMemory, format: tracked))
    XCTAssertFalse(
      allowed(deviceUntrackedDirty & ~dirty, .x64, space: .user, role: .deviceMemory))
    XCTAssertFalse(
      allowed(untrackedDirty, .x64, space: .user, role: .deviceMemory))
    // Supervisor publication is outside the rule: kernel constructors publish
    // writable leaves with D clear and hardware alone sets it, so both values
    // remain live kernel state in either backing role.
    XCTAssertTrue(
      allowed(x64(address: page, writable: true), .x64, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        x64(address: page, writable: true) | dirty, .x64, space: .kernel, role: .kernelData))

    let sealedTracked = x64(address: page, user: true) | marker
    XCTAssertTrue(allowed(sealedTracked, .x64, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(allowed(sealedTracked, .x64, space: .user, role: .guestRam, format: tracked))
    XCTAssertFalse(allowed(sealedTracked, .x64, space: .user, role: .signedImageCode, format: tracked))
    XCTAssertFalse(allowed(sealedTracked, .x64, space: .user, role: .sealedCompileCode, format: tracked))
    let uncachedTracked = writableClean | (UInt64(1) << 4) | (UInt64(1) << 3)
    XCTAssertTrue(allowed(uncachedTracked, .x64, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(allowed(uncachedTracked, .x64, space: .user, role: .deviceMemory, format: tracked))

    // Dirty evidence is per large translation as well as per base page.
    let largeTracked = x64(address: 0x4020_0000, writable: true, user: true, large: true)
      | accessed | marker
    XCTAssertTrue(
      allowed(largeTracked, .x64, depth: 1, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(largeTracked, .x64, depth: 1, space: .user, role: .guestRam, format: tracked))

    // Bits 9:10 and 52:58 have no Tarwin owner. Bit 11 itself is not valid on a
    // kernel, executable or shadow-stack leaf: those are outside ordinary
    // dirty-data writeback ownership even when a permission combination would
    // otherwise decode.
    XCTAssertFalse(
      allowed(
        writableClean | (UInt64(1) << 9), .x64, space: .user,
        role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(
        writableClean | (UInt64(1) << 10), .x64, space: .user,
        role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(
        writableClean | (UInt64(1) << 52), .x64, space: .user,
        role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(
        writableClean | (UInt64(1) << 58), .x64, space: .user,
        role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(
        x64(address: page, writable: true) | marker, .x64, space: .kernel,
        role: .kernelData, format: tracked))
    XCTAssertFalse(
      allowed(
        x64(address: page, user: true, noExecute: false) | marker, .x64,
        space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(
        x64(address: page, user: true) | dirty | marker, .x64, space: .user,
        role: .anonymous, format: tracked))
  }

  func testShadowStackControlFlowWritesCountAsWriteAuthority() {
    let page: UInt64 = 0x4000_0000
    // x64 CET recognizes Write=0/Dirty=1 as shadow-stack memory. It cannot be
    // written by ordinary stores, but control-flow instructions can still
    // mutate it, so immutable code backing is not a valid target.
    let x64Shadow = x64(address: page) | (UInt64(1) << 6)
    XCTAssertTrue(allowed(x64Shadow, .x64, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(x64Shadow, .x64, space: .kernel, role: .signedImageCode))
    let x64UserShadow = x64(address: page, user: true) | (UInt64(1) << 6)
    XCTAssertTrue(allowed(x64UserShadow, .x64, space: .user, role: .anonymous))

    // Tarwin's user and supervisor shadow-stack constructors publish only a
    // final-level 4 KiB write-back leaf without a protection key or global
    // lifetime. The same W-clear/D-set control-flow encoding in a large,
    // cache-altered, keyed or global leaf is not a produced shadow stack.
    let x64LargeShadow = x64(address: 0x4020_0000, large: true) | (UInt64(1) << 6)
    XCTAssertFalse(
      allowed(x64LargeShadow, .x64, depth: 1, space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(
        x64Shadow | (UInt64(1) << 4) | (UInt64(1) << 3), .x64,
        space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(x64Shadow | (UInt64(1) << 8), .x64, space: .kernel, role: .kernelData))
    let userKeys = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, userProtectionKeys: true)
    XCTAssertFalse(
      allowed(
        x64UserShadow | (UInt64(1) << 59), .x64, space: .user,
        role: .anonymous, format: userKeys))

    // rv64 Zicfiss uses the final-level W-without-R encoding for the same
    // control-flow-only write authority, in both privilege halves. Kernel
    // publication is complete with A/D set; aging may later clear A but no
    // owner clears D from shadow memory.
    let rvKernelShadow = rv(address: page, w: true) | 0xc0
    XCTAssertTrue(allowed(rvKernelShadow, .rv64, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(rvKernelShadow & ~(UInt64(1) << 6), .rv64, space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(rvKernelShadow & ~(UInt64(1) << 7), .rv64, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(rv(address: page, w: true, user: true), .rv64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(rv(address: page, w: true, user: true), .rv64, space: .user, role: .signedImageCode))

    // The dedicated rv64 shadow constructors have no NAPOT, cache-policy,
    // global or extended-metadata variant. Those bits are not decoration on
    // the control-flow encoding: they change the translation extent, memory
    // ordering, lifetime or software ownership contract.
    XCTAssertFalse(
      allowed(
        rv(address: 0x4001_8000, w: true, user: true) | (UInt64(1) << 63),
        .rv64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(
        rvKernelShadow | (UInt64(2) << 61), .rv64,
        space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(
        rvKernelShadow | (UInt64(1) << 5), .rv64,
        space: .kernel, role: .kernelData))
    let extended = ProtectedPageTableFormat.rv64(sv57: false, extendedSoftwareBits: true)
    XCTAssertFalse(
      allowed(
        rvKernelShadow | (UInt64(1) << 59), .rv64, space: .kernel,
        role: .kernelData, format: extended))

    // Control-flow backing ownership is exact on every architecture. The
    // architectural encoding alone cannot turn guest RAM, immutable code or
    // the wrong privilege owner's memory into mutable return state.
    XCTAssertFalse(allowed(x64Shadow, .x64, space: .kernel, role: .guestRam))
    XCTAssertFalse(allowed(x64UserShadow, .x64, space: .user, role: .kernelData))
    XCTAssertFalse(allowed(rvKernelShadow, .rv64, space: .kernel, role: .guestRam))
    XCTAssertFalse(
      allowed(rv(address: page, w: true, user: true), .rv64, space: .user, role: .guestRam))

    // Decoding distinguishes control-flow-only mutation from ordinary
    // writable data in both fixed encodings. Ordinary writability still counts
    // as write authority but is not control-flow memory.
    guard case .leaf(let decodedX64Shadow) = decodePageTableEntry(
      x64Shadow, architecture: .x64, depthFromLeaf: 0, space: .kernel)
    else {
      return XCTFail("the exact x64 shadow-stack leaf did not decode")
    }
    XCTAssertTrue(decodedX64Shadow.writable)
    XCTAssertTrue(decodedX64Shadow.controlFlowWritable)
    guard case .leaf(let decodedX64Ordinary) = decodePageTableEntry(
      x64(address: page, writable: true) | (UInt64(1) << 5) | (UInt64(1) << 6),
      architecture: .x64, depthFromLeaf: 0, space: .kernel)
    else {
      return XCTFail("the ordinary x64 writable leaf did not decode")
    }
    XCTAssertTrue(decodedX64Ordinary.writable)
    XCTAssertFalse(decodedX64Ordinary.controlFlowWritable)
    guard case .leaf(let decodedRVShadow) = decodePageTableEntry(
      rvKernelShadow, architecture: .rv64, depthFromLeaf: 0)
    else {
      return XCTFail("the exact rv64 shadow-stack leaf did not decode")
    }
    XCTAssertTrue(decodedRVShadow.controlFlowWritable)
    guard case .leaf(let decodedRVOrdinary) = decodePageTableEntry(
      rv(address: page, r: true, w: true) | 0xc0,
      architecture: .rv64, depthFromLeaf: 0)
    else {
      return XCTFail("the ordinary rv64 writable leaf did not decode")
    }
    XCTAssertTrue(decodedRVOrdinary.writable)
    XCTAssertFalse(decodedRVOrdinary.controlFlowWritable)

    // AArch64 FEAT_GCS exists in Tarwin only in the guarded permission-
    // indirection layout. User index 14 and kernel index 9 are control-flow
    // write authority, not ordinary read-write memory, and their constructors
    // publish only final-level 16 KiB normal-write-back pages.
    let guarded = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true, guardedControlStack: true)
    let guarded52 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: true, guardedControlStack: true)
    let guardedWithoutGCS = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true)
    let armUserShadow = armGCS(address: page, user: true)
    let armKernelShadow = armGCS(address: page, user: false)
    XCTAssertTrue(
      allowed(armUserShadow, .aarch64, space: .user, role: .anonymous, format: guarded))
    XCTAssertTrue(
      allowed(armKernelShadow, .aarch64, space: .kernel, role: .kernelData, format: guarded))
    // The guarded permission-indirection layout is exact evidence for its
    // ordinary indices, not for FEAT_GCS itself. Without machine-wide GCS
    // evidence neither control-flow index is a produced encoding; ordinary
    // read-write memory in the same layout remains valid.
    XCTAssertFalse(
      allowed(
        armUserShadow, .aarch64, space: .user,
        role: .anonymous, format: guardedWithoutGCS))
    XCTAssertFalse(
      allowed(
        armKernelShadow, .aarch64, space: .kernel,
        role: .kernelData, format: guardedWithoutGCS))
    XCTAssertNil(
      decodePageTableEntry(
        armUserShadow, architecture: .aarch64, depthFromLeaf: 0,
        space: .user, format: guardedWithoutGCS))
    let guardedOrdinaryWritable = arm(address: page, userAccess: true)
      & ~(UInt64(1) << 7)
    XCTAssertTrue(
      allowed(
        guardedOrdinaryWritable, .aarch64, space: .user,
        role: .anonymous, format: guardedWithoutGCS))
    let guardedOrdinaryReadOnly = arm(address: page, userAccess: true, readOnly: true)
      | (UInt64(1) << 51)
    XCTAssertTrue(
      allowed(
        guardedOrdinaryReadOnly, .aarch64, space: .user,
        role: .signedImageCode, format: guardedWithoutGCS))
    let guardedOrdinaryCode = arm(
      address: page, userAccess: true, readOnly: true, uxn: false, pxn: true)
    XCTAssertTrue(
      allowed(
        guardedOrdinaryCode, .aarch64, space: .user,
        role: .signedImageCode, format: guardedWithoutGCS))
    XCTAssertTrue(
      allowed(
        armGCS(address: page, user: true, lpa2: true), .aarch64, space: .user,
        role: .anonymous, format: guarded52))
    XCTAssertTrue(
      allowed(
        armGCS(address: page, user: false, lpa2: true), .aarch64, space: .kernel,
        role: .kernelData, format: guarded52))
    XCTAssertFalse(
      allowed(armUserShadow, .aarch64, space: .user, role: .kernelData, format: guarded))
    XCTAssertFalse(
      allowed(armUserShadow, .aarch64, space: .user, role: .guestRam, format: guarded))
    XCTAssertFalse(
      allowed(armKernelShadow, .aarch64, space: .kernel, role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(armKernelShadow, .aarch64, space: .kernel, role: .guestRam, format: guarded))

    guard case .leaf(let decodedUserShadow) = decodePageTableEntry(
      armUserShadow, architecture: .aarch64, depthFromLeaf: 0, space: .user,
      format: guarded)
    else {
      return XCTFail("the exact user GCS leaf did not decode")
    }
    XCTAssertTrue(decodedUserShadow.writable)
    XCTAssertTrue(decodedUserShadow.controlFlowWritable)
    XCTAssertFalse(decodedUserShadow.global)
    XCTAssertEqual(decodedUserShadow.byteCount, 16_384)
    guard case .leaf(let decodedKernelShadow) = decodePageTableEntry(
      armKernelShadow, architecture: .aarch64, depthFromLeaf: 0, space: .kernel,
      format: guarded)
    else {
      return XCTFail("the exact kernel GCS leaf did not decode")
    }
    XCTAssertTrue(decodedKernelShadow.controlFlowWritable)
    XCTAssertTrue(decodedKernelShadow.global)

    // Neither constructor has a block, cache-policy, contiguous-hint or
    // opposite address-space-lifetime form. In the 48-bit format the fixed
    // inner-shareable bits are part of the exact leaf; in the 52-bit format
    // those positions are output bits, so the same constructor spelling is
    // validated against its own format rather than a shared bit pattern.
    let armLargeShadow = (armUserShadow & ~UInt64(2))
    XCTAssertFalse(
      allowed(
        armLargeShadow, .aarch64, depth: 1, space: .user,
        role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(
        armUserShadow | (UInt64(1) << 2), .aarch64, space: .user,
        role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(
        armUserShadow | (UInt64(1) << 52), .aarch64, space: .user,
        role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(
        armUserShadow | (UInt64(1) << 7), .aarch64, space: .user,
        role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(
        armKernelShadow | (UInt64(1) << 7), .aarch64, space: .kernel,
        role: .kernelData, format: guarded))
    XCTAssertFalse(
      allowed(
        armUserShadow & ~(UInt64(1) << 11), .aarch64, space: .user,
        role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(
        armKernelShadow | (UInt64(1) << 11), .aarch64, space: .kernel,
        role: .kernelData, format: guarded))
  }

  func testMemoryAttributeSelectorsAreExactMachineEncodings() throws {
    let page: UInt64 = 0x4000_0000

    // AArch64 MAIR indices 0...3 are Tarwin's ordinary object cache-policy
    // selectors. The decoded leaf reports the exact selector hardware uses.
    for index in UInt64(0)...3 {
      let word = arm(address: page, userAccess: true) | index << 2
      XCTAssertTrue(allowed(word, .aarch64, space: .user, role: .anonymous))
      guard case .leaf(let leaf) = decodePageTableEntry(
        word, architecture: .aarch64, depthFromLeaf: 0, space: .user)
      else {
        XCTFail("ordinary MAIR index \(index) did not decode as a leaf")
        continue
      }
      XCTAssertEqual(leaf.memoryAttribute, UInt8(index))
    }

    // MAIR index 4 is tagged normal memory only after machine-wide MTE and
    // exact tagged-MAIR activation evidence. Indices 5...7 are never Tarwin
    // stage-one memory types even when that evidence exists.
    let tagged = arm(address: page, userAccess: true) | (UInt64(4) << 2)
    let taggedFormat = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, taggedMemory: true)
    XCTAssertFalse(allowed(tagged, .aarch64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(tagged, .aarch64, space: .user, role: .anonymous, format: taggedFormat))
    guard case .leaf(let taggedLeaf) = decodePageTableEntry(
      tagged, architecture: .aarch64, depthFromLeaf: 0, space: .user, format: taggedFormat)
    else {
      return XCTFail("evidenced tagged-memory leaf did not decode")
    }
    XCTAssertEqual(taggedLeaf.memoryAttribute, 4)
    for index in UInt64(5)...7 {
      XCTAssertFalse(
        allowed(
          arm(address: page, userAccess: true) | index << 2,
          .aarch64, space: .user, role: .anonymous, format: taggedFormat))
    }

    // x64 PAT indices 0 (WB), 3 (UC for uncached/device) and 6 (WC) are the
    // complete fixed image. Reset/legacy aliases for WT, UC- and the duplicate
    // entries are foreign memory-type contracts rather than spelling variants.
    for index in [UInt64(0), 3, 6] {
      var word = x64(address: page, writable: true, user: true) | 0x60
      if index & 4 != 0 { word |= 1 << 7 }
      if index & 2 != 0 { word |= 1 << 4 }
      if index & 1 != 0 { word |= 1 << 3 }
      XCTAssertTrue(allowed(word, .x64, space: .user, role: .anonymous))
      guard case .leaf(let leaf) = decodePageTableEntry(
        word, architecture: .x64, depthFromLeaf: 0, space: .user)
      else {
        XCTFail("valid PAT index \(index) did not decode as a leaf")
        continue
      }
      XCTAssertEqual(leaf.memoryAttribute, UInt8(index))
    }
    for index in [UInt64(1), 2, 4, 5, 7] {
      var word = x64(address: page, writable: true, user: true)
      if index & 4 != 0 { word |= 1 << 7 }
      if index & 2 != 0 { word |= 1 << 4 }
      if index & 1 != 0 { word |= 1 << 3 }
      XCTAssertFalse(allowed(word, .x64, space: .user, role: .anonymous))
    }

    // In a large x64 leaf bit 7 is the page-size bit and bit 12 is the high
    // PAT-index bit. Index 6 therefore spans the page-size/PAT boundary, while
    // the physical-address extraction still removes the memory-type bit.
    let largeWriteCombining = x64(address: 0x4020_0000, user: true, large: true)
      | (UInt64(1) << 12) | (UInt64(1) << 4)
    XCTAssertTrue(
      allowed(largeWriteCombining, .x64, depth: 1, space: .user, role: .anonymous))
    guard case .leaf(let largeLeaf) = decodePageTableEntry(
      largeWriteCombining, architecture: .x64, depthFromLeaf: 1, space: .user)
    else {
      return XCTFail("valid large-page WC leaf did not decode")
    }
    XCTAssertEqual(largeLeaf.memoryAttribute, 6)
    XCTAssertEqual(largeLeaf.physicalAddress, 0x4020_0000)
    let largeForeignType = x64(address: 0x4020_0000, user: true, large: true) | (UInt64(1) << 3)
    XCTAssertFalse(
      allowed(largeForeignType, .x64, depth: 1, space: .user, role: .anonymous))

    // Mandatory Svpbmt has three defined Tarwin memory types: PMA, NC and IO.
    // The reserved fourth encoding remains refused, and the exact defined
    // selector is part of the decoded hardware meaning.
    for type in UInt64(0)...2 {
      let word = rv(address: page, r: true, w: true) | type << 61 | (UInt64(1) << 7)
      guard case .leaf(let leaf) = decodePageTableEntry(
        word, architecture: .rv64, depthFromLeaf: 0, space: .kernel)
      else {
        XCTFail("valid PBMT value \(type) did not decode as a leaf")
        continue
      }
      XCTAssertEqual(leaf.memoryAttribute, UInt8(type))
    }
    XCTAssertFalse(
      allowed(rv(address: page, r: true, w: true) | (UInt64(3) << 61),
        .rv64, space: .kernel, role: .kernelData))
  }

  func testAarch64ExecutableLeavesAreExactlyBranchTargetGuarded() throws {
    let page: UInt64 = 0x4000_0000
    let guardBit = UInt64(1) << 50

    // User signed code and kernel code both publish as guarded pages in the
    // mandatory-BTI machine profile. The decoded leaf exposes that exact
    // control-flow evidence.
    let userCode = arm(address: page, userAccess: true, readOnly: true, uxn: false)
    XCTAssertTrue(allowed(userCode, .aarch64, space: .user, role: .signedImageCode))
    guard case .leaf(let userLeaf) = decodePageTableEntry(
      userCode, architecture: .aarch64, depthFromLeaf: 0, space: .user)
    else {
      return XCTFail("guarded aarch64 user code did not decode")
    }
    XCTAssertTrue(userLeaf.branchTargetGuarded)
    let kernelCode = arm(address: page, readOnly: true, pxn: false)
    XCTAssertTrue(allowed(kernelCode, .aarch64, space: .kernel, role: .kernelCode))
    guard case .leaf(let kernelLeaf) = decodePageTableEntry(
      kernelCode, architecture: .aarch64, depthFromLeaf: 0, space: .kernel)
    else {
      return XCTFail("guarded aarch64 kernel code did not decode")
    }
    XCTAssertTrue(kernelLeaf.branchTargetGuarded)

    // An executable leaf without the guard bypasses landing-pad enforcement;
    // a guard on data is foreign control-flow state rather than a harmless
    // attribute.
    XCTAssertFalse(
      allowed(userCode & ~guardBit, .aarch64, space: .user, role: .signedImageCode))
    XCTAssertFalse(
      allowed(kernelCode & ~guardBit, .aarch64, space: .kernel, role: .kernelCode))
    let userData = arm(address: page, userAccess: true)
    XCTAssertTrue(allowed(userData, .aarch64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(userData | guardBit, .aarch64, space: .user, role: .anonymous))
    let kernelData = arm(address: page)
    XCTAssertFalse(
      allowed(kernelData | guardBit, .aarch64, space: .kernel, role: .kernelData))

    // Permission indirection changes only the permission-index bits. Bit 50
    // remains the same mandatory guard outside that index.
    let guarded = ProtectedPageTableFormat.aarch64(lpa2: false, permissionIndirection: true)
    XCTAssertTrue(
      allowed(userCode, .aarch64, space: .user, role: .signedImageCode, format: guarded))
    XCTAssertFalse(
      allowed(
        userCode & ~guardBit, .aarch64, space: .user, role: .signedImageCode,
        format: guarded))
    XCTAssertFalse(
      allowed(
        userCode & ~(UInt64(1) << 7), .aarch64, space: .user,
        role: .signedImageCode, format: guarded))
  }

  func testUserTranslationsAreNeverGlobal() throws {
    let page: UInt64 = 0x4000_0000

    // Tarwin's aarch64 user constructors set nG; the shared kernel-half
    // constructors leave it clear. Both directions are exact, not merely a
    // preference: an ASID-tagged kernel leaf and a global user leaf are both
    // outside the translation vocabulary.
    let armUser = arm(address: page, userAccess: true)
    XCTAssertTrue(allowed(armUser, .aarch64, space: .user, role: .anonymous))
    guard case .leaf(let armUserLeaf) = decodePageTableEntry(
      armUser, architecture: .aarch64, depthFromLeaf: 0, space: .user)
    else {
      return XCTFail("ordinary aarch64 user leaf did not decode")
    }
    XCTAssertFalse(armUserLeaf.global)
    XCTAssertFalse(
      allowed(armUser & ~(UInt64(1) << 11), .aarch64, space: .user, role: .anonymous))
    let armKernel = arm(address: page)
    XCTAssertTrue(allowed(armKernel, .aarch64, space: .kernel, role: .kernelData))
    guard case .leaf(let armKernelLeaf) = decodePageTableEntry(
      armKernel, architecture: .aarch64, depthFromLeaf: 0, space: .kernel)
    else {
      return XCTFail("ordinary aarch64 kernel leaf did not decode")
    }
    XCTAssertTrue(armKernelLeaf.global)
    XCTAssertFalse(
      allowed(
        armKernel | (UInt64(1) << 11), .aarch64,
        space: .kernel, role: .kernelData))

    // x64 and rv64 kernel mappings have an explicit global composition
    // choice, but a global user mapping can survive a root switch and label
    // another process's virtual address with this process's backing frame.
    let x64UserGlobal = x64(address: page, writable: true, user: true) | (UInt64(1) << 8)
    XCTAssertFalse(allowed(x64UserGlobal, .x64, space: .user, role: .anonymous))
    let x64KernelGlobal = x64(address: page, writable: true) | (UInt64(1) << 8)
    XCTAssertTrue(allowed(x64KernelGlobal, .x64, space: .kernel, role: .kernelData))
    guard case .leaf(let x64Leaf) = decodePageTableEntry(
      x64KernelGlobal, architecture: .x64, depthFromLeaf: 0, space: .kernel)
    else {
      return XCTFail("global x64 kernel leaf did not decode")
    }
    XCTAssertTrue(x64Leaf.global)

    let rvUserGlobal = rv(address: page, r: true, w: true, user: true) | (UInt64(1) << 5)
    XCTAssertFalse(allowed(rvUserGlobal, .rv64, space: .user, role: .anonymous))
    let rvKernelGlobal = rv(address: page, r: true, w: true)
      | (UInt64(1) << 5) | (UInt64(1) << 7)
    XCTAssertTrue(allowed(rvKernelGlobal, .rv64, space: .kernel, role: .kernelData))
    guard case .leaf(let rvLeaf) = decodePageTableEntry(
      rvKernelGlobal, architecture: .rv64, depthFromLeaf: 0, space: .kernel)
    else {
      return XCTFail("global rv64 kernel leaf did not decode")
    }
    XCTAssertTrue(rvLeaf.global)
  }

  func testRv64DirtyTrackingMarkerIsExactLeafOwnership() {
    let page: UInt64 = 0x4000_0000
    let marker = UInt64(1) << 8

    // The low RSW bit is Tarwin's explicit dirty-tracking ownership marker.
    // It is composition evidence, not an optional stronger annotation: without
    // machine evidence the encoding is absent even over otherwise valid backing.
    let tracked = ProtectedPageTableFormat.rv64(
      sv57: false, extendedSoftwareBits: false, dirtyTracking: true)
    let writableTracked = rv(address: page, r: true, w: true, user: true)
      | marker | (UInt64(1) << 6)
    XCTAssertFalse(allowed(writableTracked, .rv64, space: .user, role: .anonymous))
    // It is valid on ordinary user data while writable and after write
    // authority has been sealed away with dirty evidence preserved.
    XCTAssertTrue(
      allowed(writableTracked, .rv64, space: .user, role: .anonymous, format: tracked))

    // An unmarked writable ordinary anonymous leaf is untracked. Its only
    // produced writable form is conservatively dirty: the walker may set D,
    // but no untracked owner clears it or reinterprets D-clear as exact clean
    // evidence. Sealed read-only memory and shadow-stack control-flow memory
    // are outside that ordinary writable-data publication rule.
    let untrackedDirty = rv(address: page, r: true, w: true, user: true) | 0xc0
    let untrackedClean = rv(address: page, r: true, w: true, user: true)
      | (UInt64(1) << 6)
    XCTAssertTrue(allowed(untrackedDirty, .rv64, space: .user, role: .anonymous))
    XCTAssertFalse(allowed(untrackedClean, .rv64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(untrackedDirty, .rv64, space: .user, role: .anonymous, format: tracked))
    XCTAssertTrue(
      allowed(rv(address: page, r: true, user: true), .rv64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(rv(address: page, w: true, user: true), .rv64, space: .user, role: .anonymous))

    // Without write authority there is no architectural access that can newly
    // set D. The only produced read-only carrier of that evidence is the
    // marked dirty-tracking lifecycle below; an unmarked W-clear/D-set word
    // is therefore foreign state in every backing role, not harmless
    // historical noise. Access aging may still clear A independently because
    // aging preserves rather than fabricates dirty evidence.
    let unmarkedReadOnlyDirty = rv(address: page, r: true, user: true)
      | (UInt64(1) << 6) | (UInt64(1) << 7)
    XCTAssertFalse(
      allowed(unmarkedReadOnlyDirty, .rv64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(
        unmarkedReadOnlyDirty & ~(UInt64(1) << 6), .rv64,
        space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(
        rv(address: page, r: true, x: true, user: true) | (UInt64(1) << 7),
        .rv64, space: .user, role: .signedImageCode))
    XCTAssertFalse(
      allowed(
        rv(address: page, r: true, x: true) | (UInt64(1) << 7),
        .rv64, space: .kernel, role: .kernelCode))
    XCTAssertFalse(
      allowed(
        rv(address: page, r: true) | (UInt64(1) << 7) | (UInt64(2) << 61),
        .rv64, space: .kernel, role: .deviceMemory))
    let largeReadOnlyDirty = rv(address: 0x4200_0000, r: true, user: true)
      | (UInt64(1) << 7)
    XCTAssertFalse(
      allowed(largeReadOnlyDirty, .rv64, depth: 1, space: .user, role: .anonymous))

    // Supervisor leaves are published complete rather than demand-accounted:
    // D exactly follows write authority. Access aging may clear A, but no
    // dirty-tracking owner consumes or re-arms kernel memory, so neither a
    // writable leaf with D clear nor a non-writable leaf with D set is a
    // produced kernel state. This applies equally to ordinary data and the
    // device-memory encoding.
    let kernelWritable = rv(address: page, r: true, w: true)
      | (UInt64(1) << 6) | (UInt64(1) << 7)
    XCTAssertTrue(allowed(kernelWritable, .rv64, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        kernelWritable & ~(UInt64(1) << 6), .rv64, space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(
        kernelWritable & ~(UInt64(1) << 7), .rv64, space: .kernel, role: .kernelData))
    let kernelReadOnly = rv(address: page, r: true) | (UInt64(1) << 6)
    XCTAssertTrue(allowed(kernelReadOnly, .rv64, space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(
        kernelReadOnly | (UInt64(1) << 7), .rv64, space: .kernel, role: .kernelData))
    let kernelLargeWritable = rv(address: 0x4200_0000, r: true, w: true)
      | (UInt64(1) << 6) | (UInt64(1) << 7)
    XCTAssertTrue(
      allowed(kernelLargeWritable, .rv64, depth: 1, space: .kernel, role: .kernelData))
    XCTAssertFalse(
      allowed(
        kernelLargeWritable & ~(UInt64(1) << 7), .rv64, depth: 1,
        space: .kernel, role: .kernelData))
    let kernelDeviceWritable = kernelWritable | (UInt64(2) << 61)
    XCTAssertTrue(
      allowed(kernelDeviceWritable, .rv64, space: .kernel, role: .deviceMemory))
    XCTAssertFalse(
      allowed(
        kernelDeviceWritable & ~(UInt64(1) << 7), .rv64,
        space: .kernel, role: .deviceMemory))

    let largeUntrackedDirty = rv(address: 0x4200_0000, r: true, w: true, user: true) | 0xc0
    XCTAssertTrue(
      allowed(largeUntrackedDirty, .rv64, depth: 1, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(largeUntrackedDirty, .rv64, depth: 1, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(
        largeUntrackedDirty & ~(UInt64(1) << 7), .rv64, depth: 1,
        space: .user, role: .anonymous))

    // The conservative already-dirty publication form is not anonymous-only
    // ownership: the translation format publishes every untracked writable
    // user leaf with D set whatever its backing, hardware never clears the
    // bit, and the only re-arming edit is defined for a marked leaf. A
    // writable unmarked user leaf with D clear is foreign state over guest
    // RAM and device backing exactly as over anonymous memory. The exact
    // device memory type is still required for device backing.
    XCTAssertTrue(allowed(untrackedDirty, .rv64, space: .user, role: .guestRam))
    XCTAssertFalse(allowed(untrackedClean, .rv64, space: .user, role: .guestRam))
    XCTAssertTrue(
      allowed(untrackedDirty, .rv64, space: .user, role: .guestRam, format: tracked))
    let uncachedUntrackedDirty = untrackedDirty | (UInt64(1) << 61)
    XCTAssertFalse(
      allowed(
        uncachedUntrackedDirty, .rv64, space: .user, role: .anonymous, format: tracked))
    let deviceUntrackedDirty = untrackedDirty | (UInt64(2) << 61)
    XCTAssertTrue(allowed(deviceUntrackedDirty, .rv64, space: .user, role: .deviceMemory))
    XCTAssertTrue(
      allowed(deviceUntrackedDirty, .rv64, space: .user, role: .deviceMemory, format: tracked))
    XCTAssertTrue(
      allowed(deviceUntrackedDirty, .rv64, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(deviceUntrackedDirty & ~(UInt64(1) << 7), .rv64, space: .user, role: .deviceMemory))
    XCTAssertFalse(
      allowed(untrackedDirty, .rv64, space: .user, role: .deviceMemory))

    let sealedTracked = rv(address: page, r: true, user: true)
      | marker | (UInt64(1) << 6) | (UInt64(1) << 7)
    XCTAssertTrue(allowed(sealedTracked, .rv64, space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(allowed(sealedTracked, .rv64, space: .user, role: .guestRam, format: tracked))
    XCTAssertFalse(allowed(sealedTracked, .rv64, space: .user, role: .signedImageCode, format: tracked))
    XCTAssertFalse(allowed(sealedTracked, .rv64, space: .user, role: .sealedCompileCode, format: tracked))
    let largeTracked = rv(address: 0x4200_0000, r: true, w: true, user: true) | marker
    XCTAssertTrue(
      allowed(largeTracked, .rv64, depth: 1, space: .user, role: .anonymous, format: tracked))
    // Svnapot's grouped user publication can carry the same ownership for
    // its whole 64 KiB translation grain.
    let napotTracked = rv(address: 0x4001_8000, r: true, w: true, user: true)
      | marker | (UInt64(1) << 63) | (UInt64(1) << 6)
    XCTAssertTrue(allowed(napotTracked, .rv64, space: .user, role: .anonymous, format: tracked))

    // Bit 9 has no Tarwin owner, and neither software bit belongs to a
    // branch entry.
    XCTAssertFalse(
      allowed(
        writableTracked | (UInt64(1) << 9), .rv64,
        space: .user, role: .anonymous, format: tracked))
    let branch = rv(address: 0x1_0000_0000)
    XCTAssertFalse(
      allowed(branch | marker, .rv64, depth: 1, space: .user, role: .pageTable))
    XCTAssertFalse(
      allowed(
        branch | (UInt64(1) << 9), .rv64, depth: 1,
        space: .user, role: .pageTable))

    // The marker is ordinary user-data ownership only. Kernel, global,
    // executable, device and shadow-stack leaves all have different evidence
    // lifecycles even when their permission bits otherwise decode.
    XCTAssertFalse(
      allowed(
        rv(address: page, r: true, w: true) | marker, .rv64, space: .kernel,
        role: .kernelData, format: tracked))
    XCTAssertFalse(
      allowed(
        writableTracked | (UInt64(1) << 5), .rv64,
        space: .user, role: .anonymous, format: tracked))
    XCTAssertFalse(
      allowed(
        rv(address: page, r: true, x: true, user: true) | marker,
        .rv64, space: .user, role: .signedImageCode, format: tracked))
    XCTAssertFalse(
      allowed(
        rv(address: page, r: true, w: true, user: true) | marker | (UInt64(2) << 61),
        .rv64, space: .user, role: .deviceMemory, format: tracked))
    XCTAssertFalse(
      allowed(
        rv(address: page, w: true, user: true) | marker,
        .rv64, space: .user, role: .anonymous, format: tracked))
  }

  func testRv64NapotIsExactUserLeafPublication() {
    // Svnapot's final-level encoding is N=1 with PPN[3:0]=0b1000. The base is
    // therefore the aligned 64 KiB frame plus the architectural half-pattern.
    let encodedAddress: UInt64 = 0x4001_8000
    let napot = rv(address: encodedAddress, r: true, w: true, user: true)
      | (UInt64(1) << 63) | 0xc0
    XCTAssertTrue(allowed(napot, .rv64, space: .user, role: .anonymous))
    let napotCode = rv(address: encodedAddress, r: true, x: true, user: true) | (UInt64(1) << 63)
    XCTAssertTrue(allowed(napotCode, .rv64, space: .user, role: .signedImageCode))

    // Kernel construction explicitly does not use NAPOT even where the same
    // 64 KiB extent would be representable. The encoding is also invalid at a
    // large-leaf level and with any other low-PPN pattern.
    let kernelNapot = rv(address: encodedAddress, r: true, w: true) | (UInt64(1) << 63)
    XCTAssertFalse(allowed(kernelNapot, .rv64, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(napot, .rv64, depth: 1, space: .user, role: .anonymous))
    let wrongPattern = rv(address: 0x4001_0000, r: true, user: true) | (UInt64(1) << 63)
    XCTAssertFalse(allowed(wrongPattern, .rv64, space: .user, role: .anonymous))
  }

  func testAarch64LeafPublicationStateIsExact() {
    let page: UInt64 = 0x4000_0000
    let userData = arm(address: page, userAccess: true)
    let kernelData = arm(address: page)

    // Constructors publish the leaf access flag set, but access aging writes
    // the clear form at an epoch boundary and the accounting fault path later
    // republishes the set form. Both values are live memory-management state.
    XCTAssertTrue(allowed(userData, .aarch64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(userData & ~(UInt64(1) << 10), .aarch64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(kernelData & ~(UInt64(1) << 10), .aarch64, space: .kernel, role: .kernelData))

    // In the 48-bit format the leaf's shareability is exact hardware
    // ordering state. Ordinary memory is inner-shareable in both halves.
    for shareability in [UInt64(0), 1, 2] {
      let foreignUser = (userData & ~(UInt64(3) << 8)) | shareability << 8
      let foreignKernel = (kernelData & ~(UInt64(3) << 8)) | shareability << 8
      XCTAssertFalse(allowed(foreignUser, .aarch64, space: .user, role: .anonymous))
      XCTAssertFalse(allowed(foreignKernel, .aarch64, space: .kernel, role: .kernelData))
    }

    // Device memory has the exact constructor split: user device-object
    // leaves use the fixed inner encoding of the user object constructor,
    // while kernel register pages use the outer-shareable device encoding.
    let userDevice = arm(address: page, userAccess: true) | (UInt64(1) << 2)
    XCTAssertTrue(allowed(userDevice, .aarch64, space: .user, role: .deviceMemory))
    XCTAssertFalse(
      allowed(
        arm(address: page, userAccess: true, shareability: 2) | (UInt64(1) << 2),
        .aarch64, space: .user, role: .deviceMemory))
    let kernelDevice = arm(address: page, shareability: 2) | (UInt64(1) << 2)
    XCTAssertTrue(allowed(kernelDevice, .aarch64, space: .kernel, role: .deviceMemory))
    XCTAssertFalse(
      allowed(
        arm(address: page, shareability: 3) | (UInt64(1) << 2),
        .aarch64, space: .kernel, role: .deviceMemory))

    // The 128-entry contiguous hint is leaf-local user small-page state. It
    // is valid in both permission layouts there, but is never a kernel leaf
    // or a block attribute.
    let contiguous = userData | (UInt64(1) << 52)
    XCTAssertTrue(allowed(contiguous, .aarch64, space: .user, role: .anonymous))
    let guarded = ProtectedPageTableFormat.aarch64(lpa2: false, permissionIndirection: true)
    XCTAssertTrue(
      allowed(contiguous, .aarch64, space: .user, role: .anonymous, format: guarded))

    // Exact positional evidence binds a hinted leaf to its place in the
    // 128-entry group. The constructor inserts a 2 MiB-aligned physical and
    // virtual extent together, so the 16 KiB frame number and final-table
    // slot agree modulo 128. A mismatch is not a weaker spelling of the same
    // extent: it is an isolated or wrongly placed hint claim. Legacy and
    // inspection-shaped calls without the slot keep the union behavior above.
    let contiguousBase: UInt64 = 0x4000_0000
    let firstHint = arm(address: contiguousBase, userAccess: true) | (UInt64(1) << 52)
    XCTAssertTrue(
      allowed(firstHint, .aarch64, space: .user, role: .anonymous, entryIndex: 0))
    XCTAssertFalse(
      allowed(firstHint, .aarch64, space: .user, role: .anonymous, entryIndex: 1))
    let fourthHint = arm(address: contiguousBase + 3 * UInt64(16_384), userAccess: true)
      | (UInt64(1) << 52)
    XCTAssertTrue(
      allowed(fourthHint, .aarch64, space: .user, role: .anonymous, entryIndex: 3))
    XCTAssertTrue(
      allowed(fourthHint, .aarch64, space: .user, role: .anonymous, entryIndex: 131))
    XCTAssertFalse(
      allowed(fourthHint, .aarch64, space: .user, role: .anonymous, entryIndex: 4))
    XCTAssertFalse(
      allowed(fourthHint, .aarch64, space: .user, role: .anonymous, entryIndex: 2048))
    XCTAssertFalse(
      allowed(
        kernelData | (UInt64(1) << 52), .aarch64,
        space: .kernel, role: .kernelData))
    let block = arm(address: 0x4200_0000, block: true, userAccess: true)
    XCTAssertTrue(allowed(block, .aarch64, depth: 1, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(
        block | (UInt64(1) << 52), .aarch64, depth: 1,
        space: .user, role: .anonymous))

    // In LPA2 bits [9:8] are output-address bits rather than shareability,
    // while access-flag aging and contiguous-owner rules are unchanged.
    let lpa2 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: false, addressing: .architecturalMaximum)
    let wideContiguous = arm52(address: UInt64(1) << 50, userAccess: true) | (UInt64(1) << 52)
    XCTAssertTrue(
      allowed(wideContiguous, .aarch64, space: .user, role: .anonymous, format: lpa2))
    XCTAssertTrue(
      allowed(
        wideContiguous & ~(UInt64(1) << 10), .aarch64,
        space: .user, role: .anonymous, format: lpa2))
  }

  func testDeviceMemoryRequiresItsArchitecturalMemoryType() {
    let page: UInt64 = 0x4000_0000

    // Device-nGnRE is MAIR index 1 in Tarwin's aarch64 image. WB, normal
    // non-cacheable and tagged memory are all different access contracts.
    XCTAssertTrue(
      allowed(
        arm(address: page, shareability: 2) | (UInt64(1) << 2), .aarch64,
        space: .kernel, role: .deviceMemory))
    for index in [UInt64(0), 2, 3] {
      XCTAssertFalse(
        allowed(
          arm(address: page, shareability: 2) | index << 2, .aarch64,
          space: .kernel, role: .deviceMemory))
    }

    // x64 has no distinct device memory type: device and uncached object
    // policies share the architected UC PAT entry 3. WB and WC are not device
    // mappings even though all three indices are valid object memory types.
    let x64Device = x64(address: page, writable: true) | (1 << 4) | (1 << 3)
    XCTAssertTrue(allowed(x64Device, .x64, space: .kernel, role: .deviceMemory))
    XCTAssertFalse(
      allowed(x64(address: page, writable: true), .x64, space: .kernel, role: .deviceMemory))
    let x64WriteCombining = x64(address: page, writable: true) | (1 << 7) | (1 << 4)
    XCTAssertFalse(allowed(x64WriteCombining, .x64, space: .kernel, role: .deviceMemory))

    // rv64 device memory is exactly PBMT=IO. PMA is cacheable RAM and NC is
    // the weaker non-cacheable/write-combining override, not strongly ordered
    // device memory.
    XCTAssertTrue(
      allowed(
        rv(address: page, r: true, w: true) | (UInt64(2) << 61) | (UInt64(1) << 7),
        .rv64, space: .kernel, role: .deviceMemory))
    for type in [UInt64(0), 1] {
      XCTAssertFalse(
        allowed(
          rv(address: page, r: true, w: true) | type << 61,
          .rv64, space: .kernel, role: .deviceMemory))
    }
  }

  func testSupervisorDeviceMemoryIsNeverGlobalOnX64AndRv64() {
    let page: UInt64 = 0x4000_0000

    // Both constructors state the same lifetime rule: device mappings are
    // non-global because hot-plug and remapping must not outlive their root.
    // A global bit over device backing is therefore foreign lifetime
    // ownership evidence, not an ordinary kernel-global choice.
    let x64Device = x64(address: page, writable: true) | (1 << 4) | (1 << 3)
    XCTAssertTrue(allowed(x64Device, .x64, space: .kernel, role: .deviceMemory))
    XCTAssertFalse(
      allowed(x64Device | (UInt64(1) << 8), .x64, space: .kernel, role: .deviceMemory))

    let rvDevice = rv(address: page, r: true, w: true)
      | (UInt64(2) << 61) | (UInt64(1) << 7)
    XCTAssertTrue(allowed(rvDevice, .rv64, space: .kernel, role: .deviceMemory))
    XCTAssertFalse(
      allowed(rvDevice | (UInt64(1) << 5), .rv64, space: .kernel, role: .deviceMemory))

    // The refusal is specific to device backing. Global supervisor RAM
    // remains a valid explicit kernel-half composition choice on both ISAs,
    // so these words prove the new check is not just rejecting globalness.
    XCTAssertTrue(
      allowed(
        x64(address: page, writable: true) | (UInt64(1) << 8),
        .x64, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        rv(address: page, r: true, w: true) | (UInt64(1) << 5) | (UInt64(1) << 7),
        .rv64, space: .kernel, role: .kernelData))

    // Large translations have the same device lifetime. The x64 large-page
    // PAT index-3 encoding keeps the high PAT bit clear, so only the leaf's
    // low memory-type bits change from write-back.
    let x64LargeDevice = x64(address: page, writable: true, large: true)
      | (UInt64(1) << 4) | (UInt64(1) << 3)
    XCTAssertTrue(
      allowed(x64LargeDevice, .x64, depth: 1, space: .kernel, role: .deviceMemory))
    XCTAssertFalse(
      allowed(
        x64LargeDevice | (UInt64(1) << 8), .x64, depth: 1,
        space: .kernel, role: .deviceMemory))
  }

  func testAarch64SupervisorDeviceMemoryIsNeverABlock() throws {
    let page: UInt64 = 0x4000_0000

    // The exact small kernel register page remains valid: outer-shareable
    // Device-nGnRE, privileged, never executable, one final-level page.
    let kernelDevice = arm(address: page, shareability: 2) | (UInt64(1) << 2)
    XCTAssertTrue(allowed(kernelDevice, .aarch64, space: .kernel, role: .deviceMemory))

    // The kernel device constructor has no block form: registers are mapped
    // exactly the frames a device owns, and a block would span frames
    // outside that exact ownership. A privileged device-memory leaf at a
    // block depth is foreign state even with the exact memory type and
    // shareability, in both permission layouts.
    let deviceBlock32MiB = arm(address: page, block: true, shareability: 2) | (UInt64(1) << 2)
    XCTAssertFalse(
      allowed(deviceBlock32MiB, .aarch64, depth: 1, space: .kernel, role: .deviceMemory))
    let guarded = ProtectedPageTableFormat.aarch64(lpa2: false, permissionIndirection: true)
    // The guarded-layout kernel read-write index is 12: UXN, PXN set with
    // DBM and AP[1] clear, and no read-only marker in AP[2].
    let piDevicePage = page | 3 | (UInt64(1) << 10) | (UInt64(2) << 8) | (UInt64(1) << 2)
      | (UInt64(1) << 54) | (UInt64(1) << 53)
    XCTAssertTrue(
      allowed(piDevicePage, .aarch64, space: .kernel, role: .deviceMemory, format: guarded))
    let piDeviceBlock = (piDevicePage & ~UInt64(2))
    XCTAssertFalse(
      allowed(piDeviceBlock, .aarch64, depth: 1, space: .kernel, role: .deviceMemory, format: guarded))

    // The 64 GiB level-one block of the LPA2 format has the same rule.
    let lpa2 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: false, addressing: .architecturalMaximum)
    let deviceBlock64GiB = arm52(address: UInt64(1) << 36, block: true) | (UInt64(1) << 2)
    XCTAssertFalse(
      allowed(
        deviceBlock64GiB, .aarch64, depth: 2, space: .kernel, role: .deviceMemory,
        format: lpa2))

    // The refusal is specific to privileged device memory. Ordinary kernel
    // data keeps its direct-map block forms at both depths, and user
    // device-object memory keeps the block form of its memory-object cache
    // policy vocabulary.
    XCTAssertTrue(
      allowed(
        arm(address: page, block: true), .aarch64, depth: 1, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        arm52(address: UInt64(1) << 36, block: true), .aarch64, depth: 2, space: .kernel,
        role: .kernelData, format: lpa2))
    XCTAssertTrue(
      allowed(
        arm(address: page, block: true, userAccess: true) | (UInt64(1) << 2),
        .aarch64, depth: 1, space: .user, role: .deviceMemory))
  }

  func testAarch64KernelDataMemoryTypeIsExactBackingOwnership() {
    let page: UInt64 = 0x4000_0000
    func typed(_ leaf: UInt64, _ index: UInt64) -> UInt64 {
      (leaf & ~(UInt64(7) << 2)) | index << 2
    }

    // Kernel RAM constructors publish ordinary write-back memory, plus tagged
    // normal memory for the evidenced tagged heap/direct-map form. MAIR index
    // 1 is device-register memory and indices 2/3 are user object cache-policy
    // selectors; none is a kernel-data access contract even when the leaf's
    // permissions, shareability and backing role otherwise fit.
    XCTAssertTrue(allowed(arm(address: page), .aarch64, space: .kernel, role: .kernelData))
    for index in [UInt64(1), 2, 3] {
      let shareability: UInt64 = index == 1 ? 2 : 3
      let leaf = typed(arm(address: page, shareability: shareability), index)
      XCTAssertFalse(
        allowed(leaf, .aarch64, space: .kernel, role: .kernelData),
        "aarch64 kernel data must not use MAIR index \(index)")
      let block = typed(arm(address: page, block: true, shareability: shareability), index)
      XCTAssertFalse(
        allowed(block, .aarch64, depth: 1, space: .kernel, role: .kernelData),
        "aarch64 kernel-data block must not use MAIR index \(index)")
    }

    // Permission indirection changes the permission encoding, not memory-type
    // ownership. The same device and object-policy selectors are foreign over
    // kernel RAM in the guarded layout.
    let guarded = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true)
    for index in [UInt64(1), 2, 3] {
      let shareability: UInt64 = index == 1 ? 2 : 3
      let leaf = typed(arm(address: page, shareability: shareability), index)
      XCTAssertFalse(
        allowed(leaf, .aarch64, space: .kernel, role: .kernelData, format: guarded),
        "guarded aarch64 kernel data must not use MAIR index \(index)")
    }

    // The exact tagged-kernel-memory constructor vocabulary remains valid only
    // with machine evidence, and the device/object selectors remain valid in
    // their own backing roles. This backing rule does not narrow user memory
    // object cache policy or device-register memory.
    let tagged = typed(arm(address: page), 4)
    XCTAssertTrue(
      allowed(tagged, .aarch64, space: .kernel, role: .kernelData, format: taggedArm))
    XCTAssertFalse(allowed(tagged, .aarch64, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        arm(address: page, shareability: 2) | (UInt64(1) << 2), .aarch64,
        space: .kernel, role: .deviceMemory))
    for index in [UInt64(2), 3] {
      XCTAssertTrue(
        allowed(
          typed(arm(address: page, userAccess: true), index), .aarch64,
          space: .user, role: .anonymous))
    }
  }

  func testX64AndRv64KernelDataMemoryTypeIsExactBackingOwnership() {
    let page: UInt64 = 0x4000_0000

    // x64 kernel RAM constructors publish write-back memory. PAT index 3 is
    // the uncached/device object contract and index 6 is write-combining;
    // neither is a kernel-data access contract even when permissions and the
    // backing role otherwise fit. The rule is the same at base-page and
    // large-leaf grains, including the large leaf's bit-12 high PAT bit.
    XCTAssertTrue(allowed(x64(address: page, writable: true), .x64, space: .kernel, role: .kernelData))
    let x64Uncached = x64(address: page, writable: true) | (1 << 4) | (1 << 3)
    XCTAssertFalse(
      allowed(x64Uncached, .x64, space: .kernel, role: .kernelData),
      "x64 kernel data must not use the uncached/device PAT index")
    let x64WriteCombining = x64(address: page, writable: true) | (1 << 7) | (1 << 4)
    XCTAssertFalse(
      allowed(x64WriteCombining, .x64, space: .kernel, role: .kernelData),
      "x64 kernel data must not use the write-combining PAT index")
    XCTAssertTrue(
      allowed(
        x64(address: page, writable: true, large: true), .x64, depth: 1,
        space: .kernel, role: .kernelData))
    let x64LargeWriteCombining = x64(address: page, writable: true, large: true)
      | (UInt64(1) << 12) | (UInt64(1) << 4)
    XCTAssertFalse(
      allowed(
        x64LargeWriteCombining, .x64, depth: 1, space: .kernel, role: .kernelData),
      "x64 kernel-data large leaves must not use the write-combining PAT index")

    // rv64 kernel RAM constructors publish PBMT=PMA. NC is the object-policy
    // write-combining/uncached override and IO is strongly ordered device
    // memory; neither is a kernel-data access contract. The exact backing
    // rule applies to both base pages and non-NAPOT large leaves.
    let rvKernelData = rv(address: page, r: true, w: true) | (UInt64(1) << 7)
    XCTAssertTrue(allowed(rvKernelData, .rv64, space: .kernel, role: .kernelData))
    for type in [UInt64(1), 2] {
      XCTAssertFalse(
        allowed(rvKernelData | type << 61, .rv64, space: .kernel, role: .kernelData),
        "rv64 kernel data must not use PBMT value \(type)")
      XCTAssertFalse(
        allowed(
          rvKernelData | type << 61, .rv64, depth: 1, space: .kernel, role: .kernelData),
        "rv64 kernel-data large leaves must not use PBMT value \(type)")
    }
    XCTAssertTrue(
      allowed(rvKernelData, .rv64, depth: 1, space: .kernel, role: .kernelData))

    // The backing rule does not narrow user memory-object cache policy or
    // device-register memory. A user object may still carry the NC override,
    // and device backing keeps its exact IO contract.
    let rvUserUncached = rv(address: page, r: true, w: true, user: true)
      | (UInt64(1) << 61) | (UInt64(1) << 7)
    XCTAssertTrue(allowed(rvUserUncached, .rv64, space: .user, role: .anonymous))
    let rvDevice = rv(address: page, r: true, w: true)
      | (UInt64(2) << 61) | (UInt64(1) << 7)
    XCTAssertTrue(allowed(rvDevice, .rv64, space: .kernel, role: .deviceMemory))
  }

  func testAarch64TaggedMemoryBackingIsExactTagOwnership() {
    let page: UInt64 = 0x4000_0000
    func tagged(_ leaf: UInt64) -> UInt64 {
      (leaf & ~(UInt64(7) << 2)) | (UInt64(4) << 2)
    }

    // A process-class user translation uses tagged memory only for its
    // anonymous/clone backing. Guest RAM is ordinary backing even when a
    // virtual machine exposes memory tagging internally: the host user
    // translation has no allocation-tag ownership over it.
    let userTagged = tagged(arm(address: page, userAccess: true))
    XCTAssertTrue(
      allowed(userTagged, .aarch64, space: .user, role: .anonymous, format: taggedArm))
    for role in [PageRole.guestRam, .kernelData, .deviceMemory, .signedImageCode] {
      XCTAssertFalse(
        allowed(userTagged, .aarch64, space: .user, role: role, format: taggedArm),
        "user tagged memory must not be backed by \(role)")
    }

    // The kernel-half tagged encoding is the tagged heap/direct-map memory
    // type. It is not a way to give anonymous or guest frames kernel tag
    // side effects through a second translation.
    let kernelTagged = tagged(arm(address: page))
    XCTAssertTrue(
      allowed(kernelTagged, .aarch64, space: .kernel, role: .kernelData, format: taggedArm))
    for role in [PageRole.anonymous, .guestRam] {
      XCTAssertFalse(
        allowed(kernelTagged, .aarch64, space: .kernel, role: role, format: taggedArm),
        "kernel tagged memory must not be backed by \(role)")
    }

    // The same ownership boundary applies at block granularity: both the
    // user large-page constructor and the kernel direct-map block constructor
    // have tagged forms, but neither form widens the backing role.
    let userBlock = tagged(arm(address: page, block: true, userAccess: true))
    XCTAssertTrue(
      allowed(
        userBlock, .aarch64, depth: 1, space: .user, role: .anonymous,
        format: taggedArm))
    XCTAssertFalse(
      allowed(
        userBlock, .aarch64, depth: 1, space: .user, role: .guestRam,
        format: taggedArm))
    let kernelBlock = tagged(arm(address: page, block: true))
    XCTAssertTrue(
      allowed(
        kernelBlock, .aarch64, depth: 1, space: .kernel, role: .kernelData,
        format: taggedArm))
    XCTAssertFalse(
      allowed(
        kernelBlock, .aarch64, depth: 1, space: .kernel, role: .anonymous,
        format: taggedArm))

    // Permission indirection changes the permission encoding, not tag
    // ownership. Index 13/12 writable user/kernel leaves have the same exact
    // backing split in the guarded layout.
    let guardedTagged = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true, taggedMemory: true)
    XCTAssertTrue(
      allowed(userTagged, .aarch64, space: .user, role: .anonymous, format: guardedTagged))
    XCTAssertFalse(
      allowed(userTagged, .aarch64, space: .user, role: .guestRam, format: guardedTagged))
    XCTAssertTrue(
      allowed(kernelTagged, .aarch64, space: .kernel, role: .kernelData, format: guardedTagged))
    XCTAssertFalse(
      allowed(kernelTagged, .aarch64, space: .kernel, role: .anonymous, format: guardedTagged))
  }

  func testImmutableAndProtectedBackingIsExactlyWriteBackMemory() {
    let page: UInt64 = 0x4000_0000
    let immutableRoles: [PageRole] = [
      .signedImageCode, .sealedCompileCode, .kernelCode, .pageTable, .protectedRecord,
    ]

    // aarch64: MAIR index 0 is the one ordinary write-back selector for
    // immutable and protected frames. Device, write-combining, uncached and
    // tagged selectors are different access contracts over the same frame.
    for role in immutableRoles {
      let readOnlyLeaf = arm(address: page, readOnly: true)
      XCTAssertTrue(allowed(readOnlyLeaf, .aarch64, space: .kernel, role: role))
      for index in [UInt64(1), 2, 3, 4] {
        let typedLeaf = (readOnlyLeaf & ~(UInt64(7) << 2)) | index << 2
        XCTAssertFalse(
          allowed(typedLeaf, .aarch64, space: .kernel, role: role, format: taggedArm),
          "aarch64 attribute \(index) must not back \(role)")
      }
    }

    // x64: PAT index 0 is the write-back selector. The uncacheable index 3
    // and write-combining index 6 are valid object memory types but never the
    // access contract of immutable code, tables or protected records.
    for role in immutableRoles {
      XCTAssertTrue(allowed(x64(address: page), .x64, space: .kernel, role: role))
      let uncached = x64(address: page) | (1 << 4) | (1 << 3)
      XCTAssertFalse(allowed(uncached, .x64, space: .kernel, role: role))
      let writeCombining = x64(address: page) | (1 << 7) | (1 << 4)
      XCTAssertFalse(allowed(writeCombining, .x64, space: .kernel, role: role))
    }

    // rv64: PBMT=PMA is the ordinary-memory encoding. NC and IO are override
    // memory types no immutable or protected frame is published with.
    for role in immutableRoles {
      let leaf = rv(address: page, r: true) | 0x40
      XCTAssertTrue(allowed(leaf, .rv64, space: .kernel, role: role))
      XCTAssertFalse(
        allowed(leaf | (UInt64(1) << 7), .rv64, space: .kernel, role: role),
        "immutable rv64 backing cannot carry write evidence without write authority")
      for type in [UInt64(1), 2] {
        XCTAssertFalse(
          allowed(leaf | type << 61, .rv64, space: .kernel, role: role),
          "rv64 memory type \(type) must not back \(role)")
      }
    }

    // Ordinary user and guest data roles keep their composition cache policy:
    // the immutable-backing rule does not make every data frame write-back-only.
    // The aarch64 kernel direct map's tagged normal memory likewise remains
    // admissible over kernel data exactly as its constructor publishes it.
    let taggedKernelData = (arm(address: page) & ~(UInt64(7) << 2)) | (UInt64(4) << 2)
    XCTAssertTrue(
      allowed(taggedKernelData, .aarch64, space: .kernel, role: .kernelData, format: taggedArm))
    let uncachedDevice = x64(address: page, writable: true) | (1 << 4) | (1 << 3)
    XCTAssertTrue(allowed(uncachedDevice, .x64, space: .kernel, role: .deviceMemory))
  }

  private var taggedArm: ProtectedPageTableFormat {
    .aarch64(lpa2: false, permissionIndirection: false, taggedMemory: true)
  }

  func testGatedStoreWritesExactlyTheValidatedWordAndNothingWhenRefused() {
    var writer = GatedWriter()
    var stored: [UInt64] = []
    var events: [String] = []
    func attempt(_ word: UInt64, role: PageRole) -> GatedWriteOutcome {
      writer.writePageTableEntry(
        word, architecture: .x64, depthFromLeaf: 0, space: .user,
        targetRole: { _, _ in role },
        maskInterrupts: { events.append("mask"); return true },
        openAlias: { events.append("open"); return true },
        store: { stored.append($0); events.append("store"); return true },
        closeAlias: { events.append("close"); return true },
        unmaskInterrupts: { _ in events.append("unmask") })
    }
    let good = x64(address: 0x7000, writable: true, user: true) | 0x60
    XCTAssertEqual(attempt(good, role: .anonymous), .written)
    XCTAssertEqual(stored, [good])
    XCTAssertEqual(events, ["mask", "open", "store", "close", "unmask"])

    events.removeAll()
    XCTAssertEqual(attempt(good, role: .signedImageCode), .invalid)
    XCTAssertEqual(stored, [good])
    XCTAssertEqual(events, ["mask", "open", "close", "unmask"])
  }

  func testAarch64LevelOneBlockIsTheKernelDirectMapGrainOnly() throws {
    // Section 13.2 reserves the 64 GiB level-one block form for the kernel
    // direct map: user and file-cache translations promote only to the
    // contiguous 2 MiB and level-two 32 MiB forms. A level-one block leaf in
    // a user table is therefore foreign translation-grain state whatever its
    // permission bits, backing role or machine evidence.
    let lpa2 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: false, addressing: .architecturalMaximum)
    let aligned = UInt64(2) << 36  // 128 GiB: exactly 64 GiB aligned.
    let userBlock = arm52(address: aligned, block: true, userAccess: true)
    for role in [PageRole.anonymous, .signedImageCode, .guestRam, .deviceMemory, .kernelData] {
      XCTAssertFalse(
        allowed(userBlock, .aarch64, depth: 2, space: .user, role: role, format: lpa2),
        "a user-table level-one block must not be admitted over \(role)")
    }
    // The guarded permission-indirection layout has the same grain boundary:
    // the form is kernel-only because of section 13.2, not because of one
    // permission encoding.
    let guardedLpa2 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: true, addressing: .architecturalMaximum)
    let piUserBlock = (aligned & ((UInt64(1) << 50) - 1)) | ((aligned >> 50) << 8)
      | 1 | (UInt64(1) << 10) | (UInt64(1) << 6) | (UInt64(1) << 11)
      | (UInt64(1) << 54) | (UInt64(1) << 51)
    XCTAssertFalse(
      allowed(piUserBlock, .aarch64, depth: 2, space: .user, role: .anonymous, format: guardedLpa2))

    // The exact direct-map form remains valid in the kernel half with the
    // same machine evidence: privileged, writable, never executable,
    // ordinary write-back memory over kernel data.
    let kernelBlock = arm52(address: aligned, block: true)
    XCTAssertTrue(
      allowed(kernelBlock, .aarch64, depth: 2, space: .kernel, role: .kernelData, format: lpa2))

    // A level-one block in the 48-bit format stays reserved in both halves.
    XCTAssertFalse(
      allowed(kernelBlock, .aarch64, depth: 2, space: .kernel, role: .kernelData))

    // User large translations are not narrowed: the level-two 32 MiB block
    // keeps its user-memory-object form in both descriptor formats.
    let block32 = arm(address: 0x4000_0000, block: true, userAccess: true)
    XCTAssertTrue(allowed(block32, .aarch64, depth: 1, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(
        arm52(address: 0x4000_0000, block: true, userAccess: true), .aarch64, depth: 1,
        space: .user, role: .anonymous, format: lpa2))

    // Inspection without a target half still decodes the union of the two
    // encoding regimes: the word is a well-formed level-one leaf even though
    // no user write may publish it.
    if case .leaf(let leaf)? = decodePageTableEntry(
      userBlock, architecture: .aarch64, depthFromLeaf: 2, format: lpa2)
    {
      XCTAssertEqual(leaf.byteCount, UInt64(64) << 30)
    } else {
      XCTFail("spaceless inspection must still decode the kernel-half grain")
    }
  }

  func testValidationCostDoesNotGrowWithTheNumberOfEntriesWritten() throws {
    // Repository performance rule: one store's validation is a fixed decode
    // and one role lookup, including exact root-slot vocabularies on x64 and
    // aarch64, protected-memory encryption comparison and aarch64 optional
    // control-flow-machine evidence. Compare the
    // per-entry cost of a small and a large mixed leaf/branch batch; a
    // per-entry cost that grew with history would show here.
    let addressing = try XCTUnwrap(
      X64PageTableAddressing(
        hostAddressBits: 48, amdEncryptedDataAddressBits: 43,
        amdEncryptionBitPosition: 46))
    let format = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, addressing: addressing,
      protectedMemoryEncryption: .amdEncrypted, dirtyTracking: true)
    let encryptionBit = UInt64(1) << 46
    let aarch64Format = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true, guardedControlStack: true,
      addressing: .architecturalMaximum)
    func perEntry(_ count: Int) -> Double {
      var best = UInt64.max
      for _ in 0..<5 {
        var admitted = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for index in 0..<count {
          let address = UInt64(index & 0xff) << 14
          let branch = index & 15 == 0
          let aarch64 = index & 32 != 0
          let word: UInt64
          let architecture: CpuArchitecture
          let activeFormat: ProtectedPageTableFormat
          if aarch64 {
            architecture = .aarch64
            activeFormat = aarch64Format
            if branch {
              word = arm(address: address, table: true)
            } else if index & 64 != 0 {
              word = armGCS(address: address, user: true)
            } else {
              word = arm(address: address, userAccess: true, readOnly: true)
                | (UInt64(1) << 51)
            }
          } else {
            architecture = .x64
            activeFormat = format
            if branch {
              word = x64(address: address, writable: true, user: true, noExecute: false)
                | encryptionBit
            } else {
              word = x64(address: address, writable: true, user: true) | 0x60
                | (UInt64(1) << 11)
            }
          }
          if pageTableEntryWriteAllowed(
            word, architecture: architecture,
            depthFromLeaf: branch ? 3 : 0, space: .user,
            targetRole: { _, _ in branch ? .pageTable : .anonymous },
            format: activeFormat, entryIndex: 0)
          {
            admitted += 1
          }
        }
        let cost = DispatchTime.now().uptimeNanoseconds - start
        XCTAssertEqual(admitted, count)
        if cost < best { best = cost }
      }
      return Double(best) / Double(count)
    }
    let small = perEntry(10_000)
    let large = perEntry(1_000_000)
    print("page-table entry validation: \(small) ns/entry at 10k, \(large) ns/entry at 1M")
    XCTAssertLessThan(large, small * 4 + 50)
  }
}
