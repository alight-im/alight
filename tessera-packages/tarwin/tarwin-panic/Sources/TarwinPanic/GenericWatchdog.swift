// Tarwin §30.2.1: the Arm generic watchdog. It has two register frames: the
// refresh frame, where any write restarts the countdown, and the control
// frame, holding the enable bit and the offset the countdown is loaded
// with. The watchdog counts the system counter. Its first expiry raises a
// signal the kernel does not use; the second, one more offset later,
// resets the machine. The time to reset is therefore two offsets.

/// The Arm generic watchdog as the kernel's hardware watchdog. Registers
/// are reached through `WatchdogRegisterIO` in the memory space, 4 bytes
/// wide; the composition maps both frames before use.
public struct GenericWatchdog<IO: WatchdogRegisterIO & ~Copyable>: PlatformWatchdog, ~Copyable {
  private enum Register {
    @_semantics("tarwin.context.any")
    static var refresh: UInt64 { 0x000 }
    @_semantics("tarwin.context.any")
    static var control: UInt64 { 0x000 }
    @_semantics("tarwin.context.any")
    static var offsetLow: UInt64 { 0x008 }
    @_semantics("tarwin.context.any")
    static var offsetHigh: UInt64 { 0x00c }
    @_semantics("tarwin.context.any")
    static var identification: UInt64 { 0xfcc }
  }
  private enum Control {
    @_semantics("tarwin.context.any")
    static var enable: UInt32 { 1 }
    @_semantics("tarwin.context.any")
    static var secondExpiry: UInt32 { 4 }
  }

  private var io: IO
  private let controlFrame: UInt64
  private let refreshFrame: UInt64
  /// System counter ticks per second.
  public let counterHertz: UInt32
  /// The largest offset the hardware holds: 32 bits in the first revision
  /// of the architecture, 48 in the second.
  private let maximumOffset: UInt64
  private var previousBootReset: Bool

  /// Nil when the counter frequency is unknown or the frame identifies an
  /// architecture revision this driver does not know: its offset register
  /// could then be wider or laid out differently, and a guessed offset is
  /// a guessed reset time.
  @_semantics("tarwin.context.any")
  public init?(io: consuming IO, controlFrame: UInt64, refreshFrame: UInt64, counterHertz: UInt32) {
    guard counterHertz > 0, controlFrame != refreshFrame else { return nil }
    var io = io
    let revision =
      (io.read(space: 0, address: controlFrame + Register.identification, width: 4) >> 16) & 0xf
    let widest: UInt64
    switch revision {
    case 0: widest = UInt64(UInt32.max)
    case 1: widest = (1 << 48) - 1
    default: return nil
    }
    // Read before anything is written: the first write to the control
    // register clears the expiry signals.
    previousBootReset =
      io.read(space: 0, address: controlFrame + Register.control, width: 4)
      & Control.secondExpiry != 0
    maximumOffset = widest
    self.controlFrame = controlFrame
    self.refreshFrame = refreshFrame
    self.counterHertz = counterHertz
    self.io = io
  }

  @_semantics("tarwin.context.any")
  private func nanoseconds(ticks: UInt64) -> UInt64 {
    let hertz = UInt64(counterHertz)
    let (whole, overflow) = (ticks / hertz).multipliedReportingOverflow(by: 1_000_000_000)
    // The remainder is under 2^32, so the product fits.
    let part = (ticks % hertz) * 1_000_000_000 / hertz
    let (sum, carry) = whole.addingReportingOverflow(part)
    return overflow || carry ? .max : sum
  }

  /// Counter ticks covering `nanoseconds`, rounded up; nil on overflow.
  @_semantics("tarwin.context.any")
  private func ticks(nanoseconds: UInt64) -> UInt64? {
    let hertz = UInt64(counterHertz)
    let (whole, overflow) = (nanoseconds / 1_000_000_000).multipliedReportingOverflow(by: hertz)
    let scaled = (nanoseconds % 1_000_000_000) * hertz
    let part = scaled / 1_000_000_000 + (scaled % 1_000_000_000 == 0 ? 0 : 1)
    let (sum, carry) = whole.addingReportingOverflow(part)
    return overflow || carry ? nil : sum
  }

  @_semantics("tarwin.context.any")
  private mutating func control() -> UInt32 {
    io.read(space: 0, address: controlFrame + Register.control, width: 4)
  }

  // MARK: PlatformWatchdog

  @_semantics("tarwin.context.any")
  public var maximumTimeoutNanoseconds: UInt64 {
    let single = nanoseconds(ticks: maximumOffset)
    return single > UInt64.max / 2 ? .max : single * 2
  }

  @_semantics("tarwin.context.any")
  public mutating func start(timeoutNanoseconds: UInt64) -> Bool {
    guard timeoutNanoseconds > 0, let total = ticks(nanoseconds: timeoutNanoseconds) else {
      return false
    }
    // Two expiries make the reset; round the half up so that the machine
    // is never reset earlier than asked.
    let offset = total / 2 + total % 2
    guard offset > 0, offset <= maximumOffset else { return false }
    // Stop first: an offset written to a running watchdog reloads it at
    // once, and its two halves cannot be written together. The write alone
    // is not proof that the hardware stopped: a stuck enable bit would make
    // the supposedly quiescent programming sequence live.
    io.write(space: 0, address: controlFrame + Register.control, width: 4, 0)
    guard control() & Control.enable == 0 else { return false }
    let low = UInt32(truncatingIfNeeded: offset)
    io.write(space: 0, address: controlFrame + Register.offsetLow, width: 4, low)
    // The offset is the reset time. Do not trust a write merely because the
    // bus accepted it: a wrong or ignored offset would otherwise arm a guard
    // for a different time than the one the kernel promised. Prove both
    // halves before enabling. Revision 0 has no high half to write.
    guard io.read(space: 0, address: controlFrame + Register.offsetLow, width: 4) == low else {
      return false
    }
    if maximumOffset > UInt64(UInt32.max) {
      let high = UInt32(truncatingIfNeeded: offset >> 32)
      io.write(space: 0, address: controlFrame + Register.offsetHigh, width: 4, high)
      guard io.read(space: 0, address: controlFrame + Register.offsetHigh, width: 4) == high else {
        return false
      }
    }
    io.write(space: 0, address: controlFrame + Register.control, width: 4, Control.enable)
    return control() & Control.enable != 0
  }

  @_semantics("tarwin.context.any")
  public mutating func service() -> Bool {
    io.write(space: 0, address: refreshFrame + Register.refresh, width: 4, 0)
    // A watchdog something else disabled is no longer guarding anything.
    return control() & Control.enable != 0
  }

  @_semantics("tarwin.context.any")
  public mutating func stop() -> Bool {
    io.write(space: 0, address: controlFrame + Register.control, width: 4, 0)
    return control() & Control.enable == 0
  }

  /// Whether the watchdog's second expiry was still signalled when the
  /// kernel took the watchdog over: the previous boot ended in a watchdog
  /// reset. Reported once.
  @_semantics("tarwin.context.any")
  public mutating func takeWatchdogResetIndication() -> Bool {
    let was = previousBootReset
    previousBootReset = false
    return was
  }
}
