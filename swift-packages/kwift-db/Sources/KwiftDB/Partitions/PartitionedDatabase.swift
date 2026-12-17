import Foundation

/// A step of a multi-partition commit, for fault injection in tests: a hook
/// that throws at a step stops the commit there, as a crash would, leaving
/// on disk exactly what the steps before it wrote.
public enum PartitionCommitStep: Sendable, Equatable {
  /// Intents are durable in this many of the commit's partitions (with a
  /// shared log, `intentsWritten(0)` is the moment before its record).
  case intentsWritten(Int)
  /// The coordinator's commit record is durable: the commit point.
  case committed
  /// The writes are applied in this many of the commit's partitions.
  case applied(Int)
}

/// One logical database stored as several KwiftDB stores ("partitions"),
/// each with its own write-ahead log, memory table, tables and sync, so
/// commits to different partitions append and sync in parallel (KiraDB
/// specification, 5.8).
///
/// Keys are routed to partitions by a router the owner supplies. A commit
/// whose keys all route to one partition is an ordinary write to that
/// partition and never touches the coordinator. A commit that spans
/// partitions is atomic through the coordinator, a small store of its own:
///
/// 1. Each participant durably writes an *intent*: the commit's writes for
///    it, under a reserved key, invisible to readers.
/// 2. The coordinator durably writes a *commit record* naming the commit's
///    timestamp and participants: the commit point.
/// 3. Holding the visibility gate exclusively, every participant applies
///    its intent's writes and removes the intent in one write.
/// 4. The commit record is removed.
///
/// Recovery, before the database answers anything, applies every intent
/// whose commit record exists and drops every other intent, so each
/// multi-partition commit is either applied in all its partitions or in
/// none (presumed abort). Readers of several partitions take their
/// snapshots under the gate shared, so no snapshot sees half of a commit;
/// a reader of one partition sees that partition's commits in order.
///
/// A store directory holding a single KwiftDB store (its `MANIFEST` at the
/// top) opens as one partition, so databases made before partitioning keep
/// working unchanged.
public final class PartitionedDatabase: @unchecked Sendable {
  /// Which partition a key belongs to; nil sends it to partition 0.
  public typealias KeyRouter = @Sendable ([UInt8]) -> Int?
  /// Which partition the whole range `[start, end)` lies in; nil when it
  /// spans partitions.
  public typealias RangeRouter = @Sendable ([UInt8], [UInt8]) -> Int?

  /// Where commits are logged: one shared log synced once per commit (one
  /// machine, one device), or each partition's own log with a coordinator
  /// for commits that span partitions (partitions on separate devices).
  public enum Logs: Sendable, Equatable {
    case shared
    case perPartition
  }

  public let partitions: [Database]
  /// The logs this database commits through: the `logs` asked for when the
  /// directory was made, kept for its life (always per partition for one
  /// partition).
  public let logs: Logs
  private let coordinator: Database?
  private let shared: SharedLogHolder
  private let routeKey: KeyRouter
  private let routeRange: RangeRouter
  private let gate = VisibilityGate()
  private let faults: (@Sendable (PartitionCommitStep) throws -> Void)?
  private let clock: TimestampClock
  private let readiness: Readiness

  /// How many partitions a new partitioned directory gets when the caller
  /// does not say.
  public static let defaultPartitionCount = 8

  /// The reserved key prefixes: intents in partitions, commit records and
  /// the timestamp high-water mark in the coordinator. They sort after
  /// every key of the tuple encodings that use the database.
  static let intentPrefix: [UInt8] = [0xFF, 0xFF, 0x69]
  static let commitPrefix: [UInt8] = [0xFF, 0xFF, 0x63]
  static let timestampKey: [UInt8] = [0xFF, 0xFF, 0x74]

  /// Opens (or creates) the database at `directory`. A new directory gets
  /// `partitionCount` partitions, recorded in its `PARTITION-COUNT` file; an
  /// existing one keeps the count it was made with. A new directory commits
  /// through `logs`; an existing one keeps the logs it was made with.
  /// Recovery runs before the first operation answers.
  public init(
    directory: URL, partitionCount: Int = PartitionedDatabase.defaultPartitionCount, logs requestedLogs: Logs = .shared,
    routeKey: @escaping KeyRouter, routeRange: @escaping RangeRouter,
    faults: (@Sendable (PartitionCommitStep) throws -> Void)? = nil
  ) throws {
    let fileManager = FileManager.default
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    self.faults = faults
    self.routeKey = routeKey
    self.routeRange = routeRange
    let layout = directory.appendingPathComponent("PARTITION-COUNT")
    let sharedDirectory = directory.appendingPathComponent("shared-log", isDirectory: true)
    if fileManager.fileExists(atPath: directory.appendingPathComponent("MANIFEST").path) {
      // A store made before partitioning: one partition, no coordinator.
      partitions = [try Database(directory: directory)]
      coordinator = nil
      logs = .perPartition
    } else {
      let count: Int
      if let recorded = try? String(contentsOf: layout, encoding: .utf8), let value = Int(recorded.trimmingCharacters(in: .whitespacesAndNewlines)) {
        count = value
      } else {
        count = max(1, partitionCount)
        try DurableFile.store(Data("\(count)\n".utf8), at: layout)
      }
      partitions = try (0..<count).map { index in
        try Database(directory: directory.appendingPathComponent("partitions", isDirectory: true).appendingPathComponent("p\(index)", isDirectory: true))
      }
      // An existing directory keeps the logs it was made with.
      let hasCoordinator = fileManager.fileExists(atPath: directory.appendingPathComponent("coordinator").path)
      let hasShared = fileManager.fileExists(atPath: sharedDirectory.path)
      let chosen: Logs = count == 1 ? .perPartition : hasShared ? .shared : hasCoordinator ? .perPartition : requestedLogs
      logs = chosen
      coordinator = count > 1 && chosen == .perPartition ? try Database(directory: directory.appendingPathComponent("coordinator", isDirectory: true)) : nil
      if chosen == .shared { try fileManager.createDirectory(at: sharedDirectory, withIntermediateDirectories: true) }
    }
    shared = SharedLogHolder()
    clock = TimestampClock()
    readiness = Readiness()
    let partitions = self.partitions
    let coordinator = self.coordinator
    let clock = self.clock
    let holder = shared
    let useShared = logs == .shared
    readiness.start {
      if useShared {
        let (log, highest) = try await SharedLog.recover(directory: sharedDirectory, partitions: partitions)
        holder.log = log
        clock.advance(past: highest)
      } else {
        try await Self.recover(partitions: partitions, coordinator: coordinator, clock: clock)
      }
    }
  }

  /// The number of partitions.
  public var partitionCount: Int { partitions.count }

  /// The partition `key` belongs to.
  public func partition(of key: [UInt8]) -> Int {
    guard partitions.count > 1, let index = routeKey(key), index >= 0, index < partitions.count else { return 0 }
    return index
  }

  private func partition(from start: [UInt8], to end: [UInt8]) -> Int? {
    guard partitions.count > 1 else { return 0 }
    guard let index = routeRange(start, end), index >= 0, index < partitions.count else { return nil }
    return index
  }

  // MARK: Reads

  public func readKey(_ key: [UInt8]) async throws -> [UInt8]? {
    try await readiness.wait()
    return try await partitions[partition(of: key)].readKey(key)
  }

  /// Many keys, answered in `keys` order. Keys of several partitions are
  /// read under the gate, so the answer never shows half of a commit.
  public func readKeys(_ keys: [[UInt8]]) async throws -> [[UInt8]?] {
    try await readiness.wait()
    guard partitions.count > 1, let first = keys.first else { return try await partitions[0].readKeys(keys) }
    let firstPartition = partition(of: first)
    var groups: [Int: [Int]] = [:]
    var single = true
    for (index, key) in keys.enumerated() {
      let target = partition(of: key)
      if target != firstPartition { single = false }
      groups[target, default: []].append(index)
    }
    if single { return try await partitions[firstPartition].readKeys(keys) }
    return try await gate.shared {
      var values = [[UInt8]?](repeating: nil, count: keys.count)
      for (target, indices) in groups {
        let answers = try await partitions[target].readKeys(indices.map { keys[$0] })
        for (offset, index) in indices.enumerated() { values[index] = answers[offset] }
      }
      return values
    }
  }

  /// Visits pairs of `[start, end)` in key order until `visit` answers
  /// false. A range of one partition reads that partition alone; a range
  /// across partitions merges them, under the gate.
  public func scan(from start: [UInt8], to end: [UInt8], visitingWhile visit: (KeyValue) throws -> Bool) async throws {
    try await readiness.wait()
    if let target = partition(from: start, to: end) {
      var stopped = false
      // `Database.scan` takes a sending closure; read in bounded chunks.
      var from = start
      while !stopped {
        let chunk = try await partitions[target].scanPrefix(from: from, to: end, count: 512)
        if chunk.isEmpty { break }
        for pair in chunk {
          if try !visit(pair) {
            stopped = true
            break
          }
        }
        if chunk.count < 512 { break }
        from = chunk[chunk.count - 1].key + [0]
      }
      return
    }
    try await gate.shared {
      try await mergedScan(from: start, to: end, visit: visit)
    }
  }

  /// At most `count` pairs from the start of `[start, end)`.
  public func scanPrefix(from start: [UInt8], to end: [UInt8], count: Int) async throws -> [KeyValue] {
    try await readiness.wait()
    guard count > 0 else { return [] }
    if let target = partition(from: start, to: end) { return try await partitions[target].scanPrefix(from: start, to: end, count: count) }
    var page: [KeyValue] = []
    try await gate.shared {
      try await mergedScan(from: start, to: end) { pair in
        page.append(pair)
        return page.count < count
      }
    }
    return page
  }

  /// Every pair of `[start, end)`.
  public func scanKeys(from start: [UInt8], to end: [UInt8]) async throws -> [KeyValue] {
    try await readiness.wait()
    if let target = partition(from: start, to: end) { return try await partitions[target].scanKeys(from: start, to: end) }
    var all: [KeyValue] = []
    try await gate.shared {
      try await mergedScan(from: start, to: end) { pair in
        all.append(pair)
        return true
      }
    }
    return all
  }

  /// A k-way merge of every partition's part of the range, read a chunk
  /// per partition at a time. The caller holds the gate shared.
  private func mergedScan(from start: [UInt8], to end: [UInt8], visit: (KeyValue) throws -> Bool) async throws {
    let chunk = 256
    var buffers: [[KeyValue]] = []
    var positions: [Int] = []
    var nextStarts: [[UInt8]?] = []
    for partition in partitions {
      let page = try await partition.scanPrefix(from: start, to: end, count: chunk)
      buffers.append(page)
      positions.append(0)
      nextStarts.append(page.count == chunk ? page[page.count - 1].key + [0] : nil)
    }
    while true {
      var best: Int?
      for index in buffers.indices {
        if positions[index] >= buffers[index].count, let from = nextStarts[index] {
          let page = try await partitions[index].scanPrefix(from: from, to: end, count: chunk)
          buffers[index] = page
          positions[index] = 0
          nextStarts[index] = page.count == chunk ? page[page.count - 1].key + [0] : nil
        }
        guard positions[index] < buffers[index].count else { continue }
        if let current = best {
          if buffers[index][positions[index]].key.lexicographicallyPrecedes(buffers[current][positions[current]].key) { best = index }
        } else {
          best = index
        }
      }
      guard let winner = best else { return }
      let pair = buffers[winner][positions[winner]]
      positions[winner] += 1
      guard try visit(pair) else { return }
    }
  }

  // MARK: Writes

  /// What a commit was stamped with: the global commit timestamp. Commits
  /// that share a partition are ordered the same way by their timestamps
  /// and by that partition's sequence.
  public struct Commit: Sendable, Equatable {
    public var timestamp: UInt64
    /// The partitions it wrote.
    public var partitions: [Int]
  }

  /// Commits `batch` to one partition: an ordinary write of that partition,
  /// with no coordinator involved.
  @discardableResult
  public func write(_ batch: WriteBatch, partition index: Int) async throws -> Commit {
    try await readiness.wait()
    guard !batch.isEmpty else { return Commit(timestamp: clock.current, partitions: []) }
    if let log = shared.log { return try await commitShared([index: batch], log: log) }
    let timestamp = clock.next()
    try await partitions[index].writeBatch(batch)
    return Commit(timestamp: timestamp, partitions: [index])
  }

  /// Commits `batch`, routing each key: one partition's keys are a write of
  /// that partition; keys of several commit atomically across them.
  @discardableResult
  public func write(_ batch: WriteBatch) async throws -> Commit {
    var byPartition: [Int: [WriteOperation]] = [:]
    for operation in batch.operations { byPartition[partition(of: operation.key), default: []].append(operation) }
    return try await writeAtomic(byPartition.mapValues { WriteBatch(distinct: $0) })
  }

  /// Commits one batch per partition atomically: all are applied or none,
  /// across crashes, and no reader of several partitions sees part of it.
  /// A single partition's batch is an ordinary write of it.
  @discardableResult
  public func writeAtomic(_ batches: [Int: WriteBatch]) async throws -> Commit {
    try await readiness.wait()
    let participants = batches.filter { !$0.value.isEmpty }.keys.sorted()
    if let log = shared.log, !participants.isEmpty {
      return try await commitShared(batches.filter { !$0.value.isEmpty }, log: log)
    }
    guard participants.count > 1, let coordinator else {
      if let only = participants.first { return try await write(batches[only]!, partition: only) }
      if participants.isEmpty { return Commit(timestamp: clock.current, partitions: []) }
      // One store: every batch goes to it as one write.
      var operations: [WriteOperation] = []
      for index in participants { operations += batches[index]!.operations }
      try await partitions[0].writeBatch(WriteBatch(distinct: operations))
      return Commit(timestamp: clock.next(), partitions: [0])
    }
    let timestamp = clock.next()
    let intentKey = Self.intentPrefix + timestamp.bigEndianKeyBytes
    // 1. Intents, durable in every participant, in parallel.
    try await withThrowingTaskGroup(of: Void.self) { group in
      for index in participants {
        let payload = [UInt8](WriteBatchCodec.encode(batches[index]!))
        let partition = partitions[index]
        group.addTask {
          var intent = WriteBatch()
          intent.put(payload, for: intentKey)
          try await partition.writeBatch(intent)
        }
      }
      try await group.waitForAll()
    }
    try faults?(.intentsWritten(participants.count))
    // 2. The commit point.
    var record = WriteBatch()
    record.put(Self.participantBytes(participants), for: Self.commitPrefix + timestamp.bigEndianKeyBytes)
    record.put(timestamp.bigEndianKeyBytes, for: Self.timestampKey)
    try await coordinator.writeBatch(record)
    try faults?(.committed)
    // 3. Applied everywhere at once, as readers of several partitions see it.
    // The commit is decided: a failure here leaves it to recovery, and the
    // database answers nothing more until it is opened again.
    do {
      try await gate.exclusive {
        var applied = 0
        for index in participants {
          var apply = WriteBatch(distinct: batches[index]!.operations)
          apply.delete(intentKey)
          try await partitions[index].writeBatch(apply)
          applied += 1
          try faults?(.applied(applied))
        }
      }
    } catch {
      readiness.fail(error)
      throw error
    }
    // 4. Nothing left to recover.
    var done = WriteBatch()
    done.delete(Self.commitPrefix + timestamp.bigEndianKeyBytes)
    try await coordinator.writeBatch(done)
    return Commit(timestamp: timestamp, partitions: participants)
  }

  /// A commit through the shared log: one synced record, then the
  /// partitions' writes. A failure after the record leaves the commit to
  /// recovery, and the database answers nothing more until reopened.
  private func commitShared(_ batches: [Int: WriteBatch], log: SharedLog) async throws -> Commit {
    let timestamp: UInt64
    do {
      timestamp = try await log.commit(batches, clock: clock, partitions: partitions, gate: gate, faults: faults)
    } catch {
      readiness.fail(error)
      throw error
    }
    return Commit(timestamp: timestamp, partitions: batches.keys.sorted())
  }

  /// A commit record's value: the participants as two-byte numbers.
  static func participantBytes(_ participants: [Int]) -> [UInt8] {
    participants.flatMap { [UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)] }
  }

  // MARK: Recovery

  /// Settles every multi-partition commit a crash interrupted: intents with
  /// a commit record are applied, the rest dropped; then the records go.
  private static func recover(partitions: [Database], coordinator: Database?, clock: TimestampClock) async throws {
    guard let coordinator else { return }
    let end = commitPrefix + [0xFF]
    let records = try await coordinator.scanKeys(from: commitPrefix, to: end)
    var committed = Set<UInt64>()
    var highest = (try await coordinator.readKey(timestampKey)).map(UInt64.init(bigEndianKeyBytes:)) ?? 0
    for record in records {
      let timestamp = UInt64(bigEndianKeyBytes: Array(record.key.dropFirst(commitPrefix.count)))
      committed.insert(timestamp)
      highest = max(highest, timestamp)
    }
    for partition in partitions {
      for intent in try await partition.scanKeys(from: intentPrefix, to: intentPrefix + [0xFF]) {
        let timestamp = UInt64(bigEndianKeyBytes: Array(intent.key.dropFirst(intentPrefix.count)))
        highest = max(highest, timestamp)
        var settle = committed.contains(timestamp) ? try WriteBatchCodec.decode(Data(intent.value)) : WriteBatch()
        settle.delete(intent.key)
        try await partition.writeBatch(settle)
      }
    }
    if !records.isEmpty {
      var done = WriteBatch()
      for record in records { done.delete(record.key) }
      try await coordinator.writeBatch(done)
    }
    clock.advance(past: highest)
  }

  // MARK: Store upkeep

  /// Runs every partition's upkeep until cancelled (``Database/maintain()``).
  public func maintain() async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
      for partition in partitions { group.addTask { try await partition.maintain() } }
      if let coordinator { group.addTask { try await coordinator.maintain() } }
      try await group.waitForAll()
    }
  }

  public func close() async throws {
    try? await readiness.wait()
    for partition in partitions { try await partition.close() }
    try await coordinator?.close()
    try await shared.log?.close()
  }

  /// A consistent copy of every partition and the coordinator, taken with
  /// no multi-partition commit half applied: `destination` gets the same
  /// layout as the live directory.
  public func checkpoint(into destination: URL) async throws {
    try await readiness.wait()
    // Every partition durable on its own first, so the copies need no
    // shared log.
    if let log = shared.log { try await log.checkpoint(partitions: partitions) }
    try await gate.exclusive {
      guard partitions.count > 1 else {
        try await partitions[0].checkpoint(into: destination)
        return
      }
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try DurableFile.store(Data("\(partitions.count)\n".utf8), at: destination.appendingPathComponent("PARTITION-COUNT"))
      for (index, partition) in partitions.enumerated() {
        try await partition.checkpoint(into: destination.appendingPathComponent("partitions", isDirectory: true).appendingPathComponent("p\(index)", isDirectory: true))
      }
      if let coordinator {
        try await coordinator.checkpoint(into: destination.appendingPathComponent("coordinator", isDirectory: true))
      } else {
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("shared-log", isDirectory: true), withIntermediateDirectories: true)
      }
    }
  }

  /// The store directories of a partitioned layout under `directory`, or
  /// the directory itself for a single store.
  public static func storeDirectories(in directory: URL) -> [URL] {
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: directory.appendingPathComponent("MANIFEST").path) { return [directory] }
    guard let recorded = try? String(contentsOf: directory.appendingPathComponent("PARTITION-COUNT"), encoding: .utf8),
          let count = Int(recorded.trimmingCharacters(in: .whitespacesAndNewlines)) else { return [directory] }
    var directories = (0..<count).map { directory.appendingPathComponent("partitions", isDirectory: true).appendingPathComponent("p\($0)", isDirectory: true) }
    if count > 1, FileManager.default.fileExists(atPath: directory.appendingPathComponent("coordinator").path) {
      directories.append(directory.appendingPathComponent("coordinator", isDirectory: true))
    }
    return directories
  }
}

/// Lets readers of several partitions in together and the apply step of a
/// multi-partition commit in alone; writers waiting go before new readers.
final class VisibilityGate: @unchecked Sendable {
  private let lock = NSLock()
  private var readers = 0
  private var writing = false
  private var waitingWriters: [CheckedContinuation<Void, Never>] = []
  private var waitingReaders: [CheckedContinuation<Void, Never>] = []

  func shared<T>(_ body: () async throws -> T) async rethrows -> T {
    await lockShared()
    defer { unlockShared() }
    return try await body()
  }

  func exclusive<T>(_ body: () async throws -> T) async rethrows -> T {
    await lockExclusive()
    defer { unlockExclusive() }
    return try await body()
  }

  private func lockShared() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      lock.lock()
      if !writing && waitingWriters.isEmpty {
        readers += 1
        lock.unlock()
        continuation.resume()
      } else {
        waitingReaders.append(continuation)
        lock.unlock()
      }
    }
  }

  private func unlockShared() {
    lock.lock()
    readers -= 1
    var next: CheckedContinuation<Void, Never>?
    if readers == 0, !waitingWriters.isEmpty {
      writing = true
      next = waitingWriters.removeFirst()
    }
    lock.unlock()
    next?.resume()
  }

  private func lockExclusive() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      lock.lock()
      if !writing && readers == 0 {
        writing = true
        lock.unlock()
        continuation.resume()
      } else {
        waitingWriters.append(continuation)
        lock.unlock()
      }
    }
  }

  private func unlockExclusive() {
    lock.lock()
    var resume: [CheckedContinuation<Void, Never>] = []
    if !waitingWriters.isEmpty {
      resume = [waitingWriters.removeFirst()]
    } else {
      writing = false
      readers += waitingReaders.count
      resume = waitingReaders
      waitingReaders.removeAll()
    }
    lock.unlock()
    for continuation in resume { continuation.resume() }
  }
}

/// The global commit timestamp: strictly increasing in this process, and
/// past every timestamp recovery found.
final class TimestampClock: @unchecked Sendable {
  private let lock = NSLock()
  private var last: UInt64 = 0

  func next() -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    let wall = UInt64(max(0, Date().timeIntervalSince1970 * 1_000_000))
    last = max(last + 1, wall)
    return last
  }

  var current: UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return last
  }

  func advance(past value: UInt64) {
    lock.lock()
    last = max(last, value)
    lock.unlock()
  }
}

/// Holds operations until recovery has finished.
final class Readiness: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false
  private var failure: (any Error)?
  private var waiters: [CheckedContinuation<Void, any Error>] = []

  func start(_ work: @escaping @Sendable () async throws -> Void) {
    Task {
      var outcome: (any Error)?
      do { try await work() } catch { outcome = error }
      let waiting = finish(outcome)
      for waiter in waiting {
        if let outcome { waiter.resume(throwing: outcome) } else { waiter.resume() }
      }
    }
  }

  private func finish(_ outcome: (any Error)?) -> [CheckedContinuation<Void, any Error>] {
    lock.withLock {
      done = true
      failure = outcome
      let waiting = waiters
      waiters.removeAll()
      return waiting
    }
  }

  private func state() -> (done: Bool, failure: (any Error)?) {
    lock.withLock { (done, failure) }
  }

  /// Stops every later operation with `error`: the database must be opened
  /// again, and its recovery finishes what was interrupted.
  func fail(_ error: any Error) {
    lock.withLock {
      done = true
      failure = error
    }
  }

  func wait() async throws {
    let current = state()
    if current.done {
      if let failure = current.failure { throw failure }
      return
    }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      lock.lock()
      if done {
        let failure = self.failure
        lock.unlock()
        if let failure { continuation.resume(throwing: failure) } else { continuation.resume() }
      } else {
        waiters.append(continuation)
        lock.unlock()
      }
    }
  }
}

extension UInt64 {
  /// Eight bytes, high byte first, so keys order by value.
  var bigEndianKeyBytes: [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: self >> (56 - 8 * UInt64($0))) }
  }

  init(bigEndianKeyBytes bytes: [UInt8]) {
    self = bytes.prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
  }
}

/// The shared log, set once recovery opened it.
final class SharedLogHolder: @unchecked Sendable {
  private let lock = NSLock()
  private var value: SharedLog?

  var log: SharedLog? {
    get { lock.withLock { value } }
    set { lock.withLock { value = newValue } }
  }
}
