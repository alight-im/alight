import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Fixed MP_JOIN receiver-token chains (decision NET-162). The oracle is a
/// dictionary of token candidate arrays; the fixed table must preserve exact
/// registration order because ambiguous collisions are resolution evidence.
final class PumpJoinTokensTests: XCTestCase {
  private func withTable<R>(capacity: Int, _ body: (PumpJoinTokens) -> R) -> R {
    var words = [UInt64](repeating: 0, count: PumpJoinTokens.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(PumpJoinTokens(formatting: $0, capacity: capacity)!)
    }
  }

  private func ids(_ table: PumpJoinTokens, token: UInt32) -> [UInt64] {
    var out: [UInt64] = []
    table.forEach(token: token) { out.append($0) }
    return out
  }

  func testLookupWalksOnlyTheExactToken() {
    withTable(capacity: 16) { table in
      XCTAssertTrue(table.insert(1, token: 100))
      XCTAssertTrue(table.insert(2, token: 101))
      XCTAssertTrue(table.insert(3, token: 100))
      XCTAssertEqual(ids(table, token: 100), [1, 3])
      XCTAssertEqual(ids(table, token: 101), [2])
      XCTAssertEqual(ids(table, token: 102), [])
    }
  }

  func testCollidingTokensRetainEveryCandidateInRegistrationOrder() {
    withTable(capacity: 16) { table in
      XCTAssertTrue(table.insert(5, token: 7))
      XCTAssertTrue(table.insert(6, token: 7))
      XCTAssertTrue(table.insert(7, token: 7))
      XCTAssertEqual(ids(table, token: 7), [5, 6, 7])
      XCTAssertEqual(table.count, 3)
      XCTAssertEqual(table.chainedTokenCount, 1)
    }
  }

  func testRemovalPreservesChainOrderOfTheSurvivors() {
    withTable(capacity: 16) { table in
      for id: UInt64 in 1...5 {
        XCTAssertTrue(table.insert(id, token: 9))
      }
      XCTAssertTrue(table.remove(2))
      XCTAssertTrue(table.remove(4))
      XCTAssertEqual(ids(table, token: 9), [1, 3, 5])
      XCTAssertTrue(table.remove(1))
      XCTAssertTrue(table.remove(3))
      XCTAssertTrue(table.remove(5))
      XCTAssertEqual(ids(table, token: 9), [])
      XCTAssertEqual(table.chainedTokenCount, 0, "an empty chain releases its token entry")
    }
  }

  func testRemovalOfHeadMiddleAndTail() {
    withTable(capacity: 16) { table in
      XCTAssertTrue(table.insert(1, token: 3))
      XCTAssertTrue(table.insert(2, token: 3))
      XCTAssertTrue(table.insert(3, token: 3))
      XCTAssertTrue(table.remove(1))
      XCTAssertEqual(ids(table, token: 3), [2, 3])
      XCTAssertTrue(table.remove(3))
      XCTAssertEqual(ids(table, token: 3), [2])
      XCTAssertTrue(table.remove(2))
      XCTAssertEqual(table.count, 0)
      XCTAssertFalse(table.remove(2))
    }
  }

  func testDuplicateAndZeroIdsAreRefused() {
    withTable(capacity: 4) { table in
      XCTAssertTrue(table.insert(1, token: 5))
      XCTAssertFalse(table.insert(1, token: 5))
      XCTAssertFalse(table.insert(0, token: 5))
      XCTAssertEqual(table.count, 1)
    }
  }

  func testFullGeometryRefusesWithoutCorrupting() {
    withTable(capacity: 2) { table in
      XCTAssertTrue(table.insert(1, token: 10))
      XCTAssertTrue(table.insert(2, token: 11))
      XCTAssertFalse(table.insert(3, token: 12))
      XCTAssertFalse(table.canInsert(3))
      XCTAssertEqual(ids(table, token: 10), [1])
      XCTAssertEqual(ids(table, token: 11), [2])
      XCTAssertEqual(ids(table, token: 12), [])
    }
  }

  func testTokenOfRegisteredId() {
    withTable(capacity: 8) { table in
      XCTAssertTrue(table.insert(9, token: 0xf000_0001))
      XCTAssertEqual(table.token(of: 9), 0xf000_0001)
      XCTAssertNil(table.token(of: 10))
    }
  }

  func testZeroTokenIsAnExactKey() {
    withTable(capacity: 8) { table in
      XCTAssertTrue(table.insert(4, token: 0))
      XCTAssertTrue(table.insert(5, token: 1))
      XCTAssertEqual(ids(table, token: 0), [4])
      XCTAssertEqual(table.first(token: 0), 4)
      XCTAssertEqual(table.chainedTokenCount, 2)
    }
  }

  func testFirstMatchesForEachHead() {
    withTable(capacity: 8) { table in
      XCTAssertTrue(table.insert(4, token: 8))
      XCTAssertTrue(table.insert(5, token: 8))
      XCTAssertEqual(table.first(token: 8), 4)
      XCTAssertNil(table.first(token: 9))
    }
  }

  func testAgreesWithADictionaryThroughChurn() {
    withTable(capacity: 64) { table in
      var oracle: [UInt64: UInt32] = [:]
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
          let token = UInt32(next() % 8)
          XCTAssertTrue(table.insert(id, token: token))
          liveIds.append(id)
          oracle[id] = token
        } else if let victim = liveIds.first {
          XCTAssertTrue(table.remove(victim))
          liveIds.removeFirst()
          oracle.removeValue(forKey: victim)
        }
        for token in UInt32(0)..<UInt32(8) {
          let expected = liveIds.filter { oracle[$0] == token }
          XCTAssertEqual(ids(table, token: token), expected)
        }
      }
    }
  }

  func testAttachReadsFormattedStorage() {
    var words = [UInt64](repeating: 0, count: PumpJoinTokens.storageWords(capacity: 8)!)
    words.withUnsafeMutableBufferPointer { storage in
      let formatted = PumpJoinTokens(formatting: storage, capacity: 8)!
      XCTAssertTrue(formatted.insert(3, token: 30))
      let attached = PumpJoinTokens(attaching: storage)!
      XCTAssertEqual(ids(attached, token: 30), [3])
      XCTAssertEqual(attached.count, 1)
      XCTAssertEqual(attached.capacity, 8)
    }
  }

  func testRemoveAllDropsEveryChain() {
    withTable(capacity: 8) { table in
      XCTAssertTrue(table.insert(1, token: 1))
      XCTAssertTrue(table.insert(2, token: 2))
      table.removeAll()
      XCTAssertEqual(table.count, 0)
      XCTAssertEqual(table.chainedTokenCount, 0)
      XCTAssertEqual(ids(table, token: 1), [])
    }
  }
}
