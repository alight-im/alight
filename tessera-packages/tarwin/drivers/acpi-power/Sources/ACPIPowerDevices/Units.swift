// The battery (`PNP0C0A`), the power adapter (`ACPI0003`) and the lid
// (`PNP0C0D`): each a `Watch` over the device's control methods, offered
// as its family's endpoint.

import Synchronization
import TarwinDeviceKit

/// The notifications ACPI defines for these devices (ACPI 6.4 table 5.166).
enum ACPIPowerNotification {
  /// What the device reports has changed (battery status, adapter, lid).
  static let statusChanged: UInt64 = 0x80
}

private func started<Reading>(_ watch: Watch<Reading>) {
  // Firmware that does not answer yet (its embedded controller may not be
  // up) does not keep the device from being offered: it reads as unknown
  // and is asked again on the next notification or request.
  if case .failure(let error) = watch.refresh(everything: true) {
    watch.log.write(level: .error, category: "firmware", message: "device not read: \(error)")
  }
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

  private init(watch: Watch<BatterySnapshot>, alert: AlertBox) {
    self.watch = watch
    self.alert = alert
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

  public static func start(
    environment: any ACPIPowerEnvironment, context: DriverContext, slot: DeviceSlotHandle,
    node: NodeHandle
  ) -> Result<ACPIBattery, DriverError> {
    let methods: any ACPIDeviceMethods
    switch environment.methods(slot) {
    case .failure(let error): return .failure(error)
    case .success(let granted): methods = granted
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
        _ = try methods.evaluate("_BTP", [trip]).get()
      }
      return BatterySnapshot(
        information: information,
        reading: BatteryReading(information: information, status: status))
    }
    let unit = ACPIBattery(watch: watch, alert: box)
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
      // Zero clears the trip point.
      if case .failure(let error) = watch.methods.evaluate("_BTP", [trip]) {
        return .failure(error)
      }
      alert.level.withLock { $0 = percent }
      return .success(())
    }
  }

  public func notified(_ value: UInt64) {
    // Anything but a status change (information changed, maintenance data,
    // a device check) may mean another battery.
    watch.notified(everything: value != ACPIPowerNotification.statusChanged)
  }
  public func suspend() -> Result<Void, DriverError> { watch.suspend() }
  public func resume() -> Result<Void, DriverError> { watch.resume() }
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
      let watch = Watch<ChargerReading>(
        methods: methods, environment: environment, slot: slot, log: context.log(),
        unknown: ChargerReading(online: nil)
      ) { methods, _, _ throws(DriverError) in
        ChargerReading(online: try methods.integer("_PSR") != 0)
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

  public func notified(_ value: UInt64) { watch.notified(everything: true) }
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
