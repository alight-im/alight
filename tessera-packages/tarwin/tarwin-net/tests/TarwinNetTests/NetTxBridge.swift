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
