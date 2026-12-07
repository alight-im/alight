import Foundation
import Testing
@testable import TarwinArchX64

@Suite("Memory encryption translation")
struct MemoryEncryptionTranslationTests {
  private func cpuid(bit: UInt8, reduction: UInt8) -> X64AMDMemoryEncryptionCPUID {
    X64AMDMemoryEncryptionCPUID(eax: 1, ebx: UInt64(bit) | UInt64(reduction) << 6)
  }

  @Test func encryptionGeometryDerivesReducedDataWidthAndLeafBit() {
    let encoding = X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 47, reduction: 1), hostAddressBits: 48)
    #expect(encoding != nil)
    #expect(encoding?.dataAddressBits == 47)
    #expect(encoding?.dataWidth(hostAddressBits: 48) == 47)
    #expect(encoding?.dataWidth(hostAddressBits: 52) == nil)
    #expect(encoding?.encryptionBitMask == UInt64(1) << 47)
  }

  @Test func malformedEncryptionGeometryIsRefusedRatherThanClipped() {
    #expect(X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 11, reduction: 1), hostAddressBits: 48) == nil)
    #expect(X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 52, reduction: 1), hostAddressBits: 48) == nil)
    #expect(X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 48, reduction: 1), hostAddressBits: 48) == nil)
    #expect(X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 46, reduction: 1), hostAddressBits: 48) == nil)
  }

  @Test func encryptedBaseLeafCarriesCBitAndValidatesReducedWidth() {
    guard let encoding = X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 47, reduction: 1), hostAddressBits: 48)
    else { Issue.record("valid encryption geometry refused"); return }
    let last = (UInt64(1) << 47) - 4096
    let leaf = x64UserPageCached(
      last, paBits: 48, write: true, execute: false, cachePolicy: .writeBack,
      encryption: encoding)
    #expect(leaf & (UInt64(1) << 47) != 0)
    #expect(x64UserPageCached(
      UInt64(1) << 47, paBits: 48, write: true, execute: false, cachePolicy: .writeBack,
      encryption: encoding) == 0)
    #expect(x64UserPageCached(
      last, paBits: 52, write: true, execute: false, cachePolicy: .writeBack,
      encryption: encoding) == 0)
    #expect(x64UserPageCached(
      last, paBits: 48, write: true, execute: false, cachePolicy: .device,
      encryption: encoding) == 0)
    #expect(x64UserPageCached(
      last, paBits: 48, write: true, execute: false, cachePolicy: .device) != 0)
  }

  @Test func encryptedLargeLeafValidatesWholeContiguousExtent() {
    guard let encoding = X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 47, reduction: 1), hostAddressBits: 48)
    else { Issue.record("valid encryption geometry refused"); return }
    let size = X64LargePageLevel.page2MiB.bytes
    let last = (UInt64(1) << 47) - size
    let valid = x64KernelLargePageCached(
      last, paBits: 48, write: true, execute: false, cachePolicy: .writeBack,
      level: .page2MiB, encryption: encoding)
    #expect(valid & (UInt64(1) << 47) != 0)
    #expect(valid & (UInt64(1) << 7) != 0)
    #expect(x64KernelLargePageCached(
      last + size, paBits: 48, write: true, execute: false, cachePolicy: .writeBack,
      level: .page2MiB, encryption: encoding) == 0)
    #expect(x64KernelLargePageCached(
      last + size - 1, paBits: 48, write: true, execute: false, cachePolicy: .writeBack,
      level: .page2MiB, encryption: encoding) == 0)
  }

  @Test func encryptedUserInsertionPublishesEncodedLeaf() {
    guard let encoding = X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 47, reduction: 1), hostAddressBits: 48)
    else { Issue.record("valid encryption geometry refused"); return }
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 5 * 4096, alignment: 4096)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    guard var tables = X64UserTranslation(backing: backing, physical: 0x200000, paBits: 48)
    else { Issue.record("translation backing refused"); return }
    let virtual = UInt64(1) << 32
    let inserted = tables.insertCached(
      virtual: virtual, physical: 0x400000, write: true, execute: false,
      cachePolicy: .writeBack, encryption: encoding)
    #expect(inserted)
    #expect((tables.leaf(virtual) ?? 0) & (UInt64(1) << 47) != 0)
  }

  @Test func encryptedTableBackingPublishesCBitInRootAndTableEntries() {
    guard let encoding = X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 47, reduction: 1), hostAddressBits: 48)
    else { Issue.record("valid encryption geometry refused"); return }
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 5 * 4096, alignment: 4096)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    guard var tables = X64UserTranslation(
      backing: backing, physical: 0x200000, paBits: 48, tableEncryption: encoding)
    else { Issue.record("encrypted translation backing refused"); return }
    let bit = UInt64(1) << 47
    #expect(tables.physicalRoot & bit != 0)
    let virtual = UInt64(1) << 32
    let inserted = tables.insertCached(
      virtual: virtual, physical: 0x400000, write: true, execute: false,
      cachePolicy: .writeBack, encryption: encoding)
    #expect(inserted)
    #expect((tables.topLevelEntry(0) ?? 0) & bit != 0)
    #expect((tables.leaf(virtual) ?? 0) & bit != 0)
  }

  @Test func encryptedDirtyTrackedLeafKeepsAccessedPublication() {
    guard let encoding = X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 47, reduction: 1), hostAddressBits: 48)
    else { Issue.record("valid encryption geometry refused"); return }
    let leaf = x64UserDirtyTrackedPageCached(
      0x400000, paBits: 48, cachePolicy: .writeBack, encryption: encoding)
    #expect(leaf & (UInt64(1) << 47) != 0)
    #expect(leaf & X64TranslationEvidence.accessedBit != 0)
    #expect(x64UserDirtyTrackedPageCached(
      UInt64(1) << 47, paBits: 48, cachePolicy: .writeBack, encryption: encoding) == 0)
  }

  @Test func encryptedDirectMapUsesReducedWidthBeforeAnyStore() {
    guard let encoding = X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 39, reduction: 1), hostAddressBits: 40)
    else { Issue.record("valid encryption geometry refused"); return }
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    guard var kernel = X64KernelTranslation(
      backing: backing, physical: 0x100_0000, paBits: 40, tableEncryption: encoding)
    else { Issue.record("encrypted kernel translation backing refused"); return }
    let directBase = UInt64(0xffff_9000_0000_0000)
    let mega2 = UInt64(2) << 20
    let giga = UInt64(1) << 30
    let inserted = kernel.insertDirectMap(
      virtual: directBase + giga, physical: giga, byteCount: mega2, gigabytePages: false,
      encryption: encoding)
    #expect(inserted)
    let bit = UInt64(1) << 39
    #expect((kernel.largeLeaf(directBase + giga, level: .page2MiB) ?? 0) & bit != 0)
    #expect(kernel.physicalRoot & bit != 0)

    let crossingBase = (UInt64(1) << 39) - mega2
    let before = kernel.usedPages
    let crossing = kernel.insertDirectMap(
      virtual: directBase + crossingBase, physical: crossingBase, byteCount: 2 * mega2,
      gigabytePages: false, encryption: encoding)
    #expect(!crossing)
    #expect(kernel.usedPages == before)
  }

  @Test func encryptedShadowLeafKeepsControlFlowEncoding() {
    guard let encoding = X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 47, reduction: 1), hostAddressBits: 48)
    else { Issue.record("valid encryption geometry refused"); return }
    let user = x64UserShadowStackPage(0x400000, paBits: 48, encryption: encoding)
    let supervisor = x64SupervisorShadowStackPage(0x400000, paBits: 48, encryption: encoding)
    #expect(user & (UInt64(1) << 47) != 0)
    #expect(user & (1 << 2) != 0)
    #expect(user & (1 << 6) != 0)
    #expect(supervisor & (UInt64(1) << 47) != 0)
    #expect(supervisor & (1 << 2) == 0)
    #expect(supervisor & (1 << 6) != 0)
  }

  @Test func encryptedLeafEncodingCostIsFlatAtMachineScale() {
    guard let encoding = X64MemoryEncryptionEncoding(cpuid: cpuid(bit: 47, reduction: 1), hostAddressBits: 48)
    else { Issue.record("valid encryption geometry refused"); return }
    var checksum: UInt64 = 0
    var failed = false
    let start = Date()
    for index in UInt64(0)..<100_000 {
      let physical = ((index & 0xff) + 2) << 12
      let leaf = x64KernelPageCached(
        physical, paBits: 48, write: true, execute: false, cachePolicy: .writeBack,
        encryption: encoding)
      if leaf == 0 || leaf & (UInt64(1) << 47) == 0 { failed = true }
      checksum += leaf & 1
    }
    let elapsed = Date().timeIntervalSince(start)
    #expect(!failed)
    #expect(checksum == 100_000)
    #expect(elapsed < 1)
  }
}
