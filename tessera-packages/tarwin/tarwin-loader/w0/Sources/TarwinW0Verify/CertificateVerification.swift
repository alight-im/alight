import TarwinLoader

private func keyBytes(
  _ certificate: UnsafeRawBufferPointer, _ range: Range<Int>
) -> UnsafeRawBufferPointer? {
  guard range.lowerBound >= 0, range.upperBound <= certificate.count else { return nil }
  return UnsafeRawBufferPointer(rebasing: certificate[range])
}

/// Cryptographic verification for the certificate algorithms implemented by
/// W0. RSA and ECDSA chain members remain rejected here rather than treated as
/// valid without primitive evidence. `work` is the same private ML-DSA-65
/// polynomial workspace used for package signatures.
public func verifyCertificateSignature(
  _ obligation: CertificateSignatureVerification,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  switch (obligation.algorithm, obligation.issuerKey) {
  case (.ed25519, .ed25519(let range)):
    guard let key = keyBytes(obligation.issuerCertificate, range) else { return false }
    return verifyEd25519(
      key: key, message: obligation.signedBytes, signature: obligation.signature)
  case (.mldsa65, .mldsa65(let range)):
    guard let key = keyBytes(obligation.issuerCertificate, range) else { return false }
    return verifyMLDSA65(
      key: key, message: obligation.signedBytes,
      context: UnsafeRawBufferPointer(start: nil, count: 0), signature: obligation.signature,
      work: work)
  default:
    return false
  }
}
