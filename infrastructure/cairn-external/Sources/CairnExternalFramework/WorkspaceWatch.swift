//! Linux and macOS directory watches for status invalidation.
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

/// One drained invalidation snapshot. `generation` is the newest event
/// the watcher had consumed when the scan began.
struct WorkspaceWatchInvalidation: Sendable {
  var generation: UInt64
  var paths: Set<String>
  var overflowed: Bool
  var scanEverything: Bool
  var failed: Bool
}

/// During a build the next command can be millions of events away. Past
/// the limit one generation invalidates all cached coverage. New events
/// advance that generation even while a scan of the earlier one runs.
struct DirtyPaths {
  private let limit: Int
  private var generations: [String: UInt64] = [:]
  private(set) var overflow: UInt64?

  init(limit: Int = 4096) {
    self.limit = limit
  }

  var paths: Set<String> { Set(generations.keys) }

  mutating func record(_ path: String, at generation: UInt64) {
    if overflow != nil || (generations.count >= limit && generations[path] == nil) {
      generations.removeAll()
      overflow = generation
    } else {
      generations[path] = generation
    }
  }

  mutating func clear(through generation: UInt64) {
    generations = generations.filter { $0.value > generation }
    if let overflow, overflow <= generation { self.overflow = nil }
  }
}

/// Writes inside a build folder (`.build`, `DerivedData` and the other
/// fixed names) are never status's business, matching the Linux watch that
/// simply never installs watches there: compile output churn raises no
/// invalidations either way.
func workspaceBuildOutputPath(_ relative: String) -> Bool {
  for component in relative.split(separator: "/") {
    if [".build", ".swiftpm", "DerivedData", "node_modules", ".gradle", "__pycache__"]
      .contains(String(component)) || component.hasPrefix(".build-")
    {
      return true
    }
  }
  return false
}

#if os(Linux)
  import Glibc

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
    private var dirty = DirtyPaths()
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
      dirty.record(path, at: generation)
      if path == ".gitignore" || path == ".cairnignore" {
        fullScanGeneration = generation
      }
      if path.hasSuffix("/CACHEDIR.TAG") || path == "CACHEDIR.TAG" {
        let directory = parent(path)
        generation += 1
        dirty.record(directory, at: generation)
      }
    }

    private func noteOverflow() {
      generation += 1
      overflowGeneration = generation
    }

    /// Events currently consumed. The journal itself remains in place until
    /// a successful scan calls `clearScanned`.
    func drain(synchronize _: Bool = true) -> WorkspaceWatchInvalidation {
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
        paths: dirty.paths,
        overflowed: overflowGeneration != nil || dirty.overflow != nil,
        scanEverything: fullScanGeneration != nil,
        failed: failed)
    }

    /// Clear only invalidations at or before `scanGeneration`. Anything
    /// newer raced the scan and must be inspected by the next one.
    func clearScanned(scanGeneration: UInt64) {
      dirty.clear(through: scanGeneration)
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
#elseif os(macOS)
  import CoreServices

  /// The callback's event sink. FSEvents delivers on a dispatch queue rather
  /// than inside the actor, so the box is lock-protected shared state the
  /// actor drains. A marker on the same volume fences cached reads.
  private final class WorkspaceWatchEventBox: @unchecked Sendable {
    struct Event {
      var path: String
      var generation: UInt64
      var mustScanSubdirectories: Bool
      var overflowed: Bool
      var rootChanged: Bool
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var pending: [Event] = []
    private var rootChanged = false
    private var marker: (path: String, ready: DispatchSemaphore)?
    /// The watched root's physical path, with a trailing slash.
    private let rootPrefix: String

    init(rootPath: String) {
      rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    }

    func expect(_ path: String) -> DispatchSemaphore {
      let ready = DispatchSemaphore(value: 0)
      lock.lock()
      marker = (path, ready)
      lock.unlock()
      return ready
    }

    func note(path: String, flags: FSEventStreamEventFlags) {
      lock.lock()
      if let marker, marker.path == path {
        self.marker = nil
        marker.ready.signal()
      }
      // The end of a replayed history is a marker, not a change.
      if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 {
        lock.unlock()
        return
      }
      // Build output is never status's business. Dropping it here, before
      // it is queued, keeps a build's millions of writes from overflowing
      // the queue below and forcing the next status into a full walk.
      if path.hasPrefix(rootPrefix),
        workspaceBuildOutputPath(String(path.dropFirst(rootPrefix.count)))
      {
        lock.unlock()
        return
      }
      generation += 1
      rootChanged = rootChanged || flags & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
      // The callback queue can fill before the actor ever drains it.
      // Preserve loss of the root separately, since that retires the watch.
      if pending.count >= 4096 {
        pending = [Event(
          path: "", generation: generation, mustScanSubdirectories: false,
          overflowed: true, rootChanged: rootChanged)]
        lock.unlock()
        return
      }
      pending.append(
        Event(
          path: path,
          generation: generation,
          mustScanSubdirectories: flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0,
          overflowed: flags
            & FSEventStreamEventFlags(
              kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagEventIdsWrapped) != 0,
          rootChanged: flags & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0))
      lock.unlock()
    }

    func drain() -> [Event] {
      lock.lock()
      defer { lock.unlock() }
      let events = pending
      pending = []
      rootChanged = false
      return events
    }
  }

  /// The shared delivery queue: every workspace's stream delivers here.
  /// Appending to a box is cheap, so serialization across streams costs
  /// nothing against the scanner work the events schedule.
  private let workspaceWatchQueue = DispatchQueue(label: "cairn.workspace-watch")

  private func workspaceWatchCallback(
    _ stream: ConstFSEventStreamRef,
    _ clientInfo: UnsafeMutableRawPointer?,
    _ eventCount: Int,
    _ eventPaths: UnsafeMutableRawPointer,
    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIds: UnsafePointer<FSEventStreamEventId>
  ) {
    guard let clientInfo else { return }
    let box = Unmanaged<WorkspaceWatchEventBox>.fromOpaque(clientInfo)
      .takeUnretainedValue()
    let array = unsafeBitCast(eventPaths, to: CFArray.self)
    guard let paths = array as? [String] else { return }
    for index in 0..<min(eventCount, paths.count) {
      box.note(path: paths[index], flags: eventFlags[index])
    }
  }

  /// A recursive FSEvents watch over one workspace backing root. Where
  /// inotify needs one watch per directory, FSEvents is recursive by nature;
  /// the journal protocol the scanner consumes is otherwise identical. The
  /// stream is a hint, never proof: drops, id wraps, a root change, or a
  /// subdirectory-scan demand all force the scanner back toward its full
  /// metadata walk.
  actor WorkspaceDirectoryWatch {
    private let rootPath: String
    // `nonisolated` only so the deinit can tear the stream down; every other
    // access is actor-isolated. Stop/invalidate/release is thread-safe.
    nonisolated(unsafe) private var stream: FSEventStreamRef?
    private let box: WorkspaceWatchEventBox
    private let markerDirectory: String
    /// The FSEvents id to replay from, or nil to start now.
    private let since: UInt64?
    /// Whether the replay of the history since `since` may still be
    /// arriving: until the first fence passes, that replay is ahead of it.
    private var replaying: Bool
    /// The identity of the root's volume event history: a stored event id
    /// means something only on the same history.
    nonisolated let volumeIdentity: String?
    private var generation: UInt64 = 0
    private var dirty = DirtyPaths()
    private var overflowGeneration: UInt64?
    private var fullScanGeneration: UInt64?
    private var failed = false

    /// FSEvents reports physical paths. Resolve the root once so opening a
    /// workspace through an alias cannot silently discard every event.
    /// `since`: replay every change after that event id (from a scan an
    /// earlier daemon stored), so a restarted daemon resumes the journal
    /// instead of walking the whole tree again.
    init?(rootPath: String, since: UInt64? = nil) {
      guard let physical = realpath(rootPath, nil) else { return nil }
      defer { free(physical) }
      self.rootPath = String(cString: physical)
      self.since = since
      replaying = since != nil
      box = WorkspaceWatchEventBox(rootPath: self.rootPath)
      guard let temporary = realpath(FileManager.default.temporaryDirectory.path(percentEncoded: false), nil)
      else { return nil }
      defer { free(temporary) }
      markerDirectory = String(cString: temporary) + "/cairn-watch-\(UUID().uuidString)"
      var rootInfo = stat()
      var temporaryInfo = stat()
      guard stat(physical, &rootInfo) == 0,
        stat(temporary, &temporaryInfo) == 0,
        rootInfo.st_dev == temporaryInfo.st_dev,
        mkdir(markerDirectory, 0o700) == 0
      else { return nil }
      volumeIdentity = FSEventsCopyUUIDForDevice(rootInfo.st_dev)
        .flatMap { CFUUIDCreateString(nil, $0) as String? }
    }

    /// The newest FSEvents id on this machine: a scan that starts after it
    /// reflects every change up to it, so it is the id to resume from.
    nonisolated static func currentEventId() -> UInt64 {
      UInt64(FSEventsGetCurrentEventId())
    }

    /// The retained box reference balancing `passRetained` at install time.
    /// Held until the deinit has proof no callback can still be running.
    private var retainedBox: Unmanaged<WorkspaceWatchEventBox>?

    /// Create and start the stream. Failure means the caller must use the
    /// scanner's ordinary full metadata walk instead.
    func install() throws {
      var context = FSEventStreamContext()
      let retained = Unmanaged.passRetained(box)
      context.info = retained.toOpaque()
      let flags = FSEventStreamCreateFlags(
        kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
          | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
      guard
        let stream = FSEventStreamCreate(
          nil, workspaceWatchCallback, &context, [rootPath, markerDirectory] as CFArray,
          since.map { FSEventStreamEventId($0) } ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
          0.01, flags)
      else {
        retained.release()
        throw ClientError("watch \(rootPath): the event stream cannot be created")
      }
      FSEventStreamSetDispatchQueue(stream, workspaceWatchQueue)
      guard FSEventStreamStart(stream) else {
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        retained.release()
        throw ClientError("watch \(rootPath): the event stream cannot start")
      }
      retainedBox = retained
      self.stream = stream
    }

    deinit {
      if let stream {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
      }
      // A callback already delivered to the queue can outlive the stream;
      // the barrier runs after anything the queue had accepted, after which
      // no running callback can still touch the box and the install-time
      // retain can be balanced safely. Callbacks only take the box lock, so
      // the barrier cannot deadlock against one.
      if let retainedBox {
        workspaceWatchQueue.sync {}
        retainedBox.release()
      }
      _ = rmdir(markerDirectory)
    }


    private func note(_ path: String, eventGeneration: UInt64) {
      generation = max(generation, eventGeneration)
      dirty.record(path, at: eventGeneration)
      if path == ".gitignore" || path == ".cairnignore" {
        fullScanGeneration = eventGeneration
      }
      if path.hasSuffix("/CACHEDIR.TAG") || path == "CACHEDIR.TAG" {
        let directory = path.split(separator: "/").dropLast().joined(separator: "/")
        dirty.record(directory, at: eventGeneration)
      }
    }

    /// FlushSync can finish before the service receives a recent write.
    /// Observe a later event in this stream before reusing a cached scan.
    /// Use a fresh name so coalescing cannot satisfy a later wait early.
    private func synchronizeEvents() -> Bool {
      let path = markerDirectory + "/" + UUID().uuidString
      let ready = box.expect(path)
      let fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
      guard fd >= 0 else { return false }
      close(fd)
      defer { _ = unlink(path) }
      // A resumed watch first replays the history since its stored id; the
      // fence arrives after all of it, which can take far longer than a live
      // stream's round trip. Timing that out would retire the watch and send
      // every later status back to a full walk.
      let wait: DispatchTimeInterval = replaying ? .seconds(60) : .milliseconds(500)
      guard ready.wait(timeout: .now() + wait) == .success else { return false }
      replaying = false
      // Events in the same callback can follow the marker in the batch.
      workspaceWatchQueue.sync {}
      return true
    }

    func drain(synchronize: Bool = true) -> WorkspaceWatchInvalidation {
      if failed || (synchronize && !synchronizeEvents()) {
        failed = true
        return invalidation()
      }
      for event in box.drain() {
        if event.rootChanged {
          failed = true
          continue
        }
        generation = max(generation, event.generation)
        if event.overflowed { overflowGeneration = event.generation }
        if event.mustScanSubdirectories { fullScanGeneration = event.generation }
        var path = event.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard path == rootPath || path.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") else { continue }
        var relative = String(path.dropFirst(rootPath.count))
        if relative.hasPrefix("/") { relative.removeFirst() }
        // A change to the watched root itself can mean anything below it;
        // only a full scan settles that honestly.
        if relative.isEmpty {
          fullScanGeneration = event.generation
          continue
        }
        if workspaceBuildOutputPath(relative) { continue }
        note(relative, eventGeneration: event.generation)
      }
      return invalidation()
    }

    private func invalidation() -> WorkspaceWatchInvalidation {
      WorkspaceWatchInvalidation(
        generation: generation,
        paths: dirty.paths,
        overflowed: overflowGeneration != nil || dirty.overflow != nil,
        scanEverything: fullScanGeneration != nil,
        failed: failed)
    }

    /// Clear only invalidations at or before `scanGeneration`. Anything
    /// newer raced the scan and must be inspected by the next one.
    func clearScanned(scanGeneration: UInt64) {
      dirty.clear(through: scanGeneration)
      if let generation = overflowGeneration, generation <= scanGeneration {
        overflowGeneration = nil
      }
      if let generation = fullScanGeneration, generation <= scanGeneration {
        fullScanGeneration = nil
      }
    }
  }
#endif
