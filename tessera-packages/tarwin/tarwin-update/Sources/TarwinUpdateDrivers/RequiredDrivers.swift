// Tarwin §33.3 and §29.1 with DeviceKit §19.2.3: the drivers the built-in
// devices of this system require, as the DeviceKit manager reports them, as
// the inventory a train is verified against, and the report of every driver
// that blocks a train (UP-042). For the update service, which is a process:
// DeviceKit names packages and drivers with strings.

import TarwinBoot
import TarwinDeviceKit
import TarwinUpdate

extension TarwinUpdateVersion.DriverAPIVersion {
  /// The same version as DeviceKit states it.
  public init(_ version: TarwinDeviceKit.DriverAPIVersion) {
    // DeviceKit admits years 26 to 99 and months 1 to 12, all of which this
    // type holds.
    self.init(year: UInt8(version.year), month: UInt8(version.month))!
  }

  /// This version as DeviceKit states it; nil for a month before the first
  /// Driver API version, which DeviceKit does not represent.
  public var deviceKit: TarwinDeviceKit.DriverAPIVersion? {
    TarwinDeviceKit.DriverAPIVersion(year: UInt16(year), month: UInt16(month))
  }
}

/// The required drivers of this system as an update's inventory. A driver's
/// identifier in a refusal is its position in `drivers`, the manager's
/// report: `driver(_:)` gives the package and driver it stands for.
public struct DeviceKitRequiredDrivers: RequiredDriverInventory {
  /// The manager's report: exactly the drivers built-in devices require.
  public let drivers: [RequiredDriverAPI]

  public init(_ drivers: [RequiredDriverAPI]) { self.drivers = drivers }

  public var requiredDriverCount: Int { drivers.count }

  public func requiredDriver(at index: Int) -> RequiredDriver {
    RequiredDriver(
      identifier: UInt64(index),
      api: TarwinUpdateVersion.DriverAPIVersion(drivers[index].version))
  }

  /// The package and driver a refusal's `driverBlocks` names; nil when the
  /// refusal was not made against this report.
  public func driver(_ blocking: RequiredDriver) -> RequiredDriverAPI? {
    guard blocking.identifier < UInt64(drivers.count) else { return nil }
    let driver = drivers[Int(blocking.identifier)]
    return TarwinUpdateVersion.DriverAPIVersion(driver.version) == blocking.api ? driver : nil
  }

  /// DeviceKit's decision for `train` (DK-0021): allowed, or every required
  /// driver its window excludes, in the order of the report. `installTrain`
  /// refuses exactly the trains this blocks and names the first of them.
  public func admission(of train: TarwinTrainVersion) -> TrainUpdateAdmission {
    guard let end = train.driverAPI.deviceKit else {
      // A train before the first Driver API version supports none.
      return drivers.isEmpty ? .allow : .blocked(drivers)
    }
    return admitTrainUpdate(requiredDrivers: drivers, newWindowEnd: end)
  }
}
