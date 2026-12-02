// Proleptic Gregorian calendar arithmetic for clocks that keep broken-down
// time (the MC146818 family). Everything is UTC: Tessera's time service owns
// time zones, and a battery clock that kept local time would be wrong twice a
// year and ambiguous for an hour of it (decision PD-005).

/// A validated UTC calendar instant with one-second resolution.
public struct CivilTime: Equatable, Sendable {
  public let year: Int
  public let month: Int
  public let day: Int
  public let hour: Int
  public let minute: Int
  public let second: Int

  /// Fails for any field outside the Gregorian calendar. Leap seconds are not
  /// representable: no supported clock chip counts them.
  public init?(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
    guard (1...9999).contains(year), (1...12).contains(month),
      (1...CivilTime.daysIn(month: month, year: year)).contains(day),
      (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second)
    else { return nil }
    self.year = year
    self.month = month
    self.day = day
    self.hour = hour
    self.minute = minute
    self.second = second
  }

  public static func isLeap(_ year: Int) -> Bool {
    (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
  }

  public static func daysIn(month: Int, year: Int) -> Int {
    switch month {
    case 2: return isLeap(year) ? 29 : 28
    case 4, 6, 9, 11: return 30
    default: return 31
    }
  }

  /// Seconds since 1970-01-01T00:00:00Z. Constant time (no loop over years).
  public var unixSeconds: Int64 {
    let y = Int64(month <= 2 ? year - 1 : year)
    let era = (y >= 0 ? y : y - 399) / 400
    let yearOfEra = y - era * 400
    let shifted = Int64(month > 2 ? month - 3 : month + 9)
    let dayOfYear = (153 * shifted + 2) / 5 + Int64(day) - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    let days = era * 146_097 + dayOfEra - 719_468
    return days * 86_400 + Int64(hour) * 3600 + Int64(minute) * 60 + Int64(second)
  }

  /// The civil instant of a Unix second count, when it lies in years 1...9999.
  public init?(unixSeconds: Int64) {
    // Bounds of 0001-01-01T00:00:00Z and 9999-12-31T23:59:59Z.
    guard (-62_135_596_800...253_402_300_799).contains(unixSeconds) else { return nil }
    var days = unixSeconds / 86_400
    var rest = unixSeconds % 86_400
    if rest < 0 {
      rest += 86_400
      days -= 1
    }
    let z = days + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let dayOfEra = z - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let shifted = (5 * dayOfYear + 2) / 153
    let day = dayOfYear - (153 * shifted + 2) / 5 + 1
    let month = shifted < 10 ? shifted + 3 : shifted - 9
    let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
    self.year = Int(year)
    self.month = Int(month)
    self.day = Int(day)
    self.hour = Int(rest / 3600)
    self.minute = Int(rest % 3600 / 60)
    self.second = Int(rest % 60)
  }

  /// Day of the week, 1 for Sunday through 7 for Saturday (the MC146818
  /// encoding).
  public var weekday: Int {
    let days = (unixSeconds - Int64(hour) * 3600 - Int64(minute) * 60 - Int64(second)) / 86_400
    // 1970-01-01 was a Thursday (5 in this encoding).
    let index = (days % 7 + 7 + 4) % 7
    return Int(index) + 1
  }
}
