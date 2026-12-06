/// General PMUv3 performance-counter support behind Tarwin's
/// `PerformanceSession` objects (section 28.3). The architecture layer owns
/// discovery of implemented counters and architectural events, exact privilege
/// filtering, bounded allocation, counter programming, wrapping-aware reads
/// and overflow attribution. It does not own session objects, per-process
/// migration, call-chain capture or the entitlement decision separating an
/// owner's per-thread session from a system-wide `Debug` session.
///
/// These counters deliberately share the fixed 32-bit PMU composition of the
/// hard-lockup and native-probe meter owners. PMCR.LP is kept clear because
/// all three owners must interpret the same registers when they share one CPU.

/// Which parts of Tarwin's fixed host regime one event counter measures.
/// Guest EL1 execution is never folded into these scopes: attribution of host
/// time consumed by a virtual machine is a hypervisor-composition decision,
/// not an invisible side effect of a performance session.
public enum ArmPerformanceCounterScope: UInt8, Equatable, Sendable {
  /// EL0 user execution only. PMEVTYPER.P excludes EL1 and NSH remains clear.
  case user = 0
  /// The non-secure EL2 kernel only: EL1 and EL0 excluded, NSH set.
  case kernel = 1
  /// Host user plus kernel execution: EL1 excluded, EL0 admitted and NSH set.
  case system = 2

  @_semantics("tarwin.context.any")
  public var filterBits: UInt64 {
    switch self {
    case .user: return ArmPMU.excludeEL1
    case .kernel: return ArmPMU.excludeEL1 | ArmPMU.excludeEL0 | ArmPMU.includeEL2
    case .system: return ArmPMU.excludeEL1 | ArmPMU.includeEL2
    }
  }
}

/// One exact PMU event selection. Events zero through sixty-three are the
/// architectural common-event namespace validated against PMCEID0/1. Higher
/// encodings are implementation-defined: this type preserves them exactly,
/// while machine evidence decides support. Encodings outside the PMCEID
/// implementation namespace additionally need nonzero CPU-model evidence
/// because the architecture package cannot know a part-specific event table.
public struct ArmPerformanceCounterEvent: Equatable, Sendable {
  public let rawEvent: UInt16
  public let scope: ArmPerformanceCounterScope
  public let implementationEvidence: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    rawEvent: UInt16,
    scope: ArmPerformanceCounterScope,
    implementationEvidence: UInt64 = 0
  ) {
    self.rawEvent = rawEvent
    self.scope = scope
    self.implementationEvidence = implementationEvidence
  }

  @_semantics("tarwin.context.any")
  public var isArchitecturalCommonEvent: Bool { rawEvent < 64 }

  /// The exact PMEVTYPER event and privilege-filter bits this implementation
  /// owns. The event field is architectural bits [15:0] and the filter byte is
  /// bits [31:24]; later threshold/extension fields are not silently zeroed by
  /// this contract because they are never written here.
  @_semantics("tarwin.context.any")
  public var eventType: UInt64 { UInt64(rawEvent) | scope.filterBits }

  public static let eventTypeMask: UInt64 = 0xffff | (0xff << 24)
}

/// Machine-wide PMU discovery for general counter sessions. PMCEID0 carries
/// architectural events 0...31 and PMCEID1 events 32...63; a set bit is exact
/// support for the same-numbered event.
public struct ArmPerformanceCounterMachineEvidence: Equatable, Sendable {
  public let counterCount: UInt8
  public let architecturalEventSupport0: UInt64
  public let architecturalEventSupport1: UInt64

  @_semantics("tarwin.context.any")
  public init(
    debugFeature0: UInt64,
    control: UInt64,
    architecturalEventSupport0: UInt64,
    architecturalEventSupport1: UInt64
  ) {
    let version = (debugFeature0 >> 8) & 0xf
    guard ArmPMU.architectedVersion(version) else {
      counterCount = 0
      self.architecturalEventSupport0 = 0
      self.architecturalEventSupport1 = 0
      return
    }
    counterCount = UInt8((control >> 11) & 0x1f)
    self.architecturalEventSupport0 = architecturalEventSupport0
    self.architecturalEventSupport1 = architecturalEventSupport1
  }

  @_semantics("tarwin.context.any")
  public func supports(_ event: ArmPerformanceCounterEvent) -> Bool {
    if event.rawEvent < 32 {
      return architecturalEventSupport0 & (UInt64(1) << event.rawEvent) != 0
    }
    if event.rawEvent < 64 {
      return architecturalEventSupport1 & (UInt64(1) << (event.rawEvent - 32)) != 0
    }
    // The upper halves of the same identification words describe the first
    // sixty-four implementation-defined event numbers.
    if event.rawEvent >= 0x4000, event.rawEvent < 0x4020 {
      return architecturalEventSupport0 & (UInt64(1) << (event.rawEvent - 0x4000 + 32)) != 0
    }
    if event.rawEvent >= 0x4020, event.rawEvent < 0x4040 {
      return architecturalEventSupport1 & (UInt64(1) << (event.rawEvent - 0x4020 + 32)) != 0
    }
    // Encodings outside both identification namespaces still need CPU-model
    // evidence because no architectural register says whether they exist.
    return event.implementationEvidence != 0
  }

  @_semantics("tarwin.context.any")
  public func implements(counter index: UInt8) -> Bool {
    index < counterCount
  }
}

/// A fixed-bitmap allocator for the PMU's scarce event counters. Owners use
/// low counters first because the watchdog and instruction-meter discoveries
/// prefer high counters. The bitmap is complete machine state: it cannot
/// overcommit, and releasing a counter that was never claimed is refusal
/// evidence rather than a silent no-op.
public struct ArmPerformanceCounterAllocator: Equatable, Sendable {
  public let evidence: ArmPerformanceCounterMachineEvidence
  public let reservedCounters: UInt64
  public private(set) var claimedCounters: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init?(
    evidence: ArmPerformanceCounterMachineEvidence,
    reservedCounters: UInt64
  ) {
    guard evidence.counterCount > 0 else { return nil }
    let implemented = evidence.counterCount == 31 ? UInt64(0x7fff_ffff) : (UInt64(1) << evidence.counterCount) - 1
    guard reservedCounters & ~implemented == 0, reservedCounters != implemented else { return nil }
    self.evidence = evidence
    self.reservedCounters = reservedCounters
  }

  @_semantics("tarwin.context.any")
  public var freeCounters: UInt64 {
    let implemented = evidence.counterCount == 31 ? UInt64(0x7fff_ffff) : (UInt64(1) << evidence.counterCount) - 1
    return implemented & ~reservedCounters & ~claimedCounters
  }

  /// Claim the lowest free counter. Constant-time bitmap arithmetic is used;
  /// there is no scan proportional to the number of sessions.
  @_semantics("tarwin.context.any")
  public mutating func claim() -> UInt8? {
    let free = freeCounters
    guard free != 0 else { return nil }
    let bit = free & (0 &- free)
    claimedCounters |= bit
    var index: UInt8 = 0
    var shifted = bit
    while shifted > 1 {
      shifted >>= 1
      index += 1
    }
    return index
  }

  @_semantics("tarwin.context.any")
  public mutating func release(_ index: UInt8) -> Bool {
    guard evidence.implements(counter: index) else { return false }
    let bit = UInt64(1) << index
    guard claimedCounters & bit != 0 else { return false }
    claimedCounters &= ~bit
    return true
  }
}

/// Whether a counter free-runs for exact accounting or interrupts after a
/// bounded sampling period. Sample periods use the same initial-load contract
/// as the hard-lockup counter: one through 2^31−1 events, loaded as the
/// counter's negated 32-bit value so overflow occurs exactly once at zero.
public enum ArmPerformanceCounterMode: Equatable, Sendable {
  case counting
  case sampling(period: UInt64)

  @_semantics("tarwin.context.any")
  var samplePeriod: UInt64? {
    switch self {
    case .counting: return nil
    case .sampling(let period): return period
    }
  }
}

/// The result of attributing a PMU overflow interrupt to one session counter.
public enum ArmPerformanceCounterOverflowClaim: UInt8, Equatable, Sendable {
  /// This counter overflowed, was acknowledged and was restarted.
  case restarted = 0
  /// The overflow was owned but restart evidence failed; the composition must
  /// treat subsequent samples as absent rather than inventing continuity.
  case restartFailed = 1
  /// The overflow bit, interrupt enable, counter enable or event programming
  /// did not belong to this session. Nothing was written.
  case foreign = 2
}

/// One CPU-local general performance counter. `total` widens successive
/// wrapping 32-bit readings; `overflows` counts only service events whose
/// ownership was proved. The composition is responsible for calling `service`
/// from the PMU interrupt and for capturing the interrupted call chain there.
public struct ArmPerformanceCounterSession: Equatable, Sendable {
  public let counterIndex: UInt8
  public let event: ArmPerformanceCounterEvent
  public let mode: ArmPerformanceCounterMode
  public private(set) var lastRaw: UInt64 = 0
  public private(set) var total: UInt64 = 0
  public private(set) var overflows: UInt64 = 0
  public private(set) var running = false

  @_semantics("tarwin.context.any")
  public init?(
    counterIndex: UInt8,
    event: ArmPerformanceCounterEvent,
    mode: ArmPerformanceCounterMode,
    evidence: ArmPerformanceCounterMachineEvidence
  ) {
    guard evidence.implements(counter: counterIndex), evidence.supports(event) else { return nil }
    if case .sampling(let period) = mode {
      guard period > 0, period <= ArmPMU.longestPeriod else { return nil }
    }
    self.counterIndex = counterIndex
    self.event = event
    self.mode = mode
  }

  @_semantics("tarwin.context.any")
  public var counterBit: UInt64 { UInt64(1) << counterIndex }

  @_semantics("tarwin.context.any")
  private var loadValue: UInt64 {
    guard let period = mode.samplePeriod else { return 0 }
    return (0 &- period) & ArmPMU.counterMask
  }

  @_semantics("tarwin.context.any")
  private func disable<M: ArmPerformanceMonitorMachine>(_ machine: inout M) {
    machine.writeCounterEnableClear(counterBit)
    machine.writeInterruptEnableClear(counterBit)
  }

  /// Program and start the counter. Every security-significant write is read
  /// back; failure leaves this counter and its interrupt disabled. User-mode
  /// direct PMU access is not altered here because counter/timer user grants
  /// are separate composition state owned by the time and process surfaces.
  @_semantics("tarwin.context.any")
  public mutating func arm<M: ArmPerformanceMonitorMachine>(_ machine: inout M) -> Bool {
    running = false
    disable(&machine)
    machine.writeOverflowClear(counterBit)
    machine.writeEventType(counterIndex, event.eventType)
    guard machine.readEventType(counterIndex) & ArmPerformanceCounterEvent.eventTypeMask
      == event.eventType
    else { return false }
    machine.writeEventCounter(counterIndex, loadValue)
    guard machine.readEventCounter(counterIndex) & ArmPMU.counterMask == loadValue else {
      disable(&machine)
      return false
    }
    if mode.samplePeriod != nil {
      machine.writeInterruptEnableSet(counterBit)
      guard machine.readInterruptEnable() & counterBit != 0 else {
        disable(&machine)
        return false
      }
    } else {
      machine.writeInterruptEnableClear(counterBit)
      guard machine.readInterruptEnable() & counterBit == 0 else {
        disable(&machine)
        return false
      }
    }
    let control = machine.readControl()
    machine.writeControl((control | ArmPMU.controlEnable) & ~ArmPMU.controlLongEventCounters)
    guard machine.readControl() & ArmPMU.controlEnable != 0,
      machine.readControl() & ArmPMU.controlLongEventCounters == 0
    else {
      disable(&machine)
      return false
    }
    machine.writeCounterEnableSet(counterBit)
    guard machine.readCounterEnable() & counterBit != 0 else {
      disable(&machine)
      return false
    }
    lastRaw = loadValue
    total = 0
    overflows = 0
    running = true
    return true
  }

  @_semantics("tarwin.context.any")
  private func ownershipEvidenceHolds<M: ArmPerformanceMonitorMachine>(_ machine: inout M) -> Bool {
    guard machine.readEventType(counterIndex) & ArmPerformanceCounterEvent.eventTypeMask
      == event.eventType,
      machine.readControl() & ArmPMU.controlEnable != 0,
      machine.readControl() & ArmPMU.controlLongEventCounters == 0
    else { return false }
    if mode.samplePeriod == nil {
      return machine.readInterruptEnable() & counterBit == 0
    }
    return machine.readInterruptEnable() & counterBit != 0
  }

  /// Read and widen the counter. Nil means ownership evidence is absent; the
  /// accumulated total deliberately does not advance across unverified state.
  @_semantics("tarwin.context.any")
  public mutating func read<M: ArmPerformanceMonitorMachine>(_ machine: inout M) -> UInt64? {
    guard running, machine.readCounterEnable() & counterBit != 0,
      ownershipEvidenceHolds(&machine)
    else { return nil }
    let raw = machine.readEventCounter(counterIndex) & ArmPMU.counterMask
    total &+= (raw &- lastRaw) & ArmPMU.counterMask
    lastRaw = raw
    return total
  }

  /// Stop counting and return the last verified total plus the exact raw
  /// register state. A failed final read does not rewrite the old total as if
  /// the missing interval had zero cost.
  @_semantics("tarwin.context.any")
  public mutating func stop<M: ArmPerformanceMonitorMachine>(
    _ machine: inout M
  ) -> (verifiedTotal: UInt64?, rawCounter: UInt64) {
    let verified = read(&machine)
    let raw = machine.readEventCounter(counterIndex) & ArmPMU.counterMask
    disable(&machine)
    running = false
    return (verified, raw)
  }

  /// Attribute one shared PMU overflow interrupt. Ownership requires the
  /// overflow bit, per-counter interrupt enable, counter enable and exact
  /// event programming together; the lockup owner uses the same discipline on
  /// its own counter, so neither side consumes the other's evidence. After a
  /// valid claim the register is stopped, the exact bit is acknowledged and a
  /// fresh sample period is loaded before counting resumes.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflow<M: ArmPerformanceMonitorMachine>(
    _ machine: inout M
  ) -> ArmPerformanceCounterOverflowClaim {
    guard running, mode.samplePeriod != nil,
      machine.readOverflowStatus() & counterBit != 0,
      machine.readCounterEnable() & counterBit != 0,
      ownershipEvidenceHolds(&machine)
    else { return .foreign }
    machine.writeCounterEnableClear(counterBit)
    let raw = machine.readEventCounter(counterIndex) & ArmPMU.counterMask
    total &+= (raw &- lastRaw) & ArmPMU.counterMask
    machine.writeOverflowClear(counterBit)
    machine.writeEventCounter(counterIndex, loadValue)
    guard machine.readEventCounter(counterIndex) & ArmPMU.counterMask == loadValue else {
      running = false
      return .restartFailed
    }
    machine.writeCounterEnableSet(counterBit)
    guard machine.readCounterEnable() & counterBit != 0 else {
      running = false
      return .restartFailed
    }
    overflows &+= 1
    lastRaw = loadValue
    return .restarted
  }

  /// Service an overflow and, only when the counter ownership claim succeeds,
  /// capture the interrupted frame-pointer chain as the corresponding sample.
  /// The memory reader and stack window remain composition inputs because user
  /// and kernel sampled memory require different safe-copy authority. A failed
  /// or foreign claim captures nothing, so interrupt time is not spent walking
  /// memory for another owner's event.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSample<M: ArmPerformanceMonitorMachine, C: ArmCallChainMemory>(
    _ machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C
  ) -> (claim: ArmPerformanceCounterOverflowClaim, sample: ArmPerformanceSampleEvidence?) {
    let claim = serviceOverflow(&machine)
    guard claim == .restarted,
      let chain = frame.captureFramePointerCallChain(walker: walker, memory: &memory)
    else { return (claim, nil) }
    return (
      claim,
      ArmPerformanceSampleEvidence(
        counterIndex: counterIndex, event: event, sampleOrdinal: overflows, callChain: chain))
  }
}

/// A counter machine that can report the second architectural common-event
/// support word. It is separated from the original watchdog protocol so the
/// older owners remain source-compatible; general sessions require the whole
/// discovery surface.
public protocol ArmPerformanceCounterMachine: ArmPerformanceMonitorMachine {
  @_semantics("tarwin.context.any")
  mutating func readCommonEventSupport1() -> UInt64
}

/// Discover the calling CPU's general PMU session evidence.
@_semantics("tarwin.context.any")
public func armDiscoverPerformanceCounterEvidence<M: ArmPerformanceCounterMachine>(
  machine: inout M
) -> ArmPerformanceCounterMachineEvidence {
  ArmPerformanceCounterMachineEvidence(
    debugFeature0: machine.readDebugFeature0(),
    control: machine.readControl(),
    architecturalEventSupport0: machine.readCommonEventSupport0(),
    architecturalEventSupport1: machine.readCommonEventSupport1())
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmceid1") private func readPMCEID1Assembly() -> UInt64

  extension ArmLocalPerformanceMonitorMachine: ArmPerformanceCounterMachine {
    public func readCommonEventSupport1() -> UInt64 { readPMCEID1Assembly() }
  }
#endif
