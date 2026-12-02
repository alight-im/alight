#if canImport(TarwinSched)
import TarwinSched

/// Resolve the scheduler's wire/class encoding to the power policy's work
/// kind. Unknown classes fail closed by producing no value; the dispatcher
/// must not accidentally treat them as protected interactive work.
public func thermalWork(for qos: UInt8) -> ThermalWork? {
  switch qos {
  case SchedClass.background: .background
  case SchedClass.utility: .utility
  case SchedClass.normal: .standard
  case SchedClass.initiated: .initiated
  case SchedClass.interactive: .interactive
  case SchedClass.deadline: .deadline
  default: nil
  }
}

/// The power composer's thermal policy in the scheduler's enforcement form.
/// Tarwin §26.4 names the escalation order but not the band at which each
/// step begins: Fair only lowers the cluster frequency ceiling, Serious
/// restricts Background and Utility, and Critical additionally caps
/// UserInitiated. UserInteractive and Deadline never receive a quota here;
/// hardware frequency ceilings still apply to every class.
public func thermalThrottlePolicy(
  for band: ThermalBand, limits: ClusterThermalLimits
) -> ThermalThrottlePolicy {
  func ppb(_ allowanceNs: UInt64) -> UInt32 {
    let scaled = allowanceNs.multipliedFullWidth(by: 1_000_000_000)
    return UInt32(limits.window.dividingFullWidth(scaled).quotient)
  }
  let low = ppb(limits.low)
  switch band {
  case .nominal, .fair:
    return ThermalThrottlePolicy(windowNS: limits.window)
  case .serious:
    return ThermalThrottlePolicy(
      windowNS: limits.window, backgroundCapPpb: low, utilityCapPpb: low)
  case .critical:
    return ThermalThrottlePolicy(
      windowNS: limits.window, backgroundCapPpb: low, utilityCapPpb: low,
      initiatedCapPpb: ppb(limits.initiated))
  }
}
#endif
