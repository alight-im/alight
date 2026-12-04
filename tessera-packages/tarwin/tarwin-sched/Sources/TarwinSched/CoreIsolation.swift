/// Core scheduling (section 25.8): on CPUs vulnerable to cross-thread leaks,
/// the hardware threads of one core run threads of the same job or idle.
///
/// The sibling run queues of such a core share one `SchedulerIsolatedCore`.
/// Every selection on a sibling reads what the others execute and publishes
/// its own result before it returns, so the rule is enforced where a thread
/// is chosen, not where it was placed. A CPU whose best thread belongs to a
/// different job than a sibling executes stays idle and *holds* that thread:
/// the hold is the thread's claim on the core. Holds are honoured with the
/// precedence a single run queue gives its own threads (section 12.2): a
/// Deadline or higher-class hold takes the core at once, an equal-class hold
/// takes it at the incumbent's slice end, and a lower-class hold takes it
/// once it has waited longer than its class's starvation bound. The CPU that
/// yields grants the turn to the holder, which then runs one whole slice
/// before another ordinary hold can take the core back.
///
/// The value lives in pinned memory owned by the platform for the lifetime
/// of the attached run queues. All sibling queues and this value are
/// serialized by one lock. After any scheduler operation on a sibling, the
/// composition calls `settleIsolatedCore` so siblings that may now run, or
/// must now yield, are redispatched.
public struct SchedulerIsolatedCore {
  /// Hardware threads one core may carry.
  @_semantics("tarwin.context.any")
  public static var maximumSiblings: Int { 8 }

  struct Lane {
    var attached = false
    var running = false
    var runningJob: UInt64 = 0
    var holding = false
    var holdThread: UInt64 = 0
    var holdJob: UInt64 = 0
    var holdClass: UInt8 = 0
    var holdSince: UInt64 = 0
    var granted = false
  }

  var lanes = InlineArray<8, Lane>(repeating: Lane())
  var attachedMask: UInt8 = 0
  /// Siblings whose selection may be stale because another sibling's
  /// published state changed or because they were granted the core's turn.
  public internal(set) var unsettledMask: UInt8 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  /// Job of the thread executing on `lane`; nil when that CPU is idle.
  @_semantics("tarwin.context.any")
  public func executingJob(lane: Int) -> UInt64? {
    guard lane >= 0, lane < Self.maximumSiblings, lanes[lane].running else { return nil }
    return lanes[lane].runningJob
  }

  /// The thread `lane` keeps off the CPU for the sake of the sibling rule.
  @_semantics("tarwin.context.any")
  public func hold(lane: Int) -> SchedulerCoreHold? {
    guard lane >= 0, lane < Self.maximumSiblings, lanes[lane].holding else { return nil }
    return SchedulerCoreHold(
      thread: lanes[lane].holdThread, job: lanes[lane].holdJob,
      schedulingClass: lanes[lane].holdClass, readySince: lanes[lane].holdSince)
  }

  /// A job some other sibling executes that differs from `job`.
  @_semantics("tarwin.context.any")
  func conflictingJob(for lane: Int, job: UInt64) -> Bool {
    for other in 0..<Self.maximumSiblings where other != lane {
      if lanes[other].running, lanes[other].runningJob != job { return true }
    }
    return false
  }

  /// The hold of another job that takes the core from this CPU's choice, in
  /// a single queue's order: a Deadline hold first, then the longest-starved
  /// lower class, then the highest class with the longest wait. A weaker
  /// hold on one sibling is never masked by a stronger one elsewhere that
  /// does not itself take the core.
  @_semantics("tarwin.context.any")
  func takingHold(
    against lane: Int, job: UInt64, chosen: UInt8, continuing: Bool, protected: Bool,
    now: UInt64
  ) -> SchedulerCoreHold? {
    var best: SchedulerCoreHold?
    var bestRank = 0
    for other in 0..<Self.maximumSiblings where other != lane {
      guard let candidate = hold(lane: other), candidate.job != job,
        coreHoldTakes(
          candidate, over: chosen, continuing: continuing, protected: protected, now: now)
      else { continue }
      let rank =
        candidate.schedulingClass == SchedClass.deadline
        ? 3 : (candidate.schedulingClass < chosen ? 2 : 1)
      if let current = best {
        if rank < bestRank { continue }
        if rank == bestRank {
          if rank == 1, candidate.schedulingClass != current.schedulingClass {
            if candidate.schedulingClass < current.schedulingClass { continue }
          } else if candidate.readySince >= current.readySince {
            continue
          }
        }
      }
      best = candidate
      bestRank = rank
    }
    return best
  }

  /// Give the core's turn to every sibling holding a thread of `job`.
  @_semantics("tarwin.context.any")
  mutating func grantTurn(to job: UInt64, from lane: Int) {
    for other in 0..<Self.maximumSiblings where other != lane {
      if lanes[other].holding, lanes[other].holdJob == job {
        lanes[other].granted = true
        unsettledMask |= 1 << UInt8(other)
      }
    }
  }
}

/// A runnable thread kept off its CPU because a sibling executes another job.
public struct SchedulerCoreHold: Equatable, Sendable {
  public let thread: UInt64
  public let job: UInt64
  public let schedulingClass: UInt8
  public let readySince: UInt64
}

/// Whether a sibling's hold takes the core from this CPU's choice.
/// `continuing` means the choice is the incumbent inside its slice;
/// `protected` means that incumbent runs on a granted turn or a starvation
/// grant, which only a Deadline hold interrupts.
@_semantics("tarwin.context.any")
func coreHoldTakes(
  _ hold: SchedulerCoreHold, over chosen: UInt8, continuing: Bool, protected: Bool, now: UInt64
) -> Bool {
  if hold.schedulingClass == SchedClass.deadline {
    return chosen != SchedClass.deadline || !continuing
  }
  if chosen == SchedClass.deadline { return false }
  if continuing && protected { return false }
  if hold.schedulingClass > chosen { return true }
  if hold.schedulingClass == chosen { return !continuing }
  let bound = starvationBound(hold.schedulingClass)
  return bound != 0 && now >= hold.readySince && now - hold.readySince > bound
}

/// Redispatch the siblings of an isolated core until none is stale.
/// `siblings[lane]` is the heart attached at that lane. Each pass costs one
/// dispatch; a change on one sibling marks only the others, so the work is
/// bounded by the core's hardware threads, never by its runnable threads.
/// Returns the number of dispatches performed.
// Invariant: The caller passes a live isolated core and the hearts attached
// to it, all serialized under the scheduler composition lock. A lane is
// checked against `siblings.count` before its heart is dereferenced.
@discardableResult
@_semantics("tarwin.context.any")
public func settleIsolatedCore<Machine: SchedulerMachine & ~Copyable>(
  _ core: UnsafeMutablePointer<SchedulerIsolatedCore>,
  siblings: UnsafeBufferPointer<UnsafeMutablePointer<SchedulerHeart<Machine>>>,
  now: UInt64
) -> Int {
  var dispatches = 0
  let limit = 4 * SchedulerIsolatedCore.maximumSiblings
  while dispatches < limit {
    let pending = unsafe core.pointee.unsettledMask
    guard pending != 0 else { break }
    let lane = pending.trailingZeroBitCount
    guard lane < siblings.count else {
      unsafe core.pointee.unsettledMask &= ~(1 << UInt8(lane))
      continue
    }
    unsafe core.pointee.unsettledMask &= ~(1 << UInt8(lane))
    _ = unsafe siblings[lane].pointee.dispatch(now: now)
    dispatches += 1
  }
  return dispatches
}
