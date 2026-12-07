import TarwinSecurity

// The security service's user platform-key enrollment plane (Tarwin.md
// sections 25.1 and 25.5). The canonical `TPK1` writer proves possession and
// memory shape, but enrollment is also a trust-store lifecycle operation:
// only the security service holding the boot-created Security resource may
// reach it through the kernel service boundary. This file makes that outer
// authority, validation order and failure behaviour one copied-operation
// contract rather than leaving each call provider to assemble them.

/// One copied user platform-key enrollment request.
///
/// Every byte interval is pinned service memory for the duration of the
/// operation, never a user pointer. `output` is exactly one canonical `TPK1`
/// record for the root certificate length. `work` is the ML-DSA-65
/// verification scratch of at least `mldsa65VerificationWorkCount` words.
/// Inputs may share memory with one another when they are only read, but no
/// input may overlap the output and no input or output may overlap the
/// mutable scratch.
public struct SecurityServicePlatformKeyEnrollmentRequest {
  public let installationKind: InstallationKind
  public let rootDER: UnsafeRawBufferPointer
  public let ed25519PublicKey: UnsafeRawBufferPointer
  public let mldsaPublicKey: UnsafeRawBufferPointer
  public let ed25519Signature: UnsafeRawBufferPointer
  public let mldsaSignature: UnsafeRawBufferPointer
  public let output: UnsafeMutableRawBufferPointer
  public let work: UnsafeMutableBufferPointer<Int32>

  public init(
    installationKind: InstallationKind,
    rootDER: UnsafeRawBufferPointer,
    ed25519PublicKey: UnsafeRawBufferPointer,
    mldsaPublicKey: UnsafeRawBufferPointer,
    ed25519Signature: UnsafeRawBufferPointer,
    mldsaSignature: UnsafeRawBufferPointer,
    output: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) {
    self.installationKind = installationKind
    self.rootDER = rootDER
    self.ed25519PublicKey = ed25519PublicKey
    self.mldsaPublicKey = mldsaPublicKey
    self.ed25519Signature = ed25519Signature
    self.mldsaSignature = mldsaSignature
    self.output = output
    self.work = work
  }
}

/// The exact outcome of one platform-key enrollment operation. Every failure
/// is write-nothing. `proofInvalid` covers both a wrong proof signature and
/// proof bytes that are structurally unusable after the request's canonical
/// shape has already passed; like a wrong user-key credential, it carries no
/// partial trust-store mutation.
public enum SecurityServicePlatformKeyEnrollmentOutcome: Equatable, Sendable {
  case enrolled
  case applicationCaller
  case missingSecurityResource
  case wrongService
  /// A certified installation never enrolls a user platform key. This is
  /// decided before certificate shape or proof verification cost is spent.
  case installationRefused
  /// Length, reserved-capacity, scratch or memory-isolation shape is not the
  /// one canonical operation request.
  case malformedRequest
  /// The hybrid proof of possession did not verify over the canonical
  /// transcript.
  case proofInvalid
}

private func platformEnrollmentAdmissionOutcome(
  _ admission: SecurityOperationAdmission
) -> SecurityServicePlatformKeyEnrollmentOutcome? {
  switch admission {
  case .admitted: return nil
  case .applicationCaller: return .applicationCaller
  case .missingSecurityResource: return .missingSecurityResource
  case .wrongService: return .wrongService
  }
}

private func platformEnrollmentWorkDisjoint(
  _ work: UnsafeMutableBufferPointer<Int32>, from bytes: UnsafeRawBufferPointer
) -> Bool {
  memoryMutableBufferDisjoint(work, from: bytes)
}

private func platformEnrollmentCanonicalShape(
  _ request: SecurityServicePlatformKeyEnrollmentRequest
) -> Bool {
  guard
    let recordBytes = platformKeyEnrollmentByteCount(derBytes: request.rootDER.count),
    request.output.count == recordBytes,
    request.ed25519PublicKey.count == 32,
    request.mldsaPublicKey.count == mldsa65PublicKeyByteCount,
    request.ed25519Signature.count == 64,
    request.mldsaSignature.count == mldsa65SignatureByteCount,
    request.work.count >= mldsa65VerificationWorkCount,
    outputDisjoint(from: request.rootDER, into: request.output),
    outputDisjoint(from: request.ed25519PublicKey, into: request.output),
    outputDisjoint(from: request.mldsaPublicKey, into: request.output),
    outputDisjoint(from: request.ed25519Signature, into: request.output),
    outputDisjoint(from: request.mldsaSignature, into: request.output),
    platformEnrollmentWorkDisjoint(request.work, from: request.rootDER),
    platformEnrollmentWorkDisjoint(request.work, from: request.ed25519PublicKey),
    platformEnrollmentWorkDisjoint(request.work, from: request.mldsaPublicKey),
    platformEnrollmentWorkDisjoint(request.work, from: request.ed25519Signature),
    platformEnrollmentWorkDisjoint(request.work, from: request.mldsaSignature),
    platformEnrollmentWorkDisjoint(
      request.work,
      from: UnsafeRawBufferPointer(
        start: request.output.baseAddress, count: request.output.count))
  else { return false }
  return true
}

/// Perform one copied user platform-key enrollment through the security
/// service.
///
/// The evaluation order is part of the contract. First the direct caller is
/// proved to be the security service holding the boot-created Security
/// resource; applications are refused even if a transfer bug gives one such a
/// handle. A certified installation is then refused before certificate shape
/// or cryptographic cost is consumed. Only after those authority decisions
/// must the request be canonical: exact key, signature, record-output and
/// scratch lengths, and mutable scratch isolated from every input and from
/// the output. Finally the canonical writer verifies the hybrid proof of
/// possession and writes the one `TPK1` record. Since every non-proof refusal
/// has already been excluded, a false writer result at that point is exactly
/// proof failure.
///
/// The operation consumes no machine randomness and records no request
/// history. Its cost is bounded by the fixed certificate-size and proof
/// format rather than by prior enrollments. Success returns `.enrolled` and
/// the output is complete; every other outcome leaves the output byte-for-byte
/// unchanged.
public func performSecurityServicePlatformKeyEnrollment(
  _ request: SecurityServicePlatformKeyEnrollmentRequest,
  securityResourceAuthorized: Bool,
  caller: SecurityOperationCaller
) -> SecurityServicePlatformKeyEnrollmentOutcome {
  if let outcome = platformEnrollmentAdmissionOutcome(
    admitSecurityOperation(
      .keyManagement,
      securityResourceAuthorized: securityResourceAuthorized,
      caller: caller))
  {
    return outcome
  }
  guard platformKeyEnrollmentAdmissible(installationKind: request.installationKind)
  else { return .installationRefused }
  guard platformEnrollmentCanonicalShape(request) else { return .malformedRequest }
  return enrollUserPlatformKey(
    installationKind: request.installationKind,
    rootDER: request.rootDER,
    ed25519PublicKey: request.ed25519PublicKey,
    mldsaPublicKey: request.mldsaPublicKey,
    ed25519Signature: request.ed25519Signature,
    mldsaSignature: request.mldsaSignature,
    into: request.output,
    work: request.work)
    ? .enrolled : .proofInvalid
}
