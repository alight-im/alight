import TarwinSecurity

/// Validate only CPU, train, entitlement, revocation and signer-class policy
/// for a signing candidate. This is not image authentication or authority to
/// execute; use the authenticated composition before relying on admission.
/// `revocations` must be the security package's currently installed list for
/// the running train; its monotone update rule is established before this
/// point. An authenticated composition must validate the certificate chain
/// against the same list through
/// `validateCertificateChainSignaturesWithRevocations`. The signer class passed
/// here must come from validated trust evidence, never from image-controlled
/// bytes.
public func inspectSigningCandidatePolicyForExecution(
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

