// Tarwin §30.2.1: "the SoC's" watchdog. The watchdog block found in most
// SoCs without an Arm generic watchdog, RISC-V ones included, is the
// Synopsys DesignWare APB watchdog. It counts its own clock down from one
// of sixteen selectable periods, is restarted by writing a key, and resets
// the machine on expiry, either at once or after first raising an
// interrupt and counting one more period. Once enabled most instances
// cannot be disabled until reset.
//
// What an instance can do is fixed when the SoC is built and reported by
// its parameter register. The driver reads it and refuses an instance it
// cannot drive to the timeout it is asked for, rather than writing a
// register and hoping.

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
    @_semantics("tarwin.context.any")
    static var responseFixed: UInt32 { 1 << 3 }
    @_semantics("tarwin.context.any")
    static var fixedPeriods: UInt32 { 1 << 6 }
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
  /// The instance always raises an interrupt first and resets one period
  /// later: the time to reset is two periods.
  public let resetsOnSecondExpiry: Bool

  /// Nil when the block at `base` does not identify itself as this
  /// watchdog, the clock rate is unknown, or the instance was built with
  /// its own period table and the firmware supplied none.
  @_semantics("tarwin.context.any")
  public init?(
    io: consuming IO, base: UInt64, clockHertz: UInt32, periods described: SoCWatchdogPeriods? = nil
  ) {
    guard clockHertz > 0 else { return nil }
    var io = io
    guard io.read(space: 0, address: base + Register.type, width: 4) == SoCWatchdog.componentType
    else { return nil }
    let parameters = io.read(space: 0, address: base + Register.parameters, width: 4)
    let table: SoCWatchdogPeriods
    if parameters & Parameter.fixedPeriods != 0 {
      table = .fixed
    } else if let described {
      table = described
    } else {
      return nil
    }
    periods = table
    resetsOnSecondExpiry =
      parameters & Parameter.responseFixed != 0
      && parameters & Parameter.defaultInterruptFirst != 0
    self.base = base
    self.clockHertz = clockHertz
    self.io = io
  }

  /// Time from a restart to the reset with period `index` selected.
  @_semantics("tarwin.context.any")
  private func timeout(_ index: Int) -> UInt64 {
    // Under 2^32 ticks, twice, times 10^9: fits in 64 bits.
    UInt64(periods[index]) * (resetsOnSecondExpiry ? 2 : 1) * 1_000_000_000
      / UInt64(clockHertz)
  }

  // MARK: PlatformWatchdog

  @_semantics("tarwin.context.any")
  public var maximumTimeoutNanoseconds: UInt64 {
    var longest: UInt64 = 0
    var index = 0
    while index < SoCWatchdogPeriods.count {
      longest = max(longest, timeout(index))
      index += 1
    }
    return longest
  }

  @_semantics("tarwin.context.any")
  public mutating func start(timeoutNanoseconds: UInt64) -> Bool {
    guard timeoutNanoseconds > 0 else { return false }
    // The shortest period that is not shorter than asked: the machine must
    // never be reset earlier than the policy says.
    var chosen = -1
    var index = 0
    while index < SoCWatchdogPeriods.count {
      let candidate = timeout(index)
      if candidate >= timeoutNanoseconds, chosen < 0 || candidate < timeout(chosen) {
        chosen = index
      }
      index += 1
    }
    guard chosen >= 0 else { return false }

    let selection = io.read(space: 0, address: base + Register.period, width: 4)
    io.write(
      space: 0, address: base + Register.period, width: 4,
      selection & ~0xf | UInt32(chosen))
    // Some instances are built with one period; believe what reads back.
    let selected = Int(io.read(space: 0, address: base + Register.period, width: 4) & 0xf)
    guard timeout(selected) >= timeoutNanoseconds else { return false }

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
