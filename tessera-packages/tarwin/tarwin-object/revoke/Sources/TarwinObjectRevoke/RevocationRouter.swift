import TarwinObject

/// One exact process/handle pair with operations in flight. A handle value is
/// unique in its process while it is published, so every operation admitted
/// through the pair belongs to one object; the route records that object once
/// rather than making a close edge scan the kernel's object population.
@safe
public struct ObjectRevocationRoute {
  fileprivate var owner: UInt64 = 0
  fileprivate var handle: UInt64 = 0
  fileprivate var objectKoid: UInt64 = 0
  fileprivate var operations: UInt64 = 0
  fileprivate var next = -1
  fileprivate var previous = -1

  @_semantics("tarwin.context.any")
  public init() {}
}

public struct ObjectRevocationRouteBucket {
  fileprivate var first = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct ObjectRevocationRouterState {
  fileprivate var freeHead = -1
  fileprivate var activeRoutes = 0
  fileprivate var activeOperations: UInt64 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

public enum ObjectRevocationAdmission: Equatable, Sendable {
  /// Zero owner, handle or object koid.
  case invalid
  /// No fixed route slot remains, or the exact pair's operation count is at
  /// the arithmetic ceiling.
  case capacity
  /// The exact pair is already live for another object. Handle-table
  /// uniqueness makes this impossible in a correct composition; the router
  /// fails closed rather than choosing one object.
  case objectMismatch
  case admitted(inserted: Bool, activeOperations: UInt64)
}

public enum ObjectRevocationFinish: Equatable, Sendable {
  case invalid
  case missing
  case objectMismatch
  /// Fixed storage or a caller's completion accounting was corrupted.
  case inconsistent
  case active(activeOperations: UInt64)
  /// The last operation of the exact pair finished and its route was retired.
  case removed
}

public enum ObjectRevocationEdge: Equatable, Sendable {
  case invalid
  case missing
  case found(objectKoid: UInt64, activeOperations: UInt64)
}

public enum ObjectRevocationCloseRoute: Equatable, Sendable {
  case invalid
  case missing
  /// The route was withdrawn atomically with the handle-close edge. The
  /// returned object koid is where the exact-handle cancellation scan runs.
  case withdrawn(objectKoid: UInt64, activeOperations: UInt64)
}

/// The outcome of moving the surviving operations of a replacement capability
/// from its invalidated old name to the atomically substituted new name.
/// `merged` means an admission through the replacement won the object-lock
/// race before migration and already created the destination route; merging is
/// exact because both names are generations of one replacement capability.
/// On success `operations` is exactly the population moved out of the old
/// generation's route, while `activeOperations` is the destination route's
/// post-merge total. Keeping those counts distinct lets the object-owned
/// migration edge compare route accounting with its survivor count exactly;
/// comparing only the aggregate total would falsely report corruption whenever
/// a replacement-name admission had already merged into the destination.
public enum ObjectRevocationReplacementRoute: Equatable, Sendable {
  case invalid
  case missing
  case objectMismatch
  case inconsistent
  case migrated(operations: UInt64, activeOperations: UInt64, merged: Bool)
}

/// Fixed, exact-handle routing from handle-table edges to the one object that
/// owns the matching in-flight operations.
///
/// The router is metadata, not the operation registry. `ObjectRightsRevocationSet`
/// remains the object-owned authority for tickets, completions and selective
/// downgrade. This type answers the propagation question that the edge itself
/// cannot answer from a bare handle: which object's set must be scanned. Close
/// therefore costs the exact-handle hash chain plus the operations actually
/// revoked, never a walk of unrelated objects.
///
/// A correct composition uses this order:
///
/// * before arming an operation, call `begin`; if it refuses, the operation
///   is not admitted, and if the object registry then refuses admission,
///   `abandonAdmission` reverses the reservation exactly once;
/// * when one operation reaches a terminal outcome outside mass revocation,
///   call `finish` once with the completion's process, handle and object;
/// * at close, use `edge` to learn the object, take that object's operation
///   lock, then call `close` and run `closeHandle` on its revocation set;
/// * at replacement, call `edge` and run `downgradeHandle` on that object,
///   calling `finish` once for every completion the downgrade posts;
/// * at destruction, drain the object's set and call `finish` once for every
///   completion it posts.
///
/// Transfer deliberately has no router mutation: operations already admitted
/// keep their original owner/handle evidence and completion destination, while
/// exact-name revalidation prevents new admissions through the moved-away name.
///
/// Methods of one router value are externally serialized. For kernel scale a
/// composition shards routers by `shardIndex`, taking only the selected
/// shard's lock; the same owner/handle always selects the same shard for
/// admission, completion and edge propagation. The shard lock is a bounded
/// leaf critical section: edge propagation uses it only for the read-only
/// `edge` lookup, releases it, and only then waits for the affected object's
/// operation lock. Close withdrawal and completion settlement retake it beneath
/// that object lock, so no edge path waits for an object lock while still
/// holding the shard lock.
public struct ObjectRevocationRouter: ~Copyable {
  private let routes: RevocationPinnedSlab<ObjectRevocationRoute>
  private let buckets: RevocationPinnedSlab<ObjectRevocationRouteBucket>
  private let state: RevocationPinnedCell<ObjectRevocationRouterState>

  // Invariant: The caller's promise, taken once (see the type's comment): the
  // storage is pinned, reached only through this value and stays alive for as
  // long as it exists. Each route and bucket is initialized here, exactly
  // once, inside the caller's storage.
  @_semantics("tarwin.context.any")
  public init?(
    routes: UnsafeMutableBufferPointer<ObjectRevocationRoute>,
    buckets: UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>,
    state: UnsafeMutablePointer<ObjectRevocationRouterState>
  ) {
    guard !routes.isEmpty, !buckets.isEmpty else { return nil }
    let routes = unsafe RevocationPinnedSlab(routes)
    let buckets = unsafe RevocationPinnedSlab(buckets)
    let state = unsafe RevocationPinnedCell(state)
    state.pointee = ObjectRevocationRouterState()
    state.pointee.freeHead = 0
    for i in routes.indices {
      routes[i] = ObjectRevocationRoute()
      routes[i].next = i + 1 == routes.count ? -1 : i + 1
    }
    for bucket in buckets.indices {
      buckets[bucket] = ObjectRevocationRouteBucket()
    }
    self.routes = routes
    self.buckets = buckets
    self.state = state
  }

  @_semantics("tarwin.context.any")
  private static func mix(_ owner: UInt64, _ handle: UInt64) -> UInt64 {
    var mixed = (handle ^ (owner &* 0x9E37_79B9_7F4A_7C15)) &* 0x9E37_79B9_7F4A_7C15
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }

  /// Deterministic shard selection for a composition that runs one externally
  /// locked router per shard. Sharding uses the process and the immutable
  /// handle-table index but deliberately excludes the generation: replacement
  /// is one logical capability whose surviving operations migrate atomically
  /// from old to new generation, so both generations must remain in the same
  /// shard critical section. Generation still participates in exact bucket
  /// lookup inside the shard; excluding it here cannot conflate generations.
  /// The result is in `0..<shardCount` for a positive count; zero is returned
  /// for invalid zero storage rather than trapping in the kernel.
  @_semantics("tarwin.context.any")
  public static func shardIndex(owner: UInt64, handle: UInt64, shardCount: Int) -> Int {
    guard shardCount > 0 else { return 0 }
    return Int(mix(owner, handle & HandleLayout.indexMask) % UInt64(shardCount))
  }

  @_semantics("tarwin.context.any")
  private func bucketIndex(_ owner: UInt64, _ handle: UInt64) -> Int {
    Int(Self.mix(owner, handle) % UInt64(buckets.count))
  }

  @_semantics("tarwin.context.any")
  private func find(_ owner: UInt64, _ handle: UInt64) -> Int {
    var slot = buckets[bucketIndex(owner, handle)].first
    while slot != -1 {
      if routes[slot].owner == owner, routes[slot].handle == handle { return slot }
      slot = routes[slot].next
    }
    return -1
  }

  @_semantics("tarwin.context.any")
  private func insertIntoBucket(_ slot: Int) {
    let bucket = bucketIndex(routes[slot].owner, routes[slot].handle)
    let oldFirst = buckets[bucket].first
    routes[slot].previous = -1
    routes[slot].next = oldFirst
    if oldFirst != -1 {
      routes[oldFirst].previous = slot
    }
    buckets[bucket].first = slot
  }

  /// Unlink a live route from the bucket its current owner/handle selects.
  /// This helper deliberately does not alter population accounting: normal
  /// removal, replacement migration and replacement merging account differently.
  @_semantics("tarwin.context.any")
  private func unlinkFromBucket(_ slot: Int) {
    let bucket = bucketIndex(routes[slot].owner, routes[slot].handle)
    let previous = routes[slot].previous
    let next = routes[slot].next
    if previous == -1 {
      buckets[bucket].first = next
    } else {
      routes[previous].next = next
    }
    if next != -1 {
      routes[next].previous = previous
    }
  }

  @_semantics("tarwin.context.any")
  private func remove(_ slot: Int) {
    unlinkFromBucket(slot)
    state.pointee.activeRoutes -= 1
    state.pointee.activeOperations -= routes[slot].operations
    routes[slot] = ObjectRevocationRoute()
    routes[slot].next = state.pointee.freeHead
    state.pointee.freeHead = slot
  }

  /// Record one newly admitted operation. The caller performs this before
  /// publication in the object registry; a refusal is an admission failure,
  /// never a reason to admit an unroutable operation.
  @_semantics("tarwin.context.any")
  public func begin(owner: UInt64, handle: UInt64, objectKoid: UInt64) -> ObjectRevocationAdmission {
    guard owner != 0, handle != 0, objectKoid != 0 else { return .invalid }
    let existing = find(owner, handle)
    if existing != -1 {
      guard routes[existing].objectKoid == objectKoid else { return .objectMismatch }
      guard routes[existing].operations != .max,
        state.pointee.activeOperations != .max
      else { return .capacity }
      routes[existing].operations += 1
      state.pointee.activeOperations += 1
      return .admitted(inserted: false, activeOperations: routes[existing].operations)
    }
    let slot = state.pointee.freeHead
    guard slot != -1, state.pointee.activeOperations != .max else { return .capacity }
    state.pointee.freeHead = routes[slot].next
    routes[slot] = ObjectRevocationRoute()
    routes[slot].owner = owner
    routes[slot].handle = handle
    routes[slot].objectKoid = objectKoid
    routes[slot].operations = 1
    insertIntoBucket(slot)
    state.pointee.activeRoutes += 1
    state.pointee.activeOperations += 1
    return .admitted(inserted: true, activeOperations: 1)
  }

  /// Withdraw a reservation made by `begin` when the object registry then
  /// refuses admission. The operation was never published, so this is not a
  /// completion; it exactly reverses the reservation's count.
  @_semantics("tarwin.context.any")
  public func abandonAdmission(owner: UInt64, handle: UInt64, objectKoid: UInt64) -> ObjectRevocationFinish {
    finish(owner: owner, handle: handle, objectKoid: objectKoid)
  }

  /// Retire one operation that reached a terminal outcome outside close
  /// propagation. Downgrade and destruction completions also use this method
  /// once per posted completion so the route population remains exact.
  @_semantics("tarwin.context.any")
  public func finish(owner: UInt64, handle: UInt64, objectKoid: UInt64) -> ObjectRevocationFinish {
    guard owner != 0, handle != 0, objectKoid != 0 else { return .invalid }
    let slot = find(owner, handle)
    guard slot != -1 else { return .missing }
    guard routes[slot].objectKoid == objectKoid else { return .objectMismatch }
    guard routes[slot].operations != 0, state.pointee.activeOperations != 0 else {
      return .inconsistent
    }
    if routes[slot].operations == 1 {
      remove(slot)
      return .removed
    }
    routes[slot].operations -= 1
    state.pointee.activeOperations -= 1
    return .active(activeOperations: routes[slot].operations)
  }

  /// Look up the object that owns operations admitted through this exact
  /// pair. Replacement uses this read-only edge; it does not withdraw future
  /// completions because unaffected operations continue.
  @_semantics("tarwin.context.any")
  public func edge(owner: UInt64, handle: UInt64) -> ObjectRevocationEdge {
    guard owner != 0, handle != 0 else { return .invalid }
    let slot = find(owner, handle)
    guard slot != -1 else { return .missing }
    return .found(
      objectKoid: routes[slot].objectKoid,
      activeOperations: routes[slot].operations)
  }

  /// Move every surviving operation route of a replacement capability from
  /// the invalidated old handle name to the atomically substituted replacement
  /// name. Selective downgrade settles cancelled operations before this edge;
  /// what remains is exactly the population whose admitted authority survived
  /// the narrowing. The move is metadata-only and preserves the total active
  /// operation count.
  ///
  /// Replacement publishes the new handle before the object lock can migrate
  /// these survivors, so a concurrent admission through the replacement may
  /// already have created its destination route. Both names are generations
  /// of the same logical capability and, inside one object, necessarily name
  /// the same object; in that race the routes merge rather than failing or
  /// losing either population. A successful result reports the moved source
  /// population separately from the destination's post-merge total, because
  /// only the former is expected to equal the object registry's survivor
  /// migration count. A destination route for another object is composition
  /// corruption and nothing is mutated.
  @_semantics("tarwin.context.any")
  public func replace(
    owner: UInt64, handle: UInt64, replacement: UInt64, objectKoid: UInt64
  ) -> ObjectRevocationReplacementRoute {
    guard owner != 0, handle != 0, replacement != 0, objectKoid != 0,
      replacement != handle
    else { return .invalid }
    let source = find(owner, handle)
    guard source != -1 else { return .missing }
    guard routes[source].objectKoid == objectKoid else { return .objectMismatch }
    let moved = routes[source].operations
    let destination = find(owner, replacement)
    if destination != -1 {
      guard routes[destination].objectKoid == objectKoid else { return .objectMismatch }
      guard moved <= UInt64.max - routes[destination].operations else { return .inconsistent }
      unlinkFromBucket(source)
      routes[destination].operations += moved
      // The route population drops by one while the operation population is
      // unchanged: every operation represented by the source now belongs to
      // the destination route.
      state.pointee.activeRoutes -= 1
      routes[source] = ObjectRevocationRoute()
      routes[source].next = state.pointee.freeHead
      state.pointee.freeHead = source
      return .migrated(
        operations: moved, activeOperations: routes[destination].operations,
        merged: true)
    }
    unlinkFromBucket(source)
    routes[source].handle = replacement
    insertIntoBucket(source)
    return .migrated(operations: moved, activeOperations: moved, merged: false)
  }

  /// Withdraw routing for a close while the affected object's operation lock
  /// is held. The edge uses `edge` before waiting for that lock; once the lock
  /// is held no completion or admission can change the route underneath the
  /// propagation scan. Withdrawing here, rather than at the unlocked table
  /// edge, keeps normal-completion settlement and close accounting exact.
  @_semantics("tarwin.context.any")
  public func close(owner: UInt64, handle: UInt64) -> ObjectRevocationCloseRoute {
    guard owner != 0, handle != 0 else { return .invalid }
    let slot = find(owner, handle)
    guard slot != -1 else { return .missing }
    let objectKoid = routes[slot].objectKoid
    let operations = routes[slot].operations
    remove(slot)
    return .withdrawn(objectKoid: objectKoid, activeOperations: operations)
  }

  public var activeRouteCount: Int {
    @_semantics("tarwin.context.any") get { state.pointee.activeRoutes }
  }

  public var activeOperationCount: UInt64 {
    @_semantics("tarwin.context.any") get { state.pointee.activeOperations }
  }
}
