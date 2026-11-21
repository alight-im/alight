/// Process-boundary prediction policy for Tarwin §25.8.
///
/// Job identities are kernel object identifiers, so zero is never valid
/// evidence that two threads share a job. Unknown or malformed identities are
/// treated as a boundary: the conservative result costs one IBPB, while a
/// false negative can leak branch-prediction state across mutually distrusting
/// processes. "Share a job" means the same job object, not merely a common
/// ancestor in the job tree; every process otherwise shares the root job and
/// the mitigation would never run.
public func x64ProcessPredictionBarrierRequired(fromJob: UInt64, toJob: UInt64) -> Bool {
  if fromJob == 0 || toJob == 0 { return true }
  return fromJob != toJob
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_context_switch_process")
  private func x64ContextSwitchProcess(_ save: UInt64, _ restore: UInt64)

  /// Switch machine contexts across a process boundary when the two owning
  /// jobs differ. The caller supplies kernel object identities because the
  /// architecture layer cannot know job membership, and supplies machine-wide
  /// IBPB availability discovered from CPUID. When a boundary needs IBPB but
  /// the machine does not prove it, this function fails closed without
  /// switching; the scheduler must not place the incoming thread on this CPU
  /// under that evidence. CPUs whose model table proves that no barrier is
  /// required are outside this conservative primitive's availability contract.
  @unsafe public func switchX64MachineContextBetweenJobs(
    save: UInt64, restore: UInt64, fromJob: UInt64, toJob: UInt64,
    ibpbAvailable: Bool
  ) -> Bool {
    if x64ProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) {
      guard ibpbAvailable else { return false }
      x64ContextSwitchProcess(save, restore)
    } else {
      switchX64MachineContext(save: save, restore: restore)
    }
    return true
  }
#endif
