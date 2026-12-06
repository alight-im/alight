/// Lock-order-validating forms of kcore's synchronization primitives.
///
/// Tarwin §15.1 requires a debug image to record the order in which lock
/// classes are taken and to panic when a proposed acquisition closes a cycle.
/// The fixed graph itself is `KernelLockOrderDomain`; these types are the
/// primitive-side join the graph cannot provide alone. A validating lock has
/// a nonzero class identity and every acquisition path passes through the
/// domain before the primitive can wait. Release is removed from the execution
/// context only after the primitive's real ownership release, so an ordering
/// failure cannot make the protected critical section disappear before the
/// atomic ownership edge exists.
///
/// The wrappers deliberately do not hide execution-context ownership or domain
/// serialization. `KernelLockOrderContext` belongs to one execution context
/// (normally one scheduler thread, plus separate nested interrupt contexts),
/// while one `KernelLockOrderDomain` is shared machine state and calls into it
/// must be serialized by the debug composition exactly as documented on the
/// domain. In particular the composition may use a debug-only any-context gate
/// around a batch of validator operations, but must solve interrupt nesting and
/// migration for that gate. kcore does not invent an architecture-dependent
/// serialization policy inside the evidence being measured.
///
/// Blocking acquisitions validate before waiting. That is the point at which a
/// deadlock cycle is still preventable: once the thread is asleep behind the
/// primitive, discovering the cycle is too late. Nonblocking `try` acquisitions
/// cannot create a wait edge while they fail, so they validate only after a
/// successful acquire; if validation panics the wrapper first releases the
/// primitive it just acquired. A sleeping primitive that returns false after a
/// validated blocking acquisition is backed out of the held-context set; the
/// already observed graph edge is deliberately retained as conservative debug
/// evidence because the thread did commit to the acquisition order before the
/// refusal.
@_semantics("tarwin.context.any")
private func kernelLockOrderReject(_ failure: KernelLockOrderFailure) -> Never {
  switch failure {
  case .invalidClass:
    preconditionFailure("kernel lock-order validation rejected class zero")
  case .foreignContext:
    preconditionFailure("kernel lock-order validation reached a foreign context")
  case .selfNesting:
    preconditionFailure("kernel lock-order validation rejected recursive locking")
  case .cycle:
    preconditionFailure("kernel lock-order validation detected a lock-order cycle")
  case .contextFull:
    preconditionFailure("kernel lock-order validation exhausted the held-lock context")
  case .classTableFull:
    preconditionFailure("kernel lock-order validation exhausted the lock-class table")
  case .notHeld:
    preconditionFailure("kernel lock-order validation released a lock not held")
  }
}

@_semantics("tarwin.context.any")
private func kernelLockOrderValidate(
  _ failure: KernelLockOrderFailure?
) {
  if let failure { kernelLockOrderReject(failure) }
}

/// Serialization boundary for lock-order graph mutation.
///
/// `KernelLockOrderDomain` is shared mutable state. A composition implementing
/// this protocol runs each fixed-size graph transition inside its debug-only
/// serialization discipline and returns exactly the domain result. The lock
/// primitives below call this boundary for the short graph operation only;
/// they never hold it while spinning or sleeping for the validated lock. That
/// split is essential: serializing the whole acquisition would make the
/// validator's private gate an unrecorded outer lock and would manufacture
/// deadlocks that the primitive ordering itself does not have.
///
/// Implementations that use a spin gate obtain their processor-relaxation
/// operation from the architecture object rather than from a stored closure,
/// so the boundary remains callable in any context under the kernel profile.
public protocol KernelLockOrderSerialization: ~Copyable {
  @_semantics("tarwin.context.any")
  borrowing func lockOrderAcquire(
    domain: inout KernelLockOrderDomain,
    classID: UInt64,
    context: inout KernelLockOrderContext
  ) -> KernelLockOrderFailure?

  @_semantics("tarwin.context.any")
  borrowing func lockOrderRelease(
    domain: inout KernelLockOrderDomain,
    classID: UInt64,
    context: inout KernelLockOrderContext
  ) -> KernelLockOrderFailure?
}

/// Direct validation for an already serialized lane. This is appropriate for
/// a uniprocessor boot phase, a serialized host test, or a composition that
/// has externally proven the domain cannot be entered concurrently. It is not
/// a multiprocessor validator by itself.
public struct KernelLockOrderDirectSerialization: KernelLockOrderSerialization, Sendable {
  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public borrowing func lockOrderAcquire(
    domain: inout KernelLockOrderDomain,
    classID: UInt64,
    context: inout KernelLockOrderContext
  ) -> KernelLockOrderFailure? {
    domain.acquire(classID, context: &context)
  }

  @_semantics("tarwin.context.any")
  public borrowing func lockOrderRelease(
    domain: inout KernelLockOrderDomain,
    classID: UInt64,
    context: inout KernelLockOrderContext
  ) -> KernelLockOrderFailure? {
    domain.release(classID, context: &context)
  }
}

/// Multiprocessor validation serialization over an interrupt-masking FIFO
/// ticket gate. The gate is held only for the fixed-size graph transition.
/// Masking interrupts before acquiring it prevents an interrupting validator
/// operation on the same CPU from spinning behind its interrupted victim;
/// nested masking tokens preserve whatever outer interrupt state the kernel
/// already had. This type is itself debug composition machinery and is never
/// assigned a validated lock class.
public struct KernelLockOrderInterruptSerialization<Mask: KernelInterruptMask>: KernelLockOrderSerialization, ~Copyable {
  private let mask: Mask
  private let gate: InterruptMaskingTicketSpinLock<Mask>

  @_semantics("tarwin.context.any")
  public init(mask: Mask) {
    self.mask = mask
    self.gate = InterruptMaskingTicketSpinLock(mask: mask)
  }

  @_semantics("tarwin.context.any")
  public borrowing func lockOrderAcquire(
    domain: inout KernelLockOrderDomain,
    classID: UInt64,
    context: inout KernelLockOrderContext
  ) -> KernelLockOrderFailure? {
    let token = gate.lock(pause: { mask.pauseWhileInterruptsMasked() })
    defer { gate.unlock(token) }
    return domain.acquire(classID, context: &context)
  }

  @_semantics("tarwin.context.any")
  public borrowing func lockOrderRelease(
    domain: inout KernelLockOrderDomain,
    classID: UInt64,
    context: inout KernelLockOrderContext
  ) -> KernelLockOrderFailure? {
    let token = gate.lock(pause: { mask.pauseWhileInterruptsMasked() })
    defer { gate.unlock(token) }
    return domain.release(classID, context: &context)
  }
}

/// A lock-classed, order-validated test-and-set spin lock. This is the debug
/// form of `RawSpinLock`; it preserves the same ownership and any-context
/// semantics while adding the §15.1 witness recording requirement.
public struct KernelOrderValidatedRawSpinLock: ~Copyable, Sendable {
  private let primitive = RawSpinLock()
  /// The nonzero lock-class identity interned in the order domain.
  public let lockClass: UInt64

  /// Create a validated lock. Class zero is invalid because it is the empty
  /// slot value of fixed validation storage, not a meaningful class.
  @_semantics("tarwin.context.any")
  public init(lockClass: UInt64) {
    precondition(lockClass != 0, "lock-order class zero is invalid")
    self.lockClass = lockClass
  }

  /// Try to acquire. A failed try neither waits nor records a held class. A
  /// successful try records the observed order before returning ownership.
  @_semantics("tarwin.context.any")
  public borrowing func tryLock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    guard primitive.tryLock() else { return false }
    if let failure = orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext) {
      primitive.unlock()
      kernelLockOrderReject(failure)
    }
    return true
  }

  /// Validate the proposed order and then acquire. Validation happens before
  /// spinning because the spin itself is the wait that can dead-lock.
  @_semantics("tarwin.context.any")
  public borrowing func lock<Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    kernelLockOrderValidate(orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext))
    primitive.lock(pause: pause)
  }

  /// Release atomic ownership first, then remove the class from the execution
  /// context. The order graph remains monotone evidence for the boot.
  @_semantics("tarwin.context.any")
  public borrowing func unlock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    primitive.unlock()
    kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
  }

  @_semantics("tarwin.context.any")
  public borrowing func withCritical<R: ~Copyable, Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext,
    _ body: () -> R
  ) -> R {
    lock(pause: pause, orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext)
    defer { unlock(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) }
    return body()
  }
}

/// A lock-classed, order-validated FIFO ticket spin lock. It is the debug
/// form of `TicketSpinLock` and preserves exact FIFO admission.
public struct KernelOrderValidatedTicketSpinLock: ~Copyable, Sendable {
  private let primitive = TicketSpinLock()
  /// The nonzero lock-class identity interned in the order domain.
  public let lockClass: UInt64

  @_semantics("tarwin.context.any")
  public init(lockClass: UInt64) {
    precondition(lockClass != 0, "lock-order class zero is invalid")
    self.lockClass = lockClass
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryLock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    guard primitive.tryLock() else { return false }
    if let failure = orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext) {
      primitive.unlock()
      kernelLockOrderReject(failure)
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func lock<Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    kernelLockOrderValidate(orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext))
    primitive.lock(pause: pause)
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    primitive.unlock()
    kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
  }

  @_semantics("tarwin.context.any")
  public borrowing func withCritical<R: ~Copyable, Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext,
    _ body: () -> R
  ) -> R {
    lock(pause: pause, orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext)
    defer { unlock(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) }
    return body()
  }
}

/// Order-validated interrupt-masking test-and-set spin lock. Validation is
/// part of the lock acquisition, while the architecture's interrupt token is
/// still owned exactly by the caller as in the unvalidated primitive.
public struct KernelOrderValidatedInterruptMaskingSpinLock<Mask: KernelInterruptMask>: ~Copyable {
  private let primitive: InterruptMaskingSpinLock<Mask>
  /// The nonzero lock-class identity interned in the order domain.
  public let lockClass: UInt64

  @_semantics("tarwin.context.any")
  public init(mask: Mask, lockClass: UInt64) {
    precondition(lockClass != 0, "lock-order class zero is invalid")
    self.primitive = InterruptMaskingSpinLock(mask: mask)
    self.lockClass = lockClass
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryLock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Mask.Token? {
    guard let token = primitive.tryLock() else { return nil }
    if let failure = orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext) {
      primitive.unlock(token)
      kernelLockOrderReject(failure)
    }
    return token
  }

  /// Validate before the lock can spin. Interrupt masking remains inside the
  /// primitive, after validation and before the first acquisition atomic.
  @_semantics("tarwin.context.any")
  public borrowing func lock<Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Mask.Token {
    kernelLockOrderValidate(orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext))
    return primitive.lock(pause: pause)
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock<Order: KernelLockOrderSerialization>(
    _ token: Mask.Token,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    primitive.unlock(token)
    kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
  }

  @_semantics("tarwin.context.any")
  public borrowing func withCritical<R: ~Copyable, Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext,
    _ body: () -> R
  ) -> R {
    let token = lock(pause: pause, orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext)
    defer { unlock(token, orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) }
    return body()
  }
}

/// Order-validated interrupt-masking FIFO ticket spin lock. This variant is
/// appropriate where fairness matters as well as interrupt exclusion.
public struct KernelOrderValidatedInterruptMaskingTicketSpinLock<Mask: KernelInterruptMask>: ~Copyable {
  private let primitive: InterruptMaskingTicketSpinLock<Mask>
  /// The nonzero lock-class identity interned in the order domain.
  public let lockClass: UInt64

  @_semantics("tarwin.context.any")
  public init(mask: Mask, lockClass: UInt64) {
    precondition(lockClass != 0, "lock-order class zero is invalid")
    self.primitive = InterruptMaskingTicketSpinLock(mask: mask)
    self.lockClass = lockClass
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryLock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Mask.Token? {
    guard let token = primitive.tryLock() else { return nil }
    if let failure = orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext) {
      primitive.unlock(token)
      kernelLockOrderReject(failure)
    }
    return token
  }

  @_semantics("tarwin.context.any")
  public borrowing func lock<Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Mask.Token {
    kernelLockOrderValidate(orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext))
    return primitive.lock(pause: pause)
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock<Order: KernelLockOrderSerialization>(
    _ token: Mask.Token,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    primitive.unlock(token)
    kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
  }

  @_semantics("tarwin.context.any")
  public borrowing func withCritical<R: ~Copyable, Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext,
    _ body: () -> R
  ) -> R {
    let token = lock(pause: pause, orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext)
    defer { unlock(token, orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) }
    return body()
  }
}

/// Order-validated sequence-lock writer exclusion. Read transactions do not
/// acquire the lock class because they neither own writer exclusion nor wait
/// for another lock owner; they retry their own validation instead.
public struct KernelOrderValidatedSeqLock: ~Copyable, Sendable {
  private let primitive = KernelSeqLock()
  /// The nonzero lock-class identity interned in the order domain.
  public let lockClass: UInt64

  @_semantics("tarwin.context.any")
  public init(lockClass: UInt64) {
    precondition(lockClass != 0, "lock-order class zero is invalid")
    self.lockClass = lockClass
  }

  @_semantics("tarwin.context.any")
  public borrowing func readBegin(pause: () -> Void) -> UInt64 {
    primitive.readBegin(pause: pause)
  }

  @_semantics("tarwin.context.any")
  public borrowing func readEnd(_ token: UInt64) -> Bool {
    primitive.readEnd(token)
  }

  @_semantics("tarwin.context.any")
  public borrowing func withRead<R: ~Copyable>(pause: () -> Void, _ body: () -> R) -> R {
    primitive.withRead(pause: pause, body)
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryWriteLock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    guard primitive.tryWriteLock() else { return false }
    if let failure = orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext) {
      primitive.writeUnlock()
      kernelLockOrderReject(failure)
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func writeLock<Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    kernelLockOrderValidate(orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext))
    primitive.writeLock(pause: pause)
  }

  @_semantics("tarwin.context.any")
  public borrowing func writeUnlock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    primitive.writeUnlock()
    kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
  }

  @_semantics("tarwin.context.any")
  public borrowing func withWrite<R: ~Copyable, Order: KernelLockOrderSerialization>(
    pause: () -> Void,
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext,
    _ body: () -> R
  ) -> R {
    writeLock(pause: pause, orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext)
    defer { writeUnlock(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) }
    return body()
  }

  @_semantics("tarwin.context.any")
  public borrowing func isWriteLocked() -> Bool {
    primitive.isWriteLocked()
  }
}

/// Order-validated sleeping mutex. The scheduler backend contract is unchanged;
/// validation is added at the exact acquisition and release boundaries rather
/// than by making the scheduler aware of kcore's graph representation.
public struct KernelOrderValidatedMutex<Backend: KernelSleepLockBackend>: ~Copyable {
  private let primitive: KernelMutex<Backend>
  /// The nonzero lock-class identity interned in the order domain.
  public let lockClass: UInt64

  @_semantics("tarwin.context.any")
  public init(backend: Backend, lockClass: UInt64) {
    precondition(lockClass != 0, "lock-order class zero is invalid")
    self.primitive = KernelMutex(backend: backend)
    self.lockClass = lockClass
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryLock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    guard primitive.tryLock() else { return false }
    if let failure = orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext) {
      primitive.unlock()
      kernelLockOrderReject(failure)
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func isHeldByCurrentThread() -> Bool {
    primitive.isHeldByCurrentThread()
  }

  /// Validate before adaptive spinning or queueing. If the backend refuses to
  /// supply an owner token and the primitive returns false, the held-context
  /// entry is removed again; the graph edge remains as conservative evidence
  /// of the attempted acquisition order.
  @_semantics("tarwin.context.sleepable")
  public borrowing func lock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    kernelLockOrderValidate(orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext))
    guard primitive.lock() else {
      kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
      return false
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    primitive.unlock()
    kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
  }

  @_semantics("tarwin.context.sleepable")
  public borrowing func withLock<R: ~Copyable, Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext,
    _ body: () -> R
  ) -> R? {
    guard lock(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) else { return nil }
    defer { unlock(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) }
    return body()
  }
}

/// Order-validated sleeping reader-writer lock. Shared and exclusive ownership
/// use one class because they are mutually exclusive ownership of the same
/// primitive; permitting a nested shared acquisition would hide the exact
/// recursion and upgrade deadlocks §15.1 requires debug images to reject.
public struct KernelOrderValidatedRwLock<Backend: KernelRwLockBackend>: ~Copyable {
  private let primitive: KernelRwLock<Backend>
  /// The nonzero lock-class identity interned in the order domain.
  public let lockClass: UInt64

  @_semantics("tarwin.context.any")
  public init(backend: Backend, lockClass: UInt64) {
    precondition(lockClass != 0, "lock-order class zero is invalid")
    self.primitive = KernelRwLock(backend: backend)
    self.lockClass = lockClass
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryLockShared<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    guard primitive.tryLockShared() else { return false }
    if let failure = orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext) {
      primitive.unlockShared()
      kernelLockOrderReject(failure)
    }
    return true
  }

  @_semantics("tarwin.context.sleepable")
  public borrowing func lockShared<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    kernelLockOrderValidate(orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext))
    guard primitive.lockShared() else {
      kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
      return false
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlockShared<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    primitive.unlockShared()
    kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
  }

  @_semantics("tarwin.context.any")
  public borrowing func tryLockExclusive<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    guard primitive.tryLockExclusive() else { return false }
    if let failure = orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext) {
      primitive.unlockExclusive()
      kernelLockOrderReject(failure)
    }
    return true
  }

  @_semantics("tarwin.context.sleepable")
  public borrowing func lockExclusive<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    kernelLockOrderValidate(orderSerialization.lockOrderAcquire(domain: &orderDomain, classID: lockClass, context: &orderContext))
    guard primitive.lockExclusive() else {
      kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
      return false
    }
    return true
  }

  /// Acquire exclusive ownership using the conventional unqualified name.
  @_semantics("tarwin.context.sleepable")
  public borrowing func lock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) -> Bool {
    lockExclusive(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext)
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlockExclusive<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    primitive.unlockExclusive()
    kernelLockOrderValidate(orderSerialization.lockOrderRelease(domain: &orderDomain, classID: lockClass, context: &orderContext))
  }

  /// Release exclusive ownership using the conventional unqualified name.
  @_semantics("tarwin.context.any")
  public borrowing func unlock<Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext
  ) {
    unlockExclusive(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext)
  }

  @_semantics("tarwin.context.sleepable")
  public borrowing func withSharedLock<R: ~Copyable, Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext,
    _ body: () -> R
  ) -> R? {
    guard lockShared(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) else { return nil }
    defer { unlockShared(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) }
    return body()
  }

  @_semantics("tarwin.context.sleepable")
  public borrowing func withExclusiveLock<R: ~Copyable, Order: KernelLockOrderSerialization>(
    orderSerialization: borrowing Order,
    orderDomain: inout KernelLockOrderDomain,
    orderContext: inout KernelLockOrderContext,
    _ body: () -> R
  ) -> R? {
    guard lockExclusive(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) else { return nil }
    defer { unlockExclusive(orderSerialization: orderSerialization, orderDomain: &orderDomain, orderContext: &orderContext) }
    return body()
  }
}
