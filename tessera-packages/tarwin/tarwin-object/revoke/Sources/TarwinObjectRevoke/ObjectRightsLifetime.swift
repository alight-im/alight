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

/// Routed admission of one synchronous `Object.wait`. The synchronous wait is
/// an in-flight operation for the whole time its thread is blocked; an
/// already satisfied wait neither blocks nor reserves capability metadata.
public enum ObjectRightsBlockingWaitAdmission: Equatable {
  case invalid
  case capacity
  case revokedBeforeAdmission
  case inconsistent
  case satisfied(UInt32)
  case armed(ObjectRightsOperationTicket)
}

/// The complete userspace admission result of one ordinary asynchronous
/// object operation. The first three cases are the generic handle capability
/// boundary; the remaining cases are the object-lock revocation publication
/// edge. `armed` means the operation registry and exact route were published
/// atomically and the object owner's nonfailing production callback ran while
/// the same exact object lock was still held.
public enum ObjectRightsOperationAdmission: Equatable {
  case invalidHandle
  case wrongType
  case accessDenied
  case invalid
  case capacity
  case revokedBeforeAdmission
  /// Fixed router or object-space metadata no longer corresponded. This is
  /// fail-closed corruption evidence, never a revocation race or userspace
  /// input failure.
  case inconsistent
  case armed(ObjectRightsOperationTicket)
}

/// Evidence of one object signal publication edge that includes synchronous
/// waits. `blockingWaitsCompleted` counts exactly the wait operations whose
/// terminal signal evidence and route accounting were produced in this edge.
public struct ObjectRightsBlockingPublication: Equatable, Sendable {
  public let signals: UInt32
  public let blockingWaitsCompleted: Int
  public let routesConsistent: Bool

  @_semantics("tarwin.context.any")
  public init(signals: UInt32, blockingWaitsCompleted: Int, routesConsistent: Bool) {
    self.signals = signals
    self.blockingWaitsCompleted = blockingWaitsCompleted
    self.routesConsistent = routesConsistent
  }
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
/// replacement propagation, synchronous object waits as first-class routed
/// operations, and destruction that drains operations before observers in the
/// order pinned by OL-001. Kernel object spaces should use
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

  /// Admit one complete userspace asynchronous object operation through its
  /// exact handle. This is the ordinary-operation counterpart of the complete
  /// wait edges: the table read view first proves the exact publication,
  /// object type and every right the operation depends on; the object koid is
  /// then copied from that same pinned header, the caller's exact-object lock
  /// is entered, the exact route and operation record are reserved and
  /// published as one transaction, and the same handle generation is
  /// revalidated at that linearization point. `expectedKind` uses the handle
  /// layer's normal kind rule: zero means the caller intentionally accepts
  /// every object kind, while an object-specific operation normally passes
  /// its exact kind.
  ///
  /// `publish` is the object owner's nonfailing production publication edge
  /// and runs only after `.armed`, while the object pin and exact object lock
  /// are both still held. It may enqueue or start the operation but must not
  /// terminally complete the ticket itself: a completion arriving after this
  /// edge uses the ordinary exactly-once terminal surface under the same
  /// object lock. Because close propagation cannot pass that lock until the
  /// callback returns, there is no representable instant in which close can
  /// cancel the operation before its object-specific publication exists.
  /// Operations that can complete synchronously before becoming in-flight
  /// work must complete before using this admission edge rather than occupy
  /// revocation metadata retroactively.
  // Invariant: `view` belongs to the admitting process's pinned table and the
  // caller holds its read epoch for the whole call. `retire` is the epoch
  // retirement lane. The object pin is dropped after the exact-object lock is
  // released; `publish` is synchronous, nonescaping and never reenters this
  // operation registry or handle table.
  @_semantics("tarwin.context.any")
  public static func beginOperation(
    in view: HandleReadView,
    handleOwner: UInt64,
    handle: UInt64,
    expectedKind: UInt32,
    operation: UInt64,
    key: UInt64,
    argument: UInt64,
    portToken: UInt64,
    requiredRights: UInt64,
    router: borrowing ObjectRevocationRouter,
    operations: borrowing ObjectRightsRevocationSet,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    lockObject: (UnsafePointer<ObjectHeader>) -> Void,
    unlockObject: (UnsafePointer<ObjectHeader>) -> Void,
    publish: (ObjectRightsOperationTicket) -> Void
  ) -> ObjectRightsOperationAdmission {
    switch view.pinWithinEpoch(handle, kind: expectedKind, need: requiredRights) {
    case .invalidHandle:
      return .invalidHandle
    case .wrongType:
      return .wrongType
    case .accessDenied:
      return .accessDenied
    case .found(let grant):
      let header = unsafe grant.header
      unsafe lockObject(header)
      let outcome = beginOperation(
        router: router,
        objectKoid: unsafe header.pointee.koid,
        operations: operations,
        operation: operation,
        handleOwner: handleOwner,
        handle: handle,
        key: key,
        argument: argument,
        portToken: portToken,
        requiredRights: requiredRights,
        admissionValid: {
          unsafe ObjectHandleAdmission.exactNameStillPublished(
            in: view, name: handle, retire: retire)
        })
      if case .armed(let ticket) = outcome {
        publish(ticket)
      }
      unsafe unlockObject(header)
      unsafe grant.drop(retire: retire)
      switch outcome {
      case .invalid:
        return .invalid
      case .capacity:
        return .capacity
      case .revokedBeforeAdmission:
        return .revokedBeforeAdmission
      case .armed(let ticket):
        return .armed(ticket)
      }
    }
  }

  /// Admit one synchronous `Object.wait` as a routed in-flight operation. The
  /// immutable object header supplies the only route object identity. The
  /// operation token is the composition's opaque nonzero waiter identity and
  /// the port token is its opaque nonzero sleep-completion identity; this
  /// layer never interprets either. The wait evaluates the header's live
  /// signal word inside the operation lock after exact-name revalidation. If
  /// already satisfied, its route reservation is settled in this same edge
  /// and no ticket exists. If armed, close, replacement withdrawal of Wait,
  /// timeout, thread stop, signal publication or destruction must retire the
  /// generationed ticket exactly once.
  @_semantics("tarwin.context.any")
  public static func beginBlockingWait(
    router: borrowing ObjectRevocationRouter,
    header: borrowing ObjectHeader,
    operations: borrowing ObjectRightsRevocationSet,
    operation: UInt64, handleOwner: UInt64, handle: UInt64, key: UInt64,
    argument: UInt64, portToken: UInt64, signals: UInt32,
    admissionValid: () -> Bool
  ) -> ObjectRightsBlockingWaitAdmission {
    let objectKoid = header.koid
    guard objectKoid != 0 else { return .invalid }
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

    let armed = operations.beginBlockingWait(
      kind: header.kind,
      operation: operation, handleOwner: handleOwner, handle: handle,
      key: key, argument: argument, portToken: portToken, signals: signals,
      currentSignals: { header.signals },
      admissionValid: admissionValid)
    switch armed {
    case .invalid:
      return rollback() ? .invalid : .inconsistent
    case .capacity:
      return rollback() ? .capacity : .inconsistent
    case .revokedBeforeAdmission:
      return rollback() ? .revokedBeforeAdmission : .inconsistent
    case .satisfied(let bits):
      return rollback() ? .satisfied(bits) : .inconsistent
    case .armed(let ticket):
      return .armed(ticket)
    }
  }

  /// Publish normal completion and settle its exact route as one terminal
  /// edge. The route object identity is copied from the immutable header of
  /// the object whose registry owns the ticket; accepting a parallel koid
  /// would only permit a composition to settle this object's operation
  /// against another object's route. A stale ticket posts nothing and touches
  /// no route.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func completeOperation<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    header: borrowing ObjectHeader,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    operations.completeSettlingRoute(
      ticket, objectKoid: header.koid, router: router, sink: &sink)
  }

  /// Publish explicit cancellation and settle its exact route as one
  /// terminal edge, sharing the generationed exactly-once transition with
  /// normal completion and every mass-revocation lane. As in normal
  /// completion the immutable object header is the only route identity.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func cancelOperation<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    header: borrowing ObjectHeader,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    operations.cancelSettlingRoute(
      ticket, objectKoid: header.koid, router: router, sink: &sink)
  }

  /// Publish one signal change to synchronous waiters first and asynchronous
  /// observers second, matching the kernel notification order of Tarwin §9.6.
  /// A satisfied blocking wait is an operation completion in registration
  /// order and settles its exact route before its slot is recycled. A terminal
  /// one-shot observer delivery likewise settles its route in arming order.
  /// The two populations have different specification order domains —
  /// operations by registration, observers by arming — and this edge keeps
  /// both exact rather than forcing one registry to impersonate the other.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func publishSignals<Sink: ObjectRightsOperationCompletionSink>(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    operations: borrowing ObjectRightsRevocationSet,
    clear: UInt32, set: UInt32,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink,
    post: (SignalPosting) -> Void
  ) -> ObjectRightsBlockingPublication {
    guard header.koid != 0 else {
      return ObjectRightsBlockingPublication(
        signals: header.signals, blockingWaitsCompleted: 0, routesConsistent: false)
    }
    let objectKoid = header.koid
    let word = header.updateSignals(clear: clear, set: set)
    let report = operations.publishBlockingWaitsSettlingRoutes(
      word, objectKoid: objectKoid, router: router, sink: &sink)
    var consistent = report.consistent
    observers.signalChanged(word) { posting in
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
    return ObjectRightsBlockingPublication(
      signals: word, blockingWaitsCompleted: report.cancelled,
      routesConsistent: consistent)
  }

  /// Retire one synchronous wait at its deadline and settle its exact route
  /// in the same terminal edge. The immutable object header supplies the only
  /// route object identity. A stale ticket means publication, revocation or
  /// thread stop already won; nothing is posted and no route is touched.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func timeoutBlockingWait<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    header: borrowing ObjectHeader,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    operations.timeoutBlockingWaitSettlingRoute(
      ticket, objectKoid: header.koid, router: router, sink: &sink)
  }

  /// Retire one synchronous wait because its thread stopped or was
  /// interrupted, settling its exact route in the same terminal edge. The
  /// immutable object header supplies the only route object identity.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func stopBlockingWait<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    header: borrowing ObjectHeader,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    operations.stopBlockingWaitSettlingRoute(
      ticket, objectKoid: header.koid, router: router, sink: &sink)
  }

  /// Observer-only publication primitive for compositions that have no
  /// synchronous object waits. Signal-capable user objects normally use
  /// `publishSignals`, whose edge includes blocking-wait completion before
  /// observer delivery. The immutable object header supplies the only route
  /// object identity, so charging one object's terminal observer against
  /// another object's route is unrepresentable at this surface. Repeating and
  /// edge-triggered postings do not settle routes because their observers
  /// remain armed; their eventual cancellation, destruction or explicit
  /// cancellation edge performs the one settlement.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func publishObserverSignals(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    clear: UInt32, set: UInt32,
    router: borrowing ObjectRevocationRouter,
    post: (SignalPosting) -> Void
  ) -> ObjectRightsSignalPublication {
    guard header.koid != 0 else {
      return ObjectRightsSignalPublication(signals: header.signals, routesConsistent: false)
    }
    let objectKoid = header.koid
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

  /// Acknowledge userspace taking one repeating wait completion. The observer
  /// remains armed and therefore keeps its exact revocation route: this edge
  /// only clears the consumption gate and evaluates the live signal word under
  /// the caller's object lock. If the waited level is still asserted it posts
  /// the next nonterminal completion; if it is clear no completion is
  /// synthesized. Stale tickets, nonrepeating observers and observers without
  /// a completion in flight are ignored as stale, so a duplicate port
  /// acknowledgement cannot reuse a recycled observer slot or weaken exact
  /// cancellation accounting.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public static func observerCompletionTaken(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    ticket: SignalObserverTicket,
    post: (SignalPosting) -> Void
  ) -> SignalObserverAcknowledge {
    observers.completionTaken(ticket, currentSignals: header.signals, post: post)
  }

  /// Admit one userspace `Object.waitAsync` observer as a routed in-flight
  /// operation. The immutable object header supplies the only route object
  /// identity, preventing a composition mistake from charging the wait to
  /// another object. The exact-name validation callback runs after route capacity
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
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    signals: UInt32, mode: SignalWaitMode,
    port: UnsafeRawPointer?, key: UInt64,
    handleOwner: UInt64, handle: UInt64,
    admissionValid: () -> Bool,
    post: (SignalPosting) -> Void
  ) -> ObjectRightsObserverArm {
    let objectKoid = header.koid
    guard objectKoid != 0,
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

  /// Admit one complete userspace synchronous `Object.wait` through its exact
  /// handle. The generic object-call plane first proves the exact published
  /// handle, Wait right, nonzero mask and kind-specific signal vocabulary
  /// beneath the table read epoch. This edge then enters the caller's lock for
  /// the same pinned object, copies the revocation object koid from that
  /// object rather than trusting a parallel input, reserves the exact route
  /// and revalidates the same handle generation before publishing blocking
  /// operation metadata. A wait already satisfied at that linearization point
  /// completes immediately and occupies neither operation capacity nor a
  /// route.
  ///
  /// `operation` is the composition's never-reused in-flight operation
  /// identity while the thread is blocked; `key`, `argument` and `portToken`
  /// are the operation-completion payload owned by that composition. The
  /// lock callbacks have the same exact-object contract as `waitAsync`: they
  /// receive the pinned header, and the lock they enter and leave around this
  /// one admission edge must serialize signal publication, operation mutation
  /// and revocation for that object.
  // Invariant: `view` belongs to the admitting process's pinned table and the
  // caller holds its read epoch for the whole call. `retire` is the epoch
  // retirement lane. Sleeping, deadline enforcement and later thread wakeup
  // remain in the synchronization/thread compositions; this edge publishes
  // only the rights-aware in-flight operation evidence.
  @_semantics("tarwin.context.any")
  public static func waitBlocking(
    in view: HandleReadView,
    handleOwner: UInt64,
    handle: UInt64,
    signals: UInt32,
    operation: UInt64,
    key: UInt64,
    argument: UInt64,
    portToken: UInt64,
    router: borrowing ObjectRevocationRouter,
    operations: borrowing ObjectRightsRevocationSet,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    lockObject: (UnsafePointer<ObjectHeader>) -> Void,
    unlockObject: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ObjectGenericCalls.Wait<ObjectRightsBlockingWaitAdmission> {
    unsafe ObjectGenericCalls.waitBlocking(
      in: view, name: handle, signals: signals, retire: retire
    ) { header in
      unsafe lockObject(header)
      let outcome = beginBlockingWait(
        router: router,
        header: unsafe header.pointee,
        operations: operations,
        operation: operation,
        handleOwner: handleOwner,
        handle: handle,
        key: key,
        argument: argument,
        portToken: portToken,
        signals: signals,
        admissionValid: {
          unsafe ObjectHandleAdmission.exactNameStillPublished(
            in: view, name: handle, retire: retire)
        })
      unsafe unlockObject(header)
      return outcome
    }
  }

  /// Admit one complete userspace `Object.waitAsync` through its exact handle.
  /// This is the composition edge that joins the two halves that are easy to
  /// accidentally pair by hand: the generic call plane proves the published
  /// handle, Wait right and kind-specific signal vocabulary beneath the table
  /// read epoch, while the rights-aware object edge reserves the exact route,
  /// revalidates the same generation at the object-lock linearization point
  /// and only then occupies observer capacity. The object koid is derived
  /// from the pinned header inside the admission edge, so a caller cannot
  /// accidentally charge the wait to a different object.
  ///
  /// `lockObject` and `unlockObject` are the composition's exact-object
  /// locking edge. They receive the same pinned header the admission resolved;
  /// the lock they enter and leave around the arming edge must serialize
  /// signal publication, observer mutation and revocation for that object.
  /// Because this helper itself invokes arming exactly once between the two
  /// callbacks, a composition cannot accidentally arm twice or omit the arm
  /// inside a permissive with-lock closure. The port pointer remains opaque
  /// here; resolving and pinning the
  /// destination port is the IPC composition's separate capability edge.
  /// `handleOwner` is the admitting process object's never-reused koid, never
  /// a process identifier or numeric table index.
  // Invariant: `view` belongs to the admitting process's pinned table and the
  // caller holds its read epoch for the whole call. `retire` is the epoch
  // retirement lane. Port addresses are opaque tokens: stored and handed back,
  // never followed.
  @_semantics("tarwin.context.any")
  public static func waitAsync(
    in view: HandleReadView,
    handleOwner: UInt64,
    handle: UInt64,
    signals: UInt32,
    mode: SignalWaitMode,
    port: UnsafeRawPointer?,
    key: UInt64,
    router: borrowing ObjectRevocationRouter,
    observers: borrowing SignalObserverSet,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    lockObject: (UnsafePointer<ObjectHeader>) -> Void,
    unlockObject: (UnsafePointer<ObjectHeader>) -> Void,
    post: (SignalPosting) -> Void
  ) -> ObjectGenericCalls.Wait<ObjectRightsObserverArm> {
    unsafe ObjectGenericCalls.waitAsync(
      in: view, name: handle, signals: signals, retire: retire
    ) { header in
      unsafe lockObject(header)
      let outcome = unsafe beginOwnedObserver(
        router: router,
        header: unsafe header.pointee,
        observers: observers,
        signals: signals,
        mode: mode,
        port: port,
        key: key,
        handleOwner: handleOwner,
        handle: handle,
        admissionValid: {
          unsafe ObjectHandleAdmission.exactNameStillPublished(
            in: view, name: handle, retire: retire)
        },
        post: post)
      unsafe unlockObject(header)
      return outcome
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
    header: borrowing ObjectHeader,
    router: borrowing ObjectRevocationRouter,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> ObjectRevocationTerminalSettlement {
    guard header.koid != 0 else { return .invalid }
    guard let end = observers.cancel(ticket) else { return .stale }
    postObserverEnd(end)
    return settleObserverRoute(
      owner: end.handleOwner, handle: end.handle,
      objectKoid: header.koid, router: router) ? .settled : .inconsistent
  }

  /// Propagate close after the routed object has already been selected and
  /// its exact object lock acquired. The caller must also hold the correct
  /// router shard serialization for `owner`/`handle` for the duration of this
  /// bounded route mutation. This split is what lets a production composition
  /// release the router shard after its read-only edge lookup, wait for the
  /// object lock without holding that shard, and then retake only the shard
  /// beneath the object lock as the lock order requires.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func closeRoutedHandle<
    Sink: ObjectRightsOperationCompletionSink,
    ObserverSink: ObjectRightsObserverEndSink
  >(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64, objectKoid: UInt64,
    operations: borrowing ObjectRightsRevocationSet,
    observers: borrowing SignalObserverSet,
    sink: inout Sink,
    observerSink: inout ObserverSink
  ) -> ObjectRevocationEdgePropagation {
    switch router.close(owner: owner, handle: handle) {
    case .invalid:
      return .invalid
    case .missing:
      return .noRoute
    case .withdrawn(let routedObject, let routedOperations):
      guard routedObject == objectKoid else { return .routeMismatch }
      let operationsCancelled = operations.closeHandle(
        owner: owner, handle: handle, sink: &sink)
      var observersCancelled = 0
      _ = observers.cancelHandle(owner: owner, handle: handle) { end in
        observersCancelled += 1
        observerSink.postRevocationObserverEnd(end)
      }
      let cancelled = operationsCancelled + observersCancelled
      if routedOperations != UInt64(cancelled) {
        return .inconsistent(objectKoid: objectKoid, cancelled: cancelled)
      }
      return .propagated(objectKoid: objectKoid, cancelled: cancelled)
    }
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
      closeRoutedHandle(
        router: router, owner: owner, handle: handle, objectKoid: objectKoid,
        operations: operations, observers: observers,
        sink: &operationSink, observerSink: &observerEndSink)
    }) else { return .objectMissing }
    return result
  }

  /// Propagate a replacement downgrade after the routed object has already
  /// been selected and its exact object lock acquired. The correct router
  /// shard serialization for `owner`/`handle` must be held for the whole
  /// bounded cancellation-and-migration mutation. Cancellation settles old
  /// generation routes first; surviving operations and observers then migrate
  /// to `replacementHandle` and the router populations move or merge in the
  /// same object-lock edge.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func downgradeRoutedHandle<
    Sink: ObjectRightsOperationCompletionSink,
    ObserverSink: ObjectRightsObserverEndSink
  >(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64, replacementHandle: UInt64, revokedRights: UInt64,
    objectKoid: UInt64,
    operations: borrowing ObjectRightsRevocationSet,
    observers: borrowing SignalObserverSet,
    sink: inout Sink,
    observerSink: inout ObserverSink
  ) -> ObjectRevocationEdgePropagation {
    let report = operations.downgradeHandleSettlingRoutes(
      owner: owner, handle: handle, revokedRights: revokedRights,
      objectKoid: objectKoid, router: router, sink: &sink)
    var consistent = report.consistent
    var observersCancelled = 0
    _ = observers.downgradeHandle(
      owner: owner, handle: handle, revokedRights: revokedRights
    ) { end in
      observersCancelled += 1
      observerSink.postRevocationObserverEnd(end)
      if end.handleOwner != owner || end.handle != handle
        || !settleObserverRoute(
          owner: end.handleOwner, handle: end.handle,
          objectKoid: objectKoid, router: router)
      {
        consistent = false
      }
    }
    let cancelled = report.cancelled + observersCancelled
    let operationsMigrated = operations.migrateHandle(
      owner: owner, handle: handle, replacement: replacementHandle)
    let observersMigrated = observers.migrateHandle(
      owner: owner, handle: handle, replacement: replacementHandle)
    let survivors = operationsMigrated + observersMigrated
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
      return .inconsistent(objectKoid: objectKoid, cancelled: cancelled)
    }
    return .propagated(objectKoid: objectKoid, cancelled: cancelled)
  }

  /// Propagate a replacement downgrade. Only operations whose admission-time
  /// rights dependency intersects the withdrawn mask are cancelled; userspace
  /// waits are exactly such operations because wait admission always depends
  /// on Wait. Every surviving registered operation, synchronous wait and
  /// asynchronous wait then migrates its revocation identity from the
  /// invalidated old name to `replacementHandle`: replacement is one narrowed
  /// capability, so closing that replacement must still revoke the work it
  /// inherited. Cancelled operations settle the old route individually before
  /// survivor migration; the surviving route population is moved or merged
  /// beneath the same object-lock edge.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func downgradeHandle<
    Sink: ObjectRightsOperationCompletionSink,
    ObserverSink: ObjectRightsObserverEndSink
  >(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64, replacementHandle: UInt64, revokedRights: UInt64,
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
    guard let result = withObject(objectKoid, &sink, &observerSink, {
      operations, observers, operationSink, observerEndSink in
      downgradeRoutedHandle(
        router: router, owner: owner, handle: handle,
        replacementHandle: replacementHandle, revokedRights: revokedRights,
        objectKoid: objectKoid,
        operations: operations, observers: observers,
        sink: &operationSink, observerSink: &observerEndSink)
    }) else { return .objectMissing }
    return result
  }

  /// The unique terminal edge of the object. Operations are cancelled in
  /// registration order first, each completion settling its exact route before
  /// its slot is recycled; observers then drain in arming order. Repeating
  /// completions already in flight are counted and identified to the observer
  /// callback, never given a duplicate terminal packet. The cross-half order
  /// is deliberately the same as OL-001's base-object destruction edge. The
  /// route object identity is the immutable koid in `header`; accepting a
  /// second caller-supplied identity here would only create a way to settle
  /// this object's operations against another object's routes.
  // Invariant: Port addresses are opaque tokens here: stored, compared with
  // nil and handed back to the caller's callbacks, never followed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func destroy<Sink: ObjectRightsOperationCompletionSink>(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    operations: borrowing ObjectRightsRevocationSet,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> ObjectRightsDestructionEvidence {
    assert(header.released)
    let objectKoid = header.koid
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
