/// Per-CPU idle-duration predictor used by the section 12.7 idle governor.
///
/// The governor's hard upper bound is the next programmed wake: a timer that
/// is already armed will end the idle interval then even when history is
/// longer. Interrupt-driven wakes have no such upper-bound evidence, so the
/// predictor keeps an exponentially weighted moving average of completed idle
/// residencies on this CPU. The average is exact integer arithmetic with the
/// same quarter-weight update as work-interval estimation: upward movement is
/// rounded upward, downward movement downward, so a rising estimate never
/// stalls below the input by accumulated truncation.
///
/// This type is deliberately small and allocation-free. One value lives in
/// each `SchedulerHeart`; no global history is shared across CPUs because
/// interrupt affinity, resident classes and timer ownership are per-CPU
/// facts. A CPU with no completed sample falls back to the programmed-wake
/// horizon alone.
public struct SchedulerIdlePredictor: Equatable, Sendable {
  private var estimateNS: UInt64?
  public private(set) var completedIntervals: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  /// The current history estimate before applying the next programmed wake
  /// as an upper bound. Nil means the CPU has no completed idle residency.
  @_semantics("tarwin.context.any")
  public var historyEstimateNS: UInt64? { estimateNS }

  /// Record one completed idle residency. Zero-length residencies are real
  /// evidence of immediate interrupt pressure and pull the estimate down.
  /// Saturating the count is harmless: the count is diagnostic evidence, not
  /// a weighted term in the estimate.
  @_semantics("tarwin.context.any")
  public mutating func recordIdleResidency(_ durationNS: UInt64) {
    completedIntervals = completedIntervals == .max ? .max : completedIntervals + 1
    guard let old = estimateNS else {
      estimateNS = durationNS
      return
    }
    if durationNS >= old {
      let delta = durationNS - old
      estimateNS = old + delta / 4 + (delta % 4 != 0 ? 1 : 0)
    } else {
      estimateNS = old - (old - durationNS) / 4
    }
  }

  /// Predict the next idle interval. `nextWakeAt` remains authoritative as
  /// the hard upper bound: history can shorten the prediction because
  /// interrupts usually arrive earlier, but it can never lengthen it past a
  /// wake the kernel has already programmed. A monotonic clock edge at or
  /// before `now` predicts no idle time.
  @_semantics("tarwin.context.any")
  public func predictedIdleDuration(now: UInt64, nextWakeAt: UInt64?) -> UInt64 {
    let horizon = TarwinSched.predictedIdleDuration(now: now, nextWakeAt: nextWakeAt)
    guard let estimateNS else { return horizon }
    return min(estimateNS, horizon)
  }
}
