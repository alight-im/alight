import TarwinPower
import TarwinSchedEnergy
import TarwinSchedKernel

// The hosted power contract and the energy scheduler's ladder describe the
// same section 26.4 machine in different units. `ClusterThermalLimits` is in
// certified hertz and nanosecond allowances; `ThermalResponseLadder` is in
// exact parts per billion. This file is the only conversion between them, so
// the hosted composition can hand a zone evaluation directly to the kernel
// scheduler's ordered pressure reaction without reinterpreting the numbers
// at the call site.

/// The scheduler pressure level with the same ordering as one power thermal
/// band.
@_semantics("tarwin.context.any")
public func thermalPressureLevel(for band: ThermalBand) -> ThermalPressureLevel {
  switch band {
  case .nominal: return .nominal
  case .fair: return .fair
  case .serious: return .serious
  case .critical: return .critical
  }
}

/// The scheduler pressure of one zone evaluation. Incomplete thermal input
/// fails closed to Critical here for the same reason the power governor does:
/// a stale or absent replacement measurement is not evidence that the cooler
/// band in the value may still be enforced.
@_semantics("tarwin.context.any")
public func thermalPressureLevel(for evaluation: ThermalZoneEvaluation) -> ThermalPressureLevel {
  thermalPressureLevel(for: evaluation.complete ? evaluation.band : .critical)
}

/// Convert board-certified thermal limits into the scheduler's response
/// ladder. Frequency fractions are exact floors of each band maximum over
/// the certified nominal maximum; runtime-cap fractions are exact floors of
/// each allowance over the enforcement window. Rounding down is mandatory:
/// rounding up would admit slightly more frequency or CPU time than the
/// power contract certified.
///
/// The conversion validates the complete ladder and returns nil rather than
/// publishing a partially ordered reaction when the allowances do not form a
/// monotone escalation. The nominal frequency rung is exactly the whole
/// range; the power contract's nominal band has no runtime caps.
@_semantics("tarwin.context.any")
public func thermalResponseLadder(limits: ClusterThermalLimits) -> ThermalResponseLadder? {
  // `ClusterThermalLimits` has already certified that every numerator is at
  // most its denominator and that both denominators are nonzero. Reuse the
  // power package's exact full-width floor division rather than making a
  // second rounding implementation at this boundary.
  let fairHz = UInt32(scaledShare(limits.fair, of: limits.nominal, scale: 1_000_000_000))
  let seriousHz = UInt32(scaledShare(limits.serious, of: limits.nominal, scale: 1_000_000_000))
  let criticalHz = UInt32(scaledShare(limits.critical, of: limits.nominal, scale: 1_000_000_000))
  let low = UInt32(scaledShare(limits.low, of: limits.window, scale: 1_000_000_000))
  let initiated = UInt32(scaledShare(limits.initiated, of: limits.window, scale: 1_000_000_000))
  return ThermalResponseLadder(
    nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
    fair: ThermalResponseStep(frequencyCeilingPpb: fairHz),
    serious: ThermalResponseStep(
      frequencyCeilingPpb: seriousHz, backgroundCapPpb: low, utilityCapPpb: low),
    critical: ThermalResponseStep(
      frequencyCeilingPpb: criticalHz, backgroundCapPpb: low, utilityCapPpb: low,
      initiatedCapPpb: initiated))
}

extension KernelScheduler {
  /// Apply one hosted thermal-zone evaluation to a cluster through the
  /// exact ladder of its board-certified limits. This is the hosted
  /// composition's direct bridge into the kernel scheduler's ordered
  /// frequency-then-cap reaction. Nil means the limits cannot form a valid
  /// ladder or the kernel reaction itself refused the cluster; no partial
  /// interpretation is substituted.
  // Invariant: `limits` was validated at construction; the conversion
  // validates monotonicity again before the scheduler mutates any thermal
  // state.
  @_semantics("tarwin.context.any")
  public func applyHostedThermalPressure(
    cluster: UInt32, evaluation: ThermalZoneEvaluation, limits: ClusterThermalLimits
  ) -> KernelThermalPressureStep? {
    guard let ladder = thermalResponseLadder(limits: limits) else { return nil }
    return applyThermalPressure(
      cluster: cluster, pressure: thermalPressureLevel(for: evaluation),
      ladder: ladder, throttleWindowNS: limits.window)
  }

  /// `applyHostedThermalPressure` for a zone composition already holding the
  /// scheduler lock. The machine-wide composition evaluates once inside one
  /// serialization and applies every governed cluster through this form, so
  /// no cooling evaluation can be enforced behind the heating evaluation it
  /// superseded.
  // Invariant: `limits` was validated at construction; the scheduler lock is
  // held.
  @_semantics("tarwin.context.any")
  public func applyHostedThermalPressureLocked(
    cluster: UInt32, evaluation: ThermalZoneEvaluation, limits: ClusterThermalLimits
  ) -> KernelThermalPressureStep? {
    guard let ladder = thermalResponseLadder(limits: limits) else { return nil }
    return applyThermalPressureLocked(
      cluster: cluster, pressure: thermalPressureLevel(for: evaluation),
      ladder: ladder, throttleWindowNS: limits.window)
  }
}
