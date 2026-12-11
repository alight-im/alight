// The control method battery (ACPI 6.4 section 10.2): what `_BIX` (or the
// older `_BIF`) says the battery is and what `_BST` says it is doing, turned
// into the content of the `Battery` family (DeviceKit.md section 14.1).
//
// Everything here is arithmetic on firmware's answers and touches nothing.
// Firmware's numbers are not trusted: a value outside what ACPI allows is
// unknown, never a huge capacity, and no ratio can leave its range.

import TarwinDeviceKit

/// What a battery is doing. The raw values are the battery states of
/// `PowerInfo` (LibTessera.md section 18.1).
public enum BatteryChargeState: UInt32, Equatable, Sendable {
  case unknown = 0
  case discharging = 1
  case charging = 2
  case full = 3
  /// On external power and neither charging nor full.
  case notCharging = 4
}

/// A quantity firmware reports in 32 bits: 0 to 0x7FFFFFFF, with all ones
/// for "unknown". A wider integer or a value in the undefined range between
/// those two is malformed.
private func quantity(_ object: ACPIObject, _ method: String) throws(DriverError) -> UInt32? {
  guard case .integer(let wide) = object, wide <= UInt64(UInt32.max) else {
    throw ACPIPowerRefusal.shape(method)
  }
  let value = UInt32(wide)
  // ACPI defines quantities through 0x7fffffff and exactly all ones as
  // unknown. The intervening values are neither measurements nor the
  // unknown marker.
  guard value <= 0x7fff_ffff || value == .max else {
    throw ACPIPowerRefusal.shape(method)
  }
  return value == .max ? nil : value
}

/// A DWORD whose only special value is all ones. Unlike the capacity and
/// voltage quantities, cycle counts may use every other DWORD value.
private func quantityOrUnknown(_ object: ACPIObject, _ method: String) throws(DriverError) -> UInt32? {
  guard case .integer(let wide) = object, wide <= UInt64(UInt32.max) else {
    throw ACPIPowerRefusal.shape(method)
  }
  let value = UInt32(wide)
  return value == .max ? nil : value
}

/// A name firmware gives: printable ASCII, bounded, without the padding
/// firmware leaves around it. Anything else is no name.
private func label(_ object: ACPIObject) -> String {
  let bytes: [UInt8]
  switch object {
  case .text(let characters), .buffer(let characters): bytes = characters
  default: return ""
  }
  var kept = [UInt8]()
  for byte in bytes.prefix(BatteryInformation.labelBytes) {
    if byte == 0 { break }
    kept.append(byte >= 0x20 && byte < 0x7f ? byte : UInt8(ascii: "?"))
  }
  while kept.last == UInt8(ascii: " ") { kept.removeLast() }
  while kept.first == UInt8(ascii: " ") { kept.removeFirst() }
  return String(decoding: kept, as: UTF8.self)
}

/// What the battery is, which changes only when it is exchanged or
/// relearns its capacity.
public struct BatteryInformation: Equatable, Sendable {
  /// What capacities and rates are counted in.
  public enum Unit: Equatable, Sendable {
    /// Milliwatt-hours and milliwatts.
    case energy
    /// Milliampere-hours and milliamperes.
    case charge
  }

  public static let labelBytes = 64

  public let unit: Unit
  /// `_BIX`'s revision, nil for legacy `_BIF` evidence.
  public let revision: UInt32?
  /// Capacity when new and at the last full charge, in `unit`.
  public let designCapacity: UInt32?
  public let fullCapacity: UInt32?
  public let rechargeable: Bool
  public let designMillivolts: UInt32?
  /// The capacities at which firmware would warn and at which the system
  /// should save its state, in `unit`.
  public let warningCapacity: UInt32?
  public let lowCapacity: UInt32?
  /// Charge cycles so far; only `_BIX` reports it.
  public let cycleCount: UInt32?
  /// The exact granularity capacities are measured in, first between low
  /// and warning and then between warning and full.
  public let capacityGranularity1: UInt32
  public let capacityGranularity2: UInt32
  /// Measurement accuracy in thousandths of a percent, maximum and minimum
  /// sampling times in milliseconds, and maximum and minimum averaging
  /// intervals in milliseconds. These are `_BIX`-only evidence; nil means
  /// either legacy `_BIF` evidence or, for sampling times, firmware's
  /// unavailable marker.
  public let measurementAccuracy: UInt32?
  public let maximumSamplingMilliseconds: UInt32?
  public let minimumSamplingMilliseconds: UInt32?
  public let maximumAveragingMilliseconds: UInt32?
  public let minimumAveragingMilliseconds: UInt32?
  /// `_BIX` revision one's exact battery-swapping-capability DWORD.
  public let swappingCapability: UInt32?
  public let model: String
  public let serial: String
  public let chemistry: String
  public let manufacturer: String

  /// From the package `_BIX` returns (ACPI 6.4 section 10.2.2.3).
  public init(extended elements: [ACPIObject]) throws(DriverError) {
    guard elements.count >= 20 else { throw ACPIPowerRefusal.shape("_BIX") }
    let revision = try dword(elements[0], "_BIX")
    // Revision zero is the twenty-element form; revision one adds exactly
    // the swapping capability. A newer or padded package is not evidence to
    // decode by position.
    guard revision <= 1, elements.count == (revision == 0 ? 20 : 21) else {
      throw ACPIPowerRefusal.shape("_BIX")
    }
    let accuracy = try dword(elements[9], "_BIX")
    let maximumSampling = try quantityOrUnknown(elements[10], "_BIX")
    let minimumSampling = try quantityOrUnknown(elements[11], "_BIX")
    let maximumAveraging = try dword(elements[12], "_BIX")
    let minimumAveraging = try dword(elements[13], "_BIX")
    // Accuracy is thousandths of a percent through 100.000 percent. Bounds
    // whose names disagree are not measurement evidence; unavailable
    // sampling markers simply cannot be compared.
    guard accuracy <= 100_000, maximumAveraging >= minimumAveraging else {
      throw ACPIPowerRefusal.shape("_BIX")
    }
    if let maximumSampling, let minimumSampling, maximumSampling < minimumSampling {
      throw ACPIPowerRefusal.shape("_BIX")
    }
    var swapping: UInt32?
    if elements.count > 20 { swapping = try dword(elements[20], "_BIX") }
    // ACPI enumerates exactly no swapping, cold swapping (1) and hot
    // swapping (0x10); a revision-one answer outside that vocabulary is not
    // a capability to expose.
    if let swapping, swapping != 0, swapping != 1, swapping != 0x10 {
      throw ACPIPowerRefusal.shape("_BIX")
    }
    try self.init(
      "_BIX", unit: elements[1], design: elements[2], full: elements[3],
      technology: elements[4], voltage: elements[5], warning: elements[6], low: elements[7],
      cycles: elements[8], labels: elements[16..<20], revision: revision,
      granularity1: try dword(elements[14], "_BIX"), granularity2: try dword(elements[15], "_BIX"),
      measurement: (
        accuracy: accuracy, maximumSampling: maximumSampling, minimumSampling: minimumSampling,
        maximumAveraging: maximumAveraging, minimumAveraging: minimumAveraging),
      swappingCapability: swapping)
  }

  /// From the package `_BIF` returns (ACPI 6.4 section 10.2.2.2).
  public init(basic elements: [ACPIObject]) throws(DriverError) {
    guard elements.count == 13 else { throw ACPIPowerRefusal.shape("_BIF") }
    try self.init(
      "_BIF", unit: elements[0], design: elements[1], full: elements[2],
      technology: elements[3], voltage: elements[4], warning: elements[5], low: elements[6],
      cycles: nil, labels: elements[9..<13], revision: nil,
      granularity1: try dword(elements[7], "_BIF"), granularity2: try dword(elements[8], "_BIF"))
  }

  private init(
    _ method: String, unit: ACPIObject, design: ACPIObject, full: ACPIObject,
    technology: ACPIObject, voltage: ACPIObject, warning: ACPIObject, low: ACPIObject,
    cycles: ACPIObject?, labels: ArraySlice<ACPIObject>, revision: UInt32?,
    granularity1: UInt32, granularity2: UInt32,
    measurement: (
      accuracy: UInt32, maximumSampling: UInt32?, minimumSampling: UInt32?,
      maximumAveraging: UInt32, minimumAveraging: UInt32
    )? = nil,
    swappingCapability: UInt32? = nil
  ) throws(DriverError) {
    switch unit {
    case .integer(0): self.unit = .energy
    case .integer(1): self.unit = .charge
    default: throw ACPIPowerRefusal.shape(method)
    }
    // A capacity of nothing is firmware that does not know, not a battery
    // that holds nothing.
    func capacity(_ object: ACPIObject) throws(DriverError) -> UInt32? {
      guard let value = try quantity(object, method), value > 0 else { return nil }
      return value
    }
    designCapacity = try capacity(design)
    fullCapacity = try capacity(full)
    guard case .integer(let kind) = technology, kind <= 1 else {
      throw ACPIPowerRefusal.shape(method)
    }
    rechargeable = kind == 1
    designMillivolts = try capacity(voltage)
    warningCapacity = try quantity(warning, method)
    lowCapacity = try quantity(low, method)
    cycleCount = try cycles.flatMap { object throws(DriverError) in
      try quantityOrUnknown(object, method)
    }
    self.revision = revision
    capacityGranularity1 = granularity1
    capacityGranularity2 = granularity2
    measurementAccuracy = measurement?.accuracy
    maximumSamplingMilliseconds = measurement?.maximumSampling
    minimumSamplingMilliseconds = measurement?.minimumSampling
    maximumAveragingMilliseconds = measurement?.maximumAveraging
    minimumAveragingMilliseconds = measurement?.minimumAveraging
    self.swappingCapability = swappingCapability
    let names = Array(labels)
    model = label(names[0])
    serial = label(names[1])
    chemistry = label(names[2])
    manufacturer = label(names[3])
  }
}

/// An exact 32-bit integer answer. ACPI defines these control-method
/// results as DWORDs; a wider or non-integer AML answer is malformed rather
/// than truncated into a plausible status.
func dword(_ object: ACPIObject, _ method: String) throws(DriverError) -> UInt32 {
  guard case .integer(let wide) = object, wide <= UInt64(UInt32.max) else {
    throw ACPIPowerRefusal.shape(method)
  }
  return UInt32(wide)
}

/// The exact DWORD of an evaluation result, preserving evaluation failure
/// as the driver's typed error rather than flattening it through `Result.get`.
func dword(_ evaluation: Result<ACPIObject, DriverError>, _ method: String) throws(DriverError)
  -> UInt32
{
  switch evaluation {
  case .success(let object): return try dword(object, method)
  case .failure(let error): throw error
  }
}

/// Requires a method ACPI defines as void to have returned nothing.
func requireVoid(_ object: ACPIObject, _ method: String) throws(DriverError) {
  guard object == .none else { throw ACPIPowerRefusal.shape(method) }
}

/// Requires an evaluation to be ACPI's defined no-return answer.
func requireVoid(_ evaluation: Result<ACPIObject, DriverError>, _ method: String) throws(DriverError) {
  switch evaluation {
  case .success(let object): try requireVoid(object, method)
  case .failure(let error): throw error
  }
}

/// What `_BMD` returns about calibration and charger control (ACPI 6.4
/// section 10.2.2.6). The flag words are exact: their bits are not folded
/// into booleans because zero, unknown and state bits have distinct meanings
/// to the machine's maintenance policy.
public struct BatteryMaintenanceData: Equatable, Sendable {
  public let statusBits: UInt32
  public let capabilityBits: UInt32
  public let recalibrateCount: UInt32
  /// Seconds, zero for unsupported, or `UInt32.max` for unknown.
  public let quickRecalibrateSeconds: UInt32
  /// Seconds, zero when standby may not be ignored, or `UInt32.max` for
  /// unknown.
  public let slowRecalibrateSeconds: UInt32

  public init(_ elements: [ACPIObject]) throws(DriverError) {
    guard elements.count == 5 else { throw ACPIPowerRefusal.shape("_BMD") }
    statusBits = try dword(elements[0], "_BMD")
    capabilityBits = try dword(elements[1], "_BMD")
    recalibrateCount = try dword(elements[2], "_BMD")
    quickRecalibrateSeconds = try dword(elements[3], "_BMD")
    slowRecalibrateSeconds = try dword(elements[4], "_BMD")
    // Bits [31:7] of status and [31:6] of capabilities are reserved.
    guard statusBits & 0xffff_ff80 == 0, capabilityBits & 0xffff_ffc0 == 0 else {
      throw ACPIPowerRefusal.shape("_BMD")
    }
    // An AML-controlled calibration cycle is mutually exclusive with the
    // manual charger-control states.
    guard statusBits & 1 == 0 || statusBits & 0x06 == 0 else {
      throw ACPIPowerRefusal.shape("_BMD")
    }
  }

  public var calibrationRunning: Bool { statusBits & 1 != 0 }
  public var chargingDisabled: Bool { statusBits & 2 != 0 }
  public var dischargeOnACSelected: Bool { statusBits & 4 != 0 }
  public var recalibrationRequested: Bool { statusBits & 8 != 0 }
  public var standbySpeedsCalibration: Bool { statusBits & 0x10 != 0 }
  public var chargeLimitingBlockedByThermalConditions: Bool { statusBits & 0x20 != 0 }
  public var chargeLimitingBlockedForBatteryProtection: Bool { statusBits & 0x40 != 0 }
  public var supportsCalibrationCycle: Bool { capabilityBits & 1 != 0 }
  public var supportsChargeDisable: Bool { capabilityBits & 2 != 0 }
  public var supportsDischargeOnAC: Bool { capabilityBits & 4 != 0 }
  public var controlsAllBatteriesTogether: Bool { capabilityBits & 8 != 0 }
  public var calibrationChargesFirst: Bool { capabilityBits & 0x10 != 0 }
  public var supportsChargeLimitingSuspension: Bool { capabilityBits & 0x20 != 0 }
}

/// What `_BPC` returns about peak-power threshold support (ACPI 6.4 section
/// 10.2.2.8). Levels are in the battery's power unit, milliwatts or
/// milliamperes.
public struct BatteryPowerCharacteristics: Equatable, Sendable {
  /// Exact support bits; only bits [1:0] are defined by ACPI.
  public let thresholdSupportBits: UInt32
  public let maximumInstantaneousPeakPowerThreshold: UInt32
  public let maximumSustainablePeakPowerThreshold: UInt32

  public init(_ elements: [ACPIObject]) throws(DriverError) {
    guard elements.count == 4 else { throw ACPIPowerRefusal.shape("_BPC") }
    guard try dword(elements[0], "_BPC") == 1 else { throw ACPIPowerRefusal.shape("_BPC") }
    thresholdSupportBits = try dword(elements[1], "_BPC")
    maximumInstantaneousPeakPowerThreshold = try dword(elements[2], "_BPC")
    maximumSustainablePeakPowerThreshold = try dword(elements[3], "_BPC")
    guard thresholdSupportBits & 0xffff_fffc == 0 else { throw ACPIPowerRefusal.shape("_BPC") }
  }

  public var supportsInstantaneousPeakThreshold: Bool { thresholdSupportBits & 1 != 0 }
  public var supportsSustainablePeakThreshold: Bool { thresholdSupportBits & 2 != 0 }

  /// Whether `_BPC` permits `_BPT` to program this threshold. Clearing all
  /// thresholds is identifier zero and needs no support bit.
  public func supports(_ kind: BatteryPowerThreshold.Kind) -> Bool {
    switch kind {
    case .clearAll: return true
    case .instantaneousPeakPower: return supportsInstantaneousPeakThreshold
    case .sustainablePeakPower: return supportsSustainablePeakThreshold
    }
  }
}

/// What `_BPS` returns about the battery's present power delivery
/// capability (ACPI 6.4 section 10.2.2.9). Levels are in the battery's
/// power unit and periods in milliseconds; zero means unsupported.
public struct BatteryPowerState: Equatable, Sendable {
  public let instantaneousPeakPowerLevel: UInt32
  public let instantaneousPeakPowerMilliseconds: UInt32
  public let sustainablePeakPowerLevel: UInt32
  public let sustainablePeakPowerMilliseconds: UInt32

  public init(_ elements: [ACPIObject]) throws(DriverError) {
    guard elements.count == 5 else { throw ACPIPowerRefusal.shape("_BPS") }
    guard try dword(elements[0], "_BPS") == 1 else { throw ACPIPowerRefusal.shape("_BPS") }
    instantaneousPeakPowerLevel = try dword(elements[1], "_BPS")
    instantaneousPeakPowerMilliseconds = try dword(elements[2], "_BPS")
    sustainablePeakPowerLevel = try dword(elements[3], "_BPS")
    sustainablePeakPowerMilliseconds = try dword(elements[4], "_BPS")
  }
}

/// One `_BPT` request. `clearAll` is the specification's threshold-identifier
/// zero; the two peak-power identifiers select which relative capability
/// change threshold is being armed or disabled.
public struct BatteryPowerThreshold: Equatable, Sendable {
  public enum Kind: UInt32, Equatable, Sendable {
    case clearAll = 0
    case instantaneousPeakPower = 1
    case sustainablePeakPower = 2
  }

  public let kind: Kind
  /// In the battery's power unit. Zero disables the selected threshold;
  /// for `clearAll` zero is the only defined value.
  public let value: UInt32

  public init(kind: Kind, value: UInt32) {
    self.kind = kind
    self.value = value
  }
}

/// The outcome of the battery `_OSC` capability negotiation (ACPI 6.4
/// sections 6.2.11 and 10.2.2.15). Status words are exact DWORD zero of the
/// returned capabilities buffer. Battery capability bits themselves are
/// one-way input, so no acknowledged-capability DWORD is invented from the
/// return buffer.
public struct BatteryCapabilityNegotiation: Equatable, Sendable {
  /// OSPM understands ACPI's revised battery-capacity-granularity definition.
  public static let revisedGranularityDefinition: UInt32 = 1
  /// OSPM implements battery power delivery capability threshold notifications.
  public static let powerDeliveryThresholdNotifications: UInt32 = 4

  /// No `_OSC` child object exists.
  public static let absent = BatteryCapabilityNegotiation(
    methodPresent: false, declaredCapabilities: 0, queryStatusBits: nil, activationStatusBits: nil)

  public let methodPresent: Bool
  /// The exact battery capability bits the driver declares when present.
  public let declaredCapabilities: UInt32
  public let queryStatusBits: UInt32?
  /// Nil when the query's error bits made an activation invocation pointless.
  public let activationStatusBits: UInt32?

  public init(
    methodPresent: Bool, declaredCapabilities: UInt32, queryStatusBits: UInt32?,
    activationStatusBits: UInt32?
  ) {
    self.methodPresent = methodPresent
    self.declaredCapabilities = declaredCapabilities
    self.queryStatusBits = queryStatusBits
    self.activationStatusBits = activationStatusBits
  }

  public var declaresRevisedGranularityDefinition: Bool {
    declaredCapabilities & Self.revisedGranularityDefinition != 0
  }
  public var declaresPowerDeliveryThresholdNotifications: Bool {
    declaredCapabilities & Self.powerDeliveryThresholdNotifications != 0
  }
  /// Bits one through three are the generic failure, unrecognized-UUID and
  /// unrecognized-revision errors; bit four (capabilities masked) is not a
  /// fundamental failure for the battery interface, whose capability DWORD
  /// is one-way.
  public var activationAccepted: Bool {
    guard let activationStatusBits else { return false }
    return activationStatusBits & 0x0e == 0
  }
}

/// What `_BST` returns (ACPI 6.4 section 10.2.2.11).
public struct BatteryStatus: Equatable, Sendable {
  public let discharging: Bool
  public let charging: Bool
  /// The battery is at the level where the system must save its state now.
  public let critical: Bool
  /// Firmware is holding the battery below full charge (ACPI's `_BST` bit 3).
  public let chargeLimiting: Bool
  /// How fast the battery is charging or discharging, in the battery's
  /// unit per hour; never negative.
  public let rate: UInt32?
  public let remainingCapacity: UInt32?
  public let millivolts: UInt32?

  public init(_ elements: [ACPIObject]) throws(DriverError) {
    guard elements.count == 4, case .integer(let stateWide) = elements[0],
      stateWide <= UInt64(UInt32.max)
    else {
      throw ACPIPowerRefusal.shape("_BST")
    }
    let state = UInt32(stateWide)
    // Bits [31:4] are reserved, and charging and discharging are mutually
    // exclusive. Either contradiction is malformed firmware evidence.
    guard state & ~UInt32(0xf) == 0, state & 3 != 3 else {
      throw ACPIPowerRefusal.shape("_BST")
    }
    discharging = state & 1 != 0
    charging = state & 2 != 0
    critical = state & 4 != 0
    chargeLimiting = state & 8 != 0
    guard case .integer(let wide) = elements[1], wide <= UInt64(UInt32.max)
    else { throw ACPIPowerRefusal.shape("_BST") }
    let raw = UInt32(truncatingIfNeeded: wide)
    if raw == .max {
      rate = nil
    } else if raw > 0x7fff_ffff {
      // Firmware that counts a discharge as a negative rate.
      rate = 0 &- raw
    } else {
      rate = raw
    }
    remainingCapacity = try quantity(elements[2], "_BST")
    millivolts = try quantity(elements[3], "_BST")
  }
}

/// One reading of a battery: the content of the `Battery` family. A value
/// the battery does not report is nil, never a guess. A control method
/// battery reports no temperature.
public struct BatteryReading: Equatable, Sendable {
  /// A battery is in the bay.
  public let present: Bool
  public let state: BatteryChargeState
  public let critical: Bool
  /// Firmware is holding the battery below full charge.
  public let chargeLimiting: Bool
  /// Charge held, of what the battery holds when full: 0 to 100.
  public let percent: UInt32?
  public let remainingMilliwattHours: UInt64?
  public let fullMilliwattHours: UInt64?
  public let designMilliwattHours: UInt64?
  /// Power flowing into or out of the battery.
  public let milliwatts: UInt64?
  public let millivolts: UInt32?
  /// Current flowing into or out of the battery.
  public let milliamperes: UInt64?
  /// What the battery still holds when full, of what it held when new:
  /// 0 to 100.
  public let healthPercent: UInt32?
  public let cycleCount: UInt32?
  /// At the present rate; nil unless discharging (or charging) at a known
  /// rate.
  public let secondsToEmpty: UInt64?
  public let secondsToFull: UInt64?

  /// No battery, or one firmware says nothing about.
  public static let absent = BatteryReading(present: false)
  static let unknown = BatteryReading(present: true)

  private init(present: Bool) {
    self.present = present
    state = .unknown
    critical = false
    chargeLimiting = false
    percent = nil
    remainingMilliwattHours = nil
    fullMilliwattHours = nil
    designMilliwattHours = nil
    milliwatts = nil
    millivolts = nil
    milliamperes = nil
    healthPercent = nil
    cycleCount = nil
    secondsToEmpty = nil
    secondsToFull = nil
  }

  public init(information: BatteryInformation, status: BatteryStatus) {
    present = true
    critical = status.critical
    chargeLimiting = status.chargeLimiting
    cycleCount = information.cycleCount
    millivolts = status.millivolts
    let full = information.fullCapacity ?? information.designCapacity
    let remaining = status.remainingCapacity

    if let remaining, let full {
      percent = UInt32(min(100, (UInt64(remaining) * 100 + UInt64(full) / 2) / UInt64(full)))
    } else {
      percent = nil
    }
    if let held = information.fullCapacity, let design = information.designCapacity {
      healthPercent = UInt32(min(100, (UInt64(held) * 100 + UInt64(design) / 2) / UInt64(design)))
    } else {
      healthPercent = nil
    }

    switch (status.charging, status.discharging) {
    case (true, false): state = .charging
    case (false, true): state = .discharging
    // Both at once is no state ACPI defines.
    case (true, true): state = .unknown
    case (false, false):
      if let remaining, let full {
        state = remaining >= full ? .full : .notCharging
      } else {
        state = .unknown
      }
    }

    // Times are a ratio of two numbers in the same unit, whichever it is.
    if state == .discharging, let remaining, let rate = status.rate, rate > 0 {
      secondsToEmpty = UInt64(remaining) * 3600 / UInt64(rate)
    } else {
      secondsToEmpty = nil
    }
    if state == .charging, let remaining, let full, let rate = status.rate, rate > 0 {
      secondsToFull = UInt64(full > remaining ? full - remaining : 0) * 3600 / UInt64(rate)
    } else {
      secondsToFull = nil
    }

    // Capacities are converted at the voltage the battery is designed for,
    // so they do not move with the load; power and current at the voltage
    // it has now.
    func energy(_ capacity: UInt32?) -> UInt64? {
      guard let capacity else { return nil }
      switch information.unit {
      case .energy: return UInt64(capacity)
      case .charge:
        guard let volts = information.designMillivolts else { return nil }
        return UInt64(capacity) * UInt64(volts) / 1000
      }
    }
    remainingMilliwattHours = energy(remaining)
    fullMilliwattHours = energy(information.fullCapacity)
    designMilliwattHours = energy(information.designCapacity)
    let volts = status.millivolts.flatMap { $0 > 0 ? $0 : nil } ?? information.designMillivolts
    switch (information.unit, status.rate, volts) {
    case (.energy, let rate?, let volts?):
      milliwatts = UInt64(rate)
      milliamperes = UInt64(rate) * 1000 / UInt64(volts)
    case (.energy, let rate?, nil):
      milliwatts = UInt64(rate)
      milliamperes = nil
    case (.charge, let rate?, let volts?):
      milliwatts = UInt64(rate) * UInt64(volts) / 1000
      milliamperes = UInt64(rate)
    case (.charge, let rate?, nil):
      milliwatts = nil
      milliamperes = UInt64(rate)
    default:
      milliwatts = nil
      milliamperes = nil
    }
  }
}

/// A reading with when it was made. `generation` counts the times what the
/// device reports has changed, so a reader knows whether it has seen this.
public struct Sampled<Reading: Equatable & Sendable>: Equatable, Sendable {
  public let reading: Reading
  public let generation: UInt64
  /// Monotonic time of the evaluation the reading comes from.
  public let timestampNanoseconds: UInt64

  public init(reading: Reading, generation: UInt64, timestampNanoseconds: UInt64) {
    self.reading = reading
    self.generation = generation
    self.timestampNanoseconds = timestampNanoseconds
  }
}

/// The `Battery` family as the power service holds one battery.
public protocol BatteryEndpoint: Sendable {
  /// What the battery is; nil when the bay is empty or firmware does not say.
  func information() -> Result<BatteryInformation?, DriverError>
  /// The last reading, without asking firmware.
  func reading() -> Result<Sampled<BatteryReading>, DriverError>
  /// Asks firmware for the battery's status now.
  func refresh() -> Result<Sampled<BatteryReading>, DriverError>
  /// Asks to be signalled when the charge falls to `percent` of full, or
  /// no longer (`nil`). Unsupported when firmware has no trip point.
  func setAlert(atPercent percent: UInt32?) -> Result<Void, DriverError>

  /// `_BCT`: the exact DWORD estimate in seconds for charging to
  /// `percent` of last full capacity. Zero and `UInt32.max` keep their ACPI
  /// meanings of an unattainable target and an unknown time.
  func chargeTime(toPercent percent: UInt32) -> Result<UInt32, DriverError>
  /// `_BMA`: sets the capacity-measurement averaging interval in
  /// milliseconds and returns firmware's exact status DWORD.
  func setMeasurementAveragingInterval(milliseconds: UInt32) -> Result<UInt32, DriverError>
  /// `_BMS`: sets the capacity-measurement sampling time in milliseconds
  /// and returns firmware's exact status DWORD.
  func setMeasurementSamplingTime(milliseconds: UInt32) -> Result<UInt32, DriverError>
  /// `_BMD`: the exact calibration and charger-control evidence, validated
  /// for reserved bits and mutually exclusive states.
  func maintenanceData() -> Result<BatteryMaintenanceData, DriverError>
  /// `_BMC`: applies the exact maintenance control bits. Only bits [3:0]
  /// are defined input; the method must return nothing.
  func setMaintenanceControl(_ control: UInt32) -> Result<Void, DriverError>
  /// `_BPC`: static peak-power threshold characteristics.
  func powerCharacteristics() -> Result<BatteryPowerCharacteristics, DriverError>
  /// `_BPS`: the battery's present peak-power delivery capability.
  func powerState() -> Result<BatteryPowerState, DriverError>
  /// `_BPT`: arms, disables or clears one relative peak-power threshold and
  /// returns firmware's exact status DWORD. The request is checked against
  /// the maximum `_BPC` reports before AML runs.
  func setPowerThreshold(_ threshold: BatteryPowerThreshold) -> Result<UInt32, DriverError>
  /// `_BTH`: communicates the battery charging thermal throttle limit, zero
  /// through one hundred percent. The method must return nothing.
  func setThermalThrottleLimit(percent: UInt32) -> Result<Void, DriverError>
  /// `_BTM`: the exact DWORD estimated runtime at `rate` in the battery's
  /// power unit, or at the present average rate when `rate` is zero. Zero
  /// and `UInt32.max` keep their ACPI meanings.
  func estimatedRuntime(atRate rate: UInt32) -> Result<UInt32, DriverError>
  /// `_BTP`: sets or clears the capacity trip point in the battery's power
  /// unit. Unlike `setAlert(atPercent:)`, this is the exact ACPI control in
  /// firmware's unit. The method must return nothing.
  func setTripPoint(_ value: UInt32) -> Result<Void, DriverError>
  /// The exact outcome of the battery `_OSC` negotiation made before the
  /// battery's information objects were evaluated, refreshed after a
  /// capabilities notification or resume.
  func capabilityNegotiation() -> BatteryCapabilityNegotiation
}

public enum BatteryFamily: DeviceKitFamilyType {
  public static let familyName = "Battery"
  public typealias Implementation = any BatteryEndpoint
  public typealias Client = any BatteryEndpoint
}
