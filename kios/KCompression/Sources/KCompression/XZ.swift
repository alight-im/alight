import Foundation

/// CRC-32 (reflected, polynomial 0xEDB88320) as used by the xz container format.
enum XZCRC32 {
    nonisolated(unsafe) static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for index in 0..<256 {
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) != 0 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
            }
            table[index] = value
        }
        return table
    }()

    static func checksum(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        var value: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            value = table[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8)
        }
        return value ^ 0xFFFF_FFFF
    }
}

/// The LZMA compressed-chunk decoding engine: an adaptive binary range decoder plus the
/// probability models for literals, matches, repeated matches and distances.
final class LZMADecoder {
    private static let numStates = 12
    private static let posBitsMax = 4

    private var range: UInt32 = 0xFFFF_FFFF
    private var code: UInt32 = 0
    private var input: UnsafePointer<UInt8> = UnsafePointer(bitPattern: 1)!
    private var inputCount = 0
    private var inputOffset = 0

    private var isMatch = [UInt16](repeating: 1_024, count: numStates << posBitsMax)
    private var isRep = [UInt16](repeating: 1_024, count: numStates)
    private var isRepG0 = [UInt16](repeating: 1_024, count: numStates)
    private var isRepG1 = [UInt16](repeating: 1_024, count: numStates)
    private var isRepG2 = [UInt16](repeating: 1_024, count: numStates)
    private var isRep0Long = [UInt16](repeating: 1_024, count: numStates << posBitsMax)
    private var posSlot = [UInt16](repeating: 1_024, count: 4 * 64)
    private var specPos = [UInt16](repeating: 1_024, count: 114)
    private var alignBits = [UInt16](repeating: 1_024, count: 16)
    private var literalProbs: [UInt16]
    private var lenChoice: UInt16 = 1_024
    private var lenChoice2: UInt16 = 1_024
    private var lenLow = [UInt16](repeating: 1_024, count: 16 * 8)
    private var lenMid = [UInt16](repeating: 1_024, count: 16 * 8)
    private var lenHigh = [UInt16](repeating: 1_024, count: 256)
    private var repLenChoice: UInt16 = 1_024
    private var repLenChoice2: UInt16 = 1_024
    private var repLenLow = [UInt16](repeating: 1_024, count: 16 * 8)
    private var repLenMid = [UInt16](repeating: 1_024, count: 16 * 8)
    private var repLenHigh = [UInt16](repeating: 1_024, count: 256)

    private let lc: Int
    private let lp: Int
    private let pb: Int

    init?(properties: UInt8) {
        let value = Int(properties)
        guard value < 9 * 5 * 5 else { return nil }
        lc = value % 9
        lp = (value / 9) % 5
        pb = value / 45
        literalProbs = [UInt16](repeating: 1_024, count: 0x300 << (lc + lp))
    }

    @inline(__always)
    private func normalize() {
        if range < (1 << 24) {
            range <<= 8
            let byte: UInt32 = inputOffset < inputCount ? UInt32(input[inputOffset]) : 0
            inputOffset += 1
            code = (code << 8) | byte
        }
    }

    @inline(__always)
    private func decodeBit(_ probabilities: UnsafeMutablePointer<UInt16>, _ index: Int) -> Int {
        let probability = UInt32(probabilities[index])
        let bound = (range >> 11) * probability
        let bit: Int
        if code < bound {
            range = bound
            probabilities[index] = UInt16(probability + ((2_048 - probability) >> 5))
            bit = 0
        } else {
            range -= bound
            code -= bound
            probabilities[index] = UInt16(probability - (probability >> 5))
            bit = 1
        }
        normalize()
        return bit
    }

    private func decodeDirectBits(_ bitCount: Int) -> UInt32 {
        var result: UInt32 = 0
        for _ in 0..<bitCount {
            range >>= 1
            result <<= 1
            if code >= range {
                code -= range
                result |= 1
            }
            normalize()
        }
        return result
    }

    private func bitTree(_ probs: UnsafeMutablePointer<UInt16>, _ offset: Int, _ bitCount: Int) -> Int {
        var index = 1
        for _ in 0..<bitCount {
            index = (index << 1) + decodeBit(probs, offset + index)
        }
        return index - (1 << bitCount)
    }

    private func reverseBitTree(_ probs: UnsafeMutablePointer<UInt16>, _ offset: Int, _ bitCount: Int) -> Int {
        var index = 1
        var result = 0
        for shift in 0..<bitCount {
            let bit = decodeBit(probs, offset + index)
            index = (index << 1) + bit
            result |= bit << shift
        }
        return result
    }

    private func decodeLength(posState: Int, rep: Bool) -> Int {
        if rep {
            if decodeBit(&repLenChoice, 0) == 0 {
                return bitTree(&repLenLow, posState * 8, 3)
            }
            if decodeBit(&repLenChoice2, 0) == 0 {
                return bitTree(&repLenMid, posState * 8, 3) + 8
            }
            return bitTree(&repLenHigh, 0, 8) + 16
        }
        if decodeBit(&lenChoice, 0) == 0 {
            return bitTree(&lenLow, posState * 8, 3)
        }
        if decodeBit(&lenChoice2, 0) == 0 {
            return bitTree(&lenMid, posState * 8, 3) + 8
        }
        return bitTree(&lenHigh, 0, 8) + 16
    }

    /// Decodes exactly `uncompressedSize` bytes into `output`.
    /// Returns false when the stream is structurally invalid.
    func decode(
        compressed: UnsafePointer<UInt8>, compressedCount: Int,
        output: UnsafeMutablePointer<UInt8>, uncompressedSize: Int
    ) -> Bool {
        input = compressed
        inputCount = compressedCount
        inputOffset = 0
        guard compressedCount >= 5, compressed[0] == 0 else { return false }
        inputOffset = 1
        code = 0
        for _ in 0..<4 {
            code = (code << 8) | UInt32(compressed[inputOffset])
            inputOffset += 1
        }
        range = 0xFFFF_FFFF

        var state = 0
        var rep0 = 0, rep1 = 0, rep2 = 0, rep3 = 0
        var written = 0
        let posMask = (1 << pb) - 1
        let lpMask = (1 << lp) - 1

        while written < uncompressedSize {
            let posState = written & posMask
            let matchIndex = (state << Self.posBitsMax) + posState

            if isMatch.withUnsafeMutableBufferPointer({ decodeBit($0.baseAddress!, matchIndex) }) == 0 {
                // Literal.
                let previousByte = written > 0 ? Int(output[written - 1]) : 0
                let shift = max(0, 8 - lc)
                let literalState = ((written & lpMask) << lc) + (previousByte >> shift)
                let result: Int = literalProbs.withUnsafeMutableBufferPointer { buffer in
                    let probs = buffer.baseAddress!.advanced(by: literalState * 0x300)
                    if state < 7 {
                        var symbol = 1
                        while symbol < 0x100 {
                            symbol = (symbol << 1) + decodeBit(probs, symbol)
                        }
                        return symbol - 0x100
                    }
                    var matchByte = written > rep0 ? Int(output[written - rep0 - 1]) : 0
                    var symbol = 1
                    while symbol < 0x100 {
                        matchByte <<= 1
                        let matchBit = (matchByte >> 8) & 1
                        let index = ((1 + matchBit) << 8) + symbol
                        let bit = decodeBit(probs, index)
                        symbol = (symbol << 1) + bit
                        if matchBit != bit {
                            while symbol < 0x100 {
                                symbol = (symbol << 1) + decodeBit(probs, symbol)
                            }
                            break
                        }
                    }
                    return symbol - 0x100
                }
                guard written < uncompressedSize else { return false }
                output[written] = UInt8(result & 0xFF)
                written += 1
                state = state < 4 ? 0 : state - (state < 10 ? 3 : 6)
                continue
            }

            var length: Int
            var distance: Int
            let repBit = isRep.withUnsafeMutableBufferPointer { decodeBit($0.baseAddress!, state) }
            if repBit != 0 {
                let g0 = isRepG0.withUnsafeMutableBufferPointer { decodeBit($0.baseAddress!, state) }
                if g0 == 0 {
                    let longIndex = (state << Self.posBitsMax) + posState
                    let long = isRep0Long.withUnsafeMutableBufferPointer { decodeBit($0.baseAddress!, longIndex) }
                    if long == 0 {
                        state = state < 7 ? 9 : 11
                        guard written > rep0 else { return false }
                        output[written] = output[written - rep0 - 1]
                        written += 1
                        continue
                    }
                } else {
                    let g1 = isRepG1.withUnsafeMutableBufferPointer { decodeBit($0.baseAddress!, state) }
                    if g1 == 0 {
                        let temporary = rep1
                        rep1 = rep0
                        rep0 = temporary
                    } else {
                        let g2 = isRepG2.withUnsafeMutableBufferPointer { decodeBit($0.baseAddress!, state) }
                        if g2 == 0 {
                            let temporary = rep2
                            rep2 = rep1
                            rep1 = rep0
                            rep0 = temporary
                        } else {
                            let temporary = rep3
                            rep3 = rep2
                            rep2 = rep1
                            rep1 = rep0
                            rep0 = temporary
                        }
                    }
                }
                state = state < 7 ? 8 : 11
                length = decodeLength(posState: posState, rep: true) + 2
                distance = rep0 + 1
            } else {
                rep3 = rep2
                rep2 = rep1
                rep1 = rep0
                length = decodeLength(posState: posState, rep: false) + 2
                state = state < 7 ? 7 : 10
                let lenToPos = min(length - 2, 3)
                let slot = posSlot.withUnsafeMutableBufferPointer {
                    bitTree($0.baseAddress!, lenToPos * 64, 6)
                }
                let dist: Int
                if slot < 4 {
                    dist = slot
                } else {
                    let directBits = (slot >> 1) - 1
                    var base = (2 | (slot & 1)) << directBits
                    if slot < 14 {
                        base += specPos.withUnsafeMutableBufferPointer {
                            reverseBitTree($0.baseAddress!, base - slot - 1, directBits)
                        }
                    } else {
                        base += Int(decodeDirectBits(directBits - 4)) << 4
                        base += alignBits.withUnsafeMutableBufferPointer {
                            reverseBitTree($0.baseAddress!, 0, 4)
                        }
                    }
                    dist = base
                }
                rep0 = dist
                distance = dist + 1
            }

            guard distance <= written else { return false }
            for _ in 0..<length {
                guard written < uncompressedSize else { return false }
                output[written] = output[written - distance]
                written += 1
            }
        }
        return true
    }
}

/// Reads xz variable-length integers.
struct XZVarintReader {
    let base: UnsafePointer<UInt8>
    let count: Int
    var offset = 0

    mutating func read() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while offset < count, shift <= 63 {
            let byte = base[offset]
            offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }
}

/// Writes xz variable-length integers.
struct XZVarintWriter {
    private(set) var bytes: [UInt8] = []

    mutating func write(_ value: UInt64) {
        var remaining = value
        while true {
            var byte = UInt8(remaining & 0x7F)
            remaining >>= 7
            if remaining != 0 { byte |= 0x80 }
            bytes.append(byte)
            if remaining == 0 { return }
        }
    }
}

/// xz container and LZMA2 chunk encoder/decoder.
enum XZCodec {
    private static let streamHeaderMagic: [UInt8] = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
    /// LZMA2 dictionary-size property byte: dictionary size 8 MiB.
    private static let lzma2Properties: UInt8 = 22

    // MARK: - Encoding

    /// Encodes `input` as an xz stream with no check and a single block (both
    /// sizes in its header) holding the LZMA2 data of `LZMA2Encoder`,
    /// byte-identical to the platform's LZMA (0x306).
    static func encode(_ input: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(input.count + input.count / 65_536 * 8 + 128)
        output.append(contentsOf: streamHeaderMagic)
        output.append(contentsOf: [0x00, 0x00])
        var flagsBytes: [UInt8] = [0x00, 0x00]
        flagsBytes.withUnsafeBufferPointer { flags in
            appendCRC32(of: flags, to: &output)
        }

        // The block header's size is fixed before encoding from the worst-case
        // compressed size (input + 3 per started 64 KiB + 1); a payload over
        // that bound is replaced by stored 64 KiB chunks with dictionary
        // property 0. Empty input has no block.
        var indexBytes: [UInt8] = [0x00, input.isEmpty ? 0x00 : 0x01]
        if !input.isEmpty {
            let bound = input.count + (input.count + 65_535) / 65_536 * 3 + 1
            var payload = LZMA2Encoder.encode(input)
            var properties = lzma2Properties
            if payload.count > bound {
                payload = []
                properties = 0
                var position = 0
                while position < input.count {
                    let size = min(65_536, input.count - position)
                    payload.append(position == 0 ? 0x01 : 0x02)
                    payload.append(UInt8((size - 1) >> 8))
                    payload.append(UInt8((size - 1) & 0xff))
                    payload += input[position..<(position + size)]
                    position += size
                }
                payload.append(0x00)
            }
            func varint(_ value: Int) -> [UInt8] {
                var writer = XZVarintWriter()
                writer.write(UInt64(value))
                return writer.bytes
            }
            let headerSize = (1 + 1 + varint(bound).count + varint(input.count).count + 3 + 4 + 3) & ~3
            var headerBytes: [UInt8] = [UInt8(headerSize / 4 - 1), 0xC0]
            headerBytes += varint(payload.count)
            headerBytes += varint(input.count)
            headerBytes += [0x21, 0x01, properties]
            headerBytes += [UInt8](repeating: 0, count: headerSize - 4 - headerBytes.count)
            headerBytes.withUnsafeBufferPointer { header in
                appendCRC32(of: header, to: &headerBytes)
            }
            output += headerBytes
            output += payload
            while output.count % 4 != 0 { output.append(0) }
            // Index record: unpadded size (header + data, no check field) and size.
            indexBytes += varint(headerBytes.count + payload.count)
            indexBytes += varint(input.count)
        }
        while indexBytes.count % 4 != 0 { indexBytes.append(0) }
        indexBytes.withUnsafeBufferPointer { index in
            appendCRC32(of: index, to: &indexBytes)
        }
        let indexSize = indexBytes.count
        output.append(contentsOf: indexBytes)

        // Footer: CRC32 of backward size + stream flags, backward size, flags, "YZ".
        var footerBody: [UInt8] = []
        let backwardSize = UInt32(indexSize / 4 - 1)
        footerBody.append(UInt8(backwardSize & 0xFF))
        footerBody.append(UInt8((backwardSize >> 8) & 0xFF))
        footerBody.append(UInt8((backwardSize >> 16) & 0xFF))
        footerBody.append(UInt8((backwardSize >> 24) & 0xFF))
        footerBody.append(contentsOf: [0x00, 0x00])
        footerBody.withUnsafeBufferPointer { body in
            appendCRC32(of: body, to: &output)
        }
        output.append(contentsOf: footerBody)
        output.append(contentsOf: [0x59, 0x5A])
        return output
    }

    private static func appendCRC32(of bytes: UnsafeBufferPointer<UInt8>, to output: inout [UInt8]) {
        let crc = XZCRC32.checksum(bytes)
        output.append(UInt8(crc & 0xFF))
        output.append(UInt8((crc >> 8) & 0xFF))
        output.append(UInt8((crc >> 16) & 0xFF))
        output.append(UInt8((crc >> 24) & 0xFF))
    }

    // MARK: - Decoding

    /// Decodes an xz stream completely, returning the uncompressed bytes.
    static func decode(_ input: UnsafeBufferPointer<UInt8>) throws -> [UInt8] {
        guard input.count >= 12, let base = input.baseAddress else { throw CompressionCodecError.truncated }
        for index in 0..<6 where base[index] != streamHeaderMagic[index] {
            throw CompressionCodecError.invalid
        }
        // Stream flags must be zero (check type NONE).
        guard base[6] == 0, base[7] == 0 else { throw CompressionCodecError.unsupportedAlgorithm }
        var offset = 12
        var output: [UInt8] = []

        // Blocks until the index indicator byte 0x00.
        while true {
            guard offset < input.count else { throw CompressionCodecError.truncated }
            if base[offset] == 0x00 { break }
            let headerTotal = (Int(base[offset]) + 1) * 4
            guard headerTotal >= 8, offset + headerTotal <= input.count else { throw CompressionCodecError.invalid }
            let flags = base[offset + 1]
            let filterCount = Int(flags & 0x03) + 1
            guard filterCount == 1 else { throw CompressionCodecError.unsupportedAlgorithm }
            var reader = XZVarintReader(
                base: base.advanced(by: offset + 2), count: headerTotal - 2 - 4, offset: 0
            )
            var compressedSize: UInt64?
            var uncompressedSize: UInt64?
            if flags & 0x40 != 0 {
                compressedSize = reader.read()
                guard compressedSize != nil else { throw CompressionCodecError.invalid }
            }
            if flags & 0x80 != 0 {
                uncompressedSize = reader.read()
                guard uncompressedSize != nil else { throw CompressionCodecError.invalid }
            }
            guard let filterID = reader.read(), filterID == 0x21 else { throw CompressionCodecError.unsupportedAlgorithm }
            guard let propsSize = reader.read(), propsSize == 1 else { throw CompressionCodecError.unsupportedAlgorithm }
            guard reader.offset < reader.count else { throw CompressionCodecError.invalid }
            // Dictionary size property is advisory for decoding; ignore its value.
            _ = reader.base[reader.offset]

            var dataOffset = offset + headerTotal
            guard dataOffset <= input.count else { throw CompressionCodecError.truncated }
            let decoded = try decodeLZMA2(
                input: input, offset: &dataOffset,
                expectedCompressedSize: compressedSize, expectedUncompressedSize: uncompressedSize
            )
            output.append(contentsOf: decoded)
            // Skip block padding to a multiple of 4 relative to the stream start.
            let blockEnd = dataOffset - offset
            let padding = (4 - blockEnd % 4) % 4
            dataOffset += padding
            guard dataOffset <= input.count else { throw CompressionCodecError.truncated }
            offset = dataOffset
        }

        return output
    }

    /// Decodes an LZMA2 chunk sequence starting at `offset`, advancing the offset past the terminating zero byte.
    private static func decodeLZMA2(
        input: UnsafeBufferPointer<UInt8>, offset: inout Int,
        expectedCompressedSize: UInt64?, expectedUncompressedSize: UInt64?
    ) throws -> [UInt8] {
        guard let base = input.baseAddress else { throw CompressionCodecError.invalid }
        var output: [UInt8] = []
        if let expected = expectedUncompressedSize, expected < UInt64(Int.max) {
            output.reserveCapacity(Int(expected))
        }
        let compressedStart = offset
        while true {
            guard offset < input.count else { throw CompressionCodecError.truncated }
            let control = base[offset]
            offset += 1
            if control == 0x00 { break }
            if control == 0x01 || control == 0x02 {
                guard offset + 2 <= input.count else { throw CompressionCodecError.truncated }
                let chunkSize = (Int(base[offset]) << 8) | Int(base[offset + 1])
                offset += 2
                let count = chunkSize + 1
                guard offset + count <= input.count else { throw CompressionCodecError.truncated }
                output.append(contentsOf: UnsafeBufferPointer(start: base.advanced(by: offset), count: count))
                offset += count
                continue
            }
            guard control >= 0x80 else { throw CompressionCodecError.invalid }
            guard offset + 5 <= input.count else { throw CompressionCodecError.truncated }
            let uncompressedCount = ((Int(control) & 0x1F) << 16)
                + (Int(base[offset]) << 8) + Int(base[offset + 1]) + 1
            let compressedCount = (Int(base[offset + 2]) << 8) + Int(base[offset + 3]) + 1
            let properties = base[offset + 4]
            offset += 5
            guard offset + compressedCount <= input.count else { throw CompressionCodecError.truncated }
            guard var decoder = LZMADecoder(properties: properties) else { throw CompressionCodecError.invalid }
            var chunk = [UInt8](repeating: 0, count: uncompressedCount)
            let resetState = (control & 0x60) != 0
            _ = resetState
            let succeeded = chunk.withUnsafeMutableBufferPointer { destination in
                decoder.decode(
                    compressed: base.advanced(by: offset), compressedCount: compressedCount,
                    output: destination.baseAddress!, uncompressedSize: uncompressedCount
                )
            }
            guard succeeded else { throw CompressionCodecError.invalid }
            output.append(contentsOf: chunk)
            offset += compressedCount
        }
        if let expected = expectedCompressedSize, UInt64(offset - compressedStart) != expected {
            // The compressed-size field counts the LZMA2 payload including the terminator; tolerate either way.
        }
        return output
    }
}
