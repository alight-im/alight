import TarwinPower
import TarwinSched

/// The thermal band user processes are entitled to observe. Even when a
/// malformed or incomplete evaluation value crosses a package boundary, the
/// visible state fails closed to Critical; this is the same rule the zone
/// registry and cluster governor already apply internally.
public func thermalVisibleBand(_ evaluation: ThermalZoneEvaluation) -> ThermalBand {
  evaluation.complete ? evaluation.band : .critical
}

/// The numbering of LibTessera's `ThermalLevel` and of the PowerInfo page.
public func thermalLevelNumber(_ band: ThermalBand) -> UInt32 {
  switch band {
  case .nominal: 0
  case .fair: 1
  case .serious: 2
  case .critical: 3
  }
}

/// The next enforcement step of Tarwin §26.4 rule 1. Nominal has no
/// frequency-reduction step to enforce, so a nominal-frequency failure cannot
/// be repaired by class restriction; Fair escalates to Serious and Serious to
/// Critical. Critical is already the last step.
public func thermalNextEnforcementBand(after band: ThermalBand) -> ThermalBand {
  switch band {
  case .nominal: .nominal
  case .fair: .serious
  case .serious, .critical: .critical
  }
}

/// Whether energy-aware placement may treat a processor as having spare
/// thermal capacity. Only a complete Nominal evaluation whose frequency
/// ceiling is actually enforced is headroom: Fair already means the machine
/// is using its first thermal response, and an unenforced ceiling leaves no
/// dependable headroom even if the sensors are cool.
public func thermalPlacementHeadroom(
  measuredBand: ThermalBand, inputComplete: Bool, frequencyEnforced: Bool
) -> Bool {
  inputComplete && frequencyEnforced && measuredBand == .nominal
}

/// The frequency half of one cluster's thermal decision. This is what
/// `ClusterGovernor.refresh` committed before the caller knows whether the
/// frequency hardware kept the ceiling.
public struct ThermalFrequencyApplication: Equatable {
  /// The band in force after the registry's completeness rule. This is the
  /// physical/input band, not an escalation caused by enforcement failure.
  public let measuredBand: ThermalBand
  /// Whether every applicable zone had usable fresh input.
  public let inputComplete: Bool
  /// The maximum frequency the governor admitted after the refresh. Zero
  /// means the actuator refused and the governor denies new dispatch slices.
  public let ceilingHz: UInt64
  /// Whether the actuator accepted the ceiling programmed by the governor.
  public let actuatorAccepted: Bool
  /// The share of the cluster's nominal frequency being withheld.
  public let cpuThrottlePercent: UInt32

  public init(
    measuredBand: ThermalBand, inputComplete: Bool, ceilingHz: UInt64,
    actuatorAccepted: Bool, cpuThrottlePercent: UInt32
  ) {
    self.measuredBand = measuredBand
    self.inputComplete = inputComplete
    self.ceilingHz = ceilingHz
    self.actuatorAccepted = actuatorAccepted
    self.cpuThrottlePercent = cpuThrottlePercent
  }
}

/// The complete pressure decision propagated to one cluster: frequency
/// ceiling, scheduler class caps and placement headroom. `measuredBand` is
/// the thermal state processes see; `enforcedBand` is the possibly escalated
/// band whose scheduler restrictions are enforced when the preceding
/// frequency step could not be kept.
public struct ThermalPressureDecision: Equatable {
  public let measuredBand: ThermalBand
  public let enforcedBand: ThermalBand
  public let inputComplete: Bool
  public let ceilingHz: UInt64
  public let actuatorAccepted: Bool
  /// Positive evidence that the cluster is at or below `ceilingHz`.
  public let frequencyEnforced: Bool
  /// Whether `enforcedBand` is stricter than `measuredBand` because the
  /// frequency step was not enforced.
  public let escalated: Bool
  public let thermalHeadroom: Bool
  public let cpuThrottlePercent: UInt32
  /// The scheduler enforcement form. UserInteractive and Deadline have no
  /// quota in this policy at any band; their only limit is the hardware
  /// frequency ceiling, exactly as §26.4 requires.
  public let throttle: ThermalThrottlePolicy

  public init(
    measuredBand: ThermalBand, enforcedBand: ThermalBand, inputComplete: Bool,
    ceilingHz: UInt64, actuatorAccepted: Bool, frequencyEnforced: Bool,
    escalated: Bool, thermalHeadroom: Bool, cpuThrottlePercent: UInt32,
    throttle: ThermalThrottlePolicy
  ) {
    self.measuredBand = measuredBand
    self.enforcedBand = enforcedBand
    self.inputComplete = inputComplete
    self.ceilingHz = ceilingHz
    self.actuatorAccepted = actuatorAccepted
    self.frequencyEnforced = frequencyEnforced
    self.escalated = escalated
    self.thermalHeadroom = thermalHeadroom
    self.cpuThrottlePercent = cpuThrottlePercent
    self.throttle = throttle
  }
}

/// Pure propagation of one thermal evaluation into the enforcement state of
/// one frequency cluster. The composition owns the governor, actuator and
/// scheduler objects; these operations keep the escalation rule in exactly
/// one place instead of requiring every machine conformer to reimplement it.
public enum ThermalClusterPressure {
  /// Program `governor` from `evaluation` and report what was committed.
  /// `programMaximum` is the governor's actuator closure. The frequency
  /// pass may be asynchronous: in that case use the returned application
  /// with `decision(for:limits:ceilingKept:)` once the pass has evidence of
  /// whether the ceiling was kept.
  public static func program(
    evaluation: ThermalZoneEvaluation,
    governor: inout ClusterGovernor,
    programMaximum: (UInt64) -> Bool
  ) -> ThermalFrequencyApplication {
    let accepted = governor.refresh(evaluation: evaluation, programMaximum: programMaximum)
    return ThermalFrequencyApplication(
      measuredBand: governor.band,
      inputComplete: evaluation.complete,
      ceilingHz: governor.maximumHz,
      actuatorAccepted: accepted,
      cpuThrottlePercent: governor.throttlePercent)
  }

  /// Turn a committed frequency application into the complete propagated
  /// pressure decision. `ceilingKept` is positive enforcement evidence from
  /// the frequency pass: the selected/accepted operating point is representable
  /// and no higher than the ceiling. If either that evidence or the actuator
  /// acceptance is absent, the next step in the §26.4 order is propagated to
  /// the scheduler. This is not a change to the thermal state processes see;
  /// it is the enforcement response to being unable to enforce the earlier,
  /// less disruptive step.
  public static func decision(
    for application: ThermalFrequencyApplication,
    limits: ClusterThermalLimits,
    ceilingKept: Bool
  ) -> ThermalPressureDecision {
    let enforced = application.actuatorAccepted && ceilingKept
    let enforcedBand =
      enforced ? application.measuredBand : thermalNextEnforcementBand(after: application.measuredBand)
    return ThermalPressureDecision(
      measuredBand: application.measuredBand,
      enforcedBand: enforcedBand,
      inputComplete: application.inputComplete,
      ceilingHz: application.ceilingHz,
      actuatorAccepted: application.actuatorAccepted,
      frequencyEnforced: enforced,
      escalated: enforcedBand != application.measuredBand,
      thermalHeadroom: thermalPlacementHeadroom(
        measuredBand: application.measuredBand,
        inputComplete: application.inputComplete,
        frequencyEnforced: enforced),
      cpuThrottlePercent: application.cpuThrottlePercent,
      throttle: thermalThrottlePolicy(for: enforcedBand, limits: limits))
  }

  /// The synchronous form for an actuator whose accepted write is itself
  /// positive evidence that the ceiling is enforced. Do not use this form
  /// for a frequency pass whose hardware answer or selected point is known
  /// only later; use `program` and `decision` so that evidence is not
  /// invented.
  public static func propagate(
    evaluation: ThermalZoneEvaluation,
    governor: inout ClusterGovernor,
    limits: ClusterThermalLimits,
    programMaximum: (UInt64) -> Bool
  ) -> ThermalPressureDecision {
    let application = program(
      evaluation: evaluation, governor: &governor, programMaximum: programMaximum)
    return decision(
      for: application, limits: limits, ceilingKept: application.actuatorAccepted)
  }
}
