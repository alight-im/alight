import TarwinSecurity

/// Map loader trust-store evidence onto the security package's signer-role
/// namespace. The role is independent trust evidence; image bytes never choose it.
public func loaderSigningRole(_ signerClass: LoaderSignerClass) -> SigningRole {
  switch signerClass {
  case .tesseraRelease: return .release
  case .device: return .device
  case .developer: return .developer
  case .userPlatform: return .enrolledPlatform
  }
}

/// True when one strict certificate's serial is listed in the signer's role.
/// Malformed or out-of-profile serial evidence fails closed. The lookup uses
/// the immutable certificate bytes directly; the kernel loader never copies a
/// certificate-controlled serial into allocated temporary storage.
public func certificateSerialRevoked(
  _ certificateBytes: UnsafeRawBufferPointer, certificate: X509Certificate,
  role: SigningRole, revocations: RevocationList
) -> Bool {
  guard certificate.serial.lowerBound >= 0,
    certificate.serial.upperBound <= certificateBytes.count,
    (1...20).contains(certificate.serial.count)
  else { return true }
  return revocations.serialRevoked(
    role: role,
    serialBytes: UnsafeRawBufferPointer(rebasing: certificateBytes[certificate.serial]))
}

/// Validate a hybrid certificate chain and enforce the current train's
/// certificate revocation list in the same pass. Cryptographic verification is
/// still exact and caller-supplied; a revoked certificate rejects the chain
/// regardless of signature validity. The independently established signer role
/// also decides whether the developer-only 182-day leaf-validity ceiling applies.
public func validateCertificateChainSignaturesWithRevocations(
  _ bytes: UnsafeRawBufferPointer,
  ed25519LeafSubject: UnsafeMutableRawBufferPointer,
  mldsa65LeafSubject: UnsafeMutableRawBufferPointer,
  workA: UnsafeMutableRawBufferPointer,
  workB: UnsafeMutableRawBufferPointer,
  signerRole: SigningRole,
  revocations: RevocationList,
  at: Int64? = nil,
  verify: (CertificateSignatureVerification) -> Bool
) -> Bool {
  validateCertificateChainSignatures(
    bytes,
    ed25519LeafSubject: ed25519LeafSubject,
    mldsa65LeafSubject: mldsa65LeafSubject,
    workA: workA,
    workB: workB,
    at: at,
    limitLeafValidityTo182Days: signerRole == .developer,
    admitCertificate: { _, certificateBytes, certificate in
      !certificateSerialRevoked(
        certificateBytes, certificate: certificate, role: signerRole, revocations: revocations)
    },
    verify: verify)
}



/// True when note 1's exact 32-byte build identifier is revoked. Malformed
/// evidence fails closed; note preflight normally makes the malformed case
/// unreachable.
public func nativeImageBuildIdentifierRevoked(
  _ bytes: UnsafeRawBufferPointer, note: Range<Int>, revocations: RevocationList
) -> Bool {
  guard note.count == 32, note.lowerBound >= 0, note.upperBound <= bytes.count,
    let identifier = RevokedBuildIdentifier(
      bytes: UnsafeRawBufferPointer(rebasing: bytes[note]))
  else { return true }
  return revocations.buildIdentifierRevoked(identifier)
}
