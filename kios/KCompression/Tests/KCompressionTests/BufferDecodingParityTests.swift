import Compression
import Foundation
import XCTest

@testable import KCompression

/// Parity of `compression_decode_buffer` with the platform: for every algorithm value the platform
/// decodes, valid, truncated, corrupted and trailing-data inputs are decoded into tight and generous
/// destinations, and the result and the bytes it reports (`dst[0..<result]`) must match. Bytes past
/// the result are scratch: the platform's wide copies and failed decodes leave unspecified data
/// there, so they are counted but not required to match.
final class BufferDecodingParityTests: XCTestCase {
    /// Buffer-decode algorithm values by family. LZRAVEN accepts every value 0xD00-0xDFF; three stand
    /// for the range.
    static let allAlgorithms: [(family: String, value: UInt32)] = {
        func family(_ name: String, _ values: [UInt32]) -> [(family: String, value: UInt32)] {
            values.map { (name, $0) }
        }
        let parts: [[(family: String, value: UInt32)]] = [
            family("lz4", [0x100]), family("lz4raw", [0x101]),
            family("zlib", Array(0x200...0x209)), family("zlibwrapped", Array(0x500...0x509)),
            family("lzma", [0x306]), family("lzx", [0x407]),
            family("lzbitmapfast", Array(0x600...0x602)), family("lzbitmap", Array(0x700...0x702)),
            family("lzfse", [0x801, 0x802, 0x891, 0x8A1]), family("lzvn", [0x900, 0x901]),
            family("lz24", [0xA01, 0xA02, 0xA10, 0xA1F]), family("brotli", Array(0xB00...0xB09)),
            family("lznt1", [0xC00]), family("lz77", [0xC10]), family("lz77huffman", [0xC20]),
            family("lzraven", [0xD00, 0xD01, 0xDFF]), family("lzmesh", [0xE00, 0xE01, 0xE05, 0xE09]),
        ]
        return parts.flatMap { $0 }
    }()

    /// `BUFFER_PARITY_FAMILIES` (comma-separated, e.g. `lzfse,zlib`) narrows a run to those families.
    static let algorithms: [(family: String, value: UInt32)] = {
        guard let selected = ProcessInfo.processInfo.environment["BUFFER_PARITY_FAMILIES"]?.split(separator: ",")
        else { return allAlgorithms }
        return allAlgorithms.filter { selected.contains(Substring($0.family)) }
    }()

    /// Families whose buffer decoders must match on every input.
    static let verifiedFamilies: Set<String> = Set(allAlgorithms.map(\.family))

    static let samples: [(String, [UInt8])] = {
        let structured = StreamDecodingChunkingParityTests.samples.first { $0.0 == "structured300000" }!.1
        let binary = FileManager.default.contents(atPath: "/bin/ls").map { [UInt8]($0.prefix(100_000)) } ?? []
        return StreamDecodingChunkingParityTests.samples.filter {
            ["empty", "one", "words100", "words5000", "random20000"].contains($0.0)
        } + [("structured100000", Array(structured.prefix(100_000))), ("binary", binary)]
    }()

    struct Outcome: Equatable {
        let result: Int
        let destination: [UInt8]
    }

    static func encode(_ input: [UInt8], algorithm: UInt32) -> [UInt8]? {
        let capacity = input.count * 2 + 4_096
        var output = [UInt8](repeating: 0, count: capacity)
        let count = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                Compression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress ?? UnsafePointer(destination.baseAddress!),
                    input.count, nil, Compression.compression_algorithm(rawValue: algorithm))
            }
        }
        return count > 0 ? Array(output.prefix(count)) : nil
    }

    /// The streams to decode, with their decoded sizes: the samples encoded by the platform, or for
    /// LZX (0x407), which the platform only decodes, streams from an LZX encoder kept as fixtures
    /// named `<description>.<decoded size>.lzx`.
    static func encodedSamples(_ algorithm: UInt32) -> [(name: String, decodedCount: Int, encoded: [UInt8])] {
        guard algorithm == 0x407 else {
            return samples.compactMap { name, sample in
                encode(sample, algorithm: algorithm).map { (name, sample.count, $0) }
            }
        }
        let directory = Bundle.module.url(forResource: "Fixtures/LZX", withExtension: nil)!
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            XCTFail("cannot list the LZX fixtures in \(directory.path): \(error)")
            return []
        }
        return files.filter { $0.pathExtension == "lzx" }.sorted { $0.path < $1.path }.compactMap { url in
            let stem = url.deletingPathExtension()
            guard let size = Int(stem.pathExtension), let data = FileManager.default.contents(atPath: url.path) else {
                return nil
            }
            return (stem.deletingPathExtension().lastPathComponent, size, [UInt8](data))
        }
    }

    /// Decodes into a destination of `capacity` bytes prefilled with a pattern, so bytes written past
    /// the reported result are compared too.
    ///
    /// The destination follows 512 KiB of readable memory: on damaged input the platform's 0x8A1
    /// decoder reads up to about 262 KiB before the destination.
    static func decode(_ input: [UInt8], capacity: Int, algorithm: UInt32, apple: Bool) -> Outcome {
        let guardBytes = 1 << 19
        var memory = [UInt8](repeating: 0, count: guardBytes) + (0..<Swift.max(capacity, 1)).map {
            UInt8(truncatingIfNeeded: $0 &* 37 &+ 11)
        }
        let padded = input + [0]
        // LZBITMAP keeps per-row state in its scratch buffer, and damaged mode sections read state
        // no block wrote: the platform gets a zeroed scratch, the state the port starts from,
        // instead of uninitialized memory.
        var scratch = [UInt8](
            repeating: 0,
            count: (0x700...0x702).contains(algorithm)
                ? Compression.compression_decode_scratch_buffer_size(Compression.compression_algorithm(rawValue: algorithm))
                : 0)
        let result = padded.withUnsafeBufferPointer { source in
            memory.withUnsafeMutableBufferPointer { buffer in
                let destination = buffer.baseAddress! + guardBytes
                return apple
                    ? scratch.withUnsafeMutableBytes { scratch in
                        Compression.compression_decode_buffer(
                            destination, capacity, source.baseAddress!, input.count,
                            scratch.isEmpty ? nil : scratch.baseAddress,
                            Compression.compression_algorithm(rawValue: algorithm))
                    }
                    : KCompression.compression_decode_buffer(
                        destination, capacity, source.baseAddress!, input.count, nil,
                        KCompression.compression_algorithm(rawValue: algorithm))
            }
        }
        return Outcome(result: result, destination: Array(memory[guardBytes..<(guardBytes + capacity)]))
    }

    /// The damaged forms of `encoded`: truncated at several points, one byte corrupted early, midway,
    /// late and at seeded positions, and with bytes trailing the stream.
    static func inputs(_ encoded: [UInt8], seed: inout UInt64) -> [(String, [UInt8])] {
        func next() -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33)
        }
        var variants: [(String, [UInt8])] = [("valid", encoded)]
        for (label, count) in [("1", 1), ("third", encoded.count / 3), ("2/3", encoded.count * 2 / 3), ("-1", encoded.count - 1)]
        where count >= 0 && count < encoded.count {
            variants.append(("truncated-\(label)", Array(encoded.prefix(count))))
        }
        if !encoded.isEmpty {
            var positions = [0, Swift.min(5, encoded.count - 1), encoded.count / 2, encoded.count * 7 / 8, encoded.count - 1]
            for _ in 0..<12 { positions.append(next() % encoded.count) }
            for position in positions {
                var corrupted = encoded
                corrupted[position] ^= UInt8(truncatingIfNeeded: next() % 255 + 1)
                variants.append(("corrupted-\(position)", corrupted))
            }
        }
        variants.append(("trailing", encoded + [0x01, 0x02, 0x03, 0x00, 0xFF]))
        variants.append(("trailing-zeros", encoded + [UInt8](repeating: 0, count: 64)))
        return variants
    }

    /// Destination sizes around the decoded size: none to spare, one short, half, tiny and generous.
    static func capacities(decodedCount: Int) -> [Int] {
        Array(Set([decodedCount, decodedCount - 1, decodedCount / 2, 1, 16, decodedCount + 1, decodedCount * 2 + 4_096]))
            .filter { $0 > 0 }.sorted()
    }

    /// Whether decoding `input` makes the platform read memory it leaves uninitialized, so its
    /// result does not follow from the input: damaged DEFLATE streams that reach a table entry the
    /// platform never wrote, 0x8A1 matches that reach before the destination, and LZX chunk tables
    /// that point past the source.
    static func readsUndefinedPlatformMemory(_ input: [UInt8], capacity: Int, family: String, algorithm: UInt32) -> Bool {
        if algorithm == 0x407 {
            // An inconsistent chunk table sends the platform's decoder past the end of the source.
            var destination = [UInt8](repeating: 0, count: capacity)
            return (input + [0]).withUnsafeBufferPointer { source in
                destination.withUnsafeMutableBufferPointer { buffer in
                    LZXBufferDecoder.decodeReportingReadsOutsideSource(
                        source.baseAddress!, count: input.count, into: buffer.baseAddress!, capacity: capacity
                    ).readOutsideSource
                }
            }
        }
        if algorithm == 0x8A1 {
            // A match reaching before the destination reads memory outside the call's buffers.
            var destination = [UInt8](repeating: 0, count: capacity)
            return (input + [0]).withUnsafeBufferPointer { source in
                destination.withUnsafeMutableBufferPointer { buffer in
                    LZFSEIBootBufferDecoder.decodeReportingUndefinedReads(
                        source.baseAddress!, count: input.count, into: buffer.baseAddress!, capacity: capacity
                    ).readBeforeDestination
                }
            }
        }
        guard family == "zlib" || family == "zlibwrapped" else { return false }
        var destination = [UInt8](repeating: 0, count: capacity)
        return (input + [0]).withUnsafeBufferPointer { source in
            destination.withUnsafeMutableBufferPointer { buffer in
                ZlibStreamDecoder.decodeBuffer(
                    source.baseAddress!, count: input.count, into: buffer.baseAddress!, capacity: capacity,
                    wrapped: family == "zlibwrapped"
                ).readUndefinedTableEntry
            }
        }
    }

    func testBufferDecodingMatchesPlatform() {
        var failures = [String]()
        for (family, algorithm) in Self.algorithms {
            var seed = UInt64(algorithm) &* 0x9E37_79B9
            var exact = 0
            var identicalBuffers = 0
            var undetermined = 0
            var total = 0
            var differences = [String]()
            for (name, decodedCount, encoded) in Self.encodedSamples(algorithm) {
                for (label, input) in Self.inputs(encoded, seed: &seed) {
                    for capacity in Self.capacities(decodedCount: decodedCount) {
                        if Self.readsUndefinedPlatformMemory(input, capacity: capacity, family: family, algorithm: algorithm) {
                            undetermined += 1
                            continue
                        }
                        total += 1
                        let theirs = Self.decode(input, capacity: capacity, algorithm: algorithm, apple: true)
                        let ours = Self.decode(input, capacity: capacity, algorithm: algorithm, apple: false)
                        if ours == theirs { identicalBuffers += 1 }
                        if ours.result == theirs.result
                            && ours.destination.prefix(ours.result) == theirs.destination.prefix(theirs.result)
                        {
                            exact += 1
                        } else {
                            let firstDifference = zip(ours.destination, theirs.destination).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? -1
                            differences.append(
                                "\(name) \(label) capacity \(capacity): platform \(theirs.result), ours \(ours.result), first byte difference \(firstDifference)")
                        }
                    }
                }
            }
            let summary =
                "BUFFER DECODE \(family)-\(String(algorithm, radix: 16)): \(exact)/\(total) exact, \(identicalBuffers) with identical destination buffers, \(undetermined) undetermined"
            print("\(summary); \(differences.prefix(6).joined(separator: "; "))")
            if Self.verifiedFamilies.contains(family), exact != total {
                failures.append("\(summary)\n" + differences.prefix(20).joined(separator: "\n"))
            }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// An .xz stream whose LZMA2 dictionary property is 40 (4 GiB) decodes like the platform: its
    /// own decoder needs no dictionary, and liblzma's would only reserve one.
    func testHugeLZMA2DictionaryBufferDecodeMatchesThePlatform() {
        // An .xz stream whose LZMA2 dictionary property is 40 (4 GiB), with its block header's CRC fixed.
        var encoded = [UInt8](repeating: 0, count: 4_096)
        let input = [UInt8](repeating: 0x42, count: 1_000)
        let count = input.withUnsafeBufferPointer { source in
            encoded.withUnsafeMutableBufferPointer { destination in
                Compression.compression_encode_buffer(
                    destination.baseAddress!, destination.count, source.baseAddress!, source.count, nil,
                    Compression.COMPRESSION_LZMA)
            }
        }
        XCTAssertGreaterThan(count, 0)
        var stream = Array(encoded.prefix(count))
        // Block header at offset 12: size byte, flags, sizes, then filter 0x21, property size 1, property.
        let headerSize = (Int(stream[12]) + 1) * 4
        guard let propertyIndex = (12..<(12 + headerSize - 5)).first(where: { stream[$0] == 0x21 && stream[$0 + 1] == 0x01 })
        else { return XCTFail("no LZMA2 filter flags in the block header") }
        stream[propertyIndex + 2] = 40
        let crc = stream[12..<(12 + headerSize - 4)].withContiguousStorageIfAvailable { XZCRC32.checksum(UnsafeBufferPointer(rebasing: $0[...])) }!
        withUnsafeBytes(of: crc.littleEndian) { stream.replaceSubrange((12 + headerSize - 4)..<(12 + headerSize), with: $0) }

        func decode(apple: Bool) -> Int {
            var output = [UInt8](repeating: 0, count: 2_000)
            return stream.withUnsafeBufferPointer { source in
                output.withUnsafeMutableBufferPointer { destination in
                    apple
                        ? Compression.compression_decode_buffer(
                            destination.baseAddress!, destination.count, source.baseAddress!, source.count, nil,
                            Compression.COMPRESSION_LZMA)
                        : KCompression.compression_decode_buffer(
                            destination.baseAddress!, destination.count, source.baseAddress!, source.count, nil,
                            KCompression.COMPRESSION_LZMA)
                }
            }
        }
        XCTAssertEqual(decode(apple: false), decode(apple: true), "a 4 GiB LZMA2 dictionary decodes like the platform")
    }

    /// The scratch sizes match the platform's for every 16-bit algorithm value and just past it.
    /// KCompression reports the 27 release's sizes; on an earlier host the four ranges whose sizes
    /// changed in 27 are left out, and every other value is still compared.
    func testScratchBufferSizesMatchPlatform() {
        let hostReportsCurrentSizes = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        let changedIn27: [ClosedRange<UInt32>] = [0x200...0x209, 0x500...0x509, 0x8A1...0x8A1, 0xD00...0xDFF]
        for value in UInt32(0)...0x10000 {
            if !hostReportsCurrentSizes && changedIn27.contains(where: { $0.contains(value) }) { continue }
            XCTAssertEqual(
                KCompression.compression_encode_scratch_buffer_size(KCompression.compression_algorithm(rawValue: value)),
                Compression.compression_encode_scratch_buffer_size(Compression.compression_algorithm(rawValue: value)),
                "encode scratch \(String(value, radix: 16))")
            XCTAssertEqual(
                KCompression.compression_decode_scratch_buffer_size(KCompression.compression_algorithm(rawValue: value)),
                Compression.compression_decode_scratch_buffer_size(Compression.compression_algorithm(rawValue: value)),
                "decode scratch \(String(value, radix: 16))")
        }
    }
}
