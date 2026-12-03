/// One in-flight operation registered against a kernel object. The exact
/// handle namespace owner (the never-reused koid of the process whose table
/// admitted it), handle name, completion key, opaque pinned destination port
/// and operation-specific word are kernel-owned descriptions, never
/// user-supplied authority. As with signal observers, the port pointer is
/// ownership evidence held by the composition; it is never dereferenced or
/// resolved by this object-layer set.
@safe
public struct ObjectOperation {
  fileprivate var operation: UInt64 = 0
  fileprivate var handleOwner: UInt64 = 0
  fileprivate var handle: UInt64 = 0
  fileprivate var key: UInt64 = 0
  fileprivate var argument: UInt64 = 0
  fileprivate var port: UnsafeRawPointer?
  fileprivate var serial: UInt64 = 0
  fileprivate var armed = false
  fileprivate var next = -1
  fileprivate var previous = -1
  fileprivate var nextInHandle = -1
  fileprivate var previousInHandle = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Caller-storage hash bucket for exact handle cancellation. The owner koid is
/// mixed with the handle because equal numeric handle names in different
/// process tables are independent capabilities and must not cancel each other.
/// The chain links are intrusive and cost no allocation.
public struct ObjectOperationHandleBucket {
  fileprivate var first = -1
  fileprivate var last = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct ObjectOperationState {
  fileprivate var head = -1
  fileprivate var tail = -1
  fileprivate var freeHead = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct ObjectOperationTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
}

public enum ObjectOperationArm: Equatable {
  case invalid
  case capacity
  case armed(ObjectOperationTicket)
}

/// The terminal completion ownership record for one operation. `cancelled` is
/// the only distinction the object layer may make: normal completion means the
/// operation reached its object-specific terminal state before destruction or
/// explicit cancellation won the registry transition.
@safe
public struct ObjectOperationCompletion {
  public let operation: UInt64
  public let handleOwner: UInt64
  public let handle: UInt64
  public let key: UInt64
  public let argument: UInt64
  public let port: UnsafeRawPointer
  public let cancelled: Bool
}

/// Fixed, object-owned in-flight operation registry. Every method is called
/// under the same object operation lock that orders object destruction. That
/// lock is never held by this type; keeping locking outside preserves the
/// kernel's lock-class ordering.
///
/// Terminal publication is deliberately part of the state transition: `post`
/// runs before the operation is unlinked, while the object lock is still held,
/// so destruction cannot interleave and turn an already-selected normal
/// completion into Cancelled (or the reverse). The composition reserves
/// completion capacity when the operation is admitted, so `post` is a
/// non-failing enqueue and must not sleep, allocate, release the object or
/// reenter this registry.
public struct ObjectOperationCancellationSet: ~Copyable {
  private let operations: PinnedSlab<ObjectOperation>
  private let state: PinnedCell<ObjectOperationState>
  private let handleBuckets: PinnedSlab<ObjectOperationHandleBucket>

  // Invariant: The caller's promise, taken once (see the type's comment): the
  // storage is pinned, reached only through this value and stays alive for as
  // long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    operations: UnsafeMutableBufferPointer<ObjectOperation>,
    state: UnsafeMutablePointer<ObjectOperationState>,
    handleBuckets: UnsafeMutableBufferPointer<ObjectOperationHandleBucket>
  ) {
    guard !operations.isEmpty, !handleBuckets.isEmpty else { return nil }
    let operations = unsafe PinnedSlab(operations)
    let handleBuckets = unsafe PinnedSlab(handleBuckets)
    let state = unsafe PinnedCell(state)
    state.pointee = ObjectOperationState()
    state.pointee.freeHead = 0
    for i in operations.indices {
      operations[i] = ObjectOperation()
      operations[i].next = i + 1 == operations.count ? -1 : i + 1
    }
    for bucket in handleBuckets.indices { handleBuckets[bucket] = ObjectOperationHandleBucket() }
    self.operations = operations
    self.state = state
    self.handleBuckets = handleBuckets
  }

  @_semantics("tarwin.context.any")
  private func valid(_ ticket: ObjectOperationTicket) -> Bool {
    operations.indices.contains(ticket.slot)
      && operations[ticket.slot].armed
      && operations[ticket.slot].serial == ticket.serial
  }

  @_semantics("tarwin.context.any")
  private func append(_ slot: Int) {
    let tail = state.pointee.tail
    operations[slot].previous = tail
    operations[slot].next = -1
    if tail == -1 {
      state.pointee.head = slot
    } else {
      operations[tail].next = slot
    }
    state.pointee.tail = slot
  }

  @_semantics("tarwin.context.any")
  private func handleBucketIndex(_ owner: UInt64, _ handle: UInt64) -> Int {
    var mixed = (handle ^ (owner &* 0x9E37_79B9_7F4A_7C15)) &* 0x9E37_79B9_7F4A_7C15
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return Int((mixed ^ (mixed >> 31)) % UInt64(handleBuckets.count))
  }

  @_semantics("tarwin.context.any")
  private func appendHandle(_ slot: Int, owner: UInt64, handle: UInt64) {
    let bucket = handleBucketIndex(owner, handle)
    let previous = handleBuckets[bucket].last
    operations[slot].previousInHandle = previous
    operations[slot].nextInHandle = -1
    if previous == -1 { handleBuckets[bucket].first = slot } else { operations[previous].nextInHandle = slot }
    handleBuckets[bucket].last = slot
  }

  @_semantics("tarwin.context.any")
  private func unlinkHandle(_ slot: Int, owner: UInt64, handle: UInt64) {
    let bucket = handleBucketIndex(owner, handle)
    let previous = operations[slot].previousInHandle
    let next = operations[slot].nextInHandle
    if previous == -1 { handleBuckets[bucket].first = next } else { operations[previous].nextInHandle = next }
    if next == -1 { handleBuckets[bucket].last = previous } else { operations[next].previousInHandle = previous }
  }

  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) {
    unlinkHandle(slot, owner: operations[slot].handleOwner, handle: operations[slot].handle)
    let previous = operations[slot].previous
    let next = operations[slot].next
    if previous == -1 { state.pointee.head = next } else { operations[previous].next = next }
    if next == -1 { state.pointee.tail = previous } else { operations[next].previous = previous }
    let serial = operations[slot].serial
    operations[slot] = ObjectOperation()
    operations[slot].serial = serial
    if serial != .max {
      operations[slot].next = state.pointee.freeHead
      state.pointee.freeHead = slot
    } else {
      operations[slot].next = -1
    }
  }

  /// Register an operation in FIFO order. Registration itself is constant-time
  /// and independent of both capacity and the live operation population.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public func begin(
    operation: UInt64, handleOwner: UInt64, handle: UInt64, key: UInt64, argument: UInt64,
    port: UnsafeRawPointer?
  ) -> ObjectOperationArm {
    guard handleOwner != 0, handle != 0, unsafe port != nil else { return .invalid }
    let slot = state.pointee.freeHead
    guard slot != -1, operations[slot].serial != .max else { return .capacity }
    operations[slot].serial += 1
    state.pointee.freeHead = operations[slot].next
    operations[slot].operation = operation
    operations[slot].handleOwner = handleOwner
    operations[slot].handle = handle
    operations[slot].key = key
    operations[slot].argument = argument
    unsafe operations[slot].port = port
    operations[slot].armed = true
    append(slot)
    appendHandle(slot, owner: handleOwner, handle: handle)
    return .armed(ObjectOperationTicket(slot: slot, serial: operations[slot].serial))
  }

  /// Publish exactly one terminal outcome while still under the object lock,
  /// then retire the ticket. A stale ticket can never complete a later use of
  /// the same fixed slot.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  @discardableResult
  private func finish(
    _ ticket: ObjectOperationTicket, cancelled: Bool,
    post: (ObjectOperationCompletion) -> Void
  ) -> Bool {
    guard valid(ticket), let port = unsafe operations[ticket.slot].port else { return false }
    let completion = unsafe ObjectOperationCompletion(
      operation: operations[ticket.slot].operation,
      handleOwner: operations[ticket.slot].handleOwner,
      handle: operations[ticket.slot].handle,
      key: operations[ticket.slot].key,
      argument: operations[ticket.slot].argument,
      port: port,
      cancelled: cancelled)
    post(completion)
    unlink(ticket.slot)
    return true
  }

  /// The operation finished before destruction or cancellation. The object
  /// specific payload belongs in `argument` or in completion state reached
  /// through the pinned port/key pair; this registry must not interpret it.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func complete(
    _ ticket: ObjectOperationTicket, post: (ObjectOperationCompletion) -> Void
  ) -> Bool {
    finish(ticket, cancelled: false, post: post)
  }

  /// Explicit cancellation before destruction uses the same single terminal
  /// transition as destruction. The completion is normatively Cancelled.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func cancel(
    _ ticket: ObjectOperationTicket, post: (ObjectOperationCompletion) -> Void
  ) -> Bool {
    finish(ticket, cancelled: true, post: post)
  }

  /// Cancel every still-in-flight operation admitted through exactly this
  /// process/handle pair. Handle close invalidates before the handle reference
  /// is dropped; invoking this from that close lane preserves LibTessera §3.5's
  /// handle-close cancellation without disturbing operations admitted through
  /// a duplicate handle or through the same numeric handle in another process.
  /// Transfer invalidation is not close and must not use this lane. Cancellation
  /// follows registration order among the matching operations.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public func cancelHandle(
    owner: UInt64, handle: UInt64, post: (ObjectOperationCompletion) -> Void
  ) {
    guard owner != 0, handle != 0 else { return }
    let bucket = handleBucketIndex(owner, handle)
    var slot = handleBuckets[bucket].first
    while slot != -1 {
      let next = operations[slot].nextInHandle
      if operations[slot].handleOwner == owner, operations[slot].handle == handle,
        let port = unsafe operations[slot].port
      {
        unsafe post(ObjectOperationCompletion(
          operation: operations[slot].operation,
          handleOwner: operations[slot].handleOwner,
          handle: operations[slot].handle,
          key: operations[slot].key,
          argument: operations[slot].argument,
          port: port,
          cancelled: true))
        unlink(slot)
      }
      slot = next
    }
  }

  /// Object destruction cancellation. Operations are terminal-published in
  /// registration order, matching the observer ordering discipline of §9.6 and
  /// making shutdown evidence deterministic. The object must already be
  /// unreachable for new registrations.
  // Invariant: A port address is an opaque token here: stored, compared with
  // nil and handed back to the caller's callback, never followed.
  @_semantics("tarwin.context.any")
  public func drain(post: (ObjectOperationCompletion) -> Void) {
    var slot = state.pointee.head
    while slot != -1 {
      let next = operations[slot].next
      if let port = unsafe operations[slot].port {
        unsafe post(ObjectOperationCompletion(
          operation: operations[slot].operation,
          handleOwner: operations[slot].handleOwner,
          handle: operations[slot].handle,
          key: operations[slot].key,
          argument: operations[slot].argument,
          port: port,
          cancelled: true))
        unlink(slot)
      }
      slot = next
    }
  }

  /// Diagnostic/test visibility only; not a kernel fast path.
  @_semantics("tarwin.context.any")
  public func armedCount() -> Int {
    var count = 0
    var slot = state.pointee.head
    while slot != -1 {
      count += 1
      slot = operations[slot].next
    }
    return count
  }
}
