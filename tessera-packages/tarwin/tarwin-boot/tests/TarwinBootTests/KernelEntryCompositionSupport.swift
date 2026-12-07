import TarwinBoot
import Testing

func putKernelEntryTest64(_ memory: inout HostBytes, _ at: UInt64, _ value: UInt64) {
  for index in 0..<8 {
    memory.putByte(at + UInt64(index), value: UInt8((value >> UInt64(index * 8)) & 255))
  }
}

/// Four-level identity-map memory for composition entry tests. The first
/// 128 pages cover the fixture's boot block at 0x10000 and measured kernel
/// page at 0x40000; the tables themselves live in low memory exactly as a
/// loader-constructed entry root can.
func kernelEntryCompositionIdentityMemory() -> HostBytes {
  var memory = HostBytes(count: 0x80000)
  putKernelEntryTest64(&memory, 0x1000, 0x2000 | 3)
  putKernelEntryTest64(&memory, 0x2000, 0x3000 | 3)
  putKernelEntryTest64(&memory, 0x3000, 0x4000 | 3)
  for index in 0..<128 {
    putKernelEntryTest64(
      &memory, 0x4000 + UInt64(index * 8), UInt64(index * 0x1000) | 3)
  }
  return memory
}

func kernelEntryCompositionX64Evidence(
  tbibPhysical: UInt64, rdi: UInt64? = nil, cr4: UInt64 = 0
) -> X64KernelEntryEvidence {
  X64KernelEntryEvidence(
    cr0: 1 | (UInt64(1) << 31), cr3: 0x1000, cr4: cr4,
    efer: (UInt64(1) << 8) | (UInt64(1) << 10), rflags: 2,
    rdi: rdi ?? tbibPhysical, tbibPhysical: tbibPhysical,
    codeSegmentIs64Bit: true)
}

func admitKernelEntryCompositionX64(
  _ composition: inout EarlyBootComposition, tbibPhysical: UInt64,
  cr4: UInt64 = 0
) -> EarlyBootCompositionFailure? {
  let memory = kernelEntryCompositionIdentityMemory()
  let extents = [UInt64(0x40000)..<UInt64(0x41000)]
  return extents.withUnsafeBufferPointer { ranges in
    if case .failure(let failure) = composition.admitX64KernelEntry(
      evidence: kernelEntryCompositionX64Evidence(tbibPhysical: tbibPhysical, cr4: cr4),
      loadedImageExtents: ranges, physicalMemory: memory)
    { return failure }
    return nil
  }
}

@Test func checkedAArch64KernelEntryNamesExactArchitecturalFailure() {
  let extents = [UInt64(0x40000)..<UInt64(0x41000)]
  extents.withUnsafeBufferPointer { ranges in
    let evidence = AArch64KernelEntryEvidence(
      currentEL: 4, sctlrEL2: 0, daif: 0xc0, x0: 0x10000, tbibPhysical: 0x10000)
    let wrongLevel = checkAArch64KernelEntryState(
      evidence: evidence, loadedImageExtents: ranges,
      cacheCleanToPointOfCoherency: { _ in true })
    var wrongLevelRefused = false
    if case .failure(.wrongExceptionLevel(currentEL: 4)) = wrongLevel { wrongLevelRefused = true }
    #expect(wrongLevelRefused)
    let missingCache = AArch64KernelEntryEvidence(
      currentEL: 8, sctlrEL2: 0, daif: 0xc0, x0: 0x10000, tbibPhysical: 0x10000)
    let missingCacheResult = checkAArch64KernelEntryState(
      evidence: missingCache, loadedImageExtents: ranges,
      cacheCleanToPointOfCoherency: { _ in false })
    var cacheRefused = false
    if case .failure(.cacheMaintenanceMissing(index: 0)) = missingCacheResult { cacheRefused = true }
    #expect(cacheRefused)
  }
}

@Test func checkedX64KernelEntryAcceptsFeatureControlBitsOutsideTheEntryContract() {
  let memory = kernelEntryCompositionIdentityMemory()
  let extents = [UInt64(0x40000)..<UInt64(0x41000)]
  extents.withUnsafeBufferPointer { ranges in
    // CR4 bit 12 is FSGSBASE and bit 21 is SMAP. Neither is part of the
    // firmware-to-kernel entry state: the kernel entry path owns supervisor
    // feature enabling after handoff.
    let featureBits = (UInt64(1) << 12) | (UInt64(1) << 21)
    let accepted = checkX64KernelEntryState(
      evidence: kernelEntryCompositionX64Evidence(tbibPhysical: 0x10000, cr4: featureBits),
      loadedImageExtents: ranges, physicalMemory: memory)
    var featureBitsAccepted = false
    if case .success = accepted { featureBitsAccepted = true }
    #expect(featureBitsAccepted)
    let interrupts = checkX64KernelEntryState(
      evidence: X64KernelEntryEvidence(
        cr0: 1 | (UInt64(1) << 31), cr3: 0x1000, cr4: 0,
        efer: (UInt64(1) << 8) | (UInt64(1) << 10), rflags: 2 | (UInt64(1) << 9),
        rdi: 0x10000, tbibPhysical: 0x10000, codeSegmentIs64Bit: true),
      loadedImageExtents: ranges, physicalMemory: memory)
    var interruptsRefused = false
    if case .failure(.interruptsEnabled(rflags: 2 | (UInt64(1) << 9))) = interrupts {
      interruptsRefused = true
    }
    #expect(interruptsRefused)
  }
}

@Test func checkedRV64KernelEntryNamesExactArchitecturalFailure() {
  let evidence = RV64KernelEntryEvidence(
    privilege: .supervisor, satp: 1, sstatus: 0, a0: 3, a1: 0x10000,
    bootHartID: 3, tbibPhysical: 0x10000)
  let result = checkRV64KernelEntryState(evidence)
  var translationRefused = false
  if case .failure(.translationNotBare(satp: 1)) = result { translationRefused = true }
  #expect(translationRefused)
}
