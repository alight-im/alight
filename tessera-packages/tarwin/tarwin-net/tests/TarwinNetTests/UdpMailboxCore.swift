import TarwinNetIPv6
import XCTest
@testable import TarwinNet

final class UdpMailboxCoreTests: XCTestCase {
  private func mailbox(receiveBytes: Int = 4) -> UdpMailbox {
    var binding = UdpEndpoint(process: 7, family: .v4, port: 9000, limit: 1)
    binding.local = [192, 0, 2, 2]
    return UdpMailbox(
      koid: 8, binding: binding, interface: 1, epoch: 1, packets: 2, bytes: receiveBytes)!
  }

  private func packet(
    _ payload: [UInt8], destination: [UInt8] = [192, 0, 2, 2], port: UInt16 = 9000
  ) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 1], destination: destination,
      sourcePort: 4000, destinationPort: port, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(route, payload) else {
      XCTFail("fixture did not encode")
      return []
    }
    return packet
  }

  private func input(
    _ mailbox: UdpMailbox, _ payload: [UInt8], destination: [UInt8] = [192, 0, 2, 2],
    port: UInt16 = 9000
  ) -> DatagramAdmission {
    mailbox.input(packet(payload, destination: destination, port: port), interface: 1, epoch: 1, at: 1) {
      _, _, _ in true
    }
  }

  func testReceiveBudgetMovesInsideFixedMemory() {
    let mailbox = mailbox()
    XCTAssertTrue(mailbox.setReceiveBufferBytes(2))
    XCTAssertEqual(input(mailbox, [1, 2, 3]), .full)
    XCTAssertEqual(input(mailbox, [1, 2]), .queued)
    XCTAssertTrue(mailbox.setReceiveBufferBytes(4))
    mailbox.dequeue(deliveredBytes: 2)
    XCTAssertEqual(input(mailbox, [1, 2, 3, 4]), .queued)
    XCTAssertFalse(mailbox.setReceiveBufferBytes(5))
    XCTAssertEqual(mailbox.receiveBufferBytes, 4)
    XCTAssertEqual(mailbox.bytesQueued, 4)
  }

  func testPreBindBuffersSizeFixedMemoryBeforeBinding() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (7, nil) })
    XCTAssertTrue(worker.createEndpoint(koid: 30, family: 0, proto: 1))
    XCTAssertTrue(worker.setDatagramBuffer(30, receive: true, bytes: 8))
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        30, process: 30, local: [192, 0, 2, 2], port: 9000, packets: 2, bytes: 4,
        entitlements: NetWorker.networkClient | NetWorker.networkServer))
    guard let mailbox = worker.pumpMailbox(30) else { return XCTFail("mailbox missing") }
    XCTAssertEqual(input(mailbox, [1, 2, 3, 4, 5]), .queued)
    XCTAssertFalse(worker.setDatagramBuffer(30, receive: true, bytes: 9))
    XCTAssertEqual(worker.datagramBuffer(30, receive: true), 8)

    XCTAssertTrue(worker.createEndpoint(koid: 31, family: 0, proto: 1))
    XCTAssertTrue(worker.setDatagramBuffer(31, receive: true, bytes: 2))
    XCTAssertTrue(worker.setDatagramBuffer(31, receive: false, bytes: 2))
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        31, process: 31, local: [192, 0, 2, 3], port: 9001, packets: 2, bytes: 4,
        entitlements: NetWorker.networkClient | NetWorker.networkServer))
    guard let smaller = worker.pumpMailbox(31) else { return XCTFail("smaller mailbox missing") }
    XCTAssertEqual(input(smaller, [1, 2, 3], destination: [192, 0, 2, 3], port: 9001), .full)
    XCTAssertEqual(input(smaller, [1, 2], destination: [192, 0, 2, 3], port: 9001), .queued)
    // Binding sizes the fixed memory to the larger of the bind size and the
    // pre-bind budget, so a post-bind budget moves freely inside that memory
    // — here max(4, 2) — while any budget beyond it is refused unchanged.
    XCTAssertTrue(worker.setDatagramBuffer(31, receive: true, bytes: 3))
    XCTAssertEqual(worker.datagramBuffer(31, receive: true), 3)
    XCTAssertTrue(worker.setDatagramBuffer(31, receive: false, bytes: 3))
    XCTAssertEqual(worker.datagramBuffer(31, receive: false), 3)
    XCTAssertFalse(worker.setDatagramBuffer(31, receive: true, bytes: 5))
    XCTAssertEqual(worker.datagramBuffer(31, receive: true), 3)
    XCTAssertFalse(worker.setDatagramBuffer(31, receive: false, bytes: 5))
    XCTAssertEqual(worker.datagramBuffer(31, receive: false), 3)
  }

  func testCoreCorkUsesFixedMemoryAndEgressPublishesInOrder() {
    let mailbox = mailbox(receiveBytes: 64)
    XCTAssertEqual(mailbox.egress.byteLimit, 64)
    XCTAssertFalse(mailbox.setSendBufferBytes(65))
    XCTAssertEqual(mailbox.egress.byteLimit, 64)
    XCTAssertNil(
      mailbox.applyCork(
        destination: [192, 0, 2, 1], port: 4000, chunk: [1, 2], more: true).emit)
    guard let emitted = mailbox.applyCork(
      destination: [192, 0, 2, 1], port: 4000, chunk: [3], more: false).emit
    else { return XCTFail("cork did not finish") }
    XCTAssertEqual(emitted, [1, 2, 3])
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 2], destination: [192, 0, 2, 1],
      sourcePort: 9000, destinationPort: 4000, hops: 64, mtu: 1500)
    let appended = emitted.withUnsafeBytes { span in
      mailbox.egress.append(route, prefix: nil, spans: [span], departure: 0)
    }
    XCTAssertTrue(appended)
    var published: [UInt8] = []
    XCTAssertEqual(
      mailbox.egress.publish(permit: { _ in true }, send: { _, packet, _ in
        published = packet
        return true
      }), .published)
    XCTAssertEqual(Array(published.suffix(3)), [1, 2, 3])
    XCTAssertEqual(mailbox.egress.count, 0)
  }
}
