import Foundation

#if os(Windows)
  import WinSDK
#elseif canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Bionic)
  import Bionic
#elseif canImport(WASILibc)
  import WASILibc
#endif

#if canImport(Darwin)
@_silgen_name("renameatx_np")
private func darwinRenameNoReplace(
  _ fromFD: Int32, _ from: UnsafePointer<CChar>, _ toFD: Int32, _ to: UnsafePointer<CChar>,
  _ flags: UInt32
) -> Int32
#elseif canImport(Glibc) || canImport(Musl) || canImport(Bionic)
@_silgen_name("renameat2")
private func linuxRenameNoReplace(
  _ fromFD: Int32, _ from: UnsafePointer<CChar>, _ toFD: Int32, _ to: UnsafePointer<CChar>,
  _ flags: UInt32
) -> Int32
#endif

// Release artifacts are operator-visible outputs: a partially written archive,
// metadata record or extracted tree must never appear under its final name.
// Outputs are therefore written below a random sibling and renamed only after
// their bytes are complete and synchronized. The final path must not exist;
// rename failure never replaces whatever appeared there. Bytes inside an
// output file or tree are synchronized before the rename, and the directory
// chain is synchronized after it, so a power cut does not resurrect an empty
// or stale namespace entry as a publishable artifact.
enum AtomicOutputError: Error {
  case conflict
  case unwritable
}

func atomicStagingURL(for finalURL: URL) -> URL {
  finalURL.deletingLastPathComponent()
    .appendingPathComponent(".tarwin-output-\(UUID().uuidString)")
}

/// Whether any filesystem object occupies `url`, without following a symbolic
/// link. `FileManager.fileExists` answers false for a dangling link although
/// that link is still a namespace object an output must never replace. Cocoa's
/// item attributes classify the link itself on the supported hosts, including
/// when its target is absent. When even that lookup cannot decide, fail closed:
/// an output conflict is always safer than replacing foreign namespace.
func atomicOutputExists(at url: URL) -> Bool {
  do {
    _ = try FileManager.default.attributesOfItem(atPath: url.path)
    return true
  } catch let error as NSError {
    let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
    if (error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError)
      || (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == 2)
    {
      return false
    }
    // Any lookup failure other than proven absence is undecidable foreign
    // damage; treating it as present keeps the no-overwrite boundary
    // conservative rather than destructive.
    return true
  }
}

/// Whether any filesystem object occupies `path`, without following a symbolic
/// link at that final component.
func atomicOutputExists(atPath path: String) -> Bool {
  atomicOutputExists(at: URL(fileURLWithPath: path))
}

#if !os(Windows) && !os(WASI)
private func synchronizeHostedFileDescriptor(_ descriptor: Int32) -> Bool {
  #if canImport(Darwin)
    // macOS orders `fsync` differently from its power-cut barrier. Ask for
    // the full barrier first and use `fsync` where a volume cannot perform it.
    if fcntl(descriptor, F_FULLFSYNC) == 0 { return true }
  #endif
  return fsync(descriptor) == 0
}
#endif

/// Flush one file or directory as far toward persistent media as the host
/// platform orders it. POSIX systems use one descriptor for either kind of
/// object; Windows needs its directory-capable handle form, while WASI leaves
/// durability to the host runtime that owns the filesystem.
func synchronizeAtomicFileSystemObject(_ url: URL, directory: Bool = false) -> Bool {
  #if os(Windows)
    let handle = url.withUnsafeFileSystemRepresentation { path -> HANDLE? in
      guard let path else { return nil }
      let flags = directory ? DWORD(FILE_FLAG_BACKUP_SEMANTICS) : DWORD(FILE_ATTRIBUTE_NORMAL)
      return String(cString: path).withCString(encodedAs: UTF16.self) {
        CreateFileW(
          $0, DWORD(GENERIC_READ),
          DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
          nil, DWORD(OPEN_EXISTING), flags, nil)
      }
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else { return false }
    defer { CloseHandle(handle) }
    return FlushFileBuffers(handle)
  #elseif os(WASI)
    _ = url
    return true
  #else
    return url.withUnsafeFileSystemRepresentation { name in
      guard let name else { return false }
      let descriptor = open(name, O_RDONLY)
      guard descriptor >= 0 else { return false }
      defer { _ = close(descriptor) }
      return synchronizeHostedFileDescriptor(descriptor)
    }
  #endif
}

/// Synchronize a directory and its ancestors from the leaf upward. A rename
/// into a newly made output directory is durable only when both the entries
/// inside it and the entries that name those directories are durable. The
/// chain length is the path's constant depth, not a function of the artifact.
func synchronizeAtomicDirectoryChain(
  at directory: URL,
  synchronize: (URL) -> Bool = { synchronizeAtomicFileSystemObject($0, directory: true) }
) -> Bool {
  var current = directory.standardizedFileURL
  while true {
    guard synchronize(current) else { return false }
    let parent = current.deletingLastPathComponent().standardizedFileURL
    guard parent.path != current.path else { return true }
    current = parent
  }
}

/// Synchronize every regular file and directory in a staging tree, children
/// before their parents. Package publication trees have a bounded object
/// count, so this is one constant-bound durability pass rather than a scan
/// whose shape depends on host history.
func synchronizeAtomicTree(
  at root: URL,
  synchronize: (URL, Bool) -> Bool = { synchronizeAtomicFileSystemObject($0, directory: $1) }
) -> Bool {
  var rootIsDirectory = ObjCBool(false)
  guard FileManager.default.fileExists(atPath: root.path, isDirectory: &rootIsDirectory),
    rootIsDirectory.boolValue,
    let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
  else { return false }
  var objects = [root]
  for case let object as URL in enumerator { objects.append(object) }
  objects.sort {
    let leftDepth = $0.pathComponents.count
    let rightDepth = $1.pathComponents.count
    if leftDepth != rightDepth { return leftDepth > rightDepth }
    return $0.path < $1.path
  }
  for object in objects {
    var isDirectory = ObjCBool(false)
    guard FileManager.default.fileExists(atPath: object.path, isDirectory: &isDirectory),
      let values = try? object.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    else { return false }
    // A link inside an output tree is foreign damage, never synchronizable
    // content: its target's kind must not classify the tree object whether or
    // not the host's resource values resolve links.
    guard values.isSymbolicLink != true else { return false }
    let directory = isDirectory.boolValue
    guard directory || values.isRegularFile == true else { return false }
    guard synchronize(object, directory) else { return false }
  }
  return true
}

private func withAtomicOutputFileSystemPaths<R>(
  _ staging: URL, _ final: URL,
  _ body: (UnsafePointer<CChar>, UnsafePointer<CChar>) -> R
) -> R? {
  staging.withUnsafeFileSystemRepresentation { stagingPath in
    guard let stagingPath else { return nil }
    return final.withUnsafeFileSystemRepresentation { finalPath in
      guard let finalPath else { return nil }
      return body(stagingPath, finalPath)
    }
  }
}

#if os(Windows)
private func windowsWidePath(_ url: URL) -> String? {
  url.withUnsafeFileSystemRepresentation { path in
    guard let path else { return nil }
    return String(cString: path)
  }
}
#endif

/// Rename without replacement using the host's atomic namespace operation.
/// The initial existence check only rejects the common conflict early; this
/// syscall is the actual race-free boundary. Platforms without an atomic
/// no-replace operation fall back to Foundation's documented non-replacing
/// move rather than weakening the result type seen by callers.
private func renameAtomicOutputNoReplace(staging: URL, final: URL) -> Bool {
  #if os(Windows)
    guard let stagingPath = windowsWidePath(staging), let finalPath = windowsWidePath(final)
    else { return false }
    return stagingPath.withCString(encodedAs: UTF16.self) { stagingWide in
      finalPath.withCString(encodedAs: UTF16.self) { finalWide in
        MoveFileExW(stagingWide, finalWide, 0)
      }
    }
  #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Bionic)
    let renamed: Int32? = withAtomicOutputFileSystemPaths(staging, final) { stagingPath, finalPath in
      #if canImport(Darwin)
        // RENAME_EXCL.
        return darwinRenameNoReplace(AT_FDCWD, stagingPath, AT_FDCWD, finalPath, 4)
      #else
        // RENAME_NOREPLACE.
        return linuxRenameNoReplace(AT_FDCWD, stagingPath, AT_FDCWD, finalPath, 1)
      #endif
    }
    guard let renamed else { return false }
    return renamed == 0
  #else
    do { try FileManager.default.moveItem(at: staging, to: final) }
    catch { return false }
    return true
  #endif
}

/// Move a complete output into place and synchronize the directory chain that
/// names it. The caller has synchronized the output's own bytes already. If
/// the post-rename barrier fails, the operation fails even when the complete
/// bytes were renamed: the caller must never receive success without the
/// durability contract. The complete output is left alone on that failure
/// rather than recursively removing a path that concurrent foreign damage may
/// have replaced.
func moveAtomicOutputIntoPlace(staging: URL, final: URL) -> Bool {
  guard !atomicOutputExists(at: final) else { return false }
  guard renameAtomicOutputNoReplace(staging: staging, final: final) else { return false }
  return synchronizeAtomicDirectoryChain(at: final.deletingLastPathComponent())
}

/// Move a complete output tree into place after synchronizing every object in
/// the tree, then the directory chain that names its root.
func moveAtomicTreeIntoPlace(staging: URL, final: URL) -> Bool {
  guard synchronizeAtomicTree(at: staging) else { return false }
  return moveAtomicOutputIntoPlace(staging: staging, final: final)
}

struct AtomicFileOutput {
  var finalURL: URL
  var stagingURL: URL
  var handle: FileHandle
  private var closed = false
  private var moved = false

  init(finalURL: URL, stagingURL: URL, handle: FileHandle) {
    self.finalURL = finalURL
    self.stagingURL = stagingURL
    self.handle = handle
  }

  mutating func finish() throws {
    do {
      try handle.close()
      closed = true
    } catch { throw AtomicOutputError.unwritable }
    guard synchronizeAtomicFileSystemObject(stagingURL),
      moveAtomicOutputIntoPlace(staging: stagingURL, final: finalURL)
    else {
      throw AtomicOutputError.unwritable
    }
    moved = true
  }

  mutating func abandon() {
    if !closed {
      try? handle.close()
      closed = true
    }
    if !moved { try? FileManager.default.removeItem(at: stagingURL) }
  }
}

func openAtomicFileOutput(_ output: String) throws -> AtomicFileOutput {
  let finalURL = URL(fileURLWithPath: output)
  guard !atomicOutputExists(at: finalURL) else {
    throw AtomicOutputError.conflict
  }
  let stagingURL = atomicStagingURL(for: finalURL)
  guard FileManager.default.createFile(atPath: stagingURL.path, contents: nil),
    let handle = try? FileHandle(forWritingTo: stagingURL)
  else {
    try? FileManager.default.removeItem(at: stagingURL)
    throw AtomicOutputError.unwritable
  }
  return AtomicFileOutput(finalURL: finalURL, stagingURL: stagingURL, handle: handle)
}
