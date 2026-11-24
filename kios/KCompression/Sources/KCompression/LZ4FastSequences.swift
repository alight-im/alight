/// Decodes the LZ4 sequences that need no care: a literal run of at most 14 bytes followed by a
/// match, with enough input and output left that every copy can run past its end.
///
/// Both LZ4 block decoders start each sequence here and fall back to their own checked code for
/// whatever this leaves. A sequence is either decoded whole or not at all: on anything unusual
/// (a long literal run, input or output close to its end, an offset of zero or one reaching
/// before the decoded data) the cursors are left at the start of that sequence, so the checked
/// code sees it from its token and reports it in its own way. Bytes written past the returned
/// output cursor are scratch that later output overwrites.
enum LZ4FastSequences {
    /// Input a sequence may read before its first length-extension check: the token, 16 bytes
    /// of literals, and room for the offset and one extension byte behind a 14-byte run.
    private static let inputMargin = 20
    /// Output a sequence may touch beyond its literals and match: a 16-byte literal store
    /// over a short run, then match copies that overshoot by less than 32 bytes.
    private static let outputMargin = 64

    /// A bound on how far past the returned output cursor `decode` may have written. A literal
    /// run is stored as 16 bytes, a match 16 or more bytes back as 32 bytes and then in steps of
    /// up to 32, a nearer match as 24 bytes; a match is at least 4 bytes long.
    static let overshoot = 32

    /// Decodes sequences from `source[src...]` into `destination[dst...]` while they qualify.
    ///
    /// `history` is the count of decoded bytes directly before `destination` that matches may
    /// reach. On return `src < sourceEnd` whenever a sequence was decoded, so the caller's
    /// end-of-input handling sees the last sequence itself.
    @inline(__always)
    static func decode(
        _ source: UnsafePointer<UInt8>, _ src: inout Int, _ sourceEnd: Int,
        _ destination: UnsafeMutablePointer<UInt8>, _ dst: inout Int, _ destinationEnd: Int,
        history: Int
    ) {
        var input = src
        var output = dst
        let inputLimit = sourceEnd &- inputMargin
        let outputLimit = destinationEnd &- outputMargin
        while input <= inputLimit, output <= outputLimit {
            let token = Int(source[input])
            let literalLength = token >> 4
            if literalLength == 15 { break }
            var next = input &+ 1
            copy16(from: source + next, to: destination + output)
            next = next &+ literalLength
            let matchStart = output &+ literalLength

            let offset = Int(UInt16(littleEndian: UnsafeRawPointer(source + next).loadUnaligned(as: UInt16.self)))
            next = next &+ 2
            if offset == 0 || offset > matchStart &+ history { break }

            var matchLength = (token & 15) &+ 4
            if matchLength == 19 {
                var complete = false
                while next &+ 1 < sourceEnd {
                    let byte = Int(source[next])
                    next = next &+ 1
                    matchLength = matchLength &+ byte
                    if byte != 255 {
                        complete = true
                        break
                    }
                }
                // The extension must end with input to spare, and the match with output to
                // spare; otherwise the checked code takes the sequence.
                if !complete || matchLength > outputLimit &- matchStart { break }
            }

            let target = destination + matchStart
            if offset >= 16 {
                let match = UnsafePointer(target - offset)
                copy16(from: match, to: target)
                copy16(from: match + 16, to: target + 16)
                if matchLength > 32 {
                    copyFarMatchTail(from: match, to: target, offset: offset, length: matchLength)
                }
            } else if matchLength <= nearMatchLimit {
                copyNearMatch(to: target, offset: offset)
            } else {
                // A long run of a short pattern: the checked code fills it without rereading
                // what it has just stored.
                break
            }
            output = matchStart &+ matchLength
            input = next
        }
        src = input
        dst = output
    }

    /// The longest match `copyNearMatch` writes.
    private static let nearMatchLimit = 24

    /// Writes the first 24 bytes of a match less than 16 bytes back.
    ///
    /// Such a match repeats the `offset` bytes before it. Reading them back from memory would
    /// wait for the stores just made, so the three words are built in registers instead: the
    /// bytes before the target are loaded once and the later words are those bytes rotated
    /// to where the period falls.
    @inline(__always)
    private static func copyNearMatch(to target: UnsafeMutablePointer<UInt8>, offset: Int) {
        let raw = UnsafeMutableRawPointer(target)
        let period = UInt64(truncatingIfNeeded: offset)
        let first = UInt64(littleEndian: (raw - offset).loadUnaligned(as: UInt64.self))
        let low: UInt64
        let middle: UInt64
        let high: UInt64
        if offset < 8 {
            // A whole word of the pattern, then the same word advanced by 8 and by 16 bytes
            // within the period. `8 % offset` for offsets 1 to 7 is 0, 0, 2, 0, 3, 2, 1.
            var pattern = first & ((1 &<< (8 &* period)) &- 1)
            pattern |= pattern << (8 &* period)
            pattern |= pattern << (16 &* period)
            pattern |= pattern << (32 &* period)
            let advance = ((0x0102_0300_0200_0000 as UInt64) &>> (8 &* period)) & 0xFF
            let down = 8 &* advance
            let up = 8 &* (period &- advance)
            low = pattern
            middle = (low &>> down) | (low &<< up)
            high = (middle &>> down) | (middle &<< up)
        } else {
            // The period is `first` followed by the low `offset - 8` bytes of the next word;
            // sixteen bytes of it are laid out, and the third word starts `16 - offset` in.
            let second = UInt64(littleEndian: (raw - offset + 8).loadUnaligned(as: UInt64.self))
            let tail = 8 &* (period &- 8)
            low = first
            middle = (second & ((1 &<< tail) &- 1)) | (first &<< tail)
            let skip = 8 &* (16 &- period)
            high = (low >> skip) | (middle &<< (64 &- skip))
        }
        raw.storeBytes(of: low.littleEndian, as: UInt64.self)
        raw.storeBytes(of: middle.littleEndian, toByteOffset: 8, as: UInt64.self)
        raw.storeBytes(of: high.littleEndian, toByteOffset: 16, as: UInt64.self)
    }

    /// Continues a match at least 16 bytes back after its first 32 bytes, in the widest
    /// steps the offset allows, writing less than 32 bytes past `length`.
    private static func copyFarMatchTail(
        from match: UnsafePointer<UInt8>, to target: UnsafeMutablePointer<UInt8>, offset: Int, length: Int
    ) {
        var done = 32
        if offset >= 32 {
            repeat {
                let value = UnsafeRawPointer(match + done).loadUnaligned(as: SIMD32<UInt8>.self)
                UnsafeMutableRawPointer(target + done).storeBytes(of: value, as: SIMD32<UInt8>.self)
                done = done &+ 32
            } while done < length
        } else {
            repeat {
                copy16(from: match + done, to: target + done)
                done = done &+ 16
            } while done < length
        }
    }

    @inline(__always)
    private static func copy16(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let value = UnsafeRawPointer(source).loadUnaligned(as: SIMD16<UInt8>.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: value, as: SIMD16<UInt8>.self)
    }
}
