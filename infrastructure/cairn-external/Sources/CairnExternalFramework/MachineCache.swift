//! The machine cache as one thing: the blob store every workspace shares,
//! the snapshot lists, and the records workspaces leave behind. A survey
//! measures it, a plan applies `CachePolicy` to it, and a trim carries the
//! plan out. Workspace files are never touched; folders that may hold
//! edits are only reported.

import CairnAPIExternalFramework
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// The machine cache under one Cairn home (see
/// `docs/MACHINE-CACHE-AND-FSKIT.md`).
public struct MachineCache: Sendable {
  /// The Cairn home the cache lives in.
  public let store: LocalStore
  /// The limits a trim applies.
  public let policy: CachePolicy

  /// Records and temporary files younger than this are left alone: a
  /// workspace being mounted right now writes its lock before its record.
  static let strayFileMinimumAge: TimeInterval = 24 * 60 * 60

  public init(store: LocalStore, policy: CachePolicy) {
    self.store = store
    self.policy = policy
  }

  // MARK: - what the cache holds

  /// One blob in the store.
  public struct BlobRecord: Sendable, Equatable {
    public var id: String
    public var file: URL
    /// Its length in bytes.
    public var size: UInt64
    /// When a Cairn process last served it (`BlobCache` keeps the access
    /// time current).
    public var lastUse: Date
    /// Made on this machine (`BlobCache.store`): the server may not have it.
    public var isLocal: Bool
  }

  /// One kept snapshot list.
  public struct SnapshotRecord: Sendable, Equatable {
    public var file: URL
    /// The sanitized repository name, `nil` for a file Cairn no longer
    /// reads (a Rust-era `.json` list, a temporary file).
    public var repo: String?
    public var sequence: UInt64?
    /// The list's prefix hash (`fnvHash` of the folder it lists).
    public var prefixHash: String?
    public var size: UInt64
  }

  /// One immutable folder listing kept by tree id. These are content
  /// addressed, so every one can be downloaded again; keeping them is only
  /// a latency optimization, never correctness state.
  public struct TreeListingRecord: Sendable, Equatable {
    public var file: URL
    public var size: UInt64
    /// When a Cairn process last served the listing (`View` keeps the
    /// access time current).
    public var lastUse: Date
  }

  /// A file under `workspaces/` with no workspace record.
  public struct StrayRecord: Sendable, Equatable {
    public var file: URL
    public var size: UInt64
  }

  /// Everything the cache holds, measured.
  public struct Survey: Sendable {
    public var blobs: [BlobRecord] = []
    /// Interrupted downloads (`<id>.<pid>.part`).
    public var partialBlobs: [StrayRecord] = []
    public var snapshots: [SnapshotRecord] = []
    /// Immutable folder listings under `snapshots/trees`.
    public var treeListings: [TreeListingRecord] = []
    public var strayRecords: [StrayRecord] = []
    /// Backing folders (`<id>.files`) of workspaces no longer on record:
    /// they may hold edits, so they are reported, never removed.
    public var unclaimedBackingFolders: [URL] = []
    /// Free space on the cache's volume, when the system reports it.
    public var availableBytes: UInt64?

    public var blobBytes: UInt64 { blobs.reduce(0) { $0 + $1.size } }
    public var snapshotBytes: UInt64 { snapshots.reduce(0) { $0 + $1.size } }
    public var treeListingBytes: UInt64 { treeListings.reduce(0) { $0 + $1.size } }
  }

  /// Measures the cache.
  public func survey() -> Survey {
    var survey = Survey()
    let blobs = store.blobsDirectory
    for shard in listDirectory(blobs) ?? [] {
      let shardDirectory = blobs.appendingPathComponent(shard, isDirectory: true)
      for name in listDirectory(shardDirectory) ?? [] {
        let file = shardDirectory.appendingPathComponent(name)
        guard let status = statusOf(file), status.isFile else { continue }
        if isBlobId(name) {
          survey.blobs.append(
            BlobRecord(
              id: name, file: file, size: status.size, lastUse: status.accessed,
              isLocal: hasXattr(file, BlobCache.localAttribute)))
        } else if name.hasSuffix(".part"),
          Date().timeIntervalSince(status.modified) > Self.strayFileMinimumAge
        {
          survey.partialBlobs.append(StrayRecord(file: file, size: status.size))
        }
      }
    }
    for name in listDirectory(store.snapshotsDirectory) ?? [] {
      let file = store.snapshotsDirectory.appendingPathComponent(name)
      guard let status = statusOf(file), status.isFile else { continue }
      survey.snapshots.append(Self.snapshotRecord(file: file, size: status.size))
    }
    let treeRoot = store.snapshotsDirectory.appendingPathComponent("trees", isDirectory: true)
    for firstShard in listDirectory(treeRoot) ?? [] {
      let firstDirectory = treeRoot.appendingPathComponent(firstShard, isDirectory: true)
      for secondShard in listDirectory(firstDirectory) ?? [] {
        let secondDirectory = firstDirectory.appendingPathComponent(secondShard, isDirectory: true)
        for name in listDirectory(secondDirectory) ?? [] {
          let file = secondDirectory.appendingPathComponent(name)
          guard let status = statusOf(file), status.isFile else { continue }
          survey.treeListings.append(
            TreeListingRecord(file: file, size: status.size, lastUse: status.accessed))
        }
      }
    }
    let records = Set(store.loadWorkspaces().map(\.id))
    for name in listDirectory(store.workspacesDirectory) ?? [] {
      let file = store.workspacesDirectory.appendingPathComponent(name)
      guard let status = statusOf(file) else { continue }
      let isTemporary = name.hasPrefix(".") && name.contains(".tmp")
      let workspaceId = String(name.prefix { $0 != "." })
      let claimed = !isTemporary && records.contains(workspaceId)
      if claimed || name == ".DS_Store" { continue }
      if status.isDirectory {
        if name.hasSuffix(".files") { survey.unclaimedBackingFolders.append(file) }
        continue
      }
      // Records themselves are never stray: a record that fails to decode
      // is a workspace this client cannot read, not garbage.
      if name.hasSuffix(".kten") || name.hasSuffix(".json") { continue }
      guard Date().timeIntervalSince(status.modified) > Self.strayFileMinimumAge else { continue }
      survey.strayRecords.append(StrayRecord(file: file, size: status.size))
    }
    survey.availableBytes = availableSpace(at: store.home)
    return survey
  }

  /// `<repo>-<sequence>-<prefix hash>.kten`, read from the right because a
  /// sanitized repository name may hold dashes.
  static func snapshotRecord(file: URL, size: UInt64) -> SnapshotRecord {
    let name = file.lastPathComponent
    var record = SnapshotRecord(file: file, repo: nil, sequence: nil, prefixHash: nil, size: size)
    guard name.hasSuffix(".kten") else { return record }
    let parts = name.dropLast(".kten".count).split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count >= 3,
      let prefixHash = parts.last, prefixHash.count == 16,
      prefixHash.allSatisfy(\.isHexDigit),
      let sequence = UInt64(parts[parts.count - 2])
    else { return record }
    record.repo = parts.dropLast(2).joined(separator: "-")
    record.sequence = sequence
    record.prefixHash = String(prefixHash)
    return record
  }

  // MARK: - what must stay

  /// Blobs no trim may remove while these workspaces exist: every blob a
  /// sync waiting on conflicts names — the three sides of each conflict
  /// and what an abort restores, which may exist nowhere else.
  public static func pinnedBlobs(in workspaces: [WorkspaceState]) -> Set<String> {
    var pinned = Set<String>()
    for state in workspaces {
      guard let merge = state.merge else { continue }
      for conflict in merge.conflicts.values {
        for side in [conflict.base, conflict.ours, conflict.theirs] {
          if let side { pinned.insert(side) }
        }
      }
      for case .some(let blob) in merge.restore.values {
        pinned.insert(blob)
      }
    }
    return pinned
  }

  /// The blobs of the files under every pinned folder (`cairn pin`), at
  /// each workspace's base, from the snapshot list kept on disk. A list
  /// not on disk pins nothing until the daemon has fetched it.
  func pinnedFolderBlobs(in workspaces: [WorkspaceState]) -> Set<String> {
    var pinned = Set<String>()
    for state in workspaces where !state.pinned.isEmpty {
      guard
        let snapshot = store.loadSnapshot(repo: state.repo, sequence: state.base, prefix: state.prefix)
      else { continue }
      for item in snapshot.items where !item.link {
        if state.pinned.contains(where: { folder in
          folder.isEmpty || item.path == folder || item.path.hasPrefix(folder + "/")
        }) {
          pinned.insert(item.blob)
        }
      }
    }
    return pinned
  }

  /// The sequences whose lists every workspace still needs, by sanitized
  /// repository: each base, and the base an abort would go back to.
  static func neededSequences(in workspaces: [WorkspaceState]) -> [String: Set<UInt64>] {
    var needed: [String: Set<UInt64>] = [:]
    for state in workspaces {
      needed[sanitize(state.repo), default: []].insert(state.base)
      if let from = state.merge?.from {
        needed[sanitize(state.repo), default: []].insert(from)
      }
    }
    return needed
  }

  // MARK: - the plan

  /// What a trim removes.
  public struct Plan: Sendable {
    /// Least recently used first.
    public var evictedBlobs: [BlobRecord] = []
    public var removedSnapshots: [SnapshotRecord] = []
    /// Least recently used folder listings beyond the cache's bound.
    public var removedTreeListings: [TreeListingRecord] = []
    public var removedStrayFiles: [StrayRecord] = []
    /// Blobs that stay whatever the limit says (pinned or made here).
    public var pinnedBlobs: [BlobRecord] = []

    public var evictedBytes: UInt64 { evictedBlobs.reduce(0) { $0 + $1.size } }
    public var snapshotBytes: UInt64 { removedSnapshots.reduce(0) { $0 + $1.size } }
    public var treeListingBytes: UInt64 { removedTreeListings.reduce(0) { $0 + $1.size } }
    public var strayBytes: UInt64 { removedStrayFiles.reduce(0) { $0 + $1.size } }
    public var freedBytes: UInt64 { evictedBytes + snapshotBytes + treeListingBytes + strayBytes }
  }

  /// Applies the policy to a survey. `pinned` adds blobs the caller knows
  /// are in use.
  public func plan(
    _ survey: Survey, workspaces: [WorkspaceState], pinned extraPins: Set<String> = []
  ) -> Plan {
    var plan = Plan()
    plan.removedStrayFiles = survey.strayRecords + survey.partialBlobs

    // Snapshot lists: the bases on this machine, plus the newest few per
    // repository and prefix.
    let needed = Self.neededSequences(in: workspaces)
    var groups: [String: [SnapshotRecord]] = [:]
    for record in survey.snapshots {
      guard let repo = record.repo, let prefixHash = record.prefixHash else {
        plan.removedSnapshots.append(record)
        continue
      }
      groups["\(repo)\u{0}\(prefixHash)", default: []].append(record)
    }
    for records in groups.values {
      let newestFirst = records.sorted { ($0.sequence ?? 0) > ($1.sequence ?? 0) }
      for (rank, record) in newestFirst.enumerated() {
        guard let repo = record.repo, let sequence = record.sequence else { continue }
        let isNeeded = needed[repo]?.contains(sequence) == true
        if !isNeeded && rank >= policy.newestSnapshotsKept {
          plan.removedSnapshots.append(record)
        }
      }
    }

    // Folder listings by tree id are immutable cache. Keep the recently
    // used bounded set; anything older downloads again when it is needed.
    let treeListingsKept = max(0, policy.treeListingsKept)
    let newestFirstTreeListings = survey.treeListings.sorted {
      if $0.lastUse != $1.lastUse { return $0.lastUse > $1.lastUse }
      return $0.file.path(percentEncoded: false) < $1.file.path(percentEncoded: false)
    }
    if newestFirstTreeListings.count > treeListingsKept {
      plan.removedTreeListings = Array(newestFirstTreeListings.dropFirst(treeListingsKept))
    }

    // Blobs: least recently used first, until the store is under its limit
    // and the volume keeps its floor (counting what the steps above free).
    let pins = Self.pinnedBlobs(in: workspaces)
      .union(pinnedFolderBlobs(in: workspaces))
      .union(extraPins)
    var candidates: [BlobRecord] = []
    for blob in survey.blobs {
      if blob.isLocal || pins.contains(blob.id) {
        plan.pinnedBlobs.append(blob)
      } else {
        candidates.append(blob)
      }
    }
    candidates.sort { $0.lastUse < $1.lastUse }
    let total = survey.blobBytes
    let budget = policy.budget(cached: total, available: survey.availableBytes)
    var toFree = total > budget ? total - budget : 0
    if let available = survey.availableBytes {
      let afterOtherRemovals = available + plan.snapshotBytes + plan.treeListingBytes + plan.strayBytes
      if afterOtherRemovals < policy.freeSpaceFloor {
        toFree = max(toFree, policy.freeSpaceFloor - afterOtherRemovals)
      }
    }
    var freed: UInt64 = 0
    for blob in candidates where freed < toFree {
      plan.evictedBlobs.append(blob)
      freed += blob.size
    }
    return plan
  }

  // MARK: - the trim

  /// What a trim did.
  public struct Outcome: Sendable, Equatable {
    public var evictedBlobs = 0
    public var evictedBytes: UInt64 = 0
    /// Blobs left because a reader held them open.
    public var blobsInUse = 0
    public var removedSnapshots = 0
    public var snapshotBytes: UInt64 = 0
    public var removedTreeListings = 0
    public var treeListingBytes: UInt64 = 0
    public var removedStrayFiles = 0
    public var strayBytes: UInt64 = 0
    /// Files that could not be removed, with why.
    public var failures: [String] = []

    public var freedBytes: UInt64 { evictedBytes + snapshotBytes + treeListingBytes + strayBytes }
  }

  /// Carries a plan out. A blob is removed only under an exclusive lock, so
  /// one a reader holds open (`BlobCache.openForReading`) stays.
  public func trim(_ plan: Plan) -> Outcome {
    var outcome = Outcome()
    let index = CacheIndex(store: store)
    for blob in plan.evictedBlobs {
      switch BlobCache.removeUnlessOpen(blob.file) {
      case .removed:
        outcome.evictedBlobs += 1
        outcome.evictedBytes += blob.size
        index.removed(size: blob.size)
      case .inUse:
        outcome.blobsInUse += 1
      case .failed(let reason):
        outcome.failures.append(reason)
      }
    }
    for snapshot in plan.removedSnapshots {
      if removeFile(snapshot.file, failures: &outcome.failures) {
        outcome.removedSnapshots += 1
        outcome.snapshotBytes += snapshot.size
      }
    }
    for listing in plan.removedTreeListings {
      if removeFile(listing.file, failures: &outcome.failures) {
        outcome.removedTreeListings += 1
        outcome.treeListingBytes += listing.size
        index.removed(size: listing.size)
        removeEmptyTreeShardDirectories(of: listing.file)
      }
    }
    for stray in plan.removedStrayFiles {
      if removeFile(stray.file, failures: &outcome.failures) {
        outcome.removedStrayFiles += 1
        outcome.strayBytes += stray.size
      }
    }
    return outcome
  }

  /// Survey, plan and trim in one step: `cairn cache trim`. It measures
  /// the whole cache, so it also sets the eviction index's ledger to what
  /// it measured (and builds the index on a home from before it).
  @discardableResult
  public func trim(workspaces: [WorkspaceState], pinned: Set<String> = []) -> Outcome {
    let measured = survey()
    let index = CacheIndex(store: store)
    if index.exists {
      index.setBytes(measured.blobBytes + measured.treeListingBytes)
    } else {
      index.rebuild(from: measured)
    }
    return trim(plan(measured, workspaces: workspaces, pinned: pinned))
  }

  // MARK: - per workspace

  /// What Cairn keeps on this machine for one workspace, beside the shared
  /// cache. Its folder's own files (sources it changed, build output) are
  /// the workspace's, not Cairn's, and are not measured here.
  public struct WorkspaceUsage: Sendable, Equatable {
    public var id: String
    public var repo: String
    public var root: String
    /// The record (`<id>.kten`).
    public var recordBytes: UInt64
    /// The file-hash cache (`<id>.hashes`), rebuilt when lost.
    public var hashBytes: UInt64
    /// The snapshot list of its base, shared by every workspace on that base.
    public var baseSnapshot: String?

    public var bytes: UInt64 { recordBytes + hashBytes }
  }

  /// Per-workspace usage: a few `lstat`s per workspace.
  public func workspaceUsage(_ workspaces: [WorkspaceState]) -> [WorkspaceUsage] {
    workspaces.map { state in
      WorkspaceUsage(
        id: state.id, repo: state.repo, root: state.root,
        recordBytes: statusOf(store.workspaceFile(id: state.id))?.size ?? 0,
        hashBytes: statusOf(store.hashesFile(id: state.id))?.size ?? 0,
        baseSnapshot: "\(sanitize(state.repo))@\(state.base)")
    }
  }

  // MARK: - routine maintenance

  /// Partial downloads older than this belong to a process that is gone.
  static let partialMinimumAge: TimeInterval = 60 * 60

  /// What the daemon's routine maintenance did.
  public struct Maintenance: Sendable, Equatable {
    /// The eviction, when the cache was over its budget.
    public var eviction = CacheIndex.Eviction()
    /// The budget the cache was held to, and what it held before.
    public var budget: UInt64 = 0
    public var cachedBefore: UInt64 = 0
    public var removedSnapshots = 0
    public var snapshotBytes: UInt64 = 0
    public var removedStrayFiles = 0
    public var strayBytes: UInt64 = 0
    /// Whether this run built the index (once per home).
    public var rebuiltIndex = false

    public var freedBytes: UInt64 { eviction.removedBytes + snapshotBytes + strayBytes }
  }

  /// The daemon's routine maintenance, costing what it removes rather than
  /// what the cache holds:
  ///
  /// - least recently used blobs and folder listings go through the
  ///   eviction index until the cache is within its budget (never a blob a
  ///   conflict, a pinned folder or this machine needs, never one open);
  /// - snapshot lists no workspace needs go (the list folder holds a few per
  ///   repository);
  /// - records of gone workspaces and partial downloads of dead processes go.
  ///
  /// Only the first run on a home from before the index measures the whole
  /// cache, to build it.
  public func maintain(workspaces: [WorkspaceState]) -> Maintenance {
    var outcome = Maintenance()
    let index = CacheIndex(store: store)
    if !index.exists {
      index.rebuild(from: survey())
      outcome.rebuiltIndex = true
    }

    // Snapshot lists and stray records: small folders, listed whole.
    var small = Survey()
    for name in listDirectory(store.snapshotsDirectory) ?? [] {
      let file = store.snapshotsDirectory.appendingPathComponent(name)
      guard let status = statusOf(file), status.isFile else { continue }
      small.snapshots.append(Self.snapshotRecord(file: file, size: status.size))
    }
    small.strayRecords = strayRecords(workspaces: workspaces)
    let partials = BlobCache.partialDirectory(in: store.blobsDirectory)
    for name in listDirectory(partials) ?? [] {
      let file = partials.appendingPathComponent(name)
      guard let status = statusOf(file), status.isFile,
        Date().timeIntervalSince(status.modified) > Self.partialMinimumAge
      else { continue }
      small.partialBlobs.append(StrayRecord(file: file, size: status.size))
    }
    let smallPlan = plan(small, workspaces: workspaces)
    let smallOutcome = trim(smallPlan)
    outcome.removedSnapshots = smallOutcome.removedSnapshots
    outcome.snapshotBytes = smallOutcome.snapshotBytes
    outcome.removedStrayFiles = smallOutcome.removedStrayFiles
    outcome.strayBytes = smallOutcome.strayBytes

    // The budget: one ledger read and one `statvfs`.
    let cached = index.bytes()
    let available = availableSpace(at: store.home)
    outcome.cachedBefore = cached
    outcome.budget = policy.budget(cached: cached, available: available)
    let toFree = policy.bytesToFree(cached: cached, available: available)
    guard toFree > 0 else { return outcome }
    let pins = Self.pinnedBlobs(in: workspaces).union(pinnedFolderBlobs(in: workspaces))
    outcome.eviction = index.evict(bytesToFree: toFree) { relative in
      let name = (relative as NSString).lastPathComponent
      if pins.contains(name) { return true }
      // A blob made here may have been downloaded first and journaled then.
      return relative.hasPrefix("blobs/")
        && hasXattr(index.root.appendingPathComponent(relative), BlobCache.localAttribute)
    }
    return outcome
  }

  /// Files under `workspaces/` that no workspace record claims and that are
  /// old enough not to belong to a mount in progress: one listing of a
  /// folder that holds a few files per workspace.
  func strayRecords(workspaces: [WorkspaceState]) -> [StrayRecord] {
    let records = Set(workspaces.map(\.id))
    var strays: [StrayRecord] = []
    for name in listDirectory(store.workspacesDirectory) ?? [] {
      let file = store.workspacesDirectory.appendingPathComponent(name)
      guard let status = statusOf(file), !status.isDirectory else { continue }
      let isTemporary = name.hasPrefix(".") && name.contains(".tmp")
      let workspaceId = String(name.prefix { $0 != "." })
      if (!isTemporary && records.contains(workspaceId)) || name == ".DS_Store" { continue }
      if name.hasSuffix(".kten") || name.hasSuffix(".json") { continue }
      guard Date().timeIntervalSince(status.modified) > Self.strayFileMinimumAge else { continue }
      strays.append(StrayRecord(file: file, size: status.size))
    }
    return strays
  }

  private func removeFile(_ file: URL, failures: inout [String]) -> Bool {
    if unlink(file.path(percentEncoded: false)) == 0 || errno == ENOENT { return true }
    failures.append("remove \(file.path(percentEncoded: false)): \(String(cString: strerror(errno)))")
    return false
  }

  /// Removes the tree cache's two shard directories when the file just
  /// removed was their last entry. `rmdir` refuses a non-empty directory,
  /// so a listing written concurrently is never taken with it.
  private func removeEmptyTreeShardDirectories(of file: URL) {
    let secondShard = file.deletingLastPathComponent()
    _ = rmdir(secondShard.path(percentEncoded: false))
    _ = rmdir(secondShard.deletingLastPathComponent().path(percentEncoded: false))
  }
}

// MARK: - file status

/// The parts of `lstat` the cache needs.
struct CacheFileStatus {
  var isFile: Bool
  var isDirectory: Bool
  var size: UInt64
  var accessed: Date
  var modified: Date
}

/// `lstat(2)`, or `nil` when the file is gone.
func statusOf(_ file: URL) -> CacheFileStatus? {
  var raw = stat()
  guard lstat(file.path(percentEncoded: false), &raw) == 0 else { return nil }
  let type = raw.st_mode & S_IFMT
  #if canImport(Darwin)
    let accessed = raw.st_atimespec
    let modified = raw.st_mtimespec
  #else
    let accessed = raw.st_atim
    let modified = raw.st_mtim
  #endif
  func date(_ time: timespec) -> Date {
    Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
  }
  return CacheFileStatus(
    isFile: type == S_IFREG, isDirectory: type == S_IFDIR, size: UInt64(raw.st_size),
    accessed: date(accessed), modified: date(modified))
}

/// The space an unprivileged process may still use on `url`'s volume.
func availableSpace(at url: URL) -> UInt64? {
  var raw = statvfs()
  guard statvfs(url.path(percentEncoded: false), &raw) == 0 else { return nil }
  return UInt64(raw.f_bavail) * UInt64(raw.f_frsize)
}
