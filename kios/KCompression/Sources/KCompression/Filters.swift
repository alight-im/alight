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
