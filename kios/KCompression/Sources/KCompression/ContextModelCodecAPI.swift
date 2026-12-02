import Foundation

// Public entry points of the cosl and cosmix context-model codecs, mirroring
// the platform library's C functions. A codec is a trained model stored in
// a file; mapping it yields an opaque handle that the coding functions take.

private func readCodecFile(_ path: UnsafePointer<CChar>) -> [UInt8]? {
    FileManager.default.contents(atPath: String(cString: path)).map { [UInt8]($0) }
}

private func handle(_ object: AnyObject) -> OpaquePointer {
    OpaquePointer(Unmanaged.passRetained(object).toOpaque())
}

private func object<Codec: AnyObject>(_ handle: OpaquePointer, as type: Codec.Type) -> Codec {
    Unmanaged<Codec>.fromOpaque(UnsafeRawPointer(handle)).takeUnretainedValue()
}

/// How a codec treats a zero-length source.
private enum EmptySource {
    /// cosl: decoding returns 0 without reading the source.
    case decodesNothing
    /// cosmix: the decoder wraps every read to the first source byte, so
    /// `src[0]` is read even when `srcSize` is 0.
    case readsFirstByte
}

/// Decodes a context-model stream: size, mode bit, then raw or modelled bytes.
private func decodeContextModelStream(
    _ dst: UnsafeMutableRawPointer, _ dstSize: Int, _ src: UnsafeRawPointer, _ srcSize: Int,
    emptySource: EmptySource,
    modelled: (inout ContextModelArithmeticDecoder, UnsafeMutablePointer<UInt8>, Int) -> Void
) -> Int {
    guard srcSize > 0 || emptySource == .readsFirstByte else { return 0 }
    var decoder = ContextModelArithmeticDecoder(source: src.assumingMemoryBound(to: UInt8.self), count: srcSize)
    let count = min(decoder.readSize(), dstSize)
    let destination = dst.assumingMemoryBound(to: UInt8.self)
    if decoder.evenBit() == 0 {
        decoder.decodeRaw(into: destination, count: count)
    } else {
        modelled(&decoder, destination, count)
    }
    return count
}

/// Encodes a context-model stream. The modelled form is kept when it fits
/// `dstSize` and is no longer than the input size plus the header's byte
/// estimate; a longer one is replaced by the raw form, and a raw stream that
/// does not fit fails with 0. A modelled stream that does not fit falls back
/// to raw only when `rawAfterOverflow` (cosl); otherwise it fails (cosmix).
private func encodeContextModelStream(
    _ dst: UnsafeMutableRawPointer, _ dstSize: Int, _ src: UnsafeRawPointer, _ srcSize: Int,
    rawAfterOverflow: Bool,
    modelled: (inout ContextModelArithmeticEncoder, UnsafePointer<UInt8>, Int) -> Void
) -> Int {
    guard srcSize > 0 else { return 0 }
    let input = src.assumingMemoryBound(to: UInt8.self)
    let codewordBits = 64 - ContextModelArithmeticEncoder.sizeCodeword(srcSize).leadingZeroBitCount
    let threshold = srcSize + (codewordBits + 9) / 8
    var encoder = ContextModelArithmeticEncoder()
    encoder.writeHeader(size: srcSize, modelled: true)
    modelled(&encoder, input, srcSize)
    var stream = encoder.finish()
    if stream.count > dstSize, !rawAfterOverflow { return 0 }
    if stream.count > dstSize || stream.count > threshold {
        var raw = ContextModelArithmeticEncoder()
        raw.writeHeader(size: srcSize, modelled: false)
        for index in 0..<srcSize {
            for shift in stride(from: 7, through: 0, by: -1) {
                raw.evenBit(UInt32(input[index] >> UInt8(shift)) & 1)
            }
        }
        stream = raw.finish()
        guard stream.count <= dstSize else { return 0 }
    }
    stream.withUnsafeBytes { dst.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    return stream.count
}

/// Writes a trained model's codec file in place, as the platform's
/// `fopen(path, "wb")` and `fwrite`: 0 on success, -1 when the file cannot
/// be opened for writing or a write falls short. Writing in place (not
/// through a temporary file) matters: a device such as `/dev/null` is
/// writable, and an existing read-only file is refused rather than replaced.
private func writeCodecFile(_ bytes: [UInt8], to path: UnsafePointer<CChar>) -> Int32 {
    guard let file = fopen(path, "wb") else { return -1 }
    defer { fclose(file) }
    let written = bytes.withUnsafeBytes { fwrite($0.baseAddress, 1, $0.count, file) }
    return written == bytes.count ? 0 : -1
}

/// The size a stream announces. A zero-length cosl source yields 0 (the
/// platform stops the process there instead); see `EmptySource` for cosmix.
private func decodedSize(_ src: UnsafeRawPointer, _ srcSize: Int, emptySource: EmptySource) -> Int {
    guard srcSize > 0 || emptySource == .readsFirstByte else { return 0 }
    var decoder = ContextModelArithmeticDecoder(source: src.assumingMemoryBound(to: UInt8.self), count: srcSize)
    return decoder.readSize()
}

// MARK: cosl

/// Creates an untrained model for `level` 0-5 (larger levels hash into larger
/// tables); nil for other levels.
public func cosl_model_create(_ level: Int32) -> OpaquePointer? {
    CoslModel(level: Int(level)).map(handle)
}

/// Releases a model returned by `cosl_model_create`.
public func cosl_model_destroy(_ model: OpaquePointer?) {
    guard let model else { return }
    Unmanaged<CoslModel>.fromOpaque(UnsafeRawPointer(model)).release()
}

/// Trains the model on `count` bytes; successive calls accumulate.
public func cosl_model_update(_ model: OpaquePointer, _ bytes: UnsafeRawPointer, _ count: Int) {
    object(model, as: CoslModel.self).update(bytes.assumingMemoryBound(to: UInt8.self), count: count)
}

/// Saves the trained model as a codec file tagged with `id`; 0 on success, -1 on failure.
public func cosl_model_save_codec(_ model: OpaquePointer, _ path: UnsafePointer<CChar>, _ id: UInt32) -> Int32 {
    writeCodecFile(object(model, as: CoslModel.self).codecFile(id: id), to: path)
}

/// Maps the cosl codec file at `path`; returns nil when it is missing or malformed.
public func cosl_codec_map(_ path: UnsafePointer<CChar>) -> OpaquePointer? {
    readCodecFile(path).flatMap(CoslCodec.init(file:)).map(handle)
}

/// Releases a codec returned by `cosl_codec_map`.
public func cosl_codec_unmap(_ codec: OpaquePointer?) {
    guard let codec else { return }
    Unmanaged<CoslCodec>.fromOpaque(UnsafeRawPointer(codec)).release()
}

/// The id stored in the codec file.
public func cosl_codec_get_id(_ codec: OpaquePointer) -> UInt32 {
    object(codec, as: CoslCodec.self).id
}

/// The decoded size a stream announces.
public func cosl_codec_get_decoded_size(_ codec: OpaquePointer, _ src: UnsafeRawPointer, _ srcSize: Int) -> Int {
    decodedSize(src, srcSize, emptySource: .decodesNothing)
}

/// Encodes `src` into `dst`, returning the stream length (0 when it does not fit).
public func cosl_codec_encode(
    _ codec: OpaquePointer, _ dst: UnsafeMutableRawPointer, _ dstSize: Int,
    _ src: UnsafeRawPointer, _ srcSize: Int
) -> Int {
    let model = object(codec, as: CoslCodec.self)
    return encodeContextModelStream(dst, dstSize, src, srcSize, rawAfterOverflow: true) { encoder, input, count in
        model.code(&encoder, count: count, input: input)
    }
}

/// Decodes `src` into `dst`, returning the number of bytes written (the
/// announced size, clipped to `dstSize`).
public func cosl_codec_decode(
    _ codec: OpaquePointer, _ dst: UnsafeMutableRawPointer, _ dstSize: Int,
    _ src: UnsafeRawPointer, _ srcSize: Int
) -> Int {
    let model = object(codec, as: CoslCodec.self)
    return decodeContextModelStream(dst, dstSize, src, srcSize, emptySource: .decodesNothing) { decoder, destination, count in
        model.code(&decoder, count: count, output: destination)
    }
}

// MARK: cosmix

/// Creates an untrained model for `level` 0-5 (larger levels hash into larger
/// tables); nil for other levels.
public func cosmix_model_create(_ level: Int32) -> OpaquePointer? {
    CosmixModel(level: Int(level)).map(handle)
}

/// Releases a model returned by `cosmix_model_create`.
public func cosmix_model_destroy(_ model: OpaquePointer?) {
    guard let model else { return }
    Unmanaged<CosmixModel>.fromOpaque(UnsafeRawPointer(model)).release()
}

/// Trains the model on `count` bytes; successive calls accumulate.
public func cosmix_model_update(_ model: OpaquePointer, _ bytes: UnsafeRawPointer, _ count: Int) {
    object(model, as: CosmixModel.self).update(bytes.assumingMemoryBound(to: UInt8.self), count: count)
}

/// Saves the trained model as a codec file tagged with `id`; 0 on success, -1 on failure.
public func cosmix_model_save_codec(_ model: OpaquePointer, _ path: UnsafePointer<CChar>, _ id: UInt32) -> Int32 {
    writeCodecFile(object(model, as: CosmixModel.self).codecFile(id: id), to: path)
}

/// Maps the cosmix codec file at `path`; returns nil when it is missing or malformed.
public func cosmix_codec_map(_ path: UnsafePointer<CChar>) -> OpaquePointer? {
    readCodecFile(path).flatMap(CosmixCodec.init(file:)).map(handle)
}

/// Releases a codec returned by `cosmix_codec_map`.
public func cosmix_codec_unmap(_ codec: OpaquePointer?) {
    guard let codec else { return }
    Unmanaged<CosmixCodec>.fromOpaque(UnsafeRawPointer(codec)).release()
}

/// The id stored in the codec file.
public func cosmix_codec_get_id(_ codec: OpaquePointer) -> UInt32 {
    object(codec, as: CosmixCodec.self).id
}

/// The decoded size a stream announces. With `srcSize` 0 the first source
/// byte stands for the whole stream, as on the platform.
public func cosmix_codec_get_decoded_size(_ codec: OpaquePointer, _ src: UnsafeRawPointer, _ srcSize: Int) -> Int {
    decodedSize(src, srcSize, emptySource: .readsFirstByte)
}

/// Encodes `src` into `dst`, returning the stream length (0 when it does not fit).
public func cosmix_codec_encode(
    _ codec: OpaquePointer, _ dst: UnsafeMutableRawPointer, _ dstSize: Int,
    _ src: UnsafeRawPointer, _ srcSize: Int
) -> Int {
    let model = object(codec, as: CosmixCodec.self)
    return encodeContextModelStream(dst, dstSize, src, srcSize, rawAfterOverflow: false) { encoder, input, count in
        model.code(&encoder, count: count, input: input)
    }
}

/// Decodes `src` into `dst`, returning the number of bytes written (the
/// announced size, clipped to `dstSize`). With `srcSize` 0 the first source
/// byte stands for the whole stream, as on the platform.
public func cosmix_codec_decode(
    _ codec: OpaquePointer, _ dst: UnsafeMutableRawPointer, _ dstSize: Int,
    _ src: UnsafeRawPointer, _ srcSize: Int
) -> Int {
    let model = object(codec, as: CosmixCodec.self)
    return decodeContextModelStream(dst, dstSize, src, srcSize, emptySource: .readsFirstByte) { decoder, destination, count in
        model.code(&decoder, count: count, output: destination)
    }
}
