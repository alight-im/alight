// The boot-to-driver ownership transition of an embedded controller. The
// ECDT owner is necessarily created by the boot process, which alone knows
// how the table's system-I/O ports or memory frames are reached; this
// composition owns the part that must be exact everywhere after that: the
// early endpoint is attached for firmware, is finished before the real
// driver may start, and only the successfully started driver replaces it in
// the operation-region host.

import EmbeddedController
import PlatformDevices
import Synchronization
import TarwinDeviceKit

/// A completed embedded-controller boot handoff. `quiesceError` is the
/// failure of the boot owner's last best-effort quiesce exchange, when it
/// had one; ownership ended either way, so a driver that started cleanly is
/// not rejected merely because the old owner's final burst-mode exit did
/// not answer.
public struct ECBootDriverHandoff: Sendable {
  public let endpoint: any EmbeddedControllerEndpoint
  public let quiesceError: DriverError?

  public init(endpoint: any EmbeddedControllerEndpoint, quiesceError: DriverError?) {
    self.endpoint = endpoint
    self.quiesceError = quiesceError
  }
}

/// Composition of the ECDT early owner with the real driver. Constructing
/// the runtime attaches `bootController` to `regionHost` at the canonical
/// namespace path of its ECDT. `handoff` is single-shot because the boot
/// endpoint is closed even when its final exchange fails: there is no later
/// state in which using it again would be safe.
///
/// The platform process must serialize this with its other operation-region
/// use, as it does for the rest of the namespace.
public final class EmbeddedControllerBootRuntime: @unchecked Sendable {
  public let bootController: ECBootController
  public let regionHost: ECRegionHost
  private let handedOff = Mutex(false)

  public init(bootController: ECBootController, regionHost: ECRegionHost) {
    self.bootController = bootController
    self.regionHost = regionHost
    regionHost.attachBootController(bootController)
  }

  /// Finishes the boot owner, starts the real driver, and only then makes
  /// its endpoint serve the controller's operation regions. `startDriver`
  /// receives the ECDT resources so the process can match the controller it
  /// is enumerating; it must return the family endpoint only after the
  /// driver's `start` has succeeded. If startup fails nothing replaces the
  /// boot owner, whose endpoint remains closed, so firmware access fails
  /// closed rather than interleaving two owners.
  public func handoff(
    startDriver: (ECBootResources) async -> Result<any EmbeddedControllerEndpoint, DriverError>
  ) async -> Result<ECBootDriverHandoff, DriverError> {
    let first = handedOff.withLock { handedOff -> Bool in
      guard !handedOff else { return false }
      handedOff = true
      return true
    }
    guard first else {
      return .failure(.invalidRequest("embedded controller boot ownership is already handed off"))
    }

    var quiesceError: DriverError?
    if case .failure(let error) = bootController.finish() { quiesceError = error }
    let endpoint: any EmbeddedControllerEndpoint
    switch await startDriver(bootController.resources) {
    case .failure(let error): return .failure(error)
    case .success(let started): endpoint = started
    }
    regionHost.attach(bootController.resources.namespacePath, endpoint)
    return .success(ECBootDriverHandoff(endpoint: endpoint, quiesceError: quiesceError))
  }
}
