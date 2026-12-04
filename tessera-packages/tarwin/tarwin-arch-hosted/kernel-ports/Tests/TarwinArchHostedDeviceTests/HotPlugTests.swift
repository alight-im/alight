import TarwinArchHostedMachine
import TarwinDevice
import XCTest

@testable import TarwinArchHostedDevice

private struct HostedHotPlugHarness {
  let machine: HostedMachine
  let bridge: HostedPCIHostBridge
  let port: HostedPCIFunction
  let bus: HostedPCIResetBus
  let facts: PciHotPlugSlotFacts
  let functionRequester: UInt16
}

/// The pieces of a powered hot-plug slot before a card is inserted. The
/// function target of the bus is device 0, function 0 on the port's
/// secondary bus, which the port numbering written here makes bus 1.
private func makeHostedHotPlugHarness(
  slotFeatures: HostedPCISlotFeatures? = nil
) throws -> HostedHotPlugHarness {
  let machine = try XCTUnwrap(
    HostedMachine(cpuCount: 1, lineCount: 4, messageVectorCount: 4, counter: .manual(start: 0)))
  let bridge = try XCTUnwrap(
    HostedPCIHostBridge(
      machine: machine, firstBus: 0, lastBus: 7,
      memoryBase: 0x8000_0000, memoryBytes: 0x1000_0000))
  let port = try XCTUnwrap(
    bridge.addRootPort(device: 1, powerController: true, slotFeatures: slotFeatures))
  let portRequester = try XCTUnwrap(port.address).requester
  var access = HostedPCIConfigurationAccess(bridge: bridge)
  access.write32(
    segment: bridge.segment, requester: portRequester, offset: 0x18,
    value: 0 | 1 << 8 | 1 << 16)
  let functionRequester = UInt16(1) << 8
  let bus = try XCTUnwrap(
    HostedPCIResetBus(
      machine: machine, bridge: bridge,
      functionRequester: functionRequester, bridgeRequester: portRequester))
  var probe = bus
  let facts = try XCTUnwrap(
    PciHotPlugSlotFacts.discover(read: { offset in probe.read32(.bridge, offset) }))
  return HostedHotPlugHarness(
    machine: machine, bridge: bridge, port: port, bus: bus, facts: facts,
    functionRequester: functionRequester)
}

/// Advance the manual machine in small steps, servicing the controller as
/// the kernel would from the port interrupt and its wake timer.
@discardableResult
private func serviceHostedHotPlug(
  _ slot: inout PciHotPlugSlot<HostedPCIResetBus>, machine: HostedMachine, milliseconds: Int
) -> [PciHotPlugEvent] {
  var events: [PciHotPlugEvent] = []
  for _ in 0..<milliseconds {
    let event = slot.service()
    if event != .none { events.append(event) }
    machine.advanceCounter(by: 1_000_000)
  }
  return events
}

private func arriveHostedCard(
  harness: HostedHotPlugHarness, slot: inout PciHotPlugSlot<HostedPCIResetBus>,
  milliseconds: Int = 1_250
) throws -> HostedPCIFunction {
  XCTAssertTrue(slot.start())
  _ = serviceHostedHotPlug(&slot, machine: harness.machine, milliseconds: 8)
  XCTAssertEqual(slot.phase, .empty)
  let description = HostedPCIFunctionDescription(
    vendor: 0x1AF4, device: 0x1007, classCode: 0x01_0802)
  let endpoint = try XCTUnwrap(harness.bridge.insert(description, below: harness.port))
  // The slot was powered down while empty; the power controller observes
  // the required off time before the new card can come up, then the link
  // trains and the card settles.
  let events = serviceHostedHotPlug(&slot, machine: harness.machine, milliseconds: milliseconds)
  XCTAssertEqual(events, [.arrived])
  XCTAssertEqual(slot.phase, .on)
  return endpoint
}

/// tarwin-device's hot-plug state machine over the hosted hierarchy: the
/// register behavior below it is the machine model, not a scripted answer.
final class HostedPCIHotPlugTests: XCTestCase {
  func testTheHostedSlotIsDiscoveredWithItsHardwareFacts() throws {
    let harness = try makeHostedHotPlugHarness()
    XCTAssertEqual(harness.facts.express, 0x80)
    XCTAssertTrue(harness.facts.attentionButton)
    XCTAssertTrue(harness.facts.powerController)
    XCTAssertTrue(harness.facts.attentionIndicator)
    XCTAssertTrue(harness.facts.powerIndicator)
    XCTAssertFalse(harness.facts.noCommandCompleted)
    XCTAssertTrue(harness.facts.linkActiveReporting)
    XCTAssertEqual(harness.facts.physicalSlot, 2)
  }

  func testTarwinDeviceHotPlugBringsUpACardAndReleasesItForTheButton() throws {
    let harness = try makeHostedHotPlugHarness()
    var slot = PciHotPlugSlot(bus: harness.bus, facts: harness.facts)
    let endpoint = try arriveHostedCard(harness: harness, slot: &slot)
    XCTAssertTrue(endpoint.isPresent)

    XCTAssertTrue(harness.bridge.pressAttentionButton(on: harness.port))
    XCTAssertEqual(
      serviceHostedHotPlug(&slot, machine: harness.machine, milliseconds: 5_600),
      [.removalRequested])
    XCTAssertEqual(slot.phase, .releasing)
    XCTAssertTrue(slot.release())
    XCTAssertEqual(
      serviceHostedHotPlug(&slot, machine: harness.machine, milliseconds: 30),
      [.removed(.orderly)])
    XCTAssertEqual(slot.phase, .unpowered)

    // Power is gone even though the card is still physically present.
    var access = HostedPCIConfigurationAccess(bridge: harness.bridge)
    XCTAssertEqual(
      access.read32(
        segment: harness.bridge.segment, requester: harness.functionRequester, offset: 0),
      UInt32.max)
  }

  func testTarwinDeviceHotPlugWorksWithoutCommandOrLinkEvents() throws {
    let harness = try makeHostedHotPlugHarness(
      slotFeatures: HostedPCISlotFeatures(
        attentionButton: false, attentionIndicator: false, powerIndicator: false,
        noCommandCompleted: true, linkActiveReporting: false, physicalSlot: 9))
    XCTAssertFalse(harness.facts.attentionButton)
    XCTAssertFalse(harness.facts.attentionIndicator)
    XCTAssertFalse(harness.facts.powerIndicator)
    XCTAssertTrue(harness.facts.noCommandCompleted)
    XCTAssertFalse(harness.facts.linkActiveReporting)
    XCTAssertEqual(harness.facts.physicalSlot, 9)
    XCTAssertFalse(harness.bridge.pressAttentionButton(on: harness.port))

    var slot = PciHotPlugSlot(bus: harness.bus, facts: harness.facts)
    _ = try arriveHostedCard(harness: harness, slot: &slot, milliseconds: 2_300)

    var access = HostedPCIConfigurationAccess(bridge: harness.bridge)
    XCTAssertEqual(
      access.read32(
        segment: harness.bridge.segment, requester: harness.functionRequester, offset: 0) & 0xFFFF,
      0x1AF4)
  }

  func testTarwinDeviceHotPlugReportsSurpriseRemovalAndReinserts() throws {
    let harness = try makeHostedHotPlugHarness()
    var slot = PciHotPlugSlot(bus: harness.bus, facts: harness.facts)
    _ = try arriveHostedCard(harness: harness, slot: &slot)

    XCTAssertEqual(harness.bridge.remove(below: harness.port), 1)
    XCTAssertEqual(
      serviceHostedHotPlug(&slot, machine: harness.machine, milliseconds: 40),
      [.removed(.surprise)])
    XCTAssertEqual(slot.phase, .empty)

    let description = HostedPCIFunctionDescription(
      vendor: 0x1AF4, device: 0x1007, classCode: 0x01_0802)
    XCTAssertNotNil(harness.bridge.insert(description, below: harness.port))
    XCTAssertEqual(
      serviceHostedHotPlug(&slot, machine: harness.machine, milliseconds: 1_250), [.arrived])
    XCTAssertEqual(slot.phase, .on)
  }

  func testTarwinDeviceHotPlugReportsAPowerFaultAndLeavesTheSlotOff() throws {
    let harness = try makeHostedHotPlugHarness()
    var slot = PciHotPlugSlot(bus: harness.bus, facts: harness.facts)
    _ = try arriveHostedCard(harness: harness, slot: &slot)

    XCTAssertTrue(harness.bridge.injectSlotPowerFault(on: harness.port))
    XCTAssertFalse(harness.bridge.injectSlotPowerFault(on: harness.port))
    XCTAssertEqual(
      serviceHostedHotPlug(&slot, machine: harness.machine, milliseconds: 40),
      [.removed(.surprise), .failed(.power)])
    XCTAssertEqual(slot.phase, .unpowered)

    var access = HostedPCIConfigurationAccess(bridge: harness.bridge)
    XCTAssertEqual(
      access.read32(
        segment: harness.bridge.segment, requester: harness.functionRequester, offset: 0),
      UInt32.max)
    XCTAssertTrue(harness.bridge.clearSlotPowerFault(on: harness.port))
  }
}
