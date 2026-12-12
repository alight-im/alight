import TarwinNetIPv6
import TarwinNetWire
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
    XCTAssertEqual(b.drain(at: 0, congested: false) { bytes, _, _, _, _ in
      out.append(Array(bytes))
      return true
    }, 1)
    XCTAssertEqual(out, [payload])
  }

  func testDepartureTimesGateEligibility() {
    let b = bridge()
    XCTAssertTrue(b.publish(egress([1], connection: 1, flow: 1, notBefore: 500)))
    XCTAssertEqual(b.drain(at: 499, congested: false) { _, _, _, _, _ in true }, 0)
    XCTAssertEqual(b.drain(at: 500, congested: false) { _, _, _, _, _ in true }, 1)
  }

  func testPerFlowFairnessAlternatesFlows() {
    let b = bridge()
    for i in 0..<3 {
      XCTAssertTrue(b.publish(egress([UInt8(i)], connection: 1, flow: 1)))
      XCTAssertTrue(b.publish(egress([UInt8(10 + i)], connection: 2, flow: 2)))
    }
    var order: [[UInt8]] = []
    XCTAssertEqual(b.drain(at: 0, congested: false) { bytes, _, _, _, _ in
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
    XCTAssertEqual(b.drain(at: 0, congested: true) { bytes, _, _, _, _ in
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
    XCTAssertEqual(b.drain(at: 0, congested: false) { _, _, _, _, _ in true }, 1)
    XCTAssertTrue(b.publish(egress([2], connection: 1, flow: 1)))
  }

  func testOversizedPacketRejectedWithoutEnqueue() {
    let b = bridge()
    XCTAssertFalse(b.publish(egress([UInt8](repeating: 0, count: 3000), connection: 1, flow: 1)))
    XCTAssertEqual(b.drain(at: 0, congested: false) { _, _, _, _, _ in true }, 0)
  }

  func testTransmitBackpressureLeavesPacketQueued() {
    let b = bridge()
    XCTAssertTrue(b.publish(egress([1], connection: 1, flow: 1)))
    // ring full: nothing is lost or stuck, the packet stays queued
    XCTAssertEqual(b.drain(at: 0, congested: false) { _, _, _, _, _ in false }, 0)
    var out: [[UInt8]] = []
    XCTAssertEqual(b.drain(at: 0, congested: false) { bytes, _, _, _, _ in
      out.append(Array(bytes))
      return true
    }, 1)
    XCTAssertEqual(out, [[1]])
  }

  func testTcpSegmentationFairnessChargesExpandedWireHeaders() {
    let b = NetTxBridge(slots: 4, slotBytes: 4096, queuePackets: 8, queueFlows: 4) { _ in 100 }!
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let superframe = path.encode(
      100, 700, 0x18, 60_000, [], [UInt8](repeating: 1, count: 1461),
      segmentedChecksumSeed: true)
    // The stored frame is 1501 bytes; hardware emits 1541 bytes because the
    // first full segment and the one-byte tail each carry IP/TCP headers.
    // A 1520-byte competitor must therefore win fair-queue ordering even
    // though it is larger than the stored representation.
    XCTAssertTrue(
      b.publish(
        NetEgress(
          connection: 1, bytes: superframe, notBefore: 0, flow: 1, background: false,
          tcpSegmentSize: 1460),
        offloads: 2, segmentSize: 1460))
    XCTAssertTrue(
      b.publish(
        NetEgress(
          connection: 2, bytes: [UInt8](repeating: 2, count: 1520), notBefore: 0, flow: 2,
          background: false)))
    var order: [UInt64] = []
    XCTAssertEqual(
      b.drain(at: 0, congested: false) { _, flow, _, _, _ in
        order.append(flow)
        return true
      }, 2)
    XCTAssertEqual(order, [2, 1])
  }

  func testUnattributedConnectionRejected() {
    let b = NetTxBridge(slots: 4, slotBytes: 2048, queuePackets: 8, queueFlows: 4) { _ in 0 }!
    XCTAssertFalse(b.publish(egress([1], connection: 1, flow: 1)))
  }

  func testCopyDrainSuppliesTheExactOffloadMetadata() {
    let b = bridge()
    XCTAssertTrue(
      b.publish(
        egress([1, 2, 3], connection: 1, flow: 1), offloads: netFrameOffloadVlan | 2,
        segmentSize: 1460, vlanTag: 0x2065))
    var metadata: (offloads: UInt32, segmentSize: UInt32, vlanTag: UInt16)?
    XCTAssertEqual(
      b.drain(at: 0, congested: false) { _, _, offloads, segmentSize, vlanTag in
        metadata = (offloads, segmentSize, vlanTag)
        return true
      }, 1)
    XCTAssertEqual(metadata?.offloads, netFrameOffloadVlan | 2)
    XCTAssertEqual(metadata?.segmentSize, 1460)
    XCTAssertEqual(metadata?.vlanTag, 0x2065)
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
    let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: payload.count, alignment: 1)
    defer { pinned.deallocate() }
    payload.withUnsafeBytes { pinned.copyMemory(from: $0) }
    let referenced = UnsafeRawBufferPointer(pinned)
    var released: [(UInt64, TxDisposition)] = []
    XCTAssertTrue(b.publishReferenced(packet(flow: 1), pin: 42) { pin, d in
      released.append((pin, d))
    })
    // pool slots untouched: both still free for copy-mode publishes
    XCTAssertTrue(b.publish(NetEgress(connection: 1, bytes: [1], notBefore: 0, flow: 2, background: false)))
    XCTAssertTrue(b.publish(NetEgress(connection: 1, bytes: [2], notBefore: 0, flow: 3, background: false)))
    var out: [[UInt8]] = []
    var sawPinnedBytes = false
    let sent = b.drain(at: 0, congested: false, read: { pin in
      pin == 42 ? referenced : nil
    }) { bytes, _, _, _, _ in
      if bytes.count == payload.count && bytes.baseAddress == referenced.baseAddress {
        sawPinnedBytes = true
      }
      out.append(Array(bytes))
      return true
    }
    XCTAssertEqual(sent, 3)
    XCTAssertTrue(out.contains(payload))
    XCTAssertTrue(sawPinnedBytes)
    // completion reported the pin back to its owner
    XCTAssertEqual(released.count, 1)
    XCTAssertEqual(released[0].0, 42)
  }

  func testReferencedWithoutReaderStaysQueued() {
    let b = bridge()
    XCTAssertTrue(b.publishReferenced(packet(flow: 1), pin: 42) { _, _ in })
    var released = 0
    // no reader: nothing dispatches, nothing is lost
    XCTAssertEqual(b.drain(at: 0, congested: false) { _, _, _, _, _ in true }, 0)
    // with a reader the same packet transmits
    let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: 100, alignment: 1)
    defer { pinned.deallocate() }
    for i in pinned.indices { pinned[i] = 9 }
    XCTAssertEqual(
      b.drain(
        at: 0, congested: false,
        read: { _ in UnsafeRawBufferPointer(pinned) }
      ) { _, _, _, _, _ in true }, 1)
    _ = released
  }

  func testZeroPinRejected() {
    let b = bridge()
    XCTAssertFalse(b.publishReferenced(packet(flow: 1), pin: 0) { _, _ in })
  }

  func testCallerPinDoesNotAliasPoolToken() {
    for referencedFirst in [false, true] {
      let b = bridge()
      let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: 100, alignment: 1)
      defer { pinned.deallocate() }
      for i in pinned.indices { pinned[i] = 0x5a }
      var released: [UInt64] = []
      let reference = {
        b.publishReferenced(self.packet(flow: 1), pin: 1) { pin, _ in released.append(pin) }
      }
      let copy = {
        b.publish(NetEgress(connection: 1, bytes: [7], notBefore: 0, flow: 2, background: false))
      }
      if referencedFirst {
        XCTAssertTrue(reference())
        XCTAssertTrue(copy())
      } else {
        XCTAssertTrue(copy())
        XCTAssertTrue(reference())
      }
      var received: [UInt64: [UInt8]] = [:]
      XCTAssertEqual(b.drain(at: 0, congested: false, read: { pin in
        pin == 1 ? UnsafeRawBufferPointer(pinned) : nil
      }) { bytes, flow, _, _, _ in
        received[flow] = Array(bytes)
        return true
      }, 2)
      XCTAssertEqual(received[1], [UInt8](repeating: 0x5a, count: 100))
      XCTAssertEqual(received[2], [7])
      XCTAssertEqual(released, [1])
    }
  }

  func testDuplicateCallerPinRejectedWithoutDisturbingOriginal() {
    let b = bridge()
    let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: 100, alignment: 1)
    defer { pinned.deallocate() }
    for i in pinned.indices { pinned[i] = 9 }
    var releases = 0
    XCTAssertTrue(b.publishReferenced(packet(flow: 1), pin: 42) { _, _ in releases += 1 })
    XCTAssertFalse(b.publishReferenced(packet(flow: 2), pin: 42) { _, _ in
      XCTFail("rejected pin must not be released")
    })
    XCTAssertEqual(b.drain(at: 0, congested: false, read: { _ in
      UnsafeRawBufferPointer(pinned)
    }) { _, flow, _, _, _ in
      XCTAssertEqual(flow, 1)
      return true
    }, 1)
    XCTAssertEqual(releases, 1)
    XCTAssertTrue(b.publishReferenced(packet(flow: 2), pin: 42) { _, _ in releases += 1 })
    XCTAssertEqual(b.drain(at: 0, congested: false, read: { _ in
      UnsafeRawBufferPointer(pinned)
    }) { _, _, _, _, _ in true }, 1)
    XCTAssertEqual(releases, 2)
  }

  func testDestroyReturnsOnlyOutstandingPins() {
    var releases: [UInt64] = []
    var removed: [UInt64] = []
    let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: 100, alignment: 1)
    defer { pinned.deallocate() }
    for i in pinned.indices { pinned[i] = 9 }
    do {
      let b = bridge()
      XCTAssertTrue(b.publishReferenced(packet(flow: 1), pin: 42) { pin, disposition in
        if case .transmitted = disposition { releases.append(pin) }
      })
      XCTAssertEqual(b.drain(at: 0, congested: false, read: { _ in
        UnsafeRawBufferPointer(pinned)
      }) { _, _, _, _, _ in true }, 1)
      XCTAssertTrue(b.publishReferenced(packet(flow: 1), pin: 43) { pin, disposition in
        if case .deviceRemoved = disposition { removed.append(pin) }
      })
      XCTAssertTrue(b.publish(NetEgress(
        connection: 1, bytes: [1], notBefore: 10, flow: 2, background: false)))
    }
    XCTAssertEqual(releases, [42])
    XCTAssertEqual(removed, [43])
  }

  func testReferencedObeysDepartureTimes() {
    let b = bridge()
    let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: 100, alignment: 1)
    defer { pinned.deallocate() }
    for i in pinned.indices { pinned[i] = 1 }
    let referenced = UnsafeRawBufferPointer(pinned)
    XCTAssertTrue(b.publishReferenced(packet(flow: 1, notBefore: 500), pin: 42) { _, _ in })
    XCTAssertEqual(b.drain(at: 499, congested: false, read: { _ in referenced }) { _, _, _, _, _ in true }, 0)
    XCTAssertEqual(b.drain(at: 500, congested: false, read: { _ in referenced }) { _, _, _, _, _ in true }, 1)
  }

  func testReferencedReaderLengthMismatchStaysQueued() {
    let b = bridge()
    let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: 99, alignment: 1)
    defer { pinned.deallocate() }
    for i in pinned.indices { pinned[i] = 1 }
    XCTAssertTrue(b.publishReferenced(packet(flow: 1), pin: 42) { _, _ in })
    XCTAssertEqual(
      b.drain(
        at: 0, congested: false,
        read: { _ in UnsafeRawBufferPointer(pinned) }
      ) { _, _, _, _, _ in true }, 0)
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

  func testReferencedPacketKeepsItsOffloadRequestThroughTheEthernetDrain() {
    let b = bridge()
    var packetBytes = [UInt8](repeating: 0, count: 20)
    packetBytes[0] = 0x45
    packetBytes[12..<16] = [10, 0, 0, 2]
    packetBytes[16..<20] = [224, 0, 0, 1]
    let pinned = UnsafeMutableRawBufferPointer.allocate(byteCount: packetBytes.count, alignment: 1)
    defer { pinned.deallocate() }
    packetBytes.withUnsafeBytes { pinned.copyMemory(from: $0) }
    let packet = TxPacket(
      process: 100, flow: 8, memory: 7, offset: 4096, bytes: UInt32(packetBytes.count),
      notBefore: 0, background: false, offloads: 2, segmentSize: 1460)
    XCTAssertTrue(b.publishReferenced(packet, pin: 42) { _, _ in })
    let link = EthernetLink(mac: [2, 0, 0, 0, 0, 1])!
    var emitted: [LinkFrame] = []
    XCTAssertEqual(
      b.drain(
        at: 0, congested: false, link: link,
        read: { pin in pin == 42 ? UnsafeRawBufferPointer(pinned) : nil },
        emit: { frame in
          emitted.append(frame)
          return true
        }), 1)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted[0].offloads, 2)
    XCTAssertEqual(emitted[0].segmentSize, 1460)
  }

  func testScatterPacketDrainsAsVectorsWithoutPayloadAccess() {
    let b = bridge()
    let packet = TxPacket(
      process: 100, flow: 9, memory: 7, offset: 4096, bytes: 4096,
      notBefore: 0, background: false, offloads: netFrameOffloadVlan | 2, segmentSize: 1200,
      scatterVectors: 2, vlanTag: 0xa064)
    var released: [(UInt64, TxDisposition)] = []
    XCTAssertTrue(b.publishReferenced(packet, pin: 42) { pin, disposition in
      released.append((pin, disposition))
    })
    let vectors = [
      NetDmaVector(address: 0x1000, bytes: 2048),
      NetDmaVector(address: 0x4000, bytes: 2048),
    ]
    var transmitted: [[NetDmaVector]] = []
    var flow: UInt64 = 0
    var metadata: (offloads: UInt32, segmentSize: UInt32, vlanTag: UInt16)?
    let sent = b.drainScatter(at: 0, congested: false, readVectors: { pin in
      pin == 42 ? vectors : nil
    }) { out, outFlow, offloads, segmentSize, vlanTag in
      transmitted.append(out)
      flow = outFlow
      metadata = (offloads, segmentSize, vlanTag)
      return true
    }
    XCTAssertEqual(sent, 1)
    XCTAssertEqual(transmitted, [vectors])
    XCTAssertEqual(flow, 9)
    XCTAssertEqual(metadata?.offloads, netFrameOffloadVlan | 2)
    XCTAssertEqual(metadata?.segmentSize, 1200)
    XCTAssertEqual(metadata?.vlanTag, 0xa064)
    XCTAssertEqual(released.count, 1)
  }

  /// The view drain lends exactly the vector memory its owner lends the
  /// bridge. No snapshot array appears in the transmit fast path.
  func testScatterVectorViewIsTheOwnersMemory() {
    let b = bridge()
    let packet = TxPacket(
      process: 100, flow: 9, memory: 7, offset: 4096, bytes: 4096,
      notBefore: 0, background: false, scatterVectors: 2)
    XCTAssertTrue(b.publishReferenced(packet, pin: 42) { _, _ in })
    let vectors = [
      NetDmaVector(address: 0x1000, bytes: 2048),
      NetDmaVector(address: 0x4000, bytes: 2048),
    ]
    var sameMemory = false
    var flow: UInt64 = 0
    let sent = vectors.withUnsafeBufferPointer { owner in
      b.drainScatterViews(
        at: 0, congested: false,
        withVectors: { pin, use in pin == 42 ? use(owner) : false },
        transmit: { view, outFlow, _, _, _ in
          sameMemory = view.baseAddress == owner.baseAddress && view.count == owner.count
          flow = outFlow
          return true
        })
    }
    XCTAssertEqual(sent, 1)
    XCTAssertTrue(sameMemory)
    XCTAssertEqual(flow, 9)
  }

  func testScatterVectorShapeMismatchStaysQueued() {
    let b = bridge()
    let packet = TxPacket(
      process: 100, flow: 9, memory: 7, offset: 4096, bytes: 4096,
      notBefore: 0, background: false, scatterVectors: 2)
    XCTAssertTrue(b.publishReferenced(packet, pin: 42) { _, _ in })
    let shortSum = [
      NetDmaVector(address: 0x1000, bytes: 2048),
      NetDmaVector(address: 0x4000, bytes: 2047),
    ]
    XCTAssertEqual(b.drainScatter(at: 0, congested: false, readVectors: { _ in shortSum }) { _, _, _, _, _ in
      XCTFail("invalid scatter shape must not transmit")
      return true
    }, 0)
    let wrongCount = [NetDmaVector(address: 0x1000, bytes: 4096)]
    XCTAssertEqual(b.drainScatter(at: 0, congested: false, readVectors: { _ in wrongCount }) { _, _, _, _, _ in
      XCTFail("invalid scatter shape must not transmit")
      return true
    }, 0)
    // The contiguous-byte drain must never reinterpret a scatter packet as
    // one payload range; it remains queued for the vector-list path.
    let contiguous = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 1)
    defer { contiguous.deallocate() }
    XCTAssertEqual(b.drain(at: 0, congested: false, read: { _ in
      UnsafeRawBufferPointer(contiguous)
    }) { _, _, _, _, _ in
      XCTFail("scatter packets must not drain as contiguous bytes")
      return true
    }, 0)
  }

  private func scatterLink(
    address: [UInt8] = [10, 0, 0, 1], mac: [UInt8] = [2, 0, 0, 0, 0, 1],
    vlanOffload: Bool = true
  ) -> EthernetLink {
    let link = EthernetLink(mac: mac, vlan: 100, priority: 5, vlanOffload: vlanOffload)!
    XCTAssertTrue(link.attach(NdRuntime(interface: NeighborInterface(mac: mac, address: address)!)!))
    XCTAssertTrue(link.addOnLink(prefix: [10, 0, 0, 0], length: 24))
    return link
  }

  private func ip4Header(source: [UInt8], destination: [UInt8], totalBytes: Int) -> [UInt8] {
    [0x45, 0, UInt8(totalBytes >> 8), UInt8(totalBytes & 0xff), 0, 0, 0, 0, 64, 17, 0, 0]
      + source + destination
  }

  /// A contiguous copy-mode packet reaches the ring as the link's
  /// synchronous wire-frame view: Ethernet header plus the packet, exact
  /// metadata, no array ownership handoff.
  func testLinkAwareDrainViewsOffersWireFrameSynchronously() {
    let b = bridge()
    let link = scatterLink()
    let packet = ip4Header(
      source: [10, 0, 0, 1], destination: [224, 129, 2, 3], totalBytes: 20)
    XCTAssertTrue(
      b.publish(NetEgress(
        connection: 1, bytes: packet, notBefore: 0, flow: 7, background: false)))
    var frame: [UInt8] = []
    var metadata: (offloads: UInt32, segmentSize: UInt32, vlanTag: UInt16)?
    XCTAssertEqual(
      b.drainViews(
        at: 0, congested: false, link: link,
        emitView: { view in
          frame = Array(view.bytes.base)
          metadata = (view.offloads, view.segmentSize, view.vlanTag)
          return true
        }), 1)
    guard frame.count >= 14 else { return XCTFail("no wire frame view") }
    XCTAssertEqual(frame.count, packet.count + 14)
    XCTAssertEqual(Array(frame[0..<6]), [1, 0, 0x5e, 1, 2, 3])
    XCTAssertEqual(Array(frame[12..<14]), [8, 0])
    XCTAssertEqual(Array(frame[14...]), packet)
    XCTAssertEqual(metadata?.offloads, netFrameOffloadVlan)
    XCTAssertEqual(metadata?.segmentSize, 0)
    XCTAssertEqual(metadata?.vlanTag, 0xa064)
  }

  /// Link-aware scatter emission can hand a ring the resolved header and
  /// the pin owner's vector list where they lie. The test copies each view
  /// only to assert it, exactly as a compatibility ring would.
  func testLinkAwareScatterViewUsesTheOwnersVectorMemory() {
    let b = bridge()
    let link = scatterLink()
    let packetBytes = ip4Header(
      source: [10, 0, 0, 1], destination: [224, 129, 2, 3], totalBytes: 30)
    let packetMemory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: packetBytes.count, alignment: 1)
    defer { packetMemory.deallocate() }
    packetBytes.withUnsafeBytes { packetMemory.copyMemory(from: $0) }
    let vectors = [NetDmaVector(address: 0x1000, bytes: 20), NetDmaVector(address: 0x2000, bytes: 10)]
    let tx = TxPacket(
      process: 1, flow: 7, memory: 9, offset: 0, bytes: 30, notBefore: 0,
      background: false, offloads: 2, segmentSize: 1460, scatterVectors: 2)
    XCTAssertTrue(b.publishReferenced(tx, pin: 88) { _, _ in })

    var header: [UInt8] = []
    var sameVectors = false
    var metadata: (flow: UInt64, offloads: UInt32, segmentSize: UInt32, vlanTag: UInt16)?
    let sent = vectors.withUnsafeBufferPointer { owner in
      b.drainScatterViews(
        at: 0, congested: false, link: link,
        withVectors: { pin, use in pin == 88 ? use(owner) : false },
        readPacket: { pin in pin == 88 ? UnsafeRawBufferPointer(packetMemory) : nil },
        emitFrameView: { _ in
          XCTFail("multicast needs no neighbor-resolution control frame")
          return true
        },
        emitScatterView: { view, flow in
          header = Array(view.header.base)
          sameVectors = view.vectors.baseAddress == owner.baseAddress
            && view.vectors.count == owner.count
          metadata = (flow, view.offloads, view.segmentSize, view.vlanTag)
          return true
        })
    }
    XCTAssertEqual(sent, 1)
    XCTAssertTrue(sameVectors)
    guard header.count >= 14 else { return XCTFail("scatter view carried no Ethernet header") }
    XCTAssertEqual(Array(header[0..<6]), [1, 0, 0x5e, 1, 2, 3])
    XCTAssertEqual(Array(header[12..<14]), [8, 0])
    XCTAssertEqual(metadata?.flow, 7)
    XCTAssertEqual(metadata?.offloads, 2 | netFrameOffloadVlan)
    XCTAssertEqual(metadata?.segmentSize, 1460)
    XCTAssertEqual(metadata?.vlanTag, 0xa064)
  }

  /// Resolution backpressure in the view path is queue backpressure: the
  /// control frame is offered as a synchronous view and the referenced
  /// packet remains owned by the fair queue rather than copied or dropped.
  func testLinkAwareScatterViewWaitsForResolution() {
    let b = bridge()
    let link = scatterLink()
    let packetBytes = ip4Header(
      source: [10, 0, 0, 1], destination: [10, 0, 0, 2], totalBytes: 30)
    let packetMemory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: packetBytes.count, alignment: 1)
    defer { packetMemory.deallocate() }
    packetBytes.withUnsafeBytes { packetMemory.copyMemory(from: $0) }
    let vectors = [NetDmaVector(address: 0x1000, bytes: 20), NetDmaVector(address: 0x2000, bytes: 10)]
    let tx = TxPacket(
      process: 1, flow: 7, memory: 9, offset: 0, bytes: 30, notBefore: 0,
      background: false, scatterVectors: 2)
    XCTAssertTrue(b.publishReferenced(tx, pin: 88) { _, _ in })

    var control: [UInt8] = []
    let sent = vectors.withUnsafeBufferPointer { owner in
      b.drainScatterViews(
        at: 0, congested: false, link: link,
        withVectors: { pin, use in pin == 88 ? use(owner) : false },
        readPacket: { pin in pin == 88 ? UnsafeRawBufferPointer(packetMemory) : nil },
        emitFrameView: { view in
          control = Array(view.bytes.base)
          return true
        },
        emitScatterView: { _, _ in
          XCTFail("an unresolved next hop must not transmit")
          return true
        })
    }
    XCTAssertEqual(sent, 0)
    XCTAssertFalse(control.isEmpty)
    // The packet is still queued: backpressure again leaves it untouched.
    let again = vectors.withUnsafeBufferPointer { owner in
      b.drainScatterViews(
        at: 0, congested: false, link: link,
        withVectors: { pin, use in pin == 88 ? use(owner) : false },
        readPacket: { pin in pin == 88 ? UnsafeRawBufferPointer(packetMemory) : nil },
        emitFrameView: { _ in true },
        emitScatterView: { _, _ in false })
    }
    XCTAssertEqual(again, 0)
  }

  func testLinkAwareScatterDrainComposesEthernetHeaderWithoutPayloadAccess() {
    let b = bridge()
    let link = scatterLink()
    let source = [UInt8]([10, 0, 0, 1])
    let destination = [UInt8]([224, 129, 2, 3])
    let packet = ip4Header(source: source, destination: destination, totalBytes: 30)
    let vectors = [NetDmaVector(address: 0x1000, bytes: 20), NetDmaVector(address: 0x2000, bytes: 10)]
    let tx = TxPacket(
      process: 1, flow: 7, memory: 9, offset: 0, bytes: 30, notBefore: 0,
      background: false, offloads: 2, segmentSize: 1460, scatterVectors: 2)
    XCTAssertTrue(b.publishReferenced(tx, pin: 88) { _, _ in })

    var emitted: (frame: LinkScatterFrame, flow: UInt64)?
    XCTAssertEqual(
      b.drainScatter(
        at: 0, congested: false, link: link,
        readVectors: { $0 == 88 ? vectors : nil },
        readPacket: { $0 == 88 ? packet : nil },
        emitFrame: { _ in
          XCTFail("multicast needs no neighbor-resolution control frame")
          return true
        },
        emitScatter: { frame, flow in
          emitted = (frame, flow)
          return true
        }), 1)
    guard let result = emitted else { return XCTFail("scatter frame was not emitted") }
    XCTAssertEqual(result.flow, 7)
    XCTAssertEqual(result.frame.vectors, vectors)
    XCTAssertEqual(Array(result.frame.header[0..<6]), [1, 0, 0x5e, 1, 2, 3])
    XCTAssertEqual(Array(result.frame.header[6..<12]), [2, 0, 0, 0, 0, 1])
    XCTAssertEqual(Array(result.frame.header[12..<14]), [0x08, 0x00])
    XCTAssertEqual(result.frame.header.count, 14)
    XCTAssertEqual(result.frame.offloads, 2 | netFrameOffloadVlan)
    XCTAssertEqual(result.frame.segmentSize, 1460)
    XCTAssertEqual(result.frame.vlanTag, 0xa064)
  }

  func testLinkAwareScatterDrainWaitsForResolutionThenUsesTheLearnedNeighbor() {
    let b = bridge()
    let a = scatterLink()
    let peerMac = [UInt8]([2, 0, 0, 0, 0, 2])
    let peer = scatterLink(address: [10, 0, 0, 2], mac: peerMac)
    let source = [UInt8]([10, 0, 0, 1])
    let destination = [UInt8]([10, 0, 0, 2])
    let packet = ip4Header(source: source, destination: destination, totalBytes: 30)
    let vectors = [NetDmaVector(address: 0x1000, bytes: 20), NetDmaVector(address: 0x2000, bytes: 10)]
    let tx = TxPacket(
      process: 1, flow: 7, memory: 9, offset: 0, bytes: 30, notBefore: 0,
      background: false, scatterVectors: 2)
    XCTAssertTrue(b.publishReferenced(tx, pin: 88) { _, _ in })

    var toPeer: [LinkFrame] = []
    XCTAssertEqual(
      b.drainScatter(
        at: 0, congested: false, link: a,
        readVectors: { $0 == 88 ? vectors : nil },
        readPacket: { $0 == 88 ? packet : nil },
        emitFrame: { frame in
          toPeer.append(frame)
          return true
        },
        emitScatter: { _, _ in
          XCTFail("an unresolved next hop must not transmit")
          return true
        }), 0)
    XCTAssertEqual(toPeer.count, 1)

    // Answer the resolution probe through the two links, then the same
    // referenced packet — still owned by the fair queue — composes.
    var replies: [LinkFrame] = []
    for frame in toPeer {
      _ = peer.input(frame.bytes, offloads: frame.offloads & netFrameOffloadVlan,
        vlanTag: frame.vlanTag, at: 1) { reply in
          replies.append(reply)
          return true
        }
    }
    XCTAssertEqual(replies.count, 1)
    for frame in replies {
      _ = a.input(frame.bytes, offloads: frame.offloads & netFrameOffloadVlan,
        vlanTag: frame.vlanTag, at: 1) { _ in true }
    }

    var emitted: LinkScatterFrame?
    XCTAssertEqual(
      b.drainScatter(
        at: 2, congested: false, link: a,
        readVectors: { $0 == 88 ? vectors : nil },
        readPacket: { $0 == 88 ? packet : nil },
        emitFrame: { _ in true },
        emitScatter: { frame, _ in
          emitted = frame
          return true
        }), 1)
    XCTAssertEqual(emitted?.vectors, vectors)
    XCTAssertEqual(Array(emitted?.header[0..<6] ?? []), peerMac)
  }

}

// MARK: - pump composition integration

final class NetTxBridgePumpTests: XCTestCase {
  /// COMPOSITION.md §2 remaining item: interface queue publication.
  /// NetPump egress publishes onto a NetTxBridge; the queue's fair
  /// scheduler drains wire frames honoring departure times. This is the
  /// exact closure shape the network worker installs.
  private func establishedPump(bridge: NetTxBridge) -> (NetPump, UInt64) {
    let pump = NetPump(capacity: 4)
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let conn = TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 3)!
    let id = pump.add(conn)!
    pump.withConnectionAccess(id) { c in
      _ = c.connect(at: 0) { frame in
        bridge.publish(NetEgress(
          connection: id, bytes: frame, notBefore: 0, flow: 1, background: false))
      }
    }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    _ = pump.input(syn, at: 1)
    return (pump, id)
  }

  func testPumpWriteDepartsThroughInterfaceQueue() {
    let b = NetTxBridge(slots: 8, slotBytes: 2048, queuePackets: 16, queueFlows: 8) {
      $0 == 0 ? 100 : $0
    }!
    let (pump, id) = establishedPump(bridge: b)
    _ = pump.write(id, [UInt8](repeating: 5, count: 20)[...], at: 2) { egress in
      b.publish(egress)
    }
    var wire: [[UInt8]] = []
    _ = b.drain(at: 3, congested: false) { bytes, _, _, _, _ in
      wire.append(Array(bytes))
      return true
    }
    // exactly one data segment; payload intact after the queue roundtrip
    let dataFrames = wire.compactMap { tcpSegment($0) }.filter { !$0.payload.isEmpty }
    XCTAssertEqual(dataFrames.count, 1)
    XCTAssertEqual(Array(dataFrames[0].payload), [UInt8](repeating: 5, count: 20))
  }

  func testBridgeFullAppliesBackpressureToPump() {
    // pool of one slot: second publish must fail rather than drop, and the
    // pump closure reports it — composition-level backpressure, §21.5.
    let b = NetTxBridge(slots: 1, slotBytes: 2048, queuePackets: 16, queueFlows: 8) {
      $0 == 0 ? 100 : $0
    }!
    let small = egressOne(id: 1)
    XCTAssertTrue(b.publish(small))
    XCTAssertFalse(b.publish(egressOne(id: 1)))
  }

  private func egressOne(id: UInt64) -> NetEgress {
    NetEgress(connection: id, bytes: [1, 2, 3], notBefore: 0, flow: 1, background: false)
  }
}
