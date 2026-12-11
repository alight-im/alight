import TarwinSyscall

// §23.3 register sets 4 and 6 on rv64, the remainder of a stopped vCPU's
// context after sets 0, 1 and 2. Set 5 is the AIA interrupt file
// (`RVInterruptFileState` in GuestInterruptFile.swift). With the integer
// bank, the program state and the interrupt file these sets are what
// §24.4 snapshots and migration carry for an rv64 machine, and what a vCPU
// that has not run is loaded from.
//
// Set 4, 16 words, the virtual-supervisor system state:
//    0 vsstatus     1 vsie          2 vstvec      3 vsscratch
//    4 vscause      5 vstval        6 vsatp       7 vstimecmp
//    8 scounteren   9 senvcfg      10 activity    11 clock origin
//   12 zero           13 steal-time record address
//   14 htimedelta   15 zero
//
// rv64 has no separate paravirtual clock record: the virtual time counter
// is already the hypervisor-supplied clock. Word twelve is therefore
// reserved rather than a second time authority. Word thirteen uses bit zero
// as the enable bit so guest physical address zero remains representable;
// the address half is the 64-byte-aligned SBI STA record. Word fourteen is
// htimedelta, hypervisor-controlled state migration must preserve exactly.
//
// `vsstatus` is the architectural value with its read-only fields in their
// correct derived state: UXL reads 2 (the guest is 64-bit throughout) and
// SD is the summary of FS, VS and XS. `vscause` and `vstval` are WLRL
// fields and are not enumerated: every bit pattern the guest wrote reads
// back exactly, so a snapshot restores them unchecked. What validation
// rejects is only what the kernel could not restore or what would enter
// the guest with invented meaning: status bits outside the architectural
// mask, an undefined `stvec` mode, an unknown or over-wide `vsatp`
// translation mode, a counter-enable or environment-configuration bit no
// implemented extension defines, and timer state for a machine created
// without Sstc.
//
// Set 6, 34 words, the floating-point state: f0...f31 in words 0...31,
// word 32 the FCSR, word 33 zero. The vector unit's state is not in this
// set: every rv64 machine reports it through register set 7, a separate
// length-variable surface, because its architectural size is not fixed at
// 64 bits per element lane. That surface
// is `RVVectorUnitState` (RVVectorUnitState.swift): v0...v31 at the
// machine-fixed vector length with vtype, vl, vstart and vcsr validated
// against the machine's element-width evidence.

/// Field constants of the rv64 supervisor environment-configuration word
/// carried in register set four. These are the user-visible controls of
/// `senvcfg`; the additional access/dirty-update, page-based-memory-type,
/// timer and double-trap controls of `menvcfg`/`henvcfg` are hypervisor or
/// machine policy and are not guest migration data here.
public enum RVEnvironmentConfiguration {
  public static let fiom: UInt64 = 1 << 0
  public static let landingPadEnable: UInt64 = 1 << 2
  public static let shadowStackEnable: UInt64 = 1 << 3
  public static let cacheBlockInvalidateMask: UInt64 = 3 << 4
  public static let cacheBlockCleanFlushEnable: UInt64 = 1 << 6
  public static let cacheBlockZeroEnable: UInt64 = 1 << 7
  public static let pointerMaskMask: UInt64 = 3 << 32

  /// Every architectural field `senvcfg` can carry in Tarwin's rv64 guest
  /// profile. Bit one is reserved; it is deliberately absent even though it
  /// lies between FIOM and the control-flow-enable bits.
  public static let definedMask: UInt64 = fiom | landingPadEnable | shadowStackEnable
    | cacheBlockInvalidateMask | cacheBlockCleanFlushEnable | cacheBlockZeroEnable
    | pointerMaskMask

  /// The two-bit CBIE field: zero disables invalidate instructions, one
  /// exposes them as clean/flush operations, three exposes invalidate, and
  /// two is reserved by the architecture.
  public static func validCacheBlockInvalidateEncoding(_ value: UInt64) -> Bool {
    (value & cacheBlockInvalidateMask) != (UInt64(2) << 4)
  }

  /// The two-bit PMM encoding: zero is disabled, two is PMLEN=7, three is
  /// PMLEN=16, and one is reserved. `pmm` is machine evidence that Ssnpm is
  /// exposed to this guest at all; `pmm16` is separate readback evidence for
  /// the wider architectural length, which the RVA23 minimum does not supply.
  public static func valid(_ value: UInt64, pmm: Bool, pmm16: Bool = false) -> Bool {
    guard value & ~definedMask == 0, validCacheBlockInvalidateEncoding(value) else {
      return false
    }
    let pointerMask = (value & pointerMaskMask) >> 32
    guard pointerMask != 1, pmm || pointerMask == 0 else { return false }
    return pointerMask != 3 || pmm16
  }
}

/// The rv64 extended register file of one stopped vCPU (register set 4).
public enum RVExtendedRegisters {
  public static let wordCount = 16
  public static let status = 0, ie = 1, tvec = 2, scratch = 3, cause = 4, tval = 5, atp = 6
  public static let timecmp = 7, counteren = 8, envcfg = 9, activity = 10, clockOrigin = 11
  public static let stealTime = 13, timeDelta = 14

  /// Activity bits: the vCPU is halted in WFI or is waiting for its first
  /// entry after reset. rv64 has no interrupt-inhibiting instruction pair
  /// and no startup-IPI protocol, so no further activity state exists.
  public static let halted: UInt64 = 1

  /// The state after power-on or reset: bare translation, every interrupt
  /// and counter access disabled, no timer armed. The clock origin is the
  /// machine's and is left alone. The guest-registered steal-time record is
  /// vCPU state and resets to disabled.
  public static func reset(into words: UnsafeMutableBufferPointer<UInt64>) {
    precondition(words.count == wordCount)
    for i in words.indices where i != clockOrigin { words[i] = 0 }
    // UXL is a constant 2 on an rv64 guest even at reset.
    words[status] = 2 << 32
  }

  /// True when every word of `state` is one the kernel can load into a
  /// vCPU and enter. `physicalBits` is the machine's guest-physical width,
  /// `sv57` whether the machine's feature set offers five-level translation
  /// (conservatively absent when the caller does not supply the fact),
  /// `stimecmp` whether the machine exposes Sstc, `pmm` whether it exposes
  /// pointer masking (Ssnpm) to the guest, `pmm16` whether exact machine
  /// readback evidence also offers the optional PMLEN=16 mode, and
  /// `asidBits` the implemented low-bit width of the architectural ASID
  /// field (zero when no field is implemented).
  public static func valid(
    _ state: UnsafeBufferPointer<UInt64>, physicalBits: UInt8, sv57: Bool = false,
    stimecmp: Bool, pmm: Bool, pmm16: Bool = false, asidBits: UInt8 = 0
  ) -> Bool {
    guard state.count == wordCount, physicalBits >= 32, physicalBits <= 57,
      asidBits <= 16
    else { return false }
    // vsstatus: defined writable or constant fields only, XS clear (the
    // machine implements no custom extension), UXL reading 2 and SD the
    // exact summary of FS and VS being dirty.
    let status = state[self.status]
    let fs = status >> 13 & 3, vs = status >> 9 & 3
    let statusMask: UInt64 = (1 << 1) | (1 << 5) | (1 << 8) | (3 << 9) | (3 << 13)
      | (1 << 18) | (1 << 19) | (1 << 23) | (3 << 32) | (1 << 63)
    guard status & ~statusMask == 0, status >> 32 & 3 == 2,
      status >> 63 == ((fs == 3 || vs == 3) ? 1 : 0)
    else { return false }
    // vsie: the three standard virtual-supervisor interrupt enables in
    // positions 2, 6 and 10; LCOFIE requires counter-overflow evidence the
    // machine does not expose to guests.
    guard state[ie] & ~((1 << 2) | (1 << 6) | (1 << 10)) == 0 else { return false }
    // vstvec: a WLRL field whose only encodable constraint is the mode,
    // direct or vectored; the base is stored exactly as the guest wrote it.
    guard state[self.tvec] & 3 < 2 else { return false }
    // vsatp: bare, Sv39, Sv48 or Sv57, with the root page inside the
    // machine's physical width. The mode number is a virtual-address width,
    // not a physical-width requirement: Sv48 and Sv57 both emit the same
    // bounded PPN form on a narrower machine. Sv57 additionally requires
    // the machine feature because without it the mode encoding is absent.
    let atp = state[self.atp]
    let mode = atp >> 60, ppn = atp & ((1 << 44) - 1)
    switch mode {
    case 0, 8, 9: break
    case 10: guard sv57 else { return false }
    default: return false
    }
    guard Int(physicalBits) >= 56 || ppn >> (UInt64(physicalBits) - 12) == 0 else { return false }
    // ASID and PPN are meaningful WARL fields in every mode, including Bare:
    // hardware may retain them even while translation is inactive. The ASID
    // half is exact implemented-width evidence rather than a free sixteen-bit
    // snapshot field; absent or narrower hardware reads the upper bits zero.
    let asid = (atp >> 44) & 0xffff
    if asidBits == 0 {
      guard asid == 0 else { return false }
    } else if asidBits < 16 {
      guard asid < UInt64(1) << UInt64(asidBits) else { return false }
    }
    // vstimecmp is architectural state only when the machine has Sstc.
    guard stimecmp || state[timecmp] == 0 else { return false }
    // scounteren: CY/TM/IR and the HPM counter enables, all in the low
    // word. senvcfg is exact architectural control state: reserved bit one,
    // reserved CBIE encoding two and reserved PMM encoding one are never
    // machine-produced restore data, while PMLEN=16 needs evidence beyond
    // the mandatory selectable disabled/seven-bit pair.
    guard state[counteren] >> 32 == 0 else { return false }
    guard RVEnvironmentConfiguration.valid(state[envcfg], pmm: pmm, pmm16: pmm16)
    else { return false }
    // The migration encoding of the STA record uses bit zero as enable;
    // an enabled record is naturally aligned and inside the machine.
    let steal = state[stealTime]
    let stealAddress = steal & ~UInt64(1)
    guard steal & 1 == 0 || (stealAddress & 63 == 0
      && (physicalBits >= 64 || stealAddress >> UInt64(physicalBits) == 0))
    else { return false }
    guard state[activity] & ~RVExtendedRegisters.halted == 0,
      state[12] == 0, state[15] == 0
    else { return false }
    return true
  }
}

/// Register set 6 on rv64: the floating-point state, 34 words. f0...f31 in
/// words 0...31 in their NaN-boxed 64-bit form (a single-precision value
/// has every high bit set), word 32 the FCSR and word 33 zero.
///
/// NaN boxing is validated exactly because the kernel's own transfer moves
/// these words between storage and the FPU without interpretation: a word
/// the guest narrowed to single precision and left unboxed would restore
/// as a different double value than the guest wrote, breaking §24.4's
/// restore-exactly rule. Boxing is not enumerable from the raw bit pattern
/// alone, so the set stores the canonical architectural form only: every
/// word is the raw 64-bit register content as the FPU holds it, and the
/// validation constraint falls on the control word alone.
public enum RVVectorState {
  public static let wordCount = 34
  public static let fcsr = 32

  /// The state after power-on or reset: registers zero, rounding to
  /// nearest-even, no accrued exception flag.
  public static func reset(into words: UnsafeMutableBufferPointer<UInt64>) {
    precondition(words.count == wordCount)
    for i in words.indices { words[i] = 0 }
  }

  /// True when the control words of `state` are ones the kernel can load:
  /// a defined rounding mode with no dynamic-rounding escape (frm is never
  /// 5...7 in a stored snapshot, because those encodings have no meaning
  /// outside an instruction), the five accrued flags and nothing else.
  public static func valid(_ state: UnsafeBufferPointer<UInt64>) -> Bool {
    guard state.count == wordCount else { return false }
    let fcsr = state[self.fcsr]
    let frm = fcsr >> 5 & 7
    guard frm <= 4, fcsr & ~0xff == 0, state[33] == 0 else { return false }
    return true
  }
}
