/// An independently checked runtime entry and its authoritative function tag.
public struct ResolvedArmRuntimeBinding: Sendable {
  public let identifier: UInt16
  public let address: UInt64
  public let typeTag: UInt32

  public init(identifier: UInt16, address: UInt64, typeTag: UInt32) {
    self.identifier = identifier
    self.address = address
    self.typeTag = typeTag
  }
}

/// Sign and install independently resolved AArch64 runtime entries.
///
/// The caller authenticates and validates the image and all destination
/// overlaps, checks each runtime entry's target, ABI and tag against trusted
/// runtime policy, and holds `section`, `bindings`, the process IA key and
/// all buffers stable. The signer may not mutate the buffers. Scratch is
/// private and discarded on failure. Failure leaves the image unchanged.
@unsafe public func applyArmRuntimeBindings<S: StoragePointerSigner>(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, imageBase: UInt64,
  bindings: UnsafeBufferPointer<ResolvedArmRuntimeBinding>, scratch: UnsafeMutableRawBufferPointer,
  signer: inout S
) -> Bool {
  let table = directory[.runtime]
  let count = Int(table.count)
  let bindingStride = MemoryLayout<ResolvedArmRuntimeBinding>.stride
  guard imageBase & 7 == 0, table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    table.bytes.count == count * 10, bindings.count == count, scratch.count >= count * 8,
    count <= Int.max / bindingStride,
    let sectionRange = relocationExtent(section.baseAddress, section.count),
    let bindingRange = relocationExtent(UnsafeRawPointer(bindings.baseAddress), count * bindingStride),
    let memoryRange = relocationExtent(UnsafeRawPointer(memory.baseAddress), memory.count),
    let scratchRange = relocationExtent(UnsafeRawPointer(scratch.baseAddress), count * 8),
    !sectionRange.overlaps(memoryRange), !bindingRange.overlaps(memoryRange),
    !scratchRange.overlaps(memoryRange), !scratchRange.overlaps(sectionRange),
    !scratchRange.overlaps(bindingRange)
  else { return false }
  let reader = ELFReader(bytes: section)
  for i in 0..<count {
    let record = table.bytes.lowerBound + i * 10
    let slot = reader.u64(record)
    guard slot & 7 == 0, imageContains(UInt64(memory.count), slot, 8),
      slot <= UInt64.max - imageBase, reader.u16(record + 8) == bindings[i].identifier,
      knownRuntimeIdentifier(bindings[i].identifier),
      WireCursor.functionTag(bindings[i].typeTag)
    else { return false }
  }
  for i in 0..<count {
    let slot = imageBase + reader.u64(table.bytes.lowerBound + i * 10)
    let modifier = (slot & 0x0000_ffff_ffff_ffff) | (UInt64(bindings[i].typeTag & 0xffff) << 48)
    guard let signed = signer.sign(target: bindings[i].address, modifier: modifier) else { return false }
    for byte in 0..<8 { scratch[i * 8 + byte] = UInt8(truncatingIfNeeded: signed >> (byte * 8)) }
  }
  for i in 0..<count {
    let slot = Int(reader.u64(table.bytes.lowerBound + i * 10))
    for byte in 0..<8 { memory[slot + byte] = scratch[i * 8 + byte] }
  }
  return true
}
