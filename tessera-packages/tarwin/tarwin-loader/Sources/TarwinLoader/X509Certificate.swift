/// One strict DER element borrowing its original immutable input. Ranges are
/// byte ranges in that input; `content` excludes tag and length octets.
public struct DERElement {
  public let tag: UInt8
  public let content: Range<Int>
  public let encoded: Range<Int>

  public static func element(
    in bytes: UnsafeRawBufferPointer, at start: Int
  ) -> (element: DERElement, next: Int)? {
    guard start >= 0, start + 2 <= bytes.count, bytes[start] & 0x1f != 0x1f else { return nil }
    var pos = start + 2
    let first = Int(bytes[start + 1])
    var length: UInt64
    if first < 0x80 {
      length = UInt64(first)
    } else {
      let count = first & 0x7f
      guard count > 0, count <= 8, pos + count <= bytes.count, bytes[pos] != 0 else { return nil }
      length = 0
      for i in 0..<count { length = length << 8 | UInt64(bytes[pos + i]) }
      guard length >= 0x80 else { return nil }
      pos += count
    }
    guard length <= UInt64(bytes.count - pos) else { return nil }
    let end = pos + Int(length)
    return (DERElement(tag: bytes[start], content: pos..<end, encoded: start..<end), end)
  }

  public static func exactly(_ bytes: UnsafeRawBufferPointer) -> DERElement? {
    guard let (element, next) = element(in: bytes, at: 0), next == bytes.count else { return nil }
    return element
  }

  /// Visits every child filling a constructed element, in encoded order.
  public func children(
    in bytes: UnsafeRawBufferPointer, _ body: (DERElement) -> Bool
  ) -> Bool {
    guard tag & 0x20 != 0 else { return false }
    var pos = content.lowerBound
    while pos < content.upperBound {
      guard let (child, next) = DERElement.element(in: bytes, at: pos), next <= content.upperBound,
        body(child)
      else { return false }
      pos = next
    }
    return pos == content.upperBound
  }
}

public func derBytesEqual(
  _ bytes: UnsafeRawBufferPointer, _ a: Range<Int>, _ b: Range<Int>
) -> Bool {
  guard a.count == b.count else { return false }
  for i in 0..<a.count where bytes[a.lowerBound + i] != bytes[b.lowerBound + i] { return false }
  return true
}

private func validDERBitStringContent(
  _ bytes: UnsafeRawBufferPointer, _ content: Range<Int>
) -> Bool {
  guard content.count >= 1, content.upperBound <= bytes.count else { return false }
  let unused = bytes[content.lowerBound]
  guard unused <= 7 else { return false }
  if content.count == 1 { return unused == 0 }
  guard unused != 0 else { return true }
  let mask = UInt8((UInt16(1) << UInt16(unused)) - 1)
  return bytes[content.upperBound - 1] & mask == 0
}

private func validCertificateSerialNumber(
  _ bytes: UnsafeRawBufferPointer, _ content: Range<Int>
) -> Bool {
  guard content.count >= 1, content.count <= 20, content.upperBound <= bytes.count else {
    return false
  }
  let first = bytes[content.lowerBound]
  guard first & 0x80 == 0 else { return false }
  if first == 0 {
    guard content.count > 1 else { return false }
    guard bytes[content.lowerBound + 1] & 0x80 != 0 else { return false }
  }
  for i in content where bytes[i] != 0 { return true }
  return false
}

func validOIDContent(_ bytes: UnsafeRawBufferPointer, _ content: Range<Int>) -> Bool {
  guard content.lowerBound >= 0, content.upperBound <= bytes.count, !content.isEmpty else {
    return false
  }
  var pos = content.lowerBound
  // `pos` passes inout rather than being captured: a nested function's
  // capture of an outer `var` boxes it on the heap, and the freestanding
  // loader allocates nothing.
  func subidentifier(_ at: inout Int) -> Bool {
    var first = true
    while at < content.upperBound {
      let byte = bytes[at]
      if first, byte == 0x80 { return false }
      first = false
      at += 1
      if byte & 0x80 == 0 { return true }
    }
    return false
  }
  guard subidentifier(&pos) else { return false }
  while pos < content.upperBound {
    guard subidentifier(&pos) else { return false }
  }
  return true
}

private func encodedPrecedes(
  _ bytes: UnsafeRawBufferPointer, _ left: Range<Int>, _ right: Range<Int>
) -> Bool {
  for i in 0..<min(left.count, right.count) {
    let a = bytes[left.lowerBound + i]
    let b = bytes[right.lowerBound + i]
    if a != b { return a < b }
  }
  return left.count < right.count
}

private func validCertificateName(_ bytes: UnsafeRawBufferPointer, _ range: Range<Int>) -> Bool {
  guard range.lowerBound >= 0, range.upperBound <= bytes.count,
    let (name, afterName) = DERElement.element(in: bytes, at: range.lowerBound),
    afterName == range.upperBound, name.encoded == range, name.tag == 0x30
  else { return false }
  var pos = name.content.lowerBound
  while pos < name.content.upperBound {
    guard let (rdn, afterRDN) = DERElement.element(in: bytes, at: pos),
      afterRDN <= name.content.upperBound, rdn.tag == 0x31, !rdn.content.isEmpty
    else { return false }
    var atvPosition = rdn.content.lowerBound
    var previous: Range<Int>?
    while atvPosition < rdn.content.upperBound {
      guard let (atv, afterATV) = DERElement.element(in: bytes, at: atvPosition),
        afterATV <= rdn.content.upperBound, atv.tag == 0x30
      else { return false }
      if let previous, !encodedPrecedes(bytes, previous, atv.encoded) { return false }
      previous = atv.encoded
      guard let (type, afterType) = DERElement.element(in: bytes, at: atv.content.lowerBound),
        type.tag == 0x06, validOIDContent(bytes, type.content),
        let (_, afterValue) = DERElement.element(in: bytes, at: afterType),
        afterValue == atv.content.upperBound
      else { return false }
      atvPosition = afterATV
    }
    pos = afterRDN
  }
  return true
}

/// The X.509 certificate fields needed by TIR chain validation. This is strict
/// structural DER evidence only; it does not verify any signature or trust.
/// Parsing borrows the input and allocates no storage.
public struct X509Certificate {
  public let tbs: Range<Int>
  public let serial: Range<Int>
  public let signatureAlgorithm: Range<Int>
  public let signature: Range<Int>
  public let issuer: Range<Int>
  public let subject: Range<Int>
  public let notBeforeTag: UInt8
  public let notBefore: Range<Int>
  public let notAfterTag: UInt8
  public let notAfter: Range<Int>
  public let publicKeyAlgorithm: Range<Int>
  public let publicKey: Range<Int>
  public let extensions: Range<Int>?

  public init?(_ bytes: UnsafeRawBufferPointer) {
    func element(at pos: Int) -> (DERElement, Int)? {
      DERElement.element(in: bytes, at: pos)
    }
    func exactlyOneChild(_ parent: DERElement, _ tag: UInt8) -> DERElement? {
      guard parent.tag & 0x20 != 0, let (child, next) = element(at: parent.content.lowerBound),
        child.tag == tag, next == parent.content.upperBound
      else { return nil }
      return child
    }
    guard let top = DERElement.exactly(bytes), top.tag == 0x30,
      let (tbsElement, afterTBS) = element(at: top.content.lowerBound),
      tbsElement.tag == 0x30,
      let (outerAlgorithm, afterOuterAlgorithm) = element(at: afterTBS),
      outerAlgorithm.tag == 0x30,
      let (outerSignature, afterOuterSignature) = element(at: afterOuterAlgorithm),
      outerSignature.tag == 0x03,
      afterOuterSignature == top.content.upperBound,
      outerSignature.content.count >= 1,
      bytes[outerSignature.content.lowerBound] == 0
    else { return nil }

    var pos = tbsElement.content.lowerBound
    // `pos` passes inout rather than being captured: a nested function's
    // capture of an outer `var` boxes it on the heap, and the freestanding
    // loader allocates nothing.
    func read(_ tag: UInt8, _ at: inout Int) -> DERElement? {
      guard let (item, next) = element(at: at), item.tag == tag else { return nil }
      at = next
      return item
    }
    guard let version = read(0xa0, &pos), let versionValue = exactlyOneChild(version, 0x02),
      versionValue.content.count == 1, bytes[versionValue.content.lowerBound] == 2,
      let serial = read(0x02, &pos), validCertificateSerialNumber(bytes, serial.content),
      let innerAlgorithm = read(0x30, &pos),
      derBytesEqual(bytes, innerAlgorithm.encoded, outerAlgorithm.encoded),
      let issuer = read(0x30, &pos),
      let validity = read(0x30, &pos),
      let subject = read(0x30, &pos),
      validCertificateName(bytes, issuer.encoded), validCertificateName(bytes, subject.encoded),
      let spki = read(0x30, &pos)
    else { return nil }

    guard let (notBefore, afterNotBefore) = element(at: validity.content.lowerBound),
      notBefore.tag == 0x17 || notBefore.tag == 0x18,
      let (notAfter, afterNotAfter) = element(at: afterNotBefore),
      notAfter.tag == 0x17 || notAfter.tag == 0x18,
      afterNotAfter == validity.content.upperBound,
      x509TimeSeconds(bytes, tag: notBefore.tag, range: notBefore.content) != nil,
      x509TimeSeconds(bytes, tag: notAfter.tag, range: notAfter.content) != nil
    else { return nil }

    guard let (keyAlgorithm, afterKeyAlgorithm) = element(at: spki.content.lowerBound),
      keyAlgorithm.tag == 0x30,
      let (keyBits, afterKeyBits) = element(at: afterKeyAlgorithm),
      keyBits.tag == 0x03,
      afterKeyBits == spki.content.upperBound,
      keyBits.content.count >= 1,
      bytes[keyBits.content.lowerBound] == 0
    else { return nil }

    // Optional issuer/subject unique identifiers and extensions have a fixed
    // order in TBSCertificate. Reject trailing or out-of-order fields.
    var sawIssuerUnique = false, sawSubjectUnique = false
    var extensionRange: Range<Int>?
    while pos < tbsElement.content.upperBound {
      guard let (item, next) = element(at: pos) else { return nil }
      if item.tag == 0x81 {
        guard !sawIssuerUnique, !sawSubjectUnique,
          validDERBitStringContent(bytes, item.content)
        else { return nil }
        sawIssuerUnique = true
      } else if item.tag == 0x82 {
        guard !sawSubjectUnique, validDERBitStringContent(bytes, item.content) else { return nil }
        sawSubjectUnique = true
      } else if item.tag == 0xa3 {
        guard next == tbsElement.content.upperBound,
          let sequence = exactlyOneChild(item, 0x30), !sequence.content.isEmpty
        else { return nil }
        extensionRange = sequence.encoded
      } else {
        return nil
      }
      pos = next
    }

    self.tbs = tbsElement.encoded
    self.serial = serial.content
    signatureAlgorithm = outerAlgorithm.encoded
    signature = outerSignature.content.lowerBound + 1..<outerSignature.content.upperBound
    self.issuer = issuer.encoded
    self.subject = subject.encoded
    notBeforeTag = notBefore.tag
    self.notBefore = notBefore.content
    notAfterTag = notAfter.tag
    self.notAfter = notAfter.content
    publicKeyAlgorithm = keyAlgorithm.encoded
    publicKey = keyBits.content.lowerBound + 1..<keyBits.content.upperBound
    extensions = extensionRange
  }
}

private func decimal2(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> Int64? {
  guard bytes[at] >= 48, bytes[at] <= 57, bytes[at + 1] >= 48, bytes[at + 1] <= 57
  else { return nil }
  return Int64(bytes[at] - 48) * 10 + Int64(bytes[at + 1] - 48)
}

private func leapYear(_ year: Int64) -> Bool {
  year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

/// Parse the strict DER form of an X.509 UTCTime or GeneralizedTime. Only the
/// required seconds-and-Z forms are accepted, with valid calendar dates.
/// The result is seconds since the Unix epoch and may be negative.
public func x509TimeSeconds(
  _ bytes: UnsafeRawBufferPointer, tag: UInt8, range: Range<Int>
) -> Int64? {
  guard range.lowerBound >= 0, range.upperBound <= bytes.count else { return nil }
  let year: Int64
  let pos: Int
  if tag == 0x17 {
    guard range.count == 13, let yy = decimal2(bytes, range.lowerBound) else { return nil }
    year = yy <= 49 ? 2000 + yy : 1900 + yy
    pos = range.lowerBound + 2
  } else if tag == 0x18 {
    guard range.count == 15, let hi = decimal2(bytes, range.lowerBound),
      let lo = decimal2(bytes, range.lowerBound + 2)
    else { return nil }
    year = hi * 100 + lo
    pos = range.lowerBound + 4
  } else {
    return nil
  }
  guard bytes[range.upperBound - 1] == 90,
    let month = decimal2(bytes, pos), let day = decimal2(bytes, pos + 2),
    let hour = decimal2(bytes, pos + 4), let minute = decimal2(bytes, pos + 6),
    let second = decimal2(bytes, pos + 8),
    (1...12).contains(month), hour <= 23, minute <= 59, second <= 59
  else { return nil }
  let monthDays: Int64
  switch month {
  case 1, 3, 5, 7, 8, 10, 12: monthDays = 31
  case 4, 6, 9, 11: monthDays = 30
  default: monthDays = leapYear(year) ? 29 : 28
  }
  guard day >= 1, day <= monthDays else { return nil }
  let y = year - (month <= 2 ? 1 : 0)
  let era = (y >= 0 ? y : y - 399) / 400
  let yoe = y - era * 400
  let mp = month + (month > 2 ? -3 : 9)
  let doy = (153 * mp + 2) / 5 + day - 1
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
  let days = era * 146097 + doe - 719468
  return days * 86400 + hour * 3600 + minute * 60 + second
}

/// Validity interval for one structurally parsed certificate. This is calendar
/// evidence only; chain validation decides whether the interval is trusted.
public struct X509Validity {
  public let notBefore: Int64
  public let notAfter: Int64
}

public func x509Validity(
  _ bytes: UnsafeRawBufferPointer, certificate: X509Certificate
) -> X509Validity? {
  guard let before = x509TimeSeconds(
    bytes, tag: certificate.notBeforeTag, range: certificate.notBefore),
    let after = x509TimeSeconds(
      bytes, tag: certificate.notAfterTag, range: certificate.notAfter),
    before < after
  else { return nil }
  let utcStart: Int64 = -631152000
  let utcEnd: Int64 = 2524608000
  func correctTag(_ tag: UInt8, _ time: Int64) -> Bool {
    let utcRange = time >= utcStart && time < utcEnd
    return tag == 0x17 ? utcRange : !utcRange
  }
  guard correctTag(certificate.notBeforeTag, before),
    correctTag(certificate.notAfterTag, after)
  else { return nil }
  return X509Validity(notBefore: before, notAfter: after)
}
