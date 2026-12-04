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
  space: PageTableSpace, role: PageRole?
) -> Bool {
  pageTableEntryWriteAllowed(
    word, architecture: architecture, depthFromLeaf: depth, space: space,
    targetRole: { _, _ in role })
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
    let table: UInt64 = 0x1_0000_0000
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
    let cases: [(UInt64, CpuArchitecture, UInt8, UInt64, UInt64)] = [
      (arm(address: 0x4000_C000, userAccess: true), .aarch64, 0, 0x4000_C000, 16_384),
      (arm(address: 0x4200_0000, block: true, userAccess: true), .aarch64, 1, 0x4200_0000, 32 << 20),
      (x64(address: 0x4000_3000, user: true), .x64, 0, 0x4000_3000, 4_096),
      (x64(address: 0x4020_0000, user: true, large: true), .x64, 1, 0x4020_0000, 2 << 20),
      (x64(address: 0x8000_0000, user: true, large: true), .x64, 2, 0x8000_0000, 1 << 30),
      (rv(address: 0x4000_3000, r: true, user: true), .rv64, 0, 0x4000_3000, 4_096),
      (rv(address: 0x4020_0000, r: true, user: true), .rv64, 1, 0x4020_0000, 2 << 20),
      // Contiguous 64 KiB range.
      (rv(address: 0x4001_8000, r: true, user: true) | (1 << 63), .rv64, 0, 0x4001_0000, 65_536),
    ]
    for (word, architecture, depth, address, bytes) in cases {
      seen.removeAll()
      XCTAssertTrue(
        pageTableEntryWriteAllowed(
          word, architecture: architecture, depthFromLeaf: depth, space: .user, targetRole: record))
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
    // rv64: write-only; pointer at the last level; misaligned superpage;
    // reserved high bits; pointer carrying the user bit; undefined
    // contiguous pattern.
    XCTAssertFalse(allowed(rv(address: 0x4000_0000, w: true), .rv64, space: .kernel, role: .kernelData))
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
