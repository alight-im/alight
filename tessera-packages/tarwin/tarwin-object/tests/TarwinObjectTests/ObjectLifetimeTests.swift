import XCTest
@testable import TarwinObject

/// One terminal event observed at a destruction or close edge, in the exact
/// order the edge published it. Interleaving both kinds in one sequence is
/// the cross-half ordering evidence of the destruction edge.
private enum TerminalEvent: Equatable {
  case completion(operation: UInt64, key: UInt64, cancelled: Bool)
  case observerEnd(key: UInt64, completionInFlight: Bool)
}

private final class LifetimeFixture {
  let header: UnsafeMutablePointer<ObjectHeader>
  let observerStorage: UnsafeMutableBufferPointer<SignalObserver>
  let observerState: UnsafeMutablePointer<SignalObserverState>
  let operationStorage: UnsafeMutableBufferPointer<ObjectOperation>
  let operationState: UnsafeMutablePointer<ObjectOperationState>
  let buckets: UnsafeMutableBufferPointer<ObjectOperationHandleBucket>
  let observerBuckets: UnsafeMutableBufferPointer<SignalObserverHandleBucket>
  let observers: SignalObserverSet
  let operations: ObjectOperationCancellationSet
  let port: UnsafeMutablePointer<UInt64>

  init?(observerCapacity: Int, operationCapacity: Int) {
    let ids = KoidSource()
    guard let value = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.stream, maximumRights: 0xffff)
    else { return nil }
    header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(to: value)
    observerStorage = UnsafeMutableBufferPointer<SignalObserver>.allocate(
      capacity: observerCapacity)
    observerStorage.initialize(repeating: SignalObserver())
    observerState = UnsafeMutablePointer<SignalObserverState>.allocate(capacity: 1)
    observerState.initialize(to: SignalObserverState())
    operationStorage = UnsafeMutableBufferPointer<ObjectOperation>.allocate(
      capacity: operationCapacity)
    operationState = UnsafeMutablePointer<ObjectOperationState>.allocate(capacity: 1)
    operationState.initialize(to: ObjectOperationState())
    buckets = UnsafeMutableBufferPointer<ObjectOperationHandleBucket>.allocate(capacity: 8)
    observerBuckets = UnsafeMutableBufferPointer<SignalObserverHandleBucket>.allocate(capacity: 8)
    observerBuckets.initialize(repeating: SignalObserverHandleBucket())
    port = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    port.initialize(to: 0x1F7E)
    guard let observers = SignalObserverSet(
      observers: observerStorage, state: observerState, handleBuckets: observerBuckets),
      let operations = ObjectOperationCancellationSet(
        operations: operationStorage, state: operationState, handleBuckets: buckets)
    else { return nil }
    self.observers = observers
    self.operations = operations
  }

  var rawPort: UnsafeRawPointer { UnsafeRawPointer(port) }

  func destroy(post: (TerminalEvent) -> Void) -> ObjectDestructionEvidence {
    // The fixture holds the object's only reference, so dropping it makes
    // this the final-release edge the destruction composition requires.
    _ = header.pointee.release()
    return ObjectLifetime.destroy(
      header: header.pointee, observers: observers, operations: operations,
      postCompletion: { post(.completion(
        operation: $0.operation, key: $0.key, cancelled: $0.cancelled)) },
      postObserverEnd: { post(.observerEnd(
        key: $0.key, completionInFlight: $0.completionInFlight)) })
  }

  deinit {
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
    buckets.deinitialize()
    buckets.deallocate()
    observerBuckets.deinitialize()
    observerBuckets.deallocate()
    port.deinitialize(count: 1)
    port.deallocate()
  }
}

final class ObjectLifetimeTests: XCTestCase {
  func testDestructionCancelsOperationsThenDrainsObserversEachInOrder() {
    guard let fixture = LifetimeFixture(observerCapacity: 4, operationCapacity: 4)
    else { return XCTFail("fixture creation failed") }
    // Interleave registration and arming so the observed order cannot be an
    // artifact of one population being registered entirely before the other.
    guard case .armed = fixture.operations.begin(
      operation: 10, handleOwner: 77, handle: 7, key: 20, argument: 30, port: fixture.rawPort)
    else { return XCTFail("first operation did not register") }
    guard case .armed(_, delivered: false) = ObjectLifetime.armObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: 0b1, mode: .once, port: fixture.rawPort, key: 100, post: { _ in })
    else { return XCTFail("first observer did not arm") }
    guard case .armed = fixture.operations.begin(
      operation: 11, handleOwner: 77, handle: 7, key: 21, argument: 31, port: fixture.rawPort)
    else { return XCTFail("second operation did not register") }
    guard case .armed(_, delivered: false) = ObjectLifetime.armObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: 0b1, mode: .once, port: fixture.rawPort, key: 101, post: { _ in })
    else { return XCTFail("second observer did not arm") }

    var events: [TerminalEvent] = []
    let evidence = fixture.destroy { events.append($0) }
    XCTAssertEqual(events, [
      .completion(operation: 10, key: 20, cancelled: true),
      .completion(operation: 11, key: 21, cancelled: true),
      .observerEnd(key: 100, completionInFlight: false),
      .observerEnd(key: 101, completionInFlight: false),
    ])
    XCTAssertEqual(
      evidence,
      ObjectDestructionEvidence(
        operationsCancelled: 2, observersDrained: 2, repeatingCompletionsInFlight: 0))
    XCTAssertEqual(fixture.operations.armedCount(), 0)
    XCTAssertEqual(fixture.observers.armedCount(), 0)
  }

  func testDestructionIdentifiesInFlightRepeatingCompletionsExactly() {
    guard let fixture = LifetimeFixture(observerCapacity: 3, operationCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    _ = fixture.header.pointee.updateSignals(clear: 0, set: 0b1)
    var posts: [UInt64] = []
    // A repeating observer armed against an already-asserted level posts its
    // first completion inside arming, so destruction must identify it as
    // completionInFlight rather than owning a terminal packet for it.
    guard case .armed(_, delivered: true) = ObjectLifetime.armObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: 0b1, mode: .repeating, port: fixture.rawPort, key: 200,
      post: { posts.append($0.key) })
    else { return XCTFail("repeating observer did not arm delivered") }
    guard case .armed(_, delivered: false) = ObjectLifetime.armObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: 0b10, mode: .once, port: fixture.rawPort, key: 201, post: { _ in })
    else { return XCTFail("one-shot observer did not arm") }
    XCTAssertEqual(posts, [200])

    var events: [TerminalEvent] = []
    let evidence = fixture.destroy { events.append($0) }
    XCTAssertEqual(events, [
      .observerEnd(key: 200, completionInFlight: true),
      .observerEnd(key: 201, completionInFlight: false),
    ])
    XCTAssertEqual(
      evidence,
      ObjectDestructionEvidence(
        operationsCancelled: 0, observersDrained: 2, repeatingCompletionsInFlight: 1))
    // Destruction posted nothing itself: the in-flight repeating completion
    // already queued owns its own terminal reporting path.
    XCTAssertEqual(posts, [200])
  }

  func testPublishSignalsIsOneEdgeDeliveringExactlyInArmingOrder() {
    guard let fixture = LifetimeFixture(observerCapacity: 3, operationCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    for key in [UInt64(300), 301, 302] {
      guard case .armed(_, delivered: false) = ObjectLifetime.armObserver(
        header: fixture.header.pointee, observers: fixture.observers,
        signals: 0b1, mode: .once, port: fixture.rawPort, key: key, post: { _ in })
      else { return XCTFail("observer did not arm") }
    }
    var posts: [(key: UInt64, signals: UInt32)] = []
    let word = ObjectLifetime.publishSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: 0b1, post: { posts.append((key: $0.key, signals: $0.signals)) })
    XCTAssertEqual(word, 1)
    XCTAssertEqual(fixture.header.pointee.signals, 1)
    XCTAssertEqual(posts.map(\.key), [300, 301, 302])
    XCTAssertEqual(posts.map(\.signals), [1, 1, 1])
    XCTAssertEqual(fixture.observers.armedCount(), 0)
  }

  func testArmEvaluatesTheLiveWordRatherThanACallerSample() {
    guard let fixture = LifetimeFixture(observerCapacity: 2, operationCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    _ = fixture.header.pointee.updateSignals(clear: 0, set: 0b1)
    var posts: [UInt64] = []
    // The word is asserted before arming and the composition never passes a
    // signal word in: a level one-shot observer must complete within the
    // arming edge itself.
    let arm = ObjectLifetime.armObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: 0b1, mode: .once, port: fixture.rawPort, key: 400,
      post: { posts.append($0.key) })
    XCTAssertEqual(arm, .completed)
    XCTAssertEqual(posts, [400])
    XCTAssertEqual(fixture.observers.armedCount(), 0)
  }

  func testRepeatingAcknowledgementUsesTheLiveWordForTheStillIsHalf() {
    guard let fixture = LifetimeFixture(observerCapacity: 2, operationCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    guard case .armed(let ticket, delivered: false) = ObjectLifetime.armObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: 0b1, mode: .repeating, port: fixture.rawPort, key: 500, post: { _ in })
    else { return XCTFail("repeating observer did not arm") }
    var posts: [UInt64] = []
    _ = ObjectLifetime.publishSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: 0b1, post: { posts.append($0.key) })
    XCTAssertEqual(posts, [500])
    // The completion is in flight; taking it while the level is deasserted
    // must not post again, even though no new signal change intervened.
    _ = fixture.header.pointee.updateSignals(clear: 0b1, set: 0)
    XCTAssertEqual(
      ObjectLifetime.observerCompletionTaken(
        header: fixture.header.pointee, observers: fixture.observers,
        ticket: ticket, post: { posts.append($0.key) }),
      .acknowledged(delivered: false))
    XCTAssertEqual(posts, [500])
    // Reasserting and publishing through the edge re-arms the level exactly once.
    _ = ObjectLifetime.publishSignals(
      header: fixture.header.pointee, observers: fixture.observers,
      clear: 0, set: 0b1, post: { posts.append($0.key) })
    XCTAssertEqual(posts, [500, 500])
    XCTAssertEqual(
      ObjectLifetime.observerCompletionTaken(
        header: fixture.header.pointee, observers: fixture.observers,
        ticket: ticket, post: { posts.append($0.key) }),
      .acknowledged(delivered: true))
    XCTAssertEqual(posts, [500, 500, 500])
  }

  func testCloseHandleCancelsExactlyThePairsOperationsInRegistrationOrder() {
    guard let fixture = LifetimeFixture(observerCapacity: 1, operationCapacity: 4)
    else { return XCTFail("fixture creation failed") }
    for (operation, owner, handle) in [
      (UInt64(1), UInt64(77), UInt64(7)),
      (2, 77, 8),
      (3, 78, 7),
      (4, 77, 7),
    ] {
      guard case .armed = fixture.operations.begin(
        operation: operation, handleOwner: owner, handle: handle,
        key: operation * 10, argument: 0, port: fixture.rawPort)
      else { return XCTFail("operation did not register") }
    }
    var events: [TerminalEvent] = []
    let cancelled = ObjectLifetime.closeHandle(
      operations: fixture.operations, owner: 77, handle: 7,
      postCompletion: { events.append(.completion(
        operation: $0.operation, key: $0.key, cancelled: $0.cancelled)) })
    XCTAssertEqual(cancelled, 2)
    XCTAssertEqual(events, [
      .completion(operation: 1, key: 10, cancelled: true),
      .completion(operation: 4, key: 40, cancelled: true),
    ])
    XCTAssertEqual(fixture.operations.armedCount(), 2)
  }

  func testCloseHandleCompositionCancelsOperationsThenOwnedObserversExactly() {
    guard let fixture = LifetimeFixture(observerCapacity: 4, operationCapacity: 4)
    else { return XCTFail("fixture creation failed") }
    for operation in [UInt64(1), 2] {
      guard case .armed = fixture.operations.begin(
        operation: operation, handleOwner: 77, handle: 7,
        key: operation * 10, argument: 0, port: fixture.rawPort)
      else { return XCTFail("operation did not register") }
    }
    for key in [UInt64(100), 101] {
      guard case .armed(_, delivered: false) = ObjectLifetime.armOwnedObserver(
        header: fixture.header.pointee, observers: fixture.observers,
        signals: TarwinSignal.readable, mode: .once,
        port: fixture.rawPort, key: key,
        handleOwner: 77, handle: 7, post: { _ in })
      else { return XCTFail("owned observer did not arm") }
    }
    guard case .armed(_, delivered: false) = ObjectLifetime.armOwnedObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .once,
      port: fixture.rawPort, key: 102,
      handleOwner: 77, handle: 8, post: { _ in })
    else { return XCTFail("duplicate-handle observer did not arm") }

    var events: [TerminalEvent] = []
    let evidence = ObjectLifetime.closeHandleOperationsAndObservers(
      operations: fixture.operations, observers: fixture.observers,
      owner: 77, handle: 7,
      postCompletion: { events.append(.completion(
        operation: $0.operation, key: $0.key, cancelled: $0.cancelled)) },
      postObserverEnd: { events.append(.observerEnd(
        key: $0.key, completionInFlight: $0.completionInFlight)) })
    XCTAssertEqual(evidence, ObjectHandleCloseEvidence(
      operationsCancelled: 2, observersCancelled: 2))
    XCTAssertEqual(events, [
      .completion(operation: 1, key: 10, cancelled: true),
      .completion(operation: 2, key: 20, cancelled: true),
      .observerEnd(key: 100, completionInFlight: false),
      .observerEnd(key: 101, completionInFlight: false),
    ])
    XCTAssertEqual(fixture.observers.armedCount(), 1)
  }

  func testObserverArmingRejectsBitsOutsideTheExactKindsSignalVocabulary() {
    guard let fixture = LifetimeFixture(observerCapacity: 2, operationCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    // The fixture is a Stream, whose vocabulary has READABLE, WRITABLE,
    // ERROR and OVERRUN. User, reserved and peer-close bits are malformed
    // wait masks there even though the observer primitive itself is
    // kind-independent.
    for mask in [TarwinSignal.user0, UInt32(1) << 16, TarwinSignal.peerClosed] {
      XCTAssertEqual(
        ObjectLifetime.armObserver(
          header: fixture.header.pointee, observers: fixture.observers,
          signals: mask, mode: .once, port: fixture.rawPort, key: 600, post: { _ in }),
        .invalid)
    }
    guard case .armed(_, delivered: false) = ObjectLifetime.armObserver(
      header: fixture.header.pointee, observers: fixture.observers,
      signals: TarwinSignal.readable, mode: .once, port: fixture.rawPort,
      key: 601, post: { _ in })
    else { return XCTFail("defined stream signal did not arm") }
    XCTAssertEqual(fixture.observers.armedCount(), 1)
  }

  func testDestructionOfAnIdleObjectIsExactEmptyEvidence() {
    guard let fixture = LifetimeFixture(observerCapacity: 1, operationCapacity: 1)
    else { return XCTFail("fixture creation failed") }
    var events: [TerminalEvent] = []
    let evidence = fixture.destroy { events.append($0) }
    XCTAssertEqual(events, [])
    XCTAssertEqual(
      evidence,
      ObjectDestructionEvidence(
        operationsCancelled: 0, observersDrained: 0, repeatingCompletionsInFlight: 0))
  }

  func testDestructionScaleIsIndependentOfPopulationShape() {
    guard let fixture = LifetimeFixture(observerCapacity: 1024, operationCapacity: 1024)
    else { return XCTFail("fixture creation failed") }
    measureKernelOperations {
      var liveOperations: [ObjectOperationTicket] = []
      liveOperations.reserveCapacity(1024)
      var liveObservers: [SignalObserverTicket] = []
      liveObservers.reserveCapacity(1024)
      for i in 0..<1024 {
        guard case .armed(let ticket) = fixture.operations.begin(
          operation: UInt64(i), handleOwner: 77, handle: 7,
          key: UInt64(i), argument: 0, port: fixture.rawPort)
        else { return XCTFail("operation did not register") }
        liveOperations.append(ticket)
        guard case .armed(let observer, delivered: false) = ObjectLifetime.armObserver(
          header: fixture.header.pointee, observers: fixture.observers,
          signals: 0b1, mode: .once, port: fixture.rawPort, key: UInt64(i), post: { _ in })
        else { return XCTFail("observer did not arm") }
        liveObservers.append(observer)
      }
      // Complete half of each population before destruction so the edge is
      // exercised against the exact surviving halves, not a trivially full or
      // trivially empty registry.
      var completions = 0
      for i in stride(from: 0, to: 1024, by: 2) {
        XCTAssertTrue(fixture.operations.complete(liveOperations[i]) { _ in
          completions += 1
        })
        XCTAssertNotNil(fixture.observers.cancel(liveObservers[i]))
      }
      XCTAssertEqual(completions, 512)
      var events = 0
      let evidence = fixture.destroy { _ in events += 1 }
      XCTAssertEqual(events, 1024)
      XCTAssertEqual(
        evidence,
        ObjectDestructionEvidence(
          operationsCancelled: 512, observersDrained: 512, repeatingCompletionsInFlight: 0))
      XCTAssertEqual(fixture.operations.armedCount(), 0)
      XCTAssertEqual(fixture.observers.armedCount(), 0)
      // Repopulate for the next repetition.
      _ = fixture.header.pointee.updateSignals(clear: 0b1, set: 0)
    }
  }
}
