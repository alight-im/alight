// Bounded, caller-owned storage. Implementations keep the accessible extent
// stable throughout a borrow. Kernel callers must pin mappings before use.
public protocol ByteSource {
  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64
  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8
}

public protocol ByteBuffer: ByteSource {
  @_semantics("tarwin.context.any")
  mutating func putByte(_ offset: UInt64, value: UInt8)
}

/// A fixed-width little-endian word within an already checked record in a
/// pinned source. The byte at the lowest address is the word's lowest lane.
@_semantics("tarwin.context.any")
public func little<S: ByteSource>(_ src: S, at: UInt64, bytes: UInt64) -> UInt64 {
  precondition(bytes <= 8 && at <= src.byteCount() && bytes <= src.byteCount() - at)
  var value: UInt64 = 0
  for i in 0..<bytes { value |= UInt64(src.byteAt(at + i)) << (8 * i) }
  return value
}

/// A fixed-width big-endian word within an already checked record in a
/// pinned source. The byte at the lowest address is the word's highest lane.
/// Firmware and device formats keep their own byte order independent of the
/// processor running the kernel, so this is not conditional on the target.
@_semantics("tarwin.context.any")
public func big<S: ByteSource>(_ src: S, at: UInt64, bytes: UInt64) -> UInt64 {
  precondition(bytes <= 8 && at <= src.byteCount() && bytes <= src.byteCount() - at)
  var value: UInt64 = 0
  for i in 0..<bytes { value |= UInt64(src.byteAt(at + i)) << (8 * (bytes - 1 - i)) }
  return value
}

/// Write a fixed-width little-endian word inside an already checked record.
/// The value must fit in exactly `bytes` lanes: silently truncating a field
/// at a trust boundary would write a different record than the caller proved.
@_semantics("tarwin.context.any")
public func writeLittle<B: ByteBuffer>(
  _ dst: inout B, at: UInt64, bytes: UInt64, value: UInt64
) {
  precondition(bytes <= 8 && at <= dst.byteCount() && bytes <= dst.byteCount() - at)
  precondition(bytes == 8 || value >> (bytes * 8) == 0)
  for i in 0..<bytes {
    dst.putByte(at + i, value: UInt8((value >> (8 * i)) & 0xff))
  }
}

/// Write a fixed-width big-endian word inside an already checked record,
/// with the byte at the lowest address forming the word's highest lane. The
/// value must fit in exactly `bytes` lanes for the same reason as
/// `writeLittle`.
@_semantics("tarwin.context.any")
public func writeBig<B: ByteBuffer>(
  _ dst: inout B, at: UInt64, bytes: UInt64, value: UInt64
) {
  precondition(bytes <= 8 && at <= dst.byteCount() && bytes <= dst.byteCount() - at)
  precondition(bytes == 8 || value >> (bytes * 8) == 0)
  for i in 0..<bytes {
    dst.putByte(at + i, value: UInt8((value >> (8 * (bytes - 1 - i))) & 0xff))
  }
}
