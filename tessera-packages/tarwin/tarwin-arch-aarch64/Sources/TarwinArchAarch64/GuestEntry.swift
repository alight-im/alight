/// The architectural state block exchanged with `tarwin_aarch64_guest_run`.
///
/// The first 31 words are the guest's integer registers x0 through x30 in
/// order. The remaining words select the guest exception level and hypervisor
/// controls on entry and receive the exact exit evidence when control returns
/// to the host. Every word is read on entry and written on exit by the
/// assembly routine, so the block is both input and output; it is never a
/// snapshot of only the host-visible subset.
///
/// This layout is an architecture contract shared with
/// `TarwinArchAarch64Layout.h`. It is intentionally word-indexed rather than
/// typed as a struct so the hypervisor can pin one transparent block and the
/// freestanding boundary performs no hidden copying or allocation.
public enum ArmGuestRunWord: Int, Sendable {
  case x0 = 0
  case x1, x2, x3, x4, x5, x6, x7, x8, x9, x10
  case x11, x12, x13, x14, x15, x16, x17, x18, x19, x20
  case x21, x22, x23, x24, x25, x26, x27, x28, x29, x30
  /// Guest SP_EL0.
  case spEL0
  /// Guest SP_EL1.
  case spEL1
  /// Guest program counter used by the entry's `eret`.
  case exceptionLink
  /// Guest exception state used by the entry's `eret`.
  case savedProgramState
  /// HCR_EL2 value in force while the guest runs.
  case hypervisorControl
  /// ESR_EL2 captured for a synchronous exit, zero for an asynchronous exit.
  case exceptionSyndrome
  /// FAR_EL2 captured for a synchronous exit, zero for an asynchronous exit.
  case faultAddress
  /// HPFAR_EL2 captured for a synchronous exit, zero for an asynchronous exit.
  case hypervisorFaultAddress
  /// Private lower-EL vector-slot number that ended the run.
  case exitSlot

  /// Number of qwords in one run-state block.
  public static let count = ArmGuestRunWord.exitSlot.rawValue + 1
  /// Number of bytes in one run-state block.
  public static let byteCount = count * 8

  /// General-register word `index`, where `index` is the architectural x
  /// register number. Nil outside x0...x30.
  @_semantics("tarwin.context.any")
  public static func generalRegister(_ index: Int) -> ArmGuestRunWord? {
    guard (0...30).contains(index) else { return nil }
    return ArmGuestRunWord(rawValue: index)
  }

  /// Byte offset of this word in the run-state block.
  @_semantics("tarwin.context.any")
  public var byteOffset: Int { rawValue * 8 }
}

/// HCR_EL2 bits that decide whether `tarwin_aarch64_guest_run` can enter an
/// AArch64 guest without disturbing Tarwin's EL2&0 host regime.
public enum ArmGuestHypervisorControl {
  /// EL2 is executing in the EL2&0 regime. It must remain set both before
  /// and during the guest run.
  public static let e2h: UInt64 = 1 << 34
  /// AArch64 rather than AArch32 execution at lower exception levels.
  public static let rw: UInt64 = 1 << 31
  /// Trap-general exceptions to EL2. This bit is set in the host regime and
  /// must be clear in the guest value; setting it for the guest would route
  /// the host's own lower-EL regime back into the wrong hypervisor state.
  public static let tge: UInt64 = 1 << 27

  /// Whether `value` is an HCR_EL2 the entry assembly admits: E2H and RW
  /// set, TGE clear. Other routing bits remain hypervisor policy.
  @_semantics("tarwin.context.any")
  public static func admitsGuest(_ value: UInt64) -> Bool {
    value & e2h != 0 && value & rw != 0 && value & tge == 0
  }
}

/// SPSR_EL2 fields that decide whether a guest entry state names an
/// implemented lower exception level.
public enum ArmGuestSavedProgramState {
  /// Illegal-exception-return state.
  public static let illegalState: UInt64 = 1 << 20
  /// Low exception-level mode mask.
  public static let modeMask: UInt64 = 0xf
  /// AArch64 EL0.
  public static let el0: UInt64 = 0
  /// AArch64 EL1t.
  public static let el1t: UInt64 = 4
  /// AArch64 EL1h.
  public static let el1h: UInt64 = 5

  /// Whether `value` names an implemented AArch64 guest exception level:
  /// EL1h, EL1t or EL0, with bit 4 and IL clear. The entry deliberately does
  /// not implement AArch32 or malformed exception-return state.
  @_semantics("tarwin.context.any")
  public static func admitsGuest(_ value: UInt64) -> Bool {
    guard value & illegalState == 0, value & (1 << 4) == 0 else { return false }
    let mode = value & modeMask
    return mode == el0 || mode == el1t || mode == el1h
  }
}

/// Validate the state shape independently of a machine boundary. Word count
/// and HCR/SPSR admission match the assembly routine exactly; alignment of a
/// concrete pointer is checked by the freestanding wrapper before entry.
@_semantics("tarwin.context.any")
public func armGuestRunStateAdmits(
  wordCount: Int, hypervisorControl: UInt64, savedProgramState: UInt64
) -> Bool {
  wordCount == ArmGuestRunWord.count
    && ArmGuestHypervisorControl.admitsGuest(hypervisorControl)
    && ArmGuestSavedProgramState.admitsGuest(savedProgramState)
}

/// The lower-EL vector slot that ended a guest run. These are architectural
/// vector positions in the private guest-exit table, not a dense public
/// interrupt enumeration.
public enum ArmGuestExitSlot: UInt64, Equatable, Sendable {
  /// Synchronous exception taken from the guest.
  case synchronous = 8
  /// IRQ taken while the guest was running.
  case irq = 9
  /// FIQ taken while the guest was running.
  case fiq = 10
  /// SError taken while the guest was running.
  case serror = 11

  /// Whether the exception syndrome and address words carry architectural
  /// evidence for this exit. Asynchronous exits deliberately zero them.
  @_semantics("tarwin.context.any")
  public var carriesSyndrome: Bool { self == .synchronous }
}

/// Exact machine evidence produced when a guest run exits. The register
/// words remain in the caller's run-state block; this value names the class
/// and copies the syndrome triple so the hypervisor cannot mistake an
/// asynchronous exit for a synchronous zero syndrome.
public struct ArmGuestExit: Equatable, Sendable {
  public let slot: ArmGuestExitSlot
  public let exceptionSyndrome: UInt64
  public let faultAddress: UInt64
  public let hypervisorFaultAddress: UInt64

  @_semantics("tarwin.context.any")
  public init(
    slot: ArmGuestExitSlot, exceptionSyndrome: UInt64,
    faultAddress: UInt64, hypervisorFaultAddress: UInt64
  ) {
    self.slot = slot
    self.exceptionSyndrome = exceptionSyndrome
    self.faultAddress = faultAddress
    self.hypervisorFaultAddress = hypervisorFaultAddress
  }
}

/// What one call to the guest-entry primitive came to.
public enum ArmGuestRunOutcome: Equatable, Sendable {
  /// The machine or supplied entry state did not satisfy the architectural
  /// preconditions; no guest instruction ran and the state block is unchanged.
  case refused
  /// The guest ran and control returned through the private exit vector. The
  /// state block now holds the interrupted guest state.
  case exited(ArmGuestExit)
  /// The primitive or state memory produced a value outside its architectural
  /// contract. This is composition or memory corruption evidence, never a
  /// guest exit that may be resumed.
  case malformed
}

/// Decode the primitive's return word and the syndrome words written into a
/// state block. Keeping this pure makes the assembly contract testable on
/// every host while the freestanding wrapper remains a single direct call.
@_semantics("tarwin.context.any")
public func armGuestRunOutcome(
  returnWord: UInt64, exitSlot: UInt64, exceptionSyndrome: UInt64,
  faultAddress: UInt64, hypervisorFaultAddress: UInt64
) -> ArmGuestRunOutcome {
  switch returnWord {
  case 0:
    return .refused
  case 1:
    guard let slot = ArmGuestExitSlot(rawValue: exitSlot) else { return .malformed }
    return .exited(
      ArmGuestExit(
        slot: slot, exceptionSyndrome: exceptionSyndrome,
        faultAddress: faultAddress, hypervisorFaultAddress: hypervisorFaultAddress))
  default:
    return .malformed
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_guest_run")
  @_semantics("tarwin.context.any")
  private func guestRun(_ state: UnsafeMutablePointer<UInt64>) -> UInt64

  /// Run the AArch64 guest described by `state` until the next trapped guest
  /// exception or enabled host interrupt ends the run.
  ///
  /// The caller runs at EL2h in Tarwin's VHE host regime with every DAIF
  /// exception masked. It has already published the stage-two translation,
  /// virtual interrupt controller and EL1 system registers the guest is
  /// admitted with. TPIDR_EL1 must name this CPU's installed per-CPU block:
  /// the entry and exit paths run the branch-history overwrite selected by
  /// its speculation word. Floating-point, vector, memory-tagging,
  /// pointer-authentication and guarded-control-stack guest state are the
  /// hypervisor's to switch around this primitive.
  ///
  /// A `.refused` outcome means the state shape, current machine state or
  /// assembly admission checks failed before any guest instruction ran. An
  /// `.exited` outcome means every word of `state` was written back and the
  /// returned value classifies the exit. The routine performs no allocation
  /// and never copies the register block.
  // Invariant: The guard proves `state` has exactly the block shape before
  // the assembly routine reads or writes those words. The caller of this
  // `@unsafe` function owns the pinned block, has interrupts masked and has
  // established the EL2/stage-two/hypervisor register contract documented
  // above.
  @_semantics("tarwin.context.any")
  @unsafe public func armRunGuest(state: UnsafeMutableBufferPointer<UInt64>) -> ArmGuestRunOutcome {
    guard let base = state.baseAddress, UInt(bitPattern: base) & 7 == 0,
      armGuestRunStateAdmits(
        wordCount: state.count,
        hypervisorControl: unsafe state[ArmGuestRunWord.hypervisorControl.rawValue],
        savedProgramState: unsafe state[ArmGuestRunWord.savedProgramState.rawValue])
    else { return .refused }
    let returnWord = unsafe guestRun(base)
    return unsafe armGuestRunOutcome(
      returnWord: returnWord,
      exitSlot: state[ArmGuestRunWord.exitSlot.rawValue],
      exceptionSyndrome: state[ArmGuestRunWord.exceptionSyndrome.rawValue],
      faultAddress: state[ArmGuestRunWord.faultAddress.rawValue],
      hypervisorFaultAddress: state[ArmGuestRunWord.hypervisorFaultAddress.rawValue])
  }
#endif
