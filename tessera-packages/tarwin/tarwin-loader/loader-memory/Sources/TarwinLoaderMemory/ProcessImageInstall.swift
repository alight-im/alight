import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderLinking
import TarwinMM
import TarwinSecurity
import TarwinSecurityKernel

// The kernel's side of loading a process's images in turn (Tarwin.md
// section 7.2 steps 1 to 5 and its last paragraph, section 11.2 step 1):
// the `ProcessImageInstaller` of `ProcessImageSet` over the per-train image
// cache and the memory manager. The set owns the order of a load (a
// framework before the image that imports it, one refusal leaves nothing);
// this is what each of its steps does to memory:
//
//   open     the framework of a module name is found and admitted by the
//            kernel's `ProcessImageProvider` (steps 1 and 2), its loader
//            records are inspected, and the process takes a hold on the
//            image's instance in the cache, so a second process that loads
//            the image shares the first one's code and template;
//   install  the image is placed (section 13.9), its static TLS block is
//            reserved in the process's layout, and it is bound and sealed
//            with `loadBoundProcess`; the process's executable goes through
//            `launchExecutable` instead, which also stores its entitlement
//            record and checks its entry;
//   remove   the process's mappings, clone and attachment of the instance
//            go, with the entitlement record of an executable, the
//            placement, and the TLS block when the image was the newest;
//   close    the hold is given back to the cache and the image's pinned
//            resources to the provider.
//
// Every image an operation refuses is left as the step before left it: an
// open that fails holds nothing and keeps no resources, an install that
// fails leaves no placement, TLS block, mapping or record. `lastRefusal`
// says why the last install was refused, which the set reports only as
// "refused". Calls run under the process's exclusion for its images; no
// step's cost depends on how many images the process or the cache holds.

/// What the kernel pins for one opened image, from `find` until `giveBack`.
public struct ProcessImageResources<Machine: ImageDataMachine> {
  /// The authenticated file.
  public var file: UnsafeRawBufferPointer
  /// Its executable segment, with the page index the loader keeps for it.
  public var code: NativeExecutableSegment
  /// The module name other images import the framework by; empty for an
  /// executable.
  public var name: UnsafeRawBufferPointer
  /// The export index of the image's instance; nil for an executable.
  public var exports: ImageExportIndex?
  /// One element per import record of the image.
  public var importAddresses: UnsafeMutableBufferPointer<UInt64>
  /// The final protections of the image in this process, a byte a page of
  /// its reservation.
  public var plan: UnsafeMutableBufferPointer<UInt8>
  /// The binder's plan storage, each buffer one element a page.
  public var protection: ImageProtectionPlanBuffers
  /// The reservation's size of zero bytes: the loader's writes are staged
  /// in it. Its size is the size the image is placed with.
  public var staging: UnsafeMutableRawBufferPointer
  /// The process's record of its copy of the image's data.
  public var data: UnsafeMutablePointer<ImageProcessData>
  /// Reads the image's storage and revokes translations.
  public var machine: Machine
  /// The whole-image linkage proof made before these resources were pinned.
  /// A provider that does not prove linkage leaves this nil; the catalog
  /// provider never does.
  public var validatedLink: LinkValidatedImage?
  /// The image's shared page-index chaining values, immutable for as long as
  /// these resources are pinned. They are what code page-in verification
  /// reads; empty only for a provider that does not offer page-in.
  public var pageNodes: UnsafeBufferPointer<BlakeCv>
  /// The provider's own name for these resources.
  public var token: UInt64

  public init(
    file: UnsafeRawBufferPointer, code: NativeExecutableSegment, name: UnsafeRawBufferPointer,
    exports: ImageExportIndex?, importAddresses: UnsafeMutableBufferPointer<UInt64>,
    plan: UnsafeMutableBufferPointer<UInt8>, protection: ImageProtectionPlanBuffers,
    staging: UnsafeMutableRawBufferPointer, data: UnsafeMutablePointer<ImageProcessData>,
    machine: Machine, validatedLink: LinkValidatedImage? = nil,
    pageNodes: UnsafeBufferPointer<BlakeCv> = UnsafeBufferPointer(start: nil, count: 0),
    token: UInt64
  ) {
    self.file = file
    self.code = code
    self.name = name
    self.exports = exports
    self.importAddresses = importAddresses
    self.plan = plan
    self.protection = protection
    self.staging = staging
    self.data = data
    self.machine = machine
    self.validatedLink = validatedLink
    self.pageNodes = pageNodes
    self.token = token
  }
}

public enum ProcessImageFound<Machine: ImageDataMachine> {
  /// The image admission (section 7.2 steps 1 and 2) admitted for this
  /// process, with what the process needs of it pinned. The resources are
  /// the installer's until it gives them back. A provider answers `refused`
  /// instead when admission refuses the image.
  case found(LoaderExecutionAdmission, ProcessImageResources<Machine>)
  /// The image is refused (section 7.2 steps 1 and 2); nothing was pinned
  /// for it.
  case refused(LoaderAdmissionRefusal)
  /// No framework of that name is installed for this process to load.
  case missing
  /// The kernel has nothing left to pin another image with.
  case exhausted
}

/// What the kernel supplies to load images into one process: where
/// frameworks are, the image cache under its exclusion, the address-space
/// placement and the binding installer of the machine.
public protocol ProcessImageProvider {
  associatedtype Machine: ImageDataMachine
  associatedtype Binder: ImageProcessBinder

  /// Find the framework that provides `module` for this process, judge it
  /// (section 7.2 steps 1 and 2) and pin what a load of it needs. The bytes
  /// of `module` are valid for the call only.
  mutating func find(module: UnsafeRawBufferPointer) -> ProcessImageFound<Machine>

  /// The image is closed: nothing reads its resources any more.
  mutating func giveBack(_ resources: ProcessImageResources<Machine>)

  /// `ImageInstanceCache.acquire` for the running train, under the cache's
  /// exclusion.
  mutating func acquire(_ code: NativeExecutableSegment) -> ImageInstanceAcquire

  /// `ImageInstanceCache.release`, under the cache's exclusion.
  mutating func release(_ hold: ImageInstanceHold) -> ImageInstanceRelease

  /// Draw the image's randomized placement (section 13.9) and reserve it in
  /// the process's address space: `bytes` long, which is the size of the
  /// image's staging buffer. Nil when the process has no room.
  mutating func place(_ resources: ProcessImageResources<Machine>, bytes: UInt64)
    -> ImagePlacementReservation?

  /// A placement no image is mapped in any more leaves the address space.
  mutating func unplace(_ placement: ImagePlacementReservation)

  /// The binding installer for the image in this process: the machine's
  /// (`PlainImageBinder` or `ArmImageBinder`), with the image's role, its
  /// resolved runtime bindings and scratch that is the binder's until the
  /// install returns. `imports` holds the resolved address of every import,
  /// `tls` the image's block in the process's static TLS layout. Nil
  /// refuses the image.
  mutating func binder(
    for resources: ProcessImageResources<Machine>, directory: LoaderDirectory,
    section: UnsafeRawBufferPointer, imports: UnsafeBufferPointer<UInt64>,
    tls: ImageTLSReservation, context: ImageInitializerContext
  ) -> Binder?

  /// Initialize a late-loaded image's TLS block in every thread the process
  /// already has (TVISA.md section 19.2). Called after the image's loader
  /// writes and final protections are in place and before its reservation in
  /// `layout` is published. `image` names the process's written copy of the
  /// template. The implementation holds the process's thread registry stable,
  /// quiesces the threads it writes (the loading thread excepted), writes only
  /// through the user-copy path, and
  /// answers false when any block cannot be initialized; the installer then
  /// unloads the image and leaves the layout unpublished.
  mutating func initializeLateTLS(image: ProcessTLSImage, layout: StaticTLSLayout) -> Bool

  /// Whether every persistent mutable extent the provider itself writes is
  /// disjoint from `extent`. This is the ownership surface a process
  /// composition uses when the provider is pinned beside an installer and a
  /// process image set. `CatalogImageProvider` implements it for the
  /// process's image-placement table; providers with no pinned mutable table
  /// use the default true answer. Memory vended with one image remains the
  /// resources contract of `find` and is checked separately for the image's
  /// whole open lifetime.
  func pinnedMemorySeparate(from extent: Range<UInt>) -> Bool
}

extension ProcessImageProvider {
  /// Providers without persistent mutable lookup or placement storage have
  /// no provider-owned extent that can overlap another process object.
  public func pinnedMemorySeparate(from _: Range<UInt>) -> Bool { true }
}

/// The process an executable is launched as (section 11.2 step 1).
public struct ProcessImageOwner {
  /// The process, as its protected entitlement record names it.
  public var process: UInt64
  /// The entitlement ceiling of its job (section 9.5).
  public var jobCeiling: UInt64

  public init(process: UInt64, jobCeiling: UInt64) {
    self.process = process
    self.jobCeiling = jobCeiling
  }
}

/// Why the last install was refused.
public enum ProcessImageInstallRefusal {
  /// The installer's pinned memory or the call's import storage is not
  /// owned exactly. Nothing was touched.
  case invalid
  /// The image is not one this installer has open, or it is installed.
  case notOpen
  /// The process's address space has no room for the image.
  case noPlacement
  /// The image's thread-local block could not be reserved; `tlsExhausted`
  /// is `TVISA-RT-0003`.
  case threadLocals(ImageTLSReservationResult)
  /// The kernel made no binder for the image.
  case noBinder
  /// A framework could not be loaded and bound.
  case load(ImageBoundLoad)
  /// The executable could not be launched.
  case launch(ImageProcessLaunch)
  /// A late image's TLS block could not be initialized in every existing
  /// thread; the image was unloaded and its layout was not published.
  case threadInitialization
}

/// One opened image of the process.
struct ProcessOpenImage<Machine: ImageDataMachine> {
  var resources: ProcessImageResources<Machine>
  var admission: LoaderExecutionAdmission
  var image: InspectedImage
  var directory: LoaderDirectory
  var section: UnsafeRawBufferPointer
  var hold: ImageInstanceHold
  var owner: ProcessImageOwner?
  var placement: ImagePlacementReservation? = nil
  var bound: ImageBoundProcess? = nil
  var launched: ImageProcessLaunched? = nil
  var tls: ImageTLSReservation? = nil
  /// The ELF machine of the binder that installed the image. Startup evidence
  /// uses this exact machine rather than rereading a header field a caller
  /// could interpret differently after the image was admitted.
  var machine: UInt16? = nil
  /// The process's TLS layout before this image's block was reserved.
  var layoutBefore: StaticTLSLayout? = nil
  /// The images installed before and after this one.
  var older = -1
  var newer = -1
}

/// Pinned storage of one image a process can have open. The installer alone
/// reads it.
public struct ProcessImageSlot<Machine: ImageDataMachine> {
  var open: ProcessOpenImage<Machine>? = nil
  var nextFree = -1
  public init() {}
}

public struct ProcessImageMemoryInstaller<Port: ProtectedMemoryPort, Provider: ProcessImageProvider>:
  ProcessImageInstaller
{
  public typealias Image = Int
  public typealias Machine = Provider.Machine

  public let protected: KernelProtectedData<Port>
  public var provider: Provider
  /// Which thread runs the initializers of the images installed from now
  /// on: the main thread for the images of process creation, the loading
  /// thread afterwards. Process composition uses
  /// `startLoadingThreadImages` for that transition so the exact initial
  /// thread, completed initializers and startup entry are reproved first.
  public var context: ImageInitializerContext
  /// One page of scratch, the installer's during each call.
  public var frame: UnsafeMutableBufferPointer<UInt8>
  /// Why the last `install` returned nil.
  public private(set) var lastRefusal: ProcessImageInstallRefusal? = nil
  /// Images open: holds on the cache.
  public private(set) var openCount = 0
  /// How many installed process images belonged to startup when the initial
  /// load first published the static-TLS surplus. This is module-internal
  /// composition evidence: later loads must not be retroactively treated as
  /// initial images when the main-thread area is made.
  var initialImageCount: Int?
  /// The bootstrap-channel argument of the last complete initial-thread
  /// preparation. This is installer-owned process-creation evidence; a
  /// caller retrying or substituting the handoff never supplies the argument
  /// against which admission is reproved.
  var initialThreadBootstrap: UInt64?

  // Internal, never public: startup composition must read the exact open-image
  // evidence the installer owns. Callers outside the module cannot substitute
  // another file, plan, machine or process instance for the registered image.
  let slots: UnsafeMutableBufferPointer<ProcessImageSlot<Machine>>
  // Internal, never public: composition edges of this module must use the
  // exact object and address spaces the installer loaded into, while callers
  // outside the module cannot substitute a different memory domain.
  let objects: UnsafePointer<MemoryObjectSpace>
  let space: UnsafePointer<UserAddressSpace>
  // Internal, never public: composition edges of this module must read the
  // exact layout the installer reserved into, while callers outside the
  // module cannot substitute or mutate it behind the installer's back.
  let layout: UnsafeMutablePointer<StaticTLSLayout>
  private var free = -1
  /// The image installed last and not removed.
  private var newest = -1

  /// The installer of one process over storage the caller pins for the
  /// process's lifetime: `slots` bounds the images the process can have
  /// open, `layout` is the process's static TLS layout and `frame` is its
  /// page of loader scratch. Those three extents must be pairwise disjoint;
  /// provider resources and operation inputs pinned alongside an image must
  /// be disjoint from them too. Mutating entry points prove that ownership
  /// before writing, since even rollback cannot safely write through memory
  /// whose overlap corrupts the state directing rollback.
  public init(
    protected: KernelProtectedData<Port>, provider: Provider,
    slots: UnsafeMutableBufferPointer<ProcessImageSlot<Machine>>,
    objects: UnsafePointer<MemoryObjectSpace>, space: UnsafePointer<UserAddressSpace>,
    layout: UnsafeMutablePointer<StaticTLSLayout>, frame: UnsafeMutableBufferPointer<UInt8>,
    context: ImageInitializerContext = .processMainThread
  ) {
    self.protected = protected
    self.provider = provider
    self.slots = slots
    self.objects = objects
    self.space = space
    self.layout = layout
    self.frame = frame
    self.context = context
    // Initialization is the first write through the pinned extents, so it
    // is also the first ownership proof. Malformed overlapping memory never
    // becomes an installer whose first slot write corrupts the layout or
    // frame it overlaps; every later entry point refuses it instead.
    if processImageInstallerPinnedMemoryOwnership(slots: slots, layout: layout, frame: frame) {
      for at in slots.indices {
        slots[at] = ProcessImageSlot()
        slots[at].nextFree = at + 1 < slots.count ? at + 1 : -1
      }
      free = slots.isEmpty ? -1 : 0
    } else {
      free = -1
    }
  }

  /// Whether the slots, layout and frame pinned for the process are exact
  /// separate memory. No mutating entry point may run when they are not:
  /// even rollback writes memory, so it cannot be used to repair ownership
  /// whose corruption it would itself write through.
  var pinnedMemoryIsOwned: Bool {
    processImageInstallerPinnedMemoryOwnership(slots: slots, layout: layout, frame: frame)
  }

  func separateFromPinnedMemory(_ extent: Range<UInt>?) -> Bool {
    processImageInstallerSeparateFromPinnedMemory(
      extent, slots: slots, layout: layout, frame: frame)
  }

  /// Whether an extent cannot corrupt persistent installer state. Page-in
  /// operations never use the installer's own frame, so that pinned page may
  /// deliberately be passed back as their scratch; slots and the TLS layout
  /// may not.
  func separateFromPinnedStateMemory(_ extent: Range<UInt>?) -> Bool {
    processImageInstallerSeparateFromPinnedStateMemory(
      extent, slots: slots, layout: layout, frame: frame)
  }

  /// Whether every byte extent pinned with an opened image is owned exactly.
  /// Provider memory is authoritative input for the whole open/install/close
  /// lifetime. Each mutable role must be disjoint from every other mutable
  /// role and from the immutable file, module name, export evidence, linkage evidence and
  /// page-index evidence: resolution writes import words before binding,
  /// staging and protection plans are written during the load, and rollback
  /// reads the same evidence while it undoes those writes. Immutable inputs
  /// may share bytes with one another (a module name can be image-owned
  /// bytes), but no loader write may ever share them. Every extent must also
  /// stay outside the installer's slots, layout and frame.
  private func resourcesSeparateFromPinnedMemory(
    _ resources: ProcessImageResources<Machine>
  ) -> Bool {
    guard
      let fileExtent = loaderMemoryExtent(resources.file.baseAddress, resources.file.count),
      let nameExtent = loaderMemoryExtent(resources.name.baseAddress, resources.name.count),
      let importsExtent = loaderMemoryTypedExtent(resources.importAddresses),
      let planExtent = loaderMemoryTypedExtent(resources.plan),
      let sharingExtent = loaderMemoryTypedExtent(resources.protection.sharingPlan),
      let relroExtent = loaderMemoryTypedExtent(resources.protection.relroPlan),
      let coverageExtent = loaderMemoryTypedExtent(resources.protection.coverage),
      let outputExtent = loaderMemoryTypedExtent(resources.protection.output),
      let stagingExtent = loaderMemoryExtent(
        resources.staging.baseAddress, resources.staging.count),
      let dataExtent = loaderMemoryPointerExtent(UnsafePointer(resources.data)),
      let nodesExtent = loaderMemoryTypedExtent(resources.pageNodes)
    else { return false }

    guard separateFromPinnedMemory(fileExtent), separateFromPinnedMemory(nameExtent),
      separateFromPinnedMemory(importsExtent), separateFromPinnedMemory(planExtent),
      separateFromPinnedMemory(sharingExtent), separateFromPinnedMemory(relroExtent),
      separateFromPinnedMemory(coverageExtent), separateFromPinnedMemory(outputExtent),
      separateFromPinnedMemory(stagingExtent), separateFromPinnedMemory(dataExtent),
      separateFromPinnedMemory(nodesExtent)
    else { return false }

    // No mutable role overlaps another. Keep the proof scalar: this kernel
    // loader cannot allocate even a fixed array of extents to iterate over.
    guard loaderMemorySeparate(importsExtent, planExtent),
      loaderMemorySeparate(importsExtent, sharingExtent),
      loaderMemorySeparate(importsExtent, relroExtent),
      loaderMemorySeparate(importsExtent, coverageExtent),
      loaderMemorySeparate(importsExtent, outputExtent),
      loaderMemorySeparate(importsExtent, stagingExtent),
      loaderMemorySeparate(importsExtent, dataExtent),
      loaderMemorySeparate(planExtent, sharingExtent),
      loaderMemorySeparate(planExtent, relroExtent),
      loaderMemorySeparate(planExtent, coverageExtent),
      loaderMemorySeparate(planExtent, outputExtent),
      loaderMemorySeparate(planExtent, stagingExtent),
      loaderMemorySeparate(planExtent, dataExtent),
      loaderMemorySeparate(sharingExtent, relroExtent),
      loaderMemorySeparate(sharingExtent, coverageExtent),
      loaderMemorySeparate(sharingExtent, outputExtent),
      loaderMemorySeparate(sharingExtent, stagingExtent),
      loaderMemorySeparate(sharingExtent, dataExtent),
      loaderMemorySeparate(relroExtent, coverageExtent),
      loaderMemorySeparate(relroExtent, outputExtent),
      loaderMemorySeparate(relroExtent, stagingExtent),
      loaderMemorySeparate(relroExtent, dataExtent),
      loaderMemorySeparate(coverageExtent, outputExtent),
      loaderMemorySeparate(coverageExtent, stagingExtent),
      loaderMemorySeparate(coverageExtent, dataExtent),
      loaderMemorySeparate(outputExtent, stagingExtent),
      loaderMemorySeparate(outputExtent, dataExtent),
      loaderMemorySeparate(stagingExtent, dataExtent)
    else { return false }

    func immutableIsSeparate(fromWrites immutable: Range<UInt>?) -> Bool {
      loaderMemorySeparate(immutable, importsExtent)
        && loaderMemorySeparate(immutable, planExtent)
        && loaderMemorySeparate(immutable, sharingExtent)
        && loaderMemorySeparate(immutable, relroExtent)
        && loaderMemorySeparate(immutable, coverageExtent)
        && loaderMemorySeparate(immutable, outputExtent)
        && loaderMemorySeparate(immutable, stagingExtent)
        && loaderMemorySeparate(immutable, dataExtent)
    }
    guard immutableIsSeparate(fromWrites: fileExtent),
      immutableIsSeparate(fromWrites: nameExtent),
      immutableIsSeparate(fromWrites: nodesExtent)
    else { return false }

    if let exports = resources.exports {
      guard let pinned = processImageInstallerPinnedMemoryExtents(
        slots: slots, layout: layout, frame: frame),
        exports.memoryDisjoint(from: pinned.slots), exports.memoryDisjoint(from: pinned.layout),
        exports.memoryDisjoint(from: pinned.frame),
        exports.memoryDisjoint(from: importsExtent), exports.memoryDisjoint(from: planExtent),
        exports.memoryDisjoint(from: sharingExtent), exports.memoryDisjoint(from: relroExtent),
        exports.memoryDisjoint(from: coverageExtent), exports.memoryDisjoint(from: outputExtent),
        exports.memoryDisjoint(from: stagingExtent), exports.memoryDisjoint(from: dataExtent)
      else { return false }
    }

    if let validated = resources.validatedLink {
      guard
        let validatedFileExtent = loaderMemoryExtent(
          validated.file.baseAddress, validated.file.count),
        let validatedSectionExtent = loaderMemoryExtent(
          validated.section.baseAddress, validated.section.count),
        separateFromPinnedMemory(validatedFileExtent),
        separateFromPinnedMemory(validatedSectionExtent),
        immutableIsSeparate(fromWrites: validatedFileExtent),
        immutableIsSeparate(fromWrites: validatedSectionExtent)
      else { return false }
    }
    return true
  }

  func opened(_ image: Int) -> ProcessOpenImage<Machine>? {
    guard image >= 0, image < slots.count else { return nil }
    return slots[image].open
  }

  private func target(_ open: ProcessOpenImage<Machine>, base: UInt64) -> ImageProcessTarget {
    ImageProcessTarget(space: space, base: base, data: open.resources.data)
  }

  /// Take the resources of a judged image into a slot, with a hold on its
  /// instance. Anything but `.opened` leaves the resources with the
  /// provider and nothing held.
  private mutating func adopt(
    _ admission: LoaderExecutionAdmission, _ resources: ProcessImageResources<Machine>,
    owner: ProcessImageOwner?
  ) -> ProcessImageOpen<Int> {
    guard pinnedMemoryIsOwned else {
      provider.giveBack(resources)
      return .refused(.invalid)
    }
    let image: InspectedImage
    switch admission {
    case .refused(let refusal):
      // A refused admission never adopts the resources, so their extents do
      // not decide which admission refusal the caller receives.
      provider.giveBack(resources)
      return .refused(refusal)
    case .admitted(let admitted, _): image = admitted
    }
    guard resourcesSeparateFromPinnedMemory(resources) else {
      provider.giveBack(resources)
      return .refused(.invalid)
    }
    let slot = free
    guard slot >= 0 else {
      provider.giveBack(resources)
      return .exhausted
    }
    // The records are read from the admitted file and nowhere else.
    guard let range = image.loaderRecords, range.lowerBound >= 0,
      range.upperBound <= resources.file.count, range.lowerBound <= range.upperBound,
      (owner == nil) == (resources.exports != nil),
      (owner == nil) != resources.name.isEmpty
    else {
      provider.giveBack(resources)
      return .refused(.invalid)
    }
    let section = UnsafeRawBufferPointer(rebasing: resources.file[range])
    if let validated = resources.validatedLink {
      guard validated.file.baseAddress == resources.file.baseAddress,
        validated.file.count == resources.file.count,
        validated.section.baseAddress == section.baseAddress,
        validated.section.count == section.count,
        validated.reservationBytes == UInt64(resources.staging.count)
      else {
        provider.giveBack(resources)
        return .refused(.invalid)
      }
    }
    guard
      let directory = inspectLoaderRecords(
        section, addressLimit: UInt64(resources.staging.count))
    else {
      provider.giveBack(resources)
      return .refused(.invalid)
    }
    guard case .held(let hold) = provider.acquire(resources.code) else {
      provider.giveBack(resources)
      return .exhausted
    }
    free = slots[slot].nextFree
    slots[slot].nextFree = -1
    slots[slot].open = ProcessOpenImage(
      resources: resources, admission: admission, image: image, directory: directory,
      section: section, hold: hold, owner: owner)
    openCount += 1
    return .opened(
      slot, ProcessImageRecords(directory: directory, section: section, name: resources.name))
  }

  /// Open the process's executable, which the caller found and judged.
  /// `.opened` carries what `ProcessImageSet.load` takes; the set closes the
  /// image when it refuses the load and at `unloadAll`. The resources are
  /// the installer's from this call on, whatever it answers.
  public mutating func openExecutable(
    _ admission: LoaderExecutionAdmission, resources: ProcessImageResources<Machine>,
    owner: ProcessImageOwner
  ) -> ProcessImageOpen<Int> {
    adopt(admission, resources, owner: owner)
  }

  public mutating func open(module: UnsafeRawBufferPointer) -> ProcessImageOpen<Int> {
    // Nothing is found, judged or pinned for malformed installer memory or
    // for an image there is no slot for.
    guard pinnedMemoryIsOwned else { return .refused(.invalid) }
    guard free >= 0 else { return .exhausted }
    switch provider.find(module: module) {
    case .missing: return .missing
    case .exhausted: return .exhausted
    case .refused(let refusal): return .refused(refusal)
    case .found(let admission, let resources):
      return adopt(admission, resources, owner: nil)
    }
  }

  public mutating func importAddresses(of image: Int) -> UnsafeMutableBufferPointer<UInt64>? {
    guard pinnedMemoryIsOwned else { return nil }
    return opened(image)?.resources.importAddresses
  }

  /// Install one open image. `imports` is immutable resolved-address input
  /// for the binder and must not share bytes with the installer's slots,
  /// static-TLS layout or page frame; a violation refuses as `.invalid`
  /// before placement.
  public mutating func install(_ image: Int, imports: UnsafeBufferPointer<UInt64>)
    -> ProcessImageInstalled?
  {
    guard pinnedMemoryIsOwned,
      separateFromPinnedMemory(loaderMemoryTypedExtent(imports))
    else {
      lastRefusal = .invalid
      return nil
    }
    guard var open = opened(image), open.bound == nil else {
      lastRefusal = .notOpen
      return nil
    }
    let bytes = UInt64(open.resources.staging.count)
    // A placement drawn before the call (a batch closure load fixes every
    // base before resolving the closure) stays the caller's to withdraw on
    // every failure path; one this call draws is this call's.
    let callerPlaced = open.placement != nil
    let placement: ImagePlacementReservation
    if let existing = open.placement {
      placement = existing
    } else if let made = provider.place(open.resources, bytes: bytes) {
      placement = made
    } else {
      lastRefusal = .noPlacement
      return nil
    }
    // The block is reserved in a copy of the layout: a refused image leaves
    // the process's layout as it was.
    let before = layout.pointee
    var staged = before
    let reserved: ImageTLSReservationResult
    switch context {
    case .processMainThread:
      if let made = reserveInitialImageTLS(open.image, file: open.resources.file, layout: &staged) {
        reserved = .reserved(made)
      } else {
        reserved = .invalid
      }
    case .loadingThread:
      reserved = lateImageTLSReservation(open.image, file: open.resources.file, layout: &staged)
    }
    guard case .reserved(let tls) = reserved else {
      if !callerPlaced { provider.unplace(placement) }
      lastRefusal = .threadLocals(reserved)
      return nil
    }
    guard
      var binder = provider.binder(
        for: open.resources, directory: open.directory, section: open.section, imports: imports,
        tls: tls, context: context)
    else {
      if !callerPlaced { provider.unplace(placement) }
      lastRefusal = .noBinder
      return nil
    }
    if let validated = open.resources.validatedLink, !binder.validateLinkage(validated) {
      if !callerPlaced { provider.unplace(placement) }
      lastRefusal = .noBinder
      return nil
    }
    open.machine = binder.machine

    let target = target(open, base: placement.range.lowerBound)
    let bound: ImageBoundProcess
    var launchedProcess: ImageProcessLaunched? = nil
    if let owner = open.owner {
      let launch = protected.launchExecutable(
        owner: owner.process, admission: open.admission, jobCeiling: owner.jobCeiling,
        file: open.resources.file, code: open.resources.code, train: open.hold.train,
        plan: open.resources.plan, protection: open.resources.protection, objects: objects,
        storage: open.hold.storage, target: target, placement: placement,
        staging: open.resources.staging, frame: frame, machine: &open.resources.machine,
        binder: &binder)
      guard case .launched(let launched) = launch else {
        slots[image].open = open
        if !callerPlaced { provider.unplace(placement) }
        lastRefusal = .launch(launch)
        return nil
      }
      launchedProcess = launched
      open.launched = launched
      bound = launched.process
    } else {
      let load = protected.loadBoundProcess(
        open.image, file: open.resources.file, code: open.resources.code,
        train: open.hold.train, plan: open.resources.plan,
        protection: open.resources.protection, objects: objects, storage: open.hold.storage,
        target: target, placement: placement, staging: open.resources.staging, frame: frame,
        machine: &open.resources.machine, binder: &binder)
      guard case .loaded(let made) = load else {
        slots[image].open = open
        if !callerPlaced { provider.unplace(placement) }
        lastRefusal = .load(load)
        return nil
      }
      bound = made
    }

    if context == .loadingThread, tls.hasTemplate {
      let tlsImage = ProcessTLSImage(
        reservation: tls, data: UnsafePointer(open.resources.data),
        protections: UnsafeBufferPointer(open.resources.plan))
      guard provider.initializeLateTLS(image: tlsImage, layout: staged) else {
        // The load is already sealed in the process; undo exactly the half
        // that was made, then give the placement back. The layout was never
        // published, so no thread can have observed partially written surplus
        // as TLS.
        if let launchedProcess {
          _ = protected.endLaunchedProcess(
            launchedProcess, code: open.resources.code, plan: UnsafeBufferPointer(open.resources.plan),
            objects: objects, storage: open.hold.storage, target: target, frame: frame,
            machine: &open.resources.machine)
        } else {
          _ = protected.unloadProcess(
            bound.instance, code: open.resources.code,
            protections: UnsafeBufferPointer(open.resources.plan), objects: objects,
            storage: open.hold.storage, target: target, frame: frame, machine: &open.resources.machine)
        }
        // The process record and instance hold consumed above are gone with
        // the load; nothing may end them a second time when the refused
        // image is closed.
        open.bound = nil
        open.launched = nil
        slots[image].open = open
        if !callerPlaced { provider.unplace(placement) }
        lastRefusal = .threadInitialization
        return nil
      }
    }

    layout.pointee = staged
    open.placement = placement
    open.bound = bound
    open.tls = tls
    open.layoutBefore = before
    open.older = newest
    open.newer = -1
    if newest >= 0 { slots[newest].open?.newer = image }
    newest = image
    slots[image].open = open
    lastRefusal = nil
    return ProcessImageInstalled(
      placement: placement, exports: open.resources.exports, registration: bound.registration)
  }

  public mutating func finishLoad(context: ImageInitializerContext) -> Bool {
    guard pinnedMemoryIsOwned else { return false }
    guard context == .processMainThread else { return true }
    // The surplus is process-lifetime state. Publishing it is idempotent:
    // the set of initial images is closed the first time an initial load
    // completes, and later initial-context completions change nothing.
    guard !layout.pointee.hasSurplus else { return true }
    guard layout.pointee.reserveSurplus() else { return false }
    var installed = 0
    var cursor = newest
    while cursor >= 0 {
      installed += 1
      cursor = slots[cursor].open?.older ?? -1
    }
    initialImageCount = installed
    return true
  }

  /// The whole static-TLS layout before a composed closure batch, when the
  /// installer's pinned memory is owned. The layout is value state and the
  /// batch runs under the process's image exclusion, so this copy is exact.
  func tlsLayoutSnapshot() -> StaticTLSLayout? {
    guard pinnedMemoryIsOwned else { return nil }
    return layout.pointee
  }

  /// Restore a snapshot after every image of a refused composed batch has
  /// been removed. Per-image removal deliberately keeps a published surplus,
  /// but publication failure means the initial load never completed: its
  /// newly reserved surplus leaves with the rest of the batch. Calls run in
  /// that rollback edge alone, never as a general TLS mutation.
  mutating func restoreTLSLayoutAfterRefusedBatch(_ snapshot: StaticTLSLayout?) {
    guard pinnedMemoryIsOwned, let snapshot else { return }
    layout.pointee = snapshot
  }

  public mutating func remove(_ image: Int) {
    guard pinnedMemoryIsOwned else { return }
    guard var open = opened(image), let bound = open.bound, let placement = open.placement
    else { return }
    let target = target(open, base: placement.range.lowerBound)
    let plan = UnsafeBufferPointer(open.resources.plan)
    if let launched = open.launched {
      _ = protected.endLaunchedProcess(
        launched, code: open.resources.code, plan: plan, objects: objects,
        storage: open.hold.storage, target: target, frame: frame,
        machine: &open.resources.machine)
    } else {
      _ = protected.unloadProcess(
        bound.instance, code: open.resources.code, protections: plan, objects: objects,
        storage: open.hold.storage, target: target, frame: frame,
        machine: &open.resources.machine)
    }
    provider.unplace(placement)
    // The newest image's block is the end of the layout: the layout goes
    // back to what it was. An older image's block stays reserved, as blocks
    // after it were laid out from it.
    if newest == image {
      let hadSurplus = layout.pointee.hasSurplus
      if let before = open.layoutBefore {
        layout.pointee = before
        // The 64 KiB late-load surplus belongs to the process once the
        // initial load publishes it, not to the newest image being removed.
        // Restore it over the blocks that remain so a later image can still
        // use it.
        if hadSurplus, !layout.pointee.hasSurplus { _ = layout.pointee.reserveSurplus() }
      }
      newest = open.older
    }
    if open.older >= 0 { slots[open.older].open?.newer = open.newer }
    if open.newer >= 0 {
      slots[open.newer].open?.older = open.older
      // The next image's "before" included this block; it keeps it.
    }
    open.placement = nil
    open.bound = nil
    open.launched = nil
    open.tls = nil
    open.layoutBefore = nil
    open.older = -1
    open.newer = -1
    slots[image].open = open
  }

  public mutating func close(_ image: Int) {
    guard pinnedMemoryIsOwned else { return }
    guard opened(image) != nil else { return }
    remove(image)
    guard var open = slots[image].open else { return }
    // An image that was placed but never installed still holds its
    // reservation; `remove` only withdraws the placements of bound images.
    if let placement = open.placement {
      provider.unplace(placement)
      open.placement = nil
      slots[image].open = open
    }
    _ = provider.release(open.hold)
    provider.giveBack(open.resources)
    slots[image].open = nil
    slots[image].nextFree = free
    free = image
    openCount -= 1
  }

  /// Draw the image's randomized placement ahead of its install. A batch
  /// closure load fixes every image's base before the closure's imports are
  /// resolved, since resolution binds each module at its fixed load bias;
  /// `install` then uses the placement already drawn instead of drawing its
  /// own, and leaves its withdrawal on a refusal to the caller. False when
  /// the image is not open and uninstalled, is placed already, or the
  /// process has no room.
  public mutating func placeOpen(_ image: Int) -> Bool {
    guard pinnedMemoryIsOwned else { return false }
    guard var open = opened(image), open.bound == nil, open.placement == nil else {
      return false
    }
    let bytes = UInt64(open.resources.staging.count)
    guard let placement = provider.place(open.resources, bytes: bytes) else { return false }
    open.placement = placement
    slots[image].open = open
    return true
  }

  /// Withdraw the placement of an open image nothing was installed into.
  /// The image stays open.
  public mutating func unplaceOpen(_ image: Int) {
    guard pinnedMemoryIsOwned else { return }
    guard var open = opened(image), open.bound == nil, let placement = open.placement
    else { return }
    provider.unplace(placement)
    open.placement = nil
    slots[image].open = open
  }

  /// The placement of an open image, once drawn.
  public func placement(of image: Int) -> ImagePlacementReservation? {
    guard pinnedMemoryIsOwned else { return nil }
    return opened(image)?.placement
  }

  /// The launch of the process's executable, once installed: its entry
  /// address and its entitlement record (section 11.2 step 1).
  public func launched(_ image: Int) -> ImageProcessLaunched? {
    guard pinnedMemoryIsOwned else { return nil }
    return opened(image)?.launched
  }

  /// The process's hold on an installed image's instance.
  public func instance(of image: Int) -> ImageProcessInstance? {
    guard pinnedMemoryIsOwned else { return nil }
    return opened(image)?.bound?.instance
  }

  /// An installed image's part of the main thread's static TLS area, for
  /// `ProcessMainThreadArea.make`.
  public func threadLocals(of image: Int) -> ProcessTLSImage? {
    guard pinnedMemoryIsOwned else { return nil }
    guard let open = opened(image), open.bound != nil, let tls = open.tls else { return nil }
    return ProcessTLSImage(
      reservation: tls, data: UnsafePointer(open.resources.data),
      protections: UnsafeBufferPointer(open.resources.plan))
  }

  /// The code mapping of an installed image, for `populateImageCode` and
  /// for a code-page fault in it. `frame` is one page of scratch that is
  /// the mapping's alone. A caller that keeps the mapping also keeps the
  /// machine state its page-in operations advance; `populateCode` below is
  /// the installer's state-preserving form.
  public func mapping(of image: Int, frame: UnsafeMutableBufferPointer<UInt8>)
    -> ImageInstanceMapping<Machine>?
  {
    guard pinnedMemoryIsOwned,
      separateFromPinnedMemory(loaderMemoryTypedExtent(frame)),
      let open = opened(image), let bound = open.bound
    else { return nil }
    return ImageInstanceMapping(
      of: bound.instance, code: open.resources.code, objects: objects,
      storage: open.hold.storage, frame: frame, machine: open.resources.machine)
  }

  /// Populate the code of an installed image through its own catalog-held
  /// page index. `frame` and `witnessScratch` are scratch of this call alone
  /// (ordinarily per CPU): the frame is one page and the witness scratch is
  /// sized as `NativeExecutableSegment.witnesses` requires for the image.
  /// Both writable extents are proved disjoint from one another, the cached
  /// chaining values and the immutable image file before the first witness
  /// or storage read. The machine state advanced by the reads, revocations
  /// or object destruction of the population is written back to the image's
  /// resources. Nil when `image` is not open and installed.
  public mutating func populateCode(
    of image: Int, frame: UnsafeMutableBufferPointer<UInt8>,
    witnessScratch: UnsafeMutableRawBufferPointer, pageBudget: Int
  ) -> ImageCodePopulation? {
    guard var open = opened(image), let bound = open.bound else { return nil }
    guard pinnedMemoryIsOwned,
      separateFromPinnedStateMemory(loaderMemoryTypedExtent(frame)),
      separateFromPinnedStateMemory(
        loaderMemoryExtent(witnessScratch.baseAddress, witnessScratch.count))
    else { return .invalid }
    guard imageCodePageInMemoryOwnership(
      file: open.resources.file, frame: frame, witnessScratch: witnessScratch,
      nodes: open.resources.pageNodes)
    else { return .invalid }
    guard var mapping = ImageInstanceMapping(
      of: bound.instance, code: open.resources.code, objects: objects,
      storage: open.hold.storage, frame: frame, machine: open.resources.machine)
    else { return nil }
    let populated = protected.populateImageCode(
      open.resources.code, image: bound.instance.image, nodes: open.resources.pageNodes,
      witnessScratch: witnessScratch, pageBudget: pageBudget, memory: &mapping)
    open.resources.machine = mapping.machine
    slots[image].open = open
    return populated
  }

  /// Serve a fault at `address` in the code of an installed image.
  ///
  /// The fault address is a process address, not an image RVA: this entry
  /// point proves it is inside the image's exact code extent before any
  /// storage is read. Pages of the instance arrive in the code object's
  /// order, so a fault can require
  /// earlier pages as well as the faulting one; `pageBudget` bounds how many
  /// pages this call verifies. Progress is never lost: `.unavailable` after
  /// the budget is spent may be retried, while a verification failure keeps
  /// the exact terminating answer `codePageFault` produced. The machine
  /// state advanced by every read, revocation or object destruction is
  /// written back to the image's resources. Nil when `image` is not open
  /// and installed; `.notCode` when the address names no code page of it.
  /// Once the address is known to name a code page, a frame or witness
  /// extent overlapping immutable image evidence is refused before any
  /// storage is read; since `CodePageFault` is the fault path's vocabulary
  /// rather than a caller-validation result, that refusal is `.unavailable`,
  /// never a signature failure.
  public mutating func faultCode(
    of image: Int, address: UInt64, frame: UnsafeMutableBufferPointer<UInt8>,
    witnessScratch: UnsafeMutableRawBufferPointer, pageBudget: Int
  ) -> CodePageFault? {
    guard var open = opened(image), let bound = open.bound, let placement = open.placement
    else { return nil }
    guard var mapping = ImageInstanceMapping(
      of: bound.instance, code: open.resources.code, objects: objects,
      storage: open.hold.storage, frame: frame, machine: open.resources.machine)
    else { return nil }
    let base = placement.range.lowerBound
    let codeStart = base + mapping.codeRVA
    let codeBytes = mapping.codePages * mapping.pageSize
    guard address >= codeStart, address - codeStart < codeBytes else { return .notCode }
    guard pinnedMemoryIsOwned,
      separateFromPinnedStateMemory(loaderMemoryTypedExtent(frame)),
      separateFromPinnedStateMemory(
        loaderMemoryExtent(witnessScratch.baseAddress, witnessScratch.count)),
      imageCodePageInMemoryOwnership(
      file: open.resources.file, frame: frame, witnessScratch: witnessScratch,
      nodes: open.resources.pageNodes)
    else { return .unavailable }
    let populated = protected.populateImageCode(
      open.resources.code, image: bound.instance.image, nodes: open.resources.pageNodes,
      witnessScratch: witnessScratch, pageBudget: pageBudget, memory: &mapping)
    open.resources.machine = mapping.machine
    slots[image].open = open
    switch populated {
    case .mapped: return .published
    case .more, .invalid, .mapFailed: return .unavailable
    case .notExecutable: return .notExecutable
    case .stopped(let fault): return fault
    }
  }

  /// The executable segment of an open image, with its page index.
  public func code(of image: Int) -> NativeExecutableSegment? {
    guard pinnedMemoryIsOwned else { return nil }
    return opened(image)?.resources.code
  }
}
