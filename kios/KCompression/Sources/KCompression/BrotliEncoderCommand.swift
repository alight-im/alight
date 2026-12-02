/// An insert-and-copy command of the brotli encoder (brotli 1.0.9 `command.h`).
struct BrotliCommand {
    var insertLength: UInt32
    /// The copy length in the low 25 bits; the high 7 bits hold the signed difference between
    /// the length code and the copy length (static-dictionary references).
    var copyLength: UInt32
    var distanceExtra: UInt32
    var commandPrefix: UInt16
    var distancePrefix: UInt16

    /// A command copying `copyLength` bytes from `distanceCode` after `insertLength` literals.
    init(
        distanceParameters: BrotliDistanceParameters, insertLength: Int, copyLength: Int,
        copyLengthCodeDelta: Int, distanceCode: Int
    ) {
        let delta = UInt32(UInt8(truncatingIfNeeded: Int8(truncatingIfNeeded: copyLengthCodeDelta)))
        self.insertLength = UInt32(insertLength)
        self.copyLength = UInt32(copyLength) | delta << 25
        (distancePrefix, distanceExtra) = BrotliCommand.prefixEncodeCopyDistance(
            distanceCode, directCodes: Int(distanceParameters.directCodes),
            postfixBits: Int(distanceParameters.postfixBits))
        commandPrefix = BrotliCommand.lengthCode(
            insertLength: insertLength, copyLength: copyLength + copyLengthCodeDelta,
            useLastDistance: distancePrefix & 0x3FF == 0)
    }

    /// A command that only inserts literals (`InitInsertCommand`).
    init(insertOnly insertLength: Int) {
        self.insertLength = UInt32(insertLength)
        copyLength = 4 << 25
        distanceExtra = 0
        distancePrefix = UInt16(BrotliEncoderConstants.distanceShortCodes)
        commandPrefix = BrotliCommand.lengthCode(insertLength: insertLength, copyLength: 4, useLastDistance: false)
    }

    var copyLengthValue: Int { Int(copyLength & 0x1FF_FFFF) }

    /// The copy length the command prefix encodes.
    var copyLengthCode: Int {
        let modifier = copyLength >> 25
        let delta = Int(Int8(truncatingIfNeeded: UInt8(truncatingIfNeeded: modifier | ((modifier & 0x40) << 1))))
        return Int(copyLength & 0x1FF_FFFF) + delta
    }

    /// The distance context of the command (`CommandDistanceContext`).
    var distanceContext: Int {
        let r = commandPrefix >> 6
        let c = commandPrefix & 7
        if (r == 0 || r == 2 || r == 4 || r == 7) && c <= 2 { return Int(c) }
        return 3
    }

    /// Recovers the distance code from the prefix and extra bits (`CommandRestoreDistanceCode`).
    func restoreDistanceCode(_ parameters: BrotliDistanceParameters) -> Int {
        let shortCodes = UInt32(BrotliEncoderConstants.distanceShortCodes)
        let code = UInt32(distancePrefix & 0x3FF)
        if code < shortCodes + parameters.directCodes { return Int(code) }
        let nbits = UInt32(distancePrefix >> 10)
        let postfixMask = (UInt32(1) << parameters.postfixBits) - 1
        let hcode = (code - parameters.directCodes - shortCodes) >> parameters.postfixBits
        let lcode = (code - parameters.directCodes - shortCodes) & postfixMask
        let offset = ((2 + (hcode & 1)) << nbits) &- 4
        return Int(((offset &+ distanceExtra) << parameters.postfixBits) + lcode + parameters.directCodes + shortCodes)
    }

    static func insertLengthCode(_ insertLength: Int) -> Int {
        if insertLength < 6 { return insertLength }
        if insertLength < 130 {
            let nbits = log2Floor(insertLength - 2) - 1
            return (nbits << 1) + ((insertLength - 2) >> nbits) + 2
        }
        if insertLength < 2114 { return log2Floor(insertLength - 66) + 10 }
        if insertLength < 6210 { return 21 }
        if insertLength < 22594 { return 22 }
        return 23
    }

    static func copyLengthCode(_ copyLength: Int) -> Int {
        if copyLength < 10 { return copyLength - 2 }
        if copyLength < 134 {
            let nbits = log2Floor(copyLength - 6) - 1
            return (nbits << 1) + ((copyLength - 6) >> nbits) + 4
        }
        if copyLength < 2118 { return log2Floor(copyLength - 70) + 12 }
        return 23
    }

    static func combineLengthCodes(insertCode: Int, copyCode: Int, useLastDistance: Bool) -> UInt16 {
        let bits64 = (copyCode & 7) | ((insertCode & 7) << 3)
        if useLastDistance && insertCode < 8 && copyCode < 16 {
            return UInt16(copyCode < 8 ? bits64 : bits64 | 64)
        }
        var offset = 2 * ((copyCode >> 3) + 3 * (insertCode >> 3))
        offset = (offset << 5) + 0x40 + ((0x520D40 >> offset) & 0xC0)
        return UInt16(offset | bits64)
    }

    static func lengthCode(insertLength: Int, copyLength: Int, useLastDistance: Bool) -> UInt16 {
        combineLengthCodes(
            insertCode: insertLengthCode(insertLength), copyCode: copyLengthCode(copyLength),
            useLastDistance: useLastDistance)
    }

    /// Splits a distance code into its prefix symbol (with the extra-bit count in bits 10+) and
    /// extra bits (`PrefixEncodeCopyDistance`).
    static func prefixEncodeCopyDistance(_ distanceCode: Int, directCodes: Int, postfixBits: Int) -> (UInt16, UInt32) {
        let shortCodes = BrotliEncoderConstants.distanceShortCodes
        if distanceCode < shortCodes + directCodes {
            return (UInt16(distanceCode), 0)
        }
        let dist = (1 << (postfixBits + 2)) + (distanceCode - shortCodes - directCodes)
        let bucket = log2Floor(dist) - 1
        let postfixMask = (1 << postfixBits) - 1
        let postfix = dist & postfixMask
        let prefix = (dist >> bucket) & 1
        let offset = (2 + prefix) << bucket
        let nbits = bucket - postfixBits
        let code = (nbits << 10) | (shortCodes + directCodes + ((2 * (nbits - 1) + prefix) << postfixBits) + postfix)
        return (UInt16(code), UInt32((dist - offset) >> postfixBits))
    }

    static let insertBase: [UInt32] = [
        0, 1, 2, 3, 4, 5, 6, 8, 10, 14, 18, 26, 34, 50, 66, 98, 130, 194, 322, 578, 1090, 2114, 6210, 22594,
    ]
    static let insertExtra: [UInt32] = [
        0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24,
    ]
    static let copyBase: [UInt32] = [
        2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 18, 22, 30, 38, 54, 70, 102, 134, 198, 326, 582, 1094, 2118,
    ]
    static let copyExtra: [UInt32] = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24,
    ]
}

/// `floor(log2(n))` for n > 0 (`Log2FloorNonZero`).
@inline(__always)
func log2Floor(_ n: Int) -> Int {
    Int.bitWidth - 1 - n.leadingZeroBitCount
}

/// Shared constants of the brotli format the encoder uses.
enum BrotliEncoderConstants {
    static let distanceShortCodes = 16
    static let windowGap = 16
    static let maxDistanceBits: UInt32 = 24
    static let literalContextBits = 6
    static let distanceContextBits = 2
    static let numLiteralSymbols = 256
    static let numCommandSymbols = 704
    static let numBlockLengthSymbols = 26
    static let maxNumberOfBlockTypes = 256
    static let numHistogramDistanceSymbols = 544
    static let codeLengthCodes = 18
    static let repeatPreviousCodeLength = 16
    static let repeatZeroCodeLength = 17
    static let initialRepeatedCodeLength: UInt8 = 8
    /// Distance alphabet size with NPOSTFIX 0 and NDIRECT 0 under the large-window distance limit.
    static let maxSimpleDistanceAlphabetSize = 16 + 62 * 2

    /// The largest backward distance a window of `lgwin` bits allows.
    static func maxBackwardLimit(_ lgwin: Int) -> Int { (1 << lgwin) - windowGap }

    /// Size of a distance alphabet (`BROTLI_DISTANCE_ALPHABET_SIZE`).
    static func distanceAlphabetSize(postfixBits: UInt32, directCodes: UInt32, maxBits: UInt32) -> UInt32 {
        UInt32(distanceShortCodes) + directCodes + (maxBits << (postfixBits + 1))
    }

    /// Block-length prefix code ranges: (offset, extra bits).
    static let blockLengthPrefixRanges: [(offset: UInt32, bits: UInt32)] = [
        (1, 2), (5, 2), (9, 2), (13, 2), (17, 3), (25, 3), (33, 3), (41, 3), (49, 4), (65, 4), (81, 4), (97, 4),
        (113, 5), (145, 5), (177, 5), (209, 5), (241, 6), (305, 6), (369, 7), (497, 8), (753, 9), (1265, 10),
        (2289, 11), (4337, 12), (8433, 13), (16625, 24),
    ]
}

/// Distance coding parameters of a meta-block (`BrotliDistanceParams`).
struct BrotliDistanceParameters {
    var postfixBits: UInt32 = 0
    var directCodes: UInt32 = 0
    var alphabetSizeMax: UInt32
    var alphabetSizeLimit: UInt32
    var maxDistance: Int

    /// Parameters for NPOSTFIX `postfixBits` and NDIRECT `directCodes` (`BrotliInitDistanceParams`).
    init(postfixBits: UInt32, directCodes: UInt32) {
        self.postfixBits = postfixBits
        self.directCodes = directCodes
        alphabetSizeMax = BrotliEncoderConstants.distanceAlphabetSize(
            postfixBits: postfixBits, directCodes: directCodes, maxBits: BrotliEncoderConstants.maxDistanceBits)
        alphabetSizeLimit = alphabetSizeMax
        maxDistance = Int(directCodes) + (1 << (Int(BrotliEncoderConstants.maxDistanceBits) + Int(postfixBits) + 2))
            - (1 << (Int(postfixBits) + 2))
    }
}
