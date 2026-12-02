/// Process-boundary prediction policy for Tarwin §25.8.
///
/// Job identities are kernel object identifiers, so zero is never valid
/// evidence that two threads share a job. Unknown or malformed identities are
/// treated as a boundary: the conservative result costs one barrier, while a
/// false negative can leak branch-prediction state across mutually distrusting
/// processes. "Share a job" means the same job object, not merely a common
/// ancestor in the job tree; every process otherwise shares the root job and
/// the mitigation would never run.
public func armProcessPredictionBarrierRequired(fromJob: UInt64, toJob: UInt64) -> Bool {
  if fromJob == 0 || toJob == 0 { return true }
  return fromJob != toJob
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_context_switch_process")
  private func armContextSwitchProcess(_ save: UInt64, _ restore: UInt64)

  @_extern(c, "tarwin_aarch64_context_switch_process_gcs")
  private func armContextSwitchProcessGCS(_ save: UInt64, _ restore: UInt64)

  /// Switch machine contexts across a process boundary when the two owning
  /// jobs differ. This is the scheduler-facing composition of the ordinary
  /// primitive and the §25.8 barrier: the architecture layer cannot know job
  /// membership itself, so the caller supplies both job object identifiers
  /// and remains responsible for choosing matching user roots/ASIDs. Invalid
  /// or unknown job identity fails closed by taking the barrier form.
  @unsafe public func switchArmMachineContextBetweenJobs(
    save: UInt64, restore: UInt64, fromJob: UInt64, toJob: UInt64
  ) {
    if armProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) {
      armContextSwitchProcess(save, restore)
    } else {
      switchArmMachineContext(save: save, restore: restore)
    }
  }

  /// The FEAT_GCS form of `switchArmMachineContextBetweenJobs`. Select it
  /// only under the same machine-wide GCS proof and consistent-use contract
  /// as `switchArmMachineContextGCS`.
  @unsafe public func switchArmMachineContextBetweenJobsGCS(
    save: UInt64, restore: UInt64, fromJob: UInt64, toJob: UInt64
  ) {
    if armProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) {
      armContextSwitchProcessGCS(save, restore)
    } else {
      switchArmMachineContextGCS(save: save, restore: restore)
    }
  }
#endif
