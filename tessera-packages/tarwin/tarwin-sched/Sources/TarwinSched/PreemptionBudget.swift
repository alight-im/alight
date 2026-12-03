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

