// The standard ACPI devices as DeviceKit runs them (DeviceKit.md sections
// 6.4 and 8.2): one `Driver` per device node, generic over what the device
// is.

import Synchronization
import TarwinDeviceKit

/// One kind of standard ACPI device: what it answers to, what it offers,
/// and its running state.
public protocol ACPIPowerUnit: AnyObject, Sendable {
  associatedtype Environment: Sendable
  /// The `_HID`/`_CID` values the device is known by.
  static var identities: [String] { get }
  static var driverName: String { get }
  static var familyName: String { get }
  /// The wake events the device can raise (DeviceKit.md section 16.4).
  static var wakeEvents: [String] { get }

  /// Brings the device up and registers its family on `node`.
  static func start(
    environment: Environment, context: DriverContext, slot: DeviceSlotHandle, node: NodeHandle
  ) -> Result<Self, DriverError>
  /// Firmware ran `Notify` on the device with `value` (ACPI 6.4 section
  /// 5.6.6).
  func notified(_ value: UInt64)
  func suspend() -> Result<Void, DriverError>
  func resume() -> Result<Void, DriverError>
  func close(removed: Bool)
  func summary() -> String
}

/// The driver of one standard ACPI device's node. The process that follows
/// the platform's notifications calls `notified` with each one issued on
/// this device.
public final class ACPIPowerDriver<Unit: ACPIPowerUnit>: Driver {
  private let environment: Unit.Environment
  private let running = Mutex<Unit?>(nil)

  public init(environment: Unit.Environment) { self.environment = environment }

  /// The driver's entry for its package manifest (DeviceKit.md A.1).
  public static var manifestEntry: DriverManifestEntry {
    DriverManifestEntry(
      name: Unit.driverName, executable: Unit.driverName + ".Main",
      matchDictionaries: acpiMatchDictionaries(Unit.identities),
      familiesOffered: [Unit.familyName], familiesUsed: [],
      power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: Unit.wakeEvents))
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    acpiNode(node.properties, answersTo: Unit.identities)
      ? .accept(0) : .decline("node is not what \(Unit.driverName) drives")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard acpiNode(node.properties, answersTo: Unit.identities) else {
      return .failure(.unsupported("node is not what \(Unit.driverName) drives"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("node has no device slot"))
    }
    switch Unit.start(environment: environment, context: context, slot: slot, node: own) {
    case .failure(let error): return .failure(error)
    case .success(let unit):
      running.withLock { $0 = unit }
      context.log().write(
        level: .info, category: "lifecycle",
        message: "started: " + unit.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
      return .success(())
    }
  }

  /// The running device, which is also its family's endpoint.
  public var unit: Unit? { running.withLock { $0 } }

  public func notified(_ value: UInt64) { unit?.notified(value) }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let unit = running.withLock { $0.take() }
    unit?.close(removed: reason == .removed)
    return .success(())
  }

  /// These devices have no power state of their own: firmware and the
  /// embedded controller keep watching them through sleep. What they
  /// report is read again on resume.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let unit else { return .failure(ACPIPowerRefusal.notStarted) }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return unit.suspend()
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let unit else { return .failure(ACPIPowerRefusal.notStarted) }
    return unit.resume()
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let unit else { return .failure(ACPIPowerRefusal.notStarted) }
    unit.close(removed: false)
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let unit else { return "" }
    return unit.summary()
  }
}

public typealias ACPIBatteryDriver = ACPIPowerDriver<ACPIBattery>
public typealias ACPIAdapterDriver = ACPIPowerDriver<ACPIAdapter>
public typealias ACPIPowerMeterDriver = ACPIPowerDriver<ACPIPowerMeter>
public typealias ACPIWirelessPowerCalibrationDriver = ACPIPowerDriver<ACPIWirelessPowerCalibration>
public typealias ACPILidDriver = ACPIPowerDriver<ACPILid>
public typealias ACPIButtonDriver = ACPIPowerDriver<ACPIButton>
