#if os(macOS)
import CoreServices
import Darwin
import Dispatch
#else
import Glibc
#endif
import Synchronization

/// Outside-change notification for one granted folder (ST-078). On macOS an
/// FSEvents stream watches the granted tree recursively; any batch of
/// events — creations, removals, renames, content or attribute changes at
/// any depth — raises one coalesced pending state, which the server reports
/// as the overflow record: the kernel's watches rescan rather than
/// reconstruct an ordering the host does not supply. Reporting overflow for
/// every change batch is the truthful answer of a server that cannot hold
/// every event: nothing is invented, and no change is ever dropped, because
/// the pending state is cleared only when a record is written into a share.
///
/// The stream's path is recovered from the granted descriptor with
/// F_GETPATH, so a folder handed over XPC as a bare descriptor is watched
/// exactly like one opened by name. Each event batch also writes one byte
/// to a nonblocking pipe; `wakeupFD` is the read end. The driving process
/// polls it beside the ring's wait and steps the server when it reads
/// bytes, so a parked watch completes promptly instead of waiting for
/// unrelated traffic. The pipe is a latency hint only: correctness never
/// depends on it, and a full pipe is not an error.
///
/// On Linux the watcher is a recursive inotify implementation. inotify
/// itself watches one directory, so the watcher holds one open descriptor
/// and one inotify watch for every reachable directory. Watches are added
/// before the directory they cover is scanned, and a creation or move event
/// is processed before its batch becomes visible to the server. That order
/// closes the recursive-watch race: bytes already inside a moved-in or newly
/// created tree are found by the scan, later bytes produce events on the
/// watch, and the pending overflow cannot be consumed in between. Watches
/// are registered through the Linux task fd symlink for the directory's own
/// descriptor, so a directory rename never makes the watch point at a stale
/// path. Directory moves inside the tree keep their existing watches; moves
/// out and removals retire their subtree. A queue overflow rebuilds the
/// watched set from the granted tree because the host has explicitly said
/// that events were lost.
final class HostFolderWatcher: @unchecked Sendable {
  /// Read end of the wakeup pipe. Bytes appear once per outside-change
  /// batch; the driver drains it and steps the server.
  let wakeupFD: Int32
  private let writeFD: Int32
  private let state = Mutex((pending: false, batch: UInt64(0)))
  #if os(macOS)
  private var stream: FSEventStreamRef?
  private let queue = DispatchQueue(label: "trfs.host-folder-watch")
  #endif
  #if os(Linux)
  /// The directory identity used to recognise one inode wherever a rename
  /// puts it. Device and inode numbers are facts of the opened directory,
  /// never paths supplied by a client.
  private struct LinuxInodeKey: Hashable {
    var device: UInt64
    var inode: UInt64
  }
  private struct LinuxWatchEntry {
    var fd: Int32
    var parent: Int32
    var name: [UInt8]
    var inode: LinuxInodeKey
    var children: Set<Int32> = []
  }
  private struct LinuxChildKey: Hashable {
    var parent: Int32
    var name: [UInt8]
  }
  /// Linux inotify event bits. These numbers are the stable kernel user ABI
  /// on every Linux architecture; naming them here keeps the event parser
  /// independent of how a libc exposes its constants to Swift.
  private enum LinuxInotify {
    static let modify: UInt32 = 0x0000_0002
    static let attrib: UInt32 = 0x0000_0004
    static let movedFrom: UInt32 = 0x0000_0040
    static let movedTo: UInt32 = 0x0000_0080
    static let create: UInt32 = 0x0000_0100
    static let delete: UInt32 = 0x0000_0200
    static let deleteSelf: UInt32 = 0x0000_0400
    static let moveSelf: UInt32 = 0x0000_0800
    static let unmount: UInt32 = 0x0000_2000
    static let queueOverflow: UInt32 = 0x0000_4000
    static let ignored: UInt32 = 0x0000_8000
    static let isDirectory: UInt32 = 0x4000_0000
    static let eventMask: UInt32 =
      modify | attrib | movedFrom | movedTo | create | delete | deleteSelf | moveSelf
  }
  private var linuxFD: Int32 = -1
  private var linuxRootWD: Int32?
  private var linuxEntries: [Int32: LinuxWatchEntry] = [:]
  private var linuxChildren: [LinuxChildKey: Int32] = [:]
  private var linuxWDByInode: [LinuxInodeKey: Int32] = [:]
  private var linuxMoves: [UInt32: (wd: Int32?, parent: Int32, name: [UInt8], seen: UInt64)] = [:]
  private var linuxMoveClock: UInt64 = 0
  private var linuxDeferredChange = false
  private var linuxEventBuffer = [UInt8](repeating: 0, count: 65_536)
  private var linuxThread: pthread_t?
  private let linuxStop = Mutex(false)
  #endif

  #if os(macOS)
  private static func path(of fd: Int32) -> String? {
    var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(fd, F_GETPATH, &bytes) == 0, let end = bytes.firstIndex(of: 0) else { return nil }
    return String(decoding: bytes[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }
  #endif

  init?(rootFD: Int32) {
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return nil }
    writeFD = fds[1]
    wakeupFD = fds[0]
    for fd in fds {
      _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
    _ = fcntl(writeFD, F_SETFL, O_NONBLOCK)
    #if os(macOS)
    guard let path = Self.path(of: rootFD) else {
      close(fds[0])
      close(fds[1])
      return nil
    }
    let callback: FSEventStreamCallback = { stream, info, count, paths, flags, ids in
      guard let info else { return }
      let watcher = Unmanaged<HostFolderWatcher>.fromOpaque(info).takeUnretainedValue()
      watcher.raise()
    }
    var context = FSEventStreamContext()
    context.info = Unmanaged.passUnretained(self).toOpaque()
    // Since now: a volume reports only what changes while it is mounted.
    // The events themselves are never inspected — the answer is always the
    // overflow record — so no per-file or CF types flags are needed.
    // One path, as a CoreFoundation array, without a Foundation dependency:
    // the stream copies the paths it is given, so the array's elements need
    // no retain callbacks for the scope of this one call.
    let cfPath: CFString = path as CFString
    var element: UnsafeRawPointer? = UnsafeRawPointer(Unmanaged.passUnretained(cfPath).toOpaque())
    let paths = withUnsafeMutablePointer(to: &element) { raw in
      CFArrayCreate(nil, raw, 1, nil)
    }
    guard let paths else {
      close(fds[0])
      close(fds[1])
      return nil
    }
    let created = FSEventStreamCreate(
      nil, callback, &context, paths,
      FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
      FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
    guard let stream = created else {
      close(fds[0])
      close(fds[1])
      return nil
    }
    self.stream = stream
    FSEventStreamSetDispatchQueue(stream, queue)
    FSEventStreamStart(stream)
    #elseif os(Linux)
    guard linuxStart(rootFD: rootFD) else {
      close(fds[0])
      close(fds[1])
      return nil
    }
    #else
    close(fds[0])
    close(fds[1])
    return nil
    #endif
  }

  deinit {
    #if os(macOS)
    if let stream {
      // Invalidate before release: no callback runs after invalidation, so
      // the unretained context pointer cannot outlive the watcher.
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
    #endif
    #if os(Linux)
    linuxStop.withLock { $0 = true }
    if let thread = linuxThread {
      _ = pthread_join(thread, nil)
    }
    linuxCloseEntries()
    if linuxFD >= 0 { close(linuxFD) }
    #endif
    close(wakeupFD)
    close(writeFD)
  }

  /// One outside-change batch, coalesced: raise the pending state and hint
  /// the driver. Runs on the host notification thread.
  private func raise() {
    state.withLock {
      $0.pending = true
      $0.batch += 1
    }
    var byte: UInt8 = 1
    // A full pipe only means the driver already holds a wakeup it has not
    // drained; the pending state carries the truth.
    _ = withUnsafePointer(to: &byte) { write(writeFD, $0, 1) }
  }

  /// Take the coalesced pending state. True exactly once per batch of
  /// outside changes since the last take, never losing a batch: a change
  /// that arrives while a record is being written raises the state again.
  func takeEvents() -> Bool {
    state.withLock { state in
      let raised = state.pending
      state.pending = false
      return raised
    }
  }

  /// The number of outside-change batches the host has reported since the
  /// stream started, monotonic and never consumed: a reader that observes
  /// the same count twice knows the host reported nothing in between, and
  /// a reader that observes it advance knows something may have changed.
  /// Non-consuming, so it can validate cached answers without disturbing
  /// the watch pending state.
  var batchCount: UInt64 { state.withLock { $0.batch } }

  #if os(Linux)
  private static func linuxValidName(_ n: [UInt8]) -> Bool {
    !n.isEmpty && n.count <= 255 && !n.contains(0) && !n.contains(47) && n != [46] && n != [46, 46]
  }

  private static func linuxCString<R>(_ n: [UInt8], _ body: (UnsafePointer<CChar>) -> R) -> R {
    (n + [0]).withUnsafeBufferPointer {
      $0.withMemoryRebound(to: CChar.self) { body($0.baseAddress!) }
    }
  }

  private static func linuxInode(of fd: Int32) -> LinuxInodeKey? {
    var info = stat()
    guard fstat(fd, &info) == 0 else { return nil }
    return LinuxInodeKey(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
  }

  /// Install one watch for an already open directory. The fd symlink is the
  /// Linux kernel's stable per-task descriptor name, not a machine-specific
  /// filesystem location; using it makes the watch name the same directory
  /// object even after every directory above it has been renamed.
  private func linuxAddWatch(fd: Int32, parent: Int32, name: [UInt8], inode: LinuxInodeKey) -> Int32? {
    let link = "/proc/self/fd/\(fd)"
    let wd = link.withCString {
      inotify_add_watch(linuxFD, $0, LinuxInotify.eventMask)
    }
    guard wd >= 0 else { return nil }
    linuxEntries[wd] = LinuxWatchEntry(fd: fd, parent: parent, name: name, inode: inode)
    linuxWDByInode[inode] = wd
    if parent != 0 {
      if var parentEntry = linuxEntries[parent] {
        parentEntry.children.insert(wd)
        linuxEntries[parent] = parentEntry
      }
      linuxChildren[LinuxChildKey(parent: parent, name: name)] = wd
    }
    return wd
  }

  private func linuxAttach(_ wd: Int32, parent: Int32, name: [UInt8]) {
    guard var entry = linuxEntries[wd] else { return }
    guard entry.parent != parent || entry.name != name else { return }
    linuxChildren.removeValue(forKey: LinuxChildKey(parent: entry.parent, name: entry.name))
    if var oldParent = linuxEntries[entry.parent] {
      oldParent.children.remove(wd)
      linuxEntries[entry.parent] = oldParent
    }
    entry.parent = parent
    entry.name = name
    linuxEntries[wd] = entry
    if parent != 0 {
      if var newParent = linuxEntries[parent] {
        newParent.children.insert(wd)
        linuxEntries[parent] = newParent
      }
      linuxChildren[LinuxChildKey(parent: parent, name: name)] = wd
    }
  }

  private func linuxRemoveOne(_ wd: Int32) {
    guard let entry = linuxEntries.removeValue(forKey: wd) else { return }
    linuxChildren.removeValue(forKey: LinuxChildKey(parent: entry.parent, name: entry.name))
    if var parent = linuxEntries[entry.parent] {
      parent.children.remove(wd)
      linuxEntries[entry.parent] = parent
    }
    linuxWDByInode.removeValue(forKey: entry.inode)
    _ = inotify_rm_watch(linuxFD, wd)
    close(entry.fd)
  }

  private func linuxRemoveSubtree(_ wd: Int32) {
    var stack = [wd]
    while let current = stack.popLast() {
      guard let entry = linuxEntries[current] else { continue }
      stack.append(contentsOf: entry.children)
      linuxRemoveOne(current)
    }
  }

  private func linuxCloseEntries() {
    for wd in Array(linuxEntries.keys) {
      guard let entry = linuxEntries.removeValue(forKey: wd) else { continue }
      close(entry.fd)
    }
    linuxChildren.removeAll()
    linuxWDByInode.removeAll()
    linuxMoves.removeAll()
  }

  /// Open every direct subdirectory of `fd`, returning owned descriptors
  /// and byte-exact names. Names are not passed through Unicode validation:
  /// host filenames and A.5 names are byte strings.
  private func linuxChildDirectories(of fd: Int32) -> [(fd: Int32, name: [UInt8])]? {
    let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
    guard copy >= 0, let stream = fdopendir(copy) else {
      if copy >= 0 { close(copy) }
      return nil
    }
    defer { closedir(stream) }
    var out: [(fd: Int32, name: [UInt8])] = []
    while let entry = readdir(stream) {
      guard entry.pointee.d_type == DT_DIR || entry.pointee.d_type == DT_UNKNOWN else { continue }
      let name = withUnsafeBytes(of: entry.pointee.d_name) {
        Array($0.prefix(while: { $0 != 0 }))
      }
      guard Self.linuxValidName(name) else { continue }
      let child = Self.linuxCString(name) {
        openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      if child >= 0 { out.append((child, name)) }
    }
    return out
  }

  /// Add a tree whose root directory is already open. Every directory's
  /// inotify watch is installed before its entries are read, so content
  /// appearing while the scan runs either is in the scan or has queued an
  /// event on that watch. Existing inode watches belong to a move inside
  /// the tree: they already cover their descendants, so only the parent edge
  /// is corrected.
  @discardableResult
  private func linuxAddTree(fd: Int32, parent: Int32, name: [UInt8]) -> Int32? {
    struct Pending {
      var fd: Int32
      var parent: Int32
      var name: [UInt8]
    }
    var first: Int32?
    var pending = [Pending(fd: fd, parent: parent, name: name)]
    while let item = pending.popLast() {
      guard let inode = Self.linuxInode(of: item.fd) else {
        close(item.fd)
        continue
      }
      if let existing = linuxWDByInode[inode], linuxEntries[existing] != nil {
        linuxAttach(existing, parent: item.parent, name: item.name)
        close(item.fd)
        continue
      }
      guard let wd = linuxAddWatch(fd: item.fd, parent: item.parent, name: item.name, inode: inode)
      else {
        close(item.fd)
        if first == nil { return nil }
        continue
      }
      if first == nil { first = wd }
      guard let children = linuxChildDirectories(of: item.fd) else { continue }
      for child in children {
        pending.append(Pending(fd: child.fd, parent: wd, name: child.name))
      }
    }
    return first
  }

  private func linuxAddChildTree(parent: Int32, name: [UInt8]) {
    guard Self.linuxValidName(name), let parentEntry = linuxEntries[parent] else { return }
    let fd = Self.linuxCString(name) {
      openat(parentEntry.fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard fd >= 0 else { return }
    _ = linuxAddTree(fd: fd, parent: parent, name: name)
  }

  private func linuxChildWD(parent: Int32, name: [UInt8]) -> Int32? {
    linuxChildren[LinuxChildKey(parent: parent, name: name)]
  }

  /// Reconcile after the kernel reports queue overflow. The scan reaches
  /// the actual tree beneath the granted root, attaches watches that were
  /// moved without their events being seen, adds newly appeared subtrees
  /// and retires everything no longer reachable. This is the only unbounded
  /// rescan; it runs exactly when Linux has already reported lost evidence,
  /// which is itself the overflow condition the wire carries.
  private func linuxReconcile() {
    guard let root = linuxRootWD else { return }
    var visited: Set<Int32> = []
    var stack = [root]
    while let wd = stack.popLast() {
      guard !visited.contains(wd), let entry = linuxEntries[wd] else { continue }
      visited.insert(wd)
      guard let children = linuxChildDirectories(of: entry.fd) else { continue }
      for child in children {
        guard let inode = Self.linuxInode(of: child.fd) else {
          close(child.fd)
          continue
        }
        if let existing = linuxWDByInode[inode], linuxEntries[existing] != nil {
          close(child.fd)
          linuxAttach(existing, parent: wd, name: child.name)
          if !visited.contains(existing) { stack.append(existing) }
        } else if let added = linuxAddWatch(
          fd: child.fd, parent: wd, name: child.name, inode: inode)
        {
          stack.append(added)
        } else {
          close(child.fd)
        }
      }
    }
    for wd in Array(linuxEntries.keys) where !visited.contains(wd) {
      linuxRemoveOne(wd)
    }
    linuxMoves.removeAll()
  }

  /// Retire directory moves whose matching destination record did not
  /// arrive within one notification loop. The wait is what makes the
  /// kernel's rename cookie meaningful: the two records of one move are not
  /// a single atomic read. While any move is unresolved no batch is served,
  /// so a consumer cannot rescan in the interval where the destination of an
  /// in-tree move is not yet reflected in the watched tree.
  private func linuxFinishMoveOuts() {
    for (_, move) in linuxMoves where linuxMoveClock &- move.seen > 1 {
      // An unmatched source can be a move out, but it can also be the first
      // half of an in-tree move whose destination record the reader has not
      // caught up with. Removing the subtree on guesswork would leave a
      // coverage hole in the second case. Reconcile the reachable tree
      // instead: if the directory left, none of its watches survive; if it
      // moved inside, the scan attaches the same watches at their new edge
      // before the batch can be served.
      linuxReconcile()
      return
    }
  }

  private func linuxPublishDeferred() {
    guard linuxMoves.isEmpty, linuxDeferredChange else { return }
    linuxDeferredChange = false
    raise()
  }

  /// Apply one inotify record to the watched tree. The return value is
  /// whether the record describes a change in the granted tree. Structural
  /// work is done synchronously before the batch is raised, so consumers
  /// cannot observe the batch while a newly appeared directory is still
  /// unwatched.
  private func linuxEvent(wd: Int32, mask: UInt32, cookie: UInt32, name: [UInt8]) -> Bool {
    if mask & LinuxInotify.queueOverflow != 0 {
      linuxReconcile()
      return true
    }
    // Records of a retired watch can still be queued behind the structural
    // record that retired it. The structural record itself is the overflow
    // evidence; running outside-the-tree records would only pin false work
    // to a volume that has already been told to rescan.
    guard linuxEntries[wd] != nil else { return false }
    if mask & LinuxInotify.unmount != 0 { return true }
    if mask & LinuxInotify.ignored != 0 {
      // IN_IGNORED only reports watch teardown, never a change in the
      // granted tree. It must not mutate the wd table: the kernel can reuse
      // a watch descriptor while the teardown record of its previous use is
      // still queued, and removals made through the parent directory event
      // have already retired the entry that mattered.
      return false
    }

    let directory = mask & LinuxInotify.isDirectory != 0
    var changed = mask & (
      LinuxInotify.modify | LinuxInotify.attrib | LinuxInotify.deleteSelf | LinuxInotify.moveSelf
    ) != 0

    if mask & LinuxInotify.create != 0 {
      changed = true
      if directory { linuxAddChildTree(parent: wd, name: name) }
    }
    if mask & LinuxInotify.delete != 0 {
      changed = true
      if directory, let child = linuxChildWD(parent: wd, name: name) {
        linuxRemoveSubtree(child)
      }
    }
    if mask & LinuxInotify.movedFrom != 0 {
      changed = true
      if directory {
        linuxMoves[cookie] = (linuxChildWD(parent: wd, name: name), wd, name, linuxMoveClock)
      }
    }
    if mask & LinuxInotify.movedTo != 0 {
      changed = true
      if directory {
        if cookie != 0, let move = linuxMoves.removeValue(forKey: cookie),
          let child = move.wd, linuxEntries[child] != nil
        {
          // A move inside the tree keeps every watch of the moved inode.
          linuxAttach(child, parent: wd, name: name)
        } else {
          linuxAddChildTree(parent: wd, name: name)
        }
      }
    }
    if mask & LinuxInotify.attrib != 0, directory,
      linuxChildWD(parent: wd, name: name) == nil
    {
      // A directory that was unreadable when it appeared may have no scan
      // yet. Its attribute change is visible on the parent; try admission
      // again before serving the batch.
      linuxAddChildTree(parent: wd, name: name)
    }
    return changed
  }

  /// Drain every currently queued inotify record, then publish at most one
  /// coalesced batch. Draining before raising keeps cookie pairs together
  /// even when a rename's two records cross a read boundary.
  private func linuxDrain() -> Bool {
    var changed = false
    var alive = true
    while true {
      let count = linuxEventBuffer.withUnsafeMutableBytes {
        read(linuxFD, $0.baseAddress, $0.count)
      }
      if count < 0 {
        if errno == EINTR { continue }
        if errno != EAGAIN && errno != EWOULDBLOCK { alive = false }
        break
      }
      if count == 0 { break }
      var offset = 0
      while offset + 16 <= count {
        let wd = linuxEventBuffer.withUnsafeBytes {
          $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
        }
        let mask = linuxEventBuffer.withUnsafeBytes {
          $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
        }
        let cookie = linuxEventBuffer.withUnsafeBytes {
          $0.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self)
        }
        let length32 = linuxEventBuffer.withUnsafeBytes {
          $0.loadUnaligned(fromByteOffset: offset + 12, as: UInt32.self)
        }
        guard length32 <= UInt32(count - offset - 16) else { break }
        let length = Int(length32)
        let field = linuxEventBuffer[(offset + 16)..<(offset + 16 + length)]
        let name = Array(field.prefix(while: { $0 != 0 }))
        if linuxEvent(wd: wd, mask: mask, cookie: cookie, name: name) { changed = true }
        offset += 16 + length
      }
    }
    if changed { linuxDeferredChange = true }
    linuxFinishMoveOuts()
    linuxPublishDeferred()
    return alive
  }

  private func linuxLoop() {
    while !linuxStop.withLock({ $0 }) {
      linuxMoveClock &+= 1
      var polled = pollfd(fd: linuxFD, events: Int16(POLLIN), revents: 0)
      let ready = poll(&polled, 1, 100)
      if ready < 0 {
        if errno == EINTR { continue }
        return
      }
      if ready == 0 {
        linuxFinishMoveOuts()
        linuxPublishDeferred()
        continue
      }
      if polled.revents & Int16(POLLIN) != 0, !linuxDrain() { return }
    }
  }

  /// Build the recursive watch set before accepting the volume's first
  /// watch request. Events produced during this scan are already queued by
  /// inotify; once the thread starts they become the first truthful batch.
  private func linuxStart(rootFD: Int32) -> Bool {
    linuxFD = inotify_init()
    guard linuxFD >= 0 else { return false }
    _ = fcntl(linuxFD, F_SETFD, FD_CLOEXEC)
    _ = fcntl(linuxFD, F_SETFL, O_NONBLOCK)
    let rootCopy = fcntl(rootFD, F_DUPFD_CLOEXEC, 0)
    guard rootCopy >= 0, let rootWD = linuxAddTree(fd: rootCopy, parent: 0, name: [])
    else {
      // linuxAddTree consumes the descriptor it is given, including on a
      // failed scan or watch installation.
      close(linuxFD)
      linuxFD = -1
      linuxCloseEntries()
      return false
    }
    linuxRootWD = rootWD

    let entry: @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? = { context in
      guard let context else { return nil }
      Unmanaged<HostFolderWatcher>.fromOpaque(context).takeUnretainedValue().linuxLoop()
      return nil
    }
    var thread = pthread_t()
    guard pthread_create(&thread, nil, entry, Unmanaged.passUnretained(self).toOpaque()) == 0
    else {
      linuxCloseEntries()
      close(linuxFD)
      linuxFD = -1
      return false
    }
    linuxThread = thread
    return true
  }
  #endif
}
