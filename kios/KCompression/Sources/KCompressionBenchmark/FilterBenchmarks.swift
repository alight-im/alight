import Foundation
import KCompression

#if canImport(Compression)
import Compression
#endif

/// Times the Swift overlay filters against a reference: an `OutputFilter` written the whole input
/// in one call and an `InputFilter` read to its end, both with the default 64 KiB buffer.
///
/// The reference is the system's filters where the system has them and its library is the
/// benchmark's reference; otherwise it is KCompression's own filters, so both columns of a cell
/// time the same code and the cell reports absolute speed.
struct FilterBenchmarks {
    let measurement: BenchmarkMeasurement
    /// Whether the benchmark's reference side is the system's compression library.
    let referenceIsSystem: Bool

    /// The algorithms with a stream coder: LZFSE, ZLIB, LZ4, LZMA and Brotli.
    static let algorithms: [UInt32] = [0x801, 0x205, 0x100, 0x306, 0xB02]
    static let bufferCapacity = 65_536

    /// A filter run that could not finish; the cell is reported as failed rather than timed.
    private struct Failure: Error {
        let description: String
    }

    private func referenceOutput(_ input: Data, compress: Bool, algorithm: UInt32) throws -> Data {
        #if canImport(Compression)
        if referenceIsSystem { return try Self.platformOutput(input, compress: compress, algorithm: algorithm) }
        #endif
        return try Self.ourOutput(input, compress: compress, algorithm: algorithm)
    }

    private func referenceInput(_ input: Data, compress: Bool, algorithm: UInt32) throws -> Data {
        #if canImport(Compression)
        if referenceIsSystem { return try Self.platformInput(input, compress: compress, algorithm: algorithm) }
        #endif
        return try Self.ourInput(input, compress: compress, algorithm: algorithm)
    }

    #if canImport(Compression)
    private static func platformOutput(_ input: Data, compress: Bool, algorithm: UInt32) throws -> Data {
        guard let algorithm = Compression.Algorithm(rawValue: Compression.compression_algorithm(algorithm)) else {
            throw Failure(description: "no such platform algorithm")
        }
        var output = Data()
        let filter = try Compression.OutputFilter(
            compress ? .compress : .decompress, using: algorithm, bufferCapacity: bufferCapacity
        ) { piece in
            if let piece { output.append(piece) }
        }
        try filter.write(input)
        try filter.finalize()
        return output
    }

    private static func platformInput(_ input: Data, compress: Bool, algorithm: UInt32) throws -> Data {
        guard let algorithm = Compression.Algorithm(rawValue: Compression.compression_algorithm(algorithm)) else {
            throw Failure(description: "no such platform algorithm")
        }
        var offset = 0
        let filter = try Compression.InputFilter<Data>(
            compress ? .compress : .decompress, using: algorithm, bufferCapacity: bufferCapacity
        ) { count in
            let end = min(input.count, offset + count)
            defer { offset = end }
            return input.subdata(in: offset..<end)
        }
        var output = Data()
        while let piece = try filter.readData(ofLength: bufferCapacity) { output.append(piece) }
        return output
    }
    #endif

    private static func ourOutput(_ input: Data, compress: Bool, algorithm: UInt32) throws -> Data {
        guard let algorithm = KCompression.Algorithm(rawValue: KCompression.compression_algorithm(algorithm)) else {
            throw Failure(description: "no such algorithm")
        }
        var output = Data()
        let filter = try KCompression.OutputFilter(
            compress ? .compress : .decompress, using: algorithm, bufferCapacity: bufferCapacity
        ) { piece in
            if let piece { output.append(piece) }
        }
        try filter.write(input)
        try filter.finalize()
        return output
    }

    private static func ourInput(_ input: Data, compress: Bool, algorithm: UInt32) throws -> Data {
        guard let algorithm = KCompression.Algorithm(rawValue: KCompression.compression_algorithm(algorithm)) else {
            throw Failure(description: "no such algorithm")
        }
        var offset = 0
        let filter = try KCompression.InputFilter<Data>(
            compress ? .compress : .decompress, using: algorithm, bufferCapacity: bufferCapacity
        ) { count in
            let end = min(input.count, offset + count)
            defer { offset = end }
            return input.subdata(in: offset..<end)
        }
        var output = Data()
        while let piece = try filter.readData(ofLength: bufferCapacity) { output.append(piece) }
        return output
    }

    /// One cell: the reference's result is the expected one, ours must equal it, then both are timed.
    private func cell(
        filter: String, algorithm: UInt32, operation: String, input: BenchmarkCorpus.Input, source: Data,
        platform: (Data) throws -> Data, ours: (Data) throws -> Data
    ) -> BenchmarkResult {
        let label = filter + String(format: "-0x%03X", algorithm)
        func failed(_ side: String, _ error: any Error) -> BenchmarkResult {
            BenchmarkResult(
                group: "filter", algorithm: label, operation: operation, input: input.name, bytes: input.bytes.count,
                platformSeconds: 1, oursSeconds: 0, exact: "NO", note: "\(side) failed: \(error)")
        }
        let reference: Data
        do {
            reference = try platform(source)
        } catch {
            return failed("platform", error)
        }
        let result: Data
        do {
            result = try ours(source)
        } catch {
            return failed("KCompression", error)
        }
        // A run that fails while being timed counts 0 bytes; both sides succeeded just above on
        // the same input, and the first failure is kept for the note.
        var timingFailure: String?
        func timed(_ run: (Data) throws -> Data) -> Int {
            do {
                return try run(source).count
            } catch {
                if timingFailure == nil { timingFailure = "\(error)" }
                return 0
            }
        }
        let timing = measurement.measure(platform: { timed(platform) }, ours: { timed(ours) })
        return BenchmarkResult(
            group: "filter", algorithm: label, operation: operation, input: input.name, bytes: input.bytes.count,
            platformSeconds: timing.platform, oursSeconds: timing.ours, exact: result == reference ? "yes" : "NO",
            note: timingFailure.map { "failed while timed: \($0)" } ?? "")
    }

    func run(algorithm: UInt32, input: BenchmarkCorpus.Input, selection: BenchmarkSelection) -> [BenchmarkResult] {
        let plain = Data(input.bytes)
        let encoded: Data
        do {
            encoded = try referenceOutput(plain, compress: true, algorithm: algorithm)
        } catch {
            return [
                BenchmarkResult(
                    group: "filter", algorithm: String(format: "0x%03X", algorithm), operation: "encode", input: input.name,
                    bytes: input.bytes.count, platformSeconds: 1, oursSeconds: 0, exact: "NO",
                    note: "platform failed: \(error)")
            ]
        }
        var results = [BenchmarkResult]()
        for (operation, compress, source) in [("encode", true, plain), ("decode", false, encoded)]
        where selection.includes(operation: operation) {
            results.append(cell(
                filter: "output", algorithm: algorithm, operation: operation, input: input, source: source,
                platform: { try referenceOutput($0, compress: compress, algorithm: algorithm) },
                ours: { try Self.ourOutput($0, compress: compress, algorithm: algorithm) }))
            results.append(cell(
                filter: "input", algorithm: algorithm, operation: operation, input: input, source: source,
                platform: { try referenceInput($0, compress: compress, algorithm: algorithm) },
                ours: { try Self.ourInput($0, compress: compress, algorithm: algorithm) }))
        }
        return results
    }
}
