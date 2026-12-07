import TarwinImage
import TarwinLoader

/// A compact semantically valid unwind pair for link fixtures: version-1
/// augmented CIEs, backward-linked FDEs covering one executable range, a
/// terminator and a sorted search table. `frameAddress` is the image RVA at
/// which the frame section is linked; it is part of every absolute pointer
/// the authenticated bytes carry. The fixed-width encodings mean the length
/// of the result does not depend on that address, so callers may first build
/// a measurement pair and then rebuild it at the layout they choose.
func linkTestUnwindPair(
  fdeCount: Int = 1, frameAddress: UInt64, executableStart: UInt64
) -> (frame: [UInt8], header: [UInt8]) {
  func append32(_ value: UInt32, to bytes: inout [UInt8]) {
    for index in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
  }
  func append64(_ value: UInt64, to bytes: inout [UInt8]) {
    for index in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
  }
  var frame: [UInt8] = []
  var fdeStarts: [Int] = []
  for _ in 0..<fdeCount {
    let cieStart = frame.count
    // Length 14: CIE identifier, version, augmentation string zRB\0,
    // code/data alignments, return register, one augmentation-data byte and
    // no initial CFI. The R augmentation names absptr64; B is the aarch64
    // signed-frame marker the architecture requires and is skipped by the
    // other architectures after R has been read.
    append32(14, to: &frame)
    append32(0, to: &frame)
    frame += [1, 0x7a, 0x52, 0x42, 0, 1, 0x78, 0, 1, 0]
    let fdeStart = frame.count
    fdeStarts.append(fdeStart)
    // Length 21: identifier, absolute initial location, absolute sixteen-byte
    // range and the empty augmentation-data length. The empty CFI stream is a
    // valid complete instruction sequence.
    append32(21, to: &frame)
    append32(UInt32(fdeStart + 4 - cieStart), to: &frame)
    append64(executableStart, to: &frame)
    append64(16, to: &frame)
    frame.append(0)
  }
  append32(0, to: &frame)

  // version 1, eh-frame pointer absptr64, count udata4, table udata4. Rows
  // are non-decreasing because all fixture entries describe the same small
  // executable range; their FDE targets still exercise exact lookup of each
  // distinct frame record.
  var header: [UInt8] = [1, 0, 3, 3]
  append64(frameAddress, to: &header)
  append32(UInt32(fdeCount), to: &header)
  for fdeStart in fdeStarts {
    append32(UInt32(executableStart), to: &header)
    append32(UInt32(frameAddress + UInt64(fdeStart)), to: &header)
  }
  return (frame, header)
}

/// A one-entry unwind pair whose CIE carries the L augmentation and whose
/// FDE augmentation data is one absolute pointer into `.tirlsda`. The table
/// bytes are otherwise the same fixed-width executable-range fixture as
/// `linkTestUnwindPair`, so their length is independent of the image addresses
/// they carry.
func linkTestLSDAUnwindPair(
  frameAddress: UInt64, executableStart: UInt64, lsdaTarget: UInt64
) -> (frame: [UInt8], header: [UInt8]) {
  func append32(_ value: UInt32, to bytes: inout [UInt8]) {
    for index in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
  }
  func append64(_ value: UInt64, to bytes: inout [UInt8]) {
    for index in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
  }
  var frame: [UInt8] = []
  append32(16, to: &frame)
  append32(0, to: &frame)
  frame += [1, 0x7a, 0x52, 0x4c, 0x42, 0, 1, 0x78, 0, 2, 0, 0]
  let fdeStart = frame.count
  append32(29, to: &frame)
  append32(UInt32(fdeStart + 4), to: &frame)
  append64(executableStart, to: &frame)
  append64(16, to: &frame)
  frame.append(8)
  append64(lsdaTarget, to: &frame)
  append32(0, to: &frame)

  var header: [UInt8] = [1, 0, 3, 3]
  append64(frameAddress, to: &header)
  append32(1, to: &header)
  append32(UInt32(executableStart), to: &header)
  append32(UInt32(frameAddress + UInt64(fdeStart)), to: &header)
  return (frame, header)
}

/// The smallest well-formed LSDA table: format v1, no landing pads, actions
/// or types. It exercises the reference and section-ownership path without
/// hiding the proof behind irrelevant table entries.
func linkTestEmptyLSDA() -> [UInt8] {
  [1, 0, 0, 0, 0, 0, 0]
}

/// A one-entry unwind pair whose CIE carries a P augmentation containing one
/// absolute executable personality-routine target. It shares the fixed-width
/// FDE shape of the ordinary fixture.
func linkTestPersonalityUnwindPair(
  frameAddress: UInt64, executableStart: UInt64, personalityTarget: UInt64
) -> (frame: [UInt8], header: [UInt8]) {
  func append32(_ value: UInt32, to bytes: inout [UInt8]) {
    for index in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
  }
  func append64(_ value: UInt64, to bytes: inout [UInt8]) {
    for index in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
  }
  var frame: [UInt8] = []
  append32(24, to: &frame)
  append32(0, to: &frame)
  frame += [1, 0x7a, 0x52, 0x50, 0x42, 0, 1, 0x78, 0, 10, 0, 0]
  append64(personalityTarget, to: &frame)
  let fdeStart = frame.count
  append32(21, to: &frame)
  append32(UInt32(fdeStart + 4), to: &frame)
  append64(executableStart, to: &frame)
  append64(16, to: &frame)
  frame.append(0)
  append32(0, to: &frame)

  var header: [UInt8] = [1, 0, 3, 3]
  append64(frameAddress, to: &header)
  append32(1, to: &header)
  append32(UInt32(executableStart), to: &header)
  append32(UInt32(frameAddress + UInt64(fdeStart)), to: &header)
  return (frame, header)
}

/// A minimal static position-independent link, shaped like the linker's
/// output for the kernel: code, read-only data, relocated read-only data,
/// writable data, zero-fill, then the dynamic-loader apparatus.
struct StaticLink {
  struct Relocation {
    var offset: UInt64
    var type: UInt32
    var symbol: UInt32 = 0
    var addend: UInt64
  }

  var architecture: KernelImageArchitecture
  var kind: UInt16 = 3
  var codeBytes = 256
  /// The code's bytes, when a test needs particular instructions.
  var code: [UInt8]? = nil
  var readOnlyBytes = 128
  /// Pointer slots in `.data.rel.ro`.
  var relocatedSlots = 600
  /// Exact `.data.rel.ro` input bytes when a test needs a fixed initial word.
  var relocatedContent: [UInt8]? = nil
  /// RELRO native binding sections of a non-kernel image.
  var tirImportContent: [UInt8]? = nil
  var tirFeatureContent: [UInt8]? = nil
  var dataSlots = 16
  var zeroFillBytes: UInt64 = 20000
  /// File-backed and zero-filled thread-local template bytes for non-kernel
  /// roles. Zero leaves the input without TLS sections.
  var tlsDataBytes = 0
  var tlsZeroFillBytes: UInt64 = 0
  var tlsDataAt: UInt64? = nil
  var tlsAlignment: UInt64 = 8
  var relocations: [Relocation]? = nil
  var extraSection: (name: String, flags: UInt64)? = nil
  var extraSectionType: UInt32 = 1
  var extraSectionContent: [UInt8]? = nil
  /// Additional non-loaded metadata input sections.
  var metadataSections: [(name: String, content: [UInt8])] = []
  /// Native dynamic export input sections. The linker input carries them as
  /// allocated sections; the image converter retargets and unloads them.
  var dynamicSymbolBytes: [UInt8]? = nil
  var dynamicStringBytes: [UInt8]? = nil
  /// Where `extraSection` goes; after the dynamic-loader apparatus unless a
  /// test needs it inside a real protection class.
  var extraSectionAddress: UInt64? = nil
  struct AllocatedSection {
    var name: String
    var type: UInt32
    var flags: UInt64
    var address: UInt64
    var content: [UInt8]
  }
  /// Additional allocated sections for fixtures that need a multi-section
  /// protection-class inventory, such as the paired unwind tables.
  var additionalAllocatedSections: [AllocatedSection] = []
  var entryOffset: UInt64 = 16
  var codeFlags: UInt64 = 6

  var page: UInt64 { architecture.pageBytes }
  var relativeType: UInt32 {
    switch architecture {
    case .aarch64: return 1027
    case .x64: return 8
    case .rv64: return 3
    }
  }
  var codeAt: UInt64 { page }
  /// Number of architecture pages reserved for executable content before
  /// read-only content starts. The default preserves the compact fixture
  /// geometry; large scale fixtures reserve the pages their code truly uses.
  var executablePageCount: UInt64 = 1
  var readOnlyAt: UInt64 { (1 + executablePageCount) * page }
  private var readOnlyContentEnd: UInt64 {
    func readOnlyEnd(address: UInt64?, count: Int, flags: UInt64, into end: inout UInt64) {
      guard flags & 0x7 == 2, let address else { return }
      end = max(end, address + UInt64(count))
    }
    var end = readOnlyAt + UInt64(readOnlyBytes)
    if let extraSection {
      readOnlyEnd(
        address: extraSectionAddress, count: extraSectionContent?.count ?? 4,
        flags: extraSection.flags, into: &end)
    }
    for section in additionalAllocatedSections {
      readOnlyEnd(
        address: section.address, count: section.content.count, flags: section.flags, into: &end)
    }
    return end
  }
  var relocatedAt: UInt64 {
    (readOnlyContentEnd + page - 1) / page * page
  }
  var tirImportAt: UInt64 { relocatedAt + UInt64(relocatedSlots * 8) }
  var tirFeatureAt: UInt64 { tirImportAt + UInt64(tirImportContent?.count ?? 0) }
  var dataAt: UInt64 { (relocatedAt + UInt64(relocatedSlots * 8) + 2 * page - 1) / page * page }
  var zeroFillAt: UInt64 { dataAt + UInt64(dataSlots * 8) }
  var dynamicAt: UInt64 { (zeroFillAt + zeroFillBytes + 2 * page) / page * page }

  /// Default relocations: every other relocated slot and every data slot
  /// points at a distinct code address.
  var effectiveRelocations: [Relocation] {
    if let relocations { return relocations }
    var out: [Relocation] = []
    for slot in stride(from: 0, to: relocatedSlots, by: 2) {
      out.append(
        .init(
          offset: relocatedAt + UInt64(slot * 8), type: relativeType,
          addend: codeAt + UInt64(slot % codeBytes)))
    }
    for slot in 0..<dataSlots {
      out.append(
        .init(offset: dataAt + UInt64(slot * 8), type: relativeType, addend: readOnlyAt + 8))
    }
    return out
  }

  func bytes() -> [UInt8] {
    func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
      (0..<MemoryLayout<T>.size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
    var file = [UInt8](repeating: 0, count: 64)
    var names: [UInt8] = [0]
    var headers: [[UInt8]] = [[UInt8](repeating: 0, count: 64)]
    @discardableResult
    func add(
      _ name: String, type: UInt32, flags: UInt64, address: UInt64, content: [UInt8],
      size: UInt64? = nil, entrySize: UInt64 = 0, alignment: UInt64 = 8
    ) -> Int {
      let nameAt = UInt32(names.count)
      names += Array(name.utf8) + [0]
      while file.count % 16 != 0 { file.append(0) }
      let offset = UInt64(file.count)
      file += content
      headers.append(
        le(nameAt) + le(type) + le(flags) + le(address) + le(offset)
          + le(size ?? UInt64(content.count)) + le(UInt32(0)) + le(UInt32(0)) + le(alignment)
          + le(entrySize))
      return headers.count - 1
    }
    var defaultCode = (0..<codeBytes).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) }
    func put32(_ value: UInt32, into bytes: inout [UInt8], at: Int) {
      guard at >= 0, at + 4 <= bytes.count else { return }
      for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
    // Native executables need a real tagged entry even in compact fixtures.
    // Emitting the startup ABI pad by default keeps producer/consumer tests
    // focused on the behavior they mutate rather than on an unrelated invalid
    // entry encoding.
    let entry = Int(entryOffset)
    let tag = TarwinProcessEntry.typeTag
    switch architecture {
    case .aarch64:
      put32(tag, into: &defaultCode, at: entry - 4)
      put32(0xd503_245f, into: &defaultCode, at: entry)
    case .x64:
      if entry - 5 >= 0, entry - 5 < defaultCode.count { defaultCode[entry - 5] = 0xb8 }
      put32(tag, into: &defaultCode, at: entry - 4)
      put32(0xfa1e_0ff3, into: &defaultCode, at: entry)
    case .rv64:
      put32(tag, into: &defaultCode, at: entry - 4)
      put32((tag << 12) | 0x17, into: &defaultCode, at: entry)
    }
    add(
      ".text", type: 1, flags: codeFlags, address: codeAt,
      content: code ?? defaultCode)
    add(
      ".rodata", type: 1, flags: 2, address: readOnlyAt,
      content: (0..<readOnlyBytes).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 5) })
    // Slots hold junk at link time, as with RELA: the addend is authoritative.
    add(
      ".data.rel.ro", type: 1, flags: 3, address: relocatedAt,
      content: relocatedContent ?? [UInt8](repeating: 0xee, count: relocatedSlots * 8))
    if let tirImportContent {
      add(".tirimport", type: 1, flags: 3, address: tirImportAt, content: tirImportContent)
    }
    if let tirFeatureContent {
      add(
        ".tirfeat", type: 1, flags: 3, address: tirFeatureAt, content: tirFeatureContent,
        alignment: 1)
    }
    add(
      ".data", type: 1, flags: 3, address: dataAt,
      content: [UInt8](repeating: 0x11, count: dataSlots * 8))
    add(".bss", type: 8, flags: 3, address: zeroFillAt, content: [], size: zeroFillBytes)
    if tlsDataBytes != 0 || tlsZeroFillBytes != 0 {
      let start = tlsDataAt ?? (zeroFillAt + zeroFillBytes + page - 1) / page * page
      if tlsDataBytes != 0 {
        add(
          ".tdata", type: 1, flags: 0x403, address: start,
          content: (0..<tlsDataBytes).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 9) },
          alignment: tlsAlignment)
      }
      if tlsZeroFillBytes != 0 {
        let zeroStart: UInt64
        if tlsDataBytes == 0 {
          zeroStart = start
        } else {
          let unaligned = start + UInt64(tlsDataBytes)
          zeroStart = (unaligned + tlsAlignment - 1) / tlsAlignment * tlsAlignment
        }
        add(
          ".tbss", type: 8, flags: 0x403, address: zeroStart, content: [],
          size: tlsZeroFillBytes, alignment: tlsAlignment)
      }
    }
    if let extraSection {
      add(
        extraSection.name, type: extraSectionType, flags: extraSection.flags,
        address: extraSectionAddress ?? dynamicAt + 4 * page,
        content: extraSectionContent ?? [1, 2, 3, 4])
    }
    for section in additionalAllocatedSections {
      add(
        section.name, type: section.type, flags: section.flags, address: section.address,
        content: section.content)
    }
    for metadata in metadataSections {
      add(metadata.name, type: 1, flags: 0, address: 0, content: metadata.content, alignment: 1)
    }
    var table: [UInt8] = []
    for relocation in effectiveRelocations {
      table += le(relocation.offset)
      table += le(UInt64(relocation.symbol) << 32 | UInt64(relocation.type))
      table += le(relocation.addend)
    }
    add(".rela.dyn", type: 4, flags: 2, address: dynamicAt, content: table, entrySize: 24)
    add(
      ".dynamic", type: 6, flags: 3, address: dynamicAt + page * 2,
      content: [UInt8](repeating: 0, count: 32), entrySize: 16)
    var symbolHeader: Int?
    if let dynamicSymbolBytes {
      symbolHeader = add(
        ".dynsym", type: 11, flags: 2, address: dynamicAt + page * 3,
        content: dynamicSymbolBytes, entrySize: 24, alignment: 8)
    }
    if let dynamicStringBytes {
      let stringsHeader = add(
        ".dynstr", type: 3, flags: 2, address: dynamicAt + page * 4,
        content: dynamicStringBytes, alignment: 1)
      if let symbolHeader {
        // ELF sh_link and sh_info of `.dynsym`: the linked string-table
        // section and the first nonlocal symbol index.
        var header = headers[symbolHeader]
        for byte in 0..<4 {
          header[40 + byte] = UInt8(truncatingIfNeeded: UInt32(stringsHeader) >> (byte * 8))
          header[44 + byte] = UInt8(truncatingIfNeeded: UInt32(1) >> (byte * 8))
        }
        headers[symbolHeader] = header
      }
    }
    add(".comment", type: 1, flags: 0x30, address: 0, content: Array("linker".utf8))
    let namesAt = UInt32(names.count)
    names += Array(".shstrtab".utf8) + [0]
    while file.count % 16 != 0 { file.append(0) }
    let namesOffset = UInt64(file.count)
    file += names
    headers.append(
      le(namesAt) + le(UInt32(3)) + le(UInt64(0)) + le(UInt64(0)) + le(namesOffset)
        + le(UInt64(names.count)) + le(UInt32(0)) + le(UInt32(0)) + le(UInt64(1)) + le(UInt64(0)))
    while file.count % 8 != 0 { file.append(0) }
    let tableOffset = UInt64(file.count)
    for header in headers { file += header }
    var head: [UInt8] = [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    head += le(kind) + le(architecture.machine) + le(UInt32(1)) + le(codeAt + entryOffset)
    head += le(UInt64(0)) + le(tableOffset) + le(UInt32(0)) + le(UInt16(64)) + le(UInt16(56))
    head += le(UInt16(0)) + le(UInt16(64)) + le(UInt16(headers.count))
    head += le(UInt16(headers.count - 1))
    file.replaceSubrange(0..<64, with: head)
    return file
  }
}
