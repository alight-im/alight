import TarwinMM

// Pressure-pass execution in depth. The planner and executor are deliberately
// small, but their ordering is itself a memory-correctness rule: an aging
// epoch changes which pages are cold, so the availability snapshot and plan
// of that same pass must be taken after it; jetsam is the state after
// reclamation has had its bounded chance, so exhaustion must be judged from
// availability refreshed after execution when free memory is still critical.
// This file is the one composition that enforces both orderings. Keeping them
// here prevents the two pressure failures the split pieces invite: planning
// from pre-aging evidence and killing a process because the pre-pass snapshot
// still counted memory the pass had just reclaimed.

/// What one ordered pressure-thread pass did. The plan and outcome are the
/// exact bounded work decided and produced; `freePagesAfter` is the caller's
/// post-pass allocator evidence, not an estimate made here from mechanism
/// reports. Compression and swap can change where memory resides as well as
/// the ordinary free count, so only the composition's allocator-facing count
/// may decide whether the critical line is still crossed.
public struct ReclaimPassReport: Sendable {
  /// Whether the aging clock opened an epoch and `runAgingEpoch` executed.
  public var ranAgingEpoch: Bool
  /// Pressure level derived from the free-memory state that began the pass.
  public var signal: MemoryPressureLevel?
  /// The bounded plan made from post-aging availability.
  public var plan: ReclaimPlan
  /// Pages every rung actually produced, counted by `executePlan`.
  public var outcome: ReclaimOutcome
  /// Free pages measured after the bounded work. For an idle pass with no
  /// goal this is the beginning count: nothing in the pass could have changed
  /// it under the caller's memory serialization.
  public var freePagesAfter: UInt64
  /// The post-pass escalation decision. It uses refreshed availability when
  /// memory remains critical, so memory reclaimed to exhaustion can escalate
  /// while a still-present but blocked mechanism cannot.
  public var escalation: EscalationDecision

  public init(
    ranAgingEpoch: Bool, signal: MemoryPressureLevel?, plan: ReclaimPlan,
    outcome: ReclaimOutcome, freePagesAfter: UInt64, escalation: EscalationDecision
  ) {
    self.ranAgingEpoch = ranAgingEpoch
    self.signal = signal
    self.plan = plan
    self.outcome = outcome
    self.freePagesAfter = freePagesAfter
    self.escalation = escalation
  }
}

/// Execute one complete pressure-thread pass in correctness order.
///
/// Ordering contract:
///
/// 1. the aging clock is advanced, and an open epoch executes first;
/// 2. availability is snapshotted after that aging work and the plan is made
///    from exactly that snapshot;
/// 3. `executePlan` attempts the rungs in ladder order with underproduction
///    inheritance;
/// 4. free memory is measured after the work;
/// 5. when that measurement is still at or below critical, availability is
///    snapshotted again before `escalationAfterPass` decides whether the
///    means of reclamation are truly exhausted.
///
/// The closures are non-escaping serialized ports into the caller's memory
/// owner. `availability` must be constant-time or bounded by the fixed pool
/// segment count; `runAgingEpoch` is the resident and compressed aging join;
/// `measureFreePages` reads the allocator's current count; and `step` is the
/// mechanism port of `executePlan`. None may re-enter this pass. Availability
/// is deliberately a closure rather than a value because both correct read
/// points matter: passing one value would re-create either the pre-aging plan
/// or the stale pre-pass escalation this composition exists to prevent.
///
/// An idle pass performs no availability or measurement work. Aging still
/// runs when the clock opens an epoch, because coldness must continue to
/// decay for memory that already exists, but a machine above its target owes
/// no reclamation and section 13.10's idle state otherwise pays nothing.
public func executeMeasuredReclaimPass(
  clock: inout AgingClock,
  freePages: UInt64,
  watermarks: ReclaimWatermarks,
  availability: () -> ReclaimAvailability,
  runAgingEpoch: () -> Void,
  measureFreePages: () -> UInt64,
  step: RungMeasuredStep
) -> ReclaimPassReport {
  let aged = clock.advance(freePages: freePages, watermarks: watermarks)
  if aged { runAgingEpoch() }

  let signal = pressureLevel(freePages: freePages, watermarks: watermarks)
  let goal = reclaimGoal(freePages: freePages, watermarks: watermarks)
  var passAvailability = ReclaimAvailability(
    purgeVolatile: RungState(candidates: 0), evictCleanFile: RungState(candidates: 0),
    compressAnonymous: RungState(candidates: 0), swapCompressed: RungState(candidates: 0),
    swapEnabled: false)
  if goal != 0 { passAvailability = availability() }
  let plan = planReclaimPass(goal: goal, availability: passAvailability)

  var outcome = ReclaimOutcome()
  var freePagesAfter = freePages
  var escalationAvailability = passAvailability
  if plan.count != 0 {
    outcome = executeMeasuredPlan(plan: plan, step: step)
    freePagesAfter = measureFreePages()
    if freePagesAfter <= watermarks.critical {
      escalationAvailability = availability()
    }
  }
  let escalation = escalationAfterPass(
    freePages: freePagesAfter, watermarks: watermarks, availability: escalationAvailability)
  return ReclaimPassReport(
    ranAgingEpoch: aged, signal: signal, plan: plan, outcome: outcome,
    freePagesAfter: freePagesAfter, escalation: escalation)
}

/// Execute one complete pressure-thread pass whose mechanisms answer only
/// page counts. The measured form is the production composition for volatile
/// purge because object-granular discard can truthfully cross a page
/// assignment; this compatibility form keeps uncertified production clamped
/// to that assignment.
public func executeReclaimPass(
  clock: inout AgingClock,
  freePages: UInt64,
  watermarks: ReclaimWatermarks,
  availability: () -> ReclaimAvailability,
  runAgingEpoch: () -> Void,
  measureFreePages: () -> UInt64,
  step: RungStep
) -> ReclaimPassReport {
  executeMeasuredReclaimPass(
    clock: &clock, freePages: freePages, watermarks: watermarks,
    availability: availability, runAgingEpoch: runAgingEpoch,
    measureFreePages: measureFreePages
  ) { rung, pages in
    RungStepResult(produced: step(rung, pages))
  }
}
