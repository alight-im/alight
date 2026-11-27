import TarwinPower
import TarwinSync

/// The thermal zones and the thermal state in force, in storage the
/// composition pins for the kernel's life. Reached only through the space,
/// under its lock.
public struct KernelThermalState: ~Copyable {
  var zones: ThermalZones
  // Before the first evaluation nothing is known: Critical, as an
  // evaluation with no usable input is (decision PW-010).
  var inForce = ThermalZoneEvaluation(
    band: .critical, zoneCount: 0, skinZoneCount: 0, staleCount: 0, complete: false)
  var evaluatedAt: UInt64 = 0
  public init(zones: consuming ThermalZones) { self.zones = zones }
}

/// The thermal state in force and when the kernel evaluated it.
public struct ThermalStateInForce: Equatable {
  public let evaluation: ThermalZoneEvaluation
  /// Boot-clock nanoseconds; zero before the first evaluation.
  public let evaluatedAt: UInt64
}

/// How one change of a zone the power service reports ended.
public enum ThermalZoneChange: Equatable, Sendable {
  case done
  /// The zone does not exist or is another owner's.
  case notFound
}

/// The kernel's owner of the thermal zones (Tarwin §26.4 rule 1: "from
/// firmware tables and from sensor drivers") and of the thermal state in
/// force (rule 2). Firmware zones are registered at boot through
/// `withZones`; a sensor driver's zones and samples arrive from the power
/// service through its `Power` resource (decision PW-111) and are owned by
/// the service's process, so they go when it exits. The kernel's thermal
/// poll calls `evaluate`, gives the answer to the cluster governors, and the
/// space keeps it: `inForce` and `Power.thermalState` read that stored
/// answer and never walk the zones.
///
/// One spin lock covers the table. It is taken with nothing else held and
/// nothing is called under it except the Boot clock.
@safe
public struct KernelThermalSpace: ~Copyable, @unchecked Sendable {
  private let state: UnsafeMutablePointer<KernelThermalState>
  private let lock = KernelSpinLock()
  /// What firmware says the machine is: skin zones count on a handheld.
  public let form: MachineForm

  /// `state` is pinned for the life of the space and reached only through
  /// it.
  // Invariant: The caller's promise above, taken once.
  public init(state: UnsafeMutablePointer<KernelThermalState>, form: MachineForm) {
    unsafe self.state = state
    self.form = form
  }

  /// The zone table with the lock held, for the kernel's own zones: the
  /// boot path registers firmware zones here under an owner that is no
  /// process's koid, and the firmware poll records their samples. The body
  /// must not sleep or reenter the space.
  // Invariant: `state` is the pinned state; the lock makes the access
  // exclusive.
  public func withZones<R>(_ body: (inout ThermalZones) -> R) -> R {
    lock.lock()
    let result = unsafe body(&state.pointee.zones)
    lock.unlock()
    return result
  }

  /// A zone of a sensor driver, owned by the process `owner`. Zero when the
  /// table is full or the thresholds are not strictly ordered.
  public func register(
    owner: UInt64, role: ThermalZoneRole, fair: Int, serious: Int, critical: Int,
    staleAfter: UInt64
  ) -> UInt64 {
    withZones {
      $0.register(
        owner: owner, origin: .sensorDriver, role: role, fair: fair, serious: serious,
        critical: critical, staleAfter: staleAfter)
    }
  }

  /// One sample of a zone `owner` registered, stamped with the Boot clock
  /// read under the lock, so two reports of one zone are recorded in the
  /// order their times have.
  public func record(
    owner: UInt64, zone: UInt64, millidegrees: Int, bootTime: () -> UInt64
  ) -> ThermalZoneChange {
    withZones {
      $0.record(owner: owner, id: zone, millidegrees: millidegrees, now: bootTime())
        ? .done : .notFound
    }
  }

  public func remove(owner: UInt64, zone: UInt64) -> ThermalZoneChange {
    withZones { $0.remove(owner: owner, id: zone) ? .done : .notFound }
  }

  /// The process `owner` exited: its zones go. The kernel calls it for
  /// every process; the cost is that owner's hash chain.
  public func processExited(_ owner: UInt64) {
    withZones { $0.dropOwner(owner) }
  }

  /// Evaluate every zone at `now` for this machine's form and keep the answer
  /// as the state in force. The caller holds the lock.
  private func evaluateInForce(now: UInt64) -> ThermalZoneEvaluation {
    let evaluation = unsafe state.pointee.zones.evaluate(now: now, form: form)
    unsafe state.pointee.inForce = evaluation
    unsafe state.pointee.evaluatedAt = now
    return evaluation
  }

  /// Evaluate at `now`, keep the answer as the state in force, and hand the
  /// same value to the machine's cluster governors before returning. The
  /// application runs under the thermal lock so a sample or removal cannot
  /// reorder between the evaluation the service observes and the enforcement
  /// the governors receive; the machine's contract bounds that programming.
  // Invariant: As for `withZones`; `machine.powerApplyThermalState` does not
  // reenter this space.
  public func evaluateAndApply<M: PowerCallMachine>(now: UInt64, machine: M)
    -> ThermalZoneEvaluation
  {
    lock.lock()
    let evaluation = evaluateInForce(now: now)
    machine.powerApplyThermalState(evaluation)
    lock.unlock()
    return evaluation
  }

  /// The answer of the last evaluation. Constant work.
  // Invariant: As for `withZones`.
  public var inForce: ThermalStateInForce {
    lock.lock()
    let answer = unsafe ThermalStateInForce(
      evaluation: state.pointee.inForce, evaluatedAt: state.pointee.evaluatedAt)
    lock.unlock()
    return answer
  }
}
