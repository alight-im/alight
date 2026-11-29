/// A trusted process-key signer for AArch64 storage-form code pointers.
public protocol StoragePointerSigner {
  /// Sign the validated target with the supplied storage modifier and process IA key.
  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64?
}

func relocationExtent(_ base: UnsafeRawPointer?, _ count: Int) -> Range<UInt>? {
  guard count >= 0 else { return nil }
  if count == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(count) <= UInt.max - start else { return nil }
  return start..<start + UInt(count)
}

func disjointRelocationInput(
  _ input: UnsafeRawBufferPointer, memory: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let inputRange = relocationExtent(input.baseAddress, input.count),
    let memoryRange = relocationExtent(UnsafeRawPointer(memory.baseAddress), memory.count)
  else { return false }
  return !inputRange.overlaps(memoryRange)
}

/// Sign validated authenticated relative relocations for AArch64.
///
/// The caller authenticates the image and its records, validates all targets,
/// tags and cross-table destination overlaps, and keeps the same image,
/// section and process IA key stable. `memory` is the exclusive staged image,
/// with the original validated target words intact in all relocation slots;
/// `scratch` is exclusive private storage and is discarded on failure.
/// The signer must use the target process's IA key and must not mutate these
/// buffers. No image bytes are written unless every validation and signature
/// succeeds. The result is not executable authority or a RELRO seal.
@unsafe public func applyArmAuthenticatedRelocations<S: StoragePointerSigner>(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  memory: UnsafeMutableRawBufferPointer, imageBase: UInt64,
  scratch: UnsafeMutableRawBufferPointer, signer: inout S
) -> Bool {
  let table = directory[.authenticated]
  let count = Int(table.count)
  guard imageBase & 7 == 0, table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    table.bytes.count == count * 12, scratch.count >= count * 8,
    let sectionRange = relocationExtent(section.baseAddress, section.count),
    let memoryRange = relocationExtent(UnsafeRawPointer(memory.baseAddress), memory.count),
    let scratchRange = relocationExtent(UnsafeRawPointer(scratch.baseAddress), count * 8),
    !sectionRange.overlaps(memoryRange), !scratchRange.overlaps(memoryRange),
    !scratchRange.overlaps(sectionRange)
  else { return false }
  let reader = ELFReader(bytes: section)
  for i in 0..<count {
    let record = table.bytes.lowerBound + i * 12
    let slot = reader.u64(record)
    let tag = reader.u32(record + 8)
    guard WireCursor.functionTag(tag), slot & 7 == 0,
      imageContains(UInt64(memory.count), slot, 8), slot <= UInt64.max - imageBase
    else { return false }
    let target = UInt64(littleEndian: memory.loadUnaligned(fromByteOffset: Int(slot), as: UInt64.self))
    guard target <= UInt64.max - imageBase else { return false }
  }
  for i in 0..<count {
    let record = table.bytes.lowerBound + i * 12
    let slot = reader.u64(record)
    let tag = reader.u32(record + 8)
    let target = UInt64(littleEndian: memory.loadUnaligned(fromByteOffset: Int(slot), as: UInt64.self))
    let address = imageBase + slot
    let modifier = (address & 0x0000_ffff_ffff_ffff) | (UInt64(tag & 0xffff) << 48)
    guard let signed = signer.sign(target: imageBase + target, modifier: modifier) else { return false }
    for byte in 0..<8 { scratch[i * 8 + byte] = UInt8(truncatingIfNeeded: signed >> (byte * 8)) }
  }
  for i in 0..<count {
    let slot = Int(reader.u64(table.bytes.lowerBound + i * 12))
    for byte in 0..<8 { memory[slot + byte] = scratch[i * 8 + byte] }
  }
  return true
}
