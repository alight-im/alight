import TarwinSecurity

/// Installation kind established independently by boot measurement and enrollment.
public enum LoaderInstallationKind {
  case certified
  case standard
}

/// Trust-store class of a validated certificate chain or key. The class is
/// independent evidence; image bytes never choose it.
public enum LoaderSignerClass {
  case tesseraRelease
  case device
  case developer
  case userPlatform
}

/// Independent hashes of the TVISA input and `libtirrt` build whose finalization
/// produced one native image. BLAKE3 digest words use the note's little-endian order.
public struct LoaderFinalizationEvidence {
  public let tvisaInput: BlakeCv
  public let libtirrtBuild: BlakeCv

  public init(tvisaInput: BlakeCv, libtirrtBuild: BlakeCv) {
    self.tvisaInput = tvisaInput
    self.libtirrtBuild = libtirrtBuild
  }
}

func blakeCvAt(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> BlakeCv {
  let r = ELFReader(bytes: bytes)
  return BlakeCv(
    w0: r.u32(at), w1: r.u32(at + 4), w2: r.u32(at + 8), w3: r.u32(at + 12),
    w4: r.u32(at + 16), w5: r.u32(at + 20), w6: r.u32(at + 24), w7: r.u32(at + 28))
}

/// Check note 6's two BLAKE3-256 hashes against independently established
/// finalization evidence. The note carries the TVISA-input hash first and the
/// `libtirrt` build hash second.
public func loaderFinalizationEvidenceMatches(
  _ bytes: UnsafeRawBufferPointer, note: Range<Int>, evidence: LoaderFinalizationEvidence
) -> Bool {
  guard note.count == 64, note.lowerBound >= 0, note.upperBound <= bytes.count else { return false }
  return blakeCvAt(bytes, note.lowerBound).matches(evidence.tvisaInput)
    && blakeCvAt(bytes, note.lowerBound + 32).matches(evidence.libtirrtBuild)
}

/// Device policy evidence needed by the §25.3 signer acceptance matrix.
public struct LoaderSignerContext {
  public let installationKind: LoaderInstallationKind
  public let deviceKeyIsThisDevice: Bool
  public let developerMode: Bool

  public init(
    installationKind: LoaderInstallationKind, deviceKeyIsThisDevice: Bool, developerMode: Bool
  ) {
    self.installationKind = installationKind
    self.deviceKeyIsThisDevice = deviceKeyIsThisDevice
    self.developerMode = developerMode
  }
}

/// Apply Tarwin §25.3's signer acceptance matrix to one native image.
/// `profile` is note 7's first byte. `validatedFinalization` is true only when
/// note 6 was checked against independent finalization evidence. Boot sets,
/// probes and JIT code memory are outside this native-image admission function.
public func nativeImageSignerAdmission(
  profile: UInt8, validatedFinalization: Bool, signerClass: LoaderSignerClass,
  context: LoaderSignerContext
) -> Bool {
  switch signerClass {
  case .tesseraRelease:
    return true
  case .device:
    return validatedFinalization && context.deviceKeyIsThisDevice
  case .developer:
    return context.developerMode
  case .userPlatform:
    return context.installationKind == .standard && profile == 1
  }
}

/// Validate a signing candidate for CPU, train, entitlement, revocation and
/// signer-class admission. `revocations` must be the security package's
/// currently installed list for the running train; its monotone update rule is
/// established before this point. Signature and certificate-chain verification
/// remain separate, but that chain validation must use the same revocation
/// list through `validateCertificateChainSignaturesWithRevocations`. The
/// signer class passed here must come from validated trust evidence, never
/// from image-controlled bytes.
public func inspectSigningCandidateForExecution(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer, processVScale: UInt8?,
  authorizedEntitlements: UnsafeRawBufferPointer,
  currentTrain: LoaderTrainVersion, revocations: RevocationList,
  signerClass: LoaderSignerClass,
  signerContext: LoaderSignerContext,
  finalizationEvidence: LoaderFinalizationEvidence?, scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> InspectedImage? {
  guard
    let image = inspectSigningCandidateForCPU(
      bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
      requiresEntry: requiresEntry, architectureBaselineSupported: architectureBaselineSupported,
      trustedFeatures: trustedFeatures, processVScale: processVScale,
      authorizedEntitlements: authorizedEntitlements,
      currentTrain: currentTrain, scratch: scratch),
    let profile = image.notes.profile, profile.lowerBound >= 0,
    profile.upperBound <= bytes.count, profile.count == 2,
    let buildID = image.notes.buildID,
    !nativeImageBuildIdentifierRevoked(bytes, note: buildID, revocations: revocations)
  else { return nil }
  var validatedFinalization = false
  if let note = image.notes.finalizer, let evidence = finalizationEvidence {
    validatedFinalization = loaderFinalizationEvidenceMatches(bytes, note: note, evidence: evidence)
  }
  guard nativeImageSignerAdmission(
    profile: bytes[profile.lowerBound], validatedFinalization: validatedFinalization,
    signerClass: signerClass, context: signerContext)
  else { return nil }
  return image
}

/// Kernel execution admission using the train's canonical immutable
/// revocation member. This overload is the no-copy load path; the wire member
/// has already been authenticated as part of the train and validated into a
/// `RevocationWireList` at installation.
public func inspectSigningCandidateForExecution(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer, processVScale: UInt8?,
  authorizedEntitlements: UnsafeRawBufferPointer,
  currentTrain: LoaderTrainVersion, revocations: RevocationWireList,
  signerClass: LoaderSignerClass,
  signerContext: LoaderSignerContext,
  finalizationEvidence: LoaderFinalizationEvidence?, scratch: UnsafeMutableBufferPointer<BlakeCv>
) -> InspectedImage? {
  guard
    let image = inspectSigningCandidateForCPU(
      bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
      requiresEntry: requiresEntry, architectureBaselineSupported: architectureBaselineSupported,
      trustedFeatures: trustedFeatures, processVScale: processVScale,
      authorizedEntitlements: authorizedEntitlements,
      currentTrain: currentTrain, scratch: scratch),
    let profile = image.notes.profile, profile.lowerBound >= 0,
    profile.upperBound <= bytes.count, profile.count == 2,
    let buildID = image.notes.buildID,
    !nativeImageBuildIdentifierRevoked(bytes, note: buildID, revocations: revocations)
  else { return nil }
  var validatedFinalization = false
  if let note = image.notes.finalizer, let evidence = finalizationEvidence {
    validatedFinalization = loaderFinalizationEvidenceMatches(bytes, note: note, evidence: evidence)
  }
  guard nativeImageSignerAdmission(
    profile: bytes[profile.lowerBound], validatedFinalization: validatedFinalization,
    signerClass: signerClass, context: signerContext)
  else { return nil }
  return image
}
