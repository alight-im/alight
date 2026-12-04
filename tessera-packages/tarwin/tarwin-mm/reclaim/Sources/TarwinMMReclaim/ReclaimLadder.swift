import KCore
import TarwinMM

// Tarwin section 13.10 rule 3 names the reclamation means in order —
// purging, compression, swap where allowed — before jetsam. This file fixes
// the exact ladder in depth (decision RC-001): every rung the pressure
// thread tries, in the order it tries them, and the escalation to jetsam
// when no rung can produce memory. Clean file pages sit between purging and
// compression: the file cache is unified with memory objects (section 13.3),
// a clean page costs exactly one re-read from storage and compression of an
// anonymous page costs a decompression on the next touch forever after, so
// cheapest-first serves the least memory last.

/// One rung of the reclamation ladder. The numeric order is the escalation
/// order: lower rungs are always tried before higher ones.
public enum ReclaimRung: UInt8, Equatable, Sendable {
  /// Volatile purgeable objects whose pages may be discarded (section 13.8).
  case purgeVolatile = 0
  /// Clean file-backed pages of the unified cache, dropped for a re-read.
  case evictCleanFile = 1
  /// Cold anonymous pages compressed into the pool in RAM (section 13.6).
  case compressAnonymous = 2
  /// The pool's coldest segments written to encrypted swap (section 13.7).
  case swapCompressed = 3
  /// No rung can produce memory; the pressure thread hands off to jetsam.
  case exhausted = 4
}

/// What one pass of the pressure thread found on each rung. `candidates` is
/// the number of pages the rung could reclaim right now; a rung with zero
/// candidates is skipped without cost.
public struct RungState: Equatable, Sendable {
  public var candidates: UInt64

  public init(candidates: UInt64) {
    self.candidates = candidates
  }
}

/// The availability snapshot the ladder is consulted with: one entry per
/// productive rung, plus whether the device class allows swap at all
/// (section 13.7) and whether a swap file has space free.
public struct ReclaimAvailability: Equatable, Sendable {
  public var purgeVolatile: RungState
  public var evictCleanFile: RungState
  public var compressAnonymous: RungState
  public var swapCompressed: RungState
  public var swapEnabled: Bool

  public init(
    purgeVolatile: RungState, evictCleanFile: RungState,
    compressAnonymous: RungState, swapCompressed: RungState, swapEnabled: Bool
  ) {
    self.purgeVolatile = purgeVolatile
    self.evictCleanFile = evictCleanFile
    self.compressAnonymous = compressAnonymous
    self.swapCompressed = swapCompressed
    self.swapEnabled = swapEnabled
  }
}

/// The first rung of the ladder with candidates, or `.exhausted`. Swap is
/// never selected on a device class that forbids it, however many cold
/// segments the pool holds: sections 13.7 and TW-006 admit no fallback.
public func nextRung(_ availability: ReclaimAvailability) -> ReclaimRung {
  if availability.purgeVolatile.candidates != 0 { return .purgeVolatile }
  if availability.evictCleanFile.candidates != 0 { return .evictCleanFile }
  if availability.compressAnonymous.candidates != 0 { return .compressAnonymous }
  if availability.swapEnabled && availability.swapCompressed.candidates != 0 {
    return .swapCompressed
  }
  return .exhausted
}

/// True when every rung is empty — the state in which section 13.10 rule 3
/// sends the pressure thread to jetsam. On a swapless device the swap rung's
/// candidates never count toward productivity, because they can never be
/// produced.
public func reclamationExhausted(_ availability: ReclaimAvailability) -> Bool {
  return nextRung(availability) == .exhausted
}

/// The free-memory watermarks of one machine, in pages. `warning` is the
/// level at which processes of the lowest bands are signaled
/// (section 13.10 rule 2); `critical` is the level below which rule 3
/// measures reclamation success. `target` is where a reclamation pass stops:
/// reclaiming exactly to critical would leave the next allocation instantly
/// critical again, so a pass works until free memory reaches the target,
/// which the composition sizes above warning.
public struct ReclaimWatermarks: Equatable, Sendable {
  public let critical: UInt64
  public let warning: UInt64
  public let target: UInt64

  /// The ordering is a contract: critical below warning below target. A
  /// composition that cannot honor it has no meaningful pressure ladder.
  public init?(critical: UInt64, warning: UInt64, target: UInt64) {
    if critical == 0 || critical >= warning || warning >= target { return nil }
    self.init(uncheckedCritical: critical, warning: warning, target: target)
  }

  /// For callers whose arithmetic already proves the ordering, such as
  /// `watermarksForMachine`, where critical is nonzero and each level is
  /// twice the one below.
  init(uncheckedCritical critical: UInt64, warning: UInt64, target: UInt64) {
    self.critical = critical
    self.warning = warning
    self.target = target
  }
}

/// The pressure level a free-page count sits at, for the signaling of
/// section 13.10 rule 2. At or above `warning` there is nothing to signal.
public func pressureLevel(freePages: UInt64, watermarks: ReclaimWatermarks)
  -> MemoryPressureLevel?
{
  if freePages <= watermarks.critical { return .critical }
  if freePages < watermarks.warning { return .warning }
  return nil
}

/// The number of pages one reclamation pass must produce before it may stop:
/// the deficit from free memory up to the target watermark, or zero when
/// free memory is already at or above it. Saturating: a pass never owes a
/// negative amount.
public func reclaimGoal(freePages: UInt64, watermarks: ReclaimWatermarks) -> UInt64 {
  if freePages >= watermarks.target { return 0 }
  return watermarks.target - freePages
}

/// Watermarks from machine size, in pages (decision RC-002): the critical
/// threshold is one 256th of memory, warning twice that, target twice
/// warning. The fractions scale with the machine so no device-class table is
/// needed, and the ratios keep signaling ahead of exhaustion at every size:
/// at the warning line a pass owes three quarters of the distance to target,
/// enough slack that signaling reaches processes before the critical line
/// does. A floor of one page at each level keeps tiny test machines ordered.
public func watermarksForMachine(totalPages: UInt64) -> ReclaimWatermarks {
  var critical = totalPages / 256
  if critical == 0 { critical = 1 }
  // Cap critical where doubling twice would wrap, so the strict ordering the
  // watermarks are a contract of holds for every machine size: no machine
  // reaches the cap, but a composition's arithmetic never wraps a watermark
  // below critical nor breaks critical < warning < target.
  let cap = UInt64.max / 4 - 1
  if critical > cap { critical = cap }
  let warning = critical * 2
  let target = warning * 2
  // critical is nonzero and each level is twice the one below, so the
  // ordering the unchecked initializer asks its caller to prove holds by
  // construction.
  return ReclaimWatermarks(uncheckedCritical: critical, warning: warning, target: target)
}
