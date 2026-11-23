public enum PreemptionCriticalSectionKind: UInt8, Equatable, Sendable {
  case spinlock
  case perCPU
}

public enum PreemptionBudgetStatus: Equatable, Sendable {
  case withinBudget
  case exceeded
  case nonMonotonicClock
}

/// One measured critical section on one CPU. The architecture or lock
/// implementation samples the monotonic clock at entry and exit; tracing
/// treats backwards time and every duration over 20 microseconds as a hard
/// failure. Exactly 20 microseconds does not exceed the section 12.9 bound.
public struct PreemptionCriticalSection: Equatable, Sendable {
  public static let limitNS: UInt64 = 20_000

  public let kind: PreemptionCriticalSectionKind
  public let enteredAt: UInt64

  @_semantics("tarwin.context.any")
  public init(kind: PreemptionCriticalSectionKind, enteredAt: UInt64) {
    self.kind = kind
    self.enteredAt = enteredAt
  }

  @_semantics("tarwin.context.any")
  public func status(exitedAt: UInt64) -> PreemptionBudgetStatus {
    if exitedAt < enteredAt { return .nonMonotonicClock }
    return exitedAt - enteredAt > Self.limitNS ? .exceeded : .withinBudget
  }
}

public enum PreemptionBudgetExit: Equatable, Sendable {
  case invalid
  case stillDisabled
  case closed(PreemptionBudgetStatus)
}

/// One CPU's nesting-aware preemption-off window. A spinlock nested inside a
/// per-CPU section is one continuous disabled interval; tracing checks the
/// outermost interval, not a fabricated fresh window at every nested exit.
/// Monotonic-clock failure permanently fails the monitor closed because the
/// kernel can no longer prove the 20 microsecond bound for that CPU.
public struct PreemptionBudgetMonitor: Equatable, Sendable {
  private var spinlockDepth: UInt32 = 0
  private var perCPUDepth: UInt32 = 0
  private var enteredAt: UInt64?
  private var failed = false

  @_semantics("tarwin.context.any")
  public init() {}

  /// When the open window began; nil while preemption is enabled.
  public var openedAt: UInt64? { @_semantics("tarwin.context.any") get { enteredAt } }

  /// Whether the next matched exit ends the window.
  public var closesOnNextExit: Bool {
    @_semantics("tarwin.context.any") get {
      enteredAt != nil && UInt64(spinlockDepth) + UInt64(perCPUDepth) == 1
    }
  }

  @_semantics("tarwin.context.any")
  private func depth(_ kind: PreemptionCriticalSectionKind) -> UInt32 {
    kind == .spinlock ? spinlockDepth : perCPUDepth
  }

  @_semantics("tarwin.context.any")
  private mutating func setDepth(_ kind: PreemptionCriticalSectionKind, _ value: UInt32) {
    if kind == .spinlock { spinlockDepth = value } else { perCPUDepth = value }
  }

  @_semantics("tarwin.context.any")
  public mutating func enter(_ kind: PreemptionCriticalSectionKind, at now: UInt64) -> Bool {
    guard !failed, depth(kind) != .max else { return false }
    if let start = enteredAt {
      guard now >= start else {
        failed = true
        return false
      }
    } else {
      enteredAt = now
    }
    setDepth(kind, depth(kind) + 1)
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func exit(_ kind: PreemptionCriticalSectionKind, at now: UInt64) -> PreemptionBudgetExit {
    guard !failed, depth(kind) != 0, let start = enteredAt else { return .invalid }
    guard now >= start else {
      failed = true
      return .closed(.nonMonotonicClock)
    }
    setDepth(kind, depth(kind) - 1)
    guard spinlockDepth == 0, perCPUDepth == 0 else { return .stillDisabled }
    enteredAt = nil
    return .closed(PreemptionCriticalSection(kind: kind, enteredAt: start).status(exitedAt: now))
  }
}


/// One finished preemption-off window on one CPU: what the trace carries so
/// a run can be checked against the section 12.9 bound. `kind` is the kind
/// of the section whose exit ended the window.
public struct PreemptionWindow: Equatable, Sendable {
  public let kind: PreemptionCriticalSectionKind
  public let enteredAt: UInt64
  public let exitedAt: UInt64
  public let status: PreemptionBudgetStatus

  /// Zero when the clock went backwards.
  public var length: UInt64 {
    @_semantics("tarwin.context.any") get { exitedAt >= enteredAt ? exitedAt - enteredAt : 0 }
  }

  @_semantics("tarwin.context.any")
  public init(
    kind: PreemptionCriticalSectionKind, enteredAt: UInt64, exitedAt: UInt64,
    status: PreemptionBudgetStatus
  ) {
    self.kind = kind
    self.enteredAt = enteredAt
    self.exitedAt = exitedAt
    self.status = status
  }
}

/// What masks ordinary interrupts on the executing CPU. Its two operations
/// are those of kcore's `KernelInterruptMask`, with the same nesting
/// contract, so the architecture's mask is one by an empty conformance.
public protocol PreemptionMaskSource {
  associatedtype Token

  @_semantics("tarwin.context.any")
  borrowing func maskInterrupts() -> Token

  @_semantics("tarwin.context.any")
  borrowing func restoreInterrupts(_ token: Token)
}

/// What the kernel supplies to have its preemption-off windows measured.
/// Every operation is called with interrupts masked, on the CPU whose
/// window it is.
public protocol PreemptionAccounting {
  /// The Monotonic clock in nanoseconds.
  @_semantics("tarwin.context.any")
  borrowing func now() -> UInt64

  /// Run `body` on the executing CPU's monitor.
  @_semantics("tarwin.context.any")
  borrowing func withMonitor<Result>(_ body: (inout PreemptionBudgetMonitor) -> Result) -> Result

  /// A window ended on the executing CPU. The trace records it; a window
  /// whose status is not `withinBudget` fails the run that checks the bound.
  @_semantics("tarwin.context.any")
  borrowing func closed(_ window: PreemptionWindow)
}

/// An interrupt mask that measures the time preemption stays off (section
/// 12.9). A kernel built for the tracing check gives its spin locks this
/// mask in place of the architecture's, so every lock hold opens or extends
/// the executing CPU's window, and brackets its per-CPU critical sections
/// with `enterPerCPUSection` and `leavePerCPUSection`. The clock is read
/// when a window opens and when it closes, not for a section nested in one.
/// A kernel not built for the check uses the architecture's mask and pays
/// nothing.
public struct PreemptionAccountedMask<Base: PreemptionMaskSource, Accounting: PreemptionAccounting>
{
  public typealias Token = Base.Token

  private let base: Base
  private let accounting: Accounting

  @_semantics("tarwin.context.any")
  public init(base: Base, accounting: Accounting) {
    self.base = base
    self.accounting = accounting
  }

  @_semantics("tarwin.context.any")
  private func enter(_ kind: PreemptionCriticalSectionKind) -> Token {
    let token = base.maskInterrupts()
    accounting.withMonitor { monitor in
      _ = monitor.enter(kind, at: monitor.openedAt ?? accounting.now())
    }
    return token
  }

  @_semantics("tarwin.context.any")
  private func leave(_ kind: PreemptionCriticalSectionKind, _ token: Token) {
    let window: PreemptionWindow? = accounting.withMonitor { monitor in
      guard let start = monitor.openedAt else { return nil }
      let now = monitor.closesOnNextExit ? accounting.now() : start
      guard case .closed(let status) = monitor.exit(kind, at: now) else { return nil }
      return PreemptionWindow(kind: kind, enteredAt: start, exitedAt: now, status: status)
    }
    if let window { accounting.closed(window) }
    base.restoreInterrupts(token)
  }

  /// Mask interrupts for a spin lock's critical section.
  @_semantics("tarwin.context.any")
  public func maskInterrupts() -> Token { enter(.spinlock) }

  /// Leave a spin lock's critical section and restore the mask.
  @_semantics("tarwin.context.any")
  public func restoreInterrupts(_ token: Token) { leave(.spinlock, token) }

  /// Enter a per-CPU critical section.
  @_semantics("tarwin.context.any")
  public func enterPerCPUSection() -> Token { enter(.perCPU) }

  /// Leave the per-CPU critical section `token` came from.
  @_semantics("tarwin.context.any")
  public func leavePerCPUSection(_ token: Token) { leave(.perCPU, token) }
}

extension PreemptionAccountedMask: PreemptionMaskSource {}
