/// The decoder behind a `COMPRESSION_LZMA` decode stream.
///
/// libcompression creates it with `lzma_auto_decoder(strm, UINT64_MAX, 0)` from the system
/// liblzma 5.4.3 and calls `lzma_code(strm, LZMA_RUN)` on every `compression_stream_process`,
/// whatever the flags. `LZMA_OK` and `LZMA_BUF_ERROR` become `COMPRESSION_STATUS_OK`,
/// `LZMA_STREAM_END` becomes `COMPRESSION_STATUS_END`, and every other code becomes
/// `COMPRESSION_STATUS_ERROR`. `lzma_code` keeps returning `LZMA_STREAM_END` once the stream
/// has ended, and `LZMA_PROG_ERROR` once it has failed.
///
/// The auto decoder picks the format from the first byte. 0xFD selects .xz, 'L' selects lzip,
/// and anything else selects .lzma (LZMA_Alone) with liblzma's picky header checks. Each is
/// decoded as a single stream or member, and the bytes after it are left unread.
final class LZMAStreamDecoder {
    enum Result {
        case ok
        case end
        case error
    }

    private enum Phase {
        case running
        case ended
        case failed
    }

    private var phase = Phase.running
    private var format: LZMAChainDecoder?

    func process(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>,
        availableOut: inout Int, nextOut: inout UnsafeMutablePointer<UInt8>
    ) -> Result {
        switch phase {
        case .ended: return .end
        case .failed: return .error
        case .running: break
        }
        var inPosition = 0
        var outPosition = 0
        let status = decode(nextIn, &inPosition, availableIn, nextOut, &outPosition, availableOut)
        nextIn = nextIn.advanced(by: inPosition)
        availableIn -= inPosition
        nextOut = nextOut.advanced(by: outPosition)
        availableOut -= outPosition
        switch status {
        case .ok:
            return .ok
        case .streamEnd:
            phase = .ended
            return .end
        case .error:
            phase = .failed
            return .error
        }
    }

    /// `auto_decode`.
    private func decode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> LZMACoderStatus {
        if format == nil {
            guard inPosition < inSize else { return .ok }
            switch input[inPosition] {
            case 0xFD: format = XZStreamDecoder()
            case 0x4C: format = LZipMemberDecoder()
            default: format = LZMAAloneDecoder()
            }
        }
        return format?.decode(input, &inPosition, inSize, output, &outPosition, outSize) ?? .error
    }
}

/// liblzma 5.4.3's .lzma decoder (`alone_decoder.c`) in picky mode. The dictionary size must
/// be 2^n or 2^n + 2^(n-1) (or all ones), and a known uncompressed size must be below 256 GiB.
final class LZMAAloneDecoder: LZMAChainDecoder {
    private enum Sequence {
        case properties
        case dictionarySize
        case uncompressedSize
        case code
    }

    private var sequence = Sequence.properties
    private var position = 0
    private var properties: LZMAProperties?
    private var dictionarySize: UInt32 = 0
    private var uncompressedSize: UInt64 = 0
    private var next: LZMAChainDecoder?

    func decode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> LZMACoderStatus {
        while outPosition < outSize, sequence == .code || inPosition < inSize {
            switch sequence {
            case .properties:
                guard let decoded = LZMAProperties(byte: input[inPosition]) else { return .error }
                properties = decoded
                sequence = .dictionarySize
                inPosition += 1
            case .dictionarySize:
                dictionarySize |= UInt32(input[inPosition]) << (UInt32(position) * 8)
                position += 1
                if position == 4 {
                    if dictionarySize != .max {
                        var rounded = dictionarySize &- 1
                        rounded |= rounded >> 2
                        rounded |= rounded >> 3
                        rounded |= rounded >> 4
                        rounded |= rounded >> 8
                        rounded |= rounded >> 16
                        rounded &+= 1
                        if rounded != dictionarySize { return .error }
                    }
                    position = 0
                    sequence = .uncompressedSize
                }
                inPosition += 1
            case .uncompressedSize:
                uncompressedSize |= UInt64(input[inPosition]) << (UInt64(position) * 8)
                inPosition += 1
                position += 1
                if position < 8 { continue }
                if uncompressedSize != .max, uncompressedSize >= 1 << 38 { return .error }
                guard let properties else { return .error }
                let lzma = LZMA1Decoder()
                lzma.reset(lc: properties.lc, lp: properties.lp, pb: properties.pb)
                lzma.setUncompressedSize(uncompressedSize, allowsEndMarker: true)
                guard let dictionary = LZMADictionaryDecoder(dictionarySize: UInt64(dictionarySize), coder: lzma)
                else { return .error }
                next = dictionary
                position = 0
                sequence = .code
            case .code:
                return next?.decode(input, &inPosition, inSize, output, &outPosition, outSize) ?? .error
            }
        }
        return .ok
    }
}

/// liblzma 5.4.3's lzip decoder (`lzip_decoder.c`) for a single member: version 0 or 1, LZMA1
/// with lc=3, lp=0, pb=2 and an end-of-payload marker, then a CRC-32, size and member-size footer.
final class LZipMemberDecoder: LZMAChainDecoder {
    private enum Sequence {
        case idString
        case version
        case dictionarySize
        case lzmaStream
        case memberFooter
    }

    private static let idString: [UInt8] = [0x4C, 0x5A, 0x49, 0x50]

    private var sequence = Sequence.idString
    private var position = 0
    private var version = 0
    private var crc32: UInt32 = 0
    private var uncompressedSize: UInt64 = 0
    private var memberSize: UInt64 = 0
    private var footer = [UInt8](repeating: 0, count: 20)
    private var lzma: LZMAChainDecoder?

    func decode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> LZMACoderStatus {
        while true {
            switch sequence {
            case .idString:
                while position < Self.idString.count {
                    if inPosition >= inSize { return .ok }
                    if input[inPosition] != Self.idString[position] { return .error }
                    inPosition += 1
                    position += 1
                }
                position = 0
                crc32 = 0
                uncompressedSize = 0
                memberSize = UInt64(Self.idString.count)
                sequence = .version
            case .version:
                if inPosition >= inSize { return .ok }
                version = Int(input[inPosition])
                inPosition += 1
                if version > 1 { return .error }
                memberSize += 1
                sequence = .dictionarySize
            case .dictionarySize:
                if inPosition >= inSize { return .ok }
                let byte = UInt32(input[inPosition])
                inPosition += 1
                memberSize += 1
                let exponent = byte & 0x1F
                let fraction = byte >> 5
                if exponent < 12 || exponent > 29 || (exponent == 12 && fraction > 0) { return .error }
                let dictionarySize = (UInt32(1) << exponent) - (fraction << (exponent - 4))
                let decoder = LZMA1Decoder()
                decoder.reset(lc: 3, lp: 0, pb: 2)
                decoder.setUncompressedSize(.max, allowsEndMarker: true)
                guard let dictionary = LZMADictionaryDecoder(dictionarySize: UInt64(dictionarySize), coder: decoder)
                else { return .error }
                lzma = dictionary
                crc32 = 0
                sequence = .lzmaStream
            case .lzmaStream:
                guard let lzma else { return .error }
                let inStart = inPosition
                let outStart = outPosition
                let status = lzma.decode(input, &inPosition, inSize, output, &outPosition, outSize)
                let outUsed = outPosition - outStart
                memberSize += UInt64(inPosition - inStart)
                uncompressedSize += UInt64(outUsed)
                if outUsed > 0 {
                    crc32 = XZCRC32.update(crc32, UnsafeBufferPointer(start: output.advanced(by: outStart), count: outUsed))
                }
                if status != .streamEnd { return status }
                sequence = .memberFooter
            case .memberFooter:
                let footerSize = version == 0 ? 12 : 20
                let count = Swift.min(inSize - inPosition, footerSize - position)
                for offset in 0..<count {
                    footer[position + offset] = input[inPosition + offset]
                }
                inPosition += count
                position += count
                if position < footerSize { return .ok }
                position = 0
                memberSize += UInt64(footerSize)
                guard crc32 == UInt32(littleEndianBytes: footer[0..<4]),
                    uncompressedSize == UInt64(littleEndianBytes: footer[4..<12]),
                    version == 0 || memberSize == UInt64(littleEndianBytes: footer[12..<20])
                else { return .error }
                return .streamEnd
            }
        }
    }
}

extension FixedWidthInteger {
    /// Assembles a value from little-endian bytes.
    fileprivate init(littleEndianBytes bytes: ArraySlice<UInt8>) {
        self = bytes.reversed().reduce(0) { $0 << 8 | Self($1) }
    }
}
