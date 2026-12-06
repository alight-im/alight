import XCTest
@testable import TarwinLoaderMemory
@testable import TarwinLoader
import TarwinLoaderLinking
import TarwinMM
import TarwinSecurity
import TarwinSecurityKernel

// Batch closure installation rollback (Tarwin.md section 7.2 step 3): a
// closure is placed first, resolved atomically against the process's module
// table and installed in dependency order, and a failure at any phase leaves
// nothing of the batch — no placement, no binding, no open image. These
// tests drive the batch through the plain x64 binder and the memory manager's
// real object space. The failure tests inject a binder refusal after the first
// image has been staged, so rollback owns live memory as well as placements,
// bindings and closes.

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

/// An x64 framework image of the Tessera profile, signed well enough for a
/// page index and an executable segment: `.tirload` in the RO segment, an RW
/// segment for import slots, a dynamic symbol table exporting data objects
/// of `.rodata`, and the hybrid-envelope note the signing identifier reads.
struct ClosureImageFixture {
  static let base: UInt64 = 0x10000
  static let textAt = 512
  static let textBytes = 16
  static let roAt = 4096
  static let rwAt = 8192
  static let rwBytes = 4096
  static let importAt = rwAt + 128
  static let relroBytes = rwBytes
  static let notesAt = 12288

  let bytes: [UInt8]
  var objects: [String: UInt64] = [:]

  static func rwSlot(_ index: UInt64) -> UInt64 {
    base + UInt64(rwAt) + index * 8
  }

  /// The virtual address of data-import slot `index` in `.tirimport`.
  static func importSlot(_ index: UInt64) -> UInt64 {
    base + UInt64(importAt) + 16 + index * 8
  }

  init(
    imports: [(slot: UInt64, module: String, symbol: String)], exports: [String],
    tls: Bool = false
  ) throws {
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
    put(tls ? 6 : 5, 56, 2)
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
    // Empty but present exception tables: the x64 profile requires a trap
    // table and unwind index even when neither has an entry.
    let trapAt = Self.roAt + records.count
    let unwindHeaderAt = trapAt + 4
    let unwindFrameAt = unwindHeaderAt + 12
    let objectsAt = (unwindFrameAt + 4 + 7) & ~7
    let objectBytes = 8 * max(exports.count, 1)
    let roBytes = objectsAt - Self.roAt + objectBytes
    program(0, 1, 5, 0, Self.textAt + Self.textBytes)
    program(1, 1, 4, Self.roAt, roBytes)
    program(2, 1, 6, Self.rwAt, Self.rwBytes)
    program(3, 0x6474_e552, 4, Self.rwAt, Self.relroBytes)
    // `.tirimport` is the A.2 header followed by its zeroed data-import slots.
    put(0, Self.importAt, 4)
    put(UInt64(imports.count), Self.importAt + 4, 4)
    put(0, Self.importAt + 8, 4)
    put(0, Self.importAt + 12, 4)
    for (index, byte) in records.enumerated() { file[Self.roAt + index] = byte }
    put(0, trapAt, 4)
    file[unwindHeaderAt] = 1
    file[unwindHeaderAt + 1] = 0
    file[unwindHeaderAt + 2] = 0xff
    file[unwindHeaderAt + 3] = 0xff
    put(Self.base + UInt64(unwindFrameAt), unwindHeaderAt + 4, 8)
    put(0, unwindFrameAt, 4)

    var buildIDAt = 0
    func note(_ type: UInt64, _ desc: [UInt8], patch: ((Int) -> Void)? = nil) {
      file += le(8, 4) + le(UInt64(desc.count), 4) + le(type, 4) + Array("Tessera\0".utf8)
      let at = file.count
      file += desc + [UInt8](repeating: 0, count: (4 - desc.count % 4) % 4)
      patch?(at)
    }
    note(1, [UInt8](repeating: 0, count: 32)) { buildIDAt = $0 }
    // The hybrid envelope the signing identifier and the page index parse:
    // magic, chain byte count, chain JSON, then the two signature blobs.
    let chain = Array(#"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#.utf8)
    var signature = [UInt8](repeating: 0, count: 8 + chain.count + 64 + 3309)
    signature[0] = 0x54
    signature[1] = 0x53
    signature[2] = 0x47
    signature[3] = 0x31
    for i in 0..<4 { signature[4 + i] = UInt8(truncatingIfNeeded: chain.count >> (8 * i)) }
    signature[8..<8 + chain.count] = chain[...]
    note(2, signature)
    note(3, Array("[]".utf8))
    note(4, [26, 11, 1, 26, 11, 1, 26, 11, 1])
    func field(_ name: String) -> [UInt8] { [UInt8(name.utf8.count), 0] + Array(name.utf8) }
    let features = "sse3 ssse3 sse4_1 sse4_2 avx avx2".split(separator: " ").map(String.init)
      .sorted()
    note(5, field("x64.avx2") + [UInt8(features.count), 0] + features.flatMap(field) + [1, 1])
    note(7, [1, 1])
    program(4, 4, 4, Self.notesAt, file.count - Self.notesAt)
    if tls {
      // A small template inside the writable data segment: sixteen bytes of
      // file initializer followed by eight bytes of BSS. Its PT_TLS header
      // uses the exact same displacement in file and image memory.
      let header = 64 + 5 * 56
      put(7, header, 4)
      put(4, header + 4, 4)
      put(UInt64(Self.rwAt + 32), header + 8, 8)
      put(Self.base + UInt64(Self.rwAt + 32), header + 16, 8)
      put(16, header + 32, 8)
      put(24, header + 40, 8)
      put(8, header + 48, 8)
      for index in 0..<16 { file[Self.rwAt + 32 + index] = UInt8(0x40 + index) }
    }

    var symbols = [UInt8](repeating: 0, count: 24)
    var strings: [UInt8] = [0]
    for (index, export) in exports.enumerated() {
      let name = strings.count
      strings += Array(export.utf8) + [0]
      let value = Self.base + UInt64(objectsAt + 8 * index)
      objects[export] = value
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
      ".shstrtab", ".dynsym", ".dynstr", ".text", ".rodata", ".eh_frame_hdr", ".eh_frame",
      ".tirtrap", ".tirimport", ".data", ".tirload",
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
    let sectionCount = 12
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
    writeSection(4, ".text", 1, 6, Self.base + UInt64(Self.textAt), Self.textAt, Self.textBytes)
    writeSection(5, ".rodata", 1, 2, Self.base + UInt64(objectsAt), objectsAt, objectBytes)
    writeSection(6, ".eh_frame_hdr", 1, 2, Self.base + UInt64(unwindHeaderAt), unwindHeaderAt, 12)
    writeSection(7, ".eh_frame", 1, 2, Self.base + UInt64(unwindFrameAt), unwindFrameAt, 4)
    writeSection(8, ".tirtrap", 1, 2, Self.base + UInt64(trapAt), trapAt, 4)
    writeSection(
      9, ".tirimport", 1, 3, Self.base + UInt64(Self.importAt), Self.importAt,
      16 + imports.count * 8)
    writeSection(10, ".data", 1, 3, Self.base + UInt64(Self.rwAt), Self.rwAt, 128)
    writeSection(11, ".tirload", 1, 2, Self.base + UInt64(Self.roAt), Self.roAt, records.count)

    // The build identifier is the signing identifier of the image with a
    // zero identifier: hash once with zeros, then patch the note.
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    let root: BlakeCv? = file.withUnsafeBytes { bytes in
      guard
        let image = inspectELF(
          bytes, target: ElfMachine.x64, addressLimit: 1 << 32,
          finalized: false, requiresEntry: false, requiresLoaderRecords: true)
      else { return nil }
      var scratch = [BlakeCv](repeating: zero, count: 128)
      return scratch.withUnsafeMutableBufferPointer {
        nativeSigningID(bytes, image: image, scratch: $0)
      }
    }
    guard let root else { throw CancellationError() }
    let words = [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
    for word in 0..<8 {
      for byte in 0..<4 {
        file[buildIDAt + word * 4 + byte] = UInt8(truncatingIfNeeded: words[word] >> (byte * 8))
      }
    }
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

/// One framework image with everything a load pins, in memory the test owns.
final class ClosureImage {
  let name: String
  let fixtureBytes: [UInt8]
  let exportedObjects: [String: UInt64]
  let fileCopy: UnsafeMutableRawBufferPointer
  let nameCopy: UnsafeMutableRawBufferPointer
  let validated: LinkValidatedImage
  let exports: ImageExportIndex
  let code: NativeExecutableSegment
  let pageNodes: UnsafeBufferPointer<BlakeCv>
  let admission: LoaderExecutionAdmission
  private var releases: [() -> Void] = []

  init?(fixture: ClosureImageFixture, name: String, reservationBytes: UInt64) {
    self.name = name
    fixtureBytes = fixture.bytes
    exportedObjects = fixture.objects
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    let fileCopy = UnsafeMutableRawBufferPointer.allocate(
      byteCount: fixture.bytes.count, alignment: 16)
    fileCopy.initializeMemory(as: UInt8.self, repeating: 0)
    fileCopy.copyBytes(from: fixture.bytes)
    self.fileCopy = fileCopy
    let nameBytes = Array(name.utf8)
    let nameCopy = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(nameBytes.count, 1), alignment: 1)
    nameCopy.initializeMemory(as: UInt8.self, repeating: 0)
    nameCopy.copyBytes(from: nameBytes)
    self.nameCopy = nameCopy
    releases.append {
      fileCopy.deallocate()
      nameCopy.deallocate()
    }

    let file = UnsafeRawBufferPointer(fileCopy)
    guard let inspected = fixture.bytes.withUnsafeBytes({ _ in
      inspectELF(
        file, target: ElfMachine.x64, addressLimit: 1 << 32, finalized: false,
        requiresEntry: false, requiresLoaderRecords: true)
    }) else { return nil }

    var writeScratch = [LoaderWriteDestination](
      repeating: LoaderWriteDestination(start: 0, bytes: 0), count: 64)
    guard
      let validated = writeScratch.withUnsafeMutableBufferPointer({
        validateLinkImage(
          inspected, file: file, machine: ElfMachine.x64,
          reservationBytes: reservationBytes, writeScratch: $0)
      })
    else { return nil }
    self.validated = validated

    guard let need = imageExportRequirement(inspected, file: file), need.exports != 0
    else { return nil }
    let exportRecords = UnsafeMutableBufferPointer<ImageExportRecord>.allocate(
      capacity: need.exports)
    exportRecords.initialize(repeating: ImageExportRecord())
    let exportNames = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(need.nameBytes, 1), alignment: 1)
    let exportMetadata = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(need.metadataBytes, 1), alignment: 1)
    releases.append {
      exportRecords.deallocate()
      exportNames.deallocate()
      exportMetadata.deallocate()
    }
    let storage = ImageExportStorage(
      records: UnsafeMutableBufferPointer(start: exportRecords.baseAddress, count: need.exports),
      names: UnsafeMutableRawBufferPointer(start: exportNames.baseAddress, count: need.nameBytes),
      metadata: UnsafeMutableRawBufferPointer(
        start: exportMetadata.baseAddress, count: need.metadataBytes))
    guard let exports = ImageExportIndex(inspected, file: file, machine: ElfMachine.x64, storage: storage)
    else { return nil }
    self.exports = exports

    guard let pageCapacity = NativePageIndex.capacity(fileBytes: file.count)
    else { return nil }
    let nodes = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: pageCapacity)
    nodes.initialize(repeating: zero)
    releases.append { nodes.deallocate() }
    guard
      let index = NativePageIndex(file: file, image: inspected, storage: nodes),
      let code = NativeExecutableSegment(
        file: file, image: inspected, programHeader: 64, index: index)
    else { return nil }
    self.code = code
    pageNodes = UnsafeBufferPointer(nodes)
    admission = .admitted(inspected, KernelEntitlements(mask: 0))
  }

  deinit { for release in releases.reversed() { release() } }
}

private struct ClosureMachine: ImageDataMachine {
  var storage: [UInt8] = []
  var objects: UnsafePointer<MemoryObjectSpace>?

  mutating func readImagePage(
    fileOffset: UInt64, into frame: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    guard fileOffset <= UInt64(Int.max), frame.count <= storage.count else { return false }
    let at = Int(fileOffset)
    guard at <= storage.count - frame.count else { return false }
    _ = frame.update(fromContentsOf: storage[at..<(at + frame.count)])
    return true
  }

  mutating func revokeTranslations(
    space: UnsafePointer<UserAddressSpace>, base: UInt64, size: UInt64)
  {}
  mutating func destroyCodeObject(_ object: MemoryObjectHandle) {
    if let objects { _ = objects.pointee.destroy(object) }
  }
  mutating func destroyDataObject(_ object: MemoryObjectHandle) {
    if let objects { _ = objects.pointee.destroy(object) }
  }
}

private struct NullFeatureProvider: CPUFeatureByteProvider {
  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? { 1 }
}

/// The batch provider: vends prebuilt resources by module name, reserves real
/// placements in the test address space, fails placement after a set count and
/// makes the production plain x64 binder. Every call is logged in order.
private final class ClosureProvider: ProcessImageProvider {
  typealias Machine = ClosureMachine
  typealias Binder = PlainImageBinder<NullFeatureProvider>

  enum Event: Equatable {
    case place(UInt64)
    case unplace(UInt64)
    case giveBack(UInt64)
    case releaseHold(Int)
  }

  var images: [String: (LoaderExecutionAdmission, ProcessImageResources<ClosureMachine>)] = [:]
  var events: [Event] = []
  var nextBase: UInt64 = 1 << 43
  var placementsLeft = Int.max
  var serial = 0
  var scratchBuffers: [UnsafeMutableRawBufferPointer] = []
  var noBinderToken: UInt64?
  var lateTLSCalls = 0
  var lateTLSFailuresLeft = 0
  var space: UnsafePointer<UserAddressSpace>?
  var firstCodeState: UnsafeMutablePointer<ImageCodeState>?

  private func scratch(_ bytes: Int) -> UnsafeMutableRawBufferPointer {
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: max(bytes, 1), alignment: 16)
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
    scratchBuffers.append(buffer)
    return buffer
  }

  deinit {
    for buffer in scratchBuffers { buffer.deallocate() }
  }

  func find(module: UnsafeRawBufferPointer) -> ProcessImageFound<ClosureMachine> {
    let key = module.map { String(UnicodeScalar($0)) }.joined()
    guard let found = images[key] else { return .missing }
    images.removeValue(forKey: key)
    return .found(found.0, found.1)
  }

  func giveBack(_ resources: ProcessImageResources<ClosureMachine>) {
    events.append(.giveBack(resources.token))
  }

  func acquire(_ code: NativeExecutableSegment) -> ImageInstanceAcquire {
    serial += 1
    // Instance storage pinned for the rest of the test process, as the
    // image cache's pinned storage would be in the kernel.
    let code = UnsafeMutablePointer<ImageCodeState>.allocate(capacity: 1)
    code.initialize(to: ImageCodeState())
    let data = UnsafeMutablePointer<ImageDataState>.allocate(capacity: 1)
    data.initialize(to: ImageDataState())
    let attachments = UnsafeMutableBufferPointer<ImageAttachment>.allocate(capacity: 1)
    attachments.initialize(repeating: ImageAttachment())
    let record = UnsafeMutablePointer<ImageInstanceRecord>.allocate(capacity: 1)
    record.initialize(to: ImageInstanceRecord())
    let state = ImageInstanceStorage(
      code: code, data: data, attachments: attachments, record: record)
    if firstCodeState == nil { firstCodeState = code }
    return .held(
      ImageInstanceHold(slot: 0, train: 1, storage: state, instance: UInt64(serial), serial: UInt64(serial)))
  }

  func release(_ hold: ImageInstanceHold) -> ImageInstanceRelease {
    events.append(.releaseHold(hold.slot))
    return .released
  }

  func place(_ resources: ProcessImageResources<ClosureMachine>, bytes: UInt64)
    -> ImagePlacementReservation?
  {
    guard placementsLeft > 0 else { return nil }
    let base = nextBase
    guard space?.pointee.reserve(base: base, size: bytes) == true else { return nil }
    placementsLeft -= 1
    nextBase += 0x2_0000
    events.append(.place(base))
    return ImagePlacementReservation(
      range: base..<(base + bytes), machine: UInt16(ElfMachine.x64), span: bytes, alignment: 4096)
  }

  func unplace(_ placement: ImagePlacementReservation) {
    _ = space?.pointee.unreserve(base: placement.range.lowerBound)
    events.append(.unplace(placement.range.lowerBound))
  }

  func binder(
    for resources: ProcessImageResources<ClosureMachine>, directory: LoaderDirectory,
    section: UnsafeRawBufferPointer, imports: UnsafeBufferPointer<UInt64>,
    tls: ImageTLSReservation, context: ImageInitializerContext
  ) -> PlainImageBinder<NullFeatureProvider>? {
    guard resources.token != noBinderToken, let validated = resources.validatedLink,
      let exceptionBytes = imageExceptionFrameScratchByteCount(
        validated.image, file: resources.file),
      let rollbackBytes = plainImageBindingRollbackByteCount(
        validated.image, file: resources.file, memoryBytes: UInt64(resources.staging.count)),
      rollbackBytes <= UInt64(Int.max)
    else { return nil }
    let exceptionScratch = scratch(exceptionBytes)
    // Even an empty trusted feature set is wire-encoded: a u16 zero count.
    return PlainImageBinder(
      machine: UInt16(ElfMachine.x64), directory: directory, section: section,
      imageRole: .ordinary, importAddresses: imports,
      runtimeBindings: UnsafeBufferPointer(start: nil, count: 0),
      trustedFeatures: UnsafeRawBufferPointer(start: scratch(2).baseAddress, count: 2), tls: tls,
      initializerContext: context,
      dispatchScratch: scratch(plainDispatchScratchByteCount(directory)),
      featureScratch: scratch(1), exceptionScratch: exceptionScratch,
      rollback: scratch(Int(rollbackBytes)), provider: NullFeatureProvider())
  }

  func initializeLateTLS(image: ProcessTLSImage, layout: StaticTLSLayout) -> Bool {
    lateTLSCalls += 1
    guard lateTLSFailuresLeft == 0 else {
      lateTLSFailuresLeft -= 1
      return false
    }
    return true
  }
}

/// A trivially open in-memory protected-memory port: one CPU, every gate
/// succeeds, words in an owned array.
private final class ArrayPort: ProtectedMemoryPort {
  typealias InterruptState = Int
  let cpuCount = 1
  let pageWordCount = 2048
  private let words: UnsafeMutableBufferPointer<UInt64>
  let wordCount: Int

  init(wordCount: Int) {
    words = .allocate(capacity: wordCount)
    words.initialize(repeating: 0)
    self.wordCount = wordCount
  }

  deinit { words.deallocate() }

  func currentCPU() -> Int? { 0 }
  func maskInterrupts() -> Int { 0 }
  func restoreInterrupts(_ state: Int) {}
  func spinPause() {}
  func load(_ word: Int) -> UInt64 {
    word >= 0 && word < wordCount ? words[word] : 0
  }
  func openAlias(forWord word: Int) -> Bool { true }
  func settleOpenFailure(forWord word: Int) -> Bool { true }
  func store(_ word: Int, _ value: UInt64) -> Bool {
    guard word >= 0, word < wordCount else { return false }
    words[word] = value
    return true
  }
  func closeAlias() -> Bool { true }
}

final class ProcessImageClosureLoadTests: XCTestCase {
  private let reservationBytes: UInt64 = 0x10000 + 16384

  private struct Harness {
    let provider = ClosureProvider()
    let objects: UnsafeMutablePointer<MemoryObjectSpace>
    let space: UnsafeMutablePointer<UserAddressSpace>
    let layout: UnsafeMutablePointer<StaticTLSLayout>
    let frame: UnsafeMutableBufferPointer<UInt8>
    let slots: UnsafeMutableBufferPointer<ProcessImageSlot<ClosureMachine>>
    let protected: KernelProtectedData<ArrayPort>
    let port: ArrayPort
    private var releases: [() -> Void] = []

    init?() {
      let page = 4096
      let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: 8)
      records.initialize(repeating: MemoryObjectRecord())
      let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: 160)
      entries.initialize(repeating: MemoryObjectPage())
      let pages = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: 64)
      pages.initialize(repeating: MemoryPageSlot())
      let index = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
      index.initialize(to: MemoryObjectSpaceIndex())
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * page, alignment: page)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      guard
        let objects = MemoryObjectSpace(
          objects: records, entries: entries, pages: pages, bytes: bytes, index: index,
          pageCapacity: 20, pageSize: page)
      else { return nil }
      let objectsPointer = UnsafeMutablePointer<MemoryObjectSpace>.allocate(capacity: 1)
      objectsPointer.initialize(to: objects)
      self.objects = objectsPointer

      let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: 32)
      mappings.initialize(repeating: MappingRecord())
      let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 32)
      reservations.initialize(repeating: ReservationRecord())
      let spaceIndex = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
      spaceIndex.initialize(to: UserAddressSpaceIndex())
      guard
        let made = UserAddressSpace(
          mappings: mappings, reservations: reservations, index: spaceIndex,
          architecture: .x64, userBits: 47)
      else { return nil }
      let spacePointer = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
      spacePointer.initialize(to: made)
      space = spacePointer
      provider.space = UnsafePointer(spacePointer)

      guard let tlsLayout = StaticTLSLayout(machine: UInt16(ElfMachine.x64), threadPointerAlignment: 64)
      else { return nil }
      layout = UnsafeMutablePointer<StaticTLSLayout>.allocate(capacity: 1)
      layout.initialize(to: tlsLayout)

      frame = .allocate(capacity: page)
      frame.initialize(repeating: 0)
      slots = .allocate(capacity: 8)
      slots.initialize(repeating: ProcessImageSlot())

      port = ArrayPort(wordCount: 65536)
      let directoryLayout = ResourceRightsDirectoryLayout(slotCount: 4, kindCount: 4, maximumRights: 0)
      let state = UnsafeMutablePointer<ProtectedDataState>.allocate(capacity: 1)
      let imageLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 4)
      imageLinks.initialize(repeating: 0)
      let processLinks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 4)
      processLinks.initialize(repeating: 0)
      let writers = UnsafeMutableBufferPointer<GatedWriter>.allocate(capacity: 1)
      guard
        let directoryLayout,
        let protected = KernelProtectedData(
          port: port, resources: directoryLayout, state: state, imageLinks: imageLinks,
          processLinks: processLinks, writers: writers)
      else { return nil }
      self.protected = protected
    }

    func installer() -> ProcessImageMemoryInstaller<ArrayPort, ClosureProvider> {
      ProcessImageMemoryInstaller(
        protected: protected, provider: provider, slots: slots,
        objects: UnsafePointer(objects), space: UnsafePointer(space), layout: layout,
        frame: frame, context: .processMainThread)
    }
  }

  /// Resources for one image, in memory the test owns.
  private func resources(
    for image: ClosureImage, token: UInt64, imports: Int,
    objects: UnsafePointer<MemoryObjectSpace>
  ) -> ProcessImageResources<ClosureMachine> {
    let pages = Int(reservationBytes / 4096)
    return ProcessImageResources(
      file: UnsafeRawBufferPointer(image.fileCopy),
      code: image.code,
      name: UnsafeRawBufferPointer(start: image.nameCopy.baseAddress, count: image.name.utf8.count),
      exports: image.exports,
      importAddresses: {
        let buffer = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: max(imports, 1))
        buffer.initialize(repeating: 0)
        return UnsafeMutableBufferPointer(start: buffer.baseAddress, count: imports)
      }(),
      plan: {
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: pages)
        buffer.initialize(repeating: 0)
        return buffer
      }(),
      protection: ImageProtectionPlanBuffers(
        sharingPlan: {
          let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: pages)
          buffer.initialize(repeating: 0)
          return buffer
        }(),
        relroPlan: {
          let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: pages)
          buffer.initialize(repeating: 0)
          return buffer
        }(),
        coverage: {
          let buffer = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: pages)
          buffer.initialize(repeating: 0)
          return buffer
        }(),
        output: {
          let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: pages)
          buffer.initialize(repeating: 0)
          return buffer
        }()),
      staging: {
        let buffer = UnsafeMutableRawBufferPointer.allocate(
          byteCount: Int(reservationBytes), alignment: 4096)
        buffer.initializeMemory(as: UInt8.self, repeating: 0)
        return buffer
      }(),
      data: {
        let pointer = UnsafeMutablePointer<ImageProcessData>.allocate(capacity: 1)
        pointer.initialize(to: ImageProcessData())
        return pointer
      }(),
      machine: ClosureMachine(storage: image.fixtureBytes, objects: objects),
      validatedLink: image.validated,
      pageNodes: image.pageNodes,
      token: token)
  }

  /// A two-framework closure, `bbb` importing one object of `aaa`, opened in
  /// the installer and ready for the batch. Nil when a fixture does not build.
  private func openedClosure(
    _ harness: Harness, installer: inout ProcessImageMemoryInstaller<ArrayPort, ClosureProvider>,
    missingImport: Bool = false, tls: Bool = false
  ) -> (
    images: [ClosureImage], slots: [Int], closure: [LinkClosureImage],
    order: [LoaderImageLoadStep], starts: [UInt64]
  )? {
    guard
      let aaaFixture = try? ClosureImageFixture(imports: [], exports: ["object"], tls: tls),
      let bbbFixture = try? ClosureImageFixture(
        imports: [(ClosureImageFixture.importSlot(0), missingImport ? "absent" : "aaa", "object")],
        exports: ["other"], tls: tls),
      let aaa = ClosureImage(fixture: aaaFixture, name: "aaa", reservationBytes: reservationBytes),
      let bbb = ClosureImage(fixture: bbbFixture, name: "bbb", reservationBytes: reservationBytes)
    else { return nil }
    harness.provider.images["aaa"] = (
      aaa.admission,
      resources(for: aaa, token: 1, imports: 0, objects: UnsafePointer(harness.objects)))
    harness.provider.images["bbb"] = (
      bbb.admission,
      resources(for: bbb, token: 2, imports: 1, objects: UnsafePointer(harness.objects)))

    var slots: [Int] = []
    for name in ["aaa", "bbb"] {
      let opened = Array(name.utf8).withUnsafeBytes { installer.open(module: $0) }
      guard case .opened(let slot, _) = opened else { return nil }
      slots.append(slot)
    }
    let closure = [aaa, bbb].map { image in
      LinkClosureImage(
        validated: image.validated,
        name: UnsafeRawBufferPointer(start: image.nameCopy.baseAddress, count: image.name.utf8.count),
        exports: image.exports, base: 0)
    }
    let order = [
      LoaderImageLoadStep(image: 0, reuseExisting: false),
      LoaderImageLoadStep(image: 1, reuseExisting: false),
    ]
    return ([aaa, bbb], slots, closure, order, [0, 0, 1])
  }

  private func runBatch(
    installer: inout ProcessImageMemoryInstaller<ArrayPort, ClosureProvider>,
    closure: inout [LinkClosureImage], slots: [Int], order: [LoaderImageLoadStep],
    starts: [UInt64], moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>,
    modules: inout ImageModuleTable, overlapModuleRecordsWithWords: Bool = false
  ) -> (ProcessImageClosureInstall, [ProcessImageInstalled?], [UInt64], [ImageModuleHandle?]) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    var handles = [ImageModuleHandle?](repeating: nil, count: closure.count)
    var marks = [UInt32](repeating: 0, count: closure.count)
    var installed = [ProcessImageInstalled?](repeating: nil, count: closure.count)
    var result: ProcessImageClosureInstall = .invalid
    closure.withUnsafeMutableBufferPointer { imageBuffer in
      slots.withUnsafeBufferPointer { slotBuffer in
        order.withUnsafeBufferPointer { orderBuffer in
          starts.withUnsafeBufferPointer { startBuffer in
            handles.withUnsafeMutableBufferPointer { handleBuffer in
              marks.withUnsafeMutableBufferPointer { markBuffer in
                installed.withUnsafeMutableBufferPointer { installedBuffer in
                  let recordEvidence: UnsafeMutableBufferPointer<ImageModuleRecord>
                  if overlapModuleRecordsWithWords, let base = words.baseAddress {
                    recordEvidence = UnsafeMutableBufferPointer(
                      start: UnsafeMutableRawPointer(base).assumingMemoryBound(
                        to: ImageModuleRecord.self), count: 1)
                  } else {
                    recordEvidence = moduleRecords
                  }
                  result = installer.installLinkClosure(
                    images: imageBuffer, slots: slotBuffer, order: orderBuffer,
                    addresses: LinkClosureImportAddresses(
                      words: UnsafeMutableBufferPointer(
                        start: words.baseAddress, count: Int(starts.last ?? 0)),
                      starts: startBuffer),
                    handles: handleBuffer, orderMarks: markBuffer, moduleRecords: recordEvidence,
                    modules: &modules, installed: installedBuffer)
                }
              }
            }
          }
        }
      }
    }
    let wordCount = Int(starts.last ?? 0)
    return (result, installed, (0..<wordCount).map { words[$0] }, handles)
  }

  private func moduleTable(capacity: Int = 8) -> UnsafeMutableBufferPointer<ImageModuleRecord> {
    let records = UnsafeMutableBufferPointer<ImageModuleRecord>.allocate(capacity: capacity)
    records.initialize(repeating: ImageModuleRecord())
    return records
  }

  // Strict closure order is input validation, not something resolution may
  // discover after placements: a descending closure neither consumes an
  // address-space reservation nor closes the caller's still-open images.
  func testANameDescendingClosureIsInvalidBeforeAnyPlacement() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    closure.swapAt(0, 1)
    var slots = opened.slots
    slots.swapAt(0, 1)
    // Keep every slot, import slice and dependency edge correct for the
    // reindexed closure so its descending module names are the only malformation.
    let order = [
      LoaderImageLoadStep(image: 1, reuseExisting: false),
      LoaderImageLoadStep(image: 0, reuseExisting: false),
    ]
    let starts: [UInt64] = [0, 1, 1]
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, installed, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: slots, order: order,
      starts: starts, moduleRecords: records, modules: &modules)

    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(harness.provider.events.isEmpty)
    XCTAssertTrue(installed.allSatisfy { $0 == nil })
    XCTAssertEqual(closure[0].base, 0)
    XCTAssertEqual(closure[1].base, 0)
    XCTAssertEqual(installer.openCount, 2)
    for slot in opened.slots { installer.close(slot) }
  }

  // Duplicate closure identity is not strictly ascending input either. The
  // batch refuses it as malformed before any reservation exists rather than
  // rolling one back.
  func testADuplicateModuleNameIsRefusedBeforeAnyPlacement() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    closure[1] = LinkClosureImage(
      validated: closure[1].validated, name: closure[0].name,
      exports: closure[1].exports, base: closure[1].base)
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, installed, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(harness.provider.events.isEmpty)
    XCTAssertTrue(installed.allSatisfy { $0 == nil })
    XCTAssertEqual(installer.openCount, 2)
    for slot in opened.slots { installer.close(slot) }
  }

  // The slots, TLS layout and page frame pinned for an installer are exact
  // separate memory. While that ownership is violated no mutating entry
  // point may run: even rollback writes memory, so it cannot repair memory
  // corruption it would itself write through. Restoring the exact extents
  // restores the installer instead of poisoning the process permanently.
  func testOverlappingPinnedMemoryDisablesMutationUntilOwnershipIsRestored() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }

    let layoutBytes = UnsafeMutableRawPointer(harness.layout)
    installer.frame = UnsafeMutableBufferPointer<UInt8>(
      start: layoutBytes.assumingMemoryBound(to: UInt8.self),
      count: MemoryLayout<StaticTLSLayout>.stride)

    XCTAssertFalse(installer.finishLoad(context: .processMainThread))
    XCTAssertFalse(installer.placeOpen(opened.slots[0]))
    XCTAssertNil(
      installer.install(
        opened.slots[0], imports: UnsafeBufferPointer(start: nil, count: 0)))
    guard case .invalid? = installer.lastRefusal else {
      XCTFail("install did not report malformed pinned memory")
      return
    }
    installer.remove(opened.slots[0])
    installer.close(opened.slots[0])
    XCTAssertNil(installer.importAddresses(of: opened.slots[0]))
    XCTAssertNil(installer.code(of: opened.slots[0]))
    XCTAssertEqual(installer.openCount, 2)
    XCTAssertTrue(harness.provider.events.isEmpty)

    installer.frame = harness.frame
    XCTAssertNotNil(installer.code(of: opened.slots[0]))
    for slot in opened.slots { installer.close(slot) }
    XCTAssertEqual(installer.openCount, 0)
  }

  // Resource memory is authoritative input for the image's whole open
  // lifetime. Staging that aliases the installer's page frame would let the
  // first staged loader write rewrite scratch the same install relies on, so
  // adoption refuses and returns those resources before a slot or hold is
  // consumed.
  func testOpenRefusesResourcesAliasingTheInstallerFrame() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let fixture = try? ClosureImageFixture(imports: [], exports: ["object"]),
      let image = ClosureImage(fixture: fixture, name: "aaa", reservationBytes: reservationBytes)
    else { throw XCTSkip("closure fixture does not build") }
    var imageResources = resources(
      for: image, token: 7, imports: 0, objects: UnsafePointer(harness.objects))
    imageResources.staging = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(harness.frame.baseAddress), count: 64)
    harness.provider.images["aaa"] = (image.admission, imageResources)

    let opened = Array("aaa".utf8).withUnsafeBytes { installer.open(module: $0) }

    guard case .refused(.invalid) = opened else {
      XCTFail("aliased provider memory was opened")
      return
    }
    XCTAssertEqual(harness.provider.events, [.giveBack(7)])
    XCTAssertEqual(installer.openCount, 0)
  }

  // Import words are written by closure resolution before the immutable file
  // is bound. If the two roles share bytes, that write can rewrite the very
  // image evidence binding and rollback rely on, so adoption refuses before
  // exposing the writable import buffer to a caller.
  func testOpenRefusesImportMemoryAliasingTheImageFile() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let fixture = try? ClosureImageFixture(
        imports: [(ClosureImageFixture.importSlot(0), "aaa", "object")], exports: ["object"]),
      let image = ClosureImage(fixture: fixture, name: "aaa", reservationBytes: reservationBytes)
    else { throw XCTSkip("closure fixture does not build") }
    var imageResources = resources(
      for: image, token: 9, imports: 1, objects: UnsafePointer(harness.objects))
    let fileStart = UnsafeMutableRawPointer(mutating: imageResources.file.baseAddress!)
    imageResources.importAddresses = UnsafeMutableBufferPointer(
      start: fileStart.assumingMemoryBound(to: UInt64.self), count: 1)
    harness.provider.images["aaa"] = (image.admission, imageResources)

    let opened = Array("aaa".utf8).withUnsafeBytes { installer.open(module: $0) }

    guard case .refused(.invalid) = opened else {
      XCTFail("import memory aliasing the file was opened")
      return
    }
    XCTAssertEqual(harness.provider.events, [.giveBack(9)])
    XCTAssertEqual(installer.openCount, 0)
  }

  // The final mapped protection plan is read while the binder separately
  // derives its own proof output. Sharing those bytes would let binder
  // scratch rewrite the plan being installed, so the two mutable roles must
  // be exact separate memory even though neither aliases installer state.
  func testOpenRefusesAliasedProtectionPlanRoles() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let fixture = try? ClosureImageFixture(imports: [], exports: ["object"]),
      let image = ClosureImage(fixture: fixture, name: "aaa", reservationBytes: reservationBytes)
    else { throw XCTSkip("closure fixture does not build") }
    var imageResources = resources(
      for: image, token: 10, imports: 0, objects: UnsafePointer(harness.objects))
    imageResources.protection.output = imageResources.plan
    harness.provider.images["aaa"] = (image.admission, imageResources)

    let opened = Array("aaa".utf8).withUnsafeBytes { installer.open(module: $0) }

    guard case .refused(.invalid) = opened else {
      XCTFail("aliased protection plan memory was opened")
      return
    }
    XCTAssertEqual(harness.provider.events, [.giveBack(10)])
    XCTAssertEqual(installer.openCount, 0)
  }

  // Resources of an image admission already refuses are never adopted, so
  // their ownership cannot rewrite the admission's exact refusal. The
  // installer still gives them back exactly once.
  func testARefusedAdmissionKeepsItsRefusalWhenResourcesAreNotAdopted() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let fixture = try? ClosureImageFixture(imports: [], exports: ["object"]),
      let image = ClosureImage(fixture: fixture, name: "aaa", reservationBytes: reservationBytes)
    else { throw XCTSkip("closure fixture does not build") }
    var imageResources = resources(
      for: image, token: 8, imports: 0, objects: UnsafePointer(harness.objects))
    imageResources.staging = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(harness.frame.baseAddress), count: 64)
    harness.provider.images["aaa"] = (.refused(.signatureInvalid), imageResources)

    let opened = Array("aaa".utf8).withUnsafeBytes { installer.open(module: $0) }

    guard case .refused(.signatureInvalid) = opened else {
      XCTFail("admission refusal was rewritten")
      return
    }
    XCTAssertEqual(harness.provider.events, [.giveBack(8)])
    XCTAssertEqual(installer.openCount, 0)
  }

  // Batch rollback is directed by the slot array and writes through the
  // installer's page frame while installing. If those extents share bytes,
  // rollback could rewrite the input that directs it; the batch is malformed
  // before the first placement, as with every other ownership violation.
  func testAClosureBatchInputOverlappingInstallerFrameIsInvalidBeforePlacement() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let order = opened.order
    let starts = opened.starts
    let byteCount = opened.slots.count * MemoryLayout<Int>.stride
    guard byteCount <= harness.frame.count else { throw XCTSkip("test frame is too small") }
    let frameBase = try XCTUnwrap(harness.frame.baseAddress)
    let rawSlots = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(frameBase), count: byteCount)
    let overlappingSlots = rawSlots.bindMemory(to: Int.self)
    overlappingSlots.initialize(repeating: 0)
    for index in opened.slots.indices { overlappingSlots[index] = opened.slots[index] }

    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    var handles = [ImageModuleHandle?](repeating: nil, count: closure.count)
    var marks = [UInt32](repeating: 0, count: closure.count)
    var installed = [ProcessImageInstalled?](repeating: nil, count: closure.count)
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)
    var result: ProcessImageClosureInstall = .invalid
    closure.withUnsafeMutableBufferPointer { imageBuffer in
      order.withUnsafeBufferPointer { orderBuffer in
        starts.withUnsafeBufferPointer { startBuffer in
          handles.withUnsafeMutableBufferPointer { handleBuffer in
            marks.withUnsafeMutableBufferPointer { markBuffer in
              installed.withUnsafeMutableBufferPointer { installedBuffer in
                result = installer.installLinkClosure(
                  images: imageBuffer, slots: UnsafeBufferPointer(overlappingSlots),
                  order: orderBuffer,
                  addresses: LinkClosureImportAddresses(
                    words: UnsafeMutableBufferPointer(
                      start: words.baseAddress, count: Int(starts.last ?? 0)),
                    starts: startBuffer),
                  handles: handleBuffer, orderMarks: markBuffer, moduleRecords: records,
                  modules: &modules, installed: installedBuffer)
              }
            }
          }
        }
      }
    }

    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(harness.provider.events.isEmpty)
    XCTAssertTrue(installed.allSatisfy { $0 == nil })
    XCTAssertEqual(closure[0].base, 0)
    XCTAssertEqual(closure[1].base, 0)
    XCTAssertEqual(installer.openCount, 2)
    for slot in opened.slots { installer.close(slot) }
  }


  // The module table's backing records are rollback state written while the
  // batch is still reading and writing its resolution storage. Passing record
  // storage that overlaps the flat import words is therefore malformed before
  // the first placement, exactly like overlapping the installer's own frame.
  func testModuleRecordStorageOverlappingResolutionOutputIsInvalidBeforePlacement() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, installed, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules,
      overlapModuleRecordsWithWords: true)

    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(harness.provider.events.isEmpty)
    XCTAssertTrue(installed.allSatisfy { $0 == nil })
    XCTAssertEqual(closure[0].base, 0)
    XCTAssertEqual(closure[1].base, 0)
    XCTAssertEqual(installer.openCount, 2)
    for slot in opened.slots { installer.close(slot) }
  }

  func testInstallRefusalWithdrawsPlacementsBindingsAndClosesExactlyOnce() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    // This ownership case still refuses before the first image is staged.
    harness.provider.noBinderToken = 1
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, _, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    guard case .installRefused = result else {
      XCTFail("expected the binder-less install to be refused, got \(result)")
      return
    }
    // Both placements were drawn before resolution; both are withdrawn, the
    // newer image's first, and both images are given back exactly once.
    let unplaces = harness.provider.events.compactMap { event -> UInt64? in
      if case .unplace(let base) = event { return base }
      return nil
    }
    XCTAssertEqual(unplaces.count, 2)
    let giveBacks = harness.provider.events.compactMap { event -> UInt64? in
      if case .giveBack(let token) = event { return token }
      return nil
    }
    XCTAssertEqual(giveBacks.sorted(), [1, 2])
    // Resolution succeeded before the install was refused, so the batch had
    // bindings to withdraw: the table holds neither module now.
    for name in ["aaa", "bbb"] {
      XCTAssertEqual(Array(name.utf8).withUnsafeBytes { modules.state(of: $0) }, .absent)
    }
  }

  func testResolutionFailureClosesEverythingAndBindsNothing() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer, missingImport: true)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, _, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    guard case .resolution = result else {
      XCTFail("expected resolution to refuse the missing import, got \(result)")
      return
    }
    let giveBacks = harness.provider.events.compactMap { event -> UInt64? in
      if case .giveBack(let token) = event { return token }
      return nil
    }
    XCTAssertEqual(giveBacks.sorted(), [1, 2])
    for name in ["aaa", "bbb"] {
      XCTAssertEqual(Array(name.utf8).withUnsafeBytes { modules.state(of: $0) }, .absent)
    }
  }

  func testPlacementFailureNeverResolves() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    harness.provider.placementsLeft = 1
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, _, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    guard case .noPlacement(let image) = result else {
      XCTFail("expected the second placement to fail, got \(result)")
      return
    }
    XCTAssertEqual(image, 1)
    // The first image's placement is withdrawn and both are closed; the
    // module table was never touched.
    let unplaces = harness.provider.events.compactMap { event -> UInt64? in
      if case .unplace(let base) = event { return base }
      return nil
    }
    XCTAssertEqual(unplaces.count, 1)
    for name in ["aaa", "bbb"] {
      XCTAssertEqual(Array(name.utf8).withUnsafeBytes { modules.state(of: $0) }, .absent)
    }
  }

  func testLateTLSImagesInitializeBeforeALoadingThreadBatchAnswers() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    installer.context = .loadingThread
    XCTAssertTrue(harness.layout.pointee.reserveSurplus())
    guard
      let opened = openedClosure(harness, installer: &installer, tls: true)
    else { throw XCTSkip("TLS closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, installed, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    XCTAssertEqual(result, .installed)
    XCTAssertEqual(harness.provider.lateTLSCalls, 2)
    XCTAssertEqual(installed.count, 2)
  }

  func testLateTLSFailureRollsBackTheClosureBeforeAnswering() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    installer.context = .loadingThread
    XCTAssertTrue(harness.layout.pointee.reserveSurplus())
    harness.provider.lateTLSFailuresLeft = 1
    guard
      let opened = openedClosure(harness, installer: &installer, tls: true)
    else { throw XCTSkip("TLS closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, installed, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    guard case .installRefused(let image) = result else {
      XCTFail("expected late TLS initialization to refuse the first install, got \(result)")
      return
    }
    XCTAssertEqual(image, 0)
    guard case .threadInitialization = installer.lastRefusal else {
      XCTFail("expected the exact thread-initialization refusal")
      return
    }
    XCTAssertEqual(harness.provider.lateTLSCalls, 1)
    XCTAssertTrue(installed.allSatisfy { $0 == nil })
    let unplaces = harness.provider.events.compactMap { event -> UInt64? in
      if case .unplace(let base) = event { return base }
      return nil
    }
    XCTAssertEqual(unplaces.count, 2)
    let giveBacks = harness.provider.events.compactMap { event -> UInt64? in
      if case .giveBack(let token) = event { return token }
      return nil
    }
    XCTAssertEqual(giveBacks.sorted(), [1, 2])
    for name in ["aaa", "bbb"] {
      XCTAssertEqual(Array(name.utf8).withUnsafeBytes { modules.state(of: $0) }, .absent)
    }
    XCTAssertEqual(installer.openCount, 0)
  }

  func testAClosureBatchInstallsRealMemoryAndResolvesImports() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, installed, words, handles) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    XCTAssertEqual(result, .installed)
    XCTAssertEqual(installed.count, 2)
    XCTAssertNotNil(installed[0])
    XCTAssertNotNil(installed[1])
    let object = try XCTUnwrap(opened.images[0].exportedObjects["object"])
    XCTAssertEqual(words, [closure[0].base + object])
    XCTAssertEqual(
      Array("aaa".utf8).withUnsafeBytes { modules.state(of: $0) },
      .loaded(base: closure[0].base))
    XCTAssertEqual(
      Array("bbb".utf8).withUnsafeBytes { modules.state(of: $0) },
      .loaded(base: closure[1].base))

    var boundHandles = handles
    opened.order.withUnsafeBufferPointer { orderBuffer in
      boundHandles.withUnsafeMutableBufferPointer { handleBuffer in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: orderBuffer, moduleRecords: records,
          modules: &modules)
      }
    }
    for step in opened.order.reversed() {
      let slot = opened.slots[Int(step.image)]
      installer.remove(slot)
      installer.close(slot)
    }
    XCTAssertEqual(installer.openCount, 0)
    for name in ["aaa", "bbb"] {
      XCTAssertEqual(Array(name.utf8).withUnsafeBytes { modules.state(of: $0) }, .absent)
    }
  }

  // TVISA.md section 19.2: the batch is the process-wide completion point
  // of an initial closure. Before it answers, the 64 KiB late-load surplus
  // must be reserved, or a late-loaded image's template could never be laid
  // out for the threads that already exist. The proof is behavioral: a late
  // block does not fit before the batch and does fit after it.
  func testASuccessfulBatchPublishesTheLateLoadSurplusBeforeAnswering() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let lateBlock = ImageTLSTemplate(fileRange: 0..<0, imageAddress: 0, memoryBytes: 128, alignment: 64)
    var probe = harness.layout.pointee
    XCTAssertNil(probe.appendLate(lateBlock))

    let (result, _, _, handles) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    XCTAssertEqual(result, .installed)
    var finished = harness.layout.pointee
    XCTAssertNotNil(finished.appendLate(lateBlock))

    var boundHandles = handles
    opened.order.withUnsafeBufferPointer { orderBuffer in
      boundHandles.withUnsafeMutableBufferPointer { handleBuffer in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: orderBuffer, moduleRecords: records,
          modules: &modules)
      }
    }
    for step in opened.order.reversed() {
      let slot = opened.slots[Int(step.image)]
      installer.remove(slot)
      installer.close(slot)
    }
  }

  // The surplus is process-lifetime state, not the newest image's: rolling
  // back or unloading the batch afterwards must not strand it. Once the
  // batch's images are out of the process a late block still fits.
  func testBatchUnloadKeepsTheSurplusProcessLifetime() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, _, _, handles) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)
    XCTAssertEqual(result, .installed)

    var boundHandles = handles
    opened.order.withUnsafeBufferPointer { orderBuffer in
      boundHandles.withUnsafeMutableBufferPointer { handleBuffer in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: orderBuffer, moduleRecords: records,
          modules: &modules)
      }
    }
    for step in opened.order.reversed() {
      let slot = opened.slots[Int(step.image)]
      installer.remove(slot)
      installer.close(slot)
    }

    let lateBlock = ImageTLSTemplate(fileRange: 0..<0, imageAddress: 0, memoryBytes: 128, alignment: 64)
    var after = harness.layout.pointee
    XCTAssertNotNil(after.appendLate(lateBlock))
  }

  // A fault uses the process address of the exact code extent, not an image
  // RVA or a nearby reservation hole. The first valid fault populates and
  // maps the code object; an address before the code is an ordinary fault.
  func testACodeFaultIsTranslatedFromTheProcessAddressExactly() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)
    let witness = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    witness.initializeMemory(as: UInt8.self, repeating: 0)
    defer { witness.deallocate() }

    let (result, _, _, handles) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)
    XCTAssertEqual(result, .installed)
    let slot = opened.slots[0]
    let base = closure[0].base
    let code = try XCTUnwrap(installer.code(of: slot))

    let extent = ((code.fileBytes + code.pageSize - 1) / code.pageSize) * code.pageSize
    XCTAssertEqual(
      installer.faultCode(
        of: slot, address: base, frame: harness.frame,
        witnessScratch: witness, pageBudget: 1),
      .notCode)
    XCTAssertEqual(
      installer.faultCode(
        of: slot, address: base + code.rva + extent, frame: harness.frame,
        witnessScratch: witness, pageBudget: 1),
      .notCode)
    // Writable page-in scratch may not alias the immutable image evidence.
    // Both entry points refuse before storage is read; neither aliases nor
    // misreports the caller violation as a signature failure.
    let imageFile = opened.images[0].fileCopy
    let frameInImage = UnsafeMutableBufferPointer<UInt8>(
      start: imageFile.baseAddress?.assumingMemoryBound(to: UInt8.self), count: 4096)
    let witnessInImage = UnsafeMutableRawBufferPointer(
      start: imageFile.baseAddress, count: 64)
    XCTAssertEqual(
      installer.populateCode(
        of: slot, frame: frameInImage, witnessScratch: witness, pageBudget: 1),
      .invalid)
    XCTAssertEqual(
      installer.faultCode(
        of: slot, address: base + code.rva + extent - 1, frame: frameInImage,
        witnessScratch: witness, pageBudget: 1),
      .unavailable)
    XCTAssertEqual(
      installer.faultCode(
        of: slot, address: base + code.rva + extent - 1, frame: harness.frame,
        witnessScratch: witnessInImage, pageBudget: 1),
      .unavailable)
    // Witness output inside the instance bookkeeping is the same ownership
    // violation: the fault is refused before witness generation can rewrite
    // the populated-page count the population would advance.
    let witnessOverState = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(try XCTUnwrap(harness.provider.firstCodeState)), count: 16)
    XCTAssertEqual(
      installer.faultCode(
        of: slot, address: base + code.rva + extent - 1, frame: harness.frame,
        witnessScratch: witnessOverState, pageBudget: 1),
      .unavailable)
    XCTAssertEqual(
      installer.faultCode(
        of: slot, address: base + code.rva + extent - 1, frame: harness.frame,
        witnessScratch: witness, pageBudget: 1),
      .published)

    var boundHandles = handles
    opened.order.withUnsafeBufferPointer { orderBuffer in
      boundHandles.withUnsafeMutableBufferPointer { handleBuffer in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: orderBuffer, moduleRecords: records,
          modules: &modules)
      }
    }
    for step in opened.order.reversed() {
      let slot = opened.slots[Int(step.image)]
      installer.remove(slot)
      installer.close(slot)
    }
  }

  func testAClosureBatchInstallRefusalRollsBackMemoryInstalledEarlier() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    harness.provider.noBinderToken = 2
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, installed, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    XCTAssertEqual(result, .installRefused(image: 1))
    for evidence in installed { XCTAssertNil(evidence) }
    // aaa was really installed before bbb was refused: rollback withdrew both
    // placements, released both instance holds and closed both opens.
    let unplaces = harness.provider.events.compactMap { event -> UInt64? in
      if case .unplace(let base) = event { return base }
      return nil
    }
    XCTAssertEqual(unplaces.count, 2)
    let giveBacks = harness.provider.events.compactMap { event -> UInt64? in
      if case .giveBack(let token) = event { return token }
      return nil
    }
    XCTAssertEqual(giveBacks.sorted(), [1, 2])
    XCTAssertEqual(installer.openCount, 0)
    for name in ["aaa", "bbb"] {
      XCTAssertEqual(Array(name.utf8).withUnsafeBytes { modules.state(of: $0) }, .absent)
    }
  }

  func testMismatchedCountsAreInvalidAndTouchNothing() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    var closure: [LinkClosureImage] = []
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)
    let (result, _, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: [], order: [], starts: [0],
      moduleRecords: records, modules: &modules)
    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(harness.provider.events.isEmpty)
  }

  func testADuplicatedOrderStepIsInvalidBeforeAnyPlacement() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let order = [
      LoaderImageLoadStep(image: 0, reuseExisting: false),
      LoaderImageLoadStep(image: 0, reuseExisting: false),
    ]
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)
    let (result, _, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: order,
      starts: opened.starts, moduleRecords: records, modules: &modules)
    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(harness.provider.events.isEmpty)
    XCTAssertEqual(installer.openCount, 2)
    installer.close(opened.slots[0])
    installer.close(opened.slots[1])
  }

  func testMalformedResolutionStartsAreInvalidBeforeAnyPlacement() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)
    let (result, _, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: [0, 0], moduleRecords: records, modules: &modules)
    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(harness.provider.events.isEmpty)
    XCTAssertEqual(installer.openCount, 2)
    installer.close(opened.slots[0])
    installer.close(opened.slots[1])
  }

  func testAnImportAddressSliceMustMatchTheImagesImportRecords() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)
    let (result, _, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: [0, 0, 0], moduleRecords: records, modules: &modules)
    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(harness.provider.events.isEmpty)
    XCTAssertEqual(installer.openCount, 2)
    installer.close(opened.slots[0])
    installer.close(opened.slots[1])
  }

  func testResolutionUsesTheOpenedInstancesExportsNotClosureScratch() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    // Caller-assembled closure scratch names the wrong index for `aaa`: `bbb`
    // exports `other`, not the `object` `bbb` imports. The batch must resolve
    // through the export index pinned with the opened `aaa` instance instead.
    closure[0].exports = opened.images[1].exports
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)
    let (result, _, _, handles) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)
    XCTAssertEqual(result, .installed)

    var boundHandles = handles
    opened.order.withUnsafeBufferPointer { orderBuffer in
      boundHandles.withUnsafeMutableBufferPointer { handleBuffer in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: orderBuffer, moduleRecords: records,
          modules: &modules)
      }
    }
    for step in opened.order.reversed() {
      let slot = opened.slots[Int(step.image)]
      installer.remove(slot)
      installer.close(slot)
    }
  }

  func testAReusedStepWithASlotIsInvalid() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    // The plan cannot mark an image this load opened as already loaded.
    let order = [
      LoaderImageLoadStep(image: 0, reuseExisting: true),
      LoaderImageLoadStep(image: 1, reuseExisting: false),
    ]
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)
    let (result, _, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: order,
      starts: opened.starts, moduleRecords: records, modules: &modules)
    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(harness.provider.events.isEmpty)
    // Nothing was touched: both images are still open.
    XCTAssertEqual(installer.openCount, 2)
    installer.close(opened.slots[0])
    installer.close(opened.slots[1])
  }

  // TVISA.md section 19.2's completion rule cuts both ways: a finish that
  // cannot publish the late-load surplus is a refusal of the whole closure,
  // and it is decided only after every image of the batch is bound and
  // sealed. Rolling it back owns live installed memory, not only placements
  // and bindings: both installs come out newest first, the resolution's
  // bindings are withdrawn, every image is closed exactly once and no
  // surplus is published — and the same process then accepts the same
  // closure once the layout has room again.
  func testAFinishRefusalRollsBackTheWholeInstalledClosure() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    // Fill the layout so the 64 KiB surplus no longer fits. This batch's
    // images have no TLS of their own, so nothing in their installs reads
    // the layout's room: every image installs, and only the process-wide
    // finish can refuse.
    let fill = ImageTLSTemplate(
      fileRange: 0..<0, imageAddress: 0,
      memoryBytes: (UInt64(1) << 63) - 65536 + 64, alignment: 64)
    XCTAssertNotNil(harness.layout.pointee.appendInitial(fill))
    XCTAssertFalse(harness.layout.pointee.hasSurplus)
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let records = moduleTable()
    defer { records.deallocate() }
    var modules = ImageModuleTable(records: records)

    let (result, installed, _, _) = runBatch(
      installer: &installer, closure: &closure, slots: opened.slots, order: opened.order,
      starts: opened.starts, moduleRecords: records, modules: &modules)

    XCTAssertEqual(result, .finishRefused)
    // No install was refused: every image bound and sealed before the
    // process-wide finish could not publish.
    XCTAssertNil(installer.lastRefusal)
    for evidence in installed { XCTAssertNil(evidence) }
    // Both images were really installed: rollback withdrew both placements,
    // the newer image's before the dependency it was bound against.
    let places = harness.provider.events.compactMap { event -> UInt64? in
      if case .place(let base) = event { return base }
      return nil
    }
    let unplaces = harness.provider.events.compactMap { event -> UInt64? in
      if case .unplace(let base) = event { return base }
      return nil
    }
    XCTAssertEqual(places.count, 2)
    XCTAssertEqual(unplaces, Array(places.reversed()))
    let giveBacks = harness.provider.events.compactMap { event -> UInt64? in
      if case .giveBack(let token) = event { return token }
      return nil
    }
    XCTAssertEqual(giveBacks.sorted(), [1, 2])
    XCTAssertEqual(installer.openCount, 0)
    for name in ["aaa", "bbb"] {
      XCTAssertEqual(Array(name.utf8).withUnsafeBytes { modules.state(of: $0) }, .absent)
    }
    // Nothing of the finish is published: the surplus stays unreserved and
    // the layout is exactly the fill the process had before the batch.
    XCTAssertFalse(harness.layout.pointee.hasSurplus)

    // The rollback leaves the process reusable: with a layout that has room
    // the same closure installs and finishes.
    guard let fresh = StaticTLSLayout(machine: UInt16(ElfMachine.x64), threadPointerAlignment: 64)
    else { throw XCTSkip("layout does not build") }
    harness.layout.pointee = fresh
    guard
      let retried = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not rebuild") }
    var retryClosure = retried.closure
    let (retryResult, _, _, handles) = runBatch(
      installer: &installer, closure: &retryClosure, slots: retried.slots, order: retried.order,
      starts: retried.starts, moduleRecords: records, modules: &modules)
    XCTAssertEqual(retryResult, .installed)
    XCTAssertTrue(harness.layout.pointee.hasSurplus)

    var boundHandles = handles
    retried.order.withUnsafeBufferPointer { orderBuffer in
      boundHandles.withUnsafeMutableBufferPointer { handleBuffer in
        withdrawLinkClosureBindings(
          handles: handleBuffer, order: orderBuffer, moduleRecords: records,
          modules: &modules)
      }
    }
    for step in retried.order.reversed() {
      let slot = retried.slots[Int(step.image)]
      installer.remove(slot)
      installer.close(slot)
    }
  }

  /// A process image set whose pinned backing storage remains alive for the
  /// length of one publication test.
  private final class PublicationProcess {
    typealias Installer = ProcessImageMemoryInstaller<ArrayPort, ClosureProvider>

    let entries: UnsafeMutableBufferPointer<ProcessImageEntry<Int>?>
    let frames: UnsafeMutableBufferPointer<ProcessImageFrame<Int>?>
    let moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>
    let registrations: UnsafeMutableBufferPointer<ProcessImageRecord>
    var process: ProcessImageSet<Installer>

    init(images: Int, registrations registrationCount: Int) {
      entries = .allocate(capacity: images)
      frames = .allocate(capacity: images)
      moduleRecords = .allocate(capacity: images)
      moduleRecords.initialize(repeating: ImageModuleRecord())
      registrations = .allocate(capacity: registrationCount)
      registrations.initialize(repeating: ProcessImageRecord())
      process = ProcessImageSet(
        entries: entries, frames: frames, modules: moduleRecords,
        registrations: registrations)
    }

    deinit {
      registrations.deallocate()
      moduleRecords.deallocate()
      frames.deallocate()
      entries.deallocate()
    }

    func moduleState(_ name: String) -> ImageModuleState {
      Array(name.utf8).withUnsafeBytes { process.modules.state(of: $0) }
    }
  }

  private func runPublication(
    installer: inout PublicationProcess.Installer,
    process: inout ProcessImageSet<PublicationProcess.Installer>,
    closure: inout [LinkClosureImage], slots: [Int], order: [LoaderImageLoadStep],
    starts: [UInt64], moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>,
    context: ImageInitializerContext = .processMainThread
  ) -> (ProcessImageClosurePublication, [ProcessImageInstalled?], [ImageModuleHandle?]) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    let publicationRecords = UnsafeMutableBufferPointer<ProcessImageRecords>.allocate(
      capacity: closure.count)
    defer { publicationRecords.deallocate() }
    var handles = [ImageModuleHandle?](repeating: nil, count: closure.count)
    var marks = [UInt32](repeating: 0, count: closure.count)
    var installed = [ProcessImageInstalled?](repeating: nil, count: closure.count)
    var result: ProcessImageClosurePublication = .invalid
    closure.withUnsafeMutableBufferPointer { imageBuffer in
      slots.withUnsafeBufferPointer { slotBuffer in
        order.withUnsafeBufferPointer { orderBuffer in
          starts.withUnsafeBufferPointer { startBuffer in
            handles.withUnsafeMutableBufferPointer { handleBuffer in
              marks.withUnsafeMutableBufferPointer { markBuffer in
                installed.withUnsafeMutableBufferPointer { installedBuffer in
                  result = installer.installAndAdoptLinkClosure(
                    process: &process, images: imageBuffer, slots: slotBuffer,
                    order: orderBuffer,
                    addresses: LinkClosureImportAddresses(
                      words: UnsafeMutableBufferPointer(
                        start: words.baseAddress, count: Int(starts.last ?? 0)),
                      starts: startBuffer),
                    handles: handleBuffer, orderMarks: markBuffer,
                    moduleRecords: moduleRecords, installed: installedBuffer,
                    closureRecords: publicationRecords, context: context)
                }
              }
            }
          }
        }
      }
    }
    return (result, installed, handles)
  }

  // The composed publication edge is the end of the batch form of section
  // 7.2: memory installation alone is not process visibility. On success
  // the same dependency order becomes process load order, both module
  // bindings are owned by entries rather than caller handoff storage, and
  // ordinary process teardown unloads them newest first.
  func testASuccessfulBatchIsPublishedInProcessDependencyOrder() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let owner = PublicationProcess(images: 4, registrations: 2)

    let (result, _, handles) = runPublication(
      installer: &installer, process: &owner.process, closure: &closure,
      slots: opened.slots, order: opened.order, starts: opened.starts,
      moduleRecords: owner.moduleRecords)

    XCTAssertEqual(result, .published(first: 0, count: 2))
    XCTAssertEqual(owner.process.count, 2)
    XCTAssertEqual(owner.process.image(at: 0), opened.slots[0])
    XCTAssertEqual(owner.process.image(at: 1), opened.slots[1])
    XCTAssertTrue(handles.allSatisfy { $0 == nil })
    for name in ["aaa", "bbb"] {
      guard case .loaded = owner.moduleState(name) else {
        XCTFail("\(name) was not bound in the process")
        return
      }
    }
    XCTAssertEqual(installer.openCount, 2)
    XCTAssertTrue(harness.layout.pointee.hasSurplus)
    XCTAssertEqual(owner.process.nextInitializer(on: .processMainThread), .done)

    owner.process.unloadAll(installer: &installer)
    XCTAssertEqual(owner.process.count, 0)
    XCTAssertEqual(installer.openCount, 0)
    XCTAssertEqual(owner.moduleState("aaa"), .absent)
    XCTAssertEqual(owner.moduleState("bbb"), .absent)
  }

  // Registration capacity is validated before publication mutates the
  // process, but by then memory installation has succeeded. The composed
  // edge therefore owes a complete rollback of that otherwise successful
  // batch: mappings, placements, module bindings and image closes all leave
  // before the refusal is returned.
  func testAPublicationRefusalRollsBackTheSuccessfulMemoryBatch() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer, tls: true)
    else { throw XCTSkip("TLS closure fixtures do not build") }
    var closure = opened.closure
    let owner = PublicationProcess(images: 4, registrations: 1)
    let tlsBelowBefore = harness.layout.pointee.bytesBelowThreadPointer
    let tlsAboveBefore = harness.layout.pointee.bytesAboveThreadPointer

    let (result, installed, handles) = runPublication(
      installer: &installer, process: &owner.process, closure: &closure,
      slots: opened.slots, order: opened.order, starts: opened.starts,
      moduleRecords: owner.moduleRecords)

    XCTAssertEqual(result, .adoptionRefused(.full))
    XCTAssertEqual(owner.process.count, 0)
    XCTAssertTrue(installed.allSatisfy { $0 == nil })
    XCTAssertTrue(handles.allSatisfy { $0 == nil })
    XCTAssertEqual(installer.openCount, 0)
    XCTAssertFalse(harness.layout.pointee.hasSurplus)
    XCTAssertEqual(harness.layout.pointee.bytesBelowThreadPointer, tlsBelowBefore)
    XCTAssertEqual(harness.layout.pointee.bytesAboveThreadPointer, tlsAboveBefore)
    XCTAssertEqual(owner.moduleState("aaa"), .absent)
    XCTAssertEqual(owner.moduleState("bbb"), .absent)
    let places = harness.provider.events.compactMap { event -> UInt64? in
      if case .place(let base) = event { return base }
      return nil
    }
    let unplaces = harness.provider.events.compactMap { event -> UInt64? in
      if case .unplace(let base) = event { return base }
      return nil
    }
    XCTAssertEqual(places.count, 2)
    XCTAssertEqual(unplaces, Array(places.reversed()))
    let giveBacks = harness.provider.events.compactMap { event -> UInt64? in
      if case .giveBack(let token) = event { return token }
      return nil
    }
    XCTAssertEqual(giveBacks.sorted(), [1, 2])
  }

  // The process's table is private state, so the pinned record witness the
  // composed edge receives is not merely convention. A foreign buffer is
  // malformed input before even publication scratch is written; because no
  // ownership transferred, the caller's two opens remain its own to close.
  func testAForeignModuleBackingWitnessIsInvalidBeforeAnyBatchWork() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let owner = PublicationProcess(images: 4, registrations: 2)
    let foreignRecords = UnsafeMutableBufferPointer<ImageModuleRecord>.allocate(capacity: 2)
    foreignRecords.initialize(repeating: ImageModuleRecord())
    defer { foreignRecords.deallocate() }
    let eventsBefore = harness.provider.events.count

    let (result, installed, handles) = runPublication(
      installer: &installer, process: &owner.process, closure: &closure,
      slots: opened.slots, order: opened.order, starts: opened.starts,
      moduleRecords: foreignRecords)

    XCTAssertEqual(result, .invalid)
    XCTAssertEqual(owner.process.count, 0)
    XCTAssertTrue(installed.allSatisfy { $0 == nil })
    XCTAssertTrue(handles.allSatisfy { $0 == nil })
    XCTAssertEqual(harness.provider.events.count, eventsBefore)
    XCTAssertEqual(installer.openCount, 2)
    installer.close(opened.slots[0])
    installer.close(opened.slots[1])
  }

  // The publication context is not an independent choice: binder evidence,
  // TLS completion and adoption must all belong to the same thread edge.
  func testAMismatchedInitializerContextIsInvalidBeforeAnyBatchWork() throws {
    guard let harness = Harness() else { throw XCTSkip("harness does not build") }
    var installer = harness.installer()
    guard
      let opened = openedClosure(harness, installer: &installer)
    else { throw XCTSkip("closure fixtures do not build") }
    var closure = opened.closure
    let owner = PublicationProcess(images: 4, registrations: 2)
    let eventsBefore = harness.provider.events.count

    let (result, installed, handles) = runPublication(
      installer: &installer, process: &owner.process, closure: &closure,
      slots: opened.slots, order: opened.order, starts: opened.starts,
      moduleRecords: owner.moduleRecords, context: .loadingThread)

    XCTAssertEqual(result, .invalid)
    XCTAssertEqual(owner.process.count, 0)
    XCTAssertTrue(installed.allSatisfy { $0 == nil })
    XCTAssertTrue(handles.allSatisfy { $0 == nil })
    XCTAssertEqual(harness.provider.events.count, eventsBefore)
    XCTAssertEqual(installer.openCount, 2)
    installer.close(opened.slots[0])
    installer.close(opened.slots[1])
  }
}
