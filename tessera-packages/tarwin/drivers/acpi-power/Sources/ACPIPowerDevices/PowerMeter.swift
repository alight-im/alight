// ACPI power meters (`ACPI000D`): measured power is firmware evidence, not
// a battery percentage or a power-policy decision. The driver validates the
// static capability package before offering the device and keeps runtime
// measurement, averaging, trip-point and hardware-limit DWORDs exact.

import Synchronization
import TarwinDeviceKit

/// Whether a power meter measures input or output power.
public enum PowerMeterMeasurementType: UInt32, Equatable, Sendable {
  case input = 0
  case output = 1
}

/// The validated contents of revisionless `_PMC`. Numeric fields are the
/// exact DWORDs firmware returned; `UInt32.max` remains ACPI's unavailable
/// marker where the specification defines one. Identity strings are exact
/// bytes without a NUL terminator.
public struct PowerMeterCapabilities: Equatable, Sendable {
  public static let unavailable: UInt32 = 0xffff_ffff

  public let supportedCapabilityBits: UInt32
  public let measurementType: PowerMeterMeasurementType
  /// Accuracy in thousandths of a percent.
  public let measurementAccuracy: UInt32
  public let measurementSamplingMilliseconds: UInt32
  public let minimumAveragingMilliseconds: UInt32
  public let maximumAveragingMilliseconds: UInt32
  public let hysteresisMargin: UInt32
  public let hardwareLimitConfigurable: Bool
  public let minimumHardwareLimit: UInt32
  public let maximumHardwareLimit: UInt32
  public let model: [UInt8]
  public let serial: [UInt8]
  public let oem: [UInt8]

  public init(_ elements: [ACPIObject]) throws(DriverError) {
    guard elements.count == 14 else { throw ACPIPowerRefusal.shape("_PMC") }
    let capabilities = try dword(elements[0], "_PMC")
    let unit = try dword(elements[1], "_PMC")
    let typeValue = try dword(elements[2], "_PMC")
    let accuracy = try dword(elements[3], "_PMC")
    let sampling = try dword(elements[4], "_PMC")
    let minimumAveraging = try dword(elements[5], "_PMC")
    let maximumAveraging = try dword(elements[6], "_PMC")
    let hysteresis = try dword(elements[7], "_PMC")
    let configurable = try dword(elements[8], "_PMC")
    let minimumLimit = try dword(elements[9], "_PMC")
    let maximumLimit = try dword(elements[10], "_PMC")

    // Only milliwatts are defined. Defined capability bits are 0...3 and 8;
    // accuracy is thousandths of a percent through 100.000 percent.
    guard unit == 0, capabilities & ~UInt32(0x10f) == 0, accuracy <= 100_000,
      let measurementType = PowerMeterMeasurementType(rawValue: typeValue),
      configurable == 0 || configurable == .max,
      minimumAveraging <= maximumAveraging, minimumLimit <= maximumLimit
    else { throw ACPIPowerRefusal.shape("_PMC") }

    func identity(_ index: Int) throws(DriverError) -> [UInt8] {
      guard case .text(let bytes) = elements[index], !bytes.contains(0) else {
        throw ACPIPowerRefusal.shape("_PMC")
      }
      return bytes
    }

    supportedCapabilityBits = capabilities
    self.measurementType = measurementType
    measurementAccuracy = accuracy
    measurementSamplingMilliseconds = sampling
    minimumAveragingMilliseconds = minimumAveraging
    maximumAveragingMilliseconds = maximumAveraging
    hysteresisMargin = hysteresis
    hardwareLimitConfigurable = configurable == .max
    minimumHardwareLimit = minimumLimit
    maximumHardwareLimit = maximumLimit
    model = try identity(11)
    serial = try identity(12)
    oem = try identity(13)
  }

  public var supportsMeasurement: Bool { supportedCapabilityBits & 1 != 0 }
  public var supportsTripPoints: Bool { supportedCapabilityBits & 2 != 0 }
  public var supportsHardwareLimit: Bool { supportedCapabilityBits & 4 != 0 }
  public var supportsHardwareLimitEnforcedNotify: Bool { supportedCapabilityBits & 8 != 0 }
  public var reportsOnlyWhileDischarging: Bool { supportedCapabilityBits & 0x100 != 0 }
}

/// The exact meaning of a power-meter notification. Trip-point crossings
/// have no control method whose answer can reconstruct them, so the event
/// itself is runtime evidence the driver preserves.
public enum PowerMeterEventKind: UInt8, Equatable, Sendable {
  case capabilitiesChanged = 0
  case measurementOutsideTripPoints = 1
  case hardwareLimitChanged = 2
  case hardwareLimitEnforced = 3
  case averagingIntervalChanged = 4

  public init?(notifyValue: UInt64) {
    switch notifyValue {
    case 0x80: self = .capabilitiesChanged
    case 0x81: self = .measurementOutsideTripPoints
    case 0x82: self = .hardwareLimitChanged
    case 0x83: self = .hardwareLimitEnforced
    case 0x84: self = .averagingIntervalChanged
    default: return nil
    }
  }
}

/// The latest real-power measurement and notification evidence.
/// `measurementMilliwatts` is nil when the meter does not support
/// measurement or has not answered; when present, `UInt32.max` is preserved
/// as firmware's explicit unavailable/error marker. `eventSequence` changes
/// for every defined notification, including two of the same kind.
public struct PowerMeterReading: Equatable, Sendable {
  public static let unknown = PowerMeterReading(measurementMilliwatts: nil)

  public let measurementMilliwatts: UInt32?
  public let lastEvent: PowerMeterEventKind?
  public let eventSequence: UInt64

  public init(
    measurementMilliwatts: UInt32?, lastEvent: PowerMeterEventKind? = nil,
    eventSequence: UInt64 = 0
  ) {
    self.measurementMilliwatts = measurementMilliwatts
    self.lastEvent = lastEvent
    self.eventSequence = eventSequence
  }

  public var measurementIsUnavailable: Bool {
    measurementMilliwatts == PowerMeterCapabilities.unavailable
  }
}

private struct PowerMeterSnapshot: Equatable, Sendable {
  var capabilities: PowerMeterCapabilities?
  var meteredDevices: [String]?
  var reading: PowerMeterReading
}

/// Exact `_PMD` namespace paths. A present `_PMD` is a nonempty package of
/// references; whether each path names a device or scope is validated by the
/// platform namespace scan that owns full topology.
private func powerMeteredDevices(_ methods: any ACPIDeviceMethods) throws(DriverError) -> [String] {
  guard methods.defines("_PMD") else { return [] }
  let elements = try methods.package("_PMD")
  guard !elements.isEmpty else { throw ACPIPowerRefusal.shape("_PMD") }
  var paths: [String] = []
  paths.reserveCapacity(elements.count)
  for element in elements {
    guard case .reference(let path) = element, !path.isEmpty else {
      throw ACPIPowerRefusal.shape("_PMD")
    }
    paths.append(path)
  }
  return paths
}

private final class PowerMeterCapabilityBox: Sendable {
  let value: Mutex<PowerMeterCapabilities?>

  init(_ initial: PowerMeterCapabilities) { value = Mutex(initial) }
}

private final class PowerMeterEventBox: Sendable {
  struct State: Equatable, Sendable {
    var kind: PowerMeterEventKind?
    var sequence: UInt64 = 0
  }

  let state = Mutex(State())
}

/// A power meter's runtime evidence and controls.
public protocol PowerMeterEndpoint: Sendable {
  /// The currently validated `_PMC` capabilities.
  func capabilities() -> Result<PowerMeterCapabilities, DriverError>
  /// The exact namespace paths `_PMD` says this meter measures, empty when
  /// firmware does not carry `_PMD`.
  func meteredDevices() -> Result<[String], DriverError>
  func reading() -> Result<Sampled<PowerMeterReading>, DriverError>
  func refresh() -> Result<Sampled<PowerMeterReading>, DriverError>
  /// `_GAI`: the averaging interval in force, preserving the unavailable
  /// marker exactly.
  func averagingInterval() -> Result<UInt32, DriverError>
  /// `_GHL`: the hardware-enforced limit in force, preserving the
  /// unavailable marker exactly.
  func hardwareLimit() -> Result<UInt32, DriverError>
  /// `_PTP`: arm upper and lower measurement trip points and return ACPI's
  /// exact status DWORD.
  func setTripPoints(upper: UInt32, lower: UInt32) -> Result<UInt32, DriverError>
  /// `_PAI`: set the averaging interval. The driver validates the interval
  /// against the meter's `_PMC` bounds before invoking AML and returns the
  /// exact status DWORD.
  func setAveragingInterval(milliseconds: UInt32) -> Result<UInt32, DriverError>
  /// `_SHL`: set the hardware-enforced limit. The driver requires the meter
  /// to support a configurable hardware limit, validates the `_PMC` bounds
  /// before invoking AML and returns the exact status DWORD.
  func setHardwareLimit(_ limit: UInt32) -> Result<UInt32, DriverError>
}

public enum PowerMeterFamily: DeviceKitFamilyType {
  public static let familyName = "PowerMeter"
  public typealias Implementation = any PowerMeterEndpoint
  public typealias Client = any PowerMeterEndpoint
}

public final class ACPIPowerMeter: ACPIPowerUnit, PowerMeterEndpoint {
  public typealias Environment = any ACPIPowerEnvironment
  public static let identities = ["ACPI000D"]
  public static let driverName = "ACPIPowerMeter"
  public static let familyName = PowerMeterFamily.familyName
  public static let wakeEvents = ["power-meter"]

  private let watch: Watch<PowerMeterSnapshot>
  private let capabilityBox: PowerMeterCapabilityBox
  private let eventBox: PowerMeterEventBox

  private init(
    watch: Watch<PowerMeterSnapshot>, capabilityBox: PowerMeterCapabilityBox,
    eventBox: PowerMeterEventBox
  ) {
    self.watch = watch
    self.capabilityBox = capabilityBox
    self.eventBox = eventBox
  }

  public static func start(
    environment: any ACPIPowerEnvironment, context: DriverContext, slot: DeviceSlotHandle,
    node: NodeHandle
  ) -> Result<ACPIPowerMeter, DriverError> {
    environment.methods(slot).flatMap { methods in
      // A device offered as a power meter must carry valid `_PMC`; broken
      // static firmware evidence is not repaired by runtime objects.
      let initial: PowerMeterCapabilities
      do throws(DriverError) {
        initial = try PowerMeterCapabilities(try methods.package("_PMC"))
      } catch {
        return .failure(error)
      }

      do throws(DriverError) {
        _ = try powerMeteredDevices(methods)
      } catch {
        return .failure(error)
      }

      let box = PowerMeterCapabilityBox(initial)
      let events = PowerMeterEventBox()
      let watch = Watch<PowerMeterSnapshot>(
        methods: methods, environment: environment, slot: slot, log: context.log(),
        unknown: PowerMeterSnapshot(capabilities: nil, meteredDevices: nil, reading: .unknown)
      ) { methods, previous, everything throws(DriverError) in
        var capabilities = previous.capabilities
        var meteredDevices = previous.meteredDevices
        if everything || capabilities == nil || meteredDevices == nil {
          // A failed re-read must not leave stale capabilities looking like
          // current evidence.
          box.value.withLock { $0 = nil }
          let parsed = try PowerMeterCapabilities(try methods.package("_PMC"))
          let metered = try powerMeteredDevices(methods)
          box.value.withLock { $0 = parsed }
          capabilities = parsed
          meteredDevices = metered
        }
        guard let capabilities else {
          return PowerMeterSnapshot(capabilities: nil, meteredDevices: nil, reading: .unknown)
        }
        let measurement: UInt32?
        if capabilities.supportsMeasurement {
          measurement = try dword(methods.evaluate("_PMM", []), "_PMM")
        } else {
          measurement = nil
        }
        let event = events.state.withLock { $0 }
        return PowerMeterSnapshot(
          capabilities: capabilities, meteredDevices: meteredDevices ?? [],
          reading: PowerMeterReading(
            measurementMilliwatts: measurement, lastEvent: event.kind,
            eventSequence: event.sequence))
      }
      let unit = ACPIPowerMeter(watch: watch, capabilityBox: box, eventBox: events)
      started(watch)
      return context.register(node: node, implementation: unit, as: PowerMeterFamily.self)
        .map { _ in unit }
        .mapError { error in
          watch.close(removed: false)
          return error
        }
    }
  }

  private func currentCapabilities() -> Result<PowerMeterCapabilities, DriverError> {
    switch watch.last {
    case .failure(let error): return .failure(error)
    case .success(let sampled):
      if let capabilities = sampled.reading.capabilities { return .success(capabilities) }
      if let capabilities = capabilityBox.value.withLock({ $0 }) { return .success(capabilities) }
      return .failure(.firmwareRejected("the power meter's capabilities are not known"))
    }
  }

  public func meteredDevices() -> Result<[String], DriverError> {
    switch watch.last {
    case .failure(let error): return .failure(error)
    case .success(let sampled):
      guard let metered = sampled.reading.meteredDevices else {
        return .failure(.firmwareRejected("the power meter's metered devices are not known"))
      }
      return .success(metered)
    }
  }

  public func capabilities() -> Result<PowerMeterCapabilities, DriverError> {
    currentCapabilities()
  }

  private static func reading(_ sampled: Sampled<PowerMeterSnapshot>) -> Sampled<PowerMeterReading> {
    Sampled(
      reading: sampled.reading.reading, generation: sampled.generation,
      timestampNanoseconds: sampled.timestampNanoseconds)
  }

  public func reading() -> Result<Sampled<PowerMeterReading>, DriverError> {
    watch.last.map(Self.reading)
  }

  public func refresh() -> Result<Sampled<PowerMeterReading>, DriverError> {
    watch.refresh().map(Self.reading)
  }

  private static func unsupported(_ method: String) -> DriverError {
    .unsupported("the power meter has no \(method)")
  }

  public func averagingInterval() -> Result<UInt32, DriverError> {
    watch.control { methods throws(DriverError) in
      guard methods.defines("_GAI") else { throw Self.unsupported("_GAI") }
      return try dword(methods.evaluate("_GAI", []), "_GAI")
    }
  }

  public func hardwareLimit() -> Result<UInt32, DriverError> {
    switch currentCapabilities() {
    case .failure(let error): return .failure(error)
    case .success(let capabilities):
      guard capabilities.supportsHardwareLimit else {
        return .failure(.unsupported("the power meter has no hardware limit"))
      }
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_GHL") else { throw Self.unsupported("_GHL") }
      return try dword(methods.evaluate("_GHL", []), "_GHL")
    }
  }

  public func setTripPoints(upper: UInt32, lower: UInt32) -> Result<UInt32, DriverError> {
    guard upper >= lower else {
      return .failure(.invalidRequest("the upper power trip point is below the lower one"))
    }
    switch currentCapabilities() {
    case .failure(let error): return .failure(error)
    case .success(let capabilities):
      guard capabilities.supportsTripPoints else {
        return .failure(.unsupported("the power meter has no trip points"))
      }
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_PTP") else { throw Self.unsupported("_PTP") }
      return try dword(
        methods.evaluate("_PTP", [UInt64(upper), UInt64(lower)]), "_PTP")
    }
  }

  public func setAveragingInterval(milliseconds: UInt32) -> Result<UInt32, DriverError> {
    let capabilities: PowerMeterCapabilities
    switch currentCapabilities() {
    case .failure(let error): return .failure(error)
    case .success(let current): capabilities = current
    }
    guard milliseconds >= capabilities.minimumAveragingMilliseconds,
      milliseconds <= capabilities.maximumAveragingMilliseconds
    else {
      return .failure(.invalidRequest("the averaging interval is outside the meter's range"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_PAI") else { throw Self.unsupported("_PAI") }
      return try dword(methods.evaluate("_PAI", [UInt64(milliseconds)]), "_PAI")
    }
  }

  public func setHardwareLimit(_ limit: UInt32) -> Result<UInt32, DriverError> {
    let capabilities: PowerMeterCapabilities
    switch currentCapabilities() {
    case .failure(let error): return .failure(error)
    case .success(let current): capabilities = current
    }
    guard capabilities.supportsHardwareLimit else {
      return .failure(.unsupported("the power meter has no hardware limit"))
    }
    guard capabilities.hardwareLimitConfigurable else {
      return .failure(.unsupported("the power meter's hardware limit is read-only"))
    }
    guard limit >= capabilities.minimumHardwareLimit, limit <= capabilities.maximumHardwareLimit
    else {
      return .failure(.invalidRequest("the hardware limit is outside the meter's range"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_SHL") else { throw Self.unsupported("_SHL") }
      return try dword(methods.evaluate("_SHL", [UInt64(limit)]), "_SHL")
    }
  }

  public func notified(_ value: UInt64) {
    guard let kind = PowerMeterEventKind(notifyValue: value) else { return }
    eventBox.state.withLock { state in
      state.kind = kind
      state.sequence += 1
    }
    // Capabilities changed means re-read `_PMC` and `_PMD` as well as the
    // measurement. The other defined values are runtime events; every one is
    // preserved by kind and sequence because a trip-point crossing has no
    // control-method answer from which it could be reconstructed.
    watch.notified(everything: value == 0x80, event: true)
  }

  public func suspend() -> Result<Void, DriverError> { watch.suspend() }
  public func resume() -> Result<Void, DriverError> { watch.resume() }
  public func close(removed: Bool) { watch.close(removed: removed) }
  public func summary() -> String { watch.summary() }
}
