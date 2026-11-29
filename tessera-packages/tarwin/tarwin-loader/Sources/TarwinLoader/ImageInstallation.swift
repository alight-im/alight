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
  guard file.count >= 64, memory.count > 0, headers.lowerBound >= 64,
    headers.upperBound <= file.count, headers.count > 0, headers.count % 56 == 0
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
  for i in 0..<memory.count { memory[i] = 0 }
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
