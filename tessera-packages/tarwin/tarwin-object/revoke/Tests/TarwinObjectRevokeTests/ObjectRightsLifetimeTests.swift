import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

private struct LifetimeCompletionSink: ObjectRightsOperationCompletionSink {
  var completions: [ObjectRightsOperationCompletion] = []
  mutating func postRevocationCompletion(_ completion: ObjectRightsOperationCompletion) {
    completions.append(completion)
  }
}

private struct CountingCompletionSink: ObjectRightsOperationCompletionSink {
  var count = 0
  mutating func postRevocationCompletion(_ completion: ObjectRightsOperationCompletion) {
    count += 1
  }
}

private final class RightsLifetimeFixture {
  let header: UnsafeMutablePointer<ObjectHeader>
  let observerStorage: UnsafeMutableBufferPointer<SignalObserver>
  let observerState: UnsafeMutablePointer<SignalObserverState>
  let operationStorage: UnsafeMutableBufferPointer<ObjectRightsOperation>
  let operationState: UnsafeMutablePointer<ObjectRightsOperationState>
  let operationBuckets: UnsafeMutableBufferPointer<ObjectRightsOperationHandleBucket>
  let observerBuckets: UnsafeMutableBufferPointer<SignalObserverHandleBucket>
  let routeStorage: UnsafeMutableBufferPointer<ObjectRevocationRoute>
  let routeBuckets: UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>
  let routeState: UnsafeMutablePointer<ObjectRevocationRouterState>
  let observers: SignalObserverSet
  let operations: ObjectRightsRevocationSet
  let router: ObjectRevocationRouter
  let port: UnsafeMutablePointer<UInt64>

  init?(observers observerCapacity: Int, operations operationCapacity: Int, routes routeCapacity: Int) {
    let ids = KoidSource()
    guard let value = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.stream, maximumRights: 0xffff)
    else { return nil }
    header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(to: value)
    observerStorage = .allocate(capacity: observerCapacity)
    observerStorage.initialize(repeating: SignalObserver())
    observerState = .allocate(capacity: 1)
    observerState.initialize(to: SignalObserverState())
    operationStorage = .allocate(capacity: operationCapacity)
    operationState = .allocate(capacity: 1)
    operationState.initialize(to: ObjectRightsOperationState())
    operationBuckets = .allocate(capacity: 8)
    observerBuckets = .allocate(capacity: 8)
    observerBuckets.initialize(repeating: SignalObserverHandleBucket())
    routeStorage = .allocate(capacity: routeCapacity)
    routeBuckets = .allocate(capacity: 8)
    routeState = .allocate(capacity: 1)
    routeState.initialize(to: ObjectRevocationRouterState())
    port = .allocate(capacity: 1)
    port.initialize(to: 0x5150)
    guard let observers = SignalObserverSet(
      observers: observerStorage, state: observerState, handleBuckets: observerBuckets),
      let operations = ObjectRightsRevocationSet(
        operations: operationStorage, state: operationState, handleBuckets: operationBuckets),
      let router = ObjectRevocationRouter(
        routes: routeStorage, buckets: routeBuckets, state: routeState)
    else { return nil }
    self.observers = observers
    self.operations = operations
    self.router = router
  }

  var objectKoid: UInt64 { header.pointee.koid }
  var rawPort: UnsafeRawPointer { UnsafeRawPointer(port) }
  var portToken: UInt64 { UInt64(UInt(bitPattern: port)) }

  deinit {
    operations.drain { _ in }
    observers.drain { _ in }
    _ = header.pointee.release()
    header.deinitialize(count: 1)
    header.deallocate()
    observerStorage.deinitialize()
    observerStorage.deallocate()
    observerState.deinitialize(count: 1)
    observerState.deallocate()
    operationStorage.deinitialize()
    operationStorage.deallocate()
    operationState.deinitialize(count: 1)
    operationState.deallocate()
    operationBuckets.deinitialize()
    operationBuckets.deallocate()
    observerBuckets.deinitialize()
    observerBuckets.deallocate()
    routeStorage.deinitialize()
    routeStorage.deallocate()
    routeBuckets.deinitialize()
    routeBuckets.deallocate()
    routeState.deinitialize(count: 1)
    routeState.deallocate()
    port.deinitialize(count: 1)
    port.deallocate()
  }
}

private func armedTicket(_ result: ObjectRightsOperationArm) -> ObjectRightsOperationTicket? {
  if case .armed(let ticket) = result { return ticket }
  return nil
}

private func armedObserverTicket(_ result: ObjectRightsObserverArm) -> SignalObserverTicket? {
  if case .armed(let ticket, _) = result { return ticket }
  return nil
}

private final class LifetimeEventLog {
  var events: [String] = []
}

private struct EventLoggingCompletionSink: ObjectRightsOperationCompletionSink {
  let log: LifetimeEventLog
  mutating func postRevocationCompletion(_ completion: ObjectRightsOperationCompletion) {
    log.events.append("operation:\(completion.operation)")
  }
}

private struct LifetimeObserverEndSink: ObjectRightsObserverEndSink {
  var ends: [SignalObserverEnd] = []
  mutating func postRevocationObserverEnd(_ end: SignalObserverEnd) {
    ends.append(end)
  }
}

/// Test lifecycle joining the revoking table to the fixture's one exact
/// object. It is deliberately the same shape a kernel object space uses: the
/// table supplies only owner/handle edge evidence, while the object lock body
/// is selected by the router's owning-koid answer.
private final class FixtureRevocationLifecycle: ObjectRevocationLifecycle {
  let fixture: RightsLifetimeFixture
  var operationSink = LifetimeCompletionSink()
  var observerSink = LifetimeObserverEndSink()
  var closeResults: [ObjectRevocationEdgePropagation] = []
  var downgradeResults: [ObjectRevocationEdgePropagation] = []
  var retirements = 0
  var transfers: [UInt64] = []
  var lastHandles: [UInt64] = []

  init(fixture: RightsLifetimeFixture) {
    self.fixture = fixture
  }

  func retireObject(_ header: UnsafePointer<ObjectHeader>) {
    retirements += 1
  }

  func handleClosed(process: UInt64, name: UInt64, processExit: Bool) {
    var operationSink = self.operationSink
    var observerSink = self.observerSink
    let result = ObjectRightsLifetime.closeHandle(
      router: fixture.router, owner: process, handle: name,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid
          ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink)
          : nil
      },
      sink: &operationSink,
      observerSink: &observerSink)
    self.operationSink = operationSink
    self.observerSink = observerSink
    closeResults.append(result)
  }

  func handleDowngraded(
    process: UInt64, name: UInt64, replacement: UInt64, revokedRights: UInt64
  ) {
    var operationSink = self.operationSink
    var observerSink = self.observerSink
    let result = ObjectRightsLifetime.downgradeHandle(
      router: fixture.router, owner: process, handle: name,
      replacementHandle: replacement, revokedRights: revokedRights,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid
          ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink)
          : nil
      },
      sink: &operationSink,
      observerSink: &observerSink)
    self.operationSink = operationSink
    self.observerSink = observerSink
    downgradeResults.append(result)
  }

  func handleTransferred(process: UInt64, name: UInt64) {
    transfers.append(name)
  }

  func lastHandleClosed(koid: UInt64, kind: UInt32) {
    lastHandles.append(koid)
  }
}

private struct EventLoggingObserverEndSink: ObjectRightsObserverEndSink {
  let log: LifetimeEventLog
  mutating func postRevocationObserverEnd(_ end: SignalObserverEnd) {
    log.events.append("observer:\(end.key)")
  }
}

final class ObjectRightsLifetimeTests: XCTestCase {
  func testSingleTerminalEdgesSettleExactlyOneRouteAndRejectStaleTickets() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 2, routes: 2)
    else { return XCTFail("fixture creation failed") }
    var sink = LifetimeCompletionSink()
    var tickets: [ObjectRightsOperationTicket] = []
    for operation: UInt64 in 1...2 {
      guard let ticket = armedTicket(ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: 100, key: operation,
        argument: 0, portToken: fixture.portToken,
        requiredRights: TarwinRights.read, admissionValid: { true }))
      else { return XCTFail("admission refused") }
      tickets.append(ticket)
    }
    XCTAssertEqual(routerOperationCount(fixture.router), 2)

    XCTAssertEqual(
      ObjectRightsLifetime.completeOperation(
        operations: fixture.operations, ticket: tickets[0], header: fixture.header.pointee,
        router: fixture.router, sink: &sink),
      .settled)
    XCTAssertEqual(sink.completions.map(\.end), [.completed])
    XCTAssertEqual(routerOperationCount(fixture.router), 1)

    XCTAssertEqual(
      ObjectRightsLifetime.cancelOperation(
        operations: fixture.operations, ticket: tickets[1], header: fixture.header.pointee,
        router: fixture.router, sink: &sink),
      .settled)
    XCTAssertEqual(sink.completions.map(\.end), [.completed, .explicitCancellation])
    XCTAssertEqual(routerOperationCount(fixture.router), 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)

    XCTAssertEqual(
      ObjectRightsLifetime.cancelOperation(
        operations: fixture.operations, ticket: tickets[1], header: fixture.header.pointee,
        router: fixture.router, sink: &sink),
      .stale)
    XCTAssertEqual(sink.completions.count, 2)
  }

  func testTerminalSettlementMismatchIsFailClosedEvidence() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    guard let ticket = armedTicket(ObjectRightsLifetime.beginOperation(
      router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
      operation: 1, handleOwner: 77, handle: 100, key: 1,
      argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.read, admissionValid: { true }))
    else { return XCTFail("admission refused") }
    var sink = LifetimeCompletionSink()
    XCTAssertEqual(
      fixture.operations.completeSettlingRoute(
        ticket, objectKoid: 502,
        router: fixture.router, sink: &sink),
      .inconsistent)
    XCTAssertEqual(sink.completions.count, 1)
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.finish(owner: 77, handle: 100, objectKoid: fixture.objectKoid), .removed)
  }

  func testCloseAndDowngradeFacadePreserveTheExactRevocationLanes() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 4, routes: 4)
    else { return XCTFail("fixture creation failed") }
    var tickets: [ObjectRightsOperationTicket] = []
    for (operation, handle, rights) in [
      (UInt64(1), UInt64(100), TarwinRights.read),
      (2, 100, TarwinRights.write),
      (3, 102, TarwinRights.write),
    ] {
      guard let ticket = armedTicket(ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: handle, key: operation,
        argument: 0, portToken: fixture.portToken, requiredRights: rights,
        admissionValid: { true }))
      else { return XCTFail("admission refused") }
      tickets.append(ticket)
    }
    var sink = LifetimeCompletionSink()
    var observerSink = LifetimeObserverEndSink()
    let downgrade = ObjectRightsLifetime.downgradeHandle(
      router: fixture.router, owner: 77, handle: 100, replacementHandle: 900, revokedRights: TarwinRights.write,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      },
      sink: &sink,
      observerSink: &observerSink)
    XCTAssertEqual(downgrade, .propagated(objectKoid: fixture.objectKoid, cancelled: 1))
    XCTAssertEqual(sink.completions.map(\.operation), [2])
    XCTAssertEqual(fixture.operations.armedCount(), 2)

    let staleClose = ObjectRightsLifetime.closeHandle(
      router: fixture.router, owner: 77, handle: 100,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      },
      sink: &sink,
      observerSink: &observerSink)
    XCTAssertEqual(staleClose, .noRoute)
    XCTAssertEqual(fixture.operations.armedCount(), 2)

    let replacementClose = ObjectRightsLifetime.closeHandle(
      router: fixture.router, owner: 77, handle: 900,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      },
      sink: &sink,
      observerSink: &observerSink)
    XCTAssertEqual(replacementClose, .propagated(objectKoid: fixture.objectKoid, cancelled: 1))
    XCTAssertEqual(sink.completions.map(\.operation), [2, 1])
    XCTAssertEqual(sink.completions.last?.end, .handleClosed)
    XCTAssertEqual(fixture.operations.armedCount(), 1)
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertNotNil(tickets.last)
  }

  /// The table-edge replacement evidence is not merely parallel bookkeeping:
  /// when the revoking table and object lifetime are composed, the exact
  /// withdrawn mask cancels only intersecting admissions and replacement close
  /// finds the survivor after migration. This is the end-to-end behavior a
  /// kernel object space must not have to reassemble incorrectly.
  func testRevokingTableReplacementEvidenceDrivesSelectiveMigrationAndClose() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 2, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var table = RevokingHandleTable(storage: storage, salt: 0x63, process: 77)!
    var lifecycle = FixtureRevocationLifecycle(fixture: fixture)
    let sourceRights = TarwinRights.duplicate | TarwinRights.read | TarwinRights.write
    guard case .installed(let original) = table.install(
      UnsafePointer(fixture.header), rights: sourceRights)
    else { return XCTFail("source handle installation failed") }

    for (operation, rights) in [
      (UInt64(1), TarwinRights.write),
      (UInt64(2), TarwinRights.read),
    ] {
      guard case .armed = ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: fixture.objectKoid,
        operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: original,
        key: operation, argument: 0, portToken: fixture.portToken,
        requiredRights: rights,
        admissionValid: {
          ObjectHandleAdmission.exactNameStillPublished(
            in: table.reader, name: original, retire: { _ in })
        })
      else { return XCTFail("operation admission failed") }
    }
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 2)

    let replacementMutation = table.replace(
      original, rights: TarwinRights.read, lifecycle: &lifecycle)
    guard case .installed(let replacement) = replacementMutation else {
      return XCTFail("replacement mutation failed")
    }
    XCTAssertEqual(lifecycle.downgradeResults, [
      .propagated(objectKoid: fixture.objectKoid, cancelled: 1)
    ])
    XCTAssertEqual(lifecycle.operationSink.completions.map(\.operation), [1])
    XCTAssertEqual(lifecycle.operationSink.completions.map(\.end), [.rightsDowngraded])
    XCTAssertEqual(fixture.operations.armedCount(), 1)
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)

    let close = table.closeDetailed(replacement, lifecycle: &lifecycle)
    XCTAssertTrue(close.closed)
    XCTAssertEqual(lifecycle.closeResults, [
      .propagated(objectKoid: fixture.objectKoid, cancelled: 1)
    ])
    XCTAssertEqual(lifecycle.operationSink.completions.map(\.operation), [1, 2])
    XCTAssertEqual(lifecycle.operationSink.completions.map(\.end), [
      .rightsDowngraded, .handleClosed,
    ])
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testRightsAwareDestructionSettlesRoutesThenDrainsObserversInOrder() {
    guard let fixture = RightsLifetimeFixture(observers: 3, operations: 3, routes: 3)
    else { return XCTFail("fixture creation failed") }
    for operation: UInt64 in 1...3 {
      guard case .armed = ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: 100 + operation, key: operation,
        argument: 0, portToken: fixture.portToken,
        requiredRights: TarwinRights.read, admissionValid: { true })
      else { return XCTFail("admission refused") }
    }
    _ = fixture.header.pointee.updateSignals(clear: 0, set: 1)
    var observerPosts: [UInt64] = []
    guard case .armed(_, delivered: true) = ObjectLifetime.armObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: 1, mode: .repeating, port: fixture.rawPort, key: 90,
      post: { observerPosts.append($0.key) })
    else { return XCTFail("repeating observer did not arm") }
    guard case .armed(_, delivered: false) = ObjectLifetime.armObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: 2, mode: .once, port: fixture.rawPort, key: 91, post: { _ in })
    else { return XCTFail("one-shot observer did not arm") }

    var sink = LifetimeCompletionSink()
    var observerEnds: [(UInt64, Bool)] = []
    _ = fixture.header.pointee.release()
    let evidence = ObjectRightsLifetime.destroy(
      header: fixture.header.pointee,
      observers: fixture.observers,
      operations: fixture.operations,
      router: fixture.router,
      sink: &sink,
      postObserverEnd: { observerEnds.append(($0.key, $0.completionInFlight)) })

    XCTAssertEqual(sink.completions.map(\.operation), [1, 2, 3])
    XCTAssertEqual(Set(sink.completions.map(\.end)), [.objectDestroyed])
    XCTAssertEqual(observerEnds.map(\.0), [90, 91])
    XCTAssertEqual(observerEnds.map(\.1), [true, false])
    XCTAssertEqual(
      evidence,
      ObjectRightsDestructionEvidence(
        operationsCancelled: 3, observersDrained: 2,
        repeatingCompletionsInFlight: 1, routesConsistent: true))
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
    XCTAssertEqual(routerOperationCount(fixture.router), 0)
    XCTAssertEqual(observerPosts, [90])
  }


  func testOwnedWaitAdmissionSignalDeliveryAndExplicitCancellationSettleRoutesExactly() {
    guard let fixture = RightsLifetimeFixture(observers: 3, operations: 1, routes: 4)
    else { return XCTFail("fixture creation failed") }
    var postings: [SignalPosting] = []
    guard let onceTicket = armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 10,
      handleOwner: 77, handle: 100,
      admissionValid: { true }, post: { postings.append($0) }))
    else { return XCTFail("one-shot wait did not arm") }
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    XCTAssertEqual(fixture.observers.armedCount(), 1)

    let publication = ObjectRightsLifetime.publishObserverSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: TarwinSignal.readable,
      router: fixture.router, post: { postings.append($0) })
    XCTAssertEqual(publication, ObjectRightsSignalPublication(
      signals: TarwinSignal.readable, routesConsistent: true))
    XCTAssertEqual(postings.count, 1)
    XCTAssertEqual(postings.first?.key, 10)
    XCTAssertEqual(postings.first?.terminal, true)
    XCTAssertEqual(postings.first?.handleOwner, 77)
    XCTAssertEqual(postings.first?.handle, 100)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(fixture.observers.armedCount(), 0)
    XCTAssertEqual(
      ObjectRightsLifetime.cancelObserver(
        observers: fixture.observers, ticket: onceTicket, header: fixture.header.pointee,
        router: fixture.router, postObserverEnd: { _ in }),
      .stale)

    guard let repeatingTicket = armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.writable, mode: .repeating,
      port: fixture.rawPort, key: 11,
      handleOwner: 77, handle: 101,
      admissionValid: { true }, post: { postings.append($0) }))
    else { return XCTFail("repeating wait did not arm") }
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    var ended: [(UInt64, UInt64, Bool)] = []
    XCTAssertEqual(
      ObjectRightsLifetime.cancelObserver(
        observers: fixture.observers, ticket: repeatingTicket, header: fixture.header.pointee,
        router: fixture.router,
        postObserverEnd: { ended.append(($0.key, $0.handle, $0.completionInFlight)) }),
      .settled)
    XCTAssertEqual(ended.count, 1)
    XCTAssertEqual(ended[0].0, 11)
    XCTAssertEqual(ended[0].1, 101)
    XCTAssertFalse(ended[0].2)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
  }

  /// Repeating wait delivery is consumption-gated but not terminal. The
  /// revocation composition must expose the acknowledgement edge while keeping
  /// the observer's exact route live until a real terminal edge; otherwise a
  /// complete object implementation would have to bypass ObjectRightsLifetime
  /// for the "last was taken and it still is" half of waitAsync.
  func testRepeatingCompletionAcknowledgementKeepsRouteAndRearmsExactly() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    var postings: [SignalPosting] = []
    guard let ticket = armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .repeating,
      port: fixture.rawPort, key: 70,
      handleOwner: 77, handle: 170,
      admissionValid: { true }, post: { postings.append($0) }))
    else { return XCTFail("repeating wait did not arm") }
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    XCTAssertTrue(postings.isEmpty)

    _ = ObjectRightsLifetime.publishObserverSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: TarwinSignal.readable,
      router: fixture.router,
      post: { postings.append($0) })
    XCTAssertEqual(postings.count, 1)
    XCTAssertEqual(postings.last?.terminal, false)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)

    // A second publication while the first completion is queued is not a new
    // delivery. Clearing the level also cannot synthesize one.
    _ = ObjectRightsLifetime.publishObserverSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: TarwinSignal.readable,
      router: fixture.router,
      post: { postings.append($0) })
    _ = ObjectRightsLifetime.publishObserverSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: TarwinSignal.readable, set: 0,
      router: fixture.router,
      post: { postings.append($0) })
    XCTAssertEqual(postings.count, 1)

    XCTAssertEqual(
      ObjectRightsLifetime.observerCompletionTaken(
        header: fixture.header.pointee, observers: fixture.observers,
        ticket: ticket, post: { postings.append($0) }),
      .acknowledged(delivered: false))
    XCTAssertEqual(postings.count, 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)

    _ = ObjectRightsLifetime.publishObserverSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: TarwinSignal.readable,
      router: fixture.router,
      post: { postings.append($0) })
    XCTAssertEqual(postings.count, 2)
    XCTAssertEqual(
      ObjectRightsLifetime.observerCompletionTaken(
        header: fixture.header.pointee, observers: fixture.observers,
        ticket: ticket, post: { postings.append($0) }),
      .acknowledged(delivered: true))
    XCTAssertEqual(postings.count, 3)
    XCTAssertTrue(postings.allSatisfy { !$0.terminal && $0.handle == 170 })
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)

    var ends: [SignalObserverEnd] = []
    XCTAssertEqual(
      ObjectRightsLifetime.cancelObserver(
        observers: fixture.observers, ticket: ticket,
        header: fixture.header.pointee, router: fixture.router,
        postObserverEnd: { ends.append($0) }),
      .settled)
    XCTAssertEqual(ends.count, 1)
    XCTAssertTrue(ends.first?.completionInFlight == true)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(
      ObjectRightsLifetime.observerCompletionTaken(
        header: fixture.header.pointee, observers: fixture.observers,
        ticket: ticket, post: { postings.append($0) }),
      .stale)
    XCTAssertEqual(postings.count, 3)
  }

  /// Edge wait acknowledgement is also consumption-gated but not terminal.
  /// Pending rises are retained as event evidence while the route stays live;
  /// only explicit cancellation, close, replacement withdrawal or destruction
  /// can retire the still-armed operation.
  func testEdgeCompletionAcknowledgementAccumulatesRisesAndKeepsRouteUntilCancel() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    var postings: [SignalPosting] = []
    guard let ticket = armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable | TarwinSignal.writable, mode: .edge,
      port: fixture.rawPort, key: 71,
      handleOwner: 77, handle: 171,
      admissionValid: { true }, post: { postings.append($0) }))
    else { return XCTFail("edge wait did not arm") }
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)

    // The first rise is the first completion. While userspace has not taken
    // it, a fall/rise of readable and a first rise of writable accumulate
    // behind one port completion rather than becoming independent packets.
    _ = ObjectRightsLifetime.publishObserverSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: TarwinSignal.readable,
      router: fixture.router,
      post: { postings.append($0) })
    _ = ObjectRightsLifetime.publishObserverSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: TarwinSignal.readable, set: 0,
      router: fixture.router,
      post: { postings.append($0) })
    _ = ObjectRightsLifetime.publishObserverSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: TarwinSignal.readable | TarwinSignal.writable,
      router: fixture.router,
      post: { postings.append($0) })
    XCTAssertEqual(postings.map(\.signals), [TarwinSignal.readable])
    XCTAssertEqual(fixture.router.activeOperationCount, 1)

    XCTAssertEqual(
      ObjectRightsLifetime.observerCompletionTaken(
        header: fixture.header.pointee, observers: fixture.observers,
        ticket: ticket, post: { postings.append($0) }),
      .acknowledged(delivered: true))
    XCTAssertEqual(postings.map(\.signals), [
      TarwinSignal.readable,
      TarwinSignal.readable | TarwinSignal.writable,
    ])
    XCTAssertTrue(postings.allSatisfy { !$0.terminal && $0.handle == 171 })
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)

    var ends: [SignalObserverEnd] = []
    XCTAssertEqual(
      ObjectRightsLifetime.cancelObserver(
        observers: fixture.observers, ticket: ticket,
        header: fixture.header.pointee, router: fixture.router,
        postObserverEnd: { ends.append($0) }),
      .settled)
    XCTAssertEqual(ends.count, 1)
    XCTAssertTrue(ends.first?.completionInFlight == true)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testZeroMaskOwnedWaitIsRoutedNeverPublishedAndCancelsExactly() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    var postings: [SignalPosting] = []
    guard let ticket = armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: 0, mode: .once,
      port: fixture.rawPort, key: 12,
      handleOwner: 77, handle: 100,
      admissionValid: { true }, post: { postings.append($0) }))
    else { return XCTFail("zero-mask owned wait did not arm") }
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.observers.armedCount(), 1)

    let publication = ObjectRightsLifetime.publishObserverSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: TarwinSignal.readable | TarwinSignal.writable,
      router: fixture.router, post: { postings.append($0) })
    XCTAssertTrue(publication.routesConsistent)
    XCTAssertTrue(postings.isEmpty)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)

    var ends: [SignalObserverEnd] = []
    XCTAssertEqual(
      ObjectRightsLifetime.cancelObserver(
        observers: fixture.observers, ticket: ticket, header: fixture.header.pointee,
        router: fixture.router, postObserverEnd: { ends.append($0) }),
      .settled)
    XCTAssertEqual(ends.map(\.key), [12])
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
  }

  func testCompleteOperationAdmissionComposesTypeRightsRouteExactObjectLockAndPublication() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x79)!
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let handle) = table.install(
      fixture.header, rights: TarwinRights.defaultCreated)
    else { return XCTFail("handle installation failed") }

    var lockEvents: [String] = []
    var publishedTicket: ObjectRightsOperationTicket?
    var publicationLockDepth = 0
    let outcome = ObjectRightsLifetime.beginOperation(
      in: table.reader, handleOwner: 77, handle: handle,
      expectedKind: TarwinKind.stream,
      operation: 900, key: 91, argument: 92, portToken: fixture.portToken,
      requiredRights: TarwinRights.read | TarwinRights.write,
      router: fixture.router, operations: fixture.operations,
      retire: { _ in },
      lockObject: { header in
        XCTAssertEqual(header, UnsafePointer(fixture.header))
        lockEvents.append("lock")
      },
      unlockObject: { _ in lockEvents.append("unlock") },
      publish: { ticket in
        publishedTicket = ticket
        publicationLockDepth = lockEvents.count
      })

    guard case .armed(let ticket) = outcome
    else { return XCTFail("complete operation admission did not arm") }
    XCTAssertEqual(publishedTicket, ticket)
    XCTAssertEqual(publicationLockDepth, 1)
    XCTAssertEqual(lockEvents, ["lock", "unlock"])
    XCTAssertEqual(fixture.operations.armedCount(), 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    var sink = LifetimeCompletionSink()
    XCTAssertEqual(
      ObjectRightsLifetime.cancelOperation(
        operations: fixture.operations, ticket: ticket, header: fixture.header.pointee,
        router: fixture.router, sink: &sink),
      .settled)
    XCTAssertEqual(sink.completions.map(\.end), [.explicitCancellation])
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testCompleteOperationAdmissionRevalidatesExactNameAtObjectLockEdge() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x7a)!
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let handle) = table.install(
      fixture.header, rights: TarwinRights.defaultCreated)
    else { return XCTFail("handle installation failed") }

    var publicationMade = false
    let outcome = ObjectRightsLifetime.beginOperation(
      in: table.reader, handleOwner: 77, handle: handle,
      expectedKind: TarwinKind.stream,
      operation: 901, key: 93, argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.read,
      router: fixture.router, operations: fixture.operations,
      retire: { _ in },
      lockObject: { _ in XCTAssertTrue(table.close(handle, retire: { _ in })) },
      unlockObject: { _ in },
      publish: { _ in publicationMade = true })

    XCTAssertEqual(outcome, .revokedBeforeAdmission)
    XCTAssertFalse(publicationMade)
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testCompleteOperationAdmissionRefusesWrongTypeAndMissingRightsBeforeObjectLock() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    var table = HandleTable(storage: storage, salt: 0x7b)!
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let typedHandle) = table.install(
      fixture.header, rights: TarwinRights.defaultCreated),
      case .installed(let narrowedHandle) = table.install(
        fixture.header, rights: TarwinRights.defaultCreated & ~TarwinRights.write)
    else { return XCTFail("handle installation failed") }

    var lockCount = 0
    let wrongType = ObjectRightsLifetime.beginOperation(
      in: table.reader, handleOwner: 77, handle: typedHandle,
      expectedKind: TarwinKind.port,
      operation: 902, key: 0, argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.read,
      router: fixture.router, operations: fixture.operations,
      retire: { _ in }, lockObject: { _ in lockCount += 1 }, unlockObject: { _ in },
      publish: { _ in XCTFail("a refused operation published") })
    let missingRight = ObjectRightsLifetime.beginOperation(
      in: table.reader, handleOwner: 77, handle: narrowedHandle,
      expectedKind: TarwinKind.stream,
      operation: 903, key: 0, argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.write,
      router: fixture.router, operations: fixture.operations,
      retire: { _ in }, lockObject: { _ in lockCount += 1 }, unlockObject: { _ in },
      publish: { _ in XCTFail("a refused operation published") })

    XCTAssertEqual(wrongType, .wrongType)
    XCTAssertEqual(missingRight, .accessDenied)
    XCTAssertEqual(lockCount, 0)
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testCompleteBlockingWaitAdmissionComposesGenericRightsRouteAndExactObjectLock() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x76)!
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let handle) = table.install(
      fixture.header, rights: TarwinRights.defaultCreated)
    else { return XCTFail("handle installation failed") }

    var lockEvents: [String] = []
    var lockSawPinnedObject = false
    let outcome = ObjectRightsLifetime.waitBlocking(
      in: table.reader, handleOwner: 77, handle: handle,
      signals: TarwinSignal.readable,
      operation: 700, key: 44, argument: 0, portToken: fixture.portToken,
      router: fixture.router, operations: fixture.operations,
      retire: { _ in },
      lockObject: { header in
        lockEvents.append("lock")
        lockSawPinnedObject = header == UnsafePointer(fixture.header)
      },
      unlockObject: { _ in lockEvents.append("unlock") })

    guard case .admitted(.armed(let ticket)) = outcome
    else { return XCTFail("complete blocking wait did not arm") }
    XCTAssertEqual(lockEvents, ["lock", "unlock"])
    XCTAssertTrue(lockSawPinnedObject)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    XCTAssertEqual(fixture.operations.armedCount(), 1)
    var sink = LifetimeCompletionSink()
    XCTAssertEqual(
      ObjectRightsLifetime.cancelOperation(
        operations: fixture.operations, ticket: ticket, header: fixture.header.pointee,
        router: fixture.router, sink: &sink),
      .settled)
    XCTAssertEqual(sink.completions.map(\.end), [.explicitCancellation])
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testCompleteBlockingWaitImmediateSatisfactionOccupiesNoRouteOrSlot() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x77)!
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let handle) = table.install(
      fixture.header, rights: TarwinRights.defaultCreated)
    else { return XCTFail("handle installation failed") }
    _ = fixture.header.pointee.updateSignals(clear: 0, set: TarwinSignal.readable)

    let outcome = ObjectRightsLifetime.waitBlocking(
      in: table.reader, handleOwner: 77, handle: handle,
      signals: TarwinSignal.readable,
      operation: 701, key: 45, argument: 0, portToken: fixture.portToken,
      router: fixture.router, operations: fixture.operations,
      retire: { _ in }, lockObject: { _ in }, unlockObject: { _ in })
    guard case .admitted(.satisfied(let bits)) = outcome
    else { return XCTFail("already satisfied blocking wait did not complete") }
    XCTAssertEqual(bits, TarwinSignal.readable)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(fixture.operations.armedCount(), 0)
  }

  func testCompleteBlockingWaitAdmissionRevalidatesExactNameAtObjectLockEdge() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x78)!
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let handle) = table.install(
      fixture.header, rights: TarwinRights.defaultCreated)
    else { return XCTFail("handle installation failed") }

    var lockEvents: [String] = []
    let outcome = ObjectRightsLifetime.waitBlocking(
      in: table.reader, handleOwner: 77, handle: handle,
      signals: TarwinSignal.readable,
      operation: 702, key: 46, argument: 0, portToken: fixture.portToken,
      router: fixture.router, operations: fixture.operations,
      retire: { _ in },
      lockObject: { _ in
        lockEvents.append("lock")
        XCTAssertTrue(table.close(handle, retire: { _ in }))
      },
      unlockObject: { _ in lockEvents.append("unlock") })

    guard case .admitted(let admission) = outcome else {
      return XCTFail("outer admission did not reach the object-lock edge")
    }
    XCTAssertEqual(admission, .revokedBeforeAdmission)
    XCTAssertEqual(lockEvents, ["lock", "unlock"])
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(fixture.operations.armedCount(), 0)
  }

  func testCompleteWaitAsyncAdmissionComposesGenericRightsRouteAndExactObjectLock() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x73)!
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let handle) = table.install(
      fixture.header, rights: TarwinRights.defaultCreated)
    else { return XCTFail("handle installation failed") }

    var lockEvents: [String] = []
    var lockSawPinnedObject = false
    var postings: [SignalPosting] = []
    let outcome = ObjectRightsLifetime.waitAsync(
      in: table.reader, handleOwner: 77, handle: handle,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 44,
      router: fixture.router, observers: fixture.observers,
      retire: { _ in },
      lockObject: { header in
        lockEvents.append("lock")
        lockSawPinnedObject = header == UnsafePointer(fixture.header)
      },
      unlockObject: { _ in lockEvents.append("unlock") },
      post: { postings.append($0) })

    guard case .admitted(let arm) = outcome,
      case .armed(let ticket, delivered: false) = arm
    else { return XCTFail("complete wait admission did not arm") }
    XCTAssertEqual(lockEvents, ["lock", "unlock"])
    XCTAssertTrue(lockSawPinnedObject)
    XCTAssertTrue(postings.isEmpty)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    XCTAssertEqual(fixture.observers.armedCount(), 1)
    XCTAssertEqual(
      ObjectRightsLifetime.cancelObserver(
        observers: fixture.observers, ticket: ticket, header: fixture.header.pointee,
        router: fixture.router, postObserverEnd: { _ in }),
      .settled)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testCompleteWaitAsyncAdmissionRevalidatesExactNameAtObjectLockEdge() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x74)!
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let handle) = table.install(
      fixture.header, rights: TarwinRights.defaultCreated)
    else { return XCTFail("handle installation failed") }

    var lockEvents: [String] = []
    let outcome = ObjectRightsLifetime.waitAsync(
      in: table.reader, handleOwner: 77, handle: handle,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 45,
      router: fixture.router, observers: fixture.observers,
      retire: { _ in },
      lockObject: { _ in
        lockEvents.append("lock")
        XCTAssertTrue(table.close(handle, retire: { _ in }))
      },
      unlockObject: { _ in lockEvents.append("unlock") },
      post: { _ in XCTFail("a revoked wait posted a completion") })

    guard case .admitted(let arm) = outcome else {
      return XCTFail("outer admission did not reach the object-lock edge")
    }
    XCTAssertEqual(arm, .revokedBeforeAdmission)
    XCTAssertEqual(lockEvents, ["lock", "unlock"])
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(fixture.observers.armedCount(), 0)
  }

  func testCompleteWaitAsyncAdmissionRefusesMissingWaitBeforeObjectLock() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: storage, salt: 0x75)!
    defer {
      table.drain(retire: { _ in })
      storage.deinitialize()
      storage.deallocate()
    }
    guard case .installed(let handle) = table.install(
      fixture.header, rights: TarwinRights.defaultCreated & ~TarwinRights.wait)
    else { return XCTFail("handle installation failed") }

    var lockEntered = false
    let outcome = ObjectRightsLifetime.waitAsync(
      in: table.reader, handleOwner: 77, handle: handle,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 46,
      router: fixture.router, observers: fixture.observers,
      retire: { _ in },
      lockObject: { _ in lockEntered = true },
      unlockObject: { _ in },
      post: { _ in XCTFail("an unauthorized wait posted a completion") })
    guard case .accessDenied = outcome else {
      return XCTFail("missing Wait was not refused by the generic plane")
    }
    XCTAssertFalse(lockEntered)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(fixture.observers.armedCount(), 0)
  }

  func testOwnedWaitImmediateCompletionAndRepeatingDeliveryHaveExactRouteLifetime() {
    guard let fixture = RightsLifetimeFixture(observers: 2, operations: 1, routes: 3)
    else { return XCTFail("fixture creation failed") }
    _ = fixture.header.pointee.updateSignals(clear: 0, set: TarwinSignal.readable)
    var postings: [SignalPosting] = []
    XCTAssertEqual(
      ObjectRightsLifetime.beginOwnedObserver(
        router: fixture.router,
        header: fixture.header.pointee, observers: fixture.observers,
        signals: TarwinSignal.readable, mode: .once,
        port: fixture.rawPort, key: 20,
        handleOwner: 77, handle: 100,
        admissionValid: { true }, post: { postings.append($0) }),
      .completed)
    XCTAssertEqual(postings.count, 1)
    XCTAssertEqual(postings.first?.terminal, true)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
    XCTAssertEqual(fixture.observers.armedCount(), 0)

    guard let repeatingTicket = armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .repeating,
      port: fixture.rawPort, key: 21,
      handleOwner: 77, handle: 101,
      admissionValid: { true }, post: { postings.append($0) }))
    else { return XCTFail("immediately satisfied repeating wait did not arm") }
    XCTAssertEqual(postings.count, 2)
    XCTAssertEqual(postings.last?.terminal, false)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    XCTAssertEqual(
      ObjectRightsLifetime.cancelObserver(
        observers: fixture.observers, ticket: repeatingTicket, header: fixture.header.pointee,
        router: fixture.router, postObserverEnd: { end in
          XCTAssertTrue(end.completionInFlight)
        }),
      .settled)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testOwnedWaitAdmissionRefusalsRollRouteBackExactly() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    XCTAssertEqual(
      ObjectRightsLifetime.beginOwnedObserver(
        router: fixture.router,
        header: fixture.header.pointee, observers: fixture.observers,
        signals: TarwinSignal.readable, mode: .once,
        port: fixture.rawPort, key: 30,
        handleOwner: 77, handle: 100,
        admissionValid: { false }, post: { _ in }),
      .revokedBeforeAdmission)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)

    guard armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 31,
      handleOwner: 77, handle: 100,
      admissionValid: { true }, post: { _ in })) != nil
    else { return XCTFail("first observer did not arm") }
    XCTAssertEqual(
      ObjectRightsLifetime.beginOwnedObserver(
        router: fixture.router,
        header: fixture.header.pointee, observers: fixture.observers,
        signals: TarwinSignal.readable, mode: .once,
        port: fixture.rawPort, key: 32,
        handleOwner: 77, handle: 101,
        admissionValid: { true }, post: { _ in }),
      .capacity)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    XCTAssertEqual(fixture.observers.armedCount(), 1)

    XCTAssertEqual(
      ObjectRightsLifetime.beginOwnedObserver(
        router: fixture.router,
        header: fixture.header.pointee, observers: fixture.observers,
        signals: TarwinSignal.readable, mode: .once,
        port: fixture.rawPort, key: 33,
        handleOwner: 0, handle: 101,
        admissionValid: { true }, post: { _ in }),
      .invalid)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
  }

  func testCloseFacadeCancelsOperationsThenOwnedObserversAndWithdrawsTheWholeRoute() {
    guard let fixture = RightsLifetimeFixture(observers: 4, operations: 3, routes: 4)
    else { return XCTFail("fixture creation failed") }
    for operation: UInt64 in 1...2 {
      guard case .armed = ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: 100, key: operation,
        argument: 0, portToken: fixture.portToken,
        requiredRights: TarwinRights.read, admissionValid: { true })
      else { return XCTFail("operation did not arm") }
    }
    for key in [UInt64(40), 41] {
      guard armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
        router: fixture.router,
        header: fixture.header.pointee, observers: fixture.observers,
        signals: TarwinSignal.readable, mode: .once,
        port: fixture.rawPort, key: key,
        handleOwner: 77, handle: 100,
        admissionValid: { true }, post: { _ in })) != nil
      else { return XCTFail("owned wait did not arm") }
    }
    guard armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 42,
      handleOwner: 77, handle: 101,
      admissionValid: { true }, post: { _ in })) != nil
    else { return XCTFail("duplicate-capability wait did not arm") }
    XCTAssertEqual(fixture.router.activeOperationCount, 5)

    let log = LifetimeEventLog()
    var sink = EventLoggingCompletionSink(log: log)
    var observerSink = EventLoggingObserverEndSink(log: log)
    let result = ObjectRightsLifetime.closeHandle(
      router: fixture.router, owner: 77, handle: 100,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      },
      sink: &sink,
      observerSink: &observerSink)
    XCTAssertEqual(result, .propagated(objectKoid: fixture.objectKoid, cancelled: 4))
    XCTAssertEqual(log.events, [
      "operation:1", "operation:2", "observer:40", "observer:41",
    ])
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.observers.armedCount(), 1)
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
  }

  func testDowngradeFacadeSelectsWaitOnlyWhenWaitIsWithdrawnAndSettlesEachRoute() {
    guard let fixture = RightsLifetimeFixture(observers: 3, operations: 3, routes: 4)
    else { return XCTFail("fixture creation failed") }
    guard case .armed = ObjectRightsLifetime.beginOperation(
      router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
      operation: 1, handleOwner: 77, handle: 100, key: 1,
      argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.read, admissionValid: { true })
    else { return XCTFail("read operation did not arm") }
    guard case .armed = ObjectRightsLifetime.beginOperation(
      router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
      operation: 2, handleOwner: 77, handle: 100, key: 2,
      argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.write, admissionValid: { true })
    else { return XCTFail("write operation did not arm") }
    guard armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 50,
      handleOwner: 77, handle: 100,
      admissionValid: { true }, post: { _ in })) != nil
    else { return XCTFail("owned wait did not arm") }
    XCTAssertEqual(fixture.router.activeOperationCount, 3)

    var sink = LifetimeCompletionSink()
    var observerSink = LifetimeObserverEndSink()
    let readDowngrade = ObjectRightsLifetime.downgradeHandle(
      router: fixture.router, owner: 77, handle: 100, replacementHandle: 101,
      revokedRights: TarwinRights.read,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      },
      sink: &sink,
      observerSink: &observerSink)
    XCTAssertEqual(readDowngrade, .propagated(objectKoid: fixture.objectKoid, cancelled: 1))
    XCTAssertEqual(sink.completions.map(\.operation), [1])
    XCTAssertTrue(observerSink.ends.isEmpty)
    XCTAssertEqual(fixture.observers.armedCount(), 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 2)

    let waitDowngrade = ObjectRightsLifetime.downgradeHandle(
      router: fixture.router, owner: 77, handle: 101, replacementHandle: 102,
      revokedRights: TarwinRights.wait,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      },
      sink: &sink,
      observerSink: &observerSink)
    XCTAssertEqual(waitDowngrade, .propagated(objectKoid: fixture.objectKoid, cancelled: 1))
    XCTAssertEqual(observerSink.ends.map(\.key), [50])
    XCTAssertEqual(fixture.observers.armedCount(), 0)
    XCTAssertEqual(fixture.operations.armedCount(), 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 1)
  }

  func testReplacementMigratesSurvivingOwnedWaitToReplacementCloseLane() {
    guard let fixture = RightsLifetimeFixture(observers: 2, operations: 1, routes: 2)
    else { return XCTFail("fixture creation failed") }
    guard armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 70,
      handleOwner: 77, handle: 100,
      admissionValid: { true }, post: { _ in })) != nil
    else { return XCTFail("owned wait did not arm") }
    var sink = LifetimeCompletionSink()
    var observerSink = LifetimeObserverEndSink()
    let downgrade = ObjectRightsLifetime.downgradeHandle(
      router: fixture.router, owner: 77, handle: 100, replacementHandle: 101,
      revokedRights: TarwinRights.write,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      }, sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(downgrade, .propagated(objectKoid: fixture.objectKoid, cancelled: 0))
    XCTAssertEqual(fixture.observers.armedCount(), 1)

    XCTAssertEqual(
      ObjectRightsLifetime.closeHandle(
        router: fixture.router, owner: 77, handle: 100,
        withObject: { koid, operationSink, observerEndSink, body in
          koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
        }, sink: &sink, observerSink: &observerSink),
      .noRoute)
    let close = ObjectRightsLifetime.closeHandle(
      router: fixture.router, owner: 77, handle: 101,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      }, sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(close, .propagated(objectKoid: fixture.objectKoid, cancelled: 1))
    XCTAssertEqual(observerSink.ends.map(\.key), [70])
    XCTAssertEqual(observerSink.ends.map(\.handle), [101])
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
  }

  func testReplacementRouteCountMismatchIsFailClosedEvidence() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    guard case .armed(let operationTicket) = ObjectRightsLifetime.beginOperation(
      router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
      operation: 1, handleOwner: 77, handle: 100, key: 1,
      argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.read, admissionValid: { true })
    else { return XCTFail("operation did not arm") }
    guard armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router,
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 80,
      handleOwner: 77, handle: 100,
      admissionValid: { true }, post: { _ in })) != nil
    else { return XCTFail("owned wait did not arm") }

    // Finish the operation behind the facade's back. This simulates corrupted
    // composition metadata: the registry population shrank while the exact
    // route retained its operation count. Migration must expose that mismatch
    // rather than report successful propagation.
    XCTAssertTrue(fixture.operations.complete(operationTicket) { _ in })
    var sink = LifetimeCompletionSink()
    var observerSink = LifetimeObserverEndSink()
    XCTAssertEqual(
      ObjectRightsLifetime.downgradeHandle(
        router: fixture.router, owner: 77, handle: 100, replacementHandle: 101,
        revokedRights: TarwinRights.write,
        withObject: { koid, operationSink, observerEndSink, body in
          koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
        }, sink: &sink, observerSink: &observerSink),
      .inconsistent(objectKoid: fixture.objectKoid, cancelled: 0))
  }

  func testReplacementMergesRacingAdmissionRouteAndCloseCancelsBothPopulations() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 2, routes: 2)
    else { return XCTFail("fixture creation failed") }
    for (operation, handle) in [(UInt64(1), UInt64(100)), (2, 101)] {
      guard case .armed = ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: handle, key: operation,
        argument: 0, portToken: fixture.portToken,
        requiredRights: TarwinRights.read, admissionValid: { true })
      else { return XCTFail("operation did not arm") }
    }
    XCTAssertEqual(fixture.router.activeRouteCount, 2)
    var sink = LifetimeCompletionSink()
    var observerSink = LifetimeObserverEndSink()
    let downgrade = ObjectRightsLifetime.downgradeHandle(
      router: fixture.router, owner: 77, handle: 100, replacementHandle: 101,
      revokedRights: TarwinRights.write,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      }, sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(downgrade, .propagated(objectKoid: fixture.objectKoid, cancelled: 0))
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.activeOperationCount, 2)

    let close = ObjectRightsLifetime.closeHandle(
      router: fixture.router, owner: 77, handle: 101,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      }, sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(close, .propagated(objectKoid: fixture.objectKoid, cancelled: 2))
    XCTAssertEqual(sink.completions.map(\.operation), [1, 2])
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testRightsAwareDestructionSettlesOwnedWaitRoutesAsWellAsOperations() {
    guard let fixture = RightsLifetimeFixture(observers: 3, operations: 2, routes: 4)
    else { return XCTFail("fixture creation failed") }
    guard case .armed = ObjectRightsLifetime.beginOperation(
      router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
      operation: 1, handleOwner: 77, handle: 100, key: 1,
      argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.read, admissionValid: { true })
    else { return XCTFail("operation did not arm") }
    for key in [UInt64(60), 61] {
      guard armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
        router: fixture.router,
        header: fixture.header.pointee, observers: fixture.observers,
        signals: TarwinSignal.readable, mode: .once,
        port: fixture.rawPort, key: key,
        handleOwner: 77, handle: 100 + key,
        admissionValid: { true }, post: { _ in })) != nil
      else { return XCTFail("owned wait did not arm") }
    }
    XCTAssertEqual(fixture.router.activeOperationCount, 3)

    var sink = LifetimeCompletionSink()
    var observerEnds: [UInt64] = []
    _ = fixture.header.pointee.release()
    let evidence = ObjectRightsLifetime.destroy(
      header: fixture.header.pointee,
      observers: fixture.observers,
      operations: fixture.operations,
      router: fixture.router,
      sink: &sink,
      postObserverEnd: { observerEnds.append($0.key) })
    XCTAssertEqual(evidence, ObjectRightsDestructionEvidence(
      operationsCancelled: 1, observersDrained: 2,
      repeatingCompletionsInFlight: 0, routesConsistent: true))
    XCTAssertEqual(sink.completions.map(\.operation), [1])
    XCTAssertEqual(observerEnds, [60, 61])
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }

  func testRoutedOwnedWaitSignalBenchmarkAtScale() {
    let capacity = 512
    guard let fixture = RightsLifetimeFixture(
      observers: capacity, operations: 1, routes: capacity)
    else { return XCTFail("fixture creation failed") }
    let sink = CountingCompletionSink()
    measureKernelOperations {
      for iteration in 0..<256 {
        let handle = UInt64(1000 + iteration)
        guard armedObserverTicket(ObjectRightsLifetime.beginOwnedObserver(
          router: fixture.router,
          header: fixture.header.pointee, observers: fixture.observers,
          signals: TarwinSignal.readable, mode: .once,
          port: fixture.rawPort, key: UInt64(iteration),
          handleOwner: 77, handle: handle,
          admissionValid: { true }, post: { _ in })) != nil
        else { return XCTFail("scale wait admission failed") }
      }
      let publication = ObjectRightsLifetime.publishObserverSignals(
        header: fixture.header.pointee, observers: fixture.observers,
        clear: 0, set: TarwinSignal.readable,
        router: fixture.router, post: { _ in })
      XCTAssertTrue(publication.routesConsistent)
      _ = fixture.header.pointee.updateSignals(clear: TarwinSignal.readable, set: 0)
    }
    XCTAssertEqual(routerOperationCount(fixture.router), 0)
    XCTAssertEqual(sink.count, 0)
  }

  func testRoutedTerminalCompletionBenchmarkAtScale() {
    let capacity = 1024
    guard let fixture = RightsLifetimeFixture(
      observers: 1, operations: capacity, routes: capacity)
    else { return XCTFail("fixture creation failed") }
    for i in 0..<(capacity - 1) {
      guard case .armed = ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
        operation: UInt64(i), handleOwner: 70, handle: UInt64(i) + 1, key: 0,
        argument: 0, portToken: fixture.portToken,
        requiredRights: TarwinRights.read, admissionValid: { true })
      else { return XCTFail("benchmark setup filled early") }
    }
    var sink = CountingCompletionSink()
    measureKernelOperations {
      for iteration in 0..<256 {
        let handle = (UInt64(1) << 60) + UInt64(iteration)
        guard case .armed(let ticket) = ObjectRightsLifetime.beginOperation(
          router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
          operation: UInt64(iteration), handleOwner: 77, handle: handle, key: 0,
          argument: 0, portToken: fixture.portToken,
          requiredRights: TarwinRights.read, admissionValid: { true })
        else { return XCTFail("routed benchmark admission failed") }
        XCTAssertEqual(
          ObjectRightsLifetime.completeOperation(
            operations: fixture.operations, ticket: ticket, header: fixture.header.pointee,
            router: fixture.router, sink: &sink),
          .settled)
      }
    }
    XCTAssertEqual(sink.count % 256, 0)
    XCTAssertEqual(routerOperationCount(fixture.router), UInt64(capacity) - 1)
  }

  func testBlockingWaitImmediateSatisfactionAndInvalidMasksOccupyNoRouteOrSlot() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    _ = fixture.header.pointee.updateSignals(
      clear: 0, set: TarwinSignal.readable | TarwinSignal.writable)
    XCTAssertEqual(
      ObjectRightsLifetime.beginBlockingWait(
        router: fixture.router,
        header: fixture.header.pointee, operations: fixture.operations,
        operation: 90, handleOwner: 77, handle: 100, key: 1,
        argument: 0, portToken: fixture.portToken,
        signals: TarwinSignal.readable, admissionValid: { true }),
      .satisfied(TarwinSignal.readable))
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)

    XCTAssertEqual(
      ObjectRightsLifetime.beginBlockingWait(
        router: fixture.router,
        header: fixture.header.pointee, operations: fixture.operations,
        operation: 91, handleOwner: 77, handle: 100, key: 1,
        argument: 0, portToken: fixture.portToken,
        signals: 0, admissionValid: { true }),
      .invalid)
    XCTAssertEqual(
      ObjectRightsLifetime.beginBlockingWait(
        router: fixture.router,
        header: fixture.header.pointee, operations: fixture.operations,
        operation: 91, handleOwner: 77, handle: 100, key: 1,
        argument: 0, portToken: fixture.portToken,
        signals: 1 << 16, admissionValid: { true }),
      .invalid)
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
  }

  func testBlockingWaitSignalPublicationCompletesInRegistrationOrderAndSettlesRoutes() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 4, routes: 4)
    else { return XCTFail("fixture creation failed") }
    guard case .armed = ObjectRightsLifetime.beginOperation(
      router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
      operation: 1, handleOwner: 77, handle: 100, key: 1,
      argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.read, admissionValid: { true })
    else { return XCTFail("ordinary operation did not arm") }
    var tickets: [ObjectRightsOperationTicket] = []
    for (operation, handle, mask) in [
      (UInt64(20), UInt64(100), TarwinSignal.readable),
      (21, 100, TarwinSignal.writable),
      (22, 101, TarwinSignal.readable),
    ] {
      guard case .armed(let ticket) = ObjectRightsLifetime.beginBlockingWait(
        router: fixture.router,
        header: fixture.header.pointee, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: handle, key: operation,
        argument: 0, portToken: fixture.portToken,
        signals: mask, admissionValid: { true })
      else { return XCTFail("blocking wait did not arm") }
      tickets.append(ticket)
    }
    XCTAssertEqual(fixture.router.activeOperationCount, 4)

    var sink = LifetimeCompletionSink()
    let publication = ObjectRightsLifetime.publishSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      operations: fixture.operations,
      clear: 0, set: TarwinSignal.readable,
      router: fixture.router,
      sink: &sink, post: { _ in XCTFail("no asynchronous observer was armed") })
    XCTAssertEqual(publication, ObjectRightsBlockingPublication(
      signals: TarwinSignal.readable, blockingWaitsCompleted: 2, routesConsistent: true))
    XCTAssertEqual(sink.completions.map(\.operation), [20, 22])
    XCTAssertEqual(sink.completions.map(\.end), [.completed, .completed])
    XCTAssertEqual(sink.completions.map(\.waitMask), [TarwinSignal.readable, TarwinSignal.readable])
    XCTAssertEqual(sink.completions.map(\.waitSignals), [TarwinSignal.readable, TarwinSignal.readable])
    XCTAssertEqual(fixture.operations.armedCount(), 2)
    XCTAssertEqual(fixture.router.activeOperationCount, 2)

    XCTAssertEqual(
      ObjectRightsLifetime.stopBlockingWait(
        operations: fixture.operations, ticket: tickets[0], header: fixture.header.pointee,
        router: fixture.router, sink: &sink),
      .stale)
    XCTAssertEqual(sink.completions.count, 2)
  }

  func testBlockingWaitCloseAndWaitDowngradeUseTheOrdinaryExactOperationLanes() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 4, routes: 4)
    else { return XCTFail("fixture creation failed") }
    for (operation, handle) in [(UInt64(30), UInt64(100)), (31, UInt64(101))] {
      guard case .armed = ObjectRightsLifetime.beginBlockingWait(
        router: fixture.router,
        header: fixture.header.pointee, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: handle, key: operation,
        argument: 0, portToken: fixture.portToken,
        signals: TarwinSignal.readable, admissionValid: { true })
      else { return XCTFail("blocking wait did not arm") }
    }
    var sink = LifetimeCompletionSink()
    var observerSink = LifetimeObserverEndSink()
    let noWaitLoss = ObjectRightsLifetime.downgradeHandle(
      router: fixture.router, owner: 77, handle: 100, replacementHandle: 900, revokedRights: TarwinRights.write,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      }, sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(noWaitLoss, .propagated(objectKoid: fixture.objectKoid, cancelled: 0))
    XCTAssertEqual(fixture.operations.armedCount(), 2)

    let waitLoss = ObjectRightsLifetime.downgradeHandle(
      router: fixture.router, owner: 77, handle: 900, replacementHandle: 901, revokedRights: TarwinRights.wait,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      }, sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(waitLoss, .propagated(objectKoid: fixture.objectKoid, cancelled: 1))
    XCTAssertEqual(sink.completions.map(\.operation), [30])
    XCTAssertEqual(sink.completions.first?.end, .rightsDowngraded)
    XCTAssertTrue(sink.completions.first?.cancelled == true)
    XCTAssertEqual(fixture.operations.armedCount(), 1)

    let close = ObjectRightsLifetime.closeHandle(
      router: fixture.router, owner: 77, handle: 101,
      withObject: { koid, operationSink, observerEndSink, body in
        koid == fixture.objectKoid ? body(fixture.operations, fixture.observers, &operationSink, &observerEndSink) : nil
      }, sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(close, .propagated(objectKoid: fixture.objectKoid, cancelled: 1))
    XCTAssertEqual(sink.completions.map(\.operation), [30, 31])
    XCTAssertEqual(sink.completions.last?.end, .handleClosed)
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
  }

  func testBlockingWaitTimeoutAndThreadStopAreExactlyOnceNonCancellationEndings() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 2, routes: 2)
    else { return XCTFail("fixture creation failed") }
    var tickets: [ObjectRightsOperationTicket] = []
    for operation in [UInt64(40), 41] {
      guard case .armed(let ticket) = ObjectRightsLifetime.beginBlockingWait(
        router: fixture.router,
        header: fixture.header.pointee, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: 100 + operation, key: operation,
        argument: 0, portToken: fixture.portToken,
        signals: TarwinSignal.readable, admissionValid: { true })
      else { return XCTFail("blocking wait did not arm") }
      tickets.append(ticket)
    }
    var sink = LifetimeCompletionSink()
    XCTAssertEqual(
      ObjectRightsLifetime.timeoutBlockingWait(
        operations: fixture.operations, ticket: tickets[0], header: fixture.header.pointee,
        router: fixture.router, sink: &sink),
      .settled)
    XCTAssertEqual(
      ObjectRightsLifetime.stopBlockingWait(
        operations: fixture.operations, ticket: tickets[1], header: fixture.header.pointee,
        router: fixture.router, sink: &sink),
      .settled)
    XCTAssertEqual(sink.completions.map(\.end), [.timeout, .threadStopped])
    XCTAssertEqual(sink.completions.map(\.cancelled), [false, false])
    XCTAssertEqual(sink.completions.map(\.waitSignals), [0, 0])
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
    XCTAssertEqual(
      ObjectRightsLifetime.timeoutBlockingWait(
        operations: fixture.operations, ticket: tickets[0], header: fixture.header.pointee,
        router: fixture.router, sink: &sink),
      .stale)
    XCTAssertEqual(sink.completions.count, 2)
  }

  func testBlockingWaitDestructionSharesOneRegistrationOrderWithOtherOperations() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 3, routes: 3)
    else { return XCTFail("fixture creation failed") }
    guard case .armed = ObjectRightsLifetime.beginOperation(
      router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
      operation: 50, handleOwner: 77, handle: 100, key: 50,
      argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.read, admissionValid: { true })
    else { return XCTFail("first operation did not arm") }
    guard case .armed = ObjectRightsLifetime.beginBlockingWait(
      router: fixture.router,
      header: fixture.header.pointee, operations: fixture.operations,
      operation: 51, handleOwner: 77, handle: 101, key: 51,
      argument: 0, portToken: fixture.portToken,
      signals: TarwinSignal.readable, admissionValid: { true })
    else { return XCTFail("blocking wait did not arm") }
    guard case .armed = ObjectRightsLifetime.beginOperation(
      router: fixture.router, objectKoid: fixture.objectKoid, operations: fixture.operations,
      operation: 52, handleOwner: 77, handle: 102, key: 52,
      argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.write, admissionValid: { true })
    else { return XCTFail("last operation did not arm") }

    var sink = LifetimeCompletionSink()
    _ = fixture.header.pointee.release()
    let evidence = ObjectRightsLifetime.destroy(
      header: fixture.header.pointee, observers: fixture.observers,
      operations: fixture.operations,
      router: fixture.router, sink: &sink, postObserverEnd: { _ in })
    XCTAssertEqual(evidence.operationsCancelled, 3)
    XCTAssertTrue(evidence.routesConsistent)
    XCTAssertEqual(sink.completions.map(\.operation), [50, 51, 52])
    XCTAssertEqual(sink.completions.map(\.end), [
      .objectDestroyed, .objectDestroyed, .objectDestroyed,
    ])
    XCTAssertEqual(sink.completions[1].waitMask, TarwinSignal.readable)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)
  }

  func testBlockingWaitPublicationBenchmarkAtObjectScale() {
    let capacity = 512
    guard let fixture = RightsLifetimeFixture(
      observers: 1, operations: capacity, routes: capacity)
    else { return XCTFail("fixture creation failed") }
    var sink = CountingCompletionSink()
    measureKernelOperations {
      for iteration in 0..<256 {
        let handle = UInt64(0x2000 + iteration)
        guard case .armed = ObjectRightsLifetime.beginBlockingWait(
          router: fixture.router,
          header: fixture.header.pointee, operations: fixture.operations,
          operation: UInt64(iteration) + 1, handleOwner: 77, handle: handle, key: 0,
          argument: 0, portToken: fixture.portToken,
          signals: TarwinSignal.readable, admissionValid: { true })
        else { return XCTFail("scale wait admission failed") }
      }
      let publication = ObjectRightsLifetime.publishSignals(
        header: fixture.header.pointee, observers: fixture.observers,
        operations: fixture.operations,
        clear: 0, set: TarwinSignal.readable,
        router: fixture.router,
        sink: &sink, post: { _ in })
      XCTAssertTrue(publication.routesConsistent)
      _ = fixture.header.pointee.updateSignals(clear: TarwinSignal.readable, set: 0)
    }
    XCTAssertEqual(sink.count % 256, 0)
    XCTAssertEqual(fixture.router.activeOperationCount, 0)
  }
}

private func routerOperationCount(_ router: borrowing ObjectRevocationRouter) -> UInt64 {
  router.activeOperationCount
}
