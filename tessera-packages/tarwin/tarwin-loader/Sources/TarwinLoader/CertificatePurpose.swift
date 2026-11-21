private let purposeBasicConstraints = DERFixedBytes(count: 3, bytes: (0x55, 0x1d, 0x13, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00))
private let purposeKeyUsage = DERFixedBytes(count: 3, bytes: (0x55, 0x1d, 0x0f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00))
private let purposeExtendedKeyUsage = DERFixedBytes(count: 3, bytes: (0x55, 0x1d, 0x25, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00))
private let purposeCodeSigning = DERFixedBytes(count: 8, bytes: (0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x03, 0x00, 0x00, 0x00))
private let purposeAnyExtendedKeyUsage = DERFixedBytes(count: 4, bytes: (0x55, 0x1d, 0x25, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00))

private func purposeElement(
  _ bytes: UnsafeRawBufferPointer, at pos: Int, end: Int
) -> (DERElement, Int)? {
  guard pos < end, let (element, next) = DERElement.element(in: bytes, at: pos), next <= end
  else { return nil }
  return (element, next)
}

private func purposeExact(_ bytes: UnsafeRawBufferPointer, _ range: Range<Int>) -> DERElement? {
  guard range.lowerBound >= 0, range.upperBound <= bytes.count,
    let (element, next) = DERElement.element(in: bytes, at: range.lowerBound),
    next == range.upperBound, element.encoded == range
  else { return nil }
  return element
}

private func purposeOID(_ bytes: UnsafeRawBufferPointer, _ range: Range<Int>, _ oid: DERFixedBytes) -> Bool {
  derFixedBytesEqual(bytes, range, oid)
}

private func purposeSame(_ bytes: UnsafeRawBufferPointer, _ left: Range<Int>, _ right: Range<Int>) -> Bool {
  guard left.count == right.count else { return false }
  for i in 0..<left.count where bytes[left.lowerBound + i] != bytes[right.lowerBound + i] {
    return false
  }
  return true
}

private func purposeBoolean(_ bytes: UnsafeRawBufferPointer, _ element: DERElement) -> Bool? {
  guard element.tag == 0x01, element.content.count == 1 else { return nil }
  switch bytes[element.content.lowerBound] {
  case 0: return false
  case 0xff: return true
  default: return nil
  }
}

private func purposeInteger(_ bytes: UnsafeRawBufferPointer, _ element: DERElement) -> UInt64? {
  guard element.tag == 0x02, element.content.count > 0,
    bytes[element.content.lowerBound] & 0x80 == 0
  else { return nil }
  if element.content.count == 1, bytes[element.content.lowerBound] == 0 { return 0 }
  var start = element.content.lowerBound
  if bytes[start] == 0 {
    guard element.content.count > 1, bytes[start + 1] & 0x80 != 0 else { return nil }
    start += 1
  }
  var value: UInt64 = 0
  for i in start..<element.content.upperBound {
    guard value <= (UInt64.max - UInt64(bytes[i])) / 256 else { return nil }
    value = value * 256 + UInt64(bytes[i])
  }
  return value
}

private func purposeConstraints(
  _ bytes: UnsafeRawBufferPointer
) -> (ca: Bool, pathLength: UInt64?)? {
  guard let sequence = DERElement.exactly(bytes), sequence.tag == 0x30 else { return nil }
  let end = sequence.content.upperBound
  var pos = sequence.content.lowerBound
  var ca = false
  var pathLength: UInt64?
  if let (first, afterFirst) = purposeElement(bytes, at: pos, end: end) {
    if first.tag == 0x01 {
      guard let value = purposeBoolean(bytes, first), value else { return nil }
      ca = value
      pos = afterFirst
    }
    if pos < end {
      guard let (integer, afterInteger) = purposeElement(bytes, at: pos, end: end),
        integer.tag == 0x02, afterInteger == end,
        let length = purposeInteger(bytes, integer)
      else { return nil }
      pathLength = length
      pos = afterInteger
    }
  }
  guard pos == end, ca || pathLength == nil else { return nil }
  return (ca, pathLength)
}

private func purposeUsageBits(_ bytes: UnsafeRawBufferPointer) -> UInt16? {
  guard let bitString = DERElement.exactly(bytes), bitString.tag == 0x03,
    bitString.content.count >= 1
  else { return nil }
  let start = bitString.content.lowerBound
  let unused = bytes[start]
  let count = bitString.content.count - 1
  guard unused <= 7 else { return nil }
  if count == 0 { return unused == 0 ? 0 : nil }
  guard bytes[start + count] & ((UInt8(1) << unused) - 1) == 0 else { return nil }
  var bits: UInt16 = 0
  for i in 0..<min(2, count) { bits |= UInt16(bytes[start + 1 + i]) << UInt16(8 * (1 - i)) }
  return bits
}

private func purposeAnyCodeSigning(_ bytes: UnsafeRawBufferPointer) -> Bool? {
  guard let sequence = DERElement.exactly(bytes), sequence.tag == 0x30,
    !sequence.content.isEmpty
  else { return nil }
  var found = false
  var pos = sequence.content.lowerBound
  while pos < sequence.content.upperBound {
    guard let (oid, next) = purposeElement(bytes, at: pos, end: sequence.content.upperBound),
      oid.tag == 0x06
    else { return nil }
    if purposeOID(bytes, oid.content, purposeCodeSigning)
      || purposeOID(bytes, oid.content, purposeAnyExtendedKeyUsage)
    {
      found = true
    }
    pos = next
  }
  return found
}

/// Whether X.509 extensions permit a certificate to occupy this position in a
/// code-signing chain. Non-leaf certificates require CA basic constraints,
/// honor pathLenConstraint against the non-self-issued CA certificates below,
/// and must permit certificate signing when keyUsage is present. A leaf with
/// keyUsage must permit digitalSignature; a leaf or CA with extended keyUsage
/// must permit codeSigning directly or through anyExtendedKeyUsage. Duplicate
/// or malformed extensions reject. Absent usage extensions retain X.509's
/// unrestricted meaning.
public func certificatePurposeAllows(
  _ bytes: UnsafeRawBufferPointer, certificate: X509Certificate,
  leaf: Bool, caCertificatesBelow: Int
) -> Bool {
  guard let range = certificate.extensions else { return leaf }
  guard let extensions = purposeExact(bytes, range), extensions.tag == 0x30 else { return false }
  var constraints: (ca: Bool, pathLength: UInt64?)?
  var usage: UInt16?
  var extended: Bool?
  var pos = extensions.content.lowerBound
  while pos < extensions.content.upperBound {
    guard let (item, afterItem) = purposeElement(bytes, at: pos, end: extensions.content.upperBound),
      item.tag == 0x30,
      let (oid, afterOID) = purposeElement(
        bytes, at: item.content.lowerBound, end: item.content.upperBound),
      oid.tag == 0x06, validOIDContent(bytes, oid.content)
    else { return false }
    var priorPosition = extensions.content.lowerBound
    while priorPosition < item.encoded.lowerBound {
      guard let (prior, afterPrior) = purposeElement(bytes, at: priorPosition, end: extensions.content.upperBound),
        prior.tag == 0x30,
        let (priorOID, _) = purposeElement(
          bytes, at: prior.content.lowerBound, end: prior.content.upperBound),
        priorOID.tag == 0x06, validOIDContent(bytes, priorOID.content)
      else { return false }
      if purposeSame(bytes, oid.content, priorOID.content) { return false }
      priorPosition = afterPrior
    }
    var critical = false
    var valuePosition = afterOID
    if valuePosition < item.content.upperBound,
      let (boolean, afterBoolean) = purposeElement(
        bytes, at: valuePosition, end: item.content.upperBound),
      boolean.tag == 0x01
    {
      guard let value = purposeBoolean(bytes, boolean), value else { return false }
      critical = value
      valuePosition = afterBoolean
    }
    let recognizedPurpose = purposeOID(bytes, oid.content, purposeBasicConstraints)
      || purposeOID(bytes, oid.content, purposeKeyUsage)
      || purposeOID(bytes, oid.content, purposeExtendedKeyUsage)
    if critical, !recognizedPurpose { return false }
    guard let (octets, afterOctets) = purposeElement(
      bytes, at: valuePosition, end: item.content.upperBound),
      octets.tag == 0x04, afterOctets == item.content.upperBound
    else { return false }
    let value = UnsafeRawBufferPointer(rebasing: bytes[octets.content])
    if purposeOID(bytes, oid.content, purposeBasicConstraints) {
      guard let parsed = purposeConstraints(value) else { return false }
      constraints = parsed
    } else if purposeOID(bytes, oid.content, purposeKeyUsage) {
      guard let parsed = purposeUsageBits(value) else { return false }
      usage = parsed
    } else if purposeOID(bytes, oid.content, purposeExtendedKeyUsage) {
      guard let parsed = purposeAnyCodeSigning(value) else { return false }
      extended = parsed
    }
    pos = afterItem
  }
  if extended == false { return false }
  if leaf {
    guard let usage else { return true }
    return usage & 0x8000 != 0
  }
  guard constraints?.ca == true else { return false }
  if let usage, usage & 0x0400 == 0 { return false }
  if let pathLength = constraints?.pathLength, pathLength < UInt64(caCertificatesBelow) {
    return false
  }
  return true
}
