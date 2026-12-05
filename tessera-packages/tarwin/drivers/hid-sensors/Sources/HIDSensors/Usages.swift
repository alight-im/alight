import HIDInput

// The HID Sensors usage page (HID Usage Tables, page 0x20; "HID Sensor
// Usages", HUTRR39) as far as this driver acts on it, and what a sensor is
// to the sensor service.

/// What a sensor measures, numbered as LibTessera numbers sensor kinds
/// (LibTessera.md 16.2, `SensorKind`).
public enum SensorKind: UInt32, Equatable, Hashable, Sendable {
  case accelerometer = 0
  case gyroscope = 1
  case magnetometer = 2
  case barometer = 3
  case ambientLight = 4
  case proximity = 5
  case gravity = 6
  case linearAcceleration = 7
  case rotationVector = 8
  case stepCounter = 9
  case stepDetector = 10
  case temperature = 11
  case humidity = 12
  case heartRate = 13
  case hinge = 14
  /// Orientation as rotation about the X, Y and Z axes, in radians.
  case orientation = 15
  /// The significant-motion trigger: a sample of one when motion is detected.
  case significant = 16
}

/// The shape of one sample (LibTessera.md 16.2, `sampleFormat`).
public enum SensorSampleFormat: UInt32, Equatable, Sendable {
  case vector3F32 = 0
  case scalarF32 = 1
  case quaternionF32 = 2

  /// Values one sample carries.
  public var valueCount: Int {
    switch self {
    case .vector3F32: return 3
    case .scalarF32: return 1
    case .quaternionF32: return 4
    }
  }
}

extension SensorKind {
  public var format: SensorSampleFormat {
    switch self {
    case .accelerometer, .gyroscope, .magnetometer, .gravity, .linearAcceleration, .orientation:
      return .vector3F32
    case .rotationVector: return .quaternionF32
    case .barometer, .ambientLight, .proximity, .temperature, .humidity, .stepCounter,
      .stepDetector, .heartRate, .hinge, .significant:
      return .scalarF32
    }
  }
}

enum SensorUsage {
  static let page: UInt16 = 0x20

  // Sensor types: the usage of a sensor's collection.
  static let typeRange: ClosedRange<UInt16> = 0x10...0xff
  static let presence: UInt16 = 0x11
  static let proximity: UInt16 = 0x12
  static let pressure: UInt16 = 0x31
  static let humidity: UInt16 = 0x32
  static let heartRateSensor: UInt16 = 0x16
  static let temperature: UInt16 = 0x33
  static let ambientLight: UInt16 = 0x41
  static let accelerometer3D: UInt16 = 0x73
  static let gyrometer3D: UInt16 = 0x76
  static let motionDetector: UInt16 = 0x77
  static let gravityVector: UInt16 = 0x7b
  static let linearAccelerometer: UInt16 = 0x7c
  static let compass3D: UInt16 = 0x83
  static let inclinometer3D: UInt16 = 0x86
  static let deviceOrientation: UInt16 = 0x8a
  static let inclinometer: UInt16 = 0x8c
  static let pedometer: UInt16 = 0xb4
  static let stepDetection: UInt16 = 0xb5
  static let hingeAngleSensor: UInt16 = 0xe4

  // Common fields of an input report.
  static let state: UInt16 = 0x201
  static let timestamp: UInt16 = 0x529

  // Properties, in the feature report.
  static let minimumReportInterval: UInt16 = 0x304
  static let reportInterval: UInt16 = 0x30e
  static let changeSensitivityAbsolute: UInt16 = 0x30f
  static let resolution: UInt16 = 0x313
  static let rangeMaximum: UInt16 = 0x314
  static let rangeMinimum: UInt16 = 0x315
  static let reportingState: UInt16 = 0x316
  static let powerState: UInt16 = 0x319
  static let reportLatency: UInt16 = 0x31b

  // Data fields.
  static let dataRange: ClosedRange<UInt16> = 0x400...0x7ff
  static let atmosphericPressure: UInt16 = 0x431
  static let relativeHumidity: UInt16 = 0x433
  static let environmentalTemperature: UInt16 = 0x434
  static let motionState: UInt16 = 0x451
  static let accelerationX: UInt16 = 0x453
  static let angularVelocityX: UInt16 = 0x457
  static let tiltX: UInt16 = 0x47f
  static let quaternion: UInt16 = 0x483
  static let magneticFluxX: UInt16 = 0x485
  static let humanPresence: UInt16 = 0x4b1
  static let humanProximityRange: UInt16 = 0x4b2
  static let heartRate: UInt16 = 0x4b8
  static let illuminance: UInt16 = 0x4d1
  static let stepCount: UInt16 = 0x594
  static let stepType: UInt16 = 0x597
  static let hingeAngle: UInt16 = 0x5e1

  // A data field's usage with a modifier in its top four bits names a
  // property of that field.
  static let modifierMask: UInt16 = 0xf000
  static let changeSensitivityModifier: UInt16 = 0x1000
  static let maximumModifier: UInt16 = 0x2000
  static let minimumModifier: UInt16 = 0x3000
  static let resolutionModifier: UInt16 = 0x5000

  // Selectors of the enumerated properties, each in declaration order.
  static let stateFirst: UInt16 = 0x800
  static let stateUndefined: UInt16 = 0x800
  static let stateReady: UInt16 = 0x801
  static let stateLast: UInt16 = 0x806
  static let reportingFirst: UInt16 = 0x840
  static let reportNoEvents: UInt16 = 0x840
  static let reportAllEvents: UInt16 = 0x841
  static let reportAllEventsWake: UInt16 = 0x844
  static let reportingLast: UInt16 = 0x845
  static let powerFirst: UInt16 = 0x850
  static let powerFull: UInt16 = 0x851
  static let powerLow: UInt16 = 0x852
  static let powerStandbyWithWake: UInt16 = 0x853
  static let powerOff: UInt16 = 0x855
  static let powerLast: UInt16 = 0x855

  // The footstep types a step detector reports.
  static let stepTypeFirst: UInt16 = 0x990
  static let stepTypeLast: UInt16 = 0x992
}

/// Values of the Unit item the driver understands. A sensor whose field
/// names any other unit is not served: a number in an unknown unit is not
/// a measurement.
enum SensorUnit {
  static let unspecified: UInt32 = 0x00
  static let radian: UInt32 = 0x12
  static let degrees: UInt32 = 0x14
  // The names are the ones the HID Sensor Usages tables give the
  // encodings, which is what a hub's firmware was written against. Where
  // a name disagrees with what HID 1.11 section 6.2.2.7 makes of the same
  // nibbles (centimetres and grams, where the tables say metres and
  // pascals), the tables win.
  static let degreesPerSecond: UInt32 = 0x15
  static let percent: UInt32 = 0x17
  static let millisecond: UInt32 = 0x19
  static let standardGravity: UInt32 = 0x1a
  static let centimetre: UInt32 = 0x11
  static let second: UInt32 = 0x1001
  static let metrePerSecondSquared: UInt32 = 0xe011
  static let radianPerSecond: UInt32 = 0xf012
  static let pascal: UInt32 = 0xe1f1
  static let milligauss: UInt32 = 0xe101
  static let gauss: UInt32 = 0x00f0_e101
  static let lux: UInt32 = 0x0100_00e1
  static let kelvin: UInt32 = 0x0100_0100
  static let fahrenheit: UInt32 = 0x0300_0100
}
