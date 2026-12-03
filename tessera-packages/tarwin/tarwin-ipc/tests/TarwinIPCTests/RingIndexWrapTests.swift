import Synchronization
import XCTest

@testable import TarwinIPC

/// Appendix A.4 (TW-033): ring indices are free-running 32-bit counters. A
/// ring carries any number of entries over its life, so everything a ring
/// does must behave the same on both sides of 2^32.
final class RingIndexWrapTests: XCTestCase {
  /// A ring whose indices all stand `before` entries short of the wrap.
  private func memory(before: UInt32, stride: Int = 64) -> (SharedMemory, UInt32) {
    let m = SharedMemory(stride: stride)
    let start = 0 &- before
    for base in [RingFormat.requestProducer, RingFormat.completionProducer] {
      m.cells[Int(base / 4)].store(start, ordering: .relaxed)
      m.cells[Int(base / 4) + 16].store(start, ordering: .relaxed)
    }
    return (m, start)
  }

  func testEntriesKeepTheirOrderAndBackpressureAcrossTheWrap() {
    for stride in [64, 128] {
      let (m, start) = memory(before: 40, stride: stride)
      defer { withExtendedLifetime(m) {} }
      var p = RingEndpoint(m.view, completion: false, producer: true, at: start)!
      var c = RingEndpoint(m.view, completion: false, producer: false, at: start)!
      var r = RingRecord()
      XCTAssertEqual(c.pop(into: &r), .wait)
      var sent: UInt32 = 0
      var received: UInt32 = 0
      // Fill the ring so that the entries in use straddle the wrap, then
      // drain it, several times over.
      for _ in 0..<4 {
        while true {
          r.words[0] = sent
          r.words[stride / 4 - 1] = ~sent
          let step = p.push(r)
          if step == .wait { break }
          guard case .transferred = step else { return XCTFail("push \(step) at \(sent)") }
          sent += 1
        }
        XCTAssertEqual(sent - received, 64, "a full ring holds exactly its entry count")
        while true {
          let step = c.pop(into: &r)
          if step == .wait { break }
          guard case .transferred = step else { return XCTFail("pop \(step) at \(received)") }
          XCTAssertEqual(r.words[0], received)
          XCTAssertEqual(r.words[stride / 4 - 1], ~received)
          received += 1
        }
        XCTAssertEqual(received, sent)
      }
      XCTAssertEqual(sent, 256)
      // Both published indices passed 2^32 and stand at the same small value.
      XCTAssertEqual(m.cells[16].load(ordering: .relaxed), 216)
      XCTAssertEqual(m.cells[32].load(ordering: .relaxed), 216)
    }
  }

  func testAProducerIndexThatOverfillsOrGoesBackIsRefusedAcrossTheWrap() {
    // More than the entry count in use, with the index already wrapped.
    do {
      let (m, start) = memory(before: 10)
      defer { withExtendedLifetime(m) {} }
      var c = RingEndpoint(m.view, completion: false, producer: false, at: start)!
      var r = RingRecord()
      m.cells[16].store(55, ordering: .releasing)  // 65 entries past `start`
      XCTAssertEqual(c.pop(into: &r), .invalidPeer)
      m.cells[16].store(start &+ 1, ordering: .releasing)
      XCTAssertEqual(c.pop(into: &r), .invalidPeer, "a failed ring stays failed")
    }
    // An index that wrapped and then stepped back to before the wrap.
    do {
      let (m, start) = memory(before: 10)
      defer { withExtendedLifetime(m) {} }
      var c = RingEndpoint(m.view, completion: false, producer: false, at: start)!
      var r = RingRecord()
      m.cells[16].store(20, ordering: .releasing)  // 30 entries
      for _ in 0..<5 { XCTAssertEqual(c.pop(into: &r), .transferred(notifyPeer: false)) }
      m.cells[16].store(start &+ 6, ordering: .releasing)
      XCTAssertEqual(c.pop(into: &r), .invalidPeer)
    }
  }

  func testAConsumerIndexAheadOrGoingBackIsRefusedAcrossTheWrap() {
    do {
      let (m, start) = memory(before: 3)
      defer { withExtendedLifetime(m) {} }
      var p = RingEndpoint(m.view, completion: false, producer: true, at: start)!
      let r = RingRecord()
      for _ in 0..<8 { XCTAssertEqual(p.push(r), .transferred(notifyPeer: false)) }
      m.cells[32].store(6, ordering: .releasing)  // one more than was produced
      XCTAssertEqual(p.push(r), .invalidPeer)
    }
    do {
      let (m, start) = memory(before: 3)
      defer { withExtendedLifetime(m) {} }
      var p = RingEndpoint(m.view, completion: false, producer: true, at: start)!
      let r = RingRecord()
      for _ in 0..<8 { XCTAssertEqual(p.push(r), .transferred(notifyPeer: false)) }
      m.cells[32].store(4, ordering: .releasing)
      XCTAssertEqual(p.push(r), .transferred(notifyPeer: false))
      m.cells[32].store(start &+ 1, ordering: .releasing)  // back before the wrap
      XCTAssertEqual(p.push(r), .invalidPeer)
    }
  }

  func testAttachRefusesIndicesThatAreNotWhereTheRingStarts() {
    let (m, start) = memory(before: 7)
    defer { withExtendedLifetime(m) {} }
    if RingEndpoint(m.view, completion: true, producer: true, at: start) == nil {
      XCTFail("an empty ring attaches where its indices stand")
    }
    if RingEndpoint(fresh: m.view, completion: true, producer: true) != nil {
      XCTFail("a fresh ring has every index at zero")
    }
    m.cells[Int(RingFormat.completionConsumer / 4)].store(start &+ 1, ordering: .relaxed)
    if RingEndpoint(m.view, completion: true, producer: true, at: start) != nil {
      XCTFail("the two indices of an empty ring are equal")
    }
  }

  func testSubmissionsDrainInOrderAcrossTheWrapAndAHeldRecordSurvivesIt() {
    let (m, start) = memory(before: 2)
    defer { withExtendedLifetime(m) {} }
    var kernel = PortSubmissions(m.view, at: start)!
    var user = RingEndpoint(m.view, completion: false, producer: true, at: start)!
    var op = RingRecord()
    var sent: UInt32 = 0
    var seen: UInt32 = 0
    for round in 0..<6 {
      for _ in 0..<64 {
        op.words[0] = sent
        guard case .transferred = user.push(op) else { return XCTFail("push at \(sent)") }
        sent += 1
      }
      XCTAssertEqual(user.push(op), .wait)
      // The backend has no room for the record at the head: it stays there.
      let pressure = kernel.drain(budget: 64) { r in
        XCTAssertEqual(r.words[0], seen)
        return false
      }
      XCTAssertEqual(pressure.stop, .capacity)
      XCTAssertEqual(pressure.count, 0)
      let batch = kernel.drain(budget: 64) { r in
        XCTAssertEqual(r.words[0], seen)
        seen += 1
        return true
      }
      XCTAssertEqual(batch.count, 64, "round \(round)")
      XCTAssertEqual(kernel.drain(budget: 64) { _ in true }.stop, .idle)
    }
    XCTAssertEqual(seen, 384)
    XCTAssertEqual(m.cells[32].load(ordering: .relaxed), 382)
  }

  func testAPortPublishesAndRetiresCompletionsAcrossTheWrap() {
    let (m, start) = memory(before: 5)
    defer { withExtendedLifetime(m) {} }
    var p = RingEndpoint(m.view, completion: true, producer: true, at: start)!
    var c = RingEndpoint(m.view, completion: true, producer: false, at: start)!
    var slab = [PortSlot](repeating: PortSlot(), count: 4)
    slab.withUnsafeMutableBufferPointer {
      var port = CompletionPort(storage: $0)!
      // A repeating operation's packet keeps its slot until the consumer
      // has read it, so each round checks the consumer's index against the
      // index the packet was published at.
      let op = port.reserve(object: 8, key: 5, kind: 1, repeating: true)!
      var record = RingRecord()
      for round: UInt64 in 1...12 {
        XCTAssertEqual(port.more(op, at: round, PortPacket()), .committed(wake: 1))
        XCTAssertEqual(port.publishNext(to: &p) { _ in XCTFail() }, .transferred(notifyPeer: false))
        XCTAssertTrue(port.readable, "round \(round)")
        XCTAssertNil(port.acknowledgeConsumed(from: &p) { _ in XCTFail("round \(round)") })
        XCTAssertEqual(port.more(op, at: round, PortPacket()), .inFlight)
        XCTAssertEqual(c.pop(into: &record), .transferred(notifyPeer: false))
        XCTAssertEqual(record.words[14], UInt32(round))
        var consumed: [PortOperation] = []
        XCTAssertNil(port.acknowledgeConsumed(from: &p) { consumed.append($0) })
        XCTAssertEqual(consumed, [op], "round \(round)")
        XCTAssertFalse(port.readable)
      }
      // Several unread packets on both sides of the wrap retire one by one.
      var user = PortPacket()
      user.kind = 9
      let (m2, start2) = memory(before: 2)
      defer { withExtendedLifetime(m2) {} }
      var p2 = RingEndpoint(m2.view, completion: true, producer: true, at: start2)!
      var c2 = RingEndpoint(m2.view, completion: true, producer: false, at: start2)!
      var slab2 = [PortSlot](repeating: PortSlot(), count: 8)
      slab2.withUnsafeMutableBufferPointer {
        var second = CompletionPort(storage: $0)!
        var ops: [PortOperation] = []
        for i: UInt64 in 0..<4 {
          let o = second.reserve(object: 100 + i, key: i, kind: 1, repeating: true)!
          ops.append(o)
          XCTAssertEqual(second.more(o, at: 1, user), .committed(wake: 1))
        }
        for _ in 0..<4 {
          XCTAssertEqual(second.publishNext(to: &p2), .transferred(notifyPeer: false))
        }
        for i in 0..<4 {
          XCTAssertEqual(c2.pop(into: &record), .transferred(notifyPeer: false))
          var consumed: [PortOperation] = []
          XCTAssertNil(second.acknowledgeConsumed(from: &p2) { consumed.append($0) })
          XCTAssertEqual(consumed, [ops[i]], "packet \(i)")
          XCTAssertEqual(second.readable, i < 3)
        }
        // A consumer index past what was published is still refused.
        m2.cells[Int(RingFormat.completionConsumer / 4)].store(3, ordering: .releasing)
        XCTAssertEqual(second.acknowledgeConsumed(from: &p2) { _ in XCTFail() }, .invalidPeer)
      }
    }
  }
}
