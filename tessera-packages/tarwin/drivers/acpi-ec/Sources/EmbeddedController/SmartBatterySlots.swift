// Slot-by-slot Smart Battery identity inventory behind a manager or selector.
//
// The fixed subsystem addresses do not enumerate batteries: every battery is
// reached through the shared battery address while the manager or selector
// connects one slot to the host SMBus. This probe makes that multiplexing
// explicit. It uses the manager/selector command-kind evidence of command
// 0x04 or the explicit selector-support evidence of a combined charger,
// changes only the communication-selection nibble, preserves charging and power
// connections, and restores the selection found before probing. A slot whose
// identity cannot be read remains unreadable evidence; it is never rewritten
// as an empty slot.

/// One slot's position in a Smart Battery manager or selector inventory.
/// Slots are numbered one through four exactly as the specifications number
/// the bits of the slot nibbles.
public enum SmartBatterySlotProbe: Equatable, Sendable {
  /// No identified control device and command interpretation exists, so
  /// nothing is known about the slot through this inventory. No selection
  /// transaction was attempted.
  case controlUnavailable
  /// The control device does not list this slot in its supported-battery
  /// mask. No selection transaction was attempted.
  case unsupportedSlot
  /// The slot is supported but the control device's present-state nibble
  /// says no battery is inserted. No selection transaction was attempted.
  case notPresent
  /// The slot was selected and its complete identity command set answered.
  case identity(SmartBatteryIdentitySample)
  /// The selection command for this slot did not complete successfully.
  /// Because the battery address was not read after that failure, there is
  /// no identity-sample failure to report.
  case selectionFailed(SmartBatteryCommandError)
  /// The slot was selected but its identity command set did not completely
  /// answer. This is distinct from absence: the control device reported a
  /// present battery.
  case unreadable(SmartBatteryProbeFailure)
}

/// One numbered slot entry of the inventory.
public struct SmartBatterySlotEntry: Equatable, Sendable {
  public let slot: UInt8
  public let probe: SmartBatterySlotProbe

  public init(slot: UInt8, probe: SmartBatterySlotProbe) {
    precondition((1...4).contains(slot))
    self.slot = slot
    self.probe = probe
  }
}

/// How the probe left the manager or selector communication selection.
public enum SmartBatterySelectionRestoration: Equatable, Sendable {
  /// No selection write was issued, so there was nothing to restore.
  case unchanged
  /// The original selection was written back after probing.
  case restored
  /// A restore write was necessary but failed. The exact command transport
  /// failure is retained; the battery address may still select the last
  /// probed slot.
  case failed(SmartBatteryCommandError)
  /// A selector reported a communication-selection nibble that is neither
  /// zero nor one-hot. The selector command interface defines all-ones
  /// nibbles as masks, so such a raw value cannot be restored without
  /// inventing state; probing is refused before the first selection write.
  case unrestorableSelectorSelection(UInt8)
}

/// The control-device evidence a slot inventory was able to use. At the
/// manager/selector address, command 0x04's revision nibble chooses between
/// the system-manager and selector command interpretations. In a combined
/// charger/selector, ChargerSpecInfo and command 0x24 carry the charger and
/// selector revision evidence. Missing, unreadable and reserved evidence
/// remain distinct rather than becoming an empty machine.
public enum SmartBatterySlotControlEvidence: Equatable, Sendable {
  case systemManager
  case selector
  /// The selected control location is a Smart Battery Charger whose
  /// ChargerSpecInfo selector-support bit is clear. The charger itself may
  /// be present; it simply has no selector register set to enumerate slots.
  case chargerWithoutSelector
  case chargerSelector
  /// ChargerSpecInfo carried a reserved charger-specification number, so
  /// even the meaning of its selector-support bit cannot be relied on.
  case reservedChargerSpecification(UInt8)
  case addressNotAcknowledged
  case unreadable(SmartBatteryProbeFailure)
  /// The revision nibble of command 0x04 at the manager/selector address
  /// is neither selector revision 1.0 nor a defined manager revision.
  case reservedManagerOrSelectorRevision(UInt8)
  /// The revision nibble of a combined charger/selector's command 0x24 is
  /// not selector revision 1.0.
  case reservedChargerSelectorRevision(UInt8)
}

/// Where a machine's smart-battery slot control register set lives. Most
/// systems use the reserved manager/selector address. A combined charger
/// and selector instead exposes the selector register set through the
/// charger's optional command numbers 0x21, 0x22 and 0x24; the machine
/// composition chooses that location only from ChargerSpecInfo's explicit
/// selector-support evidence.
public enum SmartBatterySlotControlLocation: Equatable, Sendable {
  case systemManagerOrSelector
  case chargerSelector
}

/// A slot inventory of one smart-battery subsystem. When `control` is not
/// an identified manager or selector, every entry is `controlUnavailable`:
/// that shape means slot-selection evidence was unavailable, never that the
/// machine has no batteries.
public struct SmartBatterySlotInventory: Equatable, Sendable {
  enum Control: Equatable, Sendable {
    case systemManager
    case selector
    case chargerSelector
  }

  public let control: SmartBatterySlotControlEvidence
  public let entries: [SmartBatterySlotEntry]
  public let restoration: SmartBatterySelectionRestoration

  public init(
    control: SmartBatterySlotControlEvidence, entries: [SmartBatterySlotEntry],
    restoration: SmartBatterySelectionRestoration
  ) {
    self.control = control
    self.entries = entries
    self.restoration = restoration
  }

  public func entry(slot: UInt8) -> SmartBatterySlotEntry? {
    entries.first { $0.slot == slot }
  }
}

/// Enumerates supported and present battery slots behind the fixed smart
/// battery subsystem addresses. The probe is synchronous and relies on the
/// host endpoint's existing serialization: no other user of the host may
/// interleave selection-dependent battery commands with the inventory.
public struct SmartBatterySlotInventoryProbe: Sendable {
  public let bus: any EmbeddedControllerSMBusEndpoint
  public let usesPacketErrorChecking: Bool
  public let controlLocation: SmartBatterySlotControlLocation

  public init(
    bus: any EmbeddedControllerSMBusEndpoint, usesPacketErrorChecking: Bool = false,
    controlLocation: SmartBatterySlotControlLocation = .systemManagerOrSelector
  ) {
    self.bus = bus
    self.usesPacketErrorChecking = usesPacketErrorChecking
    self.controlLocation = controlLocation
  }

  private func client(_ address: SmartBatteryAddress) -> SmartBatterySMBusClient {
    SmartBatterySMBusClient(
      bus: bus, address: address, usesPacketErrorChecking: usesPacketErrorChecking)
  }

  private static func control(
    of sample: SmartBatteryManagerSample
  ) -> SmartBatterySlotControlEvidence {
    switch sample.information.deviceKind {
    case .systemManager: return .systemManager
    case .selector: return .selector
    case .reserved(let revision): return .reservedManagerOrSelectorRevision(revision)
    }
  }

  private static func operationalControl(
    _ evidence: SmartBatterySlotControlEvidence
  ) -> SmartBatterySlotInventory.Control? {
    switch evidence {
    case .systemManager: return .systemManager
    case .selector: return .selector
    case .chargerSelector: return .chargerSelector
    case .chargerWithoutSelector, .reservedChargerSpecification, .addressNotAcknowledged,
      .unreadable, .reservedManagerOrSelectorRevision, .reservedChargerSelectorRevision:
      return nil
    }
  }

  private static func unavailable(
    _ evidence: SmartBatterySlotControlEvidence
  ) -> SmartBatterySlotInventory {
    SmartBatterySlotInventory(
      control: evidence,
      entries: (1...4).map {
        SmartBatterySlotEntry(slot: UInt8($0), probe: .controlUnavailable)
      }, restoration: .unchanged)
  }

  private static func selectionBit(slot: UInt8) -> UInt8 {
    UInt8(1) << UInt8(slot - 1)
  }

  private func selectForCommunication(
    _ control: SmartBatterySlotInventory.Control, client: SmartBatterySMBusClient, slot: UInt8
  ) -> Result<Void, SmartBatteryCommandError> {
    switch control {
    case .systemManager:
      return client.selectSystemManagerBattery(slot: slot)
    case .selector:
      return client.selectSelectorBatteryForCommunication(slot: slot)
    case .chargerSelector:
      return client.selectChargerSelectorBatteryForCommunication(slot: slot)
    }
  }

  private func restoreSelection(
    _ control: SmartBatterySlotInventory.Control, client: SmartBatterySMBusClient,
    originalMask: UInt8
  ) -> SmartBatterySelectionRestoration {
    let result: Result<Void, SmartBatteryCommandError>
    switch control {
    case .systemManager:
      // A manager ignores writes outside the SMB-selection nibble. Writing
      // the original nibble preserves even the composite all-ones selection
      // exactly, without touching charging or power evidence.
      result = client.writeManagerState(
        SmartBatterySystemState(rawValue: UInt16(originalMask) << 12))
    case .selector, .chargerSelector:
      if originalMask == 0 {
        result =
          control == .selector
          ? client.deselectSelectorBatteryForCommunication()
          : client.deselectChargerSelectorBatteryForCommunication()
      } else if originalMask & (originalMask - 1) == 0 {
        let slot = UInt8(originalMask.trailingZeroBitCount + 1)
        result =
          control == .selector
          ? client.selectSelectorBatteryForCommunication(slot: slot)
          : client.selectChargerSelectorBatteryForCommunication(slot: slot)
      } else {
        return .unrestorableSelectorSelection(originalMask)
      }
    }
    switch result {
    case .success: return .restored
    case .failure(let error): return .failed(error)
    }
  }

  private struct ControlSample: Sendable {
    let evidence: SmartBatterySlotControlEvidence
    let control: SmartBatterySlotInventory.Control
    let client: SmartBatterySMBusClient
    let state: SmartBatterySystemState
    let supportedBatteryMask: UInt8
  }

  private enum ControlProbeResult: Sendable {
    case sample(ControlSample)
    case unavailable(SmartBatterySlotInventory)
  }

  private static func probeFailure(
    command: UInt8, error: SmartBatteryCommandError
  ) -> SmartBatteryProbeFailure {
    SmartBatteryProbeFailure(command: command, error: error)
  }

  /// Reads exactly the control evidence of the configured location. A
  /// charger/selector is accepted only after ChargerSpecInfo's selector-
  /// support bit says the optional selector register set exists; merely
  /// receiving an answer at the optional command numbers is not evidence
  /// that they have selector meaning.
  private func probeControl() -> ControlProbeResult {
    switch controlLocation {
    case .systemManagerOrSelector:
      let managerClient = client(.systemManagerOrSelector)
      let managerProbe = SmartBatteryProbe(client: managerClient)
      let managerSample: SmartBatteryManagerSample
      do {
        managerSample = try managerProbe.manager()
      } catch let failure {
        if failure.command == SmartBatteryManagerCommand.state,
          failure.error == .deviceStatus(ECSMBusStatus.addressNotAcknowledged)
        {
          return .unavailable(Self.unavailable(.addressNotAcknowledged))
        }
        return .unavailable(Self.unavailable(.unreadable(failure)))
      }

      let evidence = Self.control(of: managerSample)
      guard let control = Self.operationalControl(evidence) else {
        return .unavailable(Self.unavailable(evidence))
      }
      return .sample(
        ControlSample(
          evidence: evidence, control: control, client: managerClient,
          state: managerSample.state,
          supportedBatteryMask: managerSample.information.supportedBatteryMask))

    case .chargerSelector:
      let chargerClient = client(.charger)
      let specification: SmartBatteryChargerSpecificationInfo
      switch chargerClient.chargerSpecificationInfo() {
      case .success(let value): specification = value
      case .failure(let error):
        let failure = Self.probeFailure(
          command: SmartBatteryChargerCommand.chargerSpecificationInfo, error: error)
        if error == .deviceStatus(ECSMBusStatus.addressNotAcknowledged) {
          return .unavailable(Self.unavailable(.addressNotAcknowledged))
        }
        return .unavailable(Self.unavailable(.unreadable(failure)))
      }
      guard (1...3).contains(specification.specification) else {
        return .unavailable(
          Self.unavailable(.reservedChargerSpecification(specification.specification)))
      }
      guard specification.selectorSupport else {
        return .unavailable(Self.unavailable(.chargerWithoutSelector))
      }

      let state: SmartBatterySystemState
      switch chargerClient.chargerSelectorState() {
      case .success(let value): state = value
      case .failure(let error):
        return .unavailable(
          Self.unavailable(
            .unreadable(
              Self.probeFailure(
                command: SmartBatteryChargerCommand.selectorState, error: error))))
      }
      let information: SmartBatterySelectorInfo
      switch chargerClient.chargerSelectorInformation() {
      case .success(let value): information = value
      case .failure(let error):
        return .unavailable(
          Self.unavailable(
            .unreadable(
              Self.probeFailure(
                command: SmartBatteryChargerCommand.selectorInformation, error: error))))
      }
      guard information.revisionCode == 1 else {
        return .unavailable(
          Self.unavailable(.reservedChargerSelectorRevision(information.revisionCode)))
      }
      return .sample(
        ControlSample(
          evidence: .chargerSelector, control: .chargerSelector, client: chargerClient,
          state: state, supportedBatteryMask: information.supportedBatteryMask))
    }
  }

  /// Reads the configured control register evidence, selects every
  /// supported slot whose presence bit is set, and reads the battery
  /// identity presented at the shared battery address for that slot. At the
  /// manager/selector location that evidence is the two common control
  /// words. At the combined charger/selector location it is ChargerSpecInfo,
  /// SelectorState and SelectorInfo at the charger's command numbers. The
  /// fixed endpoint inventory and the presently selected battery are not
  /// probed here: `SmartBatteryInventoryProbe` owns that fixed-address
  /// evidence, while this probe pays only for control evidence and the slots
  /// it changes. Supported-but-empty and unsupported slots produce no SMBus
  /// traffic.
  public func inventory() -> SmartBatterySlotInventory {
    let controlSample: ControlSample
    switch probeControl() {
    case .unavailable(let inventory): return inventory
    case .sample(let sample): controlSample = sample
    }

    let evidence = controlSample.evidence
    let control = controlSample.control
    let controlClient = controlSample.client
    let originalMask = controlSample.state.selectedBatteryMask
    if control != .systemManager, originalMask != 0, originalMask & (originalMask - 1) != 0 {
      return SmartBatterySlotInventory(
        control: evidence,
        entries: (1...4).map {
          SmartBatterySlotEntry(slot: UInt8($0), probe: .controlUnavailable)
        }, restoration: .unrestorableSelectorSelection(originalMask))
    }

    let batteryProbe = SmartBatteryProbe(client: client(.battery))
    let supported = controlSample.supportedBatteryMask
    let present = controlSample.state.batteryPresenceMask
    var entries: [SmartBatterySlotEntry] = []
    var selectionTouched = false

    for slotNumber in 1...4 {
      let slot = UInt8(slotNumber)
      let bit = Self.selectionBit(slot: slot)
      guard supported & bit != 0 else {
        entries.append(SmartBatterySlotEntry(slot: slot, probe: .unsupportedSlot))
        continue
      }
      guard present & bit != 0 else {
        entries.append(SmartBatterySlotEntry(slot: slot, probe: .notPresent))
        continue
      }

      switch selectForCommunication(control, client: controlClient, slot: slot) {
      case .failure(let error):
        selectionTouched = true
        entries.append(SmartBatterySlotEntry(slot: slot, probe: .selectionFailed(error)))
      case .success:
        selectionTouched = true
        do {
          entries.append(
            SmartBatterySlotEntry(slot: slot, probe: .identity(try batteryProbe.identity())))
        } catch let failure {
          entries.append(SmartBatterySlotEntry(slot: slot, probe: .unreadable(failure)))
        }
      }
    }

    let restoration: SmartBatterySelectionRestoration
    if selectionTouched {
      restoration = restoreSelection(control, client: controlClient, originalMask: originalMask)
    } else {
      restoration = .unchanged
    }

    return SmartBatterySlotInventory(
      control: evidence, entries: entries, restoration: restoration)
  }
}
