import TarwinImage

// Independent validation of the optional native export table of an already
// structurally inspected native image. `.dynsym` and `.dynstr` are ELF
// containers, but in a Tessera image they are TVISA's export contract rather
// than dynamic-loader apparatus: every export is defined by this same image,
// every function export names a typed landing pad an indirect branch may
// enter, every object export names storage of the correct protection class,
// and no two exports share a name. The loader proves those facts while it
// builds the pinned export index; artifact verification proves them before a
// signed artifact is accepted as reproduction or boot-set evidence.

/// Whether `tag` is admissible as a TVISA typed function tag. This mirrors
/// the loader's exact exclusions: zero immediate fields collide with the
/// untyped-entry encoding, the low AUIPC pattern is rv64 instruction evidence,
/// and the architecture landing-pad instructions themselves can never be a
/// type tag.
private func validNativeExportFunctionTag(_ tag: UInt32) -> Bool {
  if tag & 0xfffff == 0 || tag & 0xfff == 0x017 { return false }
  switch tag {
  case 0xfa1e_0ff3, 0 &- 0xfa1e_0ff3, 0xd503_241f, 0xd503_245f, 0xd503_249f,
    0xd503_24df, 0xd503_233f, 0xd503_237f:
    return false
  default: return true
  }
}

/// The type tag preceding `entry` when it is a valid typed local entry in
/// executable image memory. The file/virtual correspondence is decoded from
/// the containing read-execute PT_LOAD rather than assumed to be numerical
/// equality.
private func nativeExportEntryTag(
  _ bytes: UnsafeRawBufferPointer, architecture: KernelImageArchitecture,
  elf: NativeImageELFLayout, entry: UInt64
) -> UInt32? {
  guard entry & 15 == 0, entry >= 4 else { return nil }
  let tagAddress = entry - 4
  for index in 0..<elf.programCount {
    let header = elf.programHeaderAt(index)
    guard NativeImageELFLayout.u32(bytes, header) == 1,
      NativeImageELFLayout.u32(bytes, header + 4) == 5
    else { continue }
    let fileOffset = NativeImageELFLayout.u64(bytes, header + 8)
    let virtualAddress = NativeImageELFLayout.u64(bytes, header + 16)
    let fileBytes = NativeImageELFLayout.u64(bytes, header + 32)
    guard tagAddress >= virtualAddress else { continue }
    let displacement = tagAddress - virtualAddress
    guard nativeImageExtentContains(fileBytes, displacement, 4),
      nativeImageExtentContains(UInt64(bytes.count), fileOffset + displacement, 4),
      fileOffset + displacement <= UInt64(Int.max)
    else { continue }
    let tag = NativeImageELFLayout.u32(bytes, Int(fileOffset + displacement))
    guard validNativeExportFunctionTag(tag),
      validNativeTypedLocalEntry(
        bytes, architecture: architecture, programsAt: elf.programsAt,
        programCount: elf.programCount, entry: entry, tag: tag)
    else { return nil }
    return tag
  }
  return nil
}

/// Whether one dynamic-export container section occupies exactly the memory
/// shape its flags claim. Non-loaded metadata must be disjoint from every
/// load; loaded metadata is read-only image content and may overlap no
/// writable or executable bytes.
private func validNativeExportSectionPlacement(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout,
  section: NativeImageSectionHeader
) -> Bool {
  guard section.size != 0, section.offset >= 64,
    nativeImageExtentContains(UInt64(bytes.count), section.offset, section.size),
    section.offset <= UInt64(Int.max), section.size <= UInt64(Int.max),
    !nativeImageSectionOverlapsELFStructure(
      bytes, elf: elf, offset: section.offset, size: section.size)
  else { return false }
  if section.flags == 0 {
    guard section.address == 0 else { return false }
    return !nativeImageSectionOverlapsForeignProgramBytes(
      bytes, elf: elf, offset: section.offset, size: section.size, loadIsForeign: { _ in true })
  }
  guard section.flags == 2 else { return false }
  return nativeImageSectionContainedInReadOnlyLoad(
    bytes, elf: elf, offset: section.offset, address: section.address, size: section.size)
    && !nativeImageSectionOverlapsForeignProgramBytes(
      bytes, elf: elf, offset: section.offset, size: section.size,
      loadIsForeign: { $0 & 3 != 0 })
}

/// Lexicographic ordering of two export-name byte ranges in the artifact.
/// Validation sorts only these ranges, never copies or decodes symbol names.
private func nativeExportNamePrecedes(
  _ bytes: UnsafeRawBufferPointer, _ left: Range<Int>, _ right: Range<Int>
) -> Bool {
  var a = left.lowerBound
  var b = right.lowerBound
  while a < left.upperBound, b < right.upperBound {
    if bytes[a] != bytes[b] { return bytes[a] < bytes[b] }
    a += 1
    b += 1
  }
  return left.count < right.count
}

private func nativeExportNamesEqual(
  _ bytes: UnsafeRawBufferPointer, _ left: Range<Int>, _ right: Range<Int>
) -> Bool {
  guard left.count == right.count else { return false }
  for index in 0..<left.count where bytes[left.lowerBound + index] != bytes[right.lowerBound + index]
  {
    return false
  }
  return true
}

/// Whether `target` is the exact allocated section an export of `kind` may
/// define, and whether the symbol's `[value, value + byteCount)` object lies
/// inside that section. These are image RVAs rather than file offsets: a BSS
/// object has no file bytes and is still a valid data export.
private func validNativeExportTarget(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout,
  target: NativeImageSectionHeader, kind: UInt8, value: UInt64, byteCount: UInt64
) -> Bool {
  guard value >= target.address else { return false }
  let displacement = value - target.address
  guard displacement <= target.size, byteCount <= target.size - displacement else { return false }
  if kind == 0x12 {
    for name: StaticString in [".text.startup", ".text", ".text.cold"]
    where elf.sectionNameEquals(bytes, header: target.headerAt, name) {
      return target.type == 1 && target.flags == 6
    }
    return false
  }
  if elf.sectionNameEquals(bytes, header: target.headerAt, ".rodata") {
    return target.type == 1 && target.flags == 2
  }
  if elf.sectionNameEquals(bytes, header: target.headerAt, ".data.rel.ro") {
    return target.type == 1 && target.flags == 3
  }
  if elf.sectionNameEquals(bytes, header: target.headerAt, ".data") {
    return target.type == 1 && target.flags == 3
  }
  if elf.sectionNameEquals(bytes, header: target.headerAt, ".bss") {
    return target.type == 8 && target.flags == 3
  }
  return false
}

/// Validate the optional `.dynsym`/`.dynstr` export pair of an artifact whose
/// complete ELF shape and section inventory have already passed the loader's
/// consumer inspection. Returns the number of exports, or nil when the pair
/// or one export is malformed. Absence is valid and returns zero.
///
/// The kernel role has no native export interface, so a present pair is
/// malformed kernel-profile evidence rather than unused metadata. Non-kernel
/// roles may omit the pair or carry a complete one. Every symbol after the
/// mandatory zero symbol must be a global default-visibility defined function
/// or object. Function targets are proved as typed landing pads of this
/// architecture; object targets are proved against the four process-wide data
/// sections. Duplicate names are rejected by sorting their byte ranges without
/// copying names, matching the pinned export index's one-name-one-export rule.
func verifiedNativeExportCount(
  _ bytes: UnsafeRawBufferPointer, architecture: KernelImageArchitecture, role: ImageRole
) -> Int? {
  guard let elf = NativeImageELFLayout(bytes) else { return nil }
  guard elf.hasSectionTable else { return 0 }

  var symbols: NativeImageSectionHeader?
  var strings: NativeImageSectionHeader?
  for index in 1..<elf.sectionCount {
    guard let section = elf.sectionHeader(bytes, index: index),
      elf.sectionNameIsWellFormed(bytes, header: section.headerAt)
    else { return nil }
    if elf.sectionNameEquals(bytes, header: section.headerAt, ".dynsym") {
      guard symbols == nil else { return nil }
      symbols = section
    }
    if elf.sectionNameEquals(bytes, header: section.headerAt, ".dynstr") {
      guard strings == nil else { return nil }
      strings = section
    }
  }
  guard symbols == nil, strings == nil else {
    guard let symbolSection = symbols, let stringSection = strings, role != .kernel else {
      return nil
    }
    guard symbolSection.type == 11, stringSection.type == 3,
      NativeImageELFLayout.u32(bytes, symbolSection.headerAt + 40) == UInt32(stringSection.index),
      NativeImageELFLayout.u32(bytes, symbolSection.headerAt + 44) == 1,
      NativeImageELFLayout.u64(bytes, symbolSection.headerAt + 48) == 8,
      NativeImageELFLayout.u64(bytes, symbolSection.headerAt + 56) == 24,
      validNativeExportSectionPlacement(bytes, elf: elf, section: symbolSection),
      validNativeExportSectionPlacement(bytes, elf: elf, section: stringSection),
      !nativeImageRangesOverlap(
        symbolSection.offset, symbolSection.size, stringSection.offset, stringSection.size)
    else { return nil }

    let symbolsAt = Int(symbolSection.offset)
    let symbolsBytes = Int(symbolSection.size)
    let stringsAt = Int(stringSection.offset)
    let stringsBytes = Int(stringSection.size)
    guard symbolsBytes >= 24, symbolsBytes % 24 == 0, stringsBytes >= 2,
      bytes[stringsAt] == 0, bytes[stringsAt + stringsBytes - 1] == 0
    else { return nil }
    for index in 0..<24 where bytes[symbolsAt + index] != 0 { return nil }

    var names: [Range<Int>] = []
    names.reserveCapacity(symbolsBytes / 24 - 1)
    for symbolAt in stride(from: symbolsAt + 24, to: symbolsAt + symbolsBytes, by: 24) {
      let nameOffset = Int(NativeImageELFLayout.u32(bytes, symbolAt))
      guard nameOffset > 0, nameOffset < stringsBytes else { return nil }
      let nameStart = stringsAt + nameOffset
      let stringsEnd = stringsAt + stringsBytes
      let limit = nameStart + min(0x1_0000, stringsEnd - nameStart)
      var nameEnd = nameStart
      while nameEnd < limit && bytes[nameEnd] != 0 { nameEnd += 1 }
      guard nameEnd < limit, nameEnd != nameStart, bytes[symbolAt + 5] == 0 else { return nil }
      let kind = bytes[symbolAt + 4]
      guard kind == 0x12 || kind == 0x11 else { return nil }
      let sectionIndex = Int(NativeImageELFLayout.u16(bytes, symbolAt + 6))
      guard sectionIndex > 0, sectionIndex < elf.sectionCount,
        sectionIndex != elf.stringIndex,
        let target = elf.sectionHeader(bytes, index: sectionIndex)
      else { return nil }
      let value = NativeImageELFLayout.u64(bytes, symbolAt + 8)
      let byteCount = NativeImageELFLayout.u64(bytes, symbolAt + 16)
      guard validNativeExportTarget(
        bytes, elf: elf, target: target, kind: kind, value: value, byteCount: byteCount)
      else { return nil }
      if kind == 0x12,
        nativeExportEntryTag(bytes, architecture: architecture, elf: elf, entry: value) == nil
      {
        return nil
      }
      names.append(nameStart..<nameEnd)
    }

    names.sort { nativeExportNamePrecedes(bytes, $0, $1) }
    if names.count > 1 {
      for index in 1..<names.count
      where nativeExportNamesEqual(bytes, names[index - 1], names[index])
      {
        return nil
      }
    }
    return names.count
  }
  // A completely absent pair is the valid empty export surface of every
  // role, including the kernel.
  return 0
}
