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
  public let artifact: ImageVerification
  public let entitlements: KernelEntitlements

  public init(artifact: ImageVerification, entitlements: KernelEntitlements) {
    self.artifact = artifact
    self.entitlements = entitlements
  }
}

/// A native image admitted once for the machine-independent part of execution
/// admission.
///
/// Section 7.2 deliberately splits admission into facts that depend on the
/// image, train, machine, signer policy and installation context and one fact
/// that depends on the process being created: a fixed scalable-vector scale.
/// This value is the reusable positive evidence of the first half. It carries
/// the immutable image bytes and loader inspection internally, so a caller can
/// apply `processScaleRefusal` to many process scales without re-authenticating
/// or being exposed to mutation of the byte array originally passed to the
/// admission function. It is not a capability that bypasses installation,
/// paging, relocation or process creation; it is exactly the loader's admitted
/// image plus the signed entitlement mask.
public struct NativeImageSharedAdmission {
  /// The hosted artifact evidence established before loader admission.
  public let artifact: ImageVerification
  /// The entitlements signed by note 3 after signer-policy and profile
  /// validation. Process creation still intersects this mask with the job
  /// ceiling. The mask is immutable in this token because the token is the
  /// machine-independent admission evidence; mutating it would turn evidence
  /// into caller-chosen policy.
  public let entitlements: KernelEntitlements

  let image: [UInt8]
  let inspected: InspectedImage
  let architecture: KernelImageArchitecture

  init(
    artifact: ImageVerification, entitlements: KernelEntitlements,
    image: [UInt8], inspected: InspectedImage, architecture: KernelImageArchitecture
  ) {
    self.artifact = artifact
    self.entitlements = entitlements
    self.image = image
    self.inspected = inspected
    self.architecture = architecture
  }

  /// The process-local half of execution admission for one scalable-vector
  /// scale. A nil result means this process scale may load the already
  /// admitted image; a non-nil result is the loader's exact refusal, normally
  /// `incompatibleProcessVScale` (`TVISA-RT-0002`). The function rereads no
  /// trust policy and performs no cryptographic work: those facts were fixed
  /// when this shared admission was produced.
  public func processScaleRefusal(_ processVScale: UInt8?) -> LoaderAdmissionRefusal? {
    image.withUnsafeBytes { file in
      nativeImageProcessScaleRefusal(
        inspected, file: file, machine: architecture.machine, processVScale: processVScale)
    }
  }

  /// Compose this shared admission with one process's scalable-vector scale.
  /// The result has exactly the one-shot execution-admission shape, but the
  /// cryptographic, train, CPU, entitlement and installation halves are not
  /// repeated: only the section 7.2 process-local scale comparison runs here.
  public func admissionForProcessScale(
    _ processVScale: UInt8?
  ) -> NativeImageExecutionAdmissionOutcome {
    if let refusal = processScaleRefusal(processVScale) { return .refused(refusal) }
    return .admitted(
      NativeImageExecutionAdmission(artifact: artifact, entitlements: entitlements))
  }
}

/// The complete admission outcome for one signed native image and one process
/// scale. Refusal preserves the loader's exact public cause, including its
/// runtime-report identity when the specification assigns one.
public enum NativeImageExecutionAdmissionOutcome {
  case admitted(NativeImageExecutionAdmission)
  case refused(LoaderAdmissionRefusal)
}

/// The machine-independent admission outcome for one signed native image.
/// Refusal preserves the loader's exact public cause before any process scale
/// is considered.
public enum NativeImageSharedAdmissionOutcome {
  case admitted(NativeImageSharedAdmission)
  case refused(LoaderAdmissionRefusal)
}

private enum NativeImageAdmissionScale {
  case process(UInt8?)
  case shared
}

private enum NativeImageLoaderAdmissionOutcome {
  case malformedRevocationList
  case admission(LoaderExecutionAdmission)
}

private struct NativeImageAdmissionArtifact {
  var verification: ImageVerification
  var inspected: InspectedImage
  var finalized: Bool
  var requiresEntry: Bool
  var addressLimit: UInt64
}

private func nativeImageAdmissionArtifact(
  image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole,
  finalizationEvidence: LoaderFinalizationEvidence?
) throws(NativeImageSignatureVerificationRejection) -> NativeImageAdmissionArtifact {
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
  return NativeImageAdmissionArtifact(
    verification: artifact.verification,
    inspected: inspected,
    finalized: artifact.verification.finalized,
    requiresEntry: role.hasEntry,
    addressLimit: role == .kernel ? kernelImageByteLimit : .max)
}

private func validateNativeImageAdmissionRoots(
  _ enrolledRoots: [NativeImageEnrolledRoot]
) throws(NativeImageSignatureVerificationRejection) {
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
}

/// Run one production loader admission over immutable hosted bytes with the
/// authentication workspace sized from those bytes. The helper is shared by
/// process-specific and machine-independent admission so the two surfaces
/// cannot diverge in signature, train, CPU, entitlement or installation
/// evidence; their only difference is the scalable-vector question passed to
/// the loader.
private func nativeImageLoaderAdmission(
  image: [UInt8], artifact: NativeImageAdmissionArtifact,
  architecture: KernelImageArchitecture,
  revocations: [UInt8], at: Int64, enrolledRoots: [NativeImageEnrolledRoot],
  currentTrain: LoaderTrainVersion,
  architectureBaselineSupported: Bool,
  trustedFeatures: [UInt8], scale: NativeImageAdmissionScale,
  authorizedEntitlements: [UInt8],
  signerContext: LoaderSignerContext,
  finalizationEvidence: LoaderFinalizationEvidence?
) throws(NativeImageSignatureVerificationRejection) -> LoaderExecutionAdmission {
  func bytes(_ count: Int) -> UnsafeMutableRawBufferPointer {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    return memory
  }

  let outcome = image.withUnsafeBytes { imageBytes in
    guard
      let scratchCount = signingInspectionScratchCount(
        imageBytes, machine: architecture.machine, addressLimit: artifact.addressLimit,
        finalized: artifact.finalized, requiresEntry: artifact.requiresEntry),
      let sizes = nativeImageAuthenticationBufferSizes(imageBytes, image: artifact.inspected)
    else { return NativeImageLoaderAdmissionOutcome.admission(.refused(.invalid)) }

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
        return NativeImageLoaderAdmissionOutcome.malformedRevocationList
      }
      return trustedFeatures.withUnsafeBytes { featureBytes in
        authorizedEntitlements.withUnsafeBytes { entitlementBytes in
          structuralScratch.withUnsafeMutableBufferPointer { scratch in
            let workspace = NativeImageAuthenticationWorkspace(
              signingMessage: buffers[0],
              identityScratch: identityScratch,
              ed25519LeafCertificate: buffers[1],
              mldsa65LeafCertificate: buffers[2],
              rootCertificate: buffers[3],
              ed25519LeafSubject: buffers[4],
              mldsa65LeafSubject: buffers[5],
              chainWorkA: buffers[6],
              chainWorkB: buffers[7],
              mldsaWork: mldsaWork)
            let trustStore = { (root: UnsafeRawBufferPointer) -> LoaderSignerClass? in
              for enrolledRoot in enrolledRoots
              where enrolledRootMatches(root, enrolledRoot.certificate) {
                return enrolledRoot.signerClass
              }
              return nil
            }
            let admission: LoaderExecutionAdmission
            switch scale {
            case .process(let processVScale):
              admission = nativeImageExecutionAdmission(
                imageBytes,
                machine: architecture.machine,
                addressLimit: artifact.addressLimit,
                finalized: artifact.finalized,
                requiresEntry: artifact.requiresEntry,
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
                authenticationWorkspace: workspace,
                trustStore: trustStore)
            case .shared:
              admission = nativeImageSharedAdmission(
                imageBytes,
                machine: architecture.machine,
                addressLimit: artifact.addressLimit,
                finalized: artifact.finalized,
                requiresEntry: artifact.requiresEntry,
                architectureBaselineSupported: architectureBaselineSupported,
                trustedFeatures: featureBytes,
                authorizedEntitlements: entitlementBytes,
                currentTrain: currentTrain,
                revocations: revocationList,
                at: at,
                signerContext: signerContext,
                finalizationEvidence: finalizationEvidence,
                scratch: scratch,
                authenticationWorkspace: workspace,
                trustStore: trustStore)
            }
            return NativeImageLoaderAdmissionOutcome.admission(admission)
          }
        }
      }
    }
  }

  switch outcome {
  case .malformedRevocationList: throw .malformedRevocationList
  case .admission(let admission): return admission
  }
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
  try validateNativeImageAdmissionRoots(enrolledRoots)
  let artifact = try nativeImageAdmissionArtifact(
    image: image, architecture: architecture, role: role,
    finalizationEvidence: finalizationEvidence)
  switch try nativeImageLoaderAdmission(
    image: image, artifact: artifact, architecture: architecture,
    revocations: revocations, at: at, enrolledRoots: enrolledRoots,
    currentTrain: currentTrain,
    architectureBaselineSupported: architectureBaselineSupported,
    trustedFeatures: trustedFeatures, scale: .process(processVScale),
    authorizedEntitlements: authorizedEntitlements,
    signerContext: signerContext,
    finalizationEvidence: finalizationEvidence)
  {
  case .admitted(_, let entitlements):
    return .admitted(
      NativeImageExecutionAdmission(
        artifact: artifact.verification, entitlements: entitlements))
  case .refused(let refusal):
    return .refused(refusal)
  }
}

/// Apply the machine-independent half of section 7.2 execution admission to
/// one hosted immutable image.
///
/// The evidence inputs are the same independent train, revocation-time,
/// architecture, CPU-feature, entitlement-policy and installation facts as
/// `admitNativeImageForExecution`, except that no process scalable-vector
/// scale is supplied. Success returns reusable shared evidence; each process
/// then asks `NativeImageSharedAdmission.processScaleRefusal` for its own
/// scale. This matches the kernel contract that an image is judged once for a
/// train rather than re-authenticating it for every process while still
/// preserving the exact per-process `TVISA-RT-0002` boundary.
public func admitNativeImageForSharedExecution(
  image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole = .kernel,
  revocations: [UInt8], at: Int64, enrolledRoots: [NativeImageEnrolledRoot],
  currentTrain: LoaderTrainVersion,
  architectureBaselineSupported: Bool,
  trustedFeatures: [UInt8],
  authorizedEntitlements: [UInt8],
  signerContext: LoaderSignerContext,
  finalizationEvidence: LoaderFinalizationEvidence? = nil
) throws(NativeImageSignatureVerificationRejection) -> NativeImageSharedAdmissionOutcome {
  try validateNativeImageAdmissionRoots(enrolledRoots)
  let artifact = try nativeImageAdmissionArtifact(
    image: image, architecture: architecture, role: role,
    finalizationEvidence: finalizationEvidence)
  switch try nativeImageLoaderAdmission(
    image: image, artifact: artifact, architecture: architecture,
    revocations: revocations, at: at, enrolledRoots: enrolledRoots,
    currentTrain: currentTrain,
    architectureBaselineSupported: architectureBaselineSupported,
    trustedFeatures: trustedFeatures, scale: .shared,
    authorizedEntitlements: authorizedEntitlements,
    signerContext: signerContext,
    finalizationEvidence: finalizationEvidence)
  {
  case .admitted(let inspected, let entitlements):
    return .admitted(
      NativeImageSharedAdmission(
        artifact: artifact.verification, entitlements: entitlements,
        image: image, inspected: inspected, architecture: architecture))
  case .refused(let refusal):
    return .refused(refusal)
  }
}
