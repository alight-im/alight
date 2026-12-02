/// liblzma 5.4.3's LZMA2 decoder (`lzma2_decoder.c`): parses chunk headers and hands LZMA
/// chunks to `LZMA1Decoder` and stored chunks straight to the dictionary.
final class LZMA2ChunkDecoder: LZMADictionaryCoder {
    private enum Sequence {
        case control
        case uncompressed1
        case uncompressed2
        case compressed0
        case compressed1
        case properties
        case lzma
        case copy
    }

    private var sequence = Sequence.control
    private var nextSequence = Sequence.control
    private let lzma = LZMA1Decoder()
    private var uncompressedSize = 0
    private var compressedSize = 0
    private var needsProperties = true
    private var needsDictionaryReset = true
    private var properties = (lc: 0, lp: 0, pb: 0)

    func decode(
        _ dictionary: inout LZMADictionary, _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int
    ) -> LZMACoderStatus {
        while inPosition < inSize || sequence == .lzma {
            switch sequence {
            case .control:
                let control = Int(input[inPosition])
                inPosition += 1
                if control == 0x00 { return .streamEnd }
                if control >= 0xE0 || control == 1 {
                    needsProperties = true
                    needsDictionaryReset = true
                } else if needsDictionaryReset {
                    return .error
                }
                if control >= 0x80 {
                    uncompressedSize = (control & 0x1F) << 16
                    sequence = .uncompressed1
                    if control >= 0xC0 {
                        needsProperties = false
                        nextSequence = .properties
                    } else if needsProperties {
                        return .error
                    } else {
                        nextSequence = .lzma
                        if control >= 0xA0 {
                            lzma.reset(lc: properties.lc, lp: properties.lp, pb: properties.pb)
                        }
                    }
                } else {
                    if control > 2 { return .error }
                    sequence = .compressed0
                    nextSequence = .copy
                }
                if needsDictionaryReset {
                    needsDictionaryReset = false
                    dictionary.needsReset = true
                    return .ok
                }
            case .uncompressed1:
                uncompressedSize += Int(input[inPosition]) << 8
                inPosition += 1
                sequence = .uncompressed2
            case .uncompressed2:
                uncompressedSize += Int(input[inPosition]) + 1
                inPosition += 1
                sequence = .compressed0
                lzma.setUncompressedSize(UInt64(uncompressedSize), allowsEndMarker: false)
            case .compressed0:
                compressedSize = Int(input[inPosition]) << 8
                inPosition += 1
                sequence = .compressed1
            case .compressed1:
                compressedSize += Int(input[inPosition]) + 1
                inPosition += 1
                sequence = nextSequence
            case .properties:
                guard let decoded = LZMAProperties(byte: input[inPosition]) else {
                    inPosition += 1
                    return .error
                }
                inPosition += 1
                properties = (decoded.lc, decoded.lp, decoded.pb)
                lzma.reset(lc: decoded.lc, lp: decoded.lp, pb: decoded.pb)
                sequence = .lzma
            case .lzma:
                let start = inPosition
                let status = lzma.decode(&dictionary, input, &inPosition, inSize)
                let used = inPosition - start
                if used > compressedSize { return .error }
                compressedSize -= used
                if status != .streamEnd { return status }
                if compressedSize != 0 { return .error }
                sequence = .control
            case .copy:
                dictionary.write(input, &inPosition, inSize, left: &compressedSize)
                if compressedSize != 0 { return .ok }
                sequence = .control
            }
        }
        return .ok
    }
}

/// The literal context, literal position and position bit counts packed into one LZMA
/// properties byte (`lzma_lzma_lclppb_decode`).
struct LZMAProperties {
    let lc: Int
    let lp: Int
    let pb: Int

    /// Fails for bytes above `(4 * 5 + 4) * 9 + 8` or when `lc + lp` exceeds 4.
    init?(byte: UInt8) {
        guard byte <= (4 * 5 + 4) * 9 + 8 else { return nil }
        var value = Int(byte)
        pb = value / (9 * 5)
        value -= pb * 9 * 5
        lp = value / 9
        lc = value - lp * 9
        guard lc + lp <= 4 else { return nil }
    }
}
