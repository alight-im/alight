// Composition glue between an EC SMBus host and the smart-battery alarm
// bridge.

import ACPIPowerDevices
import EmbeddedController
import EmbeddedControllerFirmware
import Synchronization

/// How the smart batteries of one subsystem map to control-method devices
/// in the ACPI namespace. SMBus alarm data knows subsystem slots one
/// through four, not namespace paths; the machine composition supplies that
/// mapping explicitly. Missing or contradictory topology is never inferred
/// from the alarm.
public struct SmartBatteryPowerTargets: Sendable {
  public typealias Notify = @Sendable (_ path: String, _ value: UInt64) -> Void

  /// Namespace paths keyed by smart-battery slot number, one through four.
  public let batteryPathsBySlot: [UInt8: String]
  public let chargerPath: String?
  private let notify: Notify

  public init(
    batteryPathsBySlot: [UInt8: String], chargerPath: String?, notify: @escaping Notify
  ) {
    precondition(batteryPathsBySlot.keys.allSatisfy { (UInt8(1)...UInt8(4)).contains($0) })
    self.batteryPathsBySlot = batteryPathsBySlot
    self.chargerPath = chargerPath
    self.notify = notify
  }

  /// Makes the alarm bridge that delivers notifications to the mapped
  /// namespace devices. An update naming a slot mask reaches exactly the
  /// registered slots in ascending order; an update without slot evidence
  /// reaches every registered battery. A slot or charger with no mapped
  /// namespace device receives nothing rather than having another device
  /// guessed for it.
  /// The optional initial words are evidence probed before alarm routing
  /// began. They let the first alarm be compared with the subsystem as it
  /// was at composition time; unreadable or absent endpoints remain nil.
  public func makeAlarmBridge(
    initialChargerStatus: SmartBatteryChargerStatus? = nil,
    initialSystemState: SmartBatterySystemState? = nil
  ) -> SmartBatteryAlarmBridge {
    let batteryPathsBySlot = self.batteryPathsBySlot
    let chargerPath = self.chargerPath
    let notify = self.notify
    return SmartBatteryAlarmBridge(
      battery: { value, slots in
        if let slots {
          for slot in UInt8(1)...UInt8(4) where slots & (UInt8(1) << (slot - 1)) != 0 {
            if let path = batteryPathsBySlot[slot] { notify(path, value) }
          }
        } else {
          for slot in UInt8(1)...UInt8(4) {
            if let path = batteryPathsBySlot[slot] { notify(path, value) }
          }
        }
      },
      charger: { value in
        if let chargerPath { notify(chargerPath, value) }
      },
      initialChargerStatus: initialChargerStatus,
      initialSystemState: initialSystemState)
  }

  /// Makes a bridge seeded from the endpoints of `inventory` that produced
  /// complete samples. Missing and unreadable endpoints contribute no seed:
  /// an absent manager is not a zero state word and a failed charger probe
  /// is not a zero charger status.
  public func makeAlarmBridge(inventory: SmartBatterySubsystemInventory) -> SmartBatteryAlarmBridge {
    makeAlarmBridge(
      initialChargerStatus: inventory.charger.sample?.status,
      initialSystemState: inventory.managerOrSelector.sample?.state)
  }
}

extension EmbeddedControllerACPIRuntime {
  /// Routes the three reserved smart-battery subsystem addresses on
  /// `hostPath` to `bridge`. The registrations replace one another on their
  /// exact `(host, address)` keys, so repeating this composition for the
  /// same host leaves only the latest bridge. Other SMBus devices on the
  /// host keep their own exact alarm routes.
  public func routeSmartBatteryAlarms(hostPath: String, bridge: SmartBatteryAlarmBridge) {
    routeSMBusAlarm(hostPath: hostPath, address: SmartBatteryAddress.charger.rawValue) {
      bridge.handle($0)
    }
    routeSMBusAlarm(
      hostPath: hostPath, address: SmartBatteryAddress.systemManagerOrSelector.rawValue
    ) {
      bridge.handle($0)
    }
    routeSMBusAlarm(hostPath: hostPath, address: SmartBatteryAddress.battery.rawValue) {
      bridge.handle($0)
    }
  }

  /// Removes the three smart-battery routes of `hostPath` without touching
  /// routes other SMBus devices registered on the same host.
  public func removeSmartBatteryAlarmRoutes(hostPath: String) {
    removeSMBusAlarmRoute(hostPath: hostPath, address: SmartBatteryAddress.charger.rawValue)
    removeSMBusAlarmRoute(
      hostPath: hostPath, address: SmartBatteryAddress.systemManagerOrSelector.rawValue)
    removeSMBusAlarmRoute(hostPath: hostPath, address: SmartBatteryAddress.battery.rawValue)
  }
}

/// What a smart-battery alarm service needs of the platform process's EC
/// runtime: routing the three reserved subsystem addresses of one host to
/// a bridge and removing exactly those routes again. The production table
/// is `EmbeddedControllerACPIRuntime`; the protocol exists so a test can
/// record the composition without a machine.
public protocol SmartBatteryAlarmRouteTable: Sendable {
  func routeSmartBatteryAlarms(hostPath: String, bridge: SmartBatteryAlarmBridge)
  func removeSmartBatteryAlarmRoutes(hostPath: String)
}

extension EmbeddedControllerACPIRuntime: SmartBatteryAlarmRouteTable {}

/// The live routing of smart-battery SMBus alarms from one embedded-
/// controller host to the machine's control-method power devices.
///
/// A machine composition constructs one service per smart-battery host
/// once it has decided the slot mapping `SmartBatteryPowerTargets` carries;
/// the service is the exact lifetime of that routing. At most one service
/// may be live for a host at a time: alarm routes are keyed by `(host,
/// address)`, so a second service for the same host replaces the first
/// one's routes, and the first one's `detach()` would then remove routes
/// it no longer owns. Deinitializing without detaching is the same as
/// detaching: a torn-down machine composition must never leave its notify
/// closure registered to receive alarms for devices that no longer have
/// drivers.
public final class SmartBatteryAlarmService: Sendable {
  public let hostPath: String
  private let routes: any SmartBatteryAlarmRouteTable
  private let attached = Mutex(true)

  /// Builds the alarm bridge of `targets` and routes the host's three
  /// smart-battery addresses to it. Other SMBus devices on the same host
  /// keep their own exact routes. The optional initial words are the exact
  /// charger and manager or selector samples read before routing; leave them
  /// nil when inventory probing did not answer them.
  public init(
    routes: any SmartBatteryAlarmRouteTable, hostPath: String,
    targets: SmartBatteryPowerTargets,
    initialChargerStatus: SmartBatteryChargerStatus? = nil,
    initialSystemState: SmartBatterySystemState? = nil
  ) {
    self.routes = routes
    self.hostPath = hostPath
    routes.routeSmartBatteryAlarms(
      hostPath: hostPath,
      bridge: targets.makeAlarmBridge(
        initialChargerStatus: initialChargerStatus,
        initialSystemState: initialSystemState))
  }

  /// Routes a service seeded by the complete charger and manager or
  /// selector samples of one fixed-address inventory probe. The inventory's
  /// selected-battery identity is deliberately not seed evidence for alarm
  /// transitions: battery-address alarms already carry the battery's new
  /// status word and need no previous-word comparison.
  public convenience init(
    routes: any SmartBatteryAlarmRouteTable, hostPath: String,
    targets: SmartBatteryPowerTargets, inventory: SmartBatterySubsystemInventory
  ) {
    self.init(
      routes: routes, hostPath: hostPath, targets: targets,
      initialChargerStatus: inventory.charger.sample?.status,
      initialSystemState: inventory.managerOrSelector.sample?.state)
  }

  /// Removes exactly this service's three routes. Detaching twice is a
  /// no-op; the routes are keyed exactly, so nothing registered for another
  /// host or another SMBus address is touched either way.
  public func detach() {
    let wasAttached = attached.withLock { attached -> Bool in
      defer { attached = false }
      return attached
    }
    if wasAttached { routes.removeSmartBatteryAlarmRoutes(hostPath: hostPath) }
  }

  deinit { detach() }
}

/// What a smart-battery power composition needs in order to reach the
/// serialized SMBus host endpoint already attached for one firmware node.
/// The production table is `EmbeddedControllerACPIRuntime`; the protocol
/// keeps the composition testable without publishing a parallel host
/// interface or weakening the endpoint's transaction ownership.
public protocol SmartBatterySMBusEndpointTable: Sendable {
  func smbusEndpoint(hostPath: String) -> (any EmbeddedControllerSMBusEndpoint)?
}

extension EmbeddedControllerACPIRuntime: SmartBatterySMBusEndpointTable {}

/// The two pieces of platform-process composition one smart-battery power
/// service uses: the live SMBus endpoint for inventory probes and the exact
/// alarm routes for the same host.
public protocol SmartBatteryPowerRuntime: SmartBatteryAlarmRouteTable,
  SmartBatterySMBusEndpointTable
{}

extension EmbeddedControllerACPIRuntime: SmartBatteryPowerRuntime {}

/// Why a smart-battery power composition could not be constructed.
public enum SmartBatteryPowerCompositionError: Error, Equatable, Sendable {
  /// The named firmware node has no currently attached SMBus host endpoint.
  /// This is composition state, not evidence that the hardware is absent.
  case endpointUnavailable(String)
}

/// The inventoried and alarm-routed smart-battery subsystem behind one
/// EC SMBus host.
///
/// Construction uses the host endpoint already attached for firmware's
/// operation regions. It first enumerates supported and present slots
/// through the selected manager, selector or combined charger/selector
/// control interpretation, then probes the three fixed subsystem addresses
/// and only then routes alarms with that fixed inventory as the bridge's
/// seed. Probing the fixed endpoints after slot enumeration keeps the seed
/// closest to the start of alarm routing: when restoration succeeds the
/// selection is the one originally found, and when restoration fails the
/// later manager sample either reports the actual state left behind or is
/// itself unreadable rather than seeding the bridge with stale selection
/// evidence. The selected-battery identity remains inventory evidence rather
/// than alarm seed state. A restoration failure stays exact in
/// `slotInventory` instead of being hidden by the alarm service.
///
/// The machine composition still supplies `SmartBatteryPowerTargets`: SMBus
/// slot numbers never name namespace devices by themselves. Probing must be
/// serialized with other users of selection-dependent battery commands on
/// the host, exactly as `SmartBatterySlotInventoryProbe` requires; this type
/// does not invent a second serialization domain around firmware's AML
/// evaluation.
public final class SmartBatteryPowerComposition: Sendable {
  public let hostPath: String
  public let fixedInventory: SmartBatterySubsystemInventory
  public let slotInventory: SmartBatterySlotInventory
  private let service: SmartBatteryAlarmService

  public convenience init(
    runtime: any SmartBatteryPowerRuntime, hostPath: String,
    targets: SmartBatteryPowerTargets,
    usesPacketErrorChecking: Bool = false,
    controlLocation: SmartBatterySlotControlLocation = .systemManagerOrSelector
  ) throws(SmartBatteryPowerCompositionError) {
    guard let endpoint = runtime.smbusEndpoint(hostPath: hostPath) else {
      throw .endpointUnavailable(hostPath)
    }
    self.init(
      routes: runtime, endpoint: endpoint, hostPath: hostPath, targets: targets,
      usesPacketErrorChecking: usesPacketErrorChecking, controlLocation: controlLocation)
  }

  /// Composition over endpoint evidence the runtime has just attached.
  /// Attachment events carry the exact endpoint, so this form has no lookup
  /// that can fail or race with the lifecycle being observed. `routes` still
  /// owns the host-keyed alarm table; it is not a transaction endpoint.
  public init(
    routes: any SmartBatteryAlarmRouteTable,
    endpoint: any EmbeddedControllerSMBusEndpoint, hostPath: String,
    targets: SmartBatteryPowerTargets,
    usesPacketErrorChecking: Bool = false,
    controlLocation: SmartBatterySlotControlLocation = .systemManagerOrSelector
  ) {
    let slots = SmartBatterySlotInventoryProbe(
      bus: endpoint, usesPacketErrorChecking: usesPacketErrorChecking,
      controlLocation: controlLocation
    ).inventory()
    let fixed = SmartBatteryInventoryProbe(
      bus: endpoint, usesPacketErrorChecking: usesPacketErrorChecking
    ).inventory()

    self.hostPath = hostPath
    fixedInventory = fixed
    slotInventory = slots
    service = SmartBatteryAlarmService(
      routes: routes, hostPath: hostPath, targets: targets, inventory: fixed)
  }

  /// Ends alarm routing. The inventories remain exactly what construction
  /// probed; detaching does not turn later hardware change into either
  /// absence or stale presence evidence.
  public func detach() { service.detach() }
}
