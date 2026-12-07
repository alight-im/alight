import GuestPlatform
import GuestRuntime
import GuestSuite
import KCore

// How an on-target §32 limit case measures a limit.
//
// A case never carries the number it is checking. It hands the engine a
// kernel mechanism as three operations — admit an amount, release an amount,
// report the population — and the engine drives the mechanism until it
// refuses, which is the measured limit. The controller compares that number
// with the sealed definition; a guest that printed the expected number would
// prove nothing.
//
// Each limit is measured twice: by one actor, to find the boundary and check
// that a refusal leaves the mechanism unchanged and that everything admitted
// can be released; then by every processor at once, to check that
// simultaneous users together admit exactly the same total and can release
// it. The mechanisms are kernel data structures whose callers hold a lock, so
// the actors take a kernel spin lock around each operation, as the kernel
// does.

struct LimitMeasurement {
  /// Largest total the mechanism admitted, and the first it refused.
  var accepted: UInt64 = 0
  var rejected: UInt64 = 0
  var bounded = false
  var admissionOperationsExact = true
  var refusalLeftStateUnchanged = false
  var released = false
  var emptyAfterRelease = false
  var actors = 0
  var actorsRanTogether = false
  var concurrentTotalExact = false
  var concurrentRefusedBeyond = false
  var concurrentReleased = false
  var heapRestored = false
}

// More single admissions than any §32 limit; a mechanism that is still
// admitting here has no limit.
private let unboundedSteps: UInt64 = 1 << 28

private func measureAlone(
  _ mechanism: LimitShape, admit: (UInt64) -> Bool, release: (UInt64) -> Bool,
  population: () -> UInt64, _ result: inout LimitMeasurement
) {
  // The exact search is shared with host conformance tests. Copy its
  // solitary measurement rather than duplicating boundary arithmetic here:
  // a geometric-growth approximation would make the guest certify the wrong
  // count even when the kernel mechanism itself is correct.
  let solitary = measureSolitaryLimit(
    mechanism, unboundedSteps: unboundedSteps,
    admit: admit, release: release, population: population)
  result.bounded = solitary.bounded
  result.accepted = solitary.accepted
  result.rejected = solitary.rejected
  result.admissionOperationsExact = solitary.admissionOperationsExact
  result.refusalLeftStateUnchanged = solitary.refusalLeftStateUnchanged
  result.released = solitary.released
  result.emptyAfterRelease = solitary.emptyAfterRelease
}

private func measureTogether(
  _ mechanism: LimitShape, admit: (UInt64) -> Bool, release: (UInt64) -> Bool,
  population: () -> UInt64, _ result: inout LimitMeasurement
) {
  let actors = result.actors
  guard actors >= 2, result.bounded else { return }
  let lock = RawSpinLock()
  let ready = KernelAtomicUInt32(0)
  let admissionsFinished = KernelAtomicUInt32(0)
  let probesFinished = KernelAtomicUInt32(0)
  let refusedBeyond = KernelAtomicUInt32(0)
  let releaseFailures = KernelAtomicUInt32(0)
  let claims = UnsafeMutablePointer<UInt64>.allocate(capacity: actors)
  claims.initialize(repeating: 0, count: actors)
  defer { claims.deallocate() }
  guard let largestStep = limitAlignedLargestStep(
    granule: mechanism.granule, largestStep: mechanism.largestStep)
  else { return }
  var share = result.accepted / UInt64(actors) / 16 / mechanism.granule * mechanism.granule
  if share < mechanism.granule { share = mechanism.granule }
  if share > largestStep { share = largestStep }
  let firstStep = share

  guestConcurrently(actors: actors) { index in
    // Every actor is here before any of them touches the mechanism.
    _ = ready.wrappingAddRelease(1)
    while ready.loadAcquire() < UInt32(actors) { guestRelax() }
    var step = firstStep
    var mine: UInt64 = 0
    while true {
      lock.lock(pause: guestRelax)
      let admitted = admit(step)
      lock.unlock()
      if admitted {
        mine &+= step
      } else if step == mechanism.granule {
        break
      } else {
        step = step / 2 / mechanism.granule * mechanism.granule
        if step < mechanism.granule { step = mechanism.granule }
      }
    }
    claims[index] = mine

    // Hold what was admitted until every actor has stopped admitting. Only
    // then probe one beyond the shared boundary: probing earlier would race
    // another actor's still-unfinished admissions and could make a correct
    // mechanism look overcommitted. The probe count is separate from `mine`
    // so a bad mechanism's extra admission neither inflates the measured
    // boundary nor escapes cleanup.
    _ = admissionsFinished.wrappingAddRelease(1)
    while admissionsFinished.loadAcquire() < UInt32(actors) { guestRelax() }
    lock.lock(pause: guestRelax)
    let beyond = admit(1)
    lock.unlock()
    if !beyond { _ = refusedBeyond.wrappingAddRelease(1) }

    // A refusal observed by one actor does not prove every actor observed
    // refusal. Keep the successful one-unit admissions owned per actor, wait
    // for every probe to finish, then release normal and beyond-boundary
    // admissions together.
    _ = probesFinished.wrappingAddRelease(1)
    while probesFinished.loadAcquire() < UInt32(actors) { guestRelax() }
    var left = mine
    if beyond {
      let (next, overflow) = left.addingReportingOverflow(1)
      if overflow {
        _ = releaseFailures.wrappingAddRelease(1)
      } else {
        left = next
      }
    }
    while left > 0 {
      guard let amount = limitReleaseAmount(
        left: left, granule: mechanism.granule, largestStep: largestStep)
      else {
        _ = releaseFailures.wrappingAddRelease(1)
        break
      }
      lock.lock(pause: guestRelax)
      let released = release(amount)
      lock.unlock()
      if !released {
        _ = releaseFailures.wrappingAddRelease(1)
        break
      }
      left &-= amount
    }
  }

  var total: UInt64 = 0
  var index = 0
  while index < actors {
    total &+= claims[index]
    index &+= 1
  }
  result.actorsRanTogether = ready.loadAcquire() == UInt32(actors)
  result.concurrentTotalExact = total == result.accepted
  result.concurrentRefusedBeyond = refusedBeyond.loadAcquire() == UInt32(actors)
  result.concurrentReleased =
    releaseFailures.loadAcquire() == 0 && population() == 0
    && !release(mechanism.granule)
}

/// Measures a mechanism given as its three operations. The caller owns the
/// mechanism's storage and records whether the heap came back afterwards.
func measureLimit(
  actors: Int, _ shape: LimitShape, admit: (UInt64) -> Bool, release: (UInt64) -> Bool,
  population: () -> UInt64
) -> LimitMeasurement {
  var result = LimitMeasurement()
  result.actors = actors
  measureAlone(shape, admit: admit, release: release, population: population, &result)
  measureTogether(shape, admit: admit, release: release, population: population, &result)
  return result
}

/// A mechanism that is a pure admission predicate over a running total: the
/// kernel decides whether a population may grow to `total`; the engine keeps
/// the total, as the kernel object owning such a predicate does.
func measureLimit(
  actors: Int, granule: UInt64 = 1, accepts: (UInt64) -> Bool
) -> LimitMeasurement {
  var total: UInt64 = 0
  return measureLimit(
    actors: actors, LimitShape(granule: granule),
    admit: { amount in
      let (next, overflow) = total.addingReportingOverflow(amount)
      guard !overflow, accepts(next) else { return false }
      total = next
      return true
    },
    release: { amount in
      guard amount <= total else { return false }
      total &-= amount
      return true
    },
    population: { total })
}

/// The heap's live allocation, to show a case gave back what it took.
struct HeapMark {
  private let blocks: UInt
  private let bytes: UInt
  init() {
    let live = guestHeapLive()
    blocks = live.blocks
    bytes = live.bytes
  }
  var restored: Bool {
    let live = guestHeapLive()
    return live.blocks == blocks && live.bytes == bytes
  }
}

/// The largest value a monotone kernel predicate accepts, or nil when it
/// accepts nothing or everything up to `ceiling`.
func largestAccepted(ceiling: UInt64, _ accepts: (UInt64) -> Bool) -> UInt64? {
  guard accepts(1) else { return nil }
  var low: UInt64 = 1
  var high: UInt64 = 2
  while high <= ceiling, accepts(high) {
    low = high
    high &*= 2
  }
  guard high <= ceiling else { return nil }
  while high &- low > 1 {
    let middle = low &+ (high &- low) / 2
    if accepts(middle) { low = middle } else { high = middle }
  }
  return low
}

private func verdict(_ holds: Bool, _ yes: StaticString, _ no: StaticString) -> StaticString {
  holds ? yes : no
}

private func observation(_ capture: inout Capture, _ name: StaticString, _ holds: Bool) {
  capture.text(holds ? "ok " : "FAILED ")
  capture.text(name)
  capture.byte(10)
}

private func prefix(_ context: inout CaseContext, rule: StaticString, unit: StaticString) {
  context.capture.text("tarwin-limit-health\tv3\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  context.capture.row("rule", rule)
  context.capture.row("unit", unit)
}

/// Writes a `maximum`-rule capture: the strict health prefix the controller
/// scores, then the individual observations behind each field. `extra` are
/// case-specific observations that must also hold.
func reportMaximum(
  _ context: inout CaseContext, unit: StaticString, override: Bool,
  _ result: LimitMeasurement, extra: [(StaticString, Bool)] = []
) {
  let cleanup = result.released && result.emptyAfterRelease && result.heapRestored
  let concurrentUse = result.actors == context.machineProcessors && result.actorsRanTogether
  let noOvercommit = result.concurrentTotalExact && result.concurrentRefusedBeyond
  prefix(&context, rule: "maximum", unit: unit)
  context.capture.row("boundary-accepted", result.accepted)
  context.capture.row("beyond-rejected", result.rejected)
  context.capture.row("override", override ? "exercised" : "not-applicable")
  context.capture.row("cleanup", verdict(cleanup, "complete", "incomplete"))
  context.capture.row(
    "partial-success",
    verdict(
      result.admissionOperationsExact && result.refusalLeftStateUnchanged, "none", "present"))
  context.capture.row("machine-processors", UInt64(context.machineProcessors))
  context.capture.row("concurrent-actors", UInt64(result.actors))
  context.capture.row("concurrent-use", verdict(concurrentUse, "exercised", "not-exercised"))
  context.capture.row("concurrent-overcommit", verdict(noOvercommit, "none", "present"))
  context.capture.row(
    "concurrent-cleanup", verdict(result.concurrentReleased, "complete", "incomplete"))
  context.capture.text("end\ttarwin-limit-health\n")

  observation(&context.capture, "the mechanism refused before admitting without bound", result.bounded)
  observation(
    &context.capture, "a refusal beyond the boundary left the admitted total unchanged",
    result.refusalLeftStateUnchanged)
  observation(&context.capture, "everything admitted was released", result.released)
  observation(&context.capture, "the mechanism was empty after release", result.emptyAfterRelease)
  observation(&context.capture, "the heap returned to its starting state", result.heapRestored)
  observation(&context.capture, "every machine processor ran an actor together", concurrentUse)
  observation(
    &context.capture, "concurrent actors admitted exactly the boundary in total",
    result.concurrentTotalExact)
  observation(
    &context.capture, "every concurrent actor was refused beyond the boundary",
    result.concurrentRefusedBeyond)
  observation(
    &context.capture, "concurrent actors released everything they admitted",
    result.concurrentReleased)
  var extrasHold = true
  for (name, holds) in extra {
    observation(&context.capture, name, holds)
    if !holds { extrasHold = false }
  }
  if !(result.bounded && cleanup && result.admissionOperationsExact
    && result.refusalLeftStateUnchanged && concurrentUse
    && noOvercommit && result.concurrentReleased && extrasHold)
  {
    context.markFailed()
  }
}

struct RangeMeasurement {
  var lower: UInt64 = 0
  var upper: UInt64 = 0
  var below: UInt64 = 0
  var above: UInt64 = 0
  var nonPower: UInt64 = 0
  var contiguous = false
  var onlyPowersAccepted = false
  var actors = 0
  var actorsRanTogether = false
  var actorsAgreed = false
  var heapRestored = false
}

/// Measures an inclusive power-of-two range from a kernel predicate over a
/// 32-bit count: which powers it accepts, that they are contiguous, and that
/// every count in and around the range that is not such a power is refused —
/// first alone, then with every processor sweeping the same counts at once.
func measureRange(actors: Int, accepts: (UInt32) -> Bool) -> RangeMeasurement {
  var result = RangeMeasurement()
  result.actors = actors
  let heap = HeapMark()
  var first = -1
  var last = -1
  var accepted = 0
  var shift = 0
  while shift < 32 {
    if accepts(1 << UInt32(shift)) {
      if first < 0 { first = shift }
      last = shift
      accepted &+= 1
    }
    shift &+= 1
  }
  guard first > 0, last < 31 else { return result }
  let lower = UInt32(1) << UInt32(first)
  let upper = UInt32(1) << UInt32(last)
  result.contiguous = accepted == last &- first &+ 1
  result.lower = UInt64(lower)
  result.upper = UInt64(upper)
  if !accepts(lower &- 1) { result.below = UInt64(lower) &- 1 }
  if !accepts(upper &+ 1) { result.above = UInt64(upper) &+ 1 }
  let between = lower &+ lower / 2
  if between < upper, between & (between &- 1) != 0, !accepts(between) {
    result.nonPower = UInt64(between)
  }

  // Every count from zero to twice the upper bound.
  func sweep() -> (accepted: UInt32, lowest: UInt32, highest: UInt32) {
    var count: UInt32 = 0
    var seen: UInt32 = 0
    var lowest = UInt32.max
    var highest: UInt32 = 0
    let end = upper &* 2
    while count <= end {
      if accepts(count) {
        seen &+= 1
        if count < lowest { lowest = count }
        if count > highest { highest = count }
      }
      count &+= 1
    }
    return (seen, lowest, highest)
  }
  let alone = sweep()
  result.onlyPowersAccepted =
    alone.accepted == UInt32(accepted) && alone.lowest == lower && alone.highest == upper

  if actors >= 2 {
    let ready = KernelAtomicUInt32(0)
    let agreed = KernelAtomicUInt32(0)
    guestConcurrently(actors: actors) { _ in
      _ = ready.wrappingAddRelease(1)
      while ready.loadAcquire() < UInt32(actors) { guestRelax() }
      let mine = sweep()
      if mine.accepted == alone.accepted, mine.lowest == alone.lowest,
        mine.highest == alone.highest
      {
        _ = agreed.wrappingAddRelease(1)
      }
    }
    result.actorsRanTogether = ready.loadAcquire() == UInt32(actors)
    result.actorsAgreed = agreed.loadAcquire() == UInt32(actors)
  }
  result.heapRestored = heap.restored
  return result
}

func reportRange(_ context: inout CaseContext, unit: StaticString, _ result: RangeMeasurement) {
  let exact = result.contiguous && result.onlyPowersAccepted
  let concurrentUse = result.actors == context.machineProcessors && result.actorsRanTogether
  prefix(&context, rule: "inclusive-power-of-two-range", unit: unit)
  context.capture.row("lower-boundary-accepted", result.lower)
  context.capture.row("upper-boundary-accepted", result.upper)
  context.capture.row("below-range-rejected", result.below)
  context.capture.row("above-range-rejected", result.above)
  context.capture.row("non-power-rejected", result.nonPower)
  context.capture.row("override", "not-applicable")
  context.capture.row("cleanup", verdict(result.heapRestored, "complete", "incomplete"))
  context.capture.row("partial-success", verdict(exact, "none", "present"))
  context.capture.row("machine-processors", UInt64(context.machineProcessors))
  context.capture.row("concurrent-actors", UInt64(result.actors))
  context.capture.row("concurrent-use", verdict(concurrentUse, "exercised", "not-exercised"))
  context.capture.row("concurrent-overcommit", verdict(result.actorsAgreed, "none", "present"))
  context.capture.row(
    "concurrent-cleanup", verdict(result.heapRestored, "complete", "incomplete"))
  context.capture.text("end\ttarwin-limit-health\n")

  observation(&context.capture, "the accepted powers of two are contiguous", result.contiguous)
  observation(
    &context.capture, "no other count up to twice the upper bound is accepted",
    result.onlyPowersAccepted)
  observation(&context.capture, "the heap returned to its starting state", result.heapRestored)
  observation(&context.capture, "every machine processor ran an actor together", concurrentUse)
  observation(
    &context.capture, "every concurrent actor saw the same accepted set", result.actorsAgreed)
  if !(exact && result.heapRestored && concurrentUse && result.actorsAgreed) {
    context.markFailed()
  }
}
