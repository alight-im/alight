// Applying the frequency governor's choice (Tarwin.md section 12.7 rule 1,
// section 26.4 rule 1). The governor chooses an operating point for a
// cluster; this is the step after it: asking the cluster's frequency
// hardware for that point, once, and keeping the thermal ceiling in force
// when the governor has nothing new to say.

/// A cluster's frequency hardware as the scheduler drives it: ACPI CPPC or
/// a vendor performance register, a firmware performance-level call, the
/// hosted machine's clusters. The architecture or platform composition
/// conforms; the scheduler asks for one of the operating points the
/// platform model gave it and never for a frequency in between.
public protocol SchedulerFrequencyHardware {
  /// Ask `cluster` to run at exactly `hz`. Returns the Monotonic time from
  /// which the cluster runs at that point (no earlier than `now`), or nil
  /// when the hardware refuses, in which case the cluster keeps running at
  /// what it was last asked for. Called under the scheduler composition
  /// lock; it must not sleep or re-enter the scheduler.
  @_semantics("tarwin.context.any")
  mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64?
}

/// What one frequency pass did for a cluster.
public struct ClusterFrequencyStep: Equatable, Sendable {
  public enum Outcome: Equatable, Sendable {
    /// The cluster was already asked for this point; the hardware was not
    /// called.
    case held
    /// The hardware accepted the point; the cluster runs at it from
    /// `effectiveAt`.
    case requested(effectiveAt: UInt64)
    /// The hardware refused the point. Nothing was recorded, so the next
    /// pass asks again.
    case refused
    /// The table has no usable operating point; the hardware was not
    /// called.
    case noPoint
  }

  public let outcome: Outcome
  /// The point the pass wanted the cluster at; nil only for `noPoint`.
  public let point: Int?
  /// False when the governor took no new selection in this pass (its
  /// inputs were refused, or no point lies under the ceiling) and the pass
  /// only kept the ceiling in force.
  public let selected: Bool
  /// True when every usable point is above the thermal ceiling, so the
  /// cluster was sent to its slowest point: the cap is kept as far as the
  /// hardware allows and the thermal policy has to restrict work next
  /// (section 26.4 rule 1).
  public let ceilingUnmet: Bool

  @_semantics("tarwin.context.any")
  init(outcome: Outcome, point: Int?, selected: Bool, ceilingUnmet: Bool) {
    self.outcome = outcome
    self.point = point
    self.selected = selected
    self.ceilingUnmet = ceilingUnmet
  }
}

/// One cluster's frequency state: its governor, and what its hardware was
/// last asked for and accepted. Guarded by the scheduler composition lock,
/// like the governor it holds.
public struct ClusterFrequencyControl: Equatable, Sendable {
  public internal(set) var governor = ClusterFrequencyGovernor()
  /// The point the hardware last accepted; nil until the first acceptance,
  /// while the cluster runs at whatever firmware left it at.
  public private(set) var requestedPoint: Int?
  /// The Monotonic time from which the cluster runs at `requestedPoint`.
  public private(set) var effectiveAt: UInt64 = 0
  /// Requests the hardware accepted, and requests it refused.
  public private(set) var acceptedRequests: UInt64 = 0
  public private(set) var refusedRequests: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  /// Bring the cluster's hardware to the governor's selection.
  ///
  /// `selection` is what the governor returned for this pass. With one, the
  /// cluster is asked for it unless it was already. Without one the
  /// governor kept its earlier state, and only the ceiling is acted on: a
  /// point already asked for stays when it is at or under
  /// `thermalCeilingHz`; otherwise the cluster is asked for the fastest
  /// usable point under the ceiling, and when there is none for its
  /// slowest usable point, reported as `ceilingUnmet`. The ceiling is thus
  /// never left exceeded because a measurement failed.
  ///
  /// The hardware is called at most once, and only when the wanted point
  /// differs from the one it last accepted. A refusal records nothing but
  /// its count, so the next pass asks again.
  // Invariant: `points` is read only at indices of its own `indices`, or at
  // an index the governor chose from the same buffer, which is checked
  // against `points.count` first.
  @_semantics("tarwin.context.any")
  public mutating func apply<Hardware: SchedulerFrequencyHardware>(
    selection: Int?, cluster: UInt32, now: UInt64,
    points: UnsafeBufferPointer<FrequencyPoint>, thermalCeilingHz: UInt64,
    hardware: inout Hardware
  ) -> ClusterFrequencyStep {
    var want: Int?
    var selected = false
    var ceilingUnmet = false
    if let selection, selection >= 0, selection < points.count {
      want = selection
      selected = true
    } else if let held = requestedPoint, held < points.count,
      unsafe points[held].hz <= thermalCeilingHz {
      want = held
    } else {
      var fastestUnder: Int?
      var slowest: Int?
      for i in points.indices {
        let point = unsafe points[i]
        guard point.hz != 0, point.capacity != 0 else { continue }
        if let old = slowest {
          if unsafe point.hz < points[old].hz { slowest = i }
        } else {
          slowest = i
        }
        guard point.hz <= thermalCeilingHz else { continue }
        if let old = fastestUnder {
          if unsafe point.hz > points[old].hz { fastestUnder = i }
        } else {
          fastestUnder = i
        }
      }
      if let fastestUnder {
        want = fastestUnder
      } else {
        want = slowest
        ceilingUnmet = slowest != nil
      }
    }
    guard let want else {
      return ClusterFrequencyStep(outcome: .noPoint, point: nil, selected: false, ceilingUnmet: false)
    }
    if want == requestedPoint {
      return ClusterFrequencyStep(
        outcome: .held, point: want, selected: selected, ceilingUnmet: ceilingUnmet)
    }
    guard
      let at = unsafe hardware.requestFrequency(cluster: cluster, hz: points[want].hz, now: now)
    else {
      refusedRequests &+= 1
      return ClusterFrequencyStep(
        outcome: .refused, point: want, selected: selected, ceilingUnmet: ceilingUnmet)
    }
    requestedPoint = want
    effectiveAt = max(at, now)
    acceptedRequests &+= 1
    return ClusterFrequencyStep(
      outcome: .requested(effectiveAt: effectiveAt), point: want, selected: selected,
      ceilingUnmet: ceilingUnmet)
  }
}

extension SchedulerSMPCoordinator where Machine: ~Copyable {
  /// One frequency pass for one cluster (section 12.7 rule 1): measure the
  /// cluster's utilization from its CPUs' run queues, add the QoS boost of
  /// what runs now and the work-interval demand, select the operating
  /// point under the thermal ceiling, and ask the cluster's hardware for
  /// it. The cost is that of the cluster's own CPUs and operating points,
  /// whatever the number of other clusters, CPUs or threads.
  // Invariant: Passes the caller's sample and point buffers on unchanged to
  // `updateClusterFrequencyGovernor` and `ClusterFrequencyControl.apply`,
  // which state their use.
  @_semantics("tarwin.context.any")
  public borrowing func runClusterFrequencyPass<Hardware: SchedulerFrequencyHardware>(
    cluster: UInt32, now: UInt64,
    utilizationSamples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
    workIntervalPpb: UInt32, points: UnsafeBufferPointer<FrequencyPoint>,
    thermalCeilingHz: UInt64, boostPolicy: FrequencyBoostPolicy,
    control: inout ClusterFrequencyControl, hardware: inout Hardware
  ) -> ClusterFrequencyStep {
    let selection = unsafe updateClusterFrequencyGovernor(
      cluster: cluster, now: now, utilizationSamples: utilizationSamples,
      workIntervalPpb: workIntervalPpb, points: points, thermalCeilingHz: thermalCeilingHz,
      boostPolicy: boostPolicy, governor: &control.governor)
    return unsafe control.apply(
      selection: selection, cluster: cluster, now: now, points: points,
      thermalCeilingHz: thermalCeilingHz, hardware: &hardware)
  }
}
