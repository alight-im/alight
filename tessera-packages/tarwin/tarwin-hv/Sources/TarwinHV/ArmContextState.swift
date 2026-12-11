import TarwinSyscall

// §23.3 register sets 4 and 6 on aarch64, the fixed-size remainder of a
// stopped vCPU's context after sets 0, 1 and 2. Set 5 is the virtual
// interrupt controller's CPU-interface and redistributor state
// (GICv3.swift); a machine offering SVE2 additionally has the machine-sized
// scalable-vector surface of set 7 (ArmScalableVectorState.swift). With the
// integer bank and the program state these sets are what §24.4 snapshots
// and migration carry for an aarch64 machine.
//
// Unlike x64, guest entry on aarch64 does not architecturally refuse any
// system-register bit pattern: an RES0 bit a guest wrote does not fault
// entry, it is simply without effect or implementation defined. Validation
// here therefore rejects exactly the two things restore must never carry:
// state whose meaning the kernel cannot reproduce on the machine the
// snapshot lands on (a translation-table root outside the machine's
// physical width, an unallocated granule encoding, a control field of a
// feature the machine was created without) and words the layout reserves.
// Everything else is stored and restored bit for bit, because that is what
// the guest wrote.
//
// Set 4, 32 words, the EL1 system state:
//    0 SCTLR_EL1   1 TCR_EL1        2 TTBR0_EL1     3 TTBR1_EL1
//    4 MAIR_EL1    5 AMAIR_EL1      6 ESR_EL1       7 FAR_EL1
//    8 ACTLR_EL1   9 CPACR_EL1     10 TPIDR_EL0    11 TPIDRRO_EL0
//   12 TPIDR_EL1  13 CONTEXTIDR_EL1 14 VBAR_EL1     15 CNTKCTL_EL1
//   16 CNTP_CTL   17 CNTP_CVAL     18 CNTV_CTL     19 CNTV_CVAL
//   20 CNTVOFF    21 PAR_EL1       22 SP_EL0       23 activity
//   24 zero        25 steal-time record address
//   26 the physical counter value at which the machine reads zero
//   27...31 zero
//
// aarch64 needs no separate paravirtual-clock record here: its virtual
// counter and CNTVOFF are already the architectural clock authority. PV_TIME
// contributes only the machine-fixed steal-time record address.
//
// Set 6, 66 words, the AdvSIMD and floating-point state: V0...V31 as
// two little-endian words each (128 bits, word 2r + lane) in words
// 0...63, word 64 the FPCR and word 65 the FPSR. In memory this is the
// architecture's canonical 528-byte q0...q31/FPCR/FPSR transfer image;
// it is not a widened or machine-specific encoding.

/// The aarch64 extended register file of one stopped vCPU (register set 4).
public enum ArmExtendedRegisters {
  public static let wordCount = 32
  public static let sctlr = 0, tcr = 1, ttbr0 = 2, ttbr1 = 3, mair = 4, amair = 5, esr = 6
  public static let far = 7, actlr = 8, cpacr = 9, tpidrEL0 = 10, tpidrroEL0 = 11, tpidrEL1 = 12
  public static let contextidr = 13, vbar = 14, cntkctl = 15, cntpCtl = 16, cntpCval = 17
  public static let cntvCtl = 18, cntvCval = 19, cntvoff = 20, par = 21, spEL0 = 22
  public static let activity = 23, clock = 24, stealTime = 25, clockOrigin = 26

  /// Activity bits: the vCPU is in WFI with no interrupt deliverable, or is
  /// a secondary CPU waiting for its PSCI `CPU_ON` (§23.2 machines boot one
  /// vCPU; the rest are powered off until the guest brings them up).
  public static let halted: UInt64 = 1
  public static let awaitingStartup: UInt64 = 2

  /// The state after power-on or after a PSCI `CPU_ON`: the architectural
  /// reset values, with the machine's own words (the counter origin and the
  /// machine-fixed steal-time record) left alone.
  public static func reset(into words: UnsafeMutableBufferPointer<UInt64>) {
    precondition(words.count == wordCount)
    for i in words.indices where i != stealTime && i != clockOrigin { words[i] = 0 }
    // Translation is off at reset, but the stored control still uses the
    // narrowest architecturally allocated shape rather than the architecturally
    // undefined all-zero width encoding: 32-bit input addresses, 4K/16K
    // granules and a 32-bit intermediate physical size.
    words[tcr] = 32 | 32 << 16 | 2 << 30
  }

  /// True when a translation-table root is inside the machine's physical
  /// width. In the legacy TTBR form bits 47:1 are the low base-address bits.
  /// When the output width is 52 bits or TCR.DS selects the LPA2 descriptor
  /// regime, bits 5:2 instead carry physical-address bits 51:48 and the low
  /// six base bits are alignment zero. This scattered encoding is part of the
  /// architectural meaning of the register, not something restore may treat
  /// as contiguous low address bits. The ASID in bits 63:48 and CnP in bit
  /// zero remain the guest's own state and are stored exactly.
  static func validTableBase(
    _ ttbr: UInt64, physicalBits: UInt8, outputWidth: UInt64, descriptor52: Bool
  ) -> Bool {
    guard physicalBits < 64 else { return true }
    let implemented = (UInt64(1) << physicalBits) - 1
    var base = ttbr & ((UInt64(1) << 48) - 1)
    if outputWidth > 48 || descriptor52 {
      base &= ~UInt64(0x3f)
      base |= (ttbr >> 2 & 0xf) << 48
    }
    return base & ~implemented == 0
  }

  /// True when every word of `state` is one the kernel can restore onto a
  /// machine of `physicalBits` guest-physical bits whose feature closure is
  /// `features` (`ArmGuestFeatures`).
  public static func valid(
    _ state: UnsafeBufferPointer<UInt64>, physicalBits: UInt8, features: ArmGuestFeatures
  ) -> Bool {
    guard state.count == wordCount, physicalBits >= 32, physicalBits <= 52 else { return false }
    // TCR: both granule encodings allocated, both input sizes inside the
    // architectural window and the intermediate physical size no wider
    // than the machine. TG0 0/1/2 are 4/64/16 KiB, TG1 2/0/1 the same
    // order; value 3 is unallocated in both. TnSZ is bounded so the input
    // address is 25...48 bits, or 25...52 with LPA2 evidence.
    let tcr = state[self.tcr]
    let tg0 = tcr >> 14 & 3, tg1 = tcr >> 30 & 3
    guard tg0 != 3, tg1 != 3 else { return false }
    let maximumInput: UInt64 = features.contains(.lpa2) ? 52 : 48
    let t0sz = tcr & 63, t1sz = tcr >> 16 & 63
    guard t0sz <= 64 - 25, t1sz <= 64 - 25,
      64 - t0sz <= maximumInput, 64 - t1sz <= maximumInput
    else { return false }
    let ipsWidth: UInt64
    switch tcr >> 32 & 7 {
    case 0: ipsWidth = 32
    case 1: ipsWidth = 36
    case 2: ipsWidth = 40
    case 3: ipsWidth = 42
    case 4: ipsWidth = 44
    case 5: ipsWidth = 48
    case 6: ipsWidth = 52
    default: return false
    }
    guard ipsWidth <= UInt64(physicalBits) else { return false }
    // TCR.DS is the FEAT_LPA2 descriptor-format control. Without the feature
    // it is reserved state; with it, a 52-bit input or intermediate physical
    // size is meaningful only in the 52-bit descriptor regime. A 48-bit
    // regime remains selectable either way on a machine that has LPA2.
    let ds = tcr & (UInt64(1) << 59) != 0
    if features.contains(.lpa2) {
      guard ds || (64 - t0sz <= 48 && 64 - t1sz <= 48 && ipsWidth <= 48)
      else { return false }
    } else {
      guard !ds else { return false }
    }
    guard validTableBase(
      state[ttbr0], physicalBits: physicalBits, outputWidth: ipsWidth, descriptor52: ds),
      validTableBase(
        state[ttbr1], physicalBits: physicalBits, outputWidth: ipsWidth, descriptor52: ds)
    else { return false }
    // CPACR: FPEN in bits 21:20, ZEN in 17:16 only with SVE evidence and
    // SMEN in 25:24 only with SME evidence. TTA (bit 28) requires memory
    // tagging. Nothing else is defined for a guest to control.
    var cpacrMask: UInt64 = 3 << 20
    if features.contains(.sve2) { cpacrMask |= 3 << 16 }
    if features.contains(.sme2) { cpacrMask |= 3 << 24 }
    if features.contains(.mte2) { cpacrMask |= 1 << 28 }
    guard state[cpacr] & ~cpacrMask == 0 else { return false }
    // The timer control registers carry ENABLE/IMASK/ISTATUS in bits 2:0
    // and nothing else. CNTKCTL's low ten bits are the defined event and
    // access controls; wider encodings belong to features no guest is
    // offered.
    guard state[cntpCtl] & ~7 == 0, state[cntvCtl] & ~7 == 0 else { return false }
    guard state[cntkctl] >> 10 == 0 else { return false }
    let activity = state[self.activity]
    // A CPU waiting for its PSCI power-on is not simultaneously halted in
    // the architecturally executing sense.
    guard activity & ~(ArmExtendedRegisters.halted | ArmExtendedRegisters.awaitingStartup) == 0,
      activity & 3 != 3
    else { return false }
    guard state[clock] == 0 else { return false }
    for index in 27..<wordCount where state[index] != 0 { return false }
    return true
  }
}

/// Register set 6 on aarch64: the AdvSIMD and floating-point state of one
/// vCPU in the architecture's canonical transfer shape. Every bit pattern
/// is a legal vector-register value, so validation falls on the two control
/// words: FPCR's defined bits are the rounding mode, the flush/denormal
/// controls and the exception enables of the base architecture plus the
/// FEAT_AFP bits when the machine offers them; FPSR's defined bits are the
/// seven exception flags, QC, the cumulative saturation and exception-trap
/// status bits of the base architecture.
public enum ArmVectorState {
  public static let byteCount = 528
  public static let wordCount = 66
  public static let fpcr = 64, fpsr = 65

  /// The state after power-on: vectors zero, round-to-nearest, no accrued
  /// exception.
  public static func reset(into words: UnsafeMutableBufferPointer<UInt64>) {
    precondition(words.count == wordCount)
    for i in words.indices { words[i] = 0 }
  }

  /// One 128-bit vector register as two little-endian 64-bit lanes.
  public static func laneRange(register: Int) -> Range<Int>? {
    guard register >= 0, register < 32 else { return nil }
    return (register * 2)..<(register * 2 + 2)
  }

  /// True when the control words of `state` are ones the kernel can load.
  /// FPCR defined bits are the exception-trap enables, both rounding-mode
  /// bits, flush/denormal controls and the FEAT_AFP bits. FPSR's defined
  /// bits are the cumulative exception flags, IDC and QC; everything else
  /// is reserved rather than migration data.
  public static func valid(_ state: UnsafeBufferPointer<UInt64>) -> Bool {
    guard state.count == wordCount else { return false }
    // FPCR bits 31:27 and 7:5 and bits 21:20 are RES0 in the base
    // architecture; bit 2 is stride-controlled legacy state that reads as
    // written. The accepted mask is every bit the architecture has ever
    // assigned for guest use, so a snapshot from a newer machine of the
    // same train window restores rather than inventing behaviour.
    // AHP(26), DN(25), FZ(24), RMode(23:22), FZ16(19), the six trap
    // enables IDE/IXE/UFE/OFE/DZE/IOE in bits 15:8 and the FEAT_AFP bits
    // NEP/AH/FIZ in 2:0.
    let fpcrMask: UInt64 = 0x07c8_9f00 | 7
    guard state[fpcr] & ~fpcrMask == 0 else { return false }
    // FPSR: the cumulative exception flags IOC/DZC/OFC/UFC/IXC in 4:0,
    // IDC in bit 7 and QC in bit 27.
    let fpsrMask: UInt64 = 0x0800_009f
    guard state[fpsr] & ~fpsrMask == 0 else { return false }
    return true
  }
}
