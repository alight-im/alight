// Concrete uses of the loader-memory generic compositions, compiled only by
// `loader-memory/check-embedded.sh`. Embedded Swift checks a generic body
// for allocation only where it is specialized; without these probes the
// gate would not prove the instance data, mapping, load, launch, TLS,
// catalog-provider, installer and process code-fault compositions
// allocation-free. The probes are part of no product and are never run:
// their inputs are wild typed pointers, so only the specialized bodies
// matter, not any runtime state.

import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderLinking
import TarwinMM
import TarwinSecurity
import TarwinSecurityKernel

struct LoaderMemoryProbeMachine: ImageDataMachine, CompileServiceCodeMachine {
  mutating func readImagePage(
    fileOffset: UInt64, into frame: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool { false }
  mutating func revokeTranslations(
    space: UnsafePointer<UserAddressSpace>, base: UInt64, size: UInt64
  ) {}
  mutating func readFrozenCodeChunk(
    object: MemoryObjectHandle, chunk: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }
  mutating func copyLocalDevicePublicKey(into output: UnsafeMutableRawBufferPointer) -> Bool {
    false
  }
  func spaceIsCompileServiceCreator(
    _ space: UnsafePointer<UserAddressSpace>, process: UInt64
  ) -> Bool { false }
  func train(in space: UnsafePointer<UserAddressSpace>) -> TarwinTrainVersion? {
    TarwinTrainVersion(year: 26, month: 11, week: 1)
  }
  func effectiveEntitlements(
    in space: UnsafePointer<UserAddressSpace>
  ) -> CompileServiceTargetEntitlements {
    CompileServiceTargetEntitlements(signedMask: 0, jobCeiling: 0)
  }
  mutating func destroyCodeObject(_ object: MemoryObjectHandle) {}
  mutating func destroyDataObject(_ object: MemoryObjectHandle) {}
}

struct LoaderMemoryProbeTLSWriter: LateTLSUserWriter {
  mutating func writeUser(address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool { false }
}

struct LoaderMemoryProbeFeatureProvider: CPUFeatureByteProvider {
  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? { nil }
}

struct LoaderMemoryProbeSigner: StoragePointerSigner {
  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? { nil }
}

struct LoaderMemoryProbePort: ProtectedMemoryPort {
  typealias InterruptState = UInt64
  var cpuCount: Int { 1 }
  var pageWordCount: Int { 2048 }
  var wordCount: Int { 2048 }
  func currentCPU() -> Int? { 0 }
  func maskInterrupts() -> UInt64 { 0 }
  func restoreInterrupts(_ state: UInt64) {}
  func spinPause() {}
  func load(_ word: Int) -> UInt64 { 0 }
  func openAlias(forWord word: Int) -> Bool { false }
  func store(_ word: Int, _ value: UInt64) -> Bool { false }
  func closeAlias() -> Bool { false }
}

struct LoaderMemoryProbeKernel: ImageLoadKernel, KernelImageLoadPlatform {
  typealias Machine = LoaderMemoryProbeMachine
  typealias Binder = PlainImageBinder<LoaderMemoryProbeFeatureProvider>

  var machine: UInt16 { ElfMachine.aarch64 }

  mutating func lockCatalog() -> UnsafeMutablePointer<ImageCatalog> {
    UnsafeMutablePointer<ImageCatalog>(bitPattern: 0x1000)!
  }
  mutating func unlockCatalog() {}
  mutating func acquireCatalogLock() {}
  mutating func releaseCatalogLock() {}
  mutating func acquireTrustSharedLock() {}
  mutating func releaseTrustSharedLock() {}
  mutating func acquireTrustExclusiveLock() {}
  mutating func releaseTrustExclusiveLock() {}
  mutating func acquireImageCacheLock() {}
  mutating func releaseImageCacheLock() {}
  mutating func judge(_ file: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer)
    -> LoaderExecutionAdmission?
  { nil }
  mutating func judgeExecutable(_ file: UnsafeRawBufferPointer, processVScale: UInt8?)
    -> LoaderExecutionAdmission?
  { nil }
  mutating func awaitJudgement() -> Bool { false }
  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? { nil }
  mutating func free(_ memory: UnsafeMutableRawBufferPointer) {}
  mutating func randomWord() -> UInt64 { 0 }
  mutating func acquire(_ code: NativeExecutableSegment) -> ImageInstanceAcquire { .noInstance }
  mutating func release(_ hold: ImageInstanceHold) -> ImageInstanceRelease { .refused }
  mutating func imageMachine(file: UnsafeRawBufferPointer, code: NativeExecutableSegment)
    -> LoaderMemoryProbeMachine
  { LoaderMemoryProbeMachine() }
  func binderScratchByteCount(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory
  ) -> Int? { nil }
  mutating func binder(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, framework: Bool,
    directory: LoaderDirectory, section: UnsafeRawBufferPointer,
    imports: UnsafeBufferPointer<UInt64>, tls: ImageTLSReservation,
    context: ImageInitializerContext, scratch: UnsafeMutableRawBufferPointer
  ) -> PlainImageBinder<LoaderMemoryProbeFeatureProvider>? { nil }
  mutating func initializeLateTLS(image: ProcessTLSImage, layout: StaticTLSLayout) -> Bool { false }
}

private func probeMutable<T: ~Copyable>(_ type: T.Type, _ address: Int) -> UnsafeMutablePointer<T> {
  UnsafeMutablePointer<T>(bitPattern: address)!
}

private func probeValue<T>(_ type: T.Type, _ address: Int) -> T {
  UnsafePointer<T>(bitPattern: address)!.pointee
}

private func probeBuffer<T>(_ type: T.Type, _ address: Int, count: Int)
  -> UnsafeMutableBufferPointer<T>
{
  UnsafeMutableBufferPointer(
    start: UnsafeMutablePointer<T>(bitPattern: address), count: count)
}

private func probeRawBuffer(_ address: Int, count: Int) -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: address), count: count)
}

private func probeConstRawBuffer(_ address: Int, count: Int) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: address), count: count)
}

/// The instance-data composition: template, clone attachment, the loader's
/// staged writes, detach and template discard.
@_cdecl("tarwin_loadermemory_probe_instance_data")
func instanceDataProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  var machine = LoaderMemoryProbeMachine()
  let image = probeValue(InspectedImage.self, 0x2000)
  let code = probeValue(NativeExecutableSegment.self, 0x3000)
  let file = probeConstRawBuffer(0x4000, count: 1)
  let objects = UnsafePointer(probeMutable(MemoryObjectSpace.self, 0x5000))
  let space = UnsafePointer(probeMutable(UserAddressSpace.self, 0x6000))
  let state = probeMutable(ImageDataState.self, 0x7000)
  let process = probeMutable(ImageProcessData.self, 0x8000)
  let protections = UnsafeBufferPointer(
    start: UnsafePointer<UInt8>(bitPattern: 0x9000), count: 1)
  let staging = probeRawBuffer(0xa000, count: 1)
  var completed = 0
  if ImageInstanceData.makeTemplate(
    image, file: file, code: code, reservationBytes: 1, objects: objects, state: state)
  {
    completed += 1
  }
  if ImageInstanceData.attach(
    protections: protections, space: space, base: 0, objects: objects, state: state,
    process: process, machine: &machine) == .attached
  {
    completed += 1
  }
  if ImageInstanceData.write(
    image, file: file, objects: objects, state: UnsafePointer(state), process: process,
    staging: staging,
    body: { _, _ in true }) == .written
  {
    completed += 1
  }
  if ImageInstanceData.detach(
    protections: protections, space: space, objects: objects, state: state, process: process,
    machine: &machine)
  {
    completed += 1
  }
  if ImageInstanceData.discardTemplate(state: state, machine: &machine) { completed += 1 }
  return completed
}

/// The whole instance load and unload composition of `KernelProtectedData`.
@_cdecl("tarwin_loadermemory_probe_instance_load")
func instanceLoadProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  var machine = LoaderMemoryProbeMachine()
  let protected = probeValue(
    KernelProtectedData<LoaderMemoryProbePort>.self, 0x10000)
  let image = probeValue(InspectedImage.self, 0x2000)
  let code = probeValue(NativeExecutableSegment.self, 0x3000)
  let file = probeConstRawBuffer(0x4000, count: 1)
  let objects = UnsafePointer(probeMutable(MemoryObjectSpace.self, 0x5000))
  let storage = probeValue(ImageInstanceStorage.self, 0x11000)
  let target = probeValue(ImageProcessTarget.self, 0x12000)
  let instance = probeValue(ImageProcessInstance.self, 0x13000)
  let protections = UnsafeBufferPointer(
    start: UnsafePointer<UInt8>(bitPattern: 0x9000), count: 1)
  let staging = probeRawBuffer(0xa000, count: 1)
  let frame = probeBuffer(UInt8.self, 0xb000, count: 1)
  var completed = 0
  if case .loaded = protected.loadProcess(
    image, file: file, code: code, train: 0, protections: protections, objects: objects,
    storage: storage, target: target, staging: staging, frame: frame, machine: &machine,
    writes: { _, _ in true })
  {
    completed += 1
  }
  if protected.unloadProcess(
    instance, code: code, protections: protections, objects: objects, storage: storage,
    target: target, frame: frame, machine: &machine)
  {
    completed += 1
  }

  return completed
}

/// The code-population composition: budgeted verified page-in, sealing and
/// the mapping's own operations.
@_cdecl("tarwin_loadermemory_probe_populate")
func populateProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  var machine = LoaderMemoryProbeMachine()
  let protected = probeValue(
    KernelProtectedData<LoaderMemoryProbePort>.self, 0x10000)
  let code = probeValue(NativeExecutableSegment.self, 0x3000)
  let objects = UnsafePointer(probeMutable(MemoryObjectSpace.self, 0x5000))
  let state = probeMutable(ImageCodeState.self, 0x14000)
  let attachments = probeBuffer(ImageAttachment.self, 0x15000, count: 1)
  let frame = probeBuffer(UInt8.self, 0xb000, count: 1)
  let reference = probeValue(CodeSigningReference.self, 0x16000)
  let nodes = UnsafeBufferPointer(
    start: UnsafePointer<BlakeCv>(bitPattern: 0x17000), count: 1)
  let witnessScratch = probeRawBuffer(0x18000, count: 1)
  let protections = UnsafeBufferPointer(
    start: UnsafePointer<UInt8>(bitPattern: 0x9000), count: 1)
  guard
    var mapping = ImageInstanceMapping(
      code: code, objects: objects, state: state, attachments: attachments, attachment: 0,
      frame: frame, machine: machine)
  else { return 0 }
  var completed = 0
  if mapping.sealData(protections: protections) { completed += 1 }
  if mapping.readCodePage(fileOffset: 0) != nil { completed += 1 }
  let page = probeBuffer(UInt8.self, 0x19000, count: 1)
  if mapping.publishCodePage(pageRVA: 0, frame: page) { completed += 1 }
  mapping.discardCodePage(page)
  if mapping.mapCode() { completed += 1 }
  if case .mapped = protected.populateImageCode(
    code, image: reference, nodes: nodes, witnessScratch: witnessScratch, pageBudget: 1,
    memory: &mapping)
  {
    completed += 1
  }
  if mapping.detach() { completed += 1 }
  mapping.withdraw()
  machine = mapping.machine
  return completed
}

/// The launch composition with both the plain and the AArch64 binder.
@_cdecl("tarwin_loadermemory_probe_launch")
func launchProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  var machine = LoaderMemoryProbeMachine()
  let protected = probeValue(
    KernelProtectedData<LoaderMemoryProbePort>.self, 0x10000)
  let image = probeValue(InspectedImage.self, 0x2000)
  let code = probeValue(NativeExecutableSegment.self, 0x3000)
  let directory = probeValue(LoaderDirectory.self, 0x1a000)
  let tls = probeValue(ImageTLSReservation.self, 0x1b000)
  let storage = probeValue(ImageInstanceStorage.self, 0x11000)
  let target = probeValue(ImageProcessTarget.self, 0x12000)
  let placement = probeValue(ImagePlacementReservation.self, 0x1c000)
  let admission = probeValue(LoaderExecutionAdmission.self, 0x1d000)
  let launched = probeValue(ImageProcessLaunched.self, 0x1e000)
  let file = probeConstRawBuffer(0x4000, count: 1)
  let section = probeConstRawBuffer(0x1f000, count: 1)
  let features = probeConstRawBuffer(0x20000, count: 1)
  let objects = UnsafePointer(probeMutable(MemoryObjectSpace.self, 0x5000))
  let plan = probeBuffer(UInt8.self, 0x21000, count: 1)
  let protection = ImageProtectionPlanBuffers(
    sharingPlan: probeBuffer(UInt8.self, 0x22000, count: 1),
    relroPlan: probeBuffer(UInt8.self, 0x23000, count: 1),
    coverage: probeBuffer(UInt16.self, 0x24000, count: 1),
    output: probeBuffer(UInt8.self, 0x25000, count: 1))
  let staging = probeRawBuffer(0xa000, count: 1)
  let frame = probeBuffer(UInt8.self, 0xb000, count: 1)
  let imports = UnsafeBufferPointer(
    start: UnsafePointer<UInt64>(bitPattern: 0x26000), count: 0)
  let plainRuntime = UnsafeBufferPointer(
    start: UnsafePointer<ResolvedRuntimeBinding>(bitPattern: 0x27000), count: 0)
  let armRuntime = UnsafeBufferPointer(
    start: UnsafePointer<ResolvedArmRuntimeBinding>(bitPattern: 0x28000), count: 0)
  let emptyPlan = UnsafeBufferPointer(
    start: UnsafePointer<UInt8>(bitPattern: 0x9000), count: 1)
  var plainBinder = PlainImageBinder(
    machine: ElfMachine.aarch64, directory: directory, section: section,
    imageRole: .ordinary, importAddresses: imports, runtimeBindings: plainRuntime,
    trustedFeatures: features, tls: tls, initializerContext: .processMainThread,
    dispatchScratch: probeRawBuffer(0x29000, count: 1),
    featureScratch: probeRawBuffer(0x2a000, count: 1),
    exceptionScratch: probeRawBuffer(0x2b000, count: 1),
    rollback: probeRawBuffer(0x2c000, count: 1),
    provider: LoaderMemoryProbeFeatureProvider())
  var armBinder = ArmImageBinder(
    directory: directory, section: section, imageRole: .ordinary,
    importAddresses: imports, runtimeBindings: armRuntime,
    trustedFeatures: features, tls: tls, initializerContext: .processMainThread,
    scratch: probeRawBuffer(0x29000, count: 1),
    exceptionScratch: probeRawBuffer(0x2b000, count: 1),
    rollback: probeRawBuffer(0x2c000, count: 1),
    signer: LoaderMemoryProbeSigner(), provider: LoaderMemoryProbeFeatureProvider())
  var completed = 0
  if case .loaded = protected.loadBoundProcess(
    image, file: file, code: code, train: 0, plan: plan, protection: protection,
    objects: objects, storage: storage, target: target, placement: placement,
    staging: staging, frame: frame, machine: &machine, binder: &plainBinder)
  {
    completed += 1
  }
  if case .loaded = protected.loadBoundProcess(
    image, file: file, code: code, train: 0, plan: plan, protection: protection,
    objects: objects, storage: storage, target: target, placement: placement,
    staging: staging, frame: frame, machine: &machine, binder: &armBinder)
  {
    completed += 1
  }
  if case .launched = protected.launchExecutable(
    owner: 0, admission: admission, jobCeiling: 0, file: file, code: code, train: 0,
    plan: plan, protection: protection, objects: objects, storage: storage, target: target,
    placement: placement, staging: staging, frame: frame, machine: &machine,
    binder: &plainBinder)
  {
    completed += 1
  }
  if case .launched = protected.launchExecutable(
    owner: 0, admission: admission, jobCeiling: 0, file: file, code: code, train: 0,
    plan: plan, protection: protection, objects: objects, storage: storage, target: target,
    placement: placement, staging: staging, frame: frame, machine: &machine,
    binder: &armBinder)
  {
    completed += 1
  }
  if protected.endLaunchedProcess(
    launched, code: code, plan: emptyPlan, objects: objects, storage: storage,
    target: target, frame: frame, machine: &machine)
  {
    completed += 1
  }

  return completed
}

/// The thread-local-storage compositions: late initialization into existing
/// threads and the main thread's area.
@_cdecl("tarwin_loadermemory_probe_tls")
func tlsProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  var machine = LoaderMemoryProbeMachine()
  var writer = LoaderMemoryProbeTLSWriter()
  let layout = probeValue(StaticTLSLayout.self, 0x2d000)
  let image = probeValue(ProcessTLSImage.self, 0x2e000)
  let objects = UnsafePointer(probeMutable(MemoryObjectSpace.self, 0x5000))
  let space = UnsafePointer(probeMutable(UserAddressSpace.self, 0x6000))
  let area = probeMutable(ProcessThreadArea.self, 0x2f000)
  let threads = UnsafeBufferPointer(
    start: UnsafePointer<UInt64>(bitPattern: 0x30000), count: 1)
  let images = UnsafeBufferPointer(
    start: UnsafePointer<ProcessTLSImage>(bitPattern: 0x31000), count: 1)
  let scratch = probeRawBuffer(0x32000, count: 1)
  let orderScratch = probeBuffer(Int.self, 0x33000, count: 1)
  var completed = 0
  if ProcessLateTLS.initialize(
    layout: layout, image: image, threadPointers: threads, objects: objects,
    scratch: scratch, orderScratch: orderScratch, writer: &writer) == .initialized
  {
    completed += 1
  }
  if case .made = ProcessMainThreadArea.make(
    layout: layout, images: images, space: space, base: 0, objects: objects, area: area,
    scratch: scratch)
  {
    completed += 1
  }
  if ProcessMainThreadArea.discard(space: space, area: area, machine: &machine) {
    completed += 1
  }
  let stack = probeMutable(ProcessThreadStack.self, 0x49000)
  if ProcessMainThreadStack.make(
    requestedBytes: 0, defaultBytes: 65536, space: space, base: 0, objects: objects,
    stack: stack) == .made
  {
    completed += 1
  }
  if ProcessMainThreadStack.discard(space: space, stack: stack, machine: &machine) {
    completed += 1
  }
  return completed
}

/// The kernel-owned shared trust/catalog/cache state behind catalog
/// providers. The probe uses wild memory like the others: its purpose is to
/// specialize every lifecycle and `ImageLoadKernel` edge for the embedded
/// allocation gate, never to run.
@_cdecl("tarwin_loadermemory_probe_kernel_image_state")
func kernelImageStateProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  let trust = probeMutable(KernelImageTrust.self, 0x4a000)
  let catalog = probeMutable(ImageCatalog.self, 0x4b000)
  let cache = probeMutable(ImageInstanceCache.self, 0x4c000)
  guard
    var state = KernelImageLoadState(
      platform: LoaderMemoryProbeKernel(), trust: trust, catalog: catalog,
      cache: cache, finalization: nil)
  else { return 0 }
  let bytes = probeConstRawBuffer(0x4000, count: 1)
  let name = probeConstRawBuffer(0x36000, count: 1)
  let code = probeValue(NativeExecutableSegment.self, 0x3000)
  _ = state.installFramework(name: name, file: bytes)
  _ = state.installRevocations(bytes)
  _ = state.enrollPinnedRoot(bytes, as: .tesseraRelease)
  _ = state.enrollBootRoot(bytes, as: .tesseraRelease)
  _ = state.withdrawRoot(bytes)
  _ = state.setDeveloperMode(false)
  _ = state.setTime(0)
  _ = state.judge(bytes, name: name)
  _ = state.judgeExecutable(bytes, processVScale: nil)
  if case .held(let hold) = state.acquire(code) {
    _ = state.release(hold)
  }
  _ = state.lockCatalog()
  state.unlockCatalog()
  _ = state.reclaimIdleFramework()
  _ = state.removeFramework(name: name)
  _ = state.snapshot()

  // The production use of the state is as a process provider's kernel. Use
  // it generically here as well so the embedded gate checks that composition,
  // not only the state's own methods.
  let space = UnsafePointer(probeMutable(UserAddressSpace.self, 0x6000))
  let reservations = probeBuffer(Range<UInt64>.self, 0x35000, count: 1)
  var provider = CatalogImageProvider(
    kernel: state, space: space, reservations: reservations, processVScale: nil)
  if case .found = provider.find(module: name) { return 2 }
  if case .found = provider.findExecutable(bytes) { return 3 }
  return 1
}

/// The catalog provider and the process installer over it.
@_cdecl("tarwin_loadermemory_probe_installer")
func installerProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  let protected = probeValue(
    KernelProtectedData<LoaderMemoryProbePort>.self, 0x10000)
  let space = UnsafePointer(probeMutable(UserAddressSpace.self, 0x6000))
  let objects = UnsafePointer(probeMutable(MemoryObjectSpace.self, 0x5000))
  let layout = probeMutable(StaticTLSLayout.self, 0x34000)
  let frame = probeBuffer(UInt8.self, 0xb000, count: 1)
  let reservations = probeBuffer(Range<UInt64>.self, 0x35000, count: 1)
  var provider = CatalogImageProvider(
    kernel: LoaderMemoryProbeKernel(), space: space, reservations: reservations,
    processVScale: nil)
  var completed = 0
  let file = probeConstRawBuffer(0x4000, count: 1)
  if case .found = provider.findExecutable(file) { completed += 1 }
  let module = probeConstRawBuffer(0x36000, count: 1)
  if case .found = provider.find(module: module) { completed += 1 }
  if provider.reclaimIdleImage() { completed += 1 }

  typealias ProbeProvider = CatalogImageProvider<LoaderMemoryProbeKernel>
  let slots = probeBuffer(ProcessImageSlot<LoaderMemoryProbeMachine>.self, 0x37000, count: 1)
  var installer = ProcessImageMemoryInstaller<LoaderMemoryProbePort, ProbeProvider>(
    protected: protected, provider: provider, slots: slots, objects: objects, space: space,
    layout: layout, frame: frame)
  let owner = probeValue(ProcessImageOwner.self, 0x38000)
  let admission = probeValue(LoaderExecutionAdmission.self, 0x1d000)
  let resources = probeValue(
    ProcessImageResources<LoaderMemoryProbeMachine>.self, 0x39000)
  switch installer.openExecutable(admission, resources: resources, owner: owner) {
  case .opened(let image, _):
    let imports = UnsafeBufferPointer(
      start: UnsafePointer<UInt64>(bitPattern: 0x26000), count: 0)
    if installer.install(image, imports: imports) != nil {
      completed += 1
      let witnesses = probeRawBuffer(0x3a000, count: 16 * 54 * 32)
      if installer.populateCode(of: image, frame: frame, witnessScratch: witnesses, pageBudget: 1)
        != nil
      { completed += 1 }
      // The fault entry point is a separate generic composition: it proves
      // the process address against the exact code extent and enforces the
      // same page-in memory ownership before population. Specialize it here
      // so the embedded gate proves that path allocation-free as well.
      if let placement = installer.placement(of: image), let code = installer.code(of: image) {
        let faultAt = placement.range.lowerBound + code.rva
        if installer.faultCode(
          of: image, address: faultAt, frame: frame, witnessScratch: witnesses, pageBudget: 1)
          != nil
        { completed += 1 }
      }
    }
    installer.remove(image)
    installer.close(image)
    completed += 1
  default: break
  }
  if installer.finishLoad(context: .processMainThread) { completed += 1 }

  // The batch closure composition: placement ahead of install, one atomic
  // resolution and the ordered installs with their rollback.
  let closureImages = probeBuffer(LinkClosureImage.self, 0x3b000, count: 1)
  let closureSlots = UnsafeBufferPointer(start: UnsafePointer<Int>(bitPattern: 0x3c000), count: 1)
  let closureOrder = UnsafeBufferPointer(
    start: UnsafePointer<LoaderImageLoadStep>(bitPattern: 0x3d000), count: 1)
  let closureWords = probeBuffer(UInt64.self, 0x3e000, count: 1)
  let closureStarts = UnsafeBufferPointer(start: UnsafePointer<UInt64>(bitPattern: 0x3f000), count: 2)
  let closureHandles = probeBuffer(Optional<ImageModuleHandle>.self, 0x40000, count: 1)
  let closureMarks = probeBuffer(UInt32.self, 0x41000, count: 1)
  let closureInstalled = probeBuffer(Optional<ProcessImageInstalled>.self, 0x42000, count: 1)
  let moduleRecords = probeBuffer(ImageModuleRecord.self, 0x43000, count: 1)
  var modules = ImageModuleTable(records: moduleRecords)
  if installer.placeOpen(0) { completed += 1 }
  if installer.placement(of: 0) != nil { completed += 1 }
  installer.unplaceOpen(0)
  if case .installed = installer.installLinkClosure(
    images: closureImages, slots: closureSlots, order: closureOrder,
    addresses: LinkClosureImportAddresses(
      words: closureWords, starts: closureStarts),
    handles: closureHandles, orderMarks: closureMarks, moduleRecords: moduleRecords,
    modules: &modules,
    installed: closureInstalled)
  {
    completed += 1
  }

  // The composed batch-publication edge is generic over the same installer.
  // Specialize it as well: its rollback and ProcessImageSet adoption are
  // production kernel code and must remain allocation-free.
  let processEntries = probeBuffer(Optional<ProcessImageEntry<Int>>.self, 0x44000, count: 1)
  let processFrames = probeBuffer(Optional<ProcessImageFrame<Int>>.self, 0x45000, count: 1)
  let processRegistrations = probeBuffer(ProcessImageRecord.self, 0x46000, count: 1)
  let publicationRecords = probeBuffer(ProcessImageRecords.self, 0x47000, count: 1)
  // The process's table is a separate owner even in the probe: the direct
  // batch specialization above already pinned `moduleRecords` to its own
  // table, and two tables never share one backing store.
  let processModuleRecords = probeBuffer(ImageModuleRecord.self, 0x48000, count: 1)
  guard
    var process = ProcessImageSet<ProcessImageMemoryInstaller<LoaderMemoryProbePort, ProbeProvider>>(
      entries: processEntries, frames: processFrames, modules: processModuleRecords,
      registrations: processRegistrations)
  else { return completed }
  if case .published = installer.installAndAdoptLinkClosure(
    process: &process, images: closureImages, slots: closureSlots, order: closureOrder,
    addresses: LinkClosureImportAddresses(words: closureWords, starts: closureStarts),
    handles: closureHandles, orderMarks: closureMarks, moduleRecords: processModuleRecords,
    installed: closureInstalled, closureRecords: publicationRecords,
    context: .processMainThread)
  {
    completed += 1
  }

  // The whole discover-plan-install-publish operation is production kernel
  // control flow as well. Give every scratch role its own pinned extent and
  // specialize it once; the wild input is never executed, but the embedded
  // gate proves the operation remains allocation-free end to end.
  let discoveryEntries = probeBuffer(LinkClosureDiscoveryEntry.self, 0x50000, count: 1)
  let discoveryBuckets = probeBuffer(UInt32.self, 0x51000, count: 1)
  let discoveryChains = probeBuffer(UInt32.self, 0x52000, count: 1)
  let discoverySorted = probeBuffer(UInt32.self, 0x53000, count: 1)
  let discoveryImages = probeBuffer(LinkClosureImage.self, 0x54000, count: 1)
  let discoverySlots = probeBuffer(Int.self, 0x55000, count: 1)
  let discoveryModuleImages = probeBuffer(LinkModuleImage.self, 0x56000, count: 1)
  let discoveryStarts = probeBuffer(UInt64.self, 0x57000, count: 2)
  let planEdges = probeBuffer(LoaderDependencyEdge.self, 0x58000, count: 1)
  let planNodes = probeBuffer(LoaderDependencyNode.self, 0x59000, count: 1)
  let planOrder = probeBuffer(LoaderImageLoadStep.self, 0x5a000, count: 1)
  let planIndegree = probeBuffer(UInt32.self, 0x5b000, count: 1)
  let planQueue = probeBuffer(UInt32.self, 0x5c000, count: 1)
  let planEdgeStarts = probeBuffer(UInt32.self, 0x5d000, count: 2)
  let loadWords = probeBuffer(UInt64.self, 0x5e000, count: 1)
  let loadHandles = probeBuffer(Optional<ImageModuleHandle>.self, 0x5f000, count: 1)
  let loadMarks = probeBuffer(UInt32.self, 0x60000, count: 1)
  let loadInstalled = probeBuffer(Optional<ProcessImageInstalled>.self, 0x61000, count: 1)
  let loadPublicationRecords = probeBuffer(ProcessImageRecords.self, 0x62000, count: 1)
  let loadStorage = LinkClosureLoadStorage(
    discovery: LinkClosureDiscoveryStorage(
      entries: discoveryEntries, buckets: discoveryBuckets, chains: discoveryChains,
      sorted: discoverySorted, images: discoveryImages, slots: discoverySlots,
      moduleImages: discoveryModuleImages, importStarts: discoveryStarts),
    edges: planEdges, nodes: planNodes, order: planOrder, indegree: planIndegree,
    queue: planQueue, edgeStarts: planEdgeStarts, importWords: loadWords,
    handles: loadHandles, orderMarks: loadMarks, installed: loadInstalled,
    closureRecords: loadPublicationRecords)
  if case .published = installer.loadLinkClosure(
    root: 0, process: &process, storage: loadStorage, moduleRecords: processModuleRecords)
  {
    completed += 1
  }

  // Startup preparation composes the TLS area, initial stack, initializer
  // cursor and executable-entry admission. Its invocation edge is specialized
  // here as false-before-entry, proving the retry path allocation-free too.
  let startupArea = probeMutable(ProcessThreadArea.self, 0x49000)
  let startupStack = probeMutable(ProcessThreadStack.self, 0x4a000)
  let startupImages = probeBuffer(ProcessTLSImage.self, 0x4b000, count: 1)
  let startupScratch = probeRawBuffer(0x4c000, count: 1)
  if case .prepared = installer.prepareInitialThread(
    process: &process, executable: 0, imageScratch: startupImages, base: 0,
    area: startupArea, requestedStackBytes: 0, defaultStackBytes: 65536, stackBase: 0,
    stack: startupStack, scratch: startupScratch, bootstrapChannel: 0,
    invoke: { _ in false })
  {
    completed += 1
  }

  // The process-lifetime composition is itself production control flow: it
  // owns the image set together with the installer and, for a late framework
  // load, couples publication to the exact loading-thread initializer drain.
  // Specialize the complete edge rather than only its lower-level pieces.
  let compositionSlots = probeBuffer(
    ProcessImageSlot<LoaderMemoryProbeMachine>.self, 0x63000, count: 1)
  let compositionLayout = probeMutable(StaticTLSLayout.self, 0x64000)
  let compositionFrame = probeBuffer(UInt8.self, 0x65000, count: 1)
  let compositionEntries = probeBuffer(
    Optional<ProcessImageEntry<Int>>.self, 0x66000, count: 1)
  let compositionFrames = probeBuffer(
    Optional<ProcessImageFrame<Int>>.self, 0x67000, count: 1)
  let compositionModules = probeBuffer(ImageModuleRecord.self, 0x68000, count: 1)
  let compositionRegistrations = probeBuffer(ProcessImageRecord.self, 0x69000, count: 1)
  let compositionProvider = CatalogImageProvider(
    kernel: LoaderMemoryProbeKernel(), space: space, reservations: reservations,
    processVScale: nil)
  guard
    var composition = ProcessImageLoader<LoaderMemoryProbePort, ProbeProvider>(
      protected: protected, provider: compositionProvider, slots: compositionSlots,
      objects: objects, space: space, layout: compositionLayout, frame: compositionFrame,
      entries: compositionEntries, frames: compositionFrames,
      modules: compositionModules, registrations: compositionRegistrations,
      context: .loadingThread)
  else { return completed }
  if case .openMissing = composition.loadFrameworkClosure(
    module: module, storage: loadStorage, moduleRecords: compositionModules,
    invoke: { _ in false })
  {
    completed += 1
  }
  if case .completed = composition.runLoadingThreadInitializers(invoke: { _ in false }) {
    completed += 1
  }
  return completed
}

/// The compile-service code-memory composition: paired creation, filling,
/// creator-only writable mapping, frozen measurement, device sealing,
/// executable mapping and verified restored-frame page-in.
@_cdecl("tarwin_loadermemory_probe_compile_service_code")
func compileServiceCodeProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  var role = CompileServiceRole()
  guard
    role.assign(
      process: 1, launchAuthority: true, signer: .release, systemProfile: true,
      certifiedInstallation: true, signerRevoked: false) == .assigned,
    let proof = role.proof(for: 1),
    let train = TarwinTrainVersion(year: 26, month: 11, week: 1)
  else { return 0 }

  let machine = LoaderMemoryProbeMachine()
  let objects = UnsafePointer(probeMutable(MemoryObjectSpace.self, 0x5000))
  let space = UnsafePointer(probeMutable(UserAddressSpace.self, 0x6000))
  guard
    var code = CompileServiceCodeMemory(
      id: 1, kind: .dynamicTIR, architecture: .x64, pageCount: 1,
      creator: proof, role: role, objects: objects, machine: machine)
  else { return 0 }

  var completed = 0
  let input = probeConstRawBuffer(0x4d000, count: 1)
  if code.write(at: 0, from: input, by: proof, role: role, objects: objects) {
    completed += 1
  }
  if code.mapWritable(
    in: space, objects: objects, fixedBase: nil, dynamicBase: 0,
    by: proof, role: role) != nil
  {
    completed += 1
  }
  _ = code.unmapWritable(in: space, base: 0)

  let nodes = probeBuffer(BlakeCv.self, 0x4e000, count: 7)
  let measureScratch = probeRawBuffer(0x4f000, count: 1024)
  if code.freezeAndMeasure(by: proof, role: role, nodes: nodes, scratch: measureScratch)
    == .measured
  {
    completed += 1
  }
  if code.mapReadOnly(in: space, objects: objects, fixedBase: nil, dynamicBase: 0) != nil {
    completed += 1
  }
  _ = code.unmapReadOnly(in: space, base: 0)

  let signature = probeConstRawBuffer(0x50000, count: deviceSignatureByteCount)
  let work = probeBuffer(Int32.self, 0x51000, count: 2048)
  if code.sealWithDeviceSignature(
    by: proof, role: role, train: train, signature: signature, work: work,
    objects: objects) == .sealed
  {
    completed += 1
  }
  if case .mapped = code.mapExecutable(
    in: space, objects: objects, fixedBase: nil, dynamicBase: 0,
    wanted: MappingRights(writable: false, executable: true, user: true))
  {
    completed += 1
  }
  _ = code.unmapExecutable(in: space, base: 0)

  let frame = probeBuffer(UInt8.self, 0x52000, count: 4096)
  let witnesses = probeRawBuffer(0x53000, count: 4096)
  if code.verifyFrameForPageIn(
    page: 0, frame: frame, nodes: UnsafeBufferPointer(nodes), witnessScratch: witnesses)
    != nil
  {
    completed += 1
  }
  return completed
}
