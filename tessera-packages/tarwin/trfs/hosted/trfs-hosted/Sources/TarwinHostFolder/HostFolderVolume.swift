#if os(macOS)
import Darwin
#else
import Glibc
#endif
import Synchronization
import TarwinFsWire
import TarwinReadOnlyFS

#if os(Linux)
// Glibc's Swift module does not import <sys/xattr.h>. These are ordinary
// libc symbols on Linux, not private syscall numbers.
@_silgen_name("fgetxattr")
private func linuxFGetXattr(_ fd: Int32, _ name: UnsafePointer<CChar>, _ value: UnsafeMutableRawPointer?, _ size: Int) -> Int
@_silgen_name("fsetxattr")
private func linuxFSetXattr(_ fd: Int32, _ name: UnsafePointer<CChar>, _ value: UnsafeRawPointer?, _ size: Int, _ flags: Int32) -> Int32
@_silgen_name("flistxattr")
private func linuxFListXattr(_ fd: Int32, _ list: UnsafeMutablePointer<CChar>?, _ size: Int) -> Int
@_silgen_name("fremovexattr")
private func linuxFRemoveXattr(_ fd: Int32, _ name: UnsafePointer<CChar>) -> Int32
// glibc 2.28; Swift's Glibc module does not import it. RENAME_NOREPLACE is
// 1 and RENAME_EXCHANGE 2 on every Linux architecture.
@_silgen_name("renameat2")
private func linuxRenameat2(
  _ oldfd: Int32, _ old: UnsafePointer<CChar>, _ newfd: Int32, _ new: UnsafePointer<CChar>,
  _ flags: UInt32
) -> Int32
@_silgen_name("fallocate")
private func linuxFallocate(_ fd: Int32, _ mode: Int32, _ offset: Int, _ length: Int) -> Int32
// syncfs(2), glibc 2.14: the host operation whose durability scope is the
// whole filesystem beneath one descriptor, rather than only that descriptor's
// directory entry or inode.
@_silgen_name("syncfs")
private func linuxSyncfs(_ fd: Int32) -> Int32
#endif
#if os(macOS)
// renameatx_np with RENAME_EXCL (4) or RENAME_SWAP (2): the exchange and
// no-replace modes of the A.5 rename on the Mac's file system.
@_silgen_name("renameatx_np")
private func macRenameatxnp(
  _ oldfd: Int32, _ old: UnsafePointer<CChar>, _ newfd: Int32, _ new: UnsafePointer<CChar>,
  _ flags: UInt32
) -> Int32
#endif

/// A Mac folder the user granted through the picker, served to Tarwin as an
/// A.5 volume. Every path is walked from the granted directory one component
/// at a time with O_NOFOLLOW, so `..`, `/` and symbolic links never leave it.
/// Node numbers are volume-local and never reused for a different path.
///
/// Request shapes beyond the read-only set: `create` takes the name as input
/// and the kind in `offset` (1 file, 2 directory) and returns the new node;
/// `remove` takes the name; `rename` takes `old 0x00 new` from directory
/// `node` to directory `other`; `link` takes the new name, links the regular
/// file `node` into directory `other` and returns nothing; `symbolicLink`
/// takes `name 0x00 target` and returns the new node; `setAttributes` sets
/// the file size to `offset`; `statFileSystem` returns the fixed 64-byte
/// `FsVolumeStatistics`.
public final class HostFolderVolume: @unchecked Sendable {
  public static let root: UInt64 = 1
  public let readOnly: Bool
  private let rootFD: Int32
  private struct Table {
    var paths: [UInt64: [[UInt8]]] = [1: []]
    var ids: [[[UInt8]]: UInt64] = [[]: 1]
    /// Child node ids by parent node id, and each node's parent. Every
    /// inserted path's parent path is already in the table — insertions
    /// name a child of a node the volume resolved — and removal takes a
    /// whole subtree, so a node is in the table exactly when all its
    /// ancestors are. The index therefore answers "the nodes beneath this
    /// one" exactly, and subtree operations (remove, rename, exchange)
    /// visit the subtree they change rather than scanning every node the
    /// volume ever minted.
    var children: [UInt64: Set<UInt64>] = [:]
    var parent: [UInt64: UInt64] = [:]
    var next: UInt64 = 2
  }
  private let table = Mutex(Table())
  /// Scale instrumentation, counting the host directory scans and node
  /// table entries an operation visits. Scale tests read these to prove
  /// enumeration and subtree mutation costs do not grow with the folder or
  /// the volume's history; they are not part of the served contract.
  let scale = ScaleCounters()
  final class ScaleCounters: @unchecked Sendable {
    private let counts = Mutex((scans: UInt64(0), visited: UInt64(0)))
    var hostDirectoryScans: UInt64 { counts.withLock { $0.scans } }
    var tableEntriesVisited: UInt64 { counts.withLock { $0.visited } }
    func scanned() { counts.withLock { $0.scans += 1 } }
    func visited(_ n: Int) { counts.withLock { $0.visited += UInt64(n) } }
  }
  /// Sorted directory listings by directory node id, each valid only for
  /// the outside-change batch count it was read at. Server-originated
  /// mutations drop the affected directory's entry eagerly; outside
  /// changes drop validation when the watcher's batch count advances.
  /// Where the host cannot watch the folder there is no truthful
  /// invalidation and no caching: every step reads the host directory.
  private struct Listing {
    var names: [[UInt8]]
    var batch: UInt64
  }
  private let listings = Mutex([UInt64: Listing]())
  /// The outside-change watcher, created on the first watch request. Once
  /// creation has failed the volume does not try again: a server that has
  /// nothing outside the kernel's mediation to report answers `unsupported`
  /// once and is never asked again.
  private enum WatchState {
    case untried, unavailable, watching(HostFolderWatcher)
  }
  private let watchState = Mutex(WatchState.untried)
  #if os(macOS)
  /// The host object a dirty descriptor pins. Inode identity, not the
  /// volume's node number, is the durability key: an outside replacement can
  /// make one path-named node write several different inodes before one
  /// volume sync, and every one of those inodes remains evidence the server
  /// must carry. The retained descriptor itself prevents reuse of its inode
  /// number, so the pair is exact for the lifetime of the entry.
  private struct DirtyObject: Hashable {
    var device: UInt64
    var inode: UInt64
    init?(_ fd: Int32) {
      var st = stat()
      guard fstat(fd, &st) == 0 else { return nil }
      device = UInt64(truncatingIfNeeded: st.st_dev)
      inode = UInt64(truncatingIfNeeded: st.st_ino)
    }
  }

  /// Open descriptors for the objects this server changed since the last
  /// successful volume sync. Darwin has no syncfs operation, while fsync is
  /// object-scoped; retaining a descriptor is what keeps the exact object
  /// available across rename and unlink until its mutations are forced out.
  /// A descriptor duplication failure is not ignored: the mutation is synced
  /// immediately where possible, and otherwise the volume records that it can
  /// no longer prove a later sync rather than falsely answering success.
  private struct DirtyState {
    var fds: [DirtyObject: Int32] = [:]
    var lost = false
  }
  private let dirty = Mutex(DirtyState())
  /// Scale/proof instrumentation for host tests: how many exact object
  /// descriptors volume sync currently retains. Not part of the served
  /// contract, just as the host directory scan counters are not.
  var syncProofDescriptors: Int { dirty.withLock { $0.fds.count } }
  #endif

  public convenience init?(path: String, readOnly: Bool = false) {
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    self.init(directoryFD: fd, readOnly: readOnly)
  }
  /// Serves the directory open at `fd`, as Tessera.app hands it to tarwind
  /// over XPC. Takes ownership of `fd`, also when it fails (not a directory).
  public init?(directoryFD fd: Int32, readOnly: Bool = false) {
    var st = stat()
    guard fd >= 0, fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
      fcntl(fd, F_SETFD, FD_CLOEXEC) == 0
    else {
      if fd >= 0 { close(fd) }
      return nil
    }
    rootFD = fd
    self.readOnly = readOnly
  }
  deinit {
    #if os(macOS)
    dirty.withLock { state in
      for (_, fd) in state.fds { close(fd) }
      state.fds.removeAll()
    }
    #endif
    close(rootFD)
  }

  // MARK: durability

  /// Force one object to stable storage with the strongest operation the
  /// host exposes. This is the existing per-object flush rule; volume sync
  /// applies it to every object the server changed, never only to the grant
  /// directory.
  private static func synchronizeFD(_ fd: Int32) -> Bool {
    while true {
      #if os(macOS)
      // fsync without F_FULLFSYNC can leave the drive's own volatile cache
      // unflushed, so it is not evidence of the stable-storage answer. A
      // backing filesystem without the full operation must fail sync rather
      // than silently receive a weaker meaning.
      if fcntl(fd, F_FULLFSYNC) == 0 { return true }
      #else
      if fsync(fd) == 0 { return true }
      #endif
      if errno != EINTR { return false }
    }
  }

  /// Whether two metadata reads name the same host inode. POSIX rename is a
  /// successful no-op when both names are already hard links to that inode;
  /// confusing that answer for a move would make the volume forget paths
  /// that never changed.
  private static func sameInode(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino
  }

  #if os(macOS)
  /// Remember the object behind one mutation, using a duplicate of the
  /// operation's open descriptor. The duplicate means the later sync names
  /// the same inode even when every path to it has since moved or
  /// disappeared. If duplication fails, syncing the operation descriptor
  /// before it closes still covers all mutations of that inode to date; only
  /// a failure of that immediate sync makes durability unprovable.
  private func trackDirty(fd: Int32) {
    guard let object = DirtyObject(fd) else {
      // The fd came from a successful host operation, so losing its identity
      // here means the object evidence itself is uncertain. The immediate
      // object sync is the only remaining proof; if even that fails, volume
      // sync must stay failed rather than dropping the mutation silently.
      if !Self.synchronizeFD(fd) {
        dirty.withLock { $0.lost = true }
      }
      return
    }
    let copy = fcntl(fd, F_DUPFD_CLOEXEC, Int32(0))
    guard copy >= 0 else {
      if Self.synchronizeFD(fd) {
        dirty.withLock { state in
          if let old = state.fds[object] {
            close(old)
            state.fds[object] = nil
          }
        }
      } else {
        dirty.withLock { $0.lost = true }
      }
      return
    }
    dirty.withLock { state in
      if let old = state.fds[object] { close(old) }
      state.fds[object] = copy
    }
  }

  /// Sync every object changed since the last successful volume sync. The
  /// dirty lock is the sync serial section as well as the table's lock: a
  /// mutation completing while synchronization runs joins the next generation
  /// rather than having its untested descriptor closed by this one, and two
  /// concurrent volume syncs can neither close the same descriptor twice nor
  /// both report one object's evidence. Descriptors stay open on failure so a
  /// later sync retries exactly the same object set; they are closed only
  /// after every object has accepted the durability operation. `lost` is
  /// terminal proof damage: the volume cannot invent a success answer for
  /// mutations it failed to keep.
  private func synchronizeDirty() -> Bool {
    dirty.withLock { state in
      guard !state.lost else { return false }
      for fd in Set(state.fds.values) {
        guard Self.synchronizeFD(fd) else { return false }
      }
      for (_, fd) in state.fds { close(fd) }
      state.fds.removeAll()
      return true
    }
  }
  #else
  /// Linux uses syncfs for volume durability, so retaining per-object dirty
  /// descriptors is unnecessary there.
  private func trackDirty(fd: Int32) {}
  #endif

  // MARK: node table

  func path(_ node: UInt64) -> [[UInt8]]? { table.withLock { $0.paths[node] } }
  func id(for path: [[UInt8]]) -> UInt64 {
    table.withLock { t in
      if let id = t.ids[path] { return id }
      let id = t.next
      t.next += 1
      t.paths[id] = path
      t.ids[path] = id
      // Link into the parent index. Every insertion names a child of a
      // node the volume resolved for this request, so the parent path is
      // in the table; the root has no parent. Should a caller ever insert
      // a path whose parent is absent the link is simply not made, and
      // the subtree operations below then fall back to never having
      // descendants to visit rather than corrupting the table.
      if !path.isEmpty, let parentID = t.ids[Array(path.dropLast())] {
        t.children[parentID, default: []].insert(id)
        t.parent[id] = parentID
      }
      return id
    }
  }
  /// The ids of the subtree rooted at the node for `prefix` — itself
  /// included — or nothing when `prefix` has no node. A node is in the
  /// table exactly when its ancestors are, so descendants of a path with
  /// no node cannot exist and the child index is exact.
  private func subtree(_ prefix: [[UInt8]], in t: inout Table) -> [UInt64] {
    guard let base = t.ids[prefix] else { return [] }
    var members: [UInt64] = []
    var stack = [base]
    while let id = stack.popLast() {
      members.append(id)
      if let kids = t.children[id] { stack.append(contentsOf: kids) }
    }
    scale.visited(members.count)
    return members
  }
  private func forget(_ prefix: [[UInt8]]) {
    table.withLock { t in
      let members = subtree(prefix, in: &t)
      guard let victim = members.first else { return }
      let victimParent = t.parent[victim]
      for id in members {
        if let p = t.paths[id] { t.ids[p] = nil }
        t.paths[id] = nil
        t.children[id] = nil
        t.parent[id] = nil
      }
      if let victimParent {
        t.children[victimParent]?.remove(victim)
      }
      listings.withLock { l in
        for id in members { l[id] = nil }
      }
    }
  }
  private func move(_ from: [[UInt8]], _ to: [[UInt8]]) {
    forget(to)
    table.withLock { t in
      let members = subtree(from, in: &t)
      var moved: [(UInt64, [[UInt8]])] = []
      for id in members {
        guard let p = t.paths[id] else { continue }
        t.ids[p] = nil
        moved.append((id, to + p.dropFirst(from.count)))
      }
      for (id, p) in moved {
        t.paths[id] = p
        t.ids[p] = id
      }
      // The index beneath the subtree root is unchanged — the tree moved
      // whole — but the root itself now sits in its destination directory:
      // detach it from its old parent's children and link it under the new
      // one, exactly as a fresh insertion there would.
      if let base = members.first {
        if let oldParent = t.parent[base] {
          t.children[oldParent]?.remove(base)
        }
        if let newParent = t.ids[Array(to.dropLast())] {
          t.children[newParent, default: []].insert(base)
          t.parent[base] = newParent
        } else {
          t.parent[base] = nil
        }
      }
    }
  }
  /// The node-table half of an exchange rename: the two prefixes trade
  /// places, so every node beneath either keeps its identity.
  private func exchangePaths(_ x: [[UInt8]], _ y: [[UInt8]]) {
    table.withLock { t in
      let xMembers = subtree(x, in: &t)
      let yMembers = subtree(y, in: &t)
      var updates: [(UInt64, [[UInt8]])] = []
      for id in xMembers {
        if let p = t.paths[id] { updates.append((id, y + p.dropFirst(x.count))) }
      }
      for id in yMembers {
        if let p = t.paths[id] { updates.append((id, x + p.dropFirst(y.count))) }
      }
      for (id, _) in updates {
        if let p = t.paths[id] { t.ids[p] = nil }
      }
      for (id, moved) in updates {
        t.paths[id] = moved
        t.ids[moved] = id
      }
      // Each subtree's root traded places with the other's: relink both
      // under the parent their new path sits in, as in `move`.
      for (base, prefix) in [(xMembers.first, y), (yMembers.first, x)] {
        guard let base else { continue }
        if let oldParent = t.parent[base] {
          t.children[oldParent]?.remove(base)
        }
        if let newParent = t.ids[Array(prefix.dropLast())] {
          t.children[newParent, default: []].insert(base)
          t.parent[base] = newParent
        } else {
          t.parent[base] = nil
        }
      }
    }
  }

  // MARK: outside-change watching (ST-078)

  /// The watcher for this volume, creating it on first use. Nil where the
  /// host cannot watch the granted folder: the watch request then answers
  /// `unsupported` once, exactly what the wire contract reserves for a
  /// server with nothing outside the kernel's mediation to report.
  private func watcher() -> HostFolderWatcher? {
    watchState.withLock { state in
      switch state {
      case .untried:
        if let created = HostFolderWatcher(rootFD: rootFD) {
          state = .watching(created)
        } else {
          state = .unavailable
        }
      case .unavailable, .watching: break
      }
      if case .watching(let watcher) = state { return watcher }
      return nil
    }
  }

  /// The read end of the watcher's wakeup pipe, or nil where outside
  /// changes are not watched. The driving process polls it beside the
  /// ring's wait and steps the server when bytes are read; correctness
  /// never depends on it.
  public var watchWakeupFD: Int32? { watcher()?.wakeupFD }

  /// True when the volume can report outside changes at all.
  public var canWatch: Bool { watcher() != nil }

  /// Take the coalesced outside-change state: true exactly once per batch
  /// of changes since the last take. False also where the host cannot
  /// watch the folder.
  func takeWatchEvents() -> Bool { watcher()?.takeEvents() ?? false }

  // MARK: confined access

  static func validName(_ n: [UInt8]) -> Bool {
    !n.isEmpty && n.count <= 255 && !n.contains(0) && !n.contains(47) && n != [46] && n != [46, 46]
  }
  private static func cstr<R>(_ n: [UInt8], _ body: (UnsafePointer<CChar>) -> R) -> R {
    (n + [0]).withUnsafeBufferPointer { $0.withMemoryRebound(to: CChar.self) { body($0.baseAddress!) } }
  }
  /// Opens directory `dirs` under the root; the caller closes the result.
  private func openDir(_ dirs: ArraySlice<[UInt8]>) -> Int32 {
    var fd = dup(rootFD)
    for c in dirs {
      guard fd >= 0 else { return -1 }
      let n = Self.cstr(c) { openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
      let e = errno
      close(fd)
      errno = e
      fd = n
    }
    return fd
  }
  /// Runs `body` with the parent directory and last name of `path`.
  private func atParent<R>(_ path: [[UInt8]], _ body: (Int32, [UInt8]) -> R) -> R? {
    guard let last = path.last else { return nil }
    let d = openDir(path.dropLast())
    guard d >= 0 else { return nil }
    defer { close(d) }
    return body(d, last)
  }
  private func lstat(_ path: [[UInt8]]) -> stat? {
    if path.isEmpty {
      var st = stat()
      return fstat(rootFD, &st) == 0 ? st : nil
    }
    return atParent(path) { d, n -> stat? in
      var st = stat()
      return Self.cstr(n) { fstatat(d, $0, &st, AT_SYMLINK_NOFOLLOW) } == 0 ? st : nil
    } ?? nil
  }
  private func openFile(_ path: [[UInt8]], _ flags: Int32) -> Int32 {
    atParent(path) { d, n in Self.cstr(n) { openat(d, $0, flags | O_NOFOLLOW | O_CLOEXEC) } } ?? -1
  }
  private static func kind(_ st: stat) -> (dir: Bool, file: Bool, symlink: Bool) {
    (
      st.st_mode & S_IFMT == S_IFDIR,
      st.st_mode & S_IFMT == S_IFREG,
      st.st_mode & S_IFMT == S_IFLNK
    )
  }
  static func status(_ e: Int32) -> FsStatus {
    switch e {
    case ENOENT: return .notFound
    #if os(macOS)
    case ENOATTR: return .notFound
    #else
    case ENODATA: return .notFound
    #endif
    case EACCES, EPERM, ELOOP: return .denied
    case ENOSPC, EDQUOT: return .noSpace
    case EEXIST: return .exists
    case ENOTDIR: return .notDirectory
    case ENOTEMPTY: return .notEmpty
    case EROFS: return .readOnly
    case EISDIR, EINVAL: return .invalid
    case EBUSY: return .busy
    default: return .io
    }
  }

  /// The capability errors of the atomic rename-mode system calls. macOS
  /// uses ENOTSUP for a rename flag its backing filesystem cannot perform;
  /// Linux can use EOPNOTSUPP as well as the flag interface's EINVAL, and an
  /// absent syscall is ENOSYS. Because the request's mode, names and tree
  /// shape are validated before the host call, these post-validation errno
  /// values mean the backing filesystem lacks the atomic mode. They are
  /// unsupported, never I/O damage. EEXIST remains the no-replace collision
  /// answer; every other errno keeps the ordinary status mapping.
  static func renameModeStatus(_ e: Int32) -> FsStatus? {
    if e == ENOSYS || e == EINVAL || e == ENOTSUP || e == EOPNOTSUPP {
      return .unsupported
    }
    if e == EEXIST { return .exists }
    return nil
  }

  /// Confined whole-file read for launcher image loading. Components are
  /// walked from the grant root exactly like serving a request: one at a
  /// time, O_NOFOLLOW, never leaving the granted directory. Bytes past
  /// `maximum` or a non-regular file are never exposed.
  public func readFileBytes(components: [[UInt8]], maximum: Int) -> [UInt8]? {
    for c in components { guard Self.validName(c) else { return nil } }
    guard maximum > 0, let st = lstat(components), Self.kind(st).file,
      st.st_size >= 0, st.st_size <= maximum
    else { return nil }
    let fd = openFile(components, O_RDONLY)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var data: [UInt8] = []
    data.reserveCapacity(Int(st.st_size))
    var buffer = [UInt8](repeating: 0, count: 1 << 16)
    while true {
      let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
      if n < 0 && errno == EINTR { continue }
      if n < 0 { return nil }
      if n == 0 { return data.count <= maximum ? data : nil }
      data.append(contentsOf: buffer.prefix(n))
      if data.count > maximum { return nil }
    }
  }

  // MARK: extended attributes

  private static func validXattrName(_ n: [UInt8]) -> Bool {
    !n.isEmpty && !n.contains(0)
  }

  private func openXattrNode(_ path: [[UInt8]]) -> Int32 {
    guard let st = lstat(path) else { return -1 }
    let kind = Self.kind(st)
    guard kind.file || kind.dir else {
      errno = EPERM
      return -1
    }
    return path.isEmpty ? dup(rootFD) : openFile(path, O_RDONLY)
  }

  private func xattrGet(_ fd: Int32, _ name: [UInt8], into out: inout [UInt8]) -> Int {
    Self.cstr(name) { c in
      #if os(macOS)
      out.withUnsafeMutableBytes { fgetxattr(fd, c, $0.baseAddress, $0.count, 0, 0) }
      #else
      out.withUnsafeMutableBytes { linuxFGetXattr(fd, c, $0.baseAddress, $0.count) }
      #endif
    }
  }

  private func xattrSet(_ fd: Int32, _ name: [UInt8], value: [UInt8]) -> Int32 {
    Self.cstr(name) { c in
      value.withUnsafeBytes { bytes in
        #if os(macOS)
        fsetxattr(fd, c, bytes.baseAddress, bytes.count, 0, 0)
        #else
        linuxFSetXattr(fd, c, bytes.baseAddress, bytes.count, 0)
        #endif
      }
    }
  }

  private func xattrList(_ fd: Int32, into out: inout [UInt8]) -> Int {
    #if os(macOS)
    out.withUnsafeMutableBytes { flistxattr(fd, $0.baseAddress?.assumingMemoryBound(to: CChar.self), $0.count, 0) }
    #else
    out.withUnsafeMutableBytes { linuxFListXattr(fd, $0.baseAddress?.assumingMemoryBound(to: CChar.self), $0.count) }
    #endif
  }

  private func xattrRemove(_ fd: Int32, _ name: [UInt8]) -> Int32 {
    Self.cstr(name) { c in
      #if os(macOS)
      fremovexattr(fd, c, 0)
      #else
      linuxFRemoveXattr(fd, c)
      #endif
    }
  }

  // MARK: directory listings

  /// The sorted names of directory `node` at `path`, reading the host
  /// directory once and answering later steps from the cached listing
  /// while nothing inside or outside the server can have changed it. The
  /// wire's offset-indexed enumeration has no snapshot isolation across
  /// steps — a name inserted by anyone between two steps legitimately
  /// shifts the answers — so a cached listing is exactly as truthful as a
  /// fresh scan provided it is dropped at every signal the host supplies:
  /// server-originated mutations in that directory drop it eagerly, and
  /// the watcher's batch count advancing drops it for any outside change.
  /// A batch that arrives while the scan itself runs poisons the scan:
  /// the answer is served but nothing is cached. Where the host cannot
  /// watch the folder there is no such signal and every step scans.
  private func listing(node: UInt64, path: [[UInt8]]) -> [[UInt8]]? {
    guard let watcher = watcher() else { return names(path) }
    let batch = watcher.batchCount
    if let cached = listings.withLock({ $0[node] }), cached.batch == batch {
      return cached.names
    }
    guard let scanned = names(path) else { return nil }
    if watcher.batchCount == batch {
      listings.withLock { $0[node] = Listing(names: scanned, batch: batch) }
    }
    return scanned
  }

  /// Drop the cached listings of directories the server itself changed,
  /// so the very next enumeration step serves the mutation. Outside
  /// changes need no eager drop: the watcher's batch count invalidates.
  private func invalidateListings(_ nodes: UInt64...) {
    listings.withLock { l in
      for n in nodes { l[n] = nil }
    }
  }

  // MARK: requests

  private func le(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }

  /// The host's signed positional ceiling. A.5 byte positions are u64s,
  /// while `off_t` cannot name every one of them. Positions beyond the
  /// signed ceiling are certainly beyond the end of any host file; writes
  /// cannot reach them, and reads there are empty rather than malformed.
  private static var hostPositionMax: UInt64 { UInt64(Int64.max) }

  /// The number of requested read positions representable to the host,
  /// capped at the signed ceiling so forming a later `off_t` can never
  /// overflow. Positions dropped by the cap are beyond every host file's
  /// end, so the resulting short read is exact rather than a refusal.
  private static func hostReadPositions(offset: UInt64, count: UInt32) -> Int {
    guard count != 0, offset <= hostPositionMax else { return 0 }
    let positions = hostPositionMax - offset + 1
    return Int(min(UInt64(count), positions))
  }

  /// The number of bytes of a positional write whose end stays inside the
  /// host's representable file-length space. A short write at that ceiling
  /// is the backing file system's truthful answer, never a u64 wrap.
  private static func hostWritableBytes(offset: UInt64, count: Int) -> Int {
    guard offset <= hostPositionMax else { return 0 }
    let capacity = hostPositionMax - offset
    return capacity >= UInt64(count) ? count : Int(capacity)
  }

  private func entry(_ id: UInt64, _ path: [[UInt8]], _ st: stat) -> [UInt8]? {
    let kind = Self.kind(st)
    guard kind.dir || kind.file || kind.symlink else { return nil }
    let type: FsNodeType = kind.dir ? .directory : kind.symlink ? .symlink : .file
    return FsEntry(id: id, size: UInt64(max(0, st.st_size)), type: type,
      name: path.last ?? [])?.bytes()
  }

  /// Names in `dir`, sorted, without `.` or `..`. Symbolic links are
  /// metadata-only entries here; including one never follows its target.
  private func names(_ dir: [[UInt8]]) -> [[UInt8]]? {
    scale.scanned()
    let fd = openDir(dir[...])
    guard fd >= 0, let d = fdopendir(fd) else {
      if fd >= 0 { close(fd) }
      return nil
    }
    defer { closedir(d) }
    var out: [[UInt8]] = []
    while let e = readdir(d) {
      #if os(macOS)
      let n = withUnsafeBytes(of: e.pointee.d_name) { Array($0.prefix(Int(e.pointee.d_namlen))) }
      #else
      // Linux has no d_namlen. Copy bytes up to the format's NUL without
      // passing through Unicode validation: host filenames and A.5 names are
      // byte strings, so even a non-UTF-8 name must remain byte exact.
      let n = withUnsafeBytes(of: e.pointee.d_name) { Array($0.prefix(while: { $0 != 0 })) }
      #endif
      guard Self.validName(n) else { continue }
      // Directory entry types avoid one metadata round trip for every name on
      // filesystems that supply them. `DT_UNKNOWN` is the only case that needs
      // a stat; other special files cannot be represented by A.5 and are not
      // misreported as regular files.
      if e.pointee.d_type == DT_UNKNOWN {
        guard let st = lstat(dir + [n]) else { return nil }
        let kind = Self.kind(st)
        guard kind.dir || kind.file || kind.symlink else { continue }
      } else {
        guard e.pointee.d_type == DT_REG || e.pointee.d_type == DT_DIR
          || e.pointee.d_type == DT_LNK else { continue }
      }
      out.append(n)
    }
    return out.sorted { $0.lexicographicallyPrecedes($1) }
  }

  public func handle<S: ReadOnlyShares & ~Copyable>(_ r: FsRecord, shares: inout S) -> (
    FsStatus, UInt32
  ) {
    guard let path = path(r.node) else { return (.notFound, 0) }
    func name() -> [UInt8]? {
      guard r.inputBytes > 0, r.inputBytes <= 4352,
        let n = shares.load(request: r.id, share: r.input, length: r.inputBytes),
        n.count == Int(r.inputBytes)
      else { return nil }
      return n
    }
    func reply(_ bytes: [UInt8]) -> (FsStatus, UInt32) {
      guard bytes.count <= r.outputBytes else { return (.noSpace, 0) }
      if !bytes.isEmpty
        && !shares.store(request: r.id, share: r.output, capacity: r.outputBytes, bytes: bytes)
      {
        return (.denied, 0)
      }
      return (.ok, UInt32(bytes.count))
    }
    let mutating: Set<FsOp> = [.write, .setAttributes, .create, .remove, .rename, .link, .symbolicLink, .setXattr, .removeXattr, .allocate, .clone]
    if readOnly && mutating.contains(r.op) { return (.readOnly, 0) }

    switch r.op {
    case .lookup:
      guard r.offset == 0, r.outputBytes >= 8 else { return (.invalid, 0) }
      guard let n = name() else { return (.denied, 0) }
      guard Self.validName(n) else { return (.invalid, 0) }
      guard let st = lstat(path), Self.kind(st).dir else { return (.notDirectory, 0) }
      guard let child = lstat(path + [n]) else { return (Self.status(errno), 0) }
      let k = Self.kind(child)
      guard k.dir || k.file || k.symlink else { return (.denied, 0) }
      return reply(le(id(for: path + [n])))

    case .getAttributes:
      guard r.input == 0, r.offset == 0, r.outputBytes > 0 else { return (.invalid, 0) }
      guard let st = lstat(path) else { return (Self.status(errno), 0) }
      return entry(r.node, path, st).map(reply) ?? (.invalid, 0)

    case .readDirectory:
      guard r.input == 0, r.outputBytes > 0 else { return (.invalid, 0) }
      guard let all = listing(node: r.node, path: path) else { return (Self.status(errno), 0) }
      guard r.offset < UInt64(all.count) else { return (.ok, 0) }
      let p = path + [all[Int(r.offset)]]
      guard let st = lstat(p) else { return (Self.status(errno), 0) }
      return entry(id(for: p), p, st).map(reply) ?? (.invalid, 0)

    case .read:
      guard r.input == 0, r.outputBytes <= 1 << 20 else { return (.invalid, 0) }
      let positions = Self.hostReadPositions(offset: r.offset, count: r.outputBytes)
      let fd = openFile(path, O_RDONLY)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      // Positions outside the host's signed positional space are beyond the
      // end of every file it can hold. They are an exact empty read, while
      // the open above still proves that the object itself exists.
      guard positions != 0 else { return reply([]) }
      var buf = [UInt8](repeating: 0, count: positions)
      var done = 0
      while done < buf.count {
        let n = buf.withUnsafeMutableBytes {
          pread(fd, $0.baseAddress! + done, $0.count - done, off_t(r.offset) + off_t(done))
        }
        if n < 0 && errno == EINTR { continue }
        if n < 0 { return (Self.status(errno), 0) }
        if n == 0 { break }
        done += n
      }
      return reply(Array(buf.prefix(done)))

    case .write:
      guard r.output == 0 else { return (.invalid, 0) }
      guard r.inputBytes <= 1 << 20,
        let data = r.inputBytes == 0
          ? [] : shares.load(request: r.id, share: r.input, length: r.inputBytes),
        data.count == Int(r.inputBytes)
      else { return (.denied, 0) }
      let append = r.offset == UInt64.max
      let fd = openFile(path, O_WRONLY | (append ? O_APPEND : 0))
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      if data.isEmpty { return (.ok, 0) }
      let writable = append ? data.count : Self.hostWritableBytes(offset: r.offset, count: data.count)
      // A nonempty positional write entirely outside the signed host file
      // length space is a valid A.5 request the backing filesystem cannot
      // satisfy. That is resource exhaustion at the backing ceiling, not a
      // malformed wire request; a cross-boundary write reports the exact
      // representable prefix as the short write the file protocol allows.
      guard writable != 0 else { return (.noSpace, 0) }
      let payload = writable == data.count ? data : Array(data.prefix(writable))
      // One system call is the strongest host append-position guarantee: an
      // append is never split into separately positioned writes. Short writes
      // are legal File results, so there is no loop after a partial transfer.
      var n: Int
      repeat {
        n = payload.withUnsafeBytes {
          append
            ? write(fd, $0.baseAddress!, $0.count)
            : pwrite(fd, $0.baseAddress!, $0.count, off_t(r.offset))
        }
      } while n < 0 && errno == EINTR
      guard n >= 0 else { return (Self.status(errno), 0) }
      if n > 0 { trackDirty(fd: fd) }
      return (.ok, UInt32(n))

    case .allocate:
      // Input is exactly twelve bytes: length u64 at 0, options u32 at 8
      // (the values of LibTessera's AllocateOptions; never both hole and
      // zero). On Linux all three are the fallocate modes of the same
      // meaning. On macOS zeroing is an ordinary write of zeros, which is
      // exactly its semantics; hole punching and end-of-file preallocation
      // use Darwin's exact operations where their narrower backing contract
      // covers the request.
      guard r.output == 0, r.inputBytes == 12,
        let payload = shares.load(request: r.id, share: r.input, length: 12), payload.count == 12
      else { return (.invalid, 0) }
      var length: UInt64 = 0
      for index in 0..<8 { length |= UInt64(payload[index]) << (UInt64(index) * 8) }
      var options: UInt32 = 0
      for index in 0..<4 { options |= UInt32(payload[8 + index]) << (UInt32(index) * 8) }
      guard length != 0, options & ~3 == 0, options & 3 != 3 else { return (.invalid, 0) }
      let punch = options & 1 != 0, zero = options & 2 != 0
      #if os(Linux)
      let fd = openFile(path, O_WRONLY)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      var info = stat()
      guard fstat(fd, &info) == 0 else { return (Self.status(errno), 0) }
      guard info.st_size >= 0 else { return (.io, 0) }
      let size = UInt64(info.st_size)
      let amount: UInt64
      if punch || zero {
        // Hole and zero ranges have no bytes to change beyond EOF. Clamp to
        // the in-file intersection before converting to signed host positions:
        // a valid u64 request that extends far past off_t is then exact rather
        // than malformed or overflowing.
        guard size > r.offset else { return (.ok, 0) }
        amount = min(length, size - r.offset)
        guard amount != 0 else { return (.ok, 0) }
      } else {
        // Preallocation reserves the whole requested range or nothing. Its
        // end must remain inside the positional space the host syscall can
        // represent; beyond that is backing exhaustion, not wire damage.
        guard r.offset <= Self.hostPositionMax,
          length <= Self.hostPositionMax - r.offset
        else { return (.noSpace, 0) }
        amount = length
      }
      // FALLOC_FL_KEEP_SIZE 1, FALLOC_FL_PUNCH_HOLE 2, FALLOC_FL_ZERO_RANGE
      // 16. Every mode keeps the size: the wire's preallocation reserves
      // backing without changing the file's length.
      let mode: Int32 = punch ? 1 | 2 : zero ? 1 | 16 : 1
      let rc = linuxFallocate(fd, mode, off_t(r.offset), off_t(amount))
      guard rc == 0 else {
        if errno == ENOSYS || errno == EOPNOTSUPP { return (.unsupported, 0) }
        return (Self.status(errno), 0)
      }
      return (.ok, 0)
      #else
      let fd = openFile(path, O_WRONLY)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      if punch {
        // macOS has an exact hole-punching operation, but only for complete
        // file-system blocks. A range it cannot deallocate exactly is
        // unsupported rather than silently widened over bytes outside the
        // request. Zero-length intersections with EOF are no-ops, as on
        // Linux and TRFS.
        var info = stat()
        guard fstat(fd, &info) == 0 else { return (Self.status(errno), 0) }
        guard info.st_size >= 0 else { return (.io, 0) }
        let size = UInt64(info.st_size)
        guard size > r.offset else { return (.ok, 0) }
        let inside = min(length, size - r.offset)
        let block = UInt64(max(info.st_blksize, 1))
        guard r.offset % block == 0, inside % block == 0 else {
          return (.unsupported, 0)
        }
        var hole = fpunchhole_t(
          fp_flags: 0, reserved: 0, fp_offset: off_t(r.offset),
          fp_length: off_t(inside))
        guard fcntl(fd, F_PUNCHHOLE, &hole) == 0 else {
          // EINVAL here is the filesystem rejecting this hole's alignment:
          // the request itself was already range-checked. That is a
          // capability of the backing filesystem, not caller damage.
          if errno == ENOTSUP || errno == ENOSYS || errno == EINVAL { return (.unsupported, 0) }
          return (Self.status(errno), 0)
        }
        trackDirty(fd: fd)
        return (.ok, 0)
      }
      if !zero {
        // Darwin preallocates only newly allocated bytes at the end of a
        // file. That is exactly the A.5 preallocation of a range which
        // starts at EOF: F_ALLOCATEALL either reserves the whole length or
        // nothing, F_ALLOCATEPERSIST keeps it after this descriptor closes,
        // and the logical file size does not move. Darwin has no equivalent
        // for a range inside or only crossing EOF, so those ranges remain
        // unsupported rather than being approximated.
        guard r.offset <= Self.hostPositionMax,
          length <= Self.hostPositionMax - r.offset
        else { return (.noSpace, 0) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return (Self.status(errno), 0) }
        guard info.st_size >= 0, UInt64(info.st_size) == r.offset
        else { return (.unsupported, 0) }
        var store = fstore_t()
        store.fst_flags = UInt32(F_ALLOCATEALL | F_ALLOCATEPERSIST)
        store.fst_posmode = F_PEOFPOSMODE
        store.fst_offset = 0
        store.fst_length = off_t(length)
        store.fst_bytesalloc = 0
        guard fcntl(fd, F_PREALLOCATE, &store) == 0 else {
          if errno == ENOTSUP || errno == ENOSYS || errno == EINVAL || errno == EOPNOTSUPP {
            return (.unsupported, 0)
          }
          return (Self.status(errno), 0)
        }
        guard store.fst_bytesalloc >= off_t(length) else { return (.io, 0) }
        trackDirty(fd: fd)
        return (.ok, 0)
      }
      // Zeroing is an ordinary write of zeros, but only inside the file:
      // like the Linux keep-size modes and TRFS itself, the range beyond
      // EOF has no bytes to change and the length never grows.
      var info = stat()
      guard fstat(fd, &info) == 0 else { return (Self.status(errno), 0) }
      guard info.st_size >= 0 else { return (.io, 0) }
      let size = UInt64(info.st_size)
      guard size > r.offset else { return (.ok, 0) }
      let inside = min(length, size - r.offset)
      var zeros = [UInt8](repeating: 0, count: 1 << 16)
      var at: UInt64 = 0
      while at < inside {
        let piece = min(UInt64(zeros.count), inside - at)
        let n = zeros.withUnsafeBytes {
          pwrite(fd, $0.baseAddress!, Int(piece), off_t(r.offset) + off_t(at))
        }
        if n < 0 {
          let writeError = errno
          if writeError == EINTR { continue }
          // Earlier pieces of this zero range have already mutated the
          // file even though the operation as a whole failed. Volume sync
          // must still carry those bytes to stable storage.
          if at > 0 { trackDirty(fd: fd) }
          return (Self.status(writeError), 0)
        }
        guard n > 0 else {
          if at > 0 { trackDirty(fd: fd) }
          return (.io, 0)
        }
        at += UInt64(n)
      }
      zeros.removeAll()
      trackDirty(fd: fd)
      return (.ok, 0)
      #endif

    case .setAttributes:
      guard r.input == 0, r.output == 0 else { return (.invalid, 0) }
      // Every u64 length is valid on the wire. A length outside off_t is a
      // backing-capacity refusal, exactly as a too-large FAT or exFAT length
      // is no-space rather than malformed input.
      guard r.offset <= Self.hostPositionMax else { return (.noSpace, 0) }
      let fd = openFile(path, O_WRONLY)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      guard ftruncate(fd, off_t(r.offset)) == 0 else { return (Self.status(errno), 0) }
      trackDirty(fd: fd)
      return (.ok, 0)

    case .create:
      guard r.offset == 1 || r.offset == 2, r.outputBytes >= 8 else { return (.invalid, 0) }
      guard let n = name() else { return (.denied, 0) }
      guard Self.validName(n) else { return (.invalid, 0) }
      let d = openDir(path[...])
      guard d >= 0 else { return (Self.status(errno), 0) }
      defer { close(d) }
      let ok = Self.cstr(n) { c -> Bool in
        if r.offset == 2 { return mkdirat(d, c, 0o755) == 0 }
        let f = openat(d, c, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        if f >= 0 { close(f) }
        return f >= 0
      }
      guard ok else { return (Self.status(errno), 0) }
      trackDirty(fd: d)
      invalidateListings(r.node)
      return reply(le(id(for: path + [n])))

    case .clone:
      // No shares: `node` is the destination file, `other` the source.
      // Linux clones by reference with FICLONE where the backing filesystem
      // can share one copy; where it cannot the answer is unsupported and
      // the caller copies, exactly the File.clone rule. macOS's clonefile
      // creates the destination rather than replacing an existing file's
      // contents atomically, so there is no honest host operation here.
      guard r.input == 0, r.output == 0, r.offset == 0, let sourcePath = self.path(r.other)
      else { return (.invalid, 0) }
      guard let destinationStat = lstat(path) else { return (Self.status(errno), 0) }
      guard Self.kind(destinationStat).file else { return (.invalid, 0) }
      guard let sourceStat = lstat(sourcePath) else { return (Self.status(errno), 0) }
      guard Self.kind(sourceStat).file else { return (.invalid, 0) }
      #if os(Linux)
      let destination = openFile(path, O_WRONLY)
      guard destination >= 0 else { return (Self.status(errno), 0) }
      defer { close(destination) }
      let source = openFile(sourcePath, O_RDONLY)
      guard source >= 0 else { return (Self.status(errno), 0) }
      defer { close(source) }
      // FICLONE is _IOW(0x94, 9, int) on every Linux architecture.
      let rc = ioctl(destination, 0x4004_9409, source)
      guard rc == 0 else {
        if errno == ENOSYS || errno == EOPNOTSUPP || errno == EINVAL || errno == EXDEV {
          return (.unsupported, 0)
        }
        return (Self.status(errno), 0)
      }
      trackDirty(fd: destination)
      return (.ok, 0)
      #else
      return (.unsupported, 0)
      #endif

    case .link:
      // Input is the exact new name. `node` is the existing regular file
      // and `other` its destination directory; both are already volume-local
      // capabilities. The final source is statted without following a link,
      // and linkat is never given AT_SYMLINK_FOLLOW.
      guard r.output == 0, r.offset == 0, let destination = self.path(r.other) else {
        return (.invalid, 0)
      }
      guard let n = name() else { return (.denied, 0) }
      guard Self.validName(n) else { return (.invalid, 0) }
      guard let source = lstat(path) else { return (Self.status(errno), 0) }
      guard Self.kind(source).file else { return (.invalid, 0) }
      guard let directory = lstat(destination) else { return (Self.status(errno), 0) }
      guard Self.kind(directory).dir else { return (.notDirectory, 0) }
      let sourceDirectory = openDir(path.dropLast())
      let destinationDirectory = openDir(destination[...])
      defer {
        if sourceDirectory >= 0 { close(sourceDirectory) }
        if destinationDirectory >= 0 { close(destinationDirectory) }
      }
      guard sourceDirectory >= 0, destinationDirectory >= 0 else {
        return (Self.status(errno), 0)
      }
      guard let sourceName = path.last else { return (.invalid, 0) }
      let rc = Self.cstr(sourceName) { sourceBytes in
        Self.cstr(n) { newBytes in
          linkat(sourceDirectory, sourceBytes, destinationDirectory, newBytes, 0)
        }
      }
      guard rc == 0 else { return (Self.status(errno), 0) }
      trackDirty(fd: destinationDirectory)
      invalidateListings(r.other)
      _ = id(for: destination + [n])
      return (.ok, 0)

    case .symbolicLink:
      // Input is the exact byte shape `name 0x00 target`. The target is not
      // a host path this server opens: it is opaque link contents preserved
      // for the kernel's confined resolver. Embedded NULs are malformed,
      // not truncated by the host API.
      guard r.offset == 0, r.outputBytes >= 8 else { return (.invalid, 0) }
      guard let both = name(), let separator = both.firstIndex(of: 0) else {
        return (.invalid, 0)
      }
      let linkName = Array(both[..<separator])
      let target = Array(both[(separator + 1)...])
      guard Self.validName(linkName), !target.isEmpty, target.count <= 4096,
        !target.contains(0), let parent = lstat(path), Self.kind(parent).dir
      else { return (.invalid, 0) }
      let d = openDir(path[...])
      guard d >= 0 else { return (Self.status(errno), 0) }
      defer { close(d) }
      let created = Self.cstr(target) { targetBytes in
        Self.cstr(linkName) { linkBytes in
          symlinkat(targetBytes, d, linkBytes)
        }
      }
      guard created == 0 else { return (Self.status(errno), 0) }
      trackDirty(fd: d)
      invalidateListings(r.node)
      return reply(le(id(for: path + [linkName])))

    case .remove:
      guard r.output == 0, r.offset == 0 else { return (.invalid, 0) }
      guard let n = name() else { return (.denied, 0) }
      guard Self.validName(n), let st = lstat(path + [n]) else { return (.notFound, 0) }
      let d = openDir(path[...])
      guard d >= 0 else { return (Self.status(errno), 0) }
      defer { close(d) }
      let rc = Self.cstr(n) { unlinkat(d, $0, Self.kind(st).dir ? AT_REMOVEDIR : 0) }
      // Symbolic links themselves are removed here; their target is never opened.
      guard rc == 0 else { return (Self.status(errno), 0) }
      trackDirty(fd: d)
      invalidateListings(r.node)
      forget(path + [n])
      return (.ok, 0)

    case .rename:
      // The offset is the A.5 mode: 1 no-replace, 2 replace, 3 exchange.
      // The kernel's checks authorize the call; the atomic rename here is
      // the truth of the change, so a mode the host cannot perform
      // atomically is unsupported rather than emulated.
      guard r.output == 0, let mode = FsRenameMode(rawValue: r.offset), let to = self.path(r.other)
      else {
        return (.invalid, 0)
      }
      guard let both = name(), let sep = both.firstIndex(of: 0) else { return (.invalid, 0) }
      let old = Array(both[..<sep]), new = Array(both[(sep + 1)...])
      guard Self.validName(old), Self.validName(new) else { return (.invalid, 0) }
      let from = path + [old], dest = to + [new]
      guard !dest.starts(with: from) || dest == from else { return (.invalid, 0) }
      guard let sourceState = lstat(from) else { return (.notFound, 0) }
      let targetState = lstat(dest)
      let sameObject = targetState.map { Self.sameInode(sourceState, $0) } ?? false
      // Renaming one exact path onto itself is already in its only final
      // state. No-replace is the exception: the occupied destination is its
      // failure evidence. This is decided before the host operation because
      // even a backing filesystem without exchange can perform a no-op.
      if from == dest { return mode == .noReplace ? (.exists, 0) : (.ok, 0) }
      // No-replace never reaches a displacement question, so neither type
      // rule applies to it. Its occupied-name answer belongs to the atomic
      // host operation itself; a client-side existence probe would race a
      // concurrent removal.
      if mode != .noReplace {
        // A directory moves only to an absent destination, and replace and
        // exchange never displace a directory.
        if Self.kind(sourceState).dir, targetState != nil { return (.unsupported, 0) }
        if let targetState, Self.kind(targetState).dir { return (.unsupported, 0) }
      }
      if mode == .exchange {
        guard targetState != nil else { return (.notFound, 0) }
        guard let targetState, !Self.kind(targetState).dir, !Self.kind(sourceState).dir
        else { return (.unsupported, 0) }
      }
      let a = openDir(path[...]), b = openDir(to[...])
      defer {
        if a >= 0 { close(a) }
        if b >= 0 { close(b) }
      }
      guard a >= 0, b >= 0 else { return (.notFound, 0) }
      let rc: Int32
      switch mode {
      case .replace:
        rc = Self.cstr(old) { o in Self.cstr(new) { renameat(a, o, b, $0) } }
      case .noReplace, .exchange:
        #if os(macOS)
        let flags: UInt32 = mode == .exchange ? 2 : 4
        rc = Self.cstr(old) { o in Self.cstr(new) { macRenameatxnp(a, o, b, $0, flags) } }
        #else
        let flags: UInt32 = mode == .exchange ? 2 : 1
        rc = Self.cstr(old) { o in Self.cstr(new) { linuxRenameat2(a, o, b, $0, flags) } }
        #endif
      }
      guard rc == 0 else {
        if let status = Self.renameModeStatus(errno) { return (status, 0) }
        return (Self.status(errno), 0)
      }
      if sameObject {
        // POSIX rename of two hard links to one inode — including one name
        // onto itself — succeeds without a namespace transition. Updating
        // the path table as though a move or exchange had happened would
        // first forget the destination and thereby discard the live node's
        // only path evidence. Nothing was dirtied either: the operation's
        // successful terminal state is byte-for-byte the state before it.
        return (.ok, 0)
      }
      trackDirty(fd: a)
      trackDirty(fd: b)
      invalidateListings(r.node, r.other)
      if mode == .exchange { exchangePaths(from, dest) } else { move(from, dest) }
      return (.ok, 0)

    case .flush, .sync:
      guard r.input == 0, r.output == 0, r.offset == 0 else { return (.invalid, 0) }
      if readOnly { return (.ok, 0) }
      #if os(macOS)
      if r.op == .sync {
        // Darwin fsync is object-scoped and has no syncfs. The volume answer
        // is built from exact per-object evidence instead: mutations retain
        // their object's descriptor across rename and unlink until every
        // retained object accepts F_FULLFSYNC.
        return synchronizeDirty() ? (.ok, 0) : (.io, 0)
      }
      #endif
      let fd: Int32
      if r.op == .sync || path.isEmpty {
        fd = dup(rootFD)
      } else {
        // fsync names an inode, not the access direction of one descriptor.
        // A write-only host file must still answer File.flush; trying the
        // write form first keeps that exact object available without denying
        // the read-only files and directories the same operation already
        // served. The read form is also the only one a directory accepts.
        let writable = openFile(path, O_WRONLY)
        fd = writable >= 0 ? writable : openFile(path, O_RDONLY)
      }
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      #if os(Linux)
      if r.op == .sync {
        // The volume operation is not directory-entry durability. syncfs
        // names the backing filesystem beneath the grant root and completes
        // only after its dirty data and metadata are on stable storage. As
        // with the per-object operation, interruption before that terminal
        // answer is not evidence of failure.
        while true {
          if linuxSyncfs(fd) == 0 { return (.ok, 0) }
          if errno != EINTR { break }
        }
        return errno == ENOSYS ? (.unsupported, 0) : (Self.status(errno), 0)
      }
      #endif
      let synchronized = Self.synchronizeFD(fd)
      #if os(macOS)
      if synchronized, r.op == .flush {
        // This descriptor was opened after the server's serialized mutation,
        // so its full sync covers every earlier mutation of the same object
        // too. Volume sync need not retain redundant proof for that inode —
        // but only when the path still names that object. If outside mutation
        // replaced it, this flush concerned the replacement and the retained
        // inode remains exactly the proof volume sync must keep.
        if let object = DirtyObject(fd) {
          dirty.withLock { state in
            if let old = state.fds[object] {
              close(old)
              state.fds[object] = nil
            }
          }
        }
      }
      #endif
      return synchronized ? (.ok, 0) : (.io, 0)

    case .readLink:
      // Read the link object itself with readlinkat. Opening the target is
      // the kernel resolver's job inside the mounted capability, never this
      // server's; even absolute or parent-relative bytes are inert here.
      guard r.input == 0, r.offset == 0, r.outputBytes > 0, r.outputBytes <= 4096
      else { return (.invalid, 0) }
      guard let st = lstat(path) else { return (Self.status(errno), 0) }
      guard Self.kind(st).symlink else { return (.invalid, 0) }
      guard let outcome = atParent(path, { d, n -> (FsStatus, [UInt8]) in
        var target = [UInt8](repeating: 0, count: Int(r.outputBytes) + 1)
        var count: Int
        repeat {
          count = Self.cstr(n) { linkName in
            target.withUnsafeMutableBytes { buffer in
              readlinkat(d, linkName, buffer.baseAddress!, buffer.count)
            }
          }
        } while count < 0 && errno == EINTR
        if count < 0 { return (Self.status(errno), []) }
        if count > Int(r.outputBytes) { return (.noSpace, []) }
        return (.ok, Array(target.prefix(count)))
      }) else { return (.notFound, 0) }
      guard outcome.0 == .ok else { return (outcome.0, 0) }
      return reply(outcome.1)

    case .getXattr:
      // Input is the exact attribute name; output is its exact value bytes.
      guard r.offset == 0, r.outputBytes > 0, let n = name(), Self.validXattrName(n)
      else { return (.invalid, 0) }
      let fd = openXattrNode(path)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      var probe: [UInt8] = []
      var size = xattrGet(fd, n, into: &probe)
      guard size >= 0 else { return (Self.status(errno), 0) }
      guard size <= Int(r.outputBytes) else { return (.noSpace, 0) }
      var value = [UInt8](repeating: 0, count: size)
      if size != 0 {
        size = xattrGet(fd, n, into: &value)
        guard size >= 0, size <= value.count else { return (Self.status(errno), 0) }
        if size != value.count { value.removeLast(value.count - size) }
      }
      return reply(value)

    case .setXattr:
      // Input is `name 0x00 value`; the value is opaque and may itself hold
      // zero bytes. Offset zero is an unconditional create-or-replace.
      guard r.output == 0, r.offset == 0, let both = name(),
        let separator = both.firstIndex(of: 0)
      else { return (.invalid, 0) }
      let n = Array(both[..<separator]), value = Array(both[(separator + 1)...])
      guard Self.validXattrName(n) else { return (.invalid, 0) }
      let fd = openXattrNode(path)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      guard xattrSet(fd, n, value: value) == 0 else { return (Self.status(errno), 0) }
      trackDirty(fd: fd)
      return (.ok, 0)

    case .listXattr:
      // Output is every attribute name, each terminated by zero, sorted for a
      // stable wire answer. An empty output is an empty list.
      guard r.input == 0, r.offset == 0, r.outputBytes > 0 else { return (.invalid, 0) }
      let fd = openXattrNode(path)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      var probe: [UInt8] = []
      var size = xattrList(fd, into: &probe)
      guard size >= 0 else { return (Self.status(errno), 0) }
      guard size <= Int(r.outputBytes) else { return (.noSpace, 0) }
      var packed = [UInt8](repeating: 0, count: size)
      if size != 0 {
        size = xattrList(fd, into: &packed)
        guard size >= 0, size <= packed.count else { return (Self.status(errno), 0) }
        if size != packed.count { packed.removeLast(packed.count - size) }
      }
      var names: [[UInt8]] = []
      for part in packed.split(separator: 0, omittingEmptySubsequences: true) {
        names.append(Array(part))
      }
      guard names.reduce(0, { $0 + $1.count + 1 }) == packed.count else { return (.invalid, 0) }
      names.sort { $0.lexicographicallyPrecedes($1) }
      return reply(names.flatMap { $0 + [0] })

    case .removeXattr:
      guard r.output == 0, r.offset == 0, let n = name(), Self.validXattrName(n)
      else { return (.invalid, 0) }
      let fd = openXattrNode(path)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      guard xattrRemove(fd, n) == 0 else { return (Self.status(errno), 0) }
      trackDirty(fd: fd)
      return (.ok, 0)

    case .statFileSystem:
      guard r.input == 0, r.offset == 0, r.outputBytes >= 64 else { return (.invalid, 0) }
      var s = statvfs()
      guard fstatvfs(rootFD, &s) == 0 else { return (.io, 0) }
      // A.5 carries allocation units, not host byte totals. statvfs counts
      // are already in the host's fragment units; if that unit is not a
      // power of two the fixed wire shape cannot represent this volume and
      // the request fails rather than silently rescaling the counts.
      let unit = UInt64(s.f_frsize != 0 ? s.f_frsize : s.f_bsize)
      guard unit.nonzeroBitCount == 1,
        let stats = FsVolumeStatistics(
          blockBytes: unit,
          totalBlocks: UInt64(s.f_blocks),
          freeBlocks: UInt64(s.f_bfree),
          availableBlocks: UInt64(s.f_bavail),
          totalNodes: UInt64(s.f_files),
          freeNodes: UInt64(s.f_ffree),
          flags: readOnly ? FsVolumeStatistics.readOnly : 0,
          maxNameBytes: 255)
      else { return (.io, 0) }
      return reply(stats.bytes())

    default:
      return (.unsupported, 0)
    }
  }
}
