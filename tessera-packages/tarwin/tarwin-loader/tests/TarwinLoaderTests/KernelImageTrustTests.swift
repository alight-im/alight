import Dispatch
import TarwinLoader
import TarwinSecurity
import XCTest

/// Memory for judgements: counts what is out, and can run dry.
private struct JudgementHeap: ImageJudgementMemory {
  var live = 0
  var served = 0
  var dry = false

  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? {
    guard !dry else { return nil }
    live += 1
    served += 1
    return .allocate(byteCount: max(byteCount, 1), alignment: 16)
  }

  mutating func free(_ memory: UnsafeMutableRawBufferPointer) {
    live -= 1
    memory.deallocate()
  }
}

/// Pinned memory whose allocations are deliberately larger than requested.
/// It records whether withdrawal returns exactly the allocated extent, not
/// merely the certificate bytes copied into its front.
private struct PaddedHeap: ImageJudgementMemory {
  var live = 0
  var lastAllocatedCount = 0
  var lastFreedCount = 0

  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? {
    live += 1
    lastAllocatedCount = byteCount + 64
    return .allocate(byteCount: lastAllocatedCount, alignment: 16)
  }

  mutating func free(_ memory: UnsafeMutableRawBufferPointer) {
    live -= 1
    lastFreedCount = memory.count
    memory.deallocate()
  }
}

/// Allocation evidence for pinned enrolment whose memory overlaps the trust
/// store itself. `free` does not deallocate: the target belongs to the test's
/// store, and the production contract must refuse before writing it.
private struct StoreOverlappingHeap: ImageJudgementMemory {
  let target: UnsafeMutableRawBufferPointer
  var freed = false

  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? {
    UnsafeMutableRawBufferPointer(start: target.baseAddress, count: byteCount)
  }

  mutating func free(_ memory: UnsafeMutableRawBufferPointer) { freed = true }
}

private let fixtureTime: Int64 = 1_795_243_200

/// The really signed W1 `tessera.init`, the root it presents, and pinned
/// storage for a trust state that judges it.
private final class TrustFixture {
  let file: UnsafeMutableRawBufferPointer
  let root: UnsafeMutableRawBufferPointer
  let features: UnsafeMutableRawBufferPointer
  let grants: UnsafeMutableRawBufferPointer
  let roots: UnsafeMutableBufferPointer<ImageTrustRoot>
  let buckets: UnsafeMutableBufferPointer<Int32>
  let records: UnsafeMutableBufferPointer<ImageCatalogRecord>
  let catalogBuckets: UnsafeMutableBufferPointer<Int32>
  private var pinned: [UnsafeMutableRawBufferPointer] = []

  static func pin(_ bytes: [UInt8]) -> UnsafeMutableRawBufferPointer {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: max(bytes.count, 1), alignment: 16)
    memory.copyBytes(from: bytes)
    return UnsafeMutableRawBufferPointer(rebasing: memory[0..<bytes.count])
  }

  init(roots capacity: Int = 8, buckets bucketCount: Int = 8) throws {
    let image = try admissionFixtureImage()
    file = Self.pin(image)
    features = Self.pin(authenticationFeatureSet(admissionArmFeatures))
    let inspected = try XCTUnwrap(
      inspectELF(
        UnsafeRawBufferPointer(file), target: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true, requiresLoaderRecords: true))
    grants = Self.pin(Array(image[try XCTUnwrap(inspected.notes.entitlements)]))
    roots = .allocate(capacity: capacity)
    buckets = .allocate(capacity: bucketCount)
    records = .allocate(capacity: 2)
    catalogBuckets = .allocate(capacity: 2)

    // The root the image presents: what a judgement shows its trust store.
    var presented: [UInt8] = []
    let wire = authenticationRevocationWire()
    let scratchCount = try XCTUnwrap(
      signingInspectionScratchCount(
        UnsafeRawBufferPointer(file), machine: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true))
    let scratch = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: scratchCount + 54)
    scratch.initialize(repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0))
    let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
    work.initialize(repeating: 0)
    let parts = (0..<8).map { _ in
      let part = UnsafeMutableRawBufferPointer.allocate(byteCount: image.count, alignment: 16)
      part.initializeMemory(as: UInt8.self, repeating: 0)
      return part
    }
    defer {
      scratch.deallocate()
      work.deallocate()
      for part in parts { part.deallocate() }
    }
    let fileBytes = UnsafeRawBufferPointer(file)
    let featureBytes = UnsafeRawBufferPointer(features)
    let grantBytes = UnsafeRawBufferPointer(grants)
    wire.withUnsafeBytes { wire in
      _ = nativeImageSharedAdmission(
        fileBytes, machine: ElfMachine.aarch64, addressLimit: UInt64.max,
        finalized: false, requiresEntry: true, architectureBaselineSupported: true,
        trustedFeatures: featureBytes,
        authorizedEntitlements: grantBytes,
        currentTrain: loaderRevocationTrain(), revocations: RevocationWireList(wire)!,
        at: fixtureTime,
        signerContext: LoaderSignerContext(
          installationKind: .standard, deviceKeyIsThisDevice: false, developerMode: true),
        finalizationEvidence: nil,
        scratch: UnsafeMutableBufferPointer(rebasing: scratch[0..<scratchCount]),
        authenticationWorkspace: NativeImageAuthenticationWorkspace(
          signingMessage: parts[0],
          identityScratch: UnsafeMutableBufferPointer(rebasing: scratch[scratchCount...]),
          ed25519LeafCertificate: parts[1], mldsa65LeafCertificate: parts[2],
          rootCertificate: parts[3], ed25519LeafSubject: parts[4], mldsa65LeafSubject: parts[5],
          chainWorkA: parts[6], chainWorkB: parts[7], mldsaWork: work)
      ) { root in
        presented = Array(root)
        return .tesseraRelease
      }
    }
    guard !presented.isEmpty else { throw TrustFixtureError.noRoot }
    root = Self.pin(presented)
  }

  deinit {
    for memory in [file, root, features, grants] + pinned where memory.baseAddress != nil {
      memory.deallocate()
    }
    roots.deallocate()
    buckets.deallocate()
    records.deallocate()
    catalogBuckets.deallocate()
  }

  func keep(_ bytes: [UInt8]) -> UnsafeRawBufferPointer {
    let memory = Self.pin(bytes)
    pinned.append(memory)
    return UnsafeRawBufferPointer(memory)
  }

  func catalog() throws -> ImageCatalog {
    records.initialize(repeating: ImageCatalogRecord())
    guard let catalog = ImageCatalog(records: records, buckets: catalogBuckets) else {
      throw TrustFixtureError.refused
    }
    return catalog
  }

  /// A trust state of the fixture's train and day with `enrolled` as the
  /// class of the fixture's root, or with an empty store.
  func trust(
    enrolled: LoaderSignerClass? = .tesseraRelease, kind: LoaderInstallationKind = .standard,
    developerMode: Bool = false, revoked: [[UInt8]] = [],
    train: LoaderTrainVersion = loaderRevocationTrain(), features override: [String]? = nil,
    now: Int64 = fixtureTime
  ) throws -> KernelImageTrust {
    guard var store = ImageTrustStore(roots: roots, buckets: buckets) else {
      throw TrustFixtureError.refused
    }
    if let enrolled {
      XCTAssertEqual(store.enroll(UnsafeRawBufferPointer(root), as: enrolled), .enrolled)
    }
    guard
      let trust = KernelImageTrust(
        machine: ElfMachine.aarch64, addressLimit: UInt64.max,
        trustedFeatures: override.map { keep(authenticationFeatureSet($0)) }
          ?? UnsafeRawBufferPointer(features),
        architectureBaselineSupported: true,
        authorizedEntitlements: UnsafeRawBufferPointer(grants), installationKind: kind,
        train: train, revocations: keep(authenticationRevocationWire(identifiers: revoked)),
        developerMode: developerMode, now: now, store: store)
    else { throw TrustFixtureError.refused }
    return trust
  }

  /// A trust state formed directly from boot-chain security evidence.
  func trust(
    bootSecurity: LoaderBootSecurityState, enrolled: LoaderSignerClass? = .tesseraRelease,
    revoked: [[UInt8]] = [], train: LoaderTrainVersion = loaderRevocationTrain()
  ) throws -> KernelImageTrust {
    guard var store = ImageTrustStore(roots: roots, buckets: buckets) else {
      throw TrustFixtureError.refused
    }
    if let enrolled {
      XCTAssertEqual(store.enroll(UnsafeRawBufferPointer(root), as: enrolled), .enrolled)
    }
    guard
      let trust = KernelImageTrust(
        machine: ElfMachine.aarch64, addressLimit: UInt64.max,
        trustedFeatures: UnsafeRawBufferPointer(features), architectureBaselineSupported: true,
        authorizedEntitlements: UnsafeRawBufferPointer(grants), bootSecurity: bootSecurity,
        train: train, revocations: keep(authenticationRevocationWire(identifiers: revoked)),
        now: fixtureTime, store: store)
    else { throw TrustFixtureError.refused }
    return trust
  }
}

private enum TrustFixtureError: Error { case noRoot, refused }

private func refusal(_ admission: LoaderExecutionAdmission?) -> LoaderAdmissionRefusal? {
  if case .refused(let refusal) = admission { return refusal }
  return nil
}

private func admitted(_ admission: LoaderExecutionAdmission?) -> Bool {
  if case .admitted = admission { return true }
  return false
}

final class KernelImageTrustTests: XCTestCase {
  func testPolicyBytesOverlappingTrustStorageMakeNoTrustState() throws {
    let fixture = try TrustFixture()
    let overlapping = UnsafeRawBufferPointer(start: fixture.roots.baseAddress, count: 8)
    let validFeatures = UnsafeRawBufferPointer(fixture.features)
    let validGrants = UnsafeRawBufferPointer(fixture.grants)
    let validRevocations = fixture.keep(authenticationRevocationWire())

    func makesTrust(
      features: UnsafeRawBufferPointer, grants: UnsafeRawBufferPointer,
      revocations: UnsafeRawBufferPointer
    ) -> Bool {
      guard let store = ImageTrustStore(roots: fixture.roots, buckets: fixture.buckets)
      else { return false }
      guard let trust = KernelImageTrust(
        machine: ElfMachine.aarch64, addressLimit: UInt64.max,
        trustedFeatures: features, architectureBaselineSupported: true,
        authorizedEntitlements: grants, installationKind: .standard,
        train: loaderRevocationTrain(), revocations: revocations, developerMode: false,
        now: fixtureTime, store: store)
      else { return false }
      return trust.machine == ElfMachine.aarch64
    }

    XCTAssertFalse(makesTrust(features: overlapping, grants: validGrants, revocations: validRevocations))
    XCTAssertFalse(makesTrust(features: validFeatures, grants: overlapping, revocations: validRevocations))
  }

  func testOverlappingTrustStorageIsRefusedBeforeItsFirstWrite() {
    let bytes = max(MemoryLayout<ImageTrustRoot>.stride, MemoryLayout<Int32>.stride)
    let shared = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    shared.initializeMemory(as: UInt8.self, repeating: 0xaa, count: bytes)
    defer { shared.deallocate() }
    let roots = UnsafeMutableBufferPointer<ImageTrustRoot>(
      start: shared.assumingMemoryBound(to: ImageTrustRoot.self), count: 1)
    let buckets = UnsafeMutableBufferPointer<Int32>(
      start: shared.assumingMemoryBound(to: Int32.self), count: 1)

    if let invalid = ImageTrustStore(roots: roots, buckets: buckets) {
      XCTFail("overlapping trust storage made a store")
      _ = invalid.count
    }
    XCTAssertEqual(shared.load(as: UInt8.self), 0xaa)
  }

  private func judge(
    _ trust: borrowing KernelImageTrust, _ fixture: TrustFixture, vscale: UInt8? = 1,
    file: UnsafeRawBufferPointer? = nil
  ) -> LoaderExecutionAdmission? {
    var heap = JudgementHeap()
    let answer = trust.judgeExecutable(
      file ?? UnsafeRawBufferPointer(fixture.file), processVScale: vscale, finalization: nil,
      memory: &heap)
    XCTAssertEqual(heap.live, 0, "a judgement kept its workspace")
    return answer
  }

  func testRootBytesOverlappingTrustStorageAreInvalidBeforeAnyWrite() throws {
    let roots = UnsafeMutableBufferPointer<ImageTrustRoot>.allocate(capacity: 1)
    let buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1)
    defer {
      roots.deallocate()
      buckets.deallocate()
    }
    guard var store = ImageTrustStore(roots: roots, buckets: buckets) else {
      throw TrustFixtureError.refused
    }
    let overlapping = UnsafeRawBufferPointer(start: roots.baseAddress, count: 8)
    let overlappingBucket = UnsafeRawBufferPointer(start: buckets.baseAddress, count: 4)
    let before = (0..<overlapping.count).map { overlapping[$0] }
    let beforeBucket = (0..<overlappingBucket.count).map { overlappingBucket[$0] }

    XCTAssertEqual(store.enroll(overlapping, as: .developer), .invalid)
    XCTAssertEqual(store.enroll(overlappingBucket, as: .developer), .invalid)
    XCTAssertEqual(store.count, 0)
    XCTAssertNil(store.signerClass(ofRoot: overlapping))
    XCTAssertEqual((0..<overlapping.count).map { overlapping[$0] }, before)
    XCTAssertEqual((0..<overlappingBucket.count).map { overlappingBucket[$0] }, beforeBucket)
  }

  func testAnImageSignedUnderAnEnrolledRootIsAdmitted() throws {
    let fixture = try TrustFixture()
    let trust = try fixture.trust()
    XCTAssertTrue(admitted(judge(trust, fixture)))
    var heap = JudgementHeap()
    XCTAssertTrue(
      admitted(
        trust.judgeShared(UnsafeRawBufferPointer(fixture.file), finalization: nil, memory: &heap)))
    XCTAssertEqual(heap.live, 0)
    XCTAssertEqual(heap.served, 1, "a judgement takes its workspace in one block")
  }

  func testBootSecurityStateFormsTheTrustPolicy() throws {
    let standard = try XCTUnwrap(LoaderBootSecurityState(byte: 8))
    let standardDeveloper = try XCTUnwrap(LoaderBootSecurityState(byte: 8 | 4))

    let closedFixture = try TrustFixture()
    let closedTrust = try closedFixture.trust(bootSecurity: standard, enrolled: .developer)
    XCTAssertFalse(admitted(judge(closedTrust, closedFixture)))
    let developerFixture = try TrustFixture()
    let developerTrust = try developerFixture.trust(bootSecurity: standardDeveloper, enrolled: .developer)
    XCTAssertTrue(admitted(judge(developerTrust, developerFixture)))

    let certifiedFixture = try TrustFixture()
    var certified = try certifiedFixture.trust(
      bootSecurity: try XCTUnwrap(LoaderBootSecurityState(byte: 4)))
    var catalog = try certifiedFixture.catalog()
    let certifiedUserRoot = certifiedFixture.keep([9, 1, 7])
    XCTAssertEqual(
      certified.enroll(root: certifiedUserRoot, as: .userPlatform, advancing: &catalog), .invalid)
    let standardFixture = try TrustFixture()
    var standardTrust = try standardFixture.trust(bootSecurity: standard)
    let standardUserRoot = standardFixture.keep([9, 1, 7])
    XCTAssertEqual(
      standardTrust.enroll(root: standardUserRoot, as: .userPlatform, advancing: &catalog), .enrolled)
  }

  func testAnImageWhoseRootIsNotEnrolledIsRefused() throws {
    let fixture = try TrustFixture()
    let trust = try fixture.trust(enrolled: nil)
    let answer = judge(trust, fixture)
    XCTAssertNotNil(refusal(answer))
    // Another root in the store does not vouch for this image.
    var catalog = try fixture.catalog()
    var other = try fixture.trust(enrolled: nil)
    var altered = Array(fixture.root)
    altered[altered.count - 1] ^= 1
    XCTAssertEqual(
      other.enroll(root: fixture.keep(altered), as: .tesseraRelease, advancing: &catalog),
      .enrolled)
    XCTAssertEqual(refusal(judge(other, fixture)), refusal(answer))
  }

  func testATamperedImageIsRefused() throws {
    let fixture = try TrustFixture()
    let trust = try fixture.trust()
    var bytes = Array(fixture.file)
    let inspected = try XCTUnwrap(
      inspectELF(
        UnsafeRawBufferPointer(fixture.file), target: ElfMachine.aarch64,
        addressLimit: UInt64.max, finalized: false, requiresEntry: true))
    bytes[try XCTUnwrap(inspected.notes.signature).upperBound - 1] ^= 0x40
    XCTAssertNotNil(refusal(judge(trust, fixture, file: fixture.keep(bytes))))
    XCTAssertEqual(refusal(judge(trust, fixture, file: fixture.keep([1, 2, 3]))), .invalid)
  }

  func testTheSignerClassDecidesWithDeveloperModeAndTheInstallation() throws {
    let fixture = try TrustFixture()
    XCTAssertEqual(
      refusal(judge(try fixture.trust(enrolled: .developer), fixture)),
      refusal(judge(try fixture.trust(enrolled: .developer, kind: .certified), fixture)))
    XCTAssertNotNil(refusal(judge(try fixture.trust(enrolled: .developer), fixture)))
    XCTAssertTrue(
      admitted(judge(try fixture.trust(enrolled: .developer, developerMode: true), fixture)))
    // A device-signed image without evidence of its finalization.
    XCTAssertNotNil(refusal(judge(try fixture.trust(enrolled: .device), fixture)))
  }

  func testARevokedBuildIsRefusedOnceTheListIsInstalled() throws {
    let fixture = try TrustFixture()
    var catalog = try fixture.catalog()
    var trust = try fixture.trust()
    XCTAssertTrue(admitted(judge(trust, fixture)))
    let inspected = try XCTUnwrap(
      inspectELF(
        UnsafeRawBufferPointer(fixture.file), target: ElfMachine.aarch64,
        addressLimit: UInt64.max, finalized: false, requiresEntry: true))
    let identifier = Array(fixture.file[try XCTUnwrap(inspected.notes.buildID)])
    let before = catalog.epoch
    XCTAssertEqual(
      trust.install(
        revocations: fixture.keep(authenticationRevocationWire(identifiers: [identifier])),
        advancing: &catalog), .changed)
    XCTAssertNotEqual(catalog.epoch, before)
    XCTAssertNotNil(refusal(judge(trust, fixture)))
    // A list that forgets the revocation is not installed.
    let epoch = catalog.epoch
    XCTAssertEqual(
      trust.install(revocations: fixture.keep(authenticationRevocationWire()), advancing: &catalog),
      .refused)
    XCTAssertEqual(
      trust.install(revocations: fixture.keep([0, 1, 2]), advancing: &catalog), .refused)
    XCTAssertEqual(catalog.epoch, epoch)
    XCTAssertNotNil(refusal(judge(trust, fixture)))
  }

  func testRevocationBytesOverlappingTrustOrCatalogStorageAreRefusedBeforeInstall() throws {
    let fixture = try TrustFixture()
    var catalog = try fixture.catalog()
    var trust = try fixture.trust()
    let wire = authenticationRevocationWire()
    let epoch = catalog.epoch

    // The member is canonical and would otherwise install. What refuses it
    // is memory ownership: future judgements read these exact bytes while
    // trust and catalog records remain mutable kernel state.
    UnsafeMutableRawPointer(fixture.roots.baseAddress!).copyMemory(from: wire, byteCount: wire.count)
    let overlappingTrust = UnsafeRawBufferPointer(
      start: fixture.roots.baseAddress, count: wire.count)
    XCTAssertEqual(
      trust.install(revocations: overlappingTrust, advancing: &catalog), .refused)
    XCTAssertEqual(catalog.epoch, epoch)

    UnsafeMutableRawPointer(fixture.records.baseAddress!).copyMemory(from: wire, byteCount: wire.count)
    let overlappingCatalog = UnsafeRawBufferPointer(
      start: fixture.records.baseAddress, count: wire.count)
    XCTAssertEqual(
      trust.install(revocations: overlappingCatalog, advancing: &catalog), .refused)
    XCTAssertEqual(catalog.epoch, epoch)
  }

  func testChangesThatCanChangeAnAnswerAdvanceTheCatalogAndOthersDoNot() throws {
    let fixture = try TrustFixture()
    var catalog = try fixture.catalog()
    var trust = try fixture.trust(enrolled: .developer)
    var heap = JudgementHeap()
    var epoch = catalog.epoch

    XCTAssertEqual(trust.setDeveloperMode(false, advancing: &catalog), .unchanged)
    XCTAssertEqual(catalog.epoch, epoch)
    XCTAssertEqual(trust.setDeveloperMode(true, advancing: &catalog), .changed)
    XCTAssertNotEqual(catalog.epoch, epoch)
    XCTAssertTrue(admitted(judge(trust, fixture)))
    epoch = catalog.epoch

    // Later the same day, then another day.
    let day: Int64 = 86_400
    let midnight = fixtureTime - fixtureTime % day
    XCTAssertEqual(trust.setTime(midnight + day - 1, advancing: &catalog), .unchanged)
    XCTAssertEqual(catalog.epoch, epoch)
    XCTAssertEqual(trust.setTime(midnight + day, advancing: &catalog), .changed)
    XCTAssertNotEqual(catalog.epoch, epoch)
    epoch = catalog.epoch
    XCTAssertEqual(trust.setTime(midnight - 1, advancing: &catalog), .changed)
    epoch = catalog.epoch

    XCTAssertEqual(
      trust.enroll(root: UnsafeRawBufferPointer(fixture.root), as: .device, advancing: &catalog),
      .duplicate)
    XCTAssertEqual(catalog.epoch, epoch)
    XCTAssertEqual(
      trust.withdraw(
        root: UnsafeRawBufferPointer(fixture.root), advancing: &catalog, memory: &heap),
      .changed)
    XCTAssertNotEqual(catalog.epoch, epoch)
    epoch = catalog.epoch
    XCTAssertNotNil(refusal(judge(trust, fixture)))
    XCTAssertEqual(
      trust.withdraw(
        root: UnsafeRawBufferPointer(fixture.root), advancing: &catalog, memory: &heap),
      .unchanged)
    XCTAssertEqual(catalog.epoch, epoch)
  }

  func testRootBytesOverlappingCatalogStorageAreInvalidBeforeEnrolment() throws {
    let fixture = try TrustFixture()
    var catalog = try fixture.catalog()
    var trust = try fixture.trust(enrolled: nil)
    let overlapping = UnsafeRawBufferPointer(start: fixture.records.baseAddress, count: 8)
    let before = (0..<overlapping.count).map { overlapping[$0] }
    let epoch = catalog.epoch

    XCTAssertEqual(trust.enroll(root: overlapping, as: .developer, advancing: &catalog), .invalid)
    XCTAssertEqual(trust.store.count, 0)
    XCTAssertEqual(catalog.epoch, epoch)
    XCTAssertTrue(catalog.validate())
    XCTAssertEqual((0..<overlapping.count).map { overlapping[$0] }, before)
  }

  func testPinnedEnrolmentRefusesCopyMemoryOverlappingTheCatalogBeforeWriting() throws {
    let fixture = try TrustFixture()
    var catalog = try fixture.catalog()
    var trust = try fixture.trust(enrolled: nil)
    let target = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(fixture.records.baseAddress!), count: 8)
    var heap = StoreOverlappingHeap(target: target)
    let before = (0..<target.count).map { target[$0] }
    let root = [UInt8](repeating: 0x33, count: target.count)
    let epoch = catalog.epoch

    XCTAssertEqual(
      root.withUnsafeBytes {
        trust.enrollPinnedRoot(root: $0, as: .developer, copyingWith: &heap, advancing: &catalog)
      }, .memory)
    XCTAssertTrue(heap.freed)
    XCTAssertEqual(trust.store.count, 0)
    XCTAssertEqual(catalog.epoch, epoch)
    XCTAssertTrue(catalog.validate())
    XCTAssertEqual((0..<target.count).map { target[$0] }, before)
  }

  func testABootRootIsCopiedIntoPinnedTrustStorage() throws {
    let fixture = try TrustFixture()
    var catalog = try fixture.catalog()
    var trust = try fixture.trust(enrolled: nil)
    var heap = PaddedHeap()
    var handoff = Array(fixture.root)
    let epoch = catalog.epoch
    XCTAssertEqual(
      handoff.withUnsafeBytes {
        trust.enrollPinnedRoot(
          root: $0, as: .tesseraRelease, copyingWith: &heap, advancing: &catalog)
      }, .enrolled)
    XCTAssertEqual(heap.live, 1, "the enrolled root is the trust state's pinned copy")
    XCTAssertNotEqual(catalog.epoch, epoch)

    // Reuse of the handoff bytes after enrolment cannot change the root the
    // store means: judgement still finds the exact release root it copied.
    handoff[handoff.count - 1] ^= 1
    XCTAssertTrue(admitted(judge(trust, fixture)))

    // Withdrawal returns that pinned copy through the same allocator. Root
    // rotation can repeat without accumulating copies of roots that no longer
    // decide trust; externally pinned certificate memory is never freed here.
    for round in 0..<4 {
      if round != 0 {
        XCTAssertEqual(
          fixture.root.withUnsafeBytes {
            trust.enrollPinnedRoot(
              root: $0, as: .tesseraRelease, copyingWith: &heap, advancing: &catalog)
          }, .enrolled)
      }
      XCTAssertEqual(heap.live, 1)
      XCTAssertEqual(
        trust.withdraw(
          root: UnsafeRawBufferPointer(fixture.root), advancing: &catalog, memory: &heap),
        .changed)
      XCTAssertEqual(heap.live, 0)
      XCTAssertEqual(heap.lastFreedCount, heap.lastAllocatedCount)
    }
    XCTAssertEqual(
      trust.withdraw(
        root: UnsafeRawBufferPointer(fixture.root), advancing: &catalog, memory: &heap),
      .unchanged)
  }

  func testPinnedEnrolmentRefusesCopyMemoryOverlappingTheStoreBeforeWriting() throws {
    let fixture = try TrustFixture()
    var catalog = try fixture.catalog()
    var trust = try fixture.trust(enrolled: nil)
    let target = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(fixture.roots.baseAddress!), count: 8)
    var heap = StoreOverlappingHeap(target: target)
    let before = (0..<target.count).map { target[$0] }
    let root = [UInt8](repeating: 0x5a, count: target.count)
    let epoch = catalog.epoch

    XCTAssertEqual(
      root.withUnsafeBytes {
        trust.enrollPinnedRoot(root: $0, as: .developer, copyingWith: &heap, advancing: &catalog)
      }, .memory)
    XCTAssertTrue(heap.freed)
    XCTAssertEqual(trust.store.count, 0)
    XCTAssertEqual(catalog.epoch, epoch)
    XCTAssertEqual((0..<target.count).map { target[$0] }, before)
  }

  func testPinnedEnrolmentFailuresCopyNothingAndDoNotAdvanceTheEpoch() throws {
    let fixture = try TrustFixture()
    var catalog = try fixture.catalog()
    var trust = try fixture.trust(enrolled: nil)
    var heap = JudgementHeap()

    var handoff = Array(fixture.root)
    XCTAssertEqual(
      handoff.withUnsafeBytes {
        trust.enrollPinnedRoot(root: $0, as: .tesseraRelease, copyingWith: &heap, advancing: &catalog)
      }, .enrolled)
    XCTAssertEqual(heap.live, 1)
    let enrolledEpoch = catalog.epoch

    // A duplicate is answered from the store before anything is allocated.
    XCTAssertEqual(
      handoff.withUnsafeBytes {
        trust.enrollPinnedRoot(root: $0, as: .developer, copyingWith: &heap, advancing: &catalog)
      }, .duplicate)
    XCTAssertEqual(heap.live, 1)
    XCTAssertEqual(catalog.epoch, enrolledEpoch)

    // An empty root and a user-platform root on a certified installation
    // are invalid before anything is allocated.
    XCTAssertEqual(
      trust.enrollPinnedRoot(
        root: UnsafeRawBufferPointer(start: nil, count: 0), as: .developer,
        copyingWith: &heap, advancing: &catalog), .invalid)
    let certifiedFixture = try TrustFixture()
    var certified = try certifiedFixture.trust(enrolled: nil, kind: .certified)
    XCTAssertEqual(
      handoff.withUnsafeBytes {
        certified.enrollPinnedRoot(
          root: $0, as: .userPlatform, copyingWith: &heap, advancing: &catalog)
      }, .invalid)
    XCTAssertEqual(heap.live, 1)
    XCTAssertEqual(catalog.epoch, enrolledEpoch)

    heap.dry = true
    handoff[handoff.count - 1] ^= 1
    XCTAssertEqual(
      handoff.withUnsafeBytes {
        trust.enrollPinnedRoot(root: $0, as: .developer, copyingWith: &heap, advancing: &catalog)
      }, .memory)
    XCTAssertEqual(heap.live, 1)
    XCTAssertEqual(catalog.epoch, enrolledEpoch)
  }

  func testPinnedEnrolmentOfAFullStoreCopiesNothing() throws {
    let fixture = try TrustFixture(roots: 1, buckets: 2)
    var catalog = try fixture.catalog()
    var trust = try fixture.trust(enrolled: nil)
    var heap = JudgementHeap()
    let first = Array(fixture.root)
    XCTAssertEqual(
      first.withUnsafeBytes {
        trust.enrollPinnedRoot(root: $0, as: .tesseraRelease, copyingWith: &heap, advancing: &catalog)
      }, .enrolled)
    XCTAssertEqual(heap.live, 1)
    var other = first
    other[other.count - 1] ^= 1
    let epoch = catalog.epoch
    XCTAssertEqual(
      other.withUnsafeBytes {
        trust.enrollPinnedRoot(root: $0, as: .developer, copyingWith: &heap, advancing: &catalog)
      }, .full)
    XCTAssertEqual(heap.live, 1)
    XCTAssertEqual(catalog.epoch, epoch)
  }

  func testACertifiedInstallationEnrollsNoUserPlatformKey() throws {
    let fixture = try TrustFixture()
    var catalog = try fixture.catalog()
    var certified = try fixture.trust(enrolled: nil, kind: .certified)
    let epoch = catalog.epoch
    XCTAssertEqual(
      certified.enroll(
        root: UnsafeRawBufferPointer(fixture.root), as: .userPlatform, advancing: &catalog),
      .invalid)
    XCTAssertEqual(catalog.epoch, epoch)
    XCTAssertNotNil(refusal(judge(certified, fixture)))
    var standard = try fixture.trust(enrolled: nil, kind: .standard)
    XCTAssertEqual(
      standard.enroll(
        root: UnsafeRawBufferPointer(fixture.root), as: .userPlatform, advancing: &catalog),
      .enrolled)
  }

  func testTheMachineTheTrainAndTheProcessDecide() throws {
    let fixture = try TrustFixture()
    XCTAssertNotNil(refusal(judge(try fixture.trust(features: []), fixture)))
    let earlier = try XCTUnwrap(LoaderTrainVersion(year: 25, month: 1, week: 1))
    XCTAssertNotNil(refusal(judge(try fixture.trust(train: earlier), fixture)))
    // An expired chain: decades after the fixture was signed.
    XCTAssertNotNil(
      refusal(judge(try fixture.trust(now: fixtureTime + 40 * 365 * 86_400), fixture)))
  }

  func testWithoutMemoryNothingIsSaidOfTheImage() throws {
    let fixture = try TrustFixture()
    let trust = try fixture.trust()
    var heap = JudgementHeap(dry: true)
    XCTAssertNil(
      trust.judgeExecutable(
        UnsafeRawBufferPointer(fixture.file), processVScale: 1, finalization: nil, memory: &heap))
    XCTAssertNil(
      trust.judgeShared(UnsafeRawBufferPointer(fixture.file), finalization: nil, memory: &heap))
    XCTAssertEqual(heap.live, 0)
  }

  func testTheStoreAnswersForExactlyTheRootsEnrolled() throws {
    let count = 512
    let roots = UnsafeMutableBufferPointer<ImageTrustRoot>.allocate(capacity: count)
    let buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 64)
    defer {
      roots.deallocate()
      buckets.deallocate()
    }
    if ImageTrustStore(roots: roots, buckets: .init(rebasing: buckets[0..<3])) != nil {
      XCTFail("a bucket count that is no power of two was taken")
    }
    guard var store = ImageTrustStore(roots: roots, buckets: buckets) else {
      throw TrustFixtureError.refused
    }
    let classes: [LoaderSignerClass] = [.tesseraRelease, .device, .developer, .userPlatform]
    var pinned: [UnsafeMutableRawBufferPointer] = []
    defer { for memory in pinned { memory.deallocate() } }
    func certificate(_ index: Int) -> [UInt8] {
      (0..<(40 + index % 7)).map { UInt8(truncatingIfNeeded: index &* 31 &+ $0 &* 7 &+ index >> 8) }
    }
    for index in 0..<count {
      let memory = TrustFixture.pin(certificate(index))
      pinned.append(memory)
      XCTAssertEqual(store.enroll(UnsafeRawBufferPointer(memory), as: classes[index % 4]), .enrolled)
    }
    XCTAssertEqual(store.enroll(UnsafeRawBufferPointer(pinned[0]), as: .device), .duplicate)
    let extra = TrustFixture.pin([9, 9, 9])
    pinned.append(extra)
    XCTAssertEqual(store.enroll(UnsafeRawBufferPointer(extra), as: .device), .full)
    XCTAssertEqual(store.enroll(UnsafeRawBufferPointer(start: nil, count: 0), as: .device), .invalid)
    // Looked up by bytes, wherever the bytes are.
    for index in 0..<count {
      let copy = certificate(index)
      XCTAssertEqual(copy.withUnsafeBytes { store.signerClass(ofRoot: $0) }, classes[index % 4])
      var prefix = copy
      prefix.removeLast()
      XCTAssertNil(prefix.withUnsafeBytes { store.signerClass(ofRoot: $0) })
    }
    var heap = JudgementHeap()
    for index in stride(from: 0, to: count, by: 2) {
      XCTAssertTrue(store.withdraw(UnsafeRawBufferPointer(pinned[index]), memory: &heap))
      XCTAssertFalse(store.withdraw(UnsafeRawBufferPointer(pinned[index]), memory: &heap))
    }
    XCTAssertEqual(store.count, count / 2)
    for index in 0..<count {
      XCTAssertEqual(
        store.signerClass(ofRoot: UnsafeRawBufferPointer(pinned[index])),
        index % 2 == 0 ? nil : classes[index % 4])
    }
    XCTAssertEqual(store.enroll(UnsafeRawBufferPointer(extra), as: .device), .enrolled)
    XCTAssertEqual(store.signerClass(ofRoot: UnsafeRawBufferPointer(extra)), .device)
  }

  func testFindingARootCostsTheSameAmongAHundredThousand() throws {
    // Section 25.3 rule 3 is asked once per judgement. The store is
    // measured holding a hundred thousand roots against holding a hundred.
    func cost(_ count: Int) throws -> Double {
      let roots = UnsafeMutableBufferPointer<ImageTrustRoot>.allocate(capacity: count)
      let buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 1 << 17)
      let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count * 64, alignment: 8)
      defer {
        roots.deallocate()
        buckets.deallocate()
        bytes.deallocate()
      }
      guard var store = ImageTrustStore(roots: roots, buckets: buckets) else {
        throw TrustFixtureError.refused
      }
      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      for at in 0..<count * 8 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes.storeBytes(of: state, toByteOffset: at * 8, as: UInt64.self)
      }
      for at in 0..<count {
        guard
          store.enroll(UnsafeRawBufferPointer(rebasing: bytes[at * 64..<at * 64 + 64]), as: .developer)
            == .enrolled
        else { throw TrustFixtureError.refused }
      }
      let rounds = 200_000
      var best = UInt64.max
      var found = 0
      for _ in 0..<3 {
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<rounds {
          state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
          let at = Int(state >> 33) % count
          if store.signerClass(ofRoot: UnsafeRawBufferPointer(rebasing: bytes[at * 64..<at * 64 + 64]))
            != nil
          { found += 1 }
        }
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
      XCTAssertEqual(found, rounds * 3)
      return Double(best) / Double(rounds)
    }
    let small = try cost(100)
    let large = try cost(100_000)
    print("ImageTrustStore lookup: \(small) ns among 1e2, \(large) ns among 1e5")
    XCTAssertLessThan(large, max(small, 20) * 60, "a lookup must not grow with the store")
  }
}
