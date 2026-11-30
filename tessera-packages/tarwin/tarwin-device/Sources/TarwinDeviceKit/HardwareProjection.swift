// Projection of the kernel's trusted hardware inventory into the manager
// registry's diagnostic name and Appendix A.3 properties (Tarwin.md section
// 19.1, DeviceKit.md sections 5.1 and 5.2).

import TarwinDevice

/// The manager-visible facts of one hardware node. `name` is diagnostic only;
/// matching must use the typed properties, never parse this string.
public struct HardwareNodeProjection: Equatable, Sendable {
  public let name: String
  public let properties: [String: PropertyValue]

  public init(name: String, properties: [String: PropertyValue]) {
    self.name = name
    self.properties = properties
  }
}

@inline(__always)
private func hexadecimal(_ value: UInt64, width: Int) -> String {
  let raw = String(value, radix: 16)
  return raw.count >= width ? raw : String(repeating: "0", count: width - raw.count) + raw
}

private func firmwareText(_ bytes: [UInt8]) -> String? {
  guard !bytes.isEmpty else { return nil }
  var decoder = Unicode.UTF8()
  var input = bytes.makeIterator()
  var scalars: [Unicode.Scalar] = []
  while true {
    switch decoder.decode(&input) {
    case .scalarValue(let scalar): scalars.append(scalar)
    case .emptyInput: return String(String.UnicodeScalarView(scalars))
    case .error: return nil
    }
  }
}

private func firmwareTextList(_ values: [[UInt8]]) -> [String]? {
  var strings: [String] = []
  for value in values {
    guard let string = firmwareText(value) else { return nil }
    strings.append(string)
  }
  return strings
}

/// Project one trusted hardware record into the registry's node facts.
///
/// Numeric identifiers stay unsigned numbers rather than hexadecimal strings:
/// equality, any-of, range and mask matches then all evaluate the same fact.
/// For PCI, `HardwareDevice.identity` is enumeration's packed evidence: its
/// low half is the vendor/device dword at configuration offset zero and its
/// high half the subsystem-vendor/subsystem dword at offset 0x2c. `class` is
/// the full 24-bit class/subclass/programming-interface value, matching the
/// six-digit form used by driver manifests such as `0x010802` for NVMe.
public func projectHardwareNode(_ device: HardwareDevice) -> HardwareNodeProjection {
  var properties: [String: PropertyValue] = [
    "power.wakeCapable": .bool(device.wakeCapable)
  ]
  let name: String
  switch device.location {
  case .pci(let segment, let requester):
    let bus = requester >> 8
    let slot = (requester >> 3) & 0x1f
    let function = requester & 7
    properties["pci.vendor"] = .u64(device.identity & 0xffff)
    properties["pci.device"] = .u64((device.identity >> 16) & 0xffff)
    properties["pci.subsystemVendor"] = .u64((device.identity >> 32) & 0xffff)
    properties["pci.subsystemDevice"] = .u64((device.identity >> 48) & 0xffff)
    properties["pci.class"] = .u64(UInt64(device.deviceClass))
    properties["pci.revision"] = .u64(UInt64(device.revision))
    properties["pci.segment"] = .u64(UInt64(segment))
    properties["pci.bus"] = .u64(UInt64(bus))
    properties["pci.slot"] = .u64(UInt64(slot))
    properties["pci.function"] = .u64(UInt64(function))
    name =
      "pci" + hexadecimal(UInt64(segment), width: 4) + ":" + hexadecimal(UInt64(bus), width: 2)
      + ":" + hexadecimal(UInt64(slot), width: 2) + "." + String(function)
  case .firmware(let id):
    name = "firmware-" + hexadecimal(id, width: 1)
  }
  return HardwareNodeProjection(name: name, properties: properties)
}

/// Project one hardware record together with the variable-length textual
/// firmware evidence carried beside the inventory. This evidence may belong
/// directly to a firmware node or to the ACPI object accompanying a PCI
/// function. Every string must be nonempty strict UTF-8; malformed transport
/// evidence is dropped as a whole rather than publishing replacement
/// characters or a partial identifier a driver could match.
public func projectHardwareNode(
  _ device: HardwareDevice, firmwareEvidence: FirmwareMatchEvidence?
) -> HardwareNodeProjection {
  let base = projectHardwareNode(device)
  guard let firmwareEvidence else { return base }
  var properties = base.properties
  switch firmwareEvidence {
  case .acpi(let hardwareID, let compatibleIDs, let uniqueID, let address):
    guard let compatible = firmwareTextList(compatibleIDs) else { return base }
    if let hardwareID {
      guard let hid = firmwareText(hardwareID) else { return base }
      properties["acpi.hid"] = .string(hid)
    }
    if !compatible.isEmpty {
      properties["acpi.cid"] = .array(compatible.map { .string($0) })
    }
    if let uniqueID {
      guard let uid = firmwareText(uniqueID) else { return base }
      properties["acpi.uid"] = .string(uid)
    }
    if let address { properties["acpi.adr"] = .u64(address) }
  case .deviceTree(let path, let compatibleIDs):
    guard let pathText = firmwareText(path), let compatible = firmwareTextList(compatibleIDs),
      !compatible.isEmpty
    else { return base }
    properties["dt.path"] = .string(pathText)
    properties["dt.compatible"] = .array(compatible.map { .string($0) })
  }
  return HardwareNodeProjection(name: base.name, properties: properties)
}
