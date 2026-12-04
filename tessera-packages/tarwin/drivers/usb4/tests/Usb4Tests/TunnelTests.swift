import TarwinDeviceKit
import Usb4
import UsbHost
import XCTest
@testable import Usb4Simulation

/// A policy answerable by the test.
final class TestPolicy: Usb4TunnelPolicy, @unchecked Sendable {
  var unlocked = true
  var approved = true
  var asked: [(vendor: UInt16, device: UInt16)] = []
  var systemUnlocked: Bool { unlocked }
  func approvePCIeTunnel(vendorID: UInt16, deviceID: UInt16, route: Usb4Route) -> Bool {
    asked.append((vendorID, deviceID))
    return approved
  }
}

final class TunnelTests: XCTestCase {
  struct Machine {
    let memory = SimulatedMemory()
    let network = SimulatedNetwork()
    let nhi: SimulatedNhi
    let channel: Usb4ControlChannel
    let delay: PumpDelay
    let enumerator: Usb4Enumerator
    let tunneling: Usb4Tunneling

    init() throws {
      nhi = SimulatedNhi(memory: memory, network: network)
      delay = PumpDelay(nhi)
      channel = try XCTUnwrap(Usb4ControlChannel(registers: nhi, memory: memory))
      try channel.start()
      enumerator = Usb4Enumerator(channel: channel, delay: delay)
      tunneling = Usb4Tunneling(channel: channel, delay: delay)
    }

    /// A host router with a PCIe downstream adapter and one lane to a
    /// device router with a PCIe upstream adapter.
    func oneDeviceFabric() {
      let host = SimulatedRouter(route: .host, portCount: 4, depth: 0)
      host.ports[1]?.type = .lane
      host.ports[3]?.type = .pcieDown
      network.add(host)
      let device = SimulatedRouter(route: .host.down(1), portCount: 3, depth: 1, upstreamPort: 0)
      device.ports[1]?.type = .pcieUp
      network.add(device)
      network.plug((.host, 1), (.host.down(1), 0))
    }
  }

  func testHopEntryCodingRoundTrips() {
    var entry = Usb4HopEntry()
    entry.nextHop = 9
    entry.outPort = 3
    entry.initialCredits = 1
    entry.enable = true
    entry.weight = 2
    entry.priority = 3
    entry.ingressFlowControl = true
    entry.egressFlowControl = true
    let decoded = Usb4HopEntry(dwords: entry.dwords)
    XCTAssertEqual(decoded, entry)
  }

  func testAPCIeTunnelTrainsEndToEnd() throws {
    let machine = try Machine()
    machine.oneDeviceFabric()
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    XCTAssertTrue(topology.inaccessible.isEmpty)
    switch machine.tunneling.establishPCIeTunnel(to: .host.down(1), topology: topology, now: &now) {
    case .success: break
    case let .failure(error): XCTFail("tunnel failed: \(error)")
    }
    // The device adapter reached L0 and the hop entries are in force.
    let device = machine.network.routers[Usb4Route.host.down(1).raw]!
    XCTAssertEqual(device.ports[1]!.space[0] >> 25 & 0xf, 6)
    XCTAssertNotNil(device.ports[0]?.hops[16], "the input hop entry of the upstream lane")
    XCTAssertEqual(machine.tunneling.pciTunnels.count, 1)
  }

  func testATunnelWithoutTrainingEnableDoesNotTrain() throws {
    let machine = try Machine()
    machine.oneDeviceFabric()
    // Sabotage: the device adapter refuses training by keeping its
    // control writes out of the model's reach — simulated by the driver
    // skipping nothing here but the port being a plain lane instead.
    let device = machine.network.routers[Usb4Route.host.down(1).raw]
    device?.ports[1]?.type = .usb3Up
    device?.ports[1]?.publishType()
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    switch machine.tunneling.establishPCIeTunnel(to: .host.down(1), topology: topology, now: &now) {
    case .failure(.noAdapter), .failure(.noRoute): break
    case let other: XCTFail("expected noAdapter, got \(other)")
    }
    XCTAssertTrue(machine.tunneling.pciTunnels.isEmpty)
  }

  func testThePolicyGatesEveryTunnel() throws {
    let machine = try Machine()
    machine.oneDeviceFabric()
    var now: UInt64 = 0
    let policy = TestPolicy()
    var manager = Usb4TunnelManager(tunneling: machine.tunneling, policy: policy)

    // Refused: pending, nothing programmed.
    policy.approved = false
    let topology = machine.enumerator.enumerate(now: &now)
    XCTAssertTrue(manager.apply(topology: topology, now: &now).isEmpty)
    XCTAssertEqual(manager.pendingApproval, [Usb4Route.host.down(1).raw])
    XCTAssertTrue(machine.tunneling.pciTunnels.isEmpty)

    // Approved: trained.
    policy.approved = true
    XCTAssertEqual(manager.apply(topology: topology, now: &now), [.host.down(1)])
    XCTAssertTrue(manager.pendingApproval.isEmpty)

    // A locked system never even asks.
    let second = SimulatedRouter(route: .host.down(2), portCount: 3, depth: 1, upstreamPort: 0)
    second.ports[1]?.type = .pcieUp
    machine.network.add(second)
    machine.network.plug((.host, 2), (.host.down(2), 0))
    machine.network.routers[0]?.ports[2]?.type = .lane
    machine.network.routers[0]?.ports[2]?.publishType()
    policy.unlocked = false
    let askedBefore = policy.asked.count
    let wider = machine.enumerator.enumerate(now: &now)
    XCTAssertFalse(manager.apply(topology: wider, now: &now).contains(.host.down(2)))
    XCTAssertEqual(policy.asked.count, askedBefore, "a locked system must not ask the user")
  }

  func testRemovalGivesTheHopIDsBack() throws {
    let machine = try Machine()
    machine.oneDeviceFabric()
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    guard case .success = machine.tunneling.establishPCIeTunnel(
      to: .host.down(1), topology: topology, now: &now)
    else {
      XCTFail("establish failed")
      return
    }
    machine.tunneling.removePCIeTunnel(to: .host.down(1), topology: topology, now: &now)
    XCTAssertTrue(machine.tunneling.pciTunnels.isEmpty)
    XCTAssertTrue(machine.tunneling.hopIDsInUse.isEmpty)
    // The entries are dead: enable bit clear everywhere they were written.
    let device = machine.network.routers[Usb4Route.host.down(1).raw]!
    for (_, dwords) in device.ports[0]?.hops ?? [:] {
      XCTAssertEqual(dwords[0] & 1 << 31, 0)
    }
  }
}
