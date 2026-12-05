import TarwinSched

/// A `ClusterFrequencyActuator` as the scheduler's frequency hardware with
/// process-energy accounting joined at each CPU's accepted-frequency boundary.
///
/// `SchedulerFrequencyHardware` has no energy parameter: the frequency pass
/// asks for a point and nothing else. This wrapper is therefore the owned
/// composition boundary that threads the actuator's accepted-frequency evidence
/// to the composition's observer while still presenting exactly the
/// hardware interface the scheduler governor expects. `Observer` is usually
/// a small composition object that routes `(cpu, hz)` to that CPU's pinned
/// `EnergyAccountingMachine`; the machine itself can also be the observer
/// for a one-CPU composition.
///
/// The observer runs synchronously in the scheduler frequency pass or the
/// per-CPU pending-write pass. It must be bounded, non-sleeping and must not
/// reenter the actuator or the scheduler.
public struct EnergyFrequencyActuator<
  Port: PerformanceRequestPort, CPUs: FrequencyActuatorCPUs,
  Observer: FrequencyWriteObserver
>: SchedulerFrequencyHardware {
  public typealias Actuator = ClusterFrequencyActuator<Port, CPUs>

  /// The pinned-table actuator being wrapped. Copies of this value name the
  /// same actuator storage; the composition still serializes frequency
  /// requests exactly as it serializes the unwrapped actuator.
  public private(set) var actuator: Actuator
  /// The composition's write observer, mutated only synchronously by the
  /// frequency operation that accepted a hardware write.
  public var observer: Observer

  public init(actuator: Actuator, observer: Observer) {
    self.actuator = actuator
    self.observer = observer
  }

  /// The scheduler governor's frequency request. A local accepted write
  /// reaches `observer` before the request returns; remote per-CPU writes and
  /// the other members of a shared-write cluster reach it from their own
  /// `applyPending` passes instead.
  @_semantics("tarwin.context.any")
  public mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    actuator.requestFrequency(cluster: cluster, hz: hz, now: now, observer: &observer)
  }

  /// Write the calling CPU's part of a pending request and account every
  /// accepted frequency boundary that CPU crosses. In a shared-write cluster
  /// that includes another member's accepted write observed here for the
  /// first time. Each CPU calls this where it would have called the unwrapped
  /// actuator's `applyPending`.
  @_semantics("tarwin.context.any")
  public mutating func applyPending(cpu: Int) -> FrequencyApplyOutcome {
    actuator.applyPending(cpu: cpu, observer: &observer)
  }

  /// Forget what a CPU's register holds after it came online or lost its
  /// context, so its next pass writes the cluster's request again.
  public func invalidate(cpu: Int) {
    actuator.invalidate(cpu: cpu)
  }

  /// Where one cluster's latest request stands, for the power service and
  /// the thermal poll.
  public func status(cluster: UInt32) -> FrequencyClusterStatus? {
    actuator.status(cluster: cluster)
  }
}
