import XCTest

@testable import TarwinSecurity

// Builders spell each architecture's entry from its hardware fields so the
// tests state mappings, not magic words.
private func arm(
  address: UInt64, table: Bool = false, block: Bool = false, userAccess: Bool = false,
  readOnly: Bool = false, uxn: Bool = true, pxn: Bool = true
) -> UInt64 {
  var word: UInt64 = address | 1 | (1 << 10)
  if !block { word |= 2 }
  if table { return address | 3 }
  if userAccess { word |= 1 << 6 }
  if readOnly { word |= 1 << 7 }
  if uxn { word |= 1 << 54 }
  if pxn { word |= 1 << 53 }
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
  space: PageTableSpace, role: PageRole?, format: ProtectedPageTableFormat? = nil
) -> Bool {
  pageTableEntryWriteAllowed(
    word, architecture: architecture, depthFromLeaf: depth, space: space,
    targetRole: { _, _ in role }, format: format)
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
    readOnly: readOnly, uxn: uxn, pxn: pxn) | high
}

final class PageTableEntryValidationTests: XCTestCase {
  func testOrdinaryMappingsOfEachKindAreAdmittedOnEveryArchitecture() {
    let page: UInt64 = 0x4000_0000
    // User read-write data.
    XCTAssertTrue(allowed(arm(address: page, userAccess: true), .aarch64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(x64(address: page, writable: true, user: true), .x64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(rv(address: page, r: true, w: true, user: true), .rv64, space: .user, role: .anonymous))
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
    XCTAssertTrue(allowed(rv(address: page, r: true, w: true), .rv64, space: .kernel, role: .kernelData))
    // Removing a translation needs no role at all.
    for architecture in [CpuArchitecture.aarch64, .x64, .rv64] {
      XCTAssertTrue(allowed(0, architecture, space: .user, role: nil))
      XCTAssertTrue(allowed(0, architecture, depth: 2, space: .kernel, role: nil))
    }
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
    // set. Such an entry is valid kernel data in the kernel half.
    XCTAssertTrue(
      allowed(arm(address: page, uxn: false), .aarch64, space: .kernel, role: .kernelData))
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
    // descriptor format.
    let arm64GiB = arm(address: 0x10_0000_0000, block: true, userAccess: true)
    XCTAssertFalse(allowed(arm64GiB, .aarch64, depth: 2, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(
        arm64GiB, .aarch64, depth: 2, space: .user, role: .anonymous,
        format: .aarch64(lpa2: true, permissionIndirection: false)))

    // Sv57 has one more level than Sv48. A naturally aligned leaf at depth 4
    // is malformed in Sv48 and valid with exact Sv57 evidence.
    let rv256TiB = rv(address: 0, r: true)
    XCTAssertFalse(allowed(rv256TiB, .rv64, depth: 4, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(
        rv256TiB, .rv64, depth: 4, space: .kernel, role: .kernelData,
        format: .rv64(sv57: true, extendedSoftwareBits: false)))

    // Evidence for one architecture is malformed evidence for another.
    XCTAssertFalse(
      allowed(
        rv(address: 0x4000_0000, r: true), .rv64, space: .kernel, role: .kernelData,
        format: .aarch64(lpa2: false, permissionIndirection: false)))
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

  func testX64ProtectionKeysRequirePrivilegeSpecificEvidence() {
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
    XCTAssertTrue(
      allowed(kernelLeaf, .x64, space: .kernel, role: .kernelData, format: supervisorKeys))
    XCTAssertFalse(
      allowed(kernelLeaf, .x64, space: .kernel, role: .kernelData, format: userKeys))

    // The architectural key field exists only in leaves. Even with both
    // mechanisms admitted, a table pointer carrying it is not a Tarwin
    // encoding and must not be silently masked away.
    let keyedTable = x64(address: 0x4000_0000, writable: true, user: true, noExecute: false) | key
    XCTAssertFalse(
      allowed(
        keyedTable, .x64, depth: 1, space: .user, role: .pageTable, format: bothKeys))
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
        role: .anonymous, format: .aarch64(lpa2: true, permissionIndirection: false)))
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
        targetRole: record, format: .aarch64(lpa2: true, permissionIndirection: false)))
    XCTAssertEqual(seen.count, 1)
    XCTAssertEqual(seen.first?.0, address)
    XCTAssertEqual(seen.first?.1, 16_384)
  }

  func testRv64ExtendedSoftwareMetadataRequiresEvidenceAndIsLeafLocal() {
    let metadata = UInt64(1) << 59
    let leaf = rv(address: 0x4000_0000, r: true, user: true) | metadata
    XCTAssertFalse(allowed(leaf, .rv64, space: .user, role: .anonymous))
    XCTAssertTrue(
      allowed(
        leaf, .rv64, space: .user, role: .anonymous,
        format: .rv64(sv57: false, extendedSoftwareBits: true)))

    // Even with the extension, branch entries carry no leaf-local metadata.
    let branch = rv(address: 0x1_0000_0000) | metadata
    XCTAssertFalse(
      allowed(
        branch, .rv64, depth: 1, space: .user, role: .pageTable,
        format: .rv64(sv57: false, extendedSoftwareBits: true)))
    // Bits 58:54 remain reserved in every feature state.
    XCTAssertFalse(
      allowed(
        leaf | (UInt64(1) << 58), .rv64, space: .user, role: .anonymous,
        format: .rv64(sv57: false, extendedSoftwareBits: true)))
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
    XCTAssertTrue(
      allowed(
        indexedKernelData, .aarch64, space: .kernel, role: .kernelData,
        format: kernelOverlay))
    XCTAssertFalse(
      allowed(
        indexedKernelData, .aarch64, space: .kernel, role: .kernelData,
        format: overlay))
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

  func testAarch64TableDescriptorsAreExact() {
    let table = arm(address: 0x1_0000_0000, table: true)
    XCTAssertTrue(allowed(table, .aarch64, depth: 1, space: .user, role: .pageTable))
    // The FEAT_HAFT table access flag is aging evidence, not a permission,
    // and is reserved until the machine feature is proved.
    let haft = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, hardwareTableAccessFlag: true)
    XCTAssertFalse(
      allowed(table | (UInt64(1) << 10), .aarch64, depth: 1, space: .user, role: .pageTable))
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
    let lpa2 = ProtectedPageTableFormat.aarch64(lpa2: true, permissionIndirection: false)
    let highTable = arm52(address: UInt64(1) << 50, table: true)
    XCTAssertTrue(
      allowed(highTable, .aarch64, depth: 1, space: .user, role: .pageTable, format: lpa2))
    XCTAssertFalse(
      allowed(highTable, .aarch64, depth: 1, space: .user, role: .pageTable))
  }

  func testAarch64PermissionIndirectionAndDirtyWriteAuthorityAreDecoded() {
    let page: UInt64 = 0x4000_0000
    let guarded = ProtectedPageTableFormat.aarch64(lpa2: false, permissionIndirection: true)

    // DBM with the direct read-only bit is the writable-clean dirty-tracking
    // encoding. It is already backing-store write authority even though the
    // first write has not yet happened.
    let writableClean = arm(address: page, userAccess: true, readOnly: true) | (UInt64(1) << 51)
    XCTAssertTrue(allowed(writableClean, .aarch64, space: .user, role: .anonymous))
    XCTAssertFalse(allowed(writableClean, .aarch64, space: .user, role: .signedImageCode))

    // The same scattered bits are a permission index under Tarwin's guarded
    // layout. Here a direct read-only data shape is index 13, user read-write.
    let directReadOnly = arm(address: page, userAccess: true, readOnly: true)
    XCTAssertTrue(allowed(directReadOnly, .aarch64, space: .user, role: .signedImageCode))
    XCTAssertTrue(
      allowed(directReadOnly, .aarch64, space: .user, role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(directReadOnly, .aarch64, space: .user, role: .signedImageCode, format: guarded))

    // Index 14 is a user guarded-control-stack leaf: control-flow write
    // authority, no execution. Index 9 is the same authority in the kernel
    // half. Neither may be backed by immutable code.
    let userGCS = arm(address: page) | (UInt64(1) << 51)
    XCTAssertTrue(
      allowed(userGCS, .aarch64, space: .user, role: .anonymous, format: guarded))
    XCTAssertFalse(
      allowed(userGCS, .aarch64, space: .user, role: .signedImageCode, format: guarded))
    let kernelGCS = arm(address: page, userAccess: true, pxn: false)
    XCTAssertTrue(
      allowed(kernelGCS, .aarch64, space: .kernel, role: .kernelData, format: guarded))
    XCTAssertFalse(
      allowed(kernelGCS, .aarch64, space: .kernel, role: .signedImageCode, format: guarded))
  }

  func testShadowStackControlFlowWritesCountAsWriteAuthority() {
    let page: UInt64 = 0x4000_0000
    // x64 CET recognizes Write=0/Dirty=1 as shadow-stack memory. It cannot be
    // written by ordinary stores, but control-flow instructions can still
    // mutate it, so immutable code backing is not a valid target.
    let x64Shadow = x64(address: page) | (UInt64(1) << 6)
    XCTAssertTrue(allowed(x64Shadow, .x64, space: .kernel, role: .kernelData))
    XCTAssertFalse(allowed(x64Shadow, .x64, space: .kernel, role: .signedImageCode))

    // rv64 Zicfiss uses the final-level W-without-R encoding for the same
    // control-flow-only write authority, in both privilege halves.
    XCTAssertTrue(
      allowed(rv(address: page, w: true), .rv64, space: .kernel, role: .kernelData))
    XCTAssertTrue(
      allowed(rv(address: page, w: true, user: true), .rv64, space: .user, role: .anonymous))
    XCTAssertFalse(
      allowed(rv(address: page, w: true, user: true), .rv64, space: .user, role: .signedImageCode))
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
    let good = x64(address: 0x7000, writable: true, user: true)
    XCTAssertEqual(attempt(good, role: .anonymous), .written)
    XCTAssertEqual(stored, [good])
    XCTAssertEqual(events, ["mask", "open", "store", "close", "unmask"])

    events.removeAll()
    XCTAssertEqual(attempt(good, role: .signedImageCode), .invalid)
    XCTAssertEqual(stored, [good])
    XCTAssertEqual(events, ["mask", "open", "close", "unmask"])
  }

  func testValidationCostDoesNotGrowWithTheNumberOfEntriesWritten() {
    // Repository performance rule: one store's validation is a fixed decode
    // and one role lookup. Compare the per-entry cost of a small and a large
    // batch; a per-entry cost that grew with history would show here.
    func perEntry(_ count: Int) -> Double {
      var best = UInt64.max
      for _ in 0..<5 {
        var admitted = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for index in 0..<count {
          let address = UInt64(index) << 12
          if pageTableEntryWriteAllowed(
            x64(address: address, writable: true, user: true), architecture: .x64,
            depthFromLeaf: 0, space: .user, targetRole: { _, _ in .anonymous })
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
