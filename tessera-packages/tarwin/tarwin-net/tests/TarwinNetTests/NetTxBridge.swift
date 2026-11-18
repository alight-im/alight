import XCTest
@testable import TarwinNet

final class NetTxBridgeTests: XCTestCase {
  private func bridge(slots: Int = 8, packets: Int = 16, flows: Int = 8) -> NetTxBridge {
    NetTxBridge(slots: slots, slotBytes: 2048, queuePackets: packets, queueFlows: flows) {
      $0 == 0 ? 100 : $0
    }!
  }
  private func egress(
    _ bytes: [UInt8], connection: UInt64, flow: UInt64, notBefore: UInt64 = 0,
    background: Bool = false
  ) -> NetEgress {
    NetEgress(connection: connection, bytes: bytes, notBefore: notBefore, flow: flow,
      background: background)
  }

  func testPublishDrainRoundtripPreservesBytes() {
    let b = bridge()
    let payload = [UInt8](repeating: 0xa5, count: 100)
    XCTAssertTrue(b.publish(egress(payload, connection: 1, flow: 1)))
    var out: [[UInt8]] = []
    XCTAssertEqual(b.drain(at: 0, congested: false) { bytes, _ in
      out.append(Array(bytes))
      return true
    }, 1)
    XCTAssertEqual(out, [payload])
  }

  func testDepartureTimesGateEligibility() {
    let b = bridge()
    XCTAssertTrue(b.publish(egress([1], connection: 1, flow: 1, notBefore: 500)))
    XCTAssertEqual(b.drain(at: 499, congested: false) { _, _ in true }, 0)
    XCTAssertEqual(b.drain(at: 500, congested: false) { _, _ in true }, 1)
  }

  func testPerFlowFairnessAlternatesFlows() {
    let b = bridge()
    for i in 0..<3 {
      XCTAssertTrue(b.publish(egress([UInt8(i)], connection: 1, flow: 1)))
      XCTAssertTrue(b.publish(egress([UInt8(10 + i)], connection: 2, flow: 2)))
    }
    var order: [[UInt8]] = []
    XCTAssertEqual(b.drain(at: 0, congested: false) { bytes, _ in
      order.append(Array(bytes))
      return true
    }, 6)
    // equal-size packets on two flows must interleave, not head-of-line block
    XCTAssertEqual(order, [[0], [10], [1], [11], [2], [12]])
  }

  func testBackgroundYieldsUnderCongestion() {
    let b = bridge()
    XCTAssertTrue(b.publish(egress([1], connection: 1, flow: 1, background: true)))
    XCTAssertTrue(b.publish(egress([2], connection: 2, flow: 2)))
    var order: [[UInt8]] = []
    XCTAssertEqual(b.drain(at: 0, congested: true) { bytes, _ in
      order.append(Array(bytes))
      return true
    }, 2)
    XCTAssertEqual(order.first, [2])
  }

  func testFullPoolIsBackpressureNotLoss() {
    let b = bridge(slots: 1)
    XCTAssertTrue(b.publish(egress([1], connection: 1, flow: 1)))
    XCTAssertFalse(b.publish(egress([2], connection: 1, flow: 1)))
    // completion frees the slot, so the retry succeeds
    XCTAssertEqual(b.drain(at: 0, congested: false) { _, _ in true }, 1)
    XCTAssertTrue(b.publish(egress([2], connection: 1, flow: 1)))
  }

  func testOversizedPacketRejectedWithoutEnqueue() {
    let b = bridge()
    XCTAssertFalse(b.publish(egress([UInt8](repeating: 0, count: 3000), connection: 1, flow: 1)))
    XCTAssertEqual(b.drain(at: 0, congested: false) { _, _ in true }, 0)
  }

  func testTransmitBackpressureLeavesPacketQueued() {
    let b = bridge()
    XCTAssertTrue(b.publish(egress([1], connection: 1, flow: 1)))
    // ring full: nothing is lost or stuck, the packet stays queued
    XCTAssertEqual(b.drain(at: 0, congested: false) { _, _ in false }, 0)
    var out: [[UInt8]] = []
    XCTAssertEqual(b.drain(at: 0, congested: false) { bytes, _ in
      out.append(Array(bytes))
      return true
    }, 1)
    XCTAssertEqual(out, [[1]])
  }

  func testUnattributedConnectionRejected() {
    let b = NetTxBridge(slots: 4, slotBytes: 2048, queuePackets: 8, queueFlows: 4) { _ in 0 }!
    XCTAssertFalse(b.publish(egress([1], connection: 1, flow: 1)))
  }
}

final class NetTxBridgeZeroCopyTests: XCTestCase {
  private func bridge() -> NetTxBridge {
    NetTxBridge(slots: 2, slotBytes: 2048, queuePackets: 8, queueFlows: 4) { _ in 100 }!
  }
  private func packet(flow: UInt64, bytes: UInt32 = 100, notBefore: UInt64 = 0) -> TxPacket {
    TxPacket(process: 100, flow: flow, memory: 7, offset: 4096, bytes: bytes,
      notBefore: notBefore, background: false)
  }

  func testReferencedPacketDrainsWithoutPoolConsumption() {
    let b = bridge()
    let payload: [UInt8] = Array(repeating: 0x5a, count: 100)
    var released: [(UInt64, TxDisposition)] = []
    XCTAssertTrue(b.publishReferenced(packet(flow: 1), pin: 42) { pin, d in
      released.append((pin, d))
    })
    // pool slots untouched: both still free for copy-mode publishes
    XCTAssertTrue(b.publish(NetEgress(connection: 1, bytes: [1], notBefore: 0, flow: 2, background: false)))
    XCTAssertTrue(b.publish(NetEgress(connection: 1, bytes: [2], notBefore: 0, flow: 3, background: false)))
    var out: [[UInt8]] = []
    let sent = b.drain(at: 0, congested: false, read: { pin in
      pin == 42 ? payload[...] : nil
    }) { bytes, _ in
      out.append(Array(bytes))
      return true
    }
    XCTAssertEqual(sent, 3)
    XCTAssertTrue(out.contains(payload))
    // completion reported the pin back to its owner
    XCTAssertEqual(released.count, 1)
    XCTAssertEqual(released[0].0, 42)
  }

  func testReferencedWithoutReaderStaysQueued() {
    let b = bridge()
    XCTAssertTrue(b.publishReferenced(packet(flow: 1), pin: 42) { _, _ in })
    var released = 0
    // no reader: nothing dispatches, nothing is lost
    XCTAssertEqual(b.drain(at: 0, congested: false) { _, _ in true }, 0)
    // with a reader the same packet transmits
    XCTAssertEqual(b.drain(at: 0, congested: false, read: { _ in [9][...] }) { _, _ in true }, 1)
    _ = released
  }

  func testZeroPinRejected() {
    let b = bridge()
    XCTAssertFalse(b.publishReferenced(packet(flow: 1), pin: 0) { _, _ in })
  }

  func testReferencedObeysDepartureTimes() {
    let b = bridge()
    XCTAssertTrue(b.publishReferenced(packet(flow: 1, notBefore: 500), pin: 42) { _, _ in })
    XCTAssertEqual(b.drain(at: 499, congested: false, read: { _ in [1][...] }) { _, _ in true }, 0)
    XCTAssertEqual(b.drain(at: 500, congested: false, read: { _ in [1][...] }) { _, _ in true }, 1)
  }

  func testQueueFullReleasesOwnershipBackToCaller() {
    // queuePackets 1: second referenced enqueue fails and must not retain
    // the pin — the caller still owns the memory
    let b = NetTxBridge(slots: 1, slotBytes: 2048, queuePackets: 1, queueFlows: 4) { _ in 100 }!
    XCTAssertTrue(b.publishReferenced(packet(flow: 1), pin: 42) { _, _ in })
    XCTAssertFalse(b.publishReferenced(packet(flow: 2), pin: 43) { _, _ in
      XCTFail("release must not fire for a packet never enqueued")
    })
  }
}
