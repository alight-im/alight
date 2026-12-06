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
  /// zero is never a frequency request. `observer` sees only hardware writes
  /// the actuator accepted, so energy accounting never manufactures a
  /// frequency boundary out of a refusal.
  private func programMaximum<Observer: FrequencyWriteObserver>(
    cluster: UInt32, maximum: UInt64, now: UInt64,
    observer: inout Observer
  ) -> Bool {
    guard maximum != 0,
      let point = unsafe actuator.pointee.controlPointFrequency(
        cluster: cluster, notAbove: maximum)
    else { return false }
    return unsafe actuator.pointee.requestFrequency(
      cluster: cluster, hz: point, now: now, observer: &observer) != nil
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
  // Invariant: `actuator` is the pinned actuator; the access supplies the
  // exclusive governor borrow required by `apply`.
  public func frequencyCeiling(
    cluster: UInt32, hertz: UInt64, now: UInt64,
    apply: (inout ClusterGovernor, UInt64, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication {
    var observer = NoFrequencyWriteObserver()
    return frequencyCeiling(
      cluster: cluster, hertz: hertz, now: now, observer: &observer, apply: apply)
  }

  /// `frequencyCeiling` with `observer` as the exact frequency boundary
  /// energy accounting needs. The actuator notifies it on the calling CPU
  /// only after that CPU's register accepted a write; refusals and requests
  /// made for other CPUs produce no boundary here. The other members of a
  /// shared-write cluster observe the accepted frequency from their own
  /// pending-write passes. The observer is passed
  /// inout rather than through a closure context, so a capturing kernel
  /// energy machine can be used without allocating closure storage in the
  /// frequency path. It is bounded, non-sleeping and must not reenter the
  /// actuator or the power spaces.
  public func frequencyCeiling<Observer: FrequencyWriteObserver>(
    cluster: UInt32, hertz: UInt64, now: UInt64,
    observer: inout Observer,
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
        programMaximum(cluster: cluster, maximum: maximum, now: now, observer: &observer)
      }
    }
    guard let applied = result else { return .noSuchCluster }
    return applied ? .applied : .actuatorRefused
  }

  /// Install firmware's present frequency ceiling once the composition has
  /// read its Boot clock as `now`. `apply` is expected to be the governor's
  /// firmware-ceiling operation, not the power service's policy operation:
  /// the two ceilings are independent and the lower one wins. Firmware input
  /// is a continuous ceiling, so the actuator request is rounded down inside
  /// the governor's programming closure exactly as thermal input is.
  ///
  /// Unlike a service ceiling, an unsatisfiable firmware ceiling cannot be
  /// rejected and forgotten: firmware has withdrawn every frequency the
  /// actuator can certify. The ceiling is still installed and the programming
  /// closure refuses, leaving the governor with no positive `maximumHz`;
  /// `.unsatisfiable` reports that fail-closed state. Zero clears the
  /// ceiling and reprograms the lower of the thermal and policy maxima.
  // Invariant: `actuator` is the pinned actuator; the access supplies the
  // exclusive governor borrow required by `apply`.
  public func firmwareFrequencyCeiling(
    cluster: UInt32, hertz: UInt64, now: UInt64,
    apply: (inout ClusterGovernor, UInt64, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication {
    var observer = NoFrequencyWriteObserver()
    return firmwareFrequencyCeiling(
      cluster: cluster, hertz: hertz, now: now, observer: &observer, apply: apply)
  }

  /// `firmwareFrequencyCeiling` with `observer` as the exact energy
  /// accounting boundary of any accepted frequency write.
  public func firmwareFrequencyCeiling<Observer: FrequencyWriteObserver>(
    cluster: UInt32, hertz: UInt64, now: UInt64,
    observer: inout Observer,
    apply: (inout ClusterGovernor, UInt64, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication {
    guard hasCluster(cluster) else { return .noSuchCluster }
    let lowestSatisfying = unsafe actuator.pointee.controlPointFrequency(
      cluster: cluster, notAbove: hertz)
    let satisfiable = hertz == 0 || lowestSatisfying != nil
    let result = access.withGovernor(cluster: cluster) { governor in
      apply(&governor, hertz) { maximum in
        guard satisfiable else { return false }
        return programMaximum(cluster: cluster, maximum: maximum, now: now, observer: &observer)
      }
    }
    guard let applied = result else { return .noSuchCluster }
    if !satisfiable { return .unsatisfiable }
    return applied ? .applied : .actuatorRefused
  }

  /// Mark firmware frequency input lost once the composition has read its
  /// Boot clock as `now`. This is the dynamic-input failure half of
  /// `firmwareFrequencyCeiling`: retaining the last number would treat stale
  /// evidence as current, while clearing it would say firmware had no limit.
  /// The governor is mutated under the same cluster access; its programming
  /// request is zero, which a certified positive-frequency actuator cannot
  /// satisfy, so the normal result is `.unsatisfiable` with no hardware write
  /// and no energy boundary. A later valid ceiling re-enables input.
  public func invalidateFirmwareFrequencyCeiling(
    cluster: UInt32, now: UInt64,
    apply: (inout ClusterGovernor, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication {
    guard hasCluster(cluster) else { return .noSuchCluster }
    let result = access.withGovernor(cluster: cluster) { governor in
      var observer = NoFrequencyWriteObserver()
      return apply(&governor) { maximum in
        programMaximum(cluster: cluster, maximum: maximum, now: now, observer: &observer)
      }
    }
    guard let applied = result else { return .noSuchCluster }
    return applied ? .applied : .unsatisfiable
  }

  /// The machine's `powerThermalProgramFrequency` implementation once it
  /// has read its Boot clock as `now`. The governor commits its logical
  /// ceiling through `apply`; the actuator request made for that ceiling is
  /// the highest certified control point not above it. Nil means the
  /// cluster cannot be reached and propagation treats it as unenforced.
  // Invariant: As for `frequencyCeiling`.
  public func programThermalFrequency(
    cluster: UInt32, evaluation: ThermalZoneEvaluation, now: UInt64,
    apply: (inout ClusterGovernor, (UInt64) -> Bool) -> ThermalFrequencyApplication
  ) -> ThermalFrequencyApplication? {
    var observer = NoFrequencyWriteObserver()
    return programThermalFrequency(
      cluster: cluster, evaluation: evaluation, now: now, observer: &observer, apply: apply)
  }

  /// `programThermalFrequency` with the same exact inout frequency boundary
  /// as `frequencyCeiling`.
  public func programThermalFrequency<Observer: FrequencyWriteObserver>(
    cluster: UInt32, evaluation: ThermalZoneEvaluation, now: UInt64,
    observer: inout Observer,
    apply: (inout ClusterGovernor, (UInt64) -> Bool) -> ThermalFrequencyApplication
  ) -> ThermalFrequencyApplication? {
    guard hasCluster(cluster) else { return nil }
    return access.withGovernor(cluster: cluster) { governor in
      apply(&governor) { maximum in
        programMaximum(cluster: cluster, maximum: maximum, now: now, observer: &observer)
      }
    }
  }

  /// Apply a pending frequency request on `cpu`, reporting every accepted
  /// frequency boundary the CPU crosses to `observer`. This is the
  /// scheduler-pass half of the same boundary: a remote CPU's accounting
  /// closes its old-rate interval after its own register accepted the new
  /// request or, in a shared-write cluster, when it observes another member's
  /// accepted shared write on this pass — never when the request was merely
  /// published or when its port refused it. The observer
  /// is bounded, non-sleeping and must not reenter the actuator or the power
  /// spaces.
  public func applyPendingFrequency<Observer: FrequencyWriteObserver>(
    cpu: Int, observer: inout Observer
  ) -> FrequencyApplyOutcome {
    unsafe actuator.pointee.applyPending(cpu: cpu, observer: &observer)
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
