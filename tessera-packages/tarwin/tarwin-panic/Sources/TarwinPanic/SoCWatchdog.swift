// Tarwin §30.2.1: "the SoC's" watchdog. The watchdog block found in most
// SoCs without an Arm generic watchdog, RISC-V ones included, is the
// Synopsys DesignWare APB watchdog. It counts its own clock down from one
// of sixteen selectable periods, is restarted by writing a key, and resets
// the machine on expiry, either at once or after first raising an
// interrupt and counting one more period. Once enabled most instances
// cannot be disabled until reset.
//
// What an instance can do is fixed when the SoC is built and reported by
// its parameter registers. The driver reads them and refuses an instance it
// cannot drive to the timeout it is asked for, rather than writing a
// register and hoping: timeout selections that truncate in the counter,
// user-period tables contradicted by component limits, initial counts that
// cannot cover the policy and response modes that cannot be programmed are
// all evidence against arming the watchdog.

/// The sixteen selectable periods of an instance built with its own
/// period table, in clock ticks, as the firmware describes them.
public struct SoCWatchdogPeriods: Sendable {
  private var ticks:
    (
      UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32,
      UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

  @_semantics("tarwin.context.any")
  public static var count: Int { 16 }

  /// The periods of an instance built with the fixed table: 2^(16 + index).
  @_semantics("tarwin.context.any")
  public static var fixed: SoCWatchdogPeriods {
    var periods = SoCWatchdogPeriods()
    var index = 0
    while index < count {
      periods[index] = 1 << UInt32(16 + index)
      index += 1
    }
    return periods
  }

  /// A firmware-described table. Nil when any period is zero.
  @_semantics("tarwin.context.any")
  public init?(_ period: (Int) -> UInt32) {
    var index = 0
    while index < SoCWatchdogPeriods.count {
      let value = period(index)
      guard value > 0 else { return nil }
      self[index] = value
      index += 1
    }
  }
  @_semantics("tarwin.context.any")
  private init() {}

  public internal(set) subscript(index: Int) -> UInt32 {
    // Invariant: a homogeneous tuple of sixteen UInt32 is laid out as an
    // array of them, and the index was just checked.
    @_semantics("tarwin.context.any")
    get {
      precondition(index >= 0 && index < SoCWatchdogPeriods.count)
      return withUnsafeBytes(of: ticks) { unsafe $0.load(fromByteOffset: index * 4, as: UInt32.self) }
    }
    // Invariant: as for the getter.
    @_semantics("tarwin.context.any")
    set {
      precondition(index >= 0 && index < SoCWatchdogPeriods.count)
      withUnsafeMutableBytes(of: &ticks) {
        unsafe $0.baseAddress.unsafelyUnwrapped.storeBytes(
          of: newValue, toByteOffset: index * 4, as: UInt32.self)
      }
    }
  }
}

public struct SoCWatchdog<IO: WatchdogRegisterIO & ~Copyable>: PlatformWatchdog, ~Copyable {
  private enum Register {
    @_semantics("tarwin.context.any")
    static var control: UInt64 { 0x00 }
    @_semantics("tarwin.context.any")
    static var period: UInt64 { 0x04 }
    @_semantics("tarwin.context.any")
    static var restart: UInt64 { 0x0c }
    @_semantics("tarwin.context.any")
    static var userTimeoutMaximum: UInt64 { 0xe4 }
    @_semantics("tarwin.context.any")
    static var initialUserTimeoutMaximum: UInt64 { 0xe8 }
    @_semantics("tarwin.context.any")
    static var counterReset: UInt64 { 0xf0 }
    @_semantics("tarwin.context.any")
    static var parameters: UInt64 { 0xf4 }
    @_semantics("tarwin.context.any")
    static var type: UInt64 { 0xfc }
  }
  private enum Control {
    @_semantics("tarwin.context.any")
    static var enable: UInt32 { 1 }
    @_semantics("tarwin.context.any")
    static var interruptFirst: UInt32 { 2 }
  }
  private enum Parameter {
    @_semantics("tarwin.context.any")
    static var defaultInterruptFirst: UInt32 { 1 << 1 }
    /// WDT_DUAL_TOP: the timeout register has an initial-period field at
    /// bits 7:4 in addition to the restart period at bits 3:0.
    @_semantics("tarwin.context.any")
    static var dualTimeoutPeriods: UInt32 { 1 << 2 }
    /// WDT_HC_TOP: the timeout selections cannot be programmed away from
    /// the hard-coded reset values.
    @_semantics("tarwin.context.any")
    static var timeoutSelectionFixed: UInt32 { 1 << 5 }
    /// WDT_HC_RMOD: the response mode cannot be programmed away from the
    /// default recorded in `defaultInterruptFirst`.
    @_semantics("tarwin.context.any")
    static var responseFixed: UInt32 { 1 << 3 }
    /// WDT_USE_FIX_TOP: the sixteen periods are the architectural powers of
    /// two rather than values firmware must describe.
    @_semantics("tarwin.context.any")
    static var fixedPeriods: UInt32 { 1 << 6 }
    /// Bits the architecture reserves in the parameter register. A nonzero
    /// bit is a different register format, not evidence this driver can use.
    @_semantics("tarwin.context.any")
    static var reserved: UInt32 { 0xe000_e000 }
  }
  @_semantics("tarwin.context.any")
  private static var componentType: UInt32 { 0x4457_0120 }
  @_semantics("tarwin.context.any")
  private static var restartKey: UInt32 { 0x76 }

  private var io: IO
  private let base: UInt64
  /// The watchdog's clock, ticks per second.
  public let clockHertz: UInt32
  private let periods: SoCWatchdogPeriods
  /// The initial-period table of a custom dual-timeout instance. Fixed
  /// instances use the architectural powers of two for both periods. A
  /// single-timeout instance has no initial table at all.
  private let initialPeriods: SoCWatchdogPeriods?
  /// The largest value the counter itself can hold, from the component's
  /// `CP_WDT_CNT_RST` evidence. A nominally longer timeout period does not
  /// count as available: the hardware would truncate the value loaded into
  /// the counter and could reset earlier than the driver promised.
  private let maximumCount: UInt32
  /// Whether the timeout register carries a separate initial period in its
  /// high nibble (`WDT_DUAL_TOP`). Both nibbles are always programmed from
  /// the driver's chosen periods, so no firmware-inherited short initial
  /// count can fire before the driver's first restart.
  public let hasInitialTimeoutPeriod: Bool
  /// Whether writes to the timeout selection are ignored because the SoC
  /// hard-wired it. A hard-wired initial and restart selection need not be
  /// the same; each is judged by the time it actually counts.
  public let hasFixedTimeoutSelection: Bool
  /// The instance always raises an interrupt first and resets one period
  /// later: the time to reset is two periods.
  public let resetsOnSecondExpiry: Bool

  /// Nil when the block at `base` does not identify itself as this
  /// watchdog, the clock rate is unknown, the counter's reset-count evidence
  /// is absent, the component evidence contradicts a firmware-described
  /// period table, or the instance was built with its own period table and
  /// the firmware supplied none. A custom dual-timeout instance needs both
  /// period tables: one index can select different initial and restart
  /// counts in that hardware.
  ///
  /// - Parameters:
  ///   - described: The sixteen restart-period counts of a custom instance,
  ///     in watchdog-clock ticks. Ignored for an instance built with the
  ///     fixed architectural table.
  ///   - describedInitial: The sixteen initial-period counts of a custom
  ///     dual-timeout instance. It is required there because the initial
  ///     count is in force until the first restart, and ignored otherwise.
  @_semantics("tarwin.context.any")
  public init?(
    io: consuming IO, base: UInt64, clockHertz: UInt32, periods described: SoCWatchdogPeriods? = nil,
    initialPeriods describedInitial: SoCWatchdogPeriods? = nil
  ) {
    guard clockHertz > 0 else { return nil }
    var io = io
    guard io.read(space: 0, address: base + Register.type, width: 4) == SoCWatchdog.componentType
    else { return nil }
    let parameters = io.read(space: 0, address: base + Register.parameters, width: 4)
    // APB data width is bits 9:8; zero, one and two mean 8, 16 and 32 bits.
    // Three is reserved, as are the register's reserved fields.
    guard parameters & Parameter.reserved == 0, (parameters >> 8) & 3 != 3 else { return nil }
    let counterReset = io.read(space: 0, address: base + Register.counterReset, width: 4)
    guard counterReset != 0 else { return nil }
    let dual = parameters & Parameter.dualTimeoutPeriods != 0
    let table: SoCWatchdogPeriods
    let initialTable: SoCWatchdogPeriods?
    if parameters & Parameter.fixedPeriods != 0 {
      // Firmware may redundantly describe a fixed instance; the
      // architectural powers of two are authoritative either way.
      table = .fixed
      initialTable = dual ? .fixed : nil
    } else {
      guard let described, !dual || describedInitial != nil else { return nil }
      let userMaximum = io.read(space: 0, address: base + Register.userTimeoutMaximum, width: 4)
      let initialMaximum = io.read(space: 0, address: base + Register.initialUserTimeoutMaximum, width: 4)
      guard userMaximum != 0, !dual || initialMaximum != 0 else { return nil }
      var index = 0
      while index < SoCWatchdogPeriods.count {
        guard described[index] <= userMaximum else { return nil }
        if dual, let describedInitial {
          guard describedInitial[index] <= initialMaximum else { return nil }
        }
        index += 1
      }
      table = described
      initialTable = dual ? describedInitial : nil
    }
    periods = table
    initialPeriods = initialTable
    maximumCount = counterReset
    hasInitialTimeoutPeriod = dual
    hasFixedTimeoutSelection = parameters & Parameter.timeoutSelectionFixed != 0
    resetsOnSecondExpiry =
      parameters & Parameter.responseFixed != 0
      && parameters & Parameter.defaultInterruptFirst != 0
    self.base = base
    self.clockHertz = clockHertz
    self.io = io
  }

  /// Time from a restart to the reset with period `index` selected, or nil
  /// when that nominal count cannot be represented by the counter. A period
  /// the counter truncates is never treated as a long timeout.
  @_semantics("tarwin.context.any")
  private func timeout(_ index: Int) -> UInt64? {
    timeout(of: periods[index])
  }

  /// The time the initial period at the same index can be trusted to count.
  /// The architecture does not give the driver enough evidence to assume
  /// how an interrupt-first expiry wraps before the first kick, so only one
  /// initial count is ever credited even when a restart period counts twice.
  @_semantics("tarwin.context.any")
  private func initialTimeout(_ index: Int) -> UInt64? {
    guard let initialPeriods else { return nil }
    let count = initialPeriods[index]
    guard count <= maximumCount else { return nil }
    return UInt64(count) * 1_000_000_000 / UInt64(clockHertz)
  }

  @_semantics("tarwin.context.any")
  private func timeout(of count: UInt32) -> UInt64? {
    guard count <= maximumCount else { return nil }
    // At most 2^32 ticks, twice, times 10^9: fits in 64 bits.
    return UInt64(count) * (resetsOnSecondExpiry ? 2 : 1) * 1_000_000_000
      / UInt64(clockHertz)
  }

  // MARK: PlatformWatchdog

  @_semantics("tarwin.context.any")
  public var maximumTimeoutNanoseconds: UInt64 {
    var longest: UInt64 = 0
    var longestInitial: UInt64 = 0
    var index = 0
    while index < SoCWatchdogPeriods.count {
      if let candidate = timeout(index) {
        longest = max(longest, candidate)
      }
      if hasInitialTimeoutPeriod, let initial = initialTimeout(index) {
        longestInitial = max(longestInitial, initial)
      }
      index += 1
    }
    return hasInitialTimeoutPeriod ? min(longest, longestInitial) : longest
  }

  @_semantics("tarwin.context.any")
  public mutating func start(timeoutNanoseconds: UInt64) -> Bool {
    guard timeoutNanoseconds > 0 else { return false }
    // The shortest representable period that is not shorter than asked: the
    // machine must never be reset earlier than the policy says.
    var chosen = -1
    var chosenTimeout: UInt64 = .max
    var chosenInitial = -1
    var chosenInitialTimeout: UInt64 = .max
    var index = 0
    while index < SoCWatchdogPeriods.count {
      if let candidate = timeout(index), candidate >= timeoutNanoseconds,
        candidate < chosenTimeout
      {
        chosen = index
        chosenTimeout = candidate
      }
      if hasInitialTimeoutPeriod, let initial = initialTimeout(index),
        initial >= timeoutNanoseconds, initial < chosenInitialTimeout
      {
        chosenInitial = index
        chosenInitialTimeout = initial
      }
      index += 1
    }
    guard chosen >= 0, !hasInitialTimeoutPeriod || chosenInitial >= 0 else { return false }

    // Program both the restart period (TOP) and, on a dual-timeout
    // instance, the initial period (TOPINIT). Firmware may have left any
    // state in either field; preserving it can make the first count far
    // shorter than the watchdog timeout being armed. Reserved bits are
    // written zero rather than inherited. The fixed architectural table
    // makes the two selections the same index, the duplicated-nibble
    // encoding Linux and U-Boot use; custom tables can need different
    // indices and are programmed independently.
    let selection = UInt32(chosen)
    let initialSelection: UInt32 = hasInitialTimeoutPeriod ? UInt32(chosenInitial) : 0
    let encoded = selection | (initialSelection << 4)
    io.write(space: 0, address: base + Register.period, width: 4, encoded)
    // Some instances are built with one period; believe what reads back.
    // A hard-coded longer period is acceptable because it still cannot
    // reset early, but a shorter one, bits outside the architectural
    // selection fields or a dual-timeout initial period that did not take
    // the write are not a watchdog armed for the promised time.
    let evidence = io.read(space: 0, address: base + Register.period, width: 4)
    let architecturalBits: UInt32 = hasInitialTimeoutPeriod ? 0xff : 0xf
    guard evidence & ~architecturalBits == 0 else { return false }
    let selected = Int(evidence & 0xf)
    guard let selectedTimeout = timeout(selected), selectedTimeout >= timeoutNanoseconds else {
      return false
    }
    if hasInitialTimeoutPeriod {
      let initialSelected = Int((evidence >> 4) & 0xf)
      // Programmable hardware must have taken the initial-selection write:
      // a stale shorter initial count could fire before the first restart. On
      // hard-wired hardware the two selections may legitimately differ;
      // what matters is that the initial count actually selected also
      // covers the policy.
      if !hasFixedTimeoutSelection {
        guard initialSelected == Int(initialSelection) else { return false }
      }
      guard let initial = initialTimeout(initialSelected), initial >= timeoutNanoseconds else {
        return false
      }
    }

    // Restart once before enabling, as Linux does, for instances that load
    // the counter even while disabled; restart again after enabling for
    // those whose first kick is the one the manual sequence describes. The
    // second write is never harmful: both restarts use the same period.
    io.write(space: 0, address: base + Register.restart, width: 4, SoCWatchdog.restartKey)
    var control = io.read(space: 0, address: base + Register.control, width: 4)
    control |= Control.enable
    if !resetsOnSecondExpiry { control &= ~Control.interruptFirst }
    io.write(space: 0, address: base + Register.control, width: 4, control)
    // A new period takes effect at the next restart.
    io.write(space: 0, address: base + Register.restart, width: 4, SoCWatchdog.restartKey)
    let now = io.read(space: 0, address: base + Register.control, width: 4)
    guard now & Control.enable != 0 else { return false }
    // An instance that kept the interrupt-first response although its
    // parameters said it could be changed would reset a period late.
    return (now & Control.interruptFirst != 0) == resetsOnSecondExpiry
  }

  @_semantics("tarwin.context.any")
  public mutating func service() -> Bool {
    io.write(space: 0, address: base + Register.restart, width: 4, SoCWatchdog.restartKey)
    return io.read(space: 0, address: base + Register.control, width: 4) & Control.enable != 0
  }

  /// Most instances cannot be disabled once enabled; the register says
  /// which kind this is.
  @_semantics("tarwin.context.any")
  public mutating func stop() -> Bool {
    let control = io.read(space: 0, address: base + Register.control, width: 4)
    guard control & Control.enable != 0 else { return true }
    io.write(space: 0, address: base + Register.control, width: 4, control & ~Control.enable)
    return io.read(space: 0, address: base + Register.control, width: 4) & Control.enable == 0
  }
}
