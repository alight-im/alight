import CairnAPIExternalFramework
import CairnExternalFramework
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A deterministic in-memory `/api/vcs` for client benchmarks. It answers
/// the snapshot requests a status scan or a sync makes: `/files` (whole or
/// paged) at the newest sequence, and `/changes` from sequence 1 to it.
/// Blob bytes are empty unless the benchmark case seeds them.
actor BenchApi: WorkspaceApi {
  let items: [SnapshotFile]
  let changes: [SnapshotFile]
  let newest: UInt64
  let blobs: [String: Data]
  let changedFilesByDirectory: [String: [SnapshotFile]]
  let treeListings: [String: [ViewEntry]]
  /// Tree ids the base `/tree` listings report for direct child folders.
  let directoryTreeIds: [String: String]
  let packLatencyNanoseconds: UInt64
  /// How many unrelated requests crowd the lost creation's recovery scan.
  let recoveryCreations: Int
  /// How many `/files` requests and rows were answered: the server work a
  /// scan or sync costs.
  private(set) var filesRequestsServed = 0
  private(set) var filesRowsServed = 0
  /// How many individual blob requests readers made.
  private(set) var blobRequestsServed = 0
  /// How many blob pack requests a prefetch made.
  private(set) var packRequestsServed = 0
  /// How many folder listings a scan or sync asked for. Status must scale
  /// through immutable file snapshots, not one of these per directory.
  private(set) var treeRequestsServed = 0
  private var dropCreationAnswer: Bool
  private var changesetSummaries: [UInt64: JSONValue] = [:]
  private var changesetRevisions: [UInt64: [JSONValue]] = [:]

  init(
    items: [SnapshotFile], changes: [SnapshotFile] = [], newest: UInt64 = 1,
    blobs: [String: Data] = [:], treeListings: [String: [ViewEntry]] = [:],
    directoryTreeIds: [String: String] = [:], packLatencyNanoseconds: UInt64 = 1_000_000,
    recoveryCreations: Int = 0
  ) {
    self.items = items
    self.changes = changes
    self.newest = newest
    self.blobs = blobs
    changedFilesByDirectory = Dictionary(grouping: changes) { file in
      file.path.split(separator: "/").dropLast().joined(separator: "/")
    }
    self.treeListings = treeListings
    self.directoryTreeIds = directoryTreeIds
    self.packLatencyNanoseconds = packLatencyNanoseconds
    self.recoveryCreations = recoveryCreations
    dropCreationAnswer = recoveryCreations > 0
    if recoveryCreations > 0 {
      // A real repository already has requests before this push. Their
      // newest id is the recovery scan's floor, so unrelated history older
      // than the POST is never read.
      changesetSummaries[1000] = .object([
        "id": .number(1000), "title": .string("already open before the push"),
        "description": .string(""), "parent": .null, "state": .string("open"),
        "createdAt": .number(Date().timeIntervalSince1970 - 60),
      ])
    }
  }

  private func row(_ item: SnapshotFile) -> JSONValue {
    .object([
      "path": .string(item.path),
      "blob": .string(item.blob),
      "executable": .bool(item.executable),
      "size": item.size.map { .number(Double($0)) } ?? .null,
    ])
  }

  private func query(_ path: String, _ name: String) -> String? {
    URLComponents(string: "http://bench\(path)")?.queryItems?.first { $0.name == name }?.value
  }

  func get(_ path: String) async throws -> JSONValue {
    if path.contains("/changesets?") {
      let limit = query(path, "limit").flatMap(Int.init) ?? 500
      let before = query(path, "before").flatMap(UInt64.init)
      let newestFirst = changesetSummaries.keys.sorted(by: >).filter { id in
        before.map { id < $0 } ?? true
      }
      let page = newestFirst.prefix(limit)
      return .object([
        "items": .array(page.compactMap { changesetSummaries[$0] }),
        "next": page.last.map { .number(Double($0)) } ?? .null,
      ])
    }
    if path.contains("/changesets/"),
      let idText = path.components(separatedBy: "/changesets/").last?.split(separator: "/").first,
      let id = UInt64(idText),
      let summaryValue = changesetSummaries[id],
      case .object(let summary) = summaryValue
    {
      return .object([
        "changeset": .object(summary),
        "revisions": .array(changesetRevisions[id] ?? []),
      ])
    }
    if path.contains("/files") {
      // As on the server, `path` walks a directory; naming a file itself
      // answers empty and the client falls back to its parent.
      let root = query(path, "path") ?? ""
      let visible = root.isEmpty
        ? items
        : items.filter { $0.path.hasPrefix(root + "/") }
      var page = visible[...]
      var next: JSONValue = .null
      if let limit = query(path, "limit").flatMap(Int.init) {
        if let after = query(path, "after"), let index = visible.firstIndex(where: { $0.path > after }) {
          page = visible[index...]
        } else if query(path, "after") != nil {
          page = []
        }
        page = page.prefix(limit)
        if page.endIndex < visible.endIndex, let last = page.last { next = .string(last.path) }
      }
      filesRequestsServed += 1
      filesRowsServed += page.count
      return .object(["items": .array(page.map(row)), "next": next])
    }
    if path.contains("/changes") {
      return .object([
        "items": .array(changes.map { change in
          .object([
            "path": .string(change.path), "before": .null, "after": .string(change.blob),
            "executable": .bool(change.executable), "link": .bool(false),
            "size": change.size.map { .number(Double($0)) } ?? .null,
          ])
        })
      ])
    }
    if path.contains("/trees/"), let id = path.components(separatedBy: "/trees/").last {
      guard let entries = treeListings[id] else { throw ClientError("not found: tree") }
      filesRowsServed += entries.count
      return .object(["entries": .array(entries.map { entry in
        .object([
          "name": .string(entry.name),
          "kind": .string(entry.kind),
          "id": .string(entry.id),
          "executable": .bool(entry.executable),
          "size": entry.size.map { .number(Double($0)) } ?? .null,
        ])
      })])
    }
    if path.contains("/tree") {
      treeRequestsServed += 1
      let directory = query(path, "path") ?? ""
      let files = query(path, "at") == String(newest) ? changedFilesByDirectory[directory] ?? [] : []
      var entries: [JSONValue] = files.map { file in
        .object([
          "name": .string(String(file.path.split(separator: "/").last ?? "")),
          "kind": .string("file"), "id": .string(file.blob),
          "executable": .bool(file.executable), "size": file.size.map { .number(Double($0)) } ?? .null,
        ])
      }
      let prefix = directory.isEmpty ? "" : directory + "/"
      for (path, id) in directoryTreeIds where path != directory && path.hasPrefix(prefix) {
        let rest = path.dropFirst(prefix.count)
        guard !rest.isEmpty, !rest.contains("/") else { continue }
        entries.append(.object([
          "name": .string(String(rest)), "kind": .string("dir"), "id": .string(id),
        ]))
      }
      return .object(["entries": .array(entries)])
    }
    return .null
  }

  func post(_ path: String, body: JSONValue) async throws -> JSONValue {
    if path.hasSuffix("/changesets"), dropCreationAnswer {
      dropCreationAnswer = false
      let createdAt = Date().timeIntervalSince1970
      let recoveredId: UInt64 = 1001
      changesetRevisions[recoveredId] = [
        .object([
          "number": .number(1),
          "base": body["base"] ?? .null,
          "kind": .string("push"),
          "parentRevision": body["parentRevision"] ?? .null,
          "ops": body["ops"] ?? .array([]),
        ])
      ]
      changesetSummaries[recoveredId] = .object([
        "id": .number(Double(recoveredId)),
        "title": body["title"] ?? .null,
        "description": body["description"] ?? .null,
        "parent": body["parent"] ?? .null,
        "state": .string("open"),
        "createdAt": .number(createdAt),
      ])
      // Other clients keep creating requests while this client notices the
      // dropped answer. The recovery scan has to pass those newer rows before
      // it reaches the one this POST created.
      for index in 0..<recoveryCreations {
        let id = UInt64(index + 1002)
        changesetSummaries[id] = .object([
          "id": .number(Double(id)),
          "title": .string("unrelated request \(id)"),
          "description": .string(""),
          "parent": .null,
          "state": .string("open"),
          "createdAt": .number(createdAt),
        ])
      }
      throw URLError(.networkConnectionLost)
    }
    return .null
  }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data {
    blobRequestsServed += 1
    guard let bytes = blobs[id] else { throw ClientError("no blob \(id)") }
    return bytes
  }
  func blobsPack(_ ids: [String]) async throws -> [Data]? {
    packRequestsServed += 1
    if packLatencyNanoseconds > 0 {
      try await Task.sleep(nanoseconds: packLatencyNanoseconds)
    }
    return try ids.map { id in
      guard let bytes = blobs[id] else { throw ClientError("no blob \(id)") }
      return bytes
    }
  }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { newest }
}

/// An in-memory transport that is down for every first concurrent read and
/// answers health only once all of those first failures are in. It makes the
/// transport-recovery benchmark measure the recovery of a whole fleet of
/// waiters rather than whichever read happened to start first.
actor RecoveryBenchTransport: ClientTransport {
  let waiters: Int
  private var serving = false
  private var failedAPIRequests = 0
  private(set) var healthRequests = 0
  /// The first and last API request the recovery wave arrived with, so the
  /// benchmark can report how spread out the wave was rather than only how
  /// long recovery took end to end.
  private var firstServedAt: ContinuousClock.Instant?
  private var lastServedAt: ContinuousClock.Instant?

  init(waiters: Int) {
    self.waiters = waiters
  }

  /// Nanoseconds between the recovery wave's first and last API request.
  var recoverySpreadNanoseconds: Int64 {
    guard let firstServedAt, let lastServedAt else { return 0 }
    let spread = firstServedAt.duration(to: lastServedAt)
    return spread.components.seconds * 1_000_000_000
      + spread.components.attoseconds / 1_000_000_000
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url ?? URL(filePath: "/")
    guard let response = HTTPURLResponse(
      url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a benchmark response") }
    if url.path.hasSuffix("/api/health") {
      healthRequests += 1
      while failedAPIRequests < waiters {
        try? await Task.sleep(for: .milliseconds(1))
      }
      serving = true
      return (Data(#"{"ok":true}"#.utf8), response)
    }
    guard serving else {
      failedAPIRequests += 1
      throw URLError(.cannotConnectToHost)
    }
    let now = ContinuousClock.now
    if firstServedAt == nil { firstServedAt = now }
    lastServedAt = now
    return (Data("{}".utf8), response)
  }
}

/// One server outage watched by many independent clients. Each client has
/// its own health monitor, as separate fleet processes do; the transport
/// records when health probes and retried API requests cross the recovery
/// instant so the benchmark measures how wide the fleet wave is.
actor FleetRecoveryBenchTransport: ClientTransport {
  private let clock = ContinuousClock()
  private let recoveringAfter: Duration
  private let waiters: Int
  private var failedAPIRequests = 0
  private var servingAt: ContinuousClock.Instant?
  private(set) var healthRequests = 0
  private var firstHealthAt: ContinuousClock.Instant?
  private var lastHealthAt: ContinuousClock.Instant?
  private var firstServedAt: ContinuousClock.Instant?
  private var lastServedAt: ContinuousClock.Instant?

  init(waiters: Int, recoveringAfter: Duration) {
    self.waiters = waiters
    self.recoveringAfter = recoveringAfter
  }

  var recoverySpreadNanoseconds: Int64 {
    nanoseconds(from: firstServedAt, to: lastServedAt)
  }

  var healthRecoverySpreadNanoseconds: Int64 {
    nanoseconds(from: firstHealthAt, to: lastHealthAt)
  }

  private func nanoseconds(
    from first: ContinuousClock.Instant?, to last: ContinuousClock.Instant?
  ) -> Int64 {
    guard let first, let last else { return 0 }
    let spread = first.duration(to: last)
    return spread.components.seconds * 1_000_000_000
      + spread.components.attoseconds / 1_000_000_000
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url ?? URL(filePath: "/")
    guard let response = HTTPURLResponse(
      url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw ClientError("could not build a benchmark response") }
    let now = clock.now
    let health = url.path.hasSuffix("/api/health")
    if health { healthRequests += 1 }
    if !health, servingAt == nil {
      failedAPIRequests += 1
      if failedAPIRequests >= waiters {
        servingAt = now + recoveringAfter
      }
    }
    guard let servingAt, now >= servingAt else { throw URLError(.cannotConnectToHost) }
    if health {
      if firstHealthAt == nil { firstHealthAt = now }
      lastHealthAt = now
      return (Data(#"{"ok":true}"#.utf8), response)
    }
    if firstServedAt == nil { firstServedAt = now }
    lastServedAt = now
    return (Data("{}".utf8), response)
  }
}

/// A transport that must never be used by a credential-maintenance pass whose
/// token is comfortably inside its lifetime: any request is a benchmark bug.
private actor CredentialBenchTransport: ClientTransport {
  private(set) var requests = 0

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests += 1
    throw ClientError("credential maintenance unexpectedly made a request")
  }
}

/// A constant-time account and credential-mint route for concurrent token
/// logins. Its mint count is the server work the machine-wide login protocol
/// is required to keep constant however many copies of one login arrive.
private actor TokenLoginBenchTransport: ClientTransport {
  private(set) var mintRequests = 0

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url,
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else {
      throw ClientError("could not build a token login benchmark response")
    }
    if url.path == "/api/auth/cli-token" {
      mintRequests += 1
      return (Data(#"{"token":"cairn_cli_bench","expiresInDays":90}"#.utf8), response)
    }
    return (Data(#"{"username":"bench"}"#.utf8), response)
  }
}

/// A credential-rotation route that always fails. Every later maintenance
/// pass, even one in a fresh client, must use the machine-wide backoff in the
/// config instead of adding another request.
private actor FailingCredentialRefreshTransport: ClientTransport {
  private(set) var requests = 0

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    requests += 1
    guard let url = request.url,
      let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)
    else {
      throw ClientError("could not build a credential benchmark response")
    }
    return (Data("{}".utf8), response)
  }
}

/// Registration concurrency observed by the daemon-restore benchmark. The
/// delay stands for a kernel projection registration; the exact projection
/// is irrelevant to the scheduler being measured.
private actor RestoreRegistrations {
  var active = 0
  private(set) var mostActive = 0
  private(set) var attempts = 0

  func begin() {
    attempts += 1
    active += 1
    mostActive = max(mostActive, active)
  }

  func end() {
    active -= 1
  }
}

/// A backing projection whose registration takes a controlled amount of
/// time, so restoring dozens of workspaces measures the daemon's reconnect
/// scheduling rather than the test machine's kernel services.
private struct RestoreBenchPlatform: WorkspacePlatform {
  let backing: BackingPlatform
  let registrations: RestoreRegistrations
  let delayNanoseconds: UInt64

  func register(root: URL, id: String) async throws -> URL? {
    await registrations.begin()
    do {
      try await Task.sleep(nanoseconds: delayNanoseconds)
      let answer = try await backing.register(root: root, id: id)
      await registrations.end()
      return answer
    } catch {
      await registrations.end()
      throw error
    }
  }

  func userVisibleRoot(root: URL, id: String) async throws -> URL {
    try await backing.userVisibleRoot(root: root, id: id)
  }

  func unregister(root: URL, id: String, files: URL?) async throws {
    try await backing.unregister(root: root, id: id, files: files)
  }

  func createPlaceholders(in directory: URL, entries: [ViewEntry]) async throws {
    try await backing.createPlaceholders(in: directory, entries: entries)
  }

  func fillDirectory(_ directory: URL, entries: [ViewEntry]) async throws {
    try await backing.fillDirectory(directory, entries: entries)
  }

  func updateFile(
    at file: URL, path: String, entry: ViewEntry,
    fetch: @Sendable () async throws -> Data
  ) async throws {
    try await backing.updateFile(at: file, path: path, entry: entry, fetch: fetch)
  }

  func changed(workspace: Workspace) async {
    await backing.changed(workspace: workspace)
  }

  func isDehydrated(file: URL, metadata: FileStat) -> Bool {
    backing.isDehydrated(file: file, metadata: metadata)
  }
}

/// A File Provider migration running beside control-plane pings. The count
/// and longest ping are the benchmark's evidence: a migration that holds the
/// daemon actor through a large tree walk answers no ping until it is over.
private actor ProviderMigrationBenchProgress {
  private(set) var finished = false
  private(set) var longestPingNanoseconds: UInt64 = 0

  func finish() {
    finished = true
  }

  func recordPing(nanoseconds: UInt64) {
    longestPingNanoseconds = max(longestPingNanoseconds, nanoseconds)
  }
}

/// One upkeep check held open until the benchmark has measured whether the
/// other workspaces still finish behind it.
private actor UpkeepBenchGate {
  private var held = false
  private var released = false

  /// The first check to start is the wedge, whichever workspace the restore
  /// wave happened to put first in the live registry.
  func holdFirst() -> Bool {
    guard !held else { return false }
    held = true
    return true
  }

  func wait() async {
    while !released {
      try? await Task.sleep(for: .milliseconds(1))
    }
  }

  func release() {
    released = true
  }
}

private actor UpkeepBenchCompletions {
  private(set) var count = 0
  private(set) var ids: Set<String> = []

  func record(_ id: String) {
    count += 1
    ids.insert(id)
  }

  func uniqueCount() -> Int {
    ids.count
  }
}

struct BenchOptions {
  var files = 10_000
  var fileBytes = 64
  var workspaces = 60
  var repeats = 3
  var keep = false
  var useExisting = false
  var cases: Set<String> = [
    "status-cold", "status-warm", "status-warm-restart", "status-path", "diff-warm",
    "credential-maintenance", "credential-refresh-backoff", "config-save", "token-login",
  ]
  var label = "run"
  var root = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-bench-\(UUID().uuidString)", isDirectory: true)
}

struct ResourceSample {
  var userMicros: Int64 = 0
  var systemMicros: Int64 = 0
  var maxrssBytes: UInt64 = 0
  var rssBytes: UInt64 = 0

  static func now() -> ResourceSample {
    var usage = rusage()
    #if os(Linux)
      getrusage(RUSAGE_SELF.rawValue, &usage)
    #else
      getrusage(RUSAGE_SELF, &usage)
    #endif
    let userMicros = Int64(usage.ru_utime.tv_sec) * 1_000_000 + Int64(usage.ru_utime.tv_usec)
    let systemMicros = Int64(usage.ru_stime.tv_sec) * 1_000_000 + Int64(usage.ru_stime.tv_usec)
    #if os(Linux)
      let multiplier: UInt64 = 1024
    #else
      let multiplier: UInt64 = 1
    #endif
    return ResourceSample(
      userMicros: userMicros,
      systemMicros: systemMicros,
      maxrssBytes: UInt64(max(0, usage.ru_maxrss)) * multiplier,
      rssBytes: currentResidentBytes())
  }

  static func currentResidentBytes() -> UInt64 {
    #if os(Linux)
      guard let text = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else {
        return 0
      }
      for line in text.split(separator: "\n") where line.hasPrefix("VmRSS:") {
        let digits = line.dropFirst("VmRSS:".count).filter { $0.isNumber }
        return UInt64(String(digits)).map { $0 * 1024 } ?? 0
      }
    #endif
    return 0
  }

  func since(_ start: ResourceSample) -> ResourceSample {
    ResourceSample(
      userMicros: userMicros - start.userMicros,
      systemMicros: systemMicros - start.systemMicros,
      maxrssBytes: maxrssBytes,
      rssBytes: rssBytes)
  }
}

func usage() -> Never {
  FileHandle.standardError.write(Data("""
  usage: cairn-bench [--files N] [--file-bytes N] [--repeats N] [--root DIR] [--label TEXT] [--keep]
         cairn-bench machine-cache --help   (fifty mounts: disk use and eviction at scale)

  Writes one JSON object per benchmark case to stdout. Cases:
    status-cold           first scan, hashes every file
    status-warm           next scan in the same process, metadata cache hot
    status-warm-restart   new Workspace over the persisted caches
    status-path           cold leaf scan beside a persisted whole-workspace hash index
    status-fleet          --workspaces cold status scans of --files files together
    status-shared         --workspaces concurrent statuses of one cold workspace
    diff-warm             clean diff after the metadata cache is hot
    sync-snapshot         the file list at a sequence 20 landings past the base
    snapshot-concurrent   thirty-two workspaces fetching one uncached snapshot together
    snapshot-cache-scale  sixty-four distinct immutable answers against the daemon memory bound
    blob-concurrent       thirty-two readers fetching one uncached blob together
    sync-apply            apply and commit --files incoming files with the undo log enabled
    sync-theirs           accept main for --files conflicting binary additions
    fetch-prefetch        packed cache prefetch of every file's blob
    fetch-prefetch-overlap  two overlapping prefetches share immutable pack downloads
    push-recovery         reconcile a lost creation answer past --files newer
                          unrelated requests
    diff-pathological     diff a --files-line file rewritten with unrelated lines
    output-size           iterative measurement of a generated-output tree
    output-remove         iterative removal of a generated-output tree
    backing-rename-placeholders  a dataless tree of --files placeholders renamed without downloading it
    status-unfilled-tree     scan a moved unfilled tree of --files placeholders
                             without downloading their blobs
    status-unfilled-replace  scan one unfilled tree copied over another at scale
    inode-renames         2,000 build-output renames with --files paths already
                          numbered (the file system's path ↔ inode map)
    directory-version     fingerprint one directory enumeration of --files
                          entries for its file-system verifier
    mount-unlink-forget   --files create/unlink/forget lifecycles through the
                          file-system backing (removed contents die with the
                          last kernel reference)
    transport-recovery    --files concurrent reads recovering together;
                          `changes` is the number of shared health probes
    transport-fleet-recovery  --files independent clients recovering from one
                          outage; `changes` is their health-probe count and
                          spread lines report probe and API wave width
    daemon-restore        --workspaces saved workspaces reconnecting together;
                          registration concurrency and elapsed restore time
    daemon-duplicate-restore  --workspaces duplicated workspace registrations
                          resolving to one stable reconnect each
    daemon-upkeep         --workspaces upkeep checks with the first held open;
                          elapsed until every other workspace finishes
    provider-migration    --files backing files moving out of File Provider;
                          `changes` is how many control pings answered meanwhile
    credential-maintenance  --files daemon maintenance checks against an unchanged,
                          unexpired credential (one config stat each, no request)
    credential-refresh-backoff  --files fresh-client maintenance checks after a
                          failed rotation (one machine-wide backoff, no requests)
    config-save             --files saves of an unchanged credential config
                          (no replacement after the first)
    token-login             --workspaces concurrent copies of one login
                          (one credential mint across every repeat)

  """.utf8))
  exit(2)
}

func parseOptions() -> BenchOptions {
  var options = BenchOptions()
  var arguments = CommandLine.arguments.dropFirst()
  while let argument = arguments.popFirst() {
    func value() -> String {
      guard let value = arguments.popFirst() else { usage() }
      return value
    }
    switch argument {
    case "--files": options.files = Int(value()) ?? -1
    case "--file-bytes": options.fileBytes = Int(value()) ?? -1
    case "--workspaces": options.workspaces = Int(value()) ?? -1
    case "--repeats": options.repeats = Int(value()) ?? -1
    case "--root": options.root = URL(fileURLWithPath: value(), isDirectory: true)
    case "--label": options.label = value()
    case "--keep": options.keep = true
    case "--use-existing": options.useExisting = true
    case "--cases": options.cases = Set(value().split(separator: ",").map(String.init))
    case "--help", "-h": usage()
    default: usage()
    }
  }
  guard options.files >= 0, options.fileBytes >= 0, options.workspaces >= 0,
    options.repeats >= 1
  else { usage() }
  return options
}

func repositoryPath(for index: Int) -> String {
  let digits = String(format: "%06d", index)
  let top = digits.prefix(2)
  let middle = digits.dropFirst(2).prefix(2)
  return "d\(top)/d\(middle)/file-\(digits).txt"
}

func fileContents(index: Int, count: Int) -> Data {
  var bytes = Data()
  bytes.reserveCapacity(count)
  var state = UInt32(truncatingIfNeeded: index &* 1_103_515_245 &+ 12_345)
  while bytes.count < count {
    state = state &* 1_664_525 &+ 1_013_904_223
    withUnsafeBytes(of: state.bigEndian) { bytes.append(contentsOf: $0) }
  }
  return Data(bytes.prefix(count))
}


func writeBenchmarkFile(_ bytes: Data, at url: URL) throws {
  guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
    throw ClientError("create \(url.path(percentEncoded: false))")
  }
  let handle = try FileHandle(forWritingTo: url)
  do {
    try handle.write(contentsOf: bytes)
    try handle.close()
  } catch {
    try? handle.close()
    throw error
  }
}

func writeTree(root: URL, files: Int, fileBytes: Int) async throws -> [SnapshotFile] {
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  if files == 0 { return [] }
  let workerCount = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount, files))
  return try await withThrowingTaskGroup(of: [SnapshotFile].self) { group in
    var items: [SnapshotFile] = []
    items.reserveCapacity(files)
    let batchSize = 100
    let batchCount = (files + batchSize - 1) / batchSize
    var next = 0
    var running = 0
    while next < batchCount || running > 0 {
      while running < workerCount && next < batchCount {
        let batch = next
        next += 1
        running += 1
        group.addTask {
          var batchItems: [SnapshotFile] = []
          let start = batch * batchSize
          for index in start..<min(start + batchSize, files) {
            let path = repositoryPath(for: index)
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
              at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = fileContents(index: index, count: fileBytes)
            try writeBenchmarkFile(bytes, at: url)
            batchItems.append(
              SnapshotFile(
                path: path, blob: blobId(of: bytes), executable: false,
                size: UInt64(bytes.count)))
          }
          return batchItems
        }
      }
      guard running > 0, let batchItems = try await group.next() else { break }
      running -= 1
      items.append(contentsOf: batchItems)
    }
    items.sort { $0.path < $1.path }
    return items
  }
}

/// One sparse backing placeholder for the rename benchmark. Production
/// placeholders are made inside `CairnExternalFramework`; the benchmark
/// reproduces the same on-disk shape without exporting that implementation
/// detail as public API only for measurement.
func writeBenchSparsePlaceholder(_ file: URL, blob: String, size: Int) throws {
  try FileManager.default.createDirectory(
    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data().write(to: file)
  let handle = try FileHandle(forWritingTo: file)
  try handle.truncate(atOffset: UInt64(size))
  try handle.close()
  let result = file.path(percentEncoded: false).withCString { path in
    blob.withCString { marker in
      #if canImport(Darwin)
        setxattr(path, BackingAttributes.blob, marker, blob.utf8.count, 0, 0)
      #elseif canImport(Glibc)
        setxattr(path, BackingAttributes.blob, marker, blob.utf8.count, 0)
      #else
        -1
      #endif
    }
  }
  guard result == 0 else {
    throw ClientError("mark benchmark placeholder \(file.lastPathComponent)")
  }
}

/// One physically empty backing directory whose xattr names immutable tree
/// content, matching the projection's unfilled-directory shape.
func writeBenchUnfilledDirectory(_ directory: URL, treeId: String) throws {
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let result = directory.path(percentEncoded: false).withCString { path in
    treeId.withCString { marker in
      #if canImport(Darwin)
        setxattr(path, BackingAttributes.unfilled, marker, treeId.utf8.count, 0, 0)
      #elseif canImport(Glibc)
        setxattr(path, BackingAttributes.unfilled, marker, treeId.utf8.count, 0)
      #else
        -1
      #endif
    }
  }
  guard result == 0 else {
    throw ClientError("mark benchmark unfilled directory \(directory.lastPathComponent)")
  }
}

private func benchJoin(_ parent: String, _ name: String) -> String {
  parent.isEmpty ? name : parent + "/" + name
}

/// Immutable folder listings mirroring one flat `/files` snapshot. Ids are
/// opaque to the client, so content-hash-shaped test ids are sufficient.
func benchTreeId(for directory: String) -> String {
  blobId(of: Data(("tree:" + directory).utf8))
}

func benchTreeListings(_ items: [SnapshotFile]) -> (root: String, listings: [String: [ViewEntry]], ids: [String: String]) {
  func id(for directory: String) -> String {
    benchTreeId(for: directory)
  }
  var childDirectories: [String: Set<String>] = [:]
  var childFiles: [String: [SnapshotFile]] = [:]
  var directories: Set<String> = [""]
  for item in items {
    let parts = item.path.split(separator: "/").map(String.init)
    var parent = ""
    for component in parts.dropLast() {
      childDirectories[parent, default: []].insert(component)
      parent = benchJoin(parent, component)
      directories.insert(parent)
    }
    childFiles[parent, default: []].append(item)
  }
  var listings: [String: [ViewEntry]] = [:]
  for directory in directories {
    var entries = (childDirectories[directory] ?? []).sorted().map { name in
      ViewEntry(name: name, kind: "dir", id: id(for: benchJoin(directory, name)))
    }
    entries.append(contentsOf: (childFiles[directory] ?? []).sorted { $0.path < $1.path }.map { file in
      ViewEntry(
        name: String(file.path.split(separator: "/").last ?? ""), kind: "file", id: file.blob,
        executable: file.executable, size: file.size)
    })
    listings[id(for: directory)] = entries
  }
  return (
    root: id(for: ""), listings: listings,
    ids: Dictionary(uniqueKeysWithValues: directories.map { ($0, id(for: $0)) }))
}

func makeWorkspace(
  root: URL, home: URL, api: BenchApi, id: String, full: Bool = true
) -> Workspace {
  Workspace(
    api: api,
    cache: BlobCache(directory: home.appendingPathComponent("blobs", isDirectory: true)),
    state: WorkspaceState(
      id: id, repo: "bench", root: root.path(percentEncoded: false), base: 1,
      populated: [""], full: full),
    store: LocalStore(home: home))
}

func jsonEscape(_ text: String) -> String {
  var out = ""
  for scalar in text.unicodeScalars {
    switch scalar {
    case "\"": out += "\\\""
    case "\\": out += "\\\\"
    case "\n": out += "\\n"
    case "\r": out += "\\r"
    case "\t": out += "\\t"
    default: out.unicodeScalars.append(scalar)
    }
  }
  return out
}

func emit(
  label: String, caseName: String, files: Int, fileBytes: Int,
  elapsedNanoseconds: UInt64, resources: ResourceSample, changes: Int, repeatIndex: Int
) {
  let milliseconds = Double(elapsedNanoseconds) / 1_000_000
  let throughput = elapsedNanoseconds == 0
    ? 0
    : Double(files) / (Double(elapsedNanoseconds) / 1_000_000_000)
  print("""
  {"label":"\(jsonEscape(label))","case":"\(caseName)","files":\(files),"fileBytes":\(fileBytes),"repeat":\(repeatIndex),"elapsedMs":\(milliseconds),"filesPerSecond":\(throughput),"userMs":\(Double(resources.userMicros) / 1000),"systemMs":\(Double(resources.systemMicros) / 1000),"maxrssBytes":\(resources.maxrssBytes),"rssBytes":\(resources.rssBytes),"changes":\(changes)}
  """)
}

func measure<T>(
  label: String, caseName: String, files: Int, fileBytes: Int, repeatIndex: Int,
  changes: (T) -> Int,
  _ body: () async throws -> T
) async rethrows -> T {
  let clock = ContinuousClock()
  let startResources = ResourceSample.now()
  let start = clock.now
  let result = try await body()
  let elapsed = start.duration(to: clock.now)
  let endResources = ResourceSample.now().since(startResources)
  emit(
    label: label, caseName: caseName, files: files, fileBytes: fileBytes,
    elapsedNanoseconds: UInt64(elapsed.components.seconds) * 1_000_000_000
      + UInt64(elapsed.components.attoseconds / 1_000_000_000),
    resources: endResources, changes: changes(result), repeatIndex: repeatIndex)
  return result
}

if CommandLine.arguments.dropFirst().first == "machine-cache" {
  do {
    try await runMachineCacheBench(CommandLine.arguments.dropFirst(2))
    exit(0)
  } catch {
    FileHandle.standardError.write(Data("cairn-bench machine-cache: \(error)\n".utf8))
    exit(1)
  }
}

let options = parseOptions()
let root = options.root.appendingPathComponent("tree", isDirectory: true)
let home = options.root.appendingPathComponent("home", isDirectory: true)
do {
  if !options.useExisting {
    try? FileManager.default.removeItem(at: options.root)
  }
  let needsSeededTree = !options.cases.isDisjoint(with: [
    "snapshot-load", "status-cold", "status-warm", "status-warm-restart", "status-path",
    "status-fleet", "status-shared", "diff-warm", "sync-snapshot", "snapshot-concurrent",
    "fetch-prefetch", "fetch-prefetch-overlap", "status-unfilled-tree", "status-unfilled-replace",
  ])
  if !options.useExisting, needsSeededTree {
    let written = try await writeTree(root: root, files: options.files, fileBytes: options.fileBytes)
    // Seed the immutable base snapshot before measurement and drop the
    // generator's copy. The benchmark is for the client; keeping a second
    // in-memory server-side tree in the same process would otherwise dominate
    // every RSS measurement.
    let store = LocalStore(home: home)
    try store.saveSnapshot(
      SnapshotDocument(sequence: 1, items: written), repo: "bench", sequence: 1, prefix: "")
    let pathspecRoot = options.files == 0 ? "" : repositoryPath(for: min(options.files - 1, max(0, options.files / 2))).split(separator: "/").dropLast().joined(separator: "/")
    if !pathspecRoot.isEmpty {
      let partial = written.filter { $0.path == pathspecRoot || $0.path.hasPrefix(pathspecRoot + "/") }
      try store.saveSnapshot(
        SnapshotDocument(sequence: 1, items: partial), repo: "bench", sequence: 1,
        prefix: pathspecRoot)
    }
  }
  let api = BenchApi(items: [])
  let workspace = makeWorkspace(root: root, home: home, api: api, id: "bench")

  if options.cases.contains("sync-theirs") {
    let remote = Data([0, 1]) + fileContents(index: 0, count: options.fileBytes)
    let local = Data([0, 2]) + remote.dropFirst(2)
    let blob = blobId(of: remote)
    let files = (0..<options.files).map {
      SnapshotFile(path: "asset-\($0)", blob: blob, executable: false, size: UInt64(remote.count))
    }
    let incoming = BenchApi(items: [], changes: files, newest: 2, blobs: [blob: remote])
    for index in 0..<options.repeats {
      let folder = options.root.appendingPathComponent("theirs-\(index)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      for file in files { try local.write(to: folder.appendingPathComponent(file.path)) }
      let workspace = makeWorkspace(root: folder, home: home, api: incoming, id: "theirs-\(index)")
      let result = try await measure(
        label: options.label, caseName: "sync-theirs", files: files.count,
        fileBytes: remote.count, repeatIndex: index, changes: { $0["resolved"]?.array?.count ?? 0 }
      ) {
        try await workspace.sync(takeTheirs: true)
      }
      guard result["resolved"]?.array?.count == files.count, result["conflicts"]?.array?.isEmpty == true
      else { throw ClientError("sync-theirs did not resolve every conflicting addition") }
    }
  }

  if options.cases.contains("sync-apply") {
    let payload = fileContents(index: 0, count: options.fileBytes)
    let blob = blobId(of: payload)
    let additions = (0..<options.files).map { index in
      SnapshotFile(
        path: "d\(index / 100)/file-\(index).txt", blob: blob, executable: false,
        size: UInt64(payload.count))
    }
    let syncApi = BenchApi(items: additions, changes: additions, newest: 2, blobs: [blob: payload])
    for repeatIndex in 0..<options.repeats {
      let syncRoot = options.root.appendingPathComponent("sync-\(repeatIndex)", isDirectory: true)
      try FileManager.default.createDirectory(at: syncRoot, withIntermediateDirectories: true)
      let synced = makeWorkspace(root: syncRoot, home: home, api: syncApi, id: "apply-\(repeatIndex)")
      _ = try await measure(
        label: options.label, caseName: "sync-apply", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { Int($0["updated"]?.unsignedInteger ?? 0) }
      ) {
        try await synced.sync()
      }
    }
  }

  if options.cases.contains("snapshot-load") {
    _ = try await measure(
      label: options.label, caseName: "snapshot-load", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: 0,
      changes: { snapshot in snapshot.count }
    ) {
      try await workspace.view.snapshot(api: api, at: 1)
    }
  }
  if options.cases.contains("status-cold") {
    let treeRequestsBefore = await api.treeRequestsServed
    _ = try await measure(
      label: options.label, caseName: "status-cold", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: 0, changes: { $0.changes.count }
    ) {
      try await workspace.status()
    }
    let treeRequests = await api.treeRequestsServed - treeRequestsBefore
    print(
      "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"status-cold-tree-requests\",\"files\":\(options.files),\"treeRequests\":\(treeRequests)}"
    )
  }
  if options.cases.contains("status-warm") {
  for repeatIndex in 0..<options.repeats {
    _ = try await measure(
      label: options.label, caseName: "status-warm", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: repeatIndex, changes: { $0.changes.count }
    ) {
      try await workspace.status()
    }
  }
  }
  let restarted = makeWorkspace(root: root, home: home, api: api, id: "bench")
  if options.cases.contains("status-warm-restart") {
    _ = try await measure(
    label: options.label, caseName: "status-warm-restart", files: options.files,
    fileBytes: options.fileBytes, repeatIndex: 0, changes: { $0.changes.count }
  ) {
    try await restarted.status()
    }
  }
  let pathspec = options.files == 0 ? "" : repositoryPath(for: min(options.files - 1, max(0, options.files / 2))).split(separator: "/").dropLast().joined(separator: "/")
  if options.cases.contains("status-path") {
    // Keep the whole-workspace index on disk and use a new actor each
    // time. Sharing the preceding restart's hot table hides decode cost.
    let store = LocalStore(home: home)
    if !FileManager.default.fileExists(atPath: store.hashesFile(id: "bench").path) {
      _ = try await workspace.status()
    }
    for repeatIndex in 0..<options.repeats {
      let cold = makeWorkspace(root: root, home: home, api: api, id: "bench")
      let status = try await measure(
        label: options.label, caseName: "status-path", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex, changes: { $0.changes.count }
      ) {
        try await cold.status(only: [pathspec])
      }
      guard status.changes.isEmpty else { throw ClientError("scoped scan reported edits in a clean tree") }
    }
  }
  if !options.cases.isDisjoint(with: ["status-cold", "status-warm", "status-warm-restart", "status-path"]) {
    let treeRequests = await api.treeRequestsServed
    print(
      "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"status-scan-tree-requests\",\"files\":\(options.files),\"treeRequestsServed\":\(treeRequests)}"
    )
  }
  if options.cases.contains("diff-warm") {
    _ = try await measure(
    label: options.label, caseName: "diff-warm", files: options.files,
    fileBytes: options.fileBytes, repeatIndex: 0, changes: { text in text.isEmpty ? 0 : 1 }
  ) {
    try await restarted.diff(only: [])
    }
  }
  if options.cases.contains("sync-snapshot") {
    // Main moved 20 landings past the workspace's base: the file list the
    // daemon's next sync needs at the new sequence, from a machine that
    // already has the base's list.
    let store = LocalStore(home: home)
    guard let base = store.loadSnapshot(repo: "bench", sequence: 1, prefix: "")?.items,
      !base.isEmpty
    else { throw ClientError("sync-snapshot needs the seeded base snapshot") }
    let changed = (0..<min(20, base.count)).map { index in
      var file = base[index * base.count / min(20, base.count)]
      let bytes = Data("changed \(index)\n".utf8)
      file.blob = blobId(of: bytes)
      file.size = UInt64(bytes.count)
      return file
    }
    var newest = Dictionary(base.map { ($0.path, $0) }, uniquingKeysWith: { _, last in last })
    for file in changed { newest[file.path] = file }
    let syncApi = BenchApi(
      items: newest.values.sorted { $0.path < $1.path }, changes: changed, newest: 2)
    for repeatIndex in 0..<options.repeats {
      let cachedAnswer = store.snapshotFile(repo: "bench", sequence: 2, prefix: "")
      if FileManager.default.fileExists(atPath: cachedAnswer.path) {
        try FileManager.default.removeItem(at: cachedAnswer)
      }
      let synced = makeWorkspace(root: root, home: home, api: syncApi, id: "bench-sync-\(repeatIndex)")
      _ = try await measure(
        label: options.label, caseName: "sync-snapshot", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { _ in changed.count }
      ) {
        try await synced.view.snapshot(api: syncApi, at: 2)
      }
    }
    let served = await syncApi.filesRowsServed
    print(
      "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"sync-snapshot-server-rows\",\"files\":\(options.files),\"rowsServed\":\(served / options.repeats)}"
    )
  }
  if options.cases.contains("snapshot-concurrent") {
    // Thirty-two workspaces is the small end of a fleet machine. They share
    // one store but have independent View actors, exactly as daemon workspaces
    // do; without fetch coalescing an uncached immutable snapshot costs one
    // server round-trip per workspace.
    let store = LocalStore(home: home)
    guard let base = store.loadSnapshot(repo: "bench", sequence: 1, prefix: "")?.items,
      !base.isEmpty
    else { throw ClientError("snapshot-concurrent needs the seeded base snapshot") }
    let workspaceCount = 32
    let concurrentHome = options.root.appendingPathComponent("snapshot-concurrent-home", isDirectory: true)
    let concurrentStore = LocalStore(home: concurrentHome)
    let concurrentApi = BenchApi(items: base)
    let views = (0..<workspaceCount).map { _ in
      View(repo: "bench", prefix: "", store: concurrentStore)
    }
    _ = try await measure(
      label: options.label, caseName: "snapshot-concurrent", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: 0,
      changes: { completed in completed }
    ) {
      try await withThrowingTaskGroup(of: Snapshot.self) { group in
        for view in views {
          group.addTask {
            try await view.snapshot(api: concurrentApi, at: 1)
          }
        }
        var completed = 0
        while let snapshot = try await group.next() {
          _ = snapshot
          completed += 1
        }
        return completed
      }
    }
    let requests = await concurrentApi.filesRequestsServed
    let rows = await concurrentApi.filesRowsServed
    print(
      "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"snapshot-concurrent-server\",\"files\":\(options.files),\"workspaces\":\(workspaceCount),\"filesRequestsServed\":\(requests),\"rowsServed\":\(rows)}"
    )
  }
  if options.cases.contains("status-fleet") {
    // Fleet machines scan twenty to sixty workspaces together. Each Workspace
    // here is independent even though they share this benchmark's generated
    // root: every one performs its own metadata walk and cold content reads,
    // which is exactly the multiplication the process-wide scan-work budget
    // exists to bound. `files` in the emitted measurement is therefore files
    // examined across the whole fleet, not files in one tree.
    for repeatIndex in 0..<options.repeats {
      // The machine's snapshot and blob stores are shared in production too;
      // what is cold for every repeat here is each new workspace id's hash
      // cache, which is the scan work being measured.
      let fleetApi = BenchApi(items: [])
      let fleet = (0..<options.workspaces).map { index in
        makeWorkspace(
          root: root, home: home, api: fleetApi, id: "fleet-\(repeatIndex)-\(index)")
      }
      _ = try await measure(
        label: options.label, caseName: "status-fleet", files: options.files * options.workspaces,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { completed in completed }
      ) {
        try await withThrowingTaskGroup(of: Int.self) { group in
          for workspace in fleet {
            group.addTask {
              let status = try await workspace.status()
              return status.changes.count
            }
          }
          var completed = 0
          var observedChanges = 0
          while let changeCount = try await group.next() {
            completed += 1
            observedChanges += changeCount
          }
          guard observedChanges == 0 else {
            throw ClientError("status-fleet scanned a clean tree as \(observedChanges) changes")
          }
          return completed
        }
      }
    }
  }
  if options.cases.contains("status-shared") {
    // One workspace can be asked for status by the daemon and a CLI at the
    // same time. The scan gate must make those callers share the cold scan
    // rather than multiplying one tree by the number of callers; `changes`
    // counts completed status answers, while `files` stays the size of the
    // tree actually being scanned.
    for repeatIndex in 0..<options.repeats {
      let shared = makeWorkspace(
        root: root, home: home, api: BenchApi(items: []),
        id: "shared-status-\(repeatIndex)")
      _ = try await measure(
        label: options.label, caseName: "status-shared", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { completed in completed }
      ) {
        try await withThrowingTaskGroup(of: Int.self) { group in
          for _ in 0..<options.workspaces {
            group.addTask {
              let status = try await shared.status()
              return status.changes.count
            }
          }
          var completed = 0
          var observedChanges = 0
          while let changeCount = try await group.next() {
            completed += 1
            observedChanges += changeCount
          }
          guard observedChanges == 0 else {
            throw ClientError("status-shared scanned a clean tree as \(observedChanges) changes")
          }
          return completed
        }
      }
    }
  }
  if options.cases.contains("status-unfilled-tree") {
    // A moved unfilled folder physically contains only its tree marker. The
    // scan must expand that immutable structure and hash no sparse zero fill:
    // cost follows directory entries and immutable tree listings, never blob
    // bytes, however large the tree's files are.
    let store = LocalStore(home: home)
    guard let baseItems = store.loadSnapshot(repo: "bench", sequence: 1, prefix: "")?.items,
      !baseItems.isEmpty
    else { throw ClientError("status-unfilled-tree needs the seeded base snapshot") }
    let trees = benchTreeListings(baseItems)
    let scanApi = BenchApi(items: baseItems, treeListings: trees.listings)
    let scanRoot = options.root.appendingPathComponent("unfilled-tree-root", isDirectory: true)
    let scanHome = options.root.appendingPathComponent("unfilled-tree-home", isDirectory: true)
    try? FileManager.default.removeItem(at: scanRoot)
    try? FileManager.default.removeItem(at: scanHome)
    try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)
    try writeBenchUnfilledDirectory(scanRoot.appendingPathComponent("moved", isDirectory: true), treeId: trees.root)
    let scanned = makeWorkspace(root: scanRoot, home: scanHome, api: scanApi, id: "unfilled-tree", full: false)
    _ = try await measure(
      label: options.label, caseName: "status-unfilled-tree", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: 0, changes: { $0.changes.count }
    ) {
      try await scanned.status()
    }
    let blobReads = await scanApi.blobRequestsServed
    if blobReads != 0 {
      throw ClientError("scanning an unfilled tree downloaded \(blobReads) blobs")
    }
    let fileRows = await scanApi.filesRowsServed
    print(
      "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"status-unfilled-tree-server\",\"files\":\(options.files),\"fileRowsServed\":\(fileRows),\"blobRequestsServed\":\(blobReads)}"
    )
  }
  if options.cases.contains("status-unfilled-replace") {
    // Replacing one base folder with another unfilled immutable tree is the
    // difficult sparse-scan case: equality must be decided by tree ids, then
    // only the differing replacement is structured. The file blobs still
    // never come down, however many files those folders contain.
    guard options.files >= 200 else {
      throw ClientError("status-unfilled-replace needs --files of at least 200")
    }
    let store = LocalStore(home: home)
    guard let baseItems = store.loadSnapshot(repo: "bench", sequence: 1, prefix: "")?.items,
      !baseItems.isEmpty
    else { throw ClientError("status-unfilled-replace needs the seeded base snapshot") }
    let trees = benchTreeListings(baseItems)
    let target = "d00/d00"
    let replacement = "d00/d01"
    guard let replacementId = trees.ids[replacement], trees.ids[target] != nil,
      trees.listings[replacementId] != nil
    else { throw ClientError("the seeded benchmark tree has no replacement middle folder") }
    let scanApi = BenchApi(
      items: baseItems, treeListings: trees.listings, directoryTreeIds: trees.ids)
    let scanRoot = options.root.appendingPathComponent("unfilled-replace-root", isDirectory: true)
    let scanHome = options.root.appendingPathComponent("unfilled-replace-home", isDirectory: true)
    try? FileManager.default.removeItem(at: scanRoot)
    try? FileManager.default.removeItem(at: scanHome)
    try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)
    try writeBenchUnfilledDirectory(
      scanRoot.appendingPathComponent(target, isDirectory: true), treeId: replacementId)
    let scanned = makeWorkspace(root: scanRoot, home: scanHome, api: scanApi, id: "unfilled-replace", full: false)
    _ = try await measure(
      label: options.label, caseName: "status-unfilled-replace", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: 0, changes: { $0.changes.count }
    ) {
      try await scanned.status()
    }
    let blobReads = await scanApi.blobRequestsServed
    if blobReads != 0 {
      throw ClientError("scanning a replaced unfilled tree downloaded \(blobReads) blobs")
    }
    let fileRows = await scanApi.filesRowsServed
    let treeRequests = await scanApi.treeRequestsServed
    print(
      "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"status-unfilled-replace-server\",\"files\":\(options.files),\"fileRowsServed\":\(fileRows),\"treeRequestsServed\":\(treeRequests),\"blobRequestsServed\":\(blobReads)}"
    )
  }
  if options.cases.contains("snapshot-cache-scale") {
    // Distinct roots and sequences are where the shared cache used to grow
    // without bound. Every lane forces a real copy, so dropping a lane's
    // cache entry releases its rows rather than merely moving a shared array.
    let blob = blobId(of: Data("snapshot-cache-scale".utf8))
    var prototype: [SnapshotFile] = []
    prototype.reserveCapacity(options.files)
    for index in 0..<options.files {
      prototype.append(
        SnapshotFile(
          path: repositoryPath(for: index), blob: blob, executable: false,
          size: UInt64(options.fileBytes)))
    }
    let scope = "snapshot-cache-scale-\(UUID().uuidString)"
    _ = try await measure(
      label: options.label, caseName: "snapshot-cache-scale", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: 0,
      changes: { retained in retained }
    ) {
      var retained = 0
      for lane in 0..<64 {
        var rows = prototype
        if !rows.isEmpty {
          rows[0].size = UInt64(lane)
        }
        SharedSnapshotItems.shared.store(
          rows, scope: scope, repo: "bench", sequence: 1, path: "lane-\(lane)")
        retained = SharedSnapshotItems.shared.retainedRowCount
      }
      return retained
    }
  }
  if options.cases.contains("blob-concurrent") {
    // The small end of a fleet machine is thirty-two readers hydrating the
    // same file at once. Content-addressed immutable work must cost the
    // server one request, not one per reader.
    let payload = fileContents(index: 0, count: options.fileBytes)
    let id = blobId(of: payload)
    let concurrentApi = BenchApi(items: [], blobs: [id: payload])
    let cache = BlobCache(
      directory: options.root.appendingPathComponent("blob-concurrent-blobs", isDirectory: true))
    _ = try await measure(
      label: options.label, caseName: "blob-concurrent", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: 0,
      changes: { completed in completed }
    ) {
      try await withThrowingTaskGroup(of: Data.self) { group in
        for _ in 0..<32 {
          group.addTask {
            try await cache.get(api: concurrentApi, id: id)
          }
        }
        var completed = 0
        while let bytes = try await group.next() {
          completed += bytes == payload ? 1 : 0
        }
        return completed
      }
    }
    let requests = await concurrentApi.blobRequestsServed
    print(
      "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"blob-concurrent-server\",\"fileBytes\":\(options.fileBytes),\"readers\":32,\"blobRequestsServed\":\(requests)}"
    )
  }
  if options.cases.contains("fetch-prefetch") {
    let store = LocalStore(home: home)
    guard let base = store.loadSnapshot(repo: "bench", sequence: 1, prefix: "")?.items,
      !base.isEmpty
    else { throw ClientError("fetch-prefetch needs the seeded base snapshot") }
    var blobContents: [String: Data] = [:]
    for item in base {
      blobContents[item.blob] = try Data(contentsOf: root.appendingPathComponent(item.path))
    }
    let fetchApi = BenchApi(items: base, blobs: blobContents)
    for repeatIndex in 0..<options.repeats {
      let cache = BlobCache(
        directory: options.root.appendingPathComponent("prefetch-blobs-\(repeatIndex)", isDirectory: true))
      _ = try await measure(
        label: options.label, caseName: "fetch-prefetch", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { downloaded in downloaded }
      ) {
        try await cache.prefetch(api: fetchApi, ids: base.map(\.blob))
      }
    }
    let packs = await fetchApi.packRequestsServed
    print(
      "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"fetch-prefetch-pack-requests\",\"files\":\(options.files),\"packRequestsServed\":\(packs / options.repeats)}"
    )
  }
  if options.cases.contains("fetch-prefetch-overlap") {
    let store = LocalStore(home: home)
    guard let base = store.loadSnapshot(repo: "bench", sequence: 1, prefix: "")?.items,
      !base.isEmpty
    else { throw ClientError("fetch-prefetch-overlap needs the seeded base snapshot") }
    var blobContents: [String: Data] = [:]
    for item in base {
      blobContents[item.blob] = try Data(contentsOf: root.appendingPathComponent(item.path))
    }
    let overlapApi = BenchApi(
      items: base, blobs: blobContents, packLatencyNanoseconds: 20_000_000)
    for repeatIndex in 0..<options.repeats {
      let cache = BlobCache(
        directory: options.root.appendingPathComponent("prefetch-overlap-blobs-\(repeatIndex)", isDirectory: true))
      _ = try await measure(
        label: options.label, caseName: "fetch-prefetch-overlap", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { downloaded in downloaded }
      ) {
        let first = Task {
          try await cache.prefetch(api: overlapApi, ids: base.map(\.blob))
        }
        var started = false
        for _ in 0..<100 {
          if await overlapApi.packRequestsServed > 0 {
            started = true
            break
          }
          try await Task.sleep(nanoseconds: 1_000_000)
        }
        guard started else { throw ClientError("the first prefetch never reached the server") }
        async let second = cache.prefetch(api: overlapApi, ids: base.map(\.blob))
        let secondDownloaded = try await second
        return try await first.value + secondDownloaded
      }
    }
    let idealPacks = (base.count + 255) / 256 * options.repeats
    let packs = await overlapApi.packRequestsServed
    if packs != idealPacks {
      throw ClientError("overlapping prefetches used \(packs) pack requests for one immutable set's \(idealPacks)")
    }
    print(
      "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"fetch-prefetch-overlap-server\",\"files\":\(options.files),\"packRequestsServed\":\(packs)}"
    )
  }
  if options.cases.contains("daemon-restore") {
    // Fleet machines commonly carry twenty to sixty workspaces. Registration
    // is given a uniform 20 ms cost here; serial restore would cost
    // workspaces × 20 ms, while the bounded parallel wave should be close to
    // ceil(workspaces / parallelism) waves of it. The measurement prints the
    // observed concurrency rather than assuming the implementation's cap.
    for repeatIndex in 0..<options.repeats {
      let restoreHome = options.root.appendingPathComponent(
        "restore-home-\(repeatIndex)", isDirectory: true)
      let restoreRoots = options.root.appendingPathComponent(
        "restore-roots-\(repeatIndex)", isDirectory: true)
      let store = LocalStore(home: restoreHome)
      // Reconnect with real persisted hash indexes, as a warm daemon would.
      let rows = Dictionary(uniqueKeysWithValues: (0..<options.files).map { index in
        let path = repositoryPath(for: index)
        let contents = fileContents(index: index, count: options.fileBytes)
        return (path, CachedFileHash(path: path, length: UInt64(contents.count),
                                     seconds: 1, nanoseconds: 0, blobId: blobId(of: contents)))
      })
      for index in 0..<options.workspaces {
        let workspaceRoot = restoreRoots.appendingPathComponent("w\(index)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)
        try store.saveWorkspace(WorkspaceState(
          id: "restore-\(repeatIndex)-\(index)", repo: "bench",
          root: workspaceRoot.path(percentEncoded: false), base: 1, populated: [""]))
        try store.saveFileHashes(id: "restore-\(repeatIndex)-\(index)",
                                 root: workspaceRoot.path(percentEncoded: false), relative: rows)
      }
      let registrations = RestoreRegistrations()
      let platform = RestoreBenchPlatform(
        backing: BackingPlatform(store: store), registrations: registrations,
        delayNanoseconds: 20_000_000)
      let daemon = Daemon(
        store: store, api: BenchApi(items: []),
        removeFileProviderDomains: { _ in },
        removeTreeOperation: { _ in 0 }, treeBytesOperation: { _ in 0 },
        platform: platform,
        reconnectDelaySeconds: { _ in 0.01 })
      _ = try await measure(
        label: options.label, caseName: "daemon-restore", files: options.workspaces,
        fileBytes: 0, repeatIndex: repeatIndex,
        changes: { attempts in attempts }
      ) {
        await daemon.restore()
        return await registrations.attempts
      }
      let registrationAttempts = await registrations.attempts
      let mostActive = await registrations.mostActive
      #if os(macOS)
        let projection = FSKitProjection(store: store)
        let backing = store.workspacesDirectory.appendingPathComponent("volume.files", isDirectory: true)
        try FileManager.default.createDirectory(at: backing, withIntermediateDirectories: true)
        try store.saveWorkspace(WorkspaceState(
          id: "volume", repo: "bench", root: restoreRoots.appendingPathComponent("volume").path,
          base: 1, files: backing.path, projection: .fskit))
        _ = try await measure(
          label: options.label, caseName: "fskit-resource-lookup", files: options.workspaces,
          fileBytes: 0, repeatIndex: repeatIndex, changes: { $0 }
        ) {
          for _ in 0..<100 {
            guard projection.workspace(forBackingFolder: backing)?.id == "volume" else {
              throw ClientError("failed to find the volume owner")
            }
          }
          return 100
        }
      #endif
      let queries = (0..<options.workspaces).map { index in
        restoreRoots.appendingPathComponent("w\(index)").path(percentEncoded: false)
      }
      _ = try await measure(
        label: options.label, caseName: "daemon-workspace-lookup", files: queries.count,
        fileBytes: 0, repeatIndex: repeatIndex, changes: { $0 }
      ) {
        for path in queries { _ = try await daemon.find(path) }
        return queries.count
      }
      print(
        "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"daemon-restore-concurrency\",\"workspaces\":\(options.workspaces),\"repeat\":\(repeatIndex),\"registrations\":\(registrationAttempts),\"maxConcurrentRegistrations\":\(mostActive)}"
      )
    }
  }

  if options.cases.contains("daemon-duplicate-restore") {
    // Fleet machines carry duplicate records left by older racing daemons.
    // At sixty workspaces the resolution must still be a linear registry
    // pass and, behaviorally, must start one projection registration per
    // tree: registering both duplicates is precisely the production failure
    // this case measures.
    for repeatIndex in 0..<options.repeats {
      let restoreHome = options.root.appendingPathComponent(
        "duplicate-restore-home-\(repeatIndex)", isDirectory: true)
      let restoreRoots = options.root.appendingPathComponent(
        "duplicate-restore-roots-\(repeatIndex)", isDirectory: true)
      let store = LocalStore(home: restoreHome)
      for index in 0..<options.workspaces {
        let workspaceRoot = restoreRoots.appendingPathComponent("w\(index)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)
        let path = workspaceRoot.path(percentEncoded: false)
        try store.saveWorkspace(WorkspaceState(
          id: "duplicate-a-\(repeatIndex)-\(index)", repo: "bench",
          root: path, base: 1, populated: [""]))
        try store.saveWorkspace(WorkspaceState(
          id: "duplicate-b-\(repeatIndex)-\(index)", repo: "bench",
          root: path + "/", base: 1, changeset: UInt64(index + 1), populated: [""]))
      }
      let registrations = RestoreRegistrations()
      let platform = RestoreBenchPlatform(
        backing: BackingPlatform(store: store), registrations: registrations,
        delayNanoseconds: 20_000_000)
      let daemon = Daemon(
        store: store, api: BenchApi(items: []),
        removeFileProviderDomains: { _ in },
        removeTreeOperation: { _ in 0 }, treeBytesOperation: { _ in 0 },
        platform: platform,
        reconnectDelaySeconds: { _ in 0.01 })
      _ = try await measure(
        label: options.label, caseName: "daemon-duplicate-restore", files: options.workspaces,
        fileBytes: 0, repeatIndex: repeatIndex,
        changes: { attempts in attempts }
      ) {
        await daemon.restore()
        return await registrations.attempts
      }
      let registrationAttempts = await registrations.attempts
      if registrationAttempts != options.workspaces {
        throw ClientError(
          "duplicate restore started \(registrationAttempts) registrations for \(options.workspaces) trees")
      }
      print(
        "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"daemon-duplicate-restore-registrations\",\"workspaces\":\(options.workspaces),\"repeat\":\(repeatIndex),\"registrations\":\(registrationAttempts)}"
      )
    }
  }

  if options.cases.contains("daemon-upkeep") {
    // The first workspace's check stays open. The measurement is therefore
    // not raw parallel throughput alone: it is whether the other fifty-nine
    // checks finish behind a permanent wedge, with only the workers left
    // after that wedge is occupied.
    for repeatIndex in 0..<options.repeats {
      let upkeepHome = options.root.appendingPathComponent(
        "upkeep-home-\(repeatIndex)", isDirectory: true)
      let upkeepRoots = options.root.appendingPathComponent(
        "upkeep-roots-\(repeatIndex)", isDirectory: true)
      let store = LocalStore(home: upkeepHome)
      for index in 0..<options.workspaces {
        let workspaceRoot = upkeepRoots.appendingPathComponent("w\(index)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)
        try store.saveWorkspace(WorkspaceState(
          id: "upkeep-\(repeatIndex)-\(index)", repo: "bench",
          root: workspaceRoot.path(percentEncoded: false), base: 1, populated: [""]))
      }
      let gate = UpkeepBenchGate()
      let completions = UpkeepBenchCompletions()
      let daemon = Daemon(
        store: store, api: BenchApi(items: []),
        removeFileProviderDomains: { _ in },
        removeTreeOperation: { _ in 0 }, treeBytesOperation: { _ in 0 },
        platform: BackingPlatform(store: store),
        reconnectDelaySeconds: { _ in 0.01 },
        workspaceUpkeep: { workspace in
          if await gate.holdFirst() {
            await gate.wait()
            return nil
          }
          try? await Task.sleep(nanoseconds: 20_000_000)
          let id = await workspace.state().id
          await completions.record(id)
          return nil
        })
      await daemon.restore()
      _ = try await measure(
        label: options.label, caseName: "daemon-upkeep", files: options.workspaces,
        fileBytes: 0, repeatIndex: repeatIndex,
        changes: { finished in finished }
      ) {
        await daemon.scheduleWorkspaceUpkeep()
        let expected = max(0, options.workspaces - 1)
        let deadline = ContinuousClock.now + .seconds(30)
        while await completions.uniqueCount() < expected {
          guard ContinuousClock.now < deadline else {
            let unique = await completions.uniqueCount()
            throw ClientError(
              "upkeep finished \(unique) of \(expected) unblocked workspaces")
          }
          try await Task.sleep(nanoseconds: 1_000_000)
        }
        // Once every workspace has finished exactly once, a short settle
        // window makes an accidental duplicate visible in the count.
        try await Task.sleep(nanoseconds: 25_000_000)
        let finished = await completions.count
        let unique = await completions.uniqueCount()
        guard unique == expected, finished == expected else {
          throw ClientError(
            "upkeep finished \(unique) unique workspaces in \(finished) checks, expected \(expected)")
        }
        return finished
      }
      await gate.release()
    }
  }

  if options.cases.contains("provider-migration") {
    guard options.files >= 1_000 else {
      throw ClientError("provider-migration needs --files of at least 1000")
    }
    // A retiring provider can have a build-tree-sized backing shadow. Moving
    // it is necessarily filesystem work proportional to that shadow, but it
    // is not control-plane work: `ping` must keep answering throughout the
    // move. If the walk runs on the daemon actor, the loop below cannot
    // record even one ping before migration finishes.
    for repeatIndex in 0..<options.repeats {
      let migrationHome = options.root.appendingPathComponent(
        "provider-migration-home-\(repeatIndex)", isDirectory: true)
      let migrationFiles = options.root.appendingPathComponent(
        "provider-migration-backing-\(repeatIndex).files", isDirectory: true)
      let requested = options.root.appendingPathComponent(
        "provider-migration-restored-\(repeatIndex)", isDirectory: true)
      let visible = options.root.appendingPathComponent(
        "provider-migration-cloud-\(repeatIndex)/Library/CloudStorage/Cairn/ws", isDirectory: true)
      _ = try await writeTree(
        root: migrationFiles, files: options.files, fileBytes: options.fileBytes)
      let store = LocalStore(home: migrationHome)
      var state = WorkspaceState(
        id: "provider-migration-\(repeatIndex)", repo: "bench",
        root: visible.path(percentEncoded: false), base: 1, populated: [""])
      state.requestedRoot = requested.path(percentEncoded: false)
      state.files = migrationFiles.path(percentEncoded: false)
      try store.saveWorkspace(state)
      let daemon = Daemon(
        store: store, api: BenchApi(items: []),
        removeFileProviderDomains: { _ in },
        removeTreeOperation: { _ in 0 }, treeBytesOperation: { _ in 0 },
        platform: BackingPlatform(store: store),
        reconnectDelaySeconds: { _ in 0.01 })
      let progress = ProviderMigrationBenchProgress()
      let migration = Task {
        let remaining = await daemon.leaveFileProvider()
        await progress.finish()
        return remaining
      }
      let answeredPings = try await measure(
        label: options.label, caseName: "provider-migration", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { pings in pings }
      ) {
        var pings = 0
        while await !progress.finished {
          let started = ContinuousClock.now
          _ = try await daemon.handle("ping", .object([:]))
          let elapsed = started.duration(to: ContinuousClock.now)
          let nanoseconds = UInt64(elapsed.components.seconds) * 1_000_000_000
            + UInt64(elapsed.components.attoseconds / 1_000_000_000)
          await progress.recordPing(nanoseconds: nanoseconds)
          pings += 1
        }
        return pings
      }
      let remaining = await migration.value
      let migrated = store.loadWorkspace(id: state.id)
      guard !remaining, migrated?.root == requested.path(percentEncoded: false),
        migrated?.files == nil,
        FileManager.default.fileExists(
          atPath: requested.appendingPathComponent(repositoryPath(for: 0)).path(percentEncoded: false))
      else {
        throw ClientError("the provider migration benchmark left migration work behind")
      }
      if answeredPings == 0 {
        throw ClientError("the daemon answered no control ping during provider migration")
      }
      let longestPing = await progress.longestPingNanoseconds
      print(
        "{\"label\":\"\(jsonEscape(options.label))\",\"case\":\"provider-migration-ping\",\"files\":\(options.files),\"repeat\":\(repeatIndex),\"answeredPings\":\(answeredPings),\"longestPingNanoseconds\":\(longestPing)}"
      )
    }
  }

  if options.cases.contains("transport-recovery") {
    for repeatIndex in 0..<options.repeats {
      let transport = RecoveryBenchTransport(waiters: options.files)
      let api = try ClientApi(
        config: ClientConfig(server: "http://bench", token: "bench"), transport: transport)
      _ = try await measure(
        label: options.label, caseName: "transport-recovery", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { probes in probes }
      ) {
        try await withThrowingTaskGroup(of: Void.self) { group in
          for _ in 0..<options.files {
            group.addTask {
              _ = try await api.get("/repos")
            }
          }
          for try await _ in group {}
        }
        return await transport.healthRequests
      }
      // The wave's spread, apart from recovery's end-to-end cost: positive
      // evidence wakes every waiter in the same instant, and spreading the
      // wave is what keeps a just-recovered server from taking one process's
      // whole fleet of retries in the same millisecond.
      emit(
        label: options.label, caseName: "transport-recovery-spread", files: options.files,
        fileBytes: options.fileBytes,
        elapsedNanoseconds: UInt64(max(0, await transport.recoverySpreadNanoseconds)),
        resources: ResourceSample(), changes: 0, repeatIndex: repeatIndex)
    }
  }
  if options.cases.contains("transport-fleet-recovery") {
    for repeatIndex in 0..<options.repeats {
      // Three hundred milliseconds is past the first immediate negative
      // probe and inside the first recovery-probe backoff, so lockstep
      // probing would arrive as one narrow wave and spread probing as a
      // wide one.
      let transport = FleetRecoveryBenchTransport(
        waiters: options.files, recoveringAfter: .milliseconds(300))
      let apis = try (0..<options.files).map { _ in
        try ClientApi(
          config: ClientConfig(server: "http://bench", token: "bench"), transport: transport)
      }
      _ = try await measure(
        label: options.label, caseName: "transport-fleet-recovery", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { probes in probes }
      ) {
        try await withThrowingTaskGroup(of: Void.self) { group in
          for api in apis {
            group.addTask {
              _ = try await api.get("/repos")
            }
          }
          try await group.waitForAll()
        }
        return await transport.healthRequests
      }
      emit(
        label: options.label, caseName: "transport-fleet-recovery-spread", files: options.files,
        fileBytes: options.fileBytes,
        elapsedNanoseconds: UInt64(max(0, await transport.recoverySpreadNanoseconds)),
        resources: ResourceSample(), changes: 0, repeatIndex: repeatIndex)
      emit(
        label: options.label, caseName: "transport-fleet-probe-spread", files: options.files,
        fileBytes: options.fileBytes,
        elapsedNanoseconds: UInt64(max(0, await transport.healthRecoverySpreadNanoseconds)),
        resources: ResourceSample(), changes: 0, repeatIndex: repeatIndex)
    }
  }
  if options.cases.contains("output-size") {
    for repeatIndex in 0..<options.repeats {
      let workspaceRoot = options.root.appendingPathComponent(
        "output-size-workspace-\(repeatIndex)", isDirectory: true)
      let outputRoot = workspaceRoot.appendingPathComponent(".build", isDirectory: true)
      _ = try await writeTree(
        root: outputRoot, files: options.files, fileBytes: options.fileBytes)
      _ = try await measure(
        label: options.label, caseName: "output-size", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { _ in options.files }
      ) {
        workspaceOutputBytes(root: workspaceRoot.path(percentEncoded: false), folder: ".build")
      }
    }
  }
  if options.cases.contains("push-recovery") {
    let recoveryRoot = options.root.appendingPathComponent("push-recovery-tree", isDirectory: true)
    try FileManager.default.createDirectory(at: recoveryRoot, withIntermediateDirectories: true)
    let before = Data("before\n".utf8)
    let after = Data("after\n".utf8)
    let fileUrl = recoveryRoot.appendingPathComponent("file.txt")
    try before.write(to: fileUrl)
    let baseFile = SnapshotFile(
      path: "file.txt", blob: blobId(of: before), executable: false,
      size: UInt64(before.count))
    let store = LocalStore(home: home)
    try store.saveSnapshot(
      SnapshotDocument(sequence: 1, items: [baseFile]), repo: "bench", sequence: 1, prefix: "")
    try after.write(to: fileUrl)
    for repeatIndex in 0..<options.repeats {
      let recoveryApi = BenchApi(items: [baseFile], recoveryCreations: options.files)
      let recovering = makeWorkspace(
        root: recoveryRoot, home: home, api: recoveryApi, id: "push-recovery-\(repeatIndex)")
      _ = try await measure(
        label: options.label, caseName: "push-recovery", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { _ in options.files }
      ) {
        try await recovering.push(title: "recover the lost creation", target: .new)
      }
    }
  }
  if options.cases.contains("diff-pathological") {
    let diffRoot = options.root.appendingPathComponent("diff-pathological-tree", isDirectory: true)
    try FileManager.default.createDirectory(at: diffRoot, withIntermediateDirectories: true)
    let before = Data((0..<options.files).map { "before-\($0)\n" }.joined().utf8)
    let after = Data((0..<options.files).map { "after-\($0)\n" }.joined().utf8)
    let fileUrl = diffRoot.appendingPathComponent("file.txt")
    try after.write(to: fileUrl)
    let baseFile = SnapshotFile(
      path: "file.txt", blob: blobId(of: before), executable: false,
      size: UInt64(before.count))
    let store = LocalStore(home: home)
    try store.saveSnapshot(
      SnapshotDocument(sequence: 1, items: [baseFile]), repo: "bench", sequence: 1, prefix: "")
    for repeatIndex in 0..<options.repeats {
      let diffApi = BenchApi(items: [baseFile], blobs: [blobId(of: before): before])
      let diffing = makeWorkspace(
        root: diffRoot, home: home, api: diffApi, id: "diff-pathological-\(repeatIndex)")
      _ = try await measure(
        label: options.label, caseName: "diff-pathological", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { _ in 1 }
      ) {
        try await diffing.diff(only: [])
      }
    }
  }
  if options.cases.contains("output-remove") {
    for repeatIndex in 0..<options.repeats {
      let workspaceRoot = options.root.appendingPathComponent(
        "output-workspace-\(repeatIndex)", isDirectory: true)
      let outputRoot = workspaceRoot.appendingPathComponent(".build", isDirectory: true)
      _ = try await writeTree(
        root: outputRoot, files: options.files, fileBytes: options.fileBytes)
      _ = try await measure(
        label: options.label, caseName: "output-remove", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { _ in options.files }
      ) {
        removeOutputFolder(root: workspaceRoot.path(percentEncoded: false), folder: ".build")
      }
    }
  }
  if options.cases.contains("credential-maintenance") {
    // The daemon wakes on this path every ten minutes for its whole uptime.
    // With a credential comfortably inside its lifetime, each pass is exactly
    // the followed-config stat and an expiry comparison; it must never make
    // a request, however many agents or maintenance passes the machine sees.
    let credentialHome = options.root.appendingPathComponent("credential-home", isDirectory: true)
    try FileManager.default.createDirectory(at: credentialHome, withIntermediateDirectories: true)
    try ClientConfig(
      server: "http://bench", token: "cairn_cli_bench",
      tokenExpiresAt: Date().timeIntervalSince1970 + ClientApi.cliTokenLifetime)
      .save(homeDirectory: credentialHome)
    let transport = CredentialBenchTransport()
    let client = try ClientApi(
      following: FollowedConfig(homeDirectory: credentialHome, environment: [:]),
      transport: transport)
    for repeatIndex in 0..<options.repeats {
      _ = try await measure(
        label: options.label, caseName: "credential-maintenance", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { checks in checks }
      ) {
        var checks = 0
        for _ in 0..<options.files {
          await client.maintainCredentials()
          checks += 1
        }
        return checks
      }
    }
    if await transport.requests != 0 {
      throw ClientError("credential maintenance made a request for an unexpired credential")
    }
  }
  if options.cases.contains("credential-refresh-backoff") {
    // Rotation failure is the fleet storm case: each agent is a fresh client,
    // and without a machine-wide verdict every one mints its own doomed
    // replacement. The first failure is seeded outside the measurement; every
    // measured pass then constructs a fresh client exactly like a short-lived
    // CLI and must cost only its constant local config inspection.
    let backoffHome = options.root.appendingPathComponent("credential-backoff-home", isDirectory: true)
    try FileManager.default.createDirectory(at: backoffHome, withIntermediateDirectories: true)
    try ClientConfig(
      server: "http://bench", token: "cairn_cli_bench",
      tokenExpiresAt: Date().timeIntervalSince1970 + 60)
      .save(homeDirectory: backoffHome)
    let transport = FailingCredentialRefreshTransport()
    let seeding = try ClientApi(
      following: FollowedConfig(homeDirectory: backoffHome, environment: [:]),
      transport: transport)
    await seeding.maintainCredentials()
    let seededRequests = await transport.requests
    guard seededRequests > 0 else {
      throw ClientError("credential refresh benchmark did not seed a failed rotation")
    }
    for repeatIndex in 0..<options.repeats {
      _ = try await measure(
        label: options.label, caseName: "credential-refresh-backoff", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { checks in checks }
      ) {
        var checks = 0
        for _ in 0..<options.files {
          let client = try ClientApi(
            following: FollowedConfig(homeDirectory: backoffHome, environment: [:]),
            transport: transport)
          await client.maintainCredentials()
          checks += 1
        }
        return checks
      }
    }
    if await transport.requests != seededRequests {
      throw ClientError("a backed-off credential rotation made another request")
    }
  }
  if options.cases.contains("backing-rename-placeholders") {
    // Moving a dataless build tree must be one metadata rename however many
    // placeholders it contains. Their bytes are immutable and already named
    // by the xattr moving with them; downloading the tree first is both the
    // wedge and the false scaling this benchmark guards against.
    let backingRoot = options.root.appendingPathComponent("backing-files", isDirectory: true)
    let backingHome = options.root.appendingPathComponent("backing-home", isDirectory: true)
    try FileManager.default.createDirectory(at: backingRoot, withIntermediateDirectories: true)
    let contents = Data("dataless contents".utf8)
    let blob = blobId(of: contents)
    let api = BenchApi(items: [], blobs: [blob: contents])
    let workspace = makeWorkspace(root: backingRoot, home: backingHome, api: api, id: "backing-bench")
    let backing = Backing(workspace: workspace, files: backingRoot, persistentInodes: false)
    let tree = backingRoot.appendingPathComponent("tree", isDirectory: true)
    for index in 0..<options.files {
      try writeBenchSparsePlaceholder(
        tree.appendingPathComponent("object-\(index).o"), blob: blob, size: contents.count)
    }
    let downloadsBefore = await api.blobRequestsServed
    for repeatIndex in 0..<options.repeats {
      let from = repeatIndex % 2 == 0 ? "tree" : "moved"
      let to = repeatIndex % 2 == 0 ? "moved" : "tree"
      _ = try await measure(
        label: options.label, caseName: "backing-rename-placeholders", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex, changes: { _ in 1 }
      ) {
        try await backing.rename(Backing.rootInode, name: from, toParent: Backing.rootInode, name: to)
        return 1
      }
    }
    if await api.blobRequestsServed != downloadsBefore {
      throw ClientError("renaming a placeholder tree downloaded it")
    }
  }
  if options.cases.contains("config-save") {
    // Fleet setup often has dozens of agents sign in with the same externally
    // managed credential. Once the file already says exactly that, a save is
    // lock + read + stat only: replacing it would wake every follower and
    // fsync a secret whose bytes did not change.
    let configHome = options.root.appendingPathComponent("config-home", isDirectory: true)
    let config = ClientConfig(server: "http://bench", token: "alk_bench")
    try config.save(homeDirectory: configHome)
    let configFile = configHome.appendingPathComponent("config.json")
    let initialInode = try FileManager.default.attributesOfItem(
      atPath: configFile.path(percentEncoded: false))[.systemFileNumber] as? NSNumber
    for repeatIndex in 0..<options.repeats {
      _ = try await measure(
        label: options.label, caseName: "config-save", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { saves in saves }
      ) {
        var saves = 0
        for _ in 0..<options.files {
          try config.save(homeDirectory: configHome)
          saves += 1
        }
        return saves
      }
    }
    let finalInode = try FileManager.default.attributesOfItem(
      atPath: configFile.path(percentEncoded: false))[.systemFileNumber] as? NSNumber
    if initialInode != finalInode {
      throw ClientError("an unchanged config save replaced config.json")
    }
  }
  if options.cases.contains("token-login") {
    // Fleet setup launches the same manual sign-in on many agents at once.
    // Their independent processes are represented by independent tasks; the
    // only acceptable number of credential mints across all of them, and
    // across repeated setup passes, is one.
    let loginHome = options.root.appendingPathComponent("token-login-home", isDirectory: true)
    try? FileManager.default.removeItem(at: loginHome)
    let transport = TokenLoginBenchTransport()
    for repeatIndex in 0..<options.repeats {
      _ = try await measure(
        label: options.label, caseName: "token-login", files: options.workspaces,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { logins in logins }
      ) {
        try await withThrowingTaskGroup(of: Void.self) { group in
          for _ in 0..<options.workspaces {
            group.addTask {
              _ = try await TokenLogin.signIn(
                server: "http://bench", token: "cairn_s_bench",
                homeDirectory: loginHome, transport: transport)
            }
          }
          try await group.waitForAll()
        }
        return options.workspaces
      }
    }
    if await transport.mintRequests != 1 {
      throw ClientError("concurrent copies of one login minted more than one credential")
    }
  }
  if options.cases.contains("inode-renames") {
    // A build's write-aside-then-rename, in a workspace whose file system
    // has already numbered `files` paths: each rename must cost what it
    // moves, not every path known.
    let journal = InodeJournal(journal: nil)
    for index in 0..<options.files {
      _ = await journal.number(for: repositoryPath(for: index))
    }
    for index in 0..<2_000 {
      _ = await journal.number(for: ".build/out/object-\(index).o.tmp")
    }
    _ = await measure(
      label: options.label, caseName: "inode-renames", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: 0, changes: { _ in 2_000 }
    ) {
      for index in 0..<2_000 {
        await journal.rename(from: ".build/out/object-\(index).o.tmp", to: ".build/out/object-\(index).o")
      }
    }
  }
  if options.cases.contains("directory-version") {
    // Enumerating a huge folder already reads every row. The verifier's
    // fingerprint must cost one pass over those rows and nothing more.
    let entries = (0..<options.files).map { index in
      DirectoryEntryIdentity(
        name: "object-\(index).o", inode: UInt64(index + 2))
    }
    for repeatIndex in 0..<options.repeats {
      _ = try await measure(
        label: options.label, caseName: "directory-version", files: options.files,
        fileBytes: options.fileBytes, repeatIndex: repeatIndex,
        changes: { version in version == 0 ? 0 : options.files }
      ) {
        directoryEntriesVersion(entries)
      }
    }
  }
  if options.cases.contains("mount-unlink-forget") {
    // A build tree being removed through FUSE: every file was looked up,
    // then unlinked, then forgotten. The lifecycle must stay flat in the
    // number of files, and no orphan may survive the last reference.
    let lifecycleRoot = options.root.appendingPathComponent("mount-lifecycle.files", isDirectory: true)
    try FileManager.default.createDirectory(at: lifecycleRoot, withIntermediateDirectories: true)
    let lifecycleStore = LocalStore(home: home)
    let lifecycleWorkspace = Workspace(
      api: api,
      cache: BlobCache(directory: lifecycleStore.blobsDirectory),
      state: WorkspaceState(
        id: "mountlifecycle", repo: "bench",
        root: lifecycleRoot.path(percentEncoded: false), base: 1, populated: [""]),
      store: lifecycleStore)
    let backing = Backing(
      workspace: lifecycleWorkspace, files: lifecycleRoot, persistentInodes: false)
    let removed = try await measure(
      label: options.label, caseName: "mount-unlink-forget", files: options.files,
      fileBytes: options.fileBytes, repeatIndex: 0, changes: { $0 }
    ) {
      var removed = 0
      var forgotten: [(inode: UInt64, lookups: UInt64)] = []
      for index in 0..<options.files {
        let name = "object-\(index).o"
        let path = try await backing.create(
          Backing.rootInode, name: name, mode: 0o644, exclusive: true, truncate: false)
        let inode = await backing.inode(for: path)
        await backing.retainInode(inode)
        try await backing.unlink(Backing.rootInode, name: name, keeping: .keepWhileUsed)
        forgotten.append((inode: inode, lookups: 1))
        removed += 1
      }
      await backing.releaseInodes(forgotten)
      return removed
    }
    let orphans = (try? FileManager.default.contentsOfDirectory(
      at: backing.orphanFolder, includingPropertiesForKeys: nil)) ?? []
    if removed != options.files || !orphans.isEmpty {
      throw ClientError("mount unlink/forget lifecycle left orphans behind")
    }
  }
  if !options.keep {
    try? FileManager.default.removeItem(at: options.root)
  } else {
    FileHandle.standardError.write(Data("kept \(options.root.path(percentEncoded: false))\n".utf8))
  }
} catch {
  FileHandle.standardError.write(Data("cairn-bench: \(error)\n".utf8))
  if !options.keep {
    try? FileManager.default.removeItem(at: options.root)
  }
  exit(1)
}
