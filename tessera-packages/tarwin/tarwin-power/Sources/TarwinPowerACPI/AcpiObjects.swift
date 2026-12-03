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

func acpiName(_ text: StaticString) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(text.utf8CodeUnitCount)
  for index in 0..<text.utf8CodeUnitCount { bytes.append(text.utf8Start[index]) }
  return bytes
}

extension AcpiInterpreter {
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
    guard case .reference(.node(let node)) = value else { return value }
    switch kind(of: node) {
    case .integer?, .string?, .buffer?, .package?:
      guard case .success(let named) = evaluate(node) else { return nil }
      return named
    default: return nil
    }
  }

  /// Whether the device's `_HID` is the string `identifier`.
  mutating func hardwareIdentifier(of node: AcpiNodeID, is identifier: [UInt8]) -> Bool {
    guard case .value(.string(let text)) = ownValue(node, acpiName("_HID")) else { return false }
    return text.bytes == identifier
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

/// A Generic Register Descriptor (ACPI 6.5 §6.4.3.7) as `_CST` and `_LPI`
/// carry it in a Buffer.
struct AcpiRegister: Equatable {
  let space: UInt8
  let bitWidth: UInt8
  let bitOffset: UInt8
  let address: UInt64

  static let systemIO: UInt8 = 1
  static let functionalFixedHardware: UInt8 = 0x7f

  init?(_ bytes: [UInt8]) {
    // Tag 0x82, length 12, then the five fields; an end tag may follow.
    guard bytes.count >= 15, bytes[0] == 0x82, bytes[1] == 12, bytes[2] == 0 else { return nil }
    space = bytes[3]
    bitWidth = bytes[4]
    bitOffset = bytes[5]
    var address: UInt64 = 0
    for index in 0..<8 { address |= UInt64(bytes[7 + index]) << (8 * UInt64(index)) }
    self.address = address
  }
}

func acpiUInt32(_ value: AcpiValue) -> UInt32? {
  guard case .integer(let integer) = value, integer <= UInt64(UInt32.max) else { return nil }
  return UInt32(integer)
}
