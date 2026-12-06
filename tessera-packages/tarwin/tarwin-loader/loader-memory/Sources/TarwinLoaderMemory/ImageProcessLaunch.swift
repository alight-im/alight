import TarwinLoader
import TarwinLoaderLinking
import TarwinLoaderKernel
import TarwinMM
import TarwinSecurity
import TarwinSecurityKernel

// The loader's part of putting an image into a process, as a kernel's
// process creation and library loading call it (Tarwin.md section 7.2 steps
// 3 to 5, section 11.2 step 1 and section 25.4). `loadProcess` takes the
// loader's writes as a closure and the final protections as given; here the
// writes are the binding installers themselves (relocations, imports,
// runtime and dispatch slots, the feature table, thread-local offsets) and
// the protections are the plan computed from the image:
//
//   1. the final protections are planned from the admitted image;
//   2. `loadProcess` runs with the binder as the loader's writes, at the
//      base of the placement the image was reserved with;
//   3. the plan the binder made for itself must be the plan that was
//      mapped, or the load is undone;
//   4. for an executable, the process's entitlement record is stored from
//      what admission granted (`prepareProcess`), and the entry address is
//      one the plan makes executable.
//
// A refusal at any step leaves what `loadProcess` leaves: nothing of the
// instance in the process, and nothing of an instance no process holds.

/// The loader's writes for one image in one process: one of the binding
/// installers with everything it needs but the image's memory.
public protocol ImageProcessBinder {
  /// The ELF machine of the images it binds.
  var machine: UInt16 { get }
  /// Bind `image` in `memory`, which holds the image's writable file-backed
  /// bytes at their image offsets, for the reservation `placement`. Nil
  /// refuses the image and leaves `memory` as it was.
  mutating func bind(
    _ image: InspectedImage, file: UnsafeRawBufferPointer,
    memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
    protection: ImageProtectionPlanBuffers
  ) -> ImageLoadRegistration?

  /// Take the whole-image linkage proof the image's admission built. False
  /// when the proof is not for the exact records and machine this binder was
  /// made with. Binders that cannot prove their write set cannot bind a
  /// catalog image.
  mutating func validateLinkage(_ validated: LinkValidatedImage) -> Bool
}

extension ImageProcessBinder {
  public mutating func validateLinkage(_ validated: LinkValidatedImage) -> Bool { false }
}

private func sameLoaderTable(_ left: LoaderTable, _ right: LoaderTable) -> Bool {
  left.bytes == right.bytes && left.count == right.count
}

private func sameLoaderDirectory(_ left: LoaderDirectory, _ right: LoaderDirectory) -> Bool {
  sameLoaderTable(left[.relative], right[.relative])
    && sameLoaderTable(left[.authenticated], right[.authenticated])
    && sameLoaderTable(left[.imports], right[.imports])
    && sameLoaderTable(left[.runtime], right[.runtime])
    && sameLoaderTable(left[.dispatch], right[.dispatch])
    && sameLoaderTable(left[.tls], right[.tls])
    && sameLoaderTable(left[.gpu], right[.gpu])
    && sameLoaderTable(left[.features], right[.features])
    && sameLoaderTable(left[.dispatchFields], right[.dispatchFields])
}

private func linkageProofMatches(
  _ validated: LinkValidatedImage, directory: LoaderDirectory,
  section: UnsafeRawBufferPointer, machine: UInt16
) -> Bool {
  validated.machine == machine && validated.section.baseAddress == section.baseAddress
    && validated.section.count == section.count
    && sameLoaderDirectory(validated.directory, directory)
}

private func sameImageNotes(_ left: ImageNotes, _ right: ImageNotes) -> Bool {
  left.buildID == right.buildID && left.signature == right.signature
    && left.entitlements == right.entitlements && left.train == right.train
    && left.target == right.target && left.finalizer == right.finalizer
    && left.profile == right.profile
}

private func linkageProofIsForImage(
  _ validated: LinkValidatedImage, image: InspectedImage, file: UnsafeRawBufferPointer
) -> Bool {
  validated.file.baseAddress == file.baseAddress && validated.file.count == file.count
    && validated.image.entry == image.entry
    && validated.image.programHeaders == image.programHeaders
    && validated.image.loaderRecords == image.loaderRecords
    && sameImageNotes(validated.image.notes, image.notes)
}

private func linkageProofIsForPlacement(
  _ validated: LinkValidatedImage, placement: ImagePlacementReservation
) -> Bool {
  validated.reservationBytes == placement.range.count
}

/// `bindPlainImageInPlace` (x64, RV64) with its inputs. `section` is the
/// image's `.tirload` bytes and `directory` what `inspectLoaderRecords` made
/// of them; the scratch buffers are the binder's alone for the call.
public struct PlainImageBinder<Provider: CPUFeatureByteProvider>: ImageProcessBinder {
  public let machine: UInt16
  public var directory: LoaderDirectory
  public var section: UnsafeRawBufferPointer
  public var imageRole: ImageLoadRole
  public var importAddresses: UnsafeBufferPointer<UInt64>
  public var runtimeBindings: UnsafeBufferPointer<ResolvedRuntimeBinding>
  public var trustedFeatures: UnsafeRawBufferPointer
  public var tls: ImageTLSReservation
  public var initializerContext: ImageInitializerContext
  public var dispatchScratch: UnsafeMutableRawBufferPointer
  public var featureScratch: UnsafeMutableRawBufferPointer
  public var exceptionScratch: UnsafeMutableRawBufferPointer
  public var rollback: UnsafeMutableRawBufferPointer
  public var provider: Provider
  public private(set) var validatedLink: LinkValidatedImage?

  public init(
    machine: UInt16, directory: LoaderDirectory, section: UnsafeRawBufferPointer,
    imageRole: ImageLoadRole, importAddresses: UnsafeBufferPointer<UInt64>,
    runtimeBindings: UnsafeBufferPointer<ResolvedRuntimeBinding>,
    trustedFeatures: UnsafeRawBufferPointer, tls: ImageTLSReservation,
    initializerContext: ImageInitializerContext,
    dispatchScratch: UnsafeMutableRawBufferPointer,
    featureScratch: UnsafeMutableRawBufferPointer,
    exceptionScratch: UnsafeMutableRawBufferPointer, rollback: UnsafeMutableRawBufferPointer,
    provider: Provider
  ) {
    self.machine = machine
    self.directory = directory
    self.section = section
    self.imageRole = imageRole
    self.importAddresses = importAddresses
    self.runtimeBindings = runtimeBindings
    self.trustedFeatures = trustedFeatures
    self.tls = tls
    self.initializerContext = initializerContext
    self.dispatchScratch = dispatchScratch
    self.featureScratch = featureScratch
    self.exceptionScratch = exceptionScratch
    self.rollback = rollback
    self.provider = provider
    validatedLink = nil
  }

  public mutating func validateLinkage(_ validated: LinkValidatedImage) -> Bool {
    guard linkageProofMatches(
      validated, directory: directory, section: section, machine: machine)
    else { return false }
    validatedLink = validated
    return true
  }

  public mutating func bind(
    _ image: InspectedImage, file: UnsafeRawBufferPointer,
    memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
    protection: ImageProtectionPlanBuffers
  ) -> ImageLoadRegistration? {
    if let validated = validatedLink {
      guard linkageProofIsForImage(validated, image: image, file: file),
        linkageProofIsForPlacement(validated, placement: placement)
      else { return nil }
      return bindPlainLinkedImageInPlace(
        validated,
        memory: memory, placement: placement, imageRole: imageRole,
        importAddresses: importAddresses, runtimeBindings: runtimeBindings,
        trustedFeatures: trustedFeatures, tls: tls, initializerContext: initializerContext,
        dispatchScratch: dispatchScratch, featureScratch: featureScratch,
        exceptionScratch: exceptionScratch, rollback: rollback, protection: protection,
        provider: &provider)
    }
    return bindPlainImageInPlace(
      image, directory: directory, file: file, section: section, memory: memory,
      placement: placement, machine: machine, imageRole: imageRole,
      importAddresses: importAddresses, runtimeBindings: runtimeBindings,
      trustedFeatures: trustedFeatures, tls: tls, initializerContext: initializerContext,
      dispatchScratch: dispatchScratch, featureScratch: featureScratch,
      exceptionScratch: exceptionScratch, rollback: rollback, protection: protection,
      provider: &provider)
  }
}

/// `bindArmImageInPlace` (AArch64) with its inputs; `signer` signs stored
/// code pointers with the process's keys.
public struct ArmImageBinder<Signer: StoragePointerSigner, Provider: CPUFeatureByteProvider>:
  ImageProcessBinder
{
  public var machine: UInt16 { ElfMachine.aarch64 }
  public var directory: LoaderDirectory
  public var section: UnsafeRawBufferPointer
  public var imageRole: ImageLoadRole
  public var importAddresses: UnsafeBufferPointer<UInt64>
  public var runtimeBindings: UnsafeBufferPointer<ResolvedArmRuntimeBinding>
  public var trustedFeatures: UnsafeRawBufferPointer
  public var tls: ImageTLSReservation
  public var initializerContext: ImageInitializerContext
  public var scratch: UnsafeMutableRawBufferPointer
  public var exceptionScratch: UnsafeMutableRawBufferPointer
  public var rollback: UnsafeMutableRawBufferPointer
  public var signer: Signer
  public var provider: Provider
  public private(set) var validatedLink: LinkValidatedImage?

  public init(
    directory: LoaderDirectory, section: UnsafeRawBufferPointer, imageRole: ImageLoadRole,
    importAddresses: UnsafeBufferPointer<UInt64>,
    runtimeBindings: UnsafeBufferPointer<ResolvedArmRuntimeBinding>,
    trustedFeatures: UnsafeRawBufferPointer, tls: ImageTLSReservation,
    initializerContext: ImageInitializerContext, scratch: UnsafeMutableRawBufferPointer,
    exceptionScratch: UnsafeMutableRawBufferPointer, rollback: UnsafeMutableRawBufferPointer,
    signer: Signer, provider: Provider
  ) {
    self.directory = directory
    self.section = section
    self.imageRole = imageRole
    self.importAddresses = importAddresses
    self.runtimeBindings = runtimeBindings
    self.trustedFeatures = trustedFeatures
    self.tls = tls
    self.initializerContext = initializerContext
    self.scratch = scratch
    self.exceptionScratch = exceptionScratch
    self.rollback = rollback
    self.signer = signer
    self.provider = provider
    validatedLink = nil
  }

  public mutating func validateLinkage(_ validated: LinkValidatedImage) -> Bool {
    guard linkageProofMatches(
      validated, directory: directory, section: section, machine: machine)
    else { return false }
    validatedLink = validated
    return true
  }

  public mutating func bind(
    _ image: InspectedImage, file: UnsafeRawBufferPointer,
    memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
    protection: ImageProtectionPlanBuffers
  ) -> ImageLoadRegistration? {
    if let validated = validatedLink {
      guard linkageProofIsForImage(validated, image: image, file: file),
        linkageProofIsForPlacement(validated, placement: placement)
      else { return nil }
      return unsafe bindArmLinkedImageInPlace(
        validated,
        memory: memory, placement: placement, imageRole: imageRole,
        importAddresses: importAddresses, runtimeBindings: runtimeBindings,
        trustedFeatures: trustedFeatures, tls: tls, initializerContext: initializerContext,
        scratch: scratch, exceptionScratch: exceptionScratch, rollback: rollback,
        protection: protection, signer: &signer, provider: &provider)
    }
    return bindArmImageInPlace(
      image, directory: directory, file: file, section: section, memory: memory,
      placement: placement, imageRole: imageRole, importAddresses: importAddresses,
      runtimeBindings: runtimeBindings, trustedFeatures: trustedFeatures, tls: tls,
      initializerContext: initializerContext, scratch: scratch,
      exceptionScratch: exceptionScratch, rollback: rollback, protection: protection,
      signer: &signer, provider: &provider)
  }
}

/// An image bound into a process: its hold on the instance and what the
/// process owner registers for it (exception tables, initializers, GPU
/// entries, and for LibTessera the system-call range of section 10.1).
public struct ImageBoundProcess {
  public let instance: ImageProcessInstance
  public let registration: ImageLoadRegistration
}

public enum ImageBoundLoad {
  /// The process has the instance bound and sealed, with `plan` holding the
  /// protections that were mapped. No code page is mapped yet.
  case loaded(ImageBoundProcess)
  /// No protection plan could be made of the image for this reservation, or
  /// a buffer is not one element a page.
  case planRefused
  /// The placement is not the target's base or not the reservation's size.
  case placementRefused
  /// The binder refused the image (section 7.2 step 3: a record, import,
  /// runtime binding, feature or exception table it does not accept).
  case bindingRefused
  /// The binder planned other protections than the ones mapped.
  case planMismatch
  case loadFailed(ImageProcessLoad)
}

/// A process about to run an executable: its bound image, its entitlement
/// record and where its main thread starts.
public struct ImageProcessLaunched {
  public let process: ImageBoundProcess
  public let prepared: PreparedProcessImage
  /// The entry address in the process (section 11.2 step 1).
  public let entry: UInt64
}

public enum ImageProcessLaunch {
  case launched(ImageProcessLaunched)
  /// The loader refused the executable (section 7.2 steps 1 and 2).
  case imageRefused(LoaderAdmissionRefusal)
  /// The entry is not in a page the image makes executable.
  case noEntry
  case loadFailed(ImageBoundLoad)
  /// The entitlement record could not be stored; the load was undone.
  case notPrepared(ProcessImagePreparation)
}

extension KernelProtectedData {
  /// Load and bind the instance `storage` holds into the process `target`,
  /// reserved as `placement`. `plan` receives the final protections, one
  /// `ImagePageProtection` byte a page, and is what `unloadProcess` takes
  /// later; `protection` is the binder's plan storage, separate from `plan`
  /// and each other. The other arguments are `loadProcess`'s.
  public func loadBoundProcess<Machine: ImageDataMachine, Binder: ImageProcessBinder>(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, code: NativeExecutableSegment,
    train: UInt32, plan: UnsafeMutableBufferPointer<UInt8>,
    protection: ImageProtectionPlanBuffers, objects: UnsafePointer<MemoryObjectSpace>,
    storage: ImageInstanceStorage, target: ImageProcessTarget,
    placement: ImagePlacementReservation, staging: UnsafeMutableRawBufferPointer,
    frame: UnsafeMutableBufferPointer<UInt8>, machine: inout Machine, binder: inout Binder
  ) -> ImageBoundLoad {
    guard placement.range.lowerBound == target.base,
      placement.range.upperBound - placement.range.lowerBound == UInt64(staging.count)
    else { return .placementRefused }
    guard plan.count == protection.output.count,
      planImageLoadProtections(
        image, file: file, machine: binder.machine, reservationBytes: staging.count,
        sharingPlan: protection.sharingPlan, relroPlan: protection.relroPlan,
        coverage: protection.coverage, output: plan)
    else { return .planRefused }

    var registration: ImageLoadRegistration? = nil
    var bound = false
    let load = loadProcess(
      image, file: file, code: code, train: train, protections: UnsafeBufferPointer(plan),
      objects: objects, storage: storage, target: target, staging: staging, frame: frame,
      machine: &machine
    ) { memory, base in
      guard base == placement.range.lowerBound,
        let made = binder.bind(
          image, file: file, memory: memory, placement: placement, protection: protection)
      else { return false }
      registration = made
      bound = true
      return true
    }
    guard case .loaded(let instance) = load else {
      if case .writesFailed(.loaderRefused) = load, !bound { return .bindingRefused }
      return .loadFailed(load)
    }
    // The binder derived its registration under its own plan. What was
    // mapped and sealed is `plan`; the two are one function of the image,
    // so a difference is a binder for another image or reservation.
    var same = true
    for page in 0..<plan.count where plan[page] != protection.output[page] { same = false }
    guard same, let registration else {
      _ = unloadProcess(
        instance, code: code, protections: UnsafeBufferPointer(plan), objects: objects,
        storage: storage, target: target, frame: frame, machine: &machine)
      return .planMismatch
    }
    return .loaded(ImageBoundProcess(instance: instance, registration: registration))
  }

  /// Load the executable `admission` judged into the new process `owner`
  /// and record what it was granted (section 11.2 step 1). The image loaded
  /// is the admitted one: there is no other image argument. The result's
  /// entitlement word is `ProcessImage.executableEntitlements`, and its
  /// entry, with the registration, is what the main thread's launch is made
  /// of. `endLaunchedProcess` undoes it, at `discardProcess` or the
  /// process's end.
  public func launchExecutable<Machine: ImageDataMachine, Binder: ImageProcessBinder>(
    owner: UInt64, admission: LoaderExecutionAdmission, jobCeiling: UInt64,
    file: UnsafeRawBufferPointer, code: NativeExecutableSegment, train: UInt32,
    plan: UnsafeMutableBufferPointer<UInt8>, protection: ImageProtectionPlanBuffers,
    objects: UnsafePointer<MemoryObjectSpace>, storage: ImageInstanceStorage,
    target: ImageProcessTarget, placement: ImagePlacementReservation,
    staging: UnsafeMutableRawBufferPointer, frame: UnsafeMutableBufferPointer<UInt8>,
    machine: inout Machine, binder: inout Binder
  ) -> ImageProcessLaunch {
    let image: InspectedImage
    switch admission {
    case .refused(let refusal): return .imageRefused(refusal)
    case .admitted(let admitted, _): image = admitted
    }
    // The startup ABI entry is part of the signed image contract, not a
    // page that can become valid by being mapped executable. Prove the
    // fixed-tag local landing pad against the immutable authenticated file
    // before the first mapping, cache attachment or entitlement write.
    guard validUserProcessEntry(image: image, file: file, machine: binder.machine)
    else { return .noEntry }
    let loaded = loadBoundProcess(
      image, file: file, code: code, train: train, plan: plan, protection: protection,
      objects: objects, storage: storage, target: target, placement: placement,
      staging: staging, frame: frame, machine: &machine, binder: &binder)
    guard case .loaded(let process) = loaded else { return .loadFailed(loaded) }
    func undo(_ machine: inout Machine) {
      _ = unloadProcess(
        process.instance, code: code, protections: UnsafeBufferPointer(plan), objects: objects,
        storage: storage, target: target, frame: frame, machine: &machine)
    }

    // The main thread starts only in a page the image's own plan executes.
    let pageSize = UInt64(objects.pointee.pageSize)
    let entryPage = image.entry / pageSize
    guard entryPage < UInt64(plan.count),
      ImagePageProtection(rawValue: plan[Int(entryPage)]).contains(.present),
      ImagePageProtection(rawValue: plan[Int(entryPage)]).contains(.read),
      ImagePageProtection(rawValue: plan[Int(entryPage)]).contains(.execute)
    else {
      undo(&machine)
      return .noEntry
    }
    let prepared = prepareProcess(
      owner: owner, admission: admission, jobCeiling: jobCeiling, executable: code,
      image: process.instance.image)
    guard case .ready(let record) = prepared else {
      undo(&machine)
      return .notPrepared(prepared)
    }
    return .launched(
      ImageProcessLaunched(
        process: process, prepared: record, entry: placement.range.lowerBound + image.entry))
  }

  /// The launched process ends, or was never made: its entitlement record
  /// goes, then its hold on the executable's instance. True when the
  /// instance is unloaded.
  public func endLaunchedProcess<Machine: ImageDataMachine>(
    _ launched: ImageProcessLaunched, code: NativeExecutableSegment,
    plan: UnsafeBufferPointer<UInt8>, objects: UnsafePointer<MemoryObjectSpace>,
    storage: ImageInstanceStorage, target: ImageProcessTarget,
    frame: UnsafeMutableBufferPointer<UInt8>, machine: inout Machine
  ) -> Bool {
    _ = discardProcess(launched.prepared)
    return unloadProcess(
      launched.process.instance, code: code, protections: plan, objects: objects,
      storage: storage, target: target, frame: frame, machine: &machine)
  }
}
