// Platform hardware sensors as a power-plane service. These are the
// machine's own measurement points — temperature, voltage, current, power,
// fan speed, pressure and vendor measurements — not the user-facing motion
// and ambient sensors of the `Sensors` family. A controller numbers its
// sensor resources from zero; a platform wire identifier carried inside a
// description is evidence owned by the controller implementation and never
// becomes the manager-facing resource number.
//
// Values deliberately retain the platform's unit type and power-of-ten
// scale instead of being converted through floating point. That keeps a
// negative scale, a signed reading and a platform-defined unit exact across
// the wire boundary.

import TarwinDeviceKit

/// The unit or quantity a platform sensor or one of its axes measures.
/// Values not named here remain representable: SCMI reserves part of the
/// space for platform and vendor measurements, so refusal cannot depend on
/// membership in a closed enum.
public struct PlatformSensorMeasurementType: RawRepresentable, Equatable, Hashable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let unspecified = Self(rawValue: 0x01)
  public static let celsius = Self(rawValue: 0x02)
  public static let fahrenheit = Self(rawValue: 0x03)
  public static let kelvin = Self(rawValue: 0x04)
  public static let volts = Self(rawValue: 0x05)
  public static let amperes = Self(rawValue: 0x06)
  public static let watts = Self(rawValue: 0x07)
  public static let joules = Self(rawValue: 0x08)
  public static let coulombs = Self(rawValue: 0x09)
  public static let voltAmperes = Self(rawValue: 0x0a)
  public static let nits = Self(rawValue: 0x0b)
  public static let lumens = Self(rawValue: 0x0c)
  public static let lux = Self(rawValue: 0x0d)
  public static let candelas = Self(rawValue: 0x0e)
  public static let kilopascals = Self(rawValue: 0x0f)
  public static let newtons = Self(rawValue: 0x11)
  public static let cubicFeetPerMinute = Self(rawValue: 0x12)
  public static let revolutionsPerMinute = Self(rawValue: 0x13)
  public static let hertz = Self(rawValue: 0x14)
  public static let seconds = Self(rawValue: 0x15)
  public static let metres = Self(rawValue: 0x1f)
  public static let cubicMetres = Self(rawValue: 0x21)
  public static let litres = Self(rawValue: 0x22)
  public static let radians = Self(rawValue: 0x24)
  public static let gravities = Self(rawValue: 0x28)
  public static let gauss = Self(rawValue: 0x2d)
  public static let henries = Self(rawValue: 0x2f)
  public static let farads = Self(rawValue: 0x30)
  public static let ohms = Self(rawValue: 0x31)
  public static let partsPerMillion = Self(rawValue: 0x35)
  public static let decibels = Self(rawValue: 0x36)
  public static let colorTemperatureKelvin = Self(rawValue: 0x3b)
  public static let bits = Self(rawValue: 0x3c)
  public static let bytes = Self(rawValue: 0x3d)
  public static let percentage = Self(rawValue: 0x41)
  public static let pascals = Self(rawValue: 0x42)
  public static let counts = Self(rawValue: 0x43)
  public static let grams = Self(rawValue: 0x44)
  public static let newtonMetres = Self(rawValue: 0x45)
}

/// The inclusive range of values a sensor or axis can represent. The scale
/// of the owning description applies to both bounds.
public struct PlatformSensorValueRange: Equatable, Sendable {
  public let minimum: Int64
  public let maximum: Int64
  public init(minimum: Int64, maximum: Int64) {
    self.minimum = minimum
    self.maximum = maximum
  }
}

/// Measurement resolution as `value × 10^exponent` in the owning unit.
public struct PlatformSensorResolution: Equatable, Sendable {
  public let value: UInt32
  public let exponent: Int
  public init(value: UInt32, exponent: Int) {
    self.value = value
    self.exponent = exponent
  }
}

/// One update interval exactly as the platform represents it:
/// `seconds × 10^exponent` seconds. The split form is preserved because a
/// platform can advertise intervals whose exact binary nanosecond
/// conversion overflows or loses the wire distinction between forms.
public struct PlatformSensorUpdateInterval: Equatable, Sendable {
  public let seconds: UInt32
  public let exponent: Int
  public init(seconds: UInt32, exponent: Int) {
    self.seconds = seconds
    self.exponent = exponent
  }
}

/// The update intervals a sensor accepts. A segmented table is the wire's
/// exact lowest/highest/step triple; it is not expanded, so no interval is
/// invented and a zero step remains visible as malformed platform evidence
/// rather than producing an unbounded sequence here.
public enum PlatformSensorUpdateIntervals: Equatable, Sendable {
  case discrete([PlatformSensorUpdateInterval])
  case segmented(
    lowest: PlatformSensorUpdateInterval, highest: PlatformSensorUpdateInterval,
    step: PlatformSensorUpdateInterval)
}

/// One axis of a multi-axis sensor. Axis order is the platform's reading
/// order and is part of the contract.
public struct PlatformSensorAxisDescription: Equatable, Sendable {
  /// The axis identifier the platform assigns. It is evidence, not a
  /// zero-based resource number.
  public let identifier: UInt32
  public let type: PlatformSensorMeasurementType
  /// The power-of-ten scale applied to readings of this axis.
  public let scale: Int
  public let name: String
  public let resolution: PlatformSensorResolution?
  public let range: PlatformSensorValueRange?

  public init(
    identifier: UInt32, type: PlatformSensorMeasurementType, scale: Int, name: String,
    resolution: PlatformSensorResolution? = nil, range: PlatformSensorValueRange? = nil
  ) {
    self.identifier = identifier
    self.type = type
    self.scale = scale
    self.name = name
    self.resolution = resolution
    self.range = range
  }
}

/// Immutable discovery evidence of one platform sensor.
public struct PlatformSensorDescription: Equatable, Sendable {
  /// The sensor identifier used on the platform wire. Resource lookup in
  /// the family remains zero-based; this identifier is retained so
  /// diagnostics and future notification routing can attribute platform
  /// evidence exactly.
  public let identifier: UInt32
  public let name: String
  public let type: PlatformSensorMeasurementType
  /// The power-of-ten scale applied to scalar readings.
  public let scale: Int
  public let tripPointCount: Int
  /// The platform can complete a read through SCMI's delayed-response
  /// mechanism. The SCMI driver uses that form when the interface's
  /// platform-to-agent lane and interrupt exist, and otherwise preserves
  /// the same reading through the synchronous command form.
  public let supportsAsynchronousReads: Bool
  /// Whether the platform can emit continuous-update notifications after
  /// this agent subscribes the sensor on its agent-directed event lane.
  public let supportsContinuousUpdateNotifications: Bool
  /// Power-of-ten scale of platform timestamps, when readings carry them.
  public let timestampExponent: Int?
  /// Axes in reading order. Empty means a scalar sensor.
  public let axes: [PlatformSensorAxisDescription]
  /// Nil when the platform does not implement interval discovery for the
  /// sensor; empty means it positively reports no selectable intervals.
  public let updateIntervals: PlatformSensorUpdateIntervals?
  /// Average active power in microwatts when the platform reports it.
  public let powerMicrowatts: UInt32?
  public let resolution: PlatformSensorResolution?
  public let range: PlatformSensorValueRange?

  public init(
    identifier: UInt32, name: String, type: PlatformSensorMeasurementType, scale: Int,
    tripPointCount: Int, supportsAsynchronousReads: Bool,
    supportsContinuousUpdateNotifications: Bool, timestampExponent: Int?,
    axes: [PlatformSensorAxisDescription] = [],
    updateIntervals: PlatformSensorUpdateIntervals? = nil,
    powerMicrowatts: UInt32? = nil, resolution: PlatformSensorResolution? = nil,
    range: PlatformSensorValueRange? = nil
  ) {
    self.identifier = identifier
    self.name = name
    self.type = type
    self.scale = scale
    self.tripPointCount = tripPointCount
    self.supportsAsynchronousReads = supportsAsynchronousReads
    self.supportsContinuousUpdateNotifications = supportsContinuousUpdateNotifications
    self.timestampExponent = timestampExponent
    self.axes = axes
    self.updateIntervals = updateIntervals
    self.powerMicrowatts = powerMicrowatts
    self.resolution = resolution
    self.range = range
  }
}

/// How the platform chooses an advertised update interval when the exact
/// requested interval is unavailable.
public enum PlatformSensorRounding: UInt32, Equatable, Sendable {
  case down = 0
  case up = 1
  case automatic = 2
}

/// The synchronous sensor configuration. Update interval and timestamped
/// readings are meaningful only while the sensor is enabled; the wire shape
/// is preserved as independent fields so callers do not have to encode bits.
public struct PlatformSensorConfiguration: Equatable, Sendable {
  public var enabled: Bool
  public var timestamped: Bool
  public var updateInterval: PlatformSensorUpdateInterval?
  public var rounding: PlatformSensorRounding

  public init(
    enabled: Bool, timestamped: Bool = false,
    updateInterval: PlatformSensorUpdateInterval? = nil,
    rounding: PlatformSensorRounding = .automatic
  ) {
    self.enabled = enabled
    self.timestamped = timestamped
    self.updateInterval = updateInterval
    self.rounding = rounding
  }
}

/// Which crossing direction a trip point reports.
public enum PlatformSensorTripDirection: UInt32, Equatable, Sendable {
  case positive = 1
  case negative = 2
  case both = 3
}

/// The direction in which a trip-point threshold was crossed. Unlike the
/// programming mask, one completed crossing is exactly one direction.
public enum PlatformSensorTripCrossing: Equatable, Sendable {
  case positive
  case negative
}

/// One platform-initiated sensor event. `sensor` is the controller's
/// zero-based resource number, already translated from the wire identifier;
/// `agent` is the platform's agent evidence and is preserved rather than
/// assumed to be this driver.
public enum PlatformSensorEvent: Equatable, Sendable {
  case tripPoint(sensor: Int, agent: UInt32, point: UInt8, crossing: PlatformSensorTripCrossing)
  case continuousUpdate(sensor: Int, agent: UInt32, reading: PlatformSensorReading)
}

/// Events removed from the controller's bounded queue. `dropped` is the
/// number discarded since the previous drain because the queue was full;
/// discarding a whole event never leaves a partial one behind.
public struct PlatformSensorEventDrain: Equatable, Sendable {
  public let events: [PlatformSensorEvent]
  public let dropped: UInt64
  public init(events: [PlatformSensorEvent], dropped: UInt64) {
    self.events = events
    self.dropped = dropped
  }
}

/// One sample of one scalar sensor or one axis. `timestamp` is nil when
/// the platform supplies no timestamp or supplies the zero no-evidence
/// value; its scale is the description's `timestampExponent`.
public struct PlatformSensorSample: Equatable, Sendable {
  public let value: Int64
  public let timestamp: UInt64?
  public init(value: Int64, timestamp: UInt64? = nil) {
    self.value = value
    self.timestamp = timestamp
  }
}

/// One synchronous reading. A scalar sensor produces one sample; a
/// multi-axis sensor produces one per axis in description order.
public struct PlatformSensorReading: Equatable, Sendable {
  public let samples: [PlatformSensorSample]
  public init(samples: [PlatformSensorSample]) { self.samples = samples }
}

/// The platform-sensor controller implementation. As with the other power
/// plane services, the manager is the only client: resource indexes are the
/// controller's zero-based inventory order, absent resources are
/// `invalidRequest`, operations the platform does not implement are
/// `unsupported`, malformed platform evidence is `hardware`, and removal is
/// terminal `deviceRemoved` evidence.
public protocol PlatformSensorController: Sendable {
  var sensorCount: Int { get }
  /// Immutable discovery evidence. The first call may enumerate the
  /// platform's paginated descriptions; later calls cost no discovery
  /// traffic because descriptions are immutable for the device epoch.
  func describe(sensor: Int) -> Result<PlatformSensorDescription, DriverError>
  /// The exact synchronous configuration. This requires SCMI sensor
  /// protocol version 3 or later.
  func configuration(sensor: Int) -> Result<PlatformSensorConfiguration, DriverError>
  /// Replaces the exact synchronous configuration. Unknown or unadvertised
  /// intervals are refused by the platform, never silently rounded here.
  func setConfiguration(
    sensor: Int, _ configuration: PlatformSensorConfiguration
  ) -> Result<Void, DriverError>
  /// Performs one read. A platform sensor that advertises asynchronous
  /// completion may use SCMI's delayed-response lane internally, but this
  /// call still returns the reading or a bounded refusal.
  func read(sensor: Int) -> Result<PlatformSensorReading, DriverError>
  /// Programs one trip point. Delivery of the crossing additionally
  /// requires `setTripPointNotifications`; the threshold programming itself
  /// does not imply a subscription.
  func setTripPoint(
    sensor: Int, point: UInt8, value: Int64, direction: PlatformSensorTripDirection
  ) -> Result<Void, DriverError>
  /// Subscribes or unsubscribes this agent to the sensor's trip-point
  /// notifications. An interface without an agent-directed event lane is
  /// `unsupported`; a sensor without trip points may still subscribe but
  /// can never produce crossing evidence.
  func setTripPointNotifications(sensor: Int, enabled: Bool) -> Result<Void, DriverError>
  /// Subscribes or unsubscribes this agent to continuous-update
  /// notifications. The sensor must advertise the capability on SCMI sensor
  /// protocol version 3 or later, and the event lane must fit its exact
  /// reading shape.
  func setContinuousUpdateNotifications(sensor: Int, enabled: Bool) -> Result<Void, DriverError>
  /// Removes the events already received from the platform's event lane.
  /// The queue is bounded; `dropped` preserves exact overflow evidence.
  func takeEvents() -> Result<PlatformSensorEventDrain, DriverError>
}

public enum PlatformSensorFamily: DeviceKitFamilyType {
  public static let familyName = "PlatformSensor"
  public typealias Implementation = any PlatformSensorController
  public typealias Client = any PlatformSensorController
}
