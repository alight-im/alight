// Flattened device-tree encoding (DTSpec v0.4, version 17) for tvmm's
// firmware images. The writer is deliberately value based: a machine is a
// typed tree in host memory, while the guest receives only this immutable
// big-endian byte encoding. TarwinBoot's parser validates the inverse path in
// tests; no host object layout is shared with the guest.

public struct FdtMemoryReservation: Equatable, Sendable {
  public let base: UInt64
  public let length: UInt64

  public init(base: UInt64, length: UInt64) {
    self.base = base
    self.length = length
  }
}

public struct FdtProperty: Equatable, Sendable {
  public let name: String
  public let value: [UInt8]

  public init(name: String, value: [UInt8]) {
    self.name = name
    self.value = value
  }
}

public struct FdtNode: Equatable, Sendable {
  public let name: String
  public let properties: [FdtProperty]
  public let children: [FdtNode]

  public init(name: String, properties: [FdtProperty] = [], children: [FdtNode] = []) {
    self.name = name
    self.properties = properties
    self.children = children
  }
}

private func fdtExtentValid(_ base: UInt64, _ length: UInt64) -> Bool {
  length != 0 && length <= UInt64(0xffff_ffff_ffff_ffff) - base
}

private func fdtNameValid(_ name: String, root: Bool) -> Bool {
  if root { return name.isEmpty }
  guard !name.isEmpty, name.count <= 31 else { return false }
  for byte in name.utf8 {
    // Unit-address and property-name punctuation is printable ASCII. `/` is
    // the path separator and cannot occur inside one node or property name.
    guard byte >= 33 && byte <= 126 && byte != 47 else { return false }
  }
  return true
}

private func fdtNodeValid(_ node: FdtNode, root: Bool, depth: Int) -> Bool {
  guard depth <= 64, fdtNameValid(node.name, root: root) else { return false }
  var propertyNames = Set<String>()
  for property in node.properties {
    guard fdtNameValid(property.name, root: false), propertyNames.insert(property.name).inserted
    else { return false }
  }
  var childNames = Set<String>()
  for child in node.children {
    guard childNames.insert(child.name).inserted, fdtNodeValid(child, root: false, depth: depth + 1)
    else { return false }
  }
  return true
}

private func fdtAppend32(_ value: UInt32, to bytes: inout [UInt8]) {
  bytes.append(UInt8(truncatingIfNeeded: value >> 24))
  bytes.append(UInt8(truncatingIfNeeded: value >> 16))
  bytes.append(UInt8(truncatingIfNeeded: value >> 8))
  bytes.append(UInt8(truncatingIfNeeded: value))
}

private func fdtAppend64(_ value: UInt64, to bytes: inout [UInt8]) {
  fdtAppend32(UInt32(truncatingIfNeeded: value >> 32), to: &bytes)
  fdtAppend32(UInt32(truncatingIfNeeded: value), to: &bytes)
}

private func fdtAlign4(_ bytes: inout [UInt8]) {
  while bytes.count & 3 != 0 { bytes.append(0) }
}

private struct FdtStrings {
  var bytes: [UInt8] = []
  var offsets: [String: UInt32] = [:]

  mutating func offset(for name: String) -> UInt32? {
    if let existing = offsets[name] { return existing }
    guard bytes.count <= UInt64(UInt32.max) else { return nil }
    let offset = UInt32(bytes.count)
    for byte in name.utf8 { bytes.append(byte) }
    bytes.append(0)
    offsets[name] = offset
    return bytes.count <= UInt64(UInt32.max) ? offset : nil
  }
}

private func fdtEncodeNode(_ node: FdtNode, into bytes: inout [UInt8], strings: inout FdtStrings)
  -> Bool
{
  fdtAppend32(1, to: &bytes)  // FDT_BEGIN_NODE
  for byte in node.name.utf8 { bytes.append(byte) }
  bytes.append(0)
  fdtAlign4(&bytes)
  for property in node.properties {
    guard property.value.count <= UInt64(UInt32.max),
      let nameOffset = strings.offset(for: property.name)
    else { return false }
    fdtAppend32(3, to: &bytes)  // FDT_PROP
    fdtAppend32(UInt32(property.value.count), to: &bytes)
    fdtAppend32(nameOffset, to: &bytes)
    bytes.append(contentsOf: property.value)
    fdtAlign4(&bytes)
  }
  for child in node.children {
    guard fdtEncodeNode(child, into: &bytes, strings: &strings) else { return false }
  }
  fdtAppend32(2, to: &bytes)  // FDT_END_NODE
  return true
}

/// Encode one complete flattened tree. Memory reservations are sorted by this
/// writer but must be disjoint: a machine owning two claims to the same bytes
/// is malformed, and silently picking one ordering would hide that fault. The
/// resulting blob is deterministic for equal trees and reservation sets.
public func flattenedDeviceTree(
  root: FdtNode,
  memoryReservations: [FdtMemoryReservation] = [],
  bootCpu: UInt32 = 0
) -> [UInt8]? {
  guard fdtNodeValid(root, root: true, depth: 0) else { return nil }
  for reservation in memoryReservations {
    guard fdtExtentValid(reservation.base, reservation.length) else { return nil }
  }
  let reservations = memoryReservations.sorted { left, right in
    if left.base != right.base { return left.base < right.base }
    return left.length < right.length
  }
  var previousEnd: UInt64 = 0
  var havePrevious = false
  for reservation in reservations {
    let end = reservation.base + reservation.length
    guard !havePrevious || reservation.base >= previousEnd else { return nil }
    previousEnd = end
    havePrevious = true
  }

  var structure: [UInt8] = []
  var strings = FdtStrings()
  guard fdtEncodeNode(root, into: &structure, strings: &strings) else { return nil }
  fdtAppend32(9, to: &structure)  // FDT_END

  let reserveOffset = 40
  let structureOffset = reserveOffset + (reservations.count + 1) * 16
  let stringsOffset = structureOffset + structure.count
  let total = stringsOffset + strings.bytes.count
  guard structure.count <= UInt64(UInt32.max), strings.bytes.count <= UInt64(UInt32.max),
    total <= UInt64(UInt32.max)
  else { return nil }

  var bytes: [UInt8] = []
  bytes.reserveCapacity(total)
  fdtAppend32(0xd00d_feed, to: &bytes)
  fdtAppend32(UInt32(total), to: &bytes)
  fdtAppend32(UInt32(structureOffset), to: &bytes)
  fdtAppend32(UInt32(stringsOffset), to: &bytes)
  fdtAppend32(UInt32(reserveOffset), to: &bytes)
  fdtAppend32(17, to: &bytes)
  fdtAppend32(16, to: &bytes)
  fdtAppend32(bootCpu, to: &bytes)
  fdtAppend32(UInt32(strings.bytes.count), to: &bytes)
  fdtAppend32(UInt32(structure.count), to: &bytes)
  for reservation in reservations {
    fdtAppend64(reservation.base, to: &bytes)
    fdtAppend64(reservation.length, to: &bytes)
  }
  fdtAppend64(0, to: &bytes)
  fdtAppend64(0, to: &bytes)
  bytes.append(contentsOf: structure)
  bytes.append(contentsOf: strings.bytes)
  return bytes.count == total ? bytes : nil
}

/// Big-endian cell encoders used by machine-description builders. Keeping
/// these small writers here makes every firmware property subject to the same
/// byte-order contract instead of depending on host integer layout.
public func fdtCells(_ values: [UInt32]) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(values.count * 4)
  for value in values { fdtAppend32(value, to: &bytes) }
  return bytes
}

public func fdtString(_ value: String) -> [UInt8] {
  var bytes = Array(value.utf8)
  bytes.append(0)
  return bytes
}

public func fdtStringList(_ values: [String]) -> [UInt8] {
  var bytes: [UInt8] = []
  for value in values {
    bytes.append(contentsOf: value.utf8)
    bytes.append(0)
  }
  return bytes
}
