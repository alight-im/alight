import KCore
import TarwinMM

// Page aging in depth (decision RC-003). tarwin-mm halves resident frame
// ages and the compressed pool's block ages at every aging epoch, and MM-233
// collects the processors' access evidence into them first; what neither the
// epoch nor the evidence decides is *when* an epoch runs and *what the ages
// mean* for the ladder. This file fixes both: the cadence the pressure
// thread ages at, scaled by how far free memory sits below the target
// watermark, and the coldness classes an age falls into, which the rungs of
// the ladder read as their candidacy thresholds.

/// How cold a page or compressed block is, from its halved age byte. Ages
/// run the way tarwin-mm's aging mechanism keeps them: an access sets the
/// byte to 255 and every aging epoch halves it, so a hot page carries a high
/// age that decays toward zero with silence, and coldness is a *low* age.
/// The classes are ordered by temperature; reclamation rungs draw only from
/// the cold end, and the background compactor only from the coldest.
public enum ColdnessClass: UInt8, Equatable, Comparable, Sendable {
  /// Touched in the current epoch: never a victim of anything.
  case hot = 0
  /// Cooling: evidence of use within the last few epochs.
  case warm = 1
  /// Cold: a compression candidate on the anonymous rung.
  case cold = 2
  /// Coldest: a zstd recompression candidate in the pool, and the class the
  /// swap rung writes out first.
  case coldest = 3

  public static func < (a: ColdnessClass, b: ColdnessClass) -> Bool {
    a.rawValue < b.rawValue
  }
}

/// The age thresholds of one machine. Ages decay by halving from 255 at the
/// last access, so a threshold of `n` admits what has been silent for about
/// `log2(255/n)` epochs. `cold` gates the compression rung; `coldest` gates
/// zstd recompression and swap. `cold` must exceed `coldest`: a page enters
/// the pool only after some epochs of silence and reaches the write-out
/// class only after more, so compressing never pays for a page that was
/// already cold enough to swap, and recompression never churns a block that
/// is merely cold.
public struct ColdnessThresholds: Equatable, Sendable {
  public let cold: UInt8
  public let coldest: UInt8

  public init?(cold: UInt8, coldest: UInt8) {
    if cold <= coldest || cold >= 255 { return nil }
    self.cold = cold
    self.coldest = coldest
  }

  /// For callers whose constants prove the ordering, as the machine
  /// defaults below do.
  init(uncheckedCold cold: UInt8, coldest: UInt8) {
    self.cold = cold
    self.coldest = coldest
  }
}

/// The machine defaults (decision RC-004): cold at age 15 or below — about
/// four epochs of silence since the last access (255 halving through 127,
/// 63, 31, 15), which at the fastest cadence below is still tens of seconds
/// — coldest at 3 or below, about six epochs. Both far above zero, so a
/// page touched even once in the recent epochs of a busy machine does not
/// reach them, while a never-touched page halve-decays through both.
public func machineColdnessThresholds() -> ColdnessThresholds {
  return ColdnessThresholds(uncheckedCold: 15, coldest: 3)
}

/// The class one age byte falls into under the thresholds. Coldness is a
/// low age: at or below `coldest` the block is in the coldest class, at or
/// below `cold` the cold one.
public func coldnessOf(age: UInt8, thresholds: ColdnessThresholds) -> ColdnessClass {
  if age <= thresholds.coldest { return .coldest }
  if age <= thresholds.cold { return .cold }
  if age < 255 { return .warm }
  return .hot
}

/// True when a resident anonymous page of this age is a compression
/// candidate. Pages of frozen processes are first in line for reclamation
/// (section 11.1), so a frozen mark admits the page one epoch-class
/// earlier — the threshold doubled: the freeze is itself the user's
/// evidence the process is not working, and the aging evidence is then only
/// a guard against a misjudged freeze.
public func compressionCandidate(
  age: UInt8, frozen: Bool, thresholds: ColdnessThresholds
) -> Bool {
  if frozen {
    let relaxed = thresholds.cold >= 128 ? UInt8(255) : thresholds.cold * 2
    return age <= relaxed && age < 255
  }
  return age <= thresholds.cold
}

/// True when a compressed block of this age is a zstd recompression
/// candidate for the background compactor (section 13.6: "long-unused").
/// Frozenness does not accelerate recompression: the page is already out of
/// RAM's way at compressed size, so the marginal saving never justifies
/// churning a block the owner may touch next epoch.
public func recompressionCandidate(age: UInt8, thresholds: ColdnessThresholds) -> Bool {
  return age <= thresholds.coldest
}

/// True when a compressed block of this age belongs in the swap-out class —
/// the coldest segments of the pool, which section 13.7 writes out.
public func swapCandidate(age: UInt8, thresholds: ColdnessThresholds) -> Bool {
  return age <= thresholds.coldest
}

/// The aging cadence in depth. An epoch is the pressure thread's unit of
/// aging work; how often one runs scales with pressure, because halving ages
/// is what makes cold pages findable, and under no pressure nothing needs
/// finding. `epochStride` answers how many pressure-thread passes of the
/// given free-memory state make one epoch: aging at every pass when memory
/// is critical or worse, every second pass under warning, every fourth
/// otherwise. The cadence is intentionally in units of passes rather than
/// time: the pressure thread already runs faster as pressure rises, so a
/// time-based cadence would double-count the urgency.
public func epochStride(freePages: UInt64, watermarks: ReclaimWatermarks) -> UInt8 {
  if freePages <= watermarks.critical { return 1 }
  if freePages < watermarks.warning { return 2 }
  return 4
}

/// The epoch counter in depth: a monotonically advancing clock the pressure
/// thread owns. `phase` counts passes since the last aging epoch, so making
/// pressure more urgent can open an epoch immediately while making it less
/// urgent preserves the silence already accrued. Carrying elapsed passes
/// rather than a countdown is what keeps a machine hovering at a watermark
/// boundary steady: it neither delays critical aging behind a stale idle
/// countdown nor doubles halvings when the boundary is crossed back.
public struct AgingClock {
  public private(set) var phase: UInt8
  public private(set) var epoch: UInt64
  private var started = false

  public init() {
    phase = 0
    epoch = 0
  }

  /// One pressure-thread pass. Answers true exactly when the pass must run
  /// an aging epoch (collect access evidence, then halve). Saturating epoch
  /// arithmetic: a machine up for centuries does not wrap.
  public mutating func advance(freePages: UInt64, watermarks: ReclaimWatermarks) -> Bool {
    let stride = epochStride(freePages: freePages, watermarks: watermarks)
    if !started {
      started = true
      if epoch != UInt64.max { epoch += 1 }
      return true
    }
    if phase != UInt8.max { phase += 1 }
    guard phase >= stride else { return false }
    phase = 0
    if epoch != UInt64.max { epoch += 1 }
    return true
  }
}
