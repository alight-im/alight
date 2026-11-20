/// A Tarwin train version (`YY.M.W`). Validity ranges match the native-image
/// wire representation: nonzero two-digit year, calendar month 1...12 and
/// week 1...5.
public struct TarwinTrainVersion: Equatable {
  public let year: UInt8
  public let month: UInt8
  public let week: UInt8

  public init?(year: UInt8, month: UInt8, week: UInt8) {
    guard (1...99).contains(year), (1...12).contains(month), (1...5).contains(week)
    else { return nil }
    self.year = year
    self.month = month
    self.week = week
  }

  private init(uncheckedYear year: UInt8, month: UInt8, week: UInt8) {
    self.year = year
    self.month = month
    self.week = week
  }

  /// The train of the normative 26.11.1 specification implemented here.
  public static var current: TarwinTrainVersion {
    TarwinTrainVersion(uncheckedYear: 26, month: 11, week: 1)
  }
}

private func trainPrecedes(_ lhs: TarwinTrainVersion, _ rhs: TarwinTrainVersion) -> Bool {
  if lhs.year != rhs.year { return lhs.year < rhs.year }
  if lhs.month != rhs.month { return lhs.month < rhs.month }
  return lhs.week < rhs.week
}

/// Validate the caller's approved release window. It is explicit rather than
/// recomputed from calendar arithmetic: at most the 52 trains ending at the
/// current train, strictly ordered and without duplicates. Early trains have
/// fewer than 52 approved predecessors.
public func validBootTrainWindow(
  current: TarwinTrainVersion, history: UnsafeBufferPointer<TarwinTrainVersion>
) -> Bool {
  guard !history.isEmpty, history.count <= 52, history[history.count - 1] == current
  else { return false }
  for i in 1..<history.count where !trainPrecedes(history[i - 1], history[i]) {
    return false
  }
  return true
}

/// Accept a TBIB producer only when its exact train appears in the validated
/// approved window ending at the receiving kernel's train.
public func bootTrainAccepted(
  producerYear: UInt8, producerMonth: UInt8, producerWeek: UInt8,
  current: TarwinTrainVersion, history: UnsafeBufferPointer<TarwinTrainVersion>
) -> Bool {
  guard let producer = TarwinTrainVersion(
    year: producerYear, month: producerMonth, week: producerWeek),
    validBootTrainWindow(current: current, history: history)
  else { return false }
  for train in history where train == producer { return true }
  return false
}
