// The per-ISA part of the probe: turning translation on in the old kernel,
// running and parking the second processor, and reading the state the new
// kernel was entered in. The primitives are in `<isa>/Boot.S`.

import KCore
import TarwinBoot
import TarwinUpdate

func busyWait(nanoseconds wait: UInt64) {
  let start = nanoseconds()
  while nanoseconds() &- start < wait {}
}

#if arch(arm64)
  @_extern(c, "probe_smc") func probe_smc(_ f: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64
  @_extern(c, "probe_mmu_on") func probe_mmu_on(_ table: UInt64)
  @_extern(c, "probe_ticks_hz") func probe_ticks_hz() -> UInt64
  @_extern(c, "probe_table") func probe_table() -> UInt64
  @_extern(c, "probe_secondary_entry") func probe_secondary_entry() -> UInt64
  @_extern(c, "probe_mask") func probe_mask() -> UInt64
  @_extern(c, "probe_unmask") func probe_unmask(_ state: UInt64)
  @_extern(c, "tarwin_soft_reboot_clean") func tarwin_soft_reboot_clean(_ start: UInt64, _ end: UInt64)

  /// The firmware table the old kernel was booted with: QEMU puts the
  /// device tree at the start of RAM for a bare image.
  func firmwareTable() -> (rsdp: UInt64, deviceTree: UInt64) { (0, ramBase) }

  /// EL2 stage-one translation with the data cache on: 1 GiB blocks mapping
  /// devices and RAM at their own addresses.
  func enterOldKernelState() {
    setState(.clockHz, probe_ticks_hz())
    let table = memory(probe_table(), 4096)
    for i in 0..<4096 { table[i] = 0 }
    // Devices: block, attribute 1, AP[1] (RES1 at EL2), accessed, never executable.
    table.storeBytes(of: UInt64(0x0040_0000_0000_0445), toByteOffset: 0, as: UInt64.self)
    // RAM: block, attribute 0, inner shareable, accessed.
    table.storeBytes(of: UInt64(0x4000_0000 | 0x741), toByteOffset: 8, as: UInt64.self)
    probe_mmu_on(probe_table())
  }

  func cleanForOtherProcessors(_ address: UInt64, _ count: UInt64) {
    tarwin_soft_reboot_clean(address, address + count)
  }

  func startSecondary() -> Bool {
    setState(.secondary, 1)
    // Also for a processor started again after it was parked.
    setState(.parkRequest, 0)
    setState(.secondaryAlive, 0)
    cleanForOtherProcessors(stateAddress, 4096)
    guard probe_smc(0xc400_0003, 1, probe_secondary_entry(), stateAddress) == 0 else { return false }
    let start = nanoseconds()
    while state(.secondaryAlive) == 0 {
      if nanoseconds() &- start > 2_000_000_000 { return false }
    }
    return probe_smc(0xc400_0004, 1, 0, 0) == 0
  }

  func parkSecondary() -> Bool {
    setState(.parkRequest, 1)
    cleanForOtherProcessors(stateAddress, 4096)
    let start = nanoseconds()
    while probe_smc(0xc400_0004, 1, 0, 0) != 1 {
      if nanoseconds() &- start > 1_000_000_000 { return false }
    }
    return true
  }

  /// Whether every processor but this one is off through PSCI.
  func secondaryHeld() -> Bool { probe_smc(0xc400_0004, state(.secondary), 0, 0) == 1 }
  func secondaryRunning() -> Bool { probe_smc(0xc400_0004, state(.secondary), 0, 0) == 0 }
  func maskInterruptsSavingState() -> UInt64 { probe_mask() }
  func restoreInterrupts(_ state: UInt64) { probe_unmask(state) }
  func translationPages() -> UInt64 { 0 }
  func gigabytePages() -> Bool { false }

  func entryStateValid(block: UInt64, images: UnsafeBufferPointer<Range<UInt64>>,
    readsBack: (Range<UInt64>) -> Bool
  ) -> Bool {
    // In addition to the architectural entry state, the security state and
    // integer-register hygiene the old kernel owned must be neutral. x16 is
    // excluded as the trampoline's indispensable branch register; every other
    // non-argument register is sampled.
    var residue = InlineArray<32, UInt64>(repeating: 0)
    residue[0] = probe_evidence(20)  // sp
    for index in 0..<29 { residue[index + 1] = probe_evidence(UInt64(21 + index)) }
    return aarch64KernelEntryStateValid(
      evidence: AArch64KernelEntryEvidence(
        currentEL: probe_evidence(0), sctlrEL2: probe_evidence(1), daif: probe_evidence(2),
        x0: probe_evidence(3), tbibPhysical: block),
      loadedImageExtents: images, cacheCleanToPointOfCoherency: readsBack)
      && SoftRebootTrampolineEntryControl.aarch64Neutral(
        sctlrEL2: probe_evidence(1), pan: probe_evidence(7), tco: probe_evidence(19),
        gcscrEL2: probe_evidence(5), gcscre0EL1: probe_evidence(6))
      && SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral(residue)
      && SoftRebootTrampolineEntryControl.aarch64HostControlNeutral(
        hcrEL2: probe_evidence(50), cptrEL2: probe_evidence(51), cpacrEL1: probe_evidence(52))
      && SoftRebootTrampolineEntryControl.aarch64PACKeyBankNeutral(
        apiaLow: probe_evidence(8), apiaHigh: probe_evidence(9),
        apibLow: probe_evidence(10), apibHigh: probe_evidence(11),
        apdaLow: probe_evidence(12), apdaHigh: probe_evidence(13),
        apdbLow: probe_evidence(14), apdbHigh: probe_evidence(15),
        apgaLow: probe_evidence(16), apgaHigh: probe_evidence(17))
  }
  func entryBlock() -> UInt64 { probe_evidence(3) }

#elseif arch(x86_64)
  @_extern(c, "probe_in32") func probe_in32(_ port: UInt64) -> UInt64
  @_extern(c, "probe_read32") func probe_read32(_ address: UInt64) -> UInt64
  @_extern(c, "probe_write32") func probe_write32(_ address: UInt64, _ value: UInt64)
  @_extern(c, "probe_gigabyte_pages") func probe_gigabyte_pages() -> UInt64
  @_extern(c, "probe_ap_stub") func probe_ap_stub() -> UInt64
  @_extern(c, "probe_ap_stub_end") func probe_ap_stub_end() -> UInt64
  @_extern(c, "probe_mask") func probe_mask() -> UInt64
  @_extern(c, "probe_unmask") func probe_unmask(_ state: UInt64)

  /// PVH hands over a start-info structure whose sixth quadword is the RSDP.
  func firmwareTable() -> (rsdp: UInt64, deviceTree: UInt64) {
    let info = probe_evidence(0)
    let rsdp = memory(info, 48).loadUnaligned(fromByteOffset: 40, as: UInt64.self)
    return (rsdp == 0 ? 0xe_0000 : rsdp, 0)
  }

  /// Long mode with paging is already what the boot code established. The
  /// time-stamp counter is calibrated against the ACPI timer (3,579,545 Hz,
  /// 24 bits wide at port 0x608 on this machine).
  func enterOldKernelState() {
    let first = probe_in32(0x608) & 0xff_ffff
    let start = probe_ticks()
    while (probe_in32(0x608) &- first) & 0xff_ffff < 35_795 {}
    setState(.clockHz, (probe_ticks() &- start) * 100)
  }

  var counterAddress: UInt64 { 0x9000 }
  func counter() -> UInt64 { probe_read32(counterAddress) }
  /// Whether the stub counts within `window`. A host under load may not
  /// schedule the emulated processor for a while, so a running processor
  /// is given a generous window and a held one is watched for as long.
  func counterAdvances(within window: UInt64 = 500_000_000) -> Bool {
    let before = counter()
    let start = nanoseconds()
    while nanoseconds() &- start < window {
      if counter() != before { return true }
    }
    return false
  }

  /// INIT, then two start-up messages naming the page the stub was copied
  /// to. INIT is an assert of a level-triggered interrupt (`0xc500` in the
  /// interrupt command register); writing it as edge-triggered leaves whether
  /// the application processor resets at all to the emulator. The stub counts
  /// in real mode for as long as it runs.
  func startSecondary() -> Bool {
    setState(.secondary, 1)
    let stub = memory(probe_ap_stub(), Int(probe_ap_stub_end() - probe_ap_stub()))
    let low = memory(0x8000, stub.count)
    for i in 0..<stub.count { low[i] = stub[i] }
    probe_write32(counterAddress, 0)
    let apic: UInt64 = 0xfee0_0000
    probe_write32(apic + 0x310, 1 << 24)
    probe_write32(apic + 0x300, 0xc500)
    busyWait(nanoseconds: 10_000_000)
    for _ in 0..<2 {
      probe_write32(apic + 0x310, 1 << 24)
      probe_write32(apic + 0x300, 0x4608)
      busyWait(nanoseconds: 1_000_000)
    }
    return counterAdvances()
  }

  /// INIT returns an application processor to wait-for-SIPI. The reset is
  /// acted on when the emulated processor runs, which a loaded host may not
  /// schedule at once; a processor that does not count for the quiet window
  /// within a second is held.
  func parkSecondary() -> Bool {
    let apic: UInt64 = 0xfee0_0000
    probe_write32(apic + 0x310, 1 << 24)
    probe_write32(apic + 0x300, 0xc500)
    let start = nanoseconds()
    while nanoseconds() &- start < 1_000_000_000 {
      if !counterAdvances(within: 50_000_000) { return true }
    }
    return false
  }

  func secondaryHeld() -> Bool { !counterAdvances(within: 50_000_000) }
  func secondaryRunning() -> Bool { counterAdvances() }
  func maskInterruptsSavingState() -> UInt64 { probe_mask() }
  func restoreInterrupts(_ state: UInt64) { probe_unmask(state) }
  func gigabytePages() -> Bool { probe_gigabyte_pages() != 0 }
  func translationPages() -> UInt64 {
    x64IdentityRootPages(limit: 1 << 32, gigabytePages: gigabytePages()) ?? 0
  }
  func cleanForOtherProcessors(_ address: UInt64, _ count: UInt64) {}

  /// Physical memory as the processor's translation of it is identity.
  struct PhysicalMemory: ByteSource {
    func byteCount() -> UInt64 { 1 << 32 }
    func byteAt(_ offset: UInt64) -> UInt8 {
      offset == 0 ? 0 : memory(offset, 1)[0]
    }
  }

  func entryStateValid(block: UInt64, images: UnsafeBufferPointer<Range<UInt64>>,
    readsBack: (Range<UInt64>) -> Bool
  ) -> Bool {
    // rax is the trampoline's branch-register residue and rdi is the block
    // argument; every other non-argument integer register must be zero.
    var residue = InlineArray<32, UInt64>(repeating: 0)
    for index in 0..<14 { residue[index] = probe_evidence(UInt64(7 + index)) }
    return x64KernelEntryStateValid(
      evidence: X64KernelEntryEvidence(
        cr0: probe_evidence(1), cr3: probe_evidence(2), cr4: probe_evidence(3),
        efer: probe_evidence(4), rflags: probe_evidence(5), rdi: probe_evidence(0),
        tbibPhysical: block, codeSegmentIs64Bit: probe_evidence(6) & (1 << 21) != 0),
      loadedImageExtents: images, physicalMemory: PhysicalMemory())
      // CET, FRED event delivery, the protection-key, supervisor access and
      // write-enforcement controls, PCIDE and PGE are the security and
      // translation-caching state the trampoline clears.
      && SoftRebootTrampolineEntryControl.x64Neutral(
        cr0: probe_evidence(1), cr4: probe_evidence(3), efer: probe_evidence(4),
        rflags: probe_evidence(5))
      // DR7 and DR0 through DR3 are the replaced kernel's hardware-breakpoint
      // enables and address residue; DR6 is transient architectural status
      // rather than an enable and is deliberately outside the predicate.
      && SoftRebootTrampolineEntryControl.x64DebugControlNeutral(
        dr0: probe_evidence(22), dr1: probe_evidence(23), dr2: probe_evidence(24),
        dr3: probe_evidence(25), dr7: probe_evidence(26))
      && SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral(residue)
  }
  func entryBlock() -> UInt64 { probe_evidence(0) }

#else
  @_extern(c, "probe_sbi") func probe_sbi(
    _ ext: UInt64, _ fid: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> Int64
  @_extern(c, "probe_mmu_on") func probe_mmu_on(_ table: UInt64)
  @_extern(c, "probe_table") func probe_table() -> UInt64
  @_extern(c, "probe_secondary_entry") func probe_secondary_entry() -> UInt64
  @_extern(c, "probe_mask") func probe_mask() -> UInt64
  @_extern(c, "probe_unmask") func probe_unmask(_ state: UInt64)

  func firmwareTable() -> (rsdp: UInt64, deviceTree: UInt64) { (0, probe_evidence(1)) }

  /// Sv39 with 1 GiB leaves mapping the low 4 GiB at their own addresses.
  func enterOldKernelState() {
    setState(.clockHz, 10_000_000)  // the machine's timebase
    setState(.bootProcessor, probe_evidence(0))
    let table = memory(probe_table(), 4096)
    for i in 0..<4096 { table[i] = 0 }
    for i in UInt64(0)..<4 {
      table.storeBytes(of: (i << 28) | 0xcf, toByteOffset: Int(i) * 8, as: UInt64.self)
    }
    probe_mmu_on(probe_table())
  }

  var hsm: UInt64 { 0x48_534d }
  func startSecondary() -> Bool {
    let other = 1 - state(.bootProcessor)
    setState(.secondary, other)
    // Also for a processor started again after it was parked.
    setState(.parkRequest, 0)
    setState(.secondaryAlive, 0)
    guard probe_sbi(hsm, 0, other, probe_secondary_entry(), stateAddress) == 0 else { return false }
    let start = nanoseconds()
    while state(.secondaryAlive) == 0 {
      if nanoseconds() &- start > 2_000_000_000 { return false }
    }
    return probe_sbi(hsm, 2, other, 0, 0) == 0
  }

  func parkSecondary() -> Bool {
    setState(.parkRequest, 1)
    let start = nanoseconds()
    while probe_sbi(hsm, 2, state(.secondary), 0, 0) != 1 {
      if nanoseconds() &- start > 1_000_000_000 { return false }
    }
    return true
  }

  func secondaryHeld() -> Bool { probe_sbi(hsm, 2, state(.secondary), 0, 0) == 1 }
  func secondaryRunning() -> Bool { probe_sbi(hsm, 2, state(.secondary), 0, 0) == 0 }
  func maskInterruptsSavingState() -> UInt64 { probe_mask() }
  func restoreInterrupts(_ state: UInt64) { probe_unmask(state) }
  func translationPages() -> UInt64 { 0 }
  func gigabytePages() -> Bool { false }
  func cleanForOtherProcessors(_ address: UInt64, _ count: UInt64) {}

  func entryStateValid(block: UInt64, images: UnsafeBufferPointer<Range<UInt64>>,
    readsBack: (Range<UInt64>) -> Bool
  ) -> Bool {
    // t2 is the trampoline's branch-register residue while a0 and a1 are
    // the architectural hart and block arguments; every other non-argument
    // integer register must be zero.
    var residue = InlineArray<32, UInt64>(repeating: 0)
    for index in 0..<28 { residue[index] = probe_evidence(UInt64(5 + index)) }
    return rv64KernelEntryStateValid(
      RV64KernelEntryEvidence(
        privilege: .supervisor, satp: probe_evidence(2), sstatus: probe_evidence(3),
        a0: probe_evidence(0), a1: probe_evidence(1), bootHartID: state(.bootProcessor),
        tbibPhysical: block))
      // senvcfg bits 33...32 (PMM), 3 (SSE) and 2 (LPE), together with
      // sstatus.SUM, are the pointer-masking, control-flow and supervisor
      // user-access state the reserved trampoline must leave clear.
      && SoftRebootTrampolineEntryControl.rv64Neutral(
        senvcfg: probe_evidence(4), sstatus: probe_evidence(3))
      // The mandatory H extension has no VMXON-like global enable. The exact
      // baseline is therefore VSXL=2 alone in hstatus, with no guest
      // second-stage translation or inherited delegation, interrupt pending/enable,
      // counter, environment or time control.
      && SoftRebootTrampolineEntryControl.rv64HypervisorControlNeutral(
        hstatus: probe_evidence(33), hgatp: probe_evidence(34), hedeleg: probe_evidence(35),
        hideleg: probe_evidence(36), hvip: probe_evidence(37), hie: probe_evidence(38),
        hcounteren: probe_evidence(39), henvcfg: probe_evidence(40), hgeie: probe_evidence(41),
        htimedelta: probe_evidence(42))
      && SoftRebootTrampolineEntryControl.integerRegisterResidueNeutral(residue)
  }
  func entryBlock() -> UInt64 { probe_evidence(1) }
#endif
