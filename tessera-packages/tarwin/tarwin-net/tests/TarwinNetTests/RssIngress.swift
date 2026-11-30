import XCTest

@testable import TarwinNet

final class RssIngressTests: XCTestCase {
  private let key = RssKey((0..<40).map { UInt8($0) })!
  private let local: [UInt8] = [10, 0, 0, 1]
  private let peer: [UInt8] = [10, 0, 0, 2]

  private func udpFrame(sourcePort: UInt16, payload: [UInt8]) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: peer, destination: local,
      sourcePort: sourcePort, destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let frame) = udpOutput(route, payload) else {
      XCTFail("no UDP frame")
      return []
    }
    return frame
  }

  private func udpLane(_ sourcePort: UInt16) -> Int {
    key.queue(
      of: 2, source: peer, destination: local,
      sourcePort: sourcePort, destinationPort: 5000)!
  }

  func testTcpAndUdpTuplesSteerToTheHashLane() {
    var ingress = RssIngress(key: key, queueCount: 2)!
    let tcp = wire(70, [1], flags: 24, ack: 1001, window: 64)
    let expectedTcp = key.queue(
      of: 2, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      sourcePort: 80, destinationPort: 0x8144)!
    XCTAssertTrue(ingress.enqueue(tcp, arrivalQueue: (expectedTcp + 1) % 2))

    let sourcePort: UInt16 = 6000
    let udp = udpFrame(sourcePort: sourcePort, payload: [2])
    let expectedUdp = udpLane(sourcePort)
    XCTAssertTrue(ingress.enqueue(udp, arrivalQueue: (expectedUdp + 1) % 2))

    var seen: [(Int, Int, UInt8)] = []
    while let frame = ingress.dequeue() {
      seen.append((frame.arrivalQueue, frame.steeringQueue, frame.bytes.last!))
    }
    XCTAssertEqual(seen.count, 2)
    XCTAssertTrue(seen.contains { $0 == (1 - expectedTcp, expectedTcp, UInt8(1)) })
    XCTAssertTrue(seen.contains { $0 == (1 - expectedUdp, expectedUdp, UInt8(2)) })
  }

  func testLanesDrainRoundRobinNotSingleStreamFifo() {
    var lane0: UInt16?, lane1: UInt16?
    for port: UInt16 in 6000..<6100 {
      switch udpLane(port) {
      case 0 where lane0 == nil: lane0 = port
      case 1 where lane1 == nil: lane1 = port
      default: break
      }
      if lane0 != nil && lane1 != nil { break }
    }
    guard let p0 = lane0, let p1 = lane1 else { return XCTFail("no two-lane ports") }
    var ingress = RssIngress(key: key, queueCount: 2)!
    // Lane 1 arrives first, but lane 0 is first in the initial round-robin
    // cycle: input processing is multi-lane, not one global FIFO stream.
    XCTAssertTrue(ingress.enqueue(udpFrame(sourcePort: p1, payload: [0x11]), arrivalQueue: 1))
    XCTAssertTrue(ingress.enqueue(udpFrame(sourcePort: p0, payload: [0x10]), arrivalQueue: 0))
    XCTAssertEqual(ingress.dequeue()?.bytes.last, 0x10)
    XCTAssertEqual(ingress.dequeue()?.bytes.last, 0x11)
  }

  func testSameFlowKeepsFifoEvenWhenArrivalQueueChanges() {
    var ingress = RssIngress(key: key, queueCount: 2)!
    let first = wire(70, [1], flags: 24, ack: 1001, window: 64)
    let second = wire(71, [2], flags: 24, ack: 1001, window: 64)
    XCTAssertTrue(ingress.enqueue(first, arrivalQueue: 0))
    XCTAssertTrue(ingress.enqueue(second, arrivalQueue: 1))
    XCTAssertEqual(ingress.dequeue()?.bytes.last, 1)
    XCTAssertEqual(ingress.dequeue()?.bytes.last, 2)
    XCTAssertNil(ingress.dequeue())
  }

  func testRejectsInvalidShape() {
    XCTAssertNil(RssIngress(key: key, queueCount: 0))
    XCTAssertNil(RssIngress(key: key, queueCount: 3))
    XCTAssertNil(RssIngress(queueCount: 2))
    var ingress = RssIngress(key: key, queueCount: 2)!
    XCTAssertFalse(ingress.enqueue([1, 2, 3], arrivalQueue: 2))
    // Short malformed packets with a transport-version nibble classify as
    // unproven rather than indexing past their header.
    XCTAssertTrue(ingress.enqueue([0x45, 0, 0], arrivalQueue: 1))
    XCTAssertEqual(ingress.dequeue()?.steeringQueue, 1)
    XCTAssertTrue(ingress.enqueue([0x60, 0, 0], arrivalQueue: 1))
    XCTAssertEqual(ingress.dequeue()?.steeringQueue, 1)
  }
}
