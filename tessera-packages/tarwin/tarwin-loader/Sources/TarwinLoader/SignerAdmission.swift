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
/// `profile` is note 7's first byte. `finalized` is true only when the image
/// carries validated note-6 finalization evidence. Boot sets, probes and JIT
/// code memory are outside this native-image admission function.
public func nativeImageSignerAdmission(
  profile: UInt8, finalized: Bool, signerClass: LoaderSignerClass,
  context: LoaderSignerContext
) -> Bool {
  switch signerClass {
  case .tesseraRelease:
    return true
  case .device:
    return finalized && context.deviceKeyIsThisDevice
  case .developer:
    return context.developerMode
  case .userPlatform:
    return context.installationKind == .standard && profile == 1
  }
}

/// Validate a signing candidate for CPU, train, entitlement and signer-class
/// admission. Signature and certificate-chain verification remain separate;
/// the signer class passed here must come from that validated trust evidence,
/// never from image-controlled bytes.
public func inspectSigningCandidateForExecution(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer, processVScale: UInt8?,
  authorizedEntitlements: UnsafeRawBufferPointer,
  currentTrain: LoaderTrainVersion, signerClass: LoaderSignerClass,
  signerContext: LoaderSignerContext, scratch: UnsafeMutableBufferPointer<BlakeCv>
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
    nativeImageSignerAdmission(
      profile: bytes[profile.lowerBound], finalized: image.notes.finalizer != nil,
      signerClass: signerClass, context: signerContext)
  else { return nil }
  return image
}
