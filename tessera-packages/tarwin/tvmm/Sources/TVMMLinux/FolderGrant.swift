#if os(Linux) && arch(x86_64)
import Glibc
import TVMM

// A host folder behind a virtio-fs device (§24.3, VM-058). The guest's
// names reach the host only as single components beneath a descriptor of a
// file already found beneath the folder, and no call follows a symbolic
// link the folder holds: nothing the guest names is outside the folder.

/// A folder the user granted to the machine.
public struct HostMachineFolder: Sendable, Equatable {
  /// The name the guest mounts it by: 1 to 36 bytes.
  public var tag: String
  public var path: String
  public var writable: Bool
  /// How much of the guest's address space the folder's DAX window takes
  /// (§24.3, VM-060): the guest reads and writes the files it maps there
  /// in the host's memory, with no copy of its own. A multiple of 2 MiB;
  /// zero for a device without a window.
  public var windowBytes: UInt64

  public static let defaultWindowBytes: UInt64 = 256 << 20

  public init(
    tag: String, path: String, writable: Bool = true,
    windowBytes: UInt64 = HostMachineFolder.defaultWindowBytes
  ) {
    self.tag = tag
    self.path = path
    self.writable = writable
    self.windowBytes = windowBytes
  }
}

/// A folder device's DAX window on its host: the memory the window is, and
/// its place in the guest.
struct FolderWindow {
  let length: UInt64
  /// Show a file's range at an offset of the window, or (`descriptor`
  /// nil) nothing.
  let show:
    (_ descriptor: Int32?, _ fileOffset: UInt64, _ writable: Bool, _ offset: UInt64,
      _ length: UInt64) -> Bool
  /// Map the window in the guest at an address, or (nil) take it out.
  /// False when the guest does not have it mapped afterwards.
  let place: (_ address: UInt64?) -> Bool
}

@_silgen_name("getdents64")
private func directoryEntries(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int)
  -> Int
@_silgen_name("renameat2")
private func renameEntry(
  _ from: Int32, _ name: UnsafePointer<CChar>, _ to: Int32, _ newName: UnsafePointer<CChar>,
  _ flags: UInt32
) -> Int32
@_silgen_name("fallocate")
private func allocateRange(_ descriptor: Int32, _ mode: Int32, _ offset: off_t, _ length: off_t)
  -> Int32

/// The folder as the folder service's volume. An object is a descriptor
/// that names a file without opening it (`Self.pathOnly`); a handle is an open
/// descriptor. Both are the descriptor's number.
final class HostFolderVolume: TvmmFolderVolume {
  // Linux's `O_PATH`, `AT_EMPTY_PATH`, `UTIME_NOW` and `UTIME_OMIT`, which
  // Glibc's module does not declare.
  private static let pathOnly: Int32 = 0o10000000
  private static let emptyPath: Int32 = 0x1000
  private static let timeNow = (1 << 30) - 1
  private static let omitTime = (1 << 30) - 2
  private let folder: Int32
  var root: UInt64 { UInt64(folder) }
  /// How many files the guest may hold names of and have open: what the
  /// process's descriptor limit leaves beside the machine's own.
  let nodeLimit: Int
  let handleLimit: Int

  init?(path: String) {
    let fd = Glibc.open(path, Self.pathOnly | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    folder = fd
    // Every file the guest holds a name of is a descriptor here.
    var limit = rlimit()
    if getrlimit(__rlimit_resource_t(RLIMIT_NOFILE.rawValue), &limit) == 0,
      limit.rlim_cur < limit.rlim_max
    {
      limit.rlim_cur = limit.rlim_max
      _ = setrlimit(__rlimit_resource_t(RLIMIT_NOFILE.rawValue), &limit)
      _ = getrlimit(__rlimit_resource_t(RLIMIT_NOFILE.rawValue), &limit)
    }
    let usable = Int(min(limit.rlim_cur, 1 << 20))
    // A quarter is left to the machine and the other folders.
    handleLimit = max(16, usable / 8)
    nodeLimit = max(64, usable / 2)
  }
  deinit { _ = Glibc.close(folder) }

  private static func failure(_ fallback: Int32 = EIO) -> TvmmFolderError {
    TvmmFolderError(UInt32(errno > 0 ? errno : fallback))
  }

  /// The path that names the file a descriptor is of, whatever it is.
  private static func reopenPath(_ object: UInt64) -> String { "/proc/self/fd/\(object)" }

  private static func attributes(of descriptor: Int32) -> (TvmmFolderIdentity, TvmmFolderAttributes)? {
    var status = stat()
    guard fstatat(descriptor, "", &status, Self.emptyPath | AT_SYMLINK_NOFOLLOW) == 0 else {
      return nil
    }
    var a = TvmmFolderAttributes()
    a.inode = UInt64(status.st_ino)
    a.size = UInt64(max(0, status.st_size))
    a.blocks = UInt64(max(0, status.st_blocks))
    a.accessed = (UInt64(max(0, status.st_atim.tv_sec)), UInt32(status.st_atim.tv_nsec))
    a.modified = (UInt64(max(0, status.st_mtim.tv_sec)), UInt32(status.st_mtim.tv_nsec))
    a.changed = (UInt64(max(0, status.st_ctim.tv_sec)), UInt32(status.st_ctim.tv_nsec))
    a.mode = status.st_mode
    a.links = UInt32(truncatingIfNeeded: status.st_nlink)
    // A device file of the host's names nothing in the guest.
    a.device = 0
    a.blockSize = UInt32(truncatingIfNeeded: status.st_blksize)
    return (TvmmFolderIdentity(device: UInt64(status.st_dev), inode: UInt64(status.st_ino)), a)
  }

  /// The entry of the file `descriptor` names; the descriptor is the
  /// entry's from here on, and is closed if there is none.
  private static func entry(_ descriptor: Int32) -> Result<TvmmFolderEntry, TvmmFolderError> {
    guard descriptor >= 0 else { return .failure(failure()) }
    guard let (identity, attributes) = attributes(of: descriptor) else {
      let error = failure()
      _ = Glibc.close(descriptor)
      return .failure(error)
    }
    return .success(
      TvmmFolderEntry(object: UInt64(descriptor), identity: identity, attributes: attributes))
  }

  private static func withName<T>(_ name: [UInt8], _ body: (UnsafePointer<CChar>) -> T) -> T {
    var terminated = name
    terminated.append(0)
    return terminated.withUnsafeBufferPointer {
      $0.baseAddress!.withMemoryRebound(to: CChar.self, capacity: $0.count, body)
    }
  }

  func attributes(_ object: UInt64) -> Result<TvmmFolderAttributes, TvmmFolderError> {
    guard let (_, attributes) = Self.attributes(of: Int32(object)) else {
      return .failure(Self.failure())
    }
    return .success(attributes)
  }

  func lookup(_ parent: UInt64, _ name: [UInt8]) -> Result<TvmmFolderEntry, TvmmFolderError> {
    Self.entry(Self.withName(name) { openat(Int32(parent), $0, Self.pathOnly | O_NOFOLLOW | O_CLOEXEC) })
  }

  func release(_ object: UInt64) {
    if Int32(object) != folder { _ = Glibc.close(Int32(object)) }
  }

  func change(_ object: UInt64, handle: UInt64?, _ change: TvmmFolderChange)
    -> Result<TvmmFolderAttributes, TvmmFolderError>
  {
    let path = Self.reopenPath(object)
    if let mode = change.mode {
      guard chmod(path, mode_t(mode)) == 0 else { return .failure(Self.failure()) }
    }
    if let size = change.size {
      guard size <= UInt64(Int64.max) else { return .failure(.invalid) }
      if let handle {
        guard ftruncate(Int32(handle), off_t(size)) == 0 else { return .failure(Self.failure()) }
      } else {
        // Only a regular file has a size to set; opening anything else to
        // find that out could wait on it.
        guard let (_, current) = Self.attributes(of: Int32(object)) else {
          return .failure(Self.failure())
        }
        guard current.isRegular else {
          return .failure(current.isDirectory ? .isDirectory : .invalid)
        }
        let fd = Glibc.open(path, O_WRONLY | O_CLOEXEC)
        guard fd >= 0 else { return .failure(Self.failure()) }
        defer { _ = Glibc.close(fd) }
        guard ftruncate(fd, off_t(size)) == 0 else { return .failure(Self.failure()) }
      }
    }
    if change.accessed != .keep || change.modified != .keep {
      func time(_ time: TvmmFolderTime) -> timespec {
        switch time {
        case .keep: return timespec(tv_sec: 0, tv_nsec: Self.omitTime)
        case .now: return timespec(tv_sec: 0, tv_nsec: Self.timeNow)
        case .set(let seconds, let nanoseconds):
          return timespec(
            tv_sec: Int(truncatingIfNeeded: seconds), tv_nsec: Int(min(nanoseconds, 999_999_999)))
        }
      }
      let times = [time(change.accessed), time(change.modified)]
      guard utimensat(AT_FDCWD, path, times, 0) == 0 else { return .failure(Self.failure()) }
    }
    return attributes(object)
  }

  func readLink(_ object: UInt64) -> Result<[UInt8], TvmmFolderError> {
    var buffer = [UInt8](repeating: 0, count: 4096)
    let count = buffer.withUnsafeMutableBytes {
      readlinkat(Int32(object), "", $0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count)
    }
    guard count >= 0 else { return .failure(Self.failure(EINVAL)) }
    return .success(Array(buffer[..<count]))
  }

  func makeDirectory(_ parent: UInt64, _ name: [UInt8], mode: UInt32)
    -> Result<TvmmFolderEntry, TvmmFolderError>
  {
    guard Self.withName(name, { mkdirat(Int32(parent), $0, mode_t(mode)) }) == 0 else {
      return .failure(Self.failure())
    }
    return lookup(parent, name)
  }

  func makeLink(_ parent: UInt64, _ name: [UInt8], target: [UInt8])
    -> Result<TvmmFolderEntry, TvmmFolderError>
  {
    let made = Self.withName(target) { target in
      Self.withName(name) { symlinkat(target, Int32(parent), $0) }
    }
    guard made == 0 else { return .failure(Self.failure()) }
    return lookup(parent, name)
  }

  func makeNode(_ parent: UInt64, _ name: [UInt8], kind: TvmmFolderNodeKind, mode: UInt32)
    -> Result<TvmmFolderEntry, TvmmFolderError>
  {
    let type: mode_t
    switch kind {
    case .regular: type = S_IFREG
    case .fifo: type = S_IFIFO
    case .socket: type = S_IFSOCK
    }
    guard Self.withName(name, { mknodat(Int32(parent), $0, type | mode_t(mode), 0) }) == 0 else {
      return .failure(Self.failure())
    }
    return lookup(parent, name)
  }

  private static func flags(_ access: TvmmFolderAccess) -> Int32 {
    (access.read ? (access.write ? O_RDWR : O_RDONLY) : O_WRONLY) | (access.truncate ? O_TRUNC : 0)
      | O_CLOEXEC
  }

  func create(
    _ parent: UInt64, _ name: [UInt8], mode: UInt32, access: TvmmFolderAccess, exclusive: Bool
  ) -> Result<(entry: TvmmFolderEntry, handle: UInt64), TvmmFolderError> {
    // What is already there under the name may be no regular file: the
    // open neither follows it nor waits on it, and nothing is truncated
    // before it is known to be one.
    let flags =
      (Self.flags(access) & ~O_TRUNC) | O_CREAT | (exclusive ? O_EXCL : 0) | O_NOFOLLOW | O_NONBLOCK
    let fd = Self.withName(name) { openat(Int32(parent), $0, flags, mode_t(mode)) }
    guard fd >= 0 else { return .failure(Self.failure()) }
    guard let (_, attributes) = Self.attributes(of: fd), attributes.isRegular else {
      _ = Glibc.close(fd)
      return .failure(.notPermitted)
    }
    if access.truncate, ftruncate(fd, 0) != 0 {
      let error = Self.failure()
      _ = Glibc.close(fd)
      return .failure(error)
    }
    switch Self.entry(Glibc.open(Self.reopenPath(UInt64(fd)), Self.pathOnly | O_CLOEXEC)) {
    case .failure(let error):
      _ = Glibc.close(fd)
      return .failure(error)
    case .success(let entry): return .success((entry, UInt64(fd)))
    }
  }

  func remove(_ parent: UInt64, _ name: [UInt8], directory: Bool) -> TvmmFolderError? {
    Self.withName(name) { unlinkat(Int32(parent), $0, directory ? AT_REMOVEDIR : 0) } == 0
      ? nil : Self.failure()
  }

  func rename(_ parent: UInt64, _ name: [UInt8], to newParent: UInt64, _ newName: [UInt8], flags: UInt32)
    -> TvmmFolderError?
  {
    let renamed = Self.withName(name) { from in
      Self.withName(newName) { renameEntry(Int32(parent), from, Int32(newParent), $0, flags) }
    }
    return renamed == 0 ? nil : Self.failure()
  }

  func link(_ object: UInt64, into parent: UInt64, _ name: [UInt8])
    -> Result<TvmmFolderEntry, TvmmFolderError>
  {
    let linked = Self.withName(name) {
      linkat(AT_FDCWD, Self.reopenPath(object), Int32(parent), $0, AT_SYMLINK_FOLLOW)
    }
    guard linked == 0 else { return .failure(Self.failure()) }
    return lookup(parent, name)
  }

  func open(_ object: UInt64, access: TvmmFolderAccess) -> Result<UInt64, TvmmFolderError> {
    guard let (_, attributes) = Self.attributes(of: Int32(object)) else {
      return .failure(Self.failure())
    }
    guard attributes.isRegular else {
      return .failure(attributes.isDirectory ? .isDirectory : .notPermitted)
    }
    let fd = Glibc.open(Self.reopenPath(object), Self.flags(access))
    return fd >= 0 ? .success(UInt64(fd)) : .failure(Self.failure())
  }

  func openDirectory(_ object: UInt64) -> Result<UInt64, TvmmFolderError> {
    guard let (_, attributes) = Self.attributes(of: Int32(object)) else {
      return .failure(Self.failure())
    }
    guard attributes.isDirectory else { return .failure(.notDirectory) }
    let fd = Glibc.open(Self.reopenPath(object), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    return fd >= 0 ? .success(UInt64(fd)) : .failure(Self.failure())
  }

  func close(_ handle: UInt64) { _ = Glibc.close(Int32(handle)) }

  func read(_ handle: UInt64, offset: UInt64, count: Int) -> Result<[UInt8], TvmmFolderError> {
    guard offset <= UInt64(Int64.max) else { return .failure(.invalid) }
    var failed: TvmmFolderError?
    let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
      while filled < count {
        let got = pread(
          Int32(handle), buffer.baseAddress! + filled, count - filled,
          off_t(offset) &+ off_t(filled))
        if got < 0 {
          if errno == EINTR { continue }
          if filled == 0 { failed = Self.failure() }
          break
        }
        if got == 0 { break }
        filled += got
      }
    }
    if let failed { return .failure(failed) }
    return .success(bytes)
  }

  func write(_ handle: UInt64, offset: UInt64, _ bytes: ArraySlice<UInt8>)
    -> Result<Int, TvmmFolderError>
  {
    guard offset <= UInt64(Int64.max) else { return .failure(.invalid) }
    var written = 0
    var failed: TvmmFolderError?
    bytes.withUnsafeBytes { buffer in
      while written < buffer.count {
        let put = pwrite(
          Int32(handle), buffer.baseAddress! + written, buffer.count - written,
          off_t(offset) &+ off_t(written))
        if put < 0 {
          if errno == EINTR { continue }
          if written == 0 { failed = Self.failure() }
          break
        }
        if put == 0 { break }
        written += put
      }
    }
    if let failed { return .failure(failed) }
    return .success(written)
  }

  func synchronize(_ handle: UInt64, dataOnly: Bool) -> TvmmFolderError? {
    (dataOnly ? fdatasync(Int32(handle)) : fsync(Int32(handle))) == 0 ? nil : Self.failure()
  }

  func allocate(_ handle: UInt64, mode: UInt32, offset: UInt64, length: UInt64) -> TvmmFolderError? {
    guard offset <= UInt64(Int64.max), length <= UInt64(Int64.max) else { return .invalid }
    return allocateRange(Int32(handle), Int32(bitPattern: mode), off_t(offset), off_t(length)) == 0
      ? nil : Self.failure()
  }

  func seek(_ handle: UInt64, offset: UInt64, origin: UInt32) -> Result<UInt64, TvmmFolderError> {
    // Reads and writes carry their own offsets; only the searches for
    // data and holes have an answer here.
    guard origin == 3 || origin == 4, offset <= UInt64(Int64.max) else { return .failure(.invalid) }
    let found = lseek(Int32(handle), off_t(offset), Int32(origin))
    return found >= 0 ? .success(UInt64(found)) : .failure(Self.failure())
  }

  func readDirectory(_ handle: UInt64, offset: UInt64, bytes: Int)
    -> Result<[TvmmFolderDirectoryEntry], TvmmFolderError>
  {
    guard offset <= UInt64(Int64.max), lseek(Int32(handle), off_t(offset), SEEK_SET) >= 0 else {
      return .failure(Self.failure(EINVAL))
    }
    var entries: [TvmmFolderDirectoryEntry] = []
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 8)
    defer { buffer.deallocate() }
    // `.` and `..` are skipped: a read that held only them reads on.
    while entries.isEmpty {
      let count = directoryEntries(Int32(handle), buffer, bytes)
      guard count >= 0 else { return .failure(Self.failure()) }
      if count == 0 { break }
      var at = 0
      // struct linux_dirent64: inode, offset of the next, record length,
      // type, name.
      while at + 19 <= count {
        let record = Int(buffer.loadUnaligned(fromByteOffset: at + 16, as: UInt16.self))
        guard record >= 20, at + record <= count else { break }
        var name: [UInt8] = []
        var index = at + 19
        while index < at + record {
          let byte = buffer.load(fromByteOffset: index, as: UInt8.self)
          if byte == 0 { break }
          name.append(byte)
          index += 1
        }
        if name != [0x2e], name != [0x2e, 0x2e] {
          entries.append(
            TvmmFolderDirectoryEntry(
              name: name, inode: buffer.loadUnaligned(fromByteOffset: at, as: UInt64.self),
              type: UInt32(buffer.load(fromByteOffset: at + 18, as: UInt8.self)),
              next: buffer.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self)))
        }
        at += record
      }
    }
    return .success(entries)
  }

  func statistics(_ object: UInt64) -> Result<TvmmFolderStatistics, TvmmFolderError> {
    var status = statvfs()
    guard fstatvfs(Int32(object), &status) == 0 else { return .failure(Self.failure()) }
    var s = TvmmFolderStatistics()
    s.blocks = UInt64(status.f_blocks)
    s.freeBlocks = UInt64(status.f_bfree)
    s.availableBlocks = UInt64(status.f_bavail)
    s.files = UInt64(status.f_files)
    s.freeFiles = UInt64(status.f_ffree)
    s.blockSize = UInt32(truncatingIfNeeded: status.f_bsize)
    s.nameLimit = UInt32(truncatingIfNeeded: status.f_namemax)
    s.fragmentSize = UInt32(truncatingIfNeeded: status.f_frsize)
    return .success(s)
  }
}

/// One granted folder behind a virtio-fs device. Requests complete inside
/// the call, on the machine's lane: the host's page cache is the only
/// queue.
final class FolderPort: DeviceHost, FileSystemHost {
  private let service: TvmmFolderService
  var device: VirtioFS?
  /// With a window the device also takes the driver's map alignment
  /// (FUSE_MAP_ALIGNMENT).
  var fuseInitFlags: UInt32 { service.initFlags | (window == nil ? 0 : 1 << 26) }

  // The DAX window (VM-060). A file the guest maps is opened once, for as
  // long as a range of the window shows it; the guest names it by its
  // node, and the device by the number given here.
  private struct WindowFile {
    let identity: TvmmFolderIdentity
    let descriptor: Int32
    let writable: Bool
  }
  private let window: FolderWindow?
  private var windowFiles: [UInt64: WindowFile] = [:]
  private var windowNumbers: [TvmmFolderIdentity: UInt64] = [:]
  private var nextWindowFile: UInt64 = 1
  /// What the window shows, as the device last had it installed.
  private var shown: [DaxExtent] = []
  private var placed = false

  /// Mappings are of whole pages of the host's.
  var daxMapAlignment: UInt16? { window == nil ? nil : 12 }

  /// Nil unless `folder.path` is a directory this process can reach.
  init?(
    folder: HostMachineFolder, memory: GuestRam, lane: Lane, window: FolderWindow? = nil,
    deliver: @escaping (UInt64, UInt32) -> Bool
  ) {
    guard let volume = HostFolderVolume(path: folder.path) else { return nil }
    var grant = TvmmFolderGrant()
    grant.writable = folder.writable
    grant.nodeLimit = volume.nodeLimit
    grant.handleLimit = volume.handleLimit
    service = TvmmFolderService(volume: volume, grant: grant)
    self.window = window
    super.init(memory: memory, lane: lane, deliver: deliver)
  }

  /// Let go of everything the guest held, and of the device.
  func stop() {
    if placed { _ = window?.place(nil) }
    placed = false
    clearWindow()
    service.resetSession()
    device = nil
  }

  func reset() -> Bool {
    clearWindow()
    service.resetSession()
    return true
  }

  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    _ = memory.write(address, contents)
  }

  func resetFuseSession() -> FuseSessionResetAnswer {
    clearWindow()
    service.resetSession()
    return .completed
  }

  func fuseRequest(_ request: FuseRequest, writableCapacity: UInt64) -> FuseHostAnswer {
    let answer = service.request(request, writableCapacity: writableCapacity)
    // DESTROY ends the session, and with it what its window showed.
    if request.opcode == 38, case .reply = answer { clearWindow() }
    return answer
  }

  // MARK: The window

  /// The window shows nothing and no file is held for it.
  private func clearWindow() {
    guard let window else { return }
    if !shown.isEmpty { _ = window.show(nil, 0, false, 0, window.length) }
    shown = []
    for file in windowFiles.values { service.closeWindowFile(UInt64(file.descriptor)) }
    windowFiles.removeAll()
    windowNumbers.removeAll()
  }

  /// Files no range shows are let go.
  private func closeUnshown() {
    guard !windowFiles.isEmpty else { return }
    let used = Set(shown.map(\.file))
    for (number, file) in windowFiles where !used.contains(number) {
      service.closeWindowFile(UInt64(file.descriptor))
      windowFiles[number] = nil
      windowNumbers[file.identity] = nil
    }
  }

  /// The file a node is, opened for the window. A Linux guest maps by node
  /// alone (its handle is all ones), and maps whole 2 MiB ranges whatever
  /// the file's length: a file may be mapped as far as a file can reach.
  func resolveDaxFile(nodeid: UInt64, handle: UInt64, write: Bool) -> FuseDaxResolution {
    guard window != nil else { return .error(38) }
    let reach = UInt64(Int64.max) & ~4095
    if let identity = service.identity(ofNode: nodeid), let number = windowNumbers[identity],
      let known = windowFiles[number]
    {
      return .file(FuseDaxFile(file: number, size: reach, writable: known.writable))
    }
    // A file resolved earlier whose mapping was then refused is not held
    // on to.
    closeUnshown()
    // The file is opened for writing where the grant and the file allow
    // it, whichever access is asked for first: a range the guest reads
    // through now it may ask to write through later.
    var writable = service.grant.writable
    var opened = service.openWindowFile(node: nodeid, write: writable)
    if case .failure = opened, writable {
      writable = false
      opened = service.openWindowFile(node: nodeid, write: false)
    }
    switch opened {
    case .failure(let error): return .error(error.errno)
    case .success(let file):
      let number = nextWindowFile
      nextWindowFile += 1
      windowFiles[number] = WindowFile(
        identity: file.identity, descriptor: Int32(truncatingIfNeeded: file.handle),
        writable: writable)
      windowNumbers[file.identity] = number
      return .file(FuseDaxFile(file: number, size: reach, writable: writable))
    }
  }

  /// Have the window show `extents`: only the ranges whose file, place in
  /// it or access changed are touched, so a range the guest keeps is never
  /// without its file. When one cannot be shown the window is as it was.
  func installDaxExtents(_ extents: [DaxExtent]) -> Bool {
    guard let window else { return false }
    func apply(_ changes: [DaxWindowChange]) -> Int {
      for (index, change) in changes.enumerated() {
        let length = change.end - change.start
        if let number = change.file {
          guard let file = windowFiles[number],
            window.show(
              file.descriptor, change.offset, change.writable && file.writable, change.start,
              length)
          else { return index }
        } else if !window.show(nil, 0, false, change.start, length) {
          return index
        }
      }
      return changes.count
    }
    let changes = DaxWindow.changes(from: shown, to: extents)
    let done = apply(changes)
    guard done == changes.count else {
      // Put back what the changed ranges showed before; one that was not
      // reached is shown what it shows already.
      _ = apply(DaxWindow.changes(from: extents, to: shown))
      closeUnshown()
      return false
    }
    shown = extents
    closeUnshown()
    return true
  }

  // The guest reaches the window's bytes here only while the window is
  // not mapped in it: the file itself is read and written.
  func readDaxByte(file: UInt64, offset: UInt64) -> UInt8 {
    guard let file = windowFiles[file], offset <= UInt64(Int64.max) else { return 0 }
    var byte: UInt8 = 0
    return pread(file.descriptor, &byte, 1, off_t(offset)) == 1 ? byte : 0
  }

  func writeDaxByte(file: UInt64, offset: UInt64, value: UInt8) {
    guard let file = windowFiles[file], file.writable, offset <= UInt64(Int64.max) else { return }
    var byte = value
    _ = pwrite(file.descriptor, &byte, 1, off_t(offset))
  }

  func daxWindowPlaced(at address: UInt64?) {
    guard let window else { return }
    if placed { _ = window.place(nil) }
    placed = address != nil && window.place(address)
  }

  func schedule(queue: Int, waiting: Bool) {
    lane.later { [self] in _ = device?.resume(queue: queue) }
  }
}
#endif
