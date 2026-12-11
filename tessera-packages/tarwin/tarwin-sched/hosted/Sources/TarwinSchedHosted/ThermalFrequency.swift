import TarwinPower
import TarwinSched

// Thermal policy capping a cluster's frequency (Tarwin.md section 12.7
// rule 1, section 26.4 rule 1). The power package turns thermal zones into
// a band and the band into a certified maximum frequency; the scheduler
// chooses an operating point under a ceiling and asks the frequency
// hardware for it. This joins the two: the power governor's actuator is
// the scheduler's ceiling, and the frequency pass is the one place the
// hardware is asked. The class caps that follow the frequency cap in the
// rule's order are given to the cluster's run queues in the same pass.

/// What one thermal frequency pass decided for a cluster.
public struct ClusterThermalFrequencyStep: Equatable {
  /// The band the cluster's zones are in.
  public let band: ThermalBand
  /// The enforcement rung the pass reached. It is `band` when frequency
  /// enforcement evidence was positive, or a later rung when the hardware
  /// could not be shown to be inside the previous ceiling.
  public let enforcementBand: ThermalBand
  /// The ceiling the final frequency pass selected under.
  public let ceilingHz: UInt64
  /// What the final frequency pass did.
  public let frequency: ClusterFrequencyStep
  /// False when the cluster may be running above the final enforcement
  /// ceiling after this pass: every usable point is above it, or the
  /// hardware refused the request and what it last accepted is above it or
  /// unknown.
  public let ceilingKept: Bool
  /// The class caps the cluster's run queues are to be given: those of
  /// `enforcementBand`, after any frequency-driven escalation of section
  /// 26.4 rule 1's order.
  public let throttle: ThermalThrottlePolicy
  /// What giving `throttle` to the cluster's run queues did; nil when every
  /// run queue of the cluster already enforced it and none was asked.
  public let throttled: SchedulerClusterThrottleStep?
}

/// One cluster's thermal limits, power governor and frequency state.
/// Guarded by the scheduler composition lock, like its parts.
public struct ClusterThermalFrequency: ~Copyable {
  public let limits: ClusterThermalLimits
  public private(set) var governor: ClusterGovernor
  public private(set) var control = ClusterFrequencyControl()
  /// The class caps every run queue of the cluster was last given, nil
  /// until a pass has given all of them the same.
  public private(set) var enforcedThrottle: ThermalThrottlePolicy?

  public init(limits: ClusterThermalLimits, now: UInt64) {
    self.limits = limits
    governor = ClusterGovernor(limits: limits, now: now)
  }

  /// The power service's own ceiling for the cluster (zero for none),
  /// which only lowers what the band allows; the next pass selects under
  /// it.
  public mutating func setPolicyCeiling(_ hz: UInt64) {
    _ = governor.setPolicyCeiling(hz) { _ in true }
  }

  /// The certified frequency ceiling of one enforcement band after the
  /// power-service and firmware ceilings that `governor` is already carrying.
  /// This mirrors `ClusterGovernor.program` because the governor only
  /// publishes the measured band's programmed maximum, while escalation must
  /// know the next rung's lower ceiling before choosing its class caps.
  private func certifiedCeilingHz(for band: ThermalBand) -> UInt64 {
    var hz: UInt64
    switch band {
    case .nominal: hz = limits.nominal
    case .fair: hz = limits.fair
    case .serious: hz = limits.serious
    case .critical: hz = limits.critical
    }
    if governor.policyCeilingHz != 0, governor.policyCeilingHz < hz {
      hz = governor.policyCeilingHz
    }
    if governor.firmwareCeilingHz != 0, governor.firmwareCeilingHz < hz {
      hz = governor.firmwareCeilingHz
    }
    return governor.firmwareCeilingValid ? hz : 0
  }

  /// The band whose class caps apply when the band's frequency cap was not
  /// kept. Nominal has no step to take: its ceiling is the cluster's own
  /// maximum.
  private static func nextStep(after band: ThermalBand) -> ThermalBand {
    switch band {
    case .nominal: .nominal
    case .fair: .serious
    case .serious, .critical: .critical
    }
  }

  /// One pass: the zones' evaluation sets the band and with it the
  /// ceiling, and the scheduler's frequency pass selects under that
  /// ceiling and asks `hardware`; the class caps that go with the outcome
  /// are then installed on every run queue of the cluster. A CPU whose
  /// caps changed is passed to `reschedule`, for the caller to send it the
  /// reschedule interrupt, on which it chooses again. An incomplete
  /// evaluation is Critical, as the power governor has it.
  ///
  /// The run queues are asked only when the caps differ from those all of
  /// them were last given, so a pass that changes nothing costs the
  /// frequency pass alone; a run queue that refused (its time is ahead of
  /// `now`) is asked again by the next pass.
  public mutating func pass<Machine: SchedulerMachine & ~Copyable, Hardware: SchedulerFrequencyHardware>(
    coordinator: borrowing SchedulerSMPCoordinator<Machine>, cluster: UInt32, now: UInt64,
    evaluation: ThermalZoneEvaluation,
    utilizationSamples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
    workIntervalPpb: UInt32, points: UnsafeBufferPointer<FrequencyPoint>,
    boostPolicy: FrequencyBoostPolicy, hardware: inout Hardware,
    reschedule: (_ cpu: Int) -> Void
  ) -> ClusterThermalFrequencyStep {
    // The governor's actuator here is the ceiling itself, which cannot
    // refuse; whether the hardware follows is judged from the pass below.
    _ = governor.refresh(evaluation: evaluation) { _ in true }
    let band = governor.band
    var enforcementBand = band
    var ceiling = certifiedCeilingHz(for: enforcementBand)
    var step: ClusterFrequencyStep
    var kept: Bool

    // Frequency is the first protection. When positive evidence is absent,
    // do not merely install the next rung's class caps beside a request for
    // the old ceiling: ask the hardware again under that rung's lower
    // ceiling, in the same serialization. Fair, Serious and Critical are
    // the only possible enforcement steps, so this loop is bounded.
    repeat {
      let before = control.requestedPoint
      step = coordinator.runClusterFrequencyPass(
        cluster: cluster, now: now, utilizationSamples: utilizationSamples,
        workIntervalPpb: workIntervalPpb, points: points, thermalCeilingHz: ceiling,
        boostPolicy: boostPolicy, control: &control, hardware: &hardware)
      switch step.outcome {
      case .held, .requested:
        kept = !step.ceilingUnmet
      case .refused:
        // The cluster still runs at what it last accepted.
        kept = before.map { $0 < points.count && points[$0].hz <= ceiling } ?? false
      case .noPoint:
        kept = false
      }
      if kept || enforcementBand == .nominal || enforcementBand == .critical { break }
      let next = Self.nextStep(after: enforcementBand)
      guard next != enforcementBand else { break }
      enforcementBand = next
      ceiling = certifiedCeilingHz(for: enforcementBand)
    } while true

    let throttle = thermalThrottlePolicy(for: enforcementBand, limits: limits)
    var throttled: SchedulerClusterThrottleStep?
    if enforcedThrottle != throttle {
      throttled = coordinator.applyThermalThrottle(
        cluster: cluster, policy: throttle, now: now, reschedule: reschedule)
      enforcedThrottle = throttled?.complete == true ? throttle : nil
    }
    return ClusterThermalFrequencyStep(
      band: band, enforcementBand: enforcementBand, ceilingHz: ceiling, frequency: step,
      ceilingKept: kept, throttle: throttle, throttled: throttled)
  }
}
