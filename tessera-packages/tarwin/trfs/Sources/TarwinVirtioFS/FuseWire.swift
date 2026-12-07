/// Little-endian FUSE 7.34 wire encoding used by a virtio-fs guest.
///
/// Tarwin's supported processors are little-endian, so this client emits the
/// native little-endian form rather than carrying a byte-order abstraction.
/// The first INIT frame is nevertheless self-describing to a virtio-fs device,
/// and a device implementing the virtio transport can therefore identify the
/// session order exactly as it can for a big-endian guest.
public enum FuseWire {
  public static func u16(_ value: UInt16) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
  }
  public static func u32(_ value: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (UInt32($0) * 8)) }
  }
  public static func u64(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) }
  }
  public static func readU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
  }
  public static func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    var value: UInt32 = 0
    for index in 0..<4 { value |= UInt32(bytes[offset + index]) << (UInt32(index) * 8) }
    return value
  }
  public static func readU64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { value |= UInt64(bytes[offset + index]) << (UInt64(index) * 8) }
    return value
  }

  /// FUSE operation numbers used by this client.
  public static let lookup: UInt32 = 1
  public static let forget: UInt32 = 2
  public static let getattr: UInt32 = 3
  public static let setattr: UInt32 = 4
  public static let readlink: UInt32 = 5
  public static let symlink: UInt32 = 6
  public static let mknod: UInt32 = 8
  public static let mkdir: UInt32 = 9
  public static let unlink: UInt32 = 10
  public static let rmdir: UInt32 = 11
  public static let rename: UInt32 = 12
  public static let link: UInt32 = 13
  public static let open: UInt32 = 14
  public static let read: UInt32 = 15
  public static let write: UInt32 = 16
  public static let statfs: UInt32 = 17
  public static let release: UInt32 = 18
  public static let fsync: UInt32 = 20
  public static let setxattr: UInt32 = 21
  public static let getxattr: UInt32 = 22
  public static let listxattr: UInt32 = 23
  public static let removexattr: UInt32 = 24
  public static let flush: UInt32 = 25
  public static let initialize: UInt32 = 26
  public static let opendir: UInt32 = 27
  public static let readdir: UInt32 = 28
  public static let releasedir: UInt32 = 29
  public static let fsyncdir: UInt32 = 30
  public static let create: UInt32 = 35
  public static let interrupt: UInt32 = 36
  public static let destroy: UInt32 = 38
  public static let batchForget: UInt32 = 42
  public static let fallocate: UInt32 = 43
  public static let rename2: UInt32 = 45
  public static let lseek: UInt32 = 46
  public static let setupmapping: UInt32 = 48
  public static let removemapping: UInt32 = 49
  public static let syncfs: UInt32 = 50

  /// Linux open flag bits a virtio-fs server expects in OPEN and CREATE.
  public static let openWriteOnly: UInt32 = 1
  public static let openReadWrite: UInt32 = 2
  public static let openCreate: UInt32 = 0o100
  public static let openExclusive: UInt32 = 0o200
  public static let openTruncate: UInt32 = 0o1000
  public static let openAppend: UInt32 = 0o2000

  /// Linux fallocate mode bits. KEEP_SIZE is always set because A.5's
  /// allocation operation never changes the file length.
  public static let fallocateKeepSize: UInt32 = 1
  public static let fallocatePunchHole: UInt32 = 2
  public static let fallocateZeroRange: UInt32 = 16

  /// FUSE INIT flag saying `max_pages` is authoritative for request data.
  /// Without it the field exists in the 7.28+ reply shape but does not bound
  /// ordinary I/O; zero is therefore a valid ignored value rather than damage.
  public static let maximumPagesFlag: UInt32 = 1 << 22

  /// FUSE INIT flag asking the server to publish `map_alignment`, the log2
  /// alignment required for DAX setup/remove offsets and lengths.
  public static let mapAlignmentFlag: UInt32 = 1 << 26

  /// Linux rename flags in RENAME2.
  public static let renameNoReplace: UInt32 = 1
  public static let renameExchange: UInt32 = 2
}

/// A connected synchronous FUSE message transport.
///
/// Virtio-fs is message-framed rather than a byte stream: one transaction is
/// a device-readable request frame followed by device-writable reply space.
/// This interface is the smallest transport fact the filesystem client needs.
/// Implementations own queue selection, DMA pinning, cache maintenance,
/// interrupts and timeout policy. They must return the complete reply frame
/// or nil; no prefix is ever a partial success. `highPriority` selects the
/// virtio hiprio queue used by FORGET, INTERRUPT and BATCH_FORGET. Ordinary
/// requests in this synchronous client use one normal request queue.
public protocol FuseMessageTransport: AnyObject {
  /// Perform one ordinary or high-priority transaction. `replyCapacity` is
  /// the exact device-writable capacity made available after the request.
  /// Ordinary replies include their sixteen-byte output header in that
  /// capacity. High-priority one-way messages have capacity zero and a
  /// successful transport may return an empty array.
  func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]?

  /// Terminate this transport's queue ownership. After invalidation every
  /// exchange must fail rather than publish new device authority on a queue
  /// whose session, reset generation or pin ownership has ended.
  func invalidate()
}

public enum FuseClientError: Error, Equatable {
  case transport
  case malformed
  case remote(UInt32)
  case versionMismatch
  case invalid
}

/// FUSE file attributes decoded from the fixed 88-byte attribute body.
/// Only the fields the A.5 volume can answer truthfully are interpreted;
/// the rest remain wire metadata rather than invented Tarwin metadata.
public struct FuseAttributes: Equatable, Sendable {
  public var inode: UInt64
  public var size: UInt64
  public var blocks: UInt64
  public var mode: UInt32
  public var links: UInt32
  public var blockSize: UInt32

  public init(inode: UInt64, size: UInt64, blocks: UInt64, mode: UInt32, links: UInt32, blockSize: UInt32) {
    self.inode = inode
    self.size = size
    self.blocks = blocks
    self.mode = mode
    self.links = links
    self.blockSize = blockSize
  }

  public var isDirectory: Bool { mode & 0o170000 == 0o040000 }
  public var isRegular: Bool { mode & 0o170000 == 0o100000 }
  public var isSymlink: Bool { mode & 0o170000 == 0o120000 }

  public init?(bytes: [UInt8], at offset: Int) {
    guard bytes.count - offset >= 88 else { return nil }
    inode = FuseWire.readU64(bytes, offset)
    size = FuseWire.readU64(bytes, offset + 8)
    blocks = FuseWire.readU64(bytes, offset + 16)
    mode = FuseWire.readU32(bytes, offset + 60)
    links = FuseWire.readU32(bytes, offset + 64)
    blockSize = FuseWire.readU32(bytes, offset + 80)
  }
}

/// A FUSE entry reply: the server node id and the attributes committed with it.
public struct FuseEntry: Equatable, Sendable {
  public var node: UInt64
  public var attributes: FuseAttributes

  public init?(bytes: [UInt8]) {
    guard bytes.count == 128, let attributes = FuseAttributes(bytes: bytes, at: 40) else {
      return nil
    }
    node = FuseWire.readU64(bytes, 0)
    self.attributes = attributes
  }
}

/// Negotiated FUSE session limits and capabilities. `mapAlignment` is the
/// log2 byte alignment published only when FUSE_MAP_ALIGNMENT survived
/// negotiation; VM-020 applies it to file offset, window offset and length.
public struct FuseSession: Equatable, Sendable {
  public var minor: UInt32
  public var flags: UInt32
  public var maximumWrite: Int
  public var maximumPages: Int
  public var mapAlignment: UInt16?

  /// The maximum byte count one FUSE READ or WRITE may request. `max_write`
  /// is always a byte limit. When the server sets FUSE_MAX_PAGES, the page
  /// count is a second independent data-payload limit expressed in 4 KiB
  /// request pages; both limits apply, so the smaller one is authoritative.
  /// Tarwin's portable filesystem page quantum is 4 KiB, matching the only
  /// virtio-fs page geometry this client composes.
  public var maximumIOBytes: Int {
    var maximum = maximumWrite
    if flags & FuseWire.maximumPagesFlag != 0 {
      maximum = min(maximum, maximumPages * 4096)
    }
    return maximum
  }

  public init(minor: UInt32, flags: UInt32, maximumWrite: Int, maximumPages: Int, mapAlignment: UInt16?) {
    self.minor = minor
    self.flags = flags
    self.maximumWrite = maximumWrite
    self.maximumPages = maximumPages
    self.mapAlignment = mapAlignment
  }
}

/// A serialized FUSE 7.34 client. One instance performs one transaction at a
/// time and never speculates about the outcome of a transport failure.
public final class FuseClient {
  private let transport: FuseMessageTransport
  private var nextUnique: UInt64 = 0
  public private(set) var session: FuseSession?

  public init(transport: FuseMessageTransport) { self.transport = transport }

  private func unique() -> UInt64 {
    nextUnique &+= 1
    if nextUnique == 0 { nextUnique = 1 }
    return nextUnique
  }

  /// Encode and execute one request. The common input header is forty bytes
  /// and the output header sixteen. Tarwin has no ambient uid/gid/pid to
  /// disclose to a host folder server, so those identity fields are zero.
  @discardableResult
  public func rpc(
    _ opcode: UInt32, node: UInt64, payload: [UInt8], highPriority: Bool = false,
    replyCapacity: Int = 128 * 1024
  ) throws -> [UInt8] {
    let capacity = highPriority ? 0 : replyCapacity
    guard payload.count <= 1024 * 1024, capacity >= 0 else { throw FuseClientError.invalid }
    let id = unique()
    var frame = FuseWire.u32(UInt32(40 + payload.count)) + FuseWire.u32(opcode)
    frame += FuseWire.u64(id)
    frame += FuseWire.u64(node)
    for _ in 0..<4 { frame += FuseWire.u32(0) }
    frame += payload
    guard let reply = transport.exchange(
      frame, highPriority: highPriority, replyCapacity: capacity)
    else { throw FuseClientError.transport }
    if highPriority {
      guard reply.isEmpty else { throw FuseClientError.malformed }
      return []
    }
    guard reply.count >= 16 else { throw FuseClientError.malformed }
    let length = Int(FuseWire.readU32(reply, 0))
    guard length == reply.count, FuseWire.readU64(reply, 8) == id else {
      throw FuseClientError.malformed
    }
    let error = FuseWire.readU32(reply, 4)
    if error != 0 {
      // The wire field is the negative errno as an unsigned word. Zero means
      // success; positive Linux errnos are small positive magnitudes after
      // two's-complement negation.
      let magnitude = UInt32(0) &- error
      guard magnitude != 0, magnitude <= UInt32(Int32.max) else { throw FuseClientError.malformed }
      throw FuseClientError.remote(magnitude)
    }
    return Array(reply[16...])
  }

  /// Negotiate protocol 7.34. `wantedFlags` are composition policy bits the
  /// caller can use; the server's intersection is authoritative. The reply's
  /// max_write and max_pages bound later ordinary I/O, while map alignment is
  /// present only when FUSE_MAP_ALIGNMENT survived negotiation.
  public func initialize(wantedFlags: UInt32 = 0, maximumReadAhead: UInt32 = 0) throws {
    var payload = FuseWire.u32(7) + FuseWire.u32(34) + FuseWire.u32(maximumReadAhead)
    payload += FuseWire.u32(wantedFlags)
    let reply = try rpc(FuseWire.initialize, node: 1, payload: payload, replyCapacity: 80)
    guard reply.count == 64 else { throw FuseClientError.malformed }
    let major = FuseWire.readU32(reply, 0)
    let minor = FuseWire.readU32(reply, 4)
    guard major == 7, minor == 34 else { throw FuseClientError.versionMismatch }
    let maximumWrite = Int(FuseWire.readU32(reply, 20))
    let maximumPages = Int(FuseWire.readU16(reply, 28))
    let flags = FuseWire.readU32(reply, 12)
    guard maximumWrite > 0 else { throw FuseClientError.malformed }
    if flags & FuseWire.maximumPagesFlag != 0 {
      guard maximumPages > 0 else { throw FuseClientError.malformed }
    }
    let alignment = FuseWire.readU16(reply, 30)
    if flags & FuseWire.mapAlignmentFlag == 0 {
      guard alignment == 0 else { throw FuseClientError.malformed }
    } else {
      guard alignment != 0, alignment < 63 else { throw FuseClientError.malformed }
    }
    session = FuseSession(
      minor: minor, flags: flags, maximumWrite: maximumWrite,
      maximumPages: maximumPages,
      mapAlignment: flags & FuseWire.mapAlignmentFlag == 0 ? nil : alignment)
  }

  private static func strings(_ pieces: [[UInt8]]) throws -> [UInt8] {
    var out: [UInt8] = []
    for piece in pieces {
      guard !piece.contains(0) else { throw FuseClientError.invalid }
      out += piece + [0]
    }
    return out
  }

  public func lookup(parent: UInt64, name: [UInt8]) throws -> FuseEntry {
    let reply = try rpc(
      FuseWire.lookup, node: parent, payload: try Self.strings([name]), replyCapacity: 160)
    guard let entry = FuseEntry(bytes: reply), entry.node != 0 else { throw FuseClientError.malformed }
    return entry
  }

  public func attributes(_ node: UInt64) throws -> FuseAttributes {
    let reply = try rpc(FuseWire.getattr, node: node, payload: [UInt8](repeating: 0, count: 16), replyCapacity: 120)
    guard reply.count == 104, let attributes = FuseAttributes(bytes: reply, at: 16) else {
      throw FuseClientError.malformed
    }
    return attributes
  }

  /// Set only the file length. Every other no-touch field is zero/reserved
  /// and the valid word carries solely FATTR_SIZE (bit 3).
  public func resize(_ node: UInt64, to size: UInt64) throws -> FuseAttributes {
    var payload = [UInt8](repeating: 0, count: 88)
    for index in 0..<4 { payload[index] = UInt8(truncatingIfNeeded: UInt32(8) >> (UInt32(index) * 8)) }
    for index in 0..<8 { payload[16 + index] = UInt8(truncatingIfNeeded: size >> (UInt64(index) * 8)) }
    let reply = try rpc(FuseWire.setattr, node: node, payload: payload, replyCapacity: 120)
    guard reply.count == 104, let attributes = FuseAttributes(bytes: reply, at: 16) else {
      throw FuseClientError.malformed
    }
    return attributes
  }

  public func open(_ node: UInt64, flags: UInt32, directory: Bool = false) throws -> UInt64 {
    let payload = FuseWire.u32(flags) + FuseWire.u32(0)
    let reply = try rpc(
      directory ? FuseWire.opendir : FuseWire.open, node: node, payload: payload, replyCapacity: 32)
    guard reply.count == 16 else { throw FuseClientError.malformed }
    return FuseWire.readU64(reply, 0)
  }

  public func release(node: UInt64, handle: UInt64, directory: Bool = false) throws {
    let payload = FuseWire.u64(handle) + FuseWire.u64(0) + FuseWire.u64(0)
    _ = try rpc(directory ? FuseWire.releasedir : FuseWire.release, node: node, payload: payload, replyCapacity: 16)
  }

  public func read(node: UInt64, handle: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    guard count >= 0, count <= Int(UInt32.max) else { throw FuseClientError.invalid }
    var payload = FuseWire.u64(handle) + FuseWire.u64(offset) + FuseWire.u32(UInt32(count))
    payload += FuseWire.u32(0)
    payload += FuseWire.u64(0)
    payload += FuseWire.u32(0)
    payload += FuseWire.u32(0)
    return try rpc(FuseWire.read, node: node, payload: payload, replyCapacity: 16 + count)
  }

  public func write(node: UInt64, handle: UInt64, offset: UInt64, bytes: [UInt8]) throws -> Int {
    guard bytes.count <= Int(UInt32.max) else { throw FuseClientError.invalid }
    var payload = FuseWire.u64(handle) + FuseWire.u64(offset) + FuseWire.u32(UInt32(bytes.count))
    payload += FuseWire.u32(0)
    payload += FuseWire.u64(0)
    payload += FuseWire.u32(0)
    payload += FuseWire.u32(0)
    payload += bytes
    let reply = try rpc(FuseWire.write, node: node, payload: payload, replyCapacity: 24)
    guard reply.count == 8 else { throw FuseClientError.malformed }
    return Int(FuseWire.readU32(reply, 0))
  }

  /// One directory record decoded from READDIR. `next` is the opaque offset
  /// the server requires for the following read.
  public struct DirectoryEntry: Equatable, Sendable {
    public var inode: UInt64
    public var next: UInt64
    public var type: UInt32
    public var name: [UInt8]
  }

  public func readDirectory(node: UInt64, handle: UInt64, offset: UInt64, count: Int) throws -> [DirectoryEntry] {
    guard count > 0, count <= Int(UInt32.max) else { throw FuseClientError.invalid }
    var payload = FuseWire.u64(handle) + FuseWire.u64(offset) + FuseWire.u32(UInt32(count))
    payload += FuseWire.u32(0)
    payload += FuseWire.u64(0)
    payload += FuseWire.u32(0)
    payload += FuseWire.u32(0)
    let reply = try rpc(FuseWire.readdir, node: node, payload: payload, replyCapacity: 16 + count)
    var entries: [DirectoryEntry] = []
    var at = 0
    while at < reply.count {
      guard reply.count - at >= 24 else { throw FuseClientError.malformed }
      let inode = FuseWire.readU64(reply, at)
      let next = FuseWire.readU64(reply, at + 8)
      let length = Int(FuseWire.readU32(reply, at + 16))
      let type = FuseWire.readU32(reply, at + 20)
      let padded = (24 + length + 7) & ~7
      guard length > 0, length <= 255, padded >= 24 + length, reply.count - at >= padded else {
        throw FuseClientError.malformed
      }
      let name = Array(reply[(at + 24)..<(at + 24 + length)])
      for index in at + 24 + length..<at + padded where reply[index] != 0 {
        throw FuseClientError.malformed
      }
      entries.append(DirectoryEntry(inode: inode, next: next, type: type, name: name))
      at += padded
    }
    return entries
  }

  public func create(parent: UInt64, name: [UInt8], flags: UInt32, mode: UInt32 = 0o666, umask: UInt32 = 0)
    throws -> (entry: FuseEntry, handle: UInt64)
  {
    var payload = FuseWire.u32(flags) + FuseWire.u32(mode) + FuseWire.u32(umask) + FuseWire.u32(0)
    payload += try Self.strings([name])
    let reply = try rpc(FuseWire.create, node: parent, payload: payload, replyCapacity: 176)
    guard reply.count == 144, let entry = FuseEntry(bytes: Array(reply[..<128])) else {
      throw FuseClientError.malformed
    }
    let handle = FuseWire.readU64(reply, 128)
    return (entry, handle)
  }

  public func makeDirectory(parent: UInt64, name: [UInt8], mode: UInt32 = 0o777, umask: UInt32 = 0) throws -> FuseEntry {
    var payload = FuseWire.u32(mode) + FuseWire.u32(umask)
    payload += try Self.strings([name])
    let reply = try rpc(FuseWire.mkdir, node: parent, payload: payload, replyCapacity: 160)
    guard let entry = FuseEntry(bytes: reply) else { throw FuseClientError.malformed }
    return entry
  }

  public func makeLink(parent: UInt64, name: [UInt8], target: [UInt8]) throws -> FuseEntry {
    guard !target.isEmpty, target.count <= 4096 else { throw FuseClientError.invalid }
    let reply = try rpc(
      FuseWire.symlink, node: parent, payload: try Self.strings([name, target]), replyCapacity: 160)
    guard let entry = FuseEntry(bytes: reply) else { throw FuseClientError.malformed }
    return entry
  }

  public func hardLink(_ source: UInt64, into directory: UInt64, name: [UInt8]) throws -> FuseEntry {
    let reply = try rpc(
      FuseWire.link, node: directory, payload: FuseWire.u64(source) + (try Self.strings([name])),
      replyCapacity: 160)
    guard let entry = FuseEntry(bytes: reply) else { throw FuseClientError.malformed }
    return entry
  }

  public func remove(parent: UInt64, name: [UInt8], directory: Bool) throws {
    _ = try rpc(
      directory ? FuseWire.rmdir : FuseWire.unlink, node: parent,
      payload: try Self.strings([name]), replyCapacity: 16)
  }

  public func rename(
    parent: UInt64, name: [UInt8], to destination: UInt64, newName: [UInt8], flags: UInt32
  ) throws {
    var payload = FuseWire.u64(destination) + FuseWire.u32(flags) + FuseWire.u32(0)
    payload += try Self.strings([name, newName])
    _ = try rpc(FuseWire.rename2, node: parent, payload: payload, replyCapacity: 16)
  }

  public func readLink(_ node: UInt64) throws -> [UInt8] {
    try rpc(FuseWire.readlink, node: node, payload: [], replyCapacity: 4112)
  }

  public func statistics(_ node: UInt64) throws -> (blocks: UInt64, free: UInt64, available: UInt64, files: UInt64, freeFiles: UInt64, blockSize: UInt32, nameLimit: UInt32, fragmentSize: UInt32) {
    let reply = try rpc(FuseWire.statfs, node: node, payload: [], replyCapacity: 96)
    guard reply.count == 80 else { throw FuseClientError.malformed }
    return (
      FuseWire.readU64(reply, 0), FuseWire.readU64(reply, 8), FuseWire.readU64(reply, 16),
      FuseWire.readU64(reply, 24), FuseWire.readU64(reply, 32), FuseWire.readU32(reply, 40),
      FuseWire.readU32(reply, 44), FuseWire.readU32(reply, 48))
  }

  public func synchronize(node: UInt64, handle: UInt64, directory: Bool = false, dataOnly: Bool = true) throws {
    let payload = FuseWire.u64(handle) + FuseWire.u32(dataOnly ? 1 : 0) + FuseWire.u32(0)
    _ = try rpc(directory ? FuseWire.fsyncdir : FuseWire.fsync, node: node, payload: payload, replyCapacity: 16)
  }

  public func synchronizeFilesystem() throws {
    // fuse_syncfs_in is one eight-byte reserved word in protocol 7.31+.
    _ = try rpc(FuseWire.syncfs, node: 1, payload: FuseWire.u64(0), replyCapacity: 16)
  }

  public func allocate(node: UInt64, handle: UInt64, mode: UInt32, offset: UInt64, length: UInt64) throws {
    let payload = FuseWire.u64(handle) + FuseWire.u64(offset) + FuseWire.u64(length)
      + FuseWire.u32(mode) + FuseWire.u32(0)
    _ = try rpc(FuseWire.fallocate, node: node, payload: payload, replyCapacity: 16)
  }

  /// Create or replace one extended attribute on `node`. The fixed input is
  /// the interoperable eight-byte pre-extension `fuse_setxattr_in`, followed
  /// by the exact NUL-terminated name and then the opaque value bytes. FUSE's
  /// sixteen-byte 7.33 extension is valid only after the server accepts
  /// FUSE_SETXATTR_EXT; this client needs none of its ACL fields, so it uses
  /// the compatible shape rather than offering a capability it does not use.
  /// Flags zero means unconditional create-or-replace, matching A.5 offset
  /// zero.
  public func setXattr(node: UInt64, name: [UInt8], value: [UInt8]) throws {
    guard !name.isEmpty, !name.contains(0), value.count <= Int(UInt32.max) else {
      throw FuseClientError.invalid
    }
    var payload = FuseWire.u32(UInt32(value.count)) + FuseWire.u32(0)
    payload += name
    payload.append(0)
    payload += value
    _ = try rpc(FuseWire.setxattr, node: node, payload: payload, replyCapacity: 16)
  }

  private static func xattrQueryPayload(size: UInt32, name: [UInt8]) throws -> [UInt8] {
    guard !name.isEmpty, !name.contains(0) else { throw FuseClientError.invalid }
    return FuseWire.u32(size) + FuseWire.u32(0) + name + [0]
  }

  /// Read one exact extended-attribute value. FUSE uses a two-call size
  /// probe; a concurrently changing value receives ERANGE and is retried a
  /// bounded number of times, after which the failure is remote truth rather
  /// than a truncated value.
  public func getXattr(node: UInt64, name: [UInt8]) throws -> [UInt8] {
    for _ in 0..<4 {
      do {
        let probe = try rpc(
          FuseWire.getxattr, node: node, payload: try Self.xattrQueryPayload(size: 0, name: name),
          replyCapacity: 24)
        guard probe.count == 8 else { throw FuseClientError.malformed }
        let size = FuseWire.readU32(probe, 0)
        guard size != 0 else { return [] }
        let reply = try rpc(
          FuseWire.getxattr, node: node, payload: try Self.xattrQueryPayload(size: size, name: name),
          replyCapacity: 16 + Int(size))
        guard reply.count == Int(size) else { throw FuseClientError.malformed }
        return reply
      } catch FuseClientError.remote(34) {  // ERANGE: the value changed size.
        continue
      }
    }
    throw FuseClientError.remote(34)
  }

  /// List every extended-attribute name as exact byte strings. FUSE packs
  /// the list as NUL-terminated concatenation; malformed or unterminated
  /// remote data is damage, never a partial list.
  public func listXattr(node: UInt64) throws -> [[UInt8]] {
    for _ in 0..<4 {
      do {
        let probe = try rpc(
          FuseWire.listxattr, node: node, payload: FuseWire.u32(0) + FuseWire.u32(0),
          replyCapacity: 24)
        guard probe.count == 8 else { throw FuseClientError.malformed }
        let size = Int(FuseWire.readU32(probe, 0))
        guard size != 0 else { return [] }
        let reply = try rpc(
          FuseWire.listxattr, node: node,
          payload: FuseWire.u32(UInt32(size)) + FuseWire.u32(0), replyCapacity: 16 + size)
        guard reply.count == size else { throw FuseClientError.malformed }
        var names: [[UInt8]] = []
        var start = 0
        for index in 0..<reply.count where reply[index] == 0 {
          guard index > start else { throw FuseClientError.malformed }
          names.append(Array(reply[start..<index]))
          start = index + 1
        }
        guard start == reply.count else { throw FuseClientError.malformed }
        return names
      } catch FuseClientError.remote(34) {
        continue
      }
    }
    throw FuseClientError.remote(34)
  }

  public func removeXattr(node: UInt64, name: [UInt8]) throws {
    guard !name.isEmpty, !name.contains(0) else { throw FuseClientError.invalid }
    _ = try rpc(FuseWire.removexattr, node: node, payload: name + [0], replyCapacity: 16)
  }

  /// Install one DAX translation for an open file handle. `flags` is the
  /// FUSE mapping mask: bit zero requests write access and bit one requests
  /// read access. Alignment and authoritative pin ownership belong to the
  /// device/server composition; this client validates only nonzero length,
  /// in-window range and nonzero supported flags before sending the exact
  /// forty-byte protocol input.
  public func setupMapping(
    node: UInt64, handle: UInt64, fileOffset: UInt64, length: UInt64, flags: UInt64,
    windowOffset: UInt64
  ) throws {
    guard length != 0, flags != 0, flags & ~UInt64(3) == 0,
      fileOffset <= UInt64.max - length,
      windowOffset <= UInt64.max - length
    else { throw FuseClientError.invalid }
    let payload = FuseWire.u64(handle) + FuseWire.u64(fileOffset) + FuseWire.u64(length)
      + FuseWire.u64(flags) + FuseWire.u64(windowOffset)
    _ = try rpc(FuseWire.setupmapping, node: node, payload: payload, replyCapacity: 16)
  }

  /// Remove exact non-overlapping DAX window ranges. The protocol input is a
  /// count followed by start/length pairs; composition is responsible for
  /// quiescing CPU access before unpinning the translations, because a FUSE
  /// success does not itself retract already dereferenced memory.
  public func removeMappings(node: UInt64, ranges: [(start: UInt64, length: UInt64)]) throws {
    guard !ranges.isEmpty, ranges.count <= 256 else { throw FuseClientError.invalid }
    var payload = FuseWire.u32(UInt32(ranges.count))
    var previousEnd: UInt64 = 0
    for range in ranges.sorted(by: { $0.start < $1.start }) {
      guard range.length != 0, range.start <= UInt64.max - range.length,
        ranges.count == 1 || range.start >= previousEnd
      else { throw FuseClientError.invalid }
      previousEnd = range.start + range.length
      payload += FuseWire.u64(range.start) + FuseWire.u64(range.length)
    }
    _ = try rpc(FuseWire.removemapping, node: node, payload: payload, replyCapacity: 16)
  }

  /// Ask the server to drop `nlookup` lookup references from `node`. FORGET
  /// is one-way hiprio traffic: virtio requires it on queue zero precisely so
  /// it cannot be trapped behind full ordinary request queues. The lookup
  /// count and node lifetime accounting that decide when this may be sent
  /// remain with the volume composition; sending it too early is a protocol
  /// authority bug this stateless client cannot repair.
  public func forget(node: UInt64, lookups: UInt64) throws {
    guard node != 0, lookups != 0 else { throw FuseClientError.invalid }
    _ = try rpc(
      FuseWire.forget, node: node, payload: FuseWire.u64(lookups),
      highPriority: true, replyCapacity: 0)
  }

  /// Batch exact lookup-reference drops. The wire input is the eight-byte
  /// count/padding header followed by sixteen-byte nodeid/nlookup pairs.
  /// Batching is an efficiency encoding only: every entry keeps its own exact
  /// count, and the count word must exactly match the entries sent.
  public func batchForget(_ entries: [(node: UInt64, lookups: UInt64)]) throws {
    guard !entries.isEmpty, entries.count <= 256 else { throw FuseClientError.invalid }
    var payload = FuseWire.u32(UInt32(entries.count)) + FuseWire.u32(0)
    for entry in entries {
      guard entry.node != 0, entry.lookups != 0 else { throw FuseClientError.invalid }
      payload += FuseWire.u64(entry.node) + FuseWire.u64(entry.lookups)
    }
    _ = try rpc(
      FuseWire.batchForget, node: 1, payload: payload,
      highPriority: true, replyCapacity: 0)
  }

  /// Interrupt one in-flight ordinary request by the unique transaction id
  /// visible in its input header. This is one-way hiprio traffic. Cancellation
  /// of the caller's wait, handle lifetime and any retry decision remain in
  /// the composition because a successful interrupt does not prove whether
  /// the interrupted mutation ran.
  public func interrupt(unique: UInt64) throws {
    guard unique != 0 else { throw FuseClientError.invalid }
    _ = try rpc(
      FuseWire.interrupt, node: 1, payload: FuseWire.u64(unique),
      highPriority: true, replyCapacity: 0)
  }

  /// End the session. Handles and lookup references belong to the session;
  /// composition must not use this client after destroy unless it performs a
  /// fresh initialization and rebuilds every node mapping.
  public func destroy() throws {
    _ = try rpc(FuseWire.destroy, node: 1, payload: [], replyCapacity: 16)
    session = nil
  }
}
