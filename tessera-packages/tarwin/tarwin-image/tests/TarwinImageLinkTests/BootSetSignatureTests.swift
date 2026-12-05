import Foundation
import KCore
import Tarboot
import TarwinImageLink
import Testing

private struct GeneratedArchiveSource: ByteSource {
  var count: UInt64

  func byteCount() -> UInt64 { count }

  func byteAt(_ offset: UInt64) -> UInt8 {
    UInt8((offset * 31 + 7) & 0xff)
  }
}

/// A generated archive that answers bounded bulk extents and counts both
/// kinds of access, so a test can prove which pass the digest took.
private final class BulkGeneratedArchiveSource: BulkByteSource {
  let count: UInt64
  private(set) var bulkReads = 0
  private(set) var byteReads = 0
  /// When true every bulk read fails, pinning the exact per-byte fallback.
  var bulkFails = false

  init(count: UInt64) { self.count = count }

  func byteCount() -> UInt64 { count }

  func byteAt(_ offset: UInt64) -> UInt8 {
    byteReads += 1
    return UInt8((offset * 31 + 7) & 0xff)
  }

  func bytesAt(_ offset: UInt64, count requested: Int) -> [UInt8]? {
    bulkReads += 1
    guard !bulkFails, offset <= count, requested >= 0,
      UInt64(requested) <= count - offset
    else { return nil }
    return (0..<requested).map { UInt8(((offset + UInt64($0)) * 31 + 7) & 0xff) }
  }
}

@Suite struct BootSetSignatureTests {
  /// The producer's transcript is exactly the domain-separated digest
  /// transcript the consumer reconstructs: the domain string, its NUL
  /// terminator and the 32-byte archive digest, nothing else.
  @Test func preparedMessageIsTheExactDomainSeparatedTranscript() throws {
    let archive = try verificationBootSet().archive
    let prepared = try prepareBootSetDetachedSignature(
      archive: archive, chain: testChain().chain)
    #expect(prepared.message.count == bootSetSigningTranscriptBytes)
    #expect(Array(prepared.message.prefix(19)) == Array("Tarwin boot set v1".utf8) + [0])
  }

  /// Byte-source preparation is the same artifact proof as the in-memory
  /// convenience form across BLAKE3 chunk boundaries: the transcript of a
  /// source streaming bytes one at a time is byte-for-byte the transcript of
  /// the same archive held in memory.
  @Test func byteSourcePreparationMatchesInMemoryDigestAcrossChunks() throws {
    let count: UInt64 = 4099
    let archive = (0..<Int(count)).map { UInt8(($0 * 31 + 7) & 0xff) }
    let buffered = try prepareBootSetDetachedSignature(
      archive: archive, chain: testChain().chain)
    let streamed = try prepareBootSetDetachedSignature(
      archive: GeneratedArchiveSource(count: count), chain: testChain().chain)
    #expect(streamed.message == buffered.message)
  }

  /// A signature value whose byte count is not its algorithm's cannot be
  /// placed in the fixed envelope layout at all.
  @Test func wrongSignatureLengthIsRefused() throws {
    let prepared = try prepareBootSetDetachedSignature(
      archive: [1, 2, 3], chain: testChain().chain)
    #expect(throws: BootSetSignatureError.wrongSignatureLength) {
      try completeBootSetDetachedSignature(
        prepared, ed25519: [UInt8](repeating: 0, count: 63),
        mldsa65: [UInt8](repeating: 0, count: mldsa65SignatureBytes))
    }
  }

  /// A signature made over a different message does not verify against the
  /// chain leaf keys over this archive's transcript, so the producer refuses
  /// it rather than writing an envelope no consumer could ever authenticate.
  @Test func foreignSignatureIsRefused() throws {
    let prepared = try prepareBootSetDetachedSignature(
      archive: [1, 2, 3], chain: testChain().chain)
    let foreign = testSignatures([9, 9, 9])
    #expect(throws: BootSetSignatureError.unverifiableSignature) {
      try completeBootSetDetachedSignature(
        prepared, ed25519: foreign.ed25519, mldsa65: foreign.mldsa65)
    }
  }

  /// A chain no verifier can read signs nothing a consumer admits, so
  /// preparation refuses it before any archive byte is digested into a
  /// transcript nobody could authenticate.
  @Test func malformedChainIsRefused() throws {
    #expect(throws: BootSetSignatureError.malformedChain) {
      try prepareBootSetDetachedSignature(archive: [1], chain: [UInt8]("not a chain".utf8))
    }
  }

  /// An empty chain document has no wire representation: the envelope's
  /// chain byte count must be nonzero for the consumer's layout to parse.
  @Test func emptyChainIsRefused() throws {
    #expect(throws: BootSetSignatureError.emptyChain) {
      try prepareBootSetDetachedSignature(archive: [1], chain: [])
    }
  }

  /// The completed envelope is the canonical TSG1 wire object: magic, the
  /// little-endian chain byte count, the chain as supplied, then exactly
  /// the two signature values with nothing before, between or after them.
  @Test func completedEnvelopeIsTheCanonicalWireObject() throws {
    let archive = try verificationBootSet().archive
    let chain = try testChain().chain
    let prepared = try prepareBootSetDetachedSignature(archive: archive, chain: chain)
    let proof = testSignatures(prepared.message)
    let envelope = try completeBootSetDetachedSignature(
      prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
    #expect(Array(envelope.prefix(4)) == Array("TSG1".utf8))
    var count = 0
    for index in 0..<4 { count |= Int(envelope[4 + index]) << (index * 8) }
    #expect(count == chain.count)
    #expect(envelope.count == 8 + chain.count + ed25519SignatureBytes + mldsa65SignatureBytes)
    #expect(Array(envelope[8..<(8 + chain.count)]) == chain)
    #expect(Array(envelope.suffix(mldsa65SignatureBytes)) == proof.mldsa65)
  }

  /// The whole-archive artifact identity of a bulk byte source is byte-for-byte
  /// the byte-at-a-time transcript digest across BLAKE3 chunk boundaries,
  /// while the source is never asked for one byte at a time: a multi-megabyte
  /// archive is digested in bounded bulk extents, so preparation cost stays
  /// proportional to the digest work rather than the archive's byte count in
  /// host calls.
  @Test func bulkSourceDigestMatchesThePerByteTranscriptInBoundedReads() throws {
    for count: UInt64 in [0, 1, 1024, 1025, 2048, 2 * 1024 * 1024 + 997] {
      let bulk = BulkGeneratedArchiveSource(count: count)
      let perByte = GeneratedArchiveSource(count: count)
      let chain = try testChain().chain
      let bulkPrepared = try prepareBootSetDetachedSignature(archive: bulk, chain: chain)
      let perBytePrepared = try prepareBootSetDetachedSignature(archive: perByte, chain: chain)
      #expect(bulkPrepared.message == perBytePrepared.message)
      #expect(bulk.byteReads == 0)
      if count == 0 {
        #expect(bulk.bulkReads == 0)
      } else {
        #expect(bulk.bulkReads == Int((count - 1) / (1 << 20)) + 1)
      }
    }
  }

  /// A bulk read that cannot supply the archive never becomes digested
  /// substitute evidence: preparation falls back to the consumer's exact
  /// byte-at-a-time pass, whose per-byte answers are the reference bytes the
  /// artifact identity is defined over.
  @Test func failingBulkReadsFallBackToTheExactPerByteDigest() throws {
    let count: UInt64 = 4099
    let bulk = BulkGeneratedArchiveSource(count: count)
    bulk.bulkFails = true
    let perByte = GeneratedArchiveSource(count: count)
    let chain = try testChain().chain
    let bulkPrepared = try prepareBootSetDetachedSignature(archive: bulk, chain: chain)
    let perBytePrepared = try prepareBootSetDetachedSignature(archive: perByte, chain: chain)
    #expect(bulkPrepared.message == perBytePrepared.message)
    #expect(bulk.byteReads > 0)
  }
}
