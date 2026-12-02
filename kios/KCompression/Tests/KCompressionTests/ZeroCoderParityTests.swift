import XCTest

@testable import KCompression

#if canImport(Darwin)

final class ZeroCoderParityTests: XCTestCase {
    typealias ZeroCoderFunction = @convention(c) (
        UnsafeMutablePointer<UInt8>, Int, UnsafePointer<UInt8>, Int
    ) -> Int

    private func loadSymbol(_ name: String) -> ZeroCoderFunction? {
        guard let handle = dlopen("/usr/lib/libcompression.dylib", RTLD_LAZY),
              let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: ZeroCoderFunction.self)
    }

    private func makeInputs() -> [(String, [UInt8])] {
        var rng: UInt64 = 0x1234_5678_9abc_def0
        func next() -> UInt8 {
            rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: rng >> 33)
        }
        var sparse = [UInt8](repeating: 0, count: 301)
        for index in stride(from: 0, to: sparse.count, by: 7) { sparse[index] = UInt8(index & 0xff) }
        var dense = (0..<256).map { _ in next() }
        dense[3] = 0
        dense[100] = 0
        var mixed: [UInt8] = []
        for i in 0..<513 {
            mixed.append(i % 3 == 0 ? 0 : UInt8((i * 31) & 0xff))
        }
        return [
            ("empty", []),
            ("one-zero", [0]),
            ("one-nonzero", [42]),
            ("eight-nonzero", [1, 2, 3, 4, 5, 6, 7, 8]),
            ("eight-mixed", [0, 2, 0, 4, 0, 6, 0, 8]),
            ("nine", [1, 0, 2, 0, 3, 0, 4, 0, 5]),
            ("all-zeros-64", [UInt8](repeating: 0, count: 64)),
            ("sparse", sparse),
            ("dense", dense),
            ("mixed", mixed),
        ]
    }

    func testEncodeParity() throws {
        guard let appleEncode = loadSymbol("zero_coder_encode") else {
            throw XCTSkip("zero_coder_encode not exported")
        }
        for (name, input) in makeInputs() {
            let capacity = input.count + input.count / 8 + 32
            var appleOut = [UInt8](repeating: 0, count: capacity)
            var kOut = [UInt8](repeating: 0, count: capacity)
            let appleCount = input.withUnsafeBufferPointer { source in
                appleOut.withUnsafeMutableBufferPointer { destination in
                    appleEncode(destination.baseAddress!, capacity, source.baseAddress!, input.count)
                }
            }
            let kCount = input.withUnsafeBufferPointer { source in
                kOut.withUnsafeMutableBufferPointer { destination in
                    KCompression.zero_coder_encode(
                        destination.baseAddress!, capacity, source.baseAddress!, input.count)
                }
            }
            XCTAssertEqual(kCount, appleCount, "encode count \(name)")
            if appleCount > 0 {
                XCTAssertEqual(Array(kOut.prefix(appleCount)), Array(appleOut.prefix(appleCount)),
                               "encode bytes \(name)")
            }
        }
    }

    func testRoundTripAndDecodeParity() throws {
        guard let appleDecode = loadSymbol("zero_coder_decode"),
              let appleEncode = loadSymbol("zero_coder_encode") else {
            throw XCTSkip("zero coder not exported")
        }
        for (name, input) in makeInputs() {
            let capacity = input.count + input.count / 8 + 32
            var encoded = [UInt8](repeating: 0, count: capacity)
            let encodedCount = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { destination in
                    appleEncode(destination.baseAddress!, capacity, source.baseAddress!, input.count)
                }
            }
            guard encodedCount > 0, !input.isEmpty else { continue }
            var decoded = [UInt8](repeating: 0, count: input.count)
            let decodedCount = encoded.withUnsafeBufferPointer { source in
                decoded.withUnsafeMutableBufferPointer { destination in
                    KCompression.zero_coder_decode(
                        destination.baseAddress!, input.count, source.baseAddress!, encodedCount)
                }
            }
            XCTAssertEqual(decodedCount, input.count, "decode count \(name)")
            XCTAssertEqual(decoded, input, "decode content \(name)")

            var appleDecoded = [UInt8](repeating: 0, count: input.count)
            let appleDecodedCount = encoded.withUnsafeBufferPointer { source in
                appleDecoded.withUnsafeMutableBufferPointer { destination in
                    appleDecode(destination.baseAddress!, input.count, source.baseAddress!, encodedCount)
                }
            }
            XCTAssertEqual(decodedCount, appleDecodedCount, "decode count parity \(name)")
        }
    }
}
#endif
