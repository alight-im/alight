// `_DSD` device properties (ACPI 6.5 section 6.2.5) in the platform
// inventory. Keys and entries stay in firmware's byte spelling and order;
// interpretation belongs to the driver or subsystem that knows the key.

/// A typed value in one ACPI device-property entry.
public indirect enum PlatformACPIPropertyValue: Equatable, Sendable {
  case integer(UInt64)
  /// An AML string, kept as its exact bytes rather than decoded text.
  case string([UInt8])
  case buffer([UInt8])
  case package([PlatformACPIPropertyValue])
  /// The absolute namespace path of the object the reference names.
  case reference(String)
}

/// One device property, in the order firmware listed it.
public struct PlatformACPIProperty: Equatable, Sendable {
  public let key: [UInt8]
  public let value: PlatformACPIPropertyValue

  public init(key: [UInt8], value: PlatformACPIPropertyValue) {
    self.key = key
    self.value = value
  }
}

/// The Device Properties UUID in the byte order ACPI's `ToUUID` produces.
private let acpiDevicePropertiesUUID: [UInt8] = [
  0x14, 0xd8, 0xff, 0xda, 0xba, 0x6e, 0x8c, 0x4d,
  0x8a, 0x91, 0xbc, 0x9b, 0xbf, 0x4a, 0xa3, 0x01,
]

private func acpiPropertyValue(_ value: AMLValue, namespace: AMLNamespace, depth: Int)
  -> PlatformACPIPropertyValue?
{
  guard depth < AMLLimits.packageDepth else { return nil }
  switch value {
  case .integer(let integer): return .integer(integer)
  case .string(let string): return .string(string)
  case .buffer(let buffer): return .buffer(buffer)
  case .package(let elements):
    var converted: [PlatformACPIPropertyValue] = []
    converted.reserveCapacity(elements.count)
    for element in elements {
      guard let value = acpiPropertyValue(element, namespace: namespace, depth: depth + 1)
      else { return nil }
      converted.append(value)
    }
    return .package(converted)
  case .reference(.name(let path)):
    guard namespace.kind(of: path) != nil else { return nil }
    return .reference(path)
  case .uninitialized, .reference(_), .definitionBlock(_):
    return nil
  }
}

/// Decodes the Device Properties entries of one `_DSD` result. The outer
/// object is the specification's alternating UUID-buffer/data-package pairs.
/// Other well-formed UUIDs are left to the subsystem that owns them; malformed
/// device-property data is nil, never a partial list a driver could trust.
public func acpiDeviceProperties(_ value: AMLValue, namespace: AMLNamespace)
  -> [PlatformACPIProperty]?
{
  guard case .package(let entries) = value, !entries.isEmpty, entries.count % 2 == 0
  else { return nil }
  var properties: [PlatformACPIProperty] = []
  var keys: Set<[UInt8]> = []
  var at = 0
  while at < entries.count {
    guard case .buffer(let uuid) = entries[at], uuid.count == 16,
      case .package(let data) = entries[at + 1]
    else { return nil }
    if uuid == acpiDevicePropertiesUUID {
      guard data.count % 2 == 0 else { return nil }
      var index = 0
      while index < data.count {
        guard case .string(let key) = data[index], !key.isEmpty,
          keys.insert(key).inserted,
          let converted = acpiPropertyValue(data[index + 1], namespace: namespace, depth: 0)
        else { return nil }
        properties.append(PlatformACPIProperty(key: key, value: converted))
        index += 2
      }
    }
    at += 2
  }
  return properties
}
