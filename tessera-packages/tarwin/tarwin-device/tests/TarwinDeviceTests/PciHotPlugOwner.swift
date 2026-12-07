import TarwinDevice
import TarwinFirmware
import XCTest

/// One mediated PCI configuration endpoint with a native hot-plug slot. The
/// model enforces the parts of the hardware contract the owner composes:
/// Slot Control writes power the card, link training takes time, a card with
/// no link does not answer configuration requests, BARs size by all-ones
/// writes and a hot-plugged card initially has no address.
private final class OwnerMachine: PciHotPlugAccess {
  struct Function {
    var identity: UInt32
    var classRevision: UInt32
    var header: UInt32
    var command: UInt32 = 7
    var bars = [UInt32](repeating: 0, count: 6)
    var masks = [UInt32](repeating: 0, count: 6)
    var flags = [UInt32](repeating: 0, count: 6)
    var buses: UInt32 = 0
    var memoryWindow: UInt32 = 0x0000_fff0
    var prefetchableWindow: UInt32 = 0x0000_fff0
    var prefetchableBaseHigh: UInt32 = 0
    var prefetchableLimitHigh: UInt32 = 0
  }

  var clock: UInt64 = 2_000_000_000
  var functions: [UInt32: Function] = [:]
  let port: UInt16 = 0x0008
  var slotControl: UInt16 = 0x07c0
  var latched: UInt16 = 0
  var cardPresent = false
  var poweredAt: UInt64?
  var linkWasActive = false
  var trainingNanoseconds: UInt64 = 20_000_000
  var wroteStatusThroughControlDword = 0

  init() {
    var bridge = Function(
      identity: 0x000c_1b36, classRevision: 0x0604_0000, header: 1)
    bridge.buses = 3 << 16 | 1 << 8 | 0
    // 2 MiB of non-prefetchable space firmware reserved below the port.
    bridge.memoryWindow = 0xe000_0000 >> 16 & 0xfff0
      | (((0xe020_0000 - 1) >> 16 & 0xfff0) << 16)
    bridge.prefetchableWindow = 0x0000_fff0
    functions[UInt32(port)] = bridge

    var card = Function(
      identity: 0x1042_1af4, classRevision: 0x0200_0000, header: 0)
    card.masks[0] = ~(0x0001_0000 - 1)
    card.flags[0] = 0
    functions[0x0100] = card
  }

  private var powered: Bool { slotControl & 0x0400 == 0 }
  private var linkActive: Bool {
    guard cardPresent, powered, let poweredAt else { return false }
    return clock >= poweredAt + trainingNanoseconds
  }

  private func refresh() {
    let active = linkActive
    if active != linkWasActive {
      linkWasActive = active
      latched |= 0x0100
    }
  }

  func hotPlugNow() -> UInt64 { clock }

  func insertCard() {
    refresh()
    cardPresent = true
    latched |= 0x0008
  }

  func pullCard() {
    refresh()
    cardPresent = false
    latched |= 0x0008
    refresh()
  }

  private func key(_ segment: UInt16, _ requester: UInt16) -> UInt32 {
    UInt32(segment) << 16 | UInt32(requester)
  }

  private func visible(_ requester: UInt16) -> Bool {
    if requester == port { return true }
    // This owner model has exactly one possible card: function 0 on the
    // port's secondary bus. Before power and link training it correctly
    // answers as absence rather than as a half-ready function.
    return requester == 0x0100 && cardPresent && linkActive
  }

  func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
    refresh()
    guard visible(requester), let function = functions[key(segment, requester)]
    else { return 0xffff_ffff }
    if requester == port {
      switch offset {
      case 0x50: return linkActive ? 1 << 29 : 0
      case 0x58:
        let present: UInt16 = cardPresent ? 0x0040 : 0
        return UInt32(slotControl) | UInt32(latched | present) << 16
      default: break
      }
    }
    switch offset {
    case 0x00: return function.identity
    case 0x04: return function.command
    case 0x08: return function.classRevision
    case 0x0c: return function.header << 16
    case 0x10...0x24 where function.header & 0x7f == 0:
      let index = Int(offset - 0x10) / 4
      return function.bars[index] | function.flags[index]
    case 0x10...0x14 where function.header & 0x7f == 1:
      let index = Int(offset - 0x10) / 4
      return function.bars[index] | function.flags[index]
    case 0x18 where function.header & 0x7f == 1: return function.buses
    case 0x20 where function.header & 0x7f == 1: return function.memoryWindow
    case 0x24 where function.header & 0x7f == 1: return function.prefetchableWindow
    case 0x28 where function.header & 0x7f == 1: return function.prefetchableBaseHigh
    case 0x2c where function.header & 0x7f == 1: return function.prefetchableLimitHigh
    default: return 0
    }
  }

  func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32) {
    let key = key(segment, requester)
    guard var function = functions[key] else { return }
    if requester == port, offset == 0x58 { wroteStatusThroughControlDword += 1 }
    switch offset {
    case 0x04:
      function.command = value & 0xffff
    case 0x10...0x24 where function.header & 0x7f == 0:
      let index = Int(offset - 0x10) / 4
      function.bars[index] = value & function.masks[index]
    case 0x10...0x14 where function.header & 0x7f == 1:
      let index = Int(offset - 0x10) / 4
      function.bars[index] = value & function.masks[index]
    case 0x18 where function.header & 0x7f == 1:
      function.buses = value
    case 0x20 where function.header & 0x7f == 1:
      function.memoryWindow = value
    case 0x24 where function.header & 0x7f == 1:
      function.prefetchableWindow = value
    case 0x28 where function.header & 0x7f == 1:
      function.prefetchableBaseHigh = value
    case 0x2c where function.header & 0x7f == 1:
      function.prefetchableLimitHigh = value
    default:
      break
    }
    functions[key] = function
  }

  func write16(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt16) {
    guard requester == port, segment == 0 else { return }
    refresh()
    switch offset {
    case 0x58:
      let wasPowered = powered
      slotControl = value
      if powered != wasPowered {
        poweredAt = powered ? clock : nil
      }
    case 0x5a:
      latched &= ~value
    default:
      XCTFail("unexpected half-word write at \(offset)")
    }
    refresh()
  }
}

private func testStableIdentity(_ path: [UInt8]) -> StableDeviceID? {
  var hash: UInt64 = 0xcbf2_9ce4_8422_2325
  for byte in path { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
  if hash == 0 { hash = 1 }
  return StableDeviceID(high: 0, low: hash)
}

private func ownerInput() -> PciHotPlugMachineInput {
  PciHotPlugMachineInput(
    firmware: [],
    hosts: [
      MachinePciHost(segment: 0, firstBus: 0, lastBus: 3, iommu: .none)
    ])
}

private func ownerFacts() -> PciHotPlugSlotFacts {
  PciHotPlugSlotFacts(
    express: 0x40, attentionButton: true, powerController: true,
    attentionIndicator: true, powerIndicator: true, noCommandCompleted: true,
    linkActiveReporting: true, physicalSlot: 7)
}

final class PciHotPlugOwnerTests: XCTestCase {
  private func nextOutcome(
    _ owner: inout PciHotPlugPortOwner<OwnerMachine>, machine: OwnerMachine
  ) -> PciHotPlugOwnerOutcome {
    for _ in 0..<256 {
      let outcome = owner.service(stableIdentity: testStableIdentity)
      if outcome != .none { return outcome }
      if let wake = owner.wake {
        machine.clock = max(machine.clock + 1_000, wake)
      } else {
        machine.clock += 1_000_000
      }
    }
    XCTFail("hot-plug owner made no progress; phase \(owner.phase)")
    return .none
  }

  func testArrivalAssignsResourcesAndPublishesCompleteInventory() {
    let machine = OwnerMachine()
    guard var owner = PciHotPlugPortOwner(
      access: machine, segment: 0, port: machine.port, facts: ownerFacts(), input: ownerInput())
    else { return XCTFail("valid host input was refused") }
    XCTAssertTrue(owner.start())

    machine.insertCard()
    let outcome = nextOutcome(&owner, machine: machine)
    guard case .published(let publication) = outcome else {
      XCTFail("arrival produced \(outcome)")
      return
    }
    XCTAssertEqual(publication.event, .arrived)
    XCTAssertEqual(machine.wroteStatusThroughControlDword, 0)
    let cardLocation = DeviceLocation.pci(segment: 0, requester: 0x0100)
    let arrivalWindow = try! XCTUnwrap(publication.downstreamWindow)
    XCTAssertTrue(arrivalWindow.contains(cardLocation))

    let assignment = try! XCTUnwrap(publication.assignment)
    XCTAssertEqual(assignment.placed.count, 1)
    XCTAssertEqual(assignment.unplaced, [])
    let bar = try! XCTUnwrap(assignment.placed.first)
    XCTAssertGreaterThanOrEqual(bar.range.base, 0xe000_0000)
    XCTAssertLessThanOrEqual(bar.range.base + bar.range.length, 0xe020_0000)

    let card = try! XCTUnwrap(
      publication.inventory.devices.first { $0.location == cardLocation })
    XCTAssertEqual(card.mmio.count, 1)
    XCTAssertEqual(card.mmio[0].range, bar.range)
    XCTAssertEqual(card.parent, .pci(segment: 0, requester: machine.port))
    XCTAssertNil(card.group)
    XCTAssertEqual(publication.inventory.withheld, [])

    // Parent-first publication is exact: the hot-plug port is before its card.
    let portIndex = try! XCTUnwrap(
      publication.inventory.devices.firstIndex {
        $0.location == .pci(segment: 0, requester: machine.port)
      })
    let cardIndex = try! XCTUnwrap(
      publication.inventory.devices.firstIndex { $0.location == cardLocation })
    XCTAssertLessThan(portIndex, cardIndex)
  }

  /// The downstream window the replacement-generation rule needs is exact
  /// register evidence of the same serialized service: after arrival
  /// assignment it covers the card's bus and nothing outside the port's
  /// hierarchy.
  func testDownstreamWindowCoversTheArrivedHierarchyExactly() {
    let machine = OwnerMachine()
    guard var owner = PciHotPlugPortOwner(
      access: machine, segment: 0, port: machine.port, facts: ownerFacts(), input: ownerInput())
    else { return XCTFail("valid host input was refused") }
    // Before any card is enumerated the window is still the bridge's own
    // register evidence; here firmware left a valid one-bus hierarchy.
    let initial = try! XCTUnwrap(owner.downstreamWindow())
    XCTAssertEqual(initial.secondary, 1)
    XCTAssertEqual(initial.subordinate, 3)
    XCTAssertTrue(initial.contains(.pci(segment: 0, requester: 0x0100)))
    XCTAssertFalse(initial.contains(.pci(segment: 0, requester: machine.port)))
    XCTAssertTrue(owner.start())

    machine.insertCard()
    let outcome = nextOutcome(&owner, machine: machine)
    guard case .published = outcome else {
      XCTFail("arrival produced \(outcome)")
      return
    }
    let window = try! XCTUnwrap(owner.downstreamWindow())
    XCTAssertTrue(window.contains(.pci(segment: 0, requester: 0x0100)))
    // The port itself is upstream of its own window, never inside it.
    XCTAssertFalse(window.contains(.pci(segment: 0, requester: machine.port)))
  }

  /// A non-completing read of the port's bus-number register is not topology
  /// evidence. Treating all ones as secondary/subordinate bus 255 would make
  /// a vanished or inaccessible port manufacture replacement evidence for a
  /// bus it never proved downstream.
  func testDownstreamWindowRejectsNonCompletingBusRegisterEvidence() {
    let machine = OwnerMachine()
    guard let owner = PciHotPlugPortOwner(
      access: machine, segment: 0, port: machine.port, facts: ownerFacts(), input: ownerInput())
    else { return XCTFail("valid host input was refused") }
    machine.functions.removeValue(forKey: UInt32(machine.port))
    XCTAssertNil(owner.downstreamWindow())
  }

  func testRemovalPublishesCompleteInventoryWithoutAssigningResources() {
    let machine = OwnerMachine()
    guard var owner = PciHotPlugPortOwner(
      access: machine, segment: 0, port: machine.port, facts: ownerFacts(), input: ownerInput())
    else { return XCTFail("valid host input was refused") }
    XCTAssertTrue(owner.start())
    machine.insertCard()
    guard case .published = nextOutcome(&owner, machine: machine) else {
      XCTFail("card did not arrive")
      return
    }

    machine.pullCard()
    let outcome = nextOutcome(&owner, machine: machine)
    guard case .published(let publication) = outcome else {
      XCTFail("removal produced \(outcome)")
      return
    }
    XCTAssertEqual(publication.event, .removed(.surprise))
    XCTAssertNil(publication.assignment)
    // Removal carries the pre-power-down topology evidence separately from
    // the new inventory: the card is absent from the machine, but its former
    // downstream window is exactly what marks a same-looking reinsertion as
    // a fresh hardware generation.
    let removalWindow = try! XCTUnwrap(publication.downstreamWindow)
    XCTAssertTrue(removalWindow.contains(.pci(segment: 0, requester: 0x0100)))
    XCTAssertNil(
      publication.inventory.devices.first {
        $0.location == .pci(segment: 0, requester: 0x0100)
      })
    XCTAssertNotNil(
      publication.inventory.devices.first {
        $0.location == .pci(segment: 0, requester: machine.port)
      })
  }

  func testSoftwareEjectPublishesOrderlyRemovalOnlyAfterRelease() {
    let machine = OwnerMachine()
    guard var owner = PciHotPlugPortOwner(
      access: machine, segment: 0, port: machine.port, facts: ownerFacts(), input: ownerInput())
    else { return XCTFail("valid host input was refused") }
    XCTAssertTrue(owner.start())
    machine.insertCard()
    guard case .published = nextOutcome(&owner, machine: machine) else {
      XCTFail("card did not arrive")
      return
    }

    XCTAssertTrue(owner.eject())
    XCTAssertTrue(owner.release())
    let outcome = nextOutcome(&owner, machine: machine)
    guard case .published(let publication) = outcome else {
      XCTFail("orderly removal produced \(outcome)")
      return
    }
    XCTAssertEqual(publication.event, .removed(.orderly))
    XCTAssertNil(publication.assignment)
    XCTAssertNil(
      publication.inventory.devices.first {
        $0.location == .pci(segment: 0, requester: 0x0100)
      })
  }

  func testOwnerRejectsAInputWhoseHostsCannotRepresentThePort() {
    let machine = OwnerMachine()
    let input = PciHotPlugMachineInput(
      firmware: [], hosts: [MachinePciHost(segment: 0, firstBus: 4, lastBus: 8, iommu: .none)])
    if PciHotPlugPortOwner(
      access: machine, segment: 0, port: machine.port, facts: ownerFacts(), input: input) != nil
    {
      XCTFail("owner accepted a port outside every host bus range")
    }
  }
}
