import Synchronization

/// The class of a lock for lock-order validation (Tarwin §15.1): every lock
/// that plays the same part in the kernel has the same class, and the order
/// in which classes nest must never form a cycle. Class 0 is unclassified
/// and is not validated.
///
/// Class numbers are one space shared by the kernel image. `TarwinSync` owns
/// 1 to 15; each other package takes a range of its own and says so in
/// `TARWIN-CHANGES.md`.
public struct LockClass: Equatable, Sendable {
  public let raw: UInt16
  @_semantics("tarwin.context.any")
  public init(_ raw: UInt16) { self.raw = raw }

  public static var none: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(0) }
  }
  /// A bucket of an `AddressQueue`.
  public static var waitBucket: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(1) }
  }
  /// The pending list of an `EpochReclaimer`.
  public static var epochReclaim: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(2) }
  }
  /// The queue state of a `KernelMutex`, `KernelRwLock` or wait queue, and
  /// the writer side of a `KernelSeqLock`: leaves, held for list surgery.
  public static var mutexState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(3) }
  }
  public static var rwLockState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(4) }
  }
  public static var waitQueueState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(5) }
  }
  public static var seqLockWriter: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(6) }
  }
  /// The target-list state of a `TranslationShootdown` coordinator.
  public static var translationShootdown: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(7) }
  }
  /// The counting state of a `KernelSemaphore` composition. It is outside
  /// the embedded wait queue's leaf state so exact nesting is visible.
  public static var semaphoreState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(8) }
  }
  /// The generation state of a `KernelBarrier` composition. It is outside
  /// the embedded wait queue's leaf state so exact nesting is visible.
  public static var barrierState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(9) }
  }
  /// The count state of a `KernelLatch` composition. It is outside the
  /// embedded wait queue's leaf state so exact nesting is visible.
  public static var latchState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(10) }
  }
  /// The signal state of a `KernelEvent` composition. It is outside the
  /// embedded wait queue's leaf state so exact nesting is visible.
  public static var eventState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(11) }
  }
  /// The registration and generation state of a `KernelPhaser` composition.
  /// It is outside the embedded wait queue's leaf state so exact nesting is
  /// visible.
  public static var phaserState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(12) }
  }
  /// The activity-count state of a `KernelWorkGroup` composition. It is
  /// outside the embedded wait queue's leaf state so exact nesting is visible.
  public static var workGroupState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(13) }
  }

  /// Outer accounting gate of a bounded blocking word queue. Its private edge
  /// queues nest below it, so every operation enters classes in one order.
  public static var blockingWordQueueState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(14) }
  }

  /// The execution-generation gate of a `KernelOnce`. It is distinct from a
  /// generic wait queue because initialization, abandonment, queued executor
  /// handoff and exact grant consumption all serialize inside that one edge.
  public static var onceState: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(15) }
  }
}

/// The debug image's lock-order validation (Tarwin §15.1). An image compiled
/// with `TARWIN_LOCK_ORDER` (SwiftPM's debug configuration sets it) has every
/// classed lock of this module report its acquisition and release here; the
/// kernel installs one `LockOrderValidator`, the function that names the
/// calling context (a thread's slot, or a CPU's interrupt level; negative
/// while there is none yet) and the function that writes the
/// `TARWIN-P0004` panic record. An installation that can run in interrupt
/// context also supplies the architecture mask/restore pair; validation uses
/// it only around first-edge graph insertion, keeping the recorded-edge fast
/// path unmasked and gate-free. A class taken in an order that closes a
/// cycle stops the kernel before the acquisition's critical section is
/// entered. Without the flag the locks carry no class and none of this is
/// compiled into them.
public enum LockOrderDebug {
  #if TARWIN_LOCK_ORDER
    private static let validator = Atomic<UInt>(0)
    private static let context = Atomic<UInt>(0)
    private static let report = Atomic<UInt>(0)
    private static let interruptMask = Atomic<UInt>(0)
    private static let interruptRestore = Atomic<UInt>(0)
  #endif

  /// Whether this image's locks validate their order.
  public static var compiled: Bool {
    @_semantics("tarwin.context.any") get {
      #if TARWIN_LOCK_ORDER
        return true
      #else
        return false
      #endif
    }
  }

  /// Start validating. `validator` is pinned and outlives the image's use
  /// of its locks; its context count bounds what `context` may answer.
  /// Locks held at this moment are unknown to the validator, so the kernel
  /// installs before it takes its first classed lock (or, in a test, while
  /// none is held). Does nothing in an image compiled without validation.
  ///
  /// This form is for a composition that already guarantees first-edge
  /// validation cannot be shared recursively by interrupt and thread context
  /// on one CPU. Most kernels should use the overload carrying `mask` and
  /// `restore`, because an interrupt-level validator context is exactly such
  /// sharing.
  // Invariant: The addresses are stored as numbers and turned back into the
  // same pointer types in `current`; nothing is read here.
  @_semantics("tarwin.context.any")
  public static func install(
    _ validator: UnsafePointer<LockOrderValidator>,
    context: @convention(c) () -> Int,
    report: @convention(c) (_ held: Int, _ acquiring: Int) -> Void
  ) {
    #if TARWIN_LOCK_ORDER
      Self.interruptMask.store(0, ordering: .releasing)
      Self.interruptRestore.store(0, ordering: .releasing)
      unsafe Self.context.store(unsafeBitCast(context, to: UInt.self), ordering: .releasing)
      unsafe Self.report.store(unsafeBitCast(report, to: UInt.self), ordering: .releasing)
      Self.validator.store(UInt(bitPattern: validator), ordering: .releasing)
    #endif
  }

  /// Start validating with the architecture's interrupt mask/restore pair.
  /// The validator uses the pair only around first-edge graph insertion:
  /// recorded-edge acquisition remains a lock-free cell read and private
  /// stack write, while cold insertion cannot deadlock an interrupt context
  /// on the insertion gate held by the thread it interrupted. `mask` returns
  /// the exact token consumed by `restore`.
  // Invariant: The addresses are stored as numbers and turned back into the
  // same pointer types when validation runs; nothing is read here.
  @_semantics("tarwin.context.any")
  public static func install(
    _ validator: UnsafePointer<LockOrderValidator>,
    context: @convention(c) () -> Int,
    report: @convention(c) (_ held: Int, _ acquiring: Int) -> Void,
    mask interruptMask: @convention(c) () -> UInt64,
    restore interruptRestore: @convention(c) (_ token: UInt64) -> Void
  ) {
    #if TARWIN_LOCK_ORDER
      unsafe Self.interruptMask.store(
        unsafeBitCast(interruptMask, to: UInt.self), ordering: .releasing)
      unsafe Self.interruptRestore.store(
        unsafeBitCast(interruptRestore, to: UInt.self), ordering: .releasing)
      unsafe Self.context.store(unsafeBitCast(context, to: UInt.self), ordering: .releasing)
      unsafe Self.report.store(unsafeBitCast(report, to: UInt.self), ordering: .releasing)
      Self.validator.store(UInt(bitPattern: validator), ordering: .releasing)
    #endif
  }

  /// Stop validating. No classed lock may be held or being taken. Interrupt
  /// hooks are withdrawn with the installation even though the zero validator
  /// word is already what stops new validation; a later hookless installation
  /// therefore cannot inherit stale architecture callbacks.
  @_semantics("tarwin.context.any")
  public static func uninstall() {
    #if TARWIN_LOCK_ORDER
      validator.store(0, ordering: .releasing)
      interruptMask.store(0, ordering: .releasing)
      interruptRestore.store(0, ordering: .releasing)
    #endif
  }

  #if TARWIN_LOCK_ORDER
    // Invariant: A nonzero validator word is the pinned validator `install`
    // was promised outlives its use, and the context word was stored before
    // it from a function of this type.
    @_semantics("tarwin.context.any")
    private static func current() -> (UnsafePointer<LockOrderValidator>, Int)? {
      guard let validator = unsafe UnsafePointer<LockOrderValidator>(
        bitPattern: validator.load(ordering: .acquiring))
      else { return nil }
      let context = unsafe unsafeBitCast(
        context.load(ordering: .acquiring), to: (@convention(c) () -> Int).self)
      let index = context()
      guard index >= 0 else { return nil }
      return unsafe (validator, index)
    }

    /// Validate one entry through the installed interrupt hooks when they
    /// exist. A zero hook pair is the original unmasked contract; a nonzero
    /// pair is used only inside the validator's cold first-edge insertion
    /// path, never on its recorded-edge fast path.
    // Invariant: `validator` is the installed, pinned validator and every
    // nonzero hook word was stored by `install` from a function of the exact
    // type it is cast back to.
    @_semantics("tarwin.context.any")
    private static func validatedEnter(
      _ validator: UnsafePointer<LockOrderValidator>,
      context: Int, class lockClass: UInt16, pause: () -> Void
    ) -> LockOrderEntry {
      let interruptMaskWord = interruptMask.load(ordering: .acquiring)
      let interruptRestoreWord = interruptRestore.load(ordering: .acquiring)
      if interruptMaskWord != 0, interruptRestoreWord != 0 {
        // Invariant: as above.
        let mask = unsafe unsafeBitCast(
          interruptMaskWord, to: (@convention(c) () -> UInt64).self)
        // Invariant: as above.
        let restore = unsafe unsafeBitCast(
          interruptRestoreWord, to: (@convention(c) (UInt64) -> Void).self)
        return unsafe validator.pointee.enterInterrupts(
          context: context, class: Int(lockClass), pause: pause, mask: mask, restore: restore)
      }
      return unsafe validator.pointee.enter(context: context, class: Int(lockClass), pause: pause)
    }

    /// The validator's answer for the calling context taking `lockClass`;
    /// `.entered` when nothing validates it.
    // Invariant: `current` returned the installed, pinned validator.
    @_semantics("tarwin.context.any")
    static func enter(_ lockClass: UInt16, pause: () -> Void = {}) -> LockOrderEntry {
      guard lockClass != 0, let (validator, context) = unsafe current() else { return .entered }
      return unsafe validatedEnter(
        validator, context: context, class: lockClass, pause: pause)
    }

    /// Before a classed lock is waited for. Does not return on a violation.
    /// The result is the validator context the acquisition was recorded in,
    /// or -1 when nothing validated it. Sleeping locks keep it in their
    /// waiter nodes so a timeout or cancellation driven by another thread can
    /// remove the ungranted acquisition from the sleeping thread's stack.
    // Invariant: The report word was stored by `install` from a function of
    // this type before the validator word that made `enter` validate.
    @_semantics("tarwin.context.any")
    @discardableResult
    static func acquire(_ lockClass: UInt16, pause: () -> Void = {}) -> Int {
      // Invariant: `current` returned the installed, pinned validator.
      guard lockClass != 0, let (validator, context) = unsafe current() else { return -1 }
      // Invariant: `validator` is that pinned validator.
      switch unsafe validatedEnter(
        validator, context: context, class: lockClass, pause: pause)
      {
      case .entered: return context
      case .cycle(let held, let acquiring):
        // Invariant: The report word was stored by `install` from a function
        // of this type before the validator word that made `enter` validate.
        let report = unsafe unsafeBitCast(
          report.load(ordering: .acquiring), to: (@convention(c) (Int, Int) -> Void).self)
        report(held, acquiring)
      case .depthExceeded, .invalid: break
      }
      // `TarwinSyncDiagnostic.lockOrderCycle`; see `enterOrPanic`.
      preconditionFailure()
    }

    /// After a try-lock succeeded, before its critical section: the class is
    /// held and its nesting order is validated. The successful try did not
    /// wait, so a violation still cannot already be a deadlock; panic before
    /// the caller enters the forbidden critical section.
    // Invariant: `current` returned the installed, pinned validator.
    @_semantics("tarwin.context.any")
    static func hold(_ lockClass: UInt16, pause: () -> Void = {}) {
      guard lockClass != 0, let (validator, context) = unsafe current() else { return }
      switch unsafe validatedEnter(
        validator, context: context, class: lockClass, pause: pause)
      {
      case .entered: return
      case .cycle(let held, let acquiring):
        // Invariant: The report word was stored by `install` from a function
        // of this type before the validator word that made `hold` validate.
        let report = unsafe unsafeBitCast(
          report.load(ordering: .acquiring), to: (@convention(c) (Int, Int) -> Void).self)
        report(held, acquiring)
      case .depthExceeded, .invalid: break
      }
      preconditionFailure()
    }

    /// Hold one instance inside another instance of the same class where the
    /// composition itself proves the instance order (`AddressQueue` requeue's
    /// lower-index bucket first). No class edge exists to record for a class
    /// inside itself, but the second instance still occupies held-stack depth
    /// and constrains every acquisition below it through the outer class.
    // Invariant: `current` returned the installed, pinned validator.
    @_semantics("tarwin.context.any")
    static func holdUnordered(_ lockClass: UInt16) {
      guard lockClass != 0, let (validator, context) = unsafe current() else { return }
      guard unsafe validator.pointee.holdUnordered(context: context, class: Int(lockClass)) else {
        preconditionFailure()
      }
    }

    // Invariant: `current` returned the installed, pinned validator.
    @_semantics("tarwin.context.any")
    static func release(_ lockClass: UInt16) {
      guard lockClass != 0, let (validator, context) = unsafe current() else { return }
      // A lock taken before the validator was installed is not on the stack.
      _ = unsafe validator.pointee.leave(context: context, class: Int(lockClass))
    }

    /// Release an acquisition recorded in `context`, which need not be the
    /// calling context. This is only for a sleeping lock's ungranted waiter:
    /// the waiter node remembered where `acquire` was recorded, and the
    /// cancellation or timeout path removes exactly that acquisition after
    /// the lock's queue gate proves the waiter was not handed ownership. A
    /// granted lock is always released by its owning context with `release`.
    // Invariant: A nonzero validator word is the pinned validator `install`
    // was promised outlives its use.
    @_semantics("tarwin.context.any")
    static func release(_ lockClass: UInt16, context: Int) {
      guard lockClass != 0, context >= 0,
        let validator = unsafe UnsafePointer<LockOrderValidator>(
          bitPattern: Self.validator.load(ordering: .acquiring))
      else { return }
      _ = unsafe validator.pointee.leave(context: context, class: Int(lockClass))
    }
  #endif
}
