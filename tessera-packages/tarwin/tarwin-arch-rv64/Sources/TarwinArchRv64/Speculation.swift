/// Process-boundary prediction policy for Tarwin §25.8.
///
/// Job identities are kernel object identifiers, so zero is never valid
/// evidence that two threads share a job. Unknown or malformed identities are
/// treated as a boundary: the conservative result costs one overwrite, while
/// a false negative can leak branch-prediction state across mutually
/// distrusting processes. "Share a job" means the same job object, not merely
/// a common ancestor in the job tree; every process otherwise shares the root
/// job and the mitigation would never run.
@_semantics("tarwin.context.any")
public func rvProcessPredictionBarrierRequired(fromJob: UInt64, toJob: UInt64) -> Bool {
  if fromJob == 0 || toJob == 0 { return true }
  return fromJob != toJob
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_context_switch_process")
  @_semantics("tarwin.context.any")
  private func rvContextSwitchProcess(_ save: UInt64, _ restore: UInt64)

  /// Switch machine contexts across a process boundary when the two owning
  /// jobs differ. The architecture layer cannot know job membership, so the
  /// caller supplies both job object identifiers and remains responsible for
  /// choosing the matching user root and ASID. The barrier form applies this
  /// hart's `RvEntrySpeculationControl` word, the one its admission resolved,
  /// so a hart that needs nothing at entry pays nothing here either.
  // Invariant: Passes the caller's two machine-context addresses unchanged to
  // the context switch after the same checks the plain switch makes; the
  // caller of this `@unsafe` function vouches that both are valid, pinned
  // context blocks, that `restore` is not running on another hart and that
  // tp holds this hart's installed control block.
  @_semantics("tarwin.context.any")
  @unsafe public func switchRv64MachineContextBetweenJobs(
    save: UInt64, restore: UInt64, fromJob: UInt64, toJob: UInt64
  ) {
    if rvProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) {
      precondition(save != 0 && save & UInt64(Rv64MachineContextLayout.alignment - 1) == 0)
      precondition(restore != 0 && restore & UInt64(Rv64MachineContextLayout.alignment - 1) == 0)
      rvContextSwitchProcess(save, restore)
    } else {
      unsafe switchRv64MachineContext(save: save, restore: restore)
    }
  }
#endif

// MARK: - User-to-kernel mitigation (Tarwin §18.4, §25.8)

/// The per-CPU word the trap entry reads at `Rv64PerCPULayout.speculation`.
/// Bits 15:0 are the iterations of the branch-history loop and bits 31:16 the
/// depth of the return-stack overwrite; every other bit is zero. The value
/// has no public raw initializer: only the forms below exist, so a
/// composition cannot publish a word the entry would interpret differently.
///
/// RISC-V has no instruction or control register that clears or restricts
/// predictor state, and no identification field by which a hart states that
/// it is not exposed. Both forms are therefore instruction sequences, and
/// which one a hart gets comes only from the model table.
public struct RvEntrySpeculationControl: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  private init(rawValue: UInt64) { self.rawValue = rawValue }

  /// The train's table records that this model predicts nothing across the
  /// boundary; the entry does nothing.
  public static let none = Self(rawValue: 0)

  /// Overwrite the branch history with `branchHistoryIterations` iterations
  /// of two taken branches each, and the return-address stack with
  /// `returnStackDepth` calls that are never returned from. A form that
  /// overwrites nothing is not a mitigation and is refused; `none` is the
  /// only way to say that nothing is needed.
  @_semantics("tarwin.context.any")
  public static func overwrite(branchHistoryIterations: UInt16, returnStackDepth: UInt16) -> Self? {
    guard branchHistoryIterations != 0 || returnStackDepth != 0 else { return nil }
    return Self(rawValue: UInt64(branchHistoryIterations) | UInt64(returnStackDepth) << 16)
  }

  /// The form for a hart whose predictor sizes nobody has published: longer
  /// than the history and deeper than the return stack of every model in the
  /// aarch64 and x64 halves of the table. It is also what a control block
  /// holds until the composition publishes the hart's admitted word, so a
  /// hart that enters user mode before admission is over-mitigated, never
  /// unmitigated.
  public static let unidentified = Self(rawValue: 256 | 64 << 16)

  @_semantics("tarwin.context.any")
  public var branchHistoryIterations: UInt16 { UInt16(truncatingIfNeeded: rawValue) }
  @_semantics("tarwin.context.any")
  public var returnStackDepth: UInt16 { UInt16(truncatingIfNeeded: rawValue >> 16) }
}

/// Why a hart cannot be given a conforming §25.8 user-to-kernel transition.
/// Section 1.4 rule 5 applies: such a hart is not supported, rather than run
/// with a weaker boundary.
public enum RvSpeculationRejection: UInt8, Equatable, Sendable {
  /// The vendor's models are not in the train's table. A commercial part has
  /// predictors whose sizes and sharing only its vendor can state.
  case unknownModel = 0
  /// The model executes speculatively past indirect branches whose targets
  /// another privilege level or process can train, and the architecture
  /// offers no way to discard those targets.
  case trainableIndirectTargets = 1
}

public enum RvSpeculationAdmission: Equatable, Sendable {
  case mitigated(RvEntrySpeculationControl)
  case unsupported(RvSpeculationRejection)
}

/// One row of the model table: `mvendorid`, optionally `marchid`, and what
/// the model needs at entry. A nil architecture matches every `marchid` of
/// the vendor.
public struct RvSpeculationModel: Equatable, Sendable {
  public let vendor: UInt64
  public let architecture: UInt64?
  public let admission: RvSpeculationAdmission

  @_semantics("tarwin.context.any")
  public func matches(_ identity: RvMachineIdentity) -> Bool {
    guard identity.vendor == vendor else { return false }
    if let architecture, architecture != identity.architecture { return false }
    return true
  }
}

/// The rv64 half of the table of CPU models and their required mitigations
/// that §25.8 says the kernel keeps, versioned with the train.
/// `tarwin-security` decides which mitigation classes a model requires; this
/// table holds what only the architecture package can know, the entry
/// sequence that implements them on each model, or that none can.
///
/// Rows are consulted in order and the first match wins. No commercial
/// vendor has a row: none has published speculation guidance for a part with
/// the mandatory column of section 5, so those harts are unsupported until a
/// row lands. Vendor zero is what the privileged architecture gives
/// non-commercial implementations, whose `marchid` values are the open-source
/// identifiers the RISC-V architecture registry assigns.
public enum RvSpeculationModelTable {
  public static let train: (year: UInt8, month: UInt8, revision: UInt8) = (26, 11, 1)
  public static let count = 3

  @_semantics("tarwin.context.any")
  public static func model(at index: Int) -> RvSpeculationModel? {
    @_semantics("tarwin.context.any")
    func open(_ architecture: UInt64?, _ admission: RvSpeculationAdmission) -> RvSpeculationModel {
      RvSpeculationModel(vendor: 0, architecture: architecture, admission: admission)
    }
    switch index {
    // BOOM and XiangShan: out of order, with branch-target buffers that are
    // neither tagged by privilege or address space nor clearable.
    case 0: return open(2, .unsupported(.trainableIndirectTargets))
    case 1: return open(25, .unsupported(.trainableIndirectTargets))
    // Every other non-commercial implementation, emulators included (QEMU
    // reports its own version as `marchid`, or zero): the security half's
    // row for vendor zero requires every mitigation class of all of them,
    // in-order cores and simulators too, and there is no identity to look
    // predictor sizes up by, so the longest sequences.
    case 2: return open(nil, .mitigated(.unidentified))
    default: return nil
    }
  }

  @_semantics("tarwin.context.any")
  public static func lookup(_ identity: RvMachineIdentity) -> RvSpeculationModel? {
    var index = 0
    while index < count {
      if let model = model(at: index), model.matches(identity) { return model }
      index += 1
    }
    return nil
  }
}

/// Resolve one hart's user-to-kernel mitigation from its machine identity.
/// Run with the identity of every hart: one unsupported hart makes the
/// machine unsupported (§5.1). A missing identity (`rvReadMachineIdentity`
/// returned nil) is not a model the table knows.
@_semantics("tarwin.context.any")
public func rvSpeculationAdmission(_ identity: RvMachineIdentity?) -> RvSpeculationAdmission {
  guard let identity, let model = RvSpeculationModelTable.lookup(identity) else {
    return .unsupported(.unknownModel)
  }
  return model.admission
}

/// Publish the word a hart's admission resolved in its control block, where
/// the trap entry and the process switch read it. Refused for a block that
/// is not a valid control block; the block keeps the word it had.
// Invariant: The guard proved a non-nil, aligned base and at least
// `Rv64PerCPULayout.minimumSize / 8` words, and the index written is a
// field of that layout. The caller of this `@unsafe` function vouches the
// block is a control block it initialized, and that the hart it belongs to
// either is the caller or has not started.
@_semantics("tarwin.context.any")
@unsafe public func publishRv64EntrySpeculation(
  _ words: UnsafeMutableBufferPointer<UInt64>, _ control: RvEntrySpeculationControl
) -> Bool {
  guard words.count >= Rv64PerCPULayout.minimumSize / 8,
    let base = words.baseAddress,
    Rv64PerCPULayout.validBlock(
      address: UInt64(UInt(bitPattern: base)), count: Rv64PerCPULayout.minimumSize)
  else { return false }
  unsafe words[Rv64PerCPULayout.speculation / 8] = control.rawValue
  return true
}
