import Foundation

/// Canonical copies of the strings bulk-decoded into daemon memory. A fleet
/// machine keeps dozens of workspaces onto one repository open in a single
/// daemon; every workspace decodes the same file paths and blob ids, and a
/// decoded copy shares no storage with any other. Copying a Swift string
/// shares its storage, so keeping the first decoded copy and handing it back
/// for every later decode collapses the duplication to the unique corpus.
///
/// The table is sharded: workspace scans construct rows on many tasks at
/// once, and one lock would serialize them.
public enum StringInterner {
  private static let shardCount = 16

  private final class Shard: @unchecked Sendable {
    let lock = NSLock()
    var table: [String: String] = [:]
  }

  private static let shards = (0..<shardCount).map { _ in Shard() }

  /// The process-wide copy of `string`. Identity is not promised, equality
  /// is: anything comparing by value behaves exactly as before, while the
  /// bytes live once no matter how many workspaces decoded them.
  public static func intern(_ string: String) -> String {
    // Single-character and empty strings are already cheaper than a table
    // hit; small integer-like names are shared by the runtime.
    guard string.count > 1 else { return string }
    var hasher = Hasher()
    hasher.combine(string)
    let shard = shards[abs(hasher.finalize() % shardCount)]
    shard.lock.lock()
    if let canonical = shard.table[string] {
      shard.lock.unlock()
      return canonical
    }
    shard.table[string] = string
    shard.lock.unlock()
    return string
  }
}

/// One immutable answer being built once for every concurrent caller. The
/// flight exists in the cache before its work starts, so even a computation
/// that finishes immediately cannot race registration; every waiter receives
/// the same result rather than some starting duplicate work.
private struct SharedFetchOutcome<Value>: @unchecked Sendable {
  var result: Result<Value, any Error>
}

private final class SharedFetchFlight<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var result: SharedFetchOutcome<Value>?
  private var waiters: [UInt64: CheckedContinuation<SharedFetchOutcome<Value>, Never>] = [:]
  private var cancelled: Set<UInt64> = []
  private var nextWaiter: UInt64 = 0

  func finish(_ result: Result<Value, any Error>) {
    lock.lock()
    guard self.result == nil else {
      lock.unlock()
      return
    }
    let outcome = SharedFetchOutcome(result: result)
    self.result = outcome
    let waiting = waiters
    waiters.removeAll()
    lock.unlock()
    for waiter in waiting.values {
      waiter.resume(returning: outcome)
    }
  }

  /// The shared answer. Cancelling one waiter resumes only that waiter; the
  /// immutable work itself continues for every caller still interested in it.
  func value() async throws -> Value {
    let id = lock.withLock {
      let id = nextWaiter
      nextWaiter += 1
      return id
    }
    let result = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        lock.lock()
        if let finished = self.result {
          lock.unlock()
          continuation.resume(returning: finished)
        } else if cancelled.remove(id) != nil {
          lock.unlock()
          continuation.resume(returning: SharedFetchOutcome(result: .failure(CancellationError())))
        } else {
          waiters[id] = continuation
          lock.unlock()
        }
      }
    } onCancel: {
      lock.lock()
      if self.result != nil {
        lock.unlock()
        return
      }
      if let waiter = waiters.removeValue(forKey: id) {
        lock.unlock()
        waiter.resume(returning: SharedFetchOutcome(result: .failure(CancellationError())))
      } else {
        cancelled.insert(id)
        lock.unlock()
      }
    }
    return try result.result.get()
  }
}

/// The daemon-wide memory copy of immutable `/files` answers. Rows at one
/// sequence never change, and the disk copy under the shared snapshots
/// directory already deduplicates the fetch itself; what it cannot
/// deduplicate is the decode. Before this cache every workspace decoded its
/// own copy of the same multi-hundred-thousand-row answer, so daemon memory
/// scaled with workspace count times repository size.
///
/// Everything here is also on disk, so eviction never loses data: a miss
/// costs one local decode, never a server round trip. Locking is plain and
/// synchronous because scan paths ask on hot loops where an actor hop per
/// lookup would dominate.
public final class SharedSnapshotItems: @unchecked Sendable {
  public static let shared = SharedSnapshotItems()

  private struct Key: Hashable {
    var scope: String
    var repo: String
    var sequence: UInt64
    var path: String
  }

  private let lock = NSLock()
  private var rows: [Key: [SnapshotFile]] = [:]
  /// Materialized folder indexes of full-root row sets. A workspace copying
  /// one of these values shares every array inside it; without this cache,
  /// fifty fleet workspaces each built and retained their own index of the
  /// same immutable monorepo.
  private var snapshots: [Key: Snapshot] = [:]
  /// The immutable answer currently being fetched, so fifty workspaces that
  /// miss together wait for one server round-trip rather than starting fifty.
  private var fetches: [Key: SharedFetchFlight<[SnapshotFile]>] = [:]
  /// A full-root index currently being built from rows already coalesced by
  /// `fetches`; indexing a monorepo is itself work fifty workspaces must share.
  private var snapshotFetches: [Key: SharedFetchFlight<Snapshot>] = [:]
  /// Newest sequence stored per scope+repo+path, so older sequences can
  /// leave once the fleet has moved past them.
  private var newest: [String: UInt64] = [:]

  /// How many sequences behind the newest a row set may be before it is
  /// dropped. A sync in progress can still be reading the sequence it
  /// started at while a newer one arrives, so one behind the current is
  /// not enough.
  private static let retainedSequenceWindow: UInt64 = 2

  private init() {}

  /// `scope` namespaces the answer to the disk cache it mirrors: one
  /// daemon's workspaces share a store home and therefore the memory copy,
  /// while a test harness giving every workspace its own scratch store gets
  /// an independent cache for free — fake answers at colliding test
  /// sequences must never leak between workspaces.
  public func items(scope: String, repo: String, sequence: UInt64, path: String) -> [SnapshotFile]? {
    lock.lock()
    defer { lock.unlock() }
    return rows[Key(scope: scope, repo: repo, sequence: sequence, path: path)]
  }

  /// The shared materialized index of a root at a sequence, when another
  /// workspace has already built it.
  public func snapshot(scope: String, repo: String, sequence: UInt64, path: String) -> Snapshot? {
    lock.lock()
    defer { lock.unlock() }
    return snapshots[Key(scope: scope, repo: repo, sequence: sequence, path: path)]
  }

  /// Keeps a materialized full-root index beside its rows. The value is
  /// immutable, and every copy shares its arrays, so workspaces never mutate
  /// one another through this cache.
  public func storeSnapshot(
    _ snapshot: Snapshot, scope: String, repo: String, sequence: UInt64, path: String
  ) {
    lock.lock()
    snapshots[Key(scope: scope, repo: repo, sequence: sequence, path: path)] = snapshot
    noteSequenceLocked(sequence, scope: scope, repo: repo, path: path)
    lock.unlock()
  }

  /// `operation`, coalesced with any concurrent construction of the same
  /// immutable folder index. Completion belongs to the unstructured task so
  /// a cancelled waiter cannot strand or duplicate it.
  public func fetchSnapshot(
    scope: String, repo: String, sequence: UInt64, path: String,
    operation: @escaping @Sendable () async throws -> Snapshot
  ) async throws -> Snapshot {
    let key = Key(scope: scope, repo: repo, sequence: sequence, path: path)
    enum FetchState {
      case cached(Snapshot)
      case running(SharedFetchFlight<Snapshot>, owner: Bool)
    }
    let state = lock.withLock {
      if let hit = snapshots[key] {
        return FetchState.cached(hit)
      }
      if let running = snapshotFetches[key] {
        return FetchState.running(running, owner: false)
      }
      let flight = SharedFetchFlight<Snapshot>()
      snapshotFetches[key] = flight
      return FetchState.running(flight, owner: true)
    }
    switch state {
    case .cached(let snapshot): return snapshot
    case .running(let flight, let owner):
      if owner {
        Task {
          do {
            let built = try await operation()
            self.storeSnapshot(built, scope: scope, repo: repo, sequence: sequence, path: path)
            self.finishSnapshotFetch(key)
            flight.finish(.success(built))
          } catch {
            self.finishSnapshotFetch(key)
            flight.finish(.failure(error))
          }
        }
      }
      return try await flight.value()
    }
  }

  private func finishSnapshotFetch(_ key: Key) {
    lock.lock()
    snapshotFetches.removeValue(forKey: key)
    lock.unlock()
  }

  public func store(
    _ items: [SnapshotFile], scope: String, repo: String, sequence: UInt64, path: String
  ) {
    lock.lock()
    storeLocked(items, scope: scope, repo: repo, sequence: sequence, path: path)
    lock.unlock()
  }

  /// `operation`, coalesced with any concurrent fetch of the same immutable
  /// answer. The task is deliberately not a child of the first caller: that
  /// caller's cancellation must not make every other workspace retry, and a
  /// completed fetch remains valid for every caller because the answer cannot
  /// change. Callers that arrive while it runs await the same flight; callers
  /// after it completes use the stored rows.
  public func fetch(
    scope: String, repo: String, sequence: UInt64, path: String,
    operation: @escaping @Sendable () async throws -> [SnapshotFile]
  ) async throws -> [SnapshotFile] {
    let key = Key(scope: scope, repo: repo, sequence: sequence, path: path)
    enum FetchState {
      case rows([SnapshotFile])
      case running(SharedFetchFlight<[SnapshotFile]>, owner: Bool)
    }
    let state = lock.withLock {
      if let hit = rows[key] {
        return FetchState.rows(hit)
      }
      if let running = fetches[key] {
        return FetchState.running(running, owner: false)
      }
      let flight = SharedFetchFlight<[SnapshotFile]>()
      fetches[key] = flight
      return FetchState.running(flight, owner: true)
    }
    switch state {
    case .rows(let cached): return cached
    case .running(let flight, let owner):
      if owner {
        Task {
          do {
            let fetched = try await operation()
            self.store(fetched, scope: scope, repo: repo, sequence: sequence, path: path)
            self.finishFetch(key)
            flight.finish(.success(fetched))
          } catch {
            self.finishFetch(key)
            flight.finish(.failure(error))
          }
        }
      }
      return try await flight.value()
    }
  }

  private func finishFetch(_ key: Key) {
    lock.lock()
    fetches.removeValue(forKey: key)
    lock.unlock()
  }

  /// Store rows with the lock already held.
  private func storeLocked(
    _ items: [SnapshotFile], scope: String, repo: String, sequence: UInt64, path: String
  ) {
    rows[Key(scope: scope, repo: repo, sequence: sequence, path: path)] = items
    noteSequenceLocked(sequence, scope: scope, repo: repo, path: path)
  }

  /// Sequence eviction is per lane: rows under different roots are
  /// independent coverages, while rows and indexes of one root at old
  /// sequences become unreachable once the fleet moves on.
  private func noteSequenceLocked(
    _ sequence: UInt64, scope: String, repo: String, path: String
  ) {
    let lane = "\(scope)\n\(repo)\n\(path)"
    let newestSequence = max(newest[lane] ?? 0, sequence)
    newest[lane] = newestSequence
    guard rows.count + snapshots.count > 8 else { return }
    let floor =
      newestSequence > Self.retainedSequenceWindow
      ? newestSequence - Self.retainedSequenceWindow
      : 0
    for candidate in Array(rows.keys)
    where candidate.sequence < floor && candidate.scope == scope
      && candidate.repo == repo && candidate.path == path
    {
      rows.removeValue(forKey: candidate)
    }
    for candidate in Array(snapshots.keys)
    where candidate.sequence < floor && candidate.scope == scope
      && candidate.repo == repo && candidate.path == path
    {
      snapshots.removeValue(forKey: candidate)
    }
  }
}

/// The daemon-wide memory copy of folder listings by tree id. A tree id
/// names immutable content, so one decoded copy is correct for every
/// workspace and every sequence that contains it — the same sharing the
/// content-addressed disk copy already provides. Eviction is safe for the
/// same reason: the JSON document is in the shared cache directory.
public final class SharedTreeListings: @unchecked Sendable {
  public static let shared = SharedTreeListings()

  private struct Key: Hashable {
    var scope: String
    var treeId: String
  }

  private let lock = NSLock()
  private var listings: [Key: Listing] = [:]
  /// Insertion order for bounded eviction; a reinserted listing moves to
  /// the back so hot folders survive.
  private var order: [Key] = []

  /// Beyond this many folders the memory copy drops its older half. The
  /// disk copies stay, so this trades a rare re-decode for a daemon that
  /// cannot grow without bound on a monorepo with very many directories.
  private static let memoryLimit = 100_000

  private init() {}

  /// Scoped like the snapshot rows: a tree id is content-addressed within
  /// the repository one store mirrors, but a test harness with colliding
  /// fake ids must not share answers between scratch stores.
  public func listing(scope: String, treeId: String) -> Listing? {
    lock.lock()
    defer { lock.unlock() }
    return listings[Key(scope: scope, treeId: treeId)]
  }

  public func remember(_ entries: Listing, scope: String, treeId: String) {
    lock.lock()
    defer { lock.unlock() }
    let key = Key(scope: scope, treeId: treeId)
    if listings[key] == nil {
      order.append(key)
    }
    listings[key] = entries
    guard order.count > Self.memoryLimit else { return }
    let dropCount = order.count / 2
    for id in order.prefix(dropCount) {
      listings.removeValue(forKey: id)
    }
    order.removeFirst(dropCount)
  }
}
