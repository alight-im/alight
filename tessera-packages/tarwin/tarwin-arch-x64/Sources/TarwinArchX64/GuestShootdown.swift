import KCore

/// Cross-CPU invalidation of Intel guest-translation state.
///
/// INVEPT retires mappings derived from extended page tables; INVVPID retires
/// combined guest-linear mappings tagged by virtual-processor identifiers.
/// Both are local logical-processor instructions: retiring a translation after
/// an edit, or making a VPID generation reusable, therefore needs an admission
/// decision, an exact instruction form for the CPU that runs it, and the same
/// remote-call shape used by the ordinary x64 shootdown. AMD nested paging has
/// different architectural controls and is deliberately outside this Intel
/// surface.

/// IA32_VMX_EPT_VPID_CAP facts for EPT invalidation. The bits are exact
/// hardware evidence read on the logical CPU being prepared: bit 20 is
/// INVEPT itself, bit 25 the single-context form, and bit 26 the
/// all-contexts form. A bit naming an INVEPT type has no operational meaning
/// when bit 20 is absent.
public struct X64EPTInvalidationCapabilities: Equatable, Sendable {
  public static let instructionBit: UInt64 = 1 << 20
  public static let singleContextBit: UInt64 = 1 << 25
  public static let allContextsBit: UInt64 = 1 << 26

  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  public var instruction: Bool { rawValue & Self.instructionBit != 0 }

  @_semantics("tarwin.context.any")
  public var singleContext: Bool {
    instruction && rawValue & Self.singleContextBit != 0
  }

  @_semantics("tarwin.context.any")
  public var allContexts: Bool {
    instruction && rawValue & Self.allContextsBit != 0
  }
}

/// The translations an EPT edit asks one CPU to retire.
public enum X64EPTShootdownRequest: Equatable, Sendable {
  /// Every translation derived from the guest root named by this EPTP.
  case context(eptp: UInt64)
  /// Every translation derived from every EPT. This is the architectural
  /// form used for EPTP-shape changes that may alter the interpretation of
  /// already cached translations, and the permitted broad form when hardware
  /// implements INVEPT without the single-context extent.
  case allContexts
}

/// The exact INVEPT extent hardware is asked to execute, after evidence
/// admission. `fallbackAllContexts` records that a single-context retirement
/// was broadened only because the single extent is absent; it is not a new
/// architectural type.
public enum X64EPTInvalidation: Equatable, Sendable {
  case context(eptp: UInt64)
  case fallbackAllContexts
  case allContexts

  @_semantics("tarwin.context.any")
  public var type: X64InveptType {
    switch self {
    case .context: return .singleContext
    case .fallbackAllContexts, .allContexts: return .allContexts
    }
  }

  @_semantics("tarwin.context.any")
  public var eptp: UInt64 {
    switch self {
    case .context(let eptp): return eptp
    case .fallbackAllContexts, .allContexts: return 0
    }
  }
}

/// One admitted EPT shootdown request. Validation is fail-closed: no INVEPT
/// evidence, no extent for the requested scope, or an EPTP outside the CPU's
/// discovered physical-address width means the CPU cannot complete the edit's
/// invalidation by this architectural path.
public struct X64EPTShootdown: Equatable, Sendable {
  public let request: X64EPTShootdownRequest
  public let invalidation: X64EPTInvalidation
  public let physicalBits: UInt8

  @_semantics("tarwin.context.any")
  public init?(
    _ request: X64EPTShootdownRequest,
    capabilities: X64EPTInvalidationCapabilities,
    physicalBits: UInt8
  ) {
    guard capabilities.instruction else { return nil }
    let invalidation: X64EPTInvalidation
    switch request {
    case .context(let eptp):
      guard x64EPTPValid(eptp, physicalBits: physicalBits) else { return nil }
      if capabilities.singleContext {
        invalidation = .context(eptp: eptp)
      } else {
        guard capabilities.allContexts else { return nil }
        invalidation = .fallbackAllContexts
      }
    case .allContexts:
      guard capabilities.allContexts else { return nil }
      invalidation = .allContexts
    }
    self.request = request
    self.invalidation = invalidation
    self.physicalBits = physicalBits
  }

  @_semantics("tarwin.context.any")
  public var descriptor: (low: UInt64, high: UInt64)? {
    x64InveptDescriptor(
      invalidation.type, eptp: invalidation.eptp, physicalBits: physicalBits)
  }
}

/// Admit one EPT shootdown against machine-wide processor evidence. The
/// machine must have one uniform VMX interface and a validated width closure;
/// the narrowest physical width is then the only width whose high bits may be
/// assumed zero on every CPU. Nil means either no such machine interface or no
/// implemented INVEPT extent for the request, never a partial heterogeneous
/// invalidation.
@_semantics("tarwin.context.any")
public func x64EPTShootdown(
  _ request: X64EPTShootdownRequest,
  machine: X64ProcessorSetFeatures
) -> X64EPTShootdown? {
  guard let capabilities = machine.machineWideEPTInvalidationCapabilities,
    let widths = machine.machineWideAddressWidths
  else { return nil }
  return X64EPTShootdown(
    request, capabilities: capabilities,
    physicalBits: widths.physicalAddressBits)
}

/// Pinned sender-owned state for one remote EPT invalidation. The ordinary
/// remote-call completion bit proves only that the target routine returned;
/// this outcome word carries whether INVEPT itself completed. The target
/// publishes it before the remote call becomes idle, so a sender that waited
/// for the call can acquire the exact outcome here.
public struct X64EPTShootdownRecord: ~Copyable, @unchecked Sendable {
  private static let pending: UInt64 = 0
  private static let completed: UInt64 = 1
  private static let failed: UInt64 = 2

  public let shootdown: X64EPTShootdown
  private let outcomeWord = KernelAtomicUInt64(Self.pending)

  @_semantics("tarwin.context.any")
  public init(_ shootdown: X64EPTShootdown) {
    self.shootdown = shootdown
  }

  /// Prepare the record for a new post. The caller serializes uses of the
  /// matching remote call, so no target can still be publishing the previous
  /// outcome when this is used correctly. Sending checks that the matching
  /// remote call is idle before calling this; resetting first would otherwise
  /// race the target's publication for the still-active earlier call.
  @_semantics("tarwin.context.any")
  public borrowing func reset() {
    outcomeWord.storeRelaxed(Self.pending)
  }

  /// nil while no target has completed this post; otherwise whether INVEPT
  /// retired the requested translations on the target CPU.
  @_semantics("tarwin.context.any")
  public borrowing func outcome() -> Bool? {
    switch outcomeWord.loadAcquire() {
    case Self.completed: return true
    case Self.failed: return false
    default: return nil
    }
  }

  @_semantics("tarwin.context.any")
  internal borrowing func publish(_ outcome: Bool) {
    outcomeWord.storeRelease(outcome ? Self.completed : Self.failed)
  }
}

/// INVVPID invalidation type. The logical-processor instruction retires
/// combined guest-linear translations tagged by VPID, regardless of the EPTP
/// or PCID with which they were constructed.
public enum X64InvvpidType: UInt64, Equatable, Sendable {
  case individualAddress = 0
  case singleContext = 1
  case allContexts = 2
  case singleContextRetainingGlobals = 3
}

/// IA32_VMX_EPT_VPID_CAP facts for VPID invalidation. These are the
/// architectural MSR bit positions: bit 32 is INVVPID itself and bits
/// 40...43 enumerate the four extents. A type bit has no operational meaning
/// when the instruction bit is absent.
public struct X64VPIDInvalidationCapabilities: Equatable, Sendable {
  public static let instructionBit: UInt64 = 1 << 32
  public static let individualAddressBit: UInt64 = 1 << 40
  public static let singleContextBit: UInt64 = 1 << 41
  public static let allContextsBit: UInt64 = 1 << 42
  public static let singleContextRetainingGlobalsBit: UInt64 = 1 << 43

  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @_semantics("tarwin.context.any")
  public var instruction: Bool { rawValue & Self.instructionBit != 0 }

  @_semantics("tarwin.context.any")
  public func supports(_ type: X64InvvpidType) -> Bool {
    guard instruction else { return false }
    switch type {
    case .individualAddress: return rawValue & Self.individualAddressBit != 0
    case .singleContext: return rawValue & Self.singleContextBit != 0
    case .allContexts: return rawValue & Self.allContextsBit != 0
    case .singleContextRetainingGlobals:
      return rawValue & Self.singleContextRetainingGlobalsBit != 0
    }
  }
}

/// True when `va` is a canonical linear address in the four- or five-level
/// regime. Unlike INVLPG this is byte-granular: INVVPID's individual-address
/// descriptor names one linear address, not necessarily a page boundary.
@_semantics("tarwin.context.any")
public func x64CanonicalLinearAddress(_ va: UInt64, la57: Bool) -> Bool {
  let bits: UInt64 = la57 ? 56 : 47
  let sign = (va >> bits) & 1
  let upper = va >> (bits + 1)
  let expected: UInt64 = sign == 1 ? (UInt64.max >> (bits + 1)) : 0
  return upper == expected
}

/// INVVPID 128-bit descriptor pair. The low qword is VPID[15:0] with
/// bits 63:16 exactly zero; the high qword is the linear address for the
/// individual-address form and zero for wider forms. VPID zero is admitted
/// only when the all-contexts form ignores the field.
@_semantics("tarwin.context.any")
public func x64InvvpidDescriptor(
  _ type: X64InvvpidType, vpid: UInt16, va: UInt64, la57: Bool
) -> (low: UInt64, high: UInt64)? {
  switch type {
  case .individualAddress:
    guard vpid != 0, x64CanonicalLinearAddress(va, la57: la57) else { return nil }
    return (UInt64(vpid), va)
  case .singleContext, .singleContextRetainingGlobals:
    guard vpid != 0, va == 0 else { return nil }
    return (UInt64(vpid), 0)
  case .allContexts:
    guard vpid == 0, va == 0 else { return nil }
    return (0, 0)
  }
}

/// The combined guest translations a hypervisor edit or identifier-reuse
/// event asks one CPU to retire.
public enum X64VPIDShootdownRequest: Equatable, Sendable {
  case address(vpid: UInt16, va: UInt64)
  case context(vpid: UInt16)
  case contextRetainingGlobals(vpid: UInt16)
  case allContexts
}

/// The exact INVVPID extent hardware is asked to execute. `fallback` cases
/// record a broadening forced by absent narrow-extent evidence; they never
/// narrow the requested invalidation.
public enum X64VPIDInvalidation: Equatable, Sendable {
  case individualAddress(vpid: UInt16, va: UInt64)
  case context(vpid: UInt16)
  case contextRetainingGlobals(vpid: UInt16)
  case fallbackSingleContext(vpid: UInt16)
  case fallbackAllContexts
  case allContexts

  @_semantics("tarwin.context.any")
  public var type: X64InvvpidType {
    switch self {
    case .individualAddress: return .individualAddress
    case .context, .fallbackSingleContext: return .singleContext
    case .contextRetainingGlobals: return .singleContextRetainingGlobals
    case .fallbackAllContexts, .allContexts: return .allContexts
    }
  }

  @_semantics("tarwin.context.any")
  public var vpid: UInt16 {
    switch self {
    case .individualAddress(let vpid, _), .context(let vpid),
      .contextRetainingGlobals(let vpid), .fallbackSingleContext(let vpid):
      return vpid
    case .fallbackAllContexts, .allContexts: return 0
    }
  }

  @_semantics("tarwin.context.any")
  public var va: UInt64 {
    switch self {
    case .individualAddress(_, let va): return va
    default: return 0
    }
  }
}

/// One admitted VPID shootdown request, including the exact narrow-to-broad
/// fallback selected from hardware evidence.
public struct X64VPIDShootdown: Equatable, Sendable {
  public let request: X64VPIDShootdownRequest
  public let invalidation: X64VPIDInvalidation
  public let la57: Bool

  @_semantics("tarwin.context.any")
  public init?(
    _ request: X64VPIDShootdownRequest,
    capabilities: X64VPIDInvalidationCapabilities,
    la57: Bool
  ) {
    guard capabilities.instruction else { return nil }
    let invalidation: X64VPIDInvalidation
    switch request {
    case .address(let vpid, let va):
      guard vpid != 0, x64CanonicalLinearAddress(va, la57: la57) else { return nil }
      if capabilities.supports(.individualAddress) {
        invalidation = .individualAddress(vpid: vpid, va: va)
      } else if capabilities.supports(.singleContext) {
        invalidation = .fallbackSingleContext(vpid: vpid)
      } else {
        guard capabilities.supports(.allContexts) else { return nil }
        invalidation = .fallbackAllContexts
      }
    case .context(let vpid):
      guard vpid != 0 else { return nil }
      if capabilities.supports(.singleContext) {
        invalidation = .context(vpid: vpid)
      } else {
        guard capabilities.supports(.allContexts) else { return nil }
        invalidation = .fallbackAllContexts
      }
    case .contextRetainingGlobals(let vpid):
      guard vpid != 0 else { return nil }
      if capabilities.supports(.singleContextRetainingGlobals) {
        invalidation = .contextRetainingGlobals(vpid: vpid)
      } else if capabilities.supports(.singleContext) {
        invalidation = .fallbackSingleContext(vpid: vpid)
      } else {
        guard capabilities.supports(.allContexts) else { return nil }
        invalidation = .fallbackAllContexts
      }
    case .allContexts:
      guard capabilities.supports(.allContexts) else { return nil }
      invalidation = .allContexts
    }
    self.request = request
    self.invalidation = invalidation
    self.la57 = la57
  }

  @_semantics("tarwin.context.any")
  public var descriptor: (low: UInt64, high: UInt64)? {
    x64InvvpidDescriptor(
      invalidation.type, vpid: invalidation.vpid, va: invalidation.va, la57: la57)
  }
}

/// Admit one VPID shootdown against machine-wide processor evidence in the
/// machine's admitted paging mode. Canonicality is interpreted in exactly that
/// mode: a four-level machine rejects an address outside the 48-bit canonical
/// regime, while an admitted five-level machine uses the 57-bit regime rather
/// than truncating either form. Nil means no uniform VMX interface, no admitted
/// paging mode, or no implemented INVVPID extent for the request.
@_semantics("tarwin.context.any")
public func x64VPIDShootdown(
  _ request: X64VPIDShootdownRequest,
  machine: X64ProcessorSetFeatures,
  la57: Bool
) -> X64VPIDShootdown? {
  guard machine.admitsMachineWidePagingMode(la57: la57),
    let capabilities = machine.machineWideVPIDInvalidationCapabilities
  else { return nil }
  return X64VPIDShootdown(request, capabilities: capabilities, la57: la57)
}

/// Pinned sender-owned state for one remote VPID invalidation, with the same
/// completion contract as `X64EPTShootdownRecord`.
public struct X64VPIDShootdownRecord: ~Copyable, @unchecked Sendable {
  private static let pending: UInt64 = 0
  private static let completed: UInt64 = 1
  private static let failed: UInt64 = 2

  public let shootdown: X64VPIDShootdown
  private let outcomeWord = KernelAtomicUInt64(Self.pending)

  @_semantics("tarwin.context.any")
  public init(_ shootdown: X64VPIDShootdown) {
    self.shootdown = shootdown
  }

  @_semantics("tarwin.context.any")
  public borrowing func reset() {
    outcomeWord.storeRelaxed(Self.pending)
  }

  @_semantics("tarwin.context.any")
  public borrowing func outcome() -> Bool? {
    switch outcomeWord.loadAcquire() {
    case Self.completed: return true
    case Self.failed: return false
    default: return nil
    }
  }

  @_semantics("tarwin.context.any")
  internal borrowing func publish(_ outcome: Bool) {
    outcomeWord.storeRelease(outcome ? Self.completed : Self.failed)
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Run `shootdown` on this CPU and return the exact admitted extent that
  /// completed. false means descriptor construction or the INVEPT instruction
  /// failed; the edit's retirement is not complete and the composition must
  /// fail closed rather than reuse the affected guest-root generation.
  @_semantics("tarwin.context.any")
  public func x64RunEPTShootdown(_ shootdown: X64EPTShootdown) -> Bool {
    var storage = InlineArray<2, UInt64>(repeating: 0)
    // Invariant: the descriptor is this frame's own 16 bytes. The instruction
    // reads it before the closure returns, and no other CPU is given its
    // address.
    return withUnsafeMutableBytes(of: &storage) {
      unsafe x64InvalidateEPT(
        shootdown.invalidation.type, eptp: shootdown.invalidation.eptp,
        physicalBits: shootdown.physicalBits, storage: $0)
    }
  }

  /// The remote-call routine of an EPT shootdown: run the record `argument`
  /// names on this CPU and publish its outcome before the queue marks the
  /// remote call idle. nil means the word names no record; false means a
  /// valid request did not architecturally complete and that failure is
  /// already visible through `X64EPTShootdownRecord.outcome()`.
  // Invariant: The caller of this `@unsafe` function passes the argument word
  // of a call posted by `x64SendEPTShootdown`, whose sender keeps the record
  // it names pinned and its shootdown unchanged until that call is idle,
  // which it is not before this routine returns.
  @_semantics("tarwin.context.any")
  @unsafe public func x64ServeEPTShootdown(argument: UInt64) -> Bool? {
    guard let record = unsafe UnsafePointer<X64EPTShootdownRecord>(bitPattern: UInt(argument)) else {
      return nil
    }
    let outcome = x64RunEPTShootdown(unsafe record.pointee.shootdown)
    unsafe record.pointee.publish(outcome)
    return outcome
  }

  /// Ask the CPU that owns `queue` to run `record`: clear its outcome, post
  /// `call` under the composition's `routine` word and, when the queue was
  /// empty, send that CPU the remote-call IPI. The invalidation is complete
  /// on the target only when the call is idle again and the record outcome
  /// is true; a sender that waits must keep answering calls made to its own
  /// CPU. false means `call` is still posted from an earlier use or the IPI
  /// could not be sent.
  // Invariant: The caller of this `@unsafe` function keeps `record` and
  // `call` pinned, and the record's shootdown unchanged, until `call` is idle
  // again; `queue` is the one the CPU with x2APIC identifier `apicID` drains
  // with `x64ServeEPTShootdown` for `routine`.
  @_semantics("tarwin.context.any")
  @unsafe public func x64SendEPTShootdown(
    _ record: UnsafePointer<X64EPTShootdownRecord>, call: UnsafeMutablePointer<KernelRemoteCall>,
    queue: borrowing KernelRemoteCallQueue, routine: UInt64, apicID: UInt32
  ) -> Bool {
    guard unsafe call.pointee.isIdle() else { return false }
    unsafe record.pointee.reset()
    switch unsafe queue.post(call, routine: routine, argument: UInt64(UInt(bitPattern: record))) {
    case .busy: return false
    case .queued(let interruptTarget):
      return interruptTarget ? x64SendKernelIPI(.remoteCall, to: apicID) : true
    }
  }

  /// Run `shootdown` on this CPU. false means descriptor construction or the
  /// INVVPID instruction failed; the affected tagged translations may still
  /// exist, so identifier reuse or translation retirement must fail closed.
  @_semantics("tarwin.context.any")
  public func x64RunVPIDShootdown(_ shootdown: X64VPIDShootdown) -> Bool {
    var storage = InlineArray<2, UInt64>(repeating: 0)
    // Invariant: as for the EPT descriptor above.
    return withUnsafeMutableBytes(of: &storage) {
      unsafe x64InvalidateVPID(
        shootdown.invalidation.type, vpid: shootdown.invalidation.vpid,
        va: shootdown.invalidation.va, la57: shootdown.la57, storage: $0)
    }
  }

  /// The remote-call routine of a VPID shootdown, publishing the exact
  /// instruction outcome into the sender-owned record before the remote call
  /// becomes idle.
  // Invariant: As for `x64ServeEPTShootdown`, with the record type of this
  // invalidation family.
  @_semantics("tarwin.context.any")
  @unsafe public func x64ServeVPIDShootdown(argument: UInt64) -> Bool? {
    guard let record = unsafe UnsafePointer<X64VPIDShootdownRecord>(bitPattern: UInt(argument)) else {
      return nil
    }
    let outcome = x64RunVPIDShootdown(unsafe record.pointee.shootdown)
    unsafe record.pointee.publish(outcome)
    return outcome
  }

  /// Ask the CPU that owns `queue` to run `record` and report through its
  /// outcome word. The completion and failure rules are exactly those of
  /// `x64SendEPTShootdown`.
  // Invariant: As for `x64SendEPTShootdown`, with the record type of this
  // invalidation family.
  @_semantics("tarwin.context.any")
  @unsafe public func x64SendVPIDShootdown(
    _ record: UnsafePointer<X64VPIDShootdownRecord>, call: UnsafeMutablePointer<KernelRemoteCall>,
    queue: borrowing KernelRemoteCallQueue, routine: UInt64, apicID: UInt32
  ) -> Bool {
    guard unsafe call.pointee.isIdle() else { return false }
    unsafe record.pointee.reset()
    switch unsafe queue.post(call, routine: routine, argument: UInt64(UInt(bitPattern: record))) {
    case .busy: return false
    case .queued(let interruptTarget):
      return interruptTarget ? x64SendKernelIPI(.remoteCall, to: apicID) : true
    }
  }
#endif
