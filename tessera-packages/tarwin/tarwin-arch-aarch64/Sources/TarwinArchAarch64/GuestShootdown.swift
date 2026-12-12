import KCore

/// Cross-CPU invalidation of AArch64 guest translation state.
///
/// AArch64 stage-two broadcast TLB operations are scoped to the VM context
/// installed in VTTBR_EL2 on the CPU that executes them. Unlike rv64
/// HFENCE.GVMA or Intel INVEPT, the instruction does not carry a VMID operand.
/// This file therefore admits both the exact translations to retire and the
/// exact stage-two context in which the operation must execute. The ordinary
/// remote routine never coerces a target whose VTCR_EL2/VTTBR_EL2 does not
/// already name that context; it publishes a context mismatch. A separate
/// quiesced-CPU routine exists for VMID retirement: the composition proves no
/// guest entry or stage-two publication can interpose, and the primitive then
/// saves, temporarily installs, uses and restores the exact register pair.
///
/// VMID zero is not malformed here. It is architecturally valid on AArch64
/// and, because no VMID is encoded in these instructions, zero is not the
/// wildcard ambiguity that rv64's rs2=x0 encoding has. Uniqueness and lifetime
/// of every VMID remain composition policy.

/// The exact stage-two translation context a guest shootdown must run under.
/// The root and VMID are retained as one VTTBR_EL2 identity because matching
/// only the VMID would accept a CPU running a different root under a reused or
/// misallocated identifier; matching the raw control as well prevents a
/// width or descriptor-regime transition from being mistaken for the earlier
/// translation namespace.
public struct ArmGuestTranslationContext: Equatable, Sendable {
  public let control: ArmStage2TranslationControl
  public let physicalRoot: UInt64
  public let vmid: UInt16
  public let vttbr: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    control: ArmStage2TranslationControl, physicalRoot: UInt64, vmid: UInt16
  ) {
    guard let vttbr = armStage2VTTBRValue(
      physicalRoot: physicalRoot, vmid: vmid, control: control)
    else { return nil }
    self.control = control
    self.physicalRoot = physicalRoot
    self.vmid = vmid
    self.vttbr = vttbr
  }

  /// Whether range operands use the LPA2 IPA[52:16] base encoding. This is
  /// derived from the exact descriptor regime rather than admitted as an
  /// independent fact that could contradict VTCR_EL2.DS.
  @_semantics("tarwin.context.any")
  public var usesLPA2RangeBase: Bool { control.format == .bits52 }
}

/// The guest translations an edit or identifier-retirement step asks one CPU
/// to invalidate. `leafOnly` has the same meaning as in the underlying
/// invalidation plan: it is exact only when no cached table descriptor needs
/// to be removed. `.context` is the VMALLS12E1IS form and covers both stages
/// of the VM context; it is required for context-shape changes and VMID
/// retirement where no smaller extent is a proof of retirement.
public enum ArmGuestShootdownExtent: Equatable, Sendable {
  case pages(startIPA: UInt64, endIPA: UInt64, leafOnly: Bool)
  case context
}

/// One admitted guest shootdown. Validation is whole-request and fail-closed:
/// the extent must be exactly representable inside the context's input width,
/// and optional range instructions are used only when machine evidence says
/// they are implemented. Without that evidence the same extent is covered by
/// the mandatory single-page broadcast forms; absence of TLBIRANGE is never a
/// license to skip or round part of the range.
public struct ArmGuestShootdown: Equatable, Sendable {
  public let extent: ArmGuestShootdownExtent
  public let context: ArmGuestTranslationContext
  public let rangeInstructionsAvailable: Bool

  @_semantics("tarwin.context.any")
  public init?(
    _ extent: ArmGuestShootdownExtent,
    context: ArmGuestTranslationContext,
    rangeInstructionsAvailable: Bool
  ) {
    if case .pages(let startIPA, let endIPA, let leafOnly) = extent {
      guard ArmStage2TlbiInvalidationPlan(
        startIPA: startIPA, endIPA: endIPA,
        inputAddressBits: context.control.inputAddressBits,
        leafOnly: leafOnly,
        rangeInstructionsAvailable: rangeInstructionsAvailable,
        usesLPA2RangeBase: context.usesLPA2RangeBase) != nil
      else { return nil }
    }
    self.extent = extent
    self.context = context
    self.rangeInstructionsAvailable = rangeInstructionsAvailable
  }

  /// Admit a shootdown using machine-wide processor evidence. TLBIRANGE is
  /// optional, so a supported machine without it still admits the exact
  /// extent through the single-page fallback. An empty or unsupported machine
  /// has no answer at all.
  @_semantics("tarwin.context.any")
  public init?(
    _ extent: ArmGuestShootdownExtent,
    context: ArmGuestTranslationContext,
    machine: ArmProcessorSetFeatures
  ) {
    guard machine.supportsTarwin else { return nil }
    self.init(
      extent, context: context,
      rangeInstructionsAvailable: machine.featureIsMachineWide(.tlbiRange))
  }

  /// A fresh execution plan for a page extent. The value is regenerated for
  /// each CPU rather than shared mutable state crossing a remote call. Nil is
  /// impossible after admission for `.pages` and means only that the caller
  /// asked for a plan of the whole-context form.
  @_semantics("tarwin.context.any")
  public func invalidationPlan() -> ArmStage2TlbiInvalidationPlan? {
    guard case .pages(let startIPA, let endIPA, let leafOnly) = extent else { return nil }
    return ArmStage2TlbiInvalidationPlan(
      startIPA: startIPA, endIPA: endIPA,
      inputAddressBits: context.control.inputAddressBits,
      leafOnly: leafOnly,
      rangeInstructionsAvailable: rangeInstructionsAvailable,
      usesLPA2RangeBase: context.usesLPA2RangeBase)
  }
}

/// Exact outcome of running one admitted shootdown on a CPU. Failure cases
/// are distinct because composition handles them differently: a context
/// mismatch means this CPU never started the architectural invalidation,
/// while an instruction-incomplete result means earlier broadcast steps may
/// already have happened and the safe retry is the whole admitted extent.
public enum ArmGuestShootdownOutcome: UInt64, Equatable, Sendable {
  case completed = 1
  case contextMismatch = 2
  case instructionIncomplete = 3
  /// A quiesced-CPU sequence could not make the requested context read back
  /// exactly. The prior context was restored before this outcome is reported.
  case contextInstallFailed = 4
  /// Restoring the prior VTCR_EL2/VTTBR_EL2 pair failed after a quiesced-CPU
  /// sequence. This is machine evidence worse than the invalidation result:
  /// the CPU cannot safely return to its interrupted hypervisor state.
  case contextRestoreFailed = 5

  @_semantics("tarwin.context.any")
  public var completed: Bool { self == .completed }
}

/// Pinned sender-owned state for one remote guest shootdown. The ordinary
/// remote-call idle bit proves only that the target routine returned; this
/// outcome word carries the architectural result. The target publishes it
/// before the remote call becomes idle, so a waiting sender acquires the exact
/// outcome after observing completion.
public struct ArmGuestShootdownRecord: ~Copyable, @unchecked Sendable {
  private static let pending: UInt64 = 0

  public let shootdown: ArmGuestShootdown
  private let outcomeWord = KernelAtomicUInt64(Self.pending)

  @_semantics("tarwin.context.any")
  public init(_ shootdown: ArmGuestShootdown) {
    self.shootdown = shootdown
  }

  /// Prepare the record for a new post. Sending first proves that the
  /// matching remote call is idle, so no target can still publish the previous
  /// outcome after this reset when the caller follows the pinning contract.
  @_semantics("tarwin.context.any")
  public borrowing func reset() {
    outcomeWord.storeRelaxed(Self.pending)
  }

  /// nil while no target has completed this post; otherwise the exact target
  /// outcome.
  @_semantics("tarwin.context.any")
  public borrowing func outcome() -> ArmGuestShootdownOutcome? {
    ArmGuestShootdownOutcome(rawValue: outcomeWord.loadAcquire())
  }

  @_semantics("tarwin.context.any")
  internal borrowing func publish(_ outcome: ArmGuestShootdownOutcome) {
    outcomeWord.storeRelease(outcome.rawValue)
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Whether this CPU currently has the exact control/root/VMID identity the
  /// shootdown was admitted for. The pair is machine evidence only; this
  /// primitive never writes the context because doing so underneath a running
  /// or half-published hypervisor context would be a composition violation.
  @_semantics("tarwin.context.any")
  public func armGuestTranslationContextIsInstalled(
    _ context: ArmGuestTranslationContext
  ) -> Bool {
    armReadStage2TranslationControlRaw() == context.control.rawValue
      && armReadStage2RootRaw() == context.vttbr
  }

  /// Run `shootdown` on this CPU. The exact context is checked before and
  /// after the architectural operations. `.instructionIncomplete` means the
  /// extent may be partially invalidated and must be retried whole; partial
  /// over-invalidation is safe, but treating it as completion is not.
  @_semantics("tarwin.context.any")
  public func armRunGuestShootdown(
    _ shootdown: ArmGuestShootdown
  ) -> ArmGuestShootdownOutcome {
    guard armGuestTranslationContextIsInstalled(shootdown.context) else {
      return .contextMismatch
    }

    let instructionsCompleted: Bool
    switch shootdown.extent {
    case .context:
      instructionsCompleted = armInvalidateStage2(
        .vmalls12e1is, ipa: 0,
        inputAddressBits: shootdown.context.control.inputAddressBits)
    case .pages:
      guard var plan = shootdown.invalidationPlan() else {
        return .instructionIncomplete
      }
      instructionsCompleted = armInvalidateStage2Plan(&plan)
    }
    guard instructionsCompleted else { return .instructionIncomplete }
    return armGuestTranslationContextIsInstalled(shootdown.context)
      ? .completed : .contextMismatch
  }

  /// Write one raw stage-two control/root pair through a neutral zero root,
  /// then prove exact readback. The zero intermediate prevents a width change
  /// from interpreting the other side's VMID bits during the transition. This
  /// helper is valid only on a CPU quiesced for guest entry and stage-two
  /// publication; it deliberately does not validate foreign raw state because
  /// restoration must reproduce even a non-Tarwin predecessor bit for bit.
  @_semantics("tarwin.context.any")
  private func armWriteQuiescedStage2Context(control: UInt64, root: UInt64) -> Bool {
    armWriteStage2RootRawForContextSwitch(0)
    armWriteStage2TranslationControlRawForContextSwitch(control)
    armWriteStage2RootRawForContextSwitch(root)
    return armReadStage2TranslationControlRaw() == control && armReadStage2RootRaw() == root
  }

  /// Run `shootdown` on a CPU the composition has quiesced for all guest
  /// entry and stage-two publication. The previous raw register pair is saved,
  /// the admitted context is installed solely so the current-VMID architectural
  /// operations name the intended VMID, and the previous pair is restored bit
  /// for bit before the result is reported. Interrupts must remain masked for
  /// the sequence; the remote-call drain satisfies that rule.
  @_semantics("tarwin.context.any")
  public func armRunQuiescedGuestShootdown(
    _ shootdown: ArmGuestShootdown
  ) -> ArmGuestShootdownOutcome {
    let previousControl = armReadStage2TranslationControlRaw()
    let previousRoot = armReadStage2RootRaw()
    guard armWriteQuiescedStage2Context(
      control: shootdown.context.control.rawValue, root: shootdown.context.vttbr)
    else {
      return armWriteQuiescedStage2Context(control: previousControl, root: previousRoot)
        ? .contextInstallFailed : .contextRestoreFailed
    }
    let outcome = armRunGuestShootdown(shootdown)
    guard armWriteQuiescedStage2Context(control: previousControl, root: previousRoot) else {
      return .contextRestoreFailed
    }
    return outcome
  }

  /// The remote-call routine of a guest shootdown: run the record `argument`
  /// names on this CPU and publish its outcome before the queue marks the
  /// remote call idle. nil means the word names no record. A non-completion
  /// outcome is already visible through `ArmGuestShootdownRecord.outcome()`.
  // Invariant: The caller of this `@unsafe` function passes the argument word
  // of a call posted by `armSendGuestShootdown`, whose sender keeps the record
  // it names pinned and its shootdown unchanged until that call is idle,
  // which it is not before this routine returns.
  @_semantics("tarwin.context.any")
  @unsafe public func armServeGuestShootdown(
    argument: UInt64
  ) -> ArmGuestShootdownOutcome? {
    guard let record = unsafe UnsafePointer<ArmGuestShootdownRecord>(bitPattern: UInt(argument))
    else { return nil }
    let outcome = armRunGuestShootdown(unsafe record.pointee.shootdown)
    unsafe record.pointee.publish(outcome)
    return outcome
  }

  /// The quiesced-CPU remote-call routine of a guest shootdown. This entry
  /// point is for VMID retirement and other whole-machine invalidations whose
  /// target may not currently have the context installed. The composition
  /// selects it only for CPUs it has quiesced against guest entry and stage-two
  /// publication; the primitive saves and restores their raw context exactly.
  // Invariant: As for `armServeGuestShootdown`; additionally the queue owner
  // is quiesced as required by `armRunQuiescedGuestShootdown` for the whole
  // remote routine.
  @_semantics("tarwin.context.any")
  @unsafe public func armServeQuiescedGuestShootdown(
    argument: UInt64
  ) -> ArmGuestShootdownOutcome? {
    guard let record = unsafe UnsafePointer<ArmGuestShootdownRecord>(bitPattern: UInt(argument))
    else { return nil }
    let outcome = armRunQuiescedGuestShootdown(unsafe record.pointee.shootdown)
    unsafe record.pointee.publish(outcome)
    return outcome
  }

  /// Ask the CPU that owns `queue` to run `record`: clear its outcome, post
  /// `call` under the composition's `routine` word and, when the queue was
  /// empty, send that CPU the remote-call SGI. The invalidation is complete
  /// on the target only when the call is idle again and the outcome is
  /// `.completed`; a sender that waits must keep answering calls made to its
  /// own CPU. false means `call` is still posted from an earlier use or the
  /// IPI could not be sent.
  // Invariant: The caller of this `@unsafe` function keeps `record` and
  // `call` pinned, and the record's shootdown unchanged, until `call` is idle
  // again; `queue` is the one the CPU whose GIC affinity is `affinity` drains
  // with `armServeGuestShootdown` for `routine`.
  @_semantics("tarwin.context.any")
  @unsafe public func armSendGuestShootdown(
    _ record: UnsafePointer<ArmGuestShootdownRecord>,
    call: UnsafeMutablePointer<KernelRemoteCall>,
    queue: borrowing KernelRemoteCallQueue, routine: UInt64,
    affinity: ArmGICAffinity, rangeSelectorsSupported: Bool
  ) -> Bool {
    guard unsafe call.pointee.isIdle() else { return false }
    unsafe record.pointee.reset()
    switch unsafe queue.post(call, routine: routine, argument: UInt64(UInt(bitPattern: record))) {
    case .busy: return false
    case .queued(let interruptTarget):
      guard interruptTarget else { return true }
      return armSendKernelIPI(
        .remoteCall, to: affinity, rangeSelectorsSupported: rangeSelectorsSupported)
    }
  }
#endif
