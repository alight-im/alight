/// A Tarwin train or TIR version (`YY.M.W`) in its native-image wire form.
public struct LoaderTrainVersion: Equatable, Comparable, Sendable {
  public let year: UInt8
  public let month: UInt8
  public let week: UInt8

  public init?(year: UInt8, month: UInt8, week: UInt8) {
    guard (1...99).contains(year), (1...12).contains(month), (1...5).contains(week),
      week <= thursdaysInMonth(year, month)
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

private func leapYear(_ year: Int) -> Bool {
  year.isMultiple(of: 4)
}

private func daysInMonth(_ year: Int, _ month: Int) -> Int {
  switch month {
  case 2: return leapYear(year) ? 29 : 28
  case 4, 6, 9, 11: return 30
  default: return 31
  }
}

/// Days since 1970-01-01 in the proleptic Gregorian calendar. Only positive
/// modern years occur here, so the divisions are exact truncating divisions.
private func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
  let adjustedYear = month <= 2 ? year - 1 : year
  let era = adjustedYear / 400
  let yearOfEra = adjustedYear - era * 400
  let adjustedMonth = (month + 9) % 12
  let dayOfYear = (153 * adjustedMonth + 2) / 5 + day - 1
  let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
  return era * 146097 + dayOfEra - 719468
}

private func thursdaysInMonth(_ year: UInt8, _ month: UInt8) -> UInt8 {
  let y = 2000 + Int(year)
  let m = Int(month)
  var count: UInt8 = 0
  for day in 1...daysInMonth(y, m) {
    // The epoch day was a Thursday. Weekday zero means Thursday here.
    if (daysFromCivil(y, m, day) + 3) % 7 == 3 { count += 1 }
  }
  return count
}

private func nextTrain(_ version: LoaderTrainVersion) -> LoaderTrainVersion? {
  if version.week < thursdaysInMonth(version.year, version.month) {
    return LoaderTrainVersion(year: version.year, month: version.month, week: version.week + 1)
  }
  if version.month == 12 {
    guard version.year != 99 else { return nil }
    return LoaderTrainVersion(year: version.year + 1, month: 1, week: 1)
  }
  return LoaderTrainVersion(year: version.year, month: version.month + 1, week: 1)
}

private func trainAdvanced(_ version: LoaderTrainVersion, trains: Int) -> LoaderTrainVersion? {
  var result = version
  for _ in 0..<trains {
    guard let next = nextTrain(result) else { return nil }
    result = next
  }
  return result
}

private func version(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> LoaderTrainVersion? {
  LoaderTrainVersion(year: bytes[at], month: bytes[at + 1], week: bytes[at + 2])
}

/// Train-admission outcome. The named refusal causes carry the exact TIR
/// runtime report identities `TIR-RT-0400` and `TIR-RT-0402`; malformed or
/// internally nonconforming note evidence has no assigned runtime cause and is
/// `invalid` rather than being misreported as a signature failure.
public enum LoaderTrainAdmissionResult: Equatable, Sendable {
  case admitted
  case invalid
  case deliveryUnitExpired
  case builtForAnotherTrain
}

/// Validate note 4's train admission for the current device train.
///
/// The build train is a lower bound: an image produced by a later train is not
/// input to an older runtime. The explicit expiry train is an upper bound and
/// may be earlier than the profile's maximum lifetime, but never later than
/// the TIR window from section 24.4: 26 trains for app and system, 52 for
/// driver, and the current train only for kernel. Kernel images additionally
/// carry the current TIR version as TIR section 31.1 requires. This admission
/// check does not authenticate the signature or certificate chain.
public func trainNoteAdmission(
  _ note: UnsafeRawBufferPointer, profile: UInt8, current: LoaderTrainVersion
) -> LoaderTrainAdmissionResult {
  guard note.count == 9,
    let first = LoaderTrainVersion(year: 26, month: 11, week: 1),
    let build = version(note, 0), let tir = version(note, 3), let expiry = version(note, 6),
    build >= first, tir >= first, expiry >= first
  else { return .invalid }
  let maximumTrains: Int
  switch profile {
  case 0, 1: maximumTrains = 25
  case 2: maximumTrains = 51
  case 3: maximumTrains = 0
  default: return .invalid
  }
  guard let maximum = trainAdvanced(tir, trains: maximumTrains), expiry <= maximum
  else { return .invalid }
  guard build <= current else { return .builtForAnotherTrain }
  if profile == 3, tir != current { return .builtForAnotherTrain }
  guard current <= expiry else { return .deliveryUnitExpired }
  return .admitted
}

/// Boolean compatibility wrapper over `trainNoteAdmission`.
public func trainNoteIsAdmitted(
  _ note: UnsafeRawBufferPointer, profile: UInt8, current: LoaderTrainVersion
) -> Bool {
  return trainNoteAdmission(note, profile: profile, current: current) == .admitted
}
