import TarwinLoader
import TarwinMM
import TarwinSecurityKernel

// The process object edge of section 7.2: one owner for a process's image
// set and the memory installer whose operations mutate it. Neither object is
// meaningful on its own in process composition. The set owns visibility,
// load order, registrations and initializer order; the installer owns open
// files, image-cache holds, placements, TLS layout changes and memory
// rollback. Keeping them in one pinned composition is what lets process
// creation run the specification's steps as one operation instead of handing
// separately assembled pieces to every caller.
//
// `ProcessImageLoader` still allocates nothing and owns no memory by pointer
// capture. Every table remains caller-pinned for the process's lifetime, and
// construction proves that the installer's mutable slots/layout/frame are
// disjoint from the process table's entries/frames/module records and image
// registrations. A composition that cannot prove that ownership is never
// made: rollback itself writes through those extents, so overlap is not an
// input error that can be repaired later.

/// A provider that can open a process's root executable as well as the
/// frameworks imports name. `CatalogImageProvider` is the production
/// conformance; keeping the requirement in the provider preserves the
/// section 7.2 order in which the executable is admitted before it becomes
/// process state.
public protocol ExecutableProcessImageProvider: ProcessImageProvider {
  /// Judge executable image bytes valid for this call and pin the resources
  /// its installation needs. The bytes are immutable input; a refusal or
  /// resource shortage pins nothing.
  mutating func findExecutable(_ file: UnsafeRawBufferPointer) -> ProcessImageExecutable<Machine>
}

extension CatalogImageProvider: ExecutableProcessImageProvider {}

/// The outcome of one atomic closure load through a `ProcessImageLoader`.
public enum ProcessImageLoaderClosure: Equatable {
  /// The root and every required framework are installed and visible in the
  /// process. `first` is the first process entry this operation added and
  /// `count` how many entries it added.
  case published(first: Int, count: Int)
  /// The requested root framework is not installed for this process.
  case openMissing
  /// Image admission refused the root before it was opened.
  case openRefused(LoaderAdmissionRefusal)
  /// No image slot or provider resource remained for the root.
  case openExhausted
  /// The root opened, but its closure could not be published. The payload
  /// is the lower operation's exact outcome. The composition has already
  /// repaired ownership: pre-transfer failures close the root it opened,
  /// while installation and adoption failures are the batch's own complete
  /// rollback.
  case loadRefused(ProcessImageClosureLoad)
}

/// Whether the process-image tables and the installer's lifetime memory are
/// exact separate backing. The four process tables are already pairwise
/// disjoint by `ProcessImageSet` construction; this is the cross-object half
/// of the same ownership proof.
private func processImageLoaderStorageIsOwned<Machine: ImageDataMachine, P: ProcessImageProvider>(
  provider: P,
  slots: UnsafeMutableBufferPointer<ProcessImageSlot<Machine>>,
  layout: UnsafeMutablePointer<StaticTLSLayout>,
  frame: UnsafeMutableBufferPointer<UInt8>,
  entries: UnsafeMutableBufferPointer<ProcessImageEntry<Int>?>,
  frames: UnsafeMutableBufferPointer<ProcessImageFrame<Int>?>,
  modules: UnsafeMutableBufferPointer<ImageModuleRecord>,
  registrations: UnsafeMutableBufferPointer<ProcessImageRecord>
) -> Bool {
  guard let installerExtents = processImageInstallerPinnedMemoryExtents(
    slots: slots, layout: layout, frame: frame),
    let entriesExtent = loaderMemoryTypedExtent(entries),
    let framesExtent = loaderMemoryTypedExtent(frames),
    let modulesExtent = loaderMemoryTypedExtent(modules),
    let registrationsExtent = loaderMemoryTypedExtent(registrations)
  else { return false }
  // Keep the proof scalar. An array would itself allocate, while this type
  // exists precisely for allocation-free process composition. The provider's
  // persistent mutable memory (the catalog provider's placement table in
  // production) is part of the same lifetime boundary as the installer's and
  // process table's extents: a placement write may corrupt none of them and
  // none of their writes may corrupt it.
  return loaderMemorySeparate(installerExtents.slots, entriesExtent)
    && loaderMemorySeparate(installerExtents.slots, framesExtent)
    && loaderMemorySeparate(installerExtents.slots, modulesExtent)
    && loaderMemorySeparate(installerExtents.slots, registrationsExtent)
    && loaderMemorySeparate(installerExtents.layout, entriesExtent)
    && loaderMemorySeparate(installerExtents.layout, framesExtent)
    && loaderMemorySeparate(installerExtents.layout, modulesExtent)
    && loaderMemorySeparate(installerExtents.layout, registrationsExtent)
    && loaderMemorySeparate(installerExtents.frame, entriesExtent)
    && loaderMemorySeparate(installerExtents.frame, framesExtent)
    && loaderMemorySeparate(installerExtents.frame, modulesExtent)
    && loaderMemorySeparate(installerExtents.frame, registrationsExtent)
    && provider.pinnedMemorySeparate(from: installerExtents.slots)
    && provider.pinnedMemorySeparate(from: installerExtents.layout)
    && provider.pinnedMemorySeparate(from: installerExtents.frame)
    && provider.pinnedMemorySeparate(from: entriesExtent)
    && provider.pinnedMemorySeparate(from: framesExtent)
    && provider.pinnedMemorySeparate(from: modulesExtent)
    && provider.pinnedMemorySeparate(from: registrationsExtent)
}

/// A process's image-loading composition: the process image set and the
/// memory installer that mutates it, held together for the process lifetime.
///
/// The type is deliberately small. It does not replace the lower-level
/// operations; it fixes their ownership and order. `startExecutable` is the
/// process-creation root load and `loadFrameworkClosure` is the later
/// loading-thread root load. Both are atomic at process visibility: either
/// the closure is published as one dependency-ordered batch or no image of
/// this operation remains open, placed, bound or registered. The initial
/// thread and the loading-thread transition are then prepared through the
/// same object, so those evidence-bearing operations cannot receive a
/// process set different from the one the load published.
public struct ProcessImageLoader<Port: ProtectedMemoryPort, Provider: ExecutableProcessImageProvider>: ~Copyable {
  public typealias Installer = ProcessImageMemoryInstaller<Port, Provider>

  /// The memory installer. Reads are public for evidence inspection; all
  /// mutations go through this composition or through the installer's own
  /// methods under the process image exclusion.
  public private(set) var installer: Installer
  /// The process's visible images in load order.
  public private(set) var images: ProcessImageSet<Installer>

  /// Make the composition over storage pinned for the process lifetime.
  /// Nil means the backing extents overlap or cannot independently construct;
  /// no object is left in a half-valid state for a caller to repair.
  public init?(
    protected: KernelProtectedData<Port>, provider: Provider,
    slots: UnsafeMutableBufferPointer<ProcessImageSlot<Provider.Machine>>,
    objects: UnsafePointer<MemoryObjectSpace>, space: UnsafePointer<UserAddressSpace>,
    layout: UnsafeMutablePointer<StaticTLSLayout>, frame: UnsafeMutableBufferPointer<UInt8>,
    entries: UnsafeMutableBufferPointer<ProcessImageEntry<Int>?>,
    frames: UnsafeMutableBufferPointer<ProcessImageFrame<Int>?>,
    modules: UnsafeMutableBufferPointer<ImageModuleRecord>,
    registrations: UnsafeMutableBufferPointer<ProcessImageRecord>,
    context: ImageInitializerContext = .processMainThread
  ) {
    guard processImageLoaderStorageIsOwned(
      provider: provider, slots: slots, layout: layout, frame: frame, entries: entries,
      frames: frames, modules: modules, registrations: registrations)
    else { return nil }
    let installer = Installer(
      protected: protected, provider: provider, slots: slots, objects: objects,
      space: space, layout: layout, frame: frame, context: context)
    guard installer.pinnedMemoryIsOwned,
      let images = ProcessImageSet<Installer>(
        entries: entries, frames: frames, modules: modules, registrations: registrations)
    else { return nil }
    self.installer = installer
    self.images = images
  }

  /// Finish a root already opened by this composition as one atomic closure
  /// operation. Before batch ownership transfer the complete lower operation
  /// leaves the root with its opener; because this composition was that
  /// opener, leaving it open here would leak one half of an operation that
  /// never became process-visible. Close exactly that root. After ownership
  /// transfer the batch rollback already closes the root, so do not close it
  /// a second time.
  private mutating func finishOpenedClosure(
    root: Int, storage: LinkClosureLoadStorage,
    moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>
  ) -> ProcessImageLoaderClosure {
    let result = installer.loadLinkClosure(
      root: root, process: &images, storage: storage, moduleRecords: moduleRecords)
    switch result {
    case .published(let first, let count):
      return .published(first: first, count: count)
    case .invalid, .full, .missing, .exhausted, .refused, .missingModule,
      .edgeStorageFull, .importAddressStorageFull, .cyclic:
      installer.close(root)
      return .loadRefused(result)
    case .installRefused, .adoptionRefused:
      return .loadRefused(result)
    }
  }

  /// Open one installed framework by module name and atomically publish its
  /// dependency closure. This is the complete loading-thread operation; the
  /// caller supplies fixed-capacity closure storage sized for the most
  /// distinct modules and import words the process permits.
  public mutating func loadFrameworkClosure(
    module: UnsafeRawBufferPointer, storage: LinkClosureLoadStorage,
    moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>
  ) -> ProcessImageLoaderClosure {
    switch installer.open(module: module) {
    case .opened(let root, _):
      return finishOpenedClosure(root: root, storage: storage, moduleRecords: moduleRecords)
    case .missing:
      return .openMissing
    case .refused(let refusal):
      return .openRefused(refusal)
    case .exhausted:
      return .openExhausted
    }
  }

  /// Admit executable bytes and atomically publish the executable's whole
  /// dependency closure as the initial images of the process. The executable
  /// is the closure root; imported frameworks are discovered transitively
  /// through the same provider. No executable entry is run and no initial
  /// thread is implied by this operation.
  public mutating func startExecutable(
    file: UnsafeRawBufferPointer, owner: ProcessImageOwner,
    storage: LinkClosureLoadStorage,
    moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>
  ) -> ProcessImageLoaderClosure {
    switch installer.provider.findExecutable(file) {
    case .found(let admission, let resources):
      switch installer.openExecutable(admission, resources: resources, owner: owner) {
      case .opened(let root, _):
        return finishOpenedClosure(root: root, storage: storage, moduleRecords: moduleRecords)
      case .missing:
        return .openMissing
      case .refused(let refusal):
        return .openRefused(refusal)
      case .exhausted:
        return .openExhausted
      }
    case .refused(let refusal):
      return .openRefused(refusal)
    case .exhausted:
      return .openExhausted
    }
  }

  /// Prepare the process's initial thread from exactly the image set this
  /// composition published. All arguments and outcomes are those of
  /// `ProcessImageMemoryInstaller.prepareInitialThread`.
  public mutating func prepareInitialThread(
    executable index: Int, imageScratch: UnsafeMutableBufferPointer<ProcessTLSImage>,
    base: UInt64, area: UnsafeMutablePointer<ProcessThreadArea>,
    requestedStackBytes: UInt64, defaultStackBytes: UInt64, stackBase: UInt64,
    stack: UnsafeMutablePointer<ProcessThreadStack>, scratch: UnsafeMutableRawBufferPointer,
    bootstrapChannel: UInt64, invoke: (ProcessImageInitializer) -> Bool
  ) -> ProcessInitialThreadPreparation {
    installer.prepareInitialThread(
      process: &images, executable: index, imageScratch: imageScratch, base: base,
      area: area, requestedStackBytes: requestedStackBytes,
      defaultStackBytes: defaultStackBytes, stackBase: stackBase, stack: stack,
      scratch: scratch, bootstrapChannel: bootstrapChannel, invoke: invoke)
  }

  /// Move subsequent image initializers to the loading thread only after the
  /// exact initial-thread evidence is reproved.
  public mutating func startLoadingThreadImages(
    executable index: Int, initial: ProcessInitialThread,
    area: UnsafePointer<ProcessThreadArea>, stack: UnsafePointer<ProcessThreadStack>
  ) -> ProcessLoadingThreadStart {
    installer.startLoadingThreadImages(
      process: images, executable: index, initial: initial, area: area, stack: stack)
  }

  /// Unload every visible image newest first through exactly the installer
  /// that installed it. This is process-image teardown independent of whether
  /// the initial thread evidence was ever prepared.
  public mutating func unloadAllImages() {
    images.unloadAll(installer: &installer)
  }

  /// Tear down the initial thread and every image of this process through
  /// the same composition that published them.
  public mutating func discardInitialThread(
    area: UnsafeMutablePointer<ProcessThreadArea>,
    stack: UnsafeMutablePointer<ProcessThreadStack>, machine: inout Provider.Machine
  ) -> ProcessInitialThreadTeardown {
    installer.discardInitialThread(process: &images, area: area, stack: stack, machine: &machine)
  }
}
