import Foundation
import KCompression

/// `KCompressionCodec` cells: the Swift array entry points image and rendition decoders call,
/// timed against the platform's buffer API on the same streams.
///
/// A decode cell decodes the platform's encoding of the input through `KCompressionCodec.decode`
/// (`inflateZlib` for the zlib-wrapped value) and is exact when it returns the input. An encode
/// cell is exact when `KCompressionCodec.encode` returns the platform's bytes. A `decode-leading`
/// cell asks for the first 4096 bytes of a longer stream and is exact when it returns them.
struct CodecBenchmarks {
    let platform: PlatformLibrary
    let measurement: BenchmarkMeasurement

    /// The zlib-wrapped DEFLATE value, decoded through `inflateZlib`.
    static let zlibWrapped: UInt32 = 0x505

    /// The values `KCompressionCodec.decode` accepts, and the zlib-wrapped value.
    static let algorithms: [UInt32] = [0x100, 0x101, 0x205, 0x306, zlibWrapped, 0x801, 0x900, 0xB02]

    /// The values whose `KCompressionCodec.encode` output is the platform's.
    private static let comparableEncoders: Set<UInt32> = [0x100, 0x101, 0x205, 0x306, 0xB02]

    /// The values whose decoder returns the first bytes of a longer stream, and how many of them
    /// the `decode-leading` cell asks for.
    private static let leadingDecoders: Set<UInt32> = [0x100, 0x306, 0x801, 0xB02]
    private static let leadingCount = 4_096

    private func decode(_ encoded: [UInt8], count: Int, value: UInt32) throws -> [UInt8] {
        if value == Self.zlibWrapped { return try KCompressionCodec.inflateZlib(encoded, outputCapacity: count) }
        return try KCompressionCodec.decode(encoded[...], decodedCount: count, algorithm: compression_algorithm(rawValue: value))
    }

    func run(algorithm value: UInt32, input: BenchmarkCorpus.Input, selection: BenchmarkSelection) -> [BenchmarkResult] {
        let source = input.bytes
        let size = source.count
        let capacity = size * 2 + 65_536
        let label = String(format: "0x%03X", value)
        var scratch = [UInt8](repeating: 0, count: capacity)
        let referenceCount = source.withUnsafeBufferPointer { sourceBuffer in
            scratch.withUnsafeMutableBufferPointer {
                platform.encodeBuffer($0.baseAddress!, capacity, sourceBuffer.baseAddress!, size, nil, value)
            }
        }
        guard referenceCount > 0 else { return [] }
        let reference = Array(scratch.prefix(referenceCount))
        var results = [BenchmarkResult]()
        func failure(_ operation: String, _ error: any Error) -> BenchmarkResult {
            BenchmarkResult(
                group: "codec", algorithm: label, operation: operation, input: input.name, bytes: size,
                platformSeconds: 1, oursSeconds: 0, exact: "NO", note: "failed: \(error)")
        }
        source.withUnsafeBufferPointer { sourceBuffer in
            reference.withUnsafeBufferPointer { encoded in
                scratch.withUnsafeMutableBufferPointer { platformBuffer in
                    let sourceBase = sourceBuffer.baseAddress!
                    let platformBase = platformBuffer.baseAddress!
                    if selection.includes(operation: "decode") {
                        do {
                            let exact = try decode(reference, count: size, value: value) == source
                            var failed: (any Error)?
                            let timing = measurement.measure(
                                platform: { platform.decodeBuffer(platformBase, size, encoded.baseAddress!, encoded.count, nil, value) },
                                ours: {
                                    do {
                                        return try decode(reference, count: size, value: value).count
                                    } catch {
                                        failed = error
                                        return 0
                                    }
                                })
                            if let failed {
                                results.append(failure("decode", failed))
                            } else {
                                results.append(BenchmarkResult(
                                    group: "codec", algorithm: label, operation: "decode", input: input.name, bytes: size,
                                    platformSeconds: timing.platform, oursSeconds: timing.ours, exact: exact ? "yes" : "NO"))
                            }
                        } catch {
                            results.append(failure("decode", error))
                        }
                    }
                    if selection.includes(operation: "decode-leading"), Self.leadingDecoders.contains(value), size > Self.leadingCount {
                        // The first bytes of a long stream: the cost must follow the bytes asked
                        // for, not the stream. The platform fills a destination of that size.
                        let count = Self.leadingCount
                        do {
                            let exact = try decode(reference, count: count, value: value) == Array(source.prefix(count))
                            var failed: (any Error)?
                            let timing = measurement.measure(
                                platform: { platform.decodeBuffer(platformBase, count, encoded.baseAddress!, encoded.count, nil, value) },
                                ours: {
                                    do {
                                        return try decode(reference, count: count, value: value).count
                                    } catch {
                                        failed = error
                                        return 0
                                    }
                                })
                            if let failed {
                                results.append(failure("decode-leading", failed))
                            } else {
                                results.append(BenchmarkResult(
                                    group: "codec", algorithm: label, operation: "decode-leading", input: input.name, bytes: count,
                                    platformSeconds: timing.platform, oursSeconds: timing.ours, exact: exact ? "yes" : "NO"))
                            }
                        } catch {
                            results.append(failure("decode-leading", error))
                        }
                    }
                    if selection.includes(operation: "encode"), Self.comparableEncoders.contains(value) {
                        let algorithm = compression_algorithm(rawValue: value)
                        do {
                            let exact = try KCompressionCodec.encode(source, algorithm: algorithm) == reference
                            var failed: (any Error)?
                            let timing = measurement.measure(
                                platform: { platform.encodeBuffer(platformBase, capacity, sourceBase, size, nil, value) },
                                ours: {
                                    do {
                                        return try KCompressionCodec.encode(source, algorithm: algorithm).count
                                    } catch {
                                        failed = error
                                        return 0
                                    }
                                })
                            if let failed {
                                results.append(failure("encode", failed))
                            } else {
                                results.append(BenchmarkResult(
                                    group: "codec", algorithm: label, operation: "encode", input: input.name, bytes: size,
                                    platformSeconds: timing.platform, oursSeconds: timing.ours, exact: exact ? "yes" : "NO"))
                            }
                        } catch {
                            results.append(failure("encode", error))
                        }
                    }
                }
            }
        }
        return results
    }
}
