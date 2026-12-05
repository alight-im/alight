import TarwinDeviceKit
import Usb4
import UsbHost
import XCTest
@testable import Usb4Simulation

final class HotplugTests: XCTestCase {
  struct Machine {
    let memory = SimulatedMemory()
    let network = SimulatedNetwork()
    let nhi: SimulatedNhi
    let channel: Usb4ControlChannel
    let delay: PumpDelay

    init() throws {
      nhi = SimulatedNhi(memory: memory, network: network)
      delay = PumpDelay(nhi)
      channel = try XCTUnwrap(Usb4ControlChannel(registers: nhi, memory: memory))
      try channel.start()
    }

    /// The events waiting in the fabric, taken through the channel once.
    func events() -> [Usb4PlugEvent] {
      nhi.service()
      return channel.service(now: 0).plugEvents
    }

    /// A host router whose lane port 1 is not yet linked, with the
    /// protocol downstream adapters the tests need.
    func bareHost(usb3: Bool = true, pcie: Bool = true) {
      let host = SimulatedRouter(route: .host, portCount: 4, depth: 0)
      host.ports[1]?.type = .lane
      if usb3 { host.ports[2]?.type = .usb3Down }
      if pcie { host.ports[3]?.type = .pcieDown }
      network.add(host)
    }

    /// Plugs a device router with USB3 and PCIe upstream adapters into
    /// the host's port 1. The caller collects the events afterwards.
    func plugDevice() -> Usb4Route {
      let route = Usb4Route.host.down(1)
      let device = SimulatedRouter(route: route, portCount: 3, depth: 1, upstreamPort: 0)
      device.ports[1]?.type = .pcieUp
      device.ports[2]?.type = .usb3Up
      network.add(device)
      network.plug((.host, 1), (route, 0))
      return route
    }
  }

  func testARouterPluggedInLaterIsEnumeratedAndTunneled() throws {
    let machine = try Machine()
    machine.bareHost()
    let policy = TestPolicy()
    let manager = Usb4ConnectionManager(channel: machine.channel, delay: machine.delay, policy: policy)
    var now: UInt64 = 0
    XCTAssertTrue(manager.begin(now: &now).isEmpty)
    XCTAssertEqual(manager.topology.routers.count, 1)

    let route = machine.plugDevice()
    let established = manager.handle(events: machine.events(), now: &now)
    XCTAssertEqual(established, [route])
    XCTAssertNotNil(manager.topology.router(at: route), "the fabric gained the router")
    XCTAssertTrue(manager.tunneling.usb3Tunnels.contains(route.raw))
    XCTAssertNotNil(manager.tunneling.pciTunnels[route.raw])
  }

  func testAnUnpluggedRouterLosesItsTunnelsAndItsHopIDs() throws {
    let machine = try Machine()
    machine.bareHost()
    let policy = TestPolicy()
    let manager = Usb4ConnectionManager(channel: machine.channel, delay: machine.delay, policy: policy)
    var now: UInt64 = 0
    let route = machine.plugDevice()
    _ = machine.events()  // drop the plug events; begin reads what is there
    XCTAssertEqual(manager.begin(now: &now), [route])
    XCTAssertFalse(manager.tunneling.hopIDsInUse.isEmpty)

    machine.network.unplug((.host, 1), (route, 0))
    let established = manager.handle(events: machine.events(), now: &now)
    XCTAssertTrue(established.isEmpty)
    XCTAssertNil(manager.topology.router(at: route), "the fabric forgot the router")
    XCTAssertTrue(manager.tunneling.usb3Tunnels.isEmpty)
    XCTAssertTrue(manager.tunneling.pciTunnels.isEmpty)
    XCTAssertTrue(manager.tunneling.hopIDsInUse.isEmpty, "every hop ID went back")
    // The host end's adapters are switched off, and its lane input hop
    // entry is disabled: nothing forwards into the void.
    let host = machine.network.routers[Usb4Route.host.raw]!
    XCTAssertEqual(host.ports[2]!.space[0] & 1 << 31, 0, "USB3 downstream path enable")
    XCTAssertEqual(host.ports[3]!.space[0] & 1 << 31, 0, "PCIe downstream path enable")
    if let entry = host.ports[2]?.hops[16] {
      XCTAssertEqual(entry[0] & 1 << 31, 0, "the surviving hop entry is disabled")
    }
  }

  func testUnplugDoesNotWriteToDeadRouters() throws {
    let machine = try Machine()
    machine.bareHost()
    let policy = TestPolicy()
    let manager = Usb4ConnectionManager(channel: machine.channel, delay: machine.delay, policy: policy)
    var now: UInt64 = 0
    let route = machine.plugDevice()
    _ = machine.events()
    _ = manager.begin(now: &now)
    machine.network.unplug((.host, 1), (route, 0))

    // The simulation still answers the detached router, so every write
    // the teardown makes to it would be visible as an access: the live
    // fabric needs only the host adapter's two state reads and writes
    // and the surviving hop-entry clears — a small constant, while each
    // dead write would cost the channel's whole retry time as well.
    let before = machine.network.accesses
    let timeBefore = now
    _ = manager.handle(events: machine.events(), now: &now)
    let accesses = machine.network.accesses - before
    XCTAssertLessThanOrEqual(accesses, 24, "teardown touched only the host router")
    XCTAssertLessThan(now - timeBefore, 100_000, "no dead write waited out the retry time")
  }

  func testAReplacementOnTheSamePortGetsFreshTunnels() throws {
    let machine = try Machine()
    machine.bareHost()
    let policy = TestPolicy()
    let manager = Usb4ConnectionManager(channel: machine.channel, delay: machine.delay, policy: policy)
    var now: UInt64 = 0
    let route = machine.plugDevice()
    _ = machine.events()
    _ = manager.begin(now: &now)

    machine.network.unplug((.host, 1), (route, 0))
    machine.network.routers[route.raw] = nil
    _ = manager.handle(events: machine.events(), now: &now)
    XCTAssertTrue(manager.tunneling.hopIDsInUse.isEmpty)

    // Another device on the same port, at the same route: the tunnels
    // are established anew rather than inherited.
    let replacement = SimulatedRouter(route: route, portCount: 3, depth: 1, upstreamPort: 0)
    replacement.ports[1]?.type = .pcieUp
    replacement.ports[2]?.type = .usb3Up
    machine.network.add(replacement)
    machine.network.plug((.host, 1), (route, 0))
    let established = manager.handle(events: machine.events(), now: &now)
    XCTAssertEqual(established, [route])
    XCTAssertTrue(manager.tunneling.usb3Tunnels.contains(route.raw))
    XCTAssertNotNil(manager.tunneling.pciTunnels[route.raw])
  }

  func testAPendingApprovalIsForgottenWhenTheDeviceLeaves() throws {
    let machine = try Machine()
    machine.bareHost()
    let policy = TestPolicy()
    policy.approved = false
    let manager = Usb4ConnectionManager(channel: machine.channel, delay: machine.delay, policy: policy)
    var now: UInt64 = 0
    let route = machine.plugDevice()
    _ = machine.events()
    XCTAssertEqual(manager.begin(now: &now), [route], "USB3 tunnels regardless; only PCIe waits")
    XCTAssertEqual(manager.tunnelManager.pendingApproval, [route.raw])

    machine.network.unplug((.host, 1), (route, 0))
    machine.network.routers[route.raw] = nil
    _ = manager.handle(events: machine.events(), now: &now)
    XCTAssertTrue(manager.tunnelManager.pendingApproval.isEmpty, "the undecided device is not remembered")

    // A replacement at the same route is a new identity: the approval is
    // asked for it rather than answered from the departed one's refusal.
    policy.approved = true
    policy.asked = []
    let replacement = SimulatedRouter(route: route, portCount: 3, depth: 1, upstreamPort: 0)
    replacement.ports[1]?.type = .pcieUp
    machine.network.add(replacement)
    machine.network.plug((.host, 1), (route, 0))
    let established = manager.handle(events: machine.events(), now: &now)
    XCTAssertEqual(established, [route])
    XCTAssertFalse(policy.asked.isEmpty, "the new device was asked about")
  }

  func testPendingTunnelsAreRetriedWhenTheSystemUnlocks() throws {
    let machine = try Machine()
    machine.bareHost()
    let policy = TestPolicy()
    policy.unlocked = false
    let manager = Usb4ConnectionManager(channel: machine.channel, delay: machine.delay, policy: policy)
    var now: UInt64 = 0
    let route = machine.plugDevice()
    _ = machine.events()
    XCTAssertEqual(manager.begin(now: &now), [route], "USB3 tunnels regardless")
    XCTAssertTrue(policy.asked.isEmpty, "a locked system is never even asked")
    XCTAssertEqual(manager.tunnelManager.pendingApproval, [route.raw])

    policy.unlocked = true
    XCTAssertEqual(manager.retryPending(now: &now), [route])
    XCTAssertNotNil(manager.tunneling.pciTunnels[route.raw])
    XCTAssertTrue(manager.tunnelManager.pendingApproval.isEmpty)
  }

  func testAnUnplugBelowARouterKeepsTheRestOfTheFabric() throws {
    let machine = try Machine()
    machine.bareHost()
    let policy = TestPolicy()
    let manager = Usb4ConnectionManager(channel: machine.channel, delay: machine.delay, policy: policy)
    var now: UInt64 = 0

    // host -1-> middle -2-> leaf, the leaf with USB3.
    let middleRoute = Usb4Route.host.down(1)
    let middle = SimulatedRouter(route: middleRoute, portCount: 2, depth: 1, upstreamPort: 0)
    middle.ports[2]?.type = .lane
    machine.network.add(middle)
    let leafRoute = middleRoute.down(2)
    let leaf = SimulatedRouter(route: leafRoute, portCount: 2, depth: 2, upstreamPort: 0)
    leaf.ports[1]?.type = .usb3Up
    machine.network.add(leaf)
    machine.network.plug((.host, 1), (middleRoute, 0))
    machine.network.plug((middleRoute, 2), (leafRoute, 0))
    _ = machine.events()
    XCTAssertEqual(manager.begin(now: &now).sorted { $0.raw < $1.raw }, [leafRoute])

    // Unplugging the middle router at the host retracts both routers,
    // but the middle's lane entry in the host is cleared while nothing
    // is written to either dead router.
    machine.network.unplug((.host, 1), (middleRoute, 0))
    _ = manager.handle(events: machine.events(), now: &now)
    XCTAssertNil(manager.topology.router(at: middleRoute))
    XCTAssertNil(manager.topology.router(at: leafRoute))
    XCTAssertEqual(manager.topology.routers.count, 1, "the host router remains")
    XCTAssertTrue(manager.tunneling.hopIDsInUse.isEmpty)
  }

  func testRescanCostsOnlyTheSubtree() throws {
    let machine = try Machine()
    machine.bareHost()
    let policy = TestPolicy()
    let manager = Usb4ConnectionManager(channel: machine.channel, delay: machine.delay, policy: policy)
    var now: UInt64 = 0
    _ = manager.begin(now: &now)

    _ = machine.plugDevice()
    let before = machine.network.accesses
    _ = manager.handle(events: machine.events(), now: &now)
    let accesses = machine.network.accesses - before
    // The appearing subtree is one router of four ports (one read of the
    // router space, one per adapter, lane extra) plus the tunnel writes;
    // a full re-enumeration would re-read the host on top and grow with
    // the fabric rather than with the subtree.
    XCTAssertLessThanOrEqual(accesses, 60, "hot-plug enumeration stays local")
  }
}
