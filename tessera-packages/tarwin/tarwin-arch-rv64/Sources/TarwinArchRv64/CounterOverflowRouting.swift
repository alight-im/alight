/// Shared local-counter-overflow routing for rv64 performance counters.
///
/// Sscofpmf gives every programmable hpmcounter one bit in `scountovf`, but
/// gives the hart only one local-counter-overflow interrupt pending bit in
/// `sip`. Tarwin has at least three independent counter owners on a hart: the
/// hard-lockup heartbeat, the native-probe instruction meter and profiling
/// sessions. The architecture therefore owns a fixed, allocation-free
/// ownership word and the exact attribution rules. Without them one owner can
/// consume another owner's overflow, or clearing the shared pending bit can
/// silently erase a profiling sample that arrived in the same interrupt.
///
/// This file deliberately does not program counters and does not know
/// tarwin-trace's profiling slot numbers. It answers the architecture facts:
/// which hpmcounter bits are well-formed evidence, which owner each bit has
/// on this hart, which overflow bits a profiling drain may consume, and which
/// bits are foreign machine evidence. Counter restart, session demultiplexing
/// and diagnostic policy remain composition responsibilities.
public enum Rv64CounterOverflowBits {
  /// Bits that can architecturally name hpmcounter3...31 in `scountovf`.
  /// Bits 0...2 are not programmable-counter overflow evidence and bits
  /// above 31 cannot exist in the 32-bit register; either kind of noise is
  /// malformed machine evidence rather than a counter to be masked away.
  public static let validHpmMask: UInt32 = 0xffff_fff8

  /// The overflow bit of hpmcounter`index`, or nil outside the architectural
  /// programmable-counter namespace. The fixed `cycle`, `time` and `instret`
  /// counters have no Sscofpmf overflow bit usable by Tarwin.
  @_semantics("tarwin.context.any")
  public static func bit(ofHpm index: UInt8) -> UInt32? {
    guard index >= 3, index <= 31 else { return nil }
    return UInt32(1) << index
  }

  /// Whether a raw `scountovf` read is exactly well-formed on rv64. The
  /// register is 32 bits wide and only hpmcounter bits 3...31 are meaningful
  /// to this kernel. A read with any other bit is not normalized because a
  /// noncompliant hart or firmware may also be misreporting the low bits.
  @_semantics("tarwin.context.any")
  public static func validWord(_ raw: UInt64) -> UInt32? {
    guard raw & ~UInt64(validHpmMask) == 0 else { return nil }
    return UInt32(raw)
  }

  /// Decode a hpm index from one single-bit mask. Nil means zero or multiple
  /// bits, because those are not one counter's identity.
  @_semantics("tarwin.context.any")
  public static func hpmIndex(ofSingleBit bit: UInt32) -> UInt8? {
    guard bit != 0, bit & (bit - 1) == 0, bit & validHpmMask == bit else { return nil }
    return UInt8(bit.trailingZeroBitCount)
  }
}

/// Which kernel owner a hpmcounter has for counter-overflow routing.
/// Ownership is architectural attribution only; the storage and lifetime of
/// the owner's object remain in the composition that reserved the counter.
public enum Rv64CounterOverflowOwner: UInt8, Equatable, Sendable {
  /// No kernel owner has reserved the counter. Its overflow is foreign
  /// evidence: perhaps firmware left it running, perhaps a composition bug
  /// failed to reserve it, but never a profiling sample by default.
  case unowned = 0
  /// The hard-lockup heartbeat owns the counter for the life of the kernel.
  case hardLockup = 1
  /// The native-probe instruction meter owns the counter. It free-runs and
  /// does not request overflow interrupts, so an interrupt bit for it is
  /// machine-evidence trouble rather than profiling input.
  case instructionMeter = 2
  /// A profiling counter owned by the performance-session composition.
  case profiling = 3
}

/// Per-hart ownership of hpmcounter overflow bits.
///
/// The value is three disjoint masks, so publication and routing are a few
/// integer operations and never allocate. Hard-lockup and instruction-meter
/// ownership are lifetime reservations: each may be installed at most once
/// and cannot be released through this type, because lending those counters
/// to profiling would invalidate the watchdog or probe-cost evidence they
/// exist to preserve. Profiling ownership is dynamic because sessions claim
/// and release counters as the counter composition schedules them.
@safe public struct Rv64CounterOverflowOwnership: Equatable, Sendable {
  public private(set) var hardLockupMask: UInt32 = 0
  public private(set) var instructionMeterMask: UInt32 = 0
  public private(set) var profilingMask: UInt32 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  /// Construct a complete boot-time ownership set. Overlap, bits below
  /// hpmcounter3 or more than one lifetime owner of either kind are refused
  /// rather than normalized.
  @_semantics("tarwin.context.any")
  public init?(
    hardLockupHpm: UInt8? = nil,
    instructionMeterHpm: UInt8? = nil,
    profilingMask: UInt32 = 0
  ) {
    self.init()
    if let hardLockupHpm {
      guard reserveHardLockup(hardLockupHpm) else { return nil }
    }
    if let instructionMeterHpm {
      guard reserveInstructionMeter(instructionMeterHpm) else { return nil }
    }
    guard profilingMask & ~Rv64CounterOverflowBits.validHpmMask == 0,
      profilingMask & (hardLockupMask | instructionMeterMask) == 0
    else { return nil }
    self.profilingMask = profilingMask
  }

  /// Every hpmcounter overflow bit this hart has explicitly assigned.
  @_semantics("tarwin.context.any")
  public var ownedMask: UInt32 {
    hardLockupMask | instructionMeterMask | profilingMask
  }

  /// The owner of one architectural hpmcounter. Counters outside 3...31
  /// produce nil rather than `.unowned`, because they cannot be overflow
  /// counters at all.
  @_semantics("tarwin.context.any")
  public func owner(ofHpm index: UInt8) -> Rv64CounterOverflowOwner? {
    guard let bit = Rv64CounterOverflowBits.bit(ofHpm: index) else { return nil }
    if hardLockupMask & bit != 0 { return .hardLockup }
    if instructionMeterMask & bit != 0 { return .instructionMeter }
    if profilingMask & bit != 0 { return .profiling }
    return .unowned
  }

  /// Reserve the hard-lockup heartbeat counter. The reservation succeeds
  /// once, on an unowned programmable hpmcounter, and is permanent. This
  /// permanence is deliberate: the watchdog's overflow identity must be
  /// stable before any profiling session is admitted.
  @_semantics("tarwin.context.any")
  public mutating func reserveHardLockup(_ index: UInt8) -> Bool {
    guard hardLockupMask == 0,
      let bit = Rv64CounterOverflowBits.bit(ofHpm: index),
      ownedMask & bit == 0
    else { return false }
    hardLockupMask = bit
    return true
  }

  /// Reserve the native-probe instruction-meter counter. Like the watchdog
  /// reservation this is permanent and singular. The meter is not a profiling
  /// consumer merely because both use hpmcounters: its cost arithmetic owns
  /// wrapping, and its overflow bit must never be sold as a session sample.
  @_semantics("tarwin.context.any")
  public mutating func reserveInstructionMeter(_ index: UInt8) -> Bool {
    guard instructionMeterMask == 0,
      let bit = Rv64CounterOverflowBits.bit(ofHpm: index),
      ownedMask & bit == 0
    else { return false }
    instructionMeterMask = bit
    return true
  }

  /// Add one profiling counter to the per-hart overflow owner set. False is
  /// refusal: the index is outside hpmcounter3...31 or the counter already
  /// has an owner. The counter composition additionally owns event selection
  /// and slot allocation; this bit only prevents ambiguous interrupt routing.
  @_semantics("tarwin.context.any")
  public mutating func acquireProfiling(_ index: UInt8) -> Bool {
    guard let bit = Rv64CounterOverflowBits.bit(ofHpm: index), ownedMask & bit == 0
    else { return false }
    profilingMask |= bit
    return true
  }

  /// Remove one profiling counter after its final overflow state has been
  /// drained. Only a currently profiling-owned counter can be released;
  /// silently clearing watchdog or meter ownership is impossible by design.
  @_semantics("tarwin.context.any")
  public mutating func releaseProfiling(_ index: UInt8) -> Bool {
    guard let bit = Rv64CounterOverflowBits.bit(ofHpm: index), profilingMask & bit != 0
    else { return false }
    profilingMask &= ~bit
    return true
  }
}

/// A bounded forward iterator over the set hpmcounter bits in an overflow
/// mask. Iteration cost is proportional to the number of overflowed counters,
/// not to the whole 29-counter namespace: each step removes the lowest set
/// bit. This is the shape a profiling drain needs because the hot interrupt
/// path must stay flat as sessions and counters scale.
@safe public struct Rv64CounterOverflowMaskIterator: Equatable, Sendable {
  private var remaining: UInt32

  @_semantics("tarwin.context.any")
  public init(mask: UInt32) {
    remaining = mask & Rv64CounterOverflowBits.validHpmMask
  }

  /// The next hpmcounter number in ascending order, or nil at the end. Bits
  /// outside the valid hpm mask were removed at initialization and therefore
  /// cannot be mistaken for counters during a drain.
  @_semantics("tarwin.context.any")
  public mutating func next() -> UInt8? {
    guard remaining != 0 else { return nil }
    let index = UInt8(remaining.trailingZeroBitCount)
    remaining &= remaining - 1
    return index
  }

  /// Bits not yet yielded. Exposing the remainder lets a composition prove
  /// that a drain consumed every counter it claimed before acknowledging the
  /// shared interrupt.
  @_semantics("tarwin.context.any")
  public var remainingMask: UInt32 { remaining }
}

/// How one valid `scountovf` snapshot is attributed under the ownership of
/// the interrupted hart. The masks are disjoint by construction. `foreign`
/// means architecturally valid hpmcounter overflow evidence with no kernel
/// owner; it is not folded into profiling merely because profiling is the
/// most common counter user.
public struct Rv64CounterOverflowAttribution: Equatable, Sendable {
  /// Whether `sip.LCOFIP` was pending in the interrupt evidence supplied to
  /// the classifier. Sticky `scountovf` bits can outlive one acknowledge, so
  /// a composition must capture this snapshot before asking the hard-lockup
  /// source to clear the shared pending bit.
  public let interruptPending: Bool
  /// All well-formed overflowed hpmcounter bits in the snapshot.
  public let overflowMask: UInt32
  /// Whether the hard-lockup counter is among them.
  public let hardLockup: Bool
  /// Overflow bits owned by profiling sessions.
  public let profilingMask: UInt32
  /// Overflow bits owned by the free-running instruction meter. These are
  /// not samples; normally they indicate that firmware enabled overflow
  /// interrupt behavior the meter never requested or that ownership was
  /// programmed incorrectly.
  public let instructionMeterMask: UInt32
  /// Overflow bits with no kernel owner. Foreign evidence is diagnosed by
  /// composition, never consumed as a profiling sample.
  public let foreignMask: UInt32

  /// A pending interrupt whose valid snapshot contains no hpmcounter bit.
  /// It may be a spurious interrupt or evidence lost by another owner's
  /// incorrect early acknowledge; either way there is nothing a profiling
  /// drain may consume.
  @_semantics("tarwin.context.any")
  public var spurious: Bool { interruptPending && overflowMask == 0 }

  /// Whether profiling must run in this interrupt even when the watchdog
  /// also fired. This is the central shared-bit rule: the heartbeat owner
  /// must never hide these bits from the performance-session owner.
  @_semantics("tarwin.context.any")
  public var profilingDrainRequired: Bool { profilingMask != 0 }

  /// Whether valid overflow evidence exists that neither the watchdog nor a
  /// profiling session may consume as its own.
  @_semantics("tarwin.context.any")
  public var machineEvidenceRequiresDiagnosis: Bool {
    instructionMeterMask != 0 || foreignMask != 0
  }
}

/// The architectural routing decision for one local-counter-overflow trap.
/// This type does not perform the writes themselves because the watchdog,
/// profiling unit and machine registers have different owners. It fixes the
/// ordering and the data each owner is allowed to consume.
public enum Rv64CounterOverflowRoute: Equatable, Sendable {
  /// `scountovf` carried bits the architecture does not permit. Nothing is
  /// consumed and the shared pending bit is not cleared: malformed hardware
  /// evidence must remain visible to the machine-failure path.
  case malformedOverflowWord(UInt64)
  /// `sip.LCOFIP` was not pending. The associated attribution still carries
  /// the well-formed sticky bits, which is useful after a deliberate claim,
  /// but no new interrupt route exists.
  case quiescent(Rv64CounterOverflowAttribution)
  /// The interrupt was pending but there were no well-formed counter bits.
  /// No owner may invent work. Composition decides whether repeated spurious
  /// interrupts are machine-failure evidence.
  case spurious
  /// The watchdog counter overflowed. The composition invokes the hard-
  /// lockup source's claim first, with this snapshot retained; if
  /// `attribution.profilingMask` is nonzero it then drains exactly those
  /// profiling counters in the same interrupt invocation.
  case hardLockupFirst(Rv64CounterOverflowAttribution)
  /// No watchdog bit is present and at least one profiling counter is. The
  /// performance-session owner drains exactly the attribution mask and is
  /// responsible for the one shared pending-bit acknowledge after stopping
  /// the overflowing counters and before restarting them.
  case profiling(Rv64CounterOverflowAttribution)
  /// Pending overflow evidence exists only in instruction-meter or foreign
  /// bits. This is not profiling work. Leaving it unacknowledged is the
  /// fail-closed default until composition diagnoses and explicitly repairs
  /// the machine state.
  case machineFault(Rv64CounterOverflowAttribution)
}

/// Attribute one local-counter-overflow interrupt.
///
/// `interruptPendingWord` is the hart's raw `sip` value and
/// `counterOverflowWord` its raw `scountovf` value. The caller reads both
/// once before invoking any owner. That ordering is necessary because the
/// watchdog claim intentionally clears the single shared `sip` bit as part
/// of its restart sequence; a classification made afterwards would see
/// `.quiescent` and could drop simultaneous profiling evidence.
///
/// `sip` is not reserved-bit validated here: it carries unrelated interrupt
/// state owned by timer, software, external and future interrupt sources.
/// Only bit 13 is input to this router. `scountovf`, by contrast, is exact
/// counter evidence and malformed when it contains anything outside the
/// hpmcounter3...31 field.
@_semantics("tarwin.context.any")
public func rv64CounterOverflowRoute(
  interruptPendingWord: UInt64,
  counterOverflowWord: UInt64,
  ownership: Rv64CounterOverflowOwnership
) -> Rv64CounterOverflowRoute {
  guard let overflowMask = Rv64CounterOverflowBits.validWord(counterOverflowWord)
  else { return .malformedOverflowWord(counterOverflowWord) }

  let attribution = Rv64CounterOverflowAttribution(
    interruptPending: interruptPendingWord & Rv64InterruptEnable.counterOverflow != 0,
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

/// Whether a trap cause is the architectural local-counter-overflow
/// interrupt whose shared routing this file defines. Keeping the comparison
/// here prevents composition code from treating a future or vendor interrupt
/// cause as counter evidence merely because it arrived in the same trap
/// class.
@_semantics("tarwin.context.any")
public func rv64IsCounterOverflowInterrupt(_ cause: RvTrapCause) -> Bool {
  cause == .localCounterOverflowInterrupt
}
