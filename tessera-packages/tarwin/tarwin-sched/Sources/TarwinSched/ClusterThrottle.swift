// Thermal class caps for a whole cluster (Tarwin.md section 26.4 rule 1,
// section 12.1 "throttled under thermal pressure"). The thermal policy caps
// a cluster's frequency first and then restricts `Background` and `Utility`
// work and caps `UserInitiated`; a restriction is a share of every CPU of
// the cluster, and each CPU's run queue enforces its own (section 12.8:
// each CPU has its own run queues). This is the step that gives one
// decision to all of them (TS-124).

/// What giving a cluster its class caps did.
public struct SchedulerClusterThrottleStep: Equatable, Sendable {
  /// The CPUs of the cluster whose run queue now enforces the caps.
  public let applied: Int
  /// The CPUs of the cluster whose run queue refused them: its time is
  /// ahead of `now`. They keep what they enforced before.
  public let refused: Int

  @_semantics("tarwin.context.any")
  public init(applied: Int, refused: Int) {
    self.applied = applied
    self.refused = refused
  }

  /// Every CPU of the cluster enforces the caps.
  @_semantics("tarwin.context.any")
  public var complete: Bool { refused == 0 }
}

extension SchedulerSMPCoordinator where Machine: ~Copyable {
  /// Give every CPU of `cluster` the class caps `policy`, nil for none. The
  /// caps are installed on each run queue here; a CPU's registers are
  /// switched only by that CPU, so each CPU whose caps changed is passed to
  /// `reschedule`, for the caller to send it the reschedule interrupt (or,
  /// for its own CPU, to choose again on the way out). Its `dispatch` then
  /// stops a thread of a class that is now restricted, at once and not at
  /// its slice's end, or runs one whose restriction was lifted. A CPU out of
  /// placement takes the caps too: its queue may still hold threads. Nil is
  /// no such cluster or an invalid policy, with nothing changed.
  ///
  /// The cost is the number of CPUs of the cluster, each of which has a
  /// queue to tell; it does not grow with the CPUs of other clusters or with
  /// the threads on any queue. A queue that already enforces `policy` keeps
  /// its accounting window and is not named, so repeating the call restarts
  /// nothing and interrupts no CPU.
  // Invariant: `cpus` is the buffer the initializer validated; its caller
  // keeps it and every heart it names alive and serialized under the
  // scheduler composition lock for the coordinator's lifetime. The cluster
  // lists link only indices of `cpus`.
  @_semantics("tarwin.context.any")
  public borrowing func applyThermalThrottle(
    cluster: UInt32, policy: ThermalThrottlePolicy?, now: UInt64,
    reschedule: (_ cpu: Int) -> Void
  ) -> SchedulerClusterThrottleStep? {
    if let policy, !policy.isValid { return nil }
    guard var cpu = firstCPU(inCluster: cluster) else { return nil }
    var applied = 0
    var refused = 0
    while true {
      if let differs = unsafe cpus[cpu].heart.pointee.stateThermalThrottlePolicy(policy, now: now) {
        applied += 1
        if differs { reschedule(cpu) }
      } else {
        refused += 1
      }
      guard let next = cpuAfterInCluster(cpu) else { break }
      cpu = next
    }
    return SchedulerClusterThrottleStep(applied: applied, refused: refused)
  }

  /// The class caps the first CPU of `cluster` enforces, nil for none or no
  /// such cluster. After a complete `applyThermalThrottle` every CPU of the
  /// cluster enforces the same.
  // Invariant: as `applyThermalThrottle`.
  @_semantics("tarwin.context.any")
  public borrowing func thermalThrottle(cluster: UInt32) -> ThermalThrottlePolicy? {
    guard let cpu = firstCPU(inCluster: cluster) else { return nil }
    return unsafe cpus[cpu].heart.pointee.thermalThrottlePolicy
  }
}
