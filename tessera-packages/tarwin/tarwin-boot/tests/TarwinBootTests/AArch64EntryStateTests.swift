import TarwinBoot
import Testing

private func armEvidence(
  currentEL: UInt64 = 8, sctlr: UInt64 = 0, daif: UInt64 = 0xc0, x0: UInt64 = 0x8000
) -> AArch64KernelEntryEvidence {
  AArch64KernelEntryEvidence(
    currentEL: currentEL, sctlrEL2: sctlr, daif: daif, x0: x0, tbibPhysical: 0x8000)
}

@Test func aarch64KernelEntryRequiresExactStateAndCompleteCacheEvidence() {
  let extents = [0x5000..<UInt64(0x6200), 0x7001..<UInt64(0x7100)]
  extents.withUnsafeBufferPointer { ranges in
    var cleaned: [Range<UInt64>] = []
    #expect(aarch64KernelEntryStateValid(
      evidence: armEvidence(), loadedImageExtents: ranges,
      cacheCleanToPointOfCoherency: { extent in
        cleaned.append(extent)
        return true
      }))
    #expect(cleaned == extents)
    #expect(!aarch64KernelEntryStateValid(
      evidence: armEvidence(), loadedImageExtents: ranges,
      cacheCleanToPointOfCoherency: { _ in false }))
    #expect(!aarch64KernelEntryStateValid(
      evidence: armEvidence(currentEL: 4), loadedImageExtents: ranges,
      cacheCleanToPointOfCoherency: { _ in true }))
    #expect(!aarch64KernelEntryStateValid(
      evidence: armEvidence(sctlr: 1), loadedImageExtents: ranges,
      cacheCleanToPointOfCoherency: { _ in true }))
    #expect(!aarch64KernelEntryStateValid(
      evidence: armEvidence(daif: 0x40), loadedImageExtents: ranges,
      cacheCleanToPointOfCoherency: { _ in true }))
    #expect(!aarch64KernelEntryStateValid(
      evidence: armEvidence(x0: 0x9000), loadedImageExtents: ranges,
      cacheCleanToPointOfCoherency: { _ in true }))
  }
}

@Test func aarch64KernelEntryRejectsMissingOrEmptyCacheExtents() {
  let empty = UnsafeBufferPointer<Range<UInt64>>(start: nil, count: 0)
  #expect(!aarch64KernelEntryStateValid(
    evidence: armEvidence(), loadedImageExtents: empty,
    cacheCleanToPointOfCoherency: { _ in true }))
  let extents = [0x5000..<UInt64(0x5000)]
  extents.withUnsafeBufferPointer { ranges in
    #expect(!aarch64KernelEntryStateValid(
      evidence: armEvidence(), loadedImageExtents: ranges,
      cacheCleanToPointOfCoherency: { _ in true }))
  }
}
