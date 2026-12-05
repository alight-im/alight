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
}

public enum ImageSignatureError: Error, Equatable, Sendable {
  /// Not an unsigned image of `linkKernelImage` for the architecture.
  case notAnUnsignedImage
  case emptyChain
  /// The chain is not the canonical two-certificate-chain JSON object note 2 carries.
  case malformedChain
  /// The image with its note did not pass the loader's inspection.
  case rejectedByLoader
  case wrongSignatureLength
}

private func word<T: FixedWidthInteger>(_ bytes: [UInt8], _ at: Int, _ type: T.Type) -> T? {
  guard at >= 0, at <= bytes.count, bytes.count - at >= MemoryLayout<T>.size else { return nil }
  var value: T = 0
  for index in 0..<MemoryLayout<T>.size { value |= T(bytes[at + index]) << (index * 8) }
  return value
}

/// Add note 2 to an unsigned image and fix its build identifier. `chain` is
/// the signer's certificate chain exactly as verifiers will read it.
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
  // signatures could never be authenticated.
  let canonicalChain = chain.withUnsafeBytes { CertificateChainJSON($0) != nil }
  guard canonicalChain else { throw .malformedChain }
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

  let machine = architecture.machine
  var identifier: [UInt8] = []
  var identifierAt: Range<Int>?
  out.withUnsafeBytes { raw in
    let scratch = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: 64)
    defer { scratch.deallocate() }
    scratch.initialize(repeating: zeroChainingValue)
    guard
      let inspected = TarwinLoader.inspectELF(
        raw, target: machine, addressLimit: .max, finalized: false,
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

  var message = [UInt8](repeating: 0, count: 4096)
  var messageCount: Int?
  var signatures: Range<Int>?
  out.withUnsafeBytes { raw in
    guard
      let inspected = TarwinLoader.inspectELF(
        raw, target: machine, addressLimit: .max, finalized: false,
        requiresEntry: role.hasEntry, requiresLoaderRecords: true),
      let note = inspected.notes.signature,
      let parsed = HybridEnvelope(raw, descriptor: note),
      parsed.ed25519.count == ed25519SignatureBytes, parsed.mldsa65.count == mldsa65SignatureBytes,
      parsed.ed25519.upperBound == parsed.mldsa65.lowerBound
    else { return }
    signatures = parsed.ed25519.lowerBound..<parsed.mldsa65.upperBound
    messageCount = message.withUnsafeMutableBytes {
      nativeSigningMessage(raw, notes: inspected.notes, into: $0)
    }
  }
  guard let messageCount, let signatures else { throw .rejectedByLoader }
  return PreparedImageSignature(
    bytes: out, message: Array(message[..<messageCount]), signatures: signatures)
}

/// Put the two signature values over `prepared.message` in place.
public func completeImageSignature(
  _ prepared: PreparedImageSignature, ed25519: [UInt8], mldsa65: [UInt8]
) throws(ImageSignatureError) -> [UInt8] {
  guard ed25519.count == ed25519SignatureBytes, mldsa65.count == mldsa65SignatureBytes else {
    throw .wrongSignatureLength
  }
  var out = prepared.bytes
  out.replaceSubrange(prepared.signatures, with: ed25519 + mldsa65)
  return out
}
