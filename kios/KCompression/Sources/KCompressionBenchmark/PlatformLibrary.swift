import Foundation
import KCompression

/// The platform's libcompression, loaded from /usr/lib/libcompression.dylib
/// so the comparison is always against the system library itself.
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

    init?() {
        guard let handle = dlopen("/usr/lib/libcompression.dylib", RTLD_NOW) else { return nil }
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
        self.encodeBuffer = encodeBuffer
        self.decodeBuffer = decodeBuffer
        self.streamInit = streamInit
        self.streamProcess = streamProcess
        self.streamDestroy = streamDestroy
        self.yzipCreate = yzipCreate
        self.yzipCodecCreate = yzipCodecCreate
        self.yzipCodecDestroy = yzipCodecDestroy
        self.yzipSetData = yzipSetData
        self.yzipEncode = yzipEncode
        self.yzipDecode = yzipDecode
        self.yzipMaxPayload = yzipMaxPayload
        self.yzipDestroy = yzipDestroy
        self.cosl = cosl
        self.cosmix = cosmix
        self.touchpadCreate = touchpadCreate
        self.touchpadDestroy = touchpadDestroy
        self.touchpadEncode = touchpadEncode
        self.touchpadDecode = touchpadDecode
    }
}
