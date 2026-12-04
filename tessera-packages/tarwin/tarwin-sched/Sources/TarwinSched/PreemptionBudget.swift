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

/// Why one completion record is not usable section 12.9 trace evidence.
/// Ordering is per CPU: windows on different CPUs may overlap, while two
/// windows completed by one CPU may not.
public enum PreemptionTraceRejection: Equatable, Sendable {
  /// The processor is outside the checker a composition declared.
  case unknownCPU
  /// The completion reaches the checker before an earlier completion on the
  /// same CPU did. The per-CPU trace source is corrupt or not ordered.
  case outOfOrder
  /// The window's execution interval intersects the previous window's on
  /// the same CPU. One processor cannot execute two preemption-off windows
  /// at once, so the records cannot both describe real execution.
  case overlapping
}

/// The verdict of a traced run. `windows` is evidence coverage, not a pass
/// requirement: an empty trace violates no bound by itself. The verdict is
/// false when any completion exceeded 20 microseconds, its clock ran
/// backwards, it names a CPU outside the trace, or the same-CPU completion
/// order itself is impossible.
public struct PreemptionTraceVerdict: Equatable, Sendable {
  public let windows: UInt64
  public let overBudget: UInt64
  public let nonMonotonicClock: UInt64
  public let outOfOrder: UInt64
  public let overlapping: UInt64
  public let unknownCPUs: UInt64
  public let longestWindow: UInt64

  @_semantics("tarwin.context.any")
  public var passes: Bool {
    overBudget == 0 && nonMonotonicClock == 0 && outOfOrder == 0 && overlapping == 0
      && unknownCPUs == 0
  }

  @_semantics("tarwin.context.any")
  public init(
    windows: UInt64, overBudget: UInt64, nonMonotonicClock: UInt64,
    outOfOrder: UInt64, overlapping: UInt64, unknownCPUs: UInt64, longestWindow: UInt64
  ) {
    self.windows = windows
    self.overBudget = overBudget
    self.nonMonotonicClock = nonMonotonicClock
    self.outOfOrder = outOfOrder
    self.overlapping = overlapping
    self.unknownCPUs = unknownCPUs
    self.longestWindow = longestWindow
  }
}

/// Per-CPU ordering state of `PreemptionTraceChecker`. The checker owns the
/// storage for its whole lifetime and reinitializes it at construction.
public struct PreemptionTraceCPUState {
  fileprivate var lastEnteredAt: UInt64 = 0
  fileprivate var lastExitedAt: UInt64 = 0
  fileprivate var hasWindow = false

  @_semantics("tarwin.context.any")
  public init() {}
}

/// The fixed-storage checker of the continuous-integration preemption trace
/// (section 12.9). Every traced completion is recorded in constant time; the
/// verdict is maintained incrementally rather than by scanning the run. The
/// source must preserve completion order within each per-CPU ring or stream,
/// but may interleave CPUs arbitrarily: ordering is checked independently
/// for every processor.
///
/// This type is the sink a composition gives `PreemptionAccounting.closed`.
/// It deliberately does not panic or stop the traced kernel: the run first
/// collects all evidence, and the host-side gate fails on `verdict.passes`.
@safe
public struct PreemptionTraceChecker: ~Copyable {
  /// Most CPUs a checker may cover: the machine-wide limit of section 32.
  @_semantics("tarwin.context.any")
  public static var maximumCPUs: Int { 4_096 }

  private let cpus: UnsafeMutableBufferPointer<PreemptionTraceCPUState>
  private var windows: UInt64 = 0
  private var overBudget: UInt64 = 0
  private var nonMonotonicClock: UInt64 = 0
  private var outOfOrder: UInt64 = 0
  private var overlapping: UInt64 = 0
  private var unknownCPUs: UInt64 = 0
  private var longestWindow: UInt64 = 0

  /// Construct over pinned state for exactly the processors the composition
  /// can name. The buffer's length is the CPU count: the checker never
  /// allocates or grows during a tracing run.
  // Invariant: stores the caller's buffer only after checking it is
  // non-empty and within the architectural machine limit, then initializes
  // every element through the buffer's own indices. The caller of this
  // `@unsafe` initializer vouches that the storage is pinned and exclusively
  // the checker's for its lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(storage: UnsafeMutableBufferPointer<PreemptionTraceCPUState>) {
    guard !storage.isEmpty, storage.count <= Self.maximumCPUs else { return nil }
    unsafe cpus = unsafe storage
    for index in storage.indices { unsafe cpus[index] = PreemptionTraceCPUState() }
  }

  /// The current verdict, maintained incrementally by `record`.
  @_semantics("tarwin.context.any")
  public var verdict: PreemptionTraceVerdict {
    PreemptionTraceVerdict(
      windows: windows, overBudget: overBudget, nonMonotonicClock: nonMonotonicClock,
      outOfOrder: outOfOrder, overlapping: overlapping, unknownCPUs: unknownCPUs,
      longestWindow: longestWindow)
  }

  /// Record one completed preemption-off window. Returns the rejection for
  /// a window whose processor the checker does not cover or whose completion
  /// ordering is impossible, nil for accepted ordering. Even a rejected
  /// record is counted in the verdict: dropping it would make corrupt
  /// evidence indistinguishable from a clean run.
  // Invariant: `cpus` is the pinned, exclusively held storage the `@unsafe`
  // initializer took. `cpu` is checked against `cpus.indices` before any
  // element access.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func record(_ window: PreemptionWindow, on cpu: Int) -> PreemptionTraceRejection? {
    guard unsafe cpus.indices.contains(cpu) else {
      unknownCPUs &+= 1
      return .unknownCPU
    }
    windows &+= 1
    longestWindow = max(longestWindow, window.length)
    switch window.status {
    case .withinBudget: break
    case .exceeded: overBudget &+= 1
    case .nonMonotonicClock: nonMonotonicClock &+= 1
    }
    var rejection: PreemptionTraceRejection? = nil
    if unsafe cpus[cpu].hasWindow {
      let lastEntered = unsafe cpus[cpu].lastEnteredAt
      let lastExited = unsafe cpus[cpu].lastExitedAt
      if window.exitedAt < lastExited {
        outOfOrder &+= 1
        rejection = .outOfOrder
      }
      if window.enteredAt < lastExited && window.exitedAt > lastEntered {
        overlapping &+= 1
        rejection = .overlapping
      }
      if window.exitedAt >= lastExited {
        unsafe cpus[cpu].lastEnteredAt = window.enteredAt
        unsafe cpus[cpu].lastExitedAt = window.exitedAt
      }
    } else {
      unsafe cpus[cpu].hasWindow = true
      unsafe cpus[cpu].lastEnteredAt = window.enteredAt
      unsafe cpus[cpu].lastExitedAt = window.exitedAt
    }
    return rejection
  }
}
