// The `I2C` family (DeviceKit.md section 10.3) as the driver of a device on
// the bus sees it. The controller's driver registers the family; the manager
// hands a device's driver an endpoint that reaches that one device, at the
// address the firmware gave it, and nothing else on the bus.

import TarwinDeviceKit

/// Bounds on one transaction, so neither side can make the other hold or
/// clock an unbounded amount.
public enum I2CLimits {
  public static let writeBytes = 8192
  public static let readBytes = 8192
}

/// One device on an I2C bus.
public protocol I2CDeviceEndpoint: Sendable {
  /// One transaction, waited for: the bytes of `write` are sent when there
  /// are any, then, after a repeated start, `readLength` bytes are read when
  /// that is not zero. The answer is exactly `readLength` bytes: on this bus
  /// the controller clocks every byte and the device cannot end a read.
  ///
  /// `deviceNotResponding` when the device did not acknowledge its address
  /// or the bus timed out, `hardware` when it stopped acknowledging part way
  /// or the bus was lost, `deviceRemoved` when the device or its controller
  /// is gone, `invalidRequest` for a transaction that is empty or over
  /// `I2CLimits`.
  func transfer(write: [UInt8], readLength: Int) -> Result<[UInt8], DriverError>
}

public enum I2CFamily: DeviceKitFamilyType {
  public static let familyName = "I2C"
  public typealias Implementation = any I2CDeviceEndpoint
  public typealias Client = any I2CDeviceEndpoint
}
