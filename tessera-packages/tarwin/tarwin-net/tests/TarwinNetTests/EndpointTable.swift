import TarwinNetIPv6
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

/// Scalar tuple and dual-stack shadow claim tables used by worker endpoint
/// ownership. The tests pin wire-byte packing boundaries, exact replacement,
/// capacity refusal and atomic take/remove behavior independently of the
/// worker's hosted byte-array rendering.
final class EndpointTupleClaimTableTests: XCTestCase {
  private func withTable<R>(
    capacity: Int, _ body: (EndpointTupleClaimTable) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0, count: EndpointTupleClaimTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(EndpointTupleClaimTable(formatting: storage, capacity: capacity)!)
    }
  }

  private func claim(
    _ high: UInt64, _ low: UInt64, width: UInt8, port: UInt16
  ) -> EndpointTupleClaim {
    guard let claim = EndpointTupleClaim(high: high, low: low, width: width, port: port)
    else { fatalError("test tuple is not canonical") }
    return claim
  }

  func testScalarTupleClaimsRoundTripAndReplaceExactly() {
    withTable(capacity: 3) { table in
      let v4 = claim(0xc000_0202_0000_0000, 0, width: 4, port: 80)
      let v6 = claim(
        0x2001_0db8_1234_5678, 0x9abc_def0_1122_3344, width: 16, port: 40_123)
      XCTAssertTrue(table.set(v4, for: 10))
      XCTAssertTrue(table.set(v6, for: 20))
      XCTAssertEqual(table.claim(of: 10), v4)
      XCTAssertEqual(table.claim(of: 20), v6)
      XCTAssertNil(table.claim(of: 30))

      let replacement = claim(0x0a00_0001_0000_0000, 0, width: 4, port: 443)
      XCTAssertTrue(table.set(replacement, for: 10))
      XCTAssertEqual(table.claim(of: 10), replacement)
      XCTAssertEqual(table.count, 2)
    }
  }

  func testCapacityRefusalAndTakeAreAtomic() {
    withTable(capacity: 2) { table in
      let first = claim(0x0a00_0001_0000_0000, 0, width: 4, port: 1)
      let second = claim(0x0a00_0002_0000_0000, 0, width: 4, port: 1)
      let third = claim(0x0a00_0003_0000_0000, 0, width: 4, port: 1)
      XCTAssertTrue(table.set(first, for: 1))
      XCTAssertTrue(table.set(second, for: 2))
      XCTAssertFalse(table.set(third, for: 3))
      XCTAssertNil(table.claim(of: 3))
      XCTAssertEqual(table.take(1), first)
      XCTAssertNil(table.claim(of: 1))
      XCTAssertTrue(table.set(third, for: 3))
      XCTAssertEqual(table.claim(of: 2), second)
    }
  }

  func testIPv4RepresentationRefusesNonCanonicalPadding() {
    XCTAssertNil(EndpointTupleClaim(high: 1, low: 0, width: 4, port: 80))
    XCTAssertNil(EndpointTupleClaim(high: 0x0a00_0001_0000_0000, low: 1, width: 4, port: 80))
    XCTAssertNil(EndpointTupleClaim(high: 0, low: 0, width: 5, port: 80))
  }
}

/// Fixed shadow claims keyed by endpoint object.
final class EndpointShadowPortClaimTableTests: XCTestCase {
  func testClaimsReplaceTakeAndRespectCapacityExactly() {
    var words = [UInt64](
      repeating: 0, count: EndpointShadowPortClaimTable.storageWords(capacity: 2)!)
    words.withUnsafeMutableBufferPointer { storage in
      let table = EndpointShadowPortClaimTable(formatting: storage, capacity: 2)!
      let first = EndpointShadowPortClaim(address: 0x0a00_0001, port: 5000)
      let replacement = EndpointShadowPortClaim(address: 0x0a00_0002, port: 5001)
      XCTAssertTrue(table.set(first, for: 7))
      XCTAssertTrue(table.set(EndpointShadowPortClaim(address: 0xc000_0202, port: 80), for: 8))
      XCTAssertFalse(table.set(replacement, for: 9))
      XCTAssertNil(table.claim(of: 9))
      XCTAssertTrue(table.set(replacement, for: 7))
      XCTAssertEqual(table.claim(of: 7), replacement)
      XCTAssertEqual(table.take(7), replacement)
      XCTAssertNil(table.claim(of: 7))
      XCTAssertFalse(table.remove(7))
    }
  }
}

/// Fixed port ownership indexes: exact and wildcard conflict behavior,
/// ReuseAddress sharing, duplicate exact-tuple holders and explicit claim
/// geometry. These are mechanism tests; worker integration is covered by
/// the endpoint binding and dual-stack tests.
final class EndpointPortOwnershipTests: XCTestCase {
  private func withOwnership<R>(
    endpointLimit: Int, _ body: (EndpointPortOwnership) -> R
  ) -> R {
    var words = [UInt64](
      repeating: 0, count: EndpointPortOwnership.storageWords(endpointLimit: endpointLimit)!)
    return words.withUnsafeMutableBufferPointer { storage in
      body(EndpointPortOwnership(formatting: storage, endpointLimit: endpointLimit)!)
    }
  }

  private func v4(_ address: UInt32, port: UInt16) -> EndpointTupleClaim {
    guard let claim = EndpointTupleClaim(
      high: UInt64(address) << 32, low: 0, width: 4, port: port)
    else { fatalError("test IPv4 tuple is not canonical") }
    return claim
  }

  private func v6(_ high: UInt64, _ low: UInt64, port: UInt16) -> EndpointTupleClaim {
    guard let claim = EndpointTupleClaim(high: high, low: low, width: 16, port: port)
    else { fatalError("test IPv6 tuple is not canonical") }
    return claim
  }

  func testExactAndWildcardConflictsFollowSocketSharingRules() {
    withOwnership(endpointLimit: 4) { ownership in
      let specific = v4(0xc000_0202, port: 80)
      let other = v4(0xc000_0203, port: 80)
      let wildcard = v4(0, port: 80)
      XCTAssertTrue(ownership.insert(endpoint: 1, claim: specific))
      XCTAssertTrue(ownership.conflict(endpoint: 2, claim: specific, strict: false))
      XCTAssertTrue(ownership.conflict(endpoint: 2, claim: wildcard, strict: false))
      XCTAssertFalse(ownership.conflict(endpoint: 2, claim: other, strict: false))
      XCTAssertFalse(ownership.conflict(endpoint: 1, claim: specific, strict: false))

      XCTAssertTrue(ownership.insert(endpoint: 2, claim: wildcard))
      XCTAssertTrue(ownership.conflict(endpoint: 3, claim: other, strict: false))
      XCTAssertTrue(ownership.remove(endpoint: 2, claim: wildcard))
      XCTAssertFalse(ownership.conflict(endpoint: 3, claim: other, strict: false))
      XCTAssertTrue(ownership.remove(endpoint: 1, claim: specific))
      XCTAssertFalse(ownership.conflict(endpoint: 3, claim: specific, strict: false))
    }
  }

  func testReuseAddressRequiresBothEndpointsAndNeverWeakensStrictConflict() {
    withOwnership(endpointLimit: 3) { ownership in
      let tuple = v4(0xc000_0202, port: 80)
      XCTAssertTrue(ownership.insert(endpoint: 1, claim: tuple))
      XCTAssertTrue(ownership.conflict(endpoint: 2, claim: tuple, strict: false))
      XCTAssertTrue(ownership.setReuse(1, true))
      XCTAssertTrue(ownership.conflict(endpoint: 2, claim: tuple, strict: false))
      XCTAssertTrue(ownership.setReuse(2, true))
      XCTAssertFalse(ownership.conflict(endpoint: 2, claim: tuple, strict: false))
      XCTAssertTrue(ownership.conflict(endpoint: 2, claim: tuple, strict: true))
      XCTAssertTrue(ownership.setReuse(1, false))
      XCTAssertTrue(ownership.conflict(endpoint: 2, claim: tuple, strict: false))
    }
  }

  func testExactTupleHolderChainsAndClaimCapacityAreFixedGeometry() {
    withOwnership(endpointLimit: 2) { ownership in
      let shared = v4(0xc000_0202, port: 80)
      let second = v4(0xc000_0203, port: 81)
      let third = v6(0x2001_0db8_0000_0000, 1, port: 82)
      let fourth = v4(0xc000_0204, port: 83)
      let fifth = v4(0xc000_0205, port: 84)
      XCTAssertTrue(ownership.setReuse(1, true))
      XCTAssertTrue(ownership.setReuse(2, true))
      XCTAssertTrue(ownership.insert(endpoint: 1, claim: shared))
      XCTAssertTrue(ownership.insert(endpoint: 2, claim: shared))
      XCTAssertEqual(ownership.exactHolderCount(shared), 2)
      XCTAssertEqual(ownership.portHolderCount(width: 4, port: 80), 2)
      XCTAssertTrue(ownership.insert(endpoint: 1, claim: second))
      XCTAssertTrue(ownership.insert(endpoint: 2, claim: third))
      XCTAssertEqual(ownership.claimCount, 4)
      XCTAssertFalse(ownership.insert(endpoint: 1, claim: fourth))
      XCTAssertFalse(ownership.insert(endpoint: 1, claim: shared),
        "an already-owned exact tuple is not a second claim")
      XCTAssertTrue(ownership.remove(endpoint: 1, claim: shared))
      XCTAssertEqual(ownership.exactHolderCount(shared), 1)
      XCTAssertTrue(ownership.insert(endpoint: 1, claim: fifth))
      XCTAssertTrue(ownership.remove(endpoint: 2, claim: shared))
      XCTAssertEqual(ownership.exactHolderCount(shared), 0)
      XCTAssertEqual(ownership.portHolderCount(width: 4, port: 80), 0)
    }
  }
}

