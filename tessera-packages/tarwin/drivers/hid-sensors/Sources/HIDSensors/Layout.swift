import HIDInput

// Where each sensor of a hub is in the report descriptor. A hub is one HID
// device whose collections of the Sensors page are its sensors: each has an
// input report with its readings, and usually a feature report with its
// properties (how often it reports, whether it reports at all, its power
// state). Everything here is worked out once, at bring-up, so that reading
// a sample never walks the descriptor.

/// A run of bits in a report body.
struct ReportSlot: Equatable, Sendable {
  let bitOffset: Int
  let bitSize: Int
  let minimum: Int64
  let maximum: Int64

  init(_ field: HIDField, element: Int = 0) {
    bitOffset = field.bitOffset + element * field.bitSize
    bitSize = field.bitSize
    minimum = field.logicalMinimum
    maximum = field.logicalMaximum
  }

  /// The contents, sign-extended when the logical range is signed. Nil when
  /// the report is too short. `base` is the body's first byte.
  func raw(in bytes: borrowing [UInt8], base: Int) -> Int64? {
    guard bitSize > 0, bitSize <= 64, base + (bitOffset + bitSize + 7) / 8 <= bytes.count else {
      return nil
    }
    var value: UInt64 = 0
    var taken = 0
    var position = bitOffset
    while taken < bitSize {
      let shift = position % 8
      let take = min(8 - shift, bitSize - taken)
      let part = UInt64(bytes[base + position / 8] >> UInt8(shift)) & ((1 << UInt64(take)) - 1)
      value |= part << UInt64(taken)
      taken += take
      position += take
    }
    if minimum < 0, bitSize < 64, value >> UInt64(bitSize - 1) & 1 != 0 {
      value |= ~UInt64(0) << UInt64(bitSize)
    }
    return Int64(bitPattern: value)
  }

  /// The contents when they are a value: one outside the logical range is
  /// the HID null state.
  func value(in bytes: borrowing [UInt8], base: Int) -> Int64? {
    guard let raw = raw(in: bytes, base: base), raw >= minimum, raw <= maximum else { return nil }
    return raw
  }

  /// Writes `value`, which the caller has brought inside the logical range.
  func store(_ value: Int64, in bytes: inout [UInt8], base: Int) {
    guard bitSize > 0, bitSize <= 64, base + (bitOffset + bitSize + 7) / 8 <= bytes.count else {
      return
    }
    let pattern = UInt64(bitPattern: value)
    for bit in 0..<bitSize {
      let position = bitOffset + bit
      let mask = UInt8(1) << UInt8(position % 8)
      if pattern >> UInt64(bit) & 1 != 0 {
        bytes[base + position / 8] |= mask
      } else {
        bytes[base + position / 8] &= ~mask
      }
    }
  }
}

/// A number in a report and what one count of it is worth in the unit the
/// driver works in: the value is `scale` times the counts plus `offset`
/// (a temperature in kelvin or degrees Fahrenheit is a shifted one in
/// degrees Celsius; everything else has no shift).
struct ScaledSlot: Equatable, Sendable {
  let slot: ReportSlot
  let scale: Double
  var offset: Double = 0
}

/// An enumerated property: a named array whose value is the position of a
/// selector among the usages the field lists, or (older descriptors) a
/// plain number that is the selector's position in the usage tables.
struct SelectorSlot: Equatable, Sendable {
  let slot: ReportSlot
  /// The selectors' usage IDs in the order the field lists them; nil for
  /// the plain form.
  let listed: [UInt16]?
  /// The first selector of the enumeration in the usage tables.
  let first: UInt16

  func offers(_ selector: UInt16) -> Bool { encoding(of: selector) != nil }

  func encoding(of selector: UInt16) -> Int64? {
    let value: Int64
    if let listed {
      guard let index = listed.firstIndex(of: selector) else { return nil }
      value = slot.minimum + Int64(index)
    } else {
      value = Int64(selector) - Int64(first)
    }
    return value >= slot.minimum && value <= slot.maximum ? value : nil
  }

  func selector(in bytes: borrowing [UInt8], base: Int) -> UInt16? {
    guard let raw = slot.value(in: bytes, base: base) else { return nil }
    if let listed {
      let index = raw - slot.minimum
      return index < Int64(listed.count) ? listed[Int(index)] : nil
    }
    return raw >= 0 && raw <= 0xff ? first + UInt16(raw) : nil
  }
}

public struct HIDSensorLayout: Sendable {
  /// One sensor the driver serves.
  public struct Sensor: Sendable {
    public let kind: SensorKind
    /// The usage of the sensor's collection.
    public let type: HIDUsage
    public let inputReportID: UInt8
    /// Nil for a sensor with no properties: it reports as it pleases.
    public let featureReportID: UInt8?

    /// The readings, in the order of the sample's values.
    let channels: [ScaledSlot]
    /// A presence sensor that says only whether something is there.
    let binary: Bool
    let state: SelectorSlot?
    /// The device's own time stamp, in nanoseconds per count.
    let timestamp: ScaledSlot?
    /// The footstep type of a step detector: every valid type is one
    /// detected step, whether the device knows how the user was moving.
    let stepType: SelectorSlot?
    /// The motion flag of a significant-motion detector. Only its true
    /// reports are samples: the service's kind is the trigger, not the
    /// continuing presence or absence of motion.
    let motionState: ReportSlot?

    /// Times are in microseconds per count.
    let interval: ScaledSlot?
    let minimumInterval: ScaledSlot?
    let latency: ScaledSlot?
    let reporting: SelectorSlot?
    let power: SelectorSlot?
    /// The change a reading has to make before the sensor reports it.
    let sensitivities: [ReportSlot]
    let rangeMaximum: ScaledSlot?
    let rangeMinimum: ScaledSlot?
    let resolution: ScaledSlot?
  }

  /// A sensor collection the driver does not serve, and why.
  public struct Unserved: Equatable, Sendable {
    public let type: HIDUsage
    public let reason: String
  }

  public let sensors: [Sensor]
  public let unserved: [Unserved]
  /// Index into `sensors` by input report ID, -1 where there is none.
  private let byInputReport: [Int16]

  /// Sensors one hub may have: the sensor's index is eight bits of a ring
  /// record, and a descriptor is not allowed to grow the driver's state
  /// without bound.
  public static let sensorLimit = 64

  public func sensor(forInputReport id: UInt8) -> Int? {
    let index = byInputReport[Int(id)]
    return index < 0 ? nil : Int(index)
  }

  /// Whether `descriptor` describes a sensor hub: every application is of
  /// the Sensors page. A bus binding asks before it brings the device up as
  /// an input device.
  public static func describesSensors(_ descriptor: borrowing HIDReportDescriptor) -> Bool {
    let applications = descriptor.applications
    return !applications.isEmpty && applications.allSatisfy { $0.page == SensorUsage.page }
  }

  private struct Found {
    let collection: Int
    var input: [Int] = []
    var feature: [Int] = []
  }

  private struct Recipe {
    let kind: SensorKind
    /// Data usages, in sample order; a quaternion is one usage, four times.
    let data: [UInt16]
    let quantity: Quantity
    /// The reading is the footstep-type named array of a step detector,
    /// not a number.
    var stepEvent = false
    /// The reading is the boolean motion state of a motion detector, of
    /// which only true is the significant-motion trigger.
    var motionEvent = false
  }

  private enum Quantity {
    case acceleration, angularVelocity, magneticFlux, pressure, illuminance, distance
    case temperature, humidity, angle, count, heartRate, none

    /// What one unit of the field is in the unit samples are in: m/s²,
    /// rad/s, µT, hPa, lux, cm, °C, percent, radians, steps, beats a minute.
    /// Nil for a unit the driver does not know. Left unspecified, a field
    /// is in the unit the usage tables give the usage (g, degrees per
    /// second, milligauss, bar, lux, metres, degrees Celsius, percent,
    /// degrees, a count).
    ///
    /// The scale is of one count before the field's unit exponent; the
    /// offset is of the scaled value, so a temperature is exact at any
    /// exponent: degrees Celsius are counts times the exponent's power
    /// times five ninths minus thirty-two times five ninths, whatever the
    /// exponent.
    func factor(unit: UInt32) -> (scale: Double, offset: Double)? {
      switch (self, unit) {
      case (.acceleration, SensorUnit.unspecified), (.acceleration, SensorUnit.standardGravity):
        return (9.80665, 0)
      case (.acceleration, SensorUnit.metrePerSecondSquared): return (1, 0)
      case (.angularVelocity, SensorUnit.unspecified),
        (.angularVelocity, SensorUnit.degreesPerSecond):
        return (Double.pi / 180, 0)
      case (.angularVelocity, SensorUnit.radianPerSecond): return (1, 0)
      case (.magneticFlux, SensorUnit.unspecified), (.magneticFlux, SensorUnit.milligauss):
        return (0.1, 0)
      case (.magneticFlux, SensorUnit.gauss): return (100, 0)
      case (.pressure, SensorUnit.unspecified): return (1000, 0)
      case (.pressure, SensorUnit.pascal): return (0.01, 0)
      case (.illuminance, SensorUnit.unspecified), (.illuminance, SensorUnit.lux): return (1, 0)
      case (.distance, SensorUnit.unspecified): return (100, 0)
      case (.distance, SensorUnit.centimetre): return (1, 0)
      case (.temperature, SensorUnit.unspecified): return (1, 0)
      case (.temperature, SensorUnit.kelvin): return (1, -273.15)
      case (.temperature, SensorUnit.fahrenheit): return (5.0 / 9.0, -32.0 * 5.0 / 9.0)
      case (.humidity, SensorUnit.unspecified), (.humidity, SensorUnit.percent): return (1, 0)
      case (.angle, SensorUnit.unspecified), (.angle, SensorUnit.degrees):
        return (Double.pi / 180, 0)
      case (.angle, SensorUnit.radian): return (1, 0)
      case (.count, SensorUnit.unspecified): return (1, 0)
      case (.heartRate, SensorUnit.unspecified): return (1, 0)
      case (.none, _): return (1, 0)
      default: return nil
      }
    }
  }

  private static func recipe(type: UInt16, hasRange: Bool) -> Recipe? {
    switch type {
    case SensorUsage.accelerometer3D, SensorUsage.gravityVector:
      let x = SensorUsage.accelerationX
      return Recipe(
        kind: type == SensorUsage.gravityVector ? .gravity : .accelerometer,
        data: [x, x + 1, x + 2], quantity: .acceleration)
    case SensorUsage.gyrometer3D:
      let x = SensorUsage.angularVelocityX
      return Recipe(kind: .gyroscope, data: [x, x + 1, x + 2], quantity: .angularVelocity)
    case SensorUsage.compass3D:
      let x = SensorUsage.magneticFluxX
      return Recipe(kind: .magnetometer, data: [x, x + 1, x + 2], quantity: .magneticFlux)
    case SensorUsage.pressure:
      return Recipe(
        kind: .barometer, data: [SensorUsage.atmosphericPressure], quantity: .pressure)
    case SensorUsage.ambientLight:
      return Recipe(kind: .ambientLight, data: [SensorUsage.illuminance], quantity: .illuminance)
    case SensorUsage.presence, SensorUsage.proximity:
      return hasRange
        ? Recipe(kind: .proximity, data: [SensorUsage.humanProximityRange], quantity: .distance)
        : Recipe(kind: .proximity, data: [SensorUsage.humanPresence], quantity: .none)
    case SensorUsage.temperature:
      return Recipe(
        kind: .temperature, data: [SensorUsage.environmentalTemperature], quantity: .temperature)
    case SensorUsage.humidity:
      return Recipe(kind: .humidity, data: [SensorUsage.relativeHumidity], quantity: .humidity)
    case SensorUsage.deviceOrientation:
      return Recipe(kind: .rotationVector, data: [SensorUsage.quaternion], quantity: .none)
    case SensorUsage.linearAccelerometer:
      let x = SensorUsage.accelerationX
      return Recipe(kind: .linearAcceleration, data: [x, x + 1, x + 2], quantity: .acceleration)
    case SensorUsage.motionDetector:
      return Recipe(kind: .significant, data: [], quantity: .none, motionEvent: true)
    case SensorUsage.inclinometer3D, SensorUsage.inclinometer:
      let x = SensorUsage.tiltX
      return Recipe(kind: .orientation, data: [x, x + 1, x + 2], quantity: .angle)
    case SensorUsage.pedometer:
      return Recipe(kind: .stepCounter, data: [SensorUsage.stepCount], quantity: .count)
    case SensorUsage.stepDetection:
      return Recipe(kind: .stepDetector, data: [], quantity: .none, stepEvent: true)
    case SensorUsage.heartRateSensor:
      return Recipe(kind: .heartRate, data: [SensorUsage.heartRate], quantity: .heartRate)
    case SensorUsage.hingeAngleSensor:
      return Recipe(kind: .hinge, data: [SensorUsage.hingeAngle], quantity: .angle)
    default: return nil
    }
  }

  private static func power(_ exponent: Int8) -> Double {
    var value = 1.0
    for _ in 0..<abs(Int(exponent)) { value *= 10 }
    return exponent < 0 ? 1 / value : value
  }

  /// Elements of a field the driver looks through for a usage.
  private static let elementLimit = 64

  private static func element(of id: UInt16, in field: HIDField) -> Int? {
    for element in 0..<min(field.count, elementLimit) {
      if let usage = field.usage(ofElement: element), usage.page == SensorUsage.page,
        usage.id == id
      {
        return element
      }
    }
    return nil
  }

  /// Microseconds per count of a time property: milliseconds unless the
  /// field says seconds.
  private static func microseconds(_ field: HIDField) -> Double? {
    switch field.unit {
    case SensorUnit.unspecified, SensorUnit.millisecond: return 1000 * power(field.unitExponent)
    case SensorUnit.second: return 1_000_000 * power(field.unitExponent)
    default: return nil
    }
  }

  public init(_ descriptor: borrowing HIDReportDescriptor) {
    // The sensor a collection belongs to: the nearest collection, itself or
    // above it, that is a sensor type.
    var owner = [Int](repeating: -1, count: descriptor.collections.count)
    for (index, collection) in descriptor.collections.enumerated() {
      let isSensor =
        collection.usage.page == SensorUsage.page
        && SensorUsage.typeRange.contains(collection.usage.id)
        && (collection.kind == .application || collection.kind == .physical)
      if isSensor {
        owner[index] = index
      } else if let parent = collection.parent, parent < index {
        owner[index] = owner[parent]
      }
    }
    var found: [Found] = []
    var position: [Int: Int] = [:]
    for (index, field) in descriptor.fields.enumerated() {
      guard !field.flags.contains(.constant), owner[field.collection] >= 0 else { continue }
      let collection = owner[field.collection]
      let at: Int
      if let known = position[collection] {
        at = known
      } else {
        at = found.count
        position[collection] = at
        found.append(Found(collection: collection))
      }
      switch field.kind {
      case .input: found[at].input.append(index)
      case .feature: found[at].feature.append(index)
      case .output: break
      }
    }

    var sensors: [Sensor] = []
    var unserved: [Unserved] = []
    var byInputReport = [Int16](repeating: -1, count: 256)
    for entry in found {
      let type = descriptor.collections[entry.collection].usage
      switch Self.sensor(entry, type: type, descriptor) {
      case .failure(let reason): unserved.append(Unserved(type: type, reason: reason.text))
      case .success(let sensor):
        if byInputReport[Int(sensor.inputReportID)] >= 0 {
          unserved.append(Unserved(type: type, reason: "shares an input report with another"))
        } else if sensors.count == Self.sensorLimit {
          unserved.append(Unserved(type: type, reason: "more sensors than one hub may have"))
        } else {
          byInputReport[Int(sensor.inputReportID)] = Int16(sensors.count)
          sensors.append(sensor)
        }
      }
    }
    self.sensors = sensors
    self.unserved = unserved
    self.byInputReport = byInputReport
  }

  private struct Reason: Error {
    let text: String
  }

  private static func sensor(
    _ entry: Found, type: HIDUsage, _ descriptor: borrowing HIDReportDescriptor
  ) -> Result<Sensor, Reason> {
    let input = entry.input.map { descriptor.fields[$0] }
    let hasRange = input.contains {
      !$0.isArray && element(of: SensorUsage.humanProximityRange, in: $0) != nil
    }
    guard let recipe = recipe(type: type.id, hasRange: hasRange) else {
      return .failure(Reason(text: "not a kind of sensor the sensor service has"))
    }

    // The readings, which all have to be in one input report. A step
    // detector has no numeric reading: its one reading is the named array
    // that says what kind of footstep was detected.
    var channels: [ScaledSlot] = []
    var stepType: SelectorSlot?
    var motionState: ReportSlot?
    var report: UInt8?
    func channel(_ field: HIDField, _ element: Int) -> Result<Void, Reason> {
      guard field.bitSize <= 64 else { return .failure(Reason(text: "a reading is too wide")) }
      guard report == nil || report == field.reportID else {
        return .failure(Reason(text: "readings are spread over several reports"))
      }
      guard let factor = recipe.quantity.factor(unit: field.unit) else {
        return .failure(Reason(text: "a reading is in a unit the driver does not know"))
      }
      report = field.reportID
      channels.append(
        ScaledSlot(
          slot: ReportSlot(field, element: element), scale: factor.scale * power(field.unitExponent),
          offset: factor.offset))
      return .success(())
    }
    if recipe.motionEvent {
      for field in input where !field.isArray && field.bitSize <= 64 {
        guard let element = element(of: SensorUsage.motionState, in: field) else { continue }
        guard motionState == nil else {
          return .failure(Reason(text: "a reading the kind needs is ambiguous"))
        }
        motionState = ReportSlot(field, element: element)
        report = field.reportID
      }
      guard motionState != nil else {
        return .failure(Reason(text: "a reading the kind needs is missing"))
      }
    } else if recipe.stepEvent {
      for field in input where field.isArray && field.count == 1 && field.bitSize <= 64 {
        let collection = descriptor.collections[field.collection].usage
        guard collection.page == SensorUsage.page, collection.id == SensorUsage.stepType else {
          continue
        }
        var listed: [UInt16] = []
        for index in 0..<min(field.usages.count, elementLimit) {
          guard let usage = field.usages[index] else { break }
          listed.append(usage.page == SensorUsage.page ? usage.id : 0)
        }
        guard listed.contains(where: {
          $0 >= SensorUsage.stepTypeFirst && $0 <= SensorUsage.stepTypeLast
        }) else { continue }
        guard stepType == nil else {
          return .failure(Reason(text: "a reading the kind needs is ambiguous"))
        }
        stepType = SelectorSlot(
          slot: ReportSlot(field), listed: listed, first: SensorUsage.stepTypeFirst)
        report = field.reportID
      }
      guard stepType != nil else {
        return .failure(Reason(text: "a reading the kind needs is missing"))
      }
    } else {
      for wanted in recipe.data {
        guard
          let field = input.first(where: { !$0.isArray && element(of: wanted, in: $0) != nil }),
          let first = element(of: wanted, in: field)
        else { return .failure(Reason(text: "a reading the kind needs is missing")) }
        let count = recipe.kind.format == .quaternionF32 ? 4 : 1
        guard first + count <= field.count else {
          return .failure(Reason(text: "a reading the kind needs is missing"))
        }
        for element in first..<first + count {
          if case .failure(let reason) = channel(field, element) { return .failure(reason) }
        }
      }
    }
    guard let inputReportID = report else {
      return .failure(Reason(text: "a reading the kind needs is missing"))
    }

    func selector(
      _ fields: [HIDField], property: UInt16, first: UInt16, last: UInt16, report: UInt8
    ) -> SelectorSlot? {
      for field in fields where field.reportID == report && field.bitSize <= 64 {
        if field.isArray {
          var listed: [UInt16] = []
          for index in 0..<min(field.usages.count, elementLimit) {
            guard let usage = field.usages[index] else { break }
            listed.append(usage.page == SensorUsage.page ? usage.id : 0)
          }
          if listed.contains(where: { $0 >= first && $0 <= last }) {
            return SelectorSlot(slot: ReportSlot(field), listed: listed, first: first)
          }
        } else if let element = element(of: property, in: field) {
          return SelectorSlot(slot: ReportSlot(field, element: element), listed: nil, first: first)
        }
      }
      return nil
    }
    func time(_ fields: [HIDField], _ usage: UInt16, report: UInt8) -> ScaledSlot? {
      for field in fields where field.reportID == report && !field.isArray && field.bitSize <= 64 {
        if let element = element(of: usage, in: field), let unit = microseconds(field) {
          return ScaledSlot(slot: ReportSlot(field, element: element), scale: unit)
        }
      }
      return nil
    }
    /// A property of the readings: named for the data field with a
    /// modifier, or by the property's own usage.
    func bound(_ fields: [HIDField], modifier: UInt16, property: UInt16, report: UInt8)
      -> ScaledSlot?
    {
      for field in fields where field.reportID == report && !field.isArray && field.bitSize <= 64 {
        for element in 0..<min(field.count, elementLimit) {
          guard let usage = field.usage(ofElement: element), usage.page == SensorUsage.page
          else { continue }
          let named =
            usage.id == property
            || (usage.id & SensorUsage.modifierMask == modifier
              && SensorUsage.dataRange.contains(usage.id & ~SensorUsage.modifierMask))
          guard named, let factor = recipe.quantity.factor(unit: field.unit) else { continue }
          return ScaledSlot(
            slot: ReportSlot(field, element: element),
            scale: factor.scale * power(field.unitExponent), offset: factor.offset)
        }
      }
      return nil
    }

    let state = selector(
      input, property: SensorUsage.state, first: SensorUsage.stateFirst,
      last: SensorUsage.stateLast, report: inputReportID)
    var timestamp: ScaledSlot?
    for field in input where field.reportID == inputReportID && !field.isArray {
      guard field.bitSize <= 64, let element = element(of: SensorUsage.timestamp, in: field)
      else { continue }
      // Seconds unless the field says milliseconds.
      let unit: Double? =
        switch field.unit {
        case SensorUnit.unspecified, SensorUnit.second: 1e9
        case SensorUnit.millisecond: 1e6
        default: nil
        }
      if let unit {
        timestamp = ScaledSlot(
          slot: ReportSlot(field, element: element), scale: unit * power(field.unitExponent))
      }
      break
    }

    let feature = entry.feature.map { descriptor.fields[$0] }
    guard let featureReportID = feature.first?.reportID else {
      return .success(
        Sensor(
          kind: recipe.kind, type: type, inputReportID: inputReportID, featureReportID: nil,
          channels: channels, binary: recipe.quantity == .none && recipe.kind == .proximity,
          state: state, timestamp: timestamp, stepType: stepType, motionState: motionState,
          interval: nil, minimumInterval: nil, latency: nil,
          reporting: nil, power: nil, sensitivities: [], rangeMaximum: nil, rangeMinimum: nil,
          resolution: nil))
    }
    var sensitivities: [ReportSlot] = []
    for field in feature
    where field.reportID == featureReportID && !field.isArray && field.bitSize <= 64 {
      for element in 0..<min(field.count, elementLimit) {
        guard let usage = field.usage(ofElement: element), usage.page == SensorUsage.page
        else { continue }
        if usage.id == SensorUsage.changeSensitivityAbsolute
          || (usage.id & SensorUsage.modifierMask == SensorUsage.changeSensitivityModifier
            && SensorUsage.dataRange.contains(usage.id & ~SensorUsage.modifierMask))
        {
          sensitivities.append(ReportSlot(field, element: element))
        }
      }
    }
    return .success(
      Sensor(
        kind: recipe.kind, type: type, inputReportID: inputReportID,
        featureReportID: featureReportID, channels: channels,
        binary: recipe.quantity == .none && recipe.kind == .proximity, state: state,
        timestamp: timestamp, stepType: stepType, motionState: motionState,
        interval: time(feature, SensorUsage.reportInterval, report: featureReportID),
        minimumInterval: time(
          feature, SensorUsage.minimumReportInterval, report: featureReportID),
        latency: time(feature, SensorUsage.reportLatency, report: featureReportID),
        reporting: selector(
          feature, property: SensorUsage.reportingState, first: SensorUsage.reportingFirst,
          last: SensorUsage.reportingLast, report: featureReportID),
        power: selector(
          feature, property: SensorUsage.powerState, first: SensorUsage.powerFirst,
          last: SensorUsage.powerLast, report: featureReportID),
        sensitivities: sensitivities,
        rangeMaximum: bound(
          feature, modifier: SensorUsage.maximumModifier, property: SensorUsage.rangeMaximum,
          report: featureReportID),
        rangeMinimum: bound(
          feature, modifier: SensorUsage.minimumModifier, property: SensorUsage.rangeMinimum,
          report: featureReportID),
        resolution: bound(
          feature, modifier: SensorUsage.resolutionModifier, property: SensorUsage.resolution,
          report: featureReportID)))
  }
}
