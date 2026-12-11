// The battery (`PNP0C0A`), the power adapter (`ACPI0003`) and the lid
// (`PNP0C0D`): each a `Watch` over the device's control methods, offered
// as its family's endpoint.

import Synchronization
import TarwinDeviceKit

/// The notifications ACPI defines for these devices (ACPI 6.4 table 5.166).
enum ACPIPowerNotification {
  /// What the device reports has changed (battery status, adapter, lid).
  static let statusChanged: UInt64 = 0x80
  /// Static battery information changed (ACPI 6.4 section 10.2.1).
  static let batteryInformationChanged: UInt64 = 0x81
  /// Battery maintenance data changed (ACPI 6.4 section 10.2.1).
  static let batteryMaintenanceChanged: UInt64 = 0x82
  /// Battery power delivery capability changed (ACPI 6.4 section 10.2.1).
  static let batteryPowerStateChanged: UInt64 = 0x83
  /// Firmware asks OSPM to evaluate device capabilities again (ACPI 6.4
  /// section 6.2.11).
  static let capabilitiesChanged: UInt64 = 0x08
}

// MARK: Battery

struct BatterySnapshot: Equatable, Sendable {
  var information: BatteryInformation?
  var reading: BatteryReading
}

public final class ACPIBattery: ACPIPowerUnit, BatteryEndpoint {
  public typealias Environment = any ACPIPowerEnvironment
  public static let identities = ["PNP0C0A"]
  public static let driverName = "ACPIBattery"
  public static let familyName = BatteryFamily.familyName
  public static let wakeEvents = ["battery"]

  private let watch: Watch<BatterySnapshot>
  private let alert: AlertBox
  private let negotiation: Mutex<BatteryCapabilityNegotiation>

  private init(
    watch: Watch<BatterySnapshot>, alert: AlertBox,
    negotiation initialNegotiation: BatteryCapabilityNegotiation
  ) {
    self.watch = watch
    self.alert = alert
    negotiation = Mutex(initialNegotiation)
  }

  /// The battery's trip point for `percent`, in the battery's unit.
  private static func trip(_ percent: UInt32, _ information: BatteryInformation) -> UInt64? {
    guard let full = information.fullCapacity ?? information.designCapacity else { return nil }
    return UInt64(full) * UInt64(min(percent, 100)) / 100
  }

  private static func information(_ methods: any ACPIDeviceMethods) throws(DriverError)
    -> BatteryInformation
  {
    if methods.defines("_BIX") {
      // Firmware whose extended information is broken often still has the
      // older method right.
      do throws(DriverError) {
        return try BatteryInformation(extended: try methods.package("_BIX"))
      } catch {
        guard methods.defines("_BIF") else { throw error }
      }
    }
    return try BatteryInformation(basic: try methods.package("_BIF"))
  }

  /// The control-method-battery UUID in the byte order ACPI's `ToUUID`
  /// produces: its first three fields little-endian, the rest in order.
  private static let oscUUID: [UInt8] = [
    0x8b, 0xc7, 0x8f, 0xf1, 0x15, 0x0f, 0x78, 0x49,
    0xb7, 0x93, 0x53, 0xf8, 0x33, 0xa1, 0xd3, 0x5b,
  ]
  private static let oscCapabilities: UInt32 =
    BatteryCapabilityNegotiation.revisedGranularityDefinition
    | BatteryCapabilityNegotiation.powerDeliveryThresholdNotifications

  private static func oscRequest(query: Bool) -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(8)
    func append(_ value: UInt32) {
      for shift in stride(from: 0, through: 24, by: 8) {
        bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
      }
    }
    append(query ? 1 : 0)
    append(oscCapabilities)
    return bytes
  }

  private static func oscStatus(_ object: ACPIObject) throws(DriverError) -> UInt32 {
    guard case .buffer(let bytes) = object, bytes.count == 8 else {
      throw ACPIPowerRefusal.shape("_OSC")
    }
    let status = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
      | UInt32(bytes[3]) << 24
    // Only error bits one through four are defined in the returned status
    // DWORD. Reserved bits are not noise to ignore in firmware evidence.
    guard status & ~UInt32(0x1e) == 0 else { throw ACPIPowerRefusal.shape("_OSC") }
    return status
  }

  private static func evaluateOSC(_ methods: any ACPIDeviceMethods, query: Bool) throws(DriverError)
    -> UInt32
  {
    let arguments: [ACPIObject] = [
      .buffer(oscUUID), .integer(1), .integer(2), .buffer(oscRequest(query: query)),
    ]
    switch methods.evaluateObjects("_OSC", arguments) {
    case .success(let object): return try oscStatus(object)
    case .failure(let error): throw error
    }
  }

  /// Declare the battery capabilities before any battery information object
  /// is evaluated, as `_OSC` ordering requires. A present but negative
  /// negotiation answer is exact evidence, not malformed firmware.
  private static func negotiateCapabilities(_ methods: any ACPIDeviceMethods) throws(DriverError)
    -> BatteryCapabilityNegotiation
  {
    guard methods.defines("_OSC") else { return .absent }
    let query = try evaluateOSC(methods, query: true)
    // Failure, an unrecognized UUID and an unrecognized revision make the
    // activation call meaningless. Capabilities Masked does not: for this
    // UUID the capability bits are explicitly one-way input.
    guard query & 0x0e == 0 else {
      return BatteryCapabilityNegotiation(
        methodPresent: true, declaredCapabilities: oscCapabilities, queryStatusBits: query,
        activationStatusBits: nil)
    }
    let activation = try evaluateOSC(methods, query: false)
    return BatteryCapabilityNegotiation(
      methodPresent: true, declaredCapabilities: oscCapabilities, queryStatusBits: query,
      activationStatusBits: activation)
  }

  public static func start(
    environment: any ACPIPowerEnvironment, context: DriverContext, slot: DeviceSlotHandle,
    node: NodeHandle
  ) -> Result<ACPIBattery, DriverError> {
    let methods: any ACPIDeviceMethods
    switch environment.methods(slot) {
    case .failure(let error): return .failure(error)
    case .success(let granted): methods = granted
    }
    let initialNegotiation: BatteryCapabilityNegotiation
    do throws(DriverError) {
      initialNegotiation = try negotiateCapabilities(methods)
    } catch {
      return .failure(error)
    }
    let box = AlertBox()
    let watch = Watch<BatterySnapshot>(
      methods: methods, environment: environment, slot: slot, log: context.log(),
      unknown: BatterySnapshot(information: nil, reading: .unknown)
    ) { methods, previous, everything throws(DriverError) in
      var information = previous.information
      // An empty bay is looked at again whatever was notified: firmware
      // differs in what it sends when a battery is put in.
      if everything || information == nil {
        // Bit 4 says a battery is in the bay (ACPI 6.4 section 10.2.1).
        let status = try methods.status()
        information = status & 0x11 == 0x11 ? try Self.information(methods) : nil
      }
      guard let information else { return BatterySnapshot(information: nil, reading: .absent) }
      let status = try BatteryStatus(try methods.package("_BST"))
      // A trip point fires once: it is set again each time the battery is
      // read while its client wants it.
      if let percent = box.value, methods.defines("_BTP"),
        let trip = Self.trip(percent, information)
      {
        try requireVoid(methods.evaluate("_BTP", [trip]), "_BTP")
      }
      return BatterySnapshot(
        information: information,
        reading: BatteryReading(information: information, status: status))
    }
    let unit = ACPIBattery(watch: watch, alert: box, negotiation: initialNegotiation)
    started(watch)
    if case .failure(let error) = context.register(
      node: node, implementation: unit, as: BatteryFamily.self)
    {
      watch.close(removed: false)
      return .failure(error)
    }
    return .success(unit)
  }

  private static func reading(_ sampled: Sampled<BatterySnapshot>) -> Sampled<BatteryReading> {
    Sampled(
      reading: sampled.reading.reading, generation: sampled.generation,
      timestampNanoseconds: sampled.timestampNanoseconds)
  }

  public func information() -> Result<BatteryInformation?, DriverError> {
    watch.last.map(\.reading.information)
  }
  public func reading() -> Result<Sampled<BatteryReading>, DriverError> {
    watch.last.map(Self.reading)
  }
  public func refresh() -> Result<Sampled<BatteryReading>, DriverError> {
    watch.refresh().map(Self.reading)
  }

  public func capabilityNegotiation() -> BatteryCapabilityNegotiation {
    negotiation.withLock { $0 }
  }

  private func renegotiateCapabilities(whileSuspended: Bool = false) -> Result<Void, DriverError> {
    watch.control(whileSuspended: whileSuspended) { methods throws(DriverError) in
      let negotiated = try Self.negotiateCapabilities(methods)
      negotiation.withLock { $0 = negotiated }
    }
  }

  public func setAlert(atPercent percent: UInt32?) -> Result<Void, DriverError> {
    guard watch.methods.defines("_BTP") else {
      return .failure(.unsupported("the battery has no trip point"))
    }
    if let percent, percent > 100 {
      return .failure(.invalidRequest("a level is at most 100 percent"))
    }
    switch watch.last {
    case .failure(let error): return .failure(error)
    case .success(let sampled):
      var trip: UInt64 = 0
      if let percent {
        guard let information = sampled.reading.information,
          let level = Self.trip(percent, information)
        else { return .failure(.unsupported("the battery's capacity is not known")) }
        trip = level
      }
      // Zero clears the trip point. The capacity validation already keeps
      // this inside a DWORD; check the conversion anyway because firmware's
      // numbers are untrusted input rather than a proof of the invariant.
      guard trip <= UInt64(UInt32.max) else {
        return .failure(.firmwareRejected("the battery's capacity does not fit a DWORD"))
      }
      if case .failure(let error) = setTripPoint(UInt32(trip)) { return .failure(error) }
      alert.level.withLock { $0 = percent }
      return .success(())
    }
  }

  private static func unsupported(_ method: String) -> DriverError {
    .unsupported("the battery has no \(method)")
  }

  public func chargeTime(toPercent percent: UInt32) -> Result<UInt32, DriverError> {
    guard percent >= 1 && percent <= 100 else {
      return .failure(.invalidRequest("a charge level is 1 to 100 percent"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_BCT") else { throw Self.unsupported("_BCT") }
      return try dword(methods.evaluate("_BCT", [UInt64(percent)]), "_BCT")
    }
  }

  public func setMeasurementAveragingInterval(milliseconds: UInt32) -> Result<UInt32, DriverError> {
    guard milliseconds != 0 else {
      return .failure(.invalidRequest("an averaging interval is nonzero"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_BMA") else { throw Self.unsupported("_BMA") }
      return try dword(methods.evaluate("_BMA", [UInt64(milliseconds)]), "_BMA")
    }
  }

  public func setMeasurementSamplingTime(milliseconds: UInt32) -> Result<UInt32, DriverError> {
    guard milliseconds != 0 else {
      return .failure(.invalidRequest("a sampling time is nonzero"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_BMS") else { throw Self.unsupported("_BMS") }
      return try dword(methods.evaluate("_BMS", [UInt64(milliseconds)]), "_BMS")
    }
  }

  public func maintenanceData() -> Result<BatteryMaintenanceData, DriverError> {
    watch.control { methods throws(DriverError) in
      guard methods.defines("_BMD") else { throw Self.unsupported("_BMD") }
      return try BatteryMaintenanceData(try methods.package("_BMD"))
    }
  }

  public func setMaintenanceControl(_ control: UInt32) -> Result<Void, DriverError> {
    guard control & 0xffff_fff0 == 0 else {
      return .failure(.invalidRequest("only maintenance control bits 0 through 3 are defined"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_BMC") else { throw Self.unsupported("_BMC") }
      try requireVoid(methods.evaluate("_BMC", [UInt64(control)]), "_BMC")
    }
  }

  public func powerCharacteristics() -> Result<BatteryPowerCharacteristics, DriverError> {
    watch.control { methods throws(DriverError) in
      guard methods.defines("_BPC") else { throw Self.unsupported("_BPC") }
      return try BatteryPowerCharacteristics(try methods.package("_BPC"))
    }
  }

  public func powerState() -> Result<BatteryPowerState, DriverError> {
    watch.control { methods throws(DriverError) in
      guard methods.defines("_BPS") else { throw Self.unsupported("_BPS") }
      return try BatteryPowerState(try methods.package("_BPS"))
    }
  }

  public func setPowerThreshold(_ threshold: BatteryPowerThreshold) -> Result<UInt32, DriverError> {
    if threshold.kind == .clearAll && threshold.value != 0 {
      return .failure(.invalidRequest("clearing all power thresholds takes a zero value"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_BPT") else { throw Self.unsupported("_BPT") }
      guard methods.defines("_BPC") else { throw Self.unsupported("_BPC") }
      let characteristics = try BatteryPowerCharacteristics(try methods.package("_BPC"))
      let maximum: UInt32
      switch threshold.kind {
      case .clearAll: maximum = .max
      case .instantaneousPeakPower: maximum = characteristics.maximumInstantaneousPeakPowerThreshold
      case .sustainablePeakPower: maximum = characteristics.maximumSustainablePeakPowerThreshold
      }
      guard characteristics.supports(threshold.kind) else {
        throw DriverError.invalidRequest("firmware does not support this power threshold")
      }
      guard threshold.value <= maximum else {
        throw DriverError.invalidRequest("the power threshold is above firmware's maximum")
      }
      return try dword(
        methods.evaluate(
          "_BPT", [1, UInt64(threshold.kind.rawValue), UInt64(threshold.value)]
        ), "_BPT")
    }
  }

  public func setThermalThrottleLimit(percent: UInt32) -> Result<Void, DriverError> {
    guard percent <= 100 else {
      return .failure(.invalidRequest("a thermal throttle limit is at most 100 percent"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_BTH") else { throw Self.unsupported("_BTH") }
      try requireVoid(methods.evaluate("_BTH", [UInt64(percent)]), "_BTH")
    }
  }

  public func estimatedRuntime(atRate rate: UInt32) -> Result<UInt32, DriverError> {
    guard rate <= 0x7fff_ffff else {
      return .failure(.invalidRequest("a discharge rate is at most 0x7fffffff"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_BTM") else { throw Self.unsupported("_BTM") }
      return try dword(methods.evaluate("_BTM", [UInt64(rate)]), "_BTM")
    }
  }

  public func setTripPoint(_ value: UInt32) -> Result<Void, DriverError> {
    guard value <= 0x7fff_ffff else {
      return .failure(.invalidRequest("a trip point is at most 0x7fffffff"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_BTP") else { throw Self.unsupported("_BTP") }
      try requireVoid(methods.evaluate("_BTP", [UInt64(value)]), "_BTP")
    }
  }

  public func notified(_ value: UInt64) {
    // Only the notification values ACPI defines are evidence. Static
    // information is re-read for 0x81 alone; maintenance data and peak-power
    // capability are runtime evidence outside `BatteryReading`, so their
    // notifications wake clients even when `_BST` itself is unchanged,
    // including when one arrived while the device was suspended.
    switch value {
    case ACPIPowerNotification.statusChanged:
      watch.notified(everything: false)
    case 0, 1:
      // Generic bus/device checks can mean another battery even when the
      // battery-specific 0x81 was not sent.
      watch.notified(everything: true)
    case ACPIPowerNotification.capabilitiesChanged:
      // `_OSC` can reconfigure what the battery objects mean. Only after
      // that negotiation succeeds is the whole device read again.
      switch renegotiateCapabilities() {
      case .success: watch.notified(everything: true)
      case .failure(let error):
        watch.log.write(
          level: .error, category: "firmware",
          message: "battery capabilities not negotiated: \(error)")
      }
    case ACPIPowerNotification.batteryInformationChanged:
      watch.notified(everything: true)
    case ACPIPowerNotification.batteryMaintenanceChanged,
      ACPIPowerNotification.batteryPowerStateChanged:
      watch.notified(everything: false, event: true)
    default: break
    }
  }
  public func suspend() -> Result<Void, DriverError> { watch.suspend() }
  public func resume() -> Result<Void, DriverError> {
    // Platform context may have been lost across sleep. Repeat the same
    // activation before the first post-resume battery object evaluation.
    if case .failure(let error) = renegotiateCapabilities(whileSuspended: true) {
      return .failure(error)
    }
    return watch.resume()
  }
  public func close(removed: Bool) { watch.close(removed: removed) }
  public func summary() -> String { watch.summary() }
  /// Times firmware was asked for the battery's state.
  public var evaluations: UInt64 { watch.evaluations }
}

/// The level the battery's client asked to be signalled at, in percent:
/// set by the endpoint, read by the loader.
private final class AlertBox: Sendable {
  let level = Mutex<UInt32?>(nil)
  var value: UInt32? { level.withLock { $0 } }
}

// MARK: Power adapter

/// What a power adapter reports: the part of the `Charger` family a plain
/// ACPI adapter has.
public struct ChargerReading: Equatable, Sendable {
  /// External power is connected; nil when firmware does not say.
  public let online: Bool?
  public init(online: Bool?) { self.online = online }
}

public protocol ChargerEndpoint: Sendable {
  func reading() -> Result<Sampled<ChargerReading>, DriverError>
  func refresh() -> Result<Sampled<ChargerReading>, DriverError>
  /// Stops charging at `percent` for the battery's health. Unsupported by
  /// a charger without that control.
  func setChargeLimit(percent: UInt32?) -> Result<Void, DriverError>
  /// `_PCS`: the power source's present rated output in milliwatts,
  /// preserving ACPI's unavailable marker exactly.
  func currentStatus() -> Result<PowerSourceCurrentStatus, DriverError>
  /// `_PIF`: static rated power, redundancy and identity evidence, or nil
  /// when firmware does not carry the optional object.
  func powerSourceInformation() -> Result<PowerSourceInformation?, DriverError>
  /// `_PCL`: exact namespace paths of consumers this source powers.
  func poweredConsumers() -> Result<[String], DriverError>
  /// `_PRL`: exact namespace paths of the other power sources in this
  /// source's redundancy group.
  func redundantPowerSources() -> Result<[String], DriverError>
  /// `_PST`: programs a power-source status threshold at revision one and
  /// returns firmware's exact status DWORD. The static `_PIF` maximum output
  /// is read when the caller does not supply it, and out-of-range input is
  /// refused before the threshold method runs.
  func setStatusThreshold(
    _ threshold: PowerSourceThreshold, value: UInt32, maximumOutputMilliwatts: UInt32?
  ) -> Result<UInt32, DriverError>
}

public enum ChargerFamily: DeviceKitFamilyType {
  public static let familyName = "Charger"
  public typealias Implementation = any ChargerEndpoint
  public typealias Client = any ChargerEndpoint
}

public final class ACPIAdapter: ACPIPowerUnit, ChargerEndpoint {
  public typealias Environment = any ACPIPowerEnvironment
  public static let identities = ["ACPI0003"]
  public static let driverName = "ACPIPowerAdapter"
  public static let familyName = ChargerFamily.familyName
  public static let wakeEvents = ["charger"]

  private let watch: Watch<ChargerReading>
  private init(watch: Watch<ChargerReading>) { self.watch = watch }

  public static func start(
    environment: any ACPIPowerEnvironment, context: DriverContext, slot: DeviceSlotHandle,
    node: NodeHandle
  ) -> Result<ACPIAdapter, DriverError> {
    environment.methods(slot).flatMap { methods in
      // `_PIF`, `_PCL` and `_PRL` are optional, but firmware that carries
      // them carries static evidence. A malformed present object is not an
      // adapter to offer merely because `_PSR` still answers.
      do throws(DriverError) {
        if methods.defines("_PIF") { _ = try PowerSourceInformation(try methods.package("_PIF")) }
        if methods.defines("_PCL") {
          _ = try powerSourceReferencePaths(try methods.package("_PCL"), "_PCL")
        }
        if methods.defines("_PRL") {
          _ = try powerSourceReferencePaths(try methods.package("_PRL"), "_PRL")
        }
      } catch {
        return .failure(error)
      }
      let watch = Watch<ChargerReading>(
        methods: methods, environment: environment, slot: slot, log: context.log(),
        unknown: ChargerReading(online: nil)
      ) { methods, _, _ throws(DriverError) in
        let online = try methods.integer("_PSR")
        // `_PSR` is exact zero/one evidence, not a truthy integer.
        guard online <= 1 else { throw ACPIPowerRefusal.shape("_PSR") }
        return ChargerReading(online: online == 1)
      }
      let unit = ACPIAdapter(watch: watch)
      started(watch)
      return context.register(node: node, implementation: unit, as: ChargerFamily.self)
        .map { _ in unit }
        .mapError { error in
          watch.close(removed: false)
          return error
        }
    }
  }

  public func reading() -> Result<Sampled<ChargerReading>, DriverError> { watch.last }
  public func refresh() -> Result<Sampled<ChargerReading>, DriverError> { watch.refresh() }
  public func setChargeLimit(percent: UInt32?) -> Result<Void, DriverError> {
    .failure(.unsupported("an ACPI power adapter has no charge limit"))
  }

  public func powerSourceInformation() -> Result<PowerSourceInformation?, DriverError> {
    watch.control { methods throws(DriverError) in
      guard methods.defines("_PIF") else { return nil }
      return try PowerSourceInformation(try methods.package("_PIF"))
    }
  }

  public func poweredConsumers() -> Result<[String], DriverError> {
    watch.control { methods throws(DriverError) in
      guard methods.defines("_PCL") else { return [] }
      return try powerSourceReferencePaths(try methods.package("_PCL"), "_PCL")
    }
  }

  public func redundantPowerSources() -> Result<[String], DriverError> {
    watch.control { methods throws(DriverError) in
      guard methods.defines("_PRL") else { return [] }
      return try powerSourceReferencePaths(try methods.package("_PRL"), "_PRL")
    }
  }

  public func currentStatus() -> Result<PowerSourceCurrentStatus, DriverError> {
    watch.control { methods throws(DriverError) in
      guard methods.defines("_PCS") else { throw DriverError.unsupported("the power source has no _PCS") }
      return try PowerSourceCurrentStatus(try methods.package("_PCS"))
    }
  }

  public func setStatusThreshold(
    _ threshold: PowerSourceThreshold, value: UInt32, maximumOutputMilliwatts: UInt32?
  ) -> Result<UInt32, DriverError> {
    if threshold == .clearAll {
      guard value == 0 else {
        return .failure(.invalidRequest("clearing all power-source thresholds takes a zero value"))
      }
    } else if let maximumOutputMilliwatts, value > maximumOutputMilliwatts {
      return .failure(.invalidRequest("the power-source threshold is above its maximum output"))
    }
    return watch.control { methods throws(DriverError) in
      guard methods.defines("_PST") else { throw DriverError.unsupported("the power source has no _PST") }
      // The endpoint owns the static evidence too: when the caller does not
      // supply a maximum it was already holding, read `_PIF` inside the same
      // serialized firmware access before deciding whether AML may run.
      var maximum = maximumOutputMilliwatts
      if maximum == nil, methods.defines("_PIF") {
        maximum = try PowerSourceInformation(try methods.package("_PIF")).maximumOutputMilliwatts
      }
      if threshold != .clearAll, let maximum, value > maximum {
        throw DriverError.invalidRequest("the power-source threshold is above its maximum output")
      }
      return try dword(
        methods.evaluate(
          "_PST", [1, UInt64(threshold.rawValue), UInt64(value)]
        ), "_PST")
    }
  }

  public func notified(_ value: UInt64) {
    // Bus/device checks and a power-source status notification are firmware
    // events even when `_PSR` is unchanged: static topology or runtime `_PCS`
    // evidence outside `ChargerReading` may be what changed. Undefined
    // notification values are ignored.
    guard value == 0 || value == 1 || value == ACPIPowerNotification.statusChanged else { return }
    watch.notified(everything: true, event: true)
  }
  public func suspend() -> Result<Void, DriverError> { watch.suspend() }
  public func resume() -> Result<Void, DriverError> { watch.resume() }
  public func close(removed: Bool) { watch.close(removed: removed) }
  public func summary() -> String { watch.summary() }
}

// MARK: Lid

/// The lid switch, one of the switches of the `Sensors` family (DeviceKit.md
/// section 13).
public struct LidReading: Equatable, Sendable {
  /// Nil when firmware does not say.
  public let open: Bool?
}

public protocol LidSwitchEndpoint: Sendable {
  func reading() -> Result<Sampled<LidReading>, DriverError>
  func refresh() -> Result<Sampled<LidReading>, DriverError>
}

/// The `Sensors` family for a device that is one switch.
public enum SwitchSensorFamily: DeviceKitFamilyType {
  public static let familyName = "Sensors"
  public typealias Implementation = any LidSwitchEndpoint
  public typealias Client = any LidSwitchEndpoint
}

public final class ACPILid: ACPIPowerUnit, LidSwitchEndpoint {
  public typealias Environment = any ACPIPowerEnvironment
  public static let identities = ["PNP0C0D"]
  public static let driverName = "ACPILid"
  public static let familyName = SwitchSensorFamily.familyName
  public static let wakeEvents = ["lid"]

  private let watch: Watch<LidReading>
  private init(watch: Watch<LidReading>) { self.watch = watch }

  public static func start(
    environment: any ACPIPowerEnvironment, context: DriverContext, slot: DeviceSlotHandle,
    node: NodeHandle
  ) -> Result<ACPILid, DriverError> {
    environment.methods(slot).flatMap { methods in
      let watch = Watch<LidReading>(
        methods: methods, environment: environment, slot: slot, log: context.log(),
        unknown: LidReading(open: nil)
      ) { methods, _, _ throws(DriverError) in
        LidReading(open: try methods.integer("_LID") != 0)
      }
      let unit = ACPILid(watch: watch)
      started(watch)
      return context.register(node: node, implementation: unit, as: SwitchSensorFamily.self)
        .map { _ in unit }
        .mapError { error in
          watch.close(removed: false)
          return error
        }
    }
  }

  public func reading() -> Result<Sampled<LidReading>, DriverError> { watch.last }
  public func refresh() -> Result<Sampled<LidReading>, DriverError> { watch.refresh() }

  public func notified(_ value: UInt64) { watch.notified(everything: true) }
  public func suspend() -> Result<Void, DriverError> { watch.suspend() }
  public func resume() -> Result<Void, DriverError> { watch.resume() }
  public func close(removed: Bool) { watch.close(removed: removed) }
  public func summary() -> String { watch.summary() }
}
