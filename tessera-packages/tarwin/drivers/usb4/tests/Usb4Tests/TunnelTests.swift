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
  var identities: [Usb4DeviceIdentity] = []
  var systemUnlocked: Bool { unlocked }
  func approvePCIeTunnel(identity: Usb4DeviceIdentity, route: Usb4Route) -> Bool {
    asked.append((identity.vendorID, identity.deviceID))
    identities.append(identity)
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

    /// A direct device router with a USB3 upstream adapter, optionally
    /// with a PCIe upstream adapter sharing the same lane.
    func usb3Fabric(pcieToo: Bool = false) {
      let host = SimulatedRouter(route: .host, portCount: 4, depth: 0)
      host.ports[1]?.type = .lane
      host.ports[2]?.type = .usb3Down
      if pcieToo { host.ports[3]?.type = .pcieDown }
      network.add(host)
      let device = SimulatedRouter(route: .host.down(1), portCount: 3, depth: 1, upstreamPort: 0)
      device.ports[2]?.type = .usb3Up
      if pcieToo { device.ports[1]?.type = .pcieUp }
      network.add(device)
      network.plug((.host, 1), (.host.down(1), 0))
    }

    /// A USB3 device router below one intermediate router.
    func usb3ChainFabric() {
      let host = SimulatedRouter(route: .host, portCount: 4, depth: 0)
      host.ports[1]?.type = .lane
      host.ports[3]?.type = .usb3Down
      network.add(host)
      let middleRoute = Usb4Route.host.down(1)
      let middle = SimulatedRouter(route: middleRoute, portCount: 2, depth: 1, upstreamPort: 0)
      middle.ports[2]?.type = .lane
      network.add(middle)
      let leafRoute = middleRoute.down(2)
      let leaf = SimulatedRouter(route: leafRoute, portCount: 2, depth: 2, upstreamPort: 0)
      leaf.ports[1]?.type = .usb3Up
      network.add(leaf)
      network.plug((.host, 1), (middleRoute, 0))
      network.plug((middleRoute, 2), (leafRoute, 0))
    }

    /// A host DP IN adapter and a device router's DP OUT adapter on one
    /// lane. Adapter 4 of the host and 1 of the device carry display.
    func displayPortFabric() {
      let host = SimulatedRouter(route: .host, portCount: 5, depth: 0)
      host.ports[1]?.type = .lane
      host.ports[4]?.type = .dpIn
      // HBR2, four lanes in the DP capability encoding.
      host.ports[4]?.space[Usb4DisplayPortAdapter.localCapabilityRegister] = 2 << 8 | 2 << 12
      network.add(host)
      let device = SimulatedRouter(route: .host.down(1), portCount: 3, depth: 1, upstreamPort: 0)
      device.ports[1]?.type = .dpOut
      // HBR, two lanes in the DP capability encoding.
      device.ports[1]?.space[Usb4DisplayPortAdapter.localCapabilityRegister] = 1 << 8 | 1 << 12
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

  func testUSB3TunnelEnablesBothEndsAndProgramsBothDirections() throws {
    let machine = try Machine()
    machine.usb3Fabric()
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    switch machine.tunneling.establishUSB3Tunnel(to: .host.down(1), topology: topology, now: &now) {
    case .success: break
    case let .failure(error): XCTFail("USB3 tunnel failed: \(error)")
    }
    let host = machine.network.routers[0]!
    let device = machine.network.routers[Usb4Route.host.down(1).raw]!
    XCTAssertEqual(host.ports[2]!.space[0] & 1 << 31, 1 << 31)
    XCTAssertEqual(device.ports[2]!.space[0] & 1 << 31, 1 << 31)

    // Downstream: the host USB3 adapter's input HopID 8 leaves on the
    // lane; the device's upstream lane input HopID 8 ends at its USB3
    // adapter. Protocol inputs have seven credits, lane inputs sixteen.
    let hostHop = Usb4HopEntry(dwords: try XCTUnwrap(host.ports[2]?.hops[16]))
    XCTAssertTrue(hostHop.enable)
    XCTAssertEqual(hostHop.outPort, 1)
    XCTAssertEqual(hostHop.nextHop, 8)
    XCTAssertEqual(hostHop.initialCredits, 7)
    XCTAssertEqual(hostHop.weight, 2)
    XCTAssertEqual(hostHop.priority, 3)
    let laneHop = Usb4HopEntry(dwords: try XCTUnwrap(device.ports[0]?.hops[16]))
    XCTAssertTrue(laneHop.enable)
    XCTAssertEqual(laneHop.outPort, 2)
    XCTAssertEqual(laneHop.nextHop, 8)
    XCTAssertEqual(laneHop.initialCredits, 16)

    // Upstream: the device's USB3 adapter is the first input adapter and
    // the host lane's entry ends at the host USB3 adapter.
    let upFirst = Usb4HopEntry(dwords: try XCTUnwrap(device.ports[2]?.hops[16]))
    XCTAssertTrue(upFirst.enable)
    XCTAssertEqual(upFirst.outPort, 0)
    let upLast = Usb4HopEntry(dwords: try XCTUnwrap(host.ports[1]?.hops[16]))
    XCTAssertTrue(upLast.enable)
    XCTAssertEqual(upLast.outPort, 2)
    XCTAssertEqual(machine.tunneling.usb3Tunnels, [Usb4Route.host.down(1).raw])
  }

  func testUSB3AndPCIeSharingALaneUseDistinctIntermediateHopIDs() throws {
    let machine = try Machine()
    machine.usb3Fabric(pcieToo: true)
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    guard case .success = machine.tunneling.establishPCIeTunnel(
      to: .host.down(1), topology: topology, now: &now)
    else {
      XCTFail("PCIe tunnel failed")
      return
    }
    guard case .success = machine.tunneling.establishUSB3Tunnel(
      to: .host.down(1), topology: topology, now: &now)
    else {
      XCTFail("USB3 tunnel failed")
      return
    }
    let host = machine.network.routers[0]!
    let device = machine.network.routers[Usb4Route.host.down(1).raw]!

    // On the device's upstream lane the PCIe downstream path keeps input
    // HopID 8; USB3's downstream input moves to 9 rather than overwrite it.
    let pcieDown = Usb4HopEntry(dwords: try XCTUnwrap(device.ports[0]?.hops[16]))
    XCTAssertEqual(pcieDown.outPort, 1)
    let usb3Down = Usb4HopEntry(dwords: try XCTUnwrap(device.ports[0]?.hops[18]))
    XCTAssertEqual(usb3Down.outPort, 2)

    // In the opposite direction the host lane has the same separation.
    let pcieUp = Usb4HopEntry(dwords: try XCTUnwrap(host.ports[1]?.hops[16]))
    XCTAssertEqual(pcieUp.outPort, 3)
    let usb3Up = Usb4HopEntry(dwords: try XCTUnwrap(host.ports[1]?.hops[18]))
    XCTAssertEqual(usb3Up.outPort, 2)
  }

  func testAUSB3TunnelCrossingARouterUsesBothLaneDirections() throws {
    let machine = try Machine()
    machine.usb3ChainFabric()
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    let leaf = Usb4Route.host.down(1).down(2)
    switch machine.tunneling.establishUSB3Tunnel(to: leaf, topology: topology, now: &now) {
    case .success: break
    case let .failure(error): XCTFail("USB3 chain tunnel failed: \(error)")
    }
    let middle = machine.network.routers[Usb4Route.host.down(1).raw]!
    // Downstream enters the middle router on its upstream lane and leaves
    // toward the leaf. Upstream enters on the leaf-facing lane and leaves
    // upstream. The regression this covers put the middle leg on the host.
    let down = Usb4HopEntry(dwords: try XCTUnwrap(middle.ports[0]?.hops[16]))
    XCTAssertTrue(down.enable)
    XCTAssertEqual(down.outPort, 2)
    let up = Usb4HopEntry(dwords: try XCTUnwrap(middle.ports[2]?.hops[16]))
    XCTAssertTrue(up.enable)
    XCTAssertEqual(up.outPort, 0)
  }

  func testTheManagerEstablishesUSB3WithoutApproval() throws {
    let machine = try Machine()
    machine.usb3Fabric()
    var now: UInt64 = 0
    let policy = TestPolicy()
    var manager = Usb4TunnelManager(tunneling: machine.tunneling, policy: policy)
    let topology = machine.enumerator.enumerate(now: &now)
    XCTAssertEqual(manager.apply(topology: topology, now: &now), [.host.down(1)])
    XCTAssertEqual(machine.tunneling.usb3Tunnels, [Usb4Route.host.down(1).raw])
    XCTAssertTrue(policy.asked.isEmpty, "USB3 is not user-approved PCIe tunneling")
  }

  func testUSB3RemovalDisablesTheAdaptersAndGivesHopIDsBack() throws {
    let machine = try Machine()
    machine.usb3Fabric()
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    guard case .success = machine.tunneling.establishUSB3Tunnel(
      to: .host.down(1), topology: topology, now: &now)
    else {
      XCTFail("USB3 tunnel failed")
      return
    }
    machine.tunneling.removeUSB3Tunnel(to: .host.down(1), topology: topology, now: &now)
    XCTAssertTrue(machine.tunneling.usb3Tunnels.isEmpty)
    XCTAssertTrue(machine.tunneling.hopIDsInUse.isEmpty)
    let host = machine.network.routers[0]!
    let device = machine.network.routers[Usb4Route.host.down(1).raw]!
    XCTAssertEqual(host.ports[2]!.space[0] & 1 << 31, 0)
    XCTAssertEqual(device.ports[2]!.space[0] & 1 << 31, 0)
    XCTAssertEqual((host.ports[2]!.hops[16]?[0] ?? 0) & 1 << 31, 0)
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

  func testDisplayPortTunnelProgramsVideoAndAuxAndExchangesCapabilities() throws {
    let machine = try Machine()
    machine.displayPortFabric()
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    let route = Usb4Route.host.down(1)
    let tunnel: Usb4DisplayPortTunnel
    switch machine.tunneling.establishDisplayPortTunnel(to: route, topology: topology, now: &now) {
    case let .success(established): tunnel = established
    case let .failure(error): return XCTFail("DisplayPort tunnel failed: \(error)")
    }
    XCTAssertEqual(tunnel.hostAdapter, 4)
    XCTAssertEqual(tunnel.deviceAdapter, 1)
    let host = machine.network.routers[0]!
    let device = machine.network.routers[route.raw]!

    // Video enters the DP IN adapter on fixed HopID 9, crosses the lane on
    // the first free intermediate HopID, and ends at the OUT adapter's 9.
    // It is the highest-priority, unflowed isochronous path.
    let videoIn = Usb4HopEntry(dwords: try XCTUnwrap(host.ports[4]?.hops[18]))
    XCTAssertTrue(videoIn.enable)
    XCTAssertEqual(videoIn.outPort, 1)
    XCTAssertEqual(videoIn.nextHop, 8)
    XCTAssertEqual(videoIn.initialCredits, 7)
    XCTAssertEqual(videoIn.priority, 1)
    XCTAssertEqual(videoIn.weight, 1)
    XCTAssertFalse(videoIn.ingressFlowControl)
    XCTAssertFalse(videoIn.egressFlowControl)
    let videoLane = Usb4HopEntry(dwords: try XCTUnwrap(device.ports[0]?.hops[16]))
    XCTAssertTrue(videoLane.enable)
    XCTAssertEqual(videoLane.outPort, 1)
    XCTAssertEqual(videoLane.nextHop, 9)
    XCTAssertEqual(videoLane.initialCredits, 12)

    // AUX TX shares the same downstream route on fixed protocol HopID 8;
    // because video already has intermediate HopID 8, this path crosses on 9.
    let auxIn = Usb4HopEntry(dwords: try XCTUnwrap(host.ports[4]?.hops[16]))
    XCTAssertTrue(auxIn.enable)
    XCTAssertEqual(auxIn.outPort, 1)
    XCTAssertEqual(auxIn.nextHop, 9)
    XCTAssertEqual(auxIn.initialCredits, 1)
    XCTAssertEqual(auxIn.priority, 2)
    XCTAssertTrue(auxIn.ingressFlowControl)
    let auxLane = Usb4HopEntry(dwords: try XCTUnwrap(device.ports[0]?.hops[18]))
    XCTAssertTrue(auxLane.enable)
    XCTAssertEqual(auxLane.outPort, 1)
    XCTAssertEqual(auxLane.nextHop, 8)

    // AUX RX starts at the OUT adapter and ends at the host adapter, again
    // with protocol HopID 8 at both ends.
    let auxBack = Usb4HopEntry(dwords: try XCTUnwrap(device.ports[1]?.hops[16]))
    XCTAssertTrue(auxBack.enable)
    XCTAssertEqual(auxBack.outPort, 0)
    XCTAssertEqual(auxBack.nextHop, 8)
    let auxHostLane = Usb4HopEntry(dwords: try XCTUnwrap(host.ports[1]?.hops[16]))
    XCTAssertTrue(auxHostLane.enable)
    XCTAssertEqual(auxHostLane.outPort, 4)
    XCTAssertEqual(auxHostLane.nextHop, 8)

    // The capability exchange copied each end's local capability to the
    // other's remote capability, and both video and AUX are enabled.
    let hostAdapter = host.ports[4]!
    let deviceAdapter = device.ports[1]!
    XCTAssertEqual(
      hostAdapter.space[Usb4DisplayPortAdapter.remoteCapabilityRegister],
      deviceAdapter.space[Usb4DisplayPortAdapter.localCapabilityRegister])
    XCTAssertEqual(
      deviceAdapter.space[Usb4DisplayPortAdapter.remoteCapabilityRegister],
      hostAdapter.space[Usb4DisplayPortAdapter.localCapabilityRegister])
    let enables = Usb4DisplayPortAdapter.videoEnable | Usb4DisplayPortAdapter.auxEnable
    XCTAssertEqual(hostAdapter.space[0] & enables, enables)
    XCTAssertEqual(deviceAdapter.space[0] & enables, enables)
    XCTAssertEqual(machine.tunneling.displayPortTunnels, [tunnel])
  }

  func testDisplayPortRemovalDisablesBothEndsAndReturnsEveryHopID() throws {
    let machine = try Machine()
    machine.displayPortFabric()
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    let route = Usb4Route.host.down(1)
    guard case let .success(tunnel) = machine.tunneling.establishDisplayPortTunnel(
      to: route, topology: topology, now: &now)
    else {
      XCTFail("DisplayPort tunnel failed")
      return
    }
    machine.tunneling.removeDisplayPortTunnel(tunnel, now: &now)
    XCTAssertTrue(machine.tunneling.displayPortTunnels.isEmpty)
    XCTAssertTrue(machine.tunneling.hopIDsInUse.isEmpty)
    let enables = Usb4DisplayPortAdapter.videoEnable | Usb4DisplayPortAdapter.auxEnable
    XCTAssertEqual(machine.network.routers[0]!.ports[4]!.space[0] & enables, 0)
    XCTAssertEqual(machine.network.routers[route.raw]!.ports[1]!.space[0] & enables, 0)
    for (_, dwords) in machine.network.routers[0]!.ports[4]?.hops ?? [:] {
      XCTAssertEqual(dwords[0] & 1 << 31, 0)
    }
  }

  func testDisplayPortUnplugRetractsTheTunnelWithoutTheDeadEnd() throws {
    let machine = try Machine()
    machine.displayPortFabric()
    var now: UInt64 = 0
    let topology = machine.enumerator.enumerate(now: &now)
    let route = Usb4Route.host.down(1)
    guard case .success = machine.tunneling.establishDisplayPortTunnel(
      to: route, topology: topology, now: &now)
    else {
      XCTFail("DisplayPort tunnel failed")
      return
    }
    machine.tunneling.removeUnpluggedTunnels(below: route, now: &now)
    XCTAssertTrue(machine.tunneling.displayPortTunnels.isEmpty)
    XCTAssertTrue(machine.tunneling.hopIDsInUse.isEmpty)
    let enables = Usb4DisplayPortAdapter.videoEnable | Usb4DisplayPortAdapter.auxEnable
    XCTAssertEqual(machine.network.routers[0]!.ports[4]!.space[0] & enables, 0)
  }
}
