import TarwinBoot
import TarwinUpdate

// Benchmarks for the update path. Each measurement prints the cost per unit
// at two sizes, so growth with data shows directly: per-byte and
// per-operation costs must not rise with the input, and table operations
// must not depend on how many processes or trains exist.
//
// Run: swift run -c release tarwin-update-bench

func measure(_ label: String, units: Int, unit: String, _ body: () -> UInt64) {
  // The fastest of three runs: the machine is shared and noise only adds time.
  let clock = ContinuousClock()
  var sink: UInt64 = 0
  var nanoseconds = UInt64.max
  for _ in 0..<3 {
    let elapsed = clock.measure { sink = body() }
    nanoseconds = min(
      nanoseconds,
      UInt64(elapsed.components.seconds) * 1_000_000_000
        + UInt64(elapsed.components.attoseconds / 1_000_000_000))
  }
  let hundredths = nanoseconds * 100 / UInt64(units)
  let fraction = hundredths % 100
  print(
    "\(label): \(hundredths / 100).\(fraction < 10 ? "0" : "")\(fraction) ns/\(unit)"
      + " over \(units) [\(sink & 0xff)]")
}

func trains(_ count: Int) -> [TarwinTrainVersion] {
  var result: [TarwinTrainVersion] = []
  var year: UInt8 = 26
  var month: UInt8 = 11
  var week: UInt8 = 1
  while result.count < count {
    result.append(TarwinTrainVersion(year: year, month: month, week: week)!)
    week += 1
    if week > 4 {
      week = 1
      month += 1
      if month > 12 {
        month = 1
        year += 1
      }
    }
  }
  return result
}

// Boot set and delta hashing: per-byte cost at 1 MiB and 64 MiB.
for megabytes in [1, 64] {
  let input = [UInt8](repeating: 0x5a, count: megabytes << 20)
  measure("sha256 \(megabytes) MiB", units: input.count, unit: "byte") {
    input.withUnsafeBytes { SHA256.hash($0).w0 }
  }
}

// Delta validation and traversal: per-operation cost at 1,000 and 100,000.
let base = [UInt8]("base".utf8).withUnsafeBytes { SHA256.hash($0) }
let target = [UInt8]("target".utf8).withUnsafeBytes { SHA256.hash($0) }
for count in [1_000, 100_000] {
  var storage = [UInt8](repeating: 0, count: count * 128 + 128)
  let used = storage.withUnsafeMutableBytes { output -> Int in
    var writer = SystemDeltaWriter(output: output, baseRoot: base, targetRoot: target)!
    let payload = [UInt8](repeating: 7, count: 48)
    for index in 0..<count {
      let path = Array("usr/lib/tessera/module-\(index).tir".utf8)
      let ok = path.withUnsafeBytes { p in
        payload.withUnsafeBytes { writer.append(.putFile, path: p, payload: $0) }
      }
      precondition(ok)
    }
    return writer.used
  }
  measure("delta validate+walk \(count) ops", units: count, unit: "op") {
    storage[0..<used].withUnsafeBytes { raw in
      var bytes: UInt64 = 0
      let delta = SystemDelta(raw)!
      _ = delta.forEachOperation {
        bytes &+= UInt64($0.payload.count)
        return true
      }
      return bytes
    }
  }
}

// Boot block admission against a full 52-train window.
let history = trains(52)
let window = history.withUnsafeBufferPointer { TrainWindow(history: $0)! }
let headers = history.map { [0x54, 0x42, 0x49, 0x42, $0.year, $0.month, $0.week, 1] as [UInt8] }
measure("boot block admission", units: 2_000_000, unit: "block") {
  var accepted: UInt64 = 0
  for round in 0..<2_000_000 {
    let admission = headers[round % 52].withUnsafeBytes {
      admitBootBlock(header: $0, window: window)
    }
    if case .accepted = admission { accepted &+= 1 }
  }
  return accepted
}

// Snapshot table: bind and release cost with 1,000 and 1,000,000 live processes.
for processes in [1_000, 1_000_000] {
  var table = LiveSnapshots(bootRoot: base)
  var bindings: [SnapshotBinding] = []
  bindings.reserveCapacity(processes)
  measure("bind+release with \(processes) processes", units: processes * 2, unit: "call") {
    table = LiveSnapshots(bootRoot: base)
    bindings.removeAll(keepingCapacity: true)
    for _ in 0..<processes { bindings.append(table.bindNewProcess()) }
    _ = table.activate(target)
    var retained: UInt64 = 0
    for binding in bindings where table.releaseProcess(binding) == .retained { retained &+= 1 }
    return retained
  }
}

// Change log check: per-entry cost at 52 and 3,400 entries (seventy years of trains).
for count in [52, 3_400] {
  var text = "# Tarwin changes\n\n"
  var year = 26
  var month = 11
  var week = 1
  for _ in 0..<count {
    text += "## \(year).\(month).\(week)\n\n"
    for heading in [
      "Additions", "Removals", "Semantic changes", "Encoding changes", "Producer notes",
      "System calls", "Driver API", "Boot protocol", "Security",
    ] {
      text += "**\(heading):** None in this train, described at some realistic length here.\n\n"
    }
    week += 1
    if week > 4 {
      week = 1
      month += 1
      if month > 12 {
        month = 1
        year += 1
      }
    }
  }
  let bytes = Array(text.utf8)
  measure("change log check \(count) entries", units: count, unit: "entry") {
    bytes.withUnsafeBytes { raw in
      if case .conforming(let entries) = checkChangeLog(raw, required: .current) {
        return UInt64(entries)
      }
      return 0
    }
  }
}
