// Tarwin §7.6, second sentence: the direct map, the allocator's regions and
// the per-CPU areas are randomized separately at startup. §13.14 adds the
// kernel stacks as a fourth separately randomized range. tarboot randomizes
// only the image; these draws are the kernel's own, made from independent
// fresh words of the kernel generator once it is seeded from the boot
// entropy seed.
//
// Each range owns a fixed, disjoint window of the upper 2^47 bytes that is
// present on every supported translation width, below the kernel image
// region. A draw picks one granule-aligned base uniformly among every base
// at which the whole range still fits inside its window.

public enum KernelStartupRange: UInt8, Equatable, Sendable {
  case directMap = 0
  case allocator = 1
  case perCPU = 2
  case kernelStacks = 3

  /// Number of startup ranges; raw values are 0 ..< count.
  public static let count: UInt8 = 4
}

private let kernelHalfBase: UInt64 = 0 &- (1 << 47)

/// The window a startup range is placed in. Windows are pairwise disjoint
/// and end where the largest kernel image region (aarch64's) begins.
public func kernelStartupWindow(_ range: KernelStartupRange) -> Range<UInt64> {
  let directMapEnd = kernelHalfBase + (1 << 46)
  let allocatorEnd = directMapEnd + (1 << 45)
  let perCPUEnd = allocatorEnd + (1 << 43)
  let stacksEnd = perCPUEnd + (1 << 43)
  switch range {
  case .directMap: return kernelHalfBase..<directMapEnd
  case .allocator: return directMapEnd..<allocatorEnd
  case .perCPU: return allocatorEnd..<perCPUEnd
  case .kernelStacks: return perCPUEnd..<stacksEnd
  }
}

/// Alignment of a startup range's base. The direct map slides by the
/// largest block the architecture maps physical memory with (1 GiB with
/// 4 KiB pages, 32 MiB with the 16 KiB granule); the other ranges by one
/// last-level block.
public func kernelStartupGranule(
  _ architecture: KernelImageArchitecture, _ range: KernelStartupRange
) -> UInt64 {
  if range == .directMap && architecture != .aarch64 { return 1 << 30 }
  return architecture.positionAlignment
}

public enum KernelStartupDraw: Equatable, Sendable {
  /// The chosen base.
  case base(UInt64)
  /// The word fell in the biased tail; draw a fresh word and retry. A
  /// rejected word must never be reused.
  case redraw
  /// The range cannot be placed: zero or unaligned size, or larger than
  /// its window.
  case unfit
}

public enum KernelUniformDraw: Equatable, Sendable {
  /// The chosen zero-based rank among `count` positions.
  case index(UInt64)
  /// The word fell in the biased tail; draw a fresh word and retry. A
  /// rejected word must never be reused.
  case redraw
}

/// Choose one rank uniformly among `count` positions from one fresh word.
/// The reduction rejects the `2^64 mod count` smallest words, so folding
/// the tail into the low ranks cannot make them more likely (§7.6's uniform
/// placement requirement). Nil means there are no positions to choose.
public func chooseKernelUniformIndex(count: UInt64, word: UInt64) -> KernelUniformDraw? {
  guard count != 0 else { return nil }
  guard word >= (0 &- count) % count else { return .redraw }
  return .index(word % count)
}

/// Number of bases at which `bytes` fits in the range's window.
public func kernelStartupPositionCount(
  _ architecture: KernelImageArchitecture, _ range: KernelStartupRange, bytes: UInt64
) -> UInt64 {
  let window = kernelStartupWindow(range)
  let granule = kernelStartupGranule(architecture, range)
  let size = window.upperBound - window.lowerBound
  guard bytes != 0, bytes % architecture.pageBytes == 0, bytes <= size else { return 0 }
  return 1 + (size - bytes) / granule
}

/// Choose one base for a startup range uniformly among every position that
/// holds `bytes`, from one fresh word of kernel randomness.
public func chooseKernelStartupBase(
  _ architecture: KernelImageArchitecture, _ range: KernelStartupRange, bytes: UInt64,
  word: UInt64
) -> KernelStartupDraw {
  let count = kernelStartupPositionCount(architecture, range, bytes: bytes)
  guard count != 0 else { return .unfit }
  switch chooseKernelUniformIndex(count: count, word: word) {
  case .index(let index):
    return .base(
      kernelStartupWindow(range).lowerBound
        + index * kernelStartupGranule(architecture, range))
  case .redraw: return .redraw
  case nil: return .unfit
  }
}

/// The four separately randomized kernel ranges of one boot.
public struct KernelStartupLayout: Equatable, Sendable {
  public let architecture: KernelImageArchitecture
  public let directMapBase: UInt64
  public let allocatorBase: UInt64
  public let perCPUBase: UInt64
  public let kernelStacksBase: UInt64
  public let directMapBytes: UInt64
  public let allocatorBytes: UInt64
  public let perCPUBytes: UInt64
  public let kernelStacksBytes: UInt64

  public func base(_ range: KernelStartupRange) -> UInt64 {
    switch range {
    case .directMap: return directMapBase
    case .allocator: return allocatorBase
    case .perCPU: return perCPUBase
    case .kernelStacks: return kernelStacksBase
    }
  }

  public func bytes(_ range: KernelStartupRange) -> UInt64 {
    switch range {
    case .directMap: return directMapBytes
    case .allocator: return allocatorBytes
    case .perCPU: return perCPUBytes
    case .kernelStacks: return kernelStacksBytes
    }
  }

  /// Draw the four bases. `nextWord` returns one fresh word of kernel
  /// randomness per call, or nil when the generator fails; each range uses
  /// its own words, and a rejected word is discarded. At most eight words
  /// are consumed per range before failing closed. Returns nil when a range
  /// does not fit, the generator fails, or the draw budget is exhausted.
  public init?(
    architecture: KernelImageArchitecture, directMapBytes: UInt64, allocatorBytes: UInt64,
    perCPUBytes: UInt64, kernelStacksBytes: UInt64, nextWord: () -> UInt64?
  ) {
    guard
      let directMap = Self.draw(architecture, .directMap, directMapBytes, nextWord),
      let allocator = Self.draw(architecture, .allocator, allocatorBytes, nextWord),
      let perCPU = Self.draw(architecture, .perCPU, perCPUBytes, nextWord),
      let kernelStacks = Self.draw(architecture, .kernelStacks, kernelStacksBytes, nextWord)
    else { return nil }
    self.architecture = architecture
    self.directMapBytes = directMapBytes
    self.allocatorBytes = allocatorBytes
    self.perCPUBytes = perCPUBytes
    self.kernelStacksBytes = kernelStacksBytes
    directMapBase = directMap
    allocatorBase = allocator
    perCPUBase = perCPU
    kernelStacksBase = kernelStacks
  }

  /// One range's base from its own words: at most eight, each used once.
  private static func draw(
    _ architecture: KernelImageArchitecture, _ range: KernelStartupRange, _ bytes: UInt64,
    _ nextWord: () -> UInt64?
  ) -> UInt64? {
    for _ in 0..<8 {
      guard let word = nextWord() else { return nil }
      switch chooseKernelStartupBase(architecture, range, bytes: bytes, word: word) {
      case .base(let base): return base
      case .redraw: continue
      case .unfit: return nil
      }
    }
    return nil
  }

  /// The startup range containing `address`, if any.
  public func range(containing address: UInt64) -> KernelStartupRange? {
    for raw in 0..<KernelStartupRange.count {
      guard let range = KernelStartupRange(rawValue: raw) else { continue }
      let start = base(range)
      if address >= start && address - start < bytes(range) { return range }
    }
    return nil
  }

  /// Direct-map virtual address of a physical address inside the mapped
  /// physical span.
  public func directMapAddress(physical: UInt64) -> UInt64? {
    physical < directMapBytes ? directMapBase + physical : nil
  }
}
