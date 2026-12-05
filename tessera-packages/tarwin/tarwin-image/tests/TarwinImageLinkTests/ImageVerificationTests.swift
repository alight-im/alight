import TarwinImage
import TarwinImageLink
import Testing

// Verification of the artifacts the producer tools write, through the exact
// consumer inspections the loader applies (decision IM-060): unsigned images
// are admitted by the unsigned-artifact inspection only, signed images only
// when their whole hybrid proof verifies, and the report's note contents are
// the metadata the link was given.

private let verificationTrain = KernelImageVersion(year: 26, month: 11, week: 1)

private func verifyKernelImage(
  architecture: KernelImageArchitecture = .aarch64, slots: Int = 64,
  role: ImageRole = .kernel, entitlements: [UInt8] = [91, 93], tlsDataBytes: Int = 0
) throws -> [UInt8] {
  var link = StaticLink(architecture: architecture)
  link.relocatedSlots = slots
  link.tlsDataBytes = tlsDataBytes
  var metadata = KernelImageMetadata.baseline(
    architecture, buildTrain: verificationTrain, tirVersion: verificationTrain,
    expiryTrain: verificationTrain)!
  metadata.role = role
  metadata.entitlements = entitlements
  return try linkKernelImage(link.bytes(), architecture: architecture, metadata: metadata).bytes
}

private func signedKernelImage() throws -> [UInt8] {
  let unsigned = try verifyKernelImage()
  let prepared = try prepareImageSignature(
    unsigned, architecture: .aarch64, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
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
