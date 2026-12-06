import TarwinImage
import TarwinLoader

// §7.1 note 2: the hybrid Ed25519 and ML-DSA-65 signature over the build
// identifier, the train, the CPU target and the entitlements, with the
// signer's certificate chain.
//
// Signing is two steps so that no private key is ever in this process:
// `prepareImageSignature` adds the note with the chain and both signature
// values zero, fixes the build identifier, and returns the exact message to
// sign; the caller has the key holder sign it and passes the two values to
// `completeImageSignature`. The build identifier does not cover the
// signature values, so completing does not change it.

public let ed25519SignatureBytes = 64
public let mldsa65SignatureBytes = 3309

/// An image carrying note 2 with empty signature values.
public struct PreparedImageSignature: Sendable {
  public let bytes: [UInt8]
  /// What both algorithms sign.
  public let message: [UInt8]
  /// Where the Ed25519 value, then the ML-DSA-65 value, go in `bytes`.
  public let signatures: Range<Int>
  /// The public key of the chain's Ed25519 leaf certificate, then of its
  /// ML-DSA-65 leaf certificate, exactly as a verifier parses them. What
  /// signs `message` must be the matching private keys: a value made by
  /// anything else can never be admitted by a consumer, so
  /// `completeImageSignature` refuses it rather than writing a dead artifact.
  public let ed25519LeafKey: [UInt8]
  public let mldsa65LeafKey: [UInt8]
  /// Where note 2's whole TSG1 envelope sits in `bytes`; its tail is
  /// `signatures`.
  public let envelope: Range<Int>
}

public enum ImageSignatureError: Error, Equatable, Sendable {
  /// Not an unsigned image of `linkKernelImage` for the architecture.
  case notAnUnsignedImage
  case emptyChain
  /// The chain is not the canonical two-certificate-chain JSON object note 2
  /// carries, or one of its leaf certificates is not a strict X.509
  /// certificate whose public key matches the chain's algorithm. A chain
  /// without them can never verify, wherever it is enrolled.
  case malformedChain
  /// The image with its note did not pass the loader's inspection.
  case rejectedByLoader
  case wrongSignatureLength
  /// A signature value does not verify over the prepared message against the
  /// chain leaf's public key. No consumer could ever admit the result.
  case unverifiableSignature
}

private func word<T: FixedWidthInteger>(_ bytes: [UInt8], _ at: Int, _ type: T.Type) -> T? {
  guard at >= 0, at <= bytes.count, bytes.count - at >= MemoryLayout<T>.size else { return nil }
  var value: T = 0
  for index in 0..<MemoryLayout<T>.size { value |= T(bytes[at + index]) << (index * 8) }
  return value
}

/// The public keys of a chain's two leaf certificates, decoded exactly as a
/// verifier parses them. A leaf that is not a strict certificate of its
/// algorithm has no key with which a hybrid proof can ever verify.
func certificateChainLeafKeys(_ chain: [UInt8]) -> (ed25519: [UInt8], mldsa65: [UInt8])? {
  chain.withUnsafeBytes { chainBytes in
    guard let parsed = CertificateChainJSON(chainBytes) else { return nil }
    func leafKey(_ range: Range<Int>, algorithm: CertificateChainAlgorithm) -> [UInt8]? {
      guard range.lowerBound >= 0, range.upperBound <= chainBytes.count else { return nil }
      let decodedCount = range.count / 4 * 3 + 3
      var decoded = [UInt8](repeating: 0, count: decodedCount)
      let count = decoded.withUnsafeMutableBytes { output in
        decodeCanonicalBase64(chainBytes, range: range, into: output)
      }
      guard let count, count <= decodedCount else { return nil }
      decoded = Array(decoded.prefix(count))
      return decoded.withUnsafeBytes { der in
        guard let certificate = X509Certificate(der),
          let key = chainPublicKey(der, certificate: certificate)
        else { return nil }
        // `chainPublicKey` admits a leaf key only in the exact byte length of
        // its algorithm and proves the range is inside the certificate.
        switch (algorithm, key) {
        case (.ed25519, .ed25519(let keyRange)), (.mldsa65, .mldsa65(let keyRange)):
          guard keyRange.lowerBound >= 0, keyRange.upperBound <= der.count else { return nil }
          return Array(der[keyRange])
        default: return nil
        }
      }
    }
    guard let ed = leafKey(parsed.ed25519Leaf, algorithm: .ed25519),
      let ml = leafKey(parsed.mldsa65Leaf, algorithm: .mldsa65)
    else { return nil }
    return (ed, ml)
  }
}

/// Whether the artifact's authenticated note inventory is the unfinalized or
/// finalized shape. Note 6 itself is the descriptor: callers never select a
/// mode that could disagree with bytes the signature is about to cover.
func nativeImageFinalizationState(
  _ raw: UnsafeRawBufferPointer, machine: UInt16, requiresEntry: Bool,
  unsigned: Bool = false
) -> Bool? {
  func accepted(finalized: Bool) -> Bool {
    if unsigned {
      return unsignedInspectionScratchCount(
        raw, machine: machine, addressLimit: .max, finalized: finalized,
        requiresEntry: requiresEntry) != nil
    }
    return TarwinLoader.inspectELF(
      raw, target: machine, addressLimit: .max, finalized: finalized,
      requiresEntry: requiresEntry, requiresLoaderRecords: true) != nil
  }
  if accepted(finalized: false) { return false }
  if accepted(finalized: true) { return true }
  return nil
}

/// Add note 2 to an unsigned image and fix its build identifier. `chain` is
/// the signer's certificate chain exactly as verifiers will read it. The
/// input must already pass the complete independent image proof for `role`;
/// signing never turns malformed or role-mismatched bytes into an artifact.
public func prepareImageSignature(
  _ image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole = .kernel,
  chain: [UInt8]
) throws(ImageSignatureError) -> PreparedImageSignature {
  guard !chain.isEmpty, let chainCount = UInt32(exactly: chain.count) else {
    throw .emptyChain
  }
  // Certificates inside the chain remain opaque to the producer, but the
  // envelope wire form is not: it is exactly the canonical chain object the
  // verifier parses. Reject malformed JSON before writing an artifact whose
  // signatures could never be authenticated. The leaf certificates are not
  // opaque in the same way: the hybrid proof is made with their public keys
  // and nothing else, so a leaf that is not a strict certificate of its
  // chain's algorithm makes every artifact carrying the chain dead on
  // arrival. Extract both keys now, exactly as the consumer's chain parsing
  // reads them.
  guard let keys = certificateChainLeafKeys(chain) else { throw .malformedChain }
  // Signing is an artifact-production boundary, not a way around consumer
  // validation. Run the same independent proof before adding note 2 so a
  // driver cannot be emitted as a signed kernel, a kernel cannot carry
  // kernel-foreign TLS/unwind/native-binding machinery, and kernel placement
  // geometry is limited exactly as tarboot will limit it.
  do {
    _ = try verifyImageArtifact(image, architecture: architecture, role: role)
  } catch {
    throw .notAnUnsignedImage
  }
  let machine = architecture.machine
  let finalized = image.withUnsafeBytes { raw in
    nativeImageFinalizationState(raw, machine: machine, requiresEntry: role.hasEntry, unsigned: true)
  }
  guard let finalized else { throw .notAnUnsignedImage }
  // The linker's notes are one file-only stream named by one PT_NOTE and one
  // SHT_NOTE. The stream is rewritten at the end of the file with note 2
  // appended; nothing that is loaded moves.
  guard let programsAt = word(image, 32, UInt64.self).flatMap(Int.init(exactly:)),
    let sectionsAt = word(image, 40, UInt64.self).flatMap(Int.init(exactly:)),
    let programCount = word(image, 56, UInt16.self), let sectionCount = word(image, 60, UInt16.self)
  else { throw .notAnUnsignedImage }
  var program: Int?
  for index in 0..<Int(programCount) {
    let at = programsAt + index * 56
    guard let type = word(image, at, UInt32.self) else { throw .notAnUnsignedImage }
    if type == 4 {
      guard program == nil else { throw .notAnUnsignedImage }
      program = at
    }
  }
  var section: Int?
  for index in 0..<Int(sectionCount) {
    let at = sectionsAt + index * 64
    guard let type = word(image, at + 4, UInt32.self) else { throw .notAnUnsignedImage }
    if type == 7 {
      guard section == nil else { throw .notAnUnsignedImage }
      section = at
    }
  }
  guard let program, let section,
    let start = word(image, program + 8, UInt64.self).flatMap(Int.init(exactly:)),
    let size = word(image, program + 32, UInt64.self).flatMap(Int.init(exactly:)),
    word(image, program + 16, UInt64.self) == 0, word(image, section + 8, UInt64.self) == 0,
    word(image, section + 24, UInt64.self) == UInt64(start),
    word(image, section + 32, UInt64.self) == UInt64(size),
    start <= image.count, size <= image.count - start
  else { throw .notAnUnsignedImage }

  var envelope: [UInt8] = Array("TSG1".utf8) + le32(chainCount) + chain
  envelope += [UInt8](repeating: 0, count: ed25519SignatureBytes + mldsa65SignatureBytes)
  var stream = Array(image[start..<(start + size)])
  stream += le32(8) + le32(UInt32(envelope.count)) + le32(2) + Array("Tessera\0".utf8) + envelope
  while stream.count % 4 != 0 { stream.append(0) }
  var out = image
  while out.count % 4 != 0 { out.append(0) }
  let streamAt = out.count
  for at in [program + 8, section + 24] {
    out.replaceSubrange(at..<(at + 8), with: le64(UInt64(streamAt)))
  }
  for at in [program + 32, program + 40, section + 32] {
    out.replaceSubrange(at..<(at + 8), with: le64(UInt64(stream.count)))
  }
  out += stream

  var identifier: [UInt8] = []
  var identifierAt: Range<Int>?
  out.withUnsafeBytes { raw in
    let scratch = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: 64)
    defer { scratch.deallocate() }
    scratch.initialize(repeating: zeroChainingValue)
    guard
      let inspected = TarwinLoader.inspectELF(
        raw, target: machine, addressLimit: .max, finalized: finalized,
        requiresEntry: role.hasEntry, requiresLoaderRecords: true),
      let at = inspected.notes.buildID,
      let id = nativeSigningID(raw, image: inspected, scratch: scratch)
    else { return }
    identifierAt = at
    for value in [id.w0, id.w1, id.w2, id.w3, id.w4, id.w5, id.w6, id.w7] {
      identifier += le32(value)
    }
  }
  guard let identifierAt, identifier.count == 32, identifierAt.count == 32 else {
    throw .rejectedByLoader
  }
  out.replaceSubrange(identifierAt, with: identifier)

  let signing: (message: [UInt8], signatures: Range<Int>, envelope: Range<Int>)? =
    out.withUnsafeBytes { raw in
      guard
        let inspected = TarwinLoader.inspectELF(
          raw, target: machine, addressLimit: .max, finalized: finalized,
          requiresEntry: role.hasEntry, requiresLoaderRecords: true),
        let note = inspected.notes.signature,
        let parsed = HybridEnvelope(raw, descriptor: note),
        parsed.ed25519.count == ed25519SignatureBytes, parsed.mldsa65.count == mldsa65SignatureBytes,
        parsed.ed25519.upperBound == parsed.mldsa65.lowerBound,
        let messageLength = nativeSigningMessageByteCount(raw, notes: inspected.notes)
      else { return nil }
      var message = [UInt8](repeating: 0, count: messageLength)
      guard let messageCount = message.withUnsafeMutableBytes({
        nativeSigningMessage(raw, notes: inspected.notes, into: $0)
      }) else { return nil }
      return (
        Array(message[..<messageCount]), parsed.ed25519.lowerBound..<parsed.mldsa65.upperBound,
        note)
    }
  guard let signing else { throw .rejectedByLoader }
  return PreparedImageSignature(
    bytes: out, message: signing.message, signatures: signing.signatures,
    ed25519LeafKey: keys.ed25519, mldsa65LeafKey: keys.mldsa65, envelope: signing.envelope)
}

/// Validate the hybrid proof of an already inspected signing candidate. The
/// caller's candidate inspection has already validated the structure and
/// canonical signing identifier; repeating that whole-image proof here would
/// make every release verification pay for the same image twice.
func imageSignatureProofIsValid(
  _ raw: UnsafeRawBufferPointer, inspected: InspectedImage
) -> Bool {
  guard
    let note = inspected.notes.signature,
    let envelope = HybridEnvelope(raw, descriptor: note),
    envelope.chain.lowerBound >= 0, envelope.chain.upperBound <= raw.count,
    let keys = certificateChainLeafKeys(Array(raw[envelope.chain])),
    let messageLength = nativeSigningMessageByteCount(raw, notes: inspected.notes)
  else { return false }
  var message = [UInt8](repeating: 0, count: messageLength)
  guard let messageCount = message.withUnsafeMutableBytes({
    nativeSigningMessage(raw, notes: inspected.notes, into: $0)
  }) else { return false }
  return message.withUnsafeBytes { messageBytes in
    keys.ed25519.withUnsafeBytes { edKey in
      keys.mldsa65.withUnsafeBytes { mlKey in
        var work = [Int32](repeating: 0, count: 2048)
        return work.withUnsafeMutableBufferPointer { workBuffer in
          verifyHybridSignature(
            message: .init(rebasing: messageBytes[..<messageCount]),
            envelope: .init(rebasing: raw[note]),
            ed25519Key: edKey, mldsa65Key: mlKey, work: workBuffer)
        }
      }
    }
  }
}

/// Whether a signed image's own hybrid proof verifies over the exact bytes it
/// carries. This is cryptographic integrity evidence only: it validates the
/// image structure, recomputed signing identifier, transcript and both
/// signature values against the public keys of the chain leaves in note 2.
/// It does not enroll or trust that chain, check certificate time or
/// revocation, admit a train or CPU target, or authorize execution; those
/// remain the consumer's platform-policy decisions.
public func imageSignatureProofIsValid(
  _ image: [UInt8], architecture: KernelImageArchitecture, role: ImageRole = .kernel
) -> Bool {
  image.withUnsafeBytes { raw in
    let machine = architecture.machine
    guard let finalized = nativeImageFinalizationState(
      raw, machine: machine, requiresEntry: role.hasEntry),
      let scratchCount = signingInspectionScratchCount(
        raw, machine: machine, addressLimit: .max, finalized: finalized,
        requiresEntry: role.hasEntry)
    else { return false }
    var scratch = [BlakeCv](repeating: zeroChainingValue, count: scratchCount)
    return scratch.withUnsafeMutableBufferPointer { scratchBuffer in
      guard
        let inspected = inspectSigningCandidate(
          raw, machine: machine, addressLimit: .max, finalized: finalized,
          requiresEntry: role.hasEntry, scratch: scratchBuffer)
      else { return false }
      return imageSignatureProofIsValid(raw, inspected: inspected)
    }
  }
}

/// Put the two signature values over `prepared.message` in place. A value
/// that does not verify against the chain leaf's own public key is refused:
/// the artifact it would write is one no consumer can ever authenticate, and
/// the signer is the last point the mistake can be caught before the image
/// ships. Verification is the consumer's own hybrid proof over the exact
/// message and envelope, not a re-derivation. The values are the only bytes
/// the build identifier does not cover, so completing cannot invalidate the
/// inspection `prepareImageSignature` proved.
public func completeImageSignature(
  _ prepared: PreparedImageSignature, ed25519: [UInt8], mldsa65: [UInt8]
) throws(ImageSignatureError) -> [UInt8] {
  guard ed25519.count == ed25519SignatureBytes, mldsa65.count == mldsa65SignatureBytes else {
    throw .wrongSignatureLength
  }
  // Verify the exact wire envelope the finished image carries: the chain
  // and framing as written, with the two values in place of their zeros.
  guard prepared.envelope.upperBound <= prepared.bytes.count,
    prepared.signatures.upperBound == prepared.envelope.upperBound,
    prepared.signatures.count == ed25519SignatureBytes + mldsa65SignatureBytes
  else { throw .rejectedByLoader }
  var envelope = Array(prepared.bytes[prepared.envelope])
  envelope.replaceSubrange(
    (envelope.count - ed25519SignatureBytes - mldsa65SignatureBytes)..<envelope.count,
    with: ed25519 + mldsa65)
  let verified: Bool = envelope.withUnsafeBytes { envelopeBytes in
    prepared.message.withUnsafeBytes { message in
      prepared.ed25519LeafKey.withUnsafeBytes { edKey in
        prepared.mldsa65LeafKey.withUnsafeBytes { mlKey in
          var work = [Int32](repeating: 0, count: 2048)
          return work.withUnsafeMutableBufferPointer { workBuffer in
            verifyHybridSignature(
              message: message, envelope: envelopeBytes,
              ed25519Key: edKey, mldsa65Key: mlKey, work: workBuffer)
          }
        }
      }
    }
  }
  guard verified else { throw .unverifiableSignature }
  var out = prepared.bytes
  out.replaceSubrange(prepared.signatures, with: ed25519 + mldsa65)
  return out
}
