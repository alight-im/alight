import Foundation
import KCore
import Tarboot
import TarwinImage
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

private func signedBootImage(_ role: ImageRole) throws -> [UInt8] {
  let unsigned = try bootSetImage(role)
  let prepared = try prepareImageSignature(
    unsigned, architecture: .aarch64, role: role, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

private func signedBootKernel() throws -> [UInt8] {
  try signedBootImage(.kernel)
}

private func signedKernelBootSet() throws -> (archive: [UInt8], kernel: [UInt8]) {
  let kernel = try signedBootKernel()
  return try verificationBootSet(kernel: kernel)
}

private func signedNativeBootSet() throws -> (archive: [UInt8], kernel: [UInt8]) {
  let kernel = try signedBootKernel()
  return try verificationBootSet(
    driver: signedBootImage(.driver), kernel: kernel,
    initProcess: signedBootImage(.systemExecutable),
    deviceKitManager: signedBootImage(.systemExecutable),
    libTessera: signedBootImage(.systemFramework))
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

  /// The boot kernel boundary independently requires note 7's exact kernel
  /// role before hybrid authentication. A correctly signed driver placed at
  /// the kernel member path is malformed kernel-member evidence, not merely
  /// a signature refusal.
  @Test func signedNonKernelAtKernelPathIsMalformedKernelEvidence() throws {
    let archive = try verificationBootSet(kernel: signedBootImage(.driver)).archive
    #expect(throws: BootKernelSignatureVerificationRejection.malformedKernelImage) {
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

  /// Every non-kernel native image in a signed production boot set authenticates
  /// as its required role against the same independent enrollment evidence. The
  /// proof reports the member's own enrolled signer rather than treating the
  /// archive signature as a substitute for the embedded image proof.
  @Test func nonKernelNativeImageSignaturesAuthenticateEveryFixedMemberAndDriver() throws {
    let fixture = try signedNativeBootSet()
    let members: [(String, ImageRole)] = [
      ("tessera.init", .systemExecutable),
      ("devicekit.manager", .systemExecutable),
      ("LibTessera", .systemFramework),
      (bootDriverPath, .driver),
    ]
    for (member, role) in members {
      let authentication = try verifyBootNativeImageSignature(
        archive: fixture.archive, architecture: .aarch64,
        member: member, role: role,
        revocations: emptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledFixtureRoot())
      #expect(authentication.signerClass == .tesseraRelease && authentication.artifact.signed)
    }
  }

  /// Signed boot-set artifact verification uses the inventory pass's exact
  /// member extents for native-image authentication rather than rescanning the
  /// archive once per member. The result carries every non-kernel signer by
  /// archive path while the kernel remains BO-052's separate boundary.
  @Test func bootSetVerificationAuthenticatesNonKernelImagesDuringTheInventoryPass() throws {
    let fixture = try signedNativeBootSet()
    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
      authenticatedSigner: .tesseraRelease,
      nonKernelImageAuthentication: BootSetNonKernelImageAuthenticationInput(
        revocations: emptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledFixtureRoot()))
    #expect(
      verified.authenticatedImageSigners["tessera.init"] == .tesseraRelease
        && verified.authenticatedImageSigners["devicekit.manager"] == .tesseraRelease
        && verified.authenticatedImageSigners["LibTessera"] == .tesseraRelease
        && verified.authenticatedImageSigners[bootDriverPath] == .tesseraRelease
        && verified.authenticatedImageSigners["kernel"] == nil
        && verified.authenticatedImageSigners.count == 4)
  }

  /// Byte-source member authentication copies only the bounded member extent
  /// for contiguous ELF inspection and reaches the same enrolled signer and
  /// artifact evidence as the in-memory convenience form.
  @Test func byteSourceNativeImageAuthenticationMatchesTheInMemoryProof() throws {
    let fixture = try signedNativeBootSet()
    let streamed = try verifyBootNativeImageSignature(
      archive: ArchiveArrayBytes(bytes: fixture.archive), architecture: .aarch64,
      member: bootDriverPath, role: .driver,
      revocations: emptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledFixtureRoot())
    let buffered = try verifyBootNativeImageSignature(
      archive: fixture.archive, architecture: .aarch64,
      member: bootDriverPath, role: .driver,
      revocations: emptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledFixtureRoot())
    #expect(streamed == buffered)
  }

  /// An unsigned non-kernel image can be internal artifact evidence, but it is
  /// not enrolled production signature evidence when a detached boot-set proof
  /// is being authenticated for release.
  @Test func unsignedNativeImageMemberIsNotProductionSignatureEvidence() throws {
    let archive = try verificationBootSet(kernel: signedBootKernel()).archive
    #expect(throws: BootNativeImageSignatureVerificationRejection.image(.unsignedImage)) {
      try verifyBootNativeImageSignature(
        archive: archive, architecture: .aarch64,
        member: bootDriverPath, role: .driver,
        revocations: emptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledFixtureRoot())
    }
  }

  /// A path outside the archive is unavailable evidence rather than a native
  /// image authentication refusal, so release tooling does not confuse archive
  /// inventory damage with a bad certificate or signature.
  @Test func missingNativeImageMemberIsUnavailable() throws {
    let fixture = try signedNativeBootSet()
    #expect(throws: BootNativeImageSignatureVerificationRejection.memberUnavailable) {
      try verifyBootNativeImageSignature(
        archive: fixture.archive, architecture: .aarch64,
        member: "drivers/missing", role: .driver,
        revocations: emptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledFixtureRoot())
    }
  }

  /// The generic member proof cannot silently replace BO-052's kernel boundary:
  /// a caller asking it for the kernel role is refused before artifact bytes are
  /// interpreted as loader execution evidence.
  @Test func kernelRoleUsesTheBootKernelBoundary() throws {
    let fixture = try signedNativeBootSet()
    #expect(
      throws: BootNativeImageSignatureVerificationRejection.kernelMemberUsesBootBoundary)
    {
      try verifyBootNativeImageSignature(
        archive: fixture.archive, architecture: .aarch64,
        member: "kernel", role: .kernel,
        revocations: emptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledFixtureRoot())
    }
  }

  /// Member lookup, bounded extent copying and loader authentication stay one
  /// streaming proof over the exact member rather than a resident archive copy.
  @Test func nativeImageMemberAuthenticationScalesWithImageBytes() throws {
    let fixture = try signedNativeBootSet()
    let roots = try enrolledFixtureRoot()
    let revocations = emptyRevocations()
    let clock = ContinuousClock()
    var authentication: BootNativeImageSignatureAuthentication?
    let elapsed = try clock.measure {
      authentication = try verifyBootNativeImageSignature(
        archive: ArchiveArrayBytes(bytes: fixture.archive), architecture: .aarch64,
        member: bootDriverPath, role: .driver,
        revocations: revocations, at: testChainValidAt,
        enrolledRoots: roots)
    }
    #expect(authentication?.signerClass == .tesseraRelease)
    print(
      "verifyBootNativeImageSignature: \(fixture.archive.count) archive bytes in \(elapsed)"
    )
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
