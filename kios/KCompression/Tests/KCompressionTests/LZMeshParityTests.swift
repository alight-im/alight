import XCTest

#if canImport(Compression)
import Compression
#endif

@testable import KCompression

final class LZMeshParityTests: XCTestCase {
    private func inputBytes(_ size: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: size)
        for i in 0..<size { bytes[i] = UInt8((i * 37 + i / 13) & 0xff) }
        return bytes
    }

#if canImport(Compression)
    func testAppleDecodesKCompressionEncodedOutput() {
        for size in [1, 100, 4096, 8192, 40_000] {
            let input = inputBytes(size)
            let capacity = size + 64
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, size,
                        nil, KCompression.COMPRESSION_LZMESH)
                }
            }
            var decoded = [UInt8](repeating: 0, count: size)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_decode_buffer(
                        destination.baseAddress!, size, source.baseAddress!, encodedCount,
                        nil, Compression.COMPRESSION_LZMESH)
                }
            }
            XCTAssertEqual(decodedCount, size, "apple decode size at \(size)")
            XCTAssertEqual(decoded, input, "apple decode content at \(size)")
        }
    }
#endif

#if canImport(Compression)
    func testKCompressionDecodesAppleVerbatimStreams() {
        // incompressible input encodes verbatim in the platform implementation
        var random = [UInt8](repeating: 0, count: 4_096)
        arc4random_buf(&random, random.count)
        for (name, input) in [("small", inputBytes(100)), ("random", random)] {
            let capacity = input.count + 64
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, input.count,
                        nil, Compression.COMPRESSION_LZMESH)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "apple encode failed for \(name)")
            var decoded = [UInt8](repeating: 0, count: input.count)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, input.count, source.baseAddress!, encodedCount,
                        nil, KCompression.COMPRESSION_LZMESH)
                }
            }
            XCTAssertEqual(decodedCount, input.count, "kcompression decode size for \(name)")
            XCTAssertEqual(decoded, input, "kcompression decode content for \(name)")
        }
    }
#endif

    func testEmptyInput() {
        var encoded = [UInt8](repeating: 0, count: 16)
        let empty = [UInt8]()
        let encodedCount = empty.withUnsafeBufferPointer { source in
            encoded.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_encode_buffer(
                    destination.baseAddress!, 16, source.baseAddress!, 0,
                    nil, KCompression.COMPRESSION_LZMESH)
            }
        }
        XCTAssertEqual(encodedCount, 1)
        XCTAssertEqual(encoded[0], 0xff)
    }

#if canImport(Compression)
    func testByteExactVerbatimMatch() {
        // incompressible input: kcompression output must match the platform byte for byte
        var random = [UInt8](repeating: 0, count: 2_000)
        arc4random_buf(&random, random.count)
        let capacity = random.count + 64
        var appleEncoded = [UInt8](repeating: 0, count: capacity)
        var kEncoded = [UInt8](repeating: 0, count: capacity)
        let appleCount = random.withUnsafeBufferPointer { source in
            appleEncoded.withUnsafeMutableBufferPointer { destination in
                Compression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, random.count,
                    nil, Compression.COMPRESSION_LZMESH)
            }
        }
        let kCount = random.withUnsafeBufferPointer { source in
            kEncoded.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, random.count,
                    nil, KCompression.COMPRESSION_LZMESH)
            }
        }
        XCTAssertEqual(kCount, appleCount)
        XCTAssertEqual(Array(kEncoded.prefix(kCount)), Array(appleEncoded.prefix(appleCount)))
    }

    /// Inputs that make the platform encoder emit compressed segments: raw,
    /// constant and Huffman-coded sub-streams, recent-distance reuse, long
    /// matches with 32-bit extensions, and multi-segment streams.
    private func compressibleInputs() -> [(String, [UInt8])] {
        var generator = SystemRandomNumberGenerator()
        var cases: [(String, [UInt8])] = [
            ("zeros64", [UInt8](repeating: 0, count: 64)),
            ("zeros70000", [UInt8](repeating: 0, count: 70_000)),
            ("ABCD", Array(String(repeating: "ABCD", count: 100).utf8)),
            ("ramp512", (0..<512).map { UInt8($0 & 0xff) }),
        ]
        let sentence = "the quick brown fox jumps over the lazy dog; pack my box with five dozen liquor jugs. "
        cases.append(("text200k", Array(String(repeating: sentence, count: 2_400).utf8)))
        for alphabet in [2, 17, 200] {
            var bytes = [UInt8]()
            while bytes.count < 150_000 {
                if !bytes.isEmpty, Int.random(in: 0..<10, using: &generator) < 4 {
                    let distance = Int.random(in: 1...bytes.count, using: &generator)
                    for _ in 0..<Int.random(in: 2...300, using: &generator) {
                        bytes.append(bytes[bytes.count - distance])
                    }
                } else {
                    for _ in 0..<Int.random(in: 1...40, using: &generator) {
                        bytes.append(UInt8.random(in: 0..<UInt8(alphabet), using: &generator))
                    }
                }
            }
            cases.append(("lz\(alphabet)", Array(bytes.prefix(150_000))))
        }
        return cases
    }

    private func appleEncoded(_ input: [UInt8]) -> [UInt8] {
        let capacity = input.count + input.count / 2 + 4_096
        var encoded = [UInt8](repeating: 0, count: capacity)
        let count = input.withUnsafeBufferPointer { source in
            encoded.withUnsafeMutableBufferPointer { destination in
                Compression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, input.count,
                    nil, Compression.COMPRESSION_LZMESH)
            }
        }
        return Array(encoded.prefix(count))
    }

    private func decoded(_ stream: [UInt8], capacity: Int, apple: Bool) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: capacity)
        let count = stream.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                apple
                    ? Compression.compression_decode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, stream.count,
                        nil, Compression.COMPRESSION_LZMESH)
                    : KCompression.compression_decode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, stream.count,
                        nil, KCompression.COMPRESSION_LZMESH)
            }
        }
        return Array(output.prefix(count))
    }

    func testKCompressionDecodesAppleCompressedStreams() {
        for (name, input) in compressibleInputs() {
            let stream = appleEncoded(input)
            XCTAssertEqual(stream.first, 1, "apple emits a compressed segment for \(name)")
            XCTAssertEqual(decoded(stream, capacity: input.count, apple: false), input, "decode \(name)")
        }
    }

    func testTruncatedCapacityMatchesApple() {
        for (name, input) in compressibleInputs() {
            let stream = appleEncoded(input)
            for capacity in [1, 2, 17, input.count / 3, input.count - 1, input.count + 100] where capacity > 0 {
                XCTAssertEqual(
                    decoded(stream, capacity: capacity, apple: false),
                    decoded(stream, capacity: capacity, apple: true),
                    "\(name) at capacity \(capacity)")
            }
        }
    }

    func testCorruptedStreamsMatchAppleResultSize() {
        // flipped bytes must never crash, and must agree with the platform on
        // whether decoding succeeds
        let input = Array(String(repeating: "mesh vertex 0.125 0.250 0.500; ", count: 300).utf8)
        let stream = appleEncoded(input)
        var generator = SystemRandomNumberGenerator()
        var agreed = 0
        for _ in 0..<300 {
            var damaged = stream
            damaged[Int.random(in: 0..<damaged.count, using: &generator)] ^= UInt8.random(in: 1...255, using: &generator)
            let ours = decoded(damaged, capacity: input.count, apple: false)
            let theirs = decoded(damaged, capacity: input.count, apple: true)
            if ours == theirs { agreed += 1 }
        }
        XCTAssertEqual(agreed, 300, "agreement on damaged streams")
    }

    func testEncodeIsByteExactWithPlatformAtEveryLevel() {
        var generator = SystemRandomNumberGenerator()
        var inputs = compressibleInputs()
        inputs.append(("random5000", (0..<5_000).map { _ in UInt8.random(in: 0...255, using: &generator) }))
        inputs.append(("one", [0x41]))
        inputs.append(("empty", []))
        for size in [17, 18, 30, 100] { inputs.append(("text\(size)", Array(inputBytes(size)))) }
        for raw: UInt32 in [0xE00, 0xE01, 0xE05, 0xE09] {
            for (name, input) in inputs {
                func encoded(_ capacity: Int, apple: Bool) -> [UInt8] {
                    var output = [UInt8](repeating: 0, count: max(capacity, 1))
                    let count = input.withUnsafeBufferPointer { source in
                        output.withUnsafeMutableBufferPointer { destination in
                            apple
                                ? Compression.compression_encode_buffer(
                                    destination.baseAddress!, capacity, source.baseAddress ?? UnsafePointer(destination.baseAddress!),
                                    input.count, nil, Compression.compression_algorithm(rawValue: raw))
                                : KCompression.compression_encode_buffer(
                                    destination.baseAddress!, capacity, source.baseAddress ?? UnsafePointer(destination.baseAddress!),
                                    input.count, nil, KCompression.compression_algorithm(rawValue: raw))
                        }
                    }
                    return Array(output.prefix(count))
                }
                let full = encoded(input.count * 2 + 4_096, apple: true)
                for capacity in [input.count * 2 + 4_096, full.count, full.count - 1, input.count / 2] where capacity > 0 {
                    XCTAssertEqual(
                        encoded(capacity, apple: false), encoded(capacity, apple: true),
                        "level \(String(raw, radix: 16)) \(name) at capacity \(capacity)")
                }
            }
        }
    }


    func testEveryDamagedByteMatchesApple() {
        // every byte of each stream, flipped eight different ways, must decode
        // exactly as the platform decodes it
        var state: UInt64 = 0x2545_f491_4f6c_dd1d
        let mixed = (0..<6_000).map { index -> UInt8 in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return index % 7 == 0 ? UInt8(truncatingIfNeeded: state >> 40) : UInt8(97 + (state >> 59))
        }
        let inputs: [[UInt8]] = [
            Array(String(repeating: "mesh vertex 0.125 0.250 0.500; ", count: 300).utf8),
            mixed,
            Array(String(repeating: "abcdefghijklmnopqrstuvwxyz0123456789", count: 2).utf8),
        ]
        var disagreements = [String]()
        var cases = 0
        for (number, input) in inputs.enumerated() {
            let stream = appleEncoded(input)
            for position in 0..<stream.count {
                for flip: UInt8 in [0x01, 0x02, 0x10, 0x40, 0x80, 0x7f, 0xa5, 0xff] {
                    var damaged = stream
                    damaged[position] ^= flip
                    for capacity in [input.count, input.count + 64] {
                        cases += 1
                        let ours = decoded(damaged, capacity: capacity, apple: false)
                        let theirs = decoded(damaged, capacity: capacity, apple: true)
                        if ours != theirs {
                            disagreements.append(
                                "input \(number) byte \(position) ^ \(flip) cap \(capacity): ours \(ours.count) platform \(theirs.count)")
                        }
                    }
                }
            }
        }
        XCTAssertTrue(
            disagreements.isEmpty,
            "\(disagreements.count) of \(cases) differ: \(disagreements.prefix(40).joined(separator: "; "))")
    }
#endif
}
