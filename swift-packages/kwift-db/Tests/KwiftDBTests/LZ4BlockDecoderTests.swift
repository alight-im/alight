@testable import KwiftDB
import Foundation
import Testing

/// The pure-Swift LZ4 decoder reads every block the platform encoder writes,
/// so stores move between Apple platforms and Linux.
@Suite("LZ4 block decoder")
struct LZ4BlockDecoderTests {
  /// Inputs that exercise literal runs, long matches, overlapping matches and
  /// continuation bytes.
  static let inputs: [[UInt8]] = {
    var generator = SystemRandomNumberGenerator()
    let repetitive = Array(repeating: Array("kwiftdb-row-".utf8), count: 400).flatMap { $0 }
    let runs = [UInt8](repeating: 7, count: 5_000) + [UInt8](repeating: 9, count: 300)
    let mixed = (0 ..< 20_000).map { UInt8(truncatingIfNeeded: ($0 / 37) % 11) }
    let longLiterals = (0 ..< 700).map { _ in UInt8.random(in: .min ... .max, using: &generator) } + repetitive
    return [repetitive, runs, mixed, longLiterals, Array("ab".utf8) + [UInt8](repeating: 0x61, count: 64)]
  }()

  @Test func decodesWhatTheBlockStoreWrites() throws {
    var compressedCount = 0
    for input in Self.inputs {
      let stored = BlockCompression.store(Data(input))
      #expect(try BlockCompression.load(stored) == Data(input))
      #if canImport(Compression)
        // Where the platform encoder compressed it, the pure-Swift decoder
        // must agree with it.
        guard stored.first == BlockCompression.tagLZ4 else { continue }
        compressedCount += 1
        var reader = BinaryReader(stored)
        _ = try reader.readByte()
        let length = try reader.readLength()
        let payload = try reader.readBytes(count: stored.count - reader.offset)
        #expect(LZ4BlockDecoder.decode(payload, decodedLength: length) == input)
      #endif
    }
    #if canImport(Compression)
      #expect(compressedCount >= Self.inputs.count - 1)
    #endif
  }

  @Test func rejectsMalformedBlocks() {
    // A literal run longer than the block.
    #expect(LZ4BlockDecoder.decode([0x50, 1, 2], decodedLength: 5) == nil)
    // A match reaching before the start of the output.
    #expect(LZ4BlockDecoder.decode([0x14, 0x61, 0x05, 0x00, 0x00], decodedLength: 9) == nil)
    // A zero offset.
    #expect(LZ4BlockDecoder.decode([0x14, 0x61, 0x00, 0x00, 0x00], decodedLength: 9) == nil)
    // A wrong declared length.
    #expect(LZ4BlockDecoder.decode([0x30, 1, 2, 3], decodedLength: 4) == nil)
    // An unterminated length continuation.
    #expect(LZ4BlockDecoder.decode([0xF0, 0xFF], decodedLength: 300) == nil)
    // Literals, then an overlapping match: "a" then 8 more "a"s.
    #expect(LZ4BlockDecoder.decode([0x14, 0x61, 0x01, 0x00, 0x00], decodedLength: 9) == Array(repeating: 0x61, count: 9))
  }
}
