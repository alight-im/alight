// The `Thermal` family (DeviceKit.md section 14.2): zone temperatures and
// trip points from firmware, and fans with their curves.

import ACPIPowerDevices
import TarwinDeviceKit

/// What a thermal zone says now.
public struct ThermalZoneReading: Equatable, Sendable {
  /// Nil when firmware did not give the temperature.
  public let millidegrees: Int?
  public let trips: ThermalTrips
  /// How often firmware asks for the zone to be read (`_TZP`); zero when it
  /// notifies of every change that matters.
  public let pollingMilliseconds: UInt32
  /// What the zone asks of each cooling device it names.
  public let cooling: [CoolingAssignment]

  public init(millidegrees: Int?, trips: ThermalTrips, pollingMilliseconds: UInt32) {
    self.millidegrees = millidegrees
    self.trips = trips
    self.pollingMilliseconds = pollingMilliseconds
    cooling = trips.cooling(at: millidegrees)
  }

  private func reached(_ trip: Int?) -> Bool {
    guard let millidegrees, let trip else { return false }
    return millidegrees >= trip
  }
  /// The temperature is at or above the trip point. With no temperature,
  /// none is known to be reached.
  public var critical: Bool { reached(trips.critical) }
  public var hot: Bool { reached(trips.hot) }
  /// `_CR3`: the temperature is at or above firmware's warm threshold.
  public var warm: Bool { reached(trips.warm) }
  public var passive: Bool { reached(trips.passive) }
}

/// The cooling mode `_SCP` conveys to platform firmware.
public enum ThermalCoolingMode: UInt64, Equatable, Sendable {
  /// Prefer active cooling where either policy is possible.
  case active = 0
  /// Prefer passive cooling where either policy is possible.
  case passive = 1
}

/// A complete ACPI 6.x cooling-policy statement. Acoustic and power limits
/// use ACPI's one-through-five scale; invalid values are unrepresentable,
/// so a bad policy is refused before firmware is invoked.
public struct ThermalCoolingPolicy: Equatable, Sendable {
  /// The mode argument of `_SCP`.
  public let mode: ThermalCoolingMode
  /// ACPI acoustic tolerance, one through five.
  public let acousticLimit: UInt64
  /// ACPI active-cooling power tolerance, one through five.
  public let powerLimit: UInt64

  public init?(mode: ThermalCoolingMode, acousticLimit: UInt64, powerLimit: UInt64) {
    guard (1...5).contains(acousticLimit), (1...5).contains(powerLimit) else { return nil }
    self.mode = mode
    self.acousticLimit = acousticLimit
    self.powerLimit = powerLimit
  }
}

public protocol ThermalZoneEndpoint: Sendable {
  /// The last reading, without asking firmware.
  func reading() -> Result<Sampled<ThermalZoneReading>, DriverError>
  /// Asks firmware for the temperature now.
  func refresh() -> Result<Sampled<ThermalZoneReading>, DriverError>
  /// Tells firmware the system's cooling policy through `_SCP`, then
  /// re-reads the trip points and relationship tables as ACPI requires.
  func setCoolingPolicy(_ policy: ThermalCoolingPolicy) -> Result<Void, DriverError>
}

/// One point of a fan's curve (`_FPS`).
public struct FanState: Equatable, Sendable {
  /// What `_FSL` takes to put the fan in this state.
  public let control: UInt32
  /// The active trip point (`_ACx`) the state is meant for, when firmware
  /// names one.
  public let tripPoint: UInt8?
  public let revolutionsPerMinute: UInt32?
  /// In tenths of a decibel.
  public let noise: UInt32?
  public let milliwatts: UInt32?
}

/// What a fan is and how it is set.
public struct FanInformation: Equatable, Sendable {
  public enum Control: Equatable, Sendable {
    /// To one of `states`.
    case states
    /// To a share of its highest speed, in multiples of `step` percent.
    case percent(step: UInt8)
    /// On with power and off without (a fan from before ACPI 4.0).
    case power
  }
  public let control: Control
  /// Firmware notifies when the fan turns too slowly.
  public let lowSpeedNotification: Bool
  /// The curve, slowest state first; empty when firmware gives none.
  public let states: [FanState]
}

public struct FanReading: Equatable, Sendable {
  /// What the fan is set to, as `_FSL` takes it; nil for a fan set by
  /// power alone and when firmware does not say.
  public let level: UInt32?
  public let revolutionsPerMinute: UInt32?
  /// Nil when nothing says: a fan set by power alone that nobody has set.
  public let running: Bool?
}

public protocol CoolingDeviceEndpoint: Sendable {
  func information() -> Result<FanInformation, DriverError>
  func reading() -> Result<Sampled<FanReading>, DriverError>
  func refresh() -> Result<Sampled<FanReading>, DriverError>
  /// Sets the device to what `request` asks; it keeps to it across sleep.
  func setCooling(_ request: CoolingRequest) -> Result<Void, DriverError>
}

/// A node of the `Thermal` family is a zone or a cooling device.
public enum ThermalImplementation: Sendable {
  case zone(any ThermalZoneEndpoint)
  case coolingDevice(any CoolingDeviceEndpoint)
}

public enum ThermalFamily: DeviceKitFamilyType {
  public static let familyName = "Thermal"
  public typealias Implementation = ThermalImplementation
  public typealias Client = ThermalImplementation
}

/// The property a thermal zone's node is published with: thermal zones are
/// not devices and have no hardware ID to match.
public enum ThermalZoneNode {
  public static let propertyKey = "acpi.object"
  public static let propertyValue = "ThermalZone"
}
