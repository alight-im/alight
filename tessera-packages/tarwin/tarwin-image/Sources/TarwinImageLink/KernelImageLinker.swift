import TarwinImage
import TarwinLoader
import TarwinSecurity

// Tarwin §7.5 and IMAGE-WIRE. A static position-independent link (a
// conventional ET_DYN carrying `.rela.dyn`, `.dynamic` and friends) becomes
// the unsigned Tessera-profile image of its role:
//
// - every dynamic relocation must be the architecture's relative relocation
//   or a consumed source binding fixup; a relative addend is stored in the
//   slot and the slot is recorded in the output `.tirload` relative table,
//   which this converter alone emits from RELA;
// - non-relative loader evidence of an input `.tirload` is carried exactly
//   into the re-emitted directory, with DISPATCH64 source fixups bound through
//   their immutable fallback words into the TLD1 v2 field table and with
//   `.tirimport`, `.tirfeat` and dispatch-field placement proved through the
//   link consumer before return;
// - the dynamic linking apparatus is removed: no PT_DYNAMIC, no PT_INTERP,
//   no dynamic-loader symbol resolution apparatus;
// - code, read-only data, relocated read-only data and writable data become
//   page-separated PT_LOADs that are never writable and executable;
// - the Tessera notes carry the role, train, CPU target and BLAKE3 build
//   identifier. The result is the unsigned intermediate of IMAGE-WIRE; the
//   signer adds note 2.

private enum SegmentClass: Int {
  case code = 0
  case readOnly = 1
  case relocated = 2
  case data = 3
  // Thread-local template storage is writable image data, but the template
  // is one contiguous object of its own so PT_TLS can name exactly it.
  case tls = 4

  var flags: UInt32 {
    switch self {
    case .code: return 5
    case .readOnly: return 4
    case .relocated, .data, .tls: return 6
    }
  }
}

private struct InputSection {
  var index: UInt64
  var name: String
  var type: UInt32
  var flags: UInt64
  var address: UInt64
  var offset: UInt64
  var size: UInt64
  var alignment: UInt64
  var segment: SegmentClass
  var fileBacked: Bool { type != 8 }
}

/// A non-loaded metadata section the conversion carries into the signed
/// image bytes rather than into a memory protection class.
private struct InputMetadataSection {
  var name: String
  var offset: UInt64
  var size: UInt64
}

/// The input link's loader-record evidence. It is metadata for conversion,
/// never a section retained in the output in its input form.
private struct InputLoaderRecordSection {
  var offset: UInt64
  var size: UInt64
  var address: UInt64
  var allocated: Bool
}

/// The input link's native dynamic export table. The converter validates it
/// and emits it as non-loaded metadata; the dynamic-loader tables beside it
/// still never enter the image.
private struct InputDynamicSymbolTable {
  var index: UInt64
  var offset: UInt64
  var size: UInt64
  var link: UInt32
  var firstNonlocal: UInt32
}

private struct InputDynamicStringTable {
  var index: UInt64
  var offset: UInt64
  var size: UInt64
}

private struct Reader {
  let bytes: [UInt8]
  func has(_ at: UInt64, _ count: UInt64) -> Bool {
    at <= UInt64(bytes.count) && count <= UInt64(bytes.count) - at
  }
  func load<T: FixedWidthInteger>(_ at: UInt64) -> T {
    precondition(has(at, UInt64(MemoryLayout<T>.size)))
    return bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: Int(at), as: T.self)) }
  }
  func u16(_ at: UInt64) -> UInt16 { load(at) }
  func u32(_ at: UInt64) -> UInt32 { load(at) }
  func u64(_ at: UInt64) -> UInt64 { load(at) }
}

/// The retained section inventory of a kernel image and the protection
/// class and ELF shape each name must have.
private func segmentClass(name: String, type: UInt32, flags: UInt64, role: ImageRole) -> SegmentClass? {
  let allocated: UInt64 = 2
  let writable: UInt64 = 1
  let executable: UInt64 = 4
  // SHF_MERGE, SHF_STRINGS and architecture hints carry no protection.
  let protection = flags & (allocated | writable | executable)
  switch name {
  case ".text.startup", ".text", ".text.cold":
    return type == 1 && protection == allocated | executable ? .code : nil
  case ".eh_frame_hdr", ".eh_frame", ".tirlsda":
    // Tarwin §8.1 rule 4: the kernel is built without unwind tables or the
    // language-specific unwinding data interpreted beside them. They remain
    // part of the inventory of the other boot-set images, whose runtimes
    // report unwinding through them.
    guard role != .kernel else { return nil }
    return type == 1 && protection == allocated ? .readOnly : nil
  case ".rodata", ".tirtrap":
    return type == 1 && protection == allocated ? .readOnly : nil
  case ".data.rel.ro":
    return type == 1 && protection & ~writable == allocated ? .relocated : nil
  case ".tirimport", ".tirfeat":
    // IM-002's kernel inventory ends at relocated read-only data, writable
    // data and zero-fill. Native binding imports and feature records are
    // RELRO machinery of the other boot-set roles, not of the kernel.
    guard role != .kernel else { return nil }
    return type == 1 && protection & ~writable == allocated ? .relocated : nil
  case ".data":
    return type == 1 && protection == allocated | writable ? .data : nil
  case ".bss":
    return type == 8 && protection == allocated | writable ? .data : nil
  case ".tdata":
    // TLS sections carry SHF_TLS (0x400) in addition to their writable
    // allocated protection. The kernel has no loader to establish thread
    // blocks, so section 7.5 keeps TLS out of kernel images.
    guard role != .kernel, flags & 0x400 != 0 else { return nil }
    return type == 1 && protection == allocated | writable ? .tls : nil
  case ".tbss":
    guard role != .kernel, flags & 0x400 != 0 else { return nil }
    return type == 8 && protection == allocated | writable ? .tls : nil
  default:
    return nil
  }
}

/// Allocated sections of a static-PIE link that exist only for a dynamic
/// loader. No Tessera image carries them; `.dynsym` and `.dynstr` are not in
/// this set because TVISA reuses those ELF containers for native exports.
private let dynamicApparatus: Set<String> = [
  ".rela.dyn", ".dynamic", ".hash", ".gnu.hash",
]

/// Non-loaded native-image metadata whose bytes are signed image evidence but
/// never memory of a protection class. The order is TVISA's section-inventory
/// order; the consumer validates the formats that have one.
private let nativePassThroughMetadata = [
  ".tirgpu", ".ridlmeta", ".tirdeps", ".tirbridge", ".tirrt",
]

/// Layout evidence returned by the native-image producer. `extents` is the
/// role-independent protection-class shape; the §7.6 kernel byte ceiling is
/// enforced while linking a kernel, not by making every other role borrow the
/// kernel's lattice constraint.
public struct KernelImageLayout: Equatable, Sendable {
  public let entry: UInt64
  public let extents: NativeImageExtents
  public let relativeRelocationCount: Int
}

public struct LinkedKernelImage: Sendable {
  public let bytes: [UInt8]
  public let layout: KernelImageLayout
  /// BLAKE3-256 build identifier, as stored in note 1.
  public let buildID: [UInt8]
}

private func relativeRelocationType(_ architecture: KernelImageArchitecture) -> UInt32 {
  switch architecture {
  case .aarch64: return 1027
  case .x64: return 8
  case .rv64: return 3
  }
}

/// Whether the instruction at `address` accepts an indirect branch under
/// the architecture's forward-edge enforcement: `endbr64` on x64; `bti c`,
/// `bti j`, `bti jc` or a `paciasp`/`pacibsp` prologue on aarch64; a
/// four-byte-aligned `lpad` on rv64.
func isLandingPad(
  _ architecture: KernelImageArchitecture, at address: UInt64, instruction: UInt32
) -> Bool {
  switch architecture {
  case .x64:
    return instruction == 0xfa1e_0ff3
  case .aarch64:
    return address % 4 == 0
      && [0xd503_245f, 0xd503_249f, 0xd503_24df, 0xd503_233f, 0xd503_237f].contains(instruction)
  case .rv64:
    // AUIPC with destination x0; any label.
    return address % 4 == 0 && instruction & 0xfff == 0x017
  }
}

private func note(_ type: UInt32, _ descriptor: [UInt8]) -> [UInt8] {
  var out = le32(8) + le32(UInt32(descriptor.count)) + le32(type)
  out += Array("Tessera".utf8) + [0]
  out += descriptor
  while out.count % 4 != 0 { out.append(0) }
  return out
}

private func little32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << ($1 * 8) }
}

/// The typed local-entry check of IMAGE-WIRE's initializer table, applied
/// to the output image's one executable load. `entry` is an image RVA; in
/// this producer file offsets and RVAs of load bytes are the same.
private func validInitializerEntry(
  _ entry: UInt64, tag: UInt32, architecture: KernelImageArchitecture,
  image: [UInt8], codeStart: UInt64, codeFileEnd: UInt64
) -> Bool {
  let before: UInt64 = architecture == .x64 ? 5 : 4
  guard entry & 15 == 0, entry >= before else { return false }
  let start = entry - before
  guard start >= codeStart else { return false }
  let displacement = start - codeStart
  let fileBytes = codeFileEnd - codeStart
  guard displacement <= fileBytes else { return false }
  guard before + 4 <= fileBytes - displacement, entry <= UInt64(image.count)
  else { return false }
  let at = Int(entry)
  guard little32(image, at - 4) == tag else { return false }
  switch architecture {
  case .aarch64:
    return little32(image, at) == 0xd503_245f
  case .x64:
    return image[at - 5] == 0xb8 && little32(image, at) == 0xfa1e_0ff3
  case .rv64:
    return little32(image, at) == (tag << 12 | 0x17)
  }
}

/// Validate the complete canonical `.tirinit` v1 table the linker carries.
/// The consumer sorts nothing: order, reserved fields, function indexes and
/// every typed native entry are producer-checked before the bytes are signed.
/// TarwinLoader's initializer entry point requires an already signed image,
/// so the unsigned producer cannot call it here; this mirrors its exact v1
/// checks and the linker tests prove the carried table through that consumer
/// after signature preparation.
private func validInitializerTable(
  _ table: [UInt8], architecture: KernelImageArchitecture,
  image: [UInt8], codeStart: UInt64, codeFileEnd: UInt64
) -> Bool {
  func u16(_ at: Int) -> UInt16 { UInt16(table[at]) | UInt16(table[at + 1]) << 8 }
  func u32(_ at: Int) -> UInt32 { little32(table, at) }
  func u64(_ at: Int) -> UInt64 {
    (0..<8).reduce(0) { $0 | UInt64(table[at + $1]) << ($1 * 8) }
  }
  guard table.count >= 16, (table.count - 16) % 20 == 0,
    u32(0) == 0x494e_4954, u16(4) == 1, u16(6) == 0, u32(12) == 0
  else { return false }
  let count = Int(u32(8))
  guard count != 0, count == (table.count - 16) / 20, count < 1 << 28 else { return false }
  var previousPriority: UInt16 = 0
  var previousIndex: UInt32 = 0
  var first = true
  for index in 0..<count {
    let at = 16 + index * 20
    let entry = u64(at)
    let tag = u32(at + 8)
    let priority = u16(at + 12)
    let functionIndex = u32(at + 16)
    guard tag != 0, u16(at + 14) == 0, functionIndex < 1 << 28,
      validInitializerEntry(
        entry, tag: tag, architecture: architecture, image: image,
        codeStart: codeStart, codeFileEnd: codeFileEnd)
    else { return false }
    if !first {
      guard priority > previousPriority
        || (priority == previousPriority && functionIndex > previousIndex)
      else { return false }
    }
    first = false
    previousPriority = priority
    previousIndex = functionIndex
  }
  return true
}

/// Convert a static position-independent kernel link into the unsigned
/// Tessera-profile kernel image for `architecture`.
///
/// With `requireLandingPads` the link also proves the image's forward-edge
/// shape (Tarwin §13.14): every relocated pointer into the code names a
/// landing pad, so no code address stored in data can be reached by an
/// indirect branch the processor would refuse. `nonBranchTargets` are the image
/// offsets in the code that the kernel stores but never branches to (the
/// vector table or trap entry the processor enters by exception, the code's
/// boundary); they are the only code pointers allowed to name anything else.
public func linkKernelImage(
  _ input: [UInt8], architecture: KernelImageArchitecture, metadata: KernelImageMetadata,
  requireLandingPads: Bool = false, nonBranchTargets: [UInt64] = []
) throws(KernelLinkError) -> LinkedKernelImage {
  let r = Reader(bytes: input)
  let page = architecture.pageBytes
  guard input.count >= 64, r.u32(0) == 0x464c_457f, input[4] == 2, input[5] == 1 else {
    throw .notPositionIndependentELF("not a little-endian ELF64 file")
  }
  guard r.u16(16) == 3 else {
    throw .notPositionIndependentELF("not ET_DYN: the kernel must be linked position independent")
  }
  guard r.u16(18) == architecture.machine else {
    throw .notPositionIndependentELF("machine does not match the architecture")
  }
  let sectionOffset = r.u64(40)
  let sectionCount = UInt64(r.u16(60))
  let nameIndex = UInt64(r.u16(62))
  guard r.u16(58) == 64, sectionCount > 1, nameIndex < sectionCount,
    r.has(sectionOffset, sectionCount * 64)
  else { throw .notPositionIndependentELF("missing or malformed section table") }
  let namesAt = r.u64(sectionOffset + nameIndex * 64 + 24)
  let namesSize = r.u64(sectionOffset + nameIndex * 64 + 32)
  guard r.has(namesAt, namesSize) else {
    throw .notPositionIndependentELF("malformed section names")
  }
  func name(_ at: UInt64) throws(KernelLinkError) -> String {
    guard at < namesSize else { throw .notPositionIndependentELF("malformed section name") }
    var end = namesAt + at
    while end < namesAt + namesSize, input[Int(end)] != 0 { end += 1 }
    guard end < namesAt + namesSize else {
      throw .notPositionIndependentELF("unterminated section name")
    }
    return String(decoding: input[Int(namesAt + at)..<Int(end)], as: UTF8.self)
  }

  // Classify every section. Anything allocated must be either part of the
  // kernel inventory or dynamic-loader apparatus that is dropped.
  var sections: [InputSection] = []
  var initializers: InputMetadataSection?
  var inputLoaderRecords: InputLoaderRecordSection?
  var passThroughMetadata: [String: InputMetadataSection] = [:]
  var dynamicSymbols: InputDynamicSymbolTable?
  var dynamicStrings: InputDynamicStringTable?
  var dropped: [Range<UInt64>] = []
  var relocationTables: [Range<UInt64>] = []
  for index in 1..<sectionCount {
    let at = sectionOffset + index * 64
    let type = r.u32(at + 4)
    let flags = r.u64(at + 8)
    let address = r.u64(at + 16)
    let offset = r.u64(at + 24)
    let size = r.u64(at + 32)
    let sectionName = try name(UInt64(r.u32(at)))
    // SHT_REL, SHT_RELR and Android packed forms hide relocations this
    // linker would otherwise never see.
    if type == 9 || type == 19 || type >= 0x6000_0001 && type <= 0x6000_0002 {
      if size != 0 { throw .relocation("unsupported relocation table \(sectionName)") }
      continue
    }
    if type == 4 {
      guard r.has(offset, size), size % 24 == 0, r.u64(at + 56) == 24 else {
        throw .relocation("malformed relocation table \(sectionName)")
      }
      // Only the dynamic table of the final link is expected; a table that
      // applies to a section (sh_info != 0) means the input is relocatable.
      if flags & 2 == 0 && size != 0 {
        throw .relocation("static relocation table \(sectionName) in a final link")
      }
      if size != 0 { relocationTables.append(offset..<(offset + size)) }
      if flags & 2 != 0 && size != 0 {
        guard address <= UInt64.max - size else { throw .layout("section \(sectionName) wraps") }
        dropped.append(address..<(address + size))
      }
      continue
    }
    if sectionName == ".dynsym" || sectionName == ".dynstr" {
      // TVISA §6.3's native export table is not the dynamic loader's symbol
      // resolution apparatus in a Tarwin image. It is carried for the roles
      // that export RIDL members, but only after its exact ELF container and
      // every export target validate.
      guard r.has(offset, size), flags & ~2 == 0,
        (flags == 0) == (address == 0)
      else { throw .metadata("\(sectionName) is not a valid input dynamic-table section") }
      if sectionName == ".dynsym" {
        guard dynamicSymbols == nil, type == 11, size % 24 == 0,
          r.u64(at + 48) == 8, r.u64(at + 56) == 24
        else { throw .metadata(".dynsym is not an ELF64 dynamic symbol table") }
        if size != 0 {
          dynamicSymbols = InputDynamicSymbolTable(
            index: index, offset: offset, size: size,
            link: r.u32(at + 40), firstNonlocal: r.u32(at + 44))
        }
      } else {
        guard dynamicStrings == nil, type == 3 else {
          throw .metadata(".dynstr is not an ELF string table")
        }
        if size != 0 {
          dynamicStrings = InputDynamicStringTable(index: index, offset: offset, size: size)
        }
      }
      if flags & 2 != 0 {
        guard address <= UInt64.max - size else { throw .layout("section \(sectionName) wraps") }
        dropped.append(address..<(address + size))
      }
      continue
    }
    if sectionName == ".tirload" {
      // The static link's loader evidence is an input contract, not output
      // bytes. A read-only allocated spelling is accepted because ELF linkers
      // commonly place the section beside read-only data; either spelling is
      // re-emitted as the image's one non-loaded `.tirload` after conversion.
      guard inputLoaderRecords == nil, type == 1, size != 0, r.has(offset, size),
        (flags == 0 && address == 0) || (flags == 2 && address != 0)
      else { throw .metadata(".tirload is not one input loader-record section") }
      if flags == 2 {
        guard address <= UInt64.max - size else { throw .layout(".tirload wraps") }
      }
      inputLoaderRecords = InputLoaderRecordSection(
        offset: offset, size: size, address: address, allocated: flags == 2)
      continue
    }
    if sectionName == ".tirinit" {
      // The native initializer list is signed metadata, never memory of the
      // protection classes above. One non-loaded nonempty SHT_PROGBITS input
      // section is carried; an allocated or empty one would either lie about
      // memory layout or be the empty table the wire format forbids.
      guard initializers == nil, type == 1, flags == 0, address == 0, size != 0 else {
        throw .metadata(".tirinit is not one non-loaded initializer table")
      }
      guard r.has(offset, size) else { throw .layout(".tirinit outside the file") }
      initializers = InputMetadataSection(name: sectionName, offset: offset, size: size)
      continue
    }
    if nativePassThroughMetadata.contains(sectionName) {
      // These sections travel inside the signed artifact exactly as metadata.
      // The consumer proves their formats; copying them into memory or dropping
      // them would make an exporting framework lose the contract its exports
      // and imports are interpreted through.
      guard type == 1, flags == 0, address == 0, size != 0,
        passThroughMetadata[sectionName] == nil, r.has(offset, size)
      else { throw .metadata("\(sectionName) is not one non-loaded metadata section") }
      passThroughMetadata[sectionName] = InputMetadataSection(
        name: sectionName, offset: offset, size: size)
      continue
    }
    guard flags & 2 != 0, size != 0 else { continue }
    guard address <= UInt64.max - size else { throw .layout("section \(sectionName) wraps") }
    if dynamicApparatus.contains(sectionName) {
      dropped.append(address..<(address + size))
      continue
    }
    guard type != 7 else {
      throw .foreignSection(sectionName)
    }
    guard
      let segment = segmentClass(name: sectionName, type: type, flags: flags, role: metadata.role)
    else {
      throw .foreignSection(sectionName)
    }
    if type != 8 {
      guard r.has(offset, size) else { throw .layout("section \(sectionName) outside the file") }
    }
    let alignment = max(1, r.u64(at + 48))
    if segment == .tls {
      guard alignment & (alignment - 1) == 0 else {
        throw .layout("TLS section \(sectionName) alignment is not a power of two")
      }
    }
    sections.append(
      InputSection(
        index: index, name: sectionName, type: type, flags: flags & 0x407, address: address,
        offset: offset, size: size, alignment: alignment, segment: segment))
  }
  sections.sort { $0.address < $1.address }
  if let inputLoaderRecords, inputLoaderRecords.allocated {
    let loaderRange = inputLoaderRecords.address..<(inputLoaderRecords.address + inputLoaderRecords.size)
    for section in sections
    where section.address < loaderRange.upperBound && loaderRange.lowerBound < section.address + section.size
    {
      throw .metadata(".tirload overlaps allocated image content")
    }
  }

  // One PT_LOAD per protection class, in class order, never sharing a page.
  // TLS is writable data but a load object of its own: PT_TLS must name one
  // contiguous template inside exactly one PT_LOAD.
  struct Load {
    var start: UInt64
    var fileEnd: UInt64
    var memoryEnd: UInt64
  }
  var loads: [SegmentClass: Load] = [:]
  var seenNames: Set<String> = []
  var previousEnd: UInt64 = 0
  var previousClass = -1
  for section in sections {
    guard seenNames.insert(section.name).inserted else {
      throw .layout("section \(section.name) appears twice")
    }
    guard section.address >= previousEnd else {
      throw .layout("section \(section.name) overlaps its predecessor")
    }
    guard section.segment.rawValue >= previousClass else {
      throw .layout("section \(section.name) is out of protection order")
    }
    let end = section.address + section.size
    if var load = loads[section.segment] {
      if section.fileBacked {
        guard load.fileEnd == load.memoryEnd else {
          throw .layout("file-backed \(section.name) follows zero-fill memory")
        }
        load.fileEnd = end
      }
      load.memoryEnd = end
      loads[section.segment] = load
    } else {
      guard section.address % page == 0 else {
        throw .layout("\(section.name) does not start its protection class on a page boundary")
      }
      if previousClass >= 0 {
        guard section.address >= (previousEnd + page - 1) / page * page else {
          throw .layout("\(section.name) shares a page with a different protection")
        }
      }
      loads[section.segment] = Load(
        start: section.address, fileEnd: section.fileBacked ? end : section.address,
        memoryEnd: end)
    }
    previousEnd = end
    previousClass = section.segment.rawValue
  }
  let tlsSections = sections.filter { $0.segment == .tls }
  var tlsAlignment: UInt64 = 1
  if !tlsSections.isEmpty {
    var sawZeroFillTLS = false
    for section in tlsSections {
      if section.name == ".tbss" { sawZeroFillTLS = true }
      if section.name == ".tdata" {
        guard !sawZeroFillTLS else {
          throw .layout(".tdata follows .tbss in the TLS template")
        }
      }
      guard section.address % section.alignment == 0 else {
        throw .layout("TLS section \(section.name) is not aligned")
      }
      tlsAlignment = max(tlsAlignment, section.alignment)
    }
    guard let firstTLS = tlsSections.first, firstTLS.address % tlsAlignment == 0 else {
      throw .layout("the TLS template does not start at its alignment")
    }
  }

  // A non-kernel image's `.dynsym` is its native RIDL export table, not the
  // dynamic loader apparatus the conversion removes. Carry it as non-loaded
  // metadata only when it is exactly the export container the consumer
  // admits: the first zero symbol, then global default-visibility function
  // or object exports naming bytes of this same image. Undefined or local
  // input symbols are not dropped into an image that would silently lose its
  // contract; they refuse the link.
  var exportedSymbols: [UInt8]?
  var exportedStrings: [UInt8]?
  // An empty input table is a linker implementation detail with no exports to
  // preserve. A nonempty one is meaningful only as the pair TVISA defines.
  if dynamicSymbols != nil || dynamicStrings != nil {
    guard let symbolTable = dynamicSymbols, let stringTable = dynamicStrings,
      symbolTable.link == UInt32(stringTable.index), symbolTable.firstNonlocal == 1,
      symbolTable.size >= 24
    else { throw .metadata("the native dynamic symbol table is malformed") }
    let symbolStart = Int(symbolTable.offset)
    let symbolEnd = Int(symbolTable.offset + symbolTable.size)
    let stringStart = Int(stringTable.offset)
    let stringEnd = Int(stringTable.offset + stringTable.size)
    let inputSymbols = Array(input[symbolStart..<symbolEnd])
    let inputStrings = Array(input[stringStart..<stringEnd])
    guard inputSymbols.count >= 24, inputSymbols[..<24].allSatisfy({ $0 == 0 })
    else { throw .metadata("the native dynamic symbol table is malformed") }
    if metadata.role != .kernel && inputSymbols.count > 24 {
      guard inputStrings.count >= 2, inputStrings.first == 0, inputStrings.last == 0
      else { throw .metadata("the native dynamic symbol table is malformed") }
      let inputIndexByOutput = sections.enumerated().reduce(into: [UInt64: UInt16]()) {
        $0[$1.element.index] = UInt16($1.offset + 1)
      }
      let sectionByInputIndex = sections.reduce(into: [UInt64: InputSection]()) {
        $0[$1.index] = $1
      }
      var symbols = inputSymbols
      func exportFailure() -> KernelLinkError {
        .metadata(".dynsym contains a symbol this image cannot export")
      }
      for symbolAt in stride(from: 24, to: symbols.count, by: 24) {
        let nameOffset = Int(
          UInt32(symbols[symbolAt]) | UInt32(symbols[symbolAt + 1]) << 8
            | UInt32(symbols[symbolAt + 2]) << 16 | UInt32(symbols[symbolAt + 3]) << 24)
        let kind = symbols[symbolAt + 4]
        let visibility = symbols[symbolAt + 5]
        let inputIndex = UInt64(UInt16(symbols[symbolAt + 6]) | UInt16(symbols[symbolAt + 7]) << 8)
        func word(_ at: Int) -> UInt64 {
          (0..<8).reduce(0) { $0 | UInt64(symbols[at + $1]) << ($1 * 8) }
        }
        let value = word(symbolAt + 8)
        let byteCount = word(symbolAt + 16)
        guard kind == 0x12 || kind == 0x11, visibility == 0, inputIndex != 0,
          let target = sectionByInputIndex[inputIndex],
          let outputIndex = inputIndexByOutput[inputIndex],
          nameOffset < inputStrings.count, inputStrings[nameOffset] != 0
        else { throw exportFailure() }
        var nameEnd = nameOffset
        while nameEnd < inputStrings.count && inputStrings[nameEnd] != 0 { nameEnd += 1 }
        guard nameEnd < inputStrings.count else { throw exportFailure() }
        guard value >= target.address else { throw exportFailure() }
        let displacement = value - target.address
        guard displacement <= target.size, byteCount <= target.size - displacement
        else { throw exportFailure() }
        if kind == 0x12 {
          guard target.segment == .code, value & 15 == 0 else { throw exportFailure() }
        } else {
          switch target.name {
          case ".rodata", ".data.rel.ro", ".data", ".bss": break
          default: throw exportFailure()
          }
        }
        symbols[symbolAt + 6] = UInt8(truncatingIfNeeded: outputIndex)
        symbols[symbolAt + 7] = UInt8(truncatingIfNeeded: outputIndex >> 8)
      }
      exportedSymbols = symbols
      exportedStrings = inputStrings
    }
  }

  guard let code = loads[.code] else { throw .layout("the image has no code") }
  guard code.start >= page else {
    throw .layout("code must start above the first page, which holds no image content")
  }
  let imageEnd = (previousEnd + page - 1) / page * page
  if metadata.role == .kernel {
    guard imageEnd <= kernelImageByteLimit else { throw .layout("image exceeds the kernel limit") }
  }
  var nonRelativeRecords: InputLoaderRecordTables?
  if let inputLoaderRecords {
    let lower = Int(inputLoaderRecords.offset)
    let upper = Int(inputLoaderRecords.offset + inputLoaderRecords.size)
    let recordBytes = Array(input[lower..<upper])
    guard let parsed = InputLoaderRecordTables.parse(recordBytes, addressLimit: imageEnd) else {
      throw .metadata(".tirload is not a canonical non-relative input loader-record directory")
    }
    nonRelativeRecords = parsed
  }
  for range in dropped {
    for load in loads.values where range.lowerBound < load.memoryEnd && load.start < range.upperBound {
      throw .layout("dynamic-loader data lies inside a kernel segment")
    }
  }
  func pageUp(_ value: UInt64) -> UInt64 { (value + page - 1) / page * page }
  let codeEnd = pageUp(code.memoryEnd)
  let readOnlyEnd = loads[.readOnly].map { pageUp($0.memoryEnd) } ?? codeEnd
  let relocatedEnd = loads[.relocated].map { pageUp($0.memoryEnd) } ?? readOnlyEnd
  guard
    let extents = NativeImageExtents(
      architecture: architecture, codeStart: code.start, codeEnd: codeEnd,
      readOnlyEnd: readOnlyEnd, relocatedEnd: relocatedEnd, imageEnd: imageEnd)
  else { throw .layout("segments are not ascending page-aligned extents") }

  // A framework has no entry point; whatever the static link named is dropped.
  let entry = metadata.role.hasEntry ? r.u64(24) : 0
  guard !metadata.role.hasEntry || (entry >= code.start && entry < code.fileEnd) else {
    throw .entry("the entry point is not inside the image's code")
  }

  // The image's file bytes mirror its memory: file offset equals RVA.
  let lastFileEnd = loads.values.map(\.fileEnd).max() ?? 0
  var out = [UInt8](repeating: 0, count: Int(pageUp(lastFileEnd)))
  for section in sections where section.fileBacked {
    out.replaceSubrange(
      Int(section.address)..<Int(section.address + section.size),
      with: input[Int(section.offset)..<Int(section.offset + section.size)])
  }

  // Code bytes are read from the input at the file offset of their section.
  func codeFileOffset(_ address: UInt64) -> UInt64 {
    for section in sections
    where section.segment == .code && address >= section.address
      && address < section.address + section.size
    {
      return section.offset + (address - section.address)
    }
    // Padding between code sections holds no instruction; offset zero is the
    // ELF magic, which is no landing pad on any architecture.
    return 0
  }

  // §7.5: nothing but relative relocations and consumed source binding
  // fixups. A relative slot is a whole aligned word of relocatable data; its
  // link-time value is the target RVA. A DISPATCH64 source fixup is consumed
  // into the TLD1 v2 field table and never rewritten in place.
  let relative = relativeRelocationType(architecture)
  let inputDispatchFallbacks = nonRelativeRecords?.fallbackSlots ?? [:]
  var sourceDispatchFields: [(field: UInt64, slot: UInt64)] = []
  var slots: [UInt64] = []
  // File-backed relocatable data, shortened so a whole word always fits.
  var relocatable: [Range<UInt64>] = []
  for segment in [SegmentClass.relocated, .data, .tls] {
    if let load = loads[segment], load.fileEnd - load.start >= 8 {
      relocatable.append(load.start..<(load.fileEnd - 7))
    }
  }
  for table in relocationTables {
    var at = table.lowerBound
    while at < table.upperBound {
      let offset = r.u64(at)
      let info = r.u64(at + 8)
      let addend = r.u64(at + 16)
      at += 24
      let type = UInt32(truncatingIfNeeded: info)
      if type == 0 && info >> 32 == 0 { continue }
      if type == tarwinSourceDispatch64RelocationType, metadata.role != .kernel {
        guard addend == 0 else {
          throw .relocation("DISPATCH64 source fixup has a nonzero addend")
        }
        // The ELF symbol index is static-link bookkeeping, not binding
        // authority: IMAGE-WIRE gives DISPATCH64 no explicit tag and makes
        // the immutable fallback word the exact set evidence.
        guard offset % 8 == 0 else {
          throw .relocation("DISPATCH64 field is not 8-byte aligned")
        }
        guard nonRelativeRecords != nil else {
          throw .relocation("DISPATCH64 field has no input dispatch binding records")
        }
        guard nonRelativeRecords?.dispatchFields == nil else {
          throw .relocation("input TLD1 fields and DISPATCH64 fixups are two field authorities")
        }
        guard
          sections.contains(where: {
            $0.name == ".data.rel.ro" && offset >= $0.address
              && offset <= $0.address + $0.size && $0.size - (offset - $0.address) >= 8
          })
        else {
          throw .relocation("DISPATCH64 field is outside file-backed .data.rel.ro")
        }
        var fallback: UInt64 = 0
        for byte in 0..<8 {
          fallback |= UInt64(out[Int(offset) + byte]) << (UInt64(byte) * 8)
        }
        guard let slotsForFallback = inputDispatchFallbacks[fallback],
          slotsForFallback.count == 1, let dispatchSlot = slotsForFallback.first
        else {
          throw .relocation("DISPATCH64 field word is not one dispatch set's exact fallback")
        }
        sourceDispatchFields.append((offset, dispatchSlot))
        continue
      }
      guard type == relative, info >> 32 == 0 else {
        throw .nonRelativeRelocation(type: type, offset: offset)
      }
      guard offset % 8 == 0 else {
        throw .relocation("relative relocation slot is not 8-byte aligned")
      }
      let writable = relocatable.contains { offset >= $0.lowerBound && offset < $0.upperBound }
      guard writable else {
        throw .relocation(
          "relative relocation slot is outside file-backed relocatable data (a text or read-only relocation)"
        )
      }
      // The first page is ELF headers and deliberately unmapped; alignment
      // gaps between protection classes are unmapped as well. A target must
      // lie in one load's page-granularity memory extent, with the image-end
      // boundary itself admitted for the linker's boundary symbols.
      let targetInLoad = loads.values.contains { load in
        addend >= load.start && addend < pageUp(load.memoryEnd)
      }
      guard targetInLoad || addend == imageEnd else {
        throw .relocation("relative relocation target is outside the image")
      }
      if requireLandingPads, addend >= code.start, addend < code.fileEnd,
        !nonBranchTargets.contains(addend)
      {
        guard code.fileEnd - addend >= 4,
          isLandingPad(architecture, at: addend, instruction: r.u32(codeFileOffset(addend)))
        else { throw .missingLandingPad(target: addend, slot: offset) }
      }
      for byte in 0..<8 {
        out[Int(offset) + byte] = UInt8(truncatingIfNeeded: addend >> (UInt64(byte) * 8))
      }
      slots.append(offset)
    }
  }
  slots.sort()
  for index in slots.indices.dropFirst() where slots[index] == slots[index - 1] {
    throw .relocation("two relative relocations share a slot")
  }
  sourceDispatchFields.sort { $0.field < $1.field }
  for index in sourceDispatchFields.indices.dropFirst()
  where sourceDispatchFields[index].field == sourceDispatchFields[index - 1].field
  {
    throw .relocation("two DISPATCH64 source fixups share a field")
  }
  var generatedDispatchFields: LoaderRecordPayload?
  if !sourceDispatchFields.isEmpty {
    guard sourceDispatchFields.count <= Int(UInt32.max) else {
      throw .relocation("too many DISPATCH64 source fields")
    }
    var fieldBytes: [UInt8] = []
    fieldBytes.reserveCapacity(sourceDispatchFields.count * 16)
    for source in sourceDispatchFields {
      fieldBytes += le64(source.field) + le64(source.slot)
    }
    generatedDispatchFields = LoaderRecordPayload(
      bytes: fieldBytes, count: UInt32(sourceDispatchFields.count))
  }

  // Program headers.
  struct Program {
    var type: UInt32
    var flags: UInt32
    var offset: UInt64
    var address: UInt64
    var fileBytes: UInt64
    var memoryBytes: UInt64
    var alignment: UInt64
  }
  var programs: [Program] = []
  for segment in [SegmentClass.code, .readOnly, .relocated, .data, .tls] {
    guard let load = loads[segment] else { continue }
    programs.append(
      Program(
        type: 1, flags: segment.flags, offset: load.start, address: load.start,
        fileBytes: load.fileEnd - load.start, memoryBytes: load.memoryEnd - load.start,
        alignment: page))
  }
  if let load = loads[.tls] {
    // PT_TLS is a description of the template, not a second mapping of it;
    // ELF convention and the Tessera fixtures use read-only flags here while
    // the containing PT_LOAD supplies the writable image storage.
    programs.append(
      Program(
        type: 7, flags: 4, offset: load.start, address: load.start,
        fileBytes: load.fileEnd - load.start, memoryBytes: load.memoryEnd - load.start,
        alignment: tlsAlignment))
  }
  if let load = loads[.relocated] {
    programs.append(
      Program(
        type: 0x6474_e552, flags: 4, offset: load.start, address: load.start,
        fileBytes: load.fileEnd - load.start, memoryBytes: load.memoryEnd - load.start,
        alignment: 1))
  }
  let programBytes = 64 + (programs.count + 1) * 56
  guard UInt64(programBytes) <= code.start else {
    throw .layout("no room for the program headers below the code")
  }

  // Note 4 is admission metadata, not three uninterpreted bytes: the
  // producer applies the same train rule the loader will apply when the
  // build train is the device train. An impossible calendar version, an
  // already expired image, a kernel whose TIR version is not its train, or
  // an expiry beyond the role's TIR window never leaves the linker.
  let trainDescriptor = metadata.trainDescriptor()
  guard
    let buildTrain = LoaderTrainVersion(
      year: metadata.buildTrain.year, month: metadata.buildTrain.month,
      week: metadata.buildTrain.week)
  else { throw .metadata("build train is not a valid train calendar version") }
  let trainAdmission = trainDescriptor.withUnsafeBytes { note in
    trainNoteAdmission(note, profile: metadata.role.profileDescriptor[0], current: buildTrain)
  }
  guard trainAdmission == .admitted else {
    throw .metadata("train, TIR version and expiry are not admissible for the image role")
  }

  // Note 3 is admission metadata in the same way: the signature covers it,
  // so an array that is not the canonical spelling — malformed UTF-8, a
  // noncanonical escape, unordered or duplicated names — would either make
  // the image dead on inspection or sign a grant nobody can read exactly.
  // The producer applies the consumer's own cursor and never emits it.
  let entitlementsValid = metadata.entitlements.withUnsafeBytes { bytes in
    guard var cursor = CanonicalEntitlementCursor(bytes) else { return false }
    while true {
      switch cursor.next() {
      case .value: continue
      case .end: return true
      case .invalid: return false
      }
    }
  }
  guard entitlementsValid else {
    throw .metadata("entitlements are not the canonical array of note 3")
  }

  // Non-loaded metadata after the last loaded file page: notes, `.tirload`,
  // section names and the section table.
  var notes = note(1, [UInt8](repeating: 0, count: 32))
  let buildIDAt = out.count + notes.count - 32
  notes += note(3, metadata.entitlements)
  notes += note(4, trainDescriptor)
  notes += note(5, try metadata.targetDescriptor())
  notes += note(7, metadata.role.profileDescriptor)
  let notesAt = out.count
  out += notes
  while out.count % 8 != 0 { out.append(0) }
  let records = try imageLoaderRecords(
    relativeSlots: slots, input: nonRelativeRecords,
    generatedDispatchFields: generatedDispatchFields)
  let recordsAt = out.count
  out += records
  var initializerOutput: (section: InputMetadataSection, at: Int)?
  if let initializers {
    let lower = Int(initializers.offset)
    let upper = Int(initializers.offset + initializers.size)
    let initializerAt = out.count
    initializerOutput = (initializers, initializerAt)
    out += input[lower..<upper]
    let table = Array(out[initializerAt..<out.count])
    guard validInitializerTable(
      table, architecture: architecture, image: out,
      codeStart: code.start, codeFileEnd: code.fileEnd)
    else { throw .metadata(".tirinit is not a canonical initializer table") }
  }
  var passThroughOutput: [(section: InputMetadataSection, at: Int)] = []
  for name in nativePassThroughMetadata {
    guard let section = passThroughMetadata[name] else { continue }
    let lower = Int(section.offset)
    let upper = Int(section.offset + section.size)
    let at = out.count
    out += input[lower..<upper]
    passThroughOutput.append((section, at))
  }
  var dynamicExportOutput: (symbolsAt: Int, symbolsBytes: Int, stringsAt: Int, stringsBytes: Int)?
  if let exportedSymbols, let exportedStrings {
    while out.count % 8 != 0 { out.append(0) }
    let symbolsAt = out.count
    out += exportedSymbols
    let stringsAt = out.count
    out += exportedStrings
    dynamicExportOutput = (
      symbolsAt, exportedSymbols.count, stringsAt, exportedStrings.count)
  }
  programs.append(
    Program(
      type: 4, flags: 4, offset: UInt64(notesAt), address: 0, fileBytes: UInt64(notes.count),
      memoryBytes: UInt64(notes.count), alignment: 4))

  var names: [UInt8] = [0]
  struct Header {
    var name: UInt32
    var type: UInt32
    var flags: UInt64
    var address: UInt64
    var offset: UInt64
    var size: UInt64
    var link: UInt32 = 0
    var info: UInt32 = 0
    var alignment: UInt64
    var entrySize: UInt64 = 0
  }
  func intern(_ text: String) -> UInt32 {
    let at = UInt32(names.count)
    names += Array(text.utf8) + [0]
    return at
  }
  var headers: [Header] = []
  for section in sections {
    // Zero-fill sections occupy no file bytes; their offset is where the
    // load's file bytes end.
    let offset = section.fileBacked ? section.address : loads[section.segment]!.fileEnd
    headers.append(
      Header(
        name: intern(section.name), type: section.type, flags: section.flags,
        address: section.address, offset: offset, size: section.size,
        alignment: section.alignment))
  }
  for copied in passThroughOutput {
    headers.append(
      Header(
        name: intern(copied.section.name), type: 1, flags: 0, address: 0,
        offset: UInt64(copied.at), size: copied.section.size, alignment: 1))
  }
  headers.append(
    Header(
      name: intern(".note.tessera"), type: 7, flags: 0, address: 0, offset: UInt64(notesAt),
      size: UInt64(notes.count), alignment: 4))
  headers.append(
    Header(
      name: intern(".tirload"), type: 1, flags: 0, address: 0, offset: UInt64(recordsAt),
      size: UInt64(records.count), alignment: 8))
  if let initializerOutput {
    headers.append(
      Header(
        name: intern(".tirinit"), type: 1, flags: 0, address: 0,
        offset: UInt64(initializerOutput.at), size: initializerOutput.section.size, alignment: 1))
  }
  if let dynamicExportOutput {
    // Null section indexes are one ahead of `headers`; the string table is
    // the section immediately after the symbol table here.
    let stringTableIndex = UInt32(headers.count + 2)
    headers.append(
      Header(
        name: intern(".dynsym"), type: 11, flags: 0, address: 0,
        offset: UInt64(dynamicExportOutput.symbolsAt), size: UInt64(dynamicExportOutput.symbolsBytes),
        link: stringTableIndex, info: 1, alignment: 8, entrySize: 24))
    headers.append(
      Header(
        name: intern(".dynstr"), type: 3, flags: 0, address: 0,
        offset: UInt64(dynamicExportOutput.stringsAt), size: UInt64(dynamicExportOutput.stringsBytes),
        alignment: 1))
  }
  let namesHeaderName = intern(".shstrtab")
  let namesFileAt = out.count
  out += names
  headers.append(
    Header(
      name: namesHeaderName, type: 3, flags: 0, address: 0, offset: UInt64(namesFileAt),
      size: UInt64(names.count), alignment: 1))
  while out.count % 8 != 0 { out.append(0) }
  let tableAt = out.count
  out += [UInt8](repeating: 0, count: 64)
  for header in headers {
    out += le32(header.name) + le32(header.type) + le64(header.flags) + le64(header.address)
    out += le64(header.offset) + le64(header.size) + le32(header.link) + le32(header.info)
    out += le64(header.alignment) + le64(header.entrySize)
  }

  // ELF header and program headers in the otherwise empty first page.
  var head: [UInt8] = [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  head += le16(3) + le16(architecture.machine) + le32(1) + le64(entry) + le64(64)
  head += le64(UInt64(tableAt)) + le32(r.u32(48)) + le16(64) + le16(56)
  head += le16(UInt16(programs.count)) + le16(64) + le16(UInt16(headers.count + 1))
  head += le16(UInt16(headers.count))
  for program in programs {
    head += le32(program.type) + le32(program.flags) + le64(program.offset)
    head += le64(program.address) + le64(program.address) + le64(program.fileBytes)
    head += le64(program.memoryBytes) + le64(program.alignment)
  }
  out.replaceSubrange(0..<head.count, with: head)

  // Build identifier over the final bytes with its own descriptor zero,
  // then prove the artifact against the loader that will consume it. Only a
  // kernel borrows the §7.6 byte ceiling; other roles are validated at the
  // same role-dependent ceiling `verifyImageArtifact` independently applies.
  let machine = architecture.machine
  let artifactAddressLimit: UInt64 = metadata.role == .kernel ? kernelImageByteLimit : .max
  var buildID: [UInt8] = []
  var accepted = false
  out.withUnsafeBytes { raw in
    let scratch = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: 64)
    defer { scratch.deallocate() }
    scratch.initialize(repeating: zeroChainingValue)
    if let id = unsignedBuildID(raw, descriptor: buildIDAt..<(buildIDAt + 32), scratch: scratch) {
      for word in [id.w0, id.w1, id.w2, id.w3, id.w4, id.w5, id.w6, id.w7] {
        buildID += le32(word)
      }
    }
  }
  guard buildID.count == 32 else { throw .rejectedByLoader }
  out.replaceSubrange(buildIDAt..<(buildIDAt + 32), with: buildID)
  out.withUnsafeBytes { raw in
    let recordRange = recordsAt..<(recordsAt + records.count)
    let recordBytes = UnsafeRawBufferPointer(rebasing: raw[recordRange])
    guard
      let directory = inspectLoaderRecords(recordBytes, addressLimit: imageEnd),
      let writeCount = loaderWriteSetEntryCount(
        directory, section: recordBytes, imageSize: imageEnd),
      let minimumCount = unsignedInspectionScratchCount(
        raw, machine: machine, addressLimit: artifactAddressLimit, finalized: false,
        requiresEntry: metadata.role.hasEntry)
    else { return }
    let scratch = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: minimumCount)
    defer { scratch.deallocate() }
    scratch.initialize(repeating: zeroChainingValue)
    guard
      inspectUnsignedArtifact(
        raw, machine: machine, addressLimit: artifactAddressLimit, finalized: false,
        requiresEntry: metadata.role.hasEntry, scratch: scratch) != nil,
      // The loader's general ELF proof intentionally leaves PT_TLS to the
      // consumer that reserves a thread block. This producer is that image's
      // first consumer: a malformed or duplicate template never leaves it.
      validImageTLSHeaders(raw),
      metadata.role != .kernel || !kernelProfileFormatViolation(raw),
      // The producer is also the first registration-side consumer of the
      // optional trap table, semantic unwind machinery and native export
      // contract it carried. Apply the same exact proofs independent
      // verification uses so malformed exception or binding evidence never
      // becomes a successfully linked native image.
      validNativeUnwindStructure(raw, architecture: architecture),
      verifiedNativeTrapEntryCount(raw, architecture: architecture) != nil,
      verifiedNativeExportCount(raw, architecture: architecture, role: metadata.role) != nil,
      // An app or system executable is process-entry evidence, not just
      // executable ELF content: its entry must already be the startup ABI's fixed-tag
      // landing pad in the immutable bytes the producer emits.
      !metadata.role.requiresProcessStartEntry
        || validNativeProcessExecutableEntry(raw, architecture: architecture)
    else { return }
    var writeScratch = [LoaderWriteDestination](
      repeating: LoaderWriteDestination(start: 0, bytes: 0), count: writeCount)
    let writeSetValid = writeScratch.withUnsafeMutableBufferPointer { buffer in
      validateLoaderWriteSet(
        directory, section: recordBytes, imageSize: imageEnd, scratch: buffer)
    }
    guard writeSetValid else { return }
    // `validateLoaderWriteSet` proves the complete write set disjoint inside
    // the reservation; the producer then ties every destination back to the
    // exact writable PT_LOAD file bytes it emitted. BSS-only memory cannot be
    // a relocation input because there is no immutable file word to inspect.
    func fileBackedWritable(_ write: LoaderWriteDestination) -> Bool {
      for program in programs where program.type == 1 && program.flags == 6 {
        guard write.start >= program.address, write.start >= program.offset else { continue }
        let memoryDisplacement = write.start - program.address
        let fileDisplacement = write.start - program.offset
        if memoryDisplacement == fileDisplacement,
          imageContains(program.fileBytes, memoryDisplacement, write.bytes)
        {
          return true
        }
      }
      return false
    }
    accepted = true
    for index in 0..<writeCount where !fileBackedWritable(writeScratch[index]) {
      accepted = false
      break
    }
  }
  guard accepted else { throw .rejectedByLoader }
  return LinkedKernelImage(
    bytes: out,
    layout: KernelImageLayout(
      entry: entry, extents: extents, relativeRelocationCount: slots.count),
    buildID: buildID)
}
