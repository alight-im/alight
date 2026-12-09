/// The aarch64 retired-instruction meter used by Tarwin's native-probe
/// enforcement (sections 27.2 and 30.2). One PMUv3 event counter of each CPU
/// is claimed for the life of the kernel composition, programmed to count
/// retired instructions only while that CPU is in the non-secure EL2 kernel,
/// and never lent to a profiling session. The counter free-runs in its
/// architectural 32-bit mode; this file owns discovery, exact programming and
/// the wrapping-aware widening of successive readings. Hook admission,
/// per-hit comparison and the profiling allocator's busy mask remain probe
/// composition.
public enum ArmInstructionMeterEvent {
  /// Architectural common event 0x08, instructions architecturally retired.
  public static let retiredInstructions: UInt64 = 0x08

  /// The exact event-type programming of the meter. EL1 and EL0 are excluded;
  /// a hit never runs in either, and user work must not consume its verified
  /// kernel instruction budget. NSH includes non-secure EL2, Tarwin's kernel
  /// mode. Interrupting kernel handlers are therefore included in a hit they
  /// interrupt, exactly as section 27.2 requires.
  public static let eventType: UInt64 = retiredInstructions
    | ArmPMU.excludeEL1 | ArmPMU.excludeEL0 | ArmPMU.includeEL2

  /// Event and filter bits whose exact read-back is ownership evidence.
  public static let eventTypeMask: UInt64 = 0xffff | (0xff << 24)
}

/// One local PMUv3 event counter usable as this CPU's instruction meter.
public struct ArmInstructionMeterCounter: Equatable, Sendable {
  /// Hardware event-counter number. The architected cycle counter is outside
  /// the event-counter namespace and is never the instruction meter.
  public let index: UInt8
  /// Shared indexed-counter width this CPU's PMU owners must publish.
  public let width: ArmPerformanceCounterWidth

  /// Discover the highest implemented general counter outside
  /// `reservedCounters` whose PMU can count retired instructions.
  /// `requiredWidth` is the shared indexed-counter policy: narrow may
  /// constrain long hardware, while long is refused when FEAT_PMUv3p5 is
  /// absent. Reserving
  /// the hard-lockup heartbeat counter is how the boot composition keeps the
  /// two machine-wide PMU owners disjoint; profiling ownership of the rest is
  /// still the probe scheduler's busy-mask composition.
  @_semantics("tarwin.context.any")
  public init?(
    debugFeature0: UInt64, control: UInt64, commonEventSupport0: UInt64,
    reservedCounters: UInt64,
    requiredWidth: ArmPerformanceCounterWidth? = nil
  ) {
    let version = (debugFeature0 >> 8) & 0xf
    let count = UInt8((control >> 11) & 0x1f)
    let supportedWidth = ArmPerformanceCounterWidth(pmuVersion: version)
    guard ArmPMU.architectedVersion(version), count > 0,
      commonEventSupport0 & (UInt64(1) << ArmInstructionMeterEvent.retiredInstructions) != 0,
      requiredWidth != .bits64 || supportedWidth == .bits64
    else { return nil }
    var candidate = count
    var selected: UInt8?
    while candidate != 0 {
      candidate -= 1
      if reservedCounters & (UInt64(1) << candidate) == 0 {
        selected = candidate
        break
      }
    }
    guard let selected else { return nil }
    index = selected
    width = requiredWidth ?? supportedWidth
  }

  @_semantics("tarwin.context.any")
  public var bit: UInt64 { UInt64(1) << index }
}

/// The per-CPU retired-instruction meter. `total` is the widened count since
/// `arm`; `lastRaw` is the counter's last 32-bit reading. Both are CPU-local
/// state: the owner must not migrate a use of this value between CPUs.
public struct ArmInstructionMeter: Equatable, Sendable {
  public let counter: ArmInstructionMeterCounter
  public private(set) var lastRaw: UInt64 = 0
  public private(set) var total: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init(counter: ArmInstructionMeterCounter) {
    self.counter = counter
  }

  /// The architectural forward distance between two counter readings in the
  /// published width. One wrap is exact. The enforcement contract keeps two
  /// readings of one hit far inside half the counter width, so the wrap
  /// cannot be ambiguous there; long-running absolute use still accumulates
  /// one exact wrapping difference at a time.
  @_semantics("tarwin.context.any")
  public static func advance(
    before: UInt64, after: UInt64, width: ArmPerformanceCounterWidth
  ) -> UInt64 {
    width.advance(before: before, after: after)
  }

  /// Discover and configure the calling CPU's meter counter without starting
  /// it. Nil means this CPU has no unreserved architected instruction counter
  /// whose security-significant writes can be proved. User-mode PMU access is
  /// disabled as part of that ownership. The meter does not use the overflow
  /// interrupt: both the counter enable and its interrupt enable must be
  /// clear before configuration succeeds.
  @_semantics("tarwin.context.any")
  public static func configure<M: ArmPerformanceMonitorMachine>(
    reservedCounters: UInt64,
    machine: inout M,
    requiredWidth: ArmPerformanceCounterWidth? = nil
  ) -> ArmInstructionMeter? {
    guard let counter = ArmInstructionMeterCounter(
      debugFeature0: machine.readDebugFeature0(), control: machine.readControl(),
      commonEventSupport0: machine.readCommonEventSupport0(), reservedCounters: reservedCounters,
      requiredWidth: requiredWidth)
    else { return nil }
    machine.writeUserEnable(0)
    machine.writeCounterEnableClear(counter.bit)
    machine.writeInterruptEnableClear(counter.bit)
    machine.writeOverflowClear(counter.bit)
    machine.writeEventType(counter.index, ArmInstructionMeterEvent.eventType)
    guard machine.readUserEnable() == 0,
      machine.readCounterEnable() & counter.bit == 0,
      machine.readInterruptEnable() & counter.bit == 0,
      machine.readEventType(counter.index) & ArmInstructionMeterEvent.eventTypeMask
        == ArmInstructionMeterEvent.eventType
    else { return nil }
    return ArmInstructionMeter(counter: counter)
  }

  @_semantics("tarwin.context.any")
  private func disableCounter<M: ArmPerformanceMonitorMachine>(_ machine: inout M) {
    machine.writeCounterEnableClear(counter.bit)
    machine.writeInterruptEnableClear(counter.bit)
    machine.writeOverflowClear(counter.bit)
  }

  /// Start the meter from zero on the calling CPU. The counter uses the same
  /// architectural width as every other indexed PMU owner on this CPU:
  /// sixty-four bits where FEAT_PMUv3p5 exists and thirty-two bits otherwise.
  /// Width is published before the counter write so a long initial value is
  /// not truncated by the legacy mode. Every ownership-significant write is
  /// read back; a write that did not take leaves the counter and its
  /// interrupt disabled and answers false.
  @_semantics("tarwin.context.any")
  public mutating func arm<M: ArmPerformanceMonitorMachine>(_ machine: inout M) -> Bool {
    disableCounter(&machine)
    machine.writeControl(counter.width.apply(toControl: machine.readControl()))
    guard counter.width.controlMatches(machine.readControl()) else { return false }
    machine.writeEventType(counter.index, ArmInstructionMeterEvent.eventType)
    guard machine.readEventType(counter.index) & ArmInstructionMeterEvent.eventTypeMask
      == ArmInstructionMeterEvent.eventType
    else { return false }
    machine.writeEventCounter(counter.index, 0)
    guard machine.readEventCounter(counter.index) & counter.width.mask == 0 else {
      disableCounter(&machine)
      return false
    }
    machine.writeOverflowClear(counter.bit)
    machine.writeInterruptEnableClear(counter.bit)
    guard machine.readInterruptEnable() & counter.bit == 0 else {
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
    machine.writeCounterEnableSet(counter.bit)
    guard machine.readCounterEnable() & counter.bit != 0 else {
      disableCounter(&machine)
      return false
    }
    lastRaw = 0
    total = 0
    return true
  }

  /// Read and widen the calling CPU's meter. Nil means the meter's exact
  /// ownership evidence is absent: the counter is disabled, its interrupt was
  /// enabled, the global mode changed or its event programming no longer
  /// matches. Nothing then advances `total`, so a failed read cannot be
  /// mistaken for a zero-cost hit.
  @_semantics("tarwin.context.any")
  public mutating func read<M: ArmPerformanceMonitorMachine>(_ machine: inout M) -> UInt64? {
    guard machine.readCounterEnable() & counter.bit != 0,
      machine.readInterruptEnable() & counter.bit == 0,
      machine.readEventType(counter.index) & ArmInstructionMeterEvent.eventTypeMask
        == ArmInstructionMeterEvent.eventType,
      machine.readControl() & ArmPMU.controlEnable != 0,
      counter.width.controlMatches(machine.readControl())
    else { return nil }
    let raw = machine.readEventCounter(counter.index) & counter.width.mask
    total &+= Self.advance(before: lastRaw, after: raw, width: counter.width)
    lastRaw = raw
    return total
  }
}
