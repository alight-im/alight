import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Fixed listener-chain behavior (decision NET-142): registration order is
/// exact within each port, removal is stable at head, middle and tail, chains
/// of other ports are never visited, and churn reuses fixed memory without
/// changing those facts.
final class PumpListenerChainTests: XCTestCase {
  private func withChains<R>(
    capacity: Int, _ body: (PumpListenerChains, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0xdead_beef, count: PumpListenerChains.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(PumpListenerChains(formatting: storage, capacity: capacity)!, storage)
    }
  }

  private func chain(_ chains: PumpListenerChains, port: UInt16) -> [UInt64] {
    var result: [UInt64] = []
    var cursor = chains.head(forPort: port)
    while let id = cursor {
      result.append(id)
      cursor = chains.next(after: id)
    }
    return result
  }

  func testAppendTraverseAndRemoveInRegistrationOrder() {
    withChains(capacity: 8) { chains, storage in
      XCTAssertTrue(chains.append(11, port: 80))
      XCTAssertTrue(chains.append(22, port: 80))
      XCTAssertTrue(chains.append(33, port: 80))
      XCTAssertTrue(chains.append(44, port: 443))
      XCTAssertEqual(chain(chains, port: 80), [11, 22, 33])
      XCTAssertEqual(chain(chains, port: 443), [44])
      XCTAssertNil(chains.head(forPort: 53))
      XCTAssertEqual(chains.chainedPortCount, 2)

      XCTAssertTrue(chains.remove(22))
      XCTAssertEqual(chain(chains, port: 80), [11, 33])
      XCTAssertTrue(chains.remove(11))
      XCTAssertEqual(chain(chains, port: 80), [33])
      XCTAssertTrue(chains.append(55, port: 80))
      XCTAssertEqual(chain(chains, port: 80), [33, 55])
      XCTAssertTrue(chains.remove(55))
      XCTAssertTrue(chains.remove(33))
      XCTAssertNil(chains.head(forPort: 80))
      XCTAssertEqual(chain(chains, port: 443), [44])
      XCTAssertEqual(chains.chainedPortCount, 1)

      let attached = PumpListenerChains(attaching: storage)
      XCTAssertNotNil(attached)
      XCTAssertEqual(attached.map { chain($0, port: 443) }, [44])
    }
  }

  func testCapacityAndIdempotentSamePortInsert() {
    withChains(capacity: 2) { chains, _ in
      XCTAssertTrue(chains.append(1, port: 7))
      XCTAssertTrue(chains.append(2, port: 8))
      XCTAssertFalse(chains.append(3, port: 9), "fixed listener memory is full")
      XCTAssertFalse(chains.contains(3))
      XCTAssertTrue(chains.append(2, port: 8), "same-port reinsertion is idempotent")
      XCTAssertFalse(chains.append(2, port: 9), "rebinding must remove the old node first")
      XCTAssertEqual(chain(chains, port: 8), [2])
      XCTAssertTrue(chains.remove(1))
      XCTAssertTrue(chains.append(3, port: 9))
      XCTAssertEqual(chain(chains, port: 9), [3])
    }
  }

  func testChurnAgreesWithIntrusiveListOracle() {
    withChains(capacity: 32) { chains, _ in
      var oracle: [UInt16: [UInt64]] = [:]
      var live: [UInt64: UInt16] = [:]
      var state: UInt64 = 0x1234_5678_9abc_def0
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      for round in 0..<10_000 {
        if live.isEmpty || random() % 3 != 0 {
          if live.count < 32 {
            let id = UInt64(round + 1)
            let port = UInt16(truncatingIfNeeded: random() % 11)
            XCTAssertTrue(chains.append(id, port: port))
            live[id] = port
            oracle[port, default: []].append(id)
          }
        } else {
          let victimIndex = Int(random() % UInt64(live.count))
          let victim = Array(live.keys)[victimIndex]
          let port = live[victim]!
          XCTAssertTrue(chains.remove(victim))
          live[victim] = nil
          oracle[port]!.removeAll { $0 == victim }
          if oracle[port]!.isEmpty { oracle[port] = nil }
        }
        XCTAssertEqual(chains.count, live.count)
        XCTAssertEqual(chains.chainedPortCount, oracle.count)
      }
      for port in 0..<UInt16(11) {
        XCTAssertEqual(chain(chains, port: port), oracle[port] ?? [])
      }
    }
  }

  func testMovePreservesEveryChainExactly() {
    withChains(capacity: 5) { chains, _ in
      for item in [(1, 80), (2, 80), (3, 443), (4, 80), (5, 443)] {
        XCTAssertTrue(chains.append(UInt64(item.0), port: UInt16(item.1)))
      }
      XCTAssertTrue(chains.remove(2))
      var largerWords = [UInt64](
        repeating: 0, count: PumpListenerChains.storageWords(capacity: 7)!)
      largerWords.withUnsafeMutableBufferPointer { storage in
        let larger = PumpListenerChains(formatting: storage, capacity: 7)!
        XCTAssertTrue(chains.move(into: larger))
        XCTAssertEqual(chains.count, 0)
        XCTAssertEqual(chain(larger, port: 80), [1, 4])
        XCTAssertEqual(chain(larger, port: 443), [3, 5])
      }
    }
  }

  func testTryAddListenerHonestlyRefusesBeyondFixedGeometry() {
    func listener() -> TcpListener {
      TcpListener(
        serverEntitled: true, local: [192, 0, 2, 2], port: 999, interface: 1, epoch: 1,
        backlog: 1, receiveBytes: 4096)!
    }
    let pump = NetPump(capacity: 2, listenerCapacity: 1)
    XCTAssertNotNil(pump.tryAddListener(listener()))
    XCTAssertNil(pump.tryAddListener(listener()), "the second listener exceeds explicit geometry")
  }
}
