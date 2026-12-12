import EmbeddedController
import Synchronization
import TarwinDeviceKit
import XCTest

/// Slot-selection inventory tests against a synchronous endpoint model that
/// multiplexes battery identity evidence by the manager or selector's SMB
/// selection nibble. The model is intentionally at the command boundary: it
/// records exact selection words and answers only the presently selected
/// battery's identity commands.
final class SmartBatterySlotInventoryTests: XCTestCase {
  private struct Identity: Sendable {
    var words: [UInt8: UInt16]
    var blocks: [UInt8: [UInt8]]

    init(serial: UInt16, name: String, omitting omittedCommand: UInt8? = nil) {
      var words: [UInt8: UInt16] = [
        SmartBatteryCommand.remainingCapacityAlarm: 400,
        SmartBatteryCommand.remainingTimeAlarm: 20,
        SmartBatteryCommand.batteryMode: 0,
        SmartBatteryCommand.fullChargeCapacity: 4_200,
        SmartBatteryCommand.cycleCount: 17,
        SmartBatteryCommand.designCapacity: 4_800,
        SmartBatteryCommand.designVoltage: 11_100,
        SmartBatteryCommand.specificationInfo: 0x2131,
        SmartBatteryCommand.manufactureDate: 0x4aad,
        SmartBatteryCommand.serialNumber: serial,
      ]
      if let omittedCommand { words.removeValue(forKey: omittedCommand) }
      self.words = words
      blocks = [
        SmartBatteryCommand.manufacturerName: Array("maker".utf8),
        SmartBatteryCommand.deviceName: Array(name.utf8),
        SmartBatteryCommand.deviceChemistry: Array("LION".utf8),
      ]
    }
  }

  private enum ControlModel: Sendable {
    case systemManager
    case selector
    case reserved(UInt8)
  }

  private final class Endpoint: EmbeddedControllerSMBusEndpoint, @unchecked Sendable {
    struct State: Sendable {
      var control: ControlModel
      var selectedMask: UInt8
      var presenceMask: UInt8
      var supportedMask: UInt8
      var identities: [UInt8: Identity]
      var controlPresent: Bool
      var informationPresent: Bool
      var chargerPresent: Bool
      var chargerSpecification: UInt8
      var chargerSelectorSupport: Bool
      var chargerSelectorRevision: UInt8
      var failingSelectionWrites: Set<UInt16>
      var selectionWrites: [UInt16] = []
      var selectionCommands: [UInt8] = []
      var batteryCommands: [UInt8] = []
    }

    let query: UInt8 = 0x30
    private let state: Mutex<State>

    init(
      control: ControlModel, selectedMask: UInt8, presenceMask: UInt8, supportedMask: UInt8 = 0x0f,
      identities: [UInt8: Identity], controlPresent: Bool = true, informationPresent: Bool = true,
      chargerPresent: Bool = true, chargerSpecification: UInt8 = 3,
      chargerSelectorSupport: Bool = true,
      chargerSelectorRevision: UInt8 = 1, failingSelectionWrites: Set<UInt16> = []
    ) {
      state = Mutex(
        State(
          control: control, selectedMask: selectedMask, presenceMask: presenceMask,
          supportedMask: supportedMask, identities: identities, controlPresent: controlPresent,
          informationPresent: informationPresent, chargerPresent: chargerPresent,
          chargerSpecification: chargerSpecification,
          chargerSelectorSupport: chargerSelectorSupport,
          chargerSelectorRevision: chargerSelectorRevision,
          failingSelectionWrites: failingSelectionWrites))
    }

    var selectionWrites: [UInt16] { state.withLock { $0.selectionWrites } }
    var selectionCommands: [UInt8] { state.withLock { $0.selectionCommands } }
    var batteryCommands: [UInt8] { state.withLock { $0.batteryCommands } }
    var finalSelectedMask: UInt8 { state.withLock { $0.selectedMask } }

    private func reply(_ status: UInt8, _ data: [UInt8] = []) -> Result<ECSMBusReply, DriverError> {
      .success(ECSMBusReply(status: status, data: data))
    }

    private func wordReply(_ word: UInt16) -> Result<ECSMBusReply, DriverError> {
      reply(ECSMBusStatus.ok, [UInt8(truncatingIfNeeded: word), UInt8(word >> 8)])
    }

    func execute(
      protocol protocolValue: UInt8, address: UInt8, command: UInt8, data: [UInt8]
    ) -> Result<ECSMBusReply, DriverError> {
      state.withLock { state in
        let operation = protocolValue & 0x7f
        switch address {
        case SmartBatteryAddress.systemManagerOrSelector.rawValue:
          guard state.controlPresent else { return reply(ECSMBusStatus.addressNotAcknowledged) }
          switch (operation, command) {
          case (ECSMBusProtocol.readWord, SmartBatteryManagerCommand.state):
            return wordReply(UInt16(state.selectedMask) << 12 | UInt16(state.presenceMask))
          case (ECSMBusProtocol.readWord, SmartBatteryManagerCommand.information):
            guard state.informationPresent else { return reply(ECSMBusStatus.deviceError) }
            let revision: UInt16
            switch state.control {
            case .systemManager: revision = 8
            case .selector: revision = 1
            case .reserved(let value): revision = UInt16(value)
            }
            return wordReply(revision << 4 | UInt16(state.supportedMask))
          case (ECSMBusProtocol.writeWord, SmartBatteryManagerCommand.state):
            guard data.count >= 2 else { return reply(ECSMBusStatus.deviceError) }
            let value = UInt16(data[0]) | UInt16(data[1]) << 8
            state.selectionWrites.append(value)
            state.selectionCommands.append(command)
            guard !state.failingSelectionWrites.contains(value) else {
              return reply(ECSMBusStatus.deviceError)
            }
            state.selectedMask = UInt8(value >> 12)
            return reply(ECSMBusStatus.ok)
          default:
            return reply(ECSMBusStatus.deviceError)
          }
        case SmartBatteryAddress.charger.rawValue:
          guard state.chargerPresent else { return reply(ECSMBusStatus.addressNotAcknowledged) }
          switch (operation, command) {
          case (ECSMBusProtocol.readWord, SmartBatteryChargerCommand.chargerSpecificationInfo):
            return wordReply(
              (state.chargerSelectorSupport ? 0x0010 : 0) | UInt16(state.chargerSpecification))
          case (ECSMBusProtocol.readWord, SmartBatteryChargerCommand.selectorState):
            return wordReply(UInt16(state.selectedMask) << 12 | UInt16(state.presenceMask))
          case (ECSMBusProtocol.readWord, SmartBatteryChargerCommand.selectorInformation):
            return wordReply(UInt16(state.chargerSelectorRevision) << 4 | UInt16(state.supportedMask))
          case (ECSMBusProtocol.writeWord, SmartBatteryChargerCommand.selectorState):
            guard data.count >= 2 else { return reply(ECSMBusStatus.deviceError) }
            let value = UInt16(data[0]) | UInt16(data[1]) << 8
            state.selectionWrites.append(value)
            state.selectionCommands.append(command)
            guard !state.failingSelectionWrites.contains(value) else {
              return reply(ECSMBusStatus.deviceError)
            }
            state.selectedMask = UInt8(value >> 12)
            return reply(ECSMBusStatus.ok)
          default:
            return reply(ECSMBusStatus.deviceError)
          }
        case SmartBatteryAddress.battery.rawValue:
          guard let identity = state.identities[state.selectedMask] else {
            return reply(ECSMBusStatus.addressNotAcknowledged)
          }
          state.batteryCommands.append(command)
          switch operation {
          case ECSMBusProtocol.readWord:
            guard let word = identity.words[command] else {
              return reply(ECSMBusStatus.deviceError)
            }
            return wordReply(word)
          case ECSMBusProtocol.readBlock:
            guard let block = identity.blocks[command] else {
              return reply(ECSMBusStatus.deviceError)
            }
            return reply(ECSMBusStatus.ok, block)
          default:
            return reply(ECSMBusStatus.deviceError)
          }
        default:
          return reply(ECSMBusStatus.addressNotAcknowledged)
        }
      }
    }

    func takeAlarm() -> Result<(address: UInt8, data: ECSMBusAlarmData)?, DriverError> {
      .success(nil)
    }
  }

  func testManagerInventorySelectsOnlySupportedPresentSlotsAndRestoresSelection() {
    let endpoint = Endpoint(
      control: .systemManager, selectedMask: 0x2, presenceMask: 0x5,
      identities: [
        0x1: Identity(serial: 0x1111, name: "first"),
        0x4: Identity(serial: 0x3333, name: "third"),
      ])

    let inventory = SmartBatterySlotInventoryProbe(bus: endpoint).inventory()

    XCTAssertEqual(inventory.control, .systemManager)
    XCTAssertEqual(inventory.restoration, .restored)
    guard case .identity(let first)? = inventory.entry(slot: 1)?.probe else {
      return XCTFail("slot one was not read")
    }
    XCTAssertEqual(first.serialNumber, 0x1111)
    XCTAssertEqual(first.remainingTimeAlarm, 20)
    XCTAssertEqual(first.manufactureDate, SmartBatteryManufactureDate(rawValue: 0x4aad))
    XCTAssertEqual(first.deviceName, Array("first".utf8))
    XCTAssertEqual(inventory.entry(slot: 2)?.probe, .notPresent)
    guard case .identity(let third)? = inventory.entry(slot: 3)?.probe else {
      return XCTFail("slot three was not read")
    }
    XCTAssertEqual(third.serialNumber, 0x3333)
    XCTAssertEqual(inventory.entry(slot: 4)?.probe, .notPresent)

    XCTAssertEqual(endpoint.selectionWrites, [0x1000, 0x4000, 0x2000])
    XCTAssertEqual(endpoint.finalSelectedMask, 0x2)
  }

  func testSelectorInventoryUsesDoNotModifyMasksAndRestoresZeroSelection() {
    let endpoint = Endpoint(
      control: .selector, selectedMask: 0, presenceMask: 0x2,
      identities: [0x2: Identity(serial: 0x2222, name: "second")])

    let inventory = SmartBatterySlotInventoryProbe(bus: endpoint).inventory()

    XCTAssertEqual(inventory.control, .selector)
    XCTAssertEqual(inventory.restoration, .restored)
    guard case .identity(let second)? = inventory.entry(slot: 2)?.probe else {
      return XCTFail("slot two was not read")
    }
    XCTAssertEqual(second.serialNumber, 0x2222)
    XCTAssertEqual(endpoint.selectionWrites, [0x2fff, 0x0fff])
    XCTAssertEqual(endpoint.finalSelectedMask, 0)
  }

  func testSelectorInventoryRestoresAOneHotSelectionExactly() {
    let endpoint = Endpoint(
      control: .selector, selectedMask: 0x2, presenceMask: 0x3, supportedMask: 0x3,
      identities: [
        0x1: Identity(serial: 0x1111, name: "first"),
        0x2: Identity(serial: 0x2222, name: "second"),
      ])

    let inventory = SmartBatterySlotInventoryProbe(bus: endpoint).inventory()

    guard case .identity? = inventory.entry(slot: 1)?.probe,
      case .identity? = inventory.entry(slot: 2)?.probe
    else { return XCTFail("both present selector slots were not inventoried") }
    XCTAssertEqual(inventory.restoration, .restored)
    XCTAssertEqual(endpoint.selectionWrites, [0x1fff, 0x2fff, 0x2fff])
    XCTAssertEqual(endpoint.finalSelectedMask, 0x2)
  }

  func testManagerInventoryRestoresTheCompositeSelectionNibbleExactly() {
    let endpoint = Endpoint(
      control: .systemManager, selectedMask: 0x0f, presenceMask: 0x1, supportedMask: 0x1,
      identities: [0x1: Identity(serial: 0x1111, name: "first")])

    let inventory = SmartBatterySlotInventoryProbe(bus: endpoint).inventory()

    guard case .identity? = inventory.entry(slot: 1)?.probe else {
      return XCTFail("the present manager slot was not inventoried")
    }
    XCTAssertEqual(inventory.restoration, .restored)
    XCTAssertEqual(endpoint.selectionWrites, [0x1000, 0xf000])
    XCTAssertEqual(endpoint.finalSelectedMask, 0x0f)
  }

  func testUnreadableSelectedIdentityIsNotReclassifiedAsAbsence() {
    let endpoint = Endpoint(
      control: .systemManager, selectedMask: 0x1, presenceMask: 0x1,
      identities: [
        0x1: Identity(
          serial: 0x1111, name: "first", omitting: SmartBatteryCommand.serialNumber)
      ])

    let inventory = SmartBatterySlotInventoryProbe(bus: endpoint).inventory()

    guard case .unreadable(let failure)? = inventory.entry(slot: 1)?.probe else {
      return XCTFail("a partial identity became an empty slot or a successful sample")
    }
    XCTAssertEqual(failure.command, SmartBatteryCommand.serialNumber)
    XCTAssertEqual(failure.error, .deviceStatus(ECSMBusStatus.deviceError))
    XCTAssertEqual(inventory.restoration, .restored)
    XCTAssertEqual(endpoint.finalSelectedMask, 0x1)
  }

  func testFailedSelectionDoesNotConsumeTheSlotOrPreventRestoration() {
    // The original selection is zero so the failing slot-one selection word
    // is not the same write as restoration. The endpoint leaves its selection
    // unchanged when it completes a write with device-error, exactly the
    // transport evidence the probe must preserve.
    let endpoint = Endpoint(
      control: .systemManager, selectedMask: 0, presenceMask: 0x3, supportedMask: 0x3,
      identities: [
        0x1: Identity(serial: 0x1111, name: "first"),
        0x2: Identity(serial: 0x2222, name: "second"),
      ], failingSelectionWrites: [0x1000])

    let inventory = SmartBatterySlotInventoryProbe(bus: endpoint).inventory()

    guard case .selectionFailed(let selectionError)? = inventory.entry(slot: 1)?.probe else {
      return XCTFail("the failed slot-one selection became identity or absence evidence")
    }
    XCTAssertEqual(selectionError, .deviceStatus(ECSMBusStatus.deviceError))
    guard case .identity(let second)? = inventory.entry(slot: 2)?.probe else {
      return XCTFail("a later selectable slot was not probed after slot one's failure")
    }
    XCTAssertEqual(second.serialNumber, 0x2222)
    XCTAssertEqual(inventory.entry(slot: 3)?.probe, .unsupportedSlot)
    XCTAssertEqual(inventory.entry(slot: 4)?.probe, .unsupportedSlot)
    XCTAssertEqual(inventory.restoration, .restored)
    XCTAssertEqual(endpoint.selectionWrites, [0x1000, 0x2000, 0x0000])
    XCTAssertEqual(endpoint.batteryCommands.count, 13)
    XCTAssertEqual(endpoint.finalSelectedMask, 0)
  }

  func testReservedControlRevisionProducesNoSelectionTraffic() {
    let endpoint = Endpoint(
      control: .reserved(2), selectedMask: 0x1, presenceMask: 0x1,
      identities: [0x1: Identity(serial: 0x1111, name: "first")])

    let inventory = SmartBatterySlotInventoryProbe(bus: endpoint).inventory()

    XCTAssertEqual(inventory.control, .reservedManagerOrSelectorRevision(2))
    XCTAssertTrue(inventory.entries.allSatisfy { $0.probe == .controlUnavailable })
    XCTAssertEqual(inventory.restoration, .unchanged)
    XCTAssertEqual(endpoint.selectionWrites, [])
    XCTAssertEqual(endpoint.batteryCommands, [])
  }

  func testInvalidSelectorSelectionIsNotTouchedWhenItCannotBeRestored() {
    let endpoint = Endpoint(
      control: .selector, selectedMask: 0x3, presenceMask: 0x1,
      identities: [0x1: Identity(serial: 0x1111, name: "first")])

    let inventory = SmartBatterySlotInventoryProbe(bus: endpoint).inventory()

    XCTAssertEqual(inventory.control, .selector)
    XCTAssertEqual(inventory.restoration, .unrestorableSelectorSelection(0x3))
    XCTAssertTrue(inventory.entries.allSatisfy { $0.probe == .controlUnavailable })
    XCTAssertEqual(endpoint.selectionWrites, [])
    XCTAssertEqual(endpoint.batteryCommands, [])
    XCTAssertEqual(endpoint.finalSelectedMask, 0x3)
  }

  func testSupportedButEmptySlotsProduceNoBatteryCommands() {
    let endpoint = Endpoint(
      control: .systemManager, selectedMask: 0x1, presenceMask: 0x1, supportedMask: 0x3,
      identities: [0x1: Identity(serial: 0x1111, name: "first")])

    let inventory = SmartBatterySlotInventoryProbe(bus: endpoint).inventory()

    guard case .identity? = inventory.entry(slot: 1)?.probe else {
      return XCTFail("slot one was not read")
    }
    XCTAssertEqual(inventory.entry(slot: 2)?.probe, .notPresent)
    XCTAssertEqual(inventory.entry(slot: 3)?.probe, .unsupportedSlot)
    XCTAssertEqual(inventory.entry(slot: 4)?.probe, .unsupportedSlot)
    let readsAfterFirstSelection = endpoint.batteryCommands
    XCTAssertEqual(
      readsAfterFirstSelection,
      [
        SmartBatteryCommand.remainingCapacityAlarm, SmartBatteryCommand.remainingTimeAlarm,
        SmartBatteryCommand.batteryMode, SmartBatteryCommand.fullChargeCapacity,
        SmartBatteryCommand.cycleCount, SmartBatteryCommand.designCapacity,
        SmartBatteryCommand.designVoltage, SmartBatteryCommand.specificationInfo,
        SmartBatteryCommand.manufactureDate, SmartBatteryCommand.serialNumber,
        SmartBatteryCommand.manufacturerName, SmartBatteryCommand.deviceName,
        SmartBatteryCommand.deviceChemistry,
      ])
    XCTAssertEqual(endpoint.selectionWrites, [0x1000, 0x1000])
  }

  func testRestoreFailureKeepsTheExactFailureAndFinalSelectionVisible() {
    // Only slot two is a probe candidate, so the failing slot-one word is
    // solely the restore of the original slot-one selection.
    let restoringEndpoint = Endpoint(
      control: .systemManager, selectedMask: 0x1, presenceMask: 0x2,
      identities: [0x2: Identity(serial: 0x2222, name: "second")],
      failingSelectionWrites: [0x1000])
    let inventory = SmartBatterySlotInventoryProbe(bus: restoringEndpoint).inventory()

    guard case .identity? = inventory.entry(slot: 2)?.probe else {
      return XCTFail("slot two was not read before the restore failure")
    }
    guard case .failed(let error) = inventory.restoration else {
      return XCTFail("the failed restore write was hidden")
    }
    XCTAssertEqual(error, .deviceStatus(ECSMBusStatus.deviceError))
    XCTAssertEqual(restoringEndpoint.selectionWrites, [0x2000, 0x1000])
    XCTAssertEqual(restoringEndpoint.finalSelectedMask, 0x2)
  }

  func testCombinedChargerSelectorUsesOptionalSelectorCommands() {
    let endpoint = Endpoint(
      control: .selector, selectedMask: 0, presenceMask: 0x2,
      identities: [0x2: Identity(serial: 0x2222, name: "second")])

    let inventory = SmartBatterySlotInventoryProbe(
      bus: endpoint, controlLocation: .chargerSelector
    ).inventory()

    XCTAssertEqual(inventory.control, .chargerSelector)
    XCTAssertEqual(inventory.restoration, .restored)
    guard case .identity(let second)? = inventory.entry(slot: 2)?.probe else {
      return XCTFail("the combined charger/selector slot was not read")
    }
    XCTAssertEqual(second.serialNumber, 0x2222)
    XCTAssertEqual(endpoint.selectionWrites, [0x2fff, 0x0fff])
    XCTAssertEqual(
      endpoint.selectionCommands,
      [SmartBatteryChargerCommand.selectorState, SmartBatteryChargerCommand.selectorState])
    XCTAssertEqual(endpoint.finalSelectedMask, 0)
  }

  func testChargerWithoutSelectorSupportBitIsNotUsedAsAControlDevice() {
    let endpoint = Endpoint(
      control: .selector, selectedMask: 0, presenceMask: 0x2,
      identities: [0x2: Identity(serial: 0x2222, name: "second")],
      chargerSelectorSupport: false)

    let inventory = SmartBatterySlotInventoryProbe(
      bus: endpoint, controlLocation: .chargerSelector
    ).inventory()

    XCTAssertEqual(inventory.control, .chargerWithoutSelector)
    XCTAssertTrue(inventory.entries.allSatisfy { $0.probe == .controlUnavailable })
    XCTAssertEqual(inventory.restoration, .unchanged)
    XCTAssertEqual(endpoint.selectionWrites, [])
    XCTAssertEqual(endpoint.batteryCommands, [])
  }

  func testReservedChargerSpecificationProducesNoSelectionTraffic() {
    let endpoint = Endpoint(
      control: .selector, selectedMask: 0, presenceMask: 0x2,
      identities: [0x2: Identity(serial: 0x2222, name: "second")],
      chargerSpecification: 4)

    let inventory = SmartBatterySlotInventoryProbe(
      bus: endpoint, controlLocation: .chargerSelector
    ).inventory()

    XCTAssertEqual(inventory.control, .reservedChargerSpecification(4))
    XCTAssertTrue(inventory.entries.allSatisfy { $0.probe == .controlUnavailable })
    XCTAssertEqual(inventory.restoration, .unchanged)
    XCTAssertEqual(endpoint.selectionWrites, [])
    XCTAssertEqual(endpoint.batteryCommands, [])
  }

  func testReservedChargerSelectorRevisionProducesNoSelectionTraffic() {
    let endpoint = Endpoint(
      control: .selector, selectedMask: 0, presenceMask: 0x2,
      identities: [0x2: Identity(serial: 0x2222, name: "second")],
      chargerSelectorRevision: 2)

    let inventory = SmartBatterySlotInventoryProbe(
      bus: endpoint, controlLocation: .chargerSelector
    ).inventory()

    XCTAssertEqual(inventory.control, .reservedChargerSelectorRevision(2))
    XCTAssertTrue(inventory.entries.allSatisfy { $0.probe == .controlUnavailable })
    XCTAssertEqual(inventory.restoration, .unchanged)
    XCTAssertEqual(endpoint.selectionWrites, [])
    XCTAssertEqual(endpoint.batteryCommands, [])
  }

  func testMissingControlDeviceIsDistinctFromUnreadableControlEvidence() {
    let missing = Endpoint(
      control: .systemManager, selectedMask: 0, presenceMask: 0, identities: [:],
      controlPresent: false)
    let missingInventory = SmartBatterySlotInventoryProbe(bus: missing).inventory()
    XCTAssertEqual(missingInventory.control, .addressNotAcknowledged)
    XCTAssertEqual(missingInventory.restoration, .unchanged)
    XCTAssertEqual(missing.selectionWrites, [])
    XCTAssertEqual(missing.batteryCommands, [])

    let unreadable = Endpoint(
      control: .systemManager, selectedMask: 0, presenceMask: 0, identities: [:],
      informationPresent: false)
    let unreadableInventory = SmartBatterySlotInventoryProbe(bus: unreadable).inventory()
    guard case .unreadable(let failure) = unreadableInventory.control else {
      return XCTFail("a present control device with a failed command became missing")
    }
    XCTAssertEqual(failure.command, SmartBatteryManagerCommand.information)
    XCTAssertEqual(failure.error, .deviceStatus(ECSMBusStatus.deviceError))
    XCTAssertEqual(unreadableInventory.restoration, .unchanged)
    XCTAssertEqual(unreadable.selectionWrites, [])
    XCTAssertEqual(unreadable.batteryCommands, [])
  }
}
