/// Shared exact-boundary search used by the freestanding §32 limit guest and
/// host-side conformance tests. It is deliberately dependency-free so the same
/// implementation can compile into an Embedded Swift guest image and into the
/// host test harness; duplicating the search would let the evidence generator
/// and its regression tests drift apart.
///
/// A limit mechanism is represented only by the operations the guest already
/// uses: admit an amount, release an amount and report the live population.
/// Amounts are normally multiples of `granule`; the final one-unit probe is
/// the deliberate exception used to prove that the first population beyond
/// the measured boundary is refused.
public struct LimitShape: Sendable {
  /// Smallest meaningful admission or release amount.
  public var granule: UInt64 = 1
  /// Largest amount one operation may move. Mechanisms that admit or release
  /// one object at a time set this to one; predicate-style limits may move in
  /// very large steps while the search retains exact boundary semantics. Even
  /// the large default remains an operation width, not a special "unbounded"
  /// value: repeating it either reaches a refusal or overflows the representable
  /// population within a small constant number of admissions.
  public var largestStep: UInt64 = 1 << 62

  public init(granule: UInt64 = 1, largestStep: UInt64 = 1 << 62) {
    self.granule = granule
    self.largestStep = largestStep
  }
}

/// Largest operation width aligned down to a whole number of mechanism
/// granules. A mechanism whose nominal operation cap is not itself a granule
/// multiple still has a usable aligned width; one below one granule is not a
/// valid limit mechanism for this engine.
public func limitAlignedLargestStep(granule: UInt64, largestStep: UInt64) -> UInt64? {
  guard granule > 0 else { return nil }
  let aligned = largestStep / granule * granule
  return aligned >= granule ? aligned : nil
}

/// The next release amount for a live population, honoring both the
/// mechanism's operation-width cap and its granule. Populations acquired only
/// in granules release in aligned chunks. A final sub-granule residue can
/// exist only when a nonconforming one-unit beyond-boundary probe succeeded;
/// it is still released rather than left behind as evidence corruption.
public func limitReleaseAmount(left: UInt64, granule: UInt64, largestStep: UInt64) -> UInt64? {
  guard left > 0, let width = limitAlignedLargestStep(
    granule: granule, largestStep: largestStep)
  else { return nil }
  var amount = min(left, width)
  amount = max(granule, amount / granule * granule)
  return amount > left ? left : amount
}

/// Whether one admission operation had exactly its reported effect. A true
/// result must move the population by the whole amount and a refusal must not
/// move it at all. The solitary actor owns the mechanism, so any other delta
/// is observable partial success rather than interpretation guesswork. The
/// observed population travels with the result: once an operation is inexact
/// the search must not keep treating the amount it merely requested as live
/// state and manufacture a boundary the mechanism never reached.
private func limitAdmissionExact(
  _ amount: UInt64, admit: (UInt64) -> Bool, population: () -> UInt64
) -> (admitted: Bool, exact: Bool, after: UInt64) {
  let before = population()
  let admitted = admit(amount)
  let after = population()
  guard after >= before else { return (admitted, false, after) }
  let delta = after &- before
  if admitted { return (true, delta == amount, after) }
  return (false, delta == 0, after)
}

/// The single-actor half of a limit measurement. This type carries only
/// observable facts; it does not know the normative boundary, which remains
/// sealed in the controller's definitions rather than embedded in the guest.
public struct SolitaryLimitMeasurement: Equatable, Sendable {
  /// Largest population observed in the measurement. For an exact admission
  /// sequence this is the largest total population the mechanism admitted; if
  /// an operation violates exactness, it remains the mechanism's observed live
  /// population and is not upgraded into a proven exact boundary.
  public var accepted: UInt64 = 0
  /// First total population the mechanism rejected, normally `accepted + 1`.
  public var rejected: UInt64 = 0
  /// Whether the mechanism ever refused instead of admitting without bound.
  public var bounded = false
  /// Whether every admission operation either moved the population by its
  /// whole amount or refused without moving it. This detects partial success
  /// during growth and interval closing, not only at the final boundary probe.
  public var admissionOperationsExact = true
  /// Whether both beyond-boundary probes were refused and changed nothing.
  public var refusalLeftStateUnchanged = false
  /// Whether every admitted amount was released successfully.
  public var released = false
  /// Whether the mechanism was empty afterwards and refused one more release.
  public var emptyAfterRelease = false

  public init() {}
}

/// Drives a monotone limit mechanism to its exact boundary as one actor.
///
/// The search first grows geometrically so huge §32 limits do not require one
/// kernel operation per unit. Growth commits only admissions that succeeded,
/// so the population never exceeds the mechanism's actual capacity. Once a
/// step is refused, the remaining interval is closed by binary search in the
/// mechanism's own admission operation. Let `T` be the committed population
/// and `high` an increment for which `T + high` is known to be refused. If a
/// smaller increment `step` is admitted, the same absolute refusal point is
/// represented at the new population by `high - step`; if it is refused,
/// `step` becomes the new upper increment. Repeating that invariant down to
/// one granule finds the exact boundary rather than the partial geometric
/// prefix. This distinction matters: a boundary such as ten must not be
/// reported as eight merely because growth committed 1+2+4 before eight was
/// first refused.
///
/// Exactness is part of the boundary proof rather than an annotation attached
/// after it. If an admission reports success but does not move the population
/// by its whole amount, or reports refusal while moving it, the search stops
/// constructing the exact interval at the population the mechanism actually
/// reports. It still records boundedness when a refusal occurred and always
/// cleans up from the mechanism's own population, including when the growth
/// phase reaches its configured step cap without a refusal. An inconclusive
/// growth phase therefore cannot leak live population into the next case, but
/// it also cannot manufacture a one-beyond rejection that was never observed.
///
/// The function never carries the expected answer. It returns what the
/// mechanism did; conformance scoring compares the measured boundary with
/// the sealed requirement.
public func measureSolitaryLimit(
  _ mechanism: LimitShape,
  unboundedSteps: UInt64,
  admit: (UInt64) -> Bool,
  release: (UInt64) -> Bool,
  population: () -> UInt64
) -> SolitaryLimitMeasurement {
  var result = SolitaryLimitMeasurement()
  guard let largestStep = limitAlignedLargestStep(
    granule: mechanism.granule, largestStep: mechanism.largestStep)
  else { return result }

  var total: UInt64 = 0
  var step = mechanism.granule
  var steps: UInt64 = 0
  var refusedStep: UInt64? = nil
  var boundaryProofIncomplete = false
  while steps < unboundedSteps {
    steps &+= 1
    let observed = limitAdmissionExact(step, admit: admit, population: population)
    if !observed.exact {
      result.admissionOperationsExact = false
      // An inexact operation has already broken the admission contract. Keep
      // only the population the mechanism actually reports and stop the
      // boundary proof here rather than treating the requested amount as
      // committed state. Even a dirty refusal remains evidence that the
      // mechanism is bounded, but it cannot identify an exact boundary.
      total = observed.after
      if !observed.admitted { result.bounded = true }
      boundaryProofIncomplete = true
      break
    }
    if observed.admitted {
      let (next, overflow) = total.addingReportingOverflow(step)
      // A mechanism cannot be judged against a population the host integer
      // representation cannot even name. Treat representation overflow as an
      // inconclusive run rather than wrapping into a false small boundary.
      guard !overflow else { boundaryProofIncomplete = true; break }
      total = next
      if step < largestStep {
        let doubled = step.multipliedReportingOverflow(by: 2)
        step = doubled.overflow
          ? largestStep
          : min(doubled.partialValue, largestStep)
      }
    } else {
      refusedStep = step
      break
    }
  }

  var boundaryFound = false
  if !boundaryProofIncomplete, let firstRefused = refusedStep {
    result.bounded = true
    // Close the interval exactly. `high` is always an increment whose addition
    // to the committed population is beyond the mechanism's capacity. Successful
    // probes are committed and subtracted from that increment; failed probes
    // narrow it directly. Every iteration reduces `high`, so the loop terminates
    // even for adversarial mechanism implementations.
    var high = firstRefused
    while high > mechanism.granule {
      let probe = max(
        mechanism.granule, (high / 2) / mechanism.granule * mechanism.granule)
      let observed = limitAdmissionExact(probe, admit: admit, population: population)
      if !observed.exact {
        result.admissionOperationsExact = false
        total = observed.after
        boundaryProofIncomplete = true
        break
      }
      if observed.admitted {
        let (next, overflow) = total.addingReportingOverflow(probe)
        guard !overflow else { boundaryProofIncomplete = true; break }
        total = next
        high &-= probe
      } else {
        high = probe
      }
    }
    boundaryFound = !boundaryProofIncomplete
  }
  result.accepted = total

  if boundaryFound {
    // One unit beyond, and one granule beyond, are both refused and neither
    // changes what is admitted. The one-unit probe is deliberately not aligned:
    // the evidence row names the first integer population beyond the boundary,
    // while the aligned probe shows that the mechanism did not merely enforce a
    // coarse bucket.
    let observedUnit = limitAdmissionExact(1, admit: admit, population: population)
    let observedGranule = limitAdmissionExact(
      mechanism.granule, admit: admit, population: population)
    if !observedUnit.exact || !observedGranule.exact {
      result.admissionOperationsExact = false
    }
    let beyondUnit = observedUnit.admitted
    let beyondGranule = observedGranule.admitted
    if !beyondUnit { result.rejected = total &+ 1 }
    result.refusalLeftStateUnchanged =
      !beyondUnit && !beyondGranule && population() == total
  }

  // Even a failing mechanism must be cleaned up honestly. Partial success in
  // an admission is itself nonconforming, and boundary arithmetic is never a
  // substitute for the live population during teardown. The solitary actor
  // owns the mechanism, so release what the mechanism actually reports,
  // observe each release's real progress and continue after partial progress
  // even though the measurement is already a failure.
  var releasedAll = true
  while true {
    let left = population()
    guard left > 0 else { break }
    guard let amount = limitReleaseAmount(
      left: left, granule: mechanism.granule, largestStep: largestStep)
    else { return result }
    let released = release(amount)
    let after = population()
    guard after <= left else {
      releasedAll = false
      break
    }
    let progress = left &- after
    if !released || progress != amount { releasedAll = false }
    if progress == 0 { break }
  }
  result.released = releasedAll
  result.emptyAfterRelease =
    releasedAll && population() == 0 && !release(mechanism.granule)
  return result
}
