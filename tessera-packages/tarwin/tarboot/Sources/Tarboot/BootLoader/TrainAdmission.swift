import TarwinSecurity

/// A Tarwin train or TIR version (`YY.M.W`) in its native-image wire form.
/// The canonical calendar type lives in the security package so boot-image
/// admission and revocation evidence cannot implement the calendar twice.
public typealias LoaderTrainVersion = TarwinSecurity.TarwinTrainVersion

private func nextTrain(_ version: LoaderTrainVersion) -> LoaderTrainVersion? {
  // The canonical initializer is the only Thursday-calendar implementation.
  // A representable later week in the same month is the next train; when none
  // exists the first week of the next month is. This keeps expiry arithmetic
  // exact without a second copy of leap-year, month-length or weekday rules.
  if version.week < 5,
    let laterWeek = LoaderTrainVersion(
      year: version.year, month: version.month, week: version.week + 1)
  { return laterWeek }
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
