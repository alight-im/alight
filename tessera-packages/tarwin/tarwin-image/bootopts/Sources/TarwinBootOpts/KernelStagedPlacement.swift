import TarwinImage

// Tarwin §7.6: tarboot chooses the kernel's virtual base uniformly among
// the 2^18 aligned positions and its physical placement randomly among
// suitable memory; at a soft reboot the running kernel makes the same two
// choices from fresh entropy. This file is the allocation-free draw both
// paths share. It chooses addresses only: authentication, measurement,
// reservation, image installation, relocation and control transfer remain
// the separate proof steps of tarboot and tarwin-update.

/// One half-open physical-memory span used as placement evidence.
public struct KernelPhysicalMemorySpan: Equatable, Sendable {
  public let base: UInt64
  public let length: UInt64

  public init(base: UInt64, length: UInt64) {
    self.base = base
    self.length = length
  }

  public var end: UInt64 { base + length }
  /// Whether the span is nonempty and its half-open end is representable.
  public var valid: Bool { length != 0 && length <= UInt64.max - base }
}

/// The exact geometry whose placement is drawn. `bytes` is the measured
/// kernel image's zero-based extent rounded to the architecture page;
/// `alignment` is the strictest alignment its load segments require. Both
/// come from the authenticated image, never from caller policy.
public struct KernelImagePlacementGeometry: Equatable, Sendable {
  public let architecture: KernelImageArchitecture
  public let bytes: UInt64
  public let alignment: UInt64

  public init?(architecture: KernelImageArchitecture, bytes: UInt64, alignment: UInt64) {
    guard bytes != 0, bytes <= kernelImageByteLimit,
      bytes % architecture.pageBytes == 0,
      alignment != 0, alignment & (alignment - 1) == 0,
      alignment >= architecture.pageBytes,
      architecture.positionAlignment % alignment == 0
    else { return nil }
    self.architecture = architecture
    self.bytes = bytes
    self.alignment = alignment
  }
}

/// One outcome of a physical-placement draw.
public enum KernelPhysicalPlacementDraw: Equatable, Sendable {
  /// The uniformly chosen physical base.
  case placement(UInt64)
  /// The word fell in the unbiased reduction's rejection tail. Discard it
  /// and draw a fresh word; never fold or reuse it.
  case redraw
  /// No suitable memory position can hold the image.
  case unavailable
  /// The memory evidence is not normalized or the geometry is invalid.
  case malformedInput
}

/// The two bases of one kernel image placement.
public struct KernelImagePlacement: Equatable, Sendable {
  public let geometry: KernelImagePlacementGeometry
  public let virtualBase: UInt64
  public let physicalBase: UInt64

  public init(
    geometry: KernelImagePlacementGeometry, virtualBase: UInt64, physicalBase: UInt64
  ) {
    self.geometry = geometry
    self.virtualBase = virtualBase
    self.physicalBase = physicalBase
  }
}

/// Why a complete staged placement cannot be produced.
public enum KernelImagePlacementRejection: UInt8, Equatable, Sendable, Error {
  /// The fresh-entropy source stopped or produced too many rejected physical
  /// words inside the bounded draw.
  case entropyUnavailable = 0
  /// No suitable physical position exists.
  case physicalMemoryUnavailable = 1
  /// The memory evidence is not normalized.
  case malformedPhysicalMemoryInput = 2
}

private func normalizedPlacementSpans(
  _ count: UInt64, _ spanAt: (UInt64) -> KernelPhysicalMemorySpan?
) -> Bool {
  var first = true
  var end: UInt64 = 0
  var index: UInt64 = 0
  while index < count {
    guard let span = spanAt(index), span.valid else { return false }
    if !first && span.base < end { return false }
    end = span.end
    first = false
    index += 1
  }
  return true
}

private func alignedPlacementStart(start: UInt64, alignment: UInt64) -> UInt64? {
  let skip = (0 &- start) & (alignment - 1)
  guard start <= UInt64.max - skip else { return nil }
  return start + skip
}

private func placementPositionCount(
  start: UInt64, end: UInt64, bytes: UInt64, alignment: UInt64
) -> UInt64 {
  guard start < end, let first = alignedPlacementStart(start: start, alignment: alignment),
    first < end, bytes <= end - first
  else { return 0 }
  return 1 + (end - first - bytes) / alignment
}

private func scanKernelPhysicalPlacements(
  geometry: KernelImagePlacementGeometry,
  bankCount: UInt64,
  bankAt: (UInt64) -> KernelPhysicalMemorySpan?,
  exclusionCount: UInt64,
  exclusionAt: (UInt64) -> KernelPhysicalMemorySpan?,
  selectRank: UInt64?
) -> (malformed: Bool, positions: UInt64, selected: UInt64?) {
  var malformed = false
  var total: UInt64 = 0
  var selected: UInt64?
  var rank = selectRank

  func account(start: UInt64, end: UInt64) {
    let count = placementPositionCount(
      start: start, end: end, bytes: geometry.bytes, alignment: geometry.alignment)
    guard count != 0 else { return }
    if total > UInt64.max - count {
      malformed = true
      return
    }
    total += count
    if rank != nil {
      guard let first = alignedPlacementStart(start: start, alignment: geometry.alignment)
      else {
        malformed = true
        return
      }
      if selected == nil && rank! < count {
        selected = first + rank! * geometry.alignment
        rank = 0
      } else if selected == nil {
        rank! -= count
      }
    }
  }

  var bankIndex: UInt64 = 0
  var exclusionIndex: UInt64 = 0
  while bankIndex < bankCount && !malformed {
    guard let firstBank = bankAt(bankIndex) else {
      return (true, total, selected)
    }
    let groupStart = firstBank.base
    var groupEnd = firstBank.end
    bankIndex += 1
    // Adjacent memory nodes are one contiguous physical extent. Splitting
    // them would wrongly forbid every placement crossing their shared edge
    // and skew the uniform distribution.
    while bankIndex < bankCount {
      guard let bank = bankAt(bankIndex) else { return (true, total, selected) }
      if bank.base != groupEnd { break }
      groupEnd = bank.end
      bankIndex += 1
    }

    while exclusionIndex < exclusionCount {
      guard let exclusion = exclusionAt(exclusionIndex) else { return (true, total, selected) }
      if exclusion.end > groupStart { break }
      exclusionIndex += 1
    }

    var freeStart = groupStart
    var scanIndex = exclusionIndex
    while scanIndex < exclusionCount {
      guard let exclusion = exclusionAt(scanIndex) else { return (true, total, selected) }
      if exclusion.base >= groupEnd { break }
      let cutStart = max(exclusion.base, groupStart)
      let cutEnd = min(exclusion.end, groupEnd)
      if cutStart > freeStart { account(start: freeStart, end: cutStart) }
      if cutEnd > freeStart { freeStart = cutEnd }
      if freeStart >= groupEnd { break }
      scanIndex += 1
    }
    if freeStart < groupEnd { account(start: freeStart, end: groupEnd) }
  }
  return (malformed, total, selected)
}

private func countKernelPhysicalPlacements(
  geometry: KernelImagePlacementGeometry,
  bankCount: UInt64,
  bankAt: (UInt64) -> KernelPhysicalMemorySpan?,
  exclusionCount: UInt64,
  exclusionAt: (UInt64) -> KernelPhysicalMemorySpan?
) -> (malformed: Bool, positions: UInt64) {
  let counted = scanKernelPhysicalPlacements(
    geometry: geometry, bankCount: bankCount, bankAt: bankAt,
    exclusionCount: exclusionCount, exclusionAt: exclusionAt, selectRank: nil)
  return (counted.malformed, counted.positions)
}

private func drawKernelPhysicalPlacement(
  geometry: KernelImagePlacementGeometry,
  positions: UInt64,
  randomWord: UInt64,
  bankCount: UInt64,
  bankAt: (UInt64) -> KernelPhysicalMemorySpan?,
  exclusionCount: UInt64,
  exclusionAt: (UInt64) -> KernelPhysicalMemorySpan?
) -> KernelPhysicalPlacementDraw {
  switch chooseKernelUniformIndex(count: positions, word: randomWord) {
  case .redraw, nil:
    return .redraw
  case .index(let rank):
    let selected = scanKernelPhysicalPlacements(
      geometry: geometry, bankCount: bankCount, bankAt: bankAt,
      exclusionCount: exclusionCount, exclusionAt: exclusionAt, selectRank: rank)
    guard !selected.malformed, let base = selected.selected else { return .malformedInput }
    return .placement(base)
  }
}

/// Choose one physical base uniformly among every aligned position in
/// suitable memory.
///
/// `bankAt` is an indexed immutable view of usable memory banks, sorted by
/// base, valid and non-overlapping; adjacent banks are coalesced by the
/// draw. `exclusionAt` is the same kind of view of every extent already
/// owned by firmware, the boot chain, the incoming boot set, the handoff
/// block and map, device trees, panic records and every other exclusion.
/// Exclusions must themselves be sorted and non-overlapping; compose and
/// merge separate reservation inventories before calling. Exclusions may
/// lie outside or across banks.
///
/// Every suitable aligned start has equal weight. There is no per-bank or
/// per-descriptor weighting. The function performs one counting scan of the
/// evidence, plus one selection scan for an accepted word, and allocates
/// nothing.
public func chooseKernelPhysicalPlacement(
  geometry: KernelImagePlacementGeometry,
  randomWord: UInt64,
  bankCount: UInt64,
  bankAt: (UInt64) -> KernelPhysicalMemorySpan?,
  exclusionCount: UInt64,
  exclusionAt: (UInt64) -> KernelPhysicalMemorySpan?
) -> KernelPhysicalPlacementDraw {
  guard bankCount != 0,
    normalizedPlacementSpans(bankCount, bankAt),
    normalizedPlacementSpans(exclusionCount, exclusionAt)
  else { return .malformedInput }

  let counted = countKernelPhysicalPlacements(
    geometry: geometry, bankCount: bankCount, bankAt: bankAt,
    exclusionCount: exclusionCount, exclusionAt: exclusionAt)
  guard !counted.malformed else { return .malformedInput }
  guard counted.positions != 0 else { return .unavailable }
  return drawKernelPhysicalPlacement(
    geometry: geometry, positions: counted.positions, randomWord: randomWord,
    bankCount: bankCount, bankAt: bankAt,
    exclusionCount: exclusionCount, exclusionAt: exclusionAt)
}

/// Draw the virtual and physical placement of one measured kernel image.
///
/// `nextWord` returns fresh conditioned platform entropy. One word chooses
/// the virtual base; because the §7.6 position count is exactly a power of
/// two, all of its low 18 bits are an unbiased index. Separate fresh words
/// drive the physical sampler. A rejected physical word is discarded, never
/// reused; at most eight physical words are consumed before the draw fails
/// closed. On success the caller must reserve or pin exactly the returned
/// physical extent in the memory map before any image byte is installed.
public func stageKernelImagePlacement(
  geometry: KernelImagePlacementGeometry,
  bankCount: UInt64,
  bankAt: (UInt64) -> KernelPhysicalMemorySpan?,
  exclusionCount: UInt64,
  exclusionAt: (UInt64) -> KernelPhysicalMemorySpan?,
  nextWord: () -> UInt64?
) -> Result<KernelImagePlacement, KernelImagePlacementRejection> {
  guard bankCount != 0,
    normalizedPlacementSpans(bankCount, bankAt),
    normalizedPlacementSpans(exclusionCount, exclusionAt)
  else { return .failure(.malformedPhysicalMemoryInput) }
  let counted = countKernelPhysicalPlacements(
    geometry: geometry, bankCount: bankCount, bankAt: bankAt,
    exclusionCount: exclusionCount, exclusionAt: exclusionAt)
  guard !counted.malformed else { return .failure(.malformedPhysicalMemoryInput) }
  guard counted.positions != 0 else { return .failure(.physicalMemoryUnavailable) }
  guard let virtualWord = nextWord() else { return .failure(.entropyUnavailable) }
  guard let virtualBase = kernelImagePosition(
    geometry.architecture, index: virtualWord & (kernelImagePositionCount - 1))
  else { return .failure(.malformedPhysicalMemoryInput) }

  var draws = 0
  while draws < 8 {
    guard let physicalWord = nextWord() else { return .failure(.entropyUnavailable) }
    switch drawKernelPhysicalPlacement(
      geometry: geometry, positions: counted.positions, randomWord: physicalWord,
      bankCount: bankCount, bankAt: bankAt,
      exclusionCount: exclusionCount, exclusionAt: exclusionAt)
    {
    case .placement(let physicalBase):
      return .success(
        KernelImagePlacement(
          geometry: geometry, virtualBase: virtualBase, physicalBase: physicalBase))
    case .redraw:
      draws += 1
    case .unavailable:
      return .failure(.physicalMemoryUnavailable)
    case .malformedInput:
      return .failure(.malformedPhysicalMemoryInput)
    }
  }
  return .failure(.entropyUnavailable)
}
