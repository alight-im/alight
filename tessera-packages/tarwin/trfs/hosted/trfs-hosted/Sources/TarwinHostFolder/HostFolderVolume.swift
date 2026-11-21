#if os(macOS)
import Darwin
#else
import Glibc
#endif
import Synchronization
import TarwinFsWire
import TarwinReadOnlyFS

/// A Mac folder the user granted through the picker, served to Tarwin as an
/// A.5 volume. Every path is walked from the granted directory one component
/// at a time with O_NOFOLLOW, so `..`, `/` and symbolic links never leave it.
/// Node numbers are volume-local and never reused for a different path.
///
/// Request shapes beyond the read-only set: `create` takes the name as input
/// and the kind in `offset` (1 file, 2 directory) and returns the new node;
/// `remove` takes the name; `rename` takes `old 0x00 new` from directory
/// `node` to directory `other`; `symbolicLink` takes `name 0x00 target` and
/// returns the new node; `setAttributes` sets the file size to `offset`;
/// `statFileSystem` returns the fixed 64-byte `FsVolumeStatistics`.
public final class HostFolderVolume: @unchecked Sendable {
  public static let root: UInt64 = 1
  public let readOnly: Bool
  private let rootFD: Int32
  private struct Table {
    var paths: [UInt64: [[UInt8]]] = [1: []]
    var ids: [[[UInt8]]: UInt64] = [[]: 1]
    var next: UInt64 = 2
  }
  private let table = Mutex(Table())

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
  deinit { close(rootFD) }

  // MARK: node table

  func path(_ node: UInt64) -> [[UInt8]]? { table.withLock { $0.paths[node] } }
  func id(for path: [[UInt8]]) -> UInt64 {
    table.withLock { t in
      if let id = t.ids[path] { return id }
      let id = t.next
      t.next += 1
      t.paths[id] = path
      t.ids[path] = id
      return id
    }
  }
  private func forget(_ prefix: [[UInt8]]) {
    table.withLock { t in
      for (id, p) in t.paths where p.starts(with: prefix) && id != Self.root {
        t.paths[id] = nil
        t.ids[p] = nil
      }
    }
  }
  private func move(_ from: [[UInt8]], _ to: [[UInt8]]) {
    forget(to)
    table.withLock { t in
      for (id, p) in t.paths where p.starts(with: from) {
        let moved = to + p.dropFirst(from.count)
        t.ids[p] = nil
        t.paths[id] = moved
        t.ids[moved] = id
      }
    }
  }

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

  // MARK: requests

  private func le(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }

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
    let mutating: Set<FsOp> = [.write, .setAttributes, .create, .remove, .rename, .symbolicLink]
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
      guard let all = names(path) else { return (Self.status(errno), 0) }
      guard r.offset < UInt64(all.count) else { return (.ok, 0) }
      let p = path + [all[Int(r.offset)]]
      guard let st = lstat(p) else { return (Self.status(errno), 0) }
      return entry(id(for: p), p, st).map(reply) ?? (.invalid, 0)

    case .read:
      guard r.input == 0, r.outputBytes <= 1 << 20, r.offset <= UInt64(Int64.max) else {
        return (.invalid, 0)
      }
      let fd = openFile(path, O_RDONLY)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      var buf = [UInt8](repeating: 0, count: Int(r.outputBytes))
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
      guard r.output == 0, r.offset == UInt64.max || r.offset <= UInt64(Int64.max)
      else { return (.invalid, 0) }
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
      // One system call is the strongest host append-position guarantee: an
      // append is never split into separately positioned writes. Short writes
      // are legal File results, so there is no loop after a partial transfer.
      var n: Int
      repeat {
        n = data.withUnsafeBytes {
          append
            ? write(fd, $0.baseAddress!, $0.count)
            : pwrite(fd, $0.baseAddress!, $0.count, off_t(r.offset))
        }
      } while n < 0 && errno == EINTR
      guard n >= 0 else { return (Self.status(errno), 0) }
      return (.ok, UInt32(n))

    case .setAttributes:
      guard r.input == 0, r.output == 0, r.offset <= UInt64(Int64.max) else { return (.invalid, 0) }
      let fd = openFile(path, O_WRONLY)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      return ftruncate(fd, off_t(r.offset)) == 0 ? (.ok, 0) : (Self.status(errno), 0)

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
      return reply(le(id(for: path + [n])))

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
      forget(path + [n])
      return (.ok, 0)

    case .rename:
      guard r.output == 0, r.offset == 0, let to = self.path(r.other) else {
        return (.invalid, 0)
      }
      guard let both = name(), let sep = both.firstIndex(of: 0) else { return (.invalid, 0) }
      let old = Array(both[..<sep]), new = Array(both[(sep + 1)...])
      guard Self.validName(old), Self.validName(new) else { return (.invalid, 0) }
      let from = path + [old], dest = to + [new]
      guard !dest.starts(with: from) || dest == from else { return (.invalid, 0) }
      let a = openDir(path[...]), b = openDir(to[...])
      defer {
        if a >= 0 { close(a) }
        if b >= 0 { close(b) }
      }
      guard a >= 0, b >= 0 else { return (.notFound, 0) }
      let rc = Self.cstr(old) { o in Self.cstr(new) { renameat(a, o, b, $0) } }
      guard rc == 0 else { return (Self.status(errno), 0) }
      move(from, dest)
      return (.ok, 0)

    case .flush, .sync:
      guard r.input == 0, r.output == 0, r.offset == 0 else { return (.invalid, 0) }
      if readOnly { return (.ok, 0) }
      let fd = r.op == .sync || path.isEmpty ? dup(rootFD) : openFile(path, O_RDONLY)
      guard fd >= 0 else { return (Self.status(errno), 0) }
      defer { close(fd) }
      #if os(macOS)
      if fcntl(fd, F_FULLFSYNC) == 0 { return (.ok, 0) }
      #endif
      return fsync(fd) == 0 ? (.ok, 0) : (.io, 0)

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
