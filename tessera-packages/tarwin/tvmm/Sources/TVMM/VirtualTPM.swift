// A bounded TPM 2.0 measured-boot device for one VM. The implemented profile
// is a SHA-256 PCR bank, exact PCR extend/event/reset behavior, one-shot
// SHA-256 hashing, TPM-controlled entropy, monotonic clock evidence,
// capability discovery, self-test evidence and the ordinary/counter NV
// commands used by Tarwin's boot chain, including authorized read/write
// locking and exact reset-boundary NV behavior. Unsupported TPM commands
// receive the architectural TPM_RC_COMMAND_CODE rather than being
// approximated. Host entropy, monotonic time and platform/NV authorization
// values are machine inputs; the device never synthesizes any of them.

public protocol VirtualTPMEntropySource: AnyObject {
  /// Return exactly count fresh bytes, or nil when the VM-scoped entropy
  /// service cannot supply them. Returning fewer bytes would make a partial
  /// TPM2_GetRandom answer look deliberate at this boundary.
  func randomBytes(_ count: Int) -> [UInt8]?
}

/// The VM-scoped monotonic clock beneath TPM2_ClockRead. Readings are
/// nanoseconds from an arbitrary host epoch and must never move backwards
/// for the lifetime of one host clock object. A host that cannot supply this
/// primitive cannot compose the TPM at all; there is no fallback time inside
/// the device.
public protocol VirtualTPMClockSource: AnyObject {
  func monotonicNanoseconds() -> UInt64
}

private func tpmBE(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64? {
  guard at >= 0, width > 0, width <= 8, at <= bytes.count, width <= bytes.count - at else {
    return nil
  }
  var value: UInt64 = 0
  for i in 0..<width { value = value << 8 | UInt64(bytes[at + i]) }
  return value
}

private func tpmAppendBE(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for i in 0..<width {
    bytes.append(UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - i))))
  }
}

private func tpmEqualSecret(_ left: [UInt8], _ right: [UInt8]) -> Bool {
  var difference = left.count == right.count ? 0 : 1
  let count = max(left.count, right.count)
  for i in 0..<count {
    let a: UInt8 = i < left.count ? left[i] : 0
    let b: UInt8 = i < right.count ? right[i] : 0
    difference |= Int(a ^ b)
  }
  return difference == 0
}

/// One preprovisioned ordinary or counter NV index. Runtime define/undefine is
/// outside tvmm's profile: the machine owner must explicitly place persistent
/// guest state in the VM image rather than letting the guest invent storage
/// that snapshot composition does not know about.
public struct VirtualTPMNVIndex {
  public static let ordinary: UInt32 = 0
  public static let counter: UInt32 = 1
  public static let written: UInt32 = 0x2000_0000
  public static let writeLocked: UInt32 = 0x0000_0800
  public static let readLocked: UInt32 = 0x1000_0000
  public static let writeAll: UInt32 = 0x0000_1000
  /// The index may be write-locked until its storage is undefined. Runtime
  /// undefine remains outside this machine profile, so this is a persistent lock.
  public static let writeDefine: UInt32 = 0x0000_2000
  /// The index may be write-locked until the next TPM reset boundary.
  public static let writeUntilRestart: UInt32 = 0x0000_4000
  /// The contents and written bit are discarded at the next TPM reset boundary.
  public static let clearAtRestart: UInt32 = 0x0800_0000
  /// The index may be read-locked until the next TPM reset boundary.
  public static let readUntilRestart: UInt32 = 0x8000_0000
  public static let ppWrite: UInt32 = 0x0000_0001
  public static let authWrite: UInt32 = 0x0000_0004
  public static let ppRead: UInt32 = 0x0001_0000
  public static let authRead: UInt32 = 0x0004_0000

  public let index: UInt32
  public private(set) var attributes: UInt32
  public private(set) var data: [UInt8]
  private let authorization: [UInt8]

  public init?(index: UInt32, attributes: UInt32, data: [UInt8], authorization: [UInt8]) {
    let type = (attributes >> 4) & 0xf
    guard index >> 24 == 1, type == Self.ordinary || type == Self.counter,
      attributes & 0x0000_0300 == 0, attributes & 0x01f0_0000 == 0,
      authorization.count <= 64, data.count <= 2048,
      type != Self.counter || data.count == 8,
      type != Self.counter || attributes & 0x0000_1000 == 0
    else { return nil }
    self.index = index
    self.attributes = attributes
    self.data = data
    self.authorization = authorization
  }

  var type: UInt32 { (attributes >> 4) & 0xf }

  /// What a stopped machine's record holds of the index: what the guest
  /// can change of it.
  func encodeState(into out: inout StateWriter) {
    out.put(UInt64(index), 4)
    out.put(UInt64(attributes), 4)
    out.put(counted: data)
  }

  /// Take the recorded attributes and contents; false when they are not
  /// ones this index can have.
  mutating func restoreState(attributes recorded: UInt32, data recordedData: [UInt8]) -> Bool {
    guard
      let checked = VirtualTPMNVIndex(
        index: index, attributes: recorded, data: recordedData, authorization: authorization),
      checked.type == type, recordedData.count == data.count
    else { return false }
    attributes = recorded
    data = recordedData
    return true
  }

  func authorizationMatches(_ password: [UInt8]) -> Bool {
    tpmEqualSecret(password, authorization)
  }

  /// The TPM2B_PUBLIC payload: nvIndex, nameAlg, attributes, empty authPolicy
  /// and dataSize. Name input uses exactly these bytes, without the outer size.
  func publicArea() -> [UInt8] {
    var out: [UInt8] = []
    tpmAppendBE(&out, UInt64(index), 4)
    tpmAppendBE(&out, 0x000b, 2)
    tpmAppendBE(&out, UInt64(attributes), 4)
    tpmAppendBE(&out, 0, 2)
    tpmAppendBE(&out, UInt64(data.count), 2)
    return out
  }

  /// TPM2B_NAME bytes: size, nameAlg and the SHA-256 digest of publicArea.
  func name() -> [UInt8] {
    var out: [UInt8] = []
    tpmAppendBE(&out, 34, 2)
    tpmAppendBE(&out, 0x000b, 2)
    out.append(contentsOf: TPM2SHA256.hash(publicArea()))
    return out
  }

  mutating func write(_ bytes: ArraySlice<UInt8>, at offset: Int) {
    for (i, byte) in bytes.enumerated() { data[offset + i] = byte }
    attributes |= Self.written
  }

  mutating func increment() {
    var carry: UInt8 = 1
    for i in stride(from: data.count - 1, through: 0, by: -1) {
      let (sum, overflow) = data[i].addingReportingOverflow(carry)
      data[i] = sum
      carry = overflow ? 1 : 0
      if carry == 0 { break }
    }
    attributes |= Self.written
  }

  /// Set the read or write lock bit through the index's owned mutation
  /// surface. Authorization and whether locking is meaningful are decided by
  /// the TPM command implementation, never by host storage.
  mutating func lock(write: Bool) {
    attributes |= write ? Self.writeLocked : Self.readLocked
  }

  /// The non-volatile effects of the TPM reset that a Startup(CLEAR)
  /// follows: until-restart locks reopen and clear-at-restart contents
  /// return to unwritten zeroes. Persistent locks and ordinary contents are
  /// machine state and remain exactly as they were.
  mutating func resetForRestart() {
    if attributes & Self.writeUntilRestart != 0 { attributes &= ~Self.writeLocked }
    if attributes & Self.readUntilRestart != 0 { attributes &= ~Self.readLocked }
    if attributes & Self.clearAtRestart != 0 {
      attributes &= ~Self.written
      data = [UInt8](repeating: 0, count: data.count)
    }
  }
}

private struct VirtualTPMPasswordSession {
  let end: Int
  let password: [UInt8]
}

private enum VirtualTPMSessionParse {
  case success(VirtualTPMPasswordSession)
  case failure(UInt32)
}

public struct VirtualTPM {
  public static let commandLimit = 4096
  /// TPM2_GetRandom answers in a TPM2B_DIGEST; with one SHA-256 bank the
  /// largest digest this TPM states and produces is 32 bytes.
  public static let randomDigestLimit = 32
  public static let nvBufferLimit = 1024
  public static let pcrCount = 24
  public static let platformHandle: UInt32 = 0x4000_000c
  private static let passwordSessionHandle: UInt32 = 0x4000_0009

  private static let rcInitialize: UInt32 = 0x100
  private static let rcFailure: UInt32 = 0x101
  private static let rcAuthMissing: UInt32 = 0x125
  private static let rcCommandSize: UInt32 = 0x142
  private static let rcCommandCode: UInt32 = 0x143
  private static let rcAuthContext: UInt32 = 0x145
  private static let rcNVRange: UInt32 = 0x146
  private static let rcNVLocked: UInt32 = 0x148
  private static let rcNVAuthorization: UInt32 = 0x149
  private static let rcNVUninitialized: UInt32 = 0x14a
  private static let rcNeedsTest: UInt32 = 0x153
  private static let rcLocality: UInt32 = 0x907
  private static let rcBadTag: UInt32 = 0x01e
  private static let rcHash: UInt32 = 0x83
  private static let rcValue: UInt32 = 0x84
  private static let rcHierarchy: UInt32 = 0x85
  private static let rcHandle: UInt32 = 0x8b
  private static let rcSize: UInt32 = 0x95
  private static let rcInsufficient: UInt32 = 0x9a

  private let entropy: any VirtualTPMEntropySource
  private let clock: any VirtualTPMClockSource
  private let platformAuthorization: [UInt8]
  /// Host monotonic time at the last snapshot/restore or construction anchor,
  /// plus the guest-visible logical clock value at that anchor. Keeping the
  /// logical value separate is what lets migration move the host epoch while
  /// the guest clock still never retreats.
  private var clockAnchorNanoseconds: UInt64
  private var clockLogicalMilliseconds: UInt64
  /// TPMS_TIME_INFO.time is uptime since the architectural _TPM_Init
  /// power/reset boundary. It is deliberately independent of Clock, which is
  /// the powered evidence clock carried across that boundary. Both are logical
  /// values re-anchored at snapshot and migration rather than reinterpreted
  /// host epochs.
  private var timeAnchorNanoseconds: UInt64
  private var timeLogicalMilliseconds: UInt64
  /// Once the host's monotonic-clock contract is violated or the logical
  /// clock saturates, evidence already reported cannot be proven unique again.
  /// The unsafe indication therefore latches for the lifetime of the chip.
  private var clockSafe = true
  private var resetCount: UInt32 = 1
  private var restartCount: UInt32 = 0
  private var pcrs: [[UInt8]]
  private var savedPcrs: [[UInt8]]?
  private var nv: [UInt32: VirtualTPMNVIndex]
  private var initialized = false
  private var tested = false
  private var pcrUpdateCounter: UInt32 = 0
  /// Lazily generated SHA-256 proof secrets, one per non-NULL hierarchy. They
  /// are TPM state once generated because previously issued hash-check tickets
  /// must remain verifiable across snapshot and migration.
  private var hierarchyProofs: [UInt32: [UInt8]] = [:]

  /// `indexes` are the complete persistent NV inventory for this VM image.
  /// `entropy` and `clock` are VM-scoped machine inputs: entropy supplies all
  /// randomness and clock supplies the monotonic epoch beneath TPM2_ClockRead.
  /// At most eight indexes keep enumeration and snapshot validation bounded;
  /// duplicate indexes, inconsistent inventory or overlong platform
  /// authorization refuse machine composition.
  public init?(
    entropy: any VirtualTPMEntropySource, clock: any VirtualTPMClockSource,
    platformAuthorization: [UInt8], indexes: [VirtualTPMNVIndex]
  ) {
    guard platformAuthorization.count <= 64, indexes.count <= 8 else { return nil }
    var map: [UInt32: VirtualTPMNVIndex] = [:]
    for index in indexes {
      guard map[index.index] == nil else { return nil }
      map[index.index] = index
    }
    self.entropy = entropy
    self.clock = clock
    self.platformAuthorization = platformAuthorization
    let anchor = clock.monotonicNanoseconds()
    clockAnchorNanoseconds = anchor
    clockLogicalMilliseconds = 0
    timeAnchorNanoseconds = anchor
    timeLogicalMilliseconds = 0
    nv = map
    pcrs = Self.initialPcrs()
  }

  private static func initialPcrs() -> [[UInt8]] {
    var value = [[UInt8]](repeating: [UInt8](repeating: 0, count: 32), count: pcrCount)
    // PC Client locality PCRs 17...22 reset to all ones; the ordinary static
    // RTM PCRs used by Tarwin and UEFI reset to zero.
    for index in 17...22 { value[index] = [UInt8](repeating: 0xff, count: 32) }
    return value
  }

  /// Elapsed whole milliseconds between one logical anchor and the host
  /// clock, clamped rather than allowed to retreat if the host violates the
  /// monotonic-clock contract.
  private static func elapsedMilliseconds(from anchor: UInt64, logical: UInt64, now: UInt64)
    -> (value: UInt64, hostFailure: Bool)
  {
    let backwards = now < anchor
    let delta = backwards ? 0 : now - anchor
    let elapsed = delta / 1_000_000
    let (sum, overflow) = logical.addingReportingOverflow(elapsed)
    return (overflow ? UInt64.max : sum, backwards || overflow)
  }

  /// The current TPMS_CLOCK_INFO.clock in milliseconds. Construction,
  /// snapshot and migration re-anchor the value; they never reinterpret host
  /// epochs as guest time. A host-clock contract violation or saturation is
  /// latched: evidence already reported cannot become provably unique again.
  private func clockReading() -> (clock: UInt64, safe: Bool) {
    let reading = Self.elapsedMilliseconds(
      from: clockAnchorNanoseconds, logical: clockLogicalMilliseconds,
      now: clock.monotonicNanoseconds())
    return (reading.value, clockSafe && !reading.hostFailure)
  }

  /// TPMS_TIME_INFO.time: milliseconds since _TPM_Init. Startup does not
  /// restart this value: the reference architecture starts it at power/reset
  /// precisely so the interval before Startup is visible. Unlike Clock this
  /// value is reset at the machine reset boundary. It uses the same host
  /// monotonic input, but its logical anchor is independent.
  private func timeReading() -> UInt64 {
    Self.elapsedMilliseconds(
      from: timeAnchorNanoseconds, logical: timeLogicalMilliseconds,
      now: clock.monotonicNanoseconds()).value
  }

  private static func success(tag: UInt16, body: [UInt8], sessions: Bool) -> [UInt8] {
    var out: [UInt8] = []
    let sessionBytes = sessions ? 5 : 0
    let parameterBytes = sessions ? 4 : 0
    tpmAppendBE(&out, UInt64(tag), 2)
    tpmAppendBE(&out, UInt64(10 + parameterBytes + body.count + sessionBytes), 4)
    tpmAppendBE(&out, 0, 4)
    if sessions {
      tpmAppendBE(&out, UInt64(body.count), 4)
      out.append(contentsOf: body)
      // One completed password session: empty nonceTPM, no continuing session
      // state owned by this profile, and empty auth. The continue bit is set
      // in the architectural response position consumed by the boot client.
      tpmAppendBE(&out, 0, 2)
      out.append(1)
      tpmAppendBE(&out, 0, 2)
    } else {
      out.append(contentsOf: body)
    }
    return out
  }

  private static func failure(_ code: UInt32) -> [UInt8] {
    var out: [UInt8] = []
    tpmAppendBE(&out, 0x8001, 2)
    tpmAppendBE(&out, 10, 4)
    tpmAppendBE(&out, UInt64(code), 4)
    return out
  }

  private static func parameterError(_ base: UInt32, _ number: UInt32) -> UInt32 {
    base + 0x40 + number * 0x100
  }

  private static func passwordSession(
    _ command: [UInt8], sizeAt: Int
  ) -> VirtualTPMSessionParse {
    guard let authorizationSize = tpmBE(command, sizeAt, 4), authorizationSize <= 4096,
      authorizationSize <= UInt64(command.count), sizeAt + 4 <= command.count
    else { return .failure(Self.rcInsufficient) }
    let start = sizeAt + 4
    let size = Int(authorizationSize)
    guard size <= command.count - start, size >= 9 else { return .failure(Self.rcAuthMissing) }
    guard tpmBE(command, start, 4) == UInt64(Self.passwordSessionHandle),
      tpmBE(command, start + 4, 2) == 0, command[start + 6] <= 1
    else { return .failure(Self.rcNVAuthorization) }
    let passwordSize = Int(tpmBE(command, start + 7, 2) ?? 0xffff)
    guard passwordSize <= 64, size == 9 + passwordSize else { return .failure(Self.rcAuthsize) }
    return .success(
      VirtualTPMPasswordSession(
        end: start + size, password: Array(command[(start + 9)..<(start + size)])))
  }

  private static let rcAuthsize: UInt32 = 0x144

  private func nvIndex(_ raw: UInt64) -> VirtualTPMNVIndex? {
    guard raw <= UInt64(UInt32.max) else { return nil }
    return nv[UInt32(raw)]
  }

  private func nvAuthorized(
    _ index: VirtualTPMNVIndex, authHandle: UInt64, password: [UInt8], write: Bool
  ) -> Bool {
    let readBit = write ? VirtualTPMNVIndex.authWrite : VirtualTPMNVIndex.authRead
    let platformBit = write ? VirtualTPMNVIndex.ppWrite : VirtualTPMNVIndex.ppRead
    if index.attributes & readBit != 0 && authHandle == UInt64(index.index) {
      return index.authorizationMatches(password)
    }
    if index.attributes & platformBit != 0 && authHandle == UInt64(Self.platformHandle) {
      return tpmEqualSecret(password, platformAuthorization)
    }
    return false
  }

  private static func extendAllowed(_ rawPcr: UInt64) -> Bool {
    rawPcr < 24 && (rawPcr < 17 || rawPcr > 22)
  }

  private mutating func extendOnePcr(_ pcr: Int, digest: [UInt8]) {
    var input = pcrs[pcr]
    input.append(contentsOf: digest)
    pcrs[pcr] = TPM2SHA256.hash(input)
    pcrUpdateCounter &+= 1
  }

  private mutating func extend(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 27 else { return Self.failure(Self.rcInsufficient) }
    guard let rawPcr = tpmBE(command, 10, 4), Self.extendAllowed(rawPcr)
    else { return Self.failure(Self.parameterError(Self.rcValue, 1)) }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    // PCR extension in locality zero uses the PCR's implicit write authority.
    // The password session must therefore be exactly the empty password session;
    // accepting a caller-chosen secret here would create a second PCR authority.
    guard session.password.isEmpty else { return Self.failure(Self.rcNVAuthorization) }
    guard session.end + 38 == command.count,
      tpmBE(command, session.end, 4) == 1,
      tpmBE(command, session.end + 4, 2) == 0x000b
    else { return Self.failure(Self.parameterError(Self.rcSize, 2)) }
    extendOnePcr(Int(rawPcr), digest: Array(command[(session.end + 6)..<(session.end + 38)]))
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// TPM2_PCR_Event. As in the TPM reference implementation, the TPM itself
  /// hashes the event bytes for every implemented PCR bank; with this
  /// profile's one SHA-256 bank the returned list is exactly that digest.
  /// TPM_RH_NULL hashes without extending, which is how a caller measures
  /// event bytes without claiming PCR authority.
  private mutating func pcrEvent(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 27 else { return Self.failure(Self.rcInsufficient) }
    guard let rawPcr = tpmBE(command, 10, 4) else { return Self.failure(Self.rcInsufficient) }
    let nullHandle: UInt64 = 0x4000_0007
    guard rawPcr == nullHandle || Self.extendAllowed(rawPcr) else {
      return Self.failure(Self.parameterError(Self.rcValue, 1))
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.password.isEmpty else { return Self.failure(Self.rcNVAuthorization) }
    guard session.end + 2 <= command.count, let eventSize = tpmBE(command, session.end, 2),
      eventSize <= 1024, session.end + 2 + Int(eventSize) == command.count
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    let event = Array(command[(session.end + 2)..<command.count])
    let digest = TPM2SHA256.hash(event)
    if rawPcr != nullHandle { extendOnePcr(Int(rawPcr), digest: digest) }
    var body: [UInt8] = []
    tpmAppendBE(&body, 1, 4)
    tpmAppendBE(&body, 0x000b, 2)
    body.append(contentsOf: digest)
    return Self.success(tag: 0x8002, body: body, sessions: true)
  }

  /// TPM2_PCR_Reset at the TIS locality zero exposed by tvmm. In the PC
  /// Client allocation only the debug PCR 16 and application PCR 23 are
  /// resettable at this locality; every static RTM and dynamic-locality PCR
  /// keeps its measurement history.
  private mutating func pcrReset(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 27 else { return Self.failure(Self.rcInsufficient) }
    guard let rawPcr = tpmBE(command, 10, 4), rawPcr < 24 else {
      return Self.failure(Self.parameterError(Self.rcHandle, 1))
    }
    guard rawPcr == 16 || rawPcr == 23 else { return Self.failure(Self.rcLocality) }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end == command.count, session.password.isEmpty else {
      return Self.failure(Self.rcNVAuthorization)
    }
    pcrs[Int(rawPcr)] = [UInt8](repeating: 0, count: 32)
    pcrUpdateCounter &+= 1
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// TPM2_Hash for the implemented SHA-256 algorithm. A NULL hierarchy or
  /// unsafe generated-value prefix produces the architectural empty ticket;
  /// owner, endorsement and platform hierarchy tickets use that hierarchy's
  /// VM-scoped proof secret and the exact reference TPM HMAC input
  /// TPM_ST_HASHCHECK || hashAlg || TPM2B_DIGEST(digest).
  private mutating func hashCommand(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 18, let size = tpmBE(command, 10, 2), size <= 1024
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    let end = 12 + Int(size)
    guard end + 6 == command.count else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    guard tpmBE(command, end, 2) == 0x000b else {
      return Self.failure(Self.parameterError(Self.rcHash, 2))
    }
    guard let rawHierarchy = tpmBE(command, end + 2, 4) else {
      return Self.failure(Self.parameterError(Self.rcHierarchy, 3))
    }
    let hierarchy = UInt32(rawHierarchy)
    let nullHierarchy: UInt32 = 0x4000_0007
    let ticketHierarchies: Set<UInt32> = [0x4000_0001, 0x4000_000b, 0x4000_000c]
    guard hierarchy == nullHierarchy || ticketHierarchies.contains(hierarchy) else {
      return Self.failure(Self.parameterError(Self.rcHierarchy, 3))
    }
    let data = Array(command[12..<end])
    let digest = TPM2SHA256.hash(data)
    var body: [UInt8] = []
    tpmAppendBE(&body, 32, 2)
    body.append(contentsOf: digest)
    tpmAppendBE(&body, 0x8024, 2)

    let generatedPrefix: [UInt8] = [0xff, 0x54, 0x43, 0x47]
    let unsafe = data.count >= 4 && Array(data[0..<4]) == generatedPrefix
    guard hierarchy != nullHierarchy && !unsafe else {
      tpmAppendBE(&body, UInt64(nullHierarchy), 4)
      tpmAppendBE(&body, 0, 2)
      return Self.success(tag: 0x8001, body: body, sessions: false)
    }
    let proof: [UInt8]
    if let existing = hierarchyProofs[hierarchy] {
      proof = existing
    } else {
      guard let fresh = entropy.randomBytes(32) else { return Self.failure(Self.rcFailure) }
      hierarchyProofs[hierarchy] = fresh
      proof = fresh
    }
    var ticketInput: [UInt8] = []
    tpmAppendBE(&ticketInput, 0x8024, 2)
    tpmAppendBE(&ticketInput, 0x000b, 2)
    tpmAppendBE(&ticketInput, 32, 2)
    ticketInput.append(contentsOf: digest)
    let ticket = tvmmHmacSHA256(key: proof, chunks: [ticketInput])
    tpmAppendBE(&body, UInt64(hierarchy), 4)
    tpmAppendBE(&body, 32, 2)
    body.append(contentsOf: ticket)
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  /// TPM2_GetTestResult. The fixed-profile self-test either completed
  /// through TPM2_SelfTest or has not run; there is no deferred partial
  /// test state to expose as progress.
  private func testResult(_ command: [UInt8]) -> [UInt8] {
    guard command.count == 10 else { return Self.failure(Self.rcCommandSize) }
    var body: [UInt8] = []
    tpmAppendBE(&body, 0, 2)
    tpmAppendBE(&body, UInt64(tested ? 0 : Self.rcNeedsTest), 4)
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  private func readPcrs(_ command: [UInt8]) -> [UInt8] {
    guard command.count == 20 else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    guard tpmBE(command, 10, 4) == 1, tpmBE(command, 14, 2) == 0x000b,
      command[16] == 3
    else { return Self.failure(Self.parameterError(Self.rcValue, 1)) }
    var selected: [Int] = []
    for byte in 0..<3 {
      for bit in 0..<8 where command[17 + byte] & (1 << bit) != 0 {
        selected.append(byte * 8 + bit)
      }
    }
    // TPML_DIGEST holds at most eight digests. Return the first eight
    // selected PCRs and make pcrSelectionOut say exactly which those are;
    // the caller asks again for the rest.
    let returned = Array(selected.prefix(8))
    var returnedSelection: [UInt8] = [0, 0, 0]
    for pcr in returned {
      returnedSelection[pcr / 8] |= UInt8(1 << (pcr % 8))
    }
    var body: [UInt8] = []
    tpmAppendBE(&body, UInt64(pcrUpdateCounter), 4)
    tpmAppendBE(&body, 1, 4)
    tpmAppendBE(&body, 0x000b, 2)
    body.append(3)
    body.append(contentsOf: returnedSelection)
    tpmAppendBE(&body, UInt64(returned.count), 4)
    for pcr in returned {
      tpmAppendBE(&body, 32, 2)
      body.append(contentsOf: pcrs[pcr])
    }
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  private func random(_ command: [UInt8]) -> [UInt8] {
    guard command.count == 12 else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    guard let requested = tpmBE(command, 10, 2) else { return Self.failure(Self.rcInsufficient) }
    let count = min(Int(requested), Self.randomDigestLimit, Self.commandLimit - 12)
    var bytes: [UInt8] = []
    if count != 0 {
      guard let supplied = entropy.randomBytes(count), supplied.count == count else {
        return Self.failure(Self.rcFailure)
      }
      bytes = supplied
    }
    var body: [UInt8] = []
    tpmAppendBE(&body, UInt64(bytes.count), 2)
    body.append(contentsOf: bytes)
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  /// TPM2_ClockRead. The response is the architectural TPMS_TIME_INFO:
  /// uptime since the _TPM_Init power/reset boundary first, then
  /// TPMS_CLOCK_INFO's powered clock, reset/restart counters and safe
  /// indication. The clocks are VM-local monotonic milliseconds rather than
  /// wall time. `safe` latches off after a host-clock contract violation or
  /// saturation; snapshot and migration carry the logical values explicitly
  /// instead of trusting either host's epoch.
  private mutating func clockRead(_ command: [UInt8]) -> [UInt8] {
    guard command.count == 10 else { return Self.failure(Self.rcCommandSize) }
    let probe = Self.elapsedMilliseconds(
      from: clockAnchorNanoseconds, logical: clockLogicalMilliseconds,
      now: clock.monotonicNanoseconds())
    if probe.hostFailure { clockSafe = false }
    let reading = clockReading()
    var body: [UInt8] = []
    tpmAppendBE(&body, timeReading(), 8)
    tpmAppendBE(&body, reading.clock, 8)
    tpmAppendBE(&body, UInt64(resetCount), 4)
    tpmAppendBE(&body, UInt64(restartCount), 4)
    body.append(reading.safe ? 1 : 0)
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  private func capabilityEntry(property: UInt32, value: UInt32) -> [UInt8] {
    var out: [UInt8] = []
    tpmAppendBE(&out, UInt64(property), 4)
    tpmAppendBE(&out, UInt64(value), 4)
    return out
  }

  private func capability(_ command: [UInt8]) -> [UInt8] {
    guard command.count == 22, let cap = tpmBE(command, 10, 4),
      let property64 = tpmBE(command, 14, 4), let count64 = tpmBE(command, 18, 4),
      count64 <= UInt64(Int32.max)
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    let property = UInt32(property64)
    let requested = Int(count64)
    var payload: [UInt8] = []
    var available = 0

    func finishList(_ entries: [[UInt8]]) -> [UInt8] {
      available = entries.count
      let emitted = min(requested, entries.count)
      var list: [UInt8] = []
      tpmAppendBE(&list, UInt64(emitted), 4)
      for entry in entries.prefix(emitted) { list.append(contentsOf: entry) }
      payload = list
      var body: [UInt8] = []
      body.append(available > emitted ? 1 : 0)
      tpmAppendBE(&body, cap, 4)
      body.append(contentsOf: payload)
      return Self.success(tag: 0x8001, body: body, sessions: false)
    }

    switch cap {
    case 0:  // TPM_CAP_ALGS: SHA-256, a hash algorithm.
      guard property <= 0x000b else { return finishList([]) }
      var entry: [UInt8] = []
      tpmAppendBE(&entry, 0x000b, 2)
      tpmAppendBE(&entry, 4, 4)
      return finishList([entry])
    case 1:  // TPM_CAP_HANDLES: the preprovisioned NV index inventory.
      // The property selects the handle type in its high byte and the first
      // handle in its low bytes. Runtime-defined, persistent, transient,
      // session and policy handles do not exist in this profile.
      guard property >> 24 == 0x01 else { return finishList([]) }
      let entries = nv.keys.sorted().filter { $0 >= property }.map { handle in
        var out: [UInt8] = []
        tpmAppendBE(&out, UInt64(handle), 4)
        return out
      }
      return finishList(entries)
    case 2:  // TPM_CAP_COMMANDS
      let commands: [(UInt32, UInt32)] = [
        (0x134, 0x0040_0000 | (2 << 25)), (0x137, 0x0040_0000 | (2 << 25)),
        (0x138, 0x0040_0000 | (2 << 25)), (0x13c, 1 << 25), (0x13d, 1 << 25),
        (0x143, 0), (0x144, 0), (0x145, 0), (0x14e, 2 << 25),
        (0x14f, 0x0040_0000 | (2 << 25)), (0x169, 1 << 25), (0x178, 0), (0x17a, 0),
        (0x17b, 0), (0x17c, 0), (0x17d, 0), (0x17e, 0), (0x182, 1 << 25),
      ]
      let entries = commands.filter { $0.0 >= property }.map { code, attributes -> [UInt8] in
        var out: [UInt8] = []
        tpmAppendBE(&out, UInt64(code | attributes), 4)
        return out
      }
      return finishList(entries)
    case 3, 4:  // TPM_CAP_PP_COMMANDS and TPM_CAP_AUDIT_COMMANDS: none.
      return finishList([])
    case 5:  // TPM_CAP_PCRS: one SHA-256 bank with PCRs 0...23.
      var entry: [UInt8] = []
      tpmAppendBE(&entry, 0x000b, 2)
      entry.append(3)
      entry.append(contentsOf: [0xff, 0xff, 0xff])
      return finishList([entry])
    case 7:  // TPM_CAP_PCR_PROPERTIES: Shutdown(STATE) coverage and locality-zero reset.
      // Only the properties meaningful in tvmm's locality-zero profile are
      // present. SAVE covers the complete bank because this implementation
      // saves and restores the whole bank atomically. RESET_L0 names exactly
      // debug PCR 16 and application PCR 23. The locality-zero extend property
      // is absent by the specification when no other locality exists.
      var properties: [(tag: UInt32, selection: [UInt8])] = []
      if property <= 0 {
        properties.append((0, [0xff, 0xff, 0xff]))
      }
      if property <= 2 {
        var reset: [UInt8] = [0, 0, 0]
        reset[16 / 8] |= UInt8(1 << (16 % 8))
        reset[23 / 8] |= UInt8(1 << (23 % 8))
        properties.append((2, reset))
      }
      let entries = properties.map { property in
        var out: [UInt8] = []
        tpmAppendBE(&out, UInt64(property.tag), 4)
        out.append(3)
        out.append(contentsOf: property.selection)
        return out
      }
      return finishList(entries)
    case 8, 9, 10:  // ECC curves, auth policies and ACT handles: none exist.
      return finishList([])
    case 6:  // TPM_CAP_TPM_PROPERTIES, fixed group.
      let fixed: UInt32 = 0x100
      let values: [(UInt32, UInt32)] = [
        (fixed, 0x322e_3000), (fixed + 1, 0), (fixed + 2, 159),
        (fixed + 3, 312), (fixed + 4, 2019), (fixed + 5, 0x5456_4d4d),
        (fixed + 6, 0x5456_4d4d), (fixed + 7, 0), (fixed + 8, 0), (fixed + 9, 0),
        (fixed + 10, 1), (fixed + 11, 1), (fixed + 12, 0),
        (fixed + 13, UInt32(Self.nvBufferLimit)), (fixed + 14, 0), (fixed + 15, 0),
        (fixed + 16, 1), (fixed + 17, 1), (fixed + 18, UInt32(Self.pcrCount)),
        (fixed + 19, 3), (fixed + 20, 0), (fixed + 21, 8), (fixed + 22, 2048),
        (fixed + 23, 0), (fixed + 24, 0), (fixed + 25, 0x000b), (fixed + 26, 0x0010),
        (fixed + 27, 0), (fixed + 28, 0), (fixed + 29, 0),
        (fixed + 30, UInt32(Self.commandLimit)), (fixed + 31, UInt32(Self.commandLimit)),
        (fixed + 32, 32), (fixed + 33, 0), (fixed + 34, 0),
        (fixed + 35, 0), (fixed + 36, 0), (fixed + 37, 0), (fixed + 38, 0),
        (fixed + 39, 0), (fixed + 40, 0), (fixed + 41, 11), (fixed + 42, 11),
        (fixed + 43, 0), (fixed + 44, UInt32(Self.nvBufferLimit)), (fixed + 45, 0),
        (fixed + 46, 1024),
      ]
      let entries = values.filter { $0.0 >= property }.map {
        capabilityEntry(property: $0.0, value: $0.1)
      }
      return finishList(entries)
    default:
      return Self.failure(Self.parameterError(Self.rcValue, 1))
    }
  }

  private func nvPublic(_ command: [UInt8]) -> [UInt8] {
    guard command.count == 14 else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    guard let raw = tpmBE(command, 10, 4), let index = nvIndex(raw) else {
      return Self.failure(Self.parameterError(Self.rcHandle, 1))
    }
    var body: [UInt8] = []
    let publicArea = index.publicArea()
    tpmAppendBE(&body, UInt64(publicArea.count), 2)
    body.append(contentsOf: publicArea)
    body.append(contentsOf: index.name())
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  private mutating func nvRead(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 23 else { return Self.failure(Self.rcInsufficient) }
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4),
      let index = nvIndex(rawIndex)
    else { return Self.failure(Self.parameterError(Self.rcHandle, 1)) }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard nvAuthorized(index, authHandle: authHandle, password: session.password, write: false)
    else { return Self.failure(Self.rcNVAuthorization) }
    guard session.end + 4 == command.count, let size = tpmBE(command, session.end, 2),
      let offset = tpmBE(command, session.end + 2, 2)
    else { return Self.failure(Self.parameterError(Self.rcSize, 2)) }
    if index.attributes & VirtualTPMNVIndex.readLocked != 0 { return Self.failure(Self.rcNVLocked) }
    if index.attributes & VirtualTPMNVIndex.written == 0 {
      return Self.failure(Self.rcNVUninitialized)
    }
    guard size != 0, size <= UInt64(index.data.count),
      offset <= UInt64(index.data.count) - size
    else { return Self.failure(Self.parameterError(Self.rcNVRange, 2)) }
    guard size <= UInt64(Self.nvBufferLimit) else {
      return Self.failure(Self.parameterError(Self.rcValue, 1))
    }
    var body: [UInt8] = []
    tpmAppendBE(&body, size, 2)
    body.append(contentsOf: index.data[Int(offset)..<Int(offset + size)])
    return Self.success(tag: 0x8002, body: body, sessions: true)
  }

  private mutating func nvWrite(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 23 else { return Self.failure(Self.rcInsufficient) }
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4),
      var index = nvIndex(rawIndex)
    else { return Self.failure(Self.parameterError(Self.rcHandle, 1)) }
    if index.type == VirtualTPMNVIndex.counter || index.attributes & VirtualTPMNVIndex.writeLocked != 0
    {
      return Self.failure(Self.rcNVLocked)
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard nvAuthorized(index, authHandle: authHandle, password: session.password, write: true)
    else { return Self.failure(Self.rcNVAuthorization) }
    guard session.end + 4 <= command.count, let size = tpmBE(command, session.end, 2),
      size != 0, size <= UInt64(Self.nvBufferLimit),
      session.end + 2 + Int(size) + 2 == command.count,
      let offset = tpmBE(command, session.end + 2 + Int(size), 2),
      size <= UInt64(index.data.count), offset <= UInt64(index.data.count) - size
    else { return Self.failure(Self.parameterError(Self.rcNVRange, 2)) }
    if index.attributes & VirtualTPMNVIndex.writeAll != 0,
      offset != 0 || Int(size) != index.data.count
    {
      return Self.failure(Self.parameterError(Self.rcValue, 2))
    }
    index.write(command[(session.end + 2)..<(session.end + 2 + Int(size))], at: Int(offset))
    nv[index.index] = index
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  private mutating func nvIncrement(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 18 else { return Self.failure(Self.rcInsufficient) }
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4),
      var index = nvIndex(rawIndex)
    else { return Self.failure(Self.parameterError(Self.rcHandle, 1)) }
    if index.type != VirtualTPMNVIndex.counter || index.attributes & VirtualTPMNVIndex.writeLocked != 0
    {
      return Self.failure(Self.rcNVLocked)
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end == command.count,
      nvAuthorized(index, authHandle: authHandle, password: session.password, write: true)
    else { return Self.failure(Self.rcNVAuthorization) }
    index.increment()
    nv[index.index] = index
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// TPM2_NV_WriteLock and TPM2_NV_ReadLock. Locking is deliberately exact
  /// authorization work rather than a host-side convenience toggle: the
  /// first handle must independently have write or read authority over the
  /// index, the index must have defined the matching until-restart or
  /// defined-write lock behavior, and locking an already locked index is a
  /// successful no-op. Once locked, ordinary write/read authorization is
  /// checked by the existing operation paths and refuses the command before
  /// any byte or counter changes.
  private mutating func nvLock(_ command: [UInt8], write: Bool) -> [UInt8] {
    guard command.count >= 18 else { return Self.failure(Self.rcInsufficient) }
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4),
      var index = nvIndex(rawIndex)
    else { return Self.failure(Self.parameterError(Self.rcHandle, 1)) }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end == command.count,
      nvAuthorized(index, authHandle: authHandle, password: session.password, write: write)
    else { return Self.failure(Self.rcNVAuthorization) }
    let lockBit = write ? VirtualTPMNVIndex.writeLocked : VirtualTPMNVIndex.readLocked
    if index.attributes & lockBit == 0 {
      let authority = write
        ? VirtualTPMNVIndex.writeDefine | VirtualTPMNVIndex.writeUntilRestart
        : VirtualTPMNVIndex.readUntilRestart
      guard index.attributes & authority != 0 else {
        return Self.failure(Self.parameterError(Self.rcHandle, 2))
      }
      index.lock(write: write)
      nv[index.index] = index
    }
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// The state a stopped machine's record holds (§24.4): the PCRs, those a
  /// Shutdown(STATE) saved, the NV indexes' attributes and contents, generated
  /// hierarchy proof secrets and whether the TPM has had its post-reset
  /// Startup. The inventory of indexes and platform authorization are machine
  /// configuration and are not in it.
  func encodeState(into out: inout StateWriter) {
    out.put(initialized)
    out.put(tested)
    out.put(UInt64(pcrUpdateCounter), 4)
    for pcr in pcrs { out.bytes += pcr }
    out.put(savedPcrs != nil)
    for pcr in savedPcrs ?? [] { out.bytes += pcr }
    out.put(UInt64(nv.count), 1)
    for key in nv.keys.sorted() { nv[key]!.encodeState(into: &out) }
    out.put(UInt64(hierarchyProofs.count), 1)
    for key in hierarchyProofs.keys.sorted() {
      out.put(UInt64(key), 4)
      out.bytes += hierarchyProofs[key]!
    }
    let clockEvidence = clockReading()
    out.put(clockEvidence.clock, 8)
    out.put(timeReading(), 8)
    out.put(clockEvidence.safe)
    out.put(UInt64(resetCount), 4)
    out.put(UInt64(restartCount), 4)
  }

  /// Take a recorded state whole, or leave the TPM as it was: false for a
  /// record of a TPM with other indexes than this one's.
  mutating func restoreState(from reader: inout StateReader) -> Bool {
    func bank(_ reader: inout StateReader) -> [[UInt8]] {
      (0..<Self.pcrCount).map { _ in (0..<32).map { _ in UInt8(reader.take(1)) } }
    }
    let wasInitialized = reader.flag()
    let wasTested = reader.flag()
    let counter = UInt32(reader.take(4))
    let recorded = bank(&reader)
    let saved = reader.flag() ? bank(&reader) : nil
    guard Int(reader.take(1)) == nv.count, !reader.failed else { return false }
    var indexes = nv
    for _ in 0..<nv.count {
      let key = UInt32(reader.take(4))
      let attributes = UInt32(reader.take(4))
      let data = reader.counted()
      guard !reader.failed, var index = indexes[key],
        index.restoreState(attributes: attributes, data: data)
      else { return false }
      indexes[key] = index
    }
    guard !reader.failed else { return false }
    let proofCount = Int(reader.take(1))
    guard proofCount <= 3 else { return false }
    var proofs: [UInt32: [UInt8]] = [:]
    for _ in 0..<proofCount {
      let hierarchy = UInt32(reader.take(4))
      guard [UInt32(0x4000_0001), 0x4000_000b, 0x4000_000c].contains(hierarchy),
        proofs[hierarchy] == nil, !reader.failed
      else { return false }
      proofs[hierarchy] = (0..<32).map { _ in UInt8(reader.take(1)) }
    }
    guard !reader.failed, proofs.values.allSatisfy({ $0.count == 32 }) else { return false }
    let recordedClock = reader.take(8)
    let recordedTime = reader.take(8)
    let recordedSafe = reader.flag()
    let recordedResetCount = UInt32(reader.take(4))
    let recordedRestartCount = UInt32(reader.take(4))
    guard !reader.failed, recordedResetCount != 0 else { return false }
    initialized = wasInitialized
    tested = wasTested
    pcrUpdateCounter = counter
    pcrs = recorded
    savedPcrs = saved
    nv = indexes
    hierarchyProofs = proofs
    let anchor = clock.monotonicNanoseconds()
    clockAnchorNanoseconds = anchor
    clockLogicalMilliseconds = recordedClock
    timeAnchorNanoseconds = anchor
    timeLogicalMilliseconds = recordedTime
    clockSafe = recordedSafe
    resetCount = recordedResetCount
    restartCount = recordedRestartCount
    return true
  }

  /// The machine owner's architectural `_TPM_Init` reset boundary. Reset does
  /// not itself choose CLEAR or STATE: it makes the TPM uninitialized again so
  /// only the next TPM2_Startup can select which shutdown state, if any,
  /// resumes. The monotonic clock continues across reset, while resetCount
  /// advances and restartCount returns to zero. TPMS_TIME_INFO.time starts
  /// here, before the following Startup, as the architecture's power/reset
  /// uptime does.
  public mutating func machineReset() {
    initialized = false
    tested = false
    if resetCount != UInt32.max { resetCount += 1 }
    restartCount = 0
    timeLogicalMilliseconds = 0
    timeAnchorNanoseconds = clock.monotonicNanoseconds()
  }

  /// Execute one complete TPM command buffer. The result is always one complete
  /// response buffer; transport truncation is the FIFO layer's responsibility,
  /// never silent partial execution.
  public mutating func execute(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 10, command.count <= Self.commandLimit else {
      return Self.failure(Self.rcCommandSize)
    }
    guard let tag64 = tpmBE(command, 0, 2), tag64 == 0x8001 || tag64 == 0x8002 else {
      return Self.failure(Self.rcBadTag)
    }
    let tag = UInt16(tag64)
    guard tpmBE(command, 2, 4) == UInt64(command.count), let code64 = tpmBE(command, 6, 4) else {
      return Self.failure(Self.rcCommandSize)
    }
    let code = UInt32(code64)
    let sessions = tag == 0x8002
    if code == 0x144 {  // TPM2_Startup
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      guard command.count == 12 else { return Self.failure(Self.rcCommandSize) }
      if initialized { return Self.failure(Self.rcInitialize) }
      guard let mode = tpmBE(command, 10, 2), mode == 0 || mode == 1 else {
        return Self.failure(Self.parameterError(Self.rcValue, 1))
      }
      if mode == 0 {
        pcrs = Self.initialPcrs()
        restartCount = 0
        for (handle, var index) in nv {
          index.resetForRestart()
          nv[handle] = index
        }
      } else {
        guard let saved = savedPcrs else { return Self.failure(Self.rcNVUninitialized) }
        pcrs = saved
        restartCount &+= 1
      }
      initialized = true
      tested = false
      pcrUpdateCounter &+= 1
      return Self.success(tag: tag, body: [], sessions: false)
    }
    guard initialized else { return Self.failure(Self.rcInitialize) }
    switch code {
    case 0x13c:
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return pcrEvent(command)
    case 0x13d:
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return pcrReset(command)
    case 0x145:  // TPM2_Shutdown
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      guard command.count == 12, let mode = tpmBE(command, 10, 2), mode == 0 || mode == 1 else {
        return Self.failure(Self.parameterError(Self.rcValue, 1))
      }
      // Shutdown preserves or discards state; it is not the machine reset
      // (_TPM_Init) that alone permits another Startup. The TPM remains
      // initialized until the machine object itself is reset or recreated.
      savedPcrs = mode == 1 ? pcrs : nil
      return Self.success(tag: tag, body: [], sessions: false)
    case 0x143:  // TPM2_SelfTest; the fixed profile has no deferred test state.
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      guard command.count == 11, command[10] <= 1 else {
        return Self.failure(Self.parameterError(Self.rcValue, 1))
      }
      tested = true
      return Self.success(tag: tag, body: [], sessions: false)
    case 0x182:
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return extend(command)
    case 0x17e:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return readPcrs(command)
    case 0x17b:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return random(command)
    case 0x17c:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return testResult(command)
    case 0x178:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return clockRead(command)
    case 0x17d:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return hashCommand(command)
    case 0x17a:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return capability(command)
    case 0x169:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return nvPublic(command)
    case 0x138:
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvLock(command, write: true)
    case 0x14e:
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvRead(command)
    case 0x14f:
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvLock(command, write: false)
    case 0x137:
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvWrite(command)
    case 0x134:
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvIncrement(command)
    default:
      return Self.failure(Self.rcCommandCode)
    }
  }
}
