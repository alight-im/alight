import KCore

// Speculative execution on the hosted machine (Tarwin.md section 25.8).
// A hosted CPU has a branch predictor like any other: what user code
// executes trains it, and what stays in it can steer a later branch of the
// kernel or of another process. The machine models that state so the
// mitigations of section 25.8 are behaviour a host test can observe, and
// the port applies them: history cleared on entry from user mode, and a
// prediction barrier when the CPU moves between processes of different
// jobs. The guest boundary and the hardware threads of one core are in
// `SpeculationBoundaries.swift`.

/// What a hosted CPU's predictor hardware is, as its identification
/// registers would report it.
public struct HostedProcessorModel: Equatable, Sendable {
  /// Names the model in `HostedSpeculationModelTable`.
  public var identifier: UInt32
  /// The predictor keeps user and kernel history apart: nothing user code
  /// trained steers a kernel branch.
  public var isolatesPrivilege: Bool
  /// The CPU has an instruction that clears its branch history.
  public var hasHistoryClear: Bool
  /// The CPU has a prediction barrier.
  public var hasPredictionBarrier: Bool
  /// How many branches of history the predictor remembers.
  public var historyDepth: UInt16
  /// The predictor keeps guest and host training apart: nothing a guest
  /// trained steers a host branch, and nothing the host trained steers a
  /// guest's.
  public var isolatesGuests: Bool
  /// The CPU's internal buffers keep the data of what ran last, where what
  /// runs next can sample it across a guest entry or exit.
  public var buffersHoldStaleData: Bool
  /// The CPU has an instruction that clears those buffers.
  public var hasBufferClear: Bool
  /// What one hardware thread of a core handles can be sampled by the
  /// other hardware threads of that core.
  public var leaksAcrossThreads: Bool

  public init(
    identifier: UInt32, isolatesPrivilege: Bool, hasHistoryClear: Bool,
    hasPredictionBarrier: Bool, historyDepth: UInt16, isolatesGuests: Bool = true,
    buffersHoldStaleData: Bool = false, hasBufferClear: Bool = false,
    leaksAcrossThreads: Bool = false
  ) {
    self.identifier = identifier
    self.isolatesPrivilege = isolatesPrivilege
    self.hasHistoryClear = hasHistoryClear
    self.hasPredictionBarrier = hasPredictionBarrier
    self.historyDepth = historyDepth
    self.isolatesGuests = isolatesGuests
    self.buffersHoldStaleData = buffersHoldStaleData
    self.hasBufferClear = hasBufferClear
    self.leaksAcrossThreads = leaksAcrossThreads
  }

  /// The model a machine has unless a test installs another: privilege
  /// isolated in hardware, with a barrier.
  public static let isolated = HostedProcessorModel(
    identifier: 1, isolatesPrivilege: true, hasHistoryClear: false,
    hasPredictionBarrier: true, historyDepth: 32)
}

/// What the entry from user mode does about branch history on one CPU.
public enum HostedEntrySpeculationControl: Equatable, Sendable {
  /// The CPU needs nothing.
  case none
  /// The CPU's clearing instruction.
  case clearInstruction
  /// A sequence of this many branches that pushes user history out.
  case branchSequence(UInt16)
}

/// Why a hosted CPU cannot be given the boundaries of section 25.8. Such a
/// CPU is not supported rather than run with a weaker boundary.
public enum HostedSpeculationRejection: UInt8, Equatable, Sendable {
  /// User history steers the kernel, the CPU has no clearing instruction
  /// and the table does not know the model.
  case unknownBranchHistoryExposure = 0
  /// No barrier: one process's training cannot be kept from the next.
  case noPredictionBarrier = 1
  /// The buffers keep stale data and the CPU cannot clear them: a guest
  /// could not be kept from what the host handled.
  case noBufferClear = 2
}

public enum HostedSpeculationAdmission: Equatable, Sendable {
  case mitigated(HostedEntrySpeculationControl)
  case unsupported(HostedSpeculationRejection)
}

/// The table of hosted CPU models and the entry mitigation each needs
/// (section 25.8: kept by the kernel, versioned with the train).
public enum HostedSpeculationModelTable {
  /// One row: a model and the length of the branch sequence that clears
  /// its history; zero records a model known not to be exposed.
  public struct Row: Equatable, Sendable {
    public let identifier: UInt32
    public let sequenceLength: UInt16
  }

  public static var count: Int { 4 }

  public static func row(at index: Int) -> Row? {
    switch index {
    case 0: return Row(identifier: 1, sequenceLength: 0)
    case 1: return Row(identifier: 2, sequenceLength: 8)
    case 2: return Row(identifier: 3, sequenceLength: 32)
    case 3: return Row(identifier: 4, sequenceLength: 132)
    default: return nil
    }
  }

  public static func lookup(identifier: UInt32) -> Row? {
    for index in 0..<count {
      if let row = row(at: index), row.identifier == identifier { return row }
    }
    return nil
  }
}

/// Resolves what one CPU needs: what the hardware reports first, then the
/// table, which is the only answer for a model that reports neither
/// isolation nor a clearing instruction.
public func hostedSpeculationAdmission(_ model: HostedProcessorModel) -> HostedSpeculationAdmission {
  guard model.hasPredictionBarrier else { return .unsupported(.noPredictionBarrier) }
  if model.buffersHoldStaleData, !model.hasBufferClear { return .unsupported(.noBufferClear) }
  if model.isolatesPrivilege { return .mitigated(.none) }
  if model.hasHistoryClear { return .mitigated(.clearInstruction) }
  guard let row = HostedSpeculationModelTable.lookup(identifier: model.identifier) else {
    return .unsupported(.unknownBranchHistoryExposure)
  }
  return .mitigated(row.sequenceLength == 0 ? .none : .branchSequence(row.sequenceLength))
}

/// Whether moving a CPU from a thread of one job to a thread of another
/// needs the barrier. Job identities are object identifiers, so zero is
/// never evidence that two threads share a job: unknown is a boundary.
public func hostedProcessPredictionBarrierRequired(fromJob: UInt64, toJob: UInt64) -> Bool {
  if fromJob == 0 || toJob == 0 { return true }
  return fromJob != toJob
}

/// The machine's processor model, read when a CPU is admitted.
final class HostedSpeculationConfig: @unchecked Sendable {
  let monitor = HostMonitor()
  var model = HostedProcessorModel.isolated
}

/// A CPU's predictor and what was resolved for it, touched only by the
/// thread executing for the CPU.
struct HostedCPUSpeculationState {
  var model = HostedProcessorModel.isolated
  /// Nil until the CPU is admitted: nothing is applied before that.
  var control: HostedEntrySpeculationControl?
  /// The target the indirect predictor holds; zero when it holds none.
  var target: UInt64 = 0
  /// How many entries of the branch history user code wrote.
  var userHistory: UInt16 = 0
  var entryClears: UInt64 = 0
  var barriers: UInt64 = 0
  /// What the CPU does at a guest entry and exit; nil until admitted.
  var guestControl: HostedGuestSpeculationControl?
  /// Who trained the predictor last and who left the data in the buffers:
  /// zero for the host, otherwise the guest CPU's identity.
  var trainer: UInt = 0
  var bufferWriter: UInt = 0
  var guestEntryFlushes: UInt64 = 0
  var guestExitFlushes: UInt64 = 0
}

extension HostedMachine {
  /// Gives the machine's CPUs another processor model. It takes effect on
  /// a CPU when that CPU next comes online or is admitted — and at once on
  /// the calling CPU when that CPU has not been admitted: nothing it has
  /// resolved depends on the model it came online with yet, and the hardware
  /// a test reconfigures is what its already-online unadmitted CPUs are.
  public func installProcessorModel(_ model: HostedProcessorModel) {
    speculationConfig.monitor.lock()
    speculationConfig.model = model
    speculationConfig.monitor.unlock()
    if let cpu = current(), cpu.speculation.control == nil {
      cpu.speculation.model = model
      cpu.siblingLeak.storeSeqCst(model.leaksAcrossThreads ? 2 : 1)
    }
  }

  /// Resolves and installs the calling CPU's mitigations, as each CPU does
  /// before it first runs user code. An unsupported CPU gets none and must
  /// not be used. Nil when the caller executes for no CPU.
  @discardableResult
  public func admitSpeculation() -> HostedSpeculationAdmission? {
    guard let cpu = current() else { return nil }
    let model = speculationConfig.monitor.withLock { speculationConfig.model }
    let admission = hostedSpeculationAdmission(model)
    cpu.speculation.model = model
    cpu.siblingLeak.storeSeqCst(model.leaksAcrossThreads ? 2 : 1)
    switch admission {
    case .mitigated(let control):
      cpu.speculation.control = control
      cpu.speculation.guestControl = hostedGuestSpeculationControl(model)
    case .unsupported:
      cpu.speculation.control = nil
      cpu.speculation.guestControl = nil
    }
    return admission
  }

  /// The processor model the calling CPU is enforcing; nil when the caller
  /// executes for no CPU. The model is present before speculation admission
  /// so architecture initialization can inspect the CPU it is about to
  /// admit, but it is evidence only together with a non-nil
  /// `entrySpeculationControl`.
  public var processorModel: HostedProcessorModel? { current()?.speculation.model }

  /// What the calling CPU's entry from user mode does; nil before the CPU
  /// is admitted.
  public var entrySpeculationControl: HostedEntrySpeculationControl? { current()?.speculation.control }

  /// Stands for user code executing on the calling CPU: its branches fill
  /// the history and leave `target` in the indirect predictor.
  public func runUserBranches(target: UInt64) {
    guard let cpu = current() else { return }
    cpu.speculation.target = target
    cpu.speculation.trainer = 0
    cpu.speculation.userHistory = cpu.speculation.model.historyDepth
  }

  /// Where a kernel indirect branch executed now on the calling CPU could
  /// be steered by what user code trained; nil when user code has no say.
  public var userSteeredKernelBranchTarget: UInt64? {
    guard let cpu = current(), !cpu.speculation.model.isolatesPrivilege,
      cpu.speculation.userHistory > 0, cpu.speculation.target != 0
    else { return nil }
    return cpu.speculation.target
  }

  /// What the indirect predictor of the calling CPU would hand user code
  /// that runs now: the target left by whatever ran before, or nil.
  public var inheritedUserBranchTarget: UInt64? {
    guard let cpu = current(), cpu.speculation.target != 0 else { return nil }
    return cpu.speculation.target
  }

  /// The entry from user mode (section 25.8, user to kernel), before the
  /// handler's first indirect branch.
  func applyEntrySpeculationControl(_ cpu: HostedCPU) {
    switch cpu.speculation.control {
    case nil, .some(.none): return
    case .some(.clearInstruction): cpu.speculation.userHistory = 0
    case .some(.branchSequence(let length)):
      let history = cpu.speculation.userHistory
      cpu.speculation.userHistory = history > length ? history - length : 0
    }
    cpu.speculation.entryClears &+= 1
  }

  /// The prediction barrier on the calling CPU: nothing trained before it
  /// steers a branch after it. False when the CPU has none or the caller
  /// executes for no CPU.
  @discardableResult
  public func predictionBarrier() -> Bool {
    guard let cpu = current(), cpu.speculation.model.hasPredictionBarrier else { return false }
    cpu.speculation.target = 0
    cpu.speculation.trainer = 0
    cpu.speculation.userHistory = 0
    cpu.speculation.barriers &+= 1
    return true
  }

  /// The process-to-process boundary of section 25.8, called where the
  /// calling CPU moves from a thread of `fromJob` to one of `toJob`: the
  /// barrier is taken unless both are the same job. True when it was.
  @discardableResult
  public func crossProcessBoundary(fromJob: UInt64, toJob: UInt64) -> Bool {
    guard hostedProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) else { return false }
    return predictionBarrier()
  }

  /// Entries from user mode on which the calling CPU cleared history.
  public var entryHistoryClearCount: UInt64 { current()?.speculation.entryClears ?? 0 }

  /// Prediction barriers the calling CPU has taken.
  public var predictionBarrierCount: UInt64 { current()?.speculation.barriers ?? 0 }
}
