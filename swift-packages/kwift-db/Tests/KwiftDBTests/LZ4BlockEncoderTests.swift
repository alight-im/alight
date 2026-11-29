@testable import KwiftDB
#if canImport(Compression)
  import Compression
#endif
import Foundation
import Testing

/// The pure-Swift LZ4 encoder writes blocks every decoder reads, so a store
/// compacted on one platform keeps its compact form on every other platform.
@Suite("LZ4 block encoder")
struct LZ4BlockEncoderTests {
  @Test func roundTripsRepresentativeBlocks() {
    #expect(LZ4BlockDecoderTests.inputs.allSatisfy(roundTripsWithAvailableDecoders))
  }

  @Test func roundTripsFormatBoundarySizes() {
    let inputs = (0 ..< 90).map { count in
      (0 ..< count).map { UInt8(truncatingIfNeeded: ($0 / 5) &+ ($0 / 17)) }
    }
    #expect(inputs.allSatisfy(roundTripsWithAvailableDecoders))
  }

  @Test func compressesRepetitiveInput() {
    let input = Array(repeating: Array("kwiftdb-row-".utf8), count: 500).flatMap { $0 }
    #expect(LZ4BlockEncoder.encode(input).count < input.count)
  }

  @Test func blockStoreUsesCompactFormOnEveryPlatform() throws {
    let input = Data(Array(repeating: Array("checkpoint-record-".utf8), count: 300).flatMap { $0 })
    let stored = BlockCompression.store(input)
    let decoded = try BlockCompression.load(stored)
    #expect(stored.first == BlockCompression.tagLZ4 && stored.count < input.count && decoded == input)
  }

  /// Whether the pure-Swift encoder's output round-trips through the
  /// pure-Swift decoder and, where present, the platform codec.
  private func roundTripsWithAvailableDecoders(_ input: [UInt8]) -> Bool {
    let encoded = LZ4BlockEncoder.encode(input)
    guard LZ4BlockDecoder.decode(encoded, decodedLength: input.count) == input else { return false }
    #if canImport(Compression)
      return platformDecode(encoded, decodedLength: input.count) == input
    #else
      return true
    #endif
  }

  #if canImport(Compression)
    /// Decodes with the platform codec, proving the pure-Swift encoder keeps
    /// the same raw-block contract where that codec is available.
    private func platformDecode(_ source: [UInt8], decodedLength: Int) -> [UInt8]? {
      var decoded = [UInt8](repeating: 0, count: max(decodedLength, 1))
      let count = source.withUnsafeBufferPointer { input in
        decoded.withUnsafeMutableBufferPointer { output in
          guard let source = input.baseAddress, let destination = output.baseAddress else { return -1 }
          return compression_decode_buffer(
            destination, output.count,
            source, input.count,
            nil, COMPRESSION_LZ4_RAW
          )
        }
      }
      guard count == decodedLength else { return nil }
      return Array(decoded.prefix(decodedLength))
    }
  #endif
}
