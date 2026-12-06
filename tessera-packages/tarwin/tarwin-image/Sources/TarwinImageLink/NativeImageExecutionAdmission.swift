import TarwinImage
import TarwinLoader
import TarwinSecurity

/// Successful execution-admission evidence for one native image. The signed
/// entitlements are the exact mask the loader derives from note 3 after signer
/// policy and profile validation; process creation still intersects that mask
/// with the job ceiling. The signer class is deliberately not part of the
/// loader's execution-admission result: once the acceptance matrix admits the
/// image, execution must use the signed image and mask rather than reusing a
/// caller-selected authority label.
public struct NativeImageExecutionAdmission {
  public var artifact: ImageVerification
  public var entitlements: KernelEntitlements

  public init(artifact: ImageVerification, entitlements: KernelEntitlements) {
    self.artifact = artifact
    self.entitlements = entitlements
  }
}

/// The complete admission outcome for one signed native image and one process
/// scale. Refusal preserves the loader's exact public cause, including its
/// runtime-report identity when the specification assigns one.
public enum NativeImageExecutionAdmissionOutcome {
  case admitted(NativeImageExecutionAdmission)
  case refused(LoaderAdmissionRefusal)
}

private enum NativeImageExecutionOutcome {
  case malformedRevocationList
  case outcome(NativeImageExecutionAdmissionOutcome)
}

/// Apply complete native-image execution admission to one hosted immutable
/// image.
///
/// This is the image-validation boundary above
/// `verifyNativeImageSignature`: the artifact first passes the same immutable
/// structural, role and finalization checks, then the loader's production
/// admission judges the exact bytes against independently supplied execution
/// evidence. That evidence comprises the current train, canonical train
/// revocations and trusted instant, the architecture-baseline bit, canonical
/// trusted CPU features, the process scalable-vector scale, the signer's
/// canonical entitlement policy, and the installation-kind/device-key/
/// developer-mode context. None of it is inferred from bytes in the image.
///
/// `trustedFeatures` must be the canonical TVISA feature-set wire encoding
/// supplied by platform evidence, not target-note bytes. For a whole-machine
/// admission query, platform code can construct the intersection of all core
/// feature sets and pass it here; this function intentionally does not accept
/// per-core arrays and choose an intersection rule locally.
///
/// Memory use is linear in the image plus one fixed-size hybrid-signature
/// workspace. The function performs the structural artifact inspection needed
/// to enforce the hosted role and finalization boundary, then one production
/// loader admission over the same immutable bytes; it does not mutate or copy
/// the image into a mutable artifact representation.
public func admitNativeImageForExecution(
  image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole = .kernel,
  revocations: [UInt8], at: Int64, enrolledRoots: [NativeImageEnrolledRoot],
  currentTrain: LoaderTrainVersion,
  architectureBaselineSupported: Bool,
  trustedFeatures: [UInt8], processVScale: UInt8?,
  authorizedEntitlements: [UInt8],
  signerContext: LoaderSignerContext,
  finalizationEvidence: LoaderFinalizationEvidence? = nil
) throws(NativeImageSignatureVerificationRejection) -> NativeImageExecutionAdmissionOutcome {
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
  guard artifact.verification.signed, artifact.signedImage != nil else {
    throw .unsignedImage
  }

  func bytes(_ count: Int) -> UnsafeMutableRawBufferPointer {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    return memory
  }

  let requiresEntry = role.hasEntry
  let finalized = artifact.verification.finalized
  let addressLimit: UInt64 = role == .kernel ? kernelImageByteLimit : .max
  let outcome = image.withUnsafeBytes { imageBytes in
    guard
      let scratchCount = signingInspectionScratchCount(
        imageBytes, machine: architecture.machine, addressLimit: addressLimit,
        finalized: finalized, requiresEntry: requiresEntry),
      let inspected = artifact.signedImage,
      let sizes = nativeImageAuthenticationBufferSizes(imageBytes, image: inspected)
    else { return NativeImageExecutionOutcome.outcome(.refused(.invalid)) }

    let buffers = [
      sizes.signingMessageBytes,
      sizes.ed25519LeafCertificateBytes,
      sizes.mldsa65LeafCertificateBytes,
      sizes.rootCertificateBytes,
      sizes.ed25519LeafSubjectBytes,
      sizes.mldsa65LeafSubjectBytes,
      sizes.chainWorkBytes,
      sizes.chainWorkBytes,
    ].map(bytes)
    let identityScratch = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: 64)
    identityScratch.initialize(repeating: zeroChainingValue)
    let mldsaWork = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
    mldsaWork.initialize(repeating: 0)
    var structuralScratch = [BlakeCv](
      repeating: zeroChainingValue,
      count: scratchCount)
    defer {
      for buffer in buffers { buffer.deallocate() }
      identityScratch.deallocate()
      mldsaWork.deallocate()
    }

    return revocations.withUnsafeBytes { revocationBytes in
      guard let revocationList = RevocationWireList(revocationBytes) else {
        return NativeImageExecutionOutcome.malformedRevocationList
      }
      return trustedFeatures.withUnsafeBytes { featureBytes in
        authorizedEntitlements.withUnsafeBytes { entitlementBytes in
          structuralScratch.withUnsafeMutableBufferPointer { scratch in
            let admission = nativeImageExecutionAdmission(
              imageBytes,
              machine: architecture.machine,
              addressLimit: addressLimit,
              finalized: finalized,
              requiresEntry: requiresEntry,
              architectureBaselineSupported: architectureBaselineSupported,
              trustedFeatures: featureBytes,
              processVScale: processVScale,
              authorizedEntitlements: entitlementBytes,
              currentTrain: currentTrain,
              revocations: revocationList,
              at: at,
              signerContext: signerContext,
              finalizationEvidence: finalizationEvidence,
              scratch: scratch,
              authenticationWorkspace: NativeImageAuthenticationWorkspace(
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
            switch admission {
            case .admitted(_, let entitlements):
              return NativeImageExecutionOutcome.outcome(
                .admitted(NativeImageExecutionAdmission(
                  artifact: artifact.verification, entitlements: entitlements)))
            case .refused(let refusal):
              return NativeImageExecutionOutcome.outcome(.refused(refusal))
            }
          }
        }
      }
    }
  }

  switch outcome {
  case .malformedRevocationList: throw .malformedRevocationList
  case .outcome(let admission): return admission
  }
}
