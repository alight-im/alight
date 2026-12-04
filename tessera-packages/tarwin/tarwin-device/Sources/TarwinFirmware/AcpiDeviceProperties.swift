/// `_DSD` device properties (ACPI 6.5 §6.2.5) carried by the section 19.1
/// device inventory.
///
/// The interpreter decodes the Device Properties UUID exactly and ignores
/// other well-formed device data UUIDs: their interpretation belongs to the
/// subsystem that recognizes them. A malformed `_DSD`, a duplicate key or a
/// value shape outside the property model makes the device's description
/// faulted rather than letting a driver match partial firmware evidence.
import TarwinDevice

public indirect enum AcpiDevicePropertyValue: Equatable, Sendable {
  case integer(UInt64)
  case string([UInt8])
  case buffer([UInt8])
  case package([AcpiDevicePropertyValue])
  /// A reference to another namespace object. Node identifiers are valid for
  /// the interpreter generation that produced the inventory, as `AcpiDevice.node` is.
  case reference(AcpiNodeID)
}

public struct AcpiDeviceProperty: Equatable, Sendable {
  public let key: [UInt8]
  public let value: AcpiDevicePropertyValue

  public init(key: [UInt8], value: AcpiDevicePropertyValue) {
    self.key = key
    self.value = value
  }
}

/// The Device Properties UUID, in the byte order ACPI's `ToUUID` produces.
private let acpiDevicePropertiesUUID: [UInt8] = [
  0x14, 0xd8, 0xff, 0xda, 0xba, 0x6e, 0x8c, 0x4d,
  0x8a, 0x91, 0xbc, 0x9b, 0xbf, 0x4a, 0xa3, 0x01,
]

extension AcpiInterpreter {
  private func propertyReference(_ reference: AcpiReference) -> AcpiNodeID? {
    switch reference {
    case .node(let node):
      return live(node) == nil ? nil : node
    case .unresolved(let path, let scope):
      guard let found = lookup(path.bytes, from: scope), live(found) != nil else { return nil }
      return found
    case .local, .argument, .element, .byte:
      return nil
    }
  }

  private func propertyValue(_ value: AcpiValue, depth: Int) -> AcpiDevicePropertyValue? {
    guard depth < limits.depth else { return nil }
    switch value {
    case .integer(let integer): return .integer(integer)
    case .string(let string): return .string(string.bytes)
    case .buffer(let buffer): return .buffer(buffer.bytes)
    case .package(let package):
      var elements: [AcpiDevicePropertyValue] = []
      elements.reserveCapacity(package.elements.count)
      for element in package.elements {
        guard let converted = propertyValue(element, depth: depth + 1) else { return nil }
        elements.append(converted)
      }
      return .package(elements)
    case .reference(let reference):
      guard let node = propertyReference(reference) else { return nil }
      return .reference(node)
    case .uninitialized:
      return nil
    }
  }

  /// Decode the device-properties entries of one `_DSD` result. Nil is not
  /// an empty property list: it is the malformed input the caller uses to
  /// fault the device description.
  func acpiDeviceProperties(_ value: AcpiValue) -> [AcpiDeviceProperty]? {
    guard case .package(let entries) = value, !entries.elements.isEmpty,
      entries.elements.count % 2 == 0
    else { return nil }
    var properties: [AcpiDeviceProperty] = []
    var keys: Set<[UInt8]> = []
    var at = 0
    while at < entries.elements.count {
      guard case .buffer(let uuid) = entries.elements[at], uuid.bytes.count == 16,
        case .package(let data) = entries.elements[at + 1]
      else { return nil }
      if uuid.bytes == acpiDevicePropertiesUUID {
        guard data.elements.count % 2 == 0 else { return nil }
        var index = 0
        while index < data.elements.count {
          guard case .string(let key) = data.elements[index], !key.bytes.isEmpty,
            keys.insert(key.bytes).inserted,
            let converted = propertyValue(data.elements[index + 1], depth: 0)
          else { return nil }
          properties.append(AcpiDeviceProperty(key: key.bytes, value: converted))
          index += 2
        }
      }
      at += 2
    }
    return properties
  }
}
