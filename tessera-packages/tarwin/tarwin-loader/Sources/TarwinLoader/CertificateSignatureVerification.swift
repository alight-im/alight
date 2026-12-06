import TarwinSecurity

private func certificateBytes(
  _ certificate: UnsafeRawBufferPointer, _ range: Range<Int>
) -> UnsafeRawBufferPointer? {
  guard range.lowerBound >= 0, range.upperBound <= certificate.count else { return nil }
  return UnsafeRawBufferPointer(rebasing: certificate[range])
}

/// Verify one certificate-signature obligation with the exact algorithm and
/// issuer key parsed from the certificate. Ed25519 is RFC 8032 pure mode;
/// ML-DSA-65 is FIPS 204 pure mode with the empty context; RSA PKCS#1/PSS and
/// ECDSA use the digest family encoded in the certificate AlgorithmIdentifier
/// and the exact issuer key shape admitted by the chain profile. Every
/// operation is verification-only arithmetic over public bytes. Structural
/// chain validation still decides validity, purpose, revocation and trust;
/// this function never turns cryptographic agreement into trust-store
/// admission by itself.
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
  case (.rsaPKCS1(let digest), .rsa(let bits, let exponent, let modulus)):
    return verifyRSACertificateSignature(
      kind: digest, pss: false, modulusBits: bits,
      issuerCertificate: obligation.issuerCertificate, modulusRange: modulus,
      exponentRange: exponent, message: obligation.signedBytes,
      signature: obligation.signature)
  case (.rsaPSS(let digest), .rsa(let bits, let exponent, let modulus)):
    return verifyRSACertificateSignature(
      kind: digest, pss: true, modulusBits: bits,
      issuerCertificate: obligation.issuerCertificate, modulusRange: modulus,
      exponentRange: exponent, message: obligation.signedBytes,
      signature: obligation.signature)
  case (.ecdsa(let digest), .ecdsaP256(let publicKey)):
    return verifyECDSACertificateSignature(
      kind: digest, p384: false, issuerCertificate: obligation.issuerCertificate,
      publicKeyRange: publicKey, message: obligation.signedBytes,
      signature: obligation.signature)
  case (.ecdsa(let digest), .ecdsaP384(let publicKey)):
    return verifyECDSACertificateSignature(
      kind: digest, p384: true, issuerCertificate: obligation.issuerCertificate,
      publicKeyRange: publicKey, message: obligation.signedBytes,
      signature: obligation.signature)
  default:
    return false
  }
}
