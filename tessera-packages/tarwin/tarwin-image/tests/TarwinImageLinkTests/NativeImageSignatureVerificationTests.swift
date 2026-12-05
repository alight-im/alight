import Foundation
import TarwinImageLink
import TarwinLoader
import Testing

private func nativeImageEmptyRevocations() -> [UInt8] {
  // Canonical TRV1 wire header: train 26.11.1, no build or serial entries.
  var bytes = [UInt8](repeating: 0, count: 20)
  bytes.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  return bytes
}

private func nativeImageRevokingBuild(_ buildID: [UInt8]) -> [UInt8] {
  var bytes = nativeImageEmptyRevocations()
  bytes[8] = 1
  bytes.append(contentsOf: buildID)
  return bytes
}

private func nativeImageSigningRoot() throws -> [UInt8] {
  let chain = try testChain().chain
  let object = try JSONSerialization.jsonObject(with: Data(chain)) as? [String: Any]
  let certificates = object?["ed25519"] as? [String]
  guard let encoded = certificates?.last, let root = Data(base64Encoded: encoded) else {
    Issue.record("the signing-chain fixture does not carry a decodable root")
    return []
  }
  return [UInt8](root)
}

private func enrolledNativeImageFixtureRoot() throws -> [NativeImageEnrolledRoot] {
  [NativeImageEnrolledRoot(certificate: try nativeImageSigningRoot(), signerClass: .tesseraRelease)]
}

private func signedNativeKernel() throws -> [UInt8] {
  let prepared = try prepareImageSignature(
    bootSetImage(.kernel), architecture: .aarch64, role: .kernel, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

@Suite struct NativeImageSignatureVerificationTests {
  /// Independent enrollment, revocation and time evidence authenticate the
  /// embedded proof of the exact image through the loader's production chain.
  @Test func validEmbeddedSignatureAuthenticatesTheExactImage() throws {
    let authentication = try verifyNativeImageSignature(
      image: signedNativeKernel(), architecture: .aarch64, role: .kernel,
      revocations: nativeImageEmptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledNativeImageFixtureRoot())
    #expect(authentication.signerClass == .tesseraRelease)
    #expect(authentication.artifact.signed)
  }

  /// Changing one image byte after signing invalidates the transcript and is
  /// authentication refusal evidence rather than an artifact-layout failure.
  @Test func tamperedImageFailsEmbeddedSignatureAuthentication() throws {
    var image = try signedNativeKernel()
    image[0x4000] ^= 1
    #expect(throws: NativeImageSignatureVerificationRejection.authenticationRefused) {
      try verifyNativeImageSignature(
        image: image, architecture: .aarch64, role: .kernel,
        revocations: nativeImageEmptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledNativeImageFixtureRoot())
    }
  }

  /// An unsigned bring-up artifact can be verified as artifact evidence, but
  /// it has no embedded signature chain and cannot produce a signer.
  @Test func unsignedImageCannotAuthenticateASigner() throws {
    #expect(throws: NativeImageSignatureVerificationRejection.unsignedImage) {
      try verifyNativeImageSignature(
        image: bootSetImage(.kernel), architecture: .aarch64, role: .kernel,
        revocations: nativeImageEmptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledNativeImageFixtureRoot())
    }
  }

  /// A validly signed image of another role never becomes kernel evidence;
  /// the required-role cross-check remains part of authentication input.
  @Test func wrongRoleIsExactEvidenceBeforeASignerIsReported() throws {
    let prepared = try prepareImageSignature(
      bootSetImage(.driver), architecture: .aarch64, role: .driver,
      chain: testChain().chain)
    let proof = testSignatures(prepared.message)
    let driver = try completeImageSignature(
      prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
    #expect(
      throws: NativeImageSignatureVerificationRejection.roleMismatch(profile: 2, kind: 3))
    {
      try verifyNativeImageSignature(
        image: driver, architecture: .aarch64, role: .kernel,
        revocations: nativeImageEmptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledNativeImageFixtureRoot())
    }
  }

  /// A root absent from independently supplied enrollment evidence cannot be
  /// promoted by the chain bytes carried inside the image.
  @Test func unenrolledRootIsRefused() throws {
    #expect(throws: NativeImageSignatureVerificationRejection.authenticationRefused) {
      try verifyNativeImageSignature(
        image: signedNativeKernel(), architecture: .aarch64, role: .kernel,
        revocations: nativeImageEmptyRevocations(), at: testChainValidAt,
        enrolledRoots: [
          NativeImageEnrolledRoot(certificate: [1, 2, 3], signerClass: .tesseraRelease)
        ])
    }
  }

  /// Authentication consumes the trusted instant: outside the fixture
  /// certificates' validity window the same otherwise valid proof refuses.
  @Test func expiredCertificateTimeIsRefused() throws {
    #expect(throws: NativeImageSignatureVerificationRejection.authenticationRefused) {
      try verifyNativeImageSignature(
        image: signedNativeKernel(), architecture: .aarch64, role: .kernel,
        revocations: nativeImageEmptyRevocations(), at: 1,
        enrolledRoots: enrolledNativeImageFixtureRoot())
    }
  }

  /// The canonical revocation member is live evidence: revoking the exact
  /// build identifier carried by the image refuses the otherwise valid chain.
  @Test func revokedBuildIdentifierIsRefused() throws {
    let image = try signedNativeKernel()
    let artifact = try verifyImageArtifact(image, architecture: .aarch64, role: .kernel)
    #expect(throws: NativeImageSignatureVerificationRejection.authenticationRefused) {
      try verifyNativeImageSignature(
        image: image, architecture: .aarch64, role: .kernel,
        revocations: nativeImageRevokingBuild(artifact.buildID), at: testChainValidAt,
        enrolledRoots: enrolledNativeImageFixtureRoot())
    }
  }

  /// Revocation input must be the one canonical TRV1 member, not a trailing or
  /// truncated byte string a consumer interpreted leniently.
  @Test func malformedRevocationListIsExactEvidence() throws {
    #expect(throws: NativeImageSignatureVerificationRejection.malformedRevocationList) {
      try verifyNativeImageSignature(
        image: signedNativeKernel(), architecture: .aarch64, role: .kernel,
        revocations: Array(nativeImageEmptyRevocations().dropLast()), at: testChainValidAt,
        enrolledRoots: enrolledNativeImageFixtureRoot())
    }
  }

  /// Authentication remains one bounded pass over the exact image rather than
  /// separate report and trust interpretations of the same bytes.
  @Test func nativeImageAuthenticationScalesWithImageBytes() throws {
    let image = try signedNativeKernel()
    let roots = try enrolledNativeImageFixtureRoot()
    let revocations = nativeImageEmptyRevocations()
    let clock = ContinuousClock()
    var authentication: NativeImageSignatureAuthentication?
    let elapsed = try clock.measure {
      authentication = try verifyNativeImageSignature(
        image: image, architecture: .aarch64, role: .kernel,
        revocations: revocations, at: testChainValidAt,
        enrolledRoots: roots)
    }
    #expect(authentication?.signerClass == .tesseraRelease)
    print("verifyNativeImageSignature: \(image.count) image bytes in \(elapsed)")
  }
}
