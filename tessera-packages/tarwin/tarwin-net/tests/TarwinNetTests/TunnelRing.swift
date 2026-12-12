import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The handoff queue of a tunnel endpoint over storage the test owns.
final class TunnelRingTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  private func withRing(packets: Int, bytes: Int, limit: Int? = nil, _ body: (TunnelRing) -> Void) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TunnelRing.storageWords(packets: packets)!)
    words.initialize(repeating: 0xdead_beef)
    let room = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    room.initializeMemory(as: UInt8.self, repeating: 0xee)
    defer {
      words.deallocate()
      room.deallocate()
    }
    body(TunnelRing(formatting: words, bytes: room, packets: packets, byteLimit: limit ?? bytes)!)
  }

  private func facts(_ n: UInt64, background: Bool = false) -> TunnelPacketFacts {
    TunnelPacketFacts(
      connection: n, notBefore: n * 10, flow: n * 100, background: background,
      tcpSegmentSize: UInt32(n), packetMark: n * 1000)
  }

  private func enqueue(
    _ ring: TunnelRing, _ bytes: [UInt8], _ facts: TunnelPacketFacts, tcp: Bool = false,
    udp: Bool = false
  ) -> Bool {
    bytes.withUnsafeBytes {
      ring.enqueue(PacketBytes($0), facts: facts, finishTcpChecksum: tcp, finishUdpChecksum: udp)
    }
  }

  private func bytes(_ packet: HeldTunnelPacket) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: packet.length)
    out.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      XCTAssertTrue(packet.write(to: &writer))
    }
    return out
  }

  func testStorageIsRefusedWhenShortOrOutOfRange() {
    XCTAssertNil(TunnelRing.storageWords(packets: 0))
    XCTAssertNil(TunnelRing.storageWords(packets: TunnelRing.packetBound + 1))
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TunnelRing.storageWords(packets: 4)!)
    words.initialize(repeating: 0)
    let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    defer {
      words.deallocate()
      room.deallocate()
    }
    let short = UnsafeMutableBufferPointer(rebasing: words[0..<words.count - 1])
    XCTAssertNil(TunnelRing(formatting: short, bytes: room, packets: 4, byteLimit: 64))
    XCTAssertNil(TunnelRing(formatting: words, bytes: room, packets: 4, byteLimit: 0))
    XCTAssertNil(
      TunnelRing(formatting: words, bytes: room, packets: 4, byteLimit: 63),
      "the bytes are within the budget")
    XCTAssertNil(
      TunnelRing(formatting: words, bytes: room, packets: 4, byteLimit: TunnelRing.byteBound + 1))
    XCTAssertNil(TunnelRing(attaching: words, bytes: room), "unformatted words are not a queue")
    let ring = TunnelRing(formatting: words, bytes: room, packets: 4, byteLimit: 64)!
    XCTAssertTrue(enqueue(ring, [1, 2, 3], facts(1)))
    let other = UnsafeMutableRawBufferPointer(rebasing: room[0..<32])
    XCTAssertNil(TunnelRing(attaching: words, bytes: other), "other bytes than it was formatted in")
    let again = TunnelRing(attaching: words, bytes: room)!
    XCTAssertEqual(again.queuedPackets, 1)
    XCTAssertEqual(again.next.map(bytes), [1, 2, 3])
  }

  func testPacketsLeaveInOrderWithTheirFactsAcrossTheEndOfTheBytes() {
    withRing(packets: 4, bytes: 16) { ring in
      XCTAssertNil(ring.next)
      XCTAssertFalse(enqueue(ring, [], facts(1)), "an empty packet is no packet")
      var model: [(bytes: [UInt8], facts: TunnelPacketFacts)] = []
      var received = 0
      for round in 0..<200 {
        let length = 1 + (round * 7) % 9
        let packet = (0..<length).map { UInt8(truncatingIfNeeded: round &+ $0) }
        let fact = facts(UInt64(round), background: round % 3 == 0)
        let queued = model.reduce(0) { $0 + $1.bytes.count }
        let fits = model.count < 4 && length <= 16 - queued
        XCTAssertEqual(enqueue(ring, packet, fact), fits, "round \(round)")
        if fits {
          model.append((packet, fact))
          received += length
        }
        XCTAssertEqual(ring.queuedPackets, model.count)
        XCTAssertEqual(ring.queuedBytes, model.reduce(0) { $0 + $1.bytes.count })
        if round % 3 != 1, let oldest = ring.next {
          XCTAssertEqual(bytes(oldest), model[0].bytes, "round \(round)")
          XCTAssertEqual(oldest.facts, model[0].facts)
          if model.count > 1 {
            XCTAssertEqual(bytes(ring.packet(at: model.count - 1)), model[model.count - 1].bytes)
          }
          ring.removeFirst()
          model.removeFirst()
        }
      }
      XCTAssertEqual(ring.receivedBytes, UInt64(received))
      XCTAssertGreaterThan(received, 16 * 10, "the bytes were gone round many times")
    }
  }

  func testInjectedPacketsShareTheBudget() {
    withRing(packets: 3, bytes: 100) { ring in
      XCTAssertTrue(ring.writable)
      XCTAssertFalse(ring.reserveInjection(bytes: 0))
      XCTAssertFalse(ring.reserveInjection(bytes: 101))
      XCTAssertTrue(ring.reserveInjection(bytes: 60))
      XCTAssertFalse(
        enqueue(ring, [UInt8](repeating: 1, count: 41), facts(1)),
        "the bytes the stack has not taken are held against the queue")
      XCTAssertTrue(ring.admits(packets: 2, bytes: 40))
      XCTAssertFalse(ring.admits(packets: 3, bytes: 40))
      XCTAssertFalse(ring.admits(packets: 2, bytes: 41))
      XCTAssertTrue(enqueue(ring, [UInt8](repeating: 1, count: 30), facts(1)))
      XCTAssertTrue(ring.reserveInjection(bytes: 5))
      XCTAssertFalse(ring.reserveInjection(bytes: 1), "every packet slot is in use")
      XCTAssertFalse(ring.writable)
      XCTAssertEqual(ring.sentPackets, 2)
      XCTAssertEqual(ring.sentBytes, 65)

      // A packet the stack refused was never given back.
      ring.cancelInjection(bytes: 5)
      XCTAssertEqual(ring.sentPackets, 1)
      XCTAssertEqual(ring.sentBytes, 60)
      XCTAssertEqual(ring.injectedPacketsInFlight, 1)
      XCTAssertTrue(ring.writable)

      ring.completeInjection(bytes: 60)
      XCTAssertEqual(ring.injectedPacketsInFlight, 0)
      XCTAssertEqual(ring.injectedBytesInFlight, 0)
      XCTAssertEqual(ring.sentBytes, 60, "taking a packet does not uncount it")
      ring.completeInjection(bytes: 60)
      XCTAssertEqual(ring.injectedPacketsInFlight, 0, "nothing was in flight")
      XCTAssertTrue(enqueue(ring, [UInt8](repeating: 2, count: 70), facts(2)))
      XCTAssertEqual(ring.receivedPackets, 2)
    }
  }

  func testAnOffloadSeedIsFinishedInTheHeldBytesWhereverTheyLie() {
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [198, 51, 100, 2],
      sourcePort: 5000, destinationPort: 6000, hops: 64, mtu: 1500)
    let route6 = UdpRoute(
      family: .v6, source: [0x20, 0x01] + [UInt8](repeating: 0, count: 13) + [1],
      destination: [0x20, 0x01] + [UInt8](repeating: 0, count: 13) + [2],
      sourcePort: 5000, destinationPort: 6000, hops: 64, mtu: 1500)
    for route in [route, route6] {
      for size in [0, 1, 7, 8, 9, 33, 300] {
        let payload = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
        guard case .packet(let seeded) = udpOutput(route, payload, checksumOffload: true),
          case .packet(let whole) = udpOutput(route, payload, checksumOffload: false)
        else { return XCTFail("UDP output did not encode") }
        // Every position of the packet in the bytes, so the checksum field
        // lies before, across and after the end.
        let room = seeded.count + 3
        for lead in 0..<room {
          withRing(packets: 2, bytes: room) { ring in
            if lead > 0 {
              XCTAssertTrue(enqueue(ring, [UInt8](repeating: 0, count: lead), facts(1)))
            }
            if lead + seeded.count > room {
              XCTAssertFalse(enqueue(ring, seeded, facts(2), udp: true))
              guard lead > 0 else { return }
              // Free the front and hold one byte, so the packet goes round.
              ring.removeFirst()
              XCTAssertTrue(enqueue(ring, [9], facts(1)))
              ring.removeFirst()
            }
            XCTAssertTrue(enqueue(ring, seeded, facts(2), udp: true))
            let held = ring.packet(at: ring.queuedPackets - 1)
            XCTAssertEqual(bytes(held), whole, "lead \(lead) size \(size)")
          }
        }
        withRing(packets: 1, bytes: 400) { ring in
          XCTAssertTrue(enqueue(ring, seeded, facts(1), tcp: true))
          XCTAssertEqual(ring.next.map(bytes), seeded, "a UDP packet is not finished as TCP")
        }
      }
    }
  }

  func testBytesThatAreNotAWholeTransportStandAsTheyAre() {
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [198, 51, 100, 2],
      sourcePort: 5000, destinationPort: 6000, hops: 64, mtu: 1500)
    guard case .packet(let seeded) = udpOutput(route, [1, 2, 3, 4], checksumOffload: true)
    else { return XCTFail("UDP output did not encode") }
    var fragment = seeded
    fragment[6] = 0x20  // more fragments
    var noChecksum = seeded
    noChecksum[26] = 0
    noChecksum[27] = 0
    var longer = seeded
    longer[3] += 1  // total length past the bytes
    let truncated = Array(seeded[0..<24])
    for packet in [fragment, noChecksum, longer, truncated, [0x45], [UInt8](repeating: 0x70, count: 40)]
    {
      withRing(packets: 1, bytes: 64) { ring in
        XCTAssertTrue(enqueue(ring, packet, facts(1), tcp: true, udp: true))
        XCTAssertEqual(ring.next.map(bytes), packet)
      }
    }
  }

  func testMovingKeepsThePacketsAndTheAccount() {
    withRing(packets: 4, bytes: 16, limit: 64) { small in
      XCTAssertTrue(enqueue(small, [UInt8](repeating: 1, count: 10), facts(1)))
      small.removeFirst()
      XCTAssertTrue(enqueue(small, [1, 2, 3], facts(2, background: true)))
      XCTAssertTrue(enqueue(small, [UInt8](4...12), facts(3)))  // crosses the end
      XCTAssertTrue(small.reserveInjection(bytes: 20))
      XCTAssertFalse(
        enqueue(small, [UInt8](repeating: 0, count: 5), facts(4)),
        "the budget has room; the bytes do not")
      withRing(packets: 4, bytes: 8, limit: 64) { tooSmall in
        XCTAssertFalse(small.move(into: tooSmall))
      }
      withRing(packets: 4, bytes: 32, limit: 32) { otherBudget in
        XCTAssertFalse(small.move(into: otherBudget))
      }
      withRing(packets: 4, bytes: 64, limit: 64) { large in
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.queuedPackets, 0)
        XCTAssertEqual(small.injectedPacketsInFlight, 0)
        XCTAssertEqual(large.queuedPackets, 2)
        XCTAssertEqual(large.queuedBytes, 12)
        XCTAssertEqual(large.receivedPackets, 3)
        XCTAssertEqual(large.injectedBytesInFlight, 20)
        XCTAssertEqual(large.sentBytes, 20)
        XCTAssertTrue(enqueue(large, [UInt8](repeating: 0, count: 5), facts(4)))
        XCTAssertEqual(large.next.map(bytes), [1, 2, 3])
        XCTAssertEqual(large.next?.facts, facts(2, background: true))
        large.removeFirst()
        XCTAssertEqual(large.next.map(bytes), [UInt8](4...12))
        XCTAssertEqual(large.next?.facts, facts(3))
      }
    }
  }

  /// Holding and handing on a packet costs its bytes, whatever the queue
  /// holds.
  func testHandoffCostDoesNotGrowWithTheQueue() {
    let route = UdpRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [198, 51, 100, 2],
      sourcePort: 5000, destinationPort: 6000, hops: 64, mtu: 1500)
    guard
      case .packet(let seeded) = udpOutput(
        route, [UInt8](repeating: 0x5a, count: 1200), checksumOffload: true)
    else { return XCTFail("UDP output did not encode") }
    func measure(held: Int) -> Double {
      var result = 0.0
      withRing(packets: TunnelRing.packetBound, bytes: 2 << 20) { ring in
        for _ in 0..<held { XCTAssertTrue(enqueue(ring, seeded, facts(1), udp: true)) }
        var sink = [UInt8](repeating: 0, count: 2048)
        var best = UInt64.max
        for _ in 0..<12 {
          let start = Self.nanoseconds()
          for _ in 0..<1000 {
            guard enqueue(ring, seeded, facts(2), udp: true), let oldest = ring.next else {
              return XCTFail("the queue refused within its bounds")
            }
            sink.withUnsafeMutableBytes {
              var writer = PacketWriter($0)
              _ = oldest.write(to: &writer)
            }
            ring.removeFirst()
          }
          best = min(best, Self.nanoseconds() - start)
        }
        result = Double(best) / 1000
      }
      return result
    }
    let empty = measure(held: 0)
    let full = measure(held: TunnelRing.packetBound - 1)
    print("tunnel handoff ns/packet of 1228 bytes, queue empty", empty, "holding 1023", full)
    XCTAssertLessThan(full, empty * 6 + 2000)
  }
}
