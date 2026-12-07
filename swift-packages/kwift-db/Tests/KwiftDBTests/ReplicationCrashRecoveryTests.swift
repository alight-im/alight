@testable import KwiftDB
import Foundation
import Testing

/// A lone member killed (SIGKILL) at an arbitrary point of its write loop,
/// with its log compacting every few writes, loses no acknowledged write and
/// takes new ones after it restarts. The writer is a separate process
/// (`kwiftdb-crash-writer`) so the kill is a real one: no deinit, no close,
/// no flush.
@Suite("Replication crash recovery")
struct ReplicationCrashRecoveryTests {
  private let group: Group

  init() throws {
    group = try Group(members: [Member(id: "solo", address: "http://127.0.0.1:1")], me: "solo")
  }

  /// The writer, built beside this test bundle.
  private static func writer() throws -> URL {
    var starts = [URL(fileURLWithPath: CommandLine.arguments[0]), Bundle.main.bundleURL]
    starts += Bundle.allBundles.map(\.bundleURL)
    // The image holding this test: the bundle or test binary in the build
    // directory, which is where the writer is built too.
    var info = Dl_info()
    if dladdr(#dsohandle, &info) != 0, let path = info.dli_fname {
      starts.insert(URL(fileURLWithPath: String(cString: path)), at: 0)
    }
    for start in starts {
      var directory = start.deletingLastPathComponent()
      for _ in 0..<5 {
        let candidate = directory.appending(path: "kwiftdb-crash-writer")
        if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        directory = directory.deletingLastPathComponent()
      }
    }
    throw KwiftDBError.io("kwiftdb-crash-writer is not built beside the tests")
  }

  /// The last write the writer acknowledged, from its progress file.
  private static func acknowledged(_ progress: URL) throws -> Int? {
    let text = String(decoding: try Data(contentsOf: progress), as: UTF8.self)
    return text.split(separator: "\n").compactMap { Int($0) }.last
  }

  @Test("a member killed mid-write loses no acknowledged write", .timeLimit(.minutes(3)))
  func killedMidWriteLosesNothing() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "crash-recovery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let data = root.appending(path: "data")
    let replication = root.appending(path: "replication")
    let writer = try Self.writer()

    var next = 0
    // Writes in flight at a kill that never became durable: never
    // acknowledged, so allowed to be absent.
    var unacknowledged: Set<Int> = []
    for round in 0..<4 {
      let progress = root.appending(path: "progress-\(round)")
      let process = Process()
      process.executableURL = writer
      process.arguments = [data.path, replication.path, progress.path, "\(next)"]
      try process.run()
      // Kill it at a different point each round, several compactions in.
      let target = next + 300 + round * 137
      let clock = ContinuousClock()
      let deadline = clock.now + .seconds(60)
      while clock.now < deadline {
        if FileManager.default.fileExists(atPath: progress.path),
          let last = try Self.acknowledged(progress), last >= target
        {
          break
        }
        try await Task.sleep(for: .milliseconds(Int.random(in: 1...5)))
      }
      kill(process.processIdentifier, SIGKILL)
      // Polled, not waitUntilExit(): that waits on a run loop the test's
      // thread does not run, and never returned.
      while process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
      #expect(process.terminationReason == .uncaughtSignal, "round \(round): the writer ended on its own")
      let last = try #require(try Self.acknowledged(progress), "round \(round): nothing was acknowledged")
      #expect(last >= target, "round \(round): the writer stalled at \(last)")

      // Reopen as the next process would, and check every acknowledged write.
      let database = try Database(directory: data)
      let node = try ReplicationNode(
        group: group, database: database, replicationDirectory: replication,
        logRetention: ReplicationLogRetention(retainedAppliedEntries: 16, compactionStep: 32))
      try await node.start()
      #expect(await node.status().role == .leader)
      let pairs = Dictionary(
        try await database.allPairs().map { (String(decoding: $0.key, as: UTF8.self), String(decoding: $0.value, as: UTF8.self)) },
        uniquingKeysWith: { first, _ in first })
      var missing: [Int] = []
      for index in 0...last where !unacknowledged.contains(index) {
        let key = String(format: "key-%08d", index)
        let pair = String(format: "pair-%08d", index)
        if pairs[key] != "value-\(index)" || pairs[pair] != "pair-\(index)" { missing.append(index) }
      }
      #expect(missing.isEmpty, "round \(round): acknowledged writes lost: \(missing.prefix(20))")
      // A write in flight at the kill is either whole or absent.
      let inFlight = last + 1
      #expect(
        (pairs[String(format: "key-%08d", inFlight)] == nil) == (pairs[String(format: "pair-%08d", inFlight)] == nil),
        "round \(round): write \(inFlight) was half applied")

      // It takes new writes, and the next round continues after the last one.
      var batch = WriteBatch()
      batch.put(Array("after-\(round)".utf8), for: Array("after-\(round)".utf8))
      guard case .appended = try await node.submit(batch) else {
        Issue.record("round \(round): the restarted leader refused a write")
        return
      }
      try await node.close()
      try await database.close()
      if pairs[String(format: "key-%08d", inFlight)] == nil { unacknowledged.insert(inFlight) }
      next = last + 2
    }
  }
}
