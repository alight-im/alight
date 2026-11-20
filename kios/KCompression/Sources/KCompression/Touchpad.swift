import Foundation

/// Touchpad pressure-image codec, byte-exact with the platform
/// libcompression exports `touchpadCodecCreate`, `touchpadCodecDestroy`,
/// `touchpadCodecEncodeImage`, `touchpadCodecDecodeImage` and
/// `touchpadGetInfoWithCompressedBuffer`, including the state a codec
/// carries from frame to frame and its behavior on bad arguments, short
/// destinations and damaged streams.
///
/// The codec is a predictive entropy coder for signed 16-bit sample grids.
/// Each sample is predicted with the median edge detector from its left
/// neighbor `a` (in the current image) and the reference samples `b` (above),
/// `c` (above-left) and `d` (above-right). The prediction error is coded with
/// an adaptive Golomb-Rice code whose parameters live in one of 63 contexts
/// selected by three quantized gradients.
///
/// # Reference rows and frames
///
/// A codec keeps a work buffer holding the last image it encoded or decoded.
/// A *key frame* (header flag bit 0) first resets the model: all contexts
/// return to their initial values, the work buffer is zeroed and the frame
/// counter returns to 0. In a key frame row 0 is predicted from zeros and
/// row `y > 0` from row `y - 1` of the same image. In a *delta frame* every
/// row is predicted from the same row of the previous image held in the work
/// buffer, and the contexts continue adapting from where the previous frame
/// left them. The encoder makes a key frame when the caller passes flag 1
/// or when its frame counter is 0; the counter increments after every
/// successful encode. Decoding never touches the counter except through the
/// key-frame reset.
///
/// # Bitstream (LSB-first: the first bit is bit 0 of byte 0)
///
/// - Flags: `v = flags + 1`; 5 bits `L = floor(log2(v))`, then `L` bits of
///   `v - 2^L` (fields over 16 bits are read as 16 low bits, then the rest).
/// - When flag bit 0 is set: 4 bits `B = floor(log2(width | height))`, then
///   width and height in `B + 1` bits each, then `format - 1` in 5 bits.
/// - `width * height` residuals in raster order. With context sum `s`, the
///   context is `|s|`; the error `value - prediction` is negated when
///   `s < 0`, reduced by the bias `(run + 8) >> 4` (an unsigned shift of the
///   context's run counter), truncated to 16 bits and zigzag mapped
///   (`2e` for `e >= 0`, `-2e - 1` otherwise) to `zz`. With the context's
///   Rice parameter `k`, `q = zz >> k`: when `q <= 15` the code is `q` zero
///   bits, a one bit and the `k` low bits of `zz`; otherwise 16 zero bits
///   and `zz` in 16 bits.
/// - A 12-bit footer: the 63 context accumulators folded as
///   `h = acc ^ rotateLeft(h, 1)` from `h = 0`, multiplied by `0x9e3779b1`,
///   top 12 bits. The stream is then padded to a whole byte.
///
/// Gradient quantization of `d` with steps `(s, l)`: 0 for `-2 < d <= 1`,
/// `-l` for `d <= -2`, `+l` for `d > 1`, overridden by `-s` for `d < -40`
/// and `+s` for `d > 40`; the pairs are `(a - c, 25, 50)`, `(c - b, 5, 10)`
/// and `(b - d, 1, 2)`.
///
/// Context adaptation after each residual `e` (all on 32-bit values, the
/// comparisons signed): `count` (a byte) increments; `run` moves one step
/// toward the sign of `e`; `acc += |e|`; `k` rises when `count << k < acc`
/// and otherwise falls when `k != 0` and `count << k >= 2 * acc`; when
/// `count` reaches 64 it becomes 32 and `acc -= acc >> 1` (arithmetic).
/// Initial context: `acc` 0x20, `run` 0, `k` 5, `count` 1.
///
/// # Bit buffers
///
/// Both directions move bits through a 32-bit reservoir in 16-bit steps,
/// and the code reproduces the platform's arithmetic exactly, including
/// shift amounts taken modulo 32, so damaged streams decode to the same
/// samples and results as on the platform. A reader past the end of its
/// input reads zero bits.

// MARK: - Bit primitives (LSB-first)

/// Shifts with the AArch64 rule for 32-bit register shifts: the amount is
/// taken modulo 32.
@inline(__always)
func tpShiftLeft(_ value: UInt32, _ amount: some BinaryInteger) -> UInt32 {
    value &<< (UInt32(truncatingIfNeeded: amount) & 31)
}

@inline(__always)
func tpShiftRight(_ value: UInt32, _ amount: some BinaryInteger) -> UInt32 {
    value &>> (UInt32(truncatingIfNeeded: amount) & 31)
}

/// Bit writer over a caller-owned destination. Bytes past `byteCapacity`
/// are counted but not stored; a stream is valid only when every byte was
/// stored.
struct TPBitWriter {
    let bytes: UnsafeMutableRawPointer
    let byteCapacity: UInt
    /// Bytes produced, stored or not.
    var position: UInt = 0
    /// Bytes stored.
    var written: UInt = 0
    var reservoir: UInt32 = 0
    var count: Int32 = 0

    init(bytes: UnsafeMutableRawPointer, byteCapacity: UInt) {
        self.bytes = bytes
        self.byteCapacity = byteCapacity
    }

    mutating func emitByte() {
        if position < byteCapacity {
            bytes.storeBytes(of: UInt8(truncatingIfNeeded: reservoir), toByteOffset: Int(bitPattern: written), as: UInt8.self)
            written &+= 1
        }
        position &+= 1
        reservoir &>>= 8
        count &-= 8
    }

    /// Appends `bits` bits of `value` (not masked: callers pass values that
    /// fit, as the platform does). Two bytes drain once 17 bits are pending.
    mutating func write(_ value: UInt32, bits: Int32) {
        reservoir |= tpShiftLeft(value, count)
        count &+= bits
        if count >= 17 {
            emitByte()
            emitByte()
        }
    }

    mutating func finish() {
        while count >= 1 { emitByte() }
    }

    /// True when the stream is non-empty and fit in the destination.
    var isComplete: Bool { position != 0 && position == written }
}

/// Bit reader over a caller-owned source; it refills two bytes at a time
/// while 15 or fewer bits are pending, and reads zero bits past the end.
struct TPBitReader {
    let bytes: UnsafeRawPointer
    let byteCount: UInt
    var position: UInt = 0
    /// Bytes actually loaded.
    var loaded: UInt = 0
    var reservoir: UInt32 = 0
    var count: Int32 = 0

    init(bytes: UnsafeRawPointer, byteCount: UInt) {
        self.bytes = bytes
        self.byteCount = byteCount
    }

    @inline(__always)
    mutating func refill() {
        guard count <= 15 else { return }
        for _ in 0..<2 {
            if position < byteCount {
                let byte = bytes.load(fromByteOffset: Int(bitPattern: loaded), as: UInt8.self)
                reservoir |= tpShiftLeft(UInt32(byte), count)
                count &+= 8
                loaded &+= 1
            }
            position &+= 1
        }
    }

    @inline(__always)
    mutating func consume(_ bits: UInt32) {
        reservoir = tpShiftRight(reservoir, bits)
        count &-= Int32(truncatingIfNeeded: bits)
    }

    mutating func read(_ bits: UInt32) -> UInt32 {
        refill()
        let value = reservoir & ~tpShiftLeft(0xffff_ffff, bits)
        consume(bits)
        return value
    }
}

// MARK: - Adaptation context

/// One of the 63 adaptive Rice contexts, laid out as the platform's 10-byte
/// record: accumulator, run counter, Rice parameter, symbol count.
struct TPContext: Equatable, Sendable {
    var accumulator: UInt32 = 0x20
    var run: UInt32 = 0
    var k: UInt8 = 5
    var count: UInt8 = 1

    /// Bias subtracted from errors before coding: an unsigned shift, so a
    /// run counter below -8 yields a huge bias, as on the platform.
    var bias: Int32 {
        Int32(bitPattern: (run &+ 8) >> 4)
    }

    mutating func adapt(_ error: Int32) {
        count &+= 1
        if error > 0 {
            run &+= 1
        } else if error < 0 {
            run &-= 1
        }
        let total = accumulator &+ error.magnitude
        let scaled = Int32(bitPattern: tpShiftLeft(UInt32(count), k))
        var step: UInt8 = 0
        if k != 0, scaled >= Int32(bitPattern: total &<< 1) {
            step = 0xff
        }
        if scaled < Int32(bitPattern: total) {
            step = 1
        }
        accumulator = total
        k &+= step
        if count == 0x40 {
            count = 0x20
            accumulator = total &- UInt32(bitPattern: Int32(bitPattern: total) >> 1)
        }
    }
}

@inline(__always)
func tpQuantize(_ d: Int32, _ small: Int32, _ large: Int32) -> Int32 {
    var q: Int32 = d > -2 ? 0 : -large
    if d > 1 { q = large }
    if d < -0x28 { q = -small }
    if d > 0x28 { q = small }
    return q
}

/// Signed context sum of the three quantized gradients around a sample.
@inline(__always)
func tpContextSum(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32) -> Int32 {
    tpQuantize(a - c, 0x19, 0x32) + tpQuantize(c - b, 5, 0xa) + tpQuantize(b - d, 1, 2)
}

/// Median edge predictor: clamp(a + b - c, min(a, b), max(a, b)).
@inline(__always)
func tpPredict(_ a: Int32, _ b: Int32, _ c: Int32) -> Int32 {
    let lin = a + b - c
    let hi1 = max(lin, a)
    let lo1 = min(lin, a)
    let hi2 = min(b, hi1)
    return max(lo1, hi2)
}

// MARK: - Header

/// Header fields as the platform's 9-byte info record holds them.
struct TPHeader: Equatable, Sendable {
    var flags: UInt32 = 0
    var width: UInt16 = 0
    var height: UInt16 = 0
    var format: UInt8 = 0

    var isKeyFrame: Bool { flags & 1 != 0 }
}

func tpWriteHeader(_ writer: inout TPBitWriter, width: UInt32, height: UInt32, format: UInt32, flags: UInt32) {
    let v = flags &+ 1
    let leading = UInt32(v.leadingZeroBitCount)
    let lengthBits = 31 &- leading
    writer.write(lengthBits & 0xffff, bits: 5)
    writer.write((v &- tpShiftRight(0x8000_0000, leading)) & 0xffff, bits: Int32(bitPattern: lengthBits))
    if flags & 1 != 0 {
        let geometryLeading = UInt32((width | height).leadingZeroBitCount)
        let geometryBits = Int32(bitPattern: 32 &- geometryLeading)
        writer.write((31 &- geometryLeading) & 0xffff, bits: 4)
        writer.write(width & 0xffff, bits: geometryBits)
        writer.write(height & 0xffff, bits: geometryBits)
        writer.write((format &- 1) & 0xffff, bits: 5)
    }
}

/// Parses a header. The fields are filled in as far as parsing got even
/// when it fails; `isValid` is false when the header ran past the input.
func tpReadHeader(_ reader: inout TPBitReader) -> (header: TPHeader, isValid: Bool) {
    var header = TPHeader()
    let lengthBits = reader.read(5)
    var value: UInt32
    if lengthBits <= 16 {
        value = reader.read(lengthBits) & 0xffff
    } else {
        value = reader.read(16) & 0xffff
        value |= reader.read(lengthBits - 16) << 16
    }
    let top = tpShiftLeft(0xffff_ffff, lengthBits)
    header.flags = value &+ ~top
    if header.isKeyFrame {
        let geometryBits = reader.read(4) + 1
        header.width = UInt16(truncatingIfNeeded: reader.read(geometryBits))
        header.height = UInt16(truncatingIfNeeded: reader.read(geometryBits))
        header.format = UInt8(truncatingIfNeeded: reader.read(5) &+ 1)
    }
    guard reader.count >= 0 else { return (header, false) }
    return (header, reader.loaded != UInt(UInt32(bitPattern: reader.count) >> 3))
}

// MARK: - Codec object

/// Touchpad codec object: a fixed geometry and sample format, the 63
/// adaptive contexts, a frame counter and a work buffer holding the last
/// image coded, which delta frames predict from.
///
/// The object has reference semantics because the platform API is built on
/// an opaque, mutable codec handle whose state carries across calls. It is
/// not thread-safe; use one codec from one task at a time.
public final class TouchpadCodec {
    public let width: Int
    public let height: Int
    public let format: UInt32
    /// Frames encoded since the last model reset (the platform's counter).
    public private(set) var frame: Int = 0

    var contexts: [TPContext]
    /// Last coded image, `width * height` samples; owned by this object.
    let work: UnsafeMutablePointer<Int16>
    let sampleCount: Int

    /// Returns nil for the arguments the platform rejects and when the work
    /// buffer cannot be allocated. Geometries of 2^32 samples or more are
    /// also rejected: the platform wraps the sample count and then writes
    /// past its buffer, which has no safe equivalent.
    init?(width: UInt32, height: UInt32, format: UInt32, reserved: UInt32, options: UnsafeRawPointer?) {
        guard width != 0, height != 0, format == 0x10, reserved == 0, options == nil else { return nil }
        let (samples, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, let count = Int(exactly: samples),
              let memory = calloc(count, MemoryLayout<Int16>.stride) else { return nil }
        self.work = memory.bindMemory(to: Int16.self, capacity: count)
        self.sampleCount = count
        self.width = Int(width)
        self.height = Int(height)
        self.format = format
        self.contexts = Array(repeating: TPContext(), count: 63)
    }

    deinit {
        free(work)
    }

    /// The platform's `codecResetModel`: initial contexts, zeroed work
    /// buffer, frame counter 0.
    func resetModel() {
        work.update(repeating: 0, count: sampleCount)
        for index in contexts.indices { contexts[index] = TPContext() }
        frame = 0
    }

    var footerID: UInt32 {
        var hash: UInt32 = 0
        for context in contexts {
            hash = context.accumulator ^ ((hash &<< 1) | (hash >> 31))
        }
        return (hash &* 0x9e37_79b1) >> 20
    }

    /// Encodes one image; see `touchpadCodecEncodeImage`.
    public func encodeImage(
        _ dst: UnsafeMutablePointer<UInt8>, _ dstCapacity: Int,
        _ src: UnsafePointer<UInt8>, _ stride: Int,
        flags: UInt32 = 0
    ) -> Int {
        touchpadCodecEncodeImage(self, UnsafeMutableRawPointer(dst), dstCapacity, UnsafeRawPointer(src), stride, flags)
    }

    /// Decodes one image; see `touchpadCodecDecodeImage`.
    public func decodeImage(
        _ dst: UnsafeMutablePointer<UInt8>, _ stride: Int,
        _ src: UnsafePointer<UInt8>, _ srcSize: Int
    ) -> Int {
        touchpadCodecDecodeImage(self, UnsafeMutableRawPointer(dst), stride, UnsafeRawPointer(src), srcSize)
    }

    func encode(
        into dst: UnsafeMutableRawPointer, capacity: UInt,
        from src: UnsafeRawPointer, stride: Int, flags: UInt32
    ) -> Int {
        guard UInt(bitPattern: stride) >= UInt(width) * 2 else {
            resetModel()
            return 0
        }
        guard flags <= 1 else { return 0 }
        let isKeyFrame = flags | (frame == 0 ? 1 : 0) != 0
        var writer = TPBitWriter(bytes: dst, byteCapacity: capacity)
        tpWriteHeader(&writer, width: UInt32(width), height: UInt32(height), format: format, flags: isKeyFrame ? 1 : 0)
        if isKeyFrame { resetModel() }

        for y in 0..<height {
            let row = src.advanced(by: stride &* y)
            let current = work + width * y
            let reference = isKeyFrame && y > 0 ? current - width : current
            var a = Int32(reference[0])
            var b = a
            var c = a
            var d = a
            for x in 0..<width {
                if x + 1 < width { d = Int32(reference[x + 1]) }
                let sample = row.loadUnaligned(fromByteOffset: 2 * x, as: Int16.self)
                current[x] = sample
                let value = Int32(sample)
                let sum = tpContextSum(a, b, c, d)
                let index = Int(sum.magnitude)
                var error = value - tpPredict(a, b, c)
                if sum < 0 { error = -error }
                error &-= contexts[index].bias
                let residual = Int32(Int16(truncatingIfNeeded: error))
                let doubled = UInt32(bitPattern: residual &* 2)
                let zigzag = (residual >= 0 ? doubled : ~doubled) & 0xffff
                let k = contexts[index].k
                let quotient = tpShiftRight(zigzag, k)
                if quotient <= 15 {
                    writer.write(tpShiftLeft(1, quotient), bits: Int32(quotient) + 1)
                    writer.write((zigzag &- tpShiftLeft(quotient, k)) & 0xffff, bits: Int32(k))
                } else {
                    writer.write(0, bits: 16)
                    writer.write(zigzag, bits: 16)
                }
                contexts[index].adapt(residual)
                a = value
                c = b
                b = d
            }
        }
        writer.write(footerID, bits: 12)
        writer.finish()
        guard writer.isComplete else {
            resetModel()
            return 0
        }
        frame &+= 1
        return Int(bitPattern: writer.position)
    }

    func decode(
        into dst: UnsafeMutableRawPointer, stride: Int,
        from src: UnsafeRawPointer, size: UInt
    ) -> Int {
        var reader = TPBitReader(bytes: src, byteCount: size)
        let (header, isValid) = tpReadHeader(&reader)
        guard isValid else { return 0 }
        let isKeyFrame = header.isKeyFrame
        if isKeyFrame {
            guard UInt32(width) == UInt32(header.width), UInt32(height) == UInt32(header.height),
                  UInt8(truncatingIfNeeded: format) == header.format else { return 0 }
            resetModel()
        }

        for y in 0..<height {
            let row = dst.advanced(by: stride &* y)
            let current = work + width * y
            let reference = isKeyFrame && y > 0 ? current - width : current
            var a = Int32(reference[0])
            var b = a
            var c = a
            var d = a
            for x in 0..<width {
                if x + 1 < width { d = Int32(reference[x + 1]) }
                let sum = tpContextSum(a, b, c, d)
                let prediction = tpPredict(a, b, c)
                let index = Int(sum.magnitude)
                reader.refill()
                let bias = contexts[index].bias
                let k = contexts[index].k
                let quotient = UInt32((reader.reservoir | 0x1_0000).trailingZeroBitCount)
                let zigzag: UInt32
                if quotient <= 15 {
                    reader.consume(quotient + 1)
                    reader.refill()
                    let remainder = reader.reservoir & (tpShiftLeft(0xffff_ffff, k) ^ 0xffff)
                    reader.consume(UInt32(k))
                    zigzag = remainder &+ tpShiftLeft(quotient, k)
                } else {
                    reader.consume(16)
                    reader.refill()
                    zigzag = reader.reservoir
                    reader.consume(16)
                }
                let residual = Int32(bitPattern: ((zigzag >> 1) & 0x7fff) ^ (0 &- (zigzag & 1)))
                contexts[index].adapt(residual)
                var error = Int32(Int16(truncatingIfNeeded: residual &+ bias))
                if sum < 0 { error = -error }
                let sample = Int16(truncatingIfNeeded: error &+ prediction)
                row.storeBytes(of: sample, toByteOffset: 2 * x, as: Int16.self)
                current[x] = sample
                a = Int32(sample)
                c = b
                b = d
            }
        }
        let footer = reader.read(12) & 0xfff
        guard footer == footerID, reader.count >= 0 else { return 0 }
        return Int(bitPattern: reader.loaded &- UInt(UInt32(bitPattern: reader.count) >> 3))
    }
}

// MARK: - Platform-shaped exports

/// Creates a codec for `width` x `height` 16-bit samples, as the platform's
/// `touchpadCodecCreate`. Returns nil unless width and height are non-zero,
/// `format` is 0x10, `reserved` is 0 and `options` is nil.
public func touchpadCodecCreate(
    _ width: UInt32, _ height: UInt32, _ format: UInt32, _ reserved: UInt32, _ options: UnsafeRawPointer?
) -> TouchpadCodec? {
    TouchpadCodec(width: width, height: height, format: format, reserved: reserved, options: options)
}

/// Source-compatible form of `touchpadCodecCreate` with no reserved
/// argument and no options.
public func touchpadCodecCreate(
    _ width: UInt32, _ height: UInt32, _ format: UInt32
) -> TouchpadCodec? {
    touchpadCodecCreate(width, height, format, 0, nil)
}

/// The platform's `touchpadCodecDestroy`. The codec's storage is released
/// when its last reference goes away, so this exists for call-shape parity
/// and, like the platform, accepts nil.
public func touchpadCodecDestroy(_ codec: TouchpadCodec?) {
    _ = codec
}

/// Encodes one image of `codec.width` x `codec.height` little-endian
/// 16-bit samples whose rows start `stride` bytes apart, as the platform's
/// `touchpadCodecEncodeImage`.
///
/// - `stride` (compared unsigned) below `width * 2` resets the model and
///   frame counter and returns 0.
/// - `flags` above 1 returns 0 and changes nothing.
/// - Flag 1, or a frame counter of 0, makes a key frame, which resets the
///   model first; otherwise the image is coded against the previous one.
/// - The stream is written into `dst` up to `dstCapacity` bytes. When it
///   does not fit, the bytes that fit are still written, the model and
///   frame counter are reset, and the result is 0.
///
/// Returns the stream size in bytes, or 0.
public func touchpadCodecEncodeImage(
    _ codec: TouchpadCodec,
    _ dst: UnsafeMutableRawPointer, _ dstCapacity: Int,
    _ src: UnsafeRawPointer, _ stride: Int,
    _ flags: UInt32
) -> Int {
    codec.encode(into: dst, capacity: UInt(bitPattern: dstCapacity), from: src, stride: stride, flags: flags)
}

/// Decodes one stream into `dst` rows `stride` bytes apart (the stride is
/// not checked), as the platform's `touchpadCodecDecodeImage`.
///
/// A header that runs past `srcSize` returns 0 and changes nothing. A key
/// frame must match the codec's geometry and format (else 0, unchanged) and
/// resets the model. The image is then decoded whatever its integrity: on a
/// footer mismatch or truncated stream the result is 0, but the samples
/// written to `dst` and the adapted model stay, exactly as on the platform.
///
/// Returns the bytes the stream occupies (trailing bytes are allowed), or 0.
public func touchpadCodecDecodeImage(
    _ codec: TouchpadCodec,
    _ dst: UnsafeMutableRawPointer, _ stride: Int,
    _ src: UnsafeRawPointer, _ srcSize: Int
) -> Int {
    codec.decode(into: dst, stride: stride, from: src, size: UInt(bitPattern: srcSize))
}

/// Size of the record `touchpadGetInfoWithCompressedBuffer` fills.
public let touchpadStreamInfoRecordSize = 9

/// Parses a stream header, as the platform's
/// `touchpadGetInfoWithCompressedBuffer(info, infoSize, src, srcSize)`.
///
/// `infoSize` must be exactly 9, else the result is 0 and `info` is left
/// untouched. The 9-byte record is: flags (UInt32), width (UInt16), height
/// (UInt16), format (UInt8), little-endian and unaligned. Width, height and
/// format are 0 when flag bit 0 is clear. The record is written even when
/// the header runs past `srcSize`, in which case the result is 0.
///
/// Returns 9 on success, or 0.
public func touchpadGetInfoWithCompressedBuffer(
    _ info: UnsafeMutableRawPointer, _ infoSize: Int,
    _ src: UnsafeRawPointer, _ srcSize: Int
) -> Int {
    guard infoSize == touchpadStreamInfoRecordSize else { return 0 }
    var reader = TPBitReader(bytes: src, byteCount: UInt(bitPattern: srcSize))
    let (header, isValid) = tpReadHeader(&reader)
    info.storeBytes(of: header.flags.littleEndian, toByteOffset: 0, as: UInt32.self)
    info.storeBytes(of: header.width.littleEndian, toByteOffset: 4, as: UInt16.self)
    info.storeBytes(of: header.height.littleEndian, toByteOffset: 6, as: UInt16.self)
    info.storeBytes(of: header.format, toByteOffset: 8, as: UInt8.self)
    return isValid ? touchpadStreamInfoRecordSize : 0
}

/// Stream info recovered from a compressed buffer's header without decoding.
public struct TouchpadStreamInfo: Equatable, Sendable {
    public var width: UInt32 = 0
    public var height: UInt32 = 0
    public var format: UInt32 = 0
    public var flags: UInt32 = 0
}

/// Convenience form of `touchpadGetInfoWithCompressedBuffer`: the header of
/// a key-frame stream, or nil when the header is incomplete or carries no
/// geometry (a delta frame).
public func touchpadGetInfoWithCompressedBuffer(
    _ src: UnsafePointer<UInt8>, _ srcSize: Int
) -> TouchpadStreamInfo? {
    var reader = TPBitReader(bytes: UnsafeRawPointer(src), byteCount: UInt(bitPattern: srcSize))
    let (header, isValid) = tpReadHeader(&reader)
    guard isValid, header.isKeyFrame else { return nil }
    return TouchpadStreamInfo(
        width: UInt32(header.width), height: UInt32(header.height),
        format: UInt32(header.format), flags: header.flags)
}
