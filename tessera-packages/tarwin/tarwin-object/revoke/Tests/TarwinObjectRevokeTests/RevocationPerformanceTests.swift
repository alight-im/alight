import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

private func withPerformanceRevocationSet<R>(
  capacity: Int, buckets: Int,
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

final class RevocationPerformanceTests: XCTestCase {
  /// Admission and normal completion are constant-time operations. Keeping
  /// thousands of unrelated live operations installed makes a population scan
  /// visible in this benchmark; the single free slot is recycled underneath.
  func testAdmissionAndCompletionBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      for i in 0..<(capacity - 1) {
        guard case .armed = set.begin(
          operation: UInt64(i), handleOwner: 70, handle: UInt64(i & 0xff) + 1,
          key: UInt64(i), argument: 0, portToken: 99,
          requiredRights: TarwinRights.read,
          admissionValid: { true })
        else { return XCTFail("benchmark setup filled early") }
      }
      XCTAssertEqual(set.armedCount(), capacity - 1)

      var completions: UInt64 = 0
      measureKernelOperations {
        for iteration in 0..<1024 {
          guard case .armed(let ticket) = set.begin(
            operation: UInt64(iteration), handleOwner: 77, handle: 1000,
            key: UInt64(iteration), argument: 0, portToken: 99,
            requiredRights: TarwinRights.read,
            admissionValid: { true })
          else { return XCTFail("benchmark admission failed") }
          XCTAssertTrue(set.complete(ticket) { completion in
            XCTAssertFalse(completion.cancelled)
            completions &+= 1
          })
        }
      }
      XCTAssertEqual(completions % 1024, 0)
      XCTAssertEqual(set.armedCount(), capacity - 1)
    }
  }

  /// Exact-handle close revocation uses the exact-handle index. The unrelated
  /// population stays live while one fresh operation is admitted and revoked
  /// per iteration.
  func testExactHandleCloseBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      for i in 0..<(capacity - 1) {
        guard case .armed = set.begin(
          operation: UInt64(i), handleOwner: 70, handle: UInt64(i) + 1,
          key: 0, argument: 0, portToken: 99,
          requiredRights: TarwinRights.write,
          admissionValid: { true })
        else { return XCTFail("benchmark setup filled early") }
      }

      var revoked: UInt64 = 0
      measureKernelOperations {
        for iteration in 0..<512 {
          let handle = (UInt64(1) << 63) + UInt64(iteration)
          guard case .armed = set.begin(
            operation: UInt64(iteration), handleOwner: 77, handle: handle,
            key: 0, argument: 0, portToken: 99,
            requiredRights: TarwinRights.write,
            admissionValid: { true })
          else { return XCTFail("benchmark admission failed") }
          set.closeHandle(owner: 77, handle: handle) { completion in
            XCTAssertEqual(completion.end, .handleClosed)
            revoked &+= 1
          }
        }
      }
      XCTAssertEqual(revoked % 512, 0)
      XCTAssertEqual(set.armedCount(), capacity - 1)
    }
  }

  /// A downgrade inspects only the exact handle's collision bucket and only
  /// operations whose dependency intersects the withdrawn mask. It must not
  /// walk the whole object operation population.
  func testSelectiveDowngradeBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      for i in 0..<(capacity - 1) {
        guard case .armed = set.begin(
          operation: UInt64(i), handleOwner: 70, handle: UInt64(i) + 1,
          key: 0, argument: 0, portToken: 99,
          requiredRights: TarwinRights.write,
          admissionValid: { true })
        else { return XCTFail("benchmark setup filled early") }
      }

      var revoked: UInt64 = 0
      measureKernelOperations {
        for iteration in 0..<512 {
          let handle = (UInt64(1) << 62) + UInt64(iteration)
          guard case .armed = set.begin(
            operation: UInt64(iteration), handleOwner: 77, handle: handle,
            key: 0, argument: 0, portToken: 99,
            requiredRights: TarwinRights.write,
            admissionValid: { true })
          else { return XCTFail("benchmark admission failed") }
          set.downgradeHandle(
            owner: 77, handle: handle, revokedRights: TarwinRights.write
          ) { completion in
            XCTAssertEqual(completion.end, .rightsDowngraded)
            revoked &+= 1
          }
        }
      }
      XCTAssertEqual(revoked % 512, 0)
      XCTAssertEqual(set.armedCount(), capacity - 1)
    }
  }

  /// Replacement migration follows the exact old-handle collision chain and
  /// relinks only surviving operations. Thousands of unrelated live operations
  /// stay installed while one replacement-generation survivor migrates and is
  /// then closed per iteration.
  func testReplacementMigrationBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      for i in 0..<(capacity - 1) {
        guard case .armed = set.begin(
          operation: UInt64(i), handleOwner: 70, handle: UInt64(i) + 1,
          key: 0, argument: 0, portToken: 99,
          requiredRights: TarwinRights.write,
          admissionValid: { true })
        else { return XCTFail("benchmark setup filled early") }
      }

      var closed: UInt64 = 0
      measureKernelOperations {
        for iteration in 0..<512 {
          let handle = (UInt64(1) << 60) + UInt64(iteration)
          let replacement = (UInt64(1) << 59) + UInt64(iteration)
          guard case .armed = set.begin(
            operation: UInt64(iteration), handleOwner: 77, handle: handle,
            key: 0, argument: 0, portToken: 99,
            requiredRights: TarwinRights.read,
            admissionValid: { true })
          else { return XCTFail("benchmark admission failed") }
          XCTAssertEqual(set.migrateHandle(owner: 77, handle: handle, replacement: replacement), 1)
          set.closeHandle(owner: 77, handle: replacement) { completion in
            XCTAssertEqual(completion.end, .handleClosed)
            closed &+= 1
          }
        }
      }
      XCTAssertEqual(closed % 512, 0)
      XCTAssertEqual(set.armedCount(), capacity - 1)
    }
  }

  /// Destruction is exactly live-population linear because every live
  /// operation needs one terminal completion; it is never capacity quadratic.
  func testDestructionDrainBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      var drained: UInt64 = 0
      measureKernelOperations {
        for i in 0..<capacity {
          guard case .armed = set.begin(
            operation: UInt64(i), handleOwner: 77, handle: 100,
            key: UInt64(i), argument: 0, portToken: 99,
            requiredRights: TarwinRights.read,
            admissionValid: { true })
          else { return XCTFail("benchmark refill failed") }
        }
        set.drain { completion in
          XCTAssertEqual(completion.end, .objectDestroyed)
          drained &+= 1
        }
        XCTAssertEqual(set.armedCount(), 0)
      }
      XCTAssertEqual(drained % UInt64(capacity), 0)
    }
  }
  /// Complete asynchronous-wait admission remains constant-time underneath a
  /// full handle table and an almost-full exact-route population. The one
  /// free observer slot and route slot are recycled each iteration, so a
  /// population scan in resolution, routing, arming or cancellation is
  /// directly visible rather than hidden by an empty structure.
  func testCompleteWaitAsyncAdmissionBenchmarkAtScale() {
    let capacity = 4096
    let ids = KoidSource()
    guard let object = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.stream, maximumRights: 0xffff)
    else { return XCTFail("benchmark object creation failed") }
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(to: object)

    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
    var table = HandleTable(storage: cells, salt: 0x51)!
    var admittedHandle: UInt64 = 0
    for _ in 0..<capacity {
      guard case .installed(let handle) = table.install(
        header, rights: TarwinRights.defaultCreated)
      else { return XCTFail("benchmark handle population filled early") }
      admittedHandle = handle
    }

    let observerStorage = UnsafeMutableBufferPointer<SignalObserver>.allocate(capacity: 1)
    observerStorage.initialize(repeating: SignalObserver())
    let observerState = UnsafeMutablePointer<SignalObserverState>.allocate(capacity: 1)
    observerState.initialize(to: SignalObserverState())
    let observerBuckets = UnsafeMutableBufferPointer<SignalObserverHandleBucket>.allocate(capacity: 8)
    observerBuckets.initialize(repeating: SignalObserverHandleBucket())
    guard let observers = SignalObserverSet(
      observers: observerStorage, state: observerState, handleBuckets: observerBuckets)
    else { return XCTFail("observer benchmark creation failed") }

    let routes = UnsafeMutableBufferPointer<ObjectRevocationRoute>.allocate(capacity: capacity)
    let routeBuckets = UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>.allocate(capacity: 256)
    let routeState = UnsafeMutablePointer<ObjectRevocationRouterState>.allocate(capacity: 1)
    routeState.initialize(to: ObjectRevocationRouterState())
    guard let router = ObjectRevocationRouter(routes: routes, buckets: routeBuckets, state: routeState)
    else { return XCTFail("route benchmark creation failed") }
    for i in 0..<(capacity - 1) {
      guard case .admitted = router.begin(
        owner: 70, handle: UInt64(i) + 1, objectKoid: 900)
      else { return XCTFail("route benchmark population filled early") }
    }

    let portValue = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    portValue.initialize(to: 0x51)
    var armed: UInt64 = 0
    measureKernelOperations {
      for iteration in 0..<512 {
        let outcome = ObjectRightsLifetime.waitAsync(
          in: table.reader, handleOwner: 77, handle: admittedHandle,
          signals: TarwinSignal.readable, mode: .once,
          port: UnsafeRawPointer(portValue), key: UInt64(iteration),
          router: router, observers: observers,
          retire: { _ in },
          lockObject: { _ in }, unlockObject: { _ in }, post: { _ in })
        guard case .admitted(.armed(let ticket, delivered: false)) = outcome
        else { return XCTFail("complete wait benchmark admission failed") }
        guard case .settled = ObjectRightsLifetime.cancelObserver(
          observers: observers, ticket: ticket, objectKoid: header.pointee.koid,
          router: router, postObserverEnd: { _ in })
        else { return XCTFail("complete wait benchmark cancellation failed") }
        armed &+= 1
      }
    }
    XCTAssertEqual(armed % 512, 0)
    XCTAssertEqual(router.activeRouteCount, capacity - 1)

    table.drain(retire: { _ in })
    _ = header.pointee.release()
    header.deinitialize(count: 1)
    header.deallocate()
    cells.deinitialize()
    cells.deallocate()
    observerStorage.deinitialize()
    observerStorage.deallocate()
    observerState.deinitialize(count: 1)
    observerState.deallocate()
    observerBuckets.deinitialize()
    observerBuckets.deallocate()
    routeState.deinitialize(count: 1)
    routeState.deallocate()
    routes.deinitialize()
    routes.deallocate()
    routeBuckets.deinitialize()
    routeBuckets.deallocate()
    portValue.deinitialize(count: 1)
    portValue.deallocate()
  }

  /// Edge routing uses the exact handle's collision chain. Thousands of live
  /// routes for unrelated handles stay installed while one route is admitted
  /// and closed per iteration; the edge never scans objects or route storage.
  func testExactHandleRouteBenchmarkAtScale() {
    let capacity = 4096
    let routes = UnsafeMutableBufferPointer<ObjectRevocationRoute>.allocate(capacity: capacity)
    let buckets = UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>.allocate(capacity: 256)
    let state = UnsafeMutablePointer<ObjectRevocationRouterState>.allocate(capacity: 1)
    state.initialize(to: ObjectRevocationRouterState())
    let router = ObjectRevocationRouter(routes: routes, buckets: buckets, state: state)!
    for i in 0..<(capacity - 1) {
      guard case .admitted = router.begin(
        owner: 70, handle: UInt64(i) + 1, objectKoid: 500)
      else { return XCTFail("route benchmark setup filled early") }
    }
    XCTAssertEqual(router.activeRouteCount, capacity - 1)

    var closed: UInt64 = 0
    measureKernelOperations {
      for iteration in 0..<512 {
        let handle = (UInt64(1) << 61) + UInt64(iteration)
        guard case .admitted = router.begin(owner: 77, handle: handle, objectKoid: 900)
        else { return XCTFail("route benchmark admission failed") }
        guard case .withdrawn = router.close(owner: 77, handle: handle)
        else { return XCTFail("route benchmark close failed") }
        closed &+= 1
      }
    }
    XCTAssertEqual(closed % 512, 0)
    XCTAssertEqual(router.activeRouteCount, capacity - 1)

    state.deinitialize(count: 1)
    state.deallocate()
    routes.deinitialize()
    routes.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }

}
