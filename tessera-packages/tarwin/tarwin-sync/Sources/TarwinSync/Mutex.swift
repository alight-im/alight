import Synchronization

public struct MutexWaiter {
  fileprivate var thread: UInt64 = 0
  fileprivate var context: UInt64 = 0
  fileprivate var precedence: UInt32 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var queued = false
  fileprivate var next = -1
  fileprivate var previous = -1
  /// Position of this waiter in the intrusive maximum-precedence heap.
  fileprivate var heapIndex = -1
  /// The waiter slot at the heap position numbered by this entry's own index.
  /// The waiter array therefore carries both nodes and heap storage without an
  /// allocation or a second fixed array at the composition boundary.
  fileprivate var heapSlot = -1
  #if TARWIN_LOCK_ORDER
    /// Lock-order context in which this thread's acquisition was recorded.
    /// It remains there while the thread sleeps: ownership may be handed to
    /// it, and an ungranted cancellation must remove the acquisition from
    /// exactly this stack even when another thread drives the cancellation.
    fileprivate var orderContext = -1
  #endif
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct MutexQueueState {
  fileprivate var head = -1
  fileprivate var tail = -1
  fileprivate var freeHead = -1
  fileprivate var heapCount = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

public struct MutexTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
}

public struct MutexDonation: Equatable, Sendable {
  public let owner: UInt64
  public let context: UInt64
  public let precedence: UInt32
}

/// One instant of guest-visible evidence about the virtual CPU running a
/// mutex owner. `cpu` is the architecture's directed-yield operand; the
/// scheduler owns the thread-to-vCPU translation. `preempted` comes from
/// that vCPU's steal-time record and means spinning behind the owner cannot
/// make progress until the host runs it again.
public struct MutexParavirtualOwnerEvidence: Equatable, Sendable {
  public let cpu: UInt64
  public let preempted: Bool

  @_semantics("tarwin.context.any")
  public init(cpu: UInt64, preempted: Bool) {
    self.cpu = cpu
    self.preempted = preempted
  }
}

/// Samples the current owner thread's paravirtual CPU state. Nil means no
/// consistent evidence is available; acquisition then uses the ordinary
/// architectural adaptive-spin fallback rather than inventing a hint. The
/// closure runs outside every mutex gate and interrupt mask, and in kernel
/// use must not take a lock, sleep, fault or allocate: it is a read of the
/// scheduler's already-published thread-to-vCPU and steal-time state.
public typealias MutexParavirtualOwnerProbe = (UInt64) -> MutexParavirtualOwnerEvidence?

/// Issues one directed yield to a virtual CPU. The closure is the
/// architecture's hypercall (or the hosted machine's exact model of it); it
/// runs outside every mutex gate and interrupt mask, and in kernel use must
/// not take a lock, sleep other than by the hypercall itself, fault or
/// allocate.
public typealias MutexParavirtualYield = (UInt64) -> Void

/// Snapshot of the sole mutex owner's base and inherited scheduling state.
/// Cancellation or timeout of a waiter can lower the inheritance maximum;
/// the scheduler uses this exact post-mutation state to restore or replace
/// the donation without sampling later unrelated lock state. The same record
/// is returned by `KernelMutex.ownerState` when a scheduler or diagnostic
/// boundary needs one internally consistent owner sample rather than separate
/// base and inheritance observations.
public struct MutexOwnerState: Equatable, Sendable {
  public let thread: UInt64
  public let context: UInt64
  public let basePrecedence: UInt32
  public let inheritedContext: UInt64
  public let inheritedPrecedence: UInt32

  @_semantics("tarwin.context.any")
  public init(
    thread: UInt64, context: UInt64, basePrecedence: UInt32,
    inheritedContext: UInt64, inheritedPrecedence: UInt32
  ) {
    self.thread = thread
    self.context = context
    self.basePrecedence = basePrecedence
    self.inheritedContext = inheritedContext
    self.inheritedPrecedence = inheritedPrecedence
  }
}

public enum MutexAcquireResult: Equatable {
  case acquired
  case queued(MutexTicket, donation: MutexDonation?)
  case full
  case invalid
}

/// Result of a nonblocking mutex acquisition. `contended` means ownership
/// already existed (including the transitional publication edge of another
/// acquisition); the caller was not queued and no waiter state was consumed.
/// Unlike `MutexAcquireResult.full`, there is no fixed-storage exhaustion
/// case because a try acquisition never allocates a waiter slot.
public enum MutexTryAcquireResult: Equatable, Sendable {
  case acquired
  case contended
  case invalid
}

public struct MutexHandoff: Equatable, Sendable {
  /// Exactly-once admission whose ownership transfer this wake completes.
  /// The scheduler matches this ticket before answering `.woken`; a timeout
  /// generation can therefore never consume the handoff of a successor wait.
  public let ticket: MutexTicket
  public let thread: UInt64
  public let context: UInt64
  public let inheritedContext: UInt64
  public let inheritedPrecedence: UInt32

  @_semantics("tarwin.context.any")
  public init(
    ticket: MutexTicket, thread: UInt64, context: UInt64,
    inheritedContext: UInt64, inheritedPrecedence: UInt32
  ) {
    self.ticket = ticket
    self.thread = thread
    self.context = context
    self.inheritedContext = inheritedContext
    self.inheritedPrecedence = inheritedPrecedence
  }
}

public enum MutexUnlockResult: Equatable {
  case unlocked
  case handedOff(MutexHandoff)
  case invalid
}

/// Sleeping mutex with a bounded adaptive-spin fast path, FIFO waiter handoff
/// and priority/context inheritance. The queue is fixed scheduler storage. A
/// successful handoff transfers ownership before the wake is reported, so no
/// race can relock the mutex ahead of the awakened owner. Thread identifiers
/// are nonzero scheduler identifiers and must fit in 32 bits.
///
/// Acquisition is a thread-context operation, but its timeout or cancellation
/// can be interrupt-driven. Where interrupt context can enter the same mutex,
/// use the `Interrupts` forms of every gate-protected operation; the unmasked
/// forms are for callers that already hold outer interrupt exclusion.
///
/// The caller's bounded architecture `pause` has two narrow uses. During
/// adaptive acquisition it shapes the bounded owner-word spin exactly as the
/// acquisition contracts describe. In every ownership-moving operation it is
/// also forwarded to the short internal state gate and therefore runs only
/// for lost ticket admission or owner-ticket retries there. It never runs on
/// an uncontended gate fast path, never represents scheduler parking and
/// cannot change FIFO handoff. Interrupt forms run the gate use inside the
/// caller's mask, so the closure remains bounded, non-sleeping, non-faulting,
/// non-allocating fixed work.
public struct KernelMutex: ~Copyable {
  private let ownerWord = Atomic<UInt64>(0)
  private let ownerBaseContext = Atomic<UInt64>(0)
  private let ownerBasePrecedence = Atomic<UInt32>(0)
  private let inheritedContext = Atomic<UInt64>(0)
  private let inheritedPrecedence = Atomic<UInt32>(0)
  private let gate = KernelSpinLock(class: .mutexState)
  private let waiters: PinnedSlab<MutexWaiter>
  private let queue: PinnedCell<MutexQueueState>
  #if TARWIN_LOCK_ORDER
    private let lockClass: UInt16
  #endif

  // Invariant: The caller's promise, taken once (see the type's comment):
  // the storage is initialized, pinned and reached only through this value
  // for as long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    waiters: UnsafeMutableBufferPointer<MutexWaiter>,
    state: UnsafeMutablePointer<MutexQueueState>,
    class lockClass: LockClass = .none
  ) {
    guard let waiters = unsafe PinnedSlab(waiters) else { return nil }
    let state = unsafe PinnedCell(state)
    state.pointee = MutexQueueState()
    state.pointee.freeHead = 0
    for i in waiters.indices {
      waiters[i] = MutexWaiter()
      waiters[i].next = i + 1 == waiters.count ? -1 : i + 1
    }
    self.waiters = waiters
    self.queue = state
    #if TARWIN_LOCK_ORDER
      self.lockClass = lockClass.raw
    #endif
  }

  @_semantics("tarwin.context.any")
  public static func adaptiveSpinLimit(ownerRunning: Bool) -> Int {
    ownerRunning ? 64 : 0
  }

  /// Bit one marks an ownership transition whose base and inherited
  /// scheduling state is not yet complete. Bit zero is the existing owned
  /// bit; thread identifiers live above bit 31, so no flag aliases one.
  private static let publishing: UInt64 = 2

  @_semantics("tarwin.context.any")
  private static func word(_ thread: UInt64, publishing: Bool = false) -> UInt64 {
    1 | (thread << 32) | (publishing ? Self.publishing : 0)
  }

  @_semantics("tarwin.context.any")
  private func owner() -> UInt64 {
    ownerWord.load(ordering: .acquiring) >> 32
  }

  /// Ownership transitions are tiny and never wait on this queue's gate:
  /// acquisition completes before `lock` returns, while unlock holds the gate.
  /// A slow-path waiter or scheduler snapshot therefore finishes the short
  /// bounded spin rather than reading a half-published owner.
  @_semantics("tarwin.context.any")
  private func waitForPublication() {
    while ownerWord.load(ordering: .acquiring) & Self.publishing != 0 {}
  }

  @_semantics("tarwin.context.any")
  private func tryAcquire(thread: UInt64, context: UInt64, precedence: UInt32) -> Bool {
    guard ownerWord.compareExchange(
      expected: 0, desired: Self.word(thread, publishing: true),
      ordering: .acquiringAndReleasing
    ).exchanged else { return false }
    ownerBaseContext.store(context, ordering: .releasing)
    ownerBasePrecedence.store(precedence, ordering: .releasing)
    inheritedContext.store(context, ordering: .releasing)
    inheritedPrecedence.store(precedence, ordering: .releasing)
    ownerWord.store(Self.word(thread), ordering: .releasing)
    return true
  }

  #if TARWIN_LOCK_ORDER
    @_semantics("tarwin.context.any")
    private static func keepsOrderAcquisition(_ result: MutexAcquireResult) -> Bool {
      switch result {
      case .acquired, .queued: return true
      case .full, .invalid: return false
      }
    }
  #endif

  // Caller holds the gate. Ownership and inherited scheduling state are one
  // linearizable state: serialize the acquisition attempt with unlock,
  // handoff and cancellation because a lock-word CAS alone cannot carry the
  // owner's context pair, and a half-published inheritance state is a
  // correctness bug rather than a performance optimization.
  @_semantics("tarwin.context.any")
  private borrowing func lockCritical(
    thread: UInt64, context: UInt64, precedence: UInt32, orderContext: Int
  ) -> MutexAcquireResult {
    waitForPublication()
    if owner() == thread { return .invalid }
    if tryAcquire(thread: thread, context: context, precedence: precedence) {
      return .acquired
    }
    // A thread that receives .queued is owned by the scheduler until wake,
    // timeout or cancellation, so it cannot synchronously queue here again.
    // Policing that contract by scanning every waiter would make admission
    // capacity-dependent on the lock hot path.
    guard let slot = takeFreeSlot(), waiters[slot].serial != .max else { return .full }

    waiters[slot].serial += 1
    waiters[slot].thread = thread
    waiters[slot].context = context
    waiters[slot].precedence = precedence
    waiters[slot].queued = true
    #if TARWIN_LOCK_ORDER
      waiters[slot].orderContext = orderContext
    #endif
    append(slot)
    heapInsert(slot)

    var donation: MutexDonation?
    if precedence > inheritedPrecedence.load(ordering: .acquiring) {
      inheritedPrecedence.store(precedence, ordering: .releasing)
      inheritedContext.store(context, ordering: .releasing)
      donation = MutexDonation(owner: owner(), context: context, precedence: precedence)
    }
    return .queued(MutexTicket(slot: slot, serial: waiters[slot].serial), donation: donation)
  }

  /// Validate admission and record the sleeping acquisition's ordering edge
  /// before any adaptive spinning. The context is -1 outside lock-order
  /// debug images; `valid` distinguishes that from a refusal.
  @_semantics("tarwin.context.any")
  private borrowing func admissionOrder(
    thread: UInt64, context: UInt64, pause: () -> Void
  ) -> (
    valid: Bool, orderContext: Int
  ) {
    guard thread != 0, thread <= UInt64(UInt32.max), context != 0 else {
      return (false, -1)
    }
    if owner() == thread { return (false, -1) }
    var orderContext = -1
    #if TARWIN_LOCK_ORDER
      // A sleeping wait is an ordering edge too: the opposite order in
      // another thread would be a deadlock even though this thread has not
      // been handed ownership yet. The acquisition therefore enters the
      // validator before the adaptive spin, stays in the sleeping thread's
      // held stack while it is queued, and is removed by cancellation only
      // after the queue gate proves no handoff happened.
      orderContext = LockOrderDebug.acquire(lockClass, pause: pause)
    #endif
    return (true, orderContext)
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishLock(
    thread: UInt64, context: UInt64, precedence: UInt32, orderContext: Int,
    pause: () -> Void
  ) -> MutexAcquireResult {
    gate.lock(pause: pause)
    let result = lockCritical(
      thread: thread, context: context, precedence: precedence, orderContext: orderContext)
    gate.unlock()
    #if TARWIN_LOCK_ORDER
      if !Self.keepsOrderAcquisition(result) {
        LockOrderDebug.release(lockClass, context: orderContext)
      }
    #endif
    return result
  }

  @_semantics("tarwin.context.any")
  private borrowing func finishLockInterrupts(
    thread: UInt64, context: UInt64, precedence: UInt32, orderContext: Int,
    pause: () -> Void,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> MutexAcquireResult {
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = lockCritical(
      thread: thread, context: context, precedence: precedence, orderContext: orderContext)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    #if TARWIN_LOCK_ORDER
      if !Self.keepsOrderAcquisition(result) {
        LockOrderDebug.release(lockClass, context: orderContext)
      }
    #endif
    return result
  }

  // Caller holds the gate. A try acquisition uses the same serialized owner
  // publication as sleeping admission but never appends to the waiter chain.
  @_semantics("tarwin.context.any")
  private borrowing func tryLockCritical(
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> MutexTryAcquireResult {
    waitForPublication()
    if owner() == thread { return .invalid }
    return tryAcquire(thread: thread, context: context, precedence: precedence)
      ? .acquired : .contended
  }

  /// Try to acquire without adaptive spinning or queueing. Success publishes
  /// the caller as owner exactly as `lock`'s immediate acquisition does;
  /// contention leaves every waiter and the owner word untouched. In a debug
  /// lock-order image a successful try is validated and recorded as held
  /// nesting order before its critical section; a failed try records nothing.
  /// `thread` and `context` follow `lock`'s validation.
  @_semantics("tarwin.context.any")
  public borrowing func tryLock(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32
  ) -> MutexTryAcquireResult {
    guard thread != 0, thread <= UInt64(UInt32.max), context != 0 else { return .invalid }
    gate.lock(pause: pause)
    let result = tryLockCritical(thread: thread, context: context, precedence: precedence)
    #if TARWIN_LOCK_ORDER
      if result == .acquired { LockOrderDebug.hold(lockClass, pause: pause) }
    #endif
    gate.unlock()
    return result
  }

  /// Interrupt-safe form of `tryLock`. This operation never sleeps, but the
  /// state gate can be shared with an interrupted lower-priority context on
  /// the same CPU, so the architecture mask wraps exactly that gate section.
  @_semantics("tarwin.context.any")
  public borrowing func tryLockInterrupts(
    pause: () -> Void = {},
    thread: UInt64, context: UInt64, precedence: UInt32,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> MutexTryAcquireResult {
    guard thread != 0, thread <= UInt64(UInt32.max), context != 0 else { return .invalid }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = tryLockCritical(thread: thread, context: context, precedence: precedence)
    #if TARWIN_LOCK_ORDER
      if result == .acquired { LockOrderDebug.hold(lockClass, pause: pause) }
    #endif
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return result
  }

  /// Bounded architectural spinning. `pause` is the caller's exact
  /// non-sleeping relaxation hint (for example the architecture pause
  /// instruction); it runs only while ownership still exists and spin budget
  /// remains, never on immediate acquisition and never as a hidden scheduler
  /// yield. The owner word is sampled again after every hint, so a release
  /// during the hint terminates the adaptive phase at the next iteration.
  @_semantics("tarwin.context.any")
  private borrowing func adaptiveSpinArchitectural(ownerRunning: Bool, pause: () -> Void) {
    var spins = Self.adaptiveSpinLimit(ownerRunning: ownerRunning)
    while ownerWord.load(ordering: .acquiring) != 0, spins != 0 {
      pause()
      spins -= 1
    }
  }

  /// The bounded adaptive phase before sleeping admission. In a guest, a
  /// consistently preempted owner ends spinning immediately: the host must
  /// run its virtual CPU before the owner word can change, so continuing
  /// would burn the waiting virtual CPU without any ordering benefit. When
  /// directed yield evidence is available the acquisition issues at most one
  /// yield, then rechecks the owner word. Rechecking is the linearization
  /// with release: an owner released during the hypercall is acquired
  /// normally, while a still-preempted owner goes to the sleeping queue
  /// rather than repeating an unbounded hypercall stream. Nil evidence is
  /// not treated as preemption; it is exactly the architectural spin.
  ///
  /// Both closures are non-optional non-escaping parameters rather than a
  /// stored optional closure: the composition can close over scheduler or
  /// architecture state in a no-allocation kernel path. `yieldAvailable`
  /// distinguishes an interface without the call from the dummy closure the
  /// no-yield entry passes internally.
  @_semantics("tarwin.context.any")
  private borrowing func adaptiveSpinParavirtual(
    ownerRunning: Bool,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield,
    yieldAvailable: Bool,
    pause: () -> Void
  ) {
    var spins = Self.adaptiveSpinLimit(ownerRunning: ownerRunning)
    var yieldUsed = false
    while ownerWord.load(ordering: .acquiring) != 0, spins != 0 {
      if ownerRunning {
        let ownerThread = owner()
        if ownerThread != 0, let evidence = paravirtualOwner(ownerThread), evidence.preempted,
          owner() == ownerThread
        {
          guard yieldAvailable, !yieldUsed else { return }
          yieldUsed = true
          yieldToOwner(evidence.cpu)
          continue
        }
      }
      pause()
      spins -= 1
    }
  }

  @_semantics("tarwin.context.any")
  public borrowing func lock(
    thread: UInt64, context: UInt64, precedence: UInt32, ownerRunning: Bool,
    pause: () -> Void = {}
  ) -> MutexAcquireResult {
    let admission = admissionOrder(thread: thread, context: context, pause: pause)
    guard admission.valid else { return .invalid }
    adaptiveSpinArchitectural(ownerRunning: ownerRunning, pause: pause)
    return finishLock(
      thread: thread, context: context, precedence: precedence,
      orderContext: admission.orderContext, pause: pause)
  }

  /// Acquire with steal-time owner evidence but no directed-yield interface.
  /// Consistent evidence that the owner's virtual CPU is host-preempted ends
  /// adaptive spinning before the sleeping queue; missing or negative
  /// evidence remains the architectural bounded spin.
  @_semantics("tarwin.context.any")
  public borrowing func lockParavirtual(
    thread: UInt64, context: UInt64, precedence: UInt32, ownerRunning: Bool,
    pause: () -> Void = {},
    paravirtualOwner: MutexParavirtualOwnerProbe
  ) -> MutexAcquireResult {
    let admission = admissionOrder(thread: thread, context: context, pause: pause)
    guard admission.valid else { return .invalid }
    adaptiveSpinParavirtual(
      ownerRunning: ownerRunning, paravirtualOwner: paravirtualOwner,
      yieldToOwner: { _ in }, yieldAvailable: false, pause: pause)
    return finishLock(
      thread: thread, context: context, precedence: precedence,
      orderContext: admission.orderContext, pause: pause)
  }

  /// Acquire with steal-time owner evidence and the detected directed-yield
  /// call. At most one hypercall is issued; the owner word is rechecked
  /// after it, so a release during the yield is acquired normally.
  @_semantics("tarwin.context.any")
  public borrowing func lockParavirtualYield(
    thread: UInt64, context: UInt64, precedence: UInt32, ownerRunning: Bool,
    pause: () -> Void = {},
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield
  ) -> MutexAcquireResult {
    let admission = admissionOrder(thread: thread, context: context, pause: pause)
    guard admission.valid else { return .invalid }
    adaptiveSpinParavirtual(
      ownerRunning: ownerRunning, paravirtualOwner: paravirtualOwner,
      yieldToOwner: yieldToOwner, yieldAvailable: true, pause: pause)
    return finishLock(
      thread: thread, context: context, precedence: precedence,
      orderContext: admission.orderContext, pause: pause)
  }

  /// Interrupt-safe acquisition. The architecture mask starts immediately
  /// before the queue gate is taken and the exact caller token is restored
  /// only after that gate is released. Admission, ownership publication,
  /// inheritance mutation and ticket evidence keep `lock`'s exact ordering
  /// inside the masked section. The adaptive spin and any directed yield
  /// stay before the mask because they hold no gate and a hypercall is not
  /// interrupt-critical-section work; a sleeping acquisition itself remains
  /// a thread-context operation even though timer cancellation of its
  /// ticket can be driven from interrupt context.
  @_semantics("tarwin.context.any")
  public borrowing func lockInterrupts(
    thread: UInt64, context: UInt64, precedence: UInt32, ownerRunning: Bool,
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> MutexAcquireResult {
    let admission = admissionOrder(thread: thread, context: context, pause: pause)
    guard admission.valid else { return .invalid }
    adaptiveSpinArchitectural(ownerRunning: ownerRunning, pause: pause)
    return finishLockInterrupts(
      thread: thread, context: context, precedence: precedence,
      orderContext: admission.orderContext, pause: pause, mask: mask, restore: restore)
  }

  /// Interrupt-safe acquisition with steal-time evidence but no directed
  /// yield. Probe and spin stay before the architecture mask.
  @_semantics("tarwin.context.any")
  public borrowing func lockParavirtualInterrupts(
    thread: UInt64, context: UInt64, precedence: UInt32, ownerRunning: Bool,
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe
  ) -> MutexAcquireResult {
    let admission = admissionOrder(thread: thread, context: context, pause: pause)
    guard admission.valid else { return .invalid }
    adaptiveSpinParavirtual(
      ownerRunning: ownerRunning, paravirtualOwner: paravirtualOwner,
      yieldToOwner: { _ in }, yieldAvailable: false, pause: pause)
    return finishLockInterrupts(
      thread: thread, context: context, precedence: precedence,
      orderContext: admission.orderContext, pause: pause, mask: mask, restore: restore)
  }

  /// Interrupt-safe acquisition with steal-time evidence and the detected
  /// directed-yield call. Probe and hypercall stay before the architecture
  /// mask; masking still wraps only the queue gate critical section.
  @_semantics("tarwin.context.any")
  public borrowing func lockParavirtualYieldInterrupts(
    thread: UInt64, context: UInt64, precedence: UInt32, ownerRunning: Bool,
    pause: () -> Void = {},
    mask: () -> UInt64, restore: (UInt64) -> Void,
    paravirtualOwner: MutexParavirtualOwnerProbe,
    yieldToOwner: MutexParavirtualYield
  ) -> MutexAcquireResult {
    let admission = admissionOrder(thread: thread, context: context, pause: pause)
    guard admission.valid else { return .invalid }
    adaptiveSpinParavirtual(
      ownerRunning: ownerRunning, paravirtualOwner: paravirtualOwner,
      yieldToOwner: yieldToOwner, yieldAvailable: true, pause: pause)
    return finishLockInterrupts(
      thread: thread, context: context, precedence: precedence,
      orderContext: admission.orderContext, pause: pause, mask: mask, restore: restore)
  }

  @_semantics("tarwin.context.any")
  private func takeFreeSlot() -> Int? {
    let slot = queue.pointee.freeHead
    guard slot != -1 else { return nil }
    queue.pointee.freeHead = waiters[slot].next
    waiters[slot].next = -1
    return slot
  }

  @_semantics("tarwin.context.any")
  private func retireSlot(_ slot: Int) {
    let serial = waiters[slot].serial
    // This entry may simultaneously carry heap-array position `slot`; that
    // storage belongs to the queue, not to the waiter being retired.
    let heapStorage = waiters[slot].heapSlot
    waiters[slot] = MutexWaiter()
    waiters[slot].serial = serial
    waiters[slot].heapSlot = heapStorage
    guard serial != .max else { return }
    waiters[slot].next = queue.pointee.freeHead
    queue.pointee.freeHead = slot
  }

  @_semantics("tarwin.context.any")
  private func append(_ slot: Int) {
    let previous = queue.pointee.tail
    waiters[slot].previous = previous
    waiters[slot].next = -1
    if previous == -1 { queue.pointee.head = slot } else { waiters[previous].next = slot }
    queue.pointee.tail = slot
  }

  @_semantics("tarwin.context.any")
  private func heapHigher(_ first: Int, _ second: Int) -> Bool {
    waiters[first].precedence > waiters[second].precedence
  }

  @_semantics("tarwin.context.any")
  private func heapSwap(_ first: Int, _ second: Int) {
    let firstSlot = waiters[first].heapSlot
    let secondSlot = waiters[second].heapSlot
    waiters[first].heapSlot = secondSlot
    waiters[second].heapSlot = firstSlot
    waiters[firstSlot].heapIndex = second
    waiters[secondSlot].heapIndex = first
  }

  @_semantics("tarwin.context.any")
  private func heapSiftUp(_ position: Int) {
    var child = position
    while child > 0 {
      let parent = (child - 1) / 2
      guard heapHigher(waiters[child].heapSlot, waiters[parent].heapSlot) else { return }
      heapSwap(child, parent)
      child = parent
    }
  }

  @_semantics("tarwin.context.any")
  private func heapSiftDown(_ position: Int) {
    var parent = position
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      guard left < queue.pointee.heapCount else { return }
      var largest = parent
      if heapHigher(waiters[left].heapSlot, waiters[largest].heapSlot) { largest = left }
      if right < queue.pointee.heapCount,
        heapHigher(waiters[right].heapSlot, waiters[largest].heapSlot)
      {
        largest = right
      }
      guard largest != parent else { return }
      heapSwap(parent, largest)
      parent = largest
    }
  }

  @_semantics("tarwin.context.any")
  private func heapInsert(_ slot: Int) {
    let position = queue.pointee.heapCount
    queue.pointee.heapCount += 1
    waiters[position].heapSlot = slot
    waiters[slot].heapIndex = position
    heapSiftUp(position)
  }

  @_semantics("tarwin.context.any")
  private func heapRemove(_ slot: Int) {
    let position = waiters[slot].heapIndex
    guard position != -1 else { return }
    let lastPosition = queue.pointee.heapCount - 1
    let lastSlot = waiters[lastPosition].heapSlot
    queue.pointee.heapCount -= 1
    waiters[lastPosition].heapSlot = -1
    if position != lastPosition {
      waiters[position].heapSlot = lastSlot
      waiters[lastSlot].heapIndex = position
      if position > 0,
        heapHigher(lastSlot, waiters[(position - 1) / 2].heapSlot)
      {
        heapSiftUp(position)
      } else {
        heapSiftDown(position)
      }
    }
    waiters[slot].heapIndex = -1
  }

  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) -> (thread: UInt64, context: UInt64, precedence: UInt32, serial: UInt64)? {
    guard waiters.indices.contains(slot), waiters[slot].queued else { return nil }
    let previous = waiters[slot].previous
    let next = waiters[slot].next
    if previous == -1 { queue.pointee.head = next } else { waiters[previous].next = next }
    if next == -1 { queue.pointee.tail = previous } else { waiters[next].previous = previous }
    heapRemove(slot)
    let found = (
      waiters[slot].thread, waiters[slot].context, waiters[slot].precedence,
      waiters[slot].serial
    )
    retireSlot(slot)
    return found
  }

  @_semantics("tarwin.context.any")
  private func recomputeInheritedLocked() {
    var precedence = ownerBasePrecedence.load(ordering: .acquiring)
    var context = ownerBaseContext.load(ordering: .acquiring)
    if queue.pointee.heapCount != 0 {
      let highest = waiters[0].heapSlot
      if waiters[highest].precedence > precedence {
        precedence = waiters[highest].precedence
        context = waiters[highest].context
      }
    }
    inheritedPrecedence.store(precedence, ordering: .releasing)
    inheritedContext.store(context, ordering: .releasing)
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func cancelLocked(
    _ ticket: MutexTicket,
    publishInheritance: (MutexOwnerState) -> Void
  ) -> Bool {
    waitForPublication()
    guard waiters[ticket.slot].queued, waiters[ticket.slot].serial == ticket.serial else {
      return false
    }
    #if TARWIN_LOCK_ORDER
      let orderContext = waiters[ticket.slot].orderContext
    #endif
    guard unlink(ticket.slot) != nil else { return false }
    #if TARWIN_LOCK_ORDER
      // The queue gate has proved this waiter was not handed ownership, and
      // the sleeping thread cannot be using its validator stack. Remove the
      // acquisition before the cancellation can make that thread run again.
      LockOrderDebug.release(lockClass, context: orderContext)
    #endif
    recomputeInheritedLocked()
    publishInheritance(MutexOwnerState(
      thread: owner(),
      context: ownerBaseContext.load(ordering: .acquiring),
      basePrecedence: ownerBasePrecedence.load(ordering: .acquiring),
      inheritedContext: inheritedContext.load(ordering: .acquiring),
      inheritedPrecedence: inheritedPrecedence.load(ordering: .acquiring)))
    return true
  }

  /// Stale tickets fail without disturbing a later use of the same slot. A
  /// successful cancellation publishes the sole owner's exact post-mutation
  /// inheritance state before the gate is released; no publication is made
  /// for a stale or already handed-off ticket. The publisher must not
  /// re-enter this lock, sleep, fault or allocate in the kernel path.
  @_semantics("tarwin.context.any")
  public borrowing func cancel(
    pause: () -> Void = {},
    _ ticket: MutexTicket,
    publishInheritance: (MutexOwnerState) -> Void = { _ in }
  ) -> Bool {
    guard waiters.indices.contains(ticket.slot) else { return false }
    gate.lock(pause: pause)
    let cancelled = cancelLocked(ticket, publishInheritance: publishInheritance)
    gate.unlock()
    return cancelled
  }

  /// Interrupt-safe cancellation for a timeout or scheduler cancellation
  /// running in interrupt context. Generation validation, waiter removal,
  /// inheritance recomputation/publication and lock-order retraction stay inside the
  /// masked gate critical section, and the caller's exact interrupt token is
  /// restored only after the gate is released.
  @_semantics("tarwin.context.any")
  public borrowing func cancelInterrupts(
    pause: () -> Void = {},
    _ ticket: MutexTicket,
    publishInheritance: (MutexOwnerState) -> Void = { _ in },
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    guard waiters.indices.contains(ticket.slot) else { return false }
    let interruptTicket = gate.lockInterrupts(mask: mask, pause: pause)
    let cancelled = cancelLocked(ticket, publishInheritance: publishInheritance)
    gate.unlockInterrupts(interruptTicket, restore: restore)
    return cancelled
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func unlockLocked(thread: UInt64) -> MutexUnlockResult {
    guard ownerWord.load(ordering: .acquiring) == Self.word(thread) else { return .invalid }
    if queue.pointee.head == -1 {
      ownerWord.store(Self.word(thread, publishing: true), ordering: .releasing)
      ownerBaseContext.store(0, ordering: .releasing)
      ownerBasePrecedence.store(0, ordering: .releasing)
      inheritedContext.store(0, ordering: .releasing)
      inheritedPrecedence.store(0, ordering: .releasing)
      ownerWord.store(0, ordering: .releasing)
      #if TARWIN_LOCK_ORDER
        LockOrderDebug.release(lockClass)
      #endif
      return .unlocked
    }
    let slot = queue.pointee.head
    guard let next = unlink(slot) else { return .invalid }
    ownerWord.store(Self.word(next.thread, publishing: true), ordering: .releasing)
    ownerBaseContext.store(next.context, ordering: .releasing)
    ownerBasePrecedence.store(next.precedence, ordering: .releasing)
    recomputeInheritedLocked()
    let handoff = MutexHandoff(
      ticket: MutexTicket(slot: slot, serial: next.serial),
      thread: next.thread, context: next.context,
      inheritedContext: inheritedContext.load(ordering: .acquiring),
      inheritedPrecedence: inheritedPrecedence.load(ordering: .acquiring))
    ownerWord.store(Self.word(next.thread), ordering: .releasing)
    #if TARWIN_LOCK_ORDER
      LockOrderDebug.release(lockClass)
    #endif
    return .handedOff(handoff)
  }

  @_semantics("tarwin.context.any")
  public borrowing func unlock(
    pause: () -> Void = {}, thread: UInt64
  ) -> MutexUnlockResult {
    gate.lock(pause: pause)
    let result = unlockLocked(thread: thread)
    gate.unlock()
    return result
  }

  /// Interrupt-safe release. Ownership transfer or handoff publication is
  /// exactly `unlock`'s; the mask covers the complete gate critical section
  /// so an interrupt-driven cancellation cannot spin on the gate held by the
  /// interrupted owner on the same CPU.
  @_semantics("tarwin.context.any")
  public borrowing func unlockInterrupts(
    pause: () -> Void = {},
    thread: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> MutexUnlockResult {
    let ticket = gate.lockInterrupts(mask: mask, pause: pause)
    let result = unlockLocked(thread: thread)
    gate.unlockInterrupts(ticket, restore: restore)
    return result
  }

  @_semantics("tarwin.context.any")
  public borrowing func currentOwner() -> UInt64 {
    owner()
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private borrowing func ownerStateCritical(thread: UInt64) -> MutexOwnerState? {
    waitForPublication()
    guard thread != 0, owner() == thread else { return nil }
    return MutexOwnerState(
      thread: thread,
      context: ownerBaseContext.load(ordering: .acquiring),
      basePrecedence: ownerBasePrecedence.load(ordering: .acquiring),
      inheritedContext: inheritedContext.load(ordering: .acquiring),
      inheritedPrecedence: inheritedPrecedence.load(ordering: .acquiring))
  }

  /// Snapshot the sole owner's base and inherited scheduling state. The
  /// snapshot is the exact gate-serialized state after any ownership
  /// publication edge completes; it can become stale immediately after the
  /// gate is released, so callers use it as scheduler evidence rather than as
  /// a substitute for ownership. Nil means `thread` is not the current owner.
  @_semantics("tarwin.context.any")
  public borrowing func ownerState(thread: UInt64) -> MutexOwnerState? {
    gate.lock()
    let state = ownerStateCritical(thread: thread)
    gate.unlock()
    return state
  }

  /// Interrupt-safe owner-state snapshot. Publication completion and all
  /// mutable base/inheritance reads remain inside the caller's mask because a
  /// concurrent interrupt-driven cancellation or handoff mutates the same
  /// scheduling state.
  @_semantics("tarwin.context.any")
  public borrowing func ownerStateInterrupts(
    thread: UInt64,
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> MutexOwnerState? {
    let ticket = gate.lockInterrupts(mask: mask)
    let state = ownerStateCritical(thread: thread)
    gate.unlockInterrupts(ticket, restore: restore)
    return state
  }

  @_semantics("tarwin.context.any")
  public borrowing func currentInheritedContext() -> UInt64 {
    gate.lock()
    defer { gate.unlock() }
    waitForPublication()
    return inheritedContext.load(ordering: .acquiring)
  }

  /// Interrupt-safe inherited-context snapshot. The gate and publication
  /// wait are inside the mask because the value is mutable ownership state,
  /// not a single atomic word.
  @_semantics("tarwin.context.any")
  public borrowing func currentInheritedContextInterrupts(
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> UInt64 {
    let ticket = gate.lockInterrupts(mask: mask)
    waitForPublication()
    let context = inheritedContext.load(ordering: .acquiring)
    gate.unlockInterrupts(ticket, restore: restore)
    return context
  }

  /// Snapshot of the precedence currently inherited by the owner. Waiter
  /// cancellation recomputes this value before the scheduler applies it.
  @_semantics("tarwin.context.any")
  public borrowing func currentInheritedPrecedence() -> UInt32 {
    gate.lock()
    defer { gate.unlock() }
    waitForPublication()
    return inheritedPrecedence.load(ordering: .acquiring)
  }

  /// Interrupt-safe inherited-precedence snapshot with the same masked
  /// publication discipline as `currentInheritedContextInterrupts`.
  @_semantics("tarwin.context.any")
  public borrowing func currentInheritedPrecedenceInterrupts(
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> UInt32 {
    let ticket = gate.lockInterrupts(mask: mask)
    waitForPublication()
    let precedence = inheritedPrecedence.load(ordering: .acquiring)
    gate.unlockInterrupts(ticket, restore: restore)
    return precedence
  }
}
