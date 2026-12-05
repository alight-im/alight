//! Linux directory watches for status invalidation.
//!
//! inotify is treated as an invalidation journal, never as proof that the
//! tree is clean: watch installation failure, a read failure, a queue
//! overflow, or loss of the root watch all force the scanner back to its
//! full metadata walk. While the watch is healthy, every event carries a
//! generation; a scan clears only the events that preceded it, so a write
//! racing the scan is examined again rather than silently folded into a
//! possibly stale answer.

import CairnAPIExternalFramework
import Foundation

#if os(Linux)
  import Glibc

  /// One drained invalidation snapshot. `generation` is the newest event
  /// the watcher had consumed when the scan began.
  struct WorkspaceWatchInvalidation: Sendable {
    var generation: UInt64
    var paths: Set<String>
    var overflowed: Bool
    var scanEverything: Bool
    var failed: Bool
  }

  /// One directory entry, with the filesystem type `readdir` already knows.
  private struct WatchDirectoryEntry {
    var name: String
    var type: UInt8
  }

  /// The entries of one directory without statting every child. Linux
  /// filesystems normally supply `d_type`; `DT_UNKNOWN` callers resolve one
  /// entry at a time.
  private func watchDirectoryEntries(_ path: String) -> [WatchDirectoryEntry]? {
    guard let stream = opendir(path) else { return nil }
    defer { closedir(stream) }
    var entries: [WatchDirectoryEntry] = []
    while let entry = readdir(stream) {
      let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
      }
      if name == "." || name == ".." { continue }
      entries.append(WatchDirectoryEntry(name: name, type: entry.pointee.d_type))
    }
    return entries
  }

  /// A recursive inotify watch over one workspace backing root.
  actor WorkspaceDirectoryWatch {
    private let descriptor: Int32
    private let rootPath: String
    private var directoriesByWatch: [Int32: String] = [:]
    private var watchesByDirectory: [String: Int32] = [:]
    private var generation: UInt64 = 0
    private var dirty: [String: UInt64] = [:]
    private var overflowGeneration: UInt64?
    private var fullScanGeneration: UInt64?
    private var failed = false

    /// Watches every real directory under `rootPath`. Symlinked directories
    /// are not followed, matching the scanner's `lstat` view of the tree.
    init?(rootPath: String) {
      var rootPath = rootPath
      while rootPath.count > 1 && rootPath.hasSuffix("/") { rootPath.removeLast() }
      self.rootPath = rootPath
      descriptor = inotify_init1(Int32(IN_NONBLOCK | IN_CLOEXEC))
      guard descriptor >= 0 else { return nil }
    }

    /// Install the initial recursive watches. This is asynchronous only so
    /// actor isolation is explicit; failure means the caller must use the
    /// scanner's ordinary full metadata walk instead.
    func install() throws {
      try installTree(absolute: rootPath, relative: "")
      guard watchesByDirectory[""] != nil else {
        throw ClientError("watch \(rootPath): the root directory cannot be watched")
      }
    }

    deinit {
      _ = Glibc.close(descriptor)
    }

    /// Whether a watch error should disable this watcher rather than merely
    /// race a directory that vanished during installation.
    private func fatalWatchError(_ code: Int32) -> Bool {
      code != ENOENT && code != ENOTDIR
    }

    /// Add one directory watch. Existing watches are idempotent because a
    /// directory move can be rediscovered while its queued events are still
    /// being drained.
    private func addWatch(absolute: String, relative: String) throws {
      if watchesByDirectory[relative] != nil { return }
      let watch = absolute.withCString { path in
        inotify_add_watch(
          descriptor, path,
          UInt32(
            IN_CREATE | IN_MODIFY | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO
              | IN_ATTRIB | IN_DELETE_SELF | IN_MOVE_SELF))
      }
      guard watch >= 0 else {
        let code = errno
        if fatalWatchError(code) {
          throw ClientError(
            "watch \(absolute): \(String(cString: strerror(code)))")
        }
        return
      }
      if let previous = directoriesByWatch[watch], previous != relative {
        // inotify watches the directory inode, not one pathname. A directory
        // that was moved out and back can therefore return an existing watch
        // id; rekeying it is required before future events mean the new path.
        watchesByDirectory.removeValue(forKey: previous)
      }
      directoriesByWatch[watch] = relative
      watchesByDirectory[relative] = watch
    }

    /// Add watches below one directory. The walk is iterative so a deep
    /// workspace cannot recurse through the kernel type's call stack; it is
    /// used both at startup and when a whole new directory enters the tree.
    private func installTree(absolute root: String, relative rootRelative: String) throws {
      var stack = [(absolute: root, relative: rootRelative)]
      var seen: Set<String> = []
      while let (absolute, relative) = stack.popLast() {
        guard seen.insert(relative).inserted else { continue }
        // A build folder (`.build`, `DerivedData`, one tagged
        // `CACHEDIR.TAG`) is never status's business: no watch inside it,
        // so a build's thousands of writes raise no invalidations.
        let name = relative.split(separator: "/").last.map(String.init) ?? ""
        if !relative.isEmpty
          && buildOutput(name, at: URL(fileURLWithPath: absolute, isDirectory: true))
        {
          continue
        }
        try addWatch(absolute: absolute, relative: relative)
        guard let entries = watchDirectoryEntries(absolute) else { continue }
        for entry in entries {
          let childAbsolute = joinFileSystemPath(absolute, entry.name)
          let childRelative = join(relative, entry.name)
          let isDirectory: Bool
          if entry.type == DT_DIR {
            isDirectory = true
          } else if entry.type == DT_UNKNOWN {
            do {
              isDirectory = try FileStat.lookup(path: childAbsolute)?.isDirectory ?? false
            } catch {
              noteFailure("look at \(childAbsolute)", error)
              isDirectory = false
            }
          } else {
            isDirectory = false
          }
          if isDirectory {
            stack.append((absolute: childAbsolute, relative: childRelative))
          }
        }
      }
    }

    /// Rekey a moved directory subtree. inotify watches follow the inode
    /// across the rename, so dropping and reinstalling every watch would both
    /// cost a syscall per descendant and open a small event-loss window.
    private func moveWatches(from old: String, to new: String) {
      removeWatches(under: new, unlink: false)
      let moving = directoriesByWatch.filter { _, path in
        path == old || path.hasPrefix(old + "/")
      }
      for (watch, path) in moving {
        let suffix = String(path.dropFirst(old.count))
        let moved = new + suffix
        directoriesByWatch[watch] = moved
        watchesByDirectory.removeValue(forKey: path)
        watchesByDirectory[moved] = watch
      }
    }

    /// Remove every watch at or under `relative`, optionally asking the
    /// kernel to remove it too. Deletion already removes the kernel watch;
    /// a move does not, so moves need the explicit form.
    private func removeWatches(under relative: String, unlink: Bool) {
      let doomed = directoriesByWatch.filter { _, path in
        path == relative || path.hasPrefix(relative + "/")
      }
      for (watch, path) in doomed {
        directoriesByWatch.removeValue(forKey: watch)
        watchesByDirectory.removeValue(forKey: path)
        if unlink {
          _ = inotify_rm_watch(descriptor, watch)
        }
      }
    }

    /// The next invalidation generation and the path it concerns.
    private func note(_ path: String) {
      generation += 1
      dirty[path] = generation
      if path == ".gitignore" || path == ".cairnignore" {
        fullScanGeneration = generation
      }
      if path.hasSuffix("/CACHEDIR.TAG") || path == "CACHEDIR.TAG" {
        let directory = parent(path)
        generation += 1
        dirty[directory] = generation
      }
    }

    private func noteOverflow() {
      generation += 1
      overflowGeneration = generation
    }

    /// Events currently consumed. The journal itself remains in place until
    /// a successful scan calls `clearScanned`.
    func drain() -> WorkspaceWatchInvalidation {
      if failed { return invalidation() }
      let byteCount = 256 * 1024
      let eventStride = MemoryLayout<inotify_event>.stride
      let raw = UnsafeMutableRawBufferPointer.allocate(
        byteCount: byteCount, alignment: MemoryLayout<inotify_event>.alignment)
      defer { raw.deallocate() }

      var events: [WorkspaceDirectoryWatchEvent] = []
      while true {
        let count = Glibc.read(descriptor, raw.baseAddress, byteCount)
        if count < 0 {
          if errno == EINTR { continue }
          if errno == EAGAIN || errno == EWOULDBLOCK { break }
          failed = true
          return invalidation()
        }
        if count == 0 { break }
        var offset = 0
        while offset + eventStride <= count {
          guard let base = raw.baseAddress else { break }
          let event = base.advanced(by: offset).load(as: inotify_event.self)
          let nameStart = offset + eventStride
          let nameEnd = min(nameStart + Int(event.len), count)
          var name = ""
          if nameEnd > nameStart {
            let bytes = UnsafeRawBufferPointer(
              start: base.advanced(by: nameStart), count: nameEnd - nameStart)
            let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
            name = String(decoding: bytes[..<end], as: UTF8.self)
          }
          events.append(
            WorkspaceDirectoryWatchEvent(
              watch: event.wd, mask: event.mask, cookie: event.cookie,
              name: name))
          offset += eventStride + Int(event.len)
        }
        if count < byteCount { break }
      }
      process(events)
      return invalidation()
    }

    /// Consume one batch. Directory moves are paired by cookie here: an
    /// unmatched move-out drops the subtree's watches, while a move-in (or
    /// creation) installs watches recursively because events that happened
    /// before the new watches existed are found by the dirty subtree scan.
    private func process(_ events: [WorkspaceDirectoryWatchEvent]) {
      var movedFrom: [UInt32: String] = [:]
      for event in events {
        if (event.mask & UInt32(IN_Q_OVERFLOW)) != 0 {
          noteOverflow()
          continue
        }
        guard let directory = directoriesByWatch[event.watch] else { continue }
        let path = event.name.isEmpty ? directory : join(directory, event.name)
        let isDirectory = (event.mask & UInt32(IN_ISDIR)) != 0

        if (event.mask & UInt32(IN_IGNORED)) != 0 {
          directoriesByWatch.removeValue(forKey: event.watch)
          watchesByDirectory.removeValue(forKey: directory)
          if directory.isEmpty { failed = true }
          continue
        }
        if (event.mask & (UInt32(IN_DELETE_SELF) | UInt32(IN_MOVE_SELF))) != 0 {
          note(path)
          if directory.isEmpty { failed = true }
          continue
        }

        if (event.mask & UInt32(IN_MOVED_FROM)) != 0, isDirectory {
          movedFrom[event.cookie] = path
        }
        note(path)

        if isDirectory, (event.mask & UInt32(IN_DELETE)) != 0 {
          removeWatches(under: path, unlink: false)
        }
        if isDirectory, (event.mask & UInt32(IN_CREATE)) != 0 {
          let absolute = joinFileSystemPath(rootPath, path)
          do {
            try installTree(absolute: absolute, relative: path)
          } catch {
            failed = true
          }
        }
        if isDirectory, (event.mask & UInt32(IN_MOVED_TO)) != 0 {
          let absolute = joinFileSystemPath(rootPath, path)
          if let old = movedFrom.removeValue(forKey: event.cookie) {
            moveWatches(from: old, to: path)
          }
          do {
            try installTree(absolute: absolute, relative: path)
          } catch {
            failed = true
          }
        }
      }
      for old in movedFrom.values {
        removeWatches(under: old, unlink: true)
      }
    }

    private func invalidation() -> WorkspaceWatchInvalidation {
      WorkspaceWatchInvalidation(
        generation: generation,
        paths: Set(dirty.keys),
        overflowed: overflowGeneration != nil,
        scanEverything: fullScanGeneration != nil,
        failed: failed)
    }

    /// Clear only invalidations at or before `scanGeneration`. Anything
    /// newer raced the scan and must be inspected by the next one.
    func clearScanned(scanGeneration: UInt64) {
      dirty = dirty.filter { _, eventGeneration in eventGeneration > scanGeneration }
      if let generation = overflowGeneration, generation <= scanGeneration {
        overflowGeneration = nil
      }
      if let generation = fullScanGeneration, generation <= scanGeneration {
        fullScanGeneration = nil
      }
    }
  }

  /// The concrete event shape, outside the actor so nested-type rules do not
  /// leak into the parser's local helper.
  private struct WorkspaceDirectoryWatchEvent {
    var watch: Int32
    var mask: UInt32
    var cookie: UInt32
    var name: String
  }
#endif
