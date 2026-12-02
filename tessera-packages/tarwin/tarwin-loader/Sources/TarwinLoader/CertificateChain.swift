/// Structural view of the RFC 8785 `chain` object carried by TSG1. Ranges are
/// byte ranges in the original immutable chain input and exclude string quotes.
/// This validates the wire object only; it is not certificate, identity,
/// validity, revocation or trust-store evidence.
public struct CertificateChainJSON {
  public let ed25519Certificates: Range<Int>
  public let mldsa65Certificates: Range<Int>
  public let ed25519Leaf: Range<Int>
  public let ed25519Root: Range<Int>
  public let mldsa65Leaf: Range<Int>
  public let mldsa65Root: Range<Int>

  public init?(_ bytes: UnsafeRawBufferPointer) {
    var cursor = CertificateChainCursor(bytes: bytes)
    guard cursor.literal("{"),
      cursor.literal("\"ed25519\""),
      cursor.literal(":"),
      let ed = cursor.array(),
      cursor.literal(","),
      cursor.literal("\"mldsa65\""),
      cursor.literal(":"),
      let ml = cursor.array(),
      cursor.literal("}"), cursor.atEnd,
      bytesEqual(bytes, ed.root, bytes, ml.root)
    else { return nil }
    ed25519Certificates = ed.contents
    mldsa65Certificates = ml.contents
    ed25519Leaf = ed.leaf
    ed25519Root = ed.root
    mldsa65Leaf = ml.leaf
    mldsa65Root = ml.root
  }
}

private func bytesEqual(
  _ a: UnsafeRawBufferPointer, _ ar: Range<Int>, _ b: UnsafeRawBufferPointer, _ br: Range<Int>
) -> Bool {
  guard ar.count == br.count else { return false }
  for i in 0..<ar.count where a[ar.lowerBound + i] != b[br.lowerBound + i] { return false }
  return true
}

private struct CertificateChainCursor {
  let bytes: UnsafeRawBufferPointer
  var pos = 0
  var atEnd: Bool { pos == bytes.count }

  mutating func literal(_ text: StaticString) -> Bool {
    guard bytes.count - pos >= text.utf8CodeUnitCount else { return false }
    for i in 0..<text.utf8CodeUnitCount where bytes[pos + i] != text.utf8Start[i] { return false }
    pos += text.utf8CodeUnitCount
    return true
  }

  private func base64Value(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 65...90: return byte - 65
    case 97...122: return byte - 71
    case 48...57: return byte + 4
    case 43: return 62
    case 47: return 63
    default: return nil
    }
  }

  private func canonicalBase64(_ range: Range<Int>) -> Bool {
    let count = range.count
    guard count > 0, count & 3 == 0 else { return false }
    var padding = 0
    for i in range {
      let byte = bytes[i]
      if byte == 61 {
        guard i >= range.upperBound - 2 else { return false }
        padding += 1
      } else {
        guard padding == 0, base64Value(byte) != nil else { return false }
      }
    }
    guard padding <= 2 else { return false }
    if padding == 2 {
      guard count >= 4, let v = base64Value(bytes[range.upperBound - 3]), v & 15 == 0 else {
        return false
      }
    } else if padding == 1 {
      guard count >= 4, let v = base64Value(bytes[range.upperBound - 2]), v & 3 == 0 else {
        return false
      }
    }
    return true
  }

  mutating func array() -> (contents: Range<Int>, leaf: Range<Int>, root: Range<Int>)? {
    guard pos < bytes.count, bytes[pos] == 91 else { return nil }
    let contentsStart = pos + 1
    pos += 1
    guard pos < bytes.count, bytes[pos] != 93 else { return nil }
    var leaf: Range<Int>?
    var root: Range<Int>?
    while pos < bytes.count {
      guard bytes[pos] == 34 else { return nil }
      let start = pos + 1
      pos += 1
      while pos < bytes.count && bytes[pos] != 34 {
        pos += 1
      }
      guard pos < bytes.count else { return nil }
      let item = start..<pos
      guard canonicalBase64(item) else { return nil }
      if leaf == nil { leaf = item }
      root = item
      pos += 1
      guard pos < bytes.count else { return nil }
      if bytes[pos] == 93 {
        guard let leaf, let root else { return nil }
        let contents = contentsStart..<pos
        pos += 1
        return (contents, leaf, root)
      }
      guard bytes[pos] == 44 else { return nil }
      pos += 1
    }
    return nil
  }
}

public enum CertificateChainAlgorithm {
  case ed25519
  case mldsa65
}

/// Iterator over one already validated certificate array. The proof type is
/// only vendored by `CertificateChainJSON`, so malformed array syntax cannot be
/// iterated through this interface.
public struct CertificateChainCertificateCursor {
  private let bytes: UnsafeRawBufferPointer
  private let end: Int
  private var pos: Int

  fileprivate init(bytes: UnsafeRawBufferPointer, contents: Range<Int>) {
    self.bytes = bytes
    pos = min(contents.lowerBound, bytes.count)
    end = min(contents.upperBound, bytes.count)
  }

  public mutating func next() -> Range<Int>? {
    guard pos < end else { return nil }
    if bytes[pos] == 44 { pos += 1 }
    guard pos < end, bytes[pos] == 34 else { return nil }
    let start = pos + 1
    pos += 1
    while pos < end && bytes[pos] != 34 { pos += 1 }
    guard pos < end else { return nil }
    let item = start..<pos
    pos += 1
    return item
  }
}

extension CertificateChainJSON {
  /// Iterate certificates in the same immutable bytes that produced this
  /// proof object. Passing different bytes yields no certificates rather than
  /// reading outside that input.
  public func certificates(
    in bytes: UnsafeRawBufferPointer, algorithm: CertificateChainAlgorithm
  ) -> CertificateChainCertificateCursor {
    switch algorithm {
    case .ed25519:
      return CertificateChainCertificateCursor(bytes: bytes, contents: ed25519Certificates)
    case .mldsa65:
      return CertificateChainCertificateCursor(bytes: bytes, contents: mldsa65Certificates)
    }
  }
}

private func canonicalBase64Padding(_ bytes: UnsafeRawBufferPointer, _ range: Range<Int>) -> Int? {
  let count = range.count
  guard count > 0, count & 3 == 0 else { return nil }
  var padding = 0
  for i in range {
    let byte = bytes[i]
    if byte == 61 {
      guard i >= range.upperBound - 2 else { return nil }
      padding += 1
    } else {
      guard padding == 0, base64Value(byte) != nil else { return nil }
    }
  }
  guard padding <= 2 else { return nil }
  if padding == 2 {
    guard count >= 4, let v = base64Value(bytes[range.upperBound - 3]), v & 15 == 0 else {
      return nil
    }
  } else if padding == 1 {
    guard count >= 4, let v = base64Value(bytes[range.upperBound - 2]), v & 3 == 0 else {
      return nil
    }
  }
  return padding
}

private func base64Value(_ byte: UInt8) -> UInt8? {
  switch byte {
  case 65...90: return byte - 65
  case 97...122: return byte - 71
  case 48...57: return byte + 4
  case 43: return 62
  case 47: return 63
  default: return nil
  }
}

/// Decode one canonical padded Base64 item without allocation. Input and
/// output must be disjoint. The result is the exact decoded byte count.
public func decodeCanonicalBase64(
  _ bytes: UnsafeRawBufferPointer, range: Range<Int>, into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard range.lowerBound >= 0, range.upperBound <= bytes.count,
    let padding = canonicalBase64Padding(bytes, range),
    let inputMemory = relocationExtent(bytes.baseAddress, bytes.count),
    let outputMemory = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count),
    inputMemory.upperBound <= outputMemory.lowerBound
      || outputMemory.upperBound <= inputMemory.lowerBound
  else { return nil }
  let decodedCount = range.count / 4 * 3 - padding
  guard output.count >= decodedCount else { return nil }
  var accumulator: UInt32 = 0
  var bits = 0
  var written = 0
  for i in range {
    guard let value = base64Value(bytes[i]) else { continue }
    accumulator = accumulator << 6 | UInt32(value)
    bits += 6
    if bits >= 8 {
      bits -= 8
      output[written] = UInt8(truncatingIfNeeded: accumulator >> bits)
      written += 1
    }
  }
  return written == decodedCount ? written : nil
}

private func memoryDisjoint(
  _ a: UnsafeMutableRawBufferPointer, _ b: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let am = relocationExtent(UnsafeRawPointer(a.baseAddress), a.count),
    let bm = relocationExtent(UnsafeRawPointer(b.baseAddress), b.count)
  else { return false }
  return am.upperBound <= bm.lowerBound || bm.upperBound <= am.lowerBound
}

private func memoryDisjoint(
  _ a: UnsafeRawBufferPointer, _ b: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let am = relocationExtent(a.baseAddress, a.count),
    let bm = relocationExtent(UnsafeRawPointer(b.baseAddress), b.count)
  else { return false }
  return am.upperBound <= bm.lowerBound || bm.upperBound <= am.lowerBound
}


/// One certificate signature verification obligation. `signedBytes` is the
/// complete DER-encoded TBSCertificate. `issuerCertificate` backs every range
/// in `issuerKey`; both inputs are immutable and valid only during the call.
public struct CertificateSignatureVerification {
  public let algorithm: ChainSignatureAlgorithm
  public let signedBytes: UnsafeRawBufferPointer
  public let signature: UnsafeRawBufferPointer
  public let issuerCertificate: UnsafeRawBufferPointer
  public let issuerKey: ChainPublicKey
}

private func validateOneCertificateChain(
  _ chain: CertificateChainJSON, bytes: UnsafeRawBufferPointer,
  algorithm: CertificateChainAlgorithm,
  leafSubject: UnsafeMutableRawBufferPointer,
  workA: UnsafeMutableRawBufferPointer, workB: UnsafeMutableRawBufferPointer,
  at: Int64?, limitLeafValidityTo182Days: Bool,
  admitCertificate: (CertificateChainAlgorithm, UnsafeRawBufferPointer, X509Certificate) -> Bool,
  verify: (CertificateSignatureVerification) -> Bool
) -> Int? {
  var cursor = chain.certificates(in: bytes, algorithm: algorithm)
  var previousIssuer: Range<Int>?
  var previousSignature: ChainSignatureAlgorithm?
  var previousSignedBytes: Range<Int>?
  var previousSignatureBytes: Range<Int>?
  var previousCertificateBytes = 0
  var previousBuffer = workA
  var currentBuffer = workB
  var leafCount = 0
  var index = 0
  var nonSelfIssuedCABelow = 0
  var lastIssuer: Range<Int>?
  var lastSubject: Range<Int>?
  var lastSignature: ChainSignatureAlgorithm?
  var lastKey: ChainPublicKey?
  var lastSignedBytes: Range<Int>?
  var lastSignatureBytes: Range<Int>?
  var lastCertificateBytes = 0
  var lastBuffer = workA
  while let encoded = cursor.next() {
    guard let decodedCount = decodeCanonicalBase64(bytes, range: encoded, into: currentBuffer)
    else { return nil }
    let decoded = UnsafeRawBufferPointer(rebasing: currentBuffer[0..<decodedCount])
    guard let certificate = X509Certificate(decoded),
      certificatePurposeAllows(
        decoded, certificate: certificate, leaf: index == 0,
        caCertificatesBelow: nonSelfIssuedCABelow),
      let signature = chainSignatureAlgorithm(decoded, encoded: certificate.signatureAlgorithm),
      let key = chainPublicKey(decoded, certificate: certificate),
      admitCertificate(algorithm, decoded, certificate)
    else { return nil }
    if let at {
      guard let validity = x509Validity(decoded, certificate: certificate),
        validity.notBefore <= at, at <= validity.notAfter,
        !(limitLeafValidityTo182Days && index == 0)
          || validity.notAfter - validity.notBefore <= 182 * 86400
      else { return nil }
    }
    if index == 0 {
      guard chainLeafKeyMatches(algorithm, key: key) else { return nil }
      guard certificate.subject.count <= leafSubject.count else { return nil }
      for i in 0..<certificate.subject.count {
        leafSubject[i] = decoded[certificate.subject.lowerBound + i]
      }
      leafCount = certificate.subject.count
    } else if let previousIssuer, let previousSignature,
      let previousSignedBytes, let previousSignatureBytes
    {
      guard chainProfileAllows(signature: previousSignature, issuerKey: key),
        previousIssuer.count == certificate.subject.count
      else { return nil }
      let previous = UnsafeRawBufferPointer(rebasing: previousBuffer[0..<previousCertificateBytes])
      for i in 0..<previousIssuer.count
      where previous[previousIssuer.lowerBound + i] != decoded[certificate.subject.lowerBound + i] {
        return nil
      }
      let obligation = CertificateSignatureVerification(
        algorithm: previousSignature,
        signedBytes: UnsafeRawBufferPointer(rebasing: previous[previousSignedBytes]),
        signature: UnsafeRawBufferPointer(rebasing: previous[previousSignatureBytes]),
        issuerCertificate: decoded,
        issuerKey: key)
      guard verify(obligation) else { return nil }
    }
    if index != 0, !derBytesEqual(decoded, certificate.issuer, certificate.subject) {
      nonSelfIssuedCABelow += 1
    }
    previousIssuer = certificate.issuer
    previousSignature = signature
    previousSignedBytes = certificate.tbs
    previousSignatureBytes = certificate.signature
    previousCertificateBytes = decodedCount
    lastIssuer = certificate.issuer
    lastSubject = certificate.subject
    lastSignature = signature
    lastKey = key
    lastSignedBytes = certificate.tbs
    lastSignatureBytes = certificate.signature
    lastCertificateBytes = decodedCount
    lastBuffer = currentBuffer
    swap(&previousBuffer, &currentBuffer)
    index += 1
  }
  guard index > 0, let lastIssuer, let lastSubject, let lastSignature, let lastKey,
    let lastSignedBytes, let lastSignatureBytes,
    lastIssuer.count == lastSubject.count,
    chainProfileAllows(signature: lastSignature, issuerKey: lastKey)
  else { return nil }
  let root = UnsafeRawBufferPointer(rebasing: lastBuffer[0..<lastCertificateBytes])
  for i in 0..<lastIssuer.count
  where root[lastIssuer.lowerBound + i] != root[lastSubject.lowerBound + i] {
    return nil
  }
  let obligation = CertificateSignatureVerification(
    algorithm: lastSignature,
    signedBytes: UnsafeRawBufferPointer(rebasing: root[lastSignedBytes]),
    signature: UnsafeRawBufferPointer(rebasing: root[lastSignatureBytes]),
    issuerCertificate: root,
    issuerKey: lastKey)
  guard verify(obligation) else { return nil }
  return leafCount
}

/// Validate the structural certificate ordering required before trust-chain
/// signatures can mean anything: each array is leaf-to-root, every certificate
/// is issued by the next certificate's subject, both final roots are
/// self-issued, and both leaf subjects are identical. It also applies the TIR
/// certificate algorithm/key compatibility profile. This is not signature,
/// validity, revocation or trust-store validation. All four
/// caller-pinned buffers must be pairwise disjoint and disjoint from `bytes`;
/// their contents are scratch and are unspecified after failure.
public func validateCertificateChainStructure(
  _ bytes: UnsafeRawBufferPointer,
  ed25519LeafSubject: UnsafeMutableRawBufferPointer,
  mldsa65LeafSubject: UnsafeMutableRawBufferPointer,
  workA: UnsafeMutableRawBufferPointer,
  workB: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let chain = CertificateChainJSON(bytes),
    memoryDisjoint(bytes, ed25519LeafSubject), memoryDisjoint(bytes, mldsa65LeafSubject),
    memoryDisjoint(bytes, workA), memoryDisjoint(bytes, workB),
    memoryDisjoint(ed25519LeafSubject, mldsa65LeafSubject),
    memoryDisjoint(ed25519LeafSubject, workA), memoryDisjoint(ed25519LeafSubject, workB),
    memoryDisjoint(mldsa65LeafSubject, workA), memoryDisjoint(mldsa65LeafSubject, workB),
    memoryDisjoint(workA, workB),
    let edCount = validateOneCertificateChain(
      chain, bytes: bytes, algorithm: .ed25519,
      leafSubject: ed25519LeafSubject, workA: workA, workB: workB, at: nil,
      limitLeafValidityTo182Days: false,
      admitCertificate: { _, _, _ in true }, verify: { _ in true }),
    let mlCount = validateOneCertificateChain(
      chain, bytes: bytes, algorithm: .mldsa65,
      leafSubject: mldsa65LeafSubject, workA: workA, workB: workB, at: nil,
      limitLeafValidityTo182Days: false,
      admitCertificate: { _, _, _ in true }, verify: { _ in true }),
    edCount == mlCount
  else { return false }
  for i in 0..<edCount where ed25519LeafSubject[i] != mldsa65LeafSubject[i] { return false }
  return true
}

/// Validate chain structure, algorithm profile and every certificate signature.
/// When `at` is supplied, every certificate must be valid at that Unix time.
/// `limitLeafValidityTo182Days` is true only for independent developer-signer
/// evidence: release, device and enrolled-platform certificates are not
/// developer certificates and do not acquire that extra validity ceiling.
/// `verify` must perform the exact cryptographic primitive named by each
/// obligation and must not mutate or retain the borrowed inputs. Returning
/// false rejects the chain. Leaf-subject and work buffers remain caller-pinned
/// scratch and are unspecified after failure.
public func validateCertificateChainSignatures(
  _ bytes: UnsafeRawBufferPointer,
  ed25519LeafSubject: UnsafeMutableRawBufferPointer,
  mldsa65LeafSubject: UnsafeMutableRawBufferPointer,
  workA: UnsafeMutableRawBufferPointer,
  workB: UnsafeMutableRawBufferPointer,
  at: Int64? = nil, limitLeafValidityTo182Days: Bool,
  admitCertificate: (CertificateChainAlgorithm, UnsafeRawBufferPointer, X509Certificate) -> Bool = { _, _, _ in true },
  verify: (CertificateSignatureVerification) -> Bool
) -> Bool {
  guard let chain = CertificateChainJSON(bytes),
    memoryDisjoint(bytes, ed25519LeafSubject), memoryDisjoint(bytes, mldsa65LeafSubject),
    memoryDisjoint(bytes, workA), memoryDisjoint(bytes, workB),
    memoryDisjoint(ed25519LeafSubject, mldsa65LeafSubject),
    memoryDisjoint(ed25519LeafSubject, workA), memoryDisjoint(ed25519LeafSubject, workB),
    memoryDisjoint(mldsa65LeafSubject, workA), memoryDisjoint(mldsa65LeafSubject, workB),
    memoryDisjoint(workA, workB),
    let edCount = validateOneCertificateChain(
      chain, bytes: bytes, algorithm: .ed25519,
      leafSubject: ed25519LeafSubject, workA: workA, workB: workB, at: at,
      limitLeafValidityTo182Days: limitLeafValidityTo182Days,
      admitCertificate: admitCertificate, verify: verify),
    let mlCount = validateOneCertificateChain(
      chain, bytes: bytes, algorithm: .mldsa65,
      leafSubject: mldsa65LeafSubject, workA: workA, workB: workB, at: at,
      limitLeafValidityTo182Days: limitLeafValidityTo182Days,
      admitCertificate: admitCertificate, verify: verify),
    edCount == mlCount
  else { return false }
  for i in 0..<edCount where ed25519LeafSubject[i] != mldsa65LeafSubject[i] { return false }
  return true
}
