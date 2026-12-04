// The folder service behind virtio-fs (§24.3 "Host folders the user granted
// through the picker"): a FUSE 7.34 server over one granted folder. The
// guest names files only by node identifiers this service gave it and by
// single name components beneath them; the volume below never sees a path.
// Nodes and handles are bounded tables with constant-cost access, so a
// request costs what it reads or writes whatever the session has open.

/// A positive Linux errno value, as the FUSE wire carries it.
public struct TvmmFolderError: Error, Equatable, Sendable {
  public let errno: UInt32
  public init(_ errno: UInt32) { self.errno = errno }

  public static let notPermitted = Self(1)
  public static let noEntry = Self(2)
  public static let io = Self(5)
  public static let badHandle = Self(9)
  public static let exists = Self(17)
  public static let notDirectory = Self(20)
  public static let isDirectory = Self(21)
  public static let invalid = Self(22)
  public static let tableFull = Self(23)
  public static let readOnly = Self(30)
  public static let nameTooLong = Self(36)
  public static let notImplemented = Self(38)
}

/// What a file is, whatever name reaches it: two entries with one identity
/// are one node to the guest.
public struct TvmmFolderIdentity: Hashable, Sendable {
  public let device: UInt64
  public let inode: UInt64
  public init(device: UInt64, inode: UInt64) {
    self.device = device
    self.inode = inode
  }
}

public struct TvmmFolderAttributes: Equatable, Sendable {
  public var inode: UInt64 = 0
  public var size: UInt64 = 0
  public var blocks: UInt64 = 0
  public var accessed: (seconds: UInt64, nanoseconds: UInt32) = (0, 0)
  public var modified: (seconds: UInt64, nanoseconds: UInt32) = (0, 0)
  public var changed: (seconds: UInt64, nanoseconds: UInt32) = (0, 0)
  /// File type and permission bits, as Linux's `st_mode`.
  public var mode: UInt32 = 0
  public var links: UInt32 = 1
  public var device: UInt32 = 0
  public var blockSize: UInt32 = 4096
  public init() {}

  public static func == (a: Self, b: Self) -> Bool {
    a.inode == b.inode && a.size == b.size && a.blocks == b.blocks && a.accessed == b.accessed
      && a.modified == b.modified && a.changed == b.changed && a.mode == b.mode
      && a.links == b.links && a.device == b.device && a.blockSize == b.blockSize
  }

  public var isDirectory: Bool { mode & 0o170000 == 0o040000 }
  public var isRegular: Bool { mode & 0o170000 == 0o100000 }
}

/// A file the volume found or made: `object` is the volume's hold on it,
/// kept until `release`.
public struct TvmmFolderEntry: Sendable {
  public let object: UInt64
  public let identity: TvmmFolderIdentity
  public let attributes: TvmmFolderAttributes
  public init(object: UInt64, identity: TvmmFolderIdentity, attributes: TvmmFolderAttributes) {
    self.object = object
    self.identity = identity
    self.attributes = attributes
  }
}

public enum TvmmFolderTime: Equatable, Sendable {
  case keep, now
  case set(seconds: UInt64, nanoseconds: UInt32)
}

public struct TvmmFolderChange: Equatable, Sendable {
  public var mode: UInt32?
  public var size: UInt64?
  public var accessed = TvmmFolderTime.keep
  public var modified = TvmmFolderTime.keep
  public init() {}
}

public struct TvmmFolderAccess: Equatable, Sendable {
  public var read: Bool
  public var write: Bool
  public var truncate: Bool
  public init(read: Bool, write: Bool, truncate: Bool) {
    self.read = read
    self.write = write
    self.truncate = truncate
  }
}

public struct TvmmFolderDirectoryEntry: Equatable, Sendable {
  public let name: [UInt8]
  public let inode: UInt64
  /// Linux's `d_type`.
  public let type: UInt32
  /// Where the entry after this one is read from.
  public let next: UInt64
  public init(name: [UInt8], inode: UInt64, type: UInt32, next: UInt64) {
    self.name = name
    self.inode = inode
    self.type = type
    self.next = next
  }
}

public struct TvmmFolderStatistics: Equatable, Sendable {
  public var blocks: UInt64 = 0
  public var freeBlocks: UInt64 = 0
  public var availableBlocks: UInt64 = 0
  public var files: UInt64 = 0
  public var freeFiles: UInt64 = 0
  public var blockSize: UInt32 = 4096
  public var nameLimit: UInt32 = 255
  public var fragmentSize: UInt32 = 4096
  public init() {}
}

public enum TvmmFolderNodeKind: Equatable, Sendable { case regular, fifo, socket }

/// One granted folder. Every `object` and `handle` is one the volume gave
/// out and has not been told to release; a name is one component, already
/// checked: not empty, no separator, neither `.` nor `..`. The volume never
/// follows a link the folder holds, so nothing it reaches is outside the
/// folder.
public protocol TvmmFolderVolume: AnyObject {
  /// The folder itself; never released.
  var root: UInt64 { get }
  func attributes(_ object: UInt64) -> Result<TvmmFolderAttributes, TvmmFolderError>
  func lookup(_ parent: UInt64, _ name: [UInt8]) -> Result<TvmmFolderEntry, TvmmFolderError>
  func release(_ object: UInt64)
  func change(_ object: UInt64, handle: UInt64?, _ change: TvmmFolderChange)
    -> Result<TvmmFolderAttributes, TvmmFolderError>
  func readLink(_ object: UInt64) -> Result<[UInt8], TvmmFolderError>
  func makeDirectory(_ parent: UInt64, _ name: [UInt8], mode: UInt32)
    -> Result<TvmmFolderEntry, TvmmFolderError>
  func makeLink(_ parent: UInt64, _ name: [UInt8], target: [UInt8])
    -> Result<TvmmFolderEntry, TvmmFolderError>
  func makeNode(_ parent: UInt64, _ name: [UInt8], kind: TvmmFolderNodeKind, mode: UInt32)
    -> Result<TvmmFolderEntry, TvmmFolderError>
  /// Make a regular file (or, unless `exclusive`, open the one there) and
  /// open it: the entry and the handle are of the same file.
  func create(
    _ parent: UInt64, _ name: [UInt8], mode: UInt32, access: TvmmFolderAccess, exclusive: Bool
  ) -> Result<(entry: TvmmFolderEntry, handle: UInt64), TvmmFolderError>
  func remove(_ parent: UInt64, _ name: [UInt8], directory: Bool) -> TvmmFolderError?
  /// `flags`: Linux's `RENAME_NOREPLACE` (1) or `RENAME_EXCHANGE` (2).
  func rename(_ parent: UInt64, _ name: [UInt8], to newParent: UInt64, _ newName: [UInt8], flags: UInt32)
    -> TvmmFolderError?
  func link(_ object: UInt64, into parent: UInt64, _ name: [UInt8])
    -> Result<TvmmFolderEntry, TvmmFolderError>
  /// Open a regular file; anything else is refused.
  func open(_ object: UInt64, access: TvmmFolderAccess) -> Result<UInt64, TvmmFolderError>
  func openDirectory(_ object: UInt64) -> Result<UInt64, TvmmFolderError>
  func close(_ handle: UInt64)
  func read(_ handle: UInt64, offset: UInt64, count: Int) -> Result<[UInt8], TvmmFolderError>
  func write(_ handle: UInt64, offset: UInt64, _ bytes: ArraySlice<UInt8>)
    -> Result<Int, TvmmFolderError>
  func synchronize(_ handle: UInt64, dataOnly: Bool) -> TvmmFolderError?
  /// Linux's `fallocate` modes.
  func allocate(_ handle: UInt64, mode: UInt32, offset: UInt64, length: UInt64) -> TvmmFolderError?
  /// Linux's `lseek` origins.
  func seek(_ handle: UInt64, offset: UInt64, origin: UInt32) -> Result<UInt64, TvmmFolderError>
  /// Entries from `offset` on (zero: the first), as many as `bytes` of
  /// names with their fixed parts can hold and at least one when any
  /// remain; neither `.` nor `..`.
  func readDirectory(_ handle: UInt64, offset: UInt64, bytes: Int)
    -> Result<[TvmmFolderDirectoryEntry], TvmmFolderError>
  func statistics(_ object: UInt64) -> Result<TvmmFolderStatistics, TvmmFolderError>
}

public struct TvmmFolderGrant: Sendable, Equatable {
  /// Whether the guest may change anything beneath the folder.
  public var writable = true
  /// Who the guest sees as the owner of every file: the grant is of the
  /// folder to the machine, and carries no host identity into it.
  public var owner: UInt32 = 0
  public var group: UInt32 = 0
  /// How many files the guest can hold a name of at once, and how many it
  /// can have open.
  public var nodeLimit = 65_536
  public var handleLimit = 4_096
  public init() {}
}

public final class TvmmFolderService {
  private struct Node {
    let object: UInt64
    let identity: TvmmFolderIdentity
    var lookups: UInt64
  }
  private struct Handle {
    let token: UInt64
    let node: UInt64
    let directory: Bool
    let writable: Bool
  }

  private let volume: any TvmmFolderVolume
  public let grant: TvmmFolderGrant
  private var nodes: [UInt64: Node] = [:]
  private var named: [TvmmFolderIdentity: UInt64] = [:]
  private var handles: [UInt64: Handle] = [:]
  private var nextNode: UInt64 = 2
  private var nextHandle: UInt64 = 1

  /// How long the guest may trust a name or attributes it was given before
  /// asking again: the host changes the folder too.
  public static let validSeconds: UInt64 = 1

  public init(volume: any TvmmFolderVolume, grant: TvmmFolderGrant = TvmmFolderGrant()) {
    self.volume = volume
    self.grant = grant
  }

  /// FUSE_INIT capabilities this service honors: asynchronous reads,
  /// truncation as part of open, writes larger than a page, directory
  /// operations in parallel, and requests of more pages than the default.
  public var initFlags: UInt32 { 1 << 0 | 1 << 3 | 1 << 5 | 1 << 18 | 1 << 22 }

  public var nodeCount: Int { nodes.count }
  public var handleCount: Int { handles.count }

  /// End the session: every name and open file the guest held is let go.
  public func resetSession() {
    for handle in handles.values { volume.close(handle.token) }
    for node in nodes.values { volume.release(node.object) }
    handles.removeAll()
    nodes.removeAll()
    named.removeAll()
  }

  // MARK: Window files

  /// Open the regular file a node is, for a device that shows files in a
  /// DAX window: the guest names it by its node only, as it holds a mapping
  /// longer than any open of the file. With `write` the file is opened for
  /// writing too, which a read-only grant refuses. The handle is the
  /// caller's, not the session's: it outlives a reset of the session and is
  /// let go with `closeWindowFile`.
  public func openWindowFile(node: UInt64, write: Bool)
    -> Result<(identity: TvmmFolderIdentity, handle: UInt64), TvmmFolderError>
  {
    guard let held = nodes[node] else { return .failure(node == 1 ? .isDirectory : .noEntry) }
    guard !write || grant.writable else { return .failure(.readOnly) }
    return volume.open(held.object, access: .init(read: true, write: write, truncate: false))
      .map { (held.identity, $0) }
  }

  public func closeWindowFile(_ handle: UInt64) { volume.close(handle) }

  /// What file a node the guest holds is; nil for the root and for a node
  /// it does not hold.
  public func identity(ofNode node: UInt64) -> TvmmFolderIdentity? { nodes[node]?.identity }

  // MARK: Tables

  private func object(_ node: UInt64) -> UInt64? {
    node == 1 ? volume.root : nodes[node]?.object
  }

  /// The node of a found file: the one it already is, or a new one. The
  /// guest's hold on it grows by one.
  private func adopt(_ entry: TvmmFolderEntry) -> Result<UInt64, TvmmFolderError> {
    if let known = named[entry.identity] {
      nodes[known]!.lookups &+= 1
      volume.release(entry.object)
      return .success(known)
    }
    guard nodes.count < grant.nodeLimit else {
      volume.release(entry.object)
      return .failure(.tableFull)
    }
    let node = nextNode
    nextNode += 1
    nodes[node] = Node(object: entry.object, identity: entry.identity, lookups: 1)
    named[entry.identity] = node
    return .success(node)
  }

  private func forget(_ node: UInt64, _ count: UInt64) {
    guard var held = nodes[node] else { return }
    if count >= held.lookups {
      nodes[node] = nil
      named[held.identity] = nil
      volume.release(held.object)
    } else {
      held.lookups -= count
      nodes[node] = held
    }
  }

  private func hold(_ token: UInt64, node: UInt64, directory: Bool, writable: Bool) -> UInt64? {
    guard handles.count < grant.handleLimit else {
      volume.close(token)
      return nil
    }
    let handle = nextHandle
    nextHandle += 1
    handles[handle] = Handle(token: token, node: node, directory: directory, writable: writable)
    return handle
  }

  // MARK: Wire

  private static func name(_ bytes: ArraySlice<UInt8>) -> Result<[UInt8], TvmmFolderError> {
    guard !bytes.isEmpty, bytes != [0x2e], bytes != [0x2e, 0x2e], !bytes.contains(0x2f),
      !bytes.contains(0)
    else { return .failure(.invalid) }
    guard bytes.count <= 255 else { return .failure(.nameTooLong) }
    return .success(Array(bytes))
  }

  /// The NUL-terminated strings a payload ends with, exactly `count`.
  private static func strings(_ payload: [UInt8], from: Int, count: Int) -> [ArraySlice<UInt8>]? {
    guard from <= payload.count else { return nil }
    var parts: [ArraySlice<UInt8>] = []
    var start = from
    for index in from..<payload.count where payload[index] == 0 {
      parts.append(payload[start..<index])
      start = index + 1
    }
    guard start == payload.count, parts.count == count else { return nil }
    return parts
  }

  private func encode(_ a: TvmmFolderAttributes, _ o: FuseByteOrder, to out: inout [UInt8]) {
    o.append64(a.inode, to: &out)
    o.append64(a.size, to: &out)
    o.append64(a.blocks, to: &out)
    o.append64(a.accessed.seconds, to: &out)
    o.append64(a.modified.seconds, to: &out)
    o.append64(a.changed.seconds, to: &out)
    o.append32(a.accessed.nanoseconds, to: &out)
    o.append32(a.modified.nanoseconds, to: &out)
    o.append32(a.changed.nanoseconds, to: &out)
    o.append32(a.mode, to: &out)
    o.append32(a.links, to: &out)
    o.append32(grant.owner, to: &out)
    o.append32(grant.group, to: &out)
    o.append32(a.device, to: &out)
    o.append32(a.blockSize, to: &out)
    o.append32(0, to: &out)
  }

  private func entryReply(_ node: UInt64, _ a: TvmmFolderAttributes, _ o: FuseByteOrder) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(144)
    o.append64(node, to: &out)
    o.append64(0, to: &out)
    o.append64(Self.validSeconds, to: &out)
    o.append64(Self.validSeconds, to: &out)
    o.append32(0, to: &out)
    o.append32(0, to: &out)
    encode(a, o, to: &out)
    return out
  }

  private func attributeReply(_ a: TvmmFolderAttributes, _ o: FuseByteOrder) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(104)
    o.append64(Self.validSeconds, to: &out)
    o.append32(0, to: &out)
    o.append32(0, to: &out)
    encode(a, o, to: &out)
    return out
  }

  private static func openReply(_ handle: UInt64, _ o: FuseByteOrder, to out: inout [UInt8]) {
    o.append64(handle, to: &out)
    o.append32(0, to: &out)
    o.append32(0, to: &out)
  }

  private func made(_ result: Result<TvmmFolderEntry, TvmmFolderError>, _ o: FuseByteOrder)
    -> FuseHostAnswer
  {
    switch result {
    case .failure(let error): return .error(error.errno)
    case .success(let entry):
      switch adopt(entry) {
      case .failure(let error): return .error(error.errno)
      case .success(let node): return .reply(entryReply(node, entry.attributes, o))
      }
    }
  }

  /// What an open asks for, from Linux's open flags.
  private func access(_ flags: UInt32) -> Result<TvmmFolderAccess, TvmmFolderError> {
    let mode = flags & 3
    guard mode != 3 else { return .failure(.invalid) }
    let access = TvmmFolderAccess(
      read: mode != 1, write: mode != 0, truncate: flags & 0o1000 != 0)
    if access.write || access.truncate {
      guard grant.writable else { return .failure(.readOnly) }
    }
    return .success(access)
  }

  // MARK: Requests

  /// Answer one request of an initialized session. `writableCapacity` is
  /// what the reply's payload may hold; a request whose reply would not
  /// fit is refused before it changes anything.
  public func request(_ r: FuseRequest, writableCapacity: UInt64) -> FuseHostAnswer {
    let o = r.byteOrder
    let p = r.payload
    func fits(_ bytes: UInt64) -> Bool { bytes <= writableCapacity }
    func error(_ e: TvmmFolderError) -> FuseHostAnswer { .error(e.errno) }

    // One-way messages: the transport has checked their shape.
    switch r.opcode {
    case 2:
      forget(r.nodeid, o.load64(p, 0))
      return .reply([])
    case 42:
      for index in 0..<min(Int(o.load32(p, 0)), (p.count - 8) / 16) {
        forget(o.load64(p, 8 + index * 16), o.load64(p, 16 + index * 16))
      }
      return .reply([])
    case 36:
      // Every request is answered inside the call that made it: there is
      // never one to interrupt.
      return .reply([])
    case 38:
      resetSession()
      return .reply([])
    default: break
    }

    guard let target = object(r.nodeid) else { return error(.noEntry) }
    switch r.opcode {
    case 1:  // LOOKUP
      guard fits(128), let parts = Self.strings(p, from: 0, count: 1) else {
        return error(.invalid)
      }
      switch Self.name(parts[0]) {
      case .failure(let e): return error(e)
      case .success(let name): return made(volume.lookup(target, name), o)
      }

    case 3:  // GETATTR
      guard fits(104), p.count == 16 else { return error(.invalid) }
      switch volume.attributes(target) {
      case .failure(let e): return error(e)
      case .success(let a): return .reply(attributeReply(a, o))
      }

    case 4:  // SETATTR
      guard fits(104), p.count == 88 else { return error(.invalid) }
      guard grant.writable else { return error(.readOnly) }
      let valid = o.load32(p, 0)
      // The owner the guest sees is the grant's; it cannot be another.
      if valid & 2 != 0, o.load32(p, 76) != grant.owner { return error(.notPermitted) }
      if valid & 4 != 0, o.load32(p, 80) != grant.group { return error(.notPermitted) }
      var change = TvmmFolderChange()
      if valid & 1 != 0 { change.mode = o.load32(p, 68) & 0o7777 }
      if valid & 8 != 0 { change.size = o.load64(p, 16) }
      if valid & 0x80 != 0 {
        change.accessed = .now
      } else if valid & 0x10 != 0 {
        change.accessed = .set(seconds: o.load64(p, 32), nanoseconds: o.load32(p, 56))
      }
      if valid & 0x100 != 0 {
        change.modified = .now
      } else if valid & 0x20 != 0 {
        change.modified = .set(seconds: o.load64(p, 40), nanoseconds: o.load32(p, 60))
      }
      var token: UInt64?
      if valid & 0x40 != 0 {
        guard let handle = handles[o.load64(p, 8)], handle.node == r.nodeid else {
          return error(.badHandle)
        }
        token = handle.token
      }
      switch volume.change(target, handle: token, change) {
      case .failure(let e): return error(e)
      case .success(let a): return .reply(attributeReply(a, o))
      }

    case 5:  // READLINK
      switch volume.readLink(target) {
      case .failure(let e): return error(e)
      case .success(let link): return fits(UInt64(link.count)) ? .reply(link) : error(.invalid)
      }

    case 6, 8, 9:  // SYMLINK, MKNOD, MKDIR
      guard fits(128) else { return error(.invalid) }
      guard grant.writable else { return error(.readOnly) }
      // What is made is a file the guest holds: with no room to hold it,
      // nothing is made.
      guard nodes.count < grant.nodeLimit else { return error(.tableFull) }
      let fixed = r.opcode == 6 ? 0 : r.opcode == 8 ? 16 : 8
      guard p.count >= fixed,
        let parts = Self.strings(p, from: fixed, count: r.opcode == 6 ? 2 : 1)
      else { return error(.invalid) }
      let name: [UInt8]
      switch Self.name(parts[0]) {
      case .failure(let e): return error(e)
      case .success(let checked): name = checked
      }
      if r.opcode == 6 {
        guard !parts[1].isEmpty, parts[1].count < 4096 else { return error(.invalid) }
        return made(volume.makeLink(target, name, target: Array(parts[1])), o)
      }
      let mode = o.load32(p, 0)
      let mask = o.load32(p, r.opcode == 8 ? 8 : 4)
      let permissions = mode & 0o7777 & ~mask
      if r.opcode == 9 { return made(volume.makeDirectory(target, name, mode: permissions), o) }
      let kind: TvmmFolderNodeKind
      switch mode & 0o170000 {
      case 0o100000, 0: kind = .regular
      case 0o010000: kind = .fifo
      case 0o140000: kind = .socket
      // A device node made here would name a device of the host.
      default: return error(.notPermitted)
      }
      return made(volume.makeNode(target, name, kind: kind, mode: permissions), o)

    case 10, 11:  // UNLINK, RMDIR
      guard grant.writable else { return error(.readOnly) }
      guard let parts = Self.strings(p, from: 0, count: 1) else { return error(.invalid) }
      switch Self.name(parts[0]) {
      case .failure(let e): return error(e)
      case .success(let name):
        if let e = volume.remove(target, name, directory: r.opcode == 11) { return error(e) }
        return .reply([])
      }

    case 12, 45:  // RENAME, RENAME2
      guard grant.writable else { return error(.readOnly) }
      let fixed = r.opcode == 12 ? 8 : 16
      guard p.count >= fixed, let parts = Self.strings(p, from: fixed, count: 2) else {
        return error(.invalid)
      }
      let flags = r.opcode == 45 ? o.load32(p, 8) : 0
      guard flags == 0 || flags == 1 || flags == 2 else { return error(.invalid) }
      guard let destination = object(o.load64(p, 0)) else { return error(.noEntry) }
      switch (Self.name(parts[0]), Self.name(parts[1])) {
      case (.failure(let e), _), (_, .failure(let e)): return error(e)
      case (.success(let from), .success(let to)):
        if let e = volume.rename(target, from, to: destination, to, flags: flags) {
          return error(e)
        }
        return .reply([])
      }

    case 13:  // LINK: the node is the directory the new name goes in.
      guard fits(128) else { return error(.invalid) }
      guard grant.writable else { return error(.readOnly) }
      guard p.count >= 8, let parts = Self.strings(p, from: 8, count: 1),
        let linked = object(o.load64(p, 0))
      else { return error(.invalid) }
      switch Self.name(parts[0]) {
      case .failure(let e): return error(e)
      case .success(let name): return made(volume.link(linked, into: target, name), o)
      }

    case 14, 27:  // OPEN, OPENDIR
      guard fits(16), p.count == 8 else { return error(.invalid) }
      let opened: Result<UInt64, TvmmFolderError>
      var writable = false
      if r.opcode == 27 {
        opened = volume.openDirectory(target)
      } else {
        switch access(o.load32(p, 0)) {
        case .failure(let e): return error(e)
        case .success(let access):
          writable = access.write
          opened = volume.open(target, access: access)
        }
      }
      switch opened {
      case .failure(let e): return error(e)
      case .success(let token):
        guard
          let handle = hold(
            token, node: r.nodeid, directory: r.opcode == 27, writable: writable)
        else { return error(.tableFull) }
        var out: [UInt8] = []
        Self.openReply(handle, o, to: &out)
        return .reply(out)
      }

    case 35:  // CREATE
      guard fits(144) else { return error(.invalid) }
      guard grant.writable else { return error(.readOnly) }
      guard p.count >= 16, let parts = Self.strings(p, from: 16, count: 1) else {
        return error(.invalid)
      }
      guard handles.count < grant.handleLimit, nodes.count < grant.nodeLimit else {
        return error(.tableFull)
      }
      let flags = o.load32(p, 0)
      let name: [UInt8]
      switch Self.name(parts[0]) {
      case .failure(let e): return error(e)
      case .success(let checked): name = checked
      }
      let wanted: TvmmFolderAccess
      switch access(flags) {
      case .failure(let e): return error(e)
      case .success(let checked): wanted = checked
      }
      switch volume.create(
        target, name, mode: o.load32(p, 4) & 0o7777 & ~o.load32(p, 8), access: wanted,
        exclusive: flags & 0o200 != 0)
      {
      case .failure(let e): return error(e)
      case .success(let created):
        switch adopt(created.entry) {
        case .failure(let e):
          volume.close(created.handle)
          return error(e)
        case .success(let node):
          let handle = hold(
            created.handle, node: node, directory: false, writable: wanted.write)!
          var out = entryReply(node, created.entry.attributes, o)
          Self.openReply(handle, o, to: &out)
          return .reply(out)
        }
      }

    case 15:  // READ
      guard p.count == 40 else { return error(.invalid) }
      guard let handle = handles[o.load64(p, 0)], !handle.directory else {
        return error(.badHandle)
      }
      let count = min(UInt64(o.load32(p, 16)), writableCapacity, VirtioFS.maximumWrite)
      guard count != 0 else { return .reply([]) }
      switch volume.read(handle.token, offset: o.load64(p, 8), count: Int(count)) {
      case .failure(let e): return error(e)
      case .success(let bytes): return bytes.count <= Int(count) ? .reply(bytes) : error(.io)
      }

    case 16:  // WRITE
      guard fits(8), p.count >= 40 else { return error(.invalid) }
      guard let handle = handles[o.load64(p, 0)], !handle.directory else {
        return error(.badHandle)
      }
      guard handle.writable else { return error(.badHandle) }
      let size = Int(o.load32(p, 16))
      guard size == p.count - 40 else { return error(.invalid) }
      switch volume.write(handle.token, offset: o.load64(p, 8), p[40...]) {
      case .failure(let e): return error(e)
      case .success(let written):
        guard written >= 0, written <= size else { return error(.io) }
        var out: [UInt8] = []
        o.append32(UInt32(written), to: &out)
        o.append32(0, to: &out)
        return .reply(out)
      }

    case 17:  // STATFS
      guard fits(80) else { return error(.invalid) }
      switch volume.statistics(target) {
      case .failure(let e): return error(e)
      case .success(let s):
        var out: [UInt8] = []
        out.reserveCapacity(80)
        for word in [s.blocks, s.freeBlocks, s.availableBlocks, s.files, s.freeFiles] {
          o.append64(word, to: &out)
        }
        for word in [s.blockSize, s.nameLimit, s.fragmentSize] { o.append32(word, to: &out) }
        for _ in 0..<7 { o.append32(0, to: &out) }
        return .reply(out)
      }

    case 18, 29:  // RELEASE, RELEASEDIR
      guard p.count == 24 else { return error(.invalid) }
      let number = o.load64(p, 0)
      guard let handle = handles[number], handle.directory == (r.opcode == 29) else {
        return error(.badHandle)
      }
      handles[number] = nil
      volume.close(handle.token)
      return .reply([])

    case 20, 30:  // FSYNC, FSYNCDIR
      guard p.count == 16 else { return error(.invalid) }
      guard let handle = handles[o.load64(p, 0)] else { return error(.badHandle) }
      if let e = volume.synchronize(handle.token, dataOnly: o.load32(p, 8) & 1 != 0) {
        return error(e)
      }
      return .reply([])

    case 25:  // FLUSH: nothing is buffered here.
      guard p.count == 24 else { return error(.invalid) }
      return handles[o.load64(p, 0)] != nil ? .reply([]) : error(.badHandle)

    case 28:  // READDIR
      guard p.count == 40 else { return error(.invalid) }
      guard let handle = handles[o.load64(p, 0)], handle.directory else {
        return error(.badHandle)
      }
      let room = Int(min(UInt64(o.load32(p, 16)), writableCapacity, VirtioFS.maximumWrite))
      guard room >= 24 + 256 else { return error(.invalid) }
      switch volume.readDirectory(handle.token, offset: o.load64(p, 8), bytes: room) {
      case .failure(let e): return error(e)
      case .success(let entries):
        var out: [UInt8] = []
        out.reserveCapacity(room)
        for entry in entries {
          let padded = (24 + entry.name.count + 7) & ~7
          guard !entry.name.isEmpty, entry.name.count <= 255, out.count + padded <= room else {
            break
          }
          o.append64(entry.inode, to: &out)
          o.append64(entry.next, to: &out)
          o.append32(UInt32(entry.name.count), to: &out)
          o.append32(entry.type, to: &out)
          out.append(contentsOf: entry.name)
          for _ in 0..<(padded - 24 - entry.name.count) { out.append(0) }
        }
        return .reply(out)
      }

    case 43:  // FALLOCATE
      guard p.count == 32 else { return error(.invalid) }
      guard let handle = handles[o.load64(p, 0)], !handle.directory, handle.writable else {
        return error(.badHandle)
      }
      if let e = volume.allocate(
        handle.token, mode: o.load32(p, 24), offset: o.load64(p, 8), length: o.load64(p, 16))
      {
        return error(e)
      }
      return .reply([])

    case 46:  // LSEEK
      guard fits(8), p.count == 24 else { return error(.invalid) }
      guard let handle = handles[o.load64(p, 0)], !handle.directory else {
        return error(.badHandle)
      }
      switch volume.seek(handle.token, offset: o.load64(p, 8), origin: o.load32(p, 16)) {
      case .failure(let e): return error(e)
      case .success(let offset):
        var out: [UInt8] = []
        o.append64(offset, to: &out)
        return .reply(out)
      }

    default:
      // The driver stops asking for what the service says it has not.
      return error(.notImplemented)
    }
  }
}
