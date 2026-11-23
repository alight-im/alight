// §28.3 "CPU performance counters". What a session counts, in terms every
// architecture's unit can answer. A backend translates an event to its own
// encoding and says so when its hardware cannot count it.

/// The events common to the three architectures, and `raw`: the unit's own
/// event number, for everything else a processor documents.
public enum CounterEvent: UInt8, Sendable {
  case cycles = 1
  case instructions = 2
  case branches = 3
  case branchMisses = 4
  case cacheReferences = 5
  case cacheMisses = 6
  case raw = 255
}

/// Whose counters a session reads (§28.3: a thread or a process for its
/// owner, the whole system with the `Debug` resource).
public enum CounterTargetScope: UInt8, Sendable {
  case thread = 1
  case process = 2
  case system = 3
}

/// One session's request to the hardware.
public struct CounterSelection: Sendable, Equatable {
  public let event: CounterEvent
  /// The unit's event number when `event` is `raw`, zero otherwise.
  public let raw: UInt64
  /// Count while the CPU runs user code.
  public let user: Bool
  /// Count while the CPU runs kernel code.
  public let kernel: Bool
  /// Zero counts only. Otherwise the counter interrupts every `period`
  /// events and the session takes one sample each time.
  public let period: UInt64

  /// The shortest sampling period accepted. A shorter one would let a
  /// session spend the CPU in its own overflow interrupts.
  public static let minimumPeriod: UInt64 = 4096
  /// The longest: a period every counter of at least 32 bits can hold in
  /// its upper half.
  public static let maximumPeriod: UInt64 = 1 << 31

  public init?(
    event: CounterEvent, raw: UInt64 = 0, user: Bool = true, kernel: Bool = false,
    period: UInt64 = 0
  ) {
    guard user || kernel, event == .raw || raw == 0,
      period == 0
        || (period >= CounterSelection.minimumPeriod && period <= CounterSelection.maximumPeriod)
    else { return nil }
    self.event = event
    self.raw = raw
    self.user = user
    self.kernel = kernel
    self.period = period
  }

  /// A thread or process session is its owner's view of its own code: it
  /// counts user mode only. Kernel-mode counts say what the kernel did on
  /// behalf of everything else on the CPU (interrupts, other processes'
  /// completions), which only a holder of `Debug` may see.
  public func allowed(in scope: CounterTargetScope) -> Bool {
    scope == .system || !kernel
  }

  /// The selection as the session calls carry it: the event in bits 0 to
  /// 7, user in bit 8, kernel in bit 9, every other bit zero.
  public var word: UInt64 {
    UInt64(event.rawValue) | (user ? 1 << 8 : 0) | (kernel ? 1 << 9 : 0)
  }

  public init?(word: UInt64, raw: UInt64, period: UInt64) {
    guard word >> 10 == 0, let event = CounterEvent(rawValue: UInt8(truncatingIfNeeded: word))
    else { return nil }
    self.init(
      event: event, raw: raw, user: word & (1 << 8) != 0, kernel: word & (1 << 9) != 0,
      period: period)
  }
}

/// One CPU's performance monitoring unit. Every call is made on that CPU
/// with interrupts masked; a counter is named by its slot, below `slots`.
public protocol CounterHardware: ~Copyable {
  /// Counters this unit has, at most 64.
  var slots: UInt8 { get }
  /// Whether a counter can interrupt when it overflows. Without it nothing
  /// can sample and only a 64-bit counter can count.
  var overflowInterrupt: Bool { get }
  /// Bits of counter `slot`.
  func width(_ slot: UInt8) -> UInt8
  /// Choose a counter outside `busy` that can count `selection` and program
  /// its event and privilege filter, leaving it stopped. Nil when the unit
  /// cannot count the event or every counter able to is busy.
  mutating func claim(_ selection: CounterSelection, busy: UInt64) -> UInt8?
  /// Load `value` into the counter and let it run, interrupting on overflow
  /// when `interrupt`.
  mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool)
  /// Stop the counter. Its value stays readable.
  mutating func stop(_ slot: UInt8)
  /// The counter's value, within its width.
  func read(_ slot: UInt8) -> UInt64
  /// The counters that overflowed since the last call, one bit per slot,
  /// acknowledged so that the interrupt is no longer asserted for them.
  mutating func overflowed() -> UInt64
  /// Give a claimed, stopped counter back.
  mutating func release(_ slot: UInt8)
}
