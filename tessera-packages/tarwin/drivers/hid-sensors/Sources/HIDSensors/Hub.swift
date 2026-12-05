import HIDInput
import TarwinDeviceKit
import TarwinIPC

// The bus-independent sensor hub driver. A bus binding (HID over I2C, USB)
// supplies a `HIDTransport`, exactly as it does for an input device; this
// type owns everything above it: finding the sensors in the report
// descriptor, reading what each declares, setting how each reports, and
// turning each input report into a sample for the sensor service.

/// Why a received report did not become a sample.
public enum SensorRefusal: Error, Equatable, Sendable {
  case malformed(HIDReportError)
  /// The report is not one of a sensor the driver serves.
  case unknownSensor
  /// The sensor service has not asked this sensor for samples.
  case disabled
  /// The sensor says it has nothing to give: not ready, no data, an error.
  case notReady
  /// A reading is the null state (outside its logical range).
  case noValue
  case dropped
  case ringFailed
}

public struct HIDSensorCounters: Equatable, Sendable {
  public var delivered: UInt64 = 0
  public var dropped: UInt64 = 0
  public var malformed: UInt64 = 0
  /// Reports of sensors that are off, unknown, not ready or without a value.
  public var ignored: UInt64 = 0
}

public struct HIDSensorHub<Transport: HIDTransport>: ~Copyable {
  public private(set) var transport: Transport
  public let descriptor: HIDReportDescriptor
  /// The descriptor exactly as the device sent it.
  public let descriptorBytes: [UInt8]
  public let layout: HIDSensorLayout
  public let sensors: [SensorInfo]
  public private(set) var suspended = false
  public private(set) var counters = HIDSensorCounters()

  private var writer: SensorSampleWriter
  private var requests: [SensorRequest]
  private var settings: [SensorSetting]
  private var clocks: [Clock]
  private let base: Int

  /// The device's clock against the system's, for a sensor that stamps its
  /// own samples.
  private struct Clock {
    /// System time minus device time, in nanoseconds.
    var offset: Int64?
    var last: UInt64 = 0
  }

  /// What a sensor's properties are set to.
  private struct Target {
    var enabled: Bool
    var intervalMicroseconds: UInt64 = 0
    var latencyNanoseconds: UInt64 = 0
    var reporting: UInt16
    /// The power states to ask for, the first the sensor offers.
    var power: [UInt16]

    static var off: Target {
      Target(
        enabled: false, reporting: SensorUsage.reportNoEvents,
        power: [SensorUsage.powerOff, SensorUsage.powerLow])
    }
  }

  /// Reads the report descriptor the way every HID binding has to: at the
  /// size the bus declared, refused when it is another size.
  public static func readDescriptor(_ transport: inout Transport) throws(DriverError) -> [UInt8] {
    let declared = transport.reportDescriptorLength
    guard declared > 0, declared <= HIDLimits.descriptorBytes else {
      throw .unsupported("report descriptor size is outside what the driver accepts")
    }
    let bytes = try transport.readReportDescriptor().get()
    guard bytes.count == declared else {
      throw .hardware(0, "device returned a report descriptor of a different size than declared")
    }
    return bytes
  }

  /// Brings the hub up from the bus.
  public init(
    transport: consuming Transport, writer: consuming SensorSampleWriter
  ) throws(DriverError) {
    var transport = transport
    let bytes = try Self.readDescriptor(&transport)
    try self.init(transport: transport, descriptorBytes: bytes, writer: writer)
  }

  /// Brings the hub up with a report descriptor the binding has already
  /// read (to find out that the device is a sensor hub). Fails closed: a
  /// descriptor that does not parse, or that holds no sensor the driver
  /// serves, publishes nothing. Every sensor is switched off until the
  /// sensor service asks it for samples.
  public init(
    transport: consuming Transport, descriptorBytes: [UInt8],
    writer: consuming SensorSampleWriter
  ) throws(DriverError) {
    var transport = transport
    let descriptor: HIDReportDescriptor
    do {
      descriptor = try HIDReportDescriptor(bytes: descriptorBytes)
    } catch {
      throw .unsupported("report descriptor is not valid HID")
    }
    let layout = HIDSensorLayout(descriptor)
    guard !layout.sensors.isEmpty else {
      throw .unsupported("device has no sensor the driver serves")
    }
    let base = descriptor.usesReportIDs ? 1 : 0
    var infos: [SensorInfo] = []
    for (index, sensor) in layout.sensors.enumerated() {
      var feature: [UInt8]?
      if let id = sensor.featureReportID {
        switch Self.readFeature(&transport, descriptor, id: id) {
        case .success(let bytes): feature = bytes
        case .failure(.deviceRemoved): throw .deviceRemoved
        case .failure: break  // Write-only on some hubs: the fields' own ranges stand.
        }
      }
      infos.append(Self.info(index, sensor, feature: feature, base: base))
      switch Self.apply(&transport, descriptor, sensor, .off) {
      case .failure(.deviceRemoved): throw .deviceRemoved
      default: break  // A sensor that cannot be switched off is still gated below.
      }
    }
    self.transport = transport
    self.descriptor = descriptor
    self.descriptorBytes = descriptorBytes
    self.layout = layout
    self.sensors = infos
    self.writer = writer
    self.base = base
    requests = .init(repeating: .off, count: infos.count)
    settings = .init(repeating: .off, count: infos.count)
    clocks = .init(repeating: Clock(), count: infos.count)
  }

  /// The properties the hub's node carries (DeviceKit.md Appendix A.3).
  public var nodeProperties: [(key: String, value: PropertyValue)] {
    let application = descriptor.applications.first ?? HIDUsage(rawValue: 0)
    return [
      ("hid.usagePage", .u64(UInt64(application.page))),
      ("hid.usage", .u64(UInt64(application.id))),
      ("hid.vendor", .u64(UInt64(transport.vendor))),
      ("hid.product", .u64(UInt64(transport.product))),
    ]
  }

  /// The transport, for the binding that owns the bus underneath (to tell
  /// it of a reset, to change how it reaches the device).
  public mutating func withTransport<R>(_ body: (inout Transport) -> R) -> R {
    body(&transport)
  }

  private static func readFeature(
    _ transport: inout Transport, _ descriptor: borrowing HIDReportDescriptor, id: UInt8
  ) -> Result<[UInt8], DriverError> {
    guard let shape = descriptor.shape(.feature, reportID: id) else {
      return .failure(.invalidRequest("report is not one the device declares"))
    }
    let length = shape.byteLength + (descriptor.usesReportIDs ? 1 : 0)
    switch transport.getReport(.feature, reportID: id, length: length) {
    case .failure(let error): return .failure(error)
    case .success(let bytes):
      guard bytes.count >= length, !descriptor.usesReportIDs || bytes[0] == id else {
        return .failure(.hardware(0, "device answered with a different report"))
      }
      return .success(Array(bytes.prefix(length)))
    }
  }

  private static func info(
    _ index: Int, _ sensor: HIDSensorLayout.Sensor, feature: [UInt8]?, base: Int
  ) -> SensorInfo {
    func read(_ slot: ScaledSlot?) -> Double? {
      guard let slot, let feature, let value = slot.slot.value(in: feature, base: base) else {
        return nil
      }
      return Double(value) * slot.scale + slot.offset
    }
    var minimum = 0.0
    var maximum = 1.0
    var resolution = 1.0
    if let first = sensor.channels.first {
      minimum = read(sensor.rangeMinimum) ?? Double(first.slot.minimum) * first.scale + first.offset
      maximum = read(sensor.rangeMaximum) ?? Double(first.slot.maximum) * first.scale + first.offset
      // A resolution is a width, not a value: no shift applies to it.
      resolution = read(sensor.resolution).map { $0 - (sensor.resolution?.offset ?? 0) }
        ?? first.scale
    }
    if sensor.binary { (minimum, maximum, resolution) = (0, 1, 1) }
    var shortest: UInt64 = 0
    var longest: UInt64 = 0
    if let interval = sensor.interval {
      longest = Self.whole(Double(interval.slot.maximum) * interval.scale)
      shortest = Self.whole(Double(max(interval.slot.minimum, 1)) * interval.scale)
      if let declared = read(sensor.minimumInterval) { shortest = max(shortest, Self.whole(declared)) }
      shortest = min(shortest, longest)
    }
    let latency = sensor.latency.map { Self.whole(Double($0.slot.maximum) * $0.scale * 1000) } ?? 0
    return SensorInfo(
      index: index, kind: sensor.kind, minimum: Float(minimum), maximum: Float(maximum),
      resolution: Float(resolution), minimumIntervalMicroseconds: shortest,
      maximumIntervalMicroseconds: longest, maximumReportLatencyNanoseconds: latency,
      wakeCapable: sensor.reporting?.offers(SensorUsage.reportAllEventsWake) ?? false,
      binary: sensor.binary)
  }

  /// A duration as a whole number, zero for what is not one.
  private static func whole(_ value: Double) -> UInt64 {
    value.isFinite && value >= 0 && value < 9e18 ? UInt64(value.rounded()) : 0
  }

  /// The number of counts that is nearest `amount`, inside the field's range.
  private static func counts(_ amount: Double, _ slot: ScaledSlot, atLeast floor: Int64) -> Int64 {
    let low = max(slot.slot.minimum, floor)
    let wanted = (amount - slot.offset) / slot.scale
    guard wanted.isFinite, wanted < Double(slot.slot.maximum) else { return slot.slot.maximum }
    return max(low, min(slot.slot.maximum, Int64(wanted.rounded())))
  }

  /// Sets a sensor's properties: its feature report is read, changed only
  /// in the fields the driver owns, and written back. Returns the report
  /// as the sensor holds it afterwards, nil for a sensor without one.
  private static func apply(
    _ transport: inout Transport, _ descriptor: borrowing HIDReportDescriptor,
    _ sensor: HIDSensorLayout.Sensor, _ target: Target
  ) -> Result<[UInt8]?, DriverError> {
    guard let id = sensor.featureReportID, let shape = descriptor.shape(.feature, reportID: id)
    else { return .success(nil) }
    let base = descriptor.usesReportIDs ? 1 : 0
    var report: [UInt8]
    switch readFeature(&transport, descriptor, id: id) {
    case .success(let current): report = current
    case .failure(.deviceRemoved): return .failure(.deviceRemoved)
    case .failure:
      report = [UInt8](repeating: 0, count: shape.byteLength + base)
      if base == 1 { report[0] = id }
    }
    if target.enabled {
      if let interval = sensor.interval {
        interval.slot.store(
          counts(Double(target.intervalMicroseconds), interval, atLeast: 1), in: &report,
          base: base)
      }
      // Every sample at the rate asked for, not only those that differ
      // from the last by some amount: thresholds are the service's.
      for slot in sensor.sensitivities {
        slot.store(max(slot.minimum, min(slot.maximum, 0)), in: &report, base: base)
      }
    }
    if let latency = sensor.latency {
      latency.slot.store(
        counts(Double(target.latencyNanoseconds) / 1000, latency, atLeast: 0), in: &report,
        base: base)
    }
    if let reporting = sensor.reporting {
      let encoded =
        reporting.encoding(of: target.reporting)
        ?? reporting.encoding(
          of: target.enabled ? SensorUsage.reportAllEvents : SensorUsage.reportNoEvents)
      if let encoded { reporting.slot.store(encoded, in: &report, base: base) }
    }
    if let power = sensor.power {
      for candidate in target.power {
        if let encoded = power.encoding(of: candidate) {
          power.slot.store(encoded, in: &report, base: base)
          break
        }
      }
    }
    if case .failure(let error) = transport.setReport(.feature, reportID: id, report) {
      return .failure(error)
    }
    switch readFeature(&transport, descriptor, id: id) {
    case .success(let held): return .success(held)
    case .failure(.deviceRemoved): return .failure(.deviceRemoved)
    case .failure: return .success(report)
    }
  }

  /// Puts `request` in force on one sensor and says what the sensor took.
  private mutating func enforce(_ index: Int, _ request: SensorRequest, asleep: Bool)
    -> Result<SensorSetting, DriverError>
  {
    let sensor = layout.sensors[index]
    let info = sensors[index]
    clocks[index] = Clock()
    let wake = request.wake && info.wakeCapable
    guard request.rateHz > 0, !asleep || wake else {
      settings[index] = asleep ? settings[index] : .off
      return Self.apply(&transport, descriptor, sensor, .off).map { _ in .off }
    }
    var interval = 1_000_000 / UInt64(request.rateHz)
    if info.maximumIntervalMicroseconds > 0 {
      interval = max(
        info.minimumIntervalMicroseconds, min(info.maximumIntervalMicroseconds, interval))
    }
    let latency = min(request.maxReportLatencyNanoseconds, info.maximumReportLatencyNanoseconds)
    let target = Target(
      enabled: true, intervalMicroseconds: interval, latencyNanoseconds: latency,
      reporting: wake ? SensorUsage.reportAllEventsWake : SensorUsage.reportAllEvents,
      power: asleep ? [SensorUsage.powerStandbyWithWake, SensorUsage.powerFull] : [SensorUsage.powerFull])
    switch Self.apply(&transport, descriptor, sensor, target) {
    case .failure(let error): return .failure(error)
    case .success(let held):
      func read(_ slot: ScaledSlot?, _ unit: Double) -> UInt64 {
        guard let slot, let held, let value = slot.slot.value(in: held, base: base) else {
          return 0
        }
        return Self.whole((Double(value) * slot.scale + slot.offset) * unit)
      }
      let setting = SensorSetting(
        enabled: true, intervalMicroseconds: read(sensor.interval, 1),
        reportLatencyNanoseconds: read(sensor.latency, 1000), wake: wake)
      settings[index] = setting
      return .success(setting)
    }
  }

  /// Sets how one sensor reports (DeviceKit.md 13.3 item 2: the sensor
  /// service configures rates and batching).
  public mutating func configure(sensor index: Int, _ request: SensorRequest)
    -> Result<SensorSetting, DriverError>
  {
    guard sensors.indices.contains(index) else {
      return .failure(.invalidRequest("the hub has no such sensor"))
    }
    guard !suspended else { return .failure(.invalidRequest("the hub is suspended")) }
    if request.rateHz > 0, request.wake, !sensors[index].wakeCapable {
      return .failure(.unsupported("the sensor cannot report while the system sleeps"))
    }
    let result = enforce(index, request, asleep: false)
    if case .success = result { requests[index] = request }
    return result
  }

  public func setting(sensor index: Int) -> Result<SensorSetting, DriverError> {
    guard sensors.indices.contains(index) else {
      return .failure(.invalidRequest("the hub has no such sensor"))
    }
    return .success(settings[index])
  }

  /// An input report arrived. It is checked against the descriptor and,
  /// when it is a sample of a sensor that was asked for samples, goes to
  /// the sensor service. True asks the caller to signal the service.
  public mutating func received(
    _ bytes: borrowing [UInt8], timestampNanoseconds: UInt64
  ) -> Result<Bool, SensorRefusal> {
    let id: UInt8
    switch descriptor.check(bytes, kind: .input) {
    case .failure(let error):
      counters.malformed += 1
      return .failure(.malformed(error))
    case .success(let found): id = found
    }
    guard let index = layout.sensor(forInputReport: id) else {
      counters.ignored += 1
      return .failure(.unknownSensor)
    }
    let setting = settings[index]
    guard setting.enabled, !suspended || setting.wake else {
      counters.ignored += 1
      return .failure(.disabled)
    }
    let sensor = layout.sensors[index]
    if let state = sensor.state, let selector = state.selector(in: bytes, base: base),
      selector != SensorUsage.stateReady, selector != SensorUsage.stateUndefined
    {
      counters.ignored += 1
      return .failure(.notReady)
    }
    var values = InlineArray<4, Float>(repeating: 0)
    if let motionState = sensor.motionState {
      // Significant motion is a trigger, not the continuing state the HID
      // flag carries: only a true report is a sample, and false reports of
      // motion subsiding stay inside the driver.
      guard let moving = motionState.value(in: bytes, base: base), moving != 0 else {
        counters.ignored += 1
        return .failure(.noValue)
      }
      values[0] = 1
    } else if let stepType = sensor.stepType {
      // A step detector's reading is the kind of footstep, not a count:
      // every type the device can name, including unknown, is one detected
      // step. The service's sample carries the detection itself.
      guard let selector = stepType.selector(in: bytes, base: base),
        selector >= SensorUsage.stepTypeFirst && selector <= SensorUsage.stepTypeLast
      else {
        counters.ignored += 1
        return .failure(.noValue)
      }
      values[0] = 1
    } else {
      for position in sensor.channels.indices {
        let channel = sensor.channels[position]
        guard let raw = channel.slot.value(in: bytes, base: base) else {
          counters.ignored += 1
          return .failure(.noValue)
        }
        values[position] = sensor.binary
          ? (raw != 0 ? 0 : 1) : Float(Double(raw) * channel.scale + channel.offset)
      }
    }
    var stamp = timestampNanoseconds
    if let slot = sensor.timestamp, let raw = slot.slot.raw(in: bytes, base: base) {
      stamp = observed(
        index, device: Double(UInt64(bitPattern: raw)) * slot.scale, system: timestampNanoseconds,
        latency: setting.reportLatencyNanoseconds)
    }
    switch writer.deliver(
      sensor: UInt8(index), kind: sensor.kind, values: values, timestampNanoseconds: stamp)
    {
    case .delivered(let notifyPeer):
      counters.delivered += 1
      return .success(notifyPeer)
    case .dropped:
      counters.dropped += 1
      return .failure(.dropped)
    case .failed: return .failure(.ringFailed)
    }
  }

  /// When a sample the sensor stamped itself was taken, on the system's
  /// clock. A sensor that batches reports samples long after it took them,
  /// several at once; its own stamps say how far apart they were. The
  /// device's clock is tied to the system's at a report that cannot be
  /// placed otherwise: the first, one that would lie in the future, or one
  /// older than the sensor may hold a sample.
  private mutating func observed(
    _ index: Int, device: Double, system: UInt64, latency: UInt64
  ) -> UInt64 {
    guard device.isFinite, device >= 0, device < 9e18, system < UInt64(Int64.max) else {
      return system
    }
    let device = Int64(device)
    let system = Int64(system)
    var estimate = system
    if let offset = clocks[index].offset {
      let (placed, overflow) = device.addingReportingOverflow(offset)
      let window = Int64(min(latency, 3_600_000_000_000)) + 1_000_000_000
      // A device clock that went back puts the sample before the system
      // clock's start: it is placed by its arrival, as any other that
      // cannot be placed.
      if !overflow, placed >= 0, placed <= system, system - placed <= window { estimate = placed }
    }
    if estimate == system { clocks[index].offset = system &- device }
    // Samples of one sensor never go back in time.
    let stamp = max(UInt64(estimate), min(clocks[index].last, UInt64(system)))
    clocks[index].last = stamp
    return stamp
  }

  /// Puts every sensor's request in force again: after the device lost its
  /// settings (a reset, or power removed during sleep).
  public mutating func restore() -> Result<Void, DriverError> {
    var first: DriverError?
    for index in sensors.indices {
      switch enforce(index, requests[index], asleep: suspended) {
      case .success: break
      case .failure(.deviceRemoved): return .failure(.deviceRemoved)
      case .failure(let error): first = first ?? error
      }
    }
    return first.map { .failure($0) } ?? .success(())
  }

  /// The system is going to sleep: sensors asked to wake it keep reporting,
  /// in the lowest power state that lets them; every other sensor is
  /// switched off (DeviceKit.md 13.3 item 3).
  public mutating func suspend() -> Result<Void, DriverError> {
    guard !suspended else { return .failure(.invalidRequest("the hub is already suspended")) }
    suspended = true
    return restore()
  }

  public mutating func resume() -> Result<Void, DriverError> {
    guard suspended else { return .failure(.invalidRequest("the hub is not suspended")) }
    suspended = false
    return restore()
  }

  /// Switches every sensor off: the driver is stopping. The requests are
  /// forgotten.
  public mutating func quiesce() -> Result<Void, DriverError> {
    var first: DriverError?
    for index in sensors.indices {
      requests[index] = .off
      settings[index] = .off
      switch Self.apply(&transport, descriptor, layout.sensors[index], .off) {
      case .success: break
      case .failure(.deviceRemoved): return .failure(.deviceRemoved)
      case .failure(let error): first = first ?? error
      }
    }
    return first.map { .failure($0) } ?? .success(())
  }
}
