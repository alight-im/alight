import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderMemory
import TarwinLoaderProtected
import TarwinMM
import TarwinSecurity
import TarwinSecurityHosted
import TarwinSecurityKernel
import XCTest

/// What the kernel of these tests holds for the loads of its processes: the
/// train's catalog, the pinned memory it handed out and what it was asked.
final class CatalogKernelState {
  let kernel: InstallKernel
  let catalog: UnsafeMutablePointer<ImageCatalog>
  var locked = false
  /// Module names judged, in order.
  var judged: [String] = []
  /// The process `svec` scales executable judgement was asked with.
  var executableJudgements: [UInt8?] = []
  /// Blocks out, by address.
  var live: [UnsafeMutableRawPointer: Int] = [:]
  /// Allocations until one is refused; nil refuses none.
  var allocationsUntilRefusal: Int?
  /// What the thread does when it has to wait for a judgement; false gives
  /// the load up.
  var onWait: () -> Bool = { false }
  var waits = 0
  var noBinder = false
  /// The kernel has no memory to judge an image with.
  var judgeWithoutMemory = false
  /// Judged for any name that is not a framework of the kernel.
  var anyImage: InstallImage?
  private var generator = SystemRandomNumberGenerator()
  private let pins = InstallPins()

  init(_ kernel: InstallKernel, frameworks: Int = 16) throws {
    self.kernel = kernel
    var buckets = 1
    while buckets < frameworks { buckets *= 2 }
    guard
      let made = ImageCatalog(
        records: pins.buffer(frameworks, ImageCatalogRecord()), buckets: pins.buffer(buckets, 0))
    else { throw CancellationError() }
    catalog = .allocate(capacity: 1)
    catalog.initialize(to: made)
  }

  deinit {
    catalog.deinitialize(count: 1)
    catalog.deallocate()
  }

  /// Install a framework of the kernel in the train's catalog.
  @discardableResult
  func framework(
    _ name: String, variant: UInt8, exports: [String] = ["value"],
    imports: [(module: String, symbol: String)] = []
  ) throws -> InstallImage {
    let image = try kernel.framework(name, variant: variant, exports: exports, imports: imports)
    XCTAssertNotEqual(catalog.pointee.insert(name: image.nameBytes, file: image.file), .full)
    return image
  }

  /// Install `file` under another name.
  func alias(_ name: String, of image: InstallImage) {
    let inserted = catalog.pointee.insert(name: pins.copy(Array(name.utf8)), file: image.file)
    guard case .inserted = inserted else { return XCTFail("\(name): \(inserted)") }
  }

  func random() -> UInt64 { generator.next() }
}

struct CatalogKernel: ImageLoadKernel {
  let state: CatalogKernelState
  var machine: UInt16 { ElfMachine.aarch64 }

  mutating func lockCatalog() -> UnsafeMutablePointer<ImageCatalog> {
    XCTAssertFalse(state.locked, "the catalog's lock was taken twice")
    state.locked = true
    return state.catalog
  }

  mutating func unlockCatalog() {
    XCTAssertTrue(state.locked)
    state.locked = false
  }

  mutating func judge(_ file: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer)
    -> LoaderExecutionAdmission?
  {
    XCTAssertFalse(state.locked, "an image was judged under the catalog's lock")
    let name = String(decoding: name, as: UTF8.self)
    state.judged.append(name)
    if state.judgeWithoutMemory { return nil }
    guard let image = state.kernel.frameworks[name] ?? state.anyImage else {
      return .refused(.invalid)
    }
    XCTAssertEqual(file.baseAddress, image.file.baseAddress)
    return image.admission
  }

  mutating func judgeExecutable(_ file: UnsafeRawBufferPointer, processVScale: UInt8?)
    -> LoaderExecutionAdmission?
  {
    XCTAssertFalse(state.locked, "an executable was judged under the catalog's lock")
    state.executableJudgements.append(processVScale)
    if state.judgeWithoutMemory { return nil }
    guard let image = state.anyImage, file.baseAddress == image.file.baseAddress else {
      return .refused(.invalid)
    }
    return image.admission
  }

  mutating func awaitJudgement() -> Bool {
    XCTAssertFalse(state.locked)
    state.waits += 1
    return state.onWait()
  }

  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? {
    XCTAssertFalse(state.locked, "memory was allocated under the catalog's lock")
    if let left = state.allocationsUntilRefusal {
      guard left > 0 else { return nil }
      state.allocationsUntilRefusal = left - 1
    }
    let made = UnsafeMutableRawBufferPointer.allocate(byteCount: max(byteCount, 1), alignment: 16)
    made.initializeMemory(as: UInt8.self, repeating: 0)
    state.live[made.baseAddress!] = made.count
    return made
  }

  mutating func free(_ memory: UnsafeMutableRawBufferPointer) {
    XCTAssertFalse(state.locked)
    guard let start = memory.baseAddress else { return XCTFail("freed nothing") }
    XCTAssertEqual(state.live.removeValue(forKey: start), memory.count, "not a block handed out")
    memory.deallocate()
  }

  mutating func randomWord() -> UInt64 { state.random() }

  mutating func acquire(_ code: NativeExecutableSegment) -> ImageInstanceAcquire {
    state.kernel.cache.acquire(code, runningTrain: state.kernel.train)
  }

  mutating func release(_ hold: ImageInstanceHold) -> ImageInstanceRelease {
    state.kernel.cache.release(hold)
  }

  private func image(of file: UnsafeRawBufferPointer) -> InstallImage? {
    if let any = state.anyImage, any.file.baseAddress == file.baseAddress { return any }
    return state.kernel.frameworks.values.first { $0.file.baseAddress == file.baseAddress }
  }

  mutating func imageMachine(file: UnsafeRawBufferPointer, code: NativeExecutableSegment)
    -> LoggedImageMachine
  {
    LoggedImageMachine(
      log: image(of: file)?.log ?? ImageMachineLog(storage: Array(file)),
      objects: state.kernel.objects)
  }

  private static func round(_ bytes: Int) -> Int { (max(bytes, 1) + 15) & ~15 }

  func binderScratchByteCount(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory
  ) -> Int? {
    guard let scratch = armImageBindingScratchByteCount(directory),
      let exception = imageExceptionFrameScratchByteCount(image, file: file)
    else { return nil }
    return Self.round(scratch) + Self.round(exception) + 0x400 + 16
  }

  mutating func binder(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, framework: Bool,
    directory: LoaderDirectory, section: UnsafeRawBufferPointer,
    imports: UnsafeBufferPointer<UInt64>, tls: ImageTLSReservation,
    context: ImageInitializerContext, scratch: UnsafeMutableRawBufferPointer
  ) -> ArmImageBinder<LaunchSigner, LaunchFeatures>? {
    guard !state.noBinder, let binding = armImageBindingScratchByteCount(directory),
      let exception = imageExceptionFrameScratchByteCount(image, file: file)
    else { return nil }
    let first = Self.round(binding)
    let second = first + Self.round(exception)
    return ArmImageBinder(
      directory: directory, section: section, imageRole: .ordinary, importAddresses: imports,
      runtimeBindings: UnsafeBufferPointer(start: nil, count: 0),
      trustedFeatures: UnsafeRawBufferPointer(rebasing: scratch[(second + 0x400)..<(second + 0x402)]),
      tls: tls, initializerContext: context,
      scratch: UnsafeMutableRawBufferPointer(rebasing: scratch[..<first]),
      exceptionScratch: UnsafeMutableRawBufferPointer(rebasing: scratch[first..<second]),
      rollback: UnsafeMutableRawBufferPointer(rebasing: scratch[second..<(second + 0x400)]),
      signer: LaunchSigner(), provider: LaunchFeatures())
  }

  mutating func initializeLateTLS(image: ProcessTLSImage, layout: StaticTLSLayout) -> Bool {
    // The catalog fixture's processes have no already-created threads; there
    // is no user TLS memory for the kernel fake to write.
    true
  }
}

typealias CatalogInstaller = ProcessImageMemoryInstaller<
  HostedProtectedPort, CatalogImageProvider<CatalogKernel>
>

/// One process whose images come through the catalog.
final class CatalogProcess {
  let state: CatalogKernelState
  let process: InstallProcessState
  var images: ProcessImageSet<CatalogInstaller>
  var installer: CatalogInstaller
  private let pins = InstallPins()

  init(
    _ state: CatalogKernelState, in protected: HostedProtectedData, images capacity: Int = 8,
    reservations: Int? = nil, vscale: UInt8? = 1,
    reservationStorage: UnsafeMutableBufferPointer<Range<UInt64>>? = nil
  ) throws {
    self.state = state
    process = try InstallProcessState(state.kernel, images: capacity)
    let layout = pins.pointer(
      try XCTUnwrap(StaticTLSLayout(machine: ElfMachine.aarch64, threadPointerAlignment: 64)))
    guard
      let madeImages = ProcessImageSet<CatalogInstaller>(
        entries: .allocate(capacity: capacity), frames: .allocate(capacity: capacity),
        modules: pins.buffer(capacity, ImageModuleRecord()),
        registrations: pins.buffer(capacity, ProcessImageRecord()))
    else { throw XCTSkip("process image storage overlaps") }
    images = madeImages
    let provider = CatalogImageProvider(
      kernel: CatalogKernel(state: state), space: process.space,
      reservations: reservationStorage ?? pins.buffer(reservations ?? capacity, 0..<0),
      processVScale: vscale)
    installer = ProcessImageMemoryInstaller(
      protected: protected.kernel, provider: provider,
      slots: pins.buffer(capacity, ProcessImageSlot()), objects: state.kernel.objects,
      space: process.space, layout: layout, frame: pins.buffer(InstallKernel.page, 0))
  }

  func launch(_ executable: InstallImage, owner: UInt64 = 7) -> (
    image: Int?, load: ProcessImageSetLoad?
  ) {
    state.anyImage = executable
    guard case .found(let admission, let resources) = installer.provider.findExecutable(executable.file)
    else { return (nil, nil) }
    let opened = installer.openExecutable(
      admission, resources: resources,
      owner: ProcessImageOwner(process: owner, jobCeiling: ~0))
    guard case .opened(let image, let records) = opened else { return (nil, nil) }
    return (
      image, images.load(image, records: records, context: installer.context, installer: &installer)
    )
  }

  func loadLater(_ name: String) -> (image: Int?, load: ProcessImageSetLoad?) {
    installer.context = .loadingThread
    let opened = Array(name.utf8).withUnsafeBytes { installer.open(module: $0) }
    guard case .opened(let image, let records) = opened else { return (nil, nil) }
    return (
      image, images.load(image, records: records, context: .loadingThread, installer: &installer)
    )
  }

  func unload() { images.unloadAll(installer: &installer) }

  func word(_ address: UInt64) throws -> UInt64 {
    let found = try XCTUnwrap(process.space.pointee.lookup(address, write: false, execute: false))
    var held = [UInt8](repeating: 0, count: 8)
    XCTAssertTrue(
      held.withUnsafeMutableBytes {
        state.kernel.objects.pointee.read(found.object, offset: Int(found.objectOffset), into: $0)
      })
    return held.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
  }

  func base(of image: Int) throws -> UInt64 {
    let index = try XCTUnwrap((0..<images.count).first { images.image(at: $0) == image })
    return try XCTUnwrap(images.base(of: index))
  }

  /// True when the process holds nothing of any image.
  var isEmpty: Bool {
    images.count == 0 && installer.openCount == 0 && installer.provider.placedCount == 0
  }
}

/// Section 7.2 for a process of a kernel: its loads through the train's
/// catalog, with the image's placement drawn in the image window.
final class CatalogImageProviderTests: XCTestCase {
  private let slot = UInt64(CodeImageFixture.importSlotRVA)
  private let export = UInt64(CodeImageFixture.exportRVA)

  func testTwoProcessesLoadAFrameworkThatIsJudgedAndBuiltOnce() throws {
    let state = try CatalogKernelState(InstallKernel())
    try state.framework("Kit", variant: 1)
    let executable = try state.kernel.executable(imports: [("Kit", "value")])
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let first = try CatalogProcess(state, in: protected)
      let second = try CatalogProcess(state, in: protected)
      let a = first.launch(executable, owner: 7)
      XCTAssertEqual(a.load, .loaded(first: 0, count: 2))
      let b = second.loadLater("Kit")
      XCTAssertEqual(b.load, .loaded(first: 0, count: 1))
      XCTAssertEqual(state.judged, ["Kit"])

      // The executable's import is the framework's export in its process.
      let image = try XCTUnwrap(a.image)
      let kit = try XCTUnwrap(first.images.image(at: 0))
      let base = try first.base(of: image)
      let kitBase = try first.base(of: kit)
      XCTAssertEqual(try first.word(base + slot), kitBase + export)
      XCTAssertNotNil(first.installer.launched(image))

      // Both processes run one instance of the framework.
      XCTAssertEqual(
        first.installer.instance(of: kit)?.image,
        second.installer.instance(of: try XCTUnwrap(b.image))?.image)

      first.unload()
      second.unload()
      XCTAssertTrue(first.isEmpty)
      XCTAssertTrue(second.isEmpty)
      XCTAssertEqual(state.kernel.cache.holds, 0)
      XCTAssertEqual(protected.liveProcessCount, 0)

      // What is left pinned is the framework's shared state, for the next
      // load to take without a judgement; memory pressure frees it.
      XCTAssertEqual(state.live.count, 1)
      XCTAssertEqual(first.loadLater("Kit").load, .loaded(first: 0, count: 1))
      XCTAssertEqual(state.judged, ["Kit"])
      first.unload()
      XCTAssertTrue(first.installer.provider.reclaimIdleImage())
      XCTAssertFalse(first.installer.provider.reclaimIdleImage())
      XCTAssertTrue(state.live.isEmpty)
    }
    XCTAssertTrue(state.catalog.pointee.validate())
    XCTAssertTrue(state.kernel.cache.validate())
  }

  func testAJudgementWithoutMemoryRecordsNothingAgainstTheImage() throws {
    let state = try CatalogKernelState(InstallKernel())
    try state.framework("Kit", variant: 1)
    let executable = try state.kernel.executable(imports: [("Kit", "value")])
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected)
      state.judgeWithoutMemory = true
      XCTAssertNotEqual(process.launch(executable).load, .loaded(first: 0, count: 2))
      XCTAssertEqual(process.installer.provider.lastShortage, .memory)
      XCTAssertTrue(process.isEmpty)
      XCTAssertTrue(state.live.isEmpty)
      // With memory again the executable and then the image are judged, and
      // the process loads.
      state.judgeWithoutMemory = false
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 2))
      // The first attempt spent its memory failure on executable admission,
      // before the framework was reached; only the second attempt judges Kit.
      XCTAssertEqual(state.judged, ["Kit"])
      XCTAssertEqual(state.executableJudgements, [1, 1])
      process.unload()
    }
    XCTAssertTrue(state.catalog.pointee.validate())
  }

  func testARefusedExecutablePinsNothingAndCanBeRetried() throws {
    let state = try CatalogKernelState(InstallKernel())
    let executable = try state.kernel.executable()
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected)
      executable.refusal = .signatureInvalid
      XCTAssertNil(process.launch(executable).load)
      XCTAssertEqual(state.executableJudgements, [1])
      XCTAssertTrue(process.isEmpty)
      XCTAssertTrue(state.live.isEmpty)

      // The refusal is the trust state's answer at that attempt, not a mark
      // against the file: a later attempt is judged again.
      executable.refusal = nil
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 1))
      XCTAssertEqual(state.executableJudgements, [1, 1])
      process.unload()
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertTrue(state.kernel.cache.validate())
  }

  func testExecutableJudgementIsAskedWithTheProcessVScale() throws {
    let state = try CatalogKernelState(InstallKernel())
    let executable = try state.kernel.executable()
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected, vscale: nil)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 1))
      XCTAssertEqual(state.executableJudgements, [nil])
      process.unload()
    }
  }

  func testARefusedFrameworkIsJudgedOnceAndPinsNothing() throws {
    let state = try CatalogKernelState(InstallKernel())
    let kit = try state.framework("Kit", variant: 1)
    kit.refusal = .deliveryUnitExpired
    let executable = try state.kernel.executable(imports: [("Kit", "value")])
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected)
      for _ in 0..<2 {
        XCTAssertEqual(process.launch(executable).load, .refused(.admission(.deliveryUnitExpired)))
        XCTAssertTrue(process.isEmpty)
        XCTAssertTrue(state.live.isEmpty)
      }
      XCTAssertEqual(state.judged, ["Kit"])
      let orphan = try state.kernel.executable(variant: 2, imports: [("Absent", "value")])
      XCTAssertEqual(process.launch(orphan).load, .refused(.moduleMissing))
      XCTAssertTrue(process.isEmpty)
      XCTAssertTrue(state.live.isEmpty)

      // What it was judged against changed: it is judged again and loads.
      kit.refusal = nil
      state.catalog.pointee.advanceEpoch()
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 2))
      XCTAssertEqual(state.judged, ["Kit", "Kit"])
      process.unload()
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertEqual(state.kernel.cache.holds, 0)
    XCTAssertTrue(state.catalog.pointee.validate())
  }

  func testARevokedFrameworkKeepsRunningWhereLoadedAndIsFreedWithItsLastProcess() throws {
    let state = try CatalogKernelState(InstallKernel())
    let kit = try state.framework("Kit", variant: 1)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let running = try CatalogProcess(state, in: protected)
      let later = try CatalogProcess(state, in: protected)
      let loaded = running.loadLater("Kit")
      XCTAssertEqual(loaded.load, .loaded(first: 0, count: 1))
      let base = try running.base(of: try XCTUnwrap(loaded.image))
      let relative = UInt64(CodeImageFixture.relativeSlotRVA)

      kit.refusal = .deliveryUnitExpired
      state.catalog.pointee.advanceEpoch()
      XCTAssertNil(later.loadLater("Kit").load)
      XCTAssertTrue(later.isEmpty)
      XCTAssertEqual(try running.word(base + relative), base + CodeImageFixture.relativeTargetRVA)
      XCTAssertEqual(state.kernel.cache.holds, 1)

      running.unload()
      XCTAssertTrue(running.isEmpty)
      XCTAssertTrue(state.live.isEmpty, "the shared state of a refused image outlived its users")
      XCTAssertFalse(running.installer.provider.reclaimIdleImage())
    }
    XCTAssertTrue(state.catalog.pointee.validate())
  }

  func testAShortageOfMemoryAtAnyStepLeavesNothingAndRecordsNothingAgainstTheImage() throws {
    let state = try CatalogKernelState(InstallKernel())
    try state.framework("Kit", variant: 1)
    let executable = try state.kernel.executable(imports: [("Kit", "value")])
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected)
      var refusals = 0
      while true {
        // Each round starts with nothing built.
        while process.installer.provider.reclaimIdleImage() {}
        XCTAssertTrue(state.live.isEmpty)
        state.allocationsUntilRefusal = refusals
        let made = process.launch(executable)
        state.allocationsUntilRefusal = nil
        if made.load == .loaded(first: 0, count: 2) { break }
        refusals += 1
        XCTAssertTrue(process.isEmpty)
        XCTAssertEqual(state.live.count, state.catalog.pointee.idleCount)
        XCTAssertEqual(state.kernel.cache.holds, 0)
        XCTAssertEqual(protected.liveProcessCount, 0)
        XCTAssertTrue(state.catalog.pointee.validate())
        guard refusals < 32 else { return XCTFail("the launch never succeeded") }
      }
      // The executable's index and block, the framework's index and block.
      XCTAssertEqual(refusals, 4)
      process.unload()
      XCTAssertTrue(process.isEmpty)
      XCTAssertEqual(state.live.count, 1)
    }
  }

  func testALoadWaitsForAnotherThreadsJudgementAndJudgesItselfWhenThatWasAbandoned() throws {
    let state = try CatalogKernelState(InstallKernel())
    try state.framework("Kit", variant: 1)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected)
      // Another thread took the judgement.
      let other = Array("Kit".utf8).withUnsafeBytes { state.catalog.pointee.open(module: $0) }
      guard case .judge(let hold, _) = other else { return XCTFail("\(other)") }

      XCTAssertNil(process.loadLater("Kit").load)
      XCTAssertEqual(state.waits, 1)
      XCTAssertEqual(process.installer.provider.lastShortage, .judgement)
      XCTAssertTrue(process.isEmpty)
      XCTAssertTrue(state.judged.isEmpty)

      // It runs out of memory while this thread waits.
      state.onWait = {
        if case .invalid = state.catalog.pointee.abandon(hold) { XCTFail("not the judge") }
        return true
      }
      XCTAssertEqual(process.loadLater("Kit").load, .loaded(first: 0, count: 1))
      XCTAssertEqual(state.waits, 2)
      XCTAssertEqual(state.judged, ["Kit"])
      process.unload()
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertTrue(state.catalog.pointee.validate())
  }

  func testImagesArePlacedApartInTheImageWindowAndDifferentlyInEachProcess() throws {
    let count = 6
    let state = try CatalogKernelState(InstallKernel(instances: 16, loads: 32))
    for n in 0..<count {
      try state.framework("F\(n)", variant: UInt8(n + 1), exports: ["value\(n)"])
    }
    let protected = try protectedData(images: 16)
    try protected.machine.run(cpu: 0) {
      func bases(_ process: CatalogProcess) throws -> [UInt64] {
        try (0..<count).map { n in
          let made = process.loadLater("F\(n)")
          XCTAssertEqual(made.load, .loaded(first: n, count: 1))
          return try process.base(of: try XCTUnwrap(made.image))
        }
      }
      let first = try CatalogProcess(state, in: protected)
      let second = try CatalogProcess(state, in: protected)
      let a = try bases(first)
      let b = try bases(second)
      for list in [a, b] {
        let sorted = list.sorted()
        for (at, base) in sorted.enumerated() {
          let size = try XCTUnwrap(first.process.space.pointee.queryReservation(a[0])).size
          XCTAssertTrue(imageWindow.contains(base) && imageWindow.contains(base + size - 1))
          XCTAssertEqual(base % UInt64(InstallKernel.page), 0)
          if at > 0 { XCTAssertGreaterThanOrEqual(base, sorted[at - 1] + size) }
        }
      }
      XCTAssertNotEqual(a, b)
      XCTAssertEqual(first.installer.provider.placedCount, count)

      // An image that leaves gives its place back.
      first.unload()
      second.unload()
      XCTAssertTrue(first.isEmpty)
      for base in a { XCTAssertNil(first.process.space.pointee.queryReservation(base)) }
    }
  }

  func testPlacementStorageOverlappingImageBytesIsRefusedBeforeAnyWrite() throws {
    let state = try CatalogKernelState(InstallKernel())
    let kit = try state.framework("Kit", variant: 1)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let fileStart = try XCTUnwrap(kit.file.baseAddress)
      let overlapping = UnsafeMutableBufferPointer<Range<UInt64>>(
        start: UnsafeMutableRawPointer(mutating: fileStart).assumingMemoryBound(
          to: Range<UInt64>.self),
        count: 1)
      let process = try CatalogProcess(state, in: protected, reservationStorage: overlapping)
      let before = (0..<min(MemoryLayout<Range<UInt64>>.stride, kit.file.count)).map {
        kit.file[$0]
      }

      let opened = Array("Kit".utf8).withUnsafeBytes { process.installer.open(module: $0) }
      guard case .opened(let image, _) = opened else {
        return XCTFail("the image itself did not open")
      }
      XCTAssertFalse(process.installer.placeOpen(image))
      XCTAssertEqual(process.installer.provider.placedCount, 0)
      XCTAssertEqual(
        (0..<min(MemoryLayout<Range<UInt64>>.stride, kit.file.count)).map { kit.file[$0] }, before)
      process.installer.close(image)
      XCTAssertTrue(process.isEmpty)
    }
  }

  /// The composition-facing ownership query is about the provider's real
  /// placement backing, not merely a boolean convenience. Exact overlap is
  /// reported, while independently pinned storage is outside the boundary.
  func testPlacementTableIsTheProvidersPersistentMemoryBoundary() throws {
    let state = try CatalogKernelState(InstallKernel())
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let reservations = UnsafeMutableBufferPointer<Range<UInt64>>.allocate(capacity: 1)
      reservations.initialize(repeating: 0..<0)
      let process = try CatalogProcess(state, in: protected, reservationStorage: reservations)
      let start = UInt(bitPattern: reservations.baseAddress)
      let bytes = UInt(MemoryLayout<Range<UInt64>>.stride)
      let same = start..<(start + bytes)
      XCTAssertFalse(process.installer.provider.pinnedMemorySeparate(from: same))

      let independent = UnsafeMutableRawBufferPointer.allocate(byteCount: 1, alignment: 16)
      defer { independent.deallocate() }
      let independentStart = UInt(bitPattern: independent.baseAddress)
      XCTAssertTrue(
        process.installer.provider.pinnedMemorySeparate(
          from: independentStart..<(independentStart + 1)))
      // The backing is process-lifetime memory. Like the rest of this
      // fixture's pinned storage it remains valid until test-process exit.
    }
  }

  func testAProcessWithNoRoomToRecordAnotherPlacementRefusesTheImageWhole() throws {
    let state = try CatalogKernelState(InstallKernel())
    for n in 0..<3 { try state.framework("F\(n)", variant: UInt8(n + 1), exports: ["value\(n)"]) }
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected, reservations: 2)
      XCTAssertEqual(process.loadLater("F0").load, .loaded(first: 0, count: 1))
      let second = process.loadLater("F1")
      XCTAssertEqual(second.load, .loaded(first: 1, count: 1))
      let pinned = state.live.count

      XCTAssertNotEqual(process.loadLater("F2").load, .loaded(first: 2, count: 1))
      XCTAssertEqual(process.installer.provider.lastShortage, .reservations)
      XCTAssertEqual(process.images.count, 2)
      XCTAssertEqual(process.installer.openCount, 2)
      XCTAssertEqual(state.kernel.cache.holds, 2)
      // Only the refused image's shared state stays, idle in the catalog.
      XCTAssertEqual(state.live.count, pinned + 1)
      XCTAssertEqual(state.catalog.pointee.idleCount, 1)

      process.unload()
      XCTAssertEqual(process.loadLater("F2").load, .loaded(first: 0, count: 1))
      process.unload()
      XCTAssertTrue(process.isEmpty)
    }
  }

  func testAnImageTheMachineHasNoBinderForLeavesNothing() throws {
    let state = try CatalogKernelState(InstallKernel())
    try state.framework("Kit", variant: 1)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected)
      state.noBinder = true
      XCTAssertNotEqual(process.loadLater("Kit").load, .loaded(first: 0, count: 1))
      XCTAssertTrue(process.isEmpty)
      XCTAssertEqual(state.kernel.cache.holds, 0)
      XCTAssertEqual(state.live.count, 1)
      state.noBinder = false
      XCTAssertEqual(process.loadLater("Kit").load, .loaded(first: 0, count: 1))
      process.unload()
    }
  }
}

/// A load through the catalog costs the image's own pages and records,
/// whatever the number of frameworks the train has installed (Tarwin.md
/// section 7.2; repository performance rule). Each figure is the best of
/// several repetitions.
final class CatalogImageProviderBenchmarks: XCTestCase {
  private func cost(installed: Int, operations: Int) throws -> UInt64 {
    let state = try CatalogKernelState(InstallKernel(), frameworks: installed + 1)
    let plugin = try state.framework("Plugin", variant: 255, exports: ["plugin"])
    state.anyImage = plugin
    for n in 0..<installed { state.alias("F\(n)", of: plugin) }
    let protected = try protectedData(images: 8)
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected)
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var done = 0
        for _ in 0..<operations {
          let opened = Array("Plugin".utf8).withUnsafeBytes { process.installer.open(module: $0) }
          guard case .opened(let image, _) = opened else { continue }
          let none = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
          if process.installer.install(image, imports: none) != nil { done += 1 }
          process.installer.close(image)
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(done, operations)
      }
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertEqual(state.judged, ["Plugin"])
    return best
  }

  func testALoadThroughTheCatalogCostsTheSameAmongManyInstalledFrameworks() throws {
    let operations = 100
    _ = try cost(installed: 16, operations: operations)
    let small = try cost(installed: 16, operations: operations)
    let large = try cost(installed: 200_000, operations: operations)
    print(
      "framework open+install+close through the catalog: \(small / UInt64(operations)) ns among "
        + "16 installed frameworks, \(large / UInt64(operations)) ns among 200000")
    XCTAssertLessThan(large, small * 4, "the cost grew with the frameworks installed")
  }

  private func executableCost(installed: Int, operations: Int) throws -> UInt64 {
    let state = try CatalogKernelState(InstallKernel(), frameworks: installed + 1)
    let executable = try state.kernel.executable()
    state.anyImage = executable
    let plugin = try state.framework("Plugin", variant: 255, exports: ["plugin"])
    for n in 0..<installed { state.alias("F\(n)", of: plugin) }
    let protected = try protectedData(images: 8)
    var best = UInt64.max
    try protected.machine.run(cpu: 0) {
      let process = try CatalogProcess(state, in: protected)
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        var done = 0
        for _ in 0..<operations {
          guard case .found(_, let resources) = process.installer.provider.findExecutable(executable.file)
          else { continue }
          done += 1
          process.installer.provider.giveBack(resources)
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(done, operations)
      }
      XCTAssertTrue(process.isEmpty)
      XCTAssertTrue(state.live.isEmpty)
    }
    XCTAssertEqual(state.executableJudgements.count, operations * 5)
    return best
  }

  func testFindingAnExecutableCostsTheSameAmongManyInstalledFrameworks() throws {
    let operations = 50
    _ = try executableCost(installed: 16, operations: operations)
    let small = try executableCost(installed: 16, operations: operations)
    let large = try executableCost(installed: 200_000, operations: operations)
    print(
      "executable judge+pin+release through the provider: \(small / UInt64(operations)) ns among "
        + "16 installed frameworks, \(large / UInt64(operations)) ns among 200000")
    XCTAssertLessThan(large, small * 4, "the cost grew with the frameworks installed")
  }
}
