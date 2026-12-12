@testable import TarwinLoader
import XCTest

// The images of a process loaded in turn (Tarwin.md section 7.2 steps 3 to
// 5): a framework is loaded before the image that imports it, an image the
// process has is not loaded again, one refusal leaves nothing of the load,
// and initializers come out in load order, each image's by priority.

/// An image whose only content is a `.tirinit` section over two tagged x64
/// entries, at image offsets 0x10 and 0x20.
private func initializerImage(_ records: [(entry: UInt64, priority: UInt16, index: UInt32)])
  -> [UInt8]
{
  var names: [UInt8] = [0]
  func name(_ text: String) -> UInt64 {
    defer { names += Array(text.utf8) + [0] }
    return UInt64(names.count)
  }
  let text = name(".text")
  let initializers = name(".tirinit")
  let strings = name(".shstrtab")
  let initializerBytes = 16 + records.count * 20
  func aligned8(_ value: Int) -> Int { (value + 7) & ~7 }
  let namesAt = aligned8(0x2000 + initializerBytes)
  let tableAt = aligned8(namesAt + names.count)
  var file = [UInt8](repeating: 0, count: tableAt + 4 * 64)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(ElfMachine.x64), 18, 2)
  put(1, 20, 4)
  put(64, 32, 8)
  put(UInt64(tableAt), 40, 8)
  put(64, 52, 2)
  put(56, 54, 2)
  put(1, 56, 2)
  put(64, 58, 2)
  put(records.isEmpty ? 3 : 4, 60, 2)
  put(records.isEmpty ? 2 : 3, 62, 2)
  put(1, 64, 4)
  put(5, 68, 4)
  put(0x1000, 72, 8)
  put(0x100, 96, 8)
  put(0x100, 104, 8)
  put(0x1000, 112, 8)
  for (rva, tag) in [(0x10, initializerTag(0x10)), (0x20, initializerTag(0x20))] {
    let at = 0x1000 + rva
    file[at - 5] = 0xb8
    put(UInt64(tag), at - 4, 4)
    put(0xfa1e_0ff3, at, 4)
  }
  put(0x494e_4954, 0x2000, 4)
  put(1, 0x2004, 2)
  put(UInt64(records.count), 0x2008, 4)
  for (index, record) in records.enumerated() {
    let at = 0x2010 + index * 20
    put(record.entry, at, 8)
    put(UInt64(initializerTag(Int(record.entry))), at + 8, 4)
    put(UInt64(record.priority), at + 12, 2)
    put(UInt64(record.index), at + 16, 4)
  }
  func section(_ index: Int, _ name: UInt64, _ type: UInt64, _ flags: UInt64, _ offset: Int,
    _ size: Int)
  {
    let at = tableAt + index * 64
    put(name, at, 4)
    put(type, at + 4, 4)
    put(flags, at + 8, 8)
    put(UInt64(offset), at + 24, 8)
    put(UInt64(size), at + 32, 8)
  }
  file[namesAt..<(namesAt + names.count)] = names[...]
  section(1, text, 1, 6, 0x1000, 0x100)
  if records.isEmpty {
    section(2, strings, 3, 0, namesAt, names.count)
  } else {
    section(2, initializers, 1, 0, 0x2000, initializerBytes)
    section(3, strings, 3, 0, namesAt, names.count)
  }
  return file
}

private func initializerTag(_ rva: Int) -> UInt32 { 0x1111_0000 | UInt32(rva) }

/// What a test says of one image.
struct SetImage {
  var name: String
  var exports: [FrameworkExport] = []
  var imports: [TestImport] = []
  var initializers: [(entry: UInt64, priority: UInt16, index: UInt32)] = []
  /// The name the opened framework carries, when not the one asked for.
  var carries: String? = nil
  var refused: LoaderAdmissionRefusal? = nil
  var executable = false
}

private func pin(_ bytes: [UInt8]) -> UnsafeMutableRawBufferPointer {
  let made = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count, alignment: 8)
  made.copyBytes(from: bytes)
  return made
}

/// The kernel's side for the tests: a catalog of frameworks by name, a
/// record of every call, and bases given out one span apart.
final class SetInstaller: ProcessImageInstaller {
  typealias Image = Int

  struct Pinned {
    var described: SetImage
    var framework: FrameworkImage
    var exports: PinnedExports
    var section: UnsafeMutableRawBufferPointer
    var name: UnsafeMutableRawBufferPointer
    var initializerFile: UnsafeMutableRawBufferPointer
    var initializerFileOwned = true
    var addresses: UnsafeMutableBufferPointer<UInt64>
  }

  static let span: UInt64 = 0x10_0000
  private(set) var images: [Pinned] = []
  private var byName: [String: Int] = [:]
  var log: [String] = []
  var refusesInstall: Set<String> = []
  var finishLoadSucceeds = true
  var systemCallRangeForExecutables = false
  var context = ImageInitializerContext.processMainThread
  private(set) var bases: [Int: UInt64] = [:]
  private(set) var bound: [Int: [UInt64]] = [:]
  private var nextBase: UInt64 = 0x1_0000_0000

  deinit {
    for image in images {
      image.section.deallocate()
      image.name.deallocate()
      if image.initializerFileOwned { image.initializerFile.deallocate() }
      image.addresses.deallocate()
    }
  }

  @discardableResult
  func add(_ image: SetImage) -> Int {
    let framework = FrameworkImage(exports: image.exports)
    let addresses = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: image.imports.count)
    addresses.initialize(repeating: 0xdead)
    images.append(
      Pinned(
        described: image, framework: framework, exports: PinnedExports(framework),
        section: pin(importSection(image.imports)),
        name: pin(image.executable ? [] : Array((image.carries ?? image.name).utf8)),
        initializerFile: pin(initializerImage(image.initializers)), addresses: addresses))
    byName[image.name] = images.count - 1
    return images.count - 1
  }

  /// Move the image's initializer backing into caller-supplied memory whose
  /// lifetime the installer does not own. Tests use this only to prove that
  /// publication refuses backing overlapping process-owned records.
  func placeInitializerFile(_ image: Int, in target: UnsafeMutableRawBufferPointer) {
    let bytes = initializerImage(images[image].described.initializers)
    precondition(target.count == bytes.count)
    target.copyBytes(from: bytes)
    if images[image].initializerFileOwned { images[image].initializerFile.deallocate() }
    images[image].initializerFile = target
    images[image].initializerFileOwned = false
  }

  /// Run `body` with the image's import-address storage moved into
  /// caller-supplied memory, restoring the owned buffer afterwards. Tests
  /// use this only to prove that resolution refuses backing overlapping
  /// process-owned records before writing one import word.
  func withImportAddresses<R>(
    _ image: Int, in target: UnsafeMutableBufferPointer<UInt64>, _ body: () -> R
  ) -> R {
    precondition(target.count == images[image].addresses.count)
    let original = images[image].addresses
    images[image].addresses = target
    defer { images[image].addresses = original }
    return body()
  }

  func records(_ image: Int) -> ProcessImageRecords {
    let pinned = images[image]
    let section = UnsafeRawBufferPointer(pinned.section)
    return ProcessImageRecords(
      directory: inspectLoaderRecords(section, addressLimit: 1 << 32)!, section: section,
      name: UnsafeRawBufferPointer(pinned.name))
  }

  func index(_ name: String) -> Int { byName[name]! }
  func base(_ name: String) -> UInt64? { bases[index(name)] }
  func export(_ module: String, _ symbol: String) -> UInt64 {
    bases[index(module)]! + images[index(module)].framework.addresses[symbol]!
  }
  func calls(_ verb: String) -> [String] {
    log.filter { $0.hasPrefix(verb + " ") }.map { String($0.dropFirst(verb.count + 1)) }
  }

  func open(module: UnsafeRawBufferPointer) -> ProcessImageOpen<Int> {
    let name = String(decoding: module, as: UTF8.self)
    guard let image = byName[name] else {
      log.append("miss \(name)")
      return .missing
    }
    if let refusal = images[image].described.refused { return .refused(refusal) }
    log.append("open \(name)")
    return .opened(image, records(image))
  }

  func importAddresses(of image: Int) -> UnsafeMutableBufferPointer<UInt64>? {
    images[image].addresses
  }

  func finishLoad(context: ImageInitializerContext) -> Bool { finishLoadSucceeds }

  func install(_ image: Int, imports: UnsafeBufferPointer<UInt64>) -> ProcessImageInstalled? {
    let pinned = images[image]
    guard !refusesInstall.contains(pinned.described.name) else { return nil }
    let file = UnsafeRawBufferPointer(pinned.initializerFile)
    let inspected = InspectedImage(
      entry: 0, notes: ImageNotes(), programHeaders: 64..<120, loaderRecords: nil)
    guard
      let plan = inspectImageInitializers(
        inspected, file: file, machine: ElfMachine.x64, context: context)
    else { return nil }
    let base = nextBase
    nextBase += 2 * Self.span
    bases[image] = base
    bound[image] = Array(imports)
    log.append("install \(pinned.described.name)")
    return ProcessImageInstalled(
      placement: placed(base, span: Self.span),
      exports: pinned.described.executable ? nil : pinned.exports.index,
      registration: ImageLoadRegistration(
        exceptionTables: ImageExceptionTables(
          trap: nil, unwindIndex: nil, unwindFrame: nil, lsda: nil),
        initializers: plan,
        systemCallRange: pinned.described.executable && systemCallRangeForExecutables
          ? (base + 0x1000)..<(base + 0x1100) : nil,
        gpuEntryCount: 0))
  }

  func remove(_ image: Int) {
    bases[image] = nil
    log.append("remove \(images[image].described.name)")
  }

  func close(_ image: Int) {
    log.append("close \(images[image].described.name)")
  }
}

/// A process's image set over storage pinned for the test.
final class SetProcess {
  let entries: UnsafeMutableBufferPointer<ProcessImageEntry<Int>?>
  let frames: UnsafeMutableBufferPointer<ProcessImageFrame<Int>?>
  let modules: UnsafeMutableBufferPointer<ImageModuleRecord>
  let registrations: UnsafeMutableBufferPointer<ProcessImageRecord>
  var loaded: ProcessImageSet<SetInstaller>
  var installer = SetInstaller()

  init(images: Int = 16, depth: Int = 8, registrations registrationsCapacity: Int? = nil) {
    entries = .allocate(capacity: images)
    frames = .allocate(capacity: depth)
    modules = .allocate(capacity: images)
    modules.initialize(repeating: ImageModuleRecord())
    registrations = .allocate(capacity: registrationsCapacity ?? images)
    registrations.initialize(repeating: ProcessImageRecord())
    guard
      let made = ProcessImageSet<SetInstaller>(
        entries: entries, frames: frames, modules: modules, registrations: registrations)
    else { fatalError("test process storage overlaps") }
    loaded = made
  }

  deinit {
    entries.deallocate()
    frames.deallocate()
    modules.deallocate()
    registrations.deallocate()
  }

  func load(_ name: String, on context: ImageInitializerContext = .processMainThread)
    -> ProcessImageSetLoad
  {
    installer.context = context
    let image = installer.index(name)
    return loaded.load(
      image, records: installer.records(image), context: context, installer: &installer)
  }

  func state(_ name: String) -> ImageModuleState {
    Array(name.utf8).withUnsafeBytes { loaded.modules.state(of: $0) }
  }

  /// Every initializer `context` is given, as (image name, priority).
  func initializers(on context: ImageInitializerContext) -> (
    run: [String], last: ProcessImageInitializerStep
  ) {
    var run: [String] = []
    while true {
      let step = loaded.nextInitializer(on: context)
      guard case .run(let made) = step else { return (run, step) }
      let image = loaded.image(at: made.image)!
      let offset = made.address - loaded.base(of: made.image)!
      XCTAssertEqual(made.typeTag, initializerTag(Int(offset)))
      run.append("\(installer.images[image].described.name):\(made.priority)")
    }
  }

  /// True when nothing of any load is left in the process.
  var isEmpty: Bool {
    loaded.count == 0 && loaded.modules.count == 0 && loaded.tables.count == 0
      && installer.bases.isEmpty
  }
}

private func function(_ name: String) -> FrameworkExport {
  FrameworkExport(name: name, tag: 0x0abc_0001)
}

private func call(_ module: String, _ symbol: String, tag: UInt32 = 0x0abc_0001) -> TestImport {
  TestImport(module: module, symbol: symbol, tag: tag, uuid: nil)
}

final class ProcessImageSetTests: XCTestCase {
  func testOverlappingPinnedStorageIsNotAProcessImageSet() {
    let bytes = max(
      MemoryLayout<ProcessImageEntry<Int>?>.stride, MemoryLayout<ImageModuleRecord>.stride)
    let shared = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    shared.initializeMemory(as: UInt8.self, repeating: 0xaa, count: bytes)
    defer { shared.deallocate() }
    let entries = UnsafeMutableBufferPointer<ProcessImageEntry<Int>?>(
      start: shared.assumingMemoryBound(to: ProcessImageEntry<Int>?.self), count: 1)
    let modules = UnsafeMutableBufferPointer<ImageModuleRecord>(
      start: shared.assumingMemoryBound(to: ImageModuleRecord.self), count: 1)
    let frames = UnsafeMutableBufferPointer<ProcessImageFrame<Int>?>.allocate(capacity: 1)
    let registrations = UnsafeMutableBufferPointer<ProcessImageRecord>.allocate(capacity: 1)
    registrations.initialize(repeating: ProcessImageRecord())
    defer {
      frames.deallocate()
      registrations.deinitialize()
      registrations.deallocate()
    }

    if let invalid = ProcessImageSet<SetInstaller>(
      entries: entries, frames: frames, modules: modules, registrations: registrations)
    {
      XCTFail("overlapping pinned process storage made an image set")
      _ = invalid.count
    }
    XCTAssertEqual(shared.load(as: UInt8.self), 0xaa)
  }

  func testOpenedRecordsOverlappingProcessStorageAreInvalidBeforeTheFirstFrame() {
    let process = SetProcess()
    var installer = process.installer
    installer.add(SetImage(name: "app", executable: true))
    let image = installer.index("app")

    // A valid empty `.tirload`, held where the process's entry records live.
    // Before the ownership proof this can be walked and published even though
    // that publication rewrites the bytes the scan borrowed.
    let wire = importSection([])
    let byteCount = process.entries.count * MemoryLayout<ProcessImageEntry<Int>?>.stride
    XCTAssertGreaterThanOrEqual(byteCount, wire.count)
    let storage = UnsafeMutableRawBufferPointer(
      start: process.entries.baseAddress, count: byteCount)
    storage.copyBytes(from: wire)
    let section = UnsafeRawBufferPointer(start: storage.baseAddress, count: wire.count)
    guard let directory = inspectLoaderRecords(section, addressLimit: 1 << 32) else {
      return XCTFail("overlapping records were malformed")
    }
    let records = ProcessImageRecords(
      directory: directory, section: section, name: UnsafeRawBufferPointer(start: nil, count: 0))
    XCTAssertEqual(
      process.loaded.load(
        image, records: records, context: .processMainThread, installer: &installer),
      .refused(.invalid))
    XCTAssertEqual(installer.calls("close"), ["app"])
    XCTAssertTrue(process.isEmpty)
  }

  func testInitializerBackingOverlappingProcessStorageIsInvalidBeforePublication() {
    let process = SetProcess(images: 400)
    var installer = process.installer
    installer.add(SetImage(
      name: "app", initializers: [(entry: 0x10, priority: 1, index: 0)], executable: true))
    let image = installer.index("app")
    let bytes = initializerImage([(entry: 0x10, priority: 1, index: 0)])
    let byteCount = process.entries.count * MemoryLayout<ProcessImageEntry<Int>?>.stride
    precondition(byteCount >= bytes.count)
    let backing = UnsafeMutableRawBufferPointer(
      start: process.entries.baseAddress, count: bytes.count)
    installer.placeInitializerFile(image, in: backing)
    XCTAssertEqual(
      process.loaded.load(
        image, records: installer.records(image), context: .processMainThread,
        installer: &installer),
      .refused(.invalid))
    XCTAssertEqual(installer.calls("remove"), ["app"])
    XCTAssertEqual(installer.calls("close"), ["app"])
    XCTAssertTrue(process.isEmpty)
  }

  func testAFrameworkIsLoadedBeforeTheImageThatImportsItAndBoundAtItsAddress() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "app", imports: [call("ui", "draw")], executable: true))
    installer.add(
      SetImage(name: "ui", exports: [function("draw")], imports: [call("core", "alloc")]))
    installer.add(SetImage(name: "core", exports: [function("alloc"), function("free")]))

    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 3))
    XCTAssertEqual(installer.calls("install"), ["core", "ui", "app"])
    // Each image was bound against where its framework is in this process.
    XCTAssertEqual(installer.bound[installer.index("app")], [installer.export("ui", "draw")])
    XCTAssertEqual(installer.bound[installer.index("ui")], [installer.export("core", "alloc")])
    XCTAssertEqual(process.state("ui"), .loaded(base: installer.base("ui")!))
    XCTAssertEqual(process.state("core"), .loaded(base: installer.base("core")!))
    // The executable is nobody's module.
    XCTAssertEqual(process.state("app"), .absent)
    XCTAssertEqual(process.loaded.tables.count, 3)
    XCTAssertEqual(process.loaded.base(of: 2), installer.base("app"))
  }

  func testAFrameworkTwoImagesImportIsLoadedOnce() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(
      SetImage(
        name: "app", imports: [call("a", "fa"), call("b", "fb"), call("a", "fa")],
        executable: true))
    installer.add(SetImage(name: "a", exports: [function("fa")], imports: [call("c", "fc")]))
    installer.add(SetImage(name: "b", exports: [function("fb")], imports: [call("c", "fc")]))
    installer.add(SetImage(name: "c", exports: [function("fc")]))

    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 4))
    XCTAssertEqual(installer.calls("open").sorted(), ["a", "b", "c"])
    XCTAssertEqual(installer.calls("install"), ["c", "a", "b", "app"])
    let shared = installer.export("c", "fc")
    XCTAssertEqual(installer.bound[installer.index("a")], [shared])
    XCTAssertEqual(installer.bound[installer.index("b")], [shared])
  }

  func testALaterLoadBindsAgainstWhatTheProcessHasWithoutOpeningItAgain() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "app", imports: [call("core", "alloc")], executable: true))
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    installer.add(
      SetImage(
        name: "plugin", exports: [function("run")],
        imports: [call("core", "alloc"), call("extra", "more")]))
    installer.add(SetImage(name: "extra", exports: [function("more")]))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 2))
    installer.log = []

    XCTAssertEqual(process.load("plugin", on: .loadingThread), .loaded(first: 2, count: 2))
    XCTAssertEqual(installer.calls("open"), ["extra"])
    XCTAssertEqual(installer.calls("install"), ["extra", "plugin"])
    XCTAssertEqual(
      installer.bound[installer.index("plugin")],
      [installer.export("core", "alloc"), installer.export("extra", "more")])
    // A module of a name the process has is not loaded a second time.
    XCTAssertEqual(process.load("plugin", on: .loadingThread), .refused(.alreadyLoaded))
    XCTAssertEqual(process.loaded.count, 4)
    XCTAssertEqual(process.state("plugin"), .loaded(base: installer.base("plugin")!))
  }

  func testAnImportCycleIsRefusedAndLeavesNothing() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "app", imports: [call("a", "fa")], executable: true))
    installer.add(SetImage(name: "a", exports: [function("fa")], imports: [call("b", "fb")]))
    installer.add(SetImage(name: "b", exports: [function("fb")], imports: [call("a", "fa")]))

    XCTAssertEqual(process.load("app"), .refused(.cyclic))
    XCTAssertTrue(process.isEmpty)
    XCTAssertEqual(installer.calls("install"), [])
    XCTAssertEqual(installer.calls("close").sorted(), ["a", "app", "b"])
    XCTAssertEqual(process.state("a"), .absent)

    // A framework that imports itself has no order either.
    installer.add(SetImage(name: "self", exports: [function("f")], imports: [call("self", "f")]))
    XCTAssertEqual(process.load("self", on: .loadingThread), .refused(.cyclic))
    XCTAssertTrue(process.isEmpty)
  }

  func testARefusalRemovesWhatTheLoadInstalledNewestFirstAndClosesEveryImageOnce() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(
      SetImage(
        name: "app", imports: [call("ui", "draw"), call("absent", "f")], executable: true))
    installer.add(
      SetImage(name: "ui", exports: [function("draw")], imports: [call("core", "alloc")]))
    installer.add(SetImage(name: "core", exports: [function("alloc")]))

    let load = process.load("app")
    XCTAssertEqual(load, .refused(.moduleMissing))
    guard case .refused(let refusal) = load else { return }
    XCTAssertEqual(refusal.runtimeReport, LoaderRuntimeReport(family: .tir, number: 200))
    XCTAssertEqual(installer.calls("install"), ["core", "ui"])
    XCTAssertEqual(installer.calls("remove"), ["ui", "core"])
    XCTAssertEqual(installer.calls("close").sorted(), ["app", "core", "ui"])
    XCTAssertTrue(process.isEmpty)

    // The process is as it was: the same load succeeds once the framework
    // exists.
    installer.add(SetImage(name: "absent", exports: [function("f")]))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 4))
  }

  func testARefusedLoadLeavesEarlierLoadsAsTheyWere() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "app", imports: [call("core", "alloc")], executable: true))
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    installer.add(
      SetImage(
        name: "plugin", exports: [function("run")],
        imports: [call("extra", "more"), call("core", "nothing")]))
    installer.add(SetImage(name: "extra", exports: [function("more")]))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 2))
    let core = installer.base("core")

    XCTAssertEqual(
      process.load("plugin", on: .loadingThread),
      .refused(.link(ImageLinkFailure(index: 1, cause: .symbolMissing))))
    XCTAssertEqual(process.loaded.count, 2)
    XCTAssertEqual(process.loaded.modules.count, 1)
    XCTAssertEqual(process.loaded.tables.count, 2)
    XCTAssertEqual(process.state("core"), .loaded(base: core!))
    XCTAssertEqual(process.state("extra"), .absent)
    XCTAssertEqual(process.state("plugin"), .absent)
    XCTAssertNil(installer.base("extra"))
    XCTAssertNotNil(installer.base("app"))
  }

  func testAnImportThatDoesNotMatchItsExportRefusesTheLoad() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(
      SetImage(name: "app", imports: [call("core", "alloc", tag: 0x0abc_0002)], executable: true))
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    let load = process.load("app")
    XCTAssertEqual(load, .refused(.link(ImageLinkFailure(index: 0, cause: .tagMismatch))))
    if case .refused(let refusal) = load {
      XCTAssertEqual(refusal.runtimeReport, LoaderRuntimeReport(family: .tir, number: 200))
    }
    XCTAssertTrue(process.isEmpty)
  }

  func testImportAddressesOverlappingProcessStorageAreInvalidBeforeResolution() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(
      SetImage(name: "app", imports: [call("core", "alloc")], executable: true))
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    let image = installer.index("app")

    // Resolution writes the import words while it walks the module table.
    // A buffer overlapping the process's pinned registration records would
    // let that write rewrite the very tables publication mutates, so the
    // refusal must come before resolution rather than after the corruption.
    let overlapping = UnsafeMutableBufferPointer<UInt64>(
      start: UnsafeMutableRawPointer(process.registrations.baseAddress!)
        .assumingMemoryBound(to: UInt64.self),
      count: installer.images[image].addresses.count)
    let load = installer.withImportAddresses(image, in: overlapping) { process.load("app") }
    XCTAssertEqual(load, .refused(.invalid))
    XCTAssertTrue(process.isEmpty)
  }

  func testAFrameworkRefusedAdmissionRefusesTheImageThatNeedsIt() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(
      SetImage(name: "app", imports: [call("ok", "f"), call("old", "g")], executable: true))
    installer.add(SetImage(name: "ok", exports: [function("f")]))
    installer.add(
      SetImage(name: "old", exports: [function("g")], refused: .builtForAnotherTrain))
    let load = process.load("app")
    XCTAssertEqual(load, .refused(.admission(.builtForAnotherTrain)))
    if case .refused(let refusal) = load {
      XCTAssertEqual(refusal.runtimeReport, LoaderAdmissionRefusal.builtForAnotherTrain.runtimeReport)
    }
    XCTAssertTrue(process.isEmpty)
    XCTAssertEqual(installer.calls("close").sorted(), ["app", "ok"])
  }

  func testAFrameworkThatCarriesAnotherNameIsNotBoundUnderTheNameAsked() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "app", imports: [call("ui", "draw")], executable: true))
    installer.add(SetImage(name: "ui", exports: [function("draw")], carries: "other"))
    XCTAssertEqual(process.load("app"), .refused(.misnamed))
    XCTAssertTrue(process.isEmpty)
    XCTAssertEqual(installer.calls("close").sorted(), ["app", "ui"])
  }

  func testAnInstallerRefusalUndoesTheLoad() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "app", imports: [call("ui", "draw")], executable: true))
    installer.add(
      SetImage(name: "ui", exports: [function("draw")], imports: [call("core", "alloc")]))
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    installer.refusesInstall = ["ui"]
    XCTAssertEqual(process.load("app"), .refused(.install))
    XCTAssertEqual(installer.calls("remove"), ["core"])
    XCTAssertEqual(installer.calls("close").sorted(), ["app", "core", "ui"])
    XCTAssertTrue(process.isEmpty)
  }

  func testAFinishRefusalAfterEveryInstallUndoesTheWholeLoadBeforeInitializers() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "app", imports: [call("ui", "draw")], executable: true))
    installer.add(SetImage(name: "ui", exports: [function("draw")]))
    installer.finishLoadSucceeds = false
    XCTAssertEqual(process.load("app"), .refused(.install))
    // Both installed images leave dependent before dependency, although the
    // refusal came only after both installs and registrations completed.
    XCTAssertEqual(installer.calls("remove"), ["app", "ui"])
    XCTAssertEqual(installer.calls("close").sorted(), ["app", "ui"])
    XCTAssertTrue(process.isEmpty)
    XCTAssertEqual(process.initializers(on: .processMainThread).last, .done)

    installer.finishLoadSucceeds = true
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 2))
  }

  func testStorageBoundsTheChainAndTheImagesAndARefusalForItLeavesNothing() {
    func chain(_ process: SetProcess, length: Int) {
      process.installer.add(SetImage(name: "app", imports: [call("f0", "f")], executable: true))
      for link in 0..<length {
        process.installer.add(
          SetImage(
            name: "f\(link)", exports: [function("f")],
            imports: link + 1 < length ? [call("f\(link + 1)", "f")] : []))
      }
    }
    // Five images in a chain need five frames.
    let shallow = SetProcess(images: 16, depth: 4)
    chain(shallow, length: 4)
    XCTAssertEqual(shallow.load("app"), .refused(.tooDeep))
    XCTAssertTrue(shallow.isEmpty)
    XCTAssertEqual(shallow.installer.calls("close").count, shallow.installer.calls("open").count + 1)

    let small = SetProcess(images: 4, depth: 8)
    chain(small, length: 4)
    XCTAssertEqual(small.load("app"), .refused(.full))
    XCTAssertTrue(small.isEmpty)

    let enough = SetProcess(images: 5, depth: 5)
    chain(enough, length: 4)
    XCTAssertEqual(enough.load("app"), .loaded(first: 0, count: 5))
  }

  func testInitializersRunInLoadOrderEachImageByPriority() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(
      SetImage(
        name: "app", imports: [call("ui", "draw")],
        initializers: [(0x10, 0, 3)], executable: true))
    installer.add(
      SetImage(
        name: "ui", exports: [function("draw")], imports: [call("core", "alloc")],
        initializers: [(0x20, 1, 9), (0x10, 7, 2)]))
    installer.add(
      SetImage(name: "core", exports: [function("alloc")], initializers: [(0x10, 5, 1)]))
    installer.add(SetImage(name: "quiet", exports: [function("q")]))
    installer.add(
      SetImage(
        name: "plugin", exports: [function("run")],
        imports: [call("quiet", "q"), call("core", "alloc")], initializers: [(0x20, 2, 4)]))

    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 3))
    // Another thread asking during the process's start waits for it.
    XCTAssertEqual(process.loaded.nextInitializer(on: .loadingThread), .waits)
    let start = process.initializers(on: .processMainThread)
    XCTAssertEqual(start.run, ["core:5", "ui:1", "ui:7", "app:0"])
    XCTAssertEqual(start.last, .done)
    XCTAssertEqual(process.loaded.nextInitializer(on: .loadingThread), .done)

    // An image loaded later runs its initializers on the thread that loaded
    // it; what ran at the start does not run again.
    XCTAssertEqual(process.load("plugin", on: .loadingThread), .loaded(first: 3, count: 2))
    XCTAssertEqual(process.loaded.nextInitializer(on: .processMainThread), .waits)
    let later = process.initializers(on: .loadingThread)
    XCTAssertEqual(later.run, ["plugin:2"])
    XCTAssertEqual(later.last, .done)
    XCTAssertEqual(process.loaded.nextInitializer(on: .processMainThread), .done)
  }

  func testTheInitializerDriverInvokesInOrderAndNeverConsumesARefusal() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(
      SetImage(
        name: "app", imports: [call("ui", "draw")],
        initializers: [(0x10, 0, 3)], executable: true))
    installer.add(
      SetImage(
        name: "ui", exports: [function("draw")], imports: [call("core", "alloc")],
        initializers: [(0x20, 1, 9), (0x10, 7, 2)]))
    installer.add(
      SetImage(name: "core", exports: [function("alloc")], initializers: [(0x10, 5, 1)]))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 3))

    // A thread-machine refusal before invocation leaves exactly the same
    // initializer first. It must not be skipped or reordered.
    guard case .run(let first) = process.loaded.peekInitializer(on: .processMainThread)
    else { return XCTFail("no startup initializer") }
    XCTAssertEqual(first.priority, 5)
    var attempted: [UInt16] = []
    let refused = process.loaded.runInitializers(on: .processMainThread) { initializer in
      attempted.append(initializer.priority)
      return false
    }
    XCTAssertEqual(refused, .notInvoked(initializer: first, ran: 0))
    XCTAssertEqual(attempted, [5])
    XCTAssertEqual(process.loaded.peekInitializer(on: .processMainThread), .run(first))

    // Once invocation succeeds the driver consumes exactly the peeked record
    // and the sequence is dependency order, then priority order within each
    // image.
    var ran: [UInt16] = []
    let completed = process.loaded.runInitializers(on: .processMainThread) { initializer in
      ran.append(initializer.priority)
      return true
    }
    XCTAssertEqual(completed, .completed(ran: 4))
    XCTAssertEqual(ran, [5, 1, 7, 0])
    XCTAssertEqual(process.loaded.peekInitializer(on: .processMainThread), .done)
  }

  func testConsumingAnythingButThePeekedInitializerIsRefused() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(
      SetImage(name: "app", initializers: [(0x10, 0, 1), (0x20, 1, 2)], executable: true))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 1))
    guard case .run(let first) = process.loaded.peekInitializer(on: .processMainThread)
    else { return XCTFail("no initializer") }
    let other = ProcessImageInitializer(
      address: first.address + 0x10, typeTag: first.typeTag, priority: first.priority,
      functionIndex: first.functionIndex, image: first.image)
    XCTAssertFalse(process.loaded.consumeInitializer(other, on: .processMainThread))
    XCTAssertEqual(process.loaded.peekInitializer(on: .processMainThread), .run(first))
    XCTAssertTrue(process.loaded.consumeInitializer(first, on: .processMainThread))
    XCTAssertNotEqual(process.loaded.peekInitializer(on: .processMainThread), .run(first))
  }

  func testARefusedLoadGivesOutNoInitializer() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(
      SetImage(
        name: "app", imports: [call("core", "alloc"), call("absent", "f")],
        initializers: [(0x10, 0, 1)], executable: true))
    installer.add(
      SetImage(name: "core", exports: [function("alloc")], initializers: [(0x10, 0, 1)]))
    XCTAssertEqual(process.load("app"), .refused(.moduleMissing))
    XCTAssertEqual(process.loaded.nextInitializer(on: .processMainThread), .done)
  }

  func testTheEndOfTheProcessRemovesEveryImageNewestFirst() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "app", imports: [call("ui", "draw")], executable: true))
    installer.add(
      SetImage(name: "ui", exports: [function("draw")], imports: [call("core", "alloc")]))
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 3))
    installer.log = []
    process.loaded.unloadAll(installer: &process.installer)
    XCTAssertEqual(installer.calls("remove"), ["app", "ui", "core"])
    XCTAssertEqual(installer.calls("close"), ["app", "ui", "core"])
    XCTAssertTrue(process.isEmpty)
    XCTAssertEqual(process.loaded.nextInitializer(on: .processMainThread), .done)
  }
}

// Scale: a load reads the images it adds, not the ones the process has.

private func bestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

final class ProcessImageSetBenchmarkTests: XCTestCase {
  /// The cost of loading one plugin with eight frameworks of its own into a
  /// process that already holds `loaded` frameworks, all of which the
  /// plugin imports from.
  private func pluginLoadCost(loaded: Int) throws -> UInt64 {
    let rounds = 5
    let process = SetProcess(images: loaded + 1 + rounds * 9, depth: 8)
    let installer = process.installer
    installer.add(
      SetImage(
        name: "app", imports: (0..<loaded).map { call("held\($0)", "f") }, executable: true))
    for index in 0..<loaded {
      installer.add(SetImage(name: "held\(index)", exports: [function("f")]))
    }
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: loaded + 1))
    for round in 0..<rounds {
      let own = (0..<8).map { "own\(round)_\($0)" }
      for name in own { installer.add(SetImage(name: name, exports: [function("f")])) }
      // Sixty-four imports from frameworks the process has, spread over them.
      let held = (0..<64).map { call("held\($0 * (loaded / 64))", "f") }
      installer.add(
        SetImage(
          name: "plugin\(round)", exports: [function("run")],
          imports: held + own.map { call($0, "f") }))
    }
    installer.log = []
    var round = 0
    let cost = bestOf(rounds) {
      XCTAssertEqual(
        process.load("plugin\(round)", on: .loadingThread),
        .loaded(first: loaded + 1 + round * 9, count: 9))
      round += 1
    }
    // Only the plugin's own frameworks were opened.
    XCTAssertEqual(installer.calls("open").count, rounds * 8)
    XCTAssertEqual(installer.calls("install").count, rounds * 9)
    return cost
  }

  func testALoadCostsTheImagesItAddsNotTheImagesTheProcessHas() throws {
    let few = try pluginLoadCost(loaded: 64)
    let many = try pluginLoadCost(loaded: 4_096)
    // Sixty-four times the images held: reading them again would cost
    // sixty-four times as much. What grows is the depth of two binary
    // searches and the records moved to keep two tables sorted.
    XCTAssertLessThan(many, few * 8, "64 held: \(few) ns, 4,096 held: \(many) ns")
  }

  func testLoadingAProcessIsNearLinearInItsFrameworks() throws {
    var costs: [Int: UInt64] = [:]
    for count in [256, 4_096] {
      // The fixtures are made before the clock starts: one process a run.
      let processes = (0..<3).map { _ -> SetProcess in
        let process = SetProcess(images: count + 1, depth: 8)
        process.installer.add(
          SetImage(
            name: "app", imports: (0..<count).map { call("f\($0)", "f") }, executable: true))
        for index in 0..<count {
          // Each framework imports from the one before it: already loaded.
          process.installer.add(
            SetImage(
              name: "f\(index)", exports: [function("f")],
              imports: index > 0 ? [call("f\(index - 1)", "f")] : []))
        }
        return process
      }
      var run = 0
      costs[count] = bestOf(3) {
        XCTAssertEqual(processes[run].load("app"), .loaded(first: 0, count: count + 1))
        run += 1
      }
    }
    // Sixteen times the frameworks; a walk that reread the loaded set for
    // each would cost 256 times.
    let small = try XCTUnwrap(costs[256])
    let large = try XCTUnwrap(costs[4_096])
    XCTAssertLessThan(large, small * 64, "256: \(small) ns, 4,096: \(large) ns")
  }
}

private func withPinnedArray<T, R>(_ values: [T], _ body: (UnsafeBufferPointer<T>) -> R) -> R {
  let pinned = UnsafeMutableBufferPointer<T>.allocate(capacity: values.count)
  _ = pinned.initialize(from: values)
  defer {
    pinned.deinitialize()
    pinned.deallocate()
  }
  return body(UnsafeBufferPointer(pinned))
}

private func withPinnedMutableArray<T, R>(
  _ values: [T], _ body: (UnsafeMutableBufferPointer<T>) -> R
) -> R {
  let pinned = UnsafeMutableBufferPointer<T>.allocate(capacity: values.count)
  _ = pinned.initialize(from: values)
  defer {
    pinned.deinitialize()
    pinned.deallocate()
  }
  return body(pinned)
}

final class ProcessImageSetClosureAdoptionTests: XCTestCase {
  private struct Batch {
    var images: [Int] = []
    var records: [ProcessImageRecords] = []
    var installed: [ProcessImageInstalled?] = []
    var handles: [ImageModuleHandle?] = []
  }

  /// Install test images as a finished memory batch would leave them: each
  /// module name reserved and bound in the process table at its final base,
  /// while the process set has not yet registered or committed anything.
  private func installBatch(
    _ process: SetProcess, names: [String], executable: String
  ) -> Batch {
    var batch = Batch()
    for name in names {
      let image = process.installer.index(name)
      let installed = process.installer.install(image, imports: UnsafeBufferPointer(start: nil, count: 0))!
      var handle: ImageModuleHandle? = nil
      let records = process.installer.records(image)
      if name != executable {
        var reservedHandle: ImageModuleHandle? = nil
        var bound = false
        process.loaded.mutateModulesForBatchResolution { modules in
          if case .reserved(let reserved) = modules.reserve(name: records.name) {
            reservedHandle = reserved
            bound = modules.bind(
              reserved, exports: installed.exports!, base: installed.placement.range.lowerBound
            ) == .bound
          }
        }
        guard let reserved = reservedHandle, bound else { fatalError("test module reservation failed") }
        handle = reserved
      }
      batch.images.append(image)
      batch.records.append(records)
      batch.installed.append(installed)
      batch.handles.append(handle)
    }
    return batch
  }

  private func adopt(
    _ process: SetProcess, _ batch: Batch, order: [LoaderImageLoadStep],
    context: ImageInitializerContext = .processMainThread
  ) -> ProcessImageSetLoad {
    withPinnedArray(batch.images) { images in
      withPinnedArray(batch.records) { records in
        withPinnedArray(batch.installed) { installed in
          withPinnedArray(batch.handles) { handles in
            withPinnedArray(order) { order in
              withPinnedMutableArray([UInt32](repeating: 0, count: batch.images.count)) { marks in
                process.loaded.adoptInstalledClosure(
                  images: images, records: records, installed: installed, handles: handles,
                  order: order, orderMarks: marks, context: context)
              }
            }
          }
        }
      }
    }
  }

  func testBatchAdoptionRefusesInitializerBackingOverlappingProcessStorage() {
    let process = SetProcess(images: 400)
    let installer = process.installer
    installer.add(SetImage(
      name: "app", initializers: [(entry: 0x10, priority: 1, index: 0)], executable: true))
    let image = installer.index("app")
    let bytes = initializerImage([(entry: 0x10, priority: 1, index: 0)])
    let byteCount = process.entries.count * MemoryLayout<ProcessImageEntry<Int>?>.stride
    precondition(byteCount >= bytes.count)
    let backing = UnsafeMutableRawBufferPointer(
      start: process.entries.baseAddress, count: bytes.count)
    installer.placeInitializerFile(image, in: backing)
    let batch = installBatch(process, names: ["app"], executable: "app")
    XCTAssertEqual(
      adopt(process, batch, order: [LoaderImageLoadStep(image: 0, reuseExisting: false)]),
      .refused(.invalid))
    XCTAssertEqual(process.loaded.count, 0)
    XCTAssertEqual(process.loaded.tables.count, 0)
  }

  func testBatchInstalledClosureIsRegisteredSealedAndEmittedInDependencyOrder() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")], initializers: [(0x10, 20, 0)]))
    installer.add(SetImage(name: "ui", exports: [function("draw")], initializers: [(0x20, 30, 0)]))
    installer.add(SetImage(name: "app", initializers: [(0x10, 10, 0)], executable: true))
    let batch = installBatch(process, names: ["core", "ui", "app"], executable: "app")

    XCTAssertEqual(
      adopt(process, batch, order: [
        LoaderImageLoadStep(image: 0, reuseExisting: false),
        LoaderImageLoadStep(image: 1, reuseExisting: false),
        LoaderImageLoadStep(image: 2, reuseExisting: false),
      ]),
      .loaded(first: 0, count: 3))
    XCTAssertEqual(process.loaded.count, 3)
    XCTAssertEqual(process.loaded.tables.count, 3)
    XCTAssertEqual(process.state("core"), .loaded(base: installer.base("core")!))
    let emitted = process.initializers(on: .processMainThread)
    XCTAssertEqual(emitted.run, ["core:20", "ui:30", "app:10"])
    XCTAssertEqual(emitted.last, .done)

    process.loaded.unloadAll(installer: &process.installer)
    XCTAssertTrue(process.isEmpty)
  }

  func testAdoptionReusesAnExistingModuleWithoutInitializingItAgain() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")], initializers: [(0x10, 20, 0)]))
    installer.add(SetImage(name: "plugin", exports: [function("run")], initializers: [(0x20, 30, 0)]))
    installer.add(SetImage(name: "app", imports: [call("core", "alloc")], executable: true))
    XCTAssertEqual(process.load("app"), .loaded(first: 0, count: 2))
    _ = process.initializers(on: .processMainThread)
    let coreImage = installer.index("core")
    installer.context = .loadingThread
    let batch = installBatch(process, names: ["plugin"], executable: "core")

    // The closure order still contains its already-loaded dependency, marked
    // as reuse. Only the new plugin is adopted.
    let images = [coreImage] + batch.images
    let records = [installer.records(coreImage)] + batch.records
    let installed: [ProcessImageInstalled?] = [nil] + batch.installed
    let handles: [ImageModuleHandle?] = [nil] + batch.handles
    let reuse = Batch(images: images, records: records, installed: installed, handles: handles)
    XCTAssertEqual(
      adopt(process, reuse, order: [
        LoaderImageLoadStep(image: 0, reuseExisting: true),
        LoaderImageLoadStep(image: 1, reuseExisting: false),
      ], context: .loadingThread),
      .loaded(first: 2, count: 1))
    XCTAssertEqual(process.loaded.count, 3)
    let emitted = process.initializers(on: .loadingThread)
    XCTAssertEqual(emitted.run, ["plugin:30"])
  }

  func testAdoptionReusesAModuleCommittedByAnEarlierBatch() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    installer.add(SetImage(name: "plugin", exports: [function("run")], initializers: [(0x20, 30, 0)]))
    let coreImage = installer.index("core")
    let coreBatch = installBatch(process, names: ["core"], executable: "none")
    XCTAssertEqual(
      adopt(process, coreBatch, order: [LoaderImageLoadStep(image: 0, reuseExisting: false)]),
      .loaded(first: 0, count: 1))

    installer.context = .loadingThread
    let pluginBatch = installBatch(process, names: ["plugin"], executable: "none")
    let reuse = Batch(
      images: [coreImage] + pluginBatch.images,
      records: [installer.records(coreImage)] + pluginBatch.records,
      installed: [nil] + pluginBatch.installed,
      handles: [nil] + pluginBatch.handles)

    XCTAssertEqual(
      adopt(process, reuse, order: [
        LoaderImageLoadStep(image: 0, reuseExisting: true),
        LoaderImageLoadStep(image: 1, reuseExisting: false),
      ], context: .loadingThread),
      .loaded(first: 1, count: 1))
    XCTAssertEqual(process.loaded.count, 2)
    XCTAssertEqual(process.initializers(on: .loadingThread).run, ["plugin:30"])
  }

  func testAReuseStepForAModuleTheProcessDoesNotHaveIsInvalidBeforeRegistration() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    let image = installer.index("core")
    let batch = Batch(
      images: [image], records: [installer.records(image)], installed: [nil], handles: [nil])

    XCTAssertEqual(
      adopt(process, batch, order: [LoaderImageLoadStep(image: 0, reuseExisting: true)]),
      .refused(.invalid))
    XCTAssertEqual(process.loaded.count, 0)
    XCTAssertEqual(process.loaded.tables.count, 0)
  }

  func testAReuseStepForAModuleOnlyBoundByAnUnadoptedBatchIsInvalid() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    var batch = installBatch(process, names: ["core"], executable: "none")
    // The memory batch may have bound the module, but until adoption no
    // process entry owns its tables, initializers or unloading. A reuse plan
    // must not treat that intermediate binding as an already loaded image.
    batch.installed = [nil]
    batch.handles = [nil]

    XCTAssertEqual(
      adopt(process, batch, order: [LoaderImageLoadStep(image: 0, reuseExisting: true)]),
      .refused(.invalid))
    XCTAssertEqual(process.loaded.count, 0)
    XCTAssertEqual(process.loaded.tables.count, 0)
  }

  func testAStaleModuleHandleRefusesBeforeAnyRegistration() {
    let process = SetProcess()
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    installer.add(SetImage(name: "app", executable: true))
    let batch = installBatch(process, names: ["core", "app"], executable: "app")
    let live = batch.handles[0]!
    var reboundHandle: ImageModuleHandle? = nil
    process.loaded.mutateModulesForBatchResolution { modules in
      XCTAssertTrue(modules.withdraw(live))
      if case .reserved(let rebound) = modules.reserve(name: batch.records[0].name),
        modules.bind(
          rebound, exports: batch.installed[0]!.exports!,
          base: batch.installed[0]!.placement.range.lowerBound) == .bound
      {
        reboundHandle = rebound
      }
    }
    guard let rebound = reboundHandle else { return XCTFail("test rebinding failed") }
    // Keep the stale handle rather than the live rebound one.
    XCTAssertNotEqual(live, rebound)

    XCTAssertEqual(
      adopt(process, batch, order: [
        LoaderImageLoadStep(image: 0, reuseExisting: false),
        LoaderImageLoadStep(image: 1, reuseExisting: false),
      ]),
      .refused(.misnamed))
    XCTAssertEqual(process.loaded.count, 0)
    XCTAssertEqual(process.loaded.tables.count, 0)
  }


  func testAdoptionOfAWideClosureStaysProportionalAtScale() {
    let width = 256
    let process = SetProcess(images: width, depth: 2)
    let installer = process.installer
    for index in 0..<width {
      installer.add(SetImage(name: "f\(index)", exports: [function("x\(index)")]))
    }
    var names: [String] = []
    for index in 0..<width { names.append("f\(index)") }
    let batch = installBatch(process, names: names, executable: "none")
    var order: [LoaderImageLoadStep] = []
    for index in 0..<width {
      order.append(LoaderImageLoadStep(image: UInt32(index), reuseExisting: false))
    }

    let start = DispatchTime.now().uptimeNanoseconds
    let adopted = adopt(process, batch, order: order)
    let cost = DispatchTime.now().uptimeNanoseconds - start
    XCTAssertEqual(adopted, .loaded(first: 0, count: width))
    XCTAssertEqual(process.loaded.count, width)
    XCTAssertEqual(process.loaded.tables.count, width)
    // Validation, handle proofs, sorted insertion and sealing are all work
    // over the closure itself. This bound is orders above measured indexed
    // cost yet far below quadratic behavior at this width.
    XCTAssertLessThan(cost, 25_000_000)
  }


  func testAnOverlappingRegistrationWithdrawsTheRegistrationsAlreadyMade() {
    let process = SetProcess(images: 2, depth: 2)
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    installer.add(SetImage(name: "ui", exports: [function("draw")]))
    var batch = installBatch(process, names: ["core", "ui"], executable: "none")

    // Make the second memory batch evidence overlap the first while its
    // module handle is still exact for that same base. Registration itself
    // is therefore the operation that discovers the malformed placement.
    let first = batch.installed[0]!.placement
    let old = batch.handles[1]!
    var rebound: ImageModuleHandle? = nil
    process.loaded.mutateModulesForBatchResolution { modules in
      XCTAssertTrue(modules.withdraw(old))
      if case .reserved(let made) = modules.reserve(name: batch.records[1].name),
        modules.bind(made, exports: batch.installed[1]!.exports!, base: first.range.lowerBound) == .bound
      {
        rebound = made
      }
    }
    guard let handle = rebound else { return XCTFail("test overlap binding failed") }
    batch.handles[1] = handle
    batch.installed[1]?.placement = first

    XCTAssertEqual(
      adopt(process, batch, order: [
        LoaderImageLoadStep(image: 0, reuseExisting: false),
        LoaderImageLoadStep(image: 1, reuseExisting: false),
      ]),
      .refused(.registration(.overlaps)))
    XCTAssertEqual(process.loaded.count, 0)
    XCTAssertEqual(process.loaded.tables.count, 0)
  }

  /// Draining initializers is constant work per signed record: each record
  /// is decoded once, invoked once and never rescanned. The scale point is
  /// deliberately large for a unit test while remaining a pinned single
  /// process image, so the time bound catches cursor behavior quadratic in
  /// already-consumed initializers rather than incidental host noise.
  func testLoadingThreadInitializerDrainStaysProportionalAtScale() {
    let width = 2_048
    var records: [(entry: UInt64, priority: UInt16, index: UInt32)] = []
    for index in 0..<width {
      records.append(
        (entry: index & 1 == 0 ? 0x10 : 0x20,
         priority: UInt16(index / 2), index: UInt32(index)))
    }
    let process = SetProcess(images: 1, depth: 1)
    process.installer.add(SetImage(name: "late", initializers: records, executable: true))
    XCTAssertEqual(process.load("late", on: .loadingThread), .loaded(first: 0, count: 1))

    var invoked = 0
    let start = DispatchTime.now().uptimeNanoseconds
    let outcome = process.loaded.runInitializers(on: .loadingThread) { initializer in
      XCTAssertEqual(initializer.functionIndex, UInt32(invoked))
      invoked += 1
      return true
    }
    let cost = DispatchTime.now().uptimeNanoseconds - start

    XCTAssertEqual(outcome, .completed(ran: width))
    XCTAssertEqual(invoked, width)
    XCTAssertLessThan(cost, 25_000_000)
  }

  func testRegistrationFailureCommitsNoEntriesOrRegistrations() {
    let process = SetProcess(images: 2, depth: 2, registrations: 1)
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    installer.add(SetImage(name: "ui", exports: [function("draw")]))
    let batch = installBatch(process, names: ["core", "ui"], executable: "none")

    // Entry storage proves insufficient before any registration is made.
    XCTAssertEqual(
      adopt(process, batch, order: [
        LoaderImageLoadStep(image: 0, reuseExisting: false),
        LoaderImageLoadStep(image: 1, reuseExisting: false),
      ]),
      .refused(.full))
    XCTAssertEqual(process.loaded.count, 0)
    XCTAssertEqual(process.loaded.tables.count, 0)
  }

  /// Adopt one batch whose permutation scratch overlaps the process's
  /// pinned module-record storage. The write that proves the permutation
  /// would rewrite module bindings the adoption itself relies on, so the
  /// refusal must come before the first scratch byte is written.
  func testOrderMarksOverlappingModuleRecordsAreInvalidBeforeAnyScratchWrite() {
    let process = SetProcess(images: 4, depth: 2)
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    let batch = installBatch(process, names: ["core"], executable: "none")

    let overlapping = UnsafeMutableBufferPointer<UInt32>(
      start: UnsafeMutableRawPointer(process.modules.baseAddress!)
        .assumingMemoryBound(to: UInt32.self),
      count: 1)
    let before = UnsafeRawPointer(process.modules.baseAddress!).load(as: UInt8.self)
    let adopted = withPinnedArray(batch.images) { images in
      withPinnedArray(batch.records) { records in
        withPinnedArray(batch.installed) { installed in
          withPinnedArray(batch.handles) { handles in
            withPinnedArray([LoaderImageLoadStep(image: 0, reuseExisting: false)]) { order in
              process.loaded.adoptInstalledClosure(
                images: images, records: records, installed: installed, handles: handles,
                order: order, orderMarks: overlapping, context: .processMainThread)
            }
          }
        }
      }
    }
    XCTAssertEqual(adopted, .refused(.invalid))
    XCTAssertEqual(process.loaded.count, 0)
    XCTAssertEqual(process.loaded.tables.count, 0)
    XCTAssertEqual(UnsafeRawPointer(process.modules.baseAddress!).load(as: UInt8.self), before)
  }

  /// Adopt one batch whose image-index input overlaps the process's pinned
  /// frame storage. Frames are written by the recursive load the adopted
  /// batch replaces, and no caller input may live inside process-owned
  /// pinned tables: the read would be evidence memory the process itself
  /// can rewrite.
  func testImageInputOverlappingFramesIsInvalidBeforeAnyRegistration() {
    let process = SetProcess(images: 4, depth: 2)
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    let batch = installBatch(process, names: ["core"], executable: "none")

    let overlapping = UnsafeBufferPointer<Int>(
      start: UnsafeRawPointer(process.frames.baseAddress!).assumingMemoryBound(to: Int.self),
      count: 1)
    let adopted = withPinnedArray(batch.records) { records in
      withPinnedArray(batch.installed) { installed in
        withPinnedArray(batch.handles) { handles in
          withPinnedArray([LoaderImageLoadStep(image: 0, reuseExisting: false)]) { order in
            withPinnedMutableArray([UInt32](repeating: 0, count: 1)) { marks in
              process.loaded.adoptInstalledClosure(
                images: overlapping, records: records, installed: installed, handles: handles,
                order: order, orderMarks: marks, context: .processMainThread)
            }
          }
        }
      }
    }
    XCTAssertEqual(adopted, .refused(.invalid))
    XCTAssertEqual(process.loaded.count, 0)
    XCTAssertEqual(process.loaded.tables.count, 0)
  }

  /// Adopt one batch whose order input overlaps the process's pinned
  /// trap-registration storage. Registration writes that storage while the
  /// order is still being read, so the overlap must refuse before the first
  /// registration rather than corrupting the evidence directing the loop.
  func testOrderInputOverlappingRegistrationsIsInvalidBeforeAnyRegistration() {
    let process = SetProcess(images: 4, depth: 2)
    let installer = process.installer
    installer.add(SetImage(name: "core", exports: [function("alloc")]))
    let batch = installBatch(process, names: ["core"], executable: "none")

    let overlapping = UnsafeBufferPointer<LoaderImageLoadStep>(
      start: UnsafeRawPointer(process.registrations.baseAddress!)
        .assumingMemoryBound(to: LoaderImageLoadStep.self),
      count: 1)
    let adopted = withPinnedArray(batch.images) { images in
      withPinnedArray(batch.records) { records in
        withPinnedArray(batch.installed) { installed in
          withPinnedArray(batch.handles) { handles in
            withPinnedMutableArray([UInt32](repeating: 0, count: 1)) { marks in
              process.loaded.adoptInstalledClosure(
                images: images, records: records, installed: installed, handles: handles,
                order: overlapping, orderMarks: marks, context: .processMainThread)
            }
          }
        }
      }
    }
    XCTAssertEqual(adopted, .refused(.invalid))
    XCTAssertEqual(process.loaded.count, 0)
    XCTAssertEqual(process.loaded.tables.count, 0)
  }
}
