import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinSecurity
import TarwinSecurityHosted
import XCTest

/// One signed image with one code page: its executable segment, the frame
/// the file holds for that page and the witnesses that prove it. `variant`
/// changes a byte of the code, so two variants are two images. With `data`
/// the image also has a read-only data page (image offset 0x8000) and a
/// writable one (0xc000), each holding bytes of the file. With `records` (and
/// `data`) it is an image the binding installers accept: a section table,
/// empty trap-site and unwind tables in the read-only data, and a `.tirload`
/// section with a relative relocation of the writable page's first slot, an
/// authenticated one of its second and a feature byte. With `tls` (and
/// `records`) the writable page's first `tlsFileBytes` bytes, which hold both
/// relocated slots, are also the image's thread-local template, of
/// `tlsMemoryBytes` in a thread. With `exports` (and `records`) the image is
/// a framework: it has no entry and a dynamic symbol table that exports one
/// word of its read-only data under each name. With `imports` (and `records`)
/// it imports each (module, symbol) as data of a package framework, into the
/// slots from `importSlotRVA` on.
struct CodeImageFixture: @unchecked Sendable {
  let segment: NativeExecutableSegment
  let inspected: InspectedImage
  let pristine: [UInt8]
  let witnesses: [UInt8]
  /// The chaining values the loader keeps for the image (section 25.3).
  let nodes: [BlakeCv]
  /// The whole signed file.
  let file: [UInt8]

  static let readOnlyDataRVA = 0x8000
  static let writableDataRVA = 0xc000
  static let dataFileBytes = 0x200

  /// What the `records` image holds: the slots the loader relocates, the
  /// addresses in the image they hold in the file, and the feature byte.
  static let relativeSlotRVA = writableDataRVA
  static let authenticatedSlotRVA = writableDataRVA + 8
  static let featureByteRVA = writableDataRVA + 0x60
  static let relativeTargetRVA: UInt64 = 0x4010
  static let authenticatedTargetRVA: UInt64 = 0x4040

  /// The first import's slot; each further import takes the next word.
  static let importSlotRVA = writableDataRVA + 0x90
  /// The word the first export names; each further export the next word.
  static let exportRVA = readOnlyDataRVA + 0x40

  static let tlsRVA = writableDataRVA
  static let tlsFileBytes = 0x40
  static let tlsMemoryBytes = 0x60
  static let tlsAlignment = 16

  /// The image's `.tirload` bytes, with `records`.
  var loaderRecords: [UInt8] { inspected.loaderRecords.map { Array(file[$0]) } ?? [] }

  init(
    variant: UInt8 = 0, data: Bool = false, records: Bool = false, tls: Bool = false,
    exports: [String] = [], imports: [(module: String, symbol: String)] = [],
    initializers: Bool = false
  ) throws {
    let framework = !exports.isEmpty
    var file = [UInt8](repeating: 0, count: records ? 0x16000 : data ? 0x15000 : 0x9000)
    func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
      for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(0x464c_457f, 0, 4)
    file[4...6] = [2, 1, 1]
    put(3, 16, 2)
    put(UInt64(ElfMachine.aarch64), 18, 2)
    put(1, 20, 4)
    put(framework ? 0 : 0x4010, 24, 8)
    put(64, 32, 8)
    put(64, 52, 2)
    put(56, 54, 2)
    put(tls ? 6 : data ? 5 : 2, 56, 2)
    func program(_ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: UInt64,
      _ address: UInt64, _ bytes: UInt64)
    {
      let at = 64 + index * 56
      put(type, at, 4)
      put(flags, at + 4, 4)
      put(offset, at + 8, 8)
      put(address, at + 16, 8)
      put(bytes, at + 32, 8)
      put(bytes, at + 40, 8)
      put(type == 1 ? 0x4000 : 1, at + 48, 8)
    }
    program(0, 1, 5, 0x4000, 0x4000, 0x100)
    // `_tarwin_process_start` is a fixed-tag local landing pad, as the
    // startup ABI requires of a signed executable. The entry itself is at
    // 0x4010 so the tag inside the same executable segment precedes it.
    put(UInt64(TarwinProcessEntry.typeTag), 0x400c, 4)
    put(0xd503_245f, 0x4010, 4)  // AArch64 `bti c`
    // The authenticated relocation's target is itself a valid local landing
    // pad whose stored tag is the record's tag, never arbitrary bytes.
    put(0x1234_5678, 0x403c, 4)
    put(0xd503_245f, 0x4040, 4)  // AArch64 `bti c`
    if initializers {
      // Two more fixed-tag local entries for `.tirinit` below. They are in
      // the same executable segment and use one nonzero TVISA type tag.
      put(0xd441_5060, 0x401c, 4)
      put(0xd503_245f, 0x4020, 4)
      put(0xd441_5060, 0x402c, 4)
      put(0xd503_245f, 0x4030, 4)
    }
    let noteProgram = data ? 3 : 1
    let noteStart = data ? 0x14000 : 0x8000
    if data {
      program(1, 1, 4, 0xc000, UInt64(Self.readOnlyDataRVA), UInt64(Self.dataFileBytes))
      program(2, 1, 6, 0x10000, UInt64(Self.writableDataRVA), UInt64(Self.dataFileBytes))
      // The writable memory extends to the end of its page: the rest is
      // zero-filled mutable memory RELRO sealing covers exactly.
      put(0x4000, 64 + 2 * 56 + 40, 8)
      for i in 0..<Self.dataFileBytes {
        file[0xc000 + i] = UInt8(truncatingIfNeeded: i &* 7 &+ 1)
        file[0x10000 + i] = UInt8(truncatingIfNeeded: i &* 13 &+ 5)
      }
    }
    if data {
      // PT_GNU_RELRO covers the writable segment's whole file-backed extent
      // at the same file and image displacement.
      let index = tls ? 5 : 4
      program(index, 0x6474_e552, 4, 0x10000, UInt64(Self.writableDataRVA), UInt64(Self.dataFileBytes))
      put(0x4000, 64 + index * 56 + 40, 8)
    }
    if tls {
      let at = 64 + 4 * 56
      put(7, at, 4)
      put(4, at + 4, 4)
      put(0x10000, at + 8, 8)
      put(UInt64(Self.tlsRVA), at + 16, 8)
      put(UInt64(Self.tlsFileBytes), at + 32, 8)
      put(UInt64(Self.tlsMemoryBytes), at + 40, 8)
      put(UInt64(Self.tlsAlignment), at + 48, 8)
    }
    var notePosition = noteStart
    func note(_ type: UInt64, _ desc: [UInt8], _ patch: ((Int) -> Void)? = nil) {
      let at = notePosition
      put(8, at, 4)
      put(UInt64(desc.count), at + 4, 4)
      put(type, at + 8, 4)
      file[at + 12..<at + 20] = Array("Tessera\0".utf8)[...]
      file[at + 20..<at + 20 + desc.count] = desc[...]
      patch?(at + 20)
      notePosition += 20 + ((desc.count + 3) & ~3)
    }
    var buildIDAt = 0
    note(1, [UInt8](repeating: 0, count: 32)) { buildIDAt = $0 }
    let chain = Array(#"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#.utf8)
    var signature = [UInt8](repeating: 0, count: 8 + chain.count + 64 + 3309)
    signature[0] = 0x54; signature[1] = 0x53; signature[2] = 0x47; signature[3] = 0x31
    for i in 0..<4 { signature[4 + i] = UInt8(truncatingIfNeeded: chain.count >> (8 * i)) }
    signature[8..<8 + chain.count] = chain[...]
    note(2, signature)
    note(3, Array("[]".utf8))
    note(4, [26, 11, 1, 26, 11, 1, 26, 11, 1])
    // The target the image was compiled for: the base AArch64 profile, its
    // features sorted, vectors fixed at scale one.
    func field(_ name: String) -> [UInt8] { [UInt8(name.utf8.count), 0] + Array(name.utf8) }
    let features =
      "crc lse lse2 rdm rcpc rcpc2 jscvt fcma dotprod frintts flagm flagm2 sb ssbs bti pauth fp16"
      .split(separator: " ").map(String.init).sorted()
    note(5, field("aarch64.base") + [UInt8(features.count), 0] + features.flatMap(field) + [1, 1])
    note(7, framework ? [1, 1] : [0, 0])
    let noteBytes = notePosition - noteStart
    program(noteProgram, 4, 4, UInt64(noteStart), 0, UInt64(noteBytes))
    if records {
      // The slots, as a linker leaves them: addresses in the image.
      put(Self.relativeTargetRVA, 0x10000, 8)
      put(Self.authenticatedTargetRVA, 0x10008, 8)
      // An empty trap-site table, an unwind index without entries and a
      // terminated frame section, in the read-only data.
      let tables = 0xc000 + 0x100
      put(0, tables, 4)
      file[tables + 8..<tables + 15] = [1, 0x1a, 1, 0xff, 4, 0, 0]
      put(0, tables + 16, 4)
      func word(_ value: UInt64, _ bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
      }
      let feature = Array("feature".utf8)
      var importTable: [UInt8] = []
      for (index, entry) in imports.enumerated() {
        importTable += word(UInt64(Self.importSlotRVA + index * 8), 8) + [1, 1]
        importTable += [UInt8](repeating: 0, count: 16) + word(0, 4)
        importTable += word(UInt64(entry.module.utf8.count), 2) + Array(entry.module.utf8)
        importTable += word(UInt64(entry.symbol.utf8.count), 2) + Array(entry.symbol.utf8)
      }
      let loaderTables: [[UInt8]] = [
        word(UInt64(Self.relativeSlotRVA), 8),
        word(UInt64(Self.authenticatedSlotRVA), 8) + word(0x1234_5678, 4),
        importTable, [], [], [], word(0, 4),
        word(UInt64(Self.featureByteRVA), 8) + word(UInt64(feature.count), 2) + feature,
      ]
      let counts: [UInt64] = [1, 1, UInt64(imports.count), 0, 0, 0, 1, 1]
      var position = 16 + 16 * loaderTables.count
      let total = position + loaderTables.reduce(0) { $0 + $1.count }
      var section: [UInt8] = [84, 76, 68, 49, 1, 0, UInt8(loaderTables.count), 0]
      section += word(UInt64(total), 4) + [0, 0, 0, 0]
      for (index, table) in loaderTables.enumerated() {
        section += word(UInt64(position), 4) + word(UInt64(table.count), 4)
          + word(counts[index], 4) + [0, 0, 0, 0]
        position += table.count
      }
      for table in loaderTables { section += table }
      // `.tirimport` at writableDataRVA + 0x80: the four count words of
      // its header, then initially zero contiguous slots. These fixture
      // imports are all data imports, so the function, runtime and dispatch
      // counts are zero and the data slots begin at importSlotRVA.
      let importHeaderAt = 0x10000 + 0x80
      for i in 0..<16 + imports.count * 8 { file[importHeaderAt + i] = 0 }
      put(UInt64(imports.count), importHeaderAt + 4, 4)
      let sectionAt = 0x15000
      file[sectionAt..<sectionAt + section.count] = section[...]

      let sectionTableAt = 0x15400
      let namesAt = 0x15700
      let baseSectionCount = framework ? 11 : 8
      put(UInt64(sectionTableAt), 40, 8)
      put(64, 58, 2)
      put(UInt64(baseSectionCount + (initializers ? 1 : 0)), 60, 2)
      var names: [UInt8] = [0]
      func name(_ text: String) -> UInt64 {
        let at = names.count
        names += Array(text.utf8) + [0]
        return UInt64(at)
      }
      func header(_ index: Int, _ text: String, _ type: UInt64, _ flags: UInt64,
        _ address: UInt64, _ offset: UInt64, _ size: UInt64)
      {
        let at = sectionTableAt + index * 64
        put(name(text), at, 4)
        put(type, at + 4, 4)
        put(flags, at + 8, 8)
        put(address, at + 16, 8)
        put(offset, at + 24, 8)
        put(size, at + 32, 8)
      }
      // TVISA orders the loadable sections it names. A framework's read-only
      // export data therefore precedes the unwind and trap metadata even
      // though its compact fixture uses no other read-only sections.
      var sectionIndex = 1
      var rodataIndex = 0
      if framework {
        rodataIndex = sectionIndex
        header(
          sectionIndex, ".rodata", 1, 2, UInt64(Self.exportRVA),
          UInt64(0xc000 + Self.exportRVA - Self.readOnlyDataRVA),
          UInt64(8 * exports.count))
        sectionIndex += 1
      }
      let address = UInt64(Self.readOnlyDataRVA + 0x100)
      header(sectionIndex, ".eh_frame_hdr", 1, 2, address + 8, UInt64(tables + 8), 7)
      sectionIndex += 1
      header(sectionIndex, ".eh_frame", 1, 2, address + 16, UInt64(tables + 16), 4)
      sectionIndex += 1
      header(sectionIndex, ".tirtrap", 1, 2, address, UInt64(tables), 4)
      sectionIndex += 1
      header(
        sectionIndex, ".tirimport", 1, 3, UInt64(Self.writableDataRVA + 0x80),
        UInt64(0x10080), UInt64(16 + imports.count * 8))
      sectionIndex += 1
      header(
        sectionIndex, ".tirfeat", 1, 3, UInt64(Self.featureByteRVA),
        UInt64(0x10060), 1)
      sectionIndex += 1
      header(sectionIndex, ".tirload", 1, 0, 0, UInt64(sectionAt), UInt64(section.count))
      sectionIndex += 1
      let stringsIndex = sectionIndex
      put(UInt64(stringsIndex), 62, 2)
      let stringsName = name(".shstrtab")
      let at = sectionTableAt + stringsIndex * 64
      put(stringsName, at, 4)
      put(3, at + 4, 4)
      put(UInt64(namesAt), at + 24, 8)
      put(UInt64(names.count), at + 32, 8)
      sectionIndex += 1
      if framework {
        let dynsymIndex = sectionIndex
        let dynstrIndex = sectionIndex + 1
        let symbolsAt = 0x15800
        let stringsAt = 0x15a00
        var symbols = [UInt8](repeating: 0, count: 24)
        var strings: [UInt8] = [0]
        for (index, export) in exports.enumerated() {
          let at = strings.count
          strings += Array(export.utf8) + [0]
          symbols += word(UInt64(at), 4) + [0x11, 0] + word(UInt64(rodataIndex), 2)
            + word(UInt64(Self.exportRVA + index * 8), 8) + word(8, 8)
        }
        header(dynsymIndex, ".dynsym", 11, 0, 0, UInt64(symbolsAt), UInt64(symbols.count))
        put(UInt64(dynstrIndex), sectionTableAt + dynsymIndex * 64 + 40, 4)
        put(1, sectionTableAt + dynsymIndex * 64 + 44, 4)
        put(8, sectionTableAt + dynsymIndex * 64 + 48, 8)
        put(24, sectionTableAt + dynsymIndex * 64 + 56, 8)
        header(dynstrIndex, ".dynstr", 3, 0, 0, UInt64(stringsAt), UInt64(strings.count))
        file[symbolsAt..<symbolsAt + symbols.count] = symbols[...]
        file[stringsAt..<stringsAt + strings.count] = strings[...]
      }
      if initializers {
        // `.tirinit` v1: two canonical records, priority 3 before priority 4.
        // The section is unloaded metadata (flags zero), so it describes the
        // signed image without itself becoming process memory.
        let initializersAt = 0x15c00
        header(baseSectionCount, ".tirinit", 1, 0, 0, UInt64(initializersAt), 56)
        put(0x494e_4954, initializersAt, 4)  // bytes "TINI"
        put(1, initializersAt + 4, 2)
        put(2, initializersAt + 8, 4)
        put(0x4020, initializersAt + 16, 8)
        put(0xd441_5060, initializersAt + 24, 4)
        put(3, initializersAt + 28, 2)
        put(7, initializersAt + 32, 4)
        put(0x4030, initializersAt + 36, 8)
        put(0xd441_5060, initializersAt + 44, 4)
        put(4, initializersAt + 48, 2)
        put(8, initializersAt + 52, 4)
      }
      // Later section headers add names after `.shstrtab` itself is written;
      // publish the final string-table size only once every name exists.
      put(UInt64(names.count), sectionTableAt + stringsIndex * 64 + 32, 8)
      file[namesAt..<namesAt + names.count] = names[...]
    }
    // Canonical non-segment bytes on the first code page prove that prepare
    // verifies the signed file page before erasing bytes outside p_filesz.
    for i in 0x100..<0x180 { file[0x4000 + i] = UInt8(truncatingIfNeeded: i) }
    file[0x4000] = variant
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    let root = try file.withUnsafeBytes { bytes in
      let image = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: !framework))
      var stack = [BlakeCv](repeating: zero, count: 54)
      return try stack.withUnsafeMutableBufferPointer {
        try XCTUnwrap(nativeSigningID(bytes, image: image, scratch: $0))
      }
    }
    let words = [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
    for word in 0..<8 {
      for byte in 0..<4 {
        file[buildIDAt + word * 4 + byte] = UInt8(truncatingIfNeeded: words[word] >> (byte * 8))
      }
    }
    let zeroCv = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    var nodes = [BlakeCv](
      repeating: zeroCv, count: try XCTUnwrap(NativePageIndex.capacity(fileBytes: file.count)))
    let pair = try file.withUnsafeBytes { fileBytes in
      let image = try XCTUnwrap(
        inspectELF(
          fileBytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
          finalized: false, requiresEntry: !framework))
      let index = try nodes.withUnsafeMutableBufferPointer {
        try XCTUnwrap(NativePageIndex(file: fileBytes, image: image, storage: $0))
      }
      return (
        try XCTUnwrap(
          NativeExecutableSegment(file: fileBytes, image: image, programHeader: 64, index: index)),
        image
      )
    }
    let made = pair.0
    segment = made
    inspected = pair.1
    let offset = Int(try XCTUnwrap(made.fileOffset(pageRVA: made.rva)))
    pristine = Array(file[offset..<offset + Int(made.pageSize)])
    var proof = [UInt8](repeating: 0, count: 4096)
    let count = try nodes.withUnsafeBufferPointer { nodeBytes in
      try proof.withUnsafeMutableBytes { output in
        try XCTUnwrap(made.witnesses(pageRVA: made.rva, nodes: nodeBytes, into: output))
      }
    }
    witnesses = Array(proof[..<count])
    self.nodes = nodes
    self.file = file
  }

  /// The code page with one bit changed after signing.
  var tampered: [UInt8] {
    var frame = pristine
    frame[0] ^= 1
    return frame
  }

  /// One page-in of `frame` for the instance `image` names in `data`.
  func pageIn(
    _ frame: [UInt8], _ image: CodeSigningReference, in data: HostedProtectedData
  ) -> ProtectedCodePageResult {
    var frame = frame
    return frame.withUnsafeMutableBufferPointer { bytes in
      witnesses.withUnsafeBufferPointer {
        data.pageIn(segment, image: image, pageRVA: segment.rva, frame: bytes, witnesses: $0)
      }
    }
  }
}
