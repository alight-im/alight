import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The allocation-free forms of decision NET-036 that keep their state in
/// owner-supplied words: the map itself, and the token counts, accept list
/// and coupled congestion state built on that discipline.
final class WordMapTests: XCTestCase {
  private func withWords<R>(_ count: Int, _ body: (UnsafeMutableBufferPointer<UInt64>) -> R) -> R {
    var words = [UInt64](repeating: 0xdead_beef, count: count)
    return words.withUnsafeMutableBufferPointer { body($0) }
  }

  func testAgreesWithADictionaryThroughInsertionsAndRemovals() {
    let capacity = 300
    withWords(WordMap.storageWords(capacity: capacity, valueWords: 2)!) { storage in
      let map = WordMap(formatting: storage, capacity: capacity, valueWords: 2)!
      var oracle: [UInt64: (UInt64, UInt64)] = [:]
      var state: UInt64 = 0x1234_5678
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      for _ in 0..<60_000 {
        // A small key space, so keys collide, repeat and are removed often.
        let key = random() % 700
        if random() % 3 == 0 {
          XCTAssertEqual(map.remove(key), oracle.removeValue(forKey: key) != nil)
        } else if let position = map.insert(key) {
          XCTAssertEqual(map.key(at: position), key)
          if oracle[key] == nil {
            // A new key starts with zero values.
            XCTAssertEqual(map[position, 0], 0)
            XCTAssertEqual(map[position, 1], 0)
          }
          let value = (random(), random())
          map[position, 0] = value.0
          map[position, 1] = value.1
          oracle[key] = value
        } else {
          // Refused only for a new key in a full map.
          XCTAssertNil(oracle[key])
          XCTAssertEqual(oracle.count, capacity)
        }
        XCTAssertEqual(map.count, oracle.count)
      }
      for key in 0..<UInt64(700) {
        guard let expected = oracle[key] else {
          XCTAssertNil(map.position(of: key))
          continue
        }
        guard let position = map.position(of: key) else { return XCTFail("lost key \(key)") }
        XCTAssertEqual(map[position, 0], expected.0)
        XCTAssertEqual(map[position, 1], expected.1)
      }
    }
  }

  func testRefusesStorageTooShortAndHeadersThatDoNotFit() {
    let needed = WordMap.storageWords(capacity: 10, valueWords: 1)!
    withWords(needed) { storage in
      let short = UnsafeMutableBufferPointer(rebasing: storage[..<(needed - 1)])
      XCTAssertNil(WordMap(formatting: short, capacity: 10, valueWords: 1))
      // Never formatted: the words do not describe a map.
      XCTAssertNil(WordMap(attaching: storage))
      XCTAssertNotNil(WordMap(formatting: storage, capacity: 10, valueWords: 1))
      XCTAssertNotNil(WordMap(attaching: storage))
      // A formatted map seen through storage that lost its tail.
      XCTAssertNil(WordMap(attaching: short))
    }
    XCTAssertNil(WordMap.storageWords(capacity: 0, valueWords: 1))
    XCTAssertNil(WordMap.storageWords(capacity: 1, valueWords: -1))
    XCTAssertNil(WordMap.storageWords(capacity: WordMap.capacityLimit + 1, valueWords: 1))
  }

  func testAFullMapMovesIntoLargerStorageWithEveryValue() {
    withWords(WordMap.storageWords(capacity: 8, valueWords: 1)!) { small in
      withWords(WordMap.storageWords(capacity: 16, valueWords: 1)!) { large in
        let map = WordMap(formatting: small, capacity: 8, valueWords: 1)!
        for key in 0..<UInt64(8) { map[map.insert(key * 1000)!, 0] = key + 7 }
        XCTAssertNil(map.insert(9999))
        // Still takes a key it already holds.
        XCTAssertNotNil(map.insert(3000))
        let other = WordMap(formatting: large, capacity: 16, valueWords: 1)!
        XCTAssertFalse(map.move(into: map))
        XCTAssertTrue(map.move(into: other))
        XCTAssertEqual(map.count, 0)
        XCTAssertNil(map.position(of: 3000))
        for key in 0..<UInt64(8) {
          XCTAssertEqual(other.position(of: key * 1000).map { other[$0, 0] }, key + 7)
        }
        XCTAssertNotNil(other.insert(9999))
        // A map that holds something is not a destination.
        XCTAssertNotNil(map.insert(1))
        XCTAssertFalse(map.move(into: other))
        XCTAssertEqual(map.count, 1)
      }
    }
    // Different value widths do not move.
    withWords(WordMap.storageWords(capacity: 4, valueWords: 1)!) { a in
      withWords(WordMap.storageWords(capacity: 4, valueWords: 2)!) { b in
        let one = WordMap(formatting: a, capacity: 4, valueWords: 1)!
        let two = WordMap(formatting: b, capacity: 4, valueWords: 2)!
        _ = one.insert(5)
        XCTAssertFalse(one.move(into: two))
        XCTAssertTrue(one.contains(5))
      }
    }
  }

  func testTokenCountsHoldATokenUntilItsLastOwnerReleases() {
    withWords(MultipathTokenCounts.storageWords(capacity: 2)!) { small in
      withWords(MultipathTokenCounts.storageWords(capacity: 8)!) { large in
        let counts = MultipathTokenCounts(formatting: small, capacity: 2)!
        XCTAssertTrue(counts.reserve(7))
        XCTAssertTrue(counts.reserve(7))
        XCTAssertTrue(counts.reserve(0))
        // Full for a new token, not for another owner of a held one.
        XCTAssertFalse(counts.reserve(9))
        XCTAssertTrue(counts.reserve(0))
        XCTAssertFalse(counts.contains(9))
        let grown = MultipathTokenCounts(formatting: large, capacity: 8)!
        XCTAssertTrue(counts.move(into: grown))
        XCTAssertFalse(counts.contains(7))
        XCTAssertTrue(grown.reserve(9))
        grown.release(7)
        XCTAssertTrue(grown.contains(7))
        grown.release(7)
        XCTAssertFalse(grown.contains(7))
        grown.release(0)
        grown.release(0)
        XCTAssertFalse(grown.contains(0))
        XCTAssertTrue(grown.contains(9))
        XCTAssertEqual(grown.count, 1)
        XCTAssertNotNil(MultipathTokenCounts(attaching: large))
      }
    }
  }

  private func streams(_ list: AcceptList) -> [UInt64] {
    var result: [UInt64] = []
    var cursor = list.oldest
    while let stream = cursor {
      result.append(stream.connection)
      cursor = list.next(after: stream.connection)
    }
    return result
  }

  func testAFullAcceptListRefusesAndMovesKeepingBothOrders() {
    withWords(AcceptList.storageWords(capacity: 4)!) { small in
      withWords(AcceptList.storageWords(capacity: 8)!) { large in
        let list = AcceptList(formatting: small, capacity: 4)!
        XCTAssertTrue(list.append(connection: 10, listener: 1))
        XCTAssertTrue(list.append(connection: 20, listener: 2))
        XCTAssertTrue(list.append(connection: 11, listener: 1))
        XCTAssertTrue(list.append(connection: 21, listener: 2))
        XCTAssertFalse(list.append(connection: 12, listener: 1))
        // A stream that already waits is not refused, and is not added twice.
        XCTAssertTrue(list.append(connection: 20, listener: 2))
        XCTAssertEqual(streams(list), [10, 20, 11, 21])
        // Room freed by a removal is reused.
        XCTAssertTrue(list.remove(connection: 20))
        XCTAssertFalse(list.remove(connection: 20))
        XCTAssertTrue(list.append(connection: 12, listener: 1))
        XCTAssertEqual(streams(list), [10, 11, 21, 12])

        let grown = AcceptList(formatting: large, capacity: 8)!
        XCTAssertTrue(list.move(into: grown))
        XCTAssertEqual(list.count, 0)
        XCTAssertNil(list.oldest)
        XCTAssertEqual(streams(grown), [10, 11, 21, 12])
        XCTAssertEqual(grown.count(listener: 1), 3)
        XCTAssertEqual(grown.listener(of: 21), 2)
        XCTAssertTrue(grown.append(connection: 22, listener: 2))
        XCTAssertEqual(grown.take(listener: 2), 21)
        XCTAssertEqual(grown.take(listener: 2), 22)
        XCTAssertNil(grown.take(listener: 2))
        XCTAssertEqual(grown.take()?.connection, 10)
        XCTAssertEqual(streams(grown), [11, 12])
        // An occupied list is not a destination; nothing moves.
        XCTAssertTrue(list.append(connection: 99, listener: 9))
        XCTAssertFalse(list.move(into: grown))
        XCTAssertEqual(list.count, 1)

        let needed = AcceptList.storageWords(capacity: 8)!
        XCTAssertNotNil(AcceptList(attaching: large))
        XCTAssertNil(
          AcceptList(attaching: UnsafeMutableBufferPointer(rebasing: large[..<(needed - 1)])))
      }
    }
  }

  func testCouplingRefusesASubflowItsStorageCannotHold() {
    var storage = [LiaPath](repeating: LiaPath(), count: 2)
    storage.withUnsafeMutableBufferPointer { paths in
      var lia = LiaCoupling()
      XCTAssertTrue(lia.addSubflow(1, mss: 1460, in: paths))
      XCTAssertTrue(lia.addSubflow(2, mss: 1460, in: paths))
      XCTAssertFalse(lia.addSubflow(3, mss: 1460, in: paths))
      // Already present: accepted without growing.
      XCTAssertTrue(lia.addSubflow(2, mss: 1460, in: paths))
      XCTAssertEqual(lia.subflowCount, 2)
      XCTAssertNil(lia.cwnd(3, in: paths))
      // A departure makes room, and the one that stays keeps its window.
      XCTAssertTrue(lia.acknowledge(2, bytesAcked: 1460, in: paths))
      let kept = lia.cwnd(2, in: paths)
      lia.removeSubflow(1, in: paths)
      XCTAssertTrue(lia.addSubflow(3, mss: 1200, in: paths))
      XCTAssertEqual(lia.cwnd(2, in: paths), kept)
      XCTAssertNotNil(lia.cwnd(3, in: paths))
      XCTAssertNil(lia.cwnd(1, in: paths))
    }
  }
}

/// A lookup, insertion or removal probes a short run whatever the map
/// holds: its cost must not grow with the number of keys.
final class WordMapBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testOperationCostDoesNotGrowWithTheKeysHeld() {
    func measure(keys: Int) -> UInt64 {
      let capacity = keys + 1
      var words = [UInt64](
        repeating: 0, count: WordMap.storageWords(capacity: capacity, valueWords: 1)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let map = WordMap(formatting: storage, capacity: capacity, valueWords: 1)!
        // Sequential keys: the hash, not the key order, must spread them.
        for key in 0..<UInt64(keys) { _ = map.insert(key) }
        let rounds = 200_000
        var best = UInt64.max
        var found = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<rounds {
            let fresh = UInt64(keys) + UInt64(round)
            if let position = map.insert(fresh) { map[position, 0] = fresh }
            if map.contains(UInt64(round % keys)) { found += 1 }
            _ = map.remove(fresh)
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(found, rounds * 5)
        XCTAssertEqual(map.count, keys)
        return best
      }
    }
    let sparse = measure(keys: 1_000)
    let dense = measure(keys: 2_000_000)
    print("word-map sparse=\(sparse)ns dense=\(dense)ns per-round=\(dense / 200_000)ns")
    // The dense map is far larger than the cache, so each probe may miss;
    // a scan would be thousands of times slower, not a small factor.
    XCTAssertLessThanOrEqual(
      dense, sparse * 12, "map operations grew from \(sparse) to \(dense) ns with the keys held")
  }

  func testTokenReservationCostDoesNotGrowWithTheTokensHeld() {
    func measure(tokens: UInt32) -> UInt64 {
      let capacity = Int(tokens) + 1
      var words = [UInt64](
        repeating: 0, count: MultipathTokenCounts.storageWords(capacity: capacity)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let counts = MultipathTokenCounts(formatting: storage, capacity: capacity)!
        for token in 0..<tokens { _ = counts.reserve(token &* 2_654_435_761) }
        let rounds: UInt32 = 200_000
        var best = UInt64.max
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<rounds {
            let token = (round % tokens) &* 2_654_435_761
            _ = counts.reserve(token)
            _ = counts.contains(token)
            counts.release(token)
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(counts.count, Int(tokens))
        return best
      }
    }
    let sparse = measure(tokens: 1_000)
    let dense = measure(tokens: 2_000_000)
    print("token-counts sparse=\(sparse)ns dense=\(dense)ns per-round=\(dense / 200_000)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 12, "reservation grew from \(sparse) to \(dense) ns with the tokens held")
  }
}
