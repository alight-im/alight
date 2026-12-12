/// Wire encoding for the 9P2000 network file-system protocol.
///
/// 9P messages are little-endian frames of `size[4] type[1] tag[2] payload`.
/// The size includes the seven-byte frame header. This file is deliberately
/// independent of sockets: Tarwin's file-system server composes the codec
/// with the byte transport supplied by its network process.
public enum NinePMessageType: UInt8, Equatable, Sendable {
  // 9P2000.L operations occupy the low-numbered extension space.
  case rLError = 7
  case tStatfs = 8, rStatfs = 9
  case tLOpen = 12, rLOpen = 13
  case tLCreate = 14, rLCreate = 15
  case tSymlink = 16, rSymlink = 17
  case tMknod = 18, rMknod = 19
  case tRename = 20, rRename = 21
  case tReadlink = 22, rReadlink = 23
  case tGetattr = 24, rGetattr = 25
  case tSetattr = 26, rSetattr = 27
  case tXattrWalk = 30, rXattrWalk = 31
  case tXattrCreate = 32, rXattrCreate = 33
  case tReaddir = 40, rReaddir = 41
  case tFsync = 50, rFsync = 51
  case tLock = 52, rLock = 53
  case tGetlock = 54, rGetlock = 55
  case tLink = 70, rLink = 71
  case tMkdir = 72, rMkdir = 73
  case tRenameat = 74, rRenameat = 75
  case tUnlinkat = 76, rUnlinkat = 77

  case tVersion = 100, rVersion = 101
  case tAuth = 102, rAuth = 103
  case tAttach = 104, rAttach = 105
  case rError = 107
  case tFlush = 108, rFlush = 109
  case tWalk = 110, rWalk = 111
  case tOpen = 112, rOpen = 113
  case tCreate = 114, rCreate = 115
  case tRead = 116, rRead = 117
  case tWrite = 118, rWrite = 119
  case tClunk = 120, rClunk = 121
  case tRemove = 122, rRemove = 123
  case tStat = 124, rStat = 125
  case tWstat = 126, rWstat = 127
}

public enum NineP {
  public static let noTag: UInt16 = 0xffff
  public static let noFid: UInt32 = .max
  public static let version = "9P2000"
  public static let linuxVersion = "9P2000.L"
  /// 9P open modes.
  public static let oRead: UInt8 = 0
  public static let oWrite: UInt8 = 1
  public static let oReadWrite: UInt8 = 2
  public static let oTrunc: UInt8 = 0x10
  /// Mode bits defined by 9P2000 (and the common 9P2000.u symlink bit,
  /// which is only interpreted when a server sets it in a stat).
  public static let dmDir: UInt32 = 0x8000_0000
  public static let dmAppend: UInt32 = 0x4000_0000
  public static let dmExclusive: UInt32 = 0x2000_0000
  public static let dmMount: UInt32 = 0x1000_0000
  public static let dmAuth: UInt32 = 0x0800_0000
  public static let dmTmp: UInt32 = 0x0400_0000
  public static let dmSymlink: UInt32 = 0x0200_0000
  public static let dmDevice: UInt32 = 0x0080_0000
  public static let dmNamedPipe: UInt32 = 0x0020_0000
  public static let dmSocket: UInt32 = 0x0010_0000
  public static let dmSetuid: UInt32 = 0x0008_0000
  public static let dmSetgid: UInt32 = 0x0004_0000
  /// Values meaning "do not change this field" in a Twstat record.
  public static let noTouch16: UInt16 = .max
  public static let noTouch32: UInt32 = .max
  public static let noTouch64: UInt64 = .max
}

/// A 9P qid, the server's stable object identity plus change version.
public struct NinePQid: Equatable, Sendable {
  public var type: UInt8
  public var version: UInt32
  public var path: UInt64
  public init(type: UInt8, version: UInt32, path: UInt64) {
    self.type = type
    self.version = version
    self.path = path
  }
}

/// A decoded 9P directory-entry/status record. Strings are bytes rather
/// than Unicode because the protocol's character encoding is the server's
/// and Tarwin file names are byte strings.
public struct NinePStat: Equatable, Sendable {
  public var type: UInt16
  public var device: UInt32
  public var qid: NinePQid
  public var mode: UInt32
  public var atime: UInt32
  public var mtime: UInt32
  public var length: UInt64
  public var name: [UInt8]
  public var uid: [UInt8]
  public var gid: [UInt8]
  public var muid: [UInt8]

  public init(
    type: UInt16 = 0, device: UInt32 = 0, qid: NinePQid = NinePQid(type: 0, version: 0, path: 0),
    mode: UInt32 = 0, atime: UInt32 = 0, mtime: UInt32 = 0, length: UInt64 = 0,
    name: [UInt8] = [], uid: [UInt8] = [], gid: [UInt8] = [], muid: [UInt8] = []
  ) {
    self.type = type
    self.device = device
    self.qid = qid
    self.mode = mode
    self.atime = atime
    self.mtime = mtime
    self.length = length
    self.name = name
    self.uid = uid
    self.gid = gid
    self.muid = muid
  }

  /// A wstat record that changes length only; all other mutable fields use
  /// 9P's no-touch sentinels.
  public static func resizeOnly(to length: UInt64) -> NinePStat {
    NinePStat(
      type: NineP.noTouch16, device: NineP.noTouch32,
      qid: NinePQid(type: 0xff, version: .max, path: NineP.noTouch64),
      mode: NineP.noTouch32, atime: NineP.noTouch32, mtime: NineP.noTouch32,
      length: length)
  }

  /// A wstat record whose every field is a no-touch sentinel. Plan 9
  /// permits a server to interpret this as a stable-storage commit request.
  public static var noTouch: NinePStat { resizeOnly(to: NineP.noTouch64) }

  /// A wstat record that changes only the final name component.
  public static func renameOnly(to name: [UInt8]) -> NinePStat {
    var stat = noTouch
    stat.name = name
    return stat
  }
}

public enum NinePWireError: Error, Equatable {
  case shortFrame, oversizedFrame, badMessage, badStat, stringTooLong
}

/// Byte-level encoder/decoder for one 9P frame. The helpers are fixed-size
/// value operations and never retain input storage.
public enum NinePWire {
  public static func u16(_ value: UInt16) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
  }
  public static func u32(_ value: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (UInt32($0) * 8)) }
  }
  public static func u64(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) }
  }
  public static func string(_ bytes: [UInt8]) throws -> [UInt8] {
    guard bytes.count <= UInt16.max else { throw NinePWireError.stringTooLong }
    return u16(UInt16(bytes.count)) + bytes
  }
  public static func qid(_ qid: NinePQid) -> [UInt8] {
    [qid.type] + u32(qid.version) + u64(qid.path)
  }

  /// Encodes the canonical machine-independent stat record as it appears
  /// in directory data. Its leading size counts every following byte.
  public static func stat(_ stat: NinePStat) throws -> [UInt8] {
    let fixed = u16(stat.type) + u32(stat.device) + qid(stat.qid) + u32(stat.mode)
      + u32(stat.atime) + u32(stat.mtime) + u64(stat.length)
    let body = try fixed + string(stat.name) + string(stat.uid) + string(stat.gid)
      + string(stat.muid)
    guard body.count <= UInt16.max else { throw NinePWireError.oversizedFrame }
    return u16(UInt16(body.count)) + body
  }

  /// Encodes the stat variable-length datum used by Twstat and Rstat.
  /// Outside directory data 9P repeats the size: the payload is `n[2]`,
  /// followed by an n-byte stat record whose own leading size is `n - 2`.
  /// Thus the outer value equals the complete directory-style record count.
  public static func statPayload(_ stat: NinePStat) throws -> [UInt8] {
    let record = try self.stat(stat)
    guard record.count <= UInt16.max else { throw NinePWireError.oversizedFrame }
    return u16(UInt16(record.count)) + record
  }

  /// Decodes the Twstat/Rstat variable-length stat datum and answers the
  /// record with bytes consumed. Directory data should use
  /// `statFromDirectory` instead because it does not carry the outer count.
  public static func statPayloadFrom(_ bytes: [UInt8], at offset: Int = 0) throws
    -> (NinePStat, Int)
  {
    guard bytes.count - offset >= 2 else { throw NinePWireError.badStat }
    let outer = Int(readU16(bytes, offset))
    guard outer >= 2, offset + 2 + outer <= bytes.count else {
      throw NinePWireError.badStat
    }
    let (stat, used) = try statFromDirectory(bytes, at: offset + 2)
    guard used == outer else { throw NinePWireError.badStat }
    return (stat, 2 + used)
  }

  public static func frame(_ type: NinePMessageType, tag: UInt16, payload: [UInt8]) throws
    -> [UInt8]
  {
    let size = payload.count + 7
    guard size <= UInt32.max else { throw NinePWireError.oversizedFrame }
    return u32(UInt32(size)) + [type.rawValue] + u16(tag) + payload
  }

  /// Decodes one complete frame. `bytes` must contain exactly one frame.
  public static func frameTypeTagPayload(_ bytes: [UInt8]) throws
    -> (NinePMessageType, UInt16, [UInt8])
  {
    guard bytes.count >= 7 else { throw NinePWireError.shortFrame }
    let size = Int(readU32(bytes, 0))
    guard size == bytes.count, size >= 7 else { throw NinePWireError.badMessage }
    guard let type = NinePMessageType(rawValue: bytes[4]) else {
      throw NinePWireError.badMessage
    }
    return (type, readU16(bytes, 5), Array(bytes[7...]))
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
  public static func readQid(_ bytes: [UInt8], _ offset: Int) throws -> NinePQid {
    guard bytes.count - offset >= 13 else { throw NinePWireError.shortFrame }
    return NinePQid(
      type: bytes[offset], version: readU32(bytes, offset + 1), path: readU64(bytes, offset + 5))
  }

  /// Decodes one stat record from the start of `bytes` and answers it with
  /// the number of input bytes it occupied. The input may be followed by
  /// another record, as it is in directory data.
  public static func statFromDirectory(_ bytes: [UInt8], at offset: Int = 0) throws
    -> (NinePStat, Int)
  {
    guard bytes.count - offset >= 2 else { throw NinePWireError.badStat }
    let size = Int(readU16(bytes, offset))
    // Fixed fields occupy 39 bytes and the four shortest possible strings
    // occupy two length bytes each.
    guard size >= 47, offset + 2 + size <= bytes.count else { throw NinePWireError.badStat }
    var at = offset + 2
    let end = at + size
    func take(_ count: Int) throws -> [UInt8] {
      guard at + count <= end else { throw NinePWireError.badStat }
      let result = Array(bytes[at..<(at + count)])
      at += count
      return result
    }
    func number16() throws -> UInt16 {
      let b = try take(2)
      return readU16(b, 0)
    }
    func number32() throws -> UInt32 {
      let b = try take(4)
      return readU32(b, 0)
    }
    func number64() throws -> UInt64 {
      let b = try take(8)
      return readU64(b, 0)
    }
    func text() throws -> [UInt8] {
      let count = Int(try number16())
      return try take(count)
    }
    let type = try number16()
    let device = try number32()
    let qidType = try take(1)[0]
    let qid = NinePQid(type: qidType, version: try number32(), path: try number64())
    let mode = try number32()
    let atime = try number32()
    let mtime = try number32()
    let length = try number64()
    let name = try text()
    let uid = try text()
    let gid = try text()
    let muid = try text()
    guard at == end else { throw NinePWireError.badStat }
    return (
      NinePStat(
        type: type, device: device, qid: qid, mode: mode, atime: atime, mtime: mtime,
        length: length, name: name, uid: uid, gid: gid, muid: muid),
      2 + size
    )
  }
}
