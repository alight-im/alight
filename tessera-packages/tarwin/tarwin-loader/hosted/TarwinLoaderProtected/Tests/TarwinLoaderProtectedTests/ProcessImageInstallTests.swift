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

/// Storage a test pins until the owner goes.
final class InstallPins {
  private var releases: [() -> Void] = []
  deinit { for release in releases.reversed() { release() } }

  func buffer<T>(_ count: Int, _ value: T) -> UnsafeMutableBufferPointer<T> {
    let made = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    made.initialize(repeating: value)
    releases.append { made.deallocate() }
    return made
  }

  func bytes(_ count: Int, alignment: Int = 16) -> UnsafeMutableRawBufferPointer {
    let made = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: alignment)
    made.initializeMemory(as: UInt8.self, repeating: 0)
    releases.append { made.deallocate() }
    return made
  }

  func copy(_ source: [UInt8]) -> UnsafeRawBufferPointer {
    let made = bytes(source.count)
    made.copyBytes(from: source)
    return UnsafeRawBufferPointer(made)
  }

  func pointer<T>(_ value: T) -> UnsafeMutablePointer<T> { buffer(1, value).baseAddress! }
}

/// One image the kernel of these tests has installed: its file, pinned, and
/// its export index when it is a framework.
final class InstallImage {
  let fixture: CodeImageFixture
  let name: String
  let file: UnsafeRawBufferPointer
  let nameBytes: UnsafeRawBufferPointer
  let exports: ImageExportIndex?
  let log: ImageMachineLog
  /// What admission says of the image; a test sets a refusal.
  var refusal: LoaderAdmissionRefusal?
  private let pins = InstallPins()

  init(_ fixture: CodeImageFixture, name: String) throws {
    self.fixture = fixture
    self.name = name
    file = pins.copy(fixture.file)
    nameBytes = pins.copy(Array(name.utf8))
    log = ImageMachineLog(storage: fixture.pristine)
    if name.isEmpty {
      exports = nil
    } else {
      let need = try XCTUnwrap(imageExportRequirement(fixture.inspected, file: file))
      let storage = ImageExportStorage(
        records: pins.buffer(need.exports, ImageExportRecord()),
        names: pins.bytes(max(need.nameBytes, 1)), metadata: pins.bytes(max(need.metadataBytes, 1)))
      exports = try XCTUnwrap(
        ImageExportIndex(
          fixture.inspected, file: file, machine: ElfMachine.aarch64, storage: storage))
    }
  }

  var admission: LoaderExecutionAdmission {
    if let refusal { return .refused(refusal) }
    return .admitted(
      fixture.inspected, KernelEntitlements(mask: 1 << UInt64(KernelEntitlement.hypervisor.rawValue)))
  }
}

/// The kernel of these tests: one object space, the image cache and the
/// frameworks installed, by module name.
final class InstallKernel {
  static let pages = ImageDataWorld.pages
  static let page = ImageMemoryWorld.page
  let world: ImageMemoryWorld
  var cache: ImageInstanceCache
  var frameworks: [String: InstallImage] = [:]
  /// Processes made so far.
  var processes: UInt64 = 0
  let train: LoaderTrainVersion
  private let pins = InstallPins()

  init(instances: Int = 8, loads: Int = 32) throws {
    world = try ImageMemoryWorld(
      storage: [], processes: 1, objectSlots: 4 * instances + 4 * loads,
      frames: 4 * instances + 6 * loads, pagesPerObject: 8)
    guard
      let made = ImageInstanceCache(
        nodes: pins.buffer(instances, ImageSharingCacheNode()),
        codes: pins.buffer(instances, ImageCodeState()),
        datas: pins.buffer(instances, ImageDataState()),
        records: pins.buffer(instances, ImageInstanceRecord()),
        attachments: pins.buffer(loads, ImageAttachment()))
    else { throw CancellationError() }
    cache = made
    train = try ImageCacheWorld.train()
  }

  var objects: UnsafePointer<MemoryObjectSpace> { UnsafePointer(world.objects) }

  /// Install a framework that exports `exports` and imports `imports`.
  @discardableResult
  func framework(
    _ name: String, variant: UInt8, exports: [String] = ["value"],
    imports: [(module: String, symbol: String)] = [], tls: Bool = false
  ) throws -> InstallImage {
    let image = try InstallImage(
      CodeImageFixture(
        variant: variant, data: true, records: true, tls: tls, exports: exports, imports: imports),
      name: name)
    frameworks[name] = image
    return image
  }

  func executable(
    variant: UInt8 = 0, imports: [(module: String, symbol: String)] = [], tls: Bool = false,
    initializers: Bool = false
  ) throws -> InstallImage {
    try InstallImage(
      CodeImageFixture(
        variant: variant, data: true, records: true, tls: tls, imports: imports,
        initializers: initializers),
      name: "")
  }
}

/// Direct user-memory writer for the hosted install tests. The model's
/// thread control blocks are pinned host allocations, so a copy is direct;
/// production goes through the architecture's bounded user-copy path.
struct InstallUserWriter: LateTLSUserWriter {
  let state: InstallProcessState

  mutating func writeUser(address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard !state.failLateTLSWrites, address <= UInt64(UInt.max), bytes.count > 0,
      let target = UnsafeMutableRawPointer(bitPattern: UInt(address)),
      let source = bytes.baseAddress
    else { return false }
    target.copyMemory(from: source, byteCount: bytes.count)
    state.lateTLSWrites.append((address, bytes.count))
    return true
  }
}

/// What one process of these tests pins for its images, and what the
/// provider did for it.
final class InstallProcessState {
  let kernel: InstallKernel
  let space: UnsafePointer<UserAddressSpace>
  var occupied: [Range<UInt64>] = []
  /// Each process draws its own placements.
  var draws: UInt64
  /// Resources out: token to the image and its pins.
  var out: [UInt64: (image: InstallImage, pins: InstallPins)] = [:]
  var nextToken: UInt64 = 1
  var finds: [String] = []
  /// Faults a test injects.
  var noPlacement = false
  var noBinderFor: String?
  var unknownFeatureFor: String?
  /// Thread pointers of threads that already exist in the process, as the
  /// kernel's thread registry would report them.
  var threadPointers: [UInt64] = []
  /// Make every late-TLS user write fail.
  var failLateTLSWrites = false
  /// `(address, bytes)` of every late-TLS user write the model performed.
  var lateTLSWrites: [(UInt64, Int)] = []
  private let pins = InstallPins()

  init(_ kernel: InstallKernel, images: Int) throws {
    self.kernel = kernel
    kernel.processes += 1
    draws = kernel.processes << 20
    guard
      let made = UserAddressSpace(
        mappings: pins.buffer(8 * images, MappingRecord()),
        reservations: pins.buffer(images, ReservationRecord()),
        index: pins.pointer(UserAddressSpaceIndex()), architecture: .aarch64, userBits: 47)
    else { throw CancellationError() }
    let space = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    space.initialize(to: made)
    self.space = UnsafePointer(space)
  }

  deinit {
    let space = UnsafeMutablePointer(mutating: space)
    space.deinitialize(count: 1)
    space.deallocate()
  }

  func resources(_ image: InstallImage) -> ProcessImageResources<LoggedImageMachine> {
    let pins = InstallPins()
    let pages = InstallKernel.pages
    let token = nextToken
    nextToken += 1
    out[token] = (image, pins)
    let imports = image.fixture.loaderRecords.withUnsafeBytes {
      inspectLoaderRecords($0, addressLimit: UInt64(pages * InstallKernel.page))
        .map { Int($0[.imports].count) } ?? 0
    }
    return ProcessImageResources(
      file: image.file, code: image.fixture.segment, name: image.nameBytes,
      exports: image.exports, importAddresses: pins.buffer(imports, 0),
      plan: pins.buffer(pages, 0),
      protection: ImageProtectionPlanBuffers(
        sharingPlan: pins.buffer(pages, 0), relroPlan: pins.buffer(pages, 0),
        coverage: pins.buffer(pages, 0), output: pins.buffer(pages, 0)),
      staging: pins.bytes(pages * InstallKernel.page),
      data: pins.pointer(ImageProcessData()),
      machine: LoggedImageMachine(log: image.log, objects: kernel.objects), token: token)
  }

  /// Add one already-created thread: an aligned zeroed area large enough
  /// for its control block and static-TLS surplus, its base the thread
  /// pointer of the model.
  @discardableResult
  func addThread() -> UInt64 {
    let bytes = 2 * (64 * 1024)
    let memory = pins.bytes(bytes, alignment: 64)
    guard let base = memory.baseAddress else { return 0 }
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    let pointer = UInt64(UInt(bitPattern: base))
    threadPointers.append(pointer)
    return pointer
  }
}

struct InstallProvider: ProcessImageProvider {
  let state: InstallProcessState

  mutating func find(module: UnsafeRawBufferPointer) -> ProcessImageFound<LoggedImageMachine> {
    let name = String(decoding: module, as: UTF8.self)
    state.finds.append(name)
    guard let image = state.kernel.frameworks[name] else { return .missing }
    return .found(image.admission, state.resources(image))
  }

  mutating func giveBack(_ resources: ProcessImageResources<LoggedImageMachine>) {
    XCTAssertNotNil(state.out.removeValue(forKey: resources.token), "given back twice")
  }

  mutating func acquire(_ code: NativeExecutableSegment) -> ImageInstanceAcquire {
    state.kernel.cache.acquire(code, runningTrain: state.kernel.train)
  }

  mutating func release(_ hold: ImageInstanceHold) -> ImageInstanceRelease {
    let released = state.kernel.cache.release(hold)
    XCTAssertNotEqual(released, .refused)
    return released
  }

  mutating func place(_ resources: ProcessImageResources<LoggedImageMachine>, bytes: UInt64)
    -> ImagePlacementReservation?
  {
    guard !state.noPlacement else { return nil }
    state.draws += 1
    let made = state.occupied.withUnsafeBufferPointer { occupied in
      ImagePlacementSpace(
        machine: ElfMachine.aarch64, span: bytes, alignment: UInt64(InstallKernel.page),
        occupied: occupied
      ).flatMap { $0.reservation(randomWord: $0.positions + state.draws * 0x9e37_79b9) }
    }
    guard let made, state.space.pointee.reserve(base: made.range.lowerBound, size: bytes)
    else { return nil }
    let at = state.occupied.firstIndex { $0.lowerBound > made.range.lowerBound }
    state.occupied.insert(made.range, at: at ?? state.occupied.count)
    return made
  }

  mutating func unplace(_ placement: ImagePlacementReservation) {
    XCTAssertTrue(state.space.pointee.unreserve(base: placement.range.lowerBound))
    state.occupied.removeAll { $0 == placement.range }
  }

  mutating func binder(
    for resources: ProcessImageResources<LoggedImageMachine>, directory: LoaderDirectory,
    section: UnsafeRawBufferPointer, imports: UnsafeBufferPointer<UInt64>,
    tls: ImageTLSReservation, context: ImageInitializerContext
  ) -> ArmImageBinder<LaunchSigner, LaunchFeatures>? {
    guard let (image, pins) = state.out[resources.token], state.noBinderFor != image.name,
      let scratch = armImageBindingScratchByteCount(directory),
      let exception = imageExceptionFrameScratchByteCount(image.fixture.inspected, file: image.file)
    else { return nil }
    let role: ImageLoadRole = image.name == "LibTessera" ? .libTessera : .ordinary
    return ArmImageBinder(
      directory: directory, section: section, imageRole: role, importAddresses: imports,
      runtimeBindings: UnsafeBufferPointer(start: nil, count: 0),
      trustedFeatures: UnsafeRawBufferPointer(pins.bytes(2)), tls: tls,
      initializerContext: context, scratch: pins.bytes(max(scratch, 1)),
      exceptionScratch: pins.bytes(max(exception, 1)), rollback: pins.bytes(0x400),
      signer: LaunchSigner(), provider: LaunchFeatures(known: state.unknownFeatureFor != image.name))
  }

  mutating func initializeLateTLS(image: ProcessTLSImage, layout: StaticTLSLayout) -> Bool {
    let count = state.threadPointers.count
    let pinned = InstallPins()
    let orderStorage = pinned.buffer(max(count, 1), 0)
    let order = UnsafeMutableBufferPointer(start: orderStorage.baseAddress, count: count)
    // Thirty-two bytes exercise the chunked copy path: the fixture block is
    // ninety-six bytes, with zero-filled TLS BSS in its last chunk.
    let scratch = pinned.bytes(32)
    defer { withExtendedLifetime(pinned) {} }
    var writer = InstallUserWriter(state: state)
    var result: ProcessLateTLSInitialization = .copyFailed
    state.threadPointers.withUnsafeBufferPointer { threads in
      result = ProcessLateTLS.initialize(
        layout: layout, image: image, threadPointers: threads,
        objects: UnsafePointer(state.kernel.objects), scratch: scratch, orderScratch: order,
        writer: &writer)
    }
    return result == .initialized
  }
}

typealias InstallInstaller = ProcessImageMemoryInstaller<HostedProtectedPort, InstallProvider>

/// One process: its image set and the installer under it.
final class InstallProcess {
  let state: InstallProcessState
  let layout: UnsafeMutablePointer<StaticTLSLayout>
  let moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>
  var images: ProcessImageSet<InstallInstaller>
  var installer: InstallInstaller
  private let pins = InstallPins()

  init(_ kernel: InstallKernel, in protected: HostedProtectedData, images capacity: Int = 8) throws {
    let images = capacity
    state = try InstallProcessState(kernel, images: images)
    layout = pins.pointer(
      try XCTUnwrap(StaticTLSLayout(machine: ElfMachine.aarch64, threadPointerAlignment: 64)))
    moduleRecords = pins.buffer(images, ImageModuleRecord())
    guard
      let madeImages = ProcessImageSet<InstallInstaller>(
        entries: .allocate(capacity: images), frames: .allocate(capacity: images),
        modules: moduleRecords,
        registrations: pins.buffer(images, ProcessImageRecord()))
    else { throw XCTSkip("process image storage overlaps") }
    self.images = madeImages
    installer = ProcessImageMemoryInstaller(
      protected: protected.kernel, provider: InstallProvider(state: state),
      slots: pins.buffer(images, ProcessImageSlot()), objects: kernel.objects,
      space: state.space, layout: layout, frame: pins.buffer(InstallKernel.page, 0))
  }

  /// Launch `executable` as this process: open it, then load it with what
  /// it imports.
  func launch(_ executable: InstallImage, owner: UInt64 = 7) -> (
    image: Int?, load: ProcessImageSetLoad?
  ) {
    let opened = installer.openExecutable(
      executable.admission, resources: state.resources(executable),
      owner: ProcessImageOwner(process: owner, jobCeiling: ~0))
    guard case .opened(let image, let records) = opened else { return (nil, nil) }
    return (
      image, images.load(image, records: records, context: installer.context, installer: &installer)
    )
  }

  /// Load the framework `name` on the calling thread, as a later load.
  func loadLater(_ name: String) -> (image: Int?, load: ProcessImageSetLoad?) {
    installer.context = .loadingThread
    let opened = Array(name.utf8).withUnsafeBytes { installer.open(module: $0) }
    guard case .opened(let image, let records) = opened else { return (nil, nil) }
    return (
      image, images.load(image, records: records, context: .loadingThread, installer: &installer)
    )
  }

  func word(_ address: UInt64) throws -> UInt64 {
    let found = try XCTUnwrap(state.space.pointee.lookup(address, write: false, execute: false))
    var held = [UInt8](repeating: 0, count: 8)
    XCTAssertTrue(
      held.withUnsafeMutableBytes {
        state.kernel.objects.pointee.read(found.object, offset: Int(found.objectOffset), into: $0)
      })
    return held.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
  }

  /// Map the code of the installed image and say which object the process
  /// executes it from.
  func codeObject(_ image: Int, of fixture: CodeImageFixture, in protected: HostedProtectedData)
    throws -> MemoryObjectHandle
  {
    let frame = pins.buffer(InstallKernel.page, UInt8(0))
    var memory = try XCTUnwrap(installer.mapping(of: image, frame: frame))
    let instance = try XCTUnwrap(installer.instance(of: image))
    var scratch = [UInt8](repeating: 0, count: 4096)
    let mapped = fixture.nodes.withUnsafeBufferPointer { nodes in
      scratch.withUnsafeMutableBytes { bytes in
        protected.kernel.populateImageCode(
          fixture.segment, image: instance.image, nodes: nodes, witnessScratch: bytes,
          pageBudget: 16, memory: &memory)
      }
    }
    XCTAssertEqual(mapped, .mapped)
    return try XCTUnwrap(
      state.space.pointee.lookup(
        try base(of: image) + fixture.segment.rva, write: false, execute: true)
    ).object
  }

  func index(of image: Int) -> Int? {
    (0..<images.count).first { images.image(at: $0) == image }
  }

  func base(of image: Int) throws -> UInt64 {
    try XCTUnwrap(images.base(of: try XCTUnwrap(index(of: image))))
  }

  /// True when the process holds nothing of any image.
  var isEmpty: Bool {
    images.count == 0 && installer.openCount == 0 && state.out.isEmpty && state.occupied.isEmpty
  }
}

/// Section 7.2 as the kernel runs it for a process: the image set over the
/// image cache and the memory manager.
final class ProcessImageInstallTests: XCTestCase {
  private let slot = UInt64(CodeImageFixture.importSlotRVA)
  private let export = UInt64(CodeImageFixture.exportRVA)

  func testAnExecutableIsLaunchedWithTheFrameworkItImportsBoundAtItsAddress() throws {
    let kernel = try InstallKernel()
    try kernel.framework("Kit", variant: 1)
    let executable = try kernel.executable(imports: [("Kit", "value")])
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      let made = process.launch(executable)
      XCTAssertEqual(made.load, .loaded(first: 0, count: 2))
      let image = try XCTUnwrap(made.image)

      // The framework went in first, at its own address, and the
      // executable's import slot holds the address of its export.
      let kit = try XCTUnwrap(process.images.image(at: 0))
      let kitBase = try process.base(of: kit)
      let base = try process.base(of: image)
      XCTAssertNotEqual(kitBase, base)
      XCTAssertEqual(try process.word(base + slot), kitBase + export)
      // The executable's own relocation is applied, the framework's too.
      XCTAssertEqual(
        try process.word(base + UInt64(CodeImageFixture.relativeSlotRVA)),
        base + CodeImageFixture.relativeTargetRVA)
      XCTAssertEqual(
        try process.word(kitBase + UInt64(CodeImageFixture.relativeSlotRVA)),
        kitBase + CodeImageFixture.relativeTargetRVA)

      // The process is the executable's: its entry and its entitlements.
      let launched = try XCTUnwrap(process.installer.launched(image))
      XCTAssertEqual(launched.entry, base + executable.fixture.inspected.entry)
      XCTAssertNil(process.installer.launched(kit))
      XCTAssertEqual(protected.liveProcessCount, 1)
      _ = try process.codeObject(image, of: executable.fixture, in: protected)
      XCTAssertNotNil(
        process.state.space.pointee.lookup(launched.entry, write: false, execute: true))

      // The end of the process leaves nothing.
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
      XCTAssertEqual(protected.liveProcessCount, 0)
      XCTAssertEqual(kernel.cache.holds, 0)
      XCTAssertNil(process.state.space.pointee.queryReservation(base))
      XCTAssertNil(process.state.space.pointee.queryReservation(kitBase))
    }
    XCTAssertTrue(kernel.cache.validate())
  }

  func testTwoProcessesExecuteOneFrameworkFromTheSameCodeEachWithItsOwnData() throws {
    let kernel = try InstallKernel()
    let kit = try kernel.framework("Kit", variant: 1)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let first = try InstallProcess(kernel, in: protected)
      let second = try InstallProcess(kernel, in: protected)
      let a = first.loadLater("Kit")
      let b = second.loadLater("Kit")
      XCTAssertEqual(a.load, .loaded(first: 0, count: 1))
      XCTAssertEqual(b.load, .loaded(first: 0, count: 1))
      let imageA = try XCTUnwrap(a.image)
      let imageB = try XCTUnwrap(b.image)

      // One instance in the cache, held twice, one code object.
      XCTAssertEqual(kernel.cache.count, 1)
      XCTAssertEqual(kernel.cache.holds, 2)
      XCTAssertEqual(
        first.installer.instance(of: imageA)?.image, second.installer.instance(of: imageB)?.image)
      XCTAssertEqual(
        try first.codeObject(imageA, of: kit.fixture, in: protected),
        try second.codeObject(imageB, of: kit.fixture, in: protected))

      // Each process has the image at its own address, relocated for it.
      let baseA = try first.base(of: imageA)
      let baseB = try second.base(of: imageB)
      XCTAssertNotEqual(baseA, baseB)
      let relative = UInt64(CodeImageFixture.relativeSlotRVA)
      XCTAssertEqual(try first.word(baseA + relative), baseA + CodeImageFixture.relativeTargetRVA)
      XCTAssertEqual(try second.word(baseB + relative), baseB + CodeImageFixture.relativeTargetRVA)

      // The first process going leaves the second as it was.
      first.images.unloadAll(installer: &first.installer)
      XCTAssertTrue(first.isEmpty)
      XCTAssertEqual(kernel.cache.holds, 1)
      XCTAssertEqual(try second.word(baseB + relative), baseB + CodeImageFixture.relativeTargetRVA)
      XCTAssertNotNil(
        second.state.space.pointee.lookup(baseB + 0x4000, write: false, execute: true))
      second.images.unloadAll(installer: &second.installer)
      XCTAssertTrue(second.isEmpty)
      XCTAssertEqual(kernel.cache.holds, 0)
    }
    XCTAssertTrue(kernel.cache.validate())
  }

  func testAFrameworkAdmissionRefusesLeavesNothingOfTheLaunch() throws {
    let kernel = try InstallKernel()
    try kernel.framework("Kit", variant: 1).refusal = .deliveryUnitExpired
    let executable = try kernel.executable(imports: [("Kit", "value")])
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .refused(.admission(.deliveryUnitExpired)))
      XCTAssertTrue(process.isEmpty)
      XCTAssertEqual(kernel.cache.holds, 0)
      XCTAssertEqual(protected.liveProcessCount, 0)

      // A module nothing provides is the same to the process.
      let orphan = try kernel.executable(variant: 2, imports: [("Absent", "value")])
      XCTAssertEqual(process.launch(orphan).load, .refused(.moduleMissing))
      XCTAssertTrue(process.isEmpty)
    }
  }

  func testAnExecutableRefusedAdmissionIsNotOpened() throws {
    let kernel = try InstallKernel()
    let executable = try kernel.executable()
    executable.refusal = .signatureInvalid
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      let made = process.launch(executable)
      XCTAssertNil(made.image)
      XCTAssertTrue(process.isEmpty)
      XCTAssertEqual(kernel.cache.count, 0)
    }
  }

  func testAnInstallThatStopsLeavesTheProcessAsItWas() throws {
    let kernel = try InstallKernel()
    try kernel.framework("Kit", variant: 1, tls: true)
    let executable = try kernel.executable(imports: [("Kit", "value")], tls: true)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      let empty = process.layout.pointee.bytesAboveThreadPointer

      // The kernel makes no binder for the executable: the framework,
      // already installed, is taken out again with its TLS block.
      process.state.noBinderFor = ""
      XCTAssertEqual(process.launch(executable).load, .refused(.install))
      guard case .noBinder = process.installer.lastRefusal else {
        return XCTFail("\(String(describing: process.installer.lastRefusal))")
      }
      XCTAssertTrue(process.isEmpty)
      XCTAssertEqual(process.layout.pointee.bytesAboveThreadPointer, empty)
      XCTAssertEqual(protected.liveProcessCount, 0)

      // The binding itself fails (a feature the CPU provider does not
      // know): nothing of the image stays mapped or reserved.
      process.state.noBinderFor = nil
      process.state.unknownFeatureFor = ""
      XCTAssertEqual(process.launch(executable).load, .refused(.install))
      guard case .launch = process.installer.lastRefusal else {
        return XCTFail("\(String(describing: process.installer.lastRefusal))")
      }
      XCTAssertTrue(process.isEmpty)
      XCTAssertEqual(process.layout.pointee.bytesAboveThreadPointer, empty)
      XCTAssertEqual(protected.liveProcessCount, 0)

      // No room in the address space.
      process.state.unknownFeatureFor = nil
      process.state.noPlacement = true
      XCTAssertEqual(process.launch(executable).load, .refused(.install))
      guard case .noPlacement = process.installer.lastRefusal else {
        return XCTFail("\(String(describing: process.installer.lastRefusal))")
      }
      XCTAssertTrue(process.isEmpty)

      // The same process then launches.
      process.state.noPlacement = false
      let made = process.launch(executable)
      XCTAssertEqual(made.load, .loaded(first: 0, count: 2))
      XCTAssertNil(process.installer.lastRefusal)
      XCTAssertGreaterThan(process.layout.pointee.bytesAboveThreadPointer, empty)
      // Both images have their block in the main thread's area.
      let image = try XCTUnwrap(made.image)
      let kit = try XCTUnwrap(process.images.image(at: 0))
      let blocks = [kit, image].compactMap { process.installer.threadLocals(of: $0) }
      XCTAssertEqual(blocks.count, 2)
      XCTAssertNotEqual(blocks[0].reservation.blockOffset, blocks[1].reservation.blockOffset)
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
      // The images' blocks are gone with them, while the surplus remains
      // process-lifetime state once the initial load publishes it, ending
      // exactly 64 KiB after the layout the process began with.
      XCTAssertTrue(process.layout.pointee.hasSurplus)
      XCTAssertEqual(process.layout.pointee.bytesAboveThreadPointer, empty + 65536)
    }
    XCTAssertEqual(kernel.cache.holds, 0)
  }

  func testTheInstallerMakesTheMainThreadTLSAreaFromTheRegisteredInitialImages() throws {
    let kernel = try InstallKernel()
    try kernel.framework("Kit", variant: 1, tls: true)
    try kernel.framework("Late", variant: 2)
    let executable = try kernel.executable(imports: [("Kit", "value")], tls: true)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      let made = process.launch(executable)
      XCTAssertEqual(made.load, .loaded(first: 0, count: 2))
      let image = try XCTUnwrap(made.image)
      let kit = try XCTUnwrap(process.images.image(at: 0))
      let firstEvidence = try XCTUnwrap(process.installer.threadLocals(of: kit))

      let pins = InstallPins()
      let evidence = pins.buffer(process.images.count, firstEvidence)
      let area = pins.pointer(ProcessThreadArea())
      let scratch = pins.bytes(24)
      let tooSmall = UnsafeMutableBufferPointer(start: evidence.baseAddress, count: 0)
      let areaBase: UInt64 = 1 << 41
      XCTAssertEqual(
        process.installer.makeMainThreadArea(
          process: process.images, imageScratch: tooSmall, space: process.state.space,
          base: areaBase, objects: kernel.objects, area: area, scratch: scratch),
        .scratchTooSmall(required: 2))
      XCTAssertFalse(area.pointee.isMade)

      // Copy scratch aliasing the installer's pinned frame is not merely a
      // bad input buffer: writes through it could corrupt the ownership state
      // gathering the evidence, so the edge refuses before making anything.
      let overlappingScratch = UnsafeMutableRawBufferPointer(
        start: process.installer.frame.baseAddress, count: 1)
      XCTAssertEqual(
        process.installer.makeMainThreadArea(
          process: process.images, imageScratch: evidence, space: process.state.space,
          base: areaBase, objects: kernel.objects, area: area, scratch: overlappingScratch),
        .refused(.layoutRefused))
      XCTAssertFalse(area.pointee.isMade)

      // Evidence output overlapping any process table is the same ownership
      // violation at this composition edge: filling even the first record
      // would rewrite the process state being walked. Without the proof this
      // undersized buffer would merely answer `scratchTooSmall`.
      let processOverlappingEvidence = process.moduleRecords.baseAddress!.withMemoryRebound(
        to: ProcessTLSImage.self, capacity: 1
      ) { overlapping in
        process.installer.makeMainThreadArea(
          process: process.images,
          imageScratch: UnsafeMutableBufferPointer(start: overlapping, count: 1),
          space: process.state.space, base: areaBase, objects: kernel.objects,
          area: area, scratch: scratch)
      }
      XCTAssertEqual(processOverlappingEvidence, .refused(.layoutRefused))
      XCTAssertFalse(area.pointee.isMade)

      let prepared = process.installer.makeMainThreadArea(
        process: process.images, imageScratch: evidence, space: process.state.space,
        base: areaBase, objects: kernel.objects, area: area, scratch: scratch)
      guard case .made(let pointer) = prepared else { return XCTFail("no main-thread area: \(prepared)") }
      XCTAssertEqual(pointer % process.layout.pointee.threadPointerAlignment, 0)
      XCTAssertEqual(try process.word(pointer), pointer)
      XCTAssertEqual(
        process.installer.makeMainThreadArea(
          process: process.images, imageScratch: evidence, space: process.state.space,
          base: areaBase, objects: kernel.objects, area: area, scratch: scratch),
        .alreadyMade)

      // A later image joins the process but is not retroactively part of the
      // initial area. The same two-entry evidence scratch remains exact for
      // the startup set even though the process now has three entries.
      XCTAssertEqual(process.loadLater("Late").load, .loaded(first: 2, count: 1))
      XCTAssertEqual(
        process.installer.makeMainThreadArea(
          process: process.images, imageScratch: evidence, space: process.state.space,
          base: areaBase, objects: kernel.objects, area: area, scratch: scratch),
        .alreadyMade)

      // Evidence is process load order: the framework first and the
      // executable after it. Each block holds this process's relocated
      // template, not the signed file's pre-relocation words.
      let kitBlock = UInt64(Int64(pointer) + evidence[0].reservation.blockOffset)
      let imageBlock = UInt64(Int64(pointer) + evidence[1].reservation.blockOffset)
      XCTAssertEqual(
        try process.word(kitBlock),
        try process.base(of: kit) + CodeImageFixture.relativeTargetRVA)
      XCTAssertEqual(
        try process.word(imageBlock),
        try process.base(of: image) + CodeImageFixture.relativeTargetRVA)
      XCTAssertTrue(scratch.allSatisfy { $0 == 0 })
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
    }
  }

  func testStartupPreparationProducesTheExactInitialThreadFactsInOrder() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LibTessera", variant: 7, tls: true)
    let executable = try kernel.executable(imports: [("LibTessera", "value")], initializers: true)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 2))

      let firstImage = try XCTUnwrap(process.images.image(at: 0))
      let firstEvidence = try XCTUnwrap(process.installer.threadLocals(of: firstImage))
      let pins = InstallPins()
      let evidence = pins.buffer(process.images.count, firstEvidence)
      let area = pins.pointer(ProcessThreadArea())
      let stack = pins.pointer(ProcessThreadStack())
      let scratch = pins.bytes(32)
      let areaBase: UInt64 = 1 << 41
      let stackBase: UInt64 = 1 << 42
      var invoked: [ProcessImageInitializer] = []
      let processOverlappingStack = process.moduleRecords.baseAddress!.withMemoryRebound(
        to: ProcessThreadStack.self, capacity: 1
      ) { overlapping in
        process.installer.prepareInitialThread(
          process: &process.images, executable: 1, imageScratch: evidence, base: areaBase,
          area: area, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: stackBase,
          stack: overlapping, scratch: scratch, bootstrapChannel: 0x51
        ) { _ in true }
      }
      XCTAssertEqual(processOverlappingStack, .stackNotMade(.layoutRefused))
      XCTAssertFalse(area.pointee.isMade)

      let pinnedOverlappingStack = UnsafeMutableRawPointer(process.layout).withMemoryRebound(
        to: ProcessThreadStack.self, capacity: 1
      ) { overlapping in
        process.installer.prepareInitialThread(
          process: &process.images, executable: 1, imageScratch: evidence, base: areaBase,
          area: area, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: stackBase,
          stack: overlapping, scratch: scratch, bootstrapChannel: 0x51
        ) { _ in true }
      }
      XCTAssertEqual(pinnedOverlappingStack, .stackNotMade(.layoutRefused))
      XCTAssertFalse(area.pointee.isMade)

      let areaOverlappingStack = UnsafeMutableRawPointer(area).withMemoryRebound(
        to: ProcessThreadStack.self, capacity: 1
      ) { overlapping in
        process.installer.prepareInitialThread(
          process: &process.images, executable: 1, imageScratch: evidence, base: areaBase,
          area: area, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: stackBase,
          stack: overlapping, scratch: scratch, bootstrapChannel: 0x51
        ) { _ in true }
      }
      XCTAssertEqual(areaOverlappingStack, .stackNotMade(.layoutRefused))
      XCTAssertFalse(area.pointee.isMade)

      let prepared = process.installer.prepareInitialThread(
        process: &process.images, executable: 1, imageScratch: evidence, base: areaBase,
        area: area, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: stackBase,
        stack: stack, scratch: scratch, bootstrapChannel: 0x51
      ) { initializer in
        // If startup ordering regressed, user code could run before the
        // main-thread control block exists. The invoke edge observes the
        // already-made area for every initializer.
        XCTAssertTrue(area.pointee.isMade)
        XCTAssertTrue(stack.pointee.isMade)
        invoked.append(initializer)
        return true
      }
      guard case .prepared(let initial) = prepared else {
        return XCTFail("startup was not prepared: \(prepared)")
      }

      let executableImage = try XCTUnwrap(process.images.image(at: 1))
      let executableBase = try process.base(of: executableImage)
      XCTAssertEqual(invoked.count, 2)
      XCTAssertEqual(invoked.map(\.address), [executableBase + 0x4020, executableBase + 0x4030])
      XCTAssertEqual(invoked.map(\.priority), [3, 4])
      XCTAssertTrue(invoked.allSatisfy { $0.typeTag == 0xd441_5060 })
      XCTAssertEqual(initial.threadPointer, area.pointee.threadPointer)
      XCTAssertEqual(try process.word(initial.threadPointer), initial.threadPointer)
      XCTAssertEqual(initial.stack, stack.pointee.range)
      XCTAssertEqual(initial.guardRange, stack.pointee.guardRange)
      XCTAssertNotNil(process.state.space.pointee.lookup(initial.stack.lowerBound, write: true, execute: false))
      XCTAssertNil(process.state.space.pointee.lookup(initial.stack.lowerBound, write: false, execute: true))
      XCTAssertNil(process.state.space.pointee.queryMapping(initial.guardRange.lowerBound))

      XCTAssertEqual(initial.entry.pc, executableBase + 0x4010)
      XCTAssertEqual(initial.entry.argument, 0x51)
      XCTAssertEqual(initial.entry.typeTag, TarwinProcessEntry.typeTag)
      let libraryImage = try XCTUnwrap(process.images.image(at: 0))
      let libraryBase = try process.base(of: libraryImage)
      XCTAssertEqual(
        initial.entry.systemCallRange,
        (libraryBase + 0x4000)..<(libraryBase + 0x4100))

      // Retry is idempotent rather than a second startup: the already-made
      // area supplies the same thread pointer and the completed initializer
      // cursor runs nothing again.
      let retried = process.installer.prepareInitialThread(
        process: &process.images, executable: 1, imageScratch: evidence, base: areaBase,
        area: area, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: stackBase,
        stack: stack, scratch: scratch, bootstrapChannel: 0x51
      ) { initializer in
        invoked.append(initializer)
        return true
      }
      XCTAssertEqual(retried, .prepared(initial))
      XCTAssertEqual(invoked.count, 2)

      // A framework entry cannot be substituted for the launched executable:
      // the handoff reads the process entry's own installer slot and finds no
      // launched-process evidence there.
      XCTAssertEqual(
        process.installer.prepareInitialThread(
          process: &process.images, executable: 0, imageScratch: evidence, base: areaBase,
          area: area, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: stackBase,
          stack: stack, scratch: scratch, bootstrapChannel: 0x51
        ) { _ in true },
        .executableNotLaunched)

      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
    }
  }

  func testStartupDoesNotInvokeInitializersBeforeTheInitialStackExists() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LibTessera", variant: 7, tls: true)
    let executable = try kernel.executable(imports: [("LibTessera", "value")], initializers: true)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 2))
      let firstImage = try XCTUnwrap(process.images.image(at: 0))
      let firstEvidence = try XCTUnwrap(process.installer.threadLocals(of: firstImage))
      let pins = InstallPins()
      let evidence = pins.buffer(process.images.count, firstEvidence)
      let area = pins.pointer(ProcessThreadArea())
      let stack = pins.pointer(ProcessThreadStack())
      let scratch = pins.bytes(32)
      var invoked = 0
      let prepared = process.installer.prepareInitialThread(
        process: &process.images, executable: 1, imageScratch: evidence, base: 1 << 41,
        area: area, requestedStackBytes: 0, defaultStackBytes: 65536,
        stackBase: (1 << 42) + 1, stack: stack, scratch: scratch, bootstrapChannel: 0x51
      ) { _ in
        invoked += 1
        return true
      }
      XCTAssertEqual(prepared, .stackNotMade(.layoutRefused))
      XCTAssertEqual(invoked, 0)
      XCTAssertFalse(stack.pointee.isMade)
      let startupLog = ImageMachineLog(storage: [])
      var machine = LoggedImageMachine(log: startupLog, objects: kernel.objects)
      let processOverlappingArea = process.moduleRecords.baseAddress!.withMemoryRebound(
        to: ProcessThreadArea.self, capacity: 1
      ) { overlapping in
        process.installer.discardInitialThread(
          process: &process.images, area: overlapping, stack: stack, machine: &machine)
      }
      XCTAssertEqual(
        processOverlappingArea,
        ProcessInitialThreadTeardown(stackDiscarded: false, areaDiscarded: false, imagesUnloaded: false))
      XCTAssertFalse(process.isEmpty)
      XCTAssertEqual(
        process.installer.discardInitialThread(
          process: &process.images, area: area, stack: stack, machine: &machine),
        ProcessInitialThreadTeardown(stackDiscarded: true, areaDiscarded: true, imagesUnloaded: true))
      XCTAssertTrue(process.isEmpty)
    }
  }

  func testLoadingThreadStartReprovesTheExactInitialThreadHandoff() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LibTessera", variant: 7, tls: true)
    try kernel.framework("LateAfterStart", variant: 8, tls: true)
    let executable = try kernel.executable(imports: [("LibTessera", "value")], initializers: true)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 2))

      let firstImage = try XCTUnwrap(process.images.image(at: 0))
      let firstEvidence = try XCTUnwrap(process.installer.threadLocals(of: firstImage))
      let pins = InstallPins()
      let evidence = pins.buffer(process.images.count, firstEvidence)
      let area = pins.pointer(ProcessThreadArea())
      let stack = pins.pointer(ProcessThreadStack())
      let prepared = process.installer.prepareInitialThread(
        process: &process.images, executable: 1, imageScratch: evidence, base: 1 << 41,
        area: area, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: 1 << 42,
        stack: stack, scratch: pins.bytes(32), bootstrapChannel: 0x91
      ) { _ in true }
      guard case .prepared(let initial) = prepared else {
        return XCTFail("startup was not prepared: \(prepared)")
      }
      XCTAssertEqual(process.installer.context, .processMainThread)

      // A record overlapping process-owned tables is not pinned handoff
      // evidence at all. The transition refuses before interpreting its
      // bytes as an area or stack and leaves the initializer context alone.
      let processOverlappingArea = process.moduleRecords.baseAddress!.withMemoryRebound(
        to: ProcessThreadArea.self, capacity: 1
      ) { overlapping in
        process.installer.startLoadingThreadImages(
          process: process.images, executable: 1, initial: initial,
          area: UnsafePointer(overlapping), stack: UnsafePointer(stack))
      }
      XCTAssertEqual(processOverlappingArea, .invalid)
      XCTAssertEqual(process.installer.context, .processMainThread)

      // A handoff fact cannot be substituted after preparation. The exact
      // transition is nevertheless safe to repeat for a thread-machine retry.
      let wrongPointer = ProcessInitialThread(
        threadPointer: initial.threadPointer + 8, stack: initial.stack,
        guardRange: initial.guardRange, entry: initial.entry)
      XCTAssertEqual(
        process.installer.startLoadingThreadImages(
          process: process.images, executable: 1, initial: wrongPointer,
          area: UnsafePointer(area), stack: UnsafePointer(stack)),
        .initialThreadFactsMismatch)
      XCTAssertEqual(process.installer.context, .processMainThread)

      // Entry facts are independently admitted again: even the bootstrap
      // argument cannot be substituted after preparation.
      let wrongEntry = ProcessInitialThread(
        threadPointer: initial.threadPointer, stack: initial.stack,
        guardRange: initial.guardRange,
        entry: UserProcessEntry(
          pc: initial.entry.pc, argument: initial.entry.argument + 1,
          typeTag: initial.entry.typeTag, systemCallRange: initial.entry.systemCallRange))
      XCTAssertEqual(
        process.installer.startLoadingThreadImages(
          process: process.images, executable: 1, initial: wrongEntry,
          area: UnsafePointer(area), stack: UnsafePointer(stack)),
        .initialThreadFactsMismatch)
      XCTAssertEqual(process.installer.context, .processMainThread)

      XCTAssertEqual(
        process.installer.startLoadingThreadImages(
          process: process.images, executable: 1, initial: initial,
          area: UnsafePointer(area), stack: UnsafePointer(stack)),
        .started)
      XCTAssertEqual(process.installer.context, .loadingThread)
      XCTAssertEqual(
        process.installer.startLoadingThreadImages(
          process: process.images, executable: 1, initial: initial,
          area: UnsafePointer(area), stack: UnsafePointer(stack)),
        .alreadyStarted)

      // After the exact transition an image is genuinely late: its TLS
      // template is initialized in a thread that exists before the load
      // answer, rather than being retroactively added to startup.
      _ = process.state.addThread()
      let writes = process.state.lateTLSWrites.count
      XCTAssertEqual(process.loadLater("LateAfterStart").load, .loaded(first: 2, count: 1))
      XCTAssertGreaterThan(process.state.lateTLSWrites.count, writes)

      let startupLog = ImageMachineLog(storage: [])
      var machine = LoggedImageMachine(log: startupLog, objects: kernel.objects)
      XCTAssertTrue(
        process.installer.discardInitialThread(
          process: &process.images, area: area, stack: stack, machine: &machine).isComplete)
    }
    XCTAssertTrue(kernel.cache.validate())
  }

  func testLoadingThreadStartRefusesWhileInitializersAreIncomplete() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LibTessera", variant: 7)
    let executable = try kernel.executable(imports: [("LibTessera", "value")], initializers: true)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 2))

      let firstImage = try XCTUnwrap(process.images.image(at: 0))
      let firstEvidence = try XCTUnwrap(process.installer.threadLocals(of: firstImage))
      let pins = InstallPins()
      let evidence = pins.buffer(process.images.count, firstEvidence)
      let area = pins.pointer(ProcessThreadArea())
      let stack = pins.pointer(ProcessThreadStack())
      let prepared = process.installer.prepareInitialThread(
        process: &process.images, executable: 1, imageScratch: evidence, base: 1 << 41,
        area: area, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: 1 << 42,
        stack: stack, scratch: pins.bytes(32), bootstrapChannel: 0x92
      ) { _ in false }
      guard case .initializersNotRun = prepared else {
        return XCTFail("initializer refusal did not stop preparation: \(prepared)")
      }

      // The area and stack are real committed memory, but entry admission is
      // still closed because the first initializer was not invoked. Fabricated
      // entry fields do not matter: admission refuses at the unfinished cursor.
      let entry = UserProcessEntry(
        pc: 0, argument: 0, typeTag: TarwinProcessEntry.typeTag, systemCallRange: 0..<1)
      let initial = ProcessInitialThread(
        threadPointer: area.pointee.threadPointer, stack: stack.pointee.range,
        guardRange: stack.pointee.guardRange, entry: entry)
      XCTAssertEqual(
        process.installer.startLoadingThreadImages(
          process: process.images, executable: 1, initial: initial,
          area: UnsafePointer(area), stack: UnsafePointer(stack)),
        .entryRefused(.initializersIncomplete))
      XCTAssertEqual(process.installer.context, .processMainThread)

      let startupLog = ImageMachineLog(storage: [])
      var machine = LoggedImageMachine(log: startupLog, objects: kernel.objects)
      XCTAssertTrue(
        process.installer.discardInitialThread(
          process: &process.images, area: area, stack: stack, machine: &machine).isComplete)
    }
    XCTAssertTrue(kernel.cache.validate())
  }

  func testInitialThreadTeardownWithdrawsStartupMemoryAndEveryImage() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LibTessera", variant: 7, tls: true)
    let executable = try kernel.executable(imports: [("LibTessera", "value")], initializers: true)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 2))

      let firstImage = try XCTUnwrap(process.images.image(at: 0))
      let firstEvidence = try XCTUnwrap(process.installer.threadLocals(of: firstImage))
      let pins = InstallPins()
      let evidence = pins.buffer(process.images.count, firstEvidence)
      let area = pins.pointer(ProcessThreadArea())
      let stack = pins.pointer(ProcessThreadStack())
      let scratch = pins.bytes(32)
      let prepared = process.installer.prepareInitialThread(
        process: &process.images, executable: 1, imageScratch: evidence, base: 1 << 41,
        area: area, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: 1 << 42,
        stack: stack, scratch: scratch, bootstrapChannel: 0x51
      ) { _ in true }
      guard case .prepared(let initial) = prepared else {
        return XCTFail("startup was not prepared: \(prepared)")
      }
      let areaRange = area.pointee.range
      XCTAssertNotNil(process.state.space.pointee.lookup(initial.threadPointer, write: true, execute: false))
      XCTAssertNotNil(process.state.space.pointee.lookup(initial.stack.lowerBound, write: true, execute: false))
      XCTAssertEqual(protected.liveProcessCount, 1)
      XCTAssertGreaterThan(kernel.cache.holds, 0)

      let startupLog = ImageMachineLog(storage: [])
      var machine = LoggedImageMachine(log: startupLog, objects: kernel.objects)
      let outcome = process.installer.discardInitialThread(
        process: &process.images, area: area, stack: stack, machine: &machine)

      XCTAssertEqual(
        outcome,
        ProcessInitialThreadTeardown(stackDiscarded: true, areaDiscarded: true, imagesUnloaded: true))
      XCTAssertTrue(outcome.isComplete)
      XCTAssertFalse(stack.pointee.isMade)
      XCTAssertFalse(area.pointee.isMade)
      XCTAssertNil(process.state.space.pointee.queryMapping(initial.stack.lowerBound))
      XCTAssertNil(process.state.space.pointee.queryMapping(initial.guardRange.lowerBound))
      XCTAssertNil(process.state.space.pointee.queryMapping(areaRange.lowerBound))
      XCTAssertEqual(startupLog.dataDestroyed, 2)
      XCTAssertEqual(startupLog.revoked.count, 2)
      XCTAssertEqual(startupLog.revoked.map { $0.base }, [initial.stack.lowerBound, areaRange.lowerBound])
      XCTAssertEqual(
        startupLog.revoked.map { $0.size }, [UInt64(initial.stack.count), UInt64(areaRange.count)])

      // Image memory is withdrawn after the two initial-thread objects. The
      // process holds neither module resources nor an executable entitlement.
      XCTAssertTrue(process.isEmpty)
      XCTAssertEqual(protected.liveProcessCount, 0)
      XCTAssertEqual(kernel.cache.holds, 0)
    }
    XCTAssertTrue(kernel.cache.validate())
  }

  func testInitialThreadTeardownReportsAPartialDiscardAndStillUnloadsImages() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LibTessera", variant: 7, tls: true)
    let executable = try kernel.executable(imports: [("LibTessera", "value")], tls: true)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 2))

      let firstImage = try XCTUnwrap(process.images.image(at: 0))
      let firstEvidence = try XCTUnwrap(process.installer.threadLocals(of: firstImage))
      let pins = InstallPins()
      let evidence = pins.buffer(process.images.count, firstEvidence)
      let area = pins.pointer(ProcessThreadArea())
      let stack = pins.pointer(ProcessThreadStack())
      let scratch = pins.bytes(32)
      let areaResult = process.installer.makeMainThreadArea(
        process: process.images, imageScratch: evidence, space: process.state.space,
        base: 1 << 41, objects: kernel.objects, area: area, scratch: scratch)
      guard case .made = areaResult else { return XCTFail("no thread area: \(areaResult)") }
      XCTAssertEqual(
        ProcessMainThreadStack.make(
          requestedBytes: 0, defaultBytes: 65536, space: process.state.space,
          base: 1 << 42, objects: kernel.objects, stack: stack),
        .made)

      // Conflicting ownership already removed the area mapping. Discard must
      // report that exact partial state rather than pretend the object is
      // gone; the independent stack and process images are still withdrawn.
      let partialArea = area.pointee.range
      XCTAssertTrue(
        process.state.space.pointee.unmapRange(
          base: partialArea.lowerBound, size: UInt64(partialArea.count)))
      let startupLog = ImageMachineLog(storage: [])
      var machine = LoggedImageMachine(log: startupLog, objects: kernel.objects)
      let outcome = process.installer.discardInitialThread(
        process: &process.images, area: area, stack: stack, machine: &machine)

      XCTAssertEqual(
        outcome,
        ProcessInitialThreadTeardown(stackDiscarded: true, areaDiscarded: false, imagesUnloaded: true))
      XCTAssertFalse(outcome.isComplete)
      XCTAssertFalse(stack.pointee.isMade)
      XCTAssertTrue(area.pointee.isMade)
      XCTAssertTrue(process.isEmpty)
      XCTAssertEqual(protected.liveProcessCount, 0)
      XCTAssertEqual(kernel.cache.holds, 0)
      XCTAssertEqual(startupLog.dataDestroyed, 1)
    }
  }

  func testTheSlotsBoundTheImagesAProcessHasOpenAndNothingIsFoundBeyondThem() throws {
    let kernel = try InstallKernel()
    try kernel.framework("A", variant: 1)
    try kernel.framework("B", variant: 2)
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected, images: 1)
      XCTAssertEqual(process.loadLater("A").load, .loaded(first: 0, count: 1))
      let finds = process.state.finds.count
      let opened = Array("B".utf8).withUnsafeBytes { process.installer.open(module: $0) }
      guard case .exhausted = opened else { return XCTFail("opened") }
      XCTAssertEqual(process.state.finds.count, finds)
      XCTAssertEqual(kernel.cache.holds, 1)
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
      // The slot is free again.
      XCTAssertEqual(process.loadLater("B").load, .loaded(first: 0, count: 1))
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
    }
  }

  func testALateImageInitializesTLSInEveryExistingThreadBeforePublishingIt() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LateKit", variant: 3, tls: true)
    let executable = try kernel.executable()
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 1))
      // Process creation closes the set of initial images by reserving the
      // late-load surplus. The two threads already exist when the image loads.
      XCTAssertTrue(process.layout.pointee.hasSurplus)
      let firstThread = process.state.addThread()
      let secondThread = process.state.addThread()
      let before = process.layout.pointee

      let made = process.loadLater("LateKit")
      XCTAssertEqual(made.load, .loaded(first: 1, count: 1))
      let image = try XCTUnwrap(made.image)
      let tls = try XCTUnwrap(process.installer.threadLocals(of: image))
      guard case .template(let template) = tls.reservation.tls else { return XCTFail("no template") }
      let base = try process.base(of: image)

      // Three bounded writes per thread (the block is three copy chunks), at
      // exact ascending chunk addresses, and no thread differs.
      XCTAssertEqual(process.state.lateTLSWrites.count, 6)
      for thread in [firstThread, secondThread] {
        let block = thread + UInt64(tls.reservation.blockOffset)
        let writes = process.state.lateTLSWrites.filter {
          $0.0 >= block && $0.0 < block + template.memoryBytes
        }
        XCTAssertEqual(writes.count, 3)
        for chunk in 0..<3 {
          XCTAssertEqual(writes[chunk].0, block + UInt64(chunk * 32))
          XCTAssertEqual(writes[chunk].1, 32)
        }
        let bytes = UnsafeRawBufferPointer(
          start: UnsafeRawPointer(bitPattern: UInt(block)), count: Int(template.memoryBytes))
        XCTAssertEqual(bytes.loadUnaligned(as: UInt64.self), base + CodeImageFixture.relativeTargetRVA)
        // The file-backed template is 0x40 bytes; its TLS memory image is
        // larger. Everything after the file bytes is zeroed BSS.
        for at in Int(template.fileRange.count)..<Int(template.memoryBytes) {
          XCTAssertEqual(bytes[at], 0)
        }
      }

      // The reservation is inside the already reserved surplus, whose size
      // does not change when a late block in it is published.
      XCTAssertEqual(process.layout.pointee.bytesAboveThreadPointer, before.bytesAboveThreadPointer)
      XCTAssertLessThan(
        UInt64(tls.reservation.blockOffset) + template.memoryBytes,
        process.layout.pointee.bytesAboveThreadPointer)
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertEqual(kernel.cache.holds, 0)
  }

  func testLateTLSInitializationRefusesOverlappingThreadMemoryBeforeWriting() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LateKit", variant: 5, tls: true)
    let executable = try kernel.executable()
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 1))
      XCTAssertTrue(process.layout.pointee.hasSurplus)
      let thread = process.state.addThread()
      let made = process.loadLater("LateKit")
      XCTAssertEqual(made.load, .loaded(first: 1, count: 1))
      let image = try XCTUnwrap(made.image)
      let tls = try XCTUnwrap(process.installer.threadLocals(of: image))
      let writes = process.state.lateTLSWrites.count

      // Equal control blocks overlap. Sixty-four bytes apart they do not,
      // but the first thread's TLS block then begins exactly at the second
      // control block. Both shapes fail validation before any user write.
      process.state.threadPointers = [thread, thread]
      XCTAssertFalse(process.installer.provider.initializeLateTLS(image: tls, layout: process.layout.pointee))
      process.state.threadPointers = [thread, thread + 64]
      XCTAssertFalse(process.installer.provider.initializeLateTLS(image: tls, layout: process.layout.pointee))
      XCTAssertEqual(process.state.lateTLSWrites.count, writes)
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertEqual(kernel.cache.holds, 0)
  }

  func testARefusedLateTLSImageKeepsNoConsumedInstance() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LateKit", variant: 6, tls: true)
    let executable = try kernel.executable()
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 1))
      _ = process.state.addThread()
      process.installer.context = .loadingThread
      process.state.failLateTLSWrites = true

      let opened = Array("LateKit".utf8).withUnsafeBytes {
        process.installer.open(module: $0)
      }
      guard case .opened(let image, _) = opened else { return XCTFail("LateKit did not open") }
      let imports = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      XCTAssertNil(process.installer.install(image, imports: imports))
      guard case .threadInitialization = process.installer.lastRefusal else {
        return XCTFail("\(String(describing: process.installer.lastRefusal))")
      }

      // The rollback inside the refused install already consumed the process's
      // attachment and instance hold. The still-open image owns only its cache
      // hold and provider resources; it cannot expose or later end that instance.
      XCTAssertNil(process.installer.instance(of: image))
      process.installer.close(image)
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertEqual(kernel.cache.holds, 0)
  }

  func testALateTLSWriteFailureUnloadsTheImageAndLeavesTheLayoutUnpublished() throws {
    let kernel = try InstallKernel()
    try kernel.framework("LateKit", variant: 4, tls: true)
    let executable = try kernel.executable()
    let protected = try protectedData(images: 8)
    try protected.machine.run(cpu: 0) {
      let process = try InstallProcess(kernel, in: protected)
      XCTAssertEqual(process.launch(executable).load, .loaded(first: 0, count: 1))
      XCTAssertTrue(process.layout.pointee.hasSurplus)
      _ = process.state.addThread()
      let before = process.layout.pointee
      let holds = kernel.cache.holds

      process.state.failLateTLSWrites = true
      XCTAssertEqual(process.loadLater("LateKit").load, .refused(.install))
      guard case .threadInitialization = process.installer.lastRefusal else {
        return XCTFail("\(String(describing: process.installer.lastRefusal))")
      }
      XCTAssertEqual(process.layout.pointee.bytesAboveThreadPointer, before.bytesAboveThreadPointer)
      XCTAssertEqual(process.images.count, 1)
      XCTAssertEqual(kernel.cache.holds, holds)

      // The failure is transient to the process: when the user-copy path can
      // write, the same module loads and initializes the thread.
      process.state.failLateTLSWrites = false
      let made = process.loadLater("LateKit")
      XCTAssertEqual(made.load, .loaded(first: 1, count: 1))
      XCTAssertNil(process.installer.lastRefusal)
      process.images.unloadAll(installer: &process.installer)
      XCTAssertTrue(process.isEmpty)
    }
    XCTAssertEqual(kernel.cache.holds, 0)
  }
}
