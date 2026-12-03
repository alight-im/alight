import XCTest

#if canImport(Compression)
import Compression
#endif

@testable import KCompression

final class LZMAParityTests: XCTestCase {
    private func inputBytes(_ size: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var record = 0
        while bytes.count < size {
            bytes.append(contentsOf: "record-\(record % 31):alpha,beta,gamma;\n".utf8)
            record += 1
        }
        return Array(bytes.prefix(size))
    }

#if canImport(Compression)
    func testKCompressionDecodesAppleEncodedOutput() {
        for size in [1, 17, 100, 4_096, 65_536, 200_000] {
            let input = inputBytes(size)
            let capacity = size + size / 2 + 1_024
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, size,
                        nil, Compression.COMPRESSION_LZMA)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "apple encode failed at \(size)")
            var decoded = [UInt8](repeating: 0, count: size)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, size, source.baseAddress!, encodedCount,
                        nil, KCompression.COMPRESSION_LZMA)
                }
            }
            XCTAssertEqual(decodedCount, size, "kcompression decode size at \(size)")
            XCTAssertEqual(decoded, input, "kcompression decode content at \(size)")
        }
    }
#endif

#if canImport(Compression)
    func testAppleDecodesKCompressionEncodedOutput() {
        for size in [1, 17, 100, 4_096, 65_536, 200_000] {
            let input = inputBytes(size)
            let capacity = size + size / 2 + 1_024
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, size,
                        nil, KCompression.COMPRESSION_LZMA)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "kcompression encode failed at \(size)")
            var decoded = [UInt8](repeating: 0, count: size)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_decode_buffer(
                        destination.baseAddress!, size, source.baseAddress!, encodedCount,
                        nil, Compression.COMPRESSION_LZMA)
                }
            }
            XCTAssertEqual(decodedCount, size, "apple decode size at \(size)")
            XCTAssertEqual(decoded, input, "apple decode content at \(size)")
        }
    }
#endif

    func testLZMARoundTripsThroughKCompression() throws {
        for size in [0, 1, 100, 4_096, 65_536, 65_537, 200_000] {
            let input = inputBytes(size)
            let encoded = try KCompressionCodec.encode(input, algorithm: KCompression.COMPRESSION_LZMA)
            let decoded = try KCompressionCodec.decode(encoded[...], decodedCount: size, algorithm: KCompression.COMPRESSION_LZMA)
            XCTAssertEqual(decoded, input, "roundtrip \(size)")
        }
    }

    /// A stream whose LZMA2 data spans several chunks: later chunks carry on with the dictionary,
    /// the coder state and the properties of the ones before them.
    func testCodecDecodesStreamsOfSeveralChunks() throws {
        let input = StreamDecodingChunkingParityTests.samples.first { $0.0 == "structured1300000" }!.1
        let encoded = try KCompressionCodec.encode(input, algorithm: KCompression.COMPRESSION_LZMA)
        XCTAssertGreaterThan(encoded.count, 1 << 16, "the stream needs more than one compressed chunk")
        let decoded = try KCompressionCodec.decode(encoded[...], decodedCount: input.count, algorithm: KCompression.COMPRESSION_LZMA)
        XCTAssertEqual(decoded, input)

        // A smaller decoded size yields the stream's first bytes; a larger one, the whole stream.
        let prefix = try KCompressionCodec.decode(encoded[...], decodedCount: 70_001, algorithm: KCompression.COMPRESSION_LZMA)
        XCTAssertEqual(prefix, Array(input.prefix(70_001)))
        let generous = try KCompressionCodec.decode(encoded[...], decodedCount: input.count + 4_096, algorithm: KCompression.COMPRESSION_LZMA)
        XCTAssertEqual(generous, input)
    }

    func testCodecReportsTruncatedAndDamagedStreams() throws {
        let input = inputBytes(50_000)
        let encoded = try KCompressionCodec.encode(input, algorithm: KCompression.COMPRESSION_LZMA)
        XCTAssertThrowsError(
            try KCompressionCodec.decode(encoded.prefix(encoded.count / 2), decodedCount: input.count, algorithm: KCompression.COMPRESSION_LZMA)
        ) { XCTAssertEqual($0 as? CompressionCodecError, .truncated) }
        XCTAssertThrowsError(
            try KCompressionCodec.decode([UInt8]()[...], decodedCount: input.count, algorithm: KCompression.COMPRESSION_LZMA)
        ) { XCTAssertEqual($0 as? CompressionCodecError, .truncated) }
        var damaged = encoded
        damaged[2] ^= 0xFF
        XCTAssertThrowsError(
            try KCompressionCodec.decode(damaged[...], decodedCount: input.count, algorithm: KCompression.COMPRESSION_LZMA)
        ) { XCTAssertEqual($0 as? CompressionCodecError, .invalid) }
    }

#if canImport(Compression)
    func testLZMAStreamEncodeDecodeParity() {
        let size = 30_000
        let input = inputBytes(size)
        // Encode with apple streaming, decode with kcompression streaming, both in one finalize pass.
        let encodeCapacity = size + 4_096
        let encodeOut = UnsafeMutablePointer<UInt8>.allocate(capacity: encodeCapacity)
        defer { encodeOut.deallocate() }
        let inputCopy = input
        let sourcePtr = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { sourcePtr.deallocate() }
        for index in 0..<size { sourcePtr[index] = inputCopy[index] }

        var stream = Compression.compression_stream(
            dst_ptr: encodeOut, dst_size: encodeCapacity,
            src_ptr: UnsafePointer(sourcePtr), src_size: size, state: nil
        )
        XCTAssertEqual(
            Compression.compression_stream_init(&stream, Compression.COMPRESSION_STREAM_ENCODE, Compression.COMPRESSION_LZMA).rawValue, 0)
        while true {
            let status = Compression.compression_stream_process(&stream, Int32(Compression.COMPRESSION_STREAM_FINALIZE.rawValue))
            if status != Compression.COMPRESSION_STATUS_OK { break }
        }
        let encodedCount = encodeCapacity - stream.dst_size
        Compression.compression_stream_destroy(&stream)
        XCTAssertGreaterThan(encodedCount, 0)
        let encoded = Array(UnsafeBufferPointer(start: encodeOut, count: encodedCount))

        let decodeOut = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { decodeOut.deallocate() }
        let encodedCopy = UnsafeMutablePointer<UInt8>.allocate(capacity: encoded.count)
        defer { encodedCopy.deallocate() }
        for index in 0..<encoded.count { encodedCopy[index] = encoded[index] }

        var kstream = KCompression.compression_stream(
            dst_ptr: decodeOut, dst_size: size,
            src_ptr: UnsafePointer(encodedCopy), src_size: encoded.count, state: nil
        )
        XCTAssertEqual(
            KCompression.compression_stream_init(&kstream, COMPRESSION_STREAM_DECODE, KCompression.COMPRESSION_LZMA).rawValue, 0)
        while true {
            let status = KCompression.compression_stream_process(&kstream, Int32(KCompression.COMPRESSION_STREAM_FINALIZE.rawValue))
            if status != KCompression.COMPRESSION_STATUS_OK { break }
        }
        let decodedCount = size - kstream.dst_size
        XCTAssertEqual(KCompression.compression_stream_destroy(&kstream), KCompression.COMPRESSION_STATUS_OK)
        XCTAssertEqual(decodedCount, size)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: decodeOut, count: decodedCount)), input)
    }
#endif

#if canImport(Compression)
    func testLZMAScratchSizesMatchApple() {
        XCTAssertEqual(
            KCompression.compression_encode_scratch_buffer_size(KCompression.COMPRESSION_LZMA),
            Compression.compression_encode_scratch_buffer_size(Compression.COMPRESSION_LZMA))
        XCTAssertEqual(
            KCompression.compression_decode_scratch_buffer_size(KCompression.COMPRESSION_LZMA),
            Compression.compression_decode_scratch_buffer_size(Compression.COMPRESSION_LZMA))
    }
#endif
}
