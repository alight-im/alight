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
}
