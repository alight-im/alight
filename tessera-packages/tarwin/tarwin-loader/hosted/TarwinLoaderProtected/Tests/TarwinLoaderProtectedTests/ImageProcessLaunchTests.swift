import Foundation
import TarwinArchHostedMachine
@testable import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderMemory
import TarwinLoaderProtected
import TarwinMM
import TarwinSecurity
import TarwinSecurityHosted
import TarwinSecurityKernel
import XCTest

/// Signs as the process's key would: a value no unsigned address has.
struct LaunchSigner: StoragePointerSigner {
  static let mark: UInt64 = 0x00a5_0000_0000_0000
  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? { target | Self.mark }
}

struct LaunchFeatures: CPUFeatureByteProvider {
  var known = true
  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? { known ? 0x5a : nil }
}

/// An instance of the image with loader records, and what a kernel holds
/// to bind it into processes.
final class ImageLaunchWorld {
  let load: ImageLoadWorld
  let pages = ImageDataWorld.pages
  let plan: UnsafeMutableBufferPointer<UInt8>
  private let sharing: UnsafeMutableBufferPointer<UInt8>
  private let relro: UnsafeMutableBufferPointer<UInt8>
  private let coverage: UnsafeMutableBufferPointer<UInt16>
  private let output: UnsafeMutableBufferPointer<UInt8>
  var features = LaunchFeatures()
  /// The machine whose thread-local layout the image is bound for.
  var tlsMachine = ElfMachine.aarch64
  /// The process layout the last binder was made for, with the image's
  /// block reserved, and that reservation.
  private(set) var tlsLayout: StaticTLSLayout?
  private(set) var tlsReservation: ImageTLSReservation?

  init(
    processes: Int = 4, objectSlots: Int = 8, frames: Int = 24, tls: Bool = false,
    pagesPerObject: Int = 4
  ) throws {
    load = try ImageLoadWorld(
      processes: processes, objectSlots: objectSlots, frames: frames, records: true, tls: tls,
      pagesPerObject: pagesPerObject)
    plan = .allocate(capacity: pages)
    sharing = .allocate(capacity: pages)
    relro = .allocate(capacity: pages)
    coverage = .allocate(capacity: pages)
    output = .allocate(capacity: pages)
    plan.initialize(repeating: 0)
    sharing.initialize(repeating: 0)
    relro.initialize(repeating: 0)
    coverage.initialize(repeating: 0)
    output.initialize(repeating: 0)
  }

  deinit {
    plan.deallocate()
    sharing.deallocate()
    relro.deallocate()
    coverage.deallocate()
    output.deallocate()
  }

  var code: CodeImageFixture { load.data.code }
  var protection: ImageProtectionPlanBuffers {
    ImageProtectionPlanBuffers(
      sharingPlan: sharing, relroPlan: relro, coverage: coverage, output: output)
  }

  /// The reservation process creation draws for the image: `word` is the
  /// random draw, so two words are two processes' own addresses.
  func placement(_ word: UInt64) throws -> ImagePlacementReservation {
    let occupied: [Range<UInt64>] = []
    return try occupied.withUnsafeBufferPointer {
      let space = try XCTUnwrap(
        ImagePlacementSpace(
          machine: ElfMachine.aarch64, span: UInt64(pages * ImageMemoryWorld.page),
          alignment: UInt64(ImageMemoryWorld.page), occupied: $0))
      return try XCTUnwrap(space.reservation(randomWord: space.positions + word))
    }
  }

  /// Runs `body` with the binder of the image for one process.
  func withBinder<R>(
    _ body: (inout ArmImageBinder<LaunchSigner, LaunchFeatures>, UnsafeRawBufferPointer) throws -> R
  ) throws -> R {
    let section = code.loaderRecords
    let imports: [UInt64] = []
    let runtime: [ResolvedArmRuntimeBinding] = []
    let trusted: [UInt8] = [0, 0]
    var rollback = [UInt8](repeating: 0, count: 0x400)
    return try code.file.withUnsafeBytes { file in
      try section.withUnsafeBytes { sectionBytes in
        let directory = try XCTUnwrap(
          inspectLoaderRecords(sectionBytes, addressLimit: UInt64(pages * ImageMemoryWorld.page)))
        var scratch = [UInt8](
          repeating: 0, count: try XCTUnwrap(armImageBindingScratchByteCount(directory)))
        var exception = [UInt8](
          repeating: 0,
          count: max(1, try XCTUnwrap(imageExceptionFrameScratchByteCount(code.inspected, file: file))))
        var layout = try XCTUnwrap(
          StaticTLSLayout(machine: tlsMachine, threadPointerAlignment: 64))
        let tls = try XCTUnwrap(reserveInitialImageTLS(code.inspected, file: file, layout: &layout))
        tlsLayout = layout
        tlsReservation = tls
        return try imports.withUnsafeBufferPointer { importAddresses in
          try runtime.withUnsafeBufferPointer { runtimeBindings in
            try trusted.withUnsafeBytes { trustedFeatures in
              try scratch.withUnsafeMutableBytes { scratchBytes in
                try exception.withUnsafeMutableBytes { exceptionBytes in
                  try rollback.withUnsafeMutableBytes { rollbackBytes in
                    var binder = ArmImageBinder(
                      directory: directory, section: sectionBytes, imageRole: .ordinary,
                      importAddresses: importAddresses, runtimeBindings: runtimeBindings,
                      trustedFeatures: trustedFeatures, tls: tls,
                      initializerContext: .processMainThread, scratch: scratchBytes,
                      exceptionScratch: exceptionBytes, rollback: rollbackBytes,
                      signer: LaunchSigner(), provider: features)
                    return try body(&binder, file)
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  func admission(_ entitlements: [KernelEntitlement] = [.hypervisor]) -> LoaderExecutionAdmission {
    .admitted(
      code.inspected,
      KernelEntitlements(mask: entitlements.reduce(0) { $0 | 1 << UInt64($1.rawValue) }))
  }

  /// The fixture's admitted image with only its entry changed. `inspectELF`
  /// itself refuses such an image; this constructs the inconsistent value
  /// directly so the launch's last entry check and rollback are exercised
  /// rather than mistaken for dead code.
  func admissionWithEntry(
    _ entry: UInt64, entitlements: [KernelEntitlement] = [.hypervisor]
  ) throws -> (file: [UInt8], admission: LoaderExecutionAdmission) {
    let inspected = InspectedImage(
      entry: entry, notes: code.inspected.notes,
      programHeaders: code.inspected.programHeaders,
      loaderRecords: code.inspected.loaderRecords)
    return (
      code.file,
      .admitted(
        inspected,
        KernelEntitlements(mask: entitlements.reduce(0) { $0 | 1 << UInt64($1.rawValue) }))
    )
  }

  func bind(
    _ target: ImageProcessTarget, in protected: HostedProtectedData,
    placement: ImagePlacementReservation
  ) throws -> ImageBoundLoad {
    var machine = load.data.machine
    return try withBinder { binder, file in
      protected.kernel.loadBoundProcess(
        code.inspected, file: file, code: code.segment, train: 26, plan: plan,
        protection: protection, objects: load.data.objects, storage: load.storage,
        target: target, placement: placement, staging: load.data.staging,
        frame: load.data.world.frame, machine: &machine, binder: &binder)
    }
  }

  func launch(
    owner: UInt64, _ target: ImageProcessTarget, in protected: HostedProtectedData,
    placement: ImagePlacementReservation,
    admission: LoaderExecutionAdmission? = nil, jobCeiling: UInt64 = ~0
  ) throws -> ImageProcessLaunch {
    var machine = load.data.machine
    return try withBinder { binder, file in
      protected.kernel.launchExecutable(
        owner: owner, admission: admission ?? self.admission(), jobCeiling: jobCeiling,
        file: file, code: code.segment, train: 26, plan: plan, protection: protection,
        objects: load.data.objects, storage: load.storage, target: target,
        placement: placement, staging: load.data.staging, frame: load.data.world.frame,
        machine: &machine, binder: &binder)
    }
  }

  func end(
    _ launched: ImageProcessLaunched, _ target: ImageProcessTarget,
    in protected: HostedProtectedData
  ) -> Bool {
    var machine = load.data.machine
    return protected.kernel.endLaunchedProcess(
      launched, code: code.segment, plan: UnsafeBufferPointer(plan),
      objects: load.data.objects, storage: load.storage, target: target,
      frame: load.data.world.frame, machine: &machine)
  }
}

func launched(_ launch: ImageProcessLaunch) throws -> ImageProcessLaunched {
  guard case .launched(let made) = launch else {
    XCTFail("\(launch)")
    throw CancellationError()
  }
  return made
}

/// A binder that succeeds and then leaves a protection plan different from
/// the one the load mapped. It stands for a binder made for another image or
/// reservation: the load must undo everything rather than execute under the
/// wrong permissions.
struct PlanChangingBinder<Binder: ImageProcessBinder>: ImageProcessBinder {
  var inner: Binder
  var machine: UInt16 { inner.machine }

  mutating func bind(
    _ image: InspectedImage, file: UnsafeRawBufferPointer,
    memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
    protection: ImageProtectionPlanBuffers
  ) -> ImageLoadRegistration? {
    guard let registration = inner.bind(
      image, file: file, memory: memory, placement: placement, protection: protection)
    else { return nil }
    protection.output.initialize(repeating: 0)
    return registration
  }
}

/// Sections 7.2 steps 3 to 5, 11.2 step 1 and 25.4 as one call: the binding
/// installers are the loader's writes of a load, an executable's process
/// holds what its image was admitted with, and a launch that stops leaves
/// nothing.
final class ImageProcessLaunchTests: XCTestCase {
  private let page = UInt64(ImageMemoryWorld.page)
  private let relative = UInt64(CodeImageFixture.relativeSlotRVA)
  private let authenticated = UInt64(CodeImageFixture.authenticatedSlotRVA)
  private let feature = UInt64(CodeImageFixture.featureByteRVA)

  private func bit(_ entitlement: KernelEntitlement) -> UInt64 { 1 << UInt64(entitlement.rawValue) }

  func testALaunchedProcessHasItsImageBoundSealedAndItsEntitlementsRecorded() throws {
    let world = try ImageLaunchWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let placement = try world.placement(1 << 20)
      let base = placement.range.lowerBound
      let space = try world.load.data.world.process(base: base, pages: 4)
      let target = world.load.target(space, base: base)
      let made = try launched(
        world.launch(
          owner: 7, target, in: protected, placement: placement,
          admission: world.admission([.hypervisor, .networkClient]),
          jobCeiling: ~bit(.networkClient)))

      // The installers' writes are in the process's data.
      XCTAssertEqual(
        try world.load.word(space, base + relative), base + CodeImageFixture.relativeTargetRVA)
      XCTAssertEqual(
        try world.load.word(space, base + authenticated),
        (base + CodeImageFixture.authenticatedTargetRVA) | LaunchSigner.mark)
      XCTAssertEqual(try world.load.data.bytes(space, at: base + feature, count: 1), [0x5a])
      // The plan made of the image is what the process's pages got.
      XCTAssertEqual(Array(world.plan), world.load.data.plan)
      XCTAssertNil(space.pointee.lookup(base + 2 * page, write: true, execute: false))
      XCTAssertNotNil(space.pointee.lookup(base + 3 * page, write: true, execute: false))
      XCTAssertTrue(world.load.data.staging.allSatisfy { $0 == 0 })

      // The main thread starts at the image's entry, in its code.
      XCTAssertEqual(made.entry, base + world.code.inspected.entry)
      XCTAssertEqual(protected.record(of: made.process.instance.image)?.state, .executable)
      XCTAssertEqual(try world.load.populate(made.process.instance, in: protected), .mapped)
      XCTAssertNotNil(space.pointee.lookup(made.entry, write: false, execute: true))
      XCTAssertNil(made.process.registration.systemCallRange)
      XCTAssertEqual(made.process.registration.initializers.count, 0)

      // The process holds what its executable was admitted with, in its job.
      XCTAssertEqual(
        made.prepared.entitlements.executableEntitlements, bit(.hypervisor) | bit(.networkClient))
      XCTAssertTrue(protected.kernel.granted(.hypervisor, to: made.prepared.entitlements))
      XCTAssertFalse(protected.kernel.granted(.networkClient, to: made.prepared.entitlements))
      XCTAssertEqual(protected.liveProcessCount, 1)
    }
  }

  func testEndingTheProcessTakesItsEntitlementsAndTheInstanceAway() throws {
    let world = try ImageLaunchWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let free = world.load.data.objects.pointee.freeOrdinaryPages()
      let placement = try world.placement(1 << 20)
      let base = placement.range.lowerBound
      let space = try world.load.data.world.process(base: base, pages: 4)
      let target = world.load.target(space, base: base)
      let made = try launched(world.launch(owner: 7, target, in: protected, placement: placement))
      XCTAssertEqual(try world.load.populate(made.process.instance, in: protected), .mapped)

      XCTAssertTrue(world.end(made, target, in: protected))
      XCTAssertEqual(protected.liveProcessCount, 0)
      XCTAssertEqual(protected.liveImageCount, 0)
      XCTAssertFalse(protected.kernel.granted(.hypervisor, to: made.prepared.entitlements))
      XCTAssertTrue(world.load.storage.isUnloaded)
      XCTAssertNil(space.pointee.queryMapping(base + page))
      XCTAssertNil(space.pointee.queryMapping(base + 3 * page))
      XCTAssertEqual(world.load.data.objects.pointee.freeOrdinaryPages(), free)

      // The same process slot and instance storage take the next launch.
      let again = try launched(world.launch(owner: 8, target, in: protected, placement: placement))
      XCTAssertTrue(protected.kernel.granted(.hypervisor, to: again.prepared.entitlements))
    }
  }

  func testARefusedExecutableOrBindingLeavesNothing() throws {
    let world = try ImageLaunchWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let free = world.load.data.objects.pointee.freeOrdinaryPages()
      let placement = try world.placement(1 << 20)
      let base = placement.range.lowerBound
      let space = try world.load.data.world.process(base: base, pages: 4)
      let target = world.load.target(space, base: base)

      guard
        case .imageRefused(.signatureInvalid) = try world.launch(
          owner: 7, target, in: protected, placement: placement, admission: .refused(.signatureInvalid))
      else { return XCTFail("a refused image was loaded") }
      XCTAssertTrue(world.load.storage.isUnloaded)

      // The installers refuse the image: a feature the machine cannot state.
      world.features.known = false
      guard case .loadFailed(.bindingRefused) = try world.launch(owner: 7, target, in: protected, placement: placement)
      else { return XCTFail("an unbound image was launched") }
      world.features.known = true

      // A placement that is another address than the process's reservation.
      guard
        case .placementRefused = try world.bind(
          target, in: protected, placement: world.placement(1 << 21))
      else { return XCTFail("bound for another address") }

      XCTAssertTrue(world.load.storage.isUnloaded)
      XCTAssertEqual(protected.liveProcessCount, 0)
      XCTAssertEqual(protected.liveImageCount, 0)
      XCTAssertNil(space.pointee.queryMapping(base + 3 * page))
      XCTAssertEqual(world.load.data.objects.pointee.freeOrdinaryPages(), free)
      XCTAssertTrue(world.load.data.staging.allSatisfy { $0 == 0 })
      // And the process can still be launched.
      _ = try launched(world.launch(owner: 7, target, in: protected, placement: placement))
    }
  }

  func testALaunchWithoutAnEntitlementRecordIsUndoneAndOtherProcessesKeepTheInstance() throws {
    let world = try ImageLaunchWorld()
    let protected = try protectedData()  // one process record
    try protected.machine.run(cpu: 0) {
      let placement = try world.placement(1 << 20)
      let base = placement.range.lowerBound
      let first = try world.load.data.world.process(base: base, pages: 4)
      let a = world.load.target(first, base: base)
      let one = try launched(world.launch(owner: 7, a, in: protected, placement: placement))
      XCTAssertEqual(try world.load.populate(one.process.instance, in: protected), .mapped)

      let other = try world.placement(1 << 21)
      let otherBase = other.range.lowerBound
      let second = try world.load.data.world.process(base: otherBase, pages: 4)
      let b = world.load.target(second, base: otherBase)
      guard case .notPrepared = try world.launch(owner: 8, b, in: protected, placement: other) else {
        return XCTFail("launched without a record")
      }
      XCTAssertNil(second.pointee.queryMapping(otherBase + 3 * page))
      XCTAssertEqual(world.load.data.state.pointee.processes, 1)
      XCTAssertEqual(protected.liveProcessCount, 1)

      // The first process is as it was.
      XCTAssertNotNil(first.pointee.lookup(one.entry, write: false, execute: true))
      XCTAssertEqual(
        try world.load.word(first, base + relative), base + CodeImageFixture.relativeTargetRVA)
      XCTAssertTrue(protected.kernel.granted(.hypervisor, to: one.prepared.entitlements))
    }
  }

  func testAProtectionPlanMismatchUndoesTheWholeLoad() throws {
    let world = try ImageLaunchWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let free = world.load.data.objects.pointee.freeOrdinaryPages()
      let placement = try world.placement(1 << 20)
      let base = placement.range.lowerBound
      let space = try world.load.data.world.process(base: base, pages: 4)
      let target = world.load.target(space, base: base)
      var machine = world.load.data.machine
      let result = try world.withBinder { binder, file in
        var changing = PlanChangingBinder(inner: binder)
        return protected.kernel.loadBoundProcess(
          world.code.inspected, file: file, code: world.code.segment, train: 26,
          plan: world.plan, protection: world.protection, objects: world.load.data.objects,
          storage: world.load.storage, target: target, placement: placement,
          staging: world.load.data.staging, frame: world.load.data.world.frame,
          machine: &machine, binder: &changing)
      }

      guard case .planMismatch = result else { return XCTFail("a mismatched plan was kept: \(result)") }
      XCTAssertTrue(world.load.storage.isUnloaded)
      XCTAssertEqual(protected.liveProcessCount, 0)
      XCTAssertEqual(protected.liveImageCount, 0)
      XCTAssertNil(space.pointee.queryMapping(base + 3 * page))
      XCTAssertEqual(world.load.data.objects.pointee.freeOrdinaryPages(), free)
      XCTAssertTrue(world.load.data.staging.allSatisfy { $0 == 0 })

      // The failed load is not sticky: the same storage and process slot take
      // the correctly bound image afterwards.
      _ = try launched(world.launch(owner: 7, target, in: protected, placement: placement))
    }
  }

  /// Section 11.2 step 1 with the startup ABI: the entry is not merely an
  /// executable address. It is the signed fixed-tag local landing pad the
  /// process-start ABI names, proved before the loader writes anything.
  func testACorruptStartupLandingPadIsNoEntryAndNothingIsLoaded() throws {
    let world = try ImageLaunchWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let free = world.load.data.objects.pointee.freeOrdinaryPages()
      let placement = try world.placement(1 << 20)
      let base = placement.range.lowerBound
      let space = try world.load.data.world.process(base: base, pages: 4)
      let target = world.load.target(space, base: base)
      var file = world.code.file
      file[0x400c] ^= 1  // the startup type tag immediately before 0x4010
      var machine = world.load.data.machine
      let result = try file.withUnsafeBytes { bytes in
        try world.withBinder { binder, _ in
          protected.kernel.launchExecutable(
            owner: 7, admission: world.admission(), jobCeiling: ~0,
            file: bytes, code: world.code.segment, train: 26, plan: world.plan,
            protection: world.protection, objects: world.load.data.objects,
            storage: world.load.storage, target: target, placement: placement,
            staging: world.load.data.staging, frame: world.load.data.world.frame,
            machine: &machine, binder: &binder)
        }
      }

      guard case .noEntry = result else { return XCTFail("corrupt startup entry loaded: \(result)") }
      XCTAssertTrue(world.load.storage.isUnloaded)
      XCTAssertEqual(protected.liveProcessCount, 0)
      XCTAssertEqual(protected.liveImageCount, 0)
      XCTAssertNil(space.pointee.queryMapping(base + 3 * page))
      XCTAssertEqual(world.load.data.objects.pointee.freeOrdinaryPages(), free)
      XCTAssertTrue(world.load.data.staging.allSatisfy { $0 == 0 })
    }
  }

  /// Section 11.2 step 1: a process never starts at an address the image
  /// did not make executable. A nonexecutable address is also outside the
  /// signed startup-entry contract, so it is refused before the load begins.
  func testAnEntryOutsideExecutablePagesUndoesTheWholeLaunch() throws {
    let world = try ImageLaunchWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let free = world.load.data.objects.pointee.freeOrdinaryPages()
      let placement = try world.placement(1 << 20)
      let base = placement.range.lowerBound
      let space = try world.load.data.world.process(base: base, pages: 4)
      let target = world.load.target(space, base: base)
      let bad = try world.admissionWithEntry(UInt64(CodeImageFixture.writableDataRVA))
      var machine = world.load.data.machine
      let result = try bad.file.withUnsafeBytes { file in
        try world.withBinder { binder, _ in
          protected.kernel.launchExecutable(
            owner: 7, admission: bad.admission, jobCeiling: ~0,
            file: file, code: world.code.segment, train: 26, plan: world.plan,
            protection: world.protection, objects: world.load.data.objects,
            storage: world.load.storage, target: target, placement: placement,
            staging: world.load.data.staging, frame: world.load.data.world.frame,
            machine: &machine, binder: &binder)
        }
      }

      guard case .noEntry = result else { return XCTFail("a data-page entry launched: \(result)") }
      XCTAssertTrue(world.load.storage.isUnloaded)
      XCTAssertEqual(protected.liveProcessCount, 0)
      XCTAssertEqual(protected.liveImageCount, 0)
      XCTAssertNil(space.pointee.queryMapping(base + 3 * page))
      XCTAssertEqual(world.load.data.objects.pointee.freeOrdinaryPages(), free)
      XCTAssertTrue(world.load.data.staging.allSatisfy { $0 == 0 })

      // The refused entry is not sticky: the same storage and process slot
      // take the correctly admitted image afterwards.
      _ = try launched(world.launch(owner: 7, target, in: protected, placement: placement))
    }
  }

  func testALibraryIsBoundIntoEachProcessAtItsOwnBaseOverOneCodeObject() throws {
    let world = try ImageLaunchWorld()
    let protected = try protectedData()
    try protected.machine.run(cpu: 0) {
      let placement = try world.placement(1 << 20)
      let other = try world.placement(1 << 21)
      let base = placement.range.lowerBound
      let otherBase = other.range.lowerBound
      let first = try world.load.data.world.process(base: base, pages: 4)
      let second = try world.load.data.world.process(base: otherBase, pages: 4)
      guard
        case .loaded(let one) = try world.bind(
          world.load.target(first, base: base), in: protected, placement: placement),
        case .loaded(let two) = try world.bind(
          world.load.target(second, base: otherBase), in: protected, placement: other)
      else { return XCTFail("not bound") }
      XCTAssertEqual(one.instance.image, two.instance.image)
      XCTAssertEqual(protected.liveProcessCount, 0, "a library records no process")
      XCTAssertEqual(try world.load.populate(one.instance, in: protected), .mapped)
      XCTAssertEqual(try world.load.populate(two.instance, in: protected), .mapped)
      XCTAssertEqual(
        first.pointee.lookup(base + page, write: false, execute: true)?.object,
        second.pointee.lookup(otherBase + page, write: false, execute: true)?.object)
      XCTAssertEqual(
        try world.load.word(first, base + relative), base + CodeImageFixture.relativeTargetRVA)
      XCTAssertEqual(
        try world.load.word(second, otherBase + relative),
        otherBase + CodeImageFixture.relativeTargetRVA)
      XCTAssertEqual(
        try world.load.word(second, otherBase + authenticated),
        (otherBase + CodeImageFixture.authenticatedTargetRVA) | LaunchSigner.mark)
    }
  }
}
