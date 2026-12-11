public enum VirtioChainDataError: Error, Equatable, Sendable {
  case readableLengthOverflow
  case writableLengthOverflow
  case writeLengthExceedsWritableBuffers
  case segmentLengthOverflow
}

private func gatherReadableSegments(
  readableBytes: UInt64, segments: [VirtioDescriptorSegment], memory: any VirtioMemory
) throws -> [UInt8] {
  guard readableBytes <= UInt64(Int.max) else {
    throw VirtioChainDataError.readableLengthOverflow
  }
  var output: [UInt8] = []
  output.reserveCapacity(Int(readableBytes))
  for segment in segments where !segment.writable {
    guard segment.length <= UInt64(Int.max) else {
      throw VirtioChainDataError.segmentLengthOverflow
    }
    output += try memory.readBytes(at: segment.address, count: Int(segment.length))
  }
  return output
}

/// Concatenate the device-readable payload of a split-ring chain. This copies
/// exactly the bytes the device model is about to interpret; it never scans
/// memory outside the descriptor chain.
public func gatherReadableBytes(
  _ chain: VirtioDescriptorChain, memory: any VirtioMemory
) throws -> [UInt8] {
  try gatherReadableSegments(
    readableBytes: chain.readableBytes, segments: chain.segments, memory: memory)
}

/// Concatenate the device-readable payload of a packed-ring buffer list,
/// under the same exact-span rules as a split-ring chain.
public func gatherReadableBytes(
  _ chain: PackedVirtqueueChain, memory: any VirtioMemory
) throws -> [UInt8] {
  try gatherReadableSegments(
    readableBytes: chain.readableBytes, segments: chain.segments, memory: memory)
}

private func writeWritableSegments(
  _ bytes: [UInt8], at streamOffset: UInt64, writableBytes: UInt64,
  segments: [VirtioDescriptorSegment], memory: any VirtioMemory
) throws {
  guard writableBytes <= UInt64(Int.max) else {
    throw VirtioChainDataError.writableLengthOverflow
  }
  guard streamOffset <= writableBytes,
    UInt64(bytes.count) <= writableBytes - streamOffset
  else { throw VirtioChainDataError.writeLengthExceedsWritableBuffers }
  var skip = streamOffset
  var offset = 0
  for segment in segments where segment.writable {
    if skip >= segment.length {
      skip -= segment.length
      continue
    }
    guard segment.length <= UInt64(Int.max) else {
      throw VirtioChainDataError.segmentLengthOverflow
    }
    let length = min(Int(segment.length - skip), bytes.count - offset)
    if length != 0 {
      try memory.writeBytes(
        at: segment.address + skip, bytes: Array(bytes[offset..<(offset + length)]))
      offset += length
      if offset == bytes.count { return }
    }
    skip = 0
  }
  guard offset == bytes.count else {
    throw VirtioChainDataError.writeLengthExceedsWritableBuffers
  }
}

/// Write bytes into a split-ring chain's device-writable descriptors in
/// descriptor order. The caller supplies exactly the used length it will
/// publish; if it does not fit, no write is made and the chain is left for
/// the caller's protocol-violation handling.
public func scatterWritableBytes(
  _ bytes: [UInt8], into chain: VirtioDescriptorChain, memory: any VirtioMemory
) throws {
  try writeWritableBytes(bytes, at: 0, into: chain, memory: memory)
}

/// Write bytes into a packed-ring buffer list's device-writable descriptors
/// in descriptor order, under the same exact-fit rules as a split-ring chain.
public func scatterWritableBytes(
  _ bytes: [UInt8], into chain: PackedVirtqueueChain, memory: any VirtioMemory
) throws {
  try writeWritableBytes(bytes, at: 0, into: chain, memory: memory)
}

/// Write bytes into the logical writable stream of a split-ring chain at a
/// stream offset. Bytes that would pass the end of the stream are an error
/// before any byte is written.
public func writeWritableBytes(
  _ bytes: [UInt8], at streamOffset: UInt64,
  into chain: VirtioDescriptorChain, memory: any VirtioMemory
) throws {
  try writeWritableSegments(
    bytes, at: streamOffset, writableBytes: chain.writableBytes,
    segments: chain.segments, memory: memory)
}

/// Write bytes into the logical writable stream of a packed-ring buffer list
/// at a stream offset, with the same all-or-error behavior as a split-ring
/// chain.
public func writeWritableBytes(
  _ bytes: [UInt8], at streamOffset: UInt64,
  into chain: PackedVirtqueueChain, memory: any VirtioMemory
) throws {
  try writeWritableSegments(
    bytes, at: streamOffset, writableBytes: chain.writableBytes,
    segments: chain.segments, memory: memory)
}
