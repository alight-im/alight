import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderLinking
import TarwinMM
import TarwinSecurity

// The `ProcessImageProvider` of a kernel (Tarwin.md section 7.2): a
// process's loads over the train's `ImageCatalog`, the image cache and the
// process's address space.
//
//   find     the module's framework is opened in the catalog. The first
//            load of an image in an epoch judges it (steps 1 and 2) outside
//            the catalog's lock and builds what every process shares of it:
//            its page index, export index and linkage proof. Every other load takes the
//            stored answer. The one check that is the process's own, its
//            `svec` scale, is made on the shared answer. Then what this
//            process alone needs of the image is pinned in one block.
//   findExecutable
//            process creation supplies the executable's file. It is judged
//            for this process, `svec` scale included, and what it alone
//            needs of the image is pinned in one block. An executable has
//            no catalog entry or shared export index.
//   place    the image's base is drawn uniformly among the positions free
//            in the image window (section 13.9) with the kernel's random
//            words, and reserved in the process's address space.
//   giveBack the catalog hold when there is one, the executable's owned
//            shared state, and the block go back.
//
// The kernel supplies its locks, pinned memory, random words, the
// judgement against its trust state and the machine's binder through
// `ImageLoadKernel`. A refusal or a shortage at any step leaves nothing
// pinned and no hold. A load costs the same however many frameworks are
// installed or loaded by other processes; a placement reads the process's
// own image reservations, which its slot count bounds.

/// What a kernel gives the loads of its processes.
public protocol ImageLoadKernel: ImageJudgementMemory {
  associatedtype Machine: ImageDataMachine
  associatedtype Binder: ImageProcessBinder

  /// The ELF machine of the images this kernel runs.
  var machine: UInt16 { get }

  /// Take the lock of the train's catalog; the pointer is valid until
  /// `unlockCatalog`. Nothing slow runs between the two.
  mutating func lockCatalog() -> UnsafeMutablePointer<ImageCatalog>
  mutating func unlockCatalog()

  /// Section 7.2 steps 1 and 2 for every process: `nativeImageSharedAdmission`
  /// of `file` against the kernel's trust store, revocation list, train
  /// and clock (`KernelImageTrust.judgeShared`). Called with no lock held.
  /// Nil when the kernel had no memory to judge with: nothing is recorded
  /// against the image and the load is out of resources.
  mutating func judge(_ file: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer)
    -> LoaderExecutionAdmission?

  /// Section 7.2 steps 1 and 2 of the process's executable
  /// (`KernelImageTrust.judgeExecutable`), including the comparison of its
  /// fixed `svec` scale with `processVScale`. Called with no lock held. Nil
  /// when the kernel had no memory to judge with.
  mutating func judgeExecutable(
    _ file: UnsafeRawBufferPointer, processVScale: UInt8?
  ) -> LoaderExecutionAdmission?

  /// Another thread is judging the image this one needs: let it run. False
  /// gives the load up as out of resources.
  mutating func awaitJudgement() -> Bool

  /// Zeroed memory aligned to 16 bytes, pinned until `free`; nil when
  /// there is none.
  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer?
  mutating func free(_ memory: UnsafeMutableRawBufferPointer)

  /// A word of the kernel's CSPRNG (section 25.5).
  mutating func randomWord() -> UInt64

  /// `ImageInstanceCache.acquire` for the running train and `release`,
  /// under the cache's exclusion.
  mutating func acquire(_ code: NativeExecutableSegment) -> ImageInstanceAcquire
  mutating func release(_ hold: ImageInstanceHold) -> ImageInstanceRelease

  /// What reads the storage of `file` and revokes translations of it.
  mutating func imageMachine(file: UnsafeRawBufferPointer, code: NativeExecutableSegment)
    -> Machine

  /// The scratch the binder of an image with these records needs, in
  /// bytes; nil refuses the image.
  func binderScratchByteCount(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory
  ) -> Int?

  /// The machine's binder for the image in the process being loaded.
  /// `scratch` holds `binderScratchByteCount` bytes, the binder's until the
  /// install returns.
  mutating func binder(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, framework: Bool, directory: LoaderDirectory,
    section: UnsafeRawBufferPointer, imports: UnsafeBufferPointer<UInt64>,
    tls: ImageTLSReservation, context: ImageInitializerContext,
    scratch: UnsafeMutableRawBufferPointer
  ) -> Binder?

  /// Initialize a late-loaded image's TLS block in every existing thread of
  /// the process, as `ProcessImageProvider.initializeLateTLS` requires. The
  /// kernel owns the thread list, quiescing and user-copy path.
  mutating func initializeLateTLS(image: ProcessTLSImage, layout: StaticTLSLayout) -> Bool
}

/// The head of a block of shared state built for a catalog image; the
/// catalog's token for the state is the block's address.
struct CatalogBuiltHeader {
  var byteCount: Int
  /// Where the block's initialized page-index chaining values start, and
  /// how many there are. They are immutable once the build finishes.
  var pageNodeOffset: Int
  var pageNodeCount: Int
  /// The whole-image linkage proof of the image this block shares.
  var validatedLink: LinkValidatedImage?
}

/// The head of a block pinned for one image of one process; the resources'
/// token is the block's address.
struct CatalogPinHeader {
  var byteCount: Int
  /// The catalog hold of a framework; nil for the process's executable.
  var hold: ImageCatalogHold?
  /// The block of shared state built for this open alone (an executable's);
  /// zero for a framework, whose shared state is the catalog's.
  var owned: UInt64
  var image: InspectedImage
  var alignment: UInt64
  var scratch: UnsafeMutableRawBufferPointer
}

/// Carves a block into aligned parts, or adds their sizes up.
struct BlockLayout {
  var offset = 0
  var overflow = false

  mutating func take(_ bytes: Int, alignment: Int) -> Int {
    guard !overflow, bytes >= 0 else {
      overflow = true
      return 0
    }
    let (aligned, carry) = offset.addingReportingOverflow(alignment - 1)
    guard !carry else {
      overflow = true
      return 0
    }
    let at = aligned & ~(alignment - 1)
    let (end, over) = at.addingReportingOverflow(bytes)
    guard !over else {
      overflow = true
      return 0
    }
    offset = end
    return at
  }

  mutating func take<T>(_ type: T.Type, _ count: Int) -> Int {
    let (bytes, over) = count.multipliedReportingOverflow(by: MemoryLayout<T>.stride)
    guard !over, count >= 0 else {
      overflow = true
      return 0
    }
    return take(bytes, alignment: max(MemoryLayout<T>.alignment, 1))
  }
}

private func typed<T>(
  _ block: UnsafeMutableRawBufferPointer, _ offset: Int, _ count: Int, _ value: T
) -> UnsafeMutableBufferPointer<T> {
  let start = (block.baseAddress! + offset).bindMemory(to: T.self, capacity: count)
  let made = UnsafeMutableBufferPointer(start: start, count: count)
  made.initialize(repeating: value)
  return made
}

private func raw(_ block: UnsafeMutableRawBufferPointer, _ offset: Int, _ count: Int)
  -> UnsafeMutableRawBufferPointer
{
  UnsafeMutableRawBufferPointer(start: block.baseAddress! + offset, count: count)
}

/// What executable admission and pinning made of a file process creation
/// supplied. There is no `missing` case: the file itself is the input.
public enum ProcessImageExecutable<Machine: ImageDataMachine> {
  /// The executable admitted for this process, with what it needs pinned.
  case found(LoaderExecutionAdmission, ProcessImageResources<Machine>)
  /// Admission refused the image; nothing was pinned.
  case refused(LoaderAdmissionRefusal)
  /// The kernel has nothing left to judge or pin it with.
  case exhausted
}

/// Why the last `find`, `findExecutable` or `place` gave nothing.
public enum CatalogImageShortage: Equatable {
  /// The kernel had no memory to pin.
  case memory
  /// The wait for another thread's judgement was given up.
  case judgement
  /// The process holds as many image reservations as it has room to record.
  case reservations
  /// No free position was drawn in the image window.
  case positions
}

public struct CatalogImageProvider<Kernel: ImageLoadKernel>: ProcessImageProvider {
  public typealias Machine = Kernel.Machine
  public typealias Binder = Kernel.Binder

  public var kernel: Kernel
  /// The process's fixed `svec` scale; nil for a process without one.
  public var processVScale: UInt8?
  /// Why the last operation that gave nothing did so; nil when the image
  /// itself was refused or missing.
  public private(set) var lastShortage: CatalogImageShortage? = nil

  private let space: UnsafePointer<UserAddressSpace>
  /// The process's image reservations, ascending, in `occupied[..<count]`.
  private let occupied: UnsafeMutableBufferPointer<Range<UInt64>>
  private var count = 0

  /// How often a placement is drawn again before the process is said to
  /// have no room: a draw is rejected with probability under a half, and a
  /// position the address space refuses is as unlikely as the window is
  /// empty.
  static var draws: Int { 64 }

  /// The provider of one process. `reservations` is pinned for the
  /// process's lifetime and bounds the images it can have placed at once.
  /// Every placement reproves that this mutable table is disjoint from the
  /// resource header, immutable image evidence and pinned loader memory of
  /// the image being placed; overlap refuses before the address space or the
  /// table is mutated.
  public init(
    kernel: Kernel, space: UnsafePointer<UserAddressSpace>,
    reservations: UnsafeMutableBufferPointer<Range<UInt64>>, processVScale: UInt8?
  ) {
    self.kernel = kernel
    self.space = space
    self.occupied = reservations
    self.processVScale = processVScale
  }

  /// Image reservations the process holds.
  public var placedCount: Int { count }

  /// Whether the process's mutable placement table is disjoint from another
  /// lifetime extent. Placement insertion and withdrawal write this table;
  /// a process composition must therefore never pin it where an installer
  /// slot, TLS layout, loader frame or process-image table can be rewritten
  /// by those writes.
  public func pinnedMemorySeparate(from extent: Range<UInt>) -> Bool {
    loaderMemorySeparate(loaderMemoryTypedExtent(occupied), extent)
  }

  // MARK: Shared state

  private mutating func freeBuilt(_ built: ImageCatalogBuilt?) {
    guard let built, let start = UnsafeMutableRawPointer(bitPattern: UInt(built.token)) else {
      return
    }
    let bytes = start.assumingMemoryBound(to: CatalogBuiltHeader.self).pointee.byteCount
    kernel.free(UnsafeMutableRawBufferPointer(start: start, count: bytes))
  }

  private mutating func closeCatalog(_ hold: ImageCatalogHold) {
    let catalog = kernel.lockCatalog()
    let closed = catalog.pointee.close(hold)
    kernel.unlockCatalog()
    if case .discard(let built) = closed { freeBuilt(built) }
  }

  /// Under memory pressure: free the shared state of the admitted
  /// framework that has gone unloaded longest. False when every admitted
  /// framework is loaded by some process.
  public mutating func reclaimIdleImage() -> Bool {
    let catalog = kernel.lockCatalog()
    let built = catalog.pointee.reclaim()
    kernel.unlockCatalog()
    freeBuilt(built)
    return built != nil
  }

  /// The page index, linkage proof and, for a framework, the export index of
  /// an admitted image, in a block of their own. Nil with `lastShortage` set when
  /// there is no memory; nil without when the image cannot be built.
  private mutating func build(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, framework: Bool
  ) -> ImageCatalogBuilt? {
    guard let need = imageCatalogRequirement(image, file: file, framework: framework),
      let reservation = imageReservationRequirement(image, file: file, machine: kernel.machine),
      let recordRange = image.loaderRecords,
      recordRange.lowerBound >= 0, recordRange.lowerBound <= recordRange.upperBound,
      recordRange.upperBound <= file.count
    else { return nil }
    let section = UnsafeRawBufferPointer(rebasing: file[recordRange])
    guard
      let directory = inspectLoaderRecords(section, addressLimit: reservation.bytes),
      let writeCount = linkValidationWriteEntryCount(
        directory, section: section, reservationBytes: reservation.bytes),
      writeCount <= Int.max / MemoryLayout<LoaderWriteDestination>.stride
    else { return nil }
    let writeScratchBytes = writeCount * MemoryLayout<LoaderWriteDestination>.stride
    var layout = BlockLayout()
    _ = layout.take(CatalogBuiltHeader.self, 1)
    let nodes = layout.take(BlakeCv.self, need.pageNodes)
    let records = layout.take(ImageExportRecord.self, need.exports?.exports ?? 0)
    let names = layout.take(max(need.exports?.nameBytes ?? 0, 1), alignment: 1)
    let metadata = layout.take(max(need.exports?.metadataBytes ?? 0, 1), alignment: 1)
    guard !layout.overflow, let block = kernel.allocate(byteCount: layout.offset),
      block.count >= layout.offset, block.baseAddress != nil
    else {
      lastShortage = .memory
      return nil
    }

    // The block is not the image's yet: before its header and indexes are
    // initialized its bytes are this call's validation scratch whenever they
    // are large enough. Only an exceptionally write-dense image needs a
    // separate temporary block.
    let scratchBlock: UnsafeMutableRawBufferPointer
    if writeScratchBytes <= block.count {
      scratchBlock = block
    } else {
      let allocatedScratch = kernel.allocate(byteCount: writeScratchBytes)
      if let scratch = allocatedScratch,
        scratch.count >= writeScratchBytes, scratch.baseAddress != nil
      {
        scratchBlock = scratch
      } else {
        if let allocatedScratch { kernel.free(allocatedScratch) }
        kernel.free(block)
        lastShortage = .memory
        return nil
      }
    }
    let writeScratch = UnsafeMutableBufferPointer<LoaderWriteDestination>(
      start: scratchBlock.baseAddress!.assumingMemoryBound(to: LoaderWriteDestination.self),
      count: writeCount)
    let validatedLink = validateLinkImage(
      image, file: file, machine: kernel.machine, reservationBytes: reservation.bytes,
      writeScratch: writeScratch)
    if writeScratchBytes <= block.count {
      for at in 0..<writeScratchBytes { scratchBlock[at] = 0 }
    } else {
      kernel.free(scratchBlock)
    }
    guard let validatedLink else {
      kernel.free(block)
      return nil
    }
    block.baseAddress!.bindMemory(to: CatalogBuiltHeader.self, capacity: 1)
      .initialize(
        to: CatalogBuiltHeader(
          byteCount: block.count, pageNodeOffset: nodes, pageNodeCount: need.pageNodes,
          validatedLink: validatedLink))
    // The block is zeroed, which is a chaining value's initial state.
    let pageNodes = UnsafeMutableBufferPointer(
      start: (block.baseAddress! + nodes).bindMemory(to: BlakeCv.self, capacity: need.pageNodes),
      count: need.pageNodes)
    var exports: ImageExportStorage? = nil
    if let wanted = need.exports {
      exports = ImageExportStorage(
        records: typed(block, records, wanted.exports, ImageExportRecord()),
        names: raw(block, names, max(wanted.nameBytes, 1)),
        metadata: raw(block, metadata, max(wanted.metadataBytes, 1)))
    }
    guard
      let built = buildCatalogImage(
        image, file: file, machine: kernel.machine,
        storage: ImageCatalogStorage(pageNodes: pageNodes, exports: exports),
        token: UInt64(UInt(bitPattern: block.baseAddress!)))
    else {
      kernel.free(block)
      return nil
    }
    return built
  }

  /// Judge the image `open` handed this caller and report it.
  private mutating func settle(_ hold: ImageCatalogHold, _ work: ImageCatalogWork)
    -> ImageCatalogSettle?
  {
    var verdict: ImageCatalogVerdict? = nil
    var made: ImageCatalogBuilt? = nil
    switch kernel.judge(work.file, name: work.name) {
    case nil: lastShortage = .memory
    case .refused(let refusal): verdict = .refused(refusal)
    case .admitted(let image, let entitlements):
      if let built = work.built {
        verdict = .admitted(image, entitlements, built)
      } else {
        lastShortage = nil
        made = build(image, file: work.file, framework: true)
        if let made {
          verdict = .admitted(image, entitlements, made)
        } else if lastShortage == nil {
          verdict = .refused(.invalid)
        }
      }
    }
    let catalog = kernel.lockCatalog()
    guard let verdict else {
      let closed = catalog.pointee.abandon(hold)
      kernel.unlockCatalog()
      if case .discard(let built) = closed { freeBuilt(built) }
      return nil
    }
    let settled = catalog.pointee.settle(hold, verdict)
    kernel.unlockCatalog()
    switch settled {
    case .ready: break
    case .refused(_, let discard): freeBuilt(discard)
    case .invalid: freeBuilt(made)
    }
    return settled
  }

  // MARK: What one process pins

  /// Pin what the process needs of an admitted image. Nil with
  /// `lastShortage` set when there is no memory, nil without when the
  /// image's records or segments are not loadable.
  private mutating func pin(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer,
    built: ImageCatalogBuilt, hold: ImageCatalogHold?
  ) -> ProcessImageResources<Machine>? {
    lastShortage = nil
    let page = imagePage(kernel.machine)
    guard
      let need = imageReservationRequirement(image, file: file, machine: kernel.machine),
      page != 0, need.bytes <= UInt64(Int.max), let range = image.loaderRecords,
      range.lowerBound >= 0, range.lowerBound <= range.upperBound, range.upperBound <= file.count,
      let directory = inspectLoaderRecords(
        UnsafeRawBufferPointer(rebasing: file[range]), addressLimit: need.bytes),
      let scratchBytes = kernel.binderScratchByteCount(image, file: file, directory: directory),
      scratchBytes >= 0,
      let builtStart = UnsafeMutableRawPointer(bitPattern: UInt(built.token))
    else { return nil }
    let builtHeader = builtStart.assumingMemoryBound(to: CatalogBuiltHeader.self).pointee
    guard let validatedLink = builtHeader.validatedLink,
      validatedLink.reservationBytes == need.bytes,
      builtHeader.pageNodeOffset >= 0, builtHeader.pageNodeCount >= 0,
      builtHeader.pageNodeOffset <= builtHeader.byteCount,
      builtHeader.pageNodeCount <= (builtHeader.byteCount - builtHeader.pageNodeOffset)
        / MemoryLayout<BlakeCv>.stride
    else { return nil }
    let bytes = Int(need.bytes)
    let pages = bytes / Int(page)
    let imports = Int(directory[.imports].count)

    var layout = BlockLayout()
    _ = layout.take(CatalogPinHeader.self, 1)
    let data = layout.take(ImageProcessData.self, 1)
    let addresses = layout.take(UInt64.self, imports)
    let coverage = layout.take(UInt16.self, pages)
    let plan = layout.take(UInt8.self, pages)
    let sharing = layout.take(UInt8.self, pages)
    let relro = layout.take(UInt8.self, pages)
    let output = layout.take(UInt8.self, pages)
    let scratch = layout.take(scratchBytes, alignment: 16)
    let staging = layout.take(bytes, alignment: 16)
    guard !layout.overflow, let block = kernel.allocate(byteCount: layout.offset),
      block.count >= layout.offset, let start = block.baseAddress
    else {
      lastShortage = .memory
      return nil
    }
    start.bindMemory(to: CatalogPinHeader.self, capacity: 1).initialize(
      to: CatalogPinHeader(
        byteCount: block.count, hold: hold, owned: hold == nil ? built.token : 0, image: image, alignment: need.alignment,
        scratch: raw(block, scratch, scratchBytes)))
    return ProcessImageResources(
      file: file, code: built.code, name: name, exports: built.exports,
      importAddresses: typed(block, addresses, imports, 0),
      plan: typed(block, plan, pages, 0),
      protection: ImageProtectionPlanBuffers(
        sharingPlan: typed(block, sharing, pages, 0), relroPlan: typed(block, relro, pages, 0),
        coverage: typed(block, coverage, pages, 0), output: typed(block, output, pages, 0)),
      staging: raw(block, staging, bytes),
      data: typed(block, data, 1, ImageProcessData()).baseAddress!,
      machine: kernel.imageMachine(file: file, code: built.code),
      validatedLink: validatedLink,
      pageNodes: UnsafeBufferPointer(
        start: (builtStart + builtHeader.pageNodeOffset).assumingMemoryBound(to: BlakeCv.self),
        count: builtHeader.pageNodeCount),
      token: UInt64(UInt(bitPattern: start)))
  }

  private func header(_ resources: ProcessImageResources<Machine>)
    -> UnsafeMutablePointer<CatalogPinHeader>?
  {
    UnsafeMutableRawPointer(bitPattern: UInt(resources.token))?
      .assumingMemoryBound(to: CatalogPinHeader.self)
  }

  /// Judge and pin the process's executable. An executable is not installed
  /// under a module name: the kernel that creates the process supplies its
  /// file, and this is the one provider operation that asks the kernel for
  /// executable admission (including the process's `svec` scale) before
  /// pinning. The `.found` result is what `ProcessImageMemoryInstaller`
  /// takes through `openExecutable`; its resources go back through `giveBack`.
  public mutating func findExecutable(_ file: UnsafeRawBufferPointer)
    -> ProcessImageExecutable<Machine>
  {
    lastShortage = nil
    switch kernel.judgeExecutable(file, processVScale: processVScale) {
    case nil:
      lastShortage = .memory
      return .exhausted
    case .refused(let refusal): return .refused(refusal)
    case .admitted(let image, let entitlements):
      guard let resources = pinExecutable(image, file: file) else {
        return lastShortage == nil ? .refused(.invalid) : .exhausted
      }
      return .found(.admitted(image, entitlements), resources)
    }
  }

  /// Pin the already admitted executable `image` of `file` for this one
  /// open. Nil pins nothing; `lastShortage` says whether memory was short
  /// or the image cannot be loaded.
  private mutating func pinExecutable(_ image: InspectedImage, file: UnsafeRawBufferPointer)
    -> ProcessImageResources<Machine>?
  {
    lastShortage = nil
    guard let built = build(image, file: file, framework: false) else { return nil }
    let made = pin(
      image, file: file, name: UnsafeRawBufferPointer(start: nil, count: 0), built: built,
      hold: nil)
    if made == nil {
      let shortage = lastShortage
      freeBuilt(built)
      lastShortage = shortage
    }
    return made
  }

  // MARK: ProcessImageProvider

  public mutating func find(module: UnsafeRawBufferPointer) -> ProcessImageFound<Machine> {
    lastShortage = nil
    var hold: ImageCatalogHold
    var shared: ImageCatalogImage
    while true {
      let catalog = kernel.lockCatalog()
      let opened = catalog.pointee.open(module: module)
      kernel.unlockCatalog()
      switch opened {
      case .absent: return .missing
      case .refused(let refusal): return .refused(refusal)
      case .judging:
        guard kernel.awaitJudgement() else {
          lastShortage = .judgement
          return .exhausted
        }
        continue
      case .ready(let held, let image):
        hold = held
        shared = image
      case .judge(let held, let work):
        switch settle(held, work) {
        case .ready(let kept, let image):
          hold = kept
          shared = image
        case .refused(let refusal, _): return .refused(refusal)
        case .invalid: return .refused(.invalid)
        case nil: return .exhausted
        }
      }
      break
    }
    let admission = shared.admission(machine: kernel.machine, processVScale: processVScale)
    guard case .admitted = admission else {
      closeCatalog(hold)
      if case .refused(let refusal) = admission { return .refused(refusal) }
      return .refused(.invalid)
    }
    guard
      let resources = pin(
        shared.image, file: shared.file, name: shared.name, built: shared.built, hold: hold)
    else {
      let shortage = lastShortage
      closeCatalog(hold)
      lastShortage = shortage
      return shortage == nil ? .refused(.invalid) : .exhausted
    }
    return .found(admission, resources)
  }

  public mutating func giveBack(_ resources: ProcessImageResources<Machine>) {
    guard let header = header(resources) else { return }
    let bytes = header.pointee.byteCount
    if let hold = header.pointee.hold {
      closeCatalog(hold)
    } else {
      // An executable's shared state was built for this open alone.
      freeBuilt(
        ImageCatalogBuilt(code: resources.code, exports: nil, token: header.pointee.owned))
    }
    kernel.free(UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(header), count: bytes))
  }

  public mutating func acquire(_ code: NativeExecutableSegment) -> ImageInstanceAcquire {
    kernel.acquire(code)
  }

  public mutating func release(_ hold: ImageInstanceHold) -> ImageInstanceRelease {
    kernel.release(hold)
  }

  /// Whether writing this process's reservation table cannot rewrite any
  /// memory pinned with `resources` or the provider's own resource header.
  /// Placement insertion is a write through `occupied`; image bytes, export
  /// evidence, binder scratch, staging, protection plans and the process data
  /// record are all authoritative later in the same load, so even immutable
  /// inputs must be outside that mutable table.
  private func resourcesSeparateFromReservations(
    _ resources: ProcessImageResources<Machine>, header: UnsafeMutablePointer<CatalogPinHeader>
  ) -> Bool {
    guard let occupiedExtent = loaderMemoryTypedExtent(occupied),
      let headerExtent = loaderMemoryPointerExtent(UnsafePointer(header)),
      let fileExtent = loaderMemoryExtent(resources.file.baseAddress, resources.file.count),
      let nameExtent = loaderMemoryExtent(resources.name.baseAddress, resources.name.count),
      let importsExtent = loaderMemoryTypedExtent(resources.importAddresses),
      let planExtent = loaderMemoryTypedExtent(resources.plan),
      let sharingExtent = loaderMemoryTypedExtent(resources.protection.sharingPlan),
      let relroExtent = loaderMemoryTypedExtent(resources.protection.relroPlan),
      let coverageExtent = loaderMemoryTypedExtent(resources.protection.coverage),
      let outputExtent = loaderMemoryTypedExtent(resources.protection.output),
      let stagingExtent = loaderMemoryExtent(resources.staging.baseAddress, resources.staging.count),
      let dataExtent = loaderMemoryPointerExtent(UnsafePointer(resources.data)),
      let nodesExtent = loaderMemoryTypedExtent(resources.pageNodes)
    else { return false }

    func separate(_ extent: Range<UInt>?) -> Bool {
      loaderMemorySeparate(extent, occupiedExtent)
    }
    var separateFromTable = separate(headerExtent) && separate(fileExtent) && separate(nameExtent)
      && separate(importsExtent) && separate(planExtent) && separate(sharingExtent)
      && separate(relroExtent) && separate(coverageExtent) && separate(outputExtent)
      && separate(stagingExtent) && separate(dataExtent) && separate(nodesExtent)
    if let exports = resources.exports {
      separateFromTable = separateFromTable && exports.memoryDisjoint(from: occupiedExtent)
    }
    if let validated = resources.validatedLink {
      guard
        let validatedFileExtent = loaderMemoryExtent(
          validated.file.baseAddress, validated.file.count),
        let validatedSectionExtent = loaderMemoryExtent(
          validated.section.baseAddress, validated.section.count)
      else { return false }
      separateFromTable = separateFromTable && separate(validatedFileExtent)
        && separate(validatedSectionExtent)
    }
    return separateFromTable
  }

  public mutating func initializeLateTLS(image: ProcessTLSImage, layout: StaticTLSLayout) -> Bool {
    kernel.initializeLateTLS(image: image, layout: layout)
  }

  public mutating func place(_ resources: ProcessImageResources<Machine>, bytes: UInt64)
    -> ImagePlacementReservation?
  {
    lastShortage = nil
    guard let header = header(resources) else { return nil }
    guard count < occupied.count else {
      lastShortage = .reservations
      return nil
    }
    guard resourcesSeparateFromReservations(resources, header: header) else { return nil }
    guard
      let positions = ImagePlacementSpace(
        machine: kernel.machine, span: bytes, alignment: header.pointee.alignment,
        occupied: UnsafeBufferPointer(rebasing: occupied[..<count]))
    else {
      lastShortage = .positions
      return nil
    }
    for _ in 0..<Self.draws {
      guard let made = positions.reservation(randomWord: kernel.randomWord()),
        space.pointee.reserve(base: made.range.lowerBound, size: bytes)
      else { continue }
      var at = count
      while at > 0, occupied[at - 1].lowerBound > made.range.lowerBound {
        occupied[at] = occupied[at - 1]
        at -= 1
      }
      occupied[at] = made.range
      count += 1
      return made
    }
    lastShortage = .positions
    return nil
  }

  public mutating func unplace(_ placement: ImagePlacementReservation) {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      if occupied[middle].lowerBound < placement.range.lowerBound {
        low = middle + 1
      } else {
        high = middle
      }
    }
    guard low < count, occupied[low] == placement.range else { return }
    _ = space.pointee.unreserve(base: placement.range.lowerBound)
    for at in low..<(count - 1) { occupied[at] = occupied[at + 1] }
    count -= 1
  }

  public mutating func binder(
    for resources: ProcessImageResources<Machine>, directory: LoaderDirectory,
    section: UnsafeRawBufferPointer, imports: UnsafeBufferPointer<UInt64>,
    tls: ImageTLSReservation, context: ImageInitializerContext
  ) -> Binder? {
    guard let header = header(resources) else { return nil }
    return kernel.binder(
      header.pointee.image, file: resources.file, framework: header.pointee.hold != nil, directory: directory,
      section: section, imports: imports, tls: tls, context: context,
      scratch: header.pointee.scratch)
  }
}
