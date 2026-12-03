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
            OverrunningCopy.copy16(from: source + next, to: destination + output)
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
                OverrunningCopy.copy16(from: match, to: target)
                OverrunningCopy.copy16(from: match + 16, to: target + 16)
                if matchLength > 32 {
                    OverrunningCopy.copyFarMatchTail(from: match, to: target, offset: offset, length: matchLength)
                }
            } else if matchLength <= OverrunningCopy.nearMatchHead {
                OverrunningCopy.copyNearMatchHead(to: target, offset: offset)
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
}
