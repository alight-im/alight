/// liblzma 5.4.3's .xz stream decoder (`stream_decoder.c` with `block_decoder.c`,
/// `block_header_decoder.c`, `filter_flags_decoder.c` and `index_hash.c`), configured the way
/// `lzma_auto_decoder(strm, UINT64_MAX, 0)` configures it. It reads a single stream with no
/// memory limit, verifies the supported checks, and ignores anything after the stream footer.
final class XZStreamDecoder: LZMAChainDecoder {
    private enum Sequence {
        case streamHeader
        case blockHeader
        case blockInitialization
        case blockRun
        case index
        case streamFooter
    }

    private static let headerMagic: [UInt8] = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
    private static let footerMagic: [UInt8] = [0x59, 0x5A]
    /// `LZMA_VLI_MAX`.
    static let maximumVLI = UInt64.max / 2
    /// `UNPADDED_SIZE_MAX`.
    static let maximumUnpaddedSize = maximumVLI & ~3

    private var sequence = Sequence.streamHeader
    private var position = 0
    private var buffer = [UInt8](repeating: 0, count: 1024)
    private var checkID = 0
    private var blockHeaderSize = 0
    private var block: XZBlockDecoder?
    private var indexHash = XZIndexHash()

    func decode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> LZMACoderStatus {
        while true {
            switch sequence {
            case .streamHeader:
                copyIntoBuffer(input, &inPosition, inSize, upTo: 12)
                if position < 12 { return .ok }
                position = 0
                guard let flags = decodeStreamHeader() else { return .error }
                checkID = flags
                sequence = .blockHeader
            case .blockHeader:
                if inPosition >= inSize { return .ok }
                if position == 0 {
                    if input[inPosition] == 0x00 {
                        sequence = .index
                        continue
                    }
                    blockHeaderSize = (Int(input[inPosition]) + 1) * 4
                }
                copyIntoBuffer(input, &inPosition, inSize, upTo: blockHeaderSize)
                if position < blockHeaderSize { return .ok }
                position = 0
                sequence = .blockInitialization
            case .blockInitialization:
                guard let header = XZBlockHeader(buffer, size: blockHeaderSize, checkID: checkID),
                    let decoder = XZBlockDecoder(header: header, checkID: checkID)
                else { return .error }
                block = decoder
                sequence = .blockRun
            case .blockRun:
                guard let block else { return .error }
                let status = block.decode(input, &inPosition, inSize, output, &outPosition, outSize)
                if status != .streamEnd { return status }
                guard indexHash.appendBlock(unpaddedSize: block.unpaddedSize, uncompressedSize: block.uncompressedSize)
                else { return .error }
                self.block = nil
                sequence = .blockHeader
            case .index:
                if inPosition >= inSize { return .ok }
                let status = indexHash.decode(input, &inPosition, inSize)
                if status != .streamEnd { return status }
                sequence = .streamFooter
            case .streamFooter:
                copyIntoBuffer(input, &inPosition, inSize, upTo: 12)
                if position < 12 { return .ok }
                position = 0
                guard let footer = decodeStreamFooter(), indexHash.size == footer.backwardSize, footer.checkID == checkID
                else { return .error }
                return .streamEnd
            }
        }
    }

    /// `lzma_bufcpy` into the header buffer.
    private func copyIntoBuffer(_ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int, upTo end: Int) {
        let count = Swift.min(inSize - inPosition, end - position)
        for offset in 0..<count {
            buffer[position + offset] = input[inPosition + offset]
        }
        inPosition += count
        position += count
    }

    /// `lzma_stream_header_decode`: returns the check ID, or `nil` when the header is invalid.
    private func decodeStreamHeader() -> Int? {
        guard Array(buffer[0..<6]) == Self.headerMagic else { return nil }
        let crc = buffer.withUnsafeBufferPointer { XZCRC32.update(0, UnsafeBufferPointer(rebasing: $0[6..<8])) }
        guard crc == readLittleEndian32(at: 8), buffer[6] == 0, buffer[7] & 0xF0 == 0 else { return nil }
        return Int(buffer[7] & 0x0F)
    }

    /// `lzma_stream_footer_decode`.
    private func decodeStreamFooter() -> (checkID: Int, backwardSize: UInt64)? {
        guard Array(buffer[10..<12]) == Self.footerMagic else { return nil }
        let crc = buffer.withUnsafeBufferPointer { XZCRC32.update(0, UnsafeBufferPointer(rebasing: $0[4..<10])) }
        guard crc == readLittleEndian32(at: 0), buffer[8] == 0, buffer[9] & 0xF0 == 0 else { return nil }
        return (Int(buffer[9] & 0x0F), (UInt64(readLittleEndian32(at: 4)) + 1) * 4)
    }

    private func readLittleEndian32(at offset: Int) -> UInt32 {
        UInt32(buffer[offset]) | UInt32(buffer[offset + 1]) << 8 | UInt32(buffer[offset + 2]) << 16
            | UInt32(buffer[offset + 3]) << 24
    }
}

/// Decodes a variable-length integer the way `lzma_vli_decode` does in single-call mode:
/// the whole integer must be within `bytes[position..<end]`.
func decodeXZVariableLengthInteger(_ bytes: [UInt8], _ position: inout Int, _ end: Int) -> UInt64? {
    var value: UInt64 = 0
    var count = 0
    guard position < end else { return nil }
    repeat {
        let byte = bytes[position]
        position += 1
        value += UInt64(byte & 0x7F) << (UInt64(count) * 7)
        count += 1
        if byte & 0x80 == 0 {
            if byte == 0x00, count > 1 { return nil }
            return value
        }
        if count == 9 { return nil }
    } while position < end
    return nil
}

/// The number of bytes `value` takes as a variable-length integer (`lzma_vli_size`).
func xzVariableLengthIntegerSize(_ value: UInt64) -> UInt64 {
    var size: UInt64 = 0
    var remaining = value
    repeat {
        remaining >>= 7
        size += 1
    } while remaining != 0
    return size
}

/// A parsed block header (`lzma_block_header_decode` plus the filter-chain checks of
/// `lzma_raw_decoder_memusage`).
struct XZBlockHeader {
    enum Filter {
        case lzma2(dictionarySize: UInt64)
        case delta(distance: Int)
        case branch(XZBranchArchitecture, startOffset: UInt32)
    }

    let headerSize: Int
    /// The declared compressed size, or `nil` when the header leaves it out.
    let compressedSize: UInt64?
    /// The declared uncompressed size, or `nil` when the header leaves it out.
    let uncompressedSize: UInt64?
    /// The filters in header order; LZMA2 is last.
    let filters: [Filter]

    init?(_ bytes: [UInt8], size: Int, checkID: Int) {
        headerSize = size
        let crcEnd = size - 4
        let crc = bytes.withUnsafeBufferPointer { XZCRC32.update(0, UnsafeBufferPointer(rebasing: $0[0..<crcEnd])) }
        let stored =
            UInt32(bytes[crcEnd]) | UInt32(bytes[crcEnd + 1]) << 8 | UInt32(bytes[crcEnd + 2]) << 16
            | UInt32(bytes[crcEnd + 3]) << 24
        guard crc == stored, bytes[1] & 0x3C == 0 else { return nil }
        var position = 2
        if bytes[1] & 0x40 != 0 {
            guard let size = decodeXZVariableLengthInteger(bytes, &position, crcEnd), size != 0 else { return nil }
            let unpadded = size &+ UInt64(headerSize) &+ UInt64(XZIntegrityCheck.size(of: checkID))
            guard size <= XZStreamDecoder.maximumVLI, unpadded <= XZStreamDecoder.maximumUnpaddedSize else { return nil }
            compressedSize = size
        } else {
            compressedSize = nil
        }
        if bytes[1] & 0x80 != 0 {
            guard let size = decodeXZVariableLengthInteger(bytes, &position, crcEnd) else { return nil }
            uncompressedSize = size
        } else {
            uncompressedSize = nil
        }
        var filters: [Filter] = []
        for _ in 0..<(Int(bytes[1] & 3) + 1) {
            guard let id = decodeXZVariableLengthInteger(bytes, &position, crcEnd), id < 1 << 62,
                let propertiesSize = decodeXZVariableLengthInteger(bytes, &position, crcEnd),
                UInt64(crcEnd - position) >= propertiesSize
            else { return nil }
            let properties = Array(bytes[position..<(position + Int(propertiesSize))])
            position += Int(propertiesSize)
            guard let filter = Self.decodeFilter(id: id, properties: properties) else { return nil }
            filters.append(filter)
        }
        while position < crcEnd {
            guard bytes[position] == 0 else { return nil }
            position += 1
        }
        // `lzma_validate_chain`: only the last filter may be LZMA2, and it must be.
        for (index, filter) in filters.enumerated() {
            if case .lzma2 = filter {
                guard index == filters.count - 1 else { return nil }
            } else if index == filters.count - 1 {
                return nil
            }
        }
        self.filters = filters
    }

    /// `lzma_properties_decode` for the filters the decoder supports.
    private static func decodeFilter(id: UInt64, properties: [UInt8]) -> Filter? {
        if id == 0x21 {
            guard properties.count == 1, properties[0] & 0xC0 == 0, properties[0] <= 40 else { return nil }
            if properties[0] == 40 { return .lzma2(dictionarySize: UInt64(UInt32.max)) }
            let size = UInt64(2 | (properties[0] & 1)) << (UInt64(properties[0]) / 2 + 11)
            return .lzma2(dictionarySize: size)
        }
        if id == 0x03 {
            guard properties.count == 1 else { return nil }
            return .delta(distance: Int(properties[0]) + 1)
        }
        guard let architecture = XZBranchArchitecture(filterID: id) else { return nil }
        switch properties.count {
        case 0:
            return .branch(architecture, startOffset: 0)
        case 4:
            let offset =
                UInt32(properties[0]) | UInt32(properties[1]) << 8 | UInt32(properties[2]) << 16
                | UInt32(properties[3]) << 24
            guard offset & (architecture.alignment - 1) == 0 else { return nil }
            return .branch(architecture, startOffset: offset)
        default:
            return nil
        }
    }
}

/// liblzma's block decoder (`block_decoder.c`): runs the filter chain within the block's
/// declared sizes, then reads the block padding and the check.
final class XZBlockDecoder {
    private enum Sequence {
        case code
        case padding
        case check
    }

    private let header: XZBlockHeader
    private let chain: LZMAChainDecoder
    private var sequence = Sequence.code
    private var compressedSize: UInt64 = 0
    /// The compressed size without the block padding, recorded once the filter chain ends.
    private var dataSize: UInt64 = 0
    private(set) var uncompressedSize: UInt64 = 0
    private let compressedLimit: UInt64
    private let uncompressedLimit: UInt64
    private var check: XZIntegrityCheck
    private var storedCheck: [UInt8] = []
    private let checkSize: Int

    init?(header: XZBlockHeader, checkID: Int) {
        self.header = header
        checkSize = XZIntegrityCheck.size(of: checkID)
        compressedLimit =
            header.compressedSize
            ?? (XZStreamDecoder.maximumUnpaddedSize - UInt64(header.headerSize) - UInt64(checkSize))
        uncompressedLimit = header.uncompressedSize ?? XZStreamDecoder.maximumVLI
        check = XZIntegrityCheck(id: checkID)
        var chain: LZMAChainDecoder?
        for filter in header.filters.reversed() {
            switch filter {
            case .lzma2(let dictionarySize):
                guard let dictionary = LZMADictionaryDecoder(dictionarySize: dictionarySize, coder: LZMA2ChunkDecoder())
                else { return nil }
                chain = dictionary
            case .delta(let distance):
                guard let next = chain else { return nil }
                chain = XZDeltaDecoder(distance: distance, next: next)
            case .branch(let architecture, let startOffset):
                guard let next = chain else { return nil }
                chain = XZBranchConverterDecoder(architecture: architecture, startOffset: startOffset, next: next)
            }
        }
        guard let chain else { return nil }
        self.chain = chain
    }

    /// The block's unpadded size once it has been decoded (`lzma_block_unpadded_size`).
    var unpaddedSize: UInt64 {
        dataSize + UInt64(header.headerSize) + UInt64(checkSize)
    }

    func decode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> LZMACoderStatus {
        if sequence == .code {
            let inStart = inPosition
            let outStart = outPosition
            let inStop = inPosition + Int(Swift.min(UInt64(inSize - inPosition), compressedLimit - compressedSize))
            let outStop =
                outPosition + Int(Swift.min(UInt64(outSize - outPosition), uncompressedLimit - uncompressedSize))
            let status = chain.decode(input, &inPosition, inStop, output, &outPosition, outStop)
            let inUsed = inPosition - inStart
            let outUsed = outPosition - outStart
            compressedSize += UInt64(inUsed)
            uncompressedSize += UInt64(outUsed)
            if status == .ok {
                let compressedDone = compressedSize == header.compressedSize
                let uncompressedDone = uncompressedSize == header.uncompressedSize
                if compressedDone, uncompressedDone { return .error }
                if compressedDone, outPosition < outSize { return .error }
                if uncompressedDone, inPosition < inSize { return .error }
            }
            if outUsed > 0 { check.update(output.advanced(by: outStart), count: outUsed) }
            if status != .streamEnd { return status }
            if let declared = header.compressedSize, declared != compressedSize { return .error }
            if let declared = header.uncompressedSize, declared != uncompressedSize { return .error }
            dataSize = compressedSize
            sequence = .padding
        }
        if sequence == .padding {
            while compressedSize & 3 != 0 {
                if inPosition >= inSize { return .ok }
                compressedSize += 1
                let byte = input[inPosition]
                inPosition += 1
                if byte != 0x00 { return .error }
            }
            if check.id == 0 { return .streamEnd }
            sequence = .check
        }
        let count = Swift.min(inSize - inPosition, checkSize - storedCheck.count)
        storedCheck += UnsafeBufferPointer(start: input.advanced(by: inPosition), count: count)
        inPosition += count
        if storedCheck.count < checkSize { return .ok }
        if XZIntegrityCheck.isSupported(check.id), storedCheck != check.finish() { return .error }
        return .streamEnd
    }
}

/// liblzma's index hash (`index_hash.c`): checks the index against the blocks decoded.
///
/// liblzma compares SHA-256 hashes of the two record lists; this compares the lists themselves.
struct XZIndexHash {
    private enum Sequence {
        case block
        case count
        case unpadded
        case uncompressed
        case paddingInitialization
        case padding
        case crc32
    }

    private struct Totals {
        var blocksSize: UInt64 = 0
        var uncompressedSize: UInt64 = 0
        var count: UInt64 = 0
        var indexListSize: UInt64 = 0
        var records: [UInt64] = []

        mutating func append(unpaddedSize: UInt64, uncompressedSize: UInt64) {
            blocksSize &+= (unpaddedSize &+ 3) & ~3
            self.uncompressedSize &+= uncompressedSize
            indexListSize &+= xzVariableLengthIntegerSize(unpaddedSize) + xzVariableLengthIntegerSize(uncompressedSize)
            count += 1
            records += [unpaddedSize, uncompressedSize]
        }
    }

    private var sequence = Sequence.block
    private var blocks = Totals()
    private var records = Totals()
    private var remaining: UInt64 = 0
    private var unpaddedSize: UInt64 = 0
    private var uncompressedSize: UInt64 = 0
    private var position = 0
    private var integer: UInt64 = 0
    private var crc32: UInt32 = 0

    private static func indexSizeUnpadded(count: UInt64, listSize: UInt64) -> UInt64 {
        1 + xzVariableLengthIntegerSize(count) + listSize + 4
    }

    /// The size of the index the blocks so far call for (`lzma_index_hash_size`).
    var size: UInt64 {
        (Self.indexSizeUnpadded(count: blocks.count, listSize: blocks.indexListSize) + 3) & ~3
    }

    /// `lzma_index_hash_append`.
    mutating func appendBlock(unpaddedSize: UInt64, uncompressedSize: UInt64) -> Bool {
        guard unpaddedSize >= 5, unpaddedSize <= XZStreamDecoder.maximumUnpaddedSize,
            uncompressedSize <= XZStreamDecoder.maximumVLI
        else { return false }
        blocks.append(unpaddedSize: unpaddedSize, uncompressedSize: uncompressedSize)
        let streamSize = 12 &+ blocks.blocksSize &+ size &+ 12
        return blocks.blocksSize <= XZStreamDecoder.maximumVLI
            && blocks.uncompressedSize <= XZStreamDecoder.maximumVLI
            && size <= 1 << 34 && streamSize <= XZStreamDecoder.maximumVLI
    }

    /// `lzma_index_hash_decode`, called with at least one byte available.
    mutating func decode(_ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int) -> LZMACoderStatus {
        let inStart = inPosition
        var status = LZMACoderStatus.ok
        decoding: while inPosition < inSize {
            switch sequence {
            case .block:
                let byte = input[inPosition]
                inPosition += 1
                if byte != 0x00 { return .error }
                sequence = .count
            case .count:
                status = continueVariableLengthInteger(input, &inPosition, inSize)
                if status != .streamEnd { break decoding }
                status = .ok
                remaining = integer
                if remaining != blocks.count { return .error }
                position = 0
                sequence = remaining == 0 ? .paddingInitialization : .unpadded
            case .unpadded, .uncompressed:
                status = continueVariableLengthInteger(input, &inPosition, inSize)
                if status != .streamEnd { break decoding }
                status = .ok
                position = 0
                if sequence == .unpadded {
                    unpaddedSize = integer
                    if unpaddedSize < 5 || unpaddedSize > XZStreamDecoder.maximumUnpaddedSize { return .error }
                    sequence = .uncompressed
                } else {
                    uncompressedSize = integer
                    records.append(unpaddedSize: unpaddedSize, uncompressedSize: uncompressedSize)
                    if blocks.blocksSize < records.blocksSize || blocks.uncompressedSize < records.uncompressedSize
                        || blocks.indexListSize < records.indexListSize
                    {
                        return .error
                    }
                    remaining -= 1
                    sequence = remaining == 0 ? .paddingInitialization : .unpadded
                }
            case .paddingInitialization:
                position =
                    Int((4 &- Self.indexSizeUnpadded(count: records.count, listSize: records.indexListSize)) & 3)
                sequence = .padding
                fallthrough
            case .padding:
                if position > 0 {
                    position -= 1
                    let byte = input[inPosition]
                    inPosition += 1
                    if byte != 0x00 { return .error }
                    continue decoding
                }
                if blocks.blocksSize != records.blocksSize || blocks.uncompressedSize != records.uncompressedSize
                    || blocks.indexListSize != records.indexListSize || blocks.records != records.records
                {
                    return .error
                }
                crc32 = XZCRC32.update(crc32, UnsafeBufferPointer(start: input.advanced(by: inStart), count: inPosition - inStart))
                sequence = .crc32
                fallthrough
            case .crc32:
                repeat {
                    if inPosition == inSize { return .ok }
                    let byte = input[inPosition]
                    inPosition += 1
                    if UInt8(truncatingIfNeeded: crc32 >> (UInt32(position) * 8)) != byte { return .error }
                    position += 1
                } while position < 4
                return .streamEnd
            }
        }
        if inPosition > inStart {
            crc32 = XZCRC32.update(crc32, UnsafeBufferPointer(start: input.advanced(by: inStart), count: inPosition - inStart))
        }
        return status
    }

    /// `lzma_vli_decode` in multi-call mode into `integer`, with `position` as the byte count.
    private mutating func continueVariableLengthInteger(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int
    ) -> LZMACoderStatus {
        if position == 0 { integer = 0 }
        repeat {
            let byte = input[inPosition]
            inPosition += 1
            integer += UInt64(byte & 0x7F) << (UInt64(position) * 7)
            position += 1
            if byte & 0x80 == 0 {
                if byte == 0x00, position > 1 { return .error }
                return .streamEnd
            }
            if position == 9 { return .error }
        } while inPosition < inSize
        return .ok
    }
}
