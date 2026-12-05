import KCore
import Tarboot
import TarwinLoader

// BO-048 producer side: the detached TSG1 hybrid signature a boot-set
// archive travels beside. tarboot owns the consumer composition
// (`verifyBootSetArchiveSignature`); this hosted boundary is the mirror of
// the two-step image signing flow (IM-010) for the archive transcript, so
// no private key is ever in the signing process.
//
// Signing is two steps: `prepareBootSetDetachedSignature` streams the
// BLAKE3-256 of the complete immutable archive, constructs the
// domain-separated transcript `"Tarwin boot set v1" || NUL || digest` and
// returns those exact bytes as the message both algorithms sign; the key
// holder signs them; `completeBootSetDetachedSignature` verifies both
// values as the consumer's hybrid proof over the exact wire envelope
// against the chain leaf keys, refusing a signature no consumer could ever
// authenticate, and returns the canonical TSG1 envelope.

/// The prepared state of one boot-set detached signature: the exact
/// transcript bytes the key holder signs and the public keys of the chain's
/// two leaf certificates, decoded exactly as the verifier parses them.
public struct PreparedBootSetSignature: Sendable {
  /// The exact 51-byte transcript both algorithms sign.
  public let message: [UInt8]
  /// The certificate chain exactly as verifiers will read it.
  public let chain: [UInt8]
  /// The public key of the chain's Ed25519 leaf certificate, then of its
  /// ML-DSA-65 leaf.
  public let ed25519LeafKey: [UInt8]
  public let mldsa65LeafKey: [UInt8]
}

/// Why boot-set detached signature preparation or completion cannot
/// produce an envelope.
public enum BootSetSignatureError: Error, Equatable, Sendable {
  /// The chain document is empty or longer than one wire word carries.
  case emptyChain
  /// The chain is not the canonical object a verifier parses, or a leaf is
  /// not a strict X.509 certificate whose public key matches the chain's
  /// algorithm. A chain no verifier can read signs nothing a consumer
  /// admits.
  case malformedChain
  /// A signature value is not exactly its algorithm's byte count.
  case wrongSignatureLength
  /// A signature value does not verify against the chain leaf's own public
  /// key over the exact envelope; no consumer could ever admit the result.
  case unverifiableSignature
}

private struct BootSetArchiveBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// The BLAKE3-256 digest of the complete immutable archive exposed by one
/// byte source, streamed through exactly the digest composition the
/// detached-signature consumer uses. This is the artifact identity
/// reproduction compares and the digest the TSG1 transcript carries.
///
/// A source answering bounded bulk extents is digested through tarboot's
/// incremental stream in 1 MiB copies rather than one source call per archive
/// byte; both are tarboot's one BLAKE3 construction over the same bytes, so
/// the artifact identity is unchanged. A bulk read that fails mid-stream
/// falls back to the consumer's exact byte-at-a-time pass, whose own failure
/// evidence (a file source's `failed` state) is what refuses a mutated or
/// truncated artifact: partial bytes are never digested as if they were the
/// archive.
func bootSetArchiveBLAKE3Digest<S: ByteSource>(_ archive: S) -> [UInt8] {
  if let bulk = archive as? any BulkByteSource,
    let streamed = bulkStreamedBootBLAKE3(bulk, offset: 0, length: archive.byteCount())
  {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(32)
    for index in 0..<32 { bytes.append(streamed[index]) }
    return bytes
  }
  var scratch = BootBlake3Scratch()
  // Streaming the complete byte source from offset zero is the exact extent
  // the digest covers, so this composition cannot refuse it.
  guard
    let digest = bootBlake3(
      archive, offset: 0, length: archive.byteCount(), scratch: &scratch)
  else { preconditionFailure("the complete archive extent always digests") }
  var bytes: [UInt8] = []
  bytes.reserveCapacity(32)
  for index in 0..<32 { bytes.append(digest[index]) }
  return bytes
}

/// The in-memory convenience form of the same archive digest. Large hosted
/// artifacts use the byte-source form so signing does not require one
/// archive-sized copy in memory.
func bootSetArchiveBLAKE3Digest(_ archive: [UInt8]) -> [UInt8] {
  archive.withUnsafeBytes { archiveBytes in
    bootSetArchiveBLAKE3Digest(BootSetArchiveBytes(bytes: archiveBytes))
  }
}

/// Stream the BLAKE3-256 of the complete archive exposed by a byte source,
/// construct the domain-separated transcript and prove the chain carries two
/// leaf certificates a verifier can read. The archive is streamed once
/// through the same digest composition tarboot's consumer uses, so the
/// transcript the producer signs and the transcript the consumer
/// reconstructs are the same bytes by construction. The source is borrowed
/// only for the digest pass and is never copied as a whole.
public func prepareBootSetDetachedSignature<S: ByteSource>(
  archive: S, chain: [UInt8]
) throws(BootSetSignatureError) -> PreparedBootSetSignature {
  guard !chain.isEmpty, chain.count <= 0xFFFF_FFFF else { throw .emptyChain }
  guard let keys = certificateChainLeafKeys(chain) else { throw .malformedChain }
  var transcript = Array("Tarwin boot set v1".utf8) + [0]
  transcript += bootSetArchiveBLAKE3Digest(archive)
  precondition(transcript.count == bootSetSigningTranscriptBytes)
  return PreparedBootSetSignature(
    message: transcript, chain: chain,
    ed25519LeafKey: keys.ed25519, mldsa65LeafKey: keys.mldsa65)
}

/// The in-memory convenience form of detached-signature preparation. Hosted
/// signing tools with archive-sized inputs should use the byte-source form so
/// preparation stays proportional to the digest work rather than the archive's
/// resident-memory footprint.
public func prepareBootSetDetachedSignature(
  archive: [UInt8], chain: [UInt8]
) throws(BootSetSignatureError) -> PreparedBootSetSignature {
  guard !chain.isEmpty, chain.count <= 0xFFFF_FFFF else { throw .emptyChain }
  guard let keys = certificateChainLeafKeys(chain) else { throw .malformedChain }
  var transcript = Array("Tarwin boot set v1".utf8) + [0]
  transcript += archive.withUnsafeBytes { archiveBytes in
    bootSetArchiveBLAKE3Digest(BootSetArchiveBytes(bytes: archiveBytes))
  }
  precondition(transcript.count == bootSetSigningTranscriptBytes)
  return PreparedBootSetSignature(
    message: transcript, chain: chain,
    ed25519LeafKey: keys.ed25519, mldsa65LeafKey: keys.mldsa65)
}

/// Emit the canonical detached TSG1 envelope of BO-048: the magic, the
/// little-endian chain byte count, the chain as verifiers read it, then the
/// Ed25519 and ML-DSA-65 signature values. Both values are verified as the
/// consumer's own hybrid proof over the exact envelope bytes before the
/// envelope is written: the signer is the last point a wrong signature can
/// be caught before the artifact ships, and an envelope whose proof fails
/// is one no consumer can ever authenticate.
public func completeBootSetDetachedSignature(
  _ prepared: PreparedBootSetSignature, ed25519: [UInt8], mldsa65: [UInt8]
) throws(BootSetSignatureError) -> [UInt8] {
  guard ed25519.count == ed25519SignatureBytes, mldsa65.count == mldsa65SignatureBytes else {
    throw .wrongSignatureLength
  }
  guard !prepared.chain.isEmpty, prepared.chain.count <= 0xFFFF_FFFF else {
    throw .emptyChain
  }
  var envelope = Array("TSG1".utf8)
  for shift in 0..<4 {
    envelope.append(UInt8(truncatingIfNeeded: prepared.chain.count >> (shift * 8)))
  }
  envelope += prepared.chain + ed25519 + mldsa65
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
  return envelope
}
