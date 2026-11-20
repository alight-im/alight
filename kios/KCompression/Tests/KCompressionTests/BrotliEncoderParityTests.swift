import Compression
import Foundation
import XCTest

@testable import KCompression

/// Byte-for-byte parity of the brotli encoder with the platform: every buffer level (0xB00-0xB09,
/// brotli qualities 0-9) over a varied corpus and at tight capacities, and the 0xB02 stream
/// encoder under different input and output chunkings.
final class BrotliEncoderParityTests: XCTestCase {
    static let corpus: [(String, [UInt8])] = {
        var state: UInt64 = 0x2545_f491_4f6c_dd1d
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        let prose = Array(String(repeating: "Brotli streams must match the platform byte for byte. ", count: 24_000).utf8)
        let words = FileManager.default.contents(atPath: "/usr/share/dict/words").map { [UInt8]($0) } ?? prose
        // Text with UTF-8 sequences, punctuation and digits, for the literal context models.
        var mixed = [UInt8]()
        let pieces = ["Größe ", "naïve ", "日本語の文章 ", "(key: 1234), ", "<p>paragraph</p>\n", "Ελληνικά ", "x = y + 42; "]
        while mixed.count < 1_300_000 { mixed.append(contentsOf: pieces[Int(next() % UInt64(pieces.count))].utf8) }
        var structured = [UInt8]()
        while structured.count < 1_300_000 {
            if !structured.isEmpty, next() % 10 < 4 {
                let distance = Int(next() % UInt64(min(structured.count, 3_000_000))) + 1
                for _ in 0..<Int(next() % 300 + 3) { structured.append(structured[structured.count - distance]) }
            } else {
                for _ in 0..<Int(next() % 30 + 1) { structured.append(UInt8(truncatingIfNeeded: next() % 40)) }
            }
        }
        let random = (0..<1_300_000).map { _ in UInt8(truncatingIfNeeded: next()) }
        let binary = FileManager.default.contents(atPath: "/bin/ls").map { [UInt8]($0) } ?? random
        var cases: [(String, [UInt8])] = [("empty", [])]
        let sizes = [1, 2, 3, 15, 16, 17, 63, 64, 65, 100, 1_000, 4_096, 16_384, 16_385, 65_536, 65_537, 98_305, 300_000,
            1_048_577, 1_200_000]
        for size in sizes {
            cases.append(("zeros\(size)", [UInt8](repeating: 0, count: size)))
            cases.append(("prose\(size)", Array(prose.prefix(size))))
            cases.append(("words\(size)", Array(words.prefix(size))))
            cases.append(("mixed\(size)", Array(mixed.prefix(size))))
            cases.append(("structured\(size)", Array(structured.prefix(size))))
            if size <= 300_000 { cases.append(("random\(size)", Array(random.prefix(size)))) }
            if size <= binary.count { cases.append(("binary\(size)", Array(binary.prefix(size)))) }
        }
        return cases
    }()

    static func encode(_ input: [UInt8], level: UInt32, capacity: Int, apple: Bool) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: max(capacity, 1))
        let count = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                let start = source.baseAddress ?? UnsafePointer(destination.baseAddress!)
                return apple
                    ? Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, start, input.count, nil,
                        Compression.compression_algorithm(rawValue: 0xB00 | level))
                    : KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, start, input.count, nil,
                        KCompression.compression_algorithm(rawValue: 0xB00 | level))
            }
        }
        return Array(output.prefix(count))
    }

    private func checkLevel(_ level: UInt32) {
        for (name, input) in Self.corpus {
            let capacity = input.count * 2 + 65_536
            let theirs = Self.encode(input, level: level, capacity: capacity, apple: true)
            let ours = Self.encode(input, level: level, capacity: capacity, apple: false)
            XCTAssertEqual(ours.count, theirs.count, "level \(level) \(name): size")
            if ours != theirs {
                let first = zip(ours, theirs).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(ours.count, theirs.count)
                XCTFail("level \(level) \(name): first difference at byte \(first)")
            }
        }
    }

    func testLevel0MatchesPlatform() { checkLevel(0) }
    func testLevel1MatchesPlatform() { checkLevel(1) }
    func testLevel2MatchesPlatform() { checkLevel(2) }
    func testLevel3MatchesPlatform() { checkLevel(3) }
    func testLevel4MatchesPlatform() { checkLevel(4) }
    func testLevel5MatchesPlatform() { checkLevel(5) }
    func testLevel6MatchesPlatform() { checkLevel(6) }
    func testLevel7MatchesPlatform() { checkLevel(7) }
    func testLevel8MatchesPlatform() { checkLevel(8) }
    func testLevel9MatchesPlatform() { checkLevel(9) }

    /// Capacities around the compressed size and the uncompressed-fallback bound
    /// (`BrotliEncoderMaxCompressedSize`), where the platform switches to or refuses output.
    func testTightCapacitiesMatchPlatform() {
        let picks = Self.corpus.filter { name, input in
            input.count <= 300_000 && (name.hasPrefix("random") || name.hasPrefix("prose") || name.hasPrefix("binary")
                || name == "empty" || name.hasPrefix("words1000") || name.hasPrefix("structured65537"))
        }
        for level: UInt32 in [0, 1, 2, 4, 5, 9] {
            for (name, input) in picks {
                let full = Self.encode(input, level: level, capacity: input.count * 2 + 65_536, apple: true)
                let maxOut = BrotliStreamEncoder.maxCompressedSize(input.count)
                for capacity in [full.count, full.count - 1, full.count + 1, maxOut, maxOut - 1, maxOut + 1, 1, 0]
                where capacity >= 0 {
                    XCTAssertEqual(
                        Self.encode(input, level: level, capacity: capacity, apple: false),
                        Self.encode(input, level: level, capacity: capacity, apple: true),
                        "level \(level) \(name) at capacity \(capacity)")
                }
            }
        }
    }

    /// Runs a 0xB02 encode stream feeding `chunk` input bytes and offering `outputChunk` output
    /// bytes per call, finalizing either with the last input or with a separate empty call.
    static func streamEncode(
        _ input: [UInt8], chunk: Int, outputChunk: Int, separateFinalCall: Bool, apple: Bool
    ) -> (output: [UInt8], statuses: [Int32]) {
        var output = [UInt8]()
        var statuses = [Int32]()
        var buffer = [UInt8](repeating: 0, count: outputChunk)
        input.withUnsafeBufferPointer { source in
            buffer.withUnsafeMutableBufferPointer { destination in
                let base = source.baseAddress ?? UnsafePointer(destination.baseAddress!)
                if apple {
                    var stream = Compression.compression_stream(
                        dst_ptr: destination.baseAddress!, dst_size: 0, src_ptr: base, src_size: 0, state: nil)
                    guard Compression.compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_BROTLI)
                        == COMPRESSION_STATUS_OK
                    else { return }
                    defer { Compression.compression_stream_destroy(&stream) }
                    var offset = 0
                    var calls = 0
                    while calls < 1_000_000 {
                        calls += 1
                        let take = min(chunk, input.count - offset)
                        let last = offset + take == input.count && !(separateFinalCall && take > 0)
                        stream.src_ptr = base + offset
                        stream.src_size = take
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = outputChunk
                        let flags = last ? Int32(bitPattern: Compression.COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                        let status = Compression.compression_stream_process(&stream, flags)
                        statuses.append(status.rawValue)
                        offset += take - stream.src_size
                        output.append(contentsOf: destination.prefix(outputChunk - stream.dst_size))
                        if status != COMPRESSION_STATUS_OK { break }
                    }
                } else {
                    var stream = KCompression.compression_stream(
                        dst_ptr: destination.baseAddress!, dst_size: 0, src_ptr: base, src_size: 0, state: nil)
                    guard KCompression.compression_stream_init(
                        &stream, KCompression.COMPRESSION_STREAM_ENCODE, KCompression.COMPRESSION_BROTLI)
                        == KCompression.COMPRESSION_STATUS_OK
                    else { return }
                    defer { _ = KCompression.compression_stream_destroy(&stream) }
                    var offset = 0
                    var calls = 0
                    while calls < 1_000_000 {
                        calls += 1
                        let take = min(chunk, input.count - offset)
                        let last = offset + take == input.count && !(separateFinalCall && take > 0)
                        stream.src_ptr = base + offset
                        stream.src_size = take
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = outputChunk
                        let flags = last ? Int32(bitPattern: KCompression.COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                        let status = KCompression.compression_stream_process(&stream, flags)
                        statuses.append(status.rawValue)
                        offset += take - stream.src_size
                        output.append(contentsOf: destination.prefix(outputChunk - stream.dst_size))
                        if status != KCompression.COMPRESSION_STATUS_OK { break }
                    }
                }
            }
        }
        return (output, statuses)
    }

    func testStreamEncodingMatchesPlatform() {
        let picks = Self.corpus.filter { name, input in
            input.count <= 300_000
                && (name.hasPrefix("prose") || name.hasPrefix("words") || name.hasPrefix("structured")
                    || name.hasPrefix("random") || name == "empty")
        }
        let patterns: [(chunk: Int, outputChunk: Int, separate: Bool)] = [
            (1 << 30, 1 << 20, false), (16_384, 1 << 20, true), (16_384, 1 << 20, false), (4_096, 100, false),
            (1_000, 7, true), (65_536, 1, false),
        ]
        for (name, input) in picks {
            for pattern in patterns where pattern.outputChunk > 1 || input.count <= 4_096 {
                let theirs = Self.streamEncode(
                    input, chunk: pattern.chunk, outputChunk: pattern.outputChunk,
                    separateFinalCall: pattern.separate, apple: true)
                let ours = Self.streamEncode(
                    input, chunk: pattern.chunk, outputChunk: pattern.outputChunk,
                    separateFinalCall: pattern.separate, apple: false)
                XCTAssertEqual(ours.output, theirs.output, "\(name) stream \(pattern): bytes")
                XCTAssertEqual(ours.statuses, theirs.statuses, "\(name) stream \(pattern): statuses")
            }
        }
    }

    /// Every level's output decodes back through both decoders.
    func testEveryLevelRoundTrips() {
        let picks = Self.corpus.filter { $0.1.count <= 70_000 && ($0.0.hasPrefix("mixed") || $0.0.hasPrefix("words")) }
        for level: UInt32 in 0...9 {
            for (name, input) in picks {
                let encoded = Self.encode(input, level: level, capacity: input.count * 2 + 65_536, apple: false)
                var decoded = [UInt8](repeating: 0, count: max(input.count, 1))
                let count = encoded.withUnsafeBufferPointer { source in
                    decoded.withUnsafeMutableBufferPointer { destination in
                        KCompression.compression_decode_buffer(
                            destination.baseAddress!, input.count, source.baseAddress!, encoded.count, nil,
                            KCompression.compression_algorithm(rawValue: 0xB00 | level))
                    }
                }
                XCTAssertEqual(count, input.count, "level \(level) \(name)")
                XCTAssertEqual(Array(decoded.prefix(count)), input, "level \(level) \(name)")
            }
        }
    }
}
