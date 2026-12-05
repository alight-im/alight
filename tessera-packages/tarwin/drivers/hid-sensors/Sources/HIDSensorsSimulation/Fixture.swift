// A HID sensor hub as its report descriptor and reports, for the simulation
// tests of this package and of the bus bindings that carry a hub
// (DeviceKit.md section 20.3). Written from the HID Sensor Usages tables'
// example layout; no real hub's descriptor is here.

/// Writes report descriptors item by item (HID 1.11 section 6.2.2).
public struct HIDDescriptorWriter {
  public init() {}
  public var bytes: [UInt8] = []

  private mutating func item(_ tag: UInt8, _ value: Int64, unsigned: Bool) {
    let size: Int
    if unsigned {
      size = value <= 0xff ? 1 : value <= 0xffff ? 2 : 4
    } else {
      size = (-128...127).contains(value) ? 1 : (-32768...32767).contains(value) ? 2 : 4
    }
    bytes.append(tag | (size == 4 ? 3 : UInt8(size)))
    for index in 0..<size { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * Int64(index)))) }
  }

  public mutating func usagePage(_ page: Int64) { item(0x04, page, unsigned: true) }
  public mutating func usage(_ id: Int64) { item(0x08, id, unsigned: true) }
  public mutating func range(_ minimum: Int64, _ maximum: Int64) {
    item(0x14, minimum, unsigned: false)
    item(0x24, maximum, unsigned: minimum >= 0 && maximum > 0x7fff)
  }
  public mutating func size(_ bits: Int64, count: Int64 = 1) {
    item(0x74, bits, unsigned: true)
    item(0x94, count, unsigned: true)
  }
  public mutating func reportID(_ id: Int64) { item(0x84, id, unsigned: true) }
  public mutating func unit(_ unit: Int64, exponent: Int64 = 0) {
    item(0x64, unit, unsigned: true)
    bytes += [0x55, UInt8(truncatingIfNeeded: exponent) & 0x0f]
  }
  public mutating func input(_ flags: Int64 = 0x02) { item(0x80, flags, unsigned: true) }
  public mutating func feature(_ flags: Int64 = 0x02) { item(0xb0, flags, unsigned: true) }
  public mutating func collection(_ kind: Int64) { item(0xa0, kind, unsigned: true) }
  public mutating func end() { bytes.append(0xc0) }

  /// An enumerated property the way the usage tables' examples write it: a
  /// one-byte array inside a logical collection that lists the selectors.
  public mutating func selectors(_ property: Int64, _ listed: [Int64], input isInput: Bool = false) {
    usage(property)
    range(0, Int64(listed.count - 1))
    size(8)
    unit(0)
    collection(0x02)
    for selector in listed { usage(selector) }
    if isInput { input(0x00) } else { feature(0x00) }
    end()
  }
}

public enum SensorHubFixture {
  public static let accelerometerReport: UInt8 = 1
  public static let lightReport: UInt8 = 2
  public static let orientationReport: UInt8 = 3

  /// A hub with three sensors.
  ///
  /// The accelerometer (report 1) has the full set of properties, written
  /// as named arrays. Feature body: reporting state, power state, report
  /// interval (32 bits, ms), minimum report interval (16, ms), report
  /// latency (32, ms), change sensitivity (16), range maximum and minimum
  /// (16, signed), resolution (16); readings in hundredths of a g. Input
  /// body: sensor state, X, Y, Z (16, signed), time stamp (32, ms).
  ///
  /// The light sensor (report 2) writes its reporting state the old way,
  /// as a plain number, and has no power state. Feature body: reporting
  /// state, report interval (16, ms). Input body: illuminance (16, tenths
  /// of a lux).
  ///
  /// The orientation sensor (report 3) has no properties. Input body: a
  /// quaternion, four signed 16-bit values in ten-thousandths.
  ///
  /// With `wake` the accelerometer also offers the reporting state in
  /// which it reports while the system sleeps, waking it.
  public static func hub(
    accelerationUnit: Int64 = 0x1a, lastType: Int64 = 0x8a, wake: Bool = false
  ) -> [UInt8] {
    var d = HIDDescriptorWriter()
    d.usagePage(0x20)
    d.usage(0x01)
    d.collection(0x01)

    d.reportID(Int64(accelerometerReport))
    d.usage(0x73)
    d.collection(0x00)
    d.selectors(0x316, wake ? [0x840, 0x841, 0x844] : [0x840, 0x841])
    d.selectors(0x319, [0x850, 0x851, 0x852, 0x853, 0x854, 0x855])
    d.usage(0x30e)
    d.range(0, 0x7fff_ffff)
    d.size(32)
    d.unit(0x19)
    d.feature()
    d.usage(0x304)
    d.range(0, 0xffff)
    d.size(16)
    d.feature()
    d.usage(0x31b)
    d.range(0, 0x7fff_ffff)
    d.size(32)
    d.feature()
    d.usage(0x1452)
    d.range(0, 0xffff)
    d.size(16)
    d.unit(accelerationUnit, exponent: -2)
    d.feature()
    d.usage(0x2452)
    d.range(-32767, 32767)
    d.feature()
    d.usage(0x3452)
    d.feature()
    d.usage(0x5452)
    d.range(0, 0xffff)
    d.feature()
    d.selectors(0x201, [0x800, 0x801, 0x802, 0x803, 0x804, 0x805, 0x806], input: true)
    d.usage(0x453)
    d.usage(0x454)
    d.usage(0x455)
    d.range(-32767, 32767)
    d.size(16, count: 3)
    d.unit(accelerationUnit, exponent: -2)
    d.input()
    d.usage(0x529)
    d.range(0, 0xffff_ffff)
    d.size(32)
    d.unit(0x19)
    d.input()
    d.end()

    d.reportID(Int64(lightReport))
    d.usage(0x41)
    d.collection(0x00)
    d.usage(0x316)
    d.range(0, 5)
    d.size(8)
    d.unit(0)
    d.feature()
    d.usage(0x30e)
    d.range(0, 0xffff)
    d.size(16)
    d.feature()
    d.usage(0x4d1)
    d.range(0, 0xffff)
    d.size(16)
    d.unit(0x0100_00e1, exponent: -1)
    d.input()
    d.end()

    d.reportID(Int64(orientationReport))
    d.usage(lastType)
    d.collection(0x00)
    d.usage(0x483)
    d.range(-10000, 10000)
    d.size(16, count: 4)
    d.unit(0, exponent: -4)
    d.input()
    d.end()

    d.end()
    return d.bytes
  }

  public static let linearReport: UInt8 = 4
  public static let pedometerReport: UInt8 = 5
  public static let hingeReport: UInt8 = 6
  public static let temperatureReport: UInt8 = 7
  public static let stepDetectionReport: UInt8 = 8
  public static let heartRateReport: UInt8 = 9

  /// A hub of the sensors of a foldable handheld: a linear accelerometer
  /// (report 4: X, Y, Z in hundredths of a g, as the accelerometer of
  /// `hub` writes them), a pedometer (report 5: a 32-bit step count), a
  /// hinge (report 6: the angle in tenths of a degree), a temperature
  /// sensor (report 7: hundredths of `temperatureUnit`, kelvin unless the
  /// test asks otherwise), a step detector (report 8: one footstep type)
  /// and a heart-rate sensor (report 9: beats a minute). None has a
  /// feature report.
  public static func wearable(
    temperatureUnit: Int64 = 0x0100_0100, heartRateUnit: Int64 = 0
  ) -> [UInt8] {
    var d = HIDDescriptorWriter()
    d.usagePage(0x20)
    d.usage(0x01)
    d.collection(0x01)

    d.reportID(Int64(linearReport))
    d.usage(0x7c)
    d.collection(0x00)
    d.usage(0x453)
    d.usage(0x454)
    d.usage(0x455)
    d.range(-32767, 32767)
    d.size(16, count: 3)
    d.unit(0x1a, exponent: -2)
    d.input()
    d.end()

    d.reportID(Int64(pedometerReport))
    d.usage(0xb4)
    d.collection(0x00)
    d.usage(0x594)
    d.range(0, 0x7fff_ffff)
    d.size(32)
    d.unit(0)
    d.input()
    d.end()

    d.reportID(Int64(hingeReport))
    d.usage(0xe4)
    d.collection(0x00)
    d.usage(0x5e1)
    d.range(0, 3600)
    d.size(16)
    d.unit(0x14, exponent: -1)
    d.input()
    d.end()

    d.reportID(Int64(temperatureReport))
    d.usage(0x33)
    d.collection(0x00)
    d.usage(0x434)
    d.range(-32767, 32767)
    d.size(16)
    d.unit(temperatureUnit, exponent: -2)
    d.input()
    d.end()

    d.reportID(Int64(stepDetectionReport))
    d.usage(0xb5)
    d.collection(0x00)
    d.selectors(0x597, [0x990, 0x991, 0x992], input: true)
    d.end()

    d.reportID(Int64(heartRateReport))
    d.usage(0x16)
    d.collection(0x00)
    d.usage(0x4b8)
    d.range(0, 0xffff)
    d.size(16)
    d.unit(heartRateUnit)
    d.input()
    d.end()

    d.end()
    return d.bytes
  }

  public static let inclinometerReport: UInt8 = 10
  public static let motionReport: UInt8 = 11

  /// A three-axis inclinometer and a motion detector. The inclinometer
  /// (report 10) carries tilt about X, Y and Z in tenths of a degree, as
  /// HID Sensor Usages writes it; the motion detector (report 11) carries
  /// the one-bit motion state of usage 0x451. Neither has properties.
  public static func motionOrientation() -> [UInt8] {
    var d = HIDDescriptorWriter()
    d.usagePage(0x20)
    d.usage(0x01)
    d.collection(0x01)

    d.reportID(Int64(inclinometerReport))
    d.usage(0x86)
    d.collection(0x00)
    d.usage(0x47f)
    d.usage(0x480)
    d.usage(0x481)
    d.range(-1800, 1800)
    d.size(16, count: 3)
    d.unit(0x14, exponent: -1)
    d.input()
    d.end()

    d.reportID(Int64(motionReport))
    d.usage(0x77)
    d.collection(0x00)
    d.usage(0x451)
    d.range(0, 1)
    d.size(1)
    d.unit(0)
    d.input()
    d.size(7)
    d.input(0x01)
    d.end()

    d.end()
    return d.bytes
  }

  /// An inclinometer input report, in tenths of a degree.
  public static func tilt(_ x: Int, _ y: Int, _ z: Int) -> [UInt8] {
    [inclinometerReport] + little(x, bytes: 2) + little(y, bytes: 2) + little(z, bytes: 2)
  }

  /// A motion-detector input report.
  public static func motion(_ moving: Bool) -> [UInt8] { [motionReport, moving ? 1 : 0] }

  public static func little(_ value: Int, bytes count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
  }

  /// An accelerometer input report: the readings in hundredths of a g.
  public static func acceleration(
    _ x: Int, _ y: Int, _ z: Int, state: UInt8 = 1, milliseconds: Int = 0
  ) -> [UInt8] {
    [accelerometerReport, state] + little(x, bytes: 2) + little(y, bytes: 2) + little(z, bytes: 2)
      + little(milliseconds, bytes: 4)
  }

  public static func illuminance(_ tenths: Int) -> [UInt8] { [lightReport] + little(tenths, bytes: 2) }

  /// The feature reports as the firmware leaves them, by report ID. The
  /// accelerometer: reporting, at full power, every 50 ms; shortest
  /// interval 4 ms, no batching, a change of 0.25 g before a report, a
  /// range of ±16 g, a resolution of one count. The light sensor:
  /// reporting, every second.
  public static var featureDefaults: [UInt8: [UInt8]] {
    [
      accelerometerReport:
        [accelerometerReport, 1, 1] + little(50, bytes: 4) + little(4, bytes: 2)
        + little(0, bytes: 4) + little(25, bytes: 2) + little(1600, bytes: 2)
        + little(-1600, bytes: 2) + little(1, bytes: 2),
      lightReport: [lightReport, 1] + little(1000, bytes: 2),
    ]
  }

  /// A feature report as the hub holds it after `bytes` was written to
  /// it: like a real sensor, the accelerometer takes a report interval
  /// only in steps of `intervalStep` milliseconds, and batches for two
  /// seconds at most.
  public static func held(reportID: UInt8, _ bytes: [UInt8], intervalStep: Int = 4) -> [UInt8] {
    var taken = bytes
    if reportID == accelerometerReport, bytes.count >= 13 {
      var interval = 0
      for index in 0..<4 { interval |= Int(bytes[3 + index]) << (8 * index) }
      interval = max(4, (interval + intervalStep - 1) / intervalStep * intervalStep)
      taken.replaceSubrange(3..<7, with: little(interval, bytes: 4))
      var latency = 0
      for index in 0..<4 { latency |= Int(bytes[9 + index]) << (8 * index) }
      taken.replaceSubrange(9..<13, with: little(min(latency, 2000), bytes: 4))
    }
    return taken
  }
}
