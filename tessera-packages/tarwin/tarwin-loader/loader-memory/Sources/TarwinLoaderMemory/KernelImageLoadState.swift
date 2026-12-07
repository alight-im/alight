import TarwinLoader

// The kernel-owned state behind `CatalogImageProvider` (Tarwin.md section
// 7.2 steps 1 to 3 and its image-cache paragraph, and section 25.3 rules 3
// and 4). The provider already knows how one process opens, judges, pins and
// places an image; this value composes the state every process shares: the
// trust store and revocation list, the framework catalog and the per-train
// image instance cache. It is the production conformer of `ImageLoadKernel`
// that a kernel composition pins once and then passes to each process's
// provider.
//
// The important boundary is authority rather than convenience. Image files
// never choose trust roots, revocation input never advances part of the
// state, and a judgement never pairs a file with caller-supplied device
// finalization evidence. Boot-root enrolment, revocation installation,
// developer-mode changes and certificate-validation time all mutate the
// trust state and advance the catalog epoch in one serialized edge. Catalog
// insertion and removal are catalog-local. Instance caching uses the running
// train recorded in the trust state, never a train byte of the image being
// cached.
//
// This type is deliberately a lightweight copyable handle to kernel-pinned
// memory, not an allocating owner. The non-copyable trust, catalog and cache
// authorities live at stable addresses supplied by the kernel composition;
// copying the handle for each process provider copies no authority and the
// catalog pointer returned by `lockCatalog` is the pinned catalog itself.

/// Machine-dependent services the shared image-loading state cannot supply.
///
/// The platform implementation is the surrounding kernel composition. When
/// it is a value it must be a handle to shared kernel lock/service state:
/// copying the state handle for another process must never copy a lock's
/// ownership meaning. Its lock operations must provide mutual exclusion for
/// the named state and its
/// trust shared/exclusive pair must implement reader/writer exclusion. The
/// locking order used here is trust exclusive before catalog; no operation
/// takes catalog before trust. Allocation must be independent of those two
/// locks because judgement and pinned root enrolment allocate while trust
/// exclusion is held. Catalog, cache, random, image-storage, binder and
/// late-TLS operations have the same meaning as in `ImageLoadKernel`.
public protocol KernelImageLoadPlatform: ImageJudgementMemory {
  associatedtype Machine: ImageDataMachine
  associatedtype Binder: ImageProcessBinder

  /// The ELF machine of images this kernel runs.
  var machine: UInt16 { get }

  /// Exclude other users of the framework catalog until
  /// `releaseCatalogLock`.
  mutating func acquireCatalogLock()
  mutating func releaseCatalogLock()

  /// Share the trust state with other readers until
  /// `releaseTrustSharedLock`.
  mutating func acquireTrustSharedLock()
  mutating func releaseTrustSharedLock()

  /// Exclude readers and writers of the trust state until
  /// `releaseTrustExclusiveLock`.
  mutating func acquireTrustExclusiveLock()
  mutating func releaseTrustExclusiveLock()

  /// Exclude other users of the image instance cache until
  /// `releaseImageCacheLock`.
  mutating func acquireImageCacheLock()
  mutating func releaseImageCacheLock()

  /// Another process is judging the image this one needs: let it run.
  /// False gives the load up as out of resources.
  mutating func awaitJudgement() -> Bool

  /// A word of the kernel's CSPRNG.
  mutating func randomWord() -> UInt64

  /// What reads the storage of `file` and revokes translations of it.
  mutating func imageMachine(
    file: UnsafeRawBufferPointer, code: NativeExecutableSegment
  ) -> Machine

  /// The scratch the binder of an image with these records needs, in bytes;
  /// nil refuses the image.
  func binderScratchByteCount(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory
  ) -> Int?

  /// The machine's binder for the image in the process being loaded.
  mutating func binder(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, framework: Bool,
    directory: LoaderDirectory, section: UnsafeRawBufferPointer,
    imports: UnsafeBufferPointer<UInt64>, tls: ImageTLSReservation,
    context: ImageInitializerContext, scratch: UnsafeMutableRawBufferPointer
  ) -> Binder?

  /// Initialize a late-loaded image's TLS block in every existing thread of
  /// the process, as `ProcessImageProvider.initializeLateTLS` requires.
  mutating func initializeLateTLS(image: ProcessTLSImage, layout: StaticTLSLayout) -> Bool
}

/// What removing a framework from the shared catalog did. Built shared
/// state is retired inside the operation when the image is already closed;
/// `.withdrawn` means processes still hold it and the last provider close
/// retires that state instead.
public enum KernelImageFrameworkRemoval: Equatable {
  case removed
  case withdrawn
  case absent
}

/// A consistent diagnostic snapshot of the shared state. It is evidence for
/// kernel observability and tests only; admission never depends on it.
public struct KernelImageLoadStateSnapshot: Equatable {
  public let catalogEpoch: UInt64
  public let installedFrameworkCount: Int
  public let imageCacheHolds: Int
  public let enrolledRootCount: Int
}

private func kernelImageLoadStateExtent<T: ~Copyable>(_ pointer: UnsafeMutablePointer<T>) -> Range<UInt>? {
  let start = UInt(bitPattern: pointer)
  let bytes = UInt(MemoryLayout<T>.stride)
  guard bytes <= UInt.max - start else { return nil }
  return start..<start + bytes
}

private func kernelImageLoadStateInputExtent(_ input: UnsafeRawBufferPointer) -> Range<UInt>? {
  if input.count == 0 { return 0..<0 }
  guard let base = input.baseAddress else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(input.count) <= UInt.max - start else { return nil }
  return start..<start + UInt(input.count)
}

/// The shared trust, catalog and instance-cache owner of a kernel image
/// loader.
///
/// A kernel creates the three member values over their own pinned storage,
/// passes their stable addresses to this value once and then constructs one
/// `CatalogImageProvider` per process over it. `finalization` is the
/// independent evidence for compile-service
/// finalized images (LD-036): the hashes of the exact TVISA input and
/// `libtirrt` build the running installation trusts. It is kernel evidence
/// fixed for the installation, not input repeated by every process.
public struct KernelImageLoadState<Platform: KernelImageLoadPlatform>: ImageLoadKernel {
  public typealias Machine = Platform.Machine
  public typealias Binder = Platform.Binder

  /// The machine-dependent kernel services.
  public private(set) var platform: Platform
  /// Compile-service finalization evidence used by every judgement.
  public let finalization: LoaderFinalizationEvidence?
  /// The pinned trust, catalog and cache authorities. The kernel composition
  /// owns this storage; copying this lightweight state handle copies no
  /// authority. This is what lets every process provider share one kernel
  /// state without any hidden allocation in the loader.
  private let trustMemory: UnsafeMutablePointer<KernelImageTrust>
  private let catalogMemory: UnsafeMutablePointer<ImageCatalog>
  private let cacheMemory: UnsafeMutablePointer<ImageInstanceCache>
  private let trustExtent: Range<UInt>
  private let catalogExtent: Range<UInt>
  private let cacheExtent: Range<UInt>

  /// Compose the kernel's already pinned trust, catalog and cache
  /// authorities. The pointers must remain valid and the values at them must
  /// not move while any provider, catalog hold or cached image exists. Their
  /// object storage is proved disjoint here; their separately pinned index
  /// backing must also be outside these shells and outside the other objects'
  /// backing, as the kernel composition's pinned-memory ownership proof
  /// establishes. Nil when the shells overlap or when the platform's ELF
  /// machine and the trust state's ELF machine differ: admitting one
  /// architecture through another architecture's loader state would make
  /// every later judgement malformed evidence rather than a target refusal.
  public init?(
    platform: Platform, trust: UnsafeMutablePointer<KernelImageTrust>,
    catalog: UnsafeMutablePointer<ImageCatalog>,
    cache: UnsafeMutablePointer<ImageInstanceCache>,
    finalization: LoaderFinalizationEvidence?
  ) {
    let trustExtent = kernelImageLoadStateExtent(trust)
    let catalogExtent = kernelImageLoadStateExtent(catalog)
    let cacheExtent = kernelImageLoadStateExtent(cache)
    guard let trustExtent, let catalogExtent, let cacheExtent,
      platform.machine == trust.pointee.machine,
      !trustExtent.overlaps(catalogExtent), !trustExtent.overlaps(cacheExtent),
      !catalogExtent.overlaps(cacheExtent)
    else { return nil }
    self.platform = platform
    self.trustMemory = trust
    self.catalogMemory = catalog
    self.cacheMemory = cache
    self.trustExtent = trustExtent
    self.catalogExtent = catalogExtent
    self.cacheExtent = cacheExtent
    self.finalization = finalization
  }

  /// Whether immutable input can remain stable while any of the three
  /// authority shells is mutated. The authorities' own constructors prove
  /// their index backing disjoint; this composition adds all three object
  /// shells to that ownership boundary.
  private func inputOutsideAuthorityShells(_ input: UnsafeRawBufferPointer) -> Bool {
    guard let input = kernelImageLoadStateInputExtent(input) else { return false }
    return !input.overlaps(trustExtent) && !input.overlaps(catalogExtent)
      && !input.overlaps(cacheExtent)
  }

  /// Read the diagnostic counters under the same exclusion as the state
  /// they describe. The lock order is trust, catalog, cache; no production
  /// operation acquires those locks in the opposite order, and admission
  /// itself never waits on this diagnostic path.
  public mutating func snapshot() -> KernelImageLoadStateSnapshot {
    platform.acquireTrustSharedLock()
    platform.acquireCatalogLock()
    platform.acquireImageCacheLock()
    let snapshot = KernelImageLoadStateSnapshot(
      catalogEpoch: catalogMemory.pointee.epoch,
      installedFrameworkCount: catalogMemory.pointee.count,
      imageCacheHolds: cacheMemory.pointee.holds,
      enrolledRootCount: trustMemory.pointee.store.count)
    platform.releaseImageCacheLock()
    platform.releaseCatalogLock()
    platform.releaseTrustSharedLock()
    return snapshot
  }

  // MARK: Catalog lifecycle

  /// Install one framework file under its module name. Both buffers remain
  /// immutable catalog input until removal. The catalog itself proves they
  /// are outside its mutable index; this composition also refuses buffers
  /// overlapping any trust, catalog or cache object shell.
  public mutating func installFramework(
    name: UnsafeRawBufferPointer, file: UnsafeRawBufferPointer
  ) -> ImageCatalogInsert {
    guard inputOutsideAuthorityShells(name), inputOutsideAuthorityShells(file)
    else { return .invalid }
    platform.acquireCatalogLock()
    let inserted = catalogMemory.pointee.insert(name: name, file: file)
    platform.releaseCatalogLock()
    return inserted
  }

  /// Free the shared-state block made by `CatalogImageProvider` for one
  /// catalog image. The block is self-describing at its head; this is the
  /// same layout the provider uses, kept inside this module so removal and
  /// reclamation cannot leak merely because they are not process loads.
  private mutating func discardBuilt(_ built: ImageCatalogBuilt) {
    guard let start = UnsafeMutableRawPointer(bitPattern: UInt(built.token)) else { return }
    let bytes = start.assumingMemoryBound(to: CatalogBuiltHeader.self).pointee.byteCount
    platform.free(UnsafeMutableRawBufferPointer(start: start, count: bytes))
  }

  /// Remove the framework installed under `name`. If processes still hold
  /// it the name is withdrawn and their last close retires the shared state;
  /// otherwise this operation retires that state before answering.
  public mutating func removeFramework(
    name: UnsafeRawBufferPointer
  ) -> KernelImageFrameworkRemoval {
    platform.acquireCatalogLock()
    let removed = catalogMemory.pointee.remove(name: name)
    platform.releaseCatalogLock()
    switch removed {
    case .removed(let discard):
      if let discard { discardBuilt(discard) }
      return .removed
    case .withdrawn: return .withdrawn
    case .absent: return .absent
    }
  }

  /// Under memory pressure, retire the shared state of the admitted
  /// framework that has gone unloaded longest. False when every admitted
  /// framework is loaded by some process. The next load judges the image
  /// again; processes already using it are not disturbed because only idle
  /// state is reclaimed.
  public mutating func reclaimIdleFramework() -> Bool {
    platform.acquireCatalogLock()
    let built = catalogMemory.pointee.reclaim()
    platform.releaseCatalogLock()
    guard let built else { return false }
    discardBuilt(built)
    return true
  }

  // MARK: Trust lifecycle

  /// Mutate trust and advance the catalog as one edge. The lock order is
  /// fixed trust-exclusive then catalog, and release is the reverse. A
  /// judgement takes only the shared trust lock, so its answer is either
  /// wholly before or wholly after this edge; the catalog epoch captured
  /// when its work began decides whether the answer is current.
  private mutating func mutateTrust<R>(
    _ body: (inout KernelImageTrust, inout ImageCatalog, inout Platform) -> R
  ) -> R {
    platform.acquireTrustExclusiveLock()
    platform.acquireCatalogLock()
    let result = body(&trustMemory.pointee, &catalogMemory.pointee, &platform)
    platform.releaseCatalogLock()
    platform.releaseTrustExclusiveLock()
    return result
  }

  /// Install a later revocation member. The trust state's canonical-update
  /// rule decides: a malformed, older-train or forgetting list changes
  /// nothing. Input overlapping any authority shell is refused before the
  /// edge begins. A successful install invalidates prior catalog judgements
  /// in the same serialized edge.
  public mutating func installRevocations(
    _ bytes: UnsafeRawBufferPointer
  ) -> ImageTrustChange {
    guard inputOutsideAuthorityShells(bytes) else { return .refused }
    return mutateTrust { trust, catalog, _ in
      trust.install(revocations: bytes, advancing: &catalog)
    }
  }

  /// Enroll already pinned root bytes as a signer class. Successful
  /// enrolment invalidates prior catalog judgements. Input overlapping any
  /// authority shell is invalid. This form is for roots whose storage is
  /// already kernel trust memory; boot-handoff transport bytes must use
  /// `enrollBootRoot` instead.
  public mutating func enrollPinnedRoot(
    _ certificate: UnsafeRawBufferPointer, as signerClass: LoaderSignerClass
  ) -> ImageTrustEnroll {
    guard inputOutsideAuthorityShells(certificate) else { return .invalid }
    return mutateTrust { trust, catalog, _ in
      trust.enroll(root: certificate, as: signerClass, advancing: &catalog)
    }
  }

  /// Copy a root received in boot-chain transport memory into pinned kernel
  /// memory and enroll it in the same lifecycle edge. Input overlapping any
  /// authority shell is invalid. No successful or failed attempt leaves a
  /// copy behind except the enrolled certificate itself, which remains trust
  /// storage exactly until withdrawal returns it through the same allocator.
  public mutating func enrollBootRoot(
    _ certificate: UnsafeRawBufferPointer, as signerClass: LoaderSignerClass
  ) -> ImageTrustPinnedEnrollment {
    guard inputOutsideAuthorityShells(certificate) else { return .invalid }
    return mutateTrust { trust, catalog, platform in
      trust.enrollPinnedRoot(
        root: certificate, as: signerClass, copyingWith: &platform, advancing: &catalog)
    }
  }

  /// Withdraw the exact enrolled root bytes. A change invalidates catalog
  /// judgements; an unknown root is exactly `.unchanged`. Lookup input
  /// overlapping any authority shell is refused because mutating that shell
  /// would invalidate the very evidence being compared. If the root was a
  /// boot-transport copy, its pinned allocation returns through the same
  /// platform allocator inside the trust/catalog edge.
  public mutating func withdrawRoot(
    _ certificate: UnsafeRawBufferPointer
  ) -> ImageTrustChange {
    guard inputOutsideAuthorityShells(certificate) else { return .refused }
    return mutateTrust { trust, catalog, platform in
      trust.withdraw(root: certificate, advancing: &catalog, memory: &platform)
    }
  }

  /// Change developer mode. This is privileged installation-state evidence
  /// supplied by the kernel composition; the loader never derives it from an
  /// image or process request.
  public mutating func setDeveloperMode(_ on: Bool) -> ImageTrustChange {
    mutateTrust { trust, catalog, _ in
      trust.setDeveloperMode(on, advancing: &catalog)
    }
  }

  /// Tell image trust the kernel's UTC time in seconds. Crossing a day
  /// boundary in either direction invalidates certificate-validity answers
  /// cached in the catalog.
  public mutating func setTime(_ seconds: Int64) -> ImageTrustChange {
    mutateTrust { trust, catalog, _ in
      trust.setTime(seconds, advancing: &catalog)
    }
  }

  // MARK: ImageLoadKernel

  /// The ELF machine this kernel admits, fixed independently of image input.
  public var machine: UInt16 { platform.machine }

  /// Take catalog exclusion and lend the kernel's pinned catalog for the
  /// short critical section ending at `unlockCatalog`.
  public mutating func lockCatalog() -> UnsafeMutablePointer<ImageCatalog> {
    platform.acquireCatalogLock()
    // The pointer is the pinned catalog owned by the kernel composition,
    // not state escaped from this movable handle.
    return catalogMemory
  }

  /// Release the catalog exclusion taken by `lockCatalog`.
  public mutating func unlockCatalog() {
    platform.releaseCatalogLock()
  }

  /// Judge a framework image against the kernel's one trust state. The
  /// catalog supplies the module name and immutable file; the name is not
  /// part of cryptographic admission, so trust judgement reads only the
  /// authenticated bytes. Shared exclusion keeps concurrent judgements out
  /// of trust mutation while allowing independent images to judge together.
  public mutating func judge(
    _ file: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer
  ) -> LoaderExecutionAdmission? {
    platform.acquireTrustSharedLock()
    let answer = trustMemory.pointee.judgeShared(file, finalization: finalization, memory: &platform)
    platform.releaseTrustSharedLock()
    return answer
  }

  /// Judge the executable of one process, including that process's fixed
  /// vector-scale evidence. As with frameworks, finalization evidence is the
  /// kernel installation's immutable value rather than process input.
  public mutating func judgeExecutable(
    _ file: UnsafeRawBufferPointer, processVScale: UInt8?
  ) -> LoaderExecutionAdmission? {
    platform.acquireTrustSharedLock()
    let answer = trustMemory.pointee.judgeExecutable(
      file, processVScale: processVScale, finalization: finalization, memory: &platform)
    platform.releaseTrustSharedLock()
    return answer
  }

  /// Let the process already judging a needed framework run; false means
  /// the loader reports resource exhaustion rather than waiting indefinitely.
  public mutating func awaitJudgement() -> Bool {
    platform.awaitJudgement()
  }

  /// Allocate zeroed, pinned kernel memory for one judgement or image-state
  /// block. Allocation policy and backing ownership remain the platform's.
  public mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? {
    platform.allocate(byteCount: byteCount)
  }

  /// Return memory previously allocated through this state.
  public mutating func free(_ memory: UnsafeMutableRawBufferPointer) {
    platform.free(memory)
  }

  /// A word of the kernel's CSPRNG, used for placement randomization.
  public mutating func randomWord() -> UInt64 {
    platform.randomWord()
  }

  /// Acquire a hold on the image instance for `code` under the running
  /// train recorded in trust. The train is immutable installation evidence,
  /// never input carried by the image being cached.
  public mutating func acquire(_ code: NativeExecutableSegment) -> ImageInstanceAcquire {
    platform.acquireImageCacheLock()
    let answer = cacheMemory.pointee.acquire(code, runningTrain: trustMemory.pointee.train)
    platform.releaseImageCacheLock()
    return answer
  }

  /// Release one image-instance hold under cache exclusion.
  public mutating func release(_ hold: ImageInstanceHold) -> ImageInstanceRelease {
    platform.acquireImageCacheLock()
    let answer = cacheMemory.pointee.release(hold)
    platform.releaseImageCacheLock()
    return answer
  }

  /// Supply the machine services that read image storage and revoke its
  /// translations for one image fault or population operation.
  public mutating func imageMachine(
    file: UnsafeRawBufferPointer, code: NativeExecutableSegment
  ) -> Machine {
    platform.imageMachine(file: file, code: code)
  }

  /// Size the binder scratch required for these signed records. Nil is an
  /// image refusal from the machine binder, not a kernel memory shortage.
  public func binderScratchByteCount(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory
  ) -> Int? {
    platform.binderScratchByteCount(image, file: file, directory: directory)
  }

  /// Construct the machine binder for one image in the process being loaded.
  public mutating func binder(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, framework: Bool,
    directory: LoaderDirectory, section: UnsafeRawBufferPointer,
    imports: UnsafeBufferPointer<UInt64>, tls: ImageTLSReservation,
    context: ImageInitializerContext, scratch: UnsafeMutableRawBufferPointer
  ) -> Binder? {
    platform.binder(
      image, file: file, framework: framework, directory: directory, section: section,
      imports: imports, tls: tls, context: context, scratch: scratch)
  }

  /// Initialize a late-loaded image's TLS block in every existing thread of
  /// the loading process through the kernel's thread and user-copy machinery.
  public mutating func initializeLateTLS(
    image: ProcessTLSImage, layout: StaticTLSLayout
  ) -> Bool {
    platform.initializeLateTLS(image: image, layout: layout)
  }
}
