import KCore
import TarwinSecurity

/// Trust-store class of a validated boot-signing certificate chain. The class
/// is independent installation evidence; artifact bytes never choose it.
public enum BootSignerClass {
  case tesseraRelease
  case device
  case developer
  case userPlatform
}

/// Map boot trust-store evidence onto the security package's signer-role
/// namespace for certificate revocation and developer-validity policy.
public func bootSigningRole(_ signerClass: BootSignerClass) -> SigningRole {
  switch signerClass {
  case .tesseraRelease: return .release
  case .device: return .device
  case .developer: return .developer
  case .userPlatform: return .enrolledPlatform
  }
}

/// Caller-owned fixed storage for detached hybrid boot-artifact signature
/// authentication. No buffer is retained; every buffer must be disjoint from
/// every other buffer and from the immutable message and envelope inputs.
/// Certificate output sizes are exact wire facts and can be computed with
/// `bootSignatureAuthenticationBufferSizes`.
public struct BootSignatureAuthenticationWorkspace {
  public var ed25519LeafCertificate: UnsafeMutableRawBufferPointer
  public var mldsa65LeafCertificate: UnsafeMutableRawBufferPointer
  public var rootCertificate: UnsafeMutableRawBufferPointer
  public var ed25519LeafSubject: UnsafeMutableRawBufferPointer
  public var mldsa65LeafSubject: UnsafeMutableRawBufferPointer
  public var chainWorkA: UnsafeMutableRawBufferPointer
  public var chainWorkB: UnsafeMutableRawBufferPointer
  public var mldsaWork: UnsafeMutableBufferPointer<Int32>

  public init(
    ed25519LeafCertificate: UnsafeMutableRawBufferPointer,
    mldsa65LeafCertificate: UnsafeMutableRawBufferPointer,
    rootCertificate: UnsafeMutableRawBufferPointer,
    ed25519LeafSubject: UnsafeMutableRawBufferPointer,
    mldsa65LeafSubject: UnsafeMutableRawBufferPointer,
    chainWorkA: UnsafeMutableRawBufferPointer,
    chainWorkB: UnsafeMutableRawBufferPointer,
    mldsaWork: UnsafeMutableBufferPointer<Int32>
  ) {
    self.ed25519LeafCertificate = ed25519LeafCertificate
    self.mldsa65LeafCertificate = mldsa65LeafCertificate
    self.rootCertificate = rootCertificate
    self.ed25519LeafSubject = ed25519LeafSubject
    self.mldsa65LeafSubject = mldsa65LeafSubject
    self.chainWorkA = chainWorkA
    self.chainWorkB = chainWorkB
    self.mldsaWork = mldsaWork
  }
}

/// Exact fixed-storage byte sizes needed by one TSG1 envelope. Leaf subject
/// buffers use their leaf certificate's decoded size because a subject cannot
/// exceed the certificate containing it; chain work uses the largest decoded
/// certificate in either algorithm's chain.
public struct BootSignatureAuthenticationBufferSizes {
  public let ed25519LeafCertificateBytes: Int
  public let mldsa65LeafCertificateBytes: Int
  public let rootCertificateBytes: Int
  public let ed25519LeafSubjectBytes: Int
  public let mldsa65LeafSubjectBytes: Int
  public let chainWorkBytes: Int
}

private func bootDecodedBase64Count(_ bytes: UnsafeRawBufferPointer, range: Range<Int>) -> Int? {
  guard let padding = canonicalBase64Padding(bytes, range) else { return nil }
  return range.count / 4 * 3 - padding
}

private func bootMaximumDecodedCertificate(
  _ bytes: UnsafeRawBufferPointer, chain: CertificateChainJSON,
  algorithm: CertificateChainAlgorithm
) -> Int? {
  var cursor = chain.certificates(in: bytes, algorithm: algorithm)
  var maximum = 0
  var seen = false
  while let encoded = cursor.next() {
    guard let count = bootDecodedBase64Count(bytes, range: encoded) else { return nil }
    maximum = max(maximum, count)
    seen = true
  }
  return seen ? maximum : nil
}

/// Compute exact output sizes for a structurally valid detached TSG1
/// envelope. This reads bytes only; it neither trusts nor verifies them.
public func bootSignatureAuthenticationBufferSizes(
  envelope: UnsafeRawBufferPointer
) -> BootSignatureAuthenticationBufferSizes? {
  guard let layout = HybridEnvelope(envelope, descriptor: 0..<envelope.count),
    layout.chain.lowerBound >= 0, layout.chain.upperBound <= envelope.count
  else { return nil }
  let chainBytes = UnsafeRawBufferPointer(rebasing: envelope[layout.chain])
  guard let chain = CertificateChainJSON(chainBytes),
    let edLeafBytes = bootDecodedBase64Count(chainBytes, range: chain.ed25519Leaf),
    let mlLeafBytes = bootDecodedBase64Count(chainBytes, range: chain.mldsa65Leaf),
    let rootBytes = bootDecodedBase64Count(chainBytes, range: chain.ed25519Root),
    let edMaximum = bootMaximumDecodedCertificate(chainBytes, chain: chain, algorithm: .ed25519),
    let mlMaximum = bootMaximumDecodedCertificate(chainBytes, chain: chain, algorithm: .mldsa65)
  else { return nil }
  return BootSignatureAuthenticationBufferSizes(
    ed25519LeafCertificateBytes: edLeafBytes,
    mldsa65LeafCertificateBytes: mlLeafBytes,
    rootCertificateBytes: rootBytes,
    ed25519LeafSubjectBytes: edLeafBytes,
    mldsa65LeafSubjectBytes: mlLeafBytes,
    chainWorkBytes: max(edMaximum, mlMaximum))
}

private func bootMutableScratchDisjoint(
  _ left: UnsafeMutableRawBufferPointer, _ right: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let leftRange = relocationExtent(UnsafeRawPointer(left.baseAddress), left.count),
    let rightRange = relocationExtent(UnsafeRawPointer(right.baseAddress), right.count)
  else { return false }
  return !leftRange.overlaps(rightRange)
}

func bootInputScratchDisjoint(
  _ input: UnsafeRawBufferPointer, _ output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let inputRange = relocationExtent(input.baseAddress, input.count),
    let outputRange = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count)
  else { return false }
  return !inputRange.overlaps(outputRange)
}

/// The eight output and work buffers of a workspace, held inline: the boot
/// half never allocates, so this is not an array.
private func bootSignatureScratchBuffers(
  _ workspace: BootSignatureAuthenticationWorkspace
) -> InlineArray<8, UnsafeMutableRawBufferPointer> {
  [
    workspace.ed25519LeafCertificate, workspace.mldsa65LeafCertificate,
    workspace.rootCertificate, workspace.ed25519LeafSubject,
    workspace.mldsa65LeafSubject, workspace.chainWorkA, workspace.chainWorkB,
    UnsafeMutableRawBufferPointer(workspace.mldsaWork),
  ]
}

private func bootSignatureScratchDisjoint(_ workspace: BootSignatureAuthenticationWorkspace) -> Bool {
  // Every output and work buffer must be pairwise disjoint: certificate
  // decodes, subject copies, chain-validation work and ML-DSA work overlap in
  // time, so any aliasing pair could rewrite evidence already validated.
  let buffers = bootSignatureScratchBuffers(workspace)
  for left in 0..<buffers.count {
    for right in (left + 1)..<buffers.count {
      if !bootMutableScratchDisjoint(buffers[left], buffers[right]) { return false }
    }
  }
  return true
}

private func bootSignatureInputsDisjoint(
  message: UnsafeRawBufferPointer, envelope: UnsafeRawBufferPointer,
  workspace: BootSignatureAuthenticationWorkspace
) -> Bool {
  let outputs = bootSignatureScratchBuffers(workspace)
  for index in outputs.indices {
    guard bootInputScratchDisjoint(message, outputs[index]),
      bootInputScratchDisjoint(envelope, outputs[index])
    else { return false }
  }
  return true
}

private func bootTranscriptScratchDisjoint(
  _ transcript: UnsafeMutableRawBufferPointer,
  envelope: UnsafeRawBufferPointer,
  workspace: BootSignatureAuthenticationWorkspace
) -> Bool {
  guard bootInputScratchDisjoint(envelope, transcript) else { return false }
  let outputs = bootSignatureScratchBuffers(workspace)
  for index in outputs.indices where !bootMutableScratchDisjoint(transcript, outputs[index]) {
    return false
  }
  return true
}

private func bootDecodedCertificate(
  chainBytes: UnsafeRawBufferPointer, encoded range: Range<Int>,
  into output: UnsafeMutableRawBufferPointer
) -> (bytes: UnsafeRawBufferPointer, certificate: X509Certificate, key: ChainPublicKey)? {
  guard let count = decodeCanonicalBase64(chainBytes, range: range, into: output)
  else { return nil }
  let decoded = UnsafeRawBufferPointer(rebasing: output[0..<count])
  guard let certificate = X509Certificate(decoded),
    let key = chainPublicKey(decoded, certificate: certificate)
  else { return nil }
  return (decoded, certificate, key)
}

/// Authenticate one detached TSG1 hybrid signature against the platform key
/// chain. The composition validates canonical chain structure, both certificate
/// chains' purposes and signatures, time validity at the independently trusted
/// instant `at`, certificate serial revocation, trust-store anchoring of the
/// exact decoded common root, and both Ed25519 and ML-DSA-65 signatures over
/// the caller-established artifact transcript.
///
/// `message` is artifact-domain evidence constructed by the caller (for a boot
/// set, the domain-separated archive digest transcript); this function never
/// guesses that domain. `trustStore` receives only the exact DER bytes of the
/// common self-signed root and returns its independently enrolled signer class.
/// A root unknown to the installation is not a signer. The result is nil for
/// malformed input, overlap, expiration, revocation, an untrusted chain, or
/// either cryptographic signature failure. There is no single-algorithm or
/// unsigned fallback.
public func authenticateBootDetachedSignature(
  message: UnsafeRawBufferPointer,
  envelope: UnsafeRawBufferPointer,
  revocations: RevocationWireList,
  at: Int64,
  workspace: BootSignatureAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> BootSignerClass?
) -> BootSignerClass? {
  guard !message.isEmpty, message.baseAddress != nil,
    bootSignatureScratchDisjoint(workspace),
    bootSignatureInputsDisjoint(message: message, envelope: envelope, workspace: workspace),
    workspace.mldsaWork.count >= 2048,
    let layout = HybridEnvelope(envelope, descriptor: 0..<envelope.count),
    layout.chain.lowerBound >= 0, layout.chain.upperBound <= envelope.count
  else { return nil }
  let chainBytes = UnsafeRawBufferPointer(rebasing: envelope[layout.chain])
  guard let chain = CertificateChainJSON(chainBytes),
    let root = bootDecodedCertificate(
      chainBytes: chainBytes, encoded: chain.ed25519Root,
      into: workspace.rootCertificate),
    let signerClass = trustStore(root.bytes)
  else { return nil }

  guard validateCertificateChainSignaturesWithRevocations(
    chainBytes,
    ed25519LeafSubject: workspace.ed25519LeafSubject,
    mldsa65LeafSubject: workspace.mldsa65LeafSubject,
    workA: workspace.chainWorkA,
    workB: workspace.chainWorkB,
    signerRole: bootSigningRole(signerClass),
    revocations: revocations,
    at: at,
    verify: { obligation in
      verifyCertificateSignature(obligation, mldsaWork: workspace.mldsaWork)
    })
  else { return nil }

  guard
    let edLeaf = bootDecodedCertificate(
      chainBytes: chainBytes, encoded: chain.ed25519Leaf,
      into: workspace.ed25519LeafCertificate),
    case .ed25519(let edKeyRange) = edLeaf.key,
    let mlLeaf = bootDecodedCertificate(
      chainBytes: chainBytes, encoded: chain.mldsa65Leaf,
      into: workspace.mldsa65LeafCertificate),
    case .mldsa65(let mlKeyRange) = mlLeaf.key,
    edKeyRange.lowerBound >= 0, edKeyRange.upperBound <= edLeaf.bytes.count,
    mlKeyRange.lowerBound >= 0, mlKeyRange.upperBound <= mlLeaf.bytes.count
  else { return nil }

  let edKey = UnsafeRawBufferPointer(rebasing: edLeaf.bytes[edKeyRange])
  let mlKey = UnsafeRawBufferPointer(rebasing: mlLeaf.bytes[mlKeyRange])
  guard hybridSignatureVerification(
    message: message, envelope: envelope,
    ed25519Key: edKey, mldsa65Key: mlKey,
    work: workspace.mldsaWork) == .valid
  else { return nil }
  return signerClass
}

/// Byte count of the canonical boot-set signing transcript: the domain string,
/// its NUL terminator and the 32-byte BLAKE3 archive digest.
public let bootSetSigningTranscriptBytes = 18 + 1 + 32

/// Compose the complete production §6.2/§25.5 boot-set archive signature
/// operation in caller-owned storage: stream the BLAKE3-256 of the entire
/// immutable archive, construct the domain-separated transcript
/// `"Tarwin boot set v1" || NUL || digest` in `transcriptScratch` and validate
/// the detached TSG1 hybrid signature against the enrolled platform key chain.
///
/// This is the concrete implementation of the `archiveSignature` boundary of
/// `authenticateBootSet`/`authenticateBootSetWithBlake3`: invoke it inside
/// that closure. The archive is never copied and no archive byte is
/// interpreted before this returns non-nil. The detached envelope transport is
/// decision BO-048: the TIRA container defines no signature member, so the
/// boot set's signature travels beside the archive as one TSG1 envelope over
/// the transcript above, the same hybrid envelope format image signatures
/// use. `transcriptScratch` must hold at least
/// `bootSetSigningTranscriptBytes` and be disjoint from every workspace
/// buffer; the digest scratch is reused and does not retain state.
///
/// Returns the enrolled signer class of the chain that validly signed this
/// exact archive, or nil for any failure. Callers booting only certified or
/// device-release chains decide policy from the returned class; the
/// cryptographic fact established here is class-independent.
private func verifyBootSetArchiveSignatureWithDigest<S: ByteSource>(
  archive: S,
  envelope: UnsafeRawBufferPointer,
  revocations: RevocationWireList,
  at: Int64,
  transcriptScratch: UnsafeMutableRawBufferPointer,
  digestScratch: inout BootBlake3Scratch,
  workspace: BootSignatureAuthenticationWorkspace,
  digest: (S, inout BootBlake3Scratch) -> InlineArray<32, UInt8>?,
  trustStore: (UnsafeRawBufferPointer) -> BootSignerClass?
) -> BootSignerClass? {
  let domain: StaticString = "Tarwin boot set v1"
  guard transcriptScratch.count >= bootSetSigningTranscriptBytes,
    transcriptScratch.baseAddress != nil
  else { return nil }
  let transcript = UnsafeMutableRawBufferPointer(
    start: transcriptScratch.baseAddress, count: bootSetSigningTranscriptBytes)
  guard bootTranscriptScratchDisjoint(transcript, envelope: envelope, workspace: workspace),
    let archiveDigest = digest(archive, &digestScratch)
  else { return nil }
  var position = 0
  while position < domain.utf8CodeUnitCount {
    transcript[position] = domain.utf8Start[position]
    position += 1
  }
  transcript[position] = 0
  position += 1
  for index in 0..<32 {
    transcript[position + index] = archiveDigest[index]
  }
  let message = UnsafeRawBufferPointer(transcript)
  defer {
    for index in 0..<bootSetSigningTranscriptBytes { transcript[index] = 0 }
  }
  return authenticateBootDetachedSignature(
    message: message, envelope: envelope, revocations: revocations, at: at,
    workspace: workspace, trustStore: trustStore)
}

/// Verify a detached boot-set archive signature using the exact byte-source
/// digest transport. This is the general form of the production composition
/// documented above: it streams the complete immutable archive into the
/// domain-separated transcript, authenticates the TSG1 hybrid proof and
/// returns the enrolled signer class only when every proof holds. Any digest,
/// scratch-validity, chain, revocation or signature failure returns nil.
public func verifyBootSetArchiveSignature<S: ByteSource>(
  archive: S,
  envelope: UnsafeRawBufferPointer,
  revocations: RevocationWireList,
  at: Int64,
  transcriptScratch: UnsafeMutableRawBufferPointer,
  digestScratch: inout BootBlake3Scratch,
  workspace: BootSignatureAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> BootSignerClass?
) -> BootSignerClass? {
  verifyBootSetArchiveSignatureWithDigest(
    archive: archive, envelope: envelope, revocations: revocations, at: at,
    transcriptScratch: transcriptScratch, digestScratch: &digestScratch,
    workspace: workspace,
    digest: { source, scratch in
      bootBlake3(source, offset: 0, length: source.byteCount(), scratch: &scratch)
    },
    trustStore: trustStore)
}

/// Bulk-transport form of `verifyBootSetArchiveSignature` for archive sources
/// that prove exact bounded copies. The complete-archive BLAKE3 tree, signing
/// transcript, detached-envelope validation, workspace-disjointness rule and
/// nil failure result are unchanged; only member-independent archive transport
/// uses bounded bulk reads. A short, out-of-range or failed copy makes the
/// archive digest unavailable and therefore fails signature verification
/// closed rather than substituting partial bytes.
public func verifyBootSetArchiveSignature<S: BootBulkByteSource>(
  archive: S,
  envelope: UnsafeRawBufferPointer,
  revocations: RevocationWireList,
  at: Int64,
  transcriptScratch: UnsafeMutableRawBufferPointer,
  digestScratch: inout BootBlake3Scratch,
  workspace: BootSignatureAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> BootSignerClass?
) -> BootSignerClass? {
  verifyBootSetArchiveSignatureWithDigest(
    archive: archive, envelope: envelope, revocations: revocations, at: at,
    transcriptScratch: transcriptScratch, digestScratch: &digestScratch,
    workspace: workspace,
    digest: { source, scratch in
      bootBlake3Bulk(source, offset: 0, length: source.byteCount(), scratch: &scratch)
    },
    trustStore: trustStore)
}
