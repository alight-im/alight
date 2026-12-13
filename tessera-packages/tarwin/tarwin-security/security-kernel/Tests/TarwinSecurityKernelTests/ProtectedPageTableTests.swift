import Foundation
import TarwinSecurity
import XCTest

@testable import TarwinSecurityKernel

private func x64Entry(
  address: UInt64, writable: Bool = false, user: Bool = false, executable: Bool = false
) -> UInt64 {
  var word = address | 1
  if writable { word |= 2 }
  if user { word |= 4 }
  if !executable { word |= UInt64(1) << 63 }
  // An untracked writable user leaf publishes in the conservative
  // already-dirty form: publication is the last certain write observation,
  // so the constructor carries the accessed and dirty bits. Table-pointer
  // uses of this builder pass `executable: true` and never carry them:
  // hardware sets no dirty evidence in a branch entry.
  if user, writable, !executable { word |= 0x60 }
  return word
}

private func rv64Entry(
  address: UInt64, readable: Bool = false, writable: Bool = false, executable: Bool = false,
  user: Bool = false
) -> UInt64 {
  var word = ((address >> 12) << 10) | 1
  if readable { word |= 2 }
  if writable { word |= 4 }
  if executable { word |= 8 }
  if user { word |= 16 }
  return word
}

/// A final-level aarch64 user read-write data leaf in the 48-bit direct
/// permission layout: valid page descriptor, access flag, inner shareable,
/// user reachable, ASID-tagged and never executable at either privilege.
private func aarch64Entry(address: UInt64) -> UInt64 {
  address | 1 | 2 | (UInt64(1) << 10) | (UInt64(3) << 8)
    | (UInt64(1) << 6) | (UInt64(1) << 11) | (UInt64(1) << 54) | (UInt64(1) << 53)
}

/// A final-level 48-bit guarded-layout GCS leaf: user PIIndex 14 or kernel
/// PIIndex 9 over a 16 KiB normal-write-back frame.
private func aarch64GCSEntry(address: UInt64, user: Bool) -> UInt64 {
  address | 1 | 2 | (UInt64(1) << 10) | (UInt64(3) << 8) | (UInt64(1) << 54)
    | (user
      ? (UInt64(1) << 11) | (UInt64(1) << 51) | (UInt64(1) << 53)
      : UInt64(1) << 6)
}

/// Section 25.2.1 over a kernel composition's protected translation tables:
/// the memory manager can store an entry only through the protected-data
/// gate, and the store is judged from the entry's exact hardware encoding.
final class KernelProtectedPageTableTests: XCTestCase {
  func testLayoutPutsTranslationTablesAfterTheFixedProtectedRecords() throws {
    let layout = try XCTUnwrap(
      ProtectedDataLayout(
        imageCapacity: 100, processCapacity: 300, pageWordCount: 512,
        pageTablePageCount: 3))
    XCTAssertEqual(layout.pageTableFirstWord % 512, 0)
    XCTAssertEqual(layout.pageTableWordCount, 3 * 512)
    XCTAssertGreaterThan(layout.pageTableFirstWord, layout.resourceFirstWord)
    XCTAssertEqual(layout.wordCount, layout.pageTableFirstWord + layout.pageTableWordCount)
    XCTAssertNil(
      ProtectedDataLayout(
        imageCapacity: 1, processCapacity: 1, pageWordCount: 512,
        pageTablePageCount: Int.max))
  }

  func testAValidEntryIsStoredThroughTheGateAndARefusedOneWritesNothing() throws {
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 2))
    let (port, data) = (fixture.port, fixture.data)
    port.run(cpu: 0) {
      let page: UInt64 = 0x4000_0000
      let dataEntry = x64Entry(address: page, writable: true, user: true)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          3, value: dataEntry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.readPageTableEntry(3), dataEntry)
      XCTAssertEqual(port.load(data.layout.pageTableFirstWord + 3), dataEntry)

      // W^X is judged from the hardware bits, not from the role the caller
      // says the target has.
      let executableData = x64Entry(address: page, writable: true, user: true, executable: true)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          3, value: executableData, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(3), dataEntry)

      // A signed-code page cannot become writable, and an unknown physical
      // extent cannot be mapped at all.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          4, value: dataEntry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .signedImageCode }),
        .invalid)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          4, value: dataEntry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in nil }),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(4), 0)

      // The second page of the region uses the same CPU's alias for that
      // page; offsets outside the region never reach record memory.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          513, value: dataEntry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.readPageTableEntry(513), dataEntry)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1024, value: dataEntry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
    XCTAssertEqual(port.refusedStores, 0)
  }

  func testX64UserRootBranchValidationUsesExactProtectedTableSlot() throws {
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 2))
    let (port, data) = (fixture.port, fixture.data)
    port.run(cpu: 0) {
      let table: UInt64 = 0x4000_0000
      let userBranch = table | 7
      let importedKernelBranch = table | 3
      let pageTableRole: (UInt64, UInt64) -> PageRole? = { _, _ in .pageTable }

      // Slot 3 is in the lower user half of a four-level root. Only the
      // user-constructed P+RW+U branch may be published there; the imported
      // kernel vocabulary would detach every user translation beneath it.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          3, value: userBranch, architecture: .x64, depthFromLeaf: 3, space: .user,
          targetRole: pageTableRole),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          3, value: importedKernelBranch, architecture: .x64, depthFromLeaf: 3,
          space: .user, targetRole: pageTableRole),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(3), userBranch)

      // Slot 256 is the first imported upper-half slot. Only the kernel-half
      // P+RW branch may be published there; the user-permissive form would
      // make the kernel hierarchy user reachable.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          256, value: importedKernelBranch, architecture: .x64, depthFromLeaf: 3,
          space: .user, targetRole: pageTableRole),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          256, value: userBranch, architecture: .x64, depthFromLeaf: 3, space: .user,
          targetRole: pageTableRole),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(256), importedKernelBranch)

      // The region offset is positional evidence modulo one architectural
      // table page: slot 3 or 256 in a later root table has exactly the same
      // half meaning. Using the raw region offset instead would fail or
      // misclassify every root after the first page.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          512 + 3, value: userBranch, architecture: .x64, depthFromLeaf: 3,
          space: .user, targetRole: pageTableRole),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          512 + 3, value: importedKernelBranch, architecture: .x64, depthFromLeaf: 3,
          space: .user, targetRole: pageTableRole),
        .invalid)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          512 + 256, value: importedKernelBranch, architecture: .x64, depthFromLeaf: 3,
          space: .user, targetRole: pageTableRole),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          512 + 256, value: userBranch, architecture: .x64, depthFromLeaf: 3,
          space: .user, targetRole: pageTableRole),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(512 + 3), userBranch)
      XCTAssertEqual(data.readPageTableEntry(512 + 256), importedKernelBranch)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
  }

  func testX64LA57UserRootBranchValidationUsesExactProtectedTableSlot() throws {
    let format = ProtectedPageTableFormat.x64(la57: true, page1GiB: false)
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 1, pageTableFormat: format))
    let (port, data) = (fixture.port, fixture.data)
    port.run(cpu: 0) {
      let table: UInt64 = 0x4000_0000
      let userBranch = table | 7
      let importedKernelBranch = table | 3
      let pageTableRole: (UInt64, UInt64) -> PageRole? = { _, _ in .pageTable }

      // LA57 moves the root to depth four. The installed machine-format
      // evidence must reach the production entry point with the position:
      // depth three is an ordinary user-table branch there, while depth four
      // keeps the lower/imported-upper 256-slot split.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          3, value: userBranch, architecture: .x64, depthFromLeaf: 3,
          space: .user, targetRole: pageTableRole),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          4, value: userBranch, architecture: .x64, depthFromLeaf: 4,
          space: .user, targetRole: pageTableRole),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          4, value: importedKernelBranch, architecture: .x64, depthFromLeaf: 4,
          space: .user, targetRole: pageTableRole),
        .invalid)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          256, value: importedKernelBranch, architecture: .x64, depthFromLeaf: 4,
          space: .user, targetRole: pageTableRole),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          256, value: userBranch, architecture: .x64, depthFromLeaf: 4,
          space: .user, targetRole: pageTableRole),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(4), userBranch)
      XCTAssertEqual(data.readPageTableEntry(256), importedKernelBranch)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
  }

  func testAarch64ContiguousHintValidationUsesExactProtectedTableSlot() throws {
    let fixture = try XCTUnwrap(Fixture(pageWordCount: 2048, pageTablePages: 2))
    let (port, data) = (fixture.port, fixture.data)
    port.run(cpu: 0) {
      let base: UInt64 = 0x4000_0000
      let contiguousBit = UInt64(1) << 52
      let first = aarch64Entry(address: base) | contiguousBit
      let fourth = aarch64Entry(address: base + 3 * UInt64(16_384)) | contiguousBit

      // The constructor publishes a 2 MiB-aligned contiguous extent as 128
      // adjacent final-table entries. Frame zero belongs in slot zero and the
      // fourth frame in slot three; the same hardware word in a different
      // slot is a misplaced hint claim, not another spelling of that extent.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: first, architecture: .aarch64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: first, architecture: .aarch64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          3, value: fourth, architecture: .aarch64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          4, value: fourth, architecture: .aarch64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(0), first)
      XCTAssertEqual(data.readPageTableEntry(1), 0)
      XCTAssertEqual(data.readPageTableEntry(3), fourth)
      XCTAssertEqual(data.readPageTableEntry(4), 0)

      // In a later table page the same slot evidence is modulo one 2048-entry
      // architectural table page. Using the raw protected-region offset
      // directly would reject every entry after the first page instead of
      // describing its slot in the table that owns it.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          2048 + 3, value: fourth, architecture: .aarch64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          2048 + 4, value: fourth, architecture: .aarch64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(2048 + 3), fourth)
      XCTAssertEqual(data.readPageTableEntry(2048 + 4), 0)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
  }

  func testAarch64RootBranchValidationUsesExactProtectedTableSlot() throws {
    let fixture = try XCTUnwrap(Fixture(pageWordCount: 2048, pageTablePages: 1))
    let (port, data) = (fixture.port, fixture.data)
    let lpa2 = ProtectedPageTableFormat.aarch64(
      lpa2: true, permissionIndirection: false, addressing: .architecturalMaximum)
    port.run(cpu: 0) {
      let branch = UInt64(0x4000_0000) | 3
      let pageTableRole: (UInt64, UInt64) -> PageRole? = { _, _ in .pageTable }

      // A Tarwin user root uses only slot zero: the 47-bit user range lies
      // entirely inside the first root extent of the 16 KiB-granule walk.
      // The protected-region offset, not the speculation-masked alias index,
      // is what supplies that exact slot to validation.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: branch, architecture: .aarch64, depthFromLeaf: 3, space: .user,
          targetRole: pageTableRole),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: branch, architecture: .aarch64, depthFromLeaf: 3, space: .user,
          targetRole: pageTableRole),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(0), branch)
      XCTAssertEqual(data.readPageTableEntry(1), 0)

      // The 48-bit kernel root uses slot one, the upper half of its input
      // half. In the FEAT_LPA2 regime the kernel's 52-bit upper input half
      // instead uses architectural root slots zero through thirty-one.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: branch, architecture: .aarch64, depthFromLeaf: 3, space: .kernel,
          targetRole: pageTableRole),
        .invalid)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: branch, architecture: .aarch64, depthFromLeaf: 3, space: .kernel,
          targetRole: pageTableRole),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          31, value: branch, architecture: .aarch64, depthFromLeaf: 3, space: .kernel,
          targetRole: pageTableRole, format: lpa2),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          32, value: branch, architecture: .aarch64, depthFromLeaf: 3, space: .kernel,
          targetRole: pageTableRole, format: lpa2),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(31), branch)
      XCTAssertEqual(data.readPageTableEntry(32), 0)

      // Lower levels use every cell of a 2,048-entry table page; sparseness
      // is exact root geometry rather than a general limit on high indices.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          2047, value: branch, architecture: .aarch64, depthFromLeaf: 2, space: .user,
          targetRole: pageTableRole),
        .written)
      XCTAssertEqual(data.readPageTableEntry(2047), branch)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
  }

  func testPageTableWritesRequireTheArchitecturalTablePageSize() throws {
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 1))
    let (port, data) = (fixture.port, fixture.data)
    port.run(cpu: 0) {
      // The fixture's 512-word pages are exact x64/rv64 table pages but only
      // a quarter of Tarwin's 16 KiB aarch64 table page. Positional evidence
      // cannot be reinvented inside the wrong storage granularity.
      let x64Data = x64Entry(address: 0x4000_0000, writable: true, user: true)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: x64Data, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      let rv64Data = rv64Entry(
        address: 0x4000_0000, readable: true, writable: true, user: true) | 0xC0
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          2, value: rv64Data, architecture: .rv64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: aarch64Entry(address: 0x4000_0000), architecture: .aarch64,
          depthFromLeaf: 0, space: .user, targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(1), 0)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
  }

  func testProtectedDataWithoutAPageTableRegionRefusesEveryEntryWrite() throws {
    let fixture = try XCTUnwrap(Fixture())
    fixture.port.run(cpu: 0) {
      XCTAssertEqual(
        fixture.data.writeProtectedPageTableEntry(
          0, value: x64Entry(address: 0x4000, writable: true, user: true),
          architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertFalse(fixture.port.aliasOpen)
    }
  }

  func testPageTableWriteOnNoCPUAndAliasCloseFailureStoreNothingFurther() throws {
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 1))
    let (port, data) = (fixture.port, fixture.data)
    let entry = x64Entry(address: 0x4000_0000, writable: true, user: true)
    XCTAssertEqual(
      data.writeProtectedPageTableEntry(
        0, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
        targetRole: { _, _ in .anonymous }),
      .aliasOpenFailed)
    XCTAssertEqual(data.readPageTableEntry(0), 0)

    port.run(cpu: 0) {
      port.closeFails = true
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .aliasCloseFailed)
      XCTAssertTrue(data.aliasLeftOpen)
      XCTAssertTrue(port.interruptsMasked)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .aliasCloseFailed)
    }
  }

  func testIndependentEntriesOnDifferentCPUsProceedTogether() throws {
    let fixture = try XCTUnwrap(Fixture(cpus: 2, pageTablePages: 2))
    let (port, data) = (fixture.port, fixture.data)
    let entry = x64Entry(address: 0x4000_0000, writable: true, user: true)
    let ready = DispatchSemaphore(value: 0)
    let start = DispatchSemaphore(value: 0)
    let group = DispatchGroup()
    let failures = Failures()
    for cpu in 0..<2 {
      group.enter()
      DispatchQueue.global().async {
        port.run(cpu: cpu) {
          ready.signal()
          start.wait()
          let word = cpu * 512 + 7
          for _ in 0..<500 {
            if data.writeProtectedPageTableEntry(
              word, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
              targetRole: { _, _ in .anonymous }) != .written
            {
              failures.add("cpu \(cpu)")
              break
            }
          }
        }
        group.leave()
      }
    }
    ready.wait()
    ready.wait()
    start.signal()
    start.signal()
    group.wait()
    XCTAssertEqual(failures.all, [])
    port.run(cpu: 0) {
      XCTAssertEqual(data.readPageTableEntry(7), entry)
      XCTAssertEqual(data.readPageTableEntry(519), entry)
    }
  }

  func testClearingOneTablePageZerosOnlyThatPageThroughOneGate() throws {
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 2))
    let (port, data) = (fixture.port, fixture.data)
    let entry = x64Entry(address: 0x4000_0000, writable: true, user: true)
    port.run(cpu: 0) {
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          511, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          512, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)

      XCTAssertEqual(data.clearProtectedPageTablePage(0), .written)
      for word in 0..<512 {
        XCTAssertEqual(data.readPageTableEntry(word), 0)
      }
      XCTAssertEqual(data.readPageTableEntry(512), entry)
      XCTAssertEqual(data.clearProtectedPageTablePage(2), .invalid)
      XCTAssertEqual(data.readPageTableEntry(512), entry)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
    XCTAssertEqual(port.refusedStores, 0)
  }

  func testFormatEvidenceReachesProtectedDataValidation() throws {
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 1))
    let (port, data) = (fixture.port, fixture.data)
    port.run(cpu: 0) {
      let tablePointer = x64Entry(address: 0x1_0000_0000, writable: true, user: true, executable: true)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: tablePointer, architecture: .x64, depthFromLeaf: 4, space: .user,
          targetRole: { _, _ in .pageTable }),
        .invalid)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: tablePointer, architecture: .x64, depthFromLeaf: 4, space: .user,
          targetRole: { _, _ in .pageTable },
          format: .x64(
            la57: true, page1GiB: false,
            addressing: .architecturalMaximumUnencrypted)),
        .written)
      XCTAssertEqual(data.readPageTableEntry(0), tablePointer)

      let oneGiB = x64Entry(address: 0x4000_0000, user: true) | (UInt64(1) << 7)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: oneGiB, architecture: .x64, depthFromLeaf: 2, space: .user,
          targetRole: { _, _ in .anonymous },
          format: .x64(la57: false, page1GiB: false)),
        .invalid)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: oneGiB, architecture: .x64, depthFromLeaf: 2, space: .user,
          targetRole: { _, _ in .anonymous },
          format: .x64(la57: false, page1GiB: true)),
        .written)
      XCTAssertEqual(data.readPageTableEntry(1), oneGiB)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
  }

  func testRv64ConstructionWidthEvidenceReachesTheProtocolEntryPoint() throws {
    let width40 = try XCTUnwrap(Rv64PageTableAddressing(physicalAddressBits: 40))
    let format = ProtectedPageTableFormat.rv64(
      sv57: false, extendedSoftwareBits: false, addressing: width40)
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 1, pageTableFormat: format))
    let (port, data) = (fixture.port, fixture.data)
    let firstAbove32Bit = rv64Entry(
      address: 0x1_0000_0000, readable: true, user: true)
    let firstAbove40Bit = rv64Entry(
      address: UInt64(1) << 40, readable: true, user: true)
    port.run(cpu: 0) {
      // The machine format installed at construction is what the protocol
      // entry point uses: a frame above the fail-closed 32-bit profile but
      // inside the exact admitted 40-bit width is admitted without a
      // per-write format override, while the first frame outside that width
      // writes nothing.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: firstAbove32Bit, architecture: .rv64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.readPageTableEntry(0), firstAbove32Bit)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: firstAbove40Bit, architecture: .rv64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(1), 0)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }

    let baseFixture = try XCTUnwrap(Fixture(pageTablePages: 1))
    baseFixture.port.run(cpu: 0) {
      XCTAssertEqual(
        baseFixture.data.writeProtectedPageTableEntry(
          0, value: firstAbove32Bit, architecture: .rv64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(baseFixture.data.readPageTableEntry(0), 0)
    }
  }

  func testAarch64ConstructionWidthEvidenceReachesTheProtocolEntryPoint() throws {
    let width40 = try XCTUnwrap(Aarch64PageTableAddressing(physicalAddressBits: 40))
    let format = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: false, addressing: width40)
    let fixture = try XCTUnwrap(
      Fixture(pageWordCount: 2048, pageTablePages: 1, pageTableFormat: format))
    let (port, data) = (fixture.port, fixture.data)
    let firstAbove32Bit = aarch64Entry(address: 0x1_0000_0000)
    let firstAbove40Bit = aarch64Entry(address: UInt64(1) << 40)
    port.run(cpu: 0) {
      // The machine format installed at construction is what the protocol
      // entry point uses: a frame above the fail-closed 32-bit profile but
      // inside the exact admitted 40-bit width is admitted without a
      // per-write format override, while the first frame outside that width
      // writes nothing.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: firstAbove32Bit, architecture: .aarch64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.readPageTableEntry(0), firstAbove32Bit)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: firstAbove40Bit, architecture: .aarch64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(data.readPageTableEntry(1), 0)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }

    let baseFixture = try XCTUnwrap(Fixture(pageWordCount: 2048, pageTablePages: 1))
    baseFixture.port.run(cpu: 0) {
      XCTAssertEqual(
        baseFixture.data.writeProtectedPageTableEntry(
          0, value: firstAbove32Bit, architecture: .aarch64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(baseFixture.data.readPageTableEntry(0), 0)
    }
  }

  func testConstructionFormatEvidenceReachesTheProtocolEntryPoint() throws {
    let format = ProtectedPageTableFormat.x64(
      la57: true, page1GiB: true, addressing: .architecturalMaximumUnencrypted)
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 1, pageTableFormat: format))
    let (port, data) = (fixture.port, fixture.data)
    XCTAssertEqual(data.pageTableFormat, format)
    port.run(cpu: 0) {
      let tablePointer = x64Entry(address: 0x1_0000_0000, writable: true, user: true, executable: true)
      // This is the exact no-extra-argument witness shape used by the memory
      // manager's gate protocol; it now receives the machine evidence the
      // protected-data value was constructed with rather than silently
      // reverting to the base profile.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: tablePointer, architecture: .x64, depthFromLeaf: 4, space: .user,
          targetRole: { _, _ in .pageTable }),
        .written)
      XCTAssertEqual(data.readPageTableEntry(0), tablePointer)

      let oneGiB = x64Entry(address: 0x4000_0000, user: true) | (UInt64(1) << 7)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: oneGiB, architecture: .x64, depthFromLeaf: 2, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.readPageTableEntry(1), oneGiB)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
  }

  func testConstructionDirtyTrackingEvidenceReachesTheProtocolEntryPoint() throws {
    let format = ProtectedPageTableFormat.x64(
      la57: false, page1GiB: false, dirtyTracking: true)
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 1, pageTableFormat: format))
    let (port, data) = (fixture.port, fixture.data)
    let tracked = x64Entry(address: 0x4000_0000, writable: true, user: true)
      | (UInt64(1) << 11)
    port.run(cpu: 0) {
      // The memory manager's no-extra-argument gate uses the immutable boot
      // composition evidence. With exact dirty-tracking evidence the marked
      // ordinary user-data lifecycle reaches the protected table; the same
      // word remains foreign state in a boot whose format omits that owner.
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: tracked, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.readPageTableEntry(0), tracked)
    }

    let baseFixture = try XCTUnwrap(Fixture(pageTablePages: 1))
    baseFixture.port.run(cpu: 0) {
      XCTAssertEqual(
        baseFixture.data.writeProtectedPageTableEntry(
          0, value: tracked, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(baseFixture.data.readPageTableEntry(0), 0)
    }
  }

  func testConstructionGuardedControlStackEvidenceReachesTheProtocolEntryPoint() throws {
    let format = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true, guardedControlStack: true)
    let fixture = try XCTUnwrap(
      Fixture(pageWordCount: 2048, pageTablePages: 1, pageTableFormat: format))
    let (port, data) = (fixture.port, fixture.data)
    let userShadow = aarch64GCSEntry(address: 0x4000_0000, user: true)
    let kernelShadow = aarch64GCSEntry(address: 0x4000_0000, user: false)
    port.run(cpu: 0) {
      // The memory manager's no-extra-argument protocol entry point uses the
      // immutable machine evidence installed in protected data. With exact
      // FEAT_GCS evidence both halves' control-flow permission indices reach
      // their exact backing roles through the gate.
      XCTAssertEqual(data.pageTableFormat, format)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          0, value: userShadow, architecture: .aarch64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.readPageTableEntry(0), userShadow)
      XCTAssertEqual(
        data.writeProtectedPageTableEntry(
          1, value: kernelShadow, architecture: .aarch64, depthFromLeaf: 0,
          space: .kernel, targetRole: { _, _ in .kernelData }),
        .written)
      XCTAssertEqual(data.readPageTableEntry(1), kernelShadow)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }

    // Permission indirection alone is not control-flow-machine evidence. In
    // a boot whose otherwise identical format omits FEAT_GCS the same words
    // are foreign encodings and the gate writes nothing.
    let unprovenFormat = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true)
    let unprovenFixture = try XCTUnwrap(
      Fixture(
        pageWordCount: 2048, pageTablePages: 1, pageTableFormat: unprovenFormat))
    unprovenFixture.port.run(cpu: 0) {
      XCTAssertEqual(
        unprovenFixture.data.writeProtectedPageTableEntry(
          0, value: userShadow, architecture: .aarch64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(
        unprovenFixture.data.writeProtectedPageTableEntry(
          1, value: kernelShadow, architecture: .aarch64, depthFromLeaf: 0,
          space: .kernel, targetRole: { _, _ in .kernelData }),
        .invalid)
      XCTAssertEqual(unprovenFixture.data.readPageTableEntry(0), 0)
      XCTAssertEqual(unprovenFixture.data.readPageTableEntry(1), 0)
    }
  }

  func testANestedProtectedStoreFromTheRoleLookupIsRefusedBusy() throws {
    let fixture = try XCTUnwrap(Fixture(pageTablePages: 1))
    let (port, data) = (fixture.port, fixture.data)
    port.run(cpu: 0) {
      var nested: GatedWriteOutcome?
      let entry = x64Entry(address: 0x4000_0000, writable: true, user: true)
      let outcome = data.writeProtectedPageTableEntry(
        0, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
        targetRole: { _, _ in
          nested = data.createResource(kind: 1, object: 9, rights: 1)
          return .anonymous
        })
      XCTAssertEqual(outcome, .written)
      XCTAssertEqual(nested, .busy)
      XCTAssertEqual(data.resourceRights(kind: 1, object: 9), 0)
      XCTAssertEqual(data.readPageTableEntry(0), entry)
      XCTAssertFalse(port.interruptsMasked)
      XCTAssertFalse(port.aliasOpen)
    }
  }
}
