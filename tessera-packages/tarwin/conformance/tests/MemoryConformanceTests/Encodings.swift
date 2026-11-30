import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinMM
import Testing

// Spec-exact conformance pins for the memory/arch primitive surface
// (MM-013 through MM-055). These tests pin hardware encodings and
// cross-cutting behavioral invariants; changing any pinned value is a
// spec-visible change requiring a decision record.

@Test func cacheAttributeEncodingsAreSpecExact() {
  // MM-050: MAIR byte order is index-major little-endian; normal WB 0xff in
  // byte 0, device-nGnRE 0x04 in byte 1 (device memory per the MMIO rule),
  // normal-NC 0x44 in bytes 2 and 3. Write-combining has no architected arm64
  // memory type: normal non-cacheable is the weakest normal type, so
  // write-combining (index 2) and uncached (index 3) share the type but keep
  // separate indices so exact leaf comparison still sees the policy change.
  #expect(armCacheMair == 0x0000_0000_4444_04ff)
  #expect(armCacheAttrIndex(.writeBack) == 0)
  #expect(armCacheAttrIndex(.device) == 1)
  #expect(armCacheAttrIndex(.writeCombining) == 2)
  #expect(armCacheAttrIndex(.uncached) == 3)
  // MAIR index 4 is the architected tagged write-back type 0xf0, programmed
  // only once machine-wide FEAT_MTE2 is proved; the untagged MAIR never
  // carries it.
  #expect(armTaggedCacheMair == 0x0000_00f0_4444_04ff)
  #expect(armTaggedMemoryAttrIndex == 4)
  #expect(armCacheMair & 0xf0_0000_0000 == 0)
  // MM-050 x64: PAT entry 0 WB (reset), 6 reprogrammed WC, 3 UC reset.
  #expect(x64CachePat == 0x0001_0506_0007_0406)
  #expect(x64CacheLeafBits(.writeBack) == 0)
  #expect(x64CacheLeafBits(.writeCombining) == (1 << 7) | (1 << 4))
  // rv64 PBMT raw values: PMA=0, NC=1 (write-combining and uncached share
  // NC), IO=2 for device; the leaf carries value<<61 in bits [62:61].
  #expect(rvCachePbmt(.writeBack) == 0)
  #expect(rvCachePbmt(.writeCombining) == 1)
  #expect(rvCachePbmt(.uncached) == 1)
  #expect(rvCachePbmt(.device) == 2)
  let rvDev = rvUserPageCached(0x40000, write: true, execute: false, cachePolicy: .device)
  #expect(rvDev & (UInt64(3) << 61) == UInt64(2) << 61)
  let rvNc = rvUserPageCached(0x40000, write: true, execute: false, cachePolicy: .writeCombining)
  #expect(rvNc & (UInt64(3) << 61) == UInt64(1) << 61)
}

@Test func writeBackIsTheZeroEncodingEverywhere() {
  // Cross-cutting invariant: existing exact-leaf comparisons stay valid
  // because WB contributes no attribute bits on any ISA.
  let pa: UInt64 = 0x40000
  let armWb = armUserPageCached(pa, write: true, execute: false, lpa2: false, cachePolicy: .writeBack)
  let armPlain = armUserPage(pa, write: true, execute: false, lpa2: false)
  #expect(armWb == armPlain)
  let x64Wb = x64UserPageCached(pa, paBits: 48, write: true, execute: false, cachePolicy: .writeBack)
  let x64Plain = x64UserPage(pa, paBits: 48, write: true, execute: false)
  #expect(x64Wb == x64Plain)
  let rvWb = rvUserPageCached(pa, write: true, execute: false, cachePolicy: .writeBack)
  let rvPlain = rvUserPage(pa, write: true, execute: false)
  #expect(rvWb == rvPlain)
  #expect(armWb != 0 && x64Wb != 0 && rvWb != 0)
}

@Test func cacheMatchPredicatesAreEncodingExact() {
  // MM-051: predicates compare leaf encodings, not decoded memory types.
  let pa: UInt64 = 0x40000
  let x64Wc = x64UserPageCached(pa, paBits: 48, write: true, execute: false, cachePolicy: .writeCombining)
  #expect(x64Wc != 0)
  #expect(x64UserLeafMatchesCachePolicy(x64Wc, cachePolicy: .writeCombining))
  #expect(!x64UserLeafMatchesCachePolicy(x64Wc, cachePolicy: .writeBack))
  let armWc = armUserPageCached(pa, write: true, execute: false, lpa2: false, cachePolicy: .writeCombining)
  #expect(armUserLeafMatchesCachePolicy(armWc, cachePolicy: .writeCombining))
  #expect(!armUserLeafMatchesCachePolicy(armWc, cachePolicy: .uncached))
  let rvWc = rvUserPageCached(pa, write: true, execute: false, cachePolicy: .writeCombining)
  #expect(rvUserLeafMatchesCachePolicy(rvWc, cachePolicy: .writeCombining))
  #expect(!rvUserLeafMatchesCachePolicy(rvWc, cachePolicy: .writeBack))
}

@Test func stageOneInvalidationOperandsAreSpecExact() {
  // MM-052 aarch64: ASID in [63:48], VA[55:12] in [43:0].
  guard let vae1 = armTlbiOperand(.vae1is, va: 0x0000_4000_0000, asid: 0x123) else {
    Issue.record("vae1")
    return
  }
  #expect(vae1 == (UInt64(0x123) << 48) | (0x0000_4000_0000 >> 12))
  #expect(armTlbiOperand(.vmalle1is, va: 0, asid: 0) == 0)
  #expect(armTlbiOperand(.vae1is, va: 0x1001, asid: 0) == nil)
  // x64: INVLPG requires canonical form.
  #expect(x64InvlpgCanonical(0x0000_7fff_ffff_f000, la57: false) == 0x0000_7fff_ffff_f000)
  #expect(x64InvlpgCanonical(0x0000_8000_0000_0000, la57: false) == nil)
  #expect(x64InvlpgCanonical(0x0000_8000_0000_0000, la57: true) == 0x0000_8000_0000_0000)
  // rv64: page-aligned VA and zero-zero broadcast.
  #expect(rvSfenceVmaOperands(va: 0, asid: 0) != nil)
  #expect(rvSfenceVmaOperands(va: 0x1001, asid: 0) == nil)
}

@Test func stageTwoInvalidationOperandsAreSpecExact() {
  // MM-053 aarch64: IPA[55:12] in [43:0], 36-bit IPA cap, 16K granule alignment.
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: 0x4000) == 4)
  #expect(armStage2TlbiOperand(.vmalls12e1is, ipa: 0) == 0)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: 0x2000) == nil)
  #expect(armStage2TlbiOperand(.ipas2e1is, ipa: UInt64(1) << 36) == nil)
  // MM-053 x64: INVEPT single-context requires the four-level WB EPTP form.
  let allCtx = x64InveptDescriptor(.allContexts, eptp: 0)
  #expect(allCtx?.low == 0 && allCtx?.high == 0)
  #expect(x64InveptDescriptor(.singleContext, eptp: 0) == nil)
  guard let ept = x64InveptDescriptor(.singleContext, eptp: 0x1000 | 6 | (3 << 3)) else {
    Issue.record("invept")
    return
  }
  #expect(ept.low == 0x1000 | 6 | (3 << 3) && ept.high == 0)
  // MM-053 rv64: HFENCE zero-zero broadcast; page-aligned validation.
  #expect(rvHfenceGvmaOperands(gpa: 0, vmid: 0) != nil)
  #expect(rvHfenceGvmaOperands(gpa: 0x1001, vmid: 0) == nil)
}

@Test func vtdSurfaceIsSpecExact() {
  // MM-054: leaf = physical | permissions, read bit 0 write bit 1 only.
  #expect(VtdTranslation.leaf(physical: 0x40000, permissions: 3) == 0x40003)
  #expect(VtdTranslation.leaf(physical: 0x40000, permissions: 2) == 0x40002)
  #expect(VtdTranslation.leaf(physical: 0x40000, permissions: 0) == 0)
  #expect(VtdTranslation.leaf(physical: 0x40000, permissions: 4) == 0)
  // MM-055: IOTLB operand pairs, IVA before IOTLB for PSI.
  guard let psi = x64IotlbInvalidation(
    granularity: .pageSelective, domain: 7, maxDomain: 255, iova: 0x2000_0000, addressMask: 0)
  else {
    Issue.record("psi")
    return
  }
  #expect(psi.iva == 0x2000_0000)
  #expect(psi.iotlb == (UInt64(1) << 63) | (UInt64(3) << 60) | (3 << 48) | (UInt64(7) << 32))
  #expect(
    x64IotlbInvalidation(granularity: .global, domain: 0, maxDomain: 255, iova: 0, addressMask: 0)
      != nil)
  #expect(
    x64IotlbInvalidation(granularity: .pageSelective, domain: 7, maxDomain: 255, iova: 0x1001,
      addressMask: 0) == nil)
}

@Test func misalignedLeafReadBackIsRejectedOnEveryBuilder() {
  // MM-054 retroactive invariant: a misaligned lookup is never a translation
  // query on any builder.
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { storage.deallocate() }
  guard var vt = VtdTranslation(backing: storage, physical: 0x100000, apertureLimit: UInt64(1) << 39)
  else {
    Issue.record("vtd init")
    return
  }
  let inserted = vt.insert(iova: 0x4000_0000, physical: 0x40000, permissions: 3)
  let alignedLeaf = vt.leaf(0x4000_0000)
  let misalignedLeaf = vt.leaf(0x4000_0001)
  #expect(inserted)
  #expect(alignedLeaf == 0x40003)
  #expect(misalignedLeaf == nil)
}

@Test func staleLeafInvalidationIsGenerationDrivenAndSelective() {
  // MM-051/MM-052 composition invariant: nil while the generation is
  // unchanged OR the leaf encoding still matches the live policy; the
  // narrowest single-page operand only when generation changed AND the
  // encoding mismatches.
  let pa: UInt64 = 0x40000
  let va: UInt64 = 0x0000_6000_0000
  let wcLeaf = x64UserPageCached(pa, paBits: 48, write: true, execute: false, cachePolicy: .writeCombining)
  #expect(wcLeaf != 0)
  let unchanged = x64StaleLeafInvalidation(
    leaf: wcLeaf, va: va, la57: false, cachePolicy: .writeBack,
    publishedGeneration: 5, currentGeneration: 5)
  #expect(unchanged == nil)
  let stillMatching = x64StaleLeafInvalidation(
    leaf: wcLeaf, va: va, la57: false, cachePolicy: .writeCombining,
    publishedGeneration: 5, currentGeneration: 6)
  #expect(stillMatching == nil)
  let stale = x64StaleLeafInvalidation(
    leaf: wcLeaf, va: va, la57: false, cachePolicy: .writeBack,
    publishedGeneration: 5, currentGeneration: 6)
  #expect(stale == x64InvlpgCanonical(va, la57: false))
  #expect(stale != nil)
  // aarch64/rv64 same invariant.
  let armWc = armUserPageCached(pa, write: true, execute: false, lpa2: false, cachePolicy: .writeCombining)
  let armStale = armStaleLeafInvalidation(
    leaf: armWc, va: va, asid: 1, cachePolicy: .writeBack,
    publishedGeneration: 1, currentGeneration: 2)
  #expect(armStale != nil)
  let armUnchanged = armStaleLeafInvalidation(
    leaf: armWc, va: va, asid: 1, cachePolicy: .writeBack,
    publishedGeneration: 1, currentGeneration: 1)
  #expect(armUnchanged == nil)
  let rvWc = rvUserPageCached(pa, write: true, execute: false, cachePolicy: .writeCombining)
  let rvStale = rvStaleLeafInvalidation(
    leaf: rvWc, va: va, asid: 1, cachePolicy: .writeBack,
    publishedGeneration: 1, currentGeneration: 2)
  #expect(rvStale != nil)
}

@Test func invpcidOperandsAreSpecExact() {
  // MM-052 x64: PCID is 12 bits in the low qword, linear address high.
  guard let desc = x64InvpcidDescriptor(.individualAddress, pcid: 0xabc, va: 0x4000_0000, la57: false)
  else {
    Issue.record("invpcid")
    return
  }
  #expect(desc.0 == 0xabc && desc.1 == 0x4000_0000)
  #expect(x64InvpcidDescriptor(.individualAddress, pcid: 0x1000, va: 0x4000_0000, la57: false) == nil)
}
