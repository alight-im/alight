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
  var file = [UInt8](repeating: 0, count: 0x4000)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(ElfMachine.x64), 18, 2)
  put(1, 20, 4)
  put(64, 32, 8)
  put(0x3000, 40, 8)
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
  var names: [UInt8] = [0]
  func name(_ text: String) -> UInt64 {
    defer { names += Array(text.utf8) + [0] }
    return UInt64(names.count)
  }
  func section(_ index: Int, _ name: UInt64, _ type: UInt64, _ flags: UInt64, _ offset: Int,
    _ size: Int)
  {
    let at = 0x3000 + index * 64
    put(name, at, 4)
    put(type, at + 4, 4)
    put(flags, at + 8, 8)
    put(UInt64(offset), at + 24, 8)
    put(UInt64(size), at + 32, 8)
  }
  let text = name(".text")
  let initializers = name(".tirinit")
  let strings = name(".shstrtab")
  file[0x2800..<(0x2800 + names.count)] = names[...]
  section(1, text, 1, 6, 0x1000, 0x100)
  if records.isEmpty {
    section(2, strings, 3, 0, 0x2800, names.count)
  } else {
    section(2, initializers, 1, 0, 0x2000, 16 + records.count * 20)
    section(3, strings, 3, 0, 0x2800, names.count)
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
      image.initializerFile.deallocate()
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

  init(images: Int = 16, depth: Int = 8) {
    entries = .allocate(capacity: images)
    frames = .allocate(capacity: depth)
    modules = .allocate(capacity: images)
    modules.initialize(repeating: ImageModuleRecord())
    registrations = .allocate(capacity: images)
    registrations.initialize(repeating: ProcessImageRecord())
    loaded = ProcessImageSet(
      entries: entries, frames: frames, modules: modules, registrations: registrations)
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
