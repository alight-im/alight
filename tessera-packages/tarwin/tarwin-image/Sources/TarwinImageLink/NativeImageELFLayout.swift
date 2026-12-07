// Shared, allocation-free ELF64 layout access for the independent artifact
// validation passes of `TarwinImageLink`. These helpers decode only the
// container geometry already admitted by TarwinLoader's consumer inspections;
// they never make ELF bytes image evidence by themselves.

/// Whether the half-open extent `base ..< base + length` lies inside an outer
/// byte count without overflowing. A zero length is contained at `outer`.
func nativeImageExtentContains(_ outer: UInt64, _ base: UInt64, _ length: UInt64) -> Bool {
  length <= outer && base <= outer - length
}

/// The ELF64 program- and section-table geometry of one artifact.
///
/// The layout is a borrowed view: constructing it copies no bytes and retains
/// no pointer. Every method takes the artifact buffer again, so the value
/// itself cannot outlive or re-tag mutable storage as validation evidence.
struct NativeImageELFLayout {
  let programsAt: Int
  let programCount: Int
  let sectionsAt: Int
  let sectionCount: Int
  let stringIndex: Int
  /// False only for the ELF shape with no section table at all. That shape
  /// validly means every optional named section is absent; a partial table is
  /// malformed instead.
  let hasSectionTable: Bool

  static func u16(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt16 {
    UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
  }

  static func u32(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
    var value: UInt32 = 0
    for index in 0..<4 { value |= UInt32(bytes[at + index]) << (index * 8) }
    return value
  }

  static func u64(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { value |= UInt64(bytes[at + index]) << (index * 8) }
    return value
  }

  init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= 64 else { return nil }
    let programsAt64 = Self.u64(bytes, 32)
    let sectionsAt64 = Self.u64(bytes, 40)
    let programCount = Int(Self.u16(bytes, 56))
    let sectionBytes = Int(Self.u16(bytes, 58))
    let sectionCount = Int(Self.u16(bytes, 60))
    let stringIndex = Int(Self.u16(bytes, 62))
    guard programCount > 0,
      nativeImageExtentContains(
        UInt64(bytes.count), programsAt64, UInt64(programCount) * 56),
      programsAt64 <= UInt64(Int.max)
    else { return nil }
    self.programsAt = Int(programsAt64)
    self.programCount = programCount

    if sectionsAt64 == 0 {
      guard sectionCount == 0, stringIndex == 0 else { return nil }
      self.sectionsAt = 0
      self.sectionCount = 0
      self.stringIndex = 0
      self.hasSectionTable = false
      return
    }
    guard sectionBytes == 64, sectionCount > 0, stringIndex > 0, stringIndex < sectionCount,
      nativeImageExtentContains(
        UInt64(bytes.count), sectionsAt64, UInt64(sectionCount) * 64),
      sectionsAt64 <= UInt64(Int.max)
    else { return nil }
    self.sectionsAt = Int(sectionsAt64)
    self.sectionCount = sectionCount
    self.stringIndex = stringIndex
    self.hasSectionTable = true
  }

  /// Byte offset of program-header `index` in the file.
  func programHeaderAt(_ index: Int) -> Int {
    programsAt + index * 56
  }

  /// Byte offset of section-header `index` in the file. The caller must have
  /// established `hasSectionTable` before indexing it.
  func sectionHeaderAt(_ index: Int) -> Int {
    sectionsAt + index * 64
  }

  /// The string-table extent, or nil when the table header or extent is
  /// malformed. Validation treats this as malformed input rather than as an
  /// absent section name.
  func sectionNamesExtent(_ bytes: UnsafeRawBufferPointer) -> Range<Int>? {
    guard hasSectionTable else { return nil }
    let header = sectionHeaderAt(stringIndex)
    let namesAt = Self.u64(bytes, header + 24)
    let namesCount = Self.u64(bytes, header + 32)
    guard nativeImageExtentContains(UInt64(bytes.count), namesAt, namesCount),
      namesAt <= UInt64(Int.max), namesCount <= UInt64(Int.max)
    else { return nil }
    return Int(namesAt)..<(Int(namesAt) + Int(namesCount))
  }

  /// Whether the header names one NUL-terminated byte sequence inside the
  /// section-string table. This is shape evidence only; it does not copy or
  /// decode the name.
  func sectionNameIsWellFormed(_ bytes: UnsafeRawBufferPointer, header: Int) -> Bool {
    guard let names = sectionNamesExtent(bytes), header + 4 <= bytes.count else { return false }
    let nameOffset = Int(Self.u32(bytes, header))
    guard nameOffset < names.count else { return false }
    var at = names.lowerBound + nameOffset
    while at < names.upperBound {
      if bytes[at] == 0 { return true }
      at += 1
    }
    return false
  }

  /// Compare one NUL-terminated section name with a fixed native-inventory
  /// literal without decoding or allocating a String. Malformed name evidence
  /// is simply unequal here; the consumer section-inventory proof already
  /// rejects malformed string-table structure before these passes run.
  func sectionNameEquals(
    _ bytes: UnsafeRawBufferPointer, header: Int, _ wanted: StaticString
  ) -> Bool {
    guard let names = sectionNamesExtent(bytes), header + 4 <= bytes.count else { return false }
    let nameOffset = Int(Self.u32(bytes, header))
    let count = wanted.utf8CodeUnitCount
    guard nameOffset < names.count, count < names.count - nameOffset else { return false }
    let start = names.lowerBound + nameOffset
    guard bytes[start + count] == 0 else { return false }
    for index in 0..<count where bytes[start + index] != wanted.utf8Start[index] {
      return false
    }
    return true
  }
}

/// The fields of one ELF64 section header used by native-image validation.
struct NativeImageSectionHeader {
  let index: Int
  let headerAt: Int
  let type: UInt32
  let flags: UInt64
  let address: UInt64
  let offset: UInt64
  let size: UInt64
}

extension NativeImageELFLayout {
  /// Decode section-header `index`; indexes outside the table are absent.
  func sectionHeader(
    _ bytes: UnsafeRawBufferPointer, index: Int
  ) -> NativeImageSectionHeader? {
    guard hasSectionTable, index >= 0, index < sectionCount else { return nil }
    let at = sectionHeaderAt(index)
    guard at + 64 <= bytes.count else { return nil }
    return NativeImageSectionHeader(
      index: index, headerAt: at,
      type: Self.u32(bytes, at + 4), flags: Self.u64(bytes, at + 8),
      address: Self.u64(bytes, at + 16), offset: Self.u64(bytes, at + 24),
      size: Self.u64(bytes, at + 32))
  }
}
