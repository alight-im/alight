/// A byte-exact port of libcompression's LZBITMAP buffer decoder
/// (`compression_decode_buffer` with `COMPRESSION_LZBITMAP`, algorithm values
/// 0x700, 0x701 and 0x702, which all decode the same way), including its
/// behaviour on truncated and corrupted input.
///
/// ## Stream
///
/// `'Z' 'B' 'M' flags`, then blocks. The flags byte must be at most 0xF, have
/// bit 3 set, and have its low two bits 0 or 1: bit 0 selects 32 KiB blocks
/// (16 KiB when clear), bit 2 selects 13 slots with plain mode nibbles (clear:
/// 12 slots with run-length coded modes).
///
/// Each block starts with a little-endian 24-bit span (header included) and a
/// 24-bit uncompressed size. The size must not exceed the block size and the
/// span must not exceed size + 6. A span of exactly size + 6 is a stored block,
/// or the end of the stream when the size is 0. Anything else is a compressed
/// block of at least 33 bytes holding three 24-bit offsets (distances,
/// escapes, modes) with 15 <= distances <= escapes <= modes <= span - 17; the
/// literal pool runs from byte 15 and the last 17 bytes hold the slot table.
///
/// ## Rules
///
/// - Every failure returns 0; no partial output is reported.
/// - Decoding stops and returns `capacity` as soon as the destination is full,
///   without looking at anything after the block that filled it. That is how a
///   truncated stream still yields a prefix.
/// - A stored block needs only the bytes it copies, not its whole span; a
///   compressed block must lie entirely inside the source.
/// - A compressed block is decoded only up to the destination's end: its row
///   count is `((target - start + 63) >> 3) & ~7` with `target` the clamped end.
/// - Rows are 8 bytes. While at least 64 bytes remain before the target (and
///   the block has at least 80 bytes), rows go 8 at a time through a fast path
///   that validates nothing: each row snapshots 8 destination bytes at
///   `max(0, position - distance)` and then stores the row, so a distance under
///   8 reads destination bytes this call has not written yet (the caller's
///   previous contents), and a distance past the start reads from offset 0.
///   The remaining rows are copied byte by byte, which fails on a pointer past
///   the slot table or on a copy reaching before the destination start.
/// - A block that ends inside the destination must consume its literals and
///   distances exactly; a block cut short by the destination must not overrun
///   them. Escapes and modes are not checked for exact consumption.
/// - The decoder keeps per-row state in an 8320-byte scratch buffer that is
///   reused from block to block. With run-length coded modes, a mode section
///   whose first nibble is 15, or one too short for the rows, makes it read
///   scratch bytes left by earlier blocks. Apple's own scratch is uninitialized
///   at the first block (its result is then not determined by the input); this
///   port starts from zeros, which equals Apple given a zero-filled scratch.
///
/// Sources and destinations at or above 4 GiB return 0. Offsets are computed in
/// 64-bit, so sources within 16 MiB of 4 GiB, where Apple's 32-bit offsets
/// could wrap, are not reproduced.
enum LZBitmapBufferDecoder {
    /// Size of the decoder's scratch buffer, as reported by libcompression.
    static let scratchSize = 0x2080
    /// Modes, rewritten into per-row distance sizes.
    private static let modeArea = 0
    /// Mode nibbles (run-length coded streams), rewritten into per-row masks.
    private static let nibbleArea = 0x1040

    /// Decodes an LZBITMAP stream and returns the number of bytes written to
    /// `destination`, or 0 on failure.
    ///
    /// Bytes of `destination` past `capacity` are never touched; bytes in it
    /// may be read before they are written (see the type's rules).
    static func decode(
        _ source: UnsafePointer<UInt8>, count: Int,
        into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int {
        guard count >= 0, capacity >= 0, count >> 32 == 0, capacity >> 32 == 0 else { return 0 }
        guard let header = StreamHeader(source, count: count), capacity > 0 else { return 0 }
        // 64 spare bytes: the run-length decoder's 16-byte stores stay well inside
        // `scratchSize`, but the slack keeps every access provably in bounds.
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: scratchSize + 64) { scratch in
            scratch.initialize(repeating: 0)
            guard let base = scratch.baseAddress else { return 0 }
            var decoder = StreamDecoder(
                source: source, sourceCount: count, destination: destination, capacity: capacity,
                header: header, scratch: base)
            return decoder.run()
        }
    }

    /// The validated flags byte.
    struct StreamHeader {
        let blockSize: Int
        let runLengthCodedModes: Bool
        var slotCount: Int { runLengthCodedModes ? 12 : 13 }

        init?(_ source: UnsafePointer<UInt8>, count: Int) {
            guard count >= 4, source[0] == 0x5A, source[1] == 0x42, source[2] == 0x4D else { return nil }
            let flags = source[3]
            guard flags <= 0xF, flags & 0x8 != 0, flags & 0x3 < 2 else { return nil }
            blockSize = flags & 0x3 == 0 ? 0x4000 : 0x8000
            runLengthCodedModes = flags & 0x4 == 0
        }
    }

    /// One decode call: the cursors over source and destination, and the
    /// state Apple keeps across blocks.
    struct StreamDecoder {
        let source: UnsafePointer<UInt8>
        let sourceCount: Int
        let destination: UnsafeMutablePointer<UInt8>
        let capacity: Int
        let header: StreamHeader
        let scratch: UnsafeMutablePointer<UInt8>
        /// Per mode value: the row's literal mask and distance size. Modes 0-2
        /// take their mask from the escape section; slots fill modes from 3 on;
        /// modes without a slot (15 with 12 slots) mean mask 0, size 0.
        var slotMasks = [UInt8](repeating: 0, count: 16)
        var distanceSizes: [UInt8] = [0, 1, 2] + [UInt8](repeating: 0, count: 13)

        mutating func run() -> Int {
            var output = 0
            var input = 4
            while true {
                guard input + 6 <= sourceCount else { return 0 }
                let block = source + input
                let span = Self.le24(block), size = Self.le24(block + 3)
                guard size <= header.blockSize, span <= size + 6 else { return 0 }
                let end = output + size
                let target = min(end, capacity)
                if span == size + 6 {
                    if size == 0 { return output }
                    let copied = target - output
                    guard copied + input + 6 <= sourceCount else { return 0 }
                    (destination + output).update(from: block + 6, count: copied)
                } else {
                    guard span >= 33, input + span <= sourceCount else { return 0 }
                    guard decodeCompressedBlock(block, span: span, start: output, target: target, fitsWhole: end <= capacity)
                    else { return 0 }
                }
                input += span
                output = target
                if output >= capacity { return output }
            }
        }

        static func le24(_ p: UnsafePointer<UInt8>) -> Int {
            Int(p[0]) | Int(p[1]) << 8 | Int(p[2]) << 16
        }

        /// Decodes `start ..< target` from one compressed block. Every read of
        /// `block` stays below `span`: the section offsets are ordered and at
        /// most `span - 17`, and each cursor is checked against the slot table
        /// before it advances by at most 16 bytes.
        mutating func decodeCompressedBlock(
            _ block: UnsafePointer<UInt8>, span: Int, start: Int, target: Int, fitsWhole: Bool
        ) -> Bool {
            let distancesAt = Self.le24(block + 6), escapesAt = Self.le24(block + 9)
            let modesAt = Self.le24(block + 12), slotsAt = span - 17
            guard distancesAt >= 15, distancesAt <= escapesAt, escapesAt <= modesAt, modesAt <= slotsAt
            else { return false }
            let rows = ((target - start + 63) >> 3) & 0x1FFF_FFF8

            for slot in 0..<header.slotCount {
                let bit = 10 * slot
                let at = slotsAt + (bit >> 3)
                let word = (Int(block[at]) | Int(block[at + 1]) << 8) >> (bit & 6)
                let size = word >> 8 & 3
                guard size != 3 else { return false }
                slotMasks[3 + slot] = UInt8(truncatingIfNeeded: word)
                distanceSizes[3 + slot] = UInt8(size)
            }

            guard expandModes(block, modesAt: modesAt, slotsAt: slotsAt, rows: rows) else { return false }
            guard resolveRows(block, escapesAt: escapesAt, slotsAt: slotsAt, rows: rows) else { return false }
            return copyRows(
                block, distancesAt: distancesAt, escapesAt: escapesAt, slotsAt: slotsAt,
                start: start, target: target, fitsWhole: fitsWhole)
        }

        /// Writes one mode per row into the mode area.
        func expandModes(_ block: UnsafePointer<UInt8>, modesAt: Int, slotsAt: Int, rows: Int) -> Bool {
            let modeBytes = slotsAt - modesAt
            // Nibbles are unpacked 16 bytes at a time; the overshoot reads the
            // slot table, which still lies inside the block.
            func unpack(byteCount: Int, into area: Int) {
                for index in 0..<(byteCount + 15) & ~15 {
                    let byte = block[modesAt + index]
                    scratch[area + 2 * index] = byte & 0xF
                    scratch[area + 2 * index + 1] = byte >> 4
                }
            }
            if header.runLengthCodedModes {
                guard modeBytes <= header.blockSize >> 4 else { return false }
                unpack(byteCount: modeBytes, into: LZBitmapBufferDecoder.nibbleArea)
                decodeRunLengthModes(rows: rows)
            } else {
                guard modeBytes >= rows >> 1 else { return false }
                unpack(byteCount: rows >> 1, into: LZBitmapBufferDecoder.modeArea)
            }
            return true
        }

        /// `_lzbitmap_decode_rle_unsafe`: a nibble of 15 repeats the nibble
        /// before it 3 times plus the following count nibbles, which continue
        /// while a count is 15. Its 16-byte stores are reproduced exactly
        /// because later blocks can read what they leave behind. A first
        /// nibble of 15 decodes nothing, leaving the previous block's modes.
        func decodeRunLengthModes(rows: Int) {
            let nibbles = scratch + LZBitmapBufferDecoder.nibbleArea
            let modes = scratch + LZBitmapBufferDecoder.modeArea
            guard nibbles[0] != 15, rows != 0 else { return }
            var read = 0, written = 0
            repeat {
                (modes + written).update(from: nibbles + read, count: 16)
                var literalRun = 0
                while literalRun < 16, nibbles[read + literalRun] != 15 { literalRun += 1 }
                written += literalRun
                read += literalRun
                if literalRun < 16 {
                    let fill = nibbles[read - 1]
                    (modes + written).update(repeating: fill, count: 16)
                    written += 3
                    read += 1
                    var count: UInt8
                    repeat {
                        count = nibbles[read]
                        read += 1
                        (modes + written).update(repeating: fill, count: 16)
                        written += Int(count)
                    } while count >= 15 && written < rows
                }
            } while written < rows
        }

        /// Replaces each row's mode with its distance size (mode area) and its
        /// literal mask (nibble area), taking escape masks 8 rows at a time.
        func resolveRows(_ block: UnsafePointer<UInt8>, escapesAt: Int, slotsAt: Int, rows: Int) -> Bool {
            var escape = escapesAt
            let modes = scratch + LZBitmapBufferDecoder.modeArea
            let masks = scratch + LZBitmapBufferDecoder.nibbleArea
            return slotMasks.withUnsafeBufferPointer { slotMasks in
                distanceSizes.withUnsafeBufferPointer { distanceSizes in
                    for group in stride(from: 0, to: rows, by: 8) {
                        guard escape <= slotsAt else { return false }
                        // A group takes at most 8 escape bytes, so reading one for every row,
                        // used or not, stays inside the slot table's 17 bytes.
                        for row in group..<group + 8 {
                            // The mode area only ever holds nibbles and the distance sizes an
                            // earlier block left there, all below 16.
                            let mode = Int(modes[row] & 0xF)
                            let escaped = mode < 3
                            masks[row] = escaped ? block[escape] : slotMasks[mode]
                            modes[row] = distanceSizes[mode]
                            escape += escaped ? 1 : 0
                        }
                    }
                    return true
                }
            }
        }

        /// Produces the rows' bytes: the fast path while it applies, then the
        /// validated byte-by-byte tail, then the consumption checks.
        func copyRows(
            _ block: UnsafePointer<UInt8>, distancesAt: Int, escapesAt: Int, slotsAt: Int,
            start: Int, target: Int, fitsWhole: Bool
        ) -> Bool {
            let sizes = scratch + LZBitmapBufferDecoder.modeArea
            let masks = scratch + LZBitmapBufferDecoder.nibbleArea
            var literal = 15, distanceCursor = distancesAt, distance = 8, row = 0, position = start

            if position + 64 <= target, slotsAt >= 63 {
                // Every load below stays inside the block: a group of 8 rows takes at most 16
                // distance bytes and 64 literal bytes, both cursors are at most `slotsAt` less
                // that much when a group starts, and the slot table adds 17 bytes after it.
                LZBitmapLiteralExpansion.steps.withUnsafeBufferPointer { steps in
                    guard let steps = steps.baseAddress else { return }
                    repeat {
                        for _ in 0..<8 {
                            let size = Int(sizes[row])
                            let read = Int(UInt16(littleEndian: UnsafeRawPointer(block + distanceCursor).loadUnaligned(as: UInt16.self)))
                            if size != 0 { distance = size == 1 ? read & 0xFF : read }
                            distanceCursor += size
                            let mask = Int(masks[row])
                            let back = position >= distance ? position - distance : 0
                            let copied = UInt64(littleEndian: UnsafeRawPointer(destination + back).loadUnaligned(as: UInt64.self))
                            let literals = UInt64(littleEndian: UnsafeRawPointer(block + literal).loadUnaligned(as: UInt64.self))
                            let bytes = LZBitmapLiteralExpansion.merge(
                                literals, into: copied, steps: steps + mask * LZBitmapLiteralExpansion.wordsPerMask)
                            literal += mask.nonzeroBitCount
                            UnsafeMutableRawPointer(destination + position).storeBytes(of: bytes.littleEndian, as: UInt64.self)
                            position += 8
                            row += 1
                        }
                    } while position + 64 <= target && distanceCursor <= slotsAt && literal + 48 <= slotsAt
                }
            }

            while position < target {
                guard distanceCursor <= slotsAt, literal <= slotsAt else { return false }
                let size = Int(sizes[row])
                if size != 0 {
                    distance = size == 1 ? Int(block[distanceCursor]) : Int(block[distanceCursor]) | Int(block[distanceCursor + 1]) << 8
                    distanceCursor += size
                }
                let mask = masks[row]
                guard position >= distance || mask == 0xFF else { return false }
                for bit in 0..<8 {
                    if mask >> bit & 1 != 0 {
                        destination[position] = block[literal]
                        literal += 1
                    } else {
                        destination[position] = destination[position - distance]
                    }
                    position += 1
                    if position >= target { break }
                }
                row += 1
            }

            return fitsWhole
                ? literal == distancesAt && distanceCursor == escapesAt
                : literal <= distancesAt && distanceCursor <= escapesAt
        }
    }
}
