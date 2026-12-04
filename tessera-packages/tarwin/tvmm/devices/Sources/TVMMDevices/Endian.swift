// Little-endian access for virtio data structures. Every number in the
// virtio transport and in every modern device structure is little-endian,
// independent of the guest CPU's native byte order.

@inline(__always) public func le16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
  precondition(bytes.count >= 2)
  return UInt16(bytes[bytes.startIndex]) | UInt16(bytes[bytes.startIndex + 1]) << 8
}

@inline(__always) public func le32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
  precondition(bytes.count >= 4)
  var value: UInt32 = 0
  for index in 0..<4 { value |= UInt32(bytes[bytes.startIndex + index]) << UInt32(index * 8) }
  return value
}

@inline(__always) public func le64(_ bytes: ArraySlice<UInt8>) -> UInt64 {
  precondition(bytes.count >= 8)
  var value: UInt64 = 0
  for index in 0..<8 { value |= UInt64(bytes[bytes.startIndex + index]) << UInt64(index * 8) }
  return value
}

@inline(__always) public func bytesLE16(_ value: UInt16) -> [UInt8] {
  [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
}

@inline(__always) public func bytesLE32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24),
  ]
}

@inline(__always) public func bytesLE64(_ value: UInt64) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24),
    UInt8(truncatingIfNeeded: value >> 32), UInt8(truncatingIfNeeded: value >> 40),
    UInt8(truncatingIfNeeded: value >> 48), UInt8(truncatingIfNeeded: value >> 56),
  ]
}

@inline(__always) public func aligned(_ address: UInt64, _ alignment: UInt64) -> Bool {
  alignment != 0 && (alignment & (alignment - 1)) == 0 && address & (alignment - 1) == 0
}

/// True when the half-open span `[address, address + length)` does not wrap
/// the guest address space. A zero-length span is valid at any representable
/// address, including the end of memory; no byte is accessed from it.
@inline(__always) public func validSpan(_ address: UInt64, _ length: UInt64) -> Bool {
  length == 0 || length - 1 <= UInt64.max - address
}
