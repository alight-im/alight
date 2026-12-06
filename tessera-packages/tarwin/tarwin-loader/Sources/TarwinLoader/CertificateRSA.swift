private let rsaMaximumLimbs = 128

private struct RSAVector {
  var words = InlineArray<128, UInt64>(repeating: 0)
  var count: Int

  init(count: Int) { self.count = count }

  init?(bigEndian bytes: UnsafeRawBufferPointer, count: Int) {
    guard count > 0, count <= rsaMaximumLimbs, bytes.count <= count * 8 else { return nil }
    self.count = count
    for i in 0..<bytes.count {
      let byte = bytes[bytes.count - 1 - i]
      words[i >> 3] |= UInt64(byte) << UInt64((i & 7) * 8)
    }
  }

  func isZero() -> Bool {
    for i in 0..<count where words[i] != 0 { return false }
    return true
  }

  static func less(_ left: RSAVector, _ right: RSAVector) -> Bool {
    for i in stride(from: left.count - 1, through: 0, by: -1) where left.words[i] != right.words[i] {
      return left.words[i] < right.words[i]
    }
    return false
  }

  static func subtract(_ left: RSAVector, _ right: RSAVector) -> (RSAVector, Bool) {
    var result = left
    var borrow = false
    for i in 0..<left.count {
      let (first, overflow1) = left.words[i].subtractingReportingOverflow(right.words[i])
      let (second, overflow2) = first.subtractingReportingOverflow(borrow ? 1 : 0)
      result.words[i] = second
      borrow = overflow1 || overflow2
    }
    return (result, borrow)
  }

  func bigEndian(count byteCount: Int) -> InlineArray<1024, UInt8> {
    var output = InlineArray<1024, UInt8>(repeating: 0)
    for i in 0..<byteCount {
      output[i] = UInt8(truncatingIfNeeded: words[(byteCount - 1 - i) >> 3] >> UInt64(((byteCount - 1 - i) & 7) * 8))
    }
    return output
  }
}

private struct RSAField {
  let modulus: RSAVector
  let n0: UInt64
  let one: RSAVector
  let r2: RSAVector

  init?(modulus: RSAVector) {
    guard modulus.count > 0, modulus.words[0] & 1 == 1, !modulus.isZero() else { return nil }
    self.modulus = modulus
    var inverse: UInt64 = 1
    for _ in 0..<6 { inverse = inverse &* (2 &- modulus.words[0] &* inverse) }
    n0 = 0 &- inverse
    var r = RSAVector(count: modulus.count)
    r.words[0] = 1
    for _ in 0..<(64 * modulus.count) { r = RSAField.add(r, r, modulus) }
    one = r
    for _ in 0..<(64 * modulus.count) { r = RSAField.add(r, r, modulus) }
    r2 = r
  }

  static func add(_ left: RSAVector, _ right: RSAVector, _ modulus: RSAVector) -> RSAVector {
    var sum = left
    var carry = false
    for i in 0..<left.count {
      let (first, overflow1) = left.words[i].addingReportingOverflow(right.words[i])
      let (second, overflow2) = first.addingReportingOverflow(carry ? 1 : 0)
      sum.words[i] = second
      carry = overflow1 || overflow2
    }
    return carry || !RSAVector.less(sum, modulus) ? RSAVector.subtract(sum, modulus).0 : sum
  }

  func add(_ left: RSAVector, _ right: RSAVector) -> RSAVector {
    RSAField.add(left, right, modulus)
  }

  func sub(_ left: RSAVector, _ right: RSAVector) -> RSAVector {
    let (difference, borrow) = RSAVector.subtract(left, right)
    guard borrow else { return difference }
    var sum = difference
    var carry = false
    for i in 0..<difference.count {
      let (first, overflow1) = difference.words[i].addingReportingOverflow(modulus.words[i])
      let (second, overflow2) = first.addingReportingOverflow(carry ? 1 : 0)
      sum.words[i] = second
      carry = overflow1 || overflow2
    }
    return sum
  }

  func mul(_ left: RSAVector, _ right: RSAVector) -> RSAVector {
    var t = InlineArray<130, UInt64>(repeating: 0)
    let n = modulus.count
    for i in 0..<n {
      var carry: UInt64 = 0
      for j in 0..<n {
        let (high, low) = left.words[j].multipliedFullWidth(by: right.words[i])
        let (first, overflow1) = t[j].addingReportingOverflow(low)
        let (second, overflow2) = first.addingReportingOverflow(carry)
        t[j] = second
        carry = high &+ (overflow1 ? 1 : 0) &+ (overflow2 ? 1 : 0)
      }
      let (sum, overflow) = t[n].addingReportingOverflow(carry)
      t[n] = sum
      t[n + 1] = overflow ? 1 : 0
      let factor = t[0] &* n0
      let (high0, low0) = factor.multipliedFullWidth(by: modulus.words[0])
      carry = high0 &+ (t[0].addingReportingOverflow(low0).overflow ? 1 : 0)
      for j in 1..<n {
        let (high, low) = factor.multipliedFullWidth(by: modulus.words[j])
        let (first, overflow1) = t[j].addingReportingOverflow(low)
        let (second, overflow2) = first.addingReportingOverflow(carry)
        t[j - 1] = second
        carry = high &+ (overflow1 ? 1 : 0) &+ (overflow2 ? 1 : 0)
      }
      let (sum3, overflow3) = t[n].addingReportingOverflow(carry)
      t[n - 1] = sum3
      t[n] = t[n + 1] &+ (overflow3 ? 1 : 0)
    }
    var result = RSAVector(count: n)
    for i in 0..<n { result.words[i] = t[i] }
    return t[n] != 0 || !RSAVector.less(result, modulus) ? RSAVector.subtract(result, modulus).0 : result
  }

  func montgomery(_ value: RSAVector) -> RSAVector { mul(value, r2) }

  func plain(_ value: RSAVector) -> RSAVector {
    var one = RSAVector(count: modulus.count)
    one.words[0] = 1
    return mul(value, one)
  }

  func pow(_ value: RSAVector, exponent: UnsafeRawBufferPointer) -> RSAVector {
    var result = one
    for byteIndex in 0..<exponent.count {
      let byte = exponent[byteIndex]
      for bit in stride(from: 7, through: 0, by: -1) {
        result = mul(result, result)
        if byte & (1 << bit) != 0 { result = mul(result, value) }
      }
    }
    return result
  }
}

private func rsaSlice(
  _ certificate: UnsafeRawBufferPointer, _ range: Range<Int>
) -> UnsafeRawBufferPointer? {
  guard range.lowerBound >= 0, range.upperBound <= certificate.count else { return nil }
  return UnsafeRawBufferPointer(rebasing: certificate[range])
}

/// Apply an RSA public key to `signature` and return the encoded message
/// bytes in fixed inline storage.
///
/// The modulus may be at most 8192 bits, the signature length must equal the
/// modulus length, and the public exponent must be an odd positive DER
/// magnitude of at most five bytes. The input signature must be numerically
/// below the modulus. This is verification-only public-key arithmetic over
/// caller-supplied immutable bytes; it allocates nothing and uses caller data
/// rather than trusted key storage. Only the first modulus-length bytes of
/// the returned inline array are meaningful.
public func rsaPublicValue(
  modulusBytes: UnsafeRawBufferPointer, exponentBytes: UnsafeRawBufferPointer,
  signature: UnsafeRawBufferPointer
) -> InlineArray<1024, UInt8>? {
  guard modulusBytes.count > 0, modulusBytes.count <= 1024, signature.count == modulusBytes.count,
    exponentBytes.count > 0, exponentBytes.count <= 5,
    let lastExponentByte = exponentBytes.last, lastExponentByte & 1 == 1,
    exponentBytes.count > 1 || lastExponentByte >= 3
  else { return nil }
  let limbCount = (modulusBytes.count + 7) / 8
  guard let modulus = RSAVector(bigEndian: modulusBytes, count: limbCount),
    let input = RSAVector(bigEndian: signature, count: limbCount),
    RSAVector.less(input, modulus), let field = RSAField(modulus: modulus)
  else { return nil }
  return field.plain(field.pow(field.montgomery(input), exponent: exponentBytes)).bigEndian(count: signature.count)
}

private func rsaHash(_ kind: ChainDigest, _ message: UnsafeRawBufferPointer) -> RSADigestValue {
  var stream = RSADigestStream(kind)
  stream.put(message)
  return stream.finish()
}

private func digestInfoPrefix(_ kind: ChainDigest) -> InlineArray<19, UInt8> {
  switch kind {
  case .sha256:
    return [0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20]
  case .sha384:
    return [0x30, 0x41, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02, 0x05, 0x00, 0x04, 0x30]
  case .sha512:
    return [0x30, 0x51, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03, 0x05, 0x00, 0x04, 0x40]
  }
}

/// Verify exact PKCS#1 v1.5 DigestInfo padding for `kind` in an RSA encoded
/// message. `byteCount` is the modulus byte count and therefore the exact
/// encoded-message length; only that prefix of `encoded` is evidence. The
/// padding length, 0xff bytes, zero separator, DigestInfo prefix and digest
/// bytes must all match the recomputed digest of `message`.
public func verifyRSAPKCS1(
  _ kind: ChainDigest, encoded: InlineArray<1024, UInt8>, byteCount: Int,
  message: UnsafeRawBufferPointer
) -> Bool {
  let digest = rsaHash(kind, message)
  let prefix = digestInfoPrefix(kind)
  let tCount = 19 + digest.count
  guard byteCount >= tCount + 11, encoded[0] == 0, encoded[1] == 1 else { return false }
  let paddingCount = byteCount - tCount - 3
  for i in 0..<paddingCount where encoded[2 + i] != 0xff { return false }
  guard encoded[2 + paddingCount] == 0 else { return false }
  let start = 3 + paddingCount
  for i in 0..<19 where encoded[start + i] != prefix[i] { return false }
  for i in 0..<digest.count where encoded[start + 19 + i] != digest.bytes[i] { return false }
  return true
}

private func mgf1(
  _ kind: ChainDigest, seed: RSADigestValue, output: inout InlineArray<1024, UInt8>, count: Int
) {
  var produced = 0
  var counter: UInt32 = 0
  while produced < count {
    var stream = RSADigestStream(kind)
    for i in 0..<seed.count { stream.put(seed.bytes[i]) }
    for shift in stride(from: 24, through: 0, by: -8) {
      stream.put(UInt8(truncatingIfNeeded: counter >> shift))
    }
    let digest = stream.finish()
    var at = 0
    while produced < count && at < digest.count {
      output[produced] = digest.bytes[at]
      produced += 1
      at += 1
    }
    counter += 1
  }
}

/// Verify exact RSA-PSS encoding for `kind` under the TIR certificate
/// profile: MGF1 with the same digest, digest-length salt, zero-bit handling
/// and the trailer byte. `byteCount` is the modulus byte count and
/// `modulusBits` is the exact bit length advertised by the issuer key. False
/// covers every malformed encoding or digest mismatch; there is no partial
/// padding acceptance.
public func verifyRSAPSS(
  _ kind: ChainDigest, encoded: InlineArray<1024, UInt8>, byteCount: Int,
  modulusBits: Int, message: UnsafeRawBufferPointer
) -> Bool {
  let digest = rsaHash(kind, message)
  let h = digest.count
  let emBits = modulusBits - 1
  let emLength = (emBits + 7) / 8
  let zeroBits = 8 * emLength - emBits
  guard emLength >= 2 * h + 2, emLength <= byteCount else { return false }
  for i in 0..<(byteCount - emLength) where encoded[i] != 0 { return false }
  let start = byteCount - emLength
  guard encoded[start + emLength - 1] == 0xbc else { return false }
  if zeroBits != 0, encoded[start] >> (8 - zeroBits) != 0 { return false }
  let maskedLength = emLength - h - 1
  var seed = RSADigestValue(count: h)
  for i in 0..<h { seed.bytes[i] = encoded[start + maskedLength + i] }
  var mask = InlineArray<1024, UInt8>(repeating: 0)
  mgf1(kind, seed: seed, output: &mask, count: maskedLength)
  var db = InlineArray<1024, UInt8>(repeating: 0)
  for i in 0..<maskedLength { db[i] = encoded[start + i] ^ mask[i] }
  if zeroBits != 0 { db[0] &= UInt8(0xff >> zeroBits) }
  let paddingCount = maskedLength - h - 1
  for i in 0..<paddingCount where db[i] != 0 { return false }
  guard db[paddingCount] == 1 else { return false }
  var stream = RSADigestStream(kind)
  for _ in 0..<8 { stream.put(0) }
  for i in 0..<digest.count { stream.put(digest.bytes[i]) }
  for i in 0..<h { stream.put(db[paddingCount + 1 + i]) }
  let expected = stream.finish()
  for i in 0..<h where expected.bytes[i] != seed.bytes[i] { return false }
  return true
}

/// Verify one RSA certificate-signature obligation.
///
/// The modulus and exponent ranges must borrow the issuer certificate bytes
/// parsed as its SubjectPublicKeyInfo; the signature and message are the
/// exact certificate signature bit string and DER TBSCertificate bytes. This
/// function performs public-key conversion and then the selected PKCS#1
/// v1.5 or PSS padding proof. It does not decide chain admission by itself:
/// callers still owe structural, validity, purpose, revocation and trust
/// admission.
public func verifyRSACertificateSignature(
  kind: ChainDigest, pss: Bool, modulusBits: Int,
  issuerCertificate: UnsafeRawBufferPointer, modulusRange: Range<Int>, exponentRange: Range<Int>,
  message: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
) -> Bool {
  guard let modulusBytes = rsaSlice(issuerCertificate, modulusRange),
    let exponentBytes = rsaSlice(issuerCertificate, exponentRange),
    let encoded = rsaPublicValue(
      modulusBytes: modulusBytes, exponentBytes: exponentBytes, signature: signature)
  else { return false }
  if pss {
    return verifyRSAPSS(
      kind, encoded: encoded, byteCount: signature.count,
      modulusBits: modulusBits, message: message)
  }
  return verifyRSAPKCS1(kind, encoded: encoded, byteCount: signature.count, message: message)
}
