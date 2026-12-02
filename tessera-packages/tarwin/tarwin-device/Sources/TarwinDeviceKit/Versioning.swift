// Driver API version admission and train-update blocking (DeviceKit.md
// section 19). Pure decision logic: the manager shell and update service own
// installation state, train metadata and the user-visible report.

public enum DriverAPIAdmission: Equatable, Sendable {
  case admit
  /// DK-0020: the package targets a version outside the train's twelve-month
  /// compatibility window and cannot be bound.
  case refuseOutsideWindow
}

/// Admission for binding one driver on one train (section 19.2.2). Versions
/// inside the window are served by the manager/family compatibility layers;
/// there is no partial or reduced-feature admission.
public func admitDriverAPI(
  _ version: DriverAPIVersion, windowEnd: DriverAPIVersion
) -> DriverAPIAdmission {
  version.withinWindow(endingAt: windowEnd) ? .admit : .refuseOutsideWindow
}

/// One driver a built-in device of this system requires. The update service
/// supplies exactly the required set, not every peripheral driver that happens
/// to be installed.
public struct RequiredDriverAPI: Equatable, Sendable {
  public let package: String
  public let driver: String
  public let version: DriverAPIVersion

  public init(package: String, driver: String, version: DriverAPIVersion) {
    self.package = package
    self.driver = driver
    self.version = version
  }
}

public enum TrainUpdateAdmission: Equatable, Sendable {
  case allow
  /// DK-0021: the candidate train's window excludes these required drivers.
  /// The update service reports every blocker, not just the first.
  case blocked([RequiredDriverAPI])
}

/// Section 19.2.3: refuse a train whose Driver API window would strand a
/// driver required by a built-in device. Forcing the train anyway is outside
/// this decision; boot fallback is the kernel/update composition's behavior.
public func admitTrainUpdate(
  requiredDrivers: [RequiredDriverAPI], newWindowEnd: DriverAPIVersion
) -> TrainUpdateAdmission {
  let blocked = requiredDrivers.filter { !$0.version.withinWindow(endingAt: newWindowEnd) }
  return blocked.isEmpty ? .allow : .blocked(blocked)
}

/// The maker-notification schedule of section 19.4. Driver API versions and
/// trains are monthly, so "three months before" is exact at month precision:
/// a target leaves the window at the first train whose twelve-version window
/// no longer contains it, twelve months after the target version, and the
/// notification month is nine months after the target version.
public struct DriverAPISunsetSchedule: Equatable, Sendable {
  public let target: DriverAPIVersion
  public let makerNotification: DriverAPIVersion
  public let leavesWindow: DriverAPIVersion

  private static func addingMonths(
    _ count: Int, to version: DriverAPIVersion
  ) -> DriverAPIVersion? {
    let zeroBased = Int(version.year) * 12 + Int(version.month) - 1 + count
    return DriverAPIVersion(year: UInt16(zeroBased / 12), month: UInt16(zeroBased % 12 + 1))
  }

  public init?(target: DriverAPIVersion) {
    guard let notification = Self.addingMonths(9, to: target),
      let exit = Self.addingMonths(12, to: target)
    else { return nil }
    self.target = target
    self.makerNotification = notification
    self.leavesWindow = exit
  }

  /// Where one train sits in the lifecycle of the target version. The
  /// pipeline must emit its maker notification in `noticeMonth`; after that
  /// month but before exit the notification is late evidence, not a fresh
  /// conformance point. `outsideWindow` means the version can no longer be
  /// bound on that train at all.
  public func phase(at train: DriverAPIVersion) -> DriverAPISunsetPhase {
    if train < makerNotification { return .beforeNotice }
    if train == makerNotification { return .noticeMonth }
    if train < leavesWindow { return .afterNoticeBeforeExit }
    return .outsideWindow
  }
}

public enum DriverAPISunsetPhase: Equatable, Sendable {
  case beforeNotice
  case noticeMonth
  case afterNoticeBeforeExit
  case outsideWindow
}
