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
    routeStorage = .allocate(capacity: routeCapacity)
    routeBuckets = .allocate(capacity: 8)
    routeState = .allocate(capacity: 1)
    routeState.initialize(to: ObjectRevocationRouterState())
    port = .allocate(capacity: 1)
    port.initialize(to: 0x5150)
    guard let observers = SignalObserverSet(observers: observerStorage, state: observerState),
      let operations = ObjectRightsRevocationSet(
        operations: operationStorage, state: operationState, handleBuckets: operationBuckets),
      let router = ObjectRevocationRouter(
        routes: routeStorage, buckets: routeBuckets, state: routeState)
    else { return nil }
    self.observers = observers
    self.operations = operations
    self.router = router
  }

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

final class ObjectRightsLifetimeTests: XCTestCase {
  func testSingleTerminalEdgesSettleExactlyOneRouteAndRejectStaleTickets() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 2, routes: 2)
    else { return XCTFail("fixture creation failed") }
    var sink = LifetimeCompletionSink()
    var tickets: [ObjectRightsOperationTicket] = []
    for operation: UInt64 in 1...2 {
      guard let ticket = armedTicket(ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: 501, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: 100, key: operation,
        argument: 0, portToken: fixture.portToken,
        requiredRights: TarwinRights.read, admissionValid: { true }))
      else { return XCTFail("admission refused") }
      tickets.append(ticket)
    }
    XCTAssertEqual(routerOperationCount(fixture.router), 2)

    XCTAssertEqual(
      ObjectRightsLifetime.completeOperation(
        operations: fixture.operations, ticket: tickets[0], objectKoid: 501,
        router: fixture.router, sink: &sink),
      .settled)
    XCTAssertEqual(sink.completions.map(\.end), [.completed])
    XCTAssertEqual(routerOperationCount(fixture.router), 1)

    XCTAssertEqual(
      ObjectRightsLifetime.cancelOperation(
        operations: fixture.operations, ticket: tickets[1], objectKoid: 501,
        router: fixture.router, sink: &sink),
      .settled)
    XCTAssertEqual(sink.completions.map(\.end), [.completed, .explicitCancellation])
    XCTAssertEqual(routerOperationCount(fixture.router), 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 0)

    XCTAssertEqual(
      ObjectRightsLifetime.cancelOperation(
        operations: fixture.operations, ticket: tickets[1], objectKoid: 501,
        router: fixture.router, sink: &sink),
      .stale)
    XCTAssertEqual(sink.completions.count, 2)
  }

  func testTerminalSettlementMismatchIsFailClosedEvidence() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 1, routes: 1)
    else { return XCTFail("fixture creation failed") }
    guard let ticket = armedTicket(ObjectRightsLifetime.beginOperation(
      router: fixture.router, objectKoid: 501, operations: fixture.operations,
      operation: 1, handleOwner: 77, handle: 100, key: 1,
      argument: 0, portToken: fixture.portToken,
      requiredRights: TarwinRights.read, admissionValid: { true }))
    else { return XCTFail("admission refused") }
    var sink = LifetimeCompletionSink()
    XCTAssertEqual(
      ObjectRightsLifetime.completeOperation(
        operations: fixture.operations, ticket: ticket, objectKoid: 502,
        router: fixture.router, sink: &sink),
      .inconsistent)
    XCTAssertEqual(sink.completions.count, 1)
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertEqual(fixture.router.finish(owner: 77, handle: 100, objectKoid: 501), .removed)
  }

  func testCloseAndDowngradeFacadePreserveTheExactRevocationLanes() {
    guard let fixture = RightsLifetimeFixture(observers: 1, operations: 4, routes: 4)
    else { return XCTFail("fixture creation failed") }
    var tickets: [ObjectRightsOperationTicket] = []
    for (operation, handle, rights) in [
      (UInt64(1), UInt64(100), TarwinRights.read),
      (2, 100, TarwinRights.write),
      (3, 101, TarwinRights.write),
    ] {
      guard let ticket = armedTicket(ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: 501, operations: fixture.operations,
        operation: operation, handleOwner: 77, handle: handle, key: operation,
        argument: 0, portToken: fixture.portToken, requiredRights: rights,
        admissionValid: { true }))
      else { return XCTFail("admission refused") }
      tickets.append(ticket)
    }
    var sink = LifetimeCompletionSink()
    let downgrade = ObjectRightsLifetime.downgradeHandle(
      router: fixture.router, owner: 77, handle: 100, revokedRights: TarwinRights.write,
      withOperations: { koid, operationSink, body in
        koid == 501 ? body(fixture.operations, &operationSink) : nil
      },
      sink: &sink)
    XCTAssertEqual(downgrade, .propagated(objectKoid: 501, cancelled: 1))
    XCTAssertEqual(sink.completions.map(\.operation), [2])
    XCTAssertEqual(fixture.operations.armedCount(), 2)

    let close = ObjectRightsLifetime.closeHandle(
      router: fixture.router, owner: 77, handle: 100,
      withOperations: { koid, operationSink, body in
        koid == 501 ? body(fixture.operations, &operationSink) : nil
      },
      sink: &sink)
    XCTAssertEqual(close, .propagated(objectKoid: 501, cancelled: 1))
    XCTAssertEqual(sink.completions.map(\.operation), [2, 1])
    XCTAssertEqual(fixture.operations.armedCount(), 1)
    XCTAssertEqual(fixture.router.activeRouteCount, 1)
    XCTAssertNotNil(tickets.last)
  }

  func testRightsAwareDestructionSettlesRoutesThenDrainsObserversInOrder() {
    guard let fixture = RightsLifetimeFixture(observers: 3, operations: 3, routes: 3)
    else { return XCTFail("fixture creation failed") }
    for operation: UInt64 in 1...3 {
      guard case .armed = ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: 501, operations: fixture.operations,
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
      objectKoid: 501,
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

  func testRoutedTerminalCompletionBenchmarkAtScale() {
    let capacity = 1024
    guard let fixture = RightsLifetimeFixture(
      observers: 1, operations: capacity, routes: capacity)
    else { return XCTFail("fixture creation failed") }
    for i in 0..<(capacity - 1) {
      guard case .armed = ObjectRightsLifetime.beginOperation(
        router: fixture.router, objectKoid: 501, operations: fixture.operations,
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
          router: fixture.router, objectKoid: 501, operations: fixture.operations,
          operation: UInt64(iteration), handleOwner: 77, handle: handle, key: 0,
          argument: 0, portToken: fixture.portToken,
          requiredRights: TarwinRights.read, admissionValid: { true })
        else { return XCTFail("routed benchmark admission failed") }
        XCTAssertEqual(
          ObjectRightsLifetime.completeOperation(
            operations: fixture.operations, ticket: ticket, objectKoid: 501,
            router: fixture.router, sink: &sink),
          .settled)
      }
    }
    XCTAssertEqual(sink.count % 256, 0)
    XCTAssertEqual(routerOperationCount(fixture.router), UInt64(capacity) - 1)
  }
}

private func routerOperationCount(_ router: borrowing ObjectRevocationRouter) -> UInt64 {
  router.activeOperationCount
}
