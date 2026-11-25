import Foundation
import XCTest
import KCompression

/// Client code written the way callers of the platform module write it, with nothing qualified by
/// a module name, so the same source compiles whichever module the name `Compression` is bound to.
/// Each test also checks that what those call shapes do is a faithful round trip.
final class ClientSourceShapeTests: XCTestCase {
    private let payload: [UInt8] = (0..<20_000).map { UInt8(truncatingIfNeeded: ($0 &* 31) ^ ($0 >> 5)) }

    func testRawValueInitializersAgreeWithAndWithoutLabel() {
        for algorithm in [COMPRESSION_LZ4, COMPRESSION_ZLIB, COMPRESSION_LZMA, COMPRESSION_LZ4_RAW,
                          COMPRESSION_BROTLI, COMPRESSION_LZFSE, COMPRESSION_LZBITMAP] {
            let raw: UInt32 = algorithm.rawValue
            XCTAssertEqual(compression_algorithm(raw), algorithm)
            XCTAssertEqual(compression_algorithm(rawValue: raw), algorithm)
        }
        for operation in [COMPRESSION_STREAM_ENCODE, COMPRESSION_STREAM_DECODE] {
            let raw: UInt32 = operation.rawValue
            XCTAssertEqual(compression_stream_operation(raw), operation)
            XCTAssertEqual(compression_stream_operation(rawValue: raw), operation)
        }
        for status in [COMPRESSION_STATUS_OK, COMPRESSION_STATUS_END, COMPRESSION_STATUS_ERROR] {
            let raw: Int32 = status.rawValue
            XCTAssertEqual(compression_status(raw), status)
            XCTAssertEqual(compression_status(rawValue: raw), status)
        }
        let finalize: UInt32 = COMPRESSION_STREAM_FINALIZE.rawValue
        XCTAssertEqual(compression_stream_flags(finalize), COMPRESSION_STREAM_FINALIZE)
        XCTAssertEqual(compression_stream_flags(rawValue: finalize), COMPRESSION_STREAM_FINALIZE)
    }

    func testBufferCallsTakeArraysAndRoundTrip() {
        var encoded = [UInt8](repeating: 0, count: payload.count + 4_096)
        let scratch = UnsafeMutableRawPointer.allocate(
            byteCount: max(compression_encode_scratch_buffer_size(COMPRESSION_LZFSE),
                           compression_decode_scratch_buffer_size(COMPRESSION_LZFSE), 1),
            alignment: 16)
        defer { scratch.deallocate() }
        let encodedCount = compression_encode_buffer(
            &encoded, encoded.count, payload, payload.count, scratch, COMPRESSION_LZFSE)
        XCTAssertGreaterThan(encodedCount, 0)
        var decoded = [UInt8](repeating: 0, count: payload.count)
        let decodedCount = compression_decode_buffer(
            &decoded, decoded.count, encoded, encodedCount, scratch, COMPRESSION_LZFSE)
        XCTAssertEqual(decodedCount, payload.count)
        XCTAssertEqual(decoded, payload)
    }

    func testStreamCallsRoundTrip() {
        let encoded = runStream(COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB, input: payload)
        XCTAssertNotNil(encoded)
        let decoded = encoded.flatMap { runStream(COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB, input: $0) }
        XCTAssertEqual(decoded, payload)
    }

    func testFiltersRoundTripThroughEveryAlgorithmCase() throws {
        let cases: Algorithm.AllCases = Algorithm.allCases
        for algorithm in cases where algorithm != .lzbitmap {
            let raw: Algorithm.RawValue = algorithm.rawValue
            XCTAssertEqual(Algorithm(rawValue: raw), algorithm)

            var compressed = Data()
            let output = try OutputFilter(.compress, using: algorithm) { (chunk: Data?) in
                if let chunk { compressed.append(chunk) }
            }
            try output.write(payload)
            try output.finalize()

            var offset = 0
            let source = compressed
            let input = try InputFilter<Data>(.decompress, using: algorithm, bufferCapacity: 1_024) { (count: Int) -> Data? in
                let chunk = source.subdata(in: offset..<min(offset + count, source.count))
                offset += chunk.count
                return chunk
            }
            var decompressed = Data()
            while let chunk = try input.readData(ofLength: 3_000) { decompressed.append(chunk) }
            XCTAssertEqual(Array(decompressed), payload, "algorithm \(raw.rawValue)")
        }
        let operationRaw: FilterOperation.RawValue = FilterOperation.decompress.rawValue
        XCTAssertEqual(FilterOperation(rawValue: operationRaw), .decompress)
        XCTAssertEqual(Set([FilterOperation.compress, .decompress, .compress]).count, 2)
    }

    func testRefusedFilterThrowsFilterError() {
        XCTAssertThrowsError(try OutputFilter(.compress, using: .lzbitmap) { (_: Data?) in }) { error in
            XCTAssertEqual(error as? FilterError, .invalidState)
        }
    }

    /// Runs one stream over `input` in the allocate, init, process, destroy shape.
    private func runStream(
        _ operation: compression_stream_operation, _ algorithm: compression_algorithm, input: [UInt8]
    ) -> [UInt8]? {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, operation, algorithm) != COMPRESSION_STATUS_ERROR else { return nil }
        defer { compression_stream_destroy(stream) }

        let capacity = 4_096
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { destination.deallocate() }
        var output: [UInt8] = []
        return input.withUnsafeBufferPointer { source -> [UInt8]? in
            guard let base = source.baseAddress else { return nil }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = source.count
            stream.pointee.dst_ptr = destination
            stream.pointee.dst_size = capacity
            let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
            while true {
                let status = compression_stream_process(stream, flags)
                switch status {
                case COMPRESSION_STATUS_OK, COMPRESSION_STATUS_END:
                    output.append(contentsOf: UnsafeBufferPointer(start: destination, count: capacity - stream.pointee.dst_size))
                    stream.pointee.dst_ptr = destination
                    stream.pointee.dst_size = capacity
                    if status == COMPRESSION_STATUS_END { return output }
                default:
                    return nil
                }
            }
        }
    }
}
