// The system image delta of Tarwin §29.1: the namespace changes that turn one
// immutable TRFS system snapshot into the next. Unchanged files are never
// named; the new snapshot shares them with its base by reference. Decision
// UP-003 fixes this little-endian stream.
//
// Header (80 bytes): magic `54 44 4C 54` ("TDLT"), `u8` revision 1, three zero
// bytes, `u64` operation count, base root (32 bytes), target root (32 bytes).
//
// Operation: `u8` kind, `u8` zero, `u16` path length, `u32` zero, `u64`
// payload length, the path, the payload, then zeros to an 8-byte boundary.

public let systemDeltaHeaderBytes = 80

public enum SystemDeltaKind: UInt8, Sendable {
  /// Create a directory; no payload.
  case makeDirectory = 1
  /// Create or replace a regular file with the payload.
  case putFile = 2
  /// Create or replace a symbolic link whose target is the payload.
  case putLink = 3
  /// Remove a file, link or empty directory; no payload.
  case remove = 4
}

public struct SystemDeltaOperation {
  public let kind: SystemDeltaKind
  /// A relative path of TRFS names separated by `/`.
  public let path: UnsafeRawBufferPointer
  public let payload: UnsafeRawBufferPointer
}

/// TRFS name rules applied to every component: 1...255 bytes, no byte below
/// 32, not `.` or `..`; the whole path is relative and at most 4096 bytes.
func validDeltaPath(_ path: UnsafeRawBufferPointer) -> Bool {
  guard !path.isEmpty, path.count <= 4096 else { return false }
  var length = 0
  var dots = 0
  for i in 0...path.count {
    if i == path.count || path[i] == 0x2f {
      guard length >= 1, length <= 255, !(dots == length && length <= 2) else { return false }
      length = 0
      dots = 0
      continue
    }
    guard path[i] >= 32 else { return false }
    if path[i] == 0x2e { dots += 1 }
    length += 1
  }
  return true
}

/// A validated view of a delta's bytes. Construction walks the whole stream,
/// so a delta that would fail halfway never starts changing a snapshot.
public struct SystemDelta {
  let bytes: UnsafeRawBufferPointer
  public let operationCount: UInt64
  public let baseRoot: Digest256
  public let targetRoot: Digest256

  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= systemDeltaHeaderBytes,
      bytes[0] == 0x54, bytes[1] == 0x44, bytes[2] == 0x4c, bytes[3] == 0x54,
      bytes[4] == 1, bytes[5] == 0, bytes[6] == 0, bytes[7] == 0
    else { return nil }
    self.bytes = bytes
    operationCount = littleWord(bytes, at: 8, count: 8)
    baseRoot = Digest256(bytes, at: 16)
    targetRoot = Digest256(bytes, at: 48)
    guard !baseRoot.isZero, !targetRoot.isZero, baseRoot != targetRoot, operationCount != 0
    else { return nil }
    var cursor = systemDeltaHeaderBytes
    var seen: UInt64 = 0
    while cursor < bytes.count {
      guard seen < operationCount, SystemDelta.operation(bytes, at: &cursor) != nil
      else { return nil }
      seen += 1
    }
    guard seen == operationCount else { return nil }
  }

  /// Decode the operation at `cursor` and advance past it; nil when malformed.
  static func operation(
    _ bytes: UnsafeRawBufferPointer, at cursor: inout Int
  ) -> SystemDeltaOperation? {
    guard bytes.count - cursor >= 16, let kind = SystemDeltaKind(rawValue: bytes[cursor]),
      bytes[cursor + 1] == 0, littleWord(bytes, at: cursor + 4, count: 4) == 0
    else { return nil }
    let pathLength = Int(littleWord(bytes, at: cursor + 2, count: 2))
    let payloadLength = littleWord(bytes, at: cursor + 8, count: 8)
    let remaining = UInt64(bytes.count - cursor - 16)
    guard UInt64(pathLength) <= remaining, payloadLength <= remaining - UInt64(pathLength)
    else { return nil }
    let pathStart = cursor + 16
    let payloadStart = pathStart + pathLength
    let end = payloadStart + Int(payloadLength)
    let padded = (end + 7) & ~7
    guard padded <= bytes.count else { return nil }
    for i in end..<padded where bytes[i] != 0 { return nil }
    let path = UnsafeRawBufferPointer(rebasing: bytes[pathStart..<payloadStart])
    guard validDeltaPath(path) else { return nil }
    switch kind {
    case .makeDirectory, .remove:
      guard payloadLength == 0 else { return nil }
    case .putLink:
      guard payloadLength >= 1, payloadLength <= 4096 else { return nil }
    case .putFile:
      break
    }
    cursor = padded
    return SystemDeltaOperation(
      kind: kind, path: path,
      payload: UnsafeRawBufferPointer(rebasing: bytes[payloadStart..<end]))
  }

  /// Visit the operations in order until `body` returns false; returns
  /// whether every operation was visited and accepted.
  public func forEachOperation(_ body: (SystemDeltaOperation) -> Bool) -> Bool {
    var cursor = systemDeltaHeaderBytes
    while cursor < bytes.count {
      guard let operation = SystemDelta.operation(bytes, at: &cursor), body(operation)
      else { return false }
    }
    return true
  }
}

/// Writes a delta stream into caller-owned bytes; used by the release
/// pipeline's packer and by tests. Every append validates what the reader
/// will validate.
public struct SystemDeltaWriter {
  let output: UnsafeMutableRawBufferPointer
  public private(set) var used: Int
  var operations: UInt64

  public init?(output: UnsafeMutableRawBufferPointer, baseRoot: Digest256, targetRoot: Digest256) {
    guard output.count >= systemDeltaHeaderBytes, !baseRoot.isZero, !targetRoot.isZero,
      baseRoot != targetRoot
    else { return nil }
    self.output = output
    for i in 0..<systemDeltaHeaderBytes { output[i] = 0 }
    output[0] = 0x54
    output[1] = 0x44
    output[2] = 0x4c
    output[3] = 0x54
    output[4] = 1
    baseRoot.write(into: output, at: 16)
    targetRoot.write(into: output, at: 48)
    used = systemDeltaHeaderBytes
    operations = 0
  }

  public mutating func append(
    _ kind: SystemDeltaKind, path: UnsafeRawBufferPointer,
    payload: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
  ) -> Bool {
    guard validDeltaPath(path) else { return false }
    switch kind {
    case .makeDirectory, .remove: guard payload.isEmpty else { return false }
    case .putLink: guard payload.count >= 1, payload.count <= 4096 else { return false }
    case .putFile: break
    }
    let end = used + 16 + path.count + payload.count
    let padded = (end + 7) & ~7
    guard padded <= output.count else { return false }
    for i in used..<padded { output[i] = 0 }
    output[used] = kind.rawValue
    putLittle(output, at: used + 2, count: 2, value: UInt64(path.count))
    putLittle(output, at: used + 8, count: 8, value: UInt64(payload.count))
    for i in 0..<path.count { output[used + 16 + i] = path[i] }
    for i in 0..<payload.count { output[used + 16 + path.count + i] = payload[i] }
    used = padded
    operations += 1
    putLittle(output, at: 8, count: 8, value: operations)
    return true
  }
}
