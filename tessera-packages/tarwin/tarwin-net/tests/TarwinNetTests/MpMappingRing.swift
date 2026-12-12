import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// A subflow's bound mappings over storage the test owns, against a plain
/// model: an array of mappings answered by reading all of it.
final class MpMappingRingTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  private func withRing(mappings: Int, _ body: (MpMappingRing) -> Void) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: MpMappingRing.storageWords(mappings: mappings)!)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    defer { words.deallocate() }
    body(MpMappingRing(formatting: words, mappings: mappings)!)
  }

  private func delta(_ a: UInt32, _ b: UInt32) -> Int { Int(Int32(bitPattern: a &- b)) }

  private struct Generator {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
  }

  func testAMappingIsFoundByTheSequenceItStartsAt() {
    withRing(mappings: 4) { ring in
      let first = MpSubflowMapping(ssn: 1000, dsn: 77, length: 100, fin: false)
      let second = MpSubflowMapping(ssn: 1100, dsn: 177, length: 50, fin: false)
      XCTAssertTrue(ring.append(first))
      XCTAssertTrue(ring.append(second))
      XCTAssertEqual(ring.mapping(startingAt: 1000), first)
      XCTAssertEqual(ring.mapping(startingAt: 1100), second)
      XCTAssertNil(ring.mapping(startingAt: 1050))
      XCTAssertNil(ring.mapping(startingAt: 999))
      XCTAssertNil(ring.mapping(startingAt: 1150))
      XCTAssertEqual(ring.index(of: second), 1)
      var other = second
      other.dsn += 1
      XCTAssertNil(ring.index(of: other))
    }
  }

  func testASegmentInsideAMappingContinuesIt() {
    withRing(mappings: 4) { ring in
      XCTAssertTrue(ring.append(MpSubflowMapping(ssn: 1000, dsn: 1, length: 100, fin: false)))
      XCTAssertTrue(ring.append(MpSubflowMapping(ssn: 1100, dsn: 101, length: 50, fin: false)))
      XCTAssertFalse(ring.continuesMapping(at: 1000))
      XCTAssertTrue(ring.continuesMapping(at: 1001))
      XCTAssertTrue(ring.continuesMapping(at: 1099))
      XCTAssertFalse(ring.continuesMapping(at: 1100))
      XCTAssertTrue(ring.continuesMapping(at: 1149))
      XCTAssertFalse(ring.continuesMapping(at: 1150))
      XCTAssertFalse(ring.continuesMapping(at: 900))
    }
  }

  func testAcknowledgedMappingsLeaveOldestFirst() {
    withRing(mappings: 4) { ring in
      for i in 0..<4 {
        XCTAssertTrue(
          ring.append(
            MpSubflowMapping(
              ssn: 500 &+ UInt32(i) * 10, dsn: UInt64(i), length: 10, fin: false)))
      }
      var dropped: [UInt64] = []
      XCTAssertEqual(ring.removeAcknowledged(through: 519) { dropped.append($0) }, 1)
      XCTAssertEqual(ring.removeAcknowledged(through: 530) { dropped.append($0) }, 2)
      XCTAssertEqual(dropped, [0, 1, 2])
      XCTAssertEqual(ring.count, 1)
      XCTAssertNil(ring.mapping(startingAt: 520))
      XCTAssertEqual(ring.mapping(startingAt: 530)?.dsn, 3)
      // The room freed is used again.
      XCTAssertTrue(ring.append(MpSubflowMapping(ssn: 540, dsn: 4, length: 10, fin: false)))
      XCTAssertEqual(ring.mapping(startingAt: 540)?.dsn, 4)
    }
  }

  func testADataFinOnPayloadTakesNoSubflowSequenceAndAloneTakesOne() {
    withRing(mappings: 4) { ring in
      // Ten payload bytes and the DATA_FIN: ten subflow sequence numbers.
      XCTAssertTrue(ring.append(MpSubflowMapping(ssn: 100, dsn: 1, length: 11, fin: true)))
      var dropped = 0
      ring.removeAcknowledged(through: 109) { _ in dropped += 1 }
      XCTAssertEqual(dropped, 0)
      ring.removeAcknowledged(through: 110) { _ in dropped += 1 }
      XCTAssertEqual(dropped, 1)
      // A DATA_FIN alone rides the subflow FIN, which takes one.
      XCTAssertTrue(ring.append(MpSubflowMapping(ssn: 110, dsn: 12, length: 1, fin: true)))
      ring.removeAcknowledged(through: 110) { _ in dropped += 1 }
      XCTAssertEqual(dropped, 1)
      ring.removeAcknowledged(through: 111) { _ in dropped += 1 }
      XCTAssertEqual(dropped, 2)
      XCTAssertTrue(ring.isEmpty)
    }
  }

  func testAMappingIsRefusedWhenItOverlapsOrTheRingIsFull() {
    withRing(mappings: 2) { ring in
      XCTAssertTrue(ring.append(MpSubflowMapping(ssn: 100, dsn: 1, length: 10, fin: false)))
      XCTAssertFalse(ring.append(MpSubflowMapping(ssn: 105, dsn: 6, length: 10, fin: false)))
      XCTAssertFalse(ring.append(MpSubflowMapping(ssn: 90, dsn: 6, length: 5, fin: false)))
      XCTAssertFalse(
        ring.append(
          MpSubflowMapping(ssn: 110, dsn: 11, length: MpMappingRing.lengthLimit + 1, fin: false)))
      XCTAssertEqual(ring.count, 1)
      XCTAssertTrue(ring.append(MpSubflowMapping(ssn: 110, dsn: 11, length: 10, fin: false)))
      XCTAssertTrue(ring.isFull)
      XCTAssertFalse(ring.append(MpSubflowMapping(ssn: 120, dsn: 21, length: 10, fin: false)))
      XCTAssertEqual(ring.count, 2)
      XCTAssertEqual(ring.mapping(startingAt: 100)?.dsn, 1)
      XCTAssertEqual(ring.mapping(startingAt: 110)?.dsn, 11)
    }
  }

  func testAnUnsentMappingIsCutDownAndTheNextFollowsIt() {
    withRing(mappings: 4) { ring in
      let bound = MpSubflowMapping(ssn: 100, dsn: 1, length: 11, fin: true)
      XCTAssertTrue(ring.append(bound))
      let index = ring.index(of: bound)!
      XCTAssertFalse(ring.shorten(index, to: 11))
      XCTAssertFalse(ring.shorten(index + 1, to: 1))
      XCTAssertEqual(ring.mapping(startingAt: 100), bound)
      XCTAssertTrue(ring.shorten(index, to: 4))
      XCTAssertEqual(
        ring.mapping(startingAt: 100), MpSubflowMapping(ssn: 100, dsn: 1, length: 4, fin: false))
      XCTAssertFalse(ring.continuesMapping(at: 104))
      XCTAssertTrue(ring.append(MpSubflowMapping(ssn: 104, dsn: 5, length: 7, fin: true)))
    }
  }

  func testStorageIsRefusedWhenTooSmallAndAttachedWhenFormatted() {
    XCTAssertNil(MpMappingRing.storageWords(mappings: 0))
    let needed = MpMappingRing.storageWords(mappings: 8)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: UInt64.max)
    defer { words.deallocate() }
    XCTAssertNil(MpMappingRing(attaching: words))
    XCTAssertNil(
      MpMappingRing(
        formatting: UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1]), mappings: 8))
    let ring = MpMappingRing(formatting: words, mappings: 8)!
    XCTAssertTrue(ring.append(MpSubflowMapping(ssn: 9, dsn: 3, length: 2, fin: false)))
    let again = MpMappingRing(attaching: words)!
    XCTAssertEqual(again.capacity, 8)
    XCTAssertEqual(again.mapping(startingAt: 9)?.dsn, 3)
    XCTAssertNil(
      MpMappingRing(attaching: UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1])))
  }

  func testMovingKeepsEveryMappingInOrder() {
    withRing(mappings: 4) { ring in
      // Wrap the ring's slots first.
      for i in 0..<3 {
        XCTAssertTrue(
          ring.append(MpSubflowMapping(ssn: UInt32(i) * 5, dsn: UInt64(i), length: 5, fin: false)))
      }
      ring.removeAcknowledged(through: 10) { _ in }
      for i in 3..<6 {
        XCTAssertTrue(
          ring.append(MpSubflowMapping(ssn: UInt32(i) * 5, dsn: UInt64(i), length: 5, fin: false)))
      }
      withRing(mappings: 3) { small in
        XCTAssertFalse(ring.move(into: small))
        XCTAssertTrue(small.isEmpty)
      }
      withRing(mappings: 9) { large in
        XCTAssertTrue(ring.move(into: large))
        XCTAssertEqual(large.count, 4)
        for i in 2..<6 {
          XCTAssertEqual(large.mapping(i - 2), ring.mapping(i - 2))
          XCTAssertEqual(large.mapping(startingAt: UInt32(i) * 5)?.dsn, UInt64(i))
        }
        XCTAssertTrue(large.append(MpSubflowMapping(ssn: 30, dsn: 6, length: 5, fin: false)))
      }
    }
  }

  /// Random binding, shortening, acknowledging and lookups, across the
  /// wrap of the 32-bit sequence space, agree with an array read in full.
  func testAgreesWithAnArrayModelAcrossSequenceWrap() {
    for seed in 1...20 {
      var random = Generator(state: UInt64(seed) &* 0x9e37_79b9_7f4a_7c15)
      withRing(mappings: 16) { ring in
        var model: [MpSubflowMapping] = []
        var next = UInt32.max - UInt32(random.next(4000))
        var acknowledged = next
        var dsn = UInt64(random.next(1 << 20))
        for _ in 0..<4000 {
          switch random.next(6) {
          case 0, 1:
            let payload = random.next(8) == 0 ? 0 : 1 + random.next(1500)
            let fin = random.next(10) == 0
            let mapping = MpSubflowMapping(
              ssn: next, dsn: dsn, length: UInt32(payload + (fin ? 1 : 0)), fin: fin)
            let bound = ring.append(mapping)
            XCTAssertEqual(bound, model.count < 16)
            if bound {
              model.append(mapping)
              next = mapping.end
              dsn += UInt64(mapping.length)
            }
          case 2:
            // Only a mapping nothing of which was sent is cut down.
            guard let last = model.last, last.span > 0, delta(acknowledged, last.ssn) <= 0
            else { continue }
            let to = random.next(Int(last.span) + 1)
            let index = ring.index(of: last)
            XCTAssertEqual(index, model.firstIndex(of: last))
            XCTAssertTrue(ring.shorten(index!, to: to))
            model[index!].length = UInt32(to)
            model[index!].fin = false
            next = model[index!].end
          case 3:
            acknowledged = acknowledged &+ UInt32(random.next(delta(next, acknowledged) + 1))
            var dropped: [UInt64] = []
            ring.removeAcknowledged(through: acknowledged) { dropped.append($0) }
            let covered = model.filter { delta(acknowledged, $0.end) >= 0 }
            XCTAssertEqual(dropped, covered.map(\.dsn))
            model.removeAll { delta(acknowledged, $0.end) >= 0 }
          default:
            let sequence = acknowledged &+ UInt32(random.next(delta(next, acknowledged) + 8))
            XCTAssertEqual(
              ring.mapping(startingAt: sequence), model.first { $0.ssn == sequence })
            XCTAssertEqual(
              ring.continuesMapping(at: sequence),
              model.contains {
                let into = delta(sequence, $0.ssn)
                return into > 0 && into < Int($0.length)
              })
          }
          XCTAssertEqual(ring.count, model.count)
        }
      }
    }
  }

  /// What a segment costs to map does not grow with the mappings held:
  /// the lookup of a ring of a million is within a small factor of the
  /// lookup of a ring of a thousand, where reading the table would be a
  /// thousand times as much.
  func testLookupCostDoesNotGrowWithMappings() {
    func cost(_ mappings: Int) -> Double {
      var best = Double.infinity
      withRing(mappings: mappings) { ring in
        for i in 0..<mappings {
          precondition(
            ring.append(
              MpSubflowMapping(ssn: UInt32(i) * 1000, dsn: UInt64(i), length: 1000, fin: false)))
        }
        let lookups = 200_000
        for _ in 0..<5 {
          var found = 0
          var probe: UInt64 = 0x1234_5678
          let start = Self.nanoseconds()
          for _ in 0..<lookups {
            probe = probe &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let sequence = UInt32((probe >> 33) % UInt64(mappings)) * 1000
            if ring.mapping(startingAt: sequence) != nil { found += 1 }
            if ring.continuesMapping(at: sequence &+ 500) { found += 1 }
          }
          let elapsed = Double(Self.nanoseconds() - start) / Double(lookups)
          precondition(found == lookups * 2)
          best = min(best, elapsed)
        }
      }
      return best
    }
    let small = cost(1000)
    let large = cost(1_000_000)
    print("mp mapping lookup: \(small) ns at 1000 mappings, \(large) ns at 1000000")
    XCTAssertLessThan(large, small * 20)
  }

  /// Binding and acknowledging cost the same per mapping however many
  /// are held.
  func testBindingAndAcknowledgingCostDoesNotGrowWithMappings() {
    func cost(_ held: Int) -> Double {
      var best = Double.infinity
      withRing(mappings: held + 1) { ring in
        var next: UInt32 = 0
        var acknowledged: UInt32 = 0
        for i in 0..<held {
          precondition(ring.append(MpSubflowMapping(ssn: next, dsn: UInt64(i), length: 100, fin: false)))
          next &+= 100
        }
        let rounds = 200_000
        for _ in 0..<5 {
          var dropped = 0
          let start = Self.nanoseconds()
          for _ in 0..<rounds {
            _ = ring.append(MpSubflowMapping(ssn: next, dsn: 1, length: 100, fin: false))
            next &+= 100
            acknowledged &+= 100
            dropped += ring.removeAcknowledged(through: acknowledged) { _ in }
          }
          let elapsed = Double(Self.nanoseconds() - start) / Double(rounds)
          precondition(dropped == rounds && ring.count == held)
          best = min(best, elapsed)
        }
      }
      return best
    }
    let small = cost(100)
    let large = cost(100_000)
    print("mp mapping bind and acknowledge: \(small) ns at 100 held, \(large) ns at 100000")
    XCTAssertLessThan(large, small * 8)
  }
}
