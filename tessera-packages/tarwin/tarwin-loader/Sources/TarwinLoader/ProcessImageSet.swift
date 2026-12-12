// The images of one process, loaded in turn (Tarwin.md section 7.2 steps 3
// to 5): "binds imports eagerly against the images already loaded or the
// frameworks it loads in turn", "registers the image's trap-site table and
// unwind tables with the process", "runs initializers in priority order on
// the process's main thread when the process starts, or on the loading
// thread for images loaded later".
//
// `ProcessImageSet` owns the order; everything that touches memory is the
// kernel's `ProcessImageInstaller`. A load of one image is a walk over its
// imports: each module the process has not loaded is reserved by name,
// opened (found and admitted, steps 1 and 2) and walked first, so an image
// is installed only when every module it imports is bound. Its imports are
// then resolved through the process's `ImageModuleTable`, the installer
// maps, binds and seals it (step 3), and the set binds its name, registers
// its tables in the process's `ProcessImageTables` (step 4) and keeps its
// initializer plan (step 5). The walk keeps its own stack in pinned
// frames: its depth is bounded by storage, not by the kernel stack.
//
// A load either completes or leaves nothing: one refusal removes, newest
// first, every image the call installed and closes every image it opened.
// Calls run under the process's exclusion for its images.

/// What the set reads of an opened image. All of it is pinned and unchanged
/// until the installer is told to close the image. Because the walk and later
/// publication mutate process-owned records while rereading these bytes, the
/// borrowed section and name must be outside every pinned table of the process.
public struct ProcessImageRecords {
  /// What `inspectLoaderRecords` made of `section`.
  public var directory: LoaderDirectory
  /// The image's authenticated `.tirload` bytes.
  public var section: UnsafeRawBufferPointer
  /// The module name other images import it by; empty for an executable,
  /// which nothing imports.
  public var name: UnsafeRawBufferPointer

  public init(
    directory: LoaderDirectory, section: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer
  ) {
    self.directory = directory
    self.section = section
    self.name = name
  }
}

extension ProcessImageRecords {
  /// Whether the immutable image bytes this value borrows are entirely
  /// outside `extent`. Both the `.tirload` section and the module name are
  /// reread while process tables are mutated, so either overlapping mutable
  /// process storage is not immutable evidence.
  func memoryDisjoint(from extent: Range<UInt>?) -> Bool {
    guard let extent,
      let sectionExtent = relocationExtent(section.baseAddress, section.count),
      let nameExtent = relocationExtent(name.baseAddress, name.count)
    else { return false }
    return !sectionExtent.overlaps(extent) && !nameExtent.overlaps(extent)
  }
}

public enum ProcessImageOpen<Image> {
  /// The framework is found and admitted for this process.
  case opened(Image, ProcessImageRecords)
  /// No framework of that name is installed for this process to load.
  case missing
  /// The framework exists and was refused (section 7.2 steps 1 and 2).
  case refused(LoaderAdmissionRefusal)
  /// The kernel has no storage left to open another image.
  case exhausted
}

/// An image the installer mapped, bound and sealed in the process.
public struct ProcessImageInstalled {
  /// Where it is; the lower bound is the image's load bias.
  public var placement: ImagePlacementReservation
  /// The export index of the image's instance; nil for an executable.
  public var exports: ImageExportIndex?
  /// What the binding installer returned.
  public var registration: ImageLoadRegistration

  public init(
    placement: ImagePlacementReservation, exports: ImageExportIndex?,
    registration: ImageLoadRegistration
  ) {
    self.placement = placement
    self.exports = exports
    self.registration = registration
  }
}

/// The kernel's side of a load: finding, admitting, mapping and unmapping.
/// `Image` is the kernel's name for one opened image.
public protocol ProcessImageInstaller {
  associatedtype Image

  /// Find the framework that provides `module` for this process and admit
  /// it (section 7.2 steps 1 and 2). The bytes of `module` are valid for the
  /// call only; the name in the returned records is the image's own.
  mutating func open(module: UnsafeRawBufferPointer) -> ProcessImageOpen<Image>

  /// Storage for the addresses of the image's imports, one element per
  /// import record, the image's alone until it is closed. Nil refuses.
  mutating func importAddresses(of image: Image) -> UnsafeMutableBufferPointer<UInt64>?

  /// Place, map, bind and seal the image in the process (section 7.2 step
  /// 3). `imports` holds the resolved address of every import in record
  /// order. Nil when the image is refused; nothing of it is mapped then.
  mutating func install(_ image: Image, imports: UnsafeBufferPointer<UInt64>)
    -> ProcessImageInstalled?

  /// Every image of one load is installed and registered, before any of its
  /// initializers is sealed for execution. Finish the process-wide state the
  /// load as a whole establishes. False refuses the whole load, which is then
  /// rolled back newest first. For the process's initial load this is where
  /// the static-TLS surplus is reserved: every initial image's block is known
  /// and no initializer has run.
  mutating func finishLoad(context: ImageInitializerContext) -> Bool

  /// Unmap an installed image from the process. Its registration and its
  /// module name are withdrawn already.
  mutating func remove(_ image: Image)

  /// Give an opened image back. An installed image is removed first.
  mutating func close(_ image: Image)
}

/// One image of the process. Pinned storage; the set alone reads it.
public struct ProcessImageEntry<Image> {
  var image: Image
  var module: ImageModuleHandle?
  var tables: ProcessImageHandle
  var initializers: ImageInitializerPlan
  var base: UInt64
}

/// One image whose imports are being walked. Pinned storage; the set alone
/// reads it.
public struct ProcessImageFrame<Image> {
  var image: Image
  var records: ProcessImageRecords
  var module: ImageModuleHandle?
  var scan: ImageImportScan
}

public enum ProcessImageSetRefusal: Equatable {
  /// The process holds as many images, modules or registrations as its
  /// storage allows, or the kernel could open no more.
  case full
  /// The chain of imports is longer than the walk's frames.
  case tooDeep
  /// An image imports, directly or through others, a module that imports
  /// it: no order binds every import before the code that needs it.
  case cyclic
  /// The process already has a module of the image's name.
  case alreadyLoaded
  /// An imported module is provided by no framework: `TIR-RT-0200`.
  case moduleMissing
  /// A framework loaded in turn was refused admission.
  case admission(LoaderAdmissionRefusal)
  /// The framework opened for a name carries another, or an image that
  /// other images import has no export index.
  case misnamed
  /// An image's import table, or the storage for its addresses, is not what
  /// its directory describes.
  case invalid
  /// An import could not be bound: `TIR-RT-0200`.
  case link(ImageLinkFailure)
  /// The installer refused to map, bind or seal an image.
  case install
  /// The image's tables could not be registered.
  case registration(ProcessImageRegister)

  /// The runtime report the specification assigns to this refusal, if any.
  public var runtimeReport: LoaderRuntimeReport? {
    switch self {
    case .moduleMissing: return LoaderRuntimeReport(family: .tir, number: 200)
    case .link(let failure): return failure.runtimeReport
    case .admission(let refusal): return refusal.runtimeReport
    default: return nil
    }
  }
}

public enum ProcessImageSetLoad: Equatable {
  /// The image and the frameworks it needed are in the process. The call
  /// added the images `first..<first + count` in load order; the image
  /// asked for is the last of them.
  case loaded(first: Int, count: Int)
  /// Nothing of the call remains in the process.
  case refused(ProcessImageSetRefusal)
}

/// The initializer the process runs next.
public struct ProcessImageInitializer: Equatable, Sendable {
  /// The function's address in the process.
  public let address: UInt64
  /// The type tag its entry carries.
  public let typeTag: UInt32
  public let priority: UInt16
  /// The TVISA global function index of the signed record. It is part of the
  /// initializer's identity because canonical order is exact even when two
  /// records share an address, tag and priority.
  public let functionIndex: UInt32
  /// The image, in load order.
  public let image: Int
}

public enum ProcessImageInitializerStep: Equatable {
  case run(ProcessImageInitializer)
  /// The next initializer belongs to the other thread (the main thread has
  /// not finished the process's start, or a load by another thread has not
  /// finished): images initialize in load order, so this one waits.
  case waits
  /// Every initializer of every loaded image was given out.
  case done
}

public struct ProcessImageSet<Installer: ProcessImageInstaller>: ~Copyable {
  public typealias Image = Installer.Image

  /// The process's modules by name.
  public private(set) var modules: ImageModuleTable
  /// The process's trap-site and unwind tables: what the trap path reads.
  public private(set) var tables: ProcessImageTables
  private let entries: UnsafeMutableBufferPointer<ProcessImageEntry<Image>?>
  private let frames: UnsafeMutableBufferPointer<ProcessImageFrame<Image>?>
  private let entriesExtent: Range<UInt>
  private let framesExtent: Range<UInt>
  private let modulesExtent: Range<UInt>
  private let registrationsExtent: Range<UInt>
  /// Images loaded: `entries[0..<count]`, each after everything it imports.
  public private(set) var count = 0
  /// The first image that may still have an initializer to give out.
  private var initializing = 0

  private static func separate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
    guard let left, let right else { return false }
    return !left.overlaps(right)
  }


  /// The opened records borrow `.tirload` and module-name bytes that the
  /// walk and module table reread. They must be outside every pinned process
  /// table, not only the table that first stores them: publication writes
  /// entries, frames, module records and registration records independently.
  private func recordsOutsideProcessStorage(_ records: ProcessImageRecords) -> Bool {
    records.memoryDisjoint(from: entriesExtent) && records.memoryDisjoint(from: framesExtent)
      && records.memoryDisjoint(from: modulesExtent)
      && records.memoryDisjoint(from: registrationsExtent)
  }

  /// Installation evidence likewise stays immutable after publication: the
  /// export index is reread for later imports, the initializer plan for
  /// process startup and the trap backing for every fault report.
  private func installedOutsideProcessStorage(_ evidence: ProcessImageInstalled) -> Bool {
    guard evidence.registration.memoryDisjoint(from: entriesExtent),
      evidence.registration.memoryDisjoint(from: framesExtent),
      evidence.registration.memoryDisjoint(from: modulesExtent),
      evidence.registration.memoryDisjoint(from: registrationsExtent)
    else { return false }
    guard let exports = evidence.exports else { return true }
    return exports.memoryDisjoint(from: entriesExtent) && exports.memoryDisjoint(from: framesExtent)
      && exports.memoryDisjoint(from: modulesExtent)
      && exports.memoryDisjoint(from: registrationsExtent)
  }

  /// The set over storage the caller pins for the process's lifetime and
  /// gives to nothing else. `entries`, `modules` and `registrations` each
  /// bound the process's images; `frames` bounds the length of a chain of
  /// imports. `entries` and `frames` need not be initialized.
  ///
  /// The four pinned extents are proved disjoint before the first write:
  /// nil is returned for overlapping or unrepresentable storage rather than
  /// letting initialization of one owner rewrite another owner's records.
  public init?(
    entries: UnsafeMutableBufferPointer<ProcessImageEntry<Image>?>,
    frames: UnsafeMutableBufferPointer<ProcessImageFrame<Image>?>,
    modules: UnsafeMutableBufferPointer<ImageModuleRecord>,
    registrations: UnsafeMutableBufferPointer<ProcessImageRecord>
  ) {
    let entriesExtent = pinnedBufferExtent(entries)
    let framesExtent = pinnedBufferExtent(frames)
    let modulesExtent = pinnedBufferExtent(modules)
    let registrationsExtent = pinnedBufferExtent(registrations)
    guard let entriesExtent, let framesExtent, let modulesExtent, let registrationsExtent,
      Self.separate(entriesExtent, framesExtent),
      Self.separate(entriesExtent, modulesExtent),
      Self.separate(entriesExtent, registrationsExtent),
      Self.separate(framesExtent, modulesExtent),
      Self.separate(framesExtent, registrationsExtent),
      Self.separate(modulesExtent, registrationsExtent)
    else { return nil }
    self.entriesExtent = entriesExtent
    self.framesExtent = framesExtent
    self.modulesExtent = modulesExtent
    self.registrationsExtent = registrationsExtent
    entries.initialize(repeating: nil)
    frames.initialize(repeating: nil)
    self.entries = entries
    self.frames = frames
    self.modules = ImageModuleTable(records: modules)
    self.tables = ProcessImageTables(records: registrations)
  }

  /// Whether one memory extent is outside every table this process owns for
  /// its lifetime. Operations write caller-pinned memory while reading and
  /// mutating process state; even a role a lower layer does not receive as
  /// input must therefore prove it cannot rewrite entries, frames, module
  /// records or trap registrations. Nil is not ownership evidence.
  public func extentIsOutsideProcessStorage(_ extent: Range<UInt>?) -> Bool {
    guard let extent else { return false }
    return !extent.overlaps(entriesExtent) && !extent.overlaps(framesExtent)
      && !extent.overlaps(modulesExtent) && !extent.overlaps(registrationsExtent)
  }

  /// Whether caller-pinned operation scratch is outside every table this
  /// process owns for its lifetime.
  public func scratchIsOutsideProcessStorage<T>(
    _ scratch: UnsafeMutableBufferPointer<T>
  ) -> Bool {
    extentIsOutsideProcessStorage(pinnedBufferExtent(scratch))
  }

  /// Whether immutable caller-pinned operation input is outside every table
  /// this process owns for its lifetime.
  public func scratchIsOutsideProcessStorage<T>(
    _ scratch: UnsafeBufferPointer<T>
  ) -> Bool {
    extentIsOutsideProcessStorage(pinnedBufferExtent(scratch))
  }

  /// Mutate the process's module table for the atomic resolution half of a
  /// batch closure install.
  ///
  /// Batch installation deliberately resolves every module binding before it
  /// installs memory. That resolver needs mutable access to the same table
  /// whose handles `adoptInstalledClosure` later commits into entries, while
  /// ordinary readers must not replace the move-only table wholesale. This
  /// scoped edge is therefore intentionally narrow: calls run under the
  /// process's image exclusion, must not outlive the closure and must not
  /// withdraw bindings that entries already own. Reservation and resolution
  /// of the not-yet-committed batch are exactly the mutations it is for.
  public mutating func mutateModulesForBatchResolution<R>(
    _ body: (inout ImageModuleTable) -> R
  ) -> R {
    body(&modules)
  }

  /// The load bias of the image `index`, in load order.
  public func base(of index: Int) -> UInt64? {
    guard index >= 0, index < count else { return nil }
    return entries[index]?.base
  }

  /// The kernel's name for the image `index`, in load order.
  public func image(at index: Int) -> Image? {
    guard index >= 0, index < count else { return nil }
    return entries[index]?.image
  }

  /// Whether `index` names a loaded image that is itself no module. Only
  /// such an image may be a process executable; a framework carries its
  /// module binding even when it is also the root of a later explicit load.
  func isExecutableImage(at index: Int) -> Bool {
    guard index >= 0, index < count, let entry = entries[index] else { return false }
    return entry.module == nil
  }

  /// Whether every initializer assigned to `context` in the process's loaded
  /// images has been emitted. This is load-order evidence, not a guess the
  /// caller supplies: the executable entry may not be handed to the main
  /// thread while any process-main-thread initializer remains outstanding
  /// (Tarwin.md section 7.2 step 5). Initializers of another context do not
  /// belong to process
  /// creation and do not block that edge.
  public func initializersComplete(on context: ImageInitializerContext) -> Bool {
    guard initializing <= count else { return false }
    for index in 0..<count {
      guard let entry = entries[index] else { return false }
      if entry.initializers.context == context && !entry.initializers.complete { return false }
    }
    return true
  }

  private static func same(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Bool {
    guard a.count == b.count else { return false }
    for at in 0..<a.count where a[at] != b[at] { return false }
    return true
  }

  /// Begin the walk of one opened image: its name reserved, its frame
  /// pushed. On a refusal nothing is reserved; the image is still open.
  private mutating func push(
    _ image: Image, _ records: ProcessImageRecords, depth: Int
  ) -> ProcessImageSetRefusal? {
    guard depth < frames.count else { return .tooDeep }
    guard recordsOutsideProcessStorage(records) else { return .invalid }
    // Every frame becomes an entry.
    guard count + depth < entries.count else { return .full }
    guard let scan = ImageImportScan(records.directory, section: records.section) else {
      return .invalid
    }
    var module: ImageModuleHandle? = nil
    if !records.name.isEmpty {
      switch modules.reserve(name: records.name) {
      case .reserved(let handle): module = handle
      case .full: return .full
      case .present: return .alreadyLoaded
      case .invalid: return .invalid
      }
    }
    frames[depth] = ProcessImageFrame(image: image, records: records, module: module, scan: scan)
    return nil
  }

  /// Take the image `entries[index]` out of the process.
  private mutating func drop(_ index: Int, installer: inout Installer) {
    guard let entry = entries[index] else { return }
    _ = tables.withdraw(entry.tables)
    if let module = entry.module { _ = modules.withdraw(module) }
    installer.remove(entry.image)
    installer.close(entry.image)
    entries[index] = nil
  }

  /// Undo a refused load: the walk's `depth` frames, then every image
  /// installed since the set held `first`.
  private mutating func fail(
    _ refusal: ProcessImageSetRefusal, _ depth: Int, _ first: Int, installer: inout Installer
  ) -> ProcessImageSetLoad {
    // Images still being walked: reserved and open, not installed.
    var depth = depth
    while depth > 0 {
      depth -= 1
      if let frame = frames[depth] {
        if let module = frame.module { _ = modules.withdraw(module) }
        installer.close(frame.image)
      }
      frames[depth] = nil
    }
    // Images the call installed, newest first: a dependent before what it
    // was bound against.
    while count > first {
      count -= 1
      drop(count, installer: &installer)
    }
    return .refused(refusal)
  }

  /// Load `image`, opened and admitted by the caller, and every framework
  /// it needs that the process has not loaded. `context` says which thread
  /// runs the initializers of the images this call adds. The set closes
  /// the image through `installer` when it refuses the load, as it does at
  /// `unloadAll`: every image is closed exactly once.
  ///
  /// The opened records and every retained piece of installation evidence —
  /// export index, initializer backing and trap-table backing — must be outside
  /// the process's pinned entry, frame, module and registration storage. An
  /// overlap is `.invalid` before the write that could rewrite the evidence.
  ///
  /// The cost is one pass over the import records of the images added, each
  /// import a hash of its names and two binary searches; images the process
  /// already has are neither opened nor read.
  public mutating func load(
    _ image: Image, records: ProcessImageRecords, context: ImageInitializerContext,
    installer: inout Installer
  ) -> ProcessImageSetLoad {
    let first = count
    var depth = 0

    if let refusal = push(image, records, depth: 0) {
      installer.close(image)
      return .refused(refusal)
    }
    depth = 1

    while depth > 0 {
      guard var frame = frames[depth - 1] else {
        return fail(.invalid, depth, first, installer: &installer)
      }
      let need = frame.scan.next(in: modules)
      frames[depth - 1] = frame
      switch need {
      case .cyclic:
        return fail(.cyclic, depth, first, installer: &installer)

      case .module(let record):
        let name = UnsafeRawBufferPointer(rebasing: frame.records.section[record.module])
        switch installer.open(module: name) {
        case .missing: return fail(.moduleMissing, depth, first, installer: &installer)
        case .refused(let refusal):
          return fail(.admission(refusal), depth, first, installer: &installer)
        case .exhausted: return fail(.full, depth, first, installer: &installer)
        case .opened(let opened, let openedRecords):
          guard Self.same(openedRecords.name, name) else {
            installer.close(opened)
            return fail(.misnamed, depth, first, installer: &installer)
          }
          if let refusal = push(opened, openedRecords, depth: depth) {
            installer.close(opened)
            return fail(refusal, depth, first, installer: &installer)
          }
          depth += 1
        }

      case .complete:
        // Resolution writes the import addresses while walking the module
        // table, and binding rereads them after the table's records are
        // written. The installer's per-image buffer is memory the set does
        // not own, so its disjointness from the process's pinned tables is
        // this layer's proof: an overlap is malformed installer evidence,
        // not a recoverable resolution failure.
        guard let addresses = installer.importAddresses(of: frame.image),
          scratchIsOutsideProcessStorage(addresses)
        else {
          return fail(.invalid, depth, first, installer: &installer)
        }
        switch modules.resolve(
          frame.records.directory, section: frame.records.section, addresses: addresses)
        {
        case .resolved: break
        case .invalid: return fail(.invalid, depth, first, installer: &installer)
        case .linkFailure(let failure):
          return fail(.link(failure), depth, first, installer: &installer)
        }
        guard
          let installed = installer.install(frame.image, imports: UnsafeBufferPointer(addresses))
        else { return fail(.install, depth, first, installer: &installer) }
        guard installedOutsideProcessStorage(installed) else {
          installer.remove(frame.image)
          return fail(.invalid, depth, first, installer: &installer)
        }
        let base = installed.placement.range.lowerBound
        guard installed.registration.initializers.context == context else {
          installer.remove(frame.image)
          return fail(.install, depth, first, installer: &installer)
        }
        if let module = frame.module {
          guard let exports = installed.exports else {
            installer.remove(frame.image)
            return fail(.misnamed, depth, first, installer: &installer)
          }
          switch modules.bind(module, exports: exports, base: base) {
          case .bound: break
          case .misnamed:
            installer.remove(frame.image)
            return fail(.misnamed, depth, first, installer: &installer)
          case .unknown, .invalid:
            installer.remove(frame.image)
            return fail(.invalid, depth, first, installer: &installer)
          }
        }
        if let module = frame.module {
          guard modules.attachProcessEntry(module, at: count) else {
            installer.remove(frame.image)
            return fail(.invalid, depth, first, installer: &installer)
          }
        }
        let handle: ProcessImageHandle
        switch tables.register(installed.registration, placement: installed.placement) {
        case .registered(let made): handle = made
        case let other:
          installer.remove(frame.image)
          return fail(.registration(other), depth, first, installer: &installer)
        }
        // The frame's reservation and open image are the entry's now.
        entries[count] = ProcessImageEntry(
          image: frame.image, module: frame.module, tables: handle,
          initializers: installed.registration.initializers,
          base: base)
        count += 1
        depth -= 1
        frames[depth] = nil
      }
    }

    // Every image of the call is bound, sealed and registered. Process-wide
    // state that needs the whole set (the static-TLS surplus of an initial
    // load) is finished before any initializer may run.
    guard installer.finishLoad(context: context) else {
      return fail(.install, depth, first, installer: &installer)
    }
    // Only now can an initializer of any of them be given out.
    for index in first..<count {
      guard var entry = entries[index] else { continue }
      _ = entry.initializers.sealForExecution()
      entries[index] = entry
    }
    return .loaded(first: first, count: count - first)
  }

  /// Translate one validated plan record of `entry` into the process. Nil
  /// only when the final address cannot be represented; the signed record was
  /// already proved inside the image when the plan was inspected.
  private static func processInitializer(
    _ entry: ProcessImageEntry<Image>, _ record: ImageInitializerRecord, image: Int
  ) -> ProcessImageInitializer? {
    let (address, overflow) = entry.base.addingReportingOverflow(record.imageOffset)
    guard !overflow else { return nil }
    return ProcessImageInitializer(
      address: address, typeTag: record.typeTag, priority: record.priority,
      functionIndex: record.functionIndex, image: image)
  }

  /// The next initializer for the thread `context` describes, without
  /// consuming it. Images are in load order (an image after everything it
  /// imports), each image's in its own priority order. `.waits` means the
  /// next initializer belongs to the other thread context, or the plan cursor
  /// can no longer be represented; neither case may be skipped.
  ///
  /// A thread machine uses this two-phase form when invocation itself is
  /// fallible: prove that exactly this address, tag and image can be invoked,
  /// invoke it, and only then consume it with `consumeInitializer`. The set's
  /// process-image exclusion makes the peeked record stable across that edge.
  public mutating func peekInitializer(on context: ImageInitializerContext)
    -> ProcessImageInitializerStep
  {
    while initializing < count {
      guard let entry = entries[initializing] else { return .done }
      if entry.initializers.complete {
        initializing += 1
        continue
      }
      guard entry.initializers.context == context else { return .waits }
      guard let record = entry.initializers.peek(),
        let made = Self.processInitializer(entry, record, image: initializing)
      else { return .waits }
      return .run(made)
    }
    return .done
  }

  /// Consume exactly `candidate` after it was peeked and invoked. False when
  /// it is not the next initializer of `context`: consuming anything else
  /// would reorder or skip user code. True means the initializer will never
  /// be emitted again, even if the user-mode invocation later faults; that
  /// fault is process termination evidence, not a retryable loader outcome.
  public mutating func consumeInitializer(
    _ candidate: ProcessImageInitializer, on context: ImageInitializerContext
  ) -> Bool {
    while initializing < count {
      guard var entry = entries[initializing] else { return false }
      if entry.initializers.complete {
        initializing += 1
        continue
      }
      guard entry.initializers.context == context else { return false }
      guard let record = entry.initializers.peek(),
        let made = Self.processInitializer(entry, record, image: initializing),
        made == candidate, entry.initializers.consumePeeked()
      else { return false }
      entries[initializing] = entry
      return true
    }
    return false
  }

  /// The next initializer for the thread `context` describes: images in
  /// load order (an image after everything it imports), each image's in its
  /// own priority order. An initializer is given out once; the thread runs
  /// it before asking again.
  public mutating func nextInitializer(on context: ImageInitializerContext)
    -> ProcessImageInitializerStep
  {
    while initializing < count {
      guard var entry = entries[initializing] else { return .done }
      if entry.initializers.complete {
        initializing += 1
        continue
      }
      guard entry.initializers.context == context else { return .waits }
      guard let record = entry.initializers.next() else { return .waits }
      entries[initializing] = entry
      let (address, overflow) = entry.base.addingReportingOverflow(record.imageOffset)
      // The plan validated the offset inside the image; the image is inside
      // the address space.
      guard !overflow else { return .waits }
      return .run(
        ProcessImageInitializer(
          address: address, typeTag: record.typeTag, priority: record.priority,
          functionIndex: record.functionIndex, image: initializing))
    }
    return .done
  }

  /// Adopt the images of one dependency closure after a placement-first batch
  /// has already resolved and installed them in the process.
  ///
  /// This is the step-4/step-5 edge of the batch form of section 7.2. The
  /// batch's module bindings and memory installs already exist; this method
  /// registers every newly installed image's trap/unwind evidence with the
  /// process, appends the images to the process's load order and seals their
  /// initializer plans only after every registration has succeeded. It does
  /// not open, map, bind, close or unmap an image: those remain the batch
  /// installer's exact ownership operations. Opened-record bytes and retained
  /// installation evidence must satisfy the same non-overlap ownership proof
  /// as the recursive load before the first registration or entry write.
  ///
  /// The closure arrays are parallel and indexed as the dependency planner's
  /// input was indexed. `order` is the planned order over those indexes.
  /// Images a step marked `reuseExisting` must already be committed entries
  /// of this process and must have nil install evidence; adoption reproves
  /// the module table's inverse entry evidence and exact live binding rather
  /// than trusting the plan's mark or an unadopted batch binding. Every
  /// other step must have install evidence, an initializer plan for
  /// `context`, export evidence exactly when its records carry a module
  /// name, and a live module-table binding
  /// for `handles` at the installed placement base. `orderMarks` is pinned
  /// scratch parallel to the closure and is unspecified after the call.
  ///
  /// Registration is atomic with respect to this set: a refusal withdraws
  /// the registrations this call made and commits no entries, but the memory
  /// installation and module bindings handed to it remain the caller's batch
  /// to roll back. On `.loaded(first:count:)` `first` is the prior process
  /// image count and `count` the number of newly adopted images, in the same
  /// form as `load`.
  public mutating func adoptInstalledClosure(
    images: UnsafeBufferPointer<Image>,
    records: UnsafeBufferPointer<ProcessImageRecords>,
    installed: UnsafeBufferPointer<ProcessImageInstalled?>,
    handles: UnsafeBufferPointer<ImageModuleHandle?>,
    order: UnsafeBufferPointer<LoaderImageLoadStep>,
    orderMarks: UnsafeMutableBufferPointer<UInt32>,
    context: ImageInitializerContext
  ) -> ProcessImageSetLoad {
    let closureCount = images.count
    guard closureCount != 0, closureCount <= Int(UInt32.max),
      records.count == closureCount, installed.count == closureCount,
      handles.count == closureCount, order.count == closureCount,
      orderMarks.count == closureCount
    else { return .refused(.invalid) }

    // Every input is reread while registration, module-binding and entry
    // writes mutate the process's tables, and the scratch write that proves
    // the permutation must not rewrite any input directing the adoption.
    // Each extent is therefore proved outside every pinned table of the
    // process, not only the entries: registration and module records are
    // written here as independently as entries are. Empty buffers share the
    // canonical empty extent and therefore do not overlap one another in
    // this proof.
    func extent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
      guard buffer.count <= Int.max / MemoryLayout<T>.stride else { return nil }
      return relocationExtent(
        UnsafeRawPointer(buffer.baseAddress), buffer.count * MemoryLayout<T>.stride)
    }
    func mutableExtent<T>(_ buffer: UnsafeMutableBufferPointer<T>) -> Range<UInt>? {
      extent(UnsafeBufferPointer(buffer))
    }
    guard
      let imagesExtent = extent(images), let recordsExtent = extent(records),
      let installedExtent = extent(installed), let handlesExtent = extent(handles),
      let orderExtent = extent(order), let marksExtent = mutableExtent(orderMarks),
      extentIsOutsideProcessStorage(imagesExtent),
      extentIsOutsideProcessStorage(recordsExtent),
      extentIsOutsideProcessStorage(installedExtent),
      extentIsOutsideProcessStorage(handlesExtent),
      extentIsOutsideProcessStorage(orderExtent),
      extentIsOutsideProcessStorage(marksExtent),
      !marksExtent.overlaps(imagesExtent), !marksExtent.overlaps(recordsExtent),
      !marksExtent.overlaps(installedExtent), !marksExtent.overlaps(handlesExtent),
      !marksExtent.overlaps(orderExtent)
    else { return .refused(.invalid) }

    for index in 0..<closureCount { orderMarks[index] = 0 }
    var additions = 0
    for step in order {
      let index = Int(step.image)
      guard index < closureCount, orderMarks[index] == 0 else { return .refused(.invalid) }
      orderMarks[index] = 1
      guard recordsOutsideProcessStorage(records[index]) else { return .refused(.invalid) }
      if step.reuseExisting {
        guard installed[index] == nil, handles[index] == nil else { return .refused(.invalid) }
        let name = records[index].name
        guard let entryIndex = modules.processEntry(of: name), entryIndex < count,
          let entry = entries[entryIndex], let module = entry.module,
          modules.isBound(module, name: name, base: entry.base)
        else { return .refused(.invalid) }
      } else {
        additions += 1
      }
    }
    guard additions <= entries.count - count,
      additions <= tables.capacity - tables.count
    else { return .refused(.full) }

    // Validate every batch handoff before the first registration. In
    // particular, a nonempty module name is not merely "loaded somewhere":
    // the exact handle the batch resolution produced must be the live
    // binding of that name at the base of the memory installation being
    // adopted. Otherwise a stale handle could survive into `unloadAll` and
    // withdraw the wrong or no module.
    for step in order where !step.reuseExisting {
      let index = Int(step.image)
      guard let evidence = installed[index], installedOutsideProcessStorage(evidence),
        evidence.registration.initializers.context == context
      else { return .refused(.invalid) }
      let name = records[index].name
      let base = evidence.placement.range.lowerBound
      if name.isEmpty {
        guard handles[index] == nil, evidence.exports == nil else { return .refused(.misnamed) }
      } else {
        guard let handle = handles[index], evidence.exports != nil,
          modules.isBound(handle, name: name, base: base)
        else { return .refused(.misnamed) }
      }
    }

    // Stage entries beyond the committed count. If registration evidence is
    // malformed after all (for example an overlapping reservation), withdraw
    // the registrations this edge made and leave `count` unchanged. The
    // caller still owns rollback of the batch memory and module bindings.
    var staged = 0
    func rollbackRegistrations() {
      while staged > 0 {
        staged -= 1
        if let entry = entries[count + staged] {
          if let module = entry.module { modules.detachProcessEntry(module) }
          _ = tables.withdraw(entry.tables)
        }
        entries[count + staged] = nil
      }
    }

    for step in order {
      if step.reuseExisting { continue }
      let index = Int(step.image)
      guard let evidence = installed[index] else {
        rollbackRegistrations()
        return .refused(.invalid)
      }
      let handle: ProcessImageHandle
      switch tables.register(evidence.registration, placement: evidence.placement) {
      case .registered(let made): handle = made
      case let other:
        rollbackRegistrations()
        return .refused(.registration(other))
      }
      entries[count + staged] = ProcessImageEntry(
        image: images[index], module: handles[index], tables: handle,
        initializers: evidence.registration.initializers,
        base: evidence.placement.range.lowerBound)
      staged += 1
      if let module = handles[index] {
        guard modules.attachProcessEntry(module, at: count + staged - 1) else {
          rollbackRegistrations()
          return .refused(.invalid)
        }
      }
    }

    // Every image is registered. Only now may its initializers be emitted:
    // loader writes, RELRO sealing and table registration are all complete.
    for offset in 0..<staged {
      guard var entry = entries[count + offset] else {
        rollbackRegistrations()
        return .refused(.invalid)
      }
      _ = entry.initializers.sealForExecution()
      entries[count + offset] = entry
    }
    let first = count
    count += staged
    return .loaded(first: first, count: staged)
  }

  /// The process ends, or was never made: every image leaves it, newest
  /// first, and is closed.
  public mutating func unloadAll(installer: inout Installer) {
    while count > 0 {
      count -= 1
      drop(count, installer: &installer)
    }
    initializing = 0
  }
}
