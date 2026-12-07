import XCTest

@testable import TarwinSecurity

private final class SpeculationReferenceFixture {
  let storage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  var table: SpeculationSafeReferenceTable

  init?(capacity: Int) {
    guard capacity > 0 else { return nil }
    storage = .allocate(capacity: capacity + 1)
    guard let table = SpeculationSafeReferenceTable(storage: storage) else {
      storage.deallocate()
      return nil
    }
    self.table = table
  }

  deinit { storage.deallocate() }
}

final class SpeculationSafeReferenceTableTests: XCTestCase {
  func testAllocationResolutionAndReferenceEncodingAreCanonical() throws {
    let fixture = try XCTUnwrap(SpeculationReferenceFixture(capacity: 4))
    XCTAssertEqual(fixture.table.capacity, 4)
    XCTAssertEqual(fixture.table.liveCount, 0)
    XCTAssertNil(fixture.table.resolve(0))

    let first = try XCTUnwrap(fixture.table.allocate())
    let second = try XCTUnwrap(fixture.table.allocate())
    XCTAssertEqual(first.payloadIndex, 1)
    XCTAssertEqual(second.payloadIndex, 2)
    XCTAssertEqual(first.reference & 0xffff_ffff, UInt64(first.payloadIndex))
    XCTAssertEqual(first.reference >> 32, 1)
    XCTAssertEqual(fixture.table.resolve(first.reference), first.payloadIndex)
    XCTAssertEqual(fixture.table.resolve(second.reference), second.payloadIndex)
    XCTAssertEqual(fixture.table.reference(atPayloadIndex: first.payloadIndex), first.reference)
    XCTAssertEqual(fixture.table.liveCount, 2)
  }

  func testMalformedOutOfRangeAndZeroEntriesNeverResolve() throws {
    let fixture = try XCTUnwrap(SpeculationReferenceFixture(capacity: 4))
    let allocation = try XCTUnwrap(fixture.table.allocate())
    XCTAssertEqual(fixture.table.resolve(allocation.reference), allocation.payloadIndex)

    XCTAssertNil(fixture.table.resolve(0))
    XCTAssertNil(fixture.table.resolve(UInt64(1) << 32))
    XCTAssertNil(fixture.table.resolve((UInt64(1) << 32) | 5))
    XCTAssertNil(fixture.table.resolve((UInt64(1) << 32) | 0xffff_ffff))
    XCTAssertNil(fixture.table.resolve((UInt64(2) << 32) | UInt64(allocation.payloadIndex)))
    XCTAssertNil(fixture.table.reference(atPayloadIndex: 0))
    XCTAssertNil(fixture.table.reference(atPayloadIndex: 5))
  }

  func testRetirementMakesStaleReferencesInvalidAcrossReuse() throws {
    let fixture = try XCTUnwrap(SpeculationReferenceFixture(capacity: 2))
    let first = try XCTUnwrap(fixture.table.allocate())
    XCTAssertEqual(fixture.table.retire(first.reference), first.payloadIndex)
    XCTAssertNil(fixture.table.resolve(first.reference))
    XCTAssertNil(fixture.table.retire(first.reference))
    XCTAssertEqual(fixture.table.liveCount, 0)

    let reused = try XCTUnwrap(fixture.table.allocate())
    XCTAssertEqual(reused.payloadIndex, first.payloadIndex)
    XCTAssertNotEqual(reused.reference, first.reference)
    XCTAssertNil(fixture.table.resolve(first.reference))
    XCTAssertEqual(fixture.table.resolve(reused.reference), reused.payloadIndex)
    XCTAssertEqual(fixture.table.reference(atPayloadIndex: reused.payloadIndex), reused.reference)
  }

  func testExhaustionAndRetirementOrderingDoNotScanStorage() throws {
    let fixture = try XCTUnwrap(SpeculationReferenceFixture(capacity: 3))
    let first = try XCTUnwrap(fixture.table.allocate())
    let second = try XCTUnwrap(fixture.table.allocate())
    let third = try XCTUnwrap(fixture.table.allocate())
    XCTAssertNil(fixture.table.allocate())
    XCTAssertEqual(fixture.table.liveCount, 3)

    XCTAssertEqual(fixture.table.retire(second.reference), second.payloadIndex)
    let replacement = try XCTUnwrap(fixture.table.allocate())
    XCTAssertEqual(replacement.payloadIndex, second.payloadIndex)
    XCTAssertNotEqual(replacement.reference, second.reference)
    XCTAssertEqual(fixture.table.resolve(first.reference), first.payloadIndex)
    XCTAssertEqual(fixture.table.resolve(third.reference), third.payloadIndex)
  }

  func testInitializationRejectsStorageWithoutASacrificialEntry() {
    func accepted(_ storage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>) -> Bool {
      guard var table = SpeculationSafeReferenceTable(storage: storage) else { return false }
      return table.capacity > 0
    }

    var one = [SpeculationSafeReferenceSlot()]
    one.withUnsafeMutableBufferPointer { storage in
      XCTAssertFalse(accepted(storage))
    }
    var empty: [SpeculationSafeReferenceSlot] = []
    empty.withUnsafeMutableBufferPointer { storage in
      XCTAssertFalse(accepted(storage))
    }
  }

  func testLookupCostDoesNotGrowWithTablePopulation() throws {
    func measure(capacity: Int) throws -> UInt64 {
      let fixture = try XCTUnwrap(SpeculationReferenceFixture(capacity: capacity))
      var live: [UInt64] = []
      while let allocation = fixture.table.allocate() {
        live.append(allocation.reference)
      }
      let valid = live[live.count / 2]
      let invalid = (UInt64(1) << 32) | UInt64(capacity + 17)
      let rounds = 2000
      let start = DispatchTime.now().uptimeNanoseconds
      var resolved = 0
      for round in 0..<rounds {
        if round.isMultiple(of: 2) {
          if fixture.table.resolve(valid) != nil { resolved += 1 }
        } else if fixture.table.resolve(invalid) == nil {
          resolved += 1
        }
      }
      XCTAssertEqual(resolved, rounds)
      return DispatchTime.now().uptimeNanoseconds - start
    }

    let small = try measure(capacity: 8)
    let large = try measure(capacity: 4096)
    print("masked reference lookup capacity8=\(small)ns capacity4096=\(large)ns")
    XCTAssertLessThan(large, max(small * 3, 20_000))
  }
}
