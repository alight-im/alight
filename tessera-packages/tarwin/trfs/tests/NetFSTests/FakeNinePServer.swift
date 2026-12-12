import TarwinNetFS

/// In-memory 9P2000 server byte transport used as an independent protocol
/// peer in tests. It parses real wire frames on `writeAll` and queues real
/// wire reply frames for `readAll`; nothing in the volume implementation is
/// stubbed or bypassed.
private enum FakeFailure: Error {
  case bad, badFid, notFound, noData, exists, notEmpty, noSpace, tooBig, unsupported
  case isDirectory, notDirectory, badHandle
}

final class FakeNinePServerTransport: NinePByteTransport {
  final class Node {
    var path: UInt64
    var name: [UInt8]
    var directory: Bool
    var symlink: Bool
    var data: [UInt8] = []
    var xattrs: [[UInt8]: [UInt8]] = [:]
    var children: [[UInt8]: Node] = [:]
    var order: [[UInt8]] = []
    weak var parent: Node?

    init(path: UInt64, name: [UInt8], directory: Bool, symlink: Bool = false, parent: Node? = nil) {
      self.path = path
      self.name = name
      self.directory = directory
      self.symlink = symlink
      self.parent = parent
    }
  }

  /// An xattr fid produced by Txattrwalk, holding the exact value snapshot
  /// materialized when the walk answered its size.
  private var xattrReadFids: [UInt32: (name: [UInt8], bytes: [UInt8])] = [:]
  /// An xattr write stream opened by Txattrcreate. The server applies the
  /// attribute at clunk only when exactly the declared bytes arrived.
  private var xattrWriteFids: [UInt32: (node: Node, name: [UInt8], size: UInt64, flags: UInt32, data: [UInt8], covered: Set<Int>)] = [:]

  private var output: [UInt8] = []
  private var fids: [UInt32: Node] = [:]
  private var openFids: Set<UInt32> = []
  /// Open fids whose Linux open flags included `O_APPEND` (9P2000.L's
  /// wire bit 02000). Writes through them ignore their supplied position,
  /// exactly as the Linux object the dialect exports.
  private var appendFids: Set<UInt32> = []
  private var nextPath: UInt64 = 2
  let rootNode = Node(path: 1, name: [], directory: true)
  var failTransport = false
  var linux = false
  private(set) var framesSeen = 0
  private(set) var clunksSeen = 0
  /// Wire evidence that the client used 9P2000.L's append-open authority
  /// rather than simulating append with a length read and a positioned write.
  private(set) var appendOpenSeen = false
  /// Test-only server damage: mutate an append write but answer one byte
  /// short. The client must treat this as terminal rather than completing
  /// the indivisible append with a second racing transaction.
  var shortAppendWrite = false
  /// Exact walk components the server answers with an I/O error rather than
  /// absence, used to test operations that probe a destination before mutation.
  var failingWalkNames: Set<[UInt8]> = []
  private(set) var wstatSeen = 0
  private(set) var renameatSeen = 0
  /// The exact flags word of every Tunlinkat received. Real peers do not
  /// treat this word as a Boolean: directory removal is Linux AT_REMOVEDIR
  /// (0x200) and every other object removal is zero.
  private(set) var unlinkatFlags: [UInt32] = []
  /// Exact Linux lcreate flags words received, in wire order.
  private(set) var lcreateFlags: [UInt32] = []
  /// Exact listxattr pseudo-values this peer has put on the wire.
  private(set) var xattrListPayloads: [[UInt8]] = []
  /// Test-only wire damage: replace the final NUL of a nonempty xattr list,
  /// preserving length while making its last name unterminated.
  var corruptXattrListTerminator = false
  var fidCount: Int { fids.count }

  func writeAll(_ bytes: [UInt8]) -> Bool {
    guard !failTransport else { return false }
    framesSeen += 1
    do {
      let (type, tag, payload) = try NinePWire.frameTypeTagPayload(bytes)
      let replyType: NinePMessageType
      let replyPayload: [UInt8]
      do {
        (replyType, replyPayload) = try serve(type, payload: payload)
      } catch let failure as FakeFailure {
        let message: [UInt8]
        switch failure {
        case .bad: message = Array("bad".utf8)
        case .badFid: message = Array("bad fid".utf8)
        case .notFound: message = Array("not found".utf8)
        case .noData: message = Array("no data".utf8)
        case .exists: message = Array("file exists".utf8)
        case .notEmpty: message = Array("not empty".utf8)
        case .noSpace: message = Array("no space".utf8)
        case .tooBig: message = Array("too big".utf8)
        case .unsupported: message = Array("unsupported".utf8)
        case .isDirectory: message = Array("is a directory".utf8)
        case .notDirectory: message = Array("not a directory".utf8)
        case .badHandle: message = Array("bad file handle".utf8)
        }
        if linux {
          replyType = .rLError
          let errno: UInt32
          switch failure {
          case .notFound: errno = NinePL.enoent
          case .noData: errno = NinePL.enodata
          case .exists: errno = NinePL.eexist
          case .notEmpty: errno = NinePL.enotempty
          case .noSpace: errno = NinePL.enospc
          case .tooBig: errno = NinePL.e2big
          case .unsupported: errno = NinePL.enotsup
          case .isDirectory: errno = NinePL.eisdir
          case .notDirectory: errno = NinePL.enotdir
          case .badHandle: errno = NinePL.ebadf
          case .bad, .badFid: errno = NinePL.eio
          }
          replyPayload = NinePWire.u32(errno)
        } else {
          replyType = .rError
          replyPayload = try NinePWire.string(message)
        }
      }
      output += try NinePWire.frame(replyType, tag: tag, payload: replyPayload)
      return true
    } catch {
      return false
    }
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard !failTransport, output.count >= count else { return nil }
    let result = Array(output.prefix(count))
    output.removeFirst(count)
    return result
  }

  private func validXattrName(_ name: [UInt8]) -> Bool {
    !name.isEmpty && name.count <= 255 && !name.contains(0)
  }

  private func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 { NinePWire.readU16(bytes, at) }
  private func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 { NinePWire.readU32(bytes, at) }
  private func u64(_ bytes: [UInt8], _ at: Int) -> UInt64 { NinePWire.readU64(bytes, at) }
  private func text(_ bytes: [UInt8], _ at: Int) throws -> ([UInt8], Int) {
    guard bytes.count - at >= 2 else { throw FakeFailure.bad }
    let count = Int(u16(bytes, at))
    guard bytes.count - at - 2 >= count else { throw FakeFailure.bad }
    return (Array(bytes[(at + 2)..<(at + 2 + count)]), at + 2 + count)
  }
  private func qid(_ node: Node) -> NinePQid {
    let type: UInt8 = node.directory ? 0x80 : node.symlink ? NinePL.qidSymlink : 0
    return NinePQid(type: type, version: 0, path: node.path)
  }
  private func stat(_ node: Node) throws -> [UInt8] {
    let mode: UInt32 = node.directory
      ? NineP.dmDir | 0o755 : node.symlink ? NineP.dmSymlink | 0o777 : 0o644
    return try NinePWire.stat(
      NinePStat(
        qid: qid(node), mode: mode, length: UInt64(node.directory ? 0 : node.data.count),
        name: node.name, uid: Array("u".utf8), gid: Array("g".utf8), muid: Array("u".utf8)))
  }

  private func linuxMode(_ node: Node) -> UInt32 {
    if node.directory { return NinePL.typeDirectory | 0o755 }
    if node.symlink { return NinePL.typeSymlink | 0o777 }
    return 0o100000 | 0o644
  }

  private func getattrBytes(_ node: Node) -> [UInt8] {
    var bytes = NinePWire.u64(0x0000_3fff) + NinePWire.qid(qid(node))
    bytes += NinePWire.u32(linuxMode(node)) + NinePWire.u32(0) + NinePWire.u32(0)
    bytes += NinePWire.u64(1) + NinePWire.u64(0)
    bytes += NinePWire.u64(UInt64(node.directory ? 0 : node.data.count))
    bytes += NinePWire.u64(4096) + NinePWire.u64((UInt64(node.data.count) + 511) / 512)
    for _ in 0..<10 { bytes += NinePWire.u64(0) }
    return bytes
  }

  private func createLinux(_ payload: [UInt8], directory: Bool, mkdir: Bool) throws -> [UInt8] {
    guard payload.count >= 4 else { throw FakeFailure.bad }
    let fid = u32(payload, 0)
    guard let parent = fids[fid], parent.directory, !openFids.contains(fid) else {
      throw FakeFailure.badFid
    }
    let (name, afterName) = try text(payload, 4)
    guard payload.count == afterName + (mkdir ? 8 : 12) else { throw FakeFailure.bad }
    if mkdir {
      guard parent.children[name] == nil else { throw FakeFailure.exists }
      let node = Node(path: nextPath, name: name, directory: true, parent: parent)
      nextPath += 1
      parent.children[name] = node
      parent.order.append(name)
      return NinePWire.qid(qid(node))
    }

    // Linux lcreate is open-or-create. O_EXCL retains exclusive-create
    // authority; without it an existing regular file is opened and O_TRUNC
    // applies there. O_DIRECTORY creates a missing regular file but the open
    // fails ENOTDIR, matching the host open syscall beneath QEMU.
    let flags = u32(payload, afterName)
    lcreateFlags.append(flags)
    guard flags & 3 != 3 else { throw FakeFailure.bad }
    let node: Node
    let created: Bool
    if let existing = parent.children[name] {
      guard flags & NinePL.openExclusive == 0 else { throw FakeFailure.exists }
      if existing.directory { throw FakeFailure.isDirectory }
      guard !existing.symlink else { throw FakeFailure.bad }
      if flags & NinePL.openDirectory != 0 { throw FakeFailure.notDirectory }
      node = existing
      created = false
    } else {
      node = Node(path: nextPath, name: name, directory: false, parent: parent)
      nextPath += 1
      parent.children[name] = node
      parent.order.append(name)
      created = true
    }
    if created, flags & NinePL.openDirectory != 0 { throw FakeFailure.notDirectory }
    if !created, flags & NinePL.openTruncate != 0 { node.data = [] }
    fids[fid] = node
    openFids.insert(fid)
    if flags & NinePL.openAppend != 0 {
      appendFids.insert(fid)
      appendOpenSeen = true
    }
    return NinePWire.qid(qid(node)) + NinePWire.u32(8192)
  }

  private func readdirBytes(_ node: Node, offset: UInt64, count: Int) throws -> [UInt8] {
    var data: [UInt8] = []
    var index: UInt64 = 0
    for name in node.order {
      if index >= offset, let child = node.children[name] {
        var entry = NinePWire.qid(qid(child)) + NinePWire.u64(index + 1)
        // Linux directory type bytes: 4 directory, 8 regular, 10 symlink.
        entry.append(child.directory ? 4 : child.symlink ? 10 : 8)
        entry += try NinePWire.string(name)
        if data.count + entry.count <= count { data += entry }
      }
      index += 1
    }
    return NinePWire.u32(UInt32(data.count)) + data
  }

  private func move(_ sourceParent: Node, _ oldName: [UInt8], _ destinationParent: Node, _ newName: [UInt8]) throws {
    guard let child = sourceParent.children[oldName] else { throw FakeFailure.notFound }
    if let old = destinationParent.children[newName], !old.children.isEmpty { throw FakeFailure.notEmpty }
    destinationParent.children.removeValue(forKey: newName)
    if let index = destinationParent.order.firstIndex(of: newName) { destinationParent.order.remove(at: index) }
    sourceParent.children.removeValue(forKey: oldName)
    if let index = sourceParent.order.firstIndex(of: oldName) { sourceParent.order.remove(at: index) }
    child.name = newName
    child.parent = destinationParent
    destinationParent.children[newName] = child
    destinationParent.order.append(newName)
  }

  private func serve(_ type: NinePMessageType, payload: [UInt8]) throws
    -> (NinePMessageType, [UInt8])
  {
    if !linux {
      switch type {
      case .tStatfs, .tLOpen, .tLCreate, .tSymlink, .tMknod, .tRename,
        .tReadlink, .tGetattr, .tSetattr, .tXattrWalk, .tXattrCreate,
        .tReaddir, .tFsync, .tLock, .tGetlock, .tLink, .tMkdir, .tRenameat,
        .tUnlinkat:
        throw FakeFailure.unsupported
      default: break
      }
    }
    switch type {
    case .tVersion:
      guard payload.count >= 6 else { throw FakeFailure.bad }
      let size = min(Int(u32(payload, 0)), 64 * 1024)
      return (.rVersion, NinePWire.u32(UInt32(size)) + (try NinePWire.string(Array((linux ? "9P2000.L" : "9P2000").utf8))))
    case .tAttach:
      guard payload.count >= 8 else { throw FakeFailure.bad }
      fids[u32(payload, 0)] = rootNode
      return (.rAttach, NinePWire.qid(qid(rootNode)))
    case .tFlush:
      // This synchronous independent peer has no second active frame to
      // cancel. Exact QEMU behavior is a success reply for a well-formed
      // oldtag, including a tag that was never active.
      guard payload.count == 2 else { throw FakeFailure.bad }
      return (.rFlush, [])

    case .tWalk:
      guard payload.count >= 10 else { throw FakeFailure.bad }
      let fid = u32(payload, 0), newfid = u32(payload, 4)
      guard var node = fids[fid], !openFids.contains(fid) else { throw FakeFailure.badFid }
      let count = Int(u16(payload, 8))
      var at = 10
      var qids: [NinePQid] = []
      for _ in 0..<count {
        let (name, next) = try text(payload, at)
        at = next
        if failingWalkNames.contains(name) { throw FakeFailure.bad }
        guard let child = node.children[name] else { throw FakeFailure.notFound }
        node = child
        qids.append(qid(node))
      }
      fids[newfid] = node
      return (.rWalk, NinePWire.u16(UInt16(qids.count)) + qids.flatMap { NinePWire.qid($0) })
    case .tOpen:
      guard payload.count == 5, let node = fids[u32(payload, 0)], !openFids.contains(u32(payload, 0))
      else { throw FakeFailure.badFid }
      openFids.insert(u32(payload, 0))
      return (.rOpen, NinePWire.qid(qid(node)) + NinePWire.u32(8192))
    case .tCreate:
      guard payload.count >= 11 else { throw FakeFailure.bad }
      let fid = u32(payload, 0)
      guard let parent = fids[fid], parent.directory, !openFids.contains(fid) else {
        throw FakeFailure.badFid
      }
      let (name, afterName) = try text(payload, 4)
      guard payload.count == afterName + 5 else { throw FakeFailure.bad }
      guard parent.children[name] == nil else { throw FakeFailure.exists }
      let mode = u32(payload, afterName)
      let node = Node(
        path: nextPath, name: name, directory: mode & NineP.dmDir != 0, parent: parent)
      nextPath += 1
      parent.children[name] = node
      parent.order.append(name)
      fids[fid] = node
      openFids.insert(fid)
      return (.rCreate, NinePWire.qid(qid(node)) + NinePWire.u32(8192))
    case .tRead:
      guard payload.count == 16 else { throw FakeFailure.badFid }
      let readFid = u32(payload, 0)
      let offset = u64(payload, 4)
      let count = Int(u32(payload, 12))
      if let xattr = xattrReadFids[readFid] {
        // Xattr fids are read without being opened and carry the snapshot
        // materialized by xattrwalk, never a live second lookup.
        var value = xattr.bytes
        if xattr.name.isEmpty {
          if corruptXattrListTerminator, !value.isEmpty { value[value.count - 1] = 1 }
          xattrListPayloads.append(value)
        }
        let bytes = offset <= UInt64(value.count)
          ? Array(value.dropFirst(Int(offset)).prefix(count)) : []
        return (.rRead, NinePWire.u32(UInt32(bytes.count)) + bytes)
      }
      guard let node = fids[readFid], openFids.contains(readFid)
      else { throw FakeFailure.badFid }
      let bytes: [UInt8]
      if node.directory {
        bytes = directoryBytes(node, offset: offset, count: count)
      } else if offset <= UInt64(node.data.count) {
        bytes = Array(node.data.dropFirst(Int(offset)).prefix(count))
      } else {
        bytes = []
      }
      return (.rRead, NinePWire.u32(UInt32(bytes.count)) + bytes)
    case .tWrite:
      guard payload.count >= 16 else { throw FakeFailure.badFid }
      let writeFid = u32(payload, 0)
      if var stream = xattrWriteFids[writeFid] {
        // Writes land at their offset in the staged value; nothing is
        // visible on the node until the exact byte count is clunked.
        let offset64 = u64(payload, 4), count = Int(u32(payload, 12))
        guard payload.count == 16 + count, offset64 <= Int.max else { throw FakeFailure.bad }
        guard offset64 <= stream.size else { throw FakeFailure.noSpace }
        let offset = Int(offset64)
        let accepted = min(count, Int(stream.size - offset64))
        let end = offset + accepted
        if stream.data.count < end {
          stream.data += [UInt8](repeating: 0, count: end - stream.data.count)
        }
        stream.data.replaceSubrange(offset..<end, with: payload[16..<(16 + accepted)])
        for index in offset..<end { stream.covered.insert(index) }
        xattrWriteFids[writeFid] = stream
        return (.rWrite, NinePWire.u32(UInt32(accepted)))
      }
      guard let node = fids[writeFid], openFids.contains(writeFid),
        !node.directory
      else { throw FakeFailure.badFid }
      let offset64 = u64(payload, 4), count = Int(u32(payload, 12))
      guard payload.count == 16 + count, offset64 <= Int.max else { throw FakeFailure.bad }
      // Linux O_APPEND semantics belong to the opened fid: the wire offset
      // is not the append-position authority and a raced client length is
      // never consulted by the server.
      let offset = appendFids.contains(writeFid) ? node.data.count : Int(offset64)
      if node.data.count < offset + count {
        node.data += [UInt8](repeating: 0, count: offset + count - node.data.count)
      }
      node.data.replaceSubrange(offset..<(offset + count), with: payload[16...])
      let answered = shortAppendWrite && appendFids.contains(writeFid) && count != 0 ? count - 1 : count
      return (.rWrite, NinePWire.u32(UInt32(answered)))
    case .tLOpen:
      guard payload.count == 8, let node = fids[u32(payload, 0)], !openFids.contains(u32(payload, 0))
      else { throw FakeFailure.badFid }
      let fid = u32(payload, 0)
      let flags = u32(payload, 4)
      guard flags & 3 != 3 else { throw FakeFailure.bad }
      if flags & NinePL.openDirectory != 0, !node.directory { throw FakeFailure.notDirectory }
      if node.directory {
        guard flags & 3 == 0, flags & NinePL.openTruncate == 0 else { throw FakeFailure.bad }
      } else if flags & NinePL.openTruncate != 0 {
        node.data = []
      }
      openFids.insert(fid)
      if flags & NinePL.openAppend != 0 {
        appendFids.insert(fid)
        appendOpenSeen = true
      }
      return (.rLOpen, NinePWire.qid(qid(node)) + NinePWire.u32(8192))
    case .tLCreate:
      return (.rLCreate, try createLinux(payload, directory: false, mkdir: false))
    case .tMkdir:
      return (.rMkdir, try createLinux(payload, directory: true, mkdir: true))
    case .tGetattr:
      guard payload.count == 12, let node = fids[u32(payload, 0)] else { throw FakeFailure.badFid }
      return (.rGetattr, getattrBytes(node))
    case .tSetattr:
      guard payload.count == 60, let node = fids[u32(payload, 0)], !node.directory,
        u32(payload, 4) & NinePL.setSize != 0
      else { throw FakeFailure.bad }
      let length = Int(u64(payload, 20))
      if length > node.data.count { node.data += [UInt8](repeating: 0, count: length - node.data.count) }
      else { node.data.removeSubrange(length...) }
      return (.rSetattr, [])
    case .tStatfs:
      guard payload.count == 4, fids[u32(payload, 0)] != nil else { throw FakeFailure.badFid }
      var reply = NinePWire.u32(0x0102_1997) + NinePWire.u32(4096)
      for value in [UInt64(1024), UInt64(512), UInt64(500), UInt64(1000), UInt64(900), UInt64(42)] {
        reply += NinePWire.u64(value)
      }
      reply += NinePWire.u32(255)
      return (.rStatfs, reply)
    case .tFsync:
      guard payload.count == 8, fids[u32(payload, 0)] != nil else { throw FakeFailure.badFid }
      return (.rFsync, [])
    case .tSymlink:
      // dfid[4] name[s] target[s] gid[4]; the target is opaque stored bytes.
      guard payload.count >= 4 else { throw FakeFailure.bad }
      let directoryFid = u32(payload, 0)
      guard let parent = fids[directoryFid], parent.directory else { throw FakeFailure.badFid }
      let (name, afterName) = try text(payload, 4)
      let (target, afterTarget) = try text(payload, afterName)
      guard payload.count == afterTarget + 4 else { throw FakeFailure.bad }
      guard parent.children[name] == nil else { throw FakeFailure.exists }
      let node = Node(path: nextPath, name: name, directory: false, symlink: true, parent: parent)
      node.data = target
      nextPath += 1
      parent.children[name] = node
      parent.order.append(name)
      return (.rSymlink, NinePWire.qid(qid(node)))
    case .tMknod:
      guard payload.count >= 4, let parent = fids[u32(payload, 0)], parent.directory,
        !openFids.contains(u32(payload, 0))
      else { throw FakeFailure.badFid }
      let (name, afterName) = try text(payload, 4)
      guard payload.count == afterName + 16 else { throw FakeFailure.bad }
      guard parent.children[name] == nil else { throw FakeFailure.exists }
      let mode = u32(payload, afterName)
      switch mode & NinePL.typeMask {
      case NinePL.typeRegular: break
      case 0: throw FakeFailure.bad
      default: throw FakeFailure.unsupported
      }
      let node = Node(path: nextPath, name: name, directory: false, parent: parent)
      nextPath += 1
      parent.children[name] = node
      parent.order.append(name)
      return (.rMknod, NinePWire.qid(qid(node)))
    case .tReadlink:
      guard payload.count == 4, let node = fids[u32(payload, 0)], node.symlink,
        !openFids.contains(u32(payload, 0))
      else { throw FakeFailure.badFid }
      return (.rReadlink, try NinePWire.string(node.data))
    case .tLink:
      // dfid[4] fid[4] name[s]: the same object gains a second name.
      guard payload.count >= 8 else { throw FakeFailure.bad }
      let directoryFid = u32(payload, 0), targetFid = u32(payload, 4)
      guard let parent = fids[directoryFid], parent.directory,
        let target = fids[targetFid], !target.directory, !target.symlink
      else { throw FakeFailure.badFid }
      let (name, end) = try text(payload, 8)
      guard end == payload.count else { throw FakeFailure.bad }
      guard parent.children[name] == nil else { throw FakeFailure.exists }
      parent.children[name] = target
      parent.order.append(name)
      return (.rLink, [])
    case .tLock:
      // fid[4] type[1] flags[4] start[8] length[8] procid[4] client[s].
      // As in QEMU the one-client server answers success; flag validation
      // and the opened-fid requirement are still exact wire authority.
      guard payload.count >= 31 else { throw FakeFailure.bad }
      let fid = u32(payload, 0)
      guard fids[fid] != nil else { throw FakeFailure.badFid }
      let (_, clientEnd) = try text(payload, 29)
      guard clientEnd == payload.count, u32(payload, 5) & ~NinePL.lockFlagBlock == 0
      else { throw FakeFailure.bad }
      guard openFids.contains(fid) else { throw FakeFailure.badHandle }
      return (.rLock, [NinePL.lockSuccess])
    case .tGetlock:
      // fid[4] type[1] start[8] length[8] procid[4] client[s]; an
      // uncontended answer is UNLCK with the exact range and client bytes.
      guard payload.count >= 27 else { throw FakeFailure.bad }
      let fid = u32(payload, 0)
      guard fids[fid] != nil else { throw FakeFailure.badFid }
      let start = u64(payload, 5), length = u64(payload, 13), processID = u32(payload, 21)
      let (clientID, clientEnd) = try text(payload, 25)
      guard clientEnd == payload.count else { throw FakeFailure.bad }
      guard openFids.contains(fid) else { throw FakeFailure.badHandle }
      var answer = [NinePL.lockTypeUnlocked] + NinePWire.u64(start) + NinePWire.u64(length)
      answer += NinePWire.u32(processID) + (try NinePWire.string(clientID))
      return (.rGetlock, answer)
    case .tXattrWalk:
      // fid[4] newfid[4] name[s]; answers the exact byte size the new fid
      // will produce. An empty name is the attribute-list pseudo-value.
      guard payload.count >= 10 else { throw FakeFailure.bad }
      let sourceFid = u32(payload, 0), newfid = u32(payload, 4)
      guard let node = fids[sourceFid] else { throw FakeFailure.badFid }
      let (name, end) = try text(payload, 8)
      guard end == payload.count, name.isEmpty || validXattrName(name),
        fids[newfid] == nil, xattrReadFids[newfid] == nil, xattrWriteFids[newfid] == nil
      else { throw FakeFailure.bad }
      let value: [UInt8]
      if name.isEmpty {
        for xattrName in node.xattrs.keys where !validXattrName(xattrName) { throw FakeFailure.bad }
        value = node.xattrs.keys.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 + [0] }
      } else {
        guard let stored = node.xattrs[name] else { throw FakeFailure.noData }
        value = stored
      }
      xattrReadFids[newfid] = (name, value)
      return (.rXattrWalk, NinePWire.u64(UInt64(value.count)))
    case .tXattrCreate:
      // fid[4] name[s] size[8] flags[4]: the fid becomes a staged write
      // stream applied at clunk only when exactly size bytes arrived.
      guard payload.count >= 4 else { throw FakeFailure.bad }
      let fid = u32(payload, 0)
      guard let node = fids[fid] else { throw FakeFailure.badFid }
      let (name, afterName) = try text(payload, 4)
      guard payload.count == afterName + 12, validXattrName(name) else { throw FakeFailure.bad }
      guard !openFids.contains(fid), xattrReadFids[fid] == nil, xattrWriteFids[fid] == nil
      else { throw FakeFailure.bad }
      guard u64(payload, afterName) <= NinePL.xattrSizeMax else { throw FakeFailure.tooBig }
      let flags = u32(payload, afterName + 8)
      guard flags & ~(NinePL.xattrCreateOnly | NinePL.xattrReplaceOnly) == 0,
        flags & (NinePL.xattrCreateOnly | NinePL.xattrReplaceOnly)
          != (NinePL.xattrCreateOnly | NinePL.xattrReplaceOnly)
      else { throw FakeFailure.bad }
      xattrWriteFids[fid] = (node, name, u64(payload, afterName), flags, [], Set<Int>())
      return (.rXattrCreate, [])
    case .tReaddir:
      guard payload.count == 16, let node = fids[u32(payload, 0)], node.directory,
        openFids.contains(u32(payload, 0))
      else { throw FakeFailure.badFid }
      return (.rReaddir, try readdirBytes(node, offset: u64(payload, 4), count: Int(u32(payload, 12))))
    case .tRename:
      guard payload.count >= 10 else { throw FakeFailure.bad }
      let moving = u32(payload, 0), destination = u32(payload, 4)
      guard let node = fids[moving], let destinationNode = fids[destination], destinationNode.directory,
        let sourceParent = node.parent
      else { throw FakeFailure.badFid }
      let (name, end) = try text(payload, 8)
      guard end == payload.count else { throw FakeFailure.bad }
      try move(sourceParent, node.name, destinationNode, name)
      return (.rRename, [])
    case .tRenameat:
      renameatSeen += 1
      let source = u32(payload, 0)
      let (oldName, afterOld) = try text(payload, 4)
      let destination = u32(payload, afterOld)
      let (newName, end) = try text(payload, afterOld + 4)
      guard end == payload.count, let sourceNode = fids[source], let destinationNode = fids[destination]
      else { throw FakeFailure.badFid }
      try move(sourceNode, oldName, destinationNode, newName)
      return (.rRenameat, [])
    case .tUnlinkat:
      let parentFid = u32(payload, 0)
      let (name, end) = try text(payload, 4)
      guard end + 4 == payload.count, let parent = fids[parentFid], let child = parent.children[name]
      else { throw FakeFailure.badFid }
      let flags = u32(payload, end)
      unlinkatFlags.append(flags)
      guard flags & ~NinePL.unlinkAtDirectory == 0,
        (flags == NinePL.unlinkAtDirectory) == child.directory
      else { throw FakeFailure.bad }
      if !child.children.isEmpty { throw FakeFailure.notEmpty }
      parent.children.removeValue(forKey: name)
      if let index = parent.order.firstIndex(of: name) { parent.order.remove(at: index) }
      return (.rUnlinkat, [])
    case .tClunk:
      guard payload.count == 4 else { throw FakeFailure.bad }
      clunksSeen += 1
      let fid = u32(payload, 0)
      var commitFailure: FakeFailure?
      if let stream = xattrWriteFids.removeValue(forKey: fid) {
        // Exactly the declared byte positions commit the attribute. The
        // clunk carries the operation result, so a partial stream is an
        // error, not a silent no-op. A zero-length stream is the dialect's
        // remove. Even a failing clunk still consumes the fid.
        if UInt64(stream.covered.count) != stream.size {
          commitFailure = .bad
        } else if stream.size == 0 {
          if stream.node.xattrs.removeValue(forKey: stream.name) == nil {
            commitFailure = .noData
          }
        } else {
          let exists = stream.node.xattrs[stream.name] != nil
          if stream.flags & NinePL.xattrCreateOnly != 0, exists {
            commitFailure = .exists
          } else if stream.flags & NinePL.xattrReplaceOnly != 0, !exists {
            commitFailure = .noData
          } else {
            stream.node.xattrs[stream.name] = stream.data
          }
        }
      }
      xattrReadFids.removeValue(forKey: fid)
      fids.removeValue(forKey: fid)
      openFids.remove(fid)
      appendFids.remove(fid)
      if let commitFailure { throw commitFailure }
      return (.rClunk, [])
    case .tRemove:
      guard payload.count == 4, let node = fids[u32(payload, 0)] else { throw FakeFailure.badFid }
      // Remove is also a clunk even when the file itself cannot be removed.
      let fid = u32(payload, 0)
      fids.removeValue(forKey: fid)
      openFids.remove(fid)
      appendFids.remove(fid)
      if !node.children.isEmpty { throw FakeFailure.notEmpty }
      if let parent = node.parent { parent.children.removeValue(forKey: node.name) }
      return (.rRemove, [])
    case .tStat:
      guard payload.count == 4, let node = fids[u32(payload, 0)] else { throw FakeFailure.badFid }
      return (.rStat, NinePWire.u16(UInt16(try stat(node).count)) + (try stat(node)))
    case .tWstat:
      wstatSeen += 1
      guard payload.count >= 6, let node = fids[u32(payload, 0)] else { throw FakeFailure.badFid }
      let (wire, _) = try NinePWire.statPayloadFrom(Array(payload[4...]))
      if wire.length != NineP.noTouch64 {
        guard !node.directory else { throw FakeFailure.bad }
        if wire.length > UInt64(node.data.count) {
          node.data += [UInt8](repeating: 0, count: Int(wire.length) - node.data.count)
        } else {
          node.data.removeSubrange(Int(wire.length)...)
        }
      }
      if !wire.name.isEmpty, let parent = node.parent {
        if let existing = parent.children[wire.name], existing !== node { throw FakeFailure.exists }
        parent.children.removeValue(forKey: node.name)
        if let index = parent.order.firstIndex(of: node.name) { parent.order[index] = wire.name }
        node.name = wire.name
        parent.children[wire.name] = node
      }
      return (.rWstat, [])
    default:
      throw FakeFailure.unsupported
    }
  }

  private func directoryBytes(_ node: Node, offset: UInt64, count: Int) -> [UInt8] {
    var result: [UInt8] = []
    var position: UInt64 = 0
    for name in node.order {
      guard let child = node.children[name], let bytes = try? stat(child) else { continue }
      let end = position + UInt64(bytes.count)
      if position >= offset && end - offset <= UInt64(count - result.count) {
        result += bytes
      }
      position = end
    }
    return result
  }
}
