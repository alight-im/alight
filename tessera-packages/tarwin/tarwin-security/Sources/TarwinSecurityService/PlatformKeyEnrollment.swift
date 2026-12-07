import TarwinSecurity

// User platform-key enrollment (Tarwin.md section 25.5 rule 2, decision
// SE-082). A standard installation boots boot sets and system images signed
// by the user's own key with the same rules the release key carries; the
// boot chain and the loader know the enrolled trust anchor only as the
// canonical enrollment record this module writes. The record is the one
// at-rest form of the enrollment: the exact self-signed root certificate
// bytes the boot chain compares byte-for-byte, the two raw leaf public keys
// an image's chain must present exactly, and the hybrid proof of possession
// the key holder produced at enrollment.
//
// The enrollment record, little-endian throughout:
//
//   offset 0     magic `TPK1`                       4 bytes
//   offset 4     zero                               4 bytes
//   offset 8     root DER byte count (u32)          4 bytes
//   offset 12    zero                               4 bytes
//   offset 16    Ed25519 leaf public key            32 bytes
//   offset 48    ML-DSA-65 leaf public key          1952 bytes
//   offset 2000  Ed25519 proof signature            64 bytes
//   offset 2064  ML-DSA-65 proof signature          3309 bytes
//   offset 5373  root certificate DER bytes         counted
//
// Both proof signatures sign one canonical transcript: the domain string,
// the header's first sixteen bytes, both public keys and the DER bytes. The
// proof binds the enrollment to control of the enrolled key pair at
// enrollment time and makes a corrupted or spliced record fail closed on
// every read: shape is validated before any verification, so a malformed
// record costs nothing, and a proof failure is indistinguishable from
// tampered bytes — neither is ever handed to the boot chain.

private let platformKeyEnrollmentDomain: StaticString = "Tarwin user platform key enrollment v1"

public let platformKeyEnrollmentMagic0: UInt8 = 0x54  // T
public let platformKeyEnrollmentMagic1: UInt8 = 0x50  // P
public let platformKeyEnrollmentMagic2: UInt8 = 0x4b  // K
public let platformKeyEnrollmentMagic3: UInt8 = 0x31  // 1

/// The fixed bytes of one enrollment record before the DER bytes.
public let platformKeyEnrollmentHeaderBytes = 5373

/// The most DER bytes one enrolled root certificate may carry. A
/// self-signed hybrid root holds both public keys inside a small X.509
/// shell; the bound refuses unbounded records while admitting every
/// conforming certificate with room to spare.
public let platformKeyEnrollmentMaximumDERBytes = 8192

private let enrollmentEdKeyOffset = 16
private let enrollmentPQKeyOffset = 48
private let enrollmentEdSignatureOffset = 2000
private let enrollmentPQSignatureOffset = 2064

private func writeLe32(_ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int) {
  for byte in 0..<4 {
    output[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
  }
}

private func readLe32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  var value: UInt32 = 0
  for byte in 0..<4 { value |= UInt32(bytes[offset + byte]) << UInt32(byte * 8) }
  return value
}

private func intervalsDisjoint(_ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer) -> Bool {
  memoryRegionsDisjoint(
    first.baseAddress, first.count, second.baseAddress, second.count)
}

private func intervalsDisjoint(
  _ first: UnsafeRawBufferPointer, into second: UnsafeMutableRawBufferPointer
) -> Bool {
  intervalsDisjoint(first, UnsafeRawBufferPointer(second))
}

/// Whether the bytes backing ML-DSA verification scratch are disjoint from
/// one byte interval. Verification writes and erases scratch while it reads
/// the record or enrollment inputs, so overlapping scratch would mutate the
/// evidence being proved or the canonical output being formed.
private func enrollmentWorkDisjoint(
  _ work: UnsafeMutableBufferPointer<Int32>, from bytes: UnsafeRawBufferPointer
) -> Bool {
  memoryMutableBufferDisjoint(work, from: bytes)
}

private func enrollmentWorkDisjoint(
  _ work: UnsafeMutableBufferPointer<Int32>, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  enrollmentWorkDisjoint(work, from: UnsafeRawBufferPointer(output))
}

/// The byte count of the canonical record for a root certificate of
/// `derBytes`, or nil when the count is outside the platform's bounds.
public func platformKeyEnrollmentByteCount(derBytes: Int) -> Int? {
  guard derBytes >= 1, derBytes <= platformKeyEnrollmentMaximumDERBytes else { return nil }
  return platformKeyEnrollmentHeaderBytes + derBytes
}

/// Byte count of the canonical proof transcript for a root certificate of
/// `derBytes`, or nil when the count is outside the platform's bounds. The
/// key holder signing an enrollment needs exactly this many output bytes.
public func platformKeyEnrollmentTranscriptByteCount(derBytes: Int) -> Int? {
  guard derBytes >= 1, derBytes <= platformKeyEnrollmentMaximumDERBytes else { return nil }
  return platformKeyEnrollmentDomain.utf8CodeUnitCount + 1 + 16 + 32
    + mldsa65PublicKeyByteCount + derBytes
}

/// Write the canonical transcript both proof halves sign: the domain
/// string and NUL, the sixteen header bytes, both public keys and the DER
/// bytes. `output` is exactly `platformKeyEnrollmentTranscriptByteCount`
/// of the DER length; the inputs are the same byte strings the enrollment
/// record will carry, so what is proved is what is enrolled. False writes
/// nothing: a wrong length or an input overlapping the output is refused
/// before the first output byte.
@discardableResult
public func writePlatformKeyEnrollmentTranscript(
  rootDER: UnsafeRawBufferPointer, ed25519PublicKey: UnsafeRawBufferPointer,
  mldsaPublicKey: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let needed = platformKeyEnrollmentTranscriptByteCount(derBytes: rootDER.count),
    output.count == needed, ed25519PublicKey.count == 32,
    mldsaPublicKey.count == mldsa65PublicKeyByteCount,
    intervalsDisjoint(rootDER, into: output),
    intervalsDisjoint(ed25519PublicKey, into: output),
    intervalsDisjoint(mldsaPublicKey, into: output)
  else { return false }
  let derCount = UInt32(rootDER.count)
  var position = 0
  platformKeyEnrollmentDomain.withUTF8Buffer { domain in
    for byte in domain { output[position] = byte; position += 1 }
  }
  output[position] = 0
  position += 1
  for byte in 0..<16 { output[position + byte] = 0 }
  output[position] = platformKeyEnrollmentMagic0
  output[position + 1] = platformKeyEnrollmentMagic1
  output[position + 2] = platformKeyEnrollmentMagic2
  output[position + 3] = platformKeyEnrollmentMagic3
  writeLe32(derCount, into: output, at: position + 8)
  position += 16
  for byte in 0..<32 { output[position + byte] = ed25519PublicKey[byte] }
  position += 32
  for byte in 0..<mldsa65PublicKeyByteCount { output[position + byte] = mldsaPublicKey[byte] }
  position += mldsa65PublicKeyByteCount
  for byte in 0..<rootDER.count { output[position + byte] = rootDER[byte] }
  return true
}

/// Verify both proof halves over the canonical transcript rebuilt from the
/// record's own fields. Constant-shape: either both verify or neither half
/// of the proof stands.
private func enrollmentProofValid(
  derBytes: UnsafeRawBufferPointer, ed25519PublicKey: UnsafeRawBufferPointer,
  mldsaPublicKey: UnsafeRawBufferPointer, ed25519Signature: UnsafeRawBufferPointer,
  mldsaSignature: UnsafeRawBufferPointer, work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard let transcriptCount = platformKeyEnrollmentTranscriptByteCount(derBytes: derBytes.count)
  else { return false }
  var transcript = [UInt8](repeating: 0, count: transcriptCount)
  let valid: Bool = transcript.withUnsafeMutableBytes { transcriptBytes in
    guard writePlatformKeyEnrollmentTranscript(
      rootDER: derBytes, ed25519PublicKey: ed25519PublicKey,
      mldsaPublicKey: mldsaPublicKey, into: transcriptBytes)
    else { return false }
    return ed25519Verify(
      publicKey: ed25519PublicKey, signature: ed25519Signature,
      message: UnsafeRawBufferPointer(transcriptBytes))
      && verifyMLDSA65(
        key: mldsaPublicKey, message: UnsafeRawBufferPointer(transcriptBytes),
        context: UnsafeRawBufferPointer(start: nil, count: 0),
        signature: mldsaSignature, work: work)
  }
  transcript.withUnsafeMutableBytes { bytes in
    for index in 0..<bytes.count { bytes[index] = 0 }
  }
  return valid
}

/// Whether the installation admits enrollment of a user platform key at
/// all. Certified installations boot only Tessera-signed boot sets on
/// devices whose root of trust Tessera provisioned (section 25.5 rule 1):
/// enrollment there is never admitted, whatever the user asks.
public func platformKeyEnrollmentAdmissible(installationKind: InstallationKind) -> Bool {
  installationKind == .standard
}

/// Write one canonical enrollment record. Every input is validated before
/// the first output byte: the installation must be standard, the DER count
/// inside bounds, both public keys and both signatures exactly sized, the
/// hybrid proof must verify over the canonical transcript, every input
/// interval must be disjoint from the output, and mutable ML-DSA verification
/// scratch must be disjoint from every input and the output. False writes
/// nothing and never mutates the evidence through overlapping scratch.
public func enrollUserPlatformKey(
  installationKind: InstallationKind, rootDER: UnsafeRawBufferPointer,
  ed25519PublicKey: UnsafeRawBufferPointer, mldsaPublicKey: UnsafeRawBufferPointer,
  ed25519Signature: UnsafeRawBufferPointer, mldsaSignature: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard platformKeyEnrollmentAdmissible(installationKind: installationKind),
    let total = platformKeyEnrollmentByteCount(derBytes: rootDER.count),
    output.count == total,
    ed25519PublicKey.count == 32, mldsaPublicKey.count == mldsa65PublicKeyByteCount,
    ed25519Signature.count == 64, mldsaSignature.count == mldsa65SignatureByteCount,
    intervalsDisjoint(rootDER, into: output),
    intervalsDisjoint(ed25519PublicKey, into: output),
    intervalsDisjoint(mldsaPublicKey, into: output),
    intervalsDisjoint(ed25519Signature, into: output),
    intervalsDisjoint(mldsaSignature, into: output),
    work.count >= mldsa65VerificationWorkCount,
    enrollmentWorkDisjoint(work, from: rootDER),
    enrollmentWorkDisjoint(work, from: ed25519PublicKey),
    enrollmentWorkDisjoint(work, from: mldsaPublicKey),
    enrollmentWorkDisjoint(work, from: ed25519Signature),
    enrollmentWorkDisjoint(work, from: mldsaSignature),
    enrollmentWorkDisjoint(work, into: output),
    enrollmentProofValid(
      derBytes: rootDER, ed25519PublicKey: ed25519PublicKey, mldsaPublicKey: mldsaPublicKey,
      ed25519Signature: ed25519Signature, mldsaSignature: mldsaSignature, work: work)
  else { return false }
  output[0] = platformKeyEnrollmentMagic0
  output[1] = platformKeyEnrollmentMagic1
  output[2] = platformKeyEnrollmentMagic2
  output[3] = platformKeyEnrollmentMagic3
  for byte in 4..<8 { output[byte] = 0 }
  writeLe32(UInt32(rootDER.count), into: output, at: 8)
  for byte in 12..<16 { output[byte] = 0 }
  for byte in 0..<32 { output[enrollmentEdKeyOffset + byte] = ed25519PublicKey[byte] }
  for byte in 0..<mldsa65PublicKeyByteCount {
    output[enrollmentPQKeyOffset + byte] = mldsaPublicKey[byte]
  }
  for byte in 0..<64 { output[enrollmentEdSignatureOffset + byte] = ed25519Signature[byte] }
  for byte in 0..<mldsa65SignatureByteCount {
    output[enrollmentPQSignatureOffset + byte] = mldsaSignature[byte]
  }
  for byte in 0..<rootDER.count {
    output[platformKeyEnrollmentHeaderBytes + byte] = rootDER[byte]
  }
  return true
}

/// The facts a syntactically valid enrollment record carries, as ranges
/// into the record. Shape validation never verifies a signature: the
/// expensive proof is separate so a malformed record costs nothing.
public struct EnrolledPlatformKeyFacts: Equatable {
  public let ed25519KeyRange: Range<Int>
  public let mldsaKeyRange: Range<Int>
  public let ed25519SignatureRange: Range<Int>
  public let mldsaSignatureRange: Range<Int>
  public let derRange: Range<Int>
}

/// Validate one enrollment record's shape. Nil when the magic, reserved
/// bytes, DER count or total length are not exactly the canonical form.
public func enrolledPlatformKeyFacts(
  _ record: UnsafeRawBufferPointer
) -> EnrolledPlatformKeyFacts? {
  guard record.count > platformKeyEnrollmentHeaderBytes,
    record[0] == platformKeyEnrollmentMagic0, record[1] == platformKeyEnrollmentMagic1,
    record[2] == platformKeyEnrollmentMagic2, record[3] == platformKeyEnrollmentMagic3,
    record[4] == 0, record[5] == 0, record[6] == 0, record[7] == 0,
    record[12] == 0, record[13] == 0, record[14] == 0, record[15] == 0
  else { return nil }
  let derCount = Int(readLe32(record, at: 8))
  guard let total = platformKeyEnrollmentByteCount(derBytes: derCount),
    record.count == total
  else { return nil }
  return EnrolledPlatformKeyFacts(
    ed25519KeyRange: enrollmentEdKeyOffset..<(enrollmentEdKeyOffset + 32),
    mldsaKeyRange: enrollmentPQKeyOffset..<(enrollmentPQKeyOffset + mldsa65PublicKeyByteCount),
    ed25519SignatureRange: enrollmentEdSignatureOffset..<(enrollmentEdSignatureOffset + 64),
    mldsaSignatureRange: enrollmentPQSignatureOffset..<(enrollmentPQSignatureOffset + mldsa65SignatureByteCount),
    derRange: platformKeyEnrollmentHeaderBytes..<total)
}

/// Validate one enrollment record completely: canonical shape first, then
/// both proof halves over the transcript rebuilt from the record itself.
/// Nil — never a partial or unproven enrollment — for malformed bytes, a
/// broken proof in either half, a record the platform's bounds refuse, or
/// verification scratch that overlaps the record. This is the only read path:
/// at-rest bytes are input, never evidence or writable scratch, until the
/// whole record proves itself.
public func validEnrolledPlatformKey(
  _ record: UnsafeRawBufferPointer, work: UnsafeMutableBufferPointer<Int32>
) -> EnrolledPlatformKeyFacts? {
  guard work.count >= mldsa65VerificationWorkCount,
    enrollmentWorkDisjoint(work, from: record),
    let facts = enrolledPlatformKeyFacts(record)
  else { return nil }
  let proven = enrollmentProofValid(
    derBytes: UnsafeRawBufferPointer(rebasing: record[facts.derRange]),
    ed25519PublicKey: UnsafeRawBufferPointer(rebasing: record[facts.ed25519KeyRange]),
    mldsaPublicKey: UnsafeRawBufferPointer(rebasing: record[facts.mldsaKeyRange]),
    ed25519Signature: UnsafeRawBufferPointer(rebasing: record[facts.ed25519SignatureRange]),
    mldsaSignature: UnsafeRawBufferPointer(rebasing: record[facts.mldsaSignatureRange]),
    work: work)
  return proven ? facts : nil
}
