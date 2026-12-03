import Foundation
import XCTest

#if canImport(Compression)
import Compression
#endif

@testable import KCompression

final class LZRavenParityTests: XCTestCase {
    private func inputBytes(_ size: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: size)
        for i in 0..<size { bytes[i] = UInt8((i * 37 + i / 13) & 0xff) }
        return bytes
    }

    /// What must hold on every host, for the inputs of the platform comparisons: encoding then
    /// decoding gives the input back, and a destination smaller than the decoded size never
    /// receives more than it holds.
    func testRoundTripsThroughKCompression() {
        var inputs: [(String, [UInt8])] = [("empty", [])]
        for size in [1, 63, 64, 65, 300, 4_096, 600_000] { inputs.append(("pattern\(size)", inputBytes(size))) }
        var state: UInt64 = 0x9e37_79b9_7f4a_7c15
        inputs.append(("random1100000", (0..<1_100_000).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 40)
        }))
#if canImport(Compression)
        inputs += compressibleInputs()
#endif
        for (name, input) in inputs {
            let stream = encodedByKCompression(input, capacity: input.count * 2 + 4_096)
            XCTAssertGreaterThan(stream.count, 0, "encode \(name)")
            XCTAssertEqual(decodedByKCompression(stream, capacity: input.count), input, "round trip \(name)")
            if input.count > 1 {
                XCTAssertLessThanOrEqual(
                    decodedByKCompression(stream, capacity: input.count - 1).count, input.count - 1, "short destination \(name)")
            }
        }
    }

    private func encodedByKCompression(_ input: [UInt8], capacity: Int) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: max(capacity, 1))
        let count = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress ?? UnsafePointer(destination.baseAddress!),
                    input.count, nil, KCompression.COMPRESSION_LZRAVEN)
            }
        }
        return Array(output.prefix(count))
    }

    private func decodedByKCompression(_ stream: [UInt8], capacity: Int) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: max(capacity, 1))
        let count = stream.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_decode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, stream.count,
                    nil, KCompression.COMPRESSION_LZRAVEN)
            }
        }
        return Array(output.prefix(count))
    }

    /// The platform comparisons need a host with LZRAVEN: before 27 the platform has no encoder
    /// for it and returns 0 from both buffer calls, so there is nothing to compare against.
    private func requirePlatformLZRaven() throws {
        try XCTSkipUnless(EncodingParityTests.hostEncodesLZRaven, "the host platform has no LZRAVEN codec")
    }

#if canImport(Compression)
    func testAppleDecodesKCompressionEncodedOutput() throws {
        try requirePlatformLZRaven()
        for size in [1, 100, 4096, 40_000, 600_000] {
            let input = inputBytes(size)
            let capacity = size + 128
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, size,
                        nil, KCompression.COMPRESSION_LZRAVEN)
                }
            }
            XCTAssertGreaterThan(encodedCount, 0, "lzraven encode failed at \(size)")
            var decoded = [UInt8](repeating: 0, count: size)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_decode_buffer(
                        destination.baseAddress!, size, source.baseAddress!, encodedCount,
                        nil, Compression.COMPRESSION_LZRAVEN)
                }
            }
            XCTAssertEqual(decodedCount, size, "apple decode size at \(size)")
            XCTAssertEqual(decoded, input, "apple decode content at \(size)")
        }
    }
#endif

#if canImport(Compression)
    func testByteExactVerbatimMatch() throws {
        try requirePlatformLZRaven()
        var random = [UInt8](repeating: 0, count: 2_000)
        arc4random_buf(&random, random.count)
        let capacity = random.count + 64
        var appleEncoded = [UInt8](repeating: 0, count: capacity)
        var kEncoded = [UInt8](repeating: 0, count: capacity)
        let appleCount = random.withUnsafeBufferPointer { source in
            appleEncoded.withUnsafeMutableBufferPointer { destination in
                Compression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, random.count,
                    nil, Compression.COMPRESSION_LZRAVEN)
            }
        }
        let kCount = random.withUnsafeBufferPointer { source in
            kEncoded.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, random.count,
                    nil, KCompression.COMPRESSION_LZRAVEN)
            }
        }
        XCTAssertEqual(kCount, appleCount)
        XCTAssertEqual(Array(kEncoded.prefix(kCount)), Array(appleEncoded.prefix(appleCount)))
    }
#endif

#if canImport(Compression)
    func testKCompressionDecodesAppleVerbatimStreams() throws {
        try requirePlatformLZRaven()
        var random = [UInt8](repeating: 0, count: 4_096)
        arc4random_buf(&random, random.count)
        let capacity = random.count + 64
        var encoded = [UInt8](repeating: 0, count: capacity)
        let encodedCount = random.withUnsafeBufferPointer { source in
            encoded.withUnsafeMutableBufferPointer { destination in
                Compression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, random.count,
                    nil, Compression.COMPRESSION_LZRAVEN)
            }
        }
        var decoded = [UInt8](repeating: 0, count: random.count)
        let decodedCount = encoded.withUnsafeBufferPointer { source in
            decoded.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_decode_buffer(
                    destination.baseAddress!, random.count, source.baseAddress!, encodedCount,
                    nil, KCompression.COMPRESSION_LZRAVEN)
            }
        }
        XCTAssertEqual(decodedCount, random.count)
        XCTAssertEqual(decoded, random)
    }
#endif

    func testEmptyInput() {
        var encoded = [UInt8](repeating: 0, count: 16)
        let empty = [UInt8]()
        let encodedCount = empty.withUnsafeBufferPointer { source in
            encoded.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_encode_buffer(
                    destination.baseAddress!, 16, source.baseAddress!, 0,
                    nil, KCompression.COMPRESSION_LZRAVEN)
            }
        }
        XCTAssertEqual(encodedCount, 12)
    }

#if canImport(Compression)
    func testMultiBlockChunking() throws {
        try requirePlatformLZRaven()
        // incompressible input over the 0x80000-byte block capacity chains blocks
        let size = 1_100_000
        var random = [UInt8](repeating: 0, count: size)
        arc4random_buf(&random, size)
        let capacity = size + 128
        var appleEncoded = [UInt8](repeating: 0, count: capacity)
        var kEncoded = [UInt8](repeating: 0, count: capacity)
        let appleCount = random.withUnsafeBufferPointer { source in
            appleEncoded.withUnsafeMutableBufferPointer { destination in
                Compression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, size,
                    nil, Compression.COMPRESSION_LZRAVEN)
            }
        }
        let kCount = random.withUnsafeBufferPointer { source in
            kEncoded.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_encode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, size,
                    nil, KCompression.COMPRESSION_LZRAVEN)
            }
        }
        // byte 7 of the stream header carries a size-dependent field the decoder
        // ignores; interop is what matters here — the platform must decode the
        // multiblock stream to the original bytes.
        XCTAssertEqual(kCount, appleCount, "multiblock encoded size")
        var decoded = [UInt8](repeating: 0, count: size)
        let decodedCount = kEncoded.withUnsafeBufferPointer { source in
            decoded.withUnsafeMutableBufferPointer { destination in
                Compression.compression_decode_buffer(
                    destination.baseAddress!, size, source.baseAddress!, kCount,
                    nil, Compression.COMPRESSION_LZRAVEN)
            }
        }
        XCTAssertEqual(decodedCount, size)
        XCTAssertEqual(decoded, random)
    }

    /// Inputs that make the platform encoder emit compressed blocks: text,
    /// multi-block streams, LZ-structured data at several alphabet sizes, and
    /// executables, which also select the x86 and ARM64 filters.
    private func compressibleInputs() -> [(String, [UInt8])] {
        var generator = SystemRandomNumberGenerator()
        let sentence = "the quick brown fox jumps over the lazy dog; pack my box with five dozen liquor jugs. "
        var cases: [(String, [UInt8])] = [
            ("zeros100", [UInt8](repeating: 0, count: 100)),
            ("text200", Array(String(repeating: sentence, count: 3).utf8.prefix(200))),
            ("text1.2M", Array(String(repeating: sentence, count: 14_000).utf8)),
        ]
        for alphabet in [2, 17, 256] {
            var bytes = [UInt8]()
            while bytes.count < 200_000 {
                if !bytes.isEmpty, Int.random(in: 0..<10, using: &generator) < 4 {
                    let distance = Int.random(in: 1...min(bytes.count, 70_000), using: &generator)
                    for _ in 0..<Int.random(in: 2...600, using: &generator) {
                        bytes.append(bytes[bytes.count - distance])
                    }
                } else {
                    for _ in 0..<Int.random(in: 1...30, using: &generator) {
                        bytes.append(UInt8(truncatingIfNeeded: Int.random(in: 0..<alphabet, using: &generator)))
                    }
                }
            }
            cases.append(("lz\(alphabet)", Array(bytes.prefix(200_000))))
        }
        for path in ["/bin/ls", "/bin/cat", "/usr/bin/true"] {
            if let data = FileManager.default.contents(atPath: path) { cases.append((path, [UInt8](data))) }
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
                    nil, Compression.COMPRESSION_LZRAVEN)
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
                        nil, Compression.COMPRESSION_LZRAVEN)
                    : KCompression.compression_decode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, stream.count,
                        nil, KCompression.COMPRESSION_LZRAVEN)
            }
        }
        return Array(output.prefix(count))
    }

    func testKCompressionDecodesAppleCompressedStreams() throws {
        try requirePlatformLZRaven()
        for (name, input) in compressibleInputs() {
            let stream = appleEncoded(input)
            XCTAssertEqual(stream.count > 12 ? stream[8] & 1 : 1, 0, "apple emits a compressed block for \(name)")
            XCTAssertEqual(decoded(stream, capacity: input.count, apple: false), input, "decode \(name)")
        }
    }

    func testCapacityMatchesApple() throws {
        try requirePlatformLZRaven()
        for (name, input) in compressibleInputs() {
            let stream = appleEncoded(input)
            for capacity in [1, 17, input.count / 3, input.count - 1, input.count + 100] where capacity > 0 {
                XCTAssertEqual(
                    decoded(stream, capacity: capacity, apple: false),
                    decoded(stream, capacity: capacity, apple: true),
                    "\(name) at capacity \(capacity)")
            }
        }
    }

    func testCorruptedStreamsMatchApple() throws {
        try requirePlatformLZRaven()
        // flipped bytes must never crash, and must agree with the platform
        let input = Array(String(repeating: "raven pixel row 0x7f 0x80 0x81; ", count: 400).utf8)
        let stream = appleEncoded(input)
        var generator = SystemRandomNumberGenerator()
        var agreed = 0
        for _ in 0..<300 {
            var damaged = stream
            damaged[Int.random(in: 8..<damaged.count, using: &generator)] ^= UInt8.random(in: 1...255, using: &generator)
            let ours = decoded(damaged, capacity: input.count + 64, apple: false)
            let theirs = decoded(damaged, capacity: input.count + 64, apple: true)
            if ours == theirs { agreed += 1 }
        }
        XCTAssertEqual(agreed, 300, "agreement on damaged streams")
    }

    private func encoded(_ input: [UInt8], capacity: Int, raw: UInt32, apple: Bool) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: max(capacity, 1))
        let count = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                let start = source.baseAddress ?? UnsafePointer(destination.baseAddress!)
                return apple
                    ? Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, start, input.count, nil,
                        Compression.compression_algorithm(rawValue: raw))
                    : KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, start, input.count, nil,
                        KCompression.compression_algorithm(rawValue: raw))
            }
        }
        return Array(output.prefix(count))
    }

    func testEncodeIsByteExactWithPlatform() throws {
        try requirePlatformLZRaven()
        var generator = SystemRandomNumberGenerator()
        var inputs = compressibleInputs()
        inputs.append(("random5000", (0..<5_000).map { _ in UInt8.random(in: 0...255, using: &generator) }))
        inputs.append(("empty", []))
        for size in [1, 63, 64, 65, 95, 96, 97, 300] { inputs.append(("pattern\(size)", inputBytes(size))) }
        inputs.append(("pattern600k", inputBytes(600_000)))
        for (name, input) in inputs {
            let full = encoded(input, capacity: input.count * 2 + 4_096, raw: 0xD05, apple: true)
            for capacity in [input.count * 2 + 4_096, full.count, full.count - 1, input.count / 2] where capacity > 0 {
                XCTAssertEqual(
                    encoded(input, capacity: capacity, raw: 0xD05, apple: false),
                    encoded(input, capacity: capacity, raw: 0xD05, apple: true),
                    "\(name) at capacity \(capacity)")
            }
        }
    }

    func testEveryLevelValueEncodesIdentically() throws {
        try requirePlatformLZRaven()
        let input = Array(String(repeating: "every raven level encodes alike; ", count: 300).utf8)
        let reference = encoded(input, capacity: 20_000, raw: 0xD05, apple: true)
        for raw: UInt32 in [0xD00, 0xD01, 0xD09, 0xD0F, 0xD80, 0xDFF] {
            XCTAssertEqual(encoded(input, capacity: 20_000, raw: raw, apple: true), reference, "platform \(raw)")
            XCTAssertEqual(encoded(input, capacity: 20_000, raw: raw, apple: false), reference, "ours \(raw)")
        }
    }


    func testEveryDamagedByteMatchesApple() throws {
        try requirePlatformLZRaven()
        // every byte of each stream, flipped four different ways, must decode
        // exactly as the platform decodes it
        var state: UInt64 = 0x2545_f491_4f6c_dd1d
        let mixed = (0..<6_000).map { index -> UInt8 in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return index % 7 == 0 ? UInt8(truncatingIfNeeded: state >> 40) : UInt8(97 + (state >> 59))
        }
        let inputs: [[UInt8]] = [
            Array(String(repeating: "raven pixel row 0x7f 0x80 0x81; ", count: 300).utf8),
            mixed,
            Array(String(repeating: "abcdefghijklmnopqrstuvwxyz0123456789", count: 2).utf8),
        ]
        var disagreements = [String]()
        var cases = 0
        for (number, input) in inputs.enumerated() {
            let stream = appleEncoded(input)
            for position in 0..<stream.count {
                for flip: UInt8 in [0x01, 0x10, 0x80, 0xff] {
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
