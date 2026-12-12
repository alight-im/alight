import TarwinFsWire
import TarwinReadOnlyFS

/// A synchronous 9P2000/9P2000.L server exporting one `WritableVolume`.
///
/// This is the server half of Tarwin's network-filesystem surface: a hosting
/// user-space process owns endpoint acceptance, authentication, encryption
/// and cancellation, then hands this object one connected ordered exact-byte
/// transport. The server never sees a Tarwin path, process identity,
/// capability handle or ambient credential. Its fid table is the only
/// protocol state; every namespace and data operation is performed through
/// the volume interface, so the backing server keeps ownership of truthful
/// durability, link, xattr and rename semantics.
///
/// The implementation speaks base 9P2000 and the Linux/QEMU 9P2000.L
/// dialect. Fids follow the protocol's state rules exactly: walked fids are
/// unopened, create consumes the parent fid into the new open object, clunk
/// is idempotent only because a second use is a bad fid, and base `Tremove`
/// clunks its fid even when removal fails. Object identity is the
/// volume-local node number. Version numbers are server-local mutation
/// generations; because this server owns the volume protocol surface, every
/// mutation it can observe advances them. Directory byte streams are cached
/// by namespace generation so a large directory does not cost a full scan
/// for every positioned read.
///
/// The server is deliberately synchronous, matching `NinePClient` and the
/// writable-volume implementations beneath it. Transport loss or malformed
/// framing terminates the connection; it is never resynchronised by
/// guessing. An operation failure is a protocol error reply, while a medium
/// failure remains the backing volume's failure state. `serve()` is the
/// whole connection loop for a composition that dedicates a worker to the
/// client; `serveOnce()` is exposed for polling compositions that own their
/// scheduler.
public final class NinePServer<V: WritableVolume> {
  public enum Failure: Error, Equatable {
    case transportLost
    case malformed
  }

  /// A Linux-dialect errno that has no distinct representation in the
  /// backing volume's A.5 status set. 9P2000.L xattr operations use this
  /// for ENODATA rather than flattening it to ENOENT on the wire.
  private struct LinuxErrno: Error {
    var value: UInt32
  }

  private enum Dialect {
    case base, linux
  }

  private enum FidUse {
    case object
    case xattrRead(name: [UInt8], bytes: [UInt8])
    case xattrWrite(name: [UInt8], size: UInt64, flags: UInt32, bytes: [UInt8], covered: Set<Int>)
  }

  /// One component of the export-local path by which a fid reached its
  /// object. 9P fids are object capabilities, while mutation operations in
  /// both dialects act on directory entries. The server must therefore
  /// remember the exact entry lineage instead of reconstructing authority
  /// from a path string or whichever hard link happened to be seen first.
  /// Keeping the whole chain also makes `..` a fid-relative namespace walk
  /// without ever exposing a parent outside the attached export root.
  private struct FidLink {
    var node: UInt64
    var parent: UInt64
    var name: [UInt8]
  }

  private struct Fid {
    var links: [FidLink]
    var opened = false
    var writable = false
    var append = false
    var use = FidUse.object

    var node: UInt64 { links.last?.node ?? 0 }
    var parent: UInt64 { links.last?.parent ?? 0 }
    var name: [UInt8] { links.last?.name ?? [] }
  }

  private struct DirectoryImage {
    var generation: UInt64
    var bytes: [UInt8]
    /// Byte position of each logical entry, plus one final end position.
    /// Linux readdir cookies index this array; base 9P directory reads use
    /// the byte positions themselves and may begin only at a boundary.
    var entryOffsets: [Int]
  }

  private let volume: V
  private let transport: NinePByteTransport
  private var dialect = Dialect.base
  private var maximumMessageBytes: Int
  private var fids: [UInt32: Fid] = [:]
  private var versions: [UInt64: UInt32] = [:]
  private var namespaceGeneration: UInt64 = 1
  private var directories: [UInt64: DirectoryImage] = [:]
  private var directoryOrder: [UInt64] = []
  private var ended = false

  /// Creates a server not yet attached to a client root. `volume` must be
  /// exclusively owned by this network server for the connection's life:
  /// qid versions and directory caches are exact under that ownership, as a
  /// network filesystem's coherence contract requires.
  public init(volume: V, transport: NinePByteTransport, maximumMessageBytes: Int = 64 * 1024) {
    self.volume = volume
    self.transport = transport
    self.maximumMessageBytes = max(64, min(maximumMessageBytes, 64 * 1024))
  }

  /// Serve requests until EOF, malformed framing or transport failure.
  /// EOF is indistinguishable from truncation in an exact-count protocol and
  /// is therefore a terminal failure rather than a clean unmount.
  public func serve() throws {
    while true { try serveOnce() }
  }

  /// Serve exactly one request frame. This synchronous form intentionally
  /// does not implement concurrent tag cancellation: no second request is
  /// read while one is being served, so `Tflush` has no operation to race.
  public func serveOnce() throws {
    guard !ended else { throw Failure.transportLost }
    guard let lengthBytes = transport.readAll(4) else {
      ended = true
      throw Failure.transportLost
    }
    let length = Int(NinePWire.readU32(lengthBytes, 0))
    guard length >= 7, length <= maximumMessageBytes else {
      ended = true
      throw Failure.malformed
    }
    guard let rest = transport.readAll(length - 4) else {
      ended = true
      throw Failure.transportLost
    }
    let frame = lengthBytes + rest
    let type: NinePMessageType
    let tag: UInt16
    let payload: [UInt8]
    do {
      (type, tag, payload) = try NinePWire.frameTypeTagPayload(frame)
    } catch {
      ended = true
      throw Failure.malformed
    }

    let replyType: NinePMessageType
    let replyPayload: [UInt8]
    do {
      (replyType, replyPayload) = try operation(type, payload: payload)
    } catch let failure as LinuxErrno {
      if dialect == .linux {
        (replyType, replyPayload) = (.rLError, NinePWire.u32(failure.value))
      } else {
        (replyType, replyPayload) = errorReply(.notFound)
      }
    } catch let failure as FsFailure {
      (replyType, replyPayload) = errorReply(failure.status)
    } catch {
      (replyType, replyPayload) = errorReply(.io)
    }
    guard let encoded = try? NinePWire.frame(replyType, tag: tag, payload: replyPayload),
      transport.writeAll(encoded)
    else {
      ended = true
      throw Failure.transportLost
    }
  }

  private func errorReply(_ status: FsStatus) -> (NinePMessageType, [UInt8]) {
    if dialect == .linux {
      let errno: UInt32
      switch status {
      case .notFound: errno = NinePL.enoent
      case .denied, .readOnly: errno = NinePL.eperm
      case .invalid: errno = NinePL.einval
      case .noSpace: errno = NinePL.enospc
      case .unsupported: errno = NinePL.enotsup
      case .exists: errno = NinePL.eexist
      case .notDirectory: errno = NinePL.enotdir
      case .notEmpty: errno = NinePL.enotempty
      case .ok, .io, .busy: errno = NinePL.eio
      }
      return (.rLError, NinePWire.u32(errno))
    }
    let text: [UInt8]
    switch status {
    case .ok: text = Array("io error".utf8)
    case .notFound: text = Array("not found".utf8)
    case .denied: text = Array("permission denied".utf8)
    case .invalid: text = Array("invalid argument".utf8)
    case .io: text = Array("io error".utf8)
    case .noSpace: text = Array("no space".utf8)
    case .unsupported: text = Array("unsupported".utf8)
    case .busy: text = Array("busy".utf8)
    case .exists: text = Array("file exists".utf8)
    case .notDirectory: text = Array("not a directory".utf8)
    case .notEmpty: text = Array("not empty".utf8)
    case .readOnly: text = Array("read only".utf8)
    }
    return (.rError, (try? NinePWire.string(text)) ?? [0, 0])
  }

  private static func syntacticName(_ name: [UInt8]) -> Bool {
    !name.isEmpty && name.count <= 255 && !name.contains(0) && !name.contains(47)
  }

  private static func validName(_ name: [UInt8]) -> Bool {
    syntacticName(name) && name != [46] && name != [46, 46]
  }

  /// Linux xattr names are nonempty NUL-free names bounded by the host
  /// protocol ceiling. The A.5 backing may store arbitrary bytes, but this
  /// server must not invent a wire meaning for names Linux cannot name.
  private static func validXattrName(_ name: [UInt8]) -> Bool {
    !name.isEmpty && name.count <= 255 && !name.contains(0)
  }

  /// Walk components use the protocol's dot and dot-dot names. They remain
  /// namespace bytes rather than creation names: `.` is the current
  /// directory and `..` is its remembered parent, never a lookup key in the
  /// backing volume.
  private static func validWalkName(_ name: [UInt8]) -> Bool {
    syntacticName(name)
  }

  private func string(_ bytes: [UInt8], at: Int) throws -> ([UInt8], Int) {
    guard bytes.count - at >= 2 else { throw FsFailure(.invalid) }
    let count = Int(NinePWire.readU16(bytes, at))
    guard bytes.count - at - 2 >= count else { throw FsFailure(.invalid) }
    return (Array(bytes[(at + 2)..<(at + 2 + count)]), at + 2 + count)
  }

  private func fid(_ number: UInt32, opened: Bool? = nil) throws -> Fid {
    guard let fid = fids[number], case .object = fid.use else { throw FsFailure(.io) }
    if let opened, fid.opened != opened { throw FsFailure(.io) }
    return fid
  }

  private func entry(_ node: UInt64) throws -> FsEntry { try volume.attributes(node) }

  private func qid(_ node: UInt64, type: FsNodeType) -> NinePQid {
    let kind: UInt8 = type == .directory ? 0x80 : type == .symlink ? NinePL.qidSymlink : 0
    return NinePQid(type: kind, version: versions[node] ?? 0, path: node)
  }

  private func mutate(_ node: UInt64) {
    namespaceGeneration &+= 1
    versions[node] = (versions[node] ?? 0) &+ 1
  }

  private func stat(_ node: UInt64, name: [UInt8]? = nil) throws -> NinePStat {
    let entry = try self.entry(node)
    let mode: UInt32
    switch entry.type {
    case .directory: mode = NineP.dmDir | 0o755
    case .file: mode = 0o644
    case .symlink: mode = NineP.dmSymlink | 0o777
    }
    return NinePStat(
      qid: qid(node, type: entry.type), mode: mode, length: entry.type == .directory ? 0 : entry.size,
      name: name ?? entry.name, uid: [48], gid: [48], muid: [48])
  }

  private func linuxMode(_ type: FsNodeType) -> UInt32 {
    switch type {
    case .directory: return NinePL.typeDirectory | 0o755
    case .file: return NinePL.typeRegular | 0o644
    case .symlink: return NinePL.typeSymlink | 0o777
    }
  }

  private func directoryImage(_ node: UInt64) throws -> DirectoryImage {
    if let cached = directories[node], cached.generation == namespaceGeneration {
      return cached
    }
    var bytes: [UInt8] = []
    var entryOffsets: [Int] = []
    var index = UInt64(0)
    while let child = try volume.entry(parent: node, index: index) {
      entryOffsets.append(bytes.count)
      if dialect == .linux {
        var record = NinePWire.qid(qid(child.id, type: child.type)) + NinePWire.u64(index + 1)
        record.append(child.type == .directory ? 4 : child.type == .symlink ? 10 : 8)
        record += try NinePWire.string(child.name)
        bytes += record
      } else {
        bytes += try NinePWire.stat(stat(child.id, name: child.name))
      }
      index += 1
    }
    entryOffsets.append(bytes.count)
    let image = DirectoryImage(
      generation: namespaceGeneration, bytes: bytes, entryOffsets: entryOffsets)
    if directories[node] == nil {
      directoryOrder.append(node)
      if directoryOrder.count > 32, let old = directoryOrder.first {
        directoryOrder.removeFirst()
        directories[old] = nil
      }
    }
    directories[node] = image
    return image
  }

  /// Returns only whole directory records. Base 9P positions are byte
  /// boundaries in the directory byte stream. Linux positions are the
  /// opaque logical cookies placed in each prior record, zero at the start.
  private func directoryFragment(
    _ image: DirectoryImage, offset: UInt64, count: Int, linuxCookies: Bool
  ) throws -> [UInt8] {
    let startEntry: Int
    if linuxCookies {
      guard offset <= UInt64(image.entryOffsets.count - 1) else { return [] }
      startEntry = Int(offset)
    } else {
      guard offset <= UInt64(image.bytes.count),
        let boundary = image.entryOffsets.firstIndex(of: Int(offset))
      else { throw FsFailure(.invalid) }
      startEntry = boundary
    }
    let start = image.entryOffsets[startEntry]
    var end = start
    for index in startEntry..<(image.entryOffsets.count - 1) {
      let next = image.entryOffsets[index + 1]
      guard next - start <= count else { break }
      end = next
    }
    return Array(image.bytes[start..<end])
  }

  private func open(
    _ number: UInt32, writeMode: UInt8, truncate: Bool, append: Bool = false,
    requireDirectory: Bool = false
  ) throws -> (NinePQid, UInt32) {
    var state = try fid(number, opened: false)
    let entry = try self.entry(state.node)
    guard entry.type != .symlink else { throw FsFailure(.invalid) }
    if requireDirectory, entry.type != .directory { throw LinuxErrno(value: NinePL.enotdir) }
    if entry.type == .directory {
      guard writeMode == NineP.oRead, !truncate else { throw FsFailure(.invalid) }
    } else if truncate {
      try volume.resize(state.node, to: 0)
      mutate(state.node)
    }
    state.opened = true
    state.writable = writeMode == NineP.oWrite || writeMode == NineP.oReadWrite
    state.append = append
    fids[number] = state
    return (qid(state.node, type: entry.type), 8192)
  }

  private func create(
    _ number: UInt32, parent: Fid, name: [UInt8], directory: Bool, openedMode: UInt8?,
    append: Bool = false
  ) throws -> (NinePQid, UInt32) {
    guard parent.opened == false else { throw FsFailure(.io) }
    guard Self.validName(name) else { throw FsFailure(.invalid) }
    let node = try volume.create(parent: parent.node, name: name, directory: directory)
    mutate(node)
    mutate(parent.node)
    let writable = openedMode.map { $0 == NineP.oWrite || $0 == NineP.oReadWrite } ?? false
    var links = parent.links
    links.append(FidLink(node: node, parent: parent.node, name: name))
    fids[number] = Fid(
      links: links, opened: openedMode != nil,
      writable: writable, append: append)
    return (qid(node, type: directory ? .directory : .file), 8192)
  }

  private func updateMoved(oldParent: UInt64, oldName: [UInt8], parent: UInt64, name: [UInt8]) {
    for (number, var state) in fids {
      var changed = false
      for index in state.links.indices
      where state.links[index].parent == oldParent && state.links[index].name == oldName {
        state.links[index].parent = parent
        state.links[index].name = name
        changed = true
      }
      if changed { fids[number] = state }
    }
  }

  /// Resolve the exact entry a fid still names and prove that it is the
  /// same object the fid reached. This is the stale-fid rule: unlinking or
  /// replacing a name must never turn an old fid into authority over the
  /// different object later created at that name, while an unlinked object
  /// remains usable through the fid's object operations.
  private func exactEntry(_ state: Fid) throws {
    guard state.parent != 0, !state.name.isEmpty else { throw FsFailure(.denied) }
    guard let current = try? volume.lookup(parent: state.parent, name: state.name),
      current == state.node
    else { throw FsFailure(.notFound) }
  }

  private func removeExact(_ state: Fid) throws {
    try exactEntry(state)
    try volume.remove(parent: state.parent, name: state.name)
    mutate(state.parent)
    mutate(state.node)
  }

  private func operation(_ type: NinePMessageType, payload: [UInt8]) throws
    -> (NinePMessageType, [UInt8])
  {
    switch type {
    case .tVersion:
      guard payload.count >= 6, fids.isEmpty else { throw FsFailure(.invalid) }
      let offered = Int(NinePWire.readU32(payload, 0))
      let (version, end) = try string(payload, at: 4)
      guard end == payload.count, offered >= 64 else { throw FsFailure(.invalid) }
      maximumMessageBytes = min(maximumMessageBytes, offered)
      if version == Array(NineP.linuxVersion.utf8) {
        dialect = .linux
      } else if version == Array(NineP.version.utf8) {
        dialect = .base
      } else {
        return (.rVersion, NinePWire.u32(UInt32(maximumMessageBytes)) + (try NinePWire.string(Array("unknown".utf8))))
      }
      return (.rVersion, NinePWire.u32(UInt32(maximumMessageBytes)) + (try NinePWire.string(version)))

    case .tAttach:
      guard payload.count >= 8 else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      // Both dialects carry fid, authentication fid, user and tree. Linux
      // then ends with the numeric user; keeping those dialect shapes
      // distinct is wire interoperability, not a representational preference.
      let (_, afterUser) = try string(payload, at: 8)
      let (tree, afterTree) = try string(payload, at: afterUser)
      let exact = dialect == .linux ? afterTree + 4 : afterTree
      guard exact == payload.count, tree.isEmpty || tree == [47], fids[number] == nil,
        fids.count < 4096
      else {
        throw FsFailure(.invalid)
      }
      if NinePWire.readU32(payload, 4) != NineP.noFid {
        // This server has no authentication protocol implementation. It must
        // not silently ignore a client's request for one and then present the
        // resulting fid as authenticated authority.
        throw FsFailure(.unsupported)
      }
      fids[number] = Fid(links: [FidLink(node: 1, parent: 0, name: [])])
      return (.rAttach, NinePWire.qid(qid(1, type: .directory)))

    case .tWalk:
      guard payload.count >= 10 else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      let newNumber = NinePWire.readU32(payload, 4)
      let count = Int(NinePWire.readU16(payload, 8))
      guard count <= 16, fids[newNumber] == nil, fids.count < 4096 else {
        throw FsFailure(.invalid)
      }
      var state = try fid(number, opened: false)
      var at = 10
      var names: [[UInt8]] = []
      for _ in 0..<count {
        let (name, next) = try string(payload, at: at)
        at = next
        guard Self.validWalkName(name) else { throw FsFailure(.invalid) }
        names.append(name)
      }
      guard at == payload.count else { throw FsFailure(.invalid) }
      var qids: [NinePQid] = []
      var complete = true
      var walkFailure = FsStatus.notFound
      for name in names {
        let parentEntry = try self.entry(state.node)
        if parentEntry.type != .directory {
          complete = false
          walkFailure = .notDirectory
          break
        }
        let child: UInt64
        if name == [46] {
          child = state.node
        } else if name == [46, 46] {
          // The export root is also the filesystem root for this protocol
          // connection, so its dot-dot is itself. Inside the export, use the
          // fid's exact ancestry rather than trusting a reversible path
          // string or searching a parent pointer the volume does not expose.
          if state.links.count > 1 { state.links.removeLast() }
          child = state.node
        } else {
          guard let found = try? volume.lookup(parent: state.node, name: name) else {
            complete = false
            walkFailure = .notFound
            break
          }
          child = found
          state.links.append(FidLink(node: child, parent: state.node, name: name))
        }
        let childEntry = try self.entry(child)
        qids.append(qid(child, type: childEntry.type))
      }
      // The protocol distinguishes a first-component failure (an error)
      // from a partial multi-component walk (the qids reached). In neither
      // partial case is the destination fid allocated.
      if !complete, qids.isEmpty { throw FsFailure(walkFailure) }
      if complete { fids[newNumber] = state }
      return (.rWalk, NinePWire.u16(UInt16(qids.count)) + qids.flatMap { NinePWire.qid($0) })

    case .tOpen:
      guard payload.count == 5 else { throw FsFailure(.invalid) }
      let mode = payload[4]
      guard mode & ~(NineP.oTrunc | 3) == 0, mode & 3 != 3 else { throw FsFailure(.invalid) }
      let (qid, unit) = try open(
        NinePWire.readU32(payload, 0), writeMode: mode & 3, truncate: mode & NineP.oTrunc != 0)
      return (.rOpen, NinePWire.qid(qid) + NinePWire.u32(unit))

    case .tLOpen:
      guard payload.count == 8, dialect == .linux else { throw FsFailure(.invalid) }
      let flags = NinePWire.readU32(payload, 4)
      let access = UInt8(truncatingIfNeeded: flags & 3)
      guard access != 3 else { throw FsFailure(.invalid) }
      let (qid, unit) = try open(
        NinePWire.readU32(payload, 0), writeMode: access,
        truncate: flags & NinePL.openTruncate != 0, append: flags & NinePL.openAppend != 0,
        requireDirectory: flags & NinePL.openDirectory != 0)
      return (.rLOpen, NinePWire.qid(qid) + NinePWire.u32(unit))

    case .tCreate:
      guard payload.count >= 11 else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      let parent = try fid(number, opened: false)
      let (name, afterName) = try string(payload, at: 4)
      guard payload.count == afterName + 5 else { throw FsFailure(.invalid) }
      let permissions = NinePWire.readU32(payload, afterName)
      let mode = payload[afterName + 4]
      guard mode & ~(NineP.oTrunc | 3) == 0, mode & 3 != 3,
        permissions & ~(NineP.dmDir | 0o777) == 0
      else { throw FsFailure(.invalid) }
      let (qid, unit) = try create(
        number, parent: parent, name: name, directory: permissions & NineP.dmDir != 0,
        openedMode: mode & 3)
      return (.rCreate, NinePWire.qid(qid) + NinePWire.u32(unit))

    case .tLCreate:
      guard payload.count >= 10, dialect == .linux else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      let parent = try fid(number, opened: false)
      let (name, afterName) = try string(payload, at: 4)
      guard payload.count == afterName + 12, Self.validName(name) else { throw FsFailure(.invalid) }
      let flags = NinePWire.readU32(payload, afterName)
      let access = UInt8(truncatingIfNeeded: flags & 3)
      guard access != 3 else { throw FsFailure(.invalid) }

      // Linux lcreate is open-or-create authority, not exclusively a create:
      // QEMU forwards the wire flags to host open with O_CREAT. An existing
      // regular file is opened unless O_EXCL was supplied; O_TRUNC then
      // applies to that existing object. A created object remains behind even
      // when O_DIRECTORY makes the open itself fail ENOTDIR, exactly as the
      // host syscall does. Unknown extension bits carry no host meaning in
      // QEMU's dotl mapping and are intentionally ignored here.
      let node: UInt64
      let created: Bool
      do {
        node = try volume.create(parent: parent.node, name: name, directory: false)
        created = true
        mutate(node)
        mutate(parent.node)
      } catch let failure as FsFailure {
        guard failure.status == .exists else { throw failure }
        guard flags & NinePL.openExclusive == 0 else { throw failure }
        node = try volume.lookup(parent: parent.node, name: name)
        created = false
      }
      let entry = try self.entry(node)
      if entry.type == .directory { throw LinuxErrno(value: NinePL.eisdir) }
      guard entry.type == .file else { throw FsFailure(.invalid) }
      if flags & NinePL.openDirectory != 0 { throw LinuxErrno(value: NinePL.enotdir) }

      let original = fids[number]
      var links = parent.links
      links.append(FidLink(node: node, parent: parent.node, name: name))
      fids[number] = Fid(links: links)
      do {
        let (qid, unit) = try open(
          number, writeMode: access,
          truncate: !created && flags & NinePL.openTruncate != 0,
          append: flags & NinePL.openAppend != 0)
        return (.rLCreate, NinePWire.qid(qid) + NinePWire.u32(unit))
      } catch {
        if let original { fids[number] = original } else { fids.removeValue(forKey: number) }
        throw error
      }

    case .tMkdir:
      guard payload.count >= 10, dialect == .linux else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      let parent = try fid(number, opened: false)
      let (name, afterName) = try string(payload, at: 4)
      guard payload.count == afterName + 8, Self.validName(name) else {
        throw FsFailure(.invalid)
      }
      let node = try volume.create(parent: parent.node, name: name, directory: true)
      mutate(node)
      mutate(parent.node)
      return (.rMkdir, NinePWire.qid(qid(node, type: .directory)))

    case .tSymlink:
      guard payload.count >= 10, dialect == .linux else { throw FsFailure(.invalid) }
      let parent = try fid(NinePWire.readU32(payload, 0), opened: false)
      let (name, afterName) = try string(payload, at: 4)
      let (target, afterTarget) = try string(payload, at: afterName)
      guard payload.count == afterTarget + 4, Self.validName(name) else { throw FsFailure(.invalid) }
      let node = try volume.symbolicLink(parent: parent.node, name: name, target: target)
      mutate(node)
      mutate(parent.node)
      return (.rSymlink, NinePWire.qid(qid(node, type: .symlink)))

    case .tMknod:
      guard payload.count >= 10, dialect == .linux else { throw FsFailure(.invalid) }
      let parent = try fid(NinePWire.readU32(payload, 0), opened: false)
      let (name, afterName) = try string(payload, at: 4)
      guard payload.count == afterName + 16, Self.validName(name) else { throw FsFailure(.invalid) }
      let mode = NinePWire.readU32(payload, afterName)
      // A.5 has regular files, directories and symlinks but no device,
      // socket or FIFO node representation. A regular-file mknod is exact;
      // other host node types are unsupported rather than silently becoming
      // files. Missing type bits are malformed input rather than a feature.
      switch mode & NinePL.typeMask {
      case NinePL.typeRegular: break
      case 0: throw FsFailure(.invalid)
      default: throw FsFailure(.unsupported)
      }
      let node = try volume.create(parent: parent.node, name: name, directory: false)
      mutate(node)
      mutate(parent.node)
      return (.rMknod, NinePWire.qid(qid(node, type: .file)))

    case .tReadlink:
      guard payload.count == 4, dialect == .linux else { throw FsFailure(.invalid) }
      let state = try fid(NinePWire.readU32(payload, 0), opened: false)
      let target = try volume.readLink(state.node)
      return (.rReadlink, try NinePWire.string(target))

    case .tLink:
      guard payload.count >= 10, dialect == .linux else { throw FsFailure(.invalid) }
      let directory = try fid(NinePWire.readU32(payload, 0), opened: false)
      let target = try fid(NinePWire.readU32(payload, 4))
      let (name, end) = try string(payload, at: 8)
      guard end == payload.count, Self.validName(name) else { throw FsFailure(.invalid) }
      try volume.link(target.node, into: directory.node, name: name)
      mutate(target.node)
      mutate(directory.node)
      return (.rLink, [])

    case .tRead:
      guard payload.count == 16 else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      let offset = NinePWire.readU64(payload, 4)
      let count = Int(NinePWire.readU32(payload, 12))
      guard count <= maximumMessageBytes - 11 else { throw FsFailure(.invalid) }
      guard let state = fids[number] else { throw FsFailure(.io) }
      let bytes: [UInt8]
      switch state.use {
      case .xattrRead(_, let value):
        bytes = offset <= UInt64(value.count) ? Array(value.dropFirst(Int(offset)).prefix(count)) : []
      case .xattrWrite:
        throw FsFailure(.invalid)
      case .object:
        guard state.opened else { throw FsFailure(.io) }
        let entry = try self.entry(state.node)
        if entry.type == .directory {
          guard dialect == .base else { throw FsFailure(.invalid) }
          let image = try directoryImage(state.node)
          bytes = try directoryFragment(image, offset: offset, count: count, linuxCookies: false)
        } else {
          guard entry.type == .file else { throw FsFailure(.invalid) }
          bytes = try volume.read(state.node, offset: offset, count: count)
        }
      }
      return (.rRead, NinePWire.u32(UInt32(bytes.count)) + bytes)

    case .tReaddir:
      guard payload.count == 16, dialect == .linux else { throw FsFailure(.invalid) }
      let state = try fid(NinePWire.readU32(payload, 0), opened: true)
      let entry = try self.entry(state.node)
      guard entry.type == .directory else { throw FsFailure(.notDirectory) }
      let image = try directoryImage(state.node)
      let offset = NinePWire.readU64(payload, 4)
      let count = Int(NinePWire.readU32(payload, 12))
      let bytes = try directoryFragment(image, offset: offset, count: count, linuxCookies: true)
      return (.rReaddir, NinePWire.u32(UInt32(bytes.count)) + bytes)

    case .tWrite:
      guard payload.count >= 16 else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      let offset = NinePWire.readU64(payload, 4)
      let count = Int(NinePWire.readU32(payload, 12))
      guard payload.count == 16 + count else { throw FsFailure(.invalid) }
      guard var state = fids[number] else { throw FsFailure(.io) }
      let bytes = Array(payload[16...])
      let written: Int
      switch state.use {
      case .xattrWrite(let name, let size, let flags, var existing, var covered):
        // The staged fid is a bounded byte array, not an append-only pipe:
        // ordinary positioned writes may arrive out of order; skipped holes
        // are zero-filled in the staging buffer but are not supplied bytes.
        // Writes inside the array but crossing its end are truncated exactly
        // as QEMU's xattr write does; only an offset wholly beyond the end
        // is ENOSPC. Track exact byte coverage rather than a write count so
        // overlapping writes cannot make unsent bytes look supplied.
        guard offset <= size else { throw FsFailure(.noSpace) }
        let start = Int(offset)
        let accepted = min(count, Int(size - offset))
        let end = start + accepted
        if existing.count < end {
          existing += [UInt8](repeating: 0, count: end - existing.count)
        }
        existing.replaceSubrange(start..<end, with: bytes[..<accepted])
        for index in start..<end { covered.insert(index) }
        state.use = .xattrWrite(
          name: name, size: size, flags: flags, bytes: existing, covered: covered)
        fids[number] = state
        written = accepted
      case .xattrRead:
        throw FsFailure(.invalid)
      case .object:
        guard state.opened, state.writable else { throw FsFailure(.denied) }
        let entry = try self.entry(state.node)
        guard entry.type == .file else { throw FsFailure(.invalid) }
        let position = state.append ? UInt64.max : offset
        guard try volume.write(state.node, offset: position, bytes: bytes) == count else {
          throw FsFailure(.noSpace)
        }
        mutate(state.node)
        written = count
      }
      return (.rWrite, NinePWire.u32(UInt32(written)))

    case .tClunk:
      guard payload.count == 4 else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      guard let state = fids.removeValue(forKey: number) else { throw FsFailure(.io) }
      if case .xattrWrite(let name, let size, let flags, let bytes, let covered) = state.use {
        // Linux xattrcreate staging commits only when exactly the declared
        // byte positions were covered before clunk. A short stream is invalid
        // rather than a silently discarded transaction because the client uses the
        // clunk reply as the operation result. A declared length of zero is
        // removexattr: the wire has no value-present bit, so an empty-value
        // set cannot be represented through 9P2000.L.
        guard UInt64(covered.count) == size else { throw FsFailure(.invalid) }
        if size == 0 {
          do {
            try volume.removeXattr(state.node, name: name)
          } catch let failure as FsFailure {
            if failure.status == .notFound { throw LinuxErrno(value: NinePL.enodata) }
            throw failure
          }
        } else {
          // XATTR_CREATE/XATTR_REPLACE are exact existence authority. The
          // server is synchronous and owns the backing volume exclusively,
          // so this proof cannot race another network operation.
          let exists: Bool
          do {
            _ = try volume.getXattr(state.node, name: name)
            exists = true
          } catch let failure as FsFailure {
            guard failure.status == .notFound else { throw failure }
            exists = false
          }
          if flags & NinePL.xattrCreateOnly != 0, exists { throw FsFailure(.exists) }
          if flags & NinePL.xattrReplaceOnly != 0, !exists {
            throw LinuxErrno(value: NinePL.enodata)
          }
          try volume.setXattr(state.node, name: name, value: bytes)
        }
        mutate(state.node)
      }
      return (.rClunk, [])

    case .tRemove:
      guard payload.count == 4 else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      guard let state = fids.removeValue(forKey: number) else { throw FsFailure(.io) }
      try removeExact(state)
      return (.rRemove, [])

    case .tUnlinkat:
      guard payload.count >= 10, dialect == .linux else { throw FsFailure(.invalid) }
      let parent = try fid(NinePWire.readU32(payload, 0))
      let (name, afterName) = try string(payload, at: 4)
      guard payload.count == afterName + 4, Self.validName(name) else { throw FsFailure(.invalid) }
      let flags = NinePWire.readU32(payload, afterName)
      // 9P2000.L carries Linux unlinkat flags. Only zero and exactly
      // AT_REMOVEDIR are defined; a boolean one or any other nonzero bit is
      // malformed wire authority, not a weaker form of the same request.
      guard flags & ~NinePL.unlinkAtDirectory == 0 else { throw FsFailure(.invalid) }
      let node = try volume.lookup(parent: parent.node, name: name)
      let child = try self.entry(node)
      guard (flags == NinePL.unlinkAtDirectory) == (child.type == .directory)
      else { throw FsFailure(.invalid) }
      try volume.remove(parent: parent.node, name: name)
      mutate(parent.node)
      mutate(node)
      return (.rUnlinkat, [])

    case .tRename:
      guard payload.count >= 10, dialect == .linux else { throw FsFailure(.invalid) }
      let moving = try fid(NinePWire.readU32(payload, 0))
      let destination = try fid(NinePWire.readU32(payload, 4), opened: false)
      let (name, end) = try string(payload, at: 8)
      guard end == payload.count, Self.validName(name), moving.parent != 0 else {
        throw FsFailure(.invalid)
      }
      try exactEntry(moving)
      try volume.rename(
        parent: moving.parent, name: moving.name, to: destination.node, newName: name,
        mode: .replace)
      mutate(moving.parent)
      mutate(destination.node)
      updateMoved(oldParent: moving.parent, oldName: moving.name, parent: destination.node, name: name)
      return (.rRename, [])

    case .tRenameat:
      guard payload.count >= 10, dialect == .linux else { throw FsFailure(.invalid) }
      let source = try fid(NinePWire.readU32(payload, 0))
      let (oldName, afterOld) = try string(payload, at: 4)
      guard payload.count - afterOld >= 4 else { throw FsFailure(.invalid) }
      let destinationNumber = NinePWire.readU32(payload, afterOld)
      let destination = try fid(destinationNumber)
      let (newName, end) = try string(payload, at: afterOld + 4)
      guard end == payload.count, Self.validName(oldName), Self.validName(newName) else {
        throw FsFailure(.invalid)
      }
      try volume.rename(
        parent: source.node, name: oldName, to: destination.node, newName: newName,
        mode: .replace)
      mutate(source.node)
      mutate(destination.node)
      updateMoved(oldParent: source.node, oldName: oldName, parent: destination.node, name: newName)
      return (.rRenameat, [])

    case .tStat:
      guard payload.count == 4 else { throw FsFailure(.invalid) }
      let state = try fid(NinePWire.readU32(payload, 0))
      return (.rStat, try NinePWire.statPayload(stat(state.node)))

    case .tWstat:
      guard payload.count >= 6 else { throw FsFailure(.invalid) }
      let state = try fid(NinePWire.readU32(payload, 0))
      let (wire, used) = try NinePWire.statPayloadFrom(payload, at: 4)
      guard used == payload.count - 4 else { throw FsFailure(.invalid) }
      guard wire.type == NineP.noTouch16, wire.device == NineP.noTouch32,
        wire.mode == NineP.noTouch32, wire.atime == NineP.noTouch32,
        wire.mtime == NineP.noTouch32, wire.uid.isEmpty, wire.gid.isEmpty,
        wire.muid.isEmpty
      else { throw FsFailure(.unsupported) }
      // The backing namespace has no transaction combining resize and
      // rename. Refusing a compound request is truthful; applying one half
      // and then failing the other would publish a state the client was
      // promised was one metadata operation.
      guard wire.length == NineP.noTouch64 || wire.name.isEmpty else {
        throw FsFailure(.unsupported)
      }
      if wire.length != NineP.noTouch64 {
        try volume.resize(state.node, to: wire.length)
        mutate(state.node)
      }
      if !wire.name.isEmpty {
        guard Self.validName(wire.name), state.parent != 0 else { throw FsFailure(.invalid) }
        try exactEntry(state)
        try volume.rename(
          parent: state.parent, name: state.name, to: state.parent, newName: wire.name,
          mode: .noReplace)
        mutate(state.parent)
        updateMoved(oldParent: state.parent, oldName: state.name, parent: state.parent, name: wire.name)
      }
      if wire.length == NineP.noTouch64, wire.name.isEmpty { try volume.sync() }
      return (.rWstat, [])

    case .tGetattr:
      guard payload.count == 12, dialect == .linux else { throw FsFailure(.invalid) }
      let state = try fid(NinePWire.readU32(payload, 0))
      let entry = try self.entry(state.node)
      // STATX type/inode/size/blocks are the fields this backend can
      // answer truthfully. Link counts and timestamps are left invalid
      // rather than filled with invented metadata.
      var reply = NinePWire.u64(0x701) + NinePWire.qid(qid(state.node, type: entry.type))
      reply += NinePWire.u32(linuxMode(entry.type)) + NinePWire.u32(0) + NinePWire.u32(0)
      reply += NinePWire.u64(1) + NinePWire.u64(0)
      reply += NinePWire.u64(entry.type == .directory ? 0 : entry.size)
      reply += NinePWire.u64(4096) + NinePWire.u64((entry.size + 511) / 512)
      for _ in 0..<10 { reply += NinePWire.u64(0) }
      return (.rGetattr, reply)

    case .tSetattr:
      guard payload.count == 60, dialect == .linux else { throw FsFailure(.invalid) }
      let state = try fid(NinePWire.readU32(payload, 0))
      let valid = NinePWire.readU32(payload, 4)
      guard valid & ~UInt32(NinePL.setSize) == 0 else { throw FsFailure(.unsupported) }
      if valid & UInt32(NinePL.setSize) != 0 {
        try volume.resize(state.node, to: NinePWire.readU64(payload, 20))
        mutate(state.node)
      }
      return (.rSetattr, [])

    case .tStatfs:
      guard payload.count == 4, dialect == .linux else { throw FsFailure(.invalid) }
      _ = try fid(NinePWire.readU32(payload, 0))
      let statistics = try volume.statistics()
      var reply = NinePWire.u32(0x0102_1997) + NinePWire.u32(UInt32(statistics.blockBytes))
      for value in [
        statistics.totalBlocks, statistics.freeBlocks, statistics.availableBlocks,
        statistics.totalNodes, statistics.freeNodes, 0,
      ] { reply += NinePWire.u64(value) }
      reply += NinePWire.u32(UInt32(statistics.maxNameBytes))
      return (.rStatfs, reply)

    case .tFsync:
      guard payload.count == 8, dialect == .linux else { throw FsFailure(.invalid) }
      _ = try fid(NinePWire.readU32(payload, 0))
      try volume.sync()
      return (.rFsync, [])

    case .tLock:
      guard payload.count >= 31, dialect == .linux else { throw FsFailure(.invalid) }
      let state = try fid(NinePWire.readU32(payload, 0))
      let flags = NinePWire.readU32(payload, 5)
      let (_, end) = try string(payload, at: 29)
      guard end == payload.count, flags & ~NinePL.lockFlagBlock == 0 else {
        throw FsFailure(.invalid)
      }
      // QEMU deliberately answers success here: the Linux client VFS owns
      // lock conflict and merge state for its mount, while this synchronous
      // server has exactly one client connection. The operation still requires
      // a valid opened fid, preserving EBADF authority rather than accepting
      // locks on bare object references.
      guard state.opened else { throw LinuxErrno(value: NinePL.ebadf) }
      _ = try self.entry(state.node)
      return (.rLock, [NinePL.lockSuccess])

    case .tGetlock:
      guard payload.count >= 27, dialect == .linux else { throw FsFailure(.invalid) }
      let state = try fid(NinePWire.readU32(payload, 0))
      let start = NinePWire.readU64(payload, 5)
      let length = NinePWire.readU64(payload, 13)
      let processID = NinePWire.readU32(payload, 21)
      let (clientID, end) = try string(payload, at: 25)
      guard end == payload.count else { throw FsFailure(.invalid) }
      guard state.opened else { throw LinuxErrno(value: NinePL.ebadf) }
      _ = try self.entry(state.node)
      var answer = [NinePL.lockTypeUnlocked] + NinePWire.u64(start) + NinePWire.u64(length)
      answer += NinePWire.u32(processID) + (try NinePWire.string(clientID))
      return (.rGetlock, answer)

    case .tXattrWalk:
      guard payload.count >= 10, dialect == .linux else { throw FsFailure(.invalid) }
      let state = try fid(NinePWire.readU32(payload, 0))
      let newNumber = NinePWire.readU32(payload, 4)
      let (name, end) = try string(payload, at: 8)
      guard end == payload.count, fids[newNumber] == nil, fids.count < 4096,
        name.isEmpty || Self.validXattrName(name)
      else {
        throw FsFailure(.invalid)
      }
      // QEMU/Linux materializes the value or list at xattrwalk time. The
      // fid carries that snapshot, so a later replacing xattrcreate cannot
      // change bytes already advertised to this reader.
      let value: [UInt8]
      if name.isEmpty {
        let names = try volume.listXattr(state.node)
        for name in names where !Self.validXattrName(name) { throw FsFailure(.io) }
        value = names.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 + [0] }
      } else {
        do {
          value = try volume.getXattr(state.node, name: name)
        } catch let failure as FsFailure {
          if failure.status == .notFound { throw LinuxErrno(value: NinePL.enodata) }
          throw failure
        }
      }
      fids[newNumber] = Fid(links: state.links, use: .xattrRead(name: name, bytes: value))
      return (.rXattrWalk, NinePWire.u64(UInt64(value.count)))

    case .tXattrCreate:
      guard payload.count >= 18, dialect == .linux else { throw FsFailure(.invalid) }
      let number = NinePWire.readU32(payload, 0)
      var state = try fid(number)
      let (name, afterName) = try string(payload, at: 4)
      guard payload.count == afterName + 12, Self.validXattrName(name) else { throw FsFailure(.invalid) }
      // QEMU/Linux accepts xattrcreate only on an unopened object fid and
      // caps the staged value at the host xattr ceiling. Repurposing an
      // already opened file fid or staging an unbounded byte array would
      // violate both wire authority and the server's memory bound.
      guard !state.opened else { throw FsFailure(.invalid) }
      guard case .object = state.use else { throw FsFailure(.invalid) }
      let size = NinePWire.readU64(payload, afterName)
      guard size <= NinePL.xattrSizeMax else { throw LinuxErrno(value: NinePL.e2big) }
      let flags = NinePWire.readU32(payload, afterName + 8)
      guard flags & ~(NinePL.xattrCreateOnly | NinePL.xattrReplaceOnly) == 0,
        flags & (NinePL.xattrCreateOnly | NinePL.xattrReplaceOnly)
          != (NinePL.xattrCreateOnly | NinePL.xattrReplaceOnly)
      else { throw FsFailure(.invalid) }
      state.use = .xattrWrite(name: name, size: size, flags: flags, bytes: [], covered: [])
      fids[number] = state
      return (.rXattrCreate, [])

    case .tFlush:
      guard payload.count == 2 else { throw FsFailure(.invalid) }
      return (.rFlush, [])

    case .tAuth:
      throw FsFailure(.unsupported)

    default:
      throw FsFailure(.unsupported)
    }
  }
}
