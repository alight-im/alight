// The harness's own reading of tvmm's migration bytes (decision VM-024 and
// the layouts stated beside the frame types): the memory frame, the stopped
// state frame and the authenticated envelope, with SHA-256 (FIPS 180-4) and
// HMAC (RFC 2104) written here so that a tag is judged by a second
// implementation and not by the one that made it.

struct ReferenceSHA256 {
  private static let k: [UInt32] = [
    0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4,
    0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe,
    0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f,
    0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da, 0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
    0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc,
    0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b,
    0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070, 0x19a4_c116,
    0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
    0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7,
    0xc671_78f2,
  ]

  private var h: [UInt32] = [
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab,
    0x5be0_cd19,
  ]
  private var block = [UInt8](repeating: 0, count: 64)
  private var held = 0
  private var total: UInt64 = 0

  private mutating func compress(_ bytes: UnsafeBufferPointer<UInt8>, _ at: Int) {
    var w = [UInt32](repeating: 0, count: 64)
    Self.k.withUnsafeBufferPointer { k in
      w.withUnsafeMutableBufferPointer { w in
        for i in 0..<16 {
          let o = at + i * 4
          w[i] = UInt32(bytes[o]) << 24 | UInt32(bytes[o + 1]) << 16 | UInt32(bytes[o + 2]) << 8
            | UInt32(bytes[o + 3])
        }
        for i in 16..<64 {
          let x = w[i - 15]
          let y = w[i - 2]
          let s0 = (x >> 7 | x << 25) ^ (x >> 18 | x << 14) ^ (x >> 3)
          let s1 = (y >> 17 | y << 15) ^ (y >> 19 | y << 13) ^ (y >> 10)
          w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = h[0]
        var b = h[1]
        var c = h[2]
        var d = h[3]
        var e = h[4]
        var f = h[5]
        var g = h[6]
        var hh = h[7]
        for i in 0..<64 {
          let s1 = (e >> 6 | e << 26) ^ (e >> 11 | e << 21) ^ (e >> 25 | e << 7)
          let t1 = hh &+ s1 &+ ((e & f) ^ (~e & g)) &+ k[i] &+ w[i]
          let s0 = (a >> 2 | a << 30) ^ (a >> 13 | a << 19) ^ (a >> 22 | a << 10)
          let t2 = s0 &+ ((a & b) ^ (a & c) ^ (b & c))
          hh = g
          g = f
          f = e
          e = d &+ t1
          d = c
          c = b
          b = a
          a = t1 &+ t2
        }
        h[0] &+= a
        h[1] &+= b
        h[2] &+= c
        h[3] &+= d
        h[4] &+= e
        h[5] &+= f
        h[6] &+= g
        h[7] &+= hh
      }
    }
  }

  mutating func add(_ bytes: [UInt8]) {
    total &+= UInt64(bytes.count)
    var at = 0
    if held != 0 {
      while at < bytes.count, held < 64 {
        block[held] = bytes[at]
        held += 1
        at += 1
      }
      guard held == 64 else { return }
      let full = block
      full.withUnsafeBufferPointer { compress($0, 0) }
      held = 0
    }
    bytes.withUnsafeBufferPointer { buffer in
      while bytes.count - at >= 64 {
        compress(buffer, at)
        at += 64
      }
    }
    while at < bytes.count {
      block[held] = bytes[at]
      held += 1
      at += 1
    }
  }

  mutating func finish() -> [UInt8] {
    let bits = total &* 8
    var tail: [UInt8] = [0x80]
    while (held + tail.count) % 64 != 56 { tail.append(0) }
    for i in 0..<8 { tail.append(UInt8(truncatingIfNeeded: bits >> UInt64(8 * (7 - i)))) }
    add(tail)
    var out: [UInt8] = []
    for word in h {
      for i in 0..<4 { out.append(UInt8(truncatingIfNeeded: word >> UInt32(8 * (3 - i)))) }
    }
    return out
  }

  static func hash(_ bytes: [UInt8]) -> [UInt8] {
    var state = ReferenceSHA256()
    state.add(bytes)
    return state.finish()
  }
}

func referenceHMAC(key: [UInt8], _ parts: [[UInt8]]) -> [UInt8] {
  var block = key.count > 64 ? ReferenceSHA256.hash(key) : key
  block += [UInt8](repeating: 0, count: 64 - block.count)
  var inner = ReferenceSHA256()
  inner.add(block.map { $0 ^ 0x36 })
  for part in parts { inner.add(part) }
  var outer = ReferenceSHA256()
  outer.add(block.map { $0 ^ 0x5c })
  outer.add(inner.finish())
  return outer.finish()
}

/// The fields of a memory frame as they stand on the wire, valid or not.
struct MemoryFields: Equatable {
  var kind: UInt16 = 1
  var epoch: UInt64 = 0
  var sequence: UInt64 = 0
  var firstPage: UInt64 = 0
  var pageCount: UInt32 = 0
  var shift: UInt8 = 12
  var payload: [UInt8] = []
}

/// The fields of a stopped-state frame as they stand on the wire.
struct StateFields: Equatable {
  var kind: UInt16 = 1
  var epoch: UInt64 = 0
  var sequence: UInt64 = 0
  var index: UInt32 = 0
  var payload: [UInt8] = []
}

enum Read<Frame: Equatable>: Equatable {
  case frame(Frame, consumed: Int)
  /// The bytes end before the frame they begin does.
  case short
  case refused(String)

  var reason: String {
    switch self {
    case .frame: return "sound"
    case .short: return "short"
    case .refused(let why): return why
    }
  }
}

enum MigrationReference {
  static let payloadLimit = 1 << 20
  static let domain = Array("tvmm migration authentication v1".utf8)

  static func word(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<width { value |= UInt64(bytes[at + i]) << UInt64(8 * i) }
    return value
  }

  static func put(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
    for i in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(8 * i))) }
  }

  /// The 44-byte header and payload, whatever the fields say.
  static func write(_ f: MemoryFields) -> [UInt8] {
    var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x4d]
    put(&bytes, 1, 2)
    put(&bytes, UInt64(f.kind), 2)
    put(&bytes, f.epoch, 8)
    put(&bytes, f.sequence, 8)
    put(&bytes, f.firstPage, 8)
    put(&bytes, UInt64(f.pageCount), 4)
    put(&bytes, UInt64(f.shift), 1)
    put(&bytes, 0, 3)
    put(&bytes, UInt64(f.payload.count), 4)
    return bytes + f.payload
  }

  /// The 36-byte header and payload, whatever the fields say.
  static func write(_ f: StateFields) -> [UInt8] {
    var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x53]
    put(&bytes, 1, 2)
    put(&bytes, UInt64(f.kind), 2)
    put(&bytes, f.epoch, 8)
    put(&bytes, f.sequence, 8)
    put(&bytes, UInt64(f.index), 4)
    put(&bytes, 0, 4)
    put(&bytes, UInt64(f.payload.count), 4)
    return bytes + f.payload
  }

  /// What the wire lets a memory frame be, apart from having all its bytes.
  static func fault(_ f: MemoryFields, declaredBytes: UInt64) -> String? {
    guard f.shift == 12 || f.shift == 14 else { return "page-shift" }
    guard f.sequence != .max else { return "last-sequence" }
    switch f.kind {
    case 1:
      guard f.pageCount != 0 else { return "empty-run" }
      guard UInt64(f.pageCount) <= UInt64(payloadLimit) >> UInt64(f.shift) else {
        return "run-over-limit"
      }
      guard declaredBytes == UInt64(f.pageCount) << UInt64(f.shift) else {
        return "length-differs"
      }
    case 2:
      guard f.firstPage == 0, f.pageCount == 0, declaredBytes == 0 else {
        return "finish-carries"
      }
    default: return "kind"
    }
    return nil
  }

  static func memory(_ bytes: [UInt8]) -> Read<MemoryFields> {
    guard bytes.count >= 44 else { return .short }
    guard Array(bytes[0..<4]) == [0x54, 0x56, 0x4d, 0x4d] else { return .refused("magic") }
    guard word(bytes, 4, 2) == 1 else { return .refused("version") }
    guard word(bytes, 37, 3) == 0 else { return .refused("reserved") }
    var f = MemoryFields()
    f.kind = UInt16(word(bytes, 6, 2))
    f.epoch = word(bytes, 8, 8)
    f.sequence = word(bytes, 16, 8)
    f.firstPage = word(bytes, 24, 8)
    f.pageCount = UInt32(word(bytes, 32, 4))
    f.shift = UInt8(word(bytes, 36, 1))
    let declared = word(bytes, 40, 4)
    if let fault = fault(f, declaredBytes: declared) { return .refused(fault) }
    guard bytes.count - 44 >= Int(declared) else { return .short }
    f.payload = Array(bytes[44..<44 + Int(declared)])
    return .frame(f, consumed: 44 + Int(declared))
  }

  static func fault(_ f: StateFields, declaredBytes: UInt64) -> String? {
    guard f.sequence != .max else { return "last-sequence" }
    guard declaredBytes <= UInt64(payloadLimit) else { return "payload-over-limit" }
    switch f.kind {
    case 1:
      guard f.index < 512 else { return "cpu-index" }
      guard declaredBytes != 0 else { return "empty-cpu" }
    case 2: guard f.index < 64 else { return "device-index" }
    case 3: guard f.index == 0, declaredBytes == 0 else { return "finish-carries" }
    default: return "kind"
    }
    return nil
  }

  static func state(_ bytes: [UInt8]) -> Read<StateFields> {
    guard bytes.count >= 36 else { return .short }
    guard Array(bytes[0..<4]) == [0x54, 0x56, 0x4d, 0x53] else { return .refused("magic") }
    guard word(bytes, 4, 2) == 1 else { return .refused("version") }
    guard word(bytes, 28, 4) == 0 else { return .refused("reserved") }
    var f = StateFields()
    f.kind = UInt16(word(bytes, 6, 2))
    f.epoch = word(bytes, 8, 8)
    f.sequence = word(bytes, 16, 8)
    f.index = UInt32(word(bytes, 24, 4))
    let declared = word(bytes, 32, 4)
    if let fault = fault(f, declaredBytes: declared) { return .refused(fault) }
    guard bytes.count - 36 >= Int(declared) else { return .short }
    f.payload = Array(bytes[36..<36 + Int(declared)])
    return .frame(f, consumed: 36 + Int(declared))
  }

  struct Envelope: Equatable {
    var stream: UInt16
    var direction: UInt16
    var epoch: UInt64
    var sequence: UInt64
    var payload: [UInt8]
  }

  /// The 32-byte header, the inner bytes and the tag under `key`.
  static func seal(_ e: Envelope, key: [UInt8]) -> [UInt8] {
    var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x41]
    put(&bytes, 1, 2)
    put(&bytes, UInt64(e.stream), 2)
    put(&bytes, UInt64(e.direction), 2)
    put(&bytes, 0, 2)
    put(&bytes, e.epoch, 8)
    put(&bytes, e.sequence, 8)
    put(&bytes, UInt64(e.payload.count), 4)
    let tag = referenceHMAC(key: key, [domain, bytes, e.payload])
    return bytes + e.payload + tag
  }

  /// An envelope from the source for `stream`, proven under `key`.
  static func open(_ bytes: [UInt8], stream: UInt16, key: [UInt8]) -> Read<Envelope> {
    guard bytes.count >= 64 else { return .short }
    guard Array(bytes[0..<4]) == [0x54, 0x56, 0x4d, 0x41] else { return .refused("magic") }
    guard word(bytes, 4, 2) == 1 else { return .refused("version") }
    guard word(bytes, 6, 2) == UInt64(stream) else { return .refused("stream") }
    guard word(bytes, 8, 2) == 1 else { return .refused("direction") }
    guard word(bytes, 10, 2) == 0 else { return .refused("reserved") }
    let sequence = word(bytes, 20, 8)
    guard sequence != .max else { return .refused("last-sequence") }
    let declared = word(bytes, 28, 4)
    guard declared <= UInt64(payloadLimit + 44) else { return .refused("payload-over-limit") }
    guard bytes.count - 64 >= Int(declared) else { return .short }
    let end = 32 + Int(declared)
    let payload = Array(bytes[32..<end])
    let tag = referenceHMAC(key: key, [domain, Array(bytes[0..<32]), payload])
    guard Array(bytes[end..<end + 32]) == tag else { return .refused("tag") }
    return .frame(
      Envelope(
        stream: UInt16(stream), direction: 1, epoch: word(bytes, 12, 8), sequence: sequence,
        payload: payload), consumed: end + 32)
  }

  /// A memory envelope: proven, wholly one frame, at the position it claims.
  static func memoryEnvelope(_ bytes: [UInt8], key: [UInt8]) -> Read<MemoryFields> {
    switch open(bytes, stream: 1, key: key) {
    case .short: return .short
    case .refused(let why): return .refused(why)
    case .frame(let envelope, let consumed):
      guard case .frame(let frame, let inner) = memory(envelope.payload),
        inner == envelope.payload.count
      else { return .refused("inner") }
      guard frame.epoch == envelope.epoch, frame.sequence == envelope.sequence else {
        return .refused("transplanted")
      }
      return .frame(frame, consumed: consumed)
    }
  }

  static func stateEnvelope(_ bytes: [UInt8], key: [UInt8]) -> Read<StateFields> {
    switch open(bytes, stream: 2, key: key) {
    case .short: return .short
    case .refused(let why): return .refused(why)
    case .frame(let envelope, let consumed):
      guard case .frame(let frame, let inner) = state(envelope.payload),
        inner == envelope.payload.count
      else { return .refused("inner") }
      guard frame.epoch == envelope.epoch, frame.sequence == envelope.sequence else {
        return .refused("transplanted")
      }
      return .frame(frame, consumed: consumed)
    }
  }

  /// The runs a dirty bitmap stands for: each as long as the pages are
  /// consecutive, cut only where a frame is full. Nil for a bitmap that is
  /// not the memory's.
  static func runs(words: [UInt64], firstPage: UInt64, pageCount: UInt64, shift: UInt8)
    -> [(first: UInt64, count: UInt32)]?
  {
    guard shift == 12 || shift == 14, pageCount != 0 else { return nil }
    let (_, overflow) = firstPage.addingReportingOverflow(pageCount - 1)
    guard !overflow else { return nil }
    guard UInt64(words.count) == (pageCount - 1) / 64 + 1 else { return nil }
    let most = UInt64(payloadLimit) >> UInt64(shift)
    var out: [(first: UInt64, count: UInt32)] = []
    var open: (first: UInt64, count: UInt64)?
    for (index, value) in words.enumerated() {
      for bit in 0..<64 where value >> UInt64(bit) & 1 != 0 {
        let offset = UInt64(index) * 64 + UInt64(bit)
        guard offset < pageCount else { return nil }
        let page = firstPage + offset
        if let run = open, run.first + run.count == page, run.count < most {
          open = (run.first, run.count + 1)
        } else {
          if let run = open { out.append((run.first, UInt32(run.count))) }
          open = (page, 1)
        }
      }
    }
    if let run = open { out.append((run.first, UInt32(run.count))) }
    return out
  }
}
