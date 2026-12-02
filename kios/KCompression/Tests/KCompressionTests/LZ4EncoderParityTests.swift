import Compression
import Foundation
import XCTest

@testable import KCompression

/// Byte-for-byte parity of the LZ4 encoders (raw 0x101, framed 0x100) with
/// the platform, including multi-block frames and tight capacities.
final class LZ4EncoderParityTests: XCTestCase {
    private func inputs() -> [(String, [UInt8])] {
        var state: UInt64 = 0x51_7cc1_b727_220a
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        let prose = Array(String(repeating: "LZ4 sequences must match the platform byte for byte. ", count: 6_000).utf8)
        var structured = [UInt8]()
        while structured.count < 400_000 {
            if !structured.isEmpty, next() % 10 < 4 {
                let distance = Int(next() % UInt64(min(structured.count, 90_000))) + 1
                for _ in 0..<Int(next() % 300 + 3) { structured.append(structured[structured.count - distance]) }
            } else {
                for _ in 0..<Int(next() % 30 + 1) { structured.append(UInt8(truncatingIfNeeded: next() % 40)) }
            }
        }
        let random = (0..<70_000).map { _ in UInt8(truncatingIfNeeded: next()) }
        var cases: [(String, [UInt8])] = [("empty", []), ("random", random)]
        for size in [1, 17, 127, 128, 129, 133, 200, 4_096, 65_536, 65_537, 300_000] {
            cases.append(("zeros\(size)", [UInt8](repeating: 0, count: size)))
            cases.append(("prose\(size)", Array(prose.prefix(size))))
            cases.append(("structured\(size)", Array(structured.prefix(size))))
        }
        for path in ["/bin/ls", "/bin/cat"] {
            if let data = FileManager.default.contents(atPath: path) { cases.append((path, [UInt8](data))) }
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
        for raw: UInt32 in [0x100, 0x101] {
            for (name, input) in inputs() {
                let full = encoded(input, capacity: input.count * 2 + 4_096, raw: raw, apple: true)
                var capacities = [input.count * 2 + 4_096, full.count, full.count - 1, full.count + 127, input.count / 2, 140]
                capacities.append(full.count + 128)
                for capacity in capacities where capacity > 0 {
                    XCTAssertEqual(
                        encoded(input, capacity: capacity, raw: raw, apple: false),
                        encoded(input, capacity: capacity, raw: raw, apple: true),
                        "\(String(raw, radix: 16)) \(name) at capacity \(capacity)")
                }
            }
        }
    }
}
