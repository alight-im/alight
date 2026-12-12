import TarwinNetIPv6
import TarwinObject
import XCTest

@testable import TarwinNet

/// Tarwin §21.3 rule 2: the network service, holding the Network resource,
/// decides which interfaces an application may use.
final class ApplicationPolicyTests: XCTestCase {
  private let host: [UInt8] = [127, 0, 0, 1]
  private let all = NetWorker.networkClient | NetWorker.networkServer

  private func makeWorker() -> NetWorker {
    let worker = NetWorker(
      capacity: 16, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) }, loopback: true)
    worker.updateInterfaceAddresses([InterfaceAddress(family: .v4, bytes: host, prefixLength: 8)!])
    return worker
  }

  /// Run `body` with an authority made from a registered Network resource.
  private func withAuthority(_ body: (NetworkAuthority) -> Void) {
    let slots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
      capacity: TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    defer { slots.deallocate() }
    let source = KoidSource()
    var directory = ResourceDirectory(slots: slots)!
    let network = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)!
    XCTAssertEqual(directory.register(network, kind: .network), .created)
    guard let authority = NetworkAuthority(resource: network, directory: directory) else {
      return XCTFail("the Network resource must authorize policy")
    }
    body(authority)
  }

  func testOnlyTheNetworkResourceAuthorizesPolicy() {
    let slots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
      capacity: TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    defer { slots.deallocate() }
    let source = KoidSource()
    var directory = ResourceDirectory(slots: slots)!
    let power = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)!
    let stray = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)!
    XCTAssertEqual(directory.register(power, kind: .power), .created)
    XCTAssertNil(NetworkAuthority(resource: power, directory: directory))
    XCTAssertNil(NetworkAuthority(resource: stray, directory: directory))
  }

  func testDeniedApplicationCannotStartTrafficWhileOthersCan() {
    withAuthority { authority in
      let worker = makeWorker()
      worker.setApplicationInterfaceAccess(application: 7, allowed: false, authority: authority)
      XCTAssertTrue(worker.createEndpoint(koid: 1, application: 7))
      XCTAssertTrue(worker.createEndpoint(koid: 2, application: 7))
      XCTAssertTrue(worker.createEndpoint(koid: 3, application: 7))
      XCTAssertTrue(worker.createEndpoint(koid: 4, proto: 1, application: 7))
      XCTAssertEqual(
        worker.bindEndpoint(1, local: host, port: 81, entitlements: all), .denied)
      XCTAssertEqual(
        worker.listenEndpoint(
          2, local: host, port: 80, backlog: 4, receiveBytes: 4096, entitlements: all),
        .denied)
      guard case .failure(.denied) = worker.connectEndpoint(
        3, remote: host, remotePort: 80, localPort: 9000, receiveBytes: 4096, retries: 3,
        entitlements: all, at: 0)
      else { return XCTFail("a barred application connected") }
      XCTAssertEqual(
        worker.bindDatagramEndpoint(
          4, process: 1, local: host, port: 53, packets: 8, bytes: 4096, entitlements: all),
        .denied)
      worker.runPass(at: 1)
      XCTAssertTrue(worker.drainDriver().isEmpty)

      // Another application on the same interface is unaffected.
      XCTAssertTrue(worker.createEndpoint(koid: 5, application: 8))
      XCTAssertNil(
        worker.listenEndpoint(
          5, local: host, port: 80, backlog: 4, receiveBytes: 4096, entitlements: all))
    }
  }

  func testDenialSilencesEstablishedStreamAndAllowingAgainAdmitsNewEndpoints() {
    withAuthority { authority in
      let worker = makeWorker()
      XCTAssertTrue(worker.createEndpoint(koid: 1, application: 8))
      XCTAssertNil(
        worker.listenEndpoint(
          1, local: host, port: 80, backlog: 4, receiveBytes: 4096, entitlements: all,
          multipathKeys: { 77 }))
      XCTAssertTrue(worker.createEndpoint(koid: 2, application: 7))
      guard case .success(let client) = worker.connectEndpoint(
        2, remote: host, remotePort: 80, localPort: 9000, receiveBytes: 4096, retries: 3,
        entitlements: all, at: 0)
      else { return XCTFail("connect refused") }
      worker.runPass(at: 1)
      XCTAssertEqual(worker.pump.state(of: client), .established)
      guard let serverConnection = worker.nextPromotion() else { return XCTFail("no promotion") }
      XCTAssertTrue(worker.createEndpoint(koid: 3))
      worker.rebindStream(3, connection: serverConnection, inheritingFrom: 1)
      XCTAssertEqual(worker.endpointApplication(3), 8)

      var cancelled = 0
      worker.submit(
        NetWorker.Operation(endpoint: 2, cancel: { cancelled += 1 }, poll: { _ in false }))
      var now: UInt64 = 10
      while now < 100_000 {
        worker.runPass(at: now)
        now += 1_000
      }

      worker.setApplicationInterfaceAccess(application: 7, allowed: false, authority: authority)
      XCTAssertFalse(worker.applicationInterfaceAccess(7))
      XCTAssertEqual(cancelled, 1)
      XCTAssertNil(worker.pump.state(of: client))
      XCTAssertEqual(worker.writeStream(2, [1, 2, 3][...], at: now), 0)
      XCTAssertEqual(worker.endpointSignals(2) & 4, 4)

      // The barred application's stream puts nothing more on the interface:
      // the peer hears no data, FIN or RST from it.
      while now < 400_000 {
        worker.runPass(at: now)
        now += 1_000
      }
      XCTAssertTrue(worker.readStream(3, upTo: 64, at: now).isEmpty)
      XCTAssertEqual(worker.streamState(3), .established)

      // Allowing the application again does not resurrect the endpoint, but
      // a new endpoint of the same application works.
      worker.setApplicationInterfaceAccess(application: 7, allowed: true, authority: authority)
      XCTAssertEqual(
        worker.bindEndpoint(2, local: host, port: 9100, entitlements: all), .denied)
      XCTAssertTrue(worker.createEndpoint(koid: 4, application: 7))
      guard case .success(let second) = worker.connectEndpoint(
        4, remote: host, remotePort: 80, localPort: 9001, receiveBytes: 4096, retries: 3,
        entitlements: all, at: now)
      else { return XCTFail("an allowed application was refused") }
      worker.runPass(at: now + 1)
      XCTAssertEqual(worker.pump.state(of: second), .established)

      // Destroying the revoked endpoint emits nothing either.
      worker.destroyEndpoint(koid: 2)
      XCTAssertNil(worker.endpointApplication(2))
    }
  }

  func testDenialRemovesListenerWithItsUnacceptedStreamsAndDatagramDelivery() {
    withAuthority { authority in
      let worker = makeWorker()
      XCTAssertTrue(worker.createEndpoint(koid: 1, application: 7))
      XCTAssertNil(
        worker.listenEndpoint(
          1, local: host, port: 80, backlog: 4, receiveBytes: 4096, entitlements: all,
          multipathKeys: { 77 }))
      XCTAssertTrue(worker.createEndpoint(koid: 2, application: 8))
      guard case .success = worker.connectEndpoint(
        2, remote: host, remotePort: 80, localPort: 9000, receiveBytes: 4096, retries: 3,
        entitlements: all, at: 0)
      else { return XCTFail("connect refused") }
      XCTAssertTrue(worker.createEndpoint(koid: 3, proto: 1, application: 7))
      XCTAssertNil(
        worker.bindDatagramEndpoint(
          3, process: 1, local: host, port: 53, packets: 8, bytes: 4096, entitlements: all))
      XCTAssertTrue(worker.createEndpoint(koid: 4, proto: 1, application: 8))
      XCTAssertNil(
        worker.bindDatagramEndpoint(
          4, process: 1, local: host, port: 5353, packets: 8, bytes: 4096, entitlements: all))
      worker.runPass(at: 1)
      // Before the denial the datagram endpoint receives.
      XCTAssertNil(
        worker.sendDatagramTo(
          4, destination: host, destinationPort: 53, payload: [7], hops: 64, at: 2))
      var early: UInt64 = 3
      var delivered = false
      while early < 50_000, !delivered {
        worker.runPass(at: early)
        delivered = worker.readMailboxMessage(3) != nil
        early += 1_000
      }
      XCTAssertTrue(delivered)
      guard let waiting = worker.promotions.first?.connection,
        let waitingSession = worker.pump.sessionFor(connection: waiting)
      else { return XCTFail("the unaccepted multipath stream has no session") }

      worker.setApplicationInterfaceAccess(application: 7, allowed: false, authority: authority)
      XCTAssertNil(worker.nextPromotion())
      XCTAssertNil(worker.pump.state(of: waiting))
      XCTAssertNil(worker.pump.sessionInfo(waitingSession))
      XCTAssertEqual(
        worker.sendDatagramTo(
          3, destination: host, destinationPort: 5353, payload: [9], hops: 64, at: 60_000),
        .denied)
      // A datagram addressed to the barred application's port is not
      // delivered to it.
      XCTAssertNil(
        worker.sendDatagramTo(
          4, destination: host, destinationPort: 53, payload: [1, 2], hops: 64, at: 60_001))
      var now: UInt64 = 60_002
      while now < 120_000 {
        worker.runPass(at: now)
        now += 1_000
      }
      XCTAssertNil(worker.readMailboxMessage(3))
      // A new connection to the removed listener is not accepted.
      XCTAssertTrue(worker.createEndpoint(koid: 5, application: 8))
      guard case .success(let late) = worker.connectEndpoint(
        5, remote: host, remotePort: 80, localPort: 9002, receiveBytes: 4096, retries: 3,
        entitlements: all, at: now)
      else { return XCTFail("connect refused") }
      worker.runPass(at: now + 1)
      XCTAssertNotEqual(worker.pump.state(of: late), .established)
      XCTAssertNil(worker.nextPromotion())
    }
  }

  func testDenialSilencesStreamsStillClosingAfterTheirEndpointWasDestroyed() {
    withAuthority { authority in
      let worker = makeWorker()
      XCTAssertTrue(worker.createEndpoint(koid: 1, application: 8))
      XCTAssertNil(
        worker.listenEndpoint(
          1, local: host, port: 80, backlog: 4, receiveBytes: 4096, entitlements: all,
          multipathKeys: { 77 }))
      XCTAssertTrue(worker.createEndpoint(koid: 2, application: 7))
      guard case .success(let client) = worker.connectEndpoint(
        2, remote: host, remotePort: 80, localPort: 9000, receiveBytes: 4096, retries: 3,
        entitlements: all, at: 0)
      else { return XCTFail("connect refused") }
      worker.runPass(at: 1)
      guard let serverConnection = worker.nextPromotion() else { return XCTFail("no promotion") }
      XCTAssertTrue(worker.createEndpoint(koid: 3))
      worker.rebindStream(3, connection: serverConnection, inheritingFrom: 1)
      guard let closingSession = worker.pump.sessionFor(connection: client)
      else { return XCTFail("the closing multipath stream has no session") }
      // The server never reads or closes, so the client's close cannot
      // finish: the orphan stays in the pump.
      worker.destroyEndpoint(koid: 2)
      XCTAssertNotNil(worker.pump.state(of: client))
      worker.setApplicationInterfaceAccess(application: 7, allowed: false, authority: authority)
      XCTAssertNil(worker.pump.state(of: client))
      XCTAssertNil(worker.pump.sessionInfo(closingSession))
    }
  }

  func testDenialDropsGroupMembershipWithoutALeaveMessage() {
    withAuthority { authority in
      let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (7, nil) })
      worker.updateInterfaceAddresses([
        InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!
      ])
      let group: [UInt8] = [239, 1, 2, 3]
      XCTAssertTrue(worker.createEndpoint(koid: 1, proto: 1, application: 7))
      XCTAssertNil(
        worker.bindDatagramEndpoint(
          1, process: 1, local: [0, 0, 0, 0], port: 5000, packets: 8, bytes: 4096,
          entitlements: all))
      XCTAssertTrue(worker.joinGroup(1, group))
      var now: UInt64 = 1
      while now < 3_000_000_000 {
        worker.runPass(at: now)
        now += 250_000_000
      }
      _ = worker.drainDriver()
      worker.setApplicationInterfaceAccess(application: 7, allowed: false, authority: authority)
      XCTAssertEqual(worker.pump.groupHolderCount(group, interface: 1), 0)
      XCTAssertFalse(worker.joinGroup(1, group))
      while now < 6_000_000_000 {
        worker.runPass(at: now)
        now += 250_000_000
      }
      XCTAssertTrue(worker.drainDriver().isEmpty)
    }
  }

  func testSyscallCreateAttributesTheCallersApplication() {
    let worker = makeWorker()
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertEqual(worker.endpointApplication(1), 0)
    withAuthority { authority in
      // Endpoints without an application identity are addressable as 0.
      worker.setApplicationInterfaceAccess(application: 0, allowed: false, authority: authority)
      XCTAssertEqual(worker.bindEndpoint(1, local: host, port: 81, entitlements: all), .denied)
    }
  }

  func testFixedApplicationPolicyMemoryRefusesGrowthHonestly() {
    withAuthority { authority in
      let worker = NetWorker(
        capacity: 8, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) },
        loopback: true, endpointLimit: 3, applicationPolicyCapacity: 2, tunnelRouteLimitPerTunnel: 3)
      XCTAssertEqual(worker.applicationPolicyCapacity, 2)
      XCTAssertTrue(worker.createEndpoint(koid: 1, application: 10))
      XCTAssertTrue(
        worker.setApplicationInterfaceAccess(application: 20, allowed: false, authority: authority))

      // Application 30 would need a third policy record. The refusal is
      // honest and the half-created endpoint does not remain attributed.
      XCTAssertFalse(
        worker.setApplicationInterfaceAccess(application: 30, allowed: false, authority: authority))
      XCTAssertTrue(worker.applicationInterfaceAccess(30))
      XCTAssertFalse(worker.createEndpoint(koid: 2, application: 30))
      XCTAssertNil(worker.endpointApplication(2))
      XCTAssertTrue(worker.createEndpoint(koid: 2, application: 10))

      // Allowing the empty denied application releases its record; fixed
      // memory is reusable rather than growth deferred until later.
      XCTAssertTrue(
        worker.setApplicationInterfaceAccess(application: 20, allowed: true, authority: authority))
      XCTAssertTrue(worker.createEndpoint(koid: 3, application: 30))
      XCTAssertEqual(worker.endpointApplication(3), 30)
    }
  }

  /// Barring one application costs what that application owns, not what
  /// the interface carries for everyone else.
  func testDenialCostDoesNotGrowWithOtherApplicationsEndpoints() {
    withAuthority { authority in
      let worker = NetWorker(
        capacity: 16, interface: 1, epoch: 1, entropy: { (0x1234_5678, nil) }, loopback: true,
        endpointLimit: 11_024, tunnelRouteCapacity: 64)
      var next: UInt64 = 1
      func populate(others: Int) {
        for _ in 0..<others {
          XCTAssertTrue(worker.createEndpoint(koid: next, application: 1))
          next += 1
        }
      }
      // Each round bars a fresh application owning 64 endpoints.
      var victim: UInt64 = 1_000
      func measure() -> Duration {
        var best = Duration.seconds(1)
        for _ in 0..<50 {
          victim += 1
          for _ in 0..<64 {
            XCTAssertTrue(worker.createEndpoint(koid: next, application: victim))
            next += 1
          }
          let start = ContinuousClock.now
          worker.setApplicationInterfaceAccess(
            application: victim, allowed: false, authority: authority)
          best = min(best, ContinuousClock.now - start)
        }
        return best
      }
      populate(others: 512)
      let sparse = measure()
      populate(others: 4_096)
      let dense = measure()
      print("deny 64 endpoints: \(sparse) beside 512 others, \(dense) beside 4608 others")
      XCTAssertLessThanOrEqual(
        dense, sparse * 4 + .microseconds(50),
        "denial grew from \(sparse) to \(dense) as unrelated endpoints filled")
      // The refusal check on the send path is one lookup.
      XCTAssertTrue(worker.createEndpoint(koid: next, application: 1))
      let checks = 1_000_000
      var refused = 0
      let start = ContinuousClock.now
      for _ in 0..<checks where worker.endpointPolicyRefuses(next) { refused += 1 }
      let each = (ContinuousClock.now - start) / checks
      print("policy check with 100 barred applications: \(each) per call")
      XCTAssertEqual(refused, 0)
    }
  }
}
