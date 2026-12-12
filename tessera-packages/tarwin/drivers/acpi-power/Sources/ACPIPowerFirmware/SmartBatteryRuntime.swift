// Driver-runtime invocation of smart-battery machine composition: endpoint
// lifecycle observation, inventory probing and alarm routing begin and end
// with the EC SMBus host driver that carries them.

import ACPIPowerDevices
import EmbeddedController
import EmbeddedControllerFirmware

/// The live smart-battery machine composition of one ACPI driver runtime.
///
/// Construction observes the exact endpoint lifecycle of
/// `EmbeddedControllerACPIRuntime`. Hosts already attached are replayed in
/// namespace-path order, so constructing this object after a host driver
/// started inventories exactly the same endpoint evidence as constructing it
/// first. Every later attach inventories and routes through the endpoint the
/// lifecycle event itself carries; every detach removes exactly that host's
/// composition. Hosts without machine topology remain ordinary SMBus hosts.
///
/// This object is the lifetime owner of the invocation: keep it for as long
/// as the machine's power devices are live. Deinitialization removes the
/// lifecycle observation before detaching every composition, so neither a
/// later endpoint attachment nor a torn-down machine can leave alarm routes
/// registered for devices without drivers. As with the runtime it observes,
/// construction, destruction and the platform's driver lifecycle belong to
/// the platform process's serialized AML domain.
public final class SmartBatteryMachineRuntime: Sendable {
  /// The keyed machine composition. Its host set changes only when the
  /// observed runtime attaches or detaches an SMBus endpoint.
  public let composition: SmartBatteryMachineComposition

  private let runtime: EmbeddedControllerACPIRuntime
  private let observerToken: UInt64

  public init(
    runtime: EmbeddedControllerACPIRuntime,
    topology: @escaping SmartBatteryMachineComposition.TopologyForHost
  ) {
    let composition = SmartBatteryMachineComposition(runtime: runtime, topology: topology)
    self.composition = composition
    self.runtime = runtime
    // The observed runtime owns this closure for the invocation's lifetime;
    // it must not become a strong reference cycle through the composition's
    // route-table reference back to that same runtime.
    observerToken = runtime.observeSMBusAttachments { [weak composition] event in
      guard let composition else { return }
      switch event {
      case .attached(path: let path, endpoint: let endpoint):
        composition.attach(hostPath: path, endpoint: endpoint)
      case .detached(path: let path):
        composition.detach(hostPath: path)
      }
    }
  }

  deinit {
    runtime.removeSMBusAttachmentObserver(observerToken)
    composition.detachAll()
  }
}
