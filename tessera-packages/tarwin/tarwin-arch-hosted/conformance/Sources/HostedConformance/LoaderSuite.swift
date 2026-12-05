import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinSecurity

// The section 34.1 Loader and code signing suite executed on the hosted
// machine: the kernel's own TarwinLoader admission, page-in verification
// and relocation machinery driven over a signed aarch64 process image on
// the machine's virtual CPUs. The image is the signed initial process of
// the loader's interoperability boot set, carried as a fixture the way the
// native execution carries it; the trust pin is captured from the image's
// own cryptographically verified chain, the way enrollment pins a root
// out of band. The hosted machine's pointer-signing mechanism stands in
// for the process instruction key of section 7.3's storage form, exactly
// as PACIA does on aarch64 hardware.

/// The instant the fixture was signed for and the train it belongs to.
/// Certificates and delivery units are timeful evidence, so every
/// admission is evaluated at this fixed instant: the case proves the
/// loader's judgement, never the wall clock.
private let loaderFixtureInstant: Int64 = 1_795_243_200

/// The CPU features the fixture's target names, one of them to withhold,
/// and the two machines the fixture is not.
private let loaderFixtureFeatures: [String] =
  "bti crc dotprod fcma flagm flagm2 fp16 frintts jscvt lse lse2 pauth rcpc rcpc2 rdm sb ssbs"
  .split(separator: " ").map(String.init)
private let loaderFixtureLackedFeature = "pauth"
private let loaderFixtureVScale: UInt8? = 1

private func loaderFeatureSetWire(_ names: [String]) -> [UInt8] {
  var bytes = [UInt8(truncatingIfNeeded: names.count), UInt8(truncatingIfNeeded: names.count >> 8)]
  for name in names {
    let utf8 = Array(name.utf8)
    bytes.append(UInt8(truncatingIfNeeded: utf8.count))
    bytes.append(UInt8(truncatingIfNeeded: utf8.count >> 8))
    bytes.append(contentsOf: utf8)
  }
  return bytes
}

private func loaderFeatureSetOmitting(_ omitted: String) -> [UInt8] {
  loaderFeatureSetWire(loaderFixtureFeatures.filter { $0 != omitted })
}

/// A revocation list for the fixture's train naming exactly the given
/// build identifiers (section 25.3 rule 4's wire form).
private func loaderRevocationWire(identifiers: [[UInt8]] = []) -> [UInt8] {
  var bytes: [UInt8] = [0x54, 0x52, 0x56, 0x31, 26, 11, 1, 0]
  for value in [UInt32(identifiers.count), 0, 0] {
    for shift in stride(from: 0, through: 24, by: 8) {
      bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
    }
  }
  for identifier in identifiers { bytes.append(contentsOf: identifier) }
  return bytes
}

private func archiveWordLE(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<width { value |= UInt64(bytes[at + i]) << UInt64(i * 8) }
  return value
}

/// The signed initial process of the interoperability boot set the fixture
/// archive carries, extracted by the archive's own index format. The archive
/// is a byte-for-byte copy of the loader package's signed W0/W1
/// interoperability fixture (`tarwin-loader/w0/Tests/TarwinW0Tests/InteropW1/TEST-ONLY.TIR`),
/// duplicated as a resource because SwiftPM resources cannot cross package
/// boundaries and a hosted capture must carry the exact bytes it judges.
private func loaderFixtureImageBytes() -> [UInt8]? {
  guard let url = Bundle.module.url(forResource: "loader-test-only", withExtension: "tir"),
    let archive = try? [UInt8](Data(contentsOf: url)), archive.count >= 24
  else { return nil }
  var position = Int(archiveWordLE(archive, 16, 8))
  let count = Int(archiveWordLE(archive, 8, 4))
  for _ in 0..<count {
    guard position < archive.count else { return nil }
    let length = Int(archive[position])
    position += 1
    guard length < 128, position + length + 57 <= archive.count else { return nil }
    let path = Array(archive[position..<(position + length)])
    position += length
    let offset = Int(archiveWordLE(archive, position, 8))
    let size = Int(archiveWordLE(archive, position + 16, 8))
    let compression = archive[position + 24]
    if path == Array("tessera.init".utf8) {
      guard compression == 0, offset >= 0, size >= 0, size <= archive.count - offset
      else { return nil }
      return Array(archive[offset..<(offset + size)])
    }
    position += 57
  }
  return nil
}

private func loaderLE(_ buffer: UnsafeRawBufferPointer, _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for byte in 0..<width { value |= UInt64(buffer[at &+ byte]) << UInt64(byte &* 8) }
  return value
}

/// Allocation owner for the judge's exactly sized workspaces. Keeping the
/// arena outside the judge's initialization state lets a failable initializer
/// size and allocate every buffer without calling instance methods before all
/// stored properties exist; failed construction returns the arena normally.
private final class LoaderAllocationArena {
  private var blocks: [UnsafeMutableRawBufferPointer] = []

  func block(_ count: Int) -> UnsafeMutableRawBufferPointer {
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(count, 1), alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    blocks.append(memory)
    return UnsafeMutableRawBufferPointer(rebasing: memory[0..<count])
  }

  func values<T>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let raw = block(count &* MemoryLayout<T>.stride)
    return UnsafeMutableBufferPointer(
      start: raw.baseAddress?.bindMemory(to: T.self, capacity: count), count: count)
  }

  deinit {
    for memory in blocks { memory.deallocate() }
  }
}

/// The out-of-band root pin. Keeping the pin in a tiny reference cell lets
/// the otherwise value-shaped judge record the first cryptographically
/// verified root from inside admission without making every admission a
/// mutation of the judge.
private final class LoaderRootPin {
  var root: [UInt8]?
}

/// Everything one admission needs besides the image under judgement, built
/// from the pristine image the way a device holds evidence that predates
/// any tampering. Buffers are individually allocated so no workspace ever
/// overlaps the image, the feature set or the policy, as the production
/// admission requires.
private struct HostedLoaderJudge {
  let pristine: [UInt8]
  let inspected: InspectedImage
  let identifier: Range<Int>
  let signature: Range<Int>
  let train: Range<Int>
  let codeHeader: Int
  let codeOffset: Int
  let codeAddress: UInt64
  let featureWire: [UInt8]
  let policy: [UInt8]
  let noRevocations: [UInt8]

  private let allocations: LoaderAllocationArena
  private let rootPin: LoaderRootPin
  let signingMessage: UnsafeMutableRawBufferPointer
  let ed25519LeafCertificate: UnsafeMutableRawBufferPointer
  let mldsa65LeafCertificate: UnsafeMutableRawBufferPointer
  let rootCertificate: UnsafeMutableRawBufferPointer
  let ed25519LeafSubject: UnsafeMutableRawBufferPointer
  let mldsa65LeafSubject: UnsafeMutableRawBufferPointer
  let chainWorkA: UnsafeMutableRawBufferPointer
  let chainWorkB: UnsafeMutableRawBufferPointer
  let mldsaWork: UnsafeMutableBufferPointer<Int32>
  let identityScratch: UnsafeMutableBufferPointer<BlakeCv>
  let scratch: UnsafeMutableBufferPointer<BlakeCv>

  /// The root certificate the first verified chain presented, pinned the
  /// way enrollment pins it out of band: the chain's own cryptographic
  /// verification is what makes these the right bytes.
  var pinnedRoot: [UInt8]? { rootPin.root }

  init?() {
    guard let bytes = loaderFixtureImageBytes() else { return nil }
    pristine = bytes
    let parsed: InspectedImage? = bytes.withUnsafeBytes { buffer in
      inspectELF(
        buffer, target: ElfMachine.aarch64, addressLimit: UInt64.max, finalized: false,
        requiresEntry: true)
    }
    guard let inspected = parsed,
      let identifier = inspected.notes.buildID,
      let signature = inspected.notes.signature,
      let train = inspected.notes.train,
      let entitlements = inspected.notes.entitlements
    else { return nil }
    self.inspected = inspected
    self.identifier = identifier
    self.signature = signature
    self.train = train
    var found = -1
    var header = inspected.programHeaders.lowerBound
    bytes.withUnsafeBytes { buffer in
      while header &+ 56 <= inspected.programHeaders.upperBound {
        if loaderLE(buffer, header, 4) == 1, loaderLE(buffer, header &+ 4, 4) == 5 {
          found = header
          break
        }
        header &+= 56
      }
    }
    guard found >= 0 else { return nil }
    codeHeader = found
    codeOffset = bytes.withUnsafeBytes { Int(loaderLE($0, found &+ 8, 8)) }
    codeAddress = bytes.withUnsafeBytes { loaderLE($0, found &+ 16, 8) }
    policy = Array(bytes[entitlements])
    featureWire = loaderFeatureSetWire(loaderFixtureFeatures)
    noRevocations = loaderRevocationWire()
    let allocationArena = LoaderAllocationArena()
    allocations = allocationArena
    rootPin = LoaderRootPin()

    let sizing: (NativeImageAuthenticationBufferSizes?, Int?) = bytes.withUnsafeBytes { buffer in
      (
        nativeImageAuthenticationBufferSizes(buffer, image: inspected),
        signingInspectionScratchCount(
          buffer, machine: ElfMachine.aarch64, addressLimit: UInt64.max,
          finalized: false, requiresEntry: true)
      )
    }
    guard let sizes = sizing.0, let scratchCount = sizing.1 else { return nil }
    signingMessage = allocationArena.block(sizes.signingMessageBytes)
    ed25519LeafCertificate = allocationArena.block(sizes.ed25519LeafCertificateBytes)
    mldsa65LeafCertificate = allocationArena.block(sizes.mldsa65LeafCertificateBytes)
    rootCertificate = allocationArena.block(sizes.rootCertificateBytes)
    ed25519LeafSubject = allocationArena.block(sizes.ed25519LeafSubjectBytes)
    mldsa65LeafSubject = allocationArena.block(sizes.mldsa65LeafSubjectBytes)
    chainWorkA = allocationArena.block(sizes.chainWorkBytes)
    chainWorkB = allocationArena.block(sizes.chainWorkBytes)
    mldsaWork = allocationArena.values(Int32.self, 2048)
    identityScratch = allocationArena.values(BlakeCv.self, 54)
    scratch = allocationArena.values(BlakeCv.self, scratchCount)
  }

  /// Complete execution admission of `image`, the way process start runs
  /// it. A chain is anchored only when its root certificate is byte for
  /// byte the pinned one; `capture` instead records the presented root,
  /// used exactly once to establish the pin from the verified chain.
  func admit(
    _ image: [UInt8], machine: UInt16 = ElfMachine.aarch64,
    features: [UInt8]? = nil, revocations: [UInt8]? = nil,
    root: [UInt8]? = nil, capture: Bool = false,
    year: UInt8 = 26, month: UInt8 = 11, week: UInt8 = 1,
    at: Int64 = loaderFixtureInstant,
    signer: LoaderSignerClass = .tesseraRelease
  ) -> LoaderAdmissionRefusal? {
    guard let train = LoaderTrainVersion(year: year, month: month, week: week) else {
      return .invalid
    }
    let revocationBytes = revocations ?? noRevocations
    let featureBytes = features ?? featureWire
    var refusal: LoaderAdmissionRefusal?? = nil
    image.withUnsafeBytes { imageBuffer in
      featureBytes.withUnsafeBytes { featureBuffer in
        policy.withUnsafeBytes { policyBuffer in
          revocationBytes.withUnsafeBytes { revocationBuffer in
            guard let list = RevocationWireList(revocationBuffer) else {
              refusal = .some(.invalid)
              return
            }
            let workspace = NativeImageAuthenticationWorkspace(
              signingMessage: signingMessage, identityScratch: identityScratch,
              ed25519LeafCertificate: ed25519LeafCertificate,
              mldsa65LeafCertificate: mldsa65LeafCertificate,
              rootCertificate: rootCertificate,
              ed25519LeafSubject: ed25519LeafSubject,
              mldsa65LeafSubject: mldsa65LeafSubject,
              chainWorkA: chainWorkA, chainWorkB: chainWorkB,
              mldsaWork: mldsaWork)
            let admission = nativeImageExecutionAdmission(
              imageBuffer, machine: machine, addressLimit: UInt64.max, finalized: false,
              requiresEntry: true, architectureBaselineSupported: true,
              trustedFeatures: featureBuffer, processVScale: loaderFixtureVScale,
              authorizedEntitlements: policyBuffer, currentTrain: train,
              revocations: list, at: at,
              signerContext: LoaderSignerContext(
                installationKind: .certified, deviceKeyIsThisDevice: true,
                developerMode: false),
              finalizationEvidence: nil, scratch: scratch,
              authenticationWorkspace: workspace
            ) { presented in
              if capture {
                self.rootPin.root = Array(presented)
                return signer
              }
              guard let pin = root ?? self.pinnedRoot, presented.count == pin.count,
                !presented.isEmpty
              else { return nil }
              for index in 0..<presented.count where presented[index] != pin[index] {
                return nil
              }
              return signer
            }
            switch admission {
            case .admitted: refusal = .some(nil)
            case .refused(let cause): refusal = .some(cause)
            }
          }
        }
      }
    }
    return refusal ?? .invalid
  }

  /// The pristine image with one bit changed at `offset`.
  func flipped(_ offset: Int) -> [UInt8] {
    var altered = pristine
    altered[offset] ^= 1
    return altered
  }

  /// Establishes the trust pin from the pristine image's verified chain.
  /// False when the pristine image is not admitted under it: the fixture
  /// itself is broken, so every outcome of the case is not verified.
  func establishPin() -> Bool {
    guard admit(pristine, capture: true) == nil, pinnedRoot != nil else { return false }
    return admit(pristine) == nil
  }
}

// MARK: - outcome rows

private func loaderVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

private final class LoaderObservations {
  private(set) var rows: [String] = []
  private(set) var failures = 0

  func expect(_ holds: Bool, _ name: String) {
    rows.append("loader-check\t\(name)\t\(holds ? "pass" : "fail")")
    if !holds { failures += 1 }
  }

  func fail(_ name: String) {
    rows.append("loader-check\t\(name)\tfail")
    failures += 1
  }
}

/// Runs one admission-level loader case inside the machine's first virtual
/// CPU and shapes its outcome: the behavior row uses the exact acceptance
/// vocabulary, while the check rows are the case's observations.
private func runLoaderAdmissionCase(
  _ context: HostedCaseContext, key: String, behavior: String,
  _ body: (HostedLoaderJudge, LoaderObservations) -> Bool
) -> HostedCaseOutcome {
  var completed = false
  var failures = 0
  var rows: [String] = []
  var entered = false
  var usable = true
  _ = context.onCPU(0, {
    entered = true
    guard let judge = HostedLoaderJudge() else {
      usable = false
      return
    }
    let checks = LoaderObservations()
    if judge.establishPin() {
      completed = body(judge, checks)
    } else {
      checks.fail("the signed fixture image is admitted under its pinned root")
    }
    failures = checks.failures
    rows = checks.rows
  })
  guard entered else {
    return .notVerified("the hosted machine refused to enter its first virtual CPU")
  }
  guard usable else {
    return .notVerified("the signed loader fixture is not a well-formed native image")
  }
  let outcome: String
  if completed {
    outcome = failures == 0 ? "completed-passed" : "completed-failed"
  } else {
    outcome = failures == 0 ? "incomplete" : "failed-incomplete"
  }
  let behaviorRow = "loader-behavior\t\(behavior)\t\(outcome)"
  let evidence = rows + [behaviorRow]
  if outcome == "completed-passed" {
    return .passed("the production loader admission held the \(behavior) boundary", rows: evidence)
  }
  if outcome == "incomplete" {
    return .notVerified("the \(key) case did not complete its judgement sequence")
  }
  return .failed("the production loader admission violated the \(behavior) boundary", rows: evidence)
}

// MARK: - loader.image-integrity

private func loaderImageIntegrityBody(_ judge: HostedLoaderJudge, _ checks: LoaderObservations)
  -> Bool
{
  let chainBytes = judge.pristine.withUnsafeBytes {
    Int(loaderLE($0, judge.signature.lowerBound &+ 4, 4))
  }
  let entry = judge.codeOffset &+ Int(judge.inspected.entry &- judge.codeAddress)
  checks.expect(
    judge.admit(judge.flipped(judge.codeOffset)) == .signatureInvalid,
    "code-segment-tamper-refused")
  checks.expect(
    judge.admit(judge.flipped(entry)) == .signatureInvalid,
    "entry-instruction-tamper-refused")
  checks.expect(
    judge.admit(judge.flipped(judge.signature.lowerBound &+ 8 &+ chainBytes)) == .signatureInvalid,
    "ed25519-signature-tamper-refused")
  checks.expect(
    judge.admit(judge.flipped(judge.signature.upperBound &- 1)) == .signatureInvalid,
    "mldsa65-signature-tamper-refused")
  checks.expect(
    judge.admit(judge.flipped(judge.identifier.lowerBound)) != nil,
    "build-identifier-tamper-refused")
  let edited = judge.admit(judge.flipped(judge.train.lowerBound &+ 6))
  checks.expect(
    edited == .signatureInvalid || edited == .invalid,
    "train-note-tamper-is-tampering-not-another-train")
  var refused = 0
  let positions = 24
  for position in 0..<positions {
    let offset = (judge.pristine.count / (2 &* positions)) &* (2 &* position &+ 1)
    if judge.admit(judge.flipped(offset)) != nil { refused &+= 1 }
  }
  checks.expect(refused == positions, "one-changed-bit-anywhere-refused")
  checks.expect(
    judge.admit(Array(judge.pristine.dropLast())) != nil,
    "truncated-image-refused")
  guard let pin = judge.pinnedRoot else {
    checks.fail("pinned-root-established")
    return false
  }
  var otherRoot = pin
  otherRoot[otherRoot.count - 1] ^= 1
  checks.expect(
    judge.admit(judge.pristine, root: otherRoot) == .signatureInvalid,
    "unpinned-root-refused")
  checks.expect(
    judge.admit(judge.pristine, signer: .userPlatform) == .signatureInvalid,
    "unaccepted-signer-class-refused")
  checks.expect(
    judge.admit(judge.pristine) == nil,
    "pristine-image-still-admitted")
  return true
}

// MARK: - loader.expiry-revocation

private func loaderExpiryRevocationBody(_ judge: HostedLoaderJudge, _ checks: LoaderObservations)
  -> Bool
{
  checks.expect(
    judge.admit(judge.pristine, year: 40, month: 1, week: 1) == .deliveryUnitExpired,
    "expired-delivery-unit-refused")
  checks.expect(
    judge.admit(judge.pristine, at: 1_895_356_800) == .signatureInvalid,
    "expired-certificates-refused")
  checks.expect(
    judge.admit(judge.pristine, at: 0) == .signatureInvalid,
    "not-yet-valid-certificates-refused")
  let identifier = Array(judge.pristine[judge.identifier])
  let revoking = loaderRevocationWire(identifiers: [identifier])
  checks.expect(
    judge.admit(judge.pristine, revocations: revoking) == .signatureInvalid,
    "revoked-build-identifier-refused")
  var other = identifier
  other[0] ^= 1
  checks.expect(
    judge.admit(judge.pristine, revocations: loaderRevocationWire(identifiers: [other])) == nil,
    "other-build-revocation-admitted")
  checks.expect(
    judge.admit(judge.pristine) == nil,
    "unrevoked-image-admitted-again")
  return true
}

// MARK: - loader.train-target

private func loaderTrainTargetBody(_ judge: HostedLoaderJudge, _ checks: LoaderObservations)
  -> Bool {
  checks.expect(
    judge.admit(judge.pristine, year: 26, month: 10, week: 1) == .builtForAnotherTrain,
    "later-train-image-refused")
  checks.expect(
    judge.admit(judge.pristine, features: loaderFeatureSetOmitting(loaderFixtureLackedFeature))
      == .unsupportedCPUFeature,
    "missing-cpu-feature-refused")
  checks.expect(
    judge.admit(judge.pristine, features: loaderFeatureSetWire([])) == .unsupportedCPUFeature,
    "featureless-cpu-refused")
  checks.expect(
    judge.admit(judge.pristine, machine: ElfMachine.x64) == .invalid,
    "x64-machine-refused")
  checks.expect(
    judge.admit(judge.pristine, machine: ElfMachine.rv64) == .invalid,
    "rv64-machine-refused")
  checks.expect(
    judge.admit(judge.flipped(judge.codeOffset), year: 40, month: 1, week: 1) == .signatureInvalid,
    "tampered-past-expiry-is-signature-invalid")
  checks.expect(
    judge.admit(judge.flipped(judge.codeOffset), year: 26, month: 10, week: 1)
      == .signatureInvalid,
    "tampered-earlier-train-is-signature-invalid")
  return true
}

// MARK: - case constructors

func makeLoaderImageIntegrityCase() -> HostedCase {
  HostedCase(
    key: "loader.image-integrity", suite: HostedSuiteName.loader,
    title: "production signature admission over the tampered-image matrix on a hosted CPU"
  ) { context in
    runLoaderAdmissionCase(context, key: "loader.image-integrity", behavior: "image-integrity") {
      judge, checks in
      loaderImageIntegrityBody(judge, checks)
    }
  }
}

func makeLoaderExpiryRevocationCase() -> HostedCase {
  HostedCase(
    key: "loader.expiry-revocation", suite: HostedSuiteName.loader,
    title: "production expiry and revocation admission on a hosted CPU"
  ) { context in
    runLoaderAdmissionCase(
      context, key: "loader.expiry-revocation", behavior: "expiry-revocation"
    ) { judge, checks in
      loaderExpiryRevocationBody(judge, checks)
    }
  }
}

func makeLoaderTrainTargetCase() -> HostedCase {
  HostedCase(
    key: "loader.train-target", suite: HostedSuiteName.loader,
    title: "production train and target admission on a hosted CPU"
  ) { context in
    runLoaderAdmissionCase(context, key: "loader.train-target", behavior: "train-target") {
      judge, checks in
      loaderTrainTargetBody(judge, checks)
    }
  }
}

// MARK: - loader.page-integrity

/// Raw allocated storage one case body owns; `release` returns all of it.
private final class LoaderCaseStorage {
  private var blocks: [UnsafeMutableRawBufferPointer] = []

  func bytes(_ count: Int) -> UnsafeMutableRawBufferPointer {
    let block = UnsafeMutableRawBufferPointer.allocate(byteCount: max(count, 1), alignment: 64)
    block.initializeMemory(as: UInt8.self, repeating: 0)
    blocks.append(block)
    return UnsafeMutableRawBufferPointer(rebasing: block[0..<count])
  }

  func values<T>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let raw = bytes(count &* MemoryLayout<T>.stride)
    return UnsafeMutableBufferPointer(
      start: raw.baseAddress?.bindMemory(to: T.self, capacity: count), count: count)
  }

  func release() {
    for block in blocks { block.deallocate() }
    blocks.removeAll()
  }
}

private func loaderPageIntegrityBody(
  _ judge: HostedLoaderJudge, _ checks: LoaderObservations, _ storage: LoaderCaseStorage
) -> Bool {
  guard let capacity = NativePageIndex.capacity(fileBytes: judge.pristine.count) else {
    checks.fail("page-index-capacity")
    return false
  }
  let nodes = storage.values(BlakeCv.self, capacity)
  let built = judge.pristine.withUnsafeBytes { file -> (NativePageIndex?, NativeExecutableSegment?) in
    guard let index = NativePageIndex(file: file, image: judge.inspected, storage: nodes)
    else { return (nil, nil) }
    return (
      index,
      NativeExecutableSegment(
        file: file, image: judge.inspected, programHeader: judge.codeHeader, index: index)
    )
  }
  guard let index = built.0, let segment = built.1 else {
    checks.fail("page-index-matches-signed-build-identifier")
    return false
  }
  _ = index
  let page = Int(segment.pageSize)
  let frame = storage.values(UInt8.self, page)
  let proof = storage.bytes(16384)
  let otherProof = storage.bytes(16384)
  let pristine = judge.pristine

  func fill(_ rva: UInt64) -> Bool {
    guard let offset = segment.fileOffset(pageRVA: rva) else { return false }
    for at in 0..<page {
      let source = Int(offset) &+ at
      frame[at] = source < pristine.count ? pristine[source] : 0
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
  // one changed bit. A refusal is judged on a state of its own so one
  // page's tampering does not hide the next page's outcome.
  var state = NativeCodeFaultState()
  var pages: UInt64 = 0
  var verified: UInt64 = 0
  var refused: UInt64 = 0
  var tailsZero = true
  var rva = segment.rva
  while segment.fileOffset(pageRVA: rva) != nil {
    pages &+= 1
    if fill(rva), let proofBytes = witnesses(rva, proof) {
      if state.prepare(segment: segment, pageRVA: rva, frame: frame, witnesses: proofBytes)
        == .prepared
      { verified &+= 1 }
      let valid = Int(min(segment.pageSize, segment.fileBytes &- (rva &- segment.rva)))
      for at in valid..<page where frame[at] != 0 { tailsZero = false }
      _ = fill(rva)
      frame[Int(pages &* 977) % valid] ^= 0x10
      var other = NativeCodeFaultState()
      if other.prepare(segment: segment, pageRVA: rva, frame: frame, witnesses: proofBytes)
        == .invalidated(.codeSignatureInvalid), other.invalid
      { refused &+= 1 }
    }
    rva &+= segment.pageSize
  }
  checks.expect(pages > 0 && verified == pages, "every-stored-page-verifies")
  checks.expect(tailsZero, "page-tails-past-file-extent-zeroed")
  checks.expect(refused == pages, "one-changed-bit-per-page-refused")
  checks.expect(!state.invalid, "stored-pages-leave-image-valid")
  checks.expect(
    segment.fileOffset(pageRVA: rva) == nil
      && segment.witnesses(pageRVA: rva, nodes: UnsafeBufferPointer(nodes), into: proof) == nil,
    "page-past-file-extent-not-code")
  checks.expect(
    segment.fileOffset(pageRVA: segment.rva &+ 1) == nil,
    "unaligned-address-names-no-page")

  let first = segment.rva
  guard fill(first), let firstProof = witnesses(first, proof) else {
    checks.fail("first-page-proof")
    return false
  }
  if pages > 1, let secondProof = witnesses(first &+ segment.pageSize, otherProof) {
    var other = NativeCodeFaultState()
    checks.expect(
      other.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: secondProof)
        != .prepared,
      "page-under-other-proof-refused")
    _ = fill(first &+ segment.pageSize)
    var another = NativeCodeFaultState()
    checks.expect(
      another.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: firstProof)
        != .prepared,
      "other-pages-bytes-at-this-address-refused")
  }
  _ = fill(first)
  var shortened = NativeCodeFaultState()
  checks.expect(
    shortened.prepare(
      segment: segment, pageRVA: first, frame: frame,
      witnesses: UnsafeBufferPointer(rebasing: firstProof[0..<(firstProof.count &- 1)]))
      != .prepared,
    "truncated-proof-refused")
  let valid = Int(min(segment.pageSize, segment.fileBytes))
  if valid < page {
    _ = fill(first)
    frame[page &- 1] ^= 0x80
    var padding = NativeCodeFaultState()
    checks.expect(
      padding.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: firstProof)
        == .invalidated(.codeSignatureInvalid),
      "padding-byte-tamper-refused")
  }
  // Tampering after load: the image is invalid from then on.
  _ = fill(first)
  frame[0] ^= 1
  checks.expect(
    state.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: firstProof)
      == .invalidated(.codeSignatureInvalid),
    "after-load-tamper-invalidates-image")
  _ = fill(first)
  checks.expect(
    state.prepare(segment: segment, pageRVA: first, frame: frame, witnesses: firstProof)
      == .alreadyInvalid && state.invalid,
    "invalid-image-stays-invalid")
  return true
}

func makeLoaderPageIntegrityCase() -> HostedCase {
  HostedCase(
    key: "loader.page-integrity", suite: HostedSuiteName.loader,
    title: "production page-in verification over stored and tampered frames on a hosted CPU"
  ) { context in
    runLoaderAdmissionCase(context, key: "loader.page-integrity", behavior: "page-integrity") {
      judge, checks in
      let storage = LoaderCaseStorage()
      defer { storage.release() }
      return loaderPageIntegrityBody(judge, checks, storage)
    }
  }
}

// MARK: - loader.trust-state

/// The case's heap as a judgement's workspace; it can run dry.
private struct LoaderJudgementBlocks: ImageJudgementMemory {
  var live = 0
  var served = 0
  var dry = false

  mutating func allocate(byteCount: Int) -> UnsafeMutableRawBufferPointer? {
    guard !dry else { return nil }
    live &+= 1
    served &+= 1
    return .allocate(byteCount: max(byteCount, 1), alignment: 16)
  }

  mutating func free(_ memory: UnsafeMutableRawBufferPointer) {
    live &-= 1
    memory.deallocate()
  }
}

private enum LoaderTrustAnswer { case admitted, refused, unknown }

/// The kernel's judgement of `file` as a process's executable.
private func loaderExecutableAnswer(
  _ trust: borrowing KernelImageTrust, _ file: UnsafeRawBufferPointer,
  _ memory: inout LoaderJudgementBlocks
) -> LoaderTrustAnswer {
  switch trust.judgeExecutable(file, processVScale: loaderFixtureVScale, finalization: nil, memory: &memory) {
  case .none: return .unknown
  case .some(.admitted): return .admitted
  case .some(.refused): return .refused
  }
}

/// One load of the catalog's image `name`, the way a process's load asks
/// for a framework: the image is judged against the trust state only when
/// the catalog has no answer of the current epoch, and `judged` counts
/// those judgements.
private func loaderCatalogLoad(
  _ catalog: inout ImageCatalog, _ trust: borrowing KernelImageTrust,
  name: UnsafeRawBufferPointer, nodes: UnsafeMutableBufferPointer<BlakeCv>,
  memory: inout LoaderJudgementBlocks, judged: inout Int
) -> LoaderTrustAnswer {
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
            image, file: work.file, machine: ElfMachine.aarch64,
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

private func loaderCopy(
  _ bytes: [UInt8], into storage: LoaderCaseStorage
) -> UnsafeRawBufferPointer {
  let copy = storage.bytes(bytes.count)
  bytes.withUnsafeBytes { copy.copyMemory(from: $0) }
  return UnsafeRawBufferPointer(copy)
}

private func loaderTrustStateBody(
  _ judge: HostedLoaderJudge, _ checks: LoaderObservations, _ storage: LoaderCaseStorage
) -> Bool {
  guard let pinnedRoot = judge.pinnedRoot else {
    checks.fail("pinned-root-established")
    return false
  }
  // The trust and catalog states pin what they are given. The admission
  // judge properly keeps Swift arrays for one call at a time; this case
  // therefore copies the image, root, feature set, entitlement policy and
  // revocation members into storage whose lifetime is the state lifetime.
  let image = loaderCopy(judge.pristine, into: storage)
  let root = loaderCopy(pinnedRoot, into: storage)
  let features = loaderCopy(judge.featureWire, into: storage)
  let policy = loaderCopy(judge.policy, into: storage)
  let noRevocations = loaderCopy(judge.noRevocations, into: storage)

  let roots = storage.values(ImageTrustRoot.self, 4)
  roots.initialize(repeating: ImageTrustRoot())
  let otherRoots = storage.values(ImageTrustRoot.self, 4)
  otherRoots.initialize(repeating: ImageTrustRoot())
  let records = storage.values(ImageCatalogRecord.self, 2)
  records.initialize(repeating: ImageCatalogRecord())
  guard let train = LoaderTrainVersion(year: 26, month: 11, week: 1),
    let need = imageCatalogRequirement(judge.inspected, file: image, framework: false)
  else {
    checks.expect(false, "the fixture has a train and one executable segment")
    return false
  }
  let nodes = storage.values(BlakeCv.self, need.pageNodes)
  guard
    let store = ImageTrustStore(roots: roots, buckets: storage.values(Int32.self, 4)),
    let otherStore = ImageTrustStore(
      roots: otherRoots, buckets: storage.values(Int32.self, 4))
  else {
    checks.expect(false, "a trust store is made over pinned storage")
    return false
  }
  guard var catalog = ImageCatalog(records: records, buckets: storage.values(Int32.self, 2))
  else {
    checks.expect(false, "a catalog is made over pinned storage")
    return false
  }
  guard
    var trust = KernelImageTrust(
      machine: ElfMachine.aarch64, addressLimit: UInt64.max, trustedFeatures: features,
      architectureBaselineSupported: true, authorizedEntitlements: policy,
      installationKind: .standard, train: train, revocations: noRevocations,
      developerMode: false, now: loaderFixtureInstant, store: store)
  else {
    checks.expect(false, "the trust state takes a canonical empty revocation list")
    return false
  }
  guard
    var certified = KernelImageTrust(
      machine: ElfMachine.aarch64, addressLimit: UInt64.max, trustedFeatures: features,
      architectureBaselineSupported: true, authorizedEntitlements: policy,
      installationKind: .certified, train: train, revocations: noRevocations,
      developerMode: false, now: loaderFixtureInstant, store: otherStore)
  else {
    checks.expect(false, "the certified trust state takes a canonical empty revocation list")
    return false
  }
  var memory = LoaderJudgementBlocks()

  // The trust store decides, by the class a root was enrolled as.
  checks.expect(
    loaderExecutableAnswer(trust, image, &memory) == .refused,
    "with no root enrolled the signed image is refused")
  var epoch = catalog.epoch
  checks.expect(
    trust.enroll(root: root, as: .developer, advancing: &catalog) == .enrolled
      && catalog.epoch != epoch,
    "enrolling a root advances the catalog's epoch")
  checks.expect(
    loaderExecutableAnswer(trust, image, &memory) == .refused,
    "an image under a developer root is refused outside developer mode")
  epoch = catalog.epoch
  checks.expect(
    trust.setDeveloperMode(true, advancing: &catalog) == .changed && catalog.epoch != epoch,
    "entering developer mode advances the epoch")
  checks.expect(
    loaderExecutableAnswer(trust, image, &memory) == .admitted,
    "in developer mode the image under a developer root is admitted")
  epoch = catalog.epoch
  checks.expect(
    trust.setDeveloperMode(true, advancing: &catalog) == .unchanged && catalog.epoch == epoch,
    "a change that changes nothing leaves the epoch")
  checks.expect(
    trust.setDeveloperMode(false, advancing: &catalog) == .changed
      && loaderExecutableAnswer(trust, image, &memory) == .refused,
    "leaving developer mode refuses the image again")
  checks.expect(
    trust.withdraw(root: root, advancing: &catalog) == .changed
      && trust.enroll(root: root, as: .tesseraRelease, advancing: &catalog) == .enrolled,
    "the root is withdrawn and enrolled as a release root")
  epoch = catalog.epoch
  checks.expect(
    trust.enroll(root: root, as: .device, advancing: &catalog) == .duplicate
      && catalog.epoch == epoch,
    "a root enrolled already is not enrolled as another class")
  let before = memory.served
  checks.expect(
    loaderExecutableAnswer(trust, image, &memory) == .admitted,
    "under the release root the image is admitted")
  checks.expect(
    memory.served == before &+ 1 && memory.live == 0,
    "a judgement takes its workspace in one block and returns it")
  checks.expect(
    certified.enroll(root: root, as: .userPlatform, advancing: &catalog) == .invalid
      && loaderExecutableAnswer(certified, image, &memory) == .refused,
    "a certified installation enrolls no user platform key")

  // Without memory nothing is said of the image.
  memory.dry = true
  checks.expect(
    loaderExecutableAnswer(trust, image, &memory) == .unknown,
    "a judgement without memory neither admits nor refuses")
  memory.dry = false

  // An answer stands for its epoch: loads through the catalog judge the
  // image once, and again only after a change that can change the answer.
  let nameBytes = storage.bytes(3)
  nameBytes[0] = 0x4b
  nameBytes[1] = 0x69
  nameBytes[2] = 0x74
  let name = UnsafeRawBufferPointer(nameBytes)
  var judged = 0
  if case .inserted = catalog.insert(name: name, file: image) {
  } else {
    checks.expect(false, "the image is installed in the catalog under a name")
  }
  checks.expect(
    loaderCatalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .admitted && judged == 1,
    "the first load judges the image and admits it")
  checks.expect(
    loaderCatalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .admitted && judged == 1,
    "a second load uses the answer and judges nothing")
  checks.expect(
    trust.setTime(loaderFixtureInstant &+ 1, advancing: &catalog) == .unchanged
      && loaderCatalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
        == .admitted && judged == 1,
    "a later time of the same day leaves the answer standing")
  memory.dry = true
  catalog.advanceEpoch()
  checks.expect(
    loaderCatalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .unknown && judged == 2,
    "a judgement the kernel has no memory for records nothing against the image")
  memory.dry = false
  checks.expect(
    loaderCatalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .admitted && judged == 3,
    "with memory again the image is judged and admitted")

  // The revocation list (section 25.3 rule 4), pinned for as long as the
  // trust state holds its view of it.
  let identifier = Array(judge.pristine[judge.identifier])
  let revocationBytes = loaderRevocationWire(identifiers: [identifier])
  let revoking = storage.bytes(revocationBytes.count)
  revocationBytes.withUnsafeBytes { revoking.copyMemory(from: $0) }
  let revokingBuffer = UnsafeRawBufferPointer(revoking)
  epoch = catalog.epoch
  checks.expect(
    trust.install(revocations: revokingBuffer, advancing: &catalog) == .changed
      && catalog.epoch != epoch,
    "installing a revocation list advances the epoch")
  checks.expect(
    loaderCatalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .refused && judged == 4,
    "the next load judges the image against the new list and refuses it")
  checks.expect(
    loaderCatalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .refused && judged == 4,
    "the refusal stands without another judgement")
  checks.expect(
    loaderExecutableAnswer(trust, image, &memory) == .refused,
    "the revoked image is refused as an executable too")
  epoch = catalog.epoch
  checks.expect(
    trust.install(revocations: noRevocations, advancing: &catalog) == .refused
      && trust.install(
        revocations: UnsafeRawBufferPointer(rebasing: revokingBuffer[0..<3]), advancing: &catalog)
        == .refused && catalog.epoch == epoch,
    "a list that forgets a revocation, or is no list, is not installed")
  checks.expect(
    loaderCatalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .refused && judged == 4,
    "a refused list changes no answer")

  // The clock.
  epoch = catalog.epoch
  checks.expect(
    trust.setTime(loaderFixtureInstant &+ 86_400, advancing: &catalog) == .changed
      && catalog.epoch != epoch,
    "another day advances the epoch")
  checks.expect(
    loaderCatalogLoad(&catalog, trust, name: name, nodes: nodes, memory: &memory, judged: &judged)
      == .refused && judged == 5,
    "the image is judged again on the new day")
  checks.expect(catalog.validate(), "the catalog's records are consistent")
  checks.expect(memory.live == 0, "every judgement returned its workspace")
  return true
}

func makeLoaderTrustStateCase() -> HostedCase {
  HostedCase(
    key: "loader.trust-state", suite: HostedSuiteName.loader,
    title: "production image trust state and catalog epoch behavior on a hosted CPU"
  ) { context in
    runLoaderAdmissionCase(context, key: "loader.trust-state", behavior: "trust-state") {
      judge, checks in
      let storage = LoaderCaseStorage()
      defer { storage.release() }
      return loaderTrustStateBody(judge, checks, storage)
    }
  }
}

// MARK: - loader.relocations

private func loaderStoreLE(_ value: UInt64, _ width: Int, _ buffer: UnsafeMutableRawBufferPointer, _ at: Int) {
  for byte in 0..<width {
    buffer[at &+ byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte &* 8))
  }
}

/// The eight-table loader-record directory holding one RELR anchor and
/// bitmap and two authenticated records. Returns its byte count.
private func loaderRelocationDirectory(
  into section: UnsafeMutableRawBufferPointer, anchor: UInt64, bitmap: UInt64,
  firstSlot: UInt64, firstTag: UInt32, secondSlot: UInt64, secondTag: UInt32
) -> Int {
  let total = 144 &+ 16 &+ 24 &+ 4
  loaderStoreLE(0x3144_4c54, 4, section, 0)
  loaderStoreLE(1, 2, section, 4)
  loaderStoreLE(8, 2, section, 6)
  loaderStoreLE(UInt64(total), 4, section, 8)
  loaderStoreLE(0, 4, section, 12)
  var start = 144
  for table in 0..<8 {
    var length = 0
    var count = 0
    switch table {
    case 0: length = 16; count = 2
    case 1: length = 24; count = 2
    case 6: length = 4; count = 1
    default: break
    }
    loaderStoreLE(UInt64(start), 4, section, 16 &+ table &* 16)
    loaderStoreLE(UInt64(length), 4, section, 20 &+ table &* 16)
    loaderStoreLE(UInt64(count), 4, section, 24 &+ table &* 16)
    loaderStoreLE(0, 4, section, 28 &+ table &* 16)
    start &+= length
  }
  loaderStoreLE(anchor, 8, section, 144)
  loaderStoreLE(bitmap, 8, section, 152)
  loaderStoreLE(firstSlot, 8, section, 160)
  loaderStoreLE(UInt64(firstTag), 4, section, 168)
  loaderStoreLE(secondSlot, 8, section, 172)
  loaderStoreLE(UInt64(secondTag), 4, section, 180)
  loaderStoreLE(0, 4, section, 184)
  return total
}

/// The process instruction key of the hosted machine: every signature is
/// the machine's own signing mechanism, exactly as PACIA is on aarch64
/// hardware. Signing is valid only on a CPU of the machine, which the
/// case's execution already guarantees.
private struct HostedMachineKeySigner: StoragePointerSigner {
  let machine: HostedMachine
  var signatures = 0

  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? {
    signatures &+= 1
    return machine.signPointer(target, modifier: modifier, key: .instructionA)
  }
}

private func loaderRelocationsBody(
  _ machine: HostedMachine, _ checks: LoaderObservations, _ storage: LoaderCaseStorage
) -> (relative: Bool, authenticated: Bool) {
  let section = storage.bytes(256)
  let memory = storage.bytes(4096)
  let signingScratch = storage.bytes(64)
  let imageBase: UInt64 = 0x0000_0040_0000_0000
  let firstTag: UInt32 = 0xd441_5060
  let secondTag: UInt32 = 0xd8d1_d4c7
  // RELR: an anchor at 0x100, then a bitmap selecting the second and
  // fourth of the slots after it.
  let sectionBytes = loaderRelocationDirectory(
    into: section, anchor: 0x100, bitmap: (0b1010 << 1) | 1,
    firstSlot: 0x200, firstTag: firstTag, secondSlot: 0x208, secondTag: secondTag)
  let records = UnsafeRawBufferPointer(rebasing: section[0..<sectionBytes])
  func stage() {
    for index in 0..<memory.count { memory[index] = 0 }
    for slot in stride(from: 0x100, through: 0x120, by: 8) {
      loaderStoreLE(UInt64(0x1000 &+ slot), 8, memory, slot)
    }
    loaderStoreLE(0x4010, 8, memory, 0x200)
    loaderStoreLE(0x4010, 8, memory, 0x208)
  }
  func stored(_ slot: Int) -> UInt64 {
    loaderLE(UnsafeRawBufferPointer(memory), slot, 8)
  }

  var relative = false
  var authenticated = false
  guard let directory = inspectLoaderRecords(records, addressLimit: UInt64.max),
    directory[.relative].count != 0, directory[.authenticated].count != 0
  else {
    checks.fail("nonempty-both-tables-directory-accepted")
    return (false, false)
  }
  stage()
  relative =
    applyRelativeRelocations(directory, section: records, memory: memory, imageBase: imageBase)
    && stored(0x100) == imageBase &+ 0x1100 && stored(0x110) == imageBase &+ 0x1110
    && stored(0x120) == imageBase &+ 0x1120
  checks.expect(relative, "relr-anchor-and-selected-slots-rebased")
  checks.expect(
    stored(0x108) == 0x1108 && stored(0x118) == 0x1118 && stored(0x200) == 0x4010
      && stored(0x208) == 0x4010,
    "unselected-slots-untouched")
  stage()
  loaderStoreLE(UInt64.max &- 1, 8, memory, 0x120)
  checks.expect(
    !applyRelativeRelocations(directory, section: records, memory: memory, imageBase: imageBase)
      && stored(0x100) == 0x1100 && stored(0x110) == 0x1110,
    "wrapping-slot-refused-before-any-write")
  stage()
  checks.expect(
    !applyRelativeRelocations(
      directory, section: records, memory: memory, imageBase: imageBase &+ 4)
      || stored(0x100) == imageBase &+ 4 &+ 0x1100,
    "base-added-exactly-or-refused")

  // Storage form: each slot holds its target signed with the process
  // instruction key under the slot's own address and type tag, through the
  // hosted machine's signing mechanism.
  stage()
  var signer = HostedMachineKeySigner(machine: machine)
  let signed = unsafe applyArmAuthenticatedRelocations(
    directory, section: records, memory: memory, imageBase: imageBase,
    scratch: signingScratch, signer: &signer)
  let target = imageBase &+ 0x4010
  let firstModifier = ((imageBase &+ 0x200) & 0x0000_ffff_ffff_ffff) | UInt64(firstTag & 0xffff) << 48
  let secondModifier = ((imageBase &+ 0x208) & 0x0000_ffff_ffff_ffff) | UInt64(secondTag & 0xffff) << 48
  func authentic(_ slot: Int, _ modifier: UInt64) -> Bool {
    machine.authenticatePointer(stored(slot), modifier: modifier, key: .instructionA)
      == .success(target)
  }
  authenticated =
    signed && signer.signatures == 2 && stored(0x200) != target && stored(0x208) != target
    && authentic(0x200, firstModifier) && authentic(0x208, secondModifier)
  checks.expect(
    authenticated,
    "authenticated-slots-hold-rebased-target-signed-under-address-and-tag")
  checks.expect(
    stored(0x200) != stored(0x208),
    "same-target-elsewhere-is-another-signed-word")
  checks.expect(
    machine.authenticatePointer(stored(0x200), modifier: secondModifier, key: .instructionA)
      != .success(target),
    "signed-slot-refused-under-other-modifier")
  checks.expect(stored(0x100) == 0x1100, "authenticated-pass-leaves-relative-slots")

  // An unsigned code pointer is never installed on aarch64.
  stage()
  checks.expect(
    !applyPlainAuthenticatedRelocations(
      directory, section: records, memory: memory, imageBase: imageBase,
      machine: ElfMachine.aarch64) && stored(0x200) == 0x4010,
    "unsigned-form-refused-on-aarch64")

  // A record whose type tag is not a function tag is refused: by the
  // directory inspection, and by the application if handed the bytes.
  let untaggedBytes = loaderRelocationDirectory(
    into: section, anchor: 0x100, bitmap: (0b1010 << 1) | 1,
    firstSlot: 0x200, firstTag: firstTag, secondSlot: 0x208, secondTag: 0)
  let untagged = UnsafeRawBufferPointer(rebasing: section[0..<untaggedBytes])
  checks.expect(
    inspectLoaderRecords(untagged, addressLimit: UInt64.max) == nil,
    "untagged-directory-refused")
  stage()
  var unused = HostedMachineKeySigner(machine: machine)
  checks.expect(
    !(unsafe applyArmAuthenticatedRelocations(
      directory, section: untagged, memory: memory, imageBase: imageBase,
      scratch: signingScratch, signer: &unused)) && unused.signatures == 0
      && stored(0x200) == 0x4010 && stored(0x208) == 0x4010,
    "untagged-record-refused-with-nothing-signed-or-written")
  return (relative, authenticated)
}

func makeLoaderRelocationsCase() -> HostedCase {
  HostedCase(
    key: "loader.relocations", suite: HostedSuiteName.loader,
    title: "production relocation application of both kinds through the hosted signing mechanism"
  ) { context in
    var rows: [String] = []
    var checks = LoaderObservations()
    var outcome = (relative: false, authenticated: false)
    var entered = false
    var signingReady = false
    _ = context.onCPU(0, {
      entered = true
      // The process instruction key the storage form signs with: the hosted
      // machine's own signing mechanism, keyed as the kernel keys it.
      guard context.machine.setExecutionControls(.pointerSigning) else { return }
      var keys = HostedPointerKeys()
      keys.instructionA = HostedPointerKeyValue(low: 0x50aa_11bb_22cc_33dd, high: 0x64ee_55ff_0123_4567)
      guard context.machine.installPointerKeys(keys) else { return }
      signingReady = true
      let storage = LoaderCaseStorage()
      defer { storage.release() }
      let observations = LoaderObservations()
      outcome = loaderRelocationsBody(context.machine, observations, storage)
      checks = observations
    })
    guard entered else {
      return .notVerified("the hosted machine refused to enter its first virtual CPU")
    }
    guard signingReady else {
      return .notVerified("the hosted machine refused its pointer-signing keys")
    }
    rows = checks.rows
    let relativeRow =
      "loader-relocation\trelative\t"
      + (outcome.relative ? "nonempty-relr-decoded-image-base-added" : "not-applied")
    // The hosted loader is aarch64-flavoured: the authenticated kind is
    // validated and signed in storage form with the process instruction
    // key, never rebased plain.
    let authenticatedRow =
      "loader-relocation\tauthenticated-relative\t"
      + (outcome.authenticated
        ? "nonempty-type-tag-validated-image-base-added-storage-signed" : "not-applied")
    let evidence = rows + [relativeRow, authenticatedRow]
    if outcome.relative && outcome.authenticated && checks.failures == 0 {
      return .passed(
        "both relocation kinds applied exactly through production code on a hosted CPU",
        rows: evidence)
    }
    return .failed("the production relocation boundary was violated", rows: evidence)
  }
}
