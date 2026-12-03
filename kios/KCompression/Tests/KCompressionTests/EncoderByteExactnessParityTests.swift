import Compression
import Foundation
import XCTest

@testable import KCompression

/// Byte-for-byte parity of every buffer encoder with the platform across
/// input sizes and kinds.
final class EncoderByteExactnessParityTests: XCTestCase {
    struct Algorithm {
        let name: String
        let apple: Compression.compression_algorithm
        let kios: KCompression.compression_algorithm
    }

    /// Every family/level value the platform's buffer encoder accepts.
    static let algorithms: [Algorithm] = {
        let accepted: [(String, UInt32, [UInt32])] = [
            ("lz4", 0x1, [0, 1]), ("zlib", 0x2, Array(0...9)), ("lzma", 0x3, [6]),
            ("lzbitmap", 0x7, [0, 1, 2]), ("lzfse", 0x8, [1, 2]), ("lzvn", 0x9, [0, 1]),
            ("brotli", 0xb, Array(0...9)), ("lzraven", 0xd, Array(0...15)), ("lzmesh", 0xe, [0, 1, 5, 9]),
        ]
        return accepted.flatMap { name, family, levels in
            levels.map { level in
                let raw = family << 8 | level
                return Algorithm(
                    name: "\(name)-\(String(raw, radix: 16))",
                    apple: Compression.compression_algorithm(rawValue: raw),
                    kios: KCompression.compression_algorithm(rawValue: raw))
            }
        }
    }()

    /// Deterministic inputs: zeros, prose, pseudo-random bytes, an LZ-structured
    /// mix and an executable, at several sizes.
    static func inputs() -> [(String, [UInt8])] {
        var state: UInt64 = 0x9e37_79b9_7f4a_7c15
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        let prose = Array(String(repeating: "Encoders must match the platform byte for byte at every size. ", count: 20_000).utf8)
        var structured = [UInt8]()
        while structured.count < 1_300_000 {
            if !structured.isEmpty, next() % 10 < 4 {
                let distance = Int(next() % UInt64(min(structured.count, 60_000))) + 1
                for _ in 0..<Int(next() % 300 + 3) { structured.append(structured[structured.count - distance]) }
            } else {
                for _ in 0..<Int(next() % 30 + 1) { structured.append(UInt8(truncatingIfNeeded: next() % 40)) }
            }
        }
        let random = (0..<1_300_000).map { _ in UInt8(truncatingIfNeeded: next()) }
        let binary = FileManager.default.contents(atPath: "/bin/ls").map { [UInt8]($0) } ?? random
        var cases = [(String, [UInt8])]()
        for size in [1, 17, 100, 4_096, 65_536, 70_000, 300_000, 1_200_000] {
            cases.append(("zeros\(size)", [UInt8](repeating: 0, count: size)))
            cases.append(("prose\(size)", Array(prose.prefix(size))))
            cases.append(("random\(size)", Array(random.prefix(size))))
            cases.append(("structured\(size)", Array(structured.prefix(size))))
            if size <= binary.count { cases.append(("binary\(size)", Array(binary.prefix(size)))) }
        }
        return cases
    }

    static func encode(_ input: [UInt8], apple: Bool, _ algorithm: Algorithm) -> [UInt8] {
        let capacity = input.count * 2 + 65_536
        var output = [UInt8](repeating: 0, count: capacity)
        let count = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                apple
                    ? Compression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, source.count, nil, algorithm.apple)
                    : KCompression.compression_encode_buffer(
                        destination.baseAddress!, capacity, source.baseAddress!, source.count, nil, algorithm.kios)
            }
        }
        return Array(output.prefix(count))
    }

    /// Families whose encoders are complete and must match on every input.
    static let verifiedFamilies: Set<String> = ["brotli", "lz4", "lzbitmap", "lzfse", "lzma", "lzmesh", "lzraven", "lzvn", "zlib"]

    /// Checks verified families exactly and prints a summary for the rest.
    func testEncoderExactnessSummary() {
        let inputs = Self.inputs()
        for algorithm in Self.algorithms {
            if algorithm.name.hasPrefix("lzraven"), !EncodingParityTests.hostEncodesLZRaven { continue }
            var exact = 0
            var mismatches = [String]()
            for (name, input) in inputs {
                let ours = Self.encode(input, apple: false, algorithm)
                let theirs = Self.encode(input, apple: true, algorithm)
                if ours == theirs {
                    exact += 1
                } else {
                    mismatches.append("\(name)(\(ours.count)/\(theirs.count))")
                }
            }
            print("ENCODER \(algorithm.name): \(exact)/\(inputs.count) exact; differ: \(mismatches.prefix(12).joined(separator: " "))")
            let family = String(algorithm.name.prefix { $0 != "-" })
            if Self.verifiedFamilies.contains(family) {
                XCTAssertEqual(exact, inputs.count, "\(algorithm.name) differs: \(mismatches.joined(separator: " "))")
            }
        }
    }
}
