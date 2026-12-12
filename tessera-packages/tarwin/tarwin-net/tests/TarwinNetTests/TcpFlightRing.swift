import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// A stream's flights over storage the test owns, against a plain model:
/// an array of flights, each with its bytes, answered by reading all of it.
final class TcpFlightRingTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  private func withRing(flights: Int, bytes: Int, _ body: (TcpFlightRing) -> Void) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TcpFlightRing.storageWords(flights: flights)!)
    words.initialize(repeating: 0xdead_beef)
    let room = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    room.initializeMemory(as: UInt8.self, repeating: 0xee)
    defer {
      words.deallocate()
      room.deallocate()
    }
    body(TcpFlightRing(formatting: words, bytes: room, flights: flights)!)
  }

  private func append(_ ring: TcpFlightRing, _ flight: TcpFlight, _ bytes: [UInt8] = []) -> Bool {
    bytes.withUnsafeBytes { ring.append(flight, payload: PacketBytes($0)) }
  }

  private func payload(_ ring: TcpFlightRing, _ index: Int, from: Int = 0, _ n: Int) -> [UInt8]? {
    guard let held = ring.payload(index, from: from, n) else { return nil }
    var out = [UInt8](repeating: 0, count: n)
    out.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      XCTAssertTrue(writer.append(held.first) && writer.append(held.second))
    }
    return out
  }

  /// The bytes of source `source` at `offset`: any byte is a function of
  /// where it came from.
  private static func sourceByte(_ source: UInt64, _ offset: Int) -> UInt8 {
    UInt8(truncatingIfNeeded: Int(source) &* 37 &+ offset &* 11 &+ 5)
  }

  private struct Entry {
    var flight: TcpFlight
    var bytes: [UInt8]
  }

  private static func delta(_ a: UInt32, _ b: UInt32) -> Int { Int(Int32(bitPattern: a &- b)) }

  /// Everything the ring answers, against `model`.
  private func check(_ ring: TcpFlightRing, _ model: [Entry], _ note: String) {
    XCTAssertEqual(ring.count, model.count, note)
    XCTAssertEqual(ring.isEmpty, model.isEmpty, note)
    XCTAssertEqual(ring.first, model.first?.flight, note)
    XCTAssertEqual(ring.last, model.last?.flight, note)
    XCTAssertNil(ring.flight(model.count), note)
    XCTAssertNil(ring.flight(-1), note)
    var outstanding = 0
    var payloadBytes = 0
    var owned = 0
    var lost = 0
    for (index, entry) in model.enumerated() {
      XCTAssertEqual(ring.flight(index), entry.flight, "\(note) flight \(index)")
      if entry.flight.reference == nil {
        XCTAssertEqual(payload(ring, index, entry.bytes.count), entry.bytes, "\(note) \(index)")
        XCTAssertNil(ring.payload(index, entry.bytes.count + 1), note)
        if entry.bytes.count > 2 {
          XCTAssertEqual(
            payload(ring, index, from: 1, entry.bytes.count - 2),
            Array(entry.bytes[1..<entry.bytes.count - 1]), note)
        }
      } else {
        XCTAssertNil(ring.payload(index, 0), note)
      }
      if !entry.flight.sacked && !entry.flight.lost { outstanding += entry.flight.length }
      payloadBytes += entry.flight.payloadBytes
      owned += entry.bytes.count
      if entry.flight.lost { lost += 1 }
    }
    XCTAssertEqual(ring.outstanding, outstanding, note)
    XCTAssertEqual(ring.payloadBytes, payloadBytes, note)
    XCTAssertEqual(ring.ownedBytes, owned, note)
    XCTAssertEqual(ring.lostCount, lost, note)
    XCTAssertEqual(ring.firstLost(), model.firstIndex { $0.flight.lost }, note)
  }

  /// Generator with a fixed seed: the same run every time.
  private struct Random {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 24
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
  }

  /// Flights appended, acknowledged whole and in part, selectively
  /// acknowledged, lost by time, sent again, adopted and moved to other
  /// storage answer what a plain array of them answers.
  func testRandomOperationsAgreeWithAPlainModel() {
    for seed in 1...6 {
      var random = Random(state: UInt64(seed) &* 0x9e37_79b9_7f4a_7c15)
      let capacity = 4 + random.below(60)
      let byteCapacity = 64 + random.below(4096)
      withRing(flights: capacity, bytes: byteCapacity) { first in
        var ring = first
        var spare: (UnsafeMutableBufferPointer<UInt64>, UnsafeMutableRawBufferPointer)?
        defer {
          spare?.0.deallocate()
          spare?.1.deallocate()
        }
        var model: [Entry] = []
        // Near the top of sequence space, so the numbers wrap.
        var next: UInt32 = 0xffff_f000 &+ UInt32(seed * 977)
        var clock: UInt64 = 1000
        var source: UInt64 = 1
        for step in 0..<6000 {
          let note = "seed \(seed) step \(step)"
          clock += UInt64(random.below(3))
          switch random.below(16) {
          case 0...4:
            var flight = TcpFlight(
              sequence: next, flags: random.below(8) == 0 ? 0x11 : 0x18, deadline: clock + 500,
              first: clock, lastSent: clock, stamp: random.below(2) == 0 ? nil : UInt32(clock))
            flight.deliveredAtFirst = random.next()
            flight.appLimited = random.below(2) == 0
            var bytes: [UInt8] = []
            let n = random.below(120)
            if random.below(3) == 0, n > 0 {
              flight.reference = TcpReference(source: source, offset: random.below(900), count: n)
              if random.below(3) == 0 { source += 1 }
            } else {
              bytes = (0..<n).map { _ in UInt8(truncatingIfNeeded: random.next()) }
            }
            let fits =
              model.count < capacity
              && bytes.count <= byteCapacity - model.reduce(0) { $0 + $1.bytes.count }
            XCTAssertEqual(append(ring, flight, bytes), fits, note)
            if fits {
              flight.ownedBytes = bytes.count
              model.append(Entry(flight: flight, bytes: bytes))
              next = flight.end
            }
          case 5, 6:
            XCTAssertEqual(ring.removeFirst(), !model.isEmpty, note)
            if !model.isEmpty { model.removeFirst() }
          case 7:
            guard var head = model.first else {
              XCTAssertFalse(ring.trimFirst(0), note)
              break
            }
            XCTAssertFalse(ring.trimFirst(head.flight.payloadBytes + 1), note)
            let n = random.below(head.flight.payloadBytes + 1)
            XCTAssertTrue(ring.trimFirst(n), note)
            if let range = head.flight.reference {
              head.flight.reference =
                range.count == n
                ? nil : TcpReference(source: range.source, offset: range.offset + n, count: range.count - n)
            } else {
              head.bytes.removeFirst(n)
              head.flight.ownedBytes -= n
            }
            head.flight.sequence &+= UInt32(n)
            XCTAssertTrue(ring.replace(0, with: head.flight), note)
            model[0] = head
          case 8, 9:
            // A selective acknowledgment somewhere in or around the flights.
            guard let base = model.first?.flight.sequence else { break }
            let span = Int(next &- base)
            let left = base &+ UInt32(truncatingIfNeeded: random.below(span + 40) - 20)
            let right = left &+ UInt32(truncatingIfNeeded: random.below(300) - 10)
            var expected: [TcpFlight] = []
            for index in model.indices {
              let f = model[index].flight
              if Self.delta(f.sequence, right) < 0, Self.delta(f.end, left) > 0, !f.sacked {
                expected.append(f)
                model[index].flight.sacked = true
              }
            }
            var seen: [TcpFlight] = []
            ring.acknowledgeSelectively(left: left, right: right) { seen.append($0) }
            XCTAssertEqual(seen, expected, note)
          case 10, 11:
            // Loss by time, against reading every flight.
            guard !model.isEmpty else { break }
            let pick = model[random.below(model.count)].flight
            let advanced = pick.lastSent
            let deliveredEnd = pick.end
            let window = UInt64(random.below(6))
            var expected = 0
            for index in model.indices {
              let f = model[index].flight
              if f.sacked || f.lost { continue }
              let before =
                f.lastSent < advanced
                || (f.lastSent == advanced && Self.delta(f.end, deliveredEnd) < 0)
              guard before, clock >= f.lastSent, clock - f.lastSent > window else { continue }
              model[index].flight.lost = true
              expected += f.length
            }
            XCTAssertEqual(
              ring.markLost(
                sentBefore: advanced, deliveredEnd: deliveredEnd, now: clock, window: window),
              expected, note)
          case 12:
            // Send the lost ones again, oldest first.
            var from = 0
            var limit = 1 + random.below(4)
            while limit > 0, let index = ring.firstLost(from: from) {
              XCTAssertEqual(
                index, model.indices.first { $0 >= from && model[$0].flight.lost }, note)
              model[index].flight.lost = false
              model[index].flight.lastSent = clock
              model[index].flight.deadline = clock + 900
              model[index].flight.retries += 1
              XCTAssertTrue(ring.replace(index, with: model[index].flight), note)
              from = index + 1
              limit -= 1
            }
          case 13:
            // Any other rewrite of one flight.
            guard !model.isEmpty else {
              XCTAssertFalse(
                ring.replace(
                  0, with: TcpFlight(sequence: 0, flags: 0, deadline: 0, first: 0, lastSent: 0, stamp: nil)),
                note)
              break
            }
            let index = random.below(model.count)
            var f = model[index].flight
            switch random.below(6) {
            case 0: f.probed.toggle()
            case 1: f.lost.toggle()
            case 2:
              f.lastSent = clock
              f.stamp = UInt32(truncatingIfNeeded: random.next())
            case 3: f.fastOpenContinuation.toggle()
            case 4: f.deadline = clock + UInt64(random.below(99))
            default: f.sacked = true
            }
            XCTAssertTrue(ring.replace(index, with: f), note)
            model[index].flight = f
          case 14:
            // A sender withdraws a source; now and then it cannot be read.
            let wanted = UInt64(1 + random.below(Int(source)))
            let total = model.reduce(0) { $0 + ($1.flight.reference?.source == wanted ? $1.flight.reference!.count : 0) }
            let owned = model.reduce(0) { $0 + $1.bytes.count }
            let failing = random.below(4) == 0
            var reads = 0
            let adopted = ring.adopt(wanted) { offset, room in
              reads += 1
              if failing, reads == 2 { return false }
              for index in 0..<room.count { room[index] = Self.sourceByte(wanted, offset + index) }
              return true
            }
            let expected = total <= byteCapacity - owned && !(failing && reads >= 2)
            XCTAssertEqual(adopted, expected, note)
            if adopted {
              for index in model.indices {
                guard let range = model[index].flight.reference, range.source == wanted else { continue }
                model[index].bytes = (0..<range.count).map { Self.sourceByte(wanted, range.offset + $0) }
                model[index].flight.reference = nil
                model[index].flight.ownedBytes = range.count
              }
            }
          default:
            // Move to other storage of the same size.
            let words = UnsafeMutableBufferPointer<UInt64>.allocate(
              capacity: TcpFlightRing.storageWords(flights: capacity)!)
            words.initialize(repeating: 0x1234)
            let room = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCapacity, alignment: 8)
            let other = TcpFlightRing(formatting: words, bytes: room, flights: capacity)!
            XCTAssertTrue(ring.move(into: other), note)
            XCTAssertTrue(ring.isEmpty, note)
            XCTAssertEqual(ring.outstanding, 0, note)
            spare?.0.deallocate()
            spare?.1.deallocate()
            spare = (words, room)
            ring = TcpFlightRing(attaching: words, bytes: room)!
          }
          if step % 7 == 0 || step > 5990 { check(ring, model, note) }
          if step % 97 == 0, let pick = model.randomElement()?.flight {
            XCTAssertEqual(
              ring.index(ofSequence: pick.sequence),
              model.firstIndex { $0.flight.sequence == pick.sequence }, note)
            XCTAssertNil(ring.index(ofSequence: next &+ 1), note)
          }
        }
        check(ring, model, "seed \(seed) end")
        ring.removeAll()
        check(ring, [], "seed \(seed) emptied")
      }
    }
  }

  /// A flight is refused whole: no record, no room for its bytes, or both
  /// bytes and a range.
  func testAppendRefusesWhatDoesNotFit() {
    withRing(flights: 2, bytes: 8) { ring in
      var flight = TcpFlight(sequence: 100, flags: 0x18, deadline: 9, first: 1, lastSent: 1, stamp: 7)
      XCTAssertFalse(append(ring, flight, [UInt8](repeating: 1, count: 9)))
      XCTAssertTrue(ring.isEmpty)
      XCTAssertTrue(append(ring, flight, [1, 2, 3, 4, 5]))
      flight.sequence = 105
      XCTAssertFalse(append(ring, flight, [6, 7, 8, 9]))
      flight.reference = TcpReference(source: 3, offset: 0, count: 4)
      XCTAssertFalse(append(ring, flight, [6]))
      XCTAssertTrue(append(ring, flight))
      flight.sequence = 109
      flight.reference = nil
      XCTAssertFalse(append(ring, flight))
      XCTAssertEqual(ring.count, 2)
      XCTAssertEqual(ring.outstanding, 9)
      XCTAssertEqual(payload(ring, 0, 5), [1, 2, 3, 4, 5])
    }
  }

  /// Storage that was not formatted, or whose header names more than the
  /// storage holds, is not taken for a ring.
  func testAttachingChecksTheHeader() {
    let needed = TcpFlightRing.storageWords(flights: 4)!
    XCTAssertNil(TcpFlightRing.storageWords(flights: 0))
    XCTAssertNil(TcpFlightRing.storageWords(flights: TcpFlightRing.flightBound + 1))
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0)
    let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 8)
    defer {
      words.deallocate()
      room.deallocate()
    }
    XCTAssertNil(TcpFlightRing(attaching: words, bytes: room))
    XCTAssertNil(
      TcpFlightRing(
        formatting: UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1]), bytes: room,
        flights: 4))
    XCTAssertNotNil(TcpFlightRing(formatting: words, bytes: room, flights: 4))
    XCTAssertNotNil(TcpFlightRing(attaching: words, bytes: room))
    XCTAssertNil(
      TcpFlightRing(attaching: words, bytes: UnsafeMutableRawBufferPointer(rebasing: room[0..<16])))
    XCTAssertNil(
      TcpFlightRing(
        attaching: UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1]), bytes: room))
    words[3] = 5
    XCTAssertNil(TcpFlightRing(attaching: words, bytes: room))
  }

  /// Time for one round of the per-acknowledgment work with `held` flights
  /// outstanding: the oldest flight leaves, a new one is sent, a selective
  /// acknowledgment marks one flight, loss by time is decided, and the
  /// outstanding sequence space is read.
  private func roundCost(held: Int) -> Double {
    var cost = 0.0
    withRing(flights: held + 8, bytes: (held + 8) * 64) { ring in
      let bytes = [UInt8](repeating: 0x5a, count: 64)
      var next: UInt32 = 1
      var clock: UInt64 = 1
      func send() {
        let flight = TcpFlight(
          sequence: next, flags: 0x18, deadline: clock + 1000, first: clock, lastSent: clock,
          stamp: nil)
        XCTAssertTrue(append(ring, flight, bytes))
        next &+= 64
        clock += 1
      }
      for _ in 0..<held { send() }
      let rounds = 20_000
      var sink = 0
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard let head = ring.first else { return XCTFail("no flight") }
        XCTAssertTrue(ring.removeFirst())
        send()
        // The flight after the new head is selectively acknowledged; the
        // head, sent before it, is then lost by time and sent again.
        let covered = head.sequence &+ 128
        var delivered: TcpFlight?
        ring.acknowledgeSelectively(left: covered, right: covered &+ 64) { delivered = $0 }
        if let delivered {
          sink += ring.markLost(
            sentBefore: delivered.lastSent, deliveredEnd: delivered.end, now: clock + 50, window: 2)
        }
        while let index = ring.firstLost(), var flight = ring.flight(index) {
          flight.lost = false
          flight.lastSent = clock
          XCTAssertTrue(ring.replace(index, with: flight))
        }
        sink += ring.outstanding + (ring.index(ofSequence: next &- 64) ?? 0)
        // The selectively acknowledged flight and its neighbour leave, so
        // the next round meets fresh flights.
        XCTAssertTrue(ring.removeFirst() && ring.removeFirst())
        send()
        send()
      }
      cost = Double(Self.nanoseconds() - start) / Double(rounds)
      XCTAssertGreaterThan(sink, 0)
      XCTAssertEqual(ring.count, held)
    }
    return cost
  }

  /// An acknowledgment costs the same whether a stream has 64 flights
  /// outstanding or 32,768.
  func testAcknowledgmentCostDoesNotGrowWithFlights() {
    _ = roundCost(held: 64)
    let small = (0..<3).map { _ in roundCost(held: 64) }.min()!
    let large = (0..<3).map { _ in roundCost(held: 32_768) }.min()!
    print("TcpFlightRing round: \(small) ns with 64 flights, \(large) ns with 32768")
    XCTAssertLessThan(large, small * 4 + 400)
  }
}
