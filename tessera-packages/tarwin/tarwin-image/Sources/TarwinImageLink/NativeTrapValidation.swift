import TarwinImage

// Independent validation of the optional loaded `.tirtrap` table of an
// already structurally inspected native image. This is the artifact-proof
// half of Tarwin §7.2 step 4: trap registration must never be the first
// point at which malformed table framing, ordering or target bytes are
// discovered. The execution consumer's `ImageTrapCursor` remains the
// registration authority; this proof deliberately mirrors its wire and
// instruction rules so reproduction and release verification reject the same
// artifacts before signing or installation evidence is attached.

func nativeImageRangesOverlap(
  _ aBase: UInt64, _ aLength: UInt64, _ bBase: UInt64, _ bLength: UInt64
) -> Bool {
  guard aLength != 0, bLength != 0 else { return false }
  if aBase >= bBase { return aBase - bBase < bLength }
  return bBase - aBase < aLength
}

/// Whether section bytes overlap the ELF control structures through which
/// they are interpreted. The execution consumer refuses this ownership
/// confusion before registration; independent verification must not accept a
/// table merely because the overlapping bytes happen to decode as records.
func nativeImageSectionOverlapsELFStructure(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout,
  offset: UInt64, size: UInt64
) -> Bool {
  if nativeImageRangesOverlap(
    offset, size, UInt64(elf.programsAt), UInt64(elf.programCount) * 56)
  {
    return true
  }
  if elf.hasSectionTable {
    if nativeImageRangesOverlap(
      offset, size, UInt64(elf.sectionsAt), UInt64(elf.sectionCount) * 64)
    {
      return true
    }
    guard let names = elf.sectionNamesExtent(bytes) else { return true }
    if nativeImageRangesOverlap(
      offset, size, UInt64(names.lowerBound), UInt64(names.count))
    {
      return true
    }
  }
  return false
}

/// Whether section bytes overlap notes or the PT_LOAD file bytes selected by
/// `loadIsForeign`. The caller chooses the same protection class the loader's
/// section-use rule treats as foreign for the section being validated.
func nativeImageSectionOverlapsForeignProgramBytes(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout,
  offset: UInt64, size: UInt64, loadIsForeign: (UInt32) -> Bool
) -> Bool {
  for index in 0..<elf.programCount {
    let header = elf.programHeaderAt(index)
    let kind = NativeImageELFLayout.u32(bytes, header)
    let flags = NativeImageELFLayout.u32(bytes, header + 4)
    guard kind == 4 || (kind == 1 && loadIsForeign(flags)) else { continue }
    let programOffset = NativeImageELFLayout.u64(bytes, header + 8)
    let programSize = NativeImageELFLayout.u64(bytes, header + 32)
    if nativeImageRangesOverlap(offset, size, programOffset, programSize) { return true }
  }
  return false
}

/// Whether section bytes are loaded read-only image content under the ELF
/// file/RVA correspondence the execution consumer requires. File and virtual
/// addresses need not be numerically equal, but their displacements inside
/// the one containing PT_LOAD must be.
func nativeImageSectionContainedInReadOnlyLoad(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout,
  offset: UInt64, address: UInt64, size: UInt64
) -> Bool {
  for index in 0..<elf.programCount {
    let header = elf.programHeaderAt(index)
    guard NativeImageELFLayout.u32(bytes, header) == 1,
      NativeImageELFLayout.u32(bytes, header + 4) == 4
    else { continue }
    let fileOffset = NativeImageELFLayout.u64(bytes, header + 8)
    let virtualAddress = NativeImageELFLayout.u64(bytes, header + 16)
    let fileBytes = NativeImageELFLayout.u64(bytes, header + 32)
    let memoryBytes = NativeImageELFLayout.u64(bytes, header + 40)
    guard offset >= fileOffset, address >= virtualAddress else { continue }
    let fileDisplacement = offset - fileOffset
    let virtualDisplacement = address - virtualAddress
    if fileDisplacement == virtualDisplacement,
      nativeImageExtentContains(fileBytes, fileDisplacement, size),
      nativeImageExtentContains(memoryBytes, virtualDisplacement, size)
    {
      return true
    }
  }
  return false
}

/// Validate the optional `.tirtrap` section of an artifact whose complete ELF
/// shape and section inventory have already passed the loader's consumer
/// inspection. Returns the number of validated entries, or nil when the
/// section placement, framing, canonical ordering or one target instruction
/// is malformed. Absence is valid and returns zero.
///
/// Wire format, all little-endian: a `u32` count followed by tightly packed
/// eight-byte entries of `u32` image offset, `u16` trap code and zero `u16`
/// padding. Offsets are strictly increasing. Every offset must name the exact
/// trap-instruction encoding TVISA section 17.10 assigns to the artifact's
/// architecture in file-backed executable PT_LOAD bytes. Validation borrows
/// the immutable artifact and copies no table bytes.
func verifiedNativeTrapEntryCount(
  _ bytes: UnsafeRawBufferPointer, architecture: KernelImageArchitecture
) -> Int? {
  guard let elf = NativeImageELFLayout(bytes) else { return nil }
  guard elf.hasSectionTable else { return 0 }

  var found: NativeImageSectionHeader?
  for index in 1..<elf.sectionCount {
    guard let section = elf.sectionHeader(bytes, index: index),
      elf.sectionNameIsWellFormed(bytes, header: section.headerAt)
    else { return nil }
    guard elf.sectionNameEquals(bytes, header: section.headerAt, ".tirtrap") else { continue }
    guard found == nil else { return nil }
    found = section
  }
  guard let section = found else { return 0 }

  // Trap data is read-only image memory, never non-loaded metadata: the
  // registered table is interpreted by the trap path from the authenticated
  // image itself. It must be one nonempty SHT_PROGBITS section inside the
  // artifact, contained in one read-only load and disjoint from every note
  // and writable/executable load extent.
  guard section.type == 1, section.flags == 2, section.size != 0, section.offset >= 64,
    nativeImageExtentContains(UInt64(bytes.count), section.offset, section.size),
    section.offset <= UInt64(Int.max), section.size <= UInt64(Int.max),
    nativeImageSectionContainedInReadOnlyLoad(
      bytes, elf: elf, offset: section.offset, address: section.address, size: section.size),
    !nativeImageSectionOverlapsForeignProgramBytes(
      bytes, elf: elf, offset: section.offset, size: section.size, loadIsForeign: { $0 & 3 != 0 }),
    !nativeImageSectionOverlapsELFStructure(
      bytes, elf: elf, offset: section.offset, size: section.size)
  else { return nil }
  let tableAt = Int(section.offset)
  let tableBytes = Int(section.size)
  guard tableBytes >= 4 else { return nil }
  let count32 = NativeImageELFLayout.u32(bytes, tableAt)
  guard UInt64(tableBytes) == 4 + UInt64(count32) * 8 else { return nil }
  // The exact byte-length equality above bounds count by the artifact's own
  // byte count divided by eight, so this conversion cannot truncate on the
  // 64-bit hosts and kernel build machines this hosted verifier targets.
  let count = Int(count32)

  var hintedProgram: Int?
  func executableFileOffset(rva: UInt32, byteCount: UInt64) -> Int? {
    func translate(programIndex: Int) -> Int? {
      let header = elf.programHeaderAt(programIndex)
      guard NativeImageELFLayout.u32(bytes, header) == 1,
        NativeImageELFLayout.u32(bytes, header + 4) & 1 != 0
      else { return nil }
      let fileOffset = NativeImageELFLayout.u64(bytes, header + 8)
      let virtualAddress = NativeImageELFLayout.u64(bytes, header + 16)
      let fileBytes = NativeImageELFLayout.u64(bytes, header + 32)
      let address = UInt64(rva)
      guard address >= virtualAddress else { return nil }
      let displacement = address - virtualAddress
      guard nativeImageExtentContains(fileBytes, displacement, byteCount),
        fileOffset <= UInt64.max - displacement
      else { return nil }
      let fileAddress = fileOffset + displacement
      guard nativeImageExtentContains(UInt64(bytes.count), fileAddress, byteCount),
        fileAddress <= UInt64(Int.max)
      else { return nil }
      return Int(fileAddress)
    }
    if let hintedProgram, let translated = translate(programIndex: hintedProgram) {
      return translated
    }
    for index in 0..<elf.programCount where index != (hintedProgram ?? -1) {
      if let translated = translate(programIndex: index) {
        hintedProgram = index
        return translated
      }
    }
    return nil
  }

  func validTrapInstruction(offset: UInt32, code: UInt16) -> Bool {
    switch architecture {
    case .aarch64:
      guard let at = executableFileOffset(rva: offset, byteCount: 4) else { return false }
      return NativeImageELFLayout.u32(bytes, at) == 0xd420_0000 | (UInt32(code) << 5)
    case .x64:
      guard let at = executableFileOffset(rva: offset, byteCount: 7) else { return false }
      return bytes[at] == 0x0f && bytes[at + 1] == 0xb9 && bytes[at + 2] == 0x80
        && NativeImageELFLayout.u32(bytes, at + 3) == UInt32(code)
    case .rv64:
      let value = UInt32(code)
      if value < 2048 {
        guard offset >= 4,
          let at = executableFileOffset(rva: offset - 4, byteCount: 8)
        else { return false }
        return NativeImageELFLayout.u32(bytes, at) == (value << 20 | 0x293)
          && NativeImageELFLayout.u32(bytes, at + 4) == 0x0010_0073
      }
      guard offset >= 8,
        let at = executableFileOffset(rva: offset - 8, byteCount: 12)
      else { return false }
      let high = (value + 0x800) >> 12
      let low = value &- (high << 12)
      return NativeImageELFLayout.u32(bytes, at) == (high << 12 | 0x2b7)
        && NativeImageELFLayout.u32(bytes, at + 4) == ((low & 0xfff) << 20 | 5 << 15 | 0x29b)
        && NativeImageELFLayout.u32(bytes, at + 8) == 0x0010_0073
    }
  }

  var previous: UInt32?
  for index in 0..<count {
    let at = tableAt + 4 + index * 8
    let offset = NativeImageELFLayout.u32(bytes, at)
    let code = NativeImageELFLayout.u16(bytes, at + 4)
    guard NativeImageELFLayout.u16(bytes, at + 6) == 0,
      previous.map({ offset > $0 }) ?? true,
      validTrapInstruction(offset: offset, code: code)
    else { return nil }
    previous = offset
  }
  return count
}
