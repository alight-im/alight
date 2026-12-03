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

/// What the scheduler owes an admitted machine. Both are machine-wide: a
/// thread migrates between cores, so a boundary one core needs is kept on
/// every core rather than tracked per placement.
public struct MachineSpeculationPolicy: Equatable, Sendable {
  /// Issue the predictor barrier when switching between processes that do
  /// not share a job.
  public let processPredictorBarrier: Bool
  /// Hardware threads of one core run threads of the same job or idle.
  public let coreScheduling: Bool

  public init(processPredictorBarrier: Bool, coreScheduling: Bool) {
    self.processPredictorBarrier = processPredictorBarrier
    self.coreScheduling = coreScheduling
  }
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
    if model.vulnerableToSiblingLeak { coreScheduling = true }
  }
  return MachineSpeculationPolicy(processPredictorBarrier: barrier, coreScheduling: coreScheduling)
}
