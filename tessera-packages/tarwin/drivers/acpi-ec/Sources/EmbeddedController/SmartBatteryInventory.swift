// Smart Battery subsystem inventory over an EC-based SMBus host.
//
// The subsystem uses three reserved seven-bit addresses, but SMBus itself
// has no enumeration command and a Smart Battery Selector multiplexes several
// batteries behind the single battery address. Inventory is therefore exact
// endpoint evidence, not a claim that every physical battery was found: the
// charger, manager or selector, and presently selected battery are each
// probed at their reserved address. An address-not-acknowledged answer is
// preserved as that SMBus fact rather than being rewritten as removal or as
// a power policy decision.

/// The result of probing one smart-battery subsystem endpoint. A complete
/// sample means every command of that endpoint's probe answered. An address
/// not acknowledged means the first probe command completed with exactly
/// that SMBus status. Any other failure means the endpoint cannot be
/// classified absent: a device may be present but broken, may not implement
/// a command this package requires, or may have disappeared in the middle
/// of the sample, so the exact probe failure is retained.
public enum SmartBatteryEndpointProbe<Sample: Equatable & Sendable>: Equatable, Sendable {
  case sample(Sample)
  case addressNotAcknowledged
  case unreadable(SmartBatteryProbeFailure)

  public var sample: Sample? {
    guard case .sample(let sample) = self else { return nil }
    return sample
  }

  public var failure: SmartBatteryProbeFailure? {
    guard case .unreadable(let failure) = self else { return nil }
    return failure
  }
}

/// The fixed-address inventory of one smart-battery subsystem on one SMBus
/// host. `selectedBattery` is the battery currently presented at the shared
/// battery address. In a manager or selector system it is not evidence about
/// the identity of batteries in unselected slots; those slots exist only in
/// the manager sample's supported and present masks until the machine
/// composition selects them.
public struct SmartBatterySubsystemInventory: Equatable, Sendable {
  public let charger: SmartBatteryEndpointProbe<SmartBatteryChargerSample>
  public let managerOrSelector: SmartBatteryEndpointProbe<SmartBatteryManagerSample>
  public let selectedBattery: SmartBatteryEndpointProbe<SmartBatteryIdentitySample>

  public init(
    charger: SmartBatteryEndpointProbe<SmartBatteryChargerSample>,
    managerOrSelector: SmartBatteryEndpointProbe<SmartBatteryManagerSample>,
    selectedBattery: SmartBatteryEndpointProbe<SmartBatteryIdentitySample>
  ) {
    self.charger = charger
    self.managerOrSelector = managerOrSelector
    self.selectedBattery = selectedBattery
  }

  /// The slots the manager or selector says the subsystem supports. Nil is
  /// exact absence of evidence: no manager answered, or its sample could not
  /// be read; it is never treated as zero supported batteries.
  public var supportedBatteryMask: UInt8? {
    managerOrSelector.sample?.information.supportedBatteryMask
  }

  /// The slots the manager or selector says presently contain batteries.
  public var presentBatteryMask: UInt8? {
    managerOrSelector.sample?.state.batteryPresenceMask
  }

  /// The manager or selector SMB-selection nibble in slot-bit numbering, or
  /// nil where no common endpoint sample exists. Fifteen is a manager's
  /// composite selection, not a fifth slot.
  public var selectedBatteryMask: UInt8? {
    managerOrSelector.sample?.state.selectedBatteryMask
  }
  /// The manager-or-selector command interpretation declared by the
  /// revision nibble, when that endpoint produced its common sample. A
  /// reserved revision remains reserved here rather than being guessed.
  public var controlDeviceKind: SmartBatteryControlDeviceKind? {
    managerOrSelector.sample?.information.deviceKind
  }
}

/// Probes the three reserved smart-battery subsystem addresses of one host.
/// The host serializes every transaction; probing one endpoint completely
/// before the next keeps each sample at its own command boundary and leaves
/// no host register state behind.
public struct SmartBatteryInventoryProbe: Sendable {
  public let bus: any EmbeddedControllerSMBusEndpoint
  public let usesPacketErrorChecking: Bool

  public init(bus: any EmbeddedControllerSMBusEndpoint, usesPacketErrorChecking: Bool = false) {
    self.bus = bus
    self.usesPacketErrorChecking = usesPacketErrorChecking
  }

  private func client(_ address: SmartBatteryAddress) -> SmartBatterySMBusClient {
    SmartBatterySMBusClient(
      bus: bus, address: address, usesPacketErrorChecking: usesPacketErrorChecking)
  }

  private func probe<Sample>(
    firstCommand: UInt8,
    _ read: () throws(SmartBatteryProbeFailure) -> Sample
  ) -> SmartBatteryEndpointProbe<Sample> {
    do {
      return .sample(try read())
    } catch let failure {
      if failure.command == firstCommand,
        failure.error == .deviceStatus(ECSMBusStatus.addressNotAcknowledged)
      {
        return .addressNotAcknowledged
      }
      return .unreadable(failure)
    }
  }

  /// Reads the charger, manager or selector, and selected battery samples
  /// in reserved-address order. The probes are independent: one missing or
  /// unreadable endpoint does not suppress evidence the other endpoints
  /// answer.
  public func inventory() -> SmartBatterySubsystemInventory {
    let chargerProbe = SmartBatteryProbe(client: client(.charger))
    let charger = probe(firstCommand: SmartBatteryChargerCommand.chargerSpecificationInfo) {
      () throws(SmartBatteryProbeFailure) in
      try chargerProbe.charger()
    }

    let managerProbe = SmartBatteryProbe(client: client(.systemManagerOrSelector))
    let manager = probe(firstCommand: SmartBatteryManagerCommand.state) {
      () throws(SmartBatteryProbeFailure) in
      try managerProbe.manager()
    }

    let batteryProbe = SmartBatteryProbe(client: client(.battery))
    let battery = probe(firstCommand: SmartBatteryCommand.remainingCapacityAlarm) {
      () throws(SmartBatteryProbeFailure) in
      try batteryProbe.identity()
    }

    return SmartBatterySubsystemInventory(
      charger: charger, managerOrSelector: manager, selectedBattery: battery)
  }
}
