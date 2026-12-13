//! macOS replicated File Provider domain.
//!
//! One domain, "Cairn", holds every workspace as a folder at its top. Item
//! identifiers are `<workspace id>/<path>`; a workspace's folder is just its
//! id. Finder owns the visible CloudStorage hierarchy and materializes files
//! on demand. The extension reads metadata and blobs through the same
//! `Workspace` the daemon drives, and records user edits in the local
//! workspace shadow that `cairn status`, `sync`, and `push` use.
//!
//! Port of `client/src/file_provider.rs`, plus the projection contract
//! (`ProjectionDriver`) every OS's virtual-filesystem projection shares.

import CairnAPIExternalFramework
import Foundation

#if canImport(FileProvider)
  import Darwin
  // The framework's ObjC types predate Sendable annotations; its
  // completion-handler APIs are the concurrency boundary Rust called on
  // sync channels.
  @preconcurrency import FileProvider
  import UniformTypeIdentifiers
#endif

// MARK: - the projection contract every platform shares

/// A live system projection over a workspace — the handle the Rust
/// platform modules hand back as `Connection`: a FUSE session, a Cloud
/// Files sync-root connection, a File Provider domain registration.
/// Holding it keeps the projection serving; letting it go disconnects.
public protocol ProjectionConnection: Sendable {}

/// The one contract every platform projection drives, over `Workspace`
/// (the engine) and `Backing` (the on-disk shadow):
///
/// - `register` / `userVisibleRoot` / `unregister` prepare and release a
///   workspace's place on disk (a `WorkspacePlatform` verb);
/// - `connect` opens the live projection — Rust's
///   `platform::Connection::open(mount)`;
/// - `createPlaceholders` / `fillDirectory` / `updateFile` /
///   `isDehydrated` put entries on disk that materialize on demand;
/// - `changed` tells the system the workspace moved to a new base.
///
/// `WorkspacePlatform` is the engine-facing half (`Workspace` calls it
/// from mount/sync); `ProjectionDriver` adds the open side.
public protocol ProjectionDriver: WorkspacePlatform {
  /// The live session this driver serves.
  associatedtype Connection: ProjectionConnection

  /// Opens the projection over `workspace`; it serves until the returned
  /// connection is released.
  func connect(workspace: Workspace) async throws -> Connection
}

// MARK: - item identifiers (portable)

/// The system container identifiers File Provider hands the extension —
/// the ObjC constants' raw values are their own names. Kept as strings so
/// identifier parsing stays portable and testable.
public enum ProjectionContainer {
  /// `NSFileProviderRootContainerItemIdentifier`.
  public static let root = "NSFileProviderRootContainerItemIdentifier"
  /// `NSFileProviderWorkingSetContainerItemIdentifier`.
  public static let workingSet = "NSFileProviderWorkingSetContainerItemIdentifier"
  /// `NSFileProviderTrashContainerItemIdentifier`.
  public static let trash = "NSFileProviderTrashContainerItemIdentifier"
}

/// What a projection item identifier names — `file_provider.rs`'s
/// `Target`.
public enum ProjectionTarget: Equatable, Sendable {
  /// The top of the Cairn domain.
  case root
  /// The synthetic working set macOS asks the extension to enumerate.
  case workingSet
  /// Cairn keeps no trash; deleting removes.
  case trash
  /// A path in a workspace; the empty path is the workspace's folder.
  case item(workspace: String, path: String)
}

/// `<workspace id>/<path>`; a workspace's folder is just its id —
/// `file_provider.rs`'s `item_identifier`.
public func itemIdentifier(workspace: String, path: String) -> String {
  path.isEmpty ? workspace : "\(workspace)/\(path)"
}

/// `is_ascii_hexdigit` on a `Character`: `0-9`, `a-f`, `A-F` only —
/// `Character.isHexDigit` admits non-ASCII digits the Rust check refused.
private func isAsciiHexDigit(_ character: Character) -> Bool {
  character.isASCII
    && (("0" ... "9").contains(character) || ("a" ... "f").contains(character)
      || ("A" ... "F").contains(character))
}

/// `parse_identifier`: splits `<workspace id>/<path>` and validates the
/// shape the extension will serve.
public func parseItemIdentifier(_ value: String) throws -> ProjectionTarget {
  if value == ProjectionContainer.root { return .root }
  if value == ProjectionContainer.workingSet { return .workingSet }
  if value == ProjectionContainer.trash { return .trash }
  let workspace: String
  let path: String
  if let slash = value.firstIndex(of: "/") {
    workspace = String(value[value.startIndex ..< slash])
    path = String(value[value.index(after: slash)...])
  } else {
    (workspace, path) = (value, "")
  }
  guard workspace.count == 16,
    workspace.allSatisfy(isAsciiHexDigit),
    !value.hasSuffix("/"),
    path.isEmpty
      || !path.split(separator: "/", omittingEmptySubsequences: false)
        .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
  else {
    throw ClientError("invalid File Provider item identifier")
  }
  return .item(workspace: workspace, path: path)
}

/// `validate_filename`: a File Provider filename names one entry in one
/// folder — never a path or a dot.
public func validateFilename(_ filename: String) throws {
  if filename.isEmpty || filename == "." || filename == ".." || filename.contains("/") {
    throw ClientError("invalid File Provider filename")
  }
}

/// `path_is_writable`: inside the workspace's repository path.
public func pathIsWritable(prefix: String, path: String) -> Bool {
  prefix.isEmpty || path == prefix || path.hasPrefix("\(prefix)/")
}

/// `in_shared_domain`: a workspace lives in the shared domain when macOS
/// put its visible folder in the domain's folder under CloudStorage, not
/// directly in CloudStorage as the old one-domain-per-workspace layout had
/// it. A plain folder or FSKit workspace that merely sits inside another
/// cloud provider's folder is not Cairn's retired File Provider projection:
/// the record must also be the non-full folder projection with a separate
/// backing shadow.
public func inSharedDomain(_ state: WorkspaceState) -> Bool {
  // Plain folders keep their files at `root`, and FSKit volumes are the
  // replacement projection; neither is part of the retired provider merely
  // because the user put one inside another provider's CloudStorage folder.
  // The shared File Provider domain is the case with a separate backing
  // shadow (`files`) whose visible root macOS replaced.
  guard !state.full, state.projection == .folder, state.requestedRoot != nil,
    state.files != nil
  else { return false }
  return URL(fileURLWithPath: state.root, isDirectory: true)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .lastPathComponent == "CloudStorage"
}

// MARK: - projection items (portable)

/// `NSFileProviderContentPolicy` as raw values, so the projection model
/// stays portable. Set on a workspace's folder; everything in it inherits.
public enum ProjectionContentPolicy: Int, Sendable, Equatable {
  /// `NSFileProviderContentPolicyInherited`.
  case inherited = 0
  /// `NSFileProviderContentPolicyDownloadLazily`.
  case downloadLazily = 1
  /// `NSFileProviderContentPolicyDownloadLazilyAndEvictOnRemoteUpdate`.
  case lazilyEvicted = 2
  /// `NSFileProviderContentPolicyDownloadEagerlyAndKeepDownloaded`.
  case eagerlyKept = 3
}

/// A file or folder as a projection reports it — `file_provider.rs`'s
/// `ProviderItemIvars`, platform-neutral.
public struct ProjectionItem: Sendable, Equatable {
  public var contentPolicy: ProjectionContentPolicy
  public var identifier: String
  public var parentIdentifier: String
  public var filename: String
  public var isDirectory: Bool
  /// The blob/tree id the content version is built on; "" for folders and
  /// local items that carry none.
  public var contentId: String
  /// The workspace's base sequence — part of the metadata version.
  public var base: UInt64
  public var size: UInt64?
  public var isExecutable: Bool
  public var isWritable: Bool
  /// Whether the server already has this version (not a pending edit).
  public var isUploaded: Bool

  public init(
    contentPolicy: ProjectionContentPolicy, identifier: String,
    parentIdentifier: String, filename: String, isDirectory: Bool,
    contentId: String, base: UInt64, size: UInt64?, isExecutable: Bool,
    isWritable: Bool, isUploaded: Bool
  ) {
    self.contentPolicy = contentPolicy
    self.identifier = identifier
    self.parentIdentifier = parentIdentifier
    self.filename = filename
    self.isDirectory = isDirectory
    self.contentId = contentId
    self.base = base
    self.size = size
    self.isExecutable = isExecutable
    self.isWritable = isWritable
    self.isUploaded = isUploaded
  }

  /// `root_item`: the Cairn domain's own item.
  public static func root() -> ProjectionItem {
    ProjectionItem(
      contentPolicy: .inherited,
      identifier: ProjectionContainer.root,
      parentIdentifier: ProjectionContainer.root,
      filename: "Cairn",
      isDirectory: true, contentId: "", base: 0, size: nil,
      isExecutable: false, isWritable: false, isUploaded: true)
  }

  /// `workspace_item`: a workspace's folder at the domain's top. Its
  /// content policy is what `keep_downloaded` sets; keeping files
  /// downloaded changes every item's policy, so it ends the anchor.
  public static func workspace(_ state: WorkspaceState) -> ProjectionItem {
    var name = URL(fileURLWithPath: state.root, isDirectory: true).lastPathComponent
    if name.isEmpty { name = state.id }
    return ProjectionItem(
      contentPolicy: state.keepDownloaded ? .eagerlyKept : .lazilyEvicted,
      identifier: state.id,
      parentIdentifier: ProjectionContainer.root,
      filename: name,
      isDirectory: true, contentId: "", base: state.base, size: nil,
      isExecutable: false, isWritable: state.prefix.isEmpty, isUploaded: true)
  }

  /// `workspace_path_item`: a file or folder of a workspace. `size` is the
  /// fully resolved document size — `entry_size`'s listing lookup plus any
  /// caller-side hint already folded in.
  public static func pathItem(
    path: String, entry: ViewEntry, workspaceId: String, prefix: String,
    base: UInt64, size: UInt64?, uploaded: Bool
  ) -> ProjectionItem {
    ProjectionItem(
      contentPolicy: .inherited,
      identifier: itemIdentifier(workspace: workspaceId, path: path),
      parentIdentifier: itemIdentifier(workspace: workspaceId, path: parent(path)),
      filename: entry.name, isDirectory: entry.isDirectory, contentId: entry.id,
      base: base, size: size,
      isExecutable: entry.executable, isWritable: pathIsWritable(prefix: prefix, path: path),
      isUploaded: uploaded)
  }

  /// `item_version`'s content version: the content id for real items, the
  /// identifier's digest for id-less ones. The `:3` suffix makes files
  /// first materialized empty get fetched again.
  public var contentVersion: Data {
    let content = contentId.isEmpty ? hash(Array(identifier.utf8)) : "\(contentId):3"
    return Data(content.utf8)
  }

  /// `item_version`'s metadata version: a digest of everything the
  /// projection reports, so macOS refetches when any of it changes. The
  /// `\0` separators and `Some(...)`/`None` match the Rust format exactly.
  public var metadataVersion: Data {
    let sizeText = size.map { "Some(\($0))" } ?? "None"
    let fields = [
      "3",
      String(contentPolicy.rawValue),
      String(isWritable),
      String(base),
      identifier,
      parentIdentifier,
      filename,
      String(isDirectory),
      String(isExecutable),
      sizeText,
    ]
    return Data(hash(Array(fields.joined(separator: "\0").utf8)).utf8)
  }
}

// MARK: - sync anchors (portable)

/// `ANCHOR_FORMAT` — bumped when the anchor's shape changes; older anchors
/// expire instead of diffing wrongly.
public let projectionAnchorFormat = "v9:"

/// `anchor_value`: a stable digest of `base` plus every item's path, id
/// and flags, in path order — what changes enumeration compares.
public func projectionAnchorValue(base: UInt64, items: [String: ViewEntry]) -> String {
  var bytes: [UInt8] = []
  for (path, entry) in items.sorted(by: { $0.key < $1.key }) {
    bytes.append(contentsOf: path.utf8)
    bytes.append(0)
    bytes.append(contentsOf: entry.id.utf8)
    bytes.append(0)
    bytes.append(contentsOf: entry.kind.utf8)
    bytes.append(entry.executable ? 1 : 0)
    var size = (entry.size ?? UInt64.max).littleEndian
    withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
    bytes.append(0xff)
  }
  return "\(base):\(hash(bytes))"
}

/// `workspace_anchor`: the anchor plus `:keep` while files stay
/// downloaded — keeping files downloaded changes every item's policy, so
/// it ends the anchor.
public func workspaceAnchor(state: WorkspaceState, items: [String: ViewEntry]) -> String {
  let anchor = projectionAnchorValue(base: state.base, items: items)
  return state.keepDownloaded ? "\(anchor):keep" : anchor
}

/// `current_anchor`'s domain anchor: every workspace's anchor by id, one
/// anchor for the whole domain.
public func domainAnchor(_ parts: [(id: String, anchor: String)]) -> String {
  "\(projectionAnchorFormat)\(parts.map { "\($0.id)=\($0.anchor)" }.joined(separator: ";"))"
}

/// `changed_items`' parse of a previous anchor into `id → anchor`; `nil`
/// for an older format, which carries stale metadata — macOS enumerates
/// afresh.
public func parseDomainAnchor(_ string: String) -> [String: String]? {
  guard string.hasPrefix(projectionAnchorFormat) else { return nil }
  let rest = String(string.dropFirst(projectionAnchorFormat.count))
  var out: [String: String] = [:]
  for part in rest.split(separator: ";") {
    guard let equals = part.firstIndex(of: "=") else { continue }
    out[String(part[part.startIndex ..< equals])] = String(part[part.index(after: equals)...])
  }
  return out
}

// MARK: - enumeration planning (portable)

/// `enumerated_items`' page arithmetic: `[offset, end)` with at most 500
/// items a page.
public func projectionPageBounds(offset: Int, pageSize: Int) -> (start: Int, end: Int) {
  (offset, offset + min(pageSize, 500))
}

/// The next page's token — the decimal `end` — or `nil` when `end`
/// reached `total`.
public func projectionNextPage(end: Int, total: Int) -> Data? {
  end < total ? Data(String(end).utf8) : nil
}

/// The remote snapshot's direct children of `container`, sorted by path —
/// the entries `fill_dir` writes before ignored locals join the listing.
public func projectionRemoteChildren(
  entries: [String: ViewEntry], container: String
) -> [(path: String, entry: ViewEntry)] {
  entries
    .filter { parent($0.key) == container && !$0.key.isEmpty }
    .sorted { $0.key < $1.key }
    .map { (path: $0.key, entry: $0.value) }
}

/// `enumerated_items`' selection for a folder: remote children with their
/// uploaded flags, then locally ignored children the snapshot does not
/// know (still Finder items, so create/modify/delete stay consistent) —
/// sorted by path.
public func projectionContainerItems(
  remote: [(path: String, entry: ViewEntry)],
  pending: Set<String>,
  ignoredChildren: [(path: String, entry: ViewEntry)]
) -> [(path: String, entry: ViewEntry, uploaded: Bool)] {
  var selected = remote.map { (path: $0.path, entry: $0.entry, uploaded: !pending.contains($0.path)) }
  let known = Set(selected.map(\.path))
  for (path, entry) in ignoredChildren where !known.contains(path) {
    selected.append((path: path, entry: entry, uploaded: false))
  }
  selected.sort { $0.path < $1.path }
  return selected
}

/// One row of a WorkingSet enumeration, in order — `nil` path is the
/// workspace's own folder item.
public struct ProjectionListingRow: Sendable {
  public var state: WorkspaceState
  /// The entry's repository path; `nil` for the workspace folder row.
  public var path: String?
  public var entry: ViewEntry?
  /// `isUploaded` on the row's item (`false` for pending edits; `true` for
  /// the workspace folder).
  public var uploaded: Bool

  public init(state: WorkspaceState, path: String?, entry: ViewEntry?, uploaded: Bool) {
    self.state = state
    self.path = path
    self.entry = entry
    self.uploaded = uploaded
  }
}

/// `enumerated_items`' WorkingSet order: every workspace's folder
/// followed by its entries, sorted by path.
public func projectionWorkingSetRows(
  _ workspaces: [(state: WorkspaceState, entries: [String: ViewEntry], pending: Set<String>)]
) -> [ProjectionListingRow] {
  var rows: [ProjectionListingRow] = []
  for (state, entries, pending) in workspaces {
    rows.append(ProjectionListingRow(state: state, path: nil, entry: nil, uploaded: true))
    for (path, entry) in entries.sorted(by: { $0.key < $1.key }) {
      rows.append(
        ProjectionListingRow(
          state: state, path: path, entry: entry, uploaded: !pending.contains(path)))
    }
  }
  return rows
}

/// One workspace's contribution to a sync-anchor comparison.
public struct ProjectionWorkspaceItems: Sendable {
  public var state: WorkspaceState
  public var items: [String: ViewEntry]
  public var pending: Set<String>
  /// `workspaceAnchor(state:items:)` already computed.
  public var anchor: String

  public init(
    state: WorkspaceState, items: [String: ViewEntry], pending: Set<String>, anchor: String
  ) {
    self.state = state
    self.items = items
    self.pending = pending
    self.anchor = anchor
  }
}

/// `changed_items`: what the working set's anchor diff reports — updated
/// items, deleted identifiers, and the new anchor.
///
/// `oldItems` resolves a workspace's file list (path → entry) at its
/// previous base; `itemSize` resolves an item's document size
/// (`entry_size`). An unknown workspace, an old-format anchor or a stale
/// base throws "sync anchor expired" so macOS enumerates afresh.
public func projectionChangedItems(
  workspaces: [ProjectionWorkspaceItems],
  previousAnchor: String,
  oldItems: (WorkspaceState, UInt64) async throws -> [String: ViewEntry],
  itemSize: (WorkspaceState, String, ViewEntry) async -> UInt64?
) async throws -> (updated: [ProjectionItem], deleted: [String], anchor: String) {
  let current = domainAnchor(workspaces.map { (id: $0.state.id, anchor: $0.anchor) })
  if previousAnchor == current {
    return ([], [], current)
  }
  guard let previous = parseDomainAnchor(previousAnchor),
    previous.count == workspaces.count,
    workspaces.allSatisfy({ previous[$0.state.id] != nil })
  else {
    throw ClientError("sync anchor expired")
  }
  var updated: [ProjectionItem] = []
  var deleted: [String] = []
  for workspace in workspaces {
    let state = workspace.state
    guard let before = previous[state.id], before != workspace.anchor else { continue }
    updated.append(.workspace(state))
    let previousBase = before.split(separator: ":").first.flatMap { UInt64($0) } ?? 0
    // Only the base's items can be diffed; local items that went away are
    // known to macOS alone, so it enumerates afresh.
    if previousBase == state.base {
      throw ClientError("sync anchor expired")
    }
    let old: [String: ViewEntry] =
      previousBase == 0 ? [:] : try await oldItems(state, previousBase)
    for (path, entry) in workspace.items.sorted(by: { $0.key < $1.key }) {
      if old[path] != entry {
        updated.append(
          .pathItem(
            path: path, entry: entry, workspaceId: state.id, prefix: state.prefix,
            base: state.base, size: await itemSize(state, path, entry),
            uploaded: !workspace.pending.contains(path)))
      }
    }
    deleted.append(
      contentsOf: old.keys.sorted()
        .filter { workspace.items[$0] == nil }
        .map { itemIdentifier(workspace: state.id, path: $0) })
  }
  return (updated, deleted, current)
}

// MARK: - provider errors (portable classification)

/// `provider_error`'s message classification — which `NSFileProviderError`
/// a failure text maps to.
public enum ProjectionErrorKind: Sendable, Equatable {
  case syncAnchorExpired
  case noSuchItem
  case filenameCollision
  case directoryNotEmpty
  case notAuthenticated
  case serverUnreachable
  case cannotSynchronize
}

/// `provider_error`: classify the lowercased message.
public func projectionErrorKind(of message: String) -> ProjectionErrorKind {
  let lower = message.lowercased()
  if lower.contains("sync anchor expired") {
    return .syncAnchorExpired
  } else if lower.contains("no such") || lower.contains("not found") {
    return .noSuchItem
  } else if lower.contains("already exists") || lower.contains("collision") {
    return .filenameCollision
  } else if lower.contains("directory not empty") {
    return .directoryNotEmpty
  } else if lower.contains("not signed in") || lower.contains("token") {
    return .notAuthenticated
  } else if lower.contains("server") || lower.contains("network") || lower.contains("timeout")
    || lower.contains("connect")
  {
    return .serverUnreachable
  } else {
    return .cannotSynchronize
  }
}

#if canImport(FileProvider)

  // MARK: - NSError bridging

  /// `provider_error`: a failure as an `NSFileProviderErrorDomain` NSError.
  private func providerNSError(_ message: String) -> NSError {
    let code: NSFileProviderError.Code
    switch projectionErrorKind(of: message) {
    case .syncAnchorExpired: code = .syncAnchorExpired
    case .noSuchItem: code = .noSuchItem
    case .filenameCollision: code = .filenameCollision
    case .directoryNotEmpty: code = .directoryNotEmpty
    case .notAuthenticated: code = .notAuthenticated
    case .serverUnreachable: code = .serverUnreachable
    case .cannotSynchronize: code = .cannotSynchronize
    }
    return NSError(domain: NSFileProviderErrorDomain, code: code.rawValue)
  }

  /// `path_from_url`.
  private func pathFromURL(_ url: URL) throws -> String {
    let path = url.path(percentEncoded: false)
    guard !path.isEmpty else {
      throw ClientError("File Provider supplied a URL without a path")
    }
    return path
  }

  /// A deadline the File Provider daemon calls kept on sync channels —
  /// the manager answers through `withProviderTimeout` instead.
  private struct ProviderTimeout: Error, Sendable {
    var message: String
  }

  /// `operation` with a hard upper bound on the wait; throws
  /// `ProviderTimeout` carrying `message` when the deadline wins. The
  /// manager's XPC calls do not answer cancellation, so this is not a task
  /// group race — one of those waits for the loser before it can return,
  /// which hangs the caller exactly when the manager never answers, the
  /// one case the deadline exists for. `withinBoundedWait` drops the
  /// loser instead.
  private func withProviderTimeout<T: Sendable>(
    _ message: String, seconds: TimeInterval,
    _ operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    try await withinBoundedWait(
      .nanoseconds(Int64((seconds * 1_000_000_000).rounded())),
      timeout: ProviderTimeout(message: message), operation)
  }

  /// `Path::strip_prefix` for a `files_root` subtree.
  private func relativePath(root: URL, url: URL) -> String? {
    let rootPath = root.path(percentEncoded: false)
    let path = url.path(percentEncoded: false)
    if path == rootPath { return "" }
    guard path.hasPrefix(rootPath + "/") else { return nil }
    return String(path.dropFirst(rootPath.count + 1))
  }

  /// `Meta.st_flags`, `nil` when the file cannot be looked at —
  /// `SF_DATALESS` checks against it.
  private func statusFlags(_ url: URL) -> UInt32 {
    var info = stat()
    guard
      url.path(percentEncoded: false).withCString({
        Darwin.fstatat(AT_FDCWD, $0, &info, AT_SYMLINK_NOFOLLOW)
      }) == 0
    else { return 0 }
    return info.st_flags
  }

  /// `free_bytes`: bytes available to unprivileged writers on the volume
  /// holding `path`.
  private func freeBytes(_ url: URL) throws -> UInt64 {
    var stats = statvfs()
    let result = url.path(percentEncoded: false).withCString { statvfs($0, &stats) }
    guard result == 0 else {
      throw posixFailure("read free space of", path: url)
    }
    let (product, overflow) = UInt64(stats.f_bavail).multipliedReportingOverflow(
      by: UInt64(stats.f_frsize))
    return overflow ? .max : product
  }

  // MARK: - the Cairn domain

  /// Persisted cleanup failure state for the machine-wide domains. The
  /// provider service can stay unavailable across many daemon starts;
  /// trying it at every start both delays restore by the provider timeout
  /// and fills the log, while a bounded backoff still notices its recovery.
  struct FileProviderCleanupBackoff: Codable, Sendable {
    var failures: Int
    var retryAfter: Double
  }

  /// `file_provider::Registration`, split in two by the platform contract:
  /// `register` answers `files` (the backing shadow's folder) and
  /// `userVisibleRoot` answers `root` (the CloudStorage URL macOS chose).
  public struct FileProviderProjection: ProjectionDriver {
    public typealias Connection = FileProviderConnection

    /// `DOMAIN_ID` — one shared domain holds every workspace.
    public static let domainIdentifier = "cairn"

    private static let firstCleanupBackoff = 300.0
    private static let longestCleanupBackoff = 6 * 60 * 60.0
    private static let cleanupBackoffDoublings = 7

    /// Whether a failing cleanup is before its next retry. A state farther
    /// in the future than the longest backoff is corrupt, not a reason to
    /// suppress cleanup for that long.
    static func shouldSkipCleanup(prior: FileProviderCleanupBackoff?, now: Double) -> Bool {
      guard let prior, prior.retryAfter > now else { return false }
      return prior.retryAfter - now <= longestCleanupBackoff
    }

    /// The next cleanup failure state: retrying later after every
    /// consecutive failure, bounded so recovery is still noticed.
    static func cleanupBackoff(
      after prior: FileProviderCleanupBackoff?, now: Double
    ) -> FileProviderCleanupBackoff {
      let failures = (prior?.failures ?? 0) + 1
      let doubling = min(max(failures - 1, 0), cleanupBackoffDoublings)
      return FileProviderCleanupBackoff(
        failures: failures,
        retryAfter: now + min(
          firstCleanupBackoff * pow(2.0, Double(doubling)), longestCleanupBackoff))
    }

    /// `SF_DATALESS`: the file's contents are not on disk, only its
    /// metadata.
    private static let datalessFlag: UInt32 = 0x4000_0000

    /// `KEEP_DOWNLOADED_RESERVE`: the last free space on the system volume
    /// that keeping files downloaded may never consume.
    private static let keepDownloadedReserve: UInt64 = 2 * 1024 * 1024 * 1024

    /// Where workspaces' `.kten` state files live (the shared app-group
    /// home in the extension, like the daemon).
    public let store: LocalStore

    /// The shadow-tree verbs are the backing folder's — Rust's
    /// `pub use backing::{create_placeholders, fill_dir, is_dehydrated, update_file}`.
    private let shadow: BackingPlatform

    public init(store: LocalStore = LocalStore()) {
      self.store = store
      shadow = BackingPlatform(store: store)
    }

    /// `shared_domain`.
    static func sharedDomain() -> NSFileProviderDomain {
      NSFileProviderDomain(
        identifier: NSFileProviderDomainIdentifier(domainIdentifier),
        displayName: "Cairn")
    }

    /// `registered_domains` — the raw identifier/displayName pairs come
    /// back over the task boundary (the framework's domain object is not
    /// `Sendable`) and are rebuilt here.
    private func registeredDomains() async throws -> [NSFileProviderDomain] {
      do {
        let listed = try await withProviderTimeout(
          "timed out while listing Cairn File Provider domains", seconds: 30
        ) {
          try await NSFileProviderManager.domains().map {
            (identifier: $0.identifier.rawValue, displayName: $0.displayName)
          }
        }
        return listed.map {
          NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier($0.identifier),
            displayName: $0.displayName)
        }
      } catch let timeout as ProviderTimeout {
        throw ClientError(timeout.message)
      } catch {
        throw ClientError("list Cairn File Provider domains", underlying: error)
      }
    }

    /// `add_domain`.
    private func addDomain(_ domain: NSFileProviderDomain) async throws {
      let identifier = domain.identifier.rawValue
      let displayName = domain.displayName
      do {
        _ = try await withProviderTimeout(
          "timed out while registering the Cairn File Provider domain", seconds: 30
        ) {
          try await NSFileProviderManager.add(
            NSFileProviderDomain(
              identifier: NSFileProviderDomainIdentifier(identifier),
              displayName: displayName))
        }
      } catch let timeout as ProviderTimeout {
        throw ClientError(timeout.message)
      } catch {
        let failure = error as NSError
        throw ClientError(
          "register Cairn File Provider domain",
          underlying: ClientError(
            "\(failure.localizedDescription) (\(failure.domain):\(failure.code))"))
      }
    }

    /// `remove_legacy_domain`: the old one-domain-per-workspace domain
    /// goes, keeping unsynced edits.
    private func removeLegacyDomain(_ domain: NSFileProviderDomain) async throws {
      let identifier = domain.identifier.rawValue
      do {
        _ = try await withProviderTimeout(
          "timed out while removing an old Cairn File Provider domain", seconds: 30
        ) {
          try await NSFileProviderManager.remove(
            NSFileProviderDomain(
              identifier: NSFileProviderDomainIdentifier(identifier),
              displayName: ""),
            mode: .preserveDirtyUserData)
        }
      } catch let timeout as ProviderTimeout {
        throw ClientError(timeout.message)
      } catch {
        throw ClientError("remove old Cairn File Provider domain", underlying: error)
      }
    }

    /// `remove_domain`.
    private func removeDomain(_ domain: NSFileProviderDomain) async throws {
      guard NSFileProviderManager(for: domain) != nil else { return }
      let identifier = domain.identifier.rawValue
      do {
        _ = try await withProviderTimeout(
          "timed out while removing the Cairn File Provider domain", seconds: 30
        ) {
          try await NSFileProviderManager.remove(
            NSFileProviderDomain(
              identifier: NSFileProviderDomainIdentifier(identifier),
              displayName: ""))
        }
      } catch let timeout as ProviderTimeout {
        throw ClientError(timeout.message)
      } catch {
        throw ClientError("remove Cairn File Provider domain", underlying: error)
      }
    }

    /// `visible_root`: the domain's user-visible URL — macOS places it
    /// below `~/Library/CloudStorage`.
    private func visibleRoot(_ domain: NSFileProviderDomain) async throws -> URL {
      guard NSFileProviderManager(for: domain) != nil else {
        throw ClientError("Cairn File Provider domain is not registered")
      }
      let identifier = domain.identifier.rawValue
      do {
        return try await withProviderTimeout(
          "timed out while locating the Cairn File Provider domain", seconds: 30
        ) {
          guard
            let manager = NSFileProviderManager(
              for: NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(identifier),
                displayName: ""))
          else {
            throw ClientError("Cairn File Provider domain is not registered")
          }
          return try await manager.getUserVisibleURL(for: .rootContainer)
        }
      } catch let timeout as ProviderTimeout {
        throw ClientError(timeout.message)
      } catch {
        throw ClientError("locate Cairn File Provider domain", underlying: error)
      }
    }

    /// `workspace_root`: a folder of the Cairn domain named after the
    /// folder the workspace was mounted at, with its id added when another
    /// has that name.
    private func workspaceRoot(requested: URL, id workspaceId: String) async throws -> URL {
      let top = try await visibleRoot(Self.sharedDomain())
      let states = store.loadWorkspaces()
      if let own = states.first(where: { $0.id == workspaceId && inSharedDomain($0) }) {
        let name = URL(fileURLWithPath: own.root, isDirectory: true).lastPathComponent
        if !name.isEmpty {
          return top.appendingPathComponent(name, isDirectory: true)
        }
      }
      var leaf = requested.lastPathComponent
      if leaf.isEmpty { leaf = "Workspace" }
      let taken = states.contains { state in
        state.id != workspaceId && inSharedDomain(state)
          && URL(fileURLWithPath: state.root, isDirectory: true).lastPathComponent == leaf
      }
      return taken
        ? top.appendingPathComponent(
          "\(leaf) (\(String(workspaceId.prefix(min(8, workspaceId.count)))))",
          isDirectory: true)
        : top.appendingPathComponent(leaf, isDirectory: true)
    }

    /// `file_provider::register`.
    public func register(root: URL, id workspaceId: String) async throws -> URL? {
      guard let sharedHome = ClientConfig.appGroupHome() else {
        throw ClientError(
          "Cairn's signed App Group container is unavailable; install the bundled macOS app or use `cairn mount --dangerous-full-download`")
      }
      guard
        ClientConfig.home().path(percentEncoded: false)
          == sharedHome.path(percentEncoded: false)
      else {
        throw ClientError(
          "macOS File Provider requires Cairn's shared app-group home; use `cairn mount --dangerous-full-download` with CAIRN_HOME set")
      }
      let files = try registerBacking(store: store, id: workspaceId)
      let domains = try await registeredDomains()
      // Workspaces used to get a domain each; theirs goes, keeping
      // unsynced edits.
      if let old = domains.first(where: { $0.identifier.rawValue == workspaceId }) {
        try await removeLegacyDomain(old)
      }
      if !domains.contains(where: { $0.identifier.rawValue == Self.domainIdentifier }) {
        try await addDomain(Self.sharedDomain())
      }
      await signalWorkingSet()
      return files
    }

    /// `file_provider::unregister`: the workspace's state file must
    /// already be gone, so the folder disappears.
    public func unregister(root: URL, id workspaceId: String, files: URL?) async throws {
      let others = store.loadWorkspaces().contains {
        $0.id != workspaceId && inSharedDomain($0)
      }
      if others {
        await signalWorkingSet()
      } else {
        try await removeDomain(Self.sharedDomain())
      }
      try releaseBacking(root: root, files: files)
    }

    /// Every Cairn domain the system still has registered — the shared
    /// one and the legacy one-per-workspace kind — gone. One domain the
    /// system refuses must not strand the rest.
    private func removeRegisteredDomains() async throws {
      var failures: [String] = []
      for domain in try await registeredDomains() {
        do {
          if domain.identifier.rawValue == Self.domainIdentifier {
            try await removeDomain(domain)
          } else {
            try await removeLegacyDomain(domain)
          }
        } catch {
          failures.append("\(domain.identifier.rawValue): \(error)")
        }
      }
      if let failure = failures.first {
        throw ClientError(
          failures.count == 1
            ? failure
            : "\(failure) (and \(failures.count - 1) more File Provider domains)")
      }
    }

    /// Every Cairn domain the system still has registered gone. The file
    /// provider is disabled: the daemon removes these after releasing each
    /// workspace's materialized files to a real folder. Failure backs off:
    /// the domains are the user's one set, so a provider service that is
    /// unavailable does not need a fresh removal attempt (and its timeout)
    /// on every daemon start.
    public func removeAllDomains() async throws {
      let backoffFile = store.home.appendingPathComponent("file-provider-cleanup.kten")
      let prior: FileProviderCleanupBackoff? = store.load(
        FileProviderCleanupBackoff.self, from: backoffFile)
      let now = Date().timeIntervalSince1970
      if Self.shouldSkipCleanup(prior: prior, now: now) { return }
      do {
        try await removeRegisteredDomains()
        if prior != nil {
          do {
            try FileManager.default.removeItem(at: backoffFile)
          } catch {
            noteFailure("clear File Provider cleanup backoff", error)
          }
        }
      } catch {
        do {
          try store.save(Self.cleanupBackoff(after: prior, now: now), to: backoffFile)
        } catch {
          noteFailure("save File Provider cleanup backoff", error)
        }
        throw error
      }
    }

    /// `file_provider::user_visible_root`.
    public func userVisibleRoot(root: URL, id workspaceId: String) async throws -> URL {
      try await workspaceRoot(requested: root, id: workspaceId)
    }

    /// `platform::Connection::open`: the extension opens its own `Mount`s
    /// on the same app-group state; the daemon only checks this workspace
    /// sits where the domain put it.
    public func connect(workspace: Workspace) async throws -> FileProviderConnection {
      let state = await workspace.state()
      let top = try await visibleRoot(Self.sharedDomain())
      let parent = URL(fileURLWithPath: state.root, isDirectory: true)
        .deletingLastPathComponent()
      guard
        parent.standardizedFileURL.path(percentEncoded: false)
          == top.standardizedFileURL.path(percentEncoded: false)
      else {
        throw ClientError(
          "Cairn workspace \(state.id) is not in the Cairn File Provider folder")
      }
      return FileProviderConnection()
    }

    /// `platform::changed` → `signal_working_set`: changes are published
    /// from the synthetic working set, as required for replicated
    /// providers.
    public func changed(workspace: Workspace) async {
      await signalWorkingSet()
    }

    public func createPlaceholders(in directory: URL, entries: [ViewEntry]) async throws {
      try await shadow.createPlaceholders(in: directory, entries: entries)
    }

    public func fillDirectory(_ directory: URL, entries: [ViewEntry]) async throws {
      try await shadow.fillDirectory(directory, entries: entries)
    }

    public func updateFile(
      at file: URL, path: String, entry: ViewEntry,
      fetch: @Sendable () async throws -> Data
    ) async throws {
      try await shadow.updateFile(at: file, path: path, entry: entry, fetch: fetch)
    }

    public func isDehydrated(file: URL, metadata: FileStat) -> Bool {
      shadow.isDehydrated(file: file, metadata: metadata)
    }

    /// `signal_working_set`. Errors are reported, not thrown — the call is
    /// advisory and the daemon stays up without a registered domain.
    public func signalWorkingSet() async {
      guard let manager = NSFileProviderManager(for: Self.sharedDomain()) else {
        FileHandle.standardError.write(
          Data(
            "cairnd: could not signal File Provider changes: the Cairn domain is not registered\n"
              .utf8))
        return
      }
      do {
        try await withProviderTimeout(
          "timed out while signalling Cairn File Provider changes", seconds: 20
        ) {
          try await manager.signalEnumerator(for: .workingSet)
        }
      } catch let timeout as ProviderTimeout {
        FileHandle.standardError.write(
          Data("cairnd: File Provider refresh failed: \(timeout.message)\n".utf8))
      } catch {
        FileHandle.standardError.write(
          Data("cairnd: File Provider refresh failed: \((error as NSError).localizedDescription)\n".utf8))
      }
    }

    /// `request_download_for_path`: ask macOS to actually materialize a
    /// file. The content policy alone is not sufficient: File Provider can
    /// retain dataless files indefinitely without an explicit request.
    /// Completion acknowledges scheduling, not that the contents arrived.
    public func requestDownload(workspaceId: String, path: String) async throws {
      let domainIdentifier = Self.sharedDomain().identifier.rawValue
      guard
        NSFileProviderManager(
          for: NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(domainIdentifier),
            displayName: "")) != nil
      else {
        throw ClientError("Cairn File Provider domain is not registered")
      }
      let identifier = itemIdentifier(workspace: workspaceId, path: path)
      do {
        _ = try await withProviderTimeout(
          "timed out requesting File Provider download of \(path)", seconds: 20
        ) {
          guard
            let manager = NSFileProviderManager(
              for: NSFileProviderDomain(
                identifier: NSFileProviderDomainIdentifier(domainIdentifier),
                displayName: ""))
          else {
            throw ClientError("Cairn File Provider domain is not registered")
          }
          try await manager.requestDownloadForItem(
            withIdentifier: NSFileProviderItemIdentifier(identifier),
            requestedRange: NSRange(location: Int(bitPattern: UInt.max), length: 0))
        }
      } catch let timeout as ProviderTimeout {
        throw ClientError(timeout.message)
      } catch {
        throw ClientError("request File Provider download of \(path)", underlying: error)
      }
    }

    /// `schedule_keep_downloaded`: requests a download of every dataless
    /// file in a keep-downloaded workspace, in the background. It rescans
    /// on every call, stops when the workspace is unpinned, and stops —
    /// logging why — at the first refused request or when free disk space
    /// nears the reserve, rather than queueing thousands of downloads into
    /// a provider that is not answering.
    public func scheduleKeepDownloaded(workspace: Workspace) {
      Task {
        do {
          try await requestDatalessDownloads(workspace: workspace)
        } catch {
          let root = await workspace.root().path(percentEncoded: false)
          FileHandle.standardError.write(
            Data("cairnd: keeping \(root) downloaded: \(error)\n".utf8))
        }
      }
    }

    /// `request_dataless_downloads`.
    private func requestDatalessDownloads(workspace: Workspace) async throws {
      let snapshot = try await workspace.providerSnapshot()
      for (path, entry) in snapshot.sorted(by: { $0.key < $1.key }) {
        if entry.isDirectory { continue }
        let state = await workspace.state()
        guard state.keepDownloaded else { return }
        let visible = diskPath(state.rootURL, path)
        let metadata: FileStat
        do {
          guard let found = try FileStat.lookup(visible) else { continue }
          metadata = found
        } catch {
          continue
        }
        guard metadata.isFile, statusFlags(visible) & Self.datalessFlag != 0 else {
          continue
        }
        guard try freeBytes(state.rootURL) >= Self.keepDownloadedReserve else {
          throw ClientError("stopped: less than 2 GiB of disk space would be left")
        }
        try await requestDownload(workspaceId: state.id, path: path)
      }
    }

    /// `unmount_legacy_nfs`: old macOS workspace state used a loopback NFS
    /// mount at the requested root. During reconnection, unmount only that
    /// exact Cairn-owned mount before switching the workspace to its File
    /// Provider URL. Both mount-table inspection and unmount are bounded:
    /// an NFS mount is exactly the kind whose kernel wait must not become
    /// the daemon's.
    public func unmountLegacyNfs(root: URL) async throws {
      let mounts = try await runBoundedProcess("/sbin/mount", [], limit: .seconds(10))
      guard mounts.status == 0 else {
        throw ClientError(
          "could not inspect mounts before migrating \(root.path(percentEncoded: false))",
          underlying: boundedProcessFailure(mounts))
      }
      let expected = root.standardizedFileURL.resolvingSymlinksInPath().path(
        percentEncoded: false)
      let text = String(decoding: mounts.stdout, as: UTF8.self)
      let isCairnNfs = text.split(separator: "\n").contains { line in
        guard let mountedRange = line.range(of: " on "),
          let optionsRange = line.range(of: " (", options: .backwards),
          let closeRange = line.range(of: ")", options: .backwards)
        else { return false }
        let source = line[line.startIndex ..< mountedRange.lowerBound]
        let path = line[mountedRange.upperBound ..< optionsRange.lowerBound]
        let options = line[optionsRange.upperBound ..< closeRange.lowerBound]
        return source.hasPrefix("127.0.0.1:") && options.hasPrefix("nfs")
          && path.replacingOccurrences(of: "\\040", with: " ") == expected
      }
      guard isCairnNfs else { return }
      let unmounted = try await runBoundedProcess(
        "/sbin/umount", [root.path(percentEncoded: false)], limit: .seconds(10))
      guard unmounted.status == 0 else {
        throw ClientError(
          "could not unmount old Cairn NFS workspace at \(root.path(percentEncoded: false)); close files using it and retry",
          underlying: boundedProcessFailure(unmounted))
      }
    }
  }

  /// `platform::Connection` on macOS: a marker — File Provider runs
  /// independently under macOS, in the extension process. The daemon keeps
  /// its `Workspace` for Cairn commands while the extension opens its own
  /// on the same app-group state.
  public struct FileProviderConnection: ProjectionConnection {
    public init() {}
  }

  // MARK: - extension-side state

  /// `ProviderSnapshot`: one workspace's item map plus the paths with
  /// local edits not pushed yet.
  struct ProviderSnapshot: Sendable {
    var entries: [String: ViewEntry]
    var pending: Set<String>
  }

  /// `FileEnumeratorIvars.snapshots` — building a snapshot scans the
  /// workspace; macOS asks for one per page and per anchor, so they share
  /// it briefly. By workspace id, two seconds.
  actor ProviderSnapshotCache {
    private var snapshots: [String: (taken: ContinuousClock.Instant, snapshot: ProviderSnapshot)] =
      [:]

    func recent(workspace: Workspace) async throws -> ProviderSnapshot {
      let state = await workspace.state()
      if let cached = snapshots[state.id],
        cached.taken.duration(to: .now) < .seconds(2)
      {
        return cached.snapshot
      }
      let (entries, pending) = try await workspace.providerSnapshotWithPending()
      let snapshot = ProviderSnapshot(entries: entries, pending: pending)
      snapshots[state.id] = (.now, snapshot)
      return snapshot
    }
  }

  /// `Mounts` — the extension's `Workspace`s, one per workspace, kept so
  /// their caches last.
  actor ProviderWorkspaceCache {
    private var workspaces: [String: Workspace] = [:]
    private let store: LocalStore
    /// The shadow-tree verbs are the backing folder's.
    private let platform: BackingPlatform

    init(store: LocalStore = LocalStore(home: ClientConfig.home())) {
      self.store = store
      platform = BackingPlatform(store: store)
    }

    /// `mounts.get`: the cached `Mount` for a workspace id.
    func get(_ workspaceId: String) async throws -> Workspace {
      if let cached = workspaces[workspaceId] { return cached }
      let workspace = try await open(workspaceId)
      workspaces[workspaceId] = workspace
      return workspace
    }

    /// `mounts.all`: every workspace in the domain, by id.
    func all() async -> [Workspace] {
      let ids = store.loadWorkspaces().filter(inSharedDomain).map(\.id).sorted()
      workspaces = workspaces.filter { ids.contains($0.key) }
      var out: [Workspace] = []
      for workspaceId in ids {
        // `.ok()` in Rust: a workspace that will not open serves nothing.
        do {
          out.append(try await get(workspaceId))
        } catch {
          continue
        }
      }
      return out
    }

    /// `mount_for_id`.
    private func open(_ workspaceId: String) async throws -> Workspace {
      guard
        let state = store.loadWorkspaces().first(where: {
          $0.id == workspaceId && inSharedDomain($0)
        })
      else {
        throw ClientError(
          "Cairn workspace \(workspaceId) is not available in the shared app-group store")
      }
      let api = try Control.machineApi()
      return Workspace(
        api: api, cache: BlobCache(), state: state, platform: platform,
        store: store)
    }
  }

  // MARK: - items and edits in the backing shadow

  /// `entry_size`: a file's size, from its folder's listing when the file
  /// list has none. File Provider truncates a fetched file to the size its
  /// listing reported.
  func projectionEntrySize(workspace: Workspace, path: String, entry: ViewEntry) async
    -> UInt64?
  {
    if entry.size != nil || entry.isDirectory { return entry.size }
    let listing: [ViewEntry]
    do {
      // Bounded: the extension answers the kernel, so a server that never
      // answers must not hang the lookup without a bound.
      listing = try await withinBoundedWait(
        MountNetworkTimeouts().listing,
        timeout: FileSystemFailure(ETIMEDOUT, "the server did not answer in time")
      ) {
        try await workspace.listing(parent(path))
      }
    } catch {
      // `.ok()?` in Rust — no listing, no size.
      return nil
    }
    return listing.first(where: { $0.name == entry.name && $0.id == entry.id })?.size
  }

  /// `ensure_workspace_path`: nothing changes the workspace's root or
  /// anything outside its repository path.
  private func ensureWorkspacePath(_ workspace: Workspace, _ path: String) async throws {
    if path.isEmpty {
      throw ClientError("the Cairn workspace root cannot be changed")
    }
    let prefix = await workspace.state().prefix
    if !prefix.isEmpty && path != prefix && !path.hasPrefix("\(prefix)/") {
      throw ClientError("item is outside this Cairn workspace")
    }
  }

  /// `local_item_path`: the item's place in the backing shadow.
  private func localItemPath(_ workspace: Workspace, _ path: String) async -> URL {
    diskPath(await workspace.state().filesRootURL, path)
  }

  /// `write_local_file`: clone File Provider's edit into the shadow so the
  /// next `cairn status`/`push` sees it.
  private func writeLocalFile(_ workspace: Workspace, _ path: String, contents: URL)
    async throws
  {
    try await ensureWorkspacePath(workspace, path)
    let state = await workspace.state()
    let target = diskPath(state.filesRootURL, path)
    let parentDirectory = target.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(
        at: parentDirectory, withIntermediateDirectories: true)
    } catch {
      throw posixFailure("create", path: parentDirectory)
    }
    do {
      try replaceWithClone(source: contents, destination: target)
    } catch {
      throw ClientError(
        "clone File Provider edit to \(target.path(percentEncoded: false))",
        underlying: error)
    }
    if let dir = relativePath(root: state.filesRootURL, url: parentDirectory) {
      removeXattr(parentDirectory, BackingAttributes.unfilled)
      try await workspace.markProviderPath(dir, includeSelf: true)
    }
  }

  /// `create_local_folder`.
  private func createLocalFolder(_ workspace: Workspace, _ path: String) async throws {
    try await ensureWorkspacePath(workspace, path)
    let target = await localItemPath(workspace, path)
    do {
      try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    } catch {
      throw posixFailure("create", path: target)
    }
    try await workspace.markProviderPath(path, includeSelf: true)
  }

  /// `rename_local_item`.
  private func renameLocalItem(
    _ workspace: Workspace, oldPath: String, newPath: String
  ) async throws {
    try await ensureWorkspacePath(workspace, oldPath)
    try await ensureWorkspacePath(workspace, newPath)
    if oldPath == newPath { return }
    let from = await localItemPath(workspace, oldPath)
    let to = await localItemPath(workspace, newPath)
    if (try FileStat.lookupFollowing(from))?.isDirectory == true {
      throw ClientError("moving Cairn workspace folders is not supported yet")
    }
    if pathExistsOnDisk(to) {
      throw ClientError("an item already exists at \(newPath)")
    }
    if try await workspace.providerSnapshot()[newPath] != nil {
      throw ClientError("an item already exists at \(newPath)")
    }
    // A remote placeholder's contents know themselves by blob id, not by
    // path: a rename that moved the sparse file would keep pointing at the
    // old blob, so materialize the new contents instead.
    var remotePlaceholder: (contents: Data, executable: Bool)?
    if let metadata = try FileStat.lookupFollowing(from), isPlaceholder(from, metadata) {
      guard let entry = try await workspace.providerSnapshot()[oldPath] else {
        throw ClientError("no such Cairn item: \(oldPath)")
      }
      remotePlaceholder = (try await workspace.providerContent(oldPath), entry.executable)
    }
    let toParent = to.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(at: toParent, withIntermediateDirectories: true)
    } catch {
      throw posixFailure("create", path: toParent)
    }
    if posixRename(from.path(percentEncoded: false), to.path(percentEncoded: false)) != 0 {
      throw ClientError(
        "move \(from.path(percentEncoded: false)) to \(to.path(percentEncoded: false))",
        underlying: posixError())
    }
    if let (contents, executable) = remotePlaceholder {
      try FileManager.default.removeItem(at: to)
      do {
        try contents.write(to: to)
      } catch {
        throw ClientError(
          "materialize renamed file \(to.path(percentEncoded: false))", underlying: error)
      }
      if chmod(to.path(percentEncoded: false), mode_t(executable ? 0o755 : 0o644)) != 0 {
        throw posixFailure("set mode of", path: to)
      }
    }
    try await workspace.markProviderPath(parent(oldPath), includeSelf: true)
    try await workspace.markProviderPath(parent(newPath), includeSelf: true)
  }

  // MARK: - the extension's shared context (`ProviderIvars`)

  /// What a `Provider` instance's ivars held — Sendable so every callback
  /// body can run off the caller's thread.
  struct ProviderContext: Sendable {
    /// A domain left from the one-domain-per-workspace layout serves
    /// nothing.
    var retired: Bool
    /// `mounts`: the extension's `Workspace`s, kept so their caches last.
    var workspaces: ProviderWorkspaceCache

    init(retired: Bool, workspaces: ProviderWorkspaceCache = ProviderWorkspaceCache()) {
      self.retired = retired
      self.workspaces = workspaces
    }

    /// `Provider::live`.
    func live() throws {
      if retired {
        throw ClientError(
          "this Cairn File Provider domain was replaced by the shared Cairn domain")
      }
    }

    /// `Provider::resolve` — the workspace and path an identifier names;
    /// the top of Cairn is none.
    func resolve(_ identifier: String) async throws -> (workspace: Workspace, path: String) {
      try live()
      guard case .item(let workspaceId, let path) = try parseItemIdentifier(identifier)
      else {
        throw ClientError(
          "items cannot be added or changed at the top of Cairn or in a trash")
      }
      return (try await workspaces.get(workspaceId), path)
    }

    /// `item_for_path`: the item for a workspace path — the workspace's
    /// folder when `path` is empty.
    func itemForPath(_ workspace: Workspace, _ path: String, size: UInt64? = nil)
      async throws -> ProjectionItem
    {
      let state = await workspace.state()
      if path.isEmpty {
        return .workspace(state)
      }
      let (entries, pending) = try await workspace.providerSnapshotWithPending()
      let entry: ViewEntry
      let uploaded: Bool
      if let found = entries[path] {
        (entry, uploaded) = (found, !pending.contains(path))
      } else if let ignored = try await workspace.ignoredLocalEntry(path) {
        (entry, uploaded) = (ignored, false)
      } else {
        throw ClientError("no such Cairn item: \(path)")
      }
      let resolved =
        await projectionEntrySize(workspace: workspace, path: path, entry: entry) ?? size
      return .pathItem(
        path: path, entry: entry, workspaceId: state.id, prefix: state.prefix,
        base: state.base, size: resolved, uploaded: uploaded)
    }

    /// `itemForIdentifier`.
    func item(identifier: String) async throws -> ProjectionItem {
      try live()
      switch try parseItemIdentifier(identifier) {
      case .root:
        return .root()
      case .workingSet, .trash:
        throw ClientError("no such Cairn item: \(identifier)")
      case .item(let workspaceId, let path):
        return try await itemForPath(workspaces.get(workspaceId), path)
      }
    }

    /// `fetchContentsForItemWithIdentifier`: the file's bytes, cloned from
    /// the shadow when real, else downloaded.
    func fetchContents(identifier: String) async throws -> (url: URL, item: ProjectionItem) {
      let (workspace, path) = try await resolve(identifier)
      guard let manager = NSFileProviderManager(for: FileProviderProjection.sharedDomain())
      else {
        throw ClientError("Cairn File Provider domain is not registered")
      }
      let temporaryDirectory: URL
      do {
        temporaryDirectory = try manager.temporaryDirectoryURL()
      } catch {
        throw ClientError("locate File Provider temporary folder", underlying: error)
      }
      let temporary = temporaryDirectory.appendingPathComponent(
        "cairn-\(paddedHex(UInt64.random(in: .min ... .max), width: 16)).content")
      let local = await localItemPath(workspace, path)
      let metadata: FileStat?
      do {
        metadata = try FileStat.lookupFollowing(local)
      } catch {
        metadata = nil
      }
      let size: UInt64
      if let metadata, metadata.isFile, !backingIsDehydrated(local, metadata) {
        do {
          try cloneOrCopy(source: local, destination: temporary)
        } catch {
          throw ClientError(
            "clone \(local.path(percentEncoded: false)) to \(temporary.path(percentEncoded: false))",
            underlying: error)
        }
        size = metadata.size
      } else {
        let contents = try await workspace.providerContent(path)
        size = UInt64(contents.count)
        do {
          try contents.write(to: temporary)
        } catch {
          throw posixFailure("write", path: temporary)
        }
      }
      let item = try await itemForPath(workspace, path, size: size)
      return (temporary, item)
    }

    /// `createItemBasedOnTemplate`.
    func createItem(
      parentIdentifier: String, filename: String, contents: URL?, mayAlreadyExist: Bool
    ) async throws -> ProjectionItem {
      try live()
      let (workspace, parentPath) = try await resolve(parentIdentifier)
      try validateFilename(filename)
      let path = join(parentPath, filename)
      try await ensureWorkspacePath(workspace, path)
      let localPath = await localItemPath(workspace, path)
      let alreadyExists =
        try await workspace.providerSnapshot()[path] != nil
        || pathExistsOnDisk(localPath)
      if alreadyExists && !mayAlreadyExist {
        throw ClientError("filename collision: an item already exists at \(path)")
      }
      if let contents {
        try await writeLocalFile(workspace, path, contents: contents)
      } else if !alreadyExists {
        try await createLocalFolder(workspace, path)
      }
      return try await itemForPath(workspace, path)
    }

    /// `modifyItem`.
    func modifyItem(
      oldIdentifier: String, parentIdentifier: String, filename: String, contents: URL?
    ) async throws -> ProjectionItem {
      try live()
      if try parseItemIdentifier(oldIdentifier) == .root {
        return .root()
      }
      let (workspace, oldPath) = try await resolve(oldIdentifier)
      // macOS records metadata such as last use on a workspace's folder;
      // accept that, but the folder itself stays put.
      if oldPath.isEmpty {
        let current = ProjectionItem.workspace(await workspace.state())
        if parentIdentifier != ProjectionContainer.root || filename != current.filename
          || contents != nil
        {
          throw ClientError(
            "Cairn workspace folders cannot be renamed, moved or written")
        }
        return current
      }
      try await ensureWorkspacePath(workspace, oldPath)
      let (parentWorkspace, parentPath) = try await resolve(parentIdentifier)
      guard workspace === parentWorkspace else {
        throw ClientError("moving items between Cairn workspaces is not supported")
      }
      try validateFilename(filename)
      let newPath = join(parentPath, filename)
      try await ensureWorkspacePath(workspace, newPath)
      try await renameLocalItem(workspace, oldPath: oldPath, newPath: newPath)
      if let contents {
        try await writeLocalFile(workspace, newPath, contents: contents)
      }
      return try await itemForPath(workspace, newPath)
    }

    /// `deleteItemWithIdentifier` — Cairn keeps no trash; deleting removes.
    func deleteItem(identifier: String, recursive: Bool) async throws {
      let (workspace, path) = try await resolve(identifier)
      try await ensureWorkspacePath(workspace, path)
      let target = await localItemPath(workspace, path)
      if (try FileStat.lookupFollowing(target))?.isDirectory == true {
        if recursive {
          do {
            try FileManager.default.removeItem(at: target)
          } catch {
            throw ClientError(
              "delete \(target.path(percentEncoded: false))", underlying: error)
          }
        } else if posixRmdir(target.path(percentEncoded: false)) != 0 {
          throw ClientError(
            "delete \(target.path(percentEncoded: false))", underlying: posixError())
        }
      } else if pathExistsOnDisk(target) {
        if posixUnlink(target.path(percentEncoded: false)) != 0 {
          throw ClientError(
            "delete \(target.path(percentEncoded: false))", underlying: posixError())
        }
      }
      try await workspace.markProviderPath(parent(path), includeSelf: true)
    }
  }

  // MARK: - the Objective-C item (`ProviderItem`)

  /// `ProviderItem` — the object File Provider holds as an
  /// `NSFileProviderItem`; all it does is project `ProjectionItem` onto
  /// the protocol.
  final class CairnProviderItem: NSObject, NSFileProviderItem {
    let item: ProjectionItem

    init(_ item: ProjectionItem) {
      self.item = item
    }

    var itemIdentifier: NSFileProviderItemIdentifier {
      NSFileProviderItemIdentifier(item.identifier)
    }

    var parentItemIdentifier: NSFileProviderItemIdentifier {
      NSFileProviderItemIdentifier(item.parentIdentifier)
    }

    var filename: String { item.filename }

    var contentType: UTType {
      if item.isDirectory { return .folder }
      guard let extensionPart = filenameExtension(item.filename),
        let type = UTType(filenameExtension: extensionPart)
      else { return .data }
      return type
    }

    /// `Path::extension`: the part after the last `.` — a leading-dot
    /// name has none.
    private func filenameExtension(_ name: String) -> String? {
      guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
      return String(name[name.index(after: dot)...])
    }

    var capabilities: NSFileProviderItemCapabilities {
      var capabilities: NSFileProviderItemCapabilities = [.allowsReading]
      if item.isDirectory {
        capabilities.insert(.allowsContentEnumerating)
        if item.isWritable {
          if item.parentIdentifier != ProjectionContainer.root {
            capabilities.insert(.allowsDeleting)
          }
          capabilities.insert(.allowsAddingSubItems)
        }
      } else if item.isWritable {
        capabilities.formUnion([
          .allowsWriting, .allowsDeleting, .allowsRenaming, .allowsReparenting,
        ])
      }
      return capabilities
    }

    var isUploaded: Bool { item.isUploaded }

    var documentSize: NSNumber? {
      item.size.map { NSNumber(value: $0) }
    }

    var fileSystemFlags: NSFileProviderFileSystemFlags {
      var flags: NSFileProviderFileSystemFlags = [.userReadable]
      if item.isWritable { flags.insert(.userWritable) }
      if item.isExecutable || item.isDirectory { flags.insert(.userExecutable) }
      return flags
    }

    var itemVersion: NSFileProviderItemVersion {
      NSFileProviderItemVersion(
        contentVersion: item.contentVersion, metadataVersion: item.metadataVersion)
    }

    /// Set on a workspace's folder; everything in it inherits.
    var contentPolicy: NSFileProviderContentPolicy {
      switch item.contentPolicy {
      case .inherited: return .inherited
      case .downloadLazily: return .downloadLazily
      case .lazilyEvicted: return .downloadLazilyAndEvictOnRemoteUpdate
      case .eagerlyKept: return .downloadEagerlyAndKeepDownloaded
      }
    }
  }

  // MARK: - the enumerator (`FileEnumerator`)

  /// `FileEnumerator` — serves `NSFileProviderEnumerator` for one target:
  /// a folder, the root, or the working set.
  @MainActor final class CairnProviderEnumerator: NSObject,
    @preconcurrency NSFileProviderEnumerator
  {
    /// `FileEnumeratorIvars`.
    let workspaces: ProviderWorkspaceCache
    let target: ProjectionTarget
    let snapshots = ProviderSnapshotCache()

    init(workspaces: ProviderWorkspaceCache, target: ProjectionTarget) {
      self.workspaces = workspaces
      self.target = target
    }

    func invalidate() {}

    func enumerateItems(
      for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage
    ) {
      enumerateItems(
        observer: observer, pageData: page.rawValue,
        pageSize: max(observer.suggestedPageSize ?? 0, 1))
    }

    /// `enumerateItems` on its task — the framework's observer predates
    /// `Sendable`; the `sending` parameter hands it to the enumeration.
    private func enumerateItems(
      observer: sending NSFileProviderEnumerationObserver,
      pageData: Data, pageSize: Int
    ) {
      let workspaces = self.workspaces
      let target = self.target
      let snapshots = self.snapshots
      Task {
        do {
          let (items, nextPage) = try await providerEnumeratedItems(
            target: target, workspaces: workspaces, snapshots: snapshots,
            pageData: pageData, pageSize: pageSize)
          observer.didEnumerate(items)
          observer.finishEnumerating(upTo: nextPage.map { NSFileProviderPage($0) })
        } catch {
          observer.finishEnumeratingWithError(providerNSError("\(error)"))
        }
      }
    }

    func enumerateChanges(
      for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor
    ) {
      enumerateChanges(observer: observer, anchorData: syncAnchor.rawValue)
    }

    /// `enumerateChanges` on its task; see `enumerateItems(observer:…)` for
    /// the `sending` hand-off.
    private func enumerateChanges(
      observer: sending NSFileProviderChangeObserver, anchorData: Data
    ) {
      let workspaces = self.workspaces
      let snapshots = self.snapshots
      Task {
        do {
          let (updated, deleted, anchor) = try await providerChangedItems(
            workspaces: workspaces, snapshots: snapshots, anchorData: anchorData)
          if !updated.isEmpty { observer.didUpdate(updated) }
          if !deleted.isEmpty { observer.didDeleteItems(withIdentifiers: deleted) }
          observer.finishEnumeratingChanges(
            upTo: NSFileProviderSyncAnchor(anchor), moreComing: false)
        } catch {
          observer.finishEnumeratingWithError(providerNSError("\(error)"))
        }
      }
    }

    func currentSyncAnchor(
      completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void
    ) {
      currentSyncAnchorTask(completionHandler: completionHandler)
    }

    /// `currentSyncAnchor` on its task; see `enumerateItems(observer:…)`
    /// for the `sending` hand-off.
    private func currentSyncAnchorTask(
      completionHandler: sending @escaping (NSFileProviderSyncAnchor?) -> Void
    ) {
      let workspaces = self.workspaces
      let snapshots = self.snapshots
      Task {
        completionHandler(
          await providerCurrentAnchor(workspaces: workspaces, snapshots: snapshots))
      }
    }
  }

  /// `enumerated_items`: one page of the target — its items, and the
  /// next page's token when there is one.
  private func providerEnumeratedItems(
    target: ProjectionTarget, workspaces: ProviderWorkspaceCache,
    snapshots: ProviderSnapshotCache, pageData: Data, pageSize: Int
  ) async throws -> (items: [NSFileProviderItem], nextPage: Data?) {
      let offset = Int(String(decoding: pageData, as: UTF8.self)) ?? 0
      let end = offset + min(pageSize, 500)
      var items: [NSFileProviderItem] = []
      var total = 0
      switch target {
      case .trash:
        return (items, nil)
      case .root:
        for workspace in await workspaces.all() {
          items.append(
            CairnProviderItem(.workspace(await workspace.state())))
        }
        return (items, nil)
      case .item(let workspaceId, let container):
        let workspace = try await workspaces.get(workspaceId)
        let state = await workspace.state()
        let snapshot = try await snapshots.recent(workspace: workspace)
        let remote = projectionRemoteChildren(
          entries: snapshot.entries, container: container)
        let localDirectory = diskPath(state.filesRootURL, container)
        try fillBackingDirectory(localDirectory, entries: remote.map(\.entry))
        try await workspace.markProviderPath(container, includeSelf: true)
        // Locally ignored build outputs are still Finder items. They
        // aren't in Cairn's versioned snapshot, but must be returned here
        // so create/modify/delete callbacks remain consistent.
        let ignored = try await workspace.ignoredLocalChildren(container)
        let selected = projectionContainerItems(
          remote: remote, pending: snapshot.pending, ignoredChildren: ignored)
        total = selected.count
        for (path, entry, uploaded) in selected[min(offset, total) ..< min(end, total)] {
          let size = await projectionEntrySize(workspace: workspace, path: path, entry: entry)
          items.append(
            CairnProviderItem(
              .pathItem(
                path: path, entry: entry, workspaceId: state.id, prefix: state.prefix,
                base: state.base, size: size, uploaded: uploaded)))
        }
      // Every workspace's folder followed by everything in it.
      case .workingSet:
        var rows: [ProjectionListingRow] = []
        var byWorkspaceId: [String: Workspace] = [:]
        for workspace in await workspaces.all() {
          let state = await workspace.state()
          let snapshot = try await snapshots.recent(workspace: workspace)
          byWorkspaceId[state.id] = workspace
          rows.append(
            contentsOf: projectionWorkingSetRows([
              (state: state, entries: snapshot.entries, pending: snapshot.pending)
            ]))
        }
        total = rows.count
        for row in rows[min(offset, total) ..< min(end, total)] {
          guard let path = row.path, let entry = row.entry,
            let workspace = byWorkspaceId[row.state.id]
          else {
            items.append(CairnProviderItem(.workspace(row.state)))
            continue
          }
          let size = await projectionEntrySize(workspace: workspace, path: path, entry: entry)
          items.append(
            CairnProviderItem(
              .pathItem(
                path: path, entry: entry, workspaceId: row.state.id,
                prefix: row.state.prefix, base: row.state.base, size: size,
                uploaded: row.uploaded)))
        }
      }
      return (items, projectionNextPage(end: end, total: total))
    }

    /// `current_anchor`: one anchor for the whole domain — each
    /// workspace's, by id.
    private func providerCurrentAnchor(
      workspaces: ProviderWorkspaceCache, snapshots: ProviderSnapshotCache
    ) async -> NSFileProviderSyncAnchor {
      var parts: [(id: String, anchor: String)] = []
      for workspace in await workspaces.all() {
        let state = await workspace.state()
        let snapshot: ProviderSnapshot
        do {
          snapshot = try await snapshots.recent(workspace: workspace)
        } catch {
          // `unwrap_or_else` in Rust: an unscannable workspace anchors
          // empty rather than failing the anchor.
          snapshot = ProviderSnapshot(entries: [:], pending: [])
        }
        parts.append((state.id, workspaceAnchor(state: state, items: snapshot.entries)))
      }
      return NSFileProviderSyncAnchor(Data(domainAnchor(parts).utf8))
    }

    /// `changed_items`.
    private func providerChangedItems(
      workspaces: ProviderWorkspaceCache, snapshots: ProviderSnapshotCache,
      anchorData: Data
    ) async throws -> (
        updated: [NSFileProviderItem], deleted: [NSFileProviderItemIdentifier],
        anchor: Data
      )
    {
      var current: [ProjectionWorkspaceItems] = []
      var byWorkspaceId: [String: Workspace] = [:]
      for workspace in await workspaces.all() {
        let state = await workspace.state()
        let (entries, pending) = try await workspace.providerSnapshotWithPending()
        current.append(
          ProjectionWorkspaceItems(
            state: state, items: entries, pending: pending,
            anchor: workspaceAnchor(state: state, items: entries)))
        byWorkspaceId[state.id] = workspace
      }
      let (updated, deleted, anchor) = try await projectionChangedItems(
        workspaces: current,
        previousAnchor: String(decoding: anchorData, as: UTF8.self),
        oldItems: { state, previousBase in
          guard let workspace = byWorkspaceId[state.id] else {
            throw ClientError("sync anchor expired")
          }
          // Bounded like every fetch the extension serves: the kernel's
          // enumeration must not wait on a dead server without a bound.
          let snapshot = try await withinBoundedWait(
            MountNetworkTimeouts().listing,
            timeout: FileSystemFailure(ETIMEDOUT, "the server did not answer in time")
          ) {
            try await workspace.view.snapshot(
              api: workspace.api, at: previousBase)
          }
          var old: [String: ViewEntry] = [:]
          for (dir, children) in snapshot {
            for entry in children {
              old[join(dir, entry.name)] = entry
            }
          }
          return old
        },
        itemSize: { state, path, entry in
          guard let workspace = byWorkspaceId[state.id] else { return nil }
          return await projectionEntrySize(workspace: workspace, path: path, entry: entry)
        })
      return (
        updated.map { CairnProviderItem($0) as NSFileProviderItem },
        deleted.map { NSFileProviderItemIdentifier($0) },
        Data(anchor.utf8)
      )
    }

  // MARK: - the extension (`Provider`)

  /// `Provider` — `CairnFileProviderExtension`, the Objective-C class File
  /// Provider instantiates as the domain's principal class
  /// (`NSExtensionPrincipalClass` in the extension's Info.plist).
  @objc(CairnFileProviderExtension)
  @MainActor public final class CairnFileProviderExtension: NSObject,
    @preconcurrency NSFileProviderReplicatedExtension
  {
    private let context: ProviderContext

    public required init(domain: NSFileProviderDomain) {
      context = ProviderContext(
        retired: domain.identifier.rawValue != FileProviderProjection.domainIdentifier)
      super.init()
    }

    public func invalidate() {}

    public func enumerator(
      for containerItemIdentifier: NSFileProviderItemIdentifier,
      request: NSFileProviderRequest
    ) throws -> NSFileProviderEnumerator {
      do {
        try context.live()
        return CairnProviderEnumerator(
          workspaces: context.workspaces,
          target: try parseItemIdentifier(containerItemIdentifier.rawValue))
      } catch {
        throw providerNSError("\(error)")
      }
    }

    public func item(
      for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
      completionHandler: @escaping (NSFileProviderItem?, (any Error)?) -> Void
    ) -> Progress {
      let progress = Progress(totalUnitCount: 1)
      itemTask(identifier: identifier.rawValue, completionHandler: completionHandler)
      return progress
    }

    /// `item(for:…)` on its task — the ObjC completion block predates
    /// `Sendable`; the `sending` parameter hands it to the task.
    private func itemTask(
      identifier: String,
      completionHandler: sending @escaping (NSFileProviderItem?, (any Error)?) -> Void
    ) {
      let context = self.context
      Task {
        do {
          let item = try await context.item(identifier: identifier)
          completionHandler(CairnProviderItem(item), nil)
        } catch {
          completionHandler(nil, providerNSError("\(error)"))
        }
      }
    }

    public func fetchContents(
      for itemIdentifier: NSFileProviderItemIdentifier,
      version requestedVersion: NSFileProviderItemVersion?,
      request: NSFileProviderRequest,
      completionHandler:
        @escaping (URL?, NSFileProviderItem?, (any Error)?) -> Void
    ) -> Progress {
      let progress = Progress(totalUnitCount: 1)
      fetchContentsTask(
        identifier: itemIdentifier.rawValue, completionHandler: completionHandler)
      return progress
    }

    /// `fetchContents(for:…)` on its task; see `itemTask` for the
    /// `sending` hand-off.
    private func fetchContentsTask(
      identifier: String,
      completionHandler:
        sending @escaping (URL?, NSFileProviderItem?, (any Error)?) -> Void
    ) {
      let context = self.context
      Task {
        do {
          let (url, item) = try await context.fetchContents(identifier: identifier)
          completionHandler(url, CairnProviderItem(item), nil)
        } catch {
          completionHandler(nil, nil, providerNSError("\(error)"))
        }
      }
    }

    public func createItem(
      basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields,
      contents url: URL?, options: NSFileProviderCreateItemOptions = [],
      request: NSFileProviderRequest,
      completionHandler:
        @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void
    ) -> Progress {
      let progress = Progress(totalUnitCount: 1)
      createItemTask(
        parentIdentifier: itemTemplate.parentItemIdentifier.rawValue,
        filename: itemTemplate.filename, contents: url,
        mayAlreadyExist: options.contains(.mayAlreadyExist),
        completionHandler: completionHandler)
      return progress
    }

    /// `createItem(basedOn:…)` on its task; see `itemTask` for the
    /// `sending` hand-off.
    private func createItemTask(
      parentIdentifier: String, filename: String, contents url: URL?,
      mayAlreadyExist: Bool,
      completionHandler:
        sending @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?)
          -> Void
    ) {
      let context = self.context
      Task {
        do {
          let item = try await context.createItem(
            parentIdentifier: parentIdentifier,
            filename: filename, contents: url,
            mayAlreadyExist: mayAlreadyExist)
          completionHandler(CairnProviderItem(item), [], false, nil)
        } catch {
          completionHandler(nil, [], false, providerNSError("\(error)"))
        }
      }
    }

    public func modifyItem(
      _ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion,
      changedFields: NSFileProviderItemFields, contents newContents: URL?,
      options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
      completionHandler:
        @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void
    ) -> Progress {
      let progress = Progress(totalUnitCount: 1)
      modifyItemTask(
        oldIdentifier: item.itemIdentifier.rawValue,
        parentIdentifier: item.parentItemIdentifier.rawValue,
        filename: item.filename, contents: newContents,
        completionHandler: completionHandler)
      return progress
    }

    /// `modifyItem(_:…)` on its task; see `itemTask` for the `sending`
    /// hand-off.
    private func modifyItemTask(
      oldIdentifier: String, parentIdentifier: String, filename: String,
      contents newContents: URL?,
      completionHandler:
        sending @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?)
          -> Void
    ) {
      let context = self.context
      Task {
        do {
          let item = try await context.modifyItem(
            oldIdentifier: oldIdentifier,
            parentIdentifier: parentIdentifier,
            filename: filename, contents: newContents)
          completionHandler(CairnProviderItem(item), [], false, nil)
        } catch {
          completionHandler(nil, [], false, providerNSError("\(error)"))
        }
      }
    }

    public func deleteItem(
      identifier itemIdentifier: NSFileProviderItemIdentifier,
      baseVersion version: NSFileProviderItemVersion,
      options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
      completionHandler: @escaping ((any Error)?) -> Void
    ) -> Progress {
      let progress = Progress(totalUnitCount: 1)
      deleteItemTask(
        identifier: itemIdentifier.rawValue,
        recursive: options.contains(.recursive),
        completionHandler: completionHandler)
      return progress
    }

    /// `deleteItem(identifier:…)` on its task; see `itemTask` for the
    /// `sending` hand-off.
    private func deleteItemTask(
      identifier: String, recursive: Bool,
      completionHandler: sending @escaping ((any Error)?) -> Void
    ) {
      let context = self.context
      Task {
        do {
          try await context.deleteItem(
            identifier: identifier, recursive: recursive)
          completionHandler(nil)
        } catch {
          completionHandler(providerNSError("\(error)"))
        }
      }
    }
  }

  // MARK: - the extension host entry

  /// Foundation's `NSExtensionMain`, not surfaced to Swift.
  @_silgen_name("NSExtensionMain")
  private func cairnNSExtensionMain() -> Never

  /// `run_extension`: start the macOS extension host. Referencing the
  /// class registers it before Foundation asks for the principal class
  /// from `Info.plist`.
  public func runFileProviderExtension() -> Never {
    _ = CairnFileProviderExtension.self
    cairnNSExtensionMain()
  }

#endif
