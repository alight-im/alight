import RealTimeClockDriver
import TarwinDeviceKit

/// A register-level model of an MC146818-compatible CMOS clock behind the
/// PC's index/data port pair (DeviceKit.md section 20.3). The model keeps
/// broken-down time in the encoding register B selects, implements the SET
/// bit, the update-in-progress window, the time-of-day alarm with its
/// don't-care fields, and the edge-sensitive flags of register C.
public final class SimulatedMC146818: PortIoBackend, @unchecked Sendable {
  private enum R {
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
    static let updateInProgress: UInt8 = 0x80
    static let set: UInt8 = 0x80
    static let alarmEnable: UInt8 = 0x20
    static let binary: UInt8 = 0x04
    static let twentyFourHour: UInt8 = 0x02
    static let updateFlag: UInt8 = 0x10
    static let alarmFlag: UInt8 = 0x20
    static let interruptFlag: UInt8 = 0x80
    static let validTime: UInt8 = 0x80
    static let afternoon: UInt8 = 0x80
  }
  private enum Field: Equatable {
    case invalid
    case dontCare
    case value(Int)
  }

  public let indexPort: UInt16
  public let dataPort: UInt16
  public let centuryRegister: UInt8?
  /// What the driver did that the device does not define.
  public private(set) var findings: [String] = []
  /// Port accesses made so far, for cost checks.
  public private(set) var accesses = 0

  private var cmos = [UInt8](repeating: 0, count: 128)
  private var index: UInt8 = 0
  private var virtualNanoseconds: UInt64 = 0
  /// Device time minus virtual time, split so a year-9999 date never has to
  /// be multiplied into nanoseconds since 1970 (which does not fit Int64).
  private var timeOffsetSeconds: Int64
  private var timeOffsetNanosecond: Int64
  /// The frozen instant while register B's SET bit is one.
  private var frozen: (seconds: Int64, nanosecond: Int64)?

  public init(
    startSeconds: Int64, indexPort: UInt16 = 0x70, dataPort: UInt16 = 0x71,
    centuryRegister: UInt8? = 0x32
  ) {
    self.indexPort = indexPort
    self.dataPort = dataPort
    self.centuryRegister = centuryRegister
    timeOffsetSeconds = startSeconds
    timeOffsetNanosecond = 0
    // A running 32.768 kHz divider, 24-hour BCD time (the usual PC firmware
    // encoding), and a clock whose backing power is good.
    cmos[Int(R.a)] = 0x26
    cmos[Int(R.b)] = Bit.twentyFourHour
    cmos[Int(R.d)] = Bit.validTime
    encodeCurrentTime()
  }

  public var interruptAsserted: Bool { cmos[Int(R.c)] & Bit.interruptFlag != 0 }

  private func note(_ text: String) {
    if !findings.contains(text) { findings.append(text) }
  }

  private var currentParts: (seconds: Int64, nanosecond: Int64) {
    if let frozen { return frozen }
    let whole = Int64(virtualNanoseconds / 1_000_000_000)
    let fraction = Int64(virtualNanoseconds % 1_000_000_000)
    let subtotal = timeOffsetNanosecond + fraction
    return (
      timeOffsetSeconds &+ whole &+ subtotal / 1_000_000_000,
      subtotal % 1_000_000_000)
  }
  private var currentSeconds: Int64 { currentParts.seconds }
  private var currentNanosecond: Int64 { currentParts.nanosecond }

  /// Places the clock on an exact whole second at the present virtual instant.
  private func placeClock(atSeconds seconds: Int64) {
    let whole = Int64(virtualNanoseconds / 1_000_000_000)
    let fraction = Int64(virtualNanoseconds % 1_000_000_000)
    if fraction == 0 {
      timeOffsetSeconds = seconds - whole
      timeOffsetNanosecond = 0
    } else {
      timeOffsetSeconds = seconds - whole - 1
      timeOffsetNanosecond = 1_000_000_000 - fraction
    }
  }
  private var running: Bool { cmos[Int(R.b)] & Bit.set == 0 && cmos[Int(R.a)] & 0x70 <= 0x20 }

  private func decodeOrdinary(_ raw: UInt8) -> Int? {
    if cmos[Int(R.b)] & Bit.binary != 0 { return Int(raw) }
    guard raw & 0x0f <= 9, raw >> 4 <= 9 else { return nil }
    return Int(raw >> 4) * 10 + Int(raw & 0x0f)
  }
  private func encodeOrdinary(_ value: Int) -> UInt8 {
    if cmos[Int(R.b)] & Bit.binary != 0 { return UInt8(value) }
    return UInt8(value / 10) << 4 | UInt8(value % 10)
  }
  private func decodeAlarmField(_ raw: UInt8) -> Field {
    // In either encoding, both high bits one is the don't-care value.
    if raw & 0xc0 == 0xc0 { return .dontCare }
    guard let value = decodeOrdinary(raw) else { return .invalid }
    return .value(value)
  }
  private func decodeHour(_ raw: UInt8) -> Int? {
    let bits = cmos[Int(R.b)]
    if bits & Bit.twentyFourHour != 0 { return decodeOrdinary(raw) }
    guard let hour = decodeOrdinary(raw & ~Bit.afternoon), (1...12).contains(hour) else { return nil }
    return hour % 12 + (raw & Bit.afternoon != 0 ? 12 : 0)
  }
  private func encodeHour(_ hour: Int) -> UInt8 {
    if cmos[Int(R.b)] & Bit.twentyFourHour != 0 { return encodeOrdinary(hour) }
    return encodeOrdinary(hour % 12 == 0 ? 12 : hour % 12)
      | (hour >= 12 ? Bit.afternoon : 0)
  }

  private func encodeCurrentTime() {
    guard let civil = CivilTime(unixSeconds: currentSeconds) else { return }
    cmos[Int(R.seconds)] = encodeOrdinary(civil.second)
    cmos[Int(R.minutes)] = encodeOrdinary(civil.minute)
    cmos[Int(R.hours)] = encodeHour(civil.hour)
    cmos[Int(R.weekday)] = encodeOrdinary(civil.weekday)
    cmos[Int(R.day)] = encodeOrdinary(civil.day)
    cmos[Int(R.month)] = encodeOrdinary(civil.month)
    cmos[Int(R.year)] = encodeOrdinary(civil.year % 100)
    if let centuryRegister { cmos[Int(centuryRegister)] = encodeOrdinary(civil.year / 100) }
  }

  private func setTimeFromRegisters() {
    guard let second = decodeOrdinary(cmos[Int(R.seconds)]),
      let minute = decodeOrdinary(cmos[Int(R.minutes)]),
      let hour = decodeHour(cmos[Int(R.hours)]),
      let day = decodeOrdinary(cmos[Int(R.day)]),
      let month = decodeOrdinary(cmos[Int(R.month)]),
      let shortYear = decodeOrdinary(cmos[Int(R.year)]), shortYear <= 99
    else { return }
    var century = 20
    if let centuryRegister {
      guard let stored = decodeOrdinary(cmos[Int(centuryRegister)]), (19...99).contains(stored)
      else { return }
      century = stored
    }
    guard let civil = CivilTime(
      year: century * 100 + shortYear, month: month, day: day,
      hour: hour, minute: minute, second: second)
    else { return }
    placeClock(atSeconds: civil.unixSeconds)
  }

  private func alarmMatches(at seconds: Int64) -> Bool {
    guard let civil = CivilTime(unixSeconds: seconds) else { return false }
    let rawHour = cmos[Int(R.hoursAlarm)]
    let decodedHour: Field
    if rawHour & 0xc0 == 0xc0 {
      decodedHour = .dontCare
    } else if let hour = decodeHour(rawHour) {
      decodedHour = .value(hour)
    } else {
      decodedHour = .invalid
    }
    let minuteField = decodeAlarmField(cmos[Int(R.minutesAlarm)])
    let secondField = decodeAlarmField(cmos[Int(R.secondsAlarm)])
    switch (decodedHour, minuteField, secondField) {
    case (.invalid, _, _), (_, .invalid, _), (_, _, .invalid): return false
    default: break
    }
    if case .value(let hour) = decodedHour, hour != civil.hour { return false }
    if case .value(let minute) = minuteField, minute != civil.minute { return false }
    if case .value(let second) = secondField, second != civil.second { return false }
    return true
  }

  /// The next alarm instant strictly after the whole second `seconds`.
  /// The bounded scan is the datasheet's comparison order made explicit;
  /// time-of-day comparison has only 86,400 possible instants.
  private func nextAlarm(after seconds: Int64) -> Int64? {
    for delta in Int64(1)...Int64(86_400) {
      let candidate = seconds + delta
      if alarmMatches(at: candidate) { return candidate }
    }
    return nil
  }

  private func refreshInterrupt() {
    // Flags and enables occupy the same bit positions (UIE/UF, AIE/AF,
    // PIE/PF). Register C is a level summary while any enabled cause is latched.
    if cmos[Int(R.c)] & 0x70 & cmos[Int(R.b)] != 0 {
      cmos[Int(R.c)] |= Bit.interruptFlag
    } else {
      cmos[Int(R.c)] &= ~Bit.interruptFlag
    }
  }

  /// Advances virtual time. Time does not move while SET is one, as on the
  /// chip. Crossed one-second update cycles set UF; an alarm instant one of
  /// them reached sets AF whether or not its interrupt is enabled.
  public func advance(nanoseconds delta: UInt64) {
    let before = currentSeconds
    virtualNanoseconds = virtualNanoseconds &+ delta
    let after = currentSeconds
    guard after > before else { return }
    cmos[Int(R.c)] |= Bit.updateFlag
    if let alarm = nextAlarm(after: before), alarm <= after {
      cmos[Int(R.c)] |= Bit.alarmFlag
    }
    refreshInterrupt()
  }
  public func advance(seconds: UInt64) { advance(nanoseconds: seconds &* 1_000_000_000) }

  private func updateInProgress() -> Bool {
    guard running else { return false }
    // UIP is asserted for the last eight 32.768 kHz cycles before an update.
    return currentNanosecond >= 1_000_000_000 - 244_141
  }

  public func load8(port: UInt16) -> Result<UInt8, DriverError> {
    accesses &+= 1
    guard port == indexPort || port == dataPort else {
      return .failure(.invalidRequest("port is outside the CMOS clock's block"))
    }
    if port == indexPort { return .success(0xff) }
    let selected = index
    if centuryRegister == selected {
      if running { encodeCurrentTime() }
      return .success(cmos[Int(selected)])
    }
    switch selected {
    case R.seconds, R.minutes, R.hours, R.weekday, R.day, R.month, R.year:
      if running { encodeCurrentTime() }
      return .success(cmos[Int(selected)])
    case R.a:
      var value = cmos[Int(R.a)] & ~Bit.updateInProgress
      if updateInProgress() { value |= Bit.updateInProgress }
      return .success(value)
    case R.c:
      let value = cmos[Int(R.c)]
      cmos[Int(R.c)] = 0
      return .success(value)
    case R.d:
      return .success(cmos[Int(R.d)])
    default:
      return .success(cmos[Int(selected)])
    }
  }

  public func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    accesses &+= 1
    guard port == indexPort || port == dataPort else {
      return .failure(.invalidRequest("port is outside the CMOS clock's block"))
    }
    if port == indexPort {
      // Bit seven is the NMI mask, not part of the CMOS index.
      index = value & 0x7f
      return .success(())
    }
    let selected = index
    switch selected {
    case R.a:
      // UIP is read-only.
      cmos[Int(R.a)] = value & ~Bit.updateInProgress
    case R.b:
      let old = cmos[Int(R.b)]
      var new = value
      if new & Bit.set != 0 {
        if old & Bit.set == 0 {
          if running { encodeCurrentTime() }
          frozen = currentParts
        }
        // SET inhibits the update-ended interrupt enable.
        new &= ~0x10
      } else if old & Bit.set != 0 {
        frozen = nil
        setTimeFromRegisters()
      }
      cmos[Int(R.b)] = new
      refreshInterrupt()
    case R.c, R.d:
      note("write to read-only CMOS register \(selected)")
    case R.seconds, R.minutes, R.hours, R.weekday, R.day, R.month, R.year:
      cmos[Int(selected)] = value
      if running { setTimeFromRegisters() }
    default:
      cmos[Int(selected)] = value
      if centuryRegister == selected, running { setTimeFromRegisters() }
    }
    return .success(())
  }
}
