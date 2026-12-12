/// A synchronous 9P2000 client over one ordered byte stream.
///
/// The transport deliberately exposes only byte-stream operations. A hosted
/// composition may back it with a TCP socket or secure channel, while a
/// kernel/user-space Tarwin composition may back it with the network service
/// of its process. One file-system server request loop is synchronous, so
/// this client does one transaction at a time; callers that share it must
/// serialize it.

public protocol NinePByteTransport: AnyObject {
  /// Writes all bytes or fails the connection. No partial write is exposed.
  func writeAll(_ bytes: [UInt8]) -> Bool
  /// Reads exactly `count` bytes or fails the connection. No partial read
  /// is exposed; a timeout or close answers nil.
  func readAll(_ count: Int) -> [UInt8]?
}

public enum NinePClientError: Error, Equatable {
  case transport
  case malformed
  case remote([UInt8])
  /// A 9P2000.L Linux errno reply.
  case remoteError(UInt32)
  case versionMismatch
  case partialWalk
  case invalid
}

/// The protocol dialect selected by version negotiation.
public enum NinePDialect: Equatable, Sendable {
  case base, linux
}

public struct NinePOpened: Equatable, Sendable {
  public var qid: NinePQid
  public var ioUnit: UInt32
  public init(qid: NinePQid, ioUnit: UInt32) {
    self.qid = qid
    self.ioUnit = ioUnit
  }
}

/// One serialized 9P connection. The negotiated `maximumMessageBytes` is
/// authoritative for every later read/write fragment.
public final class NinePClient {
  public private(set) var maximumMessageBytes: Int
  public private(set) var dialect = NinePDialect.base
  private let transport: NinePByteTransport
  private var nextTag: UInt16 = 0

  public init(transport: NinePByteTransport, maximumMessageBytes: Int = 64 * 1024) {
    self.transport = transport
    self.maximumMessageBytes = maximumMessageBytes
  }

  private func tag() -> UInt16 {
    nextTag = nextTag &+ 1
    if nextTag == NineP.noTag { nextTag = 0 }
    return nextTag
  }

  /// Sends one frame and reads the matching reply. A frame for another tag,
  /// a malformed frame or a transport close is fatal to the caller's
  /// transaction; the transport object itself decides whether reconnecting
  /// is possible.
  func rpc(_ type: NinePMessageType, payload: [UInt8], expect: NinePMessageType) throws
    -> [UInt8]
  {
    let tag = type == .tVersion ? NineP.noTag : tag()
    let frame = try NinePWire.frame(type, tag: tag, payload: payload)
    guard transport.writeAll(frame) else { throw NinePClientError.transport }
    guard var head = transport.readAll(4), head.count == 4 else {
      throw NinePClientError.transport
    }
    let size = Int(NinePWire.readU32(head, 0))
    guard size >= 7, size <= maximumMessageBytes else { throw NinePClientError.malformed }
    guard let rest = transport.readAll(size - 4), rest.count == size - 4 else {
      throw NinePClientError.transport
    }
    head += rest
    let decoded = try NinePWire.frameTypeTagPayload(head)
    guard decoded.1 == tag else { throw NinePClientError.malformed }
    if decoded.0 == .rError {
      guard decoded.2.count >= 2 else { throw NinePClientError.malformed }
      let count = Int(NinePWire.readU16(decoded.2, 0))
      // Rerror is exactly one string. Accepting trailing bytes would let a
      // peer smuggle malformed extension data into a reply whose wire shape
      // this client claims to have validated.
      guard decoded.2.count == 2 + count else { throw NinePClientError.malformed }
      throw NinePClientError.remote(Array(decoded.2[2..<(2 + count)]))
    }
    if decoded.0 == .rLError {
      guard decoded.2.count == 4 else { throw NinePClientError.malformed }
      throw NinePClientError.remoteError(NinePWire.readU32(decoded.2, 0))
    }
    guard decoded.0 == expect else { throw NinePClientError.malformed }
    return decoded.2
  }

  /// Negotiates base 9P2000. The client intentionally rejects unknown
  /// dialects rather than silently changing wire semantics.
  public func version(maximumBytes: Int) throws {
    try version(maximumBytes: maximumBytes, preferLinux: false)
  }

  /// Negotiates 9P2000.L when `preferLinux` is true, accepting base 9P2000
  /// when that is the version the server selects. A server that explicitly
  /// answers `unknown` is offered base 9P2000 once; version negotiation is
  /// the protocol's resetless discovery exchange and no fid exists yet.
  public func version(maximumBytes: Int, preferLinux: Bool) throws {
    // 9P does not impose a large minimum msize; very small values simply
    // bound which operations can make progress. Keep only a frame/protocol
    // sanity floor here so tests and constrained transports exercise the real
    // fragmentation rules rather than a hidden policy constant.
    guard maximumBytes >= 64, maximumBytes <= Int(UInt32.max) else {
      throw NinePClientError.invalid
    }

    func exchange(_ versionBytes: [UInt8]) throws -> (Int, [UInt8]) {
      let payload = NinePWire.u32(UInt32(maximumBytes)) + (try NinePWire.string(versionBytes))
      let reply = try rpc(.tVersion, payload: payload, expect: .rVersion)
      guard reply.count >= 6 else { throw NinePClientError.malformed }
      let count = Int(NinePWire.readU16(reply, 4))
      guard reply.count == 6 + count else { throw NinePClientError.malformed }
      return (Int(NinePWire.readU32(reply, 0)), Array(reply[6...]))
    }

    let linux = Array(NineP.linuxVersion.utf8)
    let base = Array(NineP.version.utf8)
    var wanted = preferLinux ? linux : base
    var (serverMaximum, version) = try exchange(wanted)
    if preferLinux, version == Array("unknown".utf8) {
      wanted = base
      (serverMaximum, version) = try exchange(wanted)
    }
    if version == linux {
      dialect = .linux
    } else if version == base {
      dialect = .base
    } else {
      throw NinePClientError.versionMismatch
    }
    maximumMessageBytes = min(maximumBytes, serverMaximum)
    // 9P2000.L's fixed reply shapes impose a dialect floor base 9P does not
    // have: Rgetattr is always 160 bytes on the wire, so a smaller message
    // size could never carry a mandatory attribute reply. Negotiating such
    // a connection would produce a volume whose every operation fails after
    // the fact, so the floor is enforced here instead.
    if dialect == .linux, maximumMessageBytes < 160 { throw NinePClientError.invalid }
    nextTag = 0
  }

  public func attach(fid: UInt32, user: [UInt8], tree: [UInt8], authenticationFid: UInt32 = NineP.noFid)
    throws -> NinePQid
  {
    guard !user.contains(0), !tree.contains(0) else { throw NinePClientError.invalid }
    var payload = NinePWire.u32(fid) + NinePWire.u32(authenticationFid)
      + (try NinePWire.string(user)) + (try NinePWire.string(tree))
    // 9P2000.L carries the numeric user as a final u32. Tarwin has no
    // ambient user identity; zero is the composition-supplied loginless
    // identity, not ambient superuser authority inside the kernel.
    if dialect == .linux { payload += NinePWire.u32(0) }
    let reply = try rpc(.tAttach, payload: payload, expect: .rAttach)
    guard reply.count == 13 else { throw NinePClientError.malformed }
    return try NinePWire.readQid(reply, 0)
  }

  /// Walks `components` from `fid` into unused `newfid`. A zero-component
  /// walk is the protocol's fid clone operation. For a zero-component walk
  /// the reply carries no qids, so the returned array is empty.
  public func walk(fid: UInt32, newfid: UInt32, components: [[UInt8]]) throws -> [NinePQid] {
    // MAXWELEM is sixteen in 9P2000 even though the count field is wider.
    guard components.count <= 16 else { throw NinePClientError.invalid }
    var payload = NinePWire.u32(fid) + NinePWire.u32(newfid)
      + NinePWire.u16(UInt16(components.count))
    for component in components {
      guard !component.isEmpty, !component.contains(0), !component.contains(0x2f) else {
        throw NinePClientError.invalid
      }
      payload += try NinePWire.string(component)
    }
    let reply = try rpc(.tWalk, payload: payload, expect: .rWalk)
    guard reply.count >= 2 else { throw NinePClientError.malformed }
    let count = Int(NinePWire.readU16(reply, 0))
    guard reply.count == 2 + count * 13 else { throw NinePClientError.malformed }
    var qids: [NinePQid] = []
    for index in 0..<count { qids.append(try NinePWire.readQid(reply, 2 + index * 13)) }
    if qids.count != components.count {
      // The protocol requires the client to clunk a partial walk itself;
      // this client owns the fid allocation and removes it before failing.
      _ = try? clunk(newfid)
      throw NinePClientError.partialWalk
    }
    return qids
  }

  /// Flushes an outstanding request tag. This client issues requests
  /// synchronously, so ordinary volumes never have a second in-flight tag;
  /// the operation is still exact wire surface for transports that interleave
  /// frames externally. QEMU answers Rflush even when no active request has
  /// the old tag, making this a success-only cancellation boundary.
  public func flush(tag: UInt16) throws {
    _ = try rpc(.tFlush, payload: NinePWire.u16(tag), expect: .rFlush)
  }

  public func clunk(_ fid: UInt32) throws {
    _ = try rpc(.tClunk, payload: NinePWire.u32(fid), expect: .rClunk)
  }

  public func remove(_ fid: UInt32) throws {
    _ = try rpc(.tRemove, payload: NinePWire.u32(fid), expect: .rRemove)
  }

  public func open(_ fid: UInt32, mode: UInt8) throws -> NinePOpened {
    let reply = try rpc(.tOpen, payload: NinePWire.u32(fid) + [mode], expect: .rOpen)
    guard reply.count == 17 else { throw NinePClientError.malformed }
    return NinePOpened(
      qid: try NinePWire.readQid(reply, 0), ioUnit: NinePWire.readU32(reply, 13))
  }

  /// Creates beneath the directory represented by `fid`. In 9P this fid is
  /// consumed and becomes the new object, so callers pass a cloned fid when
  /// they still need the directory.
  public func create(fid: UInt32, name: [UInt8], permissions: UInt32, mode: UInt8) throws
    -> NinePOpened
  {
    guard !name.contains(0) else { throw NinePClientError.invalid }
    let payload = NinePWire.u32(fid) + (try NinePWire.string(name)) + NinePWire.u32(permissions)
      + [mode]
    let reply = try rpc(.tCreate, payload: payload, expect: .rCreate)
    guard reply.count == 17 else { throw NinePClientError.malformed }
    return NinePOpened(
      qid: try NinePWire.readQid(reply, 0), ioUnit: NinePWire.readU32(reply, 13))
  }

  public func read(fid: UInt32, offset: UInt64, count: Int) throws -> [UInt8] {
    guard count >= 0, count <= UInt32.max else { throw NinePClientError.invalid }
    let payload = NinePWire.u32(fid) + NinePWire.u64(offset) + NinePWire.u32(UInt32(count))
    let reply = try rpc(.tRead, payload: payload, expect: .rRead)
    guard reply.count >= 4 else { throw NinePClientError.malformed }
    let produced = Int(NinePWire.readU32(reply, 0))
    guard produced <= count, reply.count == 4 + produced else { throw NinePClientError.malformed }
    return Array(reply[4...])
  }

  public func write(fid: UInt32, offset: UInt64, bytes: [UInt8]) throws -> Int {
    guard bytes.count <= UInt32.max else { throw NinePClientError.invalid }
    let payload = NinePWire.u32(fid) + NinePWire.u64(offset) + NinePWire.u32(UInt32(bytes.count))
      + bytes
    let reply = try rpc(.tWrite, payload: payload, expect: .rWrite)
    guard reply.count == 4 else { throw NinePClientError.malformed }
    let written = Int(NinePWire.readU32(reply, 0))
    guard written <= bytes.count else { throw NinePClientError.malformed }
    return written
  }

  public func stat(_ fid: UInt32) throws -> NinePStat {
    let reply = try rpc(.tStat, payload: NinePWire.u32(fid), expect: .rStat)
    let (stat, used) = try NinePWire.statPayloadFrom(reply)
    guard used == reply.count else { throw NinePClientError.malformed }
    return stat
  }

  public func wstat(_ fid: UInt32, stat: NinePStat) throws {
    let payload = NinePWire.u32(fid) + (try NinePWire.statPayload(stat))
    _ = try rpc(.tWstat, payload: payload, expect: .rWstat)
  }
}
