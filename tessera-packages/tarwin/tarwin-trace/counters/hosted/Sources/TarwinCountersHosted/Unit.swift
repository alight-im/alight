import TarwinArchHostedMachine
import TarwinCounters

// §28.3 on the hosted machine. `HostedPerformanceUnit` has the members of
// `CounterHardware` in the port's own types; this converts the selection
// going in and the sample coming out, and nothing else.

/// The performance monitoring unit of the hosted CPU the caller executes
/// for, as the counters drive it.
public struct HostedCounterUnit: CounterHardware {
  var unit: HostedPerformanceUnit

  public init(machine: HostedMachine) { unit = HostedPerformanceUnit(machine: machine) }

  /// The hosted unit's event for a selection. A raw selection names the
  /// unit's own event number, which on this unit is the number of a
  /// `HostedPerformanceEvent`; any other raw number is an event the unit
  /// cannot count.
  public static func event(_ selection: CounterSelection) -> HostedPerformanceEvent? {
    switch selection.event {
    case .cycles: return .cycles
    case .instructions: return .instructions
    case .branches: return .branches
    case .branchMisses: return .branchMisses
    case .cacheReferences: return .cacheReferences
    case .cacheMisses: return .cacheMisses
    case .raw:
      guard selection.raw <= UInt64(UInt8.max) else { return nil }
      return HostedPerformanceEvent(rawValue: UInt8(selection.raw))
    }
  }

  public var slots: UInt8 { unit.slots }
  public var overflowInterrupt: Bool { unit.overflowInterrupt }
  public func width(_ slot: UInt8) -> UInt8 { unit.width(slot) }

  public mutating func claim(_ selection: CounterSelection, busy: UInt64) -> UInt8? {
    guard let event = HostedCounterUnit.event(selection) else { return nil }
    return unit.claim(event, user: selection.user, kernel: selection.kernel, busy: busy)
  }

  public mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool) {
    unit.start(slot, value: value, interrupt: interrupt)
  }
  public mutating func stop(_ slot: UInt8) { unit.stop(slot) }
  public func read(_ slot: UInt8) -> UInt64 { unit.read(slot) }
  public mutating func overflowed() -> UInt64 { unit.overflowed() }
  public mutating func release(_ slot: UInt8) { unit.release(slot) }

  /// The extension takes the sampling only when the records it writes can
  /// say what recorded them: its description's source has to be one of the
  /// sample record's backends. With any other source the counter's
  /// interrupt samples, as on a unit without an extension.
  public mutating func detachSampling(
    _ slot: UInt8, _ selection: CounterSelection, remaining: UInt64
  ) -> Bool {
    let machine = unit.machine
    guard let cpu = machine.currentCPU,
      let source = machine.performanceUnit(cpu: cpu)?.profiling?.source,
      PreciseSource(rawValue: source) != nil
    else { return false }
    return unit.detachSampling(slot, period: selection.period, remaining: remaining)
  }

  public mutating func endSampling(_ slot: UInt8) { unit.endSampling(slot) }
  public mutating func sampled() -> UInt64 { unit.sampled() }

  public mutating func takeSample(_ slot: UInt8) -> PreciseSample? {
    // The extension's source is fixed while it samples for a slot and
    // `detachSampling` admitted it, so every record converts.
    while let sample = unit.takeSample(slot) {
      guard let source = PreciseSource(rawValue: sample.source) else { continue }
      return PreciseSample(
        source: source, pc: sample.pc, kernel: sample.kernel, address: sample.address,
        latency: sample.latency)
    }
    return nil
  }

  /// Samples the calling CPU's extension took and could not record because
  /// its buffer was full. They are no session's samples.
  public var lostSamples: UInt64 { unit.droppedSampleCount }
}
