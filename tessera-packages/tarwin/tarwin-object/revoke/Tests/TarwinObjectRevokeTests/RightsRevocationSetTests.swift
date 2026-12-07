import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

private func withRevocationSet<R>(
  capacity: Int = 16, buckets: Int = 8,
  _ body: (borrowing ObjectRightsRevocationSet) -> R
) -> R {
  let operations = UnsafeMutableBufferPointer<ObjectRightsOperation>.allocate(capacity: capacity)
  let state = UnsafeMutablePointer<ObjectRightsOperationState>.allocate(capacity: 1)
  state.initialize(to: ObjectRightsOperationState())
  let bucketStorage = UnsafeMutableBufferPointer<ObjectRightsOperationHandleBucket>.allocate(
    capacity: buckets)
  let set = ObjectRightsRevocationSet(
    operations: operations, state: state, handleBuckets: bucketStorage)!
  let result = body(set)
  set.drain { _ in }
  state.deinitialize(count: 1)
  state.deallocate()
  operations.deinitialize()
  operations.deallocate()
  bucketStorage.deinitialize()
  bucketStorage.deallocate()
  return result
}

private func armed(_ result: ObjectRightsOperationArm) -> ObjectRightsOperationTicket? {
  if case .armed(let ticket) = result { return ticket }
  return nil
}

final class RightsRevocationSetTests: XCTestCase {
  func testAdmissionRevalidationIsTheLinearizationPoint() {
    withRevocationSet { set in
      var live = true
      let first = armed(set.begin(
        operation: 1, handleOwner: 77, handle: 100, key: 1, argument: 0,
        portToken: 900, requiredRights: TarwinRights.read,
        admissionValid: { live }))
      XCTAssertNotNil(first)
      XCTAssertEqual(set.armedCount(), 1)

      live = false
      XCTAssertEqual(
        set.begin(
          operation: 2, handleOwner: 77, handle: 100, key: 2, argument: 0,
          portToken: 900, requiredRights: TarwinRights.read,
          admissionValid: { live }),
        .revokedBeforeAdmission)
      XCTAssertEqual(set.armedCount(), 1)
    }
  }

  func testCloseRevokesExactlyOneProcessHandlePairInRegistrationOrder() {
    withRevocationSet { set in
      let first = armed(set.begin(
        operation: 1, handleOwner: 77, handle: 100, key: 10, argument: 0,
        portToken: 900, requiredRights: TarwinRights.read,
        admissionValid: { true }))
      let second = armed(set.begin(
        operation: 2, handleOwner: 77, handle: 100, key: 11, argument: 0,
        portToken: 900, requiredRights: TarwinRights.write,
        admissionValid: { true }))
      let duplicateHandle = armed(set.begin(
        operation: 3, handleOwner: 77, handle: 101, key: 12, argument: 0,
        portToken: 900, requiredRights: TarwinRights.write,
        admissionValid: { true }))
      let otherProcess = armed(set.begin(
        operation: 4, handleOwner: 78, handle: 100, key: 13, argument: 0,
        portToken: 900, requiredRights: TarwinRights.write,
        admissionValid: { true }))
      XCTAssertNotNil(first)
      XCTAssertNotNil(second)
      XCTAssertNotNil(duplicateHandle)
      XCTAssertNotNil(otherProcess)

      var completions: [ObjectRightsOperationCompletion] = []
      set.closeHandle(owner: 77, handle: 100) { completions.append($0) }
      XCTAssertEqual(completions.map(\.operation), [1, 2])
      XCTAssertEqual(completions.map(\.end), [.handleClosed, .handleClosed])
      XCTAssertEqual(completions.map(\.key), [10, 11])
      XCTAssertEqual(set.armedCount(), 2)

      XCTAssertFalse(set.complete(first!) { _ in XCTFail("stale ticket completed") })
      XCTAssertTrue(set.complete(duplicateHandle!) { completion in
        XCTAssertEqual(completion.end, .completed)
      })
      XCTAssertTrue(set.complete(otherProcess!) { completion in
        XCTAssertEqual(completion.end, .completed)
      })
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testDowngradeRevokesOnlyOperationsWhoseRightsDependencyWasWithdrawn() {
    withRevocationSet { set in
      let reader = armed(set.begin(
        operation: 1, handleOwner: 77, handle: 100, key: 1, argument: 0,
        portToken: 900, requiredRights: TarwinRights.read,
        admissionValid: { true }))
      let writer = armed(set.begin(
        operation: 2, handleOwner: 77, handle: 100, key: 2, argument: 0,
        portToken: 900, requiredRights: TarwinRights.write,
        admissionValid: { true }))
      let independent = armed(set.begin(
        operation: 3, handleOwner: 77, handle: 100, key: 3, argument: 0,
        portToken: 900, requiredRights: 0,
        admissionValid: { true }))
      XCTAssertNotNil(reader)
      XCTAssertNotNil(writer)
      XCTAssertNotNil(independent)

      var completions: [ObjectRightsOperationCompletion] = []
      set.downgradeHandle(
        owner: 77, handle: 100, revokedRights: TarwinRights.write | (1 << 31)
      ) { completions.append($0) }
      XCTAssertEqual(completions.count, 1)
      XCTAssertEqual(completions.first?.operation, 2)
      XCTAssertEqual(completions.first?.end, .rightsDowngraded)
      XCTAssertEqual(completions.first?.requiredRights, TarwinRights.write)
      XCTAssertEqual(set.armedCount(), 2)

      XCTAssertTrue(set.complete(reader!) { XCTAssertFalse($0.cancelled) })
      XCTAssertTrue(set.complete(independent!) { XCTAssertFalse($0.cancelled) })
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testAZeroRevokedRightsMaskDoesNotManufactureRevocation() {
    withRevocationSet { set in
      XCTAssertNotNil(armed(set.begin(
        operation: 1, handleOwner: 77, handle: 100, key: 1, argument: 0,
        portToken: 900, requiredRights: TarwinRights.read,
        admissionValid: { true })))
      var posts = 0
      set.downgradeHandle(owner: 77, handle: 100, revokedRights: 0) { _ in posts += 1 }
      XCTAssertEqual(posts, 0)
      XCTAssertEqual(set.armedCount(), 1)
    }
  }

  func testReplacementMigrationWithOneSharedBucketMigratesEverySurvivorOnce() {
    withRevocationSet(capacity: 3, buckets: 1) { set in
      for operation in [UInt64(1), 2] {
        XCTAssertNotNil(armed(set.begin(
          operation: operation, handleOwner: 77, handle: 100,
          key: operation, argument: 0, portToken: 900,
          requiredRights: TarwinRights.read, admissionValid: { true })))
      }
      XCTAssertNotNil(armed(set.begin(
        operation: 3, handleOwner: 77, handle: 200, key: 3, argument: 0,
        portToken: 900, requiredRights: TarwinRights.read,
        admissionValid: { true })))

      XCTAssertEqual(set.migrateHandle(owner: 77, handle: 100, replacement: 101), 2)
      XCTAssertEqual(set.armedCount(), 3)

      var oldCompletions: [ObjectRightsOperationCompletion] = []
      set.closeHandle(owner: 77, handle: 100) { oldCompletions.append($0) }
      XCTAssertTrue(oldCompletions.isEmpty)

      var replacementCompletions: [ObjectRightsOperationCompletion] = []
      set.closeHandle(owner: 77, handle: 101) { replacementCompletions.append($0) }
      XCTAssertEqual(replacementCompletions.map(\.operation), [1, 2])
      XCTAssertEqual(replacementCompletions.map(\.handle), [101, 101])

      var unrelatedCompletions: [ObjectRightsOperationCompletion] = []
      set.closeHandle(owner: 77, handle: 200) { unrelatedCompletions.append($0) }
      XCTAssertEqual(unrelatedCompletions.map(\.operation), [3])
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testReplacementMigrationMergesYoungerReplacementAdmissionAfterSurvivors() {
    withRevocationSet(capacity: 3, buckets: 8) { set in
      for operation in [UInt64(1), 2] {
        XCTAssertNotNil(armed(set.begin(
          operation: operation, handleOwner: 77, handle: 100,
          key: operation, argument: 0, portToken: 900,
          requiredRights: TarwinRights.read, admissionValid: { true })))
      }
      XCTAssertNotNil(armed(set.begin(
        operation: 3, handleOwner: 77, handle: 101, key: 3, argument: 0,
        portToken: 900, requiredRights: TarwinRights.read,
        admissionValid: { true })))

      XCTAssertEqual(set.migrateHandle(owner: 77, handle: 100, replacement: 101), 2)
      var completions: [ObjectRightsOperationCompletion] = []
      set.closeHandle(owner: 77, handle: 101) { completions.append($0) }
      XCTAssertEqual(completions.map(\.operation), [1, 2, 3])
      XCTAssertEqual(completions.map(\.handle), [101, 101, 101])
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testDestructionDrainsEveryOperationInRegistrationOrderExactlyOnce() {
    withRevocationSet { set in
      var tickets: [ObjectRightsOperationTicket] = []
      for i: UInt64 in 0..<5 {
        let ticket = armed(set.begin(
          operation: i + 1, handleOwner: 77 + i, handle: 100 + i, key: i,
          argument: 0, portToken: 900, requiredRights: TarwinRights.read,
          admissionValid: { true }))
        XCTAssertNotNil(ticket)
        tickets.append(ticket!)
      }
      var completions: [ObjectRightsOperationCompletion] = []
      set.drain { completions.append($0) }
      XCTAssertEqual(completions.map(\.operation), [1, 2, 3, 4, 5])
      XCTAssertEqual(Set(completions.map(\.end)), [.objectDestroyed])
      XCTAssertEqual(set.armedCount(), 0)
      for ticket in tickets {
        XCTAssertFalse(set.cancel(ticket) { _ in XCTFail("stale ticket cancelled again") })
      }
    }
  }

  func testCapacityIsAFixedFailClosedEdge() {
    withRevocationSet(capacity: 1, buckets: 1) { set in
      XCTAssertNotNil(armed(set.begin(
        operation: 1, handleOwner: 1, handle: 1, key: 0, argument: 0,
        portToken: 1, requiredRights: 0,
        admissionValid: { true })))
      XCTAssertEqual(
        set.begin(
          operation: 2, handleOwner: 1, handle: 1, key: 0, argument: 0,
          portToken: 1, requiredRights: 0,
          admissionValid: { true }),
        .capacity)
    }
  }

  func testInvalidAdmissionFieldsAreRefusedBeforePublication() {
    withRevocationSet { set in
      XCTAssertEqual(
        set.begin(
          operation: 1, handleOwner: 0, handle: 1, key: 0, argument: 0,
          portToken: 1, requiredRights: 0,
          admissionValid: { true }), .invalid)
      XCTAssertEqual(
        set.begin(
          operation: 1, handleOwner: 1, handle: 0, key: 0, argument: 0,
          portToken: 1, requiredRights: 0,
          admissionValid: { true }), .invalid)
      XCTAssertEqual(
        set.begin(
          operation: 1, handleOwner: 1, handle: 1, key: 0, argument: 0,
          portToken: 0, requiredRights: 0,
          admissionValid: { true }), .invalid)
      XCTAssertEqual(
        set.begin(
          operation: 1, handleOwner: 1, handle: 1, key: 0, argument: 0,
          portToken: 1, requiredRights: 1 << 32,
          admissionValid: { true }), .invalid)
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testPlannerStatesThePropagationContractExplicitly() {
    XCTAssertEqual(
      ObjectRevocationPlanner.close(owner: 7, handle: 9), .exactHandleAll(owner: 7, handle: 9))
    XCTAssertEqual(
      ObjectRevocationPlanner.downgrade(owner: 7, handle: 9, revokedRights: TarwinRights.write),
      .exactHandleRights(owner: 7, handle: 9, rights: TarwinRights.write))
    XCTAssertEqual(
      ObjectRevocationPlanner.transfer(owner: 7, handle: 9), .admissionOnly(owner: 7, handle: 9))
    XCTAssertEqual(ObjectRevocationPlanner.destruction, .objectWide)
  }
}
