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
}
