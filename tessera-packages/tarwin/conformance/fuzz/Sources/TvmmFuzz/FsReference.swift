import FuzzCore

/// The harness's own account of what a FUSE frame on a virtio-fs queue is
/// owed, from Virtio 1.3 section 5.11 (queue 0 is the high-priority queue
/// and carries FORGET, INTERRUPT and BATCH_FORGET only; a request is the
/// device-readable part of a chain and its reply the device-writable part),
/// FUSE 7.34 (`fuse_in_header`, `fuse_out_header`, `fuse_init_in`,
/// `fuse_init_out`, `fuse_setupmapping_in`, `fuse_removemapping_in`) and
/// tvmm decisions VM-015, VM-020 and VM-058 (7.34 exactly, every INIT
/// states its own byte order, a longer INIT is read for its first sixteen
/// bytes, the mapping operations belong to the device). Nothing
/// here is taken from the package under test.

/// Integers of one byte order.
struct FsWire: Equatable {
  let big: Bool

  func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
    let a = UInt16(bytes[at])
    let b = UInt16(bytes[at + 1])
    return big ? a << 8 | b : b << 8 | a
  }
  func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    var value: UInt32 = 0
    for i in 0..<4 { value |= UInt32(bytes[at + i]) << UInt32(8 * (big ? 3 - i : i)) }
    return value
  }
  func u64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<8 { value |= UInt64(bytes[at + i]) << UInt64(8 * (big ? 7 - i : i)) }
    return value
  }
  func put32(_ value: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32(8 * (big ? 3 - $0 : $0))) }
  }
  func put64(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * (big ? 7 - $0 : $0))) }
  }
}

enum FsOpcode {
  static let forget: UInt32 = 2
  static let initialize: UInt32 = 26
  static let interrupt: UInt32 = 36
  static let destroy: UInt32 = 38
  static let batchForget: UInt32 = 42
  static let setupMapping: UInt32 = 48
  static let removeMapping: UInt32 = 49
  static let mapAlignmentFlag: UInt32 = 1 << 26
}

/// A FUSE session as the driver and the folder service agreed it.
struct FsSessionModel: Equatable {
  var wire: FsWire
  /// Log2 of the mapping alignment, when the window was negotiated.
  var mapBits: Int?
}

/// What one unit of the DAX window shows.
struct FsUnit: Equatable {
  var file: UInt64
  var offset: UInt64
  var writable: Bool
}

/// A request as the folder service must be handed it.
struct FsRequest: Equatable {
  var opcode: UInt32
  var unique: UInt64
  var nodeid: UInt64
  var uid: UInt32
  var gid: UInt32
  var pid: UInt32
  var payload: [UInt8]
  var big: Bool
  var highPriority: Bool
}

enum FsVerdict {
  /// Not a frame the device can act on or answer as stated: nothing of it
  /// reaches the folder service and nothing changes.
  case malformed(String)
  /// INIT of a protocol version the device does not speak: an error reply.
  case version
  case initialize(minor: UInt32, readahead: UInt32, flags: UInt32)
  case oneWay(FsRequest)
  case delegate(FsRequest)
  /// A mapping operation in a session without the window: an error reply.
  case unsupportedMapping
  /// A mapping operation whose own fields rule it out: an error reply.
  case invalidMapping(String)
  case setup(nodeid: UInt64, handle: UInt64, fileOffset: UInt64, length: UInt64, write: Bool, window: UInt64)
  case remove([(start: UInt64, length: UInt64)])

  var kind: String {
    switch self {
    case .malformed(let why): return "malformed-\(why)"
    case .version: return "version"
    case .initialize: return "init"
    case .oneWay(let request): return "one-way-\(request.opcode)"
    case .delegate(let request):
      return request.opcode == FsOpcode.destroy ? "destroy" : "request"
    case .unsupportedMapping: return "mapping-unsupported"
    case .invalidMapping(let why): return "mapping-invalid-\(why)"
    case .setup: return "setup"
    case .remove: return "remove"
    }
  }
}

struct FsJudgement {
  var verdict: FsVerdict
  /// The byte order the frame is in, when that can be told.
  var wire: FsWire?
  var unique: UInt64 = 0
}

/// `input` is the device-readable part of the chain, `writable` the size
/// of its device-writable part.
func judgeFuseFrame(
  input: [UInt8], writable: UInt64, highPriority: Bool, session: FsSessionModel?,
  windowSize: UInt64
) -> FsJudgement {
  // `fuse_in_header` is forty bytes.
  guard input.count >= 40 else { return FsJudgement(verdict: .malformed("short")) }
  let little = FsWire(big: false)
  let big = FsWire(big: true)
  let wire: FsWire
  if little.u32(input, 4) == FsOpcode.initialize {
    wire = little
  } else if big.u32(input, 4) == FsOpcode.initialize {
    wire = big
  } else if let session {
    wire = session.wire
  } else {
    // No session: nothing says how to read the frame.
    return FsJudgement(verdict: .malformed("no-session"))
  }
  let opcode = wire.u32(input, 4)
  let unique = wire.u64(input, 8)
  func judged(_ verdict: FsVerdict) -> FsJudgement {
    FsJudgement(verdict: verdict, wire: wire, unique: unique)
  }
  guard UInt64(wire.u32(input, 0)) == UInt64(input.count) else { return judged(.malformed("length")) }
  let payload = Array(input[40...])
  let request = FsRequest(
    opcode: opcode, unique: unique, nodeid: wire.u64(input, 16), uid: wire.u32(input, 24),
    gid: wire.u32(input, 28), pid: wire.u32(input, 32), payload: payload, big: wire.big,
    highPriority: highPriority)
  let oneWay = [FsOpcode.forget, FsOpcode.interrupt, FsOpcode.batchForget].contains(opcode)
  guard oneWay == highPriority else { return judged(.malformed("queue")) }
  if highPriority {
    // One-way messages have no reply and mean something only in a session.
    guard session != nil, writable == 0 else { return judged(.malformed("one-way")) }
    let shaped: Bool
    if opcode == FsOpcode.batchForget {
      // `fuse_batch_forget_in` (count, dummy) and `count` entries of 16 bytes.
      shaped = payload.count >= 8 && (payload.count - 8) % 16 == 0
        && UInt64(wire.u32(payload, 0)) == UInt64((payload.count - 8) / 16)
    } else {
      // `fuse_forget_in` and `fuse_interrupt_in` are eight bytes each.
      shaped = payload.count == 8
    }
    return judged(shaped ? .oneWay(request) : .malformed("one-way-shape"))
  }
  // `fuse_out_header` is sixteen bytes.
  guard writable >= 16 else { return judged(.malformed("no-reply-room")) }
  if opcode == FsOpcode.initialize {
    // `fuse_init_in` since 7.6: major, minor, max_readahead, flags. Later
    // minors made it longer (7.36: sixty-four bytes); a 7.34 device reads
    // the sixteen bytes it knows of what such a driver sends (VM-058).
    guard payload.count >= 16 else { return judged(.malformed("init-shape")) }
    let major = wire.u32(payload, 0)
    let minor = wire.u32(payload, 4)
    guard major == 7, minor >= 34 else { return judged(.version) }
    // `fuse_init_out` since 7.23 is sixty-four bytes.
    guard writable >= 80 else { return judged(.malformed("init-reply-room")) }
    return judged(.initialize(minor: minor, readahead: wire.u32(payload, 8), flags: wire.u32(payload, 12)))
  }
  guard let session else { return judged(.malformed("no-session")) }
  guard opcode == FsOpcode.setupMapping || opcode == FsOpcode.removeMapping else {
    return judged(.delegate(request))
  }
  guard let bits = session.mapBits, windowSize != 0 else { return judged(.unsupportedMapping) }
  let unit = UInt64(1) << UInt64(bits)
  func placed(_ start: UInt64, _ length: UInt64) -> Bool {
    length != 0 && start % unit == 0 && length % unit == 0 && start <= windowSize
      && length <= windowSize - start
  }
  if opcode == FsOpcode.setupMapping {
    // `fuse_setupmapping_in`: fh, foffset, len, flags, moffset.
    guard payload.count == 40 else { return judged(.invalidMapping("shape")) }
    let fileOffset = wire.u64(payload, 8)
    let length = wire.u64(payload, 16)
    let flags = wire.u64(payload, 24)
    let window = wire.u64(payload, 32)
    // Flags: write 1, read 2; a mapping gives at least one of them.
    guard flags != 0, flags & ~3 == 0 else { return judged(.invalidMapping("flags")) }
    guard placed(window, length), fileOffset % unit == 0 else {
      return judged(.invalidMapping("range"))
    }
    return judged(
      .setup(
        nodeid: request.nodeid, handle: wire.u64(payload, 0), fileOffset: fileOffset,
        length: length, write: flags & 1 != 0, window: window))
  }
  // `fuse_removemapping_in` (count) and `count` entries of (moffset, len).
  guard payload.count >= 4 else { return judged(.invalidMapping("shape")) }
  let count = Int(min(wire.u32(payload, 0), 1 << 20))
  guard count != 0, payload.count == 4 + 16 * count else { return judged(.invalidMapping("shape")) }
  var ranges: [(start: UInt64, length: UInt64)] = []
  for index in 0..<count {
    let start = wire.u64(payload, 4 + 16 * index)
    let length = wire.u64(payload, 12 + 16 * index)
    guard placed(start, length) else { return judged(.invalidMapping("range")) }
    // One batch names each part of the window once.
    for other in ranges where start < other.start + other.length && other.start < start + length {
      return judged(.invalidMapping("overlap"))
    }
    ranges.append((start, length))
  }
  return judged(.remove(ranges))
}
