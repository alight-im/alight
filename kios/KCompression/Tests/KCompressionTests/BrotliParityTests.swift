import XCTest

#if canImport(Compression)
import Compression
#endif

@testable import KCompression

final class BrotliParityTests: XCTestCase {
    private func inputBytes(_ size: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var record = 0
        while bytes.count < size {
            bytes.append(contentsOf: "record-\(record % 31):alpha,beta;\n".utf8)
            record += 1
        }
        return Array(bytes.prefix(size))
    }

#if canImport(Compression)
    func testAppleDecodesKCompressionEncodedOutput() {
        for size in [1, 100, 4_096, 65_536, 65_537, 300_000] {
            let input = inputBytes(size)
            let capacity = size + size / 2 + 2_048
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, size,
                        nil, KCompression.COMPRESSION_BROTLI)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "kcompression encode failed at \(size)")
            var decoded = [UInt8](repeating: 0, count: size)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_decode_buffer(
                        destination.baseAddress!, size, source.baseAddress!, encodedCount,
                        nil, Compression.COMPRESSION_BROTLI)
                }
            }
            XCTAssertEqual(decodedCount, size, "apple decode size at \(size)")
            XCTAssertEqual(decoded, input, "apple decode content at \(size)")
        }
    }
#endif

    func testBrotliRoundTripsThroughKCompression() {
        for size in [0, 1, 100, 4_096, 65_536, 65_537, 300_000] {
            let input = inputBytes(size)
            let capacity = size + size / 2 + 2_048
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, size,
                        nil, KCompression.COMPRESSION_BROTLI)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "encode at \(size)")
            var decoded = [UInt8](repeating: 0, count: max(size, 1))
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, size, source.baseAddress!, encodedCount,
                        nil, KCompression.COMPRESSION_BROTLI)
                }
            }
            XCTAssertEqual(decodedCount, size, "roundtrip size at \(size)")
            if size > 0 {
                XCTAssertEqual(Array(decoded.prefix(size)), input, "roundtrip content at \(size)")
            }
        }
    }

#if canImport(Compression)
    func testBrotliScratchSizesMatchApple() {
        XCTAssertEqual(
            KCompression.compression_encode_scratch_buffer_size(KCompression.COMPRESSION_BROTLI),
            Compression.compression_encode_scratch_buffer_size(Compression.COMPRESSION_BROTLI))
        XCTAssertEqual(
            KCompression.compression_decode_scratch_buffer_size(KCompression.COMPRESSION_BROTLI),
            Compression.compression_decode_scratch_buffer_size(Compression.COMPRESSION_BROTLI))
    }
#endif

#if canImport(Compression)
    func testKCompressionDecodesAppleEncodedOutput() {
        for size in [1, 17, 100, 1_000, 4_096, 65_536, 200_000] {
            let input = inputBytes(size)
            let capacity = size + size / 2 + 2_048
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, size,
                        nil, Compression.COMPRESSION_BROTLI)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "apple encode failed at \(size)")
            var decoded = [UInt8](repeating: 0, count: size)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, size, source.baseAddress!, encodedCount,
                        nil, KCompression.COMPRESSION_BROTLI)
                }
            }
            XCTAssertEqual(decodedCount, size, "kcompression decode size at \(size)")
            XCTAssertEqual(decoded, input, "kcompression decode content at \(size)")
        }
    }
#endif

#if canImport(Compression)
    func testKCompressionDecodesVariedAppleEncodedInputs() {
        var random = [UInt8](repeating: 0, count: 8_192)
        arc4random_buf(&random, random.count)
        let inputs: [(String, [UInt8])] = [
            ("zeros", [UInt8](repeating: 0, count: 5_000)),
            ("random", random),
            ("repetitive", Array((0..<3_000).map { UInt8(($0 / 64) % 4) })),
            ("text", Array(String(repeating: "the quick brown fox jumps over the lazy dog. ", count: 128).utf8)),
        ]
        for (name, input) in inputs {
            let capacity = input.count + input.count / 2 + 2_048
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, input.count,
                        nil, Compression.COMPRESSION_BROTLI)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "apple encode \(name)")
            var decoded = [UInt8](repeating: 0, count: input.count)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, input.count, source.baseAddress!, encodedCount,
                        nil, KCompression.COMPRESSION_BROTLI)
                }
            }
            XCTAssertEqual(decodedCount, input.count, "decode size \(name)")
            XCTAssertEqual(decoded, input, "decode content \(name)")
        }
    }
#endif
}
