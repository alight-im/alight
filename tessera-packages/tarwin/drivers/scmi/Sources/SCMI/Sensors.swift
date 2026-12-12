// The SCMI sensor protocol behind the platform-sensor family. The driver
// implements paginated discovery, scalar and multi-axis readings,
// update-interval and configuration commands, and trip-point programming.
// A sensor that advertises asynchronous reads is read through the delayed
// response of the platform-to-agent lane when that lane and its interrupt
// exist; otherwise the same reading shape is taken synchronously. Trip-point
// and continuous-update notifications use the same lane after their exact
// subscription commands.

import PlatformServices
import TarwinDeviceKit

extension SCMIPlatform {
  enum SensorWire {
    static let descriptionGet: UInt8 = 0x3
    static let tripPointNotify: UInt8 = 0x4
    static let tripPointConfig: UInt8 = 0x5
    static let readingGet: UInt8 = 0x6
    static let axisDescriptionGet: UInt8 = 0x7
    static let listUpdateIntervals: UInt8 = 0x8
    static let configurationGet: UInt8 = 0x9
    static let configurationSet: UInt8 = 0xa
    static let continuousUpdateNotify: UInt8 = 0xb
    static let nameGet: UInt8 = 0xc
    static let axisNameGet: UInt8 = 0xd
  }

  /// The signed five-bit power-of-ten scale used by sensor, axis,
  /// resolution, timestamp and update-interval fields.
  static func sensorSignedScale(_ bits: UInt32) -> Int {
    var value = Int(bits & 0x1f)
    if value & 0x10 != 0 { value -= 0x20 }
    return value
  }

  static func sensorEncodedScale(_ exponent: Int) throws(DriverError) -> UInt32 {
    guard (-16...15).contains(exponent) else {
      throw .invalidRequest("the sensor interval exponent does not fit the wire")
    }
    return UInt32(exponent < 0 ? exponent + 0x20 : exponent)
  }

  static func sensorSigned64(_ low: UInt32, _ high: UInt32) -> Int64 {
    Int64(bitPattern: UInt64(low) | UInt64(high) << 32)
  }

  private func sensorResource(_ sensor: Int) throws(DriverError) -> Family {
    guard let sensors else { throw .unsupported("the platform has no sensors") }
    guard sensor >= 0, sensor < sensors.count else {
      throw .invalidRequest("the platform has no such sensor")
    }
    return sensors
  }

  private struct SensorDraft: Sendable {
    var identifier: UInt32
    var attributesLow: UInt32
    var attributesHigh: UInt32
    var type: PlatformSensorMeasurementType
    var scale: Int
    var axisCount: Int
    var shortNameWords: [UInt32]
    var shortName: String
    var extendedName: Bool
    var extendedAttributes: Bool
    var powerMicrowatts: UInt32?
    var resolution: PlatformSensorResolution?
    var range: PlatformSensorValueRange?
  }

  private struct AxisDraft: Sendable {
    var identifier: UInt32
    var type: PlatformSensorMeasurementType
    var scale: Int
    var shortNameWords: [UInt32]
    var name: String
    var extendedName: Bool
    var resolution: PlatformSensorResolution?
    var range: PlatformSensorValueRange?
  }

  private static func sensorRange(_ words: ArraySlice<UInt32>, at offset: Int) -> PlatformSensorValueRange {
    PlatformSensorValueRange(
      minimum: sensorSigned64(words[offset], words[offset + 1]),
      maximum: sensorSigned64(words[offset + 2], words[offset + 3]))
  }

  /// Parses one variable-size sensor descriptor beginning at `offset` in a
  /// description answer. The answer's byte size is exact: extension words
  /// are present only when their attribute evidence says so, and scalar
  /// extended attributes are absent on a multi-axis sensor.
  private static func sensorDraft(
    from answer: [UInt32], at offset: Int, major: UInt16
  ) throws(DriverError) -> (draft: SensorDraft, consumed: Int) {
    guard answer.count - offset >= 7 else {
      throw .hardware(UInt32(answer.count), "the platform's sensor description is short")
    }
    let identifier = answer[offset]
    let low = answer[offset + 1]
    let high = answer[offset + 2]
    // Bits 8...14 and 30 are sensor-protocol version 3 evidence. A version
    // 2 platform using them is contradictory firmware evidence, not a
    // forward-compatible extension this driver may guess at.
    if major < 3, low & 0x4000_7f00 != 0 {
      throw .hardware(low, "a version 2 sensor uses version 3 attributes")
    }
    let hasAxes = major >= 3 && high & 1 << 8 != 0
    let axisCount = hasAxes ? Int(high >> 16 & 0x3f) : 0
    guard axisCount <= 63 else {
      throw .hardware(high, "the platform describes too many sensor axes")
    }
    let extendedAttributes = major >= 3 && low & 1 << 8 != 0
    var consumed = 7
    var power: UInt32?
    var resolution: PlatformSensorResolution?
    var range: PlatformSensorValueRange?
    if extendedAttributes {
      guard answer.count - offset >= consumed + 1 else {
        throw .hardware(low, "the platform's sensor power attributes are short")
      }
      power = answer[offset + consumed]
      consumed += 1
      if axisCount == 0 {
        guard answer.count - offset >= consumed + 5 else {
          throw .hardware(low, "the platform's scalar sensor attributes are short")
        }
        let packedResolution = answer[offset + consumed]
        resolution = PlatformSensorResolution(
          value: packedResolution & 0x07ff_ffff,
          exponent: sensorSignedScale(packedResolution >> 27))
        consumed += 1
        range = sensorRange(answer[...], at: offset + consumed)
        consumed += 4
      }
    }
    let nameWords = Array(answer[(offset + 3)..<(offset + 7)])
    return (
      SensorDraft(
        identifier: identifier, attributesLow: low, attributesHigh: high,
        type: PlatformSensorMeasurementType(rawValue: UInt8(truncatingIfNeeded: high)),
        scale: sensorSignedScale(high >> 11), axisCount: axisCount,
        shortNameWords: nameWords, shortName: scmiName(nameWords[...]),
        extendedName: low & 1 << 29 != 0, extendedAttributes: extendedAttributes,
        powerMicrowatts: power, resolution: resolution, range: range),
      consumed)
  }

  /// Parses one variable-size axis descriptor.
  private static func axisDraft(
    from answer: [UInt32], at offset: Int
  ) throws(DriverError) -> (draft: AxisDraft, consumed: Int) {
    guard answer.count - offset >= 7 else {
      throw .hardware(UInt32(answer.count), "the platform's axis description is short")
    }
    let identifier = answer[offset]
    let low = answer[offset + 1]
    let high = answer[offset + 2]
    var consumed = 7
    var resolution: PlatformSensorResolution?
    var range: PlatformSensorValueRange?
    if low & 1 << 8 != 0 {
      guard answer.count - offset >= consumed + 5 else {
        throw .hardware(low, "the platform's extended axis attributes are short")
      }
      let packedResolution = answer[offset + consumed]
      resolution = PlatformSensorResolution(
        value: packedResolution & 0x07ff_ffff, exponent: sensorSignedScale(packedResolution >> 27))
      consumed += 1
      range = sensorRange(answer[...], at: offset + consumed)
      consumed += 4
    }
    let nameWords = Array(answer[(offset + 3)..<(offset + 7)])
    return (
      AxisDraft(
        identifier: identifier,
        type: PlatformSensorMeasurementType(rawValue: UInt8(truncatingIfNeeded: high)),
        scale: sensorSignedScale(high >> 11), shortNameWords: nameWords,
        name: scmiName(nameWords[...]), extendedName: low & 1 << 9 != 0,
        resolution: resolution, range: range),
      consumed)
  }

  /// Reads one sensor's axis table. Association order is reading order, so
  /// the pagination validator is part of the semantic contract rather than
  /// a transport convenience.
  private mutating func sensorAxes(
    sensorID: UInt32, count axisCount: Int, major: UInt16
  ) throws(DriverError) -> [PlatformSensorAxisDescription] {
    var drafts: [AxisDraft] = []
    var expectedRemaining: Int?
    while drafts.count < axisCount {
      let answer = try channel.call(
        SCMIProtocolID.sensor, SensorWire.axisDescriptionGet,
        [sensorID, UInt32(drafts.count)], atLeast: 1, "a sensor's axes")
      let flags = answer[0]
      let returned = Int(flags & 0x3f)
      let remaining = Int(flags >> 26)
      if let expectedRemaining {
        guard returned > 0, remaining == expectedRemaining - returned else {
          throw .hardware(flags, "the platform's sensor axis descriptions do not add up")
        }
      }
      guard returned > 0 || remaining == 0 else {
        throw .hardware(flags, "the platform's sensor axis descriptions never end")
      }
      var offset = 1
      for _ in 0..<returned {
        let parsed = try Self.axisDraft(from: answer, at: offset)
        drafts.append(parsed.draft)
        offset += parsed.consumed
      }
      guard offset == answer.count else {
        throw .hardware(flags, "the platform's sensor axis description has trailing bytes")
      }
      if remaining == 0 { break }
      expectedRemaining = remaining
    }
    guard drafts.count == axisCount, Set(drafts.map(\.identifier)).count == drafts.count else {
      throw .hardware(UInt32(drafts.count), "the platform's sensor axis table is malformed")
    }

    // Extended axis names are optional even when advertised: firmware can
    // omit the command. The short names remain exact evidence in that case;
    // a malformed answer, by contrast, is not ignored.
    if major >= 3, drafts.contains(where: \.extendedName) {
      do throws(DriverError) {
        var skip = 0
        var expectedRemaining: Int?
        while true {
          let answer = try channel.call(
            SCMIProtocolID.sensor, SensorWire.axisNameGet,
            [sensorID, UInt32(skip)], atLeast: 1, "sensor axis names")
          let flags = answer[0]
          let returned = Int(flags & 0x3f)
          let remaining = Int(flags >> 26)
          if let expectedRemaining {
            guard returned > 0, remaining == expectedRemaining - returned else {
              throw .hardware(flags, "the platform's sensor axis names do not add up")
            }
          }
          guard answer.count == 1 + returned * 17 else {
            throw .hardware(flags, "the platform's sensor axis name answer is short")
          }
          for piece in 0..<returned {
            let base = 1 + piece * 17
            // Despite the field's wire name, version 3 names use the axis's
            // zero-based position and can report only the subset that
            // advertised extended names. The hardware identifier is not an
            // index and must never be compared here.
            let axisIndex = Int(answer[base])
            guard axisIndex < drafts.count, drafts[axisIndex].extendedName else {
              throw .hardware(answer[base], "the platform names another sensor axis")
            }
            let long = scmiName(answer[(base + 1)..<(base + 17)])
            if !long.isEmpty { drafts[axisIndex].name = long }
          }
          skip += returned
          if remaining == 0 { break }
          guard returned > 0 else {
            throw .hardware(flags, "the platform's sensor axis names never end")
          }
          expectedRemaining = remaining
        }
      } catch {
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
        if case .hardware = error { throw error }
      }
    }

    return drafts.map {
      PlatformSensorAxisDescription(
        identifier: $0.identifier, type: $0.type, scale: $0.scale, name: $0.name,
        resolution: $0.resolution, range: $0.range)
    }
  }

  private static func sensorInterval(_ wire: UInt32) -> PlatformSensorUpdateInterval {
    PlatformSensorUpdateInterval(
      seconds: wire >> 5 & 0xffff, exponent: sensorSignedScale(wire))
  }

  /// Reads the version 3 update-interval list. The command itself is
  /// optional; only positive evidence produces intervals, while malformed
  /// evidence remains terminal rather than being interpreted as an empty
  /// list.
  private mutating func sensorUpdateIntervals(
    sensorID: UInt32
  ) throws(DriverError) -> PlatformSensorUpdateIntervals? {
    var entries: [UInt32] = []
    var segmented = false
    var expectedRemaining: Int?
    do throws(DriverError) {
      while true {
        let answer = try channel.call(
          SCMIProtocolID.sensor, SensorWire.listUpdateIntervals,
          [sensorID, UInt32(entries.count)], atLeast: 1, "a sensor's update intervals")
        let flags = answer[0]
        let returned = Int(flags & 0xfff)
        let remaining = Int(flags >> 16)
        guard answer.count == 1 + returned else {
          throw .hardware(flags, "the platform's update-interval answer is short")
        }
        if entries.isEmpty { segmented = flags & 1 << 12 != 0 }
        if let expectedRemaining {
          guard returned > 0, remaining == expectedRemaining - returned else {
            throw .hardware(flags, "the platform's update intervals do not add up")
          }
        }
        entries.append(contentsOf: answer.dropFirst())
        if remaining == 0 { break }
        guard returned > 0 else {
          throw .hardware(flags, "the platform's update intervals never end")
        }
        expectedRemaining = remaining
      }
    } catch {
      if error == .deviceRemoved || error == .deviceNotResponding { throw error }
      if case .hardware = error { throw error }
      return nil
    }
    if segmented {
      guard entries.count == 3 else {
        throw .hardware(UInt32(entries.count), "the platform's segmented update intervals are malformed")
      }
      return .segmented(
        lowest: Self.sensorInterval(entries[0]), highest: Self.sensorInterval(entries[1]),
        step: Self.sensorInterval(entries[2]))
    }
    return .discrete(entries.map(Self.sensorInterval))
  }

  /// Enumerates immutable sensor descriptions once. Sensor identifiers are
  /// platform evidence and may be sparse; every operation retains the
  /// family's zero-based resource numbering and translates through this
  /// validated table immediately before the wire command.
  private mutating func ensureSensorDescriptions() throws(DriverError) {
    let family = try sensorResource(0)
    guard !sensorDescriptionsComplete else { return }
    var drafts: [SensorDraft] = []
    var expectedRemaining: Int?
    while drafts.count < family.count {
      let answer = try channel.call(
        SCMIProtocolID.sensor, SensorWire.descriptionGet, [UInt32(drafts.count)],
        atLeast: 1, "the platform's sensors")
      let flags = answer[0]
      let returned = Int(flags & 0xffff)
      let remaining = Int(flags >> 16)
      if let expectedRemaining {
        guard returned > 0, remaining == expectedRemaining - returned else {
          throw .hardware(flags, "the platform's sensor descriptions do not add up")
        }
      }
      guard returned > 0 || remaining == 0 else {
        throw .hardware(flags, "the platform's sensor descriptions never end")
      }
      var offset = 1
      for _ in 0..<returned {
        let parsed = try Self.sensorDraft(from: answer, at: offset, major: family.major)
        drafts.append(parsed.draft)
        offset += parsed.consumed
      }
      guard offset == answer.count else {
        throw .hardware(flags, "the platform's sensor description has trailing bytes")
      }
      if remaining == 0 { break }
      expectedRemaining = remaining
    }
    guard drafts.count == family.count, Set(drafts.map(\.identifier)).count == drafts.count else {
      throw .hardware(UInt32(drafts.count), "the platform's sensor inventory is malformed")
    }

    var descriptions: [PlatformSensorDescription] = []
    descriptions.reserveCapacity(drafts.count)
    for draft in drafts {
      let low = draft.attributesLow
      var sensorName = draft.shortName
      if draft.extendedName, family.major >= 3 {
        sensorName = try name(
          SCMIProtocolID.sensor, draft.identifier, short: draft.shortNameWords[...],
          extended: true, command: SensorWire.nameGet)
      }
      let axes =
        draft.axisCount == 0
        ? []
        : try sensorAxes(sensorID: draft.identifier, count: draft.axisCount, major: family.major)
      let intervals: PlatformSensorUpdateIntervals?
      if family.major >= 3 {
        intervals = try sensorUpdateIntervals(sensorID: draft.identifier)
      } else {
        // Version 2 carries exactly one interval in attributes-high: a
        // five-bit seconds base and a signed five-bit power-of-ten scale.
        // Convert it into the version 3 wire shape without inventing any
        // additional choice.
        let interval = PlatformSensorUpdateInterval(
          seconds: draft.attributesHigh >> 27,
          exponent: Self.sensorSignedScale(draft.attributesHigh >> 22))
        intervals = .discrete([interval])
      }
      descriptions.append(
        PlatformSensorDescription(
          identifier: draft.identifier, name: sensorName, type: draft.type, scale: draft.scale,
          tripPointCount: Int(low & 0xff),
          supportsAsynchronousReads: low & 1 << 31 != 0,
          supportsContinuousUpdateNotifications: family.major >= 3 && low & 1 << 30 != 0,
          timestampExponent: low & 1 << 9 != 0 ? Self.sensorSignedScale(low >> 10) : nil,
          axes: axes, updateIntervals: intervals,
          powerMicrowatts: draft.powerMicrowatts, resolution: draft.resolution,
          range: draft.range))
    }
    sensorDescriptions = Dictionary(
      uniqueKeysWithValues: descriptions.enumerated().map { ($0.offset, $0.element) })
    sensorDescriptionsComplete = true
  }

  /// The validated description of the family's zero-based sensor resource.
  private mutating func sensorDescription(_ sensor: Int) throws(DriverError)
    -> PlatformSensorDescription
  {
    _ = try sensorResource(sensor)
    try ensureSensorDescriptions()
    guard let description = sensorDescriptions[sensor] else {
      throw .hardware(UInt32(sensor), "the platform's sensor inventory is incomplete")
    }
    return description
  }

  mutating func describe(sensor: Int) throws(DriverError) -> PlatformSensorDescription {
    try sensorDescription(sensor)
  }

  private static func decodeSensorInterval(seconds: UInt32, exponentWire: UInt32)
    -> PlatformSensorUpdateInterval?
  {
    guard seconds != 0 || exponentWire != 0 else { return nil }
    return PlatformSensorUpdateInterval(
      seconds: seconds, exponent: sensorSignedScale(exponentWire))
  }

  private static func decodeSensorConfiguration(_ wire: UInt32) throws(DriverError)
    -> PlatformSensorConfiguration
  {
    // Bits 2...8 are reserved. The rest is a defined update seconds,
    // exponent, rounding, timestamp or enable field.
    guard wire & 0x1fc == 0 else {
      throw .hardware(wire, "the platform's sensor configuration has reserved bits set")
    }
    let roundingWire = wire >> 9 & 3
    guard roundingWire != 3, let rounding = PlatformSensorRounding(rawValue: roundingWire) else {
      throw .hardware(wire, "the platform's sensor rounding is malformed")
    }
    return PlatformSensorConfiguration(
      enabled: wire & 1 != 0, timestamped: wire & 2 != 0,
      updateInterval: decodeSensorInterval(seconds: wire >> 16, exponentWire: wire >> 11),
      rounding: rounding)
  }

  private static func encodeSensorConfiguration(_ configuration: PlatformSensorConfiguration)
    throws(DriverError) -> UInt32
  {
    var wire: UInt32 = (configuration.enabled ? 1 : 0) | (configuration.timestamped ? 2 : 0)
    wire |= configuration.rounding.rawValue << 9
    if let interval = configuration.updateInterval {
      guard interval.seconds <= 0xffff else {
        throw .invalidRequest("the sensor update interval does not fit the wire")
      }
      wire |= interval.seconds << 16
      wire |= try sensorEncodedScale(interval.exponent) << 11
    }
    return wire
  }

  mutating func sensorConfiguration(sensor: Int) throws(DriverError)
    -> PlatformSensorConfiguration
  {
    let description = try sensorDescription(sensor)
    guard let sensors, sensors.major >= 3 else {
      throw .unsupported("the platform's sensors have no configuration protocol")
    }
    let answer = try channel.call(
      SCMIProtocolID.sensor, SensorWire.configurationGet, [description.identifier],
      atLeast: 1, "a sensor's configuration")
    return try Self.decodeSensorConfiguration(answer[0])
  }

  mutating func setSensorConfiguration(
    sensor: Int, configuration: PlatformSensorConfiguration
  ) throws(DriverError) {
    let description = try sensorDescription(sensor)
    guard let sensors, sensors.major >= 3 else {
      throw .unsupported("the platform's sensors have no configuration protocol")
    }
    let wire = try Self.encodeSensorConfiguration(configuration)
    _ = try channel.call(
      SCMIProtocolID.sensor, SensorWire.configurationSet, [description.identifier, wire],
      "configuring a sensor")
  }

  /// Decodes the version-3 reading shape shared by synchronous reads,
  /// delayed responses and continuous-update notifications: each sample is
  /// value low/high followed by timestamp low/high.
  private static func decodeSensorReading(_ words: [UInt32], count: Int) throws(DriverError)
    -> PlatformSensorReading
  {
    guard words.count == count * 4 else {
      throw .hardware(UInt32(words.count), "the platform's sensor reading has the wrong shape")
    }
    var samples: [PlatformSensorSample] = []
    samples.reserveCapacity(count)
    for index in 0..<count {
      let base = index * 4
      let timestampWire = UInt64(words[base + 2]) | UInt64(words[base + 3]) << 32
      samples.append(
        PlatformSensorSample(
          value: Self.sensorSigned64(words[base], words[base + 1]),
          timestamp: timestampWire == 0 ? nil : timestampWire))
    }
    return PlatformSensorReading(samples: samples)
  }

  /// Performs one read. A sensor that advertises the asynchronous form
  /// uses it when this platform composition has an agent-directed event
  /// lane: the immediate answer is only acceptance, and the reading is the
  /// delayed response carrying the sensor identifier. Without that lane
  /// the same sensor is read synchronously; capability evidence never
  /// fabricates ownership of a delayed completion.
  mutating func read(sensor: Int) throws(DriverError) -> PlatformSensorReading {
    let description = try sensorDescription(sensor)
    guard let sensors else { throw .unsupported("the platform has no sensors") }
    let count = max(1, description.axes.count)
    var asynchronous = false
    var answer: [UInt32]
    // The delayed response's payload is status, sensor identifier and then
    // the reading. A lane too small for that legal shape is no reason to
    // ask for an answer it physically cannot carry; the synchronous form
    // remains the protocol's fallback.
    let delayedPayloadWords = 2 + (sensors.major < 3 ? 2 : count * 4)
    var notifications: [SCMIEventMessage] = []
    if description.supportsAsynchronousReads, var eventChannel = events,
      eventChannel.capacity >= delayedPayloadWords
    {
      var commandError: DriverError?
      do throws(DriverError) {
        answer = try channel.callWithDelayedResponse(
          SCMIProtocolID.sensor, SensorWire.readingGet, [description.identifier, 1],
          events: &eventChannel,
          notification: { notifications.append($0) },
          atLeast: 1, "a sensor reading")
      } catch {
        commandError = error
        answer = []
      }
      events = eventChannel
      // Notifications interleaved with the wait remain evidence even when
      // the command itself timed out or was refused. Parse them before
      // surfacing either failure so no subscribed platform event is lost.
      var notificationError: DriverError?
      for event in notifications {
        do throws(DriverError) {
          if try !acceptPlatformNotification(event) { channel.noteUnexpectedEvent() }
        } catch {
          if notificationError == nil { notificationError = error }
        }
      }
      if let notificationError { throw notificationError }
      if let commandError { throw commandError }
      asynchronous = true
    } else {
      answer = try channel.call(
        SCMIProtocolID.sensor, SensorWire.readingGet, [description.identifier, 0],
        atLeast: 2, "a sensor reading")
    }
    if asynchronous {
      let expected = sensors.major < 3 ? 3 : 1 + count * 4
      guard answer.count == expected, answer[0] == description.identifier else {
        throw .hardware(
          answer.first ?? UInt32(answer.count),
          "the platform's delayed sensor reading names the wrong sensor or shape")
      }
      answer.removeFirst()
    }
    if sensors.major < 3 {
      guard description.axes.isEmpty, answer.count == 2 else {
        throw .hardware(UInt32(answer.count), "the platform's scalar sensor reading is malformed")
      }
      return PlatformSensorReading(
        samples: [PlatformSensorSample(value: Self.sensorSigned64(answer[0], answer[1]))])
    }
    return try Self.decodeSensorReading(answer, count: count)
  }

  mutating func setSensorTripPoint(
    sensor: Int, point: UInt8, value: Int64, direction: PlatformSensorTripDirection
  ) throws(DriverError) {
    let description = try sensorDescription(sensor)
    guard point < description.tripPointCount else {
      throw .invalidRequest("the sensor has no such trip point")
    }
    let control = direction.rawValue | UInt32(point) << 4
    let bits = UInt64(bitPattern: value)
    _ = try channel.call(
      SCMIProtocolID.sensor, SensorWire.tripPointConfig,
      [description.identifier, control, UInt32(truncatingIfNeeded: bits), UInt32(bits >> 32)],
      "configuring a sensor trip point")
  }

  /// The zero-based resource behind a sensor wire identifier, or nil when
  /// the validated immutable inventory has no such identifier.
  private func sensorResource(identifier: UInt32) -> Int? {
    sensorDescriptions.first(where: { $0.value.identifier == identifier })?.key
  }

  private mutating func enqueueSensorEvent(_ event: PlatformSensorEvent) {
    guard pendingSensorEvents.count < SCMIPlatform.maximumPendingSensorEvents else {
      droppedSensorEvents += 1
      return
    }
    pendingSensorEvents.append(event)
  }

  /// Validates and queues one sensor notification. False means the message
  /// is not sensor notification evidence this agent subscribed to; the
  /// caller counts it as unexpected rather than turning unrelated traffic
  /// into terminal hardware evidence.
  mutating func acceptSensorNotification(_ event: SCMIEventMessage) throws(DriverError) -> Bool {
    guard event.type == SCMIEventMessage.notification, event.protocolID == SCMIProtocolID.sensor
    else { return false }
    guard event.message == 0 || event.message == 1 else { return false }
    guard event.values.count >= 2 else {
      throw .hardware(UInt32(event.values.count), "the platform's sensor notification is short")
    }
    let agent = event.values[0]
    guard let sensor = sensorResource(identifier: event.values[1]),
      let description = sensorDescriptions[sensor]
    else { return false }

    switch event.message {
    case 0:
      guard tripPointNotificationSensors.contains(sensor) else { return false }
      guard event.values.count == 3 else {
        throw .hardware(
          UInt32(event.values.count), "the platform's sensor trip notification is malformed")
      }
      let wire = event.values[2]
      // The notification descriptor carries the trip-point index in bits
      // 0...7 and the crossing state in bit 16. A set state is a positive
      // crossing; a clear state is a negative crossing.
      guard wire & ~(UInt32(0xff) | UInt32(1) << 16) == 0 else {
        throw .hardware(wire, "the platform's sensor trip notification has reserved bits set")
      }
      let point = UInt8(truncatingIfNeeded: wire)
      guard point < description.tripPointCount else {
        throw .hardware(wire, "the platform's sensor trip notification names no trip point")
      }
      enqueueSensorEvent(
        .tripPoint(
          sensor: sensor, agent: agent, point: point,
          crossing: wire & 1 << 16 != 0 ? .positive : .negative))
      return true

    case 1:
      guard continuousUpdateNotificationSensors.contains(sensor) else { return false }
      let count = max(1, description.axes.count)
      guard event.values.count == 2 + count * 4 else {
        throw .hardware(
          UInt32(event.values.count), "the platform's sensor update notification is malformed")
      }
      let reading = try Self.decodeSensorReading(Array(event.values.dropFirst(2)), count: count)
      enqueueSensorEvent(.continuousUpdate(sensor: sensor, agent: agent, reading: reading))
      return true

    default:
      return false
    }
  }

  mutating func setSensorTripPointNotifications(sensor: Int, enabled: Bool) throws(DriverError) {
    let description = try sensorDescription(sensor)
    guard let eventChannel = events, eventChannel.capacity >= 3 else {
      throw .unsupported("the platform interface has no event lane for a trip notification")
    }
    _ = try channel.call(
      SCMIProtocolID.sensor, SensorWire.tripPointNotify,
      [description.identifier, enabled ? 1 : 0], "subscribing to sensor trip notifications")
    if enabled {
      tripPointNotificationSensors.insert(sensor)
    } else {
      tripPointNotificationSensors.remove(sensor)
    }
  }

  mutating func setSensorContinuousUpdateNotifications(sensor: Int, enabled: Bool)
    throws(DriverError)
  {
    let description = try sensorDescription(sensor)
    guard let sensors, sensors.major >= 3, description.supportsContinuousUpdateNotifications else {
      throw .unsupported("the sensor has no continuous-update notifications")
    }
    let payloadWords = 2 + max(1, description.axes.count) * 4
    guard let eventChannel = events, eventChannel.capacity >= payloadWords else {
      throw .unsupported("the platform interface has no event lane for the sensor update")
    }
    _ = try channel.call(
      SCMIProtocolID.sensor, SensorWire.continuousUpdateNotify,
      [description.identifier, enabled ? 1 : 0], "subscribing to sensor update notifications")
    if enabled {
      continuousUpdateNotificationSensors.insert(sensor)
    } else {
      continuousUpdateNotificationSensors.remove(sensor)
    }
  }

  /// Removes all sensor events already copied out of the event lane. This
  /// is local driver state, not a platform command.
  mutating func takeSensorEvents() -> PlatformSensorEventDrain {
    let drain = PlatformSensorEventDrain(events: pendingSensorEvents, dropped: droppedSensorEvents)
    pendingSensorEvents.removeAll(keepingCapacity: false)
    droppedSensorEvents = 0
    return drain
  }

  /// Services the event lane after its interrupt. Exactly one message is
  /// consumed because the lane is owned until released; a following message
  /// raises a following interrupt after the platform writes it. The lane is
  /// shared by every subscribed protocol, not only sensors.
  mutating func serviceEvents() throws(DriverError) -> Bool {
    guard let eventChannel = events else {
      throw .unsupported("the platform interface has no agent-directed event lane")
    }
    guard let event = try eventChannel.takeEvent() else { return false }
    if try !acceptPlatformNotification(event) {
      channel.noteUnexpectedEvent()
    }
    return true
  }

}
