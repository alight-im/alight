import TarwinFirmware

// Reading the objects of an ACPI namespace that `AcpiInterpreter` has
// loaded. Firmware supplies all of it: every shape is checked, and a value
// of the wrong shape is reported, never guessed at.

/// What reading one named object under a node gave.
enum AcpiOwnObject {
  /// The node has no object of that name.
  case absent
  case value(AcpiValue)
  /// The object exists and its evaluation failed.
  case failed
}

/// Decode a compressed EISA identifier exactly as ACPI's `EISAID` integer
/// representation specifies. AML supplies the DWORD little-endian; the text
/// itself is three letters followed by four uppercase hexadecimal digits.
private func acpiPowerEisaText(_ id: UInt32) -> [UInt8] {
  let swapped = id.byteSwapped
  var text: [UInt8] = [
    0x40 + UInt8(swapped >> 26 & 0x1f), 0x40 + UInt8(swapped >> 21 & 0x1f),
    0x40 + UInt8(swapped >> 16 & 0x1f),
  ]
  for shift in [12, 8, 4, 0] as [UInt32] {
    let nibble = UInt8(truncatingIfNeeded: swapped >> shift) & 0x0f
    text.append(nibble < 10 ? 0x30 + nibble : 0x41 + nibble - 10)
  }
  return text
}

/// One ACPI hardware or compatible identifier as text, whether firmware
/// carried it as a string or a compressed EISA integer. Other values are not
/// identifiers.
private func acpiPowerIdentifierText(_ value: AcpiValue) -> [UInt8]? {
  switch value {
  case .integer(let id):
    guard id <= UInt64(UInt32.max) else { return nil }
    return acpiPowerEisaText(UInt32(id))
  case .string(let text): return text.bytes
  default: return nil
  }
}

func acpiName(_ text: StaticString) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(text.utf8CodeUnitCount)
  for index in 0..<text.utf8CodeUnitCount { bytes.append(text.utf8Start[index]) }
  return bytes
}

extension AcpiInterpreter {
  /// A direct child with one four-byte ACPI name.
  private func acpiDirectChild(_ node: AcpiNodeID, named name: [UInt8]) -> AcpiNodeID? {
    var child = firstChild(of: node)
    while let current = child {
      if self.name(of: current) == name { return current }
      child = nextSibling(of: current)
    }
    return nil
  }

  /// Resolve the AML-encoded NameString carried by an unresolved package
  /// reference. The interpreter's public textual lookup accepts a dotted ASL
  /// path, not these bytes, so firmware references must keep AML's exact root,
  /// caret, dual-name, multi-name and upward single-name search semantics
  /// here. In particular a forward reference to a power resource or peer power
  /// source resolves after the whole table has been loaded.
  func acpiResolveEncodedName(_ encoded: [UInt8], from scope: AcpiNodeID) -> AcpiNodeID? {
    var at = 0
    var rooted = false
    var carets = 0
    if at < encoded.count, encoded[at] == 0x5c {
      rooted = true
      at += 1
    }
    while at < encoded.count, encoded[at] == 0x5e {
      carets += 1
      at += 1
    }
    guard at < encoded.count else { return nil }
    var count = 1
    switch encoded[at] {
    case 0x00:
      count = 0
      at += 1
    case 0x2e:
      count = 2
      at += 1
    case 0x2f:
      guard at + 1 < encoded.count else { return nil }
      count = Int(encoded[at + 1])
      at += 2
    default: break
    }
    guard encoded.count - at == 4 * count else { return nil }

    var node = rooted ? root : scope
    for _ in 0..<carets {
      guard node != root, let parent = parent(of: node) else { return nil }
      node = parent
    }
    if count == 0 { return node }

    var segments: [[UInt8]] = []
    segments.reserveCapacity(count)
    for index in 0..<count {
      let start = at + index * 4
      segments.append(Array(encoded[start..<(start + 4)]))
    }

    if !rooted, carets == 0, count == 1 {
      while true {
        if let found = acpiDirectChild(node, named: segments[0]) { return found }
        guard node != root, let parent = parent(of: node) else { return nil }
        node = parent
      }
    }
    for segment in segments {
      guard let next = acpiDirectChild(node, named: segment) else { return nil }
      node = next
    }
    return node
  }

  /// A namespace object reference as ACPI package elements carry it,
  /// including the interpreter's forward-reference form. Method-local,
  /// argument, indexed and byte references cannot name firmware topology.
  func acpiPackageObjectNode(_ value: AcpiValue) -> AcpiNodeID? {
    guard case .reference(let reference) = value else { return nil }
    switch reference {
    case .node(let node): return path(of: node) == nil ? nil : node
    case .unresolved(let path, let scope): return acpiResolveEncodedName(path.bytes, from: scope)
    case .local(_, _), .argument(_, _), .element(_, _), .byte(_, _): return nil
    }
  }

  /// The object named `name` declared directly under `node`. A lookup by one
  /// name also searches the enclosing scopes, which would hand a processor
  /// its container's object; only the node's own counts here.
  func ownObject(_ node: AcpiNodeID, _ name: [UInt8]) -> AcpiNodeID? {
    guard let found = lookup(name, from: node), parent(of: found) == node else { return nil }
    return found
  }

  /// Evaluates the node's own object `name`. A name in a package that refers
  /// to a data object is read through.
  mutating func ownValue(_ node: AcpiNodeID, _ name: [UInt8]) -> AcpiOwnObject {
    guard let object = ownObject(node, name) else { return .absent }
    guard case .success(let value) = evaluate(object), let plain = plain(value) else {
      return .failed
    }
    return .value(plain)
  }

  /// A value with a reference to a named data object replaced by that
  /// object's value, as ACPICA hands a package element back. Nil when the
  /// reference cannot be read.
  mutating func plain(_ value: AcpiValue) -> AcpiValue? {
    let node: AcpiNodeID
    switch value {
    case .reference(.node(let resolved)): node = resolved
    case .reference(.unresolved(let path, let scope)):
      guard let resolved = acpiResolveEncodedName(path.bytes, from: scope) else { return nil }
      node = resolved
    default: return value
    }
    switch kind(of: node) {
    case .integer?, .string?, .buffer?, .package?:
      guard case .success(let named) = evaluate(node) else { return nil }
      return named
    default: return nil
    }
  }

  /// Whether the device claims `identifier` as its hardware ID or one
  /// compatible ID. `_HID` and `_CID` carry either a string or ACPI's
  /// compressed EISA integer; `_CID` may instead be a package of those
  /// values. Package elements that reference named strings or integers are
  /// read through exactly as other ACPI package evidence is.
  mutating func hardwareIdentifier(of node: AcpiNodeID, is identifier: [UInt8]) -> Bool {
    if case .value(let hid) = ownValue(node, acpiName("_HID")),
      acpiPowerIdentifierText(hid) == identifier
    {
      return true
    }
    guard case .value(let cid) = ownValue(node, acpiName("_CID")) else { return false }
    switch cid {
    case .package(let package):
      for element in package.elements {
        guard let plain = plain(element), acpiPowerIdentifierText(plain) == identifier
        else { continue }
        return true
      }
      return false
    default: return acpiPowerIdentifierText(cid) == identifier
    }
  }

  /// Every scope, device, processor and thermal zone of the namespace that
  /// `wanted` accepts, in tree order. Only scopes and devices are entered.
  func namespaceObjects(where wanted: (AcpiNodeKind) -> Bool) -> [AcpiNodeID] {
    var found: [AcpiNodeID] = []
    var node = root
    while true {
      var enter = node == root
      if let kind = kind(of: node) {
        if node != root, wanted(kind) { found.append(node) }
        if kind == .scope || kind == .device { enter = true }
      }
      if enter, let child = firstChild(of: node) {
        node = child
        continue
      }
      while true {
        if node == root { return found }
        if let sibling = nextSibling(of: node) {
          node = sibling
          break
        }
        guard let up = parent(of: node) else { return found }
        node = up
      }
    }
  }
}

private let processorDevice = acpiName("ACPI0007")

extension AcpiInterpreter {
  /// The namespace node of each kernel CPU, in the order of `uids` (each
  /// CPU's ACPI processor UID from the MADT): the one `Processor` object, or
  /// device whose `_HID` is `ACPI0007`, whose own `_UID` is that integer.
  /// Nil when a UID is named twice or a CPU has no such object or two. The
  /// namespace is walked once.
  mutating func processorNodes(_ uids: [UInt64]) -> [AcpiNodeID]? {
    var cpuOfUID: [UInt64: Int] = [:]
    cpuOfUID.reserveCapacity(uids.count)
    for (cpu, uid) in uids.enumerated() {
      guard cpuOfUID.updateValue(cpu, forKey: uid) == nil else { return nil }
    }
    var nodes = [AcpiNodeID?](repeating: nil, count: uids.count)
    let candidates = namespaceObjects { $0 == .processor || $0 == .device }
    for candidate in candidates {
      guard case .value(.integer(let uid)) = ownValue(candidate, acpiName("_UID")),
        let cpu = cpuOfUID[uid]
      else { continue }
      if kind(of: candidate) == .device {
        guard hardwareIdentifier(of: candidate, is: processorDevice) else { continue }
      }
      guard nodes[cpu] == nil else { return nil }
      nodes[cpu] = candidate
    }
    var found: [AcpiNodeID] = []
    found.reserveCapacity(uids.count)
    for node in nodes {
      guard let node else { return nil }
      found.append(node)
    }
    return found
  }
}

/// A Generic Register Descriptor (ACPI 6.5 §6.4.3.7) as `_CST` and `_LPI`
/// carry it in a Buffer.
struct AcpiRegister: Equatable {
  let space: UInt8
  let bitWidth: UInt8
  let bitOffset: UInt8
  let accessSize: UInt8
  let address: UInt64

  static let systemIO: UInt8 = 1
  static let functionalFixedHardware: UInt8 = 0x7f

  init?(_ bytes: [UInt8]) {
    // Tag 0x82, length 12, then the five fields; an end tag may follow.
    guard bytes.count >= 15, bytes[0] == 0x82, bytes[1] == 12, bytes[2] == 0 else { return nil }
    space = bytes[3]
    bitWidth = bytes[4]
    bitOffset = bytes[5]
    accessSize = bytes[6]
    var address: UInt64 = 0
    for index in 0..<8 { address |= UInt64(bytes[7 + index]) << (8 * UInt64(index)) }
    self.address = address
  }
}

/// The address identity ACPI's `_CST` uniqueness rule compares. Bit width,
/// bit offset and access size describe how the register is accessed; they do
/// not make a different register address.
struct AcpiCStateRegisterAddress: Hashable {
  let space: UInt8
  let address: UInt64

  init(_ register: AcpiRegister) {
    space = register.space
    address = register.address
  }
}

func acpiUInt32(_ value: AcpiValue) -> UInt32? {
  guard case .integer(let integer) = value, integer <= UInt64(UInt32.max) else { return nil }
  return UInt32(integer)
}
