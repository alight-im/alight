// The machine-level half of smart-battery power support: which EC SMBus
// hosts carry a smart-battery subsystem at all, how each host's slots map
// to control-method power devices, and the exact lifetime of one
// composition per host.

import ACPIPowerDevices
import EmbeddedController
import EmbeddedControllerFirmware
import Synchronization

/// The machine's smart-battery topology decision for one EC SMBus host.
///
/// SMBus evidence never names namespace devices by itself, and neither the
/// number of supported slots nor their identities say which control-method
/// battery is which physical slot. The machine supplies that mapping, plus
/// the two host properties firmware does not report through the subsystem
/// commands: whether the host's SMBus transactions use packet error
/// checking, and where the slot control register set lives. A machine that
/// chooses `chargerSelector` without the explicit selector-support evidence
/// of ChargerSpecInfo simply finds no control device; the location is a
/// machine fact, not a probe guess.
public struct SmartBatteryHostTopology: Sendable {
  public let targets: SmartBatteryPowerTargets
  public let usesPacketErrorChecking: Bool
  public let controlLocation: SmartBatterySlotControlLocation

  public init(
    targets: SmartBatteryPowerTargets, usesPacketErrorChecking: Bool = false,
    controlLocation: SmartBatterySlotControlLocation = .systemManagerOrSelector
  ) {
    self.targets = targets
    self.usesPacketErrorChecking = usesPacketErrorChecking
    self.controlLocation = controlLocation
  }
}

/// The smart-battery power compositions of one machine, keyed exactly by
/// the namespace path of each EC SMBus host controller.
///
/// A machine composition attaches a host once the host's child driver has
/// attached its endpoint for firmware's operation regions, and detaches it
/// when that endpoint goes away. Hosts the machine topology does not map
/// are not errors: an EC SMBus host may serve only operation regions or
/// other SMBus devices, and attaching it produces no composition rather
/// than a guessed battery mapping.
///
/// The one-service-per-host invariant of `SmartBatteryAlarmService` is
/// kept by exact replacement: re-attaching a host retires its previous
/// composition before the new one routes, so the retired service's routes
/// are never removed from under the replacement. An attach that fails
/// because the endpoint is unavailable leaves a previously attached
/// composition untouched: loss of the endpoint is detach evidence, and
/// until the machine detaches, the existing routing is still the exact
/// state of the host.
///
/// Attachment and detachment of one host must be serialized by the machine
/// composition's caller, exactly as the platform process serializes the
/// endpoint use the probing inside construction relies on; the mutex here
/// keeps the keying memory-safe, it is not a second serialization domain
/// around firmware's AML evaluation.
public final class SmartBatteryMachineComposition: Sendable {
  /// The machine topology decision for one host path. Nil means the host
  /// carries no smart-battery power devices in this machine. The closure
  /// is called at attach time rather than once at construction: machine
  /// topology is static, but the composition must not hold a copy of a
  /// decision the machine has since revised by constructing a new machine
  /// composition.
  public typealias TopologyForHost = @Sendable (_ hostPath: String) -> SmartBatteryHostTopology?

  private struct State: Sendable {
    var compositions: [String: SmartBatteryPowerComposition] = [:]
  }

  private let runtime: any SmartBatteryPowerRuntime
  private let topology: TopologyForHost
  private let state = Mutex(State())

  public init(
    runtime: any SmartBatteryPowerRuntime, topology: @escaping TopologyForHost
  ) {
    self.runtime = runtime
    self.topology = topology
  }

  /// The hosts with a live composition, in namespace-path order.
  public var hostPaths: [String] {
    state.withLock { $0.compositions.keys.sorted() }
  }

  /// The live composition of one host, nil before attachment, after
  /// detachment, and for hosts the machine topology does not map.
  public func composition(hostPath: String) -> SmartBatteryPowerComposition? {
    state.withLock { $0.compositions[hostPath] }
  }

  /// Attaches one host: inventories its subsystem through the attached
  /// endpoint and starts alarm routing, exactly as
  /// `SmartBatteryPowerComposition` does for a single host. Returns nil
  /// when the machine topology has no smart-battery mapping for the host;
  /// the host's other SMBus devices are unaffected either way.
  ///
  /// Re-attaching an already attached host replaces its composition: the
  /// previous composition is detached before the replacement routes, so no
  /// alarm is ever delivered to a retired bridge and the replacement's
  /// routes are never removed by the retired service. When the endpoint is
  /// already unavailable the error is reported before anything is detached,
  /// so a mistimed attach does not tear down live routing; if it is lost
  /// between that evidence and construction, the retiring re-attach remains
  /// exact because the host no longer has an endpoint either way.
  @discardableResult
  public func attach(hostPath: String) throws(SmartBatteryPowerCompositionError)
    -> SmartBatteryPowerComposition?
  {
    guard let hostTopology = topology(hostPath) else { return nil }
    // Endpoint evidence is checked before anything is detached, so a
    // mistimed attach never tears down live routing. Construction checks
    // the endpoint again for its own refusal; an endpoint lost between the
    // two reads fails construction after the retired composition is gone,
    // which is exact: the host no longer has an endpoint either way.
    guard runtime.smbusEndpoint(hostPath: hostPath) != nil else {
      throw .endpointUnavailable(hostPath)
    }
    retire(hostPath: hostPath)
    guard let endpoint = runtime.smbusEndpoint(hostPath: hostPath) else {
      throw .endpointUnavailable(hostPath)
    }
    return install(hostPath: hostPath, endpoint: endpoint, topology: hostTopology)
  }

  /// Attaches one host through the exact endpoint its lifecycle event
  /// carried. The endpoint is attachment evidence rather than a second
  /// lookup, so this form cannot lose the endpoint between the event and the
  /// probe. Its replacement, probing and routing order is otherwise exactly
  /// `attach(hostPath:)`; callers serialize it with the endpoint lifecycle
  /// just as the platform serializes the runtime events it observes.
  @discardableResult
  public func attach(
    hostPath: String, endpoint: any EmbeddedControllerSMBusEndpoint
  ) -> SmartBatteryPowerComposition? {
    guard let hostTopology = topology(hostPath) else { return nil }
    retire(hostPath: hostPath)
    return install(hostPath: hostPath, endpoint: endpoint, topology: hostTopology)
  }

  private func retire(hostPath: String) {
    // The previous composition is retired before the replacement routes,
    // so no alarm is ever delivered to a retired bridge and the retired
    // service never removes the replacement's routes.
    let retired = state.withLock { $0.compositions.removeValue(forKey: hostPath) }
    retired?.detach()
  }

  private func install(
    hostPath: String, endpoint: any EmbeddedControllerSMBusEndpoint,
    topology hostTopology: SmartBatteryHostTopology
  ) -> SmartBatteryPowerComposition {
    let composition = SmartBatteryPowerComposition(
      routes: runtime, endpoint: endpoint, hostPath: hostPath,
      targets: hostTopology.targets,
      usesPacketErrorChecking: hostTopology.usesPacketErrorChecking,
      controlLocation: hostTopology.controlLocation)
    state.withLock { $0.compositions[hostPath] = composition }
    return composition
  }

  /// Ends the composition of one host. Detaching a host that was never
  /// attached, or one the topology does not map, is a no-op: routes are
  /// keyed exactly, and nothing registered by another host or another
  /// SMBus device is touched.
  public func detach(hostPath: String) {
    let composition = state.withLock { $0.compositions.removeValue(forKey: hostPath) }
    composition?.detach()
  }

  /// Ends every composition of the machine. Tearing the machine down must
  /// never leave a notify closure registered for devices that no longer
  /// have drivers; the compositions deinitialize-detach as well, but a
  /// composition the caller still holds would otherwise keep its routes.
  public func detachAll() {
    let compositions = state.withLock { state -> [SmartBatteryPowerComposition] in
      let all = state.compositions.sorted { $0.key < $1.key }.map(\.value)
      state.compositions.removeAll()
      return all
    }
    for composition in compositions { composition.detach() }
  }
}
