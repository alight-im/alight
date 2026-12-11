/// Shared local performance-counter-overflow routing for x64.
///
/// Intel and newer AMD CPUs give every implemented performance counter one
/// overflow-status bit, but the local APIC has only one performance-monitor
/// interrupt entry. Tarwin has at least three independent counter owners on
/// one CPU: the hard-lockup heartbeat, the native-probe instruction meter
/// and profiling sessions. This file owns the fixed allocation-free
/// ownership word, exact attribution rules, local-APIC entry validation and
/// the bounded CPU-local session demultiplexer. It does not own watchdog
/// policy, tarwin-trace session storage or sample serialization; those are
/// composition responsibilities above the architectural evidence produced
/// here.
public enum X64CounterOverflowBits {
  /// Tarwin's x64 overflow-slot namespace: programmable counters 0...31 and
  /// Intel fixed counters 32...34. AMD has no fixed counters in this
  /// namespace, and bits at or above thirty-five cannot be counter evidence.
  public static let slotCount: UInt8 = 35
  public static let namespaceMask: UInt64 = (UInt64(1) << 35) - 1

  /// The overflow bit of one Tarwin counter slot, or nil outside the
  /// architectural namespace.
  @_semantics("tarwin.context.any")
  public static func bit(ofSlot slot: UInt8) -> UInt64? {
    guard slot < slotCount else { return nil }
    return UInt64(1) << slot
  }

  /// Bits implemented by this CPU's performance unit. Intel contributes its
  /// implemented programmable and fixed counters; AMD contributes only its
  /// implemented programmable counters. Counter absence is not unowned
  /// ownership: it is malformed hardware evidence if reported in an overflow
  /// bitmap.
  @_semantics("tarwin.context.any")
  public static func implementedMask(
    evidence: X64PerformanceCounterMachineEvidence
  ) -> UInt64 {
    var mask: UInt64 = 0
    var slot: UInt8 = 0
    while slot < slotCount {
      if evidence.implements(slot: slot) { mask |= UInt64(1) << slot }
      slot += 1
    }
    return mask
  }

  /// Validate one explicit architectural overflow bitmap against the exact
  /// machine evidence. Bits for absent slots are not masked away because the
  /// same noncompliant machine may be misreporting implemented counters.
  @_semantics("tarwin.context.any")
  public static func validWord(
    _ raw: UInt64,
    evidence: X64PerformanceCounterMachineEvidence
  ) -> UInt64? {
    guard raw & ~implementedMask(evidence: evidence) == 0 else { return nil }
    return raw
  }

  /// Decode a slot from one single-bit mask. Nil means zero or multiple bits,
  /// because those are not one counter's identity.
  @_semantics("tarwin.context.any")
  public static func slot(ofSingleBit bit: UInt64) -> UInt8? {
    guard bit != 0, bit & (bit - 1) == 0, bit & namespaceMask == bit else { return nil }
    return UInt8(bit.trailingZeroBitCount)
  }
}

/// Which kernel owner a counter slot has for overflow routing. Ownership is
/// architectural attribution only; object lifetime remains in the composition
/// that reserved the counter.
public enum X64CounterOverflowOwner: UInt8, Equatable, Sendable {
  /// No kernel owner has reserved the counter. Its overflow is foreign
  /// evidence, never a profiling sample by default.
  case unowned = 0
  /// The hard-lockup heartbeat owns the counter for the life of the kernel.
  case hardLockup = 1
  /// The native-probe instruction meter owns the counter. It free-runs and
  /// does not request overflow interrupts, so an overflow bit is machine
  /// evidence rather than profiling input.
  case instructionMeter = 2
  /// A profiling session owns the counter dynamically.
  case profiling = 3
}

/// Per-CPU ownership of x64 performance-counter overflow bits.
///
/// The value is three disjoint masks. Hard-lockup and instruction-meter
/// ownership are lifetime reservations and each is singular: lending either
/// counter to profiling would invalidate watchdog or probe-cost evidence.
/// Profiling ownership is dynamic because sessions claim and release counters
/// as the counter composition schedules them.
@safe public struct X64CounterOverflowOwnership: Equatable, Sendable {
  public private(set) var hardLockupMask: UInt64 = 0
  public private(set) var instructionMeterMask: UInt64 = 0
  public private(set) var profilingMask: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  /// Construct a complete boot-time ownership set. Namespace violations,
  /// overlap or more than one lifetime owner of either kind are refused rather
  /// than normalized.
  @_semantics("tarwin.context.any")
  public init?(
    hardLockupSlot: UInt8? = nil,
    instructionMeterSlot: UInt8? = nil,
    profilingMask: UInt64 = 0
  ) {
    self.init()
    if let hardLockupSlot {
      guard reserveHardLockup(hardLockupSlot) else { return nil }
    }
    if let instructionMeterSlot {
      guard reserveInstructionMeter(instructionMeterSlot) else { return nil }
    }
    guard profilingMask & ~X64CounterOverflowBits.namespaceMask == 0,
      profilingMask & (hardLockupMask | instructionMeterMask) == 0
    else { return nil }
    self.profilingMask = profilingMask
  }

  /// Every overflow bit this CPU has explicitly assigned.
  @_semantics("tarwin.context.any")
  public var ownedMask: UInt64 {
    hardLockupMask | instructionMeterMask | profilingMask
  }

  /// The owner of one architectural counter slot. Slots outside 0...34 produce
  /// nil rather than `.unowned`, because they cannot be overflow counters.
  @_semantics("tarwin.context.any")
  public func owner(ofSlot slot: UInt8) -> X64CounterOverflowOwner? {
    guard let bit = X64CounterOverflowBits.bit(ofSlot: slot) else { return nil }
    if hardLockupMask & bit != 0 { return .hardLockup }
    if instructionMeterMask & bit != 0 { return .instructionMeter }
    if profilingMask & bit != 0 { return .profiling }
    return .unowned
  }

  /// Reserve the hard-lockup heartbeat counter. The reservation succeeds once,
  /// on an unowned namespace slot, and is permanent so watchdog overflow
  /// identity is stable before any profiling session is admitted.
  @_semantics("tarwin.context.any")
  public mutating func reserveHardLockup(_ slot: UInt8) -> Bool {
    guard hardLockupMask == 0,
      let bit = X64CounterOverflowBits.bit(ofSlot: slot),
      ownedMask & bit == 0
    else { return false }
    hardLockupMask = bit
    return true
  }

  /// Reserve the native-probe instruction-meter counter. This lifetime
  /// reservation is permanent and singular. The meter's wrapping arithmetic is
  /// accounting evidence; its overflow bit must never be sold as a sample.
  @_semantics("tarwin.context.any")
  public mutating func reserveInstructionMeter(_ slot: UInt8) -> Bool {
    guard instructionMeterMask == 0,
      let bit = X64CounterOverflowBits.bit(ofSlot: slot),
      ownedMask & bit == 0
    else { return false }
    instructionMeterMask = bit
    return true
  }

  /// Add one profiling counter. False is refusal: outside the namespace or
  /// already owned. The counter composition separately owns event selection
  /// and slot allocation; this bit prevents ambiguous interrupt attribution.
  @_semantics("tarwin.context.any")
  public mutating func acquireProfiling(_ slot: UInt8) -> Bool {
    guard let bit = X64CounterOverflowBits.bit(ofSlot: slot), ownedMask & bit == 0
    else { return false }
    profilingMask |= bit
    return true
  }

  /// Remove one profiling counter after its final overflow state has been
  /// drained. Watchdog and meter ownership cannot be released through this
  /// type by design.
  @_semantics("tarwin.context.any")
  public mutating func releaseProfiling(_ slot: UInt8) -> Bool {
    guard let bit = X64CounterOverflowBits.bit(ofSlot: slot), profilingMask & bit != 0
    else { return false }
    profilingMask &= ~bit
    return true
  }
}

/// A bounded forward iterator over set x64 overflow-slot bits. Iteration cost
/// is proportional to overflowed counters rather than the fixed namespace;
/// each step removes the lowest set bit.
@safe public struct X64CounterOverflowMaskIterator: Equatable, Sendable {
  private var remaining: UInt64

  @_semantics("tarwin.context.any")
  public init(mask: UInt64) {
    remaining = mask & X64CounterOverflowBits.namespaceMask
  }

  /// The next slot in ascending order, or nil at the end.
  @_semantics("tarwin.context.any")
  public mutating func next() -> UInt8? {
    guard remaining != 0 else { return nil }
    let slot = UInt8(remaining.trailingZeroBitCount)
    remaining &= remaining - 1
    return slot
  }

  /// Bits not yet yielded. A composition can prove a drain consumed every bit
  /// it claimed before acknowledging or unmasking the shared interrupt.
  @_semantics("tarwin.context.any")
  public var remainingMask: UInt64 { remaining }
}

/// How one valid explicit x64 overflow bitmap is attributed under ownership
/// of the interrupted CPU. The masks are disjoint by construction. Foreign
/// means architecturally valid implemented-counter overflow evidence with no
/// kernel owner, not noise to normalize away.
public struct X64CounterOverflowAttribution: Equatable, Sendable {
  /// Whether the interrupt evidence matched the local performance entry's
  /// expected vector and delivery mode before counter bits were interpreted.
  public let interruptPending: Bool
  /// All well-formed implemented overflow bits in the one snapshot.
  public let overflowMask: UInt64
  /// Whether the hard-lockup counter is among them.
  public let hardLockup: Bool
  /// Overflow bits owned by profiling sessions.
  public let profilingMask: UInt64
  /// Overflow bits owned by the free-running instruction meter. These are
  /// machine-evidence trouble, not samples.
  public let instructionMeterMask: UInt64
  /// Implemented overflow bits with no kernel owner.
  public let foreignMask: UInt64

  /// A matched interrupt whose valid snapshot contains no counter bit.
  @_semantics("tarwin.context.any")
  public var spurious: Bool { interruptPending && overflowMask == 0 }

  /// Whether profiling must run even when the watchdog also fired.
  @_semantics("tarwin.context.any")
  public var profilingDrainRequired: Bool { profilingMask != 0 }

  /// Whether valid overflow evidence exists that neither watchdog nor
  /// profiling may consume as its own.
  @_semantics("tarwin.context.any")
  public var machineEvidenceRequiresDiagnosis: Bool {
    instructionMeterMask != 0 || foreignMask != 0
  }
}

/// The architectural routing decision for one x64 performance interrupt.
/// The type fixes ordering and ownership data; the writes themselves remain
/// with the watchdog, performance-session router and local-APIC owner.
public enum X64CounterOverflowRoute: Equatable, Sendable {
  /// The explicit overflow bitmap carried bits for counters this CPU does not
  /// implement, or bits outside the x64 namespace. Nothing is consumed.
  case malformedOverflowWord(UInt64)
  /// The interrupt evidence did not match the performance entry. Sticky bits
  /// remain visible in the associated attribution, but no route exists here.
  case quiescent(X64CounterOverflowAttribution)
  /// The interrupt matched but there were no valid counter bits.
  case spurious
  /// The watchdog counter overflowed. Composition invokes the watchdog claim
  /// first while retaining this exact snapshot; if profiling bits are present
  /// it then drains exactly those counters in the same invocation.
  case hardLockupFirst(X64CounterOverflowAttribution)
  /// No watchdog bit is present and at least one profiling counter is.
  case profiling(X64CounterOverflowAttribution)
  /// Pending overflow evidence exists only in instruction-meter or foreign
  /// bits. This is not profiling work and the fail-closed default is to leave
  /// the shared source masked until composition repairs machine ownership.
  case machineFault(X64CounterOverflowAttribution)
}

/// Attribute one x64 performance interrupt against an already-sampled explicit
/// overflow bitmap. `interruptPending` is route evidence supplied by the local
/// APIC dispatcher (vector and delivery mode), not merely the fact that some
/// code was entered. `counterOverflowWord` must have been read once before any
/// owner acknowledges its counter.
///
/// This classifier is valid only on Intel and AMD PerfMonV2 machines with an
/// architectural overflow-status register. Legacy AMD has no such bitmap and
/// must use registered-counter inference instead; passing zero here would
/// incorrectly call every genuine legacy overflow spurious.
@_semantics("tarwin.context.any")
public func x64CounterOverflowRoute(
  interruptPending: Bool,
  counterOverflowWord: UInt64,
  evidence: X64PerformanceCounterMachineEvidence,
  ownership: X64CounterOverflowOwnership
) -> X64CounterOverflowRoute {
  guard X64PerformanceCounterOverflow.hasExplicitStatus(evidence: evidence),
    let overflowMask = X64CounterOverflowBits.validWord(
      counterOverflowWord, evidence: evidence)
  else { return .malformedOverflowWord(counterOverflowWord) }

  let attribution = X64CounterOverflowAttribution(
    interruptPending: interruptPending,
    overflowMask: overflowMask,
    hardLockup: overflowMask & ownership.hardLockupMask != 0,
    profilingMask: overflowMask & ownership.profilingMask,
    instructionMeterMask: overflowMask & ownership.instructionMeterMask,
    foreignMask: overflowMask & ~ownership.ownedMask)

  guard attribution.interruptPending else { return .quiescent(attribution) }
  if attribution.overflowMask == 0 { return .spurious }
  if attribution.hardLockup { return .hardLockupFirst(attribution) }
  if attribution.profilingMask != 0 { return .profiling(attribution) }
  return .machineFault(attribution)
}

/// How the local APIC performance-monitor entry delivers overflow interrupts.
/// Fixed delivery uses a device vector; non-maskable delivery is the delivery
/// mode required while the hard-lockup counter is armed. The same LVT entry is
/// shared by every counter owner, so changing delivery mode is a composition
/// invariant, not a per-session choice.
public enum X64PerformanceInterruptDelivery: Equatable, Sendable {
  case fixedVector(UInt8)
  case nonMaskable

  /// The architectural trap vector this delivery produces. NMI arrives as
  /// vector two rather than through the IDT device-vector namespace.
  @_semantics("tarwin.context.any")
  public var trapVector: UInt64 {
    switch self {
    case .fixedVector(let vector): return UInt64(vector)
    case .nonMaskable: return 2
    }
  }
}

/// Whether interrupt evidence belongs to this exact performance entry.
public enum X64PerformanceInterruptOrigin: Equatable, Sendable {
  /// The vector is not even the vector this delivery mode produces.
  case foreignInterrupt
  /// The vector matches, but the LVT entry's delivery mode or programmable
  /// fields do not. The interrupt cannot be trusted as this owner's evidence.
  case deliveryMismatch
  /// Vector and entry evidence both match.
  case owned
}

/// How a shared performance-interrupt service begins.
public enum X64PerformanceInterruptServiceStart: Equatable, Sendable {
  case foreignInterrupt
  case deliveryMismatch
  /// The mask write or its exact readback failed. Nothing else was consumed.
  case maskFailed
  /// The entry was masked and no explicit overflow bit was pending.
  case quiescent
  /// The entry was masked and this one bitmap is the generation to service.
  case pending(UInt64)
}

/// CPU-local programming shape of the shared local-APIC performance-monitor
/// entry. The route is deliberately small and stateless: ownership is proved
/// by the vector, delivery mode and exact LVT readback at every invocation.
public struct X64PerformanceInterruptRoute: Equatable, Sendable {
  /// Writable low LVT fields preserved by `x64LVTEntry`. Bit twelve (delivery
  /// status) is outside this mask and therefore never causes a false mismatch.
  public static let programmableMask: UInt64 = 0x1_07ff
  /// Mask bit excluded when comparing delivery shape.
  public static let maskBit: UInt64 = UInt64(1) << 16

  public let delivery: X64PerformanceInterruptDelivery

  /// Construct a route only for a valid x64 device vector or NMI. User input,
  /// exception vectors, kernel IPI vectors and invalid fixed encodings are
  /// refused rather than normalized.
  @_semantics("tarwin.context.any")
  public init?(delivery: X64PerformanceInterruptDelivery) {
    switch delivery {
    case .fixedVector(let vector):
      guard X64DeviceVectorSpace.validDeviceVector(vector) else { return nil }
    case .nonMaskable:
      break
    }
    self.delivery = delivery
  }

  /// The exact LVT value this route programs. Performance entries are
  /// installed masked so counter ownership can be established before an
  /// overflow is allowed to interrupt.
  @_semantics("tarwin.context.any")
  public func entry(masked: Bool) -> UInt64 {
    switch delivery {
    case .fixedVector(let vector):
      return x64LVTEntry(vector: vector, deliveryMode: .fixed, masked: masked) ?? 0
    case .nonMaskable:
      return x64LVTEntry(vector: 0, deliveryMode: .nmi, masked: masked) ?? 0
    }
  }

  /// Whether one trap vector and LVT readback belong to this route. Only the
  /// delivery-mode-significant programmable fields are compared; mask state is
  /// deliberately ignored because interrupt service itself changes it.
  @_semantics("tarwin.context.any")
  public func origin(vector: UInt64, lvtEntry: UInt64) -> X64PerformanceInterruptOrigin {
    guard vector == delivery.trapVector else { return .foreignInterrupt }
    let shapeMask = Self.programmableMask & ~Self.maskBit
    return lvtEntry & shapeMask == entry(masked: false) & shapeMask
      ? .owned : .deliveryMismatch
  }

  /// Install the entry masked and prove exact readback. Failure leaves the
  /// entry in the written state and returns false; composition must not admit
  /// counter owners as though interrupts were controlled.
  @_semantics("tarwin.context.any")
  public func installMasked<R: X64PerformanceRegisters>(_ registers: inout R) -> Bool {
    let value = entry(masked: true)
    registers.writeMSR(X64X2APICMSR.lvtPerformance, value)
    return registers.readMSR(X64X2APICMSR.lvtPerformance)
      & Self.programmableMask == value & Self.programmableMask
  }

  /// Mask the shared entry before sampling overflow state and validate that
  /// the interrupt belongs to this route. On machines with explicit overflow
  /// status the returned bitmap is the one generation all owners must share;
  /// no owner may re-read status after another owner has acknowledged it.
  /// Legacy AMD has no explicit bitmap and returns a zero pending word; its
  /// registered counters are inferred by the session router instead.
  @_semantics("tarwin.context.any")
  public func beginService<R: X64PerformanceRegisters>(
    vector: UInt64,
    evidence: X64PerformanceCounterMachineEvidence,
    registers: inout R
  ) -> X64PerformanceInterruptServiceStart {
    let current = registers.readMSR(X64X2APICMSR.lvtPerformance)
    switch origin(vector: vector, lvtEntry: current) {
    case .foreignInterrupt: return .foreignInterrupt
    case .deliveryMismatch: return .deliveryMismatch
    case .owned: break
    }

    let masked = entry(masked: true)
    registers.writeMSR(X64X2APICMSR.lvtPerformance, masked)
    guard registers.readMSR(X64X2APICMSR.lvtPerformance)
      & Self.programmableMask == masked & Self.programmableMask
    else { return .maskFailed }

    guard X64PerformanceCounterOverflow.hasExplicitStatus(evidence: evidence)
    else { return .pending(0) }
    let pending = X64PerformanceCounterOverflow.pendingBitmap(
      evidence: evidence, registers: &registers)
    return pending == 0 ? .quiescent : .pending(pending)
  }

  /// Finish one service generation. `reenable` is false when foreign or
  /// unattributable overflow evidence remains: the fail-closed state is a
  /// masked entry, because unmasking it would repeatedly interrupt without a
  /// consumable owner. True means the exact readback matched the requested
  /// final state.
  @_semantics("tarwin.context.any")
  public func finishService<R: X64PerformanceRegisters>(
    reenable: Bool,
    registers: inout R
  ) -> Bool {
    let value = entry(masked: !reenable)
    registers.writeMSR(X64X2APICMSR.lvtPerformance, value)
    return registers.readMSR(X64X2APICMSR.lvtPerformance)
      & Self.programmableMask == value & Self.programmableMask
  }
}

/// Exact outcome data for one fully routed explicit-overflow generation.
/// `hardLockupClaimed` is nil when no watchdog bit was pending, false when a
/// watchdog bit was owned architecturally but its object was absent or failed
/// its claim, and true only after its counter was restarted while the shared
/// entry remained masked.
public struct X64SharedPerformanceInterruptServiceSummary: Equatable, Sendable {
  public let pendingBits: UInt64
  public let hardLockupClaimed: Bool?
  public let counterSummary: X64PerformanceCounterOverflowServiceSummary
  /// Instruction-meter and foreign implemented-counter bits in the original
  /// snapshot. They are never consumed as profiling evidence.
  public let machineEvidenceBits: UInt64
  /// Whether a pending hard-lockup bit could not be consumed by its exact
  /// owner. This is foreign machine evidence even when profiling succeeded.
  public let unattributableHardLockup: Bool
  /// Whether the route attempted to reopen the shared performance entry.
  public let reenableRequested: Bool

  @_semantics("tarwin.context.any")
  public init(
    pendingBits: UInt64,
    hardLockupClaimed: Bool?,
    counterSummary: X64PerformanceCounterOverflowServiceSummary,
    machineEvidenceBits: UInt64,
    unattributableHardLockup: Bool,
    reenableRequested: Bool
  ) {
    self.pendingBits = pendingBits
    self.hardLockupClaimed = hardLockupClaimed
    self.counterSummary = counterSummary
    self.machineEvidenceBits = machineEvidenceBits
    self.unattributableHardLockup = unattributableHardLockup
    self.reenableRequested = reenableRequested
  }
}

/// Result of fully routing one explicit x64 performance-overflow interrupt.
/// `.foreignSource` means the generation was serviced as far as ownership
/// allowed and the entry deliberately remains masked; composition must
/// diagnose machine evidence before reopening it. `.completionFailed` means
/// even that final mask/unmask state could not be proved.
public enum X64SharedPerformanceInterruptResult: Equatable, Sendable {
  case foreignInterrupt
  case deliveryMismatch
  case maskFailed
  case quiescent
  case malformedOverflowWord(UInt64)
  /// A lifetime watchdog or instruction-meter reservation overlaps a
  /// registered profiling session. Nothing is consumed because ownership is
  /// contradictory rather than merely absent.
  case ownershipConflict
  /// Watchdog ownership requires the shared performance entry to deliver
  /// NMIs, but this route was constructed for fixed-vector delivery. Nothing
  /// is consumed because reopening that entry would destroy the watchdog's
  /// hard-lockup evidence shape.
  case hardLockupDeliveryConflict
  /// The no-capture service found a pending sampling-mode session. Nothing
  /// was consumed because restarting it without even attempting bounded
  /// call-chain capture would silently destroy the profiling evidence the
  /// overflow exists to produce. Use the sampling service form instead.
  case sampleCaptureRequired(UInt64)
  case completed(X64SharedPerformanceInterruptServiceSummary)
  case foreignSource(X64SharedPerformanceInterruptServiceSummary)
  case completionFailed(X64SharedPerformanceInterruptServiceSummary)
}

extension X64PerformanceInterruptRoute {
  /// Fully route one explicit-status overflow generation without call-chain
  /// capture. This is the architecture-owned ordering for the shared local
  /// APIC source: validate and mask the entry, sample status once, prove that
  /// lifetime ownership does not overlap profiling, claim the watchdog first
  /// without reopening the entry, drain exactly the profiling-owned bits from
  /// the same bitmap, then make one final mask/unmask decision. Foreign,
  /// instruction-meter, unowned, corrupt-session, restart-failure and
  /// unclaimed-watchdog evidence all fail closed with the entry masked.
  ///
  /// Legacy AMD has no explicit status register and is deliberately refused
  /// as malformed input here. Its composition uses
  /// `serviceAMDInferredOverflows` after the same route masking step, because
  /// inference is exact only for counters registered with the router.
  @_semantics("tarwin.context.any")
  public func serviceExplicitOverflow<R: X64PerformanceRegisters>(
    vector: UInt64,
    evidence: X64PerformanceCounterMachineEvidence,
    ownership: X64CounterOverflowOwnership,
    counterRouter: inout X64PerformanceCounterOverflowRouter,
    hardLockup: X64HardLockupSource?,
    registers: inout R
  ) -> X64SharedPerformanceInterruptResult {
    guard X64PerformanceCounterOverflow.hasExplicitStatus(evidence: evidence)
    else { return .malformedOverflowWord(0) }

    let started = beginService(vector: vector, evidence: evidence, registers: &registers)
    let pending: UInt64
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .deliveryMismatch: return .deliveryMismatch
    case .maskFailed: return .maskFailed
    case .quiescent: return .quiescent
    case .pending(let bits): pending = bits
    }

    guard X64CounterOverflowBits.validWord(pending, evidence: evidence) != nil
    else {
      _ = finishService(reenable: false, registers: &registers)
      return .malformedOverflowWord(pending)
    }

    let lifetimeMask = ownership.hardLockupMask | ownership.instructionMeterMask
    guard lifetimeMask & counterRouter.registeredCounters == 0 else {
      _ = finishService(reenable: false, registers: &registers)
      return .ownershipConflict
    }
    guard ownership.hardLockupMask == 0 || delivery == .nonMaskable else {
      _ = finishService(reenable: false, registers: &registers)
      return .hardLockupDeliveryConflict
    }

    let attribution = X64CounterOverflowAttribution(
      interruptPending: true,
      overflowMask: pending,
      hardLockup: pending & ownership.hardLockupMask != 0,
      profilingMask: pending & ownership.profilingMask,
      instructionMeterMask: pending & ownership.instructionMeterMask,
      foreignMask: pending & ~ownership.ownedMask)

    let sampleRequired = counterRouter.samplingServiceRequiredBits(
      pendingOverflows: attribution.profilingMask)
    guard sampleRequired == 0 else {
      _ = finishService(reenable: false, registers: &registers)
      return .sampleCaptureRequired(sampleRequired)
    }

    var hardLockupClaimed: Bool? = nil
    var unattributableHardLockup = false
    if attribution.hardLockup {
      if let hardLockup {
        let claimed = hardLockup.claimDuringSharedOverflowService(&registers)
        hardLockupClaimed = claimed
        unattributableHardLockup = !claimed
      } else {
        hardLockupClaimed = false
        unattributableHardLockup = true
      }
    }

    let counterSummary = counterRouter.serviceOverflows(
      pendingOverflows: attribution.profilingMask,
      registers: &registers)
    let machineEvidenceBits = attribution.instructionMeterMask | attribution.foreignMask
    let failClosed = machineEvidenceBits != 0
      || counterSummary.unownedOverflowBits != 0
      || counterSummary.foreignSessionBits != 0
      || counterSummary.restartFailedBits != 0
      || unattributableHardLockup
    let reenable = !failClosed
    let completedWrite = finishService(reenable: reenable, registers: &registers)
    let summary = X64SharedPerformanceInterruptServiceSummary(
      pendingBits: pending,
      hardLockupClaimed: hardLockupClaimed,
      counterSummary: counterSummary,
      machineEvidenceBits: machineEvidenceBits,
      unattributableHardLockup: unattributableHardLockup,
      reenableRequested: reenable)
    guard completedWrite else { return .completionFailed(summary) }
    return reenable ? .completed(summary) : .foreignSource(summary)
  }

  /// Fully route one explicit-status overflow generation and capture bounded
  /// frame-pointer evidence for sampling counters. This is the same single-
  /// snapshot ordering as `serviceExplicitOverflow`: the watchdog is claimed
  /// first without reopening the shared entry, then exactly the profiling bits
  /// in that snapshot are serviced. A sampling counter whose chain cannot be
  /// captured or whose sink has no room is still restarted, with the loss bit
  /// exact in the counter summary; loss of profile data is not foreign machine
  /// evidence and does not by itself keep the interrupt masked.
  ///
  /// User shadow-stack corroboration is deliberately composed through the
  /// router's `serviceOverflowSamplesWithShadow` form when a composition can
  /// prove the interrupted thread's shadow-stack extent. This high-level form
  /// requires only the frame memory authority every architecture sampling
  /// owner already has.
  @_semantics("tarwin.context.any")
  public func serviceExplicitOverflowSamples<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory,
    S: X64PerformanceCounterOverflowSampleSink
  >(
    vector: UInt64,
    evidence: X64PerformanceCounterMachineEvidence,
    ownership: X64CounterOverflowOwnership,
    counterRouter: inout X64PerformanceCounterOverflowRouter,
    hardLockup: X64HardLockupSource?,
    registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M,
    sink: inout S
  ) -> X64SharedPerformanceInterruptResult {
    guard X64PerformanceCounterOverflow.hasExplicitStatus(evidence: evidence)
    else { return .malformedOverflowWord(0) }

    let started = beginService(vector: vector, evidence: evidence, registers: &registers)
    let pending: UInt64
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .deliveryMismatch: return .deliveryMismatch
    case .maskFailed: return .maskFailed
    case .quiescent: return .quiescent
    case .pending(let bits): pending = bits
    }

    guard X64CounterOverflowBits.validWord(pending, evidence: evidence) != nil
    else {
      _ = finishService(reenable: false, registers: &registers)
      return .malformedOverflowWord(pending)
    }

    let lifetimeMask = ownership.hardLockupMask | ownership.instructionMeterMask
    guard lifetimeMask & counterRouter.registeredCounters == 0 else {
      _ = finishService(reenable: false, registers: &registers)
      return .ownershipConflict
    }
    guard ownership.hardLockupMask == 0 || delivery == .nonMaskable else {
      _ = finishService(reenable: false, registers: &registers)
      return .hardLockupDeliveryConflict
    }

    let attribution = X64CounterOverflowAttribution(
      interruptPending: true,
      overflowMask: pending,
      hardLockup: pending & ownership.hardLockupMask != 0,
      profilingMask: pending & ownership.profilingMask,
      instructionMeterMask: pending & ownership.instructionMeterMask,
      foreignMask: pending & ~ownership.ownedMask)

    var hardLockupClaimed: Bool? = nil
    var unattributableHardLockup = false
    if attribution.hardLockup {
      if let hardLockup {
        let claimed = hardLockup.claimDuringSharedOverflowService(&registers)
        hardLockupClaimed = claimed
        unattributableHardLockup = !claimed
      } else {
        hardLockupClaimed = false
        unattributableHardLockup = true
      }
    }

    let counterSummary = counterRouter.serviceOverflowSamples(
      pendingOverflows: attribution.profilingMask,
      registers: &registers,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
    let machineEvidenceBits = attribution.instructionMeterMask | attribution.foreignMask
    let failClosed = machineEvidenceBits != 0
      || counterSummary.unownedOverflowBits != 0
      || counterSummary.foreignSessionBits != 0
      || counterSummary.restartFailedBits != 0
      || unattributableHardLockup
    let reenable = !failClosed
    let completedWrite = finishService(reenable: reenable, registers: &registers)
    let summary = X64SharedPerformanceInterruptServiceSummary(
      pendingBits: pending,
      hardLockupClaimed: hardLockupClaimed,
      counterSummary: counterSummary,
      machineEvidenceBits: machineEvidenceBits,
      unattributableHardLockup: unattributableHardLockup,
      reenableRequested: reenable)
    guard completedWrite else { return .completionFailed(summary) }
    return reenable ? .completed(summary) : .foreignSource(summary)
  }

  /// Fully route one explicit-status overflow generation with frame-pointer
  /// and user-shadow-stack corroboration. The shared-entry ordering is the
  /// same as the frame-only service: mask once, consume exactly the original
  /// bitmap, service watchdog evidence first, restart owned counters, and make
  /// one final reopen decision. Shadow memory authority is separate from frame
  /// memory authority because the two ranges can have different copy-fault
  /// behavior in the interrupted thread.
  @_semantics("tarwin.context.any")
  public func serviceExplicitOverflowSamplesWithShadow<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory,
    C: X64CallChainMemory,
    S: X64PerformanceCounterOverflowSampleSink
  >(
    vector: UInt64,
    evidence: X64PerformanceCounterMachineEvidence,
    ownership: X64CounterOverflowOwnership,
    counterRouter: inout X64PerformanceCounterOverflowRouter,
    hardLockup: X64HardLockupSource?,
    registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M,
    shadowWalker: X64UserShadowChainWalker,
    shadowMemory: inout C,
    sink: inout S
  ) -> X64SharedPerformanceInterruptResult {
    guard X64PerformanceCounterOverflow.hasExplicitStatus(evidence: evidence)
    else { return .malformedOverflowWord(0) }

    let started = beginService(vector: vector, evidence: evidence, registers: &registers)
    let pending: UInt64
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .deliveryMismatch: return .deliveryMismatch
    case .maskFailed: return .maskFailed
    case .quiescent: return .quiescent
    case .pending(let bits): pending = bits
    }

    guard X64CounterOverflowBits.validWord(pending, evidence: evidence) != nil
    else {
      _ = finishService(reenable: false, registers: &registers)
      return .malformedOverflowWord(pending)
    }

    let lifetimeMask = ownership.hardLockupMask | ownership.instructionMeterMask
    guard lifetimeMask & counterRouter.registeredCounters == 0 else {
      _ = finishService(reenable: false, registers: &registers)
      return .ownershipConflict
    }
    guard ownership.hardLockupMask == 0 || delivery == .nonMaskable else {
      _ = finishService(reenable: false, registers: &registers)
      return .hardLockupDeliveryConflict
    }

    let attribution = X64CounterOverflowAttribution(
      interruptPending: true,
      overflowMask: pending,
      hardLockup: pending & ownership.hardLockupMask != 0,
      profilingMask: pending & ownership.profilingMask,
      instructionMeterMask: pending & ownership.instructionMeterMask,
      foreignMask: pending & ~ownership.ownedMask)

    var hardLockupClaimed: Bool? = nil
    var unattributableHardLockup = false
    if attribution.hardLockup {
      if let hardLockup {
        let claimed = hardLockup.claimDuringSharedOverflowService(&registers)
        hardLockupClaimed = claimed
        unattributableHardLockup = !claimed
      } else {
        hardLockupClaimed = false
        unattributableHardLockup = true
      }
    }

    let counterSummary = counterRouter.serviceOverflowSamplesWithShadow(
      pendingOverflows: attribution.profilingMask,
      registers: &registers,
      frame: frame,
      walker: walker,
      memory: &memory,
      shadowWalker: shadowWalker,
      shadowMemory: &shadowMemory,
      sink: &sink)
    let machineEvidenceBits = attribution.instructionMeterMask | attribution.foreignMask
    let failClosed = machineEvidenceBits != 0
      || counterSummary.unownedOverflowBits != 0
      || counterSummary.foreignSessionBits != 0
      || counterSummary.restartFailedBits != 0
      || unattributableHardLockup
    let reenable = !failClosed
    let completedWrite = finishService(reenable: reenable, registers: &registers)
    let summary = X64SharedPerformanceInterruptServiceSummary(
      pendingBits: pending,
      hardLockupClaimed: hardLockupClaimed,
      counterSummary: counterSummary,
      machineEvidenceBits: machineEvidenceBits,
      unattributableHardLockup: unattributableHardLockup,
      reenableRequested: reenable)
    guard completedWrite else { return .completionFailed(summary) }
    return reenable ? .completed(summary) : .foreignSource(summary)
  }

  /// Fully route one legacy-AMD performance interrupt with registered-counter
  /// inference and no call-chain capture. Inference is read once before the
  /// capture-mode decision. If that one snapshot contains a sampling counter,
  /// nothing is consumed and the caller must use a sampling service form; a
  /// later overflow is left for the next generation rather than retrospectively
  /// added to this one.
  @_semantics("tarwin.context.any")
  public func serviceAMDInferredOverflow<R: X64PerformanceRegisters>(
    vector: UInt64,
    evidence: X64PerformanceCounterMachineEvidence,
    ownership: X64CounterOverflowOwnership,
    counterRouter: inout X64PerformanceCounterOverflowRouter,
    hardLockup: X64HardLockupSource?,
    registers: inout R
  ) -> X64SharedPerformanceInterruptResult {
    guard evidence.vendor == .amd, !evidence.amdGlobalRegisters
    else { return .malformedOverflowWord(0) }

    let started = beginService(vector: vector, evidence: evidence, registers: &registers)
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .deliveryMismatch: return .deliveryMismatch
    case .maskFailed: return .maskFailed
    case .quiescent:
      // Legacy AMD begin-service cannot know whether counter evidence exists;
      // its zero word is a routing token rather than architectural quiescence.
      break
    case .pending(_):
      break
    }

    let lifetimeMask = ownership.hardLockupMask | ownership.instructionMeterMask
    guard lifetimeMask & counterRouter.registeredCounters == 0 else {
      _ = finishService(reenable: false, registers: &registers)
      return .ownershipConflict
    }
    guard ownership.hardLockupMask == 0 || delivery == .nonMaskable else {
      _ = finishService(reenable: false, registers: &registers)
      return .hardLockupDeliveryConflict
    }

    let inferred = counterRouter.inferredAMDOverflowBits(&registers)
    let sampleRequired = counterRouter.samplingServiceRequiredBits(
      pendingOverflows: inferred)
    guard sampleRequired == 0 else {
      _ = finishService(reenable: false, registers: &registers)
      return .sampleCaptureRequired(sampleRequired)
    }

    var hardLockupClaimed: Bool? = nil
    var hardLockupBits: UInt64 = 0
    var missingHardLockupOwner = false
    if ownership.hardLockupMask != 0 {
      if let hardLockup {
        let claimed = hardLockup.claimDuringSharedOverflowService(&registers)
        hardLockupClaimed = claimed
        if claimed { hardLockupBits = ownership.hardLockupMask }
      } else {
        hardLockupClaimed = false
        missingHardLockupOwner = true
      }
    }

    let counterSummary = counterRouter.serviceAMDInferredOverflows(
      pendingOverflows: inferred, &registers)
    let pending = hardLockupBits | counterSummary.pendingBits
    let failClosed = pending == 0
      || missingHardLockupOwner
      || counterSummary.unownedOverflowBits != 0
      || counterSummary.foreignSessionBits != 0
      || counterSummary.restartFailedBits != 0
    let reenable = !failClosed
    let completedWrite = finishService(reenable: reenable, registers: &registers)
    let summary = X64SharedPerformanceInterruptServiceSummary(
      pendingBits: pending,
      hardLockupClaimed: hardLockupClaimed,
      counterSummary: counterSummary,
      machineEvidenceBits: 0,
      unattributableHardLockup: missingHardLockupOwner,
      reenableRequested: reenable)
    guard completedWrite else { return .completionFailed(summary) }
    return reenable ? .completed(summary) : .foreignSource(summary)
  }

  /// Fully route one legacy-AMD performance interrupt with registered-counter
  /// inference and frame-chain capture. AMD before PerfMonV2 has no status
  /// bitmap, so the route cannot know whether a foreign counter caused the
  /// interrupt and cannot infer the instruction meter's free-running wrap.
  /// What it can prove exactly is owned evidence: the watchdog claim's own
  /// upper/lower-half test and the signed-load invariant of every registered
  /// profiling counter. If neither produces evidence the source is spurious
  /// or foreign and the entry remains masked.
  ///
  /// The watchdog claim is speculative here by architectural necessity. A
  /// false `hardLockupClaimed` therefore means either "not the watchdog's
  /// overflow" or failed watchdog ownership; when profiling evidence exists
  /// the former is the normal case. A missing watchdog object while ownership
  /// reserves a watchdog counter is still composition corruption and fails
  /// closed.
  @_semantics("tarwin.context.any")
  public func serviceAMDInferredOverflowSamples<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory,
    S: X64PerformanceCounterOverflowSampleSink
  >(
    vector: UInt64,
    evidence: X64PerformanceCounterMachineEvidence,
    ownership: X64CounterOverflowOwnership,
    counterRouter: inout X64PerformanceCounterOverflowRouter,
    hardLockup: X64HardLockupSource?,
    registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M,
    sink: inout S
  ) -> X64SharedPerformanceInterruptResult {
    guard evidence.vendor == .amd, !evidence.amdGlobalRegisters
    else { return .malformedOverflowWord(0) }

    let started = beginService(vector: vector, evidence: evidence, registers: &registers)
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .deliveryMismatch: return .deliveryMismatch
    case .maskFailed: return .maskFailed
    case .quiescent:
      // Legacy AMD begin-service cannot know whether counter evidence exists;
      // its zero word is a routing token rather than architectural quiescence.
      break
    case .pending(_):
      break
    }

    let lifetimeMask = ownership.hardLockupMask | ownership.instructionMeterMask
    guard lifetimeMask & counterRouter.registeredCounters == 0 else {
      _ = finishService(reenable: false, registers: &registers)
      return .ownershipConflict
    }
    guard ownership.hardLockupMask == 0 || delivery == .nonMaskable else {
      _ = finishService(reenable: false, registers: &registers)
      return .hardLockupDeliveryConflict
    }

    var hardLockupClaimed: Bool? = nil
    var hardLockupBits: UInt64 = 0
    var missingHardLockupOwner = false
    if ownership.hardLockupMask != 0 {
      if let hardLockup {
        let claimed = hardLockup.claimDuringSharedOverflowService(&registers)
        hardLockupClaimed = claimed
        if claimed { hardLockupBits = ownership.hardLockupMask }
      } else {
        hardLockupClaimed = false
        missingHardLockupOwner = true
      }
    }

    let counterSummary = counterRouter.serviceAMDInferredOverflowSamples(
      &registers,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
    let pending = hardLockupBits | counterSummary.pendingBits
    let failClosed = pending == 0
      || missingHardLockupOwner
      || counterSummary.unownedOverflowBits != 0
      || counterSummary.foreignSessionBits != 0
      || counterSummary.restartFailedBits != 0
    let reenable = !failClosed
    let completedWrite = finishService(reenable: reenable, registers: &registers)
    let summary = X64SharedPerformanceInterruptServiceSummary(
      pendingBits: pending,
      hardLockupClaimed: hardLockupClaimed,
      counterSummary: counterSummary,
      machineEvidenceBits: 0,
      unattributableHardLockup: missingHardLockupOwner,
      reenableRequested: reenable)
    guard completedWrite else { return .completionFailed(summary) }
    return reenable ? .completed(summary) : .foreignSource(summary)
  }

  /// Fully route one legacy-AMD performance interrupt with registered-counter
  /// inference and both frame-pointer and user-shadow-stack capture. The one
  /// inference snapshot is constructed before either memory authority is
  /// touched; shadow evidence then corroborates the same interrupted thread
  /// rather than a later counter generation.
  @_semantics("tarwin.context.any")
  public func serviceAMDInferredOverflowSamplesWithShadow<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory,
    C: X64CallChainMemory,
    S: X64PerformanceCounterOverflowSampleSink
  >(
    vector: UInt64,
    evidence: X64PerformanceCounterMachineEvidence,
    ownership: X64CounterOverflowOwnership,
    counterRouter: inout X64PerformanceCounterOverflowRouter,
    hardLockup: X64HardLockupSource?,
    registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M,
    shadowWalker: X64UserShadowChainWalker,
    shadowMemory: inout C,
    sink: inout S
  ) -> X64SharedPerformanceInterruptResult {
    guard evidence.vendor == .amd, !evidence.amdGlobalRegisters
    else { return .malformedOverflowWord(0) }

    let started = beginService(vector: vector, evidence: evidence, registers: &registers)
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .deliveryMismatch: return .deliveryMismatch
    case .maskFailed: return .maskFailed
    case .quiescent:
      // Legacy AMD begin-service cannot know whether counter evidence exists;
      // its zero word is a routing token rather than architectural quiescence.
      break
    case .pending(_):
      break
    }

    let lifetimeMask = ownership.hardLockupMask | ownership.instructionMeterMask
    guard lifetimeMask & counterRouter.registeredCounters == 0 else {
      _ = finishService(reenable: false, registers: &registers)
      return .ownershipConflict
    }
    guard ownership.hardLockupMask == 0 || delivery == .nonMaskable else {
      _ = finishService(reenable: false, registers: &registers)
      return .hardLockupDeliveryConflict
    }

    var hardLockupClaimed: Bool? = nil
    var hardLockupBits: UInt64 = 0
    var missingHardLockupOwner = false
    if ownership.hardLockupMask != 0 {
      if let hardLockup {
        let claimed = hardLockup.claimDuringSharedOverflowService(&registers)
        hardLockupClaimed = claimed
        if claimed { hardLockupBits = ownership.hardLockupMask }
      } else {
        hardLockupClaimed = false
        missingHardLockupOwner = true
      }
    }

    let counterSummary = counterRouter.serviceAMDInferredOverflowSamplesWithShadow(
      &registers,
      frame: frame,
      walker: walker,
      memory: &memory,
      shadowWalker: shadowWalker,
      shadowMemory: &shadowMemory,
      sink: &sink)
    let pending = hardLockupBits | counterSummary.pendingBits
    let failClosed = pending == 0
      || missingHardLockupOwner
      || counterSummary.unownedOverflowBits != 0
      || counterSummary.foreignSessionBits != 0
      || counterSummary.restartFailedBits != 0
    let reenable = !failClosed
    let completedWrite = finishService(reenable: reenable, registers: &registers)
    let summary = X64SharedPerformanceInterruptServiceSummary(
      pendingBits: pending,
      hardLockupClaimed: hardLockupClaimed,
      counterSummary: counterSummary,
      machineEvidenceBits: 0,
      unattributableHardLockup: missingHardLockupOwner,
      reenableRequested: reenable)
    guard completedWrite else { return .completionFailed(summary) }
    return reenable ? .completed(summary) : .foreignSource(summary)
  }
}

/// Exact accounting of one shared performance-overflow service. Bits are
/// architectural slots, not compacted ordinals. `unownedOverflowBits` were
/// pending without a registered session; `foreignSessionBits` had a
/// registration but failed exact counter ownership. Both are foreign evidence,
/// but the latter is corruption or teardown evidence.
public struct X64PerformanceCounterOverflowServiceSummary: Equatable, Sendable {
  public private(set) var pendingBits: UInt64 = 0
  public private(set) var unownedOverflowBits: UInt64 = 0
  public private(set) var foreignSessionBits: UInt64 = 0
  public private(set) var restartedBits: UInt64 = 0
  public private(set) var restartFailedBits: UInt64 = 0
  /// Samples whose evidence was produced and accepted by the composition sink.
  public private(set) var acceptedSampleBits: UInt64 = 0
  /// Samples whose counter ownership was proved but whose bounded evidence
  /// could not be captured or whose sink had no room.
  public private(set) var lostSampleBits: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  mutating func begin(pending: UInt64, unowned: UInt64) {
    pendingBits = pending
    unownedOverflowBits = unowned
  }

  @_semantics("tarwin.context.any")
  mutating func markUnowned(_ bit: UInt64) { unownedOverflowBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markRestarted(_ bit: UInt64) { restartedBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markRestartFailed(_ bit: UInt64) { restartFailedBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markForeign(_ bit: UInt64) { foreignSessionBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markAcceptedSample(_ bit: UInt64) { acceptedSampleBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markLostSample(_ bit: UInt64) { lostSampleBits |= bit }

  /// Whether the whole pending bitmap was attributed to registered sessions.
  /// This does not mean every attribution restarted successfully.
  @_semantics("tarwin.context.any")
  public var noUnownedOverflow: Bool { unownedOverflowBits == 0 }
}

/// Removal evidence for one registered counter. A running session cannot be
/// removed because dropping the value would leave hardware counting under no
/// owner.
public enum X64PerformanceCounterRouterRemoval: Equatable, Sendable {
  case removed(X64PerformanceCounterSession)
  case absent
  case running
}

/// A bounded consumer of sample evidence produced in interrupt context. The
/// implementation normally writes into the performance session's fixed ring
/// or frozen interrupt-time slot. Returning false is explicit loss evidence;
/// it must never block, allocate or fault.
public protocol X64PerformanceCounterOverflowSampleSink {
  @_semantics("tarwin.context.any")
  mutating func consumeOverflowSample(_ sample: X64PerformanceSampleEvidence) -> Bool
}

/// Fixed-capacity overflow router for one x64 CPU. The architectural namespace
/// is exactly thirty-five Tarwin slots, so every operation has a fixed upper
/// bound independent of the number of performance sessions in the system.
/// Sparse slots are preserved; compaction would make overflow bits refer to
/// different counters.
public struct X64PerformanceCounterOverflowRouter: Sendable {
  public static let maximumCounters = X64CounterOverflowBits.slotCount

  private var sessions = InlineArray<35, X64PerformanceCounterSession?>(
    repeating: X64PerformanceCounterSession?.none)
  /// Architectural registration bits in the Tarwin slot namespace.
  public private(set) var registeredCounters: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  private func bit(for slot: UInt8) -> UInt64? {
    X64CounterOverflowBits.bit(ofSlot: slot)
  }

  /// Whether a slot currently has a CPU-local overflow registration.
  @_semantics("tarwin.context.any")
  public func contains(slot: UInt8) -> Bool {
    guard let bit = bit(for: slot) else { return false }
    return registeredCounters & bit != 0
  }

  /// A copy of one registered session for read-only composition decisions.
  /// Mutating the copy cannot program hardware; use the router's CPU-local
  /// methods for arm, read, stop and teardown.
  @_semantics("tarwin.context.any")
  public func session(slot: UInt8) -> X64PerformanceCounterSession? {
    guard slot < Self.maximumCounters, contains(slot: slot) else { return nil }
    return sessions[Int(slot)]
  }

  /// Register one not-yet-armed session whose counter produces owned overflow
  /// evidence. Sampling sessions always qualify; a narrow free-running
  /// counting session also qualifies because its half-modulus overflows fold
  /// the exact total. A sixty-four-bit counting session has no overflow owner
  /// and is refused. Installing transfers CPU-local mutation authority to the
  /// router. Duplicate, running or out-of-range registration is false and
  /// leaves every existing registration intact.
  @_semantics("tarwin.context.any")
  public mutating func install(_ session: X64PerformanceCounterSession) -> Bool {
    guard session.usesOverflowService,
      !session.running,
      let bit = bit(for: session.shape.slot),
      registeredCounters & bit == 0
    else { return false }
    sessions[Int(session.shape.slot)] = session
    registeredCounters |= bit
    return true
  }

  /// Arm one registered counter on this CPU. The session copy is mutated only
  /// inside the router, including cleanup state produced by a failed arm.
  @_semantics("tarwin.context.any")
  public mutating func arm<R: X64PerformanceRegisters>(
    slot: UInt8,
    registers: inout R
  ) -> Bool {
    guard slot < Self.maximumCounters,
      contains(slot: slot),
      var session = sessions[Int(slot)]
    else { return false }
    let armed = session.arm(&registers)
    sessions[Int(slot)] = session
    return armed
  }

  /// Read and widen one registered counter through its owning session.
  @_semantics("tarwin.context.any")
  public mutating func read<R: X64PerformanceRegisters>(
    slot: UInt8,
    registers: inout R
  ) -> UInt64? {
    guard slot < Self.maximumCounters,
      contains(slot: slot),
      var session = sessions[Int(slot)]
    else { return nil }
    let value = session.read(&registers)
    sessions[Int(slot)] = session
    return value
  }

  /// Stop one registered counter without discarding its registration.
  @_semantics("tarwin.context.any")
  public mutating func stop<R: X64PerformanceRegisters>(
    slot: UInt8,
    registers: inout R
  ) -> (verifiedTotal: UInt64?, rawCounter: UInt64)? {
    guard slot < Self.maximumCounters,
      contains(slot: slot),
      var session = sessions[Int(slot)]
    else { return nil }
    let stopped = session.stop(&registers)
    sessions[Int(slot)] = session
    return stopped
  }

  /// Remove one stopped registration. A running session is exact refusal
  /// evidence because removal would leave its counter and interrupt enabled
  /// without an owner.
  @_semantics("tarwin.context.any")
  public mutating func removeStopped(slot: UInt8) -> X64PerformanceCounterRouterRemoval {
    guard let bit = bit(for: slot), registeredCounters & bit != 0,
      let session = sessions[Int(slot)]
    else { return .absent }
    guard !session.running else { return .running }
    sessions[Int(slot)] = nil
    registeredCounters &= ~bit
    return .removed(session)
  }

  /// Bits in `pendingOverflows` whose registered sessions are sampling-mode
  /// counters. The no-capture shared service uses this as a refusal proof:
  /// restarting such a counter without even attempting call-chain capture
  /// would silently destroy profiling evidence. Counting-mode checkpoint
  /// overflows do not appear here because folding their total is complete
  /// service.
  @_semantics("tarwin.context.any")
  public func samplingServiceRequiredBits(pendingOverflows: UInt64) -> UInt64 {
    var required: UInt64 = 0
    var scan = pendingOverflows & registeredCounters & X64CounterOverflowBits.namespaceMask
    while scan != 0 {
      let slot = UInt8(scan.trailingZeroBitCount)
      let bit = UInt64(1) << slot
      scan &= scan - 1
      if sessions[Int(slot)]?.mode.samplePeriod != nil { required |= bit }
    }
    return required
  }

  /// Service exactly one already-sampled architectural overflow bitmap
  /// without capturing call chains. Bits outside the x64 namespace are not
  /// consumed here. Bits that arrive during service remain later hardware
  /// evidence rather than being folded retrospectively into this generation.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflows<R: X64PerformanceRegisters>(
    pendingOverflows: UInt64,
    registers: inout R
  ) -> X64PerformanceCounterOverflowServiceSummary {
    var summary = X64PerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & X64CounterOverflowBits.namespaceMask
    summary.begin(pending: pending, unowned: pending & ~registeredCounters)
    var owned = pending & registeredCounters
    while owned != 0 {
      let slot = UInt8(owned.trailingZeroBitCount)
      let bit = UInt64(1) << slot
      owned &= owned - 1
      guard var session = sessions[Int(slot)] else {
        summary.markUnowned(bit)
        continue
      }
      switch session.serviceOverflow(pendingOverflows: pending, registers: &registers) {
      case .restarted:
        summary.markRestarted(bit)
      case .restartFailed:
        summary.markRestartFailed(bit)
      case .foreign:
        summary.markForeign(bit)
      }
      sessions[Int(slot)] = session
    }
    return summary
  }

  /// Infer overflow for registered legacy-AMD counters. AMD before PerfMonV2
  /// has no architectural status bitmap, but every session armed through this
  /// implementation starts in the upper half of its counter width. A lower-
  /// half reading is exact overflow evidence for those registered counters.
  /// Foreign counters are deliberately not inferred: a foreign counter may
  /// legitimately be zero or count upward and therefore has no signed-load
  /// invariant. The returned bitmap is suitable for `serviceOverflows` only
  /// in the sense that ownership is still proved per registered counter; its
  /// pending bits were constructed rather than read from hardware.
  @_semantics("tarwin.context.any")
  func inferredAMDOverflowBits<R: X64PerformanceRegisters>(
    _ registers: inout R
  ) -> UInt64 {
    var inferred: UInt64 = 0
    var scan = registeredCounters
    while scan != 0 {
      let slot = UInt8(scan.trailingZeroBitCount)
      scan &= scan - 1
      guard let session = sessions[Int(slot)],
        session.shape.evidence.vendor == .amd,
        !session.shape.evidence.amdGlobalRegisters,
        session.running, session.usesOverflowService
      else { continue }
      // Arming loads a negative value, so a live unoverflowed counter has the
      // top implemented bit set. This read is evidence construction only; the
      // subsequent service call repeats exact control ownership verification.
      let raw = registers.readMSR(session.shape.counterMSR) & session.shape.mask
      if raw & (UInt64(1) << UInt64(session.width - 1)) == 0 {
        inferred |= UInt64(1) << slot
      }
    }
    return inferred
  }

  /// Infer and service overflow for registered legacy-AMD counters without
  /// call-chain capture. Foreign counters are deliberately absent from the
  /// constructed bitmap because they have no signed-load invariant.
  @_semantics("tarwin.context.any")
  public mutating func serviceAMDInferredOverflows<R: X64PerformanceRegisters>(
    _ registers: inout R
  ) -> X64PerformanceCounterOverflowServiceSummary {
    let inferred = inferredAMDOverflowBits(&registers)
    return serviceAMDInferredOverflows(pendingOverflows: inferred, &registers)
  }

  /// Service one already-constructed legacy-AMD inference snapshot. Keeping
  /// the snapshot inside the router lets the shared interrupt route prove
  /// that no sampling counter is present before choosing the no-capture form,
  /// without a second read racing a counter that continues to run.
  @_semantics("tarwin.context.any")
  mutating func serviceAMDInferredOverflows<R: X64PerformanceRegisters>(
    pendingOverflows inferred: UInt64,
    _ registers: inout R
  ) -> X64PerformanceCounterOverflowServiceSummary {
    var summary = X64PerformanceCounterOverflowServiceSummary()
    summary.begin(pending: inferred, unowned: 0)
    var owned = inferred
    while owned != 0 {
      let slot = UInt8(owned.trailingZeroBitCount)
      let bit = UInt64(1) << slot
      owned &= owned - 1
      guard var session = sessions[Int(slot)] else { continue }
      switch session.serviceAMDInferredOverflow(&registers) {
      case .restarted:
        summary.markRestarted(bit)
      case .restartFailed:
        summary.markRestartFailed(bit)
      case .foreign:
        summary.markForeign(bit)
      }
      sessions[Int(slot)] = session
    }
    return summary
  }

  /// Infer legacy-AMD overflow bits for registered counters and capture
  /// bounded frame-pointer evidence in the same ownership pass. The bitmap
  /// handed to each session is the one constructed inference snapshot, not a
  /// pretend architectural status register; exact control ownership is still
  /// proved before memory is touched.
  @_semantics("tarwin.context.any")
  public mutating func serviceAMDInferredOverflowSamples<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory,
    S: X64PerformanceCounterOverflowSampleSink
  >(
    _ registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M,
    sink: inout S
  ) -> X64PerformanceCounterOverflowServiceSummary {
    let inferred = inferredAMDOverflowBits(&registers)
    return serviceOverflowSamples(
      pendingOverflows: inferred,
      registers: &registers,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
  }

  /// Infer legacy-AMD overflow bits and capture both frame-pointer and
  /// user-shadow-stack evidence in one ownership pass. Inference happens
  /// before either memory authority is used; foreign counters remain absent
  /// because they have no signed-load invariant.
  @_semantics("tarwin.context.any")
  public mutating func serviceAMDInferredOverflowSamplesWithShadow<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory,
    C: X64CallChainMemory,
    S: X64PerformanceCounterOverflowSampleSink
  >(
    _ registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M,
    shadowWalker: X64UserShadowChainWalker,
    shadowMemory: inout C,
    sink: inout S
  ) -> X64PerformanceCounterOverflowServiceSummary {
    let inferred = inferredAMDOverflowBits(&registers)
    return serviceOverflowSamplesWithShadow(
      pendingOverflows: inferred,
      registers: &registers,
      frame: frame,
      walker: walker,
      memory: &memory,
      shadowWalker: shadowWalker,
      shadowMemory: &shadowMemory,
      sink: &sink)
  }

  /// Service one already-sampled bitmap and capture bounded frame-pointer
  /// chains for every counter whose ownership claim succeeds. Sink refusal is
  /// carried as loss evidence in the summary; the router does not allocate a
  /// variable-size batch on the interrupt stack.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamples<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory,
    S: X64PerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M,
    sink: inout S
  ) -> X64PerformanceCounterOverflowServiceSummary {
    var summary = X64PerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & X64CounterOverflowBits.namespaceMask
    summary.begin(pending: pending, unowned: pending & ~registeredCounters)
    var owned = pending & registeredCounters
    while owned != 0 {
      let slot = UInt8(owned.trailingZeroBitCount)
      let bit = UInt64(1) << slot
      owned &= owned - 1
      guard var session = sessions[Int(slot)] else {
        summary.markUnowned(bit)
        continue
      }
      let serviced = session.serviceOverflowSample(
        pendingOverflows: pending,
        registers: &registers,
        frame: frame,
        walker: walker,
        memory: &memory)
      switch serviced.claim {
      case .restarted:
        summary.markRestarted(bit)
        if session.mode.samplePeriod == nil {
          // A narrow counting overflow folds the total; it is not sample loss.
        } else if let sample = serviced.sample, sink.consumeOverflowSample(sample) {
          summary.markAcceptedSample(bit)
        } else {
          summary.markLostSample(bit)
        }
      case .restartFailed:
        summary.markRestartFailed(bit)
      case .foreign:
        summary.markForeign(bit)
      }
      sessions[Int(slot)] = session
    }
    return summary
  }

  /// Service one bitmap with frame-pointer and user-shadow-stack capture.
  /// Counter ownership is proved before either memory authority is touched;
  /// kernel frames simply have no user-shadow corroboration.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamplesWithShadow<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory,
    C: X64CallChainMemory,
    S: X64PerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M,
    shadowWalker: X64UserShadowChainWalker,
    shadowMemory: inout C,
    sink: inout S
  ) -> X64PerformanceCounterOverflowServiceSummary {
    var summary = X64PerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & X64CounterOverflowBits.namespaceMask
    summary.begin(pending: pending, unowned: pending & ~registeredCounters)
    var owned = pending & registeredCounters
    while owned != 0 {
      let slot = UInt8(owned.trailingZeroBitCount)
      let bit = UInt64(1) << slot
      owned &= owned - 1
      guard var session = sessions[Int(slot)] else {
        summary.markUnowned(bit)
        continue
      }
      let serviced = session.serviceOverflowSampleWithShadow(
        pendingOverflows: pending,
        registers: &registers,
        frame: frame,
        walker: walker,
        memory: &memory,
        shadowWalker: shadowWalker,
        shadowMemory: &shadowMemory)
      switch serviced.claim {
      case .restarted:
        summary.markRestarted(bit)
        if session.mode.samplePeriod == nil {
          // A narrow counting overflow folds the total; it is not sample loss.
        } else if let sample = serviced.sample, sink.consumeOverflowSample(sample) {
          summary.markAcceptedSample(bit)
        } else {
          summary.markLostSample(bit)
        }
      case .restartFailed:
        summary.markRestartFailed(bit)
      case .foreign:
        summary.markForeign(bit)
      }
      sessions[Int(slot)] = session
    }
    return summary
  }
}
