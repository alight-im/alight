import TarwinPower
import TarwinSchedKernel

// The machine-wide thermal composition of the hosted kernel (Tarwin.md
// sections 12.7 rule 1 and 26.4 rule 1). The power contract turns zone
// measurements into one evaluation; the kernel scheduler turns a pressure
// level into the ordered frequency-then-cap reaction of each frequency
// cluster. This object joins the two halves for the machine: it pins the
// zone registry and the board-certified per-cluster limits, and every
// report, invalidation, threshold change or teardown re-evaluates the
// registry and applies the result to every governed cluster inside one
// scheduler-lock serialization. There is no tick behind it (section 17.2
// rule 3): evaluation is driven by the zone events themselves and by the
// power service's explicit refresh points, never by a timer the composition
// arms.

/// What one machine-wide thermal application did. `applied` is false when
/// the evaluation equalled the one already enforced, in which case no
/// cluster ran a frequency pass; the reaction already in force is the same
/// one the evaluation selects. `clusters` carries one entry per governed
/// cluster in compact-cluster order, a nil step where the kernel refused
/// the reaction.
public struct HostedThermalApplication: Equatable {
  public let evaluation: ThermalZoneEvaluation
  public let applied: Bool
  public let clusters: [HostedThermalClusterStep]

  public init(
    evaluation: ThermalZoneEvaluation, applied: Bool, clusters: [HostedThermalClusterStep]
  ) {
    self.evaluation = evaluation
    self.applied = applied
    self.clusters = clusters
  }
}

/// One governed cluster's half of a machine-wide application.
public struct HostedThermalClusterStep: Equatable {
  public let cluster: UInt32
  public let step: KernelThermalPressureStep?

  public init(cluster: UInt32, step: KernelThermalPressureStep?) {
    self.cluster = cluster
    self.step = step
  }
}

/// A hosted boot-owned thermal zone and reaction composition.
///
/// The zone registry is fixed storage: a sensor authority can register at
/// most `zoneCapacity` zones, owner teardown is proportional to that
/// owner's collision chain, and malformed registrations are refused rather
/// than interpreted. The certified limits are boot facts indexed by the
/// scheduler's compact cluster numbering; a cluster with no certified
/// limits is not pressure-governed and no evaluation is applied to it.
///
/// Serialization is the composed scheduler's own lock rather than a second
/// lock of its own: the evaluation a report produces and the reaction the
/// clusters enforce are one atomic transition, so a cooling report can
/// never be enforced behind the heating report it superseded, and a
/// reaction can never be computed from a registry state that no longer
/// exists when it is installed. Every operation therefore runs on a
/// composed processor of the machine, exactly as the scheduler's thread
/// operations do. Construction is boot-time allocation; the object must
/// remain alive for as long as any sensor authority can report.
public final class HostedKernelThermalComposition: @unchecked Sendable {
  /// Zones the pinned registry can hold.
  public let zoneCapacity: Int
  /// Compact clusters with certified limits, in compact-cluster order.
  public let governedClusters: [UInt32]
  /// Whether skin zones participate in the evaluation (section 26.4's
  /// handheld form factor fact, fixed at boot).
  public let handheld: Bool

  private let limits: [UInt32: ClusterThermalLimits]
  private let zoneSlots: UnsafeMutableBufferPointer<ThermalZoneSlot>
  private let ownerBuckets: UnsafeMutableBufferPointer<Int>
  // Invariant: `zones` is initialized pinned memory for the object's
  // lifetime, mutated only under the composed scheduler's lock.
  private let zones: UnsafeMutablePointer<ThermalZones>
  // Invariant: written only under the composed scheduler's lock, the
  // evaluation last enforced on every governed cluster.
  private var lastApplied: ThermalZoneEvaluation?

  private init(
    zoneCapacity: Int, governed: [UInt32], handheld: Bool,
    limits: [UInt32: ClusterThermalLimits],
    zoneSlots: UnsafeMutableBufferPointer<ThermalZoneSlot>,
    ownerBuckets: UnsafeMutableBufferPointer<Int>,
    zones: UnsafeMutablePointer<ThermalZones>
  ) {
    self.zoneCapacity = zoneCapacity
    self.governedClusters = governed
    self.handheld = handheld
    self.limits = limits
    self.zoneSlots = zoneSlots
    self.ownerBuckets = ownerBuckets
    self.zones = zones
  }

  deinit {
    zones.deinitialize(count: 1)
    zones.deallocate()
    zoneSlots.deallocate()
    ownerBuckets.deallocate()
  }

  /// Pin one machine-wide thermal composition. `clusterLimits` is indexed
  /// by compact cluster number; a nil entry means the cluster has no
  /// certified thermal geometry and is left out of every application. Nil
  /// when the geometry is malformed or any certified limits cannot form the
  /// exact monotone ladder the scheduler enforces — boot facts that
  /// contradict themselves are a boot refusal, never a partially enforced
  /// machine. `ownerBucketCount` sizes the owner hash table and must be a
  /// power of two, as the power contract's registry requires.
  public static func pin(
    zoneCapacity: Int, ownerBucketCount: Int, handheld: Bool,
    clusterLimits: [ClusterThermalLimits?]
  ) -> HostedKernelThermalComposition? {
    guard zoneCapacity > 0, ownerBucketCount > 0, !clusterLimits.isEmpty else { return nil }
    let slots = UnsafeMutableBufferPointer<ThermalZoneSlot>.allocate(capacity: zoneCapacity)
    slots.initialize(repeating: ThermalZoneSlot())
    let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: ownerBucketCount)
    buckets.initialize(repeating: -1)
    guard let registry = ThermalZones(slots: slots, ownerBuckets: buckets) else {
      slots.deallocate()
      buckets.deallocate()
      return nil
    }
    var governed: [UInt32] = []
    var limits: [UInt32: ClusterThermalLimits] = [:]
    for (index, certified) in clusterLimits.enumerated() {
      guard let certified else { continue }
      // The ladder conversion is the composition's own validation that the
      // certified fractions form the ordered reaction of section 26.4; an
      // unconvertible table is refused rather than reinterpreted.
      guard thermalResponseLadder(limits: certified) != nil,
        let cluster = UInt32(exactly: index)
      else {
        slots.deallocate()
        buckets.deallocate()
        return nil
      }
      governed.append(cluster)
      limits[cluster] = certified
    }
    let storage = UnsafeMutablePointer<ThermalZones>.allocate(capacity: 1)
    storage.initialize(to: registry)
    return HostedKernelThermalComposition(
      zoneCapacity: zoneCapacity, governed: governed, handheld: handheld,
      limits: limits, zoneSlots: slots, ownerBuckets: buckets, zones: storage)
  }

  /// The zone registry's live-zone count, for composition audit. Reads under
  /// the caller's own serialization; boot and test inspection use it where
  /// no reaction is needed.
  public var zoneCount: Int {
    zones.pointee.count
  }

  /// Evaluate the registry now and apply the result to every governed
  /// cluster, inside the scheduler serialization the caller already entered
  /// through `run`. Returns nil rather than a partial machine state only
  /// when no application was needed: the step list is empty because the
  /// enforced evaluation is already the selected one.
  // Invariant: `zones` is pinned for the composition's lifetime; every
  // mutation and application here runs inside the one scheduler-lock
  // serialization `body` establishes.
  private func applyEvaluationLocked<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, evaluation: ThermalZoneEvaluation, force: Bool
  ) -> HostedThermalApplication {
    guard force || evaluation != lastApplied else {
      return HostedThermalApplication(evaluation: evaluation, applied: false, clusters: [])
    }
    var steps: [HostedThermalClusterStep] = []
    steps.reserveCapacity(governedClusters.count)
    for cluster in governedClusters {
      guard let certified = limits[cluster] else { continue }
      let step = scheduler.applyHostedThermalPressureLocked(
        cluster: cluster, evaluation: evaluation, limits: certified)
      steps.append(HostedThermalClusterStep(cluster: cluster, step: step))
    }
    lastApplied = evaluation
    return HostedThermalApplication(evaluation: evaluation, applied: true, clusters: steps)
  }

  /// Register one thermal zone for a sensor authority. Zero refuses the
  /// registration exactly as the power contract's registry does: a zero
  /// owner, a zero freshness window, impossible threshold ordering or a full
  /// table. Registration changes no sample and therefore forces no
  /// application; the zone's first report or invalidation evaluates it.
  public func registerZone<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, origin: ThermalZoneOrigin,
    role: ThermalZoneRole, fair: Int, serious: Int, critical: Int, staleAfter: UInt64
  ) -> UInt64 {
    let mask = scheduler.enter()
    let id = zones.pointee.register(
      owner: owner, origin: origin, role: role, fair: fair, serious: serious,
      critical: critical, staleAfter: staleAfter)
    scheduler.leave(mask)
    return id
  }

  /// Record one sensor sample and enforce the machine's newer evaluation.
  /// Nil means the power contract refused the sample — a dead zone handle,
  /// a foreign owner or boot time moving backwards — in which case nothing
  /// is evaluated or enforced. An accepted sample whose evaluation equals
  /// the enforced one costs no frequency pass.
  public func recordTemperature<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, id: UInt64, millidegrees: Int,
    now: UInt64
  ) -> HostedThermalApplication? {
    let mask = scheduler.enter()
    guard zones.pointee.record(owner: owner, id: id, millidegrees: millidegrees, now: now)
    else {
      scheduler.leave(mask)
      return nil
    }
    let evaluation = zones.pointee.evaluate(now: now, handheld: handheld)
    let application = applyEvaluationLocked(
      scheduler: scheduler, evaluation: evaluation, force: false)
    scheduler.leave(mask)
    return application
  }

  /// Forget one zone's sample with its owner's authority and enforce the
  /// evaluation of the remaining input. The zone itself still constrains
  /// the machine: with no current measurement it is incomplete input and
  /// fails closed to Critical, exactly as the power contract has it.
  public func invalidateSample<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, id: UInt64, now: UInt64
  ) -> HostedThermalApplication? {
    let mask = scheduler.enter()
    guard zones.pointee.invalidateSample(owner: owner, id: id) else {
      scheduler.leave(mask)
      return nil
    }
    let evaluation = zones.pointee.evaluate(now: now, handheld: handheld)
    let application = applyEvaluationLocked(
      scheduler: scheduler, evaluation: evaluation, force: false)
    scheduler.leave(mask)
    return application
  }

  /// Replace one zone's certified thresholds with its owner's authority and
  /// enforce the evaluation they select. False changes nothing, exactly as
  /// the registry has it.
  public func updateThresholds<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, id: UInt64,
    fair: Int, serious: Int, critical: Int, now: UInt64
  ) -> HostedThermalApplication? {
    let mask = scheduler.enter()
    guard zones.pointee.updateThresholds(
      owner: owner, id: id, fair: fair, serious: serious, critical: critical)
    else {
      scheduler.leave(mask)
      return nil
    }
    let evaluation = zones.pointee.evaluate(now: now, handheld: handheld)
    let application = applyEvaluationLocked(
      scheduler: scheduler, evaluation: evaluation, force: false)
    scheduler.leave(mask)
    return application
  }

  /// Remove one zone with its owner's authority and enforce the evaluation
  /// of the remaining zones. False changes nothing.
  public func removeZone<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, id: UInt64, now: UInt64
  ) -> HostedThermalApplication? {
    let mask = scheduler.enter()
    guard zones.pointee.remove(owner: owner, id: id) else {
      scheduler.leave(mask)
      return nil
    }
    let evaluation = zones.pointee.evaluate(now: now, handheld: handheld)
    let application = applyEvaluationLocked(
      scheduler: scheduler, evaluation: evaluation, force: false)
    scheduler.leave(mask)
    return application
  }

  /// Remove every zone of a dead or unplugged sensor authority and enforce
  /// the evaluation of the surviving input. A machine left with no zones at
  /// all evaluates as incomplete input and fails closed, never as an
  /// unconstrained cool machine.
  public func dropOwner<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, owner: UInt64, now: UInt64
  ) -> HostedThermalApplication {
    let mask = scheduler.enter()
    zones.pointee.dropOwner(owner)
    let evaluation = zones.pointee.evaluate(now: now, handheld: handheld)
    let application = applyEvaluationLocked(
      scheduler: scheduler, evaluation: evaluation, force: false)
    scheduler.leave(mask)
    return application
  }

  /// The power service's explicit refresh point: re-read the registry at
  /// the present boot time, which is how a sample whose freshness window
  /// expired without any event becomes the stale input it is. The
  /// application is normally applied only when the evaluation changed;
  /// `force` re-enforces the unchanged evaluation, the service's evidence
  /// that a hardware transition outstanding since the original report is
  /// being retried rather than forgotten.
  public func reevaluate<Platform: KernelSchedulerPlatform>(
    scheduler: KernelScheduler<Platform>, now: UInt64, force: Bool = false
  ) -> HostedThermalApplication {
    let mask = scheduler.enter()
    let evaluation = zones.pointee.evaluate(now: now, handheld: handheld)
    let application = applyEvaluationLocked(
      scheduler: scheduler, evaluation: evaluation, force: force)
    scheduler.leave(mask)
    return application
  }
}
