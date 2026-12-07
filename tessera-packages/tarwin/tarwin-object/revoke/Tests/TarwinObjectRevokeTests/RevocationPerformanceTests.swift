import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

private struct BenchmarkCompletionSink: ObjectRightsOperationCompletionSink {
  var count = 0
  mutating func postRevocationCompletion(_ completion: ObjectRightsOperationCompletion) {
    count += 1
  }
}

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

  /// A replacement that collides into the same modulo bucket must still scan
  /// that chain once. Repeating the adversarial single-bucket population makes
  /// the old relink-under-cursor behavior immediately visible as a hang rather
  /// than as a small behavioral-test timeout accident; correct migration is
  /// linear in the survivors it must move and leaves exact close ordering
  /// intact.
  func testSameBucketReplacementMigrationBenchmarkAtScale() {
    let capacity = 1024
    withPerformanceRevocationSet(capacity: capacity, buckets: 1) { set in
      var migrated: UInt64 = 0
      measureKernelOperations {
        for i in 0..<capacity {
          guard case .armed = set.begin(
            operation: UInt64(i), handleOwner: 77, handle: 100,
            key: UInt64(i), argument: 0, portToken: 99,
            requiredRights: TarwinRights.read,
            admissionValid: { true })
          else { return XCTFail("benchmark refill failed") }
        }
        XCTAssertEqual(set.migrateHandle(owner: 77, handle: 100, replacement: 101), capacity)
        migrated &+= UInt64(capacity)

        var closed: UInt64 = 0
        set.closeHandle(owner: 77, handle: 101) { completion in
          XCTAssertEqual(completion.end, .handleClosed)
          XCTAssertEqual(completion.handle, 101)
          closed &+= 1
        }
        XCTAssertEqual(closed, UInt64(capacity))
        XCTAssertEqual(set.armedCount(), 0)
      }
      XCTAssertNotEqual(migrated, 0)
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
  /// Complete ordinary-operation plus synchronous and asynchronous wait
  /// admission remains constant-time underneath a full handle table and an
  /// almost-full exact-route population. The one free operation slot,
  /// observer slot and route slot are recycled each iteration, so a
  /// population scan in resolution, routing, arming or cancellation is
  /// directly visible rather than hidden by an empty structure.
  func testCompleteWaitAdmissionBenchmarkAtScale() {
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

    let operationStorage = UnsafeMutableBufferPointer<ObjectRightsOperation>.allocate(capacity: 1)
    let operationState = UnsafeMutablePointer<ObjectRightsOperationState>.allocate(capacity: 1)
    operationState.initialize(to: ObjectRightsOperationState())
    let operationBuckets = UnsafeMutableBufferPointer<ObjectRightsOperationHandleBucket>.allocate(
      capacity: 8)
    guard let operations = ObjectRightsRevocationSet(
      operations: operationStorage, state: operationState, handleBuckets: operationBuckets)
    else { return XCTFail("operation benchmark creation failed") }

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
    var sink = BenchmarkCompletionSink()
    measureKernelOperations {
      for iteration in 0..<512 {
        let operationOutcome = ObjectRightsLifetime.beginOperation(
          in: table.reader, handleOwner: 77, handle: admittedHandle,
          expectedKind: TarwinKind.stream,
          operation: UInt64(iteration) + 20_000,
          key: UInt64(iteration), argument: 0, portToken: 99,
          requiredRights: TarwinRights.read,
          router: router, operations: operations,
          retire: { _ in }, lockObject: { _ in }, unlockObject: { _ in },
          publish: { _ in })
        guard case .armed(let operationTicket) = operationOutcome
        else { return XCTFail("complete operation benchmark admission failed") }
        guard case .settled = ObjectRightsLifetime.cancelOperation(
          operations: operations, ticket: operationTicket, header: header.pointee,
          router: router, sink: &sink)
        else { return XCTFail("complete operation benchmark cancellation failed") }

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
          observers: observers, ticket: ticket, header: header.pointee,
          router: router, postObserverEnd: { _ in })
        else { return XCTFail("complete wait benchmark cancellation failed") }

        let blockingOutcome = ObjectRightsLifetime.waitBlocking(
          in: table.reader, handleOwner: 77, handle: admittedHandle,
          signals: TarwinSignal.readable,
          operation: UInt64(iteration) + 10_000,
          key: UInt64(iteration), argument: 0, portToken: 99,
          router: router, operations: operations,
          retire: { _ in }, lockObject: { _ in }, unlockObject: { _ in })
        guard case .admitted(.armed(let blockingTicket)) = blockingOutcome
        else { return XCTFail("complete blocking wait benchmark admission failed") }
        guard case .settled = ObjectRightsLifetime.cancelOperation(
          operations: operations, ticket: blockingTicket, header: header.pointee,
          router: router, sink: &sink)
        else { return XCTFail("complete blocking wait benchmark cancellation failed") }
        armed &+= 1
      }
    }
    XCTAssertEqual(armed % 512, 0)
    XCTAssertEqual(sink.count % 1024, 0)
    XCTAssertEqual(router.activeRouteCount, capacity - 1)

    operations.drain { _ in }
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
    operationState.deinitialize(count: 1)
    operationState.deallocate()
    operationStorage.deinitialize()
    operationStorage.deallocate()
    operationBuckets.deinitialize()
    operationBuckets.deallocate()
    routeState.deinitialize(count: 1)
    routeState.deallocate()
    routes.deinitialize()
    routes.deallocate()
    routeBuckets.deinitialize()
    routeBuckets.deallocate()
    portValue.deinitialize(count: 1)
    portValue.deallocate()
  }

  /// Repeating completion acknowledgement is a direct generationed-slot edge.
  /// Thousands of armed observers and their exact routes stay live while every
  /// in-flight completion is taken once; a scan of the observer population,
  /// route mutation or route re-reservation would dominate this benchmark.
  func testRepeatingCompletionAcknowledgementBenchmarkAtScale() {
    let capacity = 2048
    let ids = KoidSource()
    guard let object = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.stream, maximumRights: 0xffff)
    else { return XCTFail("acknowledgement benchmark object creation failed") }
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(to: object)

    let observerStorage = UnsafeMutableBufferPointer<SignalObserver>.allocate(capacity: capacity)
    observerStorage.initialize(repeating: SignalObserver())
    let observerState = UnsafeMutablePointer<SignalObserverState>.allocate(capacity: 1)
    observerState.initialize(to: SignalObserverState())
    let observerBuckets = UnsafeMutableBufferPointer<SignalObserverHandleBucket>.allocate(capacity: 256)
    observerBuckets.initialize(repeating: SignalObserverHandleBucket())
    guard let observers = SignalObserverSet(
      observers: observerStorage, state: observerState, handleBuckets: observerBuckets)
    else { return XCTFail("acknowledgement benchmark observer creation failed") }

    let operationStorage = UnsafeMutableBufferPointer<ObjectRightsOperation>.allocate(capacity: 1)
    let operationState = UnsafeMutablePointer<ObjectRightsOperationState>.allocate(capacity: 1)
    operationState.initialize(to: ObjectRightsOperationState())
    let operationBuckets = UnsafeMutableBufferPointer<ObjectRightsOperationHandleBucket>.allocate(
      capacity: 8)
    guard let operations = ObjectRightsRevocationSet(
      operations: operationStorage, state: operationState, handleBuckets: operationBuckets)
    else { return XCTFail("acknowledgement benchmark operation creation failed") }

    let routes = UnsafeMutableBufferPointer<ObjectRevocationRoute>.allocate(capacity: capacity)
    let routeBuckets = UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>.allocate(capacity: 256)
    let routeState = UnsafeMutablePointer<ObjectRevocationRouterState>.allocate(capacity: 1)
    routeState.initialize(to: ObjectRevocationRouterState())
    guard let router = ObjectRevocationRouter(routes: routes, buckets: routeBuckets, state: routeState)
    else { return XCTFail("acknowledgement benchmark route creation failed") }
    let portValue = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    portValue.initialize(to: 0x52)
    defer {
      var sink = BenchmarkCompletionSink()
      _ = header.pointee.release()
      _ = ObjectRightsLifetime.destroy(
        header: header.pointee, observers: observers, operations: operations,
        router: router, sink: &sink, postObserverEnd: { _ in })
      header.deinitialize(count: 1)
      header.deallocate()
      observerStorage.deinitialize()
      observerStorage.deallocate()
      observerState.deinitialize(count: 1)
      observerState.deallocate()
      observerBuckets.deinitialize()
      observerBuckets.deallocate()
      operationStorage.deinitialize()
      operationStorage.deallocate()
      operationState.deinitialize(count: 1)
      operationState.deallocate()
      operationBuckets.deinitialize()
      operationBuckets.deallocate()
      routes.deinitialize()
      routes.deallocate()
      routeBuckets.deinitialize()
      routeBuckets.deallocate()
      routeState.deinitialize(count: 1)
      routeState.deallocate()
      portValue.deinitialize(count: 1)
      portValue.deallocate()
    }

    // Publish before any observer exists so arming each repeating wait leaves
    // exactly one completion in flight. The signal word then stays fixed for
    // the measured acknowledgement-only loop.
    _ = ObjectLifetime.publishSignals(
      header: header.pointee, observers: observers,
      clear: 0, set: TarwinSignal.readable, post: { _ in })
    var tickets: [SignalObserverTicket] = []
    tickets.reserveCapacity(capacity)
    for i in 0..<capacity {
      guard case .armed(let ticket, delivered: true) = ObjectRightsLifetime.beginOwnedObserver(
        router: router,
        header: header.pointee, observers: observers,
        signals: TarwinSignal.readable, mode: .repeating,
        port: UnsafeRawPointer(portValue), key: UInt64(i),
        handleOwner: 70, handle: UInt64(i) + 1,
        admissionValid: { true }, post: { _ in })
      else { return XCTFail("acknowledgement benchmark setup arming failed") }
      tickets.append(ticket)
    }
    XCTAssertEqual(router.activeRouteCount, capacity)
    XCTAssertEqual(router.activeOperationCount, UInt64(capacity))

    var delivered: UInt64 = 0
    var recycled: UInt64 = 0
    measureKernelOperations {
      for index in tickets.indices {
        let ticket = tickets[index]
        let outcome = ObjectRightsLifetime.observerCompletionTaken(
          header: header.pointee, observers: observers,
          ticket: ticket,
          post: { posting in
            XCTAssertFalse(posting.terminal)
            delivered &+= 1
          })
        XCTAssertEqual(outcome, .acknowledged(delivered: true))

        // Restore one in-flight completion for the next repetition using only
        // constant-time exact-handle edges. Keeping this recycle inside the
        // measured population makes a scan in acknowledgement, cancellation,
        // route settlement or re-admission visible at scale.
        XCTAssertEqual(
          ObjectRightsLifetime.cancelObserver(
            observers: observers, ticket: ticket,
            header: header.pointee, router: router,
            postObserverEnd: { end in
              XCTAssertTrue(end.completionInFlight)
              recycled &+= 1
            }),
          .settled)
        guard case .armed(let replacement, delivered: true) = ObjectRightsLifetime.beginOwnedObserver(
          router: router,
          header: header.pointee, observers: observers,
          signals: TarwinSignal.readable, mode: .repeating,
          port: UnsafeRawPointer(portValue), key: UInt64(index),
          handleOwner: 70, handle: UInt64(index) + 1,
          admissionValid: { true }, post: { _ in })
        else { return XCTFail("acknowledgement benchmark recycling failed") }
        tickets[index] = replacement
      }
    }
    XCTAssertEqual(delivered % UInt64(capacity), 0)
    XCTAssertEqual(recycled % UInt64(capacity), 0)
    XCTAssertEqual(observers.armedCount(), capacity)
    XCTAssertEqual(router.activeRouteCount, capacity)
    XCTAssertEqual(router.activeOperationCount, UInt64(capacity))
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
