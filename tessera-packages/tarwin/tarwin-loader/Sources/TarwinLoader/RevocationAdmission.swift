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
/// Malformed or out-of-profile serial evidence fails closed. The certificate
/// parser has already enforced the X.509 positive-serial and length rules;
/// copying the bounded serial here keeps the lookup value independent of the
/// image bytes after the callback returns.
public func certificateSerialRevoked(
  _ certificateBytes: UnsafeRawBufferPointer, certificate: X509Certificate,
  role: SigningRole, revocations: RevocationList
) -> Bool {
  guard certificate.serial.lowerBound >= 0,
    certificate.serial.upperBound <= certificateBytes.count,
    certificate.serial.count <= 20
  else { return true }
  var serialBytes = [UInt8]()
  serialBytes.reserveCapacity(certificate.serial.count)
  for at in certificate.serial { serialBytes.append(certificateBytes[at]) }
  guard let serial = RevokedSerial(role: role, bytes: serialBytes) else { return true }
  return revocations.serialRevoked(serial)
}

/// The immutable wire-member form of certificate serial revocation. This is
/// the kernel load path: it binary-searches the train's canonical bytes using
/// the certificate's own serial bytes and makes no temporary copy.
public func certificateSerialRevoked(
  _ certificateBytes: UnsafeRawBufferPointer, certificate: X509Certificate,
  role: SigningRole, revocations: RevocationWireList
) -> Bool {
  guard certificate.serial.lowerBound >= 0,
    certificate.serial.upperBound <= certificateBytes.count,
    (1...20).contains(certificate.serial.count)
  else { return true }
  return revocations.serialRevoked(
    role: role, serial: UnsafeRawBufferPointer(rebasing: certificateBytes[certificate.serial]))
}

/// Certificate-admission closure for hybrid chain validation. Both halves of
/// the hybrid chain are checked in the same signer-role namespace: a listed
/// serial revokes the image whether it appears in the Ed25519 or ML-DSA-65
/// certificate chain.
public func certificateRevocationAdmission(
  role: SigningRole, revocations: RevocationList
) -> (CertificateChainAlgorithm, UnsafeRawBufferPointer, X509Certificate) -> Bool {
  return { _, certificateBytes, certificate in
    !certificateSerialRevoked(
      certificateBytes, certificate: certificate, role: role, revocations: revocations)
  }
}

/// Certificate-admission closure over the train's immutable canonical wire
/// member. This is the form kernel loading uses after the train member has
/// been authenticated and validated; lookup does not allocate per certificate.
public func certificateRevocationAdmission(
  role: SigningRole, revocations: RevocationWireList
) -> (CertificateChainAlgorithm, UnsafeRawBufferPointer, X509Certificate) -> Bool {
  return { _, certificateBytes, certificate in
    !certificateSerialRevoked(
      certificateBytes, certificate: certificate, role: role, revocations: revocations)
  }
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
    admitCertificate: certificateRevocationAdmission(role: signerRole, revocations: revocations),
    verify: verify)
}

/// Hybrid-chain validation against the canonical immutable revocation member.
/// The cryptographic chain input remains image-controlled immutable bytes;
/// revocation evidence remains train-controlled immutable bytes. Neither is
/// copied per lookup.
public func validateCertificateChainSignaturesWithRevocations(
  _ bytes: UnsafeRawBufferPointer,
  ed25519LeafSubject: UnsafeMutableRawBufferPointer,
  mldsa65LeafSubject: UnsafeMutableRawBufferPointer,
  workA: UnsafeMutableRawBufferPointer,
  workB: UnsafeMutableRawBufferPointer,
  signerRole: SigningRole,
  revocations: RevocationWireList,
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
    admitCertificate: certificateRevocationAdmission(role: signerRole, revocations: revocations),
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

/// True when note 1's exact 32-byte build identifier is listed in the
/// canonical revocation member. No digest-word copy is needed: the immutable
/// note bytes are the lookup key.
public func nativeImageBuildIdentifierRevoked(
  _ bytes: UnsafeRawBufferPointer, note: Range<Int>, revocations: RevocationWireList
) -> Bool {
  guard note.count == 32, note.lowerBound >= 0, note.upperBound <= bytes.count
  else { return true }
  return revocations.buildIdentifierRevoked(UnsafeRawBufferPointer(rebasing: bytes[note]))
}
