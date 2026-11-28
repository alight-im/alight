import KCore
import TarwinMM

// The plan executor in depth (decision RC-014). The planner decides what a
// pass owes each rung; the executor is the only place the pass's ordering,
/// boundedness and early stopping are enforced while the work is done. It
// knows nothing of mechanisms: for each rung it invokes the composition's
// step port, a closure that reclaims up to the assigned number of pages and
// answers how many it actually produced. Everything the executor enforces
// it enforces exactly once, here, so no mechanism can reorder, overrun or
// double-count the pass.

/// The step port of one rung: reclaim up to `pages` pages of the rung's
/// class, answering the number actually produced. Ports never sleep with
/// the memory lock held and never report pages they did not free; a rung
/// that cannot start (its mechanism is busy, its candidates pinned) answers
/// zero rather than blocking the pass.
public typealias RungStep = (_ rung: ReclaimRung, _ pages: UInt64) -> UInt64

/// Execute one plan in ladder order. The executor walks the assignments in
/// the order the plan carries them — which is the ladder's, because the
/// planner assigns in ladder order and the executor never reorders — asks
/// each rung for no more than the deficit still owed, and stops the moment
/// the pass's goal is met: memory reclaimed beyond the goal is memory
/// compressed or written out for nothing, since every rung but the first
/// costs the owner something at the next touch. Underproduction inherits
/// down the ladder inside the same serialized pass. The ordering remains
/// strict because every cheaper rung is attempted to its whole upper bound
/// before the next mechanism is invoked; what it could not produce is
/// exactly the debt the next rung may repay.
public func executePlan(plan: ReclaimPlan, step: RungStep) -> ReclaimOutcome {
  var outcome = ReclaimOutcome()
  var produced: UInt64 = 0
  for index in 0..<plan.count {
    if produced >= plan.goal { break }
    guard let assignment = plan.assignment(index) else { continue }
    let deficit = plan.goal - produced
    let ask = assignment.pages < deficit ? assignment.pages : deficit
    if ask == 0 { continue }
    let got = step(assignment.rung, ask)
    // A step may never report more than it was asked for; if a mechanism
    // does, the pass counts only the ask, because over-production
    // accounting would let a buggy mechanism silently overshoot the goal
    // arithmetic every other part of the pass relies on.
    let counted = got > ask ? ask : got
    switch assignment.rung {
    case .purgeVolatile: outcome.purged += counted
    case .evictCleanFile: outcome.evicted += counted
    case .compressAnonymous: outcome.compressed += counted
    case .swapCompressed: outcome.swapped += counted
    case .exhausted: break
    }
    produced += counted
  }
  return outcome
}

/// The sweep of the purgeable rung in depth (section 13.8, decision
/// RC-015): how many volatile pages one sweep attempt covers. Volatile
/// pages cost nothing but a re-creation when wrong, so the sweep always
/// covers the whole assignment in one pass over the purgeable index —
/// unlike compression, there is no write-out cost to amortize and no reason
/// to slice the work. What the sweep must respect is pinning: a pinned
/// volatile page is memory in use by a device or a copy, and dropping it
/// corrupts the user it was pinned for, so the sweep skips pinned pages
/// exactly as tarwin-mm's PurgeState already decides and counts only what
/// it actually discarded.
public func purgeSweepPages(assigned: UInt64, volatileCandidates: UInt64) -> UInt64 {
  return assigned < volatileCandidates ? assigned : volatileCandidates
}

/// The compression rung's batch in depth (decision RC-016): compression of
/// one page is fast enough — LZ4 at memory speed — that the rung produces
/// its whole assignment in one step, but the composition's scratch is one
/// frame per step, so the executor-side batching is the mechanism's own
/// loop. What this layer fixes is the *ordering inside the batch*: coldest
/// first, frozen processes before unfrozen at equal coldness (section
/// 11.1's first-in-line rule), because a batch cut short must have taken
/// the coldest memory there was, not the handiest.
public struct CompressionOrder: Equatable, Sendable {
  public let age: UInt8
  public let frozen: Bool

  public init(age: UInt8, frozen: Bool) {
    self.age = age
    self.frozen = frozen
  }
}

/// True when `a` compresses before `b` in one batch: colder first — the
/// smaller age, since coldness is a low age — then frozen before unfrozen
/// at equal age.
public func compressesBefore(_ a: CompressionOrder, _ b: CompressionOrder) -> Bool {
  if a.age != b.age { return a.age < b.age }
  return a.frozen && !b.frozen
}
