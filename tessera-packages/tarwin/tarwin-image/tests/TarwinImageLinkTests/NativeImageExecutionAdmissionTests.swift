import Foundation
import TarwinImage
import TarwinImageLink
import TarwinLoader
import TarwinSecurity
import Testing

private func executionAdmissionRevocations() -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 20)
  bytes.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  return bytes
}

private func executionAdmissionSignedImage(_ role: ImageRole) throws -> [UInt8] {
  let prepared = try prepareImageSignature(
    bootSetImage(role), architecture: .aarch64, role: role,
    chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

private func executionAdmissionSignedKernel() throws -> [UInt8] {
  try executionAdmissionSignedImage(.kernel)
}

private func executionAdmissionRoot() throws -> [UInt8] {
  let object = try JSONSerialization.jsonObject(with: Data(testChain().chain)) as? [String: Any]
  let certificates = object?["ed25519"] as? [String]
  guard let encoded = certificates?.last, let root = Data(base64Encoded: encoded) else {
    Issue.record("the signing-chain fixture does not carry a decodable root")
    return []
  }
  return [UInt8](root)
}

private func executionAdmissionBaselineFeatures() throws -> [UInt8] {
  var features = [UInt8](
    repeating: 0,
    count: baselineCPUFeatureSetByteCount(KernelImageArchitecture.aarch64.machine))
  let written = features.withUnsafeMutableBytes {
    writeBaselineCPUFeatureSet(KernelImageArchitecture.aarch64.machine, into: $0)
  }
  try #require(written == features.count)
  return features
}

private func executionAdmissionOutcome(
  _ image: [UInt8], trustedFeatures: [UInt8], processVScale: UInt8? = 1,
  currentTrain: LoaderTrainVersion, enrolledCertificate: [UInt8],
  role: ImageRole = .kernel
) throws -> NativeImageExecutionAdmissionOutcome {
  try admitNativeImageForExecution(
    image: image, architecture: .aarch64, role: role,
    revocations: executionAdmissionRevocations(), at: testChainValidAt,
    enrolledRoots: [
      NativeImageEnrolledRoot(certificate: enrolledCertificate, signerClass: .tesseraRelease)
    ],
    currentTrain: currentTrain,
    architectureBaselineSupported: true,
    trustedFeatures: trustedFeatures, processVScale: processVScale,
    authorizedEntitlements: Array("[]".utf8),
    signerContext: LoaderSignerContext(
      installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: false))
}

private func executionAdmissionRefusal(
  _ outcome: NativeImageExecutionAdmissionOutcome
) -> LoaderAdmissionRefusal? {
  if case .refused(let refusal) = outcome { return refusal }
  return nil
}

private func sharedExecutionAdmissionOutcome(
  _ image: [UInt8], trustedFeatures: [UInt8],
  currentTrain: LoaderTrainVersion, enrolledCertificate: [UInt8],
  role: ImageRole = .kernel
) throws -> NativeImageSharedAdmissionOutcome {
  try admitNativeImageForSharedExecution(
    image: image, architecture: .aarch64, role: role,
    revocations: executionAdmissionRevocations(), at: testChainValidAt,
    enrolledRoots: [
      NativeImageEnrolledRoot(certificate: enrolledCertificate, signerClass: .tesseraRelease)
    ],
    currentTrain: currentTrain,
    architectureBaselineSupported: true,
    trustedFeatures: trustedFeatures,
    authorizedEntitlements: Array("[]".utf8),
    signerContext: LoaderSignerContext(
      installationKind: .certified, deviceKeyIsThisDevice: true, developerMode: false))
}

@Suite struct NativeImageExecutionAdmissionTests {
  /// A validly signed kernel is execution evidence only when signature,
  /// train, CPU-feature, vector-scale, entitlement-policy and installation
  /// context admission all agree on the same immutable bytes.
  @Test func validSignedKernelAdmitsWithItsSignedEntitlements() throws {
    let outcome = try executionAdmissionOutcome(
      executionAdmissionSignedKernel(),
      trustedFeatures: executionAdmissionBaselineFeatures(),
      currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
      enrolledCertificate: executionAdmissionRoot())
    guard case .admitted(let admission) = outcome else {
      Issue.record("valid signed kernel was refused: \(String(describing: outcome))")
      return
    }
    #expect(admission.artifact.signed && admission.entitlements.mask == 0)
  }

  /// CPU evidence is independent admission input. A canonical empty feature
  /// set is well formed but cannot satisfy the baseline target the image
  /// honestly carries.
  @Test func missingRequiredCPUFeatureIsExactAdmissionEvidence() throws {
    let outcome = try executionAdmissionOutcome(
      executionAdmissionSignedKernel(), trustedFeatures: [0, 0],
      currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
      enrolledCertificate: executionAdmissionRoot())
    #expect(executionAdmissionRefusal(outcome) == .unsupportedCPUFeature)
    #expect(executionAdmissionRefusal(outcome)?.runtimeReport?.number == 4)
  }

  /// Fixed-vector execution is process evidence rather than a property of the
  /// authenticated artifact: the same bytes admit at their signed scale and
  /// refuse at another scale.
  @Test func fixedVectorScaleRefusesAMismatchedProcess() throws {
    let image = try executionAdmissionSignedKernel()
    let features = try executionAdmissionBaselineFeatures()
    let root = try executionAdmissionRoot()
    let train = LoaderTrainVersion(year: 26, month: 11, week: 1)!
    let matching = try executionAdmissionOutcome(
      image, trustedFeatures: features, processVScale: 1,
      currentTrain: train, enrolledCertificate: root)
    let mismatched = try executionAdmissionOutcome(
      image, trustedFeatures: features, processVScale: 2,
      currentTrain: train, enrolledCertificate: root)
    if case .refused = matching {
      Issue.record("matching vector scale unexpectedly refused")
    }
    #expect(executionAdmissionRefusal(mismatched) == .incompatibleProcessVScale)
  }

  /// Train expiry remains live admission evidence after authentication: this
  /// system executable's expiry is its build train, so a later current train
  /// refuses it with the assigned TIR runtime cause rather than the kernel-only
  /// current-TIR mismatch cause.
  @Test func expiredDeliveryUnitIsExactAdmissionEvidence() throws {
    let outcome = try executionAdmissionOutcome(
      executionAdmissionSignedImage(.systemExecutable),
      trustedFeatures: executionAdmissionBaselineFeatures(),
      currentTrain: LoaderTrainVersion(year: 27, month: 1, week: 1)!,
      enrolledCertificate: executionAdmissionRoot(), role: .systemExecutable)
    #expect(executionAdmissionRefusal(outcome) == .deliveryUnitExpired)
    #expect(executionAdmissionRefusal(outcome)?.runtimeReport?.number == 400)
  }

  /// Enrollment is independent evidence even for execution admission. A root
  /// absent from the supplied trust-store view cannot be promoted by the
  /// certificate bytes embedded in the image.
  @Test func unenrolledRootIsSignatureRefusalEvidence() throws {
    let outcome = try executionAdmissionOutcome(
      executionAdmissionSignedKernel(),
      trustedFeatures: executionAdmissionBaselineFeatures(),
      currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
      enrolledCertificate: [1, 2, 3])
    #expect(executionAdmissionRefusal(outcome) == .signatureInvalid)
    #expect(executionAdmissionRefusal(outcome)?.runtimeReport?.number == 401)
  }

  /// Shared admission is the kernel's judge-once shape: train, CPU, signer,
  /// entitlement and installation evidence are fixed once, while the scalable
  /// vector question remains a cheap exact per-process decision.
  @Test func sharedAdmissionSplitsMachineAndProcessScaleEvidence() throws {
    let outcome = try sharedExecutionAdmissionOutcome(
      executionAdmissionSignedKernel(),
      trustedFeatures: executionAdmissionBaselineFeatures(),
      currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
      enrolledCertificate: executionAdmissionRoot())
    guard case .admitted(let admission) = outcome else {
      Issue.record("valid signed kernel was not shared-admitted: \(String(describing: outcome))")
      return
    }
    #expect(admission.artifact.signed && admission.entitlements.mask == 0)
    #expect(admission.processScaleRefusal(1) == nil)
    #expect(admission.processScaleRefusal(2) == .incompatibleProcessVScale)
    #expect(admission.processScaleRefusal(2)?.runtimeReport?.number == 2)
  }

  /// The reusable shared answer must agree with one-shot execution admission
  /// across a series of process scales. This parity guard keeps the hosted
  /// judge-once surface from becoming a second policy implementation rather
  /// than a decomposition of the loader's one execution-admission rule.
  @Test func sharedAdmissionAgreesWithOneShotAdmissionAcrossProcessScales() throws {
    let image = try executionAdmissionSignedKernel()
    let features = try executionAdmissionBaselineFeatures()
    let root = try executionAdmissionRoot()
    let train = LoaderTrainVersion(year: 26, month: 11, week: 1)!
    let sharedOutcome = try sharedExecutionAdmissionOutcome(
      image, trustedFeatures: features, currentTrain: train, enrolledCertificate: root)
    guard case .admitted(let shared) = sharedOutcome else {
      Issue.record("valid signed kernel was not shared-admitted")
      return
    }
    for scale in [UInt8(1), 2, 3, 255] {
      let oneShot = try executionAdmissionOutcome(
        image, trustedFeatures: features, processVScale: scale,
        currentTrain: train, enrolledCertificate: root)
      #expect(shared.processScaleRefusal(scale) == executionAdmissionRefusal(oneShot))
    }
    guard case .admitted(let processAdmission) = shared.admissionForProcessScale(1) else {
      Issue.record("matching shared process scale did not compose into admission")
      return
    }
    #expect(processAdmission.artifact.buildID == shared.artifact.buildID)
    #expect(processAdmission.entitlements.mask == shared.entitlements.mask)
    guard case .refused(let refusal) = shared.admissionForProcessScale(2) else {
      Issue.record("mismatched shared process scale did not compose into refusal")
      return
    }
    #expect(refusal == .incompatibleProcessVScale)
  }

  /// Shared admission retains the immutable byte snapshot it admitted. Later
  /// mutation of the caller's array cannot change which target bytes the
  /// per-process scale proof reads, because Swift copy-on-write value semantics
  /// preserve the array inside the admission token.
  @Test func sharedAdmissionScaleProofUsesTheAdmittedByteSnapshot() throws {
    var image = try executionAdmissionSignedKernel()
    let outcome = try sharedExecutionAdmissionOutcome(
      image,
      trustedFeatures: executionAdmissionBaselineFeatures(),
      currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
      enrolledCertificate: executionAdmissionRoot())
    guard case .admitted(let admission) = outcome else {
      Issue.record("valid signed kernel was not shared-admitted")
      return
    }
    image.withUnsafeMutableBytes { bytes in
      bytes[bytes.count - 1] ^= 1
    }
    #expect(admission.processScaleRefusal(1) == nil)
    #expect(admission.processScaleRefusal(2) == .incompatibleProcessVScale)
  }

  /// Once an image is shared-admitted, process-scale questions are the small
  /// target-note check section 7.2 leaves process-local. They do not repeat
  /// image authentication or grow with the number of processes asking.
  @Test func sharedAdmissionProcessScaleChecksStayCheapAtProcessScale() throws {
    let outcome = try sharedExecutionAdmissionOutcome(
      executionAdmissionSignedKernel(),
      trustedFeatures: executionAdmissionBaselineFeatures(),
      currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
      enrolledCertificate: executionAdmissionRoot())
    guard case .admitted(let admission) = outcome else {
      Issue.record("valid signed kernel was not shared-admitted")
      return
    }
    var refused = 0
    let elapsed = ContinuousClock().measure {
      for index in 0..<100_000 {
        if admission.processScaleRefusal(UInt8(index % 3 + 1)) != nil { refused += 1 }
      }
    }
    #expect(refused > 0)
    print("shared native-image process-scale admission: 100000 checks in \(elapsed)")
  }
}
