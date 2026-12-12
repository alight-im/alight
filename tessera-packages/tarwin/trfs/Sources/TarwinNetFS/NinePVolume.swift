import TarwinFsWire
import TarwinReadOnlyFS

/// A writable A.5 volume backed by a 9P2000 network file server.
///
/// `NinePVolume` is the network-file-system server implementation required
/// for §20.5: it is not a kernel filesystem and it does not translate whole
/// paths. It maintains 9P fids for volume-local nodes and answers the A.5
/// `WritableVolume` operations, so `WritableRequestHandler` can put it on a
/// file-system ring exactly like FAT or exFAT. The byte transport is supplied
/// by the hosting process; this type has no socket, DNS or credential policy.
/// Because the abstraction has no reconnect/replay boundary, transport or
/// framing loss is terminal for the mount: the outcome of the in-flight
/// transaction cannot be known and the volume never guesses that it failed.
///
/// 9P fid rules shape the implementation. Attached and walked fids are kept
/// unopened so they can be walked again. Every file or directory data access
/// clones a fid with a zero-component walk and opens the clone, then clunks
/// it. `create` consumes a cloned directory fid because 9P creates in-place;
/// the volume then reacquires an unopened fid for the new node.
///
/// Server qid paths are object identities but are not safe volume-local node
/// numbers: zero is valid and every value is the server's opaque choice. The
/// volume therefore allocates A.5 ids itself and uses qid paths only to
/// deduplicate hard-linked objects. Directory-entry mutations still name the
/// exact link requested (`Tunlinkat`/`Trenameat` under 9P2000.L or an exact
/// temporary path fid under base 9P); removing the last name never invalidates
/// an object id this volume already published while its object fid survives.
///
/// When the server negotiates 9P2000.L the volume uses its native getattr,
/// readdir, setattr, mkdir/lcreate, rename/renameat, fsync, statfs, link,
/// symlink/readlink and xattr operations. Append writes open their
/// short-lived operation fid with Linux `O_APPEND`, so the one 9P write the
/// volume issues is positioned by the server rather than by a length the
/// client read first. Hard links therefore share one A.5 node identity
/// through the server qid, symbolic-link targets stay opaque bytes the
/// volume never resolves, and an extended attribute is published only when
/// every declared byte position arrived before the clunk. Linux xattr semantics are
/// preserved on the wire: list values are NUL-terminated names, a
/// zero-length xattrcreate transaction is removal, and an empty stored
/// value is therefore unrepresentable rather than silently conflated with
/// removal. Base 9P2000 remains a
/// truthful fallback: base has no statfs, volume-wide fsync, atomic append,
/// link, symlink or xattr transaction, so those requests stay unsupported
/// there. A base same-directory rename is issued as `wstat(name)`, the
/// only atomic name-change primitive base 9P has; cross-directory and
/// replacing renames are unsupported rather than emulated through a
/// copy/remove window. Base servers using the common 9P2000.u `DMSYMLINK`
/// bit are reported accurately in attributes, but base 9P still has no
/// readlink transaction.
public final class NinePVolume: WritableVolume {
  public private(set) var broken = false
  public var wrote = false

  /// Root node id answered to the mount. The root is always nonzero even if
  /// a server uses zero as its root qid path.
  public let root: UInt64 = 1

  /// One directory/name pair through which the volume has seen an object.
  /// Hard links make this many-to-one: the object identity is the qid path,
  /// while removal and rename must still name the exact link the caller
  /// asked about.
  private struct NodePath: Equatable, Hashable {
    var parent: UInt64
    var name: [UInt8]
  }

  private struct Node {
    var fid: UInt32
    var paths: [NodePath]
    var qid: NinePQid

    var parent: UInt64 { paths.first?.parent ?? 0 }
    var name: [UInt8] { paths.first?.name ?? [] }
  }

  private let client: NinePClient
  private var nodes: [UInt64: Node] = [:]
  /// Server qid path to volume-local node identity. Qid paths are opaque
  /// server values, never reused directly as A.5 ids: zero is a valid qid
  /// path, one server may choose a value colliding with this volume's fixed
  /// root id, and synthetic high-bit ids could collide with later qids.
  private var idsByPath: [UInt64: UInt64] = [:]
  private var nextFid: UInt32 = 2
  private var nextNodeId: UInt64 = 2
  private var directoryCache: [UInt64: [FsEntry]] = [:]
  /// Fids retained as the canonical unopened representation of published
  /// volume-local objects. Keeping the set indexed makes fid selection
  /// independent of the number of live objects; scanning `nodes` for every
  /// allocation made enumeration quadratic as directory history grew.
  private var retainedFids: Set<UInt32> = [1]
  private var activeFids: Set<UInt32> = []
  private var dirtyFiles: Set<UInt64> = []
  private var dirtyDirectories: Set<UInt64> = []

  /// Attaches `tree` as `user` and negotiates the connection version. The
  /// client must not have been used by another attachment.
  public init(client: NinePClient, user: [UInt8], tree: [UInt8] = [], maximumMessageBytes: Int = 64 * 1024)
    throws
  {
    self.client = client
    try client.version(maximumBytes: maximumMessageBytes, preferLinux: true)
    let qid = try client.attach(fid: 1, user: user, tree: tree)
    nodes[root] = Node(fid: 1, paths: [], qid: qid)
    idsByPath[qid.path] = root
  }

  public func fail() { broken = true }
  public func trim() {}

  private func failure(_ error: Error) -> FsFailure {
    if let clientError = error as? NinePClientError {
      switch clientError {
      case .remote(let bytes):
        let text = (String(validating: bytes, as: UTF8.self) ?? "").lowercased()
        if text.contains("not found") || text.contains("does not exist")
          || text.contains("no such")
        { return FsFailure(.notFound) }
        if text.contains("not a directory") { return FsFailure(.notDirectory) }
        if text.contains("not empty") { return FsFailure(.notEmpty) }
        if text.contains("exist") { return FsFailure(.exists) }
        if text.contains("permission") || text.contains("denied") { return FsFailure(.denied) }
        if text.contains("unsupported") || text.contains("not supported") {
          return FsFailure(.unsupported)
        }
        if text.contains("space") { return FsFailure(.noSpace) }
        return FsFailure(.io)
      case .remoteError(let errno):
        switch errno {
        case NinePL.enoent, NinePL.enodata: return FsFailure(.notFound)
        case NinePL.enotdir: return FsFailure(.notDirectory)
        case NinePL.eexist: return FsFailure(.exists)
        case NinePL.eperm: return FsFailure(.denied)
        case NinePL.enotempty: return FsFailure(.notEmpty)
        case NinePL.enospc: return FsFailure(.noSpace)
        case NinePL.enotsup: return FsFailure(.unsupported)
        case NinePL.einval: return FsFailure(.invalid)
        default: return FsFailure(.io)
        }
      case .partialWalk: return FsFailure(.notFound)
      case .invalid: return FsFailure(.invalid)
      case .transport, .malformed, .versionMismatch: return FsFailure(.io)
      }
    }
    return FsFailure(.io)
  }

  private func convert<T>(_ body: () throws -> T) throws -> T {
    do { return try body() } catch let failure as FsFailure {
      throw failure
    } catch {
      // A stream or framing failure makes the outcome of any in-flight 9P
      // transaction unknowable and this transport abstraction has no
      // reconnect/replay boundary. Stop the mount rather than continuing as
      // though the remote namespace were certainly unchanged.
      if let clientError = error as? NinePClientError,
        clientError == .transport || clientError == .malformed || clientError == .versionMismatch
      { fail() }
      throw failure(error)
    }
  }

  private func allocateFid() throws -> UInt32 {
    for _ in 0..<(UInt32.max - 2) {
      let fid = nextFid
      nextFid = nextFid &+ 1
      if nextFid == NineP.noFid || nextFid == 0 { nextFid = 2 }
      if !retainedFids.contains(fid), !activeFids.contains(fid) { return fid }
    }
    throw FsFailure(.noSpace)
  }

  private func node(_ id: UInt64) throws -> Node {
    guard !broken else { throw FsFailure(.io) }
    guard let node = nodes[id] else { throw FsFailure(.notFound) }
    return node
  }

  /// Answers the A.5 identity for a server qid. Qid paths are stable object
  /// identities in 9P, but they are opaque server numbers rather than safe
  /// volume-local ids. Allocate the public id independently and use the qid
  /// path only as the deduplication key.
  private func identity(for qid: NinePQid) -> UInt64 {
    if let existing = idsByPath[qid.path] { return existing }
    while nextNodeId == root || nodes[nextNodeId] != nil {
      nextNodeId &+= 1
      if nextNodeId == 0 { nextNodeId = 2 }
    }
    let id = nextNodeId
    nextNodeId &+= 1
    if nextNodeId == 0 { nextNodeId = 2 }
    idsByPath[qid.path] = id
    return id
  }

  private func remember(qid: NinePQid, fid: UInt32, parent: UInt64, name: [UInt8]) -> UInt64 {
    let id = identity(for: qid)
    let path = NodePath(parent: parent, name: name)
    if nodes[id] != nil {
      // Another fid can already name this object through a hard link in the
      // exported tree. Keep one live object fid and discard the duplicate,
      // but retain the exact alias: unlinkat/renameat operate on a link,
      // never on whichever name happened to be discovered first.
      if nodes[id]?.paths.contains(path) == false { nodes[id]?.paths.append(path) }
      if nodes[id]?.fid != fid { try? client.clunk(fid) }
      return id
    }
    nodes[id] = Node(fid: fid, paths: [path], qid: qid)
    retainedFids.insert(fid)
    return id
  }

  /// Acquires the fid of exactly `parent/name`. Operations that remove or
  /// rename a link must use this path fid rather than whichever fid first
  /// discovered the object: hard links share object identity but not names.
  private func pathFid(parent: UInt64, name: [UInt8]) throws -> UInt32 {
    let base = try node(parent)
    let fid = try allocateFid()
    do {
      _ = try client.walk(fid: base.fid, newfid: fid, components: [name])
      return fid
    } catch {
      try? client.clunk(fid)
      throw error
    }
  }

  private func forgetPath(id: UInt64, parent: UInt64, name: [UInt8]) {
    nodes[id]?.paths.removeAll { $0.parent == parent && $0.name == name }
  }

  /// Answers whether `start` is `ancestor` or one of its descendants in the
  /// exported directory tree. Directories cannot be hard-linked in the A.5
  /// namespace, so the exact path lineage this volume maintains is complete;
  /// every ancestor had to be published before a descendant id could be used
  /// in a request. The node-count bound turns cache corruption into failure
  /// rather than an unbounded loop.
  private func lineageContains(_ ancestor: UInt64, start: UInt64) throws -> Bool {
    var current = start
    for _ in 0...nodes.count {
      if current == ancestor { return true }
      if current == root { return false }
      guard let path = nodes[current]?.paths.first else { throw FsFailure(.io) }
      current = path.parent
    }
    throw FsFailure(.io)
  }

  private func replacePath(
    id: UInt64, parent: UInt64, name: [UInt8], destination: UInt64, newName: [UInt8]
  ) {
    forgetPath(id: id, parent: parent, name: name)
    let replacement = NodePath(parent: destination, name: newName)
    if nodes[id]?.paths.contains(replacement) == false { nodes[id]?.paths.append(replacement) }
  }

  private func cloneForOpen(_ id: UInt64, mode: UInt8, append: Bool = false) throws -> (
    UInt32, NinePOpened
  ) {
    let source = try node(id)
    let fid = try allocateFid()
    do {
      _ = try client.walk(fid: source.fid, newfid: fid, components: [])
      let opened: NinePOpened
      if client.dialect == .linux {
        opened = try client.lopen(
          fid, flags: UInt32(mode) | (append ? NinePL.openAppend : 0))
      } else {
        opened = try client.open(fid, mode: mode)
      }
      return (fid, opened)
    } catch {
      try? client.clunk(fid)
      throw error
    }
  }

  private func entry(for stat: NinePStat, id: UInt64, name: [UInt8]) -> FsEntry? {
    let type: FsNodeType
    if stat.mode & NineP.dmDir != 0 { type = .directory } else if stat.mode & NineP.dmSymlink != 0 {
      type = .symlink
    } else { type = .file }
    return FsEntry(id: id, size: stat.length, type: type, name: name)
  }

  private func entry(for stat: NinePLAttributes, id: UInt64, name: [UInt8]) -> FsEntry? {
    let type: FsNodeType
    if stat.mode & NinePL.typeMask == NinePL.typeDirectory { type = .directory }
    else if stat.mode & NinePL.typeMask == NinePL.typeSymlink
      || stat.qid.type & NinePL.qidSymlink != 0
    { type = .symlink } else { type = .file }
    return FsEntry(id: id, size: stat.size, type: type, name: name)
  }

  private func directoryTarget(_ id: UInt64, name: [UInt8]) throws -> (
    size: UInt64, type: FsNodeType, qidPath: UInt64
  ) {
    if client.dialect == .linux {
      let stat = try client.getattr(node(id).fid)
      guard let entry = entry(for: stat, id: id, name: name) else { throw FsFailure(.invalid) }
      return (stat.size, entry.type, stat.qid.path)
    }
    let stat = try client.stat(node(id).fid)
    guard let entry = entry(for: stat, id: id, name: name) else { throw FsFailure(.invalid) }
    return (stat.length, entry.type, stat.qid.path)
  }

  public func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    try convert {
      guard !name.isEmpty, name.count <= FsEntry.maximumNameBytes, !name.contains(0),
        !name.contains(0x2f), name != [46], name != [46, 46]
      else { throw FsFailure(.invalid) }
      let base = try node(parent)
      let fid = try allocateFid()
      do {
        let qids = try client.walk(fid: base.fid, newfid: fid, components: [name])
        guard let qid = qids.last else { throw FsFailure(.notFound) }
        return remember(qid: qid, fid: fid, parent: parent, name: name)
      } catch {
        try? client.clunk(fid)
        throw error
      }
    }
  }

  public func attributes(_ id: UInt64) throws -> FsEntry {
    try convert {
      let node = try node(id)
      if client.dialect == .linux {
        let stat = try client.getattr(node.fid)
        guard let entry = entry(for: stat, id: id, name: node.name) else {
          throw FsFailure(.invalid)
        }
        return entry
      }
      let stat = try client.stat(node.fid)
      guard let entry = entry(for: stat, id: id, name: node.name) else {
        throw FsFailure(.invalid)
      }
      return entry
    }
  }

  /// Reads a whole directory through a cloned read fid and decodes 9P's
  /// packed stat records. The cache is invalidated by every mutation under
  /// the directory. Remote servers do not provide change notifications in
  /// base 9P, so this cache is a performance cache rather than a coherence
  /// protocol and may be bypassed by constructing a fresh server/volume.
  private func scan(_ id: UInt64) throws -> [FsEntry] {
    if let cached = directoryCache[id] { return cached }
    let directory = try node(id)
    var entries: [FsEntry] = []
    if client.dialect == .linux {
      let attributes = try client.getattr(directory.fid)
      guard attributes.mode & NinePL.typeMask == NinePL.typeDirectory else {
        throw FsFailure(.notDirectory)
      }
      let (fid, opened) = try cloneForOpen(id, mode: NineP.oRead)
      activeFids.insert(fid)
      defer {
        activeFids.remove(fid)
        try? client.clunk(fid)
      }
      var offset: UInt64 = 0
      let chunk = max(1, min(client.maximumMessageBytes - 15, opened.ioUnit == 0 ? 8192 : Int(opened.ioUnit)))
      while true {
        let fragment = try client.readdir(fid: fid, offset: offset, count: chunk)
        if fragment.isEmpty { break }
        for item in fragment {
          offset = max(offset, item.nextOffset)
          if item.name != [46], item.name != [46, 46] {
            // Treaddir carries type/qid but no length. A zero or stale size
            // would be wire-visible misinformation, so acquire the child fid
            // and use the dialect's native getattr for the exact entry. The
            // acquired unopened fid becomes the volume's normal node fid.
            let childFid = try allocateFid()
            do {
              _ = try client.walk(fid: directory.fid, newfid: childFid, components: [item.name])
              let stat = try client.getattr(childFid)
              let nodeId = remember(qid: stat.qid, fid: childFid, parent: id, name: item.name)
              if let entry = entry(for: stat, id: nodeId, name: item.name) {
                entries.append(entry)
              }
            } catch {
              try? client.clunk(childFid)
              throw error
            }
          }
        }
      }
    } else {
      let stat = try client.stat(directory.fid)
      guard stat.mode & NineP.dmDir != 0 else { throw FsFailure(.notDirectory) }
      let (fid, opened) = try cloneForOpen(id, mode: NineP.oRead)
      activeFids.insert(fid)
      defer {
        activeFids.remove(fid)
        try? client.clunk(fid)
      }
      let chunk = max(
        1, min(client.maximumMessageBytes - 11, opened.ioUnit == 0 ? 8192 : Int(opened.ioUnit)))
      var offset: UInt64 = 0
      while true {
        let bytes = try client.read(fid: fid, offset: offset, count: chunk)
        if bytes.isEmpty { break }
        offset += UInt64(bytes.count)
        var at = 0
        while at < bytes.count {
          let (item, used) = try NinePWire.statFromDirectory(bytes, at: at)
          at += used
          // 9P servers may export dot entries. They are navigation artifacts,
          // not A.5 names, so they are omitted rather than surfacing as
          // malformed entries.
          if item.name != [46], item.name != [46, 46] {
            // Directory stat records carry no fid. Acquire the child's
            // unopened fid now so the id enumerated here is a real A.5 node
            // the caller can use without a second lookup; publishing an
            // otherwise unknowable qid number would be a dangling node id.
            let childFid = try allocateFid()
            do {
              _ = try client.walk(fid: directory.fid, newfid: childFid, components: [item.name])
              let nodeId = remember(qid: item.qid, fid: childFid, parent: id, name: item.name)
              if let entry = entry(for: item, id: nodeId, name: item.name) {
                entries.append(entry)
              }
            } catch {
              try? client.clunk(childFid)
              throw error
            }
          }
        }
        guard at == bytes.count else { throw FsFailure(.io) }
      }
    }
    directoryCache[id] = entries
    return entries
  }

  public func entry(parent: UInt64, index: UInt64) throws -> FsEntry? {
    try convert {
      let entries = try scan(parent)
      guard index < UInt64(entries.count) else { return nil }
      return entries[Int(index)]
    }
  }

  public func read(_ id: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    try convert {
      guard count >= 0 else { throw FsFailure(.invalid) }
      let (length, type, _) = try directoryTarget(id, name: node(id).name)
      // A symlink's bytes are link metadata, not file contents; they are
      // available only through readLink so opening one cannot follow or
      // corrupt whatever the target bytes happen to name.
      guard type == .file else { throw FsFailure(.invalid) }
      if offset >= length { return [] }
      let wanted = min(UInt64(count), length - offset)
      let (fid, opened) = try cloneForOpen(id, mode: NineP.oRead)
      activeFids.insert(fid)
      defer {
        activeFids.remove(fid)
        try? client.clunk(fid)
      }
      let messageLimit = UInt64(max(1, client.maximumMessageBytes - 11))
      let ioLimit = opened.ioUnit == 0 ? wanted : UInt64(opened.ioUnit)
      var result: [UInt8] = []
      while UInt64(result.count) < wanted {
        let remaining = wanted - UInt64(result.count)
        let maximum = min(messageLimit, ioLimit, remaining)
        guard maximum != 0 else { break }
        let piece = try client.read(
          fid: fid, offset: offset + UInt64(result.count), count: Int(maximum))
        if piece.isEmpty { break }
        result += piece
        // A short nonzero 9P read is not defined as EOF. Continue while it
        // makes progress; only an empty read ends the answer early.
      }
      return result
    }
  }

  /// Writes bytes at an explicit position or at A.5's server-atomic append
  /// sentinel. 9P2000.L append uses the operation fid's Linux `O_APPEND`
  /// mode and at most one wire write, so no client-read EOF is the position
  /// authority and no append prefix can be followed by a second interleavable
  /// transaction. Base 9P2000 has no transaction with that meaning, so a
  /// non-empty append answers unsupported rather than racing a stat-then-
  /// write emulation.
  public func write(_ id: UInt64, offset writeOffset: UInt64, bytes: [UInt8]) throws -> Int {
    try convert {
      let append = writeOffset == .max
      // A positional range may end at the maximum representable file size,
      // never cross it. Validate before resolving or opening the object so
      // an unrepresentable range cannot publish a prefix.
      guard append || bytes.isEmpty || UInt64(bytes.count) <= .max - writeOffset
      else { throw FsFailure(.invalid) }
      let (length, type, _) = try directoryTarget(id, name: node(id).name)
      guard type == .file else { throw FsFailure(.invalid) }
      if append, !bytes.isEmpty, client.dialect != .linux {
        // Base 9P has neither an append open mode nor an append write
        // transaction. Reading a length first and writing there is a race
        // with every other writer, so it is not the server-atomic append
        // A.5 names. A zero-length append is already the final state.
        throw FsFailure(.unsupported)
      }
      if bytes.isEmpty { return 0 }
      let at = append ? length : writeOffset
      let (fid, opened) = try cloneForOpen(id, mode: NineP.oWrite, append: append)
      defer { try? client.clunk(fid) }
      let room = max(1, client.maximumMessageBytes - 23)
      let maximum = max(1, min(room, opened.ioUnit == 0 ? Int.max : Int(opened.ioUnit)))
      if append, bytes.count > maximum {
        // A.5 append is one atomic server mutation. 9P has no writev
        // transaction, so splitting this input would publish an append
        // prefix. Refuse before the first byte instead.
        throw FsFailure(.noSpace)
      }
      var done = 0
      while done < bytes.count {
        let count = min(maximum, bytes.count - done)
        let piece = Array(bytes[done..<(done + count)])
        let written = try client.write(
          fid: fid, offset: append ? at : at + UInt64(done), bytes: piece)
        guard written <= piece.count else {
          fail()
          throw FsFailure(.io)
        }
        guard written != 0 else { throw FsFailure(.io) }
        done += written
        if append {
          // The single O_APPEND write is the whole indivisible operation. A
          // short answer already mutated the remote file but is not the
          // requested append; issuing a second write would let another
          // append interleave, so the mount becomes terminal instead.
          guard written == piece.count else {
            wrote = true
            fail()
            throw FsFailure(.io)
          }
        } else if written < piece.count { break }
        if append { break }
      }
      wrote = wrote || done != 0
      if done != 0 {
        dirtyFiles.insert(id)
        dirtyDirectories.insert(try node(id).parent)
      }
      return done
    }
  }

  public func resize(_ id: UInt64, to size: UInt64) throws {
    try convert {
      if client.dialect == .linux {
        let stat = try client.getattr(node(id).fid)
        guard stat.mode & NinePL.typeMask == NinePL.typeRegular else { throw FsFailure(.invalid) }
        try client.setattrSize(node(id).fid, size: size)
      } else {
        let stat = try client.stat(node(id).fid)
        guard stat.mode & NineP.dmDir == 0, stat.mode & NineP.dmSymlink == 0 else {
          throw FsFailure(.invalid)
        }
        try client.wstat(node(id).fid, stat: .resizeOnly(to: size))
      }
      wrote = true
      dirtyFiles.insert(id)
      dirtyDirectories.insert(try node(id).parent)
    }
  }

  public func create(parent: UInt64, name: [UInt8], directory: Bool) throws -> UInt64 {
    try convert {
      guard !name.isEmpty, name.count <= FsEntry.maximumNameBytes, !name.contains(0),
        !name.contains(0x2f), name != [46], name != [46, 46]
      else { throw FsFailure(.invalid) }
      let base = try node(parent)
      let (_, baseType, _) = try directoryTarget(parent, name: base.name)
      guard baseType == .directory else { throw FsFailure(.notDirectory) }
      do {
        _ = try lookup(parent: parent, name: name)
        throw FsFailure(.exists)
      } catch let failure as FsFailure {
        guard failure.status == .notFound else { throw failure }
      }

      let createFid = try allocateFid()
      do {
        _ = try client.walk(fid: base.fid, newfid: createFid, components: [])
        let qid: NinePQid
        if client.dialect == .linux {
          if directory {
            qid = try client.mkdir(fid: createFid, name: name, mode: 0o755)
            try client.clunk(createFid)
          } else {
            let opened = try client.lcreate(
              fid: createFid, name: name,
              flags: UInt32(NineP.oReadWrite) | NinePL.openCreate | NinePL.openExclusive,
              mode: 0o644)
            qid = opened.qid
            try client.clunk(createFid)
          }
        } else {
          let permissions = directory ? NineP.dmDir | 0o755 : 0o644
          let opened = try client.create(
            fid: createFid, name: name, permissions: permissions,
            mode: directory ? NineP.oRead : NineP.oReadWrite)
          qid = opened.qid
          // The create fid is now open. Close it, then acquire the normal
          // unopened fid representation used throughout this volume.
          try client.clunk(createFid)
        }
        let fid = try allocateFid()
        do {
          _ = try client.walk(fid: base.fid, newfid: fid, components: [name])
          let id = remember(qid: qid, fid: fid, parent: parent, name: name)
          directoryCache[parent] = nil
          wrote = true
          dirtyDirectories.insert(parent)
          return id
        } catch {
          try? client.clunk(fid)
          throw error
        }
      } catch {
        try? client.clunk(createFid)
        throw error
      }
    }
  }

  public func remove(parent: UInt64, name: [UInt8]) throws {
    try convert {
      let id = try lookup(parent: parent, name: name)
      if client.dialect == .linux {
        // Tunlinkat names the exact directory entry. Tremove would instead
        // remove whichever path the object's canonical fid was first walked
        // through, which is observable and wrong for a hard-linked file.
        // The canonical object fid survives unlinkat, so an already known
        // A.5 node remains usable after its last name disappears.
        let (_, type, _) = try directoryTarget(id, name: node(id).name)
        try client.unlinkat(from: node(parent).fid, name: name, directoryTarget: type == .directory)
      } else {
        // Base 9P has only Tremove, which acts on a fid's path. Reacquire
        // the fid of the exact requested link and remove that fid; the
        // canonical object fid remains open, preserving access to an
        // already named node even when this was its last link.
        let exact = try pathFid(parent: parent, name: name)
        // Tremove is also a clunk: the server consumes the exact path fid
        // whether removal succeeds or answers an error. Sending a second
        // clunk would misuse the fid namespace.
        try client.remove(exact)
      }
      forgetPath(id: id, parent: parent, name: name)
      directoryCache[parent] = nil
      wrote = true
      dirtyDirectories.insert(parent)
    }
  }

  public func rename(
    parent: UInt64, name: [UInt8], to destination: UInt64, newName: [UInt8], mode: FsRenameMode
  ) throws {
    try convert {
      if client.dialect != .linux, parent != destination { throw FsFailure(.unsupported) }
      guard !newName.isEmpty, newName.count <= FsEntry.maximumNameBytes, !newName.contains(0),
        !newName.contains(0x2f), newName != [46], newName != [46, 46]
      else { throw FsFailure(.invalid) }
      let exactSameLink = parent == destination && name == newName
      if exactSameLink {
        // Renaming one exact link onto itself is already in its only final
        // state. That no-op needs no rename operation the dialect may lack,
        // but it is not proof that the destination was absent for no-replace:
        // the occupied destination still makes that mode fail. Prove the
        // source exists before answering either way.
        _ = try lookup(parent: parent, name: name)
        guard mode != .noReplace else { throw FsFailure(.exists) }
        return
      }
      if mode == .exchange { throw FsFailure(.unsupported) }
      if client.dialect == .linux, mode == .noReplace {
        // 9P2000.L renameat has no noreplace flag. A lookup precheck would
        // still let a concurrent server-side creation be silently replaced.
        throw FsFailure(.unsupported)
      }
      let id = try lookup(parent: parent, name: name)
      let sourceIsDirectory = try node(id).qid.type & 0x80 != 0
      var displaced: UInt64?
      var destinationExists = false
      var destinationIsDirectory = false
      do {
        let existing = try lookup(parent: destination, name: newName)
        destinationExists = true
        destinationIsDirectory = try node(existing).qid.type & 0x80 != 0
        if mode == .noReplace { throw FsFailure(.exists) }
        if client.dialect != .linux {
          // Base 9P wstat refuses an existing final name. Removing it first
          // would create a client-side window in which neither name referred
          // to the destination, so replace cannot be emulated atomically.
          // This remains true when both names are hard links to one object:
          // the correct replace removes only the source link, but wstat has
          // no transaction that can express it while the final name exists.
          throw FsFailure(.unsupported)
        }
        // A distinct object occupying the destination loses that path. When
        // both names already denote the source object, replace instead only
        // unlinks the source name; the destination path must stay attached.
        if existing != id { displaced = existing }
      } catch let failure as FsFailure {
        // Absence admits the rename. Any other answer is not absence: an
        // I/O or framing failure cannot prove that no destination will be
        // displaced, so the operation must stop before its mutating wstat.
        guard failure.status == .notFound else { throw failure }
        if client.dialect != .linux, mode == .replace {
          throw FsFailure(.unsupported)
        }
      }
      // A.5 rename is not POSIX renameat verbatim: replace never displaces
      // a directory, and a directory may move only to an absent destination.
      // The wire operation is still the server's atomic rename; these type
      // facts are proved before it is issued rather than inferred from a
      // failure string afterwards.
      if destinationExists, sourceIsDirectory || destinationIsDirectory {
        throw FsFailure(.unsupported)
      }
      if !destinationExists, client.dialect == .linux, sourceIsDirectory,
        try lineageContains(id, start: destination)
      {
        // Moving a directory beneath itself would turn the exported tree
        // into a cycle. 9P2000.L renameat may be implemented by a server
        // with POSIX-like ancestry rules, but A.5 requires this proof of
        // every server and the volume's exact lineage already carries it.
        throw FsFailure(.unsupported)
      }
      if client.dialect == .linux {
        // Renameat names the exact source link in both the same-directory
        // and cross-directory cases. Trename starts from the object fid,
        // which for a hard-linked file may have been walked through another
        // name and would rename the wrong directory entry.
        try client.renameat(
          from: node(parent).fid, name: name, to: node(destination).fid, newName: newName)
      } else {
        // Base 9P expresses rename as wstat of the final component. Use the
        // exact source path fid for the same hard-link reason, then close
        // that temporary fid; the operation itself is one server metadata
        // transaction, never a client-side copy/remove window.
        let exact = try pathFid(parent: parent, name: name)
        do {
          try client.wstat(exact, stat: .renameOnly(to: newName))
          try client.clunk(exact)
        } catch {
          try? client.clunk(exact)
          throw error
        }
      }
      if let displaced { forgetPath(id: displaced, parent: destination, name: newName) }
      replacePath(id: id, parent: parent, name: name, destination: destination, newName: newName)
      directoryCache[parent] = nil
      directoryCache[destination] = nil
      wrote = true
      dirtyDirectories.insert(parent)
      dirtyDirectories.insert(destination)
    }
  }

  /// Validates one A.5 name or link target component carrier. Names are
  /// exact byte strings without slash or NUL; the dot names are navigation
  /// artifacts, never creatable entries.
  private static func validName(_ name: [UInt8]) -> Bool {
    !name.isEmpty && name.count <= FsEntry.maximumNameBytes && !name.contains(0)
      && !name.contains(0x2f) && name != [46] && name != [46, 46]
  }

  /// Validates one extended-attribute name. 9P2000.L carries the Linux
  /// `user.`/`system.` style dotted byte names opaquely; the volume's own
  /// rules are only nonemptiness, no NUL and the protocol string bound.
  private static func validXattrName(_ name: [UInt8]) -> Bool {
    !name.isEmpty && name.count <= 255 && !name.contains(0)
  }

  public func link(_ id: UInt64, into directory: UInt64, name: [UInt8]) throws {
    try convert {
      // Base 9P2000 has no link operation; only the negotiated Linux
      // dialect can perform one as a single server metadata transaction.
      guard client.dialect == .linux else { throw FsFailure(.unsupported) }
      guard Self.validName(name) else { throw FsFailure(.invalid) }
      let source = try node(id)
      let sourceStat = try client.getattr(source.fid)
      guard sourceStat.mode & NinePL.typeMask != NinePL.typeDirectory,
        sourceStat.mode & NinePL.typeMask != NinePL.typeSymlink,
        sourceStat.qid.type & NinePL.qidSymlink == 0
      else { throw FsFailure(.invalid) }
      let destination = try node(directory)
      let destinationStat = try client.getattr(destination.fid)
      guard destinationStat.mode & NinePL.typeMask == NinePL.typeDirectory else {
        throw FsFailure(.notDirectory)
      }
      do {
        _ = try lookup(parent: directory, name: name)
        throw FsFailure(.exists)
      } catch let failure as FsFailure {
        guard failure.status == .notFound else { throw failure }
      }
      try client.link(source.fid, into: destination.fid, name: name)
      let alias = NodePath(parent: directory, name: name)
      if nodes[id]?.paths.contains(alias) == false { nodes[id]?.paths.append(alias) }
      directoryCache[directory] = nil
      wrote = true
      dirtyDirectories.insert(directory)
    }
  }

  public func symbolicLink(parent: UInt64, name: [UInt8], target: [UInt8]) throws -> UInt64 {
    try convert {
      guard client.dialect == .linux else { throw FsFailure(.unsupported) }
      guard Self.validName(name), !target.isEmpty, target.count <= 4096, !target.contains(0)
      else { throw FsFailure(.invalid) }
      let base = try node(parent)
      let baseStat = try client.getattr(base.fid)
      guard baseStat.mode & NinePL.typeMask == NinePL.typeDirectory else {
        throw FsFailure(.notDirectory)
      }
      do {
        _ = try lookup(parent: parent, name: name)
        throw FsFailure(.exists)
      } catch let failure as FsFailure {
        guard failure.status == .notFound else { throw failure }
      }
      // Tsymlink never resolves the target, exactly matching the A.5 rule
      // that link contents are opaque bytes for the kernel's resolver.
      let qid = try client.symlink(in: base.fid, name: name, target: target)
      let fid = try allocateFid()
      do {
        _ = try client.walk(fid: base.fid, newfid: fid, components: [name])
        let id = remember(qid: qid, fid: fid, parent: parent, name: name)
        directoryCache[parent] = nil
        wrote = true
        dirtyDirectories.insert(parent)
        return id
      } catch {
        try? client.clunk(fid)
        throw error
      }
    }
  }

  public func readLink(_ id: UInt64) throws -> [UInt8] {
    try convert {
      guard client.dialect == .linux else { throw FsFailure(.unsupported) }
      let target = try node(id)
      let stat = try client.getattr(target.fid)
      guard stat.mode & NinePL.typeMask == NinePL.typeSymlink
        || stat.qid.type & NinePL.qidSymlink != 0
      else { throw FsFailure(.invalid) }
      // Treadlink reads the unopened symlink fid itself. The answer is the
      // opaque target bytes; this volume never opens what they name.
      return try client.readlink(target.fid)
    }
  }

  /// Reads the whole contents of one xattr walk fid. The fid is not open in
  /// the 9P sense: xattr fids answer ordinary reads directly, and a short
  /// read is a fragment boundary rather than end of data, so the exact
  /// advertised size is accumulated before the fid is clunked.
  private func readXattrFid(_ xfid: UInt32, size: UInt64) throws -> [UInt8] {
    var result: [UInt8] = []
    let room = max(1, client.maximumMessageBytes - 11)
    while UInt64(result.count) < size {
      let wanted = min(UInt64(room), size - UInt64(result.count))
      let piece = try client.read(fid: xfid, offset: UInt64(result.count), count: Int(wanted))
      if piece.isEmpty {
        // The server advertised a size in Rxattrwalk; ending early means
        // the value cannot be known exactly, which is damage rather than a
        // short attribute.
        throw FsFailure(.io)
      }
      result += piece
    }
    return result
  }

  public func getXattr(_ id: UInt64, name: [UInt8]) throws -> [UInt8] {
    try convert {
      guard client.dialect == .linux else { throw FsFailure(.unsupported) }
      guard Self.validXattrName(name) else { throw FsFailure(.invalid) }
      let source = try node(id)
      let xfid = try allocateFid()
      do {
        let size = try client.xattrwalk(from: source.fid, to: xfid, name: name)
        guard size <= NinePL.xattrSizeMax else { throw NinePClientError.malformed }
        let value = try readXattrFid(xfid, size: size)
        try client.clunk(xfid)
        return value
      } catch {
        try? client.clunk(xfid)
        throw error
      }
    }
  }

  public func setXattr(_ id: UInt64, name: [UInt8], value: [UInt8]) throws {
    try convert {
      guard client.dialect == .linux else { throw FsFailure(.unsupported) }
      guard Self.validXattrName(name) else { throw FsFailure(.invalid) }
      // In 9P2000.L a zero-length xattrcreate is removal, not an empty
      // value: Linux's removexattr and an empty-value setxattr both carry
      // only the same size word. Sending one for the other would silently
      // change meaning. Values beyond QEMU/Linux's 64 KiB xattr ceiling are
      // likewise unrepresentable; both cases are honestly unsupported here.
      guard !value.isEmpty, UInt64(value.count) <= NinePL.xattrSizeMax else {
        throw FsFailure(.unsupported)
      }
      let source = try node(id)
      // Txattrcreate repurposes the fid itself, so it must act on a clone:
      // the volume's unopened node fid stays valid whatever happens next.
      let xfid = try allocateFid()
      do {
        _ = try client.walk(fid: source.fid, newfid: xfid, components: [])
        try client.xattrcreate(fid: xfid, name: name, size: UInt64(value.count))
        // The server applies the attribute only when the fid is clunked
        // after exactly the advertised byte count arrived; a failure
        // part-way therefore publishes nothing rather than a value prefix.
        let room = max(1, client.maximumMessageBytes - 23)
        var done = 0
        while done < value.count {
          let count = min(room, value.count - done)
          let piece = Array(value[done..<(done + count)])
          let written = try client.write(fid: xfid, offset: UInt64(done), bytes: piece)
          guard written != 0, written <= piece.count else { throw FsFailure(.io) }
          // Staged xattr writes are positioned rather than append authority,
          // so a short answer can be continued exactly at the next byte.
          done += written
        }
        try client.clunk(xfid)
        wrote = true
        dirtyFiles.insert(id)
      } catch {
        // Clunking an incomplete xattr stream discards it by protocol rule.
        try? client.clunk(xfid)
        throw error
      }
    }
  }

  public func listXattr(_ id: UInt64) throws -> [[UInt8]] {
    try convert {
      guard client.dialect == .linux else { throw FsFailure(.unsupported) }
      let source = try node(id)
      let xfid = try allocateFid()
      do {
        // An empty walk name selects the attribute-list pseudo-value in
        // Linux listxattr format: exact name bytes, each terminated by NUL.
        // It is not a sequence of 9P length-prefixed strings. A truncated
        // final name, an empty name or a duplicate cannot represent one
        // exact attribute set and is wire damage rather than an empty or
        // approximate list.
        let size = try client.xattrwalk(from: source.fid, to: xfid, name: [])
        let packed = try readXattrFid(xfid, size: size)
        try client.clunk(xfid)
        var names: [[UInt8]] = []
        var seen: Set<[UInt8]> = []
        var start = 0
        for index in packed.indices where packed[index] == 0 {
          guard index > start, index - start <= 255 else { throw NinePClientError.malformed }
          let name = Array(packed[start..<index])
          guard seen.insert(name).inserted else { throw NinePClientError.malformed }
          names.append(name)
          start = index + 1
        }
        guard start == packed.count else { throw NinePClientError.malformed }
        return names
      } catch {
        try? client.clunk(xfid)
        throw error
      }
    }
  }

  /// Removes one attribute using 9P2000.L's zero-length Txattrcreate
  /// removal idiom. As with a write stream the fid must be a disposable
  /// clone because xattrcreate repurposes it in place; the clunk is the
  /// server metadata transaction, so a failed clone publishes nothing.
  public func removeXattr(_ id: UInt64, name: [UInt8]) throws {
    try convert {
      guard client.dialect == .linux else { throw FsFailure(.unsupported) }
      guard Self.validXattrName(name) else { throw FsFailure(.invalid) }
      let source = try node(id)
      let xfid = try allocateFid()
      do {
        _ = try client.walk(fid: source.fid, newfid: xfid, components: [])
        try client.xattrcreate(fid: xfid, name: name, size: 0)
        try client.clunk(xfid)
        wrote = true
        dirtyFiles.insert(id)
      } catch {
        try? client.clunk(xfid)
        throw error
      }
    }
  }

  public func sync() throws {
    try convert {
      guard client.dialect == .linux else {
        // Base 9P has no fsync transaction, and this client keeps no write
        // cache of its own, so unsupported is the truthful answer there.
        throw FsFailure(.unsupported)
      }
      // The client performs no write caching, but the server may. Commit
      // every file this mount wrote or resized and every directory whose
      // metadata it changed. Fsync is per-fid in 9P2000.L; a server that
      // cannot honestly commit one answers Rlerror and nothing is cleared.
      for id in dirtyFiles {
        if let target = nodes[id] { try client.fsync(target.fid) }
      }
      for id in dirtyDirectories {
        if let target = nodes[id] { try client.fsync(target.fid) }
      }
      dirtyFiles.removeAll()
      dirtyDirectories.removeAll()
    }
  }

  public func statistics() throws -> FsVolumeStatistics {
    try convert {
      guard client.dialect == .linux else {
        // Base 9P2000 cannot query capacity or free space. Zero or invented
        // capacity would violate the A.5 statistics contract.
        throw FsFailure(.unsupported)
      }
      let stat = try client.statfs(node(root).fid)
      let blockBytes = UInt64(stat.blockBytes)
      guard blockBytes.nonzeroBitCount == 1,
        let statistics = FsVolumeStatistics(
          blockBytes: blockBytes, totalBlocks: stat.blocks,
          freeBlocks: stat.freeBlocks, availableBlocks: stat.availableBlocks,
          totalNodes: max(1, stat.files), freeNodes: min(max(1, stat.files), stat.freeFiles),
          flags: 0, maxNameBytes: UInt64(stat.maximumNameBytes))
      else { throw FsFailure(.io) }
      return statistics
    }
  }
}

/// A.5 request handler/server aliases for one mounted 9P network volume.
/// The transport owner decides authentication, encryption, reconnect and
/// network endpoint policy before constructing the volume.
public typealias NinePRequestHandler = WritableRequestHandler<NinePVolume>
public typealias NinePFileServer = FsRequestServer<NinePRequestHandler>
