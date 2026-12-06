import TarwinObject

/// Destruction evidence of one object whose in-flight operations use the
/// rights-aware revocation registry. Counts cover the population live when
/// the terminal edge began. `routesConsistent` is part of the evidence rather
/// than an implementation detail: every destruction completion must both be
/// posted and retire its exact route reservation once.
public struct ObjectRightsDestructionEvidence: Equatable, Sendable {
  public let operationsCancelled: Int
  public let observersDrained: Int
  public let repeatingCompletionsInFlight: Int
  public let routesConsistent: Bool

  @_semantics("tarwin.context.any")
  public init(
    operationsCancelled: Int, observersDrained: Int,
    repeatingCompletionsInFlight: Int, routesConsistent: Bool
  ) {
    self.operationsCancelled = operationsCancelled
    self.observersDrained = observersDrained
    self.repeatingCompletionsInFlight = repeatingCompletionsInFlight
    self.routesConsistent = routesConsistent
  }
}


/// A synchronous observer-end consumer used by close and downgrade edges that
/// already carry mutable state through nested object lookup. Implementations
/// enqueue or hand off the opaque port-pin ownership evidence; they never
/// reenter the observer set or object lock producing it.
public protocol ObjectRightsObserverEndSink {
  @_semantics("tarwin.context.any")
  mutating func postRevocationObserverEnd(_ end: SignalObserverEnd)
}

/// The admission result of one rights-routed asynchronous wait. The cases
/// deliberately mirror operation admission while preserving the observer
/// arm/complete distinction: an already satisfied one-shot wait completes
/// inside the admission edge and therefore leaves no ticket or route behind.
public enum ObjectRightsObserverArm: Equatable {
  case invalid
  case capacity
  case revokedBeforeAdmission
  /// Fixed route or observer metadata no longer corresponded. Terminal or
  /// admission evidence already produced is not hidden; this is corruption
  /// evidence for the composition, never a revocation race.
  case inconsistent
  case armed(SignalObserverTicket, delivered: Bool)
  case completed
}

/// Evidence of one rights-aware signal publication edge. `routesConsistent`
/// is exact accounting evidence for terminal one-shot observer deliveries:
/// every such delivery must retire the revocation route reserved when the
/// wait was admitted, exactly once, in the same object-lock publication edge.
public struct ObjectRightsSignalPublication: Equatable, Sendable {
  public let signals: UInt32
  public let routesConsistent: Bool

  @_semantics("tarwin.context.any")
  public init(signals: UInt32, routesConsistent: Bool) {
    self.signals = signals
    self.routesConsistent = routesConsistent
  }
}

/// The complete rights-aware lifetime surface of one kernel object.
///
/// `ObjectLifetime` already composes the signal-word and observer half in the
/// base object layer. This surface adds the capability-owned half that only
/// the revocation layer can know: route reservation at admission, exactly-once
/// route settlement at normal or explicit termination, exact-handle close and
/// replacement propagation, and destruction that drains operations before
/// observers in the order pinned by OL-001. Kernel object spaces should use
/// these edges rather than re-pairing the router and operation registry by
/// hand; every hand-paired edge is an opportunity to leak a route, settle one
/// twice or publish terminal evidence before its accounting edge.
///
/// Locking is unchanged from the underlying primitives. Admission and all
/// operation terminal edges run under the object's operation lock, with the
/// selected router shard's bounded lock taken only beneath it when route
/// metadata must mutate. Close and downgrade use the edge coordinator's
/// lookup order so a shard lock is never held while waiting for that object
/// lock. The destruction caller is the unique final-release winner and has
/// already made new admissions and observer arming impossible.
public enum ObjectRightsLifetime {
  /// Settle the route of one terminal owned wait. Kernel-owned observers
  /// have zero ownership and no route; an owned observer in this rights-aware
  /// surface was route-reserved at admission and must settle exactly once.
  @_semantics("tarwin.context.any")
  private static func settleObserverRoute(
    owner: UInt64, handle: UInt64, objectKoid: UInt64,
    router: borrowing ObjectRevocationRouter
  ) -> Bool {
    guard owner != 0, handle != 0 else { return true }
    switch router.finish(owner: owner, handle: handle, objectKoid: objectKoid) {
    case .active, .removed:
      return true
    case .invalid, .missing, .objectMismatch, .inconsistent:
      return false
    }
  }

  /// Admit one operation as one reserve-publish-or-roll-back transaction.
  /// The exact-name `admissionValid` callback is evaluated at the operation
  /// publication linearization point, after route capacity is reserved.
  @_semantics("tarwin.context.any")
  public static func beginOperation(
    router: borrowing ObjectRevocationRouter,
    objectKoid: UInt64,
    operations: borrowing ObjectRightsRevocationSet,
    operation: UInt64, handleOwner: UInt64, handle: UInt64, key: UInt64,
    argument: UInt64, portToken: UInt64, requiredRights: UInt64,
    admissionValid: () -> Bool
  ) -> ObjectRightsOperationArm {
    ObjectRevocationAdmissionCoordinator.begin(
      router: router, objectKoid: objectKoid, operations: operations,
      operation: operation, handleOwner: handleOwner, handle: handle, key: key,
      argument: argument, portToken: portToken, requiredRights: requiredRights,
      admissionValid: admissionValid)
  }

  /// Publish normal completion and settle its exact route as one terminal
  /// edge. A stale ticket posts nothing and touches no route.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func completeOperation<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    objectKoid: UInt64,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    operations.completeSettlingRoute(
      ticket, objectKoid: objectKoid, router: router, sink: &sink)
  }

  /// Publish explicit cancellation and settle its exact route as one
  /// terminal edge, sharing the generationed exactly-once transition with
  /// normal completion and every mass-revocation lane.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func cancelOperation<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    objectKoid: UInt64,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    operations.cancelSettlingRoute(
      ticket, objectKoid: objectKoid, router: router, sink: &sink)
  }

  /// Publish one signal change and settle the routes of every terminal
  /// one-shot userspace wait in the same object-lock edge. The supplied route
  /// object identity must be the header's exact koid; a mismatch is corruption
  /// evidence and publishes no signal or observer completion. Repeating and
  /// edge-triggered postings do not settle routes because their observers
  /// remain armed; their eventual cancellation, destruction or explicit
  /// cancellation edge performs the one settlement.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func publishSignals(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    clear: UInt32, set: UInt32,
    objectKoid: UInt64,
    router: borrowing ObjectRevocationRouter,
    post: (SignalPosting) -> Void
  ) -> ObjectRightsSignalPublication {
    guard objectKoid != 0, header.koid == objectKoid else {
      return ObjectRightsSignalPublication(signals: header.signals, routesConsistent: false)
    }
    var consistent = true
    let word = ObjectLifetime.publishSignals(
      header: header, observers: observers, clear: clear, set: set
    ) { posting in
      if posting.terminal {
        if !settleObserverRoute(
          owner: posting.handleOwner, handle: posting.handle,
          objectKoid: objectKoid, router: router)
        {
          consistent = false
        }
      }
      post(posting)
    }
    return ObjectRightsSignalPublication(signals: word, routesConsistent: consistent)
  }

  /// Admit one userspace `Object.waitAsync` observer as a routed in-flight
  /// operation. The supplied route object identity must be the header's exact
  /// koid, preventing a composition mistake from charging the wait to another
  /// object. The exact-name validation callback runs after route capacity
  /// is reserved and immediately before observer publication, the same
  /// linearization boundary as operation admission. Observer capacity or
  /// validation failure rolls the reservation back exactly once; an already
  /// satisfied one-shot wait posts its terminal delivery and settles that
  /// reservation before the completion evidence is handed to `post`, leaving
  /// no live ticket or route. Repeating and edge observers stay routed while
  /// armed because close and downgrade must still be able to find them.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public static func beginOwnedObserver(
    router: borrowing ObjectRevocationRouter,
    objectKoid: UInt64,
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    signals: UInt32, mode: SignalWaitMode,
    port: UnsafeRawPointer?, key: UInt64,
    handleOwner: UInt64, handle: UInt64,
    admissionValid: () -> Bool,
    post: (SignalPosting) -> Void
  ) -> ObjectRightsObserverArm {
    guard objectKoid != 0, header.koid == objectKoid,
      handleOwner != 0, handle != 0,
      TarwinObjectSignals.waitMaskValid(kind: header.kind, signals: signals),
      unsafe port != nil
    else { return .invalid }

    switch router.begin(owner: handleOwner, handle: handle, objectKoid: objectKoid) {
    case .invalid:
      return .invalid
    case .capacity:
      return .capacity
    case .objectMismatch:
      return .inconsistent
    case .admitted:
      break
    }

    func rollback() -> Bool {
      switch router.finish(owner: handleOwner, handle: handle, objectKoid: objectKoid) {
      case .active, .removed:
        return true
      case .invalid, .missing, .objectMismatch, .inconsistent:
        return false
      }
    }

    guard admissionValid() else {
      return rollback() ? .revokedBeforeAdmission : .inconsistent
    }

    var terminalSettlementConsistent = true
    var terminalSettlementMade = false
    let armed = unsafe ObjectLifetime.armOwnedObserver(
      header: header, observers: observers,
      signals: signals, mode: mode, port: port, key: key,
      handleOwner: handleOwner, handle: handle
    ) { posting in
      if posting.terminal {
        terminalSettlementMade = true
        if !settleObserverRoute(
          owner: posting.handleOwner, handle: posting.handle,
          objectKoid: objectKoid, router: router)
        {
          terminalSettlementConsistent = false
        }
      }
      post(posting)
    }

    switch armed {
    case .invalid:
      return rollback() ? .invalid : .inconsistent
    case .capacity:
      return rollback() ? .capacity : .inconsistent
    case .armed(let ticket, let delivered):
      return .armed(ticket, delivered: delivered)
    case .completed:
      if !terminalSettlementMade {
        terminalSettlementConsistent = settleObserverRoute(
          owner: handleOwner, handle: handle, objectKoid: objectKoid, router: router)
      }
      return terminalSettlementConsistent ? .completed : .inconsistent
    }
  }

  /// Explicitly cancel one armed asynchronous wait and settle its route in
  /// the same terminal edge. A stale ticket posts nothing and touches no
  /// route. When a repeating completion is already in flight the returned
  /// end identifies it; the queued signal completion remains the wait's
  /// terminal user-visible evidence and no duplicate cancellation packet may
  /// be synthesized, but the wait itself is no longer armed and its route is
  /// still retired exactly once here.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func cancelObserver(
    observers: borrowing SignalObserverSet,
    ticket: SignalObserverTicket,
    objectKoid: UInt64,
    router: borrowing ObjectRevocationRouter,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> ObjectRevocationTerminalSettlement {
    guard objectKoid != 0 else { return .invalid }
    guard let end = observers.cancel(ticket) else { return .stale }
    postObserverEnd(end)
    return settleObserverRoute(
      owner: end.handleOwner, handle: end.handle,
      objectKoid: objectKoid, router: router) ? .settled : .inconsistent
  }

  /// Propagate close of one exact process/handle pair through the owning
  /// object only. `withObject` is the composition's object lookup and
  /// object-lock acquisition edge; returning nil means the routed object is
  /// absent, which is corruption evidence rather than successful revocation.
  /// Beneath that object lock the route is withdrawn once, registered
  /// operations cancel in registration order, and owned asynchronous waits
  /// drain in arming order. The route population includes both halves because
  /// every rights-aware wait admission is an in-flight operation; close does
  /// not settle their routes individually because withdrawal already retired
  /// the whole exact-handle population atomically.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func closeHandle<
    Sink: ObjectRightsOperationCompletionSink,
    ObserverSink: ObjectRightsObserverEndSink
  >(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64,
    withObject: (
      UInt64,
      inout Sink,
      inout ObserverSink,
      (borrowing ObjectRightsRevocationSet, borrowing SignalObserverSet, inout Sink, inout ObserverSink)
        -> ObjectRevocationEdgePropagation
    ) -> ObjectRevocationEdgePropagation?,
    sink: inout Sink,
    observerSink: inout ObserverSink
  ) -> ObjectRevocationEdgePropagation {
    guard owner != 0, handle != 0 else { return .invalid }
    let objectKoid: UInt64
    switch router.edge(owner: owner, handle: handle) {
    case .invalid:
      return .invalid
    case .missing:
      return .noRoute
    case .found(let found, _):
      objectKoid = found
    }
    guard let result = withObject(objectKoid, &sink, &observerSink, {
      operations, observers, operationSink, observerEndSink in
      switch router.close(owner: owner, handle: handle) {
      case .invalid:
        return .invalid
      case .missing:
        return .noRoute
      case .withdrawn(let routedObject, let routedOperations):
        guard routedObject == objectKoid else { return .routeMismatch }
        let operationsCancelled = operations.closeHandle(
          owner: owner, handle: handle, sink: &operationSink)
        var observersCancelled = 0
        _ = observers.cancelHandle(owner: owner, handle: handle) { end in
          observersCancelled += 1
          observerEndSink.postRevocationObserverEnd(end)
        }
        let cancelled = operationsCancelled + observersCancelled
        if routedOperations != UInt64(cancelled) {
          return .inconsistent(objectKoid: objectKoid, cancelled: cancelled)
        }
        return .propagated(objectKoid: objectKoid, cancelled: cancelled)
      }
    }) else { return .objectMissing }
    return result
  }

  /// Propagate a replacement downgrade. Only operations whose admission-time
  /// rights dependency intersects the withdrawn mask are cancelled; userspace
  /// waits are exactly such operations because wait admission always depends
  /// on Wait. The replacement capability and every unaffected operation stay
  /// live, so each cancelled wait and registered operation settles its exact
  /// route individually inside this same object-lock edge.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func downgradeHandle<
    Sink: ObjectRightsOperationCompletionSink,
    ObserverSink: ObjectRightsObserverEndSink
  >(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64, revokedRights: UInt64,
    withObject: (
      UInt64,
      inout Sink,
      inout ObserverSink,
      (borrowing ObjectRightsRevocationSet, borrowing SignalObserverSet, inout Sink, inout ObserverSink)
        -> ObjectRevocationEdgePropagation
    ) -> ObjectRevocationEdgePropagation?,
    sink: inout Sink,
    observerSink: inout ObserverSink
  ) -> ObjectRevocationEdgePropagation {
    guard owner != 0, handle != 0 else { return .invalid }
    let objectKoid: UInt64
    switch router.edge(owner: owner, handle: handle) {
    case .invalid:
      return .invalid
    case .missing:
      return .noRoute
    case .found(let found, _):
      objectKoid = found
    }
    guard let result = withObject(objectKoid, &sink, &observerSink, {
      operations, observers, operationSink, observerEndSink in
      let report = operations.downgradeHandleSettlingRoutes(
        owner: owner, handle: handle, revokedRights: revokedRights,
        objectKoid: objectKoid, router: router, sink: &operationSink)
      var consistent = report.consistent
      var observersCancelled = 0
      _ = observers.downgradeHandle(
        owner: owner, handle: handle, revokedRights: revokedRights
      ) { end in
        observersCancelled += 1
        observerEndSink.postRevocationObserverEnd(end)
        if end.handleOwner != owner || end.handle != handle
          || !settleObserverRoute(
            owner: end.handleOwner, handle: end.handle,
            objectKoid: objectKoid, router: router)
        {
          consistent = false
        }
      }
      let cancelled = report.cancelled + observersCancelled
      if !consistent {
        return .inconsistent(objectKoid: objectKoid, cancelled: cancelled)
      }
      return .propagated(objectKoid: objectKoid, cancelled: cancelled)
    }) else { return .objectMissing }
    return result
  }

  /// The unique terminal edge of the object. Operations are cancelled in
  /// registration order first, each completion settling its exact route before
  /// its slot is recycled; observers then drain in arming order. Repeating
  /// completions already in flight are counted and identified to the observer
  /// callback, never given a duplicate terminal packet. The cross-half order
  /// is deliberately the same as OL-001's base-object destruction edge.
  // Invariant: Port addresses are opaque tokens here: stored, compared with
  // nil and handed back to the caller's callbacks, never followed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func destroy<Sink: ObjectRightsOperationCompletionSink>(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    operations: borrowing ObjectRightsRevocationSet,
    objectKoid: UInt64,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> ObjectRightsDestructionEvidence {
    assert(header.released)
    let report = operations.drainSettlingRoutes(
      objectKoid: objectKoid, router: router, sink: &sink)
    var observersDrained = 0
    var repeatingCompletionsInFlight = 0
    var routesConsistent = report.consistent
    observers.drain { end in
      observersDrained += 1
      if end.completionInFlight { repeatingCompletionsInFlight += 1 }
      postObserverEnd(end)
      if !settleObserverRoute(
        owner: end.handleOwner, handle: end.handle,
        objectKoid: objectKoid, router: router)
      {
        routesConsistent = false
      }
    }
    return ObjectRightsDestructionEvidence(
      operationsCancelled: report.cancelled,
      observersDrained: observersDrained,
      repeatingCompletionsInFlight: repeatingCompletionsInFlight,
      routesConsistent: routesConsistent)
  }
}
