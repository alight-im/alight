import TarwinNetIPv6
import TarwinDevice
import TarwinIPC
@testable import TarwinNet
import TarwinNetWire
import XCTest

/// The link in the interface's transmit and receive paths: a datagram
/// leaves the fair queue through one station's link, crosses a device that
/// inserts and removes the VLAN tag, completes on the other station's
/// receive ring and reaches its endpoint.
final class EthernetLinkPathTests: XCTestCase {
  private let macA: [UInt8] = [2, 0, 0, 0, 0, 1], macB: [UInt8] = [2, 0, 0, 0, 0, 2]
  private let a4: [UInt8] = [10, 0, 0, 2], b4: [UInt8] = [10, 0, 0, 1]

  private func link(_ mac: [UInt8], _ address: [UInt8], offload: Bool) -> EthernetLink {
    let link = EthernetLink(mac: mac, vlan: 7, vlanOffload: offload)!
    XCTAssertTrue(link.attach(NdRuntime(interface: NeighborInterface(mac: mac, address: address)!)!))
    XCTAssertTrue(link.addOnLink(prefix: [10, 0, 0, 0], length: 24))
    return link
  }

  private func datagram(_ payload: [UInt8], to destination: [UInt8]) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: a4, destination: destination, sourcePort: 6000,
      destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let encoded) = udpOutput(route, payload) else {
      XCTFail("no datagram")
      return []
    }
    return encoded
  }

  func testDatagramCrossesQueueLinkDeviceAndReceiveRing() {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      var producer = mapping.endpoint(completion: false, producer: true),
      var consumer = mapping.endpoint(completion: false, producer: false)
    else { return XCTFail("no ring") }
    let a = link(macA, a4, offload: false), b = link(macB, b4, offload: true)
    let bridge = NetTxBridge(slots: 8, slotBytes: 2048, queuePackets: 8, queueFlows: 4) { _ in
      100
    }!
    let driver = NetRxDriver(queueCount: 1, slotsPerQueue: 4, frameBytes: 2048) {
      UInt64($0 + 1) * 4096
    }!
    let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
    _ = worker.createEndpoint(koid: 50)
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        50, process: 7, local: b4, port: 5000, packets: 4, bytes: 8192, entitlements: 1 << 1))
    XCTAssertEqual(driver.fill(queue: 0, ring: &producer), 4)

    var fromA: [LinkFrame] = [], fromB: [LinkFrame] = []
    var unreachable: [UInt64] = []
    /// The test wire owns arrays, exactly as a ring copies a synchronous
    /// view into its own descriptor memory before the emit call returns.
    func copied(_ view: EthernetTransmitView) -> LinkFrame {
      LinkFrame(
        bytes: Array(view.bytes.base), offloads: view.offloads,
        segmentSize: view.segmentSize, vlanTag: view.vlanTag)
    }
    /// B's device: takes a posted buffer, removes the tag from the frame
    /// on the wire, reports it, and completes the buffer.
    func receiveAtB(_ wire: [UInt8], at now: UInt64) -> NetRxDriver.Completion {
      var request = RingRecord()
      guard case .transferred = consumer.pop(into: &request), let posted = NetFrame(record: request)
      else {
        XCTFail("no posted buffer")
        return .rejected
      }
      var bytes = wire
      let tag = UInt16(bytes[14]) << 8 | UInt16(bytes[15])
      bytes.removeSubrange(12..<16)
      let offset = Int(posted.iova / 4096 - 1) * 2048
      bytes.withUnsafeBytes { src in
        UnsafeMutableRawBufferPointer(rebasing: driver.pool[offset..<offset + bytes.count])
          .copyMemory(from: src)
      }
      let done = NetFrameDone(
        direction: .receive, queue: 0, id: posted.id, epoch: posted.epoch,
        bytes: UInt32(bytes.count), offloads: netFrameOffloadVlan, vlanTag: tag)!.record()
      return driver.complete(
        queue: 0, record: done, worker: worker, link: b, at: now,
        emitView: { view in
          fromB.append(copied(view))
          return true
        },
        sync: { _ in true }, ring: &producer)
    }
    /// What B's tag-inserting device transmits for a request.
    func wireFromB(_ frame: LinkFrame) -> [UInt8] {
      var bytes = frame.bytes
      bytes.insert(
        contentsOf: [0x81, 0, UInt8(frame.vlanTag >> 8), UInt8(frame.vlanTag & 0xff)], at: 12)
      return bytes
    }

    // Two flows: one to the peer, one to an address nobody holds.
    XCTAssertTrue(
      bridge.publish(
        NetEgress(
          connection: 0, bytes: datagram([1, 2, 3], to: [10, 0, 0, 77]), notBefore: 0, flow: 9,
          background: false)))
    XCTAssertTrue(
      bridge.publish(
        NetEgress(
          connection: 0, bytes: datagram([7, 7, 7], to: b4), notBefore: 0, flow: 5,
          background: false)))
    // Both leave the queue although neither next hop is known yet: the
    // silent neighbor does not hold the other flow back.
    XCTAssertEqual(
      bridge.drainViews(
        at: 0, congested: false, link: a,
        emitView: { view in
          fromA.append(copied(view))
          return true
        }), 2)
    XCTAssertEqual(a.held, 2)

    var now: UInt64 = 1
    while !fromA.isEmpty || !fromB.isEmpty {
      if !fromA.isEmpty {
        let frame = fromA.removeFirst()
        XCTAssertNotEqual(receiveAtB(frame.bytes, at: now), .rejected)
      }
      if !fromB.isEmpty {
        let wire = wireFromB(fromB.removeFirst())
        wire.withPacketBytes {
          _ = a.inputViews($0, at: now, emitView: { view in
            fromA.append(copied(view))
            return true
          })
        }
      }
      now += 1
    }
    worker.runPass(at: now)
    var received: [[UInt8]] = []
    while let message = worker.readMailboxMessage(50) { received.append(message.bytes) }
    XCTAssertEqual(received, [[7, 7, 7]])
    XCTAssertEqual(a.held, 1)

    // The unanswered next hop is given up on and reported.
    var rounds = 0
    while a.held > 0, let next = a.serviceViews(at: now, emitView: { _ in true }), rounds < 64 {
      now = max(next, now + 1)
      rounds += 1
    }
    XCTAssertEqual(a.takeUnreachable(), [[10, 0, 0, 77]])
    // Its error is an ordinary packet for the sending station's worker.
    let sender = NetWorker(capacity: 8, interface: 2, epoch: 1, entropy: { (78, nil) })
    let errors = a.takeErrors()
    XCTAssertEqual(errors.count, 1)
    for error in errors { XCTAssertTrue(sender.deliver(error)) }
    sender.runPass(at: now)

    // With no route at all the queue reports the flow and moves on.
    XCTAssertTrue(
      bridge.publish(
        NetEgress(
          connection: 0, bytes: datagram([1], to: [192, 0, 2, 1]), notBefore: 0, flow: 11,
          background: false)))
    XCTAssertEqual(
      bridge.drainViews(
        at: now, congested: false, link: a, unreachable: { flow, _ in unreachable.append(flow) },
        emitView: { _ in true }), 1)
    XCTAssertEqual(unreachable, [11])

    // A full ring leaves the packet queued, and it goes out once there is room.
    XCTAssertTrue(
      bridge.publish(
        NetEgress(
          connection: 0, bytes: datagram([4], to: b4), notBefore: 0, flow: 5, background: false)))
    XCTAssertEqual(
      bridge.drainViews(at: now, congested: false, link: a, emitView: { _ in false }), 0)
    XCTAssertEqual(
      bridge.drainViews(
        at: now, congested: false, link: a,
        emitView: { view in
          fromA.append(copied(view))
          return true
        }), 1)
    XCTAssertEqual(receiveAtB(fromA.removeFirst().bytes, at: now), .delivered(bytes: 14 + 29))
  }
}
