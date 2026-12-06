public enum ThermalBand: Equatable {
  case nominal
  case fair
  case serious
  case critical
}
public struct ThermalZone: Equatable {
  public let millidegrees: Int
  public let fair: Int
  public let serious: Int
  public let critical: Int

  public init(millidegrees: Int, fair: Int, serious: Int, critical: Int) {
    self.millidegrees = millidegrees
    self.fair = fair
    self.serious = serious
    self.critical = critical
  }
}
func thermalLevel(_ z: ThermalZone) -> Int {
  if z.fair >= z.serious || z.serious >= z.critical || z.millidegrees >= z.critical { return 3 }
  if z.millidegrees >= z.serious { return 2 }
  if z.millidegrees >= z.fair { return 1 }
  return 0
}
public func thermalBand(_ zones: UnsafeBufferPointer<ThermalZone>, skin: ThermalZone? = nil)
  -> ThermalBand
{
  var level = skin.map(thermalLevel) ?? 0
  for zone in zones { level = max(level, thermalLevel(zone)) }
  switch level {
  case 3: return .critical
  case 2: return .serious
  case 1: return .fair
  default: return .nominal
  }
}

public func thermalBand(_ zones: [ThermalZone], skin: ThermalZone? = nil) -> ThermalBand {
  zones.withUnsafeBufferPointer { thermalBand($0, skin: skin) }
}

/// Board-certified maximum frequencies (Hz) and per-cluster dispatch
/// allowances (CPU-ns per window). Do not assume a particular OPP table.
public struct ClusterThermalLimits {
  public let nominal: UInt64, fair: UInt64, serious: UInt64, critical: UInt64
  public let window: UInt64, low: UInt64, initiated: UInt64
  public init?(
    nominalHz: UInt64, fairHz: UInt64, seriousHz: UInt64, criticalHz: UInt64, windowNs: UInt64,
    utilityBackgroundNs: UInt64, userInitiatedNs: UInt64
  ) {
    guard criticalHz > 0, criticalHz <= seriousHz, seriousHz <= fairHz, fairHz <= nominalHz,
      windowNs > 0,
      utilityBackgroundNs <= windowNs, userInitiatedNs <= windowNs
    else { return nil }
    nominal = nominalHz
    fair = fairHz
    serious = seriousHz
    critical = criticalHz
    window = windowNs
    low = utilityBackgroundNs
    initiated = userInitiatedNs
  }
}
public enum ThermalWork { case background, utility, standard, initiated, interactive, deadline }

private func thermalRemainingAllowance(_ cap: UInt64, _ used: UInt64) -> UInt64 {
  used >= cap ? 0 : cap - used
}

private func thermalSaturatingAdd(_ used: UInt64, _ amount: UInt64) -> UInt64 {
  let (sum, overflow) = used.addingReportingOverflow(amount)
  return overflow ? .max : sum
}

/// Serialized with all dispatches for this cluster. A granted slice is a
/// conservative reservation, not a retrospective charge. Unused time is
/// never refunded by another CPU, policy change or QoS-class transition.
public struct ClusterGovernor: ~Copyable {
  private let limits: ClusterThermalLimits
  public private(set) var band: ThermalBand = .critical
  public private(set) var maximumHz: UInt64 = 0
  /// The cluster's uncapped maximum frequency.
  public var nominalHz: UInt64 { limits.nominal }
  /// The power service's frequency ceiling for this cluster (its CPU power
  /// policy, for example low-power mode), or zero for none. It only ever
  /// lowers what the thermal band allows.
  public private(set) var policyCeilingHz: UInt64 = 0
  /// Firmware's present frequency ceiling for this cluster, or zero for
  /// none. ACPI `_PPC` and platform firmware equivalents are dynamic input:
  /// they are independent of the power service's policy ceiling and lower
  /// even the nominal thermal maximum while they are in force.
  public private(set) var firmwareCeilingHz: UInt64 = 0
  /// Whether `firmwareCeilingHz` is current firmware evidence. False is not
  /// a high ceiling: firmware said the input changed but its replacement
  /// could not be evaluated, so the governor must not admit new work on
  /// stale evidence.
  public private(set) var firmwareCeilingValid = true
  private var start: UInt64, last: UInt64, lowUsed: UInt64 = 0, initiatedUsed: UInt64 = 0
  public init(limits: ClusterThermalLimits, now: UInt64) {
    self.limits = limits
    start = now
    last = now
  }
  /// Program the lower of the band's certified maximum, the policy ceiling
  /// and valid firmware input. A refused actuator leaves `maximumHz` zero,
  /// which denies new dispatch slices.
  private mutating func program(_ programMaximum: (UInt64) -> Bool) -> Bool {
    var hz: UInt64
    switch band {
    case .nominal: hz = limits.nominal
    case .fair: hz = limits.fair
    case .serious: hz = limits.serious
    case .critical: hz = limits.critical
    }
    if policyCeilingHz != 0, policyCeilingHz < hz { hz = policyCeilingHz }
    if firmwareCeilingHz != 0, firmwareCeilingHz < hz { hz = firmwareCeilingHz }
    if !firmwareCeilingValid { hz = 0 }
    maximumHz = 0
    guard programMaximum(hz) else { return false }
    maximumHz = hz
    return true
  }

  /// Set or clear (zero) the power service's ceiling and reprogram the
  /// actuator for the band already in force. The thermal band is unchanged:
  /// a ceiling above what the band allows has no effect.
  public mutating func setPolicyCeiling(
    _ hz: UInt64, programMaximum: (UInt64) -> Bool
  ) -> Bool {
    policyCeilingHz = hz
    return program(programMaximum)
  }

  /// Set or clear (zero) firmware's present ceiling and reprogram the
  /// actuator for the band already in force. Unlike a service policy value,
  /// this ceiling is machine evidence the kernel may not override. A write
  /// the actuator refuses therefore leaves `maximumHz` zero, which denies
  /// new dispatch slices, rather than silently keeping a frequency firmware
  /// has withdrawn.
  public mutating func setFirmwareCeiling(
    _ hz: UInt64, programMaximum: (UInt64) -> Bool
  ) -> Bool {
    firmwareCeilingHz = hz
    firmwareCeilingValid = true
    return program(programMaximum)
  }

  /// Mark firmware's dynamic ceiling input lost after firmware reported a
  /// change whose replacement could not be evaluated. The last number is
  /// retained for audit but no longer constrains by itself: the mandatory
  /// input is unknown, so programming is asked for frequency zero, which a
  /// certified performance actuator cannot satisfy. A later
  /// `setFirmwareCeiling` is the only way input becomes valid again.
  public mutating func invalidateFirmwareCeiling(
    programMaximum: (UInt64) -> Bool
  ) -> Bool {
    firmwareCeilingValid = false
    return program(programMaximum)
  }

  /// Fixed-storage form used by the kernel composition; the zone snapshot
  /// storage needs to live only for this decision because the result is the
  /// worst band, not references to the samples.
  public mutating func refresh(
    zones: UnsafeBufferPointer<ThermalZone>, skin: ThermalZone?, handheld: Bool, fresh: Bool,
    programMaximum: (UInt64) -> Bool
  ) -> Bool {
    if !fresh || zones.isEmpty || (handheld && skin == nil) {
      band = .critical
    } else {
      band = thermalBand(zones, skin: handheld ? skin : nil)
    }
    return program(programMaximum)
  }

  /// Apply the registry's already evaluated zone set. The evaluation owns
  /// provenance, per-zone freshness and handheld skin participation; this
  /// governor still owns programming the actuator before admitting dispatch.
  public mutating func refresh(
    evaluation: ThermalZoneEvaluation, programMaximum: (UInt64) -> Bool
  ) -> Bool {
    // `complete` is part of the fail-closed contract, not informational
    // telemetry. Registry evaluations already make incomplete input Critical;
    // enforce the same rule here because an evaluation value crossing this
    // boundary may have been composed rather than produced by that registry.
    band = evaluation.complete ? evaluation.band : .critical
    return program(programMaximum)
  }

  /// Hosted/test convenience. Kernel callers use the fixed-storage overload
  /// above so taking a thermal decision never requires an allocating array.
  public mutating func refresh(
    zones: [ThermalZone], skin: ThermalZone?, handheld: Bool, fresh: Bool,
    programMaximum: (UInt64) -> Bool
  ) -> Bool {
    zones.withUnsafeBufferPointer {
      refresh(zones: $0, skin: skin, handheld: handheld, fresh: fresh, programMaximum: programMaximum)
    }
  }

  /// The caller preempts at the returned slice length. Every class observes
  /// the hardware maximum; interactive/deadline work is not quota-throttled.
  public mutating func reserve(_ work: ThermalWork, now: UInt64, wanted: UInt64) -> UInt64 {
    guard maximumHz > 0, now >= last else { return 0 }
    last = now
    let elapsed = now - start
    if elapsed >= limits.window {
      start = now - elapsed % limits.window
      lowUsed = 0
      initiatedUsed = 0
    }
    var n = min(wanted, min(limits.window - (now - start), UInt64.max - now))
    switch work {
    case .interactive, .deadline: return n
    case .background, .utility:
      if band == .serious || band == .critical {
        n = min(n, thermalRemainingAllowance(limits.low, lowUsed))
      }
    case .standard, .initiated: break
    }
    if band == .critical && work == .initiated {
      n = min(n, thermalRemainingAllowance(limits.initiated, initiatedUsed))
    }
    // Usage is charged by the class admitted at the time, including while
    // that class is still uncapped in a cooler band. A later escalation must
    // see an already exhausted allowance as zero, never trap on subtraction
    // or accidentally hand back the excess as new capacity.
    if work == .background || work == .utility { lowUsed = thermalSaturatingAdd(lowUsed, n) }
    if work == .initiated { initiatedUsed = thermalSaturatingAdd(initiatedUsed, n) }
    return n
  }
}
