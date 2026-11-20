/// A Tarwin train (`YY.M.W`) as an exact, ordered calendar version.
///
/// The week is the one-based Thursday week of the month used by the train
/// calendar. Year zero, month zero, week zero and a week that does not occur
/// in its month are malformed rather than low versions.
public struct TarwinTrainVersion: Equatable, Comparable, Sendable {
  public let year: UInt8
  public let month: UInt8
  public let week: UInt8

  public init?(year: UInt8, month: UInt8, week: UInt8) {
    guard (1...99).contains(year), (1...12).contains(month), (1...5).contains(week),
      week <= tarwinThursdaysInMonth(year, month)
    else { return nil }
    self.year = year
    self.month = month
    self.week = week
  }

  public static func < (_ left: Self, _ right: Self) -> Bool {
    if left.year != right.year { return left.year < right.year }
    if left.month != right.month { return left.month < right.month }
    return left.week < right.week
  }
}

private func tarwinLeapYear(_ year: Int) -> Bool {
  year.isMultiple(of: 4)
}

private func tarwinDaysInMonth(_ year: Int, _ month: Int) -> Int {
  switch month {
  case 2: return tarwinLeapYear(year) ? 29 : 28
  case 4, 6, 9, 11: return 30
  default: return 31
  }
}

/// Days since 1970-01-01 in the proleptic Gregorian calendar. Only positive
/// modern years occur here, so the divisions are exact truncating divisions.
private func tarwinDaysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
  let adjustedYear = month <= 2 ? year - 1 : year
  let era = adjustedYear / 400
  let yearOfEra = adjustedYear - era * 400
  let adjustedMonth = (month + 9) % 12
  let dayOfYear = (153 * adjustedMonth + 2) / 5 + day - 1
  let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
  return era * 146097 + dayOfEra - 719468
}

private func tarwinThursdaysInMonth(_ year: UInt8, _ month: UInt8) -> UInt8 {
  let y = 2000 + Int(year)
  let m = Int(month)
  var count: UInt8 = 0
  for day in 1...tarwinDaysInMonth(y, m) {
    // The epoch day was a Thursday. Weekday zero means Thursday here.
    if (tarwinDaysFromCivil(y, m, day) + 3) % 7 == 3 { count += 1 }
  }
  return count
}
