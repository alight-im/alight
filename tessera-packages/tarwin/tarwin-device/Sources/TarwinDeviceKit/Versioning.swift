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
