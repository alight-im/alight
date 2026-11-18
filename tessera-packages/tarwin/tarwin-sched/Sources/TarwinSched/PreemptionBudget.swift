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

  public init(kind: PreemptionCriticalSectionKind, enteredAt: UInt64) {
    self.kind = kind
    self.enteredAt = enteredAt
  }

  public func status(exitedAt: UInt64) -> PreemptionBudgetStatus {
    if exitedAt < enteredAt { return .nonMonotonicClock }
    return exitedAt - enteredAt > Self.limitNS ? .exceeded : .withinBudget
  }
}
