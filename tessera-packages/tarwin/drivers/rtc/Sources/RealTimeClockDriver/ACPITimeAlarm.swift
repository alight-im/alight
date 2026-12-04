// The ACPI Time and Alarm device (`ACPI000E`, ACPI 6.4 section 9.18): the
// clock of machines without a CMOS clock (hardware-reduced ACPI platforms,
// Arm laptops), kept by firmware and reached only through the device's
// control methods. It has no registers and no interrupt of its own: its
// alarm arrives as a device wake notification (`Notify (device, 0x02)`).

import TarwinDeviceKit

/// What a clock's control method takes and returns.
public enum ClockFirmwareValue: Equatable, Sendable {
  case integer(UInt64)
  case buffer([UInt8])
}

/// The control methods of one clock device. The driver's process implements
/// it over the device's slot (Tarwin.md section 19.2,
/// `DeviceSlot.firmwareCall`) or over the platform's namespace; a driver
/// reaches no other device's methods through it. Firmware is not trusted:
/// the clock checks the shape of everything it is given.
public protocol ClockFirmware: Sendable {
  /// Evaluates `method` (a four-character name such as `_GRT`). A method
  /// that returns nothing, or something that is neither an integer nor a
  /// buffer, gives nil; one firmware does not define fails with
  /// `unsupported`.
  func evaluate(
    _ method: String, _ arguments: [ClockFirmwareValue]
  ) -> Result<ClockFirmwareValue?, DriverError>
}

public struct ACPITimeAlarmClock: RealTimeClock {
  public static let acpiHardwareID = "ACPI000E"
  /// The value of the notification that reports an expired wake timer.
  public static let wakeNotification: UInt64 = 2

  /// What `_GCP` reports (ACPI 6.4 section 9.18.2).
  public struct Capabilities: OptionSet, Equatable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let wakeOnAC = Capabilities(rawValue: 1 << 0)
    public static let wakeOnDC = Capabilities(rawValue: 1 << 1)
    public static let realTime = Capabilities(rawValue: 1 << 2)
    public static let milliseconds = Capabilities(rawValue: 1 << 3)
    /// `_GWS` keeps meaningfully reporting an expiration while the machine
    /// is in S4 or S5.
    public static let expiredStatusValidInS4OrS5 = Capabilities(rawValue: 1 << 4)
    public static let acWakeFromS4 = Capabilities(rawValue: 1 << 5)
    public static let acWakeFromS5 = Capabilities(rawValue: 1 << 6)
    public static let dcWakeFromS4 = Capabilities(rawValue: 1 << 7)
    public static let dcWakeFromS5 = Capabilities(rawValue: 1 << 8)
    /// Every capability ACPI 6.4 defines. Reserved bits are not hardware
    /// facts this train understands and are never published.
    public static let defined = Capabilities(rawValue: 0x1ff)
  }

  enum Timer: UInt64, CaseIterable {
    case ac = 0
    case dc = 1
  }

  static let disabled: UInt64 = 0xffff_ffff
  /// "Time zone value is not specified."
  static let unspecifiedZone: Int16 = 2047

  private let firmware: any ClockFirmware
  public let capabilities: Capabilities
  public let limits: RealTimeClockLimits
  /// The instant the timers were last armed for. They count down from when
  /// they were programmed, so they are programmed again when the time is
  /// set: the alarm keeps its absolute meaning.
  private var armed: Int64?

  /// Whether firmware implements a wake timer at all.
  public var hasAlarm: Bool { !timers.isEmpty }

  private var timers: [Timer] {
    var present: [Timer] = []
    if capabilities.contains(.wakeOnAC) { present.append(.ac) }
    if capabilities.contains(.wakeOnDC) { present.append(.dc) }
    return present
  }

  /// Asks firmware what the device can do and disarms whatever an earlier
  /// instance left armed. A device that keeps no time is not a clock: its
  /// timers alone cannot be given an instant.
  public init(firmware: any ClockFirmware) throws(DriverError) {
    self.firmware = firmware
    guard case .integer(let raw)? = try firmware.evaluate("_GCP", []).get() else {
      throw ACPITimeAlarmClock.shape("_GCP")
    }
    capabilities = Capabilities(rawValue: UInt32(truncatingIfNeeded: raw))
    guard capabilities.contains(.realTime) else {
      throw DriverError.unsupported("time and alarm device keeps no time")
    }
    limits = RealTimeClockLimits(
      resolutionNanoseconds: capabilities.contains(.milliseconds) ? 1_000_000 : 1_000_000_000,
      earliestSeconds: CivilTime(year: 1900, month: 1, day: 1, hour: 0, minute: 0, second: 0)!
        .unixSeconds,
      latestSeconds: CivilTime(year: 9999, month: 12, day: 31, hour: 23, minute: 59, second: 59)!
        .unixSeconds,
      alarmHorizonSeconds: Int64(ACPITimeAlarmClock.disabled))
    armed = nil
    try disarm()
  }

  static func shape(_ method: String) -> DriverError {
    .firmwareRejected("\(method) did not return what ACPI defines for it")
  }

  /// A method whose answer is a status: zero is success.
  private func command(_ method: String, _ arguments: [UInt64]) throws(DriverError) {
    guard
      case .integer(let status)? = try firmware.evaluate(
        method, arguments.map { .integer($0) }
      ).get()
    else { throw ACPITimeAlarmClock.shape(method) }
    guard status == 0 else { throw DriverError.hardware(0, "\(method) failed") }
  }

  private func disarm() throws(DriverError) {
    for timer in timers {
      try command("_STV", [timer.rawValue, ACPITimeAlarmClock.disabled])
      try command("_STP", [timer.rawValue, ACPITimeAlarmClock.disabled])
      try command("_CWS", [timer.rawValue])
    }
  }

  /// Programs every timer firmware has to expire `seconds` from now. The
  /// alarm is one instant, whatever the machine runs on when it comes: both
  /// timers carry it, and a timer that expired on the other power source
  /// wakes as soon as its own returns (ACPI 6.4 section 9.18.14).
  private func program(secondsFromNow seconds: UInt64) throws(DriverError) {
    for timer in timers {
      try command("_CWS", [timer.rawValue])
      try command("_STV", [timer.rawValue, seconds])
      try command("_STP", [timer.rawValue, 0])
    }
  }

  private func read() throws(DriverError) -> WallClockTime {
    guard case .buffer(let bytes)? = try firmware.evaluate("_GRT", []).get(), bytes.count == 16
    else { throw ACPITimeAlarmClock.shape("_GRT") }
    guard bytes[7] == 1 else { throw DriverError.hardware(0, "firmware has no valid time") }
    let year = Int(bytes[0]) | Int(bytes[1]) << 8
    let milliseconds = UInt32(bytes[8]) | UInt32(bytes[9]) << 8
    let zone = Int16(bitPattern: UInt16(bytes[10]) | UInt16(bytes[11]) << 8)
    // The daylight field is the bitmask of the two flags ACPI defines,
    // and the three reserved bytes are zero. Firmware is not trusted with
    // either: noise there is not part of a time.
    guard year >= 1900, milliseconds <= 1000,
      zone == ACPITimeAlarmClock.unspecifiedZone || (-1440...1440).contains(zone),
      bytes[12] <= 3, bytes[13] == 0, bytes[14] == 0, bytes[15] == 0,
      let civil = CivilTime(
        year: year, month: Int(bytes[2]), day: Int(bytes[3]), hour: Int(bytes[4]),
        minute: Int(bytes[5]), second: Int(bytes[6]))
    else { throw DriverError.hardware(0, "firmware time is not a time") }
    // The zone is how far local time lags behind UTC, and it already moves
    // with daylight saving time, so the daylight flags change nothing here.
    // A time with no zone is UTC, as the CMOS clock's is (decision PD-005).
    let lag = zone == ACPITimeAlarmClock.unspecifiedZone ? 0 : Int64(zone) * 60
    // The specification counts milliseconds from 1 to 1000.
    return WallClockTime(
      seconds: civil.unixSeconds + lag, nanoseconds: min(milliseconds, 999) * 1_000_000)!
  }

  public mutating func now() -> Result<WallClockTime, DriverError> {
    attempt { () throws(DriverError) in try read() }
  }

  /// Sets the time and moves an armed alarm with it. When the time was set
  /// but the timers could not be programmed again the call fails with the
  /// alarm disarmed: the caller sets the time again, and arms again.
  public mutating func set(_ time: WallClockTime) -> Result<Void, DriverError> {
    guard (limits.earliestSeconds...limits.latestSeconds).contains(time.seconds),
      let civil = CivilTime(unixSeconds: time.seconds)
    else { return .failure(ClockRefusal.outOfRange) }
    let milliseconds =
      capabilities.contains(.milliseconds) ? UInt16(time.nanoseconds / 1_000_000) : 0
    // UTC, said to be UTC: zone zero, not affected by daylight saving time.
    let buffer: [UInt8] = [
      UInt8(civil.year & 0xff), UInt8(civil.year >> 8), UInt8(civil.month), UInt8(civil.day),
      UInt8(civil.hour), UInt8(civil.minute), UInt8(civil.second), 0,
      UInt8(milliseconds & 0xff), UInt8(milliseconds >> 8), 0, 0, 0, 0, 0, 0,
    ]
    let target = armed
    let result = attempt { () throws(DriverError) in
      guard case .integer(let status)? = try firmware.evaluate("_SRT", [.buffer(buffer)]).get()
      else { throw ACPITimeAlarmClock.shape("_SRT") }
      guard status == 0 else { throw DriverError.hardware(0, "_SRT failed") }
      guard let target else { return }
      // An alarm the new time has already passed is due: it fires at the
      // next second rather than being lost.
      let remaining = target - time.seconds
      try program(
        secondsFromNow: UInt64(min(max(remaining, 1), Int64(ACPITimeAlarmClock.disabled) - 1)))
    }
    if case .failure = result, target != nil {
      // The timers' relation to the new time is unknown: no alarm is
      // better than one at the wrong instant.
      armed = nil
      try? disarm()
    }
    return result
  }

  public mutating func setAlarm(atSeconds seconds: Int64) -> Result<Void, DriverError> {
    guard hasAlarm else { return .failure(.unsupported("firmware implements no wake timer")) }
    guard (limits.earliestSeconds...limits.latestSeconds).contains(seconds) else {
      return .failure(ClockRefusal.outOfRange)
    }
    let result = attempt { () throws(DriverError) in
      let remaining = seconds - (try read()).seconds
      guard remaining > 0 else { throw ClockRefusal.notFuture }
      guard remaining < Int64(ACPITimeAlarmClock.disabled) else { throw ClockRefusal.beyondHorizon }
      do throws(DriverError) {
        try program(secondsFromNow: UInt64(remaining))
      } catch {
        // Half an alarm (one timer of two) is not left behind.
        try? disarm()
        throw error
      }
    }
    switch result {
    case .success: armed = seconds
    case .failure(let error):
      // A refused request leaves the alarm that was armed as it was; a
      // failed one has disarmed the device.
      if error != ClockRefusal.notFuture, error != ClockRefusal.beyondHorizon { armed = nil }
    }
    return result
  }

  public mutating func cancelAlarm() -> Result<Void, DriverError> {
    armed = nil
    return attempt { () throws(DriverError) in try disarm() }
  }

  /// Called for the device's wake notification, and after the system
  /// resumes: whether a timer expired. The expired status is cleared, since
  /// an expired timer would wake the machine again as soon as it slept.
  public mutating func serviceInterrupt() -> Result<Bool, DriverError> {
    let result = attempt { () throws(DriverError) -> Bool in
      var expired = false
      for timer in timers {
        guard case .integer(let status)? = try firmware.evaluate(
          "_GWS", [.integer(timer.rawValue)]
        ).get()
        else { throw ACPITimeAlarmClock.shape("_GWS") }
        if status & 1 != 0 { expired = true }
      }
      guard expired else { return false }
      // One alarm, however many timers carried it.
      try disarm()
      return true
    }
    if case .success(true) = result {
      // Only an alarm this instance armed is reported; a timer some other
      // system left expired is acknowledged and nothing more.
      let wasArmed = armed != nil
      armed = nil
      return .success(wasArmed)
    }
    return result
  }
}
