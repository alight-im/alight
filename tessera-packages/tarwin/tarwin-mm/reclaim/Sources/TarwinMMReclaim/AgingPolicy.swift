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

/// How cold a page or compressed block is, from its halved age byte. The
/// classes are ordered by temperature; reclamation rungs draw only from the
/// cold end, and the background compactor only from the coldest.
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

/// The age thresholds of one machine. Ages are bytes halved at every epoch,
/// so a threshold of `n` means "no access evidence for about n epochs".
/// `cold` gates the compression rung; `coldest` gates zstd recompression
/// and swap. `coldest` must exceed `cold`: compressing a page only to write
/// it out in the same breath pays the compression for nothing, and
/// recompressing a page that is merely cold churns the pool.
public struct ColdnessThresholds: Equatable, Sendable {
  public let cold: UInt8
  public let coldest: UInt8

  public init?(cold: UInt8, coldest: UInt8) {
    if cold >= coldest { return nil }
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

/// The machine defaults (decision RC-004): cold at age 4 — no evidence for
/// four epochs, which at the fastest cadence below is still tens of seconds
/// of silence — coldest at 7. Both far below the byte's saturation, so a
/// page that is never touched reaches them and a page touched occasionally
/// never does.
public func machineColdnessThresholds() -> ColdnessThresholds {
  return ColdnessThresholds(uncheckedCold: 4, coldest: 7)
}

/// The class one age byte falls into under the thresholds.
public func coldnessOf(age: UInt8, thresholds: ColdnessThresholds) -> ColdnessClass {
  if age >= thresholds.coldest { return .coldest }
  if age >= thresholds.cold { return .cold }
  if age >= 2 { return .warm }
  return .hot
}

/// True when a resident anonymous page of this age is a compression
/// candidate. Pages of frozen processes are first in line for reclamation
/// (section 11.1), so a frozen mark admits the page one class earlier: the
/// freeze is itself the user's evidence the process is not working, and the
/// aging evidence is then only a guard against a misjudged freeze.
public func compressionCandidate(
  age: UInt8, frozen: Bool, thresholds: ColdnessThresholds
) -> Bool {
  if frozen { return age >= thresholds.cold / 2 }
  return age >= thresholds.cold
}

/// True when a compressed block of this age is a zstd recompression
/// candidate for the background compactor (section 13.6: "long-unused").
/// Frozenness does not accelerate recompression: the page is already out of
/// RAM's way at compressed size, so the marginal saving never justifies
/// churning a block the owner may touch next epoch.
public func recompressionCandidate(age: UInt8, thresholds: ColdnessThresholds) -> Bool {
  return age >= thresholds.coldest
}

/// True when a compressed block of this age belongs in the swap-out class —
/// the coldest segments of the pool, which section 13.7 writes out.
public func swapCandidate(age: UInt8, thresholds: ColdnessThresholds) -> Bool {
  return age >= thresholds.coldest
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
/// thread owns. `advance` answers whether this pass runs an aging epoch and
/// the count resets; the clock carries its phase so the stride changes with
/// pressure without jitter — a machine hovering at a watermark boundary
/// still ages at a steady rate rather than alternating halvings.
public struct AgingClock {
  public private(set) var phase: UInt8
  public private(set) var epoch: UInt64

  public init() {
    phase = 0
    epoch = 0
  }

  /// One pressure-thread pass. Answers true exactly when the pass must run
  /// an aging epoch (collect access evidence, then halve). Saturating epoch
  /// arithmetic: a machine up for centuries does not wrap.
  public mutating func advance(freePages: UInt64, watermarks: ReclaimWatermarks) -> Bool {
    let stride = epochStride(freePages: freePages, watermarks: watermarks)
    if phase == 0 {
      phase = stride - 1
      if epoch != UInt64.max { epoch += 1 }
      return true
    }
    phase -= 1
    return false
  }
}
