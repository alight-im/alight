import TarwinPower
import TarwinSync

/// The thermal zones and the thermal state in force, in storage the
/// composition pins for the kernel's life. Reached only through the space,
/// under its lock.
public struct KernelThermalState: ~Copyable {
  var zones: ThermalZones
  var polls: ThermalPoll
  // Before the first evaluation nothing is known: Critical, as an
  // evaluation with no usable input is (decision PW-010).
  var inForce = ThermalZoneEvaluation(
    band: .critical, zoneCount: 0, skinZoneCount: 0, staleCount: 0, complete: false)
  var evaluatedAt: UInt64 = 0
  public init(zones: consuming ThermalZones, polls: consuming ThermalPoll) {
    self.zones = zones
    self.polls = polls
  }
}

/// The thermal state in force and when the kernel evaluated it.
public struct ThermalStateInForce: Equatable {
  public let evaluation: ThermalZoneEvaluation
  /// Boot-clock nanoseconds; zero before the first evaluation.
  public let evaluatedAt: UInt64
}

/// One bounded firmware-poll pass, the evaluation after its samples, and the
/// deadline the composition programs its thermal timer for next.
public struct KernelThermalPollOutcome: Equatable {
  public let batch: ThermalPollBatch
  public let evaluation: ThermalZoneEvaluation
  public let nextDue: UInt64?

  public init(
    batch: ThermalPollBatch, evaluation: ThermalZoneEvaluation, nextDue: UInt64?
  ) {
    self.batch = batch
    self.evaluation = evaluation
    self.nextDue = nextDue
  }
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
/// `registerFirmwareZone`; a sensor driver's zones and samples arrive from
/// the power service through its `Power` resource (decision PW-111) and are
/// owned by the service's process, so they go when it exits. The kernel's
/// thermal timer calls `pollFirmwareAndApply`, which reads due firmware
/// sensors, evaluates every zone, applies the answer to the cluster
/// governors and keeps it: `inForce` and `Power.thermalState` read that
/// stored answer and never walk the zones.
///
/// One spin lock covers both fixed tables. It is taken with nothing else
/// held; only the bounded non-sleeping Boot-clock, sensor and actuator
/// operations whose contracts this file and `PowerCallMachine` state run
/// under it.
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

  /// The zone table with the lock held. The body must not sleep or reenter
  /// the space.
  // Invariant: `state` is the pinned state; the lock makes the access
  // exclusive.
  private func withZoneTable<R>(_ body: (inout ThermalZones) -> R) -> R {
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
    withZoneTable {
      $0.register(
        owner: owner, origin: .sensorDriver, role: role, fair: fair, serious: serious,
        critical: critical, staleAfter: staleAfter)
    }
  }

  /// One sample of a zone `owner` registered — a sensor driver's report or
  /// a firmware zone's event — stamped with the Boot clock read under the
  /// lock, so two reports of one zone are recorded in the order their times
  /// have.
  public func record(
    owner: UInt64, zone: UInt64, millidegrees: Int, bootTime: () -> UInt64
  ) -> ThermalZoneChange {
    withZoneTable {
      $0.record(owner: owner, id: zone, millidegrees: millidegrees, now: bootTime())
        ? .done : .notFound
    }
  }

  public func remove(owner: UInt64, zone: UInt64) -> ThermalZoneChange {
    lock.lock()
    let removed = unsafe state.pointee.zones.remove(owner: owner, id: zone)
    if removed { _ = unsafe state.pointee.polls.remove(zone: zone) }
    lock.unlock()
    return removed ? .done : .notFound
  }

  /// The process `owner` exited: its zones and any poll entries carrying its
  /// authority go. The kernel calls it for every process; the cost is that
  /// owner's two hash chains.
  public func processExited(_ owner: UInt64) {
    lock.lock()
    unsafe state.pointee.polls.dropOwner(owner)
    unsafe state.pointee.zones.dropOwner(owner)
    lock.unlock()
  }

  /// Register one firmware-table zone and its periodic poll as one operation.
  /// `owner` is the kernel or firmware authority the composition chose, never
  /// a process koid; `firstDue` is normally the current Boot time so hardware
  /// protection does not wait a whole period for its first sample. Zero means
  /// malformed firmware input, a full fixed table, or a poll table too small
  /// for the periodic registration (with the zone rolled back in that case).
  public func registerFirmwareZone(
    owner: UInt64, role: ThermalZoneRole, trips: UnsafeBufferPointer<ThermalTrip>,
    margins: ThermalTripMargins, pollingMilliseconds: UInt32, missedPolls: UInt32,
    firstDue: UInt64
  ) -> UInt64 {
    lock.lock()
    let zone = unsafe state.pointee.polls.registerFirmwareZone(
      zones: &state.pointee.zones, owner: owner, role: role, trips: trips,
      margins: margins, pollingMilliseconds: pollingMilliseconds,
      missedPolls: missedPolls, firstDue: firstDue)
    lock.unlock()
    return zone
  }

  /// The earliest Boot-time instant at which a firmware zone must be read.
  /// Constant work, for programming the thermal timer after registration or
  /// removal.
  public var nextFirmwarePollDue: UInt64? {
    lock.lock()
    let due = unsafe state.pointee.polls.nextDue
    lock.unlock()
    return due
  }

  /// Service at most `limit` due firmware sensors, evaluate the zones those
  /// samples changed, apply the evaluation to every cluster and answer the
  /// next poll deadline. The machine's `powerReadThermalSensor` and
  /// `powerApplyThermalState` both run under the thermal lock; they are
  /// bounded non-sleeping hardware operations and neither reenters this
  /// space. Even when no entry is due the evaluation runs, so a sample that
  /// has aged out since the previous poll cannot remain enforceably fresh.
  // Invariant: As for `withZoneTable`.
  public func pollFirmwareAndApply<M: PowerCallMachine>(
    now: UInt64, limit: Int, machine: M
  ) -> KernelThermalPollOutcome {
    lock.lock()
    let batch = unsafe state.pointee.polls.sampleDue(
      zones: &state.pointee.zones, now: now, limit: limit
    ) { zone, owner in
      machine.powerReadThermalSensor(zone: zone, owner: owner)
    }
    let evaluation = evaluateInForce(now: now)
    let nextDue = unsafe state.pointee.polls.nextDue
    machine.powerApplyThermalState(evaluation)
    lock.unlock()
    return KernelThermalPollOutcome(batch: batch, evaluation: evaluation, nextDue: nextDue)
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
  // Invariant: As for `withZoneTable`; `machine.powerApplyThermalState` does not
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
  // Invariant: As for `withZoneTable`.
  public var inForce: ThermalStateInForce {
    lock.lock()
    let answer = unsafe ThermalStateInForce(
      evaluation: state.pointee.inForce, evaluatedAt: state.pointee.evaluatedAt)
    lock.unlock()
    return answer
  }
}
