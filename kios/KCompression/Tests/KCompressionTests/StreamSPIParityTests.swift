import XCTest

@testable import KCompression

#if canImport(Compression)
import Compression

private typealias CStream = Compression.compression_stream

private func appleSymbol<T>(_ name: String, as type: T.Type) -> T? {
    guard let handle = dlopen("/usr/lib/libcompression.dylib", RTLD_LAZY),
          let symbol = dlsym(handle, name) else { return nil }
    return unsafeBitCast(symbol, to: type)
}

final class StreamSPIParityTests: XCTestCase {

    private typealias GetStateSizeFn = @convention(c) (UInt32) -> Int
    private typealias IsStateValidFn = @convention(c) (UnsafeRawPointer?) -> Int32
    private typealias IdentifyFn = @convention(c) (UnsafePointer<UInt8>) -> UInt32
    private typealias InitWithStateBufferFn = @convention(c) (
        UnsafeMutablePointer<CStream>, UInt32, UInt32, UnsafeMutableRawPointer, Int
    ) -> Int32
    private typealias ReinitFn = @convention(c) (UnsafeMutablePointer<CStream>, UInt32, UInt32) -> Int32
    private typealias StreamGetStateSizeFn = @convention(c) (UnsafeMutablePointer<CStream>) -> Int

    private let algorithmValues: [UInt32] = [0x100, 0x101, 0x205, 0x306, 0x702, 0x801, 0x802, 0x891, 0x900, 0x901, 0xB02, 0xD05, 0xE05, 0x0, 0xFFFF]

    func testEncodeStateSizesMatchApple() throws {
        let apple = try XCTUnwrap(appleSymbol("compression_stream_get_encode_state_size", as: GetStateSizeFn.self))
        for value in algorithmValues {
            let algorithm = KCompression.compression_algorithm(rawValue: value)
            XCTAssertEqual(
                KCompression.compression_stream_get_encode_state_size(algorithm), apple(value),
                "encode state size mismatch for algorithm \(String(value, radix: 16))"
            )
        }
    }

    func testDecodeStateSizesMatchApple() throws {
        let apple = try XCTUnwrap(appleSymbol("compression_stream_get_decode_state_size", as: GetStateSizeFn.self))
        for value in algorithmValues {
            let algorithm = KCompression.compression_algorithm(rawValue: value)
            XCTAssertEqual(
                KCompression.compression_stream_get_decode_state_size(algorithm), apple(value),
                "decode state size mismatch for algorithm \(String(value, radix: 16))"
            )
        }
    }

    func testScratchBufferSizesMatchApple() throws {
        // A host before the 27 release reports other sizes for these algorithm ranges.
        let hostReportsCurrentSizes = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        let changedIn27: [ClosedRange<UInt32>] = [0x200...0x209, 0x500...0x509, 0x8A1...0x8A1, 0xD00...0xDFF]
        for value in algorithmValues {
            if !hostReportsCurrentSizes && changedIn27.contains(where: { $0.contains(value) }) { continue }
            let appleAlgorithm = Compression.compression_algorithm(rawValue: value)
            let kiosAlgorithm = KCompression.compression_algorithm(rawValue: value)
            XCTAssertEqual(
                KCompression.compression_encode_scratch_buffer_size(kiosAlgorithm),
                Compression.compression_encode_scratch_buffer_size(appleAlgorithm),
                "encode scratch mismatch for algorithm \(String(value, radix: 16))"
            )
            XCTAssertEqual(
                KCompression.compression_decode_scratch_buffer_size(kiosAlgorithm),
                Compression.compression_decode_scratch_buffer_size(appleAlgorithm),
                "decode scratch mismatch for algorithm \(String(value, radix: 16))"
            )
        }
    }

    func testIsStateValidMatchesApple() throws {
        let apple = try XCTUnwrap(appleSymbol("compression_stream_is_state_valid", as: IsStateValidFn.self))

        var appleStream = Compression.compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>.allocate(capacity: 1), dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil
        )
        XCTAssertEqual(Compression.compression_stream_init(&appleStream, Compression.COMPRESSION_STREAM_ENCODE, Compression.COMPRESSION_LZ4).rawValue, 0)
        let appleState = appleStream.state!

        var kiosStream = KCompression.compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>.allocate(capacity: 1), dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil
        )
        XCTAssertEqual(KCompression.compression_stream_init(&kiosStream, KCompression.COMPRESSION_STREAM_ENCODE, KCompression.COMPRESSION_LZ4).rawValue, 0)
        let kiosState = kiosStream.state!

        XCTAssertEqual(KCompression.compression_stream_is_state_valid(kiosState), apple(appleState), "valid state")
        XCTAssertEqual(KCompression.compression_stream_is_state_valid(nil), apple(nil), "null state")

        for (offset, value) in [(0, UInt32(5)), (8, UInt32(0xDEADBEEF))] as [(Int, UInt32)] {
            let appleCopy = malloc(64)!; let kiosCopy = malloc(64)!
            memcpy(appleCopy, appleState, 64); memcpy(kiosCopy, kiosState, 64)
            appleCopy.advanced(by: offset).storeBytes(of: value, as: UInt32.self)
            kiosCopy.advanced(by: offset).storeBytes(of: value, as: UInt32.self)
            XCTAssertEqual(
                KCompression.compression_stream_is_state_valid(kiosCopy), apple(appleCopy),
                "corrupted field at offset \(offset)"
            )
            free(appleCopy); free(kiosCopy)
        }

        let zeroed = calloc(1, 64)!
        XCTAssertEqual(KCompression.compression_stream_is_state_valid(zeroed), apple(zeroed), "zero memory")
        free(zeroed)

        _ = Compression.compression_stream_destroy(&appleStream)
        _ = KCompression.compression_stream_destroy(&kiosStream)
    }

    func testInitWithStateBufferAndReinitProduceWorkingStreams() throws {
        let appleInitBuffer = try XCTUnwrap(appleSymbol("compression_stream_init_with_state_buffer", as: InitWithStateBufferFn.self))
        let appleReinit = try XCTUnwrap(appleSymbol("compression_stream_reinit", as: ReinitFn.self))
        let appleGetSize = try XCTUnwrap(appleSymbol("compression_stream_get_state_size", as: StreamGetStateSizeFn.self))

        let input = Array("the quick brown fox jumps over the lazy dog, again and again and again".utf8)

        for algorithmValue in [UInt32(0x100), 0x205, 0x801, 0x900] {
            let size = 2 * 1024 * 1024

            func runKios() -> (status: Int32, bytes: [UInt8], valid: Int32, stateSize: Int, reinitStatus: Int32) {
                let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
                defer { buffer.deallocate() }
                var stream = KCompression.compression_stream(
                    dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
                    src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil
                )
                let initStatus = KCompression.compression_stream_init_with_state_buffer(
                    &stream, KCompression.COMPRESSION_STREAM_ENCODE,
                    KCompression.compression_algorithm(rawValue: algorithmValue), buffer, size
                ).rawValue
                guard initStatus == 0 else { return (initStatus, [], 0, 0, -99) }
                let valid = KCompression.compression_stream_is_state_valid(buffer)
                let stateSize = KCompression.compression_stream_get_state_size(&stream)
                var output = [UInt8](repeating: 0, count: 4096)
                let status: Int32 = input.withUnsafeBufferPointer { source in
                    output.withUnsafeMutableBufferPointer { destination in
                        stream.src_ptr = source.baseAddress!
                        stream.src_size = source.count
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = destination.count
                        return KCompression.compression_stream_process(
                            &stream, Int32(KCompression.COMPRESSION_STREAM_FINALIZE.rawValue)
                        ).rawValue
                    }
                }
                let produced = 4096 - stream.dst_size
                let reinitStatus = KCompression.compression_stream_reinit(
                    &stream, KCompression.COMPRESSION_STREAM_ENCODE,
                    KCompression.compression_algorithm(rawValue: algorithmValue)
                ).rawValue
                _ = KCompression.compression_stream_destroy(&stream)
                return (status, Array(output.prefix(produced)), valid, stateSize, reinitStatus)
            }

            func runApple() -> (status: Int32, bytes: [UInt8], valid: Int32, stateSize: Int, reinitStatus: Int32) {
                // The buffer is intentionally leaked: destroying a state-buffer stream releases the
                // state memory inside the reference implementation, so the caller must not free it.
                let buffer = malloc(size)!
                var stream = Compression.compression_stream(
                    dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
                    src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil
                )
                let initStatus = appleInitBuffer(&stream, 0, algorithmValue, buffer, size)
                guard initStatus == 0 else { return (initStatus, [], 0, 0, -99) }
                let validFn = appleSymbol("compression_stream_is_state_valid", as: IsStateValidFn.self)!
                let valid = validFn(buffer)
                let stateSize = appleGetSize(&stream)
                var output = [UInt8](repeating: 0, count: 4096)
                let status: Int32 = input.withUnsafeBufferPointer { source in
                    output.withUnsafeMutableBufferPointer { destination in
                        stream.src_ptr = source.baseAddress!
                        stream.src_size = source.count
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = destination.count
                        return Compression.compression_stream_process(
                            &stream, Int32(Compression.COMPRESSION_STREAM_FINALIZE.rawValue)
                        ).rawValue
                    }
                }
                let produced = 4096 - stream.dst_size
                let reinitStatus = appleReinit(&stream, 0, algorithmValue)
                return (status, Array(output.prefix(produced)), valid, stateSize, reinitStatus)
            }

            let kios = runKios()
            let apple = runApple()
            XCTAssertEqual(kios.status, apple.status, "process status algorithm \(String(algorithmValue, radix: 16))")
            XCTAssertEqual(kios.valid, apple.valid, "state validity algorithm \(String(algorithmValue, radix: 16))")
            XCTAssertEqual(kios.stateSize, apple.stateSize, "state size algorithm \(String(algorithmValue, radix: 16))")
            XCTAssertEqual(kios.reinitStatus, apple.reinitStatus, "reinit status algorithm \(String(algorithmValue, radix: 16))")

            var kiosRoundtrip = [UInt8](repeating: 0, count: 4096)
            let kiosDecoded = kios.bytes.withUnsafeBufferPointer { source in
                kiosRoundtrip.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, destination.count, source.baseAddress!, source.count, nil,
                        KCompression.compression_algorithm(rawValue: algorithmValue)
                    )
                }
            }
            XCTAssertEqual(Array(kiosRoundtrip.prefix(kiosDecoded)), input, "roundtrip algorithm \(String(algorithmValue, radix: 16))")
        }
    }

    func testIdentifyAlgorithmMatchesApple() throws {
        let apple = try XCTUnwrap(appleSymbol("compression_stream_identify_algorithm", as: IdentifyFn.self))

        func compare(_ bytes: [UInt8], _ label: String) {
            bytes.withUnsafeBufferPointer { buffer in
                let appleResult = apple(buffer.baseAddress!)
                let kiosResult = KCompression.compression_stream_identify_algorithm(buffer.baseAddress!).rawValue
                XCTAssertEqual(kiosResult, appleResult, "identify mismatch for \(label)")
            }
        }

        compare([0x62, 0x76, 0x78, 0x32, 0, 0, 0, 0], "lzfse bvx2")
        compare([0x62, 0x76, 0x78, 0x24, 0, 0, 0, 0], "lzfse bvx$")
        compare([0x62, 0x76, 0x78, 0x2D, 0, 0, 0, 0], "lzfse bvx-")
        compare([0x62, 0x76, 0x78, 0x31, 0, 0, 0, 0], "lzfse bvx1")
        compare([0x62, 0x76, 0x78, 0x6E, 0, 0, 0, 0], "lzfse bvxn")
        compare([0x62, 0x76, 0x34, 0x31, 0, 0, 0, 0], "lz4 bv41")
        compare([0x62, 0x76, 0x34, 0x2D, 0, 0, 0, 0], "lz4 bv4-")
        compare([0x62, 0x76, 0x34, 0x24, 0, 0, 0, 0], "lz4 bv4$")
        compare([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0, 0, 0], "xz")
        compare([0x0E, 0x16, 0x16, 0x0E, 0, 0, 0, 0], "lzvn prefix")
        compare([0x5A, 0x42, 0x4D, 0x04, 0, 0, 0, 0], "lzbitmap")
        compare([0x5A, 0x42, 0x4D, 0xF4, 0, 0, 0, 0], "lzbitmap high nibble")
        compare([0, 0, 0, 0, 0, 0, 0, 0], "zeros")
        compare([0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0], "ff bytes")
        compare([0x62, 0x76, 0x78, 0x33, 0, 0, 0, 0], "bvx3 non-magic")
        compare([0x62, 0x76, 0x34, 0x32, 0, 0, 0, 0], "bv42 non-magic")

        let input = Array(repeating: UInt8(7), count: 2048) + (0..<2048).map { UInt8(truncatingIfNeeded: $0 * 13) }
        for algorithmValue in [UInt32(0x100), 0x801] {
            var compressed = [UInt8](repeating: 0, count: 8192)
            let count = input.withUnsafeBufferPointer { source in
                compressed.withUnsafeMutableBufferPointer { destination in
                    Compression.compression_encode_buffer(
                        destination.baseAddress!, destination.count, source.baseAddress!, source.count, nil,
                        Compression.compression_algorithm(rawValue: algorithmValue)
                    )
                }
            }
            if count > 0 {
                compare(Array(compressed.prefix(count)), "apple-encoded \(String(algorithmValue, radix: 16))")
            }
        }
    }
}
#endif
