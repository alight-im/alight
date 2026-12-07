import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

private struct SpaceCompletionSink: ObjectRightsOperationCompletionSink {
  var completions: [ObjectRightsOperationCompletion] = []
  mutating func postRevocationCompletion(_ completion: ObjectRightsOperationCompletion) {
    completions.append(completion)
  }
}

private struct SpaceObserverSink: ObjectRightsObserverEndSink {
  var ends: [SignalObserverEnd] = []
  mutating func postRevocationObserverEnd(_ end: SignalObserverEnd) {
    ends.append(end)
  }
}

/// One host copy of the exact storage shape a kernel object owner pins: the
/// header, the rights-aware operation set and the signal observer set live in
/// separate fixed storage, while the object-space registration stores only
/// their addresses.
private final class SpaceObjectFixture {
  let header: UnsafeMutablePointer<ObjectHeader>
  let operationSlots: UnsafeMutableBufferPointer<ObjectRightsOperation>
  let operationState: UnsafeMutablePointer<ObjectRightsOperationState>
  let operationBuckets: UnsafeMutableBufferPointer<ObjectRightsOperationHandleBucket>
  let observerSlots: UnsafeMutableBufferPointer<SignalObserver>
  let observerState: UnsafeMutablePointer<SignalObserverState>
  let observerBuckets: UnsafeMutableBufferPointer<SignalObserverHandleBucket>
  let operations: UnsafeMutablePointer<ObjectRightsRevocationSet>
  let observers: UnsafeMutablePointer<SignalObserverSet>
  let port: UnsafeMutablePointer<UInt64>
  var lockCount = 0
  var unlockCount = 0

  private init(
    header: UnsafeMutablePointer<ObjectHeader>,
    operationSlots: UnsafeMutableBufferPointer<ObjectRightsOperation>,
    operationState: UnsafeMutablePointer<ObjectRightsOperationState>,
    operationBuckets: UnsafeMutableBufferPointer<ObjectRightsOperationHandleBucket>,
    observerSlots: UnsafeMutableBufferPointer<SignalObserver>,
    observerState: UnsafeMutablePointer<SignalObserverState>,
    observerBuckets: UnsafeMutableBufferPointer<SignalObserverHandleBucket>,
    operations: UnsafeMutablePointer<ObjectRightsRevocationSet>,
    observers: UnsafeMutablePointer<SignalObserverSet>,
    port: UnsafeMutablePointer<UInt64>
  ) {
    self.header = header
    self.operationSlots = operationSlots
    self.operationState = operationState
    self.operationBuckets = operationBuckets
    self.observerSlots = observerSlots
    self.observerState = observerState
    self.observerBuckets = observerBuckets
    self.operations = operations
    self.observers = observers
    self.port = port
  }

  static func make(
    source: borrowing KoidSource,
    kind: UInt32 = TarwinKind.stream,
    operationCapacity: Int = 8,
    observerCapacity: Int = 8
  ) -> SpaceObjectFixture? {
    guard let headerValue = ObjectHeader(
      source: source, ownerJob: 1, kind: kind, maximumRights: 0xffff)
    else { return nil }
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(to: headerValue)

    let operationSlots = UnsafeMutableBufferPointer<ObjectRightsOperation>.allocate(
      capacity: operationCapacity)
    let operationState = UnsafeMutablePointer<ObjectRightsOperationState>.allocate(capacity: 1)
    operationState.initialize(to: ObjectRightsOperationState())
    let operationBuckets = UnsafeMutableBufferPointer<ObjectRightsOperationHandleBucket>.allocate(
      capacity: 8)

    let observerSlots = UnsafeMutableBufferPointer<SignalObserver>.allocate(
      capacity: observerCapacity)
    observerSlots.initialize(repeating: SignalObserver())
    let observerState = UnsafeMutablePointer<SignalObserverState>.allocate(capacity: 1)
    observerState.initialize(to: SignalObserverState())
    let observerBuckets = UnsafeMutableBufferPointer<SignalObserverHandleBucket>.allocate(capacity: 8)
    observerBuckets.initialize(repeating: SignalObserverHandleBucket())

    guard let operationsValue = ObjectRightsRevocationSet(
      operations: operationSlots, state: operationState, handleBuckets: operationBuckets),
      let observersValue = SignalObserverSet(
        observers: observerSlots, state: observerState, handleBuckets: observerBuckets)
    else {
      operationState.deinitialize(count: 1)
      operationState.deallocate()
      operationSlots.deallocate()
      operationBuckets.deallocate()
      observerSlots.deinitialize()
      observerSlots.deallocate()
      observerState.deinitialize(count: 1)
      observerState.deallocate()
      observerBuckets.deinitialize()
      observerBuckets.deallocate()
      header.deinitialize(count: 1)
      header.deallocate()
      return nil
    }

    let operations = UnsafeMutablePointer<ObjectRightsRevocationSet>.allocate(capacity: 1)
    operations.initialize(to: operationsValue)
    let observers = UnsafeMutablePointer<SignalObserverSet>.allocate(capacity: 1)
    observers.initialize(to: observersValue)
    let port = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    port.initialize(to: 0x5150)
    return SpaceObjectFixture(
      header: header, operationSlots: operationSlots, operationState: operationState,
      operationBuckets: operationBuckets, observerSlots: observerSlots,
      observerState: observerState, observerBuckets: observerBuckets,
      operations: operations, observers: observers, port: port)
  }

  var koid: UInt64 { header.pointee.koid }
  var operationsPointer: UnsafePointer<ObjectRightsRevocationSet> {
    UnsafePointer(operations)
  }
  var observersPointer: UnsafePointer<SignalObserverSet> {
    UnsafePointer(observers)
  }
  var rawPort: UnsafeRawPointer { UnsafeRawPointer(port) }
  var portToken: UInt64 { UInt64(UInt(bitPattern: port)) }

  func lockObject(_ header: UnsafePointer<ObjectHeader>) {
    XCTAssertEqual(header, UnsafePointer(self.header))
    lockCount += 1
  }

  func unlockObject(_ header: UnsafePointer<ObjectHeader>) {
    XCTAssertEqual(header, UnsafePointer(self.header))
    unlockCount += 1
  }

  deinit {
    operations.pointee.drain { _ in }
    observers.pointee.drain { _ in }
    operations.deinitialize(count: 1)
    operations.deallocate()
    observers.deinitialize(count: 1)
    observers.deallocate()
    _ = header.pointee.release()
    header.deinitialize(count: 1)
    header.deallocate()
    operationSlots.deinitialize()
    operationSlots.deallocate()
    operationState.deinitialize(count: 1)
    operationState.deallocate()
    operationBuckets.deinitialize()
    operationBuckets.deallocate()
    observerSlots.deinitialize()
    observerSlots.deallocate()
    observerState.deinitialize(count: 1)
    observerState.deallocate()
    observerBuckets.deinitialize()
    observerBuckets.deallocate()
    port.deinitialize(count: 1)
    port.deallocate()
  }
}

/// Fixed object-space and router storage. Production kernels pin this storage
/// beside their other object pools; tests allocate it on the host but use the
/// same fixed-capacity operations.
private final class ObjectSpaceFixture {
  let records: UnsafeMutableBufferPointer<ObjectRevocationObjectRecord>
  let objectBuckets: UnsafeMutableBufferPointer<ObjectRevocationObjectBucket>
  let objectState: UnsafeMutablePointer<ObjectRevocationObjectSpaceState>
  let space: UnsafeMutablePointer<ObjectRevocationObjectSpace>
  let routeSlots: UnsafeMutableBufferPointer<ObjectRevocationRoute>
  let routeBuckets: UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>
  let routeState: UnsafeMutablePointer<ObjectRevocationRouterState>
  let router: UnsafeMutablePointer<ObjectRevocationRouter>

  private init(
    records: UnsafeMutableBufferPointer<ObjectRevocationObjectRecord>,
    objectBuckets: UnsafeMutableBufferPointer<ObjectRevocationObjectBucket>,
    objectState: UnsafeMutablePointer<ObjectRevocationObjectSpaceState>,
    space: UnsafeMutablePointer<ObjectRevocationObjectSpace>,
    routeSlots: UnsafeMutableBufferPointer<ObjectRevocationRoute>,
    routeBuckets: UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>,
    routeState: UnsafeMutablePointer<ObjectRevocationRouterState>,
    router: UnsafeMutablePointer<ObjectRevocationRouter>
  ) {
    self.records = records
    self.objectBuckets = objectBuckets
    self.objectState = objectState
    self.space = space
    self.routeSlots = routeSlots
    self.routeBuckets = routeBuckets
    self.routeState = routeState
    self.router = router
  }

  static func make(objectCapacity: Int, routeCapacity: Int) -> ObjectSpaceFixture? {
    let records = UnsafeMutableBufferPointer<ObjectRevocationObjectRecord>.allocate(
      capacity: objectCapacity)
    let objectBuckets = UnsafeMutableBufferPointer<ObjectRevocationObjectBucket>.allocate(
      capacity: 64)
    let objectState = UnsafeMutablePointer<ObjectRevocationObjectSpaceState>.allocate(capacity: 1)
    objectState.initialize(to: ObjectRevocationObjectSpaceState())
    guard let spaceValue = ObjectRevocationObjectSpace(
      objects: records, buckets: objectBuckets, state: objectState)
    else {
      records.deallocate()
      objectBuckets.deallocate()
      objectState.deinitialize(count: 1)
      objectState.deallocate()
      return nil
    }
    let space = UnsafeMutablePointer<ObjectRevocationObjectSpace>.allocate(capacity: 1)
    space.initialize(to: spaceValue)

    let routeSlots = UnsafeMutableBufferPointer<ObjectRevocationRoute>.allocate(
      capacity: routeCapacity)
    let routeBuckets = UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>.allocate(
      capacity: 64)
    let routeState = UnsafeMutablePointer<ObjectRevocationRouterState>.allocate(capacity: 1)
    routeState.initialize(to: ObjectRevocationRouterState())
    guard let routerValue = ObjectRevocationRouter(
      routes: routeSlots, buckets: routeBuckets, state: routeState)
    else {
      space.deinitialize(count: 1)
      space.deallocate()
      records.deinitialize()
      records.deallocate()
      objectBuckets.deinitialize()
      objectBuckets.deallocate()
      objectState.deinitialize(count: 1)
      objectState.deallocate()
      routeSlots.deallocate()
      routeBuckets.deallocate()
      routeState.deinitialize(count: 1)
      routeState.deallocate()
      return nil
    }
    let router = UnsafeMutablePointer<ObjectRevocationRouter>.allocate(capacity: 1)
    router.initialize(to: routerValue)
    return ObjectSpaceFixture(
      records: records, objectBuckets: objectBuckets, objectState: objectState, space: space,
      routeSlots: routeSlots, routeBuckets: routeBuckets, routeState: routeState, router: router)
  }

  func register(_ object: SpaceObjectFixture) -> ObjectRevocationObjectRegistration {
    space.pointee.register(
      header: UnsafePointer(object.header), operations: object.operationsPointer,
      observers: object.observersPointer)
  }

  deinit {
    space.deinitialize(count: 1)
    space.deallocate()
    router.deinitialize(count: 1)
    router.deallocate()
    records.deinitialize()
    records.deallocate()
    objectBuckets.deinitialize()
    objectBuckets.deallocate()
    objectState.deinitialize(count: 1)
    objectState.deallocate()
    routeSlots.deinitialize()
    routeSlots.deallocate()
    routeBuckets.deinitialize()
    routeBuckets.deallocate()
    routeState.deinitialize(count: 1)
    routeState.deallocate()
  }
}

private func armOperation(
  _ object: SpaceObjectFixture,
  router: borrowing ObjectRevocationRouter,
  operation: UInt64,
  handle: UInt64,
  rights: UInt64
) -> Bool {
  guard case .armed = ObjectRightsLifetime.beginOperation(
    router: router, objectKoid: object.koid,
    operations: object.operations.pointee,
    operation: operation, handleOwner: 77, handle: handle, key: operation,
    argument: 0, portToken: object.portToken, requiredRights: rights,
    admissionValid: { true })
  else { return false }
  return true
}

/// Admit through the same shard-selection rule the production machine uses.
/// The separate router fixtures make cross-shard destruction evidence real:
/// routes owned by different exact edges can live in independently pinned
/// routers rather than in one host convenience table.
private func shardedOperationTicket(
  _ object: SpaceObjectFixture,
  routers: [ObjectSpaceFixture],
  owner: UInt64,
  operation: UInt64,
  handle: UInt64,
  rights: UInt64
) -> ObjectRightsOperationTicket? {
  let shard = ObjectRevocationRouter.shardIndex(
    owner: owner, handle: handle, shardCount: routers.count)
  guard case .armed(let ticket) = ObjectRightsLifetime.beginOperation(
    router: routers[shard].router.pointee, objectKoid: object.koid,
    operations: object.operations.pointee,
    operation: operation, handleOwner: owner, handle: handle, key: operation,
    argument: 0, portToken: object.portToken, requiredRights: rights,
    admissionValid: { true })
  else { return nil }
  return ticket
}

private func armShardedOperation(
  _ object: SpaceObjectFixture,
  routers: [ObjectSpaceFixture],
  owner: UInt64,
  operation: UInt64,
  handle: UInt64,
  rights: UInt64
) -> Bool {
  shardedOperationTicket(
    object, routers: routers, owner: owner,
    operation: operation, handle: handle, rights: rights) != nil
}

/// Host machine implementing the production lifecycle adapter contract. The
/// object lookup scans only the handful of fixtures in the test; production
/// owners derive their object slot from the exact header address instead.
private struct SpaceLifecycleMachine: ObjectRevocationShardedSpaceMachine {
  let objects: [SpaceObjectFixture]
  let spaces: [UnsafePointer<ObjectRevocationObjectSpace>]
  var routers: [UnsafePointer<ObjectRevocationRouter>] = []
  var spaceLockCount = 0
  var spaceUnlockCount = 0
  var routerLockCount = 0
  var routerUnlockCount = 0
  var lockEvents: [String] = []
  var completions: [ObjectRightsOperationCompletion] = []
  var observerEnds: [SignalObserverEnd] = []
  var closeResults: [ObjectRevocationEdgePropagation] = []
  var downgradeResults: [ObjectRevocationEdgePropagation] = []
  var retirements = 0
  var transfers: [UInt64] = []
  var lastHandles: [UInt64] = []

  private func object(for header: UnsafePointer<ObjectHeader>) -> SpaceObjectFixture? {
    objects.first { UnsafePointer($0.header) == header }
  }

  mutating func lockRevocationObjectSpace(
    koid: UInt64
  ) -> UnsafePointer<ObjectRevocationObjectSpace>? {
    XCTAssertTrue(objects.contains { $0.koid == koid })
    spaceLockCount += 1
    lockEvents.append("space-lock")
    let shard = ObjectRevocationObjectSpace.shardIndex(koid: koid, shardCount: spaces.count)
    return spaces[shard]
  }

  mutating func unlockRevocationObjectSpace(koid: UInt64) {
    XCTAssertTrue(objects.contains { $0.koid == koid })
    spaceUnlockCount += 1
    lockEvents.append("space-unlock")
  }

  mutating func lockRevocationRouter(
    owner: UInt64, handle: UInt64
  ) -> UnsafePointer<ObjectRevocationRouter>? {
    guard !routers.isEmpty else { return nil }
    routerLockCount += 1
    lockEvents.append("router-lock")
    let shard = ObjectRevocationRouter.shardIndex(
      owner: owner, handle: handle, shardCount: routers.count)
    return routers[shard]
  }

  mutating func unlockRevocationRouter(owner: UInt64, handle: UInt64) {
    routerUnlockCount += 1
    lockEvents.append("router-unlock")
  }

  mutating func lockRevocationObject(_ header: UnsafePointer<ObjectHeader>) {
    guard let object = object(for: header) else {
      XCTFail("machine asked to lock an unregistered object")
      return
    }
    lockEvents.append("object-lock")
    object.lockObject(header)
  }

  mutating func unlockRevocationObject(_ header: UnsafePointer<ObjectHeader>) {
    guard let object = object(for: header) else {
      XCTFail("machine asked to unlock an unregistered object")
      return
    }
    object.unlockObject(header)
    lockEvents.append("object-unlock")
  }

  mutating func postRevocationOperationCompletion(
    _ completion: ObjectRightsOperationCompletion
  ) {
    completions.append(completion)
  }

  mutating func postRevocationObserverEnd(_ end: SignalObserverEnd) {
    observerEnds.append(end)
  }

  mutating func retireRevocationObject(_ header: UnsafePointer<ObjectHeader>) {
    retirements += 1
  }

  mutating func revocationHandleTransferred(process: UInt64, name: UInt64) {
    transfers.append(name)
  }

  mutating func revocationLastHandleClosed(koid: UInt64, kind: UInt32) {
    lastHandles.append(koid)
  }

  mutating func revocationClosePropagated(_ result: ObjectRevocationEdgePropagation) {
    closeResults.append(result)
  }

  mutating func revocationDowngradePropagated(_ result: ObjectRevocationEdgePropagation) {
    downgradeResults.append(result)
  }
}

final class ObjectSpaceTests: XCTestCase {
  func testRegistrationIndexesExactObjectsAndRefusesInvalidReuse() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let other = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 4)
    else { return XCTFail("fixture creation failed") }

    XCTAssertEqual(fixture.register(object), .registered)
    XCTAssertEqual(fixture.space.pointee.activeObjectCount, 1)
    XCTAssertTrue(fixture.space.pointee.contains(koid: object.koid))
    XCTAssertEqual(fixture.register(object), .duplicate)
    XCTAssertEqual(fixture.register(other), .capacity)

    XCTAssertEqual(
      fixture.space.pointee.unregister(
        header: UnsafePointer(object.header), operations: other.operationsPointer,
        observers: object.observersPointer),
      .objectMismatch)
    XCTAssertEqual(
      fixture.space.pointee.unregister(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .unregistered)
    XCTAssertFalse(fixture.space.pointee.contains(koid: object.koid))
    XCTAssertEqual(fixture.space.pointee.activeObjectCount, 0)

    XCTAssertEqual(fixture.register(other), .registered)
    XCTAssertTrue(fixture.space.pointee.contains(koid: other.koid))
  }

  func testCloseSelectsTheRoutedObjectUnderItsExactLockOnly() {
    let ids = KoidSource()
    guard let first = SpaceObjectFixture.make(source: ids),
      let middle = SpaceObjectFixture.make(source: ids),
      let last = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 3, routeCapacity: 8)
    else { return XCTFail("fixture creation failed") }
    for object in [first, middle, last] {
      XCTAssertEqual(fixture.register(object), .registered)
    }

    XCTAssertTrue(armOperation(
      first, router: fixture.router.pointee, operation: 1, handle: 101,
      rights: TarwinRights.read))
    XCTAssertTrue(armOperation(
      middle, router: fixture.router.pointee, operation: 2, handle: 102,
      rights: TarwinRights.read))
    XCTAssertTrue(armOperation(
      last, router: fixture.router.pointee, operation: 3, handle: 103,
      rights: TarwinRights.read))

    let lockObject: (UnsafePointer<ObjectHeader>) -> Void = { header in
      switch header {
      case UnsafePointer(first.header): first.lockObject(header)
      case UnsafePointer(middle.header): middle.lockObject(header)
      case UnsafePointer(last.header): last.lockObject(header)
      default: XCTFail("object space selected an unregistered header")
      }
    }
    let unlockObject: (UnsafePointer<ObjectHeader>) -> Void = { header in
      switch header {
      case UnsafePointer(first.header): first.unlockObject(header)
      case UnsafePointer(middle.header): middle.unlockObject(header)
      case UnsafePointer(last.header): last.unlockObject(header)
      default: XCTFail("object space released an unregistered header")
      }
    }
    var sink = SpaceCompletionSink()
    var observerSink = SpaceObserverSink()
    let result = fixture.space.pointee.closeHandle(
      router: fixture.router.pointee, owner: 77, handle: 102,
      lockObject: lockObject,
      unlockObject: unlockObject,
      sink: &sink, observerSink: &observerSink)

    XCTAssertEqual(result, .propagated(objectKoid: middle.koid, cancelled: 1))
    XCTAssertEqual(sink.completions.map(\.operation), [2])
    XCTAssertEqual(sink.completions.map(\.end), [.handleClosed])
    XCTAssertEqual(first.operations.pointee.armedCount(), 1)
    XCTAssertEqual(middle.operations.pointee.armedCount(), 0)
    XCTAssertEqual(last.operations.pointee.armedCount(), 1)
    XCTAssertEqual(middle.lockCount, 1)
    XCTAssertEqual(middle.unlockCount, 1)
    XCTAssertEqual(first.lockCount, 0)
    XCTAssertEqual(last.lockCount, 0)
    XCTAssertEqual(fixture.router.pointee.activeOperationCount, 2)

    let missing = fixture.space.pointee.closeHandle(
      router: fixture.router.pointee, owner: 77, handle: 999,
      lockObject: lockObject,
      unlockObject: unlockObject,
      sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(missing, .noRoute)
    XCTAssertEqual(middle.lockCount, 1)
  }

  func testDowngradeCancelsIntersectingWorkAndMigratesSurvivingOperationsAndObservers() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let noise = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 2, routeCapacity: 8)
    else { return XCTFail("fixture creation failed") }
    XCTAssertEqual(fixture.register(object), .registered)
    XCTAssertEqual(fixture.register(noise), .registered)

    XCTAssertTrue(armOperation(
      object, router: fixture.router.pointee, operation: 1, handle: 100,
      rights: TarwinRights.write))
    XCTAssertTrue(armOperation(
      object, router: fixture.router.pointee, operation: 2, handle: 100,
      rights: TarwinRights.read))
    XCTAssertTrue(armOperation(
      noise, router: fixture.router.pointee, operation: 3, handle: 300,
      rights: TarwinRights.write))
    guard case .armed(_, delivered: false) = ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router.pointee,
      header: object.header.pointee, observers: object.observers.pointee,
      signals: TarwinSignal.readable, mode: .once,
      port: object.rawPort, key: 90, handleOwner: 77, handle: 100,
      admissionValid: { true }, post: { _ in })
    else { return XCTFail("observer admission failed") }

    var sink = SpaceCompletionSink()
    var observerSink = SpaceObserverSink()
    let downgrade = fixture.space.pointee.downgradeHandle(
      router: fixture.router.pointee, owner: 77, handle: 100,
      replacementHandle: 200, revokedRights: TarwinRights.write,
      lockObject: { object.lockObject($0) },
      unlockObject: { object.unlockObject($0) },
      sink: &sink, observerSink: &observerSink)

    XCTAssertEqual(downgrade, .propagated(objectKoid: object.koid, cancelled: 1))
    XCTAssertEqual(sink.completions.map(\.operation), [1])
    XCTAssertEqual(sink.completions.map(\.end), [.rightsDowngraded])
    XCTAssertTrue(observerSink.ends.isEmpty)
    XCTAssertEqual(object.operations.pointee.armedCount(), 1)
    XCTAssertEqual(object.observers.pointee.armedCount(), 1)
    XCTAssertEqual(noise.operations.pointee.armedCount(), 1)
    XCTAssertEqual(object.lockCount, 1)
    XCTAssertEqual(noise.lockCount, 0)

    let close = fixture.space.pointee.closeHandle(
      router: fixture.router.pointee, owner: 77, handle: 200,
      lockObject: { object.lockObject($0) },
      unlockObject: { object.unlockObject($0) },
      sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(close, .propagated(objectKoid: object.koid, cancelled: 2))
    XCTAssertEqual(sink.completions.map(\.operation), [1, 2])
    XCTAssertEqual(sink.completions.map(\.end), [.rightsDowngraded, .handleClosed])
    XCTAssertEqual(observerSink.ends.map(\.key), [90])
    XCTAssertEqual(object.operations.pointee.armedCount(), 0)
    XCTAssertEqual(object.observers.pointee.armedCount(), 0)
    XCTAssertEqual(fixture.router.pointee.activeOperationCount, 1)
  }

  func testWaitWithdrawalCancelsAsyncWaitsWhileUnrelatedRightsSurvive() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 4)
    else { return XCTFail("fixture creation failed") }
    XCTAssertEqual(fixture.register(object), .registered)
    guard case .armed = ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router.pointee,
      header: object.header.pointee, observers: object.observers.pointee,
      signals: TarwinSignal.readable, mode: .repeating,
      port: object.rawPort, key: 44, handleOwner: 77, handle: 100,
      admissionValid: { true }, post: { _ in })
    else { return XCTFail("observer admission failed") }
    XCTAssertTrue(armOperation(
      object, router: fixture.router.pointee, operation: 8, handle: 100,
      rights: TarwinRights.read))

    var sink = SpaceCompletionSink()
    var observerSink = SpaceObserverSink()
    let result = fixture.space.pointee.downgradeHandle(
      router: fixture.router.pointee, owner: 77, handle: 100,
      replacementHandle: 200, revokedRights: TarwinRights.wait,
      lockObject: { object.lockObject($0) },
      unlockObject: { object.unlockObject($0) },
      sink: &sink, observerSink: &observerSink)

    XCTAssertEqual(result, .propagated(objectKoid: object.koid, cancelled: 1))
    XCTAssertTrue(sink.completions.isEmpty)
    XCTAssertEqual(observerSink.ends.map(\.key), [44])
    XCTAssertEqual(object.observers.pointee.armedCount(), 0)
    XCTAssertEqual(object.operations.pointee.armedCount(), 1)
    XCTAssertEqual(fixture.router.pointee.activeOperationCount, 1)
  }

  func testDestroyLockedDrainsBothHalvesUnregistersAndLeavesNoRoute() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 4)
    else { return XCTFail("fixture creation failed") }
    XCTAssertEqual(fixture.register(object), .registered)
    XCTAssertTrue(armOperation(
      object, router: fixture.router.pointee, operation: 1, handle: 100,
      rights: TarwinRights.read))
    guard case .armed = ObjectRightsLifetime.beginOwnedObserver(
      router: fixture.router.pointee,
      header: object.header.pointee, observers: object.observers.pointee,
      signals: TarwinSignal.readable, mode: .once,
      port: object.rawPort, key: 91, handleOwner: 77, handle: 101,
      admissionValid: { true }, post: { _ in })
    else { return XCTFail("observer admission failed") }

    var sink = SpaceCompletionSink()
    var observerEnds: [UInt64] = []
    _ = object.header.pointee.release()
    let evidence = fixture.space.pointee.destroyLocked(
      header: UnsafePointer(object.header),
      operations: object.operationsPointer,
      observers: object.observersPointer,
      router: fixture.router.pointee,
      lockObject: { object.lockObject($0) },
      unlockObject: { object.unlockObject($0) },
      sink: &sink,
      postObserverEnd: { observerEnds.append($0.key) })

    XCTAssertEqual(
      evidence,
      ObjectRightsDestructionEvidence(
        operationsCancelled: 1, observersDrained: 1,
        repeatingCompletionsInFlight: 0, routesConsistent: true))
    XCTAssertEqual(sink.completions.map(\.operation), [1])
    XCTAssertEqual(sink.completions.map(\.end), [.objectDestroyed])
    XCTAssertEqual(observerEnds, [91])
    XCTAssertEqual(object.lockCount, 1)
    XCTAssertEqual(object.unlockCount, 1)
    XCTAssertFalse(fixture.space.pointee.contains(koid: object.koid))
    XCTAssertEqual(fixture.space.pointee.activeObjectCount, 0)
    XCTAssertEqual(fixture.router.pointee.activeRouteCount, 0)

    var observerSink = SpaceObserverSink()
    let close = fixture.space.pointee.closeHandle(
      router: fixture.router.pointee, owner: 77, handle: 100,
      lockObject: { object.lockObject($0) },
      unlockObject: { object.unlockObject($0) },
      sink: &sink, observerSink: &observerSink)
    XCTAssertEqual(close, .noRoute)
    XCTAssertEqual(object.lockCount, 1)
  }

  /// Object creation uses the same lifecycle adapter edge as propagation: the
  /// immutable koid selects and locks the shard before the registration is
  /// published, while duplicate publication remains corruption evidence rather
  /// than replacement of live state.
  func testLifecycleAdapterRegistrationSelectsShardAndPublishesObject() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1),
      let otherShard = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    let shards = [UnsafePointer(fixture.space), UnsafePointer(otherShard.space)]

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(objects: [object], spaces: shards))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationSpaceLifecycle(
      router: UnsafePointer(fixture.router), machine: machine)

    XCTAssertEqual(
      lifecycle.registerObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .registered)
    let shard = ObjectRevocationObjectSpace.shardIndex(koid: object.koid, shardCount: shards.count)
    XCTAssertEqual(shards[shard].pointee.activeObjectCount, 1)
    XCTAssertEqual(shards[1 - shard].pointee.activeObjectCount, 0)
    XCTAssertEqual(machine.pointee.spaceLockCount, 1)
    XCTAssertEqual(machine.pointee.spaceUnlockCount, 1)

    XCTAssertEqual(
      lifecycle.registerObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .duplicate)
    XCTAssertEqual(machine.pointee.spaceLockCount, 2)
    XCTAssertEqual(machine.pointee.spaceUnlockCount, 2)
    XCTAssertEqual(shards[shard].pointee.activeObjectCount, 1)
  }

  /// The production adapter is the whole lifecycle wiring: table replacement
  /// evidence enters it, object-space propagation cancels the exact write
  /// operation and migrates the survivor, and replacement close finds that
  /// inherited operation without any composition-local lookup closure.
  func testRevokingTableUsesProductionObjectSpaceLifecycleAdapter() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 2),
      let otherShard = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    let shards = [UnsafePointer(fixture.space), UnsafePointer(otherShard.space)]
    let objectShard = ObjectRevocationObjectSpace.shardIndex(koid: object.koid, shardCount: shards.count)
    XCTAssertEqual(
      objectShard == 0 ? fixture.register(object) : otherShard.register(object), .registered)

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(objects: [object], spaces: shards))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationSpaceLifecycle(
      router: UnsafePointer(fixture.router), machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x63, process: 77)
    else { return XCTFail("table creation failed") }
    let sourceRights = TarwinRights.duplicate | TarwinRights.read | TarwinRights.write
    guard case .installed(let original) = table.install(
      UnsafePointer(object.header), rights: sourceRights)
    else { return XCTFail("source handle installation failed") }

    for (operation, rights) in [
      (UInt64(1), TarwinRights.write),
      (UInt64(2), TarwinRights.read),
    ] {
      guard case .armed = ObjectRightsLifetime.beginOperation(
        router: fixture.router.pointee, objectKoid: object.koid,
        operations: object.operations.pointee,
        operation: operation, handleOwner: 77, handle: original,
        key: operation, argument: 0, portToken: object.portToken,
        requiredRights: rights,
        admissionValid: {
          ObjectHandleAdmission.exactNameStillPublished(
            in: table.reader, name: original, retire: { _ in })
        })
      else { return XCTFail("operation admission failed") }
    }

    guard case .installed(let replacement) = table.replace(
      original, rights: TarwinRights.read, lifecycle: &lifecycle)
    else { return XCTFail("replacement failed") }
    XCTAssertEqual(machine.pointee.downgradeResults, [
      .propagated(objectKoid: object.koid, cancelled: 1)
    ])
    XCTAssertEqual(machine.pointee.completions.map(\.operation), [1])
    XCTAssertEqual(machine.pointee.completions.map(\.end), [.rightsDowngraded])
    XCTAssertEqual(object.lockCount, 1)
    XCTAssertEqual(object.unlockCount, 1)
    XCTAssertEqual(machine.pointee.spaceLockCount, 1)
    XCTAssertEqual(machine.pointee.spaceUnlockCount, 1)
    XCTAssertEqual(fixture.router.pointee.activeOperationCount, 1)

    XCTAssertTrue(table.closeDetailed(replacement, lifecycle: &lifecycle).closed)
    XCTAssertEqual(machine.pointee.closeResults, [
      .propagated(objectKoid: object.koid, cancelled: 1)
    ])
    XCTAssertEqual(machine.pointee.completions.map(\.operation), [1, 2])
    XCTAssertEqual(machine.pointee.completions.map(\.end), [
      .rightsDowngraded, .handleClosed,
    ])
    XCTAssertEqual(object.lockCount, 2)
    XCTAssertEqual(object.unlockCount, 2)
    XCTAssertEqual(machine.pointee.spaceLockCount, 2)
    XCTAssertEqual(machine.pointee.spaceUnlockCount, 2)
    XCTAssertEqual(object.operations.pointee.armedCount(), 0)
    XCTAssertEqual(fixture.router.pointee.activeOperationCount, 0)
  }

  /// Nonfinal object-reference release neither locks nor drains revocation
  /// state. The unique final-release winner enters terminal destruction once;
  /// a later attempt is already-released evidence rather than a second
  /// destruction edge.
  func testReleaseAndDestroyOnlyFinalWinnerEntersTerminalSpace() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    XCTAssertEqual(fixture.register(object), .registered)
    XCTAssertTrue(object.header.pointee.retainIfLive())

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)]))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationSpaceLifecycle(
      router: UnsafePointer(fixture.router), machine: machine)

    XCTAssertEqual(
      lifecycle.releaseAndDestroyObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .stillLive)
    XCTAssertEqual(machine.pointee.spaceLockCount, 0)
    XCTAssertTrue(fixture.space.pointee.contains(koid: object.koid))

    XCTAssertEqual(
      lifecycle.releaseAndDestroyObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .destroyed(ObjectRightsDestructionEvidence(
        operationsCancelled: 0, observersDrained: 0,
        repeatingCompletionsInFlight: 0, routesConsistent: true)))
    XCTAssertEqual(machine.pointee.spaceLockCount, 1)
    XCTAssertFalse(fixture.space.pointee.contains(koid: object.koid))

    XCTAssertEqual(
      lifecycle.releaseAndDestroyObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .alreadyReleased)
    XCTAssertEqual(machine.pointee.spaceLockCount, 1)
  }

  /// Final release of an unregistered object cannot manufacture a second
  /// destruction winner or retrofit revocation state. The edge reports
  /// missing-registration corruption once; because the reference word is
  /// already terminal, a repeated call is already-released evidence.
  func testReleaseAndDestroyMissingRegistrationIsTerminalCorruptionEvidence() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)]))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationSpaceLifecycle(
      router: UnsafePointer(fixture.router), machine: machine)

    XCTAssertEqual(
      lifecycle.releaseAndDestroyObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .missingRegistration)
    XCTAssertEqual(machine.pointee.spaceLockCount, 1)
    XCTAssertEqual(machine.pointee.spaceUnlockCount, 1)
    XCTAssertEqual(
      lifecycle.releaseAndDestroyObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .alreadyReleased)
    XCTAssertEqual(machine.pointee.spaceLockCount, 1)
  }

  /// Terminal destruction uses the same production adapter ordering: koid to
  /// shard gate, exact object lock, operation drain and unregistration as one
  /// edge. A second destruction attempt finds no selectable registration.
  func testLifecycleAdapterDestroyUsesShardAndUnregistersTerminalObject() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    XCTAssertEqual(fixture.register(object), .registered)
    XCTAssertTrue(armOperation(
      object, router: fixture.router.pointee,
      operation: 91, handle: 0x9100, rights: TarwinRights.read))

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)]))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationSpaceLifecycle(
      router: UnsafePointer(fixture.router), machine: machine)

    // The production owner consumes its final reference and enters terminal
    // destruction through one edge rather than hand-pairing the two winners.
    XCTAssertEqual(
      lifecycle.releaseAndDestroyObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .destroyed(ObjectRightsDestructionEvidence(
        operationsCancelled: 1, observersDrained: 0,
        repeatingCompletionsInFlight: 0, routesConsistent: true)))
    XCTAssertEqual(machine.pointee.completions.map(\.end), [.objectDestroyed])
    XCTAssertFalse(fixture.space.pointee.contains(koid: object.koid))
    XCTAssertEqual(object.lockCount, 1)
    XCTAssertEqual(object.unlockCount, 1)
    XCTAssertEqual(machine.pointee.spaceLockCount, 1)
    XCTAssertEqual(machine.pointee.spaceUnlockCount, 1)
    XCTAssertNil(
      lifecycle.destroyObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer))
    XCTAssertEqual(machine.pointee.spaceLockCount, 2)
    XCTAssertEqual(machine.pointee.spaceUnlockCount, 2)
  }

  /// The sharded production adapter never waits for an object-space or object
  /// lock while still holding a router shard. Close performs only the bounded
  /// edge lookup under the first router critical section, releases it, enters
  /// the shard/object locks, then retakes the same exact-pair router beneath
  /// the object lock for withdrawal.
  func testShardedLifecycleCloseReleasesRouterBeforeObjectLocksAndRetakesItBeneath() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 2)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x52, process: 77)
    else { return XCTFail("table creation failed") }
    guard case .installed(let handle) = table.install(
      UnsafePointer(object.header), rights: TarwinRights.write)
    else { return XCTFail("handle installation failed") }
    XCTAssertTrue(armShardedOperation(
      object, routers: routerFixtures, owner: 77,
      operation: 71, handle: handle, rights: TarwinRights.write))

    XCTAssertTrue(table.closeDetailed(handle, lifecycle: &lifecycle).closed)
    XCTAssertEqual(machine.pointee.closeResults, [
      .propagated(objectKoid: object.koid, cancelled: 1)
    ])
    XCTAssertEqual(machine.pointee.completions.map(\.end), [.handleClosed])
    XCTAssertEqual(machine.pointee.lockEvents, [
      "router-lock", "router-unlock",
      "space-lock", "object-lock",
      "router-lock", "router-unlock",
      "object-unlock", "space-unlock",
    ])
    XCTAssertEqual(machine.pointee.routerLockCount, machine.pointee.routerUnlockCount)
    XCTAssertEqual(machine.pointee.spaceLockCount, machine.pointee.spaceUnlockCount)
    for routerFixture in routerFixtures {
      XCTAssertEqual(routerFixture.router.pointee.activeOperationCount, 0)
    }
  }

  /// Destruction is object-wide but route sharding is exact-pair wide. The
  /// terminal edge therefore settles each drained completion through the
  /// shard selected by that completion's copied ownership evidence, while
  /// remaining beneath the one terminal object lock. Two operations are
  /// deliberately admitted through handles that select different physical
  /// router fixtures.
  func testShardedLifecycleDestructionSettlesRoutesThroughEachOperationShard() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 2)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }

    var handlesByShard: [Int: UInt64] = [:]
    for candidate in UInt64(0x2000)..<UInt64(0x2400) {
      let shard = ObjectRevocationRouter.shardIndex(
        owner: 77, handle: candidate, shardCount: routerFixtures.count)
      if handlesByShard[shard] == nil { handlesByShard[shard] = candidate }
      if handlesByShard.count == 2 { break }
    }
    guard handlesByShard.count == 2,
      let handleA = handlesByShard.values.sorted().first,
      let handleB = handlesByShard.values.sorted().last
    else { return XCTFail("test could not choose distinct router shards") }
    XCTAssertTrue(armShardedOperation(
      object, routers: routerFixtures, owner: 77,
      operation: 81, handle: handleA, rights: TarwinRights.read))
    XCTAssertTrue(armShardedOperation(
      object, routers: routerFixtures, owner: 77,
      operation: 82, handle: handleB, rights: TarwinRights.write))

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    XCTAssertEqual(
      lifecycle.releaseAndDestroyObject(
        header: UnsafePointer(object.header), operations: object.operationsPointer,
        observers: object.observersPointer),
      .destroyed(ObjectRightsDestructionEvidence(
        operationsCancelled: 2, observersDrained: 0,
        repeatingCompletionsInFlight: 0, routesConsistent: true)))
    XCTAssertEqual(machine.pointee.completions.map(\.operation), [81, 82])
    XCTAssertEqual(machine.pointee.completions.map(\.end), [.objectDestroyed, .objectDestroyed])
    XCTAssertEqual(machine.pointee.routerLockCount, 2)
    XCTAssertEqual(machine.pointee.routerUnlockCount, 2)
    let events = machine.pointee.lockEvents
    XCTAssertEqual(Array(events.prefix(2)), ["space-lock", "object-lock"])
    XCTAssertEqual(Array(events.dropFirst(2).dropLast(2)), [
      "router-lock", "router-unlock", "router-lock", "router-unlock",
    ])
    XCTAssertEqual(Array(events.suffix(2)), ["object-unlock", "space-unlock"])
    XCTAssertFalse(fixture.space.pointee.contains(koid: object.koid))
    for routerFixture in routerFixtures {
      XCTAssertEqual(routerFixture.router.pointee.activeOperationCount, 0)
    }
  }

  /// A mismatched terminal state triple is corruption evidence before any
  /// destructive mutation. The sharded adapter must not drain the registered
  /// object's live work merely because the caller paired its header with
  /// another object's operation and observer storage.
  func testShardedLifecycleDestructionRefusesMismatchedStateBeforeDraining() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let wrongObject = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<2 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    XCTAssertTrue(armShardedOperation(
      object, routers: routerFixtures, owner: 77,
      operation: 93, handle: 0x431, rights: TarwinRights.read))
    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object, wrongObject], spaces: [UnsafePointer(fixture.space)],
      routers: routerFixtures.map { UnsafePointer($0.router) }))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    XCTAssertEqual(
      lifecycle.releaseAndDestroyObject(
        header: UnsafePointer(object.header), operations: wrongObject.operationsPointer,
        observers: wrongObject.observersPointer),
      .missingRegistration)
    XCTAssertTrue(machine.pointee.completions.isEmpty)
    XCTAssertEqual(machine.pointee.lockEvents, ["space-lock", "space-unlock"])
    XCTAssertTrue(fixture.space.pointee.contains(koid: object.koid))
    XCTAssertEqual(
      routerFixtures.reduce(UInt64(0)) { $0 + $1.router.pointee.activeOperationCount }, 1)
  }

  /// Ordinary terminal completion cannot know its route shard before the
  /// registry copies the terminal operation record. The production adapter
  /// therefore selects that shard inside the completion edge, beneath the
  /// object lock, and leaves no route charge after slot retirement.
  func testShardedLifecycleCompletionSelectsTerminalOperationShardBeneathObjectLock() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 2)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }
    guard let ticket = shardedOperationTicket(
      object, routers: routerFixtures, owner: 77,
      operation: 91, handle: 0x321, rights: TarwinRights.read)
    else { return XCTFail("operation did not arm") }

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)
    var sink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)

    machine.pointee.lockRevocationObject(UnsafePointer(object.header))
    XCTAssertEqual(
      lifecycle.completeOperation(
        operations: object.operations.pointee, ticket: ticket,
        header: object.header.pointee, sink: &sink),
      .settled)
    machine.pointee.unlockRevocationObject(UnsafePointer(object.header))

    XCTAssertEqual(machine.pointee.completions.map(\.operation), [91])
    XCTAssertEqual(machine.pointee.completions.map(\.end), [.completed])
    XCTAssertEqual(machine.pointee.lockEvents, [
      "object-lock", "router-lock", "router-unlock", "object-unlock",
    ])
    XCTAssertEqual(
      lifecycle.completeOperation(
        operations: object.operations.pointee, ticket: ticket,
        header: object.header.pointee, sink: &sink),
      .stale)
    XCTAssertEqual(machine.pointee.routerLockCount, 1)
    for routerFixture in routerFixtures {
      XCTAssertEqual(routerFixture.router.pointee.activeOperationCount, 0)
    }
  }

  /// Publication is the other terminal edge that cannot use one externally
  /// selected shard: one object-wide signal word can retire operations and
  /// observers admitted through different exact handles. Both terminal
  /// populations settle through the shard selected by their copied ownership
  /// evidence while remaining in their specified operation-then-observer
  /// order.
  func testShardedLifecycleSignalPublicationSettlesEveryTerminalShard() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids, kind: TarwinKind.event),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 2)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }

    var handlesByShard: [Int: UInt64] = [:]
    for candidate in UInt64(0x3000)..<UInt64(0x3400) {
      let shard = ObjectRevocationRouter.shardIndex(
        owner: 77, handle: candidate, shardCount: routerFixtures.count)
      if handlesByShard[shard] == nil { handlesByShard[shard] = candidate }
      if handlesByShard.count == 2 { break }
    }
    guard handlesByShard.count == 2,
      let waitHandle = handlesByShard.values.sorted().first,
      let observerHandle = handlesByShard.values.sorted().last
    else { return XCTFail("test could not choose distinct router shards") }
    let waitShard = ObjectRevocationRouter.shardIndex(
      owner: 77, handle: waitHandle, shardCount: routerFixtures.count)
    guard case .armed = ObjectRightsLifetime.beginBlockingWait(
      router: routerFixtures[waitShard].router.pointee,
      header: object.header.pointee, operations: object.operations.pointee,
      operation: 95, handleOwner: 77, handle: waitHandle, key: 95,
      argument: 0, portToken: object.portToken,
      signals: TarwinSignal.signaled, admissionValid: { true })
    else { return XCTFail("blocking wait did not arm") }
    let observerShard = ObjectRevocationRouter.shardIndex(
      owner: 77, handle: observerHandle, shardCount: routerFixtures.count)
    guard case .armed = ObjectRightsLifetime.beginOwnedObserver(
      router: routerFixtures[observerShard].router.pointee,
      header: object.header.pointee, observers: object.observers.pointee,
      signals: TarwinSignal.signaled, mode: .once,
      port: object.rawPort, key: 96,
      handleOwner: 77, handle: observerHandle,
      admissionValid: { true }, post: { _ in XCTFail("immediate observer post") })
    else { return XCTFail("observer did not arm") }

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)
    var sink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    var postings: [SignalPosting] = []

    machine.pointee.lockRevocationObject(UnsafePointer(object.header))
    let publication = lifecycle.publishSignals(
      header: object.header.pointee, observers: object.observers.pointee,
      operations: object.operations.pointee,
      clear: 0, set: TarwinSignal.signaled,
      sink: &sink, post: { postings.append($0) })
    machine.pointee.unlockRevocationObject(UnsafePointer(object.header))

    XCTAssertEqual(publication, ObjectRightsBlockingPublication(
      signals: TarwinSignal.signaled, blockingWaitsCompleted: 1, routesConsistent: true))
    XCTAssertEqual(machine.pointee.completions.map(\.operation), [95])
    XCTAssertEqual(machine.pointee.completions.map(\.end), [.completed])
    XCTAssertEqual(postings.count, 1)
    XCTAssertEqual(postings.first?.key, 96)
    XCTAssertEqual(postings.first?.terminal, true)
    XCTAssertEqual(machine.pointee.lockEvents, [
      "object-lock", "router-lock", "router-unlock",
      "router-lock", "router-unlock", "object-unlock",
    ])
    for routerFixture in routerFixtures {
      XCTAssertEqual(routerFixture.router.pointee.activeOperationCount, 0)
    }
  }

  /// Complete ordinary-operation admission is the reverse edge of close: the
  /// pinned object selects its object-space shard and exact object lock, the
  /// exact handle selects its router shard beneath that lock, and production
  /// publication happens before close propagation can pass the object lock.
  /// The close half then cancels exactly the operation admitted through that
  /// generation.
  func testShardedLifecycleOperationAdmissionComposesObjectSpaceRouterAndClose() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 2)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x52, process: 77)
    else { return XCTFail("table creation failed") }
    guard case .installed(let handle) = table.install(
      UnsafePointer(object.header), rights: TarwinRights.write)
    else { return XCTFail("handle installation failed") }

    var published: [ObjectRightsOperationTicket] = []
    let admission = lifecycle.beginOperation(
      in: table.reader, handleOwner: 77, handle: handle,
      expectedKind: TarwinKind.stream, operation: 111, key: 112,
      argument: 113, portToken: object.portToken,
      requiredRights: TarwinRights.write,
      retire: { _ in },
      publish: { ticket in
        published.append(ticket)
        machine.pointee.lockEvents.append("publish")
      })
    guard case .armed(let ticket) = admission else {
      return XCTFail("production admission did not arm: \(admission)")
    }
    XCTAssertEqual(published, [ticket])
    let shard = ObjectRevocationRouter.shardIndex(
      owner: 77, handle: handle, shardCount: routerFixtures.count)
    XCTAssertEqual(routerFixtures[shard].router.pointee.activeOperationCount, 1)
    XCTAssertEqual(machine.pointee.lockEvents, [
      "space-lock", "object-lock", "router-lock", "router-unlock",
      "publish", "object-unlock", "space-unlock",
    ])

    XCTAssertTrue(table.closeDetailed(handle, lifecycle: &lifecycle).closed)
    XCTAssertEqual(machine.pointee.closeResults, [
      .propagated(objectKoid: object.koid, cancelled: 1)
    ])
    XCTAssertEqual(machine.pointee.completions.map(\.operation), [111])
    XCTAssertEqual(machine.pointee.completions.map(\.end), [.handleClosed])
    XCTAssertEqual(machine.pointee.lockEvents, [
      "space-lock", "object-lock", "router-lock", "router-unlock",
      "publish", "object-unlock", "space-unlock",
      "router-lock", "router-unlock",
      "space-lock", "object-lock",
      "router-lock", "router-unlock",
      "object-unlock", "space-unlock",
    ])
    for routerFixture in routerFixtures {
      XCTAssertEqual(routerFixture.router.pointee.activeOperationCount, 0)
    }
  }

  /// Generic handle capability refusal happens before object-space, object or
  /// router locking. A wrong type is still a type error before a missing
  /// right, and a missing right is still access denial; neither outcome may
  /// touch unrelated kernel revocation state.
  func testShardedLifecycleAdmissionCapabilityRefusalTakesNoShardOrObjectLock() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    XCTAssertEqual(fixture.register(object), .registered)
    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)],
      routers: [UnsafePointer(fixture.router)]))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x52, process: 77)
    else { return XCTFail("table creation failed") }
    guard case .installed(let handle) = table.install(
      UnsafePointer(object.header), rights: TarwinRights.write)
    else { return XCTFail("handle installation failed") }

    XCTAssertEqual(
      lifecycle.beginOperation(
        in: table.reader, handleOwner: 77, handle: handle,
        expectedKind: TarwinKind.event, operation: 121, key: 0,
        argument: 0, portToken: object.portToken,
        requiredRights: TarwinRights.write,
        retire: { _ in }, publish: { _ in XCTFail("refused operation published") }),
      .wrongType)
    XCTAssertEqual(
      lifecycle.beginOperation(
        in: table.reader, handleOwner: 77, handle: handle,
        expectedKind: TarwinKind.stream, operation: 122, key: 0,
        argument: 0, portToken: object.portToken,
        requiredRights: TarwinRights.read,
        retire: { _ in }, publish: { _ in XCTFail("refused operation published") }),
      .accessDenied)
    XCTAssertEqual(
      lifecycle.beginOperation(
        in: table.reader, handleOwner: 77, handle: handle + 1,
        expectedKind: TarwinKind.stream, operation: 123, key: 0,
        argument: 0, portToken: object.portToken,
        requiredRights: TarwinRights.write,
        retire: { _ in }, publish: { _ in XCTFail("refused operation published") }),
      .invalidHandle)
    XCTAssertEqual(machine.pointee.lockEvents, [])
    table.drain(lifecycle: &lifecycle)
  }

  /// A blocking Object.wait admitted through the production shard composition
  /// is a real routed operation: signal publication completes it in the same
  /// object-lock domain and settles the exact handle-selected router shard.
  func testShardedLifecycleBlockingWaitAdmissionPublishesAndCompletesExactly() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids, kind: TarwinKind.event),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 2)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }
    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x52, process: 77)
    else { return XCTFail("table creation failed") }
    guard case .installed(let handle) = table.install(
      UnsafePointer(object.header), rights: TarwinRights.wait)
    else { return XCTFail("handle installation failed") }

    let admission = lifecycle.waitBlocking(
      in: table.reader, handleOwner: 77, handle: handle,
      signals: TarwinSignal.signaled, operation: 211, key: 212,
      argument: 213, portToken: object.portToken,
      retire: { _ in })
    guard case .admitted(.armed) = admission else {
      return XCTFail("blocking wait did not arm through production admission")
    }
    let shard = ObjectRevocationRouter.shardIndex(
      owner: 77, handle: handle, shardCount: routerFixtures.count)
    XCTAssertEqual(routerFixtures[shard].router.pointee.activeOperationCount, 1)

    var sink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    machine.pointee.lockRevocationObject(UnsafePointer(object.header))
    let publication = lifecycle.publishSignals(
      header: object.header.pointee, observers: object.observers.pointee,
      operations: object.operations.pointee,
      clear: 0, set: TarwinSignal.signaled,
      sink: &sink, post: { _ in XCTFail("blocking wait produced an observer posting") })
    machine.pointee.unlockRevocationObject(UnsafePointer(object.header))

    XCTAssertEqual(publication, ObjectRightsBlockingPublication(
      signals: TarwinSignal.signaled, blockingWaitsCompleted: 1, routesConsistent: true))
    XCTAssertEqual(machine.pointee.completions.count, 1)
    XCTAssertEqual(machine.pointee.completions.first?.operation, 211)
    XCTAssertEqual(machine.pointee.completions.first?.end, .completed)
    XCTAssertEqual(machine.pointee.completions.first?.waitMask, TarwinSignal.signaled)
    XCTAssertEqual(machine.pointee.completions.first?.waitSignals, TarwinSignal.signaled)
    for routerFixture in routerFixtures {
      XCTAssertEqual(routerFixture.router.pointee.activeOperationCount, 0)
    }
    table.drain(lifecycle: &lifecycle)
  }

  /// A userspace asynchronous wait admitted through the production shard
  /// composition occupies observer and route capacity for its armed lifetime,
  /// then explicit cancellation settles exactly the shard selected by the
  /// copied process/handle evidence.
  func testShardedLifecycleWaitAsyncAdmissionAndCancellationUseExactShard() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids, kind: TarwinKind.event),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 2)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }
    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x52, process: 77)
    else { return XCTFail("table creation failed") }
    guard case .installed(let handle) = table.install(
      UnsafePointer(object.header), rights: TarwinRights.wait)
    else { return XCTFail("handle installation failed") }

    let admission = lifecycle.waitAsync(
      in: table.reader, handleOwner: 77, handle: handle,
      signals: TarwinSignal.signaled, mode: .edge,
      port: object.rawPort, key: 311,
      retire: { _ in }, post: { _ in XCTFail("unsatisfied wait posted immediately") })
    guard case .admitted(.armed(let ticket, delivered: false)) = admission else {
      return XCTFail("asynchronous wait did not arm through production admission")
    }
    let shard = ObjectRevocationRouter.shardIndex(
      owner: 77, handle: handle, shardCount: routerFixtures.count)
    XCTAssertEqual(routerFixtures[shard].router.pointee.activeOperationCount, 1)

    machine.pointee.lockRevocationObject(UnsafePointer(object.header))
    var operationSink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    var postings: [SignalPosting] = []
    _ = lifecycle.publishSignals(
      header: object.header.pointee, observers: object.observers.pointee,
      operations: object.operations.pointee,
      clear: 0, set: TarwinSignal.signaled,
      sink: &operationSink, post: { postings.append($0) })
    _ = lifecycle.publishSignals(
      header: object.header.pointee, observers: object.observers.pointee,
      operations: object.operations.pointee,
      clear: TarwinSignal.signaled, set: 0,
      sink: &operationSink, post: { postings.append($0) })
    _ = lifecycle.publishSignals(
      header: object.header.pointee, observers: object.observers.pointee,
      operations: object.operations.pointee,
      clear: 0, set: TarwinSignal.signaled,
      sink: &operationSink, post: { postings.append($0) })
    XCTAssertEqual(postings.count, 1)
    XCTAssertEqual(postings.first?.signals, TarwinSignal.signaled)
    XCTAssertEqual(routerFixtures[shard].router.pointee.activeOperationCount, 1)

    XCTAssertEqual(
      lifecycle.observerCompletionTaken(
        header: object.header.pointee, observers: object.observers.pointee,
        ticket: ticket, post: { postings.append($0) }),
      .acknowledged(delivered: true))
    XCTAssertEqual(postings.count, 2)
    XCTAssertEqual(postings.last?.signals, TarwinSignal.signaled)
    XCTAssertTrue(postings.allSatisfy { !$0.terminal })
    XCTAssertEqual(routerFixtures[shard].router.pointee.activeOperationCount, 1)

    let settlement = lifecycle.cancelObserver(
      observers: object.observers.pointee, ticket: ticket,
      header: object.header.pointee,
      postObserverEnd: { machine.pointee.postRevocationObserverEnd($0) })
    machine.pointee.unlockRevocationObject(UnsafePointer(object.header))

    XCTAssertEqual(settlement, .settled)
    XCTAssertEqual(machine.pointee.observerEnds.count, 1)
    XCTAssertEqual(machine.pointee.observerEnds.first?.key, 311)
    XCTAssertEqual(machine.pointee.observerEnds.first?.handleOwner, 77)
    XCTAssertEqual(machine.pointee.observerEnds.first?.handle, handle)
    for routerFixture in routerFixtures {
      XCTAssertEqual(routerFixture.router.pointee.activeOperationCount, 0)
    }
    table.drain(lifecycle: &lifecycle)
  }

  /// Observer-only sharded publication settles terminal wait routes through
  /// the shard selected by copied process/index evidence while presenting no
  /// blocking-wait registry to object kinds that do not have synchronous waits.
  func testShardedLifecycleObserverOnlyPublicationSettlesTerminalRouteExactly() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids, kind: TarwinKind.event),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 2)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }
    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x52, process: 77)
    else { return XCTFail("table creation failed") }
    guard case .installed(let handle) = table.install(
      UnsafePointer(object.header), rights: TarwinRights.wait)
    else { return XCTFail("handle installation failed") }

    let admission = lifecycle.waitAsync(
      in: table.reader, handleOwner: 77, handle: handle,
      signals: TarwinSignal.signaled, mode: .once,
      port: object.rawPort, key: 317,
      retire: { _ in }, post: { _ in XCTFail("unsatisfied wait posted immediately") })
    guard case .admitted(.armed(_, delivered: false)) = admission else {
      return XCTFail("one-shot wait did not arm through production admission")
    }
    let shard = ObjectRevocationRouter.shardIndex(
      owner: 77, handle: handle, shardCount: routerFixtures.count)
    XCTAssertEqual(routerFixtures[shard].router.pointee.activeOperationCount, 1)

    machine.pointee.lockRevocationObject(UnsafePointer(object.header))
    var postings: [SignalPosting] = []
    let publication = lifecycle.publishObserverSignals(
      header: object.header.pointee, observers: object.observers.pointee,
      clear: 0, set: TarwinSignal.signaled,
      post: { postings.append($0) })
    machine.pointee.unlockRevocationObject(UnsafePointer(object.header))

    XCTAssertEqual(publication, ObjectRightsSignalPublication(
      signals: TarwinSignal.signaled, routesConsistent: true))
    XCTAssertEqual(postings.count, 1)
    XCTAssertEqual(postings.first?.key, 317)
    XCTAssertEqual(postings.first?.signals, TarwinSignal.signaled)
    XCTAssertEqual(postings.first?.terminal, true)
    for routerFixture in routerFixtures {
      XCTAssertEqual(routerFixture.router.pointee.activeOperationCount, 0)
    }
    table.drain(lifecycle: &lifecycle)
  }

  /// A live handle to an object whose fixed revocation registration is absent
  /// is composition corruption, not userspace input. Admission fails closed
  /// before the object lock or router shard and no production publication is
  /// representable.
  func testShardedLifecycleAdmissionMissingObjectRegistrationIsInconsistent() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)],
      routers: [UnsafePointer(fixture.router)]))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x52, process: 77)
    else { return XCTFail("table creation failed") }
    guard case .installed(let handle) = table.install(
      UnsafePointer(object.header), rights: TarwinRights.write)
    else { return XCTFail("handle installation failed") }

    var published = false
    XCTAssertEqual(
      lifecycle.beginOperation(
        in: table.reader, handleOwner: 77, handle: handle,
        expectedKind: TarwinKind.stream, operation: 411, key: 0,
        argument: 0, portToken: object.portToken,
        requiredRights: TarwinRights.write,
        retire: { _ in }, publish: { _ in published = true }),
      .inconsistent)
    XCTAssertFalse(published)
    XCTAssertEqual(machine.pointee.lockEvents, ["space-lock", "space-unlock"])
    XCTAssertEqual(machine.pointee.routerLockCount, 0)
    table.drain(lifecycle: &lifecycle)
  }

  /// Replacement and admission race through the same object lock, with both
  /// generations pinned to the same router shard by their immutable table index.
  /// An operation admitted through production composition survives a
  /// replacement that does not withdraw its needed right, migrates to the
  /// replacement name, and closing that replacement revokes exactly the
  /// inherited operation.
  func testShardedLifecycleAdmittedOperationMigratesThroughReplacementToClose() {
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(source: ids),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 3)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }
    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x52, process: 77)
    else { return XCTFail("table creation failed") }
    guard case .installed(let handle) = table.install(
      UnsafePointer(object.header), rights: TarwinRights.read | TarwinRights.write)
    else { return XCTFail("handle installation failed") }

    let admission = lifecycle.beginOperation(
      in: table.reader, handleOwner: 77, handle: handle,
      expectedKind: TarwinKind.stream, operation: 511, key: 512,
      argument: 0, portToken: object.portToken,
      requiredRights: TarwinRights.read,
      retire: { _ in }, publish: { _ in })
    guard case .armed = admission else {
      return XCTFail("operation did not arm before replacement: \(admission)")
    }
    guard case .installed(let replacement) = table.replace(
      handle, rights: TarwinRights.read, lifecycle: &lifecycle)
    else { return XCTFail("replacement failed") }
    XCTAssertEqual(machine.pointee.completions, [])
    XCTAssertEqual(machine.pointee.downgradeResults, [
      .propagated(objectKoid: object.koid, cancelled: 0)
    ])
    XCTAssertEqual(
      ObjectRevocationRouter.shardIndex(owner: 77, handle: handle, shardCount: routerFixtures.count),
      ObjectRevocationRouter.shardIndex(owner: 77, handle: replacement, shardCount: routerFixtures.count))

    XCTAssertTrue(table.closeDetailed(replacement, lifecycle: &lifecycle).closed)
    XCTAssertEqual(machine.pointee.completions.map(\.operation), [511])
    XCTAssertEqual(machine.pointee.completions.map(\.end), [.handleClosed])
    XCTAssertEqual(machine.pointee.closeResults, [
      .propagated(objectKoid: object.koid, cancelled: 1)
    ])
    for routerFixture in routerFixtures {
      XCTAssertEqual(routerFixture.router.pointee.activeOperationCount, 0)
    }
  }

  /// Production admission remains fixed-cost under unrelated live operation
  /// and route populations. The same handle repeatedly admits and completes a
  /// short-lived operation while thousands of unrelated operations remain
  /// armed; any scan of those populations dominates the repeated measurement.
  func testShardedLifecycleAdmissionBenchmarkAtOperationScale() {
    let population = 2048
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(
      source: ids, operationCapacity: population + 1, observerCapacity: 1),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(
        objectCapacity: 1, routeCapacity: population + 1)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }
    for index in 0..<population {
      XCTAssertTrue(armShardedOperation(
        object, routers: routerFixtures, owner: 70,
        operation: UInt64(index), handle: 0x1000 + UInt64(index),
        rights: TarwinRights.read))
    }

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)
    var sink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x52, process: 77)
    else { return XCTFail("table creation failed") }
    guard case .installed(let handle) = table.install(
      UnsafePointer(object.header), rights: TarwinRights.write)
    else { return XCTFail("handle installation failed") }

    var completed = 0
    measureKernelOperations {
      for iteration in 0..<64 {
        let admission = lifecycle.beginOperation(
          in: table.reader, handleOwner: 77, handle: handle,
          expectedKind: TarwinKind.stream,
          operation: UInt64(iteration), key: UInt64(iteration),
          argument: 0, portToken: object.portToken,
          requiredRights: TarwinRights.write,
          retire: { _ in }, publish: { _ in })
        guard case .armed(let ticket) = admission else {
          return XCTFail("benchmark admission failed: \(admission)")
        }
        machine.pointee.lockRevocationObject(UnsafePointer(object.header))
        if lifecycle.completeOperation(
          operations: object.operations.pointee, ticket: ticket,
          header: object.header.pointee, sink: &sink) == .settled
        {
          completed += 1
        }
        machine.pointee.unlockRevocationObject(UnsafePointer(object.header))
      }
    }
    XCTAssertEqual(completed, 640)
    XCTAssertEqual(machine.pointee.routerLockCount, machine.pointee.routerUnlockCount)
    XCTAssertEqual(machine.pointee.spaceLockCount, machine.pointee.spaceUnlockCount)
    XCTAssertEqual(
      routerFixtures.reduce(UInt64(0)) { $0 + $1.router.pointee.activeOperationCount }, UInt64(population))
    table.drain(lifecycle: &lifecycle)
  }

  /// Dynamic terminal shard selection stays fixed-cost underneath a large
  /// unrelated operation population. Each measured iteration admits and then
  /// completes one short-lived operation while the unrelated population
  /// remains live; a scan of operations, routes or process history would
  /// dominate this loop immediately.
  func testShardedLifecycleTerminalSettlementBenchmarkAtOperationScale() {
    let population = 2048
    let ids = KoidSource()
    guard let object = SpaceObjectFixture.make(
      source: ids, operationCapacity: population + 1, observerCapacity: 1),
      let fixture = ObjectSpaceFixture.make(objectCapacity: 1, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var routerFixtures: [ObjectSpaceFixture] = []
    for _ in 0..<4 {
      guard let routerFixture = ObjectSpaceFixture.make(
        objectCapacity: 1, routeCapacity: population)
      else { return XCTFail("router fixture creation failed") }
      routerFixtures.append(routerFixture)
    }
    XCTAssertEqual(fixture.register(object), .registered)
    let routerPointers = routerFixtures.map { UnsafePointer($0.router) }
    for index in 0..<population {
      XCTAssertTrue(armShardedOperation(
        object, routers: routerFixtures, owner: 70,
        operation: UInt64(index), handle: 0x1000 + UInt64(index),
        rights: TarwinRights.read))
    }

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [object], spaces: [UnsafePointer(fixture.space)], routers: routerPointers))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationShardedSpaceLifecycle(machine: machine)
    var sink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    var completed = 0
    measureKernelOperations {
      for iteration in 0..<256 {
        guard let ticket = shardedOperationTicket(
          object, routers: routerFixtures, owner: 77,
          operation: UInt64(iteration), handle: 0x9000 + UInt64(iteration & 15),
          rights: TarwinRights.read)
        else { return XCTFail("benchmark admission failed") }
        machine.pointee.lockRevocationObject(UnsafePointer(object.header))
        if lifecycle.completeOperation(
          operations: object.operations.pointee, ticket: ticket,
          header: object.header.pointee, sink: &sink) == .settled
        {
          completed += 1
        }
        machine.pointee.unlockRevocationObject(UnsafePointer(object.header))
      }
    }
    XCTAssertGreaterThan(completed, 0)
    XCTAssertEqual(completed % 256, 0)
    XCTAssertEqual(machine.pointee.routerLockCount, machine.pointee.routerUnlockCount)
    XCTAssertEqual(
      routerFixtures.reduce(UInt64(0)) { $0 + $1.router.pointee.activeOperationCount }, UInt64(population))
  }

  /// Creation-side registration through the production adapter remains a
  /// fixed-bucket operation underneath a nearly full object population. The
  /// target registration is repeatedly published and removed in the measured
  /// region; removal is direct directory state repair for the benchmark rather
  /// than a second lifecycle operation, and both halves would expose any
  /// population scan immediately.
  func testLifecycleAdapterRegistrationBenchmarkAtObjectPopulationScale() {
    let population = 512
    let ids = KoidSource()
    var objects: [SpaceObjectFixture] = []
    for _ in 0..<population {
      guard let object = SpaceObjectFixture.make(
        source: ids, operationCapacity: 1, observerCapacity: 1)
      else { return XCTFail("object fixture creation failed") }
      objects.append(object)
    }
    guard let fixture = ObjectSpaceFixture.make(
      objectCapacity: population, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    for object in objects.dropLast() {
      XCTAssertEqual(fixture.register(object), .registered)
    }
    guard let target = objects.last else { return XCTFail("target object missing") }

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: objects, spaces: [UnsafePointer(fixture.space)]))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationSpaceLifecycle(
      router: UnsafePointer(fixture.router), machine: machine)

    measureKernelOperations {
      for _ in 0..<64 {
        XCTAssertEqual(
          lifecycle.registerObject(
            header: UnsafePointer(target.header), operations: target.operationsPointer,
            observers: target.observersPointer),
          .registered)
        guard let space = machine.pointee.lockRevocationObjectSpace(koid: target.koid)
        else { return XCTFail("benchmark shard missing") }
        XCTAssertEqual(
          space.pointee.unregister(
            header: UnsafePointer(target.header), operations: target.operationsPointer,
            observers: target.observersPointer),
          .unregistered)
        machine.pointee.unlockRevocationObjectSpace(koid: target.koid)
      }
    }
    XCTAssertEqual(fixture.space.pointee.activeObjectCount, population - 1)
  }

  /// Final-release destruction stays fixed-bucket under a full object-space
  /// population. Every measured iteration destroys a different registered
  /// object, so terminal drain and unregistration cannot reuse a warm empty
  /// registration or repeat one logically consumed release.
  func testReleaseAndDestroyBenchmarkAtObjectPopulationScale() {
    let population = 512
    let targetCount = 320
    let fillerCount = population - targetCount
    let ids = KoidSource()
    var objects: [SpaceObjectFixture] = []
    for _ in 0..<population {
      guard let object = SpaceObjectFixture.make(
        source: ids, operationCapacity: 1, observerCapacity: 1)
      else { return XCTFail("object fixture creation failed") }
      objects.append(object)
    }
    guard let fixture = ObjectSpaceFixture.make(
      objectCapacity: population, routeCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    for object in objects {
      XCTAssertEqual(fixture.register(object), .registered)
    }

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: objects, spaces: [UnsafePointer(fixture.space)]))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationSpaceLifecycle(
      router: UnsafePointer(fixture.router), machine: machine)

    var nextTarget = fillerCount
    measureKernelOperations {
      for _ in 0..<32 {
        let target = objects[nextTarget]
        XCTAssertEqual(
          lifecycle.releaseAndDestroyObject(
            header: UnsafePointer(target.header), operations: target.operationsPointer,
            observers: target.observersPointer),
          .destroyed(ObjectRightsDestructionEvidence(
            operationsCancelled: 0, observersDrained: 0,
            repeatingCompletionsInFlight: 0, routesConsistent: true)))
        nextTarget += 1
      }
    }
    XCTAssertEqual(nextTarget, population)
    XCTAssertEqual(fixture.space.pointee.activeObjectCount, fillerCount)
  }

  /// The production lifecycle adapter adds exact route read, shard selection
  /// and exact object dispatch to table close. This benchmark keeps a large
  /// unrelated object population registered while repeatedly installing,
  /// admitting and closing one target capability. Table installation and
  /// admission are constant fixed-storage operations, so a scan of the object
  /// population in the lifecycle path would still dominate wall time.
  func testLifecycleAdapterCloseBenchmarkAtObjectPopulationScale() {
    let population = 512
    let ids = KoidSource()
    guard let fixture = ObjectSpaceFixture.make(
      objectCapacity: population, routeCapacity: population * 2),
      let target = SpaceObjectFixture.make(
        source: ids, operationCapacity: 2, observerCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    XCTAssertEqual(fixture.register(target), .registered)
    var objects: [SpaceObjectFixture] = [target]
    objects.reserveCapacity(population)
    for _ in 1..<population {
      guard let object = SpaceObjectFixture.make(
        source: ids, operationCapacity: 1, observerCapacity: 1)
      else { return XCTFail("object fixture creation failed") }
      XCTAssertEqual(fixture.register(object), .registered)
      objects.append(object)
    }

    let machine = UnsafeMutablePointer<SpaceLifecycleMachine>.allocate(capacity: 1)
    machine.initialize(to: SpaceLifecycleMachine(
      objects: [target], spaces: [UnsafePointer(fixture.space)]))
    defer {
      machine.deinitialize(count: 1)
      machine.deallocate()
    }
    var lifecycle = ObjectRevocationSpaceLifecycle(
      router: UnsafePointer(fixture.router), machine: machine)
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = RevokingHandleTable(storage: storage, salt: 0x91, process: 77)
    else { return XCTFail("table creation failed") }

    var operation: UInt64 = 0
    measureKernelOperations {
      for _ in 0..<128 {
        operation &+= 1
        guard case .installed(let handle) = table.install(
          UnsafePointer(target.header), rights: TarwinRights.read)
        else { XCTFail("scaled lifecycle installation failed"); return }
        guard case .armed = ObjectRightsLifetime.beginOperation(
          router: fixture.router.pointee, objectKoid: target.koid,
          operations: target.operations.pointee,
          operation: operation, handleOwner: 77, handle: handle,
          key: operation, argument: 0, portToken: target.portToken,
          requiredRights: TarwinRights.read,
          admissionValid: {
            ObjectHandleAdmission.exactNameStillPublished(
              in: table.reader, name: handle, retire: { _ in })
          })
        else { XCTFail("scaled lifecycle admission failed"); return }
        XCTAssertTrue(table.closeDetailed(handle, lifecycle: &lifecycle).closed)
      }
    }
    XCTAssertEqual(machine.pointee.closeResults.count % 128, 0)
    XCTAssertEqual(fixture.router.pointee.activeOperationCount, 0)
    XCTAssertEqual(target.operations.pointee.armedCount(), 0)
    XCTAssertEqual(machine.pointee.spaceLockCount, machine.pointee.spaceUnlockCount)
  }

  /// Object-space edge propagation is exact-object lookup plus the operations
  /// of that edge. A large unrelated registered-object population remains
  /// installed while a fresh target operation is routed and closed each
  /// iteration, making a scan of unrelated objects immediately visible in
  /// wall time.
  func testClosePropagationBenchmarkAtObjectPopulationScale() {
    let population = 512
    let ids = KoidSource()
    guard let fixture = ObjectSpaceFixture.make(
      objectCapacity: population, routeCapacity: population * 2)
    else { return XCTFail("space fixture creation failed") }
    var objects: [SpaceObjectFixture] = []
    objects.reserveCapacity(population)
    for _ in 0..<population {
      guard let object = SpaceObjectFixture.make(
        source: ids, operationCapacity: 2, observerCapacity: 1)
      else { return XCTFail("object fixture creation failed") }
      XCTAssertEqual(fixture.register(object), .registered)
      objects.append(object)
    }
    guard let target = objects.last else { return XCTFail("target missing") }
    XCTAssertEqual(fixture.space.pointee.activeObjectCount, population)

    var completions: UInt64 = 0
    measureKernelOperations {
      for iteration in 0..<128 {
        let handle = (UInt64(1) << 40) + UInt64(iteration)
        XCTAssertTrue(armOperation(
          target, router: fixture.router.pointee,
          operation: UInt64(iteration), handle: handle, rights: TarwinRights.read))
        var sink = SpaceCompletionSink()
        var observerSink = SpaceObserverSink()
        let result = fixture.space.pointee.closeHandle(
          router: fixture.router.pointee, owner: 77, handle: handle,
          lockObject: { target.lockObject($0) },
          unlockObject: { target.unlockObject($0) },
          sink: &sink, observerSink: &observerSink)
        guard case .propagated(let koid, cancelled: 1) = result, koid == target.koid
        else { XCTFail("scaled close propagation failed"); return }
        completions &+= UInt64(sink.completions.count)
      }
    }
    XCTAssertEqual(completions % 128, 0)
    XCTAssertEqual(fixture.router.pointee.activeOperationCount, 0)
    XCTAssertEqual(target.operations.pointee.armedCount(), 0)
  }
}
