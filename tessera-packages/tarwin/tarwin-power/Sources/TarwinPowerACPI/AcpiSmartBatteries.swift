import TarwinFirmware

// ACPI Smart Battery subsystems (ACPI0002) are the firmware boundary for
// batteries behind an SMBus host controller rather than the control-method
// battery interface. The power package preserves only the namespace evidence
// ACPI defines here; SMBus host-controller access, charger or selector
// register traffic and alarm delivery belong to the device composition.

/// The exact subsystem configuration `_SBS` returns.
///
/// The zero form still means at most one battery, but no Smart Battery System
/// Manager or Smart Battery Selector. Every nonzero value is both the maximum
/// battery count and evidence that a manager or selector is present; ACPI
/// does not encode which of those two forms the subsystem has.
public enum AcpiSmartBatteryConfiguration: UInt32, Equatable, Sendable {
  case maximumOneWithoutManager = 0
  case maximumOneWithManager = 1
  case maximumTwoWithManager = 2
  case maximumThreeWithManager = 3
  case maximumFourWithManager = 4

  /// The platform's maximum battery count for the whole subsystem, not the
  /// number of batteries necessarily present at boot.
  public var maximumBatteries: Int {
    self == .maximumOneWithoutManager ? 1 : Int(rawValue)
  }

  /// Whether the driver must use a Smart Battery System Manager or Selector.
  public var hasSystemManagerOrSelector: Bool {
    self != .maximumOneWithoutManager
  }
}

/// One ACPI0002 Smart Battery subsystem in namespace order.
public struct AcpiSmartBatterySubsystem: Equatable, Sendable {
  public let node: AcpiNodeID
  public let configuration: AcpiSmartBatteryConfiguration

  public init(node: AcpiNodeID, configuration: AcpiSmartBatteryConfiguration) {
    self.node = node
    self.configuration = configuration
  }
}

/// Why Smart Battery subsystem evidence could not be read.
public enum AcpiSmartBatteryFailure: UInt8, Equatable, Sendable, Error {
  /// `_SBS` exists but its evaluation failed.
  case evaluation = 1
  /// `_SBS` is missing, noninteger or outside ACPI's zero-through-four
  /// subsystem vocabulary.
  case malformedSmartBattery = 2
  /// Caller-pinned scan output is too small.
  case capacity = 3
}

private func acpiSmartBatteryConfiguration<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<AcpiSmartBatteryConfiguration, AcpiSmartBatteryFailure> {
  switch acpi.ownValue(node, acpiName("_SBS")) {
  case .absent: return .failure(.malformedSmartBattery)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard let plain = acpi.plain(value), let integer = acpiUInt32(plain),
      let configuration = AcpiSmartBatteryConfiguration(rawValue: integer)
    else { return .failure(.malformedSmartBattery) }
    return .success(configuration)
  }
}

/// Scan ACPI Smart Battery subsystems in namespace order.
///
/// A device whose hardware identifier is ACPI0002 must carry valid `_SBS`
/// evidence. Values zero through four are preserved exactly; every other
/// value is malformed because ACPI defines no larger subsystem. The complete
/// namespace validates before the first row is published, and capacity or
/// malformed firmware leaves caller storage untouched. The scan does not
/// infer present batteries, charging state or SMBus topology.
public func acpiSmartBatterySubsystems<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  subsystems: UnsafeMutableBufferPointer<AcpiSmartBatterySubsystem>
) -> Result<Int, AcpiSmartBatteryFailure> {
  var pending: [AcpiSmartBatterySubsystem] = []
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.hardwareIdentifier(of: node, is: Array("ACPI0002".utf8)) else { continue }
    switch acpiSmartBatteryConfiguration(&acpi, device: node) {
    case .failure(let failure): return .failure(failure)
    case .success(let configuration):
      pending.append(AcpiSmartBatterySubsystem(node: node, configuration: configuration))
    }
  }
  guard pending.count <= subsystems.count else { return .failure(.capacity) }
  for (index, subsystem) in pending.enumerated() {
    subsystems.initializeElement(at: index, to: subsystem)
  }
  return .success(pending.count)
}

/// The SMBus generation an ACPI embedded-controller host controller implements.
public enum AcpiSmbusHostControllerVersion: UInt8, Equatable, Sendable {
  /// ACPI0001, the EC-based SMBus 1.0 host-controller interface.
  case smbus1 = 1
  /// ACPI0005, the EC-based SMBus 2.0 host-controller interface.
  case smbus2 = 2
}

/// One EC-based SMBus host controller in namespace order.
public struct AcpiSmbusHostController: Equatable, Sendable {
  public let node: AcpiNodeID
  public let version: AcpiSmbusHostControllerVersion
  /// The most significant `_EC` byte: the host controller's base offset in
  /// the flat 256-byte embedded-controller address space.
  public let embeddedControllerOffset: UInt8
  /// The least significant `_EC` byte: the embedded-controller query value
  /// used for every SMBus event from this host controller.
  public let queryValue: UInt8

  public init(
    node: AcpiNodeID, version: AcpiSmbusHostControllerVersion,
    embeddedControllerOffset: UInt8, queryValue: UInt8
  ) {
    self.node = node
    self.version = version
    self.embeddedControllerOffset = embeddedControllerOffset
    self.queryValue = queryValue
  }
}

/// Why EC-based SMBus host-controller evidence could not be read.
public enum AcpiSmbusHostControllerFailure: UInt8, Equatable, Sendable, Error {
  /// `_EC` exists but its evaluation failed.
  case evaluation = 1
  /// `_EC` is missing, noninteger or wider than ACPI's WORD.
  case malformedHostController = 2
  /// Caller-pinned scan output is too small.
  case capacity = 3
}

private func acpiSmbusHostControllerEvidence<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  version: AcpiSmbusHostControllerVersion
) -> Result<AcpiSmbusHostController, AcpiSmbusHostControllerFailure> {
  switch acpi.ownValue(node, acpiName("_EC")) {
  case .absent: return .failure(.malformedHostController)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard let plain = acpi.plain(value), case .integer(let integer) = plain,
      integer <= 0xffff
    else { return .failure(.malformedHostController) }
    return .success(
      AcpiSmbusHostController(
        node: node, version: version,
        embeddedControllerOffset: UInt8(integer >> 8),
        queryValue: UInt8(truncatingIfNeeded: integer)))
  }
}

/// Scan EC-based SMBus host controllers in namespace order.
///
/// ACPI0001 and ACPI0005 both use `_EC` as a WORD whose most significant
/// byte is the controller offset in embedded-controller space and whose
/// least significant byte is the query value for all SMBus events. The scan
/// preserves those bytes exactly. The complete namespace validates before
/// the first row is published; malformed firmware or capacity publishes
/// nothing. Operation regions, slave-device inventory, register access and
/// alarm delivery remain host-controller device composition.
public func acpiSmbusHostControllers<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  controllers: UnsafeMutableBufferPointer<AcpiSmbusHostController>
) -> Result<Int, AcpiSmbusHostControllerFailure> {
  var pending: [AcpiSmbusHostController] = []
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    let version: AcpiSmbusHostControllerVersion?
    if acpi.hardwareIdentifier(of: node, is: Array("ACPI0001".utf8)) {
      version = .smbus1
    } else if acpi.hardwareIdentifier(of: node, is: Array("ACPI0005".utf8)) {
      version = .smbus2
    } else {
      version = nil
    }
    guard let version else { continue }
    switch acpiSmbusHostControllerEvidence(&acpi, device: node, version: version) {
    case .failure(let failure): return .failure(failure)
    case .success(let controller): pending.append(controller)
    }
  }
  guard pending.count <= controllers.count else { return .failure(.capacity) }
  for (index, controller) in pending.enumerated() {
    controllers.initializeElement(at: index, to: controller)
  }
  return .success(pending.count)
}
