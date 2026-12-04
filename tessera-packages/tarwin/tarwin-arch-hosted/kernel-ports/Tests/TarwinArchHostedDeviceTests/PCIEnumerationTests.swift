import TarwinArchHostedMachine
import TarwinDevice
import TarwinFirmware
import XCTest

@testable import TarwinArchHostedDevice

/// A minimal device model behind the endpoint's memory BAR. Enumeration
/// never touches the registers; the model proves the BAR description can be a
/// real device without making the probe depend on one.
private final class EnumeratedCard: HostedDeviceRegisters, @unchecked Sendable {
  func load(offset: UInt64, width: Int) -> UInt64 { offset }
  func store(offset: UInt64, width: Int, value: UInt64) {}
}

/// tarwin-device's own PCI enumeration machinery running over the hosted
/// hierarchy rather than a scripted configuration space.
final class HostedPCIEnumerationTests: XCTestCase {
  func testTheDeviceWalkProbeAndIsolationGroupsUseTheHostedHierarchy() throws {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, lineCount: 1, counter: .manual(start: 0)))
    let bridge = try XCTUnwrap(
      HostedPCIHostBridge(
        machine: machine, firstBus: 16, lastBus: 31,
        memoryBase: 0x8000_0000, memoryBytes: 0x4000_0000))
    let port = try XCTUnwrap(bridge.addRootPort(device: 1))

    let card = EnumeratedCard()
    var description = HostedPCIFunctionDescription(
      vendor: 0x1af4, device: 0x1000, classCode: 0x01_0802)
    description.bars[0] = try XCTUnwrap(
      HostedPCIBar(byteCount: 0x1000, registers: card, prefetchable: true))
    description.interruptLine = 0
    description.accessControl = .function
    let endpoint = try XCTUnwrap(bridge.insert(description, below: port))
    machine.advanceCounter(by: 100_000_000)

    var enumeration = HostedPCIEnumeration(bridge: bridge)
    var access = enumeration.configurationAccess
    let rootRequester = try XCTUnwrap(port.address).requester
    // Primary 16, secondary 17, subordinate 17 in the bridge's bus-number
    // register. Enumeration policy does the numbering; the hosted layer only
    // supplies hardware for tarwin-device's walker to read.
    access.write32(
      segment: bridge.segment, requester: rootRequester, offset: 0x18,
      value: UInt32(16) | UInt32(17) << 8 | UInt32(17) << 16)

    var scratch = PciWalkScratch()
    var visited: [PciFunction] = []
    XCTAssertTrue(
      enumeration.visitFunctions(scratch: &scratch) { function in
        visited.append(function)
        return true
      })
    XCTAssertEqual(visited.count, 2)
    guard visited.count == 2 else { return }

    let rootVisit = visited[0]
    let endpointVisit = visited[1]
    XCTAssertEqual(rootVisit.bus, 16)
    XCTAssertEqual(rootVisit.device, 1)
    XCTAssertEqual(rootVisit.parent, -1)
    XCTAssertEqual(endpointVisit.bus, 17)
    XCTAssertEqual(endpointVisit.device, 0)
    XCTAssertEqual(endpointVisit.parent, 0)
    XCTAssertEqual(endpointVisit.identity, 0x1000_1af4)

    // The probe reads the hierarchy as enumeration found it. First assign
    // the endpoint's memory BAR through the same access; then probe both
    // functions with tarwin-device's implementation.
    let endpointRequester = try XCTUnwrap(endpoint.address).requester
    access.write32(
      segment: bridge.segment, requester: endpointRequester, offset: 0x10,
      value: 0x8000_1000)

    let rootEvidence = enumeration.probe(function: rootVisit)
    XCTAssertTrue(rootEvidence.isBridge)
    XCTAssertEqual(rootEvidence.secondaryBus, 17)
    XCTAssertEqual(rootEvidence.portType, .rootPort)
    XCTAssertTrue(rootEvidence.acsEnforces(PciAcs.port))
    XCTAssertNotNil(rootEvidence.securityCapabilities)

    let endpointEvidence = enumeration.probe(function: endpointVisit)
    XCTAssertFalse(endpointEvidence.isBridge)
    XCTAssertEqual(endpointEvidence.portType, .endpoint)
    XCTAssertEqual(endpointEvidence.interruptPin, 1)
    XCTAssertEqual(endpointEvidence.powerStates & DevicePowerState.d3hot.bit, DevicePowerState.d3hot.bit)
    XCTAssertTrue(endpointEvidence.acsEnforces(PciAcs.function))
    XCTAssertEqual(endpointEvidence.bars.count, 1)
    XCTAssertEqual(endpointEvidence.bars.first?.range.base, 0x8000_1000)
    XCTAssertEqual(endpointEvidence.bars.first?.range.length, 0x1000)
    XCTAssertEqual(endpointEvidence.bars.first?.prefetchable, true)

    // Tarwin-device's grouper consumes the probed evidence as-is: the root
    // port enforces the port controls, so the endpoint below it is a group
    // of its own rather than joining the port.
    XCTAssertEqual(pciIsolationGroups([rootEvidence, endpointEvidence]), [0, 1])
  }

  func testAbsentAndUnalignedConfigurationAccessesFollowTheEnumerationContract() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let bridge = try XCTUnwrap(
      HostedPCIHostBridge(
        machine: machine, firstBus: 4, lastBus: 7,
        memoryBase: 0x8000_0000, memoryBytes: 0x1000_0000))
    let enumeration = HostedPCIEnumeration(bridge: bridge)

    XCTAssertEqual(enumeration.ecamRead32(0), 0xffff_ffff)
    XCTAssertEqual(
      enumeration.ecamRead32(4 << 20), 0xffff_ffff,
      "four buses of a segment numbered 4 through 7 end at the fourth ECAM bus-sized block")
    var access = enumeration.configurationAccess
    XCTAssertEqual(
      access.read32(segment: bridge.segment, requester: 0, offset: 3), 0xffff_ffff,
      "the access contract is by aligned dword; malformed addresses are absent")
    access.write32(segment: bridge.segment, requester: 0, offset: 0, value: 0)
    XCTAssertEqual(enumeration.ecamRead32(0), 0xffff_ffff, "an absent function never stores")
  }
}
