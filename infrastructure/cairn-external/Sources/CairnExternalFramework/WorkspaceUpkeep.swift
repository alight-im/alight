//! What a workspace keeps on disk beside its sources, and how long since it
//! was used: the two facts that let the daemon free a machine full of
//! mounts without walking their trees.
//!
//! - `<id>.outputs` lists the workspace's *generated output*: untracked
//!   folders a build tool fills (`buildOutput`: the known names, or a
//!   folder tagged `CACHEDIR.TAG`). The status scan finds them as it passes
//!   (it skips them anyway), so recording them costs nothing extra. Folders
//!   and files only the repository's ignore rules name are recorded too, but
//!   as local data: they are never removed, and they keep a workspace from
//!   being pruned (an ignored `secrets/` is nothing a build makes again).
//! - `<id>.used` is touched (at most once a minute per process) whenever
//!   the workspace is used: a command for it, or any file-system operation
//!   through its mount. Its time orders workspaces least recently used first.
//!
//! Removing output goes through the workspace's own folder (the mount, for
//! an FSKit workspace), so the file system serving it sees every removal.
//! Tracked files and source edits are never under an output folder: the
//! scanner only records folders the base does not have, and each folder is
//! checked against the base again just before it goes.

import CairnAPIExternalFramework
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// The generated output a workspace's last full scan found.
public struct LocalOutputs: Codable, Sendable, Equatable {
  /// Untracked folders a build fills (`buildOutput`), relative to the
  /// workspace root. Everything under them can be made again: the only
  /// folders ever removed.
  public var folders: [String]
  /// Untracked folders only the ignore rules name: reported, never removed.
  public var ignoredFolders: [String]
  /// How many ignored files lie outside those folders, and the first few:
  /// local files nothing can make again, so they are never removed.
  public var ignoredFileCount: Int
  public var ignoredFiles: [String]

  public init(
    folders: [String] = [], ignoredFolders: [String] = [], ignoredFileCount: Int = 0,
    ignoredFiles: [String] = []
  ) {
    self.folders = folders
    self.ignoredFolders = ignoredFolders
    self.ignoredFileCount = ignoredFileCount
    self.ignoredFiles = ignoredFiles
  }

  private enum CodingKeys: String, CodingKey {
    case folders, ignoredFolders, ignoredFileCount, ignoredFiles
  }

  /// A record from before ignored folders were kept apart reads with none.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    folders = try container.decodeIfPresent([String].self, forKey: .folders) ?? []
    ignoredFolders = try container.decodeIfPresent([String].self, forKey: .ignoredFolders) ?? []
    ignoredFileCount = try container.decodeIfPresent(Int.self, forKey: .ignoredFileCount) ?? 0
    ignoredFiles = try container.decodeIfPresent([String].self, forKey: .ignoredFiles) ?? []
  }

  /// Local data nothing makes again: what keeps an idle workspace from
  /// being pruned. Empty when there is none.
  public var localData: [String] {
    ignoredFolders + ignoredFiles
  }

  /// Whether the workspace holds ignored data of its own.
  public var holdsLocalData: Bool {
    !ignoredFolders.isEmpty || ignoredFileCount > 0
  }

  /// How many ignored files are named, at most.
  static let namedIgnoredFiles = 20
}

/// What a scan meets that is not source: collected by the workers, merged
/// by the scan, recorded after a whole-workspace scan.
struct OutputsFound: Sendable {
  var folders: [String] = []
  var ignoredFolders: [String] = []
  var ignoredFileCount = 0
  var ignoredFiles: [String] = []

  /// Notes an untracked entry. Answers whether the scan leaves it out: a
  /// folder a build fills is output; a folder or file only the rules ignore
  /// is local data, kept and counted.
  mutating func note(_ path: String, isDirectory: Bool, isBuildOutput: Bool, isIgnored: Bool) -> Bool {
    if isDirectory && isBuildOutput {
      folders.append(path)
      return true
    }
    if isDirectory && isIgnored {
      ignoredFolders.append(path)
      return true
    }
    if isIgnored {
      ignoredFileCount += 1
      if ignoredFiles.count < LocalOutputs.namedIgnoredFiles { ignoredFiles.append(path) }
      return true
    }
    return false
  }

  mutating func merge(_ other: OutputsFound) {
    folders.append(contentsOf: other.folders)
    ignoredFolders.append(contentsOf: other.ignoredFolders)
    ignoredFileCount += other.ignoredFileCount
    for file in other.ignoredFiles where ignoredFiles.count < LocalOutputs.namedIgnoredFiles {
      ignoredFiles.append(file)
    }
  }

  var recorded: LocalOutputs {
    LocalOutputs(
      folders: folders.sorted(), ignoredFolders: ignoredFolders.sorted(),
      ignoredFileCount: ignoredFileCount, ignoredFiles: ignoredFiles.sorted())
  }
}

/// The activity and output records of the workspaces under one Cairn home.
public struct WorkspaceActivity: Sendable {
  public let store: LocalStore

  public init(store: LocalStore) {
    self.store = store
  }

  /// `workspaces/<id>.used`: touched when the workspace is used.
  public func usedFile(id: String) -> URL {
    store.workspacesDirectory.appendingPathComponent("\(id).used")
  }

  /// `workspaces/<id>.outputs`: the generated output last found.
  public func outputsFile(id: String) -> URL {
    store.workspacesDirectory.appendingPathComponent("\(id).outputs")
  }

  // MARK: - use

  /// Records that workspace `id` was used now. One `utimensat` a minute per
  /// workspace and process at most; the rest are a lock and a comparison.
  public func noteUse(id: String) {
    guard UseClock.shared.shouldRecord(id, at: Date()) else { return }
    let path = usedFile(id: id).path(percentEncoded: false)
    if utimensat(AT_FDCWD, path, nil, 0) != 0 && errno == ENOENT {
      let descriptor = open(path, O_WRONLY | O_CREAT, 0o600)
      if descriptor >= 0 { close(descriptor) }
    }
  }

  /// When the workspace was last used: its use stamp, or its record's last
  /// write for a workspace from before stamps.
  public func lastUse(of state: WorkspaceState) -> Date {
    let stamped = statusOf(usedFile(id: state.id))?.modified
    let recorded = statusOf(store.workspaceFile(id: state.id))?.modified
    return [stamped, recorded].compactMap { $0 }.max() ?? .distantPast
  }

  // MARK: - output

  /// The output last recorded for workspace `id`.
  public func outputs(id: String) -> LocalOutputs {
    store.load(LocalOutputs.self, from: outputsFile(id: id)) ?? LocalOutputs()
  }

  /// Records `outputs` for workspace `id` when they differ from what is
  /// recorded.
  public func record(_ outputs: LocalOutputs, id: String) {
    guard self.outputs(id: id) != outputs else { return }
    do {
      try store.save(outputs, to: outputsFile(id: id))
    } catch {
      noteFailure("record the build output of \(id)", error)
    }
  }

  /// Removes every record kept for a workspace beside the record itself.
  @discardableResult
  public func forget(id: String) -> UInt64 {
    var freed: UInt64 = 0
    for file in [usedFile(id: id), outputsFile(id: id)] {
      let size = statusOf(file)?.size ?? 0
      if unlink(file.path(percentEncoded: false)) == 0 { freed += size }
    }
    return freed
  }
}

/// The last time each workspace's use was written, so a busy mount writes
/// its stamp once a minute rather than on every file operation.
final class UseClock: @unchecked Sendable {
  static let shared = UseClock()
  static let resolution: TimeInterval = 60
  private let lock = NSLock()
  private var recorded: [String: Date] = [:]

  func shouldRecord(_ id: String, at now: Date) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if let last = recorded[id], now.timeIntervalSince(last) < Self.resolution { return false }
    recorded[id] = now
    return true
  }
}

// MARK: - removing a tree

/// Removes the folder at `url` and everything in it, never following a
/// symbolic link out of it. Answers the bytes it held on disk; the walk is
/// the removal itself, so it costs what it frees. The postorder traversal
/// is iterative: build trees nest deeply enough that recursive deletion can
/// exhaust a thread stack before the first file is gone.
func removeTree(_ url: URL) -> UInt64 {
  var freed: UInt64 = 0
  var stack: [(url: URL, childrenVisited: Bool)] = [(url: url, childrenVisited: false)]
  while let frame = stack.popLast() {
    let current = frame.url
    let path = current.path(percentEncoded: false)
    var raw = stat()
    guard lstat(path, &raw) == 0 else { continue }
    let held = UInt64(max(0, raw.st_blocks)) * 512
    if (raw.st_mode & S_IFMT) != S_IFDIR {
      if unlink(path) == 0 { freed += held }
      continue
    }
    if !frame.childrenVisited {
      stack.append((current, true))
      for name in listDirectory(current) ?? [] {
        stack.append((current.appendingPathComponent(name), false))
      }
      continue
    }
    if rmdir(path) == 0 { freed += held }
  }
  return freed
}

/// Bytes the files under `url` hold on disk, links not followed. The
/// traversal is iterative for the same reason removal's is: measuring a
/// generated tree must not depend on its nesting fitting a thread stack.
func treeBytes(_ url: URL) -> UInt64 {
  var total: UInt64 = 0
  var stack = [url]
  while let current = stack.popLast() {
    var raw = stat()
    guard lstat(current.path(percentEncoded: false), &raw) == 0 else { continue }
    total += UInt64(max(0, raw.st_blocks)) * 512
    if (raw.st_mode & S_IFMT) == S_IFDIR {
      for name in listDirectory(current) ?? [] {
        stack.append(current.appendingPathComponent(name))
      }
    }
  }
  return total
}

/// The size of the volume holding `url`.
func volumeCapacity(at url: URL) -> UInt64? {
  var raw = statvfs()
  guard statvfs(url.path(percentEncoded: false), &raw) == 0 else { return nil }
  return UInt64(raw.f_blocks) * UInt64(raw.f_frsize)
}

// MARK: - choosing what goes

/// One workspace's output as eviction sees it.
public struct OutputCandidate: Sendable, Equatable {
  public var id: String
  public var root: String
  public var lastUse: Date
  public var folders: [String]
}

/// The order generated output is removed in: the workspace used least
/// recently first, skipping any used within `minimumIdle` (a build may be
/// running there). Reads one small record per workspace, never a tree.
public func outputEvictionOrder(
  _ workspaces: [WorkspaceState], activity: WorkspaceActivity,
  minimumIdle: TimeInterval, now: Date = Date()
) -> [OutputCandidate] {
  workspaces.compactMap { state -> OutputCandidate? in
    let lastUse = activity.lastUse(of: state)
    guard now.timeIntervalSince(lastUse) >= minimumIdle else { return nil }
    let folders = activity.outputs(id: state.id).folders
    guard !folders.isEmpty else { return nil }
    return OutputCandidate(id: state.id, root: state.root, lastUse: lastUse, folders: folders)
  }
  .sorted { $0.lastUse < $1.lastUse }
}

/// Parses a duration as `cairn workspaces prune --idle` takes it: a number
/// with `s`, `m`, `h` or `d` (`3d`, `12h`, `90m`), or seconds.
public func parseDuration(_ text: String) throws -> TimeInterval {
  let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
  let units: [Character: TimeInterval] = ["s": 1, "m": 60, "h": 3600, "d": 86400]
  var number = trimmed
  var unit: TimeInterval = 1
  if let last = number.last, let scale = units[last] {
    unit = scale
    number.removeLast()
  }
  guard let value = Double(number), value.isFinite, value >= 0 else {
    throw ClientError("`\(text)` is not a duration (write it like 3d, 12h or 90m)")
  }
  return value * unit
}

/// Bytes the output folder `folder` of the workspace at `root` holds on
/// disk: what `cairn cache` reports. It walks that folder only.
public func workspaceOutputBytes(root: String, folder: String) -> UInt64 {
  treeBytes(URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(folder))
}

/// Removes the output folder `folder` of the workspace at `root` and
/// answers the bytes freed. The daemon removes output with `freeOutput`,
/// which also asks the base first; this is the removal alone, for tools.
public func removeOutputFolder(root: String, folder: String) -> UInt64 {
  removeTree(URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(folder))
}
