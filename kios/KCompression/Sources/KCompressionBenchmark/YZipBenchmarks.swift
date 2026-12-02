import Foundation
import KCompression

/// yzip image encode and decode cells.
struct YZipBenchmarks {
    let platform: PlatformLibrary
    let measurement: BenchmarkMeasurement

    struct Configuration {
        let name: String
        let format: UInt32
        let bits: UInt32
        let bytesPerPixel: Int
        let pattern: Pattern
    }

    enum Pattern: String { case photo, noise, flat }

    static let configurations = [
        Configuration(name: "gray8-photo", format: 0, bits: 8, bytesPerPixel: 1, pattern: .photo),
        Configuration(name: "gray8-noise", format: 0, bits: 8, bytesPerPixel: 1, pattern: .noise),
        Configuration(name: "gray8-flat", format: 0, bits: 8, bytesPerPixel: 1, pattern: .flat),
        Configuration(name: "gray16-photo", format: 0, bits: 16, bytesPerPixel: 2, pattern: .photo),
        Configuration(name: "rgba8-photo", format: 14, bits: 8, bytesPerPixel: 4, pattern: .photo),
    ]

    /// Width and height for an image of about `size` bytes: square, or twice as wide as high.
    static func geometry(size: Int, bytesPerPixel: Int) -> (width: Int, height: Int) {
        let pixels = size / bytesPerPixel
        let side = Int(Double(pixels).squareRoot())
        if side * side == pixels { return (side, side) }
        let height = Int(Double(pixels / 2).squareRoot())
        return (2 * height, height)
    }

    static func samples(_ configuration: Configuration, width: Int, height: Int) -> [UInt8] {
        let components = configuration.bytesPerPixel / (configuration.bits > 8 ? 2 : 1)
        let maximum = (1 << Int(configuration.bits)) - 1
        var state: UInt64 = 0x5eed
        var bytes = [UInt8](repeating: 0, count: width * height * configuration.bytesPerPixel)
        var index = 0
        for y in 0..<height {
            for x in 0..<width {
                for component in 0..<components {
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    let noise = Int(state >> 59)
                    let value: Int
                    switch configuration.pattern {
                    case .photo:
                        let base = (x * (3 + component) + y * 2 + (x * y >> 7)) % 256
                        value = (base + noise) * maximum / 271
                    case .noise: value = Int(state >> 33) & maximum
                    case .flat: value = (x / 64 + y / 64 + component) % 2 == 0 ? maximum / 3 : maximum / 2
                    }
                    if configuration.bits > 8 {
                        bytes[index] = UInt8(truncatingIfNeeded: value)
                        bytes[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
                        index += 2
                    } else {
                        bytes[index] = UInt8(truncatingIfNeeded: value)
                        index += 1
                    }
                }
            }
        }
        return bytes
    }

    func run(_ configuration: Configuration, size: Int, selection: BenchmarkSelection) -> [BenchmarkResult] {
        let (width, height) = Self.geometry(size: size, bytesPerPixel: configuration.bytesPerPixel)
        let inputName = "\(configuration.name)-\(BenchmarkCorpus.label(size: size))"
        let label = "yzip-f\(configuration.format)-b\(configuration.bits)"
        var source = Self.samples(configuration, width: width, height: height)
        let total = source.count
        guard let platformImage = platform.yzipCreate(UInt32(width), UInt32(height), configuration.bits, configuration.format),
            let platformCodec = platform.yzipCodecCreate(0),
            let ourImage = yzip_image_create(UInt32(width), UInt32(height), configuration.bits, configuration.format)
        else { return [] }
        defer {
            platform.yzipDestroy(platformImage)
            platform.yzipCodecDestroy(platformCodec)
        }
        let capacity = platform.yzipMaxPayload(platformImage) + 4096
        var platformPayload = [UInt8](repeating: 0, count: capacity)
        var ourPayload = [UInt8](repeating: 0, count: capacity)
        var decoded = [UInt8](repeating: 0, count: total)
        var results = [BenchmarkResult]()
        source.withUnsafeMutableBytes { sourceBytes in
            platformPayload.withUnsafeMutableBytes { platformBytes in
                ourPayload.withUnsafeMutableBytes { ourBytes in
                    decoded.withUnsafeMutableBytes { decodedBytes in
                        _ = platform.yzipSetData(platformImage, sourceBytes.baseAddress!, total)
                        _ = yzip_image_set_data(ourImage, sourceBytes.baseAddress!, total)
                        let platformCount = platform.yzipEncode(platformImage, platformCodec, platformBytes.baseAddress!, capacity)
                        let ourCodec = yzip_codec_create(0)
                        let ourCount = yzip_image_encode(ourImage, ourCodec, ourBytes.baseAddress!, capacity)
                        guard platformCount > 0 else { return }
                        if selection.includes(operation: "encode") {
                            let exact = ourCount == platformCount && memcmp(ourBytes.baseAddress!, platformBytes.baseAddress!, ourCount) == 0
                            let timing = measurement.measure(
                                platform: { platform.yzipEncode(platformImage, platformCodec, platformBytes.baseAddress!, capacity) },
                                ours: { yzip_image_encode(ourImage, ourCodec, ourBytes.baseAddress!, capacity) })
                            results.append(BenchmarkResult(
                                group: "yzip", algorithm: label, operation: "encode", input: inputName, bytes: total,
                                platformSeconds: timing.platform, oursSeconds: timing.ours, exact: exact ? "yes" : "NO"))
                        }
                        if selection.includes(operation: "decode") {
                            guard let platformTarget = platform.yzipCreate(UInt32(width), UInt32(height), configuration.bits, configuration.format),
                                let ourTarget = yzip_image_create(UInt32(width), UInt32(height), configuration.bits, configuration.format)
                            else { return }
                            defer { platform.yzipDestroy(platformTarget) }
                            var platformDecoded = [UInt8](repeating: 0, count: total)
                            platformDecoded.withUnsafeMutableBytes { platformDecodedBytes in
                                _ = platform.yzipSetData(platformTarget, platformDecodedBytes.baseAddress!, total)
                                _ = yzip_image_set_data(ourTarget, decodedBytes.baseAddress!, total)
                                _ = yzip_image_decode(ourTarget, nil, platformBytes.baseAddress!, platformCount)
                                let exact = memcmp(decodedBytes.baseAddress!, sourceBytes.baseAddress!, total) == 0
                                let timing = measurement.measure(
                                    platform: { platform.yzipDecode(platformTarget, platformCodec, platformBytes.baseAddress!, platformCount) },
                                    ours: { yzip_image_decode(ourTarget, nil, platformBytes.baseAddress!, platformCount) })
                                results.append(BenchmarkResult(
                                    group: "yzip", algorithm: label, operation: "decode", input: inputName, bytes: total,
                                    platformSeconds: timing.platform, oursSeconds: timing.ours, exact: exact ? "yes" : "NO"))
                            }
                        }
                    }
                }
            }
        }
        return results
    }
}
