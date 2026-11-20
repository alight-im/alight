import Compression
import Foundation
import XCTest

@testable import KCompression

/// LZMA headers can ask for a dictionary of up to 4 GiB: an all-ones .lzma dictionary size or LZMA2
/// property 40. The platform's liblzma `malloc`s it, which only reserves address space, and turns a
/// failed allocation into `LZMA_MEM_ERROR`. The port must do the same: decode such streams like the
/// platform while committing only the pages it touches, and fail, not trap, when the allocation is
/// refused.
final class LZMADictionaryAllocationTests: XCTestCase {
    /// A small .lzma stream whose header declares a 4 GiB (all ones) dictionary.
    private static let hugeDictionaryStream: [UInt8]? = {
        let input = Array("a modest input that needs no large dictionary ".utf8) + Array(repeating: 0x41, count: 3_000)
        guard
            var stream = SystemLZMAStreamFixtures.variants(of: input, includingFilters: false)
                .first(where: { $0.0 == "alone-unknown-size" })?.1
        else { return nil }
        for index in 1...4 { stream[index] = 0xFF }
        return stream
    }()

    private static func decodeOneCall(_ stream: [UInt8], apple: Bool) -> (status: Int32, consumed: Int, output: [UInt8]) {
        var output = [UInt8](repeating: 0, count: 1 << 16)
        let capacity = output.count
        return stream.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                if apple {
                    var s = Compression.compression_stream(
                        dst_ptr: destination.baseAddress!, dst_size: capacity, src_ptr: source.baseAddress!,
                        src_size: stream.count, state: nil)
                    _ = Compression.compression_stream_init(&s, COMPRESSION_STREAM_DECODE, Compression.COMPRESSION_LZMA)
                    defer { Compression.compression_stream_destroy(&s) }
                    let status = Compression.compression_stream_process(
                        &s, Int32(bitPattern: Compression.COMPRESSION_STREAM_FINALIZE.rawValue))
                    return (status.rawValue, stream.count - s.src_size, Array(destination.prefix(capacity - s.dst_size)))
                }
                var s = KCompression.compression_stream(
                    dst_ptr: destination.baseAddress!, dst_size: capacity, src_ptr: source.baseAddress!,
                    src_size: stream.count, state: nil)
                _ = KCompression.compression_stream_init(
                    &s, KCompression.COMPRESSION_STREAM_DECODE, KCompression.COMPRESSION_LZMA)
                defer { _ = KCompression.compression_stream_destroy(&s) }
                let status = KCompression.compression_stream_process(
                    &s, Int32(bitPattern: KCompression.COMPRESSION_STREAM_FINALIZE.rawValue))
                return (status.rawValue, stream.count - s.src_size, Array(destination.prefix(capacity - s.dst_size)))
            }
        }
    }

    func testHugeDictionaryIsReservedAndDecodesLikeThePlatform() throws {
        let stream = try XCTUnwrap(Self.hugeDictionaryStream, "the system liblzma is needed to build the stream")
        let theirs = Self.decodeOneCall(stream, apple: true)
        let ours = Self.decodeOneCall(stream, apple: false)
        XCTAssertEqual(theirs.status, 1, "the platform decodes a 4 GiB-dictionary stream")
        XCTAssertEqual(ours.status, theirs.status)
        XCTAssertEqual(ours.consumed, theirs.consumed)
        XCTAssertEqual(ours.output, theirs.output)
    }

    func testRefusedDictionaryAllocationFailsTheStream() throws {
        let stream = try XCTUnwrap(Self.hugeDictionaryStream, "the system liblzma is needed to build the stream")
        let result = LZMADictionaryDecoder.$allocationLimit.withValue(1 << 30) {
            Self.decodeOneCall(stream, apple: false)
        }
        // liblzma fails in `SEQ_CODER_INIT`, after the 13-byte header, with `LZMA_MEM_ERROR`.
        XCTAssertEqual(result.status, KCompression.COMPRESSION_STATUS_ERROR.rawValue)
        XCTAssertEqual(result.consumed, 13)
        XCTAssertEqual(result.output, [])
    }
}
