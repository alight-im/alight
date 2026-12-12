/// 9P2000.L operations used by network volumes.
///
/// 9P2000.L is the Linux/QEMU dialect of 9P. It keeps the base fid, walk,
/// read and write rules while replacing string errors with Linux errno
/// values and adding the metadata operations base 9P cannot express. The
/// encodings here are the exact little-endian wire shapes of the Linux 9P
/// implementation; no host `stat`, path or errno object crosses this layer.

public struct NinePLAttributes: Equatable, Sendable {
  public var valid: UInt64
  public var qid: NinePQid
  public var mode: UInt32
  public var uid: UInt32
  public var gid: UInt32
  public var linkCount: UInt64
  public var device: UInt64
  public var size: UInt64
  public var blockSize: UInt64
  public var blocks: UInt64

  public init(
    valid: UInt64, qid: NinePQid, mode: UInt32, uid: UInt32, gid: UInt32,
    linkCount: UInt64, device: UInt64, size: UInt64, blockSize: UInt64, blocks: UInt64
  ) {
    self.valid = valid
    self.qid = qid
    self.mode = mode
    self.uid = uid
    self.gid = gid
    self.linkCount = linkCount
    self.device = device
    self.size = size
    self.blockSize = blockSize
    self.blocks = blocks
  }
}

public struct NinePLStatfs: Equatable, Sendable {
  public var type: UInt32
  public var blockBytes: UInt32
  public var blocks: UInt64
  public var freeBlocks: UInt64
  public var availableBlocks: UInt64
  public var files: UInt64
  public var freeFiles: UInt64
  public var filesystemID: UInt64
  public var maximumNameBytes: UInt32
}

public struct NinePLDirectoryEntry: Equatable, Sendable {
  public var qid: NinePQid
  public var nextOffset: UInt64
  public var type: UInt8
  public var name: [UInt8]
}

/// One 9P2000.L byte-range lock claim or answer. `clientID` is opaque wire
/// bytes; the client neither interprets it as a host process nor exposes a
/// host pointer through it.
public struct NinePLock: Equatable, Sendable {
  public var type: UInt8
  public var start: UInt64
  public var length: UInt64
  public var processID: UInt32
  public var clientID: [UInt8]

  public init(type: UInt8, start: UInt64, length: UInt64, processID: UInt32, clientID: [UInt8]) {
    self.type = type
    self.start = start
    self.length = length
    self.processID = processID
    self.clientID = clientID
  }
}

public enum NinePL {
  /// Linux file type bits as they appear in `getattr` mode.
  public static let typeMask: UInt32 = 0o170000
  public static let typeRegular: UInt32 = 0o100000
  public static let typeDirectory: UInt32 = 0o040000
  public static let typeSymlink: UInt32 = 0o120000
  public static let typeFIFO: UInt32 = 0o010000
  public static let typeCharacterDevice: UInt32 = 0o020000
  public static let typeBlockDevice: UInt32 = 0o060000
  public static let typeSocket: UInt32 = 0o140000
  public static let qidSymlink: UInt8 = 0x02
  /// `setattr` valid bit for size.
  public static let setSize: UInt32 = 0x8
  /// Linux open flag bits as they appear in 9P2000.L `Tlopen`/`Tlcreate`.
  /// They are protocol constants, not values read from the hosting kernel.
  public static let openCreate: UInt32 = 0o100
  public static let openExclusive: UInt32 = 0o200
  public static let openTruncate: UInt32 = 0o1000
  public static let openAppend: UInt32 = 0o2000
  public static let openDirectory: UInt32 = 0o200000
  /// Linux 9P2000.L byte-range lock wire constants. QEMU answers lock
  /// operations at the server boundary because the client VFS maintains the
  /// lock state; these values are still exact protocol authority.
  public static let lockTypeRead: UInt8 = 0
  public static let lockTypeWrite: UInt8 = 1
  public static let lockTypeUnlocked: UInt8 = 2
  public static let lockSuccess: UInt8 = 0
  public static let lockFlagBlock: UInt32 = 1
  /// Linux `AT_REMOVEDIR` as it appears in a 9P2000.L `Tunlinkat` flags
  /// word. Like the open bits this is a wire constant: it is not the host
  /// platform's incidental `AT_REMOVEDIR` value.
  public static let unlinkAtDirectory: UInt32 = 0x200
  /// Linux xattrcreate authority bits as they appear on the wire.
  public static let xattrCreateOnly: UInt32 = 1
  public static let xattrReplaceOnly: UInt32 = 2
  /// QEMU/Linux's xattr value ceiling in bytes on the 9P2000.L wire.
  public static let xattrSizeMax: UInt64 = 65_536
  /// Linux errno values needed to preserve truthful A.5 statuses. These are
  /// protocol constants of 9P2000.L, not host platform errno values.
  public static let eperm: UInt32 = 1
  public static let enoent: UInt32 = 2
  public static let eio: UInt32 = 5
  public static let ebadf: UInt32 = 9
  public static let e2big: UInt32 = 7
  public static let enotdir: UInt32 = 20
  public static let eisdir: UInt32 = 21
  public static let enospc: UInt32 = 28
  public static let eexist: UInt32 = 17
  public static let einval: UInt32 = 22
  public static let enotempty: UInt32 = 39
  public static let enodata: UInt32 = 61
  public static let enotsup: UInt32 = 95
}

extension NinePClient {
  private func exact(_ reply: [UInt8], _ count: Int) throws {
    guard reply.count == count else { throw NinePClientError.malformed }
  }

  private func opened(_ reply: [UInt8]) throws -> NinePOpened {
    guard reply.count == 17 else { throw NinePClientError.malformed }
    return NinePOpened(qid: try NinePWire.readQid(reply, 0), ioUnit: NinePWire.readU32(reply, 13))
  }

  /// Opens a fid with 9P2000.L's u32 Linux open flags.
  public func lopen(_ fid: UInt32, flags: UInt32) throws -> NinePOpened {
    try opened(rpc(.tLOpen, payload: NinePWire.u32(fid) + NinePWire.u32(flags), expect: .rLOpen))
  }

  /// Creates and opens a regular file in one 9P2000.L operation. The fid is
  /// consumed exactly as in base Tcreate.
  public func lcreate(
    fid: UInt32, name: [UInt8], flags: UInt32, mode: UInt32, gid: UInt32 = 0
  ) throws -> NinePOpened {
    let payload = NinePWire.u32(fid) + (try NinePWire.string(name)) + NinePWire.u32(flags)
      + NinePWire.u32(mode) + NinePWire.u32(gid)
    return try opened(rpc(.tLCreate, payload: payload, expect: .rLCreate))
  }

  /// Issues Linux `Tmknod` exactly. The payload carries mode type bits,
  /// major, minor and gid after the name; regular files are the only node
  /// kind an A.5-backed server can represent, but this client does not hide
  /// the wire shape for peers that host broader node types.
  public func mknod(
    fid: UInt32, name: [UInt8], mode: UInt32, major: UInt32 = 0, minor: UInt32 = 0,
    gid: UInt32 = 0
  ) throws -> NinePQid {
    let payload = NinePWire.u32(fid) + (try NinePWire.string(name)) + NinePWire.u32(mode)
      + NinePWire.u32(major) + NinePWire.u32(minor) + NinePWire.u32(gid)
    let reply = try rpc(.tMknod, payload: payload, expect: .rMknod)
    try exact(reply, 13)
    return try NinePWire.readQid(reply, 0)
  }

  /// Creates a directory and answers its qid. Unlike `lcreate` the parent
  /// fid is not consumed or opened.
  public func mkdir(fid: UInt32, name: [UInt8], mode: UInt32, gid: UInt32 = 0) throws -> NinePQid {
    let payload = NinePWire.u32(fid) + (try NinePWire.string(name)) + NinePWire.u32(mode)
      + NinePWire.u32(gid)
    let reply = try rpc(.tMkdir, payload: payload, expect: .rMkdir)
    try exact(reply, 13)
    return try NinePWire.readQid(reply, 0)
  }

  /// Creates a symbolic link whose target is opaque byte content. The
  /// operation never resolves the target in this client or server request.
  public func symlink(
    in directory: UInt32, name: [UInt8], target: [UInt8], gid: UInt32 = 0
  ) throws -> NinePQid {
    let payload = NinePWire.u32(directory) + (try NinePWire.string(name))
      + (try NinePWire.string(target)) + NinePWire.u32(gid)
    let reply = try rpc(.tSymlink, payload: payload, expect: .rSymlink)
    try exact(reply, 13)
    return try NinePWire.readQid(reply, 0)
  }

  /// Reads the opaque target bytes of a symlink fid.
  public func readlink(_ fid: UInt32) throws -> [UInt8] {
    let reply = try rpc(.tReadlink, payload: NinePWire.u32(fid), expect: .rReadlink)
    guard reply.count >= 2 else { throw NinePClientError.malformed }
    let count = Int(NinePWire.readU16(reply, 0))
    guard reply.count == 2 + count else { throw NinePClientError.malformed }
    return Array(reply[2...])
  }

  /// Creates a hard link named `name` in `directory` to the object `fid`.
  public func link(_ fid: UInt32, into directory: UInt32, name: [UInt8]) throws {
    let payload = NinePWire.u32(directory) + NinePWire.u32(fid) + (try NinePWire.string(name))
    _ = try rpc(.tLink, payload: payload, expect: .rLink)
  }

  /// Renames the object represented by `fid` to `name` in `destination`.
  public func rename(fid: UInt32, into destination: UInt32, name: [UInt8]) throws {
    let payload = NinePWire.u32(fid) + NinePWire.u32(destination) + (try NinePWire.string(name))
    _ = try rpc(.tRename, payload: payload, expect: .rRename)
  }

  /// Renames between directory fids and names without requiring a fid for
  /// the moving object.
  public func renameat(
    from directory: UInt32, name: [UInt8], to destination: UInt32, newName: [UInt8]
  ) throws {
    let payload = NinePWire.u32(directory) + (try NinePWire.string(name))
      + NinePWire.u32(destination) + (try NinePWire.string(newName))
    _ = try rpc(.tRenameat, payload: payload, expect: .rRenameat)
  }

  /// Removes `name` beneath `directory`. The flags word is Linux's exact
  /// unlinkat authority: zero for a file or link and `AT_REMOVEDIR` for a
  /// directory, never a boolean approximation.
  public func unlinkat(from directory: UInt32, name: [UInt8], directoryTarget: Bool) throws {
    let payload = NinePWire.u32(directory) + (try NinePWire.string(name))
      + NinePWire.u32(directoryTarget ? NinePL.unlinkAtDirectory : 0)
    _ = try rpc(.tUnlinkat, payload: payload, expect: .rUnlinkat)
  }

  /// Reads 9P2000.L attributes. The reply is fixed-width through blocks and
  /// then carries ten further u64 time/generation fields; all are validated
  /// so a short server reply cannot be misparsed.
  public func getattr(_ fid: UInt32, mask: UInt64 = 0x0000_3fff) throws -> NinePLAttributes {
    let payload = NinePWire.u32(fid) + NinePWire.u64(mask)
    let reply = try rpc(.tGetattr, payload: payload, expect: .rGetattr)
    try exact(reply, 153)
    return NinePLAttributes(
      valid: NinePWire.readU64(reply, 0), qid: try NinePWire.readQid(reply, 8),
      mode: NinePWire.readU32(reply, 21), uid: NinePWire.readU32(reply, 25),
      gid: NinePWire.readU32(reply, 29), linkCount: NinePWire.readU64(reply, 33),
      device: NinePWire.readU64(reply, 41), size: NinePWire.readU64(reply, 49),
      blockSize: NinePWire.readU64(reply, 57), blocks: NinePWire.readU64(reply, 65))
  }

  /// Changes exactly the file length; ownership, mode and timestamps are not
  /// written. Zero time fields are inert because their valid bits are clear.
  public func setattrSize(_ fid: UInt32, size: UInt64) throws {
    var payload = NinePWire.u32(fid) + NinePWire.u32(NinePL.setSize)
    payload += NinePWire.u32(0) + NinePWire.u32(0) + NinePWire.u32(0)
    payload += NinePWire.u64(size)
    for _ in 0..<4 { payload += NinePWire.u64(0) }
    _ = try rpc(.tSetattr, payload: payload, expect: .rSetattr)
  }

  /// Queries server filesystem geometry through one fid of the filesystem.
  public func statfs(_ fid: UInt32) throws -> NinePLStatfs {
    let reply = try rpc(.tStatfs, payload: NinePWire.u32(fid), expect: .rStatfs)
    try exact(reply, 60)
    return NinePLStatfs(
      type: NinePWire.readU32(reply, 0), blockBytes: NinePWire.readU32(reply, 4),
      blocks: NinePWire.readU64(reply, 8), freeBlocks: NinePWire.readU64(reply, 16),
      availableBlocks: NinePWire.readU64(reply, 24), files: NinePWire.readU64(reply, 32),
      freeFiles: NinePWire.readU64(reply, 40), filesystemID: NinePWire.readU64(reply, 48),
      maximumNameBytes: NinePWire.readU32(reply, 56))
  }

  /// Reads one directory fragment. The input offset is the opaque offset of
  /// the previously returned entry (zero at the start), and each entry carries
  /// the offset to continue from.
  public func readdir(fid: UInt32, offset: UInt64, count: Int) throws -> [NinePLDirectoryEntry] {
    guard count >= 0, count <= Int(UInt32.max) else { throw NinePClientError.invalid }
    let payload = NinePWire.u32(fid) + NinePWire.u64(offset) + NinePWire.u32(UInt32(count))
    let reply = try rpc(.tReaddir, payload: payload, expect: .rReaddir)
    guard reply.count >= 4 else { throw NinePClientError.malformed }
    let countBytes = Int(NinePWire.readU32(reply, 0))
    guard reply.count == 4 + countBytes else { throw NinePClientError.malformed }
    var result: [NinePLDirectoryEntry] = []
    var at = 4
    let end = reply.count
    while at < end {
      guard end - at >= 24 else { throw NinePClientError.malformed }
      let qid = try NinePWire.readQid(reply, at)
      let next = NinePWire.readU64(reply, at + 13)
      let type = reply[at + 21]
      let length = Int(NinePWire.readU16(reply, at + 22))
      guard length != 0, end - at >= 24 + length else { throw NinePClientError.malformed }
      let name = Array(reply[(at + 24)..<(at + 24 + length)])
      result.append(NinePLDirectoryEntry(qid: qid, nextOffset: next, type: type, name: name))
      at += 24 + length
    }
    return result
  }

  /// Commits one fid on the server. `datasync` zero requests full metadata
  /// durability; callers decide which file and directory fids they changed.
  public func fsync(_ fid: UInt32, datasync: Bool = false) throws {
    let payload = NinePWire.u32(fid) + NinePWire.u32(datasync ? 1 : 0)
    _ = try rpc(.tFsync, payload: payload, expect: .rFsync)
  }

  /// Issues one Linux byte-range lock operation and answers its wire status
  /// byte. QEMU's server boundary reports success because the client VFS is
  /// the lock authority for one mounted connection; preserving that reply is
  /// interoperability, not a claim that A.5 gained lock objects.
  public func lock(fid: UInt32, claim: NinePLock, flags: UInt32) throws -> UInt8 {
    var payload = NinePWire.u32(fid) + [claim.type] + NinePWire.u32(flags)
    payload += NinePWire.u64(claim.start) + NinePWire.u64(claim.length)
    payload += NinePWire.u32(claim.processID) + (try NinePWire.string(claim.clientID))
    let reply = try rpc(.tLock, payload: payload, expect: .rLock)
    try exact(reply, 1)
    return reply[0]
  }

  /// Queries one byte-range lock. The 9P2000.L answer carries the type and
  /// echoes the exact range, process id and client-id bytes.
  public func getlock(fid: UInt32, claim: NinePLock) throws -> NinePLock {
    var payload = NinePWire.u32(fid) + [claim.type]
    payload += NinePWire.u64(claim.start) + NinePWire.u64(claim.length)
    payload += NinePWire.u32(claim.processID) + (try NinePWire.string(claim.clientID))
    let reply = try rpc(.tGetlock, payload: payload, expect: .rGetlock)
    guard reply.count >= 23 else { throw NinePClientError.malformed }
    let length = Int(NinePWire.readU16(reply, 21))
    guard reply.count == 23 + length else { throw NinePClientError.malformed }
    return NinePLock(
      type: reply[0], start: NinePWire.readU64(reply, 1), length: NinePWire.readU64(reply, 9),
      processID: NinePWire.readU32(reply, 17), clientID: Array(reply[23...]))
  }

  /// Opens the extended-attribute namespace or one attribute for reading.
  /// The returned fid is read with ordinary `read` and must be clunked.
  public func xattrwalk(from fid: UInt32, to newfid: UInt32, name: [UInt8]) throws -> UInt64 {
    let payload = NinePWire.u32(fid) + NinePWire.u32(newfid) + (try NinePWire.string(name))
    let reply = try rpc(.tXattrWalk, payload: payload, expect: .rXattrWalk)
    try exact(reply, 8)
    return NinePWire.readU64(reply, 0)
  }

  /// Prepares `fid` for one exact xattr value write stream. The value is
  /// supplied by later ordinary writes to the same fid; incomplete writes are
  /// never represented as a complete attribute by this layer.
  public func xattrcreate(fid: UInt32, name: [UInt8], size: UInt64, flags: UInt32 = 0) throws {
    let payload = NinePWire.u32(fid) + (try NinePWire.string(name)) + NinePWire.u64(size)
      + NinePWire.u32(flags)
    _ = try rpc(.tXattrCreate, payload: payload, expect: .rXattrCreate)
  }
}
