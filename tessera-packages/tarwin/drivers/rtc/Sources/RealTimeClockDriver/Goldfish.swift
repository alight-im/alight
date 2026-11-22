// Goldfish real-time clock: a 64-bit nanosecond counter with one alarm,
// the clock of QEMU's RISC-V `virt` machine and of Android emulators.
// Matched by the device-tree compatible string `google,goldfish-rtc`.

import TarwinDeviceKit

public enum GoldfishLayout: RegisterLayout {
  public static let byteCount: UInt64 = 0x20
  static func rw(_ offset: UInt64) -> RegisterDefinition {
    RegisterDefinition(offset: offset, width: .u32, access: .readWrite, ordering: .ordered)!
  }
  static func wo(_ offset: UInt64) -> RegisterDefinition {
    RegisterDefinition(offset: offset, width: .u32, access: .writeOnly, ordering: .release)!
  }
  /// Reading the low half latches the high half, so low is always read first.
  static let timeLow = rw(0x00)
  static let timeHigh = rw(0x04)
  /// Writing the low half arms the alarm, so high is always written first.
  static let alarmLow = rw(0x08)
  static let alarmHigh = rw(0x0c)
  static let interruptEnabled = rw(0x10)
  static let clearAlarm = wo(0x14)
  static let alarmStatus = RegisterDefinition(
    offset: 0x18, width: .u32, access: .readOnly, ordering: .acquire)!
  static let clearInterrupt = wo(0x1c)
}

public struct GoldfishClock: RealTimeClock {
  public static let deviceTreeCompatible = "google,goldfish-rtc"
  private static let nanosecondsPerSecond: UInt64 = 1_000_000_000

  private let registers: Registers<GoldfishLayout>
  /// The device exposes whether an alarm is still pending but not whether
  /// its interrupt is; this remembers that one was armed so a completed
  /// alarm can be told apart from no alarm.
  private var armed = false

  public let limits = RealTimeClockLimits(
    resolutionNanoseconds: 1, earliestSeconds: 0,
    latestSeconds: Int64(UInt64.max / GoldfishClock.nanosecondsPerSecond) - 1,
    alarmHorizonSeconds: nil)

  /// The device has no identification register. A driver restart inherits
  /// whatever the previous instance armed, so construction disarms.
  public init?(backend: any MmioRegisterBackend) {
    guard let registers = Registers<GoldfishLayout>(backend: backend) else { return nil }
    self.registers = registers
    guard case .success = cancelAlarm() else { return nil }
  }

  private func ticks() throws(DriverError) -> UInt64 {
    let low = try registers.read32(GoldfishLayout.timeLow).get()
    let high = try registers.read32(GoldfishLayout.timeHigh).get()
    return UInt64(high) << 32 | UInt64(low)
  }

  public mutating func now() -> Result<WallClockTime, DriverError> {
    attempt { () throws(DriverError) in
      let value = try ticks()
      return WallClockTime(
        seconds: Int64(value / Self.nanosecondsPerSecond),
        nanoseconds: UInt32(value % Self.nanosecondsPerSecond))!
    }
  }

  public mutating func set(_ time: WallClockTime) -> Result<Void, DriverError> {
    guard (limits.earliestSeconds...limits.latestSeconds).contains(time.seconds) else {
      return .failure(ClockRefusal.outOfRange)
    }
    let value = UInt64(time.seconds) * Self.nanosecondsPerSecond + UInt64(time.nanoseconds)
    let registers = self.registers
    return attempt { () throws(DriverError) in
      try registers.write32(GoldfishLayout.timeHigh, UInt32(value >> 32)).get()
      try registers.write32(GoldfishLayout.timeLow, UInt32(truncatingIfNeeded: value)).get()
    }
  }

  public mutating func setAlarm(atSeconds seconds: Int64) -> Result<Void, DriverError> {
    guard (limits.earliestSeconds...limits.latestSeconds).contains(seconds) else {
      return .failure(ClockRefusal.outOfRange)
    }
    let target = UInt64(seconds) * Self.nanosecondsPerSecond
    let result: Result<Void, DriverError> = attempt { () throws(DriverError) in
      guard target > (try ticks()) else { throw ClockRefusal.notFuture }
      try registers.write32(GoldfishLayout.clearAlarm, 1).get()
      try registers.write32(GoldfishLayout.clearInterrupt, 1).get()
      try registers.write32(GoldfishLayout.alarmHigh, UInt32(target >> 32)).get()
      try registers.write32(GoldfishLayout.alarmLow, UInt32(truncatingIfNeeded: target)).get()
      try registers.write32(GoldfishLayout.interruptEnabled, 1).get()
    }
    if case .success = result { armed = true }
    return result
  }

  public mutating func cancelAlarm() -> Result<Void, DriverError> {
    armed = false
    let registers = self.registers
    return attempt { () throws(DriverError) in
      try registers.write32(GoldfishLayout.interruptEnabled, 0).get()
      try registers.write32(GoldfishLayout.clearAlarm, 1).get()
      try registers.write32(GoldfishLayout.clearInterrupt, 1).get()
    }
  }

  public mutating func serviceInterrupt() -> Result<Bool, DriverError> {
    guard armed else {
      // Nothing of ours can be pending; acknowledge so a level-triggered
      // line left asserted by a previous owner cannot storm.
      return registers.write32(GoldfishLayout.clearInterrupt, 1).map { false }
    }
    let result: Result<Bool, DriverError> = attempt { () throws(DriverError) in
      guard try registers.read32(GoldfishLayout.alarmStatus).get() & 1 == 0 else { return false }
      try registers.write32(GoldfishLayout.interruptEnabled, 0).get()
      try registers.write32(GoldfishLayout.clearInterrupt, 1).get()
      return true
    }
    if case .success(true) = result { armed = false }
    return result
  }
}
