import TarwinNetIPv6
import XCTest

@testable import TarwinNet
import TarwinNetWire

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class EthernetLinkTests: XCTestCase {
  private let macA: [UInt8] = [2, 0, 0, 0, 0, 1]
  private let macB: [UInt8] = [2, 0, 0, 0, 0, 2]
  private let a4: [UInt8] = [10, 0, 0, 1]
  private let b4: [UInt8] = [10, 0, 0, 2]
  private let a6: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
  private let b6: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]

  private func link(
    mac: [UInt8], v4: [UInt8]?, v6: [UInt8]? = nil, vlan: UInt16? = nil, offload: Bool = false,
    heldPerHop: Int = 3
  ) -> EthernetLink {
    let link = EthernetLink(
      mac: mac, vlan: vlan, priority: vlan == nil ? 0 : 5, vlanOffload: offload,
      heldPerHop: heldPerHop)!
    if let v4 {
      XCTAssertTrue(
        link.attach(NdRuntime(interface: NeighborInterface(mac: mac, address: v4)!)!))
      XCTAssertTrue(link.addOnLink(prefix: [10, 0, 0, 0], length: 24))
    }
    if let v6 {
      XCTAssertTrue(
        link.attach(NdRuntime(interface: NeighborInterface(mac: mac, address: v6)!)!))
    }
    return link
  }

  /// A minimal IPv4 packet: the link only reads the fixed header.
  private func packet4(from source: [UInt8], to destination: [UInt8], payload: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8])
    -> [UInt8]
  {
    let total = 20 + payload.count
    return [0x45, 0, UInt8(total >> 8), UInt8(total & 0xff), 0, 0, 0, 0, 64, 17, 0, 0] + source
      + destination + payload
  }
  private func packet6(from source: [UInt8], to destination: [UInt8], payload: [UInt8] = [9, 8])
    -> [UInt8]
  {
    [0x60, 0, 0, 0, 0, UInt8(payload.count), 17, 64] + source + destination + payload
  }

  /// Two links joined by a wire: whatever one emits the other receives,
  /// until both are quiet. Returns the IP packets each side handed up.
  private final class Wire {
    var toB: [LinkFrame] = [], toA: [LinkFrame] = []
    var upA: [[UInt8]] = [], upB: [[UInt8]] = []
    var seen: [LinkFrame] = []
    func settle(_ a: EthernetLink, _ b: EthernetLink, at now: UInt64) {
      while !toA.isEmpty || !toB.isEmpty {
        if !toB.isEmpty {
          let frame = toB.removeFirst()
          seen.append(frame)
          if case .packet(let packet) = b.input(
            frame.bytes, offloads: frame.offloads & 16, vlanTag: frame.vlanTag, at: now,
            emit: { self.toA.append($0); return true })
          {
            upB.append(packet)
          }
        }
        if !toA.isEmpty {
          let frame = toA.removeFirst()
          seen.append(frame)
          if case .packet(let packet) = a.input(
            frame.bytes, offloads: frame.offloads & 16, vlanTag: frame.vlanTag, at: now,
            emit: { self.toB.append($0); return true })
          {
            upA.append(packet)
          }
        }
      }
    }
  }

  func testPacketWaitsForArpThenArrivesAtThePeer() {
    let a = link(mac: macA, v4: a4), b = link(mac: macB, v4: b4)
    let wire = Wire()
    let sent = packet4(from: a4, to: b4)
    XCTAssertEqual(a.output(sent, at: 0) { wire.toB.append($0); return true }, .queued)
    XCTAssertEqual(a.held, 1)
    wire.settle(a, b, at: 1)
    XCTAssertEqual(wire.upB, [sent])
    XCTAssertEqual(a.held, 0)
    // The address is known now: the next packet goes straight out.
    let second = packet4(from: a4, to: b4, payload: [7])
    XCTAssertEqual(a.output(second, at: 2) { wire.toB.append($0); return true }, .sent)
    wire.settle(a, b, at: 3)
    XCTAssertEqual(wire.upB, [sent, second])
  }

  func testIpv6NeighborDiscoveryCarriesPacketsBothWays() {
    let a = link(mac: macA, v4: nil, v6: a6), b = link(mac: macB, v4: nil, v6: b6)
    let wire = Wire()
    let out = packet6(from: a6, to: b6)
    XCTAssertEqual(a.output(out, at: 0) { wire.toB.append($0); return true }, .queued)
    wire.settle(a, b, at: 1)
    XCTAssertEqual(wire.upB, [out])
    let back = packet6(from: b6, to: a6, payload: [4, 4, 4])
    XCTAssertEqual(b.output(back, at: 2) { wire.toA.append($0); return true }, .queued)
    wire.settle(a, b, at: 3)
    XCTAssertEqual(wire.upA, [back])
  }

  func testHeldPacketsLeaveInOrderAndTheOldestGivesWay() {
    let a = link(mac: macA, v4: a4, heldPerHop: 2), b = link(mac: macB, v4: b4)
    let wire = Wire()
    let packets = (0..<3).map { packet4(from: a4, to: b4, payload: [UInt8($0)]) }
    for packet in packets {
      XCTAssertEqual(a.output(packet, at: 0) { wire.toB.append($0); return true }, .queued)
    }
    XCTAssertEqual(a.held, 2)
    wire.settle(a, b, at: 1)
    XCTAssertEqual(wire.upB, Array(packets[1...]))
  }

  func testUnansweredNextHopIsReportedAndItsPacketsDropped() {
    let a = link(mac: macA, v4: a4)
    var probes = 0
    XCTAssertEqual(
      a.output(packet4(from: a4, to: b4), at: 0) { _ in probes += 1; return true }, .queued)
    var now: UInt64 = 0
    var rounds = 0
    while let next = a.service(at: now, emit: { _ in probes += 1; return true }), rounds < 64 {
      XCTAssertGreaterThan(next, now)
      now = next
      rounds += 1
      if a.held == 0 { break }
    }
    XCTAssertEqual(a.held, 0)
    XCTAssertEqual(a.takeUnreachable(), [b4])
    XCTAssertEqual(a.takeUnreachable(), [])
    // The sender hears what a router would have told it: an unreachable
    // quoting the packet it sent.
    let errors = a.takeErrors()
    XCTAssertEqual(errors.count, 1)
    let parsed = icmpError(Array(errors[0][20...]), v6: false)?.error
    XCTAssertEqual(parsed?.kind, .hostUnreachable)
    XCTAssertEqual(parsed?.originalSource, a4)
    XCTAssertEqual(parsed?.originalDestination, b4)
    XCTAssertEqual(Array(errors[0][16..<20]), a4)
    XCTAssertEqual(a.takeErrors(), [])
    XCTAssertGreaterThan(probes, 1)
  }

  func testOffLinkGoesThroughTheGatewayAndNoGatewayIsNoRoute() {
    let a = link(mac: macA, v4: a4), b = link(mac: macB, v4: b4)
    let wire = Wire()
    let remote = packet4(from: a4, to: [192, 0, 2, 9])
    XCTAssertEqual(
      a.output(remote, at: 0) { wire.toB.append($0); return true }, .unreachable(.noRoute))
    XCTAssertEqual(
      a.takeErrors().first.flatMap { icmpError(Array($0[20...]), v6: false)?.error.kind },
      .networkUnreachable)
    XCTAssertTrue(a.setGateway(family: .v4, b4))
    XCTAssertEqual(a.output(remote, at: 0) { wire.toB.append($0); return true }, .queued)
    wire.settle(a, b, at: 1)
    // The gateway's station receives the packet still addressed to the
    // remote host.
    XCTAssertEqual(wire.upB, [remote])
  }

  func testGroupAndBroadcastDestinationsNeedNoResolution() {
    let a = link(mac: macA, v4: a4, v6: a6)
    var frames: [LinkFrame] = []
    let emit: (LinkFrame) -> Bool = { frames.append($0); return true }
    XCTAssertEqual(a.output(packet4(from: a4, to: [224, 129, 2, 3]), at: 0, emit: emit), .sent)
    XCTAssertEqual(a.output(packet4(from: a4, to: [10, 0, 0, 255]), at: 0, emit: emit), .sent)
    XCTAssertEqual(a.output(packet4(from: a4, to: [255, 255, 255, 255]), at: 0, emit: emit), .sent)
    var group = [UInt8](repeating: 0, count: 16)
    group[0] = 0xff
    group[1] = 2
    group[12...15] = [1, 2, 3, 4]
    XCTAssertEqual(a.output(packet6(from: a6, to: group), at: 0, emit: emit), .sent)
    XCTAssertEqual(frames.map { Array($0.bytes[0..<6]) }, [
      [1, 0, 0x5e, 1, 2, 3], [255, 255, 255, 255, 255, 255], [255, 255, 255, 255, 255, 255],
      [0x33, 0x33, 1, 2, 3, 4],
    ])
    // A peer link takes each of them without being the addressee.
    let b = link(mac: macB, v4: b4, v6: b6)
    for frame in frames {
      guard case .packet = b.input(frame.bytes, at: 1, emit: { _ in true }) else {
        return XCTFail("group frame refused")
      }
    }
  }

  func testFramesForOtherStationsAndPaddingAreHandled() {
    let a = link(mac: macA, v4: a4), b = link(mac: macB, v4: b4)
    let wire = Wire()
    let sent = packet4(from: a4, to: b4)
    _ = a.output(sent, at: 0) { wire.toB.append($0); return true }
    wire.settle(a, b, at: 1)
    let data = wire.seen.last { $0.bytes[12] == 8 && $0.bytes[13] == 0 }!
    // Padded to the Ethernet minimum, the packet comes out at its own length.
    let padded = data.bytes + [UInt8](repeating: 0, count: 60 - data.bytes.count)
    XCTAssertEqual(b.input(padded, at: 2) { _ in true }, .packet(sent))
    // Cut short of what the IP header claims.
    XCTAssertEqual(
      b.input(Array(data.bytes.dropLast()), at: 2) { _ in true }, .dropped(.malformed))
    // Another station's unicast frame.
    var other = data.bytes
    other[5] = 9
    XCTAssertEqual(b.input(other, at: 2) { _ in true }, .dropped(.notForUs))
    // Destination filtering still comes first when another station's
    // frame is too short for the tag its bytes announce.
    var otherTagged = Array(other.prefix(14))
    otherTagged[12] = 0x81
    otherTagged[13] = 0
    XCTAssertEqual(b.input(otherTagged, at: 2) { _ in true }, .dropped(.notForUs))
    XCTAssertEqual(b.input([1, 2, 3], at: 2) { _ in true }, .dropped(.malformed))
  }

  /// The packet-view ingress form exposes exactly the packet the array
  /// compatibility form copies: Ethernet framing and padding are already
  /// gone, while the bytes remain synchronous input memory.
  func testPacketViewInputTrimsEthernetPaddingWhereItLies() {
    let b = link(mac: macB, v4: b4)
    let sent = packet4(from: a4, to: b4)
    var frame = macB + macA + [8, 0] + sent
    frame += [UInt8](repeating: 0, count: 60 - frame.count)
    let accepted = frame.withPacketBytes { raw in
      switch b.inputViews(raw, at: 1, emitView: { _ in true }) {
      case .packet(let packet): return Array(packet.base) == sent
      case .consumed, .dropped: return false
      }
    }
    XCTAssertTrue(accepted)
  }

  func testRingBackpressureKeepsHeldPacketsUntilTheRingHasRoom() {
    let a = link(mac: macA, v4: a4), b = link(mac: macB, v4: b4)
    let wire = Wire()
    let first = packet4(from: a4, to: b4, payload: [1])
    let second = packet4(from: a4, to: b4, payload: [2])
    _ = a.output(first, at: 0) { wire.toB.append($0); return true }
    // The peer answers, but our ring is full when the answer arrives.
    let request = wire.toB.removeFirst()
    var replies: [LinkFrame] = []
    _ = b.input(request.bytes, at: 1) { replies.append($0); return true }
    XCTAssertEqual(a.input(replies[0].bytes, at: 2) { _ in false }, .consumed)
    XCTAssertEqual(a.held, 1)
    // A later packet to the same next hop queues behind the held one.
    XCTAssertEqual(a.output(second, at: 3) { _ in false }, .queued)
    _ = a.service(at: 4) { wire.toB.append($0); return true }
    XCTAssertEqual(a.held, 0)
    wire.settle(a, b, at: 5)
    XCTAssertEqual(wire.upB, [first, second])
  }

  // MARK: VLAN

  func testTaggedLinksExchangePacketsWithTheTagInTheFrame() {
    let a = link(mac: macA, v4: a4, vlan: 100), b = link(mac: macB, v4: b4, vlan: 100)
    let wire = Wire()
    let sent = packet4(from: a4, to: b4)
    XCTAssertEqual(a.output(sent, at: 0) { wire.toB.append($0); return true }, .queued)
    wire.settle(a, b, at: 1)
    XCTAssertEqual(wire.upB, [sent])
    // Everything on the wire, resolution included, carried the tag.
    for frame in wire.seen {
      XCTAssertEqual(EthernetLink.vlanIdentifier(ofFrame: frame.bytes), 100)
      XCTAssertEqual(frame.offloads & netFrameOffloadVlan, 0)
    }
  }

  func testHardwareTaggingInteroperatesWithSoftwareTagging() {
    let a = link(mac: macA, v4: a4, vlan: 100, offload: true)
    let b = link(mac: macB, v4: b4, vlan: 100)
    var upB: [[UInt8]] = [], upA: [[UInt8]] = []
    var fromA: [LinkFrame] = [], fromB: [LinkFrame] = []
    /// What a tag-inserting device puts on the wire for a request.
    func device(_ frame: LinkFrame) -> [UInt8] {
      guard frame.offloads & netFrameOffloadVlan != 0 else { return frame.bytes }
      var bytes = frame.bytes
      bytes.insert(
        contentsOf: [0x81, 0, UInt8(frame.vlanTag >> 8), UInt8(frame.vlanTag & 0xff)], at: 12)
      return bytes
    }
    func run(at now: UInt64) {
      while !fromA.isEmpty || !fromB.isEmpty {
        if !fromA.isEmpty {
          let frame = fromA.removeFirst()
          // The request names the tag and leaves it out of the bytes.
          XCTAssertEqual(frame.offloads & netFrameOffloadVlan, netFrameOffloadVlan)
          XCTAssertEqual(EthernetLink.vlanIdentifier(ofFrame: frame.bytes), 0)
          XCTAssertNotNil(
            NetFrame(
              direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0x1000,
              bytes: UInt32(frame.bytes.count), offloads: frame.offloads,
              vlanTag: frame.vlanTag))
          if case .packet(let p) = b.input(device(frame), at: now, emit: { fromB.append($0); return true }) {
            upB.append(p)
          }
        }
        if !fromB.isEmpty {
          let frame = fromB.removeFirst()
          // A's device removes the tag and reports it.
          var bytes = frame.bytes
          let tag = UInt16(bytes[14]) << 8 | UInt16(bytes[15])
          bytes.removeSubrange(12..<16)
          if case .packet(let p) = a.input(
            bytes, offloads: netFrameOffloadVlan, vlanTag: tag, at: now,
            emit: { fromA.append($0); return true })
          {
            upA.append(p)
          }
        }
      }
    }
    let out = packet4(from: a4, to: b4)
    XCTAssertEqual(a.output(out, at: 0) { fromA.append($0); return true }, .queued)
    run(at: 1)
    XCTAssertEqual(upB, [out])
    let back = packet4(from: b4, to: a4, payload: [5])
    _ = b.output(back, at: 2) { fromB.append($0); return true }
    run(at: 3)
    XCTAssertEqual(upA, [back])
  }

  func testFramesOfAnotherVlanNeverReachTheWorker() {
    let tagged = link(mac: macA, v4: a4, vlan: 100)
    let other = link(mac: macB, v4: b4, vlan: 200)
    let plain = link(mac: macB, v4: b4)
    let offloading = link(mac: macB, v4: b4, vlan: 100, offload: true)
    var frames: [LinkFrame] = []
    XCTAssertEqual(
      tagged.output(packet4(from: a4, to: [224, 0, 0, 9]), at: 0) { frames.append($0); return true },
      .sent)
    let frame = frames[0].bytes
    XCTAssertEqual(other.input(frame, at: 1) { _ in true }, .dropped(.vlan))
    XCTAssertEqual(plain.input(frame, at: 1) { _ in true }, .dropped(.vlan))
    // Untagged traffic does not belong to a tagged link.
    var untagged = frame
    untagged.removeSubrange(12..<16)
    XCTAssertEqual(tagged.input(untagged, at: 1) { _ in true }, .dropped(.vlan))
    guard case .packet = plain.input(untagged, at: 1, emit: { _ in true }) else {
      return XCTFail("untagged frame refused by an untagged link")
    }
    // A priority tag (identifier zero) is untagged traffic with a priority.
    var priorityTagged = frame
    priorityTagged[14] = 0xa0
    priorityTagged[15] = 0
    guard case .packet = plain.input(priorityTagged, at: 1, emit: { _ in true }) else {
      return XCTFail("priority-tagged frame refused")
    }
    // A reported tag from hardware that never negotiated removal, and a
    // second tag behind a reported one, are outside the contract.
    XCTAssertEqual(
      plain.input(untagged, offloads: netFrameOffloadVlan, vlanTag: 0, at: 1) { _ in true },
      .dropped(.vlan))
    XCTAssertEqual(
      offloading.input(frame, offloads: netFrameOffloadVlan, vlanTag: 100, at: 1) { _ in true },
      .dropped(.vlan))
    guard case .packet = offloading.input(
      untagged, offloads: netFrameOffloadVlan, vlanTag: 5 << 13 | 100, at: 1, emit: { _ in true })
    else { return XCTFail("reported tag refused") }
  }

  func testRingEntriesCarryTheTagOnlyWithTheVlanBit() {
    let request = NetFrame(
      direction: .transmit, queue: 1, id: 7, epoch: 2, iova: 0x4000, bytes: 64,
      offloads: netFrameOffloadVlan, vlanTag: 0xa064)!
    XCTAssertEqual(NetFrame(record: request.record()), request)
    XCTAssertEqual(NetFrame(record: request.record())?.vlanTag, 0xa064)
    XCTAssertNil(
      NetFrame(
        direction: .transmit, queue: 1, id: 7, epoch: 2, iova: 0x4000, bytes: 64, vlanTag: 100))
    let done = NetFrameDone(
      direction: .receive, queue: 0, id: 3, epoch: 1, bytes: 60, offloads: netFrameOffloadVlan,
      vlanTag: 100)!
    XCTAssertEqual(NetFrameDone(record: done.record()), done)
    XCTAssertNil(NetFrameDone(direction: .receive, queue: 0, id: 3, epoch: 1, bytes: 60, vlanTag: 1))
    // A tag wider than sixteen bits is not a tag.
    var record = done.record()
    record.words[9] = 0x1_0064
    XCTAssertNil(NetFrameDone(record: record))
  }

  func testReferencedTransmitGetsItsHeaderOnceTheNextHopIsKnown() {
    let a = link(mac: macA, v4: a4, vlan: 100, offload: true), b = link(mac: macB, v4: b4, vlan: 100)
    let packet = packet4(from: a4, to: b4)
    var fromA: [LinkFrame] = []
    let first = packet.withUnsafeBytes {
      a.header(forPacket: $0, at: 0) { fromA.append($0); return true }
    }
    XCTAssertEqual(first, .waiting)
    XCTAssertEqual(a.held, 0)
    var probe = fromA[0].bytes
    probe.insert(contentsOf: [0x81, 0, 0, 100], at: 12)
    var replies: [LinkFrame] = []
    _ = b.input(probe, at: 1) { replies.append($0); return true }
    var reply = replies[0].bytes
    reply.removeSubrange(12..<16)
    _ = a.input(reply, offloads: netFrameOffloadVlan, vlanTag: 100, at: 2) { _ in true }
    let second = packet.withUnsafeBytes { a.header(forPacket: $0, at: 3) { _ in true } }
    XCTAssertEqual(
      second, .header(macB + macA + [8, 0], vlanTag: 5 << 13 | 100, hardwareTag: true))
  }

  // MARK: Scale

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Framing a packet for a resolved next hop, and unframing a received
  /// one, must not cost more as on-link prefixes are added.
  func testFramingCostDoesNotGrowWithOnLinkPrefixes() {
    func measure(prefixes: Int) -> UInt64 {
      let a = EthernetLink(mac: macA, prefixLimit: 4096)!
      let b = link(mac: macB, v4: b4)
      XCTAssertTrue(a.attach(NdRuntime(interface: NeighborInterface(mac: macA, address: a4)!)!))
      XCTAssertTrue(a.addOnLink(prefix: [10, 0, 0, 0], length: 24))
      for index in 0..<prefixes {
        XCTAssertTrue(
          a.addOnLink(prefix: [172, UInt8(16 + index / 256), UInt8(index % 256), 0], length: 24))
      }
      let wire = Wire()
      _ = a.output(packet4(from: a4, to: b4), at: 0) { wire.toB.append($0); return true }
      wire.settle(a, b, at: 1)
      let packet = packet4(from: a4, to: b4, payload: [UInt8](repeating: 7, count: 1000))
      var frame: [UInt8] = []
      var best = UInt64.max
      for _ in 0..<5 {
        let start = Self.nanoseconds()
        for _ in 0..<5_000 {
          _ = a.output(packet, at: 2) { frame = $0.bytes; return true }
          _ = b.input(frame, at: 2) { _ in true }
        }
        best = min(best, Self.nanoseconds() - start)
      }
      return best
    }
    let small = measure(prefixes: 1), large = measure(prefixes: 2000)
    print("EthernetLink frame+unframe: \(Double(large) / 5_000) ns with 2000 prefixes, "
      + "\(Double(small) / 5_000) ns with 1")
    XCTAssertLessThanOrEqual(large, small * 3)
  }
}
