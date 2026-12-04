// The UCSI controller as DeviceKit runs it (DeviceKit.md sections 8.2 and
// 14.1): the driver of the ACPI device `PNP0CA0`.

import ACPIPowerDevices
import Synchronization
import TarwinDeviceKit

/// The driver of one UCSI controller's node. The process that follows the
/// platform's notifications calls `notified` with each one issued on the
/// device, and `deadlinePassed` when the deadline the driver set through
/// its environment has passed.
public final class UCSIDriver: Driver {
  /// The `_HID`/`_CID` values firmware gives the controller.
  public static let identities = ["PNP0CA0", "USBC000"]
  public static let driverName = "UCSIController"

  private let environment: any UsbTypeCEnvironment
  private let limits: UCSILimits
  private let running = Mutex<UCSIController?>(nil)

  public init(environment: any UsbTypeCEnvironment, limits: UCSILimits = UCSILimits()) {
    self.environment = environment
    self.limits = limits
  }

  /// The driver's entry for its package manifest (DeviceKit.md A.1).
  public static var manifestEntry: DriverManifestEntry {
    DriverManifestEntry(
      name: driverName, executable: driverName + ".Main",
      matchDictionaries: acpiMatchDictionaries(identities),
      familiesOffered: [UsbTypeCFamily.familyName], familiesUsed: [],
      power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["usb", "charger"]))
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    acpiNode(node.properties, answersTo: Self.identities)
      ? .accept(0) : .decline("node is not a UCSI controller")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard acpiNode(node.properties, answersTo: Self.identities) else {
      return .failure(.unsupported("node is not a UCSI controller"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("node has no device slot"))
    }
    let mailbox: any UCSIMailbox
    switch environment.mailbox(slot) {
    case .success(let found): mailbox = found
    case .failure(let error): return .failure(error)
    }
    let controller = UCSIController(
      mailbox: mailbox, environment: environment, slot: slot, log: context.log(), limits: limits)
    if case .failure(let error) = context.register(
      node: own, implementation: controller, as: UsbTypeCFamily.self)
    {
      return .failure(error)
    }
    running.withLock { $0 = controller }
    // The controller is reset and read from here on, as it answers: its
    // ports appear in the family as they are read.
    controller.start()
    context.log().write(
      level: .info, category: "lifecycle",
      message: "started: " + controller.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// The running controller, which is also the family's endpoint.
  public var controller: UCSIController? { running.withLock { $0 } }

  /// Firmware ran `Notify` on the device with `value`.
  public func notified(_ value: UInt64) {
    guard value == UCSI.notification else { return }
    controller?.notified()
  }

  public func deadlinePassed() { controller?.deadlinePassed() }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    let controller = running.withLock { $0.take() }
    controller?.close(removed: reason == .removed)
    return .success(())
  }

  /// The controller keeps its ports powered and negotiating through sleep
  /// and wakes the machine when something is plugged in; what it says is
  /// read again on resume.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let controller else { return .failure(.invalidRequest("driver is not started")) }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return controller.suspend()
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let controller else { return .failure(.invalidRequest("driver is not started")) }
    return controller.resume()
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let controller else { return .failure(.invalidRequest("driver is not started")) }
    controller.close(removed: false)
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let controller else { return "" }
    return controller.summary()
  }
}
