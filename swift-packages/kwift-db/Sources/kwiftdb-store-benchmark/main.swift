import Foundation
import KwiftDB

/// Times a store's writes and reads at scale, alone on the machine (the
/// test suite checks behavior; wall-clock numbers depend on the disk and on
/// whatever else runs, so they are measured here):
///
/// - writes: `--rows` rows of 2 KB in batches of 10, keys spread over the
///   key space, with the store's own upkeep flushing and compacting behind
///   them, then again with a `maintain()` caller;
/// - reads: a range of one conversation's 200 rows out of 20,000, and the
///   same rows read one key at a time, from a store written interleaved so
///   every conversation spans many tables, right after the writes and again
///   once upkeep has settled;
/// - a recorded run's first page with 2,000 and with 20,000 held writes
///   sorting after it, which should cost the same.
///
/// Prints p50, p99 and the slowest operation for each.
///
///   kwiftdb-store-benchmark [--rows N] [--directory PATH]

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
  guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
  return arguments[index + 1]
}
let rowCount = option("--rows").flatMap(Int.init) ?? 20_000
let root = option("--directory").map { URL(fileURLWithPath: $0, isDirectory: true) }
  ?? FileManager.default.temporaryDirectory.appending(path: "kwiftdb-store-benchmark-\(UUID().uuidString)")

func report(_ name: String, _ samples: [Duration]) {
  let sorted = samples.sorted()
  guard !sorted.isEmpty else { return }
  func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
  }
  let p50 = sorted[sorted.count / 2]
  let p99 = sorted[min(sorted.count - 1, sorted.count * 99 / 100)]
  print(String(format: "%@: %d operations, p50 %.2f ms, p99 %.2f ms, slowest %.2f ms",
               name, sorted.count, milliseconds(p50), milliseconds(p99), milliseconds(sorted[sorted.count - 1])))
}

func writeRows(to store: Store) async throws -> [Duration] {
  let clock = ContinuousClock()
  let value = [UInt8](repeating: 7, count: 2_000)
  var samples: [Duration] = []
  for batchNumber in 0..<(rowCount / 10) {
    var batch = WriteBatch()
    for row in 0..<10 {
      let id = (batchNumber * 10 + row) &* 2_654_435_761 % 1_000_003
      batch.put(value, for: Array("row-\(id)-\(batchNumber)-\(row)".utf8))
    }
    let started = clock.now
    try await store.write(batch)
    samples.append(clock.now - started)
  }
  return samples
}

func conversationKey(_ conversation: Int, _ message: Int) -> [UInt8] {
  Array("m-\(String(format: "%04d", conversation))-\(String(format: "%04d", message))".utf8)
}

func run() async throws {
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  print("store benchmark in \(root.path), \(rowCount) rows of 2 KB")

  let automatic = try Store(directory: root.appending(path: "automatic"))
  report("write, store's own upkeep", try await writeRows(to: automatic))
  try await automatic.close()

  let maintained = try Store(directory: root.appending(path: "maintained"))
  let samples = try await withThrowingTaskGroup(of: [Duration].self) { group in
    group.addTask { try await maintained.maintain(); return [] }
    let samples = try await writeRows(to: maintained)
    group.cancelAll()
    return samples
  }
  report("write, maintain() caller", samples)
  try await maintained.close()

  // 100 conversations of 200 messages, 3 KB each, written interleaved.
  let reads = try Store(directory: root.appending(path: "reads"))
  let value = [UInt8](repeating: 9, count: 3_000)
  for message in 0..<200 {
    var batch = WriteBatch()
    for conversation in 0..<100 { batch.put(value, for: conversationKey(conversation, message)) }
    try await reads.write(batch)
  }
  let clock = ContinuousClock()
  func tableCount() -> Int {
    ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "reads").path)) ?? []).filter { $0.hasSuffix(".table") }.count
  }
  for pass in ["right after the writes", "after 3 s to settle"] {
    if pass != "right after the writes" { try await Task.sleep(for: .seconds(3)) }
    print("reads \(pass): \(tableCount()) tables", (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "reads"), includingPropertiesForKeys: [.fileSizeKey]))?.filter { $0.pathExtension == "table" }.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.map { $0 >> 10 }.sorted() ?? [])
    var ranges: [Duration] = []
    var points: [Duration] = []
    for conversation in 0..<100 {
    var started = clock.now
    let rows = try await reads.scan(from: conversationKey(conversation, 0), to: conversationKey(conversation, 1_000))
    ranges.append(clock.now - started)
    precondition(rows.count == 200)
    started = clock.now
    for message in 0..<200 {
      let key = conversationKey(conversation, message)
      let found = try await reads.get(key)
      let restated = try await reads.scan(from: key, to: key + [0])
      precondition(found != nil && restated.count == 1)
    }
    points.append(clock.now - started)
  }

    report("range scan, 200 rows of 20,000", ranges)
    report("200 point reads and one-key scans", points)
  }
  try await reads.close()

  // A recorded run's first page, with many held writes sorting after it:
  // the page reads only through its last key, so it costs the same however
  // many writes the run holds elsewhere.
  let pages = try Database(directory: root.appending(path: "pages"))
  var committed = WriteBatch()
  for row in 0..<2_000 { committed.put([UInt8](repeating: 1, count: 512), for: Array("k\(String(format: "%05d", row))".utf8)) }
  try await pages.writeBatch(committed)
  for heldCount in [2_000, 20_000] {
    let result = try await pages.runRecorded { run in
      for row in 0..<heldCount {
        try await run.put([UInt8](repeating: 2, count: 512), for: Array("z\(String(format: "%06d", row))".utf8))
      }
      var samples: [Duration] = []
      for _ in 0..<100 {
        let started = ContinuousClock.now
        let page = try await run.scanPrefix(from: [], to: [255], count: 10)
        samples.append(ContinuousClock.now - started)
        precondition(page.count == 10)
      }
      return samples
    }
    guard case .success(let samples) = result.outcome else { throw KwiftDBError.table("recorded page failed") }
    report("recorded-run page of 10 with \(heldCount) held writes after it", samples)
  }
  try await pages.close()
}

do {
  try await run()
} catch {
  print("benchmark failed: \(error)")
  exit(1)
}
