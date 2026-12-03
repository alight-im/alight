import XCTest

@testable import KCompression

#if canImport(Compression)
import Compression

/// Runs the same scripts through the platform's `InputFilter` / `OutputFilter` and KCompression's and
/// requires identical traces: every closure call with its size, every result and error, in order.
final class FilterParityTests: XCTestCase {
    private struct CallbackFailure: Error {}

    /// An output filter of either implementation, reduced to what a script drives.
    private struct OutputHandle {
        let write: ([UInt8]?) throws -> Void
        let finalize: () throws -> Void
    }

    private typealias OutputFactory = (
        _ compress: Bool, _ algorithm: UInt32, _ capacity: Int, _ sink: @escaping (Data?) throws -> Void
    ) throws -> OutputHandle
    private typealias InputFactory = (
        _ compress: Bool, _ algorithm: UInt32, _ capacity: Int, _ source: @escaping (Int) throws -> Data?
    ) throws -> (Int) throws -> Data?

    private static func appleOutput(
        compress: Bool, algorithm: UInt32, capacity: Int, sink: @escaping (Data?) throws -> Void
    ) throws -> OutputHandle {
        let filter = try Compression.OutputFilter(
            compress ? .compress : .decompress,
            using: try XCTUnwrap(Compression.Algorithm(rawValue: Compression.compression_algorithm(algorithm))),
            bufferCapacity: capacity, writingTo: sink)
        return OutputHandle(
            write: { bytes in try filter.write(bytes.map { Data($0) }) }, finalize: { try filter.finalize() })
    }

    private static func kiosOutput(
        compress: Bool, algorithm: UInt32, capacity: Int, sink: @escaping (Data?) throws -> Void
    ) throws -> OutputHandle {
        let filter = try KCompression.OutputFilter(
            compress ? .compress : .decompress,
            using: try XCTUnwrap(KCompression.Algorithm(rawValue: KCompression.compression_algorithm(algorithm))),
            bufferCapacity: capacity, writingTo: sink)
        return OutputHandle(
            write: { bytes in try filter.write(bytes.map { Data($0) }) }, finalize: { try filter.finalize() })
    }

    private static func appleInput(
        compress: Bool, algorithm: UInt32, capacity: Int, source: @escaping (Int) throws -> Data?
    ) throws -> (Int) throws -> Data? {
        let filter = try Compression.InputFilter<Data>(
            compress ? .compress : .decompress,
            using: try XCTUnwrap(Compression.Algorithm(rawValue: Compression.compression_algorithm(algorithm))),
            bufferCapacity: capacity, readingFrom: source)
        return { try filter.readData(ofLength: $0) }
    }

    private static func kiosInput(
        compress: Bool, algorithm: UInt32, capacity: Int, source: @escaping (Int) throws -> Data?
    ) throws -> (Int) throws -> Data? {
        let filter = try KCompression.InputFilter<Data>(
            compress ? .compress : .decompress,
            using: try XCTUnwrap(KCompression.Algorithm(rawValue: KCompression.compression_algorithm(algorithm))),
            bufferCapacity: capacity, readingFrom: source)
        return { try filter.readData(ofLength: $0) }
    }

    /// LZFSE, ZLIB, LZ4, LZMA, Brotli: the algorithms with a stream coder.
    private let streamAlgorithms: [UInt32] = [0x801, 0x205, 0x100, 0x306, 0xB02]
    private let lzbitmap: UInt32 = 0x702

    private func describe(_ error: any Error) -> String {
        if let error = error as? Compression.FilterError { return error == .invalidData ? "invalidData" : "invalidState" }
        if let error = error as? KCompression.FilterError { return error == .invalidData ? "invalidData" : "invalidState" }
        if error is CallbackFailure { return "callbackFailure" }
        return "unexpected \(error)"
    }

    private func payload(_ count: Int) -> [UInt8] {
        var state: UInt32 = 0x5EED_1234
        return (0..<count).map { index in
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return index % 7 < 4 ? UInt8(65 + (index / 13) % 5) : UInt8(truncatingIfNeeded: state)
        }
    }

    /// Writes each element of `writes` (`nil` is a nil write), finalizes `finalizeCount` times, then
    /// drops the filter. The sink throws on its `failingCall`-th call.
    private func outputTrace(
        _ factory: OutputFactory, compress: Bool, algorithm: UInt32, capacity: Int, writes: [[UInt8]?],
        finalizeCount: Int = 1, failingCall: Int = 0
    ) -> (log: [String], bytes: [UInt8]) {
        var log: [String] = []
        var bytes: [UInt8] = []
        var calls = 0
        do {
            let filter = try factory(compress, algorithm, capacity) { data in
                calls += 1
                if calls == failingCall {
                    log.append("sink throws")
                    throw CallbackFailure()
                }
                guard let data else {
                    log.append("sink nil")
                    return
                }
                log.append("sink \(data.count)")
                bytes.append(contentsOf: data)
            }
            for write in writes {
                do {
                    try filter.write(write)
                    log.append("write ok")
                } catch {
                    log.append("write \(describe(error))")
                }
            }
            for _ in 0..<finalizeCount {
                do {
                    try filter.finalize()
                    log.append("finalize ok")
                } catch {
                    log.append("finalize \(describe(error))")
                }
            }
            log.append("drop")
        } catch {
            log.append("init \(describe(error))")
        }
        return (log, bytes)
    }

    /// Reads each length of `reads`. The source hands out `input` in pieces of at most `chunk`
    /// bytes, returns empty data on its first call when `emptyFirst`, and throws on its
    /// `failingCall`-th call.
    private func inputTrace(
        _ factory: InputFactory, compress: Bool, algorithm: UInt32, capacity: Int, input: [UInt8],
        chunk: Int = .max, reads: [Int], emptyFirst: Bool = false, failingCall: Int = 0
    ) -> (log: [String], bytes: [UInt8]) {
        var log: [String] = []
        var bytes: [UInt8] = []
        var offset = 0
        var calls = 0
        do {
            let read = try factory(compress, algorithm, capacity) { requested in
                calls += 1
                if calls == failingCall {
                    log.append("source(\(requested)) throws")
                    throw CallbackFailure()
                }
                if emptyFirst, calls == 1 {
                    log.append("source(\(requested)) empty")
                    return Data()
                }
                guard offset < input.count else {
                    log.append("source(\(requested)) nil")
                    return nil
                }
                let end = Swift.min(input.count, offset + Swift.min(requested, chunk))
                defer { offset = end }
                log.append("source(\(requested)) \(end - offset)")
                return Data(input[offset..<end])
            }
            for length in reads {
                do {
                    if let data = try read(length) {
                        log.append("read(\(length)) \(data.count)")
                        bytes.append(contentsOf: data)
                    } else {
                        log.append("read(\(length)) nil")
                    }
                } catch {
                    log.append("read(\(length)) \(describe(error))")
                }
            }
        } catch {
            log.append("init \(describe(error))")
        }
        return (log, bytes)
    }

    private func assertOutputParity(
        _ label: String, compress: Bool, algorithm: UInt32, capacity: Int, writes: [[UInt8]?],
        finalizeCount: Int = 1, failingCall: Int = 0, file: StaticString = #filePath, line: UInt = #line
    ) {
        let apple = outputTrace(
            Self.appleOutput, compress: compress, algorithm: algorithm, capacity: capacity, writes: writes,
            finalizeCount: finalizeCount, failingCall: failingCall)
        let kios = outputTrace(
            Self.kiosOutput, compress: compress, algorithm: algorithm, capacity: capacity, writes: writes,
            finalizeCount: finalizeCount, failingCall: failingCall)
        let name = "\(label), algorithm 0x\(String(algorithm, radix: 16))"
        XCTAssertEqual(kios.log, apple.log, "\(name): trace", file: file, line: line)
        XCTAssertTrue(kios.bytes == apple.bytes, "\(name): output bytes", file: file, line: line)
    }

    private func assertInputParity(
        _ label: String, compress: Bool, algorithm: UInt32, capacity: Int, input: [UInt8], chunk: Int = .max,
        reads: [Int], emptyFirst: Bool = false, failingCall: Int = 0, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let apple = inputTrace(
            Self.appleInput, compress: compress, algorithm: algorithm, capacity: capacity, input: input,
            chunk: chunk, reads: reads, emptyFirst: emptyFirst, failingCall: failingCall)
        let kios = inputTrace(
            Self.kiosInput, compress: compress, algorithm: algorithm, capacity: capacity, input: input,
            chunk: chunk, reads: reads, emptyFirst: emptyFirst, failingCall: failingCall)
        let name = "\(label), algorithm 0x\(String(algorithm, radix: 16))"
        XCTAssertEqual(kios.log, apple.log, "\(name): trace", file: file, line: line)
        XCTAssertTrue(kios.bytes == apple.bytes, "\(name): output bytes", file: file, line: line)
    }

    /// The platform's own compressed form of `bytes`, as input for the decompression scripts.
    private func appleCompressed(_ bytes: [UInt8], algorithm: UInt32) -> [UInt8] {
        outputTrace(Self.appleOutput, compress: true, algorithm: algorithm, capacity: 65_536, writes: [bytes]).bytes
    }

    func testOutputFilterCompressionMatchesApple() {
        let source = payload(5000)
        for algorithm in streamAlgorithms + [lzbitmap] {
            assertOutputParity("zero capacity", compress: true, algorithm: algorithm, capacity: 0, writes: [])
            assertOutputParity("one write", compress: true, algorithm: algorithm, capacity: 100, writes: [source])
            assertOutputParity(
                "two writes, finalized twice", compress: true, algorithm: algorithm, capacity: 100,
                writes: [Array(source[..<10]), Array(source[10...])], finalizeCount: 2)
            assertOutputParity(
                "nil write then more data", compress: true, algorithm: algorithm, capacity: 65_536,
                writes: [source, nil, nil, source, nil])
            assertOutputParity(
                "empty write then more data", compress: true, algorithm: algorithm, capacity: 64,
                writes: [source, [], source])
            assertOutputParity(
                "dropped without finalizing", compress: true, algorithm: algorithm, capacity: 64, writes: [source],
                finalizeCount: 0)
            assertOutputParity("no input", compress: true, algorithm: algorithm, capacity: 64, writes: [])
            assertOutputParity(
                "sink fails mid-stream, then dropped", compress: true, algorithm: algorithm, capacity: 64,
                writes: Array(repeating: source, count: 40), failingCall: 2)
            assertOutputParity(
                "sink fails, finalized again", compress: true, algorithm: algorithm, capacity: 64, writes: [source],
                finalizeCount: 2, failingCall: 1)
        }
    }

    func testOutputFilterDecompressionMatchesApple() {
        let source = payload(5000)
        for algorithm in streamAlgorithms {
            let encoded = appleCompressed(source, algorithm: algorithm)
            let half = encoded.count / 2
            assertOutputParity("whole stream", compress: false, algorithm: algorithm, capacity: 300, writes: [encoded])
            assertOutputParity(
                "stream in two writes", compress: false, algorithm: algorithm, capacity: 300,
                writes: [Array(encoded[..<half]), Array(encoded[half...])])
            assertOutputParity(
                "truncated stream", compress: false, algorithm: algorithm, capacity: 300,
                writes: [Array(encoded[..<half])])
            assertOutputParity(
                "damaged stream", compress: false, algorithm: algorithm, capacity: 300,
                writes: [[UInt8](repeating: 0xFF, count: 20), [1]], finalizeCount: 2)
            assertOutputParity("no input", compress: false, algorithm: algorithm, capacity: 300, writes: [])
            assertOutputParity(
                "finalized then written", compress: false, algorithm: algorithm, capacity: 300,
                writes: [encoded, nil, nil, encoded, nil])
        }
        // Input past the end of the stream: LZFSE and ZLIB take it; the LZ4, LZMA and Brotli streams
        // neither consume it nor fail, so the platform's filter never returns from the write.
        for algorithm in [0x801, 0x205] as [UInt32] {
            let encoded = appleCompressed(source, algorithm: algorithm)
            assertOutputParity(
                "trailing bytes", compress: false, algorithm: algorithm, capacity: 300,
                writes: [encoded + [1, 2, 3, 4, 5], [9, 9]])
            assertOutputParity(
                "stream written twice", compress: false, algorithm: algorithm, capacity: 300,
                writes: [encoded, encoded])
        }
    }

    func testInputFilterCompressionMatchesApple() {
        let source = payload(5000)
        for algorithm in streamAlgorithms + [lzbitmap] {
            assertInputParity(
                "zero capacity", compress: true, algorithm: algorithm, capacity: 0, input: source, reads: [10])
            assertInputParity(
                "mixed read lengths", compress: true, algorithm: algorithm, capacity: 1000, input: source,
                reads: [10, 100, 100_000, 5, 5])
            assertInputParity(
                "short source pieces", compress: true, algorithm: algorithm, capacity: 100, input: source,
                chunk: 33, reads: Array(repeating: 700, count: 11))
            assertInputParity(
                "empty first piece", compress: true, algorithm: algorithm, capacity: 100, input: source,
                reads: [50, 50], emptyFirst: true)
            assertInputParity("no input", compress: true, algorithm: algorithm, capacity: 100, input: [], reads: [50, 50])
            assertInputParity(
                "source fails, read again", compress: true, algorithm: algorithm, capacity: 100, input: source,
                reads: [50_000, 50, 50], failingCall: 3)
        }
    }

    func testInputFilterDecompressionMatchesApple() {
        let source = payload(5000)
        for algorithm in streamAlgorithms {
            let encoded = appleCompressed(source, algorithm: algorithm)
            assertInputParity(
                "small source pieces", compress: false, algorithm: algorithm, capacity: 128, input: encoded,
                reads: Array(repeating: 1000, count: 7))
            assertInputParity(
                "one byte then the rest", compress: false, algorithm: algorithm, capacity: 4096, input: encoded,
                chunk: 100, reads: [1, 9999, 9999, 3])
            assertInputParity(
                "truncated stream", compress: false, algorithm: algorithm, capacity: 128,
                input: Array(encoded[..<(encoded.count / 2)]), reads: [9999, 9999, 9999])
            assertInputParity(
                "trailing bytes", compress: false, algorithm: algorithm, capacity: 128,
                input: encoded + [1, 2, 3, 4, 5, 6, 7, 8, 9], reads: [9999, 9999, 9999])
            assertInputParity(
                "damaged stream", compress: false, algorithm: algorithm, capacity: 128,
                input: [UInt8](repeating: 0xFF, count: 40), reads: [9999, 9999])
            assertInputParity("no input", compress: false, algorithm: algorithm, capacity: 128, input: [], reads: [9999, 9999])
            assertInputParity(
                "empty first piece", compress: false, algorithm: algorithm, capacity: 128, input: encoded,
                reads: [9999, 9999], emptyFirst: true)
        }
    }

    /// With the compatibility switch off, a write past the end of an LZ4, LZMA or Brotli stream
    /// returns and the extra data is ignored.
    func testOutputFilterWritePastStreamEndReturnsWithoutCompatibility() throws {
        let source = payload(5000)
        for algorithm in [UInt32(0x100), 0x306, 0xB02] {
            let compressed = appleCompressed(source, algorithm: algorithm)
            var decoded: [UInt8] = []
            try CompressionCompatibility.$outputFilterWriteNeverReturnsPastStreamEnd27.withValue(false) {
                let filter = try KCompression.OutputFilter(
                    .decompress, using: XCTUnwrap(KCompression.Algorithm(rawValue: KCompression.compression_algorithm(algorithm)))
                ) { data in
                    if let data { decoded.append(contentsOf: data) }
                }
                try filter.write(Data(compressed + [1, 2, 3]))
                try filter.write(Data(compressed))
                try filter.finalize()
            }
            XCTAssertTrue(decoded == source, "algorithm \(algorithm)")
        }
    }

    /// Any `DataProtocol` type carries the input, not only `Data`.
    func testFiltersAcceptByteArrays() throws {
        let source = payload(5000)
        var encoded: [UInt8] = []
        let output = try KCompression.OutputFilter(.compress, using: .zlib, bufferCapacity: 256) { data in
            if let data { encoded.append(contentsOf: data) }
        }
        try output.write(Array(source[..<1200]))
        try output.write(source[1200...])
        try output.finalize()
        XCTAssertTrue(encoded == appleCompressed(source, algorithm: 0x205))

        var pieces = [Array(source[..<1200]), Array(source[1200...])][...]
        let input = try KCompression.InputFilter<[UInt8]>(.compress, using: .zlib, bufferCapacity: 256) { _ in
            pieces.popFirst()
        }
        var pulled: [UInt8] = []
        while let data = try input.readData(ofLength: 300) { pulled.append(contentsOf: data) }
        XCTAssertTrue(pulled == encoded)
    }
}
#endif
