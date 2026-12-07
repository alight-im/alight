import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

private func withRevocationRouter<R>(
  capacity: Int = 16, buckets: Int = 8,
  _ body: (borrowing ObjectRevocationRouter) -> R
) -> R {
  let routes = UnsafeMutableBufferPointer<ObjectRevocationRoute>.allocate(capacity: capacity)
  let bucketStorage = UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>.allocate(
    capacity: buckets)
  let state = UnsafeMutablePointer<ObjectRevocationRouterState>.allocate(capacity: 1)
  state.initialize(to: ObjectRevocationRouterState())
  let router = ObjectRevocationRouter(routes: routes, buckets: bucketStorage, state: state)!
  let result = body(router)
  state.deinitialize(count: 1)
  state.deallocate()
  routes.deinitialize()
  routes.deallocate()
  bucketStorage.deinitialize()
  bucketStorage.deallocate()
  return result
}

private func withRouterTestRevocationSet<R>(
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

private func routerArmed(_ result: ObjectRightsOperationArm) -> ObjectRightsOperationTicket? {
  if case .armed(let ticket) = result { return ticket }
  return nil
}

private struct CompletionListSink: ObjectRightsOperationCompletionSink {
  var completions: [ObjectRightsOperationCompletion] = []
  mutating func postRevocationCompletion(_ completion: ObjectRightsOperationCompletion) {
    completions.append(completion)
  }
}

final class RevocationRouterTests: XCTestCase {
  func testAdmissionAggregatesOneExactPairAndKeepsOtherCapabilitiesIndependent() {
    withRevocationRouter { router in
      XCTAssertEqual(
        router.begin(owner: 77, handle: 100, objectKoid: 501),
        .admitted(inserted: true, activeOperations: 1))
      XCTAssertEqual(
        router.begin(owner: 77, handle: 100, objectKoid: 501),
        .admitted(inserted: false, activeOperations: 2))
      XCTAssertEqual(
        router.begin(owner: 77, handle: 101, objectKoid: 501),
        .admitted(inserted: true, activeOperations: 1))
      XCTAssertEqual(
        router.begin(owner: 78, handle: 100, objectKoid: 501),
        .admitted(inserted: true, activeOperations: 1))
      XCTAssertEqual(router.activeRouteCount, 3)
      XCTAssertEqual(router.activeOperationCount, 4)

      XCTAssertEqual(
        router.edge(owner: 77, handle: 100),
        .found(objectKoid: 501, activeOperations: 2))
      XCTAssertEqual(router.edge(owner: 77, handle: 102), .missing)
      XCTAssertEqual(router.edge(owner: 0, handle: 100), .invalid)
    }
  }

  func testFinishRetiresOnlyTheExactObjectAndRemovesAnEmptyRoute() {
    withRevocationRouter { router in
      XCTAssertEqual(
        router.begin(owner: 77, handle: 100, objectKoid: 501),
        .admitted(inserted: true, activeOperations: 1))
      XCTAssertEqual(
        router.begin(owner: 77, handle: 100, objectKoid: 501),
        .admitted(inserted: false, activeOperations: 2))
      XCTAssertEqual(router.finish(owner: 77, handle: 100, objectKoid: 502), .objectMismatch)
      XCTAssertEqual(router.finish(owner: 78, handle: 100, objectKoid: 501), .missing)
      XCTAssertEqual(
        router.finish(owner: 77, handle: 100, objectKoid: 501),
        .active(activeOperations: 1))
      XCTAssertEqual(router.activeRouteCount, 1)
      XCTAssertEqual(router.finish(owner: 77, handle: 100, objectKoid: 501), .removed)
      XCTAssertEqual(router.activeRouteCount, 0)
      XCTAssertEqual(router.activeOperationCount, 0)
      XCTAssertEqual(router.edge(owner: 77, handle: 100), .missing)

      XCTAssertEqual(
        router.begin(owner: 77, handle: 103, objectKoid: 501),
        .admitted(inserted: true, activeOperations: 1))
      XCTAssertEqual(router.abandonAdmission(owner: 77, handle: 103, objectKoid: 501), .removed)
      XCTAssertEqual(router.activeRouteCount, 0)
      XCTAssertEqual(router.activeOperationCount, 0)
    }
  }

  func testReplacementReportsMovedSourceSeparatelyFromMergedDestination() {
    withRevocationRouter { router in
      XCTAssertEqual(
        router.begin(owner: 77, handle: 100, objectKoid: 501),
        .admitted(inserted: true, activeOperations: 1))
      XCTAssertEqual(
        router.begin(owner: 77, handle: 100, objectKoid: 501),
        .admitted(inserted: false, activeOperations: 2))
      XCTAssertEqual(
        router.begin(owner: 77, handle: 101, objectKoid: 501),
        .admitted(inserted: true, activeOperations: 1))

      XCTAssertEqual(
        router.replace(owner: 77, handle: 100, replacement: 101, objectKoid: 501),
        .migrated(operations: 2, activeOperations: 3, merged: true))
      XCTAssertEqual(router.activeRouteCount, 1)
      XCTAssertEqual(router.activeOperationCount, 3)
      XCTAssertEqual(router.edge(owner: 77, handle: 100), .missing)
      XCTAssertEqual(
        router.edge(owner: 77, handle: 101),
        .found(objectKoid: 501, activeOperations: 3))
      XCTAssertEqual(
        router.close(owner: 77, handle: 101),
        .withdrawn(objectKoid: 501, activeOperations: 3))
      XCTAssertEqual(router.activeOperationCount, 0)

      XCTAssertEqual(
        router.begin(owner: 78, handle: 200, objectKoid: 502),
        .admitted(inserted: true, activeOperations: 1))
      XCTAssertEqual(
        router.replace(owner: 78, handle: 200, replacement: 201, objectKoid: 502),
        .migrated(operations: 1, activeOperations: 1, merged: false))
      XCTAssertEqual(
        router.edge(owner: 78, handle: 201),
        .found(objectKoid: 502, activeOperations: 1))
    }
  }

  func testAdmissionCoordinatorPublishesOrRollsBackTheRouteExactly() {
    withRevocationRouter(capacity: 2, buckets: 2) { router in
      withRouterTestRevocationSet(capacity: 1, buckets: 1) { set in
        let first = ObjectRevocationAdmissionCoordinator.begin(
          router: router, objectKoid: 501, operations: set,
          operation: 1, handleOwner: 77, handle: 100, key: 1,
          argument: 0, portToken: 900, requiredRights: TarwinRights.read,
          admissionValid: { true })
        guard case .armed(let ticket) = first else { return XCTFail("first admission refused") }
        XCTAssertEqual(router.activeOperationCount, 1)

        XCTAssertEqual(
          ObjectRevocationAdmissionCoordinator.begin(
            router: router, objectKoid: 501, operations: set,
            operation: 2, handleOwner: 77, handle: 100, key: 2,
            argument: 0, portToken: 900, requiredRights: TarwinRights.read,
            admissionValid: { true }),
          .capacity)
        XCTAssertEqual(router.activeOperationCount, 1)
        XCTAssertEqual(set.armedCount(), 1)

        XCTAssertTrue(set.complete(ticket) { completion in
          XCTAssertEqual(completion.end, .completed)
          XCTAssertEqual(router.finish(owner: 77, handle: 100, objectKoid: 501), .removed)
        })
        XCTAssertEqual(router.activeOperationCount, 0)

        XCTAssertEqual(
          ObjectRevocationAdmissionCoordinator.begin(
            router: router, objectKoid: 501, operations: set,
            operation: 3, handleOwner: 77, handle: 100, key: 3,
            argument: 0, portToken: 900, requiredRights: TarwinRights.read,
            admissionValid: { false }),
          .revokedBeforeAdmission)
        XCTAssertEqual(router.activeRouteCount, 0)
        XCTAssertEqual(router.activeOperationCount, 0)
        XCTAssertEqual(set.armedCount(), 0)
      }
    }
  }

  func testCloseRoutesToTheOwningObjectWithoutTouchingAnotherObject() {
    withRevocationRouter { router in
      withRouterTestRevocationSet { firstObject in
        withRouterTestRevocationSet { secondObject in
          for operation: UInt64 in 1...2 {
            XCTAssertEqual(
              router.begin(owner: 77, handle: 100, objectKoid: 501),
              .admitted(inserted: operation == 1, activeOperations: operation))
            XCTAssertNotNil(routerArmed(firstObject.begin(
              operation: operation, handleOwner: 77, handle: 100, key: operation,
              argument: 0, portToken: 900, requiredRights: TarwinRights.read,
              admissionValid: { true })))
          }
          XCTAssertEqual(
            router.begin(owner: 78, handle: 100, objectKoid: 502),
            .admitted(inserted: true, activeOperations: 1))
          XCTAssertNotNil(routerArmed(secondObject.begin(
            operation: 3, handleOwner: 78, handle: 100, key: 3,
            argument: 0, portToken: 901, requiredRights: TarwinRights.read,
            admissionValid: { true })))

          XCTAssertEqual(
            router.edge(owner: 77, handle: 100),
            .found(objectKoid: 501, activeOperations: 2))
          XCTAssertEqual(
            router.close(owner: 77, handle: 100),
            .withdrawn(objectKoid: 501, activeOperations: 2))
          var completions: [ObjectRightsOperationCompletion] = []
          XCTAssertEqual(
            firstObject.closeHandle(owner: 77, handle: 100) { completions.append($0) }, 2)
          XCTAssertEqual(completions.map(\.operation), [1, 2])
          XCTAssertEqual(firstObject.armedCount(), 0)
          XCTAssertEqual(secondObject.armedCount(), 1)
          XCTAssertEqual(router.activeRouteCount, 1)
          XCTAssertEqual(router.activeOperationCount, 1)
        }
      }
    }
  }

  func testDowngradeUsesEdgeAndEachCancelledCompletionSettlesTheRoute() {
    withRevocationRouter { router in
      withRouterTestRevocationSet { set in
        XCTAssertEqual(
          router.begin(owner: 77, handle: 100, objectKoid: 501),
          .admitted(inserted: true, activeOperations: 1))
        let reader = routerArmed(set.begin(
          operation: 1, handleOwner: 77, handle: 100, key: 1, argument: 0,
          portToken: 900, requiredRights: TarwinRights.read,
          admissionValid: { true }))
        XCTAssertEqual(
          router.begin(owner: 77, handle: 100, objectKoid: 501),
          .admitted(inserted: false, activeOperations: 2))
        XCTAssertNotNil(routerArmed(set.begin(
          operation: 2, handleOwner: 77, handle: 100, key: 2, argument: 0,
          portToken: 900, requiredRights: TarwinRights.write,
          admissionValid: { true })))

        guard case .found(let objectKoid, let activeOperations) = router.edge(
          owner: 77, handle: 100)
        else { return XCTFail("replacement edge lost its route") }
        XCTAssertEqual(objectKoid, 501)
        XCTAssertEqual(activeOperations, 2)
        var completions: [ObjectRightsOperationCompletion] = []
        XCTAssertEqual(
          set.downgradeHandle(
            owner: 77, handle: 100, revokedRights: TarwinRights.write
          ) { completion in
            completions.append(completion)
            XCTAssertEqual(
              router.finish(
                owner: completion.handleOwner, handle: completion.handle,
                objectKoid: objectKoid),
              .active(activeOperations: 1))
          }, 1)
        XCTAssertEqual(completions.map(\.operation), [2])
        XCTAssertEqual(router.activeOperationCount, 1)

        XCTAssertNotNil(reader)
        XCTAssertTrue(set.complete(reader!) { completion in
          XCTAssertEqual(completion.end, .completed)
          XCTAssertEqual(
            router.finish(
              owner: completion.handleOwner, handle: completion.handle,
              objectKoid: objectKoid),
            .removed)
        })
        XCTAssertEqual(router.activeRouteCount, 0)
      }
    }
  }

  func testEdgeCoordinatorCloseWithdrawsAndScansInsideOneObjectLookup() {
    withRevocationRouter { router in
      withRouterTestRevocationSet { firstObject in
        withRouterTestRevocationSet { secondObject in
          for operation: UInt64 in 1...2 {
            guard case .armed = ObjectRevocationAdmissionCoordinator.begin(
              router: router, objectKoid: 501, operations: firstObject,
              operation: operation, handleOwner: 77, handle: 100, key: operation,
              argument: 0, portToken: 900, requiredRights: TarwinRights.read,
              admissionValid: { true })
            else { return XCTFail("first-object admission refused") }
          }
          guard case .armed = ObjectRevocationAdmissionCoordinator.begin(
            router: router, objectKoid: 502, operations: secondObject,
            operation: 3, handleOwner: 78, handle: 100, key: 3,
            argument: 0, portToken: 901, requiredRights: TarwinRights.read,
            admissionValid: { true })
          else { return XCTFail("second-object admission refused") }

          var sink = CompletionListSink()
          let result = ObjectRevocationEdgeCoordinator.close(
            router: router, owner: 77, handle: 100,
            withOperations: { koid, operationSink, body in
              if koid == 501 { return body(firstObject, &operationSink) }
              if koid == 502 { return body(secondObject, &operationSink) }
              return nil
            },
            sink: &sink)
          let completions = sink.completions

          XCTAssertEqual(result, .propagated(objectKoid: 501, cancelled: 2))
          XCTAssertEqual(completions.map(\.operation), [1, 2])
          XCTAssertEqual(completions.map(\.end), [.handleClosed, .handleClosed])
          XCTAssertEqual(firstObject.armedCount(), 0)
          XCTAssertEqual(secondObject.armedCount(), 1)
          XCTAssertEqual(router.activeRouteCount, 1)
          XCTAssertEqual(router.activeOperationCount, 1)
          XCTAssertEqual(router.edge(owner: 77, handle: 100), .missing)
        }
      }
    }
  }

  func testEdgeCoordinatorDowngradeSettlesOnlyWithdrawnCompletions() {
    withRevocationRouter { router in
      withRouterTestRevocationSet { set in
        guard case .armed(let reader) = ObjectRevocationAdmissionCoordinator.begin(
          router: router, objectKoid: 501, operations: set,
          operation: 1, handleOwner: 77, handle: 100, key: 1, argument: 0,
          portToken: 900, requiredRights: TarwinRights.read,
          admissionValid: { true })
        else { return XCTFail("reader admission refused") }
        guard case .armed = ObjectRevocationAdmissionCoordinator.begin(
          router: router, objectKoid: 501, operations: set,
          operation: 2, handleOwner: 77, handle: 100, key: 2, argument: 0,
          portToken: 900, requiredRights: TarwinRights.write,
          admissionValid: { true })
        else { return XCTFail("writer admission refused") }

        var sink = CompletionListSink()
        let result = ObjectRevocationEdgeCoordinator.downgrade(
          router: router, owner: 77, handle: 100, replacementHandle: 101, revokedRights: TarwinRights.write,
          withOperations: { koid, operationSink, body in
            guard koid == 501 else { return nil }
            return body(set, &operationSink)
          },
          sink: &sink)
        let completions = sink.completions

        XCTAssertEqual(result, .propagated(objectKoid: 501, cancelled: 1))
        XCTAssertEqual(completions.map(\.operation), [2])
        XCTAssertEqual(completions.first?.end, .rightsDowngraded)
        XCTAssertEqual(router.activeOperationCount, 1)
        XCTAssertTrue(set.complete(reader) { completion in
          XCTAssertEqual(
            ObjectRevocationEdgeCoordinator.settleCompletion(
              router: router, objectKoid: 501, completion: completion),
            .removed)
        })
        XCTAssertEqual(router.activeRouteCount, 0)
      }
    }
  }

  func testEdgeCoordinatorObjectDrainSettlesEveryExactRoute() {
    withRevocationRouter { router in
      withRouterTestRevocationSet { set in
        for operation: UInt64 in 1...3 {
          guard case .armed = ObjectRevocationAdmissionCoordinator.begin(
            router: router, objectKoid: 501, operations: set,
            operation: operation, handleOwner: 77, handle: 100 + operation,
            key: operation, argument: 0, portToken: 900,
            requiredRights: TarwinRights.read, admissionValid: { true })
          else { return XCTFail("destruction admission refused") }
        }

        var sink = CompletionListSink()
        let result = ObjectRevocationEdgeCoordinator.drainObject(
          router: router, objectKoid: 501, operations: set,
          sink: &sink)
        let completions = sink.completions

        XCTAssertEqual(result, .propagated(objectKoid: 501, cancelled: 3))
        XCTAssertEqual(completions.map(\.operation), [1, 2, 3])
        XCTAssertEqual(Set(completions.map(\.end)), [.objectDestroyed])
        XCTAssertEqual(router.activeRouteCount, 0)
        XCTAssertEqual(router.activeOperationCount, 0)
      }
    }
  }

  func testEdgeCoordinatorMissingObjectAndAccountingMismatchAreFailClosedEvidence() {
    withRevocationRouter { router in
      withRouterTestRevocationSet { set in
        guard case .armed = ObjectRevocationAdmissionCoordinator.begin(
          router: router, objectKoid: 501, operations: set,
          operation: 1, handleOwner: 77, handle: 100, key: 1, argument: 0,
          portToken: 900, requiredRights: TarwinRights.read,
          admissionValid: { true })
        else { return XCTFail("missing-object admission refused") }
        var sink = CompletionListSink()
        let missing = ObjectRevocationEdgeCoordinator.close(
          router: router, owner: 77, handle: 100,
          withOperations: { _, _, _ in nil },
          sink: &sink)
        XCTAssertEqual(missing, .objectMissing)
        XCTAssertEqual(router.activeRouteCount, 1)
        XCTAssertEqual(router.activeOperationCount, 1)
        XCTAssertEqual(set.armedCount(), 1)
      }
    }

    withRevocationRouter { router in
      withRouterTestRevocationSet { set in
        XCTAssertEqual(
          router.begin(owner: 77, handle: 100, objectKoid: 501),
          .admitted(inserted: true, activeOperations: 1))
        var sink = CompletionListSink()
        let mismatch = ObjectRevocationEdgeCoordinator.close(
          router: router, owner: 77, handle: 100,
          withOperations: { koid, operationSink, body in
            guard koid == 501 else { return nil }
            return body(set, &operationSink)
          },
          sink: &sink)
        XCTAssertEqual(mismatch, .inconsistent(objectKoid: 501, cancelled: 0))
        XCTAssertEqual(router.activeRouteCount, 0)
        XCTAssertEqual(router.activeOperationCount, 0)
      }
    }
  }

  func testHashCollisionsRemainExactAndCapacityFailsClosed() {
    withRevocationRouter(capacity: 2, buckets: 1) { router in
      XCTAssertEqual(
        router.begin(owner: 1, handle: 10, objectKoid: 100),
        .admitted(inserted: true, activeOperations: 1))
      XCTAssertEqual(
        router.begin(owner: 2, handle: 20, objectKoid: 200),
        .admitted(inserted: true, activeOperations: 1))
      XCTAssertEqual(router.begin(owner: 3, handle: 30, objectKoid: 300), .capacity)
      XCTAssertEqual(router.edge(owner: 1, handle: 20), .missing)
      XCTAssertEqual(
        router.edge(owner: 2, handle: 20), .found(objectKoid: 200, activeOperations: 1))
      XCTAssertEqual(
        router.begin(owner: 1, handle: 10, objectKoid: 200), .objectMismatch)
    }
  }

  func testDestructionCompletionsRetireEveryRouteTheyUse() {
    withRevocationRouter { router in
      withRouterTestRevocationSet { set in
        for operation: UInt64 in 1...3 {
          XCTAssertEqual(
            router.begin(owner: 77, handle: 100 + operation, objectKoid: 501),
            .admitted(inserted: true, activeOperations: 1))
          XCTAssertNotNil(routerArmed(set.begin(
            operation: operation, handleOwner: 77, handle: 100 + operation,
            key: operation, argument: 0, portToken: 900,
            requiredRights: TarwinRights.read, admissionValid: { true })))
        }
        var endings: [ObjectRightsOperationEnd] = []
        XCTAssertEqual(
          set.drain { completion in
            endings.append(completion.end)
            XCTAssertEqual(
              router.finish(
                owner: completion.handleOwner, handle: completion.handle, objectKoid: 501),
              .removed)
          }, 3)
        XCTAssertEqual(endings, [.objectDestroyed, .objectDestroyed, .objectDestroyed])
        XCTAssertEqual(router.activeRouteCount, 0)
        XCTAssertEqual(router.activeOperationCount, 0)
      }
    }
  }

  func testShardSelectionIsStableAndInRange() {
    for shardCount in [1, 2, 7, 64] {
      let first = ObjectRevocationRouter.shardIndex(owner: 77, handle: 100, shardCount: shardCount)
      XCTAssertEqual(first, ObjectRevocationRouter.shardIndex(owner: 77, handle: 100, shardCount: shardCount))
      XCTAssertGreaterThanOrEqual(first, 0)
      XCTAssertLessThan(first, shardCount)
    }
    XCTAssertEqual(ObjectRevocationRouter.shardIndex(owner: 77, handle: 100, shardCount: 0), 0)
  }
}
