import TarwinBoot
import Testing

private func put64(_ memory: inout HostBytes, _ at: UInt64, _ value: UInt64) {
  for i in 0..<8 { memory.putByte(at + UInt64(i), value: UInt8((value >> UInt64(i * 8)) & 255)) }
}

private func identityMemory(largePage: Bool = false, wrongLargeBase: Bool = false) -> HostBytes {
  var memory = HostBytes(count: 0x10000)
  put64(&memory, 0x1000, 0x2000 | 3)
  put64(&memory, 0x2000, 0x3000 | 3)
  if largePage {
    put64(&memory, 0x3000, (wrongLargeBase ? 0x200000 : 0) | 0x83)
  } else {
    put64(&memory, 0x3000, 0x4000 | 3)
    for i in 0..<16 { put64(&memory, 0x4000 + UInt64(i * 8), UInt64(i * 0x1000) | 3) }
  }
  return memory
}

private func evidence(cr3: UInt64 = 0x1000, rdi: UInt64 = 0x8000) -> X64KernelEntryEvidence {
  X64KernelEntryEvidence(
    cr0: 1 | (1 << 31), cr3: cr3, cr4: 0, efer: (1 << 8) | (1 << 10), rflags: 2,
    rdi: rdi, tbibPhysical: 0x8000, codeSegmentIs64Bit: true)
}

@Test func x64KernelEntryStateRequiresExactControlsAndIdentityMap() {
  let memory = identityMemory()
  let extents = [0x5000..<UInt64(0x6200), 0x7001..<UInt64(0x7100)]
  extents.withUnsafeBufferPointer { ranges in
    #expect(x64KernelEntryStateValid(
      evidence: evidence(), loadedImageExtents: ranges, physicalMemory: memory))
    #expect(!x64KernelEntryStateValid(
      evidence: X64KernelEntryEvidence(
        cr0: 1, cr3: 0x1000, cr4: 0, efer: (1 << 8) | (1 << 10), rflags: 2,
        rdi: 0x8000, tbibPhysical: 0x8000, codeSegmentIs64Bit: true),
      loadedImageExtents: ranges, physicalMemory: memory))
    #expect(!x64KernelEntryStateValid(
      evidence: X64KernelEntryEvidence(
        cr0: 1 | (1 << 31), cr3: 0x1000, cr4: 0, efer: 1 << 8, rflags: 2,
        rdi: 0x8000, tbibPhysical: 0x8000, codeSegmentIs64Bit: true),
      loadedImageExtents: ranges, physicalMemory: memory))
    #expect(!x64KernelEntryStateValid(
      evidence: X64KernelEntryEvidence(
        cr0: 1 | (1 << 31), cr3: 0x1000, cr4: 0, efer: (1 << 8) | (1 << 10),
        rflags: 2 | (1 << 9), rdi: 0x8000, tbibPhysical: 0x8000,
        codeSegmentIs64Bit: true),
      loadedImageExtents: ranges, physicalMemory: memory))
    // CR4 bit 12 is FSGSBASE, not SMAP, and feature-enable state is outside
    // the §6.6 entry contract: a handoff with it already set remains valid.
    #expect(x64KernelEntryStateValid(
      evidence: X64KernelEntryEvidence(
        cr0: 1 | (1 << 31), cr3: 0x1000, cr4: 1 << 12, efer: (1 << 8) | (1 << 10),
        rflags: 2, rdi: 0x8000, tbibPhysical: 0x8000, codeSegmentIs64Bit: true),
      loadedImageExtents: ranges, physicalMemory: memory))
    #expect(!x64KernelEntryStateValid(
      evidence: X64KernelEntryEvidence(
        cr0: 1 | (1 << 31), cr3: 0x1000, cr4: 0, efer: (1 << 8) | (1 << 10), rflags: 2,
        rdi: 0x8000, tbibPhysical: 0x8000, codeSegmentIs64Bit: false),
      loadedImageExtents: ranges, physicalMemory: memory))
    #expect(!x64KernelEntryStateValid(
      evidence: evidence(rdi: 0x9000), loadedImageExtents: ranges, physicalMemory: memory))
  }
}

@Test func x64KernelEntryRejectsUnmappedAndNonidentityBytes() {
  var unmapped = identityMemory()
  put64(&unmapped, 0x4000 + 8 * 8, 0)
  var wrong = identityMemory()
  put64(&wrong, 0x4000 + 8 * 8, 0x9000 | 3)
  let extents = [0x5000..<UInt64(0x6200)]
  extents.withUnsafeBufferPointer { ranges in
    #expect(!x64KernelEntryStateValid(
      evidence: evidence(), loadedImageExtents: ranges, physicalMemory: unmapped))
    #expect(!x64KernelEntryStateValid(
      evidence: evidence(), loadedImageExtents: ranges, physicalMemory: wrong))
  }
}

@Test func x64KernelEntryAcceptsOnlyIdentityLargePages() {
  let good = identityMemory(largePage: true)
  let wrong = identityMemory(largePage: true, wrongLargeBase: true)
  let extents = [0x5000..<UInt64(0x6200)]
  extents.withUnsafeBufferPointer { ranges in
    #expect(x64KernelEntryStateValid(
      evidence: evidence(), loadedImageExtents: ranges, physicalMemory: good))
    #expect(!x64KernelEntryStateValid(
      evidence: evidence(), loadedImageExtents: ranges, physicalMemory: wrong))
  }
}
