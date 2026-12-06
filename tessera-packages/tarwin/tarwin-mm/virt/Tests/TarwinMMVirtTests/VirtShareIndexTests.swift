import TarwinMMVirt
import XCTest

final class VirtShareIndexTests: XCTestCase {
  /// A director-owned index and a translation-owner veneer over the same
  /// pinned records are one index, not two copies: the continuing veneer sees
  /// the relation exactly as published, and removal through either veneer is
  /// removal for both. This is the composition invariant that lets bounded
  /// revocation enumerate translations the fault path published.
  func testContinuingVeneerSharesExistingRecordsWithoutResettingThem() {
    var records = [VirtShareRecord](repeating: VirtShareRecord(), count: 16)
    var state = VirtShareIndexState()
    records.withUnsafeMutableBufferPointer { buffer in
      let owner = VirtShareIndex(records: buffer, state: &state)
      guard let handle = owner.insert(
        backingID, consumer: consumer, virtualAddress: 0x5000,
        write: true, execute: false)
      else { return XCTFail("failed to insert relation") }

      let veneer = VirtShareIndex(continuing: buffer, state: &state)
      XCTAssertEqual(
        veneer.lookup(backingID, consumer: consumer, virtualAddress: 0x5000)?.handle,
        handle)
      XCTAssertEqual(veneer.remove(handle)?.virtualAddress, 0x5000)
      XCTAssertNil(owner.lookup(backingID, consumer: consumer, virtualAddress: 0x5000))
    }
  }

  private let backingID = VirtBackingIdentity(object: 71, page: 2, backing: 71002)
  private let consumer = VirtConsumer.cpu(addressSpace: 9)

  private func withIndex(
    capacity: Int = 16, _ body: (borrowing VirtShareIndex) -> Void
  ) {
    var records = [VirtShareRecord](repeating: VirtShareRecord(), count: capacity)
    var state = VirtShareIndexState()
    records.withUnsafeMutableBufferPointer { buffer in
      let index = VirtShareIndex(records: buffer, state: &state)
      body(index)
    }
  }

  @discardableResult
  private func insert(
    _ index: borrowing VirtShareIndex, virtualAddress: UInt64,
    write: Bool = false, execute: Bool = false, consumer: VirtConsumer? = nil
  ) -> VirtShareHandle {
    guard let handle = index.insert(
      backingID, consumer: consumer ?? self.consumer, virtualAddress: virtualAddress,
      write: write, execute: execute)
    else {
      fatalError("failed to insert relation")
    }
    return handle
  }

  func testScopedIntervalRemovalKeepsOutOfRangeAndOutOfScopeRelations() {
    withIndex { index in
      insert(index, virtualAddress: 0x1000, write: true)
      insert(index, virtualAddress: 0x2000)
      insert(index, virtualAddress: 0x3000, write: true)
      insert(index, virtualAddress: 0x4000, execute: true)

      var removed: [VirtShareEntry] = []
      let count = index.removeAll(
        consumer: consumer, virtualBase: 0x1000, virtualSize: 0x2000,
        scope: .writableConsumers
      ) { removed.append($0) }
      XCTAssertEqual(count, 1)
      XCTAssertEqual(removed.map(\.virtualAddress), [0x1000])
      XCTAssertEqual(removed.first?.writePublished, true)

      // The writable relation outside the interval, the read-only relation
      // inside it and the execute relation inside it all survive: an
      // unmap or protect of one range is never evidence against another.
      XCTAssertNotNil(index.lookup(backingID, consumer: consumer, virtualAddress: 0x2000))
      XCTAssertNotNil(index.lookup(backingID, consumer: consumer, virtualAddress: 0x3000))
      XCTAssertNotNil(index.lookup(backingID, consumer: consumer, virtualAddress: 0x4000))
      XCTAssertNil(index.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
    }
  }

  func testScopedRemovalNeverTouchesAnotherConsumerOfTheSameBacking() {
    withIndex { index in
      let other = VirtConsumer.cpu(addressSpace: 10)
      insert(index, virtualAddress: 0x1000, write: true)
      insert(index, virtualAddress: 0x1000, write: true, consumer: other)

      var removed: [VirtShareEntry] = []
      let count = index.removeAll(
        consumer: consumer, virtualBase: 0, virtualSize: UInt64.max,
        scope: .writableConsumers
      ) { removed.append($0) }
      XCTAssertEqual(count, 1)
      XCTAssertEqual(removed.first?.consumer, consumer)
      XCTAssertNotNil(index.lookup(backingID, consumer: other, virtualAddress: 0x1000))
    }
  }

  func testExecuteScopedRemovalSelectsExactlyExecuteRelations() {
    withIndex { index in
      insert(index, virtualAddress: 0x1000, execute: true)
      insert(index, virtualAddress: 0x2000, write: true)
      insert(index, virtualAddress: 0x3000)

      let count = index.removeAll(
        consumer: consumer, virtualBase: 0, virtualSize: UInt64.max,
        scope: .executeConsumers
      ) { _ in }
      XCTAssertEqual(count, 1)
      XCTAssertNil(index.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
      XCTAssertNotNil(index.lookup(backingID, consumer: consumer, virtualAddress: 0x2000))
      XCTAssertNotNil(index.lookup(backingID, consumer: consumer, virtualAddress: 0x3000))
    }
  }

  func testScopedPermissionRevocationKeepsTheBackingRelationIndexed() {
    withIndex { index in
      insert(index, virtualAddress: 0x1000, write: true)
      insert(index, virtualAddress: 0x2000, execute: true)
      insert(index, virtualAddress: 0x2800)

      XCTAssertEqual(
        index.revokePermissionsAll(
          consumer: consumer, virtualBase: 0x1000, virtualSize: 0x2000,
          scope: .writableOrExecuteConsumers), 2)
      guard let writeRevoked = index.lookup(backingID, consumer: consumer, virtualAddress: 0x1000),
        let executeRevoked = index.lookup(backingID, consumer: consumer, virtualAddress: 0x2000),
        let untouched = index.lookup(backingID, consumer: consumer, virtualAddress: 0x2800)
      else { return XCTFail("scoped permission revocation removed a relation") }
      XCTAssertFalse(writeRevoked.writePublished)
      XCTAssertFalse(writeRevoked.executePublished)
      XCTAssertFalse(executeRevoked.writePublished)
      XCTAssertFalse(executeRevoked.executePublished)
      XCTAssertFalse(untouched.writePublished)
      XCTAssertFalse(untouched.executePublished)
    }
  }

  func testRemovalReleasesCapacityForReuse() {
    withIndex(capacity: 2) { index in
      insert(index, virtualAddress: 0x1000)
      insert(index, virtualAddress: 0x2000)
      XCTAssertNil(
        index.insert(
          backingID, consumer: consumer, virtualAddress: 0x3000, write: false, execute: false))
      let count = index.removeAll(
        consumer: consumer, virtualBase: 0x1000, virtualSize: 0x1000,
        scope: .allConsumers
      ) { _ in }
      XCTAssertEqual(count, 1)
      XCTAssertNotNil(
        index.insert(
          backingID, consumer: consumer, virtualAddress: 0x3000, write: false, execute: false))
    }
  }

  func testEmptyIntervalAndNoneScopeRemoveNothing() {
    withIndex { index in
      insert(index, virtualAddress: 0x1000, write: true)
      XCTAssertEqual(
        index.removeAll(
          consumer: consumer, virtualBase: 0x1000, virtualSize: 0, scope: .allConsumers
        ) { _ in }, 0)
      XCTAssertEqual(
        index.removeAll(
          consumer: consumer, virtualBase: 0, virtualSize: UInt64.max, scope: .none
        ) { _ in }, 0)
      XCTAssertNotNil(index.lookup(backingID, consumer: consumer, virtualAddress: 0x1000))
    }
  }
}
