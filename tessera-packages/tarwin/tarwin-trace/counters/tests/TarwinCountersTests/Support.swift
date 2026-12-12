import Testing

@testable import TarwinCounters

/// A session table on aligned memory of its own.
final class Table {
  let memory: UnsafeMutableRawBufferPointer
  let sessions: CounterSessions

  init?(capacity: UInt64) {
    guard let bytes = CounterSessions.regionBytes(capacity: capacity) else { return nil }
    memory = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 64)
    guard let sessions = CounterSessions(region: memory, capacity: capacity) else {
      memory.deallocate()
      return nil
    }
    self.sessions = sessions
  }
  deinit { memory.deallocate() }
}

/// What a CPU is doing while events happen on it.
enum Mode { case user, kernel }

/// A unit with `count` identical counters of `bits` bits, driven by the
/// test: `run` makes every started counter whose filter admits the mode
/// advance, and records an overflow when one wraps.
final class ModelUnit {
  struct Counter {
    var selection: CounterSelection?
    var value: UInt64 = 0
    var running = false
    var interrupt = false
  }
  var counters: [Counter]
  let bits: UInt8
  let canInterrupt: Bool
  var pending: UInt64 = 0
  var starts = 0

  init(count: Int, bits: UInt8, canInterrupt: Bool = true) {
    counters = Array(repeating: Counter(), count: count)
    self.bits = bits
    self.canInterrupt = canInterrupt
  }

  var mask: UInt64 { bits >= 64 ? ~0 : (1 << UInt64(bits)) - 1 }

  /// `events` of each kind happen. True when a counter that interrupts
  /// overflowed, as the interrupt line would say.
  @discardableResult
  func run(_ events: UInt64, _ mode: Mode, only event: CounterEvent? = nil) -> Bool {
    var raised = false
    for index in counters.indices {
      guard counters[index].running, let selection = counters[index].selection,
        mode == .user ? selection.user : selection.kernel,
        event == nil || event == selection.event
      else { continue }
      let before = counters[index].value
      let after = (before &+ events) & mask
      counters[index].value = after
      if after < before || (bits < 64 && events > mask - before) {
        pending |= 1 << UInt64(index)
        if counters[index].interrupt { raised = true }
      }
    }
    return raised
  }
}

struct ModelHardware: CounterHardware {
  let unit: ModelUnit
  let externallyReservedSlots: UInt64

  init(unit: ModelUnit, externallyReservedSlots: UInt64 = 0) {
    self.unit = unit
    self.externallyReservedSlots = externallyReservedSlots
  }

  var slots: UInt8 { UInt8(unit.counters.count) }
  var overflowInterrupt: Bool { unit.canInterrupt }
  func width(_ slot: UInt8) -> UInt8 { unit.bits }
  mutating func claim(_ selection: CounterSelection, busy: UInt64) -> UInt8? {
    for index in unit.counters.indices where busy & (1 << UInt64(index)) == 0 {
      unit.counters[index].selection = selection
      return UInt8(index)
    }
    return nil
  }
  mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool) {
    unit.counters[Int(slot)].value = value & unit.mask
    unit.counters[Int(slot)].running = true
    unit.counters[Int(slot)].interrupt = interrupt
    unit.pending &= ~(1 << UInt64(slot))
    unit.starts += 1
  }
  mutating func stop(_ slot: UInt8) { unit.counters[Int(slot)].running = false }
  func read(_ slot: UInt8) -> UInt64 { unit.counters[Int(slot)].value }
  mutating func overflowed() -> UInt64 {
    let pending = unit.pending
    unit.pending = 0
    return pending
  }
  mutating func release(_ slot: UInt8) { unit.counters[Int(slot)] = ModelUnit.Counter() }
}

func selection(
  _ event: CounterEvent, raw: UInt64 = 0, user: Bool = true, kernel: Bool = false,
  period: UInt64 = 0
) throws -> CounterSelection {
  try #require(
    CounterSelection(event: event, raw: raw, user: user, kernel: kernel, period: period))
}
