//! Windows Cloud Files projection — `cloud.rs`.
//!
//! A workspace folder is registered as a sync root. Windows then asks the
//! daemon, through callbacks, for:
//!
//! - **a folder's entries**, the first time anything lists it
//!   (`FETCH_PLACEHOLDERS`): the daemon answers with placeholders, files
//!   and folders that exist on disk without their contents;
//! - **a file's contents**, the first time anything reads it
//!   (`FETCH_DATA`): the daemon streams the blob in.
//!
//! Every placeholder carries an identity: `d\0<path>` for folders and
//! `f\0<blob>` for files, so reading a file needs no lookup, and a file
//! keeps serving the right bytes even after a rename.
//!
//! A folder's placeholders go to Windows a few at a time: in one large
//! transfer, the entries past roughly the first kilobyte come out with
//! unreadable metadata.
//!
//! Callbacks run on Windows' threads. They must never unwind into the
//! system — the shim catches C++ exceptions; here every callback body
//! answers with a failure status when something goes wrong, the way the
//! Rust `catch_unwind` did.

import CairnAPIExternalFramework
import Foundation

/// `dir_identity`.
public func dirIdentity(_ path: String) -> [UInt8] {
  [0x64, 0] + Array(path.utf8)
}

/// `file_identity`.
public func fileIdentity(_ blob: String) -> [UInt8] {
  [0x66, 0] + Array(blob.utf8)
}

/// `Identity`.
public enum CloudIdentity: Sendable, Equatable {
  case directory(String)
  case file(blob: String)
}

/// `parse_identity`: `d\0<path>` / `f\0<blob>`; empty bytes mean the
/// sync root's own directory identity.
public func parseCloudIdentity(_ bytes: [UInt8]) -> CloudIdentity? {
  guard let first = bytes.first else { return .directory("") }
  let afterTag = bytes.index(after: bytes.startIndex)
  var rest = bytes[afterTag...]
  if rest.startIndex < rest.endIndex {
    guard bytes[afterTag] == 0 else { return nil }
    rest = bytes[rest.index(after: rest.startIndex)...]
  }
  guard let path = String(bytes: rest, encoding: .utf8) else { return nil }
  switch first {
  case 0x64:
    // `unwrap_or_default`: a bare `d` is the empty directory path.
    return .directory(path)
  case 0x66:
    // `parts.next()?`: a file identity needs its `f\0` separator.
    guard afterTag < bytes.endIndex else { return nil }
    return .file(blob: path)
  default:
    return nil
  }
}

/// `identity_for`: the identity of entry `entry` in repository folder
/// `dir`.
public func cloudIdentityFor(dir: String, entry: ViewEntry) -> [UInt8] {
  let path = join(dir, entry.name)
  return entry.isDirectory ? dirIdentity(path) : fileIdentity(entry.id)
}

#if os(Windows)

  import CairnCloudFiles

  /// Contents go to Windows in pieces of this size (a multiple of 4 KiB).
  private let cloudChunkSize = 4 << 20
  /// Placeholders go to Windows this many at a time.
  private let cloudPlaceholderBatch = 4
  /// `STATUS_UNSUCCESSFUL`.
  private let cloudStatusUnsuccessful = Int32(bitPattern: 0xC000_0001)

  /// `metadata`: an entry as `CF_FS_METADATA` (all four times are "now").
  private func cloudMetadata(_ entry: ViewEntry) -> cairn_cf_fs_metadata {
    let seconds = Int64(Date().timeIntervalSince1970)
    let fileTime = (seconds + 11_644_473_600) * 10_000_000
    return cairn_cf_fs_metadata(
      file_attributes: entry.isDirectory ? 0x10 : 0x80,  // DIRECTORY | NORMAL
      creation_time: fileTime, last_access_time: fileTime,
      last_write_time: fileTime, change_time: fileTime,
      file_size: entry.isDirectory ? 0 : Int64(bitPattern: entry.size ?? 0))
  }

  /// `[UInt8]` slices and `[UInt16]` names of a listing, plus the flat
  /// blobs and per-entry offsets the shim takes.
  private struct PlaceholderWire {
    var names = [UInt16]()
    var nameOffsets = [UInt32]()
    var identities = [UInt8]()
    var identityOffsets = [UInt32]()
    var metas = [cairn_cf_fs_metadata]()

    init(dir: String, entries: [ViewEntry]) {
      names.reserveCapacity(entries.count * 8)
      identities.reserveCapacity(entries.count * 24)
      for entry in entries {
        nameOffsets.append(UInt32(names.count))
        names.append(contentsOf: Array(entry.name.utf16))
        names.append(0)
        identityOffsets.append(UInt32(identities.count))
        identities.append(contentsOf: cloudIdentityFor(dir: dir, entry: entry))
        metas.append(cloudMetadata(entry))
      }
      // One sentinel past the last: an identity's length is the next
      // offset minus its own.
      identityOffsets.append(UInt32(identities.count))
    }
  }

  /// A callback's heap context, kept by the shim — the pieces
  /// `CfExecute`'s `CF_OPERATION_INFO` needs, copied when the callback
  /// fired so the transfer may finish later.
  private typealias CloudCallback = UnsafePointer<cairn_cf_callback>

  /// `mount_of`: the workspace a callback answers for.
  private func cloudWorkspace(_ context: UnsafeMutableRawPointer?) -> Workspace? {
    guard let context else { return nil }
    return Unmanaged<Workspace>.fromOpaque(context).takeUnretainedValue()
  }

  /// `identity_of`.
  private func cloudIdentityBytes(_ callback: CloudCallback) -> [UInt8] {
    guard let pointer = callback.pointee.file_identity else { return [] }
    return Array(
      UnsafeBufferPointer(start: pointer, count: Int(callback.pointee.file_identity_length)))
  }

  /// `on_fetch_data`.
  private func cairnCfFetchData(
    _ context: UnsafeMutableRawPointer?, _ callback: CloudCallback?
  ) {
    guard let workspace = cloudWorkspace(context), let callback else {
      if let callback { cairn_cf_callback_release(callback) }
      return
    }
    Task {
      defer { cairn_cf_callback_release(callback) }
      do {
        guard case .file(let blob) = parseCloudIdentity(cloudIdentityBytes(callback))
        else {
          throw ClientError("placeholder without a file identity")
        }
        let bytes = try await workspace.blob(blob)
        var offset = 0
        while offset < bytes.count {
          let end = min(offset + cloudChunkSize, bytes.count)
          let status = bytes[offset ..< end].withUnsafeBytes { buffer in
            cairn_cf_transfer_data(
              callback, 0, buffer.baseAddress, Int64(offset), Int64(end - offset))
          }
          guard status >= 0 else {
            throw ClientError("transfer file data: status \(status)")
          }
          offset = end
        }
      } catch {
        FileHandle.standardError.write(
          Data("cairnd: fetching file data failed: \(error)\n".utf8))
        _ = cairn_cf_transfer_data(
          callback, cloudStatusUnsuccessful, nil,
          callback.pointee.required_offset, callback.pointee.required_length)
      }
    }
  }

  /// `on_fetch_placeholders`.
  private func cairnCfFetchPlaceholders(
    _ context: UnsafeMutableRawPointer?, _ callback: CloudCallback?
  ) {
    guard let workspace = cloudWorkspace(context), let callback else {
      if let callback { cairn_cf_callback_release(callback) }
      return
    }
    Task {
      defer { cairn_cf_callback_release(callback) }
      do {
        guard case .directory(let dir) = parseCloudIdentity(cloudIdentityBytes(callback))
        else {
          throw ClientError("folder placeholder without a folder identity")
        }
        let entries = try await workspace.listing(dir)
        let wire = PlaceholderWire(dir: dir, entries: entries)
        let total = Int64(entries.count)
        // Windows takes a folder's entries over several transfers; one
        // large transfer leaves the later entries with unreadable
        // metadata. An empty folder still gets one (flagged) transfer.
        var results = [Int32](repeating: 0, count: entries.count)
        for start in stride(from: 0, to: max(entries.count, 1), by: cloudPlaceholderBatch) {
          let end = min(start + cloudPlaceholderBatch, entries.count)
          let isLast = end == entries.count
          let status = wire.names.withUnsafeBufferPointer { names in
            wire.identities.withUnsafeBufferPointer { identities in
              wire.nameOffsets.withUnsafeBufferPointer { nameOffsets in
                wire.identityOffsets.withUnsafeBufferPointer { identityOffsets in
                  wire.metas.withUnsafeBufferPointer { metas in
                    results.withUnsafeMutableBufferPointer { out in
                      cairn_cf_transfer_placeholders(
                        callback, 0,
                        names.baseAddress, nameOffsets.baseAddress?.advanced(by: start),
                        identities.baseAddress,
                        identityOffsets.baseAddress?.advanced(by: start),
                        metas.baseAddress?.advanced(by: start), UInt32(end - start),
                        total, isLast ? 1 : 0, out.baseAddress?.advanced(by: start))
                    }
                  }
                }
              }
            }
          }
          guard status >= 0 else {
            throw ClientError("fill \(dir): status \(status)")
          }
        }
        if ProcessInfo.processInfo.environment["CAIRN_TRACE"] != nil {
          let refused = entries.indices
            .filter { results[$0] != 0 }
            .map { "\(entries[$0].name)=\(String(results[$0], radix: 16))" }
          FileHandle.standardError.write(
            Data(
              ("cairnd: filled \(dir): \(entries.count) entries"
                + (refused.isEmpty ? "" : ", refused: \(refused.joined(separator: " "))")
                + "\n").utf8))
        }
        await workspace.markPopulated(dir)
      } catch {
        FileHandle.standardError.write(
          Data("cairnd: listing a folder failed: \(error)\n".utf8))
        _ = cairn_cf_transfer_placeholders(
          callback, cloudStatusUnsuccessful, nil, nil, nil, nil, nil, 0, 0, 0, nil)
      }
    }
  }

  /// `on_cancel`: transfers are short and synchronous; nothing to stop.
  /// The callback's context still has to be released.
  private func cairnCfCancel(
    _ context: UnsafeMutableRawPointer?, _ callback: CloudCallback?
  ) {
    if let callback { cairn_cf_callback_release(callback) }
  }

  // MARK: - the driver (`cloud.rs`'s platform)

  /// The Windows projection — `cloud.rs`'s `Connection` plus the platform
  /// verbs (`register`, `unregister`, `create_placeholders`, `fill_dir`,
  /// `update_file`, `is_dehydrated`; `changed` is a no-op — `cfapi`
  /// watches the sync root itself).
  public actor CloudFilesProjection: ProjectionDriver {
    public typealias Connection = CloudFilesConnection

    /// `ProviderVersion` in the sync-root registration.
    public static let providerVersion = "0.1.0"

    public let store: LocalStore
    /// The sync roots this driver registered or connected — needed to
    /// recover a repository-relative `dir` from an on-disk `directory`,
    /// which `identity_for` needs (`dir` is not part of the platform
    /// protocol's signature).
    private var syncRoots: [String] = []

    public init(store: LocalStore = LocalStore()) {
      self.store = store
    }

    /// `register`: `CfRegisterSyncRoot` — provider name "Cairn", the
    /// workspace id as the sync-root identity, `d\0` as the file identity.
    /// The sync root holds the files itself, so `files` is `nil`.
    public func register(root: URL, id workspaceId: String) async throws -> URL? {
      let syncRootIdentity = Array(workspaceId.utf8)
      let fileIdentity = dirIdentity("")
      let status =
        root.path.withCString(encodedAs: UTF16.self) { rootPath in
          "Cairn".withCString(encodedAs: UTF16.self) { name in
            Self.providerVersion.withCString(encodedAs: UTF16.self) { version in
              syncRootIdentity.withUnsafeBufferPointer { rootIdentity in
                fileIdentity.withUnsafeBufferPointer { file in
                  cairn_cf_register_sync_root(
                    rootPath, name, version,
                    rootIdentity.baseAddress, UInt32(rootIdentity.count),
                    file.baseAddress, UInt32(file.count))
                }
              }
            }
          }
        }
      guard status >= 0 else {
        throw ClientError(
          "register \(root.path(percentEncoded: false)) as a Cairn workspace: status \(status)")
      }
      syncRoots.append(root.standardizedFileURL.path(percentEncoded: false))
      return nil
    }

    /// `user_visible_root` (Rust returns `root` unchanged).
    public func userVisibleRoot(root: URL, id workspaceId: String) async throws -> URL {
      root
    }

    /// `unregister`: `CfUnregisterSyncRoot`. The files stay — a sync root
    /// IS the workspace's folder, so there is no shadow to release.
    public func unregister(root: URL, id workspaceId: String, files: URL?) async throws {
      let status = root.path.withCString(encodedAs: UTF16.self) { path in
        cairn_cf_unregister_sync_root(path)
      }
      guard status >= 0 else {
        throw ClientError(
          "unregister \(root.path(percentEncoded: false)): status \(status)")
      }
      syncRoots.removeAll { $0 == root.standardizedFileURL.path(percentEncoded: false) }
    }

    /// The repository-relative `dir` of a folder on disk under one of this
    /// driver's sync roots — `identity_for`'s `dir`.
    private func repositoryDirectory(_ directory: URL) throws -> String {
      let path = directory.standardizedFileURL.path(percentEncoded: false)
      for root in syncRoots {
        if path == root { return "" }
        if path.hasPrefix(root + "/") {
          return String(path.dropFirst(root.count + 1))
        }
      }
      throw ClientError("\(path) is not inside a Cairn sync root")
    }

    /// `Connection::open`: `CfConnectSyncRoot` with the fetch/cancel
    /// callback table; `context` is the workspace, kept alive for the
    /// connection's lifetime.
    public func connect(workspace: Workspace) async throws -> CloudFilesConnection {
      let root = await workspace.root()
      let normalized = root.standardizedFileURL.path(percentEncoded: false)
      if !syncRoots.contains(normalized) {
        syncRoots.append(normalized)
      }
      let context = Unmanaged.passRetained(workspace).toOpaque()
      var operations = cairn_cf_ops(
        on_fetch_data: cairnCfFetchData,
        on_fetch_placeholders: cairnCfFetchPlaceholders,
        on_cancel: cairnCfCancel)
      var connection: OpaquePointer?
      let status = root.path.withCString(encodedAs: UTF16.self) { path in
        cairn_cf_connect(path, &operations, context, &connection)
      }
      guard status >= 0, let connection else {
        Unmanaged<Workspace>.fromOpaque(context).release()
        throw ClientError("connect \(root.path(percentEncoded: false)): status \(status)")
      }
      return CloudFilesConnection(connection: connection, context: context)
    }

    /// `changed`: nothing to signal — Windows watches the sync root.
    public func changed(workspace: Workspace) async {}

    /// `create_placeholders`.
    public func createPlaceholders(in directory: URL, entries: [ViewEntry]) async throws {
      if entries.isEmpty { return }
      let dir = try repositoryDirectory(directory)
      let wire = PlaceholderWire(dir: dir, entries: entries)
      var done: UInt32 = 0
      let status = directory.path.withCString(encodedAs: UTF16.self) { path in
        wire.names.withUnsafeBufferPointer { names in
          wire.identities.withUnsafeBufferPointer { identities in
            wire.nameOffsets.withUnsafeBufferPointer { nameOffsets in
              wire.identityOffsets.withUnsafeBufferPointer { identityOffsets in
                wire.metas.withUnsafeBufferPointer { metas in
                  cairn_cf_create_placeholders(
                    path, names.baseAddress, nameOffsets.baseAddress,
                    identities.baseAddress, identityOffsets.baseAddress,
                    metas.baseAddress, UInt32(entries.count), &done)
                }
              }
            }
          }
        }
      }
      guard status >= 0 else {
        throw ClientError(
          "create placeholders in \(directory.path(percentEncoded: false)): status \(status)")
      }
    }

    /// `fill_dir`: placeholders for the entries not on disk yet, then the
    /// folder marked populated so Windows does not ask for it again.
    public func fillDirectory(_ directory: URL, entries: [ViewEntry]) async throws {
      let missing = entries.filter { entry in
        !FileManager.default.fileExists(
          atPath: directory.appendingPathComponent(entry.name).path(percentEncoded: false))
      }
      try await createPlaceholders(in: directory, entries: missing)
      let dir = try repositoryDirectory(directory)
      let status = directory.path.withCString(encodedAs: UTF16.self) { path in
        cairn_cf_disable_on_demand_population(path)
      }
      // The sync root itself is not a placeholder; nothing to mark there.
      if status < 0 && !dir.isEmpty {
        throw ClientError(
          "mark \(directory.path(percentEncoded: false)) filled: status \(status)")
      }
    }

    /// `update_file`: an unedited file becomes a placeholder for `entry`
    /// again, downloaded the next time something reads it. The `fetch`
    /// fallback is unused — a dehydrated placeholder carries no contents.
    public func updateFile(
      at file: URL, path: String, entry: ViewEntry,
      fetch: @Sendable () async throws -> Data
    ) async throws {
      var meta = cloudMetadata(entry)
      let identity = fileIdentity(entry.id)
      let status = file.path.withCString(encodedAs: UTF16.self) { fullPath in
        identity.withUnsafeBufferPointer { bytes in
          cairn_cf_update_placeholder(
            fullPath, &meta, bytes.baseAddress, UInt32(bytes.count))
        }
      }
      guard status >= 0 else {
        throw ClientError("update \(file.path(percentEncoded: false)): status \(status)")
      }
    }

    /// `is_dehydrated`: a placeholder whose contents were never
    /// downloaded, so it cannot have been edited.
    public nonisolated func isDehydrated(file: URL, metadata: FileStat) -> Bool {
      file.path.withCString(encodedAs: UTF16.self) { path in
        cairn_cf_is_dehydrated(path) == 1
      }
    }
  }

  /// `cloud.rs`'s `Connection`: Windows calls into the workspace until
  /// `CfDisconnectSyncRoot`; the workspace reference goes with it.
  public final class CloudFilesConnection: ProjectionConnection {
    private let connection: OpaquePointer
    private let context: UnsafeMutableRawPointer

    init(connection: OpaquePointer, context: UnsafeMutableRawPointer) {
      self.connection = connection
      self.context = context
    }

    deinit {
      _ = cairn_cf_disconnect(connection)
      Unmanaged<Workspace>.fromOpaque(context).release()
    }
  }

#endif
