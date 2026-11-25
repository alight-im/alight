import Foundation
import KCompression

/// The reference side of every benchmark cell: the entry points KCompression is timed against.
///
/// Where the system has its own compression library (`system()`), the reference is that library,
/// so a cell compares the two implementations and checks that their output is identical.
/// Everywhere else the reference is KCompression itself (`kcompression`): both columns of a cell
/// then time the same code, and the cell reports KCompression's absolute speed.
struct PlatformLibrary: @unchecked Sendable {
    typealias BufferFunction = @convention(c) (
        UnsafeMutablePointer<UInt8>, Int, UnsafePointer<UInt8>, Int, UnsafeMutableRawPointer?, UInt32
    ) -> Int
    typealias StreamInit = @convention(c) (UnsafeMutableRawPointer, Int32, UInt32) -> Int32
    typealias StreamProcess = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    typealias StreamDestroy = @convention(c) (UnsafeMutableRawPointer) -> Int32

    typealias YZipCreate = @convention(c) (UInt32, UInt32, UInt32, UInt32) -> UnsafeMutableRawPointer?
    typealias YZipCodecCreate = @convention(c) (UInt32) -> UnsafeMutableRawPointer?
    typealias YZipSetData = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int) -> Int32
    typealias YZipCode = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer?, UnsafeMutableRawPointer, Int) -> Int
    typealias YZipSize = @convention(c) (UnsafeMutableRawPointer) -> Int
    typealias YZipDestroy = @convention(c) (UnsafeMutableRawPointer) -> Void

    typealias TouchpadCreate = @convention(c) (UInt32, UInt32, UInt32, UInt32, UnsafeRawPointer?) -> UnsafeMutableRawPointer?
    typealias TouchpadDestroy = @convention(c) (UnsafeMutableRawPointer?) -> Void
    typealias TouchpadEncode = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int, UInt32) -> Int
    typealias TouchpadDecode = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int

    typealias ModelCreate = @convention(c) (Int32) -> OpaquePointer?
    typealias ModelUpdate = @convention(c) (OpaquePointer, UnsafeRawPointer, Int) -> Int
    typealias ModelSave = @convention(c) (OpaquePointer, UnsafePointer<CChar>, UInt32) -> Int
    typealias ModelDestroy = @convention(c) (OpaquePointer) -> Void
    typealias CodecMap = @convention(c) (UnsafePointer<CChar>) -> OpaquePointer?
    typealias CodecUnmap = @convention(c) (OpaquePointer) -> Void
    typealias CodecCode = @convention(c) (OpaquePointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int

    /// The context-model codec entry points of one family (cosl or cosmix).
    struct ContextModelFamily: @unchecked Sendable {
        let modelCreate: ModelCreate
        let modelUpdate: ModelUpdate
        let modelSave: ModelSave
        let modelDestroy: ModelDestroy
        let codecMap: CodecMap
        let codecUnmap: CodecUnmap
        let codecEncode: CodecCode
        let codecDecode: CodecCode
    }

    let encodeBuffer: BufferFunction
    let decodeBuffer: BufferFunction
    let streamInit: StreamInit
    let streamProcess: StreamProcess
    let streamDestroy: StreamDestroy
    let yzipCreate: YZipCreate
    let yzipCodecCreate: YZipCodecCreate
    let yzipCodecDestroy: YZipDestroy
    let yzipSetData: YZipSetData
    let yzipEncode: YZipCode
    let yzipDecode: YZipCode
    let yzipMaxPayload: YZipSize
    let yzipDestroy: YZipDestroy
    let cosl: ContextModelFamily
    let cosmix: ContextModelFamily
    let touchpadCreate: TouchpadCreate
    let touchpadDestroy: TouchpadDestroy
    let touchpadEncode: TouchpadEncode
    let touchpadDecode: TouchpadDecode
    /// Whether the entry points are the system library's rather than KCompression's own.
    let isSystemLibrary: Bool
}

extension PlatformLibrary {
    /// The system's compression library, or nil where the system has none or it lacks one of the
    /// entry points.
    static func system() -> PlatformLibrary? {
        #if canImport(Darwin)
        guard let handle = dlopen("libcompression.dylib", RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        func family(_ name: String) -> ContextModelFamily? {
            guard let modelCreate = symbol("\(name)_model_create", ModelCreate.self),
                let modelUpdate = symbol("\(name)_model_update", ModelUpdate.self),
                let modelSave = symbol("\(name)_model_save_codec", ModelSave.self),
                let modelDestroy = symbol("\(name)_model_destroy", ModelDestroy.self),
                let codecMap = symbol("\(name)_codec_map", CodecMap.self),
                let codecUnmap = symbol("\(name)_codec_unmap", CodecUnmap.self),
                let codecEncode = symbol("\(name)_codec_encode", CodecCode.self),
                let codecDecode = symbol("\(name)_codec_decode", CodecCode.self)
            else { return nil }
            return ContextModelFamily(
                modelCreate: modelCreate, modelUpdate: modelUpdate, modelSave: modelSave,
                modelDestroy: modelDestroy, codecMap: codecMap, codecUnmap: codecUnmap,
                codecEncode: codecEncode, codecDecode: codecDecode)
        }
        guard let encodeBuffer = symbol("compression_encode_buffer", BufferFunction.self),
            let decodeBuffer = symbol("compression_decode_buffer", BufferFunction.self),
            let streamInit = symbol("compression_stream_init", StreamInit.self),
            let streamProcess = symbol("compression_stream_process", StreamProcess.self),
            let streamDestroy = symbol("compression_stream_destroy", StreamDestroy.self),
            let yzipCreate = symbol("yzip_image_create", YZipCreate.self),
            let yzipCodecCreate = symbol("yzip_codec_create", YZipCodecCreate.self),
            let yzipCodecDestroy = symbol("yzip_codec_destroy", YZipDestroy.self),
            let yzipSetData = symbol("yzip_image_set_data", YZipSetData.self),
            let yzipEncode = symbol("yzip_image_encode", YZipCode.self),
            let yzipDecode = symbol("yzip_image_decode", YZipCode.self),
            let yzipMaxPayload = symbol("yzip_image_get_max_payload_size", YZipSize.self),
            let yzipDestroy = symbol("yzip_image_destroy", YZipDestroy.self),
            let cosl = family("cosl"), let cosmix = family("cosmix"),
            let touchpadCreate = symbol("touchpadCodecCreate", TouchpadCreate.self),
            let touchpadDestroy = symbol("touchpadCodecDestroy", TouchpadDestroy.self),
            let touchpadEncode = symbol("touchpadCodecEncodeImage", TouchpadEncode.self),
            let touchpadDecode = symbol("touchpadCodecDecodeImage", TouchpadDecode.self)
        else { return nil }
        return PlatformLibrary(
            encodeBuffer: encodeBuffer, decodeBuffer: decodeBuffer, streamInit: streamInit, streamProcess: streamProcess,
            streamDestroy: streamDestroy, yzipCreate: yzipCreate, yzipCodecCreate: yzipCodecCreate,
            yzipCodecDestroy: yzipCodecDestroy, yzipSetData: yzipSetData, yzipEncode: yzipEncode, yzipDecode: yzipDecode,
            yzipMaxPayload: yzipMaxPayload, yzipDestroy: yzipDestroy, cosl: cosl, cosmix: cosmix,
            touchpadCreate: touchpadCreate, touchpadDestroy: touchpadDestroy, touchpadEncode: touchpadEncode,
            touchpadDecode: touchpadDecode, isSystemLibrary: true)
        #else
        return nil
        #endif
    }

    /// KCompression's own entry points behind the reference's C shapes. Objects KCompression hands
    /// out as class instances travel as retained opaque pointers, released by the matching destroy.
    static let kcompression = PlatformLibrary(
        encodeBuffer: { KCompression.compression_encode_buffer($0, $1, $2, $3, $4, compression_algorithm(rawValue: $5)) },
        decodeBuffer: { KCompression.compression_decode_buffer($0, $1, $2, $3, $4, compression_algorithm(rawValue: $5)) },
        streamInit: { stream, operation, algorithm in
            KCompression.compression_stream_init(
                stream.assumingMemoryBound(to: compression_stream.self),
                compression_stream_operation(rawValue: UInt32(operation)), compression_algorithm(rawValue: algorithm)
            ).rawValue
        },
        streamProcess: { KCompression.compression_stream_process($0.assumingMemoryBound(to: compression_stream.self), $1).rawValue },
        streamDestroy: { KCompression.compression_stream_destroy($0.assumingMemoryBound(to: compression_stream.self)).rawValue },
        yzipCreate: { width, height, bits, format in
            yzip_image_create(width, height, bits, format).map { Unmanaged.passRetained($0).toOpaque() }
        },
        yzipCodecCreate: { flags in yzip_codec_create(flags).map { Unmanaged.passRetained($0).toOpaque() } },
        yzipCodecDestroy: { Unmanaged<YZipCodec>.fromOpaque($0).release() },
        yzipSetData: { image, data, size in
            yzip_image_set_data(Unmanaged<YZipImage>.fromOpaque(image).takeUnretainedValue(), data, size)
        },
        yzipEncode: { image, codec, destination, capacity in
            yzip_image_encode(
                Unmanaged<YZipImage>.fromOpaque(image).takeUnretainedValue(),
                codec.map { Unmanaged<YZipCodec>.fromOpaque($0).takeUnretainedValue() }, destination, capacity)
        },
        yzipDecode: { image, codec, payload, size in
            yzip_image_decode(
                Unmanaged<YZipImage>.fromOpaque(image).takeUnretainedValue(),
                codec.map { Unmanaged<YZipCodec>.fromOpaque($0).takeUnretainedValue() }, payload, size)
        },
        yzipMaxPayload: { yzip_image_get_max_payload_size(Unmanaged<YZipImage>.fromOpaque($0).takeUnretainedValue()) },
        yzipDestroy: { Unmanaged<YZipImage>.fromOpaque($0).release() },
        cosl: ContextModelFamily(
            modelCreate: { cosl_model_create($0) },
            modelUpdate: { model, bytes, count in
                cosl_model_update(model, bytes, count)
                return 0
            },
            modelSave: { Int(cosl_model_save_codec($0, $1, $2)) },
            modelDestroy: { cosl_model_destroy($0) },
            codecMap: { cosl_codec_map($0) },
            codecUnmap: { cosl_codec_unmap($0) },
            codecEncode: { cosl_codec_encode($0, $1, $2, $3, $4) },
            codecDecode: { cosl_codec_decode($0, $1, $2, $3, $4) }),
        cosmix: ContextModelFamily(
            modelCreate: { cosmix_model_create($0) },
            modelUpdate: { model, bytes, count in
                cosmix_model_update(model, bytes, count)
                return 0
            },
            modelSave: { Int(cosmix_model_save_codec($0, $1, $2)) },
            modelDestroy: { cosmix_model_destroy($0) },
            codecMap: { cosmix_codec_map($0) },
            codecUnmap: { cosmix_codec_unmap($0) },
            codecEncode: { cosmix_codec_encode($0, $1, $2, $3, $4) },
            codecDecode: { cosmix_codec_decode($0, $1, $2, $3, $4) }),
        touchpadCreate: { width, height, format, reserved, options in
            touchpadCodecCreate(width, height, format, reserved, options).map { Unmanaged.passRetained($0).toOpaque() }
        },
        touchpadDestroy: { codec in
            if let codec { Unmanaged<TouchpadCodec>.fromOpaque(codec).release() }
        },
        touchpadEncode: { codec, destination, capacity, source, stride, flags in
            touchpadCodecEncodeImage(
                Unmanaged<TouchpadCodec>.fromOpaque(codec).takeUnretainedValue(), destination, capacity, source, stride, flags)
        },
        touchpadDecode: { codec, destination, stride, source, size in
            touchpadCodecDecodeImage(Unmanaged<TouchpadCodec>.fromOpaque(codec).takeUnretainedValue(), destination, stride, source, size)
        },
        isSystemLibrary: false)
}
