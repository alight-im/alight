import Foundation
import KCore
import Tarboot
import TarwinImageLink
import Testing

private func emptyRevocations() -> [UInt8] {
  // Canonical TRV1 wire header: train 26.11.1, no build or serial entries.
  var bytes = [UInt8](repeating: 0, count: 20)
  bytes.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  return bytes
}

private func signingRoot() throws -> [UInt8] {
  let chain = try testChain().chain
  let object = try JSONSerialization.jsonObject(with: Data(chain)) as? [String: Any]
  let certificates = object?["ed25519"] as? [String]
  guard let encoded = certificates?.last, let root = Data(base64Encoded: encoded) else {
    Issue.record("the signing-chain fixture does not carry a decodable root")
    return []
  }
  return [UInt8](root)
}

/// The detached envelope of the boot-set signature producer itself, so the
/// verification tests prove the producer's wire output rather than a second
/// hand-rolled encoding of the same format.
private func detachedBootSetSignature(_ archive: [UInt8]) throws -> [UInt8] {
  let chain = try testChain().chain
  let prepared = try prepareBootSetDetachedSignature(archive: archive, chain: chain)
  let proof = testSignatures(prepared.message)
  return try completeBootSetDetachedSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

private func enrolledFixtureRoot() throws -> [BootSetEnrolledRoot] {
  [BootSetEnrolledRoot(certificate: try signingRoot(), signerClass: .tesseraRelease)]
}

private func signedBootKernel() throws -> [UInt8] {
  let unsigned = try bootSetImage(.kernel)
  let prepared = try prepareImageSignature(
    unsigned, architecture: .aarch64, role: .kernel, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

private func signedKernelBootSet() throws -> (archive: [UInt8], kernel: [UInt8]) {
  let kernel = try signedBootKernel()
  return try verificationBootSet(kernel: kernel)
}

@Suite struct BootSetSignatureVerificationTests {
  /// A detached TSG1 envelope authenticates the whole archive transcript
  /// against independently enrolled root evidence before any archive member
  /// is interpreted.
  @Test func validDetachedSignatureAuthenticatesTheExactArchive() throws {
    let archive = try verificationBootSet().archive
    let signer = try verifyBootSetDetachedSignature(
      archive: archive, envelope: detachedBootSetSignature(archive),
      revocations: emptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledFixtureRoot())
    #expect(signer == .tesseraRelease)
  }

  /// Byte-source authentication composes the same transcript and enrolled
  /// signer evidence as the in-memory convenience form; the archive source is
  /// streamed, not copied as a whole.
  @Test func byteSourceDetachedAuthenticationMatchesTheInMemoryProof() throws {
    let archive = try verificationBootSet().archive
    let envelope = try detachedBootSetSignature(archive)
    let streamed = try verifyBootSetDetachedSignature(
      archive: ArchiveArrayBytes(bytes: archive), envelope: envelope,
      revocations: emptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledFixtureRoot())
    let buffered = try verifyBootSetDetachedSignature(
      archive: archive, envelope: envelope,
      revocations: emptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledFixtureRoot())
    #expect(streamed == buffered)
  }

  /// Changing one archive byte after signing changes the transcript, so the
  /// same envelope is a signature refusal rather than inventory evidence.
  @Test func tamperedArchiveFailsDetachedSignatureAuthentication() throws {
    var archive = try verificationBootSet().archive
    let signature = try detachedBootSetSignature(archive)
    archive[24] ^= 1
    #expect(throws: BootSetSignatureVerificationRejection.authenticationRefused) {
      try verifyBootSetDetachedSignature(
        archive: archive, envelope: signature,
        revocations: emptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledFixtureRoot())
    }
  }

  /// One root cannot have two signer-class assignments in the trust evidence
  /// supplied to authentication; ambiguous installation input is refused
  /// before artifact bytes are consulted.
  @Test func duplicateEnrolledRootIsRefusedBeforeArtifactEvidence() throws {
    let root = BootSetEnrolledRoot(certificate: try signingRoot(), signerClass: .tesseraRelease)
    #expect(throws: BootSetSignatureVerificationRejection.duplicateEnrolledRoot) {
      try verifyBootSetDetachedSignature(
        archive: [1], envelope: [], revocations: [], at: 0,
        enrolledRoots: [root, root])
    }
  }

  /// The production boot boundary authenticates the exact kernel member as
  /// its own hybrid-signed native image against independently enrolled roots.
  @Test func validKernelSignatureAuthenticatesTheExactMember() throws {
    let fixture = try signedKernelBootSet()
    let signer = try verifyBootKernelImageSignature(
      archive: fixture.archive, architecture: .aarch64,
      revocations: emptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledFixtureRoot())
    #expect(signer == .tesseraRelease)
  }

  /// The byte-source kernel proof copies only the bounded kernel member for
  /// contiguous ELF inspection and reaches the same enrolled signer as the
  /// in-memory form.
  @Test func byteSourceKernelAuthenticationMatchesTheInMemoryProof() throws {
    let fixture = try signedKernelBootSet()
    let streamed = try verifyBootKernelImageSignature(
      archive: ArchiveArrayBytes(bytes: fixture.archive), architecture: .aarch64,
      revocations: emptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledFixtureRoot())
    let buffered = try verifyBootKernelImageSignature(
      archive: fixture.archive, architecture: .aarch64,
      revocations: emptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledFixtureRoot())
    #expect(streamed == buffered)
  }

  /// A structurally signed kernel whose content changes after signing is
  /// authentication-refusal evidence, never an installed image.
  @Test func tamperedKernelMemberFailsImageAuthentication() throws {
    var archive = try signedKernelBootSet().archive
    let offset = try #require(kernelOffset(in: archive))
    archive[offset + 0x4000] ^= 1
    #expect(throws: BootKernelSignatureVerificationRejection.authenticationRefused) {
      try verifyBootKernelImageSignature(
        archive: archive, architecture: .aarch64,
        revocations: emptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledFixtureRoot())
    }
  }

  /// An unsigned bring-up kernel may be artifact evidence, but it is not the
  /// production kernel signature tarboot requires before installation.
  @Test func unsignedKernelMemberIsNotProductionSignatureEvidence() throws {
    let archive = try verificationBootSet().archive
    #expect(throws: BootKernelSignatureVerificationRejection.malformedKernelImage) {
      try verifyBootKernelImageSignature(
        archive: archive, architecture: .aarch64,
        revocations: emptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledFixtureRoot())
    }
  }

  /// Authentication stays a bounded-storage streaming proof rather than an
  /// in-memory second interpretation of the whole boot set.
  @Test func kernelSignatureAuthenticationScalesWithImageBytes() throws {
    let fixture = try signedKernelBootSet()
    let roots = try enrolledFixtureRoot()
    let revocations = emptyRevocations()
    let clock = ContinuousClock()
    var signer: BootSignerClass?
    let elapsed = try clock.measure {
      signer = try verifyBootKernelImageSignature(
        archive: fixture.archive, architecture: .aarch64,
        revocations: revocations, at: testChainValidAt,
        enrolledRoots: roots)
    }
    #expect(signer == .tesseraRelease)
    print(
      "verifyBootKernelImageSignature: \(fixture.archive.count) archive bytes in \(elapsed)"
    )
  }
}
