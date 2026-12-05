// Structural validation of the thread-local-storage program header named by
// the Tessera image profile. Validation is over the same immutable file bytes
// as inspectELF; it neither authenticates the image nor authorizes a mapping.
//
// PT_TLS is singular: the template is copied as one object. PT_GNU_RELRO is
// validated separately by ImageRelroCursor, whose profile permits canonical
// ascending disjoint ranges (decision LD-105).

private let ptTLS: UInt32 = 7

private struct ProgramSegmentHeader {
  let offset: UInt64
  let address: UInt64
  let fileBytes: UInt64
  let memoryBytes: UInt64
  let alignment: UInt64

  init(_ reader: ELFReader, at: Int) {
    offset = reader.u64(at + 8)
    address = reader.u64(at + 16)
    fileBytes = reader.u64(at + 32)
    memoryBytes = reader.u64(at + 40)
    alignment = reader.u64(at + 48)
  }
}

/// Validate the singular PT_TLS header of an already inspected image. The
/// template is nonzero, inside exactly one PT_LOAD segment, and its file
/// initializer is at the same displacement there. This validation is linear
/// in the program-header count; PT_LOAD order was already validated by
/// inspectELF.
func validTesseraProgramHeaders(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, addressLimit: UInt64
) -> Bool {
  let reader = ELFReader(bytes: file)
  var tls: ProgramSegmentHeader?
  for at in stride(from: image.programHeaders.lowerBound, to: image.programHeaders.upperBound, by: 56) {
    guard reader.u32(at) == ptTLS else { continue }
    let header = ProgramSegmentHeader(reader, at: at)
    guard tls == nil, header.memoryBytes != 0,
      header.fileBytes <= header.memoryBytes,
      imageContains(UInt64(file.count), header.offset, header.fileBytes),
      imageContains(addressLimit, header.address, header.memoryBytes)
    else { return false }
    // ELF uses zero and one alike for no alignment requirement. Otherwise
    // the file initializer and image template must retain the same phase.
    let alignment = max(1, header.alignment)
    guard alignment & (alignment - 1) == 0,
      header.offset % alignment == header.address % alignment
    else { return false }
    tls = header
  }
  guard let tls else { return true }
  var containingLoads = 0
  for at in stride(from: image.programHeaders.lowerBound, to: image.programHeaders.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let loadFile = reader.u64(at + 8)
    let loadAddress = reader.u64(at + 16)
    let loadFileBytes = reader.u64(at + 32)
    let loadMemoryBytes = reader.u64(at + 40)
    guard tls.address >= loadAddress, tls.offset >= loadFile else { continue }
    let memoryDisplacement = tls.address - loadAddress
    let fileDisplacement = tls.offset - loadFile
    if memoryDisplacement == fileDisplacement,
      imageContains(loadFileBytes, fileDisplacement, tls.fileBytes),
      imageContains(loadMemoryBytes, memoryDisplacement, tls.memoryBytes)
    {
      containingLoads += 1
    }
  }
  return containingLoads == 1
}
