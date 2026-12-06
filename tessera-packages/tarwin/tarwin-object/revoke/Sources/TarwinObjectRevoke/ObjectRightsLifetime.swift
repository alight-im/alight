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

  /// Propagate close of one exact process/handle pair through the owning
  /// object only. `withOperations` is the composition's object lookup and
  /// object-lock acquisition edge; returning nil means the routed object is
  /// absent, which is corruption evidence rather than successful revocation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func closeHandle<Sink: ObjectRightsOperationCompletionSink>(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64,
    withOperations: (
      UInt64,
      inout Sink,
      (borrowing ObjectRightsRevocationSet, inout Sink) -> ObjectRevocationEdgePropagation
    ) -> ObjectRevocationEdgePropagation?,
    sink: inout Sink
  ) -> ObjectRevocationEdgePropagation {
    ObjectRevocationEdgeCoordinator.close(
      router: router, owner: owner, handle: handle,
      withOperations: withOperations, sink: &sink)
  }

  /// Propagate a replacement downgrade. Only operations whose admission-time
  /// rights dependency intersects the withdrawn mask are cancelled; all other
  /// operations and the route itself remain live.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func downgradeHandle<Sink: ObjectRightsOperationCompletionSink>(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64, revokedRights: UInt64,
    withOperations: (
      UInt64,
      inout Sink,
      (borrowing ObjectRightsRevocationSet, inout Sink) -> ObjectRevocationEdgePropagation
    ) -> ObjectRevocationEdgePropagation?,
    sink: inout Sink
  ) -> ObjectRevocationEdgePropagation {
    ObjectRevocationEdgeCoordinator.downgrade(
      router: router, owner: owner, handle: handle, revokedRights: revokedRights,
      withOperations: withOperations, sink: &sink)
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
    observers.drain { end in
      observersDrained += 1
      if end.completionInFlight { repeatingCompletionsInFlight += 1 }
      postObserverEnd(end)
    }
    return ObjectRightsDestructionEvidence(
      operationsCancelled: report.cancelled,
      observersDrained: observersDrained,
      repeatingCompletionsInFlight: repeatingCompletionsInFlight,
      routesConsistent: report.consistent)
  }
}
