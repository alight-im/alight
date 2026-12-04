import TarwinPower

/// One cluster registered for thermal-pressure propagation. Cluster numbers
/// are the compact numbers of the scheduler's frequency domains, so lookup is
/// direct and no thermal operation depends on a hash or a scan of empty
/// capacity.
public struct ThermalPropagationTarget {
  public let cluster: UInt32
  public let limits: ClusterThermalLimits
  /// Propagation rounds this target has completed. Rounds are enforcement
  /// epochs, not a history a reader has to walk.
  public let rounds: UInt64
  public let latest: ThermalPressureDecision?

  public init(
    cluster: UInt32, limits: ClusterThermalLimits, rounds: UInt64,
    latest: ThermalPressureDecision?
  ) {
    self.cluster = cluster
    self.limits = limits
    self.rounds = rounds
    self.latest = latest
  }
}

/// The result of updating positive frequency-enforcement evidence after the
/// round that committed an application. Frequency hardware can answer or reach
/// an accepted operating point after the thermal evaluation that chose it;
/// this refresh is how that later evidence lifts an escalation, or how lost
/// evidence reinstates it, without inventing a new process-visible thermal
/// state.
public struct ThermalEvidenceRefresh: Equatable {
  public let cluster: UInt32
  public let previous: ThermalPressureDecision?
  public let decision: ThermalPressureDecision
  /// Whether the scheduler/placement decision changed. `enforce` is invoked
  /// only when it did.
  public let changed: Bool

  public init(
    cluster: UInt32, previous: ThermalPressureDecision?,
    decision: ThermalPressureDecision, changed: Bool
  ) {
    self.cluster = cluster
    self.previous = previous
    self.decision = decision
    self.changed = changed
  }
}

public struct ThermalPropagationSlot {
  fileprivate var active = false
  fileprivate var activePrevious = -1, activeNext = -1
  fileprivate var cluster: UInt32 = 0
  fileprivate var limits: ClusterThermalLimits?
  fileprivate var application: ThermalFrequencyApplication?
  fileprivate var decision: ThermalPressureDecision?
  fileprivate var rounds: UInt64 = 0
  public init() {}
}

/// Counts and worst-case evidence of one machine-wide propagation round.
/// A round first programs every active cluster's frequency ceiling and only
/// then propagates the resulting class enforcement decisions. That ordering
/// is the §26.4 order at machine scope: no cluster's work classes are
/// restricted before every cluster has been given the earlier, less
/// disruptive frequency step.
public struct ThermalPropagationRound: Equatable {
  public let sequence: UInt64
  public let visibleBand: ThermalBand
  public let inputComplete: Bool
  /// Active clusters the round visited.
  public internal(set) var targets = 0
  /// Clusters for which the composition produced a frequency application.
  public internal(set) var programmed = 0
  /// Clusters whose frequency step has positive enforcement evidence.
  public internal(set) var frequencyEnforced = 0
  /// Clusters whose scheduler enforcement is stricter than the measured
  /// thermal state because the frequency step was not enforced.
  public internal(set) var escalated = 0
  /// Clusters whose actuator refused the frequency ceiling.
  public internal(set) var actuatorRefusals = 0
  /// Clusters for which the composition could not even produce an
  /// application. They are propagated as fully unenforced.
  public internal(set) var missingPrograms = 0
  /// Clusters that placement may treat as having spare thermal capacity.
  public internal(set) var headroom = 0

  public init(sequence: UInt64, visibleBand: ThermalBand, inputComplete: Bool) {
    self.sequence = sequence
    self.visibleBand = visibleBand
    self.inputComplete = inputComplete
  }
}

/// Fixed-capacity multi-cluster propagation engine. The table owns only the
/// compact cluster registry, the per-cluster board limits and the newest
/// decision. The composition still owns the serialized governors, frequency
/// hardware, scheduler coordinators and locks; the two closures of
/// `propagate` are where it joins them.
///
/// `propagate` has two phases. In the first it asks `programFrequency` for
/// every active cluster and stores the application. In the second it asks
/// `frequencyKept` for positive evidence, forms the §26.4 escalation decision
/// and calls `enforce`. Neither closure may reenter the table, sleep, or use
/// it after the round. A missing application is treated as an unenforced zero
/// ceiling: the machine must not continue unrestricted merely because its
/// composition failed to name a cluster.
///
/// The caller serializes the table. Registration, removal and lookup are
/// constant-time because cluster numbers are compact; a propagation round
/// follows the live-registration list rather than empty fixed capacity.
@safe
public struct ThermalPropagationTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<ThermalPropagationSlot>
  private var activeHead = -1, activeTail = -1
  public private(set) var count = 0
  public private(set) var roundSequence: UInt64 = 0
  public var limit: Int { unsafe slots.count }

  /// `slots` is caller-pinned for the table's life. Slot indexes are cluster
  /// numbers; every slot must be the zero-initialized `ThermalPropagationSlot`.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffer is initialized, pinned for the table's lifetime and used by
  // nothing else. Every access is either at a cluster index checked against
  // the count or at an index taken from the table's own live links.
  @unsafe public init?(slots: UnsafeMutableBufferPointer<ThermalPropagationSlot>) {
    // Cluster numbers are UInt32 domain indexes; a wider table could never be
    // registered correctly, so refuse it rather than truncating its capacity.
    guard slots.count <= Int(UInt32.max) else { return nil }
    for index in slots.indices {
      guard unsafe !slots[index].active, unsafe slots[index].activePrevious == -1,
        unsafe slots[index].activeNext == -1, unsafe slots[index].cluster == 0,
        unsafe slots[index].limits == nil, unsafe slots[index].application == nil,
        unsafe slots[index].decision == nil, unsafe slots[index].rounds == 0
      else { return nil }
    }
    unsafe self.slots = unsafe slots
  }

  private mutating func linkActive(_ slot: Int) {
    unsafe slots[slot].active = true
    unsafe slots[slot].activePrevious = activeTail
    unsafe slots[slot].activeNext = -1
    if activeTail >= 0 {
      unsafe slots[activeTail].activeNext = slot
    } else {
      activeHead = slot
    }
    activeTail = slot
  }

  private mutating func unlinkActive(_ slot: Int) {
    let previous = unsafe slots[slot].activePrevious
    let next = unsafe slots[slot].activeNext
    if previous >= 0 {
      unsafe slots[previous].activeNext = next
    } else {
      activeHead = next
    }
    if next >= 0 {
      unsafe slots[next].activePrevious = previous
    } else {
      activeTail = previous
    }
    unsafe slots[slot].active = false
    unsafe slots[slot].activePrevious = -1
    unsafe slots[slot].activeNext = -1
  }

  /// Register one compact cluster number with its board-certified thermal
  /// limits. False for a cluster outside the table or one already live. This
  /// is normally boot topology discovery; registration remains available for
  /// a platform that can bring a frequency cluster into the machine later.
  @discardableResult
  public mutating func register(cluster: UInt32, limits: ClusterThermalLimits) -> Bool {
    guard cluster < UInt32(unsafe slots.count) else { return false }
    let slot = Int(cluster)
    guard unsafe !slots[slot].active else { return false }
    unsafe slots[slot].cluster = cluster
    unsafe slots[slot].limits = limits
    unsafe slots[slot].application = nil
    unsafe slots[slot].decision = nil
    unsafe slots[slot].rounds = 0
    linkActive(slot)
    count += 1
    return true
  }

  /// Remove a cluster whose frequency domain has left the machine. Its last
  /// decision is removed with it; callers must already have stopped using the
  /// cluster for placement and dispatch under their own serialization.
  @discardableResult
  public mutating func remove(cluster: UInt32) -> Bool {
    guard cluster < UInt32(unsafe slots.count) else { return false }
    let slot = Int(cluster)
    guard unsafe slots[slot].active else { return false }
    unlinkActive(slot)
    unsafe slots[slot].cluster = 0
    unsafe slots[slot].limits = nil
    unsafe slots[slot].application = nil
    unsafe slots[slot].decision = nil
    unsafe slots[slot].rounds = 0
    count -= 1
    return true
  }

  /// The propagation state of one cluster in constant time.
  public func target(cluster: UInt32) -> ThermalPropagationTarget? {
    guard cluster < UInt32(unsafe slots.count) else { return nil }
    let slot = Int(cluster)
    guard unsafe slots[slot].active, let limits = unsafe slots[slot].limits else { return nil }
    return ThermalPropagationTarget(
      cluster: cluster, limits: limits, rounds: unsafe slots[slot].rounds,
      latest: unsafe slots[slot].decision)
  }

  /// Audit the live clusters exactly once in registration order. Cost follows
  /// live clusters, never empty fixed capacity.
  public func forEachTarget(_ yield: (ThermalPropagationTarget) -> Void) {
    var slot = activeHead
    while slot >= 0 {
      if unsafe slots[slot].active, let limits = unsafe slots[slot].limits {
        yield(
          ThermalPropagationTarget(
            cluster: unsafe slots[slot].cluster, limits: limits,
            rounds: unsafe slots[slot].rounds, latest: unsafe slots[slot].decision))
      }
      slot = unsafe slots[slot].activeNext
    }
  }

  /// Propagate one zone evaluation through every active cluster.
  ///
  /// `programFrequency` must run the cluster's governor/actuator step under
  /// the composition's own cluster serialization and return what was committed.
  /// It must not install class restrictions. `frequencyKept` is positive
  /// evidence from the frequency pass that the accepted/selected operating
  /// point is at or below the ceiling; when it is false the scheduler receives
  /// the next step of the protection order. `enforce` installs the decision's
  /// scheduler class caps and placement answer. The first closure is complete
  /// for every cluster before the second phase begins for any cluster.
  @discardableResult
  public mutating func propagate(
    evaluation: ThermalZoneEvaluation,
    programFrequency: (_ cluster: UInt32, _ evaluation: ThermalZoneEvaluation) -> ThermalFrequencyApplication?,
    frequencyKept: (_ cluster: UInt32, _ application: ThermalFrequencyApplication) -> Bool,
    enforce: (_ cluster: UInt32, _ decision: ThermalPressureDecision) -> Void
  ) -> ThermalPropagationRound {
    if roundSequence != UInt64.max { roundSequence += 1 }
    let visible = thermalVisibleBand(evaluation)
    var round = ThermalPropagationRound(
      sequence: roundSequence, visibleBand: visible, inputComplete: evaluation.complete)

    // Phase one: frequency first, everywhere. The applications are fixed
    // per-cluster state, so this phase needs no allocation and no secondary
    // queue of work.
    var slot = activeHead
    while slot >= 0 {
      let next = unsafe slots[slot].activeNext
      if unsafe slots[slot].active {
        round.targets += 1
        let cluster = unsafe slots[slot].cluster
        if let application = programFrequency(cluster, evaluation) {
          unsafe slots[slot].application = application
          round.programmed += 1
          if !application.actuatorAccepted { round.actuatorRefusals += 1 }
        } else {
          unsafe slots[slot].application = ThermalFrequencyApplication(
            measuredBand: visible, inputComplete: evaluation.complete, ceilingHz: 0,
            actuatorAccepted: false, cpuThrottlePercent: 100)
          round.missingPrograms += 1
          round.actuatorRefusals += 1
        }
      }
      slot = next
    }

    // Phase two: only after every cluster has had the frequency step, propagate
    // the class enforcement each frequency outcome requires.
    slot = activeHead
    while slot >= 0 {
      let next = unsafe slots[slot].activeNext
      if unsafe slots[slot].active,
        let limits = unsafe slots[slot].limits,
        let application = unsafe slots[slot].application
      {
        let cluster = unsafe slots[slot].cluster
        let kept = frequencyKept(cluster, application)
        let decision = ThermalClusterPressure.decision(
          for: application, limits: limits, ceilingKept: kept)
        unsafe slots[slot].decision = decision
        unsafe slots[slot].rounds &+= 1
        if decision.frequencyEnforced { round.frequencyEnforced += 1 }
        if decision.escalated { round.escalated += 1 }
        if decision.thermalHeadroom { round.headroom += 1 }
        enforce(cluster, decision)
      }
      slot = next
    }
    return round
  }

  /// Refresh the positive enforcement evidence of the frequency application
  /// already committed for `cluster`. The thermal evaluation and application
  /// are unchanged: this entry is for hardware evidence that arrives or is
  /// lost after the propagation round, such as an accepted operating point
  /// reaching its effective instant. When the recomputed decision differs,
  /// `enforce` is invoked exactly once with the new decision; when it does
  /// not, no scheduler or placement state is republished.
  ///
  /// The operation is constant-time and serialized with `propagate` by the
  /// caller. It never changes the process-visible measured band. Nil means
  /// the cluster is not live or has no committed application.
  @discardableResult
  public mutating func refreshFrequencyEvidence(
    cluster: UInt32, ceilingKept: Bool,
    enforce: (_ cluster: UInt32, _ decision: ThermalPressureDecision) -> Void
  ) -> ThermalEvidenceRefresh? {
    guard cluster < UInt32(unsafe slots.count) else { return nil }
    let slot = Int(cluster)
    guard unsafe slots[slot].active,
      let limits = unsafe slots[slot].limits,
      let application = unsafe slots[slot].application
    else { return nil }
    let previous = unsafe slots[slot].decision
    let decision = ThermalClusterPressure.decision(
      for: application, limits: limits, ceilingKept: ceilingKept)
    let changed = previous != decision
    unsafe slots[slot].decision = decision
    if changed { enforce(cluster, decision) }
    return ThermalEvidenceRefresh(
      cluster: cluster, previous: previous, decision: decision, changed: changed)
  }

  /// The newest enforcement decision for a cluster, or nil when the cluster
  /// is not live or has not completed a round. Placement treats nil as no
  /// headroom; use `thermalHeadroom(cluster:)` for that answer directly.
  public func decision(cluster: UInt32) -> ThermalPressureDecision? {
    target(cluster: cluster)?.latest
  }

  /// Constant-time placement headroom for the scheduler's hot path. Unknown,
  /// removed and never-propagated clusters fail closed with no headroom.
  public func thermalHeadroom(cluster: UInt32) -> Bool {
    decision(cluster: cluster)?.thermalHeadroom ?? false
  }
}
