/// The trip point kinds firmware tables describe (ACPI `_ACx`/`_PSV`/`_HOT`/
/// `_CRT`; devicetree `active`/`passive`/`hot`/`critical`).
public enum ThermalTripKind: UInt8, Equatable, Sendable {
  /// Start active cooling (a fan). Says nothing about throttling.
  case active = 0
  /// Start passive cooling: the firmware's own "begin throttling" point.
  case passive = 1
  /// The platform is hot enough that the system must act urgently.
  case hot = 2
  /// The platform shuts down at this temperature.
  case critical = 3
}

/// Absolute zero in millidegrees Celsius; no trip point is below it.
private let absoluteZeroMillidegrees = -273_150

/// One firmware trip point in millidegrees Celsius.
public struct ThermalTrip: Equatable, Sendable {
  public let kind: ThermalTripKind
  public let millidegrees: Int

  /// A trip as devicetree thermal zones state it. Temperatures below absolute
  /// zero are firmware errors, not trips.
  public init?(kind: ThermalTripKind, millidegrees: Int) {
    guard millidegrees >= absoluteZeroMillidegrees else { return nil }
    self.kind = kind
    self.millidegrees = millidegrees
  }

  /// A trip as ACPI thermal objects state it: tenths of a kelvin.
  public init?(kind: ThermalTripKind, deciKelvin: UInt32) {
    // 0.1 K = 100 m°C; 2731.5 dK = 0 °C.
    let value = Int(deciKelvin) * 100 - 273_150
    self.init(kind: kind, millidegrees: value)
  }
}

/// How far below the next threshold a threshold sits when the firmware table
/// has no trip for it. Board data; the kernel has no default.
public struct ThermalTripMargins: Equatable, Sendable {
  public let seriousBelowCritical: Int
  public let fairBelowSerious: Int

  public init?(seriousBelowCritical: Int, fairBelowSerious: Int) {
    guard seriousBelowCritical > 0, fairBelowSerious > 0 else { return nil }
    self.seriousBelowCritical = seriousBelowCritical
    self.fairBelowSerious = fairBelowSerious
  }
}

/// The thresholds of one zone, in the order `ThermalZones.register` needs.
public struct ThermalThresholds: Equatable, Sendable {
  public let fair: Int
  public let serious: Int
  public let critical: Int
}

/// Turn a zone's firmware trip points into the three thresholds of §26.4.
///
/// Critical is the lowest `critical` trip; a table without one uses its
/// lowest `hot` trip, and a table with neither uses its highest trip. Serious
/// is the lowest `hot` trip strictly below Critical, else Critical less the
/// board margin. Fair is the lowest `passive` trip strictly below Serious,
/// else Serious less the board margin. `active` trips only ever stand in for
/// Critical in a table that has nothing else: starting a fan is not a reason
/// to throttle. An empty table has no thresholds.
public func thermalThresholds(
  fromFirmwareTrips trips: UnsafeBufferPointer<ThermalTrip>, margins: ThermalTripMargins
) -> ThermalThresholds? {
  var lowestCritical: Int?
  var lowestHot: Int?
  var highest: Int?
  for trip in trips {
    if highest == nil || trip.millidegrees > highest! { highest = trip.millidegrees }
    switch trip.kind {
    case .critical:
      if lowestCritical == nil || trip.millidegrees < lowestCritical! {
        lowestCritical = trip.millidegrees
      }
    case .hot:
      if lowestHot == nil || trip.millidegrees < lowestHot! { lowestHot = trip.millidegrees }
    case .active, .passive: break
    }
  }
  guard let critical = lowestCritical ?? lowestHot ?? highest else { return nil }

  var serious: Int?
  var passiveBelow: Int?
  for trip in trips where trip.kind == .hot && trip.millidegrees < critical {
    if serious == nil || trip.millidegrees < serious! { serious = trip.millidegrees }
  }
  if serious == nil {
    let (value, overflow) = critical.subtractingReportingOverflow(margins.seriousBelowCritical)
    guard !overflow else { return nil }
    serious = value
  }
  guard let serious else { return nil }
  for trip in trips where trip.kind == .passive && trip.millidegrees < serious {
    if passiveBelow == nil || trip.millidegrees < passiveBelow! { passiveBelow = trip.millidegrees }
  }
  let fair: Int
  if let passiveBelow {
    fair = passiveBelow
  } else {
    let (value, overflow) = serious.subtractingReportingOverflow(margins.fairBelowSerious)
    guard !overflow else { return nil }
    fair = value
  }
  guard fair >= absoluteZeroMillidegrees else { return nil }
  return ThermalThresholds(fair: fair, serious: serious, critical: critical)
}

/// The freshness window of a firmware zone from its polling period in
/// milliseconds (devicetree `polling-delay`, ACPI `_TZP` converted by the
/// caller). Zero means the zone reports by event, so a sample never goes
/// stale by age; otherwise a sample is fresh for `missedPolls` periods.
public func thermalFreshnessWindow(pollingMilliseconds: UInt32, missedPolls: UInt32) -> UInt64? {
  guard missedPolls != 0 else { return nil }
  if pollingMilliseconds == 0 { return .max }
  // 2^32 ms × 10^6 × 2^32 can exceed 64 bits; saturate rather than wrap.
  let (period, o1) = UInt64(pollingMilliseconds).multipliedReportingOverflow(by: 1_000_000)
  let (window, o2) = period.multipliedReportingOverflow(by: UInt64(missedPolls))
  return o1 || o2 ? .max : window
}

extension ThermalZones {
  /// Register a zone whose thresholds come from its firmware trip table.
  /// Returns zero when the table yields no thresholds or the registry is full.
  public mutating func registerFirmwareZone(
    owner: UInt64, role: ThermalZoneRole, trips: UnsafeBufferPointer<ThermalTrip>,
    margins: ThermalTripMargins, staleAfter: UInt64
  ) -> UInt64 {
    guard let thresholds = thermalThresholds(fromFirmwareTrips: trips, margins: margins) else {
      return 0
    }
    return register(
      owner: owner, origin: .firmwareTable, role: role, fair: thresholds.fair,
      serious: thresholds.serious, critical: thresholds.critical, staleAfter: staleAfter)
  }
}

extension ClusterGovernor {
  /// How much of the cluster's nominal maximum frequency the thermal cap is
  /// withholding, in percent, for `PowerInfo.cpuThrottlePercent`. A cluster
  /// whose cap could not be programmed is fully throttled.
  public var throttlePercent: UInt32 {
    thermalThrottlePercent(maximumHz: maximumHz, nominalHz: nominalHz)
  }
}

/// Percent of `nominalHz` withheld by a cap of `maximumHz`, rounded so that
/// any cap below nominal reports at least one percent.
public func thermalThrottlePercent(maximumHz: UInt64, nominalHz: UInt64) -> UInt32 {
  guard nominalHz != 0, maximumHz < nominalHz else { return maximumHz == 0 ? 100 : 0 }
  // floor(maximum × 100 / nominal) without overflowing 64 bits.
  let (high, low) = maximumHz.multipliedFullWidth(by: 100)
  let allowed = nominalHz.dividingFullWidth((high, low)).quotient
  return UInt32(100 - allowed)
}
