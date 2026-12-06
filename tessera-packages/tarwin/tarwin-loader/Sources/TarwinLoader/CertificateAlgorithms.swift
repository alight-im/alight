/// A digest family admitted for RSA or ECDSA certificate-signature
/// verification in the TIR chain profile. The value selects both the exact
/// FIPS 180-4 compression function and the digest length encoded in padding.
public enum ChainDigest {
  /// SHA-256 as specified by FIPS 180-4.
  case sha256
  /// SHA-384 as specified by FIPS 180-4.
  case sha384
  /// SHA-512 as specified by FIPS 180-4.
  case sha512

  public var byteCount: Int {
    switch self {
    case .sha256: return 32
    case .sha384: return 48
    case .sha512: return 64
    }
  }
}

/// The exact signature algorithm named by a certificate's strict DER
/// AlgorithmIdentifier. Ranges and parameters have already been validated as
/// the profile's canonical form; unknown or noncanonical algorithms never
/// reach this type.
public enum ChainSignatureAlgorithm {
  /// Pure Ed25519 as specified by RFC 8032.
  case ed25519
  /// Pure ML-DSA-65 as specified by FIPS 204 with the empty context.
  case mldsa65
  /// ECDSA using the associated digest family.
  case ecdsa(ChainDigest)
  /// RSA PKCS#1 v1.5 using the associated DigestInfo digest family.
  case rsaPKCS1(ChainDigest)
  /// RSA-PSS using the associated digest for hashing, MGF1 and salt length.
  case rsaPSS(ChainDigest)
}

/// The public-key shape admitted for certificate-chain signature verification.
/// Byte ranges borrow the issuer certificate's immutable DER bytes. RSA ranges
/// are positive integer magnitudes with any DER sign padding removed.
public enum ChainPublicKey {
  /// A 32-byte Ed25519 public key.
  case ed25519(Range<Int>)
  /// A 1,952-byte ML-DSA-65 public key.
  case mldsa65(Range<Int>)
  /// An uncompressed P-256 public point.
  case ecdsaP256(Range<Int>)
  /// An uncompressed P-384 public point.
  case ecdsaP384(Range<Int>)
  /// An RSA modulus and public exponent, with the modulus' exact bit length.
  case rsa(modulusBits: Int, exponent: Range<Int>, modulus: Range<Int>)
}

/// Whether one certificate's signature algorithm may be verified with the
/// next certificate's public key under the TIR section 29.4 profile. This is
/// algorithm and key-shape compatibility only, not a signature computation.
public func chainProfileAllows(
  signature: ChainSignatureAlgorithm, issuerKey: ChainPublicKey
) -> Bool {
  switch (signature, issuerKey) {
  case (.ed25519, .ed25519), (.mldsa65, .mldsa65),
    (.ecdsa, .ecdsaP256), (.ecdsa, .ecdsaP384):
    return true
  case (.rsaPKCS1, .rsa(let bits, _, _)), (.rsaPSS, .rsa(let bits, _, _)):
    return (2048...8192).contains(bits)
  default:
    return false
  }
}

/// Whether a chain leaf key corresponds to the package signature member whose
/// chain contains it.
public func chainLeafKeyMatches(
  _ algorithm: CertificateChainAlgorithm, key: ChainPublicKey
) -> Bool {
  switch (algorithm, key) {
  case (.ed25519, .ed25519), (.mldsa65, .mldsa65): return true
  default: return false
  }
}

private enum CertificateOID {
  static let ed25519 = DERFixedBytes(count: 3, bytes: (0x2b, 0x65, 0x70, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00))
  static let mldsa65 = DERFixedBytes(count: 9, bytes: (0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03, 0x12, 0x00, 0x00))
  static let ecPublicKey = DERFixedBytes(count: 7, bytes: (0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x00, 0x00, 0x00, 0x00))
  static let p256 = DERFixedBytes(count: 8, bytes: (0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x00, 0x00, 0x00))
  static let p384 = DERFixedBytes(count: 5, bytes: (0x2b, 0x81, 0x04, 0x00, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00))
  static let rsaEncryption = DERFixedBytes(count: 9, bytes: (0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x00, 0x00))
  static let rsaPSS = DERFixedBytes(count: 9, bytes: (0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0a, 0x00, 0x00))
  static let mgf1 = DERFixedBytes(count: 9, bytes: (0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x08, 0x00, 0x00))
  static let rsaSHA256 = DERFixedBytes(count: 9, bytes: (0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b, 0x00, 0x00))
  static let rsaSHA384 = DERFixedBytes(count: 9, bytes: (0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0c, 0x00, 0x00))
  static let rsaSHA512 = DERFixedBytes(count: 9, bytes: (0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0d, 0x00, 0x00))
  static let ecdsaSHA256 = DERFixedBytes(count: 8, bytes: (0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02, 0x00, 0x00, 0x00))
  static let ecdsaSHA384 = DERFixedBytes(count: 8, bytes: (0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x03, 0x00, 0x00, 0x00))
  static let sha256 = DERFixedBytes(count: 9, bytes: (0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x00, 0x00))
  static let sha384 = DERFixedBytes(count: 9, bytes: (0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02, 0x00, 0x00))
  static let sha512 = DERFixedBytes(count: 9, bytes: (0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03, 0x00, 0x00))
}

private func contentEquals(
  _ bytes: UnsafeRawBufferPointer, _ range: Range<Int>, _ expected: DERFixedBytes
) -> Bool {
  derFixedBytesEqual(bytes, range, expected)
}

private func exactElement(
  _ bytes: UnsafeRawBufferPointer, _ range: Range<Int>
) -> DERElement? {
  guard range.lowerBound >= 0, range.upperBound <= bytes.count,
    let (element, next) = DERElement.element(in: bytes, at: range.lowerBound),
    next == range.upperBound, element.encoded == range
  else { return nil }
  return element
}

private func child(
  _ bytes: UnsafeRawBufferPointer, at pos: Int, end: Int
) -> (DERElement, Int)? {
  guard pos < end, let (element, next) = DERElement.element(in: bytes, at: pos),
    next <= end
  else { return nil }
  return (element, next)
}

private func soleChild(
  _ bytes: UnsafeRawBufferPointer, _ parent: DERElement, tag: UInt8? = nil
) -> DERElement? {
  guard let (item, next) = child(bytes, at: parent.content.lowerBound, end: parent.content.upperBound),
    next == parent.content.upperBound, tag == nil || item.tag == tag!
  else { return nil }
  return item
}

private func nullElement(_ element: DERElement) -> Bool {
  element.tag == 0x05 && element.content.isEmpty
}

private func digestOID(_ bytes: UnsafeRawBufferPointer, _ range: Range<Int>) -> ChainDigest? {
  if contentEquals(bytes, range, CertificateOID.sha256) { return .sha256 }
  if contentEquals(bytes, range, CertificateOID.sha384) { return .sha384 }
  if contentEquals(bytes, range, CertificateOID.sha512) { return .sha512 }
  return nil
}

private func digestAlgorithm(
  _ bytes: UnsafeRawBufferPointer, _ element: DERElement
) -> ChainDigest? {
  guard element.tag == 0x30,
    let (oid, afterOID) = child(bytes, at: element.content.lowerBound, end: element.content.upperBound),
    oid.tag == 0x06,
    let (parameters, afterParameters) = child(bytes, at: afterOID, end: element.content.upperBound),
    nullElement(parameters), afterParameters == element.content.upperBound
  else { return nil }
  return digestOID(bytes, oid.content)
}

private func integerByte(_ bytes: UnsafeRawBufferPointer, _ element: DERElement, _ value: UInt8) -> Bool {
  element.tag == 0x02 && element.content.count == 1 && bytes[element.content.lowerBound] == value
}

private func pssDigest(
  _ bytes: UnsafeRawBufferPointer, _ parameters: DERElement
) -> ChainDigest? {
  guard parameters.tag == 0x30 else { return nil }
  let end = parameters.content.upperBound
  guard let (hashField, afterHash) = child(bytes, at: parameters.content.lowerBound, end: end),
    hashField.tag == 0xa0,
    let hashAlgorithm = soleChild(bytes, hashField),
    let digest = digestAlgorithm(bytes, hashAlgorithm),
    let (mgfField, afterMGF) = child(bytes, at: afterHash, end: end),
    mgfField.tag == 0xa1,
    let mgfAlgorithm = soleChild(bytes, mgfField),
    mgfAlgorithm.tag == 0x30,
    let (mgfOID, afterMGFoid) = child(
      bytes, at: mgfAlgorithm.content.lowerBound, end: mgfAlgorithm.content.upperBound),
    mgfOID.tag == 0x06, contentEquals(bytes, mgfOID.content, CertificateOID.mgf1),
    let (mgfParameters, afterMGFparameters) = child(
      bytes, at: afterMGFoid, end: mgfAlgorithm.content.upperBound),
    afterMGFparameters == mgfAlgorithm.content.upperBound,
    digestAlgorithm(bytes, mgfParameters) == digest,
    let (saltField, afterSalt) = child(bytes, at: afterMGF, end: end),
    saltField.tag == 0xa2,
    let salt = soleChild(bytes, saltField),
    integerByte(bytes, salt, UInt8(digest.byteCount))
  else { return nil }
  // trailerField defaults to trailerBC (1); DER requires that default to be
  // absent, and the TIR profile admits no other value.
  return afterSalt == end ? digest : nil
}

/// Parse a certificate signature AlgorithmIdentifier under the exact TIR
/// section 29.4 profile. Ranges borrow the original DER input.
public func chainSignatureAlgorithm(
  _ bytes: UnsafeRawBufferPointer, encoded range: Range<Int>
) -> ChainSignatureAlgorithm? {
  guard let algorithm = exactElement(bytes, range), algorithm.tag == 0x30,
    let (oid, afterOID) = child(
      bytes, at: algorithm.content.lowerBound, end: algorithm.content.upperBound),
    oid.tag == 0x06
  else { return nil }
  var parameters: DERElement?
  if afterOID < algorithm.content.upperBound {
    guard let (item, next) = child(bytes, at: afterOID, end: algorithm.content.upperBound),
      next == algorithm.content.upperBound
    else { return nil }
    parameters = item
  }
  if contentEquals(bytes, oid.content, CertificateOID.ed25519) {
    return parameters == nil ? .ed25519 : nil
  }
  if contentEquals(bytes, oid.content, CertificateOID.mldsa65) {
    return parameters == nil ? .mldsa65 : nil
  }
  if contentEquals(bytes, oid.content, CertificateOID.ecdsaSHA256) {
    return parameters == nil ? .ecdsa(.sha256) : nil
  }
  if contentEquals(bytes, oid.content, CertificateOID.ecdsaSHA384) {
    return parameters == nil ? .ecdsa(.sha384) : nil
  }
  let rsa: ChainDigest?
  if contentEquals(bytes, oid.content, CertificateOID.rsaSHA256) {
    rsa = .sha256
  } else if contentEquals(bytes, oid.content, CertificateOID.rsaSHA384) {
    rsa = .sha384
  } else if contentEquals(bytes, oid.content, CertificateOID.rsaSHA512) {
    rsa = .sha512
  } else {
    rsa = nil
  }
  if let rsa {
    guard parameters == nil || nullElement(parameters!) else { return nil }
    return .rsaPKCS1(rsa)
  }
  guard contentEquals(bytes, oid.content, CertificateOID.rsaPSS), let parameters,
    let digest = pssDigest(bytes, parameters)
  else { return nil }
  return .rsaPSS(digest)
}

private func positiveInteger(
  _ bytes: UnsafeRawBufferPointer, _ element: DERElement
) -> Range<Int>? {
  guard element.tag == 0x02, let first = element.content.first.map({ bytes[$0] }), first & 0x80 == 0
  else { return nil }
  if first == 0 {
    guard element.content.count > 1, bytes[element.content.lowerBound + 1] & 0x80 != 0 else {
      return nil
    }
    return element.content.lowerBound + 1..<element.content.upperBound
  }
  return element.content
}

private func bitCount(_ bytes: UnsafeRawBufferPointer, _ magnitude: Range<Int>) -> Int? {
  guard magnitude.count > 0 else { return nil }
  let first = bytes[magnitude.lowerBound]
  return magnitude.count * 8 - first.leadingZeroBitCount
}

/// Parse the SubjectPublicKeyInfo algorithm and public-key shape enough for
/// chain profile validation. ECDSA point-on-curve and RSA exponent arithmetic
/// are cryptographic validation, not performed here.
public func chainPublicKey(
  _ bytes: UnsafeRawBufferPointer, certificate: X509Certificate
) -> ChainPublicKey? {
  guard let algorithm = exactElement(bytes, certificate.publicKeyAlgorithm), algorithm.tag == 0x30,
    let (oid, afterOID) = child(
      bytes, at: algorithm.content.lowerBound, end: algorithm.content.upperBound),
    oid.tag == 0x06
  else { return nil }
  var parameters: DERElement?
  if afterOID < algorithm.content.upperBound {
    guard let (item, next) = child(bytes, at: afterOID, end: algorithm.content.upperBound),
      next == algorithm.content.upperBound
    else { return nil }
    parameters = item
  }
  if contentEquals(bytes, oid.content, CertificateOID.ed25519) {
    return parameters == nil && certificate.publicKey.count == 32 ? .ed25519(certificate.publicKey) : nil
  }
  if contentEquals(bytes, oid.content, CertificateOID.mldsa65) {
    return parameters == nil && certificate.publicKey.count == 1952 ? .mldsa65(certificate.publicKey) : nil
  }
  if contentEquals(bytes, oid.content, CertificateOID.ecPublicKey), let parameters,
    parameters.tag == 0x06
  {
    if contentEquals(bytes, parameters.content, CertificateOID.p256) {
      return certificate.publicKey.count == 65 && bytes[certificate.publicKey.lowerBound] == 4
        ? .ecdsaP256(certificate.publicKey) : nil
    }
    if contentEquals(bytes, parameters.content, CertificateOID.p384) {
      return certificate.publicKey.count == 97 && bytes[certificate.publicKey.lowerBound] == 4
        ? .ecdsaP384(certificate.publicKey) : nil
    }
    return nil
  }
  guard contentEquals(bytes, oid.content, CertificateOID.rsaEncryption), let parameters,
    nullElement(parameters),
    let key = exactElement(bytes, certificate.publicKey), key.tag == 0x30,
    let (modulusInteger, afterModulus) = child(
      bytes, at: key.content.lowerBound, end: key.content.upperBound),
    let modulus = positiveInteger(bytes, modulusInteger),
    let (exponentInteger, afterExponent) = child(bytes, at: afterModulus, end: key.content.upperBound),
    afterExponent == key.content.upperBound,
    let exponent = positiveInteger(bytes, exponentInteger),
    let bits = bitCount(bytes, modulus)
  else { return nil }
  return .rsa(modulusBits: bits, exponent: exponent, modulus: modulus)
}
