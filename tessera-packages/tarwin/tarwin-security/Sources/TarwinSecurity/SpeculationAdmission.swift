// Machine-wide admission of section 25.8: the kernel "applies the mitigations
// each CPU needs". This is the speculative-execution counterpart of
// `bootHardeningComplete`: one pass over every CPU's identity and the
// mitigations its bring-up reports active, against the running train's table.

/// One CPU's evidence: the identity the architecture package read from it and
/// the mitigation classes its bring-up path has put in force. `active` is
/// evidence from initialization, not a request.
public struct CpuSpeculationState: Equatable, Sendable {
  public let identifier: CpuModelIdentifier
  public let active: SpeculativeMitigations

  public init(identifier: CpuModelIdentifier, active: SpeculativeMitigations) {
    self.identifier = identifier
    self.active = active
  }
}

/// What the rest of the kernel owes an admitted machine. Every field is
/// machine-wide: a thread or virtual CPU migrates between cores, so a dynamic
/// boundary operation one core needs is kept on every core rather than
/// tracked per placement.
///
/// These are the obligations boot admission cannot retire by proving a
/// static machine state. Enhanced branch isolation is a persistent control
/// and user-index masking is a code discipline, so neither appears here;
/// admission has already refused a CPU on which either is absent. The fields
/// below are the operations or placement rules each later boundary must
/// continue to apply.
public struct MachineSpeculationPolicy: Equatable, Sendable {
  /// Issue the predictor barrier when switching between processes that do
  /// not share a job.
  public let processPredictorBarrier: Bool
  /// Hardware threads of one core run threads of the same job or idle.
  public let coreScheduling: Bool
  /// Clear branch history, or perform the architecture's exact equivalent,
  /// when control enters the kernel from user mode.
  public let branchHistoryClearOnUserEntry: Bool
  /// Fill the return stack, or perform the architecture's exact equivalent,
  /// at the user-to-kernel boundary.
  public let returnStackFillOnUserEntry: Bool
  /// Perform the model's full predictor and buffer flush before entering a
  /// guest.
  public let guestEntryFlush: Bool
  /// Perform the model's full predictor and buffer flush after leaving a
  /// guest before host state or another guest can run.
  public let guestExitFlush: Bool

  /// Construct a complete machine policy. There are no default relaxations:
  /// boot admission normally produces this value, and any test or port that
  /// constructs one must state every boundary obligation explicitly.
  public init(
    processPredictorBarrier: Bool, coreScheduling: Bool,
    branchHistoryClearOnUserEntry: Bool,
    returnStackFillOnUserEntry: Bool,
    guestEntryFlush: Bool, guestExitFlush: Bool
  ) {
    self.processPredictorBarrier = processPredictorBarrier
    self.coreScheduling = coreScheduling
    self.branchHistoryClearOnUserEntry = branchHistoryClearOnUserEntry
    self.returnStackFillOnUserEntry = returnStackFillOnUserEntry
    self.guestEntryFlush = guestEntryFlush
    self.guestExitFlush = guestExitFlush
  }
}

/// One control transfer at which section 25.8 has a dynamic mitigation.
/// Static admission state is not represented here: a CPU that lacks it never
/// reached the transfer.
public enum SpeculationControlTransfer: Equatable, Sendable {
  /// A user thread entered the kernel.
  case userEntry
  /// The scheduler switches between two user processes. `sameJob` is the
  /// exact section 25.8 sharing test, not merely equality of process objects.
  case processSwitch(sameJob: Bool)
  /// The hypervisor is about to enter a guest virtual CPU.
  case guestEntry
  /// A guest virtual CPU has exited and control is returning to the host.
  case guestExit
}

/// The dynamic operations one transfer can owe. Guest entry and exit use the
/// same operation bit because section 25.8 names the same full predictor and
/// buffer flush in both directions; the transfer case, not a second bit,
/// says which edge is being completed.
public struct SpeculationTransferOperations: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// Branch-history clearing or the architecture's exact equivalent.
  public static let branchHistoryClear = Self(rawValue: 1 << 0)
  /// Return-stack filling or the architecture's exact equivalent.
  public static let returnStackFill = Self(rawValue: 1 << 1)
  /// IBPB, `sb` or the architecture's context-specific prediction barrier.
  public static let processPredictorBarrier = Self(rawValue: 1 << 2)
  /// The complete predictor and buffer flush the CPU vendor specifies for
  /// the guest boundary being crossed.
  public static let guestBufferFlush = Self(rawValue: 1 << 3)
}

/// The exact dynamic operations `policy` owes for `transfer`.
///
/// A process switch inside one job owes no predictor barrier even on a
/// machine that needs one across jobs: section 25.8 makes job membership the
/// sharing boundary. Core scheduling is deliberately absent here because it
/// is a placement rule, not an instruction sequence at the switch itself.
public func speculationTransferOperations(
  policy: MachineSpeculationPolicy, transfer: SpeculationControlTransfer
) -> SpeculationTransferOperations {
  var operations = SpeculationTransferOperations(rawValue: 0)
  switch transfer {
  case .userEntry:
    if policy.branchHistoryClearOnUserEntry { operations.insert(.branchHistoryClear) }
    if policy.returnStackFillOnUserEntry { operations.insert(.returnStackFill) }
  case .processSwitch(let sameJob):
    if !sameJob, policy.processPredictorBarrier {
      operations.insert(.processPredictorBarrier)
    }
  case .guestEntry:
    if policy.guestEntryFlush { operations.insert(.guestBufferFlush) }
  case .guestExit:
    if policy.guestExitFlush { operations.insert(.guestBufferFlush) }
  }
  return operations
}

/// Whether an architecture or scheduler port has completed every dynamic
/// operation a transfer owes. Extra architecture-required operations are
/// accepted; omitting a required operation is not a weaker or faster path
/// and the transfer must not proceed as an admitted one.
public func speculationTransferOperationsSatisfied(
  policy: MachineSpeculationPolicy, transfer: SpeculationControlTransfer,
  completed: SpeculationTransferOperations
) -> Bool {
  completed.isSuperset(of: speculationTransferOperations(policy: policy, transfer: transfer))
}

/// Whether two hardware-sibling slots may run the supplied jobs under the
/// admitted machine policy. Idle is a nil job; on a core-scheduled machine
/// two runnable threads must belong to the same job.
public func speculationSiblingPairAllowed(
  policy: MachineSpeculationPolicy, firstJob: UInt64?, secondJob: UInt64?
) -> Bool {
  if !policy.coreScheduling { return true }
  if firstJob == nil || secondJob == nil { return true }
  return firstJob == secondJob
}

/// Admit a machine to run user code, or nil when any CPU prevents it: no
/// CPUs, a table of another train, a CPU of another architecture, a model the
/// table does not know, or a CPU whose active mitigations fall short of its
/// row (with index masking always, and core scheduling where its row says
/// siblings leak). One such CPU refuses the whole machine; there is no
/// mixed-security SMP state.
///
/// Machines repeat one model across most cores, so a CPU with the same
/// identity as the one before it reuses that row instead of searching again.
public func bootSpeculationAdmission(
  _ architecture: CpuArchitecture, table: CpuMitigationTable, runningTrain: UInt32,
  cpus: UnsafeBufferPointer<CpuSpeculationState>
) -> MachineSpeculationPolicy? {
  guard !cpus.isEmpty, table.train == runningTrain else { return nil }
  var barrier = false
  var coreScheduling = false
  var branchHistoryClear = false
  var returnStackFill = false
  var guestEntryFlush = false
  var guestExitFlush = false
  var previous: CpuModelIdentifier?
  var model: CpuSecurityModel?
  for cpu in cpus {
    if previous != cpu.identifier {
      model = table.model(for: cpu.identifier)
      previous = cpu.identifier
    }
    guard let model, model.architecture == architecture,
      mitigationsComplete(model, active: cpu.active)
    else { return nil }
    if model.required.contains(.processPredictorBarrier) { barrier = true }
    if model.required.contains(.branchHistoryClearOnEntry) { branchHistoryClear = true }
    if model.required.contains(.returnStackFill) { returnStackFill = true }
    if model.required.contains(.guestEntryFlush) { guestEntryFlush = true }
    if model.required.contains(.guestExitFlush) { guestExitFlush = true }
    if model.vulnerableToSiblingLeak { coreScheduling = true }
  }
  return MachineSpeculationPolicy(
    processPredictorBarrier: barrier, coreScheduling: coreScheduling,
    branchHistoryClearOnUserEntry: branchHistoryClear,
    returnStackFillOnUserEntry: returnStackFill,
    guestEntryFlush: guestEntryFlush, guestExitFlush: guestExitFlush)
}
