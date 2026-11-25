import Foundation
import KCompression

/// `compression_encode_buffer` / `compression_decode_buffer` cells for every
/// algorithm value the platform's encoder accepts.
struct BufferBenchmarks {
    let platform: PlatformLibrary
    let measurement: BenchmarkMeasurement

    /// One benchmarked value, standing for every value in `members` (values
    /// whose platform output is identical, such as LZRAVEN's ignored level byte).
    struct AlgorithmValue {
        let value: UInt32
        let members: [UInt32]

        var label: String {
            guard members.count > 1 else { return String(format: "0x%03X", value) }
            let contiguous = members.last! - members.first! + 1 == UInt32(members.count)
            return contiguous
                ? String(format: "0x%03X-0x%03X", members.first!, members.last!)
                : members.map { String(format: "0x%03X", $0) }.joined(separator: "/")
        }
    }

    private func platformEncode(_ input: [UInt8], _ value: UInt32) -> [UInt8] {
        let capacity = input.count * 2 + 65_536
        var output = [UInt8](repeating: 0, count: capacity)
        let count = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { platform.encodeBuffer($0.baseAddress!, capacity, source.baseAddress!, source.count, nil, value) }
        }
        return Array(output.prefix(count))
    }

    /// The values the platform encoder accepts among those `include` admits, grouped by identical
    /// output on two 4 KiB probes.
    func acceptedValues(including include: (UInt32) -> Bool = { _ in true }) -> [AlgorithmValue] {
        let probes = [BenchmarkCorpus.input(.text, size: 4 << 10).bytes, BenchmarkCorpus.input(.binary, size: 4 << 10).bytes]
        var byFamily = [UInt32: [(UInt32, [[UInt8]])]]()
        for value: UInt32 in 0..<0x1000 where include(value) {
            let outputs = probes.map { platformEncode($0, value) }
            guard outputs.allSatisfy({ !$0.isEmpty }) else { continue }
            byFamily[value >> 8, default: []].append((value, outputs))
        }
        var values = [AlgorithmValue]()
        for family in byFamily.keys.sorted() {
            var groups = [(representative: UInt32, outputs: [[UInt8]], members: [UInt32])]()
            for (value, outputs) in byFamily[family]! {
                // LZFSE values share an encoder but 0x8A1 decodes through its own path.
                if family != 0x8, let index = groups.firstIndex(where: { $0.outputs == outputs }) {
                    groups[index].members.append(value)
                } else {
                    groups.append((value, outputs, [value]))
                }
            }
            values += groups.map { AlgorithmValue(value: $0.representative, members: $0.members) }
        }
        return values
    }

    /// Whether the platform's encoder survives `input`: some of its encoders trap on some inputs
    /// (LZ24 at high levels on large text), so it is first run in a child process
    /// (`KCompressionBenchmark probe VALUE KIND SIZE`).
    ///
    /// KCompression's encoders never trap, so when it is the reference no child is started.
    func platformEncodeSurvives(_ value: UInt32, _ input: BenchmarkCorpus.Input) -> Bool {
        guard platform.isSystemLibrary else { return true }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["probe", String(value), input.kind.rawValue, String(input.bytes.count)]
        do {
            try child.run()
        } catch {
            return true
        }
        child.waitUntilExit()
        return child.terminationReason == .exit && child.terminationStatus == 0
    }

    /// The `probe` command: runs the platform's encoder once.
    func probe(_ value: UInt32, _ input: BenchmarkCorpus.Input) {
        _ = platformEncode(input.bytes, value)
    }

    func run(_ algorithm: AlgorithmValue, input: BenchmarkCorpus.Input, selection: BenchmarkSelection) -> [BenchmarkResult] {
        let value = algorithm.value
        let size = input.bytes.count
        let capacity = size * 2 + 65_536
        let source = input.bytes
        guard platformEncodeSurvives(value, input) else {
            return [BenchmarkResult(
                group: "buffer", algorithm: algorithm.label, operation: "encode", input: input.name, bytes: size,
                platformSeconds: 1, oursSeconds: 0, exact: "-", note: "platform encoder traps")]
        }
        let reference = platformEncode(source, value)
        guard !reference.isEmpty else { return [] }
        var platformOutput = [UInt8](repeating: 0, count: capacity)
        var ourOutput = [UInt8](repeating: 0, count: capacity)
        var results = [BenchmarkResult]()
        source.withUnsafeBufferPointer { sourceBuffer in
            let sourceBase = sourceBuffer.baseAddress!
            platformOutput.withUnsafeMutableBufferPointer { platformBuffer in
                ourOutput.withUnsafeMutableBufferPointer { ourBuffer in
                    let platformBase = platformBuffer.baseAddress!
                    let ourBase = ourBuffer.baseAddress!
                    if selection.includes(operation: "encode") {
                        let ourCount = KCompression.compression_encode_buffer(
                            ourBase, capacity, sourceBase, size, nil, compression_algorithm(rawValue: value))
                        if ourCount == 0 {
                            let timing = measurement.measure(
                                platform: { platform.encodeBuffer(platformBase, capacity, sourceBase, size, nil, value) },
                                ours: { 0 })
                            results.append(BenchmarkResult(
                                group: "buffer", algorithm: algorithm.label, operation: "encode", input: input.name,
                                bytes: size, platformSeconds: timing.platform, oursSeconds: 0, exact: "-",
                                note: "not implemented"))
                        } else {
                            let exact = Array(UnsafeBufferPointer(start: ourBase, count: ourCount)) == reference
                            let timing = measurement.measure(
                                platform: { platform.encodeBuffer(platformBase, capacity, sourceBase, size, nil, value) },
                                ours: {
                                    KCompression.compression_encode_buffer(
                                        ourBase, capacity, sourceBase, size, nil, compression_algorithm(rawValue: value))
                                })
                            results.append(BenchmarkResult(
                                group: "buffer", algorithm: algorithm.label, operation: "encode", input: input.name,
                                bytes: size, platformSeconds: timing.platform, oursSeconds: timing.ours,
                                exact: exact ? "yes" : "NO"))
                        }
                    }
                    if selection.includes(operation: "decode") {
                        reference.withUnsafeBufferPointer { encoded in
                            let encodedBase = encoded.baseAddress!
                            let ourCount = KCompression.compression_decode_buffer(
                                ourBase, size, encodedBase, encoded.count, nil, compression_algorithm(rawValue: value))
                            let exact = ourCount == size && Array(UnsafeBufferPointer(start: ourBase, count: size)) == source
                            if ourCount == 0 {
                                let timing = measurement.measure(
                                    platform: { platform.decodeBuffer(platformBase, size, encodedBase, encoded.count, nil, value) },
                                    ours: { 0 })
                                results.append(BenchmarkResult(
                                    group: "buffer", algorithm: algorithm.label, operation: "decode", input: input.name,
                                    bytes: size, platformSeconds: timing.platform, oursSeconds: 0, exact: "-",
                                    note: "not implemented"))
                                return
                            }
                            let timing = measurement.measure(
                                platform: { platform.decodeBuffer(platformBase, size, encodedBase, encoded.count, nil, value) },
                                ours: {
                                    KCompression.compression_decode_buffer(
                                        ourBase, size, encodedBase, encoded.count, nil, compression_algorithm(rawValue: value))
                                })
                            results.append(BenchmarkResult(
                                group: "buffer", algorithm: algorithm.label, operation: "decode", input: input.name,
                                bytes: size, platformSeconds: timing.platform, oursSeconds: timing.ours,
                                exact: exact ? "yes" : "NO"))
                        }
                    }
                }
            }
        }
        return results
    }
}
