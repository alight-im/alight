public enum VirtioChainDataError: Error, Equatable, Sendable {
  case readableLengthOverflow
  case writableLengthOverflow
  case writeLengthExceedsWritableBuffers
  case segmentLengthOverflow
}

/// Concatenate the device-readable payload of a chain. This copies exactly
/// the bytes the device model is about to interpret; it never scans memory
/// outside the descriptor chain.
public func gatherReadableBytes(
  _ chain: VirtioDescriptorChain, memory: any VirtioMemory
) throws -> [UInt8] {
  guard chain.readableBytes <= UInt64(Int.max) else {
    throw VirtioChainDataError.readableLengthOverflow
  }
  var output: [UInt8] = []
  output.reserveCapacity(Int(chain.readableBytes))
  for segment in chain.segments where !segment.writable {
    guard segment.length <= UInt64(Int.max) else {
      throw VirtioChainDataError.segmentLengthOverflow
    }
    output += try memory.readBytes(at: segment.address, count: Int(segment.length))
  }
  return output
}

/// Write bytes into the chain's device-writable descriptors in descriptor
/// order. The caller supplies exactly the used length it will publish; if it
/// does not fit, no write is made and the chain is left for the caller's
/// protocol-violation handling.
public func scatterWritableBytes(
  _ bytes: [UInt8], into chain: VirtioDescriptorChain, memory: any VirtioMemory
) throws {
  guard chain.writableBytes <= UInt64(Int.max) else {
    throw VirtioChainDataError.writableLengthOverflow
  }
  guard UInt64(bytes.count) <= chain.writableBytes else {
    throw VirtioChainDataError.writeLengthExceedsWritableBuffers
  }
  var offset = 0
  for segment in chain.segments where segment.writable {
    guard segment.length <= UInt64(Int.max) else {
      throw VirtioChainDataError.segmentLengthOverflow
    }
    let length = min(Int(segment.length), bytes.count - offset)
    guard length != 0 else { return }
    try memory.writeBytes(
      at: segment.address, bytes: Array(bytes[offset..<(offset + length)]))
    offset += length
    if offset == bytes.count { return }
  }
}
