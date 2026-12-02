// Stable node identity derivation (DeviceKit.md section 5.1). The manager
// derives IDs; drivers and firmware supply only position and serial evidence.
// The exact byte encoding is part of the Driver API because a node's identity
// must survive reboots and must not change when unrelated implementation
// details change.

/// The system device salt. It is exactly 256 bits and nonzero. The salt is
/// persistent device state supplied by the security service; it is never
/// derived from a node or driver input.
public struct DeviceSalt: Equatable, Sendable {
  public let bytes: [UInt8]

  public init?(_ bytes: [UInt8]) {
    guard bytes.count == 32, bytes.contains(where: { $0 != 0 }) else { return nil }
    self.bytes = bytes
  }
}

public enum StableNodeIdentityRejection: Error, Equatable, Sendable {
  case emptyBusPath
  case oversizedBusPath
  case zeroParentStableID
  case emptyBusLocalAddress
  case oversizedBusLocalAddress
  case oversizedSerial
  /// A cryptographically impossible-in-practice zero 128-bit truncation. Zero
  /// is reserved by the registry and must never be minted as an identity.
  case zeroDerivedIdentity
}

/// Canonical bounds of the identity evidence. These are bounds on the opaque
/// bytes after the bus driver has encoded position and serial, not on any
/// human-readable representation.
public enum StableNodeIdentityLimits {
  public static let busPathBytes = 512
  public static let busLocalAddressBytes = 256
  public static let serialBytes = 256
}

private func appendUInt16LE(_ value: Int, into output: inout [UInt8]) {
  output.append(UInt8(truncatingIfNeeded: value))
  output.append(UInt8(truncatingIfNeeded: value >> 8))
}

private func appendUInt64LE(_ value: UInt64, into output: inout [UInt8]) {
  for shift in stride(from: 0, through: 56, by: 8) {
    output.append(UInt8(truncatingIfNeeded: value >> shift))
  }
}

private func appendEvidence(_ bytes: [UInt8], into output: inout [UInt8]) {
  appendUInt16LE(bytes.count, into: &output)
  output.append(contentsOf: bytes)
}

private func identity(fromDigest digest: StableIdentityBlakeCv) -> StableNodeID? {
  // BLAKE3 serializes each output word little-endian. The first sixteen
  // output bytes are therefore these four words in ascending word order.
  let high = UInt64(digest.w0) | UInt64(digest.w1) << 32
  let low = UInt64(digest.w2) | UInt64(digest.w3) << 32
  guard high != 0 || low != 0 else { return nil }
  return StableNodeID(high: high, low: low)
}

/// Derive the stable identity of a hardware-enumerated node from its
/// canonical bus path, optional serial and the device salt. `busPath` is the
/// platform's exact canonical position encoding (for example the PCI segment
/// and requester path or the device-tree node path in its canonical binary
/// form); it is never driver input.
///
/// Material encoding, all integers little-endian:
/// salt || u16 path-count || path || u16 serial-count || serial.
public func deriveHardwareStableNodeID(
  busPath: [UInt8], serial: [UInt8] = [], salt: DeviceSalt
) -> Result<StableNodeID, StableNodeIdentityRejection> {
  guard !busPath.isEmpty else { return .failure(.emptyBusPath) }
  guard busPath.count <= StableNodeIdentityLimits.busPathBytes else {
    return .failure(.oversizedBusPath)
  }
  guard serial.count <= StableNodeIdentityLimits.serialBytes else {
    return .failure(.oversizedSerial)
  }
  var material: [UInt8] = []
  material.reserveCapacity(32 + 2 + busPath.count + 2 + serial.count)
  material.append(contentsOf: salt.bytes)
  appendEvidence(busPath, into: &material)
  appendEvidence(serial, into: &material)
  guard
    let digest = stableIdentityDeriveBlake3Key(
      context: Array("Tessera DeviceKit stable hardware node identity 26.11".utf8),
      material: material),
    let identity = identity(fromDigest: digest)
  else { return .failure(.zeroDerivedIdentity) }
  return .success(identity)
}

/// Derive the stable identity of a driver-published child. The parent's
/// already salted identity is the compressed bus-path evidence specified by
/// DeviceKit section 9.1's publication model; the device salt is still an
/// independent input so the child derivation never degenerates to unkeyed
/// parent/position concatenation.
///
/// Material encoding, all integers little-endian:
/// salt || parent-high || parent-low || u16 address-count || address ||
/// u16 serial-count || serial.
public func deriveChildStableNodeID(
  parent: StableNodeID, busLocalAddress: [UInt8], serial: [UInt8] = [], salt: DeviceSalt
) -> Result<StableNodeID, StableNodeIdentityRejection> {
  guard !parent.isZero else { return .failure(.zeroParentStableID) }
  guard !busLocalAddress.isEmpty else { return .failure(.emptyBusLocalAddress) }
  guard busLocalAddress.count <= StableNodeIdentityLimits.busLocalAddressBytes else {
    return .failure(.oversizedBusLocalAddress)
  }
  guard serial.count <= StableNodeIdentityLimits.serialBytes else {
    return .failure(.oversizedSerial)
  }
  var material: [UInt8] = []
  material.reserveCapacity(32 + 16 + 2 + busLocalAddress.count + 2 + serial.count)
  material.append(contentsOf: salt.bytes)
  appendUInt64LE(parent.high, into: &material)
  appendUInt64LE(parent.low, into: &material)
  appendEvidence(busLocalAddress, into: &material)
  appendEvidence(serial, into: &material)
  guard
    let digest = stableIdentityDeriveBlake3Key(
      context: Array("Tessera DeviceKit stable child node identity 26.11".utf8),
      material: material),
    let identity = identity(fromDigest: digest)
  else { return .failure(.zeroDerivedIdentity) }
  return .success(identity)
}

/// The derivation the manager performs for one validated `publish` request.
/// Publication authority and registry insertion remain separate checks; this
/// function only turns the description's position/serial evidence into the
/// node's stable identity.
public func derivePublishedStableNodeID(
  parent: StableNodeID, description: NodeDescriptionInput, salt: DeviceSalt
) -> Result<StableNodeID, StableNodeIdentityRejection> {
  deriveChildStableNodeID(
    parent: parent, busLocalAddress: description.busLocalAddress,
    serial: description.serial, salt: salt)
}
