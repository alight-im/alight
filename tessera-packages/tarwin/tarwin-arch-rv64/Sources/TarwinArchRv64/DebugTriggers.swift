/// Self-hosted kernel debug triggers through the ratified SBI 3.0 Debug
/// Triggers extension (DBTR) and the Sdtrig trigger encodings.
///
/// Machine mode owns RISC-V trigger CSRs. Unlike aarch64 and x64, supervisor
/// kernel code cannot replicate a debug-register image by writing CSRs of its
/// own; DBTR is the architectural firmware boundary. This file owns the exact
/// portable parts of that boundary: capability evidence, kernel-only trigger
/// encodings, little-endian shared-memory records, batch ownership and the
/// fail-closed interpretation of firmware results. Stopped-machine debugger
/// policy, remote replication and the decision to expose a debug image remain
/// composition work.
///
/// The kernel programs triggers for S/HS-mode only. M-mode, U-mode and the
/// virtualized privilege bits are clear, `dmode` is clear as DBTR requires,
/// and every action is the native breakpoint exception. A trigger can therefore
/// stop kernel execution but can neither seize machine mode nor become a covert
/// user- or guest-mode breakpoint merely because an address bit pattern is
/// shared.

/// The package-wide exact SBI transport names. CoVE introduced the transport
/// first; DBTR deliberately reuses the same six-argument boundary rather than
/// adding a second ECALL abstraction with identical semantics.
public typealias Rv64SBIArguments = RvCoveArguments
public typealias Rv64SBITransport = RvCoveTransport

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The executing hart's SBI transport, under its architecture-neutral name.
  public typealias Rv64LocalSBITransport = Rv64LocalCoveTransport
#endif

/// Standard SBI error words used by DBTR. Unknown negative or positive error
/// words are malformed firmware evidence rather than being coerced into one of
/// these cases.
public enum Rv64SBIError: Int64, Equatable, Sendable {
  case failed = -1
  case notSupported = -2
  case invalidParameter = -3
  case denied = -4
  case invalidAddress = -5
  case alreadyAvailable = -6
  case alreadyStarted = -7
  case alreadyStopped = -8
  case noSharedMemory = -9
  case invalidState = -10
  case badRange = -11
  case timeout = -12
  case io = -13
  case deniedLocked = -14
}

/// DBTR extension and function numbers exactly as carried in a7/a6.
public enum Rv64DebugTriggerABI {
  public static let extensionID: UInt32 = 0x4442_5452  // DBTR
  public static let numberOfTriggersFunction: UInt32 = 0
  public static let setSharedMemoryFunction: UInt32 = 1
  public static let readTriggersFunction: UInt32 = 2
  public static let installTriggersFunction: UInt32 = 3
  public static let updateTriggersFunction: UInt32 = 4
  public static let uninstallTriggersFunction: UInt32 = 5
  public static let enableTriggersFunction: UInt32 = 6
  public static let disableTriggersFunction: UInt32 = 7

  /// Four XLEN-bit words in one record, 32 bytes on rv64. The wire order is
  /// little-endian even though Tarwin's admitted rv64 machine shape is also
  /// little-endian; the conversion is explicit because this is firmware ABI.
  public static let recordBytes = 32
  public static let recordWords = 4
  public static let sharedMemoryAlignment = 8

  /// Bytes of shared memory firmware expects for `count` logical triggers, or
  /// nil when the architectural multiplication cannot be represented.
  @_semantics("tarwin.context.any")
  public static func sharedMemoryBytes(triggerCount: UInt64) -> UInt64? {
    let (bytes, overflow) = triggerCount.multipliedReportingOverflow(by: UInt64(recordBytes))
    return overflow ? nil : bytes
  }
}

/// A decoded SBI completion. `error` is nil for a malformed nonzero error
/// word; raw firmware evidence is always retained beside the decode.
public struct Rv64DebugTriggerCompletion: Equatable, Sendable {
  public let raw: RvSBIReturn
  public let error: Rv64SBIError?

  @_semantics("tarwin.context.any")
  public init(raw: RvSBIReturn) {
    self.raw = raw
    error = raw.error == 0 ? nil : Rv64SBIError(rawValue: raw.error)
  }

  @_semantics("tarwin.context.any")
  public var succeeded: Bool { raw.error == 0 }

  /// A nonzero error word outside the ratified SBI error namespace. Positive
  /// words are malformed too: SBI errors are zero or negative.
  @_semantics("tarwin.context.any")
  public var malformedError: Bool { raw.error != 0 && error == nil }

  /// The value half as an unsigned operand. It is meaningful on success of
  /// discovery calls and is the failing record index on install/update failure;
  /// for other failures the SBI contract leaves it unspecified.
  @_semantics("tarwin.context.any")
  public var value: UInt64 { UInt64(bitPattern: raw.value) }
}

/// A firmware refusal whose error word did or did not decode.
public enum Rv64DebugTriggerFirmwareFailure: Equatable, Sendable {
  case error(Rv64SBIError)
  case malformed(Int64)

  @_semantics("tarwin.context.any")
  public init(completion: Rv64DebugTriggerCompletion) {
    if let error = completion.error {
      self = .error(error)
    } else {
      self = .malformed(completion.raw.error)
    }
  }
}

/// Sdtrig trigger types used in tdata1 bits XLEN-1:XLEN-4. Only icount and
/// mcontrol6 are kernel-debug resources here; the other cases exist so readback
/// can identify foreign or malformed evidence exactly.
public enum Rv64DebugTriggerType: UInt64, Equatable, Sendable {
  case none = 0
  case legacy = 1
  case mcontrol = 2
  case icount = 3
  case interrupt = 4
  case exception = 5
  case mcontrol6 = 6
  case externalModule = 7
  case disabled = 15

  @_semantics("tarwin.context.any")
  public init?(rawTypeBits value: UInt64) {
    self.init(rawValue: value >> 60)
  }
}

/// Which data accesses a kernel watchpoint reports.
public enum Rv64WatchedAccess: UInt64, Equatable, Sendable {
  case load = 1
  case store = 2
  case any = 3
}

/// One canonical Sdtrig program carried through DBTR. The raw words are kept
/// because DBTR transports exactly tdata1/tdata2/tdata3; equality therefore
/// includes every architectural control bit rather than a lossy semantic model.
public struct Rv64DebugTriggerProgram: Equatable, Sendable {
  public let tdata1: UInt64
  public let tdata2: UInt64
  public let tdata3: UInt64

  @_semantics("tarwin.context.any")
  fileprivate init(exact tdata1: UInt64, tdata2: UInt64, tdata3: UInt64) {
    self.tdata1 = tdata1
    self.tdata2 = tdata2
    self.tdata3 = tdata3
  }

  /// Validate input or readback as one of the two kernel-native forms this
  /// package publishes. When `allowHitEvidence` is true the hardware-updated
  /// hit/uncertain/pending bits may be nonzero; those bits are never valid in
  /// an install image because they would erase or imitate firing evidence.
  @_semantics("tarwin.context.any")
  public init?(tdata1: UInt64, tdata2: UInt64, tdata3: UInt64, allowHitEvidence: Bool = false) {
    guard Rv64DebugTriggerProgram.valid(
      tdata1: tdata1, tdata2: tdata2, tdata3: tdata3,
      allowHitEvidence: allowHitEvidence)
    else { return nil }
    self.init(exact: tdata1, tdata2: tdata2, tdata3: tdata3)
  }

  /// The canonical icount single-step program. Count is one, action is native
  /// breakpoint, S/HS is enabled and every other privilege and hit bit is zero.
  public static let step = Rv64DebugTriggerProgram(
    exact: (UInt64(3) << 60) | (UInt64(1) << 10) | (UInt64(1) << 7),
    tdata2: 0, tdata3: 0)

  /// tdata1 of an S/HS-only mcontrol6 address trigger. `match` is the exact
  /// architectural match field and `access` the load/store/execute bits.
  @_semantics("tarwin.context.any")
  public static func mcontrol6Control(match: UInt64, access: UInt64) -> UInt64 {
    (UInt64(6) << 60) | (1 << 4) | ((match & 0xf) << 7) | (access & 7)
  }

  /// tdata1 used to discover whether any trigger can support Tarwin's
  /// supervisor execution-breakpoint shape.
  @_semantics("tarwin.context.any")
  public static var breakpointDiscoveryControl: UInt64 {
    mcontrol6Control(match: 0, access: 4)
  }

  /// tdata1 used to discover whether any trigger can support Tarwin's
  /// supervisor NAPOT memory-range watch shape.
  @_semantics("tarwin.context.any")
  public static var napotWatchDiscoveryControl: UInt64 {
    mcontrol6Control(match: 1, access: 3)
  }

  /// Whether the three words are a valid kernel-native install or readback
  /// image. The validator is bit-exact rather than type-based normalization:
  /// reserved bits, machine/user/virtual privilege enables, data-value select,
  /// chaining, nonzero actions and unsupported sizes are all refused.
  @_semantics("tarwin.context.any")
  public static func valid(
    tdata1: UInt64, tdata2: UInt64, tdata3: UInt64,
    allowHitEvidence: Bool
  ) -> Bool {
    guard tdata3 == 0, tdata1 & (1 << 59) == 0 else { return false }
    switch tdata1 >> 60 {
    case 3:
      var control = tdata1
      if allowHitEvidence {
        control &= ~((UInt64(1) << 24) | (UInt64(1) << 8))
      }
      // Type, count=1, S=1, action=0. VS/VU/hit, M, pending and U are zero
      // in the canonical install image. In readback the hardware may also have
      // decremented the count from one to zero before pending/fire evidence is
      // observed, so count zero or one is valid mutable execution state.
      let countMask = UInt64(0x3fff) << 10
      guard (control & ~countMask) == (Self.step.tdata1 & ~countMask), tdata2 == 0
      else { return false }
      if !allowHitEvidence { return control == Self.step.tdata1 }
      return ((control & countMask) >> 10) <= 1
    case 6:
      var control = tdata1
      let hitEvidenceMask = (UInt64(1) << 26) | (UInt64(1) << 22) | (UInt64(1) << 25)
      if allowHitEvidence {
        control &= ~hitEvidenceMask
      } else if control & hitEvidenceMask != 0 {
        return false
      }
      // Bits 58...27, VS/VU, select, reserved bits, size, action, chain,
      // M, uncertainen and U must all be zero. S must be one. Equal/NAPOT
      // are the only match forms Tarwin publishes, and at least one access
      // class must be selected. Execute does not combine with load/store.
      guard control & (UInt64(0xffff_ffff) << 27) == 0,
        control & (UInt64(3) << 23) == 0,
        control & (1 << 4) != 0, control & (1 << 6) == 0,
        control & (1 << 3) == 0, control & (1 << 5) == 0,
        control & (UInt64(0xf) << 12) == 0, control & (1 << 11) == 0,
        control & (UInt64(7) << 16) == 0, control & (1 << 21) == 0,
        control & (UInt64(3) << 19) == 0
      else { return false }
      let match = (control >> 7) & 0xf
      guard match == 0 || match == 1 else { return false }
      let access = control & 7
      guard access != 0 else { return false }
      return access == 4 || access & 4 == 0
    default:
      return false
    }
  }

  /// tdata1 with mutable hit/uncertain/pending evidence removed. Firmware
  /// readback can therefore be compared with the canonical program that was
  /// installed without losing the evidence in the original raw word.
  @_semantics("tarwin.context.any")
  public var configurationControl: UInt64 {
    switch tdata1 >> 60 {
    case 3:
      return tdata1 & ~((UInt64(1) << 24) | (UInt64(1) << 8) | (UInt64(0x3fff) << 10))
    case 6:
      return tdata1 & ~((UInt64(1) << 26) | (UInt64(1) << 25) | (UInt64(1) << 22))
    default:
      return tdata1
    }
  }

  /// Whether another program is the same installed configuration apart from
  /// hardware-updated hit evidence.
  @_semantics("tarwin.context.any")
  public func sameConfiguration(as other: Rv64DebugTriggerProgram) -> Bool {
    configurationControl == other.configurationControl && tdata2 == other.tdata2
      && tdata3 == other.tdata3
  }
}

/// A hardware execution breakpoint on one kernel instruction. rv64 supports
/// compressed instructions, so instruction addresses are two-byte aligned.
public struct Rv64KernelBreakpoint: Equatable, Sendable {
  public let address: UInt64

  @_semantics("tarwin.context.any")
  public init?(address: UInt64, sv57: Bool = false) {
    guard address & 1 == 0, rvCanonicalKernelAddress(address, sv57: sv57) else { return nil }
    self.address = address
  }

  @_semantics("tarwin.context.any")
  public var program: Rv64DebugTriggerProgram {
    // The control bits are the exact canonical supervisor execution form;
    // construction cannot fail because validation is part of the type's own
    // invariant tests and no semantic address bits live in tdata1.
    Rv64DebugTriggerProgram(
      exact: Rv64DebugTriggerProgram.breakpointDiscoveryControl,
      tdata2: address, tdata3: 0)
  }

  @_semantics("tarwin.context.any")
  public func matches(programCounter: UInt64) -> Bool {
    programCounter == address
  }
}

/// A kernel-memory watchpoint. One-byte watches use the architectural exact
/// address match. Naturally aligned power-of-two ranges of two bytes or more
/// use the architectural NAPOT match encoding; Sdtrig gives implementations
/// latitude in which bytes of one access are compare values, so overlap
/// observability can be narrower than x64 on hardware that compares only the
/// lowest access address. The encoding never matches a compare value outside
/// the requested range and firmware that cannot implement its NAPOT form
/// rejects installation instead of Tarwin silently widening the range.
public struct Rv64KernelWatchpoint: Equatable, Sendable {
  public let address: UInt64
  public let length: UInt64
  public let access: Rv64WatchedAccess

  @_semantics("tarwin.context.any")
  public init?(
    address: UInt64, length: UInt64, access: Rv64WatchedAccess, sv57: Bool = false
  ) {
    guard length != 0, length & (length - 1) == 0, length <= (UInt64(1) << 63)
    else { return nil }
    let (last, overflow) = address.addingReportingOverflow(length - 1)
    guard !overflow,
      rvCanonicalKernelAddress(address, sv57: sv57),
      rvCanonicalKernelAddress(last, sv57: sv57)
    else { return nil }
    if length > 1 {
      guard address & (length - 1) == 0 else { return nil }
    }
    self.address = address
    self.length = length
    self.access = access
  }

  /// Whether the architectural NAPOT form is needed. A one-byte range cannot
  /// be encoded as NAPOT because the smallest ratified NAPOT shape is two
  /// bytes; it uses exact equality instead.
  @_semantics("tarwin.context.any")
  public var usesNAPOT: Bool { length > 1 }

  /// The tdata2 compare operand. For NAPOT the low `log2(length)-1` bits are
  /// one below a zero bit, which is `length / 2 - 1` added to the aligned base.
  @_semantics("tarwin.context.any")
  public var value: UInt64 {
    usesNAPOT ? address + length / 2 - 1 : address
  }

  @_semantics("tarwin.context.any")
  public var program: Rv64DebugTriggerProgram {
    let control = Rv64DebugTriggerProgram.mcontrol6Control(
      match: usesNAPOT ? 1 : 0, access: access.rawValue)
    return Rv64DebugTriggerProgram(exact: control, tdata2: value, tdata3: 0)
  }

  /// Whether the watched byte range holds `candidate`.
  @_semantics("tarwin.context.any")
  public func covers(_ candidate: UInt64) -> Bool {
    candidate >= address && candidate - address < length
  }

  /// Ideal range-overlap semantics of the requested watch. Hardware may expose
  /// fewer compare values, but composition and probes use this predicate when
  /// deciding whether an access overlaps the watched bytes at all.
  @_semantics("tarwin.context.any")
  public func matches(accessAddress: UInt64, bytes: UInt64, isStore: Bool) -> Bool {
    guard bytes != 0, accessAddress <= UInt64.max - (bytes - 1) else { return false }
    if access == .store && !isStore { return false }
    if access == .load && isStore { return false }
    let accessEnd = accessAddress + bytes - 1
    let watchedEnd = address + length - 1
    return accessAddress <= watchedEnd && accessEnd >= address
  }
}

/// DBTR trig_state. Reserved bits must read zero; the hardware index is
/// meaningful only when `haveHardwareIndex` is set and is otherwise ignored as
/// the specification requires.
public struct Rv64DebugTriggerState: Equatable, Sendable {
  public let rawValue: UInt64
  public let hardwareIndex: UInt64
  public let haveHardwareIndex: Bool
  public let virtualSupervisor: Bool
  public let virtualUser: Bool
  public let supervisor: Bool
  public let user: Bool
  public let mapped: Bool

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & 0xc0 == 0 else { return nil }
    self.rawValue = rawValue
    hardwareIndex = rawValue >> 8
    haveHardwareIndex = rawValue & (1 << 5) != 0
    virtualSupervisor = rawValue & (1 << 4) != 0
    virtualUser = rawValue & (1 << 3) != 0
    supervisor = rawValue & (1 << 2) != 0
    user = rawValue & (1 << 1) != 0
    mapped = rawValue & 1 != 0
  }

  /// The exact privilege state expected after installing one of Tarwin's
  /// kernel-native programs: supervisor only, with no user or virtual modes.
  @_semantics("tarwin.context.any")
  public var hasKernelPrivilegeState: Bool {
    supervisor && !user && !virtualSupervisor && !virtualUser
  }
}

/// Hit evidence decoded from a read-back trigger without discarding the raw
/// control word. `uncertain` is meaningful for mcontrol6 and false otherwise.
public enum Rv64DebugTriggerHit: Equatable, Sendable {
  case none
  case beforeInstruction(uncertain: Bool)
  case afterInstruction(uncertain: Bool)
  case immediatelyAfterInstruction(uncertain: Bool)
  case icountHit
  case icountPending
  case unavailable

  @_semantics("tarwin.context.any")
  public init(tdata1: UInt64) {
    switch tdata1 >> 60 {
    case 3:
      if tdata1 & (1 << 24) != 0 {
        self = .icountHit
      } else if tdata1 & (1 << 8) != 0 {
        self = .icountPending
      } else {
        self = .none
      }
    case 6:
      let uncertain = tdata1 & (1 << 26) != 0
      // hit1 is bit 25 and hit0 bit 22; together they are one two-bit field.
      let hit = ((tdata1 >> 22) & 1) | (((tdata1 >> 25) & 1) << 1)
      switch hit {
      case 0: self = .none
      case 1: self = .beforeInstruction(uncertain: uncertain)
      case 2: self = .afterInstruction(uncertain: uncertain)
      case 3: self = .immediatelyAfterInstruction(uncertain: uncertain)
      default: self = .unavailable
      }
    default:
      self = .unavailable
    }
  }
}

/// A validated readback of one installed kernel trigger.
public struct Rv64DebugTriggerSnapshot: Equatable, Sendable {
  public let logicalIndex: UInt64
  public let state: Rv64DebugTriggerState
  public let program: Rv64DebugTriggerProgram
  public let hit: Rv64DebugTriggerHit

  @_semantics("tarwin.context.any")
  public init(logicalIndex: UInt64, state: Rv64DebugTriggerState, program: Rv64DebugTriggerProgram) {
    self.logicalIndex = logicalIndex
    self.state = state
    self.program = program
    hit = Rv64DebugTriggerHit(tdata1: program.tdata1)
  }
}

// Invariant: `byteCount` is a multiple of `Rv64DebugTriggerABI.recordBytes`
// or the caller checks the exact record bounds before use. Every helper below
// checks its complete four-word record before the first typed access, and
// `loadUnaligned`/`storeBytes` impose no alignment requirement. The caller
// owns mutable memory exclusively while a write helper runs.
@_semantics("tarwin.context.any")
private func rv64DebugTriggerRecordOffset(_ ordinal: Int, memoryBytes: Int) -> Int? {
  guard ordinal >= 0 else { return nil }
  let (offset, multiplicationOverflow) = ordinal.multipliedReportingOverflow(
    by: Rv64DebugTriggerABI.recordBytes)
  let (end, additionOverflow) = offset.addingReportingOverflow(
    Rv64DebugTriggerABI.recordBytes)
  guard !multiplicationOverflow, !additionOverflow, end <= memoryBytes else { return nil }
  return offset
}

/// Write one install record: word zero clear for firmware to replace, then
/// tdata1, tdata2 and tdata3 in little-endian wire order.
// Invariant: `rv64DebugTriggerRecordOffset` proved the whole 32-byte record
// inside the mutable buffer before the first store. The caller owns the buffer
// exclusively for this call.
@_semantics("tarwin.context.any")
@unsafe public func rv64DebugTriggerWriteInstallRecord(
  _ program: Rv64DebugTriggerProgram, ordinal: Int,
  into memory: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let base = memory.baseAddress,
    let offset = rv64DebugTriggerRecordOffset(ordinal, memoryBytes: memory.count)
  else { return false }
  for byte in 0..<Rv64DebugTriggerABI.recordBytes {
    unsafe base.storeBytes(of: UInt8(0), toByteOffset: offset + byte, as: UInt8.self)
  }
  unsafe base.storeBytes(of: UInt64(0).littleEndian, toByteOffset: offset, as: UInt64.self)
  unsafe base.storeBytes(of: program.tdata1.littleEndian, toByteOffset: offset + 8, as: UInt64.self)
  unsafe base.storeBytes(of: program.tdata2.littleEndian, toByteOffset: offset + 16, as: UInt64.self)
  unsafe base.storeBytes(of: program.tdata3.littleEndian, toByteOffset: offset + 24, as: UInt64.self)
  return true
}

/// Write one update record: word zero is the existing logical trigger index,
/// followed by the replacement configuration.
// Invariant: as for install records; the whole 32-byte record is validated
// before the first store and the caller owns the memory exclusively.
@_semantics("tarwin.context.any")
@unsafe public func rv64DebugTriggerWriteUpdateRecord(
  logicalIndex: UInt64, program: Rv64DebugTriggerProgram, ordinal: Int,
  into memory: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let base = memory.baseAddress,
    let offset = rv64DebugTriggerRecordOffset(ordinal, memoryBytes: memory.count)
  else { return false }
  unsafe base.storeBytes(of: logicalIndex.littleEndian, toByteOffset: offset, as: UInt64.self)
  unsafe base.storeBytes(of: program.tdata1.littleEndian, toByteOffset: offset + 8, as: UInt64.self)
  unsafe base.storeBytes(of: program.tdata2.littleEndian, toByteOffset: offset + 16, as: UInt64.self)
  unsafe base.storeBytes(of: program.tdata3.littleEndian, toByteOffset: offset + 24, as: UInt64.self)
  return true
}

/// Read one four-word record. Word zero means an install-assigned logical
/// index or a readback trig_state depending on the operation; interpretation
/// belongs to the caller.
// Invariant: the whole record is proved in range before the first unaligned
// load. The memory is only read.
@_semantics("tarwin.context.any")
public func rv64DebugTriggerReadRecord(
  ordinal: Int, from memory: UnsafeRawBufferPointer
) -> (word0: UInt64, tdata1: UInt64, tdata2: UInt64, tdata3: UInt64)? {
  guard let base = memory.baseAddress,
    let offset = rv64DebugTriggerRecordOffset(ordinal, memoryBytes: memory.count)
  else { return nil }
  @_semantics("tarwin.context.any")
  func read(_ byteOffset: Int) -> UInt64 {
    unsafe UInt64(littleEndian: base.loadUnaligned(fromByteOffset: byteOffset, as: UInt64.self))
  }
  return (read(offset), read(offset + 8), read(offset + 16), read(offset + 24))
}

/// Validate and encode the operands of `sbi_debug_set_shmem`. On rv64 the
/// high word must be zero: every admitted physical address already fits in
/// the low XLEN word, and nonzero upper bits would name memory outside the
/// machine's 64-bit physical-address evidence. The range end is checked for
/// overflow before the call even though accessibility remains firmware's and
/// the composition's proof.
@_semantics("tarwin.context.any")
public func rv64DebugTriggerSharedMemoryOperands(
  physicalBase: UInt64, triggerCount: UInt64
) -> (low: UInt64, high: UInt64, flags: UInt64)? {
  guard triggerCount != 0,
    physicalBase & UInt64(Rv64DebugTriggerABI.sharedMemoryAlignment - 1) == 0,
    let bytes = Rv64DebugTriggerABI.sharedMemoryBytes(triggerCount: triggerCount),
    physicalBase <= UInt64.max - (bytes - 1)
  else { return nil }
  return (physicalBase, 0, 0)
}

/// The disable form of DBTR shared-memory publication: both address words are
/// bitwise all ones and flags are zero.
@_semantics("tarwin.context.any")
public func rv64DebugTriggerDisabledSharedMemoryOperands() -> (
  low: UInt64, high: UInt64, flags: UInt64
) {
  (UInt64.max, UInt64.max, 0)
}

/// Hart-local DBTR evidence. `triggerCount` is trig_max from FID zero with a
/// zero tdata1 operand. The three matching counts are independent answers to
/// the same discovery function for the canonical supervisor execution,
/// NAPOT-watch and icount-step control shapes; they must never exceed
/// trig_max.
public struct Rv64DebugTriggerHartEvidence: Equatable, Sendable {
  public let triggerCount: UInt64
  public let breakpointCapableCount: UInt64
  public let napotWatchCapableCount: UInt64
  public let stepCapableCount: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    triggerCount: UInt64,
    breakpointCapableCount: UInt64,
    napotWatchCapableCount: UInt64,
    stepCapableCount: UInt64
  ) {
    guard triggerCount != 0,
      breakpointCapableCount <= triggerCount,
      napotWatchCapableCount <= triggerCount,
      stepCapableCount <= triggerCount,
      Rv64DebugTriggerABI.sharedMemoryBytes(triggerCount: triggerCount) != nil
    else { return nil }
    self.triggerCount = triggerCount
    self.breakpointCapableCount = breakpointCapableCount
    self.napotWatchCapableCount = napotWatchCapableCount
    self.stepCapableCount = stepCapableCount
  }

  /// The number of session slots this hart can replicate, capped by Tarwin's
  /// fixed session storage. Ratified DBTR rejects an install/update count equal
  /// to trig_max, so one logical trigger is unavailable to a complete-count
  /// batch even though it exists in discovery evidence. Extra hardware triggers
  /// remain available to firmware, guests or later sessions; they are not owned
  /// by this image.
  @_semantics("tarwin.context.any")
  public var sessionCapacity: Int {
    guard triggerCount > 1 else { return 0 }
    let usable = triggerCount - 1
    return usable > UInt64(Int.max)
      ? Rv64KernelDebugSet.slotCapacity
      : min(Int(usable), Rv64KernelDebugSet.slotCapacity)
  }
}

/// Machine-wide DBTR evidence. Trigger counts are per-hart resources, so a
/// replicated debug session may use only the intersection across online harts.
/// Type-capable counts are intersected independently because they answer which
/// members of the same pool support each architectural shape.
public struct Rv64DebugTriggerProcessorSetEvidence: Sendable {
  public private(set) var hartCount: UInt32 = 0
  public private(set) var minimumTriggerCount: UInt64 = 0
  public private(set) var minimumBreakpointCapableCount: UInt64 = 0
  public private(set) var minimumNAPOTWatchCapableCount: UInt64 = 0
  public private(set) var minimumStepCapableCount: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public mutating func insert(_ hart: Rv64DebugTriggerHartEvidence) {
    guard hartCount != UInt32.max else {
      minimumTriggerCount = 0
      minimumBreakpointCapableCount = 0
      minimumNAPOTWatchCapableCount = 0
      minimumStepCapableCount = 0
      return
    }
    if hartCount == 0 {
      minimumTriggerCount = hart.triggerCount
      minimumBreakpointCapableCount = hart.breakpointCapableCount
      minimumNAPOTWatchCapableCount = hart.napotWatchCapableCount
      minimumStepCapableCount = hart.stepCapableCount
    } else {
      minimumTriggerCount = min(minimumTriggerCount, hart.triggerCount)
      minimumBreakpointCapableCount = min(
        minimumBreakpointCapableCount, hart.breakpointCapableCount)
      minimumNAPOTWatchCapableCount = min(
        minimumNAPOTWatchCapableCount, hart.napotWatchCapableCount)
      minimumStepCapableCount = min(minimumStepCapableCount, hart.stepCapableCount)
    }
    hartCount += 1
  }

  /// Native kernel debug needs at least one mcontrol6 trigger and one icount
  /// trigger on every hart. They may be the same hardware trigger at different
  /// times; session capacity is still bounded by the total trigger pool.
  @_semantics("tarwin.context.any")
  public var supportsKernelDebug: Bool {
    hartCount != 0 && sessionCapacity != 0 && minimumBreakpointCapableCount != 0
      && minimumStepCapableCount != 0
  }

  @_semantics("tarwin.context.any")
  public var sessionCapacity: Int {
    guard minimumTriggerCount > 1 else { return 0 }
    let usable = minimumTriggerCount - 1
    return usable > UInt64(Int.max)
      ? Rv64KernelDebugSet.slotCapacity
      : min(Int(usable), Rv64KernelDebugSet.slotCapacity)
  }

  @_semantics("tarwin.context.any")
  public var supportsNAPOTWatchpoints: Bool {
    minimumNAPOTWatchCapableCount != 0
  }
}

/// Probe the calling hart through DBTR. Nil means no usable positive evidence:
/// absent extension, malformed error, negative count, impossible count relation
/// or arithmetic the architecture cannot represent. A zero capability count is
/// valid negative evidence and remains in the returned value.
@_semantics("tarwin.context.any")
public func rv64ProbeDebugTriggerHart<M: Rv64SBITransport>(
  machine: inout M
) -> Rv64DebugTriggerHartEvidence? {
  guard machine.probeExtension(Rv64DebugTriggerABI.extensionID) else { return nil }

  @_semantics("tarwin.context.any")
  func count(matching control: UInt64) -> UInt64? {
    let result = machine.call(
      extensionID: Rv64DebugTriggerABI.extensionID,
      functionID: Rv64DebugTriggerABI.numberOfTriggersFunction,
      arguments: Rv64SBIArguments(control))
    guard result.error == 0, result.value >= 0 else { return nil }
    return UInt64(bitPattern: result.value)
  }

  guard let total = count(matching: 0),
    let breakpoints = count(matching: Rv64DebugTriggerProgram.breakpointDiscoveryControl),
    let napot = count(matching: Rv64DebugTriggerProgram.napotWatchDiscoveryControl),
    let steps = count(matching: Rv64DebugTriggerProgram.step.tdata1)
  else { return nil }
  return Rv64DebugTriggerHartEvidence(
    triggerCount: total,
    breakpointCapableCount: breakpoints,
    napotWatchCapableCount: napot,
    stepCapableCount: steps)
}

/// Publish or unpublish DBTR shared memory on the calling hart. The caller
/// supplies pinned memory with PMA-compatible kernel access and keeps it
/// immutable to other agents while firmware uses it. This primitive validates
/// the architectural operands but deliberately does not invent physical-memory
/// accessibility evidence.
@_semantics("tarwin.context.any")
public func rv64DebugTriggerSetSharedMemory<M: Rv64SBITransport>(
  physicalBase: UInt64, triggerCount: UInt64, machine: inout M
) -> Rv64DebugTriggerCompletion? {
  guard let operands = rv64DebugTriggerSharedMemoryOperands(
    physicalBase: physicalBase, triggerCount: triggerCount)
  else { return nil }
  let result = machine.call(
    extensionID: Rv64DebugTriggerABI.extensionID,
    functionID: Rv64DebugTriggerABI.setSharedMemoryFunction,
    arguments: Rv64SBIArguments(operands.low, operands.high, operands.flags))
  return Rv64DebugTriggerCompletion(raw: result)
}

@_semantics("tarwin.context.any")
public func rv64DebugTriggerDisableSharedMemory<M: Rv64SBITransport>(
  machine: inout M
) -> Rv64DebugTriggerCompletion {
  let operands = rv64DebugTriggerDisabledSharedMemoryOperands()
  let result = machine.call(
    extensionID: Rv64DebugTriggerABI.extensionID,
    functionID: Rv64DebugTriggerABI.setSharedMemoryFunction,
    arguments: Rv64SBIArguments(operands.low, operands.high, operands.flags))
  return Rv64DebugTriggerCompletion(raw: result)
}

/// The breakpoints, watchpoints and single-step request of one kernel debug
/// session, expressed as canonical DBTR programs. Fixed storage bounds every
/// edit at sixteen slots; that is a Tarwin implementation capacity, not a
/// claim about the architectural trigger count. Composition intersects it with
/// `Rv64DebugTriggerProcessorSetEvidence.sessionCapacity` before publication.
public struct Rv64KernelDebugSet: Sendable {
  public static let slotCapacity = 16

  public let capacity: Int
  private var occupied = InlineArray<16, Bool>(repeating: false)
  private var programs = InlineArray<16, Rv64DebugTriggerProgram>(
    repeating: Rv64DebugTriggerProgram.step)
  /// Whether publication includes the icount single-step program. Stepping is
  /// per-hart debugger state but consumes one logical trigger while published.
  public private(set) var stepping = false

  @_semantics("tarwin.context.any")
  public init?(capacity: Int) {
    guard capacity > 0, capacity <= Self.slotCapacity else { return nil }
    self.capacity = capacity
  }

  @_semantics("tarwin.context.any")
  public var matchCount: Int {
    var count = 0
    for slot in 0..<Self.slotCapacity where occupied[slot] { count += 1 }
    return count
  }

  @_semantics("tarwin.context.any")
  public var programCount: Int { matchCount + (stepping ? 1 : 0) }

  @_semantics("tarwin.context.any")
  public var isMatching: Bool { matchCount != 0 }

  @_semantics("tarwin.context.any")
  private func slot(of program: Rv64DebugTriggerProgram) -> Int? {
    for slot in 0..<capacity where occupied[slot] && programs[slot] == program {
      return slot
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  private func freeSlot() -> Int? {
    for slot in 0..<capacity where !occupied[slot] { return slot }
    return nil
  }

  /// Add a breakpoint. Re-adding the same breakpoint succeeds without taking
  /// another trigger; false means the fixed session capacity is full.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ breakpoint: Rv64KernelBreakpoint) -> Bool {
    let program = breakpoint.program
    if slot(of: program) != nil { return true }
    guard let slot = freeSlot() else { return false }
    programs[slot] = program
    occupied[slot] = true
    return true
  }

  /// Remove a breakpoint; false means it was not present.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ breakpoint: Rv64KernelBreakpoint) -> Bool {
    guard let slot = slot(of: breakpoint.program) else { return false }
    occupied[slot] = false
    programs[slot] = .step
    return true
  }

  /// Add a watchpoint. Re-adding the same range and access class succeeds
  /// without taking another trigger; false means capacity is full.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ watchpoint: Rv64KernelWatchpoint) -> Bool {
    let program = watchpoint.program
    if slot(of: program) != nil { return true }
    guard let slot = freeSlot() else { return false }
    programs[slot] = program
    occupied[slot] = true
    return true
  }

  /// Remove a watchpoint; false means that exact range and access class was
  /// not present.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ watchpoint: Rv64KernelWatchpoint) -> Bool {
    guard let slot = slot(of: watchpoint.program) else { return false }
    occupied[slot] = false
    programs[slot] = .step
    return true
  }

  /// Include or exclude the icount single-step program. Enabling consumes one
  /// program slot at publication time; false means no slot remains.
  @_semantics("tarwin.context.any")
  public mutating func setStepping(_ enabled: Bool) -> Bool {
    if stepping == enabled { return true }
    if enabled && programCount >= capacity { return false }
    stepping = enabled
    return true
  }

  /// The ordinal-compacted program sequence firmware installs. Match programs
  /// appear in fixed slot order and the step program last, so identical session
  /// state always produces the same shared-memory image.
  @_semantics("tarwin.context.any")
  public func program(ordinal: Int) -> Rv64DebugTriggerProgram? {
    guard ordinal >= 0, ordinal < programCount else { return nil }
    var position = 0
    for slot in 0..<capacity where occupied[slot] {
      if position == ordinal { return programs[slot] }
      position += 1
    }
    return stepping && position == ordinal ? .step : nil
  }
}

/// One installed trigger image. Logical indices belong to firmware and can be
/// sparse; fixed ordinal order ties each index back to the exact program image
/// that was installed. `active` is ownership state, not an enable bit: false
/// means the logical trigger has been uninstalled and must never be used again.
public struct Rv64KernelDebugInstallation: Equatable, Sendable {
  public let triggerCount: UInt64
  public private(set) var count: Int
  private var logicalIndices = InlineArray<16, UInt64>(repeating: 0)
  private var programs = InlineArray<16, Rv64DebugTriggerProgram>(
    repeating: Rv64DebugTriggerProgram.step)
  private var active = InlineArray<16, Bool>(repeating: false)

  @_semantics("tarwin.context.any")
  fileprivate init(
    triggerCount: UInt64,
    logicalIndices: InlineArray<16, UInt64>,
    programs: InlineArray<16, Rv64DebugTriggerProgram>,
    count: Int
  ) {
    self.triggerCount = triggerCount
    self.logicalIndices = logicalIndices
    self.programs = programs
    self.count = count
    for ordinal in 0..<count { active[ordinal] = true }
  }

  @_semantics("tarwin.context.any")
  public func logicalIndex(ordinal: Int) -> UInt64? {
    guard ordinal >= 0, ordinal < count, active[ordinal] else { return nil }
    return logicalIndices[ordinal]
  }

  @_semantics("tarwin.context.any")
  public func program(ordinal: Int) -> Rv64DebugTriggerProgram? {
    guard ordinal >= 0, ordinal < count else { return nil }
    return programs[ordinal]
  }

  @_semantics("tarwin.context.any")
  public var activeCount: Int {
    var total = 0
    for ordinal in 0..<count where active[ordinal] { total += 1 }
    return total
  }

  @_semantics("tarwin.context.any")
  public var fullyUninstalled: Bool { activeCount == 0 }

  /// Equality is exact live image ownership: inactive ordinals do not compare
  /// stale logical indices because those indices have already been returned to
  /// firmware and must never affect behavior again.
  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    guard left.triggerCount == right.triggerCount, left.count == right.count else { return false }
    for ordinal in 0..<left.count {
      guard left.active[ordinal] == right.active[ordinal],
        left.programs[ordinal] == right.programs[ordinal]
      else { return false }
      if left.active[ordinal] && left.logicalIndices[ordinal] != right.logicalIndices[ordinal] {
        return false
      }
    }
    return true
  }
}

/// Result of one install attempt. `refused` means no trigger remains installed
/// by this operation because every partial installation the firmware reported
/// was uninstalled. `uncertain` means firmware or cleanup violated that exact
/// ownership closure and the composition must treat the hart's debug-trigger
/// state as unknown until reset or a successful whole-state audit.
public enum Rv64KernelDebugInstallOutcome: Equatable, Sendable {
  case installed(Rv64KernelDebugInstallation)
  case invalidInput
  case refused(failure: Rv64DebugTriggerFirmwareFailure, failingRecord: UInt64)
  case uncertain(failure: Rv64DebugTriggerFirmwareFailure, failingRecord: UInt64)
  /// Firmware claimed success but returned indices outside trig_max or reused
  /// one logical index. Ownership cannot be reconstructed safely from such a
  /// malformed success because uninstalling one duplicate may retire the wrong
  /// hardware mapping.
  case malformedSuccess
}

/// Result of an enable, disable, uninstall or update batch. The ordinal is in
/// the installation's fixed image order and completed counts are exact for
/// operations processed in that order.
public enum Rv64KernelDebugOperationOutcome: Equatable, Sendable {
  case success
  case invalidInput
  case failed(
    failure: Rv64DebugTriggerFirmwareFailure, completed: Int, failingOrdinal: Int)
  /// Firmware claimed success while carrying a nonzero value word the DBTR
  /// contract requires to be zero. The operation may have happened, so this
  /// is distinct from a refused call.
  case malformedSuccess
}

/// Invoke one single-index DBTR batch operation with mask bit zero. This is a
/// correct degenerate form of the ratified base/mask interface and avoids
/// imposing contiguous logical indices on firmware.
@_semantics("tarwin.context.any")
private func rv64DebugTriggerIndexOperation<M: Rv64SBITransport>(
  functionID: UInt32, logicalIndex: UInt64, machine: inout M
) -> Rv64DebugTriggerCompletion {
  let result = machine.call(
    extensionID: Rv64DebugTriggerABI.extensionID,
    functionID: functionID,
    arguments: Rv64SBIArguments(logicalIndex, 1))
  return Rv64DebugTriggerCompletion(raw: result)
}

/// Validate that firmware-assigned logical indices are inside trig_max and
/// pairwise distinct. Zero is a valid logical index, so the operation cannot
/// use it as a sentinel; success is already the firmware contract that every
/// word was written.
@_semantics("tarwin.context.any")
private func rv64DebugTriggerIndicesValid(
  _ indices: InlineArray<16, UInt64>, count: Int, triggerCount: UInt64
) -> Bool {
  guard count >= 0, count <= Rv64KernelDebugSet.slotCapacity else { return false }
  for ordinal in 0..<count {
    guard indices[ordinal] < triggerCount else { return false }
    for other in 0..<ordinal where indices[other] == indices[ordinal] {
      return false
    }
  }
  return true
}

/// Uninstall one logical index as part of exact failure cleanup. The full
/// completion is retained because SBI's invalid-parameter refusal is also
/// positive evidence that the index is not mapped: an implementation is
/// permitted to roll back partial installations itself before reporting the
/// original failure.
@_semantics("tarwin.context.any")
private func rv64DebugTriggerUninstallOne<M: Rv64SBITransport>(
  logicalIndex: UInt64, machine: inout M
) -> Rv64DebugTriggerCompletion {
  rv64DebugTriggerIndexOperation(
    functionID: Rv64DebugTriggerABI.uninstallTriggersFunction,
    logicalIndex: logicalIndex, machine: &machine)
}

/// Install the complete image of a session through DBTR. Shared memory must
/// already have been published for the calling hart and must cover at least
/// `set.programCount` records. The operation serializes the exact wire image,
/// makes one install call, validates every assigned logical index and, on a
/// firmware failure, uninstalls every earlier record the failure index proves
/// firmware processed. No logical trigger is reused or inferred across calls.
@_semantics("tarwin.context.any")
@unsafe public func rv64DebugTriggerInstall<M: Rv64SBITransport>(
  _ set: borrowing Rv64KernelDebugSet,
  triggerCount: UInt64,
  sharedMemory: UnsafeMutableRawBufferPointer,
  machine: inout M
) -> Rv64KernelDebugInstallOutcome {
  let count = set.programCount
  guard count >= 0, count <= Rv64KernelDebugSet.slotCapacity,
    triggerCount != 0,
    Rv64DebugTriggerABI.sharedMemoryBytes(triggerCount: triggerCount) != nil
  else { return .invalidInput }

  if count == 0 {
    return .installed(Rv64KernelDebugInstallation(
      triggerCount: triggerCount,
      logicalIndices: InlineArray<16, UInt64>(repeating: 0),
      programs: InlineArray<16, Rv64DebugTriggerProgram>(repeating: .step),
      count: 0))
  }
  guard triggerCount > 1, UInt64(count) < triggerCount else { return .invalidInput }

  for ordinal in 0..<count {
    guard let program = set.program(ordinal: ordinal),
      unsafe rv64DebugTriggerWriteInstallRecord(
        program, ordinal: ordinal, into: sharedMemory)
    else { return .invalidInput }
  }

  let completion = Rv64DebugTriggerCompletion(
    raw: machine.call(
      extensionID: Rv64DebugTriggerABI.extensionID,
      functionID: Rv64DebugTriggerABI.installTriggersFunction,
      arguments: Rv64SBIArguments(UInt64(count))))

  var indices = InlineArray<16, UInt64>(repeating: 0)
  var programs = InlineArray<16, Rv64DebugTriggerProgram>(repeating: .step)
  for ordinal in 0..<count {
    guard let program = set.program(ordinal: ordinal),
      let record = unsafe rv64DebugTriggerReadRecord(
        ordinal: ordinal, from: UnsafeRawBufferPointer(sharedMemory))
    else { return .invalidInput }
    indices[ordinal] = record.word0
    programs[ordinal] = program
  }

  guard completion.succeeded else {
    let failure = Rv64DebugTriggerFirmwareFailure(completion: completion)
    let failingRecord = completion.value
    guard failingRecord < UInt64(count) else {
      return .uncertain(failure: failure, failingRecord: failingRecord)
    }
    var cleanupFailed = false
    for ordinal in 0..<Int(failingRecord) {
      guard indices[ordinal] < triggerCount else {
        cleanupFailed = true
        break
      }
      let cleanup = rv64DebugTriggerUninstallOne(
        logicalIndex: indices[ordinal], machine: &machine)
      guard cleanup.succeeded || cleanup.error == .invalidParameter else {
        cleanupFailed = true
        break
      }
    }
    if cleanupFailed {
      return .uncertain(failure: failure, failingRecord: failingRecord)
    }
    return .refused(failure: failure, failingRecord: failingRecord)
  }

  guard completion.value == 0,
    rv64DebugTriggerIndicesValid(indices, count: count, triggerCount: triggerCount)
  else { return .malformedSuccess }

  return .installed(Rv64KernelDebugInstallation(
    triggerCount: triggerCount,
    logicalIndices: indices,
    programs: programs,
    count: count))
}

extension Rv64KernelDebugInstallation {
  /// Apply one indexed operation to every active logical trigger in fixed
  /// image order. For uninstall, successful entries are retired immediately so
  /// a failure leaves exact remaining ownership rather than a stale index set.
  @_semantics("tarwin.context.any")
  private mutating func apply<M: Rv64SBITransport>(
    functionID: UInt32, retire: Bool, machine: inout M
  ) -> Rv64KernelDebugOperationOutcome {
    var completed = 0
    for ordinal in 0..<count where active[ordinal] {
      let completion = rv64DebugTriggerIndexOperation(
        functionID: functionID, logicalIndex: logicalIndices[ordinal], machine: &machine)
      guard completion.succeeded else {
        return .failed(
          failure: Rv64DebugTriggerFirmwareFailure(completion: completion),
          completed: completed, failingOrdinal: ordinal)
      }
      if retire { active[ordinal] = false }
      completed += 1
    }
    return .success
  }

  /// Disable every active trigger. DBTR clears only the privilege bits while
  /// preserving their saved copies in trig_state for a later exact enable.
  @_semantics("tarwin.context.any")
  public mutating func disable<M: Rv64SBITransport>(
    machine: inout M
  ) -> Rv64KernelDebugOperationOutcome {
    apply(functionID: Rv64DebugTriggerABI.disableTriggersFunction, retire: false, machine: &machine)
  }

  /// Re-enable every active trigger from the privilege state saved when it was
  /// installed or updated. No Tarwin control bit is reconstructed by memory.
  @_semantics("tarwin.context.any")
  public mutating func enable<M: Rv64SBITransport>(
    machine: inout M
  ) -> Rv64KernelDebugOperationOutcome {
    apply(functionID: Rv64DebugTriggerABI.enableTriggersFunction, retire: false, machine: &machine)
  }

  /// Uninstall every active trigger. Successful entries become dead immediately;
  /// a failure names the first ordinal whose ownership could not be retired.
  @_semantics("tarwin.context.any")
  public mutating func uninstall<M: Rv64SBITransport>(
    machine: inout M
  ) -> Rv64KernelDebugOperationOutcome {
    apply(functionID: Rv64DebugTriggerABI.uninstallTriggersFunction, retire: true, machine: &machine)
  }

  /// Republish the canonical configurations with hit evidence clear. This uses
  /// DBTR update rather than uninstall/install, so logical indices and firmware
  /// trigger ownership remain stable across a debugger's hit-consumption edge.
  /// The records are written in fixed image order in one shared-memory batch.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func clearHits<M: Rv64SBITransport>(
    sharedMemory: UnsafeMutableRawBufferPointer,
    machine: inout M
  ) -> Rv64KernelDebugOperationOutcome {
    var updateCount = 0
    var installationOrdinals = InlineArray<16, Int>(repeating: 0)
    for ordinal in 0..<count where active[ordinal] {
      guard unsafe rv64DebugTriggerWriteUpdateRecord(
        logicalIndex: logicalIndices[ordinal], program: programs[ordinal],
        ordinal: updateCount, into: sharedMemory)
      else { return .invalidInput }
      installationOrdinals[updateCount] = ordinal
      updateCount += 1
    }
    if updateCount == 0 { return .success }
    let completion = Rv64DebugTriggerCompletion(
      raw: machine.call(
        extensionID: Rv64DebugTriggerABI.extensionID,
        functionID: Rv64DebugTriggerABI.updateTriggersFunction,
        arguments: Rv64SBIArguments(UInt64(updateCount))))
    guard completion.succeeded else {
      let validFailureIndex = completion.value < UInt64(updateCount)
      let recordOrdinal = validFailureIndex ? Int(completion.value) : updateCount
      return .failed(
        failure: Rv64DebugTriggerFirmwareFailure(completion: completion),
        completed: recordOrdinal,
        failingOrdinal: validFailureIndex ? installationOrdinals[recordOrdinal] : updateCount)
    }
    return completion.value == 0 ? .success : .malformedSuccess
  }
}

/// Decode the readback record of one installed logical trigger. The record's
/// logical index/state word is the state in a read operation, not the install
/// index output; both occupy word zero in their respective wire contracts.
// Invariant: the shared-memory reader proved the whole record before use. The
// state and program validators reject malformed firmware bytes before they are
// exposed as evidence.
@_semantics("tarwin.context.any")
public func rv64DebugTriggerSnapshot(
  logicalIndex: UInt64, recordOrdinal: Int,
  from memory: UnsafeRawBufferPointer
) -> Rv64DebugTriggerSnapshot? {
  guard let record = unsafe rv64DebugTriggerReadRecord(ordinal: recordOrdinal, from: memory),
    let state = Rv64DebugTriggerState(rawValue: record.word0),
    let program = Rv64DebugTriggerProgram(
      tdata1: record.tdata1, tdata2: record.tdata2, tdata3: record.tdata3,
      allowHitEvidence: true)
  else { return nil }
  return Rv64DebugTriggerSnapshot(logicalIndex: logicalIndex, state: state, program: program)
}

/// Read one active installed trigger into the first shared-memory record and
/// decode it. `recordOrdinal` is the installation ordinal, not necessarily the
/// logical trigger index. Nil means invalid input, absent ownership, firmware
/// refusal or malformed readback; callers that must distinguish transport
/// failure from malformed bytes use the lower-level record and call boundary.
@_semantics("tarwin.context.any")
@unsafe public func rv64DebugTriggerReadOne<M: Rv64SBITransport>(
  installation: borrowing Rv64KernelDebugInstallation,
  ordinal: Int,
  sharedMemory: UnsafeMutableRawBufferPointer,
  machine: inout M
) -> Rv64DebugTriggerSnapshot? {
  guard installation.triggerCount != 0,
    let logicalIndex = installation.logicalIndex(ordinal: ordinal),
    logicalIndex < installation.triggerCount - 1,
    rv64DebugTriggerRecordOffset(0, memoryBytes: sharedMemory.count) != nil
  else { return nil }
  let completion = Rv64DebugTriggerCompletion(
    raw: machine.call(
      extensionID: Rv64DebugTriggerABI.extensionID,
      functionID: Rv64DebugTriggerABI.readTriggersFunction,
      arguments: Rv64SBIArguments(logicalIndex, 1)))
  guard completion.succeeded,
    let snapshot = unsafe rv64DebugTriggerSnapshot(
      logicalIndex: logicalIndex, recordOrdinal: 0,
      from: UnsafeRawBufferPointer(sharedMemory)),
    let original = installation.program(ordinal: ordinal),
    snapshot.program.sameConfiguration(as: original),
    snapshot.state.mapped,
    snapshot.state.hasKernelPrivilegeState
  else { return nil }
  return snapshot
}
