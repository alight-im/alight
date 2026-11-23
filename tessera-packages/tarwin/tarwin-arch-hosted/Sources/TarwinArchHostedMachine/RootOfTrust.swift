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
  static let reservedBits: UInt32 = 0x21
  static let badAuth: UInt32 = 0x22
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
/// NV_ReadPublic, NV_Read, NV_Write, NV_Increment, NV_WriteLock and
/// HierarchyChangeAuth, authorized by password sessions. Any other command
/// is answered TPM_RC_COMMAND_CODE.
public final class HostedTPM: HostedDeviceRegisters, @unchecked Sendable {
  /// The bytes of register space the device decodes.
  public static let registerBytes: UInt64 = 0x1000
  /// The largest command or response.
  public static let bufferBytes = 4096
  static let pcrCount = 24
  static let sequenceSlots = 3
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
    0x129: (1, 1),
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
    var passwords: [[UInt8]] = []
    if tag == 0x8002 {
      guard let area = reader.u32(), area >= 9, Int(area) <= reader.remaining else {
        throw .authSize
      }
      var sessions = Reader(bytes: bytes, at: reader.at, end: reader.at + Int(area))
      reader.at += Int(area)
      while sessions.remaining > 0 {
        guard let handle = sessions.u32(), sessions.sized() != nil, sessions.u8() != nil,
          let password = sessions.sized()
        else { throw .authSize }
        // Only password sessions exist: no other session was ever started.
        guard handle == 0x4000_0009 else { throw HostedTPMFault(0x918 + UInt32(passwords.count)) }
        // A password authorizes a handle; one beyond the handles has none.
        guard passwords.count < shape.authorized else {
          throw .session(Code.handle, passwords.count + 1)
        }
        passwords.append(password)
      }
    }
    guard passwords.count == shape.authorized else { throw .authMissing }
    var parameters = Reader(bytes: bytes, at: reader.at, end: bytes.count)
    let body = try perform(code, handles: handles, passwords: passwords, &parameters)
    var reply = big(UInt64(tag), 2) + big(0, 4) + big(0, 4) + body.handles
    if tag == 0x8002 { reply += big(UInt64(body.parameters.count), 4) }
    reply += body.parameters
    for _ in passwords { reply += [0, 0, 1, 0, 0] }
    guard reply.count <= Self.bufferBytes else { throw .failure }
    reply.replaceSubrange(2..<6, with: big(UInt64(reply.count), 4))
    return reply
  }

  private func authorize(
    _ passwords: [[UInt8]], _ session: Int, against value: [UInt8], dictionaryAttackExempt: Bool
  ) throws(HostedTPMFault) {
    guard trimmed(passwords[session]) == trimmed(value) else {
      throw .session(dictionaryAttackExempt ? Code.badAuth : Code.authFail, session + 1)
    }
  }

  private func finished(_ reader: Reader) throws(HostedTPMFault) {
    guard reader.remaining == 0 else { throw .size }
  }

  /// A PCR handle for a command that extends: nil for TPM_RH_NULL, which
  /// such a command accepts and does nothing with.
  private func extendable(
    _ handle: UInt32, number: Int, _ passwords: [[UInt8]], session: Int
  ) throws(HostedTPMFault) -> Int? {
    guard handle == 0x4000_0007 || handle < UInt32(Self.pcrCount) else {
      throw .handle(Code.value, number)
    }
    try authorize(passwords, session, against: [], dictionaryAttackExempt: true)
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
    _ handles: [UInt32], _ passwords: [[UInt8]], write: Bool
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
      try authorize(passwords, 0, against: platformAuthorization, dictionaryAttackExempt: true)
      guard index.has(write ? NVIndex.platformWrite : NVIndex.platformRead) else {
        throw .nvAuthorization
      }
    case 0x4000_0001:
      try authorize(passwords, 0, against: ownerAuthorization, dictionaryAttackExempt: false)
      guard index.has(write ? NVIndex.ownerWrite : NVIndex.ownerRead) else {
        throw .nvAuthorization
      }
    case index.handle:
      guard index.has(write ? NVIndex.authWrite : NVIndex.authRead) else {
        throw .authUnavailable
      }
      try authorize(
        passwords, 0, against: index.authorization,
        dictionaryAttackExempt: index.has(NVIndex.noDictionaryAttack))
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
    _ code: UInt32, handles: [UInt32], passwords: [[UInt8]], _ parameters: inout Reader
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
          digests += sized(pcrs[pcr])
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
        passwords, event ? 1 : 0, against: sequence.authorization, dictionaryAttackExempt: true)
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
        passwords, 0, against: platform ? platformAuthorization : ownerAuthorization,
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
        passwords, 0, against: platform ? platformAuthorization : ownerAuthorization,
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

    default:
      throw .commandCode
    }
  }
}
