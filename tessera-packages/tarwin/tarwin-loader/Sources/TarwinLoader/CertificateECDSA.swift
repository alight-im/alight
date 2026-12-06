private struct ECVector {
  var words = InlineArray<6, UInt64>(repeating: 0)
  var count: Int

  init(count: Int) { self.count = count }

  init(words4: InlineArray<4, UInt64>) {
    count = 4
    for i in 0..<4 { words[i] = words4[i] }
  }

  init(words6: InlineArray<6, UInt64>) {
    count = 6
    for i in 0..<6 { words[i] = words6[i] }
  }

  init(bigEndian bytes: UnsafeRawBufferPointer, count: Int) {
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

  static func == (_ left: ECVector, _ right: ECVector) -> Bool {
    guard left.count == right.count else { return false }
    for i in 0..<left.count where left.words[i] != right.words[i] { return false }
    return true
  }

  static func less(_ left: ECVector, _ right: ECVector) -> Bool {
    for i in stride(from: left.count - 1, through: 0, by: -1) where left.words[i] != right.words[i] {
      return left.words[i] < right.words[i]
    }
    return false
  }

  static func subtract(_ left: ECVector, _ right: ECVector) -> (ECVector, Bool) {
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

  func subtractingTwo() -> ECVector {
    var result = self
    var borrow = false
    for i in 0..<count {
      let amount: UInt64 = i == 0 ? 2 : 0
      let (first, overflow1) = result.words[i].subtractingReportingOverflow(amount)
      let (second, overflow2) = first.subtractingReportingOverflow(borrow ? 1 : 0)
      result.words[i] = second
      borrow = overflow1 || overflow2
    }
    return result
  }
}

private struct ECField {
  let modulus: ECVector
  let n0: UInt64
  let one: ECVector
  let r2: ECVector

  init(modulus: ECVector) {
    self.modulus = modulus
    var inverse: UInt64 = 1
    for _ in 0..<6 { inverse = inverse &* (2 &- modulus.words[0] &* inverse) }
    n0 = 0 &- inverse
    var r = ECVector(count: modulus.count)
    r.words[0] = 1
    for _ in 0..<(64 * modulus.count) { r = ECField.add(r, r, modulus) }
    one = r
    for _ in 0..<(64 * modulus.count) { r = ECField.add(r, r, modulus) }
    r2 = r
  }

  static func add(_ left: ECVector, _ right: ECVector, _ modulus: ECVector) -> ECVector {
    var sum = left
    var carry = false
    for i in 0..<left.count {
      let (first, overflow1) = left.words[i].addingReportingOverflow(right.words[i])
      let (second, overflow2) = first.addingReportingOverflow(carry ? 1 : 0)
      sum.words[i] = second
      carry = overflow1 || overflow2
    }
    return carry || !ECVector.less(sum, modulus) ? ECVector.subtract(sum, modulus).0 : sum
  }

  func add(_ left: ECVector, _ right: ECVector) -> ECVector { ECField.add(left, right, modulus) }

  func sub(_ left: ECVector, _ right: ECVector) -> ECVector {
    let (difference, borrow) = ECVector.subtract(left, right)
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

  func mul(_ left: ECVector, _ right: ECVector) -> ECVector {
    var t = InlineArray<8, UInt64>(repeating: 0)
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
    var result = ECVector(count: n)
    for i in 0..<n { result.words[i] = t[i] }
    return t[n] != 0 || !ECVector.less(result, modulus) ? ECVector.subtract(result, modulus).0 : result
  }

  func square(_ value: ECVector) -> ECVector { mul(value, value) }
  func montgomery(_ value: ECVector) -> ECVector { mul(value, r2) }

  func plain(_ value: ECVector) -> ECVector {
    var one = ECVector(count: modulus.count)
    one.words[0] = 1
    return mul(value, one)
  }

  func pow(_ value: ECVector, exponent: ECVector) -> ECVector {
    var result = one
    for bitIndex in stride(from: 64 * exponent.count - 1, through: 0, by: -1) {
      result = square(result)
      if exponent.words[bitIndex / 64] >> UInt64(bitIndex % 64) & 1 == 1 {
        result = mul(result, value)
      }
    }
    return result
  }

  func inverse(_ value: ECVector) -> ECVector { pow(value, exponent: modulus.subtractingTwo()) }

  func element(bigEndian bytes: UnsafeRawBufferPointer) -> ECVector? {
    guard bytes.count <= 8 * modulus.count else { return nil }
    let result = ECVector(bigEndian: bytes, count: modulus.count)
    return ECVector.less(result, modulus) ? result : nil
  }
}

private enum ECCurveKind {
  case p256, p384
}

private struct ECCurve {
  struct Point {
    var x: ECVector
    var y: ECVector
    var z: ECVector
  }

  let kind: ECCurveKind
  let field: ECField
  let order: ECField
  let b: ECVector
  let generator: Point
  let byteCount: Int

  init(_ kind: ECCurveKind) {
    self.kind = kind
    switch kind {
    case .p256:
      let p = ECVector(words4: [
        0xffff_ffff_ffff_ffff, 0x0000_0000_ffff_ffff,
        0x0000_0000_0000_0000, 0xffff_ffff_0000_0001,
      ])
      let n = ECVector(words4: [
        0xf3b9_cac2_fc63_2551, 0xbce6_faad_a717_9e84,
        0xffff_ffff_ffff_ffff, 0xffff_ffff_0000_0000,
      ])
      field = ECField(modulus: p)
      order = ECField(modulus: n)
      b = field.montgomery(ECVector(words4: [
        0x3bce_3c3e_27d2_604b, 0x651d_06b0_cc53_b0f6,
        0xb3eb_bd55_7698_86bc, 0x5ac6_35d8_aa3a_93e7,
      ]))
      let x = field.montgomery(ECVector(words4: [
        0xf4a1_3945_d898_c296, 0x7703_7d81_2deb_33a0,
        0xf8bc_e6e5_63a4_40f2, 0x6b17_d1f2_e12c_4247,
      ]))
      let y = field.montgomery(ECVector(words4: [
        0xcbb6_4068_37bf_51f5, 0x2bce_3357_6b31_5ece,
        0x8ee7_eb4a_7c0f_9e16, 0x4fe3_42e2_fe1a_7f9b,
      ]))
      generator = Point(x: x, y: y, z: field.one)
      byteCount = 32
    case .p384:
      let p = ECVector(words6: [
        0x0000_0000_ffff_ffff, 0xffff_ffff_0000_0000,
        0xffff_ffff_ffff_fffe, 0xffff_ffff_ffff_ffff,
        0xffff_ffff_ffff_ffff, 0xffff_ffff_ffff_ffff,
      ])
      let n = ECVector(words6: [
        0xecec_196a_ccc5_2973, 0x581a_0db2_48b0_a77a,
        0xc763_4d81_f437_2ddf, 0xffff_ffff_ffff_ffff,
        0xffff_ffff_ffff_ffff, 0xffff_ffff_ffff_ffff,
      ])
      field = ECField(modulus: p)
      order = ECField(modulus: n)
      b = field.montgomery(ECVector(words6: [
        0x2a85_c8ed_d3ec_2aef, 0xc656_398d_8a2e_d19d,
        0x0314_088f_5013_875a, 0x181d_9c6e_fe81_4112,
        0x988e_056b_e3f8_2d19, 0xb331_2fa7_e23e_e7e4,
      ]))
      let x = field.montgomery(ECVector(words6: [
        0x3a54_5e38_7276_0ab7, 0x5502_f25d_bf55_296c,
        0x59f7_41e0_8254_2a38, 0x6e1d_3b62_8ba7_9b98,
        0x8eb1_c71e_f320_ad74, 0xaa87_ca22_be8b_0537,
      ]))
      let y = field.montgomery(ECVector(words6: [
        0x7a43_1d7c_90ea_0e5f, 0x0a60_b1ce_1d7e_819d,
        0xe9da_3113_b5f0_b8c0, 0xf8f4_1dbd_289a_147c,
        0x5d9e_98bf_9292_dc29, 0x3617_de4a_9626_2c6f,
      ]))
      generator = Point(x: x, y: y, z: field.one)
      byteCount = 48
    }
  }

  var infinity: Point {
    Point(x: ECVector(count: field.modulus.count), y: field.one, z: ECVector(count: field.modulus.count))
  }

  func double(_ point: Point) -> Point {
    if point.z.isZero() { return point }
    let delta = field.square(point.z)
    let gamma = field.square(point.y)
    let beta = field.mul(point.x, gamma)
    let t = field.mul(field.sub(point.x, delta), field.add(point.x, delta))
    let alpha = field.add(field.add(t, t), t)
    let beta4 = field.add(field.add(beta, beta), field.add(beta, beta))
    let x3 = field.sub(field.square(alpha), field.add(beta4, beta4))
    let z3 = field.sub(field.sub(field.square(field.add(point.y, point.z)), gamma), delta)
    let gamma2 = field.square(gamma)
    let gamma8 = field.add(
      field.add(field.add(gamma2, gamma2), field.add(gamma2, gamma2)),
      field.add(field.add(gamma2, gamma2), field.add(gamma2, gamma2)))
    return Point(
      x: x3,
      y: field.sub(field.mul(alpha, field.sub(beta4, x3)), gamma8),
      z: z3)
  }

  func add(_ first: Point, _ second: Point) -> Point {
    if first.z.isZero() { return second }
    if second.z.isZero() { return first }
    let z1z1 = field.square(first.z)
    let z2z2 = field.square(second.z)
    let u1 = field.mul(first.x, z2z2)
    let u2 = field.mul(second.x, z1z1)
    let s1 = field.mul(field.mul(first.y, second.z), z2z2)
    let s2 = field.mul(field.mul(second.y, first.z), z1z1)
    if u1 == u2 { return s1 == s2 ? double(first) : infinity }
    let h = field.sub(u2, u1)
    let r = field.sub(s2, s1)
    let hh = field.square(h)
    let hhh = field.mul(h, hh)
    let v = field.mul(u1, hh)
    let x3 = field.sub(field.sub(field.square(r), hhh), field.add(v, v))
    return Point(
      x: x3,
      y: field.sub(field.mul(r, field.sub(v, x3)), field.mul(s1, hhh)),
      z: field.mul(field.mul(first.z, second.z), h))
  }

  func multiply(_ point: Point, _ scalar: ECVector) -> Point {
    var result = infinity
    for bitIndex in stride(from: 64 * scalar.count - 1, through: 0, by: -1) {
      result = double(result)
      if scalar.words[bitIndex / 64] >> UInt64(bitIndex % 64) & 1 == 1 {
        result = add(result, point)
      }
    }
    return result
  }

  func affine(_ point: Point) -> (x: ECVector, y: ECVector)? {
    guard !point.z.isZero() else { return nil }
    let inverse = field.inverse(point.z)
    let inverse2 = field.square(inverse)
    return (
      field.plain(field.mul(point.x, inverse2)),
      field.plain(field.mul(point.y, field.mul(inverse2, inverse)))
    )
  }

  func decode(_ bytes: UnsafeRawBufferPointer) -> Point? {
    guard bytes.count == 1 + 2 * byteCount, bytes[0] == 4 else { return nil }
    let xBytes = UnsafeRawBufferPointer(rebasing: bytes[1...(byteCount)])
    let yBytes = UnsafeRawBufferPointer(rebasing: bytes[(1 + byteCount)...(2 * byteCount)])
    guard let xPlain = field.element(bigEndian: xBytes),
      let yPlain = field.element(bigEndian: yBytes)
    else { return nil }
    let x = field.montgomery(xPlain)
    let y = field.montgomery(yPlain)
    let x3 = field.mul(field.square(x), x)
    let threeX = field.add(field.add(x, x), x)
    let right = field.add(field.sub(x3, threeX), b)
    return field.square(y) == right ? Point(x: x, y: y, z: field.one) : nil
  }

  func scalar(digest: RSADigestValue) -> ECVector {
    let count = min(byteCount, digest.count)
    var result = ECVector(count: order.modulus.count)
    for i in 0..<count {
      let littleIndex = count - 1 - i
      result.words[littleIndex >> 3] |= UInt64(digest.bytes[i]) << UInt64((littleIndex & 7) * 8)
    }
    if !ECVector.less(result, order.modulus) { result = ECVector.subtract(result, order.modulus).0 }
    return result
  }

  func reduced(_ value: ECVector) -> ECVector {
    ECVector.less(value, order.modulus) ? value : ECVector.subtract(value, order.modulus).0
  }

  func verify(
    publicKey: UnsafeRawBufferPointer, digest: RSADigestValue, signature: UnsafeRawBufferPointer
  ) -> Bool {
    guard let key = decode(publicKey),
      let sequence = DERElement.exactly(signature), sequence.tag == 0x30,
      let (rElement, afterR) = DERElement.element(in: signature, at: sequence.content.lowerBound),
      let (sElement, afterS) = DERElement.element(in: signature, at: afterR),
      afterS == sequence.content.upperBound,
      let rMagnitude = positiveIntegerRange(signature, rElement),
      let sMagnitude = positiveIntegerRange(signature, sElement)
    else { return false }
    let rBytes = UnsafeRawBufferPointer(rebasing: signature[rMagnitude])
    let sBytes = UnsafeRawBufferPointer(rebasing: signature[sMagnitude])
    guard let r = order.element(bigEndian: rBytes),
      let s = order.element(bigEndian: sBytes), !r.isZero(), !s.isZero()
    else { return false }
    let w = order.inverse(order.montgomery(s))
    let z = scalar(digest: digest)
    let u1 = order.plain(order.mul(order.montgomery(z), w))
    let u2 = order.plain(order.mul(order.montgomery(r), w))
    guard let point = affine(add(multiply(generator, u1), multiply(key, u2))) else { return false }
    return reduced(point.x) == r
  }
}

private func positiveIntegerRange(
  _ bytes: UnsafeRawBufferPointer, _ element: DERElement
) -> Range<Int>? {
  guard element.tag == 0x02, element.content.count > 0,
    bytes[element.content.lowerBound] & 0x80 == 0
  else { return nil }
  if bytes[element.content.lowerBound] == 0 {
    guard element.content.count > 1,
      bytes[element.content.lowerBound + 1] & 0x80 != 0
    else { return nil }
    return element.content.lowerBound + 1..<element.content.upperBound
  }
  return element.content
}

/// Verify one ECDSA certificate-signature obligation on P-256 or P-384.
///
/// The public-key range must borrow the issuer certificate bytes parsed as its
/// SubjectPublicKeyInfo. The signature is the strict DER ECDSA sequence and
/// the message is the exact DER TBSCertificate byte string. The verifier
/// checks the point encoding and curve equation, rejects malformed or
/// out-of-range scalar integers, recomputes the selected transcript digest and
/// performs the curve equation in fixed inline arithmetic. It allocates
/// nothing and does not decide certificate-chain admission by itself.
public func verifyECDSACertificateSignature(
  kind: ChainDigest, p384: Bool,
  issuerCertificate: UnsafeRawBufferPointer, publicKeyRange: Range<Int>,
  message: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
) -> Bool {
  guard publicKeyRange.lowerBound >= 0, publicKeyRange.upperBound <= issuerCertificate.count
  else { return false }
  let publicKey = UnsafeRawBufferPointer(rebasing: issuerCertificate[publicKeyRange])
  var stream = RSADigestStream(kind)
  stream.put(message)
  let digest = stream.finish()
  return ECCurve(p384 ? .p384 : .p256).verify(
    publicKey: publicKey, digest: digest, signature: signature)
}
