import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Fixed raw-chain behavior (decision NET-152): the exact/wildcard
/// protocol and local buckets merge in original registration order,
/// replacement retains its ordinal, removal is stable at head, middle and
/// tail, and unrelated taps never enter a packet's traversal.
final class PumpRawChainTests: XCTestCase {
  private func withChains<R>(
    capacity: Int, _ body: (PumpRawChains, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0xdead_beef, count: PumpRawChains.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(PumpRawChains(formatting: storage, capacity: capacity, key: (3, 5))!, storage)
    }
  }

  private func candidates(
    _ chains: PumpRawChains, v6: Bool = false, proto: UInt8, interface: UInt32 = 5,
    epoch: UInt64 = 9, destination: NetAddress
  ) -> [UInt64] {
    var result: [UInt64] = []
    chains.forEachCandidate(
      v6: v6, protocolNumber: proto, interface: interface, epoch: epoch,
      destination: destination
    ) { result.append($0) }
    return result
  }

  private let exactLocal = NetAddress(v4: 0xc000_0202)  // 192.0.2.2
  private let wildcard = NetAddress(v4: 0)

  private func insert(
    _ chains: PumpRawChains, _ id: UInt64, proto: UInt8, order: UInt64,
    local: NetAddress? = nil, interface: UInt32 = 5, epoch: UInt64 = 9
  ) -> Bool {
    let address = local ?? wildcard
    return chains.insert(
      id, v6: false, protocolNumber: proto, interface: interface, epoch: epoch,
      local: address, order: order)
  }

  func testFourBucketMergeIsRegistrationOrder() {
    withChains(capacity: 8) { chains, _ in
      // Insertion order deliberately interleaves the four buckets; the
      // traversal must merge them by ordinal, not by bucket.
      XCTAssertTrue(insert(chains, 11, proto: 99, order: 1, local: exactLocal))
      XCTAssertTrue(insert(chains, 12, proto: 0, order: 2, local: wildcard))
      XCTAssertTrue(insert(chains, 13, proto: 99, order: 3, local: wildcard))
      XCTAssertTrue(insert(chains, 14, proto: 0, order: 4, local: exactLocal))
      XCTAssertTrue(insert(chains, 15, proto: 98, order: 5, local: exactLocal))
      XCTAssertEqual(chains.chainedKeyCount, 5)
      XCTAssertEqual(
        candidates(chains, proto: 99, destination: exactLocal), [11, 12, 13, 14],
        "exact input merges every matching bucket in registration order")
      // Protocol 98 matches only its exact chain and the two wildcard
      // protocol buckets.
      XCTAssertEqual(
        candidates(chains, proto: 98, destination: exactLocal), [12, 14, 15])
      // A destination no exact local chain binds skips the exact-local
      // buckets entirely.
      XCTAssertEqual(
        candidates(chains, proto: 99, destination: NetAddress(v4: 0xc000_0203)), [12, 13])
    }
  }

  func testReplacementRetainsOrdinalAcrossKeys() {
    withChains(capacity: 8) { chains, _ in
      XCTAssertTrue(insert(chains, 11, proto: 99, order: 1, local: exactLocal))
      XCTAssertTrue(insert(chains, 12, proto: 99, order: 2, local: exactLocal))
      // Reinsert 11 under another key with its original ordinal, exactly
      // as the pump's replacement path does: it sorts before 12 still.
      XCTAssertTrue(chains.remove(11))
      XCTAssertTrue(insert(chains, 11, proto: 0, order: 1, local: wildcard))
      XCTAssertEqual(candidates(chains, proto: 99, destination: exactLocal), [11, 12])
    }
  }

  func testRemovalAtHeadMiddleTailAndChurn() {
    withChains(capacity: 8) { chains, storage in
      XCTAssertTrue(insert(chains, 1, proto: 99, order: 1))
      XCTAssertTrue(insert(chains, 2, proto: 99, order: 2))
      XCTAssertTrue(insert(chains, 3, proto: 99, order: 3))
      XCTAssertEqual(chains.chainedKeyCount, 1)
      XCTAssertTrue(chains.remove(2))
      XCTAssertEqual(candidates(chains, proto: 99, destination: wildcard), [1, 3])
      XCTAssertTrue(chains.remove(1))
      XCTAssertEqual(candidates(chains, proto: 99, destination: wildcard), [3])
      XCTAssertTrue(chains.remove(3))
      XCTAssertEqual(chains.chainedKeyCount, 0, "an empty chain drops its exact key")
      XCTAssertFalse(chains.contains(1))
      // Reuse after full drain formats identically behaved storage.
      XCTAssertTrue(insert(chains, 4, proto: 99, order: 4))
      XCTAssertEqual(candidates(chains, proto: 99, destination: wildcard), [4])
      let attached = PumpRawChains(attaching: storage)
      XCTAssertNotNil(attached)
      XCTAssertEqual(attached.map { candidates($0, proto: 99, destination: wildcard) }, [4])
    }
  }

  func testCapacityRefusesWithoutDisturbance() {
    withChains(capacity: 2) { chains, _ in
      XCTAssertTrue(insert(chains, 1, proto: 99, order: 1))
      XCTAssertTrue(insert(chains, 2, proto: 98, order: 2))
      XCTAssertFalse(insert(chains, 3, proto: 97, order: 3))
      XCTAssertFalse(chains.contains(3))
      XCTAssertFalse(chains.insert(1, v6: false, protocolNumber: 96, interface: 5, epoch: 9,
        local: wildcard, order: 4), "a live id is never re-registered")
      XCTAssertTrue(chains.canInsert(1), "a live id can always be replaced")
      XCTAssertFalse(chains.canInsert(4))
      XCTAssertTrue(chains.remove(2))
      XCTAssertTrue(insert(chains, 3, proto: 97, order: 3))
      XCTAssertEqual(candidates(chains, proto: 97, destination: wildcard), [3])
    }
  }

  func testInterfaceEpochAndFamilyAreExactKeyFacts() {
    withChains(capacity: 8) { chains, _ in
      XCTAssertTrue(insert(chains, 1, proto: 99, order: 1, interface: 5, epoch: 9))
      XCTAssertTrue(insert(chains, 2, proto: 99, order: 2, interface: 6, epoch: 9))
      XCTAssertTrue(insert(chains, 3, proto: 99, order: 3, interface: 5, epoch: 10))
      XCTAssertEqual(
        candidates(chains, proto: 99, interface: 5, epoch: 9, destination: wildcard), [1])
      XCTAssertEqual(
        candidates(chains, proto: 99, interface: 6, epoch: 9, destination: wildcard), [2])
      XCTAssertEqual(
        candidates(chains, proto: 99, interface: 5, epoch: 10, destination: wildcard), [3])
      // IPv6 input never matches IPv4 chains.
      XCTAssertEqual(
        candidates(chains, v6: true, proto: 99, destination: NetAddress(v6High: 0, low: 0)),
        [])
    }
  }

  func testChurnAgreesWithIndependentOracle() {
    struct Key: Hashable {
      var proto: UInt8
      var interface: UInt32
      var epoch: UInt64
      var localHigh: UInt64
    }
    withChains(capacity: 32) { chains, _ in
      var oracle: [Key: [(order: UInt64, id: UInt64)]] = [:]
      var live: [UInt64: (key: Key, order: UInt64)] = [:]
      var state: UInt64 = 0x4d59_5df4_d0f3_3173
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      var nextOrder: UInt64 = 0
      for round in 0..<20_000 {
        if live.isEmpty || random() % 3 != 0 {
          if live.count < 32 {
            let id = UInt64(round + 1)
            nextOrder += 1
            let key = Key(
              proto: UInt8(random() % 4), interface: UInt32(5 + random() % 2),
              epoch: 9 + random() % 2, localHigh: (random() % 3) << 32)
            let local = NetAddress(v6High: key.localHigh, low: 0)
            XCTAssertTrue(
              chains.insert(
                id, v6: true, protocolNumber: key.proto, interface: key.interface,
                epoch: key.epoch, local: local, order: nextOrder))
            live[id] = (key, nextOrder)
            oracle[key, default: []].append((nextOrder, id))
          }
        } else {
          let victim = Array(live.keys)[Int(random() % UInt64(live.count))]
          let shape = live[victim]!
          XCTAssertTrue(chains.remove(victim))
          live[victim] = nil
          oracle[shape.key]?.removeAll { $0.id == victim }
          if oracle[shape.key]?.isEmpty == true { oracle[shape.key] = nil }
        }
        if round % 977 == 0 {
          // Probe a sample of keys: the chain order inside one exact key
          // is ordinal order, and keys never gain or lose members.
          for (key, entries) in oracle {
            var result: [UInt64] = []
            chains.forEachCandidate(
              v6: true, protocolNumber: key.proto, interface: key.interface,
              epoch: key.epoch, destination: NetAddress(v6High: key.localHigh, low: 0)
            ) { result.append($0) }
            let sorted = entries.sorted { $0.order < $1.order }.map(\.id)
            // The traversal adds wildcard-protocol and wildcard-local
            // buckets; filtering the oracle expectation is the inverse
            // merge, so compare only that every exact-bucket member
            // appears in order as a subsequence.
            var index = 0
            for id in result where index < sorted.count && id == sorted[index] {
              index += 1
            }
            XCTAssertEqual(index, sorted.count, "exact chain order broken at round \(round)")
          }
        }
      }
    }
  }

  func testMovePreservesEveryChain() {
    withChains(capacity: 4) { chains, _ in
      var largerWords = [UInt64](
        repeating: 0, count: PumpRawChains.storageWords(capacity: 8)!)
      largerWords.withUnsafeMutableBufferPointer { storage in
        let other = PumpRawChains(formatting: storage, capacity: 8, key: (7, 11))!
        XCTAssertTrue(insert(chains, 1, proto: 99, order: 1, local: exactLocal))
        XCTAssertTrue(insert(chains, 2, proto: 0, order: 2))
        XCTAssertTrue(insert(chains, 3, proto: 99, order: 3))
        XCTAssertTrue(insert(chains, 4, proto: 99, order: 4, local: exactLocal))
        XCTAssertTrue(chains.move(into: other))
        XCTAssertEqual(chains.count, 0)
        XCTAssertEqual(other.count, 4)
        XCTAssertEqual(
          candidates(other, proto: 99, destination: exactLocal), [1, 2, 3, 4])
        XCTAssertEqual(other.order(of: 2), 2)
      }
    }
  }
}

final class PumpRawChainBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testCandidateWalkCostDoesNotGrowWithUnrelatedTaps() {
    func measure(taps: Int) -> UInt64 {
      var words = [UInt64](
        repeating: 0, count: PumpRawChains.storageWords(capacity: taps)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let chains = PumpRawChains(formatting: storage, capacity: taps, key: (3, 5))!
        // One exact-match tap plus `taps - 1` unrelated ones bound to
        // distinct locals of the same protocol and interface.
        let exact = NetAddress(v4: 0xc000_0202)
        XCTAssertTrue(
          chains.insert(
            1, v6: false, protocolNumber: 99, interface: 5, epoch: 9, local: exact, order: 1))
        for n in 2..<UInt64(taps + 1) {
          let local = NetAddress(v4: UInt32(truncatingIfNeeded: 0x0a00_0000 + n))
          XCTAssertTrue(
            chains.insert(
              n, v6: false, protocolNumber: 99, interface: 5, epoch: 9, local: local, order: n))
        }
        var best = UInt64.max
        var held: UInt64 = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for _ in 0..<100_000 {
            chains.forEachCandidate(
              v6: false, protocolNumber: 99, interface: 5, epoch: 9, destination: exact
            ) { held &+= $0 }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(held, 100_000 * 5, "exactly the one matching tap is visited")
        return best
      }
    }
    let sparse = measure(taps: 64)
    let dense = measure(taps: 16_384)
    print("raw-chain sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 12, "raw candidate walks grew from \(sparse) to \(dense) ns with taps held")
  }
}
