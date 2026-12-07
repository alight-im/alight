/// Populate a private image reservation from its validated PT_LOAD segments.
///
/// `file` must be the same immutable image that produced `image`, and must
/// not overlap the exclusive `memory`. The caller must authenticate and
/// authorize the image separately. This initializes bytes only: it does not
/// establish mappings, relocate slots, seal RELRO or grant execute permission.
///
/// Segment geometry and all file and reservation extents are checked before
/// any write. On success holes, BSS and remaining reservation bytes are zero;
/// on false the reservation is unchanged.
public func installImageSegments(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, memory: UnsafeMutableRawBufferPointer
) -> Bool {
  let headers = image.programHeaders
  guard file.count >= 64, memory.count > 0, memory.baseAddress != nil, headers.lowerBound >= 64,
    headers.upperBound <= file.count, headers.count > 0, headers.count % 56 == 0,
    let sourceRange = relocationExtent(file.baseAddress, file.count),
    let memoryRange = relocationExtent(UnsafeRawPointer(memory.baseAddress), memory.count),
    !sourceRange.overlaps(memoryRange)
  else { return false }
  let reader = ELFReader(bytes: file)
  let machine = reader.u16(18)
  guard imagePage(machine) != 0 else { return false }
  var order = LoadOrder(afterLastPage: 0, seen: false)
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let segment = LoadSegment(
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32),
      virtualAddress: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      alignment: reader.u64(at + 48), flags: reader.u32(at + 4))
    guard order.append(segment, machine, UInt64(file.count), UInt64(memory.count)) else {
      return false
    }
  }
  guard order.seen else { return false }
  // Zero the whole private reservation in one raw-memory initialization
  // operation rather than one Swift byte write per hole and BSS byte. The
  // reservation is uninitialized boot memory; holes, BSS and trailing bytes
  // all become zero before any segment copy.
  memory.baseAddress?.initializeMemory(as: UInt8.self, repeating: 0, count: memory.count)
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let count = Int(reader.u64(at + 32))
    guard count > 0, let source = file.baseAddress, let target = memory.baseAddress else { continue }
    let offset = Int(reader.u64(at + 8))
    let address = Int(reader.u64(at + 16))
    target.advanced(by: address).copyMemory(from: source.advanced(by: offset), byteCount: count)
  }
  return true
}

extension ELFReader {
  // The caller has already bounded the program-header range.
  func relocationFileOffset(_ address: UInt64, programs: Range<Int>) -> Int? {
    for h in stride(from: programs.lowerBound, to: programs.upperBound, by: 56)
    where u32(h) == 1 && u32(h + 4) == 6 {
      let va = u64(h + 16), size = u64(h + 32), file = u64(h + 8)
      guard address >= va else { continue }
      if imageContains(UInt64(bytes.count), file, size),
        imageContains(size, address - va, 8)
      {
        return Int(file + (address - va))
      }
    }
    return nil
  }
}

/// Stage PT_LOAD segments and apply their validated relative relocations.
///
/// The caller must authenticate and authorize the complete image, validate
/// all records and their cross-table destinations, and supply the same
/// immutable `file` and TLD1 `section` used for `image` and `directory`.
/// Both inputs must be disjoint from the exclusive `memory` reservation.
/// `imageBase` is the final load bias, not authority to create a mapping.
/// Other record tables, page protections and entry state remain the caller's
/// responsibility.
///
/// Before changing memory, this validates every relative slot against the
/// file-backed writable load and checks every rebased value for overflow.
/// Segment validation also precedes writes. False leaves memory unchanged.
public func installImageWithRelativeRelocations(
  _ image: InspectedImage, directory: LoaderDirectory, file: UnsafeRawBufferPointer,
  section: UnsafeRawBufferPointer, memory: UnsafeMutableRawBufferPointer, imageBase: UInt64
) -> Bool {
  let headers = image.programHeaders
  let table = directory[.relative]
  guard file.count >= 64, memory.count > 0, memory.baseAddress != nil, headers.lowerBound >= 64,
    headers.upperBound <= file.count, headers.count > 0, headers.count % 56 == 0,
    table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count,
    table.bytes.count == Int(table.count) * 8,
    imageBase <= UInt64.max - UInt64(memory.count - 1),
    let fileRange = relocationExtent(file.baseAddress, file.count),
    let sectionRange = relocationExtent(section.baseAddress, section.count),
    let memoryRange = relocationExtent(UnsafeRawPointer(memory.baseAddress), memory.count),
    !fileRange.overlaps(memoryRange), !sectionRange.overlaps(memoryRange)
  else { return false }
  let reader = ELFReader(bytes: file)
  let records = ELFReader(bytes: section)
  var relr = RelativeCursor(
    anchorSeen: false, nextBase: 0, bits: 0, at: 0, imageSize: UInt64(memory.count))
  for at in stride(from: table.bytes.lowerBound, to: table.bytes.upperBound, by: 8) {
    guard relr.accept(records.u64(at)) else { return false }
    while relr.bits != 0 {
      let slot = relr.take()
      guard let offset = reader.relocationFileOffset(slot, programs: headers),
        reader.u64(offset) <= UInt64.max - imageBase
      else { return false }
    }
  }
  guard installImageSegments(image, file: file, memory: memory) else { return false }
  relr = RelativeCursor(
    anchorSeen: false, nextBase: 0, bits: 0, at: 0, imageSize: UInt64(memory.count))
  for at in stride(from: table.bytes.lowerBound, to: table.bytes.upperBound, by: 8) {
    _ = relr.accept(records.u64(at))
    while relr.bits != 0 {
      let slot = Int(relr.take())
      let value = UInt64(littleEndian: memory.loadUnaligned(fromByteOffset: slot, as: UInt64.self))
        + imageBase
      memory.baseAddress!.storeBytes(
        of: value.littleEndian, toByteOffset: slot, as: UInt64.self)
    }
  }
  return true
}
