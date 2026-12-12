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
  /// Slots owned for the life of the machine composition by another
  /// CPU-local consumer, one bit per slot. The hard-lockup watchdog is such
  /// an owner where its source is a performance counter. A unit with no
  /// external owner reports zero; a unit that does have one must never offer
  /// the slot from `claim` nor acknowledge its overflow as profiling
  /// evidence. `CpuCounters` also places this mask in the `busy` evidence it
  /// passes, so a session or the probe meter cannot steal the slot even if
  /// the machine is composed through a backend that merely reports it.
  var externallyReservedSlots: UInt64 { get }
  /// Whether a counter can interrupt when it overflows. Without it nothing
  /// can sample and only a 64-bit counter can count.
  var overflowInterrupt: Bool { get }
  /// Bits of counter `slot`.
  func width(_ slot: UInt8) -> UInt8
  /// Choose a counter outside `busy` that can count `selection` and program
  /// its event and privilege filter, leaving it stopped. Nil when the unit
  /// cannot count the event or every counter able to is busy.
  /// `busy` also holds the counters
  /// the session was offered and cannot use (too narrow to count unseen on
  /// a unit without an overflow interrupt), so a unit whose counters differ
  /// is asked again until it offers one that fits or has none left.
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

  // Statistical profiling (§28.3: Arm SPE, Intel PEBS, AMD IBS, "used
  // where present"). A unit without one keeps the defaults below.

  /// Hand the sampling of the session on `slot` (claimed, not yet started)
  /// to an extension that samples by itself, apart from the counter, with
  /// `remaining` events left of the session's current period. True when the
  /// extension took it: the counter then only counts, and the samples come
  /// through `sampled` and `takeSample`. False when there is no such
  /// extension, it cannot sample this selection or it is taken; the
  /// counter's overflow is then the sample.
  mutating func detachSampling(
    _ slot: UInt8, _ selection: CounterSelection, remaining: UInt64
  ) -> Bool
  /// Stop what `detachSampling` started for `slot`. Samples recorded and
  /// not taken are lost.
  mutating func endSampling(_ slot: UInt8)
  /// The slots whose detached extension has recorded samples, acknowledged
  /// so that its interrupt is no longer asserted.
  mutating func sampled() -> UInt64
  /// The next sample the unit's extension recorded for `slot`, after
  /// `sampled` named the slot; nil when there is none left, which lets the
  /// extension sample again.
  mutating func takeSample(_ slot: UInt8) -> PreciseSample?
}

/// Which extension recorded a sample. The numbers are those of the sample
/// record's backend field.
public enum PreciseSource: UInt8, Sendable {
  case armSPE = 3
  case intelPEBS = 4
  case amdIBS = 5
}

/// What a statistical profiling extension recorded about one sampled
/// operation: where it was, not where the interrupt found the CPU.
public struct PreciseSample: Sendable, Equatable {
  public let source: PreciseSource
  /// The address of the sampled instruction.
  public let pc: UInt64
  /// Whether it ran in the kernel.
  public let kernel: Bool
  /// The virtual address of the data it read or wrote, zero when it
  /// touched none or the extension did not record it.
  public let address: UInt64
  /// How long the operation took, in the extension's own unit (cycles),
  /// zero when not recorded.
  public let latency: UInt64

  public init(source: PreciseSource, pc: UInt64, kernel: Bool, address: UInt64 = 0, latency: UInt64 = 0) {
    self.source = source
    self.pc = pc
    self.kernel = kernel
    self.address = address
    self.latency = latency
  }
}

extension CounterHardware where Self: ~Copyable {
  public var externallyReservedSlots: UInt64 { 0 }

  public mutating func detachSampling(
    _ slot: UInt8, _ selection: CounterSelection, remaining: UInt64
  ) -> Bool { false }
  public mutating func endSampling(_ slot: UInt8) {}
  public mutating func sampled() -> UInt64 { 0 }
  public mutating func takeSample(_ slot: UInt8) -> PreciseSample? { nil }
}
