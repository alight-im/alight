import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class PumpSessionKeysTests: XCTestCase {
  private func withTable<R>(capacity: Int, _ body: (PumpSessionKeys) -> R) -> R {
    var words = [UInt64](repeating: 0, count: PumpSessionKeys.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(PumpSessionKeys(formatting: $0, capacity: capacity)!)
    }
  }

  private func ids(_ table: PumpSessionKeys, localKey: UInt64, peerKey: UInt64) -> [UInt64] {
    var out: [UInt64] = []
    table.forEach(localKey: localKey, peerKey: peerKey) { out.append($0) }
    return out
  }

  func testLookupWalksOnlyTheExactPair() {
    withTable(capacity: 16) { table in
      XCTAssertTrue(table.insert(1, localKey: 100, peerKey: 200))
      XCTAssertTrue(table.insert(2, localKey: 100, peerKey: 201))
      XCTAssertTrue(table.insert(3, localKey: 101, peerKey: 200))
      XCTAssertEqual(ids(table, localKey: 100, peerKey: 200), [1])
      XCTAssertEqual(ids(table, localKey: 100, peerKey: 201), [2])
      XCTAssertEqual(ids(table, localKey: 101, peerKey: 200), [3])
      XCTAssertEqual(ids(table, localKey: 102, peerKey: 200), [])
    }
  }

  func testCollidingPairsRetainEveryCandidateInRegistrationOrder() {
    withTable(capacity: 16) { table in
      XCTAssertTrue(table.insert(5, localKey: 7, peerKey: 9))
      XCTAssertTrue(table.insert(6, localKey: 7, peerKey: 9))
      XCTAssertTrue(table.insert(7, localKey: 7, peerKey: 9))
      XCTAssertEqual(ids(table, localKey: 7, peerKey: 9), [5, 6, 7])
      XCTAssertEqual(table.count, 3)
      XCTAssertEqual(table.chainedKeyCount, 1)
    }
  }

  func testLocalKeyCollisionAcrossPeerKeysKeepsBothExact() {
    withTable(capacity: 16) { table in
      XCTAssertTrue(table.insert(1, localKey: 42, peerKey: 1))
      XCTAssertTrue(table.insert(2, localKey: 42, peerKey: 2))
      XCTAssertEqual(ids(table, localKey: 42, peerKey: 1), [1])
      XCTAssertEqual(ids(table, localKey: 42, peerKey: 2), [2])
      XCTAssertEqual(table.chainedKeyCount, 1)
    }
  }

  func testRemovalPreservesChainOrderOfTheSurvivors() {
    withTable(capacity: 16) { table in
      for id: UInt64 in 1...5 {
        XCTAssertTrue(table.insert(id, localKey: 7, peerKey: 9))
      }
      XCTAssertTrue(table.remove(2))
      XCTAssertTrue(table.remove(4))
      XCTAssertEqual(ids(table, localKey: 7, peerKey: 9), [1, 3, 5])
      XCTAssertTrue(table.remove(1))
      XCTAssertTrue(table.remove(3))
      XCTAssertTrue(table.remove(5))
      XCTAssertEqual(ids(table, localKey: 7, peerKey: 9), [])
      XCTAssertEqual(table.chainedKeyCount, 0, "an empty chain releases its key entry")
    }
  }

  func testRemovalOfHeadMiddleAndTail() {
    withTable(capacity: 16) { table in
      XCTAssertTrue(table.insert(1, localKey: 3, peerKey: 4))
      XCTAssertTrue(table.insert(2, localKey: 3, peerKey: 4))
      XCTAssertTrue(table.insert(3, localKey: 3, peerKey: 4))
      XCTAssertTrue(table.remove(1))
      XCTAssertEqual(ids(table, localKey: 3, peerKey: 4), [2, 3])
      XCTAssertTrue(table.remove(3))
      XCTAssertEqual(ids(table, localKey: 3, peerKey: 4), [2])
      XCTAssertTrue(table.remove(2))
      XCTAssertEqual(table.count, 0)
      XCTAssertFalse(table.remove(2))
    }
  }

  func testDuplicateAndZeroIdsAreRefused() {
    withTable(capacity: 4) { table in
      XCTAssertTrue(table.insert(1, localKey: 5, peerKey: 6))
      XCTAssertFalse(table.insert(1, localKey: 5, peerKey: 6))
      XCTAssertFalse(table.insert(0, localKey: 5, peerKey: 6))
      XCTAssertEqual(table.count, 1)
    }
  }

  func testFullGeometryRefusesWithoutCorrupting() {
    withTable(capacity: 2) { table in
      XCTAssertTrue(table.insert(1, localKey: 10, peerKey: 20))
      XCTAssertTrue(table.insert(2, localKey: 11, peerKey: 21))
      XCTAssertFalse(table.insert(3, localKey: 12, peerKey: 22))
      XCTAssertFalse(table.canInsert(3))
      XCTAssertEqual(ids(table, localKey: 10, peerKey: 20), [1])
      XCTAssertEqual(ids(table, localKey: 11, peerKey: 21), [2])
      XCTAssertEqual(ids(table, localKey: 12, peerKey: 22), [])
    }
  }

  func testKeysOfRegisteredId() {
    withTable(capacity: 8) { table in
      XCTAssertTrue(table.insert(9, localKey: 111, peerKey: 222))
      let pair = table.keys(of: 9)
      XCTAssertEqual(pair?.localKey, 111)
      XCTAssertEqual(pair?.peerKey, 222)
      XCTAssertNil(table.keys(of: 10))
    }
  }

  func testFirstMatchesForEachHead() {
    withTable(capacity: 8) { table in
      XCTAssertTrue(table.insert(4, localKey: 8, peerKey: 8))
      XCTAssertTrue(table.insert(5, localKey: 8, peerKey: 8))
      XCTAssertEqual(table.first(localKey: 8, peerKey: 8), 4)
      XCTAssertNil(table.first(localKey: 8, peerKey: 9))
    }
  }

  func testAgreesWithADictionaryThroughChurn() {
    withTable(capacity: 64) { table in
      var oracle: [UInt64: (localKey: UInt64, peerKey: UInt64)] = [:]
      var random: UInt64 = 99
      func next() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 33
      }
      var liveIds: [UInt64] = []
      for _ in 0..<4_000 {
        if liveIds.count < 64, next() % 3 != 0 || liveIds.isEmpty {
          let id = (next() % 200) + 1
          guard !liveIds.contains(id) else { continue }
          let localKey = next() % 8
          let peerKey = next() % 8
          XCTAssertTrue(table.insert(id, localKey: localKey, peerKey: peerKey))
          liveIds.append(id)
          oracle[id] = (localKey: localKey, peerKey: peerKey)
        } else if let victim = liveIds.first {
          XCTAssertTrue(table.remove(victim))
          liveIds.removeFirst()
          oracle.removeValue(forKey: victim)
        }
        for localKey: UInt64 in 0..<8 {
          for peerKey: UInt64 in 0..<8 {
            let expected = liveIds.filter {
              oracle[$0]?.localKey == localKey && oracle[$0]?.peerKey == peerKey
            }
            XCTAssertEqual(ids(table, localKey: localKey, peerKey: peerKey), expected)
          }
        }
      }
    }
  }

  func testAttachReadsFormattedStorage() {
    var words = [UInt64](repeating: 0, count: PumpSessionKeys.storageWords(capacity: 8)!)
    words.withUnsafeMutableBufferPointer { storage in
      let formatted = PumpSessionKeys(formatting: storage, capacity: 8)!
      XCTAssertTrue(formatted.insert(3, localKey: 30, peerKey: 40))
      let attached = PumpSessionKeys(attaching: storage)!
      XCTAssertEqual(ids(attached, localKey: 30, peerKey: 40), [3])
      XCTAssertEqual(attached.count, 1)
      XCTAssertEqual(attached.capacity, 8)
    }
  }

  func testRemoveAllDropsEveryChain() {
    withTable(capacity: 8) { table in
      XCTAssertTrue(table.insert(1, localKey: 1, peerKey: 1))
      XCTAssertTrue(table.insert(2, localKey: 2, peerKey: 2))
      table.removeAll()
      XCTAssertEqual(table.count, 0)
      XCTAssertEqual(table.chainedKeyCount, 0)
      XCTAssertEqual(ids(table, localKey: 1, peerKey: 1), [])
    }
  }
}
