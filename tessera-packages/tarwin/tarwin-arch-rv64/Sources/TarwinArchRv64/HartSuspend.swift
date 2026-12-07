// Firmware idle states (Tarwin sections 12.7 and 26.1; decision AR-061).
//
// SBI HSM `hart_suspend` puts the calling hart in a state the platform
// defines. A retentive state keeps the hart's registers and the call returns
// on a wake event. A non-retentive state does not: firmware starts the hart
// again at a physical address with satp = 0, as `hart_start` does.
// `tarwin_rv64_hart_suspend` keeps what the kernel needs back in a per-hart
// block and returns to its caller either way.

/// The 32-bit `suspend_type` operand of `hart_suspend` (SBI 2.0 section
/// 9.4). Bit 31 says whether the state is non-retentive; each half has one
/// default state and a platform-specific range, and the values between them
/// are reserved.
public struct RvHartSuspendType: Equatable, Sendable {
  public let rawValue: UInt32

  /// The state every SBI implementation has: the hart waits with its
  /// registers kept.
  public static let defaultRetentive = RvHartSuspendType(unchecked: 0)
  /// The default state that does not keep the hart's registers.
  public static let defaultNonRetentive = RvHartSuspendType(unchecked: 0x8000_0000)

  @_semantics("tarwin.context.any")
  private init(unchecked rawValue: UInt32) { self.rawValue = rawValue }

  /// Admit a firmware-table value (`riscv,sbi-suspend-param`, or the LPI
  /// entry method of an ACPI low-power idle state). A reserved value is not
  /// a suspend type and is never passed on.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt32) {
    let state = rawValue & 0x7fff_ffff
    guard state == 0 || state >= 0x1000_0000 else { return nil }
    self.rawValue = rawValue
  }

  /// A non-retentive state: the hart's registers do not survive it.
  @_semantics("tarwin.context.any")
  public var losesContext: Bool { rawValue & 0x8000_0000 != 0 }
}

/// The optional register banks a suspend block holds. A bank is named when
/// every hart has the feature and the kernel uses it; the registers of a
/// bank that is not named are neither read nor written.
public struct RvSuspendRegisterBanks: OptionSet, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// stimecmp (Sstc).
  public static let timeCompare = Self(rawValue: 1 << 0)
  /// hstatus, hedeleg, hideleg, hie, hcounteren, henvcfg and hgeie.
  public static let hypervisor = Self(rawValue: 1 << 1)
  /// eidelivery, eithreshold and the eie registers of the hart's supervisor
  /// interrupt file (AIA).
  public static let interruptFile = Self(rawValue: 1 << 2)

  /// Every bank.
  public static let all = Self(rawValue: 7)

  /// The banks of a processor feature set.
  @_semantics("tarwin.context.any")
  public init(_ features: RvProcessorFeatures) {
    var raw: UInt64 = 0
    if features.sstc { raw |= Self.timeCompare.rawValue }
    if features.hypervisor { raw |= Self.hypervisor.rawValue }
    if features.aia { raw |= Self.interruptFile.rawValue }
    rawValue = raw
  }
}

/// Byte offsets of the suspend block, shared with `Entry.S`
/// (`TARWIN_RV64_SUSPEND_*`). The first seven words are the caller's; the
/// rest belong to `tarwin_rv64_hart_suspend` while the block is in use.
public enum RvSuspendContextLayout {
  /// Zero while idle, the armed mark while firmware holds the hart.
  public static let state = 0
  /// The error word firmware returned when the call came back.
  public static let result = 8
  /// Physical address of `tarwin_rv64_suspend_resume_entry`.
  public static let entry = 16
  /// Physical address of the block itself.
  public static let physical = 24
  /// satp of a root that maps the translation-enable routine at its
  /// physical address (`rvMapEnterTrampoline`) and holds the kernel half.
  public static let transition = 32
  /// `RvSuspendRegisterBanks`.
  public static let banks = 40
  /// How many eie registers the interrupt file has in use.
  public static let enableWords = 48
  /// First word the routine owns.
  public static let registers = 56
  /// Saved hypervisor state-enable registers inside the hypervisor bank. They
  /// occupy the four words after the largest interrupt-file enable image.
  public static let hstateen0 = 600
  public static let hstateen1 = 608
  public static let hstateen2 = 616
  public static let hstateen3 = 624
  public static let size = 640
  /// The block starts on a cache line.
  public static let alignment = 64
  /// An interrupt file has at most 2047 identities: 32 registers of 64.
  public static let maximumEnableWords = 32

  /// The eie registers that hold identities 1 through `identities`.
  @_semantics("tarwin.context.any")
  public static func enableWords(identities: UInt32) -> Int? {
    guard identities >= 63, identities <= 2047, (identities + 1) & 63 == 0 else { return nil }
    return Int((identities + 1) / 64)
  }

  @_semantics("tarwin.context.any")
  static func addressesAreValid(physical: UInt64, entry: UInt64) -> Bool {
    physical != 0 && entry != 0 && (physical | entry) >> 56 == 0
      && physical & UInt64(alignment - 1) == 0 && entry & 3 == 0
  }
}

/// SBI error words `hart_suspend` can return besides success.
public enum RvHartSuspendError: Int64, Equatable, Sendable {
  case failed = -1
  case notSupported = -2
  case invalidParameter = -3
  case invalidAddress = -5
}

/// What an attempt to enter a firmware idle state came to.
public enum RvFirmwareIdleOutcome: Equatable, Sendable {
  /// A precondition did not hold and firmware was not called. The hart is
  /// unchanged; the caller falls back to the architectural wait.
  case refused
  /// The hart idled and woke. `contextLost` says whether firmware restarted
  /// it and the registers came back from the block.
  case woke(contextLost: Bool)
  /// Firmware rejected the request with this error.
  case failure(RvHartSuspendError)
  /// Firmware returned a word that `hart_suspend` cannot return.
  case malformed
}

/// Read the two words `tarwin_rv64_hart_suspend` produces: its own return
/// value and, when firmware returned from the call, firmware's error word.
@_semantics("tarwin.context.any")
public func rvDecodeFirmwareIdle(routine: UInt64, firmware: UInt64) -> RvFirmwareIdleOutcome {
  switch routine {
  case 0: return .refused
  case 2: return .woke(contextLost: true)
  case 1:
    if firmware == 0 { return .woke(contextLost: false) }
    guard let error = RvHartSuspendError(rawValue: Int64(bitPattern: firmware)) else {
      return .malformed
    }
    return .failure(error)
  default: return .malformed
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_hart_suspend")
  @_semantics("tarwin.context.any")
  private func hartSuspend(_ type: UInt64, _ block: UInt64) -> UInt64

  @_extern(c, "tarwin_rv64_suspend_resume_entry_address")
  @_semantics("tarwin.context.any")
  private func suspendResumeEntryAddress() -> UInt64

  @_extern(c, "tarwin_sbi_hsm_present")
  @_semantics("tarwin.context.any")
  private func hartStateManagementPresent() -> UInt64

  /// Where `tarwin_rv64_suspend_resume_entry` is executing. Boot code
  /// running with satp = 0 calls this to learn the physical address that
  /// firmware is given; in the upper half it returns the virtual address.
  @_semantics("tarwin.context.any")
  public func rvSuspendResumeEntryAddress() -> UInt64 { suspendResumeEntryAddress() }

  /// Whether firmware has the hart state management extension, whose
  /// `hart_suspend` every SBI 2.0 implementation carries. A machine without
  /// it idles in the architectural wait only.
  @_semantics("tarwin.context.any")
  public func rvFirmwareIdleAvailable() -> Bool { hartStateManagementPresent() == 1 }

  /// One hart's suspend block. The hart that owns it is the only one that
  /// enters idle states with it, and it does so with interrupts off, so the
  /// block is never used by two contexts at once.
  @safe
  public struct RvSuspendContext: @unchecked Sendable {
    private let block: UnsafeMutableRawPointer

    /// Prepare a block. `storage` is `RvSuspendContextLayout.size` bytes of
    /// kernel memory at an upper-half address, aligned to
    /// `RvSuspendContextLayout.alignment`, that stays mapped and is never
    /// moved or freed while the hart can idle; `physical` is the same
    /// memory's physical address and `resumeEntry` that of
    /// `tarwin_rv64_suspend_resume_entry`. `transitionRoot` is the physical
    /// root of a finished transition translation, which the caller keeps
    /// (it is not handed to `retireRv64TransitionRoot`'s owner for reuse)
    /// while the hart can idle. `interruptEnableWords` is how many eie registers the
    /// kernel uses (`RvSuspendContextLayout.enableWords(identities:)`); it
    /// is read only with the interrupt-file bank.
    // Invariant: the caller owns `storage` for `size` bytes at the checked
    // alignment; every store below is inside it.
    @_semantics("tarwin.context.any")
    @unsafe public init?(
      storage: UnsafeMutableRawPointer, physical: UInt64, resumeEntry: UInt64,
      transitionRoot: UInt64, sv57: Bool = false, banks: RvSuspendRegisterBanks,
      interruptEnableWords: Int
    ) {
      let address = UInt64(UInt(bitPattern: storage))
      guard rvCanonicalKernelAddress(address, sv57: sv57),
        address & UInt64(RvSuspendContextLayout.alignment - 1) == 0,
        RvSuspendRegisterBanks.all.isSuperset(of: banks),
        interruptEnableWords >= 0,
        interruptEnableWords <= RvSuspendContextLayout.maximumEnableWords,
        RvSuspendContextLayout.addressesAreValid(physical: physical, entry: resumeEntry),
        let transition = rvKernelSatp(rootPhysical: transitionRoot, sv57: sv57)
      else { return nil }
      var offset = 0
      while offset < RvSuspendContextLayout.size {
        unsafe storage.storeBytes(of: 0, toByteOffset: offset, as: UInt64.self)
        offset += 8
      }
      unsafe storage.storeBytes(
        of: resumeEntry, toByteOffset: RvSuspendContextLayout.entry, as: UInt64.self)
      unsafe storage.storeBytes(
        of: physical, toByteOffset: RvSuspendContextLayout.physical, as: UInt64.self)
      unsafe storage.storeBytes(
        of: transition, toByteOffset: RvSuspendContextLayout.transition, as: UInt64.self)
      unsafe storage.storeBytes(
        of: banks.rawValue, toByteOffset: RvSuspendContextLayout.banks, as: UInt64.self)
      unsafe storage.storeBytes(
        of: UInt64(interruptEnableWords), toByteOffset: RvSuspendContextLayout.enableWords,
        as: UInt64.self)
      unsafe block = storage
    }

    // Invariant: `block` is the storage `init` admitted; the routine checks
    // the hart's state and the block's words again before it stores
    // anything, and the result word is inside the block.
    @_semantics("tarwin.context.any")
    fileprivate func enter(_ type: RvHartSuspendType) -> RvFirmwareIdleOutcome {
      let routine = unsafe hartSuspend(UInt64(type.rawValue), UInt64(UInt(bitPattern: block)))
      let firmware = unsafe block.load(
        fromByteOffset: RvSuspendContextLayout.result, as: UInt64.self)
      return rvDecodeFirmwareIdle(routine: routine, firmware: firmware)
    }
  }

  /// Enter a firmware idle state on the calling hart and return when it
  /// wakes. The caller has supervisor interrupts off (sstatus.SIE), holds
  /// no lock another hart's wake path needs and treats the floating-point
  /// and vector registers as lost after `contextLost`: they are not kept,
  /// and the context switch away from the idle thread loads the next
  /// thread's. The wake source must be enabled in sie: firmware wakes the
  /// hart on a pending enabled interrupt even though interrupts are off
  /// here, and the interrupt is taken when the caller turns them on. The
  /// composition has asked `rvFirmwareIdleAvailable` once; nothing is probed
  /// on the way into a state.
  @_semantics("tarwin.context.any")
  public func enterRvFirmwareIdle(
    _ type: RvHartSuspendType, context: RvSuspendContext
  ) -> RvFirmwareIdleOutcome {
    context.enter(type)
  }
#endif
