import Tarboot
import TarwinImage
import TarwinImageLink
import TarwinLoader
import Testing

// Verification of the artifacts the producer tools write, through the exact
// consumer inspections the loader applies (decision IM-060): unsigned images
// are admitted by the unsigned-artifact inspection only, signed images only
// when their whole hybrid proof verifies, and the report's note contents are
// the metadata the link was given.

private let verificationTrain = KernelImageVersion(year: 26, month: 11, week: 1)

private func verifyKernelImage(
  architecture: KernelImageArchitecture = .aarch64, slots: Int = 64,
  role: ImageRole = .kernel, entitlements: [UInt8] = [91, 93], tlsDataBytes: Int = 0,
  extraSection: (name: String, flags: UInt64)? = nil, extraSectionAddress: UInt64? = nil,
  metadataSections: [(name: String, content: [UInt8])] = [], tirImportContent: [UInt8]? = nil
) throws -> [UInt8] {
  var link = StaticLink(architecture: architecture)
  link.relocatedSlots = slots
  link.tlsDataBytes = tlsDataBytes
  link.extraSection = extraSection
  link.extraSectionAddress = extraSectionAddress
  link.metadataSections = metadataSections
  link.tirImportContent = tirImportContent
  var metadata = KernelImageMetadata.baseline(
    architecture, buildTrain: verificationTrain, tirVersion: verificationTrain,
    expiryTrain: verificationTrain)!
  metadata.role = role
  metadata.entitlements = entitlements
  return try linkKernelImage(link.bytes(), architecture: architecture, metadata: metadata).bytes
}

/// Derive the same reservation geometry through tarboot's consumer-side
/// load cursor. Verification tests compare behavior across that boundary
/// instead of restating layout constants that a legitimate link may change.
private func tarbootMeasuredLoadGeometry(
  _ image: [UInt8], architecture: KernelImageArchitecture
) -> (bytes: UInt64, alignment: UInt64)? {
  image.withUnsafeBytes { raw in
    var scratch = BootBlake3Scratch()
    guard
      let inspected = Tarboot.inspectUnsignedELF(
        raw, target: architecture.machine, addressLimit: kernelImageByteLimit,
        finalized: false, requiresEntry: true, requiresLoaderRecords: true,
        scratch: &scratch),
      var cursor = Tarboot.ImageLoadCursor(
        inspected, file: raw, addressLimit: kernelImageByteLimit)
    else { return nil }
    var end: UInt64 = 0
    var alignment = architecture.pageBytes
    while let segment = cursor.next() {
      guard segment.memoryBytes <= UInt64.max - segment.virtualAddress else { return nil }
      end = max(end, segment.virtualAddress + segment.memoryBytes)
      alignment = max(alignment, segment.alignment)
    }
    let page = architecture.pageBytes
    guard end != 0, end <= UInt64.max - (page - 1) else { return nil }
    return ((end + page - 1) & ~(page - 1), alignment)
  }
}

private func finalizationTestEvidence(seed: UInt32 = 0x1000_0001) -> LoaderFinalizationEvidence {
  func cv(_ base: UInt32) -> BlakeCv {
    BlakeCv(
      w0: base, w1: base &+ 1, w2: base &+ 2, w3: base &+ 3,
      w4: base &+ 4, w5: base &+ 5, w6: base &+ 6, w7: base &+ 7)
  }
  return LoaderFinalizationEvidence(tvisaInput: cv(seed), libtirrtBuild: cv(seed &+ 0x40))
}

private func signedKernelImage() throws -> [UInt8] {
  let unsigned = try verifyKernelImage()
  let prepared = try prepareImageSignature(
    unsigned, architecture: .aarch64, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

/// Restamp note 7 of an unsigned test image as the kernel role and recompute
/// note 1 honestly. This constructs cross-role bytes for validation tests;
/// it never treats the producer's original role as evidence.
private func restampUnsignedImage(
  _ image: [UInt8], mutate: (inout [UInt8], Int, Int) -> Void
) -> [UInt8]? {
  func u16(_ at: Int) -> Int { Int(image[at]) | Int(image[at + 1]) << 8 }
  func u32(_ at: Int) -> Int {
    var value = 0
    for index in 0..<4 { value |= Int(image[at + index]) << (index * 8) }
    return value
  }
  func u64(_ at: Int) -> Int {
    var value = 0
    for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
    return value
  }
  guard image.count >= 64 else { return nil }
  let programsAt = u64(32)
  let programCount = u16(56)
  var noteProgram: Int?
  for index in 0..<programCount {
    let at = programsAt + index * 56
    guard at + 56 <= image.count else { return nil }
    if u32(at) == 4 { noteProgram = at }
  }
  guard let noteProgram else { return nil }
  let notesAt = u64(noteProgram + 8)
  let notesEnd = notesAt + u64(noteProgram + 32)
  guard notesAt >= 0, notesEnd <= image.count else { return nil }
  var position = notesAt
  var buildIDAt: Int?
  var profileAt: Int?
  while position < notesEnd {
    guard position + 12 <= notesEnd else { return nil }
    let nameBytes = u32(position)
    let descriptorBytes = u32(position + 4)
    let type = u32(position + 8)
    let descriptorAt = position + 12 + ((nameBytes + 3) & ~3)
    guard descriptorAt + descriptorBytes <= notesEnd else { return nil }
    if type == 1 { buildIDAt = descriptorAt }
    if type == 7 { profileAt = descriptorAt }
    position = descriptorAt + ((descriptorBytes + 3) & ~3)
  }
  guard position == notesEnd, let buildIDAt, let profileAt,
    buildIDAt + 32 <= image.count, profileAt + 2 <= image.count
  else { return nil }
  var output = image
  mutate(&output, buildIDAt, profileAt)
  for index in 0..<32 { output[buildIDAt + index] = 0 }
  var scratch = [BlakeCv](
    repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
  let root = output.withUnsafeBytes { bytes in
    scratch.withUnsafeMutableBufferPointer { buffer in
      unsignedBuildID(bytes, descriptor: buildIDAt..<(buildIDAt + 32), scratch: buffer)
    }
  }
  guard let root else { return nil }
  for (wordIndex, word) in [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
    .enumerated()
  {
    for byte in 0..<4 {
      output[buildIDAt + wordIndex * 4 + byte] = UInt8(truncatingIfNeeded: word >> (byte * 8))
    }
  }
  return output
}

/// Restamp note 7 of an unsigned test image as the kernel role and recompute
/// note 1 honestly. This constructs cross-role bytes for validation tests;
/// it never treats the producer's original role as evidence.
private func restampAsKernelRole(_ image: [UInt8]) -> [UInt8]? {
  restampUnsignedImage(image) { output, _, profileAt in
    output[profileAt] = 3
    output[profileAt + 1] = 4
  }
}

@Suite struct ImageVerificationTests {
  /// A linked unsigned kernel image verifies as an unsigned artifact, and
  /// the report carries the link's own trains, target, feature set and
  /// empty entitlement array.
  @Test func unsignedKernelImageVerifiesWithItsMetadata() throws {
    let image = try verifyKernelImage()
    let verification = try verifyImageArtifact(image, architecture: .aarch64)
    #expect(
      !verification.signed && verification.hasLoaderRecords && verification.loadSegments >= 2
        && verification.buildID.count == 32 && verification.entitlementCount == 0
        && verification.entitlementBytes == [91, 93]
        && verification.buildTrain == verificationTrain
        && verification.tirVersion == verificationTrain
        && verification.expiryTrain == verificationTrain
        && verification.target == "aarch64.base" && verification.featureCount > 1
        && verification.scalableVectors == .fixed(vscale: 1)
        && verification.profile == 3 && verification.kind == 4
        && verification.entry != 0)
  }

  /// The program-header census accounts for every header the linked kernel
  /// carries, split into the exact load protection classes and the RELRO and
  /// note descriptions of the Tessera profile.
  @Test func segmentCensusAccountsForEveryKernelProgramHeader() throws {
    let verification = try verifyImageArtifact(verifyKernelImage(), architecture: .aarch64)
    let census = verification.segmentCensus
    #expect(
      census.programHeaders == 6 && census.loads == verification.loadSegments
        && census.readExecuteLoads == 1 && census.readOnlyLoads == 1
        && census.readWriteLoads == 2 && census.otherProtectionLoads == 0
        && census.tlsDescriptions == 0 && census.relroDescriptions == 1
        && census.noteDescriptions == 1 && census.otherHeaders == 0)
  }

  /// Verification reports the exact measured reservation geometry: the
  /// complete zero-based image extent rounded to the target page, and the
  /// strictest load alignment. The empty first page and inter-segment gaps
  /// are part of that extent because placement reserves one contiguous image.
  @Test func verificationReportsMeasuredKernelPlacementGeometry() throws {
    let image = try verifyKernelImage()
    let expected = try #require(tarbootMeasuredLoadGeometry(image, architecture: .aarch64))
    let verification = try verifyImageArtifact(image, architecture: .aarch64)
    let geometry = try verifyKernelImagePlacementGeometry(image, architecture: .aarch64)
    #expect(
      verification.imageExtentBytes == expected.bytes
        && verification.strictestLoadAlignment == expected.alignment
        && geometry.bytes == expected.bytes
        && geometry.alignment == expected.alignment)
  }

  /// A stricter PT_LOAD alignment is authenticated image evidence, not a
  /// consumer hint. The reported geometry carries it into the same placement
  /// type the boot-options draw and kernel handoff validator use.
  @Test func placementGeometryCarriesTheStrictestLoadAlignment() throws {
    let image = try verifyKernelImage()
    func u16(_ at: Int) -> Int { Int(image[at]) | Int(image[at + 1]) << 8 }
    func u64(_ at: Int) -> Int {
      var value = 0
      for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
      return value
    }
    let firstLoad = u64(32) + 48
    let stricter = KernelImageArchitecture.aarch64.pageBytes * 2
    let mutated = try #require(
      restampUnsignedImage(image) { output, _, _ in
        for byte in 0..<8 {
          output[firstLoad + byte] = UInt8(truncatingIfNeeded: stricter >> (byte * 8))
        }
      })
    let geometry = try verifyKernelImagePlacementGeometry(mutated, architecture: .aarch64)
    let expected = try #require(tarbootMeasuredLoadGeometry(mutated, architecture: .aarch64))
    #expect(
      u16(56) > 0 && geometry.alignment == stricter
        && geometry.bytes == expected.bytes && expected.alignment == stricter)
  }

  /// The kernel inventory rejection is not limited to TLS: unwind machinery
  /// valid in another role remains foreign when note 7 is honestly restamped
  /// as the kernel role.
  @Test func kernelRoleRejectsUnwindMachineryEvenWithAnHonestBuildID() throws {
    let executable = try verifyKernelImage(
      role: .systemExecutable, extraSection: (".eh_frame", 2),
      extraSectionAddress: 2 * KernelImageArchitecture.aarch64.pageBytes + 128)
    let restamped = try #require(restampAsKernelRole(executable))
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(restamped, architecture: .aarch64, role: .kernel)
    }
  }

  /// Native binding storage is allocated RELRO machinery of other boot-set
  /// roles. It is outside IM-002's kernel inventory even when note 7 is
  /// honestly restamped and the build identifier recomputed.
  @Test func kernelRoleRejectsNativeBindingStorageEvenWithAnHonestBuildID() throws {
    let driver = try verifyKernelImage(
      role: .driver, tirImportContent: [UInt8](repeating: 0, count: 16))
    let restamped = try #require(restampAsKernelRole(driver))
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(restamped, architecture: .aarch64, role: .kernel)
    }
  }

  /// A TLS template is its own PT_TLS description, never a second load of
  /// the same bytes; the writable template's PT_LOAD remains the only load
  /// counted for it.
  @Test func tlsDescriptionIsCensusedBesideItsLoad() throws {
    let image = try verifyKernelImage(role: .driver, tlsDataBytes: 16)
    let verification = try verifyImageArtifact(image, architecture: .aarch64, role: .driver)
    let census = verification.segmentCensus
    #expect(
      census.programHeaders == 8 && census.loads == verification.loadSegments
        && census.readWriteLoads == 3 && census.tlsDescriptions == 1
        && census.relroDescriptions == 1 && census.noteDescriptions == 1)
  }

  /// A driver image honestly restamped as a kernel is still not kernel
  /// evidence when it carries TLS machinery. Verification applies the kernel
  /// role's section 7.5 narrowing itself instead of trusting note 7.
  @Test func kernelRoleRejectsTLSMachineryEvenWithAnHonestBuildID() throws {
    let driver = try verifyKernelImage(role: .driver, tlsDataBytes: 16)
    let restamped = try #require(restampAsKernelRole(driver))
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(restamped, architecture: .aarch64, role: .kernel)
    }
    let asDriver = try verifyKernelImage(role: .driver, tlsDataBytes: 16)
    let verification = try verifyImageArtifact(asDriver, architecture: .aarch64, role: .driver)
    #expect(verification.segmentCensus.tlsDescriptions == 1)
  }

  /// A signed image verifies only through the proof path: the report says
  /// signed, and verification is evidence of the whole hybrid proof, not of
  /// structure alone.
  @Test func signedKernelImageVerifiesAsSigned() throws {
    let image = try signedKernelImage()
    let verification = try verifyImageArtifact(image, architecture: .aarch64)
    #expect(verification.signed && verification.target == "aarch64.base")
  }

  /// Flipping one byte of a signed image's loaded content invalidates the
  /// recomputed build identifier: the structure still parses, so the
  /// evidence is the signature proof, never a malformed-image collapse.
  @Test func alteredSignedContentIsASignatureProofFailure() throws {
    var image = try signedKernelImage()
    // Corrupt one byte deep inside the first load segment's file extent:
    // signed content whose value the structure never parses, so the evidence
    // is the recomputed identifier's mismatch, never a malformed image.
    func u64at(_ at: Int) -> Int {
      var value = 0
      for index in 0..<8 { value |= Int(image[at + index]) << (index * 8) }
      return value
    }
    func u16at(_ at: Int) -> Int { Int(image[at]) | Int(image[at + 1]) << 8 }
    let programsAt = u64at(32)
    var corrupt: Int?
    for index in 0..<u16at(56) where corrupt == nil {
      let at = programsAt + index * 56
      if image[at] == 1, image[at + 1] == 0, image[at + 2] == 0, image[at + 3] == 0 {
        corrupt = u64at(at + 8) + u64at(at + 32) * 3 / 4
      }
    }
    let at = try #require(corrupt)
    image[at] ^= 1
    #expect(throws: ImageVerificationRejection.signatureProofInvalid) {
      try verifyImageArtifact(image, architecture: .aarch64)
    }
  }

  /// A tampered signature value is the same proof failure: no consumer could
  /// ever admit the artifact, and verification says exactly that.
  @Test func tamperedSignatureIsASignatureProofFailure() throws {
    var image = try signedKernelImage()
    image[image.count - 16] ^= 1
    #expect(throws: ImageVerificationRejection.signatureProofInvalid) {
      try verifyImageArtifact(image, architecture: .aarch64)
    }
  }

  /// Bytes that are neither a valid unsigned artifact nor a structurally
  /// valid signed image are not an image of the architecture at all.
  @Test func foreignBytesAreNotAnImage() throws {
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(
        [UInt8](repeating: 0x5a, count: 4096), architecture: .aarch64)
    }
    let image = try verifyKernelImage()
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(image, architecture: .x64)
    }
  }

  /// Verification can require the role the artifact must be: an image
  /// linked as a driver verifies as a driver but is exact refusal evidence
  /// when the kernel role is required.
  @Test func noteSevenMustBeTheRequiredRole() throws {
    let driver = try verifyKernelImage(role: .driver)
    let asDriver = try verifyImageArtifact(driver, architecture: .aarch64, role: .driver)
    #expect(asDriver.profile == 2 && asDriver.kind == 3)
    #expect(throws: ImageVerificationRejection.roleMismatch(profile: 2, kind: 3)) {
      try verifyImageArtifact(driver, architecture: .aarch64, role: .kernel)
    }
  }

  /// Finalization enlarges an unsigned artifact with note 6, recomputes the
  /// build identifier over exactly those bytes, and leaves the result
  /// self-describing: verification discovers finalization from the signed
  /// note inventory rather than a caller-supplied mode.
  @Test func finalizedKernelImageVerifiesWithItsEvidence() throws {
    let evidence = finalizationTestEvidence()
    let original = try verifyKernelImage()
    let originalVerification = try verifyImageArtifact(original, architecture: .aarch64)
    #expect(!originalVerification.finalized && originalVerification.finalizerTVISAHash == nil)

    let finalized = try finalizeNativeImage(
      original, architecture: .aarch64, evidence: evidence)
    let verification = try verifyImageArtifact(
      finalized, architecture: .aarch64, finalizationEvidence: evidence)
    #expect(
      verification.finalized && verification.buildID != originalVerification.buildID
        && verification.finalizerTVISAHash?.count == 32
        && verification.finalizerBuildHash?.count == 32
        && verification.target == originalVerification.target
        && verification.entry == originalVerification.entry)
    #expect(throws: ImageVerificationRejection.finalizationEvidenceWithoutNote) {
      try verifyImageArtifact(
        original, architecture: .aarch64, finalizationEvidence: evidence)
    }
    #expect(throws: ImageVerificationRejection.finalizationEvidenceMismatch) {
      try verifyImageArtifact(
        finalized, architecture: .aarch64,
        finalizationEvidence: finalizationTestEvidence(seed: 0x2000_0001))
    }
  }

  /// A signed finalized image remains proof evidence: the signature covers
  /// note 6 and the recomputed identifier, while verification still reports
  /// the finalizer hashes from the authenticated bytes.
  @Test func signedFinalizedKernelImageVerifiesAsSignedAndFinalized() throws {
    let evidence = finalizationTestEvidence()
    let finalized = try finalizeNativeImage(
      verifyKernelImage(), architecture: .aarch64, evidence: evidence)
    let prepared = try prepareImageSignature(
      finalized, architecture: .aarch64, chain: testChain().chain)
    let proof = testSignatures(prepared.message)
    let signed = try completeImageSignature(prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
    let verification = try verifyImageArtifact(
      signed, architecture: .aarch64, finalizationEvidence: evidence)
    #expect(
      verification.signed && verification.finalized
        && verification.finalizerTVISAHash != nil && verification.finalizerBuildHash != nil)
  }

  /// Finalization is ordered before signing and is not repeatable: applying
  /// it to its own output or to signed bytes is exact refusal evidence.
  @Test func finalizationRejectsRepeatAndSignedInputs() throws {
    let evidence = finalizationTestEvidence()
    let finalized = try finalizeNativeImage(
      verifyKernelImage(), architecture: .aarch64, evidence: evidence)
    #expect(throws: NativeImageFinalizationRejection.alreadyFinalized) {
      try finalizeNativeImage(finalized, architecture: .aarch64, evidence: evidence)
    }
    #expect(throws: NativeImageFinalizationRejection.signedImage) {
      try finalizeNativeImage(signedKernelImage(), architecture: .aarch64, evidence: evidence)
    }
  }

  /// Entitlement reporting counts the canonical array's entries exactly,
  /// including names carrying escaped or punctuation units.
  @Test func entitlementCountReadsTheCanonicalArray() throws {
    let entitlements = Array(
      "[\"com.example.alpha\",\"com.example.beta,gamma\",\"com.example.delta\\\\x\"]"
        .utf8)
    let image = try verifyKernelImage(entitlements: entitlements)
    let verification = try verifyImageArtifact(image, architecture: .aarch64)
    #expect(
      verification.entitlementCount == 3 && verification.entitlementBytes == entitlements)
  }
}
