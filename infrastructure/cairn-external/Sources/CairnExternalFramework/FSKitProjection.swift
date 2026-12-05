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
      try await unmountVolume(at: root)
      try releaseBacking(root: root, files: files)
    }

    /// Mounts the volume when it is not mounted already: a volume outlives
    /// the daemon, since the extension serves it.
    public func connect(workspace: Workspace) async throws -> FSKitConnection {
      let state = await workspace.state()
      guard let files = state.filesURL else {
        throw ClientError("this workspace has no backing folder; mount it again")
      }
      if !isMountPoint(state.rootURL) {
        try FileManager.default.createDirectory(at: state.rootURL, withIntermediateDirectories: true)
        do {
          try await runTool(
            "/sbin/mount",
            ["-F", "-t", fsKitShortName, files.path(percentEncoded: false), state.root])
        } catch {
          throw ClientError(
            "mount the Cairn file system at \(state.root) (is Cairn turned on in System Settings → General → Login Items & Extensions → File System Extensions?)",
            underlying: error)
        }
      }
      return FSKitConnection(root: state.rootURL)
    }

    public func changed(workspace: Workspace) async {}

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

  /// Whether a file system is mounted at `url`, read from the kernel's
  /// mount table without touching any volume (`MNT_NOWAIT`): a `stat` of a
  /// mount point whose file system stopped answering blocks, and must never
  /// block the daemon.
  func isMountPoint(_ url: URL) -> Bool {
    let wanted = normalizedMountPath(url.path(percentEncoded: false))
    var table: UnsafeMutablePointer<statfs>?
    let count = getmntinfo(&table, MNT_NOWAIT)
    guard count > 0, let table else { return false }
    for index in 0 ..< Int(count) {
      let mountedOn = withUnsafeBytes(of: table[index].f_mntonname) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
      }
      if normalizedMountPath(mountedOn) == wanted { return true }
    }
    return false
  }

  private func normalizedMountPath(_ path: String) -> String {
    var path = path
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    return path
  }

  /// Unmounts the volume at `root` if one is mounted there; a volume whose
  /// file system no longer answers is unmounted by force.
  func unmountVolume(at root: URL) async throws {
    guard isMountPoint(root) else { return }
    do {
      try await runTool("/sbin/umount", [root.path(percentEncoded: false)])
    } catch {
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

  /// Runs a system tool without blocking the caller's thread, and kills it
  /// when it takes longer than `limit` (a `mount` or `umount` waiting on a
  /// file system that stopped answering); its error output becomes the
  /// error.
  func runTool(_ executable: String, _ arguments: [String], limit: Duration = .seconds(30))
    async throws
  {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let errors = Pipe()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors
    let command = "\(executable) \(arguments.joined(separator: " "))"
    let (exits, exited) = AsyncStream.makeStream(of: Int32.self)
    process.terminationHandler = { finished in
      exited.yield(finished.terminationStatus)
      exited.finish()
    }
    do {
      try process.run()
    } catch {
      throw ClientError("run \(command)", underlying: error)
    }
    let pid = process.processIdentifier
    // Past the limit the tool is killed, which ends the wait below; once it
    // exits on its own the timer is cancelled, so its process id is never
    // signalled after it could belong to another process.
    let timer = Task {
      try await Task.sleep(for: limit)
      kill(pid, SIGKILL)
    }
    var status: Int32 = -1
    for await exitStatus in exits {
      status = exitStatus
    }
    timer.cancel()
    guard status == 0 else {
      let output = errors.fileHandleForReading.readDataToEndOfFile()
      throw ClientError(
        command, underlying: ClientError(String(decoding: output, as: UTF8.self)))
    }
  }
#endif
