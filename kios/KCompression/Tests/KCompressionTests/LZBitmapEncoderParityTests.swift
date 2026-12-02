import Compression
import Foundation
import XCTest

@testable import KCompression

/// Byte-for-byte parity of the LZBITMAP encoders (0x700, 0x701, 0x702) with
/// the platform, including tight capacities, and decoding of the platform's
/// streams at every level.
final class LZBitmapEncoderParityTests: XCTestCase {
    private static let levels: [UInt32] = [0x700, 0x701, 0x702]

    private func inputs() -> [(String, [UInt8])] {
        var state: UInt64 = 0x51ab_2c6d_0e93_f871
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        let prose = Array(String(repeating: "Bitmap rows of eight bytes copy or take literals. ", count: 4_000).utf8)
        var structured = [UInt8]()
        while structured.count < 160_000 {
            if !structured.isEmpty, next() % 10 < 4 {
                let distance = Int(next() % UInt64(min(structured.count, 70_000))) + 1
                for _ in 0..<Int(next() % 300 + 3) { structured.append(structured[structured.count - distance]) }
            } else {
                for _ in 0..<Int(next() % 30 + 1) { structured.append(UInt8(truncatingIfNeeded: next() % 40)) }
            }
        }
        let random = (0..<20_000).map { _ in UInt8(truncatingIfNeeded: next()) }
        let binary = FileManager.default.contents(atPath: "/bin/ls").map { [UInt8]($0) } ?? random
        var cases: [(String, [UInt8])] = [("empty", []), ("random", random)]
        for size in [1, 8, 100, 144, 145, 146, 1_000, 16_383, 16_384, 16_385, 32_768, 32_769, 70_000, 160_000] {
            cases.append(("zeros\(size)", [UInt8](repeating: 0, count: size)))
            cases.append(("prose\(size)", Array(prose.prefix(size))))
            cases.append(("structured\(size)", Array(structured.prefix(size))))
            cases.append(("binary\(size)", Array(binary.prefix(size))))
        }
        return cases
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

    func testEncodersMatchPlatform() {
        for raw in Self.levels {
            for (name, input) in inputs() {
                let generous = input.count * 2 + 4_096
                let full = encoded(input, capacity: generous, raw: raw, apple: true)
                let capacities = [generous, full.count, full.count - 1, full.count + 30, full.count + 31, full.count + 32,
                                  input.count / 2 + 40, 34, 35, 200]
                for capacity in capacities where capacity > 0 {
                    XCTAssertEqual(
                        encoded(input, capacity: capacity, raw: raw, apple: false),
                        encoded(input, capacity: capacity, raw: raw, apple: true),
                        "\(String(raw, radix: 16)) \(name) at capacity \(capacity)")
                }
            }
        }
    }

    func testPlatformStreamsDecode() {
        for raw in Self.levels {
            for (name, input) in inputs() where !input.isEmpty {
                let stream = encoded(input, capacity: input.count * 2 + 4_096, raw: raw, apple: true)
                var decoded = [UInt8](repeating: 0, count: input.count)
                let count = stream.withUnsafeBufferPointer { source in
                    decoded.withUnsafeMutableBufferPointer { destination in
                        KCompression.compression_decode_buffer(
                            destination.baseAddress!, input.count, source.baseAddress!, stream.count, nil,
                            KCompression.compression_algorithm(rawValue: raw))
                    }
                }
                XCTAssertEqual(count, input.count, "\(String(raw, radix: 16)) \(name) size")
                XCTAssertEqual(decoded, input, "\(String(raw, radix: 16)) \(name) content")
            }
        }
    }
}
