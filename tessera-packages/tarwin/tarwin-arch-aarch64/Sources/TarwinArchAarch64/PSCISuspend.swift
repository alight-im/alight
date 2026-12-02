// Firmware idle states (Tarwin sections 12.7 and 26.1; decision AA-056).
//
// PSCI CPU_SUSPEND puts the calling CPU in a state the platform firmware
// defines. A standby state keeps the processor context and the call returns
// on a wake event. A power-down state removes power from the core: every
// register is lost, and firmware starts the CPU again at an entry point with
// the MMU off. `tarwin_aarch64_cpu_suspend` keeps what the kernel needs back
// in a per-CPU block and returns to its caller either way.

/// The 32-bit `power_state` operand of CPU_SUSPEND. PSCI defines two layouts
/// and firmware reports which one it uses in bit 1 of
/// `PSCI_FEATURES(CPU_SUSPEND)`; a value is only meaningful with its layout.
public struct ArmPSCIPowerState: Equatable, Sendable {
  public let rawValue: UInt32
  public let extendedFormat: Bool

  /// Admit a firmware-table value. Reserved bits must be zero: a word that
  /// sets one is not a power state of this layout and is never passed on.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt32, extendedFormat: Bool) {
    let reserved: UInt32 = extendedFormat ? 0xb000_0000 : 0xfcfe_0000
    guard rawValue & reserved == 0 else { return nil }
    self.rawValue = rawValue
    self.extendedFormat = extendedFormat
  }

  /// A state in the original layout: the platform's state identifier, the
  /// deepest power level affected and whether that level powers down.
  @_semantics("tarwin.context.any")
  public init?(stateID: UInt16, powerLevel: UInt8, powerDown: Bool) {
    guard powerLevel <= 3 else { return nil }
    rawValue = UInt32(stateID) | (powerDown ? 1 << 16 : 0) | UInt32(powerLevel) << 24
    extendedFormat = false
  }

  /// A state in the extended state-identifier layout.
  @_semantics("tarwin.context.any")
  public init?(extendedStateID: UInt32, powerDown: Bool) {
    guard extendedStateID <= 0x0fff_ffff else { return nil }
    rawValue = extendedStateID | (powerDown ? 1 << 30 : 0)
    extendedFormat = true
  }

  /// A power-down state: the core's registers do not survive it.
  @_semantics("tarwin.context.any")
  public var losesContext: Bool {
    rawValue & (extendedFormat ? 1 << 30 : 1 << 16) != 0
  }
}

/// What `PSCI_FEATURES(CPU_SUSPEND)` says about the firmware's suspend call.
public struct ArmPSCISuspendFeatures: Equatable, Sendable {
  /// `power_state` uses the extended state-identifier layout.
  public let extendedFormat: Bool
  /// Firmware also offers OS-initiated coordination. Tarwin leaves the
  /// default platform-coordinated mode in place.
  public let osInitiatedMode: Bool

  @_semantics("tarwin.context.any")
  public init?(_ availability: ArmPSCIFeatureAvailability?) {
    guard case .available(let bits)? = availability else { return nil }
    extendedFormat = bits & 2 != 0
    osInitiatedMode = bits & 1 != 0
  }
}

/// The optional register banks a suspend block holds. A bank is named when
/// every CPU has the feature and the kernel uses it; the registers of a bank
/// that is not named are neither read nor written.
public struct ArmSuspendRegisterBanks: OptionSet, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// TCR2_EL2.
  public static let translationControl2 = Self(rawValue: 1 << 0)
  /// PIR_EL2 and PIRE0_EL2.
  public static let permissionIndirection = Self(rawValue: 1 << 1)
  /// GCSCR_EL2, GCSPR_EL2, GCSCRE0_EL1 and GCSPR_EL0.
  public static let guardedControlStack = Self(rawValue: 1 << 2)
  /// RGSR_EL1, GCR_EL1, TFSR_EL2, TFSRE0_EL1 and PSTATE.TCO.
  public static let memoryTagging = Self(rawValue: 1 << 3)
  /// ZCR_EL2.
  public static let scalableVector = Self(rawValue: 1 << 4)
  /// SMCR_EL2.
  public static let scalableMatrix = Self(rawValue: 1 << 5)
  /// POR_EL2 and the live user thread's POR_EL0.
  public static let permissionOverlay = Self(rawValue: 1 << 6)

  static let all = Self(rawValue: 0x7f)

  /// The banks of a processor feature set.
  @_semantics("tarwin.context.any")
  public init(_ features: ArmOptionalProcessorFeatures) {
    var raw: UInt64 = 0
    if features.contains(.translationControl2) { raw |= Self.translationControl2.rawValue }
    if features.contains(.stage1PermissionIndirection) {
      raw |= Self.permissionIndirection.rawValue
    }
    if features.contains(.gcs) { raw |= Self.guardedControlStack.rawValue }
    if features.contains(.mte2) { raw |= Self.memoryTagging.rawValue }
    if features.contains(.sve2) { raw |= Self.scalableVector.rawValue }
    if features.contains(.sme2) { raw |= Self.scalableMatrix.rawValue }
    if features.contains(.stage1PermissionOverlay) { raw |= Self.permissionOverlay.rawValue }
    rawValue = raw
  }
}

/// Byte offsets of the suspend block, shared with the assembly through
/// `TarwinArchAarch64Layout.h`. The first seven words are the caller's; the
/// rest belong to `tarwin_aarch64_cpu_suspend` while the block is in use.
public enum ArmSuspendContextLayout {
  /// Zero while idle, the armed mark while firmware holds the CPU.
  public static let state = 0
  /// The word firmware returned when the call came back.
  public static let result = 8
  /// Physical address of `tarwin_aarch64_suspend_resume_entry`.
  public static let entry = 16
  /// Physical address of the block itself.
  public static let physical = 24
  /// Physical address of a root that maps the translation-enable routine at
  /// its physical address (`armMapEnableTrampoline`).
  public static let transitionRoot = 32
  /// Physical address of the kernel pointer-authentication key block.
  public static let keys = 40
  /// `ArmSuspendRegisterBanks`.
  public static let banks = 48
  /// First register word.
  public static let registers = 56
  public static let size = 480
  /// The block starts on a cache line so cleaning it touches nothing else.
  public static let alignment = 64

  @_semantics("tarwin.context.any")
  static func addressesAreValid(
    physical: UInt64, entry: UInt64, transitionRoot: UInt64, keys: UInt64,
    format: ArmDescriptorFormat
  ) -> Bool {
    let physicalLimit = format.physicalLimit
    return physical != 0 && entry != 0 && transitionRoot != 0 && keys != 0
      && physical < physicalLimit && entry < physicalLimit && keys < physicalLimit
      && transitionRoot < UInt64(1) << 48
      && physical & UInt64(alignment - 1) == 0
      && entry & 3 == 0
      && transitionRoot & 0x3fff == 0
      && keys & UInt64(ArmKernelPACKeyLayout.handoffAlignment - 1) == 0
  }
}

/// What an attempt to enter a firmware idle state came to.
public enum ArmFirmwareIdleOutcome: Equatable, Sendable {
  /// A precondition did not hold and firmware was not called. The CPU state
  /// is unchanged; the caller falls back to the architectural wait.
  case refused
  /// The CPU idled and woke. `contextLost` says whether power was removed
  /// and the registers came back from the block.
  case woke(contextLost: Bool)
  /// Firmware rejected the request with this error.
  case failure(ArmPSCIError)
  /// Firmware returned a word that CPU_SUSPEND cannot return.
  case malformed
}

/// Read the two words `tarwin_aarch64_cpu_suspend` produces: its own return
/// value and, when firmware returned from the call, firmware's result.
@_semantics("tarwin.context.any")
public func armDecodeFirmwareIdle(routine: UInt64, firmware: UInt64) -> ArmFirmwareIdleOutcome {
  switch routine {
  case 0: return .refused
  case 2: return .woke(contextLost: true)
  case 1:
    switch armPSCIDecodeStatusReturn(firmware, is64Bit: ArmPSCIFunctionID.cpuSuspend64.is64Bit) {
    case .success?: return .woke(contextLost: false)
    case .failure(let error)?: return .failure(error)
    case nil: return .malformed
    }
  default: return .malformed
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_cpu_suspend")
  @_semantics("tarwin.context.any")
  private func cpuSuspend(_ powerState: UInt64, _ block: UInt64) -> UInt64

  @_extern(c, "tarwin_aarch64_suspend_resume_entry_address")
  @_semantics("tarwin.context.any")
  private func suspendResumeEntryAddress() -> UInt64

  /// Where `tarwin_aarch64_suspend_resume_entry` is executing. Boot code
  /// running with the MMU off calls this to learn the physical address that
  /// firmware is given; in the upper half it returns the virtual address.
  @_semantics("tarwin.context.any")
  public func armSuspendResumeEntryAddress() -> UInt64 { suspendResumeEntryAddress() }

  /// One CPU's suspend block. The CPU that owns it is the only one that
  /// enters idle states with it, and it does so with interrupts masked, so
  /// the block is never used by two contexts at once.
  @safe
  public struct ArmSuspendContext: @unchecked Sendable {
    private let block: UnsafeMutableRawPointer

    /// Prepare a block. `storage` is `ArmSuspendContextLayout.size` bytes of
    /// kernel memory at an upper-half address, aligned to
    /// `ArmSuspendContextLayout.alignment`, that stays mapped and is never
    /// moved or freed while the CPU can idle; `physical` is the same memory's
    /// physical address. `resumeEntry`, `transitionRoot` and `keys` are the
    /// physical addresses the layout describes; the transition root and the
    /// key block must outlive the block too.
    // Invariant: the caller owns `storage` for `size` bytes at the checked
    // alignment; every store below is inside it.
    @_semantics("tarwin.context.any")
    @unsafe public init?(
      storage: UnsafeMutableRawPointer, physical: UInt64, resumeEntry: UInt64,
      transitionRoot: borrowing ArmFinishedTransitionRoot, keys: UInt64,
      banks: ArmSuspendRegisterBanks
    ) {
      let address = UInt64(UInt(bitPattern: storage))
      guard address >= armKernelHalfBase(format: transitionRoot.format),
        address & UInt64(ArmSuspendContextLayout.alignment - 1) == 0,
        ArmSuspendRegisterBanks.all.isSuperset(of: banks),
        ArmSuspendContextLayout.addressesAreValid(
          physical: physical, entry: resumeEntry, transitionRoot: transitionRoot.physical,
          keys: keys, format: transitionRoot.format)
      else { return nil }
      var offset = 0
      while offset < ArmSuspendContextLayout.size {
        unsafe storage.storeBytes(of: 0, toByteOffset: offset, as: UInt64.self)
        offset += 8
      }
      unsafe storage.storeBytes(
        of: resumeEntry, toByteOffset: ArmSuspendContextLayout.entry, as: UInt64.self)
      unsafe storage.storeBytes(
        of: physical, toByteOffset: ArmSuspendContextLayout.physical, as: UInt64.self)
      unsafe storage.storeBytes(
        of: transitionRoot.physical, toByteOffset: ArmSuspendContextLayout.transitionRoot,
        as: UInt64.self)
      unsafe storage.storeBytes(
        of: keys, toByteOffset: ArmSuspendContextLayout.keys, as: UInt64.self)
      unsafe storage.storeBytes(
        of: banks.rawValue, toByteOffset: ArmSuspendContextLayout.banks, as: UInt64.self)
      unsafe block = storage
    }

    // Invariant: `block` is the storage `init` admitted; the routine checks
    // the CPU state and the block's words again before it stores anything,
    // and the result word is inside the block.
    @_semantics("tarwin.context.any")
    fileprivate func enter(_ state: ArmPSCIPowerState) -> ArmFirmwareIdleOutcome {
      let routine = unsafe cpuSuspend(UInt64(state.rawValue), UInt64(UInt(bitPattern: block)))
      let firmware = unsafe block.load(
        fromByteOffset: ArmSuspendContextLayout.result, as: UInt64.self)
      return armDecodeFirmwareIdle(routine: routine, firmware: firmware)
    }
  }

  extension ArmPSCIClient {
    /// The layout and coordination modes of this firmware's CPU_SUSPEND, or
    /// nil when it has no suspend call. A machine without one idles in the
    /// architectural wait only.
    @_semantics("tarwin.context.any")
    public func suspendFeatures() -> ArmPSCISuspendFeatures? {
      ArmPSCISuspendFeatures(featureAvailability(.cpuSuspend64))
    }

    /// Enter a firmware idle state on the calling CPU and return when it
    /// wakes. The caller has every exception masked, holds no lock another
    /// CPU's wake path needs, has acknowledged no interrupt it has not also
    /// ended, has stopped SVE and SME access (their registers are not kept)
    /// and treats the general FP registers as lost after `contextLost`. The
    /// wake source must be able to raise an interrupt while the CPU is in
    /// the state: firmware wakes on a pending interrupt even though it is
    /// masked here, and the interrupt is taken when the caller unmasks.
    @_semantics("tarwin.context.any")
    public func enterIdle(
      _ state: ArmPSCIPowerState, context: ArmSuspendContext
    ) -> ArmFirmwareIdleOutcome {
      context.enter(state)
    }
  }
#endif
