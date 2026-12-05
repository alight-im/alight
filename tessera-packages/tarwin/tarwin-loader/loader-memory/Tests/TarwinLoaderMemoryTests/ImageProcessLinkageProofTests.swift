import XCTest
@testable import TarwinLoaderMemory
import TarwinLoader
import TarwinLoaderLinking

// Proof handoff into process binding (Tarwin.md section 7.2 step 3): the
// catalog proves the immutable image's write set once, and the process binder
// must accept only that exact proof before it uses the proof-carrying binding
// entry point.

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
    let tables: [[UInt8]] = [
      relative, authenticated, imports, [], [], [], le(0, 4), [],
    ]
    let counts: [UInt32] = [
      UInt32(relativeSlots.count), UInt32(authenticatedSlots.count),
      UInt32(self.imports.count), 0, 0, 0, 1, 0,
    ]
    var position = 16 + 16 * tables.count
    var bytes: [UInt8] = [84, 76, 68, 49, 1, 0, 8, 0]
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
}

/// An x64 image of the Tessera profile: an RX segment, an RO segment holding
/// `.tirload`, an RW segment the relocation slots land in, and the Tessera
/// notes after the last loaded file page.
struct LinkFixtureImage {
  static let base: UInt64 = 0x10000
  static let textAt = 256
  static let textBytes = 16
  static let roAt = 4096
  static let rwAt = 8192
  static let rwBytes = 256
  static let notesAt = 12288

  let bytes: [UInt8]

  /// The virtual address of word `index` of the RW segment.
  static func rwSlot(_ index: UInt64) -> UInt64 {
    base + UInt64(rwAt) + index * 8
  }

  init(records: LinkRecords, mutateHeader: ((inout [UInt8]) -> Void)? = nil) {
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
    put(4, 56, 2)
    func program(_ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: Int, _ size: Int) {
      let at = 64 + index * 56
      put(type, at, 4)
      put(flags, at + 4, 4)
      put(UInt64(offset), at + 8, 8)
      put(type == 1 ? Self.base + UInt64(offset) : 0, at + 16, 8)
      put(UInt64(size), at + 32, 8)
      put(type == 1 ? UInt64(size) : 0, at + 40, 8)
      put(type == 1 ? 4096 : 4, at + 48, 8)
    }
    program(0, 1, 5, 0, Self.textAt + Self.textBytes)
    program(1, 1, 4, Self.roAt, section.count)
    program(2, 1, 6, Self.rwAt, Self.rwBytes)
    // `.tirload` is the whole RO segment, at its start.
    for (index, byte) in section.enumerated() { file[Self.roAt + index] = byte }

    func note(_ type: UInt64, _ desc: [UInt8]) {
      file += le(8, 4) + le(UInt64(desc.count), 4) + le(type, 4) + Array("Tessera\0".utf8)
      file += desc + [UInt8](repeating: 0, count: (4 - desc.count % 4) % 4)
    }
    note(1, [UInt8](repeating: 0, count: 32))
    for type: UInt64 in 2...5 { note(type, [0]) }
    note(7, [1, 1])
    program(3, 4, 4, Self.notesAt, file.count - Self.notesAt)

    func aligned() { file += [UInt8](repeating: 0, count: (8 - file.count % 8) % 8) }
    aligned()
    let names = Array("\0.shstrtab\0.text\0.data\0.tirload\0".utf8)
    let shstrAt = file.count
    file += names
    aligned()
    let tableAt = file.count
    let sectionCount = 5
    file += [UInt8](repeating: 0, count: 64 * sectionCount)
    put(UInt64(tableAt), 40, 8)
    put(64, 58, 2)
    put(UInt64(sectionCount), 60, 2)
    put(1, 62, 2)
    func writeSection(
      _ index: Int, _ name: Int, _ flags: UInt64, _ address: UInt64, _ offset: Int, _ size: Int
    ) {
      let at = tableAt + index * 64
      put(UInt64(name), at, 4)
      put(1, at + 4, 4)
      put(flags, at + 8, 8)
      put(address, at + 16, 8)
      put(UInt64(offset), at + 24, 8)
      put(UInt64(size), at + 32, 8)
      put(1, at + 48, 8)
    }
    // shstrtab is type 3, not 1: fix its type field.
    writeSection(1, 1, 0, 0, shstrAt, names.count)
    put(3, tableAt + 64 + 4, 4)
    writeSection(2, 11, 6, Self.base + UInt64(Self.textAt), Self.textAt, Self.textBytes)
    writeSection(3, 17, 3, Self.base + UInt64(Self.rwAt), Self.rwAt, Self.rwBytes)
    writeSection(4, 23, 2, Self.base + UInt64(Self.roAt), Self.roAt, section.count)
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


private struct NullFeatureProvider: CPUFeatureByteProvider {
  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? { nil }
}

private func makeValidatedImage(
  _ image: LinkFixtureImage,
  reservationBytes: UInt64,
  machine: UInt16 = ElfMachine.x64,
  _ body: (InspectedImage, UnsafeRawBufferPointer, LinkValidatedImage) throws -> Void
) throws {
  let inspected = try XCTUnwrap(image.inspect())
  var scratch = [LoaderWriteDestination](
    repeating: LoaderWriteDestination(start: 0, bytes: 0), count: 8)
  try image.bytes.withUnsafeBytes { file in
    try scratch.withUnsafeMutableBufferPointer { writeScratch in
      let validated = try XCTUnwrap(validateLinkImage(
        inspected, file: file, machine: machine,
        reservationBytes: reservationBytes, writeScratch: writeScratch))
      try body(inspected, file, validated)
    }
  }
}

private func makePlainBinder(
  machine: UInt16, directory: LoaderDirectory, section: UnsafeRawBufferPointer,
  image: InspectedImage, file: UnsafeRawBufferPointer
) throws -> PlainImageBinder<NullFeatureProvider> {
  var layout = try XCTUnwrap(StaticTLSLayout(machine: machine, threadPointerAlignment: 64))
  let tls = try XCTUnwrap(reserveInitialImageTLS(image, file: file, layout: &layout))
  let imports = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
  let runtime = UnsafeBufferPointer<ResolvedRuntimeBinding>(start: nil, count: 0)
  let features = UnsafeRawBufferPointer(start: nil, count: 0)
  let empty = UnsafeMutableRawBufferPointer(start: nil, count: 0)
  return PlainImageBinder(
    machine: machine, directory: directory, section: section, imageRole: .ordinary,
    importAddresses: imports, runtimeBindings: runtime, trustedFeatures: features,
    tls: tls, initializerContext: .processMainThread, dispatchScratch: empty,
    featureScratch: empty, exceptionScratch: empty, rollback: empty,
    provider: NullFeatureProvider())
}

final class ImageProcessLinkageProofTests: XCTestCase {
  private let reservationBytes: UInt64 = 0x10000 + 16384

  func testPlainBinderAcceptsTheExactCatalogProof() throws {
    var records = LinkRecords()
    records.relativeSlots = [LinkFixtureImage.rwSlot(0)]
    let image = LinkFixtureImage(records: records)
    try makeValidatedImage(image, reservationBytes: reservationBytes) { inspected, file, validated in
      var binder = try makePlainBinder(
        machine: ElfMachine.x64, directory: validated.directory, section: validated.section,
        image: inspected, file: file)
      XCTAssertTrue(binder.validateLinkage(validated))
      XCTAssertEqual(binder.validatedLink?.machine, validated.machine)
      XCTAssertEqual(binder.validatedLink?.reservationBytes, validated.reservationBytes)
    }
  }

  func testPlainBinderRefusesAProofForAnotherMachine() throws {
    let image = LinkFixtureImage(records: LinkRecords())
    try makeValidatedImage(image, reservationBytes: reservationBytes) { inspected, file, validated in
      var binder = try makePlainBinder(
        machine: ElfMachine.aarch64, directory: validated.directory, section: validated.section,
        image: inspected, file: file)
      XCTAssertFalse(binder.validateLinkage(validated))
      XCTAssertNil(binder.validatedLink)
    }
  }

  func testPlainBinderRefusesAProofForAnotherLoaderSection() throws {
    let image = LinkFixtureImage(records: LinkRecords())
    try makeValidatedImage(image, reservationBytes: reservationBytes) { inspected, file, validated in
      let shifted = UnsafeRawBufferPointer(rebasing: validated.section.dropFirst())
      var binder = try makePlainBinder(
        machine: ElfMachine.x64, directory: validated.directory, section: shifted,
        image: inspected, file: file)
      XCTAssertFalse(binder.validateLinkage(validated))
      XCTAssertNil(binder.validatedLink)
    }
  }
}
