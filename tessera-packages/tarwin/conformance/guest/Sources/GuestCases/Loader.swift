import GuestSuite
import TarwinLoader
import TarwinSecurity

// On-target cases of the §34.1 Loader and code signing suite (§7): the
// kernel's loader and its signature, train, target and revocation admission
// run on the machine over a signed native image the guest carries as data.
//
// The image is a signed executable of the machine the guest runs on: the
// signed initial process of the loader's interoperability boot set on
// aarch64, and the loader probe fixture of the machine on x64 or rv64. The
// trust store is one pinned root certificate. No process is created and no
// page table is written: a page-in here is the loader's check of a frame the
// case owns.

@_silgen_name("guest_loader_image") nonisolated(unsafe) private var fixtureImage: UInt8
@_silgen_name("guest_loader_image_end") nonisolated(unsafe) private var fixtureImageEnd: UInt8
@_silgen_name("guest_loader_root") nonisolated(unsafe) private var fixtureRoot: UInt8
@_silgen_name("guest_loader_root_end") nonisolated(unsafe) private var fixtureRootEnd: UInt8

#if arch(arm64)
  @_extern(c, "guest_pointer_sign")
  private func guestPointerSign(_ pointer: UInt64, _ modifier: UInt64) -> UInt64
  @_extern(c, "guest_pointer_authenticate")
  private func guestPointerAuthenticate(_ pointer: UInt64, _ modifier: UInt64) -> UInt64
  @_extern(c, "guest_pointer_keys_present")
  private func guestPointerKeysPresent() -> UInt64

  /// The process instruction key of the machine: every signature is the
  /// PACIA instruction itself.
  private struct MachineKeySigner: StoragePointerSigner {
    var signatures = 0
    mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? {
      signatures &+= 1
      return guestPointerSign(target, modifier)
    }
  }
#endif

/// The instant and train the fixture was signed for, its machine, the CPU
/// features its target names, one of those features to withhold, the fixed
/// vector scale a process of its target has, and the two machines it is not.
/// These describe the fixture, not the loader.
private let fixtureInstant: Int64 = 1_795_243_200
#if arch(arm64)
private let fixtureMachine = ElfMachine.aarch64
private let fixtureFeatures: StaticString =
  "bti crc dotprod fcma flagm flagm2 fp16 frintts jscvt lse lse2 pauth rcpc rcpc2 rdm sb ssbs"
private let fixtureLackedFeature: StaticString = "pauth"
private let fixtureVScale: UInt8? = 1
private let fixtureOtherMachines = (ElfMachine.x64, ElfMachine.rv64)
#elseif arch(x86_64)
private let fixtureMachine = ElfMachine.x64
private let fixtureFeatures: StaticString =
  "aes avx avx2 bmi1 bmi2 cx16 erms f16c fma ibt lahf_sahf lzcnt movbe pclmul popcnt rdrand rdseed shstk sse3 sse4_1 sse4_2 ssse3 vaes vpclmulqdq xsave"
private let fixtureLackedFeature: StaticString = "shstk"
private let fixtureVScale: UInt8? = 2
private let fixtureOtherMachines = (ElfMachine.aarch64, ElfMachine.rv64)
#else
private let fixtureMachine = ElfMachine.rv64
private let fixtureFeatures: StaticString =
  "supm v zawrs zba zbb zbs zcb zcmop zfa zfhmin zicbom zicbop zicboz zicfilp zicfiss zicond zihintntl zihintpause zimop zvbb zvfhmin zvkt"
private let fixtureLackedFeature: StaticString = "zicfilp"
private let fixtureVScale: UInt8? = nil
private let fixtureOtherMachines = (ElfMachine.aarch64, ElfMachine.x64)
#endif

private func span(_ start: UnsafePointer<UInt8>, _ end: UnsafePointer<UInt8>)
  -> UnsafeRawBufferPointer
{
  UnsafeRawBufferPointer(start: UnsafeRawPointer(start), count: end - start)
}

private func store(_ value: UInt64, _ width: Int, _ buffer: UnsafeMutableRawBufferPointer, _ at: Int)
{
  var byte = 0
  while byte < width {
    buffer[at &+ byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte &* 8))
    byte &+= 1
  }
}

private func load(_ buffer: UnsafeRawBufferPointer, _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  var byte = 0
  while byte < width {
    value |= UInt64(buffer[at &+ byte]) << UInt64(byte &* 8)
    byte &+= 1
  }
  return value
}

/// Zeroed storage the case owns; `release` returns all of it.
private struct Storage {
  private var blocks: [UnsafeMutableRawBufferPointer] = []

  mutating func bytes(_ count: Int) -> UnsafeMutableRawBufferPointer {
    let block = UnsafeMutableRawBufferPointer.allocate(byteCount: count > 0 ? count : 1, alignment: 64)
    var index = 0
    while index < block.count {
      block[index] = 0
      index &+= 1
    }
    blocks.append(block)
    return UnsafeMutableRawBufferPointer(rebasing: block[0..<count])
  }

  mutating func values<T>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let raw = bytes(count &* MemoryLayout<T>.stride)
    return UnsafeMutableBufferPointer(
      start: raw.baseAddress?.bindMemory(to: T.self, capacity: count), count: count)
  }

  mutating func release() {
    for block in blocks { block.deallocate() }
    blocks.removeAll()
  }
}

/// The trusted CPU feature set in the loader's wire form: a count, then each
/// name with its length. `without` leaves one name out.
private func featureSet(
  _ names: StaticString, without: StaticString?, into buffer: UnsafeMutableRawBufferPointer
) -> Int {
  var used = 2
  var count: UInt64 = 0
  var start = 0
  let total = names.utf8CodeUnitCount
  while start < total {
    var end = start
    while end < total, names.utf8Start[end] != 0x20 { end &+= 1 }
    var omitted = false
    if let without, without.utf8CodeUnitCount == end &- start {
      omitted = true
      var index = 0
      while index < end &- start {
        if without.utf8Start[index] != names.utf8Start[start &+ index] { omitted = false }
        index &+= 1
      }
    }
    if !omitted {
      store(UInt64(end &- start), 2, buffer, used)
      used &+= 2
      var index = start
      while index < end {
        buffer[used] = names.utf8Start[index]
        used &+= 1
        index &+= 1
      }
      count &+= 1
    }
    start = end &+ 1
  }
  store(count, 2, buffer, 0)
  return used
}

/// A revocation list for the fixture's train naming at most one build
/// identifier.
private func revocationList(
  revoking identifier: UnsafeRawBufferPointer?, into buffer: UnsafeMutableRawBufferPointer
) -> Int {
  buffer[0] = 0x54
  buffer[1] = 0x52
  buffer[2] = 0x56
  buffer[3] = 0x31
  buffer[4] = 26
  buffer[5] = 11
  buffer[6] = 1
  buffer[7] = 0
  store(identifier == nil ? 0 : 1, 4, buffer, 8)
  store(0, 8, buffer, 12)
  guard let identifier else { return 20 }
  var index = 0
  while index < identifier.count {
    buffer[20 &+ index] = identifier[index]
    index &+= 1
  }
  return 20 &+ identifier.count
}

/// Everything one admission needs besides the image under judgement, built
/// from the pristine image the way a device holds evidence that predates
/// any tampering.
private struct Judge {
  var storage = Storage()
  let pristine: UnsafeRawBufferPointer
  let root: UnsafeRawBufferPointer
  let inspected: InspectedImage
  let scratch: UnsafeMutableBufferPointer<BlakeCv>
  let workspace: NativeImageAuthenticationWorkspace
  let policy: UnsafeRawBufferPointer
  let features: UnsafeRawBufferPointer
  let altered: UnsafeMutableRawBufferPointer
  let noRevocations: UnsafeRawBufferPointer
  let identifier: Range<Int>
  let signature: Range<Int>
  let train: Range<Int>
  /// File offset, image-relative address and program header of the first
  /// loadable read-execute segment.
  let codeHeader: Int
  let codeOffset: Int
  let codeAddress: UInt64

  init?() {
    let image = span(&fixtureImage, &fixtureImageEnd)
    let pinned = span(&fixtureRoot, &fixtureRootEnd)
    guard
      let inspected = inspectELF(
        image, target: fixtureMachine, addressLimit: UInt64.max, finalized: false,
        requiresEntry: true),
      let sizes = nativeImageAuthenticationBufferSizes(image, image: inspected),
      let scratchCount = signingInspectionScratchCount(
        image, machine: fixtureMachine, addressLimit: UInt64.max, finalized: false,
        requiresEntry: true),
      let entitlements = inspected.notes.entitlements,
      let identifier = inspected.notes.buildID,
      let signature = inspected.notes.signature,
      let train = inspected.notes.train
    else { return nil }
    var header = inspected.programHeaders.lowerBound
    var found = -1
    while header &+ 56 <= inspected.programHeaders.upperBound {
      if load(image, header, 4) == 1, load(image, header &+ 4, 4) == 5 {
        found = header
        break
      }
      header &+= 56
    }
    guard found >= 0 else { return nil }
    pristine = image
    root = pinned
    self.inspected = inspected
    self.identifier = identifier
    self.signature = signature
    self.train = train
    codeHeader = found
    codeOffset = Int(load(image, found &+ 8, 8))
    codeAddress = load(image, found &+ 16, 8)
    scratch = storage.values(BlakeCv.self, scratchCount)
    workspace = NativeImageAuthenticationWorkspace(
      signingMessage: storage.bytes(sizes.signingMessageBytes),
      identityScratch: storage.values(BlakeCv.self, 54),
      ed25519LeafCertificate: storage.bytes(sizes.ed25519LeafCertificateBytes),
      mldsa65LeafCertificate: storage.bytes(sizes.mldsa65LeafCertificateBytes),
      rootCertificate: storage.bytes(sizes.rootCertificateBytes),
      ed25519LeafSubject: storage.bytes(sizes.ed25519LeafSubjectBytes),
      mldsa65LeafSubject: storage.bytes(sizes.mldsa65LeafSubjectBytes),
      chainWorkA: storage.bytes(sizes.chainWorkBytes),
      chainWorkB: storage.bytes(sizes.chainWorkBytes),
      mldsaWork: storage.values(Int32.self, 2048))
    // The signer's entitlement policy is evidence held outside the image.
    let policyBytes = storage.bytes(entitlements.count)
    policyBytes.copyMemory(from: UnsafeRawBufferPointer(rebasing: image[entitlements]))
    policy = UnsafeRawBufferPointer(policyBytes)
    let featureBytes = storage.bytes(512)
    let used = featureSet(fixtureFeatures, without: nil, into: featureBytes)
    features = UnsafeRawBufferPointer(rebasing: featureBytes[0..<used])
    altered = storage.bytes(image.count)
    let emptyList = storage.bytes(20)
    let emptyBytes = revocationList(revoking: nil, into: emptyList)
    noRevocations = UnsafeRawBufferPointer(rebasing: emptyList[0..<emptyBytes])
  }

  mutating func release() { storage.release() }

  /// Complete execution admission of `image`, the way process start runs it.
  /// A chain is anchored only when its root certificate is byte for byte
  /// the pinned one.
  func admit(
    _ image: UnsafeRawBufferPointer, machine: UInt16 = fixtureMachine,
    features: UnsafeRawBufferPointer? = nil, revocations: UnsafeRawBufferPointer? = nil,
    root: UnsafeRawBufferPointer? = nil,
    year: UInt8 = 26, month: UInt8 = 11, week: UInt8 = 1, at: Int64 = fixtureInstant,
    signer: LoaderSignerClass = .tesseraRelease
  ) -> LoaderAdmissionRefusal? {
    guard let train = LoaderTrainVersion(year: year, month: month, week: week),
      let list = RevocationWireList(revocations ?? noRevocations)
    else { return .invalid }
    let pinned = root ?? self.root
    let admission = nativeImageExecutionAdmission(
      image, machine: machine, addressLimit: UInt64.max, finalized: false, requiresEntry: true,
      architectureBaselineSupported: true, trustedFeatures: features ?? self.features,
      processVScale: fixtureVScale, authorizedEntitlements: policy, currentTrain: train,
      revocations: list, at: at,
      signerContext: LoaderSignerContext(
        installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: false),
      finalizationEvidence: nil, scratch: scratch, authenticationWorkspace: workspace
    ) { presented in
      guard presented.count == pinned.count, !presented.isEmpty else { return nil }
      var index = 0
      while index < presented.count {
        if presented[index] != pinned[index] { return nil }
        index &+= 1
      }
      return signer
    }
    switch admission {
    case .admitted: return nil
    case .refused(let cause): return cause
    }
  }

  /// The pristine image with one bit changed at `offset`.
  func flipped(_ offset: Int) -> UnsafeRawBufferPointer {
    altered.copyMemory(from: pristine)
    altered[offset] ^= 1
    return UnsafeRawBufferPointer(altered)
  }
}

private func withJudge(
  _ context: inout CaseContext, behavior: StaticString,
  _ body: (inout Observations, inout Judge) -> Bool
) {
  let heap = HeapMark()
  // The capture grows on the same heap, so the case's own observations are
  // kept aside until its storage is returned and the heap compared.
  var checks = Observations()
  var imageBytes: UInt64 = 0
  var completed = false
  if var judge = Judge() {
    imageBytes = UInt64(judge.pristine.count)
    if checks.expect(
      judge.admit(judge.pristine) == nil, "the signed image is admitted under its pinned root")
    {
      completed = body(&checks, &judge)
    }
    judge.release()
  } else {
    checks.fail("the signed fixture image is a well-formed native image with its signing notes")
  }
  let returned = heap.restored
  context.capture.text("tarwin-loader-health\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  let outcome: StaticString
  if completed {
    outcome = checks.failureCount == 0 ? "completed-passed" : "completed-failed"
  } else {
    outcome = checks.failureCount == 0 ? "incomplete" : "failed-incomplete"
  }
  context.capture.text("loader-behavior")
  context.capture.byte(9)
  context.capture.text(behavior)
  context.capture.byte(9)
  context.capture.text(outcome)
  context.capture.byte(10)
  context.capture.text("end\ttarwin-loader-health\n")
  context.capture.note("signed image bytes", imageBytes)
  checks.report(&context)
  context.expect(returned, "the case returned the heap to its starting state")
}

// MARK: loader.image-integrity

private func imageIntegrity(_ context: inout Observations, _ judge: inout Judge) -> Bool {
  let entry = judge.codeOffset &+ Int(judge.inspected.entry &- judge.codeAddress)
  let chainBytes = Int(load(judge.pristine, judge.signature.lowerBound &+ 4, 4))
  context.expect(
    judge.admit(judge.flipped(judge.codeOffset)) == .signatureInvalid,
    "a changed byte of the executable segment is refused as an invalid signature")
  context.expect(
    judge.admit(judge.flipped(entry)) == .signatureInvalid,
    "a changed entry instruction is refused as an invalid signature")
  context.expect(
    judge.admit(judge.flipped(judge.signature.lowerBound &+ 8 &+ chainBytes)) == .signatureInvalid,
    "a changed Ed25519 signature is refused as an invalid signature")
  context.expect(
    judge.admit(judge.flipped(judge.signature.upperBound &- 1)) == .signatureInvalid,
    "a changed ML-DSA-65 signature is refused as an invalid signature")
  context.expect(
    judge.admit(judge.flipped(judge.identifier.lowerBound)) != nil,
    "a changed build identifier is refused")
  // An edited train note is a tampered image, never a train mismatch.
  let edited = judge.admit(judge.flipped(judge.train.lowerBound &+ 6))
  context.expect(
    edited == .signatureInvalid || edited == .invalid,
    "an edited train note is refused as tampering, not as another train")
  // One changed bit anywhere: positions spread over the whole file, with no
  // knowledge of what lies at each.
  var position = 0
  var refused = 0
  let positions = 24
  while position < positions {
    let offset = (judge.pristine.count / (2 &* positions)) &* (2 &* position &+ 1)
    if judge.admit(judge.flipped(offset)) != nil { refused &+= 1 }
    position &+= 1
  }
  context.expect(refused == positions, "one changed bit at any sampled position is refused")
  context.expect(
    judge.admit(UnsafeRawBufferPointer(rebasing: judge.pristine[0..<(judge.pristine.count &- 1)]))
      != nil,
    "an image missing its last byte is refused")
  // Trust is the pinned root and the signer class the installation accepts.
  let otherRoot = judge.storage.bytes(judge.root.count)
  otherRoot.copyMemory(from: judge.root)
  otherRoot[judge.root.count &- 1] ^= 1
  context.expect(
    judge.admit(judge.pristine, root: UnsafeRawBufferPointer(otherRoot)) == .signatureInvalid,
    "a chain whose root is not the pinned one is refused as an invalid signature")
  context.expect(
    judge.admit(judge.pristine, signer: .userPlatform) == .signatureInvalid,
    "a signer class the image's profile does not accept is refused")
  context.expect(
    judge.admit(judge.pristine) == nil, "the unchanged image is still admitted afterwards")
  return true
}

// MARK: loader.expiry-revocation

private func expiryAndRevocation(_ context: inout Observations, _ judge: inout Judge) -> Bool {
  context.expect(
    judge.admit(judge.pristine, year: 40, month: 1, week: 1) == .deliveryUnitExpired,
    "after the delivery unit's expiry train the image is refused as expired")
  context.expect(
    judge.admit(judge.pristine, at: 1_895_356_800) == .signatureInvalid,
    "after its certificates expire the signature is refused")
  context.expect(
    judge.admit(judge.pristine, at: 0) == .signatureInvalid,
    "before its certificates are valid the signature is refused")
  let identifier = UnsafeRawBufferPointer(rebasing: judge.pristine[judge.identifier])
  let revoking = judge.storage.bytes(20 &+ identifier.count)
  let revokingBytes = revocationList(revoking: identifier, into: revoking)
  context.expect(
    judge.admit(
      judge.pristine, revocations: UnsafeRawBufferPointer(rebasing: revoking[0..<revokingBytes]))
      == .signatureInvalid,
    "an image whose build identifier is revoked is refused")
  // A list that revokes some other build leaves this one admitted.
  revoking[20] ^= 1
  context.expect(
    judge.admit(
      judge.pristine, revocations: UnsafeRawBufferPointer(rebasing: revoking[0..<revokingBytes]))
      == nil,
    "a revocation of another build identifier does not refuse this image")
  context.expect(
    judge.admit(judge.pristine) == nil, "with no revocation the image is admitted again")
  return true
}

// MARK: loader.trust-state

/// The case's heap as a judgement's workspace; it can run dry.
private struct JudgementBlocks: ImageJudgementMemory {
  var live = 0
  var served = 0
  var dry = false

  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? {
    guard !dry else { return nil }
    live &+= 1
    served &+= 1
    return .allocate(byteCount: byteCount > 0 ? byteCount : 1, alignment: 16)
  }

  mutating func free(_ memory: UnsafeMutableRawBufferPointer) {
    live &-= 1
    memory.deallocate()
  }
}

private enum TrustAnswer { case admitted, refused, unknown }

/// The kernel's judgement of `file` as a process's executable.
private func executableAnswer(
  _ trust: borrowing KernelImageTrust, _ file: UnsafeRawBufferPointer,
  _ memory: inout JudgementBlocks
) -> TrustAnswer {
  switch trust.judgeExecutable(file, processVScale: fixtureVScale, finalization: nil, memory: &memory) {
  case .none: return .unknown
  case .some(.admitted): return .admitted
  case .some(.refused): return .refused
  }
}

/// One load of the catalog's image `name`, the way a process's load asks
/// for a framework: the image is judged against the trust state only when
/// the catalog has no answer of the current epoch, and `judged` counts
/// those judgements.
private func catalogLoad(
  _ catalog: inout ImageCatalog, _ trust: borrowing KernelImageTrust,
  name: UnsafeRawBufferPointer, nodes: UnsafeMutableBufferPointer<BlakeCv>,
  memory: inout JudgementBlocks, judged: inout Int
) -> TrustAnswer {
  switch catalog.open(module: name) {
  case .ready(let hold, _):
    _ = catalog.close(hold)
    return .admitted
  case .refused:
    return .refused
  case .judge(let hold, let work):
    judged &+= 1
    switch trust.judgeShared(work.file, finalization: nil, memory: &memory) {
    case .none:
      _ = catalog.abandon(hold)
      return .unknown
    case .some(.refused(let cause)):
      if case .refused = catalog.settle(hold, .refused(cause)) { return .refused }
      return .unknown
    case .some(.admitted(let image, let entitlements)):
      guard
        let built = work.built
          ?? buildCatalogImage(
            image, file: work.file, machine: fixtureMachine,
            storage: ImageCatalogStorage(pageNodes: nodes, exports: nil), token: 1)
      else {
        _ = catalog.abandon(hold)
        return .unknown
      }
      guard case .ready(let held, _) = catalog.settle(hold, .admitted(image, entitlements, built))
      else { return .unknown }
      _ = catalog.close(held)
      return .admitted
    }
  case .judging, .absent:
    return .unknown
  }
}

private func trustState(_ context: inout Observations, _ judge: inout Judge) -> Bool {
  let roots = judge.storage.values(ImageTrustRoot.self, 4)
  roots.initialize(repeating: ImageTrustRoot())
  let otherRoots = judge.storage.values(ImageTrustRoot.self, 4)
  otherRoots.initialize(repeating: ImageTrustRoot())
  let records = judge.storage.values(ImageCatalogRecord.self, 2)
  records.initialize(repeating: ImageCatalogRecord())
  guard let train = LoaderTrainVersion(year: 26, month: 11, week: 1),
    let need = imageCatalogRequirement(judge.inspected, file: judge.pristine, framework: false)
  else {
    context.expect(false, "the fixture has a train and one executable segment")
    return false
  }
  let nodes = judge.storage.values(BlakeCv.self, need.pageNodes)
  guard
    let store = ImageTrustStore(roots: roots, buckets: judge.storage.values(Int32.self, 4)),
    let otherStore = ImageTrustStore(
      roots: otherRoots, buckets: judge.storage.values(Int32.self, 4))
  else {
    context.expect(false, "a trust store is made over pinned storage")
    return false
  }
  guard var catalog = ImageCatalog(records: records, buckets: judge.storage.values(Int32.self, 2))
  else {
    context.expect(false, "a catalog is made over pinned storage")
    return false
  }
  guard
    var trust = KernelImageTrust(
      machine: fixtureMachine, addressLimit: UInt64.max, trustedFeatures: judge.features,
      architectureBaselineSupported: true, authorizedEntitlements: judge.policy,
      installationKind: .standard, train: train, revocations: judge.noRevocations,
      developerMode: false, now: fixtureInstant, store: store)
  else {
    context.expect(false, "the trust state takes a canonical empty revocation list")
    return false
  }
  guard
    var certified = KernelImageTrust(
      machine: fixtureMachine, addressLimit: UInt64.max, trustedFeatures: judge.features,
      architectureBaselineSupported: true, authorizedEntitlements: judge.policy,
      installationKind: .certified, train: train, revocations: judge.noRevocations,
      developerMode: false, now: fixtureInstant, store: otherStore)
  else {
    context.expect(false, "the trust state takes a canonical empty revocation list")
    return false
  }
  var memory = JudgementBlocks()
  let image = judge.pristine
  let root = judge.root

  // The trust store decides, by the class a root was enrolled as.
  context.expect(
    executableAnswer(trust, image, &memory) == .refused,
    "with no root enrolled the signed image is refused")
  var epoch = catalog.epoch
  context.expect(
    trust.enroll(root: root, as: .developer, advancing: &catalog) == .enrolled
      && catalog.epoch != epoch,
    "enrolling a root advances the catalog's epoch")
  context.expect(
    executableAnswer(trust, image, &memory) == .refused,
    "an image under a developer root is refused outside developer mode")
  epoch = catalog.epoch
  context.expect(
    trust.setDeveloperMode(true, advancing: &catalog) == .changed && catalog.epoch != epoch,
    "entering developer mode advances the epoch")
  context.expect(
    executableAnswer(trust, image, &memory) == .admitted,
    "in developer mode the image under a developer root is admitted")
  epoch = catalog.epoch
  context.expect(
    trust.setDeveloperMode(true, advancing: &catalog) == .unchanged && catalog.epoch == epoch,
    "a change that changes nothing leaves the epoch")
  context.expect(
    trust.setDeveloperMode(false, advancing: &catalog) == .changed
      && executableAnswer(trust, image, &memory) == .refused,
    "leaving developer mode refuses the image again")
  context.expect(
    trust.withdraw(root: root, advancing: &catalog) == .changed
      && trust.enroll(root: root, as: .tesseraRelease, advancing: &catalog) == .enrolled,
    "the root is withdrawn and enrolled as a release root")
  epoch = catalog.epoch
  context.expect(
    trust.enroll(root: root, as: .device, advancing: &catalog) == .duplicate
      && catalog.epoch == epoch,
    "a root enrolled already is not enrolled as another class")
  let before = memory.served
  context.expect(
    executableAnswer(trust, image, &memory) == .admitted,
    "under the release root the image is admitted")
  context.expect(
    memory.served == before &+ 1 && memory.live == 0,
    "a judgement takes its workspace in one block and returns it")
  context.expect(
    certified.enroll(root: root, as: .userPlatform, advancing: &catalog) == .invalid
      && executableAnswer(certified, image, &memory) == .refused,
    "a certified installation enrolls no user platform key")

  // Without memory nothing is said of the image.
  memory.dry = true
  context.expect(
    executableAnswer(trust, image, &memory) == .unknown,
    "a judgement without memory neither admits nor refuses")
  memory.dry = false

  // An answer stands for its epoch: loads through the catalog judge the
  // image once, and again only after a change that can change the answer.
  let nameBytes = judge.storage.bytes(3)
  nameBytes[0] = 0x4b
  nameBytes[1] = 0x69
  nameBytes[2] = 0x74
  let name = UnsafeRawBufferPointer(nameBytes)
  var judged = 0
  if case .inserted = catalog.insert(name: name, file: image) {
  } else {
    context.expect(false, "the image is installed in the catalog under a name")
  }
  context.expect(
    catalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .admitted && judged == 1,
    "the first load judges the image and admits it")
  context.expect(
    catalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .admitted && judged == 1,
    "a second load uses the answer and judges nothing")
  context.expect(
    trust.setTime(fixtureInstant &+ 1, advancing: &catalog) == .unchanged
      && catalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
        == .admitted && judged == 1,
    "a later time of the same day leaves the answer standing")
  memory.dry = true
  catalog.advanceEpoch()
  context.expect(
    catalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .unknown && judged == 2,
    "a judgement the kernel has no memory for records nothing against the image")
  memory.dry = false
  context.expect(
    catalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .admitted && judged == 3,
    "with memory again the image is judged and admitted")

  // The revocation list (section 25.3 rule 4).
  let identifier = UnsafeRawBufferPointer(rebasing: image[judge.identifier])
  let revoking = judge.storage.bytes(20 &+ identifier.count)
  let revokingBytes = revocationList(revoking: identifier, into: revoking)
  epoch = catalog.epoch
  context.expect(
    trust.install(
      revocations: UnsafeRawBufferPointer(rebasing: revoking[0..<revokingBytes]),
      advancing: &catalog) == .changed && catalog.epoch != epoch,
    "installing a revocation list advances the epoch")
  context.expect(
    catalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .refused && judged == 4,
    "the next load judges the image against the new list and refuses it")
  context.expect(
    catalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .refused && judged == 4,
    "the refusal stands without another judgement")
  context.expect(
    executableAnswer(trust, image, &memory) == .refused,
    "the revoked image is refused as an executable too")
  epoch = catalog.epoch
  context.expect(
    trust.install(revocations: judge.noRevocations, advancing: &catalog) == .refused
      && trust.install(
        revocations: UnsafeRawBufferPointer(rebasing: revoking[0..<3]), advancing: &catalog)
        == .refused && catalog.epoch == epoch,
    "a list that forgets a revocation, or is no list, is not installed")
  context.expect(
    catalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .refused && judged == 4,
    "a refused list changes no answer")

  // The clock.
  epoch = catalog.epoch
  context.expect(
    trust.setTime(fixtureInstant &+ 86_400, advancing: &catalog) == .changed
      && catalog.epoch != epoch,
    "another day advances the epoch")
  context.expect(
    catalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .refused && judged == 5,
    "the image is judged again on the new day")
  context.expect(catalog.validate(), "the catalog's records are consistent")
  context.expect(memory.live == 0, "every judgement returned its workspace")
  return true
}

// MARK: loader.train-target

private func trainAndTarget(_ context: inout Observations, _ judge: inout Judge) -> Bool {
  context.expect(
    judge.admit(judge.pristine, year: 26, month: 10, week: 1) == .builtForAnotherTrain,
    "an image built for a later train than the running one is refused")
  let reduced = judge.storage.bytes(512)
  let reducedBytes = featureSet(fixtureFeatures, without: fixtureLackedFeature, into: reduced)
  context.expect(
    judge.admit(
      judge.pristine, features: UnsafeRawBufferPointer(rebasing: reduced[0..<reducedBytes]))
      == .unsupportedCPUFeature,
    "a CPU missing one feature of the image's target is refused")
  let none = judge.storage.bytes(2)
  context.expect(
    judge.admit(judge.pristine, features: UnsafeRawBufferPointer(none)) == .unsupportedCPUFeature,
    "a CPU with none of the target's features is refused")
  context.expect(
    judge.admit(judge.pristine, machine: fixtureOtherMachines.0) == .invalid,
    "the image is refused as an image of the first other architecture")
  context.expect(
    judge.admit(judge.pristine, machine: fixtureOtherMachines.1) == .invalid,
    "the image is refused as an image of the second other architecture")
  // A signature failure outranks every later cause.
  context.expect(
    judge.admit(judge.flipped(judge.codeOffset), year: 40, month: 1, week: 1) == .signatureInvalid,
    "a tampered image past its expiry train is refused for its signature")
  context.expect(
    judge.admit(judge.flipped(judge.codeOffset), year: 26, month: 10, week: 1)
      == .signatureInvalid,
    "a tampered image on an earlier train is refused for its signature")
  return true
}

// MARK: loader.page-integrity

private func pageIntegrity(_ context: inout Observations, _ judge: inout Judge) -> Bool {
  guard let capacity = NativePageIndex.capacity(fileBytes: judge.pristine.count) else {
    context.fail("the image has a page index capacity")
    return false
  }
  let nodes = judge.storage.values(BlakeCv.self, capacity)
  guard
    let index = NativePageIndex(file: judge.pristine, image: judge.inspected, storage: nodes),
    let segment = NativeExecutableSegment(
      file: judge.pristine, image: judge.inspected, programHeader: judge.codeHeader, index: index)
  else {
    context.fail("the page index of the admitted image matches its signed build identifier")
    return false
  }
  let page = Int(segment.pageSize)
  let frame = judge.storage.values(UInt8.self, page)
  let proof = judge.storage.bytes(16384)
  let otherProof = judge.storage.bytes(16384)
  let pristine = judge.pristine
  /// Reads the file page behind `rva` into the frame, as the pager would.
  func fill(_ rva: UInt64) -> Bool {
    guard let offset = segment.fileOffset(pageRVA: rva) else { return false }
    var at = 0
    while at < page {
      let source = Int(offset) &+ at
      frame[at] = source < pristine.count ? pristine[source] : 0
      at &+= 1
    }
    return true
  }
  func witnesses(_ rva: UInt64, _ into: UnsafeMutableRawBufferPointer) -> UnsafeBufferPointer<UInt8>? {
    guard let count = segment.witnesses(pageRVA: rva, nodes: UnsafeBufferPointer(nodes), into: into)
    else { return nil }
    return UnsafeBufferPointer(
      start: into.baseAddress?.assumingMemoryBound(to: UInt8.self), count: count)
  }

  // Every page of the executable segment: verified as stored, refused with
  // one changed bit. A refusal is judged on a state of its own so one page's
  // tampering does not hide the next page's outcome.
  var state = NativeCodeFaultState()
  var pages: UInt64 = 0
  var verified: UInt64 = 0
  var refused: UInt64 = 0
  var tailsZero = true
  var rva = segment.rva
  while segment.fileOffset(pageRVA: rva) != nil {
    pages &+= 1
    if fill(rva), let proofBytes = witnesses(rva, proof) {
      let outcome = state.prepare(
        segment: segment, pageRVA: rva, frame: frame, witnesses: proofBytes)
      if outcome == .prepared { verified &+= 1 }
      let valid = Int(min(segment.pageSize, segment.fileBytes &- (rva &- segment.rva)))
      var at = valid
      while at < page {
        if frame[at] != 0 { tailsZero = false }
        at &+= 1
      }
      _ = fill(rva)
      frame[Int(pages &* 977) % valid] ^= 0x10
      var other = NativeCodeFaultState()
      if other.prepare(segment: segment, pageRVA: rva, frame: frame, witnesses: proofBytes)
        == .invalidated(.codeSignatureInvalid), other.invalid
      {
        refused &+= 1
      }
    }
    rva &+= segment.pageSize
  }
  context.expect(pages > 0 && verified == pages, "every stored page of the segment verifies at page-in")
  context.expect(tailsZero, "bytes of a page past the segment's file extent are zeroed")
  context.expect(
    refused == pages, "every page with one changed bit is refused as an invalid code signature")
  context.expect(
    !state.invalid, "verifying every page as stored leaves the image valid")
  context.expect(
    segment.fileOffset(pageRVA: rva) == nil
      && segment.witnesses(pageRVA: rva, nodes: UnsafeBufferPointer(nodes), into: proof) == nil,
    "a page past the executable file extent is not code of this image")
  context.expect(
    segment.fileOffset(pageRVA: segment.rva &+ 1) == nil,
    "an address that is not a page boundary names no page")

  let first = segment.rva
  guard fill(first), let firstProof = witnesses(first, proof) else {
    context.fail("the first page has a proof")
    return false
  }
  // The stored bytes of one page under another page's proof.
  if pages > 1, let secondProof = witnesses(first &+ segment.pageSize, otherProof) {
    var other = NativeCodeFaultState()
    context.expect(
      other.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: secondProof)
        != .prepared,
      "a page is refused under another page's proof")
    _ = fill(first &+ segment.pageSize)
    var another = NativeCodeFaultState()
    context.expect(
      another.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: firstProof)
        != .prepared,
      "another page's bytes are refused at this page's address")
  }
  _ = fill(first)
  var shortened = NativeCodeFaultState()
  context.expect(
    shortened.prepare(
      segment: segment, pageRVA: first, frame: frame,
      witnesses: UnsafeBufferPointer(rebasing: firstProof[0..<(firstProof.count &- 1)]))
      != .prepared,
    "a truncated proof is refused")
  // Padding beyond the segment's file bytes is covered too.
  let valid = Int(min(segment.pageSize, segment.fileBytes))
  if valid < page {
    _ = fill(first)
    frame[page &- 1] ^= 0x80
    var padding = NativeCodeFaultState()
    context.expect(
      padding.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: firstProof)
        == .invalidated(.codeSignatureInvalid),
      "a changed byte in the page's padding is refused")
  }
  // Tampering after load: the image is invalid from then on.
  _ = fill(first)
  frame[0] ^= 1
  context.expect(
    state.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: firstProof)
      == .invalidated(.codeSignatureInvalid),
    "a page changed after the image was loaded is refused as an invalid code signature")
  _ = fill(first)
  context.expect(
    state.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: firstProof)
      == .alreadyInvalid && state.invalid,
    "after one invalid page the image stays invalid, even for a page as stored")
  return true
}

// MARK: loader.relocations

/// The eight-table loader-record directory holding one RELR anchor and
/// bitmap and two authenticated records. Returns its byte count.
private func relocationDirectory(
  into section: UnsafeMutableRawBufferPointer, anchor: UInt64, bitmap: UInt64,
  firstSlot: UInt64, firstTag: UInt32, secondSlot: UInt64, secondTag: UInt32
) -> Int {
  let total = 144 &+ 16 &+ 24 &+ 4
  store(0x3144_4c54, 4, section, 0)
  store(1, 2, section, 4)
  store(8, 2, section, 6)
  store(UInt64(total), 4, section, 8)
  store(0, 4, section, 12)
  var start = 144
  var table = 0
  while table < 8 {
    var length = 0
    var count = 0
    switch table {
    case 0:
      length = 16
      count = 2
    case 1:
      length = 24
      count = 2
    case 6:
      length = 4
      count = 1
    default: break
    }
    store(UInt64(start), 4, section, 16 &+ table &* 16)
    store(UInt64(length), 4, section, 20 &+ table &* 16)
    store(UInt64(count), 4, section, 24 &+ table &* 16)
    store(0, 4, section, 28 &+ table &* 16)
    start &+= length
    table &+= 1
  }
  store(anchor, 8, section, 144)
  store(bitmap, 8, section, 152)
  store(firstSlot, 8, section, 160)
  store(UInt64(firstTag), 4, section, 168)
  store(secondSlot, 8, section, 172)
  store(UInt64(secondTag), 4, section, 180)
  store(0, 4, section, 184)
  return total
}

private func relocations(_ context: inout CaseContext) {
  let heap = HeapMark()
  var storage = Storage()
  let section = storage.bytes(256)
  let memory = storage.bytes(4096)
  let signingScratch = storage.bytes(64)
  let imageBase: UInt64 = 0x0000_0040_0000_0000
  // Type tags of two function types, as the image format computes them.
  let firstTag: UInt32 = 0xd441_5060
  let secondTag: UInt32 = 0xd8d1_d4c7
  // RELR: an anchor at 0x100, then a bitmap selecting the second and fourth
  // of the slots after it.
  let sectionBytes = relocationDirectory(
    into: section, anchor: 0x100, bitmap: (0b1010 << 1) | 1,
    firstSlot: 0x200, firstTag: firstTag, secondSlot: 0x208, secondTag: secondTag)
  let records = UnsafeRawBufferPointer(rebasing: section[0..<sectionBytes])
  func stage() {
    var index = 0
    while index < memory.count {
      memory[index] = 0
      index &+= 1
    }
    var slot = 0x100
    while slot < 0x128 {
      store(UInt64(0x1000 &+ slot), 8, memory, slot)
      slot &+= 8
    }
    store(0x4010, 8, memory, 0x200)
    store(0x4010, 8, memory, 0x208)
  }
  func stored(_ slot: Int) -> UInt64 { load(UnsafeRawBufferPointer(memory), slot, 8) }

  var relative = false
  var authenticated = false
  var checks = Observations()
  if let directory = inspectLoaderRecords(records, addressLimit: UInt64.max),
    directory[.relative].count != 0, directory[.authenticated].count != 0
  {
    stage()
    relative =
      applyRelativeRelocations(directory, section: records, memory: memory, imageBase: imageBase)
      && stored(0x100) == imageBase &+ 0x1100 && stored(0x110) == imageBase &+ 0x1110
      && stored(0x120) == imageBase &+ 0x1120
    checks.expect(
      relative, "relative relocations add the image base to the anchor and each selected slot")
    checks.expect(
      stored(0x108) == 0x1108 && stored(0x118) == 0x1118 && stored(0x200) == 0x4010
        && stored(0x208) == 0x4010,
      "slots the bitmap does not select keep their words")
    // A slot whose rebased word would wrap refuses the image before any
    // write.
    stage()
    store(UInt64.max &- 1, 8, memory, 0x120)
    checks.expect(
      !applyRelativeRelocations(directory, section: records, memory: memory, imageBase: imageBase)
        && stored(0x100) == 0x1100 && stored(0x110) == 0x1110,
      "a relative slot that would wrap is refused with nothing written")
    stage()
    checks.expect(
      !applyRelativeRelocations(
        directory, section: records, memory: memory, imageBase: imageBase &+ 4)
        || stored(0x100) == imageBase &+ 4 &+ 0x1100,
      "a relative pass either refuses a base or adds exactly that base")

    stage()
    #if arch(arm64)
      checks.expect(
        guestPointerKeysPresent() != 0, "the processor implements pointer authentication")
      // Storage form: each slot holds its target signed with the process
      // instruction key under the slot's own address and type tag.
      var signer = MachineKeySigner()
      let signed = unsafe applyArmAuthenticatedRelocations(
        directory, section: records, memory: memory, imageBase: imageBase,
        scratch: signingScratch, signer: &signer)
      let target = imageBase &+ 0x4010
      let firstModifier = (imageBase &+ 0x200) | UInt64(firstTag & 0xffff) << 48
      let secondModifier = (imageBase &+ 0x208) | UInt64(secondTag & 0xffff) << 48
      authenticated =
        signed && signer.signatures == 2 && stored(0x200) != target && stored(0x208) != target
        && guestPointerAuthenticate(stored(0x200), firstModifier) == target
        && guestPointerAuthenticate(stored(0x208), secondModifier) == target
      checks.expect(
        authenticated,
        "each authenticated slot holds its rebased target signed under its address and type tag")
      checks.expect(
        stored(0x200) != stored(0x208),
        "the same target at another address and tag is another signed word")
      checks.expect(
        guestPointerAuthenticate(stored(0x200), secondModifier) != target,
        "a signed slot does not authenticate under another slot's modifier")
      checks.expect(stored(0x100) == 0x1100, "the authenticated pass leaves relative slots alone")
      // An unsigned code pointer is never installed on aarch64.
      stage()
      checks.expect(
        !applyPlainAuthenticatedRelocations(
          directory, section: records, memory: memory, imageBase: imageBase,
          machine: ElfMachine.aarch64) && stored(0x200) == 0x4010,
        "the unsigned form refuses a nonempty table on aarch64 with nothing written")
    #else
      #if arch(x86_64)
        let machine = ElfMachine.x64
      #else
        let machine = ElfMachine.rv64
      #endif
      authenticated =
        applyPlainAuthenticatedRelocations(
          directory, section: records, memory: memory, imageBase: imageBase, machine: machine)
        && stored(0x200) == imageBase &+ 0x4010 && stored(0x208) == imageBase &+ 0x4010
      checks.expect(
        authenticated, "each authenticated slot holds its rebased target after tag validation")
      checks.expect(stored(0x100) == 0x1100, "the authenticated pass leaves relative slots alone")
    #endif

    // A record whose type tag is not a function tag is refused: by the
    // directory inspection, and by the application if handed the bytes.
    let untaggedBytes = relocationDirectory(
      into: section, anchor: 0x100, bitmap: (0b1010 << 1) | 1,
      firstSlot: 0x200, firstTag: firstTag, secondSlot: 0x208, secondTag: 0)
    let untagged = UnsafeRawBufferPointer(rebasing: section[0..<untaggedBytes])
    checks.expect(
      inspectLoaderRecords(untagged, addressLimit: UInt64.max) == nil,
      "a directory with an untagged authenticated record is refused")
    stage()
    #if arch(arm64)
      var unused = MachineKeySigner()
      checks.expect(
        !(unsafe applyArmAuthenticatedRelocations(
          directory, section: untagged, memory: memory, imageBase: imageBase,
          scratch: signingScratch, signer: &unused)) && unused.signatures == 0
          && stored(0x200) == 0x4010 && stored(0x208) == 0x4010,
        "an untagged authenticated record is refused with nothing signed or written")
    #else
      checks.expect(
        !applyPlainAuthenticatedRelocations(
          directory, section: untagged, memory: memory, imageBase: imageBase, machine: machine)
          && stored(0x200) == 0x4010 && stored(0x208) == 0x4010,
        "an untagged authenticated record is refused with nothing written")
    #endif
  } else {
    checks.fail("a directory with both relocation tables nonempty is accepted")
  }
  _ = signingScratch
  storage.release()
  let returned = heap.restored

  // The capture the controller scores: one row per §7.3 kind, written only
  // for an application observed above on a nonempty table.
  context.capture.text("tarwin-loader-relocation-coverage\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  context.capture.text("loader-relocation\trelative\t")
  context.capture.text(relative ? "nonempty-relr-decoded-image-base-added" : "not-applied")
  context.capture.byte(10)
  context.capture.text("loader-relocation\tauthenticated-relative\t")
  #if arch(arm64)
    context.capture.text(
      authenticated ? "nonempty-type-tag-validated-image-base-added-storage-signed" : "not-applied")
  #else
    context.capture.text(
      authenticated ? "nonempty-type-tag-validated-image-base-added" : "not-applied")
  #endif
  context.capture.byte(10)
  context.capture.text("end\ttarwin-loader-relocation-coverage\n")
  if !relative || !authenticated { context.markFailed() }
  checks.report(&context)
  context.expect(returned, "the case returned the heap to its starting state")
}

func loaderCases() -> [GuestCase] {
  [
    GuestCase("loader.relocations") { context in relocations(&context) },
    GuestCase("loader.image-integrity") { context in
      withJudge(&context, behavior: "image-integrity", imageIntegrity)
    },
    GuestCase("loader.page-integrity") { context in
      withJudge(&context, behavior: "page-integrity", pageIntegrity)
    },
    GuestCase("loader.expiry-revocation") { context in
      withJudge(&context, behavior: "expiry-revocation", expiryAndRevocation)
    },
    GuestCase("loader.train-target") { context in
      withJudge(&context, behavior: "train-target", trainAndTarget)
    },
    GuestCase("loader.trust-state") { context in
      withJudge(&context, behavior: "trust-state", trustState)
    },
  ]
}
