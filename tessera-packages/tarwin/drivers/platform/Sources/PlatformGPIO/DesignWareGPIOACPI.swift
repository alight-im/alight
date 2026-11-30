// DesignWare GPIO port descriptions in ACPI: child devices of the
// controller whose `_DSD` device properties carry `reg`, `ngpios` or
// `snps,nr-gpios`, as the device-tree binding spells them.

import DesignWareGPIO
import PlatformDevices

private func designWareIntegerProperty(
  _ properties: [PlatformACPIProperty], _ key: StaticString
) -> UInt32?? {
  let bytes = key.withUTF8Buffer { Array($0) }
  guard let property = properties.first(where: { $0.key == bytes }) else { return nil }
  guard case .integer(let integer) = property.value, integer <= UInt64(UInt32.max) else {
    return .some(nil)
  }
  return .some(.some(UInt32(integer)))
}

/// Reads the ports of one ACPI DesignWare GPIO controller from the `_DSD`
/// properties of the device objects directly below it. The namespace is
/// firmware input and is not trusted: a missing width means a full 32-line
/// port, while a missing or malformed index, a duplicated index and a width
/// outside 1...32 refuse the description rather than inventing a line map.
public func designWareGPIODescription(
  acpi namespace: AMLNamespace, controller node: PlatformNode
) -> Result<DesignWareGPIODescription, DesignWareGPIORefusal> {
  guard node.source == .acpi,
    DesignWareGPIODriver.layout(of: node.description.properties) != nil
  else { return .failure(.notAController) }

  var ports: [DesignWareGPIOACPIPort] = []
  for child in namespace.children(of: node.path) {
    guard namespace.kind(of: child) == .device else { continue }
    let name = String(child.suffix(4))
    var present = true
    let statusPath = child + "._STA"
    if namespace.kind(of: statusPath) != nil {
      guard case .success(.integer(let status)) = namespace.evaluate(statusPath) else {
        return .failure(.badPort(name, "status could not be evaluated"))
      }
      present = status & 1 != 0
    }
    guard present else { continue }

    var properties: [PlatformACPIProperty] = []
    let propertiesPath = child + "._DSD"
    if namespace.kind(of: propertiesPath) != nil {
      guard case .success(let described) = namespace.evaluate(propertiesPath) else {
        return .failure(.badPort(name, "_DSD could not be evaluated"))
      }
      guard let decoded = acpiDeviceProperties(described, namespace: namespace) else {
        return .failure(.badPort(name, "_DSD is not device properties"))
      }
      properties = decoded
    }
    ports.append(
      DesignWareGPIOACPIPort(
        name: name,
        index: designWareIntegerProperty(properties, "reg"),
        lines: designWareIntegerProperty(properties, "ngpios"),
        legacyLines: designWareIntegerProperty(properties, "snps,nr-gpios")))
  }
  return designWareGPIODescription(acpiPorts: ports)
}
