@testable import TarwinLoader
import XCTest

// Eager import binding (Tarwin.md section 7.2 step 3; TVISA.md section 18.4
// rule 1): an image's imports bind against the modules its process has
// loaded, through each module's export index, and one import that cannot be
// bound refuses the image with TIR-RT-0200.

private func le(_ value: UInt64, _ n: Int) -> [UInt8] {
  (0..<n).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

struct FrameworkExport {
  var name: String
  /// Nonzero for a function, zero for a data object.
  var tag: UInt32
}

/// A framework image of the Tessera profile with a dynamic symbol table:
/// one tagged landing pad per function export, one word of `.rodata` per
/// data export, and optional RIDL metadata.
struct FrameworkImage {
  static let base: UInt64 = 0x10000
  var bytes: [UInt8]
  let machine: UInt16
  /// Image-relative address of each export, by name.
  var addresses: [String: UInt64] = [:]

  static func metadata(name: String, abis: [([UInt8], UInt8)]) -> [UInt8] {
    var blob = Array("RIDL".utf8) + le(1, 2) + le(0, 2)
    blob += le(UInt64(name.utf8.count), 4) + Array(name.utf8)
    blob += le(UInt64(abis.count), 4)
    for (uuid, status) in abis { blob += uuid + [status] }
    blob += le(0, 4) + [UInt8](repeating: 7, count: 32) + le(0, 4)
    return blob
  }

  init(
    machine: UInt16 = ElfMachine.x64, exports: [FrameworkExport], metadata: [UInt8]? = nil,
    kind: UInt8 = 1
  ) {
    self.machine = machine
    let page = Int(imagePage(machine))
    let functions = exports.filter { $0.tag != 0 }
    let objects = exports.filter { $0.tag == 0 }
    let textAt = 256
    let textBytes = 16 * (functions.count + 2)
    let dataAt = (textAt + textBytes + page - 1) / page * page
    let dataBytes = 8 * max(objects.count, 1)
    let notesAt = (dataAt + dataBytes + page - 1) / page * page
    var file = [UInt8](repeating: 0, count: notesAt)
    func put(_ value: UInt64, _ at: Int, _ n: Int) {
      for i in 0..<n { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(0x464c_457f, 0, 4)
    file[4...6] = [2, 1, 1]
    put(3, 16, 2)
    put(UInt64(machine), 18, 2)
    put(1, 20, 4)
    put(64, 32, 8)
    put(64, 52, 2)
    put(56, 54, 2)
    put(3, 56, 2)
    func program(_ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: Int, _ size: Int) {
      let at = 64 + index * 56
      put(type, at, 4)
      put(flags, at + 4, 4)
      put(UInt64(offset), at + 8, 8)
      put(type == 1 ? Self.base + UInt64(offset) : 0, at + 16, 8)
      put(UInt64(size), at + 32, 8)
      put(type == 1 ? UInt64(size) : 0, at + 40, 8)
      put(type == 1 ? UInt64(page) : 4, at + 48, 8)
    }
    program(0, 1, 5, 0, textAt + textBytes)
    program(1, 1, 4, dataAt, dataBytes)

    var symbols = [UInt8](repeating: 0, count: 24)
    var strings: [UInt8] = [0]
    var function = 0
    var object = 0
    for export in exports {
      let name = strings.count
      strings += Array(export.name.utf8) + [0]
      var value: UInt64
      if export.tag != 0 {
        let entry = textAt + 16 * (function + 1)
        function += 1
        put(UInt64(export.tag), entry - 4, 4)
        switch machine {
        case ElfMachine.aarch64: put(0xd503_245f, entry, 4)
        case ElfMachine.rv64: put(UInt64(export.tag << 12 | 0x17), entry, 4)
        default:
          file[entry - 5] = 0xb8
          put(0xfa1e_0ff3, entry, 4)
        }
        value = Self.base + UInt64(entry)
        symbols += le(UInt64(name), 4) + [0x12, 0] + le(4, 2) + le(value, 8) + le(4, 8)
      } else {
        value = Self.base + UInt64(dataAt + 8 * object)
        object += 1
        symbols += le(UInt64(name), 4) + [0x11, 0] + le(5, 2) + le(value, 8) + le(8, 8)
      }
      addresses[export.name] = value
    }
    if exports.isEmpty { strings.append(0) }

    // Notes, after the last loaded file page.
    func note(_ type: UInt64, _ desc: [UInt8]) {
      file += le(8, 4) + le(UInt64(desc.count), 4) + le(type, 4) + Array("Tessera\0".utf8)
      file += desc + [UInt8](repeating: 0, count: (4 - desc.count % 4) % 4)
    }
    note(1, [UInt8](repeating: 0, count: 32))
    for type: UInt64 in 2...5 { note(type, [0]) }
    note(7, [1, kind])
    program(2, 4, 4, notesAt, file.count - notesAt)

    func aligned() { file += [UInt8](repeating: 0, count: (8 - file.count % 8) % 8) }
    aligned()
    let symbolsAt = file.count
    file += symbols
    let stringsAt = file.count
    file += strings
    aligned()
    let metadataAt = file.count
    file += metadata ?? []
    aligned()
    let sectionNames = Array("\0.shstrtab\0.dynsym\0.dynstr\0.text\0.rodata\0.ridlmeta\0".utf8)
    let namesAt = file.count
    file += sectionNames
    aligned()
    let tableAt = file.count
    let sectionCount = metadata == nil ? 6 : 7
    file += [UInt8](repeating: 0, count: 64 * sectionCount)
    put(UInt64(tableAt), 40, 8)
    put(64, 58, 2)
    put(UInt64(sectionCount), 60, 2)
    put(1, 62, 2)
    func section(
      _ index: Int, name: Int, type: UInt64, flags: UInt64, address: UInt64, offset: Int,
      size: Int, link: UInt64 = 0, info: UInt64 = 0, align: UInt64 = 1, entry: UInt64 = 0
    ) {
      let at = tableAt + index * 64
      put(UInt64(name), at, 4)
      put(type, at + 4, 4)
      put(flags, at + 8, 8)
      put(address, at + 16, 8)
      put(UInt64(offset), at + 24, 8)
      put(UInt64(size), at + 32, 8)
      put(link, at + 40, 4)
      put(info, at + 44, 4)
      put(align, at + 48, 8)
      put(entry, at + 56, 8)
    }
    section(1, name: 1, type: 3, flags: 0, address: 0, offset: namesAt, size: sectionNames.count)
    section(
      2, name: 11, type: 11, flags: 0, address: 0, offset: symbolsAt, size: symbols.count,
      link: 3, info: 1, align: 8, entry: 24)
    section(3, name: 19, type: 3, flags: 0, address: 0, offset: stringsAt, size: strings.count)
    section(
      4, name: 27, type: 1, flags: 6, address: Self.base + UInt64(textAt), offset: textAt,
      size: textBytes, align: 16)
    section(
      5, name: 33, type: 1, flags: 2, address: Self.base + UInt64(dataAt), offset: dataAt,
      size: dataBytes, align: 8)
    if let metadata {
      section(6, name: 41, type: 1, flags: 0, address: 0, offset: metadataAt, size: metadata.count)
    }
    bytes = file
  }

  func inspect() -> InspectedImage? {
    bytes.withUnsafeBytes {
      inspectELF(
        $0, target: machine, addressLimit: 1 << 32, finalized: false, requiresEntry: false)
    }
  }
}

/// A pinned export index of one framework image, for a test's lifetime.
final class PinnedExports {
  let records: UnsafeMutableBufferPointer<ImageExportRecord>
  let names: UnsafeMutableRawBufferPointer
  let metadata: UnsafeMutableRawBufferPointer
  let index: ImageExportIndex?
  let requirement: ImageExportRequirement?

  init(_ image: FrameworkImage, shortBy: Int = 0) {
    let inspected = image.inspect()
    let need = inspected.flatMap { parsed in
      image.bytes.withUnsafeBytes { imageExportRequirement(parsed, file: $0) }
    }
    requirement = need
    records = .allocate(capacity: max((need?.exports ?? 0) - shortBy, 0))
    records.initialize(repeating: ImageExportRecord())
    names = .allocate(byteCount: need?.nameBytes ?? 0, alignment: 1)
    metadata = .allocate(byteCount: need?.metadataBytes ?? 0, alignment: 1)
    let storage = ImageExportStorage(records: records, names: names, metadata: metadata)
    index = inspected.flatMap { parsed in
      image.bytes.withUnsafeBytes {
        ImageExportIndex(parsed, file: $0, machine: image.machine, storage: storage)
      }
    }
  }

  deinit {
    records.deallocate()
    names.deallocate()
    metadata.deallocate()
  }

  func find(_ name: String) -> ImageExport? {
    Array(name.utf8).withUnsafeBytes { index?.find($0) }
  }
}

struct TestImport {
  var module: String
  var symbol: String
  /// Nonzero for a function import.
  var tag: UInt32
  /// Nil for a package framework.
  var uuid: [UInt8]?
}

/// A `.tirload` section whose only records are `imports`.
func importSection(_ imports: [TestImport]) -> [UInt8] {
  var table: [UInt8] = []
  for (index, entry) in imports.enumerated() {
    table += le(UInt64(index * 8), 8) + [entry.tag == 0 ? 1 : 0, entry.uuid == nil ? 1 : 0]
    table += entry.uuid ?? [UInt8](repeating: 0, count: 16)
    table += le(UInt64(entry.tag), 4)
    table += le(UInt64(entry.module.utf8.count), 2) + Array(entry.module.utf8)
    table += le(UInt64(entry.symbol.utf8.count), 2) + Array(entry.symbol.utf8)
  }
  // The GPU table always holds its one record.
  let tables: [[UInt8]] = [[], [], table, [], [], [], le(0, 4), []]
  var position = 16 + 16 * tables.count
  let total = position + table.count + 4
  var bytes: [UInt8] = [84, 76, 68, 49, 1, 0, UInt8(tables.count), 0]
  bytes += le(UInt64(total), 4) + [0, 0, 0, 0]
  for (index, each) in tables.enumerated() {
    bytes += le(UInt64(position), 4) + le(UInt64(each.count), 4)
    bytes += le(index == 2 ? UInt64(imports.count) : index == 6 ? 1 : 0, 4) + [0, 0, 0, 0]
    position += each.count
  }
  return bytes + table + le(0, 4)
}

/// A process's module table with the pinned names and indexes it refers to.
final class TestProcessModules {
  let records: UnsafeMutableBufferPointer<ImageModuleRecord>
  var table: ImageModuleTable
  private var names: [UnsafeMutableRawBufferPointer] = []
  private var pinned: [PinnedExports] = []

  init(capacity: Int) {
    records = .allocate(capacity: capacity)
    records.initialize(repeating: ImageModuleRecord())
    table = ImageModuleTable(records: records)
  }

  deinit {
    records.deallocate()
    for name in names { name.deallocate() }
  }

  func reserve(_ name: String) -> ImageModuleReserve {
    let pin = UnsafeMutableRawBufferPointer.allocate(byteCount: name.utf8.count, alignment: 1)
    pin.copyBytes(from: Array(name.utf8))
    names.append(pin)
    return table.reserve(name: UnsafeRawBufferPointer(pin))
  }

  @discardableResult
  func load(_ name: String, _ exports: PinnedExports, base: UInt64) -> ImageModuleBind? {
    guard case .reserved(let handle) = reserve(name), let index = exports.index else { return nil }
    pinned.append(exports)
    return table.bind(handle, exports: index, base: base)
  }

  func state(_ name: String) -> ImageModuleState {
    Array(name.utf8).withUnsafeBytes { table.state(of: $0) }
  }

  func resolve(_ imports: [TestImport], sentinel: UInt64 = 0xdead)
    -> (ImageImportResolution, [UInt64])
  {
    let section = importSection(imports)
    var addresses = [UInt64](repeating: sentinel, count: imports.count)
    let result: ImageImportResolution = section.withUnsafeBytes { raw in
      guard let directory = inspectLoaderRecords(raw, addressLimit: 1 << 32) else {
        return .invalid
      }
      return addresses.withUnsafeMutableBufferPointer {
        table.resolve(directory, section: raw, addresses: $0)
      }
    }
    return (result, addresses)
  }
}

private let currentABI = [UInt8](repeating: 0x11, count: 16)
private let supportedABI = [UInt8](repeating: 0x22, count: 16)
private let retiredABI = [UInt8](repeating: 0x33, count: 16)
private let unknownABI = [UInt8](repeating: 0x44, count: 16)

private func graphicsImage(machine: UInt16 = ElfMachine.x64) -> FrameworkImage {
  FrameworkImage(
    machine: machine,
    exports: [
      .init(name: "draw", tag: 0x1234_5678), .init(name: "clear", tag: 0x0abc_def1),
      .init(name: "palette", tag: 0),
    ],
    metadata: FrameworkImage.metadata(
      name: "org.graphics", abis: [(currentABI, 0), (supportedABI, 1), (retiredABI, 2)]))
}

final class ImageImportBindingTests: XCTestCase {
  func testIndexFindsEveryExportWithItsEntryTagOnEachMachine() throws {
    for machine in [ElfMachine.x64, ElfMachine.aarch64, ElfMachine.rv64] {
      let image = graphicsImage(machine: machine)
      let exports = PinnedExports(image)
      XCTAssertNotNil(exports.index, "machine \(machine)")
      XCTAssertEqual(
        exports.find("draw"),
        ImageExport(address: try XCTUnwrap(image.addresses["draw"]), kind: .function,
          typeTag: 0x1234_5678))
      XCTAssertEqual(
        exports.find("clear"),
        ImageExport(address: try XCTUnwrap(image.addresses["clear"]), kind: .function,
          typeTag: 0x0abc_def1))
      XCTAssertEqual(
        exports.find("palette"),
        ImageExport(address: try XCTUnwrap(image.addresses["palette"]), kind: .data, typeTag: 0))
      for absent in ["dra", "draws", "", "Draw", "palette\0"] {
        XCTAssertNil(exports.find(absent), absent)
      }
    }
  }

  func testIndexRefusesWhatCannotBeBound() throws {
    // An executable exports nothing to other images.
    let executable = FrameworkImage(
      exports: [.init(name: "draw", tag: 0x1234_5678)], kind: 0)
    XCTAssertNotNil(executable.inspect())
    XCTAssertNil(PinnedExports(executable).index)

    // Two exports of one name have no single address.
    let twice = FrameworkImage(exports: [
      .init(name: "draw", tag: 0x1234_5678), .init(name: "other", tag: 0x1234_5678),
      .init(name: "draw", tag: 0x0abc_def1),
    ])
    XCTAssertNotNil(twice.inspect())
    XCTAssertNil(PinnedExports(twice).index)

    // A function export whose entry is not a landing pad.
    var bare = graphicsImage()
    let entry = Int(try XCTUnwrap(bare.addresses["clear"]) - FrameworkImage.base)
    bare.bytes[entry] ^= 0xff
    XCTAssertNotNil(bare.inspect())
    XCTAssertNil(PinnedExports(bare).index)

    // A landing pad of another machine.
    var foreign = graphicsImage(machine: ElfMachine.aarch64)
    let pad = Int(try XCTUnwrap(foreign.addresses["draw"]) - FrameworkImage.base)
    foreign.bytes[pad..<(pad + 4)] = [0xf3, 0x0f, 0x1e, 0xfa]
    XCTAssertNil(PinnedExports(foreign).index)

    // Metadata that is not a RIDL blob.
    let garbage = FrameworkImage(
      exports: [.init(name: "draw", tag: 0x1234_5678)], metadata: [1, 2, 3, 4, 5, 6, 7, 8])
    XCTAssertNotNil(garbage.inspect())
    XCTAssertNil(PinnedExports(garbage).index)

    // Storage one record short.
    XCTAssertNil(PinnedExports(graphicsImage(), shortBy: 1).index)
    XCTAssertNotNil(PinnedExports(graphicsImage()).index)
  }

  func testImageWithoutExportsIndexesAsEmpty() throws {
    let image = FrameworkImage(exports: [])
    let exports = PinnedExports(image)
    XCTAssertEqual(exports.requirement?.exports, 0)
    XCTAssertNotNil(exports.index)
    XCTAssertNil(exports.find("draw"))
  }

  func testResolvesImportsToAddressesInTheProcess() throws {
    let graphics = graphicsImage()
    let audio = FrameworkImage(exports: [
      .init(name: "play", tag: 0x0555_1111), .init(name: "draw", tag: 0x0666_2222),
    ])
    let modules = TestProcessModules(capacity: 4)
    XCTAssertEqual(modules.load("org.graphics", PinnedExports(graphics), base: 0x7_0000_0000), .bound)
    XCTAssertEqual(modules.load("audio", PinnedExports(audio), base: 0x9_0000_0000), .bound)
    XCTAssertEqual(modules.state("org.graphics"), .loaded(base: 0x7_0000_0000))

    let (result, addresses) = modules.resolve([
      .init(module: "audio", symbol: "draw", tag: 0x0666_2222, uuid: nil),
      .init(module: "org.graphics", symbol: "draw", tag: 0x1234_5678, uuid: currentABI),
      .init(module: "org.graphics", symbol: "palette", tag: 0, uuid: supportedABI),
      .init(module: "audio", symbol: "play", tag: 0x0555_1111, uuid: nil),
      .init(module: "org.graphics", symbol: "clear", tag: 0x0abc_def1, uuid: currentABI),
    ])
    XCTAssertEqual(result, .resolved)
    XCTAssertEqual(
      addresses,
      [
        0x9_0000_0000 + audio.addresses["draw"]!, 0x7_0000_0000 + graphics.addresses["draw"]!,
        0x7_0000_0000 + graphics.addresses["palette"]!, 0x9_0000_0000 + audio.addresses["play"]!,
        0x7_0000_0000 + graphics.addresses["clear"]!,
      ])

    let (none, empty) = modules.resolve([])
    XCTAssertEqual(none, .resolved)
    XCTAssertTrue(empty.isEmpty)
  }

  func testOneUnboundImportRefusesTheImageAndLeavesNoAddress() throws {
    let modules = TestProcessModules(capacity: 4)
    modules.load("org.graphics", PinnedExports(graphicsImage()), base: 0x7_0000_0000)
    modules.load(
      "plain", PinnedExports(FrameworkImage(exports: [.init(name: "run", tag: 0x0111_2222)])),
      base: 0x8_0000_0000)
    let good = TestImport(module: "org.graphics", symbol: "draw", tag: 0x1234_5678, uuid: currentABI)
    let cases: [(TestImport, ImageLinkFailureCause)] = [
      (.init(module: "org.missing", symbol: "draw", tag: 0x1234_5678, uuid: currentABI),
        .moduleMissing),
      (.init(module: "org.graphics", symbol: "draw", tag: 0x1234_5678, uuid: unknownABI),
        .abiUnsupported),
      (.init(module: "org.graphics", symbol: "draw", tag: 0x1234_5678, uuid: retiredABI),
        .abiUnsupported),
      // A RIDL import cannot be satisfied by an image that is not a RIDL module.
      (.init(module: "plain", symbol: "run", tag: 0x0111_2222, uuid: currentABI), .abiUnsupported),
      (.init(module: "org.graphics", symbol: "drawn", tag: 0x1234_5678, uuid: currentABI),
        .symbolMissing),
      (.init(module: "org.graphics", symbol: "palette", tag: 0x1234_5678, uuid: currentABI),
        .kindMismatch),
      (.init(module: "org.graphics", symbol: "draw", tag: 0, uuid: currentABI), .kindMismatch),
      (.init(module: "org.graphics", symbol: "draw", tag: 0x1234_5679, uuid: currentABI),
        .tagMismatch),
    ]
    for (bad, cause) in cases {
      let (result, addresses) = modules.resolve([good, good, bad, good])
      guard case .linkFailure(let failure) = result else {
        XCTFail("\(cause): \(result)")
        continue
      }
      XCTAssertEqual(failure.index, 2)
      XCTAssertEqual(failure.cause, cause)
      XCTAssertEqual(failure.runtimeReport, LoaderRuntimeReport(family: .tir, number: 200))
      XCTAssertEqual(addresses, [0, 0, 0, 0], "\(cause)")
    }
    // The supported ABI checked after a refused one is still accepted, and
    // a refused one after an accepted one is still refused.
    let supported = TestImport(
      module: "org.graphics", symbol: "clear", tag: 0x0abc_def1, uuid: supportedABI)
    XCTAssertEqual(modules.resolve([good, supported, good]).0, .resolved)
    let retired = TestImport(
      module: "org.graphics", symbol: "clear", tag: 0x0abc_def1, uuid: retiredABI)
    guard case .linkFailure(let late) = modules.resolve([good, supported, good, retired]).0 else {
      return XCTFail("a retired ABI was bound")
    }
    XCTAssertEqual(late.index, 3)
  }

  func testResolveRefusesBuffersThatDoNotMatchTheRecords() throws {
    let modules = TestProcessModules(capacity: 2)
    modules.load("org.graphics", PinnedExports(graphicsImage()), base: 0x7_0000_0000)
    let section = importSection([
      .init(module: "org.graphics", symbol: "draw", tag: 0x1234_5678, uuid: currentABI)
    ])
    section.withUnsafeBytes { raw in
      let directory = inspectLoaderRecords(raw, addressLimit: 1 << 32)!
      for count in [0, 2] {
        var addresses = [UInt64](repeating: 9, count: count)
        let result = addresses.withUnsafeMutableBufferPointer {
          modules.table.resolve(directory, section: raw, addresses: $0)
        }
        XCTAssertEqual(result, .invalid)
        XCTAssertEqual(addresses, [UInt64](repeating: 0, count: count))
      }
    }
    // An address past the end of the address space is not an address.
    let high = TestProcessModules(capacity: 1)
    high.load("org.graphics", PinnedExports(graphicsImage()), base: UInt64.max - 0x100)
    let (result, addresses) = high.resolve([
      .init(module: "org.graphics", symbol: "draw", tag: 0x1234_5678, uuid: currentABI)
    ])
    XCTAssertEqual(result, .invalid)
    XCTAssertEqual(addresses, [0])
  }

  func testOneModuleOfANamePerProcessAndReservationsEnd() throws {
    let modules = TestProcessModules(capacity: 2)
    guard case .reserved(let first) = modules.reserve("org.graphics") else {
      return XCTFail("not reserved")
    }
    XCTAssertEqual(modules.state("org.graphics"), .loading)
    XCTAssertEqual(modules.reserve("org.graphics"), .present)
    XCTAssertEqual(modules.reserve(""), .invalid)

    // A RIDL module binds only under the name its metadata carries.
    let other = PinnedExports(
      FrameworkImage(
        exports: [], metadata: FrameworkImage.metadata(name: "org.other", abis: [(currentABI, 0)])))
    XCTAssertEqual(modules.table.bind(first, exports: other.index!, base: 0x1000), .misnamed)
    XCTAssertEqual(modules.state("org.graphics"), .loading)
    let graphics = PinnedExports(graphicsImage())
    XCTAssertEqual(modules.table.bind(first, exports: graphics.index!, base: 0x1000), .bound)
    XCTAssertEqual(modules.table.bind(first, exports: graphics.index!, base: 0x2000), .unknown)
    XCTAssertEqual(modules.state("org.graphics"), .loaded(base: 0x1000))

    guard case .reserved(let second) = modules.reserve("b") else { return XCTFail("not reserved") }
    XCTAssertEqual(modules.reserve("c"), .full)
    XCTAssertTrue(modules.table.withdraw(first))
    XCTAssertFalse(modules.table.withdraw(first))
    XCTAssertEqual(modules.state("org.graphics"), .absent)
    XCTAssertEqual(modules.state("b"), .loading)
    // The withdrawn handle names nothing, also once its name is reserved again.
    guard case .reserved(let again) = modules.reserve("org.graphics") else {
      return XCTFail("not reserved")
    }
    XCTAssertEqual(modules.table.bind(first, exports: graphics.index!, base: 0x1000), .unknown)
    XCTAssertEqual(modules.table.bind(again, exports: graphics.index!, base: 0x3000), .bound)
    XCTAssertTrue(modules.table.withdraw(second))
    XCTAssertEqual(modules.table.count, 1)
  }

  func testModuleNamesAndExportIndexesOverlappingTableRecordsAreInvalid() throws {
    let modules = TestProcessModules(capacity: 20)
    let overlappingName = UnsafeRawBufferPointer(start: modules.records.baseAddress, count: 8)
    XCTAssertEqual(modules.table.reserve(name: overlappingName), .invalid)
    XCTAssertEqual(modules.table.count, 0)

    guard case .reserved(let handle) = modules.reserve("org.graphics") else {
      return XCTFail("not reserved")
    }
    // Build a valid export index in the unused tail of the module table's
    // record allocation. It overlaps mutable table storage without corrupting
    // the live first reservation, so before the ownership check this binding
    // succeeds; after it the binding is invalid and the reservation remains.
    let framework = FrameworkImage(exports: [.init(name: "run", tag: 0x0111_2222)])
    guard let inspected = framework.inspect(),
      let need = framework.bytes.withUnsafeBytes({ imageExportRequirement(inspected, file: $0) })
    else { return XCTFail("no export requirement") }
    let tableStride = MemoryLayout<ImageModuleRecord>.stride
    let storageStart = UnsafeMutableRawPointer(modules.records.baseAddress!.advanced(by: 3))
    let storageBytes = (modules.records.count - 3) * tableStride
    let exportRecordBytes = MemoryLayout<ImageExportRecord>.stride * max(need.exports, 1)
    guard exportRecordBytes + need.nameBytes + need.metadataBytes <= storageBytes else {
      return XCTFail("fixture storage is too small")
    }
    let exportRecords = UnsafeMutableBufferPointer<ImageExportRecord>(
      start: storageStart.assumingMemoryBound(to: ImageExportRecord.self),
      count: max(need.exports, 1))
    exportRecords.initialize(repeating: ImageExportRecord())
    let names = UnsafeMutableRawBufferPointer(
      start: storageStart + exportRecordBytes, count: need.nameBytes)
    let metadata = UnsafeMutableRawBufferPointer(
      start: storageStart + exportRecordBytes + need.nameBytes, count: need.metadataBytes)
    let storage = ImageExportStorage(records: exportRecords, names: names, metadata: metadata)
    guard let overlappingExports = framework.bytes.withUnsafeBytes({
      ImageExportIndex(inspected, file: $0, machine: framework.machine, storage: storage)
    }) else { return XCTFail("overlapping export index was not valid") }
    XCTAssertEqual(modules.table.bind(handle, exports: overlappingExports, base: 0x1000), .invalid)
    XCTAssertEqual(modules.state("org.graphics"), .loading)
  }

  func testScanNamesEachFrameworkToLoadInTurnAndDetectsACycle() throws {
    let imports: [TestImport] = [
      .init(module: "a", symbol: "f", tag: 0x0111_2222, uuid: nil),
      .init(module: "a", symbol: "g", tag: 0x0111_2222, uuid: nil),
      .init(module: "b", symbol: "f", tag: 0x0111_2222, uuid: nil),
      .init(module: "a", symbol: "h", tag: 0x0111_2222, uuid: nil),
      .init(module: "c", symbol: "f", tag: 0x0111_2222, uuid: nil),
    ]
    let section = importSection(imports)
    let modules = TestProcessModules(capacity: 4)
    let framework = FrameworkImage(exports: [.init(name: "f", tag: 0x0111_2222)])
    section.withUnsafeBytes { raw in
      let directory = inspectLoaderRecords(raw, addressLimit: 1 << 32)!
      var scan = ImageImportScan(directory, section: raw)!
      var asked: [String] = []
      var steps = 0
      loop: while steps < 10 {
        steps += 1
        switch scan.next(in: modules.table) {
        case .complete: break loop
        case .cyclic: XCTFail("no cycle here"); break loop
        case .module(let record):
          let name = String(decoding: raw[record.module], as: UTF8.self)
          asked.append(name)
          // Asking again before the module is loaded names the same import.
          guard case .module(let same) = scan.next(in: modules.table) else {
            XCTFail("scan moved past an unloaded module"); break loop
          }
          XCTAssertEqual(same.module, record.module)
          modules.load(name, PinnedExports(framework), base: 0x1_0000_0000 * UInt64(asked.count))
        }
      }
      XCTAssertEqual(asked, ["a", "b", "c"])

      // A module whose load is in progress above is a cycle.
      var again = ImageImportScan(directory, section: raw)!
      let looping = TestProcessModules(capacity: 2)
      _ = looping.reserve("a")
      guard case .cyclic(let record) = again.next(in: looping.table) else {
        return XCTFail("cycle not reported")
      }
      XCTAssertEqual(String(decoding: raw[record.module], as: UTF8.self), "a")
    }
  }
}
