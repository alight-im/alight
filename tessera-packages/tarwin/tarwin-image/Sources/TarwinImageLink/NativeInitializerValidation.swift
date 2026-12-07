import TarwinImage

// Independent validation of the optional `.tirinit` table of an already
// structurally inspected native image. This is the artifact-verification half
// of Tarwin §7.2 step 5: the table either validates completely before the
// artifact is reported as verified, or the artifact is not image evidence at
// all. The loader's `inspectImageInitializers` performs the same wire checks
// when an authenticated image is prepared for execution; keeping artifact
// verification at that depth prevents a malformed initializer list from
// travelling through release reproduction merely because no process has yet
// tried to run it.

/// Whether `entry` is exactly the typed local entry `tag` inside one
/// read-execute PT_LOAD. This mirrors the loader's `validLocalEntry` over
/// arbitrary conforming ELF file/RVA correspondence: unlike the producer-side
/// check it does not assume that file offsets and image RVAs are numerically
/// equal.
private func validNativeInitializerEntry(
  _ bytes: UnsafeRawBufferPointer, architecture: KernelImageArchitecture,
  programsAt: Int, programCount: Int, entry: UInt64, tag: UInt32
) -> Bool {
  let before: UInt64 = architecture == .x64 ? 5 : 4
  guard entry & 15 == 0, entry >= before else { return false }
  let start = entry - before
  for index in 0..<programCount {
    let header = programsAt + index * 56
    guard header + 56 <= bytes.count else { return false }
    guard NativeImageELFLayout.u32(bytes, header) == 1,
      NativeImageELFLayout.u32(bytes, header + 4) == 5
    else {
      continue
    }
    let fileOffset = NativeImageELFLayout.u64(bytes, header + 8)
    let virtualAddress = NativeImageELFLayout.u64(bytes, header + 16)
    let fileBytes = NativeImageELFLayout.u64(bytes, header + 32)
    guard start >= virtualAddress else { continue }
    let displacement = start - virtualAddress
    guard nativeImageExtentContains(fileBytes, displacement, before + 4),
      nativeImageExtentContains(UInt64(bytes.count), fileOffset + displacement, before + 4)
    else { continue }
    let entryFileOffset = fileOffset + (entry - virtualAddress)
    guard entryFileOffset <= UInt64(Int.max) else { return false }
    let at = Int(entryFileOffset)
    guard NativeImageELFLayout.u32(bytes, at - 4) == tag else { return false }
    switch architecture {
    case .aarch64:
      return NativeImageELFLayout.u32(bytes, at) == 0xd503_245f
    case .x64:
      return bytes[at - 5] == 0xb8 && NativeImageELFLayout.u32(bytes, at) == 0xfa1e_0ff3
    case .rv64:
      return NativeImageELFLayout.u32(bytes, at) == (tag << 12 | 0x17)
    }
  }
  return false
}

/// Validate the optional non-loaded `.tirinit` section of an artifact whose
/// complete ELF shape and section inventory have already passed the loader's
/// consumer inspection. Returns the number of initializer records, or nil
/// when the section framing, canonical ordering or one typed native entry is
/// malformed. Absence is the valid empty plan and returns zero.
///
/// The wire format is version 1: a 16-byte `TINI` header followed by tightly
/// packed 20-byte records in strictly ascending `(priority, function index)`
/// order. Validation borrows the immutable artifact and copies no table bytes.
func verifiedNativeInitializerCount(
  _ bytes: UnsafeRawBufferPointer, architecture: KernelImageArchitecture
) -> Int? {
  guard let elf = NativeImageELFLayout(bytes) else { return nil }
  // As in the loader's metadata lookup, a completely absent section table is
  // the valid absence of `.tirinit`; a partial section-table shape is not.
  guard elf.hasSectionTable else { return 0 }
  let programsAt = elf.programsAt
  let programCount = elf.programCount

  var tableExtent: Range<Int>?
  for index in 1..<elf.sectionCount {
    guard let section = elf.sectionHeader(bytes, index: index),
      elf.sectionNameIsWellFormed(bytes, header: section.headerAt)
    else { return nil }
    guard elf.sectionNameEquals(bytes, header: section.headerAt, ".tirinit") else { continue }
    guard tableExtent == nil else { return nil }
    // Initializers are signed metadata, never memory. The exact section is
    // one non-empty non-loaded SHT_PROGBITS table wholly inside the file.
    // IMAGE-WIRE requires the unused non-loaded image address to be zero so
    // no alternate placement can ride in bookkeeping the loader ignores.
    guard section.type == 1, section.flags == 0, section.address == 0,
      section.size != 0, section.offset >= 64,
      nativeImageExtentContains(UInt64(bytes.count), section.offset, section.size),
      section.offset <= UInt64(Int.max), section.size <= UInt64(Int.max),
      !nativeImageSectionOverlapsForeignProgramBytes(
        bytes, elf: elf, offset: section.offset, size: section.size, loadIsForeign: { _ in true }),
      !nativeImageSectionOverlapsELFStructure(
        bytes, elf: elf, offset: section.offset, size: section.size)
    else { return nil }
    tableExtent = Int(section.offset)..<(Int(section.offset) + Int(section.size))
  }
  guard let table = tableExtent else { return 0 }

  guard table.count >= 16, (table.count - 16) % 20 == 0,
    NativeImageELFLayout.u32(bytes, table.lowerBound) == 0x494e_4954,
    NativeImageELFLayout.u16(bytes, table.lowerBound + 4) == 1,
    NativeImageELFLayout.u16(bytes, table.lowerBound + 6) == 0,
    NativeImageELFLayout.u32(bytes, table.lowerBound + 12) == 0
  else { return nil }
  let count = Int(NativeImageELFLayout.u32(bytes, table.lowerBound + 8))
  guard count != 0, count == (table.count - 16) / 20, count < 1 << 28 else { return nil }

  var previousPriority: UInt16 = 0
  var previousIndex: UInt32 = 0
  var first = true
  for index in 0..<count {
    let at = table.lowerBound + 16 + index * 20
    let entry = NativeImageELFLayout.u64(bytes, at)
    let tag = NativeImageELFLayout.u32(bytes, at + 8)
    let priority = NativeImageELFLayout.u16(bytes, at + 12)
    let functionIndex = NativeImageELFLayout.u32(bytes, at + 16)
    guard tag != 0, NativeImageELFLayout.u16(bytes, at + 14) == 0, functionIndex < 1 << 28,
      validNativeInitializerEntry(
        bytes, architecture: architecture, programsAt: programsAt,
        programCount: programCount, entry: entry, tag: tag)
    else { return nil }
    if !first {
      guard priority > previousPriority
        || (priority == previousPriority && functionIndex > previousIndex)
      else { return nil }
    }
    first = false
    previousPriority = priority
    previousIndex = functionIndex
  }
  return count
}
