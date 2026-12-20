import Foundation
import Kten
import KwiftLog

/// `kwift-log-benchmark [events]` — what logging costs (docs: Logging,
/// Performance): a call below the runtime level, an event to the text
/// backend, an event of five fields to the spool (with p50 and p99), a
/// critical event, the encoded size, and the spool reader over full
/// segments. Writes into a temporary folder it removes.
let events = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 200_000
let clock = ContinuousClock()

func nanoseconds(_ duration: Duration) -> Double {
  Double(duration.components.seconds) * 1e9 + Double(duration.components.attoseconds) / 1e9
}

func report(_ name: String, _ value: Double, _ unit: String) {
  print("\(name.padding(toLength: 44, withPad: " ", startingAt: 0)) \(String(format: "%10.1f", value)) \(unit)")
}

func percentile(_ samples: [Double], _ fraction: Double) -> Double {
  let sorted = samples.sorted()
  return sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
}

let folder = FileManager.default.temporaryDirectory.appending(path: "kwift-log-benchmark-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: folder) }

// A call below the runtime level: nothing is evaluated.
LogRuntime.configure { configuration in
  configuration.backends = []
  configuration.defaultMinimumLevel = .info
}
var filteredStart = clock.now
for index in 0..<(events * 10) {
  #log(.debug, "a filtered event", in: "benchmark.filtered") { "index" => index }
}
report("filtered call", nanoseconds(clock.now - filteredStart) / Double(events * 10), "ns/call")

// The text backend, formatting into a discarded line.
LogRuntime.configure { configuration in
  configuration.backends = [TextLogBackend { _ in }]
}
filteredStart = clock.now
for index in 0..<events {
  #log(.info, "a text event", in: "benchmark.text") {
    "index" => index
    "instance" => "i-7f3a29c1"
    "host" => "h-02"
    "took_ms" => 12
    "ok" => true
  }
}
report("event to the text backend", nanoseconds(clock.now - filteredStart) / Double(events), "ns/event")

// Five fields to the spool, timing every call.
let source = LogSource(service: "kwift-log-benchmark")
let spool = try LogSpool(directory: folder.appending(path: "benchmark"), source: source, limits: LogSpool.Limits(capacityBytes: 1 << 30))
LogRuntime.configure { configuration in
  configuration.backends = [spool.backend]
}
var samples: [Double] = []
samples.reserveCapacity(events)
let spoolStart = clock.now
for index in 0..<events {
  let before = clock.now
  #log(.info, "a spooled event", in: "benchmark.spool") {
    "index" => index
    "instance" => "i-7f3a29c1"
    "host" => "h-02"
    "took_ms" => 12
    "ok" => true
  }
  samples.append(nanoseconds(clock.now - before))
}
report("event to the spool", nanoseconds(clock.now - spoolStart) / Double(events), "ns/event")
report("event to the spool, p50", percentile(samples, 0.5), "ns")
report("event to the spool, p99", percentile(samples, 0.99), "ns")

// A critical event: one write and one fsync.
let criticalCount = 500
let criticalStart = clock.now
for index in 0..<criticalCount {
  #log(.critical, "a critical event", in: "benchmark.spool") { "index" => index }
}
report("critical event", nanoseconds(clock.now - criticalStart) / Double(criticalCount) / 1000, "µs/event")

let sample = LogEvent(
  timestamp: Date(), level: .info, subsystem: "benchmark.spool", message: "a spooled event",
  fields: [
    LogField("index", 1), LogField("instance", "i-7f3a29c1"), LogField("host", "h-02"), LogField("took_ms", 12), LogField("ok", true),
  ],
  context: LogContext(fileID: "kwift_log_benchmark/main.swift", filePath: #filePath, line: #line, function: #function))
report("encoded record of five fields", Double(LogFrame.record(kind: .event, sequence: 1, event: try KtenEncoder().encode(sample)).count), "bytes")
spool.close()

// The reader over every segment written above.
let reader = LogSpoolReader(directory: folder.appending(path: "benchmark"))
var cursor: LogSpoolCursor?
var read = 0
let readStart = clock.now
while let batch = try reader.read(after: cursor), batch.end != cursor {
  read += batch.records.count
  cursor = batch.end
}
report("spool reader", nanoseconds(clock.now - readStart) / Double(max(1, read)), "ns/record")
report("records read", Double(read), "records")
report("segments written", Double(try reader.segments().count), "segments")
