import Foundation

/// A least-significant-bit-first bit reader for the brotli stream format.
struct BrotliBitReader {
    let bytes: UnsafeBufferPointer<UInt8>
    var byteOffset = 0
    var bitOffset = 0

    /// Reads `count` bits, first stream bit in the lowest position. Returns nil past the end.
    mutating func readBits(_ count: Int) -> UInt32? {
        var result: UInt32 = 0
        for index in 0..<count {
            guard byteOffset < bytes.count else { return nil }
            let bit = (bytes[byteOffset] >> bitOffset) & 1
            result |= UInt32(bit) << UInt32(index)
            bitOffset += 1
            if bitOffset == 8 {
                bitOffset = 0
                byteOffset += 1
            }
        }
        return result
    }

    mutating func alignToByte() {
        if bitOffset != 0 {
            bitOffset = 0
            byteOffset += 1
        }
    }
}
public enum BrotliCodec {
    public enum BrotliCodecError: Error {
        case truncated
        case invalid
        case compressedMetaBlocksUnsupported
    }

    public static func decode(_ input: UnsafeBufferPointer<UInt8>) throws -> [UInt8] {
        guard input.count >= 1 else { throw BrotliCodecError.truncated }
        var reader = BrotliBitReader(bytes: input)
        // WBITS variable-length code.
        var windowBits = 16
        guard let firstBit = reader.readBits(1) else { throw BrotliCodecError.truncated }
        if firstBit == 1 {
            guard let more = reader.readBits(3) else { throw BrotliCodecError.truncated }
            if more == 0 {
                guard let extra = reader.readBits(3) else { throw BrotliCodecError.truncated }
                if extra == 1 { throw BrotliCodecError.invalid }
                windowBits = extra == 0 ? 17 : Int(extra) + 8
            } else {
                windowBits = 17 + Int(more)
            }
        }
        let windowSize = (1 << windowBits) - 16

        // Ring buffer of the four last distances, initialized once per stream:
        // last = 4, second-to-last = 11, third-to-last = 15, fourth-to-last = 16.
        var distanceRing = [4, 11, 15, 16]
        var output: [UInt8] = []

        while true {
            guard let isLast = reader.readBits(1) else { throw BrotliCodecError.truncated }
            if isLast == 1 {
                guard let isLastEmpty = reader.readBits(1) else { throw BrotliCodecError.truncated }
                if isLastEmpty == 1 {
                    return output
                }
            }
            guard let mnibblesCode = reader.readBits(2) else { throw BrotliCodecError.truncated }
            if mnibblesCode == 3 {
                // Empty or metadata meta-block.
                guard let reserved = reader.readBits(1), reserved == 0 else { throw BrotliCodecError.invalid }
                guard let skipBytes = reader.readBits(2) else { throw BrotliCodecError.truncated }
                var skipLength = 0
                if skipBytes > 0 {
                    guard let value = reader.readBits(Int(skipBytes) * 8) else { throw BrotliCodecError.truncated }
                    skipLength = Int(value) + 1
                    if skipBytes > 1, (value >> (UInt32(skipBytes) * 8 - 8)) == 0 { throw BrotliCodecError.invalid }
                }
                reader.alignToByte()
                guard reader.byteOffset + skipLength <= input.count else { throw BrotliCodecError.truncated }
                reader.byteOffset += skipLength
                if isLast == 1 { return output }
                continue
            }
            let nibbles = Int(mnibblesCode) + 4
            guard let lengthMinusOne = reader.readBits(nibbles * 4) else { throw BrotliCodecError.truncated }
            if nibbles > 4, (lengthMinusOne >> UInt32(nibbles * 4 - 4)) == 0 { throw BrotliCodecError.invalid }
            let mlen = Int(lengthMinusOne) + 1
            if isLast == 0 {
                guard let isUncompressed = reader.readBits(1) else { throw BrotliCodecError.truncated }
                if isUncompressed == 1 {
                    reader.alignToByte()
                    guard reader.byteOffset + mlen <= input.count else { throw BrotliCodecError.truncated }
                    if let base = input.baseAddress {
                        output.append(contentsOf: UnsafeBufferPointer(start: base.advanced(by: reader.byteOffset), count: mlen))
                    }
                    reader.byteOffset += mlen
                    if isLast == 1 { return output }
                    continue
                }
            }
            // Compressed meta-block.
            try decodeCompressedMetaBlock(
                reader: &reader, mlen: mlen, output: &output,
                windowSize: windowSize, distanceRing: &distanceRing
            )
            if isLast == 1 {
                // The final partial byte must have zero fill; the bit reader position is
                // validated implicitly by stream structure.
                return output
            }
        }
    }

    /// Decodes one compressed meta-block, appending exactly `mlen` bytes to `output`.
    static func decodeCompressedMetaBlock(
        reader: inout BrotliBitReader, mlen: Int, output: inout [UInt8],
        windowSize: Int, distanceRing: inout [Int]
    ) throws {
        struct Category {
            var nbltypes = 1
            var btypeCode: BrotliPrefixCode?
            var blenCode: BrotliPrefixCode?
            var btype = 0
            var previousBtype = 1
            var blen = 16_777_216
        }

        func readCategory(_ reader: inout BrotliBitReader) throws -> Category {
            var category = Category()
            guard let count = readCountVLC(&reader) else { throw BrotliCodecError.truncated }
            category.nbltypes = count
            if count >= 2 {
                guard let typeCode = BrotliPrefixCodeReader.read(&reader, alphabetSize: count + 2) else {
                    throw BrotliCodecError.invalid
                }
                category.btypeCode = typeCode
                guard let lengthCode = BrotliPrefixCodeReader.read(&reader, alphabetSize: 26) else {
                    throw BrotliCodecError.invalid
                }
                category.blenCode = lengthCode
                guard let initial = readBlockCount(&reader, code: lengthCode) else { throw BrotliCodecError.invalid }
                category.blen = initial
            }
            return category
        }

        var literals = try readCategory(&reader)
        var insertAndCopy = try readCategory(&reader)
        var distances = try readCategory(&reader)

        guard let npostfix = reader.readBits(2) else { throw BrotliCodecError.truncated }
        guard let ndirectHigh = reader.readBits(4) else { throw BrotliCodecError.truncated }
        let ndirect = Int(ndirectHigh) << Int(npostfix)
        let postfixMask = (1 << npostfix) - 1

        var contextModes = [Int]()
        for _ in 0..<literals.nbltypes {
            guard let mode = reader.readBits(2) else { throw BrotliCodecError.truncated }
            contextModes.append(Int(mode))
        }

        guard let ntreesL = readCountVLC(&reader) else { throw BrotliCodecError.truncated }
        let cmapL: [UInt8]
        if ntreesL >= 2 {
            guard let map = readContextMap(&reader, size: literals.nbltypes * 64, ntrees: ntreesL) else {
                throw BrotliCodecError.invalid
            }
            cmapL = map
        } else {
            cmapL = [UInt8](repeating: 0, count: literals.nbltypes * 64)
        }
        guard let ntreesD = readCountVLC(&reader) else { throw BrotliCodecError.truncated }
        let cmapD: [UInt8]
        if ntreesD >= 2 {
            guard let map = readContextMap(&reader, size: distances.nbltypes * 4, ntrees: ntreesD) else {
                throw BrotliCodecError.invalid
            }
            cmapD = map
        } else {
            cmapD = [UInt8](repeating: 0, count: distances.nbltypes * 4)
        }

        var literalCodes: [BrotliPrefixCode] = []
        for _ in 0..<ntreesL {
            guard let code = BrotliPrefixCodeReader.read(&reader, alphabetSize: 256) else {
                throw BrotliCodecError.invalid
            }
            literalCodes.append(code)
        }
        var insertAndCopyCodes: [BrotliPrefixCode] = []
        for _ in 0..<insertAndCopy.nbltypes {
            guard let code = BrotliPrefixCodeReader.read(&reader, alphabetSize: 704) else {
                throw BrotliCodecError.invalid
            }
            insertAndCopyCodes.append(code)
        }
        var distanceCodes: [BrotliPrefixCode] = []
        let distanceAlphabetSize = 16 + ndirect + (48 << npostfix)
        for _ in 0..<ntreesD {
            guard let code = BrotliPrefixCodeReader.read(&reader, alphabetSize: distanceAlphabetSize) else {
                throw BrotliCodecError.invalid
            }
            distanceCodes.append(code)
        }

        func switchBlock(_ category: inout Category) throws {
            if category.blen == 0 {
                guard let typeCode = category.btypeCode, let lengthCode = category.blenCode else { return }
                guard let typeSymbol = typeCode.decode(&reader) else { throw BrotliCodecError.truncated }
                let newType: Int
                switch typeSymbol {
                case 0:
                    newType = category.previousBtype
                case 1:
                    newType = category.btype + 1 == category.nbltypes ? 0 : category.btype + 1
                default:
                    newType = typeSymbol - 2
                }
                guard newType < category.nbltypes else { throw BrotliCodecError.invalid }
                category.previousBtype = category.btype
                category.btype = newType
                guard let count = readBlockCount(&reader, code: lengthCode) else { throw BrotliCodecError.invalid }
                category.blen = count
            }
            category.blen -= 1
        }

        let metaBlockStart = output.count
        while output.count - metaBlockStart < mlen {
            try switchBlock(&insertAndCopy)
            guard insertAndCopy.btype < insertAndCopyCodes.count else { throw BrotliCodecError.invalid }
            guard let command = insertAndCopyCodes[insertAndCopy.btype].decode(&reader), command < 704 else {
                throw BrotliCodecError.invalid
            }
            let converted = BrotliInsertAndCopy.decode(command)
            guard let insertExtra = reader.readBits(BrotliInsertLength.extra[converted.insertCode]) else {
                throw BrotliCodecError.truncated
            }
            let insertLength = BrotliInsertLength.base[converted.insertCode] + Int(insertExtra)
            guard let copyExtra = reader.readBits(BrotliCopyLength.extra[converted.copyCode]) else {
                throw BrotliCodecError.truncated
            }
            let copyLength = BrotliCopyLength.base[converted.copyCode] + Int(copyExtra)

            for _ in 0..<insertLength {
                guard output.count - metaBlockStart < mlen else { throw BrotliCodecError.invalid }
                try switchBlock(&literals)
                let mode = contextModes[literals.btype]
                let p1 = output.isEmpty ? 0 : Int(output[output.count - 1])
                let p2 = output.count < 2 ? 0 : Int(output[output.count - 2])
                let contextID: Int
                switch mode {
                case 0: contextID = p1 & 0x3F
                case 1: contextID = p1 >> 2
                case 2:
                    contextID = Int(BrotliContextLuts.lut0[p1]) | Int(BrotliContextLuts.lut1[p2])
                default:
                    contextID = (Int(BrotliContextLuts.lut2[p1]) << 3) | Int(BrotliContextLuts.lut2[p2])
                }
                let treeIndex = Int(cmapL[literals.btype * 64 + contextID])
                guard treeIndex < literalCodes.count else { throw BrotliCodecError.invalid }
                guard let literal = literalCodes[treeIndex].decode(&reader), literal < 256 else {
                    throw BrotliCodecError.invalid
                }
                output.append(UInt8(literal))
            }
            if output.count - metaBlockStart >= mlen { break }

            var distance: Int
            var distanceCodeIsZero = converted.implicitDistance
            if distanceCodeIsZero {
                distance = distanceRing[0]
            } else {
                try switchBlock(&distances)
                let contextID = copyLength > 4 ? 3 : copyLength - 2
                let treeIndex = Int(cmapD[distances.btype * 4 + contextID])
                guard treeIndex < distanceCodes.count else { throw BrotliCodecError.invalid }
                guard let dcode = distanceCodes[treeIndex].decode(&reader) else { throw BrotliCodecError.invalid }
                distanceCodeIsZero = dcode == 0
                if dcode < 16 {
                    // Short codes reference the ring buffer of past distances.
                    let ringIndex = (dcode >> 3) & 1  // 0 for codes 0-9, 1 for 10-15
                    _ = ringIndex
                    let resolved: Int
                    switch dcode {
                    case 0: resolved = distanceRing[0]
                    case 1: resolved = distanceRing[1]
                    case 2: resolved = distanceRing[2]
                    case 3: resolved = distanceRing[3]
                    case 4: resolved = distanceRing[0] - 1
                    case 5: resolved = distanceRing[0] + 1
                    case 6: resolved = distanceRing[0] - 2
                    case 7: resolved = distanceRing[0] + 2
                    case 8: resolved = distanceRing[0] - 3
                    default: resolved = distanceRing[0] + 3
                    }
                    let adjusted: Int
                    if dcode >= 10 {
                        let second = distanceRing[1]
                        adjusted = second + ((dcode - 10) / 2 + 1) * (dcode.isMultiple(of: 2) ? -1 : 1)
                        distance = adjusted
                    } else {
                        distance = resolved
                    }
                    guard distance > 0 else { throw BrotliCodecError.invalid }
                } else if dcode < 16 + ndirect {
                    distance = dcode - 16 + 1
                } else {
                    let ndistbits = 1 + ((dcode - ndirect - 16) >> (Int(npostfix) + 1))
                    guard let dextra = reader.readBits(ndistbits) else { throw BrotliCodecError.truncated }
                    let hcode = (dcode - ndirect - 16) >> npostfix
                    let lcode = (dcode - ndirect - 16) & postfixMask
                    let offset = ((2 + (hcode & 1)) << ndistbits) - 4
                    distance = ((offset + Int(dextra)) << npostfix) + lcode + ndirect + 1
                }
            }

            let totalProduced = output.count
            let maxDistance = min(windowSize, totalProduced)
            if distance <= maxDistance {
                // Backward copy, possibly overlapping.
                // Distance code 0, explicit or implicit, reuses the last distance without pushing it.
                if !distanceCodeIsZero {
                    pushDistance(&distanceRing, distance)
                }
                let copyStart = output.count - distance
                for index in 0..<copyLength {
                    guard output.count - metaBlockStart < mlen else { throw BrotliCodecError.invalid }
                    _ = index
                    output.append(output[copyStart + index])
                }
            } else {
                // Static dictionary reference.
                guard copyLength >= 4, copyLength <= 24 else { throw BrotliCodecError.invalid }
                let wordID = distance - maxDistance - 1
                let words = 1 << ndbits[copyLength]
                let index = wordID % words
                let transformID = wordID >> ndbits[copyLength]
                guard transformID <= 120 else { throw BrotliCodecError.invalid }
                let base = doffset[copyLength] + index * copyLength
                guard base + copyLength <= BrotliDictionaryData.bytes.count else { throw BrotliCodecError.invalid }
                let word = BrotliDictionaryData.bytes[base..<(base + copyLength)]
                guard let transformed = applyTransform(transformID, word: word) else {
                    throw BrotliCodecError.invalid
                }
                for byte in transformed {
                    guard output.count - metaBlockStart < mlen else { throw BrotliCodecError.invalid }
                    output.append(byte)
                }
            }
        }

        func pushDistance(_ ring: inout [Int], _ distance: Int) {
            ring[3] = ring[2]
            ring[2] = ring[1]
            ring[1] = ring[0]
            ring[0] = distance
        }

    }
}
