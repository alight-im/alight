import TarwinImage
import TarwinLoader
import TarwinSecurity

// Hosted authentication of the embedded note-2 signature of one native
// image. ImageVerification.swift proves artifact structure and the
// self-contained hybrid proof; this boundary adds the installation evidence
// execution admission needs: independently enrolled roots, canonical
// revocations and a trusted Unix instant. The implementation is the loader's
// own fixed-storage authentication rather than a second certificate or
// signature interpreter.

/// One independently enrolled trust-store root and the signer class that
/// installation evidence assigns to it for native-image execution.
public struct NativeImageEnrolledRoot: Equatable {
  public var certificate: [UInt8]
  public var signerClass: LoaderSignerClass

  public init(certificate: [UInt8], signerClass: LoaderSignerClass) {
    self.certificate = certificate
    self.signerClass = signerClass
  }
}

/// The artifact report and authenticated signer established in one inspection
/// of a native image. Returning both keeps release tooling from verifying the
/// same immutable image once for reporting and again for trust admission.
public struct NativeImageSignatureAuthentication {
  public var artifact: ImageVerification
  public var signerClass: LoaderSignerClass

  public init(artifact: ImageVerification, signerClass: LoaderSignerClass) {
    self.artifact = artifact
    self.signerClass = signerClass
  }
}

/// Why embedded native-image signature authentication cannot report a signer.
public enum NativeImageSignatureVerificationRejection: Error, Equatable, Sendable {
  /// Authentication without installation trust evidence is never a valid
  /// unsigned or self-enrolling fallback.
  case noEnrolledRoots
  /// An enrolled root credential is empty.
  case emptyEnrolledRoot
  /// The same root cannot carry two signer-class assignments in one trust
  /// store view.
  case duplicateEnrolledRoot
  /// The bytes are not a structurally readable signed image of the required
  /// architecture and role.
  case malformedImage
  /// The bytes are a valid unsigned bring-up artifact; unsigned evidence is
  /// not signature authentication.
  case unsignedImage
  /// The image verifies but note 7 is not the required role.
  case roleMismatch(profile: UInt8, kind: UInt8)
  /// The revocation member is not one canonical TRV1 wire list.
  case malformedRevocationList
  /// The build identifier, certificate chains, trusted instant, revocations,
  /// enrollment or either hybrid signature does not authenticate this exact
  /// image. The loader deliberately exposes the whole refusal as nil
  /// evidence; this boundary preserves that fail-closed shape.
  case authenticationRefused
}

private enum NativeImageAuthenticationOutcome {
  case malformedRevocationList
  case authenticationRefused
  case authenticated(LoaderSignerClass)
}

/// Authenticate the embedded section 7.1 hybrid signature of one native
/// image against independent trust-store evidence.
///
/// The image passes the same structural artifact verification the standalone
/// report uses, including its required role and canonical signing identity,
/// exactly once. The loader's production authentication then validates both
/// certificate chains and both image signatures, applies certificate and
/// build-identifier revocations at `at`, and returns the artifact report with
/// the enrolled signer class of the exact common root. Certificate bytes in
/// the image never enroll themselves. When `finalizationEvidence` is supplied
/// the artifact's note 6 must also match that independent evidence exactly.
/// Execution admission still has separate train, CPU, signer-policy and
/// installation-context decisions; the result is cryptographic, finalization
/// and enrollment evidence only.
public func verifyNativeImageSignature(
  image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole = .kernel,
  revocations: [UInt8], at: Int64, enrolledRoots: [NativeImageEnrolledRoot],
  finalizationEvidence: LoaderFinalizationEvidence? = nil
) throws(NativeImageSignatureVerificationRejection) -> NativeImageSignatureAuthentication {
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

  let artifact: InspectedImageArtifact
  switch inspectImageArtifact(
    image, architecture: architecture, role: role, verifySignatureProof: false,
    finalizationEvidence: finalizationEvidence)
  {
  case .success(let inspectedArtifact): artifact = inspectedArtifact
  case .failure(.notAnImage): throw .malformedImage
  case .failure(.signatureProofInvalid), .failure(.finalizationEvidenceWithoutNote),
    .failure(.finalizationEvidenceMismatch):
    throw .authenticationRefused
  case .failure(.roleMismatch(let profile, let kind)):
    throw .roleMismatch(profile: profile, kind: kind)
  }
  guard artifact.verification.signed, let inspected = artifact.signedImage else {
    throw .unsignedImage
  }

  func scratch(_ count: Int) -> UnsafeMutableRawBufferPointer {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    return memory
  }

  let outcome = image.withUnsafeBytes { imageBytes in
    guard let sizes = nativeImageAuthenticationBufferSizes(imageBytes, image: inspected)
    else { return NativeImageAuthenticationOutcome.authenticationRefused }

    let buffers = [
      sizes.signingMessageBytes,
      sizes.ed25519LeafCertificateBytes,
      sizes.mldsa65LeafCertificateBytes,
      sizes.rootCertificateBytes,
      sizes.ed25519LeafSubjectBytes,
      sizes.mldsa65LeafSubjectBytes,
      sizes.chainWorkBytes,
      sizes.chainWorkBytes,
    ].map(scratch)
    let identityScratch = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: 64)
    identityScratch.initialize(repeating: zeroChainingValue)
    let mldsaWork = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
    mldsaWork.initialize(repeating: 0)
    defer {
      for buffer in buffers { buffer.deallocate() }
      identityScratch.deallocate()
      mldsaWork.deallocate()
    }

    return revocations.withUnsafeBytes { revocationBytes in
      guard let revocationList = RevocationWireList(revocationBytes) else {
        return NativeImageAuthenticationOutcome.malformedRevocationList
      }
      guard
        let signer = authenticateNativeImageSignature(
          imageBytes, image: inspected,
          revocations: revocationList, at: at,
          workspace: NativeImageAuthenticationWorkspace(
            signingMessage: buffers[0],
            identityScratch: identityScratch,
            ed25519LeafCertificate: buffers[1],
            mldsa65LeafCertificate: buffers[2],
            rootCertificate: buffers[3],
            ed25519LeafSubject: buffers[4],
            mldsa65LeafSubject: buffers[5],
            chainWorkA: buffers[6],
            chainWorkB: buffers[7],
            mldsaWork: mldsaWork),
          trustStore: { root in
            for enrolledRoot in enrolledRoots
            where enrolledRootMatches(root, enrolledRoot.certificate) {
              return enrolledRoot.signerClass
            }
            return nil
          })
      else { return NativeImageAuthenticationOutcome.authenticationRefused }
      return NativeImageAuthenticationOutcome.authenticated(signer)
    }
  }

  switch outcome {
  case .malformedRevocationList: throw .malformedRevocationList
  case .authenticationRefused: throw .authenticationRefused
  case .authenticated(let signer):
    return NativeImageSignatureAuthentication(
      artifact: artifact.verification, signerClass: signer)
  }
}
