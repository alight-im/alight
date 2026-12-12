//! Linux FUSE projection.
//!
//! A `fuse_lowlevel` session over one workspace's `Backing` shadow —
//! `fuse.rs`'s `Fs(Backing)` with the same operation table (lookup,
//! getattr, setattr, readlink, mkdir, unlink, rmdir, symlink, rename,
//! open, read, write, flush, fsync, readdir, create, release). The C shim
//! `CairnFuse` owns the session, mount and worker threads; every op is a
//! callback into the `FuseDriver` below.
//!
//! `fuse.rs` is also the platform (`pub use fuse as platform`), so
//! `FuseProjection` re-exports the backing folder's placeholder and
//! release verbs like Rust's `pub use backing::{...}`.

import CairnAPIExternalFramework
import Dispatch
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

#if canImport(Darwin) || canImport(Glibc)

  // -- the portable pieces --------------------------------------------------
  //
  // `CairnFuse` is Linux-only, but these helpers are plain POSIX: they
  // compile on every host the client does, so `FuseShimTests` can pin the
  // wire constants and marshalling without libfuse.

  /// `Err::from` — an error's errno, for every file system front end
  /// (FUSE, FSKit). `posixError`/`posixFailure` carry the `strerror` text
  /// in the message, so the code is recovered by matching it; anything
  /// unmatched is EIO. A `FileSystemFailure` carries its code already.
  public func posixErrorCode(of error: any Error) -> Int32 {
    if let failure = error as? FileSystemFailure { return failure.code }
    let text = "\(error)"
    // The backing's own not-found errors are textual rather than typed;
    // match their stable wording before the looser `strerror` scan.
    if text.lowercased().contains("no such file") || text.lowercased().contains("no such inode") {
      return ENOENT
    }
    for code: Int32 in [
      ENOENT, ENOTDIR, EISDIR, EEXIST, ENOTEMPTY, EACCES, EPERM, EFBIG,
      ENAMETOOLONG, ELOOP, EROFS, EXDEV, EBUSY, ENOSPC, EINVAL,
    ] where text.contains(String(cString: strerror(code))) {
      return code
    }
    return EIO
  }

  /// `to_attr`'s `kind_of`: the `st_mode` file-type bits.
  func fuseFileTypeBits(_ stat: FileStat) -> UInt32 {
    if stat.isDirectory { return 0o040_000 }
    if stat.isSymbolicLink { return 0o120_000 }
    return 0o100_000
  }

  /// `mode & !umask` — the permission bits a `mkdir`/`create` actually
  /// asks for.
  func fuseMaskedMode(_ mode: UInt32, umask: UInt32) -> UInt32 {
    mode & ~umask
  }

  /// sec+nsec → the absolute time a `setattr` carries.
  func fuseAttrDate(seconds: Int64, nanoseconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1e9)
  }

  /// `FUSE_SET_ATTR_*` — which `cairn_fuse_setattr` fields were asked for.
  enum FuseSetAttr {
    static let mode = 1 << 0
    static let size = 1 << 3
    static let atime = 1 << 4
    static let mtime = 1 << 5
    static let atimeNow = 1 << 7
    static let mtimeNow = 1 << 8
  }

#endif

#if os(Linux)

  import CairnFuse

  /// How long the kernel may trust what it was told. Short, because the
  /// daemon also changes the backing folder (sync) — `fuse.rs`'s `TTL`.
  private let fuseAttributeTimeout = 1.0

  /// `to_attr`.
  private func fuseStat(inode: UInt64, _ stat: FileStat) -> cairn_fuse_stat_t {
    cairn_fuse_stat_t(
      ino: inode,
      size: stat.size,
      mode: fuseFileTypeBits(stat) | (stat.mode & 0o7777),
      uid: stat.owner, gid: stat.group, nlink: stat.links,
      atime_sec: stat.accessedSeconds, atime_nsec: stat.accessedNanoseconds,
      mtime_sec: stat.modifiedSeconds, mtime_nsec: stat.modifiedNanoseconds,
      ctime_sec: stat.changedSeconds, ctime_nsec: stat.changedNanoseconds)
  }

  struct FuseRequest: Sendable {
    let address: UInt

    init(_ pointer: OpaquePointer) {
      address = UInt(bitPattern: pointer)
    }

    var pointer: OpaquePointer {
      precondition(address != 0)
      return OpaquePointer(bitPattern: address)!
    }
  }

  /// The operations a mount has dispatched but not answered yet. The
  /// session must outlive every one of them: a reply made after
  /// `fuse_session_destroy` writes through the freed session, so teardown
  /// waits for this to empty before destroying. Every operation is
  /// bounded (see `Backing`'s mount network timeouts), so the wait ends;
  /// one wedged beyond even that costs the detached teardown thread it
  /// already ran on, never the daemon.
  final class FuseInFlight: @unchecked Sendable {
    private let condition = NSCondition()
    private var count = 0

    func enter() {
      condition.lock()
      count += 1
      condition.unlock()
    }

    func leave() {
      condition.lock()
      count -= 1
      if count == 0 { condition.broadcast() }
      condition.unlock()
    }

    func waitUntilEmpty() {
      condition.lock()
      while count > 0 { condition.wait() }
      condition.unlock()
    }
  }

  /// `fuse.rs`'s `Fs` — the filesystem, a `Backing` over one workspace.
  final class FuseDriver: Sendable {
    let backing: Backing
    /// Dispatched operations not answered yet; teardown joins it.
    let inFlight = FuseInFlight()

    init(backing: Backing) {
      self.backing = backing
    }

    /// `Fs::attr`.
    private func stat(path: String) async throws -> cairn_fuse_stat_t {
      let (inode, stat) = try await backing.metadata(for: path)
      return fuseStat(inode: inode, stat)
    }

    /// An inode's attributes wherever its contents are: a file removed
    /// while open still answers `fstat`, with no links left.
    private func stat(inode: UInt64) async throws -> cairn_fuse_stat_t {
      let location = try await backing.location(ofInode: inode)
      guard var stat = try FileStat.lookup(location.full) else {
        throw FileSystemFailure(ENOENT, "no such inode \(inode)")
      }
      if location.path == nil { stat.links = 0 }
      return fuseStat(inode: inode, stat)
    }

    /// `entry(result, reply)`.
    private func replyEntry(
      _ request: FuseRequest, _ body: () async throws -> cairn_fuse_stat_t
    ) async {
      do {
        var attr = try await body()
        // A successful entry reply is one kernel lookup reference. Count it
        // before writing the reply: the kernel may send its balancing
        // `forget` as soon as the answer lands. A reply that never lands
        // (an interrupted request) gives the reference straight back.
        await backing.retainInode(attr.ino)
        if cairn_fuse_reply_entry(request.pointer, &attr, fuseAttributeTimeout) != 0 {
          await backing.releaseInode(attr.ino, lookups: 1)
        }
      } catch {
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }

    /// `empty(result, reply)`.
    private func replyEmpty(
      _ request: FuseRequest, _ body: () async throws -> Void
    ) async {
      do {
        try await body()
        cairn_fuse_reply_err(request.pointer, 0)
      } catch {
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }

    // -- the operation table, `impl Filesystem for Fs` ---------------------

    func lookup(_ request: FuseRequest, parent: UInt64, name: String) async {
      await replyEntry(request) {
        try await self.stat(path: self.backing.child(parent, name: name))
      }
    }

    func getattr(_ request: FuseRequest, inode: UInt64) async {
      do {
        var attr = try await self.stat(inode: inode)
        cairn_fuse_reply_attr(request.pointer, &attr, fuseAttributeTimeout)
      } catch {
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }

    func setattr(_ request: FuseRequest, inode: UInt64, attr: cairn_fuse_setattr_t) async {
      do {
        let mode = attr.valid & Int32(FuseSetAttr.mode) != 0 ? attr.mode : nil
        let size = attr.valid & Int32(FuseSetAttr.size) != 0 ? attr.size : nil
        // `when(TimeOrNow)`: *_NOW means the current time.
        let accessed: Date? =
          attr.valid & Int32(FuseSetAttr.atimeNow) != 0
          ? Date()
          : attr.valid & Int32(FuseSetAttr.atime) != 0
            ? fuseAttrDate(seconds: attr.atime_sec, nanoseconds: attr.atime_nsec)
            : nil
        let modified: Date? =
          attr.valid & Int32(FuseSetAttr.mtimeNow) != 0
          ? Date()
          : attr.valid & Int32(FuseSetAttr.mtime) != 0
            ? fuseAttrDate(seconds: attr.mtime_sec, nanoseconds: attr.mtime_nsec)
            : nil
        try await backing.set(inode, size: size, mode: mode, accessed: accessed, modified: modified)
        var current = try await self.stat(inode: inode)
        cairn_fuse_reply_attr(request.pointer, &current, fuseAttributeTimeout)
      } catch {
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }

    func readlink(_ request: FuseRequest, inode: UInt64) async {
      do {
        let target = try await backing.readlink(inode)
        _ = target.withCString { cairn_fuse_reply_readlink(request.pointer, $0) }
      } catch {
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }

    func mkdir(_ request: FuseRequest, parent: UInt64, name: String, mode: UInt32, umask: UInt32) async {
      await replyEntry(request) {
        try await self.stat(
          path: self.backing.mkdir(parent, name: name, mode: fuseMaskedMode(mode, umask: umask)))
      }
    }

    func unlink(_ request: FuseRequest, parent: UInt64, name: String) async {
      await replyEmpty(request) {
        try await self.backing.unlink(parent, name: name, keeping: .keepWhileUsed)
      }
    }

    func rmdir(_ request: FuseRequest, parent: UInt64, name: String) async {
      await replyEmpty(request) { try await self.backing.rmdir(parent, name: name) }
    }

    func symlink(_ request: FuseRequest, parent: UInt64, name: String, target: String) async {
      await replyEntry(request) {
        try await self.stat(path: self.backing.symlink(parent, name: name, target: target))
      }
    }

    func rename(
      _ request: FuseRequest, parent: UInt64, name: String,
      newParent: UInt64, newName: String
    ) async {
      await replyEmpty(request) {
        try await self.backing.rename(
          parent, name: name, toParent: newParent, name: newName, keeping: .keepWhileUsed)
      }
    }

    func open(_ request: FuseRequest, inode: UInt64, flags: Int32) async {
      do {
        if flags & O_TRUNC != 0 {
          try await backing.set(inode, size: 0, mode: nil, accessed: nil, modified: nil)
        }
        // Counted until `release`, truncated or not. If the answer never
        // reaches the kernel there is no release coming to balance it.
        try await backing.open(inode)
        if cairn_fuse_reply_open(request.pointer, 0) != 0 {
          await backing.release(inode)
        }
      } catch {
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }

    func read(_ request: FuseRequest, inode: UInt64, size: UInt64, offset: Int64) async {
      do {
        guard offset >= 0 else { throw ClientError("invalid offset") }
        let bytes = try await backing.read(inode, offset: UInt64(offset), size: UInt32(size))
        _ = bytes.withUnsafeBytes { buffer in
          cairn_fuse_reply_buf(request.pointer, buffer.baseAddress, buffer.count)
        }
      } catch {
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }

    func write(_ request: FuseRequest, inode: UInt64, data: Data, offset: Int64) async {
      do {
        guard offset >= 0 else { throw ClientError("invalid offset") }
        try await backing.write(inode, offset: UInt64(offset), data: data)
        cairn_fuse_reply_write(request.pointer, data.count)
      } catch {
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }

    /// `release`: one `open` (or `create`) ends.
    func release(_ request: FuseRequest, inode: UInt64) async {
      await backing.release(inode)
      cairn_fuse_reply_err(request.pointer, 0)
    }

    /// `forget`: the kernel dropped `lookups` lookup references. There is
    /// no reply to a forget; when this was the last use of a removed file,
    /// its orphan contents go now rather than at unmount.
    func forget(inode: UInt64, lookups: UInt64) async {
      await backing.releaseInode(inode, lookups: lookups)
    }

    /// A kernel batch of forgets, counted together: a large removal does
    /// not become one scheduling round trip per inode.
    func forget(batch: [(inode: UInt64, lookups: UInt64)]) async {
      await backing.releaseInodes(batch)
    }

    /// `flush`: `reply.ok()` — writes land eagerly; nothing is buffered.
    func flush(_ request: FuseRequest) {
      cairn_fuse_reply_err(request.pointer, 0)
    }

    /// `fsync`: `reply.ok()` — the backing folder's writes are already on
    /// the filesystem.
    func fsync(_ request: FuseRequest) {
      cairn_fuse_reply_err(request.pointer, 0)
    }

    func readdir(_ request: FuseRequest, inode: UInt64, size: UInt64, offset: Int64) async {
      // `cairn_fuse_dirents_reply` frees the stream on the success path;
      // the `catch` frees it when anything throws in between.
      let stream = cairn_fuse_dirents_new()
      do {
        let entries = try await backing.entries(ofInode: inode)
        let parent = try await backing.parentInode(ofInode: inode)
        guard offset >= 0 else { throw ClientError("invalid offset") }
        // `.` and `..` first, then the sorted listing — an entry's offset
        // is the next index, like fuser's reply.add(ino, i + 1, …).
        var all: [(inode: UInt64, name: String, stat: FileStat)] = []
        let path = try await backing.path(ofInode: inode)
        if let stat = try FileStat.lookup(backing.fullPath(path)) {
          all.append((inode, ".", stat))
        }
        let parentPath = try await backing.path(ofInode: parent)
        if let stat = try FileStat.lookup(backing.fullPath(parentPath)) {
          all.append((parent, "..", stat))
        }
        all.append(contentsOf: entries)
        var index = Int(offset)
        while index < all.count {
          let (entryInode, name, stat) = all[index]
          var attr = fuseStat(inode: entryInode, stat)
          guard
            name.withCString({
              cairn_fuse_dirents_add(
                stream, request.pointer, $0, &attr, UInt64(index + 1), Int(size))
            }) != 0
          else { break }
          index += 1
        }
        cairn_fuse_dirents_reply(stream, request.pointer)
      } catch {
        cairn_fuse_dirents_free(stream)
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }

    func create(
      _ request: FuseRequest, parent: UInt64, name: String, mode: UInt32, umask: UInt32,
      flags: Int32
    ) async {
      do {
        let path = try await backing.create(
          parent, name: name, mode: fuseMaskedMode(mode, umask: umask), exclusive: flags & O_EXCL != 0,
          truncate: flags & O_TRUNC != 0)
        var attr = try await self.stat(path: path)
        // A successful create is one kernel lookup reference, and the file
        // is open until its `release`. Both roll back when the answer never
        // reaches the kernel (an interrupted request).
        await backing.retainInode(attr.ino)
        do {
          try await backing.open(attr.ino)
        } catch {
          await backing.releaseInode(attr.ino, lookups: 1)
          throw error
        }
        if cairn_fuse_reply_create(request.pointer, &attr, fuseAttributeTimeout, 0) != 0 {
          await backing.release(attr.ino)
          await backing.releaseInode(attr.ino, lookups: 1)
        }
      } catch {
        cairn_fuse_reply_err(request.pointer, posixErrorCode(of: error))
      }
    }
  }

  // -- libfuse callbacks: C → Swift ----------------------------------------

  private func cairnFuseDriver(_ context: UnsafeMutableRawPointer?) -> FuseDriver? {
    guard let context else { return nil }
    return Unmanaged<FuseDriver>.fromOpaque(context).takeUnretainedValue()
  }

  /// Runs one filesystem operation on the request worker that received it,
  /// counted in the driver's in-flight operations from before the task
  /// exists until its reply is made. Spawning an unbounded task per request
  /// let thousands of writes queue behind the backing layer with their
  /// payload copies retained. The worker pool is the concurrency bound: a
  /// worker waits until its operation has replied, while teardown still
  /// joins the same count before destroying the session.
  private func dispatchFuseOperation(
    _ driver: FuseDriver, _ body: @escaping @Sendable () async -> Void
  ) {
    driver.inFlight.enter()
    let finished = DispatchSemaphore(value: 0)
    Task {
      defer {
        driver.inFlight.leave()
        finished.signal()
      }
      await body()
    }
    finished.wait()
  }

  private func fuseRequestInvalid(_ request: OpaquePointer?) {
    if let request { cairn_fuse_reply_err(request, EINVAL) }
  }

  private func cairnFuseLookup(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ parent: UInt64, _ name: UnsafePointer<CChar>?
  ) {
    guard let driver = cairnFuseDriver(context), let request, let name else {
      fuseRequestInvalid(request)
      return
    }
    let filename = String(cString: name)
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) { await driver.lookup(fuseRequest, parent: parent, name: filename) }
  }

  private func cairnFuseGetattr(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?, _ inode: UInt64
  ) {
    guard let driver = cairnFuseDriver(context), let request else {
      fuseRequestInvalid(request)
      return
    }
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) { await driver.getattr(fuseRequest, inode: inode) }
  }

  private func cairnFuseSetattr(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?, _ inode: UInt64,
    _ attr: UnsafePointer<cairn_fuse_setattr_t>?
  ) {
    guard let driver = cairnFuseDriver(context), let request, let attr else {
      fuseRequestInvalid(request)
      return
    }
    let attributes = attr.pointee
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) { await driver.setattr(fuseRequest, inode: inode, attr: attributes) }
  }

  private func cairnFuseReadlink(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?, _ inode: UInt64
  ) {
    guard let driver = cairnFuseDriver(context), let request else {
      fuseRequestInvalid(request)
      return
    }
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) { await driver.readlink(fuseRequest, inode: inode) }
  }

  private func cairnFuseMkdir(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ parent: UInt64, _ name: UnsafePointer<CChar>?, _ mode: UInt32, _ umask: UInt32
  ) {
    guard let driver = cairnFuseDriver(context), let request, let name else {
      fuseRequestInvalid(request)
      return
    }
    let filename = String(cString: name)
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) {
      await driver.mkdir(fuseRequest, parent: parent, name: filename, mode: mode, umask: umask)
    }
  }

  private func cairnFuseUnlink(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ parent: UInt64, _ name: UnsafePointer<CChar>?
  ) {
    guard let driver = cairnFuseDriver(context), let request, let name else {
      fuseRequestInvalid(request)
      return
    }
    let filename = String(cString: name)
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) { await driver.unlink(fuseRequest, parent: parent, name: filename) }
  }

  private func cairnFuseRmdir(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ parent: UInt64, _ name: UnsafePointer<CChar>?
  ) {
    guard let driver = cairnFuseDriver(context), let request, let name else {
      fuseRequestInvalid(request)
      return
    }
    let filename = String(cString: name)
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) { await driver.rmdir(fuseRequest, parent: parent, name: filename) }
  }

  private func cairnFuseSymlink(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ target: UnsafePointer<CChar>?, _ parent: UInt64, _ name: UnsafePointer<CChar>?
  ) {
    guard let driver = cairnFuseDriver(context), let request, let target, let name else {
      fuseRequestInvalid(request)
      return
    }
    let linkTarget = String(cString: target)
    let linkName = String(cString: name)
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) {
      await driver.symlink(fuseRequest, parent: parent, name: linkName, target: linkTarget)
    }
  }

  private func cairnFuseRename(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ parent: UInt64, _ name: UnsafePointer<CChar>?,
    _ newParent: UInt64, _ newName: UnsafePointer<CChar>?
  ) {
    guard let driver = cairnFuseDriver(context), let request, let name, let newName else {
      fuseRequestInvalid(request)
      return
    }
    let oldName = String(cString: name)
    let destination = String(cString: newName)
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) {
      await driver.rename(
        fuseRequest, parent: parent, name: oldName, newParent: newParent, newName: destination)
    }
  }

  private func cairnFuseOpen(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ inode: UInt64, _ flags: Int32
  ) {
    guard let driver = cairnFuseDriver(context), let request else {
      fuseRequestInvalid(request)
      return
    }
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) { await driver.open(fuseRequest, inode: inode, flags: flags) }
  }

  private func cairnFuseRead(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ inode: UInt64, _ size: UInt64, _ offset: Int64
  ) {
    guard let driver = cairnFuseDriver(context), let request else {
      fuseRequestInvalid(request)
      return
    }
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) {
      await driver.read(fuseRequest, inode: inode, size: size, offset: offset)
    }
  }

  private func cairnFuseWrite(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ inode: UInt64, _ data: UnsafePointer<UInt8>?, _ length: Int, _ offset: Int64
  ) {
    guard let driver = cairnFuseDriver(context), let request, let data else {
      fuseRequestInvalid(request)
      return
    }
    let bytes = Data(bytes: data, count: length)
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) {
      await driver.write(fuseRequest, inode: inode, data: bytes, offset: offset)
    }
  }

  private func cairnFuseRelease(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?, _ inode: UInt64
  ) {
    guard let driver = cairnFuseDriver(context), let request else {
      fuseRequestInvalid(request)
      return
    }
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) { await driver.release(fuseRequest, inode: inode) }
  }

  private func cairnFuseForget(
    _ context: UnsafeMutableRawPointer?, _ inode: UInt64, _ lookups: UInt64
  ) {
    guard let driver = cairnFuseDriver(context) else { return }
    // A forget has no request to answer, but it is still counted while its
    // bookkeeping runs: teardown then does not drop the driver beneath it.
    dispatchFuseOperation(driver) { await driver.forget(inode: inode, lookups: lookups) }
  }

  private func cairnFuseForgetMulti(
    _ context: UnsafeMutableRawPointer?, _ count: Int,
    _ forgets: UnsafePointer<cairn_fuse_forget_t>?
  ) {
    guard let driver = cairnFuseDriver(context), let forgets else { return }
    // The batch memory belongs to the request and ends with the callback;
    // copy it before the bookkeeping leaves this thread.
    let batch = UnsafeBufferPointer(start: forgets, count: count).map {
      (inode: $0.ino, lookups: $0.nlookup)
    }
    dispatchFuseOperation(driver) { await driver.forget(batch: batch) }
  }

  private func cairnFuseFlush(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?, _ inode: UInt64
  ) {
    guard let driver = cairnFuseDriver(context), let request else {
      fuseRequestInvalid(request)
      return
    }
    driver.flush(FuseRequest(request))
  }

  private func cairnFuseFsync(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ inode: UInt64, _ datasync: Int32
  ) {
    guard let driver = cairnFuseDriver(context), let request else {
      fuseRequestInvalid(request)
      return
    }
    driver.fsync(FuseRequest(request))
  }

  private func cairnFuseReaddir(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ inode: UInt64, _ size: UInt64, _ offset: Int64
  ) {
    guard let driver = cairnFuseDriver(context), let request else {
      fuseRequestInvalid(request)
      return
    }
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) {
      await driver.readdir(fuseRequest, inode: inode, size: size, offset: offset)
    }
  }

  private func cairnFuseCreate(
    _ context: UnsafeMutableRawPointer?, _ request: OpaquePointer?,
    _ parent: UInt64, _ name: UnsafePointer<CChar>?, _ mode: UInt32, _ umask: UInt32,
    _ flags: Int32
  ) {
    guard let driver = cairnFuseDriver(context), let request, let name else {
      fuseRequestInvalid(request)
      return
    }
    let filename = String(cString: name)
    let fuseRequest = FuseRequest(request)
    dispatchFuseOperation(driver) {
      await driver.create(
        fuseRequest, parent: parent, name: filename, mode: mode, umask: umask, flags: flags)
    }
  }

  // MARK: - the driver (`fuse.rs`'s platform)

  /// The Linux projection — `fuse.rs`'s `Connection` plus the
  /// `pub use backing::{...}` platform verbs the workspace engine drives.
  public struct FuseProjection: ProjectionDriver {
    public typealias Connection = FuseConnection

    /// `config.n_threads`.
    public static let workerThreads: Int32 = 8

    public let store: LocalStore
    private let shadow: BackingPlatform

    public init(store: LocalStore = LocalStore()) {
      self.store = store
      shadow = BackingPlatform(store: store)
    }

    /// `backing::register` (re-exported as `platform::register`).
    public func register(root: URL, id workspaceId: String) async throws -> URL? {
      try registerBacking(store: store, id: workspaceId)
    }

    /// `user_visible_root`: the mount sits on the requested folder.
    public func userVisibleRoot(root: URL, id workspaceId: String) async throws -> URL {
      root
    }

    /// `unregister`: a stale mount is lazily unmounted, then the backing
    /// folder's data moves back into `root`.
    public func unregister(root: URL, id workspaceId: String, files: URL?) async throws {
      await unmountStale(root)
      try releaseBacking(root: root, files: files)
    }

    /// `unmount_stale`: a workspace left mounted by a daemon that stopped.
    /// The unmount itself talks to the same kernel mount that may be
    /// wedged, so it is bounded: the daemon must never join the caller it
    /// is trying to free in an uninterruptible wait.
    func unmountStale(_ root: URL) async {
      do {
        _ = try await runBoundedProcess(
          "/usr/bin/fusermount3",
          ["-u", "-z", root.path(percentEncoded: false)],
          limit: .seconds(10))
      } catch {
        // Rust ignores the whole outcome; keep ignoring it, but not
        // silently — a stale mount that cannot be removed is worth a line.
        noteFailure(
          "unmount stale mount at \(root.path(percentEncoded: false))", error)
      }
    }

    /// `Connection::open`: unmount anything stale, create the mountpoint
    /// and serve the backing shadow over it.
    public func connect(workspace: Workspace) async throws -> FuseConnection {
      let state = await workspace.state()
      guard let files = state.filesURL else {
        throw ClientError("this workspace has no backing folder; mount it again")
      }
      await unmountStale(state.rootURL)
      do {
        try FileManager.default.createDirectory(at: state.rootURL, withIntermediateDirectories: true)
      } catch {
        throw ClientError("create \(state.root)", underlying: error)
      }
      let driver = FuseDriver(backing: Backing(workspace: workspace, files: files))
      return try FuseConnection.open(
        driver: driver, mountpoint: state.rootURL, threads: Self.workerThreads)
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

  /// `fuser::BackgroundSession` — the mount lives until the connection is
  /// released; releasing unmounts, joins the workers, then lets the
  /// `FuseDriver` go.
  public final class FuseConnection: ProjectionConnection {
    private let sessionAddress: UInt
    private let contextAddress: UInt

    private init(session: OpaquePointer, context: UnsafeMutableRawPointer) {
      sessionAddress = UInt(bitPattern: session)
      contextAddress = UInt(bitPattern: context)
    }

    static func open(driver: FuseDriver, mountpoint: URL, threads: Int32) throws
      -> FuseConnection
    {
      var operations = cairn_fuse_ops()
      operations.lookup = cairnFuseLookup
      operations.getattr = cairnFuseGetattr
      operations.setattr = cairnFuseSetattr
      operations.readlink = cairnFuseReadlink
      operations.mkdir = cairnFuseMkdir
      operations.unlink = cairnFuseUnlink
      operations.rmdir = cairnFuseRmdir
      operations.symlink = cairnFuseSymlink
      operations.rename = cairnFuseRename
      operations.open = cairnFuseOpen
      operations.read = cairnFuseRead
      operations.write = cairnFuseWrite
      operations.flush = cairnFuseFlush
      operations.fsync = cairnFuseFsync
      operations.readdir = cairnFuseReaddir
      operations.create = cairnFuseCreate
      operations.release = cairnFuseRelease
      operations.forget = cairnFuseForget
      operations.forget_multi = cairnFuseForgetMulti
      let context = Unmanaged.passRetained(driver).toOpaque()
      let path = mountpoint.path(percentEncoded: false)
      guard
        let session = path.withCString({
          cairn_fuse_mount(&operations, context, $0, threads)
        })
      else {
        Unmanaged<FuseDriver>.fromOpaque(context).release()
        throw ClientError(
          "mount \(path) (is fuse3 installed?)")
      }
      return FuseConnection(session: session, context: context)
    }

    deinit {
      precondition(sessionAddress != 0 && contextAddress != 0)
      let sessionAddress = self.sessionAddress
      let contextAddress = self.contextAddress
      // Joining the workers waits on the kernel mount being removed. That
      // wait can outlive every cancellation when the mount is already
      // wedged, so it must never happen on the thread releasing the
      // connection (often Swift's cooperative executor). The teardown
      // finishes on its own thread instead; only after every worker is
      // joined does the driver go, so no callback can use it late. A mount
      // wedged strongly enough to keep even this thread costs one thread,
      // never the daemon or the caller asking it to unmount.
      Thread.detachNewThread {
        guard
          let session = OpaquePointer(bitPattern: sessionAddress),
          let context = UnsafeMutableRawPointer(bitPattern: contextAddress)
        else { return }
        let driver = Unmanaged<FuseDriver>.fromOpaque(context)
        // Shutdown stops new requests first; the ones dispatched already
        // answer within their bounds, and the session must outlive every
        // one of their replies — a reply through a destroyed session
        // writes through freed memory.
        cairn_fuse_shutdown(session)
        let fuseDriver = driver.takeUnretainedValue()
        fuseDriver.inFlight.waitUntilEmpty()
        cairn_fuse_destroy(session)
        // Unmount drops every lookup the kernel never sent a forget for.
        // Only here, after the session and every lazy-unmounted use are
        // over, may those orphaned contents go; clearing them when a new
        // mount appears could take them from a lazy-unmounted client still
        // reading through the old one.
        do {
          try fuseDriver.backing.clearOrphans()
        } catch {
          noteFailure("clear orphans after unmounting the volume", error)
        }
        driver.release()
      }
    }
  }

#endif
