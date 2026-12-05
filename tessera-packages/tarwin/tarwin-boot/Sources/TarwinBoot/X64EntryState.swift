import KCore

/// Live x64 control evidence at the kernel-entry instruction. The boot path
/// supplies these values atomically at handoff; cached or later reads are not
/// entry evidence. `codeSegmentIs64Bit` proves the active code segment selects
/// 64-bit mode, which control-register values alone cannot prove.
public struct X64KernelEntryEvidence {
  /// Raw `CR0`; bit 0 (protected mode) and bit 31 (paging) must be set.
  public let cr0: UInt64
  /// Raw `CR3` root page-table physical address the entry page walker starts
  /// from; only the low 52-bit physical mask participates.
  public let cr3: UInt64
  /// Raw `CR4`; bit 12 (SMAP) must be clear at handoff.
  public let cr4: UInt64
  /// Raw `IA32_EFER`; bits 8 (LME) and 10 (LMA) must both be set.
  public let efer: UInt64
  /// Raw `RFLAGS`; bit 9 (interrupt enable) must be clear at entry.
  public let rflags: UInt64
  /// Register `rdi` at the entry instruction; must equal `tbibPhysical`.
  public let rdi: UInt64
  /// Physical base address of the Tarwin boot information block the boot
  /// path claims to have handed over; must be page-aligned.
  public let tbibPhysical: UInt64
  /// Independent evidence that the active code segment selects 64-bit mode;
  /// control-register values alone cannot prove the segment's L bit.
  public let codeSegmentIs64Bit: Bool

  /// Capture one atomic entry-state sample. The caller supplies raw register
  /// values; validation of every invariant is `x64KernelEntryStateValid`.
  public init(
    cr0: UInt64, cr3: UInt64, cr4: UInt64, efer: UInt64, rflags: UInt64, rdi: UInt64,
    tbibPhysical: UInt64, codeSegmentIs64Bit: Bool
  ) {
    self.cr0 = cr0
    self.cr3 = cr3
    self.cr4 = cr4
    self.efer = efer
    self.rflags = rflags
    self.rdi = rdi
    self.tbibPhysical = tbibPhysical
    self.codeSegmentIs64Bit = codeSegmentIs64Bit
  }
}

private let x64PhysicalMask = UInt64(0x000f_ffff_ffff_f000)

private func x64TableEntry<S: ByteSource>(_ memory: S, table: UInt64, index: UInt64) -> UInt64? {
  let count = memory.byteCount()
  guard table & 4095 == 0, count >= 4096, table <= count - 4096, index < 512 else { return nil }
  return little(memory, at: table + index * 8, bytes: 8)
}

private func x64IdentityMapped<S: ByteSource>(_ memory: S, cr3: UInt64, address: UInt64) -> Bool {
  guard address < UInt64(1) << 48 else { return false }
  let root = cr3 & x64PhysicalMask
  guard let pml4e = x64TableEntry(memory, table: root, index: (address >> 39) & 511),
    pml4e & 1 != 0,
    let pdpte = x64TableEntry(
      memory, table: pml4e & x64PhysicalMask, index: (address >> 30) & 511),
    pdpte & 1 != 0
  else { return false }
  if pdpte & 0x80 != 0 {
    let physical = pdpte & x64PhysicalMask
    return physical & ((UInt64(1) << 30) - 1) == 0
      && physical == address & ~((UInt64(1) << 30) - 1)
  }
  guard let pde = x64TableEntry(
    memory, table: pdpte & x64PhysicalMask, index: (address >> 21) & 511), pde & 1 != 0
  else { return false }
  if pde & 0x80 != 0 {
    let physical = pde & x64PhysicalMask
    return physical & ((UInt64(1) << 21) - 1) == 0
      && physical == address & ~((UInt64(1) << 21) - 1)
  }
  guard let pte = x64TableEntry(
    memory, table: pde & x64PhysicalMask, index: (address >> 12) & 511), pte & 1 != 0
  else { return false }
  let physical = pte & x64PhysicalMask
  return physical == address & ~UInt64(4095)
}

private func x64ExtentIdentityMapped<S: ByteSource>(
  _ memory: S, cr3: UInt64, extent: Range<UInt64>
) -> Bool {
  guard !extent.isEmpty, extent.upperBound <= memory.byteCount(), extent.upperBound <= UInt64(1) << 48
  else { return false }
  var page = extent.lowerBound & ~UInt64(4095)
  let last = (extent.upperBound - 1) & ~UInt64(4095)
  while true {
    guard x64IdentityMapped(memory, cr3: cr3, address: page) else { return false }
    if page == last { return true }
    guard page <= UInt64.max - 4096 else { return false }
    page += 4096
  }
}

/// Validate the x64 §6.6 kernel-entry state. Tarwin's boot implementation
/// chooses four-level paging; the walker accepts 4 KiB, 2 MiB and 1 GiB leaves
/// and requires every byte of every caller-established loaded-image extent and
/// the TBIB page to be identity mapped. The extents themselves are external
/// evidence of what was loaded; page-table bytes never establish that fact.
public func x64KernelEntryStateValid<S: ByteSource>(
  evidence: X64KernelEntryEvidence, loadedImageExtents: UnsafeBufferPointer<Range<UInt64>>,
  physicalMemory memory: S
) -> Bool {
  guard evidence.codeSegmentIs64Bit,
    evidence.cr0 & 1 != 0, evidence.cr0 & (UInt64(1) << 31) != 0,
    evidence.efer & (UInt64(1) << 8) != 0, evidence.efer & (UInt64(1) << 10) != 0,
    evidence.cr4 & (UInt64(1) << 12) == 0,
    evidence.rflags & (UInt64(1) << 9) == 0,
    evidence.tbibPhysical & 4095 == 0,
    evidence.tbibPhysical <= UInt64.max - 4096,
    evidence.rdi == evidence.tbibPhysical,
    !loadedImageExtents.isEmpty
  else { return false }
  for index in loadedImageExtents.indices {
    guard x64ExtentIdentityMapped(
      memory, cr3: evidence.cr3, extent: loadedImageExtents[index])
    else { return false }
  }
  return x64ExtentIdentityMapped(
    memory, cr3: evidence.cr3,
    extent: evidence.tbibPhysical..<(evidence.tbibPhysical + 4096))
}
