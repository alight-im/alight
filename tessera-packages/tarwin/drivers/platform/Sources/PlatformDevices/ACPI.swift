// Platform nodes from the ACPI namespace (ACPI 6.4 sections 6.1 and 6.4):
// every present device with a `_HID` becomes a node with `acpi.*`
// properties and the resources its `_CRS` names.

import TarwinDeviceKit

public struct ACPIEnumeration: Sendable {
  /// Present devices that have a hardware ID, parents before children.
  public let nodes: [PlatformNode]
  /// Devices that could not be described, with the object that failed.
  /// Nothing below such a device is listed.
  public let unevaluated: [(path: String, object: String, error: AMLError)]
  /// Devices named only by `_ADR`: positions on a discoverable bus (a PCI
  /// function, a USB port) whose bus driver publishes the node; the pairing
  /// lets it attach the firmware's description.
  public let addressed: [(path: String, address: UInt64)]
}

/// The text of an `_HID`, `_CID` or `_UID`: a string as written, or the
/// seven characters a compressed EISA identifier stands for.
func acpiIdentity(_ value: AMLValue) -> String? {
  switch value {
  case .string(let characters): return firmwareText(characters)
  case .integer(let packed):
    guard packed <= 0xffff_ffff else { return nil }
    let id = UInt32(truncatingIfNeeded: packed).byteSwapped
    var out = [UInt8]()
    for shift in [26, 21, 16] as [UInt32] {
      let letter = UInt8(id >> shift & 0x1f)
      guard letter >= 1, letter <= 26 else { return nil }
      out.append(0x40 + letter)
    }
    let digits = Array("0123456789ABCDEF".utf8)
    for shift in [12, 8, 4, 0] as [UInt32] { out.append(digits[Int(id >> shift & 0xf)]) }
    return String(decoding: out, as: UTF8.self)
  default: return nil
  }
}

/// The memory, port and interrupt resources of a resource template (the
/// buffer `_CRS` returns). Returns nil when the template's structure is
/// broken; descriptors of other kinds (DMA, GPIO, serial bus, bus numbers)
/// are skipped.
public func acpiResources(_ template: [UInt8]) -> (resources: [PlatformResource], wake: Bool)? {
  var out: [PlatformResource] = []
  var wake = false
  var at = 0
  func little(_ offset: Int, _ count: Int) -> UInt64 {
    amlInteger(template[offset..<offset + count])
  }
  func add(_ resource: PlatformResource) {
    if out.count < PlatformLimits.resources { out.append(resource) }
  }
  func memory(_ base: UInt64, _ length: UInt64) {
    if length > 0, !base.addingReportingOverflow(length - 1).overflow {
      add(.memory(base: base, length: length))
    }
  }
  func ports(_ base: UInt64, _ length: UInt64) {
    if length > 0, base + length <= 0x1_0000 {
      add(.ports(base: UInt16(base), length: UInt16(truncatingIfNeeded: length == 0x1_0000 ? 0xffff : length)))
    }
  }
  while at < template.count {
    let tag = template[at]
    if tag & 0x80 == 0 {
      let length = Int(tag & 7), body = at + 1
      guard body + length <= template.count else { return nil }
      switch tag >> 3 {
      case 0x04:
        guard length >= 2 else { return nil }
        let mask = little(body, 2)
        let flags: UInt8 = length >= 3 ? template[body + 2] : 0x01
        if flags & 0x20 != 0 { wake = true }
        for line in 0..<16 where mask >> UInt64(line) & 1 != 0 {
          add(
            .interrupt(
              number: UInt32(line), trigger: flags & 1 != 0 ? .edge : .level,
              activeLow: flags & 0x08 != 0, shared: flags & 0x10 != 0))
        }
      case 0x08:
        guard length >= 7 else { return nil }
        ports(little(body + 1, 2), UInt64(template[body + 6]))
      case 0x09:
        guard length >= 3 else { return nil }
        ports(little(body, 2) & 0x3ff, UInt64(template[body + 2]))
      case 0x0f:
        return (out, wake)
      default: break
      }
      at = body + length
    } else {
      guard at + 3 <= template.count else { return nil }
      let length = Int(little(at + 1, 2)), body = at + 3
      guard body + length <= template.count else { return nil }
      switch tag {
      case 0x81:
        guard length >= 9 else { return nil }
        memory(little(body + 1, 2) << 8, little(body + 7, 2) << 8)
      case 0x85:
        guard length >= 17 else { return nil }
        memory(little(body + 1, 4), little(body + 13, 4))
      case 0x86:
        guard length >= 9 else { return nil }
        memory(little(body + 1, 4), little(body + 5, 4))
      case 0x87, 0x88, 0x8a, 0x8b:
        let width = tag == 0x88 ? 2 : tag == 0x87 ? 4 : 8
        let fields = tag == 0x8b ? body + 5 : body + 3
        guard length >= fields - body + 5 * width else { return nil }
        let base = little(fields + width, width), span = little(fields + 4 * width, width)
        switch template[body] {
        case 0: memory(base, span)
        case 1: ports(base, span)
        default: break
        }
      case 0x89:
        guard length >= 2 else { return nil }
        let flags = template[body], count = Int(template[body + 1])
        guard length >= 2 + 4 * count else { return nil }
        if flags & 0x10 != 0 { wake = true }
        for index in 0..<count {
          add(
            .interrupt(
              number: UInt32(little(body + 2 + 4 * index, 4)),
              trigger: flags & 0x02 != 0 ? .edge : .level, activeLow: flags & 0x04 != 0,
              shared: flags & 0x08 != 0))
        }
      default: break
      }
      at = body + length
    }
  }
  // A template without an end tag is tolerated only when it is empty.
  return template.isEmpty ? (out, wake) : nil
}

/// Walks the loaded namespace the way ACPI initialization does: `_INI` of
/// the system bus first, then for every device `_STA`, `_INI` when it is
/// present, and its children when it is present or functioning.
public func acpiPlatformNodes(_ namespace: AMLNamespace) -> ACPIEnumeration {
  acpiScan(namespace, scope: "\\", parent: nil, only: nil)
}

/// The same walk over part of the namespace: the objects of `scope`, or just
/// `only` among them, and everything below. `parent` is the nearest listed
/// ancestor of `scope`. A device's `_INI` runs when it is found present
/// after not having been; a device found absent is forgotten, so it is
/// initialized again when it comes back.
func acpiScan(_ namespace: AMLNamespace, scope: String, parent: String?, only: String?)
  -> ACPIEnumeration
{
  var nodes: [PlatformNode] = []
  var unevaluated: [(path: String, object: String, error: AMLError)] = []
  var addressed: [(path: String, address: UInt64)] = []

  func value(_ path: String, _ object: String) -> AMLValue? {
    let full = amlJoin(path, object)
    guard namespace.kind(of: full) != nil else { return nil }
    switch namespace.evaluate(full) {
    case .success(let value): return value
    case .failure(let error):
      unevaluated.append((path, object, error))
      return nil
    }
  }
  func exists(_ path: String, _ object: String) -> Bool {
    namespace.kind(of: amlJoin(path, object)) != nil
  }

  if scope == "\\", !namespace.systemBusInitialized {
    namespace.systemBusInitialized = true
    if exists("\\_SB_", "_INI") { _ = value("\\_SB_", "_INI") }
  }

  // Depth first, in definition order; `parent` is the nearest listed
  // ancestor, and `fresh` says an ancestor has just appeared.
  var pending: [(path: String, parent: String?, fresh: Bool)] = [(scope, parent, false)]
  var visited = 0
  var first = true
  while let (scope, parent, fresh) = pending.popLast() {
    var below: [(path: String, parent: String?, fresh: Bool)] = []
    let chosen = first ? only : nil
    first = false
    // A look at one device goes straight to it: its siblings are not walked.
    for path in chosen.map({ [$0] }) ?? namespace.children(of: scope) {
      visited += 1
      guard visited <= AMLLimits.objects else { break }
      switch namespace.kind(of: path) {
      case .scope?, .processor?, .thermalZone?, .powerResource?:
        below.append((path, parent, fresh))
        continue
      case .device?: break
      default: continue
      }
      var status: UInt64 = 0xf
      if exists(path, "_STA") {
        guard case .integer(let reported)? = value(path, "_STA") else {
          if unevaluated.last?.path != path {
            unevaluated.append((path, "_STA", .type))
          }
          continue
        }
        status = reported
      }
      let present = status & 1 != 0
      if !present { namespace.initialized.remove(path) }
      guard present || status & 8 != 0 else { continue }
      var listed = parent
      var appeared = fresh
      if present {
        if namespace.initialized.insert(path).inserted || fresh {
          appeared = true
          if exists(path, "_INI") { _ = value(path, "_INI") }
        }
        if exists(path, "_HID") {
          if let hardware = value(path, "_HID").flatMap(acpiIdentity) {
            if nodes.count < PlatformLimits.nodes,
              let node = describe(path, hardware: hardware, parent: parent)
            {
              nodes.append(node)
              listed = path
            }
          } else if unevaluated.last?.path != path {
            unevaluated.append((path, "_HID", .type))
          }
        } else if case .integer(let address)? = value(path, "_ADR") {
          addressed.append((path, address))
        }
      }
      below.append((path, listed, appeared))
    }
    pending.append(contentsOf: below.reversed())
  }

  func describe(_ path: String, hardware: String, parent: String?) -> PlatformNode? {
    guard path.utf8.count <= PlatformLimits.pathBytes else { return nil }
    var identities = [hardware]
    var compatible: [String] = []
    switch value(path, "_CID") {
    case .package(let elements)?:
      for element in elements {
        if let text = acpiIdentity(element) { compatible.append(text) }
      }
    case let single?:
      if let text = acpiIdentity(single) { compatible.append(text) }
    case nil: break
    }
    for text in compatible
    where !identities.contains(text) && identities.count < PlatformLimits.identities {
      identities.append(text)
    }
    var properties: [String: PropertyValue] = ["acpi.hid": .string(hardware)]
    if identities.count == 2 {
      properties["acpi.cid"] = .string(identities[1])
    } else if identities.count > 2 {
      properties["acpi.cid"] = .array(identities.dropFirst().map { .string($0) })
    }
    switch value(path, "_UID") {
    case .integer(let number)?: properties["acpi.uid"] = .u64(number)
    case .string(let characters)?:
      if let text = firmwareText(characters) { properties["acpi.uid"] = .string(text) }
    default: break
    }
    if case .integer(let address)? = value(path, "_ADR") { properties["acpi.adr"] = .u64(address) }
    var resources: [PlatformResource] = []
    var wake = exists(path, "_PRW")
    if exists(path, "_CRS") {
      if case .buffer(let template)? = value(path, "_CRS"), let decoded = acpiResources(template) {
        resources = decoded.resources
        wake = wake || decoded.wake
      } else if unevaluated.last?.path != path || unevaluated.last?.object != "_CRS" {
        unevaluated.append((path, "_CRS", .type))
      }
    }
    properties["power.wakeCapable"] = .bool(wake)
    var name = String(path.suffix(4))
    while name.count > 1, name.hasSuffix("_") { name.removeLast() }
    return PlatformNode(
      source: .acpi,
      description: NodeDescriptionInput(
        name: name, busLocalAddress: Array(path.utf8), properties: properties),
      parentPath: parent, path: path, resources: resources, identities: identities)
  }

  return ACPIEnumeration(nodes: nodes, unevaluated: unevaluated, addressed: addressed)
}
