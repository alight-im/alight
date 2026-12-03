import XCTest

#if canImport(Compression)
import Compression
#endif

@testable import KCompression

final class LZBitmapParityTests: XCTestCase {
    private func inputBytes(_ size: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: size)
        if size > 0 {
            for i in 0..<size { bytes[i] = UInt8((i * 37 + i / 13) & 0xff) }
        }
        return bytes
    }

    /// The whole-row literal placement gives, for every mask, the row a byte-by-byte walk
    /// gives: set lanes take the packed literals in order, clear lanes keep the copied byte.
    func testLiteralExpansionMatchesByteByBytePlacement() {
        let literals: UInt64 = 0x8877_6655_4433_2211
        let copied: UInt64 = 0xF8F7_F6F5_F4F3_F2F1
        LZBitmapLiteralExpansion.steps.withUnsafeBufferPointer { steps in
            for mask in 0..<256 {
                var expected: UInt64 = 0
                var next = 0
                for lane in 0..<8 {
                    let source = mask >> lane & 1 != 0 ? literals >> UInt64(8 * next) : copied >> UInt64(8 * lane)
                    if mask >> lane & 1 != 0 { next += 1 }
                    expected |= (source & 0xFF) << UInt64(8 * lane)
                }
                let merged = LZBitmapLiteralExpansion.merge(
                    literals, into: copied, steps: steps.baseAddress! + mask * LZBitmapLiteralExpansion.wordsPerMask)
                XCTAssertEqual(merged, expected, "mask \(mask)")
            }
        }
    }

#if canImport(Compression)
    func testAppleDecodesKCompressionEncodedOutput() {
        for size in [1, 100, 300, 4_096, 4_097, 8_192, 40_000] {
            let input = inputBytes(size)
            let capacity = size + size / 2 + 2_048
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, size,
                        nil, KCompression.COMPRESSION_LZBITMAP)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "kcompression encode failed at \(size)")
            var decoded = [UInt8](repeating: 0, count: size)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_decode_buffer(
                        destination.baseAddress!, size, source.baseAddress!, encodedCount,
                        nil, Compression.COMPRESSION_LZBITMAP)
                }
            }
            XCTAssertEqual(decodedCount, size, "apple decode size at \(size)")
            XCTAssertEqual(decoded, input, "apple decode content at \(size)")
        }
    }
#endif

#if canImport(Compression)
    func testKCompressionDecodesAppleVerbatimStreams() {
        // small inputs and incompressible data encode verbatim in the platform implementation
        var random = [UInt8](repeating: 0, count: 4_096)
        arc4random_buf(&random, random.count)
        for (name, input) in [("small", inputBytes(100)), ("random", random)] {
            let capacity = input.count + input.count / 2 + 2_048
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, input.count,
                        nil, Compression.COMPRESSION_LZBITMAP)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "apple encode \(name)")
            var decoded = [UInt8](repeating: 0, count: input.count)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, input.count, source.baseAddress!, encodedCount,
                        nil, KCompression.COMPRESSION_LZBITMAP)
                }
            }
            XCTAssertEqual(decodedCount, input.count, "kcompression decode size \(name)")
            XCTAssertEqual(decoded, input, "kcompression decode content \(name)")
        }
    }
#endif

    func testLZBitmapRoundTripsThroughKCompression() {
        for size in [0, 1, 100, 4_096, 4_097, 8_192] {
            let input = inputBytes(size)
            let capacity = size + size / 2 + 2_048
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, size,
                        nil, KCompression.COMPRESSION_LZBITMAP)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "encode at \(size)")
            var decoded = [UInt8](repeating: 0, count: max(size, 1))
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, size, source.baseAddress!, encodedCount,
                        nil, KCompression.COMPRESSION_LZBITMAP)
                }
            }
            XCTAssertEqual(decodedCount, size, "decode size at \(size)")
            XCTAssertEqual(Array(decoded.prefix(size)), input, "decode content at \(size)")
        }
    }
    func testKCompressionDecodesAppleCompressedBlocks() {
        // sparse inputs make the platform encoder emit compressed blocks
        var cases: [(String, [UInt8])] = []
        for position in 0 ..< 8 {
            var bytes = [UInt8](repeating: 0, count: 512)
            bytes[3 * 8 + position] = 0x41
            cases.append(("pos\(position)", bytes))
        }
        var pair = [UInt8](repeating: 0, count: 512)
        pair[3 * 8 + 6] = 0x41
        pair[3 * 8 + 7] = 0x42
        cases.append(("pair67", pair))
        var multi = [UInt8](repeating: 0, count: 512)
        multi[2 * 8] = 0x41
        multi[5 * 8] = 0x41
        cases.append(("lit2lit5", multi))
        var divergent = [UInt8](repeating: 0, count: 512)
        divergent[3 * 8 + 1] = 0x41
        divergent[10 * 8 + 5] = 0x42
        cases.append(("divergent", divergent))
        cases.append(("zeros4096", [UInt8](repeating: 0, count: 4_096)))
        var zeros4kOne = [UInt8](repeating: 0, count: 4_096)
        zeros4kOne[100] = 0xff
        cases.append(("zeros4096one", zeros4kOne))
        let phrase = Array("the quick brown fox jumps over the lazy dog. ".utf8)
        var texty = [UInt8]()
        while texty.count < 1_350 { texty.append(contentsOf: phrase) }
        texty = Array(texty.prefix(1_350))
        cases.append(("texty", texty))

        for (name, input) in cases {
            let capacity = input.count + input.count / 2 + 2_048
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, input.count,
                        nil, Compression.COMPRESSION_LZBITMAP)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "apple encode \(name)")
            var decoded = [UInt8](repeating: 0, count: input.count)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, input.count, source.baseAddress!, encodedCount,
                        nil, KCompression.COMPRESSION_LZBITMAP)
                }
            }
            XCTAssertEqual(decodedCount, input.count, "kcompression decode size \(name)")
            XCTAssertEqual(decoded, input, "kcompression decode content \(name)")
        }
    }
}
