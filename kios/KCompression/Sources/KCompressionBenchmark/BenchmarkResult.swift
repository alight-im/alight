import Foundation

/// One cell of the benchmark table.
struct BenchmarkResult {
    /// "buffer", "stream-4K", "stream-64K", "filter", "codec", "yzip", "cosl", "cosmix" or "touchpad".
    let group: String
    /// The algorithm value (hex) or codec configuration.
    let algorithm: String
    /// "encode", "decode", "decode-leading" or "train".
    let operation: String
    let input: String
    /// Uncompressed bytes per operation; throughput is measured against these.
    let bytes: Int
    let platformSeconds: Double
    /// Zero when KCompression does not implement the cell.
    let oursSeconds: Double
    /// "yes" when the outputs matched, "NO" when they differed, "-" when not compared.
    let exact: String
    var note = ""

    var platformThroughput: Double { Double(bytes) / platformSeconds / 1e6 }
    var ourThroughput: Double { oursSeconds > 0 ? Double(bytes) / oursSeconds / 1e6 : 0 }
    /// Our throughput over the platform's: above 1 means faster.
    var ratio: Double { oursSeconds > 0 ? platformSeconds / oursSeconds : 0 }

    static let csvHeader = "group,algorithm,operation,input,bytes,platform_MBps,ours_MBps,ratio,exact,note"

    var csvLine: String {
        let rates = String(format: "%.3f,%.3f,%.3f", platformThroughput, ourThroughput, ratio)
        return "\(group),\(algorithm),\(operation),\(input),\(bytes),\(rates),\(exact),\(note)"
    }

    init(
        group: String, algorithm: String, operation: String, input: String, bytes: Int,
        platformSeconds: Double, oursSeconds: Double, exact: String, note: String = ""
    ) {
        self.group = group
        self.algorithm = algorithm
        self.operation = operation
        self.input = input
        self.bytes = bytes
        self.platformSeconds = platformSeconds
        self.oursSeconds = oursSeconds
        self.exact = exact
        self.note = note
    }

    /// Parses a line written by `csvLine`; throughput is turned back into seconds.
    init?(csv line: String) {
        let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 10, let bytes = Int(fields[4]), let platform = Double(fields[5]),
            let ours = Double(fields[6]), platform > 0
        else { return nil }
        self.init(
            group: fields[0], algorithm: fields[1], operation: fields[2], input: fields[3], bytes: bytes,
            platformSeconds: Double(bytes) / platform / 1e6, oursSeconds: ours > 0 ? Double(bytes) / ours / 1e6 : 0,
            exact: fields[8], note: fields[9...].joined(separator: ","))
    }
}

/// Selects the cells to run from command-line filters.
struct BenchmarkSelection {
    var groups: Set<String>?
    var algorithms: Set<String>?
    var operations: Set<String>?
    var kinds: Set<String>?
    var sizes: Set<Int>?

    func includes(group: String) -> Bool { groups.map { $0.contains(group) } ?? true }
    func includes(algorithm: String) -> Bool { algorithms.map { $0.contains(algorithm.lowercased()) } ?? true }
    func includes(operation: String) -> Bool { operations.map { $0.contains(operation) } ?? true }
    func includes(kind: String) -> Bool { kinds.map { $0.contains(kind) } ?? true }
    func includes(size: Int) -> Bool { sizes.map { $0.contains(size) } ?? true }
}
