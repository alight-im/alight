import Foundation

/// Turns benchmark CSV results into Markdown tables.
enum BenchmarkReport {
    /// Keeps the last result per cell, so reruns of a cell replace earlier ones.
    static func latest(_ results: [BenchmarkResult]) -> [BenchmarkResult] {
        var order = [String]()
        var byKey = [String: BenchmarkResult]()
        for result in results {
            let key = [result.group, result.algorithm, result.operation, result.input].joined(separator: "|")
            if byKey[key] == nil { order.append(key) }
            byKey[key] = result
        }
        return order.map { byKey[$0]! }
    }

    static func markdown(_ results: [BenchmarkResult]) -> String {
        let cells = latest(results)
        var lines = [String]()
        let measured = cells.filter { $0.oursSeconds > 0 }
        let behind = measured.filter { $0.ratio < 1 }
        let mismatched = cells.filter { $0.exact == "NO" }
        lines.append("\(cells.count) cells; \(measured.count) measured; \(behind.count) below 1.00x; \(mismatched.count) not byte-exact; \(cells.count - measured.count) not implemented.")
        lines.append("")
        lines.append("### Summary by algorithm and operation")
        lines.append("")
        lines.append("| Group | Algorithm | Operation | Cells | Worst ratio | Geometric mean ratio |")
        lines.append("| --- | --- | --- | ---: | ---: | ---: |")
        var summaryKeys = [String]()
        var summary = [String: [BenchmarkResult]]()
        for cell in measured {
            let key = [cell.group, cell.algorithm, cell.operation].joined(separator: "|")
            if summary[key] == nil { summaryKeys.append(key) }
            summary[key, default: []].append(cell)
        }
        for key in summaryKeys {
            let group = summary[key]!
            let worst = group.map(\.ratio).min()!
            let mean = exp(group.map { log($0.ratio) }.reduce(0, +) / Double(group.count))
            let parts = key.split(separator: "|")
            let ratios = String(format: "%.2fx | %.2fx", worst, mean)
            lines.append("| \(parts[0]) | \(parts[1]) | \(parts[2]) | \(group.count) | \(ratios) |")
        }
        lines.append("")
        lines.append("### Every cell (median MB/s of uncompressed data)")
        lines.append("")
        lines.append("| Group | Algorithm | Operation | Input | Platform MB/s | KCompression MB/s | Ratio | Exact |")
        lines.append("| --- | --- | --- | --- | ---: | ---: | ---: | --- |")
        for cell in cells {
            let ours = cell.oursSeconds > 0 ? String(format: "%.1f", cell.ourThroughput) : "n/a"
            let ratio = cell.oursSeconds > 0 ? String(format: "%.2fx", cell.ratio) : cell.note
            let platform = String(format: "%.1f", cell.platformThroughput)
            lines.append(
                "| \(cell.group) | \(cell.algorithm) | \(cell.operation) | \(cell.input) | \(platform) | \(ours) | \(ratio) | \(cell.exact) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
