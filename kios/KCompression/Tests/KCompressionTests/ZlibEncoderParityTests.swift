import Compression
import Foundation
import XCTest

@testable import KCompression

/// Byte-for-byte parity of the ZLIB buffer encoder at every level
/// (0x200-0x209) with the platform, including tight capacities.
final class ZlibEncoderParityTests: XCTestCase {
    private func inputs() -> [(String, [UInt8])] {
        var state: UInt64 = 0xbb67_ae85_84ca_a73b
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        let prose = Array(String(repeating: "Deflate blocks must match the platform byte for byte. ", count: 4_000).utf8)
        var structured = [UInt8]()
        while structured.count < 200_000 {
            if !structured.isEmpty, next() % 10 < 4 {
                let distance = Int(next() % UInt64(min(structured.count, 40_000))) + 1
                for _ in 0..<Int(next() % 300 + 3) { structured.append(structured[structured.count - distance]) }
            } else {
                for _ in 0..<Int(next() % 30 + 1) { structured.append(UInt8(truncatingIfNeeded: next() % 40)) }
            }
        }
        let random = (0..<70_000).map { _ in UInt8(truncatingIfNeeded: next()) }
        var cases: [(String, [UInt8])] = [("empty", []), ("random", random)]
        for size in [1, 3, 17, 300, 4_096, 65_536, 70_000, 200_000] {
            cases.append(("zeros\(size)", [UInt8](repeating: 0, count: size)))
            cases.append(("prose\(size)", Array(prose.prefix(size))))
            cases.append(("structured\(size)", Array(structured.prefix(size))))
        }
        if let data = FileManager.default.contents(atPath: "/bin/ls") { cases.append(("ls", [UInt8](data))) }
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

    func testEncoderMatchesPlatformAtEveryLevel() {
        let cases = inputs()
        for raw: UInt32 in 0x200...0x209 {
            for (name, input) in cases {
                let full = encoded(input, capacity: input.count * 2 + 4_096, raw: raw, apple: true)
                for capacity in [input.count * 2 + 4_096, full.count + 1, full.count, full.count - 1, input.count / 2]
                where capacity > 0 {
                    XCTAssertEqual(
                        encoded(input, capacity: capacity, raw: raw, apple: false),
                        encoded(input, capacity: capacity, raw: raw, apple: true),
                        "\(String(raw, radix: 16)) \(name) at capacity \(capacity)")
                }
            }
        }
    }
}
