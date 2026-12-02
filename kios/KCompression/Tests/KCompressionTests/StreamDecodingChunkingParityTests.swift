import Compression
import Foundation
import XCTest

@testable import KCompression

/// Call-for-call parity of stream decoding with the platform: for every stream-capable family,
/// valid, truncated and corrupted streams are fed in different input and output chunk sizes, and
/// each call's consumed bytes, produced bytes and status must match, as must the output.
final class StreamDecodingChunkingParityTests: XCTestCase {
    /// Stream algorithm values the platform accepts for decoding, by family.
    /// `STREAM_PARITY_FAMILIES` (comma-separated, e.g. `lzma,zlib`) narrows a run to those families.
    static let streamAlgorithms: [(family: String, value: UInt32)] = {
        let all: [(family: String, value: UInt32)] = [
            ("lz4", 0x100), ("zlib", 0x205), ("lzma", 0x306), ("lzfse", 0x801), ("lzfse", 0x802), ("lzfse", 0x891),
            ("lzvn", 0x900), ("lzvn", 0x901), ("brotli", 0xB02),
        ]
        guard let selected = ProcessInfo.processInfo.environment["STREAM_PARITY_FAMILIES"]?.split(separator: ",")
        else { return all }
        return all.filter { selected.contains(Substring($0.family)) }
    }()

    /// Families whose stream decoders are complete and must match on every call.
    static let verifiedFamilies: Set<String> = ["brotli", "lz4", "lzfse", "lzma", "lzvn", "zlib"]

    struct Call: Equatable, CustomStringConvertible {
        let consumed: Int
        let produced: Int
        let status: Int32
        var description: String { "\(consumed)/\(produced)/\(status)" }
    }

    static let samples: [(String, [UInt8])] = {
        var state: UInt64 = 0x1234_5678_9abc_def1
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        let words = FileManager.default.contents(atPath: "/usr/share/dict/words").map { [UInt8]($0) } ?? []
        var structured = [UInt8]()
        while structured.count < 1_300_000 {
            if !structured.isEmpty, next() % 10 < 4 {
                let distance = Int(next() % UInt64(min(structured.count, 50_000))) + 1
                for _ in 0..<Int(next() % 200 + 3) { structured.append(structured[structured.count - distance]) }
            } else {
                for _ in 0..<Int(next() % 30 + 1) { structured.append(UInt8(truncatingIfNeeded: next() % 50)) }
            }
        }
        let random = (0..<20_000).map { _ in UInt8(truncatingIfNeeded: next()) }
        return [
            ("empty", []), ("one", [0x41]), ("words100", Array(words.prefix(100))),
            ("words5000", Array(words.prefix(5_000))), ("random20000", random),
            ("structured300000", Array(structured.prefix(300_000))),
            // Larger than the LZFSE stream buffers, so slow draining fills them mid-block.
            ("structured1300000", structured),
        ]
    }()

    static func encodedVariants(_ algorithm: UInt32) -> [(String, [UInt8])] {
        var variants = [(String, [UInt8])]()
        for (name, input) in samples {
            let capacity = input.count * 2 + 4_096
            var output = [UInt8](repeating: 0, count: capacity)
            let count = input.withUnsafeBufferPointer { source in
                output.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress ?? UnsafePointer(destination.baseAddress!),
                        input.count, nil, Compression.compression_algorithm(rawValue: algorithm))
                }
            }
            guard count > 0 else { continue }
            let encoded = Array(output.prefix(count))
            variants += damagedVariants(name, encoded)
            if let streamed = streamEncoded(input, algorithm: algorithm), streamed != encoded {
                variants.append(("\(name)-stream-encoded", streamed))
            }
        }
        if algorithm == 0x306 {
            // The other formats and filters liblzma's auto decoder accepts.
            let binary = FileManager.default.contents(atPath: "/bin/ls").map { [UInt8]($0.prefix(150_000)) } ?? []
            let inputs = samples.filter { ["empty", "one", "words5000", "structured300000"].contains($0.0) } + [("binary", binary)]
            for (name, input) in inputs {
                let includingFilters = name == "words5000" || name == "binary"
                for (format, encoded) in SystemLZMAStreamFixtures.variants(of: input, includingFilters: includingFilters) {
                    variants += damagedVariants("\(name)-\(format)", encoded)
                }
            }
        }
        return variants
    }

    /// `encoded` itself, then truncated, with one byte corrupted early, midway and late, and with
    /// bytes trailing the stream.
    static func damagedVariants(_ name: String, _ encoded: [UInt8]) -> [(String, [UInt8])] {
        var variants = [(name, encoded), ("\(name)-truncated", Array(encoded.prefix(encoded.count * 2 / 3)))]
        if encoded.count > 8 {
            for (label, position) in [("early", 5), ("middle", encoded.count / 2), ("late", encoded.count * 7 / 8)] {
                var corrupted = encoded
                corrupted[position] ^= 0x5A
                variants.append(("\(name)-corrupted-\(label)", corrupted))
            }
            var trailing = encoded
            trailing.append(contentsOf: [0x01, 0x02, 0x03])
            variants.append(("\(name)-trailing", trailing))
        }
        return variants
    }

    /// The platform's stream encoding of `input` fed in 1000-byte pieces, which can shape blocks
    /// differently from the buffer encoder.
    static func streamEncoded(_ input: [UInt8], algorithm: UInt32) -> [UInt8]? {
        var output = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let succeeded = (input + [0]).withUnsafeBufferPointer { source -> Bool in
            buffer.withUnsafeMutableBufferPointer { destination -> Bool in
                var stream = Compression.compression_stream(
                    dst_ptr: destination.baseAddress!, dst_size: 0, src_ptr: source.baseAddress!, src_size: 0, state: nil)
                guard Compression.compression_stream_init(
                    &stream, COMPRESSION_STREAM_ENCODE, Compression.compression_algorithm(rawValue: algorithm))
                    == COMPRESSION_STATUS_OK
                else { return false }
                defer { Compression.compression_stream_destroy(&stream) }
                var offset = 0
                for _ in 0..<100_000 {
                    let take = min(1_000, input.count - offset)
                    stream.src_ptr = source.baseAddress! + offset
                    stream.src_size = take
                    stream.dst_ptr = destination.baseAddress!
                    stream.dst_size = destination.count
                    let last = offset + take == input.count
                    let status = Compression.compression_stream_process(
                        &stream, last ? Int32(bitPattern: Compression.COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                    offset += take - stream.src_size
                    output.append(contentsOf: destination.prefix(destination.count - stream.dst_size))
                    if status == COMPRESSION_STATUS_END { return true }
                    if status != COMPRESSION_STATUS_OK { return false }
                }
                return false
            }
        }
        return succeeded ? output : nil
    }

    /// Decodes `input` in `inputChunk`-byte pieces into `outputChunk`-byte buffers, finalizing with
    /// the last piece, and records every call until the stream ends, fails or stalls.
    static func trace(
        _ input: [UInt8], algorithm: UInt32, inputChunk: Int, outputChunk: Int, apple: Bool
    ) -> (calls: [Call], output: [UInt8], undetermined: Bool) {
        var calls = [Call]()
        var undetermined = false
        var output = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: outputChunk)
        let padded = input + [0]
        padded.withUnsafeBufferPointer { source in
            buffer.withUnsafeMutableBufferPointer { destination in
                let base = source.baseAddress!
                var offset = 0
                var idle = 0
                func step(_ process: (UnsafePointer<UInt8>, Int, Int32) -> (Int, Int, Int32)) -> Bool {
                    let take = min(inputChunk, input.count - offset)
                    let last = offset + take == input.count
                    let flags = last ? Int32(bitPattern: Compression.COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    let (remainingIn, remainingOut, status) = process(base + offset, take, flags)
                    let call = Call(consumed: take - remainingIn, produced: outputChunk - remainingOut, status: status)
                    calls.append(call)
                    offset += call.consumed
                    output.append(contentsOf: destination.prefix(call.produced))
                    if call.consumed == 0 && call.produced == 0 { idle += 1 } else { idle = 0 }
                    return status == 0 && idle < 3 && calls.count < 2_000_000
                }
                if apple {
                    var stream = Compression.compression_stream(
                        dst_ptr: destination.baseAddress!, dst_size: 0, src_ptr: base, src_size: 0, state: nil)
                    guard Compression.compression_stream_init(
                        &stream, COMPRESSION_STREAM_DECODE, Compression.compression_algorithm(rawValue: algorithm))
                        == COMPRESSION_STATUS_OK
                    else { return }
                    defer { Compression.compression_stream_destroy(&stream) }
                    while step({ pointer, count, flags in
                        stream.src_ptr = pointer
                        stream.src_size = count
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = outputChunk
                        let status = Compression.compression_stream_process(&stream, flags)
                        return (stream.src_size, stream.dst_size, status.rawValue)
                    }) {}
                } else {
                    var stream = KCompression.compression_stream(
                        dst_ptr: destination.baseAddress!, dst_size: 0, src_ptr: base, src_size: 0, state: nil)
                    guard KCompression.compression_stream_init(
                        &stream, KCompression.COMPRESSION_STREAM_DECODE,
                        KCompression.compression_algorithm(rawValue: algorithm))
                        == KCompression.COMPRESSION_STATUS_OK
                    else { return }
                    defer { _ = KCompression.compression_stream_destroy(&stream) }
                    while step({ pointer, count, flags in
                        stream.src_ptr = pointer
                        stream.src_size = count
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = outputChunk
                        let status = KCompression.compression_stream_process(&stream, flags)
                        return (stream.src_size, stream.dst_size, status.rawValue)
                    }) {}
                    undetermined = KCompression.compressionStreamReadUndefinedPlatformMemory(&stream)
                }
            }
        }
        return (calls, output, undetermined)
    }

    static let chunkings: [(input: Int, output: Int)] = [
        (1 << 22, 1 << 22), (1, 1 << 20), (1 << 20, 1), (3, 7), (64, 100), (4_096, 65_536), (65_536, 4_096),
    ]

    func testStreamDecodingMatchesPlatformCallForCall() {
        for (family, algorithm) in Self.streamAlgorithms {
            var exact = 0
            var total = 0
            var undetermined = 0
            var differences = [String]()
            for (name, encoded) in Self.encodedVariants(algorithm) {
                for chunking in Self.chunkings {
                    // Byte-at-a-time output over large streams costs minutes without telling more.
                    if encoded.count > 40_000 && (chunking.input < 64 || chunking.output < 100) { continue }
                    if encoded.count > 400_000 && chunking.input < 4_096 && chunking.output < 4_096 { continue }
                    total += 1
                    let theirs = Self.trace(
                        encoded, algorithm: algorithm, inputChunk: chunking.input, outputChunk: chunking.output,
                        apple: true)
                    let ours = Self.trace(
                        encoded, algorithm: algorithm, inputChunk: chunking.input, outputChunk: chunking.output,
                        apple: false)
                    if ours.undetermined {
                        // The platform read uninitialized memory decoding this damaged stream.
                        undetermined += 1
                        total -= 1
                    } else if ours.calls == theirs.calls && ours.output == theirs.output {
                        exact += 1
                    } else {
                        let index = zip(ours.calls, theirs.calls).enumerated().first { $0.element.0 != $0.element.1 }?.offset
                            ?? min(ours.calls.count, theirs.calls.count)
                        let theirsCall = index < theirs.calls.count ? theirs.calls[index].description : "-"
                        let oursCall = index < ours.calls.count ? ours.calls[index].description : "-"
                        differences.append(
                            "\(name) \(chunking.input)/\(chunking.output) call \(index): platform \(theirsCall), ours \(oursCall)")
                    }
                }
            }
            print("STREAM DECODE \(family)-\(String(algorithm, radix: 16)): \(exact)/\(total) exact, \(undetermined) undetermined; \(differences.prefix(4).joined(separator: "; "))")
            if Self.verifiedFamilies.contains(family) {
                XCTAssertEqual(exact, total, "\(family) \(String(algorithm, radix: 16)): \(differences.prefix(20).joined(separator: "\n"))")
            }
        }
    }

    /// Many single-byte corruptions at seeded positions, so every decoder's error paths are
    /// reached at different points of the stream.
    func testCorruptedStreamsMatchPlatform() {
        var seed: UInt64 = 0x5eed_c0de
        func next() -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33)
        }
        for (family, algorithm) in Self.streamAlgorithms where Self.verifiedFamilies.contains(family) {
            let variants = Self.encodedVariants(algorithm)
            for (sample, rounds) in [("words5000", 150), ("structured300000", 40)] {
            guard let encoded = variants.first(where: { $0.0 == sample })?.1 else { continue }
            for _ in 0..<rounds {
                var corrupted = encoded
                let position = next() % corrupted.count
                let mask = UInt8(truncatingIfNeeded: next() % 255 + 1)
                corrupted[position] ^= mask
                for chunking in [(1 << 20, 1 << 20), (7, 64)] {
                    let theirs = Self.trace(
                        corrupted, algorithm: algorithm, inputChunk: chunking.0, outputChunk: chunking.1, apple: true)
                    let ours = Self.trace(
                        corrupted, algorithm: algorithm, inputChunk: chunking.0, outputChunk: chunking.1, apple: false)
                    if ours.undetermined { continue }
                    XCTAssertEqual(ours.calls, theirs.calls, "\(family) \(sample) byte \(position) ^ \(mask), chunks \(chunking)")
                    XCTAssertEqual(ours.output, theirs.output, "\(family) \(sample) byte \(position) ^ \(mask) output, chunks \(chunking)")
                }
            }
            }
        }
    }

    /// Stream initialization succeeds and fails for the same algorithm values as on the platform.
    func testStreamInitializationMatchesPlatform() {
        // Values the platform never streams belong to no stream family.
        let values: [(family: String, value: UInt32)] = [
            ("lz4", 0x100), ("lz4", 0x101), ("none", 0x200), ("zlib", 0x205), ("none", 0x209), ("lzma", 0x306),
            ("none", 0x700), ("none", 0x701), ("none", 0x702), ("lzfse", 0x801), ("lzfse", 0x802), ("lzfse", 0x891),
            ("lzvn", 0x900), ("lzvn", 0x901), ("none", 0xB00), ("brotli", 0xB02), ("none", 0xB05), ("none", 0xD00),
            ("none", 0xD05), ("none", 0xE00), ("none", 0xE05), ("none", 0xFFFF),
        ]
        for (family, value) in values where family == "none" || Self.verifiedFamilies.contains(family) {
            for operation: UInt32 in [0, 1] {
                var theirs = Compression.compression_stream(
                    dst_ptr: UnsafeMutablePointer(bitPattern: 1)!, dst_size: 0, src_ptr: UnsafePointer(bitPattern: 1)!,
                    src_size: 0, state: nil)
                let appleStatus = Compression.compression_stream_init(
                    &theirs, Compression.compression_stream_operation(rawValue: operation),
                    Compression.compression_algorithm(rawValue: value))
                if appleStatus == COMPRESSION_STATUS_OK { Compression.compression_stream_destroy(&theirs) }
                var ours = KCompression.compression_stream(
                    dst_ptr: UnsafeMutablePointer(bitPattern: 1)!, dst_size: 0, src_ptr: UnsafePointer(bitPattern: 1)!,
                    src_size: 0, state: nil)
                let ourStatus = KCompression.compression_stream_init(
                    &ours, KCompression.compression_stream_operation(rawValue: operation),
                    KCompression.compression_algorithm(rawValue: value))
                if ourStatus == KCompression.COMPRESSION_STATUS_OK { _ = KCompression.compression_stream_destroy(&ours) }
                XCTAssertEqual(ourStatus.rawValue, appleStatus.rawValue, "init \(String(value, radix: 16)) operation \(operation)")
            }
        }
    }
}
