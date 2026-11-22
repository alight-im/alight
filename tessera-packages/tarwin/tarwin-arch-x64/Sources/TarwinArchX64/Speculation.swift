/// Process-boundary prediction policy for Tarwin §25.8.
///
/// Job identities are kernel object identifiers, so zero is never valid
/// evidence that two threads share a job. Unknown or malformed identities are
/// treated as a boundary: the conservative result costs one IBPB, while a
/// false negative can leak branch-prediction state across mutually distrusting
/// processes. "Share a job" means the same job object, not merely a common
/// ancestor in the job tree; every process otherwise shares the root job and
/// the mitigation would never run.
@_semantics("tarwin.context.any")
public func x64ProcessPredictionBarrierRequired(fromJob: UInt64, toJob: UInt64) -> Bool {
  if fromJob == 0 || toJob == 0 { return true }
  return fromJob != toJob
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_context_switch_process")
  @_semantics("tarwin.context.any")
  private func x64ContextSwitchProcess(_ save: UInt64, _ restore: UInt64)

  /// Switch machine contexts across a process boundary when the two owning
  /// jobs differ. The caller supplies kernel object identities because the
  /// architecture layer cannot know job membership, and supplies machine-wide
  /// IBPB availability discovered from CPUID. When a boundary needs IBPB but
  /// the machine does not prove it, this function fails closed without
  /// switching; the scheduler must not place the incoming thread on this CPU
  /// under that evidence. CPUs whose model table proves that no barrier is
  /// required are outside this conservative primitive's availability contract.
  // Invariant: Forwards the two context addresses the caller of this
  // `@unsafe` function vouches for to the plain switch; nothing is
  // dereferenced here.
  @_semantics("tarwin.context.any")
  @unsafe public func switchX64MachineContextBetweenJobs(
    save: UInt64, restore: UInt64, fromJob: UInt64, toJob: UInt64,
    ibpbAvailable: Bool
  ) -> Bool {
    if x64ProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) {
      guard ibpbAvailable else { return false }
      x64ContextSwitchProcess(save, restore)
    } else {
      unsafe switchX64MachineContext(save: save, restore: restore)
    }
    return true
  }
#endif

// MARK: - User-to-kernel mitigations (Tarwin §18.4, §25.8)

/// The software sequence that overwrites the branch history buffer at entry.
public enum X64BranchHistoryClearing: UInt8, Equatable, Sendable {
  /// The CPU states it is not exposed, or clears history in hardware.
  case none = 0
  /// The vendor's short sequence, for cores before Alder Lake.
  case short = 1
  /// The vendor's long sequence. It covers every core the short one does.
  case long = 2
}

/// The IA32_PRED_CMD command written at entry on CPUs whose return
/// predictions can be trained from user mode.
public enum X64PredictorBarrier: UInt8, Equatable, Sendable {
  /// IBPB: every indirect and return prediction.
  case indirect = 0x01
  /// SBPB: the cheaper selective barrier.
  case selective = 0x80
}

/// The per-CPU word the exception-entry assembly reads at
/// `X64PerCPULayout.speculation`. The value has no public raw initializer:
/// only the forms below exist, so a composition cannot publish a word the
/// entry would interpret differently.
public struct X64EntrySpeculationControl: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  private init(rawValue: UInt64) { self.rawValue = rawValue }

  /// Hardware isolates the kernel's predictions from user training on this
  /// CPU; the entry does nothing.
  public static let none = Self(rawValue: 0)

  /// - Parameters:
  ///   - branchHistory: the clearing sequence to run.
  ///   - fillReturnStack: overwrite the return stack buffer.
  ///   - barrier: the predictor barrier to issue.
  ///   - boundaryControl: on CPUs without always-on IBRS, the IA32_SPEC_CTRL
  ///     values to load on entry from user mode and on return to it. The two
  ///     must differ; equal values need no switch and are refused.
  @_semantics("tarwin.context.any")
  public init?(
    branchHistory: X64BranchHistoryClearing = .none, fillReturnStack: Bool = false,
    barrier: X64PredictorBarrier? = nil,
    boundaryControl: (kernel: UInt16, user: UInt16)? = nil
  ) {
    var word: UInt64 = 0
    switch branchHistory {
    case .none: break
    case .short: word |= 1
    case .long: word |= 16
    }
    if fillReturnStack { word |= 2 }
    if let barrier { word |= 4 | UInt64(barrier.rawValue) << 24 }
    if let boundaryControl {
      guard boundaryControl.kernel != boundaryControl.user else { return nil }
      word |= 8 | UInt64(boundaryControl.kernel) << 32 | UInt64(boundaryControl.user) << 48
    }
    self.init(rawValue: word)
  }

  @_semantics("tarwin.context.any")
  public var branchHistory: X64BranchHistoryClearing {
    rawValue & 16 != 0 ? .long : rawValue & 1 != 0 ? .short : .none
  }
  @_semantics("tarwin.context.any")
  public var fillsReturnStack: Bool { rawValue & 2 != 0 }
  @_semantics("tarwin.context.any")
  public var barrier: X64PredictorBarrier? {
    rawValue & 4 != 0 ? X64PredictorBarrier(rawValue: UInt8(truncatingIfNeeded: rawValue >> 24)) : nil
  }
  @_semantics("tarwin.context.any")
  public var boundaryControl: (kernel: UInt16, user: UInt16)? {
    rawValue & 8 != 0
      ? (UInt16(truncatingIfNeeded: rawValue >> 32), UInt16(truncatingIfNeeded: rawValue >> 48))
      : nil
  }
}

/// IA32_SPEC_CTRL bits Tarwin sets.
public enum X64SpeculationControlBits {
  public static let ibrs: UInt64 = 1 << 0
  public static let rrsbaDisableSupervisor: UInt64 = 1 << 6
  public static let bhiDisableSupervisor: UInt64 = 1 << 10
}

/// Why a CPU cannot be given a conforming §25.8 user-to-kernel transition.
/// Section 1.4 rule 5 applies: such a CPU is not supported, rather than run
/// with a weaker boundary.
public enum X64SpeculationRejection: UInt8, Equatable, Sendable {
  /// The CPU does not state RDCL_NO: a load that faults on a supervisor page
  /// forwards its data under speculation, and Tarwin keeps the kernel mapped
  /// while user code runs.
  case speculativeFaultedLoads = 0
  /// No IBRS in any form: branch targets trained in user mode steer the
  /// kernel's indirect branches.
  case crossContextBranchTargets = 1
  /// The model's return predictions are trainable from user mode and the CPU
  /// (its microcode) offers no barrier that clears them.
  case returnPredictorBarrierMissing = 2
  /// Not a vendor, or an AMD family, whose exposure the train's table records.
  case unknownModel = 3
}

/// What one CPU needs, resolved by `x64SpeculationAdmission`.
public struct X64SpeculationPlan: Equatable, Sendable {
  /// The word for `X64PerCPULayout.speculation`.
  public let entry: X64EntrySpeculationControl
  /// The value IA32_SPEC_CTRL holds while the kernel runs. Written once at
  /// bring-up; the entry rewrites it only under `entry.boundaryControl`.
  public let speculationControl: UInt64
  /// Whether IA32_SPEC_CTRL exists on this CPU and must be written.
  public let writesSpeculationControl: Bool
  /// Set EFER.AIBRSE: AMD Automatic IBRS.
  public let automaticIBRS: Bool
  /// IBPB exists, so the process-to-process barrier can run on this CPU.
  public let processBarrierAvailable: Bool
}

public enum X64SpeculationAdmission: Equatable, Sendable {
  case mitigated(X64SpeculationPlan)
  case unsupported(X64SpeculationRejection)
}

/// One CPU's enumeration of its speculation controls. Every field is a raw
/// register; a leaf or MSR the CPU does not have is zero.
public struct X64SpeculationEvidence: Equatable, Sendable {
  public var identity: X64ProcessorIdentity
  /// CPUID.(7,0).EDX: bit 26 IBRS and IBPB, bit 29 IA32_ARCH_CAPABILITIES.
  public var structured0EDX: UInt32
  /// CPUID.(7,2).EDX: bit 2 RRSBA_CTRL, bit 4 BHI_CTRL.
  public var structured2EDX: UInt32
  /// IA32_ARCH_CAPABILITIES, or zero when CPUID does not enumerate it:
  /// bit 0 RDCL_NO, bit 1 IBRS_ALL, bit 20 BHI_NO.
  public var archCapabilities: UInt64
  /// CPUID.80000008H.EBX: bit 12 IBPB, bit 14 IBRS, bit 16 IBRS always on.
  public var extended8EBX: UInt32
  /// CPUID.80000021H.EAX: bit 8 Automatic IBRS, bit 27 SBPB, bit 28
  /// IBPB_BRTYPE, bit 29 SRSO_NO, bit 30 SRSO_USER_KERNEL_NO.
  public var extended21EAX: UInt32

  @_semantics("tarwin.context.any")
  public init(
    identity: X64ProcessorIdentity, structured0EDX: UInt32, structured2EDX: UInt32,
    archCapabilities: UInt64, extended8EBX: UInt32, extended21EAX: UInt32
  ) {
    self.identity = identity
    self.structured0EDX = structured0EDX
    self.structured2EDX = structured2EDX
    self.archCapabilities = archCapabilities
    self.extended8EBX = extended8EBX
    self.extended21EAX = extended21EAX
  }
}

public enum X64SpeculationVendor: UInt8, Equatable, Sendable {
  case intel = 0
  case amd = 1
}

/// One row of the CPU-model table: a vendor, a display family and an
/// inclusive display-model range (every stepping).
public struct X64SpeculationModel: Equatable, Sendable {
  public let vendor: X64SpeculationVendor
  public let family: UInt32
  public let firstModel: UInt32
  public let lastModel: UInt32
  /// The software sequence the model needs when it has no hardware control.
  public let branchHistory: X64BranchHistoryClearing
  /// Return predictions can be trained from user mode (Retbleed, SRSO)
  /// unless the CPU enumerates otherwise.
  public let trainableReturns: Bool

  @_semantics("tarwin.context.any")
  public func matches(_ identity: X64ProcessorIdentity) -> Bool {
    x64SpeculationVendor(identity) == vendor && identity.family == family
      && identity.model >= firstModel && identity.model <= lastModel
  }
}

@_semantics("tarwin.context.any")
public func x64SpeculationVendor(_ identity: X64ProcessorIdentity) -> X64SpeculationVendor? {
  // "GenuineIntel" and "AuthenticAMD" in EBX, EDX, ECX order.
  switch (identity.vendorEBX, identity.vendorEDX, identity.vendorECX) {
  case (0x756e_6547, 0x4965_6e69, 0x6c65_746e): return .intel
  case (0x6874_7541, 0x6974_6e65, 0x444d_4163): return .amd
  default: return nil
  }
}

/// The x64 half of the table of CPU models and their required mitigations
/// that §25.8 says the kernel keeps, versioned with the train.
/// `tarwin-security` decides which mitigation classes a model requires; this
/// table holds what only the architecture package can know, the entry
/// sequence each model needs. Intel rows record which published
/// branch-history sequence a core needs when it enumerates neither BHI_NO
/// nor BHI_CTRL; AMD rows record the families whose return predictions are
/// trainable from user mode. A model absent from the table is not assumed
/// safe: see `x64SpeculationAdmission`.
public enum X64SpeculationModelTable {
  public static let train: (year: UInt8, month: UInt8, revision: UInt8) = (26, 11, 1)
  public static let count = 24

  @_semantics("tarwin.context.any")
  public static func model(at index: Int) -> X64SpeculationModel? {
    @_semantics("tarwin.context.any")
    func intel(_ model: UInt32, _ sequence: X64BranchHistoryClearing) -> X64SpeculationModel {
      X64SpeculationModel(
        vendor: .intel, family: 6, firstModel: model, lastModel: model, branchHistory: sequence,
        trainableReturns: false)
    }
    @_semantics("tarwin.context.any")
    func amd(_ family: UInt32, returns: Bool) -> X64SpeculationModel {
      X64SpeculationModel(
        vendor: .amd, family: family, firstModel: 0, lastModel: 0xff, branchHistory: .none,
        trainableReturns: returns)
    }
    switch index {
    case 0: return intel(0x55, .short)  // Skylake-X, Cascade Lake, Cooper Lake
    case 1: return intel(0x8e, .short)  // Kaby Lake, Whiskey Lake, Amber Lake
    case 2: return intel(0x9e, .short)  // Coffee Lake
    case 3: return intel(0xa5, .short)  // Comet Lake
    case 4: return intel(0xa6, .short)  // Comet Lake U
    case 5: return intel(0x7d, .short)  // Ice Lake client
    case 6: return intel(0x7e, .short)  // Ice Lake U
    case 7: return intel(0x6a, .short)  // Ice Lake server
    case 8: return intel(0x6c, .short)  // Ice Lake D
    case 9: return intel(0x8c, .short)  // Tiger Lake U
    case 10: return intel(0x8d, .short)  // Tiger Lake H
    case 11: return intel(0xa7, .short)  // Rocket Lake
    case 12: return intel(0x97, .long)  // Alder Lake
    case 13: return intel(0x9a, .long)  // Alder Lake P
    case 14: return intel(0xb7, .long)  // Raptor Lake
    case 15: return intel(0xba, .long)  // Raptor Lake P
    case 16: return intel(0xbf, .long)  // Raptor Lake S
    case 17: return intel(0x8f, .long)  // Sapphire Rapids
    case 18: return intel(0xcf, .long)  // Emerald Rapids
    case 19: return intel(0xaa, .long)  // Meteor Lake
    case 20: return amd(0x17, returns: true)  // Zen, Zen+, Zen 2
    case 21: return amd(0x19, returns: true)  // Zen 3, Zen 4
    case 22: return amd(0x1a, returns: false)  // Zen 5
    case 23: return intel(0xad, .long)  // Granite Rapids
    default: return nil
    }
  }

  @_semantics("tarwin.context.any")
  public static func lookup(_ identity: X64ProcessorIdentity) -> X64SpeculationModel? {
    var index = 0
    while index < count {
      if let model = model(at: index), model.matches(identity) { return model }
      index += 1
    }
    return nil
  }
}

/// Resolve one CPU's user-to-kernel mitigations from its own enumeration.
/// Run on (or with the registers of) every CPU: hybrid systems resolve a
/// different plan per core, and one unsupported core makes the machine
/// unsupported (§5.1).
///
/// Order of evidence for each mitigation: the CPU's statement that it is not
/// exposed, then its hardware control, then the model table. An Intel model
/// the table does not know gets the long sequence, which covers every
/// published core; an AMD family the table does not know is refused, because
/// nothing bounds what its return predictor needs.
@_semantics("tarwin.context.any")
public func x64SpeculationAdmission(_ evidence: X64SpeculationEvidence) -> X64SpeculationAdmission {
  guard let vendor = x64SpeculationVendor(evidence.identity) else {
    return .unsupported(.unknownModel)
  }
  let row = X64SpeculationModelTable.lookup(evidence.identity)
  var control: UInt64 = 0
  var history = X64BranchHistoryClearing.none
  var fill = false
  var barrier: X64PredictorBarrier?
  var boundary: (kernel: UInt16, user: UInt16)?
  var automatic = false
  var writesControl = false
  let processBarrier: Bool

  switch vendor {
  case .intel:
    let capabilities = evidence.structured0EDX >> 29 & 1 != 0 ? evidence.archCapabilities : 0
    guard capabilities & 1 != 0 else { return .unsupported(.speculativeFaultedLoads) }
    guard evidence.structured0EDX >> 26 & 1 != 0 else {
      return .unsupported(.crossContextBranchTargets)
    }
    writesControl = true
    processBarrier = true
    if evidence.structured2EDX >> 2 & 1 != 0 {
      // No retpolines: returns must not fall back to indirect predictions.
      control |= X64SpeculationControlBits.rrsbaDisableSupervisor
    }
    if capabilities >> 20 & 1 == 0 {  // not BHI_NO
      if evidence.structured2EDX >> 4 & 1 != 0 {
        control |= X64SpeculationControlBits.bhiDisableSupervisor
      } else {
        history = row?.branchHistory == .short ? .short : .long
      }
    }
    if capabilities >> 1 & 1 != 0 {  // IBRS_ALL: enhanced IBRS, set once
      control |= X64SpeculationControlBits.ibrs
    } else {
      // Legacy IBRS guards only while set after the entry and does not
      // cover returns.
      boundary = (UInt16(control | X64SpeculationControlBits.ibrs), 0)
      control |= X64SpeculationControlBits.ibrs
      fill = true
    }
  case .amd:
    guard let row else { return .unsupported(.unknownModel) }
    let ibpb = evidence.extended8EBX >> 12 & 1 != 0
    processBarrier = ibpb
    if evidence.extended21EAX >> 8 & 1 != 0 {
      automatic = true
    } else if evidence.extended8EBX >> 14 & 1 != 0 {
      writesControl = true
      control |= X64SpeculationControlBits.ibrs
      if evidence.extended8EBX >> 16 & 1 == 0 {  // not always-on
        boundary = (UInt16(X64SpeculationControlBits.ibrs), 0)
        fill = true
      }
    } else {
      return .unsupported(.crossContextBranchTargets)
    }
    let returnsSafe = evidence.extended21EAX >> 29 & 3 != 0  // SRSO_NO or SRSO_USER_KERNEL_NO
    if row.trainableReturns && !returnsSafe {
      if evidence.extended21EAX >> 27 & 1 != 0 {
        barrier = .selective
      } else if ibpb && (evidence.extended21EAX >> 28 & 1 != 0 || evidence.identity.family < 0x19) {
        // Before Zen 3 IBPB clears every prediction; from Zen 3 only with
        // the microcode that enumerates IBPB_BRTYPE.
        barrier = .indirect
      } else {
        return .unsupported(.returnPredictorBarrierMissing)
      }
    }
  }
  guard
    let entry = X64EntrySpeculationControl(
      branchHistory: history, fillReturnStack: fill, barrier: barrier, boundaryControl: boundary)
  else { return .unsupported(.crossContextBranchTargets) }
  return .mitigated(
    X64SpeculationPlan(
      entry: entry, speculationControl: control, writesSpeculationControl: writesControl,
      automaticIBRS: automatic, processBarrierAvailable: processBarrier))
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read the executing CPU's speculation enumeration. A leaf beyond the
  /// CPU's maximum reads as zero, which every decision above treats as
  /// "not stated".
  // Invariant: `row` is a local four-word `InlineArray` that lives for the
  // whole closure, bound to its own element type; `x64ReadCPUID` writes
  // exactly four words into it, and `index` is 0 or 3 at every call.
  @_semantics("tarwin.context.any")
  public func x64ReadSpeculationEvidence() -> X64SpeculationEvidence? {
    guard let identity = x64ReadProcessorIdentity() else { return nil }
    @_semantics("tarwin.context.any")
    func register(_ leaf: UInt32, _ subleaf: UInt32, _ index: Int) -> UInt32 {
      var row = InlineArray<4, UInt32>(repeating: 0)
      return withUnsafeMutableBytes(of: &row) { raw in
        let words = unsafe raw.bindMemory(to: UInt32.self)
        return unsafe x64ReadCPUID(leaf: leaf, subleaf: subleaf, into: words) ? words[index] : 0
      }
    }
    let structured0EDX = register(7, 0, 3)
    // Subleaf 2 exists only when subleaf 0 reports at least two subleaves.
    let structured2EDX = register(7, 0, 0) >= 2 ? register(7, 2, 3) : 0
    let extendedMaximum = register(0x8000_0000, 0, 0)
    return X64SpeculationEvidence(
      identity: identity, structured0EDX: structured0EDX, structured2EDX: structured2EDX,
      // The MSR exists exactly when CPUID enumerates it; reading it
      // otherwise would fault.
      archCapabilities: structured0EDX >> 29 & 1 != 0 ? x64MSR(0x10a) : 0,
      extended8EBX: extendedMaximum >= 0x8000_0008 ? register(0x8000_0008, 0, 1) : 0,
      extended21EAX: extendedMaximum >= 0x8000_0021 ? register(0x8000_0021, 0, 0) : 0)
  }

  /// Load the executing CPU's static speculation controls. Run once per CPU
  /// at bring-up, before the per-CPU block carrying `plan.entry` is
  /// published and before user code can run on it.
  @_semantics("tarwin.context.any")
  public func x64ApplySpeculationPlan(_ plan: X64SpeculationPlan) {
    if plan.automaticIBRS {
      x64WriteMSR(0xc000_0080, x64MSR(0xc000_0080) | 1 << 21)  // EFER.AIBRSE
    }
    if plan.writesSpeculationControl { x64WriteMSR(0x48, plan.speculationControl) }
  }
#endif
