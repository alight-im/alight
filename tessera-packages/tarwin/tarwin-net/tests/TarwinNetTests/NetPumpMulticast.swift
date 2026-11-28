import XCTest

@testable import TarwinNet

final class NetPumpMulticastTests: XCTestCase {
  private let local: [UInt8] = [192, 0, 2, 2], peer: [UInt8] = [192, 0, 2, 9]
  private let group: [UInt8] = [239, 1, 2, 3]

  private func mailbox() -> UdpMailbox {
    var binding = UdpEndpoint(process: 7, family: .v4, port: 9, limit: 1)
    binding.local = local
    return UdpMailbox(koid: 99, binding: binding, interface: 5, epoch: 1, packets: 2, bytes: 4096)!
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
    // IGMPv2 membership report is type 0x16, protocol 2 in the IP header
    XCTAssertEqual(emitted[0][9], 2)
    XCTAssertTrue([0x16, 0x12].contains(emitted[0][20]))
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
    // general IGMP query: v4 proto 2, type 0x11, max-resp 100 (10s)
    var query = [UInt8](repeating: 0, count: 28)
    query[0] = 0x45
    query[2] = 0; query[3] = 28
    query[8] = 1; query[9] = 2
    query[12] = 10; query[13] = 0; query[14] = 0; query[15] = 1
    query[16] = 224; query[17] = 0; query[18] = 0; query[19] = 1
    query[20] = 0x11  // query
    query[21] = 100   // max resp 10 seconds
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
    // IGMP leave group is type 0x17
    XCTAssertEqual(emitted[0][20], 0x17)
  }

  func testNonMulticastJoinRejected() {
    let pump = NetPump(capacity: 4)
    pump.addMailbox(mailbox())
    XCTAssertFalse(
      pump.joinGroup(99, [10, 0, 0, 1], source: local, interface: 5, at: 0, random: { $0 }) {
        _ in true
      })
  }
}
