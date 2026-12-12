// A bounded TPM 2.0 measured-boot device for one VM. The implemented profile
// is a SHA-256 PCR bank, exact PCR extend/event/reset behavior, one-shot
// SHA-256 hashing, the hash/event sequence object family with exact
// completion tickets and a bounded transient inventory, TPM-controlled
// entropy, exact fractional monotonic clock evidence with provision-authorized
// clock setting and rate control, permanent-hierarchy authorization rotation,
// dictionary-attack protection with powered-time self-healing, capability
// discovery, self-test evidence, machine-provisioned persistent attestation
// keys with exact TPM2_ReadPublic, TPM2_Certify, TPM2_GetTime, TPM2_Quote and
// TPM2_NV_Certify evidence, and the ordinary/counter/bits/extend NV commands
// used by Tarwin's boot chain, including authorized read/write locking and
// exact reset-boundary NV behavior. Unsupported TPM commands receive the
// architectural TPM_RC_COMMAND_CODE rather than being approximated. Host
// entropy, monotonic time, attestation-key custody, initial platform
// authorization and NV authorization values are machine
// inputs; the device never synthesizes any of them.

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

/// One asymmetric signature scheme this TPM profile can request of a
/// provisioned attestation key. The selectors are TPM_ALG_RSASSA,
/// TPM_ALG_RSAPSS and TPM_ALG_ECDSA with one of the SHA-2 hash selectors
/// admitted by Tarwin's canonical attestation evidence. Scheme-specific key
/// mathematics remains inside the key provider; the device validates and
/// transports only the exact TPMT_SIGNATURE encoding.
public struct VirtualTPMSignatureScheme: Equatable, Sendable {
  public let algorithm: UInt16
  public let hash: UInt16

  public init?(algorithm: UInt16, hash: UInt16) {
    guard algorithm == 0x0014 || algorithm == 0x0016 || algorithm == 0x0018,
      hash == 0x000b || hash == 0x000c || hash == 0x000d
    else { return nil }
    self.algorithm = algorithm
    self.hash = hash
  }
}

/// The hierarchy in which a provisioned attestation key resides. Hierarchy
/// placement is not encoded in TPMT_PUBLIC, yet it is observable in Quote:
/// owner-hierarchy keys receive privacy obfuscation of firmware and counter
/// evidence while endorsement and platform hierarchy keys do not.
public enum VirtualTPMAttestationKeyHierarchy: UInt8, Sendable {
  case owner = 0x01
  case endorsement = 0x0b
  case platform = 0x0c
}

/// One persistent attestation key provisioned with the VM image. The device
/// never mints or extracts key material: the machine owner composes key
/// custody behind this object, exactly as it composes entropy, clock and
/// platform credentials. `publicArea` is the marshalled TPMT_PUBLIC payload
/// without its outer TPM2B length. Its name algorithm must be SHA-256, the
/// one object-name hash in this machine profile. `qualifiedName` is the
/// complete TPM2B_NAME byte string (including its outer length) that the key
/// has in `hierarchy`. The signer receives the complete marshalled
/// TPMS_ATTEST and returns the complete marshalled TPMT_SIGNATURE; nil is a
/// signing-service failure, never a partial signature. The qualifying data
/// is already inside that attestation, so normal RSASSA/RSAPSS/ECDSA signing
/// treats the marshalled attestation as the message input.
public protocol VirtualTPMAttestationKey: AnyObject {
  var handle: UInt32 { get }
  var hierarchy: VirtualTPMAttestationKeyHierarchy { get }
  var authorization: [UInt8] { get }
  var publicArea: [UInt8] { get }
  var qualifiedName: [UInt8] { get }
  var defaultScheme: VirtualTPMSignatureScheme? { get }
  func supports(_ scheme: VirtualTPMSignatureScheme) -> Bool
  func signAttestation(
    _ attestation: [UInt8], scheme: VirtualTPMSignatureScheme
  ) -> [UInt8]?
}

/// An immutable attestation-key adapter over a machine owner's signing
/// service. The public facts and authorization value are fixed at machine
/// composition; the closure is the private-key custody boundary and may be
/// called on the machine lane. Because VM configurations and host key
/// services can cross concurrency domains, the closure is Sendable: any
/// mutable keyring state it uses must carry its own synchronization.
public final class VirtualTPMAttestationKeyProvider: VirtualTPMAttestationKey, Sendable {
  public let handle: UInt32
  public let hierarchy: VirtualTPMAttestationKeyHierarchy
  public let authorization: [UInt8]
  public let publicArea: [UInt8]
  public let qualifiedName: [UInt8]
  public let defaultScheme: VirtualTPMSignatureScheme?
  public let supportedSchemes: [VirtualTPMSignatureScheme]
  private let signer: @Sendable ([UInt8], VirtualTPMSignatureScheme) -> [UInt8]?

  public init(
    handle: UInt32, hierarchy: VirtualTPMAttestationKeyHierarchy, authorization: [UInt8],
    publicArea: [UInt8], qualifiedName: [UInt8],
    defaultScheme: VirtualTPMSignatureScheme?, supportedSchemes: [VirtualTPMSignatureScheme],
    signer: @escaping @Sendable ([UInt8], VirtualTPMSignatureScheme) -> [UInt8]?
  ) {
    self.handle = handle
    self.hierarchy = hierarchy
    self.authorization = authorization
    self.publicArea = publicArea
    self.qualifiedName = qualifiedName
    self.defaultScheme = defaultScheme
    self.supportedSchemes = supportedSchemes
    self.signer = signer
  }

  public func supports(_ scheme: VirtualTPMSignatureScheme) -> Bool {
    supportedSchemes.contains(scheme)
  }

  public func signAttestation(
    _ attestation: [UInt8], scheme: VirtualTPMSignatureScheme
  ) -> [UInt8]? {
    guard supports(scheme) else { return nil }
    return signer(attestation, scheme)
  }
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
  // Authorization values compare with trailing zero bytes removed. The
  // comparison itself remains length-agnostic: a padded form of the held
  // value is the same credential, while any nonzero difference is not.
  var leftCount = left.count
  var rightCount = right.count
  while leftCount > 0, left[leftCount - 1] == 0 { leftCount -= 1 }
  while rightCount > 0, right[rightCount - 1] == 0 { rightCount -= 1 }
  var difference = leftCount == rightCount ? 0 : 1
  let count = max(leftCount, rightCount)
  for i in 0..<count {
    let a: UInt8 = i < leftCount ? left[i] : 0
    let b: UInt8 = i < rightCount ? right[i] : 0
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
  /// TPM2_NV_GlobalWriteLock write-locks every index with this bit.
  public static let globalLock: UInt32 = 0x0000_8000
  /// The index may be write-locked until the next TPM reset boundary.
  public static let writeUntilRestart: UInt32 = 0x0000_4000
  /// The contents and written bit are discarded at the next TPM reset boundary.
  public static let clearAtRestart: UInt32 = 0x0800_0000
  /// The index may be read-locked until the next TPM reset boundary.
  public static let readUntilRestart: UInt32 = 0x8000_0000
  public static let noDA: UInt32 = 0x0200_0000
  public static let ppWrite: UInt32 = 0x0000_0001
  public static let ownerWrite: UInt32 = 0x0000_0002
  public static let authWrite: UInt32 = 0x0000_0004
  public static let ppRead: UInt32 = 0x0001_0000
  public static let ownerRead: UInt32 = 0x0002_0000
  public static let authRead: UInt32 = 0x0004_0000

  public let index: UInt32
  public private(set) var attributes: UInt32
  public private(set) var data: [UInt8]
  private let authorization: [UInt8]

  /// TPM_NT_BITS: a 64-bit bit field, written only through TPM2_NV_SetBits.
  public static let bits: UInt32 = 2
  /// TPM_NT_EXTEND: a hash chain of the index's digest size, written only
  /// through TPM2_NV_Extend.
  public static let extend: UInt32 = 4

  public init?(index: UInt32, attributes: UInt32, data: [UInt8], authorization: [UInt8]) {
    let type = (attributes >> 4) & 0xf
    guard index >> 24 == 1,
      type == Self.ordinary || type == Self.counter || type == Self.bits || type == Self.extend,
      attributes & 0x0000_0300 == 0, attributes & 0x01f0_0000 == 0,
      authorization.count <= 64, data.count <= 2048,
      type != Self.counter || data.count == 8,
      type != Self.counter || attributes & 0x0000_1000 == 0,
      type != Self.bits || data.count == 8,
      // The extend type hashes with the one implemented bank, so its storage
      // is exactly one SHA-256 digest.
      type != Self.extend || data.count == 32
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

  /// TPM2_NV_SetBits's whole effect on a bit-field index: the mask's set
  /// bits join the stored ones.
  mutating func orBits(_ mask: ArraySlice<UInt8>) {
    if attributes & Self.written == 0 { data = [UInt8](repeating: 0, count: data.count) }
    for (i, byte) in mask.enumerated() { data[i] |= byte }
    attributes |= Self.written
  }

  /// TPM2_NV_Extend's whole effect on a hash-chain index: the new contents
  /// are the digest of the old ones concatenated with the extend data.
  mutating func extendChain(with bytes: ArraySlice<UInt8>) {
    var input = attributes & Self.written == 0 ? [UInt8](repeating: 0, count: data.count) : data
    input.append(contentsOf: bytes)
    data = TPM2SHA256.hash(input)
    attributes |= Self.written
  }

  /// Set the read or write lock bit through the index's owned mutation
  /// surface. Authorization and whether locking is meaningful are decided by
  /// the TPM command implementation, never by host storage.
  mutating func lock(write: Bool) {
    attributes |= write ? Self.writeLocked : Self.readLocked
  }

  /// The non-volatile effects of the TPM reset that a Startup(CLEAR)
  /// follows. Read locks always reopen. CLEAR_STCLEAR makes the index
  /// unwritten without erasing the storage underneath it, and a write lock
  /// then persists only for a written TPMA_NV_WRITEDEFINE index — locking an
  /// unwritten index can never strand it permanently.
  mutating func resetForRestart() {
    attributes &= ~Self.readLocked
    if attributes & Self.clearAtRestart != 0 { attributes &= ~Self.written }
    if attributes & Self.written == 0 || attributes & Self.writeDefine == 0 {
      attributes &= ~Self.writeLocked
    }
  }
}

private struct VirtualTPMPasswordSession {
  let end: Int
  let password: [UInt8]
}

private struct VirtualTPMTwoPasswordSessions {
  let first: VirtualTPMPasswordSession
  let second: VirtualTPMPasswordSession
  let end: Int
}

private enum VirtualTPMTwoSessionParse {
  case success(VirtualTPMTwoPasswordSessions)
  case failure(UInt32)
}

/// One loaded hash or event sequence object. Sequence objects are transient
/// TPM state with handles in the transient range: they end with the command
/// that completes or flushes them, at Shutdown and at the machine reset
/// boundary, and a stopped machine's record carries them whole because a
/// guest mid-measurement can observe their loss. HMAC sequences are outside
/// this profile because they are started only through a keyed-hash object;
/// the object layer itself is outside the profile.
private struct VirtualTPMSequence {
  /// The bounded transient-object inventory. A fixed slot count keeps
  /// handle allocation constant-work and makes TPM_RC_OBJECT_MEMORY a
  /// deliberate answer rather than host-memory fate.
  static let slotCount = 4
  static let firstHandle: UInt32 = 0x8000_0000

  /// An event sequence: started with TPM_ALG_NULL, completed only through
  /// TPM2_EventSequenceComplete.
  var event: Bool
  /// The sequence object's authValue. TPM2_HashSequenceStart assigns it to
  /// hash and event sequences alike, and every use of the object authorizes
  /// against exactly these bytes.
  var auth: [UInt8]
  var hasher: TPM2SHA256
  /// The first message bytes, at most four: the TPM_GENERATED prefix test
  /// that decides whether a completion ticket can vouch for the digest.
  var prefix: [UInt8]
  /// Whether a SequenceUpdate or completion buffer has been presented. The
  /// architecture intentionally does not accumulate the sign-safety test
  /// across several calls: if that first buffer has fewer than four bytes,
  /// the digest is unsafe no matter what later bytes are.
  var firstBufferSeen = false
  var firstBufferTooShort = false

  mutating func update(_ bytes: ArraySlice<UInt8>) {
    if !firstBufferSeen {
      firstBufferSeen = true
      firstBufferTooShort = bytes.count < 4
    }
    if prefix.count < 4 {
      let take = min(4 - prefix.count, bytes.count)
      prefix.append(contentsOf: bytes.prefix(take))
    }
    hasher.add(Array(bytes))
  }

  /// The completed message digest.
  func result() -> [UInt8] {
    var copy = hasher
    return copy.finish()
  }
}

/// The immutable machine-image facts of one provisioned attestation key,
/// plus the signing object that owns its private key custody. Copying the
/// public facts at composition prevents a mutable host object from changing
/// the handle, authorization or object name beneath a machine snapshot or
/// migration while still letting the signer hold private-key state.
private struct VirtualTPMProvisionedAttestationKey {
  let handle: UInt32
  let hierarchy: VirtualTPMAttestationKeyHierarchy
  let authorization: [UInt8]
  let publicArea: [UInt8]
  let name: [UInt8]
  let qualifiedName: [UInt8]
  let defaultScheme: VirtualTPMSignatureScheme?
  let signer: any VirtualTPMAttestationKey
}

private enum VirtualTPMSessionParse {
  case success(VirtualTPMPasswordSession)
  case failure(UInt32)
}

private enum VirtualTPMProvisionedParse {
  case success(Int)
  case failure(UInt32)
}

private enum VirtualTPMSchemeParse {
  case success(VirtualTPMSignatureScheme)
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
  private static let rcAuthUnavailable: UInt32 = 0x12f
  private static let rcAuthFail: UInt32 = 0x8e
  private static let rcNonce: UInt32 = 0x8f
  private static let rcBadAuth: UInt32 = 0xa2
  private static let rcNVUninitialized: UInt32 = 0x14a
  private static let rcNeedsTest: UInt32 = 0x153
  private static let rcLocality: UInt32 = 0x907
  private static let rcBadTag: UInt32 = 0x01e
  private static let rcAttributes: UInt32 = 0x82
  private static let rcHash: UInt32 = 0x83
  private static let rcValue: UInt32 = 0x84
  private static let rcHierarchy: UInt32 = 0x85
  private static let rcMode: UInt32 = 0x89
  private static let rcHandle: UInt32 = 0x8b
  private static let rcScheme: UInt32 = 0x92
  private static let rcSize: UInt32 = 0x95
  private static let rcInsufficient: UInt32 = 0x9a
  private static let rcObjectMemory: UInt32 = 0x902
  private static let rcLockout: UInt32 = 0x921
  private static let objectNoDA: UInt32 = 0x400

  private let entropy: any VirtualTPMEntropySource
  private let clock: any VirtualTPMClockSource
  /// Current permanent-entity credentials. Owner, endorsement and lockout
  /// start empty by the TPM provisioning rules; platform starts as the
  /// machine input. TPM2_HierarchyChangeAuth rotates these values, and they
  /// persist across Startup and Shutdown exactly as other nonvolatile
  /// hierarchy state does.
  private var ownerAuthorization: [UInt8] = []
  private var endorsementAuthorization: [UInt8] = []
  private var lockoutAuthorization: [UInt8] = []
  private var platformAuthorization: [UInt8]
  /// Host monotonic time at the last snapshot/restore or construction anchor,
  /// plus the guest-visible logical clock value at that anchor. Keeping the
  /// logical value separate is what lets migration move the host epoch while
  /// the guest clock still never retreats.
  private var clockAnchorNanoseconds: UInt64
  private var clockLogicalMilliseconds: UInt64
  /// The unconsumed scaled fraction below one millisecond, in units of
  /// 10^-12 milliseconds. With one million units per host nanosecond at the
  /// nominal rate, carrying this exact remainder means frequent ClockRead
  /// integration points cannot freeze or quantize away sub-millisecond
  /// progress. The same representation makes a rate change begin exactly at
  /// its command boundary without losing either side's fractional phase.
  private var clockMillisecondFractionUnits: UInt64 = 0
  /// TPMS_TIME_INFO.time is uptime since the architectural _TPM_Init
  /// power/reset boundary. It is deliberately independent of Clock, which is
  /// the powered evidence clock carried across that boundary. Both are logical
  /// values re-anchored at snapshot and migration rather than reinterpreted
  /// host epochs.
  private var timeAnchorNanoseconds: UInt64
  private var timeLogicalMilliseconds: UInt64
  private var timeMillisecondFractionUnits: UInt64 = 0
  /// The current signed clock-rate adjustment in parts per million. The
  /// adjustment is additive in the architecture's fine/medium/coarse steps:
  /// a faster step and the same-sized slower step cancel exactly. tvmm's
  /// minimum representable step is one part per million, its medium step the
  /// reference-recommended 0.1 percent and its coarse step one percent. The
  /// ±15 percent bound is the architecture's required nominal accuracy, so a
  /// command that would cross it has no effect.
  private var rateAdjustmentPpm = 0
  /// Once the host's monotonic-clock contract is violated or the logical
  /// clock saturates, evidence already reported cannot be proven unique again.
  /// The unsafe indication therefore latches for the lifetime of the chip.
  private var clockSafe = true
  private var resetCount: UInt32 = 1
  private var restartCount: UInt32 = 0
  private var pcrs: [[UInt8]]
  private var savedPcrs: [[UInt8]]?
  private var nv: [UInt32: VirtualTPMNVIndex]
  private let attestationKeys: [UInt32: VirtualTPMProvisionedAttestationKey]
  /// The vendor evidence value TPM2_Quote places in TPMS_ATTEST. It is a
  /// machine-image constant, not synthesized from host time or entropy.
  private let firmwareVersion: UInt64
  private var initialized = false
  private var tested = false
  private var pcrUpdateCounter: UInt32 = 0
  /// Lazily generated SHA-256 proof secrets, one per non-NULL hierarchy. They
  /// are TPM state once generated because previously issued hash-check tickets
  /// must remain verifiable across snapshot and migration.
  private var hierarchyProofs: [UInt32: [UInt8]] = [:]
  /// The loaded sequence objects by their transient handle. Bounded by
  /// `VirtualTPMSequence.slotCount`; empty at construction, at every reset
  /// boundary and after every Shutdown.
  private var sequences: [UInt32: VirtualTPMSequence] = [:]
  /// Dictionary-attack state is persistent machine state, exactly as the
  /// reference profile's manufacturing defaults: three unexpired failures,
  /// one thousand seconds per self-healing step and one thousand seconds of
  /// lockoutAuth recovery. `failedTries` counts authorization failures of
  /// objects and NV indexes whose noDA/NO_DA attribute is clear. PCRs,
  /// sequences and permanent entities other than TPM_RH_LOCKOUT are exempt.
  /// The timers use the powered-time lane formed by TPMS_TIME_INFO.time plus
  /// the orderly-reset offset below. Unlike TPMS_CLOCK_INFO.clock, that lane
  /// cannot be moved by ClockSet; unlike uptime alone, an orderly reset can
  /// carry already accumulated continuous-power time forward. It is not wall
  /// time and does not advance while a snapshot or migration has the chip
  /// stopped, which is the continuous-power interval the architecture means.
  private var dictionaryAttackFailedTries: UInt32 = 0
  private var dictionaryAttackMaxTries: UInt32 = 3
  private var dictionaryAttackRecoveryTime: UInt32 = 1000
  private var dictionaryAttackLockoutRecovery: UInt32 = 1000
  private var dictionaryAttackLockoutAuthEnabled = true
  private var dictionaryAttackSelfHealMilliseconds: UInt64 = 0
  private var dictionaryAttackLockoutMilliseconds: UInt64 = 0
  /// Powered time accumulated before the current uptime lane. A non-orderly
  /// reset discards it, while an orderly reset carries it exactly as the
  /// reference implementation's subtraction of the Shutdown STATE/CLEAR time
  /// from its DA timer anchors does.
  private var poweredTimeOffsetMilliseconds: UInt64 = 0
  /// Powered time at the successful Shutdown that produced the current
  /// orderly indication. The reference carries only that saved Time value
  /// across reset, not any read-only interval that elapsed after Shutdown.
  private var orderlyShutdownPoweredMilliseconds: UInt64 = 0
  /// The persistent orderly-shutdown indication. Manufacturing starts in the
  /// architectural Shutdown(CLEAR) state; the first successful Startup
  /// consumes it and every later power cycle without a new orderly Shutdown
  /// is a DA failure at Startup. Commands that make volatile state diverge
  /// from the state Shutdown saved clear the indication again.
  private var orderlyShutdownMode: UInt16? = 0

  /// `indexes` are the complete persistent NV inventory for this VM image.
  /// `entropy` and `clock` are VM-scoped machine inputs: entropy supplies all
  /// randomness and clock supplies the monotonic epoch beneath TPM2_ClockRead.
  /// At most eight indexes keep enumeration and snapshot validation bounded;
  /// duplicate indexes, inconsistent inventory or overlong platform
  /// authorization refuse machine composition.
  public init?(
    entropy: any VirtualTPMEntropySource, clock: any VirtualTPMClockSource,
    platformAuthorization: [UInt8], indexes: [VirtualTPMNVIndex],
    attestationKeys keys: [any VirtualTPMAttestationKey] = [], firmwareVersion: UInt64 = 0
  ) {
    guard platformAuthorization.count <= 64, indexes.count <= 8, keys.count <= 8 else { return nil }
    var map: [UInt32: VirtualTPMNVIndex] = [:]
    for index in indexes {
      guard map[index.index] == nil else { return nil }
      map[index.index] = index
    }
    var keyMap: [UInt32: VirtualTPMProvisionedAttestationKey] = [:]
    for key in keys {
      let publicArea = key.publicArea
      let qualifiedName = key.qualifiedName
      let objectAttributes = tpmBE(publicArea, 4, 4) ?? 0
      guard key.handle >> 24 == 0x81, keyMap[key.handle] == nil,
        key.authorization.count <= 64,
        publicArea.count >= 8, publicArea.count <= 1024,
        // TPMT_PUBLIC begins with its object type, nameAlg and object
        // attributes. Attestation objects are RSA or ECC signing keys named
        // by this profile's SHA-256 bank. Because password sessions authorize
        // their authValue in this profile, both sign and userWithAuth must be
        // architectural object attributes rather than provider conventions.
        publicArea[0] == 0, publicArea[1] == 0x01 || publicArea[1] == 0x23,
        publicArea[2] == 0, publicArea[3] == 0x0b,
        objectAttributes & 0x0004_0040 == 0x0004_0040,
        // TPMA_OBJECT reserved bits are architectural zero bits. A
        // provisioned object is evidence, not a template leniency case, so
        // nonzero padding is not a benign machine-input variation.
        objectAttributes & 0xfff0_f309 == 0,
        // A restricted key that both decrypts and signs is invalid, and an
        // unrestricted key with both usages must carry scheme NULL. A
        // restricted signing key must instead name one concrete signing
        // scheme; otherwise Quote has no unrestricted external-digest rule
        // from which a caller-selected scheme could be chosen.
        objectAttributes & 0x0003_0000 != 0x0003_0000,
        Self.validAttestationPublicAreaStructure(publicArea),
        // The qualified signer is a complete TPM2B_NAME: outer length 34,
        // SHA-256 algorithm selector and one digest. Its cryptographic
        // binding to the provisioning hierarchy is the key provider's
        // machine-input contract, not something the device can re-derive
        // without modeling the hierarchy's keys.
        qualifiedName.count == 36, qualifiedName[0] == 0, qualifiedName[1] == 34,
        qualifiedName[2] == 0, qualifiedName[3] == 0x0b
      else { return nil }
      var name: [UInt8] = []
      tpmAppendBE(&name, 34, 2)
      tpmAppendBE(&name, 0x000b, 2)
      name.append(contentsOf: TPM2SHA256.hash(publicArea))
      // The object scheme inside TPMT_PUBLIC is the attestation key's only
      // default scheme. A provider-supplied copy is accepted solely as the
      // custody interface's evidence of that same fact; disagreement would
      // make TPM2_Quote choose evidence the public object does not describe.
      let objectScheme = Self.attestationPublicAreaScheme(publicArea)
      if objectAttributes & 0x0002_0000 != 0, objectScheme != nil { return nil }
      if objectAttributes & 0x0001_0000 != 0, objectScheme == nil { return nil }
      guard key.defaultScheme == objectScheme else { return nil }
      if let scheme = key.defaultScheme {
        guard Self.signatureScheme(scheme, matchesObjectType: publicArea[1]), key.supports(scheme)
        else { return nil }
      }
      keyMap[key.handle] = VirtualTPMProvisionedAttestationKey(
        handle: key.handle, hierarchy: key.hierarchy, authorization: key.authorization,
        publicArea: publicArea, name: name, qualifiedName: qualifiedName,
        defaultScheme: key.defaultScheme, signer: key)
    }
    self.entropy = entropy
    self.clock = clock
    self.platformAuthorization = platformAuthorization
    attestationKeys = keyMap
    self.firmwareVersion = firmwareVersion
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

  /// Elapsed whole milliseconds and the exact scaled sub-millisecond
  /// remainder between one logical anchor and the host clock, clamped rather
  /// than allowed to retreat if the host violates the monotonic-clock
  /// contract. One millisecond is 10^12 scaled units: a host nanosecond adds
  /// 1,000,000 + ppm units, so every in-profile rate step is an exact integer
  /// and no integration point ever discards fractional progress.
  private static func elapsedMilliseconds(
    from anchor: UInt64, logical: UInt64, fractionUnits: UInt64, now: UInt64,
    rateAdjustmentPpm: Int
  ) -> (value: UInt64, fractionUnits: UInt64, hostFailure: Bool) {
    let backwards = now < anchor
    let delta = backwards ? UInt64(0) : now - anchor
    let numerator = UInt64(1_000_000 + rateAdjustmentPpm)
    let scaled = UInt128(delta) * UInt128(numerator) + UInt128(fractionUnits)
    let unitsPerMillisecond = UInt128(1_000_000_000_000)
    let quotient = scaled / unitsPerMillisecond
    let remainder = UInt64(scaled % unitsPerMillisecond)
    let intervalSaturated = quotient > UInt128(UInt64.max)
    let elapsed = intervalSaturated ? UInt64.max : UInt64(quotient)
    let (sum, overflow) = logical.addingReportingOverflow(elapsed)
    let saturated = intervalSaturated || overflow
    return (
      saturated ? UInt64.max : sum, saturated ? 0 : remainder,
      backwards || saturated)
  }

  /// The current TPMS_CLOCK_INFO.clock in milliseconds. Construction,
  /// snapshot and migration re-anchor the value; they never reinterpret host
  /// epochs as guest time. A host-clock contract violation or saturation is
  /// latched: evidence already reported cannot become provably unique again.
  private func clockReading() -> (clock: UInt64, safe: Bool) {
    let reading = Self.elapsedMilliseconds(
      from: clockAnchorNanoseconds, logical: clockLogicalMilliseconds,
      fractionUnits: clockMillisecondFractionUnits,
      now: clock.monotonicNanoseconds(), rateAdjustmentPpm: rateAdjustmentPpm)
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
      fractionUnits: timeMillisecondFractionUnits,
      now: clock.monotonicNanoseconds(), rateAdjustmentPpm: rateAdjustmentPpm).value
  }

  private static func success(tag: UInt16, body: [UInt8], sessions: Bool, sessionCount: Int = 1)
    -> [UInt8]
  {
    var out: [UInt8] = []
    let sessionBytes = sessions ? 5 * sessionCount : 0
    let parameterBytes = sessions ? 4 : 0
    tpmAppendBE(&out, UInt64(tag), 2)
    tpmAppendBE(&out, UInt64(10 + parameterBytes + body.count + sessionBytes), 4)
    tpmAppendBE(&out, 0, 4)
    if sessions {
      tpmAppendBE(&out, UInt64(body.count), 4)
      out.append(contentsOf: body)
      // Each completed password session produces one response triplet:
      // empty nonceTPM, its attributes with continueSession set, and empty
      // auth. Password sessions have no continuing TPM-owned state; the bit
      // is response bookkeeping that lets generic session management close
      // its command-side password session rather than evidence of a retained
      // TPM object.
      for _ in 0..<sessionCount {
        tpmAppendBE(&out, 0, 2)
        out.append(1)
        tpmAppendBE(&out, 0, 2)
      }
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

  private static func handleError(_ base: UInt32, _ number: UInt32) -> UInt32 {
    base + number * 0x100
  }

  private static func sessionError(_ base: UInt32, _ number: UInt32) -> UInt32 {
    base + 0x800 + number * 0x100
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
    guard tpmBE(command, start, 4) == UInt64(Self.passwordSessionHandle) else {
      return .failure(Self.sessionError(Self.rcHandle, 1))
    }
    guard tpmBE(command, start + 4, 2) == 0 else {
      return .failure(Self.sessionError(Self.rcNonce, 1))
    }
    guard command[start + 6] & 0xfe == 0 else {
      return .failure(Self.sessionError(Self.rcAttributes, 1))
    }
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

  /// Validate the password against the entity named by authHandle. For an
  /// NV index this is also where its AUTHWRITE/AUTHREAD bit applies; for the
  /// platform hierarchy the password is the hierarchy credential and the
  /// index's PPWRITE/PPREAD permission is a separate access check.
  private func nvCredentialValid(
    _ index: VirtualTPMNVIndex, authHandle: UInt64, password: [UInt8], write: Bool
  ) -> Bool {
    if nvSubjectToDictionaryAttack(index, authHandle: authHandle), dictionaryAttackLocked() {
      return false
    }
    if authHandle == UInt64(index.index) {
      let authorizationBit = write ? VirtualTPMNVIndex.authWrite : VirtualTPMNVIndex.authRead
      return index.attributes & authorizationBit != 0 && index.authorizationMatches(password)
    }
    if authHandle == 0x4000_0001 {
      return tpmEqualSecret(password, ownerAuthorization)
    }
    if authHandle == UInt64(Self.platformHandle) {
      return tpmEqualSecret(password, platformAuthorization)
    }
    return false
  }

  /// The response for a password that does not prove the named NV entity.
  /// An index without the operation's AUTH bit has no usable authValue, a
  /// format-zero unnumbered response. Permanent hierarchies are DA-exempt;
  /// an NV index is not when its TPMA_NV_NO_DA bit is clear. Its failed
  /// authorization increments the unexpired failure counter and is therefore
  /// the architectural AUTH_FAIL rather than BAD_AUTH; once the counter is at
  /// maxTries, even a correct authValue is refused before comparison with
  /// LOCKOUT and the failure count does not increase again.
  private mutating func nvCredentialFailure(
    _ index: VirtualTPMNVIndex, authHandle: UInt64, write: Bool, session number: UInt32 = 1,
    countFailure: Bool = true
  ) -> UInt32 {
    if authHandle == UInt64(index.index) {
      let authorizationBit = write ? VirtualTPMNVIndex.authWrite : VirtualTPMNVIndex.authRead
      guard index.attributes & authorizationBit != 0 else { return Self.rcAuthUnavailable }
      guard index.attributes & VirtualTPMNVIndex.noDA != 0 else {
        guard !dictionaryAttackLocked() else { return Self.sessionError(Self.rcLockout, number) }
        if countFailure { registerDictionaryAttackFailure(lockout: false) }
        return Self.sessionError(Self.rcAuthFail, number)
      }
    }
    return Self.sessionError(Self.rcBadAuth, number)
  }

  /// The authorization-policy half of the NV access checks. Index
  /// authorization has already proven the operation-specific AUTH bit in
  /// credential validation; owner and platform handles still need the
  /// matching index permission bit.
  private func nvAccessPermitted(
    _ index: VirtualTPMNVIndex, authHandle: UInt64, write: Bool
  ) -> Bool {
    if authHandle == UInt64(index.index) { return true }
    if authHandle == 0x4000_0001 {
      let ownerBit = write ? VirtualTPMNVIndex.ownerWrite : VirtualTPMNVIndex.ownerRead
      return index.attributes & ownerBit != 0
    }
    if authHandle == UInt64(Self.platformHandle) {
      let platformBit = write ? VirtualTPMNVIndex.ppWrite : VirtualTPMNVIndex.ppRead
      return index.attributes & platformBit != 0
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
    guard let rawPcr = tpmBE(command, 10, 4) else { return Self.failure(Self.rcInsufficient) }
    let nullHandle: UInt64 = 0x4000_0007
    if rawPcr != nullHandle {
      guard rawPcr < 24 else { return Self.failure(Self.handleError(Self.rcHandle, 1)) }
      guard Self.extendAllowed(rawPcr) else { return Self.failure(Self.rcLocality) }
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    // PCR extension in locality zero uses the PCR's implicit write authority.
    // The password session must therefore carry the PCR's empty authValue
    // (with architectural trailing-zero removal); accepting a caller-chosen
    // nonzero secret here would create a second PCR authority.
    guard tpmEqualSecret(session.password, []) else {
      return Self.failure(Self.sessionError(Self.rcBadAuth, 1))
    }
    guard session.end + 38 == command.count,
      tpmBE(command, session.end, 4) == 1,
      tpmBE(command, session.end + 4, 2) == 0x000b
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    if rawPcr != nullHandle {
      extendOnePcr(Int(rawPcr), digest: Array(command[(session.end + 6)..<(session.end + 38)]))
      invalidateOrderlyShutdown()
    }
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
    if rawPcr != nullHandle {
      guard rawPcr < 24 else { return Self.failure(Self.handleError(Self.rcHandle, 1)) }
      guard Self.extendAllowed(rawPcr) else { return Self.failure(Self.rcLocality) }
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard tpmEqualSecret(session.password, []) else {
      return Self.failure(Self.sessionError(Self.rcBadAuth, 1))
    }
    guard session.end + 2 <= command.count, let eventSize = tpmBE(command, session.end, 2),
      eventSize <= 1024, session.end + 2 + Int(eventSize) == command.count
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    let event = Array(command[(session.end + 2)..<command.count])
    let digest = TPM2SHA256.hash(event)
    if rawPcr != nullHandle {
      extendOnePcr(Int(rawPcr), digest: digest)
      invalidateOrderlyShutdown()
    }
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
      return Self.failure(Self.handleError(Self.rcHandle, 1))
    }
    guard rawPcr == 16 || rawPcr == 23 else { return Self.failure(Self.rcLocality) }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end == command.count, tpmEqualSecret(session.password, []) else {
      return Self.failure(Self.sessionError(Self.rcBadAuth, 1))
    }
    pcrs[Int(rawPcr)] = [UInt8](repeating: 0, count: 32)
    pcrUpdateCounter &+= 1
    invalidateOrderlyShutdown()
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
    guard let ticket = hashcheckTicket(
      digest: digest, hierarchy: hierarchy,
      unsafe: data.count < 4 || Self.generatedPrefixUnsafe(data))
    else { return Self.failure(Self.rcFailure) }
    body.append(contentsOf: ticket)
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  private static let nullHierarchyHandle: UInt32 = 0x4000_0007

  /// Whether the measured bytes open with the architectural generated-value
  /// prefix. A digest of such bytes must never receive a ticket: the ticket
  /// would vouch for input the caller may have copied out of the TPM's own
  /// attestation output rather than measured.
  private static func generatedPrefixUnsafe(_ firstBytes: some Collection<UInt8>) -> Bool {
    let prefix: [UInt8] = [0xff, 0x54, 0x43, 0x47]
    let bytes = Array(firstBytes.prefix(4))
    return bytes.count == 4 && bytes == prefix
  }

  /// Fetch or lazily mint one hierarchy's VM-scoped proof secret. Proof
  /// secrecy is what makes tickets and owner-hierarchy attestation
  /// obfuscation unforgeable; once minted, the secret is TPM state and is
  /// carried exactly through snapshot and migration.
  private mutating func hierarchyProof(_ hierarchy: UInt32) -> [UInt8]? {
    if let existing = hierarchyProofs[hierarchy] { return existing }
    guard let fresh = entropy.randomBytes(32) else { return nil }
    hierarchyProofs[hierarchy] = fresh
    return fresh
  }

  /// The 128-bit owner-hierarchy attestation obfuscation stream for one
  /// qualified signer. This is KDFa(SHA-256, shProof, "OBFUSCATE", QN,
  /// empty, 128). The reference TPM interprets the stream in host
  /// little-endian order: the first eight bytes adjust firmwareVersion, the
  /// high and low halves of the next eight adjust resetCount and
  /// restartCount. Those values are privacy masks rather than independently
  /// meaningful numbers, but the split must remain stable for every
  /// attestation made by the same key.
  private static func attestationObfuscation(proof: [UInt8], qualifiedName: [UInt8])
    -> (firmware: UInt64, reset: UInt32, restart: UInt32)
  {
    var input: [UInt8] = []
    tpmAppendBE(&input, 1, 4)
    input.append(contentsOf: [UInt8]("OBFUSCATE".utf8))
    input.append(0)
    input.append(contentsOf: qualifiedName.dropFirst(2))
    tpmAppendBE(&input, 128, 4)
    let stream = tvmmHmacSHA256(key: proof, chunks: [input])
    var firmware: UInt64 = 0
    var counters: UInt64 = 0
    for index in 0..<8 {
      firmware |= UInt64(stream[index]) << UInt64(index * 8)
      counters |= UInt64(stream[index + 8]) << UInt64(index * 8)
    }
    return (
      firmware, UInt32(truncatingIfNeeded: counters >> 32),
      UInt32(truncatingIfNeeded: counters))
  }

  /// The TPMT_TK_HASHCHECK bytes of a one-shot hash or a completed sequence.
  /// NULL hierarchies and generated-prefix input produce the architectural
  /// empty ticket; owner, endorsement and platform hierarchy tickets use the
  /// hierarchy's VM-scoped proof secret over the exact reference input
  /// TPM_ST_HASHCHECK || hashAlg || TPM2B_DIGEST(digest). Nil when entropy
  /// cannot supply a fresh proof secret, in which case the command fails
  /// rather than issuing unprovable evidence.
  private mutating func hashcheckTicket(digest: [UInt8], hierarchy: UInt32, unsafe: Bool)
    -> [UInt8]?
  {
    var body: [UInt8] = []
    tpmAppendBE(&body, 0x8024, 2)
    let ticketHierarchies: Set<UInt32> = [0x4000_0001, 0x4000_000b, 0x4000_000c]
    guard hierarchy != Self.nullHierarchyHandle && !unsafe && ticketHierarchies.contains(hierarchy)
    else {
      tpmAppendBE(&body, UInt64(Self.nullHierarchyHandle), 4)
      tpmAppendBE(&body, 0, 2)
      return body
    }
    guard let proof = hierarchyProof(hierarchy) else { return nil }
    var ticketInput: [UInt8] = []
    tpmAppendBE(&ticketInput, 0x8024, 2)
    tpmAppendBE(&ticketInput, 0x000b, 2)
    tpmAppendBE(&ticketInput, 32, 2)
    ticketInput.append(contentsOf: digest)
    let ticket = tvmmHmacSHA256(key: proof, chunks: [ticketInput])
    tpmAppendBE(&body, UInt64(hierarchy), 4)
    tpmAppendBE(&body, 32, 2)
    body.append(contentsOf: ticket)
    return body
  }

  /// Parse the one session of a single-authorization command, then require a
  /// second password session filling the remainder of the authorization area
  /// exactly. TPM2_EventSequenceComplete authorizes two handles; both
  /// sessions must be present, in handle order, with nothing before, between
  /// or after them.
  private static func twoPasswordSessions(
    _ command: [UInt8], sizeAt: Int
  ) -> VirtualTPMTwoSessionParse {
    guard let authorizationSize = tpmBE(command, sizeAt, 4), authorizationSize <= 4096,
      authorizationSize <= UInt64(command.count), sizeAt + 4 <= command.count
    else { return .failure(Self.rcInsufficient) }
    let start = sizeAt + 4
    let size = Int(authorizationSize)
    guard size <= command.count - start else { return .failure(Self.rcAuthMissing) }
    let areaEnd = start + size

    func oneSession(_ at: Int, limit: Int, number: UInt32) -> VirtualTPMSessionParse {
      guard limit - at >= 9 else { return .failure(Self.rcAuthMissing) }
      guard tpmBE(command, at, 4) == UInt64(Self.passwordSessionHandle) else {
        return .failure(Self.sessionError(Self.rcHandle, number))
      }
      guard tpmBE(command, at + 4, 2) == 0 else {
        return .failure(Self.sessionError(Self.rcNonce, number))
      }
      guard command[at + 6] & 0xfe == 0 else {
        return .failure(Self.sessionError(Self.rcAttributes, number))
      }
      let passwordSize = Int(tpmBE(command, at + 7, 2) ?? 0xffff)
      guard passwordSize <= 64, 9 + passwordSize <= limit - at else {
        return .failure(Self.sessionError(Self.rcSize, number))
      }
      return .success(
        VirtualTPMPasswordSession(
          end: at + 9 + passwordSize, password: Array(command[(at + 9)..<(at + 9 + passwordSize)])))
    }

    guard size >= 18 else { return .failure(Self.rcAuthMissing) }
    let first: VirtualTPMPasswordSession
    switch oneSession(start, limit: areaEnd, number: 1) {
    case .failure(let code): return .failure(code)
    case .success(let value): first = value
    }
    let second: VirtualTPMPasswordSession
    switch oneSession(first.end, limit: areaEnd, number: 2) {
    case .failure(let code): return .failure(code)
    case .success(let value): second = value
    }
    guard second.end == areaEnd else { return .failure(Self.rcAuthsize) }
    return .success(VirtualTPMTwoPasswordSessions(first: first, second: second, end: areaEnd))
  }

  /// TPM2_HashSequenceStart. A SHA-256 algorithm starts a plain hash
  /// sequence and TPM_ALG_NULL starts an event sequence; in both cases the
  /// auth parameter becomes the sequence object's authValue. No other
  /// algorithm exists in this profile, and no command-defined sequence
  /// outlives the object inventory's four slots.
  private mutating func hashSequenceStart(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 14, let authSize = tpmBE(command, 10, 2), authSize <= 64,
      12 + Int(authSize) + 2 == command.count
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    let auth = Array(command[12..<(12 + Int(authSize))])
    guard let algorithm = tpmBE(command, command.count - 2, 2) else {
      return Self.failure(Self.rcInsufficient)
    }
    let sha256: UInt64 = 0x000b
    let nullAlgorithm: UInt64 = 0x0010
    guard algorithm == sha256 || algorithm == nullAlgorithm else {
      return Self.failure(Self.parameterError(Self.rcHash, 2))
    }
    guard sequences.count < VirtualTPMSequence.slotCount else {
      return Self.failure(Self.rcObjectMemory)
    }
    var handle = VirtualTPMSequence.firstHandle
    while sequences[handle] != nil { handle += 1 }
    sequences[handle] = VirtualTPMSequence(
      event: algorithm == nullAlgorithm, auth: auth, hasher: TPM2SHA256(), prefix: [])
    var body: [UInt8] = []
    tpmAppendBE(&body, UInt64(handle), 4)
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  /// The handle-and-session head of TPM2_SequenceUpdate and
  /// TPM2_SequenceComplete: the sequence must exist and the password session
  /// must carry exactly its authValue. Returns the session parse end, at
  /// which the command's buffer parameter starts.
  private enum VirtualTPMSequenceAuth {
    case success(VirtualTPMSequence, Int)
    case failure(UInt32)
  }

  private func sequenceAuthorization(_ command: [UInt8], parameter number: UInt32)
    -> VirtualTPMSequenceAuth
  {
    guard command.count >= 27, let rawHandle = tpmBE(command, 10, 4),
      rawHandle <= UInt64(UInt32.max), let sequence = sequences[UInt32(rawHandle)]
    else { return .failure(Self.handleError(Self.rcHandle, number)) }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return .failure(code)
    case .success(let value): session = value
    }
    guard tpmEqualSecret(session.password, sequence.auth) else {
      return .failure(Self.sessionError(Self.rcBadAuth, 1))
    }
    return .success(sequence, session.end)
  }

  /// TPM2_SequenceUpdate. Empty updates are architecturally legal and hash
  /// nothing; oversized or trailing input is refused before any byte enters
  /// the message.
  private mutating func sequenceUpdate(_ command: [UInt8]) -> [UInt8] {
    switch sequenceAuthorization(command, parameter: 1) {
    case .failure(let code): return Self.failure(code)
    case .success(let sequence, let parameterStart):
      guard parameterStart + 2 <= command.count,
        let size = tpmBE(command, parameterStart, 2), size <= 1024,
        parameterStart + 2 + Int(size) == command.count
      else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
      var updated = sequence
      updated.update(command[(parameterStart + 2)..<command.count])
      guard let rawHandle = tpmBE(command, 10, 4) else { return Self.failure(Self.rcInsufficient) }
      sequences[UInt32(rawHandle)] = updated
      return Self.success(tag: 0x8002, body: [], sessions: true)
    }
  }

  /// TPM2_SequenceComplete. The final buffer joins the accumulated message
  /// before the digest closes over it; the sequence object is consumed only
  /// by a successful completion. Event sequences are the wrong type here and
  /// keep their object: only TPM2_EventSequenceComplete finishes them.
  private mutating func sequenceComplete(_ command: [UInt8]) -> [UInt8] {
    switch sequenceAuthorization(command, parameter: 1) {
    case .failure(let code): return Self.failure(code)
    case .success(let sequence, let parameterStart):
      guard !sequence.event else { return Self.failure(Self.handleError(Self.rcMode, 1)) }
      guard parameterStart + 2 <= command.count,
        let size = tpmBE(command, parameterStart, 2), size <= 1024,
        parameterStart + 2 + Int(size) + 4 == command.count,
        let rawHierarchy = tpmBE(command, command.count - 4, 4)
      else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
      let hierarchy = UInt32(rawHierarchy)
      let ticketHierarchies: Set<UInt32> = [0x4000_0001, 0x4000_000b, 0x4000_000c]
      guard hierarchy == Self.nullHierarchyHandle || ticketHierarchies.contains(hierarchy) else {
        return Self.failure(Self.parameterError(Self.rcHierarchy, 2))
      }
      var completed = sequence
      completed.update(command[(parameterStart + 2)..<(parameterStart + 2 + Int(size))])
      let digest = completed.result()
      // The architecture's sign-safety test is deliberately first-buffer
      // exact: it does not accumulate four bytes over separate calls. A short
      // first buffer is unsafe even when later bytes do not have the
      // generated-value prefix.
      let unsafe = completed.firstBufferTooShort || Self.generatedPrefixUnsafe(completed.prefix)
      guard let ticket = hashcheckTicket(digest: digest, hierarchy: hierarchy, unsafe: unsafe)
      else { return Self.failure(Self.rcFailure) }
      guard let rawHandle = tpmBE(command, 10, 4) else { return Self.failure(Self.rcInsufficient) }
      sequences.removeValue(forKey: UInt32(rawHandle))
      var body: [UInt8] = []
      tpmAppendBE(&body, 32, 2)
      body.append(contentsOf: digest)
      body.append(contentsOf: ticket)
      return Self.success(tag: 0x8002, body: body, sessions: true)
    }
  }

  /// TPM2_EventSequenceComplete. The event sequence closes over its final
  /// buffer, the digest extends the named PCR exactly as TPM2_PCR_Event's
  /// does — one SHA-256 bank, locality-zero extension authority, TPM_RH_NULL
  /// measuring without extending — and the answer is the bank's digest list.
  private mutating func eventSequenceComplete(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 31 else { return Self.failure(Self.rcInsufficient) }
    guard let rawPcr = tpmBE(command, 10, 4), let rawHandle = tpmBE(command, 14, 4)
    else { return Self.failure(Self.rcInsufficient) }
    if rawPcr != UInt64(Self.nullHierarchyHandle) {
      guard rawPcr < 24 else { return Self.failure(Self.handleError(Self.rcHandle, 1)) }
      guard Self.extendAllowed(rawPcr) else { return Self.failure(Self.rcLocality) }
    }
    guard let sequence = sequences[UInt32(rawHandle)] else {
      return Self.failure(Self.handleError(Self.rcHandle, 2))
    }
    guard sequence.event else { return Self.failure(Self.handleError(Self.rcMode, 2)) }
    let sessions: VirtualTPMTwoPasswordSessions
    switch Self.twoPasswordSessions(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): sessions = value
    }
    // The first authorization is the PCR's locality-zero write authority,
    // which is empty in this machine profile. The second is exactly the
    // event sequence object's authValue; HashSequenceStart may have given it
    // a non-empty value.
    guard tpmEqualSecret(sessions.first.password, []) else {
      return Self.failure(Self.sessionError(Self.rcBadAuth, 1))
    }
    guard tpmEqualSecret(sessions.second.password, sequence.auth) else {
      return Self.failure(Self.sessionError(Self.rcBadAuth, 2))
    }
    guard sessions.end + 2 <= command.count,
      let size = tpmBE(command, sessions.end, 2), size <= 1024,
      sessions.end + 2 + Int(size) == command.count
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    var completed = sequence
    completed.update(command[(sessions.end + 2)..<command.count])
    sequences.removeValue(forKey: UInt32(rawHandle))
    let digest = completed.result()
    if rawPcr != UInt64(Self.nullHierarchyHandle) {
      extendOnePcr(Int(rawPcr), digest: digest)
    }
    var body: [UInt8] = []
    tpmAppendBE(&body, 1, 4)
    tpmAppendBE(&body, 0x000b, 2)
    body.append(contentsOf: digest)
    return Self.success(tag: 0x8002, body: body, sessions: true, sessionCount: 2)
  }

  /// TPM2_FlushContext for this profile's one transient object kind. Flushing
  /// a loaded sequence discards it mid-message with no answer payload;
  /// flushing anything else — an NV, hierarchy or never-loaded handle — is
  /// the architectural handle error, not a silent success.
  private mutating func flushContext(_ command: [UInt8]) -> [UInt8] {
    guard command.count == 14, let rawHandle = tpmBE(command, 10, 4),
      rawHandle <= UInt64(UInt32.max)
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    guard sequences.removeValue(forKey: UInt32(rawHandle)) != nil else {
      return Self.failure(Self.handleError(Self.rcHandle, 1))
    }
    return Self.success(tag: 0x8001, body: [], sessions: false)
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

  /// Integrate the host interval since both anchors into the logical clocks
  /// at the rate in effect for that interval. Rate changes and ClockSet call
  /// this before replacing the rate or value so a later command never applies
  /// retroactively to time that elapsed under the old evidence. The host
  /// clock clamps to its maximum observed sample: evidence a guest was once
  /// shown cannot retreat when the host violates its monotonic contract, and
  /// the logical clocks freeze at the integrated value instead. Time the host
  /// advanced and retreated entirely between two integration points is
  /// invisible to any sampler; no implementation can report it.
  private mutating func integrateClocks(now: UInt64) {
    let clockProbe = Self.elapsedMilliseconds(
      from: clockAnchorNanoseconds, logical: clockLogicalMilliseconds,
      fractionUnits: clockMillisecondFractionUnits, now: now,
      rateAdjustmentPpm: rateAdjustmentPpm)
    let timeProbe = Self.elapsedMilliseconds(
      from: timeAnchorNanoseconds, logical: timeLogicalMilliseconds,
      fractionUnits: timeMillisecondFractionUnits, now: now,
      rateAdjustmentPpm: rateAdjustmentPpm)
    if clockProbe.hostFailure || timeProbe.hostFailure { clockSafe = false }
    clockLogicalMilliseconds = clockProbe.value
    clockMillisecondFractionUnits = clockProbe.fractionUnits
    clockAnchorNanoseconds = max(now, clockAnchorNanoseconds)
    timeLogicalMilliseconds = timeProbe.value
    timeMillisecondFractionUnits = timeProbe.fractionUnits
    timeAnchorNanoseconds = max(now, timeAnchorNanoseconds)
  }

  /// Bring lazy dictionary-attack time forward to the same instant as the TPM
  /// clocks. There is no separate timer lane in the synchronous device model;
  /// the next command observes exactly the state a continuously powered chip
  /// would have reached at that time. As in the reference implementation,
  /// recoveryTime zero clears ordinary DA failure count immediately while
  /// lockoutRecovery zero leaves lockoutAuth disabled until Startup.
  private var poweredTimeMilliseconds: UInt64 {
    if poweredTimeOffsetMilliseconds > UInt64.max - timeLogicalMilliseconds { return UInt64.max }
    return poweredTimeOffsetMilliseconds + timeLogicalMilliseconds
  }

  private mutating func integrateDictionaryAttack(now: UInt64) {
    integrateClocks(now: now)
    let poweredTime = poweredTimeMilliseconds
    if dictionaryAttackFailedTries != 0 {
      if dictionaryAttackRecoveryTime == 0 {
        dictionaryAttackFailedTries = 0
      } else {
        let interval = UInt64(dictionaryAttackRecoveryTime) * 1000
        if poweredTime >= dictionaryAttackSelfHealMilliseconds {
          let elapsed = poweredTime - dictionaryAttackSelfHealMilliseconds
          let intervals = elapsed / interval
          if intervals != 0 {
            if UInt64(dictionaryAttackFailedTries) <= intervals {
              dictionaryAttackFailedTries = 0
            } else {
              dictionaryAttackFailedTries -= UInt32(intervals)
            }
            dictionaryAttackSelfHealMilliseconds += intervals * interval
          }
        }
      }
    }
    if !dictionaryAttackLockoutAuthEnabled, dictionaryAttackLockoutRecovery != 0 {
      let interval = UInt64(dictionaryAttackLockoutRecovery) * 1000
      if poweredTime >= dictionaryAttackLockoutMilliseconds,
        poweredTime - dictionaryAttackLockoutMilliseconds >= interval
      {
        dictionaryAttackLockoutAuthEnabled = true
      }
    }
  }

  /// The ordinary DA-lockout predicate. maxTries zero is deliberately not a
  /// disable value: the architecture makes it lock every DA-protected entity.
  private func dictionaryAttackLocked() -> Bool {
    dictionaryAttackFailedTries >= dictionaryAttackMaxTries
  }

  /// Register the only two kinds of authValue failure that have DA side
  /// effects in this password-session profile. An ordinary protected entity
  /// restarts the self-healing interval; TPM_RH_LOCKOUT instead disables
  /// lockoutAuth for its own recovery interval. Both failures still return
  /// TPM_RC_AUTH_FAIL for the command that caused them.
  private mutating func registerDictionaryAttackFailure(lockout: Bool) {
    if lockout {
      dictionaryAttackLockoutAuthEnabled = false
      dictionaryAttackLockoutMilliseconds = poweredTimeMilliseconds
    } else {
      if dictionaryAttackRecoveryTime != 0,
        dictionaryAttackFailedTries < dictionaryAttackMaxTries
      {
        dictionaryAttackFailedTries += 1
      }
      dictionaryAttackSelfHealMilliseconds = poweredTimeMilliseconds
    }
  }

  private func nvSubjectToDictionaryAttack(_ index: VirtualTPMNVIndex, authHandle: UInt64) -> Bool {
    authHandle == UInt64(index.index) && index.attributes & VirtualTPMNVIndex.noDA == 0
  }

  private func attestationSubjectToDictionaryAttack(
    _ key: VirtualTPMProvisionedAttestationKey?
  ) -> Bool {
    guard let key else { return false }
    return (tpmBE(key.publicArea, 4, 4) ?? 0) & UInt64(Self.objectNoDA) == 0
  }

  /// Password validation for an attestation object or TPM_RH_NULL. While
  /// ordinary DA lockout is active the authValue of a protected object is not
  /// even compared; the caller's failure path reports LOCKOUT.
  private func attestationCredentialValid(
    _ key: VirtualTPMProvisionedAttestationKey?, password: [UInt8]
  ) -> Bool {
    if attestationSubjectToDictionaryAttack(key), dictionaryAttackLocked() { return false }
    return tpmEqualSecret(password, key?.authorization ?? [])
  }

  /// The response for a bad lockoutAuth value, or for any use of lockoutAuth
  /// while its own recovery lockout is active. The lockout special case is
  /// independent of the ordinary failedTries lockout so that the recovery
  /// commands remain usable when DA protection is doing its ordinary work.
  private mutating func lockoutCredentialFailure(session number: UInt32) -> UInt32 {
    guard dictionaryAttackLockoutAuthEnabled else {
      return Self.sessionError(Self.rcLockout, number)
    }
    registerDictionaryAttackFailure(lockout: true)
    return Self.sessionError(Self.rcAuthFail, number)
  }

  private func lockoutCredentialLocked() -> Bool {
    !dictionaryAttackLockoutAuthEnabled
  }

  /// A successful mutation of state that Shutdown(CLEAR/STATE) accounted
  /// for makes the previously recorded orderly shutdown inapplicable to the
  /// next power cycle. The failed paths of write-nothing commands do not
  /// reach this helper.
  private mutating func invalidateOrderlyShutdown() {
    orderlyShutdownMode = nil
    orderlyShutdownPoweredMilliseconds = 0
  }

  /// The response for an attestation object's bad authValue. TPM_RH_NULL is
  /// a permanent entity and therefore DA-exempt, as is a provisioned object
  /// whose TPMA_OBJECT.noDA bit is set.
  private mutating func attestationCredentialFailure(
    _ key: VirtualTPMProvisionedAttestationKey?, session number: UInt32
  ) -> UInt32 {
    guard attestationSubjectToDictionaryAttack(key) else {
      return Self.sessionError(Self.rcBadAuth, number)
    }
    guard !dictionaryAttackLocked() else { return Self.sessionError(Self.rcLockout, number) }
    registerDictionaryAttackFailure(lockout: false)
    return Self.sessionError(Self.rcAuthFail, number)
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
    integrateClocks(now: clock.monotonicNanoseconds())
    var body: [UInt8] = []
    tpmAppendBE(&body, timeLogicalMilliseconds, 8)
    tpmAppendBE(&body, clockLogicalMilliseconds, 8)
    tpmAppendBE(&body, UInt64(resetCount), 4)
    tpmAppendBE(&body, UInt64(restartCount), 4)
    body.append(clockReading().safe ? 1 : 0)
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  /// The current credential of one permanent hierarchy entity, or nil when
  /// the handle is not one of the architectural hierarchy/lockout entities.
  private func hierarchyCredential(_ authHandle: UInt64) -> [UInt8]? {
    switch authHandle {
    case 0x4000_0001: return ownerAuthorization
    case 0x4000_000a: return lockoutAuthorization
    case 0x4000_000b: return endorsementAuthorization
    case 0x4000_000c: return platformAuthorization
    default: return nil
    }
  }

  /// Whether a password proves the owner or platform provisioning
  /// credential admitted by the machine-time commands. The values are the
  /// current hierarchy credentials: TPM2_HierarchyChangeAuth replacement is
  /// immediate, and no machine-input copy remains usable afterward.
  private func provisionCredentialValid(authHandle: UInt64, password: [UInt8]) -> Bool? {
    if authHandle == 0x4000_0001 { return tpmEqualSecret(password, ownerAuthorization) }
    if authHandle == UInt64(Self.platformHandle) {
      return tpmEqualSecret(password, platformAuthorization)
    }
    return nil
  }

  /// TPM2_HierarchyChangeAuth for the owner, endorsement, platform and
  /// lockout permanent entities. The command's one handle is both the entity
  /// being changed and the entity whose current authValue authorizes the
  /// change. The replacement is atomic and bounded to the TPM2B_AUTH size;
  /// malformed size or a wrong current credential leaves all four credentials
  /// untouched.
  private mutating func hierarchyChangeAuth(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 23, let authHandle = tpmBE(command, 10, 4) else {
      return Self.failure(Self.rcInsufficient)
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end + 2 <= command.count else { return Self.failure(Self.rcInsufficient) }
    let newSize = Int(tpmBE(command, session.end, 2) ?? UInt64(Int.max))
    guard newSize <= 64, session.end + 2 + newSize == command.count else {
      return Self.failure(Self.parameterError(Self.rcSize, 1))
    }
    guard let current = hierarchyCredential(authHandle) else {
      return Self.failure(Self.handleError(Self.rcHandle, 1))
    }
    if authHandle == 0x4000_000a, lockoutCredentialLocked() {
      return Self.failure(Self.sessionError(Self.rcLockout, 1))
    }
    guard tpmEqualSecret(session.password, current) else {
      if authHandle == 0x4000_000a {
        return Self.failure(lockoutCredentialFailure(session: 1))
      }
      return Self.failure(Self.sessionError(Self.rcBadAuth, 1))
    }
    let replacement = Array(command[(session.end + 2)..<command.count])
    switch authHandle {
    case 0x4000_0001: ownerAuthorization = replacement
    case 0x4000_000a: lockoutAuthorization = replacement
    case 0x4000_000b: endorsementAuthorization = replacement
    case 0x4000_000c: platformAuthorization = replacement
    default: break
    }
    // PlatformAuth is state-clear hierarchy state in the reference model;
    // the other hierarchy authValues are synchronous persistent NV updates.
    if authHandle == 0x4000_000c { invalidateOrderlyShutdown() }
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// Parse the one lockoutAuth password session shared by the two dictionary
  /// attack control commands. Authorization follows the generic lockout
  /// entity rule rather than ordinary DA-lockout rule: while a prior bad
  /// lockoutAuth is still inside lockoutRecovery, even the correct value is
  /// refused with LOCKOUT; a bad value while enabled disables it again and
  /// returns AUTH_FAIL.
  private mutating func lockoutAuthorizedCommand(_ command: [UInt8], parameterBytes: Int)
    -> VirtualTPMProvisionedParse
  {
    guard command.count >= 23, let authHandle = tpmBE(command, 10, 4) else {
      return .failure(Self.rcInsufficient)
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return .failure(code)
    case .success(let value): session = value
    }
    guard session.end + parameterBytes == command.count else {
      return .failure(Self.parameterError(Self.rcSize, 1))
    }
    guard authHandle == 0x4000_000a else { return .failure(Self.handleError(Self.rcHandle, 1)) }
    guard !lockoutCredentialLocked() else {
      return .failure(Self.sessionError(Self.rcLockout, 1))
    }
    guard tpmEqualSecret(session.password, lockoutAuthorization) else {
      return .failure(lockoutCredentialFailure(session: 1))
    }
    return .success(session.end)
  }

  /// TPM2_DictionaryAttackLockReset. Properly authorized lockoutAuth clears
  /// the ordinary authorization-failure count atomically. It intentionally
  /// does not alter maxTries or either recovery interval, nor does it bypass
  /// the separate lockoutAuth failure throttle that gates the command itself.
  private mutating func dictionaryAttackLockReset(_ command: [UInt8]) -> [UInt8] {
    switch lockoutAuthorizedCommand(command, parameterBytes: 0) {
    case .failure(let code): return Self.failure(code)
    case .success:
      dictionaryAttackFailedTries = 0
      dictionaryAttackSelfHealMilliseconds = poweredTimeMilliseconds
      return Self.success(tag: 0x8002, body: [], sessions: true)
    }
  }

  /// TPM2_DictionaryAttackParameters. The three intervals and threshold are
  /// persistent whole seconds exactly as marshalled. Following the current
  /// TPM 2.0 errata embodied in the reference implementation, changing the
  /// parameters does not itself clear failedTries: lowering maxTries at or
  /// below the existing count may put the TPM directly into ordinary DA
  /// lockout. recoveryTime zero disables future ordinary failure accounting
  /// and the lazy self-healing step clears any existing count; maxTries zero
  /// instead locks every DA-protected entity.
  private mutating func dictionaryAttackParameters(_ command: [UInt8]) -> [UInt8] {
    let parameterStart: Int
    switch lockoutAuthorizedCommand(command, parameterBytes: 12) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): parameterStart = value
    }
    guard let newMaxTries = tpmBE(command, parameterStart, 4),
      let newRecoveryTime = tpmBE(command, parameterStart + 4, 4),
      let newLockoutRecovery = tpmBE(command, parameterStart + 8, 4)
    else { return Self.failure(Self.rcInsufficient) }
    dictionaryAttackMaxTries = UInt32(newMaxTries)
    dictionaryAttackRecoveryTime = UInt32(newRecoveryTime)
    dictionaryAttackLockoutRecovery = UInt32(newLockoutRecovery)
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// Parse the authorization and parameter tail shared by ClockSet and
  /// ClockRateAdjust. Both commands have exactly one provisioning handle at
  /// the first handle position and exactly one password session.
  private func provisionedTimeCommand(_ command: [UInt8], parameterBytes: Int)
    -> VirtualTPMProvisionedParse
  {
    guard command.count >= 23, let authHandle = tpmBE(command, 10, 4) else {
      return .failure(Self.rcInsufficient)
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return .failure(code)
    case .success(let value): session = value
    }
    guard session.end + parameterBytes == command.count else {
      return .failure(Self.parameterError(Self.rcSize, 1))
    }
    guard let valid = provisionCredentialValid(authHandle: authHandle, password: session.password)
    else { return .failure(Self.handleError(Self.rcHandle, 1)) }
    guard valid else { return .failure(Self.sessionError(Self.rcBadAuth, 1)) }
    return .success(session.end)
  }

  /// TPM2_ClockSet. The command may only advance Clock, never make it
  /// retreat, and the architecture's upper setting keeps the powered clock
  /// from wrapping in any realistic machine lifetime. Time — uptime since
  /// _TPM_Init — is deliberately not moved: it is a different clock even
  /// though both advance at the same adjusted rate.
  private mutating func clockSet(_ command: [UInt8]) -> [UInt8] {
    let parsed = provisionedTimeCommand(command, parameterBytes: 8)
    let parameterStart: Int
    switch parsed {
    case .failure(let code): return Self.failure(code)
    case .success(let value): parameterStart = value
    }
    guard let rawTime = tpmBE(command, parameterStart, 8) else {
      return Self.failure(Self.rcInsufficient)
    }
    let now = clock.monotonicNanoseconds()
    let probe = Self.elapsedMilliseconds(
      from: clockAnchorNanoseconds, logical: clockLogicalMilliseconds,
      fractionUnits: clockMillisecondFractionUnits, now: now,
      rateAdjustmentPpm: rateAdjustmentPpm)
    if probe.hostFailure { clockSafe = false }
    guard rawTime >= probe.value, rawTime <= 0xffff_0000_0000_0000 else {
      return Self.failure(Self.parameterError(Self.rcValue, 1))
    }
    integrateClocks(now: now)
    clockLogicalMilliseconds = rawTime
    // newTime is a whole-millisecond Clock setting: the next fractional
    // phase starts from that setting, not from the superseded value.
    clockMillisecondFractionUnits = 0
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// TPM2_ClockRateAdjust. The rate values are the signed architecture
  /// constants -3...3. Their effect is cumulative and atomic: validate the
  /// resulting rate before committing any change, so crossing the accuracy
  /// limit leaves the prior rate rather than clamping to a rate the caller
  /// did not request.
  private mutating func clockRateAdjust(_ command: [UInt8]) -> [UInt8] {
    let parsed = provisionedTimeCommand(command, parameterBytes: 1)
    let parameterStart: Int
    switch parsed {
    case .failure(let code): return Self.failure(code)
    case .success(let value): parameterStart = value
    }
    let adjustment = Int(Int8(bitPattern: command[parameterStart]))
    guard adjustment >= -3, adjustment <= 3 else {
      return Self.failure(Self.parameterError(Self.rcValue, 1))
    }
    let magnitude: Int
    switch abs(adjustment) {
    case 0: magnitude = 0
    case 1: magnitude = 1
    case 2: magnitude = 1_000
    default: magnitude = 10_000
    }
    let delta = adjustment < 0 ? -magnitude : magnitude
    let adjusted = rateAdjustmentPpm + delta
    guard adjusted >= -150_000, adjusted <= 150_000 else {
      return Self.failure(Self.parameterError(Self.rcValue, 1))
    }
    integrateClocks(now: clock.monotonicNanoseconds())
    rateAdjustmentPpm = adjusted
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  private static func tpm2bEnd(_ bytes: [UInt8], at: Int, end: Int) -> Int? {
    guard at >= 0, at <= end - 2 else { return nil }
    let size = Int(tpmBE(bytes, at, 2) ?? UInt64(Int.max))
    guard size != 0, size <= end - at - 2 else { return nil }
    return at + 2 + size
  }

  /// RSA objects sign with RSASSA or RSA-PSS; ECC objects sign with ECDSA.
  /// The provisioner can own arbitrary key custody, but it cannot make one
  /// object family answer with the other family's TPM evidence.
  private static func signatureScheme(
    _ scheme: VirtualTPMSignatureScheme, matchesObjectType objectType: UInt8
  ) -> Bool {
    if objectType == 0x01 { return scheme.algorithm == 0x0014 || scheme.algorithm == 0x0016 }
    return objectType == 0x23 && scheme.algorithm == 0x0018
  }

  /// Structural end of a big-endian-u16-length byte string. Unlike ordinary
  /// TPM2B use in responses, object authPolicy and asymmetric public IDs may
  /// be empty only where their structures admit that form; the caller makes
  /// that policy choice.
  private static func countedFieldEnd(_ bytes: [UInt8], at: Int, maximum: Int) -> Int? {
    guard at >= 0, at <= bytes.count - 2, let size64 = tpmBE(bytes, at, 2), size64 <= UInt64(maximum)
    else { return nil }
    let size = Int(size64)
    guard size <= bytes.count - at - 2 else { return nil }
    return at + 2 + size
  }

  /// End of the TPMT_SYM_DEF_OBJECT arm used by asymmetric object parameters.
  /// TPM_ALG_NULL is the two-byte empty form. AES carries its 16-bit key-bit
  /// count and 16-bit mode; those are the only symmetric forms a restricted
  /// asymmetric signing key uses in this machine profile.
  private static func symmetricParametersEnd(_ bytes: [UInt8], at: Int) -> Int? {
    guard at <= bytes.count - 2, let algorithm = tpmBE(bytes, at, 2) else { return nil }
    if algorithm == 0x0010 { return at + 2 }
    guard algorithm == 0x0006, at + 6 <= bytes.count,
      let keyBits = tpmBE(bytes, at + 2, 2), let mode = tpmBE(bytes, at + 4, 2),
      keyBits == 128 || keyBits == 192 || keyBits == 256,
      mode >= 0x0040 && mode <= 0x0044
    else { return nil }
    return at + 6
  }

  /// The signing scheme recorded in an asymmetric TPMT_PUBLIC, or nil for
  /// its scheme-NULL form. This parser is used only after the public area's
  /// complete structure has been validated, so a missing field is impossible
  /// rather than a third outcome that needs representation here.
  private static func attestationPublicAreaScheme(_ bytes: [UInt8]) -> VirtualTPMSignatureScheme? {
    guard let policyEnd = countedFieldEnd(bytes, at: 8, maximum: 32),
      let position = symmetricParametersEnd(bytes, at: policyEnd),
      position <= bytes.count - 2, let algorithm64 = tpmBE(bytes, position, 2)
    else { return nil }
    if algorithm64 == 0x0010 { return nil }
    guard position + 2 <= bytes.count - 2, let hash64 = tpmBE(bytes, position + 2, 2)
    else { return nil }
    return VirtualTPMSignatureScheme(algorithm: UInt16(algorithm64), hash: UInt16(hash64))
  }

  /// The byte width of one scalar or coordinate on an admitted ECC curve.
  /// TPM ECC parameters are fixed-width big-endian values, with P-521 and
  /// BN_P638 rounded up to whole bytes.
  private static func attestationECCCurveBytes(_ curve: UInt64) -> Int? {
    switch curve {
    case 0x0001: return 24
    case 0x0002: return 28
    case 0x0003: return 32
    case 0x0004: return 48
    case 0x0005: return 66
    case 0x0010: return 32
    case 0x0011: return 80
    case 0x0020, 0x0030: return 32
    case 0x0031: return 48
    case 0x0032: return 64
    default: return nil
    }
  }

  /// Whether `publicArea` is one complete marshalled RSA or ECC TPMT_PUBLIC.
  /// Provisioning is a machine-input boundary: the device does not need to
  /// validate curve arithmetic or modulus strength, but it must not compose
  /// a byte string whose length fields would make ReadPublic and Name evidence
  /// ambiguous. Only the object forms quote can use are admitted: empty or
  /// AES/CTR-family symmetric protection, NULL or the matching signing scheme,
  /// and the exact public-key size fields of the object family.
  private static func validAttestationPublicAreaStructure(_ bytes: [UInt8]) -> Bool {
    guard bytes.count >= 12, let objectType64 = tpmBE(bytes, 0, 2), let nameAlg = tpmBE(bytes, 2, 2),
      nameAlg == 0x000b
    else { return false }
    var position = 8
    guard let policyEnd = countedFieldEnd(bytes, at: position, maximum: 32)
    else { return false }
    // The name algorithm is SHA-256, so a nonempty authPolicy digest is
    // exactly one SHA-256 digest. The empty policy is the zero-length form.
    let policySize = policyEnd - position - 2
    guard policySize == 0 || policySize == 32 else { return false }
    position = policyEnd
    guard let afterSymmetric = symmetricParametersEnd(bytes, at: position) else { return false }
    position = afterSymmetric

    if objectType64 == 0x0001 {
      guard position <= bytes.count - 2, let scheme = tpmBE(bytes, position, 2) else { return false }
      position += 2
      if scheme == 0x0010 {
        // NULL has no hash arm.
      } else {
        guard scheme == 0x0014 || scheme == 0x0016,
          position <= bytes.count - 2,
          let hash = tpmBE(bytes, position, 2),
          hash == 0x000b || hash == 0x000c || hash == 0x000d
        else { return false }
        position += 2
      }
      guard position <= bytes.count - 6, let keyBits = tpmBE(bytes, position, 2),
        keyBits == 1024 || keyBits == 2048 || keyBits == 3072 || keyBits == 4096
      else { return false }
      let exponent = tpmBE(bytes, position + 2, 4) ?? 0
      // Zero is the TPM's default 65537 encoding; a nonzero exponent is odd
      // and at least three.
      guard exponent == 0 || (exponent >= 3 && exponent & 1 == 1) else { return false }
      position += 6
      guard let uniqueEnd = countedFieldEnd(bytes, at: position, maximum: 512),
        uniqueEnd - position - 2 == Int(keyBits / 8)
      else { return false }
      return uniqueEnd == bytes.count
    }

    guard objectType64 == 0x0023, position <= bytes.count - 2,
      let scheme = tpmBE(bytes, position, 2)
    else { return false }
    position += 2
    if scheme == 0x0010 {
      // NULL has no hash arm.
    } else {
      guard scheme == 0x0018, position <= bytes.count - 2,
        let hash = tpmBE(bytes, position, 2),
        hash == 0x000b || hash == 0x000c || hash == 0x000d
      else { return false }
      position += 2
    }
    guard position <= bytes.count - 4, let curve = tpmBE(bytes, position, 2),
      let curveBytes = attestationECCCurveBytes(curve),
      tpmBE(bytes, position + 2, 2) == 0x0010
    else { return false }
    position += 4
    guard let xEnd = countedFieldEnd(bytes, at: position, maximum: curveBytes),
      xEnd - position - 2 == curveBytes
    else { return false }
    guard let yEnd = countedFieldEnd(bytes, at: xEnd, maximum: curveBytes),
      yEnd - xEnd - 2 == curveBytes
    else { return false }
    return yEnd == bytes.count
  }

  /// Whether bytes are exactly the marshalled TPMT_SIGNATURE of `scheme`:
  /// the same algorithm and hash selector, then one RSA signature TPM2B or
  /// the two nonempty ECDSA scalar TPM2Bs, with no trailing byte. An RSA
  /// signature primitive over a modulus of `rsaKeyBits` has exactly the
  /// modulus byte length; accepting a shorter host blob would put bytes in
  /// evidence that no correct key operation can produce. Cryptographic
  /// correctness remains the provisioned key's contract; structural
  /// completeness is the device boundary because the bytes are guest-visible
  /// TPM evidence.
  private static func validSignature(
    _ bytes: [UInt8], scheme: VirtualTPMSignatureScheme, rsaKeyBits: Int?, eccCurveBytes: Int?
  ) -> Bool {
    guard bytes.count >= 4, tpmBE(bytes, 0, 2) == UInt64(scheme.algorithm),
      tpmBE(bytes, 2, 2) == UInt64(scheme.hash)
    else { return false }
    switch scheme.algorithm {
    case 0x0014, 0x0016:
      guard let rsaKeyBits, tpmBE(bytes, 4, 2) == UInt64(rsaKeyBits / 8) else { return false }
      return bytes.count == 6 + rsaKeyBits / 8
    default:
      guard let eccCurveBytes, tpmBE(bytes, 4, 2) == UInt64(eccCurveBytes),
        bytes.count == 8 + 2 * eccCurveBytes,
        tpmBE(bytes, 6 + eccCurveBytes, 2) == UInt64(eccCurveBytes)
      else { return false }
      return true
    }
  }

  /// The RSA key-bit count in an already structurally validated public area.
  private static func attestationRSAKeyBits(_ bytes: [UInt8]) -> Int? {
    guard bytes.count >= 2, bytes[1] == 0x01,
      let policyEnd = countedFieldEnd(bytes, at: 8, maximum: 32),
      let position = symmetricParametersEnd(bytes, at: policyEnd), position <= bytes.count - 2
    else { return nil }
    let schemeEnd = position + (tpmBE(bytes, position, 2) == 0x0010 ? 2 : 4)
    guard schemeEnd <= bytes.count - 2, let keyBits = tpmBE(bytes, schemeEnd, 2) else { return nil }
    return Int(keyBits)
  }

  /// The coordinate/scalar byte width of an already validated ECC public
  /// area's curve.
  private static func attestationPublicAreaECCCurveBytes(_ bytes: [UInt8]) -> Int? {
    guard bytes.count >= 2, bytes[1] == 0x23,
      let policyEnd = countedFieldEnd(bytes, at: 8, maximum: 32),
      let position = symmetricParametersEnd(bytes, at: policyEnd), position <= bytes.count - 2
    else { return nil }
    let schemeEnd = position + (tpmBE(bytes, position, 2) == 0x0010 ? 2 : 4)
    guard schemeEnd <= bytes.count - 2, let curve = tpmBE(bytes, schemeEnd, 2) else { return nil }
    return attestationECCCurveBytes(curve)
  }

  /// Select the effective signing scheme of an attestation command. `position`
  /// is at the TPMT_SIG_SCHEME selector and advances beyond the wire form only
  /// for a structurally complete scheme. A provisioned key constrains the
  /// request by object family, provider support and the object's non-NULL
  /// default exactly as CryptSelectSignScheme does. TPM_RH_NULL has no object
  /// scheme, but the explicit input scheme itself still has to be one of the
  /// signing schemes implemented by this TPM profile; TPM_ALG_NULL cannot
  /// produce attestation evidence and is rejected.
  private static func selectAttestationScheme(
    _ command: [UInt8], position: inout Int,
    signer: VirtualTPMProvisionedAttestationKey?
  ) -> VirtualTPMSchemeParse {
    guard position <= command.count - 2, let rawScheme = tpmBE(command, position, 2)
    else { return .failure(Self.parameterError(Self.rcSize, 2)) }
    position += 2
    let scheme: VirtualTPMSignatureScheme
    if rawScheme == 0x0010 {
      guard let defaultScheme = signer?.defaultScheme else {
        return .failure(Self.parameterError(Self.rcScheme, 2))
      }
      scheme = defaultScheme
    } else {
      guard position <= command.count - 2, let rawHash = tpmBE(command, position, 2),
        let requested = VirtualTPMSignatureScheme(
          algorithm: UInt16(rawScheme), hash: UInt16(rawHash))
      else { return .failure(Self.parameterError(Self.rcScheme, 2)) }
      position += 2
      if let signer {
        guard Self.signatureScheme(requested, matchesObjectType: signer.publicArea[1]),
          signer.signer.supports(requested)
        else {
          return .failure(Self.parameterError(Self.rcScheme, 2))
        }
      }
      scheme = requested
    }
    // CryptSelectSignScheme's compatibility rule: when the object names a
    // non-NULL default, an explicit input scheme must be exactly that scheme.
    // A scheme-NULL object leaves the explicitly requested scheme in force.
    if let objectScheme = signer?.defaultScheme, objectScheme != scheme {
      return .failure(Self.parameterError(Self.rcScheme, 2))
    }
    return .success(scheme)
  }

  /// Complete one attestation command after all handle, authorization and
  /// parameter validation has succeeded. The caller has already integrated
  /// the clock and supplies exactly the type-specific attested union bytes.
  /// TPM_RH_NULL produces the architecture's NULL signature and the permanent
  /// null handle's four-octet Name as qualifiedSigner; like an owner-hierarchy
  /// key it receives privacy-masked
  /// common counter and firmware evidence. A provisioned signer instead signs
  /// in its own custody, and only a structurally exact TPMT_SIGNATURE for the
  /// effective scheme may leave the device.
  private mutating func attestationReply(
    type: UInt16, signer: VirtualTPMProvisionedAttestationKey?, qualifying: [UInt8],
    scheme: VirtualTPMSignatureScheme, typeSpecific: [UInt8], sessionCount: Int
  ) -> [UInt8] {
    let qualifiedSigner = signer?.qualifiedName ?? [0, 4, 0x40, 0, 0, 7]
    var attestation: [UInt8] = []
    tpmAppendBE(&attestation, 0xff54_4347, 4)
    tpmAppendBE(&attestation, UInt64(type), 2)
    attestation.append(contentsOf: qualifiedSigner)
    tpmAppendBE(&attestation, UInt64(qualifying.count), 2)
    attestation.append(contentsOf: qualifying)
    var attestedResetCount = resetCount
    var attestedRestartCount = restartCount
    var attestedFirmwareVersion = firmwareVersion
    let privacyMasked = signer.map { $0.hierarchy == .owner } ?? true
    if privacyMasked {
      guard let proof = hierarchyProof(0x4000_0001) else { return Self.failure(Self.rcFailure) }
      let obfuscation = Self.attestationObfuscation(
        proof: proof, qualifiedName: qualifiedSigner)
      attestedFirmwareVersion &+= obfuscation.firmware
      attestedResetCount &+= obfuscation.reset
      attestedRestartCount &+= obfuscation.restart
    }
    tpmAppendBE(&attestation, clockLogicalMilliseconds, 8)
    tpmAppendBE(&attestation, UInt64(attestedResetCount), 4)
    tpmAppendBE(&attestation, UInt64(attestedRestartCount), 4)
    attestation.append(clockSafe ? 1 : 0)
    tpmAppendBE(&attestation, attestedFirmwareVersion, 8)
    attestation.append(contentsOf: typeSpecific)

    let signature: [UInt8]
    if let signer {
      guard let signed = signer.signer.signAttestation(attestation, scheme: scheme),
        Self.validSignature(
          signed, scheme: scheme,
          rsaKeyBits: signer.publicArea[1] == 0x01 ? Self.attestationRSAKeyBits(signer.publicArea) : nil,
          eccCurveBytes: signer.publicArea[1] == 0x23
            ? Self.attestationPublicAreaECCCurveBytes(signer.publicArea) : nil)
      else { return Self.failure(Self.rcFailure) }
      signature = signed
    } else {
      // TPMT_SIGNATURE for TPM_ALG_NULL has no hash or union arm.
      signature = [0, 0x10]
    }
    var body: [UInt8] = []
    tpmAppendBE(&body, UInt64(attestation.count), 2)
    body.append(contentsOf: attestation)
    body.append(contentsOf: signature)
    // Attestation publishes the clock state outside the chip. If this
    // happens after Shutdown, the saved orderly state no longer represents
    // what the guest can prove happened before power loss.
    invalidateOrderlyShutdown()
    return Self.success(tag: 0x8002, body: body, sessions: true, sessionCount: sessionCount)
  }

  /// TPM2_ReadPublic for a machine-provisioned persistent attestation key.
  /// Runtime object creation is outside this machine profile, but reading the
  /// public half of a provisioned object is exact persistent-object behavior:
  /// the marshalled TPMT_PUBLIC and the SHA-256 object Name, with no private
  /// byte ever crossing the device boundary.
  private func readPublic(_ command: [UInt8]) -> [UInt8] {
    guard command.count == 14 else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    guard let raw = tpmBE(command, 10, 4), raw <= UInt64(UInt32.max),
      let key = attestationKeys[UInt32(raw)]
    else { return Self.failure(Self.handleError(Self.rcHandle, 1)) }
    var body: [UInt8] = []
    tpmAppendBE(&body, UInt64(key.publicArea.count), 2)
    body.append(contentsOf: key.publicArea)
    body.append(contentsOf: key.name)
    body.append(contentsOf: key.qualifiedName)
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  /// TPM2_Certify. Both object handles authorize in handle order through
  /// password sessions; the signing key then signs TPM-generated evidence of
  /// the certified object's exact Name and qualified Name. TPM_RH_NULL is an
  /// architectural signing handle too: it returns the same attestation with
  /// the permanent null handle's four-octet Name as qualified signer and a
  /// NULL signature. Anonymous signing
  /// schemes are outside this profile, so a real signer's certified qualified
  /// Name is never suppressed.
  private mutating func certify(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 22, let rawObject = tpmBE(command, 10, 4),
      let rawSigner = tpmBE(command, 14, 4),
      rawObject <= UInt64(UInt32.max), rawSigner <= UInt64(UInt32.max)
    else { return Self.failure(Self.rcInsufficient) }
    guard let object = attestationKeys[UInt32(rawObject)] else {
      return Self.failure(Self.handleError(Self.rcHandle, 1))
    }
    let signer: VirtualTPMProvisionedAttestationKey?
    if rawSigner == UInt64(Self.nullHierarchyHandle) {
      signer = nil
    } else {
      guard let resolved = attestationKeys[UInt32(rawSigner)] else {
        return Self.failure(Self.handleError(Self.rcHandle, 2))
      }
      signer = resolved
    }
    let sessions: VirtualTPMTwoPasswordSessions
    switch Self.twoPasswordSessions(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): sessions = value
    }
    guard attestationCredentialValid(object, password: sessions.first.password) else {
      return Self.failure(attestationCredentialFailure(object, session: 1))
    }
    guard attestationCredentialValid(signer, password: sessions.second.password) else {
      return Self.failure(attestationCredentialFailure(signer, session: 2))
    }

    var position = sessions.end
    guard position <= command.count - 2,
      let qualifyingSize64 = tpmBE(command, position, 2), qualifyingSize64 <= 64
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    let qualifyingSize = Int(qualifyingSize64)
    position += 2
    guard qualifyingSize <= command.count - position else {
      return Self.failure(Self.parameterError(Self.rcSize, 1))
    }
    let qualifying = Array(command[position..<(position + qualifyingSize)])
    position += qualifyingSize

    let scheme: VirtualTPMSignatureScheme
    switch Self.selectAttestationScheme(command, position: &position, signer: signer) {
    case .failure(let code): return Self.failure(code)
    case .success(let selected): scheme = selected
    }
    guard position == command.count else {
      return Self.failure(Self.parameterError(Self.rcSize, 2))
    }

    integrateClocks(now: clock.monotonicNanoseconds())
    var certified: [UInt8] = []
    certified.append(contentsOf: object.name)
    certified.append(contentsOf: object.qualifiedName)
    return attestationReply(
      type: 0x8017, signer: signer, qualifying: qualifying, scheme: scheme,
      typeSpecific: certified, sessionCount: 2)
  }

  /// TPM2_GetTime. The endorsement hierarchy authorizes the privacy
  /// administrator role first and the signing object authorizes second. The
  /// attestation carries the common clock evidence and then the time-specific
  /// TPMS_TIME_INFO and plaintext firmware version required by TPM_ST_ATTEST_TIME;
  /// owner-hierarchy signers and TPM_RH_NULL still have the common reset,
  /// restart and firmware evidence additively masked exactly as the
  /// architecture's privacy rule requires.
  private mutating func getTime(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 22, let privacyHandle = tpmBE(command, 10, 4),
      let rawSigner = tpmBE(command, 14, 4), rawSigner <= UInt64(UInt32.max)
    else { return Self.failure(Self.rcInsufficient) }
    guard privacyHandle == 0x4000_000b else {
      return Self.failure(Self.handleError(Self.rcHandle, 1))
    }
    let signer: VirtualTPMProvisionedAttestationKey?
    if rawSigner == UInt64(Self.nullHierarchyHandle) {
      signer = nil
    } else {
      guard let resolved = attestationKeys[UInt32(rawSigner)] else {
        return Self.failure(Self.handleError(Self.rcHandle, 2))
      }
      signer = resolved
    }
    let sessions: VirtualTPMTwoPasswordSessions
    switch Self.twoPasswordSessions(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): sessions = value
    }
    guard tpmEqualSecret(sessions.first.password, endorsementAuthorization) else {
      return Self.failure(Self.sessionError(Self.rcBadAuth, 1))
    }
    guard attestationCredentialValid(signer, password: sessions.second.password) else {
      return Self.failure(attestationCredentialFailure(signer, session: 2))
    }

    var position = sessions.end
    guard position <= command.count - 2,
      let qualifyingSize64 = tpmBE(command, position, 2), qualifyingSize64 <= 64
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    let qualifyingSize = Int(qualifyingSize64)
    position += 2
    guard qualifyingSize <= command.count - position else {
      return Self.failure(Self.parameterError(Self.rcSize, 1))
    }
    let qualifying = Array(command[position..<(position + qualifyingSize)])
    position += qualifyingSize

    let scheme: VirtualTPMSignatureScheme
    switch Self.selectAttestationScheme(command, position: &position, signer: signer) {
    case .failure(let code): return Self.failure(code)
    case .success(let selected): scheme = selected
    }
    guard position == command.count else {
      return Self.failure(Self.parameterError(Self.rcSize, 2))
    }

    integrateClocks(now: clock.monotonicNanoseconds())
    var timeEvidence: [UInt8] = []
    tpmAppendBE(&timeEvidence, timeLogicalMilliseconds, 8)
    tpmAppendBE(&timeEvidence, clockLogicalMilliseconds, 8)
    tpmAppendBE(&timeEvidence, UInt64(resetCount), 4)
    tpmAppendBE(&timeEvidence, UInt64(restartCount), 4)
    timeEvidence.append(clockSafe ? 1 : 0)
    // The union copy of the firmware version is plaintext even when privacy
    // masking changed the common TPMS_ATTEST copy.
    tpmAppendBE(&timeEvidence, firmwareVersion, 8)
    return attestationReply(
      type: 0x8019, signer: signer, qualifying: qualifying, scheme: scheme,
      typeSpecific: timeEvidence, sessionCount: 2)
  }

  /// TPM2_Quote. The command signs TPM-generated evidence rather than caller
  /// bytes: magic, quote type, the key's qualified signer (empty for
  /// TPM_RH_NULL), exact qualifying data, the integrated clock evidence,
  /// firmware version, selected PCR set and the digest of the concatenated
  /// selected PCR contents. Authorization is the key's authValue through the
  /// one password session, or the architectural empty TPM_RH_NULL authValue.
  /// A provisioned private-key operation is delegated to the key object; the
  /// device accepts only a complete TPMT_SIGNATURE whose selectors exactly
  /// name the effective scheme, so malformed host evidence cannot become a
  /// successful TPM reply.
  private mutating func quote(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 23, let rawHandle = tpmBE(command, 10, 4),
      rawHandle <= UInt64(UInt32.max)
    else { return Self.failure(Self.rcInsufficient) }
    let key: VirtualTPMProvisionedAttestationKey?
    if rawHandle == UInt64(Self.nullHierarchyHandle) {
      key = nil
    } else {
      guard let resolved = attestationKeys[UInt32(rawHandle)] else {
        return Self.failure(Self.handleError(Self.rcHandle, 1))
      }
      key = resolved
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard attestationCredentialValid(key, password: session.password) else {
      return Self.failure(attestationCredentialFailure(key, session: 1))
    }

    var position = session.end
    guard position <= command.count - 2,
      let qualifyingSize64 = tpmBE(command, position, 2), qualifyingSize64 <= 64
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    let qualifyingSize = Int(qualifyingSize64)
    position += 2
    guard qualifyingSize <= command.count - position else {
      return Self.failure(Self.parameterError(Self.rcSize, 1))
    }
    let qualifying = Array(command[position..<(position + qualifyingSize)])
    position += qualifyingSize

    let scheme: VirtualTPMSignatureScheme
    switch Self.selectAttestationScheme(command, position: &position, signer: key) {
    case .failure(let code): return Self.failure(code)
    case .success(let selected): scheme = selected
    }

    guard position <= command.count - 4, let selectionCount64 = tpmBE(command, position, 4),
      selectionCount64 <= 3
    else { return Self.failure(Self.parameterError(Self.rcValue, 3)) }
    position += 4
    var marshalledSelection: [UInt8] = []
    tpmAppendBE(&marshalledSelection, selectionCount64, 4)
    var selectedPcrs: [Int] = []
    for _ in 0..<Int(selectionCount64) {
      guard position <= command.count - 3, let selectionHash = tpmBE(command, position, 2),
        selectionHash == 0x000b || selectionHash == 0x000c || selectionHash == 0x000d
      else { return Self.failure(Self.parameterError(Self.rcHash, 3)) }
      position += 2
      // PCRs 8...12 fit in two bytes, and Tarwin's canonical quote command
      // uses exactly that form. Three bytes is the full 24-PCR bank
      // representation; omitted high bytes are zero bits, not malformed
      // input. No other width can name the canonical measured set without
      // exceeding the bank.
      guard command[position] == 2 || command[position] == 3 else {
        return Self.failure(Self.parameterError(Self.rcSize, 3))
      }
      let size = Int(command[position])
      position += 1
      guard size <= command.count - position else {
        return Self.failure(Self.parameterError(Self.rcSize, 3))
      }
      var bitmap = Array(command[position..<(position + size)])
      position += size
      if selectionHash == 0x000b {
        for pcr in 0..<(size * 8)
        where bitmap[pcr / 8] & UInt8(1 << (pcr % 8)) != 0 {
          selectedPcrs.append(pcr)
        }
      } else {
        // TPMI_ALG_HASH accepts every hash algorithm implemented by the TPM,
        // but only the SHA-256 PCR bank exists. As in the reference PCR
        // filter, a selection for another implemented hash remains in the
        // attested TPML_PCR_SELECTION with every bit clear and contributes
        // no bytes to the concatenated PCR input.
        bitmap = [UInt8](repeating: 0, count: size)
      }
      tpmAppendBE(&marshalledSelection, selectionHash, 2)
      marshalledSelection.append(UInt8(size))
      marshalledSelection.append(contentsOf: bitmap)
    }
    guard position == command.count else {
      return Self.failure(Self.parameterError(Self.rcSize, 3))
    }

    var concatenatedPcrs: [UInt8] = []
    for pcr in selectedPcrs { concatenatedPcrs.append(contentsOf: pcrs[pcr]) }
    // Quote uses the hash arm of the effective signature scheme for its PCR
    // digest. The PCR values themselves remain the bank's SHA-256 contents;
    // only the digest over their concatenation changes with the scheme.
    let pcrDigest: [UInt8]
    switch scheme.hash {
    case 0x000c: pcrDigest = TPM2SHA512Family.hash384(concatenatedPcrs)
    case 0x000d: pcrDigest = TPM2SHA512Family.hash512(concatenatedPcrs)
    default: pcrDigest = TPM2SHA256.hash(concatenatedPcrs)
    }

    integrateClocks(now: clock.monotonicNanoseconds())
    var quoteEvidence: [UInt8] = []
    quoteEvidence.append(contentsOf: marshalledSelection)
    tpmAppendBE(&quoteEvidence, UInt64(pcrDigest.count), 2)
    quoteEvidence.append(contentsOf: pcrDigest)
    return attestationReply(
      type: 0x8018, signer: key, qualifying: qualifying, scheme: scheme,
      typeSpecific: quoteEvidence, sessionCount: 1)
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
    case 0:  // TPM_CAP_ALGS: the object, hash and signing algorithms of this profile.
      // TPMA_ALGORITHM bit values are asymmetric=1, hash=4, object=8 and
      // signing=256. SHA-384/SHA-512 are present because Quote's PCR digest
      // uses the signature-scheme hash even though the measurement bank is
      // SHA-256; the provisioned RSA/ECC objects and their three signing
      // schemes are likewise implementation capabilities independent of how
      // many keys a particular machine image provisions.
      let algorithms: [(UInt32, UInt32)] = [
        (0x0001, 1 | 8),  // RSA object type
        (0x000b, 4),  // SHA-256
        (0x000c, 4),  // SHA-384
        (0x000d, 4),  // SHA-512
        (0x0014, 1 | 256),  // RSASSA
        (0x0016, 1 | 256),  // RSA-PSS
        (0x0018, 1 | 256),  // ECDSA
        (0x0023, 1 | 8),  // ECC object type
      ]
      let entries = algorithms.filter { $0.0 >= property }.map { algorithm, attributes in
        var out: [UInt8] = []
        tpmAppendBE(&out, UInt64(algorithm), 2)
        tpmAppendBE(&out, UInt64(attributes), 4)
        return out
      }
      return finishList(entries)
    case 1:  // TPM_CAP_HANDLES: preprovisioned NV indexes and live sequences.
      // The property selects the handle type in its high byte and the first
      // handle in its low bytes. Hash/event sequences are transient objects:
      // although they are not keying objects, their 0x80000000-family handles
      // are exactly the resources a TRM must be able to enumerate. PCR handles
      // name the implemented PCR bank. Permanent handles name the architectural
      // provisioning, hierarchy, password and lockout entities. Persistent
      // handles name the machine-provisioned attestation keys.
      // Loaded-session and saved-session families are valid but empty because
      // this profile has no session contexts.
      let handleType = property >> 24
      guard [UInt32(0x00), 0x01, 0x02, 0x03, 0x40, 0x80, 0x81].contains(handleType)
      else { return Self.failure(Self.parameterError(Self.rcHandle, 2)) }
      let handles: [UInt32]
      switch handleType {
      case 0x00: handles = (0..<Self.pcrCount).map { UInt32($0) }
      case 0x01: handles = nv.keys.sorted()
      case 0x40:
        handles = [
          0x4000_0001, 0x4000_0007, 0x4000_0009, 0x4000_000a,
          0x4000_000b, 0x4000_000c, 0x4000_000d,
        ]
      case 0x80: handles = sequences.keys.sorted()
      case 0x81: handles = attestationKeys.keys.sorted()
      default: handles = []
      }
      let entries = handles.filter { $0 >= property }.map { handle in
        var out: [UInt8] = []
        tpmAppendBE(&out, UInt64(handle), 4)
        return out
      }
      return finishList(entries)
    case 2:  // TPM_CAP_COMMANDS
      let commands: [(UInt32, UInt32)] = [
        (0x128, 0x0040_0000 | (1 << 25)),
        (0x129, 0x0040_0000 | (1 << 25)), (0x130, 1 << 25),
        (0x132, 0x0040_0000 | (1 << 25)),
        (0x134, 0x0040_0000 | (2 << 25)), (0x135, 0x0040_0000 | (2 << 25)),
        (0x136, 0x0040_0000 | (2 << 25)), (0x137, 0x0040_0000 | (2 << 25)),
        (0x138, 0x0040_0000 | (2 << 25)),
        (0x139, 0x0040_0000 | (1 << 25)), (0x13a, 0x0040_0000 | (1 << 25)),
        (0x13c, 1 << 25), (0x13d, 1 << 25),
        (0x13e, 1 << 25), (0x143, 0), (0x144, 0), (0x145, 0), (0x148, 2 << 25),
        (0x14c, 2 << 25), (0x14e, 2 << 25),
        (0x14f, 0x0040_0000 | (2 << 25)), (0x158, 1 << 25), (0x15c, 1 << 25),
        (0x165, 0), (0x169, 1 << 25), (0x173, 1 << 25),
        (0x17a, 0), (0x17b, 0), (0x17c, 0), (0x17d, 0), (0x17e, 0), (0x181, 0),
        (0x182, 1 << 25), (0x184, 3 << 25), (0x185, 2 << 25), (0x186, 0),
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
      guard property == 0 else { return Self.failure(Self.parameterError(Self.rcValue, 2)) }
      var entry: [UInt8] = []
      tpmAppendBE(&entry, 0x000b, 2)
      entry.append(3)
      entry.append(contentsOf: [0xff, 0xff, 0xff])
      // Unlike the ordinary paginated capabilities, the architecture requires
      // the complete PCR allocation in one response and moreData=NO even
      // when the caller supplies propertyCount=0.
      var list: [UInt8] = []
      tpmAppendBE(&list, 1, 4)
      list.append(contentsOf: entry)
      var body: [UInt8] = [0]
      tpmAppendBE(&body, cap, 4)
      body.append(contentsOf: list)
      return Self.success(tag: 0x8001, body: body, sessions: false)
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
    case 8, 10:  // ECC curves and ACT handles: none exist.
      return finishList([])
    case 9:  // TPM_CAP_AUTH_POLICIES: empty policies on the policy-bearing permanent handles.
      guard property >> 24 == 0x40 else {
        return Self.failure(Self.parameterError(Self.rcValue, 2))
      }
      let policyHandles: [UInt32] = [0x4000_0001, 0x4000_000a, 0x4000_000b, 0x4000_000c]
      let entries = policyHandles.filter { $0 >= property }.map { handle in
        var out: [UInt8] = []
        tpmAppendBE(&out, UInt64(handle), 4)
        // Every hierarchy policy in this machine profile is the Empty Policy:
        // TPMT_HA selects TPM_ALG_NULL and therefore has no digest bytes.
        tpmAppendBE(&out, 0x0010, 2)
        return out
      }
      return finishList(entries)
    case 6:  // TPM_CAP_TPM_PROPERTIES: the fixed and implemented variable groups.
      let fixed: UInt32 = 0x100
      // The fixed capability is the architectural publication of the same
      // vendor firmware evidence that attestation carries in
      // TPMS_ATTEST.firmwareVersion: the capability pair is not a separate
      // compile-time version with its own identity.
      let firmwareVersion1 = UInt32(truncatingIfNeeded: firmwareVersion >> 32)
      let firmwareVersion2 = UInt32(truncatingIfNeeded: firmwareVersion)
      var values: [(UInt32, UInt32)] = [
        (fixed, 0x322e_3000), (fixed + 1, 0), (fixed + 2, 159),
        (fixed + 3, 312), (fixed + 4, 2019), (fixed + 5, 0x5456_4d4d),
        (fixed + 6, 0x5456_4d4d), (fixed + 7, 0), (fixed + 8, 0), (fixed + 9, 0),
        (fixed + 10, 1), (fixed + 11, firmwareVersion1), (fixed + 12, firmwareVersion2),
        (fixed + 13, UInt32(Self.nvBufferLimit)),
        (fixed + 14, UInt32(VirtualTPMSequence.slotCount)), (fixed + 15, 0),
        (fixed + 16, 0), (fixed + 17, 0), (fixed + 18, UInt32(Self.pcrCount)),
        (fixed + 19, 3), (fixed + 20, 0), (fixed + 22, 8), (fixed + 23, 2048),
        // PT_FIXED+21 is architecturally skipped. Memory is compartmentalized
        // (zero). Clock has no lower-resolution NV shadow in this machine
        // model: every millisecond of the logical value is machine state, so
        // its update interval is one millisecond. Context saving is outside
        // the profile, hence the NULL context cipher and zero key size/orderly
        // count below.
        (fixed + 24, 0), (fixed + 25, 1), (fixed + 26, 0x000b), (fixed + 27, 0x0010),
        (fixed + 28, 0), (fixed + 29, 0),
        (fixed + 30, UInt32(Self.commandLimit)), (fixed + 31, UInt32(Self.commandLimit)),
        (fixed + 32, 32), (fixed + 33, 0), (fixed + 34, 0),
        (fixed + 35, 0), (fixed + 36, 0), (fixed + 37, 0), (fixed + 38, 0),
        (fixed + 39, 0), (fixed + 40, 0), (fixed + 41, 34), (fixed + 42, 34),
        (fixed + 43, 0), (fixed + 44, UInt32(Self.nvBufferLimit)), (fixed + 45, 0),
        (fixed + 46, 1024),
      ]
      // PT_VAR + 14...18 are the live dictionary-attack parameters. They are
      // variable properties rather than machine-input constants because bad
      // authValues, self-healing and the two lockout control commands change
      // them. This profile still has no NV write rate limiting, so its write
      // recovery property is architecturally zero.
      let variable: UInt32 = 0x200
      values += [
        (variable + 14, dictionaryAttackFailedTries),
        (variable + 15, dictionaryAttackMaxTries),
        (variable + 16, dictionaryAttackRecoveryTime),
        (variable + 17, dictionaryAttackLockoutRecovery),
        (variable + 18, 0),
      ]
      let entries = values.filter { $0.0 >= property }.map {
        capabilityEntry(property: $0.0, value: $0.1)
      }
      return finishList(entries)
    default:
      return Self.failure(Self.parameterError(Self.rcValue, 1))
    }
  }

  /// TPM2_NV_Certify. The signing object is the first authorization and the
  /// NV read authority the second, exactly in handle order; nvIndex itself is
  /// not an authorization handle. A nonzero size or offset certifies that
  /// exact byte range in TPM_ST_ATTEST_NV. The architectural zero/zero form
  /// instead certifies a digest of the whole written index in
  /// TPM_ST_ATTEST_NV_DIGEST, using the hash arm of the effective signing
  /// scheme. TPM_RH_NULL signing follows the common unsigned-attestation
  /// rule.
  private mutating func nvCertify(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 26, let rawSigner = tpmBE(command, 10, 4),
      let authHandle = tpmBE(command, 14, 4), let rawIndex = tpmBE(command, 18, 4),
      rawSigner <= UInt64(UInt32.max)
    else { return Self.failure(Self.rcInsufficient) }
    let signer: VirtualTPMProvisionedAttestationKey?
    if rawSigner == UInt64(Self.nullHierarchyHandle) {
      signer = nil
    } else {
      guard let resolved = attestationKeys[UInt32(rawSigner)] else {
        return Self.failure(Self.handleError(Self.rcHandle, 1))
      }
      signer = resolved
    }
    guard let index = nvIndex(rawIndex) else {
      return Self.failure(Self.handleError(Self.rcHandle, 3))
    }
    let sessions: VirtualTPMTwoPasswordSessions
    switch Self.twoPasswordSessions(command, sizeAt: 22) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): sessions = value
    }
    guard attestationCredentialValid(signer, password: sessions.first.password) else {
      return Self.failure(attestationCredentialFailure(signer, session: 1))
    }
    guard nvCredentialValid(index, authHandle: authHandle, password: sessions.second.password, write: false)
    else {
      return Self.failure(nvCredentialFailure(index, authHandle: authHandle, write: false, session: 2))
    }

    var position = sessions.end
    guard position <= command.count - 2,
      let qualifyingSize64 = tpmBE(command, position, 2), qualifyingSize64 <= 64
    else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    let qualifyingSize = Int(qualifyingSize64)
    position += 2
    guard qualifyingSize <= command.count - position else {
      return Self.failure(Self.parameterError(Self.rcSize, 1))
    }
    let qualifying = Array(command[position..<(position + qualifyingSize)])
    position += qualifyingSize

    let scheme: VirtualTPMSignatureScheme
    switch Self.selectAttestationScheme(command, position: &position, signer: signer) {
    case .failure(let code): return Self.failure(code)
    case .success(let selected): scheme = selected
    }
    guard position <= command.count - 4, let size = tpmBE(command, position, 2),
      let offset = tpmBE(command, position + 2, 2)
    else { return Self.failure(Self.parameterError(Self.rcSize, 3)) }
    position += 4
    guard position == command.count else {
      return Self.failure(Self.parameterError(Self.rcSize, 4))
    }

    if index.attributes & VirtualTPMNVIndex.readLocked != 0 { return Self.failure(Self.rcNVLocked) }
    guard nvAccessPermitted(index, authHandle: authHandle, write: false)
    else { return Self.failure(Self.rcNVAuthorization) }
    if index.attributes & VirtualTPMNVIndex.written == 0 {
      return Self.failure(Self.rcNVUninitialized)
    }
    guard size + offset <= UInt64(index.data.count) else { return Self.failure(Self.rcNVRange) }
    guard size <= UInt64(Self.nvBufferLimit) else {
      return Self.failure(Self.parameterError(Self.rcValue, 3))
    }

    var nvEvidence: [UInt8] = []
    nvEvidence.append(contentsOf: index.name())
    let type: UInt16
    if size != 0 || offset != 0 {
      type = 0x8014
      tpmAppendBE(&nvEvidence, offset, 2)
      tpmAppendBE(&nvEvidence, size, 2)
      nvEvidence.append(contentsOf: index.data[Int(offset)..<Int(offset + size)])
    } else {
      type = 0x801c
      let digest: [UInt8]
      switch scheme.hash {
      case 0x000c: digest = TPM2SHA512Family.hash384(index.data)
      case 0x000d: digest = TPM2SHA512Family.hash512(index.data)
      default: digest = TPM2SHA256.hash(index.data)
      }
      tpmAppendBE(&nvEvidence, UInt64(digest.count), 2)
      nvEvidence.append(contentsOf: digest)
    }

    integrateClocks(now: clock.monotonicNanoseconds())
    return attestationReply(
      type: type, signer: signer, qualifying: qualifying, scheme: scheme,
      typeSpecific: nvEvidence, sessionCount: 2)
  }

  private func nvPublic(_ command: [UInt8]) -> [UInt8] {
    guard command.count == 14 else { return Self.failure(Self.parameterError(Self.rcSize, 1)) }
    guard let raw = tpmBE(command, 10, 4) else { return Self.failure(Self.rcInsufficient) }
    guard let index = nvIndex(raw) else { return Self.failure(Self.handleError(Self.rcHandle, 1)) }
    var body: [UInt8] = []
    let publicArea = index.publicArea()
    tpmAppendBE(&body, UInt64(publicArea.count), 2)
    body.append(contentsOf: publicArea)
    body.append(contentsOf: index.name())
    return Self.success(tag: 0x8001, body: body, sessions: false)
  }

  private mutating func nvRead(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 23 else { return Self.failure(Self.rcInsufficient) }
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4)
    else { return Self.failure(Self.rcInsufficient) }
    guard let index = nvIndex(rawIndex) else { return Self.failure(Self.handleError(Self.rcHandle, 2)) }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard nvCredentialValid(index, authHandle: authHandle, password: session.password, write: false)
    else { return Self.failure(nvCredentialFailure(index, authHandle: authHandle, write: false)) }
    guard session.end + 4 == command.count, let size = tpmBE(command, session.end, 2),
      let offset = tpmBE(command, session.end + 2, 2)
    else { return Self.failure(Self.parameterError(Self.rcSize, 2)) }
    if index.attributes & VirtualTPMNVIndex.readLocked != 0 { return Self.failure(Self.rcNVLocked) }
    guard nvAccessPermitted(index, authHandle: authHandle, write: false)
    else { return Self.failure(Self.rcNVAuthorization) }
    if index.attributes & VirtualTPMNVIndex.written == 0 {
      return Self.failure(Self.rcNVUninitialized)
    }
    guard size <= UInt64(Self.nvBufferLimit) else {
      return Self.failure(Self.parameterError(Self.rcValue, 1))
    }
    guard offset <= UInt64(index.data.count) else {
      return Self.failure(Self.parameterError(Self.rcValue, 2))
    }
    guard size <= UInt64(index.data.count) - offset else { return Self.failure(Self.rcNVRange) }
    var body: [UInt8] = []
    tpmAppendBE(&body, size, 2)
    body.append(contentsOf: index.data[Int(offset)..<Int(offset + size)])
    return Self.success(tag: 0x8002, body: body, sessions: true)
  }

  private mutating func nvWrite(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 23 else { return Self.failure(Self.rcInsufficient) }
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4)
    else { return Self.failure(Self.rcInsufficient) }
    guard var index = nvIndex(rawIndex) else {
      return Self.failure(Self.handleError(Self.rcHandle, 2))
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard nvCredentialValid(index, authHandle: authHandle, password: session.password, write: true)
    else { return Self.failure(nvCredentialFailure(index, authHandle: authHandle, write: true)) }
    guard session.end + 4 <= command.count, let size = tpmBE(command, session.end, 2),
      size <= UInt64(Self.nvBufferLimit),
      session.end + 2 + Int(size) + 2 == command.count,
      let offset = tpmBE(command, session.end + 2 + Int(size), 2)
    else { return Self.failure(Self.parameterError(Self.rcNVRange, 2)) }
    // TPM2_NV_Write is the ordinary index's write path. Counters, bit
    // fields and hash chains each have exactly one command of their own.
    // Session authorization is evaluated before the lock state; lock state
    // is then evaluated before the index type, matching the common NV write
    // access path. TPM2_NV_Write's own wrong-type answer is the unadorned
    // architectural attributes error.
    if index.attributes & VirtualTPMNVIndex.writeLocked != 0 { return Self.failure(Self.rcNVLocked) }
    guard nvAccessPermitted(index, authHandle: authHandle, write: true)
    else { return Self.failure(Self.rcNVAuthorization) }
    if index.type != VirtualTPMNVIndex.ordinary { return Self.failure(Self.rcAttributes) }
    guard offset <= UInt64(index.data.count) else {
      return Self.failure(Self.parameterError(Self.rcValue, 2))
    }
    guard size <= UInt64(index.data.count) - offset else { return Self.failure(Self.rcNVRange) }
    if index.attributes & VirtualTPMNVIndex.writeAll != 0, Int(size) != index.data.count {
      return Self.failure(Self.rcNVRange)
    }
    index.write(command[(session.end + 2)..<(session.end + 2 + Int(size))], at: Int(offset))
    nv[index.index] = index
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  private mutating func nvIncrement(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 18 else { return Self.failure(Self.rcInsufficient) }
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4)
    else { return Self.failure(Self.rcInsufficient) }
    guard var index = nvIndex(rawIndex) else {
      return Self.failure(Self.handleError(Self.rcHandle, 2))
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end == command.count else {
      return Self.failure(nvCredentialFailure(
        index, authHandle: authHandle, write: true, countFailure: false))
    }
    guard nvCredentialValid(index, authHandle: authHandle, password: session.password, write: true)
    else { return Self.failure(nvCredentialFailure(index, authHandle: authHandle, write: true)) }
    if index.attributes & VirtualTPMNVIndex.writeLocked != 0 { return Self.failure(Self.rcNVLocked) }
    guard nvAccessPermitted(index, authHandle: authHandle, write: true)
    else { return Self.failure(Self.rcNVAuthorization) }
    if index.type != VirtualTPMNVIndex.counter {
      return Self.failure(Self.handleError(Self.rcAttributes, 2))
    }
    index.increment()
    nv[index.index] = index
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// TPM2_NV_SetBits. The bit field index's one write path: the mask's set
  /// bits join the stored ones, clear bits in the mask change nothing, and
  /// the operation is idempotent exactly as the architecture's OR is.
  private mutating func nvSetBits(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 18 else { return Self.failure(Self.rcInsufficient) }
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4)
    else { return Self.failure(Self.rcInsufficient) }
    guard var index = nvIndex(rawIndex) else {
      return Self.failure(Self.handleError(Self.rcHandle, 2))
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end + 8 == command.count else {
      return Self.failure(nvCredentialFailure(
        index, authHandle: authHandle, write: true, countFailure: false))
    }
    guard nvCredentialValid(index, authHandle: authHandle, password: session.password, write: true)
    else { return Self.failure(nvCredentialFailure(index, authHandle: authHandle, write: true)) }
    if index.attributes & VirtualTPMNVIndex.writeLocked != 0 { return Self.failure(Self.rcNVLocked) }
    guard nvAccessPermitted(index, authHandle: authHandle, write: true)
    else { return Self.failure(Self.rcNVAuthorization) }
    if index.type != VirtualTPMNVIndex.bits {
      return Self.failure(Self.handleError(Self.rcAttributes, 2))
    }
    index.orBits(command[session.end..<(session.end + 8)])
    nv[index.index] = index
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// TPM2_NV_Extend. The hash-chain index's one write path: the new contents
  /// are the digest of the old ones concatenated with the extend data, so a
  /// chain of extensions commits to their exact order and contents the way a
  /// PCR's history does.
  private mutating func nvExtend(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 20 else { return Self.failure(Self.rcInsufficient) }
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4)
    else { return Self.failure(Self.rcInsufficient) }
    guard var index = nvIndex(rawIndex) else {
      return Self.failure(Self.handleError(Self.rcHandle, 2))
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end + 2 <= command.count, let size = tpmBE(command, session.end, 2),
      size <= 1024, session.end + 2 + Int(size) == command.count
    else { return Self.failure(Self.parameterError(Self.rcSize, 2)) }
    guard nvCredentialValid(index, authHandle: authHandle, password: session.password, write: true)
    else { return Self.failure(nvCredentialFailure(index, authHandle: authHandle, write: true)) }
    if index.attributes & VirtualTPMNVIndex.writeLocked != 0 { return Self.failure(Self.rcNVLocked) }
    guard nvAccessPermitted(index, authHandle: authHandle, write: true)
    else { return Self.failure(Self.rcNVAuthorization) }
    if index.type != VirtualTPMNVIndex.extend {
      return Self.failure(Self.handleError(Self.rcAttributes, 2))
    }
    index.extendChain(with: command[(session.end + 2)..<command.count])
    nv[index.index] = index
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// TPM2_NV_GlobalWriteLock. Owner or platform provisioning authorization
  /// is the only authority; the command then write-locks exactly those
  /// preprovisioned indexes whose TPMA_NV_GLOBALLOCK bit is set. Indexes
  /// without the bit are untouched, and the per-index reset rules decide
  /// whether the lock is restart-visible or permanently stranded.
  private mutating func nvGlobalWriteLock(_ command: [UInt8]) -> [UInt8] {
    guard command.count >= 18, let authHandle = tpmBE(command, 10, 4)
    else { return Self.failure(Self.rcInsufficient) }
    let credential: [UInt8]
    switch authHandle {
    case 0x4000_0001: credential = ownerAuthorization
    case UInt64(Self.platformHandle): credential = platformAuthorization
    default: return Self.failure(Self.handleError(Self.rcHandle, 1))
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 14) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end == command.count, tpmEqualSecret(session.password, credential)
    else { return Self.failure(Self.sessionError(Self.rcBadAuth, 1)) }
    for handle in nv.keys.sorted() {
      guard var index = nv[handle], index.attributes & VirtualTPMNVIndex.globalLock != 0
      else { continue }
      index.lock(write: true)
      nv[handle] = index
    }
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
    guard let authHandle = tpmBE(command, 10, 4), let rawIndex = tpmBE(command, 14, 4)
    else { return Self.failure(Self.rcInsufficient) }
    guard var index = nvIndex(rawIndex) else {
      return Self.failure(Self.handleError(Self.rcHandle, 2))
    }
    let session: VirtualTPMPasswordSession
    switch Self.passwordSession(command, sizeAt: 18) {
    case .failure(let code): return Self.failure(code)
    case .success(let value): session = value
    }
    guard session.end == command.count else {
      return Self.failure(nvCredentialFailure(
        index, authHandle: authHandle, write: write, countFailure: false))
    }
    guard nvCredentialValid(index, authHandle: authHandle, password: session.password, write: write)
    else { return Self.failure(nvCredentialFailure(index, authHandle: authHandle, write: write)) }
    let lockBit = write ? VirtualTPMNVIndex.writeLocked : VirtualTPMNVIndex.readLocked
    if index.attributes & lockBit == 0 {
      guard nvAccessPermitted(index, authHandle: authHandle, write: write)
      else { return Self.failure(Self.rcNVAuthorization) }
      let authority = write
        ? VirtualTPMNVIndex.writeDefine | VirtualTPMNVIndex.writeUntilRestart
        : VirtualTPMNVIndex.readUntilRestart
      guard index.attributes & authority != 0 else {
        return Self.failure(Self.handleError(Self.rcAttributes, 2))
      }
      index.lock(write: write)
      nv[index.index] = index
    }
    return Self.success(tag: 0x8002, body: [], sessions: true)
  }

  /// The state a stopped machine's record holds (§24.4): the PCRs, those a
  /// Shutdown(STATE) saved, the NV indexes' attributes and contents, generated
  /// hierarchy proof secrets, the loaded sequence objects whole — a paused
  /// measurement is guest-observable and no power boundary excuses its loss —
  /// and whether the TPM has had its post-reset Startup. The current
  /// permanent-entity credentials are guest-mutable nonvolatile state and are
  /// in it. The inventory of indexes and the machine image's initial
  /// provisioning values remain machine configuration rather than state.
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
    // Snapshot state must contain the integrated value and the integrated
    // fractional phase at the same instant. Copying the visible millisecond
    // forward but the older anchor fraction unchanged would discard or
    // replay up to one millisecond across migration.
    let now = clock.monotonicNanoseconds()
    let clockEvidence = Self.elapsedMilliseconds(
      from: clockAnchorNanoseconds, logical: clockLogicalMilliseconds,
      fractionUnits: clockMillisecondFractionUnits, now: now,
      rateAdjustmentPpm: rateAdjustmentPpm)
    let timeEvidence = Self.elapsedMilliseconds(
      from: timeAnchorNanoseconds, logical: timeLogicalMilliseconds,
      fractionUnits: timeMillisecondFractionUnits, now: now,
      rateAdjustmentPpm: rateAdjustmentPpm)
    out.put(clockEvidence.value, 8)
    out.put(timeEvidence.value, 8)
    out.put(clockEvidence.fractionUnits, 8)
    out.put(timeEvidence.fractionUnits, 8)
    out.put(clockSafe && !clockEvidence.hostFailure && !timeEvidence.hostFailure)
    out.put(UInt64(resetCount), 4)
    out.put(UInt64(restartCount), 4)
    out.put(UInt64(UInt32(bitPattern: Int32(rateAdjustmentPpm))), 4)
    out.put(UInt64(sequences.count), 1)
    for key in sequences.keys.sorted() {
      let sequence = sequences[key]!
      out.put(UInt64(key), 4)
      out.put(sequence.event)
      out.put(counted: sequence.auth)
      out.put(counted: sequence.prefix)
      out.put(sequence.firstBufferSeen)
      out.put(sequence.firstBufferTooShort)
      sequence.hasher.encodeState(into: &out)
    }
    // Machine-provisioned attestation objects are immutable machine inputs,
    // so their secret authorization is never written. The public inventory,
    // default schemes and firmware evidence are nevertheless part of the
    // machine-shape contract: a snapshot taken with one key set must not
    // restore into a TPM whose quotes would name another key set. Firmware
    // evidence is observable through TPM_RH_NULL even when no key exists, so
    // a nonzero value must also be machine shape. The zero-key/zero-firmware
    // form remains exactly the record written before attestation existed.
    if !attestationKeys.isEmpty || firmwareVersion != 0 {
      out.put(UInt64(attestationKeys.count), 1)
      for handle in attestationKeys.keys.sorted() {
        let key = attestationKeys[handle]!
        out.put(UInt64(handle), 4)
        out.put(counted: key.publicArea)
        out.put(counted: key.qualifiedName)
        out.put(UInt64(key.hierarchy.rawValue), 1)
        out.put(UInt64(key.defaultScheme?.algorithm ?? 0), 2)
        out.put(UInt64(key.defaultScheme?.hash ?? 0), 2)
      }
      out.put(firmwareVersion, 8)
    }
    // Hierarchy credentials are persistent guest-mutable state. The TVA1
    // discriminator keeps a record written before this state existed from
    // being reinterpreted as authorization bytes. The four current
    // TPM2B_AUTH values then have one canonical order; because each is
    // length-counted the embedded TPM record remains self-delimiting even
    // when the surrounding FIFO state follows it in the same byte string.
    out.bytes += [0x54, 0x56, 0x41, 0x31]
    out.put(counted: ownerAuthorization)
    out.put(counted: endorsementAuthorization)
    out.put(counted: platformAuthorization)
    out.put(counted: lockoutAuthorization)
    // TVA2 extends the record with dictionary-attack state. It is separate
    // from TVA1 so a record written before DA protection existed restores
    // its counters and parameters at the reference manufacturing defaults,
    // without confusing the FIFO transport bytes that follow the core record
    // with this optional suffix.
    out.bytes += [0x54, 0x56, 0x41, 0x32]
    out.put(UInt64(dictionaryAttackFailedTries), 4)
    out.put(UInt64(dictionaryAttackMaxTries), 4)
    out.put(UInt64(dictionaryAttackRecoveryTime), 4)
    out.put(UInt64(dictionaryAttackLockoutRecovery), 4)
    out.put(dictionaryAttackLockoutAuthEnabled)
    out.put(orderlyShutdownMode != nil)
    out.put(UInt64(orderlyShutdownMode ?? 0), 2)
    out.put(dictionaryAttackSelfHealMilliseconds, 8)
    out.put(dictionaryAttackLockoutMilliseconds, 8)
    out.put(poweredTimeOffsetMilliseconds, 8)
    out.put(orderlyShutdownPoweredMilliseconds, 8)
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
    let recordedClockFraction = reader.take(8)
    let recordedTimeFraction = reader.take(8)
    let recordedSafe = reader.flag()
    let recordedResetCount = UInt32(reader.take(4))
    let recordedRestartCount = UInt32(reader.take(4))
    let recordedRate = Int(Int32(bitPattern: UInt32(reader.take(4))))
    let sequenceCount = Int(reader.take(1))
    guard !reader.failed, recordedResetCount != 0,
      recordedClockFraction < 1_000_000_000_000, recordedTimeFraction < 1_000_000_000_000,
      recordedRate >= -150_000, recordedRate <= 150_000,
      sequenceCount <= VirtualTPMSequence.slotCount
    else { return false }
    var recordedSequences: [UInt32: VirtualTPMSequence] = [:]
    for _ in 0..<sequenceCount {
      let handle = UInt32(reader.take(4))
      let event = reader.flag()
      let auth = reader.counted()
      let prefix = reader.counted()
      let firstBufferSeen = reader.flag()
      let firstBufferTooShort = reader.flag()
      guard !reader.failed, prefix.count <= 4, auth.count <= 64,
        handle >= VirtualTPMSequence.firstHandle,
        handle < VirtualTPMSequence.firstHandle &+ UInt32(VirtualTPMSequence.slotCount),
        recordedSequences[handle] == nil, let hasher = TPM2SHA256.decodeState(from: &reader)
      else { return false }
      // The first-buffer evidence has construction invariants too: no buffer
      // can have been short before one existed, and bytes cannot be recorded
      // when no buffer was ever presented. Anything else is foreign state,
      // not a benign variation.
      guard !firstBufferTooShort || firstBufferSeen, firstBufferSeen || prefix.isEmpty
      else { return false }
      recordedSequences[handle] = VirtualTPMSequence(
        event: event, auth: auth, hasher: hasher, prefix: prefix,
        firstBufferSeen: firstBufferSeen, firstBufferTooShort: firstBufferTooShort)
    }
    if !attestationKeys.isEmpty || firmwareVersion != 0 {
      let keyCount = Int(reader.take(1))
      guard keyCount == attestationKeys.count else { return false }
      var seenKeys: Set<UInt32> = []
      for _ in 0..<keyCount {
        let handle = UInt32(reader.take(4))
        let publicArea = reader.counted()
        let qualifiedName = reader.counted()
        let hierarchy = reader.take(1)
        let schemeAlgorithm = UInt16(reader.take(2))
        let schemeHash = UInt16(reader.take(2))
        guard !reader.failed, seenKeys.insert(handle).inserted,
          let key = attestationKeys[handle], key.publicArea == publicArea,
          key.qualifiedName == qualifiedName, key.hierarchy.rawValue == hierarchy
        else { return false }
        let recordedScheme: VirtualTPMSignatureScheme? = schemeAlgorithm == 0 && schemeHash == 0
          ? nil
          : VirtualTPMSignatureScheme(algorithm: schemeAlgorithm, hash: schemeHash)
        guard key.defaultScheme == recordedScheme else { return false }
      }
      guard !reader.failed, reader.take(8) == firmwareVersion else { return false }
    }
    guard reader.take(4) == 0x3141_5654 else { return false }
    let recordedOwnerAuthorization = reader.counted()
    let recordedEndorsementAuthorization = reader.counted()
    let recordedPlatformAuthorization = reader.counted()
    let recordedLockoutAuthorization = reader.counted()
    guard !reader.failed,
      recordedOwnerAuthorization.count <= 64, recordedEndorsementAuthorization.count <= 64,
      recordedPlatformAuthorization.count <= 64, recordedLockoutAuthorization.count <= 64
    else { return false }
    // TVA2 is optional exactly for records written before dictionary-attack
    // protection existed. StateReader is a value type, so probing a copy does
    // not consume transport bytes from an old record; a transport active flag
    // can never equal the marker's leading 'T'.
    var recordedFailedTries: UInt32 = 0
    var recordedMaxTries: UInt32 = 3
    var recordedRecoveryTime: UInt32 = 1000
    var recordedLockoutRecovery: UInt32 = 1000
    var recordedLockoutAuthEnabled = true
    // A pre-DA record cannot prove whether the power cycle it represents
    // was orderly. Treat the missing evidence as non-orderly rather than
    // manufacturing-fresh so upgrading cannot launder a power-failure count.
    var recordedOrderlyShutdownMode: UInt16? = nil
    var recordedSelfHealMilliseconds: UInt64 = 0
    var recordedLockoutMilliseconds: UInt64 = 0
    var recordedPoweredTimeOffsetMilliseconds: UInt64 = 0
    var recordedOrderlyShutdownPoweredMilliseconds: UInt64 = 0
    var extensionProbe = reader
    if extensionProbe.take(4) == 0x3241_5654 {
      reader = extensionProbe
      recordedFailedTries = UInt32(reader.take(4))
      recordedMaxTries = UInt32(reader.take(4))
      recordedRecoveryTime = UInt32(reader.take(4))
      recordedLockoutRecovery = UInt32(reader.take(4))
      recordedLockoutAuthEnabled = reader.flag()
      let hasOrderlyShutdown = reader.flag()
      let orderlyShutdownValue = reader.take(2)
      recordedOrderlyShutdownMode = hasOrderlyShutdown ? UInt16(orderlyShutdownValue) : nil
      recordedSelfHealMilliseconds = reader.take(8)
      recordedLockoutMilliseconds = reader.take(8)
      recordedPoweredTimeOffsetMilliseconds = reader.take(8)
      recordedOrderlyShutdownPoweredMilliseconds = reader.take(8)
      let poweredTimeOverflow = recordedPoweredTimeOffsetMilliseconds > UInt64.max - recordedTime
      let recordedPoweredTime = poweredTimeOverflow
        ? UInt64.max : recordedPoweredTimeOffsetMilliseconds + recordedTime
      guard !reader.failed,
        recordedOrderlyShutdownMode == nil || recordedOrderlyShutdownMode! <= 1,
        recordedOrderlyShutdownMode != nil || recordedOrderlyShutdownPoweredMilliseconds == 0,
        recordedOrderlyShutdownPoweredMilliseconds <= recordedPoweredTime
      else { return false }
    }
    guard !reader.failed else { return false }
    initialized = wasInitialized
    tested = wasTested
    pcrUpdateCounter = counter
    pcrs = recorded
    savedPcrs = saved
    nv = indexes
    hierarchyProofs = proofs
    sequences = recordedSequences
    let anchor = clock.monotonicNanoseconds()
    clockAnchorNanoseconds = anchor
    clockLogicalMilliseconds = recordedClock
    clockMillisecondFractionUnits = recordedClockFraction
    timeAnchorNanoseconds = anchor
    timeLogicalMilliseconds = recordedTime
    timeMillisecondFractionUnits = recordedTimeFraction
    clockSafe = recordedSafe
    resetCount = recordedResetCount
    restartCount = recordedRestartCount
    rateAdjustmentPpm = recordedRate
    ownerAuthorization = recordedOwnerAuthorization
    endorsementAuthorization = recordedEndorsementAuthorization
    platformAuthorization = recordedPlatformAuthorization
    lockoutAuthorization = recordedLockoutAuthorization
    dictionaryAttackFailedTries = recordedFailedTries
    dictionaryAttackMaxTries = recordedMaxTries
    dictionaryAttackRecoveryTime = recordedRecoveryTime
    dictionaryAttackLockoutRecovery = recordedLockoutRecovery
    dictionaryAttackLockoutAuthEnabled = recordedLockoutAuthEnabled
    orderlyShutdownMode = recordedOrderlyShutdownMode
    dictionaryAttackSelfHealMilliseconds = recordedSelfHealMilliseconds
    dictionaryAttackLockoutMilliseconds = recordedLockoutMilliseconds
    poweredTimeOffsetMilliseconds = recordedPoweredTimeOffsetMilliseconds
    orderlyShutdownPoweredMilliseconds = recordedOrderlyShutdownPoweredMilliseconds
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
    let now = clock.monotonicNanoseconds()
    initialized = false
    tested = false
    // Volatile transient objects die at the power/reset boundary with the
    // rest of the execution context.
    sequences.removeAll()
    // Rate correction need not survive a power cycle. Resetting it at the
    // architectural reset boundary avoids implying persistence the platform
    // does not owe the guest.
    rateAdjustmentPpm = 0
    if resetCount != UInt32.max { resetCount += 1 }
    restartCount = 0
    timeLogicalMilliseconds = 0
    timeMillisecondFractionUnits = 0
    timeAnchorNanoseconds = now
    // Power interruption restarts continuous-time DA intervals rather than
    // granting the already elapsed fractional interval credit. An orderly
    // shutdown instead carries all accumulated powered time across the reset
    // boundary by making it the offset of the new uptime lane. The persistent
    // counters and parameters themselves survive either way.
    if orderlyShutdownMode == nil {
      poweredTimeOffsetMilliseconds = 0
      dictionaryAttackSelfHealMilliseconds = 0
      dictionaryAttackLockoutMilliseconds = 0
    } else {
      poweredTimeOffsetMilliseconds = orderlyShutdownPoweredMilliseconds
    }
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
    let executionTimeNanoseconds = clock.monotonicNanoseconds()
    // Time advances whether or not the next command is well formed once the
    // TPM is started; pre-Startup commands stay in the architecture's dark
    // interval. The TPM has no asynchronous lane of its own, so self-healing
    // is integrated at the first command execution point that can observe it.
    // Startup is the one special ordering case: the architecture accounts for
    // the non-orderly power cycle before startup-time updating may heal it.
    if initialized { integrateDictionaryAttack(now: executionTimeNanoseconds) }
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
      // Startup is where the architecture accounts for a power cycle that
      // was not preceded by an orderly Shutdown still applicable to the
      // current volatile state. Manufacturing's first Startup is orderly;
      // each successful Startup then consumes the indication until a new
      // Shutdown records it again.
      if dictionaryAttackRecoveryTime != 0,
        dictionaryAttackFailedTries < dictionaryAttackMaxTries,
        orderlyShutdownMode == nil
      {
        dictionaryAttackFailedTries += 1
      }
      orderlyShutdownMode = nil
      orderlyShutdownPoweredMilliseconds = 0
      // A zero lockoutRecovery means lockoutAuth becomes usable only across
      // the architectural reset-plus-Startup recovery boundary. With any
      // nonzero interval its timed re-enable is the lazy self-healing step.
      if dictionaryAttackLockoutRecovery == 0 { dictionaryAttackLockoutAuthEnabled = true }
      integrateDictionaryAttack(now: executionTimeNanoseconds)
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
      // Sequence objects are volatile in every mode: nothing volatile
      // crosses the power boundary Shutdown models unless it is context-saved,
      // and context saving is outside this profile.
      savedPcrs = mode == 1 ? pcrs : nil
      sequences.removeAll()
      orderlyShutdownMode = UInt16(mode)
      orderlyShutdownPoweredMilliseconds = poweredTimeMilliseconds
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
    case 0x128:  // TPM2_ClockSet
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return clockSet(command)
    case 0x129:  // TPM2_HierarchyChangeAuth
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return hierarchyChangeAuth(command)
    case 0x130:  // TPM2_ClockRateAdjust
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return clockRateAdjust(command)
    case 0x132:  // TPM2_NV_GlobalWriteLock
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvGlobalWriteLock(command)
    case 0x181:  // TPM2_ReadClock
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return clockRead(command)
    case 0x17d:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return hashCommand(command)
    case 0x17a:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return capability(command)
    case 0x158:  // TPM2_Quote
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return quote(command)
    case 0x169:
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return nvPublic(command)
    case 0x173:  // TPM2_ReadPublic
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return readPublic(command)
    case 0x138:
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvLock(command, write: true)
    case 0x139:  // TPM2_DictionaryAttackLockReset
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return dictionaryAttackLockReset(command)
    case 0x13a:  // TPM2_DictionaryAttackParameters
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return dictionaryAttackParameters(command)
    case 0x148:  // TPM2_Certify
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return certify(command)
    case 0x14c:  // TPM2_GetTime
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return getTime(command)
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
    case 0x135:  // TPM2_NV_SetBits
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvSetBits(command)
    case 0x136:  // TPM2_NV_Extend
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvExtend(command)
    case 0x186:  // TPM2_HashSequenceStart
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return hashSequenceStart(command)
    case 0x15c:  // TPM2_SequenceUpdate
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return sequenceUpdate(command)
    case 0x13e:  // TPM2_SequenceComplete
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return sequenceComplete(command)
    case 0x184:  // TPM2_NV_Certify
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return nvCertify(command)
    case 0x185:  // TPM2_EventSequenceComplete
      guard sessions else { return Self.failure(Self.rcAuthMissing) }
      return eventSequenceComplete(command)
    case 0x165:  // TPM2_FlushContext
      guard !sessions else { return Self.failure(Self.rcAuthContext) }
      return flushContext(command)
    default:
      return Self.failure(Self.rcCommandCode)
    }
  }
}
