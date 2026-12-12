import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The packets a datagram endpoint holds for its interface and the
/// fragments it is still adding to (NET-058), against the array forms they
/// replace: `udpOutput` for the packet bytes, an array of packets for the
/// order.
final class DatagramEgressRingTests: XCTestCase {
  private struct Rng {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 33
    }
    mutating func bytes(_ count: Int) -> [UInt8] {
      (0..<count).map { _ in UInt8(truncatingIfNeeded: next()) }
    }
  }

  private func withRing<R>(
    packets: Int, bytes: Int, _ body: (DatagramEgressRing) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0, count: DatagramEgressRing.storageWords(packets: packets)!)
    var room = [UInt8](repeating: 0, count: bytes)
    return words.withUnsafeMutableBufferPointer { storage in
      room.withUnsafeMutableBytes {
        body(DatagramEgressRing(formatting: storage, bytes: $0, packets: packets)!)
      }
    }
  }

  private func contents(_ held: HeldPacket) -> [UInt8] {
    var copy = [UInt8](repeating: 0, count: held.length)
    copy.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      XCTAssertTrue(held.write(to: &writer))
    }
    return copy
  }

  private func route(_ n: UInt64, mtu: UInt32 = 1500) -> UdpRoute {
    let v6 = n & 1 != 0
    var rng = Rng(state: n)
    return UdpRoute(
      family: v6 ? .v6 : .v4, source: rng.bytes(v6 ? 16 : 4), destination: rng.bytes(v6 ? 16 : 4),
      sourcePort: UInt16(truncatingIfNeeded: rng.next()),
      destinationPort: UInt16(truncatingIfNeeded: rng.next()) | 1,
      hops: UInt8(truncatingIfNeeded: rng.next()) | 1, mtu: mtu,
      dscp: UInt8(truncatingIfNeeded: rng.next()) & 63)
  }

  /// Hold a datagram whose payload arrives as `pieces`.
  private func hold(
    _ ring: DatagramEgressRing, _ route: UdpRoute, _ pieces: [[UInt8]], departure: UInt64 = 0,
    budget: Int = .max
  ) -> PacketWrite {
    guard let path = DatagramPath(route) else { return .invalid }
    let (outcome, reserved) = ring.reserve(
      path, payloadBytes: pieces.reduce(0) { $0 + $1.count }, budget: budget)
    guard var reservation = reserved else { return outcome }
    for piece in pieces {
      XCTAssertTrue(piece.withPacketBytes { ring.write($0, to: &reservation) })
    }
    XCTAssertTrue(ring.commit(reservation, departure: departure))
    return outcome
  }

  func testStorageShortOfTheSlotsIsRefused() {
    var words = [UInt64](
      repeating: 0, count: DatagramEgressRing.storageWords(packets: 4)! - 1)
    var room = [UInt8](repeating: 0, count: 64)
    words.withUnsafeMutableBufferPointer { storage in
      room.withUnsafeMutableBytes {
        XCTAssertNil(DatagramEgressRing(formatting: storage, bytes: $0, packets: 4))
      }
    }
    XCTAssertNil(DatagramEgressRing.storageWords(packets: 0))
  }

  /// Every packet comes back, in order, as the bytes `udpOutput` builds for
  /// the same route and payload, however the payload was cut into pieces
  /// (odd cuts exercise the checksum across pieces) and wherever the packet
  /// lies in the ring's bytes.
  func testPacketsAreUdpOutputsBytesInOrderAcrossWraps() {
    var rng = Rng(state: 58)
    withRing(packets: 5, bytes: 701) { ring in
      var model: [(route: UdpRoute, ip: [UInt8], departure: UInt64)] = []
      var wrapped = 0
      for step in 0..<20_000 {
        if rng.next() % 5 < 3 {
          let r = route(rng.next())
          let payload = rng.bytes(Int(rng.next() % 200))
          var pieces: [[UInt8]] = []
          var at = 0
          while at < payload.count {
            let cut = min(payload.count - at, Int(rng.next() % 9))
            pieces.append(Array(payload[at..<at + cut]))
            at += cut
          }
          guard case .packet(let ip) = udpOutput(r, payload) else { return XCTFail() }
          let fits = model.count < 5 && model.reduce(0) { $0 + $1.ip.count } + ip.count <= 701
          let outcome = hold(ring, r, pieces, departure: UInt64(step))
          XCTAssertEqual(outcome, fits ? .written : .noRoom)
          if fits { model.append((r, ip, UInt64(step))) }
        } else if !model.isEmpty {
          let expected = model.removeFirst()
          let held = ring.next!
          if held.second.count > 0 { wrapped += 1 }
          XCTAssertEqual(contents(held), expected.ip)
          XCTAssertEqual(held.route.udpRoute, expected.route)
          XCTAssertEqual(held.departure, expected.departure)
          ring.removeFirst()
        } else {
          XCTAssertNil(ring.next)
        }
        XCTAssertEqual(ring.count, model.count)
        XCTAssertEqual(ring.bytesQueued, model.reduce(0) { $0 + $1.ip.count })
        if step % 97 == 0 {
          for (i, expected) in model.enumerated() {
            XCTAssertEqual(contents(ring.packet(at: i)), expected.ip)
          }
        }
      }
      XCTAssertGreaterThan(wrapped, 100)
    }
  }

  /// What can never be sent is told apart from what cannot be held now, and
  /// a refusal changes nothing.
  func testRefusalsAgreeWithUdpOutputAndChangeNothing() {
    withRing(packets: 2, bytes: 4096) { ring in
      let small = route(2, mtu: 100)
      XCTAssertEqual(udpOutput(small, [UInt8](repeating: 1, count: 73)), .tooLarge)
      XCTAssertEqual(hold(ring, small, [[UInt8](repeating: 1, count: 73)]), .tooLarge)
      XCTAssertEqual(hold(ring, small, [[UInt8](repeating: 1, count: 72)]), .written)
      let unroutable = UdpRoute(
        family: .v4, source: [0, 0, 0, 0], destination: [0, 0, 0, 0], sourcePort: 1,
        destinationPort: 0, hops: 1, mtu: 1500)
      XCTAssertEqual(hold(ring, unroutable, [[1]]), .invalid)
      // The send budget is below the ring's bytes.
      XCTAssertEqual(hold(ring, route(3), [[1, 2, 3]], budget: 100 + 50), .noRoom)
      XCTAssertEqual(hold(ring, route(3), [[1, 2, 3]], budget: 100 + 51), .written)
      // No slot.
      XCTAssertEqual(hold(ring, route(4), [[1]]), .noRoom)
      XCTAssertEqual(ring.count, 2)
      XCTAssertEqual(ring.bytesQueued, 151)
    }
  }

  /// A reservation holds nothing until committed, cannot be committed short
  /// or overfilled, and is dead once the ring has changed under it.
  func testReservationsAreAllOrNothing() {
    withRing(packets: 4, bytes: 1024) { ring in
      let path = DatagramPath(route(6))!
      var a = ring.reserve(path, payloadBytes: 4, budget: .max).reservation!
      XCTAssertTrue([1, 2].withPacketBytes { ring.write($0, to: &a) })
      XCTAssertFalse(ring.commit(a, departure: 0))
      XCTAssertFalse([1, 2, 3].withPacketBytes { ring.write($0, to: &a) })
      XCTAssertEqual(ring.count, 0)
      // Another packet is held first: the older reservation is refused.
      XCTAssertEqual(hold(ring, route(8), [[9, 9]]), .written)
      XCTAssertFalse([3, 4].withPacketBytes { ring.write($0, to: &a) })
      XCTAssertFalse(ring.commit(a, departure: 0))
      XCTAssertEqual(ring.count, 1)
      guard case .packet(let ip) = udpOutput(route(8), [9, 9]) else { return XCTFail() }
      XCTAssertEqual(contents(ring.next!), ip)
    }
  }

  /// Publishing asks about the oldest packet's path, drops a refused one,
  /// keeps one the interface did not take, and removes one it took.
  func testPublishDropsKeepsOrRemovesTheOldest() {
    withRing(packets: 4, bytes: 1024) { ring in
      XCTAssertEqual(ring.publish(permit: { _ in true }, send: { _ in true }), .empty)
      for n in 0..<3 { XCTAssertEqual(hold(ring, route(UInt64(10 + n)), [[UInt8(n)]]), .written) }
      var asked: [UdpRoute] = []
      XCTAssertEqual(
        ring.publish(permit: { asked.append($0.udpRoute); return false }, send: { _ in true }),
        .denied)
      XCTAssertEqual(ring.publish(permit: { _ in true }, send: { _ in false }), .blocked)
      XCTAssertEqual(ring.count, 2)
      var sent: [[UInt8]] = []
      XCTAssertEqual(
        ring.publish(permit: { asked.append($0.udpRoute); return true }) {
          sent.append(self.contents($0))
          return true
        }, .published)
      XCTAssertEqual(asked, [route(10), route(11)])
      guard case .packet(let ip) = udpOutput(route(11), [1]) else { return XCTFail() }
      XCTAssertEqual(sent, [ip])
      XCTAssertEqual(ring.count, 1)
    }
  }

  /// Moving to other storage keeps every packet, in order, with its path.
  func testMoveKeepsEveryPacket() {
    var rng = Rng(state: 5)
    withRing(packets: 6, bytes: 600) { ring in
      // Advance so the held packets cross the end of the bytes.
      for _ in 0..<5 {
        XCTAssertEqual(hold(ring, route(1), [rng.bytes(60)]), .written)
      }
      for _ in 0..<4 { ring.removeFirst() }
      var model: [(UdpRoute, [UInt8])] = [(ring.next!.route.udpRoute, contents(ring.next!))]
      for n in 0..<3 {
        let r = route(UInt64(20 + n))
        let payload = rng.bytes(70)
        XCTAssertEqual(hold(ring, r, [payload], departure: UInt64(n)), .written)
        guard case .packet(let ip) = udpOutput(r, payload) else { return XCTFail() }
        model.append((r, ip))
      }
      withRing(packets: 3, bytes: 2000) { XCTAssertFalse(ring.move(into: $0)) }
      XCTAssertEqual(ring.count, 4)
      withRing(packets: 8, bytes: ring.bytesQueued) { other in
        XCTAssertTrue(ring.move(into: other))
        XCTAssertEqual(ring.count, 0)
        XCTAssertEqual(other.count, model.count)
        for (i, expected) in model.enumerated() {
          XCTAssertEqual(other.packet(at: i).route.udpRoute, expected.0)
          XCTAssertEqual(contents(other.packet(at: i)), expected.1)
        }
      }
    }
  }

  /// Fragments for one destination join into one payload; another
  /// destination, a datagram longer than UDP carries, and storage too short
  /// are told apart and change nothing.
  func testCorkJoinsFragmentsForOneDestination() {
    var cork = DatagramCork()
    var storage = [UInt8](repeating: 0, count: 16)
    let peer = NetAddress(v4: 0x0a00_0001)
    let other = NetAddress(v6High: 1, low: 2)
    func append(_ fragment: [UInt8], _ to: NetAddress, _ port: UInt16) -> DatagramCork.Append {
      storage.withUnsafeMutableBytes { room in
        fragment.withPacketBytes { cork.append($0, destination: to, port: port, in: room) }
      }
    }
    XCTAssertFalse(cork.isHeld)
    XCTAssertEqual(append([], peer, 7), .held)
    XCTAssertTrue(cork.isHeld)
    XCTAssertEqual(append([1, 2, 3], peer, 7), .held)
    XCTAssertEqual(append([4], other, 7), .mismatch)
    XCTAssertEqual(append([4], peer, 8), .mismatch)
    XCTAssertEqual(append([UInt8](repeating: 0, count: 14), peer, 7), .noRoom)
    XCTAssertEqual(append([4, 5], peer, 7), .held)
    XCTAssertEqual(
      cork.admits(1 << 16, destination: peer, port: 7, capacity: .max), .tooLong)
    storage.withUnsafeBytes { room in
      let held = cork.payload(in: room)!
      XCTAssertTrue([1, 2, 3, 4, 5].withPacketBytes { held.equals($0) })
    }
    cork.clear()
    XCTAssertFalse(cork.isHeld)
    XCTAssertEqual(append([9], other, 9), .held)
    XCTAssertEqual(cork.length, 1)
  }

  /// A multi-piece write is admitted as one datagram: the size, destination
  /// and fixed-memory decision happen before the first byte copies, so a
  /// refusal cannot leave a partial application message behind.
  func testCorkMultiPieceWriteIsAtomicAtAdmission() {
    var cork = DatagramCork()
    var storage = [UInt8](repeating: 0, count: 8)
    let peer = NetAddress(v4: 0x0a00_0002)
    let other = NetAddress(v4: 0x0a00_0003)
    var first: [UInt8] = [1, 2, 3]
    var second: [UInt8] = [4, 5]
    let written = storage.withUnsafeMutableBytes { room in
      first.withPacketBytes { a in
        second.withPacketBytes { b in
          cork.append(payloadBytes: 5, destination: peer, port: 9, in: room) { writer in
            _ = writer.append(a)
            _ = writer.append(b)
          }
        }
      }
    }
    XCTAssertEqual(written, .held)
    XCTAssertEqual(cork.length, 5)
    storage.withUnsafeBytes { room in
      let held = cork.payload(in: room)
      XCTAssertTrue([UInt8]([1, 2, 3, 4, 5]).withPacketBytes { held?.equals($0) == true })
    }

    var copied = false
    var rejected: [UInt8] = [6, 7, 8, 9]
    let outcome = storage.withUnsafeMutableBytes { room in
      rejected.withPacketBytes { bytes in
        cork.append(payloadBytes: 4, destination: peer, port: 9, in: room) { writer in
          copied = true
          _ = writer.append(bytes)
        }
      }
    }
    XCTAssertEqual(outcome, .noRoom)
    XCTAssertFalse(copied)
    XCTAssertEqual(cork.length, 5)

    let mismatch = storage.withUnsafeMutableBytes { room in
      cork.append(payloadBytes: 0, destination: other, port: 9, in: room) { _ in }
    }
    XCTAssertEqual(mismatch, .mismatch)
    XCTAssertEqual(cork.destination, peer)
    XCTAssertEqual(cork.length, 5)
  }

  /// A synchronous copy fault after admission writes no committed fragment:
  /// the destination and length remain unchanged, and the next successful
  /// fragment reuses the uncommitted storage from its first byte.
  func testCorkWriteFailureDoesNotCommitAPrefix() {
    var cork = DatagramCork()
    var storage = [UInt8](repeating: 0, count: 8)
    let peer = NetAddress(v4: 0x0a00_0004)
    let failed = storage.withUnsafeMutableBytes { room in
      cork.appendIfWritten(payloadBytes: 5, destination: peer, port: 10, in: room) { writer in
        XCTAssertTrue(
          writer.writeDirect(2) { target in
            target[0] = 0xaa
            target[1] = 0xbb
            return true
          })
        return false
      }
    }
    XCTAssertEqual(failed, .writeFailed)
    XCTAssertFalse(cork.isHeld)
    XCTAssertEqual(cork.length, 0)

    var replacement: [UInt8] = [1, 2, 3]
    let written = storage.withUnsafeMutableBytes { room in
      replacement.withPacketBytes { bytes in
        cork.appendIfWritten(payloadBytes: 3, destination: peer, port: 10, in: room) { writer in
          writer.append(bytes)
        }
      }
    }
    XCTAssertEqual(written, .held)
    XCTAssertEqual(cork.length, 3)
    storage.withUnsafeBytes { room in
      let held = cork.payload(in: room)
      XCTAssertTrue([UInt8]([1, 2, 3]).withPacketBytes { held?.equals($0) == true })
    }
  }

  /// Holding and releasing a packet costs the same in a ring of a few
  /// slots and in one of thousands, nearly full: nothing walks what is held.
  func testHoldingAPacketDoesNotCostMoreInAFullLargeRing() {
    let payload = [UInt8](repeating: 0xa5, count: 1200)
    let path = DatagramPath(route(1))!
    func cycle(packets: Int, held: Int) -> Double {
      withRing(packets: packets, bytes: (held + 2) * 1300) { ring in
        payload.withPacketBytes { view in
          func add(_ n: Int) {
            var reservation = ring.reserve(path, payloadBytes: view.count, budget: .max)
              .reservation!
            precondition(ring.write(view, to: &reservation))
            precondition(ring.commit(reservation, departure: UInt64(n)))
          }
          for n in 0..<held { add(n) }
          let rounds = 40_000
          var sum = 0
          let start = DispatchTime.now().uptimeNanoseconds
          for n in 0..<rounds {
            add(n)
            sum &+= ring.packet(at: 0).length
            ring.removeFirst()
          }
          let elapsed = DispatchTime.now().uptimeNanoseconds - start
          precondition(sum == rounds * (path.headerBytes + payload.count))
          return Double(elapsed) / Double(rounds)
        }
      }
    }
    _ = cycle(packets: 8, held: 4)
    let small = cycle(packets: 8, held: 4)
    let large = cycle(packets: 4096, held: 4000)
    print("egress ring: \(small) ns per hold and release with 4 held, \(large) ns with 4000 held")
    XCTAssertLessThan(large, small * 4 + 200)
  }
}
