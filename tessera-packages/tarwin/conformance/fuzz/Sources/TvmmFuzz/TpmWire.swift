// The TPM 2.0 wire as the harness writes and reads it: big-endian fields,
// command and response headers, the authorization area (TPM 2.0 Library
// Part 1 section 18, Part 3 section 4) and the commands of tvmm's profile.

struct TpmWriter {
  var bytes: [UInt8] = []
  mutating func u8(_ value: UInt8) { bytes.append(value) }
  mutating func u16(_ value: UInt16) {
    bytes.append(UInt8(value >> 8))
    bytes.append(UInt8(truncatingIfNeeded: value))
  }
  mutating func u32(_ value: UInt32) {
    u16(UInt16(value >> 16))
    u16(UInt16(truncatingIfNeeded: value))
  }
  mutating func append(_ more: [UInt8]) { bytes += more }
}

/// A big-endian field, nil when it does not lie inside `bytes`.
func tpmField(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64? {
  guard at >= 0, width <= bytes.count, at <= bytes.count - width else { return nil }
  var value: UInt64 = 0
  for index in 0..<width { value = value << 8 | UInt64(bytes[at + index]) }
  return value
}

enum TpmCode {
  static let nvIncrement: UInt32 = 0x134, nvWrite: UInt32 = 0x137, selfTest: UInt32 = 0x143,
    startup: UInt32 = 0x144, shutdown: UInt32 = 0x145, nvRead: UInt32 = 0x14e,
    nvReadPublic: UInt32 = 0x169, getCapability: UInt32 = 0x17a, getRandom: UInt32 = 0x17b,
    pcrRead: UInt32 = 0x17e, pcrExtend: UInt32 = 0x182
  static let noSessions: UInt16 = 0x8001, sessions: UInt16 = 0x8002
  static let password: UInt32 = 0x4000_0009, platform: UInt32 = 0x4000_000c
  static let sha256: UInt16 = 0x000b
}

/// A command in parts, so a defect can be put into one of them.
struct TpmCommand {
  var tag = TpmCode.noSessions
  var code: UInt32
  var handles: [UInt32] = []
  /// The authorization area after its size; nil for a command without one.
  var authorization: [UInt8]?
  /// What the size field of the authorization area says, when not the truth.
  var authorizationSize: UInt32?
  var parameters: [UInt8] = []
  /// Added to the command size the header declares.
  var sizeSkew = 0

  var bytes: [UInt8] {
    var body = TpmWriter()
    for handle in handles { body.u32(handle) }
    if let authorization {
      body.u32(authorizationSize ?? UInt32(authorization.count))
      body.append(authorization)
    }
    body.append(parameters)
    var out = TpmWriter()
    out.u16(tag)
    out.u32(UInt32(truncatingIfNeeded: 10 + body.bytes.count + sizeSkew))
    out.u32(code)
    out.append(body.bytes)
    return out.bytes
  }

  static func session(
    _ password: [UInt8], handle: UInt32 = TpmCode.password, nonce: [UInt8] = [],
    attributes: UInt8 = 0
  ) -> [UInt8] {
    var out = TpmWriter()
    out.u32(handle)
    out.u16(UInt16(nonce.count))
    out.append(nonce)
    out.u8(attributes)
    out.u16(UInt16(password.count))
    out.append(password)
    return out.bytes
  }

  static func startup(_ type: UInt16) -> TpmCommand {
    var parameters = TpmWriter()
    parameters.u16(type)
    return TpmCommand(code: TpmCode.startup, parameters: parameters.bytes)
  }
  static func shutdown(_ type: UInt16) -> TpmCommand {
    var parameters = TpmWriter()
    parameters.u16(type)
    return TpmCommand(code: TpmCode.shutdown, parameters: parameters.bytes)
  }
  static func selfTest(_ full: UInt8) -> TpmCommand {
    TpmCommand(code: TpmCode.selfTest, parameters: [full])
  }
  /// `digests` are (algorithm, bytes) pairs.
  static func extend(
    _ pcr: UInt32, digests: [(UInt16, [UInt8])], password: [UInt8] = []
  ) -> TpmCommand {
    var parameters = TpmWriter()
    parameters.u32(UInt32(digests.count))
    for (algorithm, digest) in digests {
      parameters.u16(algorithm)
      parameters.append(digest)
    }
    return TpmCommand(
      tag: TpmCode.sessions, code: TpmCode.pcrExtend, handles: [pcr],
      authorization: session(password), parameters: parameters.bytes)
  }
  static func pcrRead(
    _ select: [UInt8], algorithm: UInt16 = TpmCode.sha256, count: UInt32 = 1
  ) -> TpmCommand {
    var parameters = TpmWriter()
    parameters.u32(count)
    if count != 0 {
      parameters.u16(algorithm)
      parameters.u8(UInt8(select.count))
      parameters.append(select)
    }
    return TpmCommand(code: TpmCode.pcrRead, parameters: parameters.bytes)
  }
  static func random(_ count: UInt16) -> TpmCommand {
    var parameters = TpmWriter()
    parameters.u16(count)
    return TpmCommand(code: TpmCode.getRandom, parameters: parameters.bytes)
  }
  static func capability(_ capability: UInt32, _ property: UInt32, _ count: UInt32) -> TpmCommand {
    var parameters = TpmWriter()
    parameters.u32(capability)
    parameters.u32(property)
    parameters.u32(count)
    return TpmCommand(code: TpmCode.getCapability, parameters: parameters.bytes)
  }
  static func nvReadPublic(_ index: UInt32) -> TpmCommand {
    TpmCommand(code: TpmCode.nvReadPublic, handles: [index])
  }
  static func nvRead(
    _ index: UInt32, authority: UInt32, password: [UInt8], size: UInt16, offset: UInt16
  ) -> TpmCommand {
    var parameters = TpmWriter()
    parameters.u16(size)
    parameters.u16(offset)
    return TpmCommand(
      tag: TpmCode.sessions, code: TpmCode.nvRead, handles: [authority, index],
      authorization: session(password), parameters: parameters.bytes)
  }
  static func nvWrite(
    _ index: UInt32, authority: UInt32, password: [UInt8], data: [UInt8], offset: UInt16
  ) -> TpmCommand {
    var parameters = TpmWriter()
    parameters.u16(UInt16(data.count))
    parameters.append(data)
    parameters.u16(offset)
    return TpmCommand(
      tag: TpmCode.sessions, code: TpmCode.nvWrite, handles: [authority, index],
      authorization: session(password), parameters: parameters.bytes)
  }
  static func nvIncrement(_ index: UInt32, authority: UInt32, password: [UInt8]) -> TpmCommand {
    TpmCommand(
      tag: TpmCode.sessions, code: TpmCode.nvIncrement, handles: [authority, index],
      authorization: session(password))
  }
}

/// A response as far as its header and framing say.
struct TpmReply {
  let code: UInt32
  /// The response parameters, without the size and the session a response
  /// to a command with sessions carries.
  let parameters: [UInt8]
  let tag: UInt16

  /// nil when the bytes are not one response: a header whose size is the
  /// length, an error of exactly the header under TPM_ST_NO_SESSIONS (Part
  /// 1 section 18.1), and under TPM_ST_SESSIONS the parameter size, the
  /// parameters and one password session's acknowledgement (empty nonce,
  /// attributes, empty HMAC).
  init?(_ bytes: [UInt8]) {
    guard bytes.count >= 10, let tag = tpmField(bytes, 0, 2),
      tpmField(bytes, 2, 4) == UInt64(bytes.count), let code = tpmField(bytes, 6, 4)
    else { return nil }
    self.tag = UInt16(tag)
    self.code = UInt32(code)
    if code != 0 {
      guard tag == 0x8001, bytes.count == 10 else { return nil }
      parameters = []
    } else if tag == 0x8001 {
      parameters = Array(bytes[10...])
    } else if tag == 0x8002 {
      guard let size = tpmField(bytes, 10, 4), bytes.count >= 19,
        size == UInt64(bytes.count - 19)
      else { return nil }
      let trailer = bytes.count - 5
      guard bytes[trailer] == 0, bytes[trailer + 1] == 0, bytes[trailer + 2] & 0xfe == 0,
        bytes[trailer + 3] == 0, bytes[trailer + 4] == 0
      else { return nil }
      parameters = Array(bytes[14..<trailer])
    } else {
      return nil
    }
  }
}
