import TarwinSecurity

/// Which specification assigns a runtime report number.
public enum LoaderRuntimeReportFamily: Equatable, Sendable {
  /// `TIR-RT-nnnn` (TIR.md).
  case tir
  /// `TVISA-RT-nnnn` (TVISA.md).
  case tvisa
}

/// The identity of a runtime report: the family and its four-digit number.
public struct LoaderRuntimeReport: Equatable, Sendable {
  public let family: LoaderRuntimeReportFamily
  public let number: UInt16

  public init(family: LoaderRuntimeReportFamily, number: UInt16) {
    self.family = family
    self.number = number
  }
}

/// Why the loader refused to admit an image for execution (Tarwin.md section
/// 7.2, steps 1 and 2).
public enum LoaderAdmissionRefusal: Equatable, Sendable {
  /// The image or the caller's evidence is malformed. No runtime report is
  /// assigned to this: such bytes are not an image the reports describe.
  case invalid
  /// The signature evidence does not verify against the trust store for the
  /// image's profile on this installation: `TIR-RT-0401`.
  case signatureInvalid
  /// The delivery unit's expiry train has passed: `TIR-RT-0400`.
  case deliveryUnitExpired
  /// The image was built for another train: `TIR-RT-0402`.
  case builtForAnotherTrain
  /// The CPU lacks a feature the image's target requires: `TVISA-RT-0004`.
  case unsupportedCPUFeature
  /// The image's fixed `svec` scale is not the process's: `TVISA-RT-0002`.
  case incompatibleProcessVScale
  /// The authentic image claims an entitlement its signer's policy does not
  /// authorize, or one its profile may never carry (section 25.4). No runtime
  /// report is assigned.
  case entitlementsNotAuthorized

  /// The runtime report the specification assigns to this refusal, if any.
  public var runtimeReport: LoaderRuntimeReport? {
    switch self {
    case .invalid, .entitlementsNotAuthorized: return nil
    case .deliveryUnitExpired: return LoaderRuntimeReport(family: .tir, number: 400)
    case .signatureInvalid: return LoaderRuntimeReport(family: .tir, number: 401)
    case .builtForAnotherTrain: return LoaderRuntimeReport(family: .tir, number: 402)
    case .incompatibleProcessVScale: return LoaderRuntimeReport(family: .tvisa, number: 2)
    case .unsupportedCPUFeature: return LoaderRuntimeReport(family: .tvisa, number: 4)
    }
  }
}

public enum LoaderExecutionAdmission {
  /// The image, and the kernel entitlements its signed note grants it. The
  /// process's effective entitlements are this mask intersected with its job
  /// ceiling (section 9.5); there is no other source for them.
  case admitted(InspectedImage, KernelEntitlements)
  case refused(LoaderAdmissionRefusal)
}

/// Complete native-image execution admission with the cause of a refusal:
/// structural validation, canonical build-identity recomputation, hybrid
/// signature and certificate-chain authentication, train revocation,
/// finalization evidence, the section 25.3 signer acceptance matrix, train
/// admission, CPU-feature and `svec` admission, and entitlement policy.
///
/// Checks run in the order of section 7.2. The signature is judged first, so
/// every later cause is derived from notes that are already authentic: an
/// unsigned or altered image is always `signatureInvalid` and can never choose
/// which report the kernel raises by editing its own train or target note. A
/// signer class the installation does not accept for this profile is a
/// signature that does not verify against that profile's trust store.
///
/// The signer class comes only from `trustStore`, given the exact common root
/// decoded from the image's chain; a caller cannot authenticate one chain and
/// apply another's authority. Successful execution still requires the separate
/// loader-record, paging and W^X installation steps.
public func nativeImageExecutionAdmission(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer, processVScale: UInt8?,
  authorizedEntitlements: UnsafeRawBufferPointer,
  currentTrain: LoaderTrainVersion, revocations: RevocationWireList, at: Int64,
  signerContext: LoaderSignerContext,
  finalizationEvidence: LoaderFinalizationEvidence?,
  scratch: UnsafeMutableBufferPointer<BlakeCv>,
  authenticationWorkspace: NativeImageAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> LoaderSignerClass?
) -> LoaderExecutionAdmission {
  executionAdmission(
    bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
    requiresEntry: requiresEntry, architectureBaselineSupported: architectureBaselineSupported,
    trustedFeatures: trustedFeatures, scale: .process(processVScale),
    authorizedEntitlements: authorizedEntitlements, currentTrain: currentTrain,
    revocations: revocations, at: at, signerContext: signerContext,
    finalizationEvidence: finalizationEvidence, scratch: scratch,
    authenticationWorkspace: authenticationWorkspace, trustStore: trustStore)
}

/// Execution admission of an image for every process of the machine: all of
/// `nativeImageExecutionAdmission` but the comparison of a fixed `svec`
/// scale with one process's (`TVISA-RT-0002`), which is the only step whose
/// answer differs between processes. The target note's scalable-vector
/// fields are still validated. A kernel judges an image this way once for a
/// train (section 7.2, last paragraph) and then asks
/// `nativeImageProcessScaleRefusal` for each process that loads it.
public func nativeImageSharedAdmission(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer,
  authorizedEntitlements: UnsafeRawBufferPointer,
  currentTrain: LoaderTrainVersion, revocations: RevocationWireList, at: Int64,
  signerContext: LoaderSignerContext,
  finalizationEvidence: LoaderFinalizationEvidence?,
  scratch: UnsafeMutableBufferPointer<BlakeCv>,
  authenticationWorkspace: NativeImageAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> LoaderSignerClass?
) -> LoaderExecutionAdmission {
  executionAdmission(
    bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
    requiresEntry: requiresEntry, architectureBaselineSupported: architectureBaselineSupported,
    trustedFeatures: trustedFeatures, scale: .everyProcess,
    authorizedEntitlements: authorizedEntitlements, currentTrain: currentTrain,
    revocations: revocations, at: at, signerContext: signerContext,
    finalizationEvidence: finalizationEvidence, scratch: scratch,
    authenticationWorkspace: authenticationWorkspace, trustStore: trustStore)
}

/// The process's half of admitting an image `nativeImageSharedAdmission`
/// admitted: nil when the process may load it, otherwise the refusal
/// (`incompatibleProcessVScale` is `TVISA-RT-0002`). `image` and `file` are
/// the admitted image and its unchanged bytes.
public func nativeImageProcessScaleRefusal(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16, processVScale: UInt8?
) -> LoaderAdmissionRefusal? {
  guard let target = image.notes.target, target.lowerBound >= 0, target.upperBound <= file.count
  else { return .invalid }
  switch targetSVecAdmission(
    UnsafeRawBufferPointer(rebasing: file[target]), machine: machine, processVScale: processVScale)
  {
  case .admitted: return nil
  case .invalid: return .invalid
  case .incompatibleProcessVScale: return .incompatibleProcessVScale
  }
}

/// Whose scalable-vector scale an admission compares the image's with.
private enum AdmissionScale {
  case process(UInt8?)
  /// No process yet: the image's own fixed scale stands in, so the target
  /// note is validated and the comparison is left to each process.
  case everyProcess
}

private func executionAdmission(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer, scale: AdmissionScale,
  authorizedEntitlements: UnsafeRawBufferPointer,
  currentTrain: LoaderTrainVersion, revocations: RevocationWireList, at: Int64,
  signerContext: LoaderSignerContext,
  finalizationEvidence: LoaderFinalizationEvidence?,
  scratch: UnsafeMutableBufferPointer<BlakeCv>,
  authenticationWorkspace: NativeImageAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> LoaderSignerClass?
) -> LoaderExecutionAdmission {
  guard architectureBaselineSupported,
    let imageMemory = relocationExtent(bytes.baseAddress, bytes.count),
    let trustedMemory = relocationExtent(trustedFeatures.baseAddress, trustedFeatures.count),
    let policyMemory = relocationExtent(
      authorizedEntitlements.baseAddress, authorizedEntitlements.count),
    !imageMemory.overlaps(trustedMemory), !imageMemory.overlaps(policyMemory)
  else { return .refused(.invalid) }
  let image: InspectedImage
  let signingRoot: BlakeCv
  switch diagnosedSigningCandidate(
    bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
    requiresEntry: requiresEntry, scratch: scratch)
  {
  case .parsed(let parsed, _, _, let root):
    image = parsed
    signingRoot = root
  case .malformed: return .refused(.invalid)
  // Bytes changed after signing: the signature no longer covers this image.
  case .contentAltered: return .refused(.signatureInvalid)
  }
  guard
    let target = image.notes.target, let train = image.notes.train,
    let profile = image.notes.profile, let entitlements = image.notes.entitlements,
    train.lowerBound >= 0, train.upperBound <= bytes.count,
    target.lowerBound >= 0, target.upperBound <= bytes.count,
    entitlements.lowerBound >= 0, entitlements.upperBound <= bytes.count,
    profile.lowerBound >= 0, profile.upperBound <= bytes.count, profile.count == 2
  else { return .refused(.invalid) }

  // Step 1: signature against the trust store for the image's profile.
  let signerClass: LoaderSignerClass
  switch nativeImageAuthentication(
    bytes, image: image, signingRoot: signingRoot, revocations: revocations, at: at,
    workspace: authenticationWorkspace, trustStore: trustStore)
  {
  case .authenticated(let authenticated): signerClass = authenticated
  case .invalid: return .refused(.invalid)
  case .signatureInvalid: return .refused(.signatureInvalid)
  }
  var validatedFinalization = false
  if let note = image.notes.finalizer, let evidence = finalizationEvidence {
    validatedFinalization = loaderFinalizationEvidenceMatches(bytes, note: note, evidence: evidence)
  }
  guard
    nativeImageSignerAdmission(
      profile: bytes[profile.lowerBound], validatedFinalization: validatedFinalization,
      signerClass: signerClass, context: signerContext)
  else { return .refused(.signatureInvalid) }

  // Step 1, continued: expiry and train, from the now-authentic note 4.
  switch trainNoteAdmission(
    UnsafeRawBufferPointer(rebasing: bytes[train]), profile: bytes[profile.lowerBound],
    current: currentTrain)
  {
  case .admitted: break
  case .invalid: return .refused(.invalid)
  case .deliveryUnitExpired: return .refused(.deliveryUnitExpired)
  case .builtForAnotherTrain: return .refused(.builtForAnotherTrain)
  }

  // Step 2: CPU features, then the process's scalable-vector mode.
  let targetBytes = UnsafeRawBufferPointer(rebasing: bytes[target])
  switch targetFeatureSetAdmission(targetBytes, machine: machine, trustedFeatures: trustedFeatures) {
  case .admitted: break
  case .invalid: return .refused(.invalid)
  case .unsupportedCPUFeature: return .refused(.unsupportedCPUFeature)
  }
  let processVScale: UInt8?
  switch scale {
  case .process(let fixed): processVScale = fixed
  case .everyProcess:
    // The note passed `targetFeatureSetAdmission`, so it has its two last
    // bytes: the mode and the scale.
    let fixed = targetBytes.count >= 2 && targetBytes[targetBytes.count - 2] == 1
    processVScale = fixed ? targetBytes[targetBytes.count - 1] : nil
  }
  switch targetSVecAdmission(targetBytes, machine: machine, processVScale: processVScale) {
  case .admitted: break
  case .invalid: return .refused(.invalid)
  case .incompatibleProcessVScale: return .refused(.incompatibleProcessVScale)
  }

  guard
    let granted = admittedKernelEntitlements(
      UnsafeRawBufferPointer(rebasing: bytes[entitlements]), profile: bytes[profile.lowerBound],
      authorizedEntitlements: authorizedEntitlements)
  else { return .refused(.entitlementsNotAuthorized) }
  return .admitted(image, granted)
}
