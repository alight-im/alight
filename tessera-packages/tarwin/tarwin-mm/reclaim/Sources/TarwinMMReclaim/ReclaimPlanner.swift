import KCore
import TarwinMM

// The reclamation planner in depth (decision RC-012): what one pass of the
// pressure thread does, decided before it is done. tarwin-mm owns the
// mechanisms — unmapping a volatile page, evicting a clean file page,
// compressing a cold one, writing a frame to swap — and the ladder owns the
// ordering; the planner is the join: given the machine's free-memory state
// and the availability snapshot of every rung, it produces a bounded plan
// of how many pages each rung must produce, in the order they must produce
// them, so the executor walks the plan and nothing scans, reconsiders or
// improvises under the memory lock.

/// One rung's assignment in a plan: the rung and the number of pages it
/// must produce in this pass. The executor attempts exactly these, in array
/// order, and stops early only when the pass's goal is met.
public struct RungAssignment: Equatable, Sendable {
  public let rung: ReclaimRung
  public let pages: UInt64

  public init(rung: ReclaimRung, pages: UInt64) {
    self.rung = rung
    self.pages = pages
  }
}

/// A bounded reclamation plan: the goal of the pass and up to four rung
/// assignments, one per productive rung, in ladder order. Fixed-size inline
/// storage — a plan is built and consumed on the pressure thread's stack
/// and never allocates.
public struct ReclaimPlan: Sendable {
  /// Pages the pass must produce in total before it may stop.
  public internal(set) var goal: UInt64 = 0
  public private(set) var count: Int = 0
  private var assignments = InlineArray<4, RungAssignment>(repeating: RungAssignment(rung: .exhausted, pages: 0))

  public init() {}

  public mutating func assign(rung: ReclaimRung, pages: UInt64) {
    if count >= 4 || pages == 0 { return }
    assignments[count] = RungAssignment(rung: rung, pages: pages)
    count += 1
  }

  public func assignment(_ index: Int) -> RungAssignment? {
    guard index >= 0 && index < count else { return nil }
    return assignments[index]
  }
}

/// How a pass divides its goal among the rungs (decision RC-013): every
/// rung is asked for the full remaining goal, capped at what it can
/// produce, before the next rung is asked at all. The ladder is strict —
/// purging a volatile page is always cheaper than compressing an anonymous
/// one, so a pass never compresses while purgeable memory it was assigned
/// remains — but the plan still assigns lower rungs their share, because
/// the executor's attempts are best-effort: a purgeable object may survive
/// pinned, and the pass must not stall short of its goal for it. What a
/// rung cannot produce, the next rung inherits.
public func planReclaimPass(
  goal: UInt64, availability: ReclaimAvailability
) -> ReclaimPlan {
  var plan = ReclaimPlan()
  plan.goal = goal
  if goal == 0 { return plan }
  var remaining = goal
  if availability.purgeVolatile.candidates != 0 {
    let ask = remaining < availability.purgeVolatile.candidates
      ? remaining : availability.purgeVolatile.candidates
    plan.assign(rung: .purgeVolatile, pages: ask)
    remaining = remaining > ask ? remaining - ask : 0
  }
  if remaining != 0 && availability.evictCleanFile.candidates != 0 {
    let ask = remaining < availability.evictCleanFile.candidates
      ? remaining : availability.evictCleanFile.candidates
    plan.assign(rung: .evictCleanFile, pages: ask)
    remaining = remaining > ask ? remaining - ask : 0
  }
  if remaining != 0 && availability.compressAnonymous.candidates != 0 {
    let ask = remaining < availability.compressAnonymous.candidates
      ? remaining : availability.compressAnonymous.candidates
    plan.assign(rung: .compressAnonymous, pages: ask)
    remaining = remaining > ask ? remaining - ask : 0
  }
  if remaining != 0 && availability.swapEnabled && availability.swapCompressed.candidates != 0 {
    let ask = remaining < availability.swapCompressed.candidates
      ? remaining : availability.swapCompressed.candidates
    plan.assign(rung: .swapCompressed, pages: ask)
    remaining = remaining > ask ? remaining - ask : 0
  }
  return plan
}

/// What a finished pass reports: pages each rung actually produced.
public struct ReclaimOutcome: Equatable, Sendable {
  public var purged: UInt64 = 0
  public var evicted: UInt64 = 0
  public var compressed: UInt64 = 0
  public var swapped: UInt64 = 0

  public init() {}

  public var produced: UInt64 { purged + evicted + compressed + swapped }
}

/// The escalation decision in depth, after one pass (section 13.10 rule 3):
/// jetsam when the pass could not keep free memory above the critical
/// threshold *and* no rung has anything left to give. A pass that produced
/// little because the rungs are empty is the exact condition the rule
/// names — "when reclamation cannot keep free memory above the critical
/// threshold" — while a pass that produced little because pinned pages or
/// in-flight compression blocked it is retried: the means exist, and
/// killing a process whose memory the rungs could still free would be the
/// kernel terminating what it could have reclaimed.
public enum EscalationDecision: Equatable, Sendable {
  /// Free memory is at or above the critical line, or the pass produced
  /// enough: keep reclaiming.
  case keepReclaiming
  /// The rungs are exhausted and memory is still critical: terminate the
  /// victim jetsam selects, then measure again.
  case escalateToJetsam
}

public func escalationAfterPass(
  freePages: UInt64,
  watermarks: ReclaimWatermarks,
  availability: ReclaimAvailability
) -> EscalationDecision {
  if freePages > watermarks.critical { return .keepReclaiming }
  if reclamationExhausted(availability) { return .escalateToJetsam }
  return .keepReclaiming
}

/// The pressure-thread pass in full: the one composition every part of this
/// package serves. Given the machine state, it answers (a) whether an aging
/// epoch runs this pass, (b) the pressure level to signal, and (c) the
/// bounded plan to execute — or, with no goal and no pressure, nothing at
/// all, which is the steady state of a machine with memory to spare and the
/// reason the idle machine pays nothing for any of this.
public struct PassDecision: Sendable {
  public var runAgingEpoch: Bool
  public var signal: MemoryPressureLevel?
  public var plan: ReclaimPlan
  public var escalation: EscalationDecision

  public init(
    runAgingEpoch: Bool, signal: MemoryPressureLevel?, plan: ReclaimPlan,
    escalation: EscalationDecision
  ) {
    self.runAgingEpoch = runAgingEpoch
    self.signal = signal
    self.plan = plan
    self.escalation = escalation
  }
}

public func decidePass(
  clock: inout AgingClock,
  freePages: UInt64,
  watermarks: ReclaimWatermarks,
  availability: ReclaimAvailability
) -> PassDecision {
  let aged = clock.advance(freePages: freePages, watermarks: watermarks)
  let level = pressureLevel(freePages: freePages, watermarks: watermarks)
  let goal = reclaimGoal(freePages: freePages, watermarks: watermarks)
  let plan = planReclaimPass(goal: goal, availability: availability)
  let escalation = escalationAfterPass(
    freePages: freePages, watermarks: watermarks, availability: availability)
  return PassDecision(
    runAgingEpoch: aged, signal: level, plan: plan, escalation: escalation)
}
