import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// A subflow's events for its session over storage the test owns, against
/// a plain model: one array per kind.
final class MpSubflowEventsTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  private func capacity(_ each: Int) -> MpSubflowEventCapacity {
    MpSubflowEventCapacity(
      inbound: each, control: each, resets: each, acknowledgments: each, dataAcks: each,
      checksumFailures: each)
  }

  private func withEvents(_ capacity: MpSubflowEventCapacity, _ body: (MpSubflowEvents) -> Void) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: MpSubflowEvents.storageWords(capacity)!)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    defer { words.deallocate() }
    body(MpSubflowEvents(formatting: words, capacity)!)
  }

  private func appendControl(_ events: MpSubflowEvents, _ subtype: UInt8, _ body: [UInt8]) -> Bool {
    body.withUnsafeBytes { events.appendControl(subtype: subtype, body: PacketBytes($0)) }
  }

  /// Drain through the fixed inline primitive, rendering bytes only for
  /// XCTest's equality surface. The implementation under test never uses
  /// this array.
  private func takeControl(_ events: MpSubflowEvents) -> (UInt8, [UInt8])? {
    guard let taken = events.takeControl() else { return nil }
    var bytes: [UInt8] = []
    taken.body.withBytes { body in
      var index = 0
      while index < body.count {
        bytes.append(body[index])
        index += 1
      }
    }
    return (taken.subtype, bytes)
  }

  /// Drain through the writer compatibility adapter, preserving its exact
  /// short-room behavior as a hosted contract.
  private func takeControlWriter(_ events: MpSubflowEvents, room: Int) -> (UInt8, [UInt8])? {
    var body = [UInt8](repeating: 0xee, count: room)
    let taken: (UInt8, Int)? = body.withUnsafeMutableBytes { bytes in
      var writer = PacketWriter(bytes)
      guard let subtype = events.takeControl(into: &writer) else { return nil }
      return (subtype, writer.count)
    }
    guard let taken else { return nil }
    return (taken.0, Array(body.prefix(taken.1)))
  }

  private struct Generator {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
  }

  func testEachKindComesBackInTheOrderItArrived() {
    withEvents(capacity(4)) { events in
      let first = MpInboundMapping(dsn: .max - 3, ssn: .max, length: .max, fin: true)
      let second = MpInboundMapping(dsn: 9, ssn: 1, length: 1, fin: false)
      XCTAssertTrue(events.append(first))
      XCTAssertTrue(events.append(MpSubflowReset(transient: true, reason: 255)))
      XCTAssertTrue(events.append(second))
      XCTAssertTrue(events.append(MpSubflowReset(transient: false, reason: 3)))
      XCTAssertTrue(events.append(MpAcknowledgmentFact(hasDataAck: true, forData: false)))
      XCTAssertTrue(events.append(MpAcknowledgmentFact(hasDataAck: false, forData: true)))
      XCTAssertTrue(events.appendDataAck(.max))
      XCTAssertTrue(events.appendDataAck(7))
      XCTAssertTrue(events.appendChecksumFailure(1 << 63))
      XCTAssertTrue(events.appendChecksumFailure(2))
      XCTAssertFalse(events.isEmpty)
      XCTAssertEqual(events.count(.inbound), 2)

      XCTAssertEqual(events.takeChecksumFailure(), 1 << 63)
      XCTAssertEqual(events.takeDataAck(), .max)
      XCTAssertEqual(events.takeInbound(), first)
      XCTAssertEqual(events.takeInbound(), second)
      XCTAssertNil(events.takeInbound())
      XCTAssertEqual(events.takeReset(), MpSubflowReset(transient: true, reason: 255))
      XCTAssertEqual(events.takeReset(), MpSubflowReset(transient: false, reason: 3))
      XCTAssertNil(events.takeReset())
      XCTAssertEqual(
        events.takeAcknowledgment(), MpAcknowledgmentFact(hasDataAck: true, forData: false))
      XCTAssertEqual(
        events.takeAcknowledgment(), MpAcknowledgmentFact(hasDataAck: false, forData: true))
      XCTAssertNil(events.takeAcknowledgment())
      XCTAssertEqual(events.takeDataAck(), 7)
      XCTAssertNil(events.takeDataAck())
      XCTAssertEqual(events.takeChecksumFailure(), 2)
      XCTAssertNil(events.takeChecksumFailure())
      XCTAssertTrue(events.isEmpty)
    }
  }

  func testAControlOptionKeepsItsBodyAsWired() {
    withEvents(capacity(3)) { events in
      let longest = (0..<MpSubflowEvents.controlBodyLimit).map { UInt8(200 + $0) }
      XCTAssertTrue(appendControl(events, 3, longest))
      XCTAssertTrue(appendControl(events, 5, []))
      XCTAssertTrue(appendControl(events, 7, [1, 2, 3, 4, 5, 6, 7, 8, 9]))
      let a = takeControl(events)
      XCTAssertEqual(a?.0, 3)
      XCTAssertEqual(a?.1, longest)
      let b = takeControl(events)
      XCTAssertEqual(b?.0, 5)
      XCTAssertEqual(b?.1, [])
      let c = takeControl(events)
      XCTAssertEqual(c?.0, 7)
      XCTAssertEqual(c?.1, [1, 2, 3, 4, 5, 6, 7, 8, 9])
      XCTAssertNil(takeControl(events))
    }
  }

  func testAControlOptionIsRefusedWhenTooLongAndStaysWhenTheReaderHasNoRoom() {
    withEvents(capacity(2)) { events in
      XCTAssertFalse(
        appendControl(events, 3, [UInt8](repeating: 1, count: MpSubflowEvents.controlBodyLimit + 1)))
      XCTAssertTrue(events.isEmpty(.control))
      XCTAssertTrue(appendControl(events, 4, [9, 8, 7, 6]))
      XCTAssertNil(takeControlWriter(events, room: 3))
      XCTAssertEqual(events.count(.control), 1)
      let taken = takeControlWriter(events, room: 4)
      XCTAssertEqual(taken?.0, 4)
      XCTAssertEqual(taken?.1, [9, 8, 7, 6])
    }
  }

  func testAFullKindRefusesAndLeavesTheOthersAlone() {
    var sizes = capacity(2)
    sizes.dataAcks = 1
    withEvents(sizes) { events in
      XCTAssertTrue(events.appendDataAck(11))
      XCTAssertTrue(events.isFull(.dataAck))
      XCTAssertFalse(events.appendDataAck(12))
      XCTAssertTrue(events.append(MpInboundMapping(dsn: 1, ssn: 2, length: 3, fin: false)))
      XCTAssertTrue(events.append(MpInboundMapping(dsn: 4, ssn: 5, length: 6, fin: true)))
      XCTAssertFalse(events.append(MpInboundMapping(dsn: 7, ssn: 8, length: 9, fin: false)))
      XCTAssertTrue(appendControl(events, 3, [1]))
      XCTAssertTrue(appendControl(events, 4, [2]))
      XCTAssertFalse(appendControl(events, 5, [3]))
      XCTAssertTrue(events.appendChecksumFailure(21))
      XCTAssertTrue(events.appendChecksumFailure(22))
      XCTAssertFalse(events.appendChecksumFailure(23))
      XCTAssertEqual(events.takeDataAck(), 11)
      XCTAssertNil(events.takeDataAck())
      XCTAssertTrue(events.appendDataAck(13))
      XCTAssertEqual(events.takeInbound(), MpInboundMapping(dsn: 1, ssn: 2, length: 3, fin: false))
      XCTAssertEqual(events.takeInbound(), MpInboundMapping(dsn: 4, ssn: 5, length: 6, fin: true))
      XCTAssertEqual(takeControl(events)?.1, [1])
      XCTAssertEqual(takeControl(events)?.1, [2])
      XCTAssertEqual(events.takeChecksumFailure(), 21)
      XCTAssertEqual(events.takeChecksumFailure(), 22)
      XCTAssertEqual(events.takeDataAck(), 13)
      XCTAssertTrue(events.isEmpty)
    }
  }

  func testForgettingOneKindKeepsTheOthers() {
    withEvents(capacity(2)) { events in
      XCTAssertTrue(events.appendDataAck(1))
      XCTAssertTrue(events.appendChecksumFailure(2))
      XCTAssertTrue(events.append(MpSubflowReset(transient: false, reason: 1)))
      events.removeAll(.dataAck)
      XCTAssertNil(events.takeDataAck())
      XCTAssertEqual(events.takeChecksumFailure(), 2)
      XCTAssertTrue(events.appendDataAck(3))
      events.removeAll()
      XCTAssertTrue(events.isEmpty)
      XCTAssertNil(events.takeReset())
      XCTAssertNil(events.takeDataAck())
    }
  }

  func testStorageIsRefusedWhenTooSmallAndAttachedWhenFormatted() {
    let sizes = MpSubflowEventCapacity(
      inbound: 3, control: 2, resets: 1, acknowledgments: 5, dataAcks: 4, checksumFailures: 2)
    let needed = MpSubflowEvents.storageWords(sizes)!
    var zero = sizes
    zero.control = 0
    XCTAssertNil(MpSubflowEvents.storageWords(zero))
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: .max)
    defer { words.deallocate() }
    XCTAssertNil(MpSubflowEvents(attaching: words))
    XCTAssertNil(
      MpSubflowEvents(
        formatting: UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1]), sizes))
    let events = MpSubflowEvents(formatting: words, sizes)!
    XCTAssertEqual(events.capacity, sizes)
    XCTAssertTrue(events.appendDataAck(5))
    XCTAssertTrue(appendControl(events, 6, [4, 4]))
    XCTAssertNil(MpSubflowEvents(attaching: UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1])))
    let again = MpSubflowEvents(attaching: words)!
    XCTAssertEqual(again.capacity, sizes)
    XCTAssertEqual(again.takeDataAck(), 5)
    XCTAssertEqual(takeControl(again)?.1, [4, 4])
  }

  func testMovingKeepsEveryEventInOrder() {
    withEvents(capacity(3)) { events in
      // Wrap each ring so the oldest event is not in the first slot.
      for round in 0..<2 {
        XCTAssertTrue(events.appendDataAck(UInt64(round)))
        XCTAssertTrue(events.append(MpInboundMapping(dsn: 1, ssn: 1, length: 1, fin: false)))
        XCTAssertTrue(appendControl(events, 3, [0]))
      }
      _ = events.takeDataAck()
      _ = events.takeDataAck()
      _ = events.takeInbound()
      _ = events.takeInbound()
      _ = takeControl(events)
      _ = takeControl(events)
      for i in 0..<3 {
        XCTAssertTrue(events.appendDataAck(UInt64(100 + i)))
        XCTAssertTrue(
          events.append(MpInboundMapping(dsn: UInt64(i), ssn: UInt32(i), length: 5, fin: i == 2)))
        XCTAssertTrue(appendControl(events, UInt8(3 + i), [UInt8(i), 77, 78, 79, 80, 81, 82, 83, 84]))
      }
      XCTAssertTrue(events.append(MpSubflowReset(transient: true, reason: 9)))

      var small = capacity(3)
      small.inbound = 2
      withEvents(small) { other in
        XCTAssertTrue(other.appendChecksumFailure(1))
        XCTAssertFalse(events.move(into: other))
        XCTAssertTrue(other.isEmpty)
      }
      withEvents(capacity(8)) { other in
        XCTAssertTrue(other.appendDataAck(999))
        XCTAssertTrue(events.move(into: other))
        XCTAssertEqual(events.count(.dataAck), 3)
        for i in 0..<3 {
          XCTAssertEqual(other.takeDataAck(), UInt64(100 + i))
          XCTAssertEqual(
            other.takeInbound(),
            MpInboundMapping(dsn: UInt64(i), ssn: UInt32(i), length: 5, fin: i == 2))
          let control = takeControl(other)
          XCTAssertEqual(control?.0, UInt8(3 + i))
          XCTAssertEqual(control?.1, [UInt8(i), 77, 78, 79, 80, 81, 82, 83, 84])
        }
        XCTAssertEqual(other.takeReset(), MpSubflowReset(transient: true, reason: 9))
        XCTAssertTrue(other.isEmpty)
      }
    }
  }

  func testAgreesWithAnArrayModel() {
    var sizes = MpSubflowEventCapacity(
      inbound: 5, control: 3, resets: 2, acknowledgments: 7, dataAcks: 4, checksumFailures: 1)
    var random = Generator(state: 0x5eed_1234)
    for _ in 0..<20 {
      sizes.inbound = 1 + random.next(6)
      sizes.control = 1 + random.next(4)
      withEvents(sizes) { events in
        var inbound: [MpInboundMapping] = []
        var control: [(UInt8, [UInt8])] = []
        var resets: [MpSubflowReset] = []
        var facts: [MpAcknowledgmentFact] = []
        var acks: [UInt64] = []
        var failures: [UInt64] = []
        for step in 0..<4000 {
          let value = UInt64(step) &* 0x9e37_79b9_7f4a_7c15
          switch random.next(12) {
          case 0:
            let mapping = MpInboundMapping(
              dsn: value, ssn: UInt32(truncatingIfNeeded: value >> 7),
              length: UInt16(truncatingIfNeeded: value >> 3), fin: step % 3 == 0)
            let fits = inbound.count < sizes.inbound
            XCTAssertEqual(events.append(mapping), fits)
            if fits { inbound.append(mapping) }
          case 1:
            let body = (0..<random.next(39)).map { UInt8(truncatingIfNeeded: value >> UInt64($0 % 8)) }
            let fits = control.count < sizes.control
            XCTAssertEqual(appendControl(events, UInt8(3 + step % 5), body), fits)
            if fits { control.append((UInt8(3 + step % 5), body)) }
          case 2:
            let reset = MpSubflowReset(transient: step % 2 == 0, reason: UInt8(truncatingIfNeeded: value))
            let fits = resets.count < sizes.resets
            XCTAssertEqual(events.append(reset), fits)
            if fits { resets.append(reset) }
          case 3:
            let fact = MpAcknowledgmentFact(hasDataAck: step % 2 == 0, forData: step % 5 != 0)
            let fits = facts.count < sizes.acknowledgments
            XCTAssertEqual(events.append(fact), fits)
            if fits { facts.append(fact) }
          case 4:
            let fits = acks.count < sizes.dataAcks
            XCTAssertEqual(events.appendDataAck(value), fits)
            if fits { acks.append(value) }
          case 5:
            let fits = failures.count < sizes.checksumFailures
            XCTAssertEqual(events.appendChecksumFailure(value), fits)
            if fits { failures.append(value) }
          case 6:
            XCTAssertEqual(events.takeInbound(), inbound.isEmpty ? nil : inbound.removeFirst())
          case 7:
            let taken = takeControl(events)
            let expected = control.isEmpty ? nil : control.removeFirst()
            XCTAssertEqual(taken?.0, expected?.0)
            XCTAssertEqual(taken?.1, expected?.1)
          case 8:
            XCTAssertEqual(events.takeReset(), resets.isEmpty ? nil : resets.removeFirst())
          case 9:
            XCTAssertEqual(events.takeAcknowledgment(), facts.isEmpty ? nil : facts.removeFirst())
          case 10:
            XCTAssertEqual(events.takeDataAck(), acks.isEmpty ? nil : acks.removeFirst())
          default:
            XCTAssertEqual(
              events.takeChecksumFailure(), failures.isEmpty ? nil : failures.removeFirst())
          }
          XCTAssertEqual(events.count(.inbound), inbound.count)
          XCTAssertEqual(events.count(.control), control.count)
        }
      }
    }
  }

  /// The growing form the connection uses holds every event, however many
  /// arrive between drains, and gives each kind back in order.
  func testTheGrowingQueueHoldsWhatArrivesBetweenDrains() {
    var queue = MpSubflowEventQueue()
    func all<Event>(_ take: (inout MpSubflowEventQueue) -> Event?) -> [Event] {
      var out: [Event] = []
      while let event = take(&queue) { out.append(event) }
      return out
    }
    func control() -> [(subtype: UInt8, body: [UInt8])] {
      all { queue in
        var body = [UInt8](repeating: 0, count: MpSubflowEvents.controlBodyLimit)
        let taken: (UInt8, Int)? = body.withUnsafeMutableBytes { room in
          var writer = PacketWriter(room)
          return queue.takeControl(into: &writer).map { ($0, writer.count) }
        }
        return taken.map { (subtype: $0.0, body: Array(body[..<$0.1])) }
      }
    }
    XCTAssertNil(queue.takeInbound())
    XCTAssertTrue(control().isEmpty)
    for i in 0..<300 {
      queue.append(MpInboundMapping(dsn: UInt64(i), ssn: UInt32(i), length: 2, fin: false))
      queue.appendDataAck(UInt64(i) << 40)
      queue.appendControl(subtype: UInt8(i % 5 + 3), body: [UInt8(i & 0xff), 1, 2][...])
      queue.append(MpAcknowledgmentFact(hasDataAck: i % 2 == 0, forData: true))
      if i % 50 == 0 {
        queue.appendChecksumFailure(UInt64(i))
        queue.append(MpSubflowReset(transient: false, reason: UInt8(i / 50)))
      }
    }
    XCTAssertEqual(all { $0.takeInbound() }.map(\.dsn), (0..<300).map { UInt64($0) })
    XCTAssertEqual(all { $0.takeDataAck() }, (0..<300).map { UInt64($0) << 40 })
    let taken = control()
    XCTAssertEqual(taken.map(\.subtype), (0..<300).map { UInt8($0 % 5 + 3) })
    XCTAssertEqual(taken.map(\.body), (0..<300).map { [UInt8($0 & 0xff), 1, 2] })
    XCTAssertEqual(
      all { $0.takeAcknowledgment() }.map(\.hasDataAck), (0..<300).map { $0 % 2 == 0 })
    XCTAssertEqual(all { $0.takeChecksumFailure() }, [0, 50, 100, 150, 200, 250])
    XCTAssertEqual(all { $0.takeReset() }.map(\.reason), [0, 1, 2, 3, 4, 5])
    XCTAssertNil(queue.takeInbound())
    queue.appendDataAck(5)
    XCTAssertEqual(all { $0.takeDataAck() }, [5])
    queue.appendDataAck(6)
    queue.append(MpSubflowReset(transient: true, reason: 2))
    queue.removeAll()
    XCTAssertNil(queue.takeDataAck())
    XCTAssertNil(queue.takeReset())
    queue.appendDataAck(7)
    XCTAssertEqual(all { $0.takeDataAck() }, [7])
  }

  /// Reporting and taking an event cost the same however many are held
  /// and however large the queue is.
  func testReportingAndTakingCostDoesNotGrowWithEventsHeld() {
    func cost(_ held: Int) -> Double {
      var best = Double.infinity
      withEvents(capacity(held + 1)) { events in
        for i in 0..<held {
          precondition(events.append(MpInboundMapping(dsn: UInt64(i), ssn: 1, length: 1, fin: false)))
          precondition(appendControl(events, 3, [1, 2, 3, 4, 5, 6, 7, 8]))
          precondition(events.appendChecksumFailure(UInt64(i)))
        }
        let rounds = 200_000
        let body: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18]
        var room = [UInt8](repeating: 0, count: 38)
        for _ in 0..<5 {
          var taken = 0
          let start = Self.nanoseconds()
          for round in 0..<rounds {
            _ = events.append(MpInboundMapping(dsn: UInt64(round), ssn: 1, length: 1, fin: false))
            _ = appendControl(events, 4, body)
            _ = events.appendChecksumFailure(UInt64(round))
            if events.takeInbound() != nil { taken += 1 }
            room.withUnsafeMutableBytes { bytes in
              var writer = PacketWriter(bytes)
              if events.takeControl(into: &writer) != nil { taken += 1 }
            }
            if events.takeChecksumFailure() != nil { taken += 1 }
          }
          let elapsed = Double(Self.nanoseconds() - start) / Double(rounds)
          precondition(taken == rounds * 3 && events.count(.inbound) == held)
          best = min(best, elapsed)
        }
      }
      return best
    }
    let small = cost(16)
    let large = cost(100_000)
    print("mp subflow events report and take: \(small) ns at 16 held, \(large) ns at 100000")
    XCTAssertLessThan(large, small * 8)
  }
}
