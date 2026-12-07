import TarwinObject

/// The result of propagating one handle-table edge through route and object
/// operation registries. `noRoute` means every operation that used the exact
/// pair had already reached a terminal completion before the edge's object
/// operation lock was taken; it is not an error. `inconsistent` is corruption
/// evidence: completions were correctly posted, but their fixed route metadata
/// did not settle exactly once.
public enum ObjectRevocationEdgePropagation: Equatable, Sendable {
  case invalid
  case noRoute
  /// The composition could not select the externally serialized router shard
  /// for the exact edge. This is corruption evidence, never successful
  /// revocation.
  case routerMissing
  case objectMissing
  case routeMismatch
  case inconsistent(objectKoid: UInt64, cancelled: Int)
  case propagated(objectKoid: UInt64, cancelled: Int)
}

/// Composition edges between the exact-handle router and object-owned
/// revocation sets. The router alone can answer which object an edge affects;
/// the revocation set alone can cancel only once it is reached. These functions
/// join the two halves in the required order:
///
/// * perform the read-only route lookup before waiting for the object lock;
/// * let the caller's `withOperations` lookup take that object lock and invoke
///   the operation body inside it;
/// * withdraw or settle the route beneath the same object lock while terminal
///   completions are posted.
///
/// Completion publication is a mutable sink rather than a stored closure, so
/// the composition can pass queue state through nested route/object lookups
/// without allocation. The sink is synchronous: it is never used after the
/// access call returns, and it must only enqueue completion evidence rather
/// than reenter the publishing object.
///
/// The caller still owns external serialization of the selected router shard.
/// Following this order means the shard lock is never held while waiting for
/// an object lock: it is released after the edge lookup and retaken only for
/// the bounded router mutation made inside the object lock.
public enum ObjectRevocationEdgeCoordinator {
  /// Propagate close of one exact process/handle pair. Close is all-or-nothing
  /// for the operations admitted through that pair and is independent of
  /// duplicate handles. Withdrawing the route here accounts for every
  /// completion the close scan posts, so those completions must not be passed
  /// to `finish` again.
  @_semantics("tarwin.context.any")
  public static func close<Sink: ObjectRightsOperationCompletionSink>(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64,
    withOperations: (
      UInt64,
      inout Sink,
      (borrowing ObjectRightsRevocationSet, inout Sink) -> ObjectRevocationEdgePropagation
    ) -> ObjectRevocationEdgePropagation?,
    sink: inout Sink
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
    guard let result = withOperations(objectKoid, &sink, { operations, operationSink in
      switch router.close(owner: owner, handle: handle) {
      case .invalid:
        return .invalid
      case .missing:
        return .noRoute
      case .withdrawn(let routedObject, let routedOperations):
        guard routedObject == objectKoid else { return .routeMismatch }
        let cancelled = operations.closeHandle(
          owner: owner, handle: handle, sink: &operationSink)
        if routedOperations != cancelled {
          return .inconsistent(objectKoid: objectKoid, cancelled: cancelled)
        }
        return .propagated(objectKoid: objectKoid, cancelled: cancelled)
      }
    }) else { return .objectMissing }
    return result
  }

  /// Propagate a replacement downgrade. Every cancellation the object posts
  /// also settles exactly one operation in the old-generation route. Surviving
  /// operations remain the same in-flight admissions but migrate their exact
  /// revocation ownership to `replacementHandle`; their route population then
  /// moves or merges beneath the same object-lock edge. This operation-only
  /// surface exists for objects with no asynchronous observer half; complete
  /// userspace object composition uses `ObjectRightsLifetime.downgradeHandle`.
  @_semantics("tarwin.context.any")
  public static func downgrade<Sink: ObjectRightsOperationCompletionSink>(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64, replacementHandle: UInt64, revokedRights: UInt64,
    withOperations: (
      UInt64,
      inout Sink,
      (borrowing ObjectRightsRevocationSet, inout Sink) -> ObjectRevocationEdgePropagation
    ) -> ObjectRevocationEdgePropagation?,
    sink: inout Sink
  ) -> ObjectRevocationEdgePropagation {
    guard owner != 0, handle != 0, replacementHandle != 0,
      replacementHandle != handle
    else { return .invalid }
    let objectKoid: UInt64
    switch router.edge(owner: owner, handle: handle) {
    case .invalid:
      return .invalid
    case .missing:
      return .noRoute
    case .found(let found, _):
      objectKoid = found
    }
    guard let result = withOperations(objectKoid, &sink, { operations, operationSink in
      let report = operations.downgradeHandleSettlingRoutes(
        owner: owner, handle: handle, revokedRights: revokedRights,
        objectKoid: objectKoid, router: router, sink: &operationSink)
      var consistent = report.consistent
      let survivors = operations.migrateHandle(
        owner: owner, handle: handle, replacement: replacementHandle)
      switch router.replace(
        owner: owner, handle: handle, replacement: replacementHandle,
        objectKoid: objectKoid)
      {
      case .missing:
        if survivors != 0 { consistent = false }
      case .migrated(let migratedOperations, _, _):
        if survivors == 0 || migratedOperations != UInt64(survivors) { consistent = false }
      case .invalid, .objectMismatch, .inconsistent:
        consistent = false
      }
      if !consistent {
        return .inconsistent(objectKoid: objectKoid, cancelled: report.cancelled)
      }
      return .propagated(objectKoid: objectKoid, cancelled: report.cancelled)
    }) else { return .objectMissing }
    return result
  }

  /// Settle the route of one operation whose terminal completion was posted
  /// outside mass revocation. Downgrade and destruction use the same exact
  /// settlement for every completion they post; close must not use it because
  /// close withdrawal already retires the route population atomically.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func settleCompletion(
    router: borrowing ObjectRevocationRouter,
    objectKoid: UInt64,
    completion: ObjectRightsOperationCompletion
  ) -> ObjectRevocationFinish {
    router.finish(
      owner: completion.handleOwner, handle: completion.handle,
      objectKoid: objectKoid)
  }

  /// Drain an object being destroyed. The caller invokes this under the
  /// object operation lock after new admissions became impossible. Every
  /// destruction completion is posted in registration order and settles its
  /// exact route exactly once, however many different process/handle pairs
  /// named the object.
  @_semantics("tarwin.context.any")
  public static func drainObject<Sink: ObjectRightsOperationCompletionSink>(
    router: borrowing ObjectRevocationRouter,
    objectKoid: UInt64,
    operations: borrowing ObjectRightsRevocationSet,
    sink: inout Sink
  ) -> ObjectRevocationEdgePropagation {
    guard objectKoid != 0 else { return .invalid }
    let report = operations.drainSettlingRoutes(
      objectKoid: objectKoid, router: router, sink: &sink)
    if !report.consistent {
      return .inconsistent(objectKoid: objectKoid, cancelled: report.cancelled)
    }
    return .propagated(objectKoid: objectKoid, cancelled: report.cancelled)
  }
}
