import Foundation
import KCompression

// KCompressionBenchmark: times KCompression against a reference. The reference is the system's
// compression library where the system has one; elsewhere, or with `--reference kcompression`, it is
// KCompression itself, so both columns time the same code and a cell reports absolute speed.
//
//   KCompressionBenchmark run [filters]   prints one CSV line per cell as it completes
//   KCompressionBenchmark report FILE...  turns CSV results into Markdown tables
//   KCompressionBenchmark list            lists the algorithm values benchmarked
//
// Filters (comma-separated): --group buffer,stream-4K,stream-64K,filter,codec,yzip,cosl,cosmix,touchpad
// --algorithm 0x205,... --operation encode,decode,decode-leading,train --kind text,binary,...
// --size 4K,64K,1M,16M; --budget SECONDS sets the minimum time per side and cell;
// --reference system|kcompression picks the reference side.
// Build with `swift build -c release`.

/// Writes one line to standard output at once, so each cell shows as soon as it completes whether
/// the output is a terminal, a pipe or a file.
func emit(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: KCompressionBenchmark run|report|list [options]\n".utf8))
    exit(2)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { usage() }
arguments.removeFirst()

if command == "report" {
    var results = [BenchmarkResult]()
    for path in arguments {
        let text: String
        do {
            text = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("cannot read \(path): \(error)\n".utf8))
            exit(1)
        }
        results += text.split(separator: "\n").compactMap { BenchmarkResult(csv: String($0)) }
    }
    FileHandle.standardOutput.write(Data(BenchmarkReport.markdown(results).utf8))
    exit(0)
}

var requestedReference: String?
if let index = arguments.firstIndex(of: "--reference") {
    guard index + 1 < arguments.count else { usage() }
    requestedReference = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
}
let platform: PlatformLibrary
switch requestedReference {
case "kcompression":
    platform = .kcompression
case "system":
    guard let system = PlatformLibrary.system() else {
        FileHandle.standardError.write(Data("the system has no compression library with every entry point\n".utf8))
        exit(1)
    }
    platform = system
case nil:
    platform = PlatformLibrary.system() ?? .kcompression
default:
    usage()
}
if command == "run" {
    let name = platform.isSystemLibrary ? "the system's compression library" : "KCompression itself (absolute timings)"
    FileHandle.standardError.write(Data("reference: \(name)\n".utf8))
}

if command == "probe" {
    guard arguments.count == 3, let value = UInt32(arguments[0]), let kind = BenchmarkCorpus.Kind(rawValue: arguments[1]),
        let size = Int(arguments[2])
    else { usage() }
    BufferBenchmarks(platform: platform, measurement: BenchmarkMeasurement()).probe(value, BenchmarkCorpus.input(kind, size: size))
    exit(0)
}

var selection = BenchmarkSelection()
var measurement = BenchmarkMeasurement()
var index = 0
while index < arguments.count {
    let option = arguments[index]
    guard index + 1 < arguments.count else { usage() }
    let values = Set(arguments[index + 1].split(separator: ",").map { String($0) })
    switch option {
    case "--group": selection.groups = values
    case "--algorithm": selection.algorithms = Set(values.map { $0.lowercased() })
    case "--operation": selection.operations = values
    case "--kind": selection.kinds = values
    case "--size": selection.sizes = Set(values.compactMap(BenchmarkCorpus.size(label:)))
    case "--budget": measurement.budget = Double(arguments[index + 1]) ?? measurement.budget
    default: usage()
    }
    index += 2
}

let buffer = BufferBenchmarks(platform: platform, measurement: measurement)
let stream = StreamBenchmarks(platform: platform, measurement: measurement)

@MainActor func selected(_ value: BufferBenchmarks.AlgorithmValue) -> Bool {
    selection.includes(algorithm: value.label) || selection.includes(algorithm: String(format: "0x%03x", value.value))
}

if command == "list" {
    for value in buffer.acceptedValues() { emit("buffer \(value.label)") }
    for value in stream.acceptedValues() { emit("stream " + String(format: "0x%03X", value)) }
    exit(0)
}
guard command == "run" else { usage() }

emit(BenchmarkResult.csvHeader)
let sizes = BenchmarkCorpus.sizes.filter(selection.includes(size:))
let kinds = BenchmarkCorpus.Kind.allCases.filter { selection.includes(kind: $0.rawValue) }
let wantsBuffer = selection.includes(group: "buffer")
let streamGroups = StreamBenchmarks.chunkSizes.filter { selection.includes(group: "stream-\(BenchmarkCorpus.label(size: $0))") }
let bufferValues =
    wantsBuffer
    ? buffer.acceptedValues(including: { value in
        // A range label such as 0xD00-0xDFF is selected through its first value.
        selection.algorithms == nil || selection.includes(algorithm: String(format: "0x%03x", value))
            || selection.algorithms!.contains { $0.hasPrefix(String(format: "0x%03x-", value)) }
    }).filter(selected)
    : []
let streamValues = streamGroups.isEmpty ? [] : stream.acceptedValues().filter { selection.includes(algorithm: String(format: "0x%03x", $0)) }
let contextFamilies = ["cosl", "cosmix"].filter(selection.includes(group:))

for size in sizes {
    for kind in kinds {
        let input = BenchmarkCorpus.input(kind, size: size)
        for value in bufferValues {
            for result in buffer.run(value, input: input, selection: selection) { emit(result.csvLine) }
        }
        for value in streamValues {
            for chunk in streamGroups {
                for result in stream.run(algorithm: value, chunk: chunk, input: input, selection: selection) { emit(result.csvLine) }
            }
        }
        if selection.includes(group: "codec") {
            let benchmarks = CodecBenchmarks(platform: platform, measurement: measurement)
            for value in CodecBenchmarks.algorithms where selection.includes(algorithm: String(format: "0x%03x", value)) {
                for result in benchmarks.run(algorithm: value, input: input, selection: selection) { emit(result.csvLine) }
            }
        }
        if selection.includes(group: "filter") {
            let benchmarks = FilterBenchmarks(measurement: measurement, referenceIsSystem: platform.isSystemLibrary)
            for value in FilterBenchmarks.algorithms where selection.includes(algorithm: String(format: "0x%03x", value)) {
                for result in benchmarks.run(algorithm: value, input: input, selection: selection) { emit(result.csvLine) }
            }
        }
        for family in contextFamilies {
            for level in ContextModelBenchmarks.levels where selection.includes(algorithm: "\(family)-level\(level)") {
                let benchmarks = ContextModelBenchmarks(platform: platform, measurement: measurement)
                for result in benchmarks.run(family: family, level: level, input: input, selection: selection) { emit(result.csvLine) }
            }
        }
    }
    if selection.includes(group: "yzip") {
        let benchmarks = YZipBenchmarks(platform: platform, measurement: measurement)
        for configuration in YZipBenchmarks.configurations where selection.includes(kind: configuration.name) || selection.kinds == nil {
            for result in benchmarks.run(configuration, size: size, selection: selection) { emit(result.csvLine) }
        }
    }
    if selection.includes(group: "touchpad") {
        let benchmarks = TouchpadBenchmarks(platform: platform, measurement: measurement)
        for pattern in TouchpadBenchmarks.Pattern.allCases where selection.includes(kind: pattern.rawValue) || selection.kinds == nil {
            for result in benchmarks.run(pattern: pattern, size: size, selection: selection) { emit(result.csvLine) }
        }
    }
}
