import TarwinSecurity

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
    admitCertificate: { _, certificateBytes, certificate in
      !certificateSerialRevoked(
        certificateBytes, certificate: certificate, role: signerRole, revocations: revocations)
    },
    verify: verify)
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

