import TarwinLoader

/// Exact PT_TLS structural admission for an already inspected image.
///
/// TarwinLoader exposes `inspectImageTLS` only in terms of `InspectedImage`,
/// while its unsigned artifact interchange deliberately does not publish that
/// type. The artifact proofs have already established the ELF and program
/// header bounds when this is called; this mirror applies the same PT_TLS
/// geometry rules those proofs intentionally leave to the TLS consumer:
/// at most one nonempty template, power-of-two congruent alignment, file
/// bytes no larger than memory bytes, and exactly one containing PT_LOAD at
/// the same file/image displacement.
func validImageTLSHeaders(_ file: UnsafeRawBufferPointer) -> Bool {
  func u16(_ at: Int) -> UInt16 {
    UInt16(littleEndian: file.loadUnaligned(fromByteOffset: at, as: UInt16.self))
  }
  func u32(_ at: Int) -> UInt32 {
    UInt32(littleEndian: file.loadUnaligned(fromByteOffset: at, as: UInt32.self))
  }
  func u64(_ at: Int) -> UInt64 {
    UInt64(littleEndian: file.loadUnaligned(fromByteOffset: at, as: UInt64.self))
  }
  guard file.count >= 64 else { return false }
  let programOffset = u64(32)
  let programCount = UInt64(u16(56))
  guard programCount != 0, programOffset <= UInt64(file.count),
    programCount <= (UInt64(file.count) - programOffset) / 56
  else { return false }
  let start = Int(programOffset)
  let end = start + Int(programCount) * 56
  var found = false
  for at in stride(from: start, to: end, by: 56) where u32(at) == 7 {
    let offset = u64(at + 8)
    let address = u64(at + 16)
    let fileBytes = u64(at + 32)
    let memoryBytes = u64(at + 40)
    let alignment = max(1, u64(at + 48))
    guard !found, memoryBytes != 0, fileBytes <= memoryBytes,
      imageContains(UInt64(file.count), offset, fileBytes),
      imageContains(UInt64.max, address, memoryBytes), alignment.nonzeroBitCount == 1,
      offset % alignment == address % alignment
    else { return false }

    var containingLoads = 0
    for loadAt in stride(from: start, to: end, by: 56) where u32(loadAt) == 1 {
      let loadFile = u64(loadAt + 8)
      let loadAddress = u64(loadAt + 16)
      let loadFileBytes = u64(loadAt + 32)
      let loadMemoryBytes = u64(loadAt + 40)
      guard address >= loadAddress else { continue }
      let displacement = address - loadAddress
      let fileBackedPrefixMatches = fileBytes == 0
        || (imageContains(loadFileBytes, displacement, fileBytes)
          && loadFile <= UInt64.max - displacement
          && loadFile + displacement == offset)
      if imageContains(loadMemoryBytes, displacement, memoryBytes), fileBackedPrefixMatches {
        containingLoads += 1
      }
    }
    guard containingLoads == 1 else { return false }
    found = true
  }
  return true
}
