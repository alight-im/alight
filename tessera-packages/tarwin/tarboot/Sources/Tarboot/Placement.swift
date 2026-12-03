import KCore

// Roll against all aligned starts, not all descriptors: a four-page extent
// contributes four placements for one page, but only one for four pages.
struct CandidateSpan {
  let base: UInt64
  let count: UInt64

  init?(_ r: FirmwareRegion, bytes: UInt64, alignment: UInt64) {
    // Ordinary write-back conventional memory; exclude read/write-protected,
    // persistent, special-purpose, ISA-specific and firmware runtime memory.
    guard r.type == 7, r.ordinaryWritableRAM,
      bytes > 0, isPowerOfTwo(alignment), validExtent(r.base, length: r.length)
    else { return nil }
    let skip = r.base == 0 ? alignment : (0 &- r.base) & (alignment - 1)
    guard skip <= r.length, bytes <= r.length - skip else { return nil }
    base = r.base + skip
    count = 1 + (r.length - skip - bytes) / alignment
  }
}

func unbiasedRank(_ word: UInt64, count: UInt64) -> UInt64? {
  guard count > 0, word >= (0 &- count) % count else { return nil }
  return word % count
}

/// Choose one kernel virtual base uniformly among the 2^18 aligned positions
/// required by section 7.6.
///
/// `region` is the reserved upper-half kernel region for the chosen MMU
/// geometry, already excluding the direct map, heap, per-CPU data and stack
/// regions. The complete image extent must fit at every one of the 2^18
/// positions; otherwise the draw is refused rather than narrowing the uniform
/// set. `word` is one fresh conditioned platform-entropy word. Its upper bits
/// do not create additional positions: the low 18 bits are already a uniform
/// index into the fixed-size position set.
public func chooseKernelVirtualBase(
  region: Range<UInt64>, bytes: UInt64, alignment: UInt64, word: UInt64
) -> UInt64? {
  let slots: UInt64 = 1 << 18
  guard region.lowerBound >= 1 << 63, alignedTo(region.lowerBound, alignment: alignment),
    alignment >= 4096, bytes > 0, bytes <= region.upperBound - region.lowerBound,
    (region.upperBound - region.lowerBound - bytes) / alignment >= slots - 1
  else { return nil }
  return region.lowerBound + (word & (slots - 1)) * alignment
}

/// The section 7.6 position set of one kernel: the region its image may
/// occupy and the distance between adjacent positions.
///
/// The kernel refuses a base that is not one of its own positions, so the
/// set tarboot draws from must be the kernel's. `init(machine:)` is that set
/// for a Tarwin kernel of the architecture: 2^18 positions one last-level
/// translation block apart (32 MiB under aarch64's 16 KiB granule, 2 MiB
/// with 4 KiB pages), filling the lower of the top two position spans of the
/// address space, with room above the last position for the largest image
/// (1 GiB). `TarwinImage` states the same set for the kernel's side.
public struct KernelPositions: Equatable, Sendable {
  public let region: Range<UInt64>
  public let spacing: UInt64

  /// Largest zero-based extent of a kernel image.
  public static let imageByteLimit: UInt64 = 1 << 30

  public init?(machine: UInt16) {
    let spacing: UInt64
    switch machine {
    case ElfMachine.aarch64: spacing = 1 << 25
    case ElfMachine.x64, ElfMachine.rv64: spacing = 1 << 21
    default: return nil
    }
    let span = spacing << 18
    let lower = 0 &- 2 * span
    self.init(region: lower..<(lower + span + Self.imageByteLimit), spacing: spacing)
  }

  /// A position set over `region`: `spacing` is a power of two of at least
  /// one page, the region starts on a position in the upper half and holds
  /// all 2^18 of them.
  public init?(region: Range<UInt64>, spacing: UInt64) {
    guard spacing >= 4096, isPowerOfTwo(spacing), region.lowerBound >= 1 << 63,
      alignedTo(region.lowerBound, alignment: spacing),
      (region.upperBound - region.lowerBound) / spacing >= (1 << 18) - 1
    else { return nil }
    self.region = region
    self.spacing = spacing
  }

  /// The base one fresh entropy `word` selects for an image of `bytes`
  /// aligned to `alignment`; nil unless the image is no larger than a
  /// kernel image may be, and fits and is aligned at every position.
  public func base(bytes: UInt64, alignment: UInt64, word: UInt64) -> UInt64? {
    guard alignment != 0, spacing % alignment == 0, bytes <= Self.imageByteLimit
    else { return nil }
    return chooseKernelVirtualBase(region: region, bytes: bytes, alignment: spacing, word: word)
  }
}

// Only called on the validated, sorted, immutable prefix from stageFirmwareMap.
func physicalBase(_ regions: UnsafeBufferPointer<FirmwareRegion>, bytes: UInt64, alignment: UInt64,
  word: UInt64) -> UInt64? {
  var count: UInt64 = 0
  for region in regions {
    if let span = CandidateSpan(region, bytes: bytes, alignment: alignment) {
      guard count <= UInt64.max - span.count else { return nil }
      count += span.count
    }
  }
  guard var rank = unbiasedRank(word, count: count) else { return nil }
  for region in regions {
    if let span = CandidateSpan(region, bytes: bytes, alignment: alignment) {
      if rank < span.count { return span.base + rank * alignment }
      rank -= span.count
    }
  }
  return nil
}
