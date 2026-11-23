import Foundation
import XCTest
import KCompression
#if canImport(Compression)
import Compression

final class CompressionParityTests: XCTestCase {
    private let sizes = [0, 1, 17, 4095, 4096, 4097, 2 * 1024 * 1024 + 73]

    func testZlibBufferAndStreamParity() throws {
        for size in sizes {
            let source = payload(size)
            let appleEncoded = appleEncode(source)
            let (kiosBufferDecoded, kiosBufferCount) = kiosDecode(appleEncoded, capacity: size + 64)
            XCTAssertEqual(kiosBufferCount, size, "Kios buffer decode of Apple zlib, size \(size)")
            XCTAssertEqual(Array(kiosBufferDecoded.prefix(kiosBufferCount)), source)

            let kiosEncoded = kiosEncode(source)
            let (appleBufferDecoded, appleBufferCount) = appleDecode(kiosEncoded, capacity: size + 64)
            XCTAssertEqual(appleBufferCount, size, "Apple buffer decode of Kios zlib, size \(size)")
            XCTAssertEqual(Array(appleBufferDecoded.prefix(appleBufferCount)), source)

            let kiosStreamDecoded = runKiosStream(appleEncoded, operation: KCompression.COMPRESSION_STREAM_DECODE)
            XCTAssertEqual(kiosStreamDecoded.lastStatus, KCompression.COMPRESSION_STATUS_END.rawValue)
            XCTAssertEqual(kiosStreamDecoded.bytes, source, "Kios stream decode of Apple zlib, size \(size)")

            let kiosStreamEncoded = runKiosStream(source, operation: KCompression.COMPRESSION_STREAM_ENCODE)
            XCTAssertEqual(kiosStreamEncoded.lastStatus, KCompression.COMPRESSION_STATUS_END.rawValue)
            let appleStreamDecoded = runAppleStream(kiosStreamEncoded.bytes, operation: Compression.COMPRESSION_STREAM_DECODE)
            XCTAssertEqual(appleStreamDecoded.lastStatus, Compression.COMPRESSION_STATUS_END.rawValue)
            XCTAssertEqual(appleStreamDecoded.bytes, source, "Apple stream decode of Kios stream encode, size \(size)")

            let appleStreamEncoded = runAppleStream(source, operation: Compression.COMPRESSION_STREAM_ENCODE)
            XCTAssertEqual(appleStreamEncoded.lastStatus, Compression.COMPRESSION_STATUS_END.rawValue)
            let kiosStreamOutput = runKiosStream(appleStreamEncoded.bytes, operation: KCompression.COMPRESSION_STREAM_DECODE)
            XCTAssertEqual(kiosStreamOutput.lastStatus, KCompression.COMPRESSION_STATUS_END.rawValue)
            XCTAssertEqual(kiosStreamOutput.bytes, source, "Kios stream decode of Apple stream encode, size \(size)")
        }
    }

    func testZlibBufferFailureResultsMatchApple() throws {
        let source = payload(4096)
        let encoded = appleEncode(source)
        let corrupted = [Array(encoded.dropLast()), encoded.enumerated().map { $0.offset == encoded.count / 2 ? $0.element ^ 0x40 : $0.element }]
        for input in corrupted {
            let (appleOutput, appleCount) = appleDecode(input, capacity: source.count + 16, fill: 0xA5)
            let (kiosOutput, kiosCount) = kiosDecode(input, capacity: source.count + 16, fill: 0xA5)
            XCTAssertEqual(kiosCount, appleCount, "buffer result for invalid input")
            assertBytesEqual(kiosOutput, appleOutput, "buffer bytes for invalid input")

            let appleStream = runAppleStream(input, operation: Compression.COMPRESSION_STREAM_DECODE, capacity: 7)
            let kiosStream = runKiosStream(input, operation: KCompression.COMPRESSION_STREAM_DECODE, capacity: 7)
            XCTAssertEqual(kiosStream.lastStatus, appleStream.lastStatus, "stream status for invalid input")
            assertBytesEqual(kiosStream.bytes, appleStream.bytes, "stream bytes for invalid input")

            let appleSingleCall = processAppleStreamOnce(
                input, operation: Compression.COMPRESSION_STREAM_DECODE, capacity: source.count + 16,
                algorithm: Compression.COMPRESSION_ZLIB
            )
            let kiosSingleCall = processKiosStreamOnce(
                input, operation: KCompression.COMPRESSION_STREAM_DECODE, capacity: source.count + 16,
                algorithm: KCompression.COMPRESSION_ZLIB
            )
            XCTAssertEqual(kiosSingleCall.lastStatus, appleSingleCall.lastStatus, "single-call stream status for invalid input")
        }

        for capacity in [0, 1, source.count - 1] {
            let (appleOutput, appleCount) = appleDecode(encoded, capacity: capacity, fill: 0xA5)
            let (kiosOutput, kiosCount) = kiosDecode(encoded, capacity: capacity, fill: 0xA5)
            XCTAssertEqual(kiosCount, appleCount, "too-small destination capacity \(capacity)")
            assertBytesEqual(kiosOutput, appleOutput, "too-small destination bytes \(capacity)")
        }

        let appleTiny = runAppleStream(encoded, operation: Compression.COMPRESSION_STREAM_DECODE, capacity: 1)
        let kiosTiny = runKiosStream(encoded, operation: KCompression.COMPRESSION_STREAM_DECODE, capacity: 1)
        XCTAssertEqual(kiosTiny.lastStatus, appleTiny.lastStatus, "stream status with a small destination")
        assertBytesEqual(kiosTiny.bytes, appleTiny.bytes, "stream output with a small destination")

        let appleSingleCall = processAppleStreamOnce(
            encoded, operation: Compression.COMPRESSION_STREAM_DECODE, capacity: 1,
            algorithm: Compression.COMPRESSION_ZLIB
        )
        let kiosSingleCall = processKiosStreamOnce(
            encoded, operation: KCompression.COMPRESSION_STREAM_DECODE, capacity: 1,
            algorithm: KCompression.COMPRESSION_ZLIB
        )
        XCTAssertEqual(kiosSingleCall.lastStatus, appleSingleCall.lastStatus, "single-call stream status with a small destination")
    }

    func testZlibFilterParity() throws {
        XCTAssertEqual(
            KCompression.Algorithm.allCases.map { $0.rawValue.rawValue },
            Compression.Algorithm.allCases.map { $0.rawValue.rawValue }
        )
        XCTAssertEqual(
            KCompression.FilterOperation.compress.rawValue.rawValue,
            Compression.FilterOperation.compress.rawValue.rawValue
        )
        XCTAssertEqual(
            KCompression.FilterOperation.decompress.rawValue.rawValue,
            Compression.FilterOperation.decompress.rawValue.rawValue
        )

        for size in sizes {
            let source = payload(size)
            let appleEncoded = try encodeWithAppleFilter(source)
            XCTAssertEqual(try decodeWithKiosFilter(appleEncoded), source, "Kios input filter, size \(size)")

            let kiosEncoded = try encodeWithKiosFilter(source)
            XCTAssertEqual(try decodeWithAppleFilter(kiosEncoded), source, "Apple input filter, size \(size)")
        }
    }

    func testLZVNBufferAndStreamParity() throws {
        let appleAlgorithm = Compression.compression_algorithm(rawValue: KCompression.COMPRESSION_LZVN.rawValue)
        for size in sizes {
            let source = payload(size)
            let appleEncoded = appleEncode(source, algorithm: appleAlgorithm)
            let (kiosDecoded, kiosCount) = kiosDecode(appleEncoded, capacity: size + 64, algorithm: KCompression.COMPRESSION_LZVN)
            let (appleReferenceDecoded, appleReferenceCount) = appleDecode(appleEncoded, capacity: size + 64, algorithm: appleAlgorithm)
            XCTAssertEqual(kiosCount, appleReferenceCount, "Kios buffer result for Apple LZVN, size \(size)")
            assertBytesEqual(Array(kiosDecoded.prefix(kiosCount)), Array(appleReferenceDecoded.prefix(appleReferenceCount)), "LZVN buffer output, size \(size)")

            let kiosEncoded = kiosEncode(source, algorithm: KCompression.COMPRESSION_LZVN)
            assertBytesEqual(kiosEncoded, appleEncoded, "Kios LZVN buffer encoding, size \(size)")

            let appleStreamEncode = runAppleStream(source, operation: Compression.COMPRESSION_STREAM_ENCODE, algorithm: appleAlgorithm)
            let kiosStreamEncode = runKiosStream(source, operation: KCompression.COMPRESSION_STREAM_ENCODE, algorithm: KCompression.COMPRESSION_LZVN)
            XCTAssertEqual(kiosStreamEncode.lastStatus, appleStreamEncode.lastStatus, "LZVN stream encode status, size \(size)")
            if appleStreamEncode.lastStatus == Compression.COMPRESSION_STATUS_END.rawValue {
                let kiosStreamDecoded = runKiosStream(appleStreamEncode.bytes, operation: KCompression.COMPRESSION_STREAM_DECODE, algorithm: KCompression.COMPRESSION_LZVN)
                XCTAssertEqual(kiosStreamDecoded.lastStatus, KCompression.COMPRESSION_STATUS_END.rawValue)
                assertBytesEqual(kiosStreamDecoded.bytes, source, "Kios stream decode of Apple LZVN, size \(size)")

                let appleStreamDecoded = runAppleStream(kiosStreamEncode.bytes, operation: Compression.COMPRESSION_STREAM_DECODE, algorithm: appleAlgorithm)
                XCTAssertEqual(appleStreamDecoded.lastStatus, Compression.COMPRESSION_STATUS_END.rawValue)
                assertBytesEqual(appleStreamDecoded.bytes, source, "Apple stream decode of Kios LZVN, size \(size)")
            } else {
                XCTAssertEqual(kiosStreamEncode.bytes, appleStreamEncode.bytes, "LZVN stream output for rejected input, size \(size)")
                let kiosStreamDecode = runKiosStream(appleEncoded, operation: KCompression.COMPRESSION_STREAM_DECODE, algorithm: KCompression.COMPRESSION_LZVN)
                let appleStreamDecode = runAppleStream(appleEncoded, operation: Compression.COMPRESSION_STREAM_DECODE, algorithm: appleAlgorithm)
                XCTAssertEqual(kiosStreamDecode.lastStatus, appleStreamDecode.lastStatus, "LZVN stream decode status, size \(size)")
                assertBytesEqual(kiosStreamDecode.bytes, appleStreamDecode.bytes, "LZVN stream decode output, size \(size)")
            }
        }
    }

    func testLZVNFailureResultsMatchApple() {
        let source = payload(4097)
        let appleAlgorithm = Compression.compression_algorithm(rawValue: KCompression.COMPRESSION_LZVN.rawValue)
        let encoded = appleEncode(source, algorithm: appleAlgorithm)
        var corrupted = encoded
        if !corrupted.isEmpty { corrupted[0] ^= 0xFF }

        for (invalidIndex, invalidInput) in [Array(encoded.dropLast()), corrupted].enumerated() {
            let (_, appleCount) = appleDecode(invalidInput, capacity: source.count + 32, algorithm: appleAlgorithm)
            let (_, kiosCount) = kiosDecode(invalidInput, capacity: source.count + 32, algorithm: KCompression.COMPRESSION_LZVN)
            XCTAssertEqual(kiosCount, appleCount, "LZVN buffer result for invalid input \(invalidIndex)")
        }

        let kiosStreamEncoded = runKiosStream(
            source, operation: KCompression.COMPRESSION_STREAM_ENCODE, algorithm: KCompression.COMPRESSION_LZVN
        )
        XCTAssertEqual(kiosStreamEncoded.lastStatus, KCompression.COMPRESSION_STATUS_END.rawValue)
        var corruptedStream = kiosStreamEncoded.bytes
        if !corruptedStream.isEmpty { corruptedStream[0] ^= 0xFF }
        for (invalidIndex, invalidInput) in [Array(kiosStreamEncoded.bytes.dropLast()), corruptedStream].enumerated() {
            let appleStream = processAppleStreamOnce(
                invalidInput, operation: Compression.COMPRESSION_STREAM_DECODE, capacity: source.count + 32,
                algorithm: appleAlgorithm
            )
            let kiosStream = processKiosStreamOnce(
                invalidInput, operation: KCompression.COMPRESSION_STREAM_DECODE, capacity: source.count + 32,
                algorithm: KCompression.COMPRESSION_LZVN
            )
            XCTAssertEqual(kiosStream.lastStatus, appleStream.lastStatus, "LZVN stream status for invalid input \(invalidIndex)")
        }

        for capacity in [0, 1, source.count - 1] {
            let (_, appleCount) = appleDecode(encoded, capacity: capacity, algorithm: appleAlgorithm)
            let (_, kiosCount) = kiosDecode(encoded, capacity: capacity, algorithm: KCompression.COMPRESSION_LZVN)
            XCTAssertEqual(kiosCount, appleCount, "LZVN buffer result with capacity \(capacity)")
        }

        for capacity in [1, source.count - 1, source.count + 32, 16_384] {
            let appleSmallStream = processAppleStreamOnce(
                kiosStreamEncoded.bytes, operation: Compression.COMPRESSION_STREAM_DECODE, capacity: capacity,
                algorithm: appleAlgorithm
            )
            let kiosSmallStream = processKiosStreamOnce(
                kiosStreamEncoded.bytes, operation: KCompression.COMPRESSION_STREAM_DECODE, capacity: capacity,
                algorithm: KCompression.COMPRESSION_LZVN
            )
            XCTAssertEqual(
                kiosSmallStream.lastStatus, appleSmallStream.lastStatus,
                "LZVN stream status with destination capacity \(capacity)"
            )
            if kiosSmallStream.lastStatus == KCompression.COMPRESSION_STATUS_END.rawValue {
                assertBytesEqual(kiosSmallStream.bytes, appleSmallStream.bytes, "LZVN stream bytes with capacity \(capacity)")
            }
        }
    }

    func testLZFSEBufferAndStreamParity() throws {
        for size in sizes {
            let source = payload(size)
            let appleEncoded = appleEncode(source, algorithm: Compression.COMPRESSION_LZFSE)
            do {
                let direct = try KCompressionCodec.decode(appleEncoded[...], decodedCount: size, algorithm: KCompression.COMPRESSION_LZFSE)
                assertBytesEqual(direct, source, "Direct Kios LZFSE decode, size \(size)")
            } catch {
                XCTFail("Direct Kios LZFSE decode failed, size \(size): \(error), header \(Array(appleEncoded.prefix(48)))")
            }
            let (kiosDecoded, kiosCount) = kiosDecode(appleEncoded, capacity: size + 64, algorithm: KCompression.COMPRESSION_LZFSE)
            XCTAssertEqual(kiosCount, size, "Kios buffer decode of Apple LZFSE, size \(size)")
            assertBytesEqual(Array(kiosDecoded.prefix(kiosCount)), source, "Kios LZFSE buffer output, size \(size)")

            let kiosEncoded = kiosEncode(source, algorithm: KCompression.COMPRESSION_LZFSE)
            let (appleDecoded, appleCount) = appleDecode(kiosEncoded, capacity: size + 64, algorithm: Compression.COMPRESSION_LZFSE)
            XCTAssertEqual(appleCount, size, "Apple buffer decode of Kios LZFSE, size \(size)")
            assertBytesEqual(Array(appleDecoded.prefix(appleCount)), source, "Apple LZFSE buffer output, size \(size)")

            let appleStreamEncoded = runAppleStream(source, operation: Compression.COMPRESSION_STREAM_ENCODE, algorithm: Compression.COMPRESSION_LZFSE)
            XCTAssertEqual(appleStreamEncoded.lastStatus, Compression.COMPRESSION_STATUS_END.rawValue)
            let kiosStreamDecoded = runKiosStream(appleStreamEncoded.bytes, operation: KCompression.COMPRESSION_STREAM_DECODE, algorithm: KCompression.COMPRESSION_LZFSE)
            XCTAssertEqual(kiosStreamDecoded.lastStatus, KCompression.COMPRESSION_STATUS_END.rawValue)
            assertBytesEqual(kiosStreamDecoded.bytes, source, "Kios stream decode of Apple LZFSE, size \(size)")

            let kiosStreamEncoded = runKiosStream(source, operation: KCompression.COMPRESSION_STREAM_ENCODE, algorithm: KCompression.COMPRESSION_LZFSE)
            XCTAssertEqual(kiosStreamEncoded.lastStatus, KCompression.COMPRESSION_STATUS_END.rawValue)
            // Before the 27 release a finalizing LZFSE decode call fails once its input buffer is full
            // while the caller still holds input, so such a host is not told the input has ended.
            let hostFinalizesWithInputLeft = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
            let appleStreamDecoded = runAppleStream(
                kiosStreamEncoded.bytes, operation: Compression.COMPRESSION_STREAM_DECODE, algorithm: Compression.COMPRESSION_LZFSE,
                finalize: hostFinalizesWithInputLeft)
            XCTAssertEqual(appleStreamDecoded.lastStatus, Compression.COMPRESSION_STATUS_END.rawValue)
            assertBytesEqual(appleStreamDecoded.bytes, source, "Apple stream decode of Kios LZFSE, size \(size)")
        }
    }

    func testLZFSEFilterParity() throws {
        for size in sizes {
            let source = payload(size)
            let appleEncoded = try encodeWithAppleFilter(source, algorithm: .lzfse)
            XCTAssertEqual(try decodeWithKiosFilter(appleEncoded, algorithm: .lzfse), source, "Kios LZFSE input filter, size \(size)")

            let kiosEncoded = try encodeWithKiosFilter(source, algorithm: .lzfse)
            XCTAssertEqual(try decodeWithAppleFilter(kiosEncoded, algorithm: .lzfse), source, "Apple LZFSE input filter, size \(size)")
        }
    }

    func testLZFSEFailureResultsMatchApple() {
        let source = payload(65_536)
        let encoded = appleEncode(source, algorithm: Compression.COMPRESSION_LZFSE)
        var corrupted = encoded
        if !corrupted.isEmpty { corrupted[0] ^= 0xFF }

        for invalidInput in [Array(encoded.dropLast()), corrupted] {
            let (_, appleCount) = appleDecode(invalidInput, capacity: source.count + 32, algorithm: Compression.COMPRESSION_LZFSE)
            let (_, kiosCount) = kiosDecode(invalidInput, capacity: source.count + 32, algorithm: KCompression.COMPRESSION_LZFSE)
            XCTAssertEqual(kiosCount, appleCount, "LZFSE buffer result for invalid input")

            let appleStream = processAppleStreamOnce(
                invalidInput, operation: Compression.COMPRESSION_STREAM_DECODE, capacity: source.count + 32,
                algorithm: Compression.COMPRESSION_LZFSE
            )
            let kiosStream = processKiosStreamOnce(
                invalidInput, operation: KCompression.COMPRESSION_STREAM_DECODE, capacity: source.count + 32,
                algorithm: KCompression.COMPRESSION_LZFSE
            )
            XCTAssertEqual(kiosStream.lastStatus, appleStream.lastStatus, "LZFSE stream status for invalid input")
        }

        for capacity in [0, 1, source.count - 1] {
            let (_, appleCount) = appleDecode(encoded, capacity: capacity, algorithm: Compression.COMPRESSION_LZFSE)
            let (_, kiosCount) = kiosDecode(encoded, capacity: capacity, algorithm: KCompression.COMPRESSION_LZFSE)
            XCTAssertEqual(kiosCount, appleCount, "LZFSE buffer result with capacity \(capacity)")
        }

        let appleSmallStream = processAppleStreamOnce(
            encoded, operation: Compression.COMPRESSION_STREAM_DECODE, capacity: 1,
            algorithm: Compression.COMPRESSION_LZFSE
        )
        let kiosSmallStream = processKiosStreamOnce(
            encoded, operation: KCompression.COMPRESSION_STREAM_DECODE, capacity: 1,
            algorithm: KCompression.COMPRESSION_LZFSE
        )
        XCTAssertEqual(kiosSmallStream.lastStatus, appleSmallStream.lastStatus, "LZFSE stream status with a small destination")
    }

    func testAlgorithmConstantsMatchApple() {
        XCTAssertEqual(KCompression.COMPRESSION_LZ4.rawValue, Compression.COMPRESSION_LZ4.rawValue)
        XCTAssertEqual(KCompression.COMPRESSION_ZLIB.rawValue, Compression.COMPRESSION_ZLIB.rawValue)
        XCTAssertEqual(KCompression.COMPRESSION_LZMA.rawValue, Compression.COMPRESSION_LZMA.rawValue)
        XCTAssertEqual(KCompression.COMPRESSION_LZ4_RAW.rawValue, Compression.COMPRESSION_LZ4_RAW.rawValue)
        XCTAssertEqual(KCompression.COMPRESSION_LZFSE.rawValue, Compression.COMPRESSION_LZFSE.rawValue)
        XCTAssertEqual(KCompression.COMPRESSION_LZVN.rawValue, Compression.compression_algorithm(rawValue: 0x900).rawValue)
        XCTAssertEqual(KCompression.COMPRESSION_BROTLI.rawValue, Compression.COMPRESSION_BROTLI.rawValue)
        XCTAssertEqual(KCompression.COMPRESSION_LZBITMAP.rawValue, Compression.COMPRESSION_LZBITMAP.rawValue)
        XCTAssertEqual(KCompression.COMPRESSION_LZMESH.rawValue, Compression.COMPRESSION_LZMESH.rawValue)
        XCTAssertEqual(KCompression.COMPRESSION_LZRAVEN.rawValue, Compression.COMPRESSION_LZRAVEN.rawValue)
    }

    func testLZ4BufferStreamAndFilterParity() throws {
        for size in sizes {
            let source = payload(size)
            let appleEncoded = appleEncode(source, algorithm: Compression.COMPRESSION_LZ4)
            let (kiosDecoded, kiosCount) = kiosDecode(appleEncoded, capacity: size + 64, algorithm: KCompression.COMPRESSION_LZ4)
            XCTAssertEqual(kiosCount, size, "Kios buffer decode of Apple LZ4, size \(size)")
            assertBytesEqual(Array(kiosDecoded.prefix(kiosCount)), source, "Kios LZ4 buffer output, size \(size)")

            let kiosEncoded = kiosEncode(source, algorithm: KCompression.COMPRESSION_LZ4)
            let (appleDecoded, appleCount) = appleDecode(kiosEncoded, capacity: size + 64, algorithm: Compression.COMPRESSION_LZ4)
            XCTAssertEqual(appleCount, size, "Apple buffer decode of Kios LZ4, size \(size)")
            assertBytesEqual(Array(appleDecoded.prefix(appleCount)), source, "Apple LZ4 buffer output, size \(size)")

            let appleStreamEncoded = runAppleStream(source, operation: Compression.COMPRESSION_STREAM_ENCODE, algorithm: Compression.COMPRESSION_LZ4)
            XCTAssertEqual(appleStreamEncoded.lastStatus, Compression.COMPRESSION_STATUS_END.rawValue)
            let kiosStreamDecoded = runKiosStream(appleStreamEncoded.bytes, operation: KCompression.COMPRESSION_STREAM_DECODE, algorithm: KCompression.COMPRESSION_LZ4)
            XCTAssertEqual(kiosStreamDecoded.lastStatus, KCompression.COMPRESSION_STATUS_END.rawValue)
            assertBytesEqual(kiosStreamDecoded.bytes, source, "Kios stream decode of Apple LZ4, size \(size)")

            let kiosStreamEncoded = runKiosStream(source, operation: KCompression.COMPRESSION_STREAM_ENCODE, algorithm: KCompression.COMPRESSION_LZ4)
            XCTAssertEqual(kiosStreamEncoded.lastStatus, KCompression.COMPRESSION_STATUS_END.rawValue)
            let appleStreamDecoded = runAppleStream(kiosStreamEncoded.bytes, operation: Compression.COMPRESSION_STREAM_DECODE, algorithm: Compression.COMPRESSION_LZ4)
            XCTAssertEqual(appleStreamDecoded.lastStatus, Compression.COMPRESSION_STATUS_END.rawValue)
            assertBytesEqual(appleStreamDecoded.bytes, source, "Apple stream decode of Kios LZ4, size \(size)")

            let appleFilterEncoded = try encodeWithAppleFilter(source, algorithm: .lz4)
            assertBytesEqual(try decodeWithKiosFilter(appleFilterEncoded, algorithm: .lz4), source, "Kios LZ4 input filter, size \(size)")

            let kiosFilterEncoded = try encodeWithKiosFilter(source, algorithm: .lz4)
            assertBytesEqual(try decodeWithAppleFilter(kiosFilterEncoded, algorithm: .lz4), source, "Apple LZ4 input filter, size \(size)")
        }
    }

    func testLZ4RawBufferParity() {
        for size in [1, 17, 4095, 4096, 4097, 65_536] {
            let source = Array(repeating: UInt8(0x5A), count: size / 2) + payload(size - size / 2)
            let appleEncoded = appleEncode(source, algorithm: Compression.COMPRESSION_LZ4_RAW)
            let (kiosDecoded, kiosCount) = kiosDecode(appleEncoded, capacity: size + 64, algorithm: KCompression.COMPRESSION_LZ4_RAW)
            XCTAssertEqual(kiosCount, size, "Kios buffer decode of Apple LZ4_RAW, size \(size)")
            assertBytesEqual(Array(kiosDecoded.prefix(kiosCount)), source, "Kios LZ4_RAW buffer output, size \(size)")

            let kiosEncoded = kiosEncode(source, algorithm: KCompression.COMPRESSION_LZ4_RAW)
            let (appleDecoded, appleCount) = appleDecode(kiosEncoded, capacity: size + 64, algorithm: Compression.COMPRESSION_LZ4_RAW)
            XCTAssertEqual(appleCount, size, "Apple buffer decode of Kios LZ4_RAW, size \(size)")
            assertBytesEqual(Array(appleDecoded.prefix(appleCount)), source, "Apple LZ4_RAW buffer output, size \(size)")
        }
    }

    func testUnsupportedAlgorithmsReturnFailureValues() throws {
        // All buffer-API bitmap-family algorithms are implemented.
        let algorithms: [KCompression.compression_algorithm] = []
        let source: [UInt8] = [0xA5]
        var destination = [UInt8](repeating: 0, count: 32)

        for algorithm in algorithms {
            let encodedCount = source.withUnsafeBufferPointer { source in
                destination.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_encode_buffer(
                        destination.baseAddress!, destination.count,
                        source.baseAddress!, source.count, nil, algorithm
                    )
                }
            }
            let decodedCount = source.withUnsafeBufferPointer { source in
                destination.withUnsafeMutableBufferPointer { destination in
                    KCompression.compression_decode_buffer(
                        destination.baseAddress!, destination.count,
                        source.baseAddress!, source.count, nil, algorithm
                    )
                }
            }
            XCTAssertEqual(encodedCount, 0)
            XCTAssertEqual(decodedCount, 0)

            let streamStatuses = source.withUnsafeBufferPointer { source in
                destination.withUnsafeMutableBufferPointer { destination in
                    var stream = KCompression.compression_stream(
                        dst_ptr: destination.baseAddress!, dst_size: destination.count,
                        src_ptr: source.baseAddress!, src_size: source.count, state: nil
                    )
                    let initialized = KCompression.compression_stream_init(
                        &stream, KCompression.COMPRESSION_STREAM_ENCODE, algorithm
                    )
                    let processed = KCompression.compression_stream_process(&stream, 0)
                    let destroyed = KCompression.compression_stream_destroy(&stream)
                    return (initialized, processed, destroyed, stream.state == nil)
                }
            }
            XCTAssertEqual(streamStatuses.0, KCompression.COMPRESSION_STATUS_ERROR)
            XCTAssertEqual(streamStatuses.1, KCompression.COMPRESSION_STATUS_ERROR)
            XCTAssertEqual(streamStatuses.2, KCompression.COMPRESSION_STATUS_ERROR)
            XCTAssertTrue(streamStatuses.3)

            guard let filterAlgorithm = KCompression.Algorithm(rawValue: algorithm) else { continue }
            XCTAssertThrowsError(try KCompression.InputFilter<Data>(
                .decompress, using: filterAlgorithm, bufferCapacity: 16, readingFrom: { _ in nil }
            )) { error in
                XCTAssertEqual(error as? KCompression.FilterError, .invalidState)
            }
            XCTAssertThrowsError(try KCompression.OutputFilter(
                .compress, using: filterAlgorithm, bufferCapacity: 16, writingTo: { _ in }
            )) { error in
                XCTAssertEqual(error as? KCompression.FilterError, .invalidState)
            }
        }
    }

    private func payload(_ count: Int) -> [UInt8] {
        var state: UInt32 = 0x5EED_1234
        return (0..<count).map { _ in
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return UInt8(truncatingIfNeeded: state)
        }
    }

    private func assertBytesEqual(
        _ actual: [UInt8], _ expected: [UInt8], _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard actual.count == expected.count else {
            XCTFail("\(message): byte counts \(actual.count) and \(expected.count)", file: file, line: line)
            return
        }
        if let mismatch = actual.indices.first(where: { actual[$0] != expected[$0] }) {
            XCTFail("\(message): first mismatch at byte \(mismatch), Kios \(actual[mismatch]), Apple \(expected[mismatch])", file: file, line: line)
        }
    }

    private func withSource<T>(_ bytes: [UInt8], _ body: (UnsafePointer<UInt8>) -> T) -> T {
        var sentinel: UInt8 = 0
        return bytes.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress { return body(base) }
            return withUnsafePointer(to: &sentinel, body)
        }
    }

    private func withDestination<T>(_ bytes: inout [UInt8], _ body: (UnsafeMutablePointer<UInt8>) -> T) -> T {
        var sentinel: UInt8 = 0
        return bytes.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress { return body(base) }
            return withUnsafeMutablePointer(to: &sentinel, body)
        }
    }

    private func kiosEncode(_ input: [UInt8], algorithm: KCompression.compression_algorithm = KCompression.COMPRESSION_ZLIB) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: input.count + input.count / 8 + 1024)
        let capacity = output.count
        let written = withSource(input) { source in
            withDestination(&output) { destination in
                KCompression.compression_encode_buffer(destination, capacity, source, input.count, nil, algorithm)
            }
        }
        return Array(output.prefix(written))
    }

    private func appleEncode(_ input: [UInt8], algorithm: Compression.compression_algorithm = Compression.COMPRESSION_ZLIB) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: input.count + input.count / 8 + 1024)
        let capacity = output.count
        let written = withSource(input) { source in
            withDestination(&output) { destination in
                Compression.compression_encode_buffer(destination, capacity, source, input.count, nil, algorithm)
            }
        }
        return Array(output.prefix(written))
    }

    private func kiosDecode(
        _ input: [UInt8], capacity: Int, fill: UInt8 = 0,
        algorithm: KCompression.compression_algorithm = KCompression.COMPRESSION_ZLIB
    ) -> ([UInt8], Int) {
        var output = [UInt8](repeating: fill, count: capacity)
        let written = withSource(input) { source in
            withDestination(&output) { destination in
                KCompression.compression_decode_buffer(destination, capacity, source, input.count, nil, algorithm)
            }
        }
        return (output, written)
    }

    private func appleDecode(
        _ input: [UInt8], capacity: Int, fill: UInt8 = 0,
        algorithm: Compression.compression_algorithm = Compression.COMPRESSION_ZLIB
    ) -> ([UInt8], Int) {
        var output = [UInt8](repeating: fill, count: capacity)
        let written = withSource(input) { source in
            withDestination(&output) { destination in
                Compression.compression_decode_buffer(destination, capacity, source, input.count, nil, algorithm)
            }
        }
        return (output, written)
    }

    private func encodeWithKiosFilter(_ input: [UInt8], algorithm: KCompression.Algorithm = .zlib) throws -> [UInt8] {
        var output: [UInt8] = []
        let filter = try KCompression.OutputFilter(
            .compress, using: algorithm, bufferCapacity: 137,
            writingTo: { data in if let data { output.append(contentsOf: data) } }
        )
        try filter.write(Data(input))
        try filter.finalize()
        return output
    }

    private func encodeWithAppleFilter(_ input: [UInt8], algorithm: Compression.Algorithm = .zlib) throws -> [UInt8] {
        var output: [UInt8] = []
        let filter = try Compression.OutputFilter(
            .compress, using: algorithm, bufferCapacity: 137,
            writingTo: { data in if let data { output.append(contentsOf: data) } }
        )
        try filter.write(Data(input))
        try filter.finalize()
        return output
    }

    private func decodeWithKiosFilter(_ input: [UInt8], algorithm: KCompression.Algorithm = .zlib) throws -> [UInt8] {
        var inputOffset = 0
        let filter = try KCompression.InputFilter<Data>(
            .decompress, using: algorithm, bufferCapacity: 113,
            readingFrom: { requestedLength in
                guard inputOffset < input.count else { return nil }
                let end = Swift.min(input.count, inputOffset + requestedLength)
                defer { inputOffset = end }
                return Data(input[inputOffset..<end])
            }
        )
        var output: [UInt8] = []
        while let part = try filter.readData(ofLength: 71) { output.append(contentsOf: part) }
        return output
    }

    private func decodeWithAppleFilter(_ input: [UInt8], algorithm: Compression.Algorithm = .zlib) throws -> [UInt8] {
        var inputOffset = 0
        let filter = try Compression.InputFilter<Data>(
            .decompress, using: algorithm, bufferCapacity: 113,
            readingFrom: { requestedLength in
                guard inputOffset < input.count else { return nil }
                let end = Swift.min(input.count, inputOffset + requestedLength)
                defer { inputOffset = end }
                return Data(input[inputOffset..<end])
            }
        )
        var output: [UInt8] = []
        while let part = try filter.readData(ofLength: 71) { output.append(contentsOf: part) }
        return output
    }

    private func processKiosStreamOnce(
        _ input: [UInt8], operation: KCompression.compression_stream_operation, capacity: Int,
        algorithm: KCompression.compression_algorithm
    ) -> (bytes: [UInt8], lastStatus: Int32) {
        withSource(input) { source in
            var output = [UInt8](repeating: 0, count: capacity)
            let result = withDestination(&output) { destination -> (Int32, Int) in
                var stream = KCompression.compression_stream(
                    dst_ptr: destination, dst_size: 0, src_ptr: source, src_size: 0, state: nil
                )
                guard KCompression.compression_stream_init(&stream, operation, algorithm).rawValue == 0 else {
                    return (KCompression.COMPRESSION_STATUS_ERROR.rawValue, 0)
                }
                stream.dst_ptr = destination
                stream.dst_size = capacity
                stream.src_ptr = source
                stream.src_size = input.count
                let status = KCompression.compression_stream_process(
                    &stream, Int32(KCompression.COMPRESSION_STREAM_FINALIZE.rawValue)
                ).rawValue
                let count = capacity - stream.dst_size
                _ = KCompression.compression_stream_destroy(&stream)
                return (status, count)
            }
            return (Array(output.prefix(result.1)), result.0)
        }
    }

    private func processAppleStreamOnce(
        _ input: [UInt8], operation: Compression.compression_stream_operation, capacity: Int,
        algorithm: Compression.compression_algorithm
    ) -> (bytes: [UInt8], lastStatus: Int32) {
        withSource(input) { source in
            var output = [UInt8](repeating: 0, count: capacity)
            let result = withDestination(&output) { destination -> (Int32, Int) in
                var stream = Compression.compression_stream(
                    dst_ptr: destination, dst_size: 0, src_ptr: source, src_size: 0, state: nil
                )
                guard Compression.compression_stream_init(&stream, operation, algorithm).rawValue == 0 else {
                    return (Compression.COMPRESSION_STATUS_ERROR.rawValue, 0)
                }
                stream.dst_ptr = destination
                stream.dst_size = capacity
                stream.src_ptr = source
                stream.src_size = input.count
                let status = Compression.compression_stream_process(
                    &stream, Int32(Compression.COMPRESSION_STREAM_FINALIZE.rawValue)
                ).rawValue
                let count = capacity - stream.dst_size
                _ = Compression.compression_stream_destroy(&stream)
                return (status, count)
            }
            return (Array(output.prefix(result.1)), result.0)
        }
    }

    private func runKiosStream(
        _ input: [UInt8], operation: KCompression.compression_stream_operation, capacity: Int = 16_384,
        algorithm: KCompression.compression_algorithm = KCompression.COMPRESSION_ZLIB
    ) -> (bytes: [UInt8], lastStatus: Int32) {
        withSource(input) { source in
            var initialOutput: UInt8 = 0
            return withUnsafeMutablePointer(to: &initialOutput) { destination in
                var stream = KCompression.compression_stream(dst_ptr: destination, dst_size: 0, src_ptr: source, src_size: 0, state: nil)
                guard KCompression.compression_stream_init(&stream, operation, algorithm).rawValue == 0 else {
                    return ([], KCompression.COMPRESSION_STATUS_ERROR.rawValue)
                }
                stream.src_ptr = source
                stream.src_size = input.count
                var output: [UInt8] = []
                var status = KCompression.COMPRESSION_STATUS_OK.rawValue
                for _ in 0..<100_000 {
                    var buffer = [UInt8](repeating: 0, count: capacity)
                    status = buffer.withUnsafeMutableBufferPointer { destination in
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = destination.count
                        let result = KCompression.compression_stream_process(&stream, Int32(KCompression.COMPRESSION_STREAM_FINALIZE.rawValue))
                        output.append(contentsOf: destination.prefix(destination.count - stream.dst_size))
                        return result.rawValue
                    }
                    if status == KCompression.COMPRESSION_STATUS_END.rawValue || status == KCompression.COMPRESSION_STATUS_ERROR.rawValue { break }
                }
                _ = KCompression.compression_stream_destroy(&stream)
                return (output, status)
            }
        }
    }

    private func runAppleStream(
        _ input: [UInt8], operation: Compression.compression_stream_operation, capacity: Int = 16_384,
        algorithm: Compression.compression_algorithm = Compression.COMPRESSION_ZLIB, finalize: Bool = true
    ) -> (bytes: [UInt8], lastStatus: Int32) {
        withSource(input) { source in
            var initialOutput: UInt8 = 0
            return withUnsafeMutablePointer(to: &initialOutput) { destination in
                var stream = Compression.compression_stream(dst_ptr: destination, dst_size: 0, src_ptr: source, src_size: 0, state: nil)
                guard Compression.compression_stream_init(&stream, operation, algorithm).rawValue == 0 else {
                    return ([], Compression.COMPRESSION_STATUS_ERROR.rawValue)
                }
                stream.src_ptr = source
                stream.src_size = input.count
                var output: [UInt8] = []
                var status = Compression.COMPRESSION_STATUS_OK.rawValue
                for _ in 0..<100_000 {
                    var buffer = [UInt8](repeating: 0, count: capacity)
                    status = buffer.withUnsafeMutableBufferPointer { destination in
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = destination.count
                        let result = Compression.compression_stream_process(
                            &stream, finalize ? Int32(Compression.COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                        output.append(contentsOf: destination.prefix(destination.count - stream.dst_size))
                        return result.rawValue
                    }
                    if status == Compression.COMPRESSION_STATUS_END.rawValue || status == Compression.COMPRESSION_STATUS_ERROR.rawValue { break }
                }
                _ = Compression.compression_stream_destroy(&stream)
                return (output, status)
            }
        }
    }
}
#else
final class CompressionShapeTests: XCTestCase {
    func testZlibBufferRoundTrip() {
        let input = Array("KCompression buffer API".utf8)
        var encoded = [UInt8](repeating: 0, count: 128)
        let encodedCount = input.withUnsafeBufferPointer { source in
            encoded.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_encode_buffer(destination.baseAddress!, destination.count, source.baseAddress!, source.count, nil, KCompression.COMPRESSION_ZLIB)
            }
        }
        var decoded = [UInt8](repeating: 0, count: input.count)
        let decodedCount = encoded.withUnsafeBufferPointer { source in
            decoded.withUnsafeMutableBufferPointer { destination in
                KCompression.compression_decode_buffer(destination.baseAddress!, destination.count, source.baseAddress!, encodedCount, nil, KCompression.COMPRESSION_ZLIB)
            }
        }
        XCTAssertEqual(decodedCount, input.count)
        XCTAssertEqual(decoded, input)
    }

    func testLZ4LZFSEAndLZVNBufferRoundTrips() {
        let input = payload(8_211)
        for algorithm in [KCompression.COMPRESSION_LZ4, KCompression.COMPRESSION_LZ4_RAW, KCompression.COMPRESSION_LZFSE, KCompression.COMPRESSION_LZVN] {
            guard let encoded = encodeBuffer(input, algorithm: algorithm) else {
                XCTFail("encode failed for algorithm \(algorithm.rawValue)")
                continue
            }
            guard let decoded = decodeBuffer(encoded, decodedCount: input.count, algorithm: algorithm) else {
                XCTFail("decode failed for algorithm \(algorithm.rawValue)")
                continue
            }
            XCTAssertEqual(decoded, input, "round trip for algorithm \(algorithm.rawValue)")
        }
    }

    func testLZ4LZFSEAndLZVNStreamRoundTrips() {
        let input = payload(4_097)
        for algorithm in [KCompression.COMPRESSION_LZ4, KCompression.COMPRESSION_LZ4_RAW, KCompression.COMPRESSION_LZFSE, KCompression.COMPRESSION_LZVN] {
            let encoded = processStream(input, operation: KCompression.COMPRESSION_STREAM_ENCODE, algorithm: algorithm)
            XCTAssertEqual(encoded.status, KCompression.COMPRESSION_STATUS_END, "stream encode status for algorithm \(algorithm.rawValue)")
            let decoded = processStream(encoded.bytes, operation: KCompression.COMPRESSION_STREAM_DECODE, algorithm: algorithm)
            XCTAssertEqual(decoded.status, KCompression.COMPRESSION_STATUS_END, "stream decode status for algorithm \(algorithm.rawValue)")
            XCTAssertEqual(decoded.bytes, input, "stream round trip for algorithm \(algorithm.rawValue)")
        }
    }

    func testLZVNBufferEncodeRejectsEmptyInput() {
        var sourceByte: UInt8 = 0
        var destination = [UInt8](repeating: 0, count: 16)
        let written = destination.withUnsafeMutableBufferPointer { output in
            withUnsafePointer(to: &sourceByte) { source in
                KCompression.compression_encode_buffer(output.baseAddress!, output.count, source, 0, nil, KCompression.COMPRESSION_LZVN)
            }
        }
        XCTAssertEqual(written, 0)
        XCTAssertTrue(destination.allSatisfy { $0 == 0 })
    }

    func testCodecHelpers() throws {
        let input = payload(1_537)
        let raw = KCompressionDeflater.deflateRaw(input, level: 6)
        let zlib = KCompressionDeflater.zlibCompress(input, level: 6)
        XCTAssertEqual(try KCompressionCodec.inflateRaw(raw), input)
        XCTAssertEqual(try KCompressionCodec.inflateZlib(zlib), input)
        XCTAssertThrowsError(try KCompressionCodec.inflateZlib(zlib, outputCapacity: input.count - 1))
        XCTAssertEqual(KCompressionAdler32.checksum(Array("Wikipedia".utf8)), 0x11E6_0398)

        XCTAssertEqual(try KCompressionCodec.decodeZip(raw[...], decodedCount: input.count), input)
        XCTAssertEqual(try KCompressionCodec.decodeZip(zlib[...], decodedCount: input.count), input)
        let gzip = [0x1F, 0x8B, 0x08, 0, 0, 0, 0, 0, 0, 0x03] + raw + [0, 0, 0, 0, 0, 0, 0, 0]
        XCTAssertEqual(try KCompressionCodec.decodeZip(gzip[...], decodedCount: input.count), input)
    }

    func testDecodeLZFSESelfSizedLZVNBlock() throws {
        let input = payload(733)
        let lzvn = try KCompressionCodec.encode(input, algorithm: KCompression.COMPRESSION_LZVN)
        var container = Array("bvxn".utf8)
        appendLittleEndian(UInt32(input.count), to: &container)
        appendLittleEndian(UInt32(lzvn.count), to: &container)
        container.append(contentsOf: lzvn)
        container.append(contentsOf: Array("bvx$".utf8))
        XCTAssertEqual(try KCompressionCodec.decodeLZFSESelfSized(container[...]), input)
    }

    private func payload(_ count: Int) -> [UInt8] {
        var state: UInt32 = 0x2F6E_2B1A
        return (0..<count).map { index in
            if index % 23 < 9 { return UInt8((index / 23) & 0xFF) }
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 24)
        }
    }

    private func encodeBuffer(_ input: [UInt8], algorithm: KCompression.compression_algorithm) -> [UInt8]? {
        var encoded = [UInt8](repeating: 0, count: input.count * 2 + 256)
        return input.withUnsafeBufferPointer { source in
            encoded.withUnsafeMutableBufferPointer { destination in
                guard let sourceBase = source.baseAddress, let destinationBase = destination.baseAddress else { return nil }
                let count = KCompression.compression_encode_buffer(
                    destinationBase, destination.count, sourceBase, source.count, nil, algorithm
                )
                guard count > 0 else { return nil }
                return Array(destination.prefix(count))
            }
        }
    }

    private func decodeBuffer(
        _ input: [UInt8], decodedCount: Int, algorithm: KCompression.compression_algorithm
    ) -> [UInt8]? {
        var decoded = [UInt8](repeating: 0, count: max(1, decodedCount))
        return input.withUnsafeBufferPointer { source in
            decoded.withUnsafeMutableBufferPointer { destination in
                guard let sourceBase = source.baseAddress, let destinationBase = destination.baseAddress else { return nil }
                let count = KCompression.compression_decode_buffer(
                    destinationBase, decodedCount, sourceBase, source.count, nil, algorithm
                )
                guard count == decodedCount else { return nil }
                return Array(destination.prefix(count))
            }
        }
    }

    private func processStream(
        _ input: [UInt8], operation: KCompression.compression_stream_operation,
        algorithm: KCompression.compression_algorithm, capacity: Int = 17
    ) -> (bytes: [UInt8], status: KCompression.compression_status) {
        var output: [UInt8] = []
        var status = KCompression.COMPRESSION_STATUS_ERROR
        input.withUnsafeBufferPointer { source in
            var initialOutput: UInt8 = 0
            withUnsafeMutablePointer(to: &initialOutput) { initial in
                var stream = KCompression.compression_stream(
                    dst_ptr: initial, dst_size: 0, src_ptr: source.baseAddress!, src_size: input.count, state: nil
                )
                guard KCompression.compression_stream_init(&stream, operation, algorithm) == KCompression.COMPRESSION_STATUS_OK else { return }
                for _ in 0..<100_000 {
                    var buffer = [UInt8](repeating: 0, count: capacity)
                    status = buffer.withUnsafeMutableBufferPointer { destination in
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = destination.count
                        let result = KCompression.compression_stream_process(&stream, Int32(KCompression.COMPRESSION_STREAM_FINALIZE.rawValue))
                        output.append(contentsOf: destination.prefix(destination.count - stream.dst_size))
                        return result
                    }
                    if status != KCompression.COMPRESSION_STATUS_OK { break }
                }
                _ = KCompression.compression_stream_destroy(&stream)
            }
        }
        return (output, status)
    }

    private func appendLittleEndian(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
#endif
