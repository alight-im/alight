import TarwinDeviceKit
import Usb4
import UsbHost
import XCTest
@testable import Usb4Simulation

/// Delays by pumping the simulated hardware: time passing is what the
/// interface does while the driver waits.
final class PumpDelay: UsbDelay {
  let nhi: SimulatedNhi
  init(_ nhi: SimulatedNhi) { self.nhi = nhi }
  public func wait(microseconds: UInt64) { nhi.service() }
}

final class ChannelTests: XCTestCase {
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
  }

  func testAConfigReadRoundTrips() throws {
    let machine = try Machine()
    let host = SimulatedRouter(route: .host, portCount: 4, depth: 0)
    machine.network.add(host)
    var now: UInt64 = 0
    switch machine.channel.readConfig(
      route: .host, space: .router, offset: 0, length: 4, delay: machine.delay, now: &now)
    {
    case let .success(data):
      XCTAssertEqual(data.count, 4)
      XCTAssertEqual(data[0] & 0xffff, 0x8086)
    case let .failure(error):
      XCTFail("read failed: \(error)")
    }
  }

  func testAConfigWriteIsAnsweredAndHeld() throws {
    let machine = try Machine()
    let host = SimulatedRouter(route: .host, portCount: 4, depth: 0)
    machine.network.add(host)
    var now: UInt64 = 0
    switch machine.channel.writeConfig(
      route: .host, port: 2, space: .port, offset: 8, data: [0xcafe], delay: machine.delay,
      now: &now)
    {
    case .success: break
    case let .failure(error): XCTFail("write failed: \(error)")
    }
    XCTAssertEqual(machine.network.routers[0]?.ports[2]?.space[8], 0xcafe)
  }

  func testAnAbsentRouterRefuses() throws {
    let machine = try Machine()
    machine.network.add(SimulatedRouter(route: .host, portCount: 2, depth: 0))
    var now: UInt64 = 0
    switch machine.channel.readConfig(
      route: Usb4Route(raw: 0x03), space: .router, offset: 0, length: 4, delay: machine.delay,
      now: &now)
    {
    case let .failure(.refused(error)):
      XCTAssertEqual(error, .portNotConnected)
    case let other:
      XCTFail("expected refusal, got \(other)")
    }
  }

  func testACorruptAnswerIsNotBelievedAndTheRetryAnswers() throws {
    let machine = try Machine()
    machine.network.add(SimulatedRouter(route: .host, portCount: 2, depth: 0))
    machine.nhi.corruptNextFrame = true
    var now: UInt64 = 0
    switch machine.channel.readConfig(
      route: .host, space: .router, offset: 0, length: 1, delay: machine.delay, now: &now)
    {
    case let .success(data):
      XCTAssertEqual(data.count, 1)
    case let .failure(error):
      XCTFail("the retry should have answered: \(error)")
    }
  }

  func testARequestNothingAnswersTimesOut() throws {
    let machine = try Machine()
    machine.network.silent = true
    machine.channel.requestTimeLimitMicroseconds = 200
    let id = try machine.channel.submitRead(
      route: .host, port: 0, space: .router, offset: 0, length: 1
    ).get()
    var now: UInt64 = 0
    var timedOut = false
    for _ in 0..<200 {
      machine.nhi.service()
      let result = machine.channel.service(now: now)
      for completion in result.completions {
        if case let .timedOut(completed, _) = completion, completed == id { timedOut = true }
      }
      now &+= 100
      if timedOut { break }
    }
    XCTAssertTrue(timedOut, "the request must be given up after its retries")
  }

  func testEnumerationFindsTheFabric() throws {
    let machine = try Machine()
    let host = SimulatedRouter(route: .host, portCount: 4, depth: 0)
    // The host router's own upstream lane port does not exist; give it
    // lanes on ports 1 and 2 and a PCIe adapter on 3.
    host.ports[1]?.type = .lane
    host.ports[2]?.type = .lane
    host.ports[3]?.type = .pcieUp
    machine.network.add(host)
    let child = SimulatedRouter(route: Usb4Route.host.down(1), portCount: 3, depth: 1, upstreamPort: 0)
    child.ports[1]?.type = .usb3Up
    child.ports[2]?.type = .dpIn
    machine.network.add(child)
    machine.network.plug((.host, 1), (Usb4Route.host.down(1), 0))

    var now: UInt64 = 0
    let enumerator = Usb4Enumerator(channel: machine.channel, delay: machine.delay)
    let topology = enumerator.enumerate(now: &now)
    XCTAssertTrue(topology.inaccessible.isEmpty, "holes: \(topology.inaccessible)")
    XCTAssertEqual(topology.routers.count, 2)
    let hostNode = try XCTUnwrap(topology.router(at: .host))
    XCTAssertEqual(hostNode.adapters.count, 5)  // ports 0...4
    XCTAssertEqual(hostNode.adapters.first { $0.number == 1 }?.type, .lane)
    XCTAssertEqual(hostNode.adapters.first { $0.number == 1 }?.linkUp, true)
    XCTAssertEqual(hostNode.adapters.first { $0.number == 3 }?.type, .pcieUp)
    let childNode = try XCTUnwrap(topology.router(at: .host.down(1)))
    XCTAssertEqual(childNode.depth, 1)
    XCTAssertEqual(childNode.adapters.first { $0.number == 1 }?.type, .usb3Up)
    XCTAssertEqual(childNode.adapters.first { $0.number == 2 }?.type, .dpIn)
  }

  func testEnumerationReadsEachAdapterOnce() throws {
    let machine = try Machine()
    let host = SimulatedRouter(route: .host, portCount: 2, depth: 0)
    host.ports[1]?.type = .lane
    machine.network.add(host)
    let child = SimulatedRouter(route: .host.down(1), portCount: 2, depth: 1, upstreamPort: 0)
    machine.network.add(child)
    machine.network.plug((.host, 1), (.host.down(1), 0))
    machine.network.accesses  // warm
    var now: UInt64 = 0
    _ = Usb4Enumerator(channel: machine.channel, delay: machine.delay).enumerate(now: &now)
    // Host: 1 router read + 3 ports × (1 + lane extra for port 1) and the
    // child the same: bounded, no rescanning.
    let accesses = machine.network.accesses
    XCTAssertLessThanOrEqual(accesses, 16, "enumeration rescans: \(accesses) accesses")
  }

  func testAPlugEventArrivesAndIsAcknowledged() throws {
    let machine = try Machine()
    machine.network.add(SimulatedRouter(route: .host, portCount: 3, depth: 0))
    let child = SimulatedRouter(route: .host.down(2), portCount: 2, depth: 1, upstreamPort: 0)
    machine.network.add(child)
    machine.network.plug((.host, 2), (.host.down(2), 0))
    let now: UInt64 = 0
    machine.nhi.service()
    let result = machine.channel.service(now: now)
    // Both ends of the new link report their own port.
    XCTAssertEqual(result.plugEvents.count, 2)
    XCTAssertTrue(result.plugEvents.contains { $0.route == .host && $0.port == 2 && !$0.unplug })
    XCTAssertTrue(result.plugEvents.contains { $0.route == .host.down(2) && $0.port == 0 })
    // The acknowledgement is an error-shaped packet the channel transmits:
    // it must not be delivered back as an event, and the queue drains.
    machine.nhi.service()
    let next = machine.channel.service(now: now)
    XCTAssertTrue(next.plugEvents.isEmpty)
  }

  func testAnUnplugEventCarriesItsDirection() throws {
    let machine = try Machine()
    machine.network.add(SimulatedRouter(route: .host, portCount: 3, depth: 0))
    let child = SimulatedRouter(route: .host.down(1), portCount: 2, depth: 1, upstreamPort: 0)
    machine.network.add(child)
    machine.network.plug((.host, 1), (.host.down(1), 0))
    machine.network.unplug((.host, 1), (.host.down(1), 0))
    machine.nhi.service()
    let events = machine.channel.service(now: 0).plugEvents
    XCTAssertTrue(events.contains { $0.unplug })
  }
}
