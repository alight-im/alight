import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The messages an endpoint holds and its registered direct destinations
/// (NET-057), against plain array models of what they replace.
final class MessageRingTests: XCTestCase {
  private struct Rng {
    var state: UInt64
    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 33
    }
  }

  private func withRing<R>(
    packets: Int, bytes: Int, _ body: (MessageRing) -> R
  ) -> R {
    var words = [UInt64](repeating: 0, count: MessageRing.storageWords(packets: packets)!)
    var room = [UInt8](repeating: 0, count: bytes)
    return words.withUnsafeMutableBufferPointer { storage in
      room.withUnsafeMutableBytes { body(MessageRing(formatting: storage, bytes: $0, packets: packets)!) }
    }
  }

  private func contents(_ held: HeldMessage) -> [UInt8] {
    var copy = [UInt8](repeating: 0, count: held.length)
    copy.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      XCTAssertTrue(held.write(prefix: held.length, to: &writer))
    }
    return copy
  }

  private func origin(_ n: UInt64) -> MessageOrigin {
    MessageOrigin(
      source: n & 1 == 0
        ? NetAddress(v4: UInt32(truncatingIfNeeded: n) | 1)
        : NetAddress(v6High: n &* 0x9e37_79b9_7f4a_7c15, low: n),
      sourcePort: UInt16(truncatingIfNeeded: n | 1), receivedAt: n)
  }

  func testStorageShortOfTheSlotsIsRefused() {
    var words = [UInt64](repeating: 0, count: MessageRing.storageWords(packets: 4)! - 1)
    var room = [UInt8](repeating: 0, count: 64)
    words.withUnsafeMutableBufferPointer { storage in
      room.withUnsafeMutableBytes {
        XCTAssertNil(MessageRing(formatting: storage, bytes: $0, packets: 4))
      }
    }
    XCTAssertNil(MessageRing.storageWords(packets: 0))
  }

  /// Messages come back whole and in arrival order across many wraps of
  /// both the slots and the bytes, with the origin each arrived with.
  func testAgreesWithAnArrayOfMessagesAcrossWraps() {
    var rng = Rng(state: 57)
    withRing(packets: 7, bytes: 97) { ring in
      var model: [(bytes: [UInt8], origin: MessageOrigin)] = []
      for step in 0..<20_000 {
        if rng.next() % 3 != 0 {
          let length = Int(rng.next() % 40)
          let payload = (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
          let from = origin(UInt64(step))
          let held = model.reduce(0) { $0 + $1.bytes.count }
          let fits = model.count < 7 && length <= 97 - held
          let took = payload.withPacketBytes { ring.append($0, origin: from) }
          XCTAssertEqual(took, fits)
          if fits { model.append((payload, from)) }
        } else if !model.isEmpty {
          ring.removeFirst()
          model.removeFirst()
        }
        XCTAssertEqual(ring.count, model.count)
        XCTAssertEqual(ring.bytesQueued, model.reduce(0) { $0 + $1.bytes.count })
        if !model.isEmpty {
          let at = Int(rng.next() % UInt64(model.count))
          let held = ring.message(at: at)
          XCTAssertEqual(contents(held), model[at].bytes)
          XCTAssertEqual(held.origin, model[at].origin)
        }
      }
    }
  }

  func testAPrefixIsWrittenAcrossTheWrap() {
    withRing(packets: 4, bytes: 16) { ring in
      let filler = [UInt8](repeating: 9, count: 12)
      XCTAssertTrue(filler.withPacketBytes { ring.append($0, origin: origin(1)) })
      XCTAssertTrue([UInt8]([7, 7]).withPacketBytes { ring.append($0, origin: origin(3)) })
      ring.removeFirst()
      let payload: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
      XCTAssertTrue(payload.withPacketBytes { ring.append($0, origin: origin(2)) })
      let held = ring.message(at: 1)
      XCTAssertGreaterThan(held.second.count, 0)
      var copy = [UInt8](repeating: 0, count: 7)
      copy.withUnsafeMutableBytes {
        var writer = PacketWriter($0)
        XCTAssertTrue(held.write(prefix: 7, to: &writer))
      }
      XCTAssertEqual(copy, Array(payload.prefix(7)))
    }
  }

  func testIcmpChecksumZeroingCrossesTheByteWrap() {
    withRing(packets: 4, bytes: 8) { ring in
      let filler = [UInt8](repeating: 9, count: 5)
      XCTAssertTrue(filler.withPacketBytes { ring.append($0, origin: origin(1)) })
      XCTAssertTrue([UInt8]([8]).withPacketBytes { ring.append($0, origin: origin(2)) })
      ring.removeFirst()
      let payload: [UInt8] = [1, 2, 0xaa, 0xbb, 5, 6, 7]
      XCTAssertTrue(
        payload.withPacketBytes { ring.appendZeroingIcmpChecksum($0, origin: origin(3)) })
      let held = ring.message(at: 1)
      XCTAssertGreaterThan(held.second.count, 0)
      XCTAssertEqual(contents(held), [1, 2, 0, 0, 5, 6, 7])
      XCTAssertEqual(held.origin, origin(3))
    }
  }

  func testMovingKeepsEveryMessageAndRefusesARingTooSmall() {
    withRing(packets: 8, bytes: 64) { ring in
      var model: [[UInt8]] = []
      for n in 0..<6 {
        let payload = [UInt8](repeating: UInt8(n + 1), count: 5 + n)
        XCTAssertTrue(payload.withPacketBytes { ring.append($0, origin: origin(UInt64(n))) })
        model.append(payload)
      }
      ring.removeFirst()
      model.removeFirst()
      withRing(packets: 8, bytes: 20) { small in
        XCTAssertFalse(ring.move(into: small))
        XCTAssertEqual(small.count, 0)
      }
      withRing(packets: 4, bytes: 256) { few in XCTAssertFalse(ring.move(into: few)) }
      withRing(packets: 16, bytes: 256) { larger in
        XCTAssertTrue(ring.move(into: larger))
        XCTAssertEqual(larger.count, model.count)
        for (at, payload) in model.enumerated() {
          XCTAssertEqual(contents(larger.message(at: at)), payload)
          XCTAssertEqual(larger.message(at: at).origin, origin(UInt64(at + 1)))
        }
      }
    }
  }

  func testMovingRefusesOverlappingByteStorageWithoutConsumingMessages() {
    var sourceWords = [UInt64](repeating: 0, count: MessageRing.storageWords(packets: 2)!)
    var overlappingWords = [UInt64](repeating: 0, count: MessageRing.storageWords(packets: 2)!)
    var disjointWords = [UInt64](repeating: 0, count: MessageRing.storageWords(packets: 2)!)
    var room = [UInt8](repeating: 0, count: 16)
    sourceWords.withUnsafeMutableBufferPointer { sourceStorage in
      overlappingWords.withUnsafeMutableBufferPointer { overlappingStorage in
        disjointWords.withUnsafeMutableBufferPointer { disjointStorage in
          room.withUnsafeMutableBytes { bytes in
            let sourceRoom = UnsafeMutableRawBufferPointer(rebasing: bytes[0..<8])
            let overlappingRoom = UnsafeMutableRawBufferPointer(rebasing: bytes[4..<12])
            let disjointRoom = UnsafeMutableRawBufferPointer(rebasing: bytes[8..<16])
            let source = MessageRing(formatting: sourceStorage, bytes: sourceRoom, packets: 2)!
            let overlapping = MessageRing(formatting: overlappingStorage, bytes: overlappingRoom, packets: 2)!
            let payload: [UInt8] = [1, 2, 3]
            XCTAssertTrue(payload.withPacketBytes { source.append($0, origin: origin(9)) })
            XCTAssertFalse(source.move(into: overlapping))
            XCTAssertEqual(source.count, 1)
            XCTAssertEqual(source.bytesQueued, payload.count)
            XCTAssertEqual(overlapping.count, 0)
            XCTAssertEqual(contents(source.message(at: 0)), payload)

            // Disjoint partitions of one owner allocation are independent
            // storage and can receive the move.
            let disjoint = MessageRing(formatting: disjointStorage, bytes: disjointRoom, packets: 2)!
            XCTAssertTrue(source.move(into: disjoint))
            XCTAssertEqual(source.count, 0)
            XCTAssertEqual(contents(disjoint.message(at: 0)), payload)
          }
        }
      }
    }
  }

  private func withDirect<R>(capacity: Int, _ body: (DirectReceiveList) -> R) -> R {
    var words = [UInt64](
      repeating: 0, count: DirectReceiveList.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(DirectReceiveList(formatting: $0, capacity: capacity)!)
    }
  }

  func testTheOldestDestinationHoldingTheMessageWholeTakesIt() {
    withDirect(capacity: 8) { list in
      XCTAssertTrue(list.post(token: 1, capacity: 4))
      XCTAssertTrue(list.post(token: 2, capacity: 100))
      XCTAssertTrue(list.post(token: 3, capacity: 100))
      XCTAssertFalse(list.post(token: 2, capacity: 9))
      XCTAssertFalse(list.post(token: 0, capacity: 9))
      var filled: [(UInt64, Int)] = []
      XCTAssertTrue(
        list.complete(length: 50, origin: origin(5)) { token, bytes in
          filled.append((token, bytes))
          return true
        })
      XCTAssertEqual(filled.map(\.0), [2])
      XCTAssertEqual(filled.map(\.1), [50])
      XCTAssertNil(list.takeCompletion(token: 1))
      let done = list.takeCompletion(token: 2)
      XCTAssertEqual(done?.bytes, 50)
      XCTAssertEqual(done?.truncated, false)
      XCTAssertEqual(done?.origin, origin(5))
      XCTAssertNil(list.takeCompletion(token: 2))
      // Nothing holds 200 bytes whole: the oldest truncates.
      XCTAssertTrue(list.complete(length: 200, origin: origin(6)) { _, _ in true })
      let cut = list.takeCompletion(token: 1)
      XCTAssertEqual(cut?.bytes, 4)
      XCTAssertEqual(cut?.truncated, true)
      XCTAssertEqual(cut?.origin, origin(6))
      XCTAssertEqual(list.registered, 1)
    }
  }

  func testAFaultConsumesTheRegistrationAndAWithdrawnOneIsNeverFilled() {
    withDirect(capacity: 4) { list in
      XCTAssertTrue(list.post(token: 7, capacity: 32))
      XCTAssertTrue(list.post(token: 8, capacity: 32))
      XCTAssertTrue(list.withdraw(token: 7))
      XCTAssertFalse(list.withdraw(token: 7))
      XCTAssertTrue(list.complete(length: 10, origin: origin(1)) { _, _ in false })
      XCTAssertFalse(list.withdraw(token: 8))
      let done = list.takeCompletion(token: 8)
      XCTAssertEqual(done?.fault, true)
      XCTAssertEqual(done?.bytes, 0)
      XCTAssertFalse(list.complete(length: 10, origin: origin(2)) { _, _ in true })
    }
  }

  /// Registrations, withdrawals, fills and collected completions against
  /// arrays, with tokens reused once their completion is taken.
  func testAgreesWithAnArrayModel() {
    var rng = Rng(state: 991)
    let capacity = 12
    withDirect(capacity: capacity) { list in
      var waiting: [(token: UInt64, capacity: Int)] = []
      var done: [UInt64: (bytes: Int, truncated: Bool)] = [:]
      for _ in 0..<30_000 {
        let token = rng.next() % 24 + 1
        switch rng.next() % 4 {
        case 0:
          let room = Int(rng.next() % 64)
          let expected =
            waiting.count + done.count < capacity
            && !waiting.contains { $0.token == token } && done[token] == nil
          XCTAssertEqual(list.post(token: token, capacity: room), expected)
          if expected { waiting.append((token, room)) }
        case 1:
          let at = waiting.firstIndex { $0.token == token }
          XCTAssertEqual(list.withdraw(token: token), at != nil)
          if let at { waiting.remove(at: at) }
        case 2:
          let length = Int(rng.next() % 64)
          let at = waiting.firstIndex { $0.capacity >= length } ?? (waiting.isEmpty ? nil : 0)
          var filled: (UInt64, Int)?
          let took = list.complete(length: length, origin: origin(token)) { token, bytes in
            filled = (token, bytes)
            return true
          }
          XCTAssertEqual(took, at != nil)
          if let at {
            let chosen = waiting.remove(at: at)
            XCTAssertEqual(filled?.0, chosen.token)
            XCTAssertEqual(filled?.1, min(chosen.capacity, length))
            done[chosen.token] = (min(chosen.capacity, length), chosen.capacity < length)
          }
        default:
          let taken = list.takeCompletion(token: token)
          XCTAssertEqual(taken?.bytes, done[token]?.bytes)
          XCTAssertEqual(taken?.truncated, done[token]?.truncated)
          done[token] = nil
        }
        XCTAssertEqual(list.registered, waiting.count)
        XCTAssertEqual(list.completed, done.count)
      }
    }
  }

  func testAdmissionChargesTheBudgetBeforeADirectFill() {
    withRing(packets: 4, bytes: 64) { ring in
      withDirect(capacity: 4) { list in
        let payload = [UInt8](repeating: 3, count: 20)
        XCTAssertTrue(list.post(token: 1, capacity: 64))
        var fills = 0
        let admit = { (budget: Int) in
          payload.withPacketBytes {
            admitMessage($0, origin: self.origin(1), budget: budget, ring: ring, direct: list) {
              _, bytes in
              fills += 1
              return bytes.count == 20
            }
          }
        }
        XCTAssertEqual(admit(19), .full)
        XCTAssertEqual(fills, 0)
        XCTAssertEqual(admit(64), .queued)
        XCTAssertEqual(fills, 1)
        XCTAssertEqual(ring.count, 0)
        // No destination left: the ring holds the next three, then is full.
        XCTAssertEqual(admit(64), .queued)
        XCTAssertEqual(admit(64), .queued)
        XCTAssertEqual(admit(64), .queued)
        XCTAssertEqual(admit(64), .full)
        XCTAssertEqual(ring.bytesQueued, 60)
        XCTAssertEqual(fills, 1)
      }
    }
  }

  /// Holding and releasing a message costs the same in a ring of a few
  /// slots and in one of many, nearly full: nothing walks what is held.
  func testHoldingAMessageDoesNotCostMoreInAFullLargeRing() {
    let payload = [UInt8](repeating: 0xa5, count: 1200)
    func cycle(packets: Int, held: Int) -> Double {
      withRing(packets: packets, bytes: (held + 2) * payload.count) { ring in
        payload.withPacketBytes { view in
          for n in 0..<held { precondition(ring.append(view, origin: origin(UInt64(n)))) }
          let rounds = 400_000
          var sum = 0
          let start = DispatchTime.now().uptimeNanoseconds
          for n in 0..<rounds {
            precondition(ring.append(view, origin: origin(UInt64(n))))
            sum &+= ring.message(at: 0).length
            ring.removeFirst()
          }
          let elapsed = DispatchTime.now().uptimeNanoseconds - start
          precondition(sum == rounds * payload.count)
          return Double(elapsed) / Double(rounds)
        }
      }
    }
    _ = cycle(packets: 8, held: 4)
    let small = cycle(packets: 8, held: 4)
    let large = cycle(packets: 4096, held: 4000)
    print("message ring: \(small) ns per hold and release with 4 held, \(large) ns with 4000 held")
    XCTAssertLessThan(large, small * 4 + 200)
  }

  /// A registration, its fill and its collected completion cost the same
  /// with thousands of other destinations registered.
  func testADirectFillDoesNotCostMoreAmongManyDestinations() {
    func cycle(capacity: Int, registered: Int) -> Double {
      withDirect(capacity: capacity) { list in
        // The standing destinations hold every message whole; the oldest
        // takes each one and is registered again behind the others.
        for token in 1...UInt64(registered) { precondition(list.post(token: token, capacity: 2048)) }
        let rounds = 400_000
        var filled = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<rounds {
          var taken: UInt64 = 0
          precondition(
            list.complete(length: 1200, origin: origin(3)) { token, bytes in
              taken = token
              filled &+= bytes
              return true
            })
          precondition(list.takeCompletion(token: taken) != nil)
          precondition(list.post(token: taken, capacity: 2048))
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        precondition(filled == rounds * 1200)
        return Double(elapsed) / Double(rounds)
      }
    }
    _ = cycle(capacity: 8, registered: 4)
    let few = cycle(capacity: 8, registered: 4)
    let many = cycle(capacity: 4096, registered: 4000)
    print("direct receive: \(few) ns per fill among 4 destinations, \(many) ns among 4000")
    XCTAssertLessThan(many, few * 4 + 200)
  }
}
