import TarwinPower
import TarwinSync
import TarwinThermal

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
  // The poll deadline last given to `powerThermalPollDeadlineChanged`;
  // `UInt64.max` when none was announced, matching no live poll entries.
  var announcedPollDeadline: UInt64 = .max
  var lastPropagation: ThermalPropagationRound?
  var lastPressurePublication: ThermalPressurePublication?
  var lastPowerPageRevision: KernelThermalPowerPageRevision?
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

/// What one propagated evaluation did to the process-visible PowerInfo
/// page. `published` is false when the page had no valid service baseline
/// yet (or the writer otherwise refused the revision); the thermal state is
/// still enforced and the refusal changes nothing on the page.
public struct KernelThermalPowerPageRevision: Equatable {
  public let band: ThermalBand
  public let cpuThrottle: UInt32
  public let at: UInt64
  public let published: Bool

  public init(band: ThermalBand, cpuThrottle: UInt32, at: UInt64, published: Bool) {
    self.band = band
    self.cpuThrottle = cpuThrottle
    self.at = at
    self.published = published
  }
}

/// One bounded firmware-poll pass, the evaluation after its samples, and the
/// deadline the composition programs its thermal timer for next.
public struct KernelThermalPollOutcome: Equatable {
  public let batch: ThermalPollBatch
  public let evaluation: ThermalZoneEvaluation
  /// The machine-wide propagation round this poll ran after storing the
  /// evaluation: every frequency ceiling first, scheduler enforcement second.
  public let propagation: ThermalPropagationRound
  /// What the visible evaluation did to the pinned pressure fan-out; nil
  /// when the composition has not pinned one.
  public let pressurePublication: ThermalPressurePublication?
  /// What the enforced evaluation did to the pinned PowerInfo page; nil
  /// when the composition has not pinned one.
  public let powerPageRevision: KernelThermalPowerPageRevision?
  public let nextDue: UInt64?

  public init(
    batch: ThermalPollBatch, evaluation: ThermalZoneEvaluation,
    propagation: ThermalPropagationRound, nextDue: UInt64?,
    pressurePublication: ThermalPressurePublication? = nil,
    powerPageRevision: KernelThermalPowerPageRevision? = nil
  ) {
    self.batch = batch
    self.evaluation = evaluation
    self.propagation = propagation
    self.pressurePublication = pressurePublication
    self.powerPageRevision = powerPageRevision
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
/// thermal timer is programmed from `powerThermalPollDeadlineChanged`
/// exactly: registration, removal, owner teardown and each serviced batch
/// announce the earliest due instant whenever it moves, and the timer's
/// fire calls `pollFirmwareAndApply`, which reads due firmware sensors,
/// evaluates every zone, propagates the answer through the pinned
/// frequency-cluster table and keeps it: `inForce` and `Power.thermalState`
/// read that stored answer and never walk the zones.
///
/// One spin lock covers the fixed zone, poll and propagation tables. It is
/// taken with nothing else held; only the bounded non-sleeping Boot-clock,
/// sensor, actuator and scheduler enforcement operations whose contracts this
/// file and `PowerCallMachine` state run under it. A second leaf lock covers
/// the pinned pressure broadcaster. Publication takes it inside the thermal
/// lock so the stored state, machine enforcement and subscriber publication
/// are one evaluation; delivery takes it alone so channel writes never run
/// under the thermal lock.
@safe
public struct KernelThermalSpace: ~Copyable, @unchecked Sendable {
  private let state: UnsafeMutablePointer<KernelThermalState>
  private let propagation: UnsafeMutablePointer<ThermalPropagationTable>
  private let pressure: UnsafeMutablePointer<ThermalPressureBroadcaster>?
  private let powerPage: UnsafePointer<KernelPowerPage>?
  private let lock = KernelSpinLock()
  private let pressureLock = KernelSpinLock()
  /// What firmware says the machine is: skin zones count on a handheld.
  public let form: MachineForm

  /// `state` and `propagation` are pinned for the life of the space and
  /// reached only through it. Boot registers the propagation table's compact
  /// frequency clusters before the first evaluation; later hot-plug changes
  /// use this space so they share the thermal serialization. `pressure`, when
  /// supplied, is the pinned System-channel pressure fan-out. It has its own
  /// lock so channel delivery never runs under the thermal lock; publication
  /// takes the thermal lock outside the pressure lock, and no path takes them
  /// in the opposite order. `powerPage`, when supplied, is the pinned owner
  /// of the PowerInfo page's serialized writer; its leaf lock is inside the
  /// thermal lock, so one evaluation's enforcement, page revision and
  /// pressure publication cannot be reordered.
  // Invariant: The caller's promise above, taken once.
  public init(
    state: UnsafeMutablePointer<KernelThermalState>, form: MachineForm,
    propagation: UnsafeMutablePointer<ThermalPropagationTable>,
    pressure: UnsafeMutablePointer<ThermalPressureBroadcaster>? = nil,
    powerPage: UnsafePointer<KernelPowerPage>? = nil
  ) {
    unsafe self.state = state
    unsafe self.propagation = propagation
    unsafe self.pressure = pressure
    unsafe self.powerPage = powerPage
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

  public func remove<M: PowerCallMachine>(owner: UInt64, zone: UInt64, machine: M)
    -> ThermalZoneChange
  {
    lock.lock()
    let removed = unsafe state.pointee.zones.remove(owner: owner, id: zone)
    if removed { _ = unsafe state.pointee.polls.remove(zone: zone) }
    announcePollDeadline(machine)
    lock.unlock()
    return removed ? .done : .notFound
  }

  /// The process `owner` exited: its zones and any poll entries carrying its
  /// authority go. The kernel calls it for every process; the cost is that
  /// owner's two hash chains.
  public func processExited<M: PowerCallMachine>(_ owner: UInt64, machine: M) {
    lock.lock()
    unsafe state.pointee.polls.dropOwner(owner)
    unsafe state.pointee.zones.dropOwner(owner)
    if let pressure = unsafe pressure {
      pressureLock.lock()
      unsafe pressure.pointee.dropOwner(owner)
      pressureLock.unlock()
    }
    announcePollDeadline(machine)
    lock.unlock()
  }

  /// Register one firmware-table zone and its periodic poll as one operation.
  /// `owner` is the kernel or firmware authority the composition chose, never
  /// a process koid; `firstDue` is normally the current Boot time so hardware
  /// protection does not wait a whole period for its first sample. Zero means
  /// malformed firmware input, a full fixed table, or a poll table too small
  /// for the periodic registration (with the zone rolled back in that case).
  public func registerFirmwareZone<M: PowerCallMachine>(
    owner: UInt64, role: ThermalZoneRole, trips: UnsafeBufferPointer<ThermalTrip>,
    margins: ThermalTripMargins, pollingMilliseconds: UInt32, missedPolls: UInt32,
    firstDue: UInt64, machine: M
  ) -> UInt64 {
    lock.lock()
    let zone = unsafe state.pointee.polls.registerFirmwareZone(
      zones: &state.pointee.zones, owner: owner, role: role, trips: trips,
      margins: margins, pollingMilliseconds: pollingMilliseconds,
      missedPolls: missedPolls, firstDue: firstDue)
    announcePollDeadline(machine)
    lock.unlock()
    return zone
  }

  /// Tell the machine when the earliest firmware poll deadline moved, so
  /// the thermal poll timer always names the exact instant the next sensor
  /// read is due and is disarmed when no poll entry remains. Only a change
  /// is announced: an operation that leaves the earliest deadline where it
  /// was programs nothing again.
  // Invariant: The caller holds `lock`; the machine hook is bounded and
  // non-sleeping and never reenters this space.
  private func announcePollDeadline<M: PowerCallMachine>(_ machine: M) {
    let next = unsafe state.pointee.polls.nextDue ?? .max
    guard unsafe next != state.pointee.announcedPollDeadline else { return }
    unsafe state.pointee.announcedPollDeadline = next
    machine.powerThermalPollDeadlineChanged(next)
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

  /// Register one compact frequency cluster for propagation, normally at
  /// boot topology discovery. False for a cluster outside the pinned table
  /// or one already live. The registration is serialized with evaluations
  /// because a hot-plugged frequency domain must never be missed by, or
  /// partially observed in, a propagation round.
  // Invariant: `propagation` is the pinned table; the lock makes the access
  // exclusive.
  @discardableResult
  public func registerCluster(_ cluster: UInt32, limits: ClusterThermalLimits) -> Bool {
    lock.lock()
    let registered = unsafe propagation.pointee.register(cluster: cluster, limits: limits)
    lock.unlock()
    return registered
  }

  /// Remove a frequency cluster whose domain left the machine. The caller
  /// has already stopped placement and dispatch into it under the machine's
  /// own serialization.
  // Invariant: As in `registerCluster`.
  @discardableResult
  public func removeCluster(_ cluster: UInt32) -> Bool {
    lock.lock()
    let removed = unsafe propagation.pointee.remove(cluster: cluster)
    lock.unlock()
    return removed
  }

  /// The newest propagated decision of one cluster, or nil when the table
  /// has no such live cluster. Constant work.
  // Invariant: As in `registerCluster`.
  public func propagationTarget(cluster: UInt32) -> ThermalPropagationTarget? {
    lock.lock()
    let target = unsafe propagation.pointee.target(cluster: cluster)
    lock.unlock()
    return target
  }

  /// The most recent machine-wide propagation round, nil before the first
  /// evaluation. Constant work.
  // Invariant: As for `withZoneTable`.
  public var propagationRound: ThermalPropagationRound? {
    lock.lock()
    let round = unsafe state.pointee.lastPropagation
    lock.unlock()
    return round
  }

  /// Constant-time placement headroom for one cluster. Unknown, removed and
  /// never-propagated clusters fail closed with no headroom.
  // Invariant: As in `registerCluster`.
  public func thermalHeadroom(cluster: UInt32) -> Bool {
    lock.lock()
    let headroom = unsafe propagation.pointee.thermalHeadroom(cluster: cluster)
    lock.unlock()
    return headroom
  }

  /// Refresh positive enforcement evidence for the frequency application
  /// already committed to `cluster`. This is the entry for asynchronous or
  /// coordinated frequency hardware whose effective answer arrives or is lost
  /// after a propagation round. The thermal evaluation is unchanged; when the
  /// recomputed decision differs the machine's `powerThermalEnforce` runs
  /// exactly once under the same thermal serialization. Nil means the cluster
  /// is not live or has no committed application.
  // Invariant: As in `registerCluster`; `machine.powerThermalEnforce` does
  // not reenter this space.
  @discardableResult
  public func refreshFrequencyEvidence<M: PowerCallMachine>(
    cluster: UInt32, ceilingKept: Bool, machine: M
  ) -> ThermalEvidenceRefresh? {
    lock.lock()
    let refresh = unsafe propagation.pointee.refreshFrequencyEvidence(
      cluster: cluster, ceilingKept: ceilingKept
    ) { cluster, decision in
      machine.powerThermalEnforce(cluster: cluster, decision: decision)
    }
    lock.unlock()
    return refresh
  }

  /// Offer one evaluation's visible state to the pinned pressure fan-out.
  /// This only links subscribers into the broadcaster's pending ring; no
  /// channel write runs here. The caller holds `lock`, so the state processes
  /// read, machine enforcement and subscriber publication are one serialized
  /// evaluation. The pressure lock is inside the thermal lock, never outside
  /// it.
  // Invariant: `pressure` is the pinned broadcaster; `pressureLock` makes
  // the access exclusive.
  private func publishPressure(
    _ evaluation: ThermalZoneEvaluation, evaluatedAt: UInt64
  ) -> ThermalPressurePublication? {
    guard let pressure = unsafe pressure else { return nil }
    pressureLock.lock()
    let publication = unsafe pressure.pointee.publishChange(
      evaluation: evaluation, evaluatedAt: evaluatedAt)
    pressureLock.unlock()
    return publication
  }

  /// Register one System-channel subscriber for visible thermal-pressure
  /// changes. `owner` is the process or service whose teardown removes it;
  /// `subscriber` is the opaque channel identity handed to the drain send
  /// closure. Zero means no broadcaster is pinned, the fixed table is full,
  /// an identifier is zero, or the subscriber is already live.
  // Invariant: As for `publishPressure`; this entry does not take `lock`.
  public func registerThermalPressureSubscriber(owner: UInt64, subscriber: UInt64) -> UInt64 {
    guard let pressure = unsafe pressure else { return 0 }
    pressureLock.lock()
    let id = unsafe pressure.pointee.register(owner: owner, subscriber: subscriber)
    pressureLock.unlock()
    return id
  }

  /// Remove one pressure subscription with its owner's authority.
  // Invariant: As for `registerThermalPressureSubscriber`.
  @discardableResult
  public func unregisterThermalPressureSubscriber(owner: UInt64, id: UInt64) -> Bool {
    guard let pressure = unsafe pressure else { return false }
    pressureLock.lock()
    let removed = unsafe pressure.pointee.unregister(owner: owner, id: id)
    pressureLock.unlock()
    return removed
  }

  /// One live pressure subscription as an audit or test observes it.
  // Invariant: As for `registerThermalPressureSubscriber`.
  public func thermalPressureSubscription(id: UInt64) -> ThermalPressureSubscription? {
    guard let pressure = unsafe pressure else { return nil }
    pressureLock.lock()
    let subscription = unsafe pressure.pointee.subscription(id: id)
    pressureLock.unlock()
    return subscription
  }

  /// The newest visible pressure state the fan-out carries.
  // Invariant: As for `registerThermalPressureSubscriber`.
  public var currentThermalPressureNotice: ThermalPressureNotice? {
    guard let pressure = unsafe pressure else { return nil }
    pressureLock.lock()
    let notice = unsafe pressure.pointee.currentNotice
    pressureLock.unlock()
    return notice
  }

  /// Offer the newest visible pressure state to at most `limit` pending
  /// subscribers. This deliberately does not take the thermal lock: channel
  /// writes run only where the composition allows them, while `pressureLock`
  /// keeps the ring serialized with publication. `send` is bounded and
  /// non-sleeping and never reenters this space. Nil means no broadcaster is
  /// pinned.
  // Invariant: As for `registerThermalPressureSubscriber`.
  @discardableResult
  public func drainThermalPressure(
    limit: Int,
    send: (_ subscriber: UInt64, _ notice: ThermalPressureNotice) -> ThermalPressureDelivery
  ) -> ThermalPressureBatch? {
    guard let pressure = unsafe pressure else { return nil }
    pressureLock.lock()
    let batch = unsafe pressure.pointee.drain(limit: limit, send: send)
    pressureLock.unlock()
    return batch
  }

  /// The publication of the newest evaluation, nil before the first or when
  /// no pressure fan-out is pinned.
  // Invariant: As for `withZoneTable`.
  public var pressurePublication: ThermalPressurePublication? {
    lock.lock()
    let publication = unsafe state.pointee.lastPressurePublication
    lock.unlock()
    return publication
  }

  /// The newest PowerInfo revision, nil before the first evaluation or
  /// when no page is pinned.
  // Invariant: As for `withZoneTable`.
  public var powerPageRevision: KernelThermalPowerPageRevision? {
    lock.lock()
    let revision = unsafe state.pointee.lastPowerPageRevision
    lock.unlock()
    return revision
  }

  /// Revise the PowerInfo page for one enforced evaluation. The machine
  /// chooses the machine-wide throttle from the completed propagation
  /// table; the thermal space does not invent a cluster weighting. The page
  /// hook is the same `powerInfoPublished` publication signal the service's
  /// baseline uses, and it runs inside the page's leaf lock inside the
  /// thermal lock. A missing baseline makes `published` false but leaves
  /// enforcement and subscriber publication intact.
  // Invariant: The caller holds `lock`; `powerPage` is pinned.
  private func revisePowerPage<M: PowerCallMachine>(
    _ evaluation: ThermalZoneEvaluation, round: ThermalPropagationRound,
    at now: UInt64, machine: M
  ) -> KernelThermalPowerPageRevision? {
    guard let powerPage = unsafe powerPage else { return nil }
    let chosen = unsafe machine.powerThermalCPUThrottle(
      round: round, decisions: UnsafePointer(propagation))
    let throttle = min(chosen, 100)
    let band = thermalVisibleBand(evaluation)
    let published = unsafe powerPage.pointee.reviseThermal(
      band, cpuThrottle: throttle, at: now, notify: { machine.powerInfoPublished() })
    return KernelThermalPowerPageRevision(
      band: band, cpuThrottle: throttle, at: now, published: published)
  }

  /// Run one stored evaluation through the pinned machine-wide propagation
  /// table. The table itself guarantees the §26.4 order at machine scope:
  /// every cluster's frequency ceiling is committed before any cluster's
  /// scheduler enforcement is installed. The machine closures run under the
  /// thermal lock and may take the cluster/scheduler serialization inside
  /// it, never the other way round.
  // Invariant: `propagation` is the pinned table. The caller holds `lock`.
  private func propagateInForce<M: PowerCallMachine>(
    _ evaluation: ThermalZoneEvaluation, machine: M
  ) -> ThermalPropagationRound {
    unsafe propagation.pointee.propagate(
      evaluation: evaluation,
      programFrequency: { cluster, evaluation in
        machine.powerThermalProgramFrequency(cluster: cluster, evaluation: evaluation) {
          governor, programMaximum in
          ThermalClusterPressure.program(
            evaluation: evaluation, governor: &governor, programMaximum: programMaximum)
        }
      },
      frequencyKept: { cluster, application in
        machine.powerThermalFrequencyKept(cluster: cluster, application: application)
      },
      enforce: { cluster, decision in
        machine.powerThermalEnforce(cluster: cluster, decision: decision)
      })
  }

  /// Service at most `limit` due firmware sensors, evaluate the zones those
  /// samples changed, propagate the evaluation to every cluster and answer
  /// the next poll deadline. The machine's `powerReadThermalSensor` and
  /// thermal propagation hooks run under the thermal lock; they are bounded
  /// non-sleeping hardware/scheduler operations and none reenters this space.
  /// Even when no entry is due the evaluation runs, so a sample that has aged
  /// out since the previous poll cannot remain enforceably fresh. This is the
  /// fire entry of the composition's thermal poll timer: the completely
  /// applied evaluation is observed through `powerThermalEvaluationApplied`,
  /// then the moved deadline is announced through
  /// `powerThermalPollDeadlineChanged` before the lock is released, so the
  /// timer the machine programs never names a stale instant.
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
    let round = propagateInForce(evaluation, machine: machine)
    let revision = revisePowerPage(evaluation, round: round, at: now, machine: machine)
    let publication = publishPressure(evaluation, evaluatedAt: now)
    unsafe state.pointee.lastPropagation = round
    unsafe state.pointee.lastPowerPageRevision = revision
    unsafe state.pointee.lastPressurePublication = publication
    machine.powerThermalEvaluationApplied(evaluation, at: now)
    let nextDue = unsafe state.pointee.polls.nextDue
    announcePollDeadline(machine)
    lock.unlock()
    return KernelThermalPollOutcome(
      batch: batch, evaluation: evaluation, propagation: round, nextDue: nextDue,
      pressurePublication: publication, powerPageRevision: revision)
  }

  /// Evaluate every zone at `now` for this machine's form and keep the answer
  /// as the state in force. The caller holds the lock.
  private func evaluateInForce(now: UInt64) -> ThermalZoneEvaluation {
    let evaluation = unsafe state.pointee.zones.evaluate(now: now, form: form)
    unsafe state.pointee.inForce = evaluation
    unsafe state.pointee.evaluatedAt = now
    return evaluation
  }

  /// Evaluate at `now`, keep the answer as the state in force, propagate it
  /// through every frequency cluster and return the process-visible value.
  /// Propagation runs under the thermal lock so a sample or removal cannot
  /// reorder between the evaluation the service observes and the enforcement
  /// the machine receives; the machine's contracts bound that programming.
  /// `powerThermalEvaluationApplied` observes the transition after its
  /// enforcement and publications and before that lock is released.
  // Invariant: As for `withZoneTable`; none of the machine's thermal hooks
  // reenters this space.
  public func evaluateAndApply<M: PowerCallMachine>(now: UInt64, machine: M)
    -> ThermalZoneEvaluation
  {
    lock.lock()
    let evaluation = evaluateInForce(now: now)
    let round = propagateInForce(evaluation, machine: machine)
    unsafe state.pointee.lastPropagation = round
    unsafe state.pointee.lastPowerPageRevision = revisePowerPage(
      evaluation, round: round, at: now, machine: machine)
    unsafe state.pointee.lastPressurePublication = publishPressure(evaluation, evaluatedAt: now)
    machine.powerThermalEvaluationApplied(evaluation, at: now)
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
