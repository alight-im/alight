// Thermal zones and fans on `drivers/platform`'s namespace: where the
// zones are, what their nodes are published as, and the fans firmware
// describes.

import ACPIPowerDevices
import ACPIPowerFirmware
import ACPIThermalDevices
import PlatformDevices
import TarwinDeviceKit

/// A thermal zone of the namespace. A zone is not a device: it has no
/// hardware ID and the platform's inventory does not hold it, so the
/// platform process publishes a node for it from this.
public struct ACPIThermalZoneNode: Equatable, Sendable {
  /// The zone's namespace path, which is what firmware notifies and what
  /// its control methods are found under.
  public let path: String
  public let description: NodeDescriptionInput

  init(path: String) {
    self.path = path
    self.description = NodeDescriptionInput(
      name: String(path.split(separator: ".").last ?? Substring(path)),
      busLocalAddress: Array(path.utf8),
      properties: [
        ThermalZoneNode.propertyKey: .string(ThermalZoneNode.propertyValue),
        "acpi.path": .string(path),
      ])
  }
}

extension ACPIPlatform {
  /// Every thermal zone firmware defines, wherever in the namespace
  /// (`\_TZ` is only where the oldest firmware puts them), in namespace
  /// order. Made once, when the namespace is loaded: it walks all of it.
  public var thermalZones: [ACPIThermalZoneNode] {
    var found: [ACPIThermalZoneNode] = []
    var pending = ["\\"]
    while let path = pending.popLast() {
      if namespace.kind(of: path) == .thermalZone { found.append(ACPIThermalZoneNode(path: path)) }
      // Pushed in reverse so that they come off in order.
      for child in namespace.children(of: path).reversed() {
        switch namespace.kind(of: child) {
        case .thermalZone?, .scope?, .device?, .processor?, .powerResource?: pending.append(child)
        default: break
        }
      }
    }
    return found
  }

  /// The fans firmware describes as devices.
  public var fans: [PlatformNode] {
    var seen: Set<String> = []
    var found: [PlatformNode] = []
    for identity in ACPIFanDriver.identities {
      for node in inventory.nodes(answeringTo: identity) where seen.insert(node.path).inserted {
        found.append(node)
      }
    }
    return found
  }
}

extension ACPINotificationRoutes {
  public mutating func attach(_ path: String, _ driver: ACPIThermalZoneDriver) {
    attach(path) { driver.notified($0) }
  }

  public mutating func attach(_ path: String, _ driver: ACPIFanDriver) {
    attach(path) { driver.notified($0) }
  }
}
