import Foundation

/// LZBITMAP streams: the bytes 'Z' 'B' 'M' and a flags byte, then blocks,
/// ending with an empty block whose span is 6.
///
/// Each block opens with a little-endian 24-bit span (header included) and a
/// little-endian 24-bit uncompressed size. A block whose span is its size plus
/// 6 is stored verbatim. A compressed block continues with three 24-bit
/// section offsets (distances, escaped masks, modes); the literal pool runs
/// from byte 15 to the first, and the last 17 bytes hold the slot table.
/// See `LZBitmapEncoder` for how the sections are produced.
enum LZBitmapCodec {

    struct Header {
        var flags: UInt8
        /// The largest uncompressed size of a block.
        var blockSize: Int
        /// Whether the mode nibbles are run-length coded.
        var runLengthCodedModes: Bool
        var slotCount: Int
    }

    /// Validates the stream magic and extracts the flags byte.
    static func parseStreamHeader(_ src: UnsafePointer<UInt8>, _ srcSize: Int) -> Header? {
        guard srcSize >= 4 else { return nil }
        guard src[0] == 0x5a, src[1] == 0x42, src[2] == 0x4d else { return nil }
        let flags = src[3]
        // flags must be <= 0xf with bit 3 set, and the low two bits must be 0 or 1
        guard flags <= 0xf, flags & 0x8 != 0, flags & 0x3 <= 1 else { return nil }
        return Header(
            flags: flags, blockSize: flags & 0x3 == 0 ? 0x4000 : 0x8000,
            runLengthCodedModes: flags & 0x4 == 0, slotCount: 12 | Int(flags >> 2 & 1))
    }

    /// Decodes an LZBITMAP stream, returning the number of bytes written.
    static func decode(
        _ dst: UnsafeMutablePointer<UInt8>, _ dstSize: Int,
        _ src: UnsafePointer<UInt8>, _ srcSize: Int
    ) -> Int {
        guard let header = parseStreamHeader(src, srcSize), dstSize > 0 else { return 0 }
        var inPos = 4
        var outPos = 0
        while true {
            guard inPos + 6 <= srcSize else { return 0 }
            let span = Int(src[inPos]) | (Int(src[inPos + 1]) << 8) | (Int(src[inPos + 2]) << 16)
            let uncompressed = Int(src[inPos + 3]) | (Int(src[inPos + 4]) << 8) | (Int(src[inPos + 5]) << 16)
            guard uncompressed <= header.blockSize else { return 0 }
            guard span >= 6, inPos + span <= srcSize else { return 0 }
            let target = min(outPos + uncompressed, dstSize)
            if span == uncompressed + 6 {
                let count = target - outPos
                if count > 0 { memcpy(dst + outPos, src + inPos + 6, count) }
            } else {
                let block = UnsafeBufferPointer(start: src + inPos, count: span)
                let history = UnsafeBufferPointer(start: UnsafePointer(dst), count: outPos)
                guard let decoded = decodeCompressedBlock(block, size: uncompressed, history: history, header: header)
                else { return 0 }
                let count = target - outPos
                if count > 0 { decoded.withUnsafeBufferPointer { _ = memcpy(dst + outPos, $0.baseAddress!, count) } }
            }
            outPos = target
            inPos += span
            if uncompressed == 0 || outPos >= dstSize { break }
        }
        return outPos
    }

    /// Decodes one compressed block of `size` bytes; copies may reach back
    /// into `history`, the output of earlier blocks.
    ///
    /// Rows are 8 bytes, ((size + 63) >> 3) rounded down to a multiple of 8 of
    /// them. Each row has a four-bit mode: modes 0 to 2 take their literal
    /// mask from the escape section and read a new distance of that many
    /// bytes; mode n >= 3 takes slot n - 3, a 10-bit code (mask in the low 8
    /// bits, distance size in the high 2). A set mask bit takes the next pool
    /// byte; a clear bit copies from the current distance back, which starts
    /// each block at 8.
    static func decodeCompressedBlock(
        _ block: UnsafeBufferPointer<UInt8>, size: Int, history: UnsafeBufferPointer<UInt8>, header: Header
    ) -> [UInt8]? {
        let span = block.count
        guard span >= 0x21, size > 0 else { return nil }
        func le24(_ offset: Int) -> Int {
            Int(block[offset]) | Int(block[offset + 1]) << 8 | Int(block[offset + 2]) << 16
        }
        let distancesStart = le24(6), escapesStart = le24(9), modesStart = le24(12)
        let slotsStart = span - 17
        guard distancesStart >= 15, distancesStart <= escapesStart, escapesStart <= modesStart,
            modesStart <= slotsStart
        else { return nil }
        let rowCount = ((size + 63) >> 3) & ~7

        var slotCodes = [Int]()
        for slot in 0..<header.slotCount {
            var code = 0
            for bit in 0..<10 {
                let at = slot * 10 + bit
                code |= Int(block[slotsStart + at >> 3] >> (at & 7) & 1) << bit
            }
            guard code >> 8 != 3 else { return nil }
            slotCodes.append(code)
        }

        var modes = [Int]()
        modes.reserveCapacity(rowCount)
        var nibbles = [Int]()
        for index in modesStart..<slotsStart { nibbles += [Int(block[index] & 0xf), Int(block[index] >> 4)] }
        if header.runLengthCodedModes {
            var index = 0
            while index < nibbles.count, modes.count < rowCount {
                let value = nibbles[index]
                index += 1
                guard value == 0xf, let fill = modes.last else {
                    modes.append(value)
                    continue
                }
                var repeats = 3
                while index < nibbles.count {
                    let count = nibbles[index]
                    repeats += count
                    index += 1
                    if count != 0xf { break }
                }
                modes += [Int](repeating: fill, count: repeats)
            }
        } else {
            modes = Array(nibbles.prefix(rowCount))
        }
        guard modes.count >= rowCount else { return nil }

        var output = [UInt8](repeating: 0, count: size)
        var literal = 15
        var distanceAt = distancesStart
        var escapeAt = escapesStart
        var distance = 8
        var position = 0
        for row in 0..<rowCount where position < size {
            let mode = modes[row]
            let mask: Int
            let distanceSize: Int
            if mode < LZBitmapEncoder.firstSlotMode {
                guard escapeAt < modesStart else { return nil }
                mask = Int(block[escapeAt])
                escapeAt += 1
                distanceSize = mode
            } else {
                let code = slotCodes[mode - LZBitmapEncoder.firstSlotMode]
                mask = code & 0xff
                distanceSize = code >> 8
            }
            if distanceSize > 0 {
                guard distanceAt + distanceSize <= escapesStart else { return nil }
                distance = Int(block[distanceAt]) | (distanceSize == 2 ? Int(block[distanceAt + 1]) << 8 : 0)
                distanceAt += distanceSize
            }
            for k in 0..<8 where position < size {
                if mask >> k & 1 != 0 {
                    guard literal < distancesStart else { return nil }
                    output[position] = block[literal]
                    literal += 1
                } else {
                    let back = history.count + position - distance
                    guard back >= 0 else { return nil }
                    output[position] = back >= history.count ? output[back - history.count] : history[back]
                }
                position += 1
            }
        }
        return output
    }

    /// Encodes a stream at `level` (0, 1 or 2) exactly as the platform does.
    static func encode(
        _ dst: UnsafeMutablePointer<UInt8>, _ dstSize: Int,
        _ src: UnsafePointer<UInt8>, _ srcSize: Int, parameters: LZBitmapEncoder.Parameters
    ) -> Int {
        LZBitmapEncoder.encode(
            UnsafeBufferPointer(start: src, count: srcSize),
            into: UnsafeMutableBufferPointer(start: dst, count: dstSize), parameters: parameters)
    }
}
