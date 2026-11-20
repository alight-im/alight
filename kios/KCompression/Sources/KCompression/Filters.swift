import Foundation

/// An operation performed by a compression filter.
@frozen public enum FilterOperation: RawRepresentable, Hashable, Sendable {
    public typealias RawValue = compression_stream_operation

    case compress
    case decompress

    public init?(rawValue: compression_stream_operation) {
        switch rawValue {
        case COMPRESSION_STREAM_ENCODE: self = .compress
        case COMPRESSION_STREAM_DECODE: self = .decompress
        default: return nil
        }
    }

    public var rawValue: compression_stream_operation {
        switch self {
        case .compress: COMPRESSION_STREAM_ENCODE
        case .decompress: COMPRESSION_STREAM_DECODE
        }
    }
}

/// Errors raised by a compression filter.
@frozen public enum FilterError: Error, Equatable, Hashable, Sendable {
    case invalidState
    case invalidData
}

/// Algorithms available through the Swift filter overlay.
@frozen public enum Algorithm: CaseIterable, Hashable, Sendable, RawRepresentable {
    public typealias RawValue = compression_algorithm

    case lzfse
    case zlib
    case lz4
    case lzma
    case lzbitmap
    case brotli

    public var rawValue: compression_algorithm {
        switch self {
        case .lzfse: COMPRESSION_LZFSE
        case .zlib: COMPRESSION_ZLIB
        case .lz4: COMPRESSION_LZ4
        case .lzma: COMPRESSION_LZMA
        case .lzbitmap: COMPRESSION_LZBITMAP
        case .brotli: COMPRESSION_BROTLI
        }
    }

    public init?(rawValue: compression_algorithm) {
        switch rawValue {
        case COMPRESSION_LZFSE: self = .lzfse
        case COMPRESSION_ZLIB: self = .zlib
        case COMPRESSION_LZ4: self = .lz4
        case COMPRESSION_LZMA: self = .lzma
        case COMPRESSION_LZBITMAP: self = .lzbitmap
        case COMPRESSION_BROTLI: self = .brotli
        default: return nil
        }
    }
}

/// An encoder-decoder that reads input data from a stream.
public final class InputFilter<D: DataProtocol> {
    private let operation: FilterOperation
    private let algorithm: Algorithm
    private let bufferCapacity: Int
    private let read: (Int) throws -> D?
    private var output: Data?
    private var outputOffset = 0

    public init(
        _ operation: FilterOperation, using algorithm: Algorithm, bufferCapacity: Int = 65_536,
        readingFrom: @escaping (Int) throws -> D?
    ) throws {
        guard bufferCapacity > 0 else { throw FilterError.invalidState }
        guard algorithm == .zlib || algorithm == .lzfse || algorithm == .lz4 else { throw FilterError.invalidState }
        self.operation = operation
        self.algorithm = algorithm
        self.bufferCapacity = bufferCapacity
        read = readingFrom
    }

    /// Reads up to `length` processed bytes from the filter.
    public func readData(ofLength length: Int) throws -> Data? {
        guard length > 0 else { throw FilterError.invalidState }
        if output == nil {
            var input: [UInt8] = []
            while let part = try read(bufferCapacity) {
                input.append(contentsOf: part)
            }
            do {
                switch operation {
                case .compress: output = Data(try KCompressionCodec.encode(input, algorithm: algorithm.rawValue))
                case .decompress: output = Data(try KCompressionCodec.decodeStream(input, algorithm: algorithm.rawValue))
                }
            } catch {
                throw FilterError.invalidData
            }
        }
        guard let output, outputOffset < output.count else { return nil }
        let end = Swift.min(output.count, outputOffset + length)
        defer { outputOffset = end }
        return output.subdata(in: outputOffset..<end)
    }
}

/// An encoder-decoder that writes output data to a stream.
public final class OutputFilter {
    private let operation: FilterOperation
    private let algorithm: Algorithm
    private let bufferCapacity: Int
    private let writeOutput: (Data?) throws -> Void
    private var input: [UInt8] = []
    private var finished = false

    public init(
        _ operation: FilterOperation, using algorithm: Algorithm, bufferCapacity: Int = 65_536,
        writingTo: @escaping (Data?) throws -> Void
    ) throws {
        guard bufferCapacity > 0 else { throw FilterError.invalidState }
        guard algorithm == .zlib || algorithm == .lzfse || algorithm == .lz4 else { throw FilterError.invalidState }
        self.operation = operation
        self.algorithm = algorithm
        self.bufferCapacity = bufferCapacity
        writeOutput = writingTo
    }

    /// Writes data to the output filter.
    public func write<D: DataProtocol>(_ data: D?) throws {
        guard let data, !data.isEmpty else {
            try finalize()
            return
        }
        guard !finished else { throw FilterError.invalidData }
        input.append(contentsOf: data)
    }

    /// Finalizes the stream and writes all remaining output.
    public func finalize() throws {
        guard !finished else { return }
        let output: [UInt8]
        do {
            switch operation {
            case .compress: output = try KCompressionCodec.encode(input, algorithm: algorithm.rawValue)
            case .decompress: output = try KCompressionCodec.decodeStream(input, algorithm: algorithm.rawValue)
            }
        } catch {
            throw FilterError.invalidData
        }
        for start in stride(from: 0, to: output.count, by: bufferCapacity) {
            try writeOutput(Data(output[start..<Swift.min(start + bufferCapacity, output.count)]))
        }
        finished = true
        try writeOutput(nil)
    }

    deinit {
        try? finalize()
    }
}
