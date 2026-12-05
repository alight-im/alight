import Tarboot
import TarwinSecurity

// Hosted composition of tarboot's detached boot-set signature proof
// (decision BO-048). tarboot itself is the non-allocating consumer: it streams
// the immutable archive once, derives the domain-separated transcript and
// validates the TSG1 chains and both signatures in caller-owned storage. This
// hosted boundary supplies that fixed storage and the installation's
// independent enrolled-root evidence so artifact tooling can establish the
// same cryptographic fact without reinterpreting the format.

/// One independently enrolled trust-store root and the signer class that
/// installation evidence assigns to it. The certificate is the exact DER bytes
/// of the common self-signed root; bytes carried by the artifact never enroll
/// themselves.
public struct BootSetEnrolledRoot: Equatable {
  public var certificate: [UInt8]
  public var signerClass: BootSignerClass

  public init(certificate: [UInt8], signerClass: BootSignerClass) {
    self.certificate = certificate
    self.signerClass = signerClass
  }
}

/// Why detached boot-set signature verification cannot report a signer.
public enum BootSetSignatureVerificationRejection: Error, Equatable, Sendable {
  /// Authentication without installation trust evidence is never a valid
  /// unsigned or self-enrolling fallback.
  case noEnrolledRoots
  /// An enrolled root credential is empty.
  case emptyEnrolledRoot
  /// The same root cannot carry two signer-class assignments in one trust
  /// store view.
  case duplicateEnrolledRoot
  /// The detached object is not a structurally readable TSG1 envelope.
  case malformedEnvelope
  /// The revocation member is not one canonical TRV1 wire list.
  case malformedRevocationList
  /// The envelope, certificate chains, trusted instant, revocations,
  /// enrollment or either hybrid signature does not authenticate this exact
  /// archive. tarboot deliberately exposes the whole refusal as nil evidence;
  /// this boundary preserves that fail-closed shape.
  case authenticationRefused
}

private func enrolledRootMatches(
  _ root: UnsafeRawBufferPointer, _ certificate: [UInt8]
) -> Bool {
  guard root.count == certificate.count else { return false }
  return certificate.withUnsafeBytes { enrolled in
    var difference: UInt8 = 0
    for index in 0..<root.count {
      difference |= root[index] ^ enrolled[index]
    }
    return difference == 0
  }
}

private enum AuthenticationOutcome {
  case malformedEnvelope
  case malformedRevocationList
  case authenticationRefused
  case authenticated(BootSignerClass)
}

/// Verify the detached TSG1 signature of one complete boot-set archive.
///
/// The archive is treated as untrusted bytes: it is streamed only for the
/// transcript digest here, never interpreted as a TIRA member set. Call
/// `verifyBootSetArtifact` only after this authentication has succeeded when
/// the artifact is being admitted as signed boot evidence. `at` is the
/// caller's independently trusted Unix instant and `revocations` the train's
/// canonical immutable TRV1 member. The returned signer class is enrollment
/// evidence, not signer-policy admission: release tooling still decides which
/// classes may authorize a particular installation.
public func verifyBootSetDetachedSignature(
  archive: [UInt8], envelope: [UInt8], revocations: [UInt8], at: Int64,
  enrolledRoots: [BootSetEnrolledRoot]
) throws(BootSetSignatureVerificationRejection) -> BootSignerClass {
  guard !enrolledRoots.isEmpty else { throw .noEnrolledRoots }
  guard enrolledRoots.allSatisfy({ !$0.certificate.isEmpty }) else {
    throw .emptyEnrolledRoot
  }
  var distinctRoots = Set<[UInt8]>()
  for enrolledRoot in enrolledRoots {
    guard distinctRoots.insert(enrolledRoot.certificate).inserted else {
      throw .duplicateEnrolledRoot
    }
  }

  func scratch(_ count: Int) -> UnsafeMutableRawBufferPointer {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    return memory
  }

  let outcome = archive.withUnsafeBytes { archiveBytes in
    envelope.withUnsafeBytes { envelopeBytes in
      guard let sizes = bootSignatureAuthenticationBufferSizes(envelope: envelopeBytes)
      else { return AuthenticationOutcome.malformedEnvelope }

      let buffers = [
        sizes.ed25519LeafCertificateBytes,
        sizes.mldsa65LeafCertificateBytes,
        sizes.rootCertificateBytes,
        sizes.ed25519LeafSubjectBytes,
        sizes.mldsa65LeafSubjectBytes,
        sizes.chainWorkBytes,
        sizes.chainWorkBytes,
        bootSetSigningTranscriptBytes,
      ].map(scratch)
      let mldsaWork = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
      mldsaWork.initialize(repeating: 0)
      defer {
        for buffer in buffers { buffer.deallocate() }
        mldsaWork.deallocate()
      }

      return revocations.withUnsafeBytes { revocationBytes in
        guard let revocationList = RevocationWireList(revocationBytes) else {
          return AuthenticationOutcome.malformedRevocationList
        }
        var digestScratch = BootBlake3Scratch()
        let signer = verifyBootSetArchiveSignature(
          archive: BootSetBytes(bytes: archiveBytes),
          envelope: envelopeBytes,
          revocations: revocationList,
          at: at,
          transcriptScratch: buffers[7],
          digestScratch: &digestScratch,
          workspace: BootSignatureAuthenticationWorkspace(
            ed25519LeafCertificate: buffers[0],
            mldsa65LeafCertificate: buffers[1],
            rootCertificate: buffers[2],
            ed25519LeafSubject: buffers[3],
            mldsa65LeafSubject: buffers[4],
            chainWorkA: buffers[5],
            chainWorkB: buffers[6],
            mldsaWork: mldsaWork)
        ) { root in
          for enrolledRoot in enrolledRoots
          where enrolledRootMatches(root, enrolledRoot.certificate) {
            return enrolledRoot.signerClass
          }
          return nil
        }
        guard let signer else { return AuthenticationOutcome.authenticationRefused }
        return AuthenticationOutcome.authenticated(signer)
      }
    }
  }

  switch outcome {
  case .malformedEnvelope: throw .malformedEnvelope
  case .malformedRevocationList: throw .malformedRevocationList
  case .authenticationRefused: throw .authenticationRefused
  case .authenticated(let signer): return signer
  }
}
