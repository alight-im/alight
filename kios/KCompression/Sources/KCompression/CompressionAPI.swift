import Foundation

/// A value identifying one of the Compression framework algorithms.
@frozen public struct compression_algorithm: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt32

    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public init(_ rawValue: UInt32) { self.rawValue = rawValue }
}

public let COMPRESSION_LZ4 = compression_algorithm(rawValue: 0x100)
public let COMPRESSION_ZLIB = compression_algorithm(rawValue: 0x205)
public let COMPRESSION_LZMA = compression_algorithm(rawValue: 0x306)
public let COMPRESSION_LZFSE = compression_algorithm(rawValue: 0x801)
public let COMPRESSION_LZVN = compression_algorithm(rawValue: 0x900)
public let COMPRESSION_LZ4_RAW = compression_algorithm(rawValue: 0x101)
public let COMPRESSION_LZBITMAP = compression_algorithm(rawValue: 0x702)
public let COMPRESSION_BROTLI = compression_algorithm(rawValue: 0xB02)
public let COMPRESSION_LZMESH = compression_algorithm(rawValue: 0xE05)
public let COMPRESSION_LZRAVEN = compression_algorithm(rawValue: 0xD05)

/// A stream compression operation.
@frozen public struct compression_stream_operation: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt32

    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public init(_ rawValue: UInt32) { self.rawValue = rawValue }
}

public let COMPRESSION_STREAM_ENCODE = compression_stream_operation(rawValue: 0)
public let COMPRESSION_STREAM_DECODE = compression_stream_operation(rawValue: 1)

/// A result returned by a stream compression operation.
@frozen public struct compression_status: RawRepresentable, Hashable, Sendable {
    public var rawValue: Int32

    public init(rawValue: Int32) { self.rawValue = rawValue }
    public init(_ rawValue: Int32) { self.rawValue = rawValue }
}

public let COMPRESSION_STATUS_OK = compression_status(rawValue: 0)
public let COMPRESSION_STATUS_END = compression_status(rawValue: 1)
public let COMPRESSION_STATUS_ERROR = compression_status(rawValue: -1)

@frozen public struct compression_stream_flags: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt32

    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public init(_ rawValue: UInt32) { self.rawValue = rawValue }
}

public let COMPRESSION_STREAM_FINALIZE = compression_stream_flags(rawValue: 1)

/// The source, destination, and state for a Compression stream operation.
@frozen public struct compression_stream {
    public var dst_ptr: UnsafeMutablePointer<UInt8>
    public var dst_size: Int
    public var src_ptr: UnsafePointer<UInt8>
    public var src_size: Int
    public var state: UnsafeMutableRawPointer?

    public init(
        dst_ptr: UnsafeMutablePointer<UInt8>, dst_size: Int,
        src_ptr: UnsafePointer<UInt8>, src_size: Int, state: UnsafeMutableRawPointer?
    ) {
        self.dst_ptr = dst_ptr
        self.dst_size = dst_size
        self.src_ptr = src_ptr
        self.src_size = src_size
        self.state = state
    }
}

/// Returns the scratch space needed to encode with `algorithm`: the platform's size for every value
/// its encoder accepts (each zlib, LZ24 or LZRAVEN level shares its family's size), 0 otherwise.
public func compression_encode_scratch_buffer_size(_ algorithm: compression_algorithm) -> Int {
    switch algorithm.rawValue {
    case 0x100, 0x101, 0xC00: return 32_768
    case 0x200...0x209, 0x500...0x509: return 270_336
    case 0x600, 0x601: return 16_384
    case 0x602, 0x802, 0x901, 0xC10: return 65_536
    case 0x700: return 78_811
    case 0x701, 0x702: return 545_755
    case 0x801, 0x8A1: return 684_288
    case 0x891: return 584_288
    case 0x900: return 524_288
    case 0xA00...0xAFF: return 279_532
    case 0xC20: return 172_392
    case 0xD00...0xDFF: return 10_907_568
    case 0xE00: return 323_468
    case 0xE01: return 1_372_044
    case 0xE05: return 1_388_428
    case 0xE09: return 8_728_460
    default: return 0
    }
}

/// Returns the scratch space needed to decode with `algorithm`: the platform's size for every value
/// its decoder takes a scratch buffer for, 0 otherwise. KCompression's decoders allocate their own
/// working memory and ignore the scratch buffer.
public func compression_decode_scratch_buffer_size(_ algorithm: compression_algorithm) -> Int {
    switch algorithm.rawValue {
    case 0x200...0x209, 0x500...0x509: return 131_072
    case 0x306: return 30_080
    case 0x407: return 526_320
    case 0x700...0x702: return 8_320
    case 0x801, 0x802: return 47_376
    case 0x891: return 22_376
    case 0x8A1: return 7_944
    case 0xC20: return 5_632
    case 0xD00...0xDFF: return 35_424
    case 0xE00, 0xE01, 0xE05, 0xE09: return 65_536
    default: return 0
    }
}

/// The LZMESH level an algorithm value selects: the low byte of 0xE00,
/// 0xE01, 0xE05 or 0xE09 (the only LZMESH values the buffer API accepts).
func lzmeshLevel(_ algorithm: compression_algorithm) -> Int? {
    [0xE00, 0xE01, 0xE05, 0xE09].contains(algorithm.rawValue) ? Int(algorithm.rawValue & 0xff) : nil
}

/// Whether `compression_decode_buffer` decodes an algorithm value as LZFSE: 0x801, 0x802 and 0x891
/// through `lzfse_decode_buffer`, 0x8A1 through the iBoot decoder.
func isLZFSEDecodeValue(_ algorithm: compression_algorithm) -> Bool {
    [0x801, 0x802, 0x891, 0x8A1].contains(algorithm.rawValue)
}

/// Whether an algorithm value selects LZ24 for decoding: every value 0xA00 through 0xAFF does.
func isLZ24(_ algorithm: compression_algorithm) -> Bool {
    algorithm.rawValue & ~0xFF == 0xA00
}

/// Whether an algorithm value selects a zlib-wrapped DEFLATE stream (RFC 1950): 0x500 through 0x509,
/// levels 0 through 9.
func isWrappedZlib(_ algorithm: compression_algorithm) -> Bool {
    (0x500...0x509).contains(algorithm.rawValue)
}

/// The zlib level an algorithm value selects: 0x200 through 0x209 are
/// levels 0 through 9 (COMPRESSION_ZLIB is 0x205).
func zlibLevel(_ algorithm: compression_algorithm) -> Int? {
    (0x200...0x209).contains(algorithm.rawValue) ? Int(algorithm.rawValue & 0xf) : nil
}

/// The LZVN encoder's hash width for an algorithm value: 0x900 hashes 14
/// bits, 0x901 hashes 11; both decode identically.
func lzvnHashBits(_ algorithm: compression_algorithm) -> Int? {
    switch algorithm.rawValue {
    case 0x900: 14
    case 0x901: 11
    default: nil
    }
}

/// The brotli quality of a buffer-API brotli value: 0xB00 through 0xB09 select qualities 0-9
/// (`COMPRESSION_BROTLI` is quality 2).
func brotliQuality(_ algorithm: compression_algorithm) -> Int? {
    let value = algorithm.rawValue
    guard value >= 0xB00, value <= 0xB09 else { return nil }
    return Int(value - 0xB00)
}

/// Whether an algorithm value selects LZRAVEN: every value 0xD00 through
/// 0xDFF does, and the low byte has no effect.
func isLZRaven(_ algorithm: compression_algorithm) -> Bool {
    algorithm.rawValue & ~0xff == 0xD00
}

/// The LZFSE encoder parameters for a buffer-encode value: 0x801, 0x802, 0x891, and 0x8A1, which the
/// platform encodes exactly as 0x801.
func lzfseEncodeParameters(_ algorithm: compression_algorithm) -> LZFSEEncoder.Parameters? {
    LZFSEEncoder.Parameters(algorithm: algorithm.rawValue == 0x8A1 ? 0x801 : algorithm.rawValue)
}

/// zlib 1.2.5's `deflate` with window bits 15, as the platform's `zlib_encode_buffer` runs it for
/// 0x500-0x509: the raw DEFLATE data of the same level between the RFC 1950 header (`78` and a
/// level-dependent flag byte) and the big-endian Adler-32 of the input. The deflate bits do not
/// depend on the destination size, so the call succeeds exactly when all of it fits.
private func encodeWrappedZlib(
    _ input: UnsafeBufferPointer<UInt8>, into destination: UnsafeMutablePointer<UInt8>, capacity: Int, level: Int
) -> Int {
    // Raw deflate fails when its last block exactly fills the output (zlib's `FLUSH_BLOCK` sees no
    // room left); here the trailer is still pending then, so all of it may fill the destination.
    guard capacity > 6, let deflated = ZlibDeflateEncoder.encode(input, level: level, capacity: capacity - 5)
    else { return 0 }
    let levelFlags: UInt16 = level < 2 ? 0 : level < 6 ? 1 : level == 6 ? 2 : 3
    var header: UInt16 = 0x7800 | levelFlags << 6
    header += 31 - header % 31
    destination[0] = UInt8(header >> 8)
    destination[1] = UInt8(header & 0xFF)
    (destination + 2).update(from: deflated, count: deflated.count)
    var a: UInt32 = 1
    var b: UInt32 = 0
    var index = 0
    while index < input.count {
        let end = Swift.min(index + 5552, input.count)
        while index < end {
            a += UInt32(input[index])
            b += a
            index += 1
        }
        a %= 65521
        b %= 65521
    }
    let adler = b << 16 | a
    let end = 2 + deflated.count
    for shift in 0..<4 { destination[end + shift] = UInt8(truncatingIfNeeded: adler >> (24 - 8 * UInt32(shift))) }
    return end + 4
}

/// Compresses a complete source buffer into `dst_buffer`, returning the number of bytes written or zero on failure.
public func compression_encode_buffer(
    _ dst_buffer: UnsafeMutablePointer<UInt8>, _ dst_size: Int,
    _ src_buffer: UnsafePointer<UInt8>, _ src_size: Int,
    _ scratch_buffer: UnsafeMutableRawPointer?, _ algorithm: compression_algorithm
) -> Int {
    guard dst_size >= 0, src_size >= 0, dst_size > 0,
        zlibLevel(algorithm) != nil || isWrappedZlib(algorithm) || lzfseEncodeParameters(algorithm) != nil
            || [0xC00, 0xC10, 0xC20].contains(algorithm.rawValue) || (0x600...0x602).contains(algorithm.rawValue)
            || isLZ24(algorithm)
            || lzvnHashBits(algorithm) != nil || algorithm == COMPRESSION_LZ4 || algorithm == COMPRESSION_LZ4_RAW || algorithm == COMPRESSION_LZMA
            || brotliQuality(algorithm) != nil || LZBitmapEncoder.Parameters(algorithm: algorithm.rawValue) != nil
            || lzmeshLevel(algorithm) != nil || isLZRaven(algorithm)
    else { return 0 }
    if let parameters = LZBitmapEncoder.Parameters(algorithm: algorithm.rawValue) {
        return LZBitmapCodec.encode(dst_buffer, dst_size, src_buffer, src_size, parameters: parameters)
    }
    if let level = lzmeshLevel(algorithm) {
        return LZMeshCodec.encode(dst_buffer, dst_size, src_buffer, src_size, level: level)
    }
    if isLZRaven(algorithm) {
        return LZRavenCodec.encode(dst_buffer, dst_size, src_buffer, src_size)
    }
    let inputBuffer = UnsafeBufferPointer(start: src_buffer, count: src_size)
    let outputBuffer = UnsafeMutableBufferPointer(start: dst_buffer, count: dst_size)
    if let quality = brotliQuality(algorithm) {
        guard let encoded = BrotliStreamEncoder.compress(inputBuffer, quality: quality, capacity: dst_size) else {
            return 0
        }
        dst_buffer.update(from: encoded, count: encoded.count)
        return encoded.count
    }
    if let hashBits = lzvnHashBits(algorithm) {
        return LZVNEncoder.encode(inputBuffer, into: outputBuffer, hashBits: hashBits)
    }
    if let parameters = lzfseEncodeParameters(algorithm) {
        return LZFSEEncoder.encode(inputBuffer, into: outputBuffer, parameters: parameters)
    }
    if isLZ24(algorithm) {
        return LZ24BufferEncoder.encode(
            src_buffer, count: src_size, into: dst_buffer, capacity: dst_size, algorithm: Int(algorithm.rawValue))
    }
    if (0x600...0x602).contains(algorithm.rawValue) {
        return LZBitmapFastBufferEncoder.encode(
            src_buffer, count: src_size, into: dst_buffer, capacity: dst_size, level: Int(algorithm.rawValue & 0xF))
    }
    if algorithm.rawValue == 0xC00 {
        return LZNT1BufferEncoder.encode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if algorithm.rawValue == 0xC10 {
        return PlainLZ77BufferEncoder.encode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if algorithm.rawValue == 0xC20 {
        return LZ77HuffmanBufferEncoder.encode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if isWrappedZlib(algorithm) {
        return encodeWrappedZlib(inputBuffer, into: dst_buffer, capacity: dst_size, level: Int(algorithm.rawValue & 0xF))
    }
    if let level = zlibLevel(algorithm) {
        guard let encoded = ZlibDeflateEncoder.encode(inputBuffer, level: level, capacity: dst_size) else { return 0 }
        dst_buffer.update(from: encoded, count: encoded.count)
        return encoded.count
    }
    if algorithm == COMPRESSION_LZ4_RAW {
        return KCompressionLZ4.encodeBlock(inputBuffer, into: outputBuffer)
    }
    if algorithm == COMPRESSION_LZ4 {
        return KCompressionLZ4.encodeFrame(inputBuffer, into: outputBuffer)
    }
    let input = Array(inputBuffer)
    let encoded: [UInt8]
    do {
        encoded = try KCompressionCodec.encode(input, algorithm: algorithm)
    } catch {
        // The buffer API's only failure report is a result of 0, whatever `error` is: an algorithm
        // without an encoder or an input the encoder refuses.
        return 0
    }
    guard encoded.count <= dst_size else { return 0 }
    encoded.withUnsafeBufferPointer { buffer in
        if let base = buffer.baseAddress, !buffer.isEmpty { dst_buffer.update(from: base, count: buffer.count) }
    }
    return encoded.count
}

/// Decompresses a complete source buffer into `dst_buffer`, returning the number of bytes written or zero on failure.
public func compression_decode_buffer(
    _ dst_buffer: UnsafeMutablePointer<UInt8>, _ dst_size: Int,
    _ src_buffer: UnsafePointer<UInt8>, _ src_size: Int,
    _ scratch_buffer: UnsafeMutableRawPointer?, _ algorithm: compression_algorithm
) -> Int {
    guard dst_size >= 0, src_size >= 0, dst_size > 0,
        zlibLevel(algorithm) != nil || isWrappedZlib(algorithm) || isLZFSEDecodeValue(algorithm)
            || isLZ24(algorithm) || [0xC00, 0xC10, 0xC20].contains(algorithm.rawValue)
            || (0x600...0x602).contains(algorithm.rawValue) || algorithm.rawValue == 0x407
            || lzvnHashBits(algorithm) != nil || algorithm == COMPRESSION_LZ4 || algorithm == COMPRESSION_LZ4_RAW || algorithm == COMPRESSION_LZMA
            || brotliQuality(algorithm) != nil || LZBitmapEncoder.Parameters(algorithm: algorithm.rawValue) != nil
            || lzmeshLevel(algorithm) != nil || isLZRaven(algorithm)
    else { return 0 }
    if algorithm.rawValue == 0x407 {
        return LZXBufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if (0x600...0x602).contains(algorithm.rawValue) {
        return LZBitmapFastBufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if isLZ24(algorithm) {
        return LZ24BufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if algorithm.rawValue == 0xC00 {
        return LZNT1BufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if algorithm.rawValue == 0xC10 {
        return PlainLZ77BufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if algorithm.rawValue == 0xC20 {
        return LZ77HuffmanBufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if zlibLevel(algorithm) != nil || isWrappedZlib(algorithm) {
        return ZlibStreamDecoder.decodeBuffer(
            src_buffer, count: src_size, into: dst_buffer, capacity: dst_size, wrapped: isWrappedZlib(algorithm)
        ).size
    }
    if brotliQuality(algorithm) != nil {
        return BrotliStreamDecoder.decompress(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if algorithm.rawValue == 0x8A1 {
        return LZFSEIBootBufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if isLZFSEDecodeValue(algorithm) {
        return LZFSEStreamDecoder.decodeBuffer(
            src_buffer, count: src_size, into: dst_buffer, capacity: dst_size, algorithm: algorithm.rawValue)
    }
    if LZBitmapEncoder.Parameters(algorithm: algorithm.rawValue) != nil {
        return LZBitmapBufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if lzmeshLevel(algorithm) != nil {
        return LZMeshCodec.decode(dst_buffer, dst_size, src_buffer, src_size)
    }
    if isLZRaven(algorithm) {
        return LZRavenCodec.decode(dst_buffer, dst_size, src_buffer, src_size)
    }
    if algorithm == COMPRESSION_LZMA {
        // The platform's own .xz decoder first; where it gives up (returns 0), liblzma's
        // `lzma_stream_buffer_decode` with no memory limit: one .xz stream decoded straight into the
        // destination, all or nothing (bytes after the stream are ignored).
        let size = XZBufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
        if size != 0 { return size }
        var inPosition = 0
        var outPosition = 0
        let status = XZStreamDecoder().decode(src_buffer, &inPosition, src_size, dst_buffer, &outPosition, dst_size)
        return status == .streamEnd ? outPosition : 0
    }
    if lzvnHashBits(algorithm) != nil {
        return LZVNBufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
    }
    if algorithm == COMPRESSION_LZ4_RAW {
        do {
            return try KCompressionLZ4.decodeBlock(
                UnsafeBufferPointer(start: src_buffer, count: src_size),
                into: UnsafeMutableBufferPointer(start: dst_buffer, count: dst_size))
        } catch {
            return 0
        }
    }
    return LZ4FrameBufferDecoder.decode(src_buffer, count: src_size, into: dst_buffer, capacity: dst_size)
}

private final class CompressionStreamState {
    var operation: compression_stream_operation
    var algorithm: compression_algorithm
    /// Whether a brotli encode stream has seen `COMPRESSION_STREAM_FINALIZE`.
    var finalized = false
    /// The incremental encoder of a brotli encode stream.
    var brotliEncoder: BrotliStreamEncoder?
    /// The incremental decoder of a brotli decode stream.
    var brotliDecoder: BrotliStreamDecoder?
    /// The incremental decoder of an LZ4 decode stream.
    var lz4Decoder: LZ4StreamDecoder?
    /// The incremental decoder of an LZVN decode stream.
    var lzvnDecoder: LZVNStreamDecoder?
    /// The incremental decoder of an LZFSE decode stream.
    var lzfseDecoder: LZFSEStreamDecoder?
    /// The incremental decoder of a ZLIB (raw DEFLATE) decode stream.
    var zlibDecoder: ZlibStreamDecoder?
    /// The incremental decoder of an LZMA (.xz, .lzma or lzip) decode stream.
    var lzmaDecoder: LZMAStreamDecoder?
    /// The incremental zlib 1.2.5 `deflate` of a ZLIB encode stream.
    var zlibEncoder: ZlibDeflateStreamEncoder?
    /// The incremental encoder of an LZ4 encode stream.
    var lz4Encoder: LZ4StreamEncoder?
    /// The incremental encoder of an LZVN encode stream.
    var lzvnEncoder: LZVNStreamEncoder?
    /// The incremental encoder of an LZFSE encode stream.
    var lzfseEncoder: LZFSEStreamEncoder?
    /// The incremental liblzma 5.4.3 encoder of an LZMA encode stream.
    var lzmaEncoder: LZMAStreamEncoder?

    init(operation: compression_stream_operation, algorithm: compression_algorithm) {
        self.operation = operation
        self.algorithm = algorithm
    }

    func reset(operation: compression_stream_operation, algorithm: compression_algorithm) {
        self.operation = operation
        self.algorithm = algorithm
        finalized = false
        brotliEncoder = nil
        brotliDecoder = nil
        lz4Decoder = nil
        lzvnDecoder = nil
        lzfseDecoder = nil
        zlibDecoder = nil
        lzmaDecoder = nil
        zlibEncoder = nil
        lz4Encoder = nil
        lzvnEncoder = nil
        lzfseEncoder = nil
        lzmaEncoder = nil
    }
}

private final class StreamStateRegistry: @unchecked Sendable {
    static let shared = StreamStateRegistry()

    private let lock = NSLock()
    private var entries: [UInt: (object: Unmanaged<CompressionStreamState>, ownsMemory: Bool)] = [:]

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func insert(_ object: CompressionStreamState, at address: UInt, ownsMemory: Bool) {
        locked { entries[address] = (Unmanaged.passRetained(object), ownsMemory) }
    }

    func lookup(_ address: UInt) -> CompressionStreamState? {
        locked { entries[address]?.object.takeUnretainedValue() }
    }

    @discardableResult
    func remove(_ address: UInt) -> (object: Unmanaged<CompressionStreamState>, ownsMemory: Bool)? {
        locked { entries.removeValue(forKey: address) }
    }
}

private let streamStateMagic: UInt32 = 0xABCD_0005

private func supportedStreamAlgorithm(_ algorithm: compression_algorithm) -> Bool {
    algorithm == COMPRESSION_ZLIB || LZFSEEncoder.Parameters(algorithm: algorithm.rawValue) != nil
        || lzvnHashBits(algorithm) != nil
        || algorithm == COMPRESSION_LZ4 || algorithm == COMPRESSION_LZMA || algorithm == COMPRESSION_BROTLI
}

/// The required backing store each algorithm family needs for stream operation, recorded at byte offset 12 of the
/// stream state as the larger of the caller-provided state buffer size and this requirement.
private func streamStateRequiredSize(operation: compression_stream_operation, algorithm: compression_algorithm) -> UInt32 {
    switch (operation.rawValue, algorithm.rawValue) {
    case (_, 0x100): return 295_228
    case (1, 0x205): return 459_080
    case (0, 0x801): return 2_257_368
    case (0, 0x802): return 1_637_848
    case (0, 0x891): return 2_157_368
    case (1, 0x801), (1, 0x802), (1, 0x891): return 1_620_288
    default: return 0
    }
}

/// The variant word LZVN-family algorithms record at byte offset 12 of their stream state instead of a size.
private func lzvnStateVariantWord(operation: compression_stream_operation, algorithm: compression_algorithm) -> UInt32 {
    switch (operation.rawValue, algorithm.rawValue) {
    case (0, 0x900): return 0x100100
    case (0, 0x901): return 0x90100
    default: return 0x80100
    }
}

private func writeStreamStateHeader(
    _ state: UnsafeMutableRawPointer, operation: compression_stream_operation, algorithm: compression_algorithm
) {
    state.storeBytes(of: operation.rawValue, as: UInt32.self)
    state.advanced(by: 4).storeBytes(of: algorithm.rawValue, as: UInt32.self)
    state.advanced(by: 8).storeBytes(of: streamStateMagic, as: UInt32.self)
    let sizeField: UInt32
    switch algorithm.rawValue {
    case 0x900, 0x901:
        sizeField = lzvnStateVariantWord(operation: operation, algorithm: algorithm)
    default:
        sizeField = streamStateRequiredSize(operation: operation, algorithm: algorithm)
    }
    state.advanced(by: 12).storeBytes(of: sizeField, as: UInt32.self)
}

private func writeStreamStateHeaderPreservingSize(
    _ state: UnsafeMutableRawPointer, operation: compression_stream_operation, algorithm: compression_algorithm
) {
    let passed = state.advanced(by: 12).load(as: UInt32.self)
    writeStreamStateHeader(state, operation: operation, algorithm: algorithm)
    switch algorithm.rawValue {
    case 0x900, 0x901:
        break
    default:
        let required = streamStateRequiredSize(operation: operation, algorithm: algorithm)
        state.advanced(by: 12).storeBytes(of: max(passed, required), as: UInt32.self)
    }
}

/// Initializes a compression stream for encoding or decoding.
public func compression_stream_init(
    _ stream: UnsafeMutablePointer<compression_stream>, _ operation: compression_stream_operation,
    _ algorithm: compression_algorithm
) -> compression_status {
    guard supportedStreamAlgorithm(algorithm),
        operation == COMPRESSION_STREAM_ENCODE || operation == COMPRESSION_STREAM_DECODE,
        stream.pointee.state == nil
    else { return COMPRESSION_STATUS_ERROR }
    guard let memory = UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 8) as UnsafeMutableRawPointer? else {
        return COMPRESSION_STATUS_ERROR
    }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 32)
    writeStreamStateHeader(memory, operation: operation, algorithm: algorithm)
    let object = CompressionStreamState(operation: operation, algorithm: algorithm)
    StreamStateRegistry.shared.insert(object, at: UInt(bitPattern: memory), ownsMemory: true)
    stream.pointee.state = memory
    return COMPRESSION_STATUS_OK
}

/// Initializes a compression stream inside caller-provided state memory.
public func compression_stream_init_with_state_buffer(
    _ stream: UnsafeMutablePointer<compression_stream>, _ operation: compression_stream_operation,
    _ algorithm: compression_algorithm, _ stateBuffer: UnsafeMutableRawPointer, _ stateSize: Int
) -> compression_status {
    guard stateSize >= 16 else { return COMPRESSION_STATUS_ERROR }
    stream.pointee.dst_ptr = UnsafeMutablePointer<UInt8>(bitPattern: 1)!
    stream.pointee.dst_size = 0
    stream.pointee.src_ptr = UnsafePointer<UInt8>(bitPattern: 1)!
    stream.pointee.src_size = 0
    stream.pointee.state = stateBuffer
    stateBuffer.initializeMemory(as: UInt8.self, repeating: 0, count: 8)
    stateBuffer.advanced(by: 8).storeBytes(of: streamStateMagic, as: UInt32.self)
    stateBuffer.advanced(by: 12).storeBytes(of: UInt32(truncatingIfNeeded: stateSize), as: UInt32.self)
    return compression_stream_reinit(stream, operation, algorithm)
}

/// Reinitializes a compression stream so its state memory can be reused for a new operation.
public func compression_stream_reinit(
    _ stream: UnsafeMutablePointer<compression_stream>, _ operation: compression_stream_operation,
    _ algorithm: compression_algorithm
) -> compression_status {
    let supported: Bool
    switch algorithm.rawValue {
    case 0x100, 0x205, 0x801, 0x802, 0x891, 0x900, 0x901:
        supported = true
    default:
        supported = false
    }
    guard supported,
        operation == COMPRESSION_STREAM_ENCODE || operation == COMPRESSION_STREAM_DECODE,
        let state = stream.pointee.state
    else { return COMPRESSION_STATUS_ERROR }
    guard supportedStreamAlgorithm(algorithm) else { return COMPRESSION_STATUS_ERROR }
    writeStreamStateHeaderPreservingSize(state, operation: operation, algorithm: algorithm)
    let address = UInt(bitPattern: state)
    if let object = StreamStateRegistry.shared.lookup(address) {
        object.reset(operation: operation, algorithm: algorithm)
    } else {
        StreamStateRegistry.shared.insert(
            CompressionStreamState(operation: operation, algorithm: algorithm), at: address, ownsMemory: false
        )
    }
    return COMPRESSION_STATUS_OK
}

/// Returns the size of the state memory backing an initialized stream, or zero when the algorithm does not record one.
public func compression_stream_get_state_size(_ stream: UnsafeMutablePointer<compression_stream>) -> Int {
    guard let state = stream.pointee.state else { return 0 }
    let algorithm = state.advanced(by: 4).load(as: UInt32.self)
    switch algorithm {
    case 0x100, 0x205, 0x801, 0x802, 0x891:
        return Int(state.advanced(by: 12).load(as: UInt32.self))
    default:
        return 0
    }
}

/// Returns the state memory size required to encode with `algorithm`, or zero when unsupported.
public func compression_stream_get_encode_state_size(_ algorithm: compression_algorithm) -> Int {
    switch algorithm.rawValue {
    case 0x100: return 295_228
    case 0x801: return 2_257_368
    case 0x802: return 1_637_848
    case 0x891: return 2_157_368
    case 0x900: return 1_048_832
    case 0x901: return 590_080
    default: return 0
    }
}

/// Returns the state memory size required to decode with `algorithm`, or zero when unsupported.
public func compression_stream_get_decode_state_size(_ algorithm: compression_algorithm) -> Int {
    switch algorithm.rawValue {
    case 0x100: return 295_228
    case 0x205: return 459_080
    case 0x801, 0x802, 0x891: return 1_620_288
    case 0x900, 0x901: return 524_544
    default: return 0
    }
}

/// Reports whether the memory at `state` carries a valid stream state header.
public func compression_stream_is_state_valid(_ state: UnsafeRawPointer?) -> Int32 {
    guard let state else { return 0 }
    let operation = state.load(as: UInt32.self)
    guard operation <= 1 else { return 0 }
    let magic = state.advanced(by: 8).load(as: UInt32.self)
    return magic == streamStateMagic ? 1 : 0
}

/// Identifies the compression algorithm of a compressed stream from its leading bytes.
public func compression_stream_identify_algorithm(_ data: UnsafePointer<UInt8>) -> compression_algorithm {
    let first = UnsafeRawPointer(data).load(as: UInt32.self)
    // LZFSE block magics: bvx$, bvx-, bvx1, bvx2, bvxn.
    if first <= 0x3178_7661 {
        if first == 0x2478_7662 || first == 0x2D78_7662 {
            return COMPRESSION_LZFSE
        }
    } else if first == 0x3178_7662 || first == 0x3278_7662 || first == 0x6E78_7662 {
        return COMPRESSION_LZFSE
    }
    // xz container magic used by the LZMA stream format.
    if first == 0x587A_37FD {
        return COMPRESSION_LZMA
    }
    // LZ4 frame block magics: bv4$, bv4-, bv41.
    if first == 0x2434_7662 || first == 0x2D34_7662 || first == 0x3134_7662 {
        return COMPRESSION_LZ4
    }
    // LZVN opcode prefix 0e 16 16 0e.
    if data[0] == 0x0E, data[1] == 0x16, data[2] == 0x16, data[3] == 0x0E {
        return COMPRESSION_LZVN
    }
    // LZBITMAP header, top nibble of the fourth byte ignored.
    if first & 0xF0FF_FFFF == 0x004D_425A {
        return COMPRESSION_LZBITMAP
    }
    return compression_algorithm(rawValue: 0xFFFF_FFFF)
}

/// Processes the current source and destination buffers of a compression stream.
///
/// Like the platform, a call that returns `COMPRESSION_STATUS_OK` without moving either the source
/// or the destination pointer reports `COMPRESSION_STATUS_ERROR` instead when it carries
/// `COMPRESSION_STREAM_FINALIZE`: the stream can make no further progress.
public func compression_stream_process(_ stream: UnsafeMutablePointer<compression_stream>, _ flags: Int32) -> compression_status {
    let sourceBefore = stream.pointee.src_ptr
    let destinationBefore = stream.pointee.dst_ptr
    let status = processStreamCall(stream, flags)
    if status == COMPRESSION_STATUS_OK, stream.pointee.src_ptr == sourceBefore,
        stream.pointee.dst_ptr == destinationBefore,
        UInt32(bitPattern: flags) & COMPRESSION_STREAM_FINALIZE.rawValue != 0
    {
        return COMPRESSION_STATUS_ERROR
    }
    return status
}

private func processStreamCall(_ stream: UnsafeMutablePointer<compression_stream>, _ flags: Int32) -> compression_status {
    guard let opaque = stream.pointee.state,
        let state = StreamStateRegistry.shared.lookup(UInt(bitPattern: opaque))
    else { return COMPRESSION_STATUS_ERROR }
    guard supportedStreamAlgorithm(state.algorithm),
        stream.pointee.src_size >= 0, stream.pointee.dst_size >= 0
    else {
        return COMPRESSION_STATUS_ERROR
    }

    let finalize = UInt32(bitPattern: flags) & COMPRESSION_STREAM_FINALIZE.rawValue != 0
    if state.algorithm == COMPRESSION_ZLIB, state.operation == COMPRESSION_STREAM_ENCODE {
        if state.zlibEncoder == nil { state.zlibEncoder = ZlibDeflateStreamEncoder() }
        // The encoder is a value held by the stream's state; the call mutates it in place.
        guard
            let result = state.zlibEncoder?.process(
                availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
                availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr, finalize: finalize)
        else { return COMPRESSION_STATUS_ERROR }
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if state.algorithm == COMPRESSION_LZ4, state.operation == COMPRESSION_STREAM_ENCODE {
        let encoder: LZ4StreamEncoder
        if let existing = state.lz4Encoder {
            encoder = existing
        } else {
            encoder = LZ4StreamEncoder()
            state.lz4Encoder = encoder
        }
        let result = encoder.process(
            availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
            availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr, finalize: finalize)
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if lzvnHashBits(state.algorithm) != nil, state.operation == COMPRESSION_STREAM_ENCODE {
        let encoder: LZVNStreamEncoder
        if let existing = state.lzvnEncoder {
            encoder = existing
        } else {
            encoder = LZVNStreamEncoder(algorithm: Int(state.algorithm.rawValue))
            state.lzvnEncoder = encoder
        }
        let result = encoder.process(
            availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
            availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr, finalize: finalize)
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if state.algorithm == COMPRESSION_LZMA, state.operation == COMPRESSION_STREAM_ENCODE {
        let encoder: LZMAStreamEncoder
        if let existing = state.lzmaEncoder {
            encoder = existing
        } else {
            encoder = LZMAStreamEncoder()
            state.lzmaEncoder = encoder
        }
        let result = encoder.process(
            availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
            availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr, finalize: finalize)
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if state.operation == COMPRESSION_STREAM_ENCODE,
        let encoder = state.lzfseEncoder ?? LZFSEStreamEncoder(algorithm: state.algorithm.rawValue)
    {
        state.lzfseEncoder = encoder
        let result = encoder.process(
            availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
            availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr, finalize: finalize)
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if state.algorithm == COMPRESSION_ZLIB, state.operation == COMPRESSION_STREAM_DECODE {
        let decoder: ZlibStreamDecoder
        if let existing = state.zlibDecoder {
            decoder = existing
        } else {
            decoder = ZlibStreamDecoder()
            state.zlibDecoder = decoder
        }
        let result = decoder.process(
            availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
            availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr)
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if state.algorithm == COMPRESSION_LZ4, state.operation == COMPRESSION_STREAM_DECODE {
        let decoder: LZ4StreamDecoder
        if let existing = state.lz4Decoder {
            decoder = existing
        } else {
            decoder = LZ4StreamDecoder()
            state.lz4Decoder = decoder
        }
        let result = decoder.process(
            availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
            availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr)
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if lzvnHashBits(state.algorithm) != nil, state.operation == COMPRESSION_STREAM_DECODE {
        let decoder: LZVNStreamDecoder
        if let existing = state.lzvnDecoder {
            decoder = existing
        } else {
            decoder = LZVNStreamDecoder()
            state.lzvnDecoder = decoder
        }
        let result = decoder.process(
            availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
            availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr,
            finalize: UInt32(bitPattern: flags) & COMPRESSION_STREAM_FINALIZE.rawValue != 0)
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if LZFSEEncoder.Parameters(algorithm: state.algorithm.rawValue) != nil,
        state.operation == COMPRESSION_STREAM_DECODE
    {
        let decoder: LZFSEStreamDecoder
        if let existing = state.lzfseDecoder {
            decoder = existing
        } else {
            decoder = LZFSEStreamDecoder(algorithm: state.algorithm.rawValue)
            state.lzfseDecoder = decoder
        }
        let result = decoder.process(
            availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
            availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr,
            finalize: UInt32(bitPattern: flags) & COMPRESSION_STREAM_FINALIZE.rawValue != 0)
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if state.algorithm == COMPRESSION_LZMA, state.operation == COMPRESSION_STREAM_DECODE {
        let decoder: LZMAStreamDecoder
        if let existing = state.lzmaDecoder {
            decoder = existing
        } else {
            decoder = LZMAStreamDecoder()
            state.lzmaDecoder = decoder
        }
        let result = decoder.process(
            availableIn: &stream.pointee.src_size, nextIn: &stream.pointee.src_ptr,
            availableOut: &stream.pointee.dst_size, nextOut: &stream.pointee.dst_ptr)
        switch result {
        case .ok: return COMPRESSION_STATUS_OK
        case .end: return COMPRESSION_STATUS_END
        case .error: return COMPRESSION_STATUS_ERROR
        }
    }
    if state.algorithm == COMPRESSION_BROTLI {
        return state.operation == COMPRESSION_STREAM_ENCODE
            ? processBrotliEncodeStream(stream, state: state, flags: flags)
            : processBrotliDecodeStream(stream, state: state)
    }

    // Every stream algorithm (`supportedStreamAlgorithm`) is handled above, in both directions.
    return COMPRESSION_STATUS_ERROR
}

/// Encodes through the incremental brotli encoder the way libcompression's `brotli_stream_process`
/// drives brotli 1.0.9: quality 2, window 22, `BROTLI_OPERATION_FINISH` from the first call that
/// carries `COMPRESSION_STREAM_FINALIZE` on.
private func processBrotliEncodeStream(
    _ stream: UnsafeMutablePointer<compression_stream>, state: CompressionStreamState, flags: Int32
) -> compression_status {
    let encoder: BrotliStreamEncoder
    if let existing = state.brotliEncoder {
        encoder = existing
    } else {
        encoder = BrotliStreamEncoder(quality: 2, lgwin: 22)
        state.brotliEncoder = encoder
    }
    if UInt32(bitPattern: flags) & COMPRESSION_STREAM_FINALIZE.rawValue != 0 { state.finalized = true }
    var availableIn = stream.pointee.src_size
    var nextIn = stream.pointee.src_ptr
    var availableOut = stream.pointee.dst_size
    var nextOut = stream.pointee.dst_ptr
    let succeeded = encoder.compressStream(
        state.finalized ? .finish : .process, availableIn: &availableIn, nextIn: &nextIn,
        availableOut: &availableOut, nextOut: &nextOut)
    stream.pointee.src_size = availableIn
    stream.pointee.src_ptr = nextIn
    stream.pointee.dst_size = availableOut
    stream.pointee.dst_ptr = nextOut
    guard succeeded else { return COMPRESSION_STATUS_ERROR }
    return state.finalized && encoder.isFinished ? COMPRESSION_STATUS_END : COMPRESSION_STATUS_OK
}

/// Decodes through the incremental brotli 1.0.9 decoder the way `brotli_stream_process` does:
/// success is `COMPRESSION_STATUS_END`, needing more input or output is `COMPRESSION_STATUS_OK`,
/// and `COMPRESSION_STREAM_FINALIZE` is ignored.
private func processBrotliDecodeStream(
    _ stream: UnsafeMutablePointer<compression_stream>, state: CompressionStreamState
) -> compression_status {
    if state.brotliDecoder == nil {
        state.brotliDecoder = BrotliStreamDecoder()
    }
    var availableIn = stream.pointee.src_size
    var nextIn = stream.pointee.src_ptr
    var availableOut = stream.pointee.dst_size
    var nextOut = stream.pointee.dst_ptr
    guard
        let result = state.brotliDecoder?.decompressStream(
            availableIn: &availableIn, nextIn: &nextIn, availableOut: &availableOut, nextOut: &nextOut)
    else { return COMPRESSION_STATUS_ERROR }
    stream.pointee.src_size = availableIn
    stream.pointee.src_ptr = nextIn
    stream.pointee.dst_size = availableOut
    stream.pointee.dst_ptr = nextOut
    switch result {
    case .success: return COMPRESSION_STATUS_END
    case .needsMoreInput, .needsMoreOutput: return COMPRESSION_STATUS_OK
    case .error: return COMPRESSION_STATUS_ERROR
    }
}

/// Whether a decode stream read memory the platform leaves uninitialized, so its platform
/// counterpart's behavior is not determined by the input (damaged ZLIB dynamic headers).
func compressionStreamReadUndefinedPlatformMemory(_ stream: UnsafeMutablePointer<compression_stream>) -> Bool {
    guard let opaque = stream.pointee.state,
        let state = StreamStateRegistry.shared.lookup(UInt(bitPattern: opaque))
    else { return false }
    return state.zlibDecoder?.readUndefinedTableEntry ?? false
}

/// Releases a compression stream's state.
public func compression_stream_destroy(_ stream: UnsafeMutablePointer<compression_stream>) -> compression_status {
    guard let opaque = stream.pointee.state else { return COMPRESSION_STATUS_ERROR }
    let address = UInt(bitPattern: opaque)
    guard let entry = StreamStateRegistry.shared.remove(address) else { return COMPRESSION_STATUS_ERROR }
    entry.object.release()
    if entry.ownsMemory {
        opaque.deallocate()
    }
    stream.pointee.state = nil
    return COMPRESSION_STATUS_OK
}

/// Errors returned by the Swift zlib and DEFLATE helpers.
public enum CompressionCodecError: Error, Equatable, Sendable {
    case truncated
    case invalid
    case unsupportedAlgorithm
}

/// Swift entry points shared by image and rendition decoders.
public enum KCompressionCodec {
    /// Encodes a complete source buffer with a codec that has a Swift implementation.
    public static func encode(_ data: [UInt8], algorithm: compression_algorithm) throws -> [UInt8] {
        switch algorithm {
        case COMPRESSION_ZLIB:
            return data.withUnsafeBufferPointer { ZlibDeflateEncoder.encode($0, level: 5, capacity: Int.max) } ?? []
        case COMPRESSION_LZVN:
            guard !data.isEmpty else { throw CompressionCodecError.invalid }
            return KCompressionLZVN.encodeLiterals(data)
        case COMPRESSION_LZFSE:
            return try encodeLZFSEStored(data)
        case COMPRESSION_LZ4:
            return try KCompressionLZ4.encodeFrame(data)
        case COMPRESSION_LZ4_RAW:
            return KCompressionLZ4.encodeBlock(data)
        case COMPRESSION_LZMA:
            return data.withUnsafeBufferPointer { XZCodec.encode($0) }
        case COMPRESSION_BROTLI:
            return data.withUnsafeBufferPointer {
                BrotliStreamEncoder.compress($0, quality: 2, capacity: Int.max) ?? []
            }
        default:
            throw CompressionCodecError.unsupportedAlgorithm
        }
    }

    /// Inflates a zlib-wrapped DEFLATE stream.
    public static func inflateZlib(
        _ data: [UInt8], tolerateTruncation: Bool = false, outputCapacity: Int? = nil
    ) throws -> [UInt8] {
        // The stream's header rules are the careful decoder's; a whole stream then takes the fast path.
        if data.count >= 2, data[0] & 0x0F == 8, data[1] & 0x20 == 0, (Int(data[0]) << 8 | Int(data[1])) % 31 == 0,
            let decoded = inflateCompleteStream(data[2...], outputCapacity: outputCapacity)
        {
            return decoded
        }
        do {
            return try Inflater.inflateZlib(
                data, tolerateTruncation: tolerateTruncation, outputCapacity: outputCapacity,
                maxOutputCount: outputCapacity)
        } catch InflateError.truncated {
            throw CompressionCodecError.truncated
        } catch {
            throw CompressionCodecError.invalid
        }
    }

    /// Inflates a raw DEFLATE stream.
    public static func inflateRaw(
        _ data: [UInt8], tolerateTruncation: Bool = false, outputCapacity: Int? = nil
    ) throws -> [UInt8] {
        if let decoded = inflateCompleteStream(data[...], outputCapacity: outputCapacity) { return decoded }
        do {
            return try Inflater.inflateRaw(
                data, tolerateTruncation: tolerateTruncation, outputCapacity: outputCapacity,
                maxOutputCount: outputCapacity)
        } catch InflateError.truncated {
            throw CompressionCodecError.truncated
        } catch {
            throw CompressionCodecError.invalid
        }
    }

    /// The output of a whole, well-formed raw DEFLATE stream that decodes to between 1 and
    /// `outputCapacity` bytes, through the buffer API's decoder. Nil for every other stream and
    /// when no capacity is given; the careful decoder then decides the result or the error.
    private static func inflateCompleteStream(_ stream: ArraySlice<UInt8>, outputCapacity: Int?) -> [UInt8]? {
        guard let outputCapacity, outputCapacity > 0, outputCapacity < 1 << 30, !stream.isEmpty else { return nil }
        // One byte of room past the capacity tells a stream that ends at the capacity from one
        // that goes on.
        let room = outputCapacity + 1
        var complete = false
        let output = stream.withUnsafeBufferPointer { source in
            [UInt8](unsafeUninitializedCapacity: room) { destination, written in
                written = 0
                guard let sourceBase = source.baseAddress, let destinationBase = destination.baseAddress,
                    let size = ZlibStreamDecoder.decodeCompleteStream(
                        sourceBase, count: source.count, into: destinationBase, capacity: room),
                    size <= outputCapacity
                else { return }
                written = size
                complete = true
            }
        }
        return complete ? output : nil
    }

    /// Decodes one LZMA stream (.xz, .lzma or lzip, as the stream API accepts) and returns at most
    /// its first `decodedCount` bytes.
    ///
    /// A stream that ends before `decodedCount` bytes returns what it holds. Input that runs out
    /// before the stream ends and before `decodedCount` bytes are decoded is `truncated`; damaged
    /// input is `invalid`.
    private static func decodeLZMA(_ source: ArraySlice<UInt8>, decodedCount: Int) throws -> [UInt8] {
        let decoder = LZMAStreamDecoder()
        var result = LZMAStreamDecoder.Result.ok
        let output = try [UInt8](unsafeUninitializedCapacity: decodedCount) { destination, written in
            written = 0
            // The decoder needs a valid output pointer even when no byte is wanted.
            var spare: UInt8 = 0
            try withUnsafeMutablePointer(to: &spare) { spare in
                try source.withUnsafeBufferPointer { input in
                    guard var nextIn = input.baseAddress else { return }
                    var availableIn = input.count
                    var nextOut = destination.baseAddress ?? spare
                    var availableOut = decodedCount
                    while result == .ok, availableOut > 0 {
                        let before = (availableIn, availableOut)
                        result = decoder.process(
                            availableIn: &availableIn, nextIn: &nextIn,
                            availableOut: &availableOut, nextOut: &nextOut)
                        if result == .ok, before == (availableIn, availableOut) {
                            throw CompressionCodecError.truncated
                        }
                    }
                    written = decodedCount - availableOut
                }
            }
        }
        if result == .error { throw CompressionCodecError.invalid }
        if source.isEmpty, decodedCount > 0 { throw CompressionCodecError.truncated }
        return output
    }

    /// Decompresses a stream with the selected buffer algorithm into a known decoded size.
    public static func decode(_ source: ArraySlice<UInt8>, decodedCount: Int, algorithm: compression_algorithm) throws -> [UInt8] {
        guard decodedCount >= 0, decodedCount <= 1 << 30 else { throw CompressionCodecError.invalid }
        switch algorithm {
        case COMPRESSION_ZLIB:
            return try inflateRaw(Array(source), outputCapacity: decodedCount)
        case COMPRESSION_LZVN:
            return try KCompressionLZVN.decode(source, outputCapacity: decodedCount)
        case COMPRESSION_LZFSE:
            // A stream the buffer API's decoder follows to its end-of-stream block decodes as the
            // buffer API does; anything it does not finish goes to the block walker, which
            // reports why. One byte of room past the count lets a stream of exactly that size end.
            if decodedCount > 0, decodedCount < 1 << 30,
                let decoded = source.withUnsafeBufferPointer({
                    LZFSEStreamDecoder.decodeCompleteStream($0, capacity: decodedCount + 1)
                })
            {
                return decoded.count > decodedCount ? Array(decoded.prefix(decodedCount)) : decoded
            }
            return try decodeLZFSE(source, outputCapacity: decodedCount)
        case COMPRESSION_LZ4:
            return try KCompressionLZ4.decodeFrame(source, outputCapacity: decodedCount)
        case COMPRESSION_LZ4_RAW:
            return try KCompressionLZ4.decodeBlock(source, outputCapacity: decodedCount)
        case COMPRESSION_LZMA:
            return try decodeLZMA(source, decodedCount: decodedCount)
        case COMPRESSION_BROTLI:
            // A whole stream that fits decodes through the buffer API's decoder; anything else
            // goes to the reference decoder, which reports why or returns the prefix.
            if decodedCount < 1 << 30,
                let decoded = source.withUnsafeBufferPointer({
                    BrotliStreamDecoder.decodeCompleteStream($0, capacity: decodedCount)
                })
            {
                return decoded
            }
            do {
                let full = try Array(source).withUnsafeBufferPointer { try BrotliCodec.decode($0) }
                return Array(full.prefix(decodedCount))
            } catch BrotliCodec.BrotliCodecError.truncated {
                throw CompressionCodecError.truncated
            } catch {
                throw CompressionCodecError.invalid
            }
        default:
            throw CompressionCodecError.unsupportedAlgorithm
        }
    }

    /// Decodes a LZFSE stream whose decoded size is stored in the first block header.
    public static func decodeLZFSESelfSized(_ source: ArraySlice<UInt8>) throws -> [UInt8] {
        let bytes = Array(source.prefix(8))
        guard bytes.count == 8 else { throw CompressionCodecError.truncated }
        let magic = Array(bytes[0..<4])
        guard magic == Array("bvxn".utf8) || magic == Array("bvx2".utf8) else {
            throw CompressionCodecError.invalid
        }
        guard let size = Int(exactly: readUInt32(bytes, at: 4)), size <= 1 << 30 else { throw CompressionCodecError.invalid }
        let decoded = try decode(source, decodedCount: size, algorithm: COMPRESSION_LZFSE)
        guard decoded.count == size else { throw CompressionCodecError.invalid }
        return decoded
    }

    private static func encodeLZFSEStored(_ data: [UInt8]) throws -> [UInt8] {
        try KCompressionLZFSE.encodeStored(data)
    }

    private static func decodeLZFSE(_ source: ArraySlice<UInt8>, outputCapacity: Int? = nil) throws -> [UInt8] {
        try KCompressionLZFSE.decode(source, outputCapacity: outputCapacity)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    /// Decodes a gzip, zlib, or raw DEFLATE stream into a known decoded size.
    public static func decodeZip(_ source: ArraySlice<UInt8>, decodedCount: Int) throws -> [UInt8] {
        let bytes = Array(source)
        var start = 0
        var end = bytes.count
        if bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B {
            let flags = bytes[3]
            guard flags & 0xE0 == 0 else { throw CompressionCodecError.invalid }
            start = 10
            if flags & 0x04 != 0 {
                guard start + 2 <= end else { throw CompressionCodecError.truncated }
                let extraLength = Int(bytes[start]) | Int(bytes[start + 1]) << 8
                start += 2
                guard start + extraLength <= end else { throw CompressionCodecError.truncated }
                start += extraLength
            }
            for flag in [UInt8(0x08), 0x10] where flags & flag != 0 {
                while start < end, bytes[start] != 0 { start += 1 }
                guard start < end else { throw CompressionCodecError.truncated }
                start += 1
            }
            if flags & 0x02 != 0 { start += 2 }
            end -= 8
        } else if bytes.count >= 6, bytes[0] & 0x0F == 8, (Int(bytes[0]) << 8 | Int(bytes[1])) % 31 == 0 {
            start = 2
            end -= 4
        }
        guard start < end else { throw CompressionCodecError.invalid }
        return try inflateRaw(Array(bytes[start..<end]), outputCapacity: decodedCount)
    }
}
