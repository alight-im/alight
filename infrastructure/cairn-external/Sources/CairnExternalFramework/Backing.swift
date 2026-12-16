//! Unix workspace backing files, shown through FUSE on Linux and the native
//! replicated File Provider on macOS. The system provider owns its visible
//! CloudStorage directory; Cairn keeps local metadata and edits in this
//! backing folder.
//!
//! The backing folder (`~/.cairn/workspaces/<id>.files`) holds the real
//! files, laid out like the repository, and fills on demand:
//!
//! - A folder whose entries are not on disk yet carries the `user.cairn.dir`
//!   attribute. Looking inside it lists the folder at the workspace's base
//!   and writes its entries.
//! - A file whose contents never came down is a placeholder: a sparse file
//!   of the right size carrying `user.cairn.blob` (its blob id). Opening it
//!   downloads the contents, written aside and renamed over, so it is never
//!   seen half written. One download per file at a time.
//!
//! The daemon reads and writes the backing folder directly (status, push,
//! sync), never through the mount.
//!
//! Port of `client/src/backing.rs`.

import CairnAPIExternalFramework
import Dispatch
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
  import CairnFuse
#endif

/// The extended attributes a backing folder uses — `backing.rs`'s `BLOB`
/// and `UNFILLED`.
public enum BackingAttributes {
  /// On a placeholder file: the blob id of its contents.
  public static let blob = "user.cairn.blob"
  /// On a folder whose entries are not on disk yet.
  public static let unfilled = "user.cairn.dir"
}

// MARK: - libc
//
// The `Backing` actor's FUSE-shaped methods (`open`, `unlink`, `rmdir`,
// `rename`, `symlink`, `readlink`) shadow the C calls inside the type;
// these qualify through to libc regardless of the calling scope.

/// `open(2)`, with or without a creation mode.
func posixOpen(_ path: String, _ flags: Int32, _ mode: mode_t? = nil) -> Int32 {
  #if canImport(Darwin)
    if let mode { return Darwin.open(path, flags, mode) }
    return Darwin.open(path, flags)
  #elseif canImport(Glibc)
    if let mode { return Glibc.open(path, flags, mode) }
    return Glibc.open(path, flags)
  #endif
}

/// `rename(2)`.
func posixRename(_ from: String, _ to: String) -> Int32 {
  #if canImport(Darwin)
    Darwin.rename(from, to)
  #elseif canImport(Glibc)
    Glibc.rename(from, to)
  #endif
}

/// `close(2)`.
@discardableResult
func posixClose(_ descriptor: Int32) -> Int32 {
  #if canImport(Darwin)
    Darwin.close(descriptor)
  #elseif canImport(Glibc)
    Glibc.close(descriptor)
  #endif
}

/// `unlink(2)`.
func posixUnlink(_ path: String) -> Int32 {
  #if canImport(Darwin)
    Darwin.unlink(path)
  #elseif canImport(Glibc)
    Glibc.unlink(path)
  #endif
}

/// `rmdir(2)`.
func posixRmdir(_ path: String) -> Int32 {
  #if canImport(Darwin)
    Darwin.rmdir(path)
  #elseif canImport(Glibc)
    Glibc.rmdir(path)
  #endif
}

/// `symlink(2)`.
func posixSymlink(_ target: String, _ link: String) -> Int32 {
  #if canImport(Darwin)
    Darwin.symlink(target, link)
  #elseif canImport(Glibc)
    Glibc.symlink(target, link)
  #endif
}

/// `readlink(2)`: the link's target into `buffer`; its size or -1.
func posixReadlink(_ path: String, into buffer: UnsafeMutablePointer<CChar>, count: Int) -> Int {
  #if canImport(Darwin)
    Darwin.readlink(path, buffer, count)
  #elseif canImport(Glibc)
    Glibc.readlink(path, buffer, count)
  #endif
}

// MARK: - extended attributes

/// `xattr::get`: the attribute's bytes, or `nil` when unset or unreadable.
func getXattr(_ path: URL, _ name: String) -> Data? {
  path.path(percentEncoded: false).withCString { pathString in
    name.withCString { nameString in
      #if canImport(Darwin)
        let size = getxattr(pathString, nameString, nil, 0, 0, 0)
        guard size >= 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let read = buffer.withUnsafeMutableBufferPointer { pointer in
          getxattr(pathString, nameString, pointer.baseAddress, size, 0, 0)
        }
        guard read == size else { return nil }
        return Data(buffer)
      #elseif canImport(Glibc)
        let size = cairn_linux_getxattr(pathString, nameString, nil, 0)
        guard size >= 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let read = buffer.withUnsafeMutableBufferPointer { pointer in
          cairn_linux_getxattr(pathString, nameString, pointer.baseAddress, size)
        }
        guard read == size else { return nil }
        return Data(buffer)
      #else
        return nil
      #endif
    }
  }
}

/// `xattr::set`.
func setXattr(_ path: URL, _ name: String, _ value: Data) throws {
  let result = path.path(percentEncoded: false).withCString { pathString in
    name.withCString { nameString in
      value.withUnsafeBytes { bytes in
        #if canImport(Darwin)
          return setxattr(pathString, nameString, bytes.baseAddress, bytes.count, 0, 0)
        #elseif canImport(Glibc)
          return cairn_linux_setxattr(pathString, nameString, bytes.baseAddress, bytes.count, 0)
        #else
          return -1 as Int32
        #endif
      }
    }
  }
  guard result == 0 else {
    throw posixFailure("set attribute on", path: path)
  }
}

/// `xattr::remove`; `false` when it could not be removed (usually: not set).
@discardableResult
func removeXattr(_ path: URL, _ name: String) -> Bool {
  path.path(percentEncoded: false).withCString { pathString in
    name.withCString { nameString in
      #if canImport(Darwin)
        return removexattr(pathString, nameString, 0) == 0
      #elseif canImport(Glibc)
        return cairn_linux_removexattr(pathString, nameString) == 0
      #else
        return false
      #endif
    }
  }
}

/// `xattr::list`: the attribute names on `path`.
func listXattrs(_ path: URL) throws -> [String] {
  let size = path.path(percentEncoded: false).withCString { pathString in
    #if canImport(Darwin)
      return listxattr(pathString, nil, 0, 0)
    #elseif canImport(Glibc)
      return cairn_linux_listxattr(pathString, nil, 0)
    #else
      return -1 as Int
    #endif
  }
  guard size >= 0 else {
    throw posixFailure("list attributes of", path: path)
  }
  if size == 0 { return [] }
  var buffer = [UInt8](repeating: 0, count: size)
  let read = buffer.withUnsafeMutableBufferPointer { pointer in
    path.path(percentEncoded: false).withCString { pathString in
      #if canImport(Darwin)
        return listxattr(pathString, pointer.baseAddress, size, 0)
      #elseif canImport(Glibc)
        return cairn_linux_listxattr(pathString, pointer.baseAddress, size)
      #else
        return -1 as Int
      #endif
    }
  }
  guard read == size else {
    throw posixFailure("list attributes of", path: path)
  }
  return buffer[..<size].split(separator: 0).compactMap {
    String(bytes: $0, encoding: .utf8)
  }
}

/// `backing::has`: whether the attribute is set.
public func hasXattr(_ path: URL, _ name: String) -> Bool {
  getXattr(path, name) != nil
}

#if canImport(Darwin)
  // MARK: - APFS copy-on-write clones (macOS)

  // macOS File Provider owns a separate visible inode for every hydrated
  // file. Cloning APFS extents instead of copying bytes lets its visible
  // files and the daemon's backing shadow share physical storage until
  // either is modified. These must be copies (not hard links): the system
  // is allowed to modify or replace the visible inode independently of
  // Cairn's shadow.

  /// `clonefile`, or `std::fs::copy` where cloning is unsupported,
  /// cross-device or sandbox-rejected — `backing.rs`'s `clone_or_copy`.
  public func cloneOrCopy(source: URL, destination: URL) throws {
    let from = source.path(percentEncoded: false)
    let to = destination.path(percentEncoded: false)
    if clonefile(from, to, 0) == 0 {
      return
    }
    let failure = errno
    if failure == EPERM || failure == EACCES || failure == EXDEV || failure == EINVAL
      || failure == EOPNOTSUPP || failure == ENOSYS
    {
      do {
        try FileManager.default.copyItem(atPath: from, toPath: to)
      } catch {
        throw posixFailure("copy", path: destination)
      }
      return
    }
    throw ClientError("clone \(from)", underlying: ClientError(String(cString: strerror(failure))))
  }

  /// Publish a File Provider edit atomically, preserving the former
  /// contents on failure — `backing.rs`'s `replace_with_clone`. The stage
  /// name is already excluded from Cairn's change scanner.
  public func replaceWithClone(source: URL, destination: URL) throws {
    let name = destination.lastPathComponent
    let stage = destination.deletingLastPathComponent()
      .appendingPathComponent(".\(name).\(String(format: "%016x", UInt64.random(in: .min ... .max))).cairn-tmp")
    do {
      try cloneOrCopy(source: source, destination: stage)
      if rename(stage.path(percentEncoded: false), destination.path(percentEncoded: false)) != 0 {
        throw posixFailure("put", path: destination)
      }
    } catch {
      do {
        try FileManager.default.removeItem(at: stage)
      } catch {
        noteFailure("remove stage file", error)
      }
      throw error
    }
  }

  /// `backing.rs`'s `DedupeStats`: what a dedupe run did or would do.
  public struct DedupeStats: Sendable, Equatable {
    /// Files compared.
    public var scanned: UInt64 = 0
    /// Files that were byte-identical.
    public var matched: UInt64 = 0
    /// Files that now share extents (0 on a dry run).
    public var shared: UInt64 = 0
    /// Bytes the matches or shares covered.
    public var bytes: UInt64 = 0

    public init() {}
  }

  /// Reclaim previously duplicated File Provider data by sharing APFS
  /// extents — `backing.rs`'s `dedupe_workspace`. Both files remain
  /// independent inodes, so macOS can replace or edit the visible copy
  /// without ever changing the daemon's backing contents. Only old,
  /// byte-identical, ordinary files without xattrs are considered; live
  /// build outputs, placeholders, symlinks and mismatched files stay put.
  public func dedupeWorkspace(
    visible: URL, shadow: URL, paths: [String], minAgeSeconds: UInt64, apply: Bool
  ) throws -> DedupeStats {
    var stats = DedupeStats()
    let roots = paths.isEmpty ? [""] : paths
    for relative in roots {
      if !relative.isEmpty
        && !relative.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." })
      {
        throw ClientError(
          "storage optimization path must be relative and must not contain `..`: \(relative)")
      }
      try dedupeTree(
        visible: diskPath(visible, relative), shadow: diskPath(shadow, relative),
        minAgeSeconds: minAgeSeconds, apply: apply, stats: &stats)
    }
    return stats
  }

  private func dedupeTree(
    visible: URL, shadow: URL, minAgeSeconds: UInt64, apply: Bool, stats: inout DedupeStats
  ) throws {
    guard let sourceMetadata = try FileStat.lookup(visible),
      let destinationMetadata = try FileStat.lookup(shadow)
    else { return }
    if sourceMetadata.isDirectory && destinationMetadata.isDirectory {
      guard let names = listDirectory(visible) else { return }
      for name in names {
        try dedupeTree(
          visible: visible.appendingPathComponent(name),
          shadow: shadow.appendingPathComponent(name),
          minAgeSeconds: minAgeSeconds, apply: apply, stats: &stats)
      }
      return
    }
    guard sourceMetadata.isFile, destinationMetadata.isFile, sourceMetadata.size != 0,
      sourceMetadata.size == destinationMetadata.size
    else { return }
    stats.scanned += 1
    let now = Date()
    func stale(_ meta: FileStat) -> Bool {
      now.timeIntervalSince(meta.modifiedDate) >= Double(minAgeSeconds)
    }
    guard stale(sourceMetadata), stale(destinationMetadata),
      (try listXattrs(visible)).isEmpty, (try listXattrs(shadow)).isEmpty,
      !hasXattr(shadow, BackingAttributes.blob)
    else { return }
    guard try equalContents(visible, shadow, size: sourceMetadata.size) else { return }
    stats.matched += 1
    if !apply {
      stats.bytes += sourceMetadata.size
      return
    }
    let name = shadow.lastPathComponent
    let stage = shadow.deletingLastPathComponent()
      .appendingPathComponent(".\(name).\(String(format: "%016x", UInt64.random(in: .min ... .max))).cairn-tmp")
    do {
      // Do not fall back to a normal byte copy: that would reclaim nothing.
      if clonefile(
        visible.path(percentEncoded: false), stage.path(percentEncoded: false), 0) != 0
      {
        throw posixFailure("clone", path: stage)
      }
      if chmod(stage.path(percentEncoded: false), mode_t(destinationMetadata.mode)) != 0 {
        throw posixFailure("set mode of", path: stage)
      }
      try setTimes(
        stage, accessed: destinationMetadata.accessedDate,
        modified: destinationMetadata.modifiedDate)
      func sameIdentity(_ old: FileStat, _ now: FileStat?) -> Bool {
        guard let now else { return false }
        return old.inode == now.inode && old.size == now.size
          && old.modifiedSeconds == now.modifiedSeconds
          && old.modifiedNanoseconds == now.modifiedNanoseconds
          && old.changedSeconds == now.changedSeconds
          && old.changedNanoseconds == now.changedNanoseconds
      }
      guard sameIdentity(sourceMetadata, try FileStat.lookup(visible)),
        sameIdentity(destinationMetadata, try FileStat.lookup(shadow))
      else {
        try FileManager.default.removeItem(at: stage)
        return
      }
      if rename(stage.path(percentEncoded: false), shadow.path(percentEncoded: false)) != 0 {
        throw posixFailure("put", path: shadow)
      }
      // The stage is the shadow now; the catch's cleanup just finds it gone.
    } catch {
      do {
        try FileManager.default.removeItem(at: stage)
      } catch {
        noteFailure("remove stage file", error)
      }
      throw error
    }
    stats.shared += 1
    stats.bytes += sourceMetadata.size
  }

  /// `equal_contents`: `size` bytes, compared 128 KiB at a time.
  private func equalContents(_ left: URL, _ right: URL, size: UInt64) throws -> Bool {
    let chunk = 128 << 10
    var remaining = size
    do {
      let leftHandle = try FileHandle(forReadingFrom: left)
      let rightHandle = try FileHandle(forReadingFrom: right)
      defer {
        do {
          try leftHandle.close()
        } catch {
          noteFailure("close \(left.path(percentEncoded: false))", error)
        }
        do {
          try rightHandle.close()
        } catch {
          noteFailure("close \(right.path(percentEncoded: false))", error)
        }
      }
      while remaining > 0 {
        let count = Int(min(remaining, UInt64(chunk)))
        guard let leftBytes = try leftHandle.read(upToCount: count), leftBytes.count == count,
          let rightBytes = try rightHandle.read(upToCount: count), rightBytes.count == count
        else {
          return false
        }
        if leftBytes != rightBytes { return false }
        remaining -= UInt64(count)
      }
    } catch {
      throw posixFailure("compare", path: left)
    }
    return true
  }
#endif

// MARK: - the platform calls, shared

/// A new workspace's backing folder, its root not filled yet —
/// `backing.rs`'s `register`.
func registerBacking(store: LocalStore, id workspaceId: String) throws -> URL {
  let files = store.workspacesDirectory.appendingPathComponent(
    "\(workspaceId).files", isDirectory: true)
  do {
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
  } catch {
    throw ClientError("create \(files.path(percentEncoded: false))", underlying: error)
  }
  if (listDirectory(files) ?? []).isEmpty {
    do {
      try setXattr(files, BackingAttributes.unfilled, Data())
    } catch {
      throw ClientError(
        "mark the workspace unfilled (does this file system keep extended attributes?)",
        underlying: error)
    }
  }
  return files
}

/// Lets a workspace go (its mount already gone): what was downloaded or
/// written moves into `root`, placeholders are dropped — `backing.rs`'s
/// `release`.
func releaseBacking(root: URL, files: URL?) throws {
  guard let files, FileManager.default.fileExists(atPath: files.path(percentEncoded: false))
  else { return }
  do {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  } catch {
    throw posixFailure("create", path: root)
  }
  // The backing tree also contains remote placeholders. Strip them before
  // restoring local edits, especially when the requested folder is on a
  // different volume and a copy is needed instead of an atomic rename.
  _ = try dropPlaceholders(in: files)
  try clearProviderAttributes(under: files)
  let entries = listDirectory(files) ?? []
  let collisions = entries.map { root.appendingPathComponent($0) }
    .filter { pathExistsOnDisk($0) }
  if let first = collisions.first {
    throw ClientError(
      "cannot restore Cairn workspace data because \(first.path(percentEncoded: false)) already exists; the remaining local data is preserved at \(files.path(percentEncoded: false))")
  }
  for name in entries {
    let from = files.appendingPathComponent(name)
    let to = root.appendingPathComponent(name)
    do {
      try moveEntry(from, to)
    } catch {
      throw ClientError(
        "move \(from.path(percentEncoded: false)) into \(root.path(percentEncoded: false))",
        underlying: error)
    }
  }
  do {
    try FileManager.default.removeItem(at: files)
  } catch {
    throw posixFailure("remove", path: files)
  }
  removeProjectionSidecars(of: files)
}

/// Removes the files a projection keeps beside a workspace's backing:
/// `<backing>.inodes` (its inode journal) and `<backing>.port`. Either may
/// never have existed (a backing is not necessarily a live projection), and
/// absence is the state this cleanup wants, not a failure worth logging.
/// An unmount calls it for every workspace: the journal of one served from
/// its own folder sits beside that folder, and was left behind (2026-12-16).
func removeProjectionSidecars(of backing: URL) {
  for (file, label) in [
    (siblingURL(backing, extension: "inodes"), "remove inode journal"),
    (siblingURL(backing, extension: "port"), "remove port file"),
  ] {
    if posixUnlink(file.path(percentEncoded: false)) != 0 && errno != ENOENT {
      noteFailure(label, posixFailure("remove", path: file))
    }
  }
}

/// `files.with_extension(ext)`: the sibling file the directory `files`
/// gets when its extension becomes `ext`. `files` is a directory URL, so
/// `deletingPathExtension`/`appendingPathExtension` on it keeps the
/// trailing slash and hands back a directory URL — opening that as a file
/// fails with `ENOTDIR`. Strip the slash and rebuild it as a file URL
/// (`isDirectory: false`, or `fileURLWithPath:` sniffs the real folder
/// and turns the flag back on).
func siblingURL(_ files: URL, extension ext: String) -> URL {
  var path = files.path(percentEncoded: false)
  while path.hasSuffix("/") {
    path.removeLast()
  }
  return URL(fileURLWithPath: path, isDirectory: false)
    .deletingPathExtension()
    .appendingPathExtension(ext)
}

/// `clear_provider_attrs`: the workspace's markers off every entry,
/// recursively.
private func clearProviderAttributes(under dir: URL) throws {
  guard let metadata = try FileStat.lookup(dir) else { return }
  if metadata.isDirectory {
    guard let names = listDirectory(dir) else { return }
    for name in names {
      try clearProviderAttributes(under: dir.appendingPathComponent(name))
    }
    if hasXattr(dir, BackingAttributes.unfilled) {
      do {
        try setXattrOff(dir, BackingAttributes.unfilled)
      } catch {
        throw posixFailure("remove attribute of", path: dir)
      }
    }
  } else if hasXattr(dir, BackingAttributes.blob) {
    do {
      try setXattrOff(dir, BackingAttributes.blob)
    } catch {
      throw posixFailure("remove attribute of", path: dir)
    }
  }
}

/// `removeXattr` as a throwing call, for places that need the errno.
private func setXattrOff(_ path: URL, _ name: String) throws {
  let result = path.path(percentEncoded: false).withCString { pathString in
    name.withCString { nameString in
      #if canImport(Darwin)
        return removexattr(pathString, nameString, 0)
      #elseif canImport(Glibc)
        return cairn_linux_removexattr(pathString, nameString)
      #else
        return -1 as Int32
      #endif
    }
  }
  guard result == 0 else {
    throw posixFailure("remove attribute of", path: path)
  }
}

/// `move_entry`: `rename`, and a copy across file systems when it has to.
private func moveEntry(_ from: URL, _ to: URL) throws {
  if rename(from.path(percentEncoded: false), to.path(percentEncoded: false)) == 0 {
    return
  }
  let failure = errno
  if failure != EXDEV {
    throw posixFailure("move", path: to)
  }
  do {
    try copyEntry(from, to)
  } catch {
    do {
      try removeEntry(to)
    } catch {
      noteFailure("remove partial copy", error)
    }
    throw ClientError("copy workspace data across file systems", underlying: error)
  }
  do {
    try removeEntry(from)
  } catch {
    throw ClientError("remove workspace data after copying", underlying: error)
  }
}

/// `copy_entry`: a file, folder, or symlink, xattrs included.
private func copyEntry(_ from: URL, _ to: URL) throws {
  guard let metadata = try FileStat.lookup(from) else {
    throw ClientError("cannot restore a workspace entry that is gone: \(from.path(percentEncoded: false))")
  }
  if metadata.isDirectory {
    do {
      try FileManager.default.createDirectory(at: to, withIntermediateDirectories: false)
    } catch {
      throw posixFailure("create", path: to)
    }
    try copyAttributes(from, to)
    for name in listDirectory(from) ?? [] {
      try copyEntry(from.appendingPathComponent(name), to.appendingPathComponent(name))
    }
    if chmod(to.path(percentEncoded: false), mode_t(metadata.mode)) != 0 {
      throw posixFailure("set mode of", path: to)
    }
  } else if metadata.isFile, isPlaceholder(from, metadata),
    let blob = getXattr(from, BackingAttributes.blob).flatMap({ String(data: $0, encoding: .utf8) })
  {
    // A placeholder holds no bytes. Copying it as a file wrote its size in
    // NUL bytes across file systems and then copied its marker onto them:
    // a zero-filled file that every scan took for an edit (2026-12-14).
    // It moves as what it is, a new sparse placeholder of the same blob.
    try writeSparsePlaceholder(
      to, blob: blob, size: metadata.size, executable: metadata.isExecutable)
    try copyAttributes(from, to)
    if chmod(to.path(percentEncoded: false), mode_t(metadata.mode)) != 0 {
      throw posixFailure("set mode of", path: to)
    }
  } else if metadata.isFile {
    do {
      try FileManager.default.copyItem(at: from, to: to)
    } catch {
      throw posixFailure("copy", path: to)
    }
    try copyAttributes(from, to)
  } else if metadata.isSymbolicLink {
    var buffer = [CChar](repeating: 0, count: 8192)
    let count = readlink(
      from.path(percentEncoded: false), &buffer, buffer.count)
    guard count >= 0 else {
      throw posixFailure("read link", path: from)
    }
    let target = String(decoding: buffer[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    if symlink(target, to.path(percentEncoded: false)) != 0 {
      throw posixFailure("link", path: to)
    }
    try copyAttributes(from, to)
  } else {
    throw ClientError(
      "cannot restore unsupported workspace file type at \(from.path(percentEncoded: false))")
  }
}

/// `copy_xattrs`.
private func copyAttributes(_ from: URL, _ to: URL) throws {
  for name in try listXattrs(from) {
    if let value = getXattr(from, name) {
      try setXattr(to, name, value)
    }
  }
}

/// `remove_entry`: a file or a whole folder.
private func removeEntry(_ path: URL) throws {
  guard try FileStat.lookup(path) != nil else { return }
  do {
    try FileManager.default.removeItem(at: path)
  } catch {
    throw posixFailure("remove", path: path)
  }
}

/// `drop_placeholders`: remote placeholders out of the tree; answers
/// whether everything left is gone too (an unfilled folder removed).
private func dropPlaceholders(in dir: URL) throws -> Bool {
  var empty = true
  guard let names = listDirectory(dir) else { return true }
  for name in names {
    let child = dir.appendingPathComponent(name)
    guard let metadata = try FileStat.lookup(child) else { continue }
    if metadata.isDirectory {
      let unfilled = hasXattr(child, BackingAttributes.unfilled)
      if try dropPlaceholders(in: child), unfilled {
        _ = rmdir(child.path(percentEncoded: false))
        continue
      }
    } else if isPlaceholder(child, metadata) {
      if unlink(child.path(percentEncoded: false)) != 0 {
        throw posixFailure("remove", path: child)
      }
      continue
    }
    empty = false
  }
  return empty
}

/// `create_placeholders`: the entries of a folder, as placeholders on disk.
func writePlaceholders(in dirFull: URL, entries: [ViewEntry]) throws {
  do {
    try FileManager.default.createDirectory(at: dirFull, withIntermediateDirectories: true)
  } catch {
    throw posixFailure("create", path: dirFull)
  }
  for entry in entries {
    try writePlaceholder(dirFull.appendingPathComponent(entry.name), entry)
  }
}

/// `fill_dir`: writes a folder's entries (from the daemon).
func fillBackingDirectory(_ dirFull: URL, entries: [ViewEntry]) throws {
  try writePlaceholders(in: dirFull, entries: entries)
  removeXattr(dirFull, BackingAttributes.unfilled)
}

/// `update_file`: repoints a file nobody changed here at new contents.
func updateBackingFile(at full: URL, entry: ViewEntry) throws {
  if entry.isLink, let target = entry.linkTarget {
    try writeLink(full, target: target)
    return
  }
  if let metadata = try FileStat.lookupFollowing(full), metadata.isFile {
    if unlink(full.path(percentEncoded: false)) != 0 {
      throw posixFailure("remove", path: full)
    }
  }
  try writePlaceholder(full, entry)
}

/// `backing.rs`'s `is_dehydrated`: a placeholder whose contents never came
/// down (see ``isPlaceholder(_:_:)``).
func backingIsDehydrated(_ path: URL, _ metadata: FileStat) -> Bool {
  isPlaceholder(path, metadata)
}

/// Whether the file at `path` is a placeholder Cairn wrote: it carries the
/// blob marker and the file system holds none of its bytes.
///
/// The marker alone proves nothing about the contents. Copies carry
/// extended attributes (Finder, `cp`, `cp -p`, `rsync -X`), so a file
/// copied from another workspace arrives marked; and writing into a
/// placeholder keeps its marker. Such a file holds the user's work: it
/// must show in status and push, and must never be removed, repointed or
/// overwritten as a placeholder would be. Cairn makes every placeholder
/// sparse (`ftruncate`, no data written), so one that holds data is not
/// one, whatever its attributes say. (An empty marked file stays a
/// placeholder: a placeholder whose size was not known is made empty.)
func isPlaceholder(_ path: URL, _ metadata: FileStat) -> Bool {
  metadata.isFile && metadata.allocatedBytes == 0 && hasXattr(path, BackingAttributes.blob)
}

/// `symlink_metadata(...).is_ok()` — anything at `path`, even a broken link.
func pathExistsOnDisk(_ path: URL) -> Bool {
  do {
    return try FileStat.lookup(path) != nil
  } catch {
    return false
  }
}

/// One entry on disk that downloads when opened; kept if already there —
/// `backing.rs`'s `placeholder`.
private func writePlaceholder(_ full: URL, _ entry: ViewEntry) throws {
  if pathExistsOnDisk(full) {
    return
  }
  if entry.isLink {
    guard let target = entry.linkTarget else {
      throw ClientError("\(full.path(percentEncoded: false)): the link's target was not fetched")
    }
    try writeLink(full, target: target)
    return
  }
  if entry.isDirectory {
    do {
      try FileManager.default.createDirectory(at: full, withIntermediateDirectories: false)
    } catch {
      throw ClientError("create \(full.path(percentEncoded: false))", underlying: error)
    }
    try setXattr(full, BackingAttributes.unfilled, Data(entry.id.utf8))
  } else {
    try writeSparsePlaceholder(
      full, blob: entry.id, size: entry.size ?? 0, executable: entry.executable)
  }
}

/// Creates a new placeholder file at `full`: `size` bytes, none of them
/// written (sparse), marked with `blob`. The only way Cairn makes one, so
/// every placeholder satisfies ``isPlaceholder(_:_:)``. The sparse file is
/// linked into place only after its marker is on it: a crash or failure in
/// the middle must never leave an unmarked zero-filled file that reads as
/// user data.
func writeSparsePlaceholder(_ full: URL, blob: String, size: UInt64, executable: Bool) throws {
  let name = full.lastPathComponent
  let temporary = full.deletingLastPathComponent()
    .appendingPathComponent(".\(name).\(randomSuffix()).cairn-tmp", isDirectory: false)
  let temporaryPath = temporary.path(percentEncoded: false)
  let fullPath = full.path(percentEncoded: false)
  var descriptor = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL, 0o666)
  guard descriptor >= 0 else {
    throw ClientError("create \(fullPath)", underlying: posixError())
  }
  var linked = false
  defer {
    if descriptor >= 0 { close(descriptor) }
    if !linked { unlink(temporaryPath) }
  }
  if ftruncate(descriptor, off_t(size)) != 0 {
    throw posixFailure("size", path: full)
  }
  if fchmod(descriptor, mode_t(executable ? 0o755 : 0o644)) != 0 {
    throw posixFailure("set mode of", path: full)
  }
  try setXattr(temporary, BackingAttributes.blob, Data(blob.utf8))
  close(descriptor)
  descriptor = -1
  // A hard-link attach is atomic and fails when the destination exists,
  // unlike rename, so the placeholder cannot replace work that won the race.
  if link(temporaryPath, fullPath) != 0 {
    throw ClientError("create \(fullPath)", underlying: posixError())
  }
  linked = true
  unlink(temporaryPath)
}

/// `errno` as a `ClientError`.
func posixError() -> ClientError {
  ClientError(String(cString: strerror(errno)))
}

// MARK: - bounded waits
//
// A file system front end (FUSE, FSKit) answers the kernel: whatever a
// network operation does, the caller in the kernel must hear an answer
// within a bounded time. An unbounded wait puts the calling process in an
// uninterruptible sleep — a `rm -rf` of a build tree was observed wedged
// that way for half an hour, unkillable, because folder fills retried a
// dead server for minutes each — and enough of them wedge everything the
// mount serves. The operations below therefore never wait on the network
// without a bound: past it, the kernel hears ETIMEDOUT and the work, still
// finishing in the background, is dropped.

/// How long the network operations a file system front end serves may
/// wait. Everything here is a bound, never a target: the operation
/// answering in milliseconds is the ordinary case, the bound only decides
/// when a silence becomes an error the kernel can hear.
public struct MountNetworkTimeouts: Sendable {
  /// The longest one folder's listing may keep a caller waiting. A
  /// listing is a few kilobytes of metadata; one that has not arrived in
  /// a minute means the server is not answering at all.
  public var listing: Duration
  /// The least a blob's download may wait, however small the blob.
  public var blobFloor: Duration
  /// The rate a blob download is allowed at worst: the wait scales with
  /// the blob's size at this rate, so a large file on a slow link
  /// completes while a dead server still fails its reads.
  public var blobBytesPerSecond: UInt64
  /// After a timeout, how long every operation fails fast before one
  /// probe tests the server again.
  public var serverDownCooldown: Duration

  public init(
    listing: Duration = .seconds(60),
    blobFloor: Duration = .seconds(90),
    blobBytesPerSecond: UInt64 = 256 * 1024,
    serverDownCooldown: Duration = .seconds(10)
  ) {
    self.listing = listing
    self.blobFloor = blobFloor
    self.blobBytesPerSecond = blobBytesPerSecond
    self.serverDownCooldown = serverDownCooldown
  }

  /// The longest the download of a blob of `size` bytes may wait: the
  /// floor for small files, the scaled wait once it is longer.
  func blob(size: UInt64) -> Duration {
    guard blobBytesPerSecond > 0 else { return blobFloor }
    let scaled = Duration.seconds(size / blobBytesPerSecond)
    return scaled > blobFloor ? scaled : blobFloor
  }
}

/// One answer of a race: the first `finish` wins, later ones are dropped.
/// The waiter is resumed exactly once even when the race is already lost
/// by the time it starts waiting.
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var outcome: Result<Value, any Error>?
  private var waiters: [CheckedContinuation<Result<Value, any Error>, Never>] = []

  func finish(_ result: Result<Value, any Error>) {
    lock.lock()
    guard outcome == nil else {
      lock.unlock()
      return
    }
    outcome = result
    let resumed = waiters
    waiters = []
    lock.unlock()
    for waiter in resumed {
      waiter.resume(returning: result)
    }
  }

  func value() async -> Result<Value, any Error> {
    await withCheckedContinuation { continuation in
      lock.lock()
      if let outcome {
        lock.unlock()
        continuation.resume(returning: outcome)
      } else {
        waiters.append(continuation)
        lock.unlock()
      }
    }
  }
}

/// `duration` from now as a dispatch deadline, clamped only where the
/// machine representation cannot hold it. The watchdogs using this must
/// keep their meaning at the small durations mount operations use; the
/// clamp is overflow protection, never the intended timeout.
func dispatchDeadline(after duration: Duration) -> DispatchTime {
  let components = duration.components
  guard components.seconds > 0 || components.attoseconds > 0 else { return DispatchTime.now() }
  let nanosecondPart = components.attoseconds / 1_000_000_000
  let nanosecondsPerSecond: Int64 = 1_000_000_000
  let maximum = Int64(Int.max)
  guard components.seconds < (maximum - nanosecondPart) / nanosecondsPerSecond else {
    return DispatchTime.now() + .nanoseconds(Int.max)
  }
  return DispatchTime.now()
    + .nanoseconds(Int(components.seconds * nanosecondsPerSecond + nanosecondPart))
}

/// `body` with a hard upper bound on the wait: past `limit` the caller
/// gets `timeout` even if the work never answers. The worker is cancelled
/// then — every wait inside it is cancellable (a request, a sleep) — but
/// the caller does not depend on that: whatever a stuck worker still does
/// finishes in the background and is dropped, so even a wait that cannot
/// be cancelled never again wedges the kernel caller.
///
/// The watchdog is a dispatch timer, not another task on Swift's
/// cooperative executor. A worker stuck in a synchronous kernel call keeps
/// its cooperative thread; enough of those would otherwise starve the very
/// timeout task meant to bound them, recreating the uninterruptible wedge
/// one level up.
func withinBoundedWait<T: Sendable, Timeout: Error & Sendable>(
  _ limit: Duration, timeout failure: Timeout,
  _ body: @escaping @Sendable () async throws -> T
) async throws -> T {
  let once = ResumeOnce<T>()
  let worker = Task {
    do {
      once.finish(.success(try await body()))
    } catch {
      once.finish(.failure(error))
    }
  }
  let watchdog = DispatchWorkItem {
    worker.cancel()
    once.finish(.failure(failure))
  }
  DispatchQueue.global(qos: .userInitiated).asyncAfter(
    deadline: dispatchDeadline(after: limit), execute: watchdog)
  let result = await once.value()
  watchdog.cancel()
  return try result.get()
}

/// A mount's memory of whether the server answers, shared by every
/// operation the file system front end serves. When the server stops
/// answering, the first operation pays the bounded wait; everything behind
/// it fails fast instead of each paying it again — a `rm -rf` over a tree
/// of unfilled folders errors through in seconds rather than costing one
/// full timeout per folder — and one probe at a time tests recovery, so a
/// server that is back is used again without a restart.
private actor MountServerState {
  /// The earliest a probe may try again; set when an operation times out.
  private var unreachableUntil: ContinuousClock.Instant?
  /// One probe at a time while the server is believed down.
  private var probeInFlight = false
  /// When the server last answered any operation of this mount.
  private var lastAnswer: ContinuousClock.Instant?

  /// How long after a timeout the server is tried only by probes.
  private let cooldown: Duration

  init(cooldown: Duration) {
    self.cooldown = cooldown
  }

  /// Whether the caller may start its network operation. While the server
  /// is believed down, everything fails fast until the cooldown passes;
  /// then one probe at a time may try, so recovery is noticed without a
  /// restart and a still-dead server costs one bounded wait per cooldown.
  func mayProceed() -> Bool {
    guard let until = unreachableUntil else { return true }
    guard !probeInFlight, ContinuousClock.now >= until else { return false }
    probeInFlight = true
    return true
  }

  /// The server answered — a success, or a prompt error it produced. The
  /// outage, if any, is over.
  func noteAnswered() {
    unreachableUntil = nil
    probeInFlight = false
    lastAnswer = ContinuousClock.now
  }

  /// An operation that started at `start` reached its bound without an
  /// answer. Only silence marks the server down: when it answered other
  /// operations meanwhile, this one was slow (a large download, a busy
  /// moment), and failing every other operation fast would turn one slow
  /// file into hundreds of failed ones.
  func noteTimedOut(waitingSince start: ContinuousClock.Instant) {
    probeInFlight = false
    if let lastAnswer, lastAnswer > start { return }
    unreachableUntil = ContinuousClock.now + cooldown
  }
}

// MARK: - inode numbers

/// How many locks guard downloads and fills (by path) — `backing.rs`'s
/// `STRIPES`.
private let backingStripes = 64

/// `backing.rs`'s `stripe`: the FNV-1a of a path, folded into a stripe.
/// Internal rather than private so tests can find two paths that share
/// a stripe.
func backingStripe(_ path: String) -> Int {
  Int(fnvHash(path) % UInt64(backingStripes))
}

/// Where an inode's contents are on disk.
public enum InodeLocation: Sendable, Equatable {
  /// At this repository path in the backing folder.
  case path(String)
  /// Removed from the workspace while still in use: kept under this name in
  /// the backing folder's orphan folder until the last user lets it go, the
  /// way a local file system keeps an open file's contents after `unlink`.
  case orphan(String)
}

/// Inode numbers for repository paths, both ways. The root is 1.
///
/// They are kept in a journal beside the backing folder (`<id>.inodes`,
/// one `number<TAB>path` line per change; a path of `-` forgets the
/// number), so a restarted daemon gives every file the number it had:
/// filesystem clients hold numbers in their file handles and keep working
/// across a restart. `backing.rs`'s `Inodes` — an actor because the
/// FUSE/File Provider front ends call in from many tasks.
///
/// Every numbered path is also indexed under its parent, so moving a folder
/// touches only the numbers under it: a build renames thousands of files,
/// and each rename must not cost a walk over every path the workspace ever
/// numbered. A hard link is a second name for the same number (kept in
/// memory only); an inode removed while still in use is an orphan until
/// it is let go.
public actor InodeJournal {
  /// Each number's own path (the first of its names).
  private var paths: [UInt64: String]
  /// Every numbered name, hard links included.
  private var numbers: [String: UInt64]
  /// A number's other names: hard links made after it.
  private var linkedNames: [UInt64: Set<String>] = [:]
  /// Numbered paths by their parent folder's path.
  private var childPaths: [String: Set<String>] = [:]
  /// Numbers whose last name was removed while still in use, with their
  /// file's name in the orphan folder.
  private var orphans: [UInt64: String] = [:]
  private var next: UInt64
  private var journal: FileHandle?
  private var journalFile: URL?
  private var lines: Int

  /// Replays the journal at `file` (created when missing); `nil` keeps the
  /// numbers in memory only.
  public init(journal file: URL?) {
    paths = [1: ""]
    numbers = ["": 1]
    next = 2
    lines = 0
    journal = nil
    journalFile = nil
    guard let file else { return }
    journalFile = file
    let text: String?
    do {
      text = try String(contentsOf: file, encoding: .utf8)
    } catch {
      text = nil
    }
    if let text {
      for line in text.split(separator: "\n") {
        guard let tab = line.firstIndex(of: "\t"),
          let number = UInt64(line[line.startIndex ..< tab]), number >= 2
        else { continue }
        let path = String(line[line.index(after: tab)...])
        if let old = paths.removeValue(forKey: number) {
          numbers.removeValue(forKey: old)
        }
        if path != "-" {
          if let other = numbers.updateValue(number, forKey: path) {
            paths.removeValue(forKey: other)
          }
          paths[number] = path
        }
        next = max(next, number + 1)
        lines += 1
      }
      for path in numbers.keys {
        var child = path
        while !child.isEmpty {
          let folder = parent(child)
          let (inserted, _) = childPaths[folder, default: []].insert(child)
          if !inserted { break }
          child = folder
        }
      }
    }
    // A journal mostly made of old changes is written again, compact.
    if lines > 4 * paths.count + 1000,
      let compacted = Self.makeCompactedJournal(file: file, paths: paths)
    {
      journal = compacted
      lines = paths.count
    }
    if journal == nil {
      do {
        journal = try FileHandle(forWritingTo: file)
      } catch {
        journal = nil
      }
    }
    if journal == nil {
      do {
        try Data().write(to: file)
        journal = try FileHandle(forWritingTo: file)
      } catch {
        journal = nil
      }
    }
    if let journal {
      do {
        _ = try journal.seekToEnd()
      } catch {
        noteFailure("seek journal", error)
      }
    }
  }

  /// The live mapping as a complete replacement journal, opened at its end
  /// and renamed into place. Opening before the rename means appends after
  /// it go to the compact file rather than to the unlinked journal they
  /// replace.
  private static func makeCompactedJournal(file: URL, paths: [UInt64: String]) -> FileHandle? {
    var compact = ""
    for (number, path) in paths where number != 1 {
      compact += "\(number)\t\(path)\n"
    }
    let temporary = siblingURL(file, extension: "inodes-tmp")
    var renamed = false
    defer {
      if !renamed {
        do {
          try FileManager.default.removeItem(at: temporary)
        } catch {
          if FileManager.default.fileExists(atPath: temporary.path(percentEncoded: false)) {
            noteFailure("remove temporary inode journal", error)
          }
        }
      }
    }
    do {
      try Data(compact.utf8).write(to: temporary)
      let replacement = try FileHandle(forWritingTo: temporary)
      do {
        _ = try replacement.seekToEnd()
      } catch {
        try? replacement.close()
        throw error
      }
      guard posixRename(temporary.path(percentEncoded: false), file.path(percentEncoded: false)) == 0
      else {
        let failure = errno
        try? replacement.close()
        throw ClientError(
          "replace \(file.path(percentEncoded: false))",
          underlying: ClientError(String(cString: strerror(failure))))
      }
      renamed = true
      return replacement
    } catch {
      noteFailure("compact \(file.path(percentEncoded: false))", error)
      return nil
    }
  }

  /// Replaces a journal mostly made of old changes while the workspace is
  /// running. Waiting until the next daemon start let builds grow the file
  /// without bound, and replaying those dead renames dominated restore time.
  private func compactIfNeeded() {
    guard let file = journalFile, lines > 4 * paths.count + 1000,
      let compacted = Self.makeCompactedJournal(file: file, paths: paths)
    else { return }
    if let old = journal {
      try? old.close()
    }
    journal = compacted
    lines = paths.count
  }

  /// `record`: one `number<TAB>path` line appended.
  private func record(_ number: UInt64, _ path: String) {
    guard let journal else { return }
    do {
      try journal.write(contentsOf: Data("\(number)\t\(path)\n".utf8))
      lines += 1
    } catch {
      noteFailure("journal inode \(number)", error)
    }
    compactIfNeeded()
  }

  /// `number`: the path's inode, assigning and journaling a new one.
  public func number(for path: String) -> UInt64 {
    if let existing = numbers[path] {
      return existing
    }
    let number = next
    next += 1
    paths[number] = path
    index(path, as: number)
    record(number, path)
    return number
  }

  /// The path's inode if it has one, without assigning a new one.
  public func existingNumber(for path: String) -> UInt64? {
    numbers[path]
  }

  /// `path` for an inode, `nil` for a number never issued, forgotten or
  /// orphaned.
  public func path(of number: UInt64) -> String? {
    paths[number]
  }

  /// Where the inode's contents are: its path, or its orphan file.
  public func location(of number: UInt64) -> InodeLocation? {
    if let path = paths[number] { return .path(path) }
    return orphans[number].map(InodeLocation.orphan)
  }

  /// How many names the inode has: 1, more with hard links, 0 when orphaned
  /// or unknown.
  public func nameCount(of number: UInt64) -> Int {
    guard paths[number] != nil else { return 0 }
    return 1 + (linkedNames[number]?.count ?? 0)
  }

  /// `rename`: moves `from` (and everything under it) to `to`. Costs the
  /// numbered paths under `from`, never every path known.
  public func rename(from: String, to: String) {
    guard from != to else { return }
    var moved: [(path: String, number: UInt64)] = []
    var pending = [from]
    while let path = pending.popLast() {
      if let number = numbers[path] { moved.append((path, number)) }
      if let children = childPaths[path] { pending.append(contentsOf: children) }
    }
    for (path, _) in moved {
      unindex(path)
    }
    for (path, number) in moved {
      let movedPath = "\(to)\(path.dropFirst(from.count))"
      if paths[number] == path {
        paths[number] = movedPath
        record(number, movedPath)
      } else {
        linkedNames[number]?.remove(path)
        linkedNames[number, default: []].insert(movedPath)
      }
      index(movedPath, as: number)
    }
  }

  /// `forget`: releases the path's name. The number goes too (journaled as
  /// `-`) unless a hard link still names it; then that link becomes its
  /// path.
  public func forget(_ path: String) {
    guard let number = numbers[path] else { return }
    unindex(path)
    if paths[number] != path {
      linkedNames[number]?.remove(path)
      if linkedNames[number]?.isEmpty == true { linkedNames[number] = nil }
      return
    }
    if let successor = linkedNames[number]?.min() {
      linkedNames[number]?.remove(successor)
      if linkedNames[number]?.isEmpty == true { linkedNames[number] = nil }
      paths[number] = successor
      record(number, successor)
      return
    }
    paths.removeValue(forKey: number)
    record(number, "-")
  }

  /// A hard link: `path` becomes another name of `number`. Links are kept
  /// in memory only; after a restart each name numbers on its own.
  public func link(_ number: UInt64, as path: String) {
    guard paths[number] != nil, numbers[path] == nil else { return }
    linkedNames[number, default: []].insert(path)
    index(path, as: number)
  }

  /// Removes `path`'s name, keeping its number alive as an orphan whose
  /// contents are the orphan folder's file `orphanName`.
  public func orphan(_ path: String, as orphanName: String) {
    guard let number = numbers[path] else { return }
    forget(path)
    orphans[number] = orphanName
  }

  /// Lets an orphan go: its file name in the orphan folder, `nil` when the
  /// number is not an orphan.
  public func releaseOrphan(_ number: UInt64) -> String? {
    orphans.removeValue(forKey: number)
  }

  private func index(_ path: String, as number: UInt64) {
    numbers[path] = number
    addToTree(path)
  }

  private func unindex(_ path: String) {
    numbers.removeValue(forKey: path)
    pruneFromTree(path)
  }

  /// Puts `path` under its parent in `childPaths`, and each ancestor under
  /// its own, so a folder walk reaches it even when a folder on the way has
  /// no number.
  private func addToTree(_ path: String) {
    var child = path
    while !child.isEmpty {
      let folder = parent(child)
      let (inserted, _) = childPaths[folder, default: []].insert(child)
      if !inserted { return }
      child = folder
    }
  }

  /// Takes `path` out of the tree once nothing numbered is at or under it,
  /// then each ancestor left holding nothing.
  private func pruneFromTree(_ path: String) {
    var child = path
    while !child.isEmpty, numbers[child] == nil, childPaths[child]?.isEmpty ?? true {
      childPaths[child] = nil
      let folder = parent(child)
      childPaths[folder]?.remove(child)
      if childPaths[folder]?.isEmpty == true { childPaths[folder] = nil }
      child = folder
    }
  }
}

/// The blob a placeholder stands for, `nil` for a file whose contents are
/// on disk.
func placeholderBlob(_ file: URL) -> String? {
  guard let metadata = try? FileStat.lookupFollowing(file), isPlaceholder(file, metadata) else {
    return nil
  }
  return getXattr(file, BackingAttributes.blob).flatMap { String(data: $0, encoding: .utf8) }
}

/// A file opened for one read (`Backing.openForReading`).
public enum ReadableFile: Sendable {
  /// A file of the workspace itself.
  case file(descriptor: Int32, path: String)
  /// The blob of a file not downloaded yet, locked in the store.
  case blob(OpenBlob)

  /// Reads up to `buffer.count` bytes from `offset` into `buffer`; fewer
  /// only at the end of the file.
  public func read(into buffer: UnsafeMutableRawBufferPointer, at offset: UInt64) throws -> Int {
    switch self {
    case .file(let descriptor, let path):
      return try preadFully(descriptor, into: buffer, at: offset, describing: path)
    case .blob(let blob):
      return try blob.read(into: buffer, at: offset)
    }
  }

  /// Closes the file, or lets the blob go.
  public func close() {
    switch self {
    case .file(let descriptor, _):
      posixClose(descriptor)
    case .blob(let blob):
      blob.close()
    }
  }
}

/// `pread` until `buffer` is full or the file ends.
func preadFully(
  _ descriptor: Int32, into buffer: UnsafeMutableRawBufferPointer, at offset: UInt64,
  describing name: String
) throws -> Int {
  guard let base = buffer.baseAddress else { return 0 }
  var got = 0
  while got < buffer.count {
    let count = pread(descriptor, base + got, buffer.count - got, off_t(offset) + off_t(got))
    if count < 0 {
      if errno == EINTR { continue }
      throw ClientError("read \(name)", underlying: ClientError(String(cString: strerror(errno))))
    }
    if count == 0 { break }
    got += count
  }
  return got
}

/// Read-pattern detection for batched prefetch. Reads of files not
/// downloaded yet are counted per folder; when `filesToTrigger` distinct
/// files of one folder are read within `window`, that folder is
/// prefetched whole (its subfolders included), and the trigger counts as
/// one read of its parent, so `foldersToTrigger` busy sibling folders
/// prefetch their parent too. A folder is prefetched once per `memory`.
actor ReadPatternPrefetcher {
  static let filesToTrigger = 4
  static let foldersToTrigger = 2
  static let window: TimeInterval = 5
  static let memory: TimeInterval = 600
  /// The most one trigger downloads: a folder of large assets is not a
  /// reason to download all of them.
  static let bytesPerFolder: UInt64 = 256 << 20

  private var recent: [String: (since: Date, names: Set<String>)] = [:]
  private var prefetched: [String: Date] = [:]

  /// Records a read of `path`; answers the folders to prefetch now.
  func noteRead(of path: String) -> [String] {
    var due: [String] = []
    var child = path
    var threshold = Self.filesToTrigger
    while true {
      let folder = parent(child)
      // Busy sibling folders never escalate to the whole repository.
      if folder.isEmpty && threshold == Self.foldersToTrigger { break }
      guard count(name: child, in: folder, threshold: threshold) else { break }
      due.append(folder)
      if folder.isEmpty { break }
      child = folder
      threshold = Self.foldersToTrigger
    }
    return due
  }

  /// A prefetch that failed may be tried again.
  func forget(_ folder: String) {
    prefetched[folder] = nil
  }

  /// Counts `name` under `folder`; true when the folder is due.
  private func count(name: String, in folder: String, threshold: Int) -> Bool {
    let now = Date()
    if let done = prefetched[folder], now.timeIntervalSince(done) < Self.memory {
      return false
    }
    var entry = recent[folder] ?? (now, [])
    if now.timeIntervalSince(entry.since) > Self.window {
      entry = (now, [])
    }
    entry.names.insert(name)
    guard entry.names.count >= threshold else {
      recent[folder] = entry
      return false
    }
    recent[folder] = nil
    prefetched[folder] = now
    return true
  }
}

/// Blobs held open for files a front end opened, by inode, counted: the
/// blob stays locked in the store (no trim removes it) until the last
/// open of the file ends.
private actor OpenBlobTable {
  private var held: [UInt64: (blob: OpenBlob, opens: Int)] = [:]

  /// Counts one more open of `inode`, opening the blob for the first.
  func retain(_ inode: UInt64, opening: () async throws -> OpenBlob) async throws {
    if let entry = held[inode] {
      held[inode] = (entry.blob, entry.opens + 1)
      return
    }
    let blob = try await opening()
    if let entry = held[inode] {
      // Another open finished first while this one downloaded.
      blob.close()
      held[inode] = (entry.blob, entry.opens + 1)
    } else {
      held[inode] = (blob, 1)
    }
  }

  func release(_ inode: UInt64) {
    guard let entry = held[inode] else { return }
    if entry.opens > 1 {
      held[inode] = (entry.blob, entry.opens - 1)
    } else {
      entry.blob.close()
      held[inode] = nil
    }
  }

  func held(_ inode: UInt64) -> OpenBlob? {
    held[inode]?.blob
  }
}

/// A cross-volume move can create the destination with mode 000, write
/// through that open and set the final permissions only after the copy.
/// Preserve that descriptor without ever widening permissions on disk.
private actor CreationDescriptors {
  private var handles: [UInt64: FileHandle] = [:]

  func keep(_ descriptor: Int32, for inode: UInt64) {
    handles[inode] = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  }

  func duplicate(_ inode: UInt64, path: String) -> Int32? {
    guard let handle = handles[inode] else { return nil }
    let fd = handle.fileDescriptor
    var file = stat(), named = stat()
    guard fstat(fd, &file) == 0, lstat(path, &named) == 0,
          file.st_dev == named.st_dev, file.st_ino == named.st_ino else { return nil }
    let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
    return copy < 0 ? nil : copy
  }

  func finish(_ inode: UInt64) { handles[inode] = nil }
}

/// One serialization slot per stripe (`backing.rs`'s `locks`): `fill` and
/// `hydrate` serialize their on-disk mutation on it. The network operation
/// that precedes the mutation is deliberately outside the lock: a download
/// is bounded but can legitimately take minutes on a slow link, and a lock
/// held across it queues every operation on paths sharing the stripe
/// behind it in the kernel's uninterruptible sleep — the shape of the
/// wedge a `rm -rf` of a build tree hit for half an hour. Local disk work
/// cannot wedge that way, so the lock covers only it.
private actor PathLocks {
  private var held = Set<Int>()
  private var waiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

  func enter(_ stripe: Int) async {
    if !held.contains(stripe) {
      held.insert(stripe)
      return
    }
    await withCheckedContinuation { continuation in
      waiters[stripe, default: []].append(continuation)
    }
  }

  func leave(_ stripe: Int) {
    if var waiting = waiters[stripe], !waiting.isEmpty {
      waiting.removeFirst().resume()
      waiters[stripe] = waiting.isEmpty ? nil : waiting
    } else {
      held.remove(stripe)
    }
  }
}

/// The listing fetch of a folder being filled, shared by every caller
/// filling it at once: one request no matter how many operations arrive
/// together, and a waiter leaving never cancels the fetch the others share
/// — like the blob cache's own `inFlight`, one level up.
private actor ListingFetches {
  private var inFlight: [String: Task<[ViewEntry], any Error>] = [:]

  func fetch(
    _ dir: String, _ body: @escaping @Sendable () async throws -> [ViewEntry]
  ) async throws -> [ViewEntry] {
    if let running = inFlight[dir] {
      return try await running.value
    }
    // Detached: a network listing must not occupy this small coalescing
    // actor, or every independent folder fill would serialize behind it.
    let task: Task<[ViewEntry], any Error> = Task.detached { try await body() }
    inFlight[dir] = task
    do {
      let entries = try await task.value
      inFlight[dir] = nil
      return entries
    } catch {
      inFlight[dir] = nil
      throw error
    }
  }
}

/// Puts a copy of a blob file at `destination`: a copy-on-write clone where
/// the volume has them (APFS `clonefile`), else a copy. Either way the
/// result is its own file: an edit to it never reaches the blob. The
/// store's own attributes are not carried over.
func cloneBlob(_ source: URL, to destination: URL) throws {
  let from = source.path(percentEncoded: false)
  let to = destination.path(percentEncoded: false)
  #if canImport(Darwin)
    if clonefile(from, to, 0) == 0 {
      removeXattr(destination, BlobCache.localAttribute)
      return
    }
    let failure = errno
    guard [EXDEV, ENOTSUP, EPERM, EACCES, EINVAL, ENOSYS].contains(failure) else {
      throw ClientError("clone \(from)", underlying: ClientError(String(cString: strerror(failure))))
    }
  #endif
  do {
    try FileManager.default.copyItem(atPath: from, toPath: to)
  } catch {
    throw ClientError("copy \(from) to \(to)", underlying: error)
  }
  removeXattr(destination, BlobCache.localAttribute)
}

// MARK: - Backing

/// Open and kernel-reference counts by inode. A file system front end can
/// keep a removed file alive in two independent ways: an open file handle
/// still reading it, and a lookup reference the kernel has not forgotten
/// yet. The counts live together so the last release of either kind is
/// recognised exactly once, however the two races interleave.
private actor InodeUseTable {
  private var opens: [UInt64: Int] = [:]
  private var references: [UInt64: UInt64] = [:]

  func retainOpen(_ inode: UInt64) {
    opens[inode, default: 0] += 1
  }

  /// Ends one open; true only when that was the last use of either kind.
  func releaseOpen(_ inode: UInt64) -> Bool {
    guard let count = opens[inode] else { return false }
    if count > 1 {
      opens[inode] = count - 1
    } else {
      opens[inode] = nil
    }
    return opens[inode] == nil && references[inode] == nil
  }

  func isOpen(_ inode: UInt64) -> Bool {
    opens[inode] != nil
  }

  /// One lookup reference the kernel took. FUSE counts every successful
  /// entry reply; the kernel gives the references back in `forget`.
  func retainReference(_ inode: UInt64) {
    references[inode, default: 0] += 1
  }

  /// Ends `lookups` lookup references; true only when they were the last
  /// use of either kind. Forgetting more than the table holds is clamped:
  /// the kernel's count is authoritative once it reaches zero.
  func releaseReference(_ inode: UInt64, lookups: UInt64) -> Bool {
    guard let count = references[inode] else { return false }
    if count > lookups {
      references[inode] = count - lookups
    } else {
      references[inode] = nil
    }
    return opens[inode] == nil && references[inode] == nil
  }

  /// Ends one kernel batch, returning every inode it finished. Keeping the
  /// batch inside one actor turn costs the references it holds, not a round
  /// trip per inode when a large tree is forgotten at once.
  func releaseReferences(_ batch: [(inode: UInt64, lookups: UInt64)]) -> [UInt64] {
    var finished: [UInt64] = []
    for item in batch {
      if releaseReference(item.inode, lookups: item.lookups) {
        finished.append(item.inode)
      }
    }
    return finished
  }

  /// Whether either kind of use keeps the inode alive.
  func isUsed(_ inode: UInt64) -> Bool {
    opens[inode] != nil || references[inode] != nil
  }
}

/// What happens to a file's contents when its last name is removed (an
/// `unlink`, or a `rename` over it) while something may still use it.
public enum RemovedContents: Sendable {
  /// They go at once.
  case discard
  /// They stay while a front end holds the file open (`open` to the last
  /// `release`).
  case keepWhileOpen
  /// They stay while the front end has any use of the inode: an open file,
  /// or a kernel lookup reference it has not forgotten. FUSE uses this;
  /// the end of the last use releases the orphan without waiting on an
  /// unmount or a daemon restart.
  case keepWhileUsed
  /// They stay until the front end lets the item go (`releaseOrphan`):
  /// FSKit, whose kernel holds an item until it is reclaimed.
  case keepUntilReleased
}

/// A file system node that is neither a file, a folder nor a link.
public enum SpecialNode: Sendable, Equatable {
  /// A named pipe (`mkfifo`).
  case fifo
  /// A Unix-domain socket's name (`bind`).
  case socket
}

/// `backing.rs`'s `Backing`: the operations both front ends serve —
/// inodes, fills, hydration, and the filesystem calls made against a path.
public struct Backing: Sendable {
  /// The workspace folder's own inode.
  public static let rootInode: UInt64 = 1
  /// The attribute marking a socket's name: a named pipe in the backing
  /// folder carrying it shows as a socket (only root may `mknod` a socket on
  /// macOS, and a socket's name is all a file system keeps of it).
  public static let socketAttribute = "user.cairn.socket"
  /// Attributes in this namespace are Cairn's own bookkeeping, never shown
  /// to or set through the workspace.
  public static let reservedAttributePrefix = "user.cairn."
  /// The workspace these files show.
  public let workspace: Workspace
  /// The backing folder (`<id>.files`).
  public let files: URL
  /// Path ↔ inode, journaled beside `files`.
  public let inodes: InodeJournal
  private let locks = PathLocks()
  /// Folder listings being fetched, shared by concurrent fills.
  private let listings = ListingFetches()
  /// Blobs held open for placeholders an `open` read from.
  private let openBlobs = OpenBlobTable()
  private let createdFiles = CreationDescriptors()
  /// Every open and kernel reference a front end reported, for
  /// removed-while-used files.
  private let inodeUses = InodeUseTable()
  /// Spots bulk reads under a folder and downloads the rest of it.
  private let prefetcher = ReadPatternPrefetcher()
  /// Whether the server answers, shared by the operations the mount serves.
  private let serverState: MountServerState
  /// The bounds every network operation the mount serves waits within.
  public let networkTimeouts: MountNetworkTimeouts

  /// `persistentInodes` journals inode numbers beside `files`, so a FUSE
  /// mount keeps them across daemon restarts. An FSKit volume's item
  /// identifiers live only as long as its mount, so it keeps them in memory:
  /// no file write on the path of every new name.
  public init(
    workspace: Workspace, files: URL, persistentInodes: Bool = true,
    networkTimeouts: MountNetworkTimeouts = MountNetworkTimeouts()
  ) {
    self.workspace = workspace
    self.files = files
    self.networkTimeouts = networkTimeouts
    serverState = MountServerState(cooldown: networkTimeouts.serverDownCooldown)
    inodes = InodeJournal(
      journal: persistentInodes ? siblingURL(files, extension: "inodes") : nil)
  }

  /// Where removed-but-still-used files wait (`<id>.orphans`): beside the
  /// backing folder, on its volume, so moving a file there is a `rename`,
  /// and outside it, so status and push never see one.
  public static func orphanFolder(forFiles files: URL) -> URL {
    siblingURL(files, extension: "orphans")
  }

  /// Where this backing's removed-but-still-used files wait.
  public var orphanFolder: URL {
    Self.orphanFolder(forFiles: files)
  }

  /// The path of inode `ino` — `backing.rs`'s `path`.
  public func path(ofInode inode: UInt64) async throws -> String {
    // Every operation through the mount names an inode: the workspace is in use.
    workspace.noteUse()
    guard let path = await inodes.path(of: inode) else {
      throw FileSystemFailure(ENOENT, "no such inode \(inode)")
    }
    return path
  }

  /// The inode number for `path`, assigning one — `backing.rs`'s `ino`.
  public func inode(for path: String) async -> UInt64 {
    await inodes.number(for: path)
  }

  /// The file's place on disk — `backing.rs`'s `full`.
  public func fullPath(_ path: String) -> URL {
    diskPath(files, path)
  }

  /// Where inode `inode`'s contents are on disk: at its path, or in the
  /// orphan folder once removed while still in use.
  public func location(ofInode inode: UInt64) async throws -> (path: String?, full: URL) {
    switch await inodes.location(of: inode) {
    case .path(let path):
      return (path, fullPath(path))
    case .orphan(let name):
      return (nil, orphanFolder.appendingPathComponent(name, isDirectory: false))
    case nil:
      throw FileSystemFailure(ENOENT, "no such inode \(inode)")
    }
  }

  /// How many names inode `inode` has (its link count): 0 once removed.
  public func linkCount(ofInode inode: UInt64) async -> Int {
    await inodes.nameCount(of: inode)
  }

  /// The inode number and what is on disk for a path — `backing.rs`'s
  /// `meta`.
  public func metadata(for path: String) async throws -> (inode: UInt64, stat: FileStat) {
    guard let stat = try FileStat.lookup(fullPath(path)) else {
      throw FileSystemFailure(ENOENT, "no such file: \(fullPath(path).path(percentEncoded: false))")
    }
    return (await inode(for: path), stat)
  }

  /// `body` under the stripe's lock (`backing.rs`'s `locks` mutexes).
  private func underLock<T: Sendable>(_ path: String, _ body: () async throws -> T) async throws -> T {
    await locks.enter(backingStripe(path))
    do {
      let value = try await body()
      await locks.leave(backingStripe(path))
      return value
    } catch {
      await locks.leave(backingStripe(path))
      throw error
    }
  }

  /// Puts a folder's entries on disk, if they are not yet —
  /// `backing.rs`'s `fill`. The listing is fetched before the stripe lock
  /// is taken, one fetch shared by every caller filling the folder at
  /// once: the lock then covers only the local write, so no operation on
  /// the stripe ever queues behind a network wait in the kernel. A caller
  /// that arrives once the folder is filled inside the lock does nothing.
  public func fill(_ dir: String) async throws {
    let full = fullPath(dir)
    guard hasXattr(full, BackingAttributes.unfilled) else { return }
    let treeMarker = getXattr(full, BackingAttributes.unfilled)
    let treeId = treeMarker.flatMap { String(data: $0, encoding: .utf8) }
    // A server too old to list by tree id falls back to the mutable path,
    // so the shared fetch key must remain specific to this fill even when
    // the marker names immutable content. The marker comparison below is
    // what keeps a renamed-and-recreated path from receiving stale entries.
    let listingKey: String
    if let treeId, !treeId.isEmpty {
      listingKey = "tree:\(treeId) at \(dir)"
    } else {
      listingKey = "path:\(dir)"
    }
    let entries = try await listings.fetch(listingKey) {
      try await self.mountNetwork(
        self.networkTimeouts.listing,
        timeout: FileSystemFailure(
          ETIMEDOUT, "list \(dir): the server did not answer in time")
      ) {
        if let treeId, !treeId.isEmpty,
          let immutable = try await self.workspace.listing(treeId: treeId)
        {
          return immutable
        }
        return try await self.workspace.listing(dir)
      }
    }
    try await underLock(dir) {
      // The fetch must still belong to this same immutable unfilled folder:
      // a rename and recreation at the path during the network wait never
      // receives the old folder's entries.
      guard getXattr(full, BackingAttributes.unfilled) == treeMarker else { return }
      try await WorkspaceScanBudget.shared.withBlockingPermit {
        try fillBackingDirectory(full, entries: entries)
      }
      await workspace.markPopulated(dir)
    }
  }

  /// Replaces a placeholder with its contents — `backing.rs`'s `hydrate`.
  /// One download per file at a time; written aside and renamed over, so
  /// it is never seen half written.
  public func hydrate(_ path: String) async throws {
    try await hydrate(file: fullPath(path), lockKey: path)
  }

  /// `hydrate` for the file at `full`, wherever it is (a path, or an
  /// orphan), serialized on `lockKey`. Attributes set on the placeholder
  /// through the workspace come along. The download finishes before the
  /// stripe lock is taken — the blob cache already downloads one blob once
  /// however many callers ask — so the lock covers only the local swap and
  /// a large or slow download never queues the stripe's other operations
  /// behind it. If the file stopped being this placeholder while the
  /// download ran (a concurrent hydrate finished, or it was truncated),
  /// the download is simply unused: the next operation hydrates afresh.
  private func hydrate(file full: URL, lockKey: String) async throws {
    guard let found = try FileStat.lookupFollowing(full), isPlaceholder(full, found),
      let wanted = getXattr(full, BackingAttributes.blob)
      .flatMap({ String(data: $0, encoding: .utf8) })
    else { return }
    let openBlob = try await openBlobBounded(wanted, placeholder: full)
    defer { openBlob.close() }
    try await underLock(lockKey) {
      guard let metadata = try FileStat.lookupFollowing(full), isPlaceholder(full, metadata),
        let id = getXattr(full, BackingAttributes.blob)
        .flatMap({ String(data: $0, encoding: .utf8) }),
        id == wanted
      else {
        return
      }
      // A clone of the store's file while its reader lock is held: a cache
      // trim cannot unlink it before the clone, and on the same APFS volume
      // the workspace file and the blob share their blocks until either changes.
      let temporary = siblingURL(files, extension: "tmp-\(randomSuffix())")
      do {
        try cloneBlob(workspace.cache.path(of: id), to: temporary)
        for name in try listXattrs(full) where !name.hasPrefix(Self.reservedAttributePrefix) {
          if let value = getXattr(full, name) {
            try setXattr(temporary, name, value)
          }
        }
      } catch {
        do {
          try FileManager.default.removeItem(at: temporary)
        } catch {
          noteFailure("remove temporary file", error)
        }
        throw error
      }
      if chmod(temporary.path(percentEncoded: false), mode_t(metadata.mode)) != 0 {
        let failure = errno
        do {
          try FileManager.default.removeItem(at: temporary)
        } catch {
          noteFailure("remove temporary file", error)
        }
        throw ClientError("write \(temporary.path(percentEncoded: false))",
          underlying: ClientError(String(cString: strerror(failure))))
      }
      if posixRename(temporary.path(percentEncoded: false), full.path(percentEncoded: false)) != 0 {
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
  }

  /// `hydrate` for an inode, wherever its contents are.
  private func hydrate(inode: UInt64, at location: (path: String?, full: URL)) async throws {
    try await hydrate(file: location.full, lockKey: location.path ?? "orphan \(inode)")
  }

  /// Everything under `path` on disk and downloaded — `backing.rs`'s
  /// `materialize`. Renames no longer need this because a placeholder's
  /// blob marker moves with it; the operation remains for a caller that
  /// explicitly needs a fully local tree.
  public func materialize(_ path: String) async throws {
    let full = fullPath(path)
    guard let metadata = try FileStat.lookup(full) else {
      throw FileSystemFailure(ENOENT, "no such file: \(full.path(percentEncoded: false))")
    }
    if metadata.isFile {
      try await hydrate(path)
      return
    }
    if !metadata.isDirectory { return }
    try await fill(path)
    for name in listDirectory(full) ?? [] {
      try await materialize(join(path, name))
    }
  }

  /// The path of `name` inside the folder `parentInode`, its folder
  /// filled — `backing.rs`'s `child`.
  public func child(_ parentInode: UInt64, name: String) async throws -> String {
    if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.contains("\0") {
      throw FileSystemFailure(EINVAL, "invalid file name")
    }
    let dir = try await self.path(ofInode: parentInode)
    try await fill(dir)
    return join(dir, name)
  }

  /// A folder's entries, by name: inode, name, file type —
  /// `backing.rs`'s `entries`.
  public func entries(ofInode inode: UInt64) async throws -> [(inode: UInt64, name: String, stat: FileStat)] {
    let path = try await self.path(ofInode: inode)
    try await fill(path)
    var out: [(String, FileStat)] = []
    for name in listDirectory(fullPath(path)) ?? [] {
      if let stat = try FileStat.lookup(fullPath(path).appendingPathComponent(name)) {
        out.append((name, stat))
      }
    }
    out.sort { $0.0 < $1.0 }
    var result: [(inode: UInt64, name: String, stat: FileStat)] = []
    for (name, stat) in out {
      result.append((await inodes.number(for: join(path, name)), name, stat))
    }
    return result
  }

  /// `backing.rs`'s `parent_ino`. An orphan's parent is the root: it is in
  /// no folder any more.
  public func parentInode(ofInode inodeNumber: UInt64) async throws -> UInt64 {
    guard case .path(let path) = await inodes.location(of: inodeNumber) else {
      _ = try await location(ofInode: inodeNumber)
      return Self.rootInode
    }
    if path.isEmpty { return 1 }
    return await inode(for: parent(path))
  }

  /// `backing.rs`'s `open`, read-through: opening never copies a
  /// placeholder's contents into the workspace. A reading open holds the
  /// blob (downloading it first) until `release`; a write copies it up when
  /// it happens. Every open is counted until its `release`, so a file
  /// removed while open keeps its contents.
  public func open(_ inode: UInt64) async throws {
    let location = try await location(ofInode: inode)
    if let blob = placeholderBlob(location.full) {
      try await openBlobs.retain(inode) {
        try await self.openBlobBounded(blob, placeholder: location.full)
      }
    }
    await inodeUses.retainOpen(inode)
  }

  /// A network operation the mount serves: bounded by `withinBoundedWait`,
  /// and failing fast while the server is believed down, so one dead
  /// server never wedges the volume's callers one timeout at a time. A
  /// prompt error is the server answering — only a silence past the bound
  /// marks it down.
  private func mountNetwork<T: Sendable>(
    _ limit: Duration, timeout failure: FileSystemFailure,
    _ body: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    guard await serverState.mayProceed() else {
      throw failure
    }
    let started = ContinuousClock.now
    do {
      let value = try await withinBoundedWait(limit, timeout: failure, body)
      await serverState.noteAnswered()
      return value
    } catch let timedOut as FileSystemFailure where timedOut.code == ETIMEDOUT {
      await serverState.noteTimedOut(waitingSince: started)
      throw timedOut
    } catch {
      await serverState.noteAnswered()
      throw error
    }
  }

  /// `workspace.openBlob` under the bounded wait every file system caller
  /// gets. The sparse placeholder's size is the blob's size, so the bound
  /// follows the download's real cost: a large file on a slow link
  /// completes, while a server that is not answering fails the operation
  /// with ETIMEDOUT instead of hanging its process without a bound.
  ///
  /// A blob already in the store is opened first, outside both the bound
  /// and the outage gate: it needs no network, so a server believed down
  /// must never fail a read the machine can answer by itself.
  private func openBlobBounded(_ id: String, placeholder full: URL) async throws -> OpenBlob {
    if let stored = try await workspace.openStoredBlob(id) {
      return stored
    }
    let size = (try? FileStat.lookupFollowing(full))?.size ?? 0
    return try await mountNetwork(
      networkTimeouts.blob(size: size),
      timeout: FileSystemFailure(
        ETIMEDOUT, "download \(full.path(percentEncoded: false)): the server did not answer in time")
    ) {
      try await self.workspace.openBlob(id)
    }
  }

  /// A file not downloaded yet is being read. When reads gather under one
  /// folder (a build, a search), the rest of that folder comes down in
  /// packed requests in the background instead of one request per file.
  private func notePlaceholderRead(_ path: String) {
    let workspace = self.workspace
    let prefetcher = self.prefetcher
    Task.detached(priority: .utility) {
      for folder in await prefetcher.noteRead(of: path) {
        do {
          let count = try await workspace.prefetch(
            under: folder, budget: ReadPatternPrefetcher.bytesPerFolder)
          if count > 0 {
            FileHandle.standardError.write(Data(
              "cairn: prefetched \(count) files under \(folder.isEmpty ? "/" : folder)\n".utf8))
          }
        } catch {
          noteFailure("prefetch \(folder)", error)
          await prefetcher.forget(folder)
        }
      }
    }
  }

  /// One kernel lookup reference on `inode` (FUSE counts every successful
  /// entry reply). The reference is taken before the reply is written: a
  /// `forget` may arrive as soon as the kernel reads it, and must never
  /// race ahead of the count it balances.
  public func retainInode(_ inode: UInt64) async {
    await inodeUses.retainReference(inode)
  }

  /// Ends `lookups` kernel references (`forget`). When they were the last
  /// use — no open file either — a removed file's orphan contents go now
  /// rather than waiting for unmount or a restart.
  public func releaseInode(_ inode: UInt64, lookups: UInt64) async {
    if await inodeUses.releaseReference(inode, lookups: lookups) {
      await releaseOrphan(inode)
    }
  }

  /// Ends one kernel batch of references. A large removal's forgets arrive
  /// together; their counting is one actor turn before the orphans they
  /// finish are released.
  public func releaseInodes(_ batch: [(inode: UInt64, lookups: UInt64)]) async {
    for inode in await inodeUses.releaseReferences(batch) {
      await releaseOrphan(inode)
    }
  }

  /// Ends one `open` (FUSE's `release`): the blob is let go when the last
  /// open of the file ends, and so are the contents of a file removed while
  /// it was open unless the kernel still holds a lookup reference.
  public func release(_ inode: UInt64) async {
    await openBlobs.release(inode)
    if await inodeUses.releaseOpen(inode) {
      await releaseOrphan(inode)
    }
  }

  /// Lets a removed file's contents go once nothing uses it any more (the
  /// last `release`, or FSKit reclaiming the item); a no-op for an inode
  /// that is not an orphan.
  public func releaseOrphan(_ inode: UInt64) async {
    guard let name = await inodes.releaseOrphan(inode) else { return }
    let file = orphanFolder.appendingPathComponent(name, isDirectory: false)
    if posixUnlink(file.path(percentEncoded: false)) != 0 && errno != ENOENT {
      noteFailure("remove \(file.path(percentEncoded: false))", posixError())
    }
  }

  /// Removes what a previous run left beside `files`: once its volume is
  /// mounted afresh, nothing can still use those removed files.
  public static func clearOrphans(forFiles files: URL) throws {
    let folder = orphanFolder(forFiles: files)
    guard try FileStat.lookup(folder) != nil else { return }
    do {
      try FileManager.default.removeItem(at: folder)
    } catch {
      throw ClientError("clear \(folder.path(percentEncoded: false))", underlying: error)
    }
  }

  /// Removes what a previous run left in the orphan folder: nothing can
  /// still use it once the volume is mounted afresh.
  public func clearOrphans() throws {
    try Self.clearOrphans(forFiles: files)
  }

  /// `backing.rs`'s `read`: `size` bytes from `offset`. A placeholder is
  /// read from its blob in the machine's store, downloaded on demand —
  /// never as zeros, and never copied into the workspace.
  public func read(_ inode: UInt64, offset: UInt64, size: UInt32) async throws -> Data {
    let location = try await location(ofInode: inode)
    if let blob = placeholderBlob(location.full) {
      if let path = location.path { notePlaceholderRead(path) }
      if let held = await openBlobs.held(inode), held.id == blob {
        return try held.read(at: offset, length: Int(size))
      }
      let reader = try await openBlobBounded(blob, placeholder: location.full)
      defer { reader.close() }
      return try reader.read(at: offset, length: Int(size))
    }
    let full = location.full.path(percentEncoded: false)
    let descriptor = posixOpen(full, O_RDONLY)
    guard descriptor >= 0 else {
      throw FileSystemFailure.current("open", path: full)
    }
    defer { close(descriptor) }
    var buffer = Data(count: Int(size))
    let got = try buffer.withUnsafeMutableBytes { raw in
      try preadFully(descriptor, into: raw, at: offset, describing: full)
    }
    buffer.count = got
    return buffer
  }

  /// What a read of `inode` reads from, opened: the workspace's own file,
  /// or for a file not downloaded yet its blob in the store (downloaded
  /// first, locked against a trim until `close`). A file system front end
  /// reads from it straight into its own buffer, with no copy in between.
  public func openForReading(_ inode: UInt64) async throws -> ReadableFile {
    let location = try await location(ofInode: inode)
    let full = location.full
    if let blob = placeholderBlob(full) {
      if let path = location.path { notePlaceholderRead(path) }
      return .blob(try await openBlobBounded(blob, placeholder: full))
    }
    let descriptor = posixOpen(full.path(percentEncoded: false), O_RDONLY)
    guard descriptor >= 0 else {
      throw FileSystemFailure.current("open", path: full.path(percentEncoded: false))
    }
    return .file(descriptor: descriptor, path: full.path(percentEncoded: false))
  }

  /// `backing.rs`'s `write`: `data` at `offset` — a file's contents come
  /// down first.
  public func write(_ inode: UInt64, offset: UInt64, data: Data) async throws {
    let location = try await location(ofInode: inode)
    try await hydrate(inode: inode, at: location)
    let full = location.full.path(percentEncoded: false)
    let descriptor = try await writableDescriptor(inode, path: full)
    guard descriptor >= 0 else {
      throw FileSystemFailure.current("open", path: full)
    }
    defer { close(descriptor) }
    try data.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress else { return }
      var written = 0
      while written < buffer.count {
        let count = pwrite(
          descriptor, base + written, buffer.count - written, off_t(offset) + off_t(written))
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else {
          throw FileSystemFailure.current("write", path: full)
        }
        written += count
      }
    }
  }

  /// Size, mode and times; a file's contents come down first unless it is
  /// being emptied — `backing.rs`'s `set`.
  public func set(
    _ inode: UInt64, size: UInt64?, mode: UInt32?,
    accessed: Date?, modified: Date?
  ) async throws {
    let location = try await location(ofInode: inode)
    let full = location.full
    if let size {
      if size == 0 {
        removeXattr(full, BackingAttributes.blob)
      } else {
        try await hydrate(inode: inode, at: location)
      }
      let descriptor = try await writableDescriptor(inode, path: full.path(percentEncoded: false))
      guard descriptor >= 0 else {
        throw FileSystemFailure.current("open", path: full.path(percentEncoded: false))
      }
      let result = ftruncate(descriptor, off_t(size))
      close(descriptor)
      guard result == 0 else {
        throw FileSystemFailure.current("truncate", path: full.path(percentEncoded: false))
      }
    }
    if let mode {
      if chmod(full.path(percentEncoded: false), mode_t(mode & 0o7777)) != 0 {
        throw FileSystemFailure.current("set mode of", path: full.path(percentEncoded: false))
      }
    }
    if accessed != nil || modified != nil {
      var times = [
        accessed.map { timespec($0) } ?? timespec(tv_sec: 0, tv_nsec: utimeOmit),
        modified.map { timespec($0) } ?? timespec(tv_sec: 0, tv_nsec: utimeOmit),
      ]
      // `utimensat` rather than `futimens` on an opened file: it works on a
      // link itself and on a named pipe, and opens nothing.
      guard utimensat(AT_FDCWD, full.path(percentEncoded: false), &times, AT_SYMLINK_NOFOLLOW) == 0
      else {
        throw FileSystemFailure.current("set times of", path: full.path(percentEncoded: false))
      }
    }
  }

  /// Create a file. An exclusive caller can retain its creating open for
  /// restrictive modes until `finishCreation(_:)` ends its write access.
  public func create(
    _ parentInode: UInt64, name: String, mode: UInt32, exclusive: Bool, truncate: Bool,
    keepCreationOpen: Bool = false
  ) async throws -> String {
    let path = try await child(parentInode, name: name)
    let full = fullPath(path)
    let flags = O_WRONLY | O_CREAT | (exclusive ? O_EXCL : 0) | (truncate ? O_TRUNC : 0)
    let descriptor = posixOpen(full.path(percentEncoded: false), flags | O_CLOEXEC, mode_t(mode & 0o7777))
    guard descriptor >= 0 else {
      throw FileSystemFailure.current("create", path: full.path(percentEncoded: false))
    }
    guard fchmod(descriptor, mode_t(mode & 0o7777)) == 0 else {
      let error = FileSystemFailure.current("set mode of", path: full.path(percentEncoded: false))
      close(descriptor)
      throw error
    }
    if keepCreationOpen, exclusive, mode & 0o200 == 0 {
      await createdFiles.keep(descriptor, for: await inode(for: path))
    } else {
      close(descriptor)
    }
    return path
  }

  /// End the original creating open. A later open must obey the file's mode.
  public func finishCreation(_ inode: UInt64) async {
    await createdFiles.finish(inode)
  }

  private func writableDescriptor(_ inode: UInt64, path: String, flags: Int32 = O_WRONLY) async throws -> Int32 {
    let descriptor = posixOpen(path, flags | O_CLOEXEC)
    if descriptor >= 0 { return descriptor }
    let denied = errno == EACCES
    let error = FileSystemFailure.current("open", path: path)
    if denied, let held = await createdFiles.duplicate(inode, path: path) { return held }
    throw error
  }

  /// `backing.rs`'s `mkdir`.
  public func mkdir(_ parentInode: UInt64, name: String, mode: UInt32) async throws -> String {
    let path = try await child(parentInode, name: name)
    let full = fullPath(path).path(percentEncoded: false)
    #if canImport(Darwin)
      let made = Darwin.mkdir(full, mode_t(mode & 0o7777))
    #elseif canImport(Glibc)
      let made = Glibc.mkdir(full, mode_t(mode & 0o7777))
    #endif
    if made != 0 {
      throw FileSystemFailure.current("create", path: full)
    }
    // The creation mode is filtered by the umask; the caller's mode is the
    // folder's mode.
    if chmod(full, mode_t(mode & 0o7777)) != 0 {
      throw FileSystemFailure.current("set mode of", path: full)
    }
    return path
  }

  /// A named pipe or a socket's name in the folder `parentInode`.
  public func makeNode(
    _ parentInode: UInt64, name: String, kind: SpecialNode, mode: UInt32
  ) async throws -> String {
    let path = try await child(parentInode, name: name)
    let full = fullPath(path)
    let fullText = full.path(percentEncoded: false)
    let permissions = mode_t(mode & 0o7777)
    #if os(Linux)
      // Linux supports socket nodes directly and rejects user xattrs on pipes.
      let made = kind == .socket
        ? Glibc.mknod(fullText, S_IFSOCK | permissions, 0)
        : mkfifo(fullText, permissions)
    #else
      let made = mkfifo(fullText, permissions)
    #endif
    guard made == 0 else {
      throw FileSystemFailure.current("create", path: fullText)
    }
    #if canImport(Darwin)
    if kind == .socket {
      do {
        try setXattr(full, Self.socketAttribute, Data())
      } catch {
        if posixUnlink(fullText) != 0 {
          noteFailure("remove \(fullText)", posixError())
        }
        throw FileSystemFailure(ENOTSUP, "mark \(fullText) a socket: \(error)")
      }
    }
    #endif
    if chmod(fullText, permissions) != 0 {
      throw FileSystemFailure.current("set mode of", path: fullText)
    }
    return path
  }

  /// What kind of special node is at `full`, given its `lstat` file type
  /// bits: a named pipe, or a socket's name (a pipe marked as one).
  public static func specialNode(at full: URL, fileType: mode_t) -> SpecialNode? {
    if fileType == S_IFSOCK { return .socket }
    guard fileType == S_IFIFO else { return nil }
    return hasXattr(full, socketAttribute) ? .socket : .fifo
  }

  /// A hard link: `name` in the folder `parentInode` becomes another name
  /// of `inode`'s file. A file not downloaded yet comes down first, so
  /// every name shares one real file.
  public func link(_ inode: UInt64, toParent parentInode: UInt64, name: String) async throws -> String {
    let source = try await self.path(ofInode: inode)
    let path = try await child(parentInode, name: name)
    let sourceFull = fullPath(source)
    guard let stat = try FileStat.lookup(sourceFull) else {
      throw FileSystemFailure(ENOENT, "no such file: \(sourceFull.path(percentEncoded: false))")
    }
    if stat.isDirectory {
      throw FileSystemFailure(EPERM, "folders have no hard links")
    }
    try await hydrate(source)
    let target = fullPath(path).path(percentEncoded: false)
    #if canImport(Darwin)
      let linked = Darwin.link(sourceFull.path(percentEncoded: false), target)
    #elseif canImport(Glibc)
      let linked = Glibc.link(sourceFull.path(percentEncoded: false), target)
    #endif
    if linked != 0 {
      throw FileSystemFailure.current("link", path: target)
    }
    await inodes.link(inode, as: path)
    return path
  }

  /// `backing.rs`'s `unlink`. A file whose last name goes while it may
  /// still be in use keeps its contents as `keeping` says.
  public func unlink(
    _ parentInode: UInt64, name: String, keeping: RemovedContents = .keepWhileOpen
  ) async throws {
    let path = try await child(parentInode, name: name)
    let full = fullPath(path).path(percentEncoded: false)
    if let number = await inodes.existingNumber(for: path),
      await inodes.nameCount(of: number) == 1,
      await keepsContents(of: number, keeping)
    {
      try orphanFolderExists()
      let orphanName = "\(number)"
      let orphan = orphanFolder.appendingPathComponent(orphanName, isDirectory: false)
      if posixRename(full, orphan.path(percentEncoded: false)) != 0 {
        throw FileSystemFailure.current("remove", path: full)
      }
      await inodes.orphan(path, as: orphanName)
      await releaseOrphanIfContentsAreNotKept(number, keeping)
      return
    }
    if posixUnlink(full) != 0 {
      throw FileSystemFailure.current("remove", path: full)
    }
    await inodes.forget(path)
  }

  /// Whether a removed file numbered `number` keeps its contents.
  private func keepsContents(of number: UInt64, _ keeping: RemovedContents) async -> Bool {
    switch keeping {
    case .discard: return false
    case .keepWhileOpen: return await inodeUses.isOpen(number)
    case .keepWhileUsed: return await inodeUses.isUsed(number)
    case .keepUntilReleased: return true
    }
  }

  /// Finishes an orphan whose last use ended between the keep check that
  /// created it and the inode map recording it as an orphan. That release
  /// could not remove it yet — it was not an orphan — so without this second
  /// check its contents would wait for a restart although nothing uses them.
  private func releaseOrphanIfContentsAreNotKept(
    _ number: UInt64, _ keeping: RemovedContents
  ) async {
    let kept = await keepsContents(of: number, keeping)
    if !kept {
      await releaseOrphan(number)
    }
  }

  private func orphanFolderExists() throws {
    do {
      try FileManager.default.createDirectory(at: orphanFolder, withIntermediateDirectories: true)
    } catch {
      throw ClientError("create \(orphanFolder.path(percentEncoded: false))", underlying: error)
    }
  }

  /// `backing.rs`'s `rmdir`: a folder not filled yet is only empty if the
  /// repository says so.
  public func rmdir(_ parentInode: UInt64, name: String) async throws {
    let path = try await child(parentInode, name: name)
    try await fill(path)
    if posixRmdir(fullPath(path).path(percentEncoded: false)) != 0 {
      throw FileSystemFailure.current("remove", path: fullPath(path).path(percentEncoded: false))
    }
    await inodes.forget(path)
  }

  /// A file or an empty folder (the projection has one call for both) —
  /// `backing.rs`'s `remove`.
  public func remove(
    _ parentInode: UInt64, name: String, keeping: RemovedContents = .keepWhileOpen
  ) async throws {
    let path = try await child(parentInode, name: name)
    if let stat = try FileStat.lookup(fullPath(path)), stat.isDirectory {
      try await rmdir(parentInode, name: name)
    } else {
      try await self.unlink(parentInode, name: name, keeping: keeping)
    }
  }

  /// `backing.rs`'s `rename`: one `rename`, then the inode map follows.
  /// Placeholder markers move with their files, so a dataless tree costs
  /// the rename itself rather than a download of everything under it. A
  /// file it replaces keeps its contents as `keeping` says — linked into
  /// the orphan folder first, so the replacement itself stays one atomic
  /// `rename`.
  public func rename(
    _ parentInode: UInt64, name: String,
    toParent newParent: UInt64, name newName: String,
    keeping: RemovedContents = .keepWhileOpen
  ) async throws {
    let from = try await child(parentInode, name: name)
    let to = try await child(newParent, name: newName)
    let toFull = fullPath(to).path(percentEncoded: false)
    var orphanName: String?
    var orphanNumber: UInt64?
    if let stat = try FileStat.lookup(fullPath(to)) {
      if stat.isDirectory {
        // Replacing a folder takes a filled, empty one.
        try await fill(to)
      } else if from != to, let number = await inodes.existingNumber(for: to),
        await inodes.nameCount(of: number) == 1,
        await keepsContents(of: number, keeping)
      {
        try orphanFolderExists()
        let orphanFile = "\(number)"
        let orphan = orphanFolder.appendingPathComponent(orphanFile, isDirectory: false)
        #if canImport(Darwin)
          let linked = Darwin.link(toFull, orphan.path(percentEncoded: false))
        #elseif canImport(Glibc)
          let linked = Glibc.link(toFull, orphan.path(percentEncoded: false))
        #endif
        if linked != 0 {
          throw FileSystemFailure.current("keep the replaced file", path: toFull)
        }
        orphanName = orphanFile
        orphanNumber = number
      }
    }
    if posixRename(fullPath(from).path(percentEncoded: false), toFull) != 0 {
      let failure = FileSystemFailure.current("move", path: toFull)
      if let orphanName {
        let orphan = orphanFolder.appendingPathComponent(orphanName, isDirectory: false)
        if posixUnlink(orphan.path(percentEncoded: false)) != 0 {
          noteFailure("remove \(orphan.path(percentEncoded: false))", posixError())
        }
      }
      throw failure
    }
    if from == to { return }
    if let orphanName {
      await inodes.orphan(to, as: orphanName)
      if let orphanNumber {
        await releaseOrphanIfContentsAreNotKept(orphanNumber, keeping)
      }
    } else {
      await inodes.forget(to)
    }
    await inodes.rename(from: from, to: to)
  }

  /// `backing.rs`'s `symlink`.
  public func symlink(_ parentInode: UInt64, name: String, target: String) async throws -> String {
    let path = try await child(parentInode, name: name)
    if posixSymlink(target, fullPath(path).path(percentEncoded: false)) != 0 {
      throw FileSystemFailure.current("link", path: fullPath(path).path(percentEncoded: false))
    }
    return path
  }

  /// `backing.rs`'s `readlink`.
  public func readlink(_ inode: UInt64) async throws -> String {
    let full = try await location(ofInode: inode).full
    var buffer = [CChar](repeating: 0, count: 8192)
    let count = posixReadlink(
      full.path(percentEncoded: false), into: &buffer, count: buffer.count)
    guard count >= 0 else {
      throw FileSystemFailure.current("read link", path: full.path(percentEncoded: false))
    }
    return String(decoding: buffer[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }

  // MARK: extended attributes

  /// Whether `name` is one of Cairn's own attributes, which the workspace
  /// never shows or changes.
  public static func isReservedAttribute(_ name: String) -> Bool {
    name.hasPrefix(reservedAttributePrefix)
  }

  /// The extended attribute `name` of inode `inode`: kept on its file in
  /// the backing folder, so it never needs the contents downloaded.
  public func extendedAttribute(named name: String, ofInode inode: UInt64) async throws -> Data {
    let full = try await location(ofInode: inode).full
    guard !Self.isReservedAttribute(name) else {
      throw FileSystemFailure(noAttributeCode, "no attribute \(name)")
    }
    return try readExtendedAttribute(name, at: full.path(percentEncoded: false))
  }

  /// How `setExtendedAttribute` treats an attribute already there (or not).
  public enum AttributeWrite: Sendable {
    /// Sets it either way.
    case set
    /// Fails with `EEXIST` when it is there.
    case create
    /// Fails with `ENOATTR` when it is not there.
    case replace
    /// Removes it; fails with `ENOATTR` when it is not there.
    case remove
  }

  /// Sets or removes the extended attribute `name` of inode `inode`.
  public func setExtendedAttribute(
    named name: String, to value: Data?, ofInode inode: UInt64, _ write: AttributeWrite
  ) async throws {
    let full = try await location(ofInode: inode).full.path(percentEncoded: false)
    guard !Self.isReservedAttribute(name) else {
      throw FileSystemFailure(EPERM, "\(name) is Cairn's own attribute")
    }
    if write == .remove {
      try removeExtendedAttribute(name, at: full)
      return
    }
    try writeExtendedAttribute(name, value ?? Data(), at: full, write)
  }

  /// The names of inode `inode`'s extended attributes, Cairn's own left
  /// out.
  public func extendedAttributeNames(ofInode inode: UInt64) async throws -> [String] {
    let full = try await location(ofInode: inode).full
    return try listExtendedAttributes(at: full.path(percentEncoded: false))
      .filter { !Self.isReservedAttribute($0) }
  }

  // MARK: preallocation

  /// Reserves `length` bytes past the end of inode `inode`'s file
  /// (`F_PREALLOCATE`, `fallocate`); answers how many were reserved.
  public func preallocate(_ inode: UInt64, length: UInt64, allOrNothing: Bool, contiguous: Bool)
    async throws -> UInt64
  {
    let location = try await location(ofInode: inode)
    try await hydrate(inode: inode, at: location)
    let full = location.full.path(percentEncoded: false)
    let descriptor = try await writableDescriptor(inode, path: full, flags: O_RDWR)
    guard descriptor >= 0 else {
      throw FileSystemFailure.current("open", path: full)
    }
    defer { close(descriptor) }
    #if canImport(Darwin)
      var flags = Int32(0)
      if allOrNothing { flags |= Int32(F_ALLOCATEALL) }
      if contiguous { flags |= Int32(F_ALLOCATECONTIG) }
      var request = fstore_t(
        fst_flags: UInt32(flags), fst_posmode: F_PEOFPOSMODE, fst_offset: 0,
        fst_length: off_t(length), fst_bytesalloc: 0)
      guard fcntl(descriptor, F_PREALLOCATE, &request) == 0 else {
        throw FileSystemFailure.current("reserve space for", path: full)
      }
      return UInt64(request.fst_bytesalloc)
    #elseif canImport(Glibc)
      var info = stat()
      guard fstat(descriptor, &info) == 0 else {
        throw FileSystemFailure.current("look at", path: full)
      }
      guard cairn_linux_reserve_space(descriptor, info.st_size, off_t(length)) == 0 else {
        throw FileSystemFailure.current("reserve space for", path: full)
      }
      return length
    #endif
  }
}

// MARK: - extended attribute calls

/// `ENOATTR`: the attribute is not there (`ENODATA` on Linux).
#if canImport(Darwin)
  public let noAttributeCode = ENOATTR
#elseif canImport(Glibc)
  public let noAttributeCode = ENODATA
#endif

/// The attribute `name` of the file (or link itself) at `path`.
func readExtendedAttribute(_ name: String, at path: String) throws -> Data {
  #if canImport(Darwin)
    let options = XATTR_NOFOLLOW
    let size = getxattr(path, name, nil, 0, 0, options)
    guard size >= 0 else {
      throw FileSystemFailure.current("read attribute \(name) of", path: path)
    }
    var buffer = [UInt8](repeating: 0, count: size)
    let read = buffer.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, options) }
    guard read >= 0 else {
      throw FileSystemFailure.current("read attribute \(name) of", path: path)
    }
    // A zero-size getxattr can return a new size if the attribute grew.
    guard read <= buffer.count else { throw FileSystemFailure(ERANGE, "attribute grew during read") }
    return Data(buffer[..<read])
  #elseif canImport(Glibc)
    let size = cairn_linux_getxattr(path, name, nil, 0)
    guard size >= 0 else {
      throw FileSystemFailure.current("read attribute \(name) of", path: path)
    }
    var buffer = [UInt8](repeating: 0, count: size)
    let read = buffer.withUnsafeMutableBytes { cairn_linux_getxattr(path, name, $0.baseAddress, size) }
    guard read >= 0 else {
      throw FileSystemFailure.current("read attribute \(name) of", path: path)
    }
    // A zero-size getxattr can return a new size if the attribute grew.
    guard read <= buffer.count else { throw FileSystemFailure(ERANGE, "attribute grew during read") }
    return Data(buffer[..<read])
  #endif
}

// A sandboxed FSKit provider can create an already quarantined file. copyfile
// asks it to apply the same mark again. Only an exact, nonempty match can
// satisfy this request without a write. Let the OS enforce every change.
func quarantineAlreadyApplied(
  _ name: String, _ value: Data, _ write: Backing.AttributeWrite,
  current: @autoclosure () throws -> Data
) -> Bool {
  guard write == .set || write == .replace, name == "com.apple.quarantine",
    !value.isEmpty else { return false }
  do { return try current() == value }
  catch { return false }
}

/// A fresh FSKit file may already carry the same automatic quarantine
/// policy with a later creation timestamp. When macOS refuses to replace
/// it, leave the newer native mark in place. Never discard an event ID,
/// accept a different policy or writer, or synthesize missing metadata.
func preservesCairnQuarantine(
  _ name: String, _ value: Data, _ write: Backing.AttributeWrite, failure: Int32,
  current: @autoclosure () throws -> Data
) -> Bool {
  guard failure == EPERM, write == .set || write == .replace,
    name == "com.apple.quarantine" else { return false }
  func timestamp(_ mark: Data) -> UInt32? {
    guard mark.count == "0086;00000000;CairnFileSystem;".utf8.count,
      mark.starts(with: "0086;".utf8),
      mark.dropFirst(13).elementsEqual(";CairnFileSystem;".utf8)
    else { return nil }
    let digits = mark.dropFirst(5).prefix(8)
    guard digits.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
    return UInt32(String(decoding: digits, as: UTF8.self), radix: 16)
  }
  do {
    guard let source = timestamp(value), let destination = timestamp(try current()) else { return false }
    return destination >= source
  } catch {
    return false
  }
}

/// Sets the attribute `name` of the file (or link itself) at `path`.
func writeExtendedAttribute(
  _ name: String, _ value: Data, at path: String, _ write: Backing.AttributeWrite
) throws {
  #if canImport(Darwin)
    if quarantineAlreadyApplied(name, value, write, current: try readExtendedAttribute(name, at: path)) {
      return
    }
    var options = XATTR_NOFOLLOW
    if write == .create { options |= XATTR_CREATE }
    if write == .replace { options |= XATTR_REPLACE }
    let result = value.withUnsafeBytes { setxattr(path, name, $0.baseAddress, $0.count, 0, options) }
  #elseif canImport(Glibc)
    // XATTR_CREATE (1), XATTR_REPLACE (2).
    let flags: Int32 = write == .create ? 1 : write == .replace ? 2 : 0
    let result = value.withUnsafeBytes {
      cairn_linux_setxattr(path, name, $0.baseAddress, $0.count, flags)
    }
  #endif
  guard result == 0 else {
    let failure = FileSystemFailure.current("set attribute \(name) of", path: path)
    #if canImport(Darwin)
      if preservesCairnQuarantine(
        name, value, write, failure: failure.code, current: try readExtendedAttribute(name, at: path))
      {
        return
      }
    #endif
    throw failure
  }
}

/// Removes the attribute `name` of the file (or link itself) at `path`.
func removeExtendedAttribute(_ name: String, at path: String) throws {
  #if canImport(Darwin)
    let result = removexattr(path, name, XATTR_NOFOLLOW)
  #elseif canImport(Glibc)
    let result = cairn_linux_removexattr(path, name)
  #endif
  guard result == 0 else {
    throw FileSystemFailure.current("remove attribute \(name) of", path: path)
  }
}

/// The attribute names of the file (or link itself) at `path`.
func listExtendedAttributes(at path: String) throws -> [String] {
  #if canImport(Darwin)
    let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
  #elseif canImport(Glibc)
    let size = cairn_linux_listxattr(path, nil, 0)
  #endif
  guard size >= 0 else {
    throw FileSystemFailure.current("list attributes of", path: path)
  }
  if size == 0 { return [] }
  var buffer = [UInt8](repeating: 0, count: size)
  #if canImport(Darwin)
    let read = buffer.withUnsafeMutableBytes {
      listxattr(path, $0.baseAddress?.assumingMemoryBound(to: CChar.self), size, XATTR_NOFOLLOW)
    }
  #elseif canImport(Glibc)
    let read = buffer.withUnsafeMutableBytes { cairn_linux_listxattr(path, $0.baseAddress, size) }
  #endif
  guard read >= 0 else {
    throw FileSystemFailure.current("list attributes of", path: path)
  }
  return buffer[..<read].split(separator: 0).compactMap { String(bytes: $0, encoding: .utf8) }
}

/// `UTIME_OMIT` for `futimens` — keep the time already on the file.
private let utimeOmit = 1_073_741_822

/// A `Date` as `timespec`.
private func timespec(_ date: Date) -> timespec {
  let seconds = date.timeIntervalSince1970
  return timespec(
    tv_sec: Int(seconds.rounded(.down)),
    tv_nsec: Int((seconds - seconds.rounded(.down)) * 1e9))
}

/// `File::set_times` via `futimens` on an opened file.
private func setTimes(_ path: URL, accessed: Date, modified: Date) throws {
  let descriptor = open(path.path(percentEncoded: false), O_RDONLY)
  guard descriptor >= 0 else {
    throw posixFailure("open", path: path)
  }
  defer { close(descriptor) }
  var times = [timespec(accessed), timespec(modified)]
  guard futimens(descriptor, &times) == 0 else {
    throw posixFailure("set times of", path: path)
  }
}

// MARK: - the platform implementation

/// The plain-backing `WorkspacePlatform` the daemon runs on: the files
/// live at the workspace `root` itself, so there is no separate backing
/// folder to register — placeholders carry `user.cairn.blob`, an
/// unfilled folder `user.cairn.dir`, and downloads hydrate in place.
///
/// The helpers above — `registerBacking`, `releaseBacking`,
/// `writePlaceholders`, `fillBackingDirectory`, `updateBackingFile`,
/// `backingIsDehydrated` — carry `backing.rs`'s semantics; the real
/// provider ports (FUSE, File Provider) that keep a separate backing
/// folder land in this spot.
public struct BackingPlatform: WorkspacePlatform {
  /// The Kten store, here for the provider ports the platform grows into.
  public let store: LocalStore

  public init(store: LocalStore = LocalStore()) {
    self.store = store
  }

  /// `platform::register` for plain backing: `root` is the files root —
  /// no `.files` folder, so `nil`.
  public func register(root: URL, id workspaceId: String) async throws -> URL? {
    nil
  }

  /// `platform::root`: the mount point is the user-visible path.
  public func userVisibleRoot(root: URL, id workspaceId: String) async throws -> URL {
    root
  }

  /// `platform::unregister`: `backing::release` — when a separate files
  /// folder ever exists, its downloaded files move into `root` first.
  public func unregister(root: URL, id workspaceId: String, files: URL?) async throws {
    guard let files, files.path(percentEncoded: false) != root.path(percentEncoded: false)
    else { return }
    try releaseBacking(root: root, files: files)
  }

  /// `platform::create_placeholders`.
  public func createPlaceholders(in directory: URL, entries: [ViewEntry]) async throws {
    try await WorkspaceScanBudget.shared.withBlockingPermit {
      try writePlaceholders(in: directory, entries: entries)
    }
  }

  /// `platform::fill_dir`.
  public func fillDirectory(_ directory: URL, entries: [ViewEntry]) async throws {
    try await WorkspaceScanBudget.shared.withBlockingPermit {
      try fillBackingDirectory(directory, entries: entries)
    }
  }

  /// `platform::update_file`: rewrite the placeholder; the contents are
  /// fetched when the file is opened (or by `fetch` for a real file).
  public func updateFile(
    at file: URL, path: String, entry: ViewEntry,
    fetch: @Sendable () async throws -> Data
  ) async throws {
    if entry.isLink {
      try writeLink(file, target: try await fetch())
      return
    }
    if let metadata = try FileStat.lookup(file), isPlaceholder(file, metadata) {
      try updateBackingFile(at: file, entry: entry)
      return
    }
    let bytes = try await fetch()
    try writeWhole(file, bytes, executable: entry.executable)
  }

  /// `platform::changed`: the projection reads live state — nothing to do.
  public func changed(workspace: Workspace) async {}

  /// `platform::is_dehydrated`.
  public func isDehydrated(file: URL, metadata: FileStat) -> Bool {
    backingIsDehydrated(file, metadata)
  }
}
