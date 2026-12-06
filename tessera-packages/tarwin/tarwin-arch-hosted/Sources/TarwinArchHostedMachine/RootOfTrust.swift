import KCore

// The platform's root of trust (Tarwin.md section 5.2): a TPM 2.0 behind a
// locality-zero FIFO register window, as a kernel's own transport drives
// one. It is a chip beside the machine, so it belongs to the reset domain:
// a warm or cold reset restarts it (PCRs and until-restart locks go back,
// as after TPM2_Startup(CLEAR), which firmware issues before any kernel
// runs), a soft reboot does not, and its non-volatile indexes outlive all
// of them. Commands are executed as the TPM 2.0 library specification,
// part 3, describes them, with one SHA-256 PCR bank.

struct HostedTPMFault: Error {
  let code: UInt32
  init(_ code: UInt32) { self.code = code }

  static let badTag = HostedTPMFault(0x01e)
  static let commandSize = HostedTPMFault(0x142)
  static let commandCode = HostedTPMFault(0x143)
  static let authSize = HostedTPMFault(0x144)
  static let authContext = HostedTPMFault(0x145)
  static let authMissing = HostedTPMFault(0x125)
  static let authUnavailable = HostedTPMFault(0x12f)
  static let initialize = HostedTPMFault(0x100)
  static let failure = HostedTPMFault(0x101)
  static let nvRange = HostedTPMFault(0x146)
  static let nvLocked = HostedTPMFault(0x148)
  static let nvAuthorization = HostedTPMFault(0x149)
  static let nvUninitialized = HostedTPMFault(0x14a)
  static let nvSpace = HostedTPMFault(0x14b)
  static let nvDefined = HostedTPMFault(0x14c)
  static let objectMemory = HostedTPMFault(0x902)
  static let locality = HostedTPMFault(0x907)
  static let size = HostedTPMFault(0x095)
  static let attributes = HostedTPMFault(0x082)
  static let pcrChanged = HostedTPMFault(0x128)
  static let sessionMemory = HostedTPMFault(0x903)

  /// A format-one code about the `number`th handle, parameter or session.
  static func handle(_ code: UInt32, _ number: Int) -> HostedTPMFault {
    HostedTPMFault(0x080 | code | UInt32(number) << 8)
  }
  static func parameter(_ code: UInt32, _ number: Int) -> HostedTPMFault {
    HostedTPMFault(0x0c0 | code | UInt32(number) << 8)
  }
  static func session(_ code: UInt32, _ number: Int) -> HostedTPMFault {
    HostedTPMFault(0x880 | code | UInt32(number) << 8)
  }
}

/// Format-one error numbers.
private enum Code {
  static let attributes: UInt32 = 0x02
  static let hash: UInt32 = 0x03
  static let value: UInt32 = 0x04
  static let mode: UInt32 = 0x09
  static let handle: UInt32 = 0x0b
  static let authFail: UInt32 = 0x0e
  static let size: UInt32 = 0x15
  static let insufficient: UInt32 = 0x1a
  static let symmetric: UInt32 = 0x16
  static let policyFail: UInt32 = 0x1d
  static let reservedBits: UInt32 = 0x21
  static let badAuth: UInt32 = 0x22
  static let policyCommand: UInt32 = 0x24
}

private struct Reader {
  let bytes: [UInt8]
  var at: Int
  var end: Int
  var remaining: Int { end - at }

  mutating func number(_ width: Int) -> UInt64? {
    guard remaining >= width else { return nil }
    var value: UInt64 = 0
    for _ in 0..<width {
      value = value << 8 | UInt64(bytes[at])
      at += 1
    }
    return value
  }
  mutating func u8() -> UInt8? { number(1).map { UInt8($0) } }
  mutating func u16() -> UInt16? { number(2).map { UInt16($0) } }
  mutating func u32() -> UInt32? { number(4).map { UInt32($0) } }
  mutating func take(_ count: Int) -> [UInt8]? {
    guard count >= 0, remaining >= count else { return nil }
    defer { at += count }
    return Array(bytes[at..<at + count])
  }
  /// A two-byte size and that many bytes.
  mutating func sized() -> [UInt8]? {
    guard let size = u16() else { return nil }
    return take(Int(size))
  }
}

private func big(_ value: UInt64, _ width: Int) -> [UInt8] {
  (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64(width - 1 - $0))) }
}

private func sized(_ bytes: [UInt8]) -> [UInt8] { big(UInt64(bytes.count), 2) + bytes }

/// An authorization value as it is compared: without trailing zeros.
private func trimmed(_ value: [UInt8]) -> [UInt8] {
  var end = value.count
  while end > 0, value[end - 1] == 0 { end -= 1 }
  return Array(value[..<end])
}

private struct NVIndex {
  static let platformWrite: UInt32 = 1 << 0
  static let ownerWrite: UInt32 = 1 << 1
  static let authWrite: UInt32 = 1 << 2
  static let policyWrite: UInt32 = 1 << 3
  static let policyDelete: UInt32 = 1 << 10
  static let writeLocked: UInt32 = 1 << 11
  static let writeAll: UInt32 = 1 << 12
  static let writeDefine: UInt32 = 1 << 13
  static let writeUntilRestart: UInt32 = 1 << 14
  static let platformRead: UInt32 = 1 << 16
  static let ownerRead: UInt32 = 1 << 17
  static let authRead: UInt32 = 1 << 18
  static let policyRead: UInt32 = 1 << 19
  static let noDictionaryAttack: UInt32 = 1 << 25
  static let clearAtRestart: UInt32 = 1 << 27
  static let readLocked: UInt32 = 1 << 28
  static let written: UInt32 = 1 << 29
  static let platformCreate: UInt32 = 1 << 30
  static let readUntilRestart: UInt32 = 1 << 31
  static let reserved: UInt32 = 0x01f0_0300

  let handle: UInt32
  var attributes: UInt32
  let policy: [UInt8]
  let authorization: [UInt8]
  var data: [UInt8]

  var isCounter: Bool { attributes >> 4 & 0xf == 1 }
  func has(_ bit: UInt32) -> Bool { attributes & bit != 0 }

  var publicArea: [UInt8] {
    big(UInt64(handle), 4) + big(0x000b, 2) + big(UInt64(attributes), 4) + sized(policy)
      + big(UInt64(data.count), 2)
  }
  var name: [UInt8] { big(0x000b, 2) + HostedSHA256.digest(publicArea) }
}

/// One session of a command's authorization area.
private enum Authorization {
  case password([UInt8])
  case session(slot: Int, nonceCaller: [UInt8], attributes: UInt8, code: [UInt8])
}

/// An authorization session (library specification, part 1, section 19):
/// unsalted, without parameter encryption.
private struct Session {
  enum Kind { case authenticated, policy, trial }
  let kind: Kind
  var nonce: [UInt8]
  /// Empty unless the session was bound to an entity when it started.
  let key: [UInt8]
  /// The name and authorization of the entity an authenticated session is
  /// bound to: its authorization is in `key` and is not asked for again.
  let bound: (name: [UInt8], authorization: [UInt8])?
  // What a policy session has been shown.
  var policy = [UInt8](repeating: 0, count: 32)
  /// The PCR update count the PCR assertion was true at.
  var pcrUpdates: UInt32?
  var commandCode: UInt32?
  var needsAuthorization = false
  var needsPassword = false
  var written: Bool?

  mutating func restartPolicy() {
    policy = [UInt8](repeating: 0, count: 32)
    pcrUpdates = nil
    commandCode = nil
    needsAuthorization = false
    needsPassword = false
    written = nil
  }
}

/// What a session authorized, kept for the response's code.
private struct Grant {
  let handle: UInt32
  let includesAuthorization: Bool
  let authorization: [UInt8]
  /// The session carried a password where its code goes; the answer then
  /// carries no code.
  var byPassword = false
}

private struct HashSequence {
  let authorization: [UInt8]
  /// An event sequence has no algorithm of its own: it is hashed in every
  /// bank and can only end in a PCR.
  let isEvent: Bool
  var hash = HostedSHA256()
  /// Whether a hierarchy may vouch for the message; nil until its first block.
  var vouchable: Bool?
}

/// A TPM 2.0 at locality zero. The registers are the TCG PC Client FIFO
/// interface: `access` at 0x00, `status` and burst count at 0x18, the data
/// FIFO at 0x24, the interface capability at 0x14 and the identifiers at
/// 0xf00 and 0xf04. Map it with `HostedMachine.mapDeviceMemory` or call
/// `load` and `store` as a bus does. A command runs when GO is written
/// and its response can be read at once. Every access is serialized; a
/// kernel still has to hold the device across one command, as on hardware.
///
/// Implemented: Startup (answered as already started), GetRandom,
/// PCR_Extend, PCR_Read, HashSequenceStart, SequenceUpdate,
/// SequenceComplete, EventSequenceComplete, FlushContext, NV_DefineSpace,
/// NV_UndefineSpace, NV_ReadPublic, NV_Read, NV_Write, NV_Increment,
/// NV_WriteLock, NV_ReadLock, HierarchyChangeAuth, StartAuthSession,
/// PolicyPCR, PolicyOR, PolicyCommandCode, PolicyAuthValue, PolicyPassword,
/// PolicyNvWritten, PolicyGetDigest and PolicyRestart. A command is
/// authorized by a password, by an authenticated (HMAC) session, bound or
/// not, or, for an index that has a policy, by a policy session. Sealed
/// storage is an index read under a policy of PCR values. Any other
/// command is answered TPM_RC_COMMAND_CODE.
public final class HostedTPM: HostedDeviceRegisters, @unchecked Sendable {
  /// The bytes of register space the device decodes.
  public static let registerBytes: UInt64 = 0x1000
  /// The largest command or response.
  public static let bufferBytes = 4096
  static let pcrCount = 24
  static let sequenceSlots = 3
  static let sessionSlots = 3
  static let maximumIndexBytes = 2048
  static let maximumDigestBuffer = 1024
  /// What the non-volatile memory holds, in data bytes and per-index
  /// overhead together.
  static let nonVolatileBytes = 64 * 1024
  static let indexOverheadBytes = 96

  private enum Phase { case idle, ready, reception, completion }

  private let monitor = HostMonitor()
  // The bus.
  private var active = false
  private var phase = Phase.idle
  private var command: [UInt8] = []
  private var response: [UInt8] = []
  private var readAt = 0
  // The TPM.
  private var pcrs: [[UInt8]] = []
  private var pcrUpdates: UInt32 = 0
  private var indexes: [UInt32: NVIndex] = [:]
  private var nonVolatileUsed = 0
  private var sequences = [HashSequence?](repeating: nil, count: HostedTPM.sequenceSlots)
  private var platformAuthorization: [UInt8] = []
  private var ownerAuthorization: [UInt8] = []
  private var proofs: [UInt32: [UInt8]] = [:]
  private var sessions = [Session?](repeating: nil, count: HostedTPM.sessionSlots)
  // The command being run, for the sessions that sign it.
  private var runningCode: UInt32 = 0
  private var runningHandles: [UInt32] = []
  private var runningParameters: [UInt8] = []
  private var grants: [Grant?] = []

  init() {
    restart()
  }

  /// The platform reset: what the chip is after its reset line and the
  /// TPM2_Startup(CLEAR) firmware follows it with.
  func platformReset() {
    monitor.lock()
    restart()
    monitor.unlock()
  }

  private func restart() {
    active = false
    phase = .idle
    command = []
    response = []
    readAt = 0
    pcrs = (0..<Self.pcrCount).map {
      [UInt8](repeating: (17...22).contains($0) ? 0xff : 0, count: 32)
    }
    pcrUpdates = 0
    sequences = [HashSequence?](repeating: nil, count: Self.sequenceSlots)
    sessions = [Session?](repeating: nil, count: Self.sessionSlots)
    platformAuthorization = []
    for (handle, var index) in indexes {
      if index.has(NVIndex.writeUntilRestart) { index.attributes &= ~NVIndex.writeLocked }
      if index.has(NVIndex.readUntilRestart) { index.attributes &= ~NVIndex.readLocked }
      if index.has(NVIndex.clearAtRestart) {
        index.attributes &= ~NVIndex.written
        index.data = [UInt8](repeating: 0, count: index.data.count)
      }
      indexes[handle] = index
    }
  }

  // MARK: Registers

  private var expectsData: Bool {
    guard command.count >= 6 else { return true }
    let declared = command[2..<6].reduce(0) { $0 << 8 | Int($1) }
    return command.count < max(10, min(declared, Self.bufferBytes))
  }

  private var status: UInt32 {
    guard active else { return .max }
    var value: UInt32 = 0x80
    var burst = 0
    switch phase {
    case .idle: break
    case .ready:
      value |= 0x40
      burst = Self.bufferBytes
    case .reception:
      if expectsData { value |= 0x08 }
      burst = Self.bufferBytes - command.count
    case .completion:
      if readAt < response.count { value |= 0x10 }
      burst = response.count - readAt
    }
    return value | UInt32(min(burst, 0xffff)) << 8
  }

  private func register(_ base: UInt64) -> UInt32 {
    switch base {
    case 0x00: return active ? 0xa0 : 0x80
    case 0x08, 0x0c, 0x10: return 0  // No interrupts.
    case 0x14: return 0x3000_0000  // The TPM 2.0 FIFO interface.
    case 0x18: return status
    case 0xf00: return 0x0001_544b
    case 0xf04: return 1
    default: return .max
    }
  }

  public func load(offset: UInt64, width: Int) -> UInt64 {
    monitor.lock()
    defer { monitor.unlock() }
    let mask = width >= 8 ? UInt64.max : UInt64(1) << UInt64(8 * width) - 1
    guard offset < Self.registerBytes else { return mask }
    if offset == 0x24 {
      var value: UInt64 = 0
      for i in 0..<width {
        var byte: UInt8 = 0xff
        if active, phase == .completion, readAt < response.count {
          byte = response[readAt]
          readAt += 1
        }
        value |= UInt64(byte) << UInt64(8 * i)
      }
      return value
    }
    let base = offset & ~3
    var value = UInt64(register(base)) >> (8 * (offset - base))
    if width == 8 { value |= UInt64(register(base + 4)) << 32 }
    return value & mask
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    monitor.lock()
    defer { monitor.unlock() }
    switch offset {
    case 0x00:
      if value & 0x20 != 0 {
        // The locality is given up; a command in flight is abandoned.
        active = false
        phase = .idle
        command = []
        response = []
        readAt = 0
      } else if value & 0x02 != 0 {
        active = true
      }
    case 0x18:
      guard active else { return }
      if value & 0x40 != 0 {
        phase = .ready
        command = []
        response = []
        readAt = 0
      } else if value & 0x20 != 0 {
        guard phase == .reception, !expectsData else { return }
        response = execute(command)
        command = []
        readAt = 0
        phase = .completion
      } else if value & 0x02 != 0, phase == .completion {
        readAt = 0
      }
    case 0x24:
      guard active, phase == .ready || phase == .reception else { return }
      for i in 0..<width {
        phase = .reception
        guard expectsData else { return }
        command.append(UInt8(truncatingIfNeeded: value >> UInt64(8 * i)))
      }
    default: break
    }
  }

  // MARK: Commands

  private static let handleCounts: [UInt32: (handles: Int, authorized: Int)] = [
    0x144: (0, 0), 0x17b: (0, 0), 0x182: (1, 1), 0x17e: (0, 0), 0x186: (0, 0),
    0x15c: (1, 1), 0x13e: (1, 1), 0x185: (2, 2), 0x165: (0, 0), 0x12a: (1, 1),
    0x169: (1, 0), 0x14e: (2, 1), 0x137: (2, 1), 0x134: (2, 1), 0x138: (2, 1),
    0x129: (1, 1), 0x122: (2, 1), 0x14f: (2, 1), 0x176: (2, 0), 0x17f: (1, 0),
    0x171: (1, 0), 0x16c: (1, 0), 0x16b: (1, 0), 0x18c: (1, 0), 0x18f: (1, 0),
    0x189: (1, 0), 0x180: (1, 0),
  ]

  private func execute(_ bytes: [UInt8]) -> [UInt8] {
    do {
      return try run(bytes)
    } catch {
      return big(0x8001, 2) + big(10, 4) + big(UInt64(error.code), 4)
    }
  }

  private func run(_ bytes: [UInt8]) throws(HostedTPMFault) -> [UInt8] {
    var reader = Reader(bytes: bytes, at: 0, end: bytes.count)
    guard let tag = reader.u16(), tag == 0x8001 || tag == 0x8002 else { throw .badTag }
    guard let size = reader.u32(), Int(size) == bytes.count, let code = reader.u32() else {
      throw .commandSize
    }
    guard let shape = Self.handleCounts[code] else { throw .commandCode }
    var handles: [UInt32] = []
    for _ in 0..<shape.handles {
      guard let handle = reader.u32() else { throw .commandSize }
      handles.append(handle)
    }
    var authorizations: [Authorization] = []
    if tag == 0x8002 {
      guard let area = reader.u32(), area >= 9, Int(area) <= reader.remaining else {
        throw .authSize
      }
      var given = Reader(bytes: bytes, at: reader.at, end: reader.at + Int(area))
      reader.at += Int(area)
      while given.remaining > 0 {
        guard let handle = given.u32(), let nonce = given.sized(), let attributes = given.u8(),
          let secret = given.sized()
        else { throw .authSize }
        let number = authorizations.count + 1
        if handle == 0x4000_0009 {
          // A password authorizes a handle; one beyond the handles has none.
          guard number <= shape.authorized else { throw .session(Code.handle, number) }
          authorizations.append(.password(secret))
          continue
        }
        let slot = Int(handle & 0x00ff_ffff)
        guard handle >> 24 == 0x02 || handle >> 24 == 0x03 else {
          throw .session(Code.value, number)
        }
        guard slot < Self.sessionSlots, let session = sessions[slot],
          (session.kind == .authenticated) == (handle >> 24 == 0x02)
        else { throw HostedTPMFault(0x918 + UInt32(number - 1)) }
        guard nonce.count <= 64, secret.count <= 64 else { throw .session(Code.size, number) }
        guard attributes & 0x18 == 0 else { throw .session(Code.reservedBits, number) }
        // A session is used once in a command.
        for case .session(slot, _, _, _) in authorizations { throw .session(Code.handle, number) }
        // Sessions only authorize here: no audit digest is kept and no
        // session has a cipher for a parameter, and a trial session
        // authorizes nothing.
        guard number <= shape.authorized, attributes & 0xe6 == 0, session.kind != .trial else {
          throw .session(Code.attributes, number)
        }
        authorizations.append(
          .session(slot: slot, nonceCaller: nonce, attributes: attributes, code: secret))
      }
    }
    guard authorizations.count == shape.authorized else { throw .authMissing }
    var parameters = Reader(bytes: bytes, at: reader.at, end: bytes.count)
    runningCode = code
    runningHandles = handles
    runningParameters = Array(bytes[reader.at...])
    grants = [Grant?](repeating: nil, count: authorizations.count)
    let body = try perform(code, handles: handles, authorizations, &parameters)
    var reply = big(UInt64(tag), 2) + big(0, 4) + big(0, 4) + body.handles
    if tag == 0x8002 { reply += big(UInt64(body.parameters.count), 4) }
    reply += body.parameters
    var closing: [(slot: Int, nonce: [UInt8]?)] = []
    for (number, authorization) in authorizations.enumerated() {
      guard case .session(let slot, let nonceCaller, let attributes, let code) = authorization,
        let session = sessions[slot]
      else {
        reply += [0, 0, 1, 0, 0]
        continue
      }
      var nonce = [UInt8](repeating: 0, count: session.nonce.count)
      guard nonce.withUnsafeMutableBytes({ hostedFillEntropy($0) }) else { throw .failure }
      var key = session.key
      if let grant = grants[number], grant.includesAuthorization {
        // A hierarchy whose authorization the command changed signs with
        // the new one.
        switch grant.handle {
        case 0x4000_000c: key += platformAuthorization
        case 0x4000_0001: key += ownerAuthorization
        default: key += grant.authorization
        }
      }
      var signature: [UInt8] = []
      if !(key.isEmpty && code.isEmpty), grants[number]?.byPassword != true {
        let answered = HostedSHA256.digest(big(0, 4) + big(UInt64(runningCode), 4) + body.parameters)
        signature = HostedSHA256.authenticationCode(
          key: key, message: answered + nonce + nonceCaller + [attributes])
      }
      reply += sized(nonce) + [attributes] + sized(signature)
      closing.append((slot, attributes & 1 != 0 ? nonce : nil))
    }
    guard reply.count <= Self.bufferBytes else { throw .failure }
    // The command succeeded: a session not continued is over, and a policy
    // session has been spent and has to be satisfied again.
    for (slot, nonce) in closing {
      guard let nonce else {
        sessions[slot] = nil
        continue
      }
      sessions[slot]?.nonce = nonce
      if sessions[slot]?.kind == .policy { sessions[slot]?.restartPolicy() }
    }
    reply.replaceSubrange(2..<6, with: big(UInt64(reply.count), 4))
    return reply
  }

  /// The name the command's hash and a bound session know an entity by.
  private func name(of handle: UInt32) -> [UInt8] {
    switch handle >> 24 {
    case 0x01: return indexes[handle]?.name ?? big(UInt64(handle), 4)
    case 0x80: return []  // A sequence object has no name.
    default: return big(UInt64(handle), 4)
    }
  }

  /// Checks an authenticated session's code over the command against
  /// `key`, which is the session's own and, unless the session is bound to
  /// the entity, the entity's authorization.
  private func verify(
    _ authorizations: [Authorization], _ number: Int, handle: UInt32, value: [UInt8],
    includesAuthorization: Bool, dictionaryAttackExempt: Bool
  ) throws(HostedTPMFault) {
    guard case .session(let slot, let nonceCaller, let attributes, let code) = authorizations[number],
      let session = sessions[slot]
    else { throw .failure }
    let key = session.key + (includesAuthorization ? trimmed(value) : [])
    if !(key.isEmpty && code.isEmpty) {
      var hash = HostedSHA256()
      hash.update(big(UInt64(runningCode), 4))
      for handle in runningHandles { hash.update(name(of: handle)) }
      hash.update(runningParameters)
      let expected = HostedSHA256.authenticationCode(
        key: key, message: hash.digest() + nonceCaller + session.nonce + [attributes])
      var difference: UInt8 = code.count == expected.count ? 0 : 1
      for (a, b) in zip(code, expected) { difference |= a ^ b }
      guard difference == 0 else {
        throw .session(dictionaryAttackExempt ? Code.badAuth : Code.authFail, number + 1)
      }
    }
    grants[number] = Grant(
      handle: handle, includesAuthorization: includesAuthorization, authorization: trimmed(value))
  }

  /// The authorization of `handle`, whose value is `value`, by the
  /// `session`th session: a password, or an authenticated session's code.
  private func authorize(
    _ authorizations: [Authorization], _ session: Int, handle: UInt32, against value: [UInt8],
    dictionaryAttackExempt: Bool
  ) throws(HostedTPMFault) {
    switch authorizations[session] {
    case .password(let password):
      guard trimmed(password) == trimmed(value) else {
        throw .session(dictionaryAttackExempt ? Code.badAuth : Code.authFail, session + 1)
      }
    case .session(let slot, _, _, _):
      // Only an index has a policy a policy session could satisfy.
      guard let held = sessions[slot], held.kind == .authenticated else { throw .authUnavailable }
      var includes = true
      if let bound = held.bound, bound.name == name(of: handle), bound.authorization == trimmed(value) {
        includes = false
      }
      try verify(
        authorizations, session, handle: handle, value: value, includesAuthorization: includes,
        dictionaryAttackExempt: dictionaryAttackExempt)
    }
  }

  /// Whether the `session`th session is a policy session.
  private func policySession(_ authorizations: [Authorization], _ session: Int) -> Int? {
    guard case .session(let slot, _, _, _) = authorizations[session],
      sessions[slot]?.kind == .policy
    else { return nil }
    return slot
  }

  /// The policy session a policy command names in its first handle.
  private func policySlot(_ handle: UInt32) throws(HostedTPMFault) -> Int {
    guard handle >> 24 == 0x03 else { throw .handle(Code.value, 1) }
    let slot = Int(handle & 0x00ff_ffff)
    guard slot < Self.sessionSlots, let session = sessions[slot], session.kind != .authenticated
    else { throw HostedTPMFault(0x910) }
    return slot
  }

  /// A selection of PCRs as a command gives it, and the digest of what
  /// the selected PCRs hold.
  private func selectedPCRs(
    _ parameters: inout Reader, number: Int
  ) throws(HostedTPMFault) -> (selection: [UInt8], digest: [UInt8]) {
    guard let count = parameters.u32() else { throw .parameter(Code.insufficient, number) }
    guard count <= 1 else { throw .parameter(Code.size, number) }
    var selection = big(UInt64(count), 4)
    var values: [UInt8] = []
    if count == 1 {
      guard let algorithm = parameters.u16(), let select = parameters.u8() else {
        throw .parameter(Code.insufficient, number)
      }
      guard algorithm == 0x000b else { throw .parameter(Code.hash, number) }
      guard select == 3 else { throw .parameter(Code.value, number) }
      guard let asked = parameters.take(3) else { throw .parameter(Code.insufficient, number) }
      for pcr in 0..<Self.pcrCount where asked[pcr / 8] >> UInt8(pcr % 8) & 1 != 0 {
        values += pcrs[pcr]
      }
      selection += big(0x000b, 2) + [3] + asked
    }
    return (selection, HostedSHA256.digest(values))
  }

  private func finished(_ reader: Reader) throws(HostedTPMFault) {
    guard reader.remaining == 0 else { throw .size }
  }

  /// A PCR handle for a command that extends: nil for TPM_RH_NULL, which
  /// such a command accepts and does nothing with.
  private func extendable(
    _ handle: UInt32, number: Int, _ passwords: [Authorization], session: Int
  ) throws(HostedTPMFault) -> Int? {
    guard handle == 0x4000_0007 || handle < UInt32(Self.pcrCount) else {
      throw .handle(Code.value, number)
    }
    try authorize(passwords, session, handle: handle, against: [], dictionaryAttackExempt: true)
    return handle == 0x4000_0007 ? nil : Int(handle)
  }

  private func extend(_ pcr: Int, with digest: [UInt8]) throws(HostedTPMFault) {
    // PCRs 17 to 22 belong to the dynamic launch and higher localities.
    guard !(17...22).contains(pcr) else { throw .locality }
    pcrs[pcr] = HostedSHA256.digest(pcrs[pcr] + digest)
    pcrUpdates &+= 1
  }

  private func sequenceSlot(_ handle: UInt32, number: Int) throws(HostedTPMFault) -> Int {
    guard handle >> 24 == 0x80 else { throw .handle(Code.value, number) }
    let slot = Int(handle & 0x00ff_ffff)
    guard slot < Self.sequenceSlots, sequences[slot] != nil else {
      throw HostedTPMFault(0x910 + UInt32(number - 1))
    }
    return slot
  }

  /// The index a command names in its second handle, with the first handle
  /// authorized to read or to write it.
  private func authorizedIndex(
    _ handles: [UInt32], _ passwords: [Authorization], write: Bool
  ) throws(HostedTPMFault) -> NVIndex {
    // Handles are looked up in the order the command gives them.
    switch handles[0] {
    case 0x4000_000c, 0x4000_0001: break
    default:
      guard handles[0] >> 24 == 0x01 else { throw .handle(Code.value, 1) }
      guard indexes[handles[0]] != nil else { throw .handle(Code.handle, 1) }
    }
    guard handles[1] >> 24 == 0x01 else { throw .handle(Code.value, 2) }
    guard let index = indexes[handles[1]] else { throw .handle(Code.handle, 2) }
    switch handles[0] {
    case 0x4000_000c:
      try authorize(
        passwords, 0, handle: handles[0], against: platformAuthorization,
        dictionaryAttackExempt: true)
      guard index.has(write ? NVIndex.platformWrite : NVIndex.platformRead) else {
        throw .nvAuthorization
      }
    case 0x4000_0001:
      try authorize(
        passwords, 0, handle: handles[0], against: ownerAuthorization,
        dictionaryAttackExempt: false)
      guard index.has(write ? NVIndex.ownerWrite : NVIndex.ownerRead) else {
        throw .nvAuthorization
      }
    case index.handle:
      let exempt = index.has(NVIndex.noDictionaryAttack)
      if let slot = policySession(passwords, 0), let session = sessions[slot] {
        // The index's policy: what the session was shown must be exactly
        // what the index was defined to ask for, and still be true.
        guard index.has(write ? NVIndex.policyWrite : NVIndex.policyRead) else {
          throw .authUnavailable
        }
        if let updates = session.pcrUpdates, updates != pcrUpdates { throw .pcrChanged }
        guard !index.policy.isEmpty, session.policy == index.policy else {
          throw .session(Code.policyFail, 1)
        }
        if let code = session.commandCode, code != runningCode {
          throw .session(Code.policyCommand, 1)
        }
        if let written = session.written, written != index.has(NVIndex.written) {
          throw .session(Code.policyFail, 1)
        }
        if session.needsPassword {
          guard case .session(_, _, _, let password) = passwords[0],
            trimmed(password) == index.authorization
          else { throw .session(exempt ? Code.badAuth : Code.authFail, 1) }
          grants[0] = Grant(
            handle: index.handle, includesAuthorization: false, authorization: [],
            byPassword: true)
        } else {
          try verify(
            passwords, 0, handle: index.handle, value: index.authorization,
            includesAuthorization: session.needsAuthorization, dictionaryAttackExempt: exempt)
        }
        break
      }
      guard index.has(write ? NVIndex.authWrite : NVIndex.authRead) else {
        throw .authUnavailable
      }
      try authorize(
        passwords, 0, handle: index.handle, against: index.authorization,
        dictionaryAttackExempt: exempt)
    default:
      throw .nvAuthorization
    }
    if write {
      guard !index.has(NVIndex.writeLocked) else { throw .nvLocked }
    } else {
      guard !index.has(NVIndex.readLocked) else { throw .nvLocked }
      guard index.has(NVIndex.written) else { throw .nvUninitialized }
    }
    return index
  }

  private func perform(
    _ code: UInt32, handles: [UInt32], _ passwords: [Authorization], _ parameters: inout Reader
  ) throws(HostedTPMFault) -> (handles: [UInt8], parameters: [UInt8]) {
    switch code {
    case 0x144:  // Startup: firmware started the TPM before the kernel ran.
      throw .initialize

    case 0x17b:  // GetRandom
      guard let requested = parameters.u16() else { throw .parameter(Code.insufficient, 1) }
      try finished(parameters)
      var random = [UInt8](repeating: 0, count: min(Int(requested), 32))
      guard random.withUnsafeMutableBytes({ hostedFillEntropy($0) }) else { throw .failure }
      return ([], sized(random))

    case 0x182:  // PCR_Extend
      let pcr = try extendable(handles[0], number: 1, passwords, session: 0)
      guard let count = parameters.u32() else { throw .parameter(Code.insufficient, 1) }
      guard count <= 1 else { throw .parameter(Code.size, 1) }
      var digest: [UInt8]?
      if count == 1 {
        guard let algorithm = parameters.u16() else { throw .parameter(Code.insufficient, 1) }
        guard algorithm == 0x000b else { throw .parameter(Code.hash, 1) }
        guard let bytes = parameters.take(32) else { throw .parameter(Code.insufficient, 1) }
        digest = bytes
      }
      try finished(parameters)
      if let pcr, let digest { try extend(pcr, with: digest) }
      return ([], [])

    case 0x17e:  // PCR_Read
      guard let count = parameters.u32() else { throw .parameter(Code.insufficient, 1) }
      guard count <= 1 else { throw .parameter(Code.size, 1) }
      var selection = big(UInt64(count), 4)
      var digests: [UInt8] = []
      var returned = 0
      if count == 1 {
        guard let algorithm = parameters.u16(), let select = parameters.u8() else {
          throw .parameter(Code.insufficient, 1)
        }
        guard algorithm == 0x000b else { throw .parameter(Code.hash, 1) }
        guard select == 3 else { throw .parameter(Code.value, 1) }
        guard let asked = parameters.take(3) else { throw .parameter(Code.insufficient, 1) }
        // One reply holds eight digests; the selection says which.
        var given = [UInt8](repeating: 0, count: 3)
        for pcr in 0..<Self.pcrCount where asked[pcr / 8] >> UInt8(pcr % 8) & 1 != 0 {
          guard returned < 8 else { break }
          given[pcr / 8] |= 1 << UInt8(pcr % 8)
          digests += big(0x000b, 2) + pcrs[pcr]
          returned += 1
        }
        selection += big(0x000b, 2) + [3] + given
      }
      try finished(parameters)
      return ([], big(UInt64(pcrUpdates), 4) + selection + big(UInt64(returned), 4) + digests)

    case 0x186:  // HashSequenceStart
      guard let authorization = parameters.sized() else { throw .parameter(Code.insufficient, 1) }
      guard authorization.count <= 32 else { throw .parameter(Code.size, 1) }
      guard let algorithm = parameters.u16() else { throw .parameter(Code.insufficient, 2) }
      guard algorithm == 0x000b || algorithm == 0x0010 else { throw .parameter(Code.hash, 2) }
      try finished(parameters)
      guard let slot = sequences.firstIndex(where: { $0 == nil }) else { throw .objectMemory }
      sequences[slot] = HashSequence(authorization: authorization, isEvent: algorithm == 0x0010)
      return (big(0x8000_0000 | UInt64(slot), 4), [])

    case 0x15c, 0x13e, 0x185:  // SequenceUpdate, SequenceComplete, EventSequenceComplete
      let event = code == 0x185
      let slot = try sequenceSlot(handles[event ? 1 : 0], number: event ? 2 : 1)
      var sequence = sequences[slot]!
      var pcr: Int?
      if event { pcr = try extendable(handles[0], number: 1, passwords, session: 0) }
      try authorize(
        passwords, event ? 1 : 0, handle: handles[event ? 1 : 0], against: sequence.authorization,
        dictionaryAttackExempt: true)
      guard let data = parameters.sized() else { throw .parameter(Code.insufficient, 1) }
      guard data.count <= Self.maximumDigestBuffer else { throw .parameter(Code.size, 1) }
      var hierarchy: UInt32 = 0
      if code == 0x13e {
        guard let named = parameters.u32() else { throw .parameter(Code.insufficient, 2) }
        guard [0x4000_0001, 0x4000_0007, 0x4000_000b, 0x4000_000c].contains(named) else {
          throw .parameter(Code.value, 2)
        }
        hierarchy = named
      }
      try finished(parameters)
      if event {
        guard sequence.isEvent else { throw .handle(Code.mode, 2) }
        if let pcr, (17...22).contains(pcr) { throw .locality }
      } else if code == 0x13e {
        guard !sequence.isEvent else { throw .handle(Code.mode, 1) }
      }
      if sequence.vouchable == nil {
        // The first block decides: one too short to tell from the start of
        // an attestation is taken for one.
        sequence.vouchable = data.count >= 4 && Array(data.prefix(4)) != [0xff, 0x54, 0x43, 0x47]
      }
      sequence.hash.update(data)
      if code == 0x15c {
        sequences[slot] = sequence
        return ([], [])
      }
      sequences[slot] = nil
      let digest = sequence.hash.digest()
      if event {
        if let pcr { try extend(pcr, with: digest) }
        return ([], big(1, 4) + big(0x000b, 2) + digest)
      }
      // The ticket says the TPM hashed a message that does not begin as
      // its own attestations do; no hierarchy vouches for one that does.
      var ticket = big(0x8024, 2) + big(0x4000_0007, 4) + sized([])
      if hierarchy != 0x4000_0007, sequence.vouchable == true {
        if proofs[hierarchy] == nil {
          var proof = [UInt8](repeating: 0, count: 32)
          guard proof.withUnsafeMutableBytes({ hostedFillEntropy($0) }) else { throw .failure }
          proofs[hierarchy] = proof
        }
        let code = HostedSHA256.authenticationCode(
          key: proofs[hierarchy]!, message: big(0x8024, 2) + digest)
        ticket = big(0x8024, 2) + big(UInt64(hierarchy), 4) + sized(code)
      }
      return ([], sized(digest) + ticket)

    case 0x165:  // FlushContext
      guard let handle = parameters.u32() else { throw .parameter(Code.insufficient, 1) }
      try finished(parameters)
      let slot = Int(handle & 0x00ff_ffff)
      if handle >> 24 == 0x02 || handle >> 24 == 0x03 {
        guard slot < Self.sessionSlots, let session = sessions[slot],
          (session.kind == .authenticated) == (handle >> 24 == 0x02)
        else { throw .parameter(Code.handle, 1) }
        sessions[slot] = nil
        return ([], [])
      }
      guard handle >> 24 == 0x80, slot < Self.sequenceSlots, sequences[slot] != nil else {
        throw .parameter(Code.handle, 1)
      }
      sequences[slot] = nil
      return ([], [])

    case 0x129:  // HierarchyChangeAuth
      guard handles[0] == 0x4000_000c || handles[0] == 0x4000_0001 else {
        throw .handle(Code.value, 1)
      }
      let platform = handles[0] == 0x4000_000c
      try authorize(
        passwords, 0, handle: handles[0],
        against: platform ? platformAuthorization : ownerAuthorization,
        dictionaryAttackExempt: platform)
      guard let value = parameters.sized() else { throw .parameter(Code.insufficient, 1) }
      guard value.count <= 32 else { throw .parameter(Code.size, 1) }
      try finished(parameters)
      if platform { platformAuthorization = trimmed(value) } else { ownerAuthorization = trimmed(value) }
      return ([], [])

    case 0x12a:  // NV_DefineSpace
      guard handles[0] == 0x4000_000c || handles[0] == 0x4000_0001 else {
        throw .handle(Code.value, 1)
      }
      let platform = handles[0] == 0x4000_000c
      try authorize(
        passwords, 0, handle: handles[0],
        against: platform ? platformAuthorization : ownerAuthorization,
        dictionaryAttackExempt: platform)
      guard let authorization = parameters.sized() else { throw .parameter(Code.insufficient, 1) }
      guard authorization.count <= 32 else { throw .parameter(Code.size, 1) }
      guard let area = parameters.u16(), Int(area) <= parameters.remaining else {
        throw .parameter(Code.insufficient, 2)
      }
      var described = Reader(bytes: parameters.bytes, at: parameters.at, end: parameters.at + Int(area))
      parameters.at += Int(area)
      guard let handle = described.u32() else { throw .parameter(Code.insufficient, 2) }
      guard handle >> 24 == 0x01 else { throw .parameter(Code.value, 2) }
      guard let algorithm = described.u16() else { throw .parameter(Code.insufficient, 2) }
      guard algorithm == 0x000b else { throw .parameter(Code.hash, 2) }
      guard let attributes = described.u32() else { throw .parameter(Code.insufficient, 2) }
      guard attributes & NVIndex.reserved == 0 else { throw .parameter(Code.reservedBits, 2) }
      guard let policy = described.sized(), let dataSize = described.u16() else {
        throw .parameter(Code.insufficient, 2)
      }
      guard described.remaining == 0, policy.isEmpty || policy.count == 32 else {
        throw .parameter(Code.size, 2)
      }
      try finished(parameters)
      let kind = attributes >> 4 & 0xf
      let writers =
        NVIndex.platformWrite | NVIndex.ownerWrite | NVIndex.authWrite | NVIndex.policyWrite
      let readers = NVIndex.platformRead | NVIndex.ownerRead | NVIndex.authRead | NVIndex.policyRead
      // Ordinary indexes and counters; bit fields, extend and PIN indexes
      // are not built into this TPM.
      guard kind <= 1, attributes & (NVIndex.written | NVIndex.writeLocked | NVIndex.readLocked) == 0,
        attributes & writers != 0, attributes & readers != 0,
        platform || attributes & NVIndex.policyDelete == 0,
        kind == 0 || attributes & NVIndex.clearAtRestart == 0
      else { throw .parameter(Code.attributes, 2) }
      // The hierarchy that creates an index is the one it says created it.
      guard (attributes & NVIndex.platformCreate != 0) == platform else {
        throw .handle(Code.attributes, 1)
      }
      guard kind == 1 ? dataSize == 8 : Int(dataSize) <= Self.maximumIndexBytes else {
        throw .parameter(Code.size, 2)
      }
      guard indexes[handle] == nil else { throw .nvDefined }
      let cost = Self.indexOverheadBytes + Int(dataSize)
      guard cost <= Self.nonVolatileBytes - nonVolatileUsed else { throw .nvSpace }
      nonVolatileUsed += cost
      indexes[handle] = NVIndex(
        handle: handle, attributes: attributes, policy: policy,
        authorization: trimmed(authorization), data: [UInt8](repeating: 0, count: Int(dataSize)))
      return ([], [])

    case 0x169:  // NV_ReadPublic
      guard handles[0] >> 24 == 0x01 else { throw .handle(Code.value, 1) }
      guard let index = indexes[handles[0]] else { throw .handle(Code.handle, 1) }
      try finished(parameters)
      return ([], sized(index.publicArea) + sized(index.name))

    case 0x14e:  // NV_Read
      let index = try authorizedIndex(handles, passwords, write: false)
      guard let size = parameters.u16() else { throw .parameter(Code.insufficient, 1) }
      guard let offset = parameters.u16() else { throw .parameter(Code.insufficient, 2) }
      try finished(parameters)
      guard Int(size) <= Self.maximumDigestBuffer else { throw .parameter(Code.value, 1) }
      guard Int(offset) + Int(size) <= index.data.count else { throw .nvRange }
      return ([], sized(Array(index.data[Int(offset)..<Int(offset) + Int(size)])))

    case 0x137:  // NV_Write
      var index = try authorizedIndex(handles, passwords, write: true)
      guard let data = parameters.sized() else { throw .parameter(Code.insufficient, 1) }
      guard let offset = parameters.u16() else { throw .parameter(Code.insufficient, 2) }
      try finished(parameters)
      guard !index.isCounter else { throw .attributes }
      guard Int(offset) + data.count <= index.data.count,
        !index.has(NVIndex.writeAll) || data.count == index.data.count
      else { throw .nvRange }
      index.data.replaceSubrange(Int(offset)..<Int(offset) + data.count, with: data)
      index.attributes |= NVIndex.written
      indexes[index.handle] = index
      return ([], [])

    case 0x134:  // NV_Increment
      var index = try authorizedIndex(handles, passwords, write: true)
      try finished(parameters)
      guard index.isCounter else { throw .handle(Code.attributes, 2) }
      let count = index.data.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
      index.data = big(count &+ 1, 8)
      index.attributes |= NVIndex.written
      indexes[index.handle] = index
      return ([], [])

    case 0x138:  // NV_WriteLock
      var index: NVIndex
      do {
        index = try authorizedIndex(handles, passwords, write: true)
      } catch {
        // Locking a locked index changes nothing and is not an error.
        guard error.code == HostedTPMFault.nvLocked.code else { throw error }
        try finished(parameters)
        return ([], [])
      }
      try finished(parameters)
      guard index.has(NVIndex.writeDefine) || index.has(NVIndex.writeUntilRestart) else {
        throw .handle(Code.attributes, 2)
      }
      index.attributes |= NVIndex.writeLocked
      indexes[index.handle] = index
      return ([], [])

    case 0x14f:  // NV_ReadLock
      var index: NVIndex
      do {
        index = try authorizedIndex(handles, passwords, write: false)
      } catch {
        // Locking a locked index changes nothing, and an index never
        // written can be locked.
        guard error.code == HostedTPMFault.nvLocked.code
          || error.code == HostedTPMFault.nvUninitialized.code, let named = indexes[handles[1]]
        else { throw error }
        index = named
      }
      try finished(parameters)
      guard index.has(NVIndex.readUntilRestart) else { throw .handle(Code.attributes, 2) }
      index.attributes |= NVIndex.readLocked
      indexes[index.handle] = index
      return ([], [])

    case 0x122:  // NV_UndefineSpace
      guard handles[0] == 0x4000_000c || handles[0] == 0x4000_0001 else {
        throw .handle(Code.value, 1)
      }
      guard handles[1] >> 24 == 0x01 else { throw .handle(Code.value, 2) }
      guard let index = indexes[handles[1]] else { throw .handle(Code.handle, 2) }
      let platform = handles[0] == 0x4000_000c
      try authorize(
        passwords, 0, handle: handles[0],
        against: platform ? platformAuthorization : ownerAuthorization,
        dictionaryAttackExempt: platform)
      try finished(parameters)
      // An index deleted only under its policy needs the command this TPM
      // does not have; the owner cannot delete what the platform made.
      guard !index.has(NVIndex.policyDelete) else { throw .handle(Code.attributes, 2) }
      guard platform || !index.has(NVIndex.platformCreate) else { throw .nvAuthorization }
      indexes[index.handle] = nil
      nonVolatileUsed -= Self.indexOverheadBytes + index.data.count
      return ([], [])

    case 0x176:  // StartAuthSession
      // No key is loaded to decrypt a salt with.
      switch handles[0] >> 24 {
      case 0x40: guard handles[0] == 0x4000_0007 else { throw .handle(Code.value, 1) }
      case 0x80: throw HostedTPMFault(0x910)
      case 0x81: throw .handle(Code.handle, 1)
      default: throw .handle(Code.value, 1)
      }
      var boundAuthorization: [UInt8]?
      switch handles[1] {
      case 0x4000_0007: break
      case 0x4000_000c: boundAuthorization = platformAuthorization
      case 0x4000_0001: boundAuthorization = ownerAuthorization
      case 0x4000_000b, 0x4000_000a: boundAuthorization = []
      case 0..<UInt32(Self.pcrCount): boundAuthorization = []
      default:
        let slot = Int(handles[1] & 0x00ff_ffff)
        switch handles[1] >> 24 {
        case 0x01:
          guard let index = indexes[handles[1]] else { throw .handle(Code.handle, 2) }
          boundAuthorization = index.authorization
        case 0x80:
          guard slot < Self.sequenceSlots, let sequence = sequences[slot] else {
            throw HostedTPMFault(0x911)
          }
          boundAuthorization = trimmed(sequence.authorization)
        case 0x81: throw .handle(Code.handle, 2)
        default: throw .handle(Code.value, 2)
        }
      }
      guard let nonceCaller = parameters.sized() else { throw .parameter(Code.insufficient, 1) }
      guard nonceCaller.count <= 64 else { throw .parameter(Code.size, 1) }
      guard let salt = parameters.sized() else { throw .parameter(Code.insufficient, 2) }
      guard let type = parameters.u8() else { throw .parameter(Code.insufficient, 3) }
      guard type == 0 || type == 1 || type == 3 else { throw .parameter(Code.value, 3) }
      guard let cipher = parameters.u16() else { throw .parameter(Code.insufficient, 4) }
      // Sessions here do not encrypt parameters.
      guard cipher == 0x0010 else { throw .parameter(Code.symmetric, 4) }
      guard let algorithm = parameters.u16() else { throw .parameter(Code.insufficient, 5) }
      guard algorithm == 0x000b else { throw .parameter(Code.hash, 5) }
      try finished(parameters)
      guard salt.isEmpty else { throw .parameter(Code.value, 2) }
      guard nonceCaller.count >= 16 else { throw .parameter(Code.size, 1) }
      guard let slot = sessions.firstIndex(where: { $0 == nil }) else { throw .sessionMemory }
      var nonce = [UInt8](repeating: 0, count: nonceCaller.count)
      guard nonce.withUnsafeMutableBytes({ hostedFillEntropy($0) }) else { throw .failure }
      var key: [UInt8] = []
      if let boundAuthorization {
        // The session key is derived from the bound entity's authorization
        // and both nonces (KDFa, one block of SHA-256).
        key = HostedSHA256.authenticationCode(
          key: boundAuthorization,
          message: big(1, 4) + Array("ATH".utf8) + [0] + nonce + nonceCaller + big(256, 4))
      }
      let kind: Session.Kind = type == 0 ? .authenticated : type == 1 ? .policy : .trial
      sessions[slot] = Session(
        kind: kind, nonce: nonce, key: key,
        bound: kind == .authenticated
          ? boundAuthorization.map { (name(of: handles[1]), $0) } : nil)
      return (big((type == 0 ? 0x0200_0000 : 0x0300_0000) | UInt64(slot), 4), sized(nonce))

    case 0x17f:  // PolicyPCR
      let slot = try policySlot(handles[0])
      var session = sessions[slot]!
      guard let expected = parameters.sized() else { throw .parameter(Code.insufficient, 1) }
      guard expected.count <= 64 else { throw .parameter(Code.size, 1) }
      let selected = try selectedPCRs(&parameters, number: 2)
      try finished(parameters)
      var digest = selected.digest
      if session.kind == .trial {
        // A trial session takes the caller's word for the values.
        if !expected.isEmpty { digest = expected }
      } else {
        // An earlier assertion about the PCRs must not have gone stale.
        if let updates = session.pcrUpdates, updates != pcrUpdates { throw .pcrChanged }
        guard expected.isEmpty || expected == digest else { throw .parameter(Code.value, 1) }
        session.pcrUpdates = pcrUpdates
      }
      session.policy = HostedSHA256.digest(
        session.policy + big(0x17f, 4) + selected.selection + digest)
      sessions[slot] = session
      return ([], [])

    case 0x171:  // PolicyOR
      let slot = try policySlot(handles[0])
      var session = sessions[slot]!
      guard let count = parameters.u32() else { throw .parameter(Code.insufficient, 1) }
      guard (2...8).contains(count) else { throw .parameter(Code.size, 1) }
      var branches: [[UInt8]] = []
      for _ in 0..<count {
        guard let branch = parameters.sized() else { throw .parameter(Code.insufficient, 1) }
        guard branch.count <= 64 else { throw .parameter(Code.size, 1) }
        branches.append(branch)
      }
      try finished(parameters)
      guard session.kind == .trial || branches.contains(session.policy) else {
        throw .parameter(Code.value, 1)
      }
      session.policy = HostedSHA256.digest(
        [UInt8](repeating: 0, count: 32) + big(0x171, 4) + branches.flatMap { $0 })
      sessions[slot] = session
      return ([], [])

    case 0x16c:  // PolicyCommandCode
      let slot = try policySlot(handles[0])
      var session = sessions[slot]!
      guard let named = parameters.u32() else { throw .parameter(Code.insufficient, 1) }
      try finished(parameters)
      if let code = session.commandCode, code != named { throw .parameter(Code.value, 1) }
      guard Self.handleCounts[named] != nil else { throw .parameter(Code.policyCommand, 1) }
      session.commandCode = named
      session.policy = HostedSHA256.digest(session.policy + big(0x16c, 4) + big(UInt64(named), 4))
      sessions[slot] = session
      return ([], [])

    case 0x16b, 0x18c:  // PolicyAuthValue, PolicyPassword
      let slot = try policySlot(handles[0])
      var session = sessions[slot]!
      try finished(parameters)
      // Both assert the same thing; they differ in how it is proved.
      session.needsAuthorization = code == 0x16b
      session.needsPassword = code == 0x18c
      session.policy = HostedSHA256.digest(session.policy + big(0x16b, 4))
      sessions[slot] = session
      return ([], [])

    case 0x18f:  // PolicyNvWritten
      let slot = try policySlot(handles[0])
      var session = sessions[slot]!
      guard let flag = parameters.u8() else { throw .parameter(Code.insufficient, 1) }
      guard flag <= 1 else { throw .parameter(Code.value, 1) }
      try finished(parameters)
      if let written = session.written, written != (flag == 1) { throw .parameter(Code.value, 1) }
      session.written = flag == 1
      session.policy = HostedSHA256.digest(session.policy + big(0x18f, 4) + [flag])
      sessions[slot] = session
      return ([], [])

    case 0x189:  // PolicyGetDigest
      let slot = try policySlot(handles[0])
      try finished(parameters)
      return ([], sized(sessions[slot]!.policy))

    case 0x180:  // PolicyRestart
      let slot = try policySlot(handles[0])
      try finished(parameters)
      sessions[slot]!.restartPolicy()
      return ([], [])

    default:
      throw .commandCode
    }
  }
}
