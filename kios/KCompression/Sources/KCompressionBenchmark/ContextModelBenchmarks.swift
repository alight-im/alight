import Foundation
import KCompression

/// cosl and cosmix cells: training (model update), and codec encode and decode
/// with a codec trained on 1 MiB of text.
struct ContextModelBenchmarks {
    let platform: PlatformLibrary
    let measurement: BenchmarkMeasurement
    static let levels: [Int32] = [0, 5]

    /// One family's entry points in KCompression.
    struct OurFamily: Sendable {
        let modelCreate: @Sendable (Int32) -> OpaquePointer?
        let modelUpdate: @Sendable (OpaquePointer, UnsafeRawPointer, Int) -> Void
        let modelSave: @Sendable (OpaquePointer, UnsafePointer<CChar>, UInt32) -> Int32
        let modelDestroy: @Sendable (OpaquePointer?) -> Void
        let codecMap: @Sendable (UnsafePointer<CChar>) -> OpaquePointer?
        let codecUnmap: @Sendable (OpaquePointer?) -> Void
        let codecEncode: @Sendable (OpaquePointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int
        let codecDecode: @Sendable (OpaquePointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int
    }

    static let ourCosl = OurFamily(
        modelCreate: cosl_model_create, modelUpdate: cosl_model_update, modelSave: cosl_model_save_codec,
        modelDestroy: cosl_model_destroy, codecMap: cosl_codec_map, codecUnmap: cosl_codec_unmap,
        codecEncode: cosl_codec_encode, codecDecode: cosl_codec_decode)
    static let ourCosmix = OurFamily(
        modelCreate: cosmix_model_create, modelUpdate: cosmix_model_update, modelSave: cosmix_model_save_codec,
        modelDestroy: cosmix_model_destroy, codecMap: cosmix_codec_map, codecUnmap: cosmix_codec_unmap,
        codecEncode: cosmix_codec_encode, codecDecode: cosmix_codec_decode)

    static let training = Array(BenchmarkCorpus.input(.text, size: 1 << 20).bytes)

    func run(family name: String, level: Int32, input: BenchmarkCorpus.Input, selection: BenchmarkSelection) -> [BenchmarkResult] {
        let theirs = name == "cosl" ? platform.cosl : platform.cosmix
        let ours = name == "cosl" ? Self.ourCosl : Self.ourCosmix
        let label = "\(name)-level\(level)"
        let size = input.bytes.count
        var results = [BenchmarkResult]()
        let directory = NSTemporaryDirectory()
        let platformPath = directory + "kcompression-benchmark-\(name)-\(level)-platform.codec"
        let ourPath = directory + "kcompression-benchmark-\(name)-\(level)-ours.codec"
        input.bytes.withUnsafeBytes { source in
            if selection.includes(operation: "train") {
                let timing = measurement.measure(
                    platform: {
                        let model = theirs.modelCreate(level)!
                        defer { theirs.modelDestroy(model) }
                        return theirs.modelUpdate(model, source.baseAddress!, size)
                    },
                    ours: {
                        let model = ours.modelCreate(level)!
                        defer { ours.modelDestroy(model) }
                        ours.modelUpdate(model, source.baseAddress!, size)
                        return 0
                    })
                results.append(BenchmarkResult(
                    group: name, algorithm: label, operation: "train", input: input.name, bytes: size,
                    platformSeconds: timing.platform, oursSeconds: timing.ours, exact: "-"))
            }
            guard selection.includes(operation: "encode") || selection.includes(operation: "decode") else { return }
            Self.training.withUnsafeBytes { training in
                let platformModel = theirs.modelCreate(level)!
                _ = theirs.modelUpdate(platformModel, training.baseAddress!, training.count)
                _ = theirs.modelSave(platformModel, platformPath, 1)
                theirs.modelDestroy(platformModel)
                let ourModel = ours.modelCreate(level)!
                ours.modelUpdate(ourModel, training.baseAddress!, training.count)
                _ = ours.modelSave(ourModel, ourPath, 1)
                ours.modelDestroy(ourModel)
            }
            guard let platformCodec = theirs.codecMap(platformPath), let ourCodec = ours.codecMap(ourPath) else { return }
            defer {
                theirs.codecUnmap(platformCodec)
                ours.codecUnmap(ourCodec)
            }
            let capacity = size * 2 + 1_024
            var platformEncoded = [UInt8](repeating: 0, count: capacity)
            var ourEncoded = [UInt8](repeating: 0, count: capacity)
            var decoded = [UInt8](repeating: 0, count: size)
            platformEncoded.withUnsafeMutableBytes { platformBytes in
                ourEncoded.withUnsafeMutableBytes { ourBytes in
                    decoded.withUnsafeMutableBytes { decodedBytes in
                        let platformCount = theirs.codecEncode(platformCodec, platformBytes.baseAddress!, capacity, source.baseAddress!, size)
                        let ourCount = ours.codecEncode(ourCodec, ourBytes.baseAddress!, capacity, source.baseAddress!, size)
                        guard platformCount > 0 else { return }
                        if selection.includes(operation: "encode") {
                            let exact = ourCount == platformCount && memcmp(ourBytes.baseAddress!, platformBytes.baseAddress!, ourCount) == 0
                            let timing = measurement.measure(
                                platform: { theirs.codecEncode(platformCodec, platformBytes.baseAddress!, capacity, source.baseAddress!, size) },
                                ours: { ours.codecEncode(ourCodec, ourBytes.baseAddress!, capacity, source.baseAddress!, size) })
                            results.append(BenchmarkResult(
                                group: name, algorithm: label, operation: "encode", input: input.name, bytes: size,
                                platformSeconds: timing.platform, oursSeconds: timing.ours, exact: exact ? "yes" : "NO"))
                        }
                        if selection.includes(operation: "decode") {
                            let count = ours.codecDecode(ourCodec, decodedBytes.baseAddress!, size, platformBytes.baseAddress!, platformCount)
                            let exact = count == size && memcmp(decodedBytes.baseAddress!, source.baseAddress!, size) == 0
                            let timing = measurement.measure(
                                platform: { theirs.codecDecode(platformCodec, decodedBytes.baseAddress!, size, platformBytes.baseAddress!, platformCount) },
                                ours: { ours.codecDecode(ourCodec, decodedBytes.baseAddress!, size, platformBytes.baseAddress!, platformCount) })
                            results.append(BenchmarkResult(
                                group: name, algorithm: label, operation: "decode", input: input.name, bytes: size,
                                platformSeconds: timing.platform, oursSeconds: timing.ours, exact: exact ? "yes" : "NO"))
                        }
                    }
                }
            }
        }
        return results
    }
}
