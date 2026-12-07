import TarwinObject

/// One operation admitted against an object through an exact process/handle
/// pair. The operation is kernel-owned evidence: user input supplies none of
/// the namespace fields. `requiredRights` is the rights dependency the object
/// owner proved at admission; a later downgrade revokes the operation only
/// when it intersects that dependency.
@safe
public struct ObjectRightsOperation {
  fileprivate var operation: UInt64 = 0
  fileprivate var handleOwner: UInt64 = 0
  fileprivate var handle: UInt64 = 0
  fileprivate var key: UInt64 = 0
  fileprivate var argument: UInt64 = 0
  /// An opaque nonzero token naming the composition's pinned completion
  /// destination. The registry stores and returns it but never interprets it;
  /// a composition that uses a pinned port address stores its integer bits.
  fileprivate var portToken: UInt64 = 0
  fileprivate var requiredRights: UInt64 = 0
  /// Nonzero only for a synchronous `Object.wait` operation. The zero mask is
  /// not a legal wait, so it is also the exact not-a-blocking-wait marker.
  fileprivate var waitMask: UInt32 = 0
  /// The intersection of `waitMask` with the publication that satisfied the
  /// wait. It is copied into terminal evidence before the slot is recycled.
  fileprivate var waitSignals: UInt32 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var armed = false
  fileprivate var next = -1
  fileprivate var previous = -1
  fileprivate var nextInHandle = -1
  fileprivate var previousInHandle = -1
  /// Intrusive chain of only the synchronous-wait subpopulation. Publication
  /// follows this chain so ordinary object operations do not make signal
  /// delivery cost scale with unrelated in-flight work; destruction and close
  /// still use the primary registration and exact-handle chains.
  fileprivate var nextBlockingWait = -1
  fileprivate var previousBlockingWait = -1

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Caller-storage bucket for exact process/handle revocation. Kernel-issued
/// process koids and generationed handles are not user-chosen keys; mixing
/// them here keeps ordinary collisions rare while exact equality checks keep
/// collisions semantically irrelevant.
public struct ObjectRightsOperationHandleBucket {
  fileprivate var first = -1
  fileprivate var last = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct ObjectRightsOperationState {
  fileprivate var head = -1
  fileprivate var tail = -1
  fileprivate var freeHead = -1
  fileprivate var blockingHead = -1
  fileprivate var blockingTail = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct ObjectRightsOperationTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
}

public enum ObjectRightsOperationArm: Equatable {
  /// Zero owner/handle/port token, reserved bits in the rights dependency, or
  /// an internally impossible input.
  case invalid
  /// Every fixed slot or its terminal serial is in use.
  case capacity
  /// The exact name was already closed, replaced or transferred before the
  /// operation's linearization point inside the object operation lock.
  case revokedBeforeAdmission
  case armed(ObjectRightsOperationTicket)
}

/// Admission of a synchronous `Object.wait`. Unlike an asynchronous
/// operation, an already satisfied wait is terminal at its linearization
/// point: it occupies neither a fixed operation slot nor a revocation route.
public enum ObjectRightsBlockingWaitArm: Equatable {
  case invalid
  case capacity
  case revokedBeforeAdmission
  /// The live signal word already intersected the exact wait mask; the value
  /// is that intersection, not a later sample of the word.
  case satisfied(UInt32)
  case armed(ObjectRightsOperationTicket)
}

/// Why an operation reached its terminal outcome. The cases distinguish
/// successful completion and bounded-wait endings from capability or object
/// revocation rather than compressing unlike causes into one boolean.
public enum ObjectRightsOperationEnd: UInt8, Equatable, Hashable, Sendable {
  case completed
  /// A bounded synchronous wait reached its deadline without being satisfied.
  case timeout
  /// The waiting thread was stopped or interrupted before a signal or timeout.
  case threadStopped
  case explicitCancellation
  case handleClosed
  case rightsDowngraded
  case objectDestroyed
}

@safe
public struct ObjectRightsOperationCompletion: Equatable {
  public let operation: UInt64
  public let handleOwner: UInt64
  public let handle: UInt64
  public let key: UInt64
  public let argument: UInt64
  public let portToken: UInt64
  public let requiredRights: UInt64
  /// Nonzero when this completion came from a synchronous object wait. Its
  /// bits are exactly the wait mask admitted by the caller.
  public let waitMask: UInt32
  /// For a satisfied synchronous wait, the publication bits that satisfied
  /// `waitMask`; for every other terminal outcome this is zero.
  public let waitSignals: UInt32
  public let end: ObjectRightsOperationEnd

  /// True only for terminal outcomes that are capability or object revocation.
  /// Timeout and thread interruption are ordinary bounded-wait endings, not
  /// revocation cancellation, even though they retire the in-flight operation.
  public var cancelled: Bool {
    @_semantics("tarwin.context.any") get {
      switch end {
      case .explicitCancellation, .handleClosed, .rightsDowngraded, .objectDestroyed:
        true
      case .completed, .timeout, .threadStopped:
        false
      }
    }
  }
}

/// A synchronous terminal-completion consumer used when one composition edge
/// must pass through several fixed registries. Unlike a function value, the
/// sink can cross nested object and route lookups as mutable composition state
/// without becoming an escaping closure or allocating a closure context.
/// Implementations only enqueue completion evidence; they do not reenter the
/// operation registry or object lock that is publishing to them.
public protocol ObjectRightsOperationCompletionSink {
  @_semantics("tarwin.context.any")
  mutating func postRevocationCompletion(_ completion: ObjectRightsOperationCompletion)
}

/// The propagation rule attached to each handle-table edge. This is the
/// object-rights revocation contract of the package:
///
/// * closing a handle revokes every in-flight operation admitted through that
///   exact process/handle pair, never operations of duplicate handles;
/// * replacement is a downgrade of the same capability in the same process,
///   so only operations whose admission dependency intersects the withdrawn
///   rights are revoked; operations that needed no withdrawn right continue;
/// * transfer withdraws the local name but does not close the object or its
///   already admitted operations — those operations keep the completion port
///   and ownership they were admitted with, while no new operation may use
///   the stale local name;
/// * object destruction revokes the whole per-object population in
///   registration order.
public enum ObjectRevocationPropagation: Equatable, Sendable {
  case exactHandleAll(owner: UInt64, handle: UInt64)
  case exactHandleRights(owner: UInt64, handle: UInt64, rights: UInt64)
  case admissionOnly(owner: UInt64, handle: UInt64)
  case objectWide
}

/// Summary of a mass-cancellation scan whose cancellations also retired
/// exact route entries. `consistent` is false only when route metadata no
/// longer corresponds to the operation registry, which is composition
/// corruption rather than an ordinary revocation race.
public struct ObjectRevocationRouteSettlementReport: Equatable, Sendable {
  public let cancelled: Int
  public let consistent: Bool
}

/// The exact outcome of retiring one operation and settling its route as one
/// terminal edge. `stale` means the generationed ticket no longer named a
/// live operation, so nothing was posted and no route was touched. Every
/// other non-settled outcome is fail-closed corruption evidence rather than a
/// revocation race: terminal publication is exactly once, and a completion
/// that was posted but could not be accounted in its route is reported as
/// `inconsistent` so the composition can stop trusting that fixed metadata.
public enum ObjectRevocationTerminalSettlement: Equatable, Sendable {
  case invalid
  case stale
  case inconsistent
  case settled
}

public enum ObjectRevocationPlanner {
  @_semantics("tarwin.context.any")
  public static func close(owner: UInt64, handle: UInt64) -> ObjectRevocationPropagation {
    .exactHandleAll(owner: owner, handle: handle)
  }

  @_semantics("tarwin.context.any")
  public static func downgrade(
    owner: UInt64, handle: UInt64, revokedRights: UInt64
  ) -> ObjectRevocationPropagation {
    .exactHandleRights(
      owner: owner, handle: handle, rights: revokedRights & TarwinRights.validMask)
  }

  @_semantics("tarwin.context.any")
  public static func transfer(owner: UInt64, handle: UInt64) -> ObjectRevocationPropagation {
    .admissionOnly(owner: owner, handle: handle)
  }

  @_semantics("tarwin.context.any")
  public static var destruction: ObjectRevocationPropagation { .objectWide }
}

/// Fixed, object-owned in-flight operation registry with exact rights
/// revocation. Every public method is called under the same object operation
/// lock that orders object destruction. That lock is deliberately outside
/// this type so the kernel's lock-class order stays owned by the composition.
///
/// Terminal publication is part of the terminal transition: `post` runs
/// before the slot is unlinked and while the object lock is held. Admission
/// revalidation is part of the opposite edge: `begin` calls `admissionValid`
/// under the same lock immediately before publication. If close invalidation
/// happened first, admission is refused; if admission is published first, the
/// close's propagation scan is still ordered behind the same lock and finds
/// the operation. This is the race-free linearization boundary for handle
/// revocation.
public struct ObjectRightsRevocationSet: ~Copyable {
  private let operations: RevocationPinnedSlab<ObjectRightsOperation>
  private let state: RevocationPinnedCell<ObjectRightsOperationState>
  private let handleBuckets: RevocationPinnedSlab<ObjectRightsOperationHandleBucket>

  // Invariant: The caller's promise, taken once (see the type's comment): the
  // storage is pinned, reached only through this value and stays alive for as
  // long as it exists. Each operation and bucket is initialized here, exactly
  // once, inside the caller's storage.
  @_semantics("tarwin.context.any")
  public init?(
    operations: UnsafeMutableBufferPointer<ObjectRightsOperation>,
    state: UnsafeMutablePointer<ObjectRightsOperationState>,
    handleBuckets: UnsafeMutableBufferPointer<ObjectRightsOperationHandleBucket>
  ) {
    guard !operations.isEmpty, !handleBuckets.isEmpty else { return nil }
    let operations = unsafe RevocationPinnedSlab(operations)
    let handleBuckets = unsafe RevocationPinnedSlab(handleBuckets)
    let state = unsafe RevocationPinnedCell(state)
    state.pointee = ObjectRightsOperationState()
    state.pointee.freeHead = 0
    for i in operations.indices {
      operations[i] = ObjectRightsOperation()
      operations[i].next = i + 1 == operations.count ? -1 : i + 1
    }
    for bucket in handleBuckets.indices {
      handleBuckets[bucket] = ObjectRightsOperationHandleBucket()
    }
    self.operations = operations
    self.state = state
    self.handleBuckets = handleBuckets
  }

  @_semantics("tarwin.context.any")
  private func valid(_ ticket: ObjectRightsOperationTicket) -> Bool {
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
    if previous == -1 {
      handleBuckets[bucket].first = slot
    } else {
      operations[previous].nextInHandle = slot
    }
    handleBuckets[bucket].last = slot
  }

  /// Insert one migrated survivor before every admission that already used
  /// the replacement name. Replacement publishes that name before migration
  /// can win the object lock, so every preexisting destination-chain admission
  /// is younger than every survivor. `after` is the previously migrated
  /// survivor, which keeps the survivor half in its original registration
  /// order without a second pass or allocation.
  @_semantics("tarwin.context.any")
  private func insertMigratedHandle(
    _ slot: Int, owner: UInt64, replacement: UInt64, after predecessor: Int
  ) {
    let bucket = handleBucketIndex(owner, replacement)
    let next: Int
    if predecessor == -1 {
      next = handleBuckets[bucket].first
    } else {
      next = operations[predecessor].nextInHandle
    }
    operations[slot].previousInHandle = predecessor
    operations[slot].nextInHandle = next
    if predecessor == -1 {
      handleBuckets[bucket].first = slot
    } else {
      operations[predecessor].nextInHandle = slot
    }
    if next == -1 {
      handleBuckets[bucket].last = slot
    } else {
      operations[next].previousInHandle = slot
    }
  }

  @_semantics("tarwin.context.any")
  private func unlinkHandle(_ slot: Int, owner: UInt64, handle: UInt64) {
    let bucket = handleBucketIndex(owner, handle)
    let previous = operations[slot].previousInHandle
    let next = operations[slot].nextInHandle
    if previous == -1 {
      handleBuckets[bucket].first = next
    } else {
      operations[previous].nextInHandle = next
    }
    if next == -1 {
      handleBuckets[bucket].last = previous
    } else {
      operations[next].previousInHandle = previous
    }
  }

  @_semantics("tarwin.context.any")
  private func appendBlockingWait(_ slot: Int) {
    let tail = state.pointee.blockingTail
    operations[slot].previousBlockingWait = tail
    operations[slot].nextBlockingWait = -1
    if tail == -1 {
      state.pointee.blockingHead = slot
    } else {
      operations[tail].nextBlockingWait = slot
    }
    state.pointee.blockingTail = slot
  }

  @_semantics("tarwin.context.any")
  private func unlinkBlockingWait(_ slot: Int) {
    let previous = operations[slot].previousBlockingWait
    let next = operations[slot].nextBlockingWait
    if previous == -1 {
      state.pointee.blockingHead = next
    } else {
      operations[previous].nextBlockingWait = next
    }
    if next == -1 {
      state.pointee.blockingTail = previous
    } else {
      operations[next].previousBlockingWait = previous
    }
  }

  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) {
    if operations[slot].waitMask != 0 { unlinkBlockingWait(slot) }
    unlinkHandle(slot, owner: operations[slot].handleOwner, handle: operations[slot].handle)
    let previous = operations[slot].previous
    let next = operations[slot].next
    if previous == -1 {
      state.pointee.head = next
    } else {
      operations[previous].next = next
    }
    if next == -1 {
      state.pointee.tail = previous
    } else {
      operations[next].previous = previous
    }
    let serial = operations[slot].serial
    operations[slot] = ObjectRightsOperation()
    operations[slot].serial = serial
    if serial != .max {
      operations[slot].next = state.pointee.freeHead
      state.pointee.freeHead = slot
    } else {
      operations[slot].next = -1
    }
  }

  /// Register an operation. `admissionValid` is the exact-name revalidation
  /// described on the type; it runs inside the object operation lock after
  /// capacity is known and before publication. Returning false produces no
  /// operation and no completion — the calling system call fails as though
  /// the handle had already been revoked at its linearization point.
  @_semantics("tarwin.context.any")
  public func begin(
    operation: UInt64, handleOwner: UInt64, handle: UInt64, key: UInt64,
    argument: UInt64, portToken: UInt64, requiredRights: UInt64,
    admissionValid: () -> Bool
  ) -> ObjectRightsOperationArm {
    guard handleOwner != 0, handle != 0, portToken != 0,
      ObjectRightsAlgebra.wellFormedRights(requiredRights)
    else { return .invalid }
    let slot = state.pointee.freeHead
    guard slot != -1, operations[slot].serial != .max else { return .capacity }
    guard admissionValid() else { return .revokedBeforeAdmission }
    operations[slot].serial += 1
    state.pointee.freeHead = operations[slot].next
    operations[slot].operation = operation
    operations[slot].handleOwner = handleOwner
    operations[slot].handle = handle
    operations[slot].key = key
    operations[slot].argument = argument
    operations[slot].portToken = portToken
    operations[slot].requiredRights = requiredRights
    operations[slot].armed = true
    append(slot)
    appendHandle(slot, owner: handleOwner, handle: handle)
    return .armed(ObjectRightsOperationTicket(slot: slot, serial: operations[slot].serial))
  }

  /// Register one synchronous object wait in the same registration list and
  /// exact-handle index as every other in-flight operation. This is the
  /// object-capability half of `Object.wait`; the scheduler or wait-queue
  /// half remains in the synchronization layer. `operation` is the opaque
  /// nonzero identity the composition uses for that sleeping waiter (normally
  /// its fixed thread/wait token), `key` and `argument` remain
  /// composition-owned metadata, and `portToken` is the nonzero pinned
  /// completion identity used to retire the sleep exactly once.
  ///
  /// `signals` must be a nonzero legal wait mask for `kind`. The live signal
  /// word is evaluated through `currentSignals` inside this object-lock edge,
  /// after exact-name revalidation and immediately before publication. If it
  /// already satisfies the mask the wait is terminal here and no operation is
  /// published; this mirrors userspace's fast return without creating an
  /// instant in which close could cancel a wait that the ABI has already
  /// completed. Blocking waits always depend on Wait, so replacement that
  /// withdraws Wait revokes them through the ordinary exact rights lane.
  @_semantics("tarwin.context.any")
  public func beginBlockingWait(
    kind: UInt32,
    operation: UInt64, handleOwner: UInt64, handle: UInt64, key: UInt64,
    argument: UInt64, portToken: UInt64, signals: UInt32,
    currentSignals: () -> UInt32,
    admissionValid: () -> Bool
  ) -> ObjectRightsBlockingWaitArm {
    guard operation != 0, handleOwner != 0, handle != 0, portToken != 0,
      signals != 0,
      TarwinObjectSignals.waitMaskValid(kind: kind, signals: signals)
    else { return .invalid }
    let slot = state.pointee.freeHead
    guard slot != -1, operations[slot].serial != .max else { return .capacity }
    guard admissionValid() else { return .revokedBeforeAdmission }
    let intersection = currentSignals() & signals
    guard intersection == 0 else { return .satisfied(intersection) }
    operations[slot].serial += 1
    state.pointee.freeHead = operations[slot].next
    operations[slot].operation = operation
    operations[slot].handleOwner = handleOwner
    operations[slot].handle = handle
    operations[slot].key = key
    operations[slot].argument = argument
    operations[slot].portToken = portToken
    operations[slot].requiredRights = TarwinRights.wait
    operations[slot].waitMask = signals
    operations[slot].waitSignals = 0
    operations[slot].armed = true
    append(slot)
    appendHandle(slot, owner: handleOwner, handle: handle)
    appendBlockingWait(slot)
    return .armed(ObjectRightsOperationTicket(slot: slot, serial: operations[slot].serial))
  }

  /// Complete every still-armed synchronous wait whose mask intersects the
  /// newly published signal word, in operation registration order. The scan
  /// is bounded by this object's operation population, never by process or
  /// object populations. Only blocking-wait records participate; ordinary
  /// object operations are untouched. The completion carries the exact
  /// satisfying intersection captured before slot recycling.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func publishBlockingWaits(
    _ word: UInt32,
    post: (ObjectRightsOperationCompletion) -> Void
  ) -> Int {
    var completed = 0
    var slot = state.pointee.blockingHead
    while slot != -1 {
      let next = operations[slot].nextBlockingWait
      let intersection = operations[slot].waitMask & word
      if intersection != 0 {
        operations[slot].waitSignals = intersection
        post(completion(slot, end: .completed))
        unlink(slot)
        completed += 1
      }
      slot = next
    }
    return completed
  }

  /// Signal completion of blocking waits with exact settlement of every
  /// route in the same object-lock edge. Registration-order terminal evidence
  /// is posted first, then that wait's route is retired before slot recycling;
  /// because blocking waits live in the same operation list as every other
  /// operation, close, replacement and destruction keep one exact ordering
  /// domain rather than maintaining a second population with incomparable
  /// order.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func publishBlockingWaitsSettlingRoutes<Sink: ObjectRightsOperationCompletionSink>(
    _ word: UInt32, objectKoid: UInt64, router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationRouteSettlementReport {
    guard objectKoid != 0 else {
      return ObjectRevocationRouteSettlementReport(cancelled: 0, consistent: false)
    }
    var completed = 0
    var consistent = true
    var slot = state.pointee.blockingHead
    while slot != -1 {
      let next = operations[slot].nextBlockingWait
      let intersection = operations[slot].waitMask & word
      if intersection != 0 {
        operations[slot].waitSignals = intersection
        let terminal = completion(slot, end: .completed)
        sink.postRevocationCompletion(terminal)
        switch router.finish(
          owner: terminal.handleOwner, handle: terminal.handle, objectKoid: objectKoid)
        {
        case .active, .removed:
          break
        case .invalid, .missing, .objectMismatch, .inconsistent:
          consistent = false
        }
        unlink(slot)
        completed += 1
      }
      slot = next
    }
    return ObjectRevocationRouteSettlementReport(cancelled: completed, consistent: consistent)
  }

  /// Deadline retirement of a blocking wait with exact route settlement in
  /// the same terminal edge.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func timeoutBlockingWaitSettlingRoute<Sink: ObjectRightsOperationCompletionSink>(
    _ ticket: ObjectRightsOperationTicket,
    objectKoid: UInt64, router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    guard valid(ticket), operations[ticket.slot].waitMask != 0 else { return .stale }
    return finishSettlingRoute(
      ticket, end: .timeout, objectKoid: objectKoid, router: router, sink: &sink)
  }

  /// Thread-stop retirement of a blocking wait with exact route settlement in
  /// the same terminal edge.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func stopBlockingWaitSettlingRoute<Sink: ObjectRightsOperationCompletionSink>(
    _ ticket: ObjectRightsOperationTicket,
    objectKoid: UInt64, router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    guard valid(ticket), operations[ticket.slot].waitMask != 0 else { return .stale }
    return finishSettlingRoute(
      ticket, end: .threadStopped, objectKoid: objectKoid, router: router, sink: &sink)
  }

  /// Retire a bounded synchronous wait because its deadline fired. Deadline
  /// ownership belongs to the synchronization layer; this edge only accounts
  /// and publishes the wait operation exactly once. If a signal publication
  /// or revocation already won the terminal race the generationed ticket is
  /// stale and no duplicate completion is made.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func timeoutBlockingWait(
    _ ticket: ObjectRightsOperationTicket,
    post: (ObjectRightsOperationCompletion) -> Void
  ) -> Bool {
    guard valid(ticket), operations[ticket.slot].waitMask != 0 else { return false }
    return finish(ticket, end: .timeout, post: post)
  }

  /// Retire a synchronous wait because its thread was stopped or interrupted
  /// before either publication or deadline. This terminal edge is distinct
  /// from capability cancellation: the object capability may remain valid.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func stopBlockingWait(
    _ ticket: ObjectRightsOperationTicket,
    post: (ObjectRightsOperationCompletion) -> Void
  ) -> Bool {
    guard valid(ticket), operations[ticket.slot].waitMask != 0 else { return false }
    return finish(ticket, end: .threadStopped, post: post)
  }

  @_semantics("tarwin.context.any")
  private func completion(_ slot: Int, end: ObjectRightsOperationEnd) -> ObjectRightsOperationCompletion {
    ObjectRightsOperationCompletion(
      operation: operations[slot].operation,
      handleOwner: operations[slot].handleOwner,
      handle: operations[slot].handle,
      key: operations[slot].key,
      argument: operations[slot].argument,
      portToken: operations[slot].portToken,
      requiredRights: operations[slot].requiredRights,
      waitMask: operations[slot].waitMask,
      waitSignals: operations[slot].waitSignals,
      end: end)
  }

  /// Publish exactly one terminal outcome under the object lock, then retire
  /// the generationed ticket. A stale ticket can never complete a later use
  /// of the same fixed slot.
  @_semantics("tarwin.context.any")
  @discardableResult
  private func finish(
    _ ticket: ObjectRightsOperationTicket, end: ObjectRightsOperationEnd,
    post: (ObjectRightsOperationCompletion) -> Void
  ) -> Bool {
    guard valid(ticket) else { return false }
    post(completion(ticket.slot, end: end))
    unlink(ticket.slot)
    return true
  }

  /// The object-specific operation reached its terminal state before
  /// cancellation or destruction. Its payload belongs in `argument` or state
  /// reached through the opaque completion token; the registry never reads it.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func complete(
    _ ticket: ObjectRightsOperationTicket,
    post: (ObjectRightsOperationCompletion) -> Void
  ) -> Bool {
    finish(ticket, end: .completed, post: post)
  }

  /// Explicit operation cancellation uses the same exactly-once terminal
  /// transition as every other revocation lane.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func cancel(
    _ ticket: ObjectRightsOperationTicket,
    post: (ObjectRightsOperationCompletion) -> Void
  ) -> Bool {
    finish(ticket, end: .explicitCancellation, post: post)
  }

  /// Publish one terminal outcome and settle the exact route reservation in
  /// the same object-lock critical section. The sink sees the completion
  /// first, then the route count is retired before the operation slot is
  /// unlinked. This ordering is the single-operation counterpart of the mass
  /// downgrade and destruction lanes: a correct composition never has an
  /// instant in which user-visible terminal evidence exists while the route
  /// still charges the operation as in flight.
  @_semantics("tarwin.context.any")
  @discardableResult
  private func finishSettlingRoute<Sink: ObjectRightsOperationCompletionSink>(
    _ ticket: ObjectRightsOperationTicket, end: ObjectRightsOperationEnd,
    objectKoid: UInt64, router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    guard objectKoid != 0 else { return .invalid }
    var consistent = true
    let retired = finish(ticket, end: end) { terminal in
      sink.postRevocationCompletion(terminal)
      switch router.finish(
        owner: terminal.handleOwner, handle: terminal.handle, objectKoid: objectKoid)
      {
      case .active, .removed:
        break
      case .invalid, .missing, .objectMismatch, .inconsistent:
        consistent = false
      }
    }
    guard retired else { return .stale }
    return consistent ? .settled : .inconsistent
  }

  /// Normal operation completion with exact route settlement. The terminal
  /// completion is still object-specific evidence; this registry neither
  /// interprets its payload nor completes a stale ticket a second time.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func completeSettlingRoute<Sink: ObjectRightsOperationCompletionSink>(
    _ ticket: ObjectRightsOperationTicket,
    objectKoid: UInt64, router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    finishSettlingRoute(
      ticket, end: .completed, objectKoid: objectKoid, router: router, sink: &sink)
  }

  /// Explicit cancellation with exact route settlement. It shares the one
  /// generationed terminal transition with normal completion, handle close,
  /// rights downgrade and destruction.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func cancelSettlingRoute<Sink: ObjectRightsOperationCompletionSink>(
    _ ticket: ObjectRightsOperationTicket,
    objectKoid: UInt64, router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationTerminalSettlement {
    finishSettlingRoute(
      ticket, end: .explicitCancellation, objectKoid: objectKoid,
      router: router, sink: &sink)
  }

  /// Cancel every still-in-flight operation admitted through exactly this
  /// process/handle pair. Duplicate handles and the same numeric handle in a
  /// different process are independent capabilities and are not touched.
  /// Cancellation follows registration order among matching operations.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func closeHandle(
    owner: UInt64, handle: UInt64,
    post: (ObjectRightsOperationCompletion) -> Void
  ) -> Int {
    guard owner != 0, handle != 0 else { return 0 }
    var cancelled = 0
    let bucket = handleBucketIndex(owner, handle)
    var slot = handleBuckets[bucket].first
    while slot != -1 {
      let next = operations[slot].nextInHandle
      if operations[slot].handleOwner == owner, operations[slot].handle == handle {
        post(completion(slot, end: .handleClosed))
        unlink(slot)
        cancelled += 1
      }
      slot = next
    }
    return cancelled
  }

  /// The allocation-free sink form of close propagation used by composition
  /// edges that already carry mutable completion state through object lookup.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func closeHandle<Sink: ObjectRightsOperationCompletionSink>(
    owner: UInt64, handle: UInt64, sink: inout Sink
  ) -> Int {
    guard owner != 0, handle != 0 else { return 0 }
    var cancelled = 0
    let bucket = handleBucketIndex(owner, handle)
    var slot = handleBuckets[bucket].first
    while slot != -1 {
      let next = operations[slot].nextInHandle
      if operations[slot].handleOwner == owner, operations[slot].handle == handle {
        sink.postRevocationCompletion(completion(slot, end: .handleClosed))
        unlink(slot)
        cancelled += 1
      }
      slot = next
    }
    return cancelled
  }

  /// Propagate a replacement downgrade. Only operations whose recorded
  /// admission dependency intersects `revokedRights` lose their authority;
  /// unaffected operations continue because replacement is not close and the
  /// replacement capability remains in the same process. Bits outside the
  /// defined rights space are ignored rather than widening the revocation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func downgradeHandle(
    owner: UInt64, handle: UInt64, revokedRights: UInt64,
    post: (ObjectRightsOperationCompletion) -> Void
  ) -> Int {
    guard owner != 0, handle != 0 else { return 0 }
    let revoked = revokedRights & TarwinRights.validMask
    guard revoked != 0 else { return 0 }
    var cancelled = 0
    let bucket = handleBucketIndex(owner, handle)
    var slot = handleBuckets[bucket].first
    while slot != -1 {
      let next = operations[slot].nextInHandle
      if operations[slot].handleOwner == owner, operations[slot].handle == handle,
        operations[slot].requiredRights & revoked != 0
      {
        post(completion(slot, end: .rightsDowngraded))
        unlink(slot)
        cancelled += 1
      }
      slot = next
    }
    return cancelled
  }

  /// Move every surviving operation admitted through a replaced capability
  /// from the invalidated old name to the atomically substituted replacement
  /// name. Downgrade cancellation has already removed operations whose rights
  /// dependency was withdrawn; the operations moved here are exactly those
  /// still authorized. The scan follows only the old exact-handle hash chain,
  /// never the object's unrelated operation population. Collision entries are
  /// skipped by equality. If replacement hashes into the same modulo bucket,
  /// the key is advanced in place rather than relinking the chain currently
  /// being scanned; otherwise the node would be appended behind the scan cursor
  /// and could be visited again forever. Relinking to a different bucket
  /// inserts the survivor population before admissions that already used the
  /// replacement name: those admissions are necessarily younger because the
  /// replacement did not name this object until substitution. The primary
  /// registration list is not touched, and the exact-handle chain preserves
  /// the same replacement cancellation order.
  ///
  /// The completion ownership of an in-flight operation does not become a new
  /// admission: key, argument, port token and admitted rights dependency are
  /// unchanged. Only the revocation identity advances with the capability so
  /// closing the replacement later revokes precisely these survivors.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func migrateHandle(
    owner: UInt64, handle: UInt64, replacement: UInt64
  ) -> Int {
    guard owner != 0, handle != 0, replacement != 0, replacement != handle else { return 0 }
    var migrated = 0
    let bucket = handleBucketIndex(owner, handle)
    let destinationBucket = handleBucketIndex(owner, replacement)
    var insertionPredecessor = -1
    var slot = handleBuckets[bucket].first
    while slot != -1 {
      let next = operations[slot].nextInHandle
      if operations[slot].handleOwner == owner, operations[slot].handle == handle {
        if destinationBucket == bucket {
          // A modulo collision makes the replacement select this same chain.
          // Relinking inside it would append a migrated node behind itself and
          // visit it forever. Updating the key in place preserves both chain
          // integrity and exact registration order.
          operations[slot].handle = replacement
        } else {
          unlinkHandle(slot, owner: owner, handle: handle)
          operations[slot].handle = replacement
          insertMigratedHandle(
            slot, owner: owner, replacement: replacement, after: insertionPredecessor)
          insertionPredecessor = slot
        }
        migrated += 1
      }
      slot = next
    }
    return migrated
  }

  /// Replacement cancellation with exact route settlement in the same object
  /// operation lock. This entry point exists for the edge coordinator: unlike
  /// the general callback form, no completion can escape before its router
  /// accounting edge has been applied exactly once.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func downgradeHandleSettlingRoutes<Sink: ObjectRightsOperationCompletionSink>(
    owner: UInt64, handle: UInt64, revokedRights: UInt64,
    objectKoid: UInt64, router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationRouteSettlementReport {
    guard owner != 0, handle != 0, objectKoid != 0 else {
      return ObjectRevocationRouteSettlementReport(cancelled: 0, consistent: false)
    }
    let revoked = revokedRights & TarwinRights.validMask
    guard revoked != 0 else {
      return ObjectRevocationRouteSettlementReport(cancelled: 0, consistent: true)
    }
    var cancelled = 0
    var consistent = true
    let bucket = handleBucketIndex(owner, handle)
    var slot = handleBuckets[bucket].first
    while slot != -1 {
      let next = operations[slot].nextInHandle
      if operations[slot].handleOwner == owner, operations[slot].handle == handle,
        operations[slot].requiredRights & revoked != 0
      {
        let terminal = completion(slot, end: .rightsDowngraded)
        sink.postRevocationCompletion(terminal)
        switch router.finish(
          owner: terminal.handleOwner, handle: terminal.handle, objectKoid: objectKoid)
        {
        case .active, .removed:
          break
        case .invalid, .missing, .objectMismatch, .inconsistent:
          consistent = false
        }
        unlink(slot)
        cancelled += 1
      }
      slot = next
    }
    return ObjectRevocationRouteSettlementReport(cancelled: cancelled, consistent: consistent)
  }

  /// Object destruction cancellation with exact settlement of every route a
  /// drained operation used. Completions retain registration order; each
  /// terminal publication is followed by its one route mutation before the
  /// operation slot is recycled.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func drainSettlingRoutes<Sink: ObjectRightsOperationCompletionSink>(
    objectKoid: UInt64, router: borrowing ObjectRevocationRouter,
    sink: inout Sink
  ) -> ObjectRevocationRouteSettlementReport {
    guard objectKoid != 0 else {
      return ObjectRevocationRouteSettlementReport(cancelled: 0, consistent: false)
    }
    var cancelled = 0
    var consistent = true
    var slot = state.pointee.head
    while slot != -1 {
      let next = operations[slot].next
      let terminal = completion(slot, end: .objectDestroyed)
      sink.postRevocationCompletion(terminal)
      switch router.finish(
        owner: terminal.handleOwner, handle: terminal.handle, objectKoid: objectKoid)
      {
      case .active, .removed:
        break
      case .invalid, .missing, .objectMismatch, .inconsistent:
        consistent = false
      }
      unlink(slot)
      cancelled += 1
      slot = next
    }
    return ObjectRevocationRouteSettlementReport(cancelled: cancelled, consistent: consistent)
  }

  /// Object destruction cancellation. Operations publish Cancelled in
  /// registration order. The object must already be unreachable for new
  /// admissions; the same object lock makes that ordering exact.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func drain(post: (ObjectRightsOperationCompletion) -> Void) -> Int {
    var cancelled = 0
    var slot = state.pointee.head
    while slot != -1 {
      let next = operations[slot].next
      post(completion(slot, end: .objectDestroyed))
      unlink(slot)
      cancelled += 1
      slot = next
    }
    return cancelled
  }

  /// Diagnostic/test visibility only; this population walk is not a kernel
  /// fast path and is never used by admission, completion or revocation.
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
