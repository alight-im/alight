// The restart budget of DeviceKit.md section 8.5.4: the first restart is
// immediate, the next after 100 ms, then 1 s, then 10 s; after five failures
// within ten minutes the node becomes Failed and the manager tries the next
// matching driver.

public enum RestartVerdict: Equatable, Sendable {
  /// The replacement may start after this many milliseconds of backoff
  /// measured from the failure.
  case restart(afterMilliseconds: UInt64)
  /// The budget is exhausted: the node becomes `Failed`, its family
  /// endpoints report `DeviceUnavailable` and the next candidate is tried.
  case exhausted
}

/// Per-node restart accounting. Times are milliseconds on the manager's
/// monotonic clock; the budget never depends on wall time.
public struct RestartBudget: Equatable, Sendable {
  /// The backoff ladder of section 8.5.4 in milliseconds, indexed by the
  /// restart ordinal (first restart immediate).
  public static let backoff: [UInt64] = [0, 100, 1_000, 10_000]
  /// Five failures inside this window exhaust the budget.
  public static let windowMilliseconds: UInt64 = 600_000
  public static let maximumFailures = 5

  /// Monotonic millisecond stamps of the failures in the current window,
  /// oldest first.
  public private(set) var failures: [UInt64] = []

  public init() {}

  /// Record one failure at `now` and decide. Stamps older than the window
  /// are forgotten first: a driver that has been stable for ten minutes
  /// gets its full budget back.
  public mutating func recordFailure(at now: UInt64) -> RestartVerdict {
    failures = failures.filter { now &- $0 < Self.windowMilliseconds }
    failures.append(now)
    if failures.count >= Self.maximumFailures {
      return .exhausted
    }
    let ordinal = failures.count - 1
    let delay = Self.backoff[min(ordinal, Self.backoff.count - 1)]
    return .restart(afterMilliseconds: delay)
  }

  /// The number of failures the node has used inside the current budget
  /// window. This backoff evidence is deliberately not the diagnostic
  /// restart count of section 21.4, which does not decay with time.
  public var count: Int { failures.count }

  /// A successful bind after a restart does not erase history: only the
  /// ten-minute window does. Reset happens explicitly when the node is
  /// unbound or its driver version changes and the restart-state region is
  /// zeroed (section 8.5.2).
  public mutating func reset() {
    failures.removeAll()
  }
}
