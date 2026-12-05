import TarwinDeviceKit

// The `Sensors` family (DeviceKit.md section 13.3) as a driver registers it
// on a sensor hub's node. Samples do not pass through here: they go to the
// sensor service on the hub's ring, written by `SensorSampleWriter`. This
// is the control side: what the sensors are, and how each is to report.

/// What a sensor declares of itself (DeviceKit.md 13.3 item 2: ranges,
/// resolution, rates and its hardware FIFO). Values are in the unit of the
/// kind's samples: m/s² (accelerometer, gravity, linear acceleration),
/// rad/s (gyroscope), µT (magnetometer), hPa (barometer), lux (ambient
/// light), cm (proximity), °C (temperature), percent (humidity), steps
/// (step counter), beats a minute (heart rate), radians (hinge); a step
/// detector's sample is one for each detected step; a rotation vector is
/// a unit quaternion (x, y, z, w).
public struct SensorInfo: Equatable, Sendable {
  /// The sensor's index in its hub: what `configure` takes and samples carry.
  public let index: Int
  public let kind: SensorKind
  public let minimum: Float
  public let maximum: Float
  public let resolution: Float
  /// The shortest and longest time between samples the sensor can be set
  /// to; both zero for a sensor whose rate cannot be set.
  public let minimumIntervalMicroseconds: UInt64
  public let maximumIntervalMicroseconds: UInt64
  /// How long the sensor can hold samples in its own FIFO before it has to
  /// report them; zero for a sensor without one.
  public let maximumReportLatencyNanoseconds: UInt64
  /// The sensor can report, and so wake the system, while the system sleeps.
  public let wakeCapable: Bool
  /// A proximity sensor that says only whether something is near: it
  /// reports 0 when something is and `maximum` when nothing is.
  public let binary: Bool
}

/// How the sensor service wants one sensor to report.
public struct SensorRequest: Equatable, Sendable {
  /// Samples a second; zero switches the sensor off.
  public var rateHz: UInt32
  /// How long the sensor may hold samples before reporting them (batching).
  public var maxReportLatencyNanoseconds: UInt64
  /// Keep reporting while the system sleeps, waking it.
  public var wake: Bool

  public init(rateHz: UInt32, maxReportLatencyNanoseconds: UInt64 = 0, wake: Bool = false) {
    self.rateHz = rateHz
    self.maxReportLatencyNanoseconds = maxReportLatencyNanoseconds
    self.wake = wake
  }
  public static let off = SensorRequest(rateHz: 0)
}

/// What is in force, as the sensor itself says after being asked: a sensor
/// rounds a rate to one it has.
public struct SensorSetting: Equatable, Sendable {
  public let enabled: Bool
  /// Zero when the sensor does not say (it has no report interval).
  public let intervalMicroseconds: UInt64
  public let reportLatencyNanoseconds: UInt64
  public let wake: Bool

  public static let off = SensorSetting(
    enabled: false, intervalMicroseconds: 0, reportLatencyNanoseconds: 0, wake: false)
}

/// One sensor hub as the sensor service holds it.
public protocol SensorHubEndpoint: Sendable {
  var sensors: [SensorInfo] { get }
  /// Sets how a sensor reports. Refused for an index the hub does not have.
  func configure(sensor: Int, _ request: SensorRequest) -> Result<SensorSetting, DriverError>
  func setting(sensor: Int) -> Result<SensorSetting, DriverError>
}

public enum SensorsFamily: DeviceKitFamilyType {
  public static let familyName = "Sensors"
  public typealias Implementation = any SensorHubEndpoint
  public typealias Client = any SensorHubEndpoint
}
