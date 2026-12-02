// Structural validation of the two non-load program headers named by the
// Tessera image profile. Validation is over the same immutable file bytes as
// inspectELF; it neither authenticates the image nor authorizes a mapping.
//
// PT_TLS and PT_GNU_RELRO are singular in the Tessera native-image profile.
// Rejecting duplicates here keeps later boot/loader consumers from choosing
// between two contradictory templates or relocated-read-only extents.

private let ptTLS: UInt32 = 7
private let ptGNURelro: UInt32 = 0x6474_e552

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

private func validTemplateGeometry(
  _ header: ProgramSegmentHeader, fileSize: UInt64, addressLimit: UInt64,
  nonzeroMemory: Bool
) -> Bool {
  guard (!nonzeroMemory || header.memoryBytes != 0),
    header.fileBytes <= header.memoryBytes,
    imageContains(fileSize, header.offset, header.fileBytes),
    imageContains(addressLimit, header.address, header.memoryBytes)
  else { return false }
  // ELF uses zero and one alike for no alignment requirement. Otherwise the
  // file initializer and image template must retain the same alignment phase.
  let alignment = max(1, header.alignment)
  return alignment & (alignment - 1) == 0
    && header.offset % alignment == header.address % alignment
}

/// Whether `memory` bytes at `address` are covered, in order, by validated
/// PT_LOAD segments. The file-backed prefix must be byte-for-byte the same
/// image bytes at the same displacement in those loads; zero-filled memory
/// after the file-backed prefix requires memory coverage only.
private func coveredByLoads(
  _ image: InspectedImage, reader: ELFReader, address: UInt64, memoryBytes: UInt64,
  fileOffset: UInt64, fileBytes: UInt64
) -> Bool {
  if memoryBytes == 0 { return fileBytes == 0 }
  var covered: UInt64 = 0
  for at in stride(from: image.programHeaders.lowerBound, to: image.programHeaders.upperBound, by: 56)
  where reader.u32(at) == 1 && covered < memoryBytes {
    let loadFile = reader.u64(at + 8)
    let loadAddress = reader.u64(at + 16)
    let loadFileBytes = reader.u64(at + 32)
    let loadMemoryBytes = reader.u64(at + 40)
    if loadMemoryBytes == 0 { continue }
    let position = address + covered
    guard position >= loadAddress else { return false }
    let displacement = position - loadAddress
    if displacement >= loadMemoryBytes { continue }
    let length = min(loadMemoryBytes - displacement, memoryBytes - covered)
    if covered < fileBytes {
      let fileLength = min(length, fileBytes - covered)
      guard imageContains(loadFileBytes, displacement, fileLength),
        loadFile + displacement == fileOffset + covered
      else { return false }
    }
    covered += length
  }
  return covered == memoryBytes
}

/// Validate the singular PT_TLS and PT_GNU_RELRO headers of an already
/// inspected image. PT_TLS must describe one nonzero template whose complete
/// memory extent is inside PT_LOAD coverage and whose file initializer is the
/// corresponding loaded file prefix. PT_GNU_RELRO may be empty, but a nonempty
/// extent must be exactly covered by PT_LOAD memory and its file-backed prefix
/// must correspond to loaded file bytes. This validation is linear in the
/// program-header count: each optional header is singular, and PT_LOAD order
/// was already validated by inspectELF.
func validTesseraProgramHeaders(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, addressLimit: UInt64
) -> Bool {
  let reader = ELFReader(bytes: file)
  var tls: ProgramSegmentHeader?
  var relro: ProgramSegmentHeader?
  for at in stride(from: image.programHeaders.lowerBound, to: image.programHeaders.upperBound, by: 56) {
    let kind = reader.u32(at)
    if kind != ptTLS && kind != ptGNURelro { continue }
    let header = ProgramSegmentHeader(reader, at: at)
    if kind == ptTLS {
      guard tls == nil,
        validTemplateGeometry(
          header, fileSize: UInt64(file.count), addressLimit: addressLimit,
          nonzeroMemory: true)
      else { return false }
      tls = header
    } else {
      guard relro == nil,
        validTemplateGeometry(
          header, fileSize: UInt64(file.count), addressLimit: addressLimit,
          nonzeroMemory: false)
      else { return false }
      relro = header
    }
  }
  if let tls {
    // A TLS template is one contiguous initialized image object. Splitting it
    // across independent PT_LOAD segments would make its per-thread copy
    // ambiguous even if every byte happened to be covered.
    var containedInOneLoad = false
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
        containedInOneLoad = true
      }
    }
    guard containedInOneLoad else { return false }
  }
  if let relro {
    guard coveredByLoads(
      image, reader: reader, address: relro.address, memoryBytes: relro.memoryBytes,
      fileOffset: relro.offset, fileBytes: relro.fileBytes)
    else { return false }
  }
  return true
}
