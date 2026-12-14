//! macOS 27 FSKit projection: a workspace's overlay (its backing folder)
//! shown at the workspace folder by Cairn's FSKit module
//! (`CairnFileSystem.appex`). The daemon only places the backing folder and
//! asks the system to mount it; the extension serves every file operation
//! through `Backing`, so folders list from tree metadata and contents
//! download on first read. See `docs/MACHINE-CACHE-AND-FSKIT.md`.

import CairnAPIExternalFramework
import Foundation

#if os(macOS)
  import Darwin

  /// The FSKit module's short name (`FSShortName` in its Info.plist).
  public let fsKitShortName = "cairn"

  public struct FSKitProjection: ProjectionDriver {
    public typealias Connection = FSKitConnection

    public let store: LocalStore
    private let shadow: BackingPlatform

    public init(store: LocalStore = LocalStore()) {
      self.store = store
      shadow = BackingPlatform(store: store)
    }

    /// Resolve an FSKit path resource to its recorded owner. The usual
    /// backing name is the workspace ID. Verify the full physical location
    /// as well so a similarly named folder cannot claim another mount.
    public func workspace(forBackingFolder folder: URL) -> WorkspaceState? {
      let resource = folder.resolvingSymlinksInPath().standardizedFileURL
      let path = normalizedMountPath(resource.path(percentEncoded: false))
      func owns(_ state: WorkspaceState) -> Bool {
        guard state.projection == .fskit, state.pruned == nil, let files = state.filesURL else { return false }
        return normalizedMountPath(files.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)) == path
      }
      if resource.pathExtension == "files" {
        let workspaceId = resource.deletingPathExtension().lastPathComponent
        guard !workspaceId.isEmpty, let state = store.loadWorkspace(id: workspaceId),
          state.id == workspaceId, owns(state)
        else { return nil }
        return state
      }
      // On another volume the backing lives beside the workspace and
      // carries its folder name instead of the workspace ID.
      guard resource.lastPathComponent.hasSuffix(".cairn-files") else { return nil }
      return store.loadWorkspaces().first(where: owns)
    }

    /// The backing folder, on the same volume as the workspace folder so a
    /// plain workspace converts by one rename: in the Cairn home when the
    /// home shares that volume, else hidden beside the workspace folder.
    /// The path is the real one, symbolic links resolved (`~/.cairn` is a
    /// link into the App Group container): FSKit hands the extension the
    /// real path, and the extension finds the workspace by it.
    public static func backingFolder(root: URL, id workspaceId: String, store: LocalStore) -> URL {
      let parentFolder = root.deletingLastPathComponent().resolvingSymlinksInPath()
      let workspaces = store.workspacesDirectory.resolvingSymlinksInPath()
      if sameVolume(parentFolder, workspaces) {
        return workspaces.appendingPathComponent("\(workspaceId).files", isDirectory: true)
      }
      return parentFolder.appendingPathComponent(
        ".\(root.lastPathComponent).cairn-files", isDirectory: true)
    }

    public func register(root: URL, id workspaceId: String) async throws -> URL? {
      let files = Self.backingFolder(root: root, id: workspaceId, store: store)
      do {
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
      } catch {
        throw ClientError("create \(files.path(percentEncoded: false))", underlying: error)
      }
      if (listDirectory(files) ?? []).isEmpty {
        try setXattr(files, BackingAttributes.unfilled, Data())
      }
      return files
    }

    public func userVisibleRoot(root: URL, id workspaceId: String) async throws -> URL {
      root
    }

    /// Unmounts the volume, then moves what the overlay holds into `root`.
    public func unregister(root: URL, id workspaceId: String, files: URL?) async throws {
      try await unmountVolume(at: root, backing: files)
      try releaseBacking(root: root, files: files)
    }

    /// Mounts the volume when it is not mounted already: a volume outlives
    /// the daemon, since the extension serves it. A mount already at the
    /// workspace folder is reused only when the kernel's mount table shows
    /// it is this workspace's Cairn volume; anything else is a stale or
    /// foreign mount, and accepting it would hide the backing folder behind
    /// a file system that can never serve this workspace.
    public func connect(workspace: Workspace) async throws -> FSKitConnection {
      let state = await workspace.state()
      guard let files = state.filesURL else {
        throw ClientError("this workspace has no backing folder; mount it again")
      }
      if let mounted = mountEntry(at: state.rootURL) {
        guard isCairnMount(type: mounted.type, source: mounted.source, backing: files) else {
          throw ClientError("another volume occupies \(state.root), leaving it mounted")
        }
      } else {
        try FileManager.default.createDirectory(at: state.rootURL, withIntermediateDirectories: true)
        guard try FileManager.default.contentsOfDirectory(atPath: state.root).isEmpty else {
          throw ClientError("mounting at \(state.root) would hide local files")
        }
        do {
          try await runTool(
            "/sbin/mount",
            ["-F", "-t", fsKitShortName, files.path(percentEncoded: false), state.root])
        } catch {
          throw ClientError(
            "mount the Cairn file system at \(state.root) (is Cairn turned on in System Settings → General → Login Items & Extensions → File System Extensions?)",
            underlying: error)
        }
        guard let mounted = mountEntry(at: state.rootURL),
          isCairnMount(type: mounted.type, source: mounted.source, backing: files)
        else { throw ClientError("the Cairn mount at \(state.root) could not be verified") }
      }
      return FSKitConnection(root: state.rootURL)
    }

    /// Reading this virtual root attribute waits for the mounted extension
    /// to drop stale file sizes, directory names and data after a commit.
    public static let refreshAttribute = "user.cairn.refresh"

    public func changed(workspace: Workspace) async {
      guard #available(macOS 27.0, *) else { return }
      let state = await workspace.state()
      guard let mounted = mountEntry(at: state.rootURL), let files = state.filesURL,
        isCairnMount(type: mounted.type, source: mounted.source, backing: files)
      else { return }
      do {
        try await withinBoundedWait(.seconds(10), timeout: ClientError("FSKit cache refresh timed out")) {
          var reply: UInt8 = 0
          guard getxattr(state.root, Self.refreshAttribute, &reply, 1, 0, 0) == 1, reply == 1 else {
            throw posixFailure("refresh", path: state.rootURL)
          }
        }
      } catch {
        noteFailure("refresh FSKit \(state.root)", error)
      }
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
  }

  /// A mounted FSKit volume. The mount is the kernel's, served by the
  /// extension, so releasing this does not unmount it.
  public struct FSKitConnection: ProjectionConnection {
    public let root: URL
  }

  /// One kernel mount-table entry, reduced to the strings mount recovery
  /// decides on so the `statfs` memory never leaves the lookup.
  struct FSKitMountEntry: Equatable, Sendable {
    var type: String
    var source: String
  }

  /// The kernel's mount table by mount point, read without touching any
  /// volume (`MNT_NOWAIT`): a `stat` of a mount point whose file system
  /// stopped answering blocks, and must never block the daemon. Recovery
  /// passes over many workspaces share one table; reading it once per
  /// workspace would make the pass quadratic in the number of mounts.
  func kernelMountTable() -> [String: FSKitMountEntry] {
    var table: UnsafeMutablePointer<statfs>?
    // Reconnects run concurrently. getmntinfo reuses a single shared buffer.
    let count = getmntinfo_r_np(&table, MNT_NOWAIT)
    guard count > 0, let table else { return [:] }
    defer { free(table) }
    var entries: [String: FSKitMountEntry] = [:]
    for index in 0 ..< Int(count) {
      let mountedOn = withUnsafeBytes(of: table[index].f_mntonname) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
      }
      let type = withUnsafeBytes(of: table[index].f_fstypename) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
      }
      let source = withUnsafeBytes(of: table[index].f_mntfromname) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
      }
      entries[normalizedMountPath(mountedOn)] = FSKitMountEntry(type: type, source: source)
    }
    return entries
  }

  /// The file system mounted at `url` in an already-read table.
  func mountEntry(in table: [String: FSKitMountEntry], at url: URL) -> FSKitMountEntry? {
    table[normalizedMountPath(url.path(percentEncoded: false))]
  }

  /// The file system mounted at `url`.
  func mountEntry(at url: URL) -> FSKitMountEntry? {
    mountEntry(in: kernelMountTable(), at: url)
  }

  /// Whether a file system is mounted at `url`.
  func isMountPoint(_ url: URL) -> Bool {
    mountEntry(at: url) != nil
  }

  /// Whether the kernel entry is a Cairn volume serving `backing`. FSKit
  /// may report a synthesized, non-path source for a path resource; that
  /// does not disprove ownership. An absolute source does: one naming a
  /// different backing folder belongs to another workspace or a dead
  /// registration and must never be reused for this one.
  func isCairnMount(type: String, source: String, backing: URL) -> Bool {
    guard type == fsKitShortName else { return false }
    let resource: URL
    if source.hasPrefix("/") {
      resource = URL(fileURLWithPath: source, isDirectory: true)
    } else if source.lowercased().hasPrefix("file:") {
      guard let url = URL(string: source), url.isFileURL,
        ["", "localhost"].contains(url.host?.lowercased() ?? ""),
        url.path(percentEncoded: false).hasPrefix("/")
      else { return false }
      resource = url
    } else {
      return !source.contains("://")
    }
    let mountedSource = normalizedMountPath(resource.resolvingSymlinksInPath().path(percentEncoded: false))
    let wantedSource = normalizedMountPath(
      backing.resolvingSymlinksInPath().path(percentEncoded: false))
    return mountedSource == wantedSource
  }

  private func normalizedMountPath(_ path: String) -> String {
    var path = path
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    return path
  }

  /// Unmounts the volume at `root` if one is mounted there; a volume whose
  /// file system no longer answers is unmounted by force.
  func unmountVolume(at root: URL, backing: URL?) async throws {
    guard let mounted = mountEntry(at: root) else { return }
    guard let backing, isCairnMount(type: mounted.type, source: mounted.source, backing: backing) else {
      throw ClientError("refusing to unmount a different volume at \(root.path(percentEncoded: false))")
    }
    do {
      try await runTool("/sbin/umount", [root.path(percentEncoded: false)])
    } catch {
      guard let current = mountEntry(at: root) else { return }
      guard current == mounted else { throw error }
      noteFailure("unmount \(root.path(percentEncoded: false)); forcing it", error)
      try await runTool("/sbin/umount", ["-f", root.path(percentEncoded: false)])
    }
  }

  /// Whether two existing folders are on one volume.
  func sameVolume(_ first: URL, _ second: URL) -> Bool {
    var firstStatus = stat()
    var secondStatus = stat()
    guard stat(first.path(percentEncoded: false), &firstStatus) == 0,
      stat(second.path(percentEncoded: false), &secondStatus) == 0
    else { return false }
    return firstStatus.st_dev == secondStatus.st_dev
  }

  /// Runs a system tool without blocking the caller's thread. At `limit`
  /// the tool is killed; if it is stuck in the kernel strongly enough that
  /// even the kill cannot make it exit, the caller still hears an error
  /// after the bounded wait instead of joining the wedge. Its error output
  /// becomes the error.
  func runTool(_ executable: String, _ arguments: [String], limit: Duration = .seconds(30))
    async throws
  {
    let result = try await runBoundedProcess(executable, arguments, limit: limit)
    guard result.status == 0 else {
      throw ClientError(
        "\(executable) \(arguments.joined(separator: " "))",
        underlying: boundedProcessFailure(result))
    }
  }
#endif
