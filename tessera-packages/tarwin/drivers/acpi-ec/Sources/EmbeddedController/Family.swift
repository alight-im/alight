// The `EmbeddedController` family: the controller's address space and its
// events, as the controller's driver offers them to whoever runs the
// platform's firmware methods. ACPI firmware reads the battery, the lid and
// the like through fields of the controller's address space, and names a
// method (`_Qxx`) to run for each event the controller raises.

import TarwinDeviceKit

public protocol EmbeddedControllerEndpoint: Sendable {
  /// `count` bytes of the controller's address space from `offset`. A range
  /// that leaves the 256 bytes is `invalidRequest`; `deviceNotResponding`
  /// when the controller did not answer in time.
  func read(offset: UInt8, count: Int) -> Result<[UInt8], DriverError>
  func write(offset: UInt8, bytes: [UInt8]) -> Result<Void, DriverError>
  /// The numbers of the events the controller raised since they were last
  /// taken, oldest first. The driver holds a bounded number and leaves the
  /// rest with the controller until these are taken.
  func takeQueries() -> Result<[UInt8], DriverError>
}

public enum EmbeddedControllerFamily: DeviceKitFamilyType {
  public static let familyName = "EmbeddedController"
  public typealias Implementation = any EmbeddedControllerEndpoint
  public typealias Client = any EmbeddedControllerEndpoint
}

/// The SMBus host-controller endpoint a child `ACPI0001`/`ACPI0005` node
/// offers to the process that serves firmware's SMBus operation regions.
/// It is deliberately the host-controller interface, not general access to
/// the bus: protocol, address, command and data are exactly those of the
/// ACPI register interface, so the host keeps its firmware-defined access
/// restrictions.
public protocol EmbeddedControllerSMBusEndpoint: Sendable {
  /// The embedded-controller query value the host raises for completion and
  /// alarm events, the low byte of its `_EC` value.
  var query: UInt8 { get }
  func execute(
    protocol protocolValue: UInt8, address: UInt8, command: UInt8, data: [UInt8]
  ) -> Result<ECSMBusReply, DriverError>
  func takeAlarm() -> Result<(address: UInt8, data: ECSMBusAlarmData)?, DriverError>
}

extension EmbeddedControllerSMBus: EmbeddedControllerSMBusEndpoint {}

public enum EmbeddedControllerSMBusFamily: DeviceKitFamilyType {
  public static let familyName = "EmbeddedControllerSMBus"
  public typealias Implementation = any EmbeddedControllerSMBusEndpoint
  public typealias Client = any EmbeddedControllerSMBusEndpoint
}
