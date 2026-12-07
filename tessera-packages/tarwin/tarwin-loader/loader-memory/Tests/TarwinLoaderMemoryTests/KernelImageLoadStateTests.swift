import Foundation
import XCTest

@testable import TarwinLoaderMemory
import TarwinLoader
import TarwinLoaderKernel
import TarwinLoaderLinking
import TarwinMM
import TarwinSecurity

// The production kernel-side composition of trust, catalog and image-cache
// state. These tests do not re-test image parsing or cryptographic admission;
// they prove the composition's behavioral contract: one trust edge advances
// the catalog epoch under the documented lock order, boot roots become
// kernel-owned copies, catalog operations are serialized, and the catalog
// pointer lent to process providers is stable state owned by the composition.

private struct KernelLoadTestMachine: ImageDataMachine {
  mutating func readImagePage(
    fileOffset: UInt64, into frame: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool { false }

  mutating func revokeTranslations(
    space: UnsafePointer<UserAddressSpace>, base: UInt64, size: UInt64
  ) {}

  mutating func destroyCodeObject(_ object: MemoryObjectHandle) {}
  mutating func destroyDataObject(_ object: MemoryObjectHandle) {}
}

private struct KernelLoadTestBinder: ImageProcessBinder {
  var machine: UInt16 { ElfMachine.x64 }

  mutating func bind(
    _ image: InspectedImage, file: UnsafeRawBufferPointer,
    memory: UnsafeMutableRawBufferPointer, placement: ImagePlacementReservation,
    protection: ImageProtectionPlanBuffers
  ) -> ImageLoadRegistration? { nil }
}

private final class KernelLoadTestPlatform: KernelImageLoadPlatform {
  enum Event: Equatable {
    case lockCatalog
    case unlockCatalog
    case lockTrustShared
    case unlockTrustShared
    case lockTrustExclusive
    case unlockTrustExclusive
    case lockImageCache
    case unlockImageCache
  }

  var machine: UInt16 = ElfMachine.x64
  var events: [Event] = []
  var awaitAnswer = true
  var randomAnswer: UInt64 = 0x9e37_79b9_7f4a_7c15
  var failAllocations = false
  var recordEvents = true
  private var liveAllocations: [UInt: UnsafeMutableRawBufferPointer] = [:]
  var liveAllocationCount: Int { liveAllocations.count }
  private(set) var leakedAllocationCount = 0

  func acquireCatalogLock() { if recordEvents { events.append(.lockCatalog) } }
  func releaseCatalogLock() { if recordEvents { events.append(.unlockCatalog) } }
  func acquireTrustSharedLock() { if recordEvents { events.append(.lockTrustShared) } }
  func releaseTrustSharedLock() { if recordEvents { events.append(.unlockTrustShared) } }
  func acquireTrustExclusiveLock() { if recordEvents { events.append(.lockTrustExclusive) } }
  func releaseTrustExclusiveLock() { if recordEvents { events.append(.unlockTrustExclusive) } }
  func acquireImageCacheLock() { if recordEvents { events.append(.lockImageCache) } }
  func releaseImageCacheLock() { if recordEvents { events.append(.unlockImageCache) } }
  func awaitJudgement() -> Bool { awaitAnswer }
  func randomWord() -> UInt64 { randomAnswer }

  func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? {
    guard !failAllocations, byteCount >= 0 else { return nil }
    let backing = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(byteCount, 1), alignment: 16)
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    guard let base = backing.baseAddress else {
      backing.deallocate()
      return nil
    }
    liveAllocations[UInt(bitPattern: base)] = backing
    return UnsafeMutableRawBufferPointer(start: base, count: byteCount)
  }

  func free(_ memory: UnsafeMutableRawBufferPointer) {
    guard let base = memory.baseAddress,
      let backing = liveAllocations.removeValue(forKey: UInt(bitPattern: base))
    else { return }
    backing.deallocate()
  }

  func finishAllocations() {
    leakedAllocationCount = liveAllocations.count
    for backing in liveAllocations.values { backing.deallocate() }
    liveAllocations.removeAll()
  }

  func imageMachine(
    file: UnsafeRawBufferPointer, code: NativeExecutableSegment
  ) -> KernelLoadTestMachine { KernelLoadTestMachine() }

  func binderScratchByteCount(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory
  ) -> Int? { 0 }

  func binder(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, framework: Bool,
    directory: LoaderDirectory, section: UnsafeRawBufferPointer,
    imports: UnsafeBufferPointer<UInt64>, tls: ImageTLSReservation,
    context: ImageInitializerContext, scratch: UnsafeMutableRawBufferPointer
  ) -> KernelLoadTestBinder? { nil }

  func initializeLateTLS(image: ProcessTLSImage, layout: StaticTLSLayout) -> Bool { true }
}

/// Pinned backing for one kernel-state test. Every extent remains disjoint
/// because every buffer is independently allocated here and released only in
/// `deinit`, after the non-copyable state built over it has gone away.
private final class KernelLoadStateFixture {
  let platform = KernelLoadTestPlatform()
  private(set) var trustMemory: UnsafeMutablePointer<KernelImageTrust>?
  private(set) var catalogMemory: UnsafeMutablePointer<ImageCatalog>?
  private(set) var cacheMemory: UnsafeMutablePointer<ImageInstanceCache>?
  private var addressSpaceMemory: UnsafeMutablePointer<UserAddressSpace>?
  private var releases: [() -> Void] = []

  func raw(_ bytes: [UInt8]) -> UnsafeRawBufferPointer {
    UnsafeRawBufferPointer(mutableRaw(bytes))
  }

  func mutableRaw(_ bytes: [UInt8]) -> UnsafeMutableRawBufferPointer {
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(bytes.count, 1), alignment: 16)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    bytes.withUnsafeBytes { source in
      if source.count != 0 { memory.copyMemory(from: source) }
    }
    releases.append { memory.deallocate() }
    return UnsafeMutableRawBufferPointer(start: memory.baseAddress, count: bytes.count)
  }

  func typed<T>(_ type: T.Type, count: Int, initial: T) -> UnsafeMutableBufferPointer<T> {
    let memory = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    memory.initialize(repeating: initial)
    releases.append {
      memory.deinitialize()
      memory.deallocate()
    }
    return memory
  }

  func revocationBytes() -> [UInt8] {
    // TRV1, train 2026.11.1, no build or serial revocations, reserved zero.
    [0x54, 0x52, 0x56, 0x31, 26, 11, 1, 0]
      + [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  }

  func makeState(
    catalogRecords recordCount: Int = 4, catalogBuckets bucketCount: Int = 4
  ) -> KernelImageLoadState<KernelLoadTestPlatform>? {
    let train = TarwinTrainVersion(year: 26, month: 11, week: 1)!
    let roots = typed(ImageTrustRoot.self, count: 4, initial: ImageTrustRoot())
    let rootBuckets = typed(Int32.self, count: 4, initial: 0)
    let records = typed(ImageCatalogRecord.self, count: recordCount, initial: ImageCatalogRecord())
    let catalogBuckets = typed(Int32.self, count: bucketCount, initial: 0)
    let nodes = typed(ImageSharingCacheNode.self, count: 2, initial: ImageSharingCacheNode())
    let codes = typed(ImageCodeState.self, count: 2, initial: ImageCodeState())
    let datas = typed(ImageDataState.self, count: 2, initial: ImageDataState())
    let cacheRecords = typed(
      ImageInstanceRecord.self, count: 2, initial: ImageInstanceRecord())
    let attachments = typed(ImageAttachment.self, count: 4, initial: ImageAttachment())
    guard
      let store = ImageTrustStore(roots: roots, buckets: rootBuckets),
      let trust = KernelImageTrust(
        machine: ElfMachine.x64, addressLimit: 1 << 48,
        trustedFeatures: raw([]), architectureBaselineSupported: true,
        authorizedEntitlements: raw([]), installationKind: .certified,
        train: train, revocations: raw(revocationBytes()), developerMode: false,
        now: 0, store: store),
      let catalog = ImageCatalog(records: records, buckets: catalogBuckets),
      let cache = ImageInstanceCache(
        nodes: nodes, codes: codes, datas: datas, records: cacheRecords,
        attachments: attachments)
    else { return nil }

    // The objects themselves are pinned beside their index storage. The state
    // handle is copyable, but these non-copyable authorities never move.
    let trustMemory = UnsafeMutablePointer<KernelImageTrust>.allocate(capacity: 1)
    trustMemory.initialize(to: trust)
    releases.append {
      trustMemory.deinitialize(count: 1)
      trustMemory.deallocate()
    }
    let catalogMemory = UnsafeMutablePointer<ImageCatalog>.allocate(capacity: 1)
    catalogMemory.initialize(to: catalog)
    releases.append {
      catalogMemory.deinitialize(count: 1)
      catalogMemory.deallocate()
    }
    let cacheMemory = UnsafeMutablePointer<ImageInstanceCache>.allocate(capacity: 1)
    cacheMemory.initialize(to: cache)
    releases.append {
      cacheMemory.deinitialize(count: 1)
      cacheMemory.deallocate()
    }
    self.trustMemory = trustMemory
    self.catalogMemory = catalogMemory
    self.cacheMemory = cacheMemory
    return KernelImageLoadState(
      platform: platform, trust: trustMemory, catalog: catalogMemory,
      cache: cacheMemory, finalization: nil)
  }

  func makeAddressSpace() -> UnsafePointer<UserAddressSpace>? {
    if let addressSpaceMemory { return UnsafePointer(addressSpaceMemory) }
    let mappings = typed(MappingRecord.self, count: 2, initial: MappingRecord())
    let reservations = typed(ReservationRecord.self, count: 2, initial: ReservationRecord())
    let index = typed(UserAddressSpaceIndex.self, count: 1, initial: UserAddressSpaceIndex())
    guard let indexBase = index.baseAddress,
      let space = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: indexBase,
        architecture: .x64, userBits: 47)
    else { return nil }
    let memory = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    memory.initialize(to: space)
    releases.append {
      memory.deinitialize(count: 1)
      memory.deallocate()
    }
    addressSpaceMemory = memory
    return UnsafePointer(memory)
  }

  deinit {
    for release in releases.reversed() { release() }
    platform.finishAllocations()
  }
}

final class KernelImageLoadStateTests: XCTestCase {
  func testBootRootEnrollmentCopiesTransportBytesAndAdvancesCatalog() throws {
    let fixture = KernelLoadStateFixture()
    var state = try XCTUnwrap(fixture.makeState())
    let rootBytes = [UInt8](0..<32).map { $0 &* 7 &+ 3 }
    let transport = fixture.mutableRaw(rootBytes)
    let epoch = state.snapshot().catalogEpoch

    fixture.platform.events.removeAll()
    XCTAssertEqual(
      state.enrollBootRoot(UnsafeRawBufferPointer(transport), as: .tesseraRelease),
      .enrolled)
    XCTAssertEqual(state.snapshot().enrolledRootCount, 1)
    XCTAssertEqual(state.snapshot().catalogEpoch, epoch + 1)

    let lockOrder = fixture.platform.events.filter {
      switch $0 {
      case .lockTrustExclusive, .lockCatalog, .unlockCatalog, .unlockTrustExclusive:
        return true
      default: return false
      }
    }
    XCTAssertEqual(
      Array(lockOrder.prefix(4)),
      [.lockTrustExclusive, .lockCatalog, .unlockCatalog, .unlockTrustExclusive])

    // Mutating the boot-chain transport after enrolment cannot mutate the
    // enrolled root: withdrawing the original bytes still finds it.
    for index in transport.indices { transport[index] ^= 0xff }
    fixture.platform.events.removeAll()
    XCTAssertEqual(state.withdrawRoot(fixture.raw(rootBytes)), .changed)
    XCTAssertEqual(state.snapshot().enrolledRootCount, 0)
    XCTAssertEqual(fixture.platform.liveAllocationCount, 0)

    // Rotation is exact allocator ownership rather than accumulation of
    // dead boot copies: a copied root can be enrolled and withdrawn again.
    XCTAssertEqual(
      state.enrollBootRoot(fixture.raw(rootBytes), as: .tesseraRelease), .enrolled)
    XCTAssertEqual(fixture.platform.liveAllocationCount, 1)
    XCTAssertEqual(state.withdrawRoot(fixture.raw(rootBytes)), .changed)
    XCTAssertEqual(fixture.platform.liveAllocationCount, 0)
  }

  func testBootRootEnrollmentFailurePinsNoCopyAndDoesNotInvalidateCatalog() throws {
    let fixture = KernelLoadStateFixture()
    var state = try XCTUnwrap(fixture.makeState())
    let rootBytes = [UInt8](repeating: 9, count: 24)
    let epoch = state.snapshot().catalogEpoch

    XCTAssertEqual(
      state.enrollBootRoot(fixture.raw(rootBytes), as: .userPlatform), .invalid)
    XCTAssertEqual(state.snapshot().catalogEpoch, epoch)
    XCTAssertEqual(fixture.platform.liveAllocationCount, 0)

    fixture.platform.failAllocations = true
    XCTAssertEqual(
      state.enrollBootRoot(fixture.raw(rootBytes), as: .tesseraRelease), .memory)
    XCTAssertEqual(state.snapshot().catalogEpoch, epoch)
    XCTAssertEqual(fixture.platform.liveAllocationCount, 0)
  }

  func testRevocationReplacementIsAtomicAndMalformedInputChangesNothing() throws {
    let fixture = KernelLoadStateFixture()
    var state = try XCTUnwrap(fixture.makeState())
    var malformed = fixture.revocationBytes()
    malformed[0] = 0
    let epoch = state.snapshot().catalogEpoch

    XCTAssertEqual(state.installRevocations(fixture.raw(malformed)), .refused)
    XCTAssertEqual(state.snapshot().catalogEpoch, epoch)

    fixture.platform.events.removeAll()
    XCTAssertEqual(state.installRevocations(fixture.raw(fixture.revocationBytes())), .changed)
    XCTAssertEqual(state.snapshot().catalogEpoch, epoch + 1)
    let lockOrder = fixture.platform.events.filter {
      switch $0 {
      case .lockTrustExclusive, .lockCatalog, .unlockCatalog, .unlockTrustExclusive:
        return true
      default: return false
      }
    }
    XCTAssertEqual(
      Array(lockOrder.prefix(4)),
      [.lockTrustExclusive, .lockCatalog, .unlockCatalog, .unlockTrustExclusive])
  }

  func testCopiedStateHandlesShareTheSameKernelAuthorities() throws {
    let fixture = KernelLoadStateFixture()
    var state = try XCTUnwrap(fixture.makeState())
    var processCopy = state
    let name = fixture.raw(Array("shared".utf8))
    let file = fixture.raw(Array("image".utf8))
    let epoch = state.snapshot().catalogEpoch

    guard case .inserted = processCopy.installFramework(name: name, file: file) else {
      XCTFail("framework installation through a copied state handle was not accepted")
      return
    }
    XCTAssertEqual(state.snapshot().installedFrameworkCount, 1)
    XCTAssertEqual(processCopy.snapshot().installedFrameworkCount, 1)

    XCTAssertEqual(processCopy.setDeveloperMode(true), .changed)
    XCTAssertEqual(state.snapshot().catalogEpoch, epoch + 1)
    XCTAssertEqual(processCopy.snapshot().catalogEpoch, epoch + 1)
    XCTAssertEqual(state.setTime(0), .unchanged)
  }

  func testCatalogLifecycleIsSerializedAndLentPointerIsStable() throws {
    let fixture = KernelLoadStateFixture()
    var state = try XCTUnwrap(fixture.makeState())
    let name = fixture.raw(Array("libexample".utf8))
    let file = fixture.raw(Array("not a judged image".utf8))

    fixture.platform.events.removeAll()
    guard case .inserted = state.installFramework(name: name, file: file) else {
      XCTFail("framework installation was not accepted")
      return
    }
    XCTAssertEqual(state.snapshot().installedFrameworkCount, 1)

    let first = state.lockCatalog()
    state.unlockCatalog()
    let second = state.lockCatalog()
    state.unlockCatalog()
    XCTAssertEqual(first, second)

    fixture.platform.events.removeAll()
    XCTAssertEqual(state.removeFramework(name: name), .removed)
    XCTAssertEqual(state.removeFramework(name: name), .absent)
    XCTAssertEqual(
      fixture.platform.events,
      [
        .lockCatalog, .unlockCatalog,
        .lockCatalog, .unlockCatalog,
      ])
    XCTAssertEqual(state.snapshot().installedFrameworkCount, 0)
  }

  func testSnapshotUsesOneTrustCatalogCacheLockOrder() throws {
    let fixture = KernelLoadStateFixture()
    var state = try XCTUnwrap(fixture.makeState())
    fixture.platform.events.removeAll()

    let snapshot = state.snapshot()
    XCTAssertEqual(snapshot.imageCacheHolds, 0)
    XCTAssertEqual(
      fixture.platform.events,
      [
        .lockTrustShared, .lockCatalog, .lockImageCache,
        .unlockImageCache, .unlockCatalog, .unlockTrustShared,
      ])
  }

  func testCatalogProviderUsesTheSharedStateAsItsKernel() throws {
    let fixture = KernelLoadStateFixture()
    let state = try XCTUnwrap(fixture.makeState())
    let space = try XCTUnwrap(fixture.makeAddressSpace())
    let reservations = fixture.typed(Range<UInt64>.self, count: 1, initial: 0..<0)
    var provider = CatalogImageProvider(
      kernel: state, space: space, reservations: reservations, processVScale: nil)

    fixture.platform.events.removeAll()
    guard case .missing = provider.find(module: fixture.raw(Array("absent".utf8))) else {
      XCTFail("an uninstalled framework was not absent through the production provider")
      return
    }
    XCTAssertEqual(fixture.platform.events, [.lockCatalog, .unlockCatalog])
  }

  func testInputsOverlappingAuthorityShellsAreRefusedWithoutStateMutation() throws {
    let fixture = KernelLoadStateFixture()
    var state = try XCTUnwrap(fixture.makeState())
    let catalog = try XCTUnwrap(fixture.catalogMemory)
    let shellInput = UnsafeRawBufferPointer(start: UnsafeRawPointer(catalog), count: 1)
    let epoch = catalog.pointee.epoch

    fixture.platform.events.removeAll()
    XCTAssertEqual(state.installFramework(name: shellInput, file: shellInput), .invalid)
    XCTAssertEqual(state.installRevocations(shellInput), .refused)
    XCTAssertEqual(state.enrollPinnedRoot(shellInput, as: .userPlatform), .invalid)
    XCTAssertEqual(state.enrollBootRoot(shellInput, as: .tesseraRelease), .invalid)
    XCTAssertEqual(state.withdrawRoot(shellInput), .refused)
    XCTAssertEqual(catalog.pointee.epoch, epoch)
    XCTAssertTrue(fixture.platform.events.isEmpty)
  }

  func testMachineMismatchRefusesToComposeSharedState() throws {
    let fixture = KernelLoadStateFixture()
    fixture.platform.machine = ElfMachine.aarch64
    XCTAssertNil(fixture.makeState())
  }

  func testOverlappingAuthorityShellsRefuseToComposeSharedState() throws {
    let fixture = KernelLoadStateFixture()
    _ = try XCTUnwrap(fixture.makeState())
    let trust = try XCTUnwrap(fixture.trustMemory)
    let catalog = try XCTUnwrap(fixture.catalogMemory)
    let cache = try XCTUnwrap(fixture.cacheMemory)
    let catalogAsCache = UnsafeMutableRawPointer(catalog)
      .assumingMemoryBound(to: ImageInstanceCache.self)

    XCTAssertNil(
      KernelImageLoadState(
        platform: fixture.platform, trust: trust, catalog: catalog,
        cache: catalogAsCache, finalization: nil))
    XCTAssertNil(
      KernelImageLoadState(
        platform: fixture.platform, trust: trust,
        catalog: UnsafeMutableRawPointer(cache).assumingMemoryBound(to: ImageCatalog.self),
        cache: cache, finalization: nil))
  }

  func testJudgementsUseSharedTrustExclusionWithoutTakingCatalogLock() throws {
    let fixture = KernelLoadStateFixture()
    var state = try XCTUnwrap(fixture.makeState())
    let file = fixture.raw([UInt8](repeating: 0, count: 256))
    let name = fixture.raw(Array("broken".utf8))

    fixture.platform.events.removeAll()
    guard case .some(.refused) = state.judge(file, name: name) else {
      XCTFail("a malformed framework did not receive a judgement refusal")
      return
    }
    XCTAssertEqual(fixture.platform.events, [.lockTrustShared, .unlockTrustShared])

    fixture.platform.events.removeAll()
    guard case .some(.refused) = state.judgeExecutable(file, processVScale: nil) else {
      XCTFail("a malformed executable did not receive a judgement refusal")
      return
    }
    XCTAssertEqual(fixture.platform.events, [.lockTrustShared, .unlockTrustShared])
  }

  /// Nanoseconds for `operations` diagnostic snapshots beside `installed`
  /// cataloged frameworks. The fixture's lock events are disabled here so the
  /// measurement is the state operation, not growth of the test recorder.
  private func snapshotCost(installed: Int, operations: Int) throws -> UInt64 {
    let fixture = KernelLoadStateFixture()
    fixture.platform.recordEvents = false
    var state = try XCTUnwrap(
      fixture.makeState(catalogRecords: installed, catalogBuckets: max(4, installed)))
    let file = fixture.raw([1])
    for index in 0..<installed {
      let name = fixture.raw(Array("framework-\(index)".utf8))
      guard case .inserted = state.installFramework(name: name, file: file) else {
        XCTFail("a benchmark framework did not install")
        return UInt64.max
      }
    }

    var best = UInt64.max
    var observed = 0
    for _ in 0..<7 {
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<operations {
        observed += state.snapshot().installedFrameworkCount
      }
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    XCTAssertEqual(observed, installed * operations * 7)
    return best
  }

  /// A diagnostic snapshot reads three scalar fields under fixed exclusion.
  /// Its cost must not walk either the catalog or the cache it observes.
  func testSnapshotCostDoesNotGrowWithFrameworksInstalled() throws {
    let operations = 2_000
    let small = try snapshotCost(installed: 8, operations: operations)
    let large = try snapshotCost(installed: 1_024, operations: operations)
    print(
      "kernel-state snapshot: \(small / UInt64(operations)) ns beside 8 frameworks, "
        + "\(large / UInt64(operations)) ns beside 1024")
    XCTAssertLessThan(large, small * 4, "snapshot cost grew with cataloged frameworks")
  }

  func testJudgementWorkspaceDelegatesAllocationAndReturnsIt() throws {
    let fixture = KernelLoadStateFixture()
    var state = try XCTUnwrap(fixture.makeState())
    guard let memory = state.allocate(byteCount: 96) else {
      XCTFail("kernel judgement workspace allocation failed")
      return
    }
    XCTAssertTrue(memory.allSatisfy { $0 == 0 })
    memory[0] = 1
    state.free(memory)

    XCTAssertTrue(state.awaitJudgement())
    XCTAssertEqual(state.randomWord(), fixture.platform.randomAnswer)
  }
}
