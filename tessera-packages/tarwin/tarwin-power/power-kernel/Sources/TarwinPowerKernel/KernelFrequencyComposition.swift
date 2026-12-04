import TarwinPower
import TarwinThermal

/// How a kernel composition reaches the frequency clusters its scheduler
/// owns. The power and thermal machine hooks run with their own policy or
/// thermal lock held; this access takes the cluster's dispatch serialization
/// inside that lock, never the other way round, and never reenters the power
/// spaces. It is a bounded non-sleeping scheduler operation.
public protocol KernelFrequencyClusterAccess {
  /// Run `body` with the governor of `cluster` under the same serialization
  /// as the cluster's dispatches. Nil means the composition has no such
  /// cluster or cannot reach its governor.
  func withGovernor<R>(cluster: UInt32, _ body: (inout ClusterGovernor) -> R) -> R?
  /// Install the scheduler half of a propagated thermal decision under the
  /// same cluster serialization: the class caps of `decision.throttle` and
  /// `decision.thermalHeadroom` as the placement answer.
  func enforceThermalDecision(cluster: UInt32, decision: ThermalPressureDecision)
}

/// The frequency half of the power and thermal machine requirements over a
/// pinned `ClusterFrequencyActuator`. This type deliberately does not own
/// the governors or the scheduler locks: `Access` is the composition's
/// existing serialization boundary. What is centralized here is the part
/// that must not diverge between machines — rounding continuous policy and
/// thermal ceilings down to certified control points, making the actuator
/// request, and accepting only converged unrefused hardware state as
/// positive enforcement evidence.
///
/// `actuator` is pinned for the kernel's life. Mutating it through the
/// request path is safe because every call that reaches this value is
/// already serialized as the machine contracts require: the power-policy or
/// thermal lock orders the frequency pass, while per-CPU `applyPending`
/// writes are atomic in the actuator itself.
@safe
public struct KernelFrequencyComposition<
  Port: PerformanceRequestPort, CPUs: FrequencyActuatorCPUs,
  Access: KernelFrequencyClusterAccess
>: @unchecked Sendable {
  public typealias Actuator = ClusterFrequencyActuator<Port, CPUs>

  private let actuator: UnsafeMutablePointer<Actuator>
  private let access: Access

  /// `actuator` is pinned for the life of the composition. `access` is the
  /// composition's scheduler boundary described above.
  // Invariant: The caller's pinning promise above, taken once.
  public init(actuator: UnsafeMutablePointer<Actuator>, access: Access) {
    unsafe self.actuator = actuator
    self.access = access
  }

  private func hasCluster(_ cluster: UInt32) -> Bool {
    guard let index = Int(exactly: cluster) else { return false }
    let count = unsafe actuator.pointee.clusterCount
    return index < count
  }

  /// Program the highest certified control point not above `maximum`.
  /// A maximum no control point can satisfy is a refusal before any write;
  /// zero is never a frequency request. `frequencyChanged` observes only
  /// hardware writes the actuator accepted, so energy accounting never
  /// manufactures a frequency boundary out of a refusal.
  private func programMaximum(
    cluster: UInt32, maximum: UInt64, now: UInt64,
    frequencyChanged: (Int) -> Void
  ) -> Bool {
    guard maximum != 0,
      let point = unsafe actuator.pointee.controlPointFrequency(
        cluster: cluster, notAbove: maximum)
    else { return false }
    return unsafe actuator.pointee.requestFrequency(
      cluster: cluster, hz: point, now: now, wrote: frequencyChanged) != nil
  }

  /// The machine's `powerFrequencyCeiling` implementation once it has read
  /// its Boot clock as `now`. The service ceiling is rounded down before it
  /// reaches the power policy, as the machine contract requires; the lower
  /// of that policy ceiling and the thermal band is rounded down again when
  /// the governor programs the actuator. Rounding is always down because
  /// rounding up would exceed the admitted ceiling.
  ///
  /// The access runs inside the power-policy lock. If the actuator and the
  /// scheduler access disagree about whether the cluster exists, the answer
  /// is fail-closed `noSuchCluster` rather than programming an orphan.
  ///
  /// `frequencyChanged`, when supplied, is the composition's per-CPU energy
  /// accounting hook. The actuator calls it with the CPU number only after
  /// that CPU's register accepted a write; refusals and requests made for
  /// other CPUs do not produce a boundary here. The hook is bounded,
  /// non-sleeping and must not reenter the actuator or the power spaces.
  // Invariant: `actuator` is the pinned actuator; the access supplies the
  // exclusive governor borrow required by `apply`.
  public func frequencyCeiling(
    cluster: UInt32, hertz: UInt64, now: UInt64,
    apply: (inout ClusterGovernor, UInt64, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication {
    frequencyCeiling(cluster: cluster, hertz: hertz, now: now, frequencyChanged: { _ in }, apply: apply)
  }

  /// `frequencyCeiling` with the exact hardware-write boundary described
  /// above. Keeping the observer a non-optional non-escaping closure lets a
  /// kernel pass a capturing per-CPU energy hook without allocating closure
  /// storage in the frequency path.
  public func frequencyCeiling(
    cluster: UInt32, hertz: UInt64, now: UInt64,
    frequencyChanged: (Int) -> Void,
    apply: (inout ClusterGovernor, UInt64, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication {
    guard hasCluster(cluster) else { return .noSuchCluster }
    let effective: UInt64
    if hertz == 0 {
      effective = 0
    } else {
      guard
        let point = unsafe actuator.pointee.controlPointFrequency(
          cluster: cluster, notAbove: hertz)
      else { return .unsatisfiable }
      effective = point
    }
    let result = access.withGovernor(cluster: cluster) { governor in
      apply(&governor, effective) { maximum in
        programMaximum(
          cluster: cluster, maximum: maximum, now: now, frequencyChanged: frequencyChanged)
      }
    }
    guard let applied = result else { return .noSuchCluster }
    return applied ? .applied : .actuatorRefused
  }

  /// The machine's `powerThermalProgramFrequency` implementation once it
  /// has read its Boot clock as `now`. The governor commits its logical
  /// ceiling through `apply`; the actuator request made for that ceiling is
  /// the highest certified control point not above it. Nil means the
  /// cluster cannot be reached and propagation treats it as unenforced.
  /// `frequencyChanged` is the same exact hardware-write boundary as in
  /// `frequencyCeiling`.
  // Invariant: As for `frequencyCeiling`.
  public func programThermalFrequency(
    cluster: UInt32, evaluation: ThermalZoneEvaluation, now: UInt64,
    apply: (inout ClusterGovernor, (UInt64) -> Bool) -> ThermalFrequencyApplication
  ) -> ThermalFrequencyApplication? {
    programThermalFrequency(
      cluster: cluster, evaluation: evaluation, now: now, frequencyChanged: { _ in }, apply: apply)
  }

  /// `programThermalFrequency` with the exact hardware-write boundary
  /// described above. The observer is non-optional and non-escaping for the
  /// same no-allocation reason as in `frequencyCeiling`.
  public func programThermalFrequency(
    cluster: UInt32, evaluation: ThermalZoneEvaluation, now: UInt64,
    frequencyChanged: (Int) -> Void,
    apply: (inout ClusterGovernor, (UInt64) -> Bool) -> ThermalFrequencyApplication
  ) -> ThermalFrequencyApplication? {
    guard hasCluster(cluster) else { return nil }
    return access.withGovernor(cluster: cluster) { governor in
      apply(&governor) { maximum in
        programMaximum(
          cluster: cluster, maximum: maximum, now: now, frequencyChanged: frequencyChanged)
      }
    }
  }

  /// Apply a pending frequency request on `cpu`, reporting every accepted
  /// hardware write to `frequencyChanged`. This is the scheduler-pass half
  /// of the same boundary: a remote CPU's accounting closes its old-rate
  /// interval only after its own register accepted the new request, never
  /// when the request was merely published or when its port refused it.
  /// The hook is bounded, non-sleeping and must not reenter the actuator or
  /// the power spaces.
  public func applyPendingFrequency(
    cpu: Int, frequencyChanged: (Int) -> Void
  ) -> FrequencyApplyOutcome {
    unsafe actuator.pointee.applyPending(cpu: cpu, wrote: frequencyChanged)
  }

  /// Positive evidence for `powerThermalFrequencyKept`: the latest request
  /// is exactly the certified point the application's ceiling rounds to,
  /// every CPU that must write it has done so, and no CPU refused that
  /// request. An accepted initial write is not enough on its own: in a
  /// coordinated cluster a CPU that has not yet applied the request can
  /// still be running above the ceiling, and a refused write is positive
  /// evidence of the opposite.
  // Invariant: `actuator` is the pinned actuator. The access supplies the
  // same serialization as the frequency pass, so a concurrent policy change
  // cannot make this stale thermal evidence positive.
  public func frequencyKept(cluster: UInt32, application: ThermalFrequencyApplication) -> Bool {
    guard application.actuatorAccepted, application.ceilingHz != 0,
      let expected = unsafe actuator.pointee.controlPointFrequency(
        cluster: cluster, notAbove: application.ceilingHz)
    else { return false }
    return access.withGovernor(cluster: cluster) { _ in
      guard let status = unsafe actuator.pointee.status(cluster: cluster) else { return false }
      return status.requestedHz == expected && status.pendingCPUs == 0 && !status.refusedCurrent
    } ?? false
  }

  /// The machine's `powerThermalEnforce` implementation. The scheduler
  /// access owns how class enforcement and placement are installed; this
  /// deliberate pass-through keeps the second phase at the same boundary as
  /// the frequency half without inventing scheduler state here.
  public func enforceThermal(cluster: UInt32, decision: ThermalPressureDecision) {
    access.enforceThermalDecision(cluster: cluster, decision: decision)
  }
}
