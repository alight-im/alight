import Foundation
import KCompression

/// `compression_stream_*` cells: the whole input is pushed through a stream
/// `chunk` bytes at a time, with a `chunk`-byte output window copied out after
/// every call, as a typical streaming client does.
struct StreamBenchmarks {
    let platform: PlatformLibrary
    let measurement: BenchmarkMeasurement
    static let chunkSizes = [4 << 10, 64 << 10]

    /// The three stream entry points of one implementation.
    struct Implementation: Sendable {
        let initialize: @Sendable (UnsafeMutablePointer<compression_stream>, Int32, UInt32) -> Int32
        let process: @Sendable (UnsafeMutablePointer<compression_stream>, Int32) -> Int32
        let destroy: @Sendable (UnsafeMutablePointer<compression_stream>) -> Int32
    }

    var platformImplementation: Implementation {
        let platform = self.platform
        return Implementation(
            initialize: { platform.streamInit(UnsafeMutableRawPointer($0), $1, $2) },
            process: { platform.streamProcess(UnsafeMutableRawPointer($0), $1) },
            destroy: { platform.streamDestroy(UnsafeMutableRawPointer($0)) })
    }

    static let ourImplementation = Implementation(
        initialize: { stream, operation, algorithm in
            KCompression.compression_stream_init(
                stream, compression_stream_operation(rawValue: UInt32(operation)), compression_algorithm(rawValue: algorithm)
            ).rawValue
        },
        process: { KCompression.compression_stream_process($0, $1).rawValue },
        destroy: { KCompression.compression_stream_destroy($0).rawValue })

    /// The values the platform's stream API accepts.
    func acceptedValues() -> [UInt32] {
        (0..<0x1000).filter { value in
            let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            defer { scratch.deallocate() }
            var stream = compression_stream(dst_ptr: scratch, dst_size: 0, src_ptr: scratch, src_size: 0, state: nil)
            return withUnsafeMutablePointer(to: &stream) { pointer in
                guard platform.streamInit(UnsafeMutableRawPointer(pointer), 0, value) == 0 else { return false }
                _ = platform.streamDestroy(UnsafeMutableRawPointer(pointer))
                return true
            }
        }
    }

    /// Runs one stream operation over `source`, writing to `output`; returns the
    /// bytes produced, or -1 on error.
    static func run(
        _ implementation: Implementation, operation: Int32, algorithm: UInt32, chunk: Int,
        source: UnsafeBufferPointer<UInt8>, window: UnsafeMutablePointer<UInt8>, output: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> Int {
        var stream = compression_stream(dst_ptr: window, dst_size: 0, src_ptr: source.baseAddress!, src_size: 0, state: nil)
        guard implementation.initialize(&stream, operation, algorithm) == 0 else { return -1 }
        defer { _ = implementation.destroy(&stream) }
        var fed = 0
        var produced = 0
        while true {
            if stream.src_size == 0 && fed < source.count {
                stream.src_ptr = source.baseAddress! + fed
                stream.src_size = min(chunk, source.count - fed)
                fed += stream.src_size
            }
            stream.dst_ptr = window
            stream.dst_size = chunk
            let status = implementation.process(&stream, fed == source.count ? 1 : 0)
            let written = chunk - stream.dst_size
            guard status >= 0, produced + written <= capacity else { return -1 }
            output.advanced(by: produced).update(from: window, count: written)
            produced += written
            if status == 1 { return produced }
            if written == 0 && stream.src_size == 0 && fed == source.count && status == 0 && operation == 1 {
                // A decoder that consumed everything without reaching the end.
                return produced
            }
        }
    }

    func run(algorithm: UInt32, chunk: Int, input: BenchmarkCorpus.Input, selection: BenchmarkSelection) -> [BenchmarkResult] {
        let group = "stream-\(BenchmarkCorpus.label(size: chunk))"
        let label = String(format: "0x%03X", algorithm)
        let size = input.bytes.count
        let capacity = size * 2 + 65_536
        let window = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        let platformOutput = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        let ourOutput = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer {
            window.deallocate()
            platformOutput.deallocate()
            ourOutput.deallocate()
        }
        var results = [BenchmarkResult]()
        input.bytes.withUnsafeBufferPointer { source in
            let platformImplementation = self.platformImplementation
            let encodedCount = Self.run(
                platformImplementation, operation: 0, algorithm: algorithm, chunk: chunk, source: source, window: window,
                output: platformOutput, capacity: capacity)
            guard encodedCount > 0 else { return }
            let encoded = Array(UnsafeBufferPointer(start: platformOutput, count: encodedCount))
            if selection.includes(operation: "encode") {
                let ourCount = Self.run(
                    Self.ourImplementation, operation: 0, algorithm: algorithm, chunk: chunk, source: source, window: window,
                    output: ourOutput, capacity: capacity)
                let exact = ourCount == encodedCount && Array(UnsafeBufferPointer(start: ourOutput, count: ourCount)) == encoded
                let timing = measurement.measure(
                    platform: {
                        Self.run(platformImplementation, operation: 0, algorithm: algorithm, chunk: chunk, source: source,
                                 window: window, output: platformOutput, capacity: capacity)
                    },
                    ours: {
                        Self.run(Self.ourImplementation, operation: 0, algorithm: algorithm, chunk: chunk, source: source,
                                 window: window, output: ourOutput, capacity: capacity)
                    })
                results.append(BenchmarkResult(
                    group: group, algorithm: label, operation: "encode", input: input.name, bytes: size,
                    platformSeconds: timing.platform, oursSeconds: ourCount > 0 ? timing.ours : 0,
                    exact: exact ? "yes" : "NO", note: ourCount > 0 ? "" : "not implemented"))
            }
            if selection.includes(operation: "decode") {
                encoded.withUnsafeBufferPointer { encodedBuffer in
                    let ourCount = Self.run(
                        Self.ourImplementation, operation: 1, algorithm: algorithm, chunk: chunk, source: encodedBuffer,
                        window: window, output: ourOutput, capacity: capacity)
                    let exact = ourCount == size && Array(UnsafeBufferPointer(start: ourOutput, count: size)) == input.bytes
                    let timing = measurement.measure(
                        platform: {
                            Self.run(platformImplementation, operation: 1, algorithm: algorithm, chunk: chunk,
                                     source: encodedBuffer, window: window, output: platformOutput, capacity: capacity)
                        },
                        ours: {
                            Self.run(Self.ourImplementation, operation: 1, algorithm: algorithm, chunk: chunk,
                                     source: encodedBuffer, window: window, output: ourOutput, capacity: capacity)
                        })
                    results.append(BenchmarkResult(
                        group: group, algorithm: label, operation: "decode", input: input.name, bytes: size,
                        platformSeconds: timing.platform, oursSeconds: ourCount > 0 ? timing.ours : 0,
                        exact: exact ? "yes" : "NO", note: ourCount > 0 ? "" : "not implemented"))
                }
            }
        }
        return results
    }
}
