import KCore
import Tarboot
import TarwinImage
import TarwinLoader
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

func enrolledRootMatches(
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
public func verifyBootSetDetachedSignature<S: ByteSource>(
  archive: S, envelope: [UInt8], revocations: [UInt8], at: Int64,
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

  let outcome = envelope.withUnsafeBytes { envelopeBytes in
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
        archive: archive,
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

  switch outcome {
  case .malformedEnvelope: throw .malformedEnvelope
  case .malformedRevocationList: throw .malformedRevocationList
  case .authenticationRefused: throw .authenticationRefused
  case .authenticated(let signer): return signer
  }
}

/// The in-memory convenience form of detached boot-set signature
/// verification. Hosted artifact tools use the byte-source form so
/// authentication remains bounded when the archive itself is large.
public func verifyBootSetDetachedSignature(
  archive: [UInt8], envelope: [UInt8], revocations: [UInt8], at: Int64,
  enrolledRoots: [BootSetEnrolledRoot]
) throws(BootSetSignatureVerificationRejection) -> BootSignerClass {
  try verifyBootSetDetachedSignature(
    archive: BootSetArrayBytes(bytes: archive), envelope: envelope, revocations: revocations,
    at: at, enrolledRoots: enrolledRoots)
}

/// The artifact report and enrolled boot signer established for one native
/// image member other than the kernel. The kernel keeps tarboot's separate
/// production admission boundary in `verifyBootKernelImageSignature`.
public struct BootNativeImageSignatureAuthentication: Equatable {
  public var artifact: ImageVerification
  public var signerClass: BootSetNativeImageSignerClass

  public init(artifact: ImageVerification, signerClass: BootSetNativeImageSignerClass) {
    self.artifact = artifact
    self.signerClass = signerClass
  }
}

/// Why boot native-image member authentication cannot report a signer.
public enum BootNativeImageSignatureVerificationRejection: Error, Equatable, Sendable {
  /// The TIRA bytes do not carry one uncompressed member of this exact path
  /// whose extent the archive itself bounds.
  case memberUnavailable
  /// The kernel is boot-installation evidence, not loader execution evidence;
  /// BO-052's exact boundary is `verifyBootKernelImageSignature`.
  case kernelMemberUsesBootBoundary
  /// The member's embedded section 7.1 proof does not authenticate. The
  /// associated refusal is the loader authentication boundary's exact evidence.
  case image(NativeImageSignatureVerificationRejection)
}

func loaderSignerClass(forBoot signer: BootSignerClass) -> LoaderSignerClass {
  switch signer {
  case .tesseraRelease: return .tesseraRelease
  case .device: return .device
  case .developer: return .developer
  case .userPlatform: return .userPlatform
  }
}

func bootSetNativeImageSignerClass(forLoader signer: LoaderSignerClass)
  -> BootSetNativeImageSignerClass
{
  switch signer {
  case .tesseraRelease: return .tesseraRelease
  case .device: return .device
  case .developer: return .developer
  case .userPlatform: return .userPlatform
  }
}

/// Authenticate one non-kernel native-image member of a boot-set archive
/// against independent trust-store evidence.
///
/// The member path is looked up through tarboot's archive reader, so a malformed
/// later archive entry invalidates the match exactly as it does at boot. Only
/// that bounded member extent is copied into the contiguous storage the loader's
/// native-image authentication requires. The returned signer class is the
/// enrolled class assigned to the same independent root; bytes in the image
/// never enroll themselves. This is evidence about init, DeviceKit,
/// LibTessera and driver members. It is not a replacement for tarboot's kernel
/// boundary, which remains `verifyBootKernelImageSignature` because BO-052 makes
/// the kernel image part of boot installation rather than loader execution. When
/// every member is being verified, `verifyBootSetArtifact` with non-kernel
/// authentication input is the one-inventory-pass composition rather than one
/// archive scan per member.
public func verifyBootNativeImageSignature<S: ByteSource>(
  archive: S, architecture: KernelImageArchitecture, member memberName: String,
  role: ImageRole, revocations: [UInt8], at: Int64,
  enrolledRoots: [BootSetEnrolledRoot]
) throws(BootNativeImageSignatureVerificationRejection)
  -> BootNativeImageSignatureAuthentication
{
  guard role != .kernel else { throw .kernelMemberUsesBootBoundary }
  let member = Array(memberName.utf8).withUnsafeBytes { name in
    findBootMember(archive, name: BootSetBytes(bytes: name))
  }
  guard member.validArchive, member.found, member.compression == 0,
    let imageBytes = bootSetSourceBytes(archive, offset: member.offset, size: member.size)
  else { throw .memberUnavailable }

  let loaderRoots = enrolledRoots.map {
    NativeImageEnrolledRoot(
      certificate: $0.certificate, signerClass: loaderSignerClass(forBoot: $0.signerClass))
  }
  do {
    let authentication = try verifyNativeImageSignature(
      image: imageBytes, architecture: architecture, role: role,
      revocations: revocations, at: at, enrolledRoots: loaderRoots)
    return BootNativeImageSignatureAuthentication(
      artifact: authentication.artifact,
      signerClass: bootSetNativeImageSignerClass(forLoader: authentication.signerClass))
  } catch let rejection {
    throw .image(rejection)
  }
}

/// The in-memory convenience form of boot native-image member authentication.
/// The byte-source form copies only the bounded member extent, never the whole
/// archive.
public func verifyBootNativeImageSignature(
  archive: [UInt8], architecture: KernelImageArchitecture, member memberName: String,
  role: ImageRole, revocations: [UInt8], at: Int64,
  enrolledRoots: [BootSetEnrolledRoot]
) throws(BootNativeImageSignatureVerificationRejection)
  -> BootNativeImageSignatureAuthentication
{
  try verifyBootNativeImageSignature(
    archive: BootSetArrayBytes(bytes: archive), architecture: architecture,
    member: memberName, role: role, revocations: revocations, at: at,
    enrolledRoots: enrolledRoots)
}

/// Why boot kernel-image authentication cannot report a signer.
public enum BootKernelSignatureVerificationRejection: Error, Equatable, Sendable {
  /// Authentication without installation trust evidence is never a valid
  /// unsigned or self-enrolling fallback.
  case noEnrolledRoots
  /// An enrolled root credential is empty.
  case emptyEnrolledRoot
  /// The same root cannot carry two signer-class assignments in one trust
  /// store view.
  case duplicateEnrolledRoot
  /// The TIRA bytes do not carry one uncompressed kernel member whose extent
  /// the archive itself bounds.
  case kernelMemberUnavailable
  /// The kernel member is not a structurally signed kernel image of the
  /// required architecture, or its note 2 workspace shape is malformed.
  case malformedKernelImage
  /// The revocation member is not one canonical TRV1 wire list.
  case malformedRevocationList
  /// The kernel image's build identifier, certificate chains, trusted
  /// instant, revocations, enrollment or either hybrid signature does not
  /// authenticate this exact image. tarboot exposes that whole refusal as
  /// nil evidence; this boundary preserves the fail-closed shape.
  case authenticationRefused
}

private enum BootKernelAuthenticationOutcome {
  case malformedKernelImage
  case malformedRevocationList
  case authenticationRefused
  case authenticated(BootSignerClass)
}

/// Authenticate the kernel member of one boot-set archive exactly as tarboot
/// does before installing it (decision BO-052).
///
/// This is not a second archive-structure verifier: the archive must already
/// have authenticated through `verifyBootSetDetachedSignature`, so its bytes
/// are immutable installation evidence. The member lookup still validates
/// the complete TIRA shape before trusting an offset, because a malformed
/// later entry invalidates every earlier match. The returned class is the
/// enrolled class of the chain that signed the exact kernel image; tarboot
/// boots only when it is the class that signed the boot set. `at` is the
/// caller's independently trusted Unix instant and `revocations` the train's
/// canonical immutable TRV1 member.
public func verifyBootKernelImageSignature<S: ByteSource>(
  archive: S, architecture: KernelImageArchitecture,
  revocations: [UInt8], at: Int64,
  enrolledRoots: [BootSetEnrolledRoot]
) throws(BootKernelSignatureVerificationRejection) -> BootSignerClass {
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

  let member = Array("kernel".utf8).withUnsafeBytes { name in
    findBootMember(archive, name: BootSetBytes(bytes: name))
  }
  guard member.validArchive, member.found, member.compression == 0,
    let kernelBytes = bootSetSourceBytes(archive, offset: member.offset, size: member.size)
  else { throw .kernelMemberUnavailable }

  let outcome = kernelBytes.withUnsafeBytes { kernel in
    guard
      let image = Tarboot.inspectELF(
        kernel, target: architecture.machine, addressLimit: kernelImageByteLimit,
        finalized: false, requiresEntry: true, requiresLoaderRecords: true),
      let profile = image.notes.profile,
      profile.count == 2,
      kernel[profile.lowerBound] == 3,
      kernel[profile.lowerBound + 1] == 4,
      validImageTLSHeaders(kernel),
      !kernelProfileFormatViolation(kernel),
      let transcriptBytes = bootKernelSigningTranscriptBytes(kernel: kernel, notes: image.notes),
      let sizes = bootKernelAuthenticationBufferSizes(kernel: kernel, notes: image.notes)
    else { return BootKernelAuthenticationOutcome.malformedKernelImage }

    let buffers = [
      sizes.ed25519LeafCertificateBytes,
      sizes.mldsa65LeafCertificateBytes,
      sizes.rootCertificateBytes,
      sizes.ed25519LeafSubjectBytes,
      sizes.mldsa65LeafSubjectBytes,
      sizes.chainWorkBytes,
      sizes.chainWorkBytes,
      transcriptBytes,
    ].map(scratch)
    let mldsaWork = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
    mldsaWork.initialize(repeating: 0)
    defer {
      for buffer in buffers { buffer.deallocate() }
      mldsaWork.deallocate()
    }

    return revocations.withUnsafeBytes { revocationBytes in
      guard let revocationList = RevocationWireList(revocationBytes) else {
        return BootKernelAuthenticationOutcome.malformedRevocationList
      }
      var digestScratch = BootBlake3Scratch()
      guard
        let signer = authenticateBootKernelImage(
          kernel: kernel,
          notes: image.notes,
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
            mldsaWork: mldsaWork),
          trustStore: { root in
            for enrolledRoot in enrolledRoots
            where enrolledRootMatches(root, enrolledRoot.certificate) {
              return enrolledRoot.signerClass
            }
            return nil
          })
      else { return BootKernelAuthenticationOutcome.authenticationRefused }
      return BootKernelAuthenticationOutcome.authenticated(signer)
    }
  }

  switch outcome {
  case .malformedKernelImage: throw .malformedKernelImage
  case .malformedRevocationList: throw .malformedRevocationList
  case .authenticationRefused: throw .authenticationRefused
  case .authenticated(let signer): return signer
  }
}

/// The in-memory convenience form of boot kernel-image authentication. The
/// byte-source form copies only the bounded kernel member into contiguous
/// image-inspection storage, never the whole archive.
public func verifyBootKernelImageSignature(
  archive: [UInt8], architecture: KernelImageArchitecture,
  revocations: [UInt8], at: Int64,
  enrolledRoots: [BootSetEnrolledRoot]
) throws(BootKernelSignatureVerificationRejection) -> BootSignerClass {
  try verifyBootKernelImageSignature(
    archive: BootSetArrayBytes(bytes: archive), architecture: architecture,
    revocations: revocations, at: at, enrolledRoots: enrolledRoots)
}
