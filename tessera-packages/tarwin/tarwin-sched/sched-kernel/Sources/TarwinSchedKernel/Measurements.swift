import TarwinSched

// Readout of the scheduler's section 12.11 measurements. The meters are
// per-CPU because writing them costs nothing shared on a switch; readout is
// rare and may aggregate. Every accessor here runs under the scheduler lock,
// which is the same serialization in which `SchedulerTargetMachine` writes.
extension KernelScheduler {
  /// Add every composed processor's target measurements to `aggregate`.
  /// Returns how many processors had a meter. The caller holds the scheduler
  /// lock. Passing a meter that is itself one of the CPU meters is invalid:
  /// aggregation is into separate pinned storage, as `SchedulerTargetMeter`
  /// requires.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func collectTargetMeasuresLocked(into aggregate: SchedulerTargetMeter) -> Int {
    var measured = 0
    for cpu in 0..<cpuCount {
      guard let meter = Platform.targetMeter(on: cpu) else { continue }
      aggregate.add(meter)
      measured += 1
    }
    return measured
  }

  /// One processor's current section 12.11 report, or nil for an unknown
  /// processor or one whose machine has no meter. The caller holds the
  /// scheduler lock.
  // Invariant: as this file's header states; the scheduler lock is held.
  @_semantics("tarwin.context.any")
  public func targetReportLocked(on cpu: Int) -> SchedulerTargetReport? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return Platform.targetMeter(on: cpu)?.report()
  }

  /// Unlocked form of `collectTargetMeasuresLocked` for a sysctl or
  /// diagnostics caller that does not already serialize with the scheduler.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func collectTargetMeasures(into aggregate: SchedulerTargetMeter) -> Int {
    let mask = lock()
    let measured = collectTargetMeasuresLocked(into: aggregate)
    unlock()
    Platform.restoreInterrupts(mask)
    return measured
  }

  /// Unlocked form of `targetReportLocked`.
  // Invariant: as this file's header states.
  @_semantics("tarwin.context.any")
  public func targetReport(on cpu: Int) -> SchedulerTargetReport? {
    let mask = lock()
    let report = targetReportLocked(on: cpu)
    unlock()
    Platform.restoreInterrupts(mask)
    return report
  }
}
