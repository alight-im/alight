// Motorola MC146818-compatible CMOS clock, the PC real-time clock (ACPI
// `PNP0B00`). It keeps broken-down time behind an index/data port pair, in
// BCD or binary and 12- or 24-hour form as firmware left it, and has a
// time-of-day alarm that can only express an instant within the next day.

import TarwinDeviceKit

/// Byte-wide I/O port access granted with an x64 platform device's slot. The
/// backend performs exactly one port instruction per call and reports removal
/// or revocation as an error; it never caches or retries.
public protocol PortIoBackend: Sendable {
  func load8(port: UInt16) -> Result<UInt8, DriverError>
  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError>
}

public struct MC146818Clock: RealTimeClock {
  public static let acpiHardwareID = "PNP0B00"

  private enum Register {
    static let seconds: UInt8 = 0x00
    static let secondsAlarm: UInt8 = 0x01
    static let minutes: UInt8 = 0x02
    static let minutesAlarm: UInt8 = 0x03
    static let hours: UInt8 = 0x04
    static let hoursAlarm: UInt8 = 0x05
    static let weekday: UInt8 = 0x06
    static let day: UInt8 = 0x07
    static let month: UInt8 = 0x08
    static let year: UInt8 = 0x09
    static let a: UInt8 = 0x0a
    static let b: UInt8 = 0x0b
    static let c: UInt8 = 0x0c
    static let d: UInt8 = 0x0d
  }
  private enum Bit {
    static let updateInProgress: UInt8 = 0x80  // A
    static let set: UInt8 = 0x80  // B
    static let alarmEnable: UInt8 = 0x20  // B
    static let binary: UInt8 = 0x04  // B
    static let twentyFourHour: UInt8 = 0x02  // B
    static let alarmFlag: UInt8 = 0x20  // C
    static let validTime: UInt8 = 0x80  // D
    static let afternoon: UInt8 = 0x80  // hours, 12-hour form
  }
  /// One update cycle lasts at most 1984 µs and a port access is never
  /// faster than a few hundred nanoseconds, so this many polls outlast any
  /// working chip without being able to hang the driver thread on a dead one.
  private static let updatePolls = 100_000
  private static let consistentReads = 8

  private let ports: any PortIoBackend
  private let indexPort: UInt16
  private let dataPort: UInt16
  private let centuryRegister: UInt8?
  private var armed = false

  public let limits: RealTimeClockLimits

  /// `indexPort` and `dataPort` come from the device's firmware resources.
  /// `centuryRegister` is the FADT's century index, or `nil` when the FADT
  /// reports none; the year is then a two-digit year of 2000 to 2099.
  public init?(
    ports: any PortIoBackend, indexPort: UInt16, dataPort: UInt16, centuryRegister: UInt8?
  ) {
    if let centuryRegister {
      // Indices 0 to 13 are the clock itself; bit 7 of the index port is the
      // NMI mask, not part of the index.
      guard (14...127).contains(centuryRegister) else { return nil }
    }
    guard indexPort != dataPort else { return nil }
    self.ports = ports
    self.indexPort = indexPort
    self.dataPort = dataPort
    self.centuryRegister = centuryRegister
    self.limits = RealTimeClockLimits(
      resolutionNanoseconds: 1_000_000_000,
      earliestSeconds: CivilTime(
        year: centuryRegister == nil ? 2000 : 1900, month: 1, day: 1, hour: 0, minute: 0, second: 0)!
        .unixSeconds,
      latestSeconds: CivilTime(
        year: centuryRegister == nil ? 2099 : 9999, month: 12, day: 31, hour: 23, minute: 59,
        second: 59)!.unixSeconds,
      alarmHorizonSeconds: 86_400)
    // A restarted driver inherits the previous instance's alarm enable.
    guard case .success = cancelAlarm() else { return nil }
  }

  // The index always travels with bit 7 clear, which leaves non-maskable
  // interrupts enabled (decision PD-007).
  private func read(_ register: UInt8) throws(DriverError) -> UInt8 {
    try ports.store8(port: indexPort, value: register & 0x7f).get()
    return try ports.load8(port: dataPort).get()
  }
  private func write(_ register: UInt8, _ value: UInt8) throws(DriverError) {
    try ports.store8(port: indexPort, value: register & 0x7f).get()
    try ports.store8(port: dataPort, value: value).get()
  }

  private struct Format {
    let binary: Bool
    let twentyFourHour: Bool
    init(b: UInt8) {
      binary = b & Bit.binary != 0
      twentyFourHour = b & Bit.twentyFourHour != 0
    }
    func decode(_ raw: UInt8) -> Int? {
      if binary { return Int(raw) }
      guard raw & 0x0f <= 9, raw >> 4 <= 9 else { return nil }
      return Int(raw >> 4) * 10 + Int(raw & 0x0f)
    }
    func encode(_ value: Int) -> UInt8 {
      binary ? UInt8(value) : UInt8(value / 10) << 4 | UInt8(value % 10)
    }
    func decodeHour(_ raw: UInt8) -> Int? {
      if twentyFourHour { return decode(raw) }
      guard let hour = decode(raw & ~Bit.afternoon), (1...12).contains(hour) else { return nil }
      return hour % 12 + (raw & Bit.afternoon != 0 ? 12 : 0)
    }
    func encodeHour(_ hour: Int) -> UInt8 {
      if twentyFourHour { return encode(hour) }
      return encode(hour % 12 == 0 ? 12 : hour % 12) | (hour >= 12 ? Bit.afternoon : 0)
    }
  }

  private func waitForStableTime() throws(DriverError) {
    for _ in 0..<Self.updatePolls {
      if try read(Register.a) & Bit.updateInProgress == 0 { return }
    }
    throw .deviceNotResponding
  }

  private func civilNow() throws(DriverError) -> CivilTime {
    guard try read(Register.d) & Bit.validTime != 0 else {
      throw .hardware(UInt32(Register.d), "clock lost power; its time is not valid")
    }
    var previous: [UInt8]?
    for _ in 0..<Self.consistentReads {
      try waitForStableTime()
      var raw = [UInt8]()
      for register in [
        Register.seconds, Register.minutes, Register.hours, Register.day, Register.month,
        Register.year,
      ] { raw.append(try read(register)) }
      raw.append(try centuryRegister.map { (r: UInt8) throws(DriverError) in try read(r) } ?? 0)
      raw.append(try read(Register.b) & (Bit.binary | Bit.twentyFourHour))
      // Two identical snapshots, each taken outside an update, cannot
      // straddle a rollover.
      if raw == previous {
        let format = Format(b: raw[7])
        guard let second = format.decode(raw[0]), let minute = format.decode(raw[1]),
          let hour = format.decodeHour(raw[2]), let day = format.decode(raw[3]),
          let month = format.decode(raw[4]), let shortYear = format.decode(raw[5]),
          shortYear <= 99
        else { throw .hardware(0, "clock holds a value outside its encoding") }
        var century = 20
        if centuryRegister != nil {
          guard let stored = format.decode(raw[6]), (19...99).contains(stored) else {
            throw .hardware(0, "clock holds an invalid century")
          }
          century = stored
        }
        guard
          let civil = CivilTime(
            year: century * 100 + shortYear, month: month, day: day, hour: hour, minute: minute,
            second: second)
        else { throw .hardware(0, "clock holds an impossible date") }
        return civil
      }
      previous = raw
    }
    throw .deviceNotResponding
  }

  public mutating func now() -> Result<WallClockTime, DriverError> {
    attempt { () throws(DriverError) in WallClockTime(seconds: try civilNow().unixSeconds)! }
  }

  public mutating func set(_ time: WallClockTime) -> Result<Void, DriverError> {
    guard (limits.earliestSeconds...limits.latestSeconds).contains(time.seconds),
      let civil = CivilTime(unixSeconds: time.seconds)
    else { return .failure(ClockRefusal.outOfRange) }
    return attempt { () throws(DriverError) in
      let b = try read(Register.b)
      let format = Format(b: b)
      // SET halts updates so the fields change as one instant.
      try write(Register.b, b | Bit.set)
      try write(Register.seconds, format.encode(civil.second))
      try write(Register.minutes, format.encode(civil.minute))
      try write(Register.hours, format.encodeHour(civil.hour))
      try write(Register.weekday, format.encode(civil.weekday))
      try write(Register.day, format.encode(civil.day))
      try write(Register.month, format.encode(civil.month))
      try write(Register.year, format.encode(civil.year % 100))
      if let centuryRegister { try write(centuryRegister, format.encode(civil.year / 100)) }
      try write(Register.b, b & ~Bit.set)
    }
  }

  public mutating func setAlarm(atSeconds seconds: Int64) -> Result<Void, DriverError> {
    let result: Result<Void, DriverError> = attempt { () throws(DriverError) in
      let current = try civilNow().unixSeconds
      guard seconds > current else { throw ClockRefusal.notFuture }
      // The alarm compares time of day only, so it recurs daily: an instant
      // a day or more ahead would fire early.
      guard seconds - current < 86_400 else { throw ClockRefusal.beyondHorizon }
      guard let civil = CivilTime(unixSeconds: seconds) else { throw ClockRefusal.outOfRange }
      let b = try read(Register.b) & ~Bit.set
      let format = Format(b: b)
      try write(Register.b, b & ~Bit.alarmEnable)
      try write(Register.secondsAlarm, format.encode(civil.second))
      try write(Register.minutesAlarm, format.encode(civil.minute))
      try write(Register.hoursAlarm, format.encodeHour(civil.hour))
      _ = try read(Register.c)  // Reading C clears stale flags.
      try write(Register.b, b | Bit.alarmEnable)
      // The clock may have reached the instant while the alarm was being
      // written. Whether the flag caught it cannot be asked without
      // acknowledging it, so the request is withdrawn and refused as late.
      if try civilNow().unixSeconds >= seconds {
        try write(Register.b, b & ~Bit.alarmEnable)
        _ = try read(Register.c)
        throw ClockRefusal.notFuture
      }
    }
    if case .success = result { armed = true }
    return result
  }

  public mutating func cancelAlarm() -> Result<Void, DriverError> {
    armed = false
    return attempt { () throws(DriverError) in
      let b = try read(Register.b)
      try write(Register.b, b & ~(Bit.alarmEnable | Bit.set))
      _ = try read(Register.c)
    }
  }

  public mutating func serviceInterrupt() -> Result<Bool, DriverError> {
    let wasArmed = armed
    let result: Result<Bool, DriverError> = attempt { () throws(DriverError) in
      // Reading C acknowledges every cause. The alarm flag is set whenever
      // the time of day matches, armed or not, so it only counts when armed.
      guard try read(Register.c) & Bit.alarmFlag != 0, wasArmed else { return false }
      let b = try read(Register.b)
      try write(Register.b, b & ~(Bit.alarmEnable | Bit.set))
      return true
    }
    if case .success(true) = result { armed = false }
    return result
  }
}
