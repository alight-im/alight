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

  public func store(
    _ items: [SnapshotFile], scope: String, repo: String, sequence: UInt64, path: String
  ) {
    lock.lock()
    defer { lock.unlock() }
    rows[Key(scope: scope, repo: repo, sequence: sequence, path: path)] = items
    let lane = "\(scope)\n\(repo)\n\(path)"
    let newestSequence = max(newest[lane] ?? 0, sequence)
    newest[lane] = newestSequence
    guard rows.count > 8 else { return }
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
