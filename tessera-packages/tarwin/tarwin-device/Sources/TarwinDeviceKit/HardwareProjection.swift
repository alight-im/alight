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
