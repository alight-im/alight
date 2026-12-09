/// The aarch64 source of the hard-lockup check (Tarwin section 30.2 rule 2):
/// one PMUv3 event counter counting CPU cycles, whose overflow is the
/// performance-monitor interrupt. That interrupt is routed in the watchdog
/// pseudo-NMI priority band by the GIC composition, so the check still reaches
/// a CPU holding ordinary interrupts off through ICC_PMR. The detector,
/// heartbeat and panic are tarwin-panic composition; this file owns counter
/// discovery, exact programming, disarm/rearm and overflow attribution.
///
/// Counter zero is not special to the architecture, but using the highest
/// implemented event counter leaves the low counters in the order profiling
/// sessions naturally allocate them. The chosen counter belongs to the
/// watchdog for the life of the kernel composition and is never lent to a
/// profiler.
public enum ArmPMU {
  /// Architectural common event 0x11. It counts processor cycles while the
  /// processor clock is running, so a halted or idle CPU does not produce a
  /// heartbeat merely to prove that it is healthy.
  public static let cpuCyclesEvent: UInt64 = 0x11

  /// PMEVTYPER filter bits. P excludes EL1, where only guests run, and U
  /// excludes EL0. The watchdog leaves U clear so user execution counts as
  /// x64's source does, while the probe instruction meter sets it because
  /// only kernel-mode retirement is part of a hit's cost. NSH includes the
  /// non-secure EL2 host kernel itself. Every other filter bit is left
  /// architectural-zero.
  public static let excludeEL1: UInt64 = 1 << 31
  public static let excludeEL0: UInt64 = 1 << 30
  public static let includeEL2: UInt64 = 1 << 27

  /// Event and filter bits whose exact read-back is evidence. The event field
  /// is architecturally sixteen bits; threshold and later extension bits are
  /// outside this fixed watchdog programming.
  public static let lockupEventType: UInt64 = cpuCyclesEvent | excludeEL1 | includeEL2
  public static let lockupEventTypeMask: UInt64 = 0xffff | (0xff << 24)

  /// The legacy 32-bit event-counter modulus. PMUv3p5 machines can select
  /// the architectural 64-bit counter mode through PMCR.LP; use
  /// `ArmPerformanceCounterWidth` rather than assuming this mask.
  public static let counterMask: UInt64 = 0xffff_ffff
  /// Legacy 32-bit sampling upper bound retained for old call sites. New
  /// code asks the selected `ArmPerformanceCounterWidth` for its bound.
  public static let longestPeriod: UInt64 = 0x7fff_ffff

  /// PMCR.E, the global PMU enable bit, PMCR.LC, the architected cycle
  /// counter's 64-bit mode, and PMCR.LP, the optional long (64-bit)
  /// event-counter mode. LP is one machine-wide mode shared by every indexed
  /// event counter on the CPU. All Tarwin PMU owners therefore derive the
  /// same width from the same architectural version evidence and prove that
  /// exact mode in their ownership readbacks. LC is independent architectural
  /// state for PMCCNTR and is owned by the architected cycle-counter session.
  public static let controlEnable: UInt64 = 1
  public static let controlLongCycleCounter: UInt64 = 1 << 6
  public static let controlLongEventCounters: UInt64 = 1 << 7

  /// PMCCNTR's architectural bit in PMCNTEN, PMINTEN and PMOVS. Bit
  /// thirty-one is not a valid index into PMEVCNTRn/PMEVTYPERn; it belongs
  /// only to the separate cycle counter.
  public static let cycleCounterBit: UInt64 = UInt64(1) << 31

  /// The filter byte shared by PMEVTYPER and PMCCFILTR. Event-number bits
  /// are deliberately outside this mask because PMCCFILTR has no event field.
  public static let counterFilterMask: UInt64 = 0xff << 24

  /// Whether ID_AA64DFR0_EL1.PMUVer names an architected PMUv3 train whose
  /// register contract this file uses. Zero is no PMU and fifteen is an
  /// implementation-defined PMU; unassigned encodings are fail-closed.
  @_semantics("tarwin.context.any")
  public static func architectedVersion(_ field: UInt64) -> Bool {
    switch field {
    case 1, 4, 5, 6, 7, 8, 9: return true
    default: return false
    }
  }

  /// Whether the PMUv3 train contains FEAT_PMUv3p5's long event counters.
  /// Encoding six is PMUv3p5; later architectural trains retain the feature.
  /// Unassigned and implementation-defined encodings are not evidence.
  @_semantics("tarwin.context.any")
  public static func longEventCountersAvailable(pmuVersion field: UInt64) -> Bool {
    architectedVersion(field) && field >= 6
  }
}

/// The width of the indexed PMU event counters selected through PMCR.LP.
/// Width is not an independent session preference: it is global to all
/// indexed counters on one CPU, so the watchdog, instruction meter and
/// performance sessions must publish the same value. The architecture uses
/// 64-bit counters wherever the PMUv3p5 train supplies them and the legacy
/// 32-bit mode otherwise.
public enum ArmPerformanceCounterWidth: UInt8, Equatable, Sendable {
  case bits32 = 32
  case bits64 = 64

  /// Select the architectural width supplied by one CPU's PMUVer field.
  @_semantics("tarwin.context.any")
  public init(pmuVersion field: UInt64) {
    self = ArmPMU.longEventCountersAvailable(pmuVersion: field) ? .bits64 : .bits32
  }

  @_semantics("tarwin.context.any")
  public var mask: UInt64 {
    switch self {
    case .bits32: return ArmPMU.counterMask
    case .bits64: return UInt64.max
    }
  }

  /// Longest sampling interval admitted under the PMU composition's
  /// half-modulus phase contract. Keeping periods below half the counter
  /// width leaves every wrapping distance unambiguous even when service is
  /// delayed.
  @_semantics("tarwin.context.any")
  public var longestPeriod: UInt64 {
    switch self {
    case .bits32: return 0x7fff_ffff
    case .bits64: return 0x7fff_ffff_ffff_ffff
    }
  }

  /// First value of a free-running counting session. A narrow counter starts
  /// half a modulus below its wrap so its overflow interrupt folds the total
  /// at a bounded rate; a sixty-four-bit counter starts at zero because its
  /// wrap is not a serviceable measurement event.
  @_semantics("tarwin.context.any")
  public var countingLoadValue: UInt64 {
    switch self {
    case .bits32: return UInt64(1) << 31
    case .bits64: return 0
    }
  }

  /// Initial counter value for an exact period below this width's wrap.
  @_semantics("tarwin.context.any")
  public func samplingLoadValue(period: UInt64) -> UInt64? {
    guard period > 0, period <= longestPeriod else { return nil }
    return (0 &- period) & mask
  }

  /// Modular forward distance in this counter width.
  @_semantics("tarwin.context.any")
  public func advance(before: UInt64, after: UInt64) -> UInt64 {
    (after &- before) & mask
  }

  /// Set or clear PMCR.LP for this width without disturbing other control
  /// bits. Width must be published before the initial counter write because
  /// the architectural meaning of a long write depends on that mode.
  @_semantics("tarwin.context.any")
  public func apply(toControl control: UInt64) -> UInt64 {
    switch self {
    case .bits32: return control & ~ArmPMU.controlLongEventCounters
    case .bits64: return control | ArmPMU.controlLongEventCounters
    }
  }

  /// Whether the LP bit observed in PMCR is exactly this width.
  @_semantics("tarwin.context.any")
  public func controlMatches(_ control: UInt64) -> Bool {
    switch self {
    case .bits32: return control & ArmPMU.controlLongEventCounters == 0
    case .bits64: return control & ArmPMU.controlLongEventCounters != 0
    }
  }
}

/// One local PMUv3 event counter usable as the CPU's lockup source.
public struct ArmHardLockupCounter: Equatable, Sendable {
  /// Hardware event-counter number. The cycle counter is outside this range
  /// and is deliberately left to the profiling composition.
  public let index: UInt8
  /// Width every indexed counter owner on this CPU must publish through
  /// PMCR.LP. PMUv3p5 and later use the architectural 64-bit mode.
  public let width: ArmPerformanceCounterWidth

  /// Discover the highest implemented general counter. `debugFeature0` is the
  /// raw ID_AA64DFR0_EL1 value and `control` the raw PMCR_EL0 value;
  /// `commonEventSupport0` is PMCEID0_EL0, in which a set bit is support for
  /// the same-numbered architectural common event. `requiredWidth` is the
  /// machine-wide indexed-counter policy: narrow may constrain long hardware,
  /// while long is refused when FEAT_PMUv3p5 is absent.
  @_semantics("tarwin.context.any")
  public init?(
    debugFeature0: UInt64,
    control: UInt64,
    commonEventSupport0: UInt64,
    requiredWidth: ArmPerformanceCounterWidth? = nil
  ) {
    let version = (debugFeature0 >> 8) & 0xf
    let count = (control >> 11) & 0x1f
    let supportedWidth = ArmPerformanceCounterWidth(pmuVersion: version)
    guard ArmPMU.architectedVersion(version), count > 0,
      commonEventSupport0 & (UInt64(1) << ArmPMU.cpuCyclesEvent) != 0,
      requiredWidth != .bits64 || supportedWidth == .bits64
    else { return nil }
    index = UInt8(count - 1)
    width = requiredWidth ?? supportedWidth
  }

  @_semantics("tarwin.context.any")
  public var bit: UInt64 { UInt64(1) << index }
  @_semantics("tarwin.context.any")
  public var longestPeriod: UInt64 { width.longestPeriod }
}

/// The result of asking one performance-monitor overflow interrupt whether it
/// is this CPU's watchdog heartbeat.
public enum ArmHardLockupClaim: UInt8, Equatable, Sendable {
  /// The watchdog overflow was acknowledged and the next period is running.
  case heartbeat = 0
  /// The watchdog overflow was real, so nothing else may consume it, but the
  /// counter could not be restarted. The composition treats the missing next
  /// heartbeat as watchdog evidence rather than hiding it behind a profiler.
  case heartbeatWithoutRestart = 1
  /// A profiler's overflow, a stale overflow after disarm, or a spurious
  /// interrupt. Nothing is written on this path.
  case anotherOverflow = 2
}

/// The machine registers of the calling CPU's PMU. Conformance models the
/// architectural registers; the embedded implementation below performs the
/// exact system-register accesses. Every indexed counter operation uses the
/// direct PMEVCNTRn/PMEVTYPERn encoding, never PMSELR/PMXEVCNTR, so watchdog
/// attribution does not disturb or depend on profiling's indirect selection.
public protocol ArmPerformanceMonitorMachine {
  @_semantics("tarwin.context.any")
  mutating func readDebugFeature0() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func readControl() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeControl(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readCommonEventSupport0() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func readUserEnable() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeUserEnable(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readEventCounter(_ index: UInt8) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeEventCounter(_ index: UInt8, _ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readEventType(_ index: UInt8) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeEventType(_ index: UInt8, _ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readCounterEnable() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeCounterEnableSet(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  mutating func writeCounterEnableClear(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readInterruptEnable() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeInterruptEnableSet(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  mutating func writeInterruptEnableClear(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readOverflowStatus() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeOverflowClear(_ bits: UInt64)
}

/// The hard-lockup source of one CPU: its dedicated cycle counter and how
/// many counts pass between two checks.
public struct ArmHardLockupSource: Equatable, Sendable {
  public let counter: ArmHardLockupCounter
  public let period: UInt64

  @_semantics("tarwin.context.any")
  public init?(counter: ArmHardLockupCounter, period: UInt64) {
    guard period >= 1, period <= counter.longestPeriod else { return nil }
    self.counter = counter
    self.period = period
  }

  /// nanoseconds * countsPerSecond / 10^9 without overflowing a UInt64 when
  /// the exact product is representable in the result. Nil for zero input,
  /// a period shorter than one count or arithmetic overflow.
  @_semantics("tarwin.context.any")
  public static func period(nanoseconds: UInt64, countsPerSecond: UInt64) -> UInt64? {
    guard nanoseconds > 0, countsPerSecond > 0 else { return nil }
    let billion: UInt64 = 1_000_000_000
    let (seconds, rest) = nanoseconds.quotientAndRemainder(dividingBy: billion)
    let (rateWhole, rateRest) = countsPerSecond.quotientAndRemainder(dividingBy: billion)
    let (whole, overflowWhole) = seconds.multipliedReportingOverflow(by: countsPerSecond)
    let (cross, overflowCross) = rest.multipliedReportingOverflow(by: rateWhole)
    let (partial, overflowPartial) = whole.addingReportingOverflow(cross)
    let (period, overflowSum) = partial.addingReportingOverflow(rest * rateRest / billion)
    guard !overflowWhole, !overflowCross, !overflowPartial, !overflowSum, period > 0
    else { return nil }
    return period
  }

  @_semantics("tarwin.context.any")
  private var loadValue: UInt64 { (0 &- period) & counter.width.mask }

  /// Discover and configure the calling CPU's watchdog counter without
  /// starting it. Nil means this CPU has no architected overflow-capable
  /// cycle counter whose writes can be proved; neighbour timer evidence is
  /// then the only coverage, exactly as a missing virtual PMU is on x64.
  @_semantics("tarwin.context.any")
  public static func configure<M: ArmPerformanceMonitorMachine>(
    nanoseconds: UInt64,
    countsPerSecond: UInt64,
    machine: inout M,
    requiredWidth: ArmPerformanceCounterWidth? = nil
  ) -> ArmHardLockupSource? {
    guard let counter = ArmHardLockupCounter(
      debugFeature0: machine.readDebugFeature0(), control: machine.readControl(),
      commonEventSupport0: machine.readCommonEventSupport0(), requiredWidth: requiredWidth),
      let period = period(nanoseconds: nanoseconds, countsPerSecond: countsPerSecond),
      period <= counter.longestPeriod,
      let source = ArmHardLockupSource(counter: counter, period: period)
    else { return nil }

    machine.writeUserEnable(0)
    guard machine.readUserEnable() == 0 else { return nil }
    machine.writeCounterEnableClear(counter.bit)
    machine.writeInterruptEnableClear(counter.bit)
    machine.writeOverflowClear(counter.bit)
    machine.writeEventType(counter.index, ArmPMU.lockupEventType)
    guard machine.readEventType(counter.index) & ArmPMU.lockupEventTypeMask
      == ArmPMU.lockupEventType
    else { return nil }
    return source
  }

  @_semantics("tarwin.context.any")
  private func disableCounter<M: ArmPerformanceMonitorMachine>(_ machine: inout M) {
    machine.writeCounterEnableClear(counter.bit)
    machine.writeInterruptEnableClear(counter.bit)
    machine.writeOverflowClear(counter.bit)
  }

  /// Start the source on the calling CPU. The caller has interrupts masked
  /// and the firmware-described PMU interrupt routed in the watchdog priority
  /// band to a handler that calls `claim`. Every control whose state is
  /// security- or correctness-significant is read back; if a write did not
  /// take, the counter and its interrupt are left off and the answer is false.
  @_semantics("tarwin.context.any")
  public func arm<M: ArmPerformanceMonitorMachine>(_ machine: inout M) -> Bool {
    disableCounter(&machine)
    let modeControl = machine.readControl()
    machine.writeControl(counter.width.apply(toControl: modeControl))
    guard counter.width.controlMatches(machine.readControl()) else { return false }
    machine.writeEventType(counter.index, ArmPMU.lockupEventType)
    guard machine.readEventType(counter.index) & ArmPMU.lockupEventTypeMask
      == ArmPMU.lockupEventType
    else { return false }
    machine.writeEventCounter(counter.index, loadValue)
    guard machine.readEventCounter(counter.index) & counter.width.mask == loadValue else {
      return false
    }
    machine.writeOverflowClear(counter.bit)
    machine.writeInterruptEnableSet(counter.bit)
    guard machine.readInterruptEnable() & counter.bit != 0 else {
      disableCounter(&machine)
      return false
    }
    machine.writeCounterEnableSet(counter.bit)
    guard machine.readCounterEnable() & counter.bit != 0 else {
      disableCounter(&machine)
      return false
    }
    let control = machine.readControl()
    machine.writeControl(counter.width.apply(toControl: control | ArmPMU.controlEnable))
    let programmedControl = machine.readControl()
    guard programmedControl & ArmPMU.controlEnable != 0,
      counter.width.controlMatches(programmedControl)
    else {
      disableCounter(&machine)
      return false
    }
    return true
  }

  /// Stop the source before offlining, suspend or a debugger hold. The event
  /// programming remains as ownership evidence; `arm` reprograms it anyway
  /// after a power state in which architectural registers may be lost.
  @_semantics("tarwin.context.any")
  public func disarm<M: ArmPerformanceMonitorMachine>(_ machine: inout M) {
    machine.writeCounterEnableClear(counter.bit)
    machine.writeInterruptEnableClear(counter.bit)
  }

  /// From the performance-monitor overflow interrupt handler. The interrupt
  /// is shared by every PMU counter, so ownership requires these facts:
  /// this counter's overflow flag, its per-counter interrupt enable, its
  /// counter enable and its exact event programming. If any is absent the bit
  /// is stale or foreign and nothing is written. Once ownership is proved the
  /// counter is stopped, the exact
  /// overflow bit is acknowledged, the global PMU enable is restored and a
  /// fresh whole period is loaded.
  @_semantics("tarwin.context.any")
  public func claim<M: ArmPerformanceMonitorMachine>(_ machine: inout M) -> ArmHardLockupClaim {
    claim(pendingOverflows: machine.readOverflowStatus(), machine: &machine)
  }

  /// Claim this counter in one already-sampled architectural overflow bitmap.
  /// The shared performance-interrupt route reads PMOVSCLR once after masking
  /// its PPI and gives every owner that same generation; using this overload
  /// prevents a bit that arrives during another owner's restart from being
  /// retrospectively attributed to the interrupt already being serviced.
  @_semantics("tarwin.context.any")
  public func claim<M: ArmPerformanceMonitorMachine>(
    pendingOverflows: UInt64,
    machine: inout M
  ) -> ArmHardLockupClaim {
    guard pendingOverflows & counter.bit != 0,
      machine.readInterruptEnable() & counter.bit != 0,
      machine.readCounterEnable() & counter.bit != 0,
      machine.readEventType(counter.index) & ArmPMU.lockupEventTypeMask
        == ArmPMU.lockupEventType
    else { return .anotherOverflow }

    machine.writeCounterEnableClear(counter.bit)
    machine.writeOverflowClear(counter.bit)
    machine.writeEventCounter(counter.index, loadValue)
    guard machine.readEventCounter(counter.index) & counter.width.mask == loadValue else {
      return .heartbeatWithoutRestart
    }
    let control = machine.readControl()
    machine.writeControl(counter.width.apply(toControl: control | ArmPMU.controlEnable))
    let programmedControl = machine.readControl()
    guard programmedControl & ArmPMU.controlEnable != 0,
      counter.width.controlMatches(programmedControl)
    else {
      return .heartbeatWithoutRestart
    }
    machine.writeCounterEnableSet(counter.bit)
    guard machine.readCounterEnable() & counter.bit != 0 else {
      return .heartbeatWithoutRestart
    }
    return .heartbeat
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_id_aa64dfr0") private func readIDAA64DFR0Assembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmcr") private func readPMCRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmcr") private func writePMCRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmceid0") private func readPMCEID0Assembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmuserenr") private func readPMUSERENRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmuserenr") private func writePMUSERENRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmevcntr")
  private func readPMEVCNTRAssembly(_ index: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmevcntr")
  private func writePMEVCNTRAssembly(_ index: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmevtyper")
  private func readPMEVTYPERAssembly(_ index: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmevtyper")
  private func writePMEVTYPERAssembly(_ index: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmcntenset") private func readPMCNTENSETAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmcntenset") private func writePMCNTENSETAssembly(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmcntenclr") private func writePMCNTENCLRAssembly(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmintenset") private func readPMINTENSETAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmintenset") private func writePMINTENSETAssembly(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmintenclr") private func writePMINTENCLRAssembly(_ bits: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmovsclr") private func readPMOVSCLRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmovsclr") private func writePMOVSCLRAssembly(_ bits: UInt64)

  /// The calling CPU's PMU. Only kernel code that owns the CPU's watchdog
  /// counter (bring-up, offlining and the overflow handler) uses this value;
  /// the GIC routing and lockup-check composition remain outside it.
  public struct ArmLocalPerformanceMonitorMachine: ArmPerformanceMonitorMachine {
    @_semantics("tarwin.context.any")
    public init() {}

    public func readDebugFeature0() -> UInt64 { readIDAA64DFR0Assembly() }
    public func readControl() -> UInt64 { readPMCRAssembly() }
    public func writeControl(_ value: UInt64) { writePMCRAssembly(value) }
    public func readCommonEventSupport0() -> UInt64 { readPMCEID0Assembly() }
    public func readUserEnable() -> UInt64 { readPMUSERENRAssembly() }
    public func writeUserEnable(_ value: UInt64) { writePMUSERENRAssembly(value) }
    public func readEventCounter(_ index: UInt8) -> UInt64 { readPMEVCNTRAssembly(UInt64(index)) }
    public func writeEventCounter(_ index: UInt8, _ value: UInt64) {
      writePMEVCNTRAssembly(UInt64(index), value)
    }
    public func readEventType(_ index: UInt8) -> UInt64 { readPMEVTYPERAssembly(UInt64(index)) }
    public func writeEventType(_ index: UInt8, _ value: UInt64) {
      writePMEVTYPERAssembly(UInt64(index), value)
    }
    public func readCounterEnable() -> UInt64 { readPMCNTENSETAssembly() }
    public func writeCounterEnableSet(_ bits: UInt64) { writePMCNTENSETAssembly(bits) }
    public func writeCounterEnableClear(_ bits: UInt64) { writePMCNTENCLRAssembly(bits) }
    public func readInterruptEnable() -> UInt64 { readPMINTENSETAssembly() }
    public func writeInterruptEnableSet(_ bits: UInt64) { writePMINTENSETAssembly(bits) }
    public func writeInterruptEnableClear(_ bits: UInt64) { writePMINTENCLRAssembly(bits) }
    public func readOverflowStatus() -> UInt64 { readPMOVSCLRAssembly() }
    public func writeOverflowClear(_ bits: UInt64) { writePMOVSCLRAssembly(bits) }
  }
#endif
