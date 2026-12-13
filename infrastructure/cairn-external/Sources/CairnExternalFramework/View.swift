import CairnAPIExternalFramework
import Foundation

/// A repository's folders at a sequence, as one workspace sees them. A
/// workspace may cover only one path of the monorepo: folders above that
/// path show just the way down to it, folders beside it do not appear —
/// Rust `view.rs`.

/// One folder member, Rust `view::Entry`.
public struct ViewEntry: Sendable, Equatable {
  public var name: String
  /// `file`, `dir` or `link` (a symbolic link; `id` is its target's blob).
  public var kind: String
  /// Blob id for files, tree id for folders.
  public var id: String
  public var executable: Bool
  public var size: UInt64?
  /// A link's target, verbatim, once the workspace has fetched it (see
  /// `Workspace.withLinkTargets`); never sent anywhere.
  public var linkTarget: Data?

  public init(
    name: String, kind: String, id: String,
    executable: Bool = false, size: UInt64? = nil
  ) {
    // Names and blob ids repeat across every workspace viewing one
    // repository; interning keeps the bytes once per daemon instead of
    // once per workspace per decode.
    self.name = StringInterner.intern(name)
    self.kind = kind
    self.id = StringInterner.intern(id)
    self.executable = executable
    self.size = size
  }

  /// Rust `Entry::is_dir`.
  public var isDirectory: Bool {
    kind == "dir"
  }

  /// A symbolic link.
  public var isLink: Bool {
    kind == "link"
  }
}

extension ViewEntry: Codable {
  private enum CodingKeys: String, CodingKey {
    case name, kind, id, executable, size
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    name = StringInterner.intern(try container.decode(String.self, forKey: .name))
    kind = try container.decode(String.self, forKey: .kind)
    id = StringInterner.intern(try container.decode(String.self, forKey: .id))
    // serde `#[serde(default)]`: absent means false.
    executable = try container.decodeIfPresent(Bool.self, forKey: .executable) ?? false
    size = try container.decodeIfPresent(UInt64.self, forKey: .size)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(name, forKey: .name)
    try container.encode(kind, forKey: .kind)
    try container.encode(id, forKey: .id)
    try container.encode(executable, forKey: .executable)
    // serde writes `Option<u64>` as an explicit `null`, never absent.
    if let size {
      try container.encode(size, forKey: .size)
    } else {
      try container.encodeNil(forKey: .size)
    }
  }
}

/// The entries of one folder at one sequence — Rust `view::Listing`
/// (`Arc<Vec<Entry>>`; the value type is already immutable and shared).
public typealias Listing = [ViewEntry]

/// Every folder of a repository at one sequence, by folder path — Rust
/// `view::Snapshot`.
///
/// The compact form keeps the server's file rows once and indexes their parent
/// folders numerically. Materializing one folder's `ViewEntry` array happens
/// only when that folder is inspected. The old representation built those
/// arrays for every folder up front, doubling large monorepo snapshots and
/// keeping hundreds of megabytes alive after a scan.
public struct Snapshot: Sequence, Sendable {
  /// A direct child of a folder. Exactly one index is nonnegative: file rows
  /// point at `items`, folders at `directoryPaths`.
  private struct ChildReference: Sendable {
    var itemIndex: Int
    var directoryIndex: Int
  }

  /// File rows at this sequence. Their path and blob strings are the single
  /// retained copy; entries materialized from them share those strings.
  private var items: [SnapshotFile]
  /// Every directory path, index `0` always the root (`""`).
  private var directoryPaths: [String]
  /// Reverse index of `directoryPaths`.
  private var directoryIds: [String: Int]
  /// Direct children of the directory with the same index.
  private var children: [[ChildReference]]

  public typealias Element = (key: String, value: [ViewEntry])

  /// Build the folder index from file rows. Rows are normally already sorted
  /// by the server; only an unsorted answer pays for a sort.
  public init(items unorderedItems: [SnapshotFile]) {
    var ordered = unorderedItems
    if unorderedItems.count > 1 {
      var sortedAlready = true
      var previous = unorderedItems[0].path
      for item in unorderedItems.dropFirst() {
        if item.path < previous {
          sortedAlready = false
          break
        }
        previous = item.path
      }
      if !sortedAlready {
        ordered = unorderedItems.sorted { $0.path < $1.path }
      }
    }

    var paths = [""]
    var ids: [String: Int] = ["": 0]
    var childLists: [[ChildReference]] = [[]]

    func ensureDirectory(_ directory: String) -> Int {
      if let existing = ids[directory] { return existing }
      let parentId = ensureDirectory(parent(directory))
      let id = paths.count
      paths.append(directory)
      ids[directory] = id
      childLists.append([])
      childLists[parentId].append(ChildReference(itemIndex: -1, directoryIndex: id))
      return id
    }

    for (index, item) in ordered.enumerated() {
      let directoryId = ensureDirectory(parent(item.path))
      childLists[directoryId].append(ChildReference(itemIndex: index, directoryIndex: -1))
    }

    items = ordered
    directoryPaths = paths
    directoryIds = ids
    children = childLists
  }

  /// The direct entries of `directory`, materialized on demand. `nil` means
  /// the sequence has no such folder, matching dictionary lookup in the old
  /// representation.
  public subscript(directory: String) -> [ViewEntry]? {
    guard let directoryId = directoryIds[directory] else { return nil }
    return children[directoryId].map { child in
      if child.itemIndex >= 0 {
        let item = items[child.itemIndex]
        return ViewEntry(
          name: Self.name(of: item.path), kind: item.link ? "link" : "file", id: item.blob,
          executable: item.executable, size: item.size)
      }
      return ViewEntry(
        name: Self.name(of: directoryPaths[child.directoryIndex]), kind: "dir", id: "")
    }
  }

  /// Number of folder listings in the snapshot. This matches the count of
  /// the dictionary representation it replaces.
  public var count: Int { directoryPaths.count }

  /// Number of file rows the index retains. The shared cache weighs entries
  /// by this count: one tiny pathspec answer and one monorepo answer must not
  /// cost the same against the daemon's memory bound.
  public var fileCount: Int { items.count }

  /// The last path component. Paths entering Cairn use `/` on every system.
  private static func name(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }
    return String(path[path.index(after: slash)...])
  }

  public struct Iterator: IteratorProtocol, Sendable {
    fileprivate var snapshot: Snapshot
    fileprivate var nextDirectory = 0

    public mutating func next() -> Element? {
      guard nextDirectory < snapshot.directoryPaths.count else { return nil }
      let directory = snapshot.directoryPaths[nextDirectory]
      nextDirectory += 1
      return (key: directory, value: snapshot[directory] ?? [])
    }
  }

  public func makeIterator() -> Iterator {
    Iterator(snapshot: self)
  }
}

/// A repository's folders at a sequence — Rust `view::View`.
public actor View {
  /// The repository name, Rust `View::repo`.
  public let repo: String
  /// The workspace's path within it, Rust `View::prefix`.
  public let prefix: String
  /// Where the per-sequence file lists are kept on disk.
  public let store: LocalStore
  /// The namespace the daemon-wide memory caches mirror: one daemon's
  /// store home is one coherent cache universe, while separate scratch
  /// stores (tests) must never share fake immutable answers.
  private nonisolated var cacheScope: String { store.home.path(percentEncoded: false) }
  /// Listings are immutable per sequence. They are cached while the
  /// workspace stays near that sequence and dropped once it has moved on:
  /// "cached for good" multiplied by a monorepo scan per sync round is what
  /// bloated fleet daemons to gigabytes before eviction existed.
  private var listings: [ListingKey: Listing] = [:]
  /// Highest sequence any cached answer belongs to, the trigger for
  /// dropping answers from sequences the workspace has moved past.
  private var highestSequence: UInt64 = 0

  /// Notes activity at `sequence` and, when it is a new high, drops cached
  /// per-sequence answers outside the newest few distinct sequences. The
  /// window counts distinct sequences rather than sequence distance: a
  /// fleet lane's base advances by a few landings per sync while main may
  /// race hundreds ahead, and a sync in progress still reads the sequence
  /// it started at.
  private func noteSequence(_ sequence: UInt64) {
    guard sequence > highestSequence else { return }
    highestSequence = sequence
    var sequences = Set<UInt64>()
    for key in listings.keys { sequences.insert(key.sequence) }
    for key in snapshots.keys { sequences.insert(key) }
    guard sequences.count > 3 else { return }
    let floor = sequences.sorted().suffix(3).first ?? 0
    for key in Array(listings.keys) where key.sequence < floor {
      listings.removeValue(forKey: key)
    }
    for key in Array(snapshots.keys) where key < floor {
      snapshots.removeValue(forKey: key)
    }
  }
  /// Every folder at a sequence from one request (see `snapshot`). Partial
  /// coverages deliberately stay only in the daemon-wide cache: pinning every
  /// dirty-path combination again in every workspace would defeat that
  /// cache's memory bound, while the shared lookup is already a dictionary
  /// hit when the immutable answer is hot.
  private var snapshots: [UInt64: Snapshot] = [:]

  private struct ListingKey: Hashable {
    var sequence: UInt64
    var directory: String
  }

  /// How a folder relates to the workspace's path — Rust `Scope`.
  enum Scope: Equatable {
    /// Inside the path (or the path is the whole repository):
    /// everything.
    case all
    /// Above the path: only the next folder on the way down.
    case only(String)
    /// Beside the path: nothing.
    case nothing
  }

  /// `View::new(repo, prefix)` — `prefix` is the workspace's path within
  /// the repository.
  public init(repo: String, prefix: String, store: LocalStore = LocalStore()) {
    self.repo = repo
    self.prefix = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    self.store = store
  }

  nonisolated func scope(of directory: String) -> Scope {
    let prefix = self.prefix
    if prefix.isEmpty || directory == prefix
      || directory.hasPrefix("\(prefix)/")
    {
      return .all
    }
    let rest =
      directory.isEmpty
      ? prefix
      : prefix.hasPrefix("\(directory)/")
        ? String(prefix.dropFirst(directory.count + 1))
        : nil
    guard let rest else { return .nothing }
    return .only(rest.split(separator: "/").first.map(String.init) ?? rest)
  }

  /// Whether `path` (a file or folder) is part of this workspace — Rust
  /// `View::covers`.
  public nonisolated func covers(_ path: String) -> Bool {
    let prefix = self.prefix
    return prefix.isEmpty || path == prefix || path.hasPrefix("\(prefix)/")
      || prefix.hasPrefix("\(path)/")
  }

  /// The entries of folder `directory` at `sequence`; empty when it does
  /// not exist — Rust `View::list`.
  public func list(
    api: any WorkspaceApi, at sequence: UInt64, directory: String
  ) async throws -> Listing {
    let only: String?
    switch scope(of: directory) {
    case .nothing: return []
    case .all: only = nil
    case .only(let name): only = name
    }
    let all = try await raw(api: api, at: sequence, directory: directory)
    guard let only else { return all }
    return all.filter { $0.name == only && $0.isDirectory }
  }

  /// The uncached-then-cached listing fetch — Rust `View::raw`.
  ///
  /// A folder is fetched by its tree id where the server allows it: a tree
  /// id names content, so a folder that did not change between two
  /// sequences is never fetched again, and the cost of moving to a new
  /// sequence follows the folders that changed, not the repository's size.
  private func raw(
    api: any WorkspaceApi, at sequence: UInt64, directory: String
  ) async throws -> Listing {
    let key = ListingKey(sequence: sequence, directory: directory)
    if let hit = listings[key] {
      return hit
    }
    if treesById, !directory.isEmpty,
      let treeId = try await treeId(api: api, at: sequence, directory: directory)
    {
      if let entries = try await listing(api: api, treeId: treeId) {
        listings[key] = entries
        noteSequence(sequence)
        return entries
      }
    }
    let entries: Listing
    do {
      let answer = try await api.get(
        "/repos/\(percentEncode(repo))/tree?path=\(percentEncode(directory))&at=\(sequence)"
      )
      entries = try (answer["entries"] ?? .null).decoded(Listing.self)
      if case .string(let treeId)? = answer["id"], !treeId.isEmpty {
        remember(entries, treeId: treeId)
      }
    } catch {
      // A folder that does not exist at this sequence lists empty.
      guard String(describing: error).contains("not found") else { throw error }
      entries = []
    }
    listings[key] = entries
    noteSequence(sequence)
    return entries
  }

  // -- folders by tree id --------------------------------------------------------

  /// Off once the server refuses folders by id (an older server, or an
  /// account that may not read the whole repository): listings go by path.
  private var treesById = true
  /// Whether one immutable tree listing has already been answered. Then a
  /// later missing tree id is evidence about that foreign or stale id, not
  /// evidence that the server forgot the route, so one copied marker must not
  /// disable every other workspace fill by immutable id.
  private var treeIdRouteProven = false

  /// The tree id of `directory` at `sequence`, from its parent's listing
  /// (itself found by tree id); nil when the folder has none to give.
  private func treeId(api: any WorkspaceApi, at sequence: UInt64, directory: String) async throws
    -> String?
  {
    let parts = directory.split(separator: "/")
    guard let name = parts.last else { return nil }
    let parentPath = parts.dropLast().joined(separator: "/")
    let parentListing = try await raw(api: api, at: sequence, directory: parentPath)
    guard let entry = parentListing.first(where: { $0.name == String(name) && $0.isDirectory }),
      !entry.id.isEmpty
    else { return nil }
    return entry.id
  }

  /// The listing of tree `treeId` from memory, disk or the server; nil when
  /// the server will not answer by id, so the caller lists by path.
  func listing(api: any WorkspaceApi, treeId: String) async throws -> Listing? {
    // Tree ids name immutable content, so one daemon-wide memory copy is
    // correct for every workspace at every sequence; the disk copy already
    // deduplicated the fetch, this deduplicates the decode.
    if let known = SharedTreeListings.shared.listing(scope: cacheScope, treeId: treeId) {
      treeIdRouteProven = true
      return known
    }
    if let stored = storedListing(treeId) {
      treeIdRouteProven = true
      SharedTreeListings.shared.remember(stored, scope: cacheScope, treeId: treeId)
      return stored
    }
    guard treesById else { return nil }
    do {
      let answer = try await api.get("/repos/\(percentEncode(repo))/trees/\(percentEncode(treeId))")
      let entries = try (answer["entries"] ?? .null).decoded(Listing.self)
      treeIdRouteProven = true
      remember(entries, treeId: treeId)
      return entries
    } catch {
      let text = String(describing: error)
      if text.contains("forbidden") || text.contains("403") {
        // This account lists by path.
        treesById = false
        return nil
      }
      if text.contains("404") || text.contains("not found") {
        // Before any tree answer, a missing response may mean an older server
        // does not have the route at all. Once the route has answered, the
        // same response is simply this foreign or stale tree id missing.
        if !treeIdRouteProven { treesById = false }
        return nil
      }
      // A transient failure is not evidence that the immutable tree became
      // listable by some mutable path: renaming must never fall back to the
      // wrong contents because the network dropped one request.
      throw error
    }
  }

  /// Keeps `entries` as tree `treeId`'s listing, in memory and on disk.
  private func remember(_ entries: Listing, treeId: String) {
    SharedTreeListings.shared.remember(entries, scope: cacheScope, treeId: treeId)
    let file = treeFile(treeId)
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      let existed = FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
      let bytes = try JSONEncoder().encode(entries)
      try store.writePrivateFile(bytes, to: file)
      // Indexed like a blob: evicted least recently used, within the budget.
      if !existed {
        CacheIndex(store: store).added(file, size: UInt64(bytes.count))
      }
    } catch {
      noteFailure("keep folder \(treeId)", error)
    }
  }

  /// Tree `treeId`'s listing from disk, when an earlier run kept it.
  private func storedListing(_ treeId: String) -> Listing? {
    let file = treeFile(treeId)
    guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
      return nil
    }
    do {
      let entries = try JSONDecoder().decode(Listing.self, from: Data(contentsOf: file))
      BlobCache.noteUse(file, index: CacheIndex(store: store))
      return entries
    } catch {
      noteFailure("read kept folder \(treeId)", error)
      return nil
    }
  }

  /// Where tree `treeId`'s listing is kept: under the snapshots, two
  /// levels of id prefix so no folder holds too many files.
  private func treeFile(_ treeId: String) -> URL {
    let safe = treeId.filter { $0.isLetter || $0.isNumber }
    let first = String(safe.prefix(2))
    let second = String(safe.dropFirst(2).prefix(2))
    return store.snapshotsDirectory
      .appendingPathComponent("trees", isDirectory: true)
      .appendingPathComponent(first, isDirectory: true)
      .appendingPathComponent(second, isDirectory: true)
      .appendingPathComponent("\(safe).json", isDirectory: false)
  }

  /// Every folder this workspace shows at `sequence`, by path, from a
  /// single request for the file list: for looking at many folders at
  /// once (a status over thousands of filled folders). Entries carry
  /// names, kinds, blob ids, executable bits and sizes; folders have no tree
  /// id here — Rust `View::snapshot`.
  public func snapshot(api: any WorkspaceApi, at sequence: UInt64) async throws
    -> Snapshot
  {
    if let hit = snapshots[sequence] {
      return hit
    }
    let folders = try await SharedSnapshotItems.shared.fetchSnapshot(
      scope: cacheScope, repo: repo, sequence: sequence, path: prefix
    ) {
      let items = try await self.snapshotItems(api: api, at: sequence, path: self.prefix)
      return Self.makeSnapshot(items)
    }
    snapshots[sequence] = folders
    noteSequence(sequence)
    return folders
  }

  /// A snapshot limited to the repository roots pathspecs can touch. The
  /// answer has exactly the same shape as the full snapshot; directories
  /// outside those roots are simply absent, which is what the scan's own
  /// pathspec pruning already treats as irrelevant. Each root's immutable
  /// file list is kept under that root, so restarting the daemon does not
  /// turn a scoped status back into a whole-monorepo read.
  public func snapshot(
    api: any WorkspaceApi, at sequence: UInt64, only rawSpecs: [String]
  ) async throws -> Snapshot {
    let roots = scanRoots(for: rawSpecs)
    if roots.isEmpty {
      return Snapshot(items: [])
    }
    if roots.count == 1, roots[0] == prefix {
      return try await snapshot(api: api, at: sequence)
    }
    // A full immutable snapshot already in memory is a superset of every
    // partial answer. Dirty-path scans use it directly instead of turning
    // one inotify invalidation back into a disk decode or server request.
    if let full = snapshots[sequence] {
      return full
    }
    if let sharedFull = SharedSnapshotItems.shared.snapshot(
      scope: cacheScope, repo: repo, sequence: sequence, path: prefix)
    {
      snapshots[sequence] = sharedFull
      return sharedFull
    }
    // Length-prefixing makes the combination of roots one unambiguous cache
    // key. The leading NUL cannot begin a repository path, so partial
    // coverages can never collide with the root keys used for `/files` rows
    // or full snapshots. Sharing the built index here matters as much as
    // sharing the rows: dirty-path scans in fifty workspaces often name the
    // same generated files, and even distinct combinations are governed by
    // the daemon-wide memory bound rather than pinned once per workspace.
    let coverage = "\u{0}partial:" + roots.map { "\($0.utf8.count):\($0)" }.joined()
    let folders = try await SharedSnapshotItems.shared.fetchSnapshot(
      scope: cacheScope, repo: repo, sequence: sequence, path: coverage
    ) {
      var items: [SnapshotFile] = []
      var seen: Set<String> = []
      if roots.count == 1, let root = roots.first {
        for item in try await self.snapshotItemsCovering(api: api, at: sequence, root: root)
        where seen.insert(item.path).inserted {
          items.append(item)
        }
      } else {
        // Dirty-path scans often name many sibling files. Their rows are
        // independent immutable answers, so waiting for each root's round-trip
        // one after another makes the scan cost grow with the event count even
        // when the server is healthy. A small bounded group keeps that latency
        // at the slowest root rather than the sum, without turning an overflow
        // into hundreds of simultaneous requests.
        let workerCount = min(4, roots.count)
        let covered = try await withThrowingTaskGroup(
          of: (index: Int, items: [SnapshotFile]).self
        ) { group in
          var answers: [(index: Int, items: [SnapshotFile])] = []
          answers.reserveCapacity(roots.count)
          var next = 0
          var running = 0
          while next < roots.count || running > 0 {
            while running < workerCount && next < roots.count {
              let index = next
              let root = roots[index]
              next += 1
              running += 1
              group.addTask {
                (index, try await self.snapshotItemsCovering(api: api, at: sequence, root: root))
              }
            }
            guard running > 0, let answer = try await group.next() else { break }
            running -= 1
            answers.append(answer)
          }
          return answers
        }
        for answer in covered.sorted(by: { $0.index < $1.index }) {
          for item in answer.items where seen.insert(item.path).inserted {
            items.append(item)
          }
        }
      }
      return Self.makeSnapshot(items)
    }
    noteSequence(sequence)
    return folders
  }

  /// The immutable rows a scan root needs. `/files` walks directories, so a
  /// pathspec that names one file answers empty there and then reads its
  /// parent; the scan's own pathspec filter keeps the parent's siblings out
  /// of the answer. Empty directories take the same harmless fallback.
  private nonisolated func snapshotItemsCovering(
    api: any WorkspaceApi, at sequence: UInt64, root: String
  ) async throws -> [SnapshotFile] {
    var fetched: [SnapshotFile]
    do {
      fetched = try await snapshotItems(api: api, at: sequence, path: root)
    } catch {
      // A whole-prefix snapshot written before partial snapshots existed
      // is the same immutable answer superset. Use it when the server is
      // unreachable, then keep the filtered rows under the partial root so
      // later restarts do not pay the whole-repository decode again.
      guard let cached = store.loadSnapshot(repo: repo, sequence: sequence, prefix: prefix)
      else { throw error }
      fetched = cached.items.filter { item in
        root.isEmpty || item.path == root || item.path.hasPrefix(root + "/")
      }
      do {
        try self.store.saveSnapshot(
          SnapshotDocument(sequence: sequence, items: fetched),
          repo: repo, sequence: sequence, prefix: root)
      } catch {
        noteFailure("save partial snapshot \(root) of \(repo) at \(sequence)", error)
      }
    }
    if fetched.isEmpty, !root.isEmpty {
      fetched = try await snapshotItems(api: api, at: sequence, path: parentPath(root))
    }
    return fetched
  }

  /// The normalized, non-overlapping repository directories a scan limited
  /// to `rawSpecs` needs, intersected with this workspace's prefix. An
  /// ancestor of the prefix means the whole workspace prefix; a sibling
  /// contributes nothing. The workspace prefix itself is the full snapshot.
  private func scanRoots(for rawSpecs: [String]) -> [String] {
    let specs = rawSpecs.map {
      $0.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }.filter { !$0.isEmpty }
    if specs.isEmpty { return [prefix] }
    var roots: [String] = []
    for spec in specs {
      let root: String?
      if prefix.isEmpty {
        root = spec
      } else if spec == prefix || spec.hasPrefix(prefix + "/") {
        root = spec
      } else if prefix.hasPrefix(spec + "/") {
        root = prefix
      } else {
        root = nil
      }
      guard let root else { continue }
      if roots.contains(where: { $0 == root || root.hasPrefix($0 + "/") }) {
        continue
      }
      roots.removeAll { existing in
        existing.hasPrefix(root + "/")
      }
      if !roots.contains(root) { roots.append(root) }
    }
    return roots.sorted()
  }

  /// One immutable `/files` answer, from disk when this daemon or an
  /// earlier one has already fetched it.
  private nonisolated func snapshotItems(
    api: any WorkspaceApi, at sequence: UInt64, path: String
  ) async throws -> [SnapshotFile] {
    // Immutable rows are shared daemon-wide: the disk copy deduplicates
    // the fetch, this deduplicates the decode across workspaces.
    if let shared = SharedSnapshotItems.shared.items(
      scope: cacheScope, repo: repo, sequence: sequence, path: path)
    {
      return shared
    }
    return try await SharedSnapshotItems.shared.fetch(
      scope: cacheScope, repo: repo, sequence: sequence, path: path
    ) {
      // Disk is inside the coalesced operation too: after a daemon restart,
      // fifty workspaces otherwise decode the same multi-hundred-thousand-row
      // cache at once before any of them can store the shared memory copy.
      if let cached = self.store.loadSnapshot(
        repo: self.repo, sequence: sequence, prefix: path)
      {
        return cached.items
      }
      let fetched: [SnapshotFile]
      if let older = self.store.newestSnapshot(repo: self.repo, before: sequence, prefix: path) {
        // A sync moves the base a few landings ahead: what changed in between
        // is small, the whole list is not.
        fetched = try await self.carriedForward(older, to: sequence, path: path, api: api)
      } else {
        fetched = try await self.listedFiles(api: api, at: sequence, path: path)
      }
      do {
        try self.store.saveSnapshot(
          SnapshotDocument(sequence: sequence, items: fetched),
          repo: self.repo, sequence: sequence, prefix: path)
      } catch {
        // The cache is a shortcut only; a failed write just means the
        // next daemon asks the server again — Rust ignores the same
        // write errors.
      }
      return fetched
    }
  }

  /// Every file under `path` at `sequence`, in pages of `/files`.
  private nonisolated func listedFiles(
    api: any WorkspaceApi, at sequence: UInt64, path: String
  ) async throws -> [SnapshotFile] {
    var fetched: [SnapshotFile] = []
    var after: String? = nil
    repeat {
      var request =
        "/repos/\(percentEncode(repo))/files?at=\(sequence)&path=\(percentEncode(path))"
        + "&limit=\(Self.filesPageSize)"
      if let after { request += "&after=\(percentEncode(after))" }
      let answer = try await api.get(request)
      guard let rows = answer["items"]?.array else {
        throw ClientError("the files answer is malformed")
      }
      fetched.reserveCapacity(fetched.count + rows.count)
      for row in rows {
        guard let item = SnapshotFile(json: row), isBlobId(item.blob), !item.path.isEmpty else {
          throw ClientError("a files row is malformed")
        }
        fetched.append(item)
      }
      after = answer["next"]?.string
    } while after != nil
    return fetched
  }

  /// Files per `/files` page: large enough that a monorepo lists in a few
  /// dozen requests, small enough that no single answer is heavy.
  static let filesPageSize = 20_000

  /// `older`'s files moved to `sequence` by the `/changes` between them.
  private nonisolated func carriedForward(
    _ older: SnapshotDocument, to sequence: UInt64, path: String, api: any WorkspaceApi
  ) async throws -> [SnapshotFile] {
    let rows = try await changeRows(
      api: api, repo: repo, from: older.sequence, to: sequence, path: path)
    var byPath = Dictionary(
      older.items.map { ($0.path, $0) }, uniquingKeysWith: { _, last in last })
    for row in rows {
      guard let changed = row["path"]?.string, !changed.isEmpty else {
        throw ClientError("a changes row is malformed")
      }
      guard let blob = row["after"]?.string else {
        byPath.removeValue(forKey: changed)
        continue
      }
      guard isBlobId(blob) else { throw ClientError("a changes row is malformed") }
      byPath[changed] = SnapshotFile(
        path: changed, blob: blob, executable: row["executable"]?.boolean ?? false,
        size: row["size"]?.unsignedInteger, link: row["link"]?.boolean ?? false)
    }
    return byPath.values.sorted { $0.path < $1.path }
  }

  /// Build the by-directory snapshot shape from flat `/files` rows.
  private nonisolated static func makeSnapshot(_ items: [SnapshotFile]) -> Snapshot {
    Snapshot(items: items)
  }

  /// The parent of a repository path; root's parent is root.
  private nonisolated func parentPath(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    return String(path[..<slash])
  }

  /// The entry at `path`, if this workspace shows one there — Rust
  /// `View::entry`.
  ///
  /// One parent listing answers it. Listings are cached by folder, so even
  /// a push touching many files pays for the folders it touches rather than
  /// reading the whole repository into a snapshot first.
  public func entry(
    api: any WorkspaceApi, at sequence: UInt64, path: String
  ) async throws -> ViewEntry? {
    let (directory, name) = Self.split(path)
    return try await list(api: api, at: sequence, directory: directory)
      .first(where: { $0.name == name })
  }

  /// `entry(api:at:path:)` under the label the daemon port assumed.
  public func entry(
    api: any WorkspaceApi, base sequence: UInt64, path: String
  ) async throws -> ViewEntry? {
    try await entry(api: api, at: sequence, path: path)
  }

  /// Whether this workspace shows a file or folder at `path` at
  /// `sequence` — Rust `View::exists`.
  public func exists(
    api: any WorkspaceApi, at sequence: UInt64, path: String
  ) async throws -> Bool {
    let (directory, name) = Self.split(path)
    return try await list(api: api, at: sequence, directory: directory)
      .contains(where: { $0.name == name })
  }

  /// Every file under `directory` at `sequence` that this workspace
  /// shows, from the snapshot of that folder alone: one request however
  /// deep the folder is, and never the whole repository's file list for one
  /// folder of it — Rust `View::files_under`.
  public func filesUnder(
    api: any WorkspaceApi, at sequence: UInt64, directory: String
  ) async throws -> [(path: String, entry: ViewEntry)] {
    let start = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    // A pathspec may name one file rather than a folder: it is the only
    // file under itself. One cached parent listing answers that.
    if !start.isEmpty, let file = try await entry(api: api, at: sequence, path: start),
      !file.isDirectory
    {
      return [(start, file)]
    }
    let folders = try await snapshot(api: api, at: sequence, only: [start])
    var files: [(path: String, entry: ViewEntry)] = []
    var stack = [start]
    while let current = stack.popLast() {
      for entry in folders[current] ?? [] {
        let path = join(current, entry.name)
        if entry.isDirectory {
          stack.append(path)
        } else {
          files.append((path, entry))
        }
      }
    }
    files.sort { $0.path < $1.path }
    return files
  }

  /// A path's folder and name; a top-level path is in the folder `""` —
  /// Rust `split`.
  static func split(_ path: String) -> (directory: String, name: String) {
    guard let slash = path.lastIndex(of: "/") else { return ("", path) }
    return (String(path[..<slash]), String(path[path.index(after: slash)...]))
  }
}

/// `SnapshotFile` from the server's `/files` item.
extension SnapshotFile {
  init?(json: JSONValue) {
    guard let path = json["path"]?.string,
      let blob = json["blob"]?.string,
      let executable = json["executable"]?.boolean
    else { return nil }
    let sizeValue = json["size"]
    guard sizeValue == nil || sizeValue == .null || sizeValue?.unsignedInteger != nil else {
      return nil
    }
    self.init(
      path: path,
      blob: blob,
      executable: executable,
      size: sizeValue?.unsignedInteger,
      link: json["link"]?.boolean ?? false)
  }
}
