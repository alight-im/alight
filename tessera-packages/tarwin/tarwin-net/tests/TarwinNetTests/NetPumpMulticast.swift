import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class NetPumpMulticastTests: XCTestCase {
  private let local: [UInt8] = [192, 0, 2, 2], peer: [UInt8] = [192, 0, 2, 9]
  private let group: [UInt8] = [239, 1, 2, 3]

  private func mailbox(koid: UInt64 = 99, interface: UInt32 = 5, port: UInt16 = 9) -> UdpMailbox {
    var binding = UdpEndpoint(process: 7, family: .v4, port: port, limit: 1)
    binding.local = local
    return UdpMailbox(
      koid: koid, binding: binding, interface: interface, epoch: 1, packets: 2, bytes: 4096)!
  }
  private func multicastDatagram() -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: peer, destination: group, sourcePort: 5000, destinationPort: 9,
      hops: 1, mtu: 1500)
    guard case .packet(let bytes) = udpOutput(route, [1, 2, 3]) else {
      fatalError("encode failed")
    }
    return bytes
  }
  private func feed(_ pump: NetPump, _ packet: [UInt8], emitted: inout [[UInt8]]) -> NetPump.WireInput {
    pump.inputWire(
      packet, interface: 5, epoch: 1, mtu: 1500, at: 1000,
      permit: { _ in true }, initial: { (0, nil) }, canPromote: { false },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { emitted.append($0.bytes); return true })
  }

  func testJoinEmitsReportPaced() {
    let pump = NetPump(capacity: 4)
    pump.addMailbox(mailbox())
    var emitted: [[UInt8]] = []
    XCTAssertTrue(
      pump.joinGroup(99, group, source: local, interface: 5, at: 0, random: { $0 }) {
        emitted.append($0.bytes)
        return true
      })
    XCTAssertEqual(emitted.count, 1)
    // With no older querier on the link the join is a version 3 change report.
    XCTAssertEqual(
      MembershipWire.read(emitted[0])?.records, [MembershipWire.Record(type: 4, group: group)])
  }

  func testMulticastDatagramDeliveredOnlyAfterJoin() {
    let pump = NetPump(capacity: 4)
    pump.addMailbox(mailbox())
    var emitted: [[UInt8]] = []
    // before join: not delivered (undeliverable -> also generates no report)
    let before = feed(pump, multicastDatagram(), emitted: &emitted)
    if case .datagram(.queued) = before { XCTFail("delivered before join") }
    // join, then the same datagram queues
    XCTAssertTrue(
      pump.joinGroup(
        99, group, source: local, interface: 5, at: 0, random: { $0 }, publish: { _ in true }))
    let after = feed(pump, multicastDatagram(), emitted: &emitted)
    guard case .datagram(.queued) = after else {
      return XCTFail("not delivered after join: \(after)")
    }
  }

  func testIgmpQueryTriggersDeferredReport() {
    let pump = NetPump(capacity: 4)
    pump.addMailbox(mailbox())
    XCTAssertTrue(
      pump.joinGroup(
        99, group, source: local, interface: 5, at: 0, random: { $0 }, publish: { _ in true }))
    // General query with a ten second response time.
    let query = MembershipWire.igmpQuery(version: 3, code: 100)
    var emitted: [[UInt8]] = []
    pump.inputGroupProtocol(query, interface: 5, at: 0, random: { _ in 50_000_000 }) {
      emitted.append($0.bytes)
      return true
    }
    // query defers a report rather than emitting one immediately in most
    // cases, but a random of zero-time may emit at once: either a scheduled
    // emission now, or timer service emits it after the deadline
    if emitted.isEmpty {
      _ = pump.serviceMemberships(at: 100_000_000) {
        emitted.append($0.bytes)
        return true
      }
    }
    XCTAssertFalse(emitted.isEmpty)
    XCTAssertEqual(emitted[0][9], 2)
  }

  func testLeaveEmitsLeaveMessage() {
    let pump = NetPump(capacity: 4)
    pump.addMailbox(mailbox())
    XCTAssertTrue(
      pump.joinGroup(
        99, group, source: local, interface: 5, at: 0, random: { $0 }, publish: { _ in true }))
    var emitted: [[UInt8]] = []
    XCTAssertTrue(
      pump.leaveGroup(99, group, interface: 5, at: 1) {
        emitted.append($0.bytes)
        return true
      })
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(
      MembershipWire.read(emitted[0])?.records, [MembershipWire.Record(type: 3, group: group)])
  }

  func testNonMulticastJoinRejected() {
    let pump = NetPump(capacity: 4)
    pump.addMailbox(mailbox())
    XCTAssertFalse(
      pump.joinGroup(99, [10, 0, 0, 1], source: local, interface: 5, at: 0, random: { $0 }) {
        _ in true
      })
  }

  func testFixedGroupGeometryRefusesAndRollsBackEndpointJoin() {
    let pump = NetPump(capacity: 4, membershipGroupCapacity: 1)
    pump.addMailbox(mailbox())
    let first = group
    let second: [UInt8] = [239, 1, 2, 4]
    XCTAssertTrue(
      pump.joinGroup(99, first, source: local, interface: 5, at: 0, random: { $0 }) { _ in true })
    XCTAssertFalse(
      pump.joinGroup(99, second, source: local, interface: 5, at: 1, random: { $0 }) { _ in true })
    XCTAssertEqual(pump.groupHolderCount(second, interface: 5), 0)
    XCTAssertEqual(pump.groupHolderCount(first, interface: 5), 1)
  }

  func testFixedInterfaceGeometryRefusesAndRollsBackEndpointJoin() {
    let pump = NetPump(capacity: 4, membershipInterfaceCapacity: 1)
    pump.addMailbox(mailbox())
    pump.addMailbox(mailbox(koid: 100, interface: 6, port: 10))
    XCTAssertTrue(
      pump.joinGroup(99, group, source: local, interface: 5, at: 0, random: { $0 }) { _ in true })
    XCTAssertFalse(
      pump.joinGroup(100, group, source: local, interface: 6, at: 1, random: { $0 }) { _ in true })
    XCTAssertEqual(pump.groupHolderCount(group, interface: 6), 0)
    XCTAssertEqual(pump.groupHolderCount(group, interface: 5), 1)
  }
}

