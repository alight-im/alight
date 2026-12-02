import TarwinLoader

private func keyBytes(
  _ certificate: UnsafeRawBufferPointer, _ range: Range<Int>
) -> UnsafeRawBufferPointer? {
  guard range.lowerBound >= 0, range.upperBound <= certificate.count else { return nil }
  return UnsafeRawBufferPointer(rebasing: certificate[range])
}

/// Cryptographic verification for the certificate algorithms implemented by
/// W0. `work` is the same private ML-DSA-65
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
  case (.rsaPKCS1(let digest), .rsa(let bits, let exponent, let modulus)):
    return verifyRSACertificateSignature(
      kind: digest, pss: false, modulusBits: bits,
      issuerCertificate: obligation.issuerCertificate, modulusRange: modulus,
      exponentRange: exponent, message: obligation.signedBytes, signature: obligation.signature)
  case (.rsaPSS(let digest), .rsa(let bits, let exponent, let modulus)):
    return verifyRSACertificateSignature(
      kind: digest, pss: true, modulusBits: bits,
      issuerCertificate: obligation.issuerCertificate, modulusRange: modulus,
      exponentRange: exponent, message: obligation.signedBytes, signature: obligation.signature)
  case (.ecdsa(let digest), .ecdsaP256(let publicKey)):
    return verifyECDSACertificateSignature(
      kind: digest, p384: false, issuerCertificate: obligation.issuerCertificate,
      publicKeyRange: publicKey, message: obligation.signedBytes, signature: obligation.signature)
  case (.ecdsa(let digest), .ecdsaP384(let publicKey)):
    return verifyECDSACertificateSignature(
      kind: digest, p384: true, issuerCertificate: obligation.issuerCertificate,
      publicKeyRange: publicKey, message: obligation.signedBytes, signature: obligation.signature)
  default:
    return false
  }
}

private func publicKeyMatches(
  _ certificateBytes: UnsafeRawBufferPointer, _ keyRange: Range<Int>,
  _ expected: UnsafeRawBufferPointer
) -> Bool {
  guard keyRange.count == expected.count, keyRange.lowerBound >= 0,
    keyRange.upperBound <= certificateBytes.count
  else { return false }
  for i in 0..<expected.count where certificateBytes[keyRange.lowerBound + i] != expected[i] {
    return false
  }
  return true
}

private func leafKeyMatches(
  _ chainBytes: UnsafeRawBufferPointer, _ algorithm: CertificateChainAlgorithm,
  _ expected: UnsafeRawBufferPointer, _ scratch: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let chain = CertificateChainJSON(chainBytes) else { return false }
  var cursor = chain.certificates(in: chainBytes, algorithm: algorithm)
  guard let encoded = cursor.next(),
    let count = decodeCanonicalBase64(chainBytes, range: encoded, into: scratch)
  else { return false }
  let certificateBytes = UnsafeRawBufferPointer(rebasing: scratch[0..<count])
  guard let certificate = X509Certificate(certificateBytes),
    let key = chainPublicKey(certificateBytes, certificate: certificate)
  else { return false }
  switch (algorithm, key) {
  case (.ed25519, .ed25519(let range)), (.mldsa65, .mldsa65(let range)):
    return publicKeyMatches(certificateBytes, range, expected)
  default:
    return false
  }
}

/// Validate a pinned TSG1 chain at trusted Unix time `at` and bind both leaf
/// public keys to the raw keys in the QEMU enrollment. Developer leaf validity
/// is capped at 182 days. `chainWork` is partitioned into four disjoint
/// chain-length scratch extents and must be disjoint from all inputs.
func validatePinnedCertificateChain(
  _ chainBytes: UnsafeRawBufferPointer, enrollment: UnsafeRawBufferPointer,
  chainWork: UnsafeMutableRawBufferPointer,
  polynomials: UnsafeMutableBufferPointer<Int32>, at: Int64
) -> Bool {
  let n = chainBytes.count
  guard enrollment.count == 2036, n > 0, chainWork.count >= 4 * n else { return false }
  let edSubject = UnsafeMutableRawBufferPointer(rebasing: chainWork[0..<n])
  let mlSubject = UnsafeMutableRawBufferPointer(rebasing: chainWork[n..<(2 * n)])
  let workA = UnsafeMutableRawBufferPointer(rebasing: chainWork[(2 * n)..<(3 * n)])
  let workB = UnsafeMutableRawBufferPointer(rebasing: chainWork[(3 * n)..<(4 * n)])
  guard validateCertificateChainSignatures(
    chainBytes, ed25519LeafSubject: edSubject, mldsa65LeafSubject: mlSubject,
    workA: workA, workB: workB, at: at,
    limitLeafValidityTo182Days: true,
    verify: { obligation in verifyCertificateSignature(obligation, work: polynomials) })
  else { return false }
  return leafKeyMatches(
    chainBytes, .ed25519,
    UnsafeRawBufferPointer(rebasing: enrollment[52..<84]), workA)
    && leafKeyMatches(
      chainBytes, .mldsa65,
      UnsafeRawBufferPointer(rebasing: enrollment[84..<2036]), workA)
}
