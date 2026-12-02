/// yzip pixel formats: plane layout per format and the row conversions between
/// caller-visible pixel rows and the codec's internal planar 16-bit rows.
///
/// Formats 0-16 select a plane count, per-plane component count, chroma
/// subsampling, bit depth constraints and a conversion pair. Internally every
/// plane row is coded as one run of 16-bit samples: interleaved components are
/// split into consecutive per-component runs, RGB(A) is decorrelated into
/// G, U, V(, A), and Bayer/quad-Bayer mosaics are regrouped by site.
enum YZipPixelFormat {
    static let count = 17

    /// Planes per format.
    static let planeCounts: [Int] = [1, 3, 3, 3, 2, 4, 1, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1]

    static func planeCount(_ format: Int) -> Int {
        (0..<count).contains(format) ? planeCounts[format] : 0
    }

    /// Horizontal subsampling shift of planes after the first: formats 1, 2, 7,
    /// 8, 10 and 11 halve chroma width.
    static func widthShift(_ format: Int, plane: Int) -> Int {
        guard plane > 0 else { return 0 }
        return [1, 2, 7, 8, 10, 11].contains(format) ? 1 : 0
    }

    /// Vertical subsampling shift of planes after the first: formats 1, 7 and 10
    /// halve chroma height.
    static func heightShift(_ format: Int, plane: Int) -> Int {
        guard plane > 0 else { return 0 }
        return [1, 7, 10].contains(format) ? 1 : 0
    }

    /// Components carried by one plane: formats 7-12 pair two components in
    /// the second plane, 13 is RGB and 14 is RGBA in a single plane.
    static func components(_ format: Int, plane: Int) -> Int {
        switch format {
        case ...6: return 1
        case 7...12: return plane == 0 ? 1 : 2
        case 13: return 3
        case 14: return 4
        case 15, 16: return 1
        default: return 0
        }
    }

    /// Bytes per pixel of a plane: components, doubled above 8 bits.
    static func bytesPerPixel(_ format: Int, bits: Int, plane: Int) -> Int {
        components(format, plane: plane) << (bits > 8 ? 1 : 0)
    }

    /// Formats whose samples are stored left-justified in 16-bit words.
    static func isMSBLayout(_ format: Int) -> Bool {
        [6, 10, 11, 12].contains(format)
    }

    /// Source rows converted together: two for Bayer, four for quad-Bayer.
    static func convertAtOnce(_ format: Int) -> Int {
        format == 15 ? 2 : (format == 16 ? 4 : 1)
    }

    /// Source rows folded into each internal row: two for both mosaics.
    static func processAtOnce(_ format: Int) -> Int {
        format == 15 || format == 16 ? 2 : 1
    }

    /// The bit depth a format accepts for a requested depth, or 0 when the
    /// format cannot carry it.
    static func acceptedBits(_ format: Int, requested: Int) -> Int {
        let requested = requested & 0xFF
        switch format {
        case 6, 10, 11, 12: return (9...15).contains(requested) ? requested : 0
        case 13, 14, 16: return 8
        default: return requested
        }
    }

    /// Validation message for an image geometry, or nil when it is acceptable.
    static func invalidReason(format: Int, width: Int, height: Int, bits: Int) -> String? {
        guard (0..<count).contains(format) else { return "unknown format" }
        guard width != 0, height != 0 else { return "width/height is 0" }
        guard (width | height) >> 16 == 0 else { return "width/height too large" }
        let evenWidthFormats = [1, 2, 7, 8, 10, 11]
        var widthMask = evenWidthFormats.contains(format) ? 1 : 0
        if format == 15 { widthMask |= 1 } else if format == 16 { widthMask |= 3 }
        guard width & widthMask == 0 else { return "width/format invalid" }
        // The mosaic formats reuse their width mask for height.
        let heightMask = ([1, 7, 10].contains(format) ? 1 : 0) | (format == 15 ? 1 : (format == 16 ? 3 : 0))
        guard height & heightMask == 0 else { return "height/format invalid" }
        guard (8...16).contains(bits), acceptedBits(format, requested: bits) == bits else {
            return "bits/sample invalid"
        }
        return nil
    }
}

/// Converts between caller pixel rows and internal 16-bit sample rows. A
/// conversion handles `convertAtOnce` source rows and produces
/// `convertAtOnce / processAtOnce` internal rows, each `internalStride`
/// samples apart in `rows`.
struct YZipRowConversion {
    let format: Int
    let bits: Int
    let components: Int

    /// The platform has no conversion for quad-Bayer above 8 bits or for
    /// three- or four-component planes outside formats 13 and 14.
    init?(format: Int, bits: Int, components: Int) {
        switch format {
        case 13, 14, 15: break
        case 16: guard bits <= 8 else { return nil }
        default: guard components == 1 || components == 2 else { return nil }
        }
        self.format = format
        self.bits = bits
        self.components = components
    }

    /// Reads `convertAtOnce` source rows starting at `source` (rows `sourceStride`
    /// bytes apart, `rowsAvailable` of them readable) into internal rows.
    func toInternal(
        _ rows: UnsafeMutablePointer<UInt16>, internalStride: Int,
        source: UnsafeRawPointer, sourceStride: Int, rowsAvailable: Int, width: Int
    ) {
        func byte(_ row: Int, _ column: Int) -> UInt16 {
            row < rowsAvailable ? UInt16(source.load(fromByteOffset: row * sourceStride + column, as: UInt8.self)) : 0
        }
        func word(_ row: Int, _ column: Int) -> UInt16 {
            row < rowsAvailable
                ? source.loadUnaligned(fromByteOffset: row * sourceStride + column * 2, as: UInt16.self) : 0
        }
        switch format {
        case 13, 14:
            let alpha = format == 14
            let pixel = alpha ? 4 : 3
            for x in 0..<width {
                let r = UInt8(byte(0, x * pixel)), g = UInt8(byte(0, x * pixel + 1)), b = UInt8(byte(0, x * pixel + 2))
                rows[x] = UInt16(g)
                rows[width + x] = UInt16((r &- g) ^ 0x80)
                let mean = UInt8((UInt16(g) + UInt16(r)) >> 1)
                rows[2 * width + x] = UInt16((b &- mean) ^ 0x80)
                if alpha { rows[3 * width + x] = byte(0, x * pixel + 3) }
            }
        case 15:
            let half = width >> 1
            let read: (Int, Int) -> UInt16 = bits <= 8 ? byte : word
            var i = 0
            var j = 0
            while j + 2 <= width {
                rows[i] = read(0, j + 1)
                rows[half + i] = read(1, j)
                rows[(width & ~1) + i] = read(1, j + 1)
                rows[2 * half + half + i] = read(0, j)
                i += 1
                j += 2
            }
        case 16:
            let half = width >> 1
            let threeHalves = 2 * half + half
            var i = 0
            var j = 0
            while j + 4 <= width {
                for (target, sourceRows) in [(0, (0, 2)), (internalStride, (1, 3))] {
                    let row = rows + target
                    row[i] = byte(sourceRows.0, j)
                    row[i + 1] = byte(sourceRows.0, j + 1)
                    row[half + i] = byte(sourceRows.0, j + 2)
                    row[half + i + 1] = byte(sourceRows.0, j + 3)
                    row[width + i] = byte(sourceRows.1, j)
                    row[width + i + 1] = byte(sourceRows.1, j + 1)
                    row[threeHalves + i] = byte(sourceRows.1, j + 2)
                    row[threeHalves + i + 1] = byte(sourceRows.1, j + 3)
                }
                i += 2
                j += 4
            }
        default:
            for x in 0..<width {
                for c in 0..<components {
                    rows[c * width + x] = bits <= 8 ? byte(0, x * components + c) : word(0, x * components + c)
                }
            }
        }
    }

    /// Writes internal rows back as `convertAtOnce` caller rows; rows at or past
    /// `rowsAvailable` are not written.
    func fromInternal(
        _ rows: UnsafePointer<UInt16>, internalStride: Int,
        destination: UnsafeMutableRawPointer, destinationStride: Int, rowsAvailable: Int, width: Int
    ) {
        func putByte(_ row: Int, _ column: Int, _ value: UInt16) {
            guard row < rowsAvailable else { return }
            destination.storeBytes(of: UInt8(truncatingIfNeeded: value), toByteOffset: row * destinationStride + column, as: UInt8.self)
        }
        func putWord(_ row: Int, _ column: Int, _ value: UInt16) {
            guard row < rowsAvailable else { return }
            destination.storeBytes(of: value, toByteOffset: row * destinationStride + column * 2, as: UInt16.self)
        }
        switch format {
        case 13, 14:
            let alpha = format == 14
            let pixel = alpha ? 4 : 3
            for x in 0..<width {
                let g = UInt8(truncatingIfNeeded: rows[x])
                let r = (UInt8(truncatingIfNeeded: rows[width + x]) &+ g) ^ 0x80
                let mean = UInt8((UInt16(g) + UInt16(r)) >> 1)
                let b = (UInt8(truncatingIfNeeded: rows[2 * width + x]) &+ mean) ^ 0x80
                putByte(0, x * pixel, UInt16(r))
                putByte(0, x * pixel + 1, UInt16(g))
                putByte(0, x * pixel + 2, UInt16(b))
                if alpha { putByte(0, x * pixel + 3, rows[3 * width + x]) }
            }
        case 15:
            let half = width >> 1
            let put: (Int, Int, UInt16) -> Void = bits <= 8 ? putByte : putWord
            var i = 0
            var j = 0
            while j + 2 <= width {
                put(0, j + 1, rows[i])
                put(1, j, rows[half + i])
                put(1, j + 1, rows[(width & ~1) + i])
                put(0, j, rows[2 * half + half + i])
                i += 1
                j += 2
            }
        case 16:
            let half = width >> 1
            let threeHalves = 2 * half + half
            var i = 0
            var j = 0
            while j + 4 <= width {
                for (target, sourceRows) in [(0, (0, 2)), (internalStride, (1, 3))] {
                    let row = rows + target
                    putByte(sourceRows.0, j, row[i])
                    putByte(sourceRows.0, j + 1, row[i + 1])
                    putByte(sourceRows.0, j + 2, row[half + i])
                    putByte(sourceRows.0, j + 3, row[half + i + 1])
                    putByte(sourceRows.1, j, row[width + i])
                    putByte(sourceRows.1, j + 1, row[width + i + 1])
                    putByte(sourceRows.1, j + 2, row[threeHalves + i])
                    putByte(sourceRows.1, j + 3, row[threeHalves + i + 1])
                }
                i += 2
                j += 4
            }
        default:
            for x in 0..<width {
                for c in 0..<components {
                    let value = rows[c * width + x]
                    if bits <= 8 { putByte(0, x * components + c, value) } else { putWord(0, x * components + c, value) }
                }
            }
        }
    }
}
