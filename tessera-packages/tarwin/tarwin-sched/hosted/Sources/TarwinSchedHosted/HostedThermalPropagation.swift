import TarwinPower
import TarwinPowerHosted
import TarwinPowerKernel
import TarwinSchedKernel
import TarwinThermal

// The hosted machine's thermal propagation composition (Tarwin.md section
// 26.4 rule 1). One evaluated zone state is propagated as a machine-wide
// two-phase round: every governed cluster's certified frequency ceiling is
// programmed first, and only after that phase does any cluster install the
// class restrictions and placement answer its frequency evidence requires.
// The registry, propagation table, governors and actuator state are all
// serialized by the composed scheduler's lock, so the evaluation being
// enforced cannot be superseded between its frequency and class halves.

/// One completely applied machine-wide thermal propagation. The round is
/// the fixed table's exact audit of how many clusters were programmed,
/// enforced, escalated or left without positive frequency evidence.
public struct HostedThermalPropagationApplication: Equatable {
  public let evaluation: ThermalZoneEvaluation
  public let round: ThermalPropagationRound

  public init(evaluation: ThermalZoneEvaluation, round: ThermalPropagationRound) {
    self.evaluation = evaluation
    self.round = round
  }
}

/// The scheduler boundary the shared power-kernel frequency composition
/// borrows. Every use of this access in the hosted thermal composition is
/// already inside the composed scheduler lock, so the governor borrow and
/// enforcement are direct: taking the same lock again would be a deadlock,
/// while the serialization contract is already exactly the one required.
private struct HostedKernelFrequencyClusterAccess<Platform: KernelSchedulerPlatform>:
  KernelFrequencyClusterAccess
{
  let propagation: HostedKernelThermalPropagation
  let scheduler: KernelScheduler<Platform>

  func withGovernor<R>(cluster: UInt32, _ body: (inout ClusterGovernor) -> R) -> R? {
    propagation.withGovernorSerialized(cluster: cluster, body)
  }

  func enforceThermalDecision(cluster: UInt32, decision: ThermalPressureDecision) {
    _ = scheduler.enforcePropagatedThermalDecisionLocked(
      cluster: cluster, throttle: decision.throttle,
      thermalHeadroom: decision.thermalHeadroom)
  }
}

private typealias HostedPowerFrequencyComposition<Platform: KernelSchedulerPlatform> =
  KernelFrequencyComposition<
    HostedFrequencyRequestPort, HostedFrequencyActuatorCPUs,
    HostedKernelFrequencyClusterAccess<Platform>
  >

/// A hosted boot-owned thermal zone and propagation composition.
///
/// This is the two-phase counterpart of the hosted scheduler's frequency
/// actuator. The zone registry is fixed storage; the propagation table is
/// indexed by the scheduler's compact cluster numbers; each live cluster has
/// one pinned `ClusterGovernor` made from its board-certified limits. The
/// composition owns no second lock: every operation runs inside the composed
/// scheduler's serialization. Frequency programming goes through the pinned
/// `HostedKernelFrequencyActuator`, which rounds continuous thermal maxima
/// down to certified control points and keeps exact accepted-write evidence.
/// Class enforcement goes through the scheduler's propagated-decision entry,
/// which deliberately does not run a second frequency pass.
///
/// Construction is boot-time allocation. The object, the actuator and the
/// scheduler must have the same machine lifetime. The hosted machine's
/// frequency topology is fixed, so clusters are registered once at pin time;
/// a nil entry in `clusterLimits` is positive boot evidence that the compact
/// cluster is not pressure-governed.
public final class HostedKernelThermalPropagation: @unchecked Sendable {
  /// Zones the pinned registry can hold.
  public let zoneCapacity: Int
  /// Compact clusters registered for propagation, in compact-cluster order.
  public let governedClusters: [UInt32]
  /// Whether skin zones participate in the evaluation, fixed at boot.
  public let handheld: Bool
  /// The machine lifetime's coordinated frequency actuator.
  public let frequencyActuator: HostedKernelFrequencyActuator

  private let zoneSlots: UnsafeMutableBufferPointer<ThermalZoneSlot>
  private let ownerBuckets: UnsafeMutableBufferPointer<Int>
  // Invariant: `zones` is initialized pinned memory for the object's
  // lifetime, mutated only under the composed scheduler's lock.
  private let zones: UnsafeMutablePointer<ThermalZones>
  private let propagationSlots: UnsafeMutableBufferPointer<ThermalPropagationSlot>
  // Invariant: `propagation` is initialized pinned memory for the object's
  // lifetime, mutated only under the composed scheduler's lock.
  private let propagation: UnsafeMutablePointer<ThermalPropagationTable>
  // Invariant: every non-nil entry is an initialized pinned governor for
  // the same lifetime. Entries are written only during boot construction.
  private let governorSlots: UnsafeMutableBufferPointer<UnsafeMutablePointer<ClusterGovernor>?>
  // Invariant: written only under the composed scheduler's lock.
  private var lastRound: ThermalPropagationRound?

  private init(
    zoneCapacity: Int, governed: [UInt32], handheld: Bool,
    frequencyActuator: HostedKernelFrequencyActuator,
    zoneSlots: UnsafeMutableBufferPointer<ThermalZoneSlot>,
    ownerBuckets: UnsafeMutableBufferPointer<Int>,
    zones: UnsafeMutablePointer<ThermalZones>,
    propagationSlots: UnsafeMutableBufferPointer<ThermalPropagationSlot>,
    propagation: UnsafeMutablePointer<ThermalPropagationTable>,
    governorSlots: UnsafeMutableBufferPointer<UnsafeMutablePointer<ClusterGovernor>?>
  ) {
    self.zoneCapacity = zoneCapacity
    self.governedClusters = governed
    self.handheld = handheld
    self.frequencyActuator = frequencyActuator
    self.zoneSlots = zoneSlots
    self.ownerBuckets = ownerBuckets
    self.zones = zones
    self.propagationSlots = propagationSlots
    self.propagation = propagation
    self.governorSlots = governorSlots
  }

  deinit {
    for index in governorSlots.indices {
      if let governor = unsafe governorSlots[index] {
        governor.deinitialize(count: 1)
        governor.deallocate()
      }
    }
    governorSlots.deinitialize()
    governorSlots.deallocate()
    propagation.deinitialize(count: 1)
    propagation.deallocate()
    propagationSlots.deinitialize()
    propagationSlots.deallocate()
    zones.deinitialize(count: 1)
    zones.deallocate()
    zoneSlots.deinitialize()
    zoneSlots.deallocate()
    ownerBuckets.deinitialize()
    ownerBuckets.deallocate()
  }

  private static func destroyConstruction(
    zones: UnsafeMutablePointer<ThermalZones>?,
    zoneSlots: UnsafeMutableBufferPointer<ThermalZoneSlot>,
    ownerBuckets: UnsafeMutableBufferPointer<Int>,
    propagation: UnsafeMutablePointer<ThermalPropagationTable>?,
    propagationSlots: UnsafeMutableBufferPointer<ThermalPropagationSlot>,
    governorSlots: UnsafeMutableBufferPointer<UnsafeMutablePointer<ClusterGovernor>?>
  ) {
    for index in governorSlots.indices {
      if let governor = unsafe governorSlots[index] {
        governor.deinitialize(count: 1)
        governor.deallocate()
      }
    }
    governorSlots.deinitialize()
    governorSlots.deallocate()
    if let propagation {
      propagation.deinitialize(count: 1)
      propagation.deallocate()
    }
    propagationSlots.deinitialize()
    propagationSlots.deallocate()
    if let zones {
      zones.deinitialize(count: 1)
      zones.deallocate()
    }
    zoneSlots.deinitialize()
    zoneSlots.deallocate()
    ownerBuckets.deinitialize()
    ownerBuckets.deallocate()
  }

  /// Pin one machine-wide thermal propagation composition. `clusterLimits`
  /// is indexed by compact cluster number, has exactly one entry for every
  /// cluster in the actuator's certified topology, and `now` is the
  /// boot-clock time at which the governors' first accounting windows open.
  /// Nil when the fixed registry, propagation table or machine frequency
  /// composition is malformed. A nil limits entry is valid and means that
  /// cluster is not pressure-governed; an entry outside the actuator table
  /// would be an orphan and refuses construction instead.
  public static func pin(
    zoneCapacity: Int, ownerBucketCount: Int, handheld: Bool,
    clusterLimits: [ClusterThermalLimits?],
    frequencyActuator: HostedKernelFrequencyActuator, now: UInt64
  ) -> HostedKernelThermalPropagation? {
    guard zoneCapacity > 0, ownerBucketCount > 0, !clusterLimits.isEmpty,
      clusterLimits.count <= Int(UInt32.max),
      clusterLimits.count == frequencyActuator.clusterCount
    else { return nil }

    let slots = UnsafeMutableBufferPointer<ThermalZoneSlot>.allocate(capacity: zoneCapacity)
    slots.initialize(repeating: ThermalZoneSlot())
    let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: ownerBucketCount)
    buckets.initialize(repeating: -1)
    guard let registry = ThermalZones(slots: slots, ownerBuckets: buckets) else {
      slots.deinitialize()
      slots.deallocate()
      buckets.deinitialize()
      buckets.deallocate()
      return nil
    }
    let zoneStorage = UnsafeMutablePointer<ThermalZones>.allocate(capacity: 1)
    zoneStorage.initialize(to: registry)

    let propagationSlots = UnsafeMutableBufferPointer<ThermalPropagationSlot>.allocate(
      capacity: clusterLimits.count)
    propagationSlots.initialize(repeating: ThermalPropagationSlot())
    guard let table = ThermalPropagationTable(slots: propagationSlots) else {
      propagationSlots.deinitialize()
      propagationSlots.deallocate()
      zoneStorage.deinitialize(count: 1)
      zoneStorage.deallocate()
      slots.deinitialize()
      slots.deallocate()
      buckets.deinitialize()
      buckets.deallocate()
      return nil
    }
    let propagationStorage = UnsafeMutablePointer<ThermalPropagationTable>.allocate(capacity: 1)
    propagationStorage.initialize(to: table)

    let governorSlots = UnsafeMutableBufferPointer<UnsafeMutablePointer<ClusterGovernor>?>.allocate(
      capacity: clusterLimits.count)
    governorSlots.initialize(repeating: nil)
    var governed: [UInt32] = []
    for (index, certified) in clusterLimits.enumerated() {
      guard let certified, let cluster = UInt32(exactly: index) else { continue }
      let governor = UnsafeMutablePointer<ClusterGovernor>.allocate(capacity: 1)
      governor.initialize(to: ClusterGovernor(limits: certified, now: now))
      governorSlots[index] = governor
      guard unsafe propagationStorage.pointee.register(cluster: cluster, limits: certified) else {
        governor.deinitialize(count: 1)
        governor.deallocate()
        governorSlots[index] = nil
        destroyConstruction(
          zones: zoneStorage, zoneSlots: slots, ownerBuckets: buckets,
          propagation: propagationStorage, propagationSlots: propagationSlots,
          governorSlots: governorSlots)
        return nil
      }
      governed.append(cluster)
    }

    return HostedKernelThermalPropagation(
      zoneCapacity: zoneCapacity, governed: governed, handheld: handheld,
      frequencyActuator: frequencyActuator,
      zoneSlots: slots, ownerBuckets: buckets, zones: zoneStorage,
      propagationSlots: propagationSlots, propagation: propagationStorage,
      governorSlots: governorSlots)
  }

  /// The zone registry's live-zone count for boot/test audit. Mutation is
  /// scheduler-serialized; readers use it where no concurrent mutation is
  /// part of the composition under test.
  public var zoneCount: Int {
    unsafe zones.pointee.count
  }

  private func governorStorage(cluster: UInt32) -> UnsafeMutablePointer<ClusterGovernor>? {
    guard let index = Int(exactly: cluster), index < governorSlots.count else { return nil }
    return unsafe governorSlots[index]
  }

  /// Borrow a pinned governor inside the scheduler serialization the caller
  /// already holds. Nil is the exact no-such-cluster answer the shared
  /// frequency composition requires.
  // Invariant: the governor entry is initialized pinned memory; the caller
  // guarantees exclusive scheduler-serialized access.
  fileprivate func withGovernorSerialized<R>(
    cluster: UInt32, _ body: (inout ClusterGovernor) -> R
  ) -> R? {
    guard let governor = governorStorage(cluster: cluster) else { return nil }
    return unsafe body(&governor.pointee)
  }

  private func kernelFrequency<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>
  ) -> HostedPowerFrequencyComposition<Platform> {
    let access = HostedKernelFrequencyClusterAccess(propagation: self, scheduler: scheduler)
    return frequencyActuator.kernelFrequencyComposition(access: access)
  }

  /// Program one cluster through the shared power-kernel frequency
  /// composition. The hosted actuator itself is the observer, so every
  /// accepted write crosses the same exact accounting boundary as a
  /// scheduler-initiated frequency pass.
  // Invariant: as `withGovernorSerialized`.
  private func programFrequency<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32,
    evaluation: ThermalZoneEvaluation, now: UInt64
  ) -> ThermalFrequencyApplication? {
    let frequency = kernelFrequency(scheduler: scheduler)
    var observer = frequencyActuator
    return frequency.programThermalFrequency(
      cluster: cluster, evaluation: evaluation, now: now, observer: &observer
    ) { governor, programMaximum in
      ThermalClusterPressure.program(
        evaluation: evaluation, governor: &governor, programMaximum: programMaximum)
    }
  }

  /// Positive enforcement evidence of one committed application, using the
  /// shared composition's exact converged-and-unrefused rule rather than a
  /// hosted copy of it.
  private func frequencyKept<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32,
    application: ThermalFrequencyApplication
  ) -> Bool {
    kernelFrequency(scheduler: scheduler).frequencyKept(cluster: cluster, application: application)
  }

  /// The continuous frequency ceiling the cluster governor currently
  /// admits, zero when no certified write is in force and nil when the
  /// cluster is not pressure-governed. This locked form is read inside the
  /// scheduler's frequency serialization, normally by
  /// `thermalCeilingHz(cluster:)` of a `HostedKernelThermalPropagationOwner`;
  /// it is continuous rather than the rounded actuator point because the
  /// scheduler's own frequency selection must apply the same certified
  /// rounding against its operating-point table.
  // Invariant: the composed scheduler lock is held.
  public func frequencyCeilingHzLocked(cluster: UInt32) -> UInt64? {
    guard let governor = governorStorage(cluster: cluster) else { return nil }
    return unsafe governor.pointee.maximumHz
  }

  /// Serialized audit form of `frequencyCeilingHzLocked` for composition
  /// code outside the scheduler frequency pass.
  public func frequencyCeilingHz<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32
  ) -> UInt64? {
    let mask = scheduler.enter()
    let ceiling = frequencyCeilingHzLocked(cluster: cluster)
    scheduler.leave(mask)
    return ceiling
  }

  /// Drain the calling CPU's exact frequency boundaries inside the
  /// serialization that programmed them. Operations here run on a composed
  /// processor; nil hosted-machine CPU evidence means the caller violated
  /// that machine boundary, in which case there is also no per-CPU register
  /// whose boundary this operation owes.
  // Invariant: the scheduler lock is held.
  private func drainFrequencyBoundaries<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>
  ) {
    if let cpu = frequencyActuator.machine.currentCPU {
      scheduler.drainFrequencyBoundariesLocked(on: cpu)
    }
  }

  /// Run the two propagation phases and drain the calling CPU's exact local
  /// frequency boundaries before the serialization can release a thread.
  /// The drain is mandatory because these writes are made by the thermal
  /// composition rather than by the scheduler's own periodic frequency pass.
  // Invariant: the scheduler lock is held and all pinned tables are used
  // only inside this serialization.
  private func propagateLocked<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, evaluation: ThermalZoneEvaluation, now: UInt64
  ) -> ThermalPropagationRound {
    let frequency = kernelFrequency(scheduler: scheduler)
    let round = unsafe propagation.pointee.propagate(
      evaluation: evaluation,
      programFrequency: { cluster, evaluation in
        programFrequency(
          scheduler: scheduler, cluster: cluster, evaluation: evaluation, now: now)
      },
      frequencyKept: { cluster, application in
        frequencyKept(scheduler: scheduler, cluster: cluster, application: application)
      },
      enforce: { cluster, decision in
        frequency.enforceThermal(cluster: cluster, decision: decision)
      })
    drainFrequencyBoundaries(scheduler: scheduler)
    lastRound = round
    return round
  }

  /// Apply one already evaluated machine state. This is the composition's
  /// direct power-kernel boundary; zone event entry points below first make
  /// that evaluation from the pinned registry.
  @discardableResult
  public func apply<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, evaluation: ThermalZoneEvaluation, now: UInt64
  ) -> HostedThermalPropagationApplication {
    let mask = scheduler.enter()
    let round = propagateLocked(scheduler: scheduler, evaluation: evaluation, now: now)
    scheduler.leave(mask)
    return HostedThermalPropagationApplication(evaluation: evaluation, round: round)
  }

  /// Set or clear one cluster's policy frequency ceiling for the power
  /// policy space. `apply` is that space's authority-bearing operation; this
  /// machine implementation only supplies the pinned governor and certified
  /// programming closure after the shared composition has rounded a nonzero
  /// continuous ceiling down. The scheduler serialization is inside the
  /// caller's power-policy serialization, exactly as the machine contract
  /// requires, and covers the exact frequency-accounting drain.
  @discardableResult
  public func powerFrequencyCeiling<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32, hertz: UInt64, now: UInt64,
    apply: (inout ClusterGovernor, UInt64, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication {
    let mask = scheduler.enter()
    let frequency = kernelFrequency(scheduler: scheduler)
    var observer = frequencyActuator
    let result = frequency.frequencyCeiling(
      cluster: cluster, hertz: hertz, now: now, observer: &observer, apply: apply)
    drainFrequencyBoundaries(scheduler: scheduler)
    scheduler.leave(mask)
    return result
  }

  /// Install or clear firmware's present frequency ceiling for its firmware
  /// authority. `apply` is the authority-bearing governor operation. The
  /// continuous firmware value is preserved exactly while the actuator
  /// request is rounded down; an unsatisfiable firmware ceiling remains in
  /// force with no positive admitted frequency rather than being forgotten
  /// or replaced by an uncertified write.
  @discardableResult
  public func firmwareFrequencyCeiling<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32, hertz: UInt64, now: UInt64,
    apply: (inout ClusterGovernor, UInt64, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication {
    let mask = scheduler.enter()
    let frequency = kernelFrequency(scheduler: scheduler)
    var observer = frequencyActuator
    let result = frequency.firmwareFrequencyCeiling(
      cluster: cluster, hertz: hertz, now: now, observer: &observer, apply: apply)
    drainFrequencyBoundaries(scheduler: scheduler)
    scheduler.leave(mask)
    return result
  }

  /// Mark firmware frequency input lost. This is distinct from clearing the
  /// ceiling: the last number remains audit evidence but cannot admit new
  /// execution, so programming frequency zero normally fails closed with
  /// `.unsatisfiable` until a valid firmware ceiling replaces it.
  @discardableResult
  public func invalidateFirmwareFrequencyCeiling<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32, now: UInt64,
    apply: (inout ClusterGovernor, (UInt64) -> Bool) -> Bool
  ) -> PowerFrequencyCeilingApplication {
    let mask = scheduler.enter()
    let frequency = kernelFrequency(scheduler: scheduler)
    let result = frequency.invalidateFirmwareFrequencyCeiling(
      cluster: cluster, now: now, apply: apply)
    drainFrequencyBoundaries(scheduler: scheduler)
    scheduler.leave(mask)
    return result
  }

  /// Program the frequency half of one evaluated thermal state for the
  /// power thermal space. `apply` is the space's pressure operation — in the
  /// normal composition `ThermalClusterPressure.program` — not a replacement
  /// policy invented at this machine boundary. The shared frequency
  /// composition supplies the pinned governor and certified actuator
  /// programming closure; this object supplies scheduler serialization and
  /// drains the calling CPU's exact accepted-write boundary before leaving.
  @discardableResult
  public func powerThermalProgramFrequency<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32,
    evaluation: ThermalZoneEvaluation, now: UInt64,
    apply: (inout ClusterGovernor, (UInt64) -> Bool) -> ThermalFrequencyApplication
  ) -> ThermalFrequencyApplication? {
    let mask = scheduler.enter()
    let frequency = kernelFrequency(scheduler: scheduler)
    var observer = frequencyActuator
    let application = frequency.programThermalFrequency(
      cluster: cluster, evaluation: evaluation, now: now, observer: &observer,
      apply: apply)
    drainFrequencyBoundaries(scheduler: scheduler)
    scheduler.leave(mask)
    return application
  }

  /// Positive evidence that the frequency application committed for one
  /// cluster is in force, using the shared converged-and-unrefused rule
  /// under the same scheduler serialization as the frequency pass.
  public func powerThermalFrequencyKept<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32,
    application: ThermalFrequencyApplication
  ) -> Bool {
    let mask = scheduler.enter()
    let kept = kernelFrequency(scheduler: scheduler).frequencyKept(
      cluster: cluster, application: application)
    scheduler.leave(mask)
    return kept
  }

  /// Install the scheduler half of one propagated thermal decision. This
  /// entry performs no frequency pass: the propagation protocol has already
  /// finished that phase machine-wide, and rerunning frequency selection
  /// here would reorder the §26.4 protection steps.
  public func powerThermalEnforce<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32,
    decision: ThermalPressureDecision
  ) {
    let mask = scheduler.enter()
    kernelFrequency(scheduler: scheduler).enforceThermal(cluster: cluster, decision: decision)
    scheduler.leave(mask)
  }

  /// The newest machine-wide propagation round, read under the same
  /// scheduler serialization that writes it.
  public func propagationRound<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>
  ) -> ThermalPropagationRound? {
    let mask = scheduler.enter()
    let round = lastRound
    scheduler.leave(mask)
    return round
  }

  /// The newest propagation target and decision of one compact cluster,
  /// read under the scheduler serialization.
  public func propagationTarget<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32
  ) -> ThermalPropagationTarget? {
    let mask = scheduler.enter()
    let target = unsafe propagation.pointee.target(cluster: cluster)
    scheduler.leave(mask)
    return target
  }

  /// Refresh positive enforcement evidence for the frequency application
  /// already committed to `cluster`. The thermal evaluation is unchanged:
  /// this entry is for asynchronous or coordinated hardware whose writes
  /// converge or are lost after the original round. When the recomputed
  /// decision differs, exactly one propagated scheduler enforcement is
  /// installed inside the same serialization.
  @discardableResult
  public func refreshFrequencyEvidence<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, cluster: UInt32
  ) -> ThermalEvidenceRefresh? {
    let mask = scheduler.enter()
    guard let latest = unsafe propagation.pointee.target(cluster: cluster)?.latest else {
      scheduler.leave(mask)
      return nil
    }
    // The decision preserves every field of the application it was made
    // from; reconstructing that value here adds no new thermal evidence, it
    // only gives the shared frequency rule the exact committed application
    // it must re-judge.
    let application = ThermalFrequencyApplication(
      measuredBand: latest.measuredBand, inputComplete: latest.inputComplete,
      ceilingHz: latest.ceilingHz, actuatorAccepted: latest.actuatorAccepted,
      cpuThrottlePercent: latest.cpuThrottlePercent)
    let kept = frequencyKept(scheduler: scheduler, cluster: cluster, application: application)
    let refresh = unsafe propagation.pointee.refreshFrequencyEvidence(
      cluster: cluster, ceilingKept: kept
    ) { cluster, decision in
      _ = scheduler.enforcePropagatedThermalDecisionLocked(
        cluster: cluster, throttle: decision.throttle,
        thermalHeadroom: decision.thermalHeadroom)
    }
    scheduler.leave(mask)
    return refresh
  }

  /// Register one thermal zone for a sensor authority. Zero is the power
  /// contract's exact refusal: a zero owner, a zero freshness window,
  /// impossible threshold ordering or a full fixed table.
  public func registerZone<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, origin: ThermalZoneOrigin,
    role: ThermalZoneRole, fair: Int, serious: Int, critical: Int, staleAfter: UInt64
  ) -> UInt64 {
    let mask = scheduler.enter()
    let id = unsafe zones.pointee.register(
      owner: owner, origin: origin, role: role, fair: fair, serious: serious,
      critical: critical, staleAfter: staleAfter)
    scheduler.leave(mask)
    return id
  }

  /// Record one sensor sample and propagate the newer machine evaluation.
  /// Nil means the registry refused the sample, so no frequency or class
  /// state changed. An accepted sample always completes a propagation round:
  /// repeating the same visible band is still the composition's opportunity
  /// to retry negative frequency evidence rather than leaving it forgotten.
  public func recordTemperature<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, id: UInt64, millidegrees: Int,
    now: UInt64
  ) -> HostedThermalPropagationApplication? {
    let mask = scheduler.enter()
    guard unsafe zones.pointee.record(owner: owner, id: id, millidegrees: millidegrees, now: now)
    else {
      scheduler.leave(mask)
      return nil
    }
    let evaluation = unsafe zones.pointee.evaluate(now: now, handheld: handheld)
    let round = propagateLocked(scheduler: scheduler, evaluation: evaluation, now: now)
    scheduler.leave(mask)
    return HostedThermalPropagationApplication(evaluation: evaluation, round: round)
  }

  /// Forget one zone's sample with its owner's authority and propagate the
  /// evaluation of the remaining input. Incomplete input fails closed to
  /// Critical inside the evaluation and governor chain.
  public func invalidateSample<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, id: UInt64, now: UInt64
  ) -> HostedThermalPropagationApplication? {
    let mask = scheduler.enter()
    guard unsafe zones.pointee.invalidateSample(owner: owner, id: id) else {
      scheduler.leave(mask)
      return nil
    }
    let evaluation = unsafe zones.pointee.evaluate(now: now, handheld: handheld)
    let round = propagateLocked(scheduler: scheduler, evaluation: evaluation, now: now)
    scheduler.leave(mask)
    return HostedThermalPropagationApplication(evaluation: evaluation, round: round)
  }

  /// Replace one zone's certified thresholds with its owner's authority and
  /// propagate the evaluation they select. False changes nothing.
  public func updateThresholds<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, id: UInt64,
    fair: Int, serious: Int, critical: Int, now: UInt64
  ) -> HostedThermalPropagationApplication? {
    let mask = scheduler.enter()
    guard unsafe zones.pointee.updateThresholds(
      owner: owner, id: id, fair: fair, serious: serious, critical: critical)
    else {
      scheduler.leave(mask)
      return nil
    }
    let evaluation = unsafe zones.pointee.evaluate(now: now, handheld: handheld)
    let round = propagateLocked(scheduler: scheduler, evaluation: evaluation, now: now)
    scheduler.leave(mask)
    return HostedThermalPropagationApplication(evaluation: evaluation, round: round)
  }

  /// Remove one zone with its owner's authority and propagate the evaluation
  /// of the remaining zones. False changes nothing.
  public func removeZone<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, id: UInt64, now: UInt64
  ) -> HostedThermalPropagationApplication? {
    let mask = scheduler.enter()
    guard unsafe zones.pointee.remove(owner: owner, id: id) else {
      scheduler.leave(mask)
      return nil
    }
    let evaluation = unsafe zones.pointee.evaluate(now: now, handheld: handheld)
    let round = propagateLocked(scheduler: scheduler, evaluation: evaluation, now: now)
    scheduler.leave(mask)
    return HostedThermalPropagationApplication(evaluation: evaluation, round: round)
  }

  /// Remove every zone of a dead or unplugged sensor authority and propagate
  /// the surviving evaluation. A machine left with no zones is incomplete
  /// input and fails closed, never an unconstrained cool machine.
  @discardableResult
  public func dropOwner<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, now: UInt64
  ) -> HostedThermalPropagationApplication {
    let mask = scheduler.enter()
    unsafe zones.pointee.dropOwner(owner)
    let evaluation = unsafe zones.pointee.evaluate(now: now, handheld: handheld)
    let round = propagateLocked(scheduler: scheduler, evaluation: evaluation, now: now)
    scheduler.leave(mask)
    return HostedThermalPropagationApplication(evaluation: evaluation, round: round)
  }

  /// The power service's explicit refresh point. Re-reading the registry at
  /// `now` is how a sample whose freshness window expired without an event
  /// becomes stale; the resulting evaluation is propagated even when it is
  /// unchanged so negative frequency evidence is retried under the current
  /// machine state.
  @discardableResult
  public func reevaluate<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, now: UInt64
  ) -> HostedThermalPropagationApplication {
    let mask = scheduler.enter()
    let evaluation = unsafe zones.pointee.evaluate(now: now, handheld: handheld)
    let round = propagateLocked(scheduler: scheduler, evaluation: evaluation, now: now)
    scheduler.leave(mask)
    return HostedThermalPropagationApplication(evaluation: evaluation, round: round)
  }
}

/// A hosted scheduler owner whose independent thermal frequency ceiling is
/// the ceiling enforced by a pinned thermal propagation composition. The
/// hook runs inside the scheduler lock, so reading the pinned governor here
/// adds no second serialization. Ungoverned clusters retain the platform's
/// unconstrained answer; a governed cluster with no positive certified
/// frequency evidence answers zero rather than a stale maximum.
public protocol HostedKernelThermalPropagationOwner: HostedKernelFrequencyOwner {
  /// The machine lifetime's thermal propagation composition.
  static var thermalPropagation: HostedKernelThermalPropagation { get }
}

extension HostedKernelThermalPropagationOwner {
  /// The propagation composition and the scheduler's ordinary frequency
  /// passes must drive the same pinned actuator. Supplying it here makes
  /// that sharing structural rather than a boot-wiring convention.
  public static var frequencyActuator: HostedKernelFrequencyActuator {
    thermalPropagation.frequencyActuator
  }

  @_semantics("tarwin.context.any")
  public static func thermalCeilingHz(cluster: UInt32) -> UInt64 {
    thermalPropagation.frequencyCeilingHzLocked(cluster: cluster) ?? .max
  }
}
