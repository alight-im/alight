import TarwinSched

/// The thermal pressure the power/thermal composer reports for one frequency
/// cluster. These are the process-visible states of Tarwin section 26.4 rule
/// 2; sensor decoding remains outside the scheduler. The composer may raise
/// every cluster when a skin-temperature target is reached, including on a
/// docked handheld, which is exactly how the scheduling policy applies that
/// target without owning device-form-factor policy.
public enum ThermalPressureLevel: UInt8, Equatable, Sendable {
  case nominal = 0
  case fair = 1
  case serious = 2
  case critical = 3

  @_semantics("tarwin.context.any")
  var rank: UInt8 { rawValue }
}

/// One rung of the platform's thermal-response ladder. Frequencies are a
/// fraction of the cluster's strongest coordinated frequency in parts per
/// billion. Class runtime caps use tarwin-sched's ppb-of-window units; nil is
/// unrestricted. No rung has a UserInteractive or Deadline cap because section
/// 26.4 protects those classes for as long as hardware limits allow.
public struct ThermalResponseStep: Equatable, Sendable {
  public let frequencyCeilingPpb: UInt32
  public let backgroundCapPpb: UInt32?
  public let utilityCapPpb: UInt32?
  public let initiatedCapPpb: UInt32?

  @_semantics("tarwin.context.any")
  public init(
    frequencyCeilingPpb: UInt32,
    backgroundCapPpb: UInt32? = nil,
    utilityCapPpb: UInt32? = nil,
    initiatedCapPpb: UInt32? = nil
  ) {
    self.frequencyCeilingPpb = frequencyCeilingPpb
    self.backgroundCapPpb = backgroundCapPpb
    self.utilityCapPpb = utilityCapPpb
    self.initiatedCapPpb = initiatedCapPpb
  }
}

@_semantics("tarwin.context.any")
private func normalizedThermalCap(_ cap: UInt32?) -> UInt32? {
  guard let cap, cap < 1_000_000_000 else { return nil }
  return cap
}

@_semantics("tarwin.context.any")
private func effectiveThermalCap(_ cap: UInt32?) -> UInt32 {
  cap ?? 1_000_000_000
}

@_semantics("tarwin.context.any")
private func validThermalCap(_ cap: UInt32?) -> Bool {
  cap.map { $0 <= 1_000_000_000 } ?? true
}

/// The platform-supplied escalation table the scheduler applies. The table is
/// validated as one ladder rather than as four independent states: frequency
/// ceilings never rise as pressure worsens; within one rung Background is at
/// most as runnable as Utility and Utility at most as runnable as
/// UserInitiated; and a class cap never becomes less restrictive at a worse
/// rung. Nominal is the complete absence of thermal pressure and therefore
/// has no frequency or runtime cap. These rules implement the escalation
/// order of section 26.4 rule 1 without inventing the platform's numeric
/// thermal curve.
public struct ThermalResponseLadder: Equatable, Sendable {
  public let nominal: ThermalResponseStep
  public let fair: ThermalResponseStep
  public let serious: ThermalResponseStep
  public let critical: ThermalResponseStep

  @_semantics("tarwin.context.any")
  public init?(
    nominal: ThermalResponseStep, fair: ThermalResponseStep,
    serious: ThermalResponseStep, critical: ThermalResponseStep
  ) {
    let normalizedNominal = ThermalResponseStep(
      frequencyCeilingPpb: nominal.frequencyCeilingPpb,
      backgroundCapPpb: normalizedThermalCap(nominal.backgroundCapPpb),
      utilityCapPpb: normalizedThermalCap(nominal.utilityCapPpb),
      initiatedCapPpb: normalizedThermalCap(nominal.initiatedCapPpb))
    let normalizedFair = ThermalResponseStep(
      frequencyCeilingPpb: fair.frequencyCeilingPpb,
      backgroundCapPpb: normalizedThermalCap(fair.backgroundCapPpb),
      utilityCapPpb: normalizedThermalCap(fair.utilityCapPpb),
      initiatedCapPpb: normalizedThermalCap(fair.initiatedCapPpb))
    let normalizedSerious = ThermalResponseStep(
      frequencyCeilingPpb: serious.frequencyCeilingPpb,
      backgroundCapPpb: normalizedThermalCap(serious.backgroundCapPpb),
      utilityCapPpb: normalizedThermalCap(serious.utilityCapPpb),
      initiatedCapPpb: normalizedThermalCap(serious.initiatedCapPpb))
    let normalizedCritical = ThermalResponseStep(
      frequencyCeilingPpb: critical.frequencyCeilingPpb,
      backgroundCapPpb: normalizedThermalCap(critical.backgroundCapPpb),
      utilityCapPpb: normalizedThermalCap(critical.utilityCapPpb),
      initiatedCapPpb: normalizedThermalCap(critical.initiatedCapPpb))
    @_semantics("tarwin.context.any")
    func validStep(_ step: ThermalResponseStep) -> Bool {
      step.frequencyCeilingPpb <= 1_000_000_000
        && validThermalCap(step.backgroundCapPpb) && validThermalCap(step.utilityCapPpb)
        && validThermalCap(step.initiatedCapPpb)
        && effectiveThermalCap(step.backgroundCapPpb) <= effectiveThermalCap(step.utilityCapPpb)
        && effectiveThermalCap(step.utilityCapPpb) <= effectiveThermalCap(step.initiatedCapPpb)
    }
    @_semantics("tarwin.context.any")
    func escalates(before: ThermalResponseStep, after: ThermalResponseStep) -> Bool {
      effectiveThermalCap(after.backgroundCapPpb) <= effectiveThermalCap(before.backgroundCapPpb)
        && effectiveThermalCap(after.utilityCapPpb) <= effectiveThermalCap(before.utilityCapPpb)
        && effectiveThermalCap(after.initiatedCapPpb) <= effectiveThermalCap(before.initiatedCapPpb)
    }
    guard validStep(normalizedNominal), validStep(normalizedFair),
      validStep(normalizedSerious), validStep(normalizedCritical),
      normalizedNominal.frequencyCeilingPpb == 1_000_000_000,
      normalizedNominal.backgroundCapPpb == nil,
      normalizedNominal.utilityCapPpb == nil,
      normalizedNominal.initiatedCapPpb == nil,
      normalizedFair.frequencyCeilingPpb <= normalizedNominal.frequencyCeilingPpb,
      normalizedSerious.frequencyCeilingPpb <= normalizedFair.frequencyCeilingPpb,
      normalizedCritical.frequencyCeilingPpb <= normalizedSerious.frequencyCeilingPpb,
      escalates(before: normalizedNominal, after: normalizedFair),
      escalates(before: normalizedFair, after: normalizedSerious),
      escalates(before: normalizedSerious, after: normalizedCritical)
    else { return nil }
    self.nominal = normalizedNominal
    self.fair = normalizedFair
    self.serious = normalizedSerious
    self.critical = normalizedCritical
  }

  @_semantics("tarwin.context.any")
  public func step(for level: ThermalPressureLevel) -> ThermalResponseStep {
    switch level {
    case .nominal: nominal
    case .fair: fair
    case .serious: serious
    case .critical: critical
    }
  }
}

/// The next enforcement step when the frequency step of the present pressure
/// cannot be proven to be in force. This is an enforcement escalation, not a
/// change to the thermal state processes observe: Fair becomes Serious,
/// Serious becomes Critical, and Critical is already the final restriction.
/// Nominal has no lower frequency step whose failure could be compensated by
/// class restriction.
@_semantics("tarwin.context.any")
public func thermalNextEnforcementPressure(after level: ThermalPressureLevel) -> ThermalPressureLevel {
  switch level {
  case .nominal: .nominal
  case .fair: .serious
  case .serious, .critical: .critical
  }
}

/// What one pressure level means for one cluster now. `measuredLevel` is the
/// pressure the thermal composer reported; `level` is the possibly escalated
/// enforcement level after the frequency half of the reaction. The frequency
/// ceiling is absolute hertz for the cluster's strongest coordinated
/// frequency. `frequencyEnforced` is positive evidence that the last accepted
/// operating point is at or below that ceiling — never the mere fact that a
/// request was attempted. Placement headroom exists only for an unconstrained
/// nominal reaction with that evidence: a cluster already under thermal
/// pressure, or one whose ceiling is uncertain, is not a destination for
/// additional discretionary Utility work on a performance core.
public struct ClusterThermalReaction: Equatable, Sendable {
  public let level: ThermalPressureLevel
  public let measuredLevel: ThermalPressureLevel
  public let frequencyCeilingPpb: UInt32
  public let frequencyCeilingHz: UInt64
  public let throttlePolicy: ThermalThrottlePolicy?
  public let frequencyEnforced: Bool

  @_semantics("tarwin.context.any")
  public init(
    level: ThermalPressureLevel, measuredLevel: ThermalPressureLevel,
    frequencyCeilingPpb: UInt32, frequencyCeilingHz: UInt64,
    throttlePolicy: ThermalThrottlePolicy?, frequencyEnforced: Bool
  ) {
    self.level = level
    self.measuredLevel = measuredLevel
    self.frequencyCeilingPpb = frequencyCeilingPpb
    self.frequencyCeilingHz = frequencyCeilingHz
    self.throttlePolicy = throttlePolicy
    self.frequencyEnforced = frequencyEnforced
  }

  @_semantics("tarwin.context.any")
  public var escalated: Bool { level != measuredLevel }

  @_semantics("tarwin.context.any")
  public var placementHeadroom: Bool {
    level == .nominal && measuredLevel == .nominal && frequencyEnforced
      && frequencyCeilingPpb == 1_000_000_000 && throttlePolicy == nil
  }

  /// Republish this policy with new frequency-enforcement evidence. The
  /// measured and enforced levels, ceiling and class caps are unchanged;
  /// only placement headroom is recomputed through the derived property.
  @_semantics("tarwin.context.any")
  public func withFrequencyEnforcement(_ enforced: Bool) -> ClusterThermalReaction {
    ClusterThermalReaction(
      level: level, measuredLevel: measuredLevel,
      frequencyCeilingPpb: frequencyCeilingPpb, frequencyCeilingHz: frequencyCeilingHz,
      throttlePolicy: throttlePolicy, frequencyEnforced: enforced)
  }
}

/// Floor of `maximumFrequencyHz * fractionPpb / 1e9`, computed by exact
/// integer decomposition. Rounding down is mandatory: rounding up could put
/// the thermal ceiling one hertz above the platform's stated fraction.
@_semantics("tarwin.context.any")
public func thermalFrequencyCeilingHz(
  maximumFrequencyHz: UInt64, fractionPpb: UInt32
) -> UInt64? {
  guard maximumFrequencyHz != 0, fractionPpb <= 1_000_000_000 else { return nil }
  let scale = UInt64(1_000_000_000)
  let whole = maximumFrequencyHz / scale
  let remainder = maximumFrequencyHz % scale
  let scaledWhole = whole.multipliedFullWidth(by: UInt64(fractionPpb))
  guard scaledWhole.high == 0 else { return nil }
  let scaledRemainder = remainder * UInt64(fractionPpb) / scale
  let (sum, overflow) = scaledWhole.low.addingReportingOverflow(scaledRemainder)
  return overflow ? nil : sum
}

/// Compose one cluster's frequency ceiling and runtime caps from a validated
/// ladder. A window of zero is refused because a runtime cap without an
/// enforcement window cannot be honest. Full-capacity caps are normalized
/// away: they have no enforcement event and must not make placement believe
/// thermal pressure exists. `measuredLevel` is the sensor-derived pressure
/// when `level` is an enforcement escalation rather than the measurement.
///
/// The pure policy composition does not know whether frequency hardware kept
/// the ceiling, so enforcement evidence defaults to false. A composition
/// with positive evidence passes it explicitly; nothing here invents it.
@_semantics("tarwin.context.any")
public func clusterThermalReaction(
  level: ThermalPressureLevel, ladder: ThermalResponseLadder,
  maximumFrequencyHz: UInt64, windowNS: UInt64,
  measuredLevel: ThermalPressureLevel? = nil, frequencyEnforced: Bool = false
) -> ClusterThermalReaction? {
  guard windowNS != 0, let ceiling = thermalFrequencyCeilingHz(
    maximumFrequencyHz: maximumFrequencyHz,
    fractionPpb: ladder.step(for: level).frequencyCeilingPpb)
  else { return nil }
  let step = ladder.step(for: level)
  let background = normalizedThermalCap(step.backgroundCapPpb)
  let utility = normalizedThermalCap(step.utilityCapPpb)
  let initiated = normalizedThermalCap(step.initiatedCapPpb)
  let throttle = background == nil && utility == nil && initiated == nil
    ? nil
    : ThermalThrottlePolicy(
      windowNS: windowNS, backgroundCapPpb: background,
      utilityCapPpb: utility, initiatedCapPpb: initiated)
  return ClusterThermalReaction(
    level: level, measuredLevel: measuredLevel ?? level,
    frequencyCeilingPpb: step.frequencyCeilingPpb,
    frequencyCeilingHz: ceiling, throttlePolicy: throttle,
    frequencyEnforced: frequencyEnforced)
}
