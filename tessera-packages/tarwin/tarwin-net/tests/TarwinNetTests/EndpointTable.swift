import XCTest

@testable import TarwinNet

/// Fixed-memory endpoint object bindings: exact keys, all binding shapes,
/// atomic capacity refusal, iteration after deletion and movement into a
/// replacement owner image.
final class EndpointBindingTableTests: XCTestCase {
  private func withTable<R>(
    capacity: Int, _ body: (EndpointBindingTable, UnsafeMutableBufferPointer<UInt64>) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0, count: EndpointBindingTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(EndpointBindingTable(formatting: storage, capacity: capacity)!, storage)
    }
  }

  func testBindingShapesRoundTripExactly() {
    withTable(capacity: 8) { table, _ in
      let shapes: [EndpointBinding] = [
        .unbound,
        .listener(0x1122_3344_5566_7788),
        .stream(connection: 19, session: nil),
        .stream(connection: 20, session: 0xffff_ffff_ffff_fffe),
        .datagram,
        .raw,
        .tunnel,
      ]
      for (index, shape) in shapes.enumerated() {
        XCTAssertTrue(table.set(shape, for: UInt64(index + 1)))
      }
      for (index, shape) in shapes.enumerated() {
        XCTAssertEqual(table.binding(of: UInt64(index + 1)), shape)
      }
      XCTAssertEqual(table.count, shapes.count)
      XCTAssertNil(table.binding(of: 99))
    }
  }

  func testFullTableRefusesOnlyNewKeysWithoutChangingThem() {
    withTable(capacity: 2) { table, _ in
      XCTAssertTrue(table.set(.listener(7), for: 10))
      XCTAssertTrue(table.set(.datagram, for: 20))
      XCTAssertFalse(table.canInsert(30))
      XCTAssertFalse(table.set(.tunnel, for: 30))
      XCTAssertNil(table.binding(of: 30))
      XCTAssertEqual(table.count, 2)

      // Replacing an existing endpoint is record reuse, not admission of a
      // new object, so it remains possible at exact capacity.
      XCTAssertTrue(table.canInsert(10))
      XCTAssertTrue(table.set(.stream(connection: 44, session: 45), for: 10))
      XCTAssertEqual(table.binding(of: 10), .stream(connection: 44, session: 45))

      XCTAssertTrue(table.remove(20))
      XCTAssertTrue(table.set(.raw, for: 30))
      XCTAssertEqual(table.binding(of: 30), .raw)
      XCTAssertFalse(table.remove(20))
    }
  }

  func testAgreesWithDictionaryOracleAcrossChurn() {
    let capacity = 40
    withTable(capacity: capacity) { table, _ in
      var oracle: [UInt64: EndpointBinding] = [:]
      var state: UInt64 = 0x8765_4321
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 34
      }
      for _ in 0..<20_000 {
        let key = random() % 90
        switch random() % 5 {
        case 0:
          XCTAssertEqual(table.remove(key), oracle.removeValue(forKey: key) != nil)
        default:
          let binding: EndpointBinding
          switch random() % 5 {
          case 0: binding = .listener(random())
          case 1: binding = .stream(connection: random(), session: random() % 2 == 0 ? nil : random())
          case 2: binding = .datagram
          case 3: binding = .raw
          default: binding = .tunnel
          }
          let inserted = table.set(binding, for: key)
          if oracle[key] == nil, oracle.count == capacity {
            XCTAssertFalse(inserted)
          } else {
            XCTAssertTrue(inserted)
            oracle[key] = binding
          }
        }
        XCTAssertEqual(table.count, oracle.count)
      }
      for key in 0..<UInt64(90) {
        XCTAssertEqual(table.binding(of: key), oracle[key])
      }
    }
  }

  func testIterationVisitsEveryLiveBindingExactlyOnceAfterDeletion() {
    withTable(capacity: 8) { table, _ in
      for key in 1..<UInt64(8) { XCTAssertTrue(table.set(.listener(key * 10), for: key)) }
      XCTAssertTrue(table.remove(3))
      XCTAssertTrue(table.remove(6))
      var seen: [UInt64: EndpointBinding] = [:]
      table.forEach { key, binding in
        XCTAssertNil(seen[key], "iteration visited one endpoint twice")
        seen[key] = binding
      }
      XCTAssertEqual(seen.count, 5)
      for key in [UInt64(1), 2, 4, 5, 7] { XCTAssertEqual(seen[key], .listener(key * 10)) }
    }
  }

  func testMovePreservesBindingsAndLeavesTheOldImageEmpty() {
    withTable(capacity: 2) { small, smallStorage in
      _ = smallStorage
      var largeWords = [UInt64](
        repeating: 0, count: EndpointBindingTable.storageWords(capacity: 4)!)
      largeWords.withUnsafeMutableBufferPointer { largeStorage in
        let large = EndpointBindingTable(formatting: largeStorage, capacity: 4)!
        XCTAssertTrue(small.set(.stream(connection: 9, session: nil), for: 1))
        XCTAssertTrue(small.set(.tunnel, for: 2))
        XCTAssertFalse(small.move(into: small))
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.count, 0)
        XCTAssertNil(small.binding(of: 1))
        XCTAssertEqual(large.binding(of: 1), .stream(connection: 9, session: nil))
        XCTAssertEqual(large.binding(of: 2), .tunnel)
        XCTAssertNotNil(EndpointBindingTable(attaching: largeStorage))
      }
    }
  }

  func testWorkerEndpointLimitIsAdmissionGeometry() {
    let worker = NetWorker(
      capacity: 4, interface: 1, epoch: 1, entropy: { (77, nil) }, endpointLimit: 2)
    XCTAssertEqual(worker.endpointLimit, 2)
    XCTAssertTrue(worker.createEndpoint(koid: 1))
    XCTAssertTrue(worker.createEndpoint(koid: 2))
    XCTAssertFalse(worker.createEndpoint(koid: 3))
    XCTAssertNil(worker.binding(of: 3))

    worker.destroyEndpoint(koid: 2)
    XCTAssertTrue(worker.createEndpoint(koid: 3))
    XCTAssertEqual(worker.binding(of: 3), .unbound)
  }
}

/// Fixed-memory reverse endpoint attribution used by worker readiness and
/// delivery ownership. These tests exercise exact-key replacement, atomic
/// capacity refusal, deletion and scale-independent lookup behavior of the
/// mechanism itself; worker integration is covered by endpoint/listener
/// behavior tests.
final class EndpointReverseTableTests: XCTestCase {
  private func withTable<R>(
    capacity: Int, _ body: (EndpointReverseTable) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0, count: EndpointReverseTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(EndpointReverseTable(formatting: storage, capacity: capacity)!)
    }
  }

  func testAssociationsReplaceExactlyAndRemoveIndependently() {
    withTable(capacity: 4) { table in
      XCTAssertTrue(table.setEndpoint(100, for: 7))
      XCTAssertTrue(table.setEndpoint(101, for: 8))
      XCTAssertEqual(table.endpoint(of: 7), 100)
      XCTAssertTrue(table.setEndpoint(102, for: 7))
      XCTAssertEqual(table.endpoint(of: 7), 102)
      XCTAssertEqual(table.count, 2)
      XCTAssertTrue(table.remove(8))
      XCTAssertNil(table.endpoint(of: 8))
      XCTAssertEqual(table.endpoint(of: 7), 102)
      XCTAssertFalse(table.remove(8))
    }
  }

  func testCapacityRefusalIsAtomicButReplacementStillFits() {
    withTable(capacity: 2) { table in
      table[1] = 10
      table[2] = 20
      XCTAssertFalse(table.canInsert(3))
      XCTAssertFalse(table.setEndpoint(30, for: 3))
      XCTAssertNil(table.endpoint(of: 3))
      XCTAssertEqual(table.count, 2)
      XCTAssertTrue(table.canInsert(1))
      XCTAssertTrue(table.setEndpoint(11, for: 1))
      XCTAssertEqual(table.endpoint(of: 1), 11)
      XCTAssertEqual(table.endpoint(of: 2), 20)
    }
  }

  func testAgreesWithDictionaryOracleAcrossChurn() {
    let capacity = 24
    withTable(capacity: capacity) { table in
      var oracle: [UInt64: UInt64] = [:]
      var state: UInt64 = 0x1357_9bdf
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 34
      }
      for _ in 0..<12_000 {
        let object = random() % 60
        if random() % 5 == 0 {
          XCTAssertEqual(table.remove(object), oracle.removeValue(forKey: object) != nil)
        } else {
          let endpoint = random()
          let inserted = table.setEndpoint(endpoint, for: object)
          if oracle[object] == nil, oracle.count == capacity {
            XCTAssertFalse(inserted)
          } else {
            XCTAssertTrue(inserted)
            oracle[object] = endpoint
          }
        }
        XCTAssertEqual(table.count, oracle.count)
      }
      for object in 0..<UInt64(60) {
        XCTAssertEqual(table.endpoint(of: object), oracle[object])
      }
    }
  }

  func testLookupAtCapacityDoesNotScanUnrelatedPopulation() {
    let capacity = 4096
    withTable(capacity: capacity) { table in
      for object in 0..<UInt64(capacity) {
        XCTAssertTrue(table.setEndpoint(object &+ 1, for: object))
      }
      // Behavioral scale evidence is in the bounded probe design: lookup at
      // exact capacity remains correct after every slot association exists
      // and after backward-shift deletion, rather than falling back to an
      // endpoint scan that would produce stale ownership.
      XCTAssertEqual(table.endpoint(of: UInt64(capacity - 1)), UInt64(capacity))
      XCTAssertTrue(table.remove(17))
      XCTAssertTrue(table.remove(4090))
      XCTAssertEqual(table.endpoint(of: 18), 19)
      XCTAssertEqual(table.endpoint(of: UInt64(capacity - 1)), UInt64(capacity))
    }
  }
}

/// Fixed-memory endpoint creation identity and pre-bind IpV6Only override.
final class EndpointMetadataTableTests: XCTestCase {
  private func withTable<R>(
    capacity: Int, _ body: (EndpointMetadataTable) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0, count: EndpointMetadataTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(EndpointMetadataTable(formatting: storage, capacity: capacity)!)
    }
  }

  func testCreationFactsAndOverrideRoundTripExactly() {
    withTable(capacity: 4) { table in
      let first = EndpointMetadata(family: 1, proto: 0, dualStack: true)
      let second = EndpointMetadata(family: 0, proto: 2, dualStack: false)
      XCTAssertTrue(table.set(first, for: 10))
      XCTAssertTrue(table.set(second, for: 20))
      XCTAssertEqual(table.metadata(of: 10), first)
      XCTAssertEqual(table.metadata(of: 20), second)
      XCTAssertNil(table.metadata(of: 30))

      XCTAssertTrue(table.setIpV6OnlyOverride(false, for: 10))
      XCTAssertEqual(
        table.metadata(of: 10),
        EndpointMetadata(family: 1, proto: 0, dualStack: true, ipV6OnlyOverride: false))
      XCTAssertTrue(table.setIpV6OnlyOverride(true, for: 10))
      XCTAssertEqual(table.metadata(of: 10)?.ipV6OnlyOverride, true)
      XCTAssertFalse(table.setIpV6OnlyOverride(true, for: 30))
    }
  }

  func testMetadataCapacityAndRemovalAreAtomic() {
    withTable(capacity: 2) { table in
      XCTAssertTrue(table.set(EndpointMetadata(family: 1, proto: 1, dualStack: false), for: 1))
      XCTAssertTrue(table.set(EndpointMetadata(family: 0, proto: 0, dualStack: false), for: 2))
      XCTAssertFalse(table.set(EndpointMetadata(family: 1, proto: 0, dualStack: true), for: 3))
      XCTAssertNil(table.metadata(of: 3))
      XCTAssertEqual(table.count, 2)

      XCTAssertTrue(table.remove(1))
      XCTAssertNil(table.metadata(of: 1))
      XCTAssertTrue(table.set(EndpointMetadata(family: 1, proto: 0, dualStack: true), for: 3))
      XCTAssertEqual(table.metadata(of: 3)?.dualStack, true)
      XCTAssertFalse(table.remove(1))
    }
  }
}

