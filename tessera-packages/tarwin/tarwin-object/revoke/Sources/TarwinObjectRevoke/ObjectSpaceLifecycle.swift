import TarwinObject

/// The machine half a kernel composition supplies to the production
/// revocation object-space lifecycle. Implementations are pinned kernel
/// composition state. Space locking methods select the shard for an exact
/// object koid and hold that shard gate until the matching unlock. Object
/// locking methods receive the exact object header stored in the registration
/// and must enter or leave the object owner's revocation lock for that object;
/// completion and observer-end methods enqueue or hand off terminal ownership
/// evidence and must not reenter the object lock that produced it.
public protocol ObjectRevocationSpaceMachine {
  /// Enter the object-space shard gate selected by `koid` and return that
  /// shard's pinned revocation directory. Production compositions use
  /// `ObjectRevocationObjectSpace.shardIndex(koid:shardCount:)` over their
  /// fixed shard array. Returning nil means no live shard registration exists
  /// and no shard lock remains held. The successful lock is held until the
  /// matching `unlockRevocationObjectSpace` for the same koid.
  @_semantics("tarwin.context.any")
  mutating func lockRevocationObjectSpace(
    koid: UInt64
  ) -> UnsafePointer<ObjectRevocationObjectSpace>?
  @_semantics("tarwin.context.any")
  mutating func unlockRevocationObjectSpace(koid: UInt64)

  @_semantics("tarwin.context.any")
  mutating func lockRevocationObject(_ header: UnsafePointer<ObjectHeader>)
  @_semantics("tarwin.context.any")
  mutating func unlockRevocationObject(_ header: UnsafePointer<ObjectHeader>)

  /// One operation reached terminal revocation or completion evidence.
  @_semantics("tarwin.context.any")
  mutating func postRevocationOperationCompletion(
    _ completion: ObjectRightsOperationCompletion)
  /// One asynchronous wait reached its terminal or ownership-transfer edge.
  @_semantics("tarwin.context.any")
  mutating func postRevocationObserverEnd(_ end: SignalObserverEnd)

  /// Enqueue final object destruction; storage reclamation remains the
  /// object owner's epoch lane, never this table mutation lane.
  @_semantics("tarwin.context.any")
  mutating func retireRevocationObject(_ header: UnsafePointer<ObjectHeader>)
  /// A handle moved out of the process. Already admitted operations survive;
  /// this hook is diagnostics and future-admission evidence only.
  @_semantics("tarwin.context.any")
  mutating func revocationHandleTransferred(process: UInt64, name: UInt64)
  /// The final closeable capability to an object disappeared globally.
  @_semantics("tarwin.context.any")
  mutating func revocationLastHandleClosed(koid: UInt64, kind: UInt32)

  /// Exact evidence of one close propagation. `noRoute` is benign when every
  /// operation terminated before the close edge; `objectMissing`, route
  /// mismatch and inconsistency are fail-closed corruption evidence.
  @_semantics("tarwin.context.any")
  mutating func revocationClosePropagated(_ result: ObjectRevocationEdgePropagation)
  /// Exact evidence of one replacement-downgrade propagation.
  @_semantics("tarwin.context.any")
  mutating func revocationDowngradePropagated(_ result: ObjectRevocationEdgePropagation)
}

/// Operation-completion forwarding half of the lifecycle adapter. Keeping the
/// operation and observer sinks as separate values lets one machine receive
/// both streams without overlapping inout access to that machine.
@safe
public struct ObjectRevocationSpaceOperationSink<Machine: ObjectRevocationSpaceMachine>:
  ObjectRightsOperationCompletionSink
{
  private let machine: UnsafeMutablePointer<Machine>

  // Invariant: The caller promises `machine` is pinned composition state that
  // outlives every synchronous propagation edge using this value.
  @_semantics("tarwin.context.any")
  public init(machine: UnsafeMutablePointer<Machine>) {
    unsafe self.machine = machine
  }

  @_semantics("tarwin.context.any")
  public mutating func postRevocationCompletion(
    _ completion: ObjectRightsOperationCompletion
  ) {
    unsafe machine.pointee.postRevocationOperationCompletion(completion)
  }
}

/// Observer-end forwarding half of the lifecycle adapter.
@safe
public struct ObjectRevocationSpaceObserverSink<Machine: ObjectRevocationSpaceMachine>:
  ObjectRightsObserverEndSink
{
  private let machine: UnsafeMutablePointer<Machine>

  // Invariant: As in `ObjectRevocationSpaceOperationSink`.
  @_semantics("tarwin.context.any")
  public init(machine: UnsafeMutablePointer<Machine>) {
    unsafe self.machine = machine
  }

  @_semantics("tarwin.context.any")
  public mutating func postRevocationObserverEnd(_ end: SignalObserverEnd) {
    unsafe machine.pointee.postRevocationObserverEnd(end)
  }
}

/// The result of joining final object-reference release with terminal
/// revocation destruction. `destroyed` is produced only by the unique release
/// winner whose exact object registration still exists; `missingRegistration`
/// is fail-closed corruption evidence because a registered object reached its
/// terminal release without selectable revocation state.
public enum ObjectRevocationObjectRelease: Equatable {
  case stillLive
  case alreadyReleased
  case destroyed(ObjectRightsDestructionEvidence)
  case missingRegistration
}

/// Production lifecycle adapter between `RevokingHandleTable` and the sharded
/// production revocation object spaces.
///
/// The adapter is deliberately small because all semantic authority is in the
/// table, router, directories and per-object lifetime edges. Its important
/// production role is ordering: first the router's read-only exact edge names
/// the object koid, then the machine enters the shard gate for that koid and
/// returns the pinned shard directory, and only then the directory enters the
/// exact object lock. The shard gate is therefore never taken beneath an
/// object lock, the router lock is never held while waiting for either longer
/// lock, and no process-table composition reconstructs object lookup locally.
///
/// The machine pointer must name pinned composition state for the life of the
/// adapter. The adapter is normally stored beside the process/task machinery
/// that owns table mutation. It does not serialize table mutation itself; the
/// handle table's writer lock remains the outermost process-table edge.
@safe
public struct ObjectRevocationSpaceLifecycle<Machine: ObjectRevocationSpaceMachine>:
  ObjectRevocationLifecycle
{
  private let router: UnsafePointer<ObjectRevocationRouter>
  private let machine: UnsafeMutablePointer<Machine>

  /// Connect the pinned router and machine. The machine owns the fixed array
  /// of object-space shards and their gates, so the adapter does not need to
  /// know the shard count or storage layout.
  // Invariant: The caller promises both pointers name pinned live state that
  // outlives this adapter and every table mutation using it. The router keeps
  // its own external-serialization contract: this value must either be the one
  // externally locked router shard used by the composition or be serialized by
  // an outer revocation lane for the whole edge. The adapter deliberately does
  // not hide that lock-class boundary inside object locking.
  @_semantics("tarwin.context.any")
  public init(
    router: UnsafePointer<ObjectRevocationRouter>,
    machine: UnsafeMutablePointer<Machine>
  ) {
    unsafe self.router = router
    unsafe self.machine = machine
  }

  @_semantics("tarwin.context.any")
  public mutating func retireObject(_ header: UnsafePointer<ObjectHeader>) {
    unsafe machine.pointee.retireRevocationObject(header)
  }

  /// Register one newly created object in the shard selected by its immutable
  /// koid. Object-kind owners call this after operation and observer storage
  /// is initialized but before the first handle naming the object can be
  /// published. No object lock is taken: the object cannot yet be selected by
  /// an external handle edge, while the shard gate makes duplicate
  /// registration and corruption checks atomic with respect to every other
  /// registration or terminal lookup in that shard.
  ///
  /// Returning nil means the machine has no live shard registration for this
  /// koid and the object owner must fail object creation or fail closed;
  /// `.invalid` means the immutable koid itself is unusable. Success or a
  /// duplicate/corruption refusal is the directory's exact registration
  /// answer.
  // Invariant: `header`, `operations` and `observers` name the same pinned
  // object storage and remain live until `destroyObject` unregisters the
  // object. The caller does not publish a handle until registration succeeds.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func registerObject(
    header: UnsafePointer<ObjectHeader>,
    operations: UnsafePointer<ObjectRightsRevocationSet>,
    observers: UnsafePointer<SignalObserverSet>
  ) -> ObjectRevocationObjectRegistration? {
    let koid = unsafe header.pointee.koid
    guard koid != 0 else { return .invalid }
    guard let space = unsafe machine.pointee.lockRevocationObjectSpace(koid: koid)
    else { return nil }
    defer { unsafe machine.pointee.unlockRevocationObjectSpace(koid: koid) }
    return unsafe space.pointee.register(
      header: header, operations: operations, observers: observers)
  }

  /// Propagate close through the shard selected by the router's exact koid.
  /// The operation and observer forwarding sinks are distinct values even
  /// though both post to the same machine, preserving Swift's exclusive
  /// mutable access rules while keeping the edge synchronous and
  /// allocation-free.
  @_semantics("tarwin.context.any")
  public mutating func handleClosed(process: UInt64, name: UInt64, processExit: Bool) {
    var operationSink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    var observerSink = unsafe ObjectRevocationSpaceObserverSink(machine: machine)
    let result: ObjectRevocationEdgePropagation
    switch unsafe router.pointee.edge(owner: process, handle: name) {
    case .invalid:
      result = .invalid
    case .missing:
      result = .noRoute
    case .found(let objectKoid, _):
      if let space = unsafe machine.pointee.lockRevocationObjectSpace(koid: objectKoid) {
        defer { unsafe machine.pointee.unlockRevocationObjectSpace(koid: objectKoid) }
        result = unsafe space.pointee.closeHandle(
          router: router.pointee,
          owner: process, handle: name,
          lockObject: { header in
            unsafe machine.pointee.lockRevocationObject(header)
          },
          unlockObject: { header in
            unsafe machine.pointee.unlockRevocationObject(header)
          },
          sink: &operationSink,
          observerSink: &observerSink)
      } else {
        result = .objectMissing
      }
    }
    unsafe machine.pointee.revocationClosePropagated(result)
  }

  /// Propagate an atomic replacement downgrade through the shard selected by
  /// the router's exact koid. The exact withdrawn mask was copied by the table
  /// mutation edge; the adapter adds no recovery or reinterpretation of it.
  @_semantics("tarwin.context.any")
  public mutating func handleDowngraded(
    process: UInt64, name: UInt64, replacement: UInt64, revokedRights: UInt64
  ) {
    var operationSink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    var observerSink = unsafe ObjectRevocationSpaceObserverSink(machine: machine)
    let result: ObjectRevocationEdgePropagation
    switch unsafe router.pointee.edge(owner: process, handle: name) {
    case .invalid:
      result = .invalid
    case .missing:
      result = .noRoute
    case .found(let objectKoid, _):
      if let space = unsafe machine.pointee.lockRevocationObjectSpace(koid: objectKoid) {
        defer { unsafe machine.pointee.unlockRevocationObjectSpace(koid: objectKoid) }
        result = unsafe space.pointee.downgradeHandle(
          router: router.pointee,
          owner: process, handle: name,
          replacementHandle: replacement, revokedRights: revokedRights,
          lockObject: { header in
            unsafe machine.pointee.lockRevocationObject(header)
          },
          unlockObject: { header in
            unsafe machine.pointee.unlockRevocationObject(header)
          },
          sink: &operationSink,
          observerSink: &observerSink)
      } else {
        result = .objectMissing
      }
    }
    unsafe machine.pointee.revocationDowngradePropagated(result)
  }

  /// Run the terminal object-destruction edge through the same shard and
  /// exact-object lock order. This is not a handle-table lifecycle callback:
  /// object-kind owners invoke it after winning the final object reference and
  /// making new admissions impossible. The immutable header koid selects the
  /// object-space shard; operations drain and settle routes before observers,
  /// and the exact registration is removed in the same object-lock edge.
  /// Returning nil means the exact header/state triple was not registered.
  // Invariant: The three pointers name the live pinned object header and the
  // operation/observer state registered for it; the object owner keeps them
  // pinned until after this terminal edge returns.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func destroyObject(
    header: UnsafePointer<ObjectHeader>,
    operations: UnsafePointer<ObjectRightsRevocationSet>,
    observers: UnsafePointer<SignalObserverSet>
  ) -> ObjectRightsDestructionEvidence? {
    let koid = unsafe header.pointee.koid
    guard koid != 0,
      let space = unsafe machine.pointee.lockRevocationObjectSpace(koid: koid)
    else { return nil }
    defer { unsafe machine.pointee.unlockRevocationObjectSpace(koid: koid) }
    var operationSink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    return unsafe space.pointee.destroyLocked(
      header: header, operations: operations, observers: observers,
      router: router.pointee,
      lockObject: { header in
        unsafe machine.pointee.lockRevocationObject(header)
      },
      unlockObject: { header in
        unsafe machine.pointee.unlockRevocationObject(header)
      },
      sink: &operationSink,
      postObserverEnd: { end in
        unsafe machine.pointee.postRevocationObserverEnd(end)
      })
  }

  /// Drop one object reference and, exactly when that is the final reference,
  /// run terminal revocation destruction in the same production composition.
  /// This joins the two halves object owners otherwise have to hand-pair: the
  /// atomic final-release winner selection in `ObjectHeader` and the terminal
  /// cancellation/unregistration edge. A nonfinal release performs no shard or
  /// object locking at all; only the unique winner pays destruction cost.
  ///
  /// `.missingRegistration` means final release won but the exact
  /// header/operation/observer registration could not be selected. That is
  /// corruption evidence: the object remains terminally released and cannot
  /// be resurrected, so callers must fail closed rather than retrying the
  /// release or manufacturing a second destruction winner.
  // Invariant: The caller owns exactly one object reference and consumes that
  // ownership by calling this edge. The object itself keeps the same pinning
  // contract as `destroyObject`; storage reclamation still runs later in the
  // object owner's epoch lane.
  @_semantics("tarwin.context.any")
  public mutating func releaseAndDestroyObject(
    header: UnsafePointer<ObjectHeader>,
    operations: UnsafePointer<ObjectRightsRevocationSet>,
    observers: UnsafePointer<SignalObserverSet>
  ) -> ObjectRevocationObjectRelease {
    switch unsafe header.pointee.release() {
    case .stillLive:
      return .stillLive
    case .alreadyReleased:
      return .alreadyReleased
    case .destroy:
      if let evidence = unsafe destroyObject(
        header: header, operations: operations, observers: observers)
      {
        return .destroyed(evidence)
      }
      return .missingRegistration
    }
  }

  /// Transfer withdraws future admissions but never revokes already admitted
  /// work. There is deliberately no router mutation here; the machine hook is
  /// the only effect.
  @_semantics("tarwin.context.any")
  public mutating func handleTransferred(process: UInt64, name: UInt64) {
    unsafe machine.pointee.revocationHandleTransferred(process: process, name: name)
  }

  @_semantics("tarwin.context.any")
  public mutating func lastHandleClosed(koid: UInt64, kind: UInt32) {
    unsafe machine.pointee.revocationLastHandleClosed(koid: koid, kind: kind)
  }
}

/// The router-shard half a production revocation composition supplies in
/// addition to its object-space shards. Exact process/handle evidence must
/// select the same pinned router for admission, ordinary terminal settlement,
/// close, replacement and destruction settlement. Because replacement keeps
/// one logical capability alive while changing generation, shard selection is
/// by process and immutable table index; the exact generation remains part of
/// the route key inside that shard. The lock is a
/// bounded leaf critical section: edge lookup releases it before object-space
/// or object locks are acquired, while settlement or route mutation retakes
/// it only beneath the exact object lock.
public protocol ObjectRevocationShardedSpaceMachine: ObjectRevocationSpaceMachine {
  /// Enter the router shard selected by the exact pair's process and immutable
  /// table index and return its pinned router. Returning nil means the composition is corrupt
  /// or incomplete; no router lock remains held in that case.
  @_semantics("tarwin.context.any")
  mutating func lockRevocationRouter(
    owner: UInt64, handle: UInt64
  ) -> UnsafePointer<ObjectRevocationRouter>?

  @_semantics("tarwin.context.any")
  mutating func unlockRevocationRouter(owner: UInt64, handle: UInt64)
}

/// Production lifecycle adapter for sharded revocation routers and sharded
/// object spaces.
///
/// `ObjectRevocationSpaceLifecycle` is the single-router composition surface.
/// This adapter closes the remaining production locking hole without making
/// object owners reconstruct the edge by hand: the exact router shard is held
/// only for its bounded read-only edge lookup, released before the object
/// space shard and exact object lock are entered, and retaken beneath the
/// object lock solely for route withdrawal, migration or terminal settlement.
/// Object destruction can span many router shards because operations admitted
/// through different process/handle pairs select different shards; each
/// terminal completion therefore settles through the shard selected by its own
/// copied ownership evidence. The cost remains proportional to the operations
/// and observers actually drained, never to object, process or route capacity.
///
/// The machine owns shard lookup and lock implementations. This adapter owns
/// only ordering and exact evidence composition; it allocates nothing and does
/// not reinterpret completion payloads, port tokens or process identities.
@safe
public struct ObjectRevocationShardedSpaceLifecycle<
  Machine: ObjectRevocationShardedSpaceMachine
>: ObjectRevocationLifecycle {
  private let machine: UnsafeMutablePointer<Machine>

  /// Connect the pinned production machine. The machine's shard arrays,
  /// object locks, completion queues and retirement lanes must all outlive
  /// every table mutation or object terminal edge using this adapter.
  // Invariant: The caller promises `machine` names pinned live composition
  // state. Router and object-space shards returned by it are likewise pinned
  // for the life of the kernel object population they describe.
  @_semantics("tarwin.context.any")
  public init(machine: UnsafeMutablePointer<Machine>) {
    unsafe self.machine = machine
  }

  /// Run `body` beneath the router shard for one exact pair's process and
  /// immutable table index. This helper is the whole locking discipline in one
  /// place: the caller never sees an unlocked router and never keeps the shard after return.
  @_semantics("tarwin.context.any")
  private static func withRouter<R>(
    machine: UnsafeMutablePointer<Machine>,
    owner: UInt64, handle: UInt64,
    _ body: (borrowing ObjectRevocationRouter) -> R
  ) -> R? {
    guard let router = unsafe machine.pointee.lockRevocationRouter(
      owner: owner, handle: handle)
    else { return nil }
    defer { unsafe machine.pointee.unlockRevocationRouter(owner: owner, handle: handle) }
    return unsafe body(router.pointee)
  }

  @_semantics("tarwin.context.any")
  private static func edge(
    machine: UnsafeMutablePointer<Machine>, owner: UInt64, handle: UInt64
  ) -> ObjectRevocationEdge? {
    unsafe withRouter(machine: machine, owner: owner, handle: handle) { router in
      router.edge(owner: owner, handle: handle)
    }
  }

  /// Select the registered revocation state of the exact pinned object header
  /// beneath the production object-space and object locks. Admission already
  /// holds an object reference through the handle pin, so the object cannot be
  /// terminal underneath this edge; the directory's after-lock revalidation is
  /// nevertheless retained as fail-closed corruption evidence. The expected
  /// header comparison makes a corrupted koid registration unable to lock or
  /// expose another object's registries even though koids are never reused in
  /// a correct kernel.
  @_semantics("tarwin.context.any")
  private static func withRegisteredObject<R>(
    machine: UnsafeMutablePointer<Machine>,
    header: UnsafePointer<ObjectHeader>,
    _ body: (borrowing ObjectRightsRevocationSet, borrowing SignalObserverSet) -> R
  ) -> R? {
    let koid = unsafe header.pointee.koid
    guard koid != 0,
      let space = unsafe machine.pointee.lockRevocationObjectSpace(koid: koid)
    else { return nil }
    defer { unsafe machine.pointee.unlockRevocationObjectSpace(koid: koid) }
    return unsafe space.pointee.withObject(
      koid: koid,
      expectedHeader: header,
      lockObject: { header in
        unsafe machine.pointee.lockRevocationObject(header)
      },
      unlockObject: { header in
        unsafe machine.pointee.unlockRevocationObject(header)
      }
    ) { operations, observers in
      body(operations, observers)
    }
  }

  /// Settle one terminal route through the shard selected by the completion's
  /// copied ownership evidence. Kernel-owned observers have zero ownership and
  /// deliberately no route. A missing shard or failed exact finish is
  /// corruption evidence; terminal publication is never hidden or retried.
  @_semantics("tarwin.context.any")
  private static func settleRoute(
    machine: UnsafeMutablePointer<Machine>,
    owner: UInt64, handle: UInt64, objectKoid: UInt64
  ) -> Bool {
    guard owner != 0, handle != 0 else { return true }
    guard let result = unsafe withRouter(
      machine: machine, owner: owner, handle: handle,
      { router in
        router.finish(owner: owner, handle: handle, objectKoid: objectKoid)
      })
    else { return false }
    switch result {
    case .active, .removed:
      return true
    case .invalid, .missing, .objectMismatch, .inconsistent:
      return false
    }
  }

  @_semantics("tarwin.context.any")
  public mutating func retireObject(_ header: UnsafePointer<ObjectHeader>) {
    unsafe machine.pointee.retireRevocationObject(header)
  }

  /// Register one newly created object in the object-space shard selected by
  /// its immutable koid. Router shards are not involved until the first
  /// operation or userspace wait is admitted through a handle to the object.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func registerObject(
    header: UnsafePointer<ObjectHeader>,
    operations: UnsafePointer<ObjectRightsRevocationSet>,
    observers: UnsafePointer<SignalObserverSet>
  ) -> ObjectRevocationObjectRegistration? {
    let koid = unsafe header.pointee.koid
    guard koid != 0 else { return .invalid }
    guard let space = unsafe machine.pointee.lockRevocationObjectSpace(koid: koid)
    else { return nil }
    defer { unsafe machine.pointee.unlockRevocationObjectSpace(koid: koid) }
    return unsafe space.pointee.register(
      header: header, operations: operations, observers: observers)
  }

  /// Admit one ordinary asynchronous object operation through the production
  /// object-space and router shards. The handle read view performs the exact
  /// publication, type and rights check first. The object-space shard selected
  /// by the pinned object's immutable koid is then entered, the exact object
  /// lock is acquired through the machine, and only beneath that object lock is
  /// the router shard for the exact pair's process and table index taken for the bounded
  /// route reservation. This is the same nested object-lock/router-shard order
  /// as close propagation, so admission cannot invert router, object-space or object locking.
  ///
  /// The registered object state must match the exact pinned header. Missing
  /// object-space state, a missing router shard or contradictory fixed metadata
  /// produces `.inconsistent` rather than making unrouted work representable.
  /// The same handle generation is revalidated immediately before operation
  /// publication; a close or replacement that won meanwhile rolls the route
  /// back exactly once as `.revokedBeforeAdmission`. The object owner's
  /// nonfailing `publish` callback runs only for `.armed`, after the router
  /// shard has been released but while the exact object lock and handle pin
  /// remain held, so close propagation still cannot pass the publication edge.
  // Invariant: `view` belongs to the admitting process's pinned table and the
  // caller holds its read epoch for the whole call. `retire` is the
  // composition's non-allocating epoch retirement lane. `publish` is
  // synchronous, nonescaping and never reenters this operation registry,
  // object space, router or handle table.
  @_semantics("tarwin.context.any")
  public mutating func beginOperation(
    in view: HandleReadView,
    handleOwner: UInt64,
    handle: UInt64,
    expectedKind: UInt32,
    operation: UInt64,
    key: UInt64,
    argument: UInt64,
    portToken: UInt64,
    requiredRights: UInt64,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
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
      let objectKoid = unsafe header.pointee.koid
      guard objectKoid != 0 else {
        unsafe grant.drop(retire: retire)
        return .invalid
      }
      let selected: ObjectRightsOperationAdmission? = unsafe Self.withRegisteredObject(
        machine: machine, header: header
      ) { operations, _ in
        let armed = unsafe Self.withRouter(
          machine: machine, owner: handleOwner, handle: handle
        ) { router in
          ObjectRevocationAdmissionCoordinator.begin(
            router: router, objectKoid: objectKoid, operations: operations,
            operation: operation, handleOwner: handleOwner, handle: handle,
            key: key, argument: argument, portToken: portToken,
            requiredRights: requiredRights,
            admissionValid: {
              unsafe ObjectHandleAdmission.exactNameStillPublished(
                in: view, name: handle, retire: retire)
            })
        }
        guard let armed else { return ObjectRightsOperationAdmission.inconsistent }
        if case .armed(let ticket) = armed {
          publish(ticket)
        }
        switch armed {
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
      unsafe grant.drop(retire: retire)
      return selected ?? .inconsistent
    }
  }

  /// Admit one synchronous `Object.wait` through the production object-space
  /// and router shards. The generic object-call plane proves exact handle
  /// publication, Wait authority, nonzero mask and kind-specific signal
  /// vocabulary before this adapter takes any shard. It then selects object
  /// state by the immutable koid of the pinned object, enters that exact
  /// object lock, and takes only the router shard selected by the admitting
  /// process/handle pair beneath it for route reservation. The object owner
  /// never hand-pairs those three lock domains.
  ///
  /// An already satisfied wait completes at the object-lock linearization
  /// point and leaves neither an operation slot nor route population. Missing
  /// fixed registration or router state is `.inconsistent` corruption evidence
  /// inside the admitted payload; userspace input and capability failures keep
  /// the generic outer result cases exactly.
  // Invariant: as in `beginOperation`. Sleeping, deadlines and thread wakeup
  // remain owned by the synchronization composition; this edge publishes only
  // rights-aware in-flight operation evidence.
  @_semantics("tarwin.context.any")
  public mutating func waitBlocking(
    in view: HandleReadView,
    handleOwner: UInt64,
    handle: UInt64,
    signals: UInt32,
    operation: UInt64,
    key: UInt64,
    argument: UInt64,
    portToken: UInt64,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ObjectGenericCalls.Wait<ObjectRightsBlockingWaitAdmission> {
    unsafe ObjectGenericCalls.waitBlocking(
      in: view, name: handle, signals: signals, retire: retire
    ) { header in
      let objectKoid = unsafe header.pointee.koid
      guard objectKoid != 0 else { return ObjectRightsBlockingWaitAdmission.invalid }
      let selected: ObjectRightsBlockingWaitAdmission? = unsafe Self.withRegisteredObject(
        machine: machine, header: header
      ) { operations, _ in
        unsafe Self.withRouter(
          machine: machine, owner: handleOwner, handle: handle
        ) { router in
          ObjectRightsLifetime.beginBlockingWait(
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
        } ?? .inconsistent
      }
      return selected ?? .inconsistent
    }
  }

  /// Admit one `Object.waitAsync` observer through the production object-space
  /// and router shards. Generic admission first proves the exact published
  /// handle, Wait authority and the observed kind's signal vocabulary. The
  /// adapter then selects the exact registered observer state from the pinned
  /// object's immutable koid, enters that object's lock, and reserves the
  /// route beneath the router shard selected by the exact pair's process and table index.
  /// Revalidation of the same handle generation occurs immediately before
  /// observer capacity is occupied.
  ///
  /// Terminal one-shot delivery settles its route inside the admission edge;
  /// repeating and edge observers keep their route while armed because close
  /// and replacement must still find them. Missing object-space registration
  /// or router machinery is `.inconsistent` corruption evidence rather than an
  /// unrouted observer. The destination port remains an opaque completion
  /// token resolved and pinned by the IPC composition.
  // Invariant: as in `beginOperation`; port addresses are opaque tokens:
  // stored and handed back, never followed.
  @_semantics("tarwin.context.any")
  public mutating func waitAsync(
    in view: HandleReadView,
    handleOwner: UInt64,
    handle: UInt64,
    signals: UInt32,
    mode: SignalWaitMode,
    port: UnsafeRawPointer?,
    key: UInt64,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    post: (SignalPosting) -> Void
  ) -> ObjectGenericCalls.Wait<ObjectRightsObserverArm> {
    unsafe ObjectGenericCalls.waitAsync(
      in: view, name: handle, signals: signals, retire: retire
    ) { header in
      let objectKoid = unsafe header.pointee.koid
      guard objectKoid != 0 else { return ObjectRightsObserverArm.invalid }
      let selected: ObjectRightsObserverArm? = unsafe Self.withRegisteredObject(
        machine: machine, header: header
      ) { _, observers in
        unsafe Self.withRouter(
          machine: machine, owner: handleOwner, handle: handle
        ) { router in
          unsafe ObjectRightsLifetime.beginOwnedObserver(
            router: router,
            header: unsafe header.pointee,
            observers: observers,
            signals: signals,
            mode: mode,
            port: unsafe port,
            key: key,
            handleOwner: handleOwner,
            handle: handle,
            admissionValid: {
              unsafe ObjectHandleAdmission.exactNameStillPublished(
                in: view, name: handle, retire: retire)
            },
            post: post)
        } ?? .inconsistent
      }
      return selected ?? .inconsistent
    }
  }

  /// Propagate close with the production lock order: router shard for the
  /// read-only edge lookup, no shard while waiting for the object-space gate
  /// or exact object lock, then the same router shard beneath the object lock
  /// for the bounded route withdrawal. Cancellation scans only the operations
  /// and observers admitted through the exact closed capability.
  @_semantics("tarwin.context.any")
  public mutating func handleClosed(process: UInt64, name: UInt64, processExit: Bool) {
    var operationSink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    var observerSink = unsafe ObjectRevocationSpaceObserverSink(machine: machine)
    let result: ObjectRevocationEdgePropagation
    guard process != 0, name != 0 else {
      result = .invalid
      unsafe machine.pointee.revocationClosePropagated(result)
      return
    }
    guard let edge = unsafe Self.edge(machine: machine, owner: process, handle: name) else {
      result = .routerMissing
      unsafe machine.pointee.revocationClosePropagated(result)
      return
    }
    switch edge {
    case .invalid:
      result = .invalid
    case .missing:
      result = .noRoute
    case .found(let objectKoid, _):
      if let space = unsafe machine.pointee.lockRevocationObjectSpace(koid: objectKoid) {
        defer { unsafe machine.pointee.unlockRevocationObjectSpace(koid: objectKoid) }
        let propagated = unsafe space.pointee.withObject(
          koid: objectKoid,
          lockObject: { header in
            unsafe machine.pointee.lockRevocationObject(header)
          },
          unlockObject: { header in
            unsafe machine.pointee.unlockRevocationObject(header)
          },
          { operations, observers in
            unsafe Self.withRouter(machine: machine, owner: process, handle: name) { router in
              ObjectRightsLifetime.closeRoutedHandle(
                router: router, owner: process, handle: name, objectKoid: objectKoid,
                operations: operations, observers: observers,
                sink: &operationSink, observerSink: &observerSink)
            } ?? .routerMissing
          })
        if let propagated {
          result = propagated
        } else {
          result = .objectMissing
        }
      } else {
        result = .objectMissing
      }
    }
    unsafe machine.pointee.revocationClosePropagated(result)
  }

  /// Propagate replacement downgrade with the same shard release/reacquisition
  /// order as close. Cancelled operations settle old-generation routes first;
  /// surviving operations and asynchronous waits migrate to the replacement
  /// while the router mutation runs beneath the exact object lock.
  @_semantics("tarwin.context.any")
  public mutating func handleDowngraded(
    process: UInt64, name: UInt64, replacement: UInt64, revokedRights: UInt64
  ) {
    var operationSink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    var observerSink = unsafe ObjectRevocationSpaceObserverSink(machine: machine)
    let result: ObjectRevocationEdgePropagation
    guard process != 0, name != 0, replacement != 0, replacement != name else {
      result = .invalid
      unsafe machine.pointee.revocationDowngradePropagated(result)
      return
    }
    guard let edge = unsafe Self.edge(machine: machine, owner: process, handle: name) else {
      result = .routerMissing
      unsafe machine.pointee.revocationDowngradePropagated(result)
      return
    }
    switch edge {
    case .invalid:
      result = .invalid
    case .missing:
      result = .noRoute
    case .found(let objectKoid, _):
      if let space = unsafe machine.pointee.lockRevocationObjectSpace(koid: objectKoid) {
        defer { unsafe machine.pointee.unlockRevocationObjectSpace(koid: objectKoid) }
        let propagated = unsafe space.pointee.withObject(
          koid: objectKoid,
          lockObject: { header in
            unsafe machine.pointee.lockRevocationObject(header)
          },
          unlockObject: { header in
            unsafe machine.pointee.unlockRevocationObject(header)
          },
          { operations, observers in
            unsafe Self.withRouter(machine: machine, owner: process, handle: name) { router in
              ObjectRightsLifetime.downgradeRoutedHandle(
                router: router, owner: process, handle: name,
                replacementHandle: replacement, revokedRights: revokedRights,
                objectKoid: objectKoid,
                operations: operations, observers: observers,
                sink: &operationSink, observerSink: &observerSink)
            } ?? .routerMissing
          })
        if let propagated {
          result = propagated
        } else {
          result = .objectMissing
        }
      } else {
        result = .objectMissing
      }
    }
    unsafe machine.pointee.revocationDowngradePropagated(result)
  }

  /// Run terminal object destruction in the exact object-space shard and
  /// object lock. Unlike close, destruction can settle routes in many router
  /// shards: every drained completion carries the process/handle pair it was
  /// admitted through, and that copied evidence selects its shard for one
  /// bounded finish before the operation slot is recycled. Observer ends use
  /// the same rule in arming order. The exact registration is removed in the
  /// same object-lock edge even when accounting reports corruption.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func destroyObject(
    header: UnsafePointer<ObjectHeader>,
    operations operationsPointer: UnsafePointer<ObjectRightsRevocationSet>,
    observers observersPointer: UnsafePointer<SignalObserverSet>
  ) -> ObjectRightsDestructionEvidence? {
    let koid = unsafe header.pointee.koid
    guard koid != 0,
      let space = unsafe machine.pointee.lockRevocationObjectSpace(koid: koid)
    else { return nil }
    defer { unsafe machine.pointee.unlockRevocationObjectSpace(koid: koid) }
    var operationSink = unsafe ObjectRevocationSpaceOperationSink(machine: machine)
    return unsafe space.pointee.withObject(
      koid: koid,
      expectedHeader: header,
      expectedOperations: operationsPointer,
      expectedObservers: observersPointer,
      lockObject: { header in
        unsafe machine.pointee.lockRevocationObject(header)
      },
      unlockObject: { header in
        unsafe machine.pointee.unlockRevocationObject(header)
      }
    ) { operations, observers in
      var routesConsistent = true
      let operationsCancelled = operations.drain { terminal in
        operationSink.postRevocationCompletion(terminal)
        if !(unsafe Self.settleRoute(
          machine: machine, owner: terminal.handleOwner, handle: terminal.handle,
          objectKoid: koid))
        {
          routesConsistent = false
        }
      }
      var observersDrained = 0
      var repeatingCompletionsInFlight = 0
      observers.drain { end in
        observersDrained += 1
        if end.completionInFlight { repeatingCompletionsInFlight += 1 }
        unsafe machine.pointee.postRevocationObserverEnd(end)
        if !(unsafe Self.settleRoute(
          machine: machine, owner: end.handleOwner, handle: end.handle,
          objectKoid: koid))
        {
          routesConsistent = false
        }
      }
      let unregistered = unsafe space.pointee.unregister(
        header: header, operations: operationsPointer, observers: observersPointer)
      if unregistered != .unregistered { routesConsistent = false }
      return ObjectRightsDestructionEvidence(
        operationsCancelled: operationsCancelled,
        observersDrained: observersDrained,
        repeatingCompletionsInFlight: repeatingCompletionsInFlight,
        routesConsistent: routesConsistent)
    }
  }

  /// Complete one ordinary routed operation beneath the caller's exact object
  /// lock. The terminal completion copied by the operation registry supplies
  /// the only process/handle evidence used to select the router shard, so a
  /// production composition need not duplicate ownership metadata in every
  /// object-specific operation record. Terminal evidence is posted before the
  /// exact route finish and slot recycling, preserving the single-operation
  /// exactly-once accounting edge while the router shard is held only beneath
  /// the object lock.
  ///
  /// A stale ticket means close, replacement, destruction, explicit
  /// cancellation or an earlier completion already won; nothing is posted and
  /// no router shard is touched. `.inconsistent` means the completion could
  /// not be hidden and its route settlement failed as corruption evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func completeOperation<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    header: borrowing ObjectHeader,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    let objectKoid = header.koid
    guard objectKoid != 0 else { return .invalid }
    var consistent = true
    let retired = operations.complete(ticket) { terminal in
      sink.postRevocationCompletion(terminal)
      if !(unsafe Self.settleRoute(
        machine: machine, owner: terminal.handleOwner, handle: terminal.handle,
        objectKoid: objectKoid))
      {
        consistent = false
      }
    }
    guard retired else { return .stale }
    return consistent ? .settled : .inconsistent
  }

  /// Explicitly cancel one operation with the same dynamically selected
  /// terminal shard discipline as normal completion.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancelOperation<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    header: borrowing ObjectHeader,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    let objectKoid = header.koid
    guard objectKoid != 0 else { return .invalid }
    var consistent = true
    let retired = operations.cancel(ticket) { terminal in
      sink.postRevocationCompletion(terminal)
      if !(unsafe Self.settleRoute(
        machine: machine, owner: terminal.handleOwner, handle: terminal.handle,
        objectKoid: objectKoid))
      {
        consistent = false
      }
    }
    guard retired else { return .stale }
    return consistent ? .settled : .inconsistent
  }

  /// Retire one blocking wait at its deadline through the shard selected by
  /// the terminal completion's copied ownership evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func timeoutBlockingWait<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    header: borrowing ObjectHeader,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    let objectKoid = header.koid
    guard objectKoid != 0 else { return .invalid }
    var consistent = true
    let retired = operations.timeoutBlockingWait(ticket) { terminal in
      sink.postRevocationCompletion(terminal)
      if !(unsafe Self.settleRoute(
        machine: machine, owner: terminal.handleOwner, handle: terminal.handle,
        objectKoid: objectKoid))
      {
        consistent = false
      }
    }
    guard retired else { return .stale }
    return consistent ? .settled : .inconsistent
  }

  /// Retire one blocking wait because its thread stopped, without treating
  /// that non-cancellation ending as capability revocation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func stopBlockingWait<Sink: ObjectRightsOperationCompletionSink>(
    operations: borrowing ObjectRightsRevocationSet,
    ticket: ObjectRightsOperationTicket,
    header: borrowing ObjectHeader,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    let objectKoid = header.koid
    guard objectKoid != 0 else { return .invalid }
    var consistent = true
    let retired = operations.stopBlockingWait(ticket) { terminal in
      sink.postRevocationCompletion(terminal)
      if !(unsafe Self.settleRoute(
        machine: machine, owner: terminal.handleOwner, handle: terminal.handle,
        objectKoid: objectKoid))
      {
        consistent = false
      }
    }
    guard retired else { return .stale }
    return consistent ? .settled : .inconsistent
  }

  /// Publish a signal update beneath the caller's exact object lock while
  /// settling every terminal route through the shard selected by that
  /// completion's copied ownership evidence. Blocking operations complete in
  /// registration order and observers in arming order, exactly as in the
  /// single-router composition; only the router selection becomes dynamic.
  /// Repeating observer completions remain nonterminal and therefore keep
  /// their routes untouched.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func publishSignals<Sink: ObjectRightsOperationCompletionSink>(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    operations: borrowing ObjectRightsRevocationSet,
    clear: UInt32, set: UInt32,
    sink: inout Sink,
    post: (SignalPosting) -> Void
  ) -> ObjectRightsBlockingPublication {
    let objectKoid = header.koid
    guard objectKoid != 0 else {
      return ObjectRightsBlockingPublication(
        signals: header.signals, blockingWaitsCompleted: 0, routesConsistent: false)
    }
    let word = header.updateSignals(clear: clear, set: set)
    var consistent = true
    var completed = 0
    completed += operations.publishBlockingWaits(word) { terminal in
      sink.postRevocationCompletion(terminal)
      if !(unsafe Self.settleRoute(
        machine: machine, owner: terminal.handleOwner, handle: terminal.handle,
        objectKoid: objectKoid))
      {
        consistent = false
      }
    }
    observers.signalChanged(word) { posting in
      if posting.terminal {
        if !(unsafe Self.settleRoute(
          machine: machine, owner: posting.handleOwner, handle: posting.handle,
          objectKoid: objectKoid))
        {
          consistent = false
        }
      }
      post(posting)
    }
    return ObjectRightsBlockingPublication(
      signals: word, blockingWaitsCompleted: completed,
      routesConsistent: consistent)
  }

  /// Publish one object signal change only to asynchronous observers beneath
  /// the caller's exact object lock. This is the production sharded form of
  /// `ObjectRightsLifetime.publishObserverSignals` for object kinds with no
  /// synchronous waits: terminal one-shot postings settle through the router
  /// shard selected by each posting's copied process/index evidence, while
  /// repeating and edge postings keep their armed routes. No blocking-wait
  /// chain is scanned because the surface does not represent one.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func publishObserverSignals(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    clear: UInt32, set: UInt32,
    post: (SignalPosting) -> Void
  ) -> ObjectRightsSignalPublication {
    let objectKoid = header.koid
    guard objectKoid != 0 else {
      return ObjectRightsSignalPublication(signals: header.signals, routesConsistent: false)
    }
    var consistent = true
    let word = ObjectLifetime.publishSignals(
      header: header, observers: observers, clear: clear, set: set
    ) { posting in
      if posting.terminal {
        if !(unsafe Self.settleRoute(
          machine: machine, owner: posting.handleOwner, handle: posting.handle,
          objectKoid: objectKoid))
        {
          consistent = false
        }
      }
      post(posting)
    }
    return ObjectRightsSignalPublication(signals: word, routesConsistent: consistent)
  }

  /// Acknowledge userspace consumption of one multi-shot wait completion
  /// beneath the caller's exact object lock. This edge deliberately selects no
  /// router shard: the observer remains armed and its exact route remains the
  /// in-flight operation until cancellation, close, replacement withdrawal or
  /// destruction. Repeating observers re-evaluate the live level; edge
  /// observers publish the union accumulated behind the completion just taken.
  /// Keeping the pass-through on the production lifecycle surface prevents an
  /// object owner from bypassing the rights-aware observer composition merely
  /// because acknowledgement has no terminal route settlement.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func observerCompletionTaken(
    header: borrowing ObjectHeader,
    observers: borrowing SignalObserverSet,
    ticket: SignalObserverTicket,
    post: (SignalPosting) -> Void
  ) -> SignalObserverAcknowledge {
    ObjectRightsLifetime.observerCompletionTaken(
      header: header, observers: observers, ticket: ticket, post: post)
  }

  /// Explicitly cancel one asynchronous wait beneath the caller's exact
  /// object lock, posting its end and then selecting the route shard from the
  /// end record's copied ownership evidence. Kernel-owned zero-ownership
  /// waits have no route. A stale ticket touches no shard and posts nothing.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancelObserver(
    observers: borrowing SignalObserverSet,
    ticket: SignalObserverTicket,
    header: borrowing ObjectHeader,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> ObjectRevocationTerminalSettlement {
    let objectKoid = header.koid
    guard objectKoid != 0 else { return .invalid }
    guard let end = observers.cancel(ticket) else { return .stale }
    postObserverEnd(end)
    return (unsafe Self.settleRoute(
      machine: machine, owner: end.handleOwner, handle: end.handle,
      objectKoid: objectKoid)) ? .settled : .inconsistent
  }

  /// Drop one object reference and run terminal destruction only for the
  /// unique final-release winner. This is the sharded production form of the
  /// same exactly-once lifetime edge as `releaseAndDestroyObject` on the
  /// single-router adapter.
  @_semantics("tarwin.context.any")
  public mutating func releaseAndDestroyObject(
    header: UnsafePointer<ObjectHeader>,
    operations: UnsafePointer<ObjectRightsRevocationSet>,
    observers: UnsafePointer<SignalObserverSet>
  ) -> ObjectRevocationObjectRelease {
    switch unsafe header.pointee.release() {
    case .stillLive:
      return .stillLive
    case .alreadyReleased:
      return .alreadyReleased
    case .destroy:
      if let evidence = unsafe destroyObject(
        header: header, operations: operations, observers: observers)
      {
        return .destroyed(evidence)
      }
      return .missingRegistration
    }
  }

  /// Transfer withdraws future admissions but never revokes already admitted
  /// work. No route changes ownership across the move.
  @_semantics("tarwin.context.any")
  public mutating func handleTransferred(process: UInt64, name: UInt64) {
    unsafe machine.pointee.revocationHandleTransferred(process: process, name: name)
  }

  @_semantics("tarwin.context.any")
  public mutating func lastHandleClosed(koid: UInt64, kind: UInt32) {
    unsafe machine.pointee.revocationLastHandleClosed(koid: koid, kind: kind)
  }
}
