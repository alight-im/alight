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

/// Exact production evidence of one rung step. `produced` is the number of
/// pages the mechanism genuinely reclaimed. `atomicOvershoot` certifies how
/// many pages above the ask are part of the same indivisible terminal unit:
/// volatile discard is object-granular, so the object that crosses the page
/// assignment cannot be partly discarded. Mechanisms whose units are pages
/// leave it zero. The executor still clamps production above ask plus this
/// certified overshoot, so a defective mechanism cannot defeat pass arithmetic
/// merely by returning a large count.
public struct RungStepResult: Equatable, Sendable {
  public var produced: UInt64
  public var atomicOvershoot: UInt64

  public init(produced: UInt64, atomicOvershoot: UInt64 = 0) {
    self.produced = produced
    self.atomicOvershoot = atomicOvershoot
  }
}

/// The measured step port of one rung. It has the same serialization and
/// truthfulness contract as `RungStep`, with the atomic-unit evidence needed
/// to distinguish genuine object-granular overshoot from overreporting.
public typealias RungMeasuredStep = (_ rung: ReclaimRung, _ pages: UInt64) -> RungStepResult

/// Execute one plan in ladder order with exact mechanism production evidence.
/// The executor walks the assignments in the order the plan carries them —
/// which is the ladder's, because the planner assigns in ladder order and the
/// executor never reorders — asks each rung for no more than the deficit still
/// owed, and stops the moment the pass's goal is met: memory reclaimed beyond
/// the goal is memory compressed or written out for nothing, since every rung
/// but the first costs the owner something at the next touch. Underproduction
/// inherits down the ladder inside the same serialized pass. The ordering
/// remains strict because every cheaper rung is attempted to its whole upper
/// bound before the next mechanism is invoked; what it could not produce is
/// exactly the debt the next rung may repay.
///
/// Certified atomic overshoot counts toward the goal exactly as the memory it
/// genuinely reclaimed. Without that evidence a volatile object larger than
/// the remaining ask would be dropped and then ignored by the pass arithmetic,
/// making the same pass compress or swap additional memory even though the
/// goal had already been reached. Overshoot beyond the certified indivisible
/// unit remains clamped as mechanism-defect evidence.
public func executeMeasuredPlan(plan: ReclaimPlan, step: RungMeasuredStep) -> ReclaimOutcome {
  var outcome = ReclaimOutcome()
  var produced: UInt64 = 0
  for index in 0..<plan.count {
    if produced >= plan.goal { break }
    guard let assignment = plan.assignment(index) else { continue }
    let deficit = plan.goal - produced
    let ask = assignment.pages < deficit ? assignment.pages : deficit
    if ask == 0 { continue }
    let result = step(assignment.rung, ask)
    let certifiedLimit = ask > UInt64.max - result.atomicOvershoot
      ? UInt64.max : ask + result.atomicOvershoot
    let counted = result.produced > certifiedLimit ? certifiedLimit : result.produced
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

/// Execute one plan whose mechanisms answer only page counts. Uncertified
/// production remains capped at the ask, preserving the original defensive
/// arithmetic for mechanisms that have no indivisible multi-page unit.
public func executePlan(plan: ReclaimPlan, step: RungStep) -> ReclaimOutcome {
  executeMeasuredPlan(plan: plan) { rung, pages in
    RungStepResult(produced: step(rung, pages))
  }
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
