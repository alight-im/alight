import XCTest
@testable import TarwinLoaderLinking
import TarwinLoader

// Batch closure symbol resolution (Tarwin.md section 7.2 step 3): a
// dependency-ordered closure resolves every image's imports in one pass each,
// binding each framework before its dependents, and one import that cannot be
// bound refuses the closure with nothing left bound.

private func le(_ value: UInt64, _ n: Int) -> [UInt8] {
  (0..<n).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func textBytes(_ string: String) -> [UInt8] {
  let bytes = Array(string.utf8)
  return le(UInt64(bytes.count), 2) + bytes
}

private func tld1(imports: [(slot: UInt64, module: String, symbol: String)]) -> [UInt8] {
  var table: [UInt8] = []
  for entry in imports {
    // Data object of a package framework: kinds 1 and 1, zero tag.
    table += le(entry.slot, 8) + [1, 1] + [UInt8](repeating: 0, count: 16) + le(0, 4)
    table += textBytes(entry.module) + textBytes(entry.symbol)
  }
  let tables: [[UInt8]] = [[], [], table, [], [], [], le(0, 4), []]
  let counts: [UInt32] = [0, 0, UInt32(imports.count), 0, 0, 0, 1, 0]
  var position = 16 + 16 * tables.count
  let total = position + tables.reduce(0) { $0 + $1.count }
  var bytes: [UInt8] = [84, 76, 68, 49, 1, 0, 8, 0]
  bytes += le(UInt64(total), 4) + [0, 0, 0, 0]
  for (index, each) in tables.enumerated() {
    bytes += le(UInt64(position), 4) + le(UInt64(each.count), 4)
      + le(UInt64(counts[index]), 4) + [0, 0, 0, 0]
    position += each.count
  }
  for each in tables { bytes += each }
  return bytes
}

/// An x64 image of the Tessera profile with `.tirload` in the RO segment,
/// an RW segment for import slots and, for frameworks, a dynamic symbol
/// table exporting data objects of `.rodata`.
struct ClosureFixture {
  static let base: UInt64 = 0x10000
  static let textAt = 256
  static let textBytes = 16
  static let roAt = 4096
  static let rwAt = 8192
  static let rwBytes = 256
  static let importAt = rwAt + 128
  static let relroBytes = 128
  static let notesAt = 12288

  let bytes: [UInt8]
  /// Virtual addresses of the data exports, by name.
  var objects: [String: UInt64] = [:]

  static func rwSlot(_ index: UInt64) -> UInt64 {
    base + UInt64(rwAt) + index * 8
  }

  /// The virtual address of data-import slot `index` in `.tirimport`.
  static func importSlot(_ index: UInt64) -> UInt64 {
    base + UInt64(importAt) + 16 + index * 8
  }

  init(
    imports: [(slot: UInt64, module: String, symbol: String)], exports: [String] = []
  ) {
    let records = tld1(imports: imports)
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
    put(5, 56, 2)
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
    // The RO segment holds `.tirload` and, 8-aligned behind it, one 8-byte
    // data object per export.
    let objectsAt = (Self.roAt + records.count + 7) & ~7
    let objectBytes = 8 * max(exports.count, 1)
    let roBytes = objectsAt - Self.roAt + objectBytes
    program(0, 1, 5, 0, Self.textAt + Self.textBytes)
    program(1, 1, 4, Self.roAt, roBytes)
    program(2, 1, 6, Self.rwAt, Self.rwBytes)
    program(3, 0x6474_e552, 4, Self.importAt, Self.relroBytes)
    // `.tirimport` is one zeroed data-import slot behind its A.2 counts.
    put(0, Self.importAt, 4)
    put(UInt64(imports.count), Self.importAt + 4, 4)
    put(0, Self.importAt + 8, 4)
    put(0, Self.importAt + 12, 4)
    for (index, byte) in records.enumerated() { file[Self.roAt + index] = byte }

    func note(_ type: UInt64, _ desc: [UInt8]) {
      file += le(8, 4) + le(UInt64(desc.count), 4) + le(type, 4) + Array("Tessera\0".utf8)
      file += desc + [UInt8](repeating: 0, count: (4 - desc.count % 4) % 4)
    }
    note(1, [UInt8](repeating: 0, count: 32))
    for type: UInt64 in 2...5 { note(type, [0]) }
    note(7, [1, 1])
    program(4, 4, 4, Self.notesAt, file.count - Self.notesAt)

    var symbols = [UInt8](repeating: 0, count: 24)
    var strings: [UInt8] = [0]
    for (index, export) in exports.enumerated() {
      let name = strings.count
      strings += Array(export.utf8) + [0]
      let value = Self.base + UInt64(objectsAt + 8 * index)
      objects[export] = value
      // Section index 5 is `.rodata` below.
      symbols += le(UInt64(name), 4) + [0x11, 0] + le(5, 2) + le(value, 8) + le(8, 8)
    }
    if exports.isEmpty { strings.append(0) }

    func aligned() { file += [UInt8](repeating: 0, count: (8 - file.count % 8) % 8) }
    aligned()
    let symbolsAt = file.count
    file += symbols
    let stringsAt = file.count
    file += strings
    aligned()
    let orderedNames = [
      ".shstrtab", ".dynsym", ".dynstr", ".text", ".rodata", ".tirimport", ".data",
      ".tirload",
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
    let sectionCount = 9
    file += [UInt8](repeating: 0, count: 64 * sectionCount)
    put(UInt64(tableAt), 40, 8)
    put(64, 58, 2)
    put(UInt64(sectionCount), 60, 2)
    put(1, 62, 2)
    func writeSection(
      _ index: Int, _ name: String, _ type: UInt64, _ flags: UInt64, _ address: UInt64,
      _ offset: Int, _ size: Int, link: UInt64 = 0, info: UInt64 = 0, align: UInt64 = 1,
      entry: UInt64 = 0
    ) {
      let at = tableAt + index * 64
      put(UInt64(nameOffsets[name]!), at, 4)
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
    writeSection(1, ".shstrtab", 3, 0, 0, shstrAt, names.count)
    writeSection(
      2, ".dynsym", 11, 0, 0, symbolsAt, symbols.count, link: 3, info: 1, align: 8, entry: 24)
    writeSection(3, ".dynstr", 3, 0, 0, stringsAt, strings.count)
    // Sections are in the TVISA 18.2 order the inventory validation requires.
    writeSection(4, ".text", 1, 6, Self.base + UInt64(Self.textAt), Self.textAt, Self.textBytes)
    writeSection(
      5, ".rodata", 1, 2, Self.base + UInt64(objectsAt), objectsAt, objectBytes)
    writeSection(
      6, ".tirimport", 1, 3, Self.base + UInt64(Self.importAt), Self.importAt,
      16 + imports.count * 8)
    writeSection(7, ".data", 1, 3, Self.base + UInt64(Self.rwAt), Self.rwAt, 128)
    writeSection(
      8, ".tirload", 1, 2, Self.base + UInt64(Self.roAt), Self.roAt, records.count)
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

/// A validated closure image with its export index in pinned storage.
final class PinnedClosureImage {
  let fixture: ClosureFixture
  let validated: LinkValidatedImage?
  let exports: ImageExportIndex?
  private let exportRecords: UnsafeMutableBufferPointer<ImageExportRecord>
  private let exportNames: UnsafeMutableRawBufferPointer
  private let exportMetadata: UnsafeMutableRawBufferPointer

  init(fixture: ClosureFixture, reservationBytes: UInt64) {
    self.fixture = fixture
    let inspected = fixture.inspect()
    var scratch = [LoaderWriteDestination](
      repeating: LoaderWriteDestination(start: 0, bytes: 0), count: 64)
    validated = fixture.bytes.withUnsafeBytes { file in
      guard let inspected else { return nil }
      return scratch.withUnsafeMutableBufferPointer { buffer in
        validateLinkImage(
          inspected, file: file, machine: ElfMachine.x64,
          reservationBytes: reservationBytes, writeScratch: buffer)
      }
    }
    let need = fixture.bytes.withUnsafeBytes { file in
      inspected.flatMap { imageExportRequirement($0, file: file) }
    }
    exportRecords = .allocate(capacity: need?.exports ?? 0)
    exportRecords.initialize(repeating: ImageExportRecord())
    exportNames = .allocate(byteCount: max(need?.nameBytes ?? 0, 1), alignment: 1)
    exportMetadata = .allocate(byteCount: max(need?.metadataBytes ?? 0, 1), alignment: 1)
    if let need, need.exports != 0 {
      let storage = ImageExportStorage(
        records: UnsafeMutableBufferPointer(start: exportRecords.baseAddress, count: need.exports),
        names: UnsafeMutableRawBufferPointer(
          start: exportNames.baseAddress, count: need.nameBytes),
        metadata: UnsafeMutableRawBufferPointer(
          start: exportMetadata.baseAddress, count: need.metadataBytes))
      exports = fixture.bytes.withUnsafeBytes { file in
        inspected.flatMap { parsed in
          ImageExportIndex(parsed, file: file, machine: ElfMachine.x64, storage: storage)
        }
      }
    } else {
      exports = nil
    }
  }

  deinit {
    exportRecords.deallocate()
    exportNames.deallocate()
    exportMetadata.deallocate()
  }
}

/// A dependency-chain closure in pinned storage: the empty-named root
/// imports the chain end's object, and every framework past the first
/// imports its predecessor's object, so dependency order is the chain in
/// order with the root last. One `cycle` is a complete resolution of the
/// closure against a module table followed by the exact install-rollback
/// withdrawal, so scale tests can measure resolution cost as the closure
/// grows without leaving anything bound.
private final class ChainClosureCycle {
  /// Images in the closure: the root plus the chain's frameworks.
  let count: Int
  let importTotal: Int
  private let pinnedImages: [(image: PinnedClosureImage, name: String)]
  private let pinnedNames: [UnsafeMutableRawBufferPointer]
  private let imageStorage: UnsafeMutableBufferPointer<LinkClosureImage>
  private let stepStorage: UnsafeMutableBufferPointer<LoaderImageLoadStep>
  private let startStorage: UnsafeMutableBufferPointer<UInt64>
  private let wordStorage: UnsafeMutableBufferPointer<UInt64>
  private let handleStorage: UnsafeMutableBufferPointer<ImageModuleHandle?>
  private let markStorage: UnsafeMutableBufferPointer<UInt32>

  private static func frameworkName(_ index: Int) -> String {
    "f" + (index < 10 ? "0\(index)" : "\(index)")
  }

  /// Whether every image of the chain validated. False only for a malformed
  /// fixture, which is a test bug rather than a resolution outcome.
  let valid: Bool

  init(frameworkCount: Int, reservationBytes: UInt64) {
    var images: [(image: PinnedClosureImage, name: String)] = [
      (PinnedClosureImage(
        fixture: ClosureFixture(
          imports: [
            (ClosureFixture.importSlot(0), Self.frameworkName(frameworkCount - 1), "object")
          ]),
        reservationBytes: reservationBytes), "")
    ]
    for index in 0..<frameworkCount {
      let imports: [(slot: UInt64, module: String, symbol: String)] = index == 0
        ? []
        : [(ClosureFixture.importSlot(0), Self.frameworkName(index - 1), "object")]
      images.append(
        (PinnedClosureImage(
          fixture: ClosureFixture(imports: imports, exports: ["object"]),
          reservationBytes: reservationBytes), Self.frameworkName(index)))
    }
    valid = images.allSatisfy { $0.image.validated != nil }
    pinnedImages = images
    let count = images.count
    self.count = count

    // Pinned module-name bytes for the whole closure: the table records them
    // by reference across every resolve/withdraw cycle.
    var names: [UnsafeMutableRawBufferPointer] = []
    for element in images {
      let copy = UnsafeMutableBufferPointer<UInt8>.allocate(
        capacity: max(element.name.utf8.count, 1))
      copy.initialize(repeating: 0)
      for (at, byte) in element.name.utf8.enumerated() { copy[at] = byte }
      names.append(UnsafeMutableRawBufferPointer(copy))
    }
    pinnedNames = names

    imageStorage = .allocate(capacity: count)
    imageStorage.initialize(
      repeating: LinkClosureImage(
        validated: images[0].image.validated!,
        name: UnsafeRawBufferPointer(start: nil, count: 0), exports: nil, base: 0))
    for index in 0..<count {
      let element = images[index]
      imageStorage[index] = LinkClosureImage(
        validated: element.image.validated!,
        name: UnsafeRawBufferPointer(
          start: names[index].baseAddress, count: element.name.utf8.count),
        exports: element.image.exports, base: 0x4000_0000 + UInt64(index) * 0x1_0000)
    }

    stepStorage = .allocate(capacity: count)
    stepStorage.initialize(repeating: LoaderImageLoadStep(image: 0, reuseExisting: false))
    for index in 0..<frameworkCount {
      stepStorage[index] = LoaderImageLoadStep(image: UInt32(index + 1), reuseExisting: false)
    }
    stepStorage[frameworkCount] = LoaderImageLoadStep(image: 0, reuseExisting: false)

    var importTotal = 0
    var startValues = [UInt64](repeating: 0, count: count + 1)
    for index in 0..<count {
      let imports = index == 1 ? 0 : 1
      importTotal += imports
      startValues[index + 1] = UInt64(importTotal)
    }
    self.importTotal = importTotal
    startStorage = .allocate(capacity: count + 1)
    startStorage.initialize(repeating: 0)
    for index in 0...count { startStorage[index] = startValues[index] }
    wordStorage = .allocate(capacity: max(importTotal, 1))
    wordStorage.initialize(repeating: 0)
    handleStorage = .allocate(capacity: count)
    handleStorage.initialize(repeating: nil)
    markStorage = .allocate(capacity: count)
    markStorage.initialize(repeating: 0)
  }

  deinit {
    for name in pinnedNames { name.deallocate() }
    imageStorage.deallocate()
    stepStorage.deallocate()
    startStorage.deallocate()
    wordStorage.deallocate()
    handleStorage.deallocate()
    markStorage.deallocate()
  }

  /// One complete resolution of the closure against `modules` followed by
  /// the exact install-rollback withdrawal. False when the resolution was
  /// not exact; a false return leaves the measurement meaningless.
  func cycle(
    moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>,
    modules: inout ImageModuleTable
  ) -> Bool {
    let result = resolveLinkClosure(
      images: UnsafeBufferPointer(imageStorage),
      order: UnsafeBufferPointer(stepStorage),
      addresses: LinkClosureImportAddresses(
        words: wordStorage, starts: UnsafeBufferPointer(startStorage)),
      handles: handleStorage, orderMarks: markStorage,
        moduleRecords: moduleRecords, modules: &modules)
    guard result == .resolved else { return false }
    withdrawLinkClosureBindings(
      handles: handleStorage, order: UnsafeBufferPointer(stepStorage),
        moduleRecords: moduleRecords, modules: &modules)
    return true
  }

  /// The module capacity a table needs to take the whole closure.
  var tableCapacity: Int { count + 2 }
}

final class LinkClosureResolutionTests: XCTestCase {
  private let reservationBytes: UInt64 = 0x10000 + 16384

  private final class Modules {
    let records: UnsafeMutableBufferPointer<ImageModuleRecord>
    var table: ImageModuleTable

    init(capacity: Int) {
      records = .allocate(capacity: capacity)
      records.initialize(repeating: ImageModuleRecord())
      table = ImageModuleTable(records: records)
    }

    deinit { records.deallocate() }

    func state(_ name: String) -> ImageModuleState {
      Array(name.utf8).withUnsafeBytes { table.state(of: $0) }
    }
  }

  /// Resolve a closure through a module table, in index order. Returns the
  /// resolution and the per-image import address lists.
  private func resolve(
    images: [(image: PinnedClosureImage, name: String, base: UInt64, reuse: Bool)],
    modules: Modules,
    steps explicitSteps: [LoaderImageLoadStep]? = nil,
    markCount: Int? = nil,
    firstStart: UInt64 = 0,
    overlapStartsWithWords: Bool = false,
    overlapModuleRecordsWithWords: Bool = false,
    foreignModuleRecords: Bool = false,
    startsOverride: [UInt64]? = nil
  ) -> (LinkClosureResolution, [[UInt64]]) {
    let detailed = resolveDetailed(
      images: images, modules: modules, steps: explicitSteps, markCount: markCount,
      firstStart: firstStart, overlapStartsWithWords: overlapStartsWithWords,
      overlapModuleRecordsWithWords: overlapModuleRecordsWithWords,
      foreignModuleRecords: foreignModuleRecords,
      startsOverride: startsOverride)
    return (detailed.result, detailed.lists)
  }

  /// `resolve`, also exposing the bindings and order install rollback would
  /// receive. The addresses themselves remain valid only inside the helper,
  /// but handles and steps are ownership state and are safe to inspect after it.
  private func resolveDetailed(
    images: [(image: PinnedClosureImage, name: String, base: UInt64, reuse: Bool)],
    modules: Modules,
    steps explicitSteps: [LoaderImageLoadStep]? = nil,
    markCount: Int? = nil,
    firstStart: UInt64 = 0,
    overlapStartsWithWords: Bool = false,
    overlapModuleRecordsWithWords: Bool = false,
    foreignModuleRecords: Bool = false,
    recordWitness: UnsafeMutableBufferPointer<ImageModuleRecord>? = nil,
    startsOverride: [UInt64]? = nil
  ) -> (
    result: LinkClosureResolution, lists: [[UInt64]], handles: [ImageModuleHandle?],
    steps: [LoaderImageLoadStep]
  ) {
    // Pinned name bytes, one copy per image.
    let pinnedNames = images.map { element -> UnsafeMutableRawBufferPointer in
      let copy = UnsafeMutableBufferPointer<UInt8>.allocate(
        capacity: max(element.name.utf8.count, 1))
      copy.initialize(repeating: 0)
      for (at, byte) in element.name.utf8.enumerated() { copy[at] = byte }
      return UnsafeMutableRawBufferPointer(copy)
    }
    // The module table records the name bytes by reference: they stay
    // allocated for the rest of the test process, as a process's pinned
    // module names would in the kernel.
    let elements = zip(images, pinnedNames).map { element, name in
      LinkClosureImage(
        validated: element.image.validated!,
        name: UnsafeRawBufferPointer(start: name.baseAddress, count: element.name.utf8.count),
        exports: element.image.exports, base: element.base)
    }
    // These fixtures have no framework-to-framework edges: every nonempty
    // framework precedes the empty-named root in dependency order, while the
    // image array itself remains the planner's strictly name-ordered input.
    let steps = explicitSteps ?? images.indices.sorted { left, right in
      let leftRoot = images[left].name.isEmpty
      let rightRoot = images[right].name.isEmpty
      if leftRoot != rightRoot { return !leftRoot && rightRoot }
      return left < right
    }.map { index in
      LoaderImageLoadStep(image: UInt32(index), reuseExisting: images[index].reuse)
    }
    let counts = elements.map { element -> Int in
      guard var cursor = LoaderImportCursor(
        element.validated.directory, section: element.validated.section)
      else { return 0 }
      var count = 0
      while cursor.next() != nil { count += 1 }
      return count
    }
    var starts = [UInt64](repeating: 0, count: elements.count + 1)
    var total = 0
    for index in counts.indices {
      total += counts[index]
      starts[index + 1] = UInt64(total)
    }
    if let startsOverride {
      starts = startsOverride
    } else {
      starts[0] = firstStart
    }
    let wordCapacity = max(total, overlapStartsWithWords ? elements.count + 1 : 1)
    let wordAllocation = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCapacity)
    wordAllocation.initialize(repeating: 0)
    defer { wordAllocation.deallocate() }
    let words = UnsafeMutableBufferPointer(start: wordAllocation.baseAddress, count: total)
    var handleStorage = [ImageModuleHandle?](repeating: nil, count: elements.count)
    var marks = [UInt32](repeating: 0, count: markCount ?? elements.count)
    var result: LinkClosureResolution = .invalid
    let foreignRecords: UnsafeMutableBufferPointer<ImageModuleRecord>?
    if foreignModuleRecords {
      let made = UnsafeMutableBufferPointer<ImageModuleRecord>.allocate(capacity: modules.records.count)
      made.initialize(repeating: ImageModuleRecord())
      foreignRecords = made
    } else {
      foreignRecords = nil
    }
    defer {
      if let foreignRecords {
        foreignRecords.deinitialize()
        foreignRecords.deallocate()
      }
    }
    func invokeResolution(starts startBuffer: UnsafeBufferPointer<UInt64>) {
      elements.withUnsafeBufferPointer { imageBuffer in
        steps.withUnsafeBufferPointer { stepBuffer in
          handleStorage.withUnsafeMutableBufferPointer { handles in
            marks.withUnsafeMutableBufferPointer { orderMarks in
              let recordEvidence: UnsafeMutableBufferPointer<ImageModuleRecord>
              if overlapModuleRecordsWithWords, let base = wordAllocation.baseAddress {
                recordEvidence = UnsafeMutableBufferPointer(
                  start: UnsafeMutableRawPointer(base).assumingMemoryBound(
                    to: ImageModuleRecord.self), count: 1)
              } else if let recordWitness {
                recordEvidence = recordWitness
              } else if let foreignRecords {
                recordEvidence = foreignRecords
              } else {
                recordEvidence = modules.records
              }
              result = resolveLinkClosure(
                images: imageBuffer, order: stepBuffer,
                addresses: LinkClosureImportAddresses(words: words, starts: startBuffer),
                handles: handles, orderMarks: orderMarks, moduleRecords: recordEvidence,
                modules: &modules.table)
            }
          }
        }
      }
    }
    if overlapStartsWithWords {
      for index in 0..<starts.count { wordAllocation[index] = starts[index] }
      invokeResolution(
        starts: UnsafeBufferPointer(
          start: wordAllocation.baseAddress, count: starts.count))
    } else {
      starts.withUnsafeBufferPointer { invokeResolution(starts: $0) }
    }
    let lists = images.indices.map { index in
      let lower = Int(starts[index])
      let upper = Int(starts[index + 1])
      return Array(
        UnsafeBufferPointer(
          start: wordAllocation.baseAddress?.advanced(by: lower), count: upper - lower))
    }
    return (result, lists, handleStorage, steps)
  }


  func testClosureResolvesImportsAgainstClosureFramework() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    XCTAssertNotNil(framework.validated, "framework fixture does not validate")
    XCTAssertNotNil(root.validated, "root fixture does not validate")
    XCTAssertNotNil(framework.exports, "framework fixture has no export index")
    guard framework.validated != nil, root.validated != nil, framework.exports != nil
    else { return }
    let modules = Modules(capacity: 4)
    // The image array is the planner's name-ordered input: the empty root
    // first, then "framework". Dependency order still binds the framework
    // first through the steps the helper builds.
    let (result, lists) = resolve(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, false),
      ], modules: modules)
    XCTAssertEqual(result, .resolved)
    guard let object = frameworkFixture.objects["object"] else {
      XCTFail("fixture has no object")
      return
    }
    // The root's one import is the object at the framework's load bias.
    XCTAssertEqual(lists[0], [0x4000_0000 + object])
    if case .loaded(let base) = modules.state("framework") {
      XCTAssertEqual(base, 0x4000_0000)
    } else {
      XCTFail("the framework is not bound after resolution")
    }
  }

  func testMissingSymbolRefusesAndLeavesNothingBound() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "absent")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, false),
      ], modules: modules)
    guard case .linkFailure(let image, let failure) = result else {
      XCTFail("a missing symbol resolved")
      return
    }
    XCTAssertEqual(image, 0)
    XCTAssertEqual(failure.cause, .symbolMissing)
    if case .absent = modules.state("framework") {} else {
      XCTFail("the framework stayed bound after the refusal")
    }
  }

  func testModuleAbsentFromClosureAndProcessRefuses() {
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard root.validated != nil else {
      XCTFail("fixture does not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [(root, "", 0x8000_0000, false)], modules: modules)
    guard case .linkFailure(_, let failure) = result else {
      XCTFail("an import of an absent module resolved")
      return
    }
    XCTAssertEqual(failure.cause, .moduleMissing)
  }

  func testDuplicateModuleNamesAreRefused() {
    let firstFixture = ClosureFixture(imports: [], exports: ["object"])
    let secondFixture = ClosureFixture(imports: [], exports: ["object"])
    let first = PinnedClosureImage(fixture: firstFixture, reservationBytes: reservationBytes)
    let second = PinnedClosureImage(fixture: secondFixture, reservationBytes: reservationBytes)
    guard first.validated != nil, second.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [
        (first, "framework", 0x4000_0000, false),
        (second, "framework", 0x5000_0000, false),
      ], modules: modules)
    guard case .duplicateModule(let image) = result else {
      XCTFail("two modules of one name resolved")
      return
    }
    XCTAssertEqual(image, 1)
    if case .absent = modules.state("framework") {} else {
      XCTFail("a module stayed bound after the refusal")
    }
  }

  func testImagesOutsideModuleNameOrderAreInvalid() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [
        (framework, "framework", 0x4000_0000, false),
        (root, "", 0x8000_0000, false),
      ], modules: modules)
    XCTAssertEqual(result, .invalid)
    if case .absent = modules.state("framework") {} else {
      XCTFail("a module was bound for an unordered closure")
    }
  }

  func testADuplicatedRootStepCannotOmitAFramework() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let duplicatedRoot = LoaderImageLoadStep(image: 0, reuseExisting: false)
    let (result, _) = resolve(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, false),
      ], modules: modules, steps: [duplicatedRoot, duplicatedRoot])
    XCTAssertEqual(result, .invalid)
    if case .absent = modules.state("framework") {} else {
      XCTFail("a module was bound for an order that is not a permutation")
    }
  }

  func testADuplicatedReusedStepCannotOmitTheRoot() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (firstResult, _) = resolve(
      images: [(framework, "framework", 0x4000_0000, false)], modules: modules)
    XCTAssertEqual(firstResult, .resolved)
    let reusedFramework = LoaderImageLoadStep(image: 1, reuseExisting: true)
    let (result, _) = resolve(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, true),
      ], modules: modules, steps: [reusedFramework, reusedFramework])
    XCTAssertEqual(result, .invalid)
  }

  func testOrderProofScratchMustBeParallelToTheClosure() {
    let rootFixture = ClosureFixture(imports: [])
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard root.validated != nil else {
      XCTFail("fixture does not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [(root, "", 0x8000_0000, false)], modules: modules, markCount: 0)
    XCTAssertEqual(result, .invalid)
  }


  func testSuccessfulResolutionReturnsHandlesByImageIndexForInstallRollback() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let resolved = resolveDetailed(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, false),
      ], modules: modules)
    XCTAssertEqual(resolved.result, .resolved)
    XCTAssertNil(resolved.handles[0])
    XCTAssertNotNil(resolved.handles[1])

    var handles = resolved.handles
    handles.withUnsafeMutableBufferPointer { handleBuffer in
      resolved.steps.withUnsafeBufferPointer { order in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: order, moduleRecords: modules.records, modules: &modules.table)
      }
    }
    XCTAssertTrue(handles.allSatisfy { $0 == nil })
    if case .absent = modules.state("framework") {} else {
      XCTFail("install rollback left the framework bound")
    }
  }

  func testInstallRollbackSweepWithdrawsEveryHandleExactlyOnceForAMalformedOrder() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let resolved = resolveDetailed(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, false),
      ], modules: modules)
    XCTAssertEqual(resolved.result, .resolved)

    // A corrupted rollback order names the root twice and never the framework.
    // The ordered pass clears the duplicated slot at most once; the final sweep
    // still reaches the framework handle instead of leaving a half-bound closure.
    let malformed = [
      LoaderImageLoadStep(image: 0, reuseExisting: false),
      LoaderImageLoadStep(image: 0, reuseExisting: false),
    ]
    var handles = resolved.handles
    handles.withUnsafeMutableBufferPointer { handleBuffer in
      malformed.withUnsafeBufferPointer { order in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: order, moduleRecords: modules.records, modules: &modules.table)
      }
    }
    XCTAssertTrue(handles.allSatisfy { $0 == nil })
    if case .absent = modules.state("framework") {} else {
      XCTFail("a malformed rollback order left the framework bound")
    }

    // Repeating the withdrawal is a no-op: no handle is withdrawn twice.
    handles.withUnsafeMutableBufferPointer { handleBuffer in
      malformed.withUnsafeBufferPointer { order in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: order, moduleRecords: modules.records, modules: &modules.table)
      }
    }
    XCTAssertTrue(handles.allSatisfy { $0 == nil })
  }


  func testFlatImportAddressStartsMustBeZeroBased() {
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard root.validated != nil else {
      XCTFail("fixture does not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [(root, "", 0x8000_0000, false)], modules: modules, firstStart: 1)
    XCTAssertEqual(result, .invalid)
  }

  func testFlatImportAddressSlicesMustMatchImportRecordCounts() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, false),
      ], modules: modules, startsOverride: [0, 0, 1])
    XCTAssertEqual(result, .invalid)
  }

  func testFlatImportAddressWordsCannotOverlapTheirStartTable() {
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard root.validated != nil else {
      XCTFail("fixture does not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [(root, "", 0x8000_0000, false)], modules: modules,
      overlapStartsWithWords: true)
    XCTAssertEqual(result, .invalid)
  }


  func testModuleRecordStorageCannotOverlapResolutionOutput() {
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard root.validated != nil else {
      XCTFail("fixture does not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [(root, "", 0x8000_0000, false)], modules: modules,
      overlapModuleRecordsWithWords: true)
    XCTAssertEqual(result, .invalid)
    XCTAssertEqual(modules.table.count, 0)
  }

  func testForeignModuleRecordStorageIsInvalidBeforeResolution() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let (result, _) = resolve(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, false),
      ], modules: modules, foreignModuleRecords: true)
    XCTAssertEqual(result, .invalid)
    XCTAssertEqual(modules.table.count, 0)
    if case .absent = modules.state("framework") {} else {
      XCTFail("foreign backing evidence bound a module")
    }
  }

  func testAPrefixOfTheModuleBackingIsNotItsExactWitness() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    XCTAssertGreaterThan(modules.records.count, 1)
    let prefix = UnsafeMutableBufferPointer<ImageModuleRecord>(
      start: modules.records.baseAddress, count: modules.records.count - 1)

    let result = resolveDetailed(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, false),
      ], modules: modules, recordWitness: prefix)
    XCTAssertEqual(result.result, .invalid)
    XCTAssertEqual(modules.table.count, 0)
  }

  func testForeignModuleRecordStorageCannotDriveInstallRollback() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil else {
      XCTFail("fixture does not validate")
      return
    }
    let modules = Modules(capacity: 4)
    let resolved = resolveDetailed(
      images: [(framework, "framework", 0x4000_0000, false)], modules: modules)
    XCTAssertEqual(resolved.result, .resolved)
    let foreign = UnsafeMutableBufferPointer<ImageModuleRecord>.allocate(capacity: modules.records.count)
    foreign.initialize(repeating: ImageModuleRecord())
    defer {
      foreign.deinitialize()
      foreign.deallocate()
    }

    var handles = resolved.handles
    let prefix = UnsafeMutableBufferPointer<ImageModuleRecord>(
      start: modules.records.baseAddress, count: modules.records.count - 1)
    handles.withUnsafeMutableBufferPointer { handleBuffer in
      resolved.steps.withUnsafeBufferPointer { order in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: order, moduleRecords: prefix, modules: &modules.table)
      }
    }
    XCTAssertNotNil(handles[0])
    handles.withUnsafeMutableBufferPointer { handleBuffer in
      resolved.steps.withUnsafeBufferPointer { order in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: order, moduleRecords: foreign, modules: &modules.table)
      }
    }
    XCTAssertNotNil(handles[0])
    if case .loaded = modules.state("framework") {} else {
      XCTFail("foreign rollback evidence withdrew the live binding")
    }

    handles.withUnsafeMutableBufferPointer { handleBuffer in
      resolved.steps.withUnsafeBufferPointer { order in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: order, moduleRecords: modules.records,
          modules: &modules.table)
      }
    }
    XCTAssertNil(handles[0])
    if case .absent = modules.state("framework") {} else {
      XCTFail("the exact backing witness did not withdraw the binding")
    }
  }

  func testEmptyClosureIsInvalid() {
    let modules = Modules(capacity: 4)
    let (result, lists) = resolve(images: [], modules: modules, steps: [])
    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(lists.isEmpty)
  }

  func testAlreadyLoadedModuleIsNotBoundAgain() {
    let frameworkFixture = ClosureFixture(imports: [], exports: ["object"])
    let rootFixture = ClosureFixture(
      imports: [(ClosureFixture.importSlot(0), "framework", "object")])
    let framework = PinnedClosureImage(
      fixture: frameworkFixture, reservationBytes: reservationBytes)
    let root = PinnedClosureImage(fixture: rootFixture, reservationBytes: reservationBytes)
    guard framework.validated != nil, root.validated != nil, framework.exports != nil else {
      XCTFail("fixtures do not validate")
      return
    }
    let modules = Modules(capacity: 4)
    // Load the framework first, as a prior load of the process did.
    let (firstResult, _) = resolve(
      images: [(framework, "framework", 0x4000_0000, false)], modules: modules)
    XCTAssertEqual(firstResult, .resolved)
    // A later closure reuses it: the plan marks it alreadyLoaded and the
    // root resolves against the bound module without any new binding.
    let (result, lists) = resolve(
      images: [
        (root, "", 0x8000_0000, false),
        (framework, "framework", 0x4000_0000, true),
      ], modules: modules)
    XCTAssertEqual(result, .resolved)
    guard let object = frameworkFixture.objects["object"] else {
      XCTFail("fixture has no object")
      return
    }
    XCTAssertEqual(lists[0], [0x4000_0000 + object])
  }

  func testResolutionAndRollbackCostDoesNotGrowWithRepeatedCycles() {
    // A dependency chain of frameworks, each importing the object of the one
    // before it, the root importing the chain's end. Repeated resolution of
    // the whole closure against one module table, rolled back completely
    // after every round, must keep resolving exactly and must not cost more
    // in later rounds: a binding left behind would surface as a duplicate,
    // and degraded table or resolution state would surface as growth.
    let frameworkCount = 16
    func frameworkName(_ index: Int) -> String {
      "f" + (index < 10 ? "0\(index)" : "\(index)")
    }
    var pinnedImages: [(image: PinnedClosureImage, name: String)] = []
    pinnedImages.append(
      (PinnedClosureImage(
        fixture: ClosureFixture(
          imports: [
            (ClosureFixture.importSlot(0), frameworkName(frameworkCount - 1), "object")
          ]),
        reservationBytes: reservationBytes), ""))
    for index in 0..<frameworkCount {
      let imports: [(slot: UInt64, module: String, symbol: String)] = index == 0
        ? []
        : [(ClosureFixture.importSlot(0), frameworkName(index - 1), "object")]
      pinnedImages.append(
        (PinnedClosureImage(
          fixture: ClosureFixture(imports: imports, exports: ["object"]),
          reservationBytes: reservationBytes), frameworkName(index)))
    }
    for element in pinnedImages {
      guard element.image.validated != nil else {
        XCTFail("fixtures do not validate")
        return
      }
    }
    // Pinned module-name bytes for the whole test: the table records them by
    // reference across every resolve/withdraw cycle.
    let pinnedNames = pinnedImages.map { element -> UnsafeMutableRawBufferPointer in
      let copy = UnsafeMutableBufferPointer<UInt8>.allocate(
        capacity: max(element.name.utf8.count, 1))
      copy.initialize(repeating: 0)
      for (at, byte) in element.name.utf8.enumerated() { copy[at] = byte }
      return UnsafeMutableRawBufferPointer(copy)
    }
    defer { for name in pinnedNames { name.deallocate() } }
    let count = pinnedImages.count
    let placeholder = LinkClosureImage(
      validated: pinnedImages[0].image.validated!,
      name: UnsafeRawBufferPointer(start: nil, count: 0), exports: nil, base: 0)
    let imageStorage = UnsafeMutableBufferPointer<LinkClosureImage>.allocate(capacity: count)
    imageStorage.initialize(repeating: placeholder)
    defer { imageStorage.deallocate() }
    for index in 0..<count {
      let element = pinnedImages[index]
      imageStorage[index] = LinkClosureImage(
        validated: element.image.validated!,
        name: UnsafeRawBufferPointer(
          start: pinnedNames[index].baseAddress, count: element.name.utf8.count),
        exports: element.image.exports, base: 0x4000_0000 + UInt64(index) * 0x1_0000)
    }
    // Dependency order: the chain in order, the root last. Image zero is the
    // empty-named root; framework `index` sits at image index `index + 1`.
    var stepValues = (0..<frameworkCount).map {
      LoaderImageLoadStep(image: UInt32($0 + 1), reuseExisting: false)
    }
    stepValues.append(LoaderImageLoadStep(image: 0, reuseExisting: false))
    let stepStorage = UnsafeMutableBufferPointer<LoaderImageLoadStep>.allocate(capacity: count)
    stepStorage.initialize(repeating: LoaderImageLoadStep(image: 0, reuseExisting: false))
    defer { stepStorage.deallocate() }
    for index in 0..<count { stepStorage[index] = stepValues[index] }

    // Flat import-address storage: every image of the chain and the root
    // import exactly one object except the chain's first framework.
    var importTotal = 0
    var startValues = [UInt64](repeating: 0, count: count + 1)
    for index in 0..<count {
      let imports = index == 1 ? 0 : 1
      importTotal += imports
      startValues[index + 1] = UInt64(importTotal)
    }
    let startStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count + 1)
    startStorage.initialize(repeating: 0)
    defer { startStorage.deallocate() }
    for index in 0...count { startStorage[index] = startValues[index] }
    let wordStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: max(importTotal, 1))
    wordStorage.initialize(repeating: 0)
    defer { wordStorage.deallocate() }
    let handleStorage = UnsafeMutableBufferPointer<ImageModuleHandle?>.allocate(capacity: count)
    handleStorage.initialize(repeating: nil)
    defer { handleStorage.deallocate() }
    let markStorage = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: count)
    markStorage.initialize(repeating: 0)
    defer { markStorage.deallocate() }

    let moduleRecords = UnsafeMutableBufferPointer<ImageModuleRecord>.allocate(
      capacity: count + 2)
    moduleRecords.initialize(repeating: ImageModuleRecord())
    defer { moduleRecords.deallocate() }
    var table = ImageModuleTable(records: moduleRecords)

    func cycle() -> Bool {
      let result = resolveLinkClosure(
        images: UnsafeBufferPointer(imageStorage),
        order: UnsafeBufferPointer(stepStorage),
        addresses: LinkClosureImportAddresses(
          words: wordStorage, starts: UnsafeBufferPointer(startStorage)),
        handles: handleStorage, orderMarks: markStorage,
          moduleRecords: moduleRecords, modules: &table)
      guard result == .resolved else { return false }
      withdrawLinkClosureBindings(
        handles: handleStorage, order: UnsafeBufferPointer(stepStorage),
        moduleRecords: moduleRecords, modules: &table)
      return true
    }
    // The first cycle's binding is exact before any repetition: the root's
    // one import word is the chain end's object at that framework's base,
    // and rollback leaves no module behind.
    guard cycle() else {
      XCTFail("a dependency-chained closure did not resolve")
      return
    }
    XCTAssertEqual(table.count, 0)
    let lastBase = 0x4000_0000 + UInt64(frameworkCount) * 0x1_0000
    guard let object = pinnedImages[frameworkCount].image.fixture.objects["object"] else {
      XCTFail("chain end fixture has no object")
      return
    }
    let check = resolveLinkClosure(
      images: UnsafeBufferPointer(imageStorage),
      order: UnsafeBufferPointer(stepStorage),
      addresses: LinkClosureImportAddresses(
        words: wordStorage, starts: UnsafeBufferPointer(startStorage)),
      handles: handleStorage, orderMarks: markStorage,
          moduleRecords: moduleRecords, modules: &table)
    XCTAssertEqual(check, .resolved)
    XCTAssertEqual(wordStorage[0], lastBase + object)
    withdrawLinkClosureBindings(
      handles: handleStorage, order: UnsafeBufferPointer(stepStorage),
        moduleRecords: moduleRecords, modules: &table)
    XCTAssertEqual(table.count, 0)
    func round(_ repetitions: Int) -> Duration {
      ContinuousClock().measure {
        for _ in 0..<repetitions {
          guard cycle() else {
            XCTFail("a repeated resolution cycle did not resolve exactly")
            return
          }
        }
      }
    }
    let early = round(30)
    for _ in 0..<8 { _ = round(30) }
    let late = round(30)
    XCTAssertEqual(table.count, 0)
    XCTAssertLessThan(late, early * 4 + .milliseconds(50))
  }

  func testResolutionCostPerImageDoesNotGrowWithClosureSize() {
    // Section 7.2 step 3 binds each image's imports in one pass against the
    // modules bound before it: the closure never costs the product of images
    // and imports. The same dependency chain at two sizes must therefore cost
    // the same per image; a resolution that rescans the closure per image or
    // per import would multiply the per-image cost by the closure's size and
    // break the bound. Exactness is checked on every cycle — a cycle that
    // fails to resolve, or a withdrawal that leaves a module behind, is a
    // failure of the evidence, not a slow measurement.
    func measurement(frameworkCount: Int, repetitions: Int) -> (perImageNanos: Double, exact: Bool)? {
      let assembly = ChainClosureCycle(
        frameworkCount: frameworkCount, reservationBytes: reservationBytes)
      guard assembly.valid else {
        XCTFail("chain closure fixtures do not validate")
        return nil
      }
      let moduleRecords = UnsafeMutableBufferPointer<ImageModuleRecord>.allocate(
        capacity: assembly.tableCapacity)
      moduleRecords.initialize(repeating: ImageModuleRecord())
      defer { moduleRecords.deallocate() }
      var table = ImageModuleTable(records: moduleRecords)
      // Warm up before measuring so first-touch costs do not count.
      for _ in 0..<2 {
        guard assembly.cycle(moduleRecords: moduleRecords, modules: &table) else {
          XCTFail("a chain closure resolution cycle did not resolve exactly")
          return nil
        }
      }
      var exact = true
      let elapsed = ContinuousClock().measure {
        for _ in 0..<repetitions {
          guard assembly.cycle(moduleRecords: moduleRecords, modules: &table) else {
            XCTFail("a chain closure resolution cycle did not resolve exactly")
            exact = false
            return
          }
        }
      }
      guard table.count == 0 else {
        XCTFail("withdrawal left modules bound in the table")
        return nil
      }
      let nanos = Double(elapsed.components.seconds) * 1_000_000_000
        + Double(elapsed.components.attoseconds) / 1_000_000_000
      return (nanos / Double(repetitions * assembly.count), exact)
    }
    guard let small = measurement(frameworkCount: 16, repetitions: 24),
      let large = measurement(frameworkCount: 64, repetitions: 8),
      small.exact, large.exact
    else { return }
    XCTAssertLessThan(large.perImageNanos, small.perImageNanos * 4 + 2_000)
  }
}
