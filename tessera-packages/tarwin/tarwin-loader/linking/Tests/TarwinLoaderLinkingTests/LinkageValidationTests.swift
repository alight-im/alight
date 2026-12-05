import XCTest
@testable import TarwinLoaderLinking
import TarwinLoader

// Whole-image linkage validation (Tarwin.md section 7.2 step 3; IMAGE-WIRE:
// "Validate every destination, cross-table overlap, target, section count and
// binding against the same immutable image before any write"). These tests
// build real ELF64 images of the Tessera profile because `InspectedImage`
// is the output of structural inspection, never a test-side construction.

private func le(_ value: UInt64, _ n: Int) -> [UInt8] {
  (0..<n).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func text(_ string: String) -> [UInt8] {
  let bytes = Array(string.utf8)
  return le(UInt64(bytes.count), 2) + bytes
}

/// A `.tirload` payload. Slot RVAs are in the image's p_vaddr space.
struct LinkRecords {
  var relativeSlots: [UInt64] = []
  var authenticatedSlots: [(slot: UInt64, tag: UInt32)] = []
  var imports: [(slot: UInt64, module: String, symbol: String)] = []
  var tlsSymbols: [(slot: UInt64, symbol: UInt64)] = []
  var dispatchSets:
    [(slot: UInt64, tag: UInt32, candidates: [(entry: UInt64, features: [String])])] = []
  var dispatchFields: [(field: UInt64, slot: UInt64)] = []
  var gpuEntryCount: UInt32 = 0

  func serialized() -> [UInt8] {
    var relative: [UInt8] = []
    for slot in relativeSlots { relative += le(slot, 8) }
    var authenticated: [UInt8] = []
    for entry in authenticatedSlots { authenticated += le(entry.slot, 8) + le(UInt64(entry.tag), 4) }
    var imports: [UInt8] = []
    for entry in self.imports {
      imports += le(entry.slot, 8) + [1, 1] + [UInt8](repeating: 0, count: 16) + le(0, 4)
      imports += text(entry.module) + text(entry.symbol)
    }
    var tls: [UInt8] = []
    for entry in tlsSymbols { tls += le(entry.slot, 8) + le(entry.symbol, 8) }
    var dispatch: [UInt8] = []
    for set in dispatchSets {
      dispatch += le(set.slot, 8) + le(UInt64(set.tag), 4) + le(UInt64(set.candidates.count), 2)
      for candidate in set.candidates {
        dispatch += le(candidate.entry, 8) + le(UInt64(candidate.features.count), 2)
        for feature in candidate.features { dispatch += text(feature) }
      }
    }
    var fields: [UInt8] = []
    for entry in dispatchFields { fields += le(entry.field, 8) + le(entry.slot, 8) }
    var tables: [[UInt8]] = [
      relative, authenticated, imports, [], dispatch, tls, le(0, 4), [],
    ]
    var counts: [UInt32] = [
      UInt32(relativeSlots.count), UInt32(authenticatedSlots.count),
      UInt32(self.imports.count), 0, UInt32(dispatchSets.count), UInt32(tlsSymbols.count), 1, 0,
    ]
    tables[6] = le(UInt64(gpuEntryCount), 4)
    if !fields.isEmpty {
      tables.append(fields)
      counts.append(UInt32(dispatchFields.count))
    }
    let version: UInt64 = fields.isEmpty ? 1 : 2
    var position = 16 + 16 * tables.count
    var bytes: [UInt8] = [84, 76, 68, 49]
    bytes += le(version, 2) + le(UInt64(tables.count), 2)
    let total = position + tables.reduce(0) { $0 + $1.count }
    bytes += le(UInt64(total), 4) + [0, 0, 0, 0]
    for (index, table) in tables.enumerated() {
      bytes += le(UInt64(position), 4) + le(UInt64(table.count), 4)
        + le(UInt64(counts[index]), 4) + [0, 0, 0, 0]
      position += table.count
    }
    for table in tables { bytes += table }
    return bytes
  }

  func dispatchFallback(for slot: UInt64) -> UInt64? {
    for set in dispatchSets where set.slot == slot {
      for candidate in set.candidates where candidate.features.isEmpty {
        return candidate.entry
      }
    }
    return nil
  }
}

/// An x64 image of the Tessera profile: an RX segment, an RO segment holding
/// `.tirload`, an RW segment the relocation slots land in, and the Tessera
/// notes after the last loaded file page.
struct LinkFixtureImage {
  static let base: UInt64 = 0x10000
  static let textAt = 512
  static let textBytes = 16
  static let validTag: UInt32 = 0x1234
  static let validEntry = base + UInt64(textAt)
  static let roAt = 4096
  static let rwAt = 8192
  static let rwBytes = 1024
  static let relroAt = rwAt + 256
  static let importAt = relroAt
  static let dispatchDataAt = rwAt + 512
  static let dispatchDataBytes = 128
  static let relroBytes = 512
  static let tlsBytes = 16
  static let tlsAt = rwAt + rwBytes - tlsBytes
  static let gpuAt = 10240
  static let notesAt = 12288

  let bytes: [UInt8]

  /// The virtual address of word `index` of the writable data that is not
  /// relocation-read-only storage.
  static func rwSlot(_ index: UInt64) -> UInt64 {
    base + UInt64(rwAt) + index * 8
  }

  /// The virtual address of data-import slot `index` in `.tirimport`.
  /// Fixture imports are data imports, so they follow the dispatch slots.
  static func importSlot(_ index: UInt64, dispatchCount: UInt64 = 0) -> UInt64 {
    base + UInt64(importAt) + 16 + (dispatchCount + index) * 8
  }

  /// The virtual address of dispatch slot `index` in `.tirimport`.
  static func dispatchSlot(_ index: UInt64) -> UInt64 {
    base + UInt64(importAt) + 16 + index * 8
  }

  /// The virtual address of word `index` of `.data.rel.ro`.
  static func dispatchFieldSlot(_ index: UInt64) -> UInt64 {
    base + UInt64(dispatchDataAt) + index * 8
  }

  /// The virtual address of byte `index` of the TLS template.
  static func tlsByte(_ index: UInt64) -> UInt64 {
    base + UInt64(tlsAt) + index
  }

  /// The virtual address of the `.tirimport` header.
  static var importHeaderAddress: UInt64 { base + UInt64(importAt) }

  static func gpuSection(
    entryCount: UInt32, binaryCount: UInt32 = 0, revision: UInt8 = 0, trailingBytes: Int = 0
  ) -> [UInt8] {
    le(0x5550_4754, 4) + [0, 0, 0, revision] + le(UInt64(entryCount), 4)
      + le(UInt64(binaryCount), 4) + [UInt8](repeating: 0, count: trailingBytes)
  }

  init(
    records: LinkRecords, includeTLS: Bool = false, gpuSection: [UInt8]? = nil,
    mutateHeader: ((inout [UInt8]) -> Void)? = nil
  ) {
    let section = records.serialized()
    var file = [UInt8](repeating: 0, count: Self.notesAt)
    func put(_ value: UInt64, _ at: Int, _ n: Int) {
      for i in 0..<n { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(0x464c_457f, 0, 4)
    file[4...6] = [2, 1, 1]
    put(3, 16, 2)
    put(UInt64(ElfMachine.x64), 18, 2)
    put(1, 20, 4)
    put(64, 32, 8)
    put(64, 52, 2)
    put(56, 54, 2)
    put(UInt64(includeTLS ? 6 : 5), 56, 2)
    func program(_ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: Int, _ size: Int) {
      let at = 64 + index * 56
      put(type, at, 4)
      put(flags, at + 4, 4)
      put(UInt64(offset), at + 8, 8)
      put(type == 4 ? 0 : Self.base + UInt64(offset), at + 16, 8)
      put(UInt64(size), at + 32, 8)
      put(type == 4 ? 0 : UInt64(size), at + 40, 8)
      put(type == 1 ? 4096 : 4, at + 48, 8)
    }
    program(0, 1, 5, 0, Self.textAt + Self.textBytes)
    program(1, 1, 4, Self.roAt, section.count)
    program(2, 1, 6, Self.rwAt, Self.rwBytes)
    program(3, 0x6474_e552, 4, Self.relroAt, Self.relroBytes)
    // `.tirimport` starts as the A.2 header followed by zero slots. The
    // zeroed image bytes already are the slots; write only the four counts.
    let importBytes = 16 + (records.imports.count + records.dispatchSets.count) * 8
    put(0, Self.importAt, 4)
    put(UInt64(records.imports.count), Self.importAt + 4, 4)
    put(0, Self.importAt + 8, 4)
    put(UInt64(records.dispatchSets.count), Self.importAt + 12, 4)
    // A valid x64 tagged landing pad in the RX segment: mov eax, tag;
    // endbr64. Authenticated relocation slots below initially carry its RVA,
    // exactly as a producer leaves the target word before relocation.
    file[Self.textAt - 5] = 0xb8
    put(UInt64(Self.validTag), Self.textAt - 4, 4)
    put(0xfa1e_0ff3, Self.textAt, 4)
    for authenticated in records.authenticatedSlots where authenticated.slot >= Self.base {
      let delta = authenticated.slot - Self.base
      if delta <= UInt64(Int.max) {
        let offset = Int(delta)
        if offset <= file.count - 8 { put(Self.validEntry, offset, 8) }
      }
    }
    for field in records.dispatchFields where field.field >= Self.base {
      let delta = field.field - Self.base
      if delta <= UInt64(Int.max), let fallback = records.dispatchFallback(for: field.slot) {
        let offset = Int(delta)
        if offset <= file.count - 8 { put(fallback, offset, 8) }
      }
    }
    if includeTLS {
      // The final sixteen bytes of the RW load are one aligned PT_TLS
      // template. Relocation slots used by the tests stay below them.
      let at = 64 + 5 * 56
      put(7, at, 4)
      put(4, at + 4, 4)
      put(UInt64(Self.tlsAt), at + 8, 8)
      put(Self.base + UInt64(Self.tlsAt), at + 16, 8)
      put(UInt64(Self.tlsBytes), at + 32, 8)
      put(UInt64(Self.tlsBytes), at + 40, 8)
      put(16, at + 48, 8)
    }
    // `.tirload` is the whole RO segment, at its start. `.tirgpu`, when
    // present, is non-loaded signed metadata before the notes.
    for (index, byte) in section.enumerated() { file[Self.roAt + index] = byte }
    if let gpuSection {
      for (index, byte) in gpuSection.enumerated() { file[Self.gpuAt + index] = byte }
    }

    func note(_ type: UInt64, _ desc: [UInt8]) {
      file += le(8, 4) + le(UInt64(desc.count), 4) + le(type, 4) + Array("Tessera\0".utf8)
      file += desc + [UInt8](repeating: 0, count: (4 - desc.count % 4) % 4)
    }
    note(1, [UInt8](repeating: 0, count: 32))
    for type: UInt64 in 2...5 { note(type, type == 4 ? [UInt8](repeating: 0, count: 9) : [0]) }
    note(7, [1, 1])
    program(4, 4, 4, Self.notesAt, file.count - Self.notesAt)

    func aligned() { file += [UInt8](repeating: 0, count: (8 - file.count % 8) % 8) }
    aligned()
    let orderedNames = [
      ".shstrtab", ".text", ".data.rel.ro", ".tirimport", ".data", ".tirgpu", ".tirload",
    ]
    var names: [UInt8] = [0]
    var nameOffsets: [String: Int] = [:]
    for name in orderedNames {
      nameOffsets[name] = names.count
      names += Array(name.utf8) + [0]
    }
    let shstrAt = file.count
    file += names
    aligned()
    let tableAt = file.count
    let sectionCount = gpuSection == nil ? 7 : 8
    file += [UInt8](repeating: 0, count: 64 * sectionCount)
    put(UInt64(tableAt), 40, 8)
    put(64, 58, 2)
    put(UInt64(sectionCount), 60, 2)
    put(1, 62, 2)
    func writeSection(
      _ index: Int, _ name: String, _ flags: UInt64, _ address: UInt64, _ offset: Int, _ size: Int
    ) {
      let at = tableAt + index * 64
      put(UInt64(nameOffsets[name]!), at, 4)
      put(1, at + 4, 4)
      put(flags, at + 8, 8)
      put(address, at + 16, 8)
      put(UInt64(offset), at + 24, 8)
      put(UInt64(size), at + 32, 8)
      put(1, at + 48, 8)
    }
    // shstrtab is type 3, not 1: fix its type field.
    writeSection(1, ".shstrtab", 0, 0, shstrAt, names.count)
    put(3, tableAt + 64 + 4, 4)
    writeSection(2, ".text", 6, Self.base + UInt64(Self.textAt), Self.textAt, Self.textBytes)
    writeSection(
      3, ".data.rel.ro", 3, Self.base + UInt64(Self.dispatchDataAt), Self.dispatchDataAt,
      Self.dispatchDataBytes)
    writeSection(
      4, ".tirimport", 3, Self.base + UInt64(Self.importAt), Self.importAt, importBytes)
    // The plain writable data section is only the non-RELRO prefix. The RW
    // load itself covers the RELRO sections and the TLS template as well.
    writeSection(5, ".data", 3, Self.base + UInt64(Self.rwAt), Self.rwAt, 256)
    writeSection(6, ".tirload", 2, Self.base + UInt64(Self.roAt), Self.roAt, section.count)
    if let gpuSection {
      writeSection(7, ".tirgpu", 0, 0, Self.gpuAt, gpuSection.count)
    }
    mutateHeader?(&file)
    bytes = file
  }

  func inspect() -> InspectedImage? {
    bytes.withUnsafeBytes {
      inspectELF(
        $0, target: ElfMachine.x64, addressLimit: 1 << 32, finalized: false,
        requiresEntry: false, requiresLoaderRecords: true)
    }
  }
}

final class LinkageValidationTests: XCTestCase {
  private let reservationBytes: UInt64 = 0x10000 + 16384

  private func validate(
    _ image: LinkFixtureImage, machine: UInt16 = ElfMachine.x64,
    scratchCount: Int = 64
  ) -> LinkValidatedImage?? {
    guard let inspected = image.inspect() else { return nil }
    var scratch = [LoaderWriteDestination](
      repeating: LoaderWriteDestination(start: 0, bytes: 0), count: scratchCount)
    return image.bytes.withUnsafeBytes { file in
      scratch.withUnsafeMutableBufferPointer { buffer in
        validateLinkImage(
          inspected, file: file, machine: machine,
          reservationBytes: reservationBytes, writeScratch: buffer)
      }
    }
  }

  func testWellFormedImageValidates() {
    var records = LinkRecords()
    records.relativeSlots = [LinkFixtureImage.rwSlot(0)]
    records.authenticatedSlots = [(LinkFixtureImage.rwSlot(2), 0x1234)]
    records.imports = [(LinkFixtureImage.importSlot(0), "module", "symbol")]
    let image = LinkFixtureImage(records: records)
    guard let inspected = image.inspect() else {
      XCTFail("fixture does not inspect")
      return
    }
    guard case .some(.some(let validated)) = validate(image) else {
      XCTFail("well-formed image refused")
      return
    }
    XCTAssertEqual(validated.machine, UInt16(ElfMachine.x64))
    XCTAssertEqual(validated.reservationBytes, reservationBytes)
    XCTAssertEqual(inspected.loaderRecords?.count, validated.section.count)
  }

  func testAuthenticatedRelocationTargetMustBeAValidTaggedEntry() {
    var records = LinkRecords()
    records.authenticatedSlots = [(LinkFixtureImage.rwSlot(2), LinkFixtureImage.validTag)]
    let image = LinkFixtureImage(records: records) { file in
      let offset = LinkFixtureImage.rwAt + 2 * 8
      for byte in 0..<8 { file[offset + byte] = 0 }
    }
    if case .some(.some) = validate(image) {
      XCTFail("an authenticated relocation to no valid function entry validated")
    }
  }

  func testAuthenticatedRelocationTagMustMatchTheEntry() {
    var records = LinkRecords()
    records.authenticatedSlots = [(LinkFixtureImage.rwSlot(2), 0x5678)]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("an authenticated relocation whose record tag differs from its entry validated")
    }
  }

  func testMachineMismatchIsRefused() {
    var records = LinkRecords()
    records.relativeSlots = [LinkFixtureImage.rwSlot(0)]
    let image = LinkFixtureImage(records: records)
    guard validate(image) != nil else {
      XCTFail("fixture does not inspect")
      return
    }
    if case .some(.some) = validate(image, machine: ElfMachine.aarch64) {
      XCTFail("a machine the file is not validated")
    }
  }

  func testSlotInReadOnlySegmentIsRefused() {
    var records = LinkRecords()
    // Inside the RO segment (`.tirload` itself): file-backed, inside the
    // reservation, never writable.
    records.relativeSlots = [LinkFixtureImage.base + UInt64(LinkFixtureImage.roAt)]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("a relocation into read-only data validated")
    }
  }

  func testSlotInExecutableSegmentIsRefused() {
    var records = LinkRecords()
    records.relativeSlots = [LinkFixtureImage.base + UInt64(LinkFixtureImage.textAt)]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("a relocation into executable code validated")
    }
  }

  func testSlotInBssOnlyBytesIsRefused() {
    var records = LinkRecords()
    // Past the RW segment's end but inside the reservation: no file backing.
    records.relativeSlots = [LinkFixtureImage.base + UInt64(LinkFixtureImage.rwAt)
      + UInt64(LinkFixtureImage.rwBytes) + 4096]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("a relocation into unbacked memory validated")
    }
  }

  func testOverlappingWritesAcrossTablesAreRefused() {
    var records = LinkRecords()
    records.relativeSlots = [LinkFixtureImage.rwSlot(0)]
    records.authenticatedSlots = [(LinkFixtureImage.rwSlot(0), 0x1234)]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("two tables writing one slot validated")
    }
  }

  func testInsufficientScratchIsRefused() {
    var records = LinkRecords()
    records.relativeSlots = [LinkFixtureImage.rwSlot(0), LinkFixtureImage.rwSlot(1)]
    records.authenticatedSlots = [(LinkFixtureImage.rwSlot(2), 0x1234)]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image, scratchCount: 1) {
      XCTFail("validation succeeded with scratch smaller than the write set")
    }
    guard case .some(.some) = validate(image, scratchCount: 3) else {
      XCTFail("validation refused scratch exactly covering the write set")
      return
    }
  }

  func testResolveLinkedImageImportsReportsMissingModule() {
    var records = LinkRecords()
    records.imports = [(LinkFixtureImage.importSlot(0), "module", "symbol")]
    let image = LinkFixtureImage(records: records)
    guard case .some(.some(let validated)) = validate(image) else {
      XCTFail("well-formed image refused")
      return
    }
    var storage = [ImageModuleRecord](repeating: ImageModuleRecord(), count: 2)
    var addresses = [UInt64](repeating: 0, count: 1)
    storage.withUnsafeMutableBufferPointer { records in
      var table = ImageModuleTable(records: records)
      addresses.withUnsafeMutableBufferPointer { buffer in
        switch resolveLinkedImageImports(validated, modules: &table, addresses: buffer) {
        case .linkFailure(let failure):
          XCTAssertEqual(failure.cause, .moduleMissing)
          XCTAssertEqual(failure.index, 0)
        default:
          XCTFail("an import against an empty module table resolved")
        }
      }
    }
  }

  func testImportResolutionRollbackCannotOverwriteLoaderRecords() {
    var records = LinkRecords()
    records.imports = [(LinkFixtureImage.importSlot(0), "module", "symbol")]
    let image = LinkFixtureImage(records: records)
    let fileCopy = UnsafeMutableRawBufferPointer.allocate(
      byteCount: image.bytes.count, alignment: 16)
    fileCopy.initializeMemory(as: UInt8.self, repeating: 0)
    fileCopy.copyBytes(from: image.bytes)
    defer { fileCopy.deallocate() }
    let file = UnsafeRawBufferPointer(fileCopy)
    guard
      let inspected = inspectELF(
        file, target: ElfMachine.x64, addressLimit: 1 << 32, finalized: false,
        requiresEntry: false, requiresLoaderRecords: true)
    else {
      XCTFail("fixture does not inspect")
      return
    }
    var scratch = [LoaderWriteDestination](
      repeating: LoaderWriteDestination(start: 0, bytes: 0), count: 64)
    guard
      let validated = scratch.withUnsafeMutableBufferPointer({
        validateLinkImage(
          inspected, file: file, machine: ElfMachine.x64,
          reservationBytes: reservationBytes, writeScratch: $0)
      })
    else {
      XCTFail("well-formed image refused")
      return
    }

    let prefix = Array(validated.section.prefix(8))
    let overlapping = UnsafeMutableBufferPointer<UInt64>(
      start: UnsafeMutableRawPointer(mutating: validated.section.baseAddress)?
        .bindMemory(to: UInt64.self, capacity: 1),
      count: 1)
    var storage = [ImageModuleRecord](repeating: ImageModuleRecord(), count: 2)
    storage.withUnsafeMutableBufferPointer { records in
      var table = ImageModuleTable(records: records)
      guard case .invalid = resolveLinkedImageImports(
        validated, modules: &table, addresses: overlapping)
      else {
        XCTFail("an import-output overlap was resolved")
        return
      }
    }
    XCTAssertEqual(Array(validated.section.prefix(8)), prefix)
  }

  func testModuleImageViewCarriesTheSameSectionAndDirectory() {
    var records = LinkRecords()
    records.imports = [(LinkFixtureImage.importSlot(0), "module", "symbol")]
    let image = LinkFixtureImage(records: records)
    guard case .some(.some(let validated)) = validate(image) else {
      XCTFail("well-formed image refused")
      return
    }
    Array("root".utf8).withUnsafeBytes { name in
      let module = validated.moduleImage(named: name, alreadyLoaded: true)
      XCTAssertEqual(module.section.count, validated.section.count)
      XCTAssertTrue(module.alreadyLoaded)
      XCTAssertNotNil(LoaderImportCursor(module.directory, section: module.section))
    }
  }

  func testTLSSymbolWithinTheTemplateValidates() {
    var records = LinkRecords()
    records.tlsSymbols = [
      (LinkFixtureImage.dispatchFieldSlot(1), UInt64(LinkFixtureImage.tlsBytes - 1))
    ]
    let image = LinkFixtureImage(records: records, includeTLS: true)
    guard case .some(.some) = validate(image) else {
      XCTFail("a TLS symbol inside the image's template was refused")
      return
    }
  }

  func testTLSRelocationSlotOutsideRELROIsRefused() {
    var records = LinkRecords()
    records.tlsSymbols = [(LinkFixtureImage.rwSlot(8), UInt64(LinkFixtureImage.tlsBytes - 1))]
    let image = LinkFixtureImage(records: records, includeTLS: true)
    if case .some(.some) = validate(image) {
      XCTFail("a TLS relocation in ordinary writable data validated")
    }
  }

  func testTLSSymbolAtTheTemplateEndIsRefused() {
    var records = LinkRecords()
    records.tlsSymbols = [
      (LinkFixtureImage.dispatchFieldSlot(1), UInt64(LinkFixtureImage.tlsBytes))
    ]
    let image = LinkFixtureImage(records: records, includeTLS: true)
    if case .some(.some) = validate(image) {
      XCTFail("a TLS symbol outside the image's template validated")
    }
  }

  func testTLSRecordsRequireATemplate() {
    var records = LinkRecords()
    records.tlsSymbols = [(LinkFixtureImage.rwSlot(8), 0)]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("a TLS relocation in an image with no PT_TLS validated")
    }
  }

  private func dispatchRecords(field: Bool = true) -> LinkRecords {
    var records = LinkRecords()
    records.dispatchSets = [(
      slot: LinkFixtureImage.dispatchSlot(0), tag: LinkFixtureImage.validTag,
      candidates: [
        (entry: LinkFixtureImage.validEntry, features: ["sse4_2"]),
        (entry: LinkFixtureImage.validEntry, features: []),
      ])]
    if field {
      records.dispatchFields = [(
        field: LinkFixtureImage.dispatchFieldSlot(0), slot: LinkFixtureImage.dispatchSlot(0))]
    }
    return records
  }

  func testDispatchCandidatesAndFieldBindingValidate() {
    let image = LinkFixtureImage(records: dispatchRecords())
    guard case .some(.some) = validate(image) else {
      XCTFail("valid dispatch targets and a fallback-matching field were refused")
      return
    }
  }

  func testDispatchCandidateMustBeAValidTaggedEntry() {
    var records = dispatchRecords()
    records.dispatchSets[0].candidates[1].entry = LinkFixtureImage.validEntry + 16
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("a dispatch candidate outside every valid function entry validated")
    }
  }

  func testDispatchCandidateTagMustMatchTheEntry() {
    var records = dispatchRecords()
    records.dispatchSets[0].tag = 0x5678
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("a dispatch candidate whose record tag differs from its entry validated")
    }
  }

  func testDispatchFieldMustReferenceADispatchSlot() {
    var records = dispatchRecords()
    records.dispatchFields[0].slot = LinkFixtureImage.dispatchFieldSlot(1)
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("a dispatch field naming no dispatch slot validated")
    }
  }

  func testDispatchFieldOriginalWordMustBeTheFallback() {
    let image = LinkFixtureImage(records: dispatchRecords()) { file in
      let offset = LinkFixtureImage.dispatchDataAt
      for byte in 0..<8 { file[offset + byte] = 0 }
    }
    if case .some(.some) = validate(image) {
      XCTFail("a dispatch field whose original word is not the fallback validated")
    }
  }

  func testDispatchFieldInTLSIsRefused() {
    var records = dispatchRecords()
    records.dispatchFields[0].field = LinkFixtureImage.tlsByte(0) & ~UInt64(7)
    let image = LinkFixtureImage(records: records, includeTLS: true)
    if case .some(.some) = validate(image) {
      XCTFail("a dispatch field inside the image's TLS template validated")
    }
  }

  func testDispatchSlotsMustBeInAscendingRecordOrder() {
    var records = LinkRecords()
    let candidates: [(entry: UInt64, features: [String])] = [
      (entry: LinkFixtureImage.validEntry, features: []),
    ]
    records.dispatchSets = [
      (slot: LinkFixtureImage.dispatchSlot(1), tag: LinkFixtureImage.validTag, candidates: candidates),
      (slot: LinkFixtureImage.dispatchSlot(0), tag: LinkFixtureImage.validTag, candidates: candidates),
    ]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("dispatch records outside ascending slot order validated")
    }
  }

  func testImportSlotOutsideTirimportIsRefused() {
    var records = LinkRecords()
    records.imports = [(LinkFixtureImage.rwSlot(1), "module", "symbol")]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("an import slot outside .tirimport validated")
    }
  }

  func testForeignRelocationCannotPatchTheImportHeader() {
    var records = LinkRecords()
    records.relativeSlots = [LinkFixtureImage.importHeaderAddress]
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("a relative relocation into the .tirimport header validated")
    }
  }

  func testNonzeroInitialImportSlotIsRefused() {
    var records = LinkRecords()
    records.imports = [(LinkFixtureImage.importSlot(0), "module", "symbol")]
    let image = LinkFixtureImage(records: records) { file in
      file[LinkFixtureImage.importAt + 16] = 1
    }
    if case .some(.some) = validate(image) {
      XCTFail("an initially nonzero .tirimport slot validated")
    }
  }

  func testImportSectionWithoutRelroIsRefused() {
    var records = LinkRecords()
    records.imports = [(LinkFixtureImage.importSlot(0), "module", "symbol")]
    let image = LinkFixtureImage(records: records) { file in
      // Program header 3 is the fixture's PT_GNU_RELRO.
      for byte in 0..<4 { file[64 + 3 * 56 + byte] = 0 }
    }
    if case .some(.some) = validate(image) {
      XCTFail("a .tirimport section outside PT_GNU_RELRO validated")
    }
  }

  func testDispatchFieldOutsideDataRelroIsRefused() {
    var records = dispatchRecords()
    records.dispatchFields[0].field = LinkFixtureImage.rwSlot(4)
    let image = LinkFixtureImage(records: records) { file in
      let fallback = records.dispatchFallback(for: LinkFixtureImage.dispatchSlot(0))!
      for byte in 0..<8 {
        file[LinkFixtureImage.rwAt + 4 * 8 + byte] = UInt8(truncatingIfNeeded: fallback >> (byte * 8))
      }
    }
    if case .some(.some) = validate(image) {
      XCTFail("a dispatch field outside .data.rel.ro validated")
    }
  }

  func testGPUEntryCountMatchingSectionValidates() {
    var records = LinkRecords()
    records.gpuEntryCount = 3
    let image = LinkFixtureImage(
      records: records,
      gpuSection: LinkFixtureImage.gpuSection(entryCount: 3, binaryCount: 1, trailingBytes: 8))
    guard case .some(.some) = validate(image) else {
      XCTFail("a matching .tirgpu entry count was refused")
      return
    }
  }

  func testGPUScalarMustMatchSectionEntryCount() {
    var records = LinkRecords()
    records.gpuEntryCount = 2
    let image = LinkFixtureImage(
      records: records,
      gpuSection: LinkFixtureImage.gpuSection(entryCount: 3, binaryCount: 1, trailingBytes: 8))
    if case .some(.some) = validate(image) {
      XCTFail("a TLD1 GPU scalar different from the .tirgpu entry count validated")
    }
  }

  func testNonzeroGPUScalarRequiresSection() {
    var records = LinkRecords()
    records.gpuEntryCount = 1
    let image = LinkFixtureImage(records: records)
    if case .some(.some) = validate(image) {
      XCTFail("a nonzero TLD1 GPU scalar without .tirgpu validated")
    }
  }

  func testEmptyGPUContainerIsExact() {
    let valid = LinkFixtureImage(
      records: LinkRecords(), gpuSection: LinkFixtureImage.gpuSection(entryCount: 0))
    guard case .some(.some) = validate(valid) else {
      XCTFail("the exact empty .tirgpu container was refused")
      return
    }
    let trailing = LinkFixtureImage(
      records: LinkRecords(),
      gpuSection: LinkFixtureImage.gpuSection(entryCount: 0, trailingBytes: 1))
    if case .some(.some) = validate(trailing) {
      XCTFail("an empty .tirgpu container with trailing bytes validated")
    }
    let binaries = LinkFixtureImage(
      records: LinkRecords(),
      gpuSection: LinkFixtureImage.gpuSection(entryCount: 0, binaryCount: 1))
    if case .some(.some) = validate(binaries) {
      XCTFail("an empty .tirgpu container carrying a binary count validated")
    }
  }

  func testGPURevisionMustBeZero() {
    let image = LinkFixtureImage(
      records: LinkRecords(),
      gpuSection: LinkFixtureImage.gpuSection(entryCount: 0, revision: 1))
    if case .some(.some) = validate(image) {
      XCTFail("a nonzero .tirgpu encoding revision validated")
    }
  }

  func testGPUVersionMustMatchTheTrainNote() {
    let image = LinkFixtureImage(
      records: LinkRecords(),
      gpuSection: LinkFixtureImage.gpuSection(entryCount: 0)) { file in
        file[LinkFixtureImage.gpuAt + 4] = 1
      }
    if case .some(.some) = validate(image) {
      XCTFail("a .tirgpu version different from the train note validated")
    }
  }

  func testValidationCostDoesNotGrowWithEarlierLargeWriteSets() {
    var records = LinkRecords()
    for index: UInt64 in 0..<24 { records.relativeSlots.append(LinkFixtureImage.rwSlot(index)) }
    let image = LinkFixtureImage(records: records)
    guard case .some(.some) = validate(image) else {
      XCTFail("well-formed image refused")
      return
    }
    func round(_ repetitions: Int) -> Duration {
      ContinuousClock().measure {
        for _ in 0..<repetitions {
          guard case .some(.some) = validate(image) else {
            XCTFail("well-formed image refused")
            return
          }
        }
      }
    }
    let early = round(20)
    for _ in 0..<5 { _ = round(20) }
    let late = round(20)
    XCTAssertLessThan(late, early * 4 + .milliseconds(50))
  }
}
