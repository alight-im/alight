import TarwinObject

/// The result of publishing one object's revocation state in an object space.
/// Registration is fixed-capacity metadata publication only; object storage,
/// operation storage, observer storage and the object lock all remain owned by
/// the object-kind composition that created them.
public enum ObjectRevocationObjectRegistration: Equatable, Sendable {
  /// A zero koid, nil state pointer, or a header whose immutable koid does not
  /// match the registration key.
  case invalid
  /// No fixed object-space slot remains.
  case capacity
  /// A live registration already names this koid. Koids are never reused, so
  /// this is composition corruption rather than a benign collision.
  case duplicate
  case registered
}

/// The result of removing one terminal object's registration. Removal copies
/// no object state and never destroys the object; it only makes later edge
/// propagation unable to select state whose terminal drain has already run.
public enum ObjectRevocationObjectUnregistration: Equatable, Sendable {
  case invalid
  case missing
  /// The koid is registered for different state. Koid uniqueness makes this
  /// corruption evidence, so the live registration is left untouched.
  case objectMismatch
  case unregistered
}

/// Fixed metadata selecting the revocation state of one live kernel object.
/// The pointers are opaque ownership evidence: the object space stores them
/// and hands the exact values back while the object's lock is held, but never
/// follows a header pointer except to compare its immutable koid at the
/// registration boundary. The object owner guarantees that all three remain
/// pinned and mapped until destruction has drained operations and observers
/// and `unregister` has run.
@safe
public struct ObjectRevocationObjectRecord {
  fileprivate var koid: UInt64 = 0
  fileprivate var header: UnsafePointer<ObjectHeader>?
  fileprivate var operations: UnsafePointer<ObjectRightsRevocationSet>?
  fileprivate var observers: UnsafePointer<SignalObserverSet>?
  fileprivate var live = false
  fileprivate var nextFree = -1
  fileprivate var nextInKoid = -1
  fileprivate var previousInKoid = -1

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Caller-pinned hash bucket of the object-space koid index. The bucket count
/// is chosen by the composition; lookup cost follows the bucket chain, never
/// the whole object population.
public struct ObjectRevocationObjectBucket {
  fileprivate var first = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Mutable population state of one fixed object space.
public struct ObjectRevocationObjectSpaceState {
  fileprivate var freeHead = -1
  fileprivate var activeObjects = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Fixed-capacity object-space composition for object-rights revocation.
///
/// `ObjectRevocationRouter` answers which object an exact process/handle edge
/// belongs to, while `ObjectRightsLifetime` knows how to propagate that edge
/// once the object's operation and observer registries are in hand. This type
/// is the missing middle of a production kernel object space: a direct koid
/// index from the router's answer to the exact pinned revocation state, with
/// the exact object lock entered before either registry is exposed. A close
/// or downgrade therefore never scans unrelated objects and never requires
/// each object kind to hand-pair router lookup, object lookup, locking and
/// registry access.
///
/// Registration is intentionally ownership-neutral. Event, port, memory,
/// process, device and every other object-kind owner keeps its own object
/// storage and chooses the capacity of its per-object operation and observer
/// sets. At object publication it registers the immutable object koid with
/// typed pointers to those two pinned sets. At the unique terminal destruction
/// edge it calls `destroyLocked` (or `destroy` when the exact object lock is
/// already held); the operations are drained first, observers second, and the
/// registration is removed in that same terminal edge. Userspace replacement
/// and close can never be in progress after final destruction because every
/// installed handle itself holds an object reference until after its table
/// mutation and revocation propagation have completed.
///
/// Locking contract:
///
/// * registration, unregistration and the directory half of `withObject` are
///   externally serialized by the gate of the object-space shard selected by
///   `shardIndex(koid:shardCount:)`; that shard gate is outermost, is already
///   held for the whole close, replacement or destruction propagation edge and
///   is never inverted beneath an object lock;
/// * `lockObject` and `unlockObject` receive the exact registered header and
///   must enter and leave the lock that serializes signal publication,
///   operation mutation, observer mutation and destruction of that object;
/// * the router shard lock is used only as specified by
///   `ObjectRevocationRouter`: released before waiting for the object-space
///   shard or object lock and retaken beneath the object lock only for bounded
///   route mutation;
/// * object storage remains pinned until the object owner's normal read epoch
///   or destruction reclamation rule allows reuse. This type does not implement
///   that epoch because object-kind owners already own object storage lifetime.
///
/// No storage is allocated. The records and index buckets are caller-pinned
/// slabs sized with the kernel's live-object population. Lookup follows one
/// hash bucket chain; propagation then costs the operations and observers of
/// the exact edge, not unrelated objects.
public struct ObjectRevocationObjectSpace: ~Copyable {
  private let objects: RevocationPinnedSlab<ObjectRevocationObjectRecord>
  private let buckets: RevocationPinnedSlab<ObjectRevocationObjectBucket>
  private let state: RevocationPinnedCell<ObjectRevocationObjectSpaceState>

  /// Construct the directory inside caller-pinned storage. Both slabs may be
  /// uninitialized; every element needed by the fixed structure is initialized
  /// here. Empty storage is invalid rather than a silently lossy composition.
  // Invariant: The caller's promise, taken once: the storage is pinned,
  // reached only through this value and stays alive for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafeMutableBufferPointer<ObjectRevocationObjectRecord>,
    buckets: UnsafeMutableBufferPointer<ObjectRevocationObjectBucket>,
    state: UnsafeMutablePointer<ObjectRevocationObjectSpaceState>
  ) {
    guard !objects.isEmpty, !buckets.isEmpty else { return nil }
    let objects = unsafe RevocationPinnedSlab(objects)
    let buckets = unsafe RevocationPinnedSlab(buckets)
    let state = unsafe RevocationPinnedCell(state)
    state.pointee = ObjectRevocationObjectSpaceState()
    state.pointee.freeHead = 0
    for index in objects.indices {
      objects[index] = ObjectRevocationObjectRecord()
      objects[index].nextFree = index + 1 == objects.count ? -1 : index + 1
    }
    for bucket in buckets.indices {
      buckets[bucket] = ObjectRevocationObjectBucket()
    }
    self.objects = objects
    self.buckets = buckets
    self.state = state
  }

  /// Live registered objects. This is exact population evidence, not a scan.
  public var activeObjectCount: Int {
    @_semantics("tarwin.context.any") get { state.pointee.activeObjects }
  }

  public var capacity: Int {
    @_semantics("tarwin.context.any") get { objects.count }
  }

  @_semantics("tarwin.context.any")
  private static func mix(_ koid: UInt64) -> UInt64 {
    var mixed = koid &* 0x9E37_79B9_7F4A_7C15
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }

  @_semantics("tarwin.context.any")
  private func bucketIndex(_ koid: UInt64) -> Int {
    Int(Self.mix(koid) % UInt64(buckets.count))
  }

  /// Deterministic object-space shard selection for compositions that run one
  /// externally serialized directory per shard. A valid positive shard count
  /// always receives an in-range result; zero is returned for invalid zero
  /// storage rather than trapping in the kernel. Every operation for one
  /// object — registration, edge propagation, destruction and unregistration —
  /// must use the shard selected by its immutable koid.
  @_semantics("tarwin.context.any")
  public static func shardIndex(koid: UInt64, shardCount: Int) -> Int {
    guard shardCount > 0 else { return 0 }
    return Int(mix(koid) % UInt64(shardCount))
  }

  @_semantics("tarwin.context.any")
  private func find(_ koid: UInt64) -> Int {
    var slot = buckets[bucketIndex(koid)].first
    while slot != -1 {
      if objects[slot].live, objects[slot].koid == koid { return slot }
      slot = objects[slot].nextInKoid
    }
    return -1
  }

  @_semantics("tarwin.context.any")
  private func insertIntoBucket(_ slot: Int) {
    let bucket = bucketIndex(objects[slot].koid)
    let first = buckets[bucket].first
    objects[slot].previousInKoid = -1
    objects[slot].nextInKoid = first
    if first != -1 { objects[first].previousInKoid = slot }
    buckets[bucket].first = slot
  }

  @_semantics("tarwin.context.any")
  private func unlinkFromBucket(_ slot: Int) {
    let bucket = bucketIndex(objects[slot].koid)
    let previous = objects[slot].previousInKoid
    let next = objects[slot].nextInKoid
    if previous == -1 {
      buckets[bucket].first = next
    } else {
      objects[previous].nextInKoid = next
    }
    if next != -1 { objects[next].previousInKoid = previous }
  }

  /// Publish the revocation state of one object before any handle to it can
  /// be installed. The header is the authority for the key: a caller-supplied
  /// koid that disagrees with it is invalid rather than a parallel identity.
  /// The object owner must have initialized the operation and observer sets
  /// in pinned storage before registration and must not mutate them outside
  /// the exact object lock thereafter.
  // Invariant: The three pointers are only stored here. The caller promises
  // that they name pinned live state and remain valid until `unregister` of
  // this same registration has completed.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func register(
    header: UnsafePointer<ObjectHeader>,
    operations: UnsafePointer<ObjectRightsRevocationSet>,
    observers: UnsafePointer<SignalObserverSet>
  ) -> ObjectRevocationObjectRegistration {
    // Invariant: `header` is pinned and live at registration by the caller's
    // contract; only its immutable kind identity is read here.
    let koid = unsafe header.pointee.koid
    guard koid != 0 else { return .invalid }
    guard find(koid) == -1 else { return .duplicate }
    let slot = state.pointee.freeHead
    guard slot != -1 else { return .capacity }
    state.pointee.freeHead = objects[slot].nextFree
    objects[slot] = ObjectRevocationObjectRecord()
    objects[slot].koid = koid
    unsafe objects[slot].header = header
    unsafe objects[slot].operations = operations
    unsafe objects[slot].observers = observers
    objects[slot].live = true
    insertIntoBucket(slot)
    state.pointee.activeObjects += 1
    return .registered
  }

  /// Remove one exact registration after its terminal drain. The exact header
  /// and both state pointers must match; a mismatch is corruption evidence
  /// and leaves the live registration intact rather than possibly detaching
  /// another object's revocation state.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func unregister(
    header: UnsafePointer<ObjectHeader>,
    operations: UnsafePointer<ObjectRightsRevocationSet>,
    observers: UnsafePointer<SignalObserverSet>
  ) -> ObjectRevocationObjectUnregistration {
    // Invariant: as at registration; immutable identity only.
    let koid = unsafe header.pointee.koid
    guard koid != 0 else { return .invalid }
    let slot = find(koid)
    guard slot != -1 else { return .missing }
    guard unsafe objects[slot].header == header,
      unsafe objects[slot].operations == operations,
      unsafe objects[slot].observers == observers
    else { return .objectMismatch }
    unlinkFromBucket(slot)
    objects[slot] = ObjectRevocationObjectRecord()
    objects[slot].nextFree = state.pointee.freeHead
    state.pointee.freeHead = slot
    state.pointee.activeObjects -= 1
    return .unregistered
  }

  /// Whether `koid` currently selects live revocation state. This is a cheap
  /// exact-index probe for diagnostics and tests; callers must not use it as a
  /// substitute for the lock-and-revalidate edge used by propagation.
  @_semantics("tarwin.context.any")
  public func contains(koid: UInt64) -> Bool {
    koid != 0 && find(koid) != -1
  }

  /// Run `body` under the exact object lock for the live registration of
  /// `koid`. When `expectedHeader` is supplied — as it is by userspace
  /// admission, which already holds the pinned object — the registration must
  /// name that identical header before any lock is taken; a koid record that
  /// disagrees is corruption evidence rather than permission to lock another
  /// object. Terminal destruction also supplies the exact operation and
  /// observer state it believes belongs to the object; exposing or draining
  /// different registered state would be corruption, so the whole triple is
  /// validated before the body can mutate either registry. The registration
  /// is revalidated after the lock is acquired: if a composition allowed
  /// terminal unregistration to race this edge, the state is not exposed
  /// stale. In the correct object lifetime the terminal edge cannot begin
  /// while a handle-edge propagation or admission still holds the object
  /// reference whose table edge it serves.
  // Invariant: The pointers stored at registration remain pinned until the
  // matching unregister edge. `lockObject`/`unlockObject` are the composition's
  // exact-object serialization edge and never reenter this directory.
  @_semantics("tarwin.context.any")
  func withObject<R>(
    koid: UInt64,
    expectedHeader: UnsafePointer<ObjectHeader>? = nil,
    expectedOperations: UnsafePointer<ObjectRightsRevocationSet>? = nil,
    expectedObservers: UnsafePointer<SignalObserverSet>? = nil,
    lockObject: (UnsafePointer<ObjectHeader>) -> Void,
    unlockObject: (UnsafePointer<ObjectHeader>) -> Void,
    _ body: (borrowing ObjectRightsRevocationSet, borrowing SignalObserverSet) -> R
  ) -> R? {
    guard koid != 0 else { return nil }
    let slot = find(koid)
    guard slot != -1, let header = unsafe objects[slot].header else { return nil }
    if let expected = unsafe expectedHeader, unsafe expected != header { return nil }
    if let expected = unsafe expectedOperations,
      unsafe objects[slot].operations != expected
    { return nil }
    if let expected = unsafe expectedObservers,
      unsafe objects[slot].observers != expected
    { return nil }
    unsafe lockObject(header)
    defer { unsafe unlockObject(header) }
    let lockedSlot = find(koid)
    guard lockedSlot == slot,
      unsafe objects[slot].header == header,
      let operations = unsafe objects[slot].operations,
      let observers = unsafe objects[slot].observers
    else { return nil }
    if let expected = unsafe expectedHeader, unsafe expected != header { return nil }
    if let expected = unsafe expectedOperations, unsafe operations != expected { return nil }
    if let expected = unsafe expectedObservers, unsafe observers != expected { return nil }
    // Invariant: The registration was revalidated under the exact object lock;
    // the stored pointers are the pinned live state promised at registration.
    return unsafe body(operations.pointee, observers.pointee)
  }

  /// Propagate close of one exact process/handle pair through the object that
  /// the router selects. This is the production object-space form of
  /// `ObjectRightsLifetime.closeHandle`: route lookup happens before object
  /// lock acquisition, exact object lookup is a koid hash-chain operation, and
  /// cancellation beneath that lock touches only operations and observers
  /// admitted through the closed capability.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func closeHandle<
    Sink: ObjectRightsOperationCompletionSink,
    ObserverSink: ObjectRightsObserverEndSink
  >(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64,
    lockObject: (UnsafePointer<ObjectHeader>) -> Void,
    unlockObject: (UnsafePointer<ObjectHeader>) -> Void,
    sink: inout Sink,
    observerSink: inout ObserverSink
  ) -> ObjectRevocationEdgePropagation {
    ObjectRightsLifetime.closeHandle(
      router: router, owner: owner, handle: handle,
      withObject: { koid, operationSink, observerEndSink, body in
        unsafe withObject(
          koid: koid, lockObject: lockObject, unlockObject: unlockObject
        ) { operations, observers in
          body(operations, observers, &operationSink, &observerEndSink)
        }
      },
      sink: &sink,
      observerSink: &observerSink)
  }

  /// Propagate the selective rights withdrawal of an atomic replacement
  /// through the object that the router selects. Operations and asynchronous
  /// waits whose admission dependency intersects `revokedRights` complete in
  /// exact order; survivors migrate to the replacement name beneath the same
  /// object-lock edge so later close of that narrowed capability revokes
  /// exactly the inherited work.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func downgradeHandle<
    Sink: ObjectRightsOperationCompletionSink,
    ObserverSink: ObjectRightsObserverEndSink
  >(
    router: borrowing ObjectRevocationRouter,
    owner: UInt64, handle: UInt64, replacementHandle: UInt64, revokedRights: UInt64,
    lockObject: (UnsafePointer<ObjectHeader>) -> Void,
    unlockObject: (UnsafePointer<ObjectHeader>) -> Void,
    sink: inout Sink,
    observerSink: inout ObserverSink
  ) -> ObjectRevocationEdgePropagation {
    ObjectRightsLifetime.downgradeHandle(
      router: router, owner: owner, handle: handle,
      replacementHandle: replacementHandle, revokedRights: revokedRights,
      withObject: { koid, operationSink, observerEndSink, body in
        unsafe withObject(
          koid: koid, lockObject: lockObject, unlockObject: unlockObject
        ) { operations, observers in
          body(operations, observers, &operationSink, &observerEndSink)
        }
      },
      sink: &sink,
      observerSink: &observerSink)
  }

  /// Drain and unregister the exact registered object at its unique terminal
  /// destruction edge. The caller must already hold the object's exact lock
  /// and must already have made new admissions impossible by winning the final
  /// object-reference release. Operations settle routes and complete in
  /// registration order, then observers drain in arming order; unregistration
  /// is part of the same terminal metadata edge even when route accounting
  /// reports corruption, because a terminal object must never remain selectable
  /// for later revocation propagation.
  // Invariant: `header` is the pinned object header whose immutable koid was
  // registered with these exact operation and observer state pointers.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func destroy<Sink: ObjectRightsOperationCompletionSink>(
    header: UnsafePointer<ObjectHeader>,
    operations: UnsafePointer<ObjectRightsRevocationSet>,
    observers: UnsafePointer<SignalObserverSet>,
    router: borrowing ObjectRevocationRouter,
    sink: inout Sink,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> ObjectRightsDestructionEvidence? {
    let koid = unsafe header.pointee.koid
    let slot = find(koid)
    guard koid != 0, slot != -1,
      unsafe objects[slot].header == header,
      unsafe objects[slot].operations == operations,
      unsafe objects[slot].observers == observers
    else { return nil }
    // Invariant: The registration was exact and the caller holds the object
    // lock, so these are the pinned live registries of this terminal object.
    var evidence = unsafe ObjectRightsLifetime.destroy(
      header: header.pointee,
      observers: observers.pointee,
      operations: operations.pointee,
      router: router,
      sink: &sink,
      postObserverEnd: postObserverEnd)
    if unsafe unregister(header: header, operations: operations, observers: observers)
      != .unregistered
    {
      evidence = ObjectRightsDestructionEvidence(
        operationsCancelled: evidence.operationsCancelled,
        observersDrained: evidence.observersDrained,
        repeatingCompletionsInFlight: evidence.repeatingCompletionsInFlight,
        routesConsistent: false)
    }
    return evidence
  }

  /// The complete terminal edge for compositions that are not already inside
  /// the object lock when final release is won. The exact object lock is
  /// entered, operation and observer destruction plus unregistration run as
  /// one edge, and the lock is released even when the registration was absent.
  /// Returning nil means the object was not registered for this exact state;
  /// no terminal evidence is invented.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func destroyLocked<Sink: ObjectRightsOperationCompletionSink>(
    header: UnsafePointer<ObjectHeader>,
    operations: UnsafePointer<ObjectRightsRevocationSet>,
    observers: UnsafePointer<SignalObserverSet>,
    router: borrowing ObjectRevocationRouter,
    lockObject: (UnsafePointer<ObjectHeader>) -> Void,
    unlockObject: (UnsafePointer<ObjectHeader>) -> Void,
    sink: inout Sink,
    postObserverEnd: (SignalObserverEnd) -> Void
  ) -> ObjectRightsDestructionEvidence? {
    unsafe lockObject(header)
    defer { unsafe unlockObject(header) }
    return unsafe destroy(
      header: header, operations: operations, observers: observers,
      router: router, sink: &sink, postObserverEnd: postObserverEnd)
  }
}
