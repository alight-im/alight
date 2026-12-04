/// The memory a device can see. Implementations pin and translate guest
/// memory outside the device model; the model itself asks only for the exact
/// bytes the emulated device would read or write.
///
/// Reads and writes are synchronous because virtio device-visible ordering
/// is synchronous: a queue request either has happened at its used-ring
/// publication or has not. Host-side concurrency belongs behind the memory
/// implementation, not in this contract.
public protocol VirtioMemory: Sendable {
  /// Copy exactly `count` bytes starting at a guest address. Implementations
  /// must fail rather than inventing bytes for an unmapped or partial span.
  func readBytes(at address: UInt64, count: Int) throws -> [UInt8]

  /// Write all bytes starting at a guest address. Implementations must make
  /// the write atomic to their caller or fail before changing any byte.
  func writeBytes(at address: UInt64, bytes: [UInt8]) throws
}

public enum VirtioMemoryError: Error, Equatable, Sendable {
  case invalidAddress
  case negativeCount
}

extension VirtioMemory {
  public func readUInt8(at address: UInt64) throws -> UInt8 {
    try readBytes(at: address, count: 1)[0]
  }

  public func readUInt16(at address: UInt64) throws -> UInt16 {
    le16(try readBytes(at: address, count: 2)[...])
  }

  public func readUInt32(at address: UInt64) throws -> UInt32 {
    le32(try readBytes(at: address, count: 4)[...])
  }

  public func readUInt64(at address: UInt64) throws -> UInt64 {
    le64(try readBytes(at: address, count: 8)[...])
  }

  public func writeUInt16(at address: UInt64, value: UInt16) throws {
    try writeBytes(at: address, bytes: bytesLE16(value))
  }

  public func writeUInt32(at address: UInt64, value: UInt32) throws {
    try writeBytes(at: address, bytes: bytesLE32(value))
  }

  public func writeUInt64(at address: UInt64, value: UInt64) throws {
    try writeBytes(at: address, bytes: bytesLE64(value))
  }
}

/// A byte-array memory implementation used by simulations and conformance
/// tests. It is intentionally part of the library rather than the test
/// target: device models are often hosted inside tests of other packages,
/// and an exact little guest RAM is the least they need.
public final class ByteMemory: VirtioMemory, @unchecked Sendable {
  public private(set) var bytes: [UInt8]
  public let base: UInt64

  public init(base: UInt64 = 0, size: Int) {
    precondition(size >= 0)
    self.base = base
    bytes = [UInt8](repeating: 0, count: size)
  }

  public init(base: UInt64 = 0, bytes: [UInt8]) {
    self.base = base
    self.bytes = bytes
  }

  public var end: UInt64 { base + UInt64(bytes.count) }

  private func indices(at address: UInt64, count: Int) -> Range<Int>? {
    guard count >= 0, address >= base else { return nil }
    let offset64 = address - base
    guard offset64 <= UInt64(bytes.count), UInt64(count) <= UInt64(bytes.count) - offset64,
      offset64 <= UInt64(Int.max), count <= Int.max
    else { return nil }
    let offset = Int(offset64)
    return offset..<(offset + count)
  }

  public func readBytes(at address: UInt64, count: Int) throws -> [UInt8] {
    guard let range = indices(at: address, count: count) else {
      throw VirtioMemoryError.invalidAddress
    }
    return Array(bytes[range])
  }

  public func writeBytes(at address: UInt64, bytes newBytes: [UInt8]) throws {
    guard let range = indices(at: address, count: newBytes.count) else {
      throw VirtioMemoryError.invalidAddress
    }
    bytes.replaceSubrange(range, with: newBytes)
  }

  public func place(_ value: [UInt8], at address: UInt64) throws {
    try writeBytes(at: address, bytes: value)
  }
}
