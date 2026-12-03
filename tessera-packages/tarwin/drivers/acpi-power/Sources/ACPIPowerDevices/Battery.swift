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
/// for "unknown". Anything above the range is unknown too.
private func quantity(_ object: ACPIObject, _ method: String) throws(DriverError) -> UInt32? {
  guard case .integer(let wide) = object else { throw ACPIPowerRefusal.shape(method) }
  let value = UInt32(truncatingIfNeeded: wide)
  return value <= 0x7fff_ffff ? value : nil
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
  public let model: String
  public let serial: String
  public let chemistry: String
  public let manufacturer: String

  /// From the package `_BIX` returns (ACPI 6.4 section 10.2.2.2).
  public init(extended elements: [ACPIObject]) throws(DriverError) {
    guard elements.count >= 20 else { throw ACPIPowerRefusal.shape("_BIX") }
    try self.init(
      "_BIX", unit: elements[1], design: elements[2], full: elements[3],
      technology: elements[4], voltage: elements[5], warning: elements[6], low: elements[7],
      cycles: elements[8], labels: elements[16..<20])
  }

  /// From the package `_BIF` returns (ACPI 6.4 section 10.2.2.1).
  public init(basic elements: [ACPIObject]) throws(DriverError) {
    guard elements.count >= 13 else { throw ACPIPowerRefusal.shape("_BIF") }
    try self.init(
      "_BIF", unit: elements[0], design: elements[1], full: elements[2],
      technology: elements[3], voltage: elements[4], warning: elements[5], low: elements[6],
      cycles: nil, labels: elements[9..<13])
  }

  private init(
    _ method: String, unit: ACPIObject, design: ACPIObject, full: ACPIObject,
    technology: ACPIObject, voltage: ACPIObject, warning: ACPIObject, low: ACPIObject,
    cycles: ACPIObject?, labels: ArraySlice<ACPIObject>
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
    guard case .integer(let kind) = technology else { throw ACPIPowerRefusal.shape(method) }
    rechargeable = kind != 0
    designMillivolts = try capacity(voltage)
    warningCapacity = try quantity(warning, method)
    lowCapacity = try quantity(low, method)
    cycleCount = try cycles.flatMap { object throws(DriverError) in try quantity(object, method) }
    let names = Array(labels)
    model = label(names[0])
    serial = label(names[1])
    chemistry = label(names[2])
    manufacturer = label(names[3])
  }
}

/// What `_BST` returns (ACPI 6.4 section 10.2.2.11).
public struct BatteryStatus: Equatable, Sendable {
  public let discharging: Bool
  public let charging: Bool
  /// The battery is at the level where the system must save its state now.
  public let critical: Bool
  /// How fast the battery is charging or discharging, in the battery's
  /// unit per hour; never negative.
  public let rate: UInt32?
  public let remainingCapacity: UInt32?
  public let millivolts: UInt32?

  public init(_ elements: [ACPIObject]) throws(DriverError) {
    guard elements.count >= 4, case .integer(let state) = elements[0] else {
      throw ACPIPowerRefusal.shape("_BST")
    }
    discharging = state & 1 != 0
    charging = state & 2 != 0
    critical = state & 4 != 0
    guard case .integer(let wide) = elements[1] else { throw ACPIPowerRefusal.shape("_BST") }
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
}

public enum BatteryFamily: DeviceKitFamilyType {
  public static let familyName = "Battery"
  public typealias Implementation = any BatteryEndpoint
  public typealias Client = any BatteryEndpoint
}
