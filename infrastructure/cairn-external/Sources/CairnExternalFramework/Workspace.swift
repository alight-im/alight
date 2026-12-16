//! A mounted workspace: which repository, which path of it, which sequence
//! it shows (its base), and the changeset request it pushes to.
//!
//! **Finding local changes** needs no file watcher. Only folders the system
//! asked the daemon to fill (`populated`) can hold anything; in each, the
//! files on disk are compared with the folder at the base. A placeholder
//! whose contents were never downloaded cannot have been edited; any other
//! file is hashed and compared with its blob id. New files that the root
//! `.gitignore` or `.cairnignore` matches are left out.
//!
//! **Full workspaces** (`full`) are plain folders with every file on disk,
//! for places virtual files cannot reach (an SSH session on macOS, a file
//! system without FUSE). They download in the background, a folder at a
//! time; each file lands whole (written aside, then renamed), so a daemon
//! that stops resumes where it was and never leaves half a file.
//!
//! **Sync** rebases the workspace onto main: files nobody touched here are
//! repointed to their new contents (and download again when read), edited
//! files are merged with what landed, and a conflict is written into the
//! files as git does (diff3 markers in text, `path~ours`/`path~theirs` beside
//! anything else) with the sides also recorded in the state; it is resolved
//! when no marker or side file remains (WorkspaceConflicts.swift).
//!
//! Port of `client/src/workspace.rs`, plus the `client/src/lib.rs` helpers
//! (`join`, `parent`, `hash`). The per-prefix tree view it drives,
//! `client/src/view.rs`, is `View` in View.swift.

import BLAKE3
import CairnMerge
import CairnAPIExternalFramework
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// MARK: - what the engine asks of the HTTP client

/// The calls the workspace engine makes of the HTTP client — the subset of
/// `client/src/api.rs` (`Api`) it needs. `ClientApi` conforms; tests
/// substitute a fake.
///
/// JSON answers arrive as `JSONValue`, the `serde_json::Value` analogue the
/// whole client carries: absent fields read through the subscript as `nil`,
/// numbers as `unsignedInteger`/`integer`/`boolean`/`array` — `as_u64`,
/// `as_bool`, `as_array`, `is_null`'s behavior.
public protocol WorkspaceApi: Sendable {
  /// `GET /api/vcs<path>` — JSON as a value tree.
  func get(_ path: String) async throws -> JSONValue
  /// `POST /api/vcs<path>` with a JSON body.
  func post(_ path: String, body: JSONValue) async throws -> JSONValue
  /// A POST that is a read in effect: asking again changes nothing, so a
  /// transient failure may retry exactly as a GET does.
  func postIdempotent(_ path: String, body: JSONValue) async throws -> JSONValue
  /// `POST /api/vcs<path>` with a raw LZFSE (`application/x-lzfse`) body.
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue
  /// `GET /api/vcs<path>` — raw response bytes.
  func bytes(_ path: String) async throws -> Data
  /// `GET /api/vcs/blobs/{id}`.
  func blob(_ id: String) async throws -> Data
  /// `POST /api/vcs/blobs/pack` — every blob in one zstd answer, in order.
  /// `nil` when the server is too old to know the route.
  func blobsPack(_ ids: [String]) async throws -> [Data]?
  /// Uploads whichever of `files` (blob id and contents, read on demand) the
  /// server does not have yet. Returns how many were sent — Rust
  /// `Api::upload_missing`.
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int
  /// `GET /api/vcs/repos/{repo}` → `repo.main` — Rust `Api::main`.
  func main(repo: String) async throws -> UInt64
}

extension WorkspaceApi {
  /// Test fakes and older clients can use the ordinary POST; the real
  /// transport overrides this with its retrying idempotent form.
  public func postIdempotent(_ path: String, body: JSONValue) async throws -> JSONValue {
    try await post(path, body: body)
  }
}

/// `ClientApi` already speaks this protocol method for method: the wire is
/// JSON end to end, as `serde_json::Value` is the only value type the Rust
/// client knows.
extension ClientApi: WorkspaceApi {
  public func postIdempotent(_ path: String, body: JSONValue) async throws -> JSONValue {
    try await post(path, body: body, idempotent: true)
  }
}

// MARK: - workspace state

/// A mounted workspace: which repository, which path of it, which sequence
/// it shows (its base), and the changeset request it pushes to.
///
/// Persisted as `workspaces/<id>.kten` through `LocalStore`; the serde field
/// names (`requested_root`, `keep_downloaded`) are kept so a `.json` state
/// file the Rust daemon wrote still decodes.
/// How a workspace is shown on this machine.
public enum WorkspaceProjection: String, Codable, Sendable {
  /// A plain folder of files and sparse placeholders (`cairn fetch` era).
  case folder
  /// An FSKit volume over the workspace's overlay: every path visible,
  /// contents downloaded on first read (macOS 27).
  case fskit
}

public struct WorkspaceState: Codable, Sendable {
  /// The workspace's id — a UUID the daemon assigns at mount.
  public var id: String
  /// The repository it shows.
  public var repo: String
  /// The mount point, as a filesystem path.
  public var root: String
  /// The folder the user asked Cairn to mount. macOS replaces `root` with
  /// the File Provider's CloudStorage URL, but unmount must restore files to
  /// the original location.
  public var requestedRoot: String?
  /// The path of the repository this workspace shows; "" for all of it.
  public var prefix: String
  /// The sequence the workspace shows and edits are built on.
  public var base: UInt64
  /// The changeset request it pushes to.
  public var changeset: UInt64?
  /// A conflict task this workspace is resolving.
  public var task: UInt64?
  /// Folders whose entries are on disk.
  public var populated: Set<String>
  /// What `cairn fetch` downloaded (pathspecs; "" for everything): a sync
  /// downloads what main adds or changes there, so builds see it at once.
  public var fetched: Set<String>
  /// What a `cairn fetch` set out to download and has not finished: set
  /// before the first file comes down, cleared when the last one has. While
  /// it is set, files there may still be placeholders, which read as zeros
  /// in a plain folder, so status says so until a fetch completes. A fetch
  /// whose command was killed, timed out or failed is never mistaken for
  /// one that finished.
  public var fetching: Set<String> = []
  /// Where the files really are, when that is not `root`: Linux keeps them
  /// in a backing folder that FUSE shows at `root`; macOS in the File
  /// Provider domain's folder, which `root` links to.
  public var files: String?
  /// macOS: every file is downloaded and kept, not fetched when opened.
  public var keepDownloaded: Bool
  /// A plain folder with every file downloaded, no virtual files.
  public var full: Bool
  /// A sync (or the replay of a conflict task) that left conflicts, until
  /// every one is resolved or the sync is aborted.
  public var merge: MergeState?
  /// What the daemon's background check last found (see `Drift`).
  public var drift: Drift?
  /// How the workspace is shown: a plain folder, or an FSKit volume.
  public var projection: WorkspaceProjection
  /// Folders kept local for offline use (`cairn pin`): their contents stay
  /// in the blob store, and no trim removes them. A hint, never needed to
  /// read a file.
  public var pinned: Set<String>
  /// When `cairn workspaces prune` (or the daemon) removed the workspace's
  /// folder, in seconds since 1970: it had nothing unpushed and was idle.
  /// The record stays so `cairn mount` brings it back at once; a pruned
  /// workspace is not connected.
  public var pruned: UInt64?
  /// The landed changes the workspace's edits revert or reapply
  /// (`cairn revert --no-push`), until a push opens their request.
  public var origin: PendingOrigin?

  public init(
    id: String, repo: String, root: String, requestedRoot: String? = nil,
    prefix: String = "", base: UInt64, changeset: UInt64? = nil, task: UInt64? = nil,
    populated: Set<String> = [], fetched: Set<String> = [], files: String? = nil,
    keepDownloaded: Bool = false, full: Bool = false, merge: MergeState? = nil,
    drift: Drift? = nil, projection: WorkspaceProjection = .folder, pinned: Set<String> = [],
    pruned: UInt64? = nil
  ) {
    self.id = id
    self.repo = repo
    self.root = root
    self.requestedRoot = requestedRoot
    self.prefix = prefix
    self.base = base
    self.changeset = changeset
    self.task = task
    self.populated = populated
    self.fetched = fetched
    self.files = files
    self.keepDownloaded = keepDownloaded
    self.full = full
    self.merge = merge
    self.drift = drift
    self.projection = projection
    self.pinned = pinned
    self.pruned = pruned
  }

  private enum CodingKeys: String, CodingKey {
    case id, repo, root, prefix, base, changeset, task, populated, fetched, files, merge, full, drift
    case projection, pinned, pruned, origin, fetching
    case requestedRoot = "requested_root"
    case keepDownloaded = "keep_downloaded"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    repo = try container.decode(String.self, forKey: .repo)
    root = try container.decode(String.self, forKey: .root)
    requestedRoot = try container.decodeIfPresent(String.self, forKey: .requestedRoot)
    prefix = try container.decodeIfPresent(String.self, forKey: .prefix) ?? ""
    base = try container.decode(UInt64.self, forKey: .base)
    changeset = try container.decodeIfPresent(UInt64.self, forKey: .changeset)
    task = try container.decodeIfPresent(UInt64.self, forKey: .task)
    populated = Set(
      try container.decodeIfPresent([String].self, forKey: .populated) ?? [])
    fetched = Set(try container.decodeIfPresent([String].self, forKey: .fetched) ?? [])
    files = try container.decodeIfPresent(String.self, forKey: .files)
    keepDownloaded = try container.decodeIfPresent(Bool.self, forKey: .keepDownloaded) ?? false
    full = try container.decodeIfPresent(Bool.self, forKey: .full) ?? false
    merge = try container.decodeIfPresent(MergeState.self, forKey: .merge)
    drift = try container.decodeIfPresent(Drift.self, forKey: .drift)
    projection =
      try container.decodeIfPresent(WorkspaceProjection.self, forKey: .projection) ?? .folder
    pinned = Set(try container.decodeIfPresent([String].self, forKey: .pinned) ?? [])
    pruned = try container.decodeIfPresent(UInt64.self, forKey: .pruned)
    origin = try container.decodeIfPresent(PendingOrigin.self, forKey: .origin)
    fetching = try container.decodeIfPresent(Set<String>.self, forKey: .fetching) ?? []
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(repo, forKey: .repo)
    try container.encode(root, forKey: .root)
    try container.encodeIfPresent(requestedRoot, forKey: .requestedRoot)
    try container.encode(prefix, forKey: .prefix)
    try container.encode(base, forKey: .base)
    try container.encodeIfPresent(changeset, forKey: .changeset)
    try container.encodeIfPresent(task, forKey: .task)
    try container.encode(populated.sorted(), forKey: .populated)
    try container.encode(fetched.sorted(), forKey: .fetched)
    try container.encodeIfPresent(files, forKey: .files)
    try container.encode(keepDownloaded, forKey: .keepDownloaded)
    try container.encode(full, forKey: .full)
    try container.encodeIfPresent(merge, forKey: .merge)
    try container.encodeIfPresent(drift, forKey: .drift)
    try container.encode(projection, forKey: .projection)
    try container.encode(pinned.sorted(), forKey: .pinned)
    try container.encodeIfPresent(pruned, forKey: .pruned)
    try container.encodeIfPresent(origin, forKey: .origin)
    if !fetching.isEmpty { try container.encode(fetching, forKey: .fetching) }
  }

  /// `root` as a URL.
  public var rootURL: URL { URL(fileURLWithPath: root, isDirectory: true) }

  /// `requested_root` as a URL, when recorded.
  public var requestedRootURL: URL? { requestedRoot.map { URL(fileURLWithPath: $0, isDirectory: true) } }

  /// `files` as a URL, when the backing folder is elsewhere.
  public var filesURL: URL? { files.map { URL(fileURLWithPath: $0, isDirectory: true) } }

  /// The folder the daemon reads and writes files in.
  public var filesRootURL: URL { filesURL ?? rootURL }
}

/// How a path conflicts: git's four kinds. "Ours" is this workspace, "theirs"
/// is main.
public enum ConflictKind: String, Codable, Sendable {
  case bothModified = "both_modified"
  case bothAdded = "both_added"
  case deletedByUs = "deleted_by_us"
  case deletedByThem = "deleted_by_them"

  /// The two-letter code of `git status --short`.
  public var code: String {
    switch self {
    case .bothModified: return "UU"
    case .bothAdded: return "AA"
    case .deletedByUs: return "DU"
    case .deletedByThem: return "UD"
    }
  }

  public var label: String {
    switch self {
    case .bothModified: return "both modified"
    case .bothAdded: return "both added"
    case .deletedByUs: return "deleted by us"
    case .deletedByThem: return "deleted by them"
    }
  }
}

/// The three sides of a conflicted path, as blob ids (none: the side has no
/// such file). They are git's index stages 1, 2 and 3.
public struct Conflict: Codable, Sendable, Equatable {
  public var kind: ConflictKind
  public var base: String?
  public var ours: String?
  public var theirs: String?
  /// Where the content of a path deleted on one side went, when a sync
  /// found it moved but could not carry the edits with confidence.
  public var movedTo: [String]?
  /// The text with conflict markers as it was written into the file (a
  /// blob id), for remembering how its hunks get resolved.
  public var marked: String?
  /// Whether the sides were written beside the file as `path~ours` and
  /// `path~theirs`, because markers cannot show this conflict.
  public var sides: Bool?
  /// Main's file type at sync time, so checkout can use cached bytes offline.
  public var incomingLink: Bool?
  /// Whether main's regular file is executable.
  public var incomingExecutable: Bool?

  public init(
    kind: ConflictKind, base: String? = nil, ours: String? = nil, theirs: String? = nil,
    movedTo: [String]? = nil, marked: String? = nil, sides: Bool? = nil
  ) {
    self.kind = kind
    self.base = base
    self.ours = ours
    self.theirs = theirs
    self.movedTo = movedTo
    self.marked = marked
    self.sides = sides
  }

  /// The blob of git stage `1` (base), `2` (ours) or `3` (theirs); outer
  /// `nil` for any other stage number.
  public func stage(_ stage: Int) -> String?? {
    switch stage {
    case 1: return .some(base)
    case 2: return .some(ours)
    case 3: return .some(theirs)
    default: return nil
    }
  }
}

/// What a sync that left conflicts keeps: the conflicts, and what undoing
/// the sync needs.
public struct MergeState: Codable, Sendable, Equatable {
  /// The base before the sync.
  public var from: UInt64
  public var conflicts: [String: Conflict]
  /// For each path with a local change that the sync touched, what was
  /// there before it (a blob, or none for a deleted file).
  public var restore: [String: String?]
  /// The paths of `restore` that were links.
  public var restoreLinks: [String]?

  public init(
    from: UInt64, conflicts: [String: Conflict] = [:], restore: [String: String?] = [:],
    restoreLinks: [String]? = nil
  ) {
    self.from = from
    self.conflicts = conflicts
    self.restore = restore
    self.restoreLinks = restoreLinks
  }
}

/// An unresolved conflict, as `status` and `conflicts` report it.
public struct ConflictEntry: Codable, Sendable, Equatable {
  public var path: String
  public var kind: ConflictKind
  /// `git status --short`'s two-letter code.
  public var code: String
  public var label: String
  public var base: String?
  public var ours: String?
  public var theirs: String?
  /// Where the content went, for a path deleted on one side (see
  /// `Conflict.movedTo`).
  public var movedTo: [String]?
  /// What resolving it still needs, in words (`ConflictRemains.note`).
  public var remains: String?
  /// The side files beside it (`path~ours`, `path~theirs`), when markers
  /// cannot show this conflict.
  public var sideFiles: [String]?

  public init(path: String, conflict: Conflict) {
    self.path = path
    self.kind = conflict.kind
    self.code = conflict.kind.code
    self.label = conflict.kind.label
    self.base = conflict.base
    self.ours = conflict.ours
    self.theirs = conflict.theirs
    self.movedTo = conflict.movedTo
    self.sideFiles = conflict.sides == true ? ConflictSide.allCases.map { $0.file(path) } : nil
  }
}

/// Which changeset request a push writes; see `Workspace.push`.
public enum PushTarget: Sendable {
  /// The request this workspace pushes to, opening one when there is none.
  case bound
  /// A new request on main, beside any already open.
  case new
  /// Another revision of request `id`.
  case to(UInt64)
  /// A new request stacked on request `id`.
  case on(UInt64)
}

/// A file that differs from the workspace's base.
public enum Change: Codable, Sendable, Equatable {
  case modified(path: String, blob: String)
  case added(path: String, blob: String)
  case deleted(path: String)

  /// The path this change is about.
  public var path: String {
    switch self {
    case .modified(let path, _), .added(let path, _), .deleted(let path): return path
    }
  }

  /// The new blob id, when there is one.
  var blob: String? {
    switch self {
    case .modified(_, let blob), .added(_, let blob): return blob
    case .deleted: return nil
    }
  }

  private enum CodingKeys: String, CodingKey { case kind, path, blob }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = try container.decode(String.self, forKey: .kind)
    let path = try container.decode(String.self, forKey: .path)
    switch kind {
    case "modified": self = .modified(path: path, blob: try container.decode(String.self, forKey: .blob))
    case "added": self = .added(path: path, blob: try container.decode(String.self, forKey: .blob))
    case "deleted": self = .deleted(path: path)
    default:
      throw DecodingError.dataCorrupted(
        .init(codingPath: container.codingPath, debugDescription: "unknown change kind \(kind)"))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .modified(let path, let blob):
      try container.encode("modified", forKey: .kind)
      try container.encode(path, forKey: .path)
      try container.encode(blob, forKey: .blob)
    case .added(let path, let blob):
      try container.encode("added", forKey: .kind)
      try container.encode(path, forKey: .path)
      try container.encode(blob, forKey: .blob)
    case .deleted(let path):
      try container.encode("deleted", forKey: .kind)
      try container.encode(path, forKey: .path)
    }
  }
}

/// `workspace::Status` — the answer of `cairn status`.
public struct Status: Codable, Sendable {
  public var repo: String
  /// The mount point, as a filesystem path.
  public var root: String
  public var prefix: String
  public var base: UInt64
  /// Where main is, when the server answered.
  public var main: UInt64?
  public var changeset: UInt64?
  /// The request the workspace's own is stacked on, while that one is open.
  public var parent: UInt64?
  public var task: UInt64?
  /// How many folders are on disk.
  public var populated: Int
  public var full: Bool
  /// Files a full workspace is still downloading.
  public var downloading: Int
  public var changes: [Change]
  /// Files outside the workspace's path, which push leaves alone.
  public var ignored: [String]
  /// Paths a sync left unresolved (git's unmerged paths); empty when none.
  public var conflicts: [ConflictEntry]
  /// The base a pending `cairn merge --abort` would return to.
  public var mergingFrom: UInt64?
  /// What needs attention before the workspace drifts further: main far
  /// ahead, a sync that would conflict, changes unlanded for long.
  public var warnings: [String] = []
  /// How this workspace is presented to local tools.
  public var projection: WorkspaceProjection = .folder
  /// For FSKit, whether the kernel shows this workspace's volume at its root.
  public var mounted: Bool?

  private enum CodingKeys: String, CodingKey {
    case repo, root, prefix, base, main, changeset, parent, task, populated, full, downloading, changes, ignored, conflicts, warnings
    case mergingFrom = "merging_from"
    case projection, mounted
  }
}

/// A push that had nothing to send. Kept as its own error so the command
/// line can report it as a plain "up to date" (exit 0) while the agent
/// runner, which needs a resolution to exist, still treats it as a failure.
public struct NothingToPush: Error, Sendable, CustomStringConvertible {
  /// The sequence nothing differs from.
  public var base: UInt64

  public init(base: UInt64) {
    self.base = base
  }

  public var description: String {
    "nothing to push: no file differs from sequence \(base)"
  }
}

// MARK: - what a platform projection supplies

/// `lstat`/`stat`, as the engine needs it: file kind, size, mode, times.
public struct FileStat: Sendable {
  public var isFile: Bool
  public var isDirectory: Bool
  public var isSymbolicLink: Bool
  /// `st_size`.
  public var size: UInt64
  /// `st_mode & 0o7777`.
  public var mode: UInt32
  /// `st_ino`.
  public var inode: UInt64
  /// `st_uid`.
  public var owner: UInt32
  /// `st_gid`.
  public var group: UInt32
  /// `st_nlink`.
  public var links: UInt32
  /// `st_mtim`.
  public var modifiedSeconds: Int64
  public var modifiedNanoseconds: Int64
  /// `st_atim`.
  public var accessedSeconds: Int64
  public var accessedNanoseconds: Int64
  /// `st_ctim` — the inode change time dedupe compares.
  public var changedSeconds: Int64
  public var changedNanoseconds: Int64
  /// `st_blocks * 512`: the bytes the file system holds for the file. A
  /// placeholder is sparse and holds none (see ``isPlaceholder(_:_:)``).
  public var allocatedBytes: UInt64 = 0

  public var isExecutable: Bool { mode & 0o111 != 0 }
  public var modifiedDate: Date {
    Date(timeIntervalSince1970: Double(modifiedSeconds) + Double(modifiedNanoseconds) / 1e9)
  }
  public var accessedDate: Date {
    Date(timeIntervalSince1970: Double(accessedSeconds) + Double(accessedNanoseconds) / 1e9)
  }

  /// `lstat`: metadata without following a symlink; `nil` when the path is
  /// gone (ENOENT, ENOTDIR, ESTALE — `gone_is_none`).
  public static func lookup(_ url: URL) throws -> FileStat? {
    try inspect(url.path(percentEncoded: false), url: url, followLinks: false)
  }

  /// `lstat` of a path already held as a string. Hot scans use this form:
  /// `URL.appendingPathComponent` and `URL.path` both stat children whose type
  /// has not been hinted yet, doubling every metadata lookup otherwise.
  static func lookup(path: String) throws -> FileStat? {
    try inspect(path, url: nil, followLinks: false)
  }

  /// `stat`: metadata following symlinks; `nil` when the path is gone.
  public static func lookupFollowing(_ url: URL) throws -> FileStat? {
    try inspect(url.path(percentEncoded: false), url: url, followLinks: true)
  }

  private static func inspect(_ path: String, url: URL?, followLinks: Bool) throws -> FileStat? {
    var info = stat()
    // `fstatat` rather than `stat`/`lstat`: the `stat` struct shadows the
    // function name in a `Darwin.`-qualified call.
    let result = path.withCString { path -> Int32 in
      #if canImport(Darwin)
        return Darwin.fstatat(
          AT_FDCWD, path, &info, followLinks ? 0 : AT_SYMLINK_NOFOLLOW)
      #elseif canImport(Glibc)
        return Glibc.fstatat(
          AT_FDCWD, path, &info, followLinks ? 0 : AT_SYMLINK_NOFOLLOW)
      #else
        return -1
      #endif
    }
    guard result == 0 else {
      let failure = errno
      if failure == ENOENT || failure == ENOTDIR || failure == ESTALE { return nil }
      if let url {
        throw posixFailure("look at", path: url)
      }
      throw posixFailure("look at", path: path)
    }
    let kind = info.st_mode & S_IFMT
    #if canImport(Darwin)
      let modified = info.st_mtimespec
      let accessed = info.st_atimespec
      let changed = info.st_ctimespec
    #elseif canImport(Glibc)
      let modified = info.st_mtim
      let accessed = info.st_atim
      let changed = info.st_ctim
    #else
      let modified = timespec()
      let accessed = timespec()
      let changed = timespec()
    #endif
    return FileStat(
      isFile: kind == S_IFREG,
      isDirectory: kind == S_IFDIR,
      isSymbolicLink: kind == S_IFLNK,
      size: UInt64(info.st_size),
      mode: UInt32(info.st_mode & 0o7777),
      inode: UInt64(info.st_ino),
      owner: UInt32(info.st_uid),
      group: UInt32(info.st_gid),
      links: UInt32(info.st_nlink),
      modifiedSeconds: Int64(modified.tv_sec),
      modifiedNanoseconds: Int64(modified.tv_nsec),
      accessedSeconds: Int64(accessed.tv_sec),
      accessedNanoseconds: Int64(accessed.tv_nsec),
      changedSeconds: Int64(changed.tv_sec),
      changedNanoseconds: Int64(changed.tv_nsec),
      allocatedBytes: UInt64(max(0, Int64(info.st_blocks))) * 512)
  }
}

/// The projection for this platform — the call set the Rust `platform`
/// module defines, supplied by each OS-specific target:
///
/// - `register(root:id:)` prepares a new workspace; answers where its files
///   live when that is not `root`.
/// - `userVisibleRoot` is where the user sees it (File Provider replaces
///   `root` with a CloudStorage URL).
/// - `unregister(root:id:files:)` lets it go, leaving downloaded files in
///   `root`.
/// - `createPlaceholders` / `fillDirectory` put entries on disk that
///   download when opened; `updateFile` repoints a file nobody changed here.
/// - `changed(workspace:)` tells the system the workspace moved to a new
///   base.
/// - `isDehydrated(file:metadata:)`: a file whose contents never came down.
public protocol WorkspacePlatform: Sendable {
  /// Prepares a new workspace; the folder its files live in, when that is
  /// not `root`.
  func register(root: URL, id: String) async throws -> URL?
  /// The root as the user sees it.
  func userVisibleRoot(root: URL, id: String) async throws -> URL
  /// Lets a workspace go, leaving downloaded files in `root`.
  func unregister(root: URL, id: String, files: URL?) async throws
  /// Puts entries on disk that download when opened.
  func createPlaceholders(in directory: URL, entries: [ViewEntry]) async throws
  /// Writes a folder's entries, from inside the daemon.
  func fillDirectory(_ directory: URL, entries: [ViewEntry]) async throws
  /// Repoints a file nobody changed here at new contents.
  func updateFile(
    at file: URL, path: String, entry: ViewEntry,
    fetch: @Sendable () async throws -> Data
  ) async throws
  /// The workspace moved to a new base.
  func changed(workspace: Workspace) async
  /// A file whose contents never came down.
  func isDehydrated(file: URL, metadata: FileStat) -> Bool
}

// MARK: - scan worker budget

/// The exactly-once ownership token for a scan lane permit. A slow-lane
/// handoff and normal completion race by design; only one may return the
/// permit to the budget.
private final class ScanPermitRelease: @unchecked Sendable {
  private let lock = NSLock()
  private var released = false

  func claim() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !released else { return false }
    released = true
    return true
  }
}

/// Cancellation crossing into a scan lane. `Task.isCancelled` is meaningful
/// on the asynchronous caller, not on the dispatch thread running its
/// synchronous filesystem body, so the worker carries this explicit token.
private final class ScanCancellationToken: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
  }
}

/// The token installed on the scan-lane thread currently running a body.
private enum ScanCancellationContext {
  static func install(_ token: ScanCancellationToken) {
    Thread.current.threadDictionary.setObject(
      token, forKey: "im.alight.cairn.scan-cancellation" as NSString)
  }

  static func clear() {
    Thread.current.threadDictionary.removeObject(
      forKey: "im.alight.cairn.scan-cancellation" as NSString)
  }

  static func check() throws {
    guard
      let token = Thread.current.threadDictionary.object(
        forKey: "im.alight.cairn.scan-cancellation" as NSString) as? ScanCancellationToken,
      token.isCancelled
    else { return }
    throw CancellationError()
  }
}

/// Cancellation both inside a Swift task and on a scan lane running that
/// task's blocking filesystem body. Outside a scan lane the thread-local half
/// is simply absent, so this remains exactly `Task.checkCancellation` there.
func checkWorkspaceCancellation() throws {
  try ScanCancellationContext.check()
  try Task.checkCancellation()
}

/// The dedicated lanes blocking filesystem scans run on. Swift's cooperative
/// executor is exactly the wrong place for `lstat`, `readdir` or a file read:
/// a wedged network or kernel filesystem does not answer cancellation, and
/// enough of those calls would otherwise occupy every cooperative thread and
/// take the daemon's control listener down with the scan. Each lane is a
/// serial dispatch queue. If one body stays in the kernel past the budget's
/// slow-lane grace, that lane is replaced: the original operation is still
/// awaited honestly, but unrelated scans never line up faithfully behind a
/// syscall that may never return.
private final class WorkspaceScanExecutor: @unchecked Sendable {

  /// Whether one running body has become slow enough that its lane should be
  /// replaced for everyone else. A one-shot kernel wedge cannot be cancelled;
  /// replacing the lane keeps the machine-wide scan budget alive while this
  /// body itself is still awaited for as long as its syscall takes.
  private final class SlowProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var reported = false

    func finish() {
      lock.lock()
      finished = true
      lock.unlock()
    }

    func shouldReport() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      guard !finished, !reported else { return false }
      reported = true
      return true
    }
  }

  private let lock = NSLock()
  private var lanes: [DispatchQueue]
  private var replacements: [Int]

  init(lanes count: Int) {
    lanes = (0..<count).map { index in
      DispatchQueue(label: "cairn.scan.\(index)", qos: .utility)
    }
    replacements = Array(repeating: 0, count: count)
  }

  private func queue(for lane: Int) -> DispatchQueue {
    lock.lock()
    defer { lock.unlock() }
    return lanes[lane]
  }

  /// Give a lane whose current body is still in the kernel a fresh queue.
  /// The old queue (and at most its one blocked thread) is left behind;
  /// future work must never line up faithfully behind a syscall that may
  /// never return.
  func replace(lane: Int) {
    lock.lock()
    replacements[lane] += 1
    lanes[lane] = DispatchQueue(
      label: "cairn.scan.\(lane).replacement\(replacements[lane])", qos: .utility)
    lock.unlock()
  }

  /// Cancellation for the slow-lane timer. A large tree can run thousands
  /// of scan chunks a minute; every ordinary one must cancel its watchdog
  /// rather than leaving a sleeping task behind for the whole grace period.
  private final class TimerCanceler: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var cancelled = false

    func set(_ task: Task<Void, Never>) {
      lock.lock()
      if cancelled {
        lock.unlock()
        task.cancel()
      } else {
        self.task = task
        lock.unlock()
      }
    }

    func cancel() {
      lock.lock()
      cancelled = true
      let task = self.task
      self.task = nil
      lock.unlock()
      task?.cancel()
    }
  }

  func run<T: Sendable>(
    lane: Int, slowAfterNanoseconds: UInt64, slow: @escaping @Sendable () -> Void,
    cancellation: ScanCancellationToken,
    _ body: @escaping @Sendable () throws -> T
  ) async throws -> T {
    let probe = SlowProbe()
    let canceler = TimerCanceler()
    if slowAfterNanoseconds > 0 {
      canceler.set(
        Task.detached(priority: .utility) {
          do {
            try await Task.sleep(nanoseconds: slowAfterNanoseconds)
          } catch {
            return
          }
          if probe.shouldReport() {
            slow()
          }
        })
    }
    return try await withCheckedThrowingContinuation { continuation in
      queue(for: lane).async {
        ScanCancellationContext.install(cancellation)
        let result = Result {
          defer { ScanCancellationContext.clear() }
          try checkWorkspaceCancellation()
          return try body()
        }
        probe.finish()
        canceler.cancel()
        continuation.resume(with: result)
      }
    }
  }
}

/// The process-wide budget for filesystem scan workers.
///
/// Each workspace already bounds its own scan, but that bound multiplies by
/// every workspace being scanned. On a machine with fifty workspaces, a wave
/// of statuses could otherwise put hundreds of blocking metadata and hashing
/// bodies in flight at once. Scans running alone still get the same eight
/// workers they always could; scans running together share that machine-wide
/// budget in first-come order. The budget owns one dispatch lane per permit
/// and replaces a lane whose body has wedged, so even an uninterruptible
/// filesystem operation cannot slowly consume every scan worker in the daemon.
///
actor WorkspaceScanBudget {
  static let shared = WorkspaceScanBudget(
    workers: max(1, min(8, ProcessInfo.processInfo.activeProcessorCount)))

  private let executor: WorkspaceScanExecutor
  private var freeLanes: [Int]
  private var waiters: [(id: UUID, continuation: CheckedContinuation<Int, any Error>)] = []
  /// How long one chunk may occupy a lane before later scans get a fresh
  /// lane behind the same permit. The operation itself is still awaited;
  /// this is fleet isolation, not a false timeout for a large file.
  private static let defaultSlowLaneAfterNanoseconds: UInt64 = 120_000_000_000
  private let slowLaneAfterNanoseconds: UInt64

  init(workers: Int, slowLaneAfterNanoseconds: UInt64? = nil) {
    let count = max(1, workers)
    executor = WorkspaceScanExecutor(lanes: count)
    freeLanes = Array(0..<count)
    self.slowLaneAfterNanoseconds =
      slowLaneAfterNanoseconds ?? Self.defaultSlowLaneAfterNanoseconds
  }

  private func acquire() async throws -> Int {
    if !freeLanes.isEmpty {
      return freeLanes.removeFirst()
    }
    if Task.isCancelled { throw CancellationError() }
    let id = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        // A cancellation that landed just before this continuation was
        // queued has already run the handler, so queueing now would never
        // resume. Cancellation is monotonic; answer it here instead.
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          waiters.append((id: id, continuation: continuation))
        }
      }
    } onCancel: {
      // The cancellation handler itself is synchronous and nonisolated; the
      // actor removes exactly this waiter so a cancelled fleet scan cannot
      // occupy a worker later only to discard its result.
      Task.detached(priority: .utility) {
        await self.cancelAcquire(id)
      }
    }
  }

  private func cancelAcquire(_ id: UUID) {
    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
    waiters.remove(at: index).continuation.resume(throwing: CancellationError())
  }

  private func release(_ lane: Int) {
    if waiters.isEmpty {
      freeLanes.append(lane)
    } else {
      waiters.removeFirst().continuation.resume(returning: lane)
    }
  }

  /// Runs one synchronous blocking filesystem body on its own worker lane.
  /// Ordinary completion returns the lane; a body stuck past the slow-lane
  /// grace keeps waiting here while its permit receives a replacement lane.
  /// Scan bodies are synchronous deliberately: a network filesystem may
  /// stop answering in the kernel, and cancellation cannot promise to make
  /// that syscall return. Isolating the damage to a dispatch lane is what
  /// keeps scans, other workspaces and the control API itself answerable.
  func withBlockingPermit<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    let lane = try await acquire()
    if Task.isCancelled {
      // A scan whose caller went away while queued must not occupy a worker
      // only to discard the walk it was about to do.
      release(lane)
      throw CancellationError()
    }
    let permit = ScanPermitRelease()
    let cancellation = ScanCancellationToken()
    do {
      let value = try await withTaskCancellationHandler {
        try await executor.run(
          lane: lane, slowAfterNanoseconds: slowLaneAfterNanoseconds,
          slow: {
            Task.detached(priority: .utility) {
              await self.replaceSlowLane(lane, permit: permit)
            }
          },
          cancellation: cancellation,
          body)
      } onCancel: {
        cancellation.cancel()
      }
      // The dispatch lane itself cannot carry the task's cancellation, but
      // the answer must still lose to a cancellation that arrived while the
      // body was finishing.
      try Task.checkCancellation()
      if permit.claim() { release(lane) }
      return value
    } catch {
      if permit.claim() { release(lane) }
      throw error
    }
  }

  /// Put a fresh dispatch queue behind a permit whose current body is still
  /// stuck, then hand the permit on. The waiting operation continues to wait
  /// for its own syscall; only its power to starve every unrelated scan is
  /// taken away.
  private func replaceSlowLane(_ lane: Int, permit: ScanPermitRelease) {
    guard permit.claim() else { return }
    executor.replace(lane: lane)
    release(lane)
  }
}

// MARK: - the workspace engine

/// The metadata that identifies one atomic generation of a workspace state
/// file. Writers use write-aside-then-rename, so a replacement necessarily
/// arrives with new inode metadata; `ctime`/`mtime` cover metadata-only
/// replacement details even in the vanishingly unlikely event of inode reuse.
private struct WorkspaceStateFileStamp: Equatable, Sendable {
  var inode: UInt64
  var size: UInt64
  var modifiedSeconds: Int64
  var modifiedNanoseconds: Int64
  var changedSeconds: Int64
  var changedNanoseconds: Int64

  init(_ stat: FileStat) {
    inode = stat.inode
    size = stat.size
    modifiedSeconds = stat.modifiedSeconds
    modifiedNanoseconds = stat.modifiedNanoseconds
    changedSeconds = stat.changedSeconds
    changedNanoseconds = stat.changedNanoseconds
  }
}

/// The exact write a push was about to make when the daemon last went away.
/// The record is written before the POST and removed only after the workspace
/// state records its answer, so a restart never has to guess whether repeating
/// the operation would duplicate a revision or open a duplicate request.
struct InterruptedPush: Codable {
  var changeset: UInt64?
  var title: String?
  var description: String?
  var base: UInt64
  var ops: [JSONValue]
  var resolution: Bool
  var parent: UInt64?
  var parentRevision: UInt64?
  var origin: JSONValue?
  var attemptedAt: Date
  /// The newest request id known before creation began (0 when there was
  /// none): recovery scans only ids above it, however long the daemon was
  /// down afterwards.
  var creationScanFloor: UInt64
}

/// A mounted workspace — `workspace.rs`'s `Mount`. The actor serializes all
/// mutation; `push`/`sync`/`abortSync`/`markResolved` additionally take the
/// operation gate so only one runs at a time per workspace.
public actor Workspace {
  /// The server's `/api/vcs`.
  public let api: any WorkspaceApi
  /// The shared content-addressed blob cache.
  public let cache: BlobCache
  /// The repository as this workspace's prefix sees it.
  public let view: View
  /// The platform projection (placeholders, hydration, notifications).
  public let platform: any WorkspacePlatform
  /// The local Kten store this workspace's records live in.
  public let store: LocalStore

  /// The workspace's id — immutable, so the non-isolated conflict lookups
  /// can re-read the state file.
  nonisolated let workspaceId: String
  private var workspaceState: WorkspaceState
  /// Syncs of this workspace whose journal is open right now. A journal
  /// with none is what an interrupted sync left; see `status`.
  private var journaledSyncs = 0
  /// The state-file inode and times belonging to `workspaceState`. Workspace
  /// records are hot enough that decoding the whole Kten document for every
  /// directory fill dominated the daemon on a fleet machine, yet the file is
  /// also written by the File Provider extension in another process. Atomic
  /// replacement means this stamp invalidates the decoded copy whenever a
  /// writer really landed a new record; a stat is metadata-only and does not
  /// materialize the document again.
  private var workspaceStateStamp: WorkspaceStateFileStamp?
  /// Blob ids of files on disk, kept while the metadata that can observe a
  /// replacement stays the same. Saved beside the workspace state: the daemon
  /// and the File Provider extension both scan the workspace, which can hold
  /// gigabytes.
  private let hashTableKey = UUID()
  private var activeHashes: IdleHashTables.Rows?
  private var fileHashes: IdleHashTables.Rows {
    get {
      if let activeHashes { return activeHashes }
      let rows = resumeHashes()
      activeHashes = rows
      return rows
    }
    _modify {
      if activeHashes == nil { activeHashes = resumeHashes() }
      yield &activeHashes!
    }
  }

  private func resumeHashes() -> IdleHashTables.Rows {
    if let rows = IdleHashTables.shared.take(hashTableKey) { return rows }
    fileHashesChanged = false
    return store.loadFileHashes(
      id: workspaceId, root: workspaceState.filesRootURL.path(percentEncoded: false))
  }

  private func parkHashesIfIdle() {
    guard !operationHeld, !scanHeld, let rows = activeHashes else { return }
    activeHashes = nil
    IdleHashTables.shared.park(rows, for: hashTableKey)
  }

  private var fileHashesChanged = false
  /// Immutable tree markers this repository positively cannot list. A
  /// foreign or stale marker copied in with a folder must degrade to the
  /// entries physically present, not fail every status or retry one server
  /// round-trip per scan for the rest of the daemon's life. Transient
  /// failures are never recorded here: they throw and are retried.
  private var unresolvableUnfilledTrees: Set<String> = []
  /// The last successful-or-attempted persistence of the file-hash cache.
  /// In-memory rows are the correctness-neutral cache used by scans; the
  /// disk copy only shortens a daemon restart. Persisting every dirty scan
  /// encoded and checksummed many megabytes per workspace while compile
  /// lanes were themselves changing files, multiplying the fleet-wide cost.
  private var fileHashesLastSaveAttempt: Date?
  /// One push, sync or fetch at a time per workspace (`op` in Rust).
  private var operationHeld = false
  /// Queued operation acquires. The Boolean continuation answer is whether
  /// the waiter received the gate (`true`) or was cancelled out of the queue
  /// (`false`); without that distinction cancellation either leaked the
  /// waiter or made a cancelled push run as though it owned the workspace.
  private var operationWaiters: [(id: UInt64, continuation: CheckedContinuation<Bool, Never>)] = []
  /// Cancellation can land in the same instant as a handoff; these completions
  /// make that order explicit until the awakened task itself has looked at its
  /// cancellation state.
  private var completedOperationWaiters: Set<UInt64> = []
  private var nextOperationWaiter: UInt64 = 0

  /// One filesystem scan at a time per workspace. Actors are reentrant at
  /// every `await`, so without this gate two statuses of one workspace can
  /// walk and hash the same tree together while interleaving their scan-cache
  /// and observation mutations; the loser repeats work the winner just did.
  private var scanHeld = false
  private var scanWaiters: [(id: UInt64, continuation: CheckedContinuation<Bool, Never>)] = []
  private var completedScanWaiters: Set<UInt64> = []
  private var nextScanWaiter: UInt64 = 0

  /// The portion of the filesystem scan already observed, and the path
  /// coverage that answer is known to describe. Coverage is hierarchical:
  /// scanning `a` also covers `a/b`, while scanning only `a/b` says nothing
  /// about its parent or siblings.
  /// A whole-workspace scan as stored on disk (`LocalStore.scanJournalFile`)
  /// with the FSEvents id of the moment it started. Valid only for the same
  /// base and the same volume event history; anything else is a full walk.
  struct ScanJournal: Codable, Sendable {
    var base: UInt64
    var eventId: UInt64
    var volume: String
    var changes: [String: Change]
    var ignored: [String]
  }

  struct ScanObservation: Sendable {
    var base: UInt64
    var changes: [String: Change]
    var ignored: Set<String>
    var coverage: Set<String>
    /// Sorting is paid when the observation changes, not on every status.
    /// Scoped answers use these arrays to binary-search one pathspec instead
    /// of walking every cached change in a large dirty workspace.
    var sortedChangePaths: [String]
    var sortedIgnored: [String]

    var weight: Int { changes.count + ignored.count + coverage.count }
  }

  /// A watched result is only a hint. Keeping one per connected workspace
  /// multiplies the largest dirty tree by the number of background scans.
  /// The scan gate gives one caller exclusive ownership until it publishes
  /// a complete result. A miss always scans the requested coverage again.
  actor IdleObservations {
    static let shared = IdleObservations(rowLimit: 250_000, workspaceLimit: 128)

    private let rowLimit: Int
    private let workspaceLimit: Int
    private var retainedRows = 0
    private var values: [UUID: ScanObservation] = [:]
    private var order: [UUID] = []

    init(rowLimit: Int, workspaceLimit: Int) {
      self.rowLimit = rowLimit
      self.workspaceLimit = workspaceLimit
    }

    func take(_ key: UUID) -> ScanObservation? {
      guard let result = values.removeValue(forKey: key) else { return nil }
      retainedRows -= result.weight
      order.removeAll { $0 == key }
      return result
    }

    func park(_ result: ScanObservation, for key: UUID) {
      _ = take(key)
      guard result.weight <= rowLimit, workspaceLimit > 0 else { return }
      while retainedRows + result.weight > rowLimit || order.count >= workspaceLimit {
        guard let oldest = order.first else { break }
        _ = take(oldest)
      }
      values[key] = result
      order.append(key)
      retainedRows += result.weight
    }
  }

  /// The last informational main-sequence probe. Local scan correctness
  /// never waits for it; the value is only status output.
  private struct MainProbe: Sendable {
    var value: UInt64?
    var checkedAt: Date
  }

  /// The last informational open-parent probe, keyed by the request it
  /// answered for. Like main, the parent is only status output: the scan
  /// never waits for it, and a slow or unreachable server must never put
  /// a floor under a local status — an unbounded one was what made
  /// `cairn status` hang for minutes on every workspace with an open
  /// request whenever the server was slow (2026-12).
  private struct ParentProbe: Sendable {
    var changeset: UInt64
    var parent: UInt64?
    var checkedAt: Date
  }

  /// The most a local status waits for informational main before answering
  /// without it.
  private static let statusMainProbeGraceNanoseconds: UInt64 = 2_000_000_000
  /// Minimum interval between whole hash-cache rewrites after the first one.
  /// Five minutes is short enough that a restart still reuses almost all
  /// scanning work, while fleet scans no longer rewrite the same multimegabyte
  /// cache merely because one build input changed.
  private static let fileHashSaveIntervalSeconds: TimeInterval = 300

  private var mainProbe: MainProbe?
  private var mainProbeInFlight = false
  private var parentProbe: ParentProbe?
  private var parentProbeInFlight = false
  #if os(Linux) || os(macOS)
    private var directoryWatch: WorkspaceDirectoryWatch?
    private var directoryWatchFailed = false
  #endif

  /// Files a full workspace has still to download.
  public private(set) var downloading: Int = 0

  /// The full workspace's background download, cancelled on unmount.
  private var backgroundDownload: Task<Void, Never>?

  /// Set by `retire()` when the workspace is unmounted. A retired
  /// workspace never writes its state again, so nothing still running in
  /// it can bring the unmounted workspace back.
  public private(set) var isRetired = false

  public init(
    api: any WorkspaceApi, cache: BlobCache, state: WorkspaceState,
    platform: any WorkspacePlatform = BackingPlatform(),
    store: LocalStore = LocalStore()
  ) {
    self.api = api
    self.cache = cache
    self.view = View(repo: state.repo, prefix: state.prefix, store: store)
    self.platform = platform
    self.store = store
    self.workspaceId = state.id
    self.workspaceState = state
  }

  deinit {
    _ = IdleHashTables.shared.take(hashTableKey)
  }

  /// Whether the workspace's base has anything at `path` (relative to the
  /// workspace root): asked just before generated output there is removed,
  /// so a folder main has since gained is never taken for output. A question
  /// that cannot be answered answers yes.
  public func baseHas(_ path: String) async -> Bool {
    var parts = path.split(separator: "/").map(String.init)
    guard let name = parts.popLast() else { return true }
    do {
      let entries = try await view.list(
        api: api, at: workspaceState.base, directory: parts.joined(separator: "/"))
      return entries.contains { $0.name == name }
    } catch {
      return true
    }
  }

  /// Records that the workspace was used now (`WorkspaceActivity`): at most
  /// one stamp write a minute, so a file system can call it on every
  /// operation.
  public nonisolated func noteUse() {
    WorkspaceActivity(store: store).noteUse(id: workspaceId)
  }

  /// Metadata of the current Kten state record, when it exists.
  private func currentWorkspaceStateStamp() -> WorkspaceStateFileStamp? {
    let file = store.workspaceFile(id: workspaceState.id)
    do {
      guard let stat = try FileStat.lookup(file) else { return nil }
      return WorkspaceStateFileStamp(stat)
    } catch {
      noteFailure("inspect workspace state", error)
      return nil
    }
  }

  /// Merge the on-disk state into the actor when another process replaced it.
  /// The before/after stamp pair is deliberate: if a writer lands while the
  /// document is being decoded, the decoded generation is used once but not
  /// cached under a stamp the file no longer has.
  private func refreshWorkspaceState() {
    guard let before = currentWorkspaceStateStamp() else {
      if let latest = store.loadWorkspace(id: workspaceState.id), latest.id == workspaceState.id {
        workspaceState = latest
      }
      workspaceStateStamp = nil
      return
    }
    if before == workspaceStateStamp { return }
    guard let latest = store.loadWorkspace(id: workspaceState.id), latest.id == workspaceState.id
    else { return }
    workspaceState = latest
    workspaceStateStamp = currentWorkspaceStateStamp() == before ? before : nil
  }

  /// `state()`: the freshest record — merged with what the file has, since
  /// the File Provider extension writes it too.
  public func state() -> WorkspaceState {
    refreshWorkspaceState()
    return workspaceState
  }

  /// The mount point.
  public func root() -> URL {
    URL(fileURLWithPath: workspaceState.root, isDirectory: true)
  }

  public func setKeepDownloaded(_ keep: Bool) async throws {
    try await update { state in state.keepDownloaded = keep }
  }

  /// `update`: merge the on-disk state, mutate it, write it back — under
  /// the `<id>.lock` file lock the extension also holds.
  func update(_ mutate: (inout WorkspaceState) throws -> Void) async throws {
    guard !isRetired else {
      throw ClientError("the workspace at \(workspaceState.root) was unmounted")
    }
    let lock = store.workspaceLockFile(id: workspaceState.id)
    try store.withExclusiveFileLock(on: lock) {
      refreshWorkspaceState()
      try mutate(&workspaceState)
      try store.saveWorkspace(workspaceState)
      // The generation just written is exactly the actor's in-memory state;
      // later reads only need to stat it unless another process replaces it.
      workspaceStateStamp = currentWorkspaceStateStamp()
    }
  }

  /// The operation gate (`op`): one push, sync or fetch at a time.
  /// Waits for the running operation, if any, and holds the workspace so
  /// that no other starts: the daemon is about to exit.
  public func quiesce() async {
    await acquireOperationUncancelled()
  }

  /// Holds the workspace like `quiesce`, but only when no push, sync or
  /// fetch is running: `false` at once otherwise, never a wait.
  public func tryQuiesce() -> Bool {
    if operationHeld { return false }
    operationHeld = true
    return true
  }

  /// Take the operation gate, or throw away a wait whose task was cancelled.
  /// Cancellation is part of the gate rather than a timeout bolted onto a
  /// caller: a queued push that its daemon client abandoned must not wake up
  /// later and still write its revision.
  func acquireOperation() async throws {
    try Task.checkCancellation()
    if !operationHeld {
      operationHeld = true
      return
    }
    nextOperationWaiter += 1
    let id = nextOperationWaiter
    let granted: Bool = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        // A cancellation that landed just before this continuation was
        // queued has already run the handler, so queueing now would never
        // resume. Cancellation is monotonic; answer it here instead.
        if Task.isCancelled {
          continuation.resume(returning: false)
        } else {
          operationWaiters.append((id: id, continuation: continuation))
        }
      }
    } onCancel: {
      Task { await self.cancelOperationWaiter(id) }
    }
    completedOperationWaiters.remove(id)
    guard granted else { throw CancellationError() }
    // Cancellation can land in the same instant as the handoff. Then this
    // task did receive the gate, so it must pass it on before reporting the
    // cancellation; simply returning here would wedge every later push.
    guard !Task.isCancelled else {
      releaseOperation()
      throw CancellationError()
    }
  }

  /// A cancellation-insensitive gate take for daemon quiescence. Quiescing
  /// is itself the safe-shutdown invariant: abandoning that wait because the
  /// shutdown task was cancelled must not make the caller believe the gate
  /// is held, so this path deliberately waits it out.
  private func acquireOperationUncancelled() async {
    if !operationHeld {
      operationHeld = true
      return
    }
    nextOperationWaiter += 1
    let id = nextOperationWaiter
    let _: Bool = await withCheckedContinuation { continuation in
      operationWaiters.append((id: id, continuation: continuation))
    }
    completedOperationWaiters.remove(id)
  }

  private func cancelOperationWaiter(_ id: UInt64) {
    guard !completedOperationWaiters.contains(id) else { return }
    guard let index = operationWaiters.firstIndex(where: { $0.id == id }) else { return }
    let waiter = operationWaiters.remove(at: index)
    waiter.continuation.resume(returning: false)
  }

  func releaseOperation() {
    if operationWaiters.isEmpty {
      operationHeld = false
      parkHashesIfIdle()
    } else {
      let waiter = operationWaiters.removeFirst()
      completedOperationWaiters.insert(waiter.id)
      waiter.continuation.resume(returning: true)
    }
  }

  /// Take the per-workspace scan gate, with the same cancellation rules as
  /// the operation gate. Unlike that gate this does not serialize a scan
  /// against push/sync/fetch; it only stops duplicate scans of one workspace
  /// from multiplying the machine-wide scan budget against themselves.
  private func acquireScan() async throws {
    try Task.checkCancellation()
    if !scanHeld {
      scanHeld = true
      return
    }
    nextScanWaiter += 1
    let id = nextScanWaiter
    let granted: Bool = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(returning: false)
        } else {
          scanWaiters.append((id: id, continuation: continuation))
        }
      }
    } onCancel: {
      Task { await self.cancelScanWaiter(id) }
    }
    completedScanWaiters.remove(id)
    guard granted else { throw CancellationError() }
    guard !Task.isCancelled else {
      releaseScan()
      throw CancellationError()
    }
  }

  private func cancelScanWaiter(_ id: UInt64) {
    guard !completedScanWaiters.contains(id) else { return }
    guard let index = scanWaiters.firstIndex(where: { $0.id == id }) else { return }
    let waiter = scanWaiters.remove(at: index)
    waiter.continuation.resume(returning: false)
  }

  private func releaseScan() {
    if scanWaiters.isEmpty {
      scanHeld = false
      parkHashesIfIdle()
    } else {
      let waiter = scanWaiters.removeFirst()
      completedScanWaiters.insert(waiter.id)
      waiter.continuation.resume(returning: true)
    }
  }

  // -- what the projection asks for ------------------------------------------

  /// Writes blob `id` at `destination` while its cache file is locked open.
  /// The lock closes the race with a cache trim: the source cannot be
  /// unlinked between being found and being cloned.
  nonisolated func writeBlobFromCache(_ id: String, to destination: URL, executable: Bool) async throws {
    let open = try await openBlob(id)
    defer { open.close() }
    try writeBlob(destination, blob: cache.path(of: id), executable: executable)
  }

  /// Seed the scan hash cache for a file sync just wrote with a known blob,
  /// so the next scan validates it by metadata instead of rehashing what the
  /// daemon itself wrote. The strict validation contract is unchanged: any
  /// later edit still invalidates the row through length, timestamps, inode
  /// and mode. A write that lands between sync's write and this stat is a
  /// lost race every sync engine accepts (git's checkout has the same
  /// window); the row is wrong then exactly when the edit happens inside
  /// those microseconds and never again afterwards.
  private func seedFileHash(path: String, full: URL, blob: String) {
    guard let meta = try? FileStat.lookup(full), meta.isFile else { return }
    fileHashes[StringInterner.intern(path)] = CachedFileHash(
      path: "", length: meta.size,
      seconds: meta.modifiedSeconds,
      nanoseconds: UInt32(meta.modifiedNanoseconds),
      inode: meta.inode,
      changedSeconds: meta.changedSeconds,
      changedNanoseconds: UInt32(meta.changedNanoseconds),
      mode: meta.mode,
      blobId: blob)
    fileHashesChanged = true
  }

  /// Downloads into the machine's blob store the contents of the files
  /// under `folder` at the base that are not there yet, in packed requests:
  /// what the daemon does when something reads a folder in bulk, and for
  /// a pinned folder. `budget` caps the bytes one call asks for (the
  /// smallest files first, so a build's sources come before its assets).
  @discardableResult
  public nonisolated func prefetch(under folder: String, budget: UInt64 = .max) async throws
    -> Int
  {
    let base = await state().base
    // Walk only the folder being prefetched. A whole-workspace snapshot made
    // one local read pattern cost metadata proportional to the repository.
    var files: [ViewEntry] = []
    var folders = [folder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))]
    while let directory = folders.popLast() {
      for entry in try await view.list(api: api, at: base, directory: directory) {
        if entry.isDirectory {
          folders.append(join(directory, entry.name))
        } else if entry.kind == "file" {
          files.append(entry)
        }
      }
    }
    files.sort { ($0.size ?? 0) < ($1.size ?? 0) }
    var ids: [String] = []
    var bytes: UInt64 = 0
    for file in files {
      let size = file.size ?? 0
      if bytes + size > budget { break }
      bytes += size
      ids.append(file.id)
    }
    return try await cache.prefetch(api: api, ids: ids, sizes: knownSizes(files))
  }

  /// A blob the store already holds, opened as ``openBlob(_:)`` opens it;
  /// nil when it has to be downloaded. Never uses the network.
  nonisolated public func openStoredBlob(_ id: String) async throws -> OpenBlob? {
    try await cache.openIfStored(id: id)
  }

  /// A blob opened for reading from the store, held against a trim until
  /// it is closed: how a file system serves a placeholder's bytes.
  nonisolated public func openBlob(_ id: String) async throws -> OpenBlob {
    do {
      return try await retry {
        try await self.cache.openForReading(api: self.api, id: id)
      }
    } catch {
      throw ClientError("download blob \(id)", underlying: error)
    }
  }

  /// A blob's contents, tried a few times: networks drop. Non-isolated: it
  /// touches only the cache and the api, so downloads run in parallel.
  nonisolated public func blob(_ id: String) async throws -> Data {
    do {
      return try await retry {
        let bytes = try await self.cache.get(api: self.api, id: id)
        guard blobId(of: bytes) == id else {
          throw ClientError("blob \(id) came back damaged")
        }
        return bytes
      }
    } catch {
      throw ClientError("download blob \(id)", underlying: error)
    }
  }

  /// The entries of a folder at the workspace's base.
  public func listing(_ dir: String) async throws -> [ViewEntry] {
    // The freshest base: a file system front end in another process fills
    // folders while the daemon syncs this workspace.
    try await withLinkTargets(view.list(api: api, at: state().base, directory: dir))
  }

  /// The entries of an immutable folder tree, independent of the path it is
  /// now under; nil when this server cannot list trees by id. A renamed
  /// unfilled folder needs exactly this: its base path no longer holds the
  /// tree its marker names.
  public func listing(treeId: String) async throws -> [ViewEntry]? {
    guard let entries = try await view.listing(api: api, treeId: treeId) else { return nil }
    return try await withLinkTargets(entries)
  }

  /// `entries` with each link's target fetched, so whatever puts them on
  /// disk makes real links.
  func withLinkTargets(_ entries: [ViewEntry]) async throws -> [ViewEntry] {
    var resolved = entries
    for index in resolved.indices where resolved[index].isLink {
      resolved[index].linkTarget = try await blob(resolved[index].id)
    }
    return resolved
  }

  /// The provider's current hierarchy: the remote base plus edits in the
  /// workspace shadow. File Provider calls this for enumerations and item
  /// lookups so local edits remain visible while a later `cairn push` is
  /// still the operation that sends them to the server.
  public func providerSnapshot() async throws -> [String: ViewEntry] {
    try await providerSnapshotWithPending().entries
  }

  /// The File Provider projection plus the locally changed files that have
  /// not been pushed yet. The extension uses the latter to keep pending
  /// edits hydrated when macOS applies its eviction policy.
  public func providerSnapshotWithPending() async throws
    -> (entries: [String: ViewEntry], pending: Set<String>)
  {
    let st = state()
    // The provider answers the kernel: the base's fetch never waits on
    // the network without a bound, or a dead server wedges whoever reads
    // through the domain in an uninterruptible sleep.
    let base = try await withinBoundedWait(
      MountNetworkTimeouts().listing,
      timeout: FileSystemFailure(
        ETIMEDOUT, "snapshot \(st.prefix): the server did not answer in time")
    ) {
      try await self.view.snapshot(api: self.api, at: st.base)
    }
    var entries: [String: ViewEntry] = [:]
    for (dir, children) in base {
      for entry in children {
        entries[join(dir, entry.name)] = entry
      }
    }

    // A directory placeholder is not populated just because its parent
    // was enumerated. If a populated parent no longer has that directory
    // on disk, the user removed it through File Provider; hide its whole
    // subtree from the projected hierarchy as well as recording file
    // deletions for push.
    let removedDirectories = entries.keys.filter { path in
      guard let entry = entries[path], entry.isDirectory, !path.isEmpty else { return false }
      return st.populated.contains(parent(path))
        && !FileManager.default.fileExists(atPath: diskPath(st.filesRootURL, path).path(percentEncoded: false))
    }
    for path in removedDirectories {
      removeSubtree(into: &entries, path)
    }

    let (changes, _) = try await self.changes(st)
    let pending = Set(
      changes.values.filter { $0.blob != nil }.map(\.path))
    for change in changes.values {
      let path = change.path
      switch change {
      case .deleted:
        removeSubtree(into: &entries, path)
      case .added, .modified:
        let full = diskPath(st.filesRootURL, path)
        guard let meta = try FileStat.lookupFollowing(full) else { continue }
        let name = full.lastPathComponent
        if meta.isDirectory {
          entries[path] = ViewEntry(name: name, kind: "dir", id: "")
        } else if meta.isFile {
          entries[path] = ViewEntry(
            name: name, kind: "file", id: change.blob ?? "",
            executable: meta.isExecutable, size: meta.size)
        }
      }
    }

    // A new directory with files is represented by its descendant changes;
    // synthesize the missing parent directories so the provider can build
    // a complete tree. Empty directories are intentionally not versioned.
    // Keep locally-created empty folders visible in Finder until a file is
    // added or the folder is removed. Only enumerated folders are marked
    // populated, so this does not walk the repository's whole tree.
    for path in st.populated where !path.isEmpty && entries[path] == nil {
      let full = diskPath(st.filesRootURL, path)
      if let meta = try FileStat.lookupFollowing(full), meta.isDirectory {
        entries[path] = ViewEntry(name: full.lastPathComponent, kind: "dir", id: "")
      }
    }
    for path in Array(entries.keys) {
      var parentDirectory = parent(path)
      while !parentDirectory.isEmpty {
        if entries[parentDirectory] == nil {
          let full = diskPath(st.filesRootURL, parentDirectory)
          entries[parentDirectory] = ViewEntry(name: full.lastPathComponent, kind: "dir", id: "")
        }
        parentDirectory = parent(parentDirectory)
      }
    }
    return (entries, pending)
  }

  /// What a path holds for the provider: the local file when it is real,
  /// else the blob its entry names.
  public func providerContent(_ path: String) async throws -> Data {
    let st = state()
    let full = diskPath(st.filesRootURL, path)
    if let meta = try FileStat.lookupFollowing(full),
      meta.isFile && !platform.isDehydrated(file: full, metadata: meta)
    {
      do {
        return try Data(contentsOf: full)
      } catch {
        throw ClientError("read local edit \(full.path(percentEncoded: false))", underlying: error)
      }
    }
    guard let entry = try await providerSnapshot()[path] else {
      throw ClientError("no such Cairn item: \(path)")
    }
    if entry.isDirectory {
      throw ClientError("\(path) is a folder, not a file")
    }
    // Bounded like the snapshot: the wait scales with the entry's size,
    // and past it the kernel hears ETIMEDOUT instead of hanging.
    return try await withinBoundedWait(
      MountNetworkTimeouts().blob(size: entry.size ?? 0),
      timeout: FileSystemFailure(
        ETIMEDOUT, "download \(path): the server did not answer in time")
    ) {
      try await self.blob(entry.id)
    }
  }

  /// Record folders whose children have local File Provider edits so
  /// Cairn's existing status and push scanner sees the same working tree
  /// as Finder.
  public func markProviderPath(_ path: String, includeSelf: Bool) async throws {
    var folders: [String] = []
    var folder = includeSelf ? path : parent(path)
    while true {
      folders.append(folder)
      if folder.isEmpty { break }
      folder = parent(folder)
    }
    try await update { state in state.populated.formUnion(folders) }
  }

  /// A folder now holds its entries on disk.
  /// Starts downloading every file of a full workspace in the background.
  /// It resumes after a restart and retries after a failure, until it
  /// finishes or `retire()` cancels it.
  public func startBackgroundDownload() {
    // On the Cairn file system every file reads on demand: nothing is
    // downloaded ahead.
    guard workspaceState.full, workspaceState.projection == .folder, !isRetired,
      backgroundDownload == nil
    else { return }
    backgroundDownload = Task { [self] in
      var wait: Duration = .seconds(5)
      while !Task.isCancelled {
        do {
          try await downloadEverything()
          return
        } catch is CancellationError {
          return
        } catch {
          guard !Task.isCancelled else { return }
          let root = workspaceState.root
          FileHandle.standardError.write(Data(
            "cairnd: downloading \(root): \(error); trying again in \(wait.components.seconds)s\n".utf8))
          do {
            try await Task.sleep(for: wait)
          } catch {
            return
          }
          wait = min(wait * 2, .seconds(300))
        }
      }
    }
  }

  /// Unmounting: stops the background download and every later state
  /// write, so the unmounted workspace stays gone.
  public func retire() {
    isRetired = true
    backgroundDownload?.cancel()
    backgroundDownload = nil
  }

  /// Undoes `retire()` when an unmount did not go through.
  public func reinstate() {
    isRetired = false
    startBackgroundDownload()
  }

  public func markPopulated(_ dir: String) async {
    do {
      try await update { state in state.populated.insert(dir) }
    } catch {
      noteFailure("mark \(dir) populated", error)
    }
  }

  // -- local changes -------------------------------------------------------------

  /// The open request `changeset` is stacked on, if any. `nil` rather
  /// than an error: status still answers offline. With `boundedNanoseconds`
  /// the whole lookup — both round-trips — answers within that budget, so
  /// a slow or unreachable server cannot put minutes under a local status.
  nonisolated func fetchParent(
    repo: String, changeset: UInt64, boundedNanoseconds: UInt64? = nil
  ) async -> UInt64? {
    func lookup() async -> UInt64? {
      let escaped = percentEncode(repo)
      let request: JSONValue
      do {
        request = try await api.get("/repos/\(escaped)/changesets/\(changeset)")
      } catch {
        return nil
      }
      guard let parent = request["changeset"]?["parent"]?.unsignedInteger else { return nil }
      do {
        let value = try await api.get("/repos/\(escaped)/changesets/\(parent)")
        let state = value["changeset"]?["state"]?.string
        if state == "landed" || state == "abandoned" { return nil }
        return parent
      } catch {
        return nil
      }
    }
    guard let bound = boundedNanoseconds else {
      return await lookup()
    }
    return await withTaskGroup(of: UInt64?.self) { group in
      group.addTask { await lookup() }
      group.addTask {
        do {
          try await Task.sleep(nanoseconds: bound)
        } catch {
          return nil
        }
        return nil
      }
      let answer = await group.next() ?? nil
      group.cancelAll()
      return answer
    }
  }

  /// Start or refresh the informational open-parent probe. Like main's,
  /// a stale answer is used while the replacement is fetched: whether the
  /// request is stacked is display detail, never worth a floor under the
  /// local scan.
  private func probeParent(_ st: WorkspaceState) {
    if parentProbeInFlight { return }
    guard let changeset = st.changeset else {
      parentProbe = nil
      return
    }
    if let probe = parentProbe, probe.changeset == changeset,
      Date().timeIntervalSince(probe.checkedAt) < 5
    {
      return
    }
    parentProbeInFlight = true
    let repo = st.repo
    Task.detached { [self] in
      let parent = await fetchParent(repo: repo, changeset: changeset)
      await noteParentProbe(changeset: changeset, parent: parent)
    }
  }

  private func noteParentProbe(changeset: UInt64, parent: UInt64?) {
    // A probe sent before a push can answer after the workspace moved to
    // a newer request. Request ids only grow, so the probe of the newer
    // request always wins over the late answer for the older one.
    if let known = parentProbe, known.changeset > changeset {
      parentProbeInFlight = false
      return
    }
    parentProbe = ParentProbe(changeset: changeset, parent: parent, checkedAt: Date())
    parentProbeInFlight = false
  }

  /// `api.main(repo).ok()` — the sequence when the server answers.
  nonisolated func fetchMain(_ repo: String, boundedNanoseconds: UInt64? = nil) async -> UInt64? {
    guard let bound = boundedNanoseconds else {
      do {
        return try await api.main(repo: repo)
      } catch {
        return nil
      }
    }
    return await withTaskGroup(of: UInt64?.self) { group in
      group.addTask {
        do {
          return try await self.api.main(repo: repo)
        } catch {
          return nil
        }
      }
      group.addTask {
        do {
          try await Task.sleep(nanoseconds: bound)
        } catch {
          return nil
        }
        return nil
      }
      let answer = await group.next() ?? nil
      group.cancelAll()
      return answer
    }
  }

  /// Runs `body` with this workspace's sync journal open, exactly as a sync
  /// holds it between its steps; tests use it to pause inside that window.
  package func withOpenSyncJournal(_ body: @Sendable () async throws -> Void) async throws {
    journaledSyncs += 1
    defer { journaledSyncs -= 1 }
    _ = try SyncJournal(state: state(), store: store)
    defer {
      do { try SyncJournal.recover(state: state(), store: store) }
      catch { noteFailure("close the sync journal", error) }
    }
    try await body()
  }

  /// `status`: where the workspace stands against its base and main. With
  /// pathspecs the scan itself is pruned, rather than scanning everything
  /// and throwing most of the answer away.
  public func status(only: [String] = []) async throws -> Status {
    var current = state()
    if SyncJournal.requiresRecovery(for: current, store: store) {
      // A sync running right now keeps its journal until it commits; a
      // status that came in between its steps answers after it rather than
      // calling the workspace interrupted (2026-12-17). Only a journal no
      // running sync owns is one an interrupted sync left.
      while journaledSyncs > 0 {
        try checkWorkspaceCancellation()
        try await Task.sleep(nanoseconds: 50_000_000)
      }
      current = state()
    }
    let st = current
    if SyncJournal.requiresRecovery(for: st, store: store) {
      throw ClientError("workspace sync has pending file updates; run cairn sync to recover if it was interrupted")
    }
    // Main is informational. The first answer gives the probe a short
    // grace period beside the scan; later answers use the cached value and
    // refresh it in the background. A slow or unavailable repository
    // endpoint never puts a floor under a local scan.
    let probeInitially = mainProbe == nil && !mainProbeInFlight
    let initialMainTask: Task<UInt64?, Never>?
    if probeInitially {
      initialMainTask = Task.detached { [self] in
        await self.fetchMain(st.repo, boundedNanoseconds: Self.statusMainProbeGraceNanoseconds)
      }
    } else {
      probeMain(st.repo)
      initialMainTask = nil
    }
    // The open parent is informational too, and probed the same way: it
    // is two server round-trips, so an unbounded wait here is minutes of
    // `cairn status` whenever the server is slow — exactly what the main
    // probe's grace period exists to prevent.
    let parentInitially = st.changeset != nil && parentProbe?.changeset != st.changeset
      && !parentProbeInFlight
    let initialParentTask: Task<UInt64?, Never>?
    if parentInitially, let changeset = st.changeset {
      initialParentTask = Task.detached { [self] in
        await self.fetchParent(
          repo: st.repo, changeset: changeset,
          boundedNanoseconds: Self.statusMainProbeGraceNanoseconds)
      }
    } else {
      probeParent(st)
      initialParentTask = nil
    }
    let (changes, ignored) = try await self.changes(st, only: only)
    let initialMain: UInt64?
    if let initialMainTask {
      initialMain = await initialMainTask.value
    } else {
      initialMain = nil
    }
    if probeInitially {
      mainProbe = MainProbe(value: initialMain, checkedAt: Date())
    }
    // The base is always a sequence main has passed, so a main below it is
    // a stale answer (one from before this workspace's sync or landing):
    // ask again rather than tell the user to sync backwards.
    var main = probeInitially ? initialMain : mainProbe?.value
    if let known = main, known < st.base {
      main = await fetchMain(st.repo, boundedNanoseconds: Self.statusMainProbeGraceNanoseconds)
      mainProbe = MainProbe(value: main, checkedAt: Date())
    }
    let parent: UInt64?
    if let initialParentTask, let changeset = st.changeset {
      parent = await initialParentTask.value
      parentProbe = ParentProbe(changeset: changeset, parent: parent, checkedAt: Date())
    } else if let probe = parentProbe, probe.changeset == st.changeset {
      parent = probe.parent
    } else {
      parent = nil
    }
    try Task.checkCancellation()
    return Status(
      repo: st.repo,
      root: st.root,
      prefix: st.prefix,
      base: st.base,
      main: main,
      changeset: st.changeset,
      parent: parent,
      task: st.task,
      populated: st.populated.count,
      full: st.full,
      downloading: downloading,
      changes: changes.filter { within($0.key, only: only) }
        .sorted { $0.key < $1.key }.map(\.value),
      ignored: ignored.filter { within($0, only: only) },
      conflicts: st.merge?.conflicts.filter { within($0.key, only: only) }
        .sorted { $0.key < $1.key }
        .map { path, conflict in
          var entry = ConflictEntry(path: path, conflict: conflict)
          entry.remains = remains(st, path, conflict).note
          return entry
        } ?? [],
      mergingFrom: st.merge?.from,
      warnings: driftWarnings(
        state: st, main: main, hasChanges: !changes.isEmpty, now: Date()),
      projection: st.projection)
  }

  /// Every file that differs from the base, by path; and files outside the
  /// workspace's path. `only` limits both the answer and, when no usable
  /// invalidation journal exists, the scan itself.
  func changes(_ st: WorkspaceState, only: [String] = []) async throws -> ([String: Change], [String]) {
    try await acquireScan()
    defer { releaseScan() }
    // A cold scoped command should hash just its selected files. Reading
    // and rewriting the entire persisted table for one path can cost more
    // than the scan itself. Preserve a warm table if one is available.
    let scoped = !Pathspecs(only).specs.isEmpty
    if scoped && activeHashes == nil {
      activeHashes = IdleHashTables.shared.take(hashTableKey)
    }
    let temporaryHashes = scoped && activeHashes == nil
    if temporaryHashes { activeHashes = [:] }
    defer {
      if temporaryHashes {
        activeHashes = nil
        fileHashesChanged = false
      }
    }
    #if os(Linux) || os(macOS)
      var found = try await watchedChanges(st, only: only)
    #else
      var found = try await scanFilesystem(st, only: only)
    #endif
    // The scan's work is complete here; persisting its accelerator must not
    // keep a cancelled status or diff alive after the client has gone away.
    try Task.checkCancellation()
    if !scoped { saveHashes() }
    // A conflict's `path~ours` / `path~theirs` are part of the conflict.
    let sides = conflictSideFiles(st.merge)
    if !sides.isEmpty {
      found.0 = found.0.filter { !sides.contains($0.key) }
    }
    try Task.checkCancellation()
    return found
  }

  /// Start or refresh the informational main probe. A stale value is returned
  /// while the replacement is fetched; a slow or unreachable server therefore
  /// changes what status knows about main, never whether local edits are seen.
  private func probeMain(_ repo: String) {
    if mainProbeInFlight { return }
    if let probe = mainProbe, Date().timeIntervalSince(probe.checkedAt) < 5 {
      return
    }
    mainProbeInFlight = true
    let api = self.api
    Task.detached { [self] in
      let value: UInt64?
      do {
        value = try await api.main(repo: repo)
      } catch {
        value = nil
      }
      await noteMainProbe(value)
    }
  }

  private func noteMainProbe(_ value: UInt64?) {
    // A probe sent before a sync can answer after it: main never moves
    // back, so the older answer loses.
    let known = mainProbe?.value
    let newest = value.map { max($0, known ?? 0) } ?? known
    mainProbe = MainProbe(value: newest, checkedAt: Date())
    mainProbeInFlight = false
  }

  /// Records main as a sync, push or landing just saw it, so the next
  /// status does not show an older probe.
  func noteMain(_ value: UInt64) {
    if let known = mainProbe?.value, known > value { return }
    mainProbe = MainProbe(value: value, checkedAt: Date())
  }

  /// Normalize pathspecs once for scan-coverage accounting.
  private nonisolated static func scanSpecs(_ raw: [String]) -> [String] {
    Array(Set(Pathspecs(raw).specs)).sorted()
  }

  /// Whether every requested pathspec is inside coverage already scanned.
  /// The root pathspec is covered only by a full-root scan: knowing every
  /// existing top-level child says nothing about a new sibling created later.
  private nonisolated static func coverageSatisfies(
    _ specs: [String], coverage: Set<String>
  ) -> Bool {
    if specs.isEmpty { return coverage.contains("") }
    return specs.allSatisfy { spec in
      coverage.contains { covered in
        covered.isEmpty || covered == spec || spec.hasPrefix(covered + "/")
      }
    }
  }

  /// Drop dirty descendants subsumed by a dirty parent. Sorting makes that
  /// linear; scanning a file pathspec already has the same within/under shape
  /// as scanning a directory of the same name, so this is never narrowing.
  private nonisolated static func compressedDirtyPaths(_ paths: Set<String>) -> [String] {
    if paths.contains("") { return [""] }
    var compressed: [String] = []
    for path in paths.sorted() {
      if let last = compressed.last, path.hasPrefix(last + "/") {
        continue
      }
      compressed.append(path)
    }
    return compressed
  }

  /// The first index whose path is not less than `bound`.
  private nonisolated static func lowerBound(_ sorted: [String], _ bound: String) -> Int {
    var low = 0
    var high = sorted.count
    while low < high {
      let middle = (low + high) / 2
      if sorted[middle] < bound {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low
  }

  /// Visit the exact pathspec and every descendant in sorted order. The two
  /// are not necessarily adjacent (`spec!` sorts before `spec/`), so this is
  /// two binary-searched ranges rather than one slice.
  private nonisolated static func forEachPathWithin(
    _ sorted: [String], spec: String, body: (String) -> Void
  ) {
    let exact = lowerBound(sorted, spec)
    if exact < sorted.count && sorted[exact] == spec {
      body(sorted[exact])
    }
    let descendantPrefix = spec + "/"
    var index = lowerBound(sorted, descendantPrefix)
    while index < sorted.count, sorted[index].hasPrefix(descendantPrefix) {
      body(sorted[index])
      index += 1
    }
  }

  /// The cached observation restricted to the caller's pathspecs. The cache
  /// itself is workspace-wide; filtering here keeps scan users independent of
  /// how much of the tree happened to be covered already.
  private nonisolated static func filteredObservation(
    _ observation: ScanObservation, only: [String]
  ) -> ([String: Change], [String]) {
    let specs = scanSpecs(only)
    if specs.isEmpty {
      return (observation.changes, observation.sortedIgnored)
    }
    var changes: [String: Change] = [:]
    var ignored: [String] = []
    for spec in specs {
      forEachPathWithin(observation.sortedChangePaths, spec: spec) { path in
        changes[path] = observation.changes[path]
      }
      forEachPathWithin(observation.sortedIgnored, spec: spec) { path in
        if ignored.last != path { ignored.append(path) }
      }
    }
    return (changes, ignored)
  }

  #if os(Linux) || os(macOS)
    /// The workspace's recursive directory watch, installed lazily on the
    /// first scan. Failure is permanent for this Workspace actor: the scanner
    /// then keeps its old always-stat behavior rather than trusting a hint
    /// known to be incomplete.
    private func watchForScan(_ st: WorkspaceState) async -> WorkspaceDirectoryWatch? {
      guard !directoryWatchFailed else { return nil }
      if let directoryWatch { return directoryWatch }
      let rootPath = st.filesRootURL.path(percentEncoded: false)
      #if os(macOS)
        // Resume the journal a previous daemon stored: its scan plus every
        // change since, replayed by FSEvents, is this tree now.
        let journal = await loadScanJournal(st)
        guard let watch = WorkspaceDirectoryWatch(rootPath: rootPath, since: journal?.eventId)
        else {
          directoryWatchFailed = true
          return nil
        }
        if let journal, journal.volume == watch.volumeIdentity {
          let ignored = Set(journal.ignored)
          await IdleObservations.shared.park(
            ScanObservation(
              base: journal.base, changes: journal.changes, ignored: ignored, coverage: [""],
              sortedChangePaths: journal.changes.keys.sorted(), sortedIgnored: ignored.sorted()),
            for: hashTableKey)
        }
      #else
        guard let watch = WorkspaceDirectoryWatch(rootPath: rootPath) else {
          directoryWatchFailed = true
          return nil
        }
      #endif
      do {
        try await watch.install()
      } catch {
        noteFailure("watch \(rootPath)", error)
        directoryWatchFailed = true
        return nil
      }
      directoryWatch = watch
      return watch
    }

    /// Scan through the inotify invalidation journal. The first scan of a
    /// path behaves exactly as before. Thereafter only paths the kernel
    /// reported dirty are scanned again; coverage that saw no event is reused.
    /// Events outside all coverage may be discarded because a later first
    /// scan of that coverage observes the then-current tree anyway.
    private func watchedChanges(
      _ st: WorkspaceState, only: [String]
    ) async throws -> ([String: Change], [String]) {
      guard let watch = await watchForScan(st) else {
        return try await scanFilesystem(st, only: only)
      }
      var observation = await IdleObservations.shared.take(hashTableKey)
      if observation?.base != st.base { observation = nil }
      #if os(macOS)
        // Every change after this id is replayed to the next daemon; the
        // scan below starts after it, so it covers everything before.
        let eventIdBeforeScan = WorkspaceDirectoryWatch.currentEventId()
      #endif
      let invalidation = await watch.drain(synchronize: observation != nil)
      if invalidation.failed {
        directoryWatchFailed = true
        directoryWatch = nil
        return try await scanFilesystem(st, only: only)
      }

      let requestedSpecs = Self.scanSpecs(only)
      let scanGeneration = invalidation.generation
      let requested = Pathspecs(requestedSpecs)
      var scanSpecs = requestedSpecs
      if invalidation.overflowed || invalidation.scanEverything {
        // Loss of journal coverage invalidates all prior answers. Only
        // rebuild the portion requested, even after an event storm.
        observation = nil
      } else if let current = observation,
        Self.coverageSatisfies(requestedSpecs, coverage: current.coverage)
      {
        if !invalidation.paths.contains(where: requested.intersects) {
          // Unrelated edits remain pending for a later wider scan.
          await IdleObservations.shared.park(current, for: hashTableKey)
          return Self.filteredObservation(current, only: requestedSpecs)
        }
        if requestedSpecs.isEmpty && !invalidation.paths.contains("") {
          scanSpecs = Self.compressedDirtyPaths(invalidation.paths)
        } else {
          observation = nil
        }
      } else {
        observation = nil
      }

      let fresh = try await scanFilesystem(st, only: scanSpecs)
      // Pull events emitted while the scan ran. They carry generations after
      // `scanGeneration`, so clearing below cannot mistake them for scanned
      // state; a queue overflow among them likewise survives for the next scan.
      let afterScan = await watch.drain(synchronize: false)
      if afterScan.failed {
        directoryWatchFailed = true
        directoryWatch = nil
        return try await scanFilesystem(st, only: only)
      }

      let result: ScanObservation
      if var updated = observation {
        // Only a whole-workspace request can extend a previous full scan.
        // Leave its root coverage intact across subsequent edits.
        let dirty = Pathspecs(scanSpecs)
        updated.changes = updated.changes.filter { !dirty.within($0.key) }
        updated.changes.merge(fresh.0) { _, new in new }
        updated.ignored = updated.ignored.filter { !dirty.within($0) }
        updated.ignored.formUnion(fresh.1)
        updated.sortedChangePaths = updated.changes.keys.sorted()
        updated.sortedIgnored = updated.ignored.sorted()
        result = updated
      } else {
        result = ScanObservation(
          base: st.base,
          changes: fresh.0,
          ignored: Set(fresh.1),
          coverage: requestedSpecs.isEmpty ? [""] : Set(requestedSpecs),
          sortedChangePaths: fresh.0.keys.sorted(),
          sortedIgnored: fresh.1.sorted())
      }
      await watch.clearScanned(scanGeneration: scanGeneration)
      await IdleObservations.shared.park(result, for: hashTableKey)
      #if os(macOS)
        if result.coverage.contains(""), !afterScan.overflowed, let volume = watch.volumeIdentity {
          await saveScanJournal(
            ScanJournal(
              base: result.base, eventId: eventIdBeforeScan, volume: volume,
              changes: result.changes, ignored: result.sortedIgnored))
        }
      #endif
      return Self.filteredObservation(result, only: only)
    }

    #if os(macOS)
      /// The stored scan for this base, decoded off the actor's hot path on
      /// the scan lane; nil when there is none or it is for another base.
      private func loadScanJournal(_ st: WorkspaceState) async -> ScanJournal? {
        let store = store
        let url = store.scanJournalFile(id: st.id)
        let journal = try? await WorkspaceScanBudget.shared.withBlockingPermit {
          store.load(ScanJournal.self, from: url)
        }
        guard let journal = journal ?? nil, journal.base == st.base else { return nil }
        return journal
      }

      private func saveScanJournal(_ journal: ScanJournal) async {
        let store = store
        let url = store.scanJournalFile(id: workspaceState.id)
        do {
          try await WorkspaceScanBudget.shared.withBlockingPermit {
            try store.save(journal, to: url)
          }
        } catch {
          noteFailure("save the status journal", error)
        }
      }
    #endif
  #endif

  /// One file whose contents must be read: the cache did not match its
  /// metadata. `baseBlob` is set for a file the base already had (the hash is
  /// compared) and absent for an addition (the hash is always the change).
  private struct PendingFileHash: Sendable {
    var path: String
    var full: URL
    var meta: FileStat
    var baseBlob: String?
    var baseExecutable: Bool
    /// The base has a link here, so a file is a change whatever it holds.
    var baseIsLink = false
    /// The workspace-relative cache key, computed once.
    var key: String
    /// The absolute on-disk path, computed once. `URL.path` allocates (and can
    /// probe the filesystem) on access, so content reads must not ask it again.
    var readPath: String
  }

  /// One worker's answer; `blob` is absent when the file vanished between
  /// the metadata scan and the read, exactly as `gone_is_none` means in Rust.
  private struct ComputedFileHash: Sendable {
    var key: String
    var blob: String?
  }

  /// A directory to inspect, with its base entries. The worker indexes them
  /// so even that per-file preparation is parallel rather than serialized on
  /// the workspace actor.
  private struct DirectoryScanInput: Sendable {
    var directory: String
  }

  /// Everything one directory contributes to the scan. Child tasks produce
  /// these independently; the actor only unions them and enqueues real
  /// directories they discovered.
  private struct ScannedDirectory: Sendable {
    var directory: String
    /// The scan path itself is not a real directory — a symlink or file
    /// where a filled folder used to be. `populated` is persisted, so a
    /// path that once was a directory stays in the scan queue after being
    /// replaced; scanning it anyway would follow the link and re-create
    /// the target's tree as phantom additions under the link's path.
    var notDirectory: Bool = false
    var realDirectories: [String] = []
    /// Roots of directories that are wholly new on disk. They are scanned
    /// after directory metadata so one large added tree does not serialize
    /// or nest inside the worker that happened to notice it.
    var addedRoots: [AddedDirectory] = []
    /// Unfilled directory markers whose immutable trees may have to be
    /// physically structured before scanning. `atBase` means a directory of
    /// the same path exists in the base: that marker can be the unchanged
    /// original (cheap and clean) or a different unfilled tree copied over it
    /// (an edit), so the actor resolves its base tree id before deciding.
    var unfilledDirectories: [(path: String, treeId: String, atBase: Bool)] = []
    var changes: [String: Change] = [:]
    var ignored: [String] = []
    var pending: [PendingFileHash] = []
    /// Dataless files whose blob xattrs were read. These rows let the next
    /// scan answer from its metadata cache without probing the xattr again.
    var placeholderRows: [CachedFileHash] = []
    /// Generated output and ignored files met on the way (`LocalOutputs`).
    var outputs = OutputsFound()
  }

  /// Every file under `directory` in an already materialized snapshot. This
  /// is `View.filesUnder` without a second actor hop or request: the scan has
  /// exactly the same immutable snapshot in memory.
  private nonisolated static func filesUnder(
    _ snapshot: Snapshot, directory: String
  ) -> [(path: String, entry: ViewEntry)] {
    var files: [(path: String, entry: ViewEntry)] = []
    var stack = [directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))]
    while let current = stack.popLast() {
      for entry in snapshot[current] ?? [] {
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

  /// One new directory whose children still need scanning.
  private struct AddedDirectory: Sendable {
    var full: URL
    var path: String
  }

  /// What one level of a new directory contributes.
  private struct ScannedAddedDirectory: Sendable {
    var directories: [AddedDirectory] = []
    var changes: [String: Change] = [:]
    var pending: [PendingFileHash] = []
    /// Dataless files whose blob xattrs were read in an added tree.
    var placeholderRows: [CachedFileHash] = []
    var outputs = OutputsFound()
  }

  /// The immutable tree marker of an unfilled backing directory. Tree ids
  /// are opaque server values; only presence matters here because the id is
  /// resolved through the repository's tree service before it is trusted.
  private nonisolated static func unfilledTreeId(_ directory: URL) -> String? {
    guard let id = getXattr(directory, BackingAttributes.unfilled)
      .flatMap({ String(data: $0, encoding: .utf8) }), !id.isEmpty
    else { return nil }
    return id
  }

  /// The immutable blob a dataless backing placeholder names, validated
  /// before the scan trusts it. Sparse zero bytes are the representation,
  /// never the contents: a moved or copied placeholder is the blob its
  /// marker names, while a malformed marker must fall through to hashing
  /// what is actually on disk.
  private nonisolated static func datalessPlaceholderBlob(_ file: URL, meta: FileStat) -> String? {
    guard meta.allocatedBytes == 0,
      let id = getXattr(file, BackingAttributes.blob).flatMap({ String(data: $0, encoding: .utf8) }),
      isBlobId(id)
    else { return nil }
    return id
  }

  /// The metadata-bound hash-cache row for a placeholder whose xattr was read.
  private nonisolated static func placeholderHashRow(
    path: String, meta: FileStat, blob: String
  ) -> CachedFileHash {
    CachedFileHash(
      path: path, length: meta.size,
      seconds: meta.modifiedSeconds,
      nanoseconds: UInt32(meta.modifiedNanoseconds),
      inode: meta.inode,
      changedSeconds: meta.changedSeconds,
      changedNanoseconds: UInt32(meta.changedNanoseconds),
      mode: meta.mode,
      blobId: blob)
  }

  /// Inspect the immediate children of one new directory. Subdirectories
  /// are returned rather than recursively scanned here: a large added tree
  /// is work-shared across the bounded group in `scanAddedUnder` instead of
  /// being one long serial recursion inside a single directory worker.
  private nonisolated static func scanAddedDirectory(
    _ input: AddedDirectory, skip: Gitignore, only: Pathspecs,
    hashCache: [String: CachedFileHash], filesRootPath: String
  ) throws -> ScannedAddedDirectory {
    var scanned = ScannedAddedDirectory()
    // The root was a real directory when its parent was scanned; if it has
    // been replaced by a symlink since, listing it would scan the target's
    // tree as phantom additions under the link's path.
    if try FileStat.lookup(path: input.full.path(percentEncoded: false))?.isDirectory != true {
      return scanned
    }
    guard let names = listDirectory(input.full) else { return scanned }
    let inputFullPath = input.full.path(percentEncoded: false)
    var entriesSinceCancellationCheck = 0
    for name in names {
      entriesSinceCancellationCheck += 1
      if entriesSinceCancellationCheck >= 128 {
        entriesSinceCancellationCheck = 0
        try checkWorkspaceCancellation()
      }
      let childPath = join(input.path, name)
      guard only.intersects(childPath) else { continue }
      let childFullPath = joinFileSystemPath(inputFullPath, name)
      guard let meta = try FileStat.lookup(path: childFullPath) else { continue }
      let child = input.full.appendingPathComponent(name, isDirectory: meta.isDirectory)
      if junk(name) { continue }
      if scanned.outputs.note(
        childPath, isDirectory: meta.isDirectory,
        isBuildOutput: meta.isDirectory && buildOutput(name, at: child),
        isIgnored: skip.isIgnored(childPath, isDirectory: meta.isDirectory))
      {
        continue
      }
      if meta.isDirectory {
        scanned.directories.append(AddedDirectory(full: child, path: childPath))
      } else if meta.isSymbolicLink {
        guard only.within(childPath) else { continue }
        scanned.changes[childPath] = .added(
          path: childPath, blob: blobId(of: try readLinkTarget(childFullPath)))
      } else if meta.isFile {
        // Named pipes and sockets' names are never tracked.
        guard only.within(childPath) else { continue }
        guard let cacheKey = relativeWorkspacePath(childFullPath, root: filesRootPath)
        else { continue }
        if let blob = Self.datalessPlaceholderBlob(child, meta: meta) {
          scanned.changes[childPath] = .added(path: childPath, blob: blob)
          scanned.placeholderRows.append(Self.placeholderHashRow(path: cacheKey, meta: meta, blob: blob))
        } else if let blob = cachedBlob(in: hashCache, key: cacheKey, meta: meta) {
          scanned.changes[childPath] = .added(path: childPath, blob: blob)
        } else {
          scanned.pending.append(
            PendingFileHash(
              path: childPath, full: child, meta: meta, baseBlob: nil,
              baseExecutable: false, key: cacheKey, readPath: childFullPath))
        }
      }
    }
    return scanned
  }

  /// Every file under a folder that is new on disk. Pathspecs prune the walk
  /// before metadata is read where the path itself is enough to know it cannot
  /// matter; uncached files are queued here and hashed by the scan's bounded
  /// group. This uses the scan's immutable cache snapshot, so it can run in a
  /// directory worker rather than on the workspace actor.
  private nonisolated static func scanAddedUnder(
    _ full: URL, at path: String, skip: Gitignore, only: Pathspecs,
    hashCache: [String: CachedFileHash], filesRootPath: String
  ) async throws -> (changes: [String: Change], pending: [PendingFileHash], placeholderRows: [CachedFileHash]) {
    let scanned = try await scanAddedRoots(
      [AddedDirectory(full: full, path: path)], skip: skip, only: only, hashCache: hashCache,
      filesRootPath: filesRootPath)
    return (scanned.changes, scanned.pending, scanned.placeholderRows)
  }

  /// Inspect every added root with one bounded work-sharing group. New
  /// directories discovered at any level are appended to the shared queue,
  /// so a deep tree uses the same small worker pool instead of recursion or
  /// one nested group per directory.
  private nonisolated static func scanAddedRoots(
    _ roots: [AddedDirectory], skip: Gitignore, only: Pathspecs,
    hashCache: [String: CachedFileHash], filesRootPath: String
  ) async throws -> (changes: [String: Change], pending: [PendingFileHash], placeholderRows: [CachedFileHash], outputs: OutputsFound) {
    if roots.isEmpty { return ([:], [], [], OutputsFound()) }
    let workerCount = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))
    return try await withThrowingTaskGroup(of: ScannedAddedDirectory.self) { group in
      var changes: [String: Change] = [:]
      var pending: [PendingFileHash] = []
      var placeholderRows: [CachedFileHash] = []
      var outputs = OutputsFound()
      var directories = roots
      var next = 0
      var running = 0
      while next < directories.count || running > 0 {
        while running < workerCount && next < directories.count {
          let input = directories[next]
          next += 1
          running += 1
          group.addTask {
            try await WorkspaceScanBudget.shared.withBlockingPermit {
              try scanAddedDirectory(
                input, skip: skip, only: only, hashCache: hashCache,
                filesRootPath: filesRootPath)
            }
          }
        }
        guard running > 0, let scanned = try await group.next() else { break }
        running -= 1
        changes.merge(scanned.changes) { _, new in new }
        pending.append(contentsOf: scanned.pending)
        placeholderRows.append(contentsOf: scanned.placeholderRows)
        outputs.merge(scanned.outputs)
        directories.append(contentsOf: scanned.directories)
      }
      return (changes, pending, placeholderRows, outputs)
    }
  }

  /// Whether a scan-queue path can no longer be reached as a real directory
  /// without crossing a symlink: itself or any ancestor replaced by a link
  /// or a file, or gone. `populated` is persisted, so entries outlive the
  /// shape they were recorded in.
  private nonisolated static func scanPathIsUnreachable(
    filesRoot: URL, directory: String
  ) throws -> Bool {
    if directory.isEmpty { return false }
    let rootPath = filesRoot.path(percentEncoded: false)
    var prefix = ""
    for component in directory.split(separator: "/") {
      prefix = prefix.isEmpty ? String(component) : prefix + "/" + String(component)
      let candidate = joinFileSystemPath(rootPath, prefix)
      guard let meta = try FileStat.lookup(path: candidate), meta.isDirectory else { return true }
    }
    return false
  }

  /// Inspect one directory completely. This is the bulk of a clean status
  /// scan — directory listing, `lstat`, cache comparison and, only when the
  /// cache cannot answer, an xattr probe — so it runs off the workspace actor
  /// in a bounded group. Its base entries come from the scan's one immutable
  /// file snapshot, never a tree request or cache read per directory. It
  /// scales with metadata but not file size.
  private nonisolated static func scanDirectory(
    filesRoot: URL, input: DirectoryScanInput, view: View,
    snapshot: Snapshot, platform: any WorkspacePlatform, only: Pathspecs,
    hashCache: [String: CachedFileHash], skip: Gitignore, populated: Set<String>,
    full: Bool, deletable: DeletionScope, unfilledAsReal: Bool
  ) throws -> ScannedDirectory {
    var scanned = ScannedDirectory(directory: input.directory)
    if try Self.scanPathIsUnreachable(filesRoot: filesRoot, directory: input.directory) {
      // Replaced by a symlink or a file since the path entered the scan
      // queue (or removed entirely) — or sitting under one. The leaf belongs
      // to the parent's scan: a link's content is its target string, never
      // the tree it points at. Every ancestor is checked because a path
      // below a link still resolves through it as a real directory.
      scanned.notDirectory = true
      return scanned
    }
    // The scan's immutable base snapshot: one indexed file list for the
    // coverage rather than one folder-listing request per directory.
    let baseEntries = snapshot[input.directory] ?? []
    var baseByName: [String: ViewEntry] = [:]
    for entry in baseEntries where baseByName[entry.name] == nil {
      baseByName[entry.name] = entry
    }
    let dir = input.directory
    let filesRootPath = filesRoot.path(percentEncoded: false)
    let fullDirectory = diskPath(filesRoot, dir)
    let fullDirectoryPath = fullDirectory.path(percentEncoded: false)
    guard let names = listDirectory(fullDirectory) else { return scanned }
    var seen = Set<String>()

    var entriesSinceCancellationCheck = 0
    for name in names {
      entriesSinceCancellationCheck += 1
      if entriesSinceCancellationCheck >= 128 {
        entriesSinceCancellationCheck = 0
        try checkWorkspaceCancellation()
      }
      let path = join(dir, name)
      seen.insert(name)
      if !view.covers(path) {
        if only.within(path) {
          scanned.ignored.append(path)
        }
        continue
      }
      let base = baseByName[name]
      // A path neither under a pathspec nor on the way to one cannot
      // contribute to the filtered answer. In particular this avoids the
      // metadata lookup itself for siblings in large filled folders.
      guard only.intersects(path) else { continue }
      let childFullPath = joinFileSystemPath(fullDirectoryPath, name)
      // An entry that vanished between listing and looking is gone. Metadata
      // is read before the child URL exists: an unhinted URL construction
      // would itself stat the child, doubling every clean-scan lookup.
      guard let meta = try FileStat.lookup(path: childFullPath) else {
        seen.remove(name)
        continue
      }
      let child = fullDirectory.appendingPathComponent(name, isDirectory: meta.isDirectory)
      if base == nil {
        if junk(name) { continue }
        if scanned.outputs.note(
          path, isDirectory: meta.isDirectory,
          isBuildOutput: meta.isDirectory && buildOutput(name, at: child),
          isIgnored: skip.isIgnored(path, isDirectory: meta.isDirectory))
        {
          continue
        }
      }
      if meta.isDirectory {
        let unfilledTree = Self.unfilledTreeId(child)
        if let base {
          if base.isDirectory {
            // A filled folder is scanned in its own turn; a real one never
            // filled (not a placeholder) is scanned too, and so is an
            // unfetched one that holds anything: Cairn leaves those empty,
            // so whatever is in one was put there here (copied in, or
            // copied whole from another workspace with its marker) and is
            // the user's to push. The actor owns the dynamically growing
            // queue, so workers only report candidates. An empty unfilled
            // marker at its original base path is reported rather than
            // scanned as a real folder: the actor compares its immutable
            // tree id with the base parent listing and leaves an unchanged
            // tree untouched, while a copied replacement is structured and
            // rescanned below.
            let markerCopyWithEntries = unfilledTree != nil && holdsEntries(child)
            if let unfilledTree, !markerCopyWithEntries, !unfilledAsReal {
              scanned.unfilledDirectories.append((path: path, treeId: unfilledTree, atBase: true))
            } else if !populated.contains(path),
              !platform.isDehydrated(file: child, metadata: meta),
              unfilledTree == nil || markerCopyWithEntries || unfilledAsReal
            {
              scanned.realDirectories.append(path)
            }
          } else {
            if only.within(path) {
              scanned.changes[path] = .deleted(path: path)
            }
            if let unfilledTree {
              scanned.unfilledDirectories.append((path: path, treeId: unfilledTree, atBase: false))
            }
            scanned.addedRoots.append(AddedDirectory(full: child, path: path))
          }
        } else {
          if let unfilledTree {
            scanned.unfilledDirectories.append((path: path, treeId: unfilledTree, atBase: false))
          }
          scanned.addedRoots.append(AddedDirectory(full: child, path: path))
        }
        continue
      }
      // A named pipe or a socket's name is never tracked (and opening a
      // pipe to hash it would wait for a writer): to status it is not there.
      if !meta.isFile && !meta.isSymbolicLink {
        seen.remove(name)
        continue
      }
      // A plain file on the way to a deeper pathspec contributes nothing
      // itself: `a` is outside `a/b`. If it is a directory instead, the
      // branch above descends into it.
      guard only.within(path) else { continue }
      if meta.isSymbolicLink {
        // A link's content is its target, read verbatim, never followed.
        let blob = blobId(of: try readLinkTarget(childFullPath))
        if let base, base.isDirectory {
          for (file, _) in filesUnder(snapshot, directory: path)
          where only.within(file) {
            scanned.changes[file] = .deleted(path: file)
          }
          scanned.changes[path] = .added(path: path, blob: blob)
        } else if let base {
          if !(base.isLink && base.id == blob) {
            scanned.changes[path] = .modified(path: path, blob: blob)
          }
        } else {
          scanned.changes[path] = .added(path: path, blob: blob)
        }
        continue
      }
      guard let cacheKey = relativeWorkspacePath(childFullPath, root: filesRootPath)
      else { continue }
      if let base {
        if !base.isDirectory {
          let cached = cachedBlob(in: hashCache, key: cacheKey, meta: meta)
          // A metadata-cache hit cannot become a placeholder without ctime
          // changing (setting the xattr is itself metadata), so clean cached
          // files need no xattr probe at all.
          func markerMatchesBase() -> Bool {
            guard let marker = getXattr(child, BackingAttributes.blob) else { return true }
            return String(data: marker, encoding: .utf8) == base.id
          }
          let dehydrated =
            !full && cached == nil && !base.isLink
            && platform.isDehydrated(file: child, metadata: meta) && markerMatchesBase()
          if dehydrated {
            // A dataless placeholder still exposes mode edits. Its blob is
            // the base entry's: the contents cannot have been edited without
            // hydration, so no read is needed — only the executable bit is
            // compared. A copied or malformed marker naming another blob is
            // not trusted to make the file clean.
            if meta.isExecutable != base.executable {
              scanned.changes[path] = .modified(path: path, blob: base.id)
            }
            // The xattr proves which blob this dataless file represents.
            // Remember it under the full metadata stamp too: next time a
            // cache hit answers before any xattr probe, while a mode or
            // replacement edit still invalidates through ctime/mode.
            scanned.placeholderRows.append(
              Self.placeholderHashRow(path: cacheKey, meta: meta, blob: base.id))
            continue
          }
          if let cached {
            if cached != base.id || base.isLink || meta.isExecutable != base.executable {
              scanned.changes[path] = .modified(path: path, blob: cached)
            }
          } else {
            scanned.pending.append(
              PendingFileHash(
                path: path, full: child, meta: meta, baseBlob: base.id,
                baseExecutable: base.executable, baseIsLink: base.isLink, key: cacheKey,
                readPath: childFullPath))
          }
        } else {
          for (file, _) in filesUnder(snapshot, directory: path)
          where only.within(file) {
            scanned.changes[file] = .deleted(path: file)
          }
          if let blob = Self.datalessPlaceholderBlob(child, meta: meta) {
            scanned.changes[path] = .added(path: path, blob: blob)
            scanned.placeholderRows.append(Self.placeholderHashRow(path: cacheKey, meta: meta, blob: blob))
          } else if let blob = cachedBlob(in: hashCache, key: cacheKey, meta: meta) {
            scanned.changes[path] = .added(path: path, blob: blob)
          } else {
            scanned.pending.append(
              PendingFileHash(
                path: path, full: child, meta: meta, baseBlob: nil,
                baseExecutable: false, key: cacheKey, readPath: childFullPath))
          }
        }
      } else {
        if let blob = Self.datalessPlaceholderBlob(child, meta: meta) {
          scanned.changes[path] = .added(path: path, blob: blob)
          scanned.placeholderRows.append(Self.placeholderHashRow(path: cacheKey, meta: meta, blob: blob))
        } else if let blob = cachedBlob(in: hashCache, key: cacheKey, meta: meta) {
          scanned.changes[path] = .added(path: path, blob: blob)
        } else {
          scanned.pending.append(
            PendingFileHash(
              path: path, full: child, meta: meta, baseBlob: nil,
              baseExecutable: false, key: cacheKey, readPath: childFullPath))
        }
      }
    }

    // Missing from disk counts as deleted only where the workspace had the
    // files: what `cairn fetch` downloaded. Elsewhere a sparse workspace
    // never downloaded them, so their absence is not an edit.
    for entry in baseEntries where !seen.contains(entry.name) {
      let path = join(dir, entry.name)
      if entry.isDirectory {
        guard only.intersects(path), deletable.intersects(path) else { continue }
        // Removing a directory that was itself visible removes everything
        // under it, even parts never materialized individually. Removing a
        // merely real but never-filled directory does not: its base contents
        // were never entries of the workspace in the first place.
        let visibleDirectoryRemoved = deletable.removesContentsOfVisibleDirectory(path)
        for (file, _) in filesUnder(snapshot, directory: path)
        where only.within(file) && (visibleDirectoryRemoved || deletable.counts(file)) {
          scanned.changes[file] = .deleted(path: file)
        }
      } else if only.within(path), deletable.counts(path) {
        scanned.changes[path] = .deleted(path: path)
      }
    }
    return scanned
  }

  /// Inspect a batch of directories in one child task. Batching keeps task
  /// scheduling small while still letting large or slow directories overlap.
  private nonisolated static func scanDirectories(
    filesRoot: URL, inputs: [DirectoryScanInput], view: View,
    snapshot: Snapshot, platform: any WorkspacePlatform, only: Pathspecs,
    hashCache: [String: CachedFileHash], skip: Gitignore, populated: Set<String>,
    full: Bool, deletable: DeletionScope, unfilledAsReal: Bool
  ) throws -> [ScannedDirectory] {
    var scanned: [ScannedDirectory] = []
    scanned.reserveCapacity(inputs.count)
    for input in inputs {
      try checkWorkspaceCancellation()
      scanned.append(
        try scanDirectory(
          filesRoot: filesRoot, input: input, view: view,
          snapshot: snapshot, platform: platform, only: only, hashCache: hashCache, skip: skip,
          populated: populated, full: full, deletable: deletable,
          unfilledAsReal: unfilledAsReal))
    }
    return scanned
  }

  private func scanFilesystem(_ st: WorkspaceState, only: [String] = []) async throws -> ([String: Change], [String]) {
    var scan = try await scanMetadata(st, only: only)

    // Content reads are the only part of a clean scan proportional to file
    // size. They are independent of one another, so a bounded group hashes
    // them off the actor while metadata scanning is parallel too. Hashing is
    // chunked: holding every pending row, every computed id and the finished
    // cache at once multiplied peak memory on a large clean tree.
    var pending = scan.pending
    scan.pending = []
    let chunkSize = 1000
    var chunkStart = 0
    while chunkStart < pending.count {
      try Task.checkCancellation()
      let chunkEnd = min(chunkStart + chunkSize, pending.count)
      let chunk = Array(pending[chunkStart..<chunkEnd])
      chunkStart = chunkEnd
      let computed = try await hashFiles(chunk)
      for request in chunk {
        guard let blob = computed[request.key] else { continue }
        // Keys repeat across every scan and every fleet workspace onto one
        // repository layout; interning keeps the path bytes once per daemon.
        fileHashes[StringInterner.intern(request.key)] = CachedFileHash(
          path: "", length: request.meta.size,
          seconds: request.meta.modifiedSeconds,
          nanoseconds: UInt32(request.meta.modifiedNanoseconds),
          inode: request.meta.inode,
          changedSeconds: request.meta.changedSeconds,
          changedNanoseconds: UInt32(request.meta.changedNanoseconds),
          mode: request.meta.mode,
          blobId: blob)
        fileHashesChanged = true
        if let baseBlob = request.baseBlob {
          if blob != baseBlob || request.baseIsLink
            || request.meta.isExecutable != request.baseExecutable
          {
            scan.out[request.path] = .modified(path: request.path, blob: blob)
          }
        } else {
          scan.out[request.path] = .added(path: request.path, blob: blob)
        }
      }
    }
    pending = []

    if !scan.phantoms.isEmpty {
      try await update { state in
        state.populated.subtract(scan.phantoms)
      }
    }
    return (scan.out, scan.ignored)
  }

  /// Materialize the directory structure — never file contents — of unfilled
  /// folders whose markers the scan found. A moved or copied marker still
  /// names its immutable tree, but the backing shadow is physically empty;
  /// writing that structure before the added-tree scan is what keeps the
  /// move from looking like a delete-only edit. Tree listings themselves are
  /// immutable and shared by id, so repeated copies cost one decode per tree.
  /// A foreign or stale marker this repository cannot list is not a scan
  /// failure: the physical entries are scanned as they are, and the id is not
  /// retried for the life of this workspace object.
  private func isUnresolvableUnfilledTree(_ treeId: String) -> Bool {
    unresolvableUnfilledTrees.contains(treeId)
  }

  private func noteUnresolvableUnfilledTree(_ treeId: String) {
    unresolvableUnfilledTrees.insert(treeId)
  }

  private func fillUnfilledTrees(
    _ roots: [(path: String, treeId: String)], filesRoot: URL
  ) async throws -> [CachedFileHash] {
    var pending: [(path: String, treeId: String)] = []
    var queued = Set<String>()
    for root in roots where queued.insert(root.path).inserted {
      pending.append(root)
    }
    var writtenRows: [CachedFileHash] = []
    while !pending.isEmpty {
      let batch = Array(pending.prefix(4))
      pending.removeFirst(min(4, pending.count))
      let children = try await withThrowingTaskGroup(
        of: (children: [(path: String, treeId: String)], rows: [CachedFileHash]).self
      ) { group in
        for item in batch {
          group.addTask {
            if await self.isUnresolvableUnfilledTree(item.treeId) {
              return (children: [], rows: [])
            }
            guard let entries = try await self.listing(treeId: item.treeId) else {
              await self.noteUnresolvableUnfilledTree(item.treeId)
              return (children: [], rows: [])
            }
            try await self.platform.fillDirectory(diskPath(filesRoot, item.path), entries: entries)
            let rows = try await WorkspaceScanBudget.shared.withBlockingPermit {
              var rows: [CachedFileHash] = []
              var entriesSinceCancellationCheck = 0
              for entry in entries where !entry.isDirectory && !entry.isLink {
                entriesSinceCancellationCheck += 1
                if entriesSinceCancellationCheck >= 128 {
                  entriesSinceCancellationCheck = 0
                  try checkWorkspaceCancellation()
                }
                let path = join(item.path, entry.name)
                let full = diskPath(filesRoot, path)
                if let meta = try FileStat.lookup(path: full.path(percentEncoded: false)),
                  isPlaceholder(full, meta),
                  getXattr(full, BackingAttributes.blob).flatMap({ String(data: $0, encoding: .utf8) }) == entry.id
                {
                  rows.append(Self.placeholderHashRow(path: path, meta: meta, blob: entry.id))
                }
              }
              return rows
            }
            return (
              entries.compactMap { entry in
                entry.isDirectory ? (path: join(item.path, entry.name), treeId: entry.id) : nil
              }, rows)
          }
        }
        var found: [(path: String, treeId: String)] = []
        var rows: [CachedFileHash] = []
        for try await child in group {
          found.append(contentsOf: child.children)
          rows.append(contentsOf: child.rows)
        }
        return (children: found, rows: rows)
      }
      writtenRows.append(contentsOf: children.rows)
      for child in children.children where !child.treeId.isEmpty && queued.insert(child.path).inserted {
        pending.append(child)
      }
    }
    return writtenRows
  }

  /// The narrowest pathspecs needed to scan `path` without widening the
  /// caller's original coverage. When the original scan already narrowed to
  /// a file beneath a replaced directory, the rescan keeps that file's scope.
  private nonisolated static func rescanSpecs(for path: String, within only: Pathspecs) -> [String] {
    if only.specs.isEmpty { return [path] }
    var specs: [String] = []
    for spec in only.specs {
      let narrowed: String?
      if spec == path || spec.hasPrefix(path + "/") {
        narrowed = spec
      } else if path.hasPrefix(spec + "/") {
        narrowed = path
      } else {
        narrowed = nil
      }
      if let narrowed, !specs.contains(narrowed) { specs.append(narrowed) }
    }
    return specs
  }

  /// The metadata half of a scan. Everything mutable the walk builds lives
  /// inside the task-group body and returns as one value, which keeps Swift's
  /// isolation exact while directory inspection overlaps off the actor.
  private func scanMetadata(
    _ st: WorkspaceState, only: [String], expandingUnfilled: Bool = true
  ) async throws -> (
    out: [String: Change], ignored: [String], pending: [PendingFileHash], found: [String],
    phantoms: [String], placeholderRows: [CachedFileHash], outputs: OutputsFound
  ) {
    let skip = try await ignores(st)
    let filesRoot = st.filesRootURL
    let view = self.view
    let api = self.api
    let baseSequence = st.base
    let platform = self.platform
    // The cache is not mutated while metadata is gathered (hashes merge only
    // after the walk), so this value copy is a consistent read-only snapshot
    // for the workers.
    var hashCache = fileHashes
    let pathspecs = Pathspecs(only)
    // Every scan reads its base as immutable snapshot rows limited to the
    // scan's own roots. Folder-by-folder listings cost a round-trip (or a disk
    // decode) for every directory in every fleet workspace; the compact file
    // list is one paged response for the same coverage, is shared across
    // workspaces and is cached immutably on disk. A file pathspec falls back
    // to its parent's rows inside `snapshot`, so narrow scans still read only
    // the folder that can answer them.
    let snapshot = try await view.snapshot(api: api, at: baseSequence, only: pathspecs.specs)
    let populated = st.populated
    let full = st.full
    let deletable = DeletionScope(st)
    let workerCount = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
    let chunkSize = 4
    let scanHashCache = hashCache
    let scan = try await withThrowingTaskGroup(of: [ScannedDirectory].self) { group in
      var out: [String: Change] = [:]
      var ignored: [String] = []
      var pending: [PendingFileHash] = []
      var placeholderRows: [CachedFileHash] = []
      var addedRoots: [AddedDirectory] = []
      var unfilledDirectories: [(path: String, treeId: String, atBase: Bool)] = []
      var phantoms: [String] = []
      var outputs = OutputsFound()
      // The folders to scan: the ones filled so far, and any real folder
      // found under them that main has but that was never filled, such as
      // one exact materialization made. Real folders are discovered again
      // from their parents on every scan; finding one does not make it a
      // projection-filled folder for deletion bookkeeping.
      // With pathspecs, only a folder that is inside one or on the way to one
      // is opened; the answer is the same as scanning everything and filtering.
      var dirs = Array(st.populated.union([""]).filter { pathspecs.intersects($0) })
      var queued = Set(dirs)
      var found: [String] = []
      var next = 0
      var running = 0

      while next < dirs.count || running > 0 {
        try Task.checkCancellation()
        while running < workerCount && next < dirs.count {
          let end = min(next + chunkSize, dirs.count)
          let inputs = dirs[next..<end].map { dir in
            DirectoryScanInput(directory: dir)
          }
          next = end
          running += 1
          group.addTask {
            try await WorkspaceScanBudget.shared.withBlockingPermit {
              try Self.scanDirectories(
                filesRoot: filesRoot, inputs: inputs, view: view,
                snapshot: snapshot, platform: platform, only: pathspecs,
                hashCache: scanHashCache, skip: skip, populated: populated, full: full,
                deletable: deletable, unfilledAsReal: !expandingUnfilled)
            }
          }
        }
        guard running > 0, let scans = try await group.next() else { break }
        running -= 1

        for scanned in scans {
          if scanned.notDirectory { phantoms.append(scanned.directory) }
          out.merge(scanned.changes) { _, new in new }
          ignored.append(contentsOf: scanned.ignored)
          pending.append(contentsOf: scanned.pending)
          placeholderRows.append(contentsOf: scanned.placeholderRows)
          outputs.merge(scanned.outputs)
          addedRoots.append(contentsOf: scanned.addedRoots)
          unfilledDirectories.append(contentsOf: scanned.unfilledDirectories)
          for path in scanned.realDirectories where !queued.contains(path) {
            dirs.append(path)
            queued.insert(path)
            found.append(path)
          }
        }
      }
      return (
        out: out, ignored: ignored, pending: pending, found: found,
        placeholderRows: placeholderRows, addedRoots: addedRoots,
        unfilledDirectories: unfilledDirectories, phantoms: phantoms,
        outputs: outputs)
    }

    var out = scan.out
    var ignored = scan.ignored
    var pending = scan.pending
    var found = scan.found
    var phantoms = scan.phantoms
    var placeholderRows = scan.placeholderRows
    var outputs = scan.outputs
    if expandingUnfilled, !scan.unfilledDirectories.isEmpty {
      var fill: [(path: String, treeId: String)] = []
      var rescanSpecs: [String] = []
      for candidate in scan.unfilledDirectories {
        guard candidate.atBase else {
          fill.append((path: candidate.path, treeId: candidate.treeId))
          continue
        }
        // A compact `/files` snapshot has file rows only, so it cannot say
        // whether this unchanged-looking unfilled directory is the base's
        // original tree or another unfilled tree copied over it. One parent
        // listing can: tree ids are immutable. Equal ids cost no structure
        // write and no rescan; different or unavailable ids take the honest
        // path through a materialized skeleton and the ordinary comparator.
        let base = try await view.entry(api: api, at: baseSequence, path: candidate.path)
        if base?.isDirectory == true, let id = base?.id, !id.isEmpty, id == candidate.treeId {
          continue
        }
        fill.append((path: candidate.path, treeId: candidate.treeId))
        for spec in Self.rescanSpecs(for: candidate.path, within: pathspecs)
        where !rescanSpecs.contains(spec) {
          rescanSpecs.append(spec)
        }
      }
      let trustedRows = try await fillUnfilledTrees(fill, filesRoot: filesRoot)
      for row in trustedRows {
        var cached = row
        let key = StringInterner.intern(row.path)
        cached.path = ""
        hashCache[key] = cached
        fileHashes[key] = cached
        fileHashesChanged = true
      }
      if !rescanSpecs.isEmpty {
        // The second pass is not recursive expansion: roots that could be
        // listed have just been materialized, while unresolvable or newly
        // appearing markers are scanned as the physical entries they hold.
        // Their immutable expansion, if any, belongs to the next scan rather
        // than nesting unbounded work inside this one.
        let rescanned = try await scanMetadata(st, only: rescanSpecs, expandingUnfilled: false)
        out.merge(rescanned.out) { _, new in new }
        ignored.append(contentsOf: rescanned.ignored)
        pending.append(contentsOf: rescanned.pending)
        found.append(contentsOf: rescanned.found)
        phantoms.append(contentsOf: rescanned.phantoms)
        placeholderRows.append(contentsOf: rescanned.placeholderRows)
        outputs.merge(rescanned.outputs)
      }
    }
    if !scan.addedRoots.isEmpty {
      let added = try await Self.scanAddedRoots(
        scan.addedRoots, skip: skip, only: pathspecs, hashCache: hashCache,
        filesRootPath: filesRoot.path(percentEncoded: false))
      out.merge(added.changes) { _, new in new }
      pending.append(contentsOf: added.pending)
      placeholderRows.append(contentsOf: added.placeholderRows)
      outputs.merge(added.outputs)
    }
    // A whole-workspace scan saw every output folder: it is the record the
    // daemon frees space from without walking the tree.
    if only.isEmpty {
      WorkspaceActivity(store: store).record(outputs.recorded, id: workspaceId)
    }

    for row in placeholderRows {
      var row = row
      let key = row.path
      row.path = ""
      fileHashes[StringInterner.intern(key)] = row
      fileHashesChanged = true
    }
    return (out, ignored, pending, found, phantoms, placeholderRows, outputs)
  }

  /// The cached blob id when every metadata field that can observe a
  /// replacement still matches. Mode is part of the stamp even though the
  /// change record itself carries only content: a mode-only edit must never
  /// be hidden by a stale content hash.
  func cachedFileHash(_ full: URL, _ meta: FileStat) -> String? {
    let absolute = full.path(percentEncoded: false)
    let root = workspaceState.filesRootURL.path(percentEncoded: false)
    guard let relative = relativeWorkspacePath(absolute, root: root) else { return nil }
    defer { parkHashesIfIdle() }
    return Self.cachedBlob(in: fileHashes, key: relative, meta: meta)
  }

  /// The cache comparison, pure so directory workers can use a read-only
  /// snapshot of it to decide whether a dehydration probe is needed at all.
  private nonisolated static func cachedBlob(
    in hashes: [String: CachedFileHash], key: String, meta: FileStat
  ) -> String? {
    guard let cached = hashes[key],
      cached.length == meta.size,
      cached.seconds == meta.modifiedSeconds,
      cached.nanoseconds == UInt32(meta.modifiedNanoseconds),
      cached.inode == meta.inode,
      cached.changedSeconds == meta.changedSeconds,
      cached.changedNanoseconds == UInt32(meta.changedNanoseconds),
      cached.mode == meta.mode
    else { return nil }
    return cached.blobId
  }

  /// Hash every uncached file with bounded parallelism. The group is bounded
  /// so a large tree cannot exhaust file descriptors or memory; every worker
  /// streams its file rather than loading it whole.
  private func hashFiles(_ requests: [PendingFileHash]) async throws -> [String: String] {
    if requests.isEmpty { return [:] }
    let workerCount = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount, requests.count))
    // One task per file costs more than hashing a small file. Batches keep
    // scheduling constant while preserving bounded parallel reads for large
    // files: a batch is small enough that no worker monopolizes the pool.
    let batchSize = max(1, min(100, (requests.count + workerCount * 8 - 1) / (workerCount * 8)))
    let batchCount = (requests.count + batchSize - 1) / batchSize
    return try await withThrowingTaskGroup(of: [ComputedFileHash].self) { group in
      var results: [String: String] = [:]
      results.reserveCapacity(requests.count)
      var nextBatch = 0
      var running = 0
      while true {
        while running < workerCount && nextBatch < batchCount {
          let start = nextBatch * batchSize
          let end = min(start + batchSize, requests.count)
          let batch = Array(requests[start..<end])
          nextBatch += 1
          running += 1
          group.addTask {
            try await WorkspaceScanBudget.shared.withBlockingPermit {
              var computedBatch: [ComputedFileHash] = []
              computedBatch.reserveCapacity(batch.count)
              // One reusable read buffer per worker batch; allocating it per
              // file made tiny-file trees allocate megabytes they never used.
              var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
              for request in batch {
                try checkWorkspaceCancellation()
                var blob: String? = nil
                if let read = try Self.streamedFile(of: request.readPath, buffer: &buffer) {
                  blob = read.blob
                  if read.allZero, let placeholder = Self.neverFilledPlaceholderBlob(request, read) {
                    blob = placeholder
                  }
                }
                computedBatch.append(ComputedFileHash(key: request.key, blob: blob))
              }
              return computedBatch
            }
          }
        }
        guard running > 0, let computedBatch = try await group.next() else { break }
        running -= 1
        for computed in computedBatch {
          if let blob = computed.blob {
            results[computed.key] = blob
          }
        }
      }
      return results
    }
  }

  /// Stream one file through BLAKE3. `nil` when it vanished meanwhile;
  /// opening or reading it otherwise fails with the same context the scan
  /// produced before. POSIX IO keeps tiny-file hashing metadata-bound:
  /// `FileHandle` performs extra `fstat` calls and object allocations for
  /// every file even when the whole contents fit in one read.
  /// A file as one scan read found it: its blob, whether every byte was
  /// NUL, and the inode that was read.
  private struct StreamedFile: Sendable {
    var blob: String
    var allZero: Bool
    var inode: UInt64
    var size: UInt64
  }

  /// The blob a file stands for when it is a placeholder that was never
  /// filled: NUL bytes only, carrying a marker that names another blob.
  /// Such a file holds nothing of anyone's: placeholders lost their
  /// sparseness when a copy across file systems wrote them out as zeros and
  /// carried the marker along (2026-12-14), and every scan then reported
  /// them as edits with a blob that was not the bytes' (thousands of them in
  /// one workspace). It is unchanged, standing for the base entry (or, for
  /// a path the base lacks, the marker's blob), and it is turned back into
  /// a sparse placeholder so it downloads when opened and the next scan
  /// needs no read.
  private nonisolated static func neverFilledPlaceholderBlob(
    _ request: PendingFileHash, _ read: StreamedFile
  ) -> String? {
    guard read.size > 0, !request.baseIsLink,
      let marker = getXattr(request.full, BackingAttributes.blob)
        .flatMap({ String(data: $0, encoding: .utf8) }),
      isBlobId(marker), marker != read.blob
    else { return nil }
    restoreSparsePlaceholder(request.readPath, inode: read.inode, size: read.size)
    return request.baseBlob ?? marker
  }

  /// Gives back a zero-filled placeholder's blocks: truncated to nothing and
  /// sized again, its marker and mode kept. Only the inode that was read is
  /// touched, so a download renamed over it meanwhile is never emptied.
  nonisolated static func restoreSparsePlaceholder(_ path: String, inode: UInt64, size: UInt64) {
    let descriptor = path.withCString { open($0, O_WRONLY | O_CLOEXEC | O_NOFOLLOW) }
    guard descriptor >= 0 else { return }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, UInt64(info.st_ino) == inode,
      UInt64(info.st_size) == size
    else { return }
    if ftruncate(descriptor, 0) != 0 || ftruncate(descriptor, off_t(size)) != 0 {
      noteFailure("restore the placeholder \(path)", ClientError(String(cString: strerror(errno))))
    }
  }

  private nonisolated static func streamedFile(
    of path: String, buffer: inout [UInt8]
  ) throws -> StreamedFile? {
    let descriptor = path.withCString { open($0, O_RDONLY | O_CLOEXEC) }
    guard descriptor >= 0 else {
      let failure = errno
      if failure == ENOENT || failure == ENOTDIR || failure == ESTALE { return nil }
      throw posixFailure("open", path: path)
    }
    defer {
      if close(descriptor) != 0 {
        noteFailure("close \(path)", ClientError(String(cString: strerror(errno))))
      }
    }
    let hasher = BLAKE3()
    var allZero = true
    var size: UInt64 = 0
    while true {
      // A multi-gigabyte edit is one file of the scan, so the per-file check
      // outside this loop is not enough: cancellation has to arrive inside
      // the stream as well.
      try checkWorkspaceCancellation()
      let count = buffer.withUnsafeMutableBytes { bytes -> Int in
        guard let base = bytes.baseAddress else { return 0 }
        return read(descriptor, base, bytes.count)
      }
      if count == 0 { break }
      if count < 0 {
        let failure = errno
        if failure == EINTR { continue }
        if failure == ENOENT || failure == ESTALE { return nil }
        throw posixFailure("read", path: path)
      }
      buffer.withUnsafeBytes { bytes in
        let chunk = UnsafeRawBufferPointer(rebasing: bytes[..<count])
        hasher.update(bytes: chunk)
        if allZero { allZero = !chunk.contains(where: { $0 != 0 }) }
      }
      size += UInt64(count)
    }
    var info = stat()
    let inode = fstat(descriptor, &info) == 0 ? UInt64(info.st_ino) : 0
    return StreamedFile(
      blob: hexString(hasher.finalizeData()), allZero: allZero, inode: inode, size: size)
  }

  /// One ignore file as the blocking filesystem half of the scan found it.
  /// Dehydrated files are deliberately not opened there: their bytes come
  /// from the blob service, while a hydrated file's bytes are local disk IO.
  private struct IgnoreFileOnDisk: Sendable {
    var name: String
    var text: Data
    var dehydrated: Bool
  }

  /// What new files leave out: the root `.gitignore` and `.cairnignore`,
  /// in git's syntax. A file the repository already has is never ignored.
  /// (Read from the base when not downloaded: the daemon cannot open its
  /// own placeholders on Windows.) Local filesystem inspection runs on a
  /// scan lane; an unresponsive workspace filesystem must not wedge the
  /// workspace actor before the scan even starts.
  private func ignores(_ st: WorkspaceState) async throws -> Gitignore {
    let files = st.filesRootURL
    let platform = self.platform
    let onDisk = try await WorkspaceScanBudget.shared.withBlockingPermit {
      var found: [IgnoreFileOnDisk] = []
      for name in [".gitignore", ".cairnignore"] {
        let full = files.appendingPathComponent(name)
        guard let meta = try FileStat.lookupFollowing(full) else { continue }
        if platform.isDehydrated(file: full, metadata: meta) {
          found.append(IgnoreFileOnDisk(name: name, text: Data(), dehydrated: true))
        } else {
          found.append(
            IgnoreFileOnDisk(
              name: name, text: (try? Data(contentsOf: full)) ?? Data(), dehydrated: false))
        }
      }
      return found
    }
    var builder = Gitignore()
    for file in onDisk {
      var text = file.text
      if file.dehydrated {
        let entry: ViewEntry?
        do {
          entry = try await view.entry(api: api, at: st.base, path: file.name)
        } catch {
          entry = nil
        }
        guard let id = entry?.id, !id.isEmpty
        else { continue }
        do {
          text = try await blob(id)
        } catch {
          text = Data()
        }
      }
      for line in String(decoding: text, as: UTF8.self).components(separatedBy: .newlines) {
        builder.addLine(line)
      }
    }
    return builder
  }

  /// File Provider needs to acknowledge ignored local files even though
  /// status/push must never include them. Otherwise createItem writes to the
  /// backing tree but reports NoSuchItem, leaving orphaned build artifacts
  /// that Finder cannot delete through the provider.
  public func ignoredLocalEntry(_ path: String) async throws -> ViewEntry? {
    let st = state()
    let rules = try await ignores(st)
    return ignoredEntry(root: st.filesRootURL, path: path, rules: rules)
  }

  /// The ignored children of a folder, for the same File Provider need.
  public func ignoredLocalChildren(_ dir: String) async throws -> [(String, ViewEntry)] {
    let st = state()
    let rules = try await ignores(st)
    let directory = diskPath(st.filesRootURL, dir)
    let names = try await WorkspaceScanBudget.shared.withBlockingPermit {
      listDirectory(directory) ?? []
    }
    return names.compactMap { name in
      let path = join(dir, name)
      return ignoredEntry(root: st.filesRootURL, path: path, rules: rules).map { (path, $0) }
    }
  }

  /// `save_hashes`: persists the cache beside the workspace state. The first
  /// populated scan is written immediately so restarts normally avoid a full
  /// rehash; later dirty scans are coalesced because the disk representation
  /// is only a restart accelerator, never the scanner's source of truth.
  private func saveHashes() {
    guard activeHashes != nil, fileHashesChanged else { return }
    let now = Date()
    if let lastAttempt = fileHashesLastSaveAttempt,
      now.timeIntervalSince(lastAttempt) < Self.fileHashSaveIntervalSeconds
    {
      return
    }
    fileHashesChanged = false
    fileHashesLastSaveAttempt = now
    do {
      try store.saveFileHashes(
        id: workspaceState.id, root: workspaceState.filesRootURL.path(percentEncoded: false),
        relative: fileHashes)
    } catch {
      noteFailure("save file hashes of \(workspaceState.id)", error)
    }
  }

  /// Pathspecs as typed in a shell at `cwd` (relative to it, or absolute),
  /// as repository paths. A pathspec naming the workspace root means every
  /// file, which is the empty list. One outside the workspace is an error.
  public func pathspecs(cwd: String, _ raw: [String]) async throws -> [String] {
    let stateRoot = workspaceState.root
    return try await WorkspaceScanBudget.shared.withBlockingPermit {
      let root = lenientCanonical(URL(fileURLWithPath: stateRoot, isDirectory: true))
      var rootPath = root.path(percentEncoded: false)
      while rootPath.count > 1 && rootPath.hasSuffix("/") {
        rootPath.removeLast()
      }
      var out: [String] = []
      for spec in raw {
        // Decide on the spec as typed: `URL(fileURLWithPath:)` resolves a
        // relative path against this process's working directory, which in
        // the daemon is `/`, never the caller's shell folder.
        let absolute =
          spec.hasPrefix("/")
          ? URL(fileURLWithPath: spec)
          : URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent(spec)
        // Links resolve on the way, never at the end: a pathspec naming a
        // link means the link, as in git, not the folder it points at.
        let standardized = absolute.standardizedFileURL
        let whole = lenientCanonical(standardized)
        let canonical =
          whole.path(percentEncoded: false) == rootPath
          ? whole
          : lenientCanonical(standardized.deletingLastPathComponent())
            .appendingPathComponent(standardized.lastPathComponent)
        guard canonical.path(percentEncoded: false) == rootPath
          || canonical.path(percentEncoded: false).hasPrefix(rootPath + "/")
        else {
          throw ClientError(
            "`\(spec)` is outside the workspace \(rootPath)")
        }
        let path = String(
          canonical.path(percentEncoded: false).dropFirst(rootPath.count))
          .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty {
          return []
        }
        out.append(path)
      }
      return out
    }
  }

  /// A unified diff (git's format, so `git apply` and `patch -p1` read it)
  /// of local changes against the base, limited to `only` and what is under it.
  public func diff(only: [String]) async throws -> String {
    let st = state()
    let (changes, _) = try await self.changes(st, only: only)
    var out = ""
    let unmerged = st.merge?.conflicts ?? [:]
    for (path, conflict) in unmerged.sorted(by: { $0.key < $1.key })
    where within(path, only: only) {
      try Task.checkCancellation()
      func side(_ blobId: String?) async throws -> String? {
        guard let blobId else { return "" }
        return String(data: try await self.blob(blobId), encoding: .utf8)
      }
      // A side that is not UTF-8 makes the whole diff binary.
      let ours = try await side(conflict.ours)
      let theirs = try await side(conflict.theirs)
      let full = diskPath(st.filesRootURL, path)
      let resultBytes: Data
      do {
        resultBytes = try Data(contentsOf: full)
      } catch let error as NSError where
        (error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError)
          || (error.domain == NSPOSIXErrorDomain
            && (error.code == ENOENT || error.code == ESTALE))
      {
        resultBytes = Data()
      } catch {
        throw ClientError("read \(full.path(percentEncoded: false))", underlying: error)
      }
      let result = String(data: resultBytes, encoding: .utf8)
      if let ours, let theirs, let result {
        out += try combinedDiff(path: path, ours: ours, theirs: theirs, result: result)
      } else {
        out += "diff --cc \(path)\nBinary files differ\n"
      }
    }
    for change in changes.sorted(by: { $0.key < $1.key }).map(\.value)
    where within(change.path, only: only) && unmerged[change.path] == nil {
      try Task.checkCancellation()
      let path = change.path
      let baseEntry = try await view.entry(api: api, at: st.base, path: path)
      let sameBlobModified: Bool
      if case .modified(_, let blob) = change, let baseEntry, !baseEntry.isDirectory {
        sameBlobModified = blob == baseEntry.id
      } else {
        sameBlobModified = false
      }
      let before: Data
      let beforeExecutable: Bool
      if let baseEntry, !baseEntry.isDirectory {
        // When only the mode changed the identical bytes are never needed,
        // so even the base blob stays unfetched.
        before = sameBlobModified ? Data() : try await self.blob(baseEntry.id)
        beforeExecutable = baseEntry.executable
      } else {
        before = Data()
        beforeExecutable = false
      }
      let after: Data
      var afterExecutable = beforeExecutable
      if case .deleted = change {
        after = Data()
      } else {
        let full = diskPath(st.filesRootURL, path)
        if let meta = try FileStat.lookup(full) {
          afterExecutable = meta.isExecutable
        }
        // A mode-only modified change carries the base blob. Do not open the
        // file just to diff bytes already known to be identical; on a
        // dataless placeholder that read would hydrate it (or read zero fill).
        if sameBlobModified {
          after = before
        } else {
          do {
            after = try Data(contentsOf: full)
          } catch {
            throw ClientError("read \(full.path(percentEncoded: false))", underlying: error)
          }
        }
      }
      out += "diff --git a/\(path) b/\(path)\n"
      let (from, to): (String, String)
      switch change {
      case .added:
        out += "new file mode 100644\n"
        (from, to) = ("/dev/null", "b/\(path)")
      case .deleted:
        out += "deleted file mode 100644\n"
        (from, to) = ("a/\(path)", "/dev/null")
      case .modified:
        if beforeExecutable != afterExecutable {
          out += "old mode \(beforeExecutable ? "100755" : "100644")\n"
          out += "new mode \(afterExecutable ? "100755" : "100644")\n"
        }
        (from, to) = ("a/\(path)", "b/\(path)")
      }
      if let oldText = String(data: before, encoding: .utf8),
        let newText = String(data: after, encoding: .utf8)
      {
        let hunks = try unifiedHunks(linesKeepingEnd(oldText), linesKeepingEnd(newText))
        if !hunks.isEmpty {
          out += "--- \(from)\n+++ \(to)\n\(hunks)"
          if !out.hasSuffix("\n") { out += "\n" }
        }
      } else {
        out += "Binary files \(from) and \(to) differ\n"
      }
    }
    return out
  }

  // -- push ------------------------------------------------------------------------

  /// Sends local changes to a changeset request, chosen by `target`:
  ///
  /// - `bound`: the request this workspace pushes to, opening one when there
  ///   is none (or it already landed or was abandoned);
  /// - `new`: a new request on main, beside any already open;
  /// - `to(id)`: another revision of request `id`;
  /// - `on(id)`: a new request stacked on request `id`.
  ///
  /// A push to a request stacked on an open one sends only what differs
  /// from that parent's latest tip, so it carries its own changes and not
  /// its parent's. The workspace then pushes to the request it pushed.
  ///
  /// `only`, when not empty, limits the push to those paths and the files
  /// under them, so one workspace's work can go out as several requests.
  public func push(
    title: String? = nil, description: String? = nil,
    target: PushTarget = .bound, only: [String] = []
  ) async throws -> JSONValue {
    try await acquireOperation()
    defer { releaseOperation() }
    try SyncJournal.recover(state: state(), store: store)
    try await recoverInterruptedPush()
    try await refuseUnresolved("push")
    let st = state()
    var (changes, _) = try await self.changes(st, only: only)
    changes = changes.filter { within($0.key, only: only) }
    if changes.isEmpty {
      if only.isEmpty {
        throw NothingToPush(base: st.base)
      }
      throw ClientError(
        "nothing to push: no file under \(only.joined(separator: ", ")) differs from sequence \(st.base)")
    }
    let repo = percentEncode(st.repo)
    /// The changeset request `id` as the server has it, or `nil` when it is
    /// closed (landed or abandoned) — `open` in Rust.
    func open(_ id: UInt64) async throws -> JSONValue? {
      let value = try await api.get("/repos/\(repo)/changesets/\(id)")
      let state = value["changeset"]?["state"]?.string
      if state == "landed" || state == "abandoned" { return nil }
      return value
    }
    // Which request this push writes (as the server has it, when it
    // exists), and the open request it stacks on.
    let request: JSONValue?
    var parent: UInt64?
    switch target {
    case .bound:
      if let changesetId = st.changeset {
        request = try await open(changesetId)
        parent = request?["changeset"]?["parent"]?.unsignedInteger
      } else {
        request = nil
      }
    case .new:
      request = nil
    case .to(let id):
      request = try await open(id)
      if request == nil {
        throw ClientError("changeset request #\(id) has landed or been abandoned")
      }
      parent = request?["changeset"]?["parent"]?.unsignedInteger
    case .on(let id):
      request = nil
      if try await open(id) == nil {
        throw ClientError(
          "changeset request #\(id) has landed or been abandoned: push on main instead")
      }
      parent = id
    }
    let changeset = request?["changeset"]?["id"]?.unsignedInteger
    // A parent that has since landed or been abandoned no longer holds the
    // push up: it goes onto main like any other.
    if let candidate = parent, try await open(candidate) == nil {
      parent = nil
    }

    try Task.checkCancellation()
    // What each changed path should hold after this push: its content
    // (and executable bit) or nothing.
    var wanted: [String: Content] = [:]
    var uploads: [(blobId: String, path: URL)] = []
    var placeholderUploads: [(blobId: String, path: URL)] = []
    for change in changes.values {
      switch change {
      case .modified(let path, let blob), .added(let path, let blob):
        let full = diskPath(st.filesRootURL, path)
        let onDisk = try FileStat.lookup(full)
        if onDisk?.isSymbolicLink == true {
          // The target goes up as the blob, from the cache: reading the
          // path would follow the link.
          let target = try readLinkTarget(full.path(percentEncoded: false))
          wanted[path] = .link(blob: blob)
          uploads.append((blobId: blob, path: try await cache.store(target)))
          continue
        }
        let baseExecutable =
          try await view.entry(api: api, at: st.base, path: path)?.executable ?? false
        let executable = onDisk?.isExecutable ?? baseExecutable
        wanted[path] = .put(blob: blob, executable: executable)
        let dataless = (try? FileStat.lookup(full))
          .flatMap { Self.datalessPlaceholderBlob(full, meta: $0) } == blob
        if dataless {
          placeholderUploads.append((blobId: blob, path: full))
        } else {
          uploads.append((blobId: blob, path: full))
        }
      case .deleted(let path):
        wanted[path] = .delete
      }
    }
    try Task.checkCancellation()
    // A placeholder's zero fill is representation, not content. When the
    // server already has the blob, `uploadMissing` never reads the path; when
    // it does not, the content must come from the content-addressed cache
    // (downloaded if necessary), never from those zero bytes. Ask first so a
    // move inside one repository costs no download at all.
    var heldPlaceholderBlobs: [OpenBlob] = []
    defer { for blob in heldPlaceholderBlobs { blob.close() } }
    if !placeholderUploads.isEmpty {
      let ids = Array(Set(placeholderUploads.map(\.blobId))).sorted()
      var missing = Set<String>()
      var offset = 0
      while offset < ids.count {
        let slice = ids[offset..<min(offset + 2_000, ids.count)]
        let answer = try await api.postIdempotent(
          "/blobs/missing",
          body: .object(["ids": .array(slice.map { .string($0) })]))
        missing.formUnion(answer["missing"]?.array?.compactMap(\.string) ?? [])
        offset += slice.count
      }
      if !missing.isEmpty {
        _ = try await cache.prefetch(api: api, ids: Array(missing))
        // A cache trim must not win the narrow race between prefetch and the
        // upload reading these files. Hold each immutable blob's shared lock
        // until `uploadMissing` has finished below.
        for id in missing.sorted() {
          heldPlaceholderBlobs.append(try await cache.openForReading(api: api, id: id))
        }
        placeholderUploads = placeholderUploads.map { upload in
          missing.contains(upload.blobId)
            ? (blobId: upload.blobId, path: cache.path(of: upload.blobId))
            : upload
        }
      }
      uploads.append(contentsOf: placeholderUploads)
    }
    _ = try await api.uploadMissing(uploads)
    try Task.checkCancellation()

    var ops: [JSONValue] = []
    var parentRevision: UInt64? = nil
    if let parent {
      // Against the parent's tip: a path the parent changed that this
      // workspace has back as it was at the base is set back; one the
      // workspace holds just as the parent left it is no change.
      let tip = try await api.get("/repos/\(repo)/changesets/\(parent)/tip")
      let tipBase = tip["base"]?.unsignedInteger ?? 0
      if tipBase != st.base {
        throw ClientError(
          "#\(parent) is built on sequence \(tipBase) and this workspace is at \(st.base): push to #\(parent) from main \(st.base) first, or sync to \(tipBase)")
      }
      parentRevision = tip["revision"]?.unsignedInteger
      var have: [String: (before: (blob: String, executable: Bool)?, after: (blob: String, executable: Bool)?)] =
        [:]
      var linkedInTip = Set<String>()
      for file in tip["files"]?.array ?? [] {
        let path = file["path"]?.string ?? ""
        if !within(path, only: only) { continue }
        let executable = file["executable"]?.boolean ?? false
        let before = file["before"]?.string.map { (blob: $0, executable: false) }
        let after = file["after"]?.string.map { (blob: $0, executable: executable) }
        have[path] = (before, after)
        if file["link"]?.boolean == true {
          linkedInTip.insert(path)
        }
      }
      for path in (Set(wanted.keys).union(have.keys)).sorted() {
        let (before, after) = have[path] ?? (nil, nil)
        let want: Content
        if let wanted = wanted[path] {
          want = wanted
        } else if let before {
          // Untouched here: the path is as it was at the base.
          want =
            try await view.entry(api: api, at: st.base, path: path).flatMap(Content.init)
            ?? .put(blob: before.blob, executable: false)
        } else {
          want = .delete
        }
        let current: Content
        if have[path] != nil {
          current =
            after.map {
              linkedInTip.contains(path)
                ? .link(blob: $0.blob) : .put(blob: $0.blob, executable: $0.executable)
            } ?? .delete
        } else {
          // The parent left it alone: it holds what the base holds.
          current = try await view.entry(api: api, at: st.base, path: path)
            .flatMap(Content.init) ?? .delete
        }
        if want != current {
          ops.append(opValue(path: path, want: want))
        }
      }
      if ops.isEmpty {
        throw ClientError("nothing to push: every change here is already in #\(parent)")
      }
    } else {
      for (path, want) in wanted.sorted(by: { $0.key < $1.key }) {
        ops.append(opValue(path: path, want: want))
      }
    }

    // A push limited to some paths revises only those: the request's
    // other files stay as its latest revision has them.
    let kept: [JSONValue]
    if let request, !only.isEmpty {
      kept = try await keptOps(st: st, request: request, only: only)
    } else {
      kept = []
    }
    let keptCount = kept.count
    ops.append(contentsOf: kept)

    let value: JSONValue
    if let changesetId = changeset {
      // Repeating a push whose first answer never arrived is the normal case
      // after a client or daemon restart. The request was already read above;
      // exactly this revision in its history is the push's result, so no new
      // revision is written at all.
      if let already = request?["revisions"]?.array?
        .filter({
          revisionMatches(
            $0, base: st.base, ops: ops, resolution: st.task != nil,
            parentRevision: parentRevision)
            // Once the workspace no longer carries the conflict task, an
            // identical resolution already satisfies the content this push
            // would write; repeating it as an ordinary revision is still a
            // duplicate. While the task is active the kind stays strict,
            // because only a resolution can close it.
            || (st.task == nil
              && revisionMatches(
                $0, base: st.base, ops: ops, resolution: true,
                parentRevision: parentRevision))
        })
        .max(by: {
          ($0["number"]?.unsignedInteger ?? 0) < ($1["number"]?.unsignedInteger ?? 0)
        }),
        let number = already["number"]?.unsignedInteger
      {
        value = .object([
          "changeset": .object(["id": .number(Double(changesetId))]),
          "revision": .object(["number": .number(Double(number))]),
        ])
      } else {
        try noteInterruptedPush(InterruptedPush(
          changeset: changesetId, title: nil, description: nil, base: st.base, ops: ops,
          resolution: st.task != nil, parent: parent, parentRevision: parentRevision,
          origin: nil, attemptedAt: Date(), creationScanFloor: 0))
        do {
          value = try await api.post(
            "/repos/\(repo)/changesets/\(changesetId)/revisions",
            body: .object([
              "base": .number(Double(st.base)),
              "ops": .array(ops),
              "resolution": .bool(st.task != nil),
              "parentRevision": parentRevision.map { .number(Double($0)) } ?? .null,
            ]))
        } catch {
          // A connection that never opened cannot have carried the write;
          // reconciling then would risk adopting somebody else's identical
          // revision. Every other failure is uncertain enough to read back.
          guard !requestProvenNeverSent(error) else {
            try? FileManager.default.removeItem(at: interruptedPushFile)
            throw error
          }
          // A lost answer is not a lost revision: the server may have applied
          // the POST and dropped the connection afterwards. Repeating that push
          // blindly would add a duplicate revision, so first read the request
          // back; exactly this revision in its history is the answer the POST
          // meant to return. Any other failure surface is rethrown unchanged.
          guard let recovered = try? await recoveredRevision(
            escapedRepo: repo, changeset: changesetId, base: st.base, ops: ops,
            resolution: st.task != nil, parentRevision: parentRevision)
          else { throw error }
          value = recovered
        }
      }
    } else {
      // A revert or reapply made here (`cairn revert --no-push`) names its
      // request, and links it to what it reverts.
      let origin = st.origin
      guard
        let title = title.flatMap({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 })
          ?? origin?.title
      else {
        throw ClientError("a new changeset request needs a title (-m)")
      }
      let createBody: JSONValue = .object([
        "title": .string(title),
        "description": .string(description ?? ""),
        "base": .number(Double(st.base)),
        "ops": .array(ops),
        "parent": parent.map { .number(Double($0)) } ?? .null,
        "parentRevision": parentRevision.map { .number(Double($0)) } ?? .null,
        "origin": origin.map(\.value) ?? .null,
      ])
      // The newest id before the POST is the lower bound of a later crash
      // recovery scan. Without it a daemon restarted days later would read
      // every request created in the meantime merely to prove whether this
      // one POST landed. One row now bounds that error path forever.
      let creationScanFloor = try await api.get(
        "/repos/\(repo)/changesets?state=all&limit=1"
      )["items"]?.array?.first?["id"]?.unsignedInteger ?? 0
      let attemptedAt = Date()
      try noteInterruptedPush(InterruptedPush(
        changeset: nil, title: title, description: description ?? "", base: st.base, ops: ops,
        resolution: st.task != nil, parent: parent, parentRevision: parentRevision,
        origin: origin?.value, attemptedAt: attemptedAt, creationScanFloor: creationScanFloor))
      do {
        value = try await api.post("/repos/\(repo)/changesets", body: createBody)
      } catch {
        guard !requestProvenNeverSent(error) else {
          try? FileManager.default.removeItem(at: interruptedPushFile)
          throw error
        }
        // Creating the request has the same lost-answer shape as adding a
        // revision, with a worse cost: a blind retry opens a duplicate
        // request. Reconcile through the newest-first request index instead.
        guard let recovered = try? await recoveredNewChangeset(
          escapedRepo: repo, title: title, description: description ?? "",
          base: st.base, ops: ops, parent: parent, parentRevision: parentRevision,
          origin: origin?.value, attemptedAt: attemptedAt, creationScanFloor: creationScanFloor)
        else { throw error }
        value = recovered
      }
    }
    let id = value["changeset"]?["id"]?.unsignedInteger
    try await update { state in
      state.changeset = id
      state.task = nil
      state.origin = nil
    }
    // Only the durable state update ends the uncertain write. If the daemon
    // dies before this line, the journal still represents the unanswered POST.
    try? FileManager.default.removeItem(at: interruptedPushFile)
    return .object([
      "changeset": id.map { .number(Double($0)) } ?? .null,
      "parent": parent.map { .number(Double($0)) } ?? .null,
      "revision": value["revision"]?["number"] ?? .null,
      "files": .number(Double(ops.count)),
      "kept": .number(Double(keptCount)),
      "base": .number(Double(st.base)),
      "resolution": .bool(st.task != nil),
    ])
  }

  private var interruptedPushFile: URL {
    store.workspacesDirectory.appendingPathComponent("\(workspaceId).push.kten")
  }

  /// Reconcile the write whose answer or state update may have been lost with
  /// the daemon. Until the server proves whether that exact write landed, a
  /// new push is refused: repeating it is the operation that creates duplicate
  /// revisions and duplicate requests.
  private func recoverInterruptedPush() async throws {
    guard FileManager.default.fileExists(atPath: interruptedPushFile.path(percentEncoded: false))
    else { return }
    guard let interrupted: InterruptedPush = store.load(InterruptedPush.self, from: interruptedPushFile)
    else {
      throw ClientError(
        "the previous push's recovery journal is unreadable; not pushing again blindly")
    }
    let st = state()
    let repo = percentEncode(st.repo)
    do {
      let recovered: JSONValue?
      if let changeset = interrupted.changeset {
        recovered = try await recoveredRevision(
          escapedRepo: repo, changeset: changeset, base: interrupted.base, ops: interrupted.ops,
          resolution: interrupted.resolution, parentRevision: interrupted.parentRevision)
      } else {
        guard let title = interrupted.title else {
          try? FileManager.default.removeItem(at: interruptedPushFile)
          return
        }
        recovered = try await recoveredNewChangeset(
          escapedRepo: repo, title: title, description: interrupted.description ?? "",
          base: interrupted.base, ops: interrupted.ops, parent: interrupted.parent,
          parentRevision: interrupted.parentRevision, origin: interrupted.origin,
          attemptedAt: interrupted.attemptedAt, creationScanFloor: interrupted.creationScanFloor)
      }
      if let recovered, let id = recovered["changeset"]?["id"]?.unsignedInteger {
        try await update { state in
          state.changeset = id
          state.task = nil
          state.origin = nil
        }
      }
      // A complete negative answer is proof the POST never committed. Either
      // way the journal has done its job; cleanup failure is retried naturally
      // on the next push and must not fail this one.
      try? FileManager.default.removeItem(at: interruptedPushFile)
    } catch {
      throw ClientError(
        "the previous push may already have reached the server, but recovering it failed; not pushing again blindly",
        underlying: error)
    }
  }

  private func noteInterruptedPush(_ interrupted: InterruptedPush) throws {
    try store.save(interrupted, to: interruptedPushFile)
  }

  /// The response a revision POST would have returned when the request's
  /// history holds exactly the revision just sent, or nil when the failure
  /// was not a lost answer to that POST. A concurrent writer may already
  /// have added a newer revision; the lost write still happened, so the
  /// match is looked up through the whole history rather than only at the
  /// tip. Reconciliation deliberately reads the request rather than
  /// retrying the write: revision application is not idempotent on the
  /// wire, while the revision's content is the identity that matters here.
  private func recoveredRevision(
    escapedRepo: String, changeset: UInt64, base: UInt64, ops: [JSONValue],
    resolution: Bool, parentRevision: UInt64?
  ) async throws -> JSONValue? {
    let request = try await api.get("/repos/\(escapedRepo)/changesets/\(changeset)")
    guard let recovered = request["revisions"]?.array?
      .filter({
        revisionMatches(
          $0, base: base, ops: ops, resolution: resolution,
          parentRevision: parentRevision)
      })
      .max(by: {
        ($0["number"]?.unsignedInteger ?? 0) < ($1["number"]?.unsignedInteger ?? 0)
      }),
      let number = recovered["number"]?.unsignedInteger
    else { return nil }
    return .object([
      "changeset": .object(["id": .number(Double(changeset))]),
      "revision": .object(["number": .number(Double(number))]),
    ])
  }

  /// The response a changeset POST would have returned when a request made
  /// since the POST began already holds exactly the revision that POST was
  /// creating, or nil when the failure was not a lost answer. The list is
  /// only read on this error path, newest first and only back to the newest
  /// request known before the POST began; candidates are narrowed by title,
  /// description and parent before any detail is fetched. Recovery therefore
  /// costs concurrent creation activity, never the repository's whole
  /// changeset history.
  private func recoveredNewChangeset(
    escapedRepo: String, title: String, description: String, base: UInt64,
    ops: [JSONValue], parent: UInt64?, parentRevision: UInt64?, origin: JSONValue?,
    attemptedAt: Date, creationScanFloor: UInt64
  ) async throws -> JSONValue? {
    // Server and client clocks can be minutes apart on a fleet machine.
    // The grace only widens the error-path scan; the exact revision match
    // is what decides whether a request in that window is the lost write.
    let cutoff = attemptedAt.timeIntervalSince1970 - 300
    var cursor: UInt64? = nil
    repeat {
      var path = "/repos/\(escapedRepo)/changesets?state=all&limit=500"
      if let cursor {
        path += "&before=\(cursor)"
      }
      let page = try await api.get(path)
      var reachedEarlierCreations = false
      for candidate in page["items"]?.array ?? [] {
        guard let id = candidate["id"]?.unsignedInteger else { continue }
        if id <= creationScanFloor {
          reachedEarlierCreations = true
          break
        }
        if creationScanFloor == 0,
          let createdAt = candidate["createdAt"]?.double, createdAt < cutoff
        {
          reachedEarlierCreations = true
          break
        }
        // The exact immutable revision is proof even when the request has
        // since landed or been abandoned; excluding closed states here would
        // turn a fast landing into the duplicate creation recovery exists to
        // prevent.
        guard
          candidate["title"]?.string == title,
          (candidate["description"]?.string ?? "") == description,
          candidate["parent"]?.unsignedInteger == parent
        else { continue }
        let detail = try await api.get("/repos/\(escapedRepo)/changesets/\(id)")
        // An origin is part of the creation's identity. When the detail does
        // not expose it, there is no proof this is the lost write, so a
        // revert/reapply creation fails rather than adopting a lookalike.
        if let origin {
          guard detail["changeset"]?["origin"] == origin else { continue }
        } else if let wireOrigin = detail["changeset"]?["origin"], !wireOrigin.isNull {
          continue
        }
        guard detail["changeset"]?["title"]?.string == title,
          (detail["changeset"]?["description"]?.string ?? "") == description,
          detail["changeset"]?["parent"]?.unsignedInteger == parent,
          let recovered = detail["revisions"]?.array?
            .filter({
              revisionMatches(
                $0, base: base, ops: ops, resolution: false,
                parentRevision: parentRevision)
            })
            .max(by: {
              ($0["number"]?.unsignedInteger ?? 0) < ($1["number"]?.unsignedInteger ?? 0)
            }),
          let number = recovered["number"]?.unsignedInteger
        else { continue }
        return .object([
          "changeset": .object(["id": .number(Double(id))]),
          "revision": .object(["number": .number(Double(number))]),
        ])
      }
      if reachedEarlierCreations { break }
      cursor = page["next"]?.unsignedInteger
    } while cursor != nil
    return nil
  }

  /// The operations of `request`'s latest revision on paths outside
  /// `only`, for a push limited to `only` to keep. Each is brought to this
  /// workspace's base: a path main has not changed since that revision's
  /// base is kept as it is; one main changed is merged with main's version
  /// (a deletion main already made is dropped). A path that does not merge
  /// stops the push, since keeping the old version would undo main's change.
  private func keptOps(st: WorkspaceState, request: JSONValue, only: [String]) async throws -> [JSONValue] {
    guard let latest = latestRevision(request) else { return [] }
    let from = latest["base"]?.unsignedInteger ?? st.base
    var kept: [JSONValue] = []
    var clashes: [String] = []
    for op in opsOutside(latest, only: only) {
      let path = op["path"]?.string ?? ""
      if from == st.base {
        kept.append(op)
        continue
      }
      func fileAt(_ sequence: UInt64) async throws -> String? {
        try await view.entry(api: api, at: sequence, path: path)
          .flatMap { $0.isDirectory ? nil : $0.id }
      }
      let before = try await fileAt(from)
      let now = try await fileAt(st.base)
      if before == now {
        kept.append(op)
        continue
      }
      switch (op["op"]?.string, op["blob"]?.string, now) {
      // Main already holds this version: nothing left to change.
      case (.some("put"), .some(let ours), .some(let theirs)) where ours == theirs:
        break
      case (.some("put"), .some(let ours), .some(let theirs)):
        let merged = try await api.post(
          "/merge",
          body: .object([
            "base": before.map { .string($0) } ?? .null,
            "main": .string(theirs),
            "ours": .string(ours),
          ]))
        if let blob = merged["blob"]?.string, merged["clean"]?.boolean == true {
          var keptOp = op
          if case .object(var fields) = keptOp {
            fields["blob"] = .string(blob)
            keptOp = .object(fields)
          }
          kept.append(keptOp)
        } else {
          clashes.append(path)
        }
      case (.some("delete"), _, .none):
        break
      default:
        clashes.append(path)
      }
    }
    if !clashes.isEmpty {
      throw ClientError(
        "#\(request["changeset"]?["id"]?.unsignedInteger ?? 0) changes \(clashes.joined(separator: ", ")) as of sequence \(from), and main has changed them since (this workspace is at \(st.base)); a push limited to \(only.joined(separator: ", ")) would undo main's change: bring them into this workspace and add them to the push")
    }
    return kept
  }

  // -- sync --------------------------------------------------------------------------

  /// Rebases the workspace onto main.
  /// With takeTheirs, take main's whole file or deletion for unresolved
  /// and newly conflicting paths. Clean merges and unrelated edits survive.
  /// Progress reports phase changes and bounded batches of incoming files.
  public func sync(
    takeTheirs: Bool = false, progress: (@Sendable (String) async -> Void)? = nil
  ) async throws -> JSONValue {
    try await acquireOperation()
    defer { releaseOperation() }
    await progress?("checking pending operations")
    try SyncJournal.recover(state: state(), store: store)
    // A sync's conflict handling depends on whether the workspace is bound
    // to the request its push already wrote. Settle that write before the
    // rebase rewrites base and working-tree state.
    try await recoverInterruptedPush()
    var resolved: [String] = []
    if takeTheirs {
      if !(try await settleConflicts()).isEmpty {
        resolved = try await takeSideLocked(only: [], theirs: true, remember: false)
      }
    } else {
      try await refuseUnresolved("sync")
    }
    let st = state()
    let main = try await api.main(repo: st.repo)
    guard main >= st.base else {
      throw ClientError("cannot sync workspace at \(st.base) to older main sequence \(main)")
    }
    noteMain(main)
    // The changeset request this workspace pushes to, as the server has it.
    var bound: JSONValue? = nil
    if let changesetId = st.changeset {
      do {
        bound = try await api.get("/repos/\(percentEncode(st.repo))/changesets/\(changesetId)")
      } catch {
        bound = nil
      }
    }
    // When it has landed, its edits are part of main from that sequence
    // on: that is their base now, so an edit that is exactly what landed
    // is no edit at all.
    let landedAs = bound?["changeset"]?["landedAs"]?.unsignedInteger
    // A request that was abandoned, or that landed on the main this sync
    // reaches, takes no more revisions: the workspace lets go of it, so
    // its status stops naming it and its next push opens a new one.
    let closed =
      bound?["changeset"]?["state"]?.string == "abandoned"
      || (landedAs.map { $0 <= main } ?? false)
    if main == st.base {
      if closed {
        try await update { state in state.changeset = nil }
      }
      return .object([
        "from": .number(Double(st.base)),
        "to": .number(Double(main)),
        "updated": .number(Double(0)),
        "resolved": .array(resolved.map(JSONValue.string)),
        "conflicts": .array([]),
      ])
    }
    await progress?("scanning local edits at \(st.base)")
    let (local, _) = try await self.changes(st)
    let editBase =
      (landedAs.flatMap { $0 > st.base && $0 <= main ? $0 : nil }) ?? st.base
    await progress?("reading main from \(st.base) to \(main)")
    let upstreamItems = try await changeRows(
      api: api, repo: st.repo, from: st.base, to: main, path: st.prefix)
    let upstream: JSONValue = .object(["items": .array(upstreamItems)])
    // Files main adds or changes where the workspace downloaded everything
    // are written whole too (`fetchedFolders`), decided before any sync
    // write touches them.
    let downloaded = st.full ? Set<String>() : downloadedFolders(
      st, among: Set(upstreamItems.compactMap { $0["path"]?.string }.map(parent)))
    // A pin is the same recursive offline promise in a plain folder; once
    // it is removed, the downloaded-folder scan still recognizes what is
    // actually on disk.
    let fetchedSpecs = Array(st.fetched.union(st.pinned))
    let hydrate: [String] = upstreamItems.compactMap { change in
      guard let path = change["path"]?.string, view.covers(path),
        change["after"]?.string != nil, local[path] == nil,
        !st.full, change["link"]?.boolean != true,
        downloaded.contains(parent(path)) || (!fetchedSpecs.isEmpty && within(path, only: fetchedSpecs))
      else { return nil }
      return path
    }
    let hydrateSet = Set(hydrate)
    // Bring the contents down before the first write: updating one file at
    // a time would cost a round trip per file, and a write that cannot get
    // its contents must leave the readable old file untouched.
    try await cache.prefetch(api: api, ids: upstreamItems.compactMap { change in
      guard let path = change["path"]?.string, hydrateSet.contains(path) else { return nil }
      return change["after"]?.string
    })
    journaledSyncs += 1
    defer { journaledSyncs -= 1 }
    var journal = try SyncJournal(state: st, store: store)
    let result: JSONValue
    do {
      result = try await applySync(
        st, main: main, editBase: editBase, closed: closed, local: local,
        upstream: upstream, hydrate: hydrateSet, journal: &journal,
        takeTheirs: takeTheirs, resolved: resolved, progress: progress)
    } catch {
      noteFailure("apply workspace sync", error)
      do {
        try SyncJournal.recover(state: state(), store: store)
      } catch let recoveryError {
        noteFailure("roll back workspace sync", recoveryError)
        throw ClientError("sync failed (\(error)); run cairn sync to resume recovery", underlying: recoveryError)
      }
      throw error
    }
    do {
      try SyncJournal.recover(state: state(), store: store)
    } catch {
      noteFailure("remove committed sync journal", error)
    }
    if !st.full {
      await platform.changed(workspace: self)
    }
    return result
  }

  private func applySync(
    _ st: WorkspaceState, main: UInt64, editBase: UInt64, closed: Bool, local: [String: Change],
    upstream: JSONValue, hydrate: Set<String>, journal: inout SyncJournal,
    takeTheirs: Bool, resolved: [String], progress: (@Sendable (String) async -> Void)?
  ) async throws -> JSONValue {
    var resolved = resolved
    var conflicts: [String: Conflict] = [:]
    // For each conflict, the blobs its markers show (main's first, ours
    // last) and whether a link is involved, for writing it out once the
    // moves are answered.
    var shown: [String: (first: String?, last: String?, linked: Bool)] = [:]
    // What each locally changed path held before this sync, for `merge --abort`.
    var restore: [String: String?] = [:]
    var updated = 0
    var placed = Set<String>()
    var moveQuestions: [MoveQuestion] = []
    // Memoize the first unfilled ancestor once per changed directory.
    // Descendants of such a folder are represented by its tree ID alone.
    var lazyDirectories: [String: Bool] = [:]
    // Paths whose local side, kept for `merge --abort`, is a link.
    var restoreLinks = Set<String>()
    let upstreamItems = upstream["items"]?.array ?? []
    for (index, change) in upstreamItems.enumerated() {
      if index.isMultiple(of: 512) {
        await progress?("applying \(index)/\(upstreamItems.count) incoming paths at \(main)")
      }
      try Task.checkCancellation()
      guard let path = change["path"]?.string, !path.isEmpty else {
        throw ClientError("sync update for \(st.repo) at \(main) is missing a file path")
      }
      let after = change["after"]?.string
      if !view.covers(path) { continue }
      updated += 1
      let mine = local[path]
      if mine == nil, !st.full, !hydrate.contains(path), !st.populated.contains(parent(path)),
        try await advanceLazyDirectory(
          parent(path), state: st, to: main, checked: &lazyDirectories, journal: &journal)
      {
        continue
      }
      if mine != nil, editBase != st.base {
        let landed = try await view.entry(api: api, at: editBase, path: path)
          .flatMap { $0.isDirectory ? nil : $0.id }
        let same: Bool
        switch mine {
        case .modified(_, let blob), .added(_, let blob):
          same = landed == blob
        case .deleted:
          same = landed == nil
        case .none:
          same = false
        }
        if same {
          restore[path] = mine?.blob
          // What is on disk is what landed: bring it to main as is.
          if let after {
            let full = diskPath(st.filesRootURL, path)
            try journal.recordFile(path)
            if change["link"]?.boolean == true {
              try writeLink(full, target: try await self.blob(after))
            } else {
              try writeThrough(full, try await self.blob(after))
              seedFileHash(path: path, full: full, blob: after)
            }
          } else {
            let full = diskPath(st.filesRootURL, path)
            if try FileStat.lookup(full) != nil {
              try journal.recordFile(path)
              try FileManager.default.removeItem(at: full)
            }
          }
          continue
        }
      }
      // A link has nothing to download: the sync makes it. Plain files in
      // downloaded or fetched folders were prefetched before this loop.
      var oursIsLinkOnDisk = false
      if mine != nil {
        oursIsLinkOnDisk =
          try FileStat.lookup(diskPath(st.filesRootURL, path))?.isSymbolicLink == true
      }
      switch (mine, after) {
      case (.none, .some(let incomingID)):
        let materialize = st.full || (st.projection == .folder && hydrate.contains(path))
        if materialize && !linkOnTheWay(st.filesRootURL, path) {
          try journal.createDirectory(parent(path))
        }
        let incoming = change["size"]?.unsignedInteger.map { size in
          ViewEntry(
            name: String(path.split(separator: "/").last ?? ""), kind: change["link"]?.boolean == true ? "link" : "file",
            id: incomingID, executable: change["executable"]?.boolean ?? false, size: size)
        }
        try await place(
          st, path: path, at: main, placed: &placed, materialize: materialize, incoming: incoming) { path in
          try journal.recordFile(path)
        }
      case (.none, .none):
        let full = diskPath(st.filesRootURL, path)
        if st.populated.contains(parent(path)),
          try FileStat.lookup(full) != nil
        {
          try journal.recordFile(path)
          do {
            try FileManager.default.removeItem(at: full)
          } catch {
            throw ClientError("remove \(full.path(percentEncoded: false))", underlying: error)
          }
        }
      case (.some(let ours), .some(let theirs))
      where ours.blob == theirs && oursIsLinkOnDisk == (change["link"]?.boolean ?? false):
        // Main landed what is here already. Undoing the sync must keep it,
        // not put the old base back.
        restore[path] = .some(ours.blob)
      case (.some(.deleted), .some(let theirs)):
        // We deleted what they changed: perhaps we moved it.
        restore[path] = .some(nil)
        let base = try await view.entry(api: api, at: editBase, path: path)
          .flatMap { $0.isDirectory ? nil : $0.id }
        conflicts[path] = Conflict(
          kind: .deletedByUs, base: base, ours: nil, theirs: theirs)
        conflicts[path]?.incomingLink = change["link"]?.boolean ?? false
        conflicts[path]?.incomingExecutable = change["executable"]?.boolean ?? false
        shown[path] = (theirs, nil, change["link"]?.boolean == true)
        if let base {
          moveQuestions.append(
            MoveQuestion(path: path, base: base, edited: theirs, kind: .deletedByUs))
        }
      case (.some(let ours), .some(let theirs)):
        let ourBlob = ours.blob ?? ""
        let full = diskPath(st.filesRootURL, path)
        let ourSide = try await localSide(full)
        // Only a merge left open for editing needs our side for abort.
        if !takeTheirs {
          _ = try await api.uploadMissing([(blobId: ourBlob, path: ourSide.upload)])
          try await cache.store(ourSide.bytes)
          restore[path] = ourBlob
          if ourSide.isLink { restoreLinks.insert(path) }
        }
        let baseEntry = try await view.entry(api: api, at: editBase, path: path)
          .flatMap { $0.isDirectory ? nil : $0 }
        let base = baseEntry?.id
        let theirsIsLink = change["link"]?.boolean ?? false
        // Merged here, with the server's own rules (`CairnMerge`). A link's
        // target is its content; a file and a link never merge.
        var baseBytes = Data()
        if let base {
          baseBytes = try await self.blob(base)
        }
        let sameKinds =
          ourSide.isLink == theirsIsLink && (baseEntry.map { $0.isLink == theirsIsLink } ?? true)
        let merged: Merge =
          sameKinds
          ? threeWay(base: baseBytes, main: try await self.blob(theirs), ours: ourSide.bytes)
          : .conflict(nil)
        if case .clean(let bytes) = merged {
          try journal.recordFile(path)
          if theirsIsLink {
            try writeLink(full, target: bytes)
          } else {
            try writeThrough(full, bytes)
          }
        } else {
          // Written once the moves are answered: markers, or side files.
          let kind: ConflictKind = base == nil ? .bothAdded : .bothModified
          conflicts[path] = Conflict(
            kind: kind, base: base, ours: ourBlob, theirs: theirs)
          conflicts[path]?.incomingLink = theirsIsLink
          conflicts[path]?.incomingExecutable = change["executable"]?.boolean ?? false
          shown[path] = (theirs, ourBlob, !sameKinds || ourSide.isLink || theirsIsLink)
        }
      case (.some(.deleted), .none):
        // Both deleted it: nothing to do now, but undoing the sync must keep
        // it deleted, not bring the base's copy back.
        restore[path] = .some(nil)
      case (.some(let ours), .none):
        let ourBlob = ours.blob ?? ""
        // Move detection reads the local file directly. Only an interactive
        // merge needs to keep a second copy for side files and abort.
        if !takeTheirs {
          let ourSide = try await localSide(diskPath(st.filesRootURL, path))
          _ = try await api.uploadMissing([(blobId: ourBlob, path: ourSide.upload)])
          try await cache.store(ourSide.bytes)
          restore[path] = ourBlob
          if ourSide.isLink { restoreLinks.insert(path) }
        }
        let base = try await view.entry(api: api, at: editBase, path: path)
          .flatMap { $0.isDirectory ? nil : $0.id }
        conflicts[path] = Conflict(
          kind: .deletedByThem, base: base, ours: ourBlob, theirs: nil)
        shown[path] = (nil, ourBlob, oursIsLinkOnDisk)
        if let base {
          // Main deleted what we changed: perhaps it moved the content.
          moveQuestions.append(
            MoveQuestion(path: path, base: base, edited: ourBlob, kind: .deletedByThem))
        }
      }
    }
    await progress?("resolving moves and conflicts at \(main)")
    // Paths deleted on one side and edited on the other: carry the edits
    // to where the content went, or point the conflict there.
    var moved: [JSONValue] = []
    if !moveQuestions.isEmpty {
      var mainChanges = UpstreamChanges()
      for change in upstreamItems {
        guard let path = change["path"]?.string else { continue }
        if let after = change["after"]?.string {
          mainChanges.after[path] = after
        } else {
          mainChanges.deleted.insert(path)
        }
      }
      let answers = try await answerMoves(
        moveQuestions, state: st, from: editBase, to: main, local: local, upstream: mainChanges,
        journal: &journal)
      for (path, answer) in answers.sorted(by: { $0.key < $1.key }) {
        switch answer {
        case .carried(let destinations):
          conflicts.removeValue(forKey: path)
          moved.append(
            .object(["path": .string(path), "to": .array(destinations.map { .string($0) })]))
        case .pointed(let destinations):
          conflicts[path]?.movedTo = destinations
        case .none:
          break
        }
      }
    }
    // The conflicts left go into the files, the way git leaves them: text
    // gets diff3 markers, anything else its two sides beside it. A hunk
    // resolved before on this machine is resolved the same way again.
    let labels = MergeLabels(main: "main (seq \(main))", base: "base", ours: "your change")
    for (path, conflict) in conflicts.sorted(by: { $0.key < $1.key }) {
      if takeTheirs {
        // Resolve after move detection but before writing markers or replaying
        // remembered choices. The same journal covers every incoming write.
        try journal.createDirectory(parent(path))
        try journal.recordFile(path)
        try await writeSide(st, path: path, conflict: conflict, theirs: true)
        conflicts.removeValue(forKey: path)
        resolved.append(path)
        continue
      }
      let sides = shown[path]
      let written = try await materializeConflict(
        st, path: path, conflict: conflict, first: sides?.first, last: sides?.last,
        labels: labels, linked: sides?.linked ?? false
      ) { written in try journal.recordFile(written) }
      conflicts[path] = written
    }
    // Folders that main no longer has go, once empty. Only a folder that
    // held a file main deleted can have gone, so only those are looked
    // at, deepest first, so that a folder emptied by its child's removal
    // goes too.
    var gone: [String] = []
    for dir in vacatedFolders(upstream, populated: st.populated).reversed() {
      if try await view.exists(api: api, at: main, path: dir) { continue }
      let full = diskPath(st.filesRootURL, dir)
      if listDirectory(full)?.isEmpty == true {
        try journal.recordDirectoryRemoval(dir)
        guard rmdir(full.path(percentEncoded: false)) == 0 else {
          throw posixFailure("remove vacated directory", path: full)
        }
      }
      if try FileStat.lookup(full) == nil {
        gone.append(dir)
      }
    }
    let listed = conflicts.sorted { $0.key < $1.key }
      .map { ConflictEntry(path: $0.key, conflict: $0.value) }
    try Task.checkCancellation()
    try await update { state in
      state.base = main
      state.populated.formUnion(journal.filledDirectories)
      for folder in gone {
        state.populated.remove(folder)
      }
      if closed {
        state.changeset = nil
      }
      if !conflicts.isEmpty {
        state.merge = MergeState(
          from: st.base, conflicts: conflicts, restore: restore,
          restoreLinks: restoreLinks.isEmpty ? nil : restoreLinks.sorted())
      }
    }
    return .object([
      "from": .number(Double(st.base)),
      "to": .number(Double(main)),
      "updated": .number(Double(updated)),
      "resolved": .array(resolved.map(JSONValue.string)),
      "conflicts": .array(listed.map { conflictEntryValue($0) }),
      "moved": .array(moved),
      "hydrate": .array(hydrate.sorted().filter { conflicts[$0] == nil }.map { .string($0) }),
    ])
  }

  /// Keep an unopened subtree lazy while moving its marker to the new base.
  /// A copied marker can represent a local edit. Only advance a marker
  /// matching the previous tree at this path, and never cross a local link.
  private func advanceLazyDirectory(
    _ directory: String, state: WorkspaceState, to main: UInt64,
    checked: inout [String: Bool], journal: inout SyncJournal
  ) async throws -> Bool {
    if let answer = checked[directory] { return answer }
    var current = directory
    var chain: [String] = []
    while !current.isEmpty, !state.populated.contains(current), checked[current] == nil {
      chain.append(current)
      current = parent(current)
    }
    var covered = checked[current] == true
    for path in chain.reversed() {
      defer { checked[path] = covered }
      if covered { continue }
      let full = diskPath(state.filesRootURL, path)
      guard !linkOnTheWay(state.filesRootURL, path),
        try FileStat.lookup(full)?.isDirectory == true,
        let marker = Self.unfilledTreeId(full), listDirectory(full)?.isEmpty == true,
        let previous = try await view.entry(api: api, at: state.base, path: path),
        previous.isDirectory, previous.id == marker
      else { continue }
      let incoming = try await view.entry(api: api, at: main, path: path)
      if let incoming, incoming.isDirectory {
        if incoming.id != marker {
          try journal.advanceTree(path, from: marker, to: incoming.id)
        }
      } else {
        try journal.recordDirectoryRemoval(path)
        guard rmdir(full.path(percentEncoded: false)) == 0 else {
          throw posixFailure("remove vacant placeholder directory", path: full)
        }
      }
      covered = true
    }
    return covered
  }

  /// Folders among `folders` that are populated and hold only downloaded
  /// files: someone fetched them, so what main adds there must be on disk
  /// too, not a placeholder a build cannot see.
  private func downloadedFolders(_ st: WorkspaceState, among folders: Set<String>) -> Set<String> {
    folders.filter { folder in
      guard st.populated.contains(folder),
        let names = listDirectory(diskPath(st.filesRootURL, folder))
      else { return false }
      var sawFile = false
      for name in names where !junk(name) {
        let full = diskPath(st.filesRootURL, join(folder, name))
        let metadata: FileStat?
        do {
          metadata = try FileStat.lookup(full)
        } catch {
          noteFailure("inspect \(full.path(percentEncoded: false))", error)
          return false
        }
        guard let metadata, metadata.isFile else { continue }
        if platform.isDehydrated(file: full, metadata: metadata) { return false }
        sawFile = true
      }
      return sawFile
    }
  }

  /// A locally changed path as a merge sees it: its bytes (a link's
  /// target), whether it is a link, and a file to upload the bytes from
  /// (the cache for a link, since reading the path would follow it).
  func localSide(_ full: URL) async throws -> (bytes: Data, isLink: Bool, upload: URL) {
    if try FileStat.lookup(full)?.isSymbolicLink == true {
      let target = try readLinkTarget(full.path(percentEncoded: false))
      return (target, true, try await cache.store(target))
    }
    do {
      return (try Data(contentsOf: full), false, full)
    } catch {
      throw ClientError("read \(full.path(percentEncoded: false))", underlying: error)
    }
  }

  /// Adds or removes pinned folders (`cairn pin`).
  public func setPinned(_ folders: [String], pinned: Bool) async throws {
    try await update { state in
      if pinned {
        state.pinned.formUnion(folders)
      } else {
        state.pinned.subtract(folders)
      }
    }
  }

  /// Records what `cairn fetch` downloaded, for later syncs.
  public func noteFetched(_ specs: [String]) async throws {
    try await update { state in
      state.fetched.formUnion(specs)
      // A finished fetch covers every unfinished one at or under it.
      state.fetching = state.fetching.filter { pending in
        !within(pending, only: specs)
      }
    }
  }

  /// Undoes the sync that left conflicts: the base goes back to what it was
  /// and every file the sync touched returns to how it was.
  public func abortSync() async throws -> JSONValue {
    try await acquireOperation()
    defer { releaseOperation() }
    let st = state()
    try SyncJournal.recover(state: st, store: store)
    guard let merge = st.merge else {
      throw ClientError("no sync is waiting on conflicts; there is nothing to abort")
    }
    // What the merge changed: main's changes since `from` (none for a
    // revert applied here), and every path it kept a way back for.
    var touched: [String] = []
    if merge.from != st.base {
      let upstream = try await changeRows(
        api: api, repo: st.repo, from: merge.from, to: st.base, path: st.prefix)
      touched = upstream.compactMap { $0["path"]?.string }
    }
    let seen = Set(touched)
    touched.append(contentsOf: merge.restore.keys.sorted().filter { !seen.contains($0) })
    for path in merge.conflicts.keys {
      try removeSideFiles(st, path)
    }
    // Folders whose files were all downloaded get theirs back whole, as the
    // sync wrote them: an abort leaves no placeholder where a file was.
    let downloaded = st.full ? Set<String>() : downloadedFolders(st, among: Set(touched.map(parent)))
    var placed = Set<String>()
    var lazyDirectories: [String: Bool] = [:]
    journaledSyncs += 1
    defer { journaledSyncs -= 1 }
    var journal = try SyncJournal(state: st, store: store)
    defer {
      do { try SyncJournal.recover(state: state(), store: store) }
      catch { noteFailure("recover unopened directories after abort", error) }
    }
    var restored = 0
    for path in touched {
      if path.isEmpty || !view.covers(path) { continue }
      restored += 1
      let full = diskPath(st.filesRootURL, path)
      switch merge.restore[path] {
      case .some(.some(let blob)):
        try await ensureDirectory(parent(path))
        if merge.restoreLinks?.contains(path) == true {
          try writeLink(full, target: try await self.blob(blob))
        } else {
          try writeThrough(full, try await self.blob(blob))
        }
      case .some(.none):
        if FileManager.default.fileExists(atPath: full.path(percentEncoded: false)) {
          do {
            try FileManager.default.removeItem(at: full)
          } catch {
            throw ClientError("remove \(full.path(percentEncoded: false))", underlying: error)
          }
        }
      case .none:
        if !st.full, !st.populated.contains(parent(path)),
          try await advanceLazyDirectory(
            parent(path), state: st, to: merge.from, checked: &lazyDirectories, journal: &journal)
        {
          continue
        }
        if let entry = try await view.entry(api: api, at: merge.from, path: path),
          !entry.isDirectory
        {
          try await place(
            st, path: path, at: merge.from, placed: &placed,
            materialize: st.full || downloaded.contains(parent(path)))
        } else if FileManager.default.fileExists(atPath: full.path(percentEncoded: false)) {
          do {
            try FileManager.default.removeItem(at: full)
          } catch {
            throw ClientError("remove \(full.path(percentEncoded: false))", underlying: error)
          }
        }
      }
    }
    try await update { state in
      state.base = merge.from
      state.merge = nil
      state.origin = nil
    }
    if !st.full {
      await platform.changed(workspace: self)
    }
    return .object([
      "from": .number(Double(st.base)),
      "to": .number(Double(merge.from)),
      "restored": .number(Double(restored)),
    ])
  }

  // -- conflicts ---------------------------------------------------------------------

  /// The unresolved conflicts at or under `only` (all when empty).
  /// `nonisolated`: the daemon answers `conflicts` without joining the
  /// actor's queue; every merge write already went to the state file, so
  /// that file is the freshest copy, as `state()` merges it in Rust.
  public nonisolated func conflicts(only: [String]) -> [ConflictEntry] {
    guard let st = store.loadWorkspace(id: workspaceId) else { return [] }
    return (st.merge?.conflicts ?? [:])
      .filter { within($0.key, only: only) }
      .sorted { $0.key < $1.key }
      .map { path, conflict in
        var entry = ConflictEntry(path: path, conflict: conflict)
        entry.remains = remains(st, path, conflict).note
        return entry
      }
  }

  /// Marks the conflicts at or under `only` resolved, as `git add` does:
  /// the file as it is now is the result. Paths without a conflict are
  /// left alone.
  public func markResolved(only: [String]) async throws -> [String] {
    try await acquireOperation()
    defer { releaseOperation() }
    let st = state()
    let done = (st.merge?.conflicts.keys.sorted() ?? []).filter { within($0, only: only) }
    return try await finishResolution(st, paths: done, remember: true)
  }

  private func finishResolution(_ st: WorkspaceState, paths: [String], remember: Bool) async throws -> [String] {
    for path in paths {
      try removeSideFiles(st, path)
      if remember, let marked = st.merge?.conflicts[path]?.marked {
        rememberResolution(marked: marked, resolved: diskPath(st.filesRootURL, path))
      }
    }
    try await update { state in
      for path in paths { state.merge?.conflicts.removeValue(forKey: path) }
      if state.merge?.conflicts.isEmpty == true { state.merge = nil }
    }
    return paths
  }

  /// Replace conflicted paths with a complete side under the workspace
  /// operation lock. Keep the side files until the replacements succeed.
  public func takeSide(only: [String], theirs: Bool) async throws -> [String] {
    try await acquireOperation()
    defer { releaseOperation() }
    return try await takeSideLocked(only: only, theirs: theirs, remember: true)
  }

  private func takeSideLocked(only: [String], theirs: Bool, remember: Bool) async throws -> [String] {
    let st = state()
    let picked = (st.merge?.conflicts ?? [:])
      .filter { within($0.key, only: only) }.sorted { $0.key < $1.key }
    guard !picked.isEmpty else {
      throw ClientError("no unresolved conflict at \(only.isEmpty ? "this workspace" : only.joined(separator: ", "))")
    }
    for (path, conflict) in picked {
      try Task.checkCancellation()
      try await writeSide(st, path: path, conflict: conflict, theirs: theirs)
    }
    let done = try await finishResolution(st, paths: picked.map(\.key), remember: remember)
    if st.projection == .fskit { await platform.changed(workspace: self) }
    return done
  }

  private func writeSide(_ st: WorkspaceState, path: String, conflict: Conflict, theirs: Bool) async throws {
    let full = diskPath(st.filesRootURL, path)
    guard !linkOnTheWay(st.filesRootURL, path) else {
      throw ClientError("cannot resolve \(path) through a symbolic link")
    }
    let current = try FileStat.lookup(full)
    guard current?.isDirectory != true else { throw ClientError("cannot replace directory \(path)") }
    guard let id = theirs ? conflict.theirs : conflict.ours else {
      if current != nil { try FileManager.default.removeItem(at: full) }
      return
    }
    let isLink: Bool
    let executable: Bool
    if theirs {
      if let link = conflict.incomingLink, let mode = conflict.incomingExecutable {
        isLink = link
        executable = mode
      } else {
        let entry = try await view.entry(api: api, at: st.base, path: path)
        isLink = entry?.isLink == true
        executable = entry?.executable == true
      }
    } else {
      isLink = st.merge?.restoreLinks?.contains(path) == true
      executable = current?.isExecutable == true
    }
    let bytes = try await blob(id)
    if try FileStat.lookup(full.deletingLastPathComponent()) == nil {
      try await ensureDirectory(parent(path))
    }
    if isLink {
      try writeLink(full, target: bytes)
    } else {
      try writeWhole(full, bytes, executable: executable)
      seedFileHash(path: path, full: full, blob: id)
    }
  }

  /// One side of a conflicted path: git's `:1:`, `:2:` and `:3:` stages.
  /// `nonisolated` for the same reason as `conflicts(only:)`.
  public nonisolated func stage(_ path: String, _ stage: Int) throws -> String? {
    guard let conflict = store.loadWorkspace(id: workspaceId)?.merge?.conflicts[path]
    else {
      throw ClientError("\(path) is not in conflict")
    }
    guard let side = conflict.stage(stage) else {
      throw ClientError("stage must be 1, 2 or 3")
    }
    return side
  }

  /// Ends the conflicts whose files are resolved, and fails, naming each
  /// with what it still needs, when one is not.
  func refuseUnresolved(_ what: String) async throws {
    let open = try await settleConflicts()
    guard !open.isEmpty else { return }
    let list = open.map { "\($0.path): \($0.remains.note)" }.joined(separator: "; ")
    throw ClientError(
      "\(what) refused: unresolved conflicts: \(list). `cairn checkout --ours|--theirs <path>` takes one side; `cairn merge --abort` undoes the merge")
  }

  /// Puts what main has at `path` on disk, as a placeholder: under the
  /// first folder on the way that is not on disk yet, or the file itself.
  /// A path in a fetched folder is instead written whole, so a sync never
  /// turns a readable source back into zero bytes while it moves to main.
  private func place(
    _ st: WorkspaceState, path: String, at sequence: UInt64, placed: inout Set<String>,
    materialize: Bool = false, incoming: ViewEntry? = nil, beforeWrite: (String) throws -> Void = { _ in }
  ) async throws {
    // A change row with complete metadata is already the new leaf entry.
    // Only missing ancestors and incomplete rows need a directory listing.
    func entryForPlacement(_ here: String) async throws -> ViewEntry? {
      if here == path, let incoming { return try await withLinkTargets([incoming]).first }
      guard let item = try await view.entry(api: api, at: sequence, path: here) else { return nil }
      return try await withLinkTargets([item]).first
    }
    // A folder replaced here by a link is a local change; writing under it
    // would write wherever the link points.
    if linkOnTheWay(st.filesRootURL, path) { return }
    let parts = path.split(separator: "/").map(String.init)
    for index in 1 ... parts.count {
      let here = parts[0 ..< index].joined(separator: "/")
      let dir = parent(here)
      let dirFull = diskPath(st.filesRootURL, dir)
      // A real directory made outside the projection (including exact
      // materialization) is on disk and receives updates even though it was
      // never a filled placeholder. An unfilled placeholder directory does
      // not: its contents fill on demand.
      let realDirectoryOnDisk =
        (try? FileStat.lookup(dirFull))?.isDirectory == true
        && !hasXattr(dirFull, BackingAttributes.unfilled)
      let full = diskPath(st.filesRootURL, here)
      let exists = FileManager.default.fileExists(atPath: full.path(percentEncoded: false))
      if !exists && !st.populated.contains(dir) && !workspaceState.populated.contains(dir)
        && !realDirectoryOnDisk
      {
        return  // nothing of it is on disk; it fills on demand
      }
      let last = index == parts.count
      if exists {
        if last {
          guard let entry = try await entryForPlacement(path) else {
            throw ClientError("\(path) missing at \(sequence)")
          }
          try beforeWrite(here)
          if entry.isLink, let target = entry.linkTarget {
            try writeLink(full, target: target)
          } else if st.full || materialize {
            try await self.writeBlobFromCache(entry.id, to: full, executable: entry.executable)
            seedFileHash(path: path, full: full, blob: entry.id)
          } else {
            let id = entry.id
            try await platform.updateFile(at: full, path: path, entry: entry) {
              try await self.blob(id)
            }
          }
          return
        }
        continue
      }
      if !placed.insert(here).inserted {
        return
      }
      guard let entry = try await entryForPlacement(here) else {
        throw ClientError("\(here) missing at \(sequence)")
      }
      try beforeWrite(here)
      if st.full && entry.isDirectory {
        try await writeEntries(files: st.filesRootURL, dir: dir, entries: [entry])
      } else if st.full && entry.isLink, let target = entry.linkTarget {
        try writeLink(full, target: target)
      } else if st.full {
        try await self.writeBlobFromCache(entry.id, to: full, executable: entry.executable)
        seedFileHash(path: here, full: full, blob: entry.id)
      } else if materialize && last && !entry.isDirectory && !entry.isLink {
        try await self.writeBlobFromCache(entry.id, to: full, executable: entry.executable)
        seedFileHash(path: here, full: full, blob: entry.id)
      } else {
        try await platform.createPlaceholders(
          in: diskPath(st.filesRootURL, dir), entries: [entry])
      }
      return
    }
  }

  // -- fetch ---------------------------------------------------------------------------

  /// Where on disk every file under `path` (the whole workspace by
  /// default) sits. `cairn fetch` reads them: Windows serves placeholders
  /// to every process except the provider itself, so the daemon cannot.
  public func filePaths(only: [String]) async throws -> [URL] {
    let st = state()
    return try await fileEntries(only: only).map {
      URL(fileURLWithPath: diskPath(st.filesRootURL, $0.path).path(percentEncoded: false))
    }
  }

  /// The repository paths and entries `cairn fetch` covers, links excluded.
  func fileEntries(only: [String]) async throws -> [(path: String, entry: ViewEntry)] {
    let st = state()
    let starts =
      only.isEmpty ? [st.prefix] : only.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
    var files: [String: ViewEntry] = [:]
    for start in starts {
      // A mistyped path must not look like a successful empty download. The
      // root itself has no entry; a parent listing answers every other path.
      if !start.isEmpty, try await view.entry(api: api, at: st.base, path: start) == nil {
        throw ClientError(
          "`\(start)` is not in \(st.repo) at this workspace's base (sequence \(st.base)); check the spelling, or run `cairn sync` if main added it later")
      }
      // Links are made, never downloaded; reading one would follow it.
      for (path, entry) in try await view.filesUnder(api: api, at: st.base, directory: start)
      where !entry.isLink {
        files[path] = entry
      }
    }
    return files.keys.sorted().compactMap { path in
      files[path].map { (path, $0) }
    }
  }

  /// Hydrates every placeholder `cairn fetch` covers in a plain-folder
  /// workspace. The operation gate makes this mutually exclusive with push
  /// and sync, as their shared bookkeeping requires. Missing contents come
  /// down through the blob cache's packed requests first; the hydration
  /// itself then clones cached blobs into place several files at a time.
  /// Local edits are never touched: only files still carrying the
  /// placeholder attribute are hydrated.
  @discardableResult
  func hydratePlainFolderFiles(only: [String]) async throws -> [URL] {
    try await acquireOperation()
    defer { releaseOperation() }
    let st = state()
    let specs = only.isEmpty ? [st.prefix] : only
    // Recorded first: however this ends, an unfinished download shows.
    try await update { state in state.fetching.formUnion(specs) }
    for spec in specs {
      try await ensureDirectory(parent(spec))
    }
    let targets = try await fileEntries(only: only)
    for directory in Set(targets.map { parent($0.path) }).sorted() {
      try await ensureDirectory(directory)
    }
    let backing = Backing(workspace: self, files: st.filesRootURL)
    var placeholders: [(path: String, entry: ViewEntry)] = []
    for target in targets {
      let full = diskPath(st.filesRootURL, target.path)
      // Only Cairn's own placeholders: a file copied in with the marker
      // holds the user's work and is never overwritten.
      if let meta = try FileStat.lookup(full), isPlaceholder(full, meta) {
        placeholders.append(target)
      }
    }
    try await cache.prefetch(
      api: api, ids: placeholders.map { $0.entry.id }, sizes: knownSizes(placeholders.map(\.entry)))
    try await forEachConcurrent(8, placeholders) { target in
      try await backing.hydrate(target.path)
    }
    // The recursive promise is recorded only once the download it promised
    // really finished: a failed fetch can be retried without sync treating
    // never-written placeholders as already covered.
    try await noteFetched(specs)
    return targets.map {
      URL(fileURLWithPath: diskPath(st.filesRootURL, $0.path).path(percentEncoded: false))
    }
  }

  /// Puts a folder's placeholders on disk from inside the daemon, which
  /// Windows never fills on demand (the provider is excluded).
  func ensureDirectory(_ dir: String) async throws {
    let st = state()
    let parts = dir.isEmpty ? [] : dir.split(separator: "/").map(String.init)
    var filled: [String] = []
    for index in 0 ... parts.count {
      let here = parts[0 ..< index].joined(separator: "/")
      if st.populated.contains(here) || workspaceState.populated.contains(here) {
        continue
      }
      let entries = try await listing(here)
      if st.full {
        try await writeEntries(files: st.filesRootURL, dir: here, entries: entries)
      } else {
        try await platform.fillDirectory(diskPath(st.filesRootURL, here), entries: entries)
      }
      filled.append(here)
    }
    // Persist the ancestors in one locked state write. A daemon that stops
    // before this write simply fills them again; the inverse ordering (a
    // record without the entries) is the one correctness must never allow.
    if !filled.isEmpty {
      try await update { state in state.populated.formUnion(filled) }
    }
  }

  // -- full workspaces ----------------------------------------------------------------

  /// Puts entries of `dir` on disk, whole: files downloaded, folders
  /// created and filled. What is already there is kept.
  private func writeEntries(files: URL, dir: String, entries: [ViewEntry]) async throws {
    let full = diskPath(files, dir)
    do {
      try FileManager.default.createDirectory(at: full, withIntermediateDirectories: true)
    } catch {
      throw ClientError("create \(full.path(percentEncoded: false))", underlying: error)
    }
    for entry in entries where entry.isLink {
      let target: Data
      if let fetched = entry.linkTarget {
        target = fetched
      } else {
        target = try await blob(entry.id)
      }
      try writeLink(full.appendingPathComponent(entry.name), target: target)
    }
    let missing = entries.filter { entry in
      !entry.isDirectory && !entry.isLink
        && !FileManager.default.fileExists(
          atPath: full.appendingPathComponent(entry.name).path(percentEncoded: false))
    }
    try await downloadAll(into: full, files: missing)
    for entry in entries where entry.isDirectory {
      let sub = join(dir, entry.name)
      do {
        try FileManager.default.createDirectory(
          at: diskPath(files, sub), withIntermediateDirectories: true)
      } catch {
        throw ClientError("create \(diskPath(files, sub).path(percentEncoded: false))", underlying: error)
      }
      if !workspaceState.populated.contains(sub) {
        let inner = try await listing(sub)
        try await writeEntries(files: files, dir: sub, entries: inner)
        await markPopulated(sub)
      }
    }
  }

  /// Downloads files into one folder, several at a time.
  private func downloadAll(into dir: URL, files: [ViewEntry]) async throws {
    if files.isEmpty { return }
    try await cache.prefetch(api: api, ids: files.map(\.id), sizes: knownSizes(files))
    try await forEachConcurrent(8, files) { entry in
      // Count a file only while its own write is really underway. Counting
      // the whole batch before the packed prefetch made one failed or
      // cancelled download look like files still downloading forever:
      // workers cancelled before they started had no decrement to pair with
      // the batch increment.
      await self.noteDownloadStarted()
      do {
        try await self.writeBlobFromCache(
          entry.id, to: dir.appendingPathComponent(entry.name), executable: entry.executable)
      } catch {
        await self.noteDownloaded()
        throw ClientError(
          "download \(dir.appendingPathComponent(entry.name).path(percentEncoded: false))",
          underlying: error)
      }
      await self.noteDownloaded()
    }
  }

  private func noteDownloadStarted() {
    downloading += 1
  }

  private func noteDownloaded() {
    downloading -= 1
  }

  /// Downloads every file of a full workspace that is not on disk yet.
  /// The base's whole file list comes from one request (the view's
  /// snapshot, kept on disk), and every missing blob is fetched by a pool
  /// of workers at once, so a fresh mount is bound by bandwidth rather
  /// than by a round-trip per folder. A folder counts as done once all of
  /// its files are there, so this resumes where it stopped; files deleted
  /// here in a finished folder stay deleted.
  public func downloadEverything() async throws {
    let st = state()
    if !st.full { return }
    let files = st.filesRootURL
    let snapshot = try await view.snapshot(api: api, at: st.base)
    var work: [(URL, ViewEntry)] = []
    var filled: [String] = []
    for (dir, entries) in snapshot {
      try Task.checkCancellation()
      if st.populated.contains(dir) { continue }
      let here = diskPath(files, dir)
      do {
        try FileManager.default.createDirectory(at: here, withIntermediateDirectories: true)
      } catch {
        throw ClientError("create \(here.path(percentEncoded: false))", underlying: error)
      }
      for entry in entries {
        if entry.isDirectory {
          do {
            try FileManager.default.createDirectory(
              at: here.appendingPathComponent(entry.name), withIntermediateDirectories: true)
          } catch {
            throw ClientError("create \(here.path(percentEncoded: false))", underlying: error)
          }
        } else if !FileManager.default.fileExists(
          atPath: here.appendingPathComponent(entry.name).path(percentEncoded: false))
        {
          work.append((here, entry))
        }
      }
      filled.append(dir)
    }
    if !work.isEmpty {
      // Every downloaded byte belongs to the machine-wide, content-addressed
      // cache first. Workspace files are then copy-on-write clones of it:
      // two workspaces at the same base do not duplicate a byte on APFS, and
      // packed prefetch keeps even a fresh full mount off the one-request-
      // per-file path. The cache verifies every packed blob before it is kept.
      try await cache.prefetch(api: api, ids: work.map { $0.1.id }, sizes: knownSizes(work.map(\.1)))
      try await forEachConcurrent(8, work) { (dir, entry) in
        try Task.checkCancellation()
        let full = dir.appendingPathComponent(entry.name)
        if FileManager.default.fileExists(atPath: full.path(percentEncoded: false)) {
          return
        }
        // Paired inside the worker itself: a prefetch failure or a worker
        // cancelled before it starts must never leak a phantom download into
        // status.
        await self.noteDownloadStarted()
        do {
          try await self.writeBlobFromCache(entry.id, to: full, executable: entry.executable)
        } catch {
          await self.noteDownloaded()
          throw ClientError(
            "download \(full.path(percentEncoded: false))", underlying: error)
        }
        await self.noteDownloaded()
      }
    }
    if !filled.isEmpty {
      try await update { state in state.populated.formUnion(filled) }
    }
  }

  // -- resolving a conflict ----------------------------------------------------------

  /// Replays a conflicted revision onto this workspace (which shows main):
  /// clean merges are written as they are, and a conflict keeps the
  /// revision's side in the file and is recorded like a sync's. Returns
  /// each conflicted path with its kind.
  public func replay(
    changeset: UInt64, task: UInt64, revision: JSONValue, base: UInt64
  ) async throws -> [String] {
    let st = state()
    var conflicts: [String: Conflict] = [:]
    for op in revision["ops"]?.array ?? [] {
      let path = op["path"]?.string ?? ""
      if !view.covers(path) { continue }
      let atBase = try await view.entry(api: api, at: base, path: path)
        .flatMap { $0.isDirectory ? nil : $0.id }
      let atMain = try await view.entry(api: api, at: st.base, path: path)
        .flatMap { $0.isDirectory ? nil : $0.id }
      let full = diskPath(st.filesRootURL, path)
      try await ensureDirectory(parent(path))
      switch (op["op"]?.string, op["blob"]?.string) {
      case (.some("put"), .some(let ours)):
        let bytes: Data
        if let main = atMain, main != atBase {
          var baseBytes = Data()
          if let atBase {
            baseBytes = try await self.blob(atBase)
          }
          let oursBytes = try await self.blob(ours)
          let merged = threeWay(
            base: baseBytes, main: try await self.blob(main), ours: oursBytes)
          if case .clean(let mergedBytes) = merged {
            bytes = mergedBytes
          } else {
            let kind: ConflictKind = atBase == nil ? .bothAdded : .bothModified
            conflicts[path] = Conflict(
              kind: kind, base: atBase, ours: ours, theirs: main)
            bytes = try await self.blob(ours)
          }
        } else if atMain == nil && atBase != nil {
          conflicts[path] = Conflict(
            kind: .deletedByThem, base: atBase, ours: ours, theirs: nil)
          bytes = try await self.blob(ours)
        } else {
          bytes = try await self.blob(ours)
        }
        try writeThrough(full, bytes)
      case (.some("delete"), _):
        if let theirs = atMain, theirs != atBase {
          conflicts[path] = Conflict(
            kind: .deletedByUs, base: atBase, ours: nil, theirs: theirs)
        }
        if FileManager.default.fileExists(atPath: full.path(percentEncoded: false)) {
          try FileManager.default.removeItem(at: full)
        }
      default:
        break
      }
    }
    // Into the files, as a sync leaves them: markers with main first and
    // the request's lines last, or both sides beside the file.
    let labels = MergeLabels(main: "main (seq \(st.base))", base: "base", ours: "request #\(changeset)")
    for (path, conflict) in conflicts.sorted(by: { $0.key < $1.key }) {
      conflicts[path] = try await materializeConflict(
        st, path: path, conflict: conflict, first: conflict.theirs, last: conflict.ours,
        labels: labels, linked: false)
    }
    let marked = conflicts.sorted { $0.key < $1.key }
      .map { "\($0.key) (\($0.value.kind.label))" }
    // Writing through folders filled them; record what is on disk now.
    try await update { state in
      state.changeset = changeset
      state.task = task
      if !conflicts.isEmpty {
        state.merge = MergeState(from: state.base, conflicts: conflicts, restore: [:])
      }
    }
    return marked
  }
}

/// `Mount` in Rust — the same workspace engine, kept as an alias for
/// call sites ported from `Mount`-named code (the projections).
public typealias Mount = Workspace

// MARK: - path helpers

/// `a/b` from a folder and a name; "" is the root — `lib.rs`'s `join`
/// (defined in ClientModels.swift).
///
/// The folder part of a path; "" for the root — `lib.rs`'s `parent`
/// (defined in ClientModels.swift).

/// The place on disk of a repository path inside `root` — `workspace.rs`'s
/// `disk`.
public func diskPath(_ root: URL, _ path: String) -> URL {
  var full = root
  for part in path.split(separator: "/") {
    full.appendPathComponent(String(part))
  }
  return full
}

/// Slashes trimmed from both ends without Foundation's `CharacterSet`
/// machinery. Scans ask the pathspec question for every directory entry;
/// Unicode-aware `trimmingCharacters(in:)` dominated small scoped scans.
func trimSlashes(_ text: String) -> String {
  var trimmed = Substring(text)
  while trimmed.first == "/" { trimmed = trimmed.dropFirst() }
  while trimmed.last == "/" { trimmed = trimmed.dropLast() }
  return trimmed.isEmpty ? "" : String(trimmed)
}

/// Where a file missing from disk counts as a deletion: everywhere in a full
/// or kept-downloaded workspace, else only inside the folders `cairn fetch`
/// downloaded. A sparse workspace never had the other files, so a scan must
/// not report them deleted (pushing that would delete them from main).
struct DeletionScope: Sendable {
  private enum Extent: Sendable {
    case everywhere
    case sparse(fetched: Pathspecs?, populated: Set<String>)
    case nowhere
  }

  private let extent: Extent

  init(_ state: WorkspaceState) {
    let folders = state.fetched.map(trimSlashes)
    if state.full || state.keepDownloaded || folders.contains("") {
      extent = .everywhere
    } else {
      let populated = state.populated.map(trimSlashes)
      if folders.isEmpty && populated.isEmpty {
        extent = .nowhere
      } else {
        // An empty pathspec means every path in a scan filter. Here it
        // means no folders have been fetched.
        let fetched = folders.isEmpty ? nil : Pathspecs(folders)
        extent = .sparse(fetched: fetched, populated: Set(populated))
      }
    }
  }

  /// Whether the entry `path` itself was shown in its parent. Every folder
  /// on the way to that parent must have been filled: opening the root shows
  /// `dir`, but it does not show `dir/file` while `dir` itself is still an
  /// unfilled placeholder. This distinction is what keeps exact, out-of-band
  /// materialization safe: making a real folder and downloading some of its
  /// files does not turn every sibling that was never written into a delete.
  private func visibleThroughPopulatedParents(_ path: String, populated: Set<String>) -> Bool {
    var current = parent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    while true {
      guard populated.contains(current) else { return false }
      if current.isEmpty { return true }
      current = parent(current)
    }
  }

  /// Whether removing the visible directory `path` removes contents that
  /// were never materialized individually too.
  func removesContentsOfVisibleDirectory(_ path: String) -> Bool {
    switch extent {
    case .everywhere: true
    case .sparse(_, let populated):
      visibleThroughPopulatedParents(path, populated: populated)
    case .nowhere: false
    }
  }

  /// Whether a missing `path` is a deletion.
  func counts(_ path: String) -> Bool {
    switch extent {
    case .everywhere: true
    case .sparse(let fetched, let populated):
      fetched?.within(path) == true || visibleThroughPopulatedParents(path, populated: populated)
    case .nowhere: false
    }
  }

  /// Whether anything under the folder `path` can be a deletion.
  func intersects(_ path: String) -> Bool {
    switch extent {
    case .everywhere: true
    case .sparse(let fetched, _):
      fetched?.intersects(path) == true || removesContentsOfVisibleDirectory(path)
    case .nowhere: false
    }
  }
}

/// Pathspecs normalized once for a scan. The scan's hot loop must not trim
/// the same strings once per file.
struct Pathspecs: Sendable {
  var specs: [String]

  init(_ raw: [String]) {
    specs = raw.map(trimSlashes).filter { !$0.isEmpty }
  }

  /// Whether `path` is one of the pathspecs or under one. No pathspecs
  /// means everything, as in git.
  func within(_ path: String) -> Bool {
    if specs.isEmpty { return true }
    return specs.contains { spec in
      path == spec || path.hasPrefix(spec + "/")
    }
  }

  /// Whether `path` can contain anything `within` matches: the pathspec
  /// itself, a path under it, or one of its ancestors.
  func intersects(_ path: String) -> Bool {
    if specs.isEmpty || path.isEmpty { return true }
    return specs.contains { spec in
      path == spec
        || path.hasPrefix(spec + "/")
        || spec.hasPrefix(path + "/")
    }
  }
}

/// Whether `path` is one of the pathspecs or under one. No pathspecs means
/// everything, as in git — `workspace.rs`'s `within`.
public func within(_ path: String, only: [String]) -> Bool {
  Pathspecs(only).within(path)
}

/// Whether `path` can contain anything `within` matches: the pathspec
/// itself, a path under it, or one of its ancestors. The root answers true
/// for every scan. This is the pruning test — unlike `within`, it is for
/// directories while walking, not for whether a file belongs in the answer.
func pathspecIntersects(_ path: String, only: [String]) -> Bool {
  Pathspecs(only).intersects(path)
}

/// `path` made absolute and free of `.` and `..`, with symlinks resolved in
/// the part that exists (a deleted file has no real path of its own).
func lenientCanonical(_ url: URL) -> URL {
  let clean = url.standardizedFileURL
  var tail: [String] = []
  var head = clean
  while true {
    if FileManager.default.fileExists(atPath: head.path(percentEncoded: false)) {
      var real = head.resolvingSymlinksInPath()
      for name in tail.reversed() {
        real.appendPathComponent(name)
      }
      return real
    }
    let parentURL = head.deletingLastPathComponent()
    if parentURL.path(percentEncoded: false) == head.path(percentEncoded: false) {
      return clean
    }
    tail.append(head.lastPathComponent)
    head = parentURL
  }
}

/// Percent-encoding of a query or path value (keeping `/`) —
/// `api.rs`'s `enc`, defined as `percentEncode` in ClientApi.swift.

/// What file systems and tools leave behind; never part of a change.
func junk(_ name: String) -> Bool {
  if [".DS_Store", "Thumbs.db", "desktop.ini", ".localized", "Icon\r"].contains(name) {
    return true
  }
  return name.hasPrefix("._") || name.hasPrefix(".nfs") || name.hasPrefix(".fuse_hidden")
    || name.hasPrefix(".Trash") || name.hasSuffix(".cairn-tmp")
}

/// A new folder that a build tool fills, left out of changes even when no
/// ignore file names it: SwiftPM's `.build` (and `.build-<platform>`) and
/// `.swiftpm`, Xcode's `DerivedData`, npm's `node_modules`, Gradle's
/// `.gradle`, Python's `__pycache__`, and any folder tagged as a cache with
/// a `CACHEDIR.TAG` (Cargo's `target` is). A folder the repository already
/// has is never one: callers ask only about folders new on disk.
func buildOutput(_ name: String, at full: URL) -> Bool {
  if [".build", ".swiftpm", "DerivedData", "node_modules", ".gradle", "__pycache__"]
    .contains(name) || name.hasPrefix(".build-")
  {
    return true
  }
  var isDir: ObjCBool = false
  return FileManager.default.fileExists(
    atPath: full.appendingPathComponent("CACHEDIR.TAG").path(percentEncoded: false),
    isDirectory: &isDir) && !isDir.boolValue
}

/// `path` relative to a workspace backing root, or `nil` when outside it.
func relativeWorkspacePath(_ path: String, root: String) -> String? {
  var root = root
  while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
  guard path.hasPrefix(root + "/") else { return nil }
  return String(path.dropFirst(root.count + 1))
}

/// Join two filesystem paths without constructing a file URL. Foundation's
/// unhinted file URLs stat the child to learn whether it is a directory; scan
/// hot paths cannot afford that probe before their own metadata lookup.
func joinFileSystemPath(_ directory: String, _ name: String) -> String {
  if directory.isEmpty || directory == "/" { return "/" + name }
  return directory.hasSuffix("/") ? directory + name : directory + "/" + name
}

/// `read_dir`: the names in `dir`, or `nil` when it cannot be listed —
/// the Rust code skips the folder either way. POSIX `readdir` matters at
/// monorepo scale: Foundation's listing stats every child on Linux, doubling
/// the metadata syscalls of a clean status scan before the scanner's own
/// `lstat` even starts.
/// Whether the folder at `url` has any entry: one read of its first names,
/// never a whole listing.
func holdsEntries(_ url: URL) -> Bool {
  guard let stream = opendir(url.path(percentEncoded: false)) else { return false }
  defer { closedir(stream) }
  while let entry = readdir(stream) {
    let isDot = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
      bytes[0] == 0x2E && (bytes[1] == 0 || (bytes[1] == 0x2E && bytes[2] == 0))
    }
    if !isDot { return true }
  }
  return false
}

func listDirectory(_ url: URL) -> [String]? {
  guard let stream = opendir(url.path(percentEncoded: false)) else { return nil }
  defer { closedir(stream) }
  var names: [String] = []
  while let entry = readdir(stream) {
    let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
      String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
    if name == "." || name == ".." { continue }
    names.append(name)
  }
  return names
}

/// A new file's metadata entry for `ignored_local_entry`: an ignored local
/// file was never uploaded, so its "version" is derived from metadata
/// without hashing multi-gigabyte temporary artifacts.
func ignoredEntry(root: URL, path: String, rules: Gitignore) -> ViewEntry? {
  let full = diskPath(root, path)
  let meta: FileStat
  do {
    guard let stat = try FileStat.lookupFollowing(full) else { return nil }
    meta = stat
  } catch {
    return nil
  }
  guard meta.isDirectory || meta.isFile,
    rules.isIgnored(path, isDirectory: meta.isDirectory)
  else { return nil }
  let id =
    meta.isDirectory
    ? ""
    : "local:\(meta.size):\(meta.modifiedDate)"
  return ViewEntry(
    name: full.lastPathComponent,
    kind: meta.isDirectory ? "dir" : "file",
    id: id,
    executable: meta.isExecutable,
    size: meta.isFile ? meta.size : nil)
}

// MARK: - symbolic links

/// Whether a folder on the way to `path` (not `path` itself) is a link on
/// disk. Cairn writes nothing through one: containment, see DESIGN.md.
func linkOnTheWay(_ root: URL, _ path: String) -> Bool {
  var parts = path.split(separator: "/").map(String.init)
  parts.removeLast()
  var current = root
  for part in parts {
    current = current.appendingPathComponent(part)
    do {
      if try FileStat.lookup(current)?.isSymbolicLink == true { return true }
    } catch {
      return true  // unreadable: do not write through it
    }
  }
  return false
}

/// A link's target, byte for byte as `readlink(2)` gives it: relative or
/// absolute, never resolved.
func readLinkTarget(_ path: String) throws -> Data {
  var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
  let count = readlink(path, &buffer, buffer.count)
  guard count >= 0 else {
    throw posixFailure("read link", path: URL(fileURLWithPath: path))
  }
  return Data(buffer[0..<count])
}

/// Makes `full` a symbolic link to `target` (verbatim), replacing whatever
/// file or link is there. The link is made beside it and renamed over, so
/// the path is never missing. Where the target points is not checked: a
/// link is data, like git's, and Cairn never follows one (see DESIGN.md,
/// "Symbolic links").
func writeLink(_ full: URL, target: Data) throws {
  let path = full.path(percentEncoded: false)
  if let existing = try FileStat.lookup(full), existing.isDirectory {
    throw ClientError("\(path) is a folder, not a link")
  }
  let temporary = full.deletingLastPathComponent()
    .appendingPathComponent(".\(full.lastPathComponent).\(String(format: "%08x", UInt32.random(in: .min ... .max))).cairn-link")
  let temporaryPath = temporary.path(percentEncoded: false)
  let made = target.withUnsafeBytes { raw -> Int32 in
    var bytes = Array(raw.bindMemory(to: CChar.self))
    bytes.append(0)
    return symlink(bytes, temporaryPath)
  }
  guard made == 0 else {
    throw posixFailure("make link", path: temporary)
  }
  guard rename(temporaryPath, path) == 0 else {
    let failure = posixFailure("put link in place", path: full)
    _ = unlink(temporaryPath)
    throw failure
  }
}

// MARK: - file writes

/// `write_whole`: a file is written aside first, then renamed over, so it
/// is never seen half written.
func writeWhole(_ full: URL, _ bytes: Data, executable: Bool) throws {
  let name = full.lastPathComponent
  let temporary = full.deletingLastPathComponent()
    .appendingPathComponent(".\(name).\(String(format: "%08x", UInt32.random(in: .min ... .max))).cairn-tmp")
  do {
    try bytes.write(to: temporary)
  } catch {
    throw ClientError("write \(temporary.path(percentEncoded: false))", underlying: error)
  }
  if chmod(temporary.path(percentEncoded: false), executable ? 0o755 : 0o644) != 0 {
    let failure = errno
    do {
      try FileManager.default.removeItem(at: temporary)
    } catch {
      noteFailure("remove temporary file", error)
    }
    throw ClientError(
      "write \(temporary.path(percentEncoded: false))",
      underlying: ClientError(String(cString: strerror(failure))))
  }
  if rename(temporary.path(percentEncoded: false), full.path(percentEncoded: false)) != 0 {
    let failure = errno
    do {
      try FileManager.default.removeItem(at: temporary)
    } catch {
      noteFailure("remove temporary file", error)
    }
    throw ClientError(
      "put \(full.path(percentEncoded: false)) in place",
      underlying: ClientError(String(cString: strerror(failure))))
  }
}

/// Writes a cached blob at `full`, sharing extents through a copy-on-write
/// clone where the volume supports it. Like `writeWhole`, the clone is made
/// beside the destination and renamed over it, so the file is never seen
/// half written; unlike `writeWhole`, no second copy of the bytes is needed
/// on APFS and the blob stays shared with every other workspace.
func writeBlob(_ full: URL, blob source: URL, executable: Bool) throws {
  let name = full.lastPathComponent
  let temporary = full.deletingLastPathComponent()
    .appendingPathComponent(".\(name).\(String(format: "%08x", UInt32.random(in: .min ... .max))).cairn-tmp")
  do {
    try cloneBlob(source, to: temporary)
  } catch {
    throw ClientError(
      "write \(temporary.path(percentEncoded: false)) from the blob cache", underlying: error)
  }
  if chmod(temporary.path(percentEncoded: false), executable ? 0o755 : 0o644) != 0 {
    let failure = errno
    do {
      try FileManager.default.removeItem(at: temporary)
    } catch {
      noteFailure("remove temporary file", error)
    }
    throw ClientError(
      "write \(temporary.path(percentEncoded: false))",
      underlying: ClientError(String(cString: strerror(failure))))
  }
  if rename(temporary.path(percentEncoded: false), full.path(percentEncoded: false)) != 0 {
    let failure = errno
    do {
      try FileManager.default.removeItem(at: temporary)
    } catch {
      noteFailure("remove temporary file", error)
    }
    throw ClientError(
      "put \(full.path(percentEncoded: false)) in place",
      underlying: ClientError(String(cString: strerror(failure))))
  }
}

/// `write_through`: a whole file from the daemon. A placeholder whose
/// contents were never downloaded cannot be opened by the provider, so it
/// is replaced.
func writeThrough(_ full: URL, _ bytes: Data) throws {
  // Writing through a link would change whatever it points at, possibly
  // outside the workspace: the link itself is replaced by the file.
  if let own = try FileStat.lookup(full), own.isSymbolicLink {
    if unlink(full.path(percentEncoded: false)) != 0 {
      throw posixFailure("replace link", path: full)
    }
  }
  if let meta = try FileStat.lookupFollowing(full), isPlaceholder(full, meta) {
    do {
      try FileManager.default.removeItem(at: full)
    } catch {
      throw ClientError("replace \(full.path(percentEncoded: false))", underlying: error)
    }
  }
  do {
    try bytes.write(to: full)
  } catch {
    throw ClientError("write \(full.path(percentEncoded: false))", underlying: error)
  }
}

/// `retry`: `f` up to four times, waiting longer each time.
/// Changes the server answers per `/changes` page.
let changesPageSize = 2_000

/// Every file that differs in `repo` between sequences `from` and `to`
/// under `path`, in path order: the rows of every `/changes` page, each
/// asked for with the `next` path the previous one answered. A server that
/// does not page answers everything at once, without `next`.
func changeRows(
  api: any WorkspaceApi, repo: String, from: UInt64, to: UInt64, path: String
) async throws -> [JSONValue] {
  var rows: [JSONValue] = []
  var after: String?
  repeat {
    var query = "/repos/\(percentEncode(repo))/changes?from=\(from)&to=\(to)"
      + "&path=\(percentEncode(path))&limit=\(changesPageSize)"
    if let after { query += "&after=\(percentEncode(after))" }
    let answer = try await api.get(query)
    guard let page = answer["items"]?.array else {
      throw ClientError("the changes answer is malformed")
    }
    rows.append(contentsOf: page)
    let next = answer["next"]?.string
    if let next, next == after {
      throw ClientError("the changes answer repeated its page after \(next)")
    }
    after = next
  } while after != nil
  return rows
}

func retry<T>(_ body: () async throws -> T) async throws -> T {
  var wait: UInt64 = 300_000_000  // 300ms, ns
  var attempt = 0
  while attempt < 3 {
    do {
      return try await body()
    } catch {
      try await Task.sleep(nanoseconds: wait)
      wait *= 3
      attempt += 1
    }
  }
  return try await body()
}

/// Runs `body` on every item of `items`, at most `limit` at a time; the
/// first error ends the run (remaining work is cancelled).
func forEachConcurrent<Item: Sendable>(
  _ limit: Int, _ items: [Item],
  _ body: @escaping @Sendable (Item) async throws -> Void
) async throws {
  guard limit > 0, !items.isEmpty else { return }
  try await withThrowingTaskGroup(of: Void.self) { group in
    var iterator = items.makeIterator()
    var running = 0
    while running < limit, let item = iterator.next() {
      group.addTask { try await body(item) }
      running += 1
    }
    while running > 0 {
      try await group.next()
      running -= 1
      while running < limit, let item = iterator.next() {
        group.addTask { try await body(item) }
        running += 1
      }
    }
  }
}

// MARK: - what changed on the server

/// `latest_revision`: the latest revision of a changeset request, from the
/// server's answer for it (`GET .../changesets/{id}`).
func latestRevision(_ request: JSONValue) -> JSONValue? {
  request["revisions"]?.array?.max {
    ($0["number"]?.unsignedInteger ?? 0) < ($1["number"]?.unsignedInteger ?? 0)
  }
}

/// Whether a transport failure proves a write never reached the server.
/// This deliberately mirrors `ClientApi`'s conservative non-idempotent-write
/// rule: only a connection that never opened is proof; timeouts and lost
/// connections are uncertainty and must be reconciled instead.
func requestProvenNeverSent(_ error: any Error) -> Bool {
  (error as? URLError)?.code == .cannotConnectToHost
}

/// Whether `revision` is exactly the revision a push intended to write.
/// Revision application is not idempotent on the wire, so reconciliation
/// after a lost answer must recognise the write by its whole identity —
/// base, operation sequence, kind and parent tip — rather than by a newer
/// revision number alone.
func revisionMatches(
  _ revision: JSONValue, base: UInt64, ops: [JSONValue], resolution: Bool,
  parentRevision: UInt64?
) -> Bool {
  guard revision["base"]?.unsignedInteger == base,
    revision["ops"]?.array == ops,
    revision["kind"]?.string == (resolution ? "resolution" : "push")
  else { return false }
  if let parentRevision {
    return revision["parentRevision"]?.unsignedInteger == parentRevision
  }
  // Older wire answers may omit an optional null member rather than writing
  // JSON null; both encode the same absence of a parent tip.
  return revision["parentRevision"] == nil || revision["parentRevision"]?.isNull == true
}

/// A revision's operations on paths outside `only`.
func opsOutside(_ revision: JSONValue, only: [String]) -> [JSONValue] {
  (revision["ops"]?.array ?? []).filter { op in
    op["path"]?.string.map { !within($0, only: only) } ?? false
  }
}

/// The filled folders (never the root) that held a file that `changes`
/// (the server's list of changed paths) deletes, in path order.
func vacatedFolders(_ changes: JSONValue, populated: Set<String>) -> [String] {
  var out = Set<String>()
  for change in changes["items"]?.array ?? [] where change["after"]?.isNull ?? true {
    var dir = parent(change["path"]?.string ?? "")
    while !dir.isEmpty {
      if populated.contains(dir) {
        out.insert(dir)
      }
      dir = parent(dir)
    }
  }
  return out.sorted()
}

/// `remove_subtree`: drop `path` and everything under it. A subtree runs
/// from `path/` to just before `path0` (`0` follows `/`), so every key
/// with the `path/` prefix goes.
func removeSubtree(into entries: inout [String: ViewEntry], _ path: String) {
  entries.removeValue(forKey: path)
  let prefix = "\(path)/"
  for key in entries.keys.filter({ $0.hasPrefix(prefix) }) {
    entries.removeValue(forKey: key)
  }
}

/// What a path should hold after a push — `type Content` in Rust.
///
/// A deletion is a case of its own rather than a `nil` content, so a
/// collection of wanted contents keeps it: `wanted[path] = nil` would remove
/// the key and the deletion would never reach the ops.
enum Content: Equatable {
  /// A blob and its executable bit.
  case put(blob: String, executable: Bool)
  /// A symbolic link; the blob is its target.
  case link(blob: String)
  /// Nothing: the path is deleted.
  case delete

  /// What a snapshot entry holds, or nil for a folder.
  init?(_ entry: ViewEntry) {
    if entry.isDirectory { return nil }
    self = entry.isLink ? .link(blob: entry.id) : .put(blob: entry.id, executable: entry.executable)
  }
}

/// `op_json`: one operation of a push, as the server takes it.
func opValue(path: String, want: Content) -> JSONValue {
  switch want {
  case .put(let blob, let executable):
    .object([
      "op": .string("put"),
      "path": .string(path),
      "blob": .string(blob),
      "executable": .bool(executable),
    ])
  case .link(let blob):
    .object([
      "op": .string("link"),
      "path": .string(path),
      "blob": .string(blob),
    ])
  case .delete:
    .object([
      "op": .string("delete"),
      "path": .string(path),
    ])
  }
}

/// A `ConflictEntry` as a value for `sync`'s `conflicts` answer.
func conflictEntryValue(_ entry: ConflictEntry) -> JSONValue {
  .object([
    "path": .string(entry.path),
    "kind": .string(entry.kind.rawValue),
    "code": .string(entry.code),
    "label": .string(entry.label),
    "base": entry.base.map { .string($0) } ?? .null,
    "ours": entry.ours.map { .string($0) } ?? .null,
    "theirs": entry.theirs.map { .string($0) } ?? .null,
    "movedTo": entry.movedTo.map { .array($0.map { .string($0) }) } ?? .null,
    "remains": entry.remains.map { .string($0) } ?? .null,
    "sideFiles": entry.sideFiles.map { .array($0.map { .string($0) }) } ?? .null,
  ])
}

// MARK: - ignore rules

/// The `ignore` crate's `Gitignore`: the root `.gitignore` and
/// `.cairnignore`, in git's syntax. Rules added line by line; the last
/// matching pattern decides.
struct Gitignore: Sendable {
  private var rules: [Rule] = []
  /// Exact anchored patterns, by their literal whole path, newest last.
  private var exactAnchored: [String: [Int]] = [:]
  /// Exact unanchored patterns, by the literal basename they match.
  private var exactBasename: [String: [Int]] = [:]
  /// Anchored glob rules by their first literal path component. Rules whose
  /// first component is itself a glob cannot be pruned this way. Unanchored
  /// globs depend only on the basename. Each bucket keeps insertion order;
  /// matching chooses the greatest rule index across buckets, which is the
  /// same newest-rule ordering as one linear scan.
  private var anchoredGlobByFirstLiteral: [String: [Int]] = [:]
  private var anchoredGlobNoPrefix: [Int] = []
  private var unanchoredGlobRules: [Int] = []
  /// Literal `directory/**` rules by that directory. Only proper prefixes
  /// of a candidate are looked up here, so checking a deep path costs its
  /// depth rather than one comparison for every ignored tree in the repo.
  private var literalDescendantRules: [String: [Int]] = [:]

  /// A component of the form `prefix*suffix`: the shape almost every
  /// basename ignore rule has (`*.o`, `npm-debug.log*`, …). Matching it is
  /// two memcmp-like string tests rather than a byte-at-a-time glob walk.
  struct SingleStar: Sendable {
    var prefix: String
    var suffix: String
  }

  struct Rule: Sendable {
    /// The pattern split on `/`, unescaped per segment at match time.
    var segments: [String]
    /// `!`: a match un-ignores.
    var negated: Bool
    /// Trailing `/`: only a folder may match.
    var directoryOnly: Bool
    /// A `/` anywhere but the end anchors the pattern at the root.
    var anchored: Bool
    /// For a pattern with no glob tokens, its literal path (anchored) or
    /// basename (unanchored), with backslash escapes resolved.
    var literal: String?
    /// Whether each component is free of classes and escapes, so the linear
    /// `*`/`?` matcher is exactly equivalent to the general one.
    var simpleComponents: [Bool]
    /// The single-star decomposition of each component, when it has one.
    var singleStars: [SingleStar?]
    /// Leading literal components of an anchored glob pattern, up to the
    /// first component that really needs glob matching. Most monorepo
    /// ignore rules are confined to one tree, so this turns the common
    /// non-match into a few string comparisons before any matcher runs.
    var literalPrefix: [String]
    /// True when the pattern is exactly those literal components followed
    /// by a trailing `**`: every strict descendant of that directory.
    var literalDescendants: Bool
  }

  enum Match: Equatable {
    case ignore, whitelist, none
  }

  /// `add_line`: one ignore-file line; comments and blanks are skipped,
  /// malformed patterns are dropped (the builder's error is ignored).
  mutating func addLine(_ raw: String) {
    var line = raw
    // Trailing whitespace is ignored unless backslash-escaped.
    while line.hasSuffix(" ") && !line.hasSuffix("\\ ") {
      line.removeLast()
    }
    // Comments and negation are read before unescaping: `\#notes` and
    // `\!keep` are literal patterns, not a comment and an un-ignore.
    if line.isEmpty || line.hasPrefix("#") { return }
    var negated = false
    if line.hasPrefix("!") {
      negated = true
      line.removeFirst()
    }
    line = line.replacing("\\ ", with: " ")
      .replacing("\\#", with: "#").replacing("\\!", with: "!")
    var directoryOnly = false
    if line.hasSuffix("/") {
      directoryOnly = true
      line.removeLast()
    }
    let anchored = line.contains("/")
    if line.hasPrefix("/") { line.removeFirst() }
    let segments = line.split(separator: "/", omittingEmptySubsequences: false)
      .map(String.init)
    if segments.isEmpty || segments.allSatisfy({ $0.isEmpty }) { return }
    let simpleComponents = segments.map { segment in
      !segment.contains("[") && !segment.contains("\\")
    }
    let singleStars = segments.map(singleStarParts)
    let literalSegments = segments.map(literalComponent)
    let literal = literalSegments.contains(nil) ? nil : literalSegments.compactMap { $0 }.joined(separator: "/")
    var literalPrefix: [String] = []
    if anchored {
      for component in literalSegments {
        guard let component else { break }
        literalPrefix.append(component)
      }
    }
    let literalDescendants = anchored && segments.last == "**"
      && literalPrefix.count == segments.count - 1
    let index = rules.count
    rules.append(
      Rule(
        segments: segments, negated: negated, directoryOnly: directoryOnly,
        anchored: anchored, literal: literal, simpleComponents: simpleComponents,
        singleStars: singleStars,
        literalPrefix: literalPrefix, literalDescendants: literalDescendants))
    if let literal {
      if anchored {
        exactAnchored[literal, default: []].append(index)
      } else {
        exactBasename[literal, default: []].append(index)
      }
    } else if anchored {
      if literalDescendants {
        literalDescendantRules[literalPrefix.joined(separator: "/"), default: []].append(index)
      } else if let first = literalPrefix.first {
        anchoredGlobByFirstLiteral[first, default: []].append(index)
      } else {
        anchoredGlobNoPrefix.append(index)
      }
    } else {
      unanchoredGlobRules.append(index)
    }
  }

  /// The literal text of a component with no unescaped glob tokens, or nil
  /// when it is a real glob. Backslash escapes are resolved because exact
  /// lookup must use the literal name the pattern denotes.
  private func literalComponent(_ component: String) -> String? {
    var literal = ""
    var escaped = false
    var glob = false
    for character in component {
      if escaped {
        literal.append(character)
        escaped = false
      } else if character == "\\" {
        return nil
      } else if character == "*" || character == "?" || character == "[" {
        glob = true
        literal.append(character)
      } else {
        literal.append(character)
      }
    }
    // A trailing backslash escapes nothing in the general matcher and never
    // matches, so it must not become an exact rule.
    return glob || escaped ? nil : literal
  }

  /// The `prefix` and `suffix` around one unescaped `*`, or nil when the
  /// component is not exactly that shape. Escapes and classes keep the
  /// general matcher.
  private func singleStarParts(_ component: String) -> SingleStar? {
    var star: String.Index?
    var index = component.startIndex
    while index < component.endIndex {
      let character = component[index]
      if character == "\\" || character == "?" || character == "[" {
        return nil
      }
      if character == "*" {
        if star != nil { return nil }
        star = index
      }
      index = component.index(after: index)
    }
    guard let star else { return nil }
    return SingleStar(
      prefix: String(component[..<star]),
      suffix: String(component[component.index(after: star)...]))
  }

  /// `matched(...).is_ignore()`.
  func isIgnored(_ path: String, isDirectory: Bool) -> Bool {
    match(path, isDirectory: isDirectory) == .ignore
  }

  /// The newest exact rule matching this path, if one does. Exact rules
  /// dominate the ignore files of a large monorepo; indexing them avoids
  /// hundreds of glob comparisons for every file.
  private func exactMatch(
    _ path: String, basename: String, isDirectory: Bool
  ) -> (index: Int, rule: Rule)? {
    var best: (index: Int, rule: Rule)?
    for indices in [exactAnchored[path], exactBasename[basename]] {
      guard let indices else { continue }
      for index in indices.reversed() {
        let rule = rules[index]
        if rule.directoryOnly && !isDirectory { continue }
        if best == nil || index > (best?.index ?? -1) {
          best = (index, rule)
        }
        break
      }
    }
    return best
  }

  /// The last matching rule decides; none means the path is not ignored.
  func match(_ path: String, isDirectory: Bool) -> Match {
    let parts = path.split(separator: "/").map(String.init)
    guard let basename = parts.last else { return .none }
    let exact = exactMatch(path, basename: basename, isDirectory: isDirectory)
    var decision: (index: Int, negated: Bool)?
    if let exact {
      decision = (exact.index, exact.rule.negated)
    }

    func anchoredMatch(_ rule: Rule) -> Bool {
      if rule.literalPrefix.count > parts.count { return false }
      for (component, literal) in zip(parts, rule.literalPrefix) where component != literal {
        return false
      }
      if rule.literalDescendants {
        // A trailing ** covers only what is inside the literal directory,
        // not the directory itself.
        return parts.count > rule.literalPrefix.count
      }
      return segmentsMatch(
        rule.segments[...], parts[...], simple: rule.simpleComponents[...],
        singleStars: rule.singleStars[...])
    }

    func consider(_ index: Int, matched: Bool) {
      guard matched, index > (decision?.index ?? -1) else { return }
      decision = (index, rules[index].negated)
    }

    var ancestor = ""
    for component in parts.dropLast() {
      ancestor = ancestor.isEmpty ? component : ancestor + "/" + component
      for index in literalDescendantRules[ancestor] ?? [] {
        guard index > (decision?.index ?? -1) else { continue }
        let rule = rules[index]
        if rule.directoryOnly && !isDirectory { continue }
        consider(index, matched: true)
      }
    }
    if let first = parts.first {
      for index in anchoredGlobByFirstLiteral[first] ?? [] {
        guard index > (decision?.index ?? -1) else { continue }
        let rule = rules[index]
        if rule.directoryOnly && !isDirectory { continue }
        consider(index, matched: anchoredMatch(rule))
      }
    }
    for index in anchoredGlobNoPrefix {
      guard index > (decision?.index ?? -1) else { continue }
      let rule = rules[index]
      if rule.directoryOnly && !isDirectory { continue }
      consider(index, matched: anchoredMatch(rule))
    }
    for index in unanchoredGlobRules {
      guard index > (decision?.index ?? -1) else { continue }
      let rule = rules[index]
      if rule.directoryOnly && !isDirectory { continue }
      // A pattern without a separator matches the basename.
      consider(
        index,
        matched: componentMatch(
          rule.segments[0], basename, simple: rule.simpleComponents.first ?? false,
          singleStar: rule.singleStars.first ?? nil))
    }

    guard let decision else { return .none }
    return decision.negated ? .whitelist : .ignore
  }

  /// `pattern` segment-by-segment against `path`, `**` spanning zero or
  /// more segments — except a trailing `**`, which needs at least one
  /// (`a/**` matches what is inside `a`, not `a` itself).
  private func segmentsMatch(
    _ pattern: ArraySlice<String>, _ path: ArraySlice<String>,
    simple: ArraySlice<Bool>, singleStars: ArraySlice<SingleStar?>
  ) -> Bool {
    guard let first = pattern.first else { return path.isEmpty }
    let firstSimple = simple.first ?? false
    if first == "**" {
      let rest = pattern.dropFirst()
      // A trailing ** covers only what is inside the folder before it.
      let minimum = rest.isEmpty ? 1 : 0
      guard path.count >= minimum else { return false }
      for skip in minimum ... path.count {
        if segmentsMatch(
          rest, path.dropFirst(skip), simple: simple.dropFirst(),
          singleStars: singleStars.dropFirst())
        { return true }
      }
      return false
    }
    guard let head = path.first,
      componentMatch(first, head, simple: firstSimple, singleStar: singleStars.first ?? nil)
    else { return false }
    return segmentsMatch(
      pattern.dropFirst(), path.dropFirst(), simple: simple.dropFirst(),
      singleStars: singleStars.dropFirst())
  }

  /// One path segment against a glob component: `*`, `?`, `[...]` and
  /// backslash escapes, never spanning `/`.
  private func componentMatch(
    _ pattern: String, _ name: String, simple: Bool, singleStar: SingleStar?
  ) -> Bool {
    if let singleStar {
      let needed = singleStar.prefix.utf8.count + singleStar.suffix.utf8.count
      return name.utf8.count >= needed
        && name.hasPrefix(singleStar.prefix)
        && name.hasSuffix(singleStar.suffix)
    }
    if simple {
      return simpleComponentMatch(pattern, name)
    }
    return globMatch(Array(pattern)[...], Array(name)[...])
  }

  /// Linear `*`/`?` glob matching for the common components that use no
  /// character class or backslash escape. Unlike the fully recursive matcher
  /// this allocates nothing and cannot blow up on adjacent stars. Matching
  /// UTF-8 code units keeps the overwhelmingly common ASCII path fast; `?`
  /// still steps over a whole UTF-8 scalar rather than one byte.
  private func simpleComponentMatch(_ pattern: String, _ text: String) -> Bool {
    let question = UInt8(ascii: "?")
    let starByte = UInt8(ascii: "*")
    let patternBytes = pattern.utf8
    let textBytes = text.utf8
    var patternIndex = patternBytes.startIndex
    var textIndex = textBytes.startIndex
    var star: (pattern: String.UTF8View.Index, text: String.UTF8View.Index)?

    func advanceScalar(in bytes: String.UTF8View, at index: inout String.UTF8View.Index) {
      let first = bytes[index]
      let count = first < 0x80 ? 1 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
      for _ in 0 ..< count {
        bytes.formIndex(after: &index)
      }
    }

    while textIndex < textBytes.endIndex {
      if patternIndex < patternBytes.endIndex {
        let token = patternBytes[patternIndex]
        if token == question {
          patternBytes.formIndex(after: &patternIndex)
          advanceScalar(in: textBytes, at: &textIndex)
          continue
        }
        if token == textBytes[textIndex] {
          patternBytes.formIndex(after: &patternIndex)
          textBytes.formIndex(after: &textIndex)
          continue
        }
        if token == starByte {
          var afterStars = patternIndex
          while afterStars < patternBytes.endIndex && patternBytes[afterStars] == starByte {
            patternBytes.formIndex(after: &afterStars)
          }
          star = (afterStars, textIndex)
          patternIndex = afterStars
          continue
        }
      }
      guard let currentStar = star, currentStar.text < textBytes.endIndex else { return false }
      var nextText = currentStar.text
      advanceScalar(in: textBytes, at: &nextText)
      star = (currentStar.pattern, nextText)
      textIndex = nextText
      patternIndex = currentStar.pattern
    }
    while patternIndex < patternBytes.endIndex && patternBytes[patternIndex] == starByte {
      patternBytes.formIndex(after: &patternIndex)
    }
    return patternIndex == patternBytes.endIndex
  }

  private func globMatch(_ pattern: ArraySlice<Character>, _ text: ArraySlice<Character>) -> Bool {
    guard let token = pattern.first else { return text.isEmpty }
    switch token {
    case "*":
      var rest = pattern.dropFirst()
      // `**` inside a component behaves like `*` (never spans `/`).
      while rest.first == "*" { rest = rest.dropFirst() }
      for take in 0 ... text.count {
        if globMatch(rest, text.dropFirst(take)) { return true }
      }
      return false
    case "?":
      guard !text.isEmpty else { return false }
      return globMatch(pattern.dropFirst(), text.dropFirst())
    case "\\":
      guard let escaped = pattern.dropFirst().first, text.first == escaped else { return false }
      return globMatch(pattern.dropFirst(2), text.dropFirst())
    case "[":
      guard let end = pattern.dropFirst().firstIndex(of: "]") else {
        // An unterminated class is a literal bracket.
        return text.first == "[" && globMatch(pattern.dropFirst(), text.dropFirst())
      }
      var content = pattern[pattern.index(after: pattern.startIndex) ..< end]
      var negated = false
      if content.first == "!" || content.first == "^" {
        negated = true
        content = content.dropFirst()
      }
      guard let head = text.first else { return false }
      var matched = false
      var index = content.startIndex
      while index < content.endIndex {
        let low = content[index]
        if content.index(after: index) < content.endIndex,
          content[content.index(after: index)] == "-",
          content.index(index, offsetBy: 2) < content.endIndex
        {
          let high = content[content.index(index, offsetBy: 2)]
          if low <= head && head <= high { matched = true }
          index = content.index(index, offsetBy: 3)
        } else {
          if low == head { matched = true }
          index = content.index(after: index)
        }
      }
      if matched == negated { return false }
      return globMatch(pattern[pattern.index(after: end)...], text.dropFirst())
    default:
      guard text.first == token else { return false }
      return globMatch(pattern.dropFirst(), text.dropFirst())
    }
  }
}

// MARK: - diffs

/// One step of a line diff: an index into `from` or `to`.
enum LineOp: Sendable {
  /// A line both sides share.
  case context(Int)
  /// A line only `to` has.
  case insert(Int)
  /// A line only `from` has.
  case delete(Int)

  var isContext: Bool {
    if case .context = self { return true }
    return false
  }
}

/// `split_inclusive('\n')`: each line keeping its terminator; the last may
/// lack one.
func linesKeepingEnd(_ text: String) -> [String] {
  var lines: [String] = []
  var current = ""
  for character in text {
    current.append(character)
    // "\r\n" is one Character: a CRLF file's lines end in it, not "\n".
    if character == "\n" || character == "\r\n" {
      lines.append(current)
      current = ""
    }
  }
  if !current.isEmpty { lines.append(current) }
  return lines
}

/// `diffy`'s line diff over whole lines (keeping their endings, so the diff
/// knows when a file ends without a newline). CairnMerge's bounded
/// divide-and-conquer Myers implementation does the search: linear memory,
/// with a coarse but valid fallback for pathologically unrelated spans rather
/// than quadratic memory that wedges the workspace actor.
func diffLines(from: [String], to: [String]) throws -> [LineOp] {
  try Task.checkCancellation()
  let operations = lineDiffOperations(from: from, to: to)
  try Task.checkCancellation()
  return operations.map { operation in
    switch operation {
    case .context(let index): return .context(index)
    case .delete(let index): return .delete(index)
    case .insert(let index): return .insert(index)
    }
  }
}

/// `diffy::create_patch`'s hunks: `@@ -a,b +c,d @@` groups with three lines
/// of context and the `\ No newline at end of file` markers.
func unifiedHunks(_ from: [String], _ to: [String]) throws -> String {
  let ops = try diffLines(from: from, to: to)
  if ops.allSatisfy(\.isContext) { return "" }
  // A hunk covers each change plus three context lines either way; runs
  // merge where their context windows touch.
  var keep = [Bool](repeating: false, count: ops.count)
  for (index, op) in ops.enumerated() where !op.isContext {
    for window in max(0, index - 3) ... min(ops.count - 1, index + 3) {
      keep[window] = true
    }
  }
  // Line offsets of `from` and `to` before each op.
  var fromStart = 0
  var toStart = 0
  var out = ""
  var index = 0
  while index < ops.count {
    if !keep[index] {
      switch ops[index] {
      case .context: fromStart += 1; toStart += 1
      case .delete: fromStart += 1
      case .insert: toStart += 1
      }
      index += 1
      continue
    }
    var end = index
    while end < ops.count, keep[end] { end += 1 }
    let hunk = ops[index ..< end]
    let fromCount = hunk.filter { if case .insert = $0 { return false }; return true }.count
    let toCount = hunk.filter { if case .delete = $0 { return false }; return true }.count
    // git's header: when a side is empty the start is the line before.
    let fromLine = fromCount == 0 ? fromStart : fromStart + 1
    let toLine = toCount == 0 ? toStart : toStart + 1
    out += "@@ -\(fromLine),\(fromCount) +\(toLine),\(toCount) @@\n"
    var fromIndex = fromStart
    var toIndex = toStart
    for op in hunk {
      switch op {
      case .context:
        out += " \(from[fromIndex])"
        if !from[fromIndex].hasSuffix("\n") { out += "\n\\ No newline at end of file\n" }
        fromIndex += 1
        toIndex += 1
      case .delete:
        out += "-\(from[fromIndex])"
        if !from[fromIndex].hasSuffix("\n") { out += "\n\\ No newline at end of file\n" }
        fromIndex += 1
      case .insert:
        out += "+\(to[toIndex])"
        if !to[toIndex].hasSuffix("\n") { out += "\n\\ No newline at end of file\n" }
        toIndex += 1
      }
    }
    fromStart = fromIndex
    toStart = toIndex
    index = end
  }
  return out
}

/// Git's combined diff of `result` against two parents, here ours and
/// theirs: `diff --cc`, `@@@` hunks, and one column per parent holding `+`
/// (a line the parent lacks), `-` (a line only the parent has) or a space.
func combinedDiff(path: String, ours: String, theirs: String, result: String) throws -> String {
  let context = 3
  let lines = linesKeepingEnd(result)
  // For each parent: whether each result line is new to it, and the
  // parent's lines that are missing from the result, before each result line.
  var added = [
    [Bool](repeating: false, count: lines.count),
    [Bool](repeating: false, count: lines.count),
  ]
  var removed = [
    [[String]](repeating: [], count: lines.count + 1),
    [[String]](repeating: [], count: lines.count + 1),
  ]
  for (parent, text) in [ours, theirs].enumerated() {
    try Task.checkCancellation()
    let parentLines = linesKeepingEnd(text)
    let parentOps = try diffLines(from: parentLines, to: lines)
    var at = 0
    for op in parentOps {
      switch op {
      case .context: at += 1
      case .insert(let index):
        added[parent][index] = true
        at += 1
      case .delete(let index):
        removed[parent][at].append(parentLines[index])
      }
    }
  }
  // Rows: the two columns, then the text.
  var rows: [(cols: (Character, Character), text: String)] = []
  for at in 0 ... lines.count {
    for parent in 0 ..< 2 {
      for text in removed[parent][at] {
        rows.append((cols: parent == 0 ? ("-", " ") : (" ", "-"), text: text))
      }
    }
    if at < lines.count {
      rows.append(
        (cols: (added[0][at] ? "+" : " ", added[1][at] ? "+" : " "), text: lines[at]))
    }
  }
  var keep = [Bool](repeating: false, count: rows.count)
  for (index, row) in rows.enumerated() where row.cols != (" ", " ") {
    let from = max(0, index - context)
    let to = min(rows.count, index + context + 1)
    for window in from ..< to { keep[window] = true }
  }
  var out = "diff --cc \(path)\n"
  if !keep.contains(true) { return out }
  out += "--- a/\(path)\n+++ b/\(path)\n"
  var index = 0
  while index < rows.count {
    if !keep[index] {
      index += 1
      continue
    }
    let end = (index ..< rows.count).first(where: { !keep[$0] }) ?? rows.count
    let before = rows[..<index]
    let hunk = rows[index ..< end]
    func range(_ count: (((Character, Character), String)) -> Bool) -> String {
      let skipped = before.filter { count(($0.cols, $0.text)) }.count
      let length = hunk.filter { count(($0.cols, $0.text)) }.count
      return "\(length == 0 ? skipped : skipped + 1),\(length)"
    }
    // A parent's lines: the ones it lost (its own `-` rows) and the
    // result lines it has.
    let fromOurs = range { row in
      row.0.0 == "-" || (row.0.0 != "+" && !(row.0.0 == "-" || row.0.1 == "-"))
    }
    let fromTheirs = range { row in
      row.0.1 == "-" || (row.0.1 != "+" && !(row.0.0 == "-" || row.0.1 == "-"))
    }
    let toResult = range { row in !(row.0.0 == "-" || row.0.1 == "-") }
    out += "@@@ -\(fromOurs) -\(fromTheirs) +\(toResult) @@@\n"
    for row in hunk {
      out.append(row.cols.0)
      out.append(row.cols.1)
      out += row.text
      if !row.text.hasSuffix("\n") {
        out += "\n\\ No newline at end of file\n"
      }
    }
    index = end
  }
  return out
}

/// The sizes `entries` know, by blob id: what lets a prefetch cut its packs
/// by bytes and not only by count.
func knownSizes(_ entries: [ViewEntry]) -> [String: UInt64] {
  var sizes: [String: UInt64] = [:]
  for entry in entries {
    if let size = entry.size { sizes[entry.id] = size }
  }
  return sizes
}
