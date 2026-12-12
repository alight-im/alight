import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Fixed UDP-chain behavior (decision NET-151): registration order is exact
/// within each family+port key, a dual-stack endpoint occupies both chains
/// without sharing their order, removal is stable at head, middle and tail,
/// and unrelated endpoints never enter a packet's traversal.
final class PumpDatagramChainTests: XCTestCase {
  private func withChains<R>(
    capacity: Int, _ body: (PumpDatagramChains, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0xdead_beef, count: PumpDatagramChains.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(PumpDatagramChains(formatting: storage, capacity: capacity)!, storage)
    }
  }

  private func chain(_ chains: PumpDatagramChains, family: IpFamily, port: UInt16) -> [UInt64] {
    var result: [UInt64] = []
    var cursor = chains.head(family: family, port: port)
    while let id = cursor {
      result.append(id)
      cursor = chains.next(after: id, family: family)
    }
    return result
  }

  func testDualStackAppendTraverseAndRemoveInRegistrationOrder() {
    withChains(capacity: 8) { chains, storage in
      let both = PumpDatagramChains.v4Mask | PumpDatagramChains.v6Mask
      XCTAssertTrue(chains.append(11, port: 80, families: PumpDatagramChains.v6Mask))
      XCTAssertTrue(chains.append(22, port: 80, families: both))
      XCTAssertTrue(chains.append(33, port: 80, families: PumpDatagramChains.v4Mask))
      XCTAssertTrue(chains.append(44, port: 443, families: both))
      XCTAssertEqual(chain(chains, family: .v6, port: 80), [11, 22])
      XCTAssertEqual(chain(chains, family: .v4, port: 80), [22, 33])
      XCTAssertEqual(chain(chains, family: .v6, port: 443), [44])
      XCTAssertEqual(chain(chains, family: .v4, port: 443), [44])
      XCTAssertNil(chains.head(family: .v6, port: 53))
      XCTAssertEqual(chains.chainedKeyCount, 4)
      XCTAssertEqual(chains.port(of: 22), 80)
      XCTAssertEqual(chains.families(of: 22), both)

      XCTAssertTrue(chains.remove(22))
      XCTAssertEqual(chain(chains, family: .v6, port: 80), [11])
      XCTAssertEqual(chain(chains, family: .v4, port: 80), [33])
      XCTAssertTrue(chains.remove(11))
      XCTAssertNil(chains.head(family: .v6, port: 80))
      XCTAssertEqual(chain(chains, family: .v4, port: 80), [33])
      XCTAssertTrue(chains.append(55, port: 80, families: both))
      XCTAssertEqual(chain(chains, family: .v6, port: 80), [55])
      XCTAssertEqual(chain(chains, family: .v4, port: 80), [33, 55])
      XCTAssertTrue(chains.remove(33))
      XCTAssertTrue(chains.remove(55))
      XCTAssertNil(chains.head(family: .v4, port: 80))
      XCTAssertEqual(chain(chains, family: .v4, port: 443), [44])

      let attached = PumpDatagramChains(attaching: storage)
      XCTAssertNotNil(attached)
      XCTAssertEqual(attached.map { chain($0, family: .v4, port: 443) }, [44])
    }
  }

  func testCapacityAndIdempotentSameShapeInsert() {
    withChains(capacity: 2) { chains, _ in
      let both = PumpDatagramChains.v4Mask | PumpDatagramChains.v6Mask
      XCTAssertTrue(chains.append(1, port: 7, families: PumpDatagramChains.v4Mask))
      XCTAssertTrue(chains.append(2, port: 8, families: both))
      XCTAssertFalse(chains.append(3, port: 9, families: PumpDatagramChains.v6Mask))
      XCTAssertFalse(chains.contains(3))
      XCTAssertTrue(chains.append(2, port: 8, families: both), "same-shape reinsertion is idempotent")
      XCTAssertFalse(chains.append(2, port: 8, families: PumpDatagramChains.v6Mask))
      XCTAssertFalse(chains.append(2, port: 9, families: both))
      XCTAssertEqual(chain(chains, family: .v4, port: 8), [2])
      XCTAssertEqual(chain(chains, family: .v6, port: 8), [2])
      XCTAssertTrue(chains.remove(1))
      XCTAssertTrue(chains.append(3, port: 9, families: PumpDatagramChains.v6Mask))
      XCTAssertEqual(chain(chains, family: .v6, port: 9), [3])
    }
  }

  func testChurnAgreesWithIndependentFamilyOracles() {
    struct Key: Hashable {
      var family: UInt8
      var port: UInt16
    }
    withChains(capacity: 32) { chains, _ in
      var oracle: [Key: [UInt64]] = [:]
      var live: [UInt64: (port: UInt16, families: UInt64)] = [:]
      var state: UInt64 = 0x4d59_5df4_d0f3_3173
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      func join(_ key: Key, _ id: UInt64) {
        oracle[key, default: []].append(id)
      }
      func leave(_ key: Key, _ id: UInt64) {
        oracle[key]?.removeAll { $0 == id }
        if oracle[key]?.isEmpty == true { oracle[key] = nil }
      }
      for round in 0..<10_000 {
        if live.isEmpty || random() % 3 != 0 {
          if live.count < 32 {
            let id = UInt64(round + 1)
            let port = UInt16(truncatingIfNeeded: random() % 11)
            let families = 1 + (random() % 3)
            XCTAssertTrue(chains.append(id, port: port, families: families))
            live[id] = (port, families)
            if families & PumpDatagramChains.v4Mask != 0 { join(Key(family: 4, port: port), id) }
            if families & PumpDatagramChains.v6Mask != 0 { join(Key(family: 6, port: port), id) }
          }
        } else {
          let victimIndex = Int(random() % UInt64(live.count))
          let victim = Array(live.keys)[victimIndex]
          let shape = live[victim]!
          XCTAssertTrue(chains.remove(victim))
          live[victim] = nil
          if shape.families & PumpDatagramChains.v4Mask != 0 {
            leave(Key(family: 4, port: shape.port), victim)
          }
          if shape.families & PumpDatagramChains.v6Mask != 0 {
            leave(Key(family: 6, port: shape.port), victim)
          }
        }
        XCTAssertEqual(chains.count, live.count)
        XCTAssertEqual(chains.chainedKeyCount, oracle.count)
      }
      for port in 0..<UInt16(11) {
        XCTAssertEqual(chain(chains, family: .v4, port: port), oracle[Key(family: 4, port: port)] ?? [])
        XCTAssertEqual(chain(chains, family: .v6, port: port), oracle[Key(family: 6, port: port)] ?? [])
      }
    }
  }

  func testMovePreservesEveryChainExactly() {
    withChains(capacity: 5) { chains, _ in
      let both = PumpDatagramChains.v4Mask | PumpDatagramChains.v6Mask
      XCTAssertTrue(chains.append(1, port: 80, families: both))
      XCTAssertTrue(chains.append(2, port: 80, families: PumpDatagramChains.v4Mask))
      XCTAssertTrue(chains.append(3, port: 443, families: PumpDatagramChains.v6Mask))
      XCTAssertTrue(chains.append(4, port: 80, families: both))
      XCTAssertTrue(chains.append(5, port: 443, families: both))
      XCTAssertTrue(chains.remove(2))
      var largerWords = [UInt64](
        repeating: 0, count: PumpDatagramChains.storageWords(capacity: 7)!)
      largerWords.withUnsafeMutableBufferPointer { storage in
        let larger = PumpDatagramChains(formatting: storage, capacity: 7)!
        XCTAssertTrue(chains.move(into: larger))
        XCTAssertEqual(chains.count, 0)
        XCTAssertEqual(chain(larger, family: .v4, port: 80), [1, 4])
        XCTAssertEqual(chain(larger, family: .v6, port: 80), [1, 4])
        XCTAssertEqual(chain(larger, family: .v6, port: 443), [3, 5])
        XCTAssertEqual(chain(larger, family: .v4, port: 443), [5])
      }
    }
  }

  func testFixedEndpointReferenceTableCapacityReplacementAndReuse() {
    final class Probe {}

    let store = PumpObjectReferenceStore<Probe>(capacity: 2)!
    let first = Probe(), replacement = Probe(), second = Probe(), third = Probe()
    XCTAssertTrue(store.table.insert(11, first))
    XCTAssertTrue(store.table.insert(22, second))
    XCTAssertFalse(store.table.insert(33, third), "a new id beyond fixed geometry is refused")
    XCTAssertTrue(store.table.replace(11, replacement))
    XCTAssertTrue(store.table.object(for: 11) === replacement)
    XCTAssertTrue(store.table.remove(22) === second)
    XCTAssertNil(store.table.object(for: 22))
    XCTAssertTrue(store.table.insert(33, third), "removal makes its reference slot reusable")
    XCTAssertEqual(store.table.count, 2)

    var seen: [UInt64] = []
    store.table.forEach { id, _ in seen.append(id) }
    XCTAssertEqual(Set(seen), [11, 33])
  }

  func testPumpHonestlyRefusesBeyondFixedDatagramGeometry() {
    func mailbox(koid: UInt64, port: UInt16) -> UdpMailbox {
      var binding = UdpEndpoint(process: koid + 100, family: .v4, port: port, limit: 1)
      binding.local = [192, 0, 2, 2]
      return UdpMailbox(koid: koid, binding: binding, interface: 5, epoch: 1, packets: 1, bytes: 128)!
    }
    let pump = NetPump(capacity: 2, datagramCapacity: 1)
    XCTAssertTrue(pump.addMailbox(mailbox(koid: 1, port: 100)))
    XCTAssertFalse(pump.addMailbox(mailbox(koid: 2, port: 101)), "the second mailbox exceeds explicit geometry")
    XCTAssertTrue(pump.addMailbox(mailbox(koid: 1, port: 102)), "replacement reuses its existing node")
    XCTAssertEqual(pump.mailbox(1)?.binding.port, 102)
    pump.removeMailbox(1)
    XCTAssertTrue(pump.addMailbox(mailbox(koid: 2, port: 101)))
  }
}
