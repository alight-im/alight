import TarwinSecurity

private func certificateBytes(
  _ certificate: UnsafeRawBufferPointer, _ range: Range<Int>
) -> UnsafeRawBufferPointer? {
  guard range.lowerBound >= 0, range.upperBound <= certificate.count else { return nil }
  return UnsafeRawBufferPointer(rebasing: certificate[range])
}

/// Verify one certificate-signature obligation with the exact algorithm and
/// issuer key parsed from the certificate. Ed25519 is RFC 8032 pure mode;
/// ML-DSA-65 is FIPS 204 pure mode with the empty context. Legacy RSA and
/// ECDSA chain algorithms fail closed here until their verifier is present;
/// structural chain validation never treats this as trust-store admission.
public func verifyCertificateSignature(
  _ obligation: CertificateSignatureVerification,
  mldsaWork: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  switch (obligation.algorithm, obligation.issuerKey) {
  case (.ed25519, .ed25519(let keyRange)):
    guard let key = certificateBytes(obligation.issuerCertificate, keyRange) else { return false }
    return ed25519Verify(
      publicKey: key, signature: obligation.signature, message: obligation.signedBytes)
  case (.mldsa65, .mldsa65(let keyRange)):
    guard let key = certificateBytes(obligation.issuerCertificate, keyRange) else { return false }
    return verifyMLDSA65(
      key: key, message: obligation.signedBytes, context: .init(start: nil, count: 0),
      signature: obligation.signature, work: mldsaWork)
  default:
    return false
  }
}
