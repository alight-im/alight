/// Copies for LZ decoders that have room to spare: each writes whole 8-, 16- or 32-byte blocks
/// and so runs past the bytes asked for. A caller uses them only where the bytes after a copy
/// are scratch that later output overwrites or that no one reads, and falls back to exact
/// copies (`ExactCopy`, `RepeatingMatchCopy`) near the end of its buffers.
///
/// A match `offset` bytes back repeats the `offset` bytes before it. `copy16` twice and
/// `copyFarMatchTail` copy one 16 or more bytes back; `copyNearMatchHead` and
/// `copyNearMatchTail` a nearer one.
enum OverrunningCopy {
    /// The bytes `copyNearMatchHead` writes.
    static let nearMatchHead = 24

    /// Writes the first 24 bytes of a match less than 16 bytes back.
    ///
    /// Such a match repeats the `offset` bytes before it. Reading them back from memory would
    /// wait for the stores just made, so the three words are built in registers instead: the
    /// bytes before the target are loaded once and the later words are those bytes rotated
    /// to where the period falls.
    @inline(__always)
    static func copyNearMatchHead(to target: UnsafeMutablePointer<UInt8>, offset: Int) {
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
    static func copyFarMatchTail(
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
    static func copy16(from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let value = UnsafeRawPointer(source).loadUnaligned(as: SIMD16<UInt8>.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: value, as: SIMD16<UInt8>.self)
    }

    /// For each offset below 16, the smallest multiple of it that is at least 16: a 16-byte
    /// block read that far back holds the bytes the pattern puts at the write position, all of
    /// them written by earlier blocks.
    private static let nearStrides: SIMD16<UInt8> = [16, 16, 16, 18, 16, 20, 18, 21, 16, 18, 20, 22, 24, 26, 28, 30]

    /// Continues a match less than 16 bytes back after `copyNearMatchHead` wrote its first 24
    /// bytes, writing less than 16 bytes past `length`.
    static func copyNearMatchTail(to target: UnsafeMutablePointer<UInt8>, offset: Int, length: Int) {
        var done = nearMatchHead
        let stride = Int(nearStrides[offset])
        if stride == 16 {
            // The pattern repeats every 16 bytes: one block of it is stored over and over.
            let block = UnsafeRawPointer(target + (done &- 16)).loadUnaligned(as: SIMD16<UInt8>.self)
            repeat {
                UnsafeMutableRawPointer(target + done).storeBytes(of: block, as: SIMD16<UInt8>.self)
                done = done &+ 16
            } while done < length
        } else {
            // At most 30 back, within the 24 bytes of the head and the `offset` bytes before it.
            repeat {
                copy16(from: target + (done &- stride), to: target + done)
                done = done &+ 16
            } while done < length
        }
    }
}
