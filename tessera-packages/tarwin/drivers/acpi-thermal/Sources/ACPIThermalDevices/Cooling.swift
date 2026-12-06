// What a thermal zone's temperature asks of its cooling devices (ACPI 6.5
// section 11.4, active and passive cooling): arithmetic on the zone's
// firmware evidence, touching nothing.

/// What a cooling device is asked to do.
public enum CoolingRequest: Equatable, Sendable {
  case off
  /// The temperature has reached active trip point `tripPoint` (`_ACx`),
  /// which is the `step`th of the `of` trip points that name the device,
  /// counted from the coolest. This form is derived from `_ALx`.
  case active(tripPoint: UInt8, step: UInt8, of: UInt8)
  /// The temperature has reached active trip point `tripPoint` and an
  /// `_ART` relationship caps the source device at `percentLimit` percent
  /// of its highest performance for that trip point.
  case activeLimited(tripPoint: UInt8, percentLimit: UInt32)
  /// Everything the device has: the zone's temperature is not known.
  case maximum

  /// The request as a percentage of everything the device has. `_ALx`
  /// requests are rounded up because a reached trip point never leaves the
  /// device below the proportion of the trip points reached.
  public var proportionalPercent: UInt32 {
    switch self {
    case .off: return 0
    case .maximum: return 100
    case .active(_, let step, let of):
      let parts = UInt32(max(of, 1))
      return min((UInt32(step) * 100 + parts - 1) / parts, 100)
    case .activeLimited(_, let percentLimit): return min(percentLimit, 100)
    }
  }

  /// Whether this asks for more cooling than `other`.
  public func exceeds(_ other: CoolingRequest) -> Bool {
    proportionalPercent > other.proportionalPercent
  }
}

/// One cooling device of a zone, by its namespace path, and what the zone
/// asks of it.
public struct CoolingAssignment: Equatable, Sendable {
  public let device: String
  public let request: CoolingRequest

  public init(device: String, request: CoolingRequest) {
    self.device = device
    self.request = request
  }
}

/// An active cooling trip point: `_ACx` and, when the zone has no `_ART`,
/// the devices of `_ALx`.
public struct ThermalActiveTrip: Equatable, Sendable {
  /// The `x` of `_ACx`: 0 is the hottest.
  public let number: UInt8
  public let millidegrees: Int
  /// Namespace paths, in firmware's order. Empty when an `_ART` table is
  /// present, because ACPI then requires `_ALx` to be ignored.
  public let devices: [String]

  public init(number: UInt8, millidegrees: Int, devices: [String]) {
    self.number = number
    self.millidegrees = millidegrees
    self.devices = devices
  }
}

/// Passive cooling evidence of a thermal zone (`_PSL`, `_TC1`, `_TC2`,
/// `_TFP` and `_TSP`). The fields remain separate rather than being folded
/// into one policy value: `_TFP` overrides `_TSP` when both exist, and the
/// exact provenance is evidence a consumer may need to audit.
public struct ThermalPassiveCooling: Equatable, Sendable {
  /// Processor objects firmware uses for passive cooling, in `_PSL` order.
  public let processors: [String]
  /// `_TC1` of the ACPI passive-cooling equation, when defined.
  public let thermalConstant1: UInt64?
  /// `_TC2` of the ACPI passive-cooling equation, when defined.
  public let thermalConstant2: UInt64?
  /// `_TFP`, already in milliseconds, when defined.
  public let fastSamplingMilliseconds: UInt64?
  /// `_TSP`, in tenths of a second as firmware states it, when defined.
  public let samplingTenthsOfSecond: UInt64?
  /// `_MTL`, the minimum throttle limit as a percentage, when defined.
  public let minimumThrottlePercent: UInt64?

  public init(
    processors: [String], thermalConstant1: UInt64?, thermalConstant2: UInt64?,
    fastSamplingMilliseconds: UInt64?, samplingTenthsOfSecond: UInt64?,
    minimumThrottlePercent: UInt64? = nil
  ) {
    self.processors = processors
    self.thermalConstant1 = thermalConstant1
    self.thermalConstant2 = thermalConstant2
    self.fastSamplingMilliseconds = fastSamplingMilliseconds
    self.samplingTenthsOfSecond = samplingTenthsOfSecond
    self.minimumThrottlePercent = minimumThrottlePercent
  }

  public static let none = ThermalPassiveCooling(
    processors: [], thermalConstant1: nil, thermalConstant2: nil,
    fastSamplingMilliseconds: nil, samplingTenthsOfSecond: nil)

  /// The sampling period the passive-cooling equation uses, in
  /// milliseconds: `_TFP` when present, otherwise `_TSP` converted exactly.
  /// Nil when firmware defines neither or the legacy value cannot be
  /// represented after multiplication by one hundred.
  public var effectiveSamplingMilliseconds: UInt64? {
    if let fastSamplingMilliseconds { return fastSamplingMilliseconds }
    guard let samplingTenthsOfSecond else { return nil }
    let (value, overflow) = samplingTenthsOfSecond.multipliedReportingOverflow(by: 100)
    return overflow ? nil : value
  }
}

/// One `_ART` relationship: what contribution a fan makes to a target
/// device's cooling and the maximum percentage at which it may be engaged
/// for each active trip point.
public struct ThermalActiveRelationship: Equatable, Sendable {
  /// The fan device (`SourceDevice` in ACPI's table).
  public let fan: String
  /// The device whose cooling the fan contributes to (`TargetDevice`).
  public let target: String
  /// The fan's contribution to the target's total cooling capability,
  /// 0 through 100 percent.
  public let weightPercent: UInt32
  /// Maximum fan level in percent for `_AC0` through `_AC9`; nil is the
  /// ACPI `0xffffffff` "not engaged for this trip point" value.
  public let maximumLevels: [UInt32?]

  /// Nil when the evidence cannot be represented exactly: the weight or a
  /// level is outside ACPI's percentage range, or there are not ten levels.
  public init?(fan: String, target: String, weightPercent: UInt32, maximumLevels: [UInt32?]) {
    guard weightPercent <= 100, maximumLevels.count == 10,
      maximumLevels.allSatisfy({ $0.map { $0 <= 100 } ?? true })
    else { return nil }
    self.fan = fan
    self.target = target
    self.weightPercent = weightPercent
    self.maximumLevels = maximumLevels
  }

  /// The maximum for `_ACx`; nil when the fan is not engaged for it.
  public func maximumLevel(forTripPoint tripPoint: UInt8) -> UInt32? {
    guard tripPoint < 10 else { return nil }
    return maximumLevels[Int(tripPoint)]
  }
}

/// A zone's `_ART`, with the revision firmware states. ACPI 6.5 defines
/// revision zero; the driver rejects later revisions rather than reading
/// fields whose meaning it does not know.
public struct ThermalActiveRelationshipTable: Equatable, Sendable {
  /// The `_ART` revision firmware returned.
  public let revision: UInt64
  /// Relationship entries in firmware order.
  public let entries: [ThermalActiveRelationship]

  public init(revision: UInt64, entries: [ThermalActiveRelationship]) {
    self.revision = revision
    self.entries = entries
  }
}

/// One `_TRT` relationship. Reserved fields are carried exactly so future
/// consumers can audit what firmware supplied; this implementation never
/// interprets them.
public struct ThermalRelationship: Equatable, Sendable {
  /// The device influencing `target`.
  public let source: String
  /// The device influenced by `source`.
  public let target: String
  /// Tenths of a kelvin by which one watt of source thermal load raises
  /// the target's temperature.
  public let influenceTenthsKelvinPerWatt: UInt64
  /// Minimum time after applying a passive control before its impact on
  /// the target can be detected, in tenths of a second.
  public let samplingTenthsOfSecond: UInt64
  public let reserved1: UInt64
  public let reserved2: UInt64
  public let reserved3: UInt64
  public let reserved4: UInt64

  public init(
    source: String, target: String, influenceTenthsKelvinPerWatt: UInt64,
    samplingTenthsOfSecond: UInt64, reserved1: UInt64, reserved2: UInt64,
    reserved3: UInt64, reserved4: UInt64
  ) {
    self.source = source
    self.target = target
    self.influenceTenthsKelvinPerWatt = influenceTenthsKelvinPerWatt
    self.samplingTenthsOfSecond = samplingTenthsOfSecond
    self.reserved1 = reserved1
    self.reserved2 = reserved2
    self.reserved3 = reserved3
    self.reserved4 = reserved4
  }
}

/// A zone's trip points and associated thermal evidence, in millidegrees
/// Celsius; nil where firmware defines none.
public struct ThermalTrips: Equatable, Sendable {
  /// `_CRT`: the system must shut down.
  public let critical: Int?
  /// `_HOT`: the system must save its state and stop.
  public let hot: Int?
  /// `_CR3`: the system may enter a lower-power state with a faster exit.
  public let warm: Int?
  /// `_PSV`: performance must be given up for temperature.
  public let passive: Int?
  /// Passive-cooling devices and the equation's firmware constants.
  public let passiveCooling: ThermalPassiveCooling
  /// By number, lowest (hottest) first.
  public let active: [ThermalActiveTrip]
  /// The exact `_ART` evidence when the zone has one. Its presence means
  /// `_ALx` device lists are ignored, as ACPI requires.
  public let activeRelationships: ThermalActiveRelationshipTable?
  /// The exact `_TRT` evidence, in firmware order.
  public let thermalRelationships: [ThermalRelationship]
  /// Devices firmware associates with the zone through `_TZD`, in firmware
  /// order. ACPI says this list need not be complete, so it is evidence of
  /// association rather than an inventory proof.
  public let zoneDevices: [String]
  /// The sensor device `_TSN` names, when firmware defines one.
  public let sensorDevice: String?
  /// Firmware's `_STR` name for the zone, when it defines one.
  public let name: String?
  /// Whether firmware's `_RTV` says temperature interfaces are relative to
  /// the critical trip point. Values exposed here have already been converted
  /// to absolute millidegrees Celsius; this preserves their provenance.
  public let relativeTemperatures: Bool

  /// Each cooling device with its trip points, coolest first: worked out
  /// when the trip points are read, so that a temperature costs only a
  /// walk over it. Empty when an `_ART` table supplies active cooling.
  private struct Device: Equatable, Sendable {
    let path: String
    var trips: [(number: UInt8, millidegrees: Int)] = []
    static func == (left: Device, right: Device) -> Bool {
      left.path == right.path && left.trips.elementsEqual(right.trips, by: ==)
    }
  }
  private let devices: [Device]
  /// `_ART` fan paths in the table's first-seen order.
  private let relationshipFans: [String]
  /// Highest `_ART` cap indexed once by fan and trip point, so a
  /// temperature does not scan relationship rows for every reading.
  private let relationshipCapsByFan: [String: [UInt8: UInt32]]

  public init(
    critical: Int?, hot: Int?, passive: Int?, active: [ThermalActiveTrip],
    warm: Int? = nil, passiveCooling: ThermalPassiveCooling = .none,
    activeRelationships: ThermalActiveRelationshipTable? = nil,
    thermalRelationships: [ThermalRelationship] = [], zoneDevices: [String] = [],
    sensorDevice: String? = nil, name: String? = nil, relativeTemperatures: Bool = false
  ) {
    self.critical = critical
    self.hot = hot
    self.warm = warm
    self.passive = passive
    self.passiveCooling = passiveCooling
    self.active = active.sorted { $0.number < $1.number }
    self.activeRelationships = activeRelationships
    self.thermalRelationships = thermalRelationships
    self.zoneDevices = zoneDevices
    self.sensorDevice = sensorDevice
    self.name = name
    self.relativeTemperatures = relativeTemperatures
    // Devices in firmware's order of first naming, hottest trip point's
    // list first.
    var devices: [Device] = []
    var place: [String: Int] = [:]
    if activeRelationships == nil {
      for trip in self.active {
        for device in trip.devices where place[device] == nil {
          place[device] = devices.count
          devices.append(Device(path: device))
        }
      }
      // Firmware that numbers its trip points out of order is taken by
      // temperature, not by number.
      for trip in self.active.sorted(by: {
        $0.millidegrees != $1.millidegrees
          ? $0.millidegrees < $1.millidegrees : $0.number > $1.number
      }) {
        for device in trip.devices {
          guard let index = place[device], devices[index].trips.last?.number != trip.number else {
            continue
          }
          devices[index].trips.append((trip.number, trip.millidegrees))
        }
      }
    }
    self.devices = devices
    var fans: [String] = []
    var fanSeen: Set<String> = []
    var capsByFan: [String: [UInt8: UInt32]] = [:]
    if let activeRelationships {
      for entry in activeRelationships.entries {
        if fanSeen.insert(entry.fan).inserted { fans.append(entry.fan) }
        for tripPoint in UInt8(0)..<10 {
          guard let percent = entry.maximumLevel(forTripPoint: tripPoint) else { continue }
          let caps = capsByFan[entry.fan, default: [:]]
          if caps[tripPoint].map({ percent > $0 }) ?? true {
            var updated = caps
            updated[tripPoint] = percent
            capsByFan[entry.fan] = updated
          }
        }
      }
    }
    relationshipFans = fans
    relationshipCapsByFan = capsByFan
  }

  public static let none = ThermalTrips(critical: nil, hot: nil, passive: nil, active: [])

  private func relationshipCooling(at millidegrees: Int?) -> [CoolingAssignment] {
    guard activeRelationships != nil else { return [] }
    return relationshipFans.map { fan in
      guard let millidegrees else {
        return CoolingAssignment(device: fan, request: .maximum)
      }
      var strongest: (tripPoint: UInt8, percent: UInt32)?
      for trip in active where millidegrees >= trip.millidegrees {
        if let percent = relationshipCapsByFan[fan]?[trip.number],
          strongest.map({ percent > $0.percent }) ?? true
        {
          strongest = (trip.number, percent)
        }
      }
      guard let strongest, strongest.percent > 0 else {
        return CoolingAssignment(device: fan, request: .off)
      }
      return CoolingAssignment(
        device: fan,
        request: .activeLimited(
          tripPoint: strongest.tripPoint, percentLimit: strongest.percent))
    }
  }

  /// What every cooling device the zone names is to do at `millidegrees`,
  /// in the order firmware first names them. A device is asked for the
  /// hottest of its trip points the temperature has reached, and for
  /// nothing below the coolest. With no temperature, every device is asked
  /// for all it has. When `_ART` exists it is authoritative: `_ALx` is not
  /// consulted and the table's maximum percentage is part of the request.
  public func cooling(at millidegrees: Int?) -> [CoolingAssignment] {
    if activeRelationships != nil { return relationshipCooling(at: millidegrees) }
    return devices.map { device in
      guard let millidegrees else {
        return CoolingAssignment(device: device.path, request: .maximum)
      }
      var reached = 0
      while reached < device.trips.count, millidegrees >= device.trips[reached].millidegrees {
        reached += 1
      }
      guard reached > 0 else { return CoolingAssignment(device: device.path, request: .off) }
      return CoolingAssignment(
        device: device.path,
        request: .active(
          tripPoint: device.trips[reached - 1].number, step: UInt8(reached),
          of: UInt8(device.trips.count)))
    }
  }
}
