/// Lowest set bit index, or nil for zero.
@_semantics("tarwin.context.any")
public func lowestSetBit(_ value: UInt64) -> Int? {
  value == 0 ? nil : value.trailingZeroBitCount
}

/// Highest set bit index, or nil for zero.
@_semantics("tarwin.context.any")
public func highestSetBit(_ value: UInt64) -> Int? {
  value == 0 ? nil : 63 - value.leadingZeroBitCount
}

/// Full-width 64-bit avalanche mix used by fixed kernel hash tables. This is
/// the splitmix64 finalizer: a small documented bit-mixing permutation with
/// no allocation, data-dependent control flow or runtime-library dependency.
/// It is a hash distributor, not a cryptographic MAC; callers seeding it must
/// keep the seed inside the kernel.
@_semantics("tarwin.context.any")
public func kernelMix64(_ input: UInt64) -> UInt64 {
  var value = input
  value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
  value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
  return value ^ (value >> 31)
}

/// A fixed bitmap over caller-owned words. The storage must stay pinned and
/// exclusively owned by this value; bits are never allocated implicitly.
@safe
public struct FixedBitset: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe words.count * 64 }

  /// Pin `words` for the bitset's lifetime. They are zeroed once here; later
  /// mutation is only through this bitset or another non-overlapping one.
  // Invariant: The caller of this `@unsafe` initializer vouches that `words` is
  // pinned for the bitset's lifetime and used by nothing else; it is written
  // only over its own `indices`.
  @_semantics("tarwin.context.any")
  @unsafe public init(words: UnsafeMutableBufferPointer<UInt64>) {
    unsafe self.words = unsafe words
    for i in words.indices { unsafe words[i] = 0 }
  }

  // Invariant: `bit` is checked first to lie in `0..<capacity` and `capacity`
  // is `words.count * 64`, so `bit / 64` indexes `words`.
  @_semantics("tarwin.context.any")
  public func contains(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    return unsafe words[bit / 64] & (UInt64(1) << UInt64(bit % 64)) != 0
  }

  // Invariant: `bit` is checked first to lie in `0..<capacity` and `capacity`
  // is `words.count * 64`, so `bit / 64` indexes `words`.
  @_semantics("tarwin.context.any")
  public mutating func set(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    unsafe words[bit / 64] |= UInt64(1) << UInt64(bit % 64)
    return true
  }

  // Invariant: `bit` is checked first to lie in `0..<capacity` and `capacity`
  // is `words.count * 64`, so `bit / 64` indexes `words`.
  @_semantics("tarwin.context.any")
  public mutating func clear(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    unsafe words[bit / 64] &= ~(UInt64(1) << UInt64(bit % 64))
    return true
  }

  @_semantics("tarwin.context.any")
  public func firstSet() -> Int? { firstBit(set: true) }
  @_semantics("tarwin.context.any")
  public func firstClear() -> Int? { firstBit(set: false) }

  // Invariant: Indexes `words` only with members of `words.indices`.
  @_semantics("tarwin.context.any")
  private func firstBit(set wanted: Bool) -> Int? {
    for i in unsafe words.indices {
      let word = unsafe wanted ? words[i] : ~words[i]
      if word != 0 { return i * 64 + word.trailingZeroBitCount }
    }
    return nil
  }

  /// Exact number of set bits in the bitmap. The flat bitmap keeps no
  /// population counters, so the count is one machine-word population read
  /// per leaf word: cost follows width, which is the honest shape of flat
  /// storage. FixedSummaryBitset exists for widths whose population queries
  /// must not scan.
  // Invariant: Indexes `words` only with members of `words.indices`; the
  // addition cannot overflow because a leaf word holds at most 64 bits and
  // capacity is `words.count * 64`, itself representable.
  @_semantics("tarwin.context.any")
  public func countSet() -> Int {
    var total = 0
    for i in unsafe words.indices { total += unsafe words[i].nonzeroBitCount }
    return total
  }

  /// Exact number of clear bits in the bitmap. Because capacity is word
  /// granular every bit is valid, so the clear count is exactly the capacity
  /// complement of the set count.
  // Invariant: `countSet` never exceeds `capacity`, so the subtraction
  // cannot wrap.
  @_semantics("tarwin.context.any")
  public func countClear() -> Int { capacity - countSet() }

  /// Clear every bit. Mutation is exactly the pinned leaf words; there is no
  /// summary state to repair.
  // Invariant: Indexes `words` only with members of `words.indices`.
  @_semantics("tarwin.context.any")
  public mutating func clearAll() {
    for i in unsafe words.indices { unsafe words[i] = 0 }
  }

  /// Bits of `wordIndex` belonging to the half-open run starting at `start`
  /// and lasting `length` bits. Capacity is word granular, so every leaf bit
  /// is valid; malformed and out-of-capacity extents are refused before this
  /// helper is used.
  // Invariant: `start` and `length` already satisfy
  // `length <= capacity - start`; every shift count is therefore below 64 by
  // construction, except the full-width case handled without shifting.
  @_semantics("tarwin.context.any")
  private func runMask(wordIndex: Int, start: Int, length: Int) -> UInt64 {
    let wordStart = wordIndex * 64
    let lower = max(start, wordStart)
    let upper = min(start + length, wordStart + 64)
    guard lower < upper else { return 0 }
    let width = upper - lower
    let lowMask = width == 64 ? UInt64.max : (UInt64(1) << UInt64(width)) - 1
    return lowMask << UInt64(lower - wordStart)
  }

  /// Whether every bit of an in-capacity extent is clear in the authoritative
  /// leaves. The bitmap is serialized externally, so checking the whole
  /// extent before mutation is exact; no rollback pass is needed.
  // Invariant: the caller already proved the half-open extent is inside
  // `capacity`; division by 64 then indexes only pinned leaf words.
  @_semantics("tarwin.context.any")
  private func extentIsClear(start: Int, length: Int) -> Bool {
    var wordIndex = start / 64
    let lastWord = (start + length - 1) / 64
    while wordIndex <= lastWord {
      if unsafe words[wordIndex] & runMask(wordIndex: wordIndex, start: start, length: length) != 0 {
        return false
      }
      wordIndex += 1
    }
    return true
  }

  /// Apply one already validated run mutation. Cost follows the extent's
  /// leaf-word count, never the width of unrelated bitmap storage.
  // Invariant: as `extentIsClear`; `words` is externally serialized pinned
  // storage, and each leaf index is derived from the validated extent.
  @_semantics("tarwin.context.any")
  private mutating func mutateValidatedRun(start: Int, length: Int, setting: Bool) {
    var wordIndex = start / 64
    let lastWord = (start + length - 1) / 64
    while wordIndex <= lastWord {
      let mask = runMask(wordIndex: wordIndex, start: start, length: length)
      if mask != 0 {
        let old = unsafe words[wordIndex]
        unsafe words[wordIndex] = setting ? old | mask : old & ~mask
      }
      wordIndex += 1
    }
  }

  /// Claim exactly the contiguous extent beginning at `start`. True means
  /// every bit was clear and is now set; false means the extent is malformed
  /// or at least one bit was already set, in which case no bit is mutated.
  /// Because the bitmap is single-owner synchronization-wise, the preflight
  /// scan is exact ownership evidence rather than the optimistic scan of the
  /// processor-shared atomic form.
  ///
  /// This operation does not search for free space. Its cost follows the
  /// number of leaf words in the extent, not the width of the bitmap.
  // Invariant: the subtraction in the extent check cannot wrap because both
  // inputs are checked nonnegative first. Preflight and mutation both use
  // only leaf indexes derived from that proof.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func claimRun(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= capacity - start,
      extentIsClear(start: start, length: length)
    else { return false }
    mutateValidatedRun(start: start, length: length, setting: true)
    return true
  }

  /// Clear every bit of an in-capacity contiguous extent and return whether
  /// its geometry is valid. The caller must already own the bits when this is
  /// used as an allocator release operation; the bitmap deliberately has no
  /// separate owner table. Clearing an already clear bit is an exact no-op.
  // Invariant: the subtraction in the extent check cannot wrap because both
  // inputs are checked nonnegative first; mutation uses only leaf indexes
  // derived from that proof.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func clearRun(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= capacity - start else { return false }
    mutateValidatedRun(start: start, length: length, setting: false)
    return true
  }

  /// First contiguous run of `length` clear bits whose first bit index is a
  /// multiple of `alignment`, or nil when no such extent exists. Alignment is
  /// in bit-index units, must be nonzero and must be a power of two; bit
  /// index zero is aligned for every valid alignment. The flat bitmap keeps
  /// no selection tree, so the scan is one pass over the leaf words in
  /// bit-index order: cost follows width and fragmentation, which is the
  /// honest shape of flat storage, and the answer is exact because callers
  /// serialize the single-owner bitmap externally. FixedSummaryBitset exists
  /// for widths whose scan must skip allocated subtrees.
  // Invariant: malformed lengths and alignments are refused before scanning.
  // `consecutive` counts clear bits since the last set bit; the candidate
  // arithmetic refuses overflow before advancing the aligned start.
  @_semantics("tarwin.context.any")
  public func firstClearRun(length: Int, alignment: Int) -> Int? {
    guard length > 0, length <= capacity, alignment > 0,
      alignment & (alignment - 1) == 0
    else { return nil }
    var consecutive = 0
    var runStart = 0
    for i in unsafe words.indices {
      let value = unsafe words[i]
      if value == UInt64.max {
        consecutive = 0
        continue
      }
      for offset in 0..<64 {
        if value & (UInt64(1) << UInt64(offset)) != 0 {
          consecutive = 0
          continue
        }
        let position = i * 64 + offset
        if consecutive == 0 { runStart = position }
        consecutive += 1
        guard consecutive >= length else { continue }
        let runEnd = position + 1
        let remainder = runStart & (alignment - 1)
        var start = runStart
        if remainder != 0 {
          let advance = alignment - remainder
          guard runStart <= Int.max - advance else { return nil }
          start = runStart + advance
        }
        if start <= runEnd - length { return start }
      }
    }
    return nil
  }

  /// First contiguous run of `length` clear bits with no alignment
  /// requirement beyond bit-index alignment one.
  // Invariant: one is a valid power-of-two alignment, so the generalized
  // operation performs the validated scan.
  @_semantics("tarwin.context.any")
  public func firstClearRun(length: Int) -> Int? {
    firstClearRun(length: length, alignment: 1)
  }

  /// Claim the first contiguous run of `length` clear bits whose first bit
  /// index is a multiple of `alignment`. Success returns the exact lowest
  /// aligned start visible in the serialized bitmap and sets every bit of
  /// the extent once. Failure mutates nothing.
  // Invariant: `firstClearRun` performs geometry validation and the scan;
  // `claimRun` revalidates the whole extent before mutation.
  @_semantics("tarwin.context.any")
  public mutating func claimFirstClearRun(length: Int, alignment: Int) -> Int? {
    guard let start = firstClearRun(length: length, alignment: alignment),
      claimRun(start: start, length: length)
    else { return nil }
    return start
  }

  /// Claim the first contiguous run of `length` clear bits with alignment
  /// one.
  // Invariant: one is a valid power-of-two alignment, so the generalized
  // operation performs the validated scan and exact mutation.
  @_semantics("tarwin.context.any")
  public mutating func claimFirstClearRun(length: Int) -> Int? {
    claimFirstClearRun(length: length, alignment: 1)
  }
}

/// Number of 64-bit words one summary-tree level has when its child level
/// has `children` words. Level zero of a summary tree summarizes the bitmap's
/// leaf words; each bit of a summary word says whether the corresponding
/// child word has the tracked state.
@_semantics("tarwin.context.any")
private func fixedSummaryWidth(children: Int) -> Int {
  // The subtraction form is the same ceiling division for every positive
  // input and cannot itself overflow at the top of Int's width.
  children <= 0 ? 0 : (children - 1) / 64 + 1
}

/// A fixed bitmap with two 64-ary selection trees and two exact population
/// trees over caller-owned words. One selection tree tracks leaf words that
/// contain a set bit; the other tracks leaf words that contain a clear bit.
/// The population trees keep exact subtree set-bit and clear-bit counts in
/// machine-word counters. Bit mutation, root-to-leaf selection, population
/// rank/select and whole-bitmap population therefore cost O(log64(capacity))
/// fixed memory operations or less rather than a scan of the bitmap. Storage
/// is pinned by the caller and nothing allocates implicitly.
///
/// The bitmap is single-owner synchronization-wise: callers that share one
/// between processors serialize it externally (or build an atomic protocol
/// over it). This type supplies the bit and selection mechanics, not a
/// concurrency policy.
@safe
public struct FixedSummaryBitset: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let summary: UnsafeMutableBufferPointer<UInt64>

  /// Summary words needed for one tree over `leafWords` bitmap words.
  @_semantics("tarwin.context.any")
  private static func treeWords(forLeafWords leafWords: Int) -> Int {
    guard leafWords > 0 else { return 0 }
    var width = fixedSummaryWidth(children: leafWords)
    var total = 0
    while width != 0 {
      total += width
      if width == 1 { break }
      width = fixedSummaryWidth(children: width)
    }
    return total
  }

  /// Number of logical population-count nodes in one level. Level zero has
  /// one counter for every bitmap leaf word; each higher counter sums up to
  /// 64 counters below it. Unlike the bit-packed selection trees, these
  /// counters each occupy one machine word so addition and subtraction never
  /// scan or repack lanes.
  @_semantics("tarwin.context.any")
  private static func populationLevelWidth(leafWords: Int, level: Int) -> Int {
    guard leafWords > 0, level >= 0 else { return 0 }
    var width = leafWords
    var current = 0
    while current < level, width > 1 {
      width = fixedSummaryWidth(children: width)
      current += 1
    }
    return current == level ? width : 0
  }

  /// Number of population-count levels. A one-word bitmap has its leaf
  /// counter as its root; wider bitmaps end at one root counter.
  @_semantics("tarwin.context.any")
  private static func populationLevelCount(leafWords: Int) -> Int {
    guard leafWords > 0 else { return 0 }
    var width = leafWords
    var count = 1
    while width > 1 {
      width = fixedSummaryWidth(children: width)
      count += 1
    }
    return count
  }

  /// Offset of a population-count level inside the population tree.
  @_semantics("tarwin.context.any")
  private static func populationLevelOffset(leafWords: Int, level: Int) -> Int {
    var offset = 0
    var current = 0
    while current < level {
      offset += populationLevelWidth(leafWords: leafWords, level: current)
      current += 1
    }
    return offset
  }

  /// Machine words one population-count tree needs for `leafWords` bitmap
  /// words. The exact population of any subtree is therefore available in
  /// one counter rather than by scanning its leaves.
  @_semantics("tarwin.context.any")
  private static func populationWords(forLeafWords leafWords: Int) -> Int {
    guard leafWords > 0 else { return 0 }
    var width = leafWords
    var total = 0
    while true {
      total += width
      if width == 1 { break }
      width = fixedSummaryWidth(children: width)
    }
    return total
  }

  /// Base of the set- or clear-population tree inside summary storage. The
  /// two bit-packed selection trees come first, then the two machine-word
  /// population trees in set/clear order.
  @_semantics("tarwin.context.any")
  private static func populationBase(forLeafWords leafWords: Int, trackingSet: Bool) -> Int {
    let first = treeWords(forLeafWords: leafWords) * 2
    return trackingSet ? first : first + populationWords(forLeafWords: leafWords)
  }

  /// Summary words needed for both selection trees and both exact
  /// population-count trees over a bitmap of `leafWords` 64-bit words.
  @_semantics("tarwin.context.any")
  public static func summaryWords(forLeafWords leafWords: Int) -> Int {
    treeWords(forLeafWords: leafWords) * 2 + populationWords(forLeafWords: leafWords) * 2
  }

  /// Width of summary-tree `level` for `leafWords` bitmap words. Level zero
  /// directly summarizes leaf words.
  @_semantics("tarwin.context.any")
  private static func levelWidth(leafWords: Int, level: Int) -> Int {
    guard leafWords > 0, level >= 0 else { return 0 }
    var width = fixedSummaryWidth(children: leafWords)
    var current = 0
    while current < level, width > 1 {
      width = fixedSummaryWidth(children: width)
      current += 1
    }
    return current == level ? width : 0
  }

  /// Number of levels in one tree, including the one-word root level.
  @_semantics("tarwin.context.any")
  private static func levelCount(leafWords: Int) -> Int {
    guard leafWords > 0 else { return 0 }
    var width = fixedSummaryWidth(children: leafWords)
    var count = 1
    while width > 1 {
      width = fixedSummaryWidth(children: width)
      count += 1
    }
    return count
  }

  /// Offset of `level` inside one tree.
  @_semantics("tarwin.context.any")
  private static func levelOffset(leafWords: Int, level: Int) -> Int {
    var offset = 0
    var current = 0
    while current < level {
      offset += levelWidth(leafWords: leafWords, level: current)
      current += 1
    }
    return offset
  }

  /// Bits this value can name: exactly `words.count * 64`.
  // Invariant: Reads only a buffer count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe words.count * 64 }

  /// Pin both buffers for the bitmap's lifetime. They are zeroed here. The
  /// non-overlap, pinning and exclusive-use requirements are caller
  /// invariants of this unsafe initializer, as with every fixed kernel
  /// collection; spare summary words are allowed but are also zeroed.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffers are disjoint, pinned for the bitmap's lifetime and used by
  // nothing else; writes below stay inside each buffer's own indices.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    words: UnsafeMutableBufferPointer<UInt64>, summary: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard summary.count >= Self.summaryWords(forLeafWords: words.count) else { return nil }
    unsafe self.words = words
    unsafe self.summary = summary
    for i in words.indices { unsafe words[i] = 0 }
    rebuildSummaryFromLeaves()
  }

  /// Pin both buffers while preserving leaf bits already seeded in `words`.
  /// Formation rebuilds both selection trees and both population trees from
  /// those authoritative leaves before the bitmap is published. This is the
  /// boot-memory and deserialized-table form: seeding fixed allocation state
  /// must not require zeroing it and then paying one logarithmic mutation for
  /// every bit merely to construct the index that describes it.
  ///
  /// The same pinning, disjointness and exclusivity invariants as the zeroing
  /// initializer apply. Bits already set in the leaves are therefore initial
  /// ownership state of the composition, not mutations performed by kcore.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffers are disjoint, pinned for the bitmap's lifetime and used by
  // nothing else. This initializer reads leaf words only over their own
  // indices and writes summary words only inside the validated summary extent.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    preservingWords words: UnsafeMutableBufferPointer<UInt64>,
    summary: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard summary.count >= Self.summaryWords(forLeafWords: words.count) else { return nil }
    unsafe self.words = words
    unsafe self.summary = summary
    rebuildSummaryFromLeaves()
  }

  // Invariant: `bit` is checked against `capacity`; division by 64 therefore
  // indexes `words`.
  @_semantics("tarwin.context.any")
  public func contains(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    return unsafe words[bit / 64] & (UInt64(1) << UInt64(bit & 63)) != 0
  }

  /// Exact number of set bits. This is one read of the set-population tree's
  /// root counter; its cost does not follow either the bitmap width or the
  /// population being counted.
  // Invariant: The population-tree sizing arithmetic reserved exactly the
  // root counter this indexes, and mutation maintains it before returning.
  @_semantics("tarwin.context.any")
  public func count() -> Int {
    count(trackingSet: true)
  }

  /// Explicitly named form of `count()` for call sites that report both
  /// polarities.
  @_semantics("tarwin.context.any")
  public func countSet() -> Int {
    count(trackingSet: true)
  }

  /// Exact number of clear bits. Every bit of this word-granular bitmap is
  /// valid, so the clear tree is the exact complement of the set tree rather
  /// than a count of tail padding.
  // Invariant: The population-tree sizing arithmetic reserved exactly the
  // root counter this indexes, and mutation maintains it before returning.
  @_semantics("tarwin.context.any")
  public func countClear() -> Int {
    count(trackingSet: false)
  }

  /// Root count of one polarity's population tree.
  // Invariant: `populationBase` chooses storage whose length formation
  // reserved; mutation or rebuild maintains the selected tree before return.
  @_semantics("tarwin.context.any")
  private func count(trackingSet: Bool) -> Int {
    let leafWords = unsafe words.count
    guard leafWords != 0 else { return 0 }
    let levels = Self.populationLevelCount(leafWords: leafWords)
    let rootLevel = levels - 1
    let index = Self.populationBase(forLeafWords: leafWords, trackingSet: trackingSet)
      + Self.populationLevelOffset(leafWords: leafWords, level: rootLevel)
    return Int(unsafe summary[index])
  }

  /// Number of set bits at indices below `bit`. `bit` may equal `capacity`,
  /// which makes this exactly `count`; outside that closed range the query is
  /// refused. Complete covering subtrees are summed through the population
  /// tree, so the cost is bounded by the tree height and its fixed 64-way
  /// fanout rather than by `bit` or the bitmap width.
  @_semantics("tarwin.context.any")
  public func rank(before bit: Int) -> Int? {
    rank(before: bit, trackingSet: true)
  }

  /// Explicitly named form of `rank(before:)` for set bits.
  @_semantics("tarwin.context.any")
  public func rankSet(before bit: Int) -> Int? {
    rank(before: bit, trackingSet: true)
  }

  /// Number of clear bits at indices below `bit`, with the same closed-range
  /// and cost contract as `rank(before:)`.
  @_semantics("tarwin.context.any")
  public func rankClear(before bit: Int) -> Int? {
    rank(before: bit, trackingSet: false)
  }

  /// Population-order rank of one polarity. The partial leaf is counted in
  /// the authoritative leaf word; every whole covering sibling is one exact
  /// population-tree lane.
  // Invariant: `leaf` is in range after the capacity check, with `leaf ==
  // words.count` only when the partial-word contribution is zero. Every tree
  // index is formed by the same level sizing arithmetic that reserved the
  // population tree, and each counter is bounded by the number of bits in its
  // subtree, so conversion to Int cannot overflow for uncorrupted storage.
  @_semantics("tarwin.context.any")
  private func rank(before bit: Int, trackingSet: Bool) -> Int? {
    guard bit >= 0, bit <= capacity else { return nil }
    let leafWords = unsafe words.count
    guard leafWords != 0 else { return bit == 0 ? 0 : nil }
    let leaf = bit / 64
    let inside = bit & 63
    var total = 0
    if inside != 0, leaf < leafWords {
      let lowMask = (UInt64(1) << UInt64(inside)) - 1
      let leafWord = unsafe words[leaf]
      let matches = trackingSet ? leafWord : ~leafWord
      total += (matches & lowMask).nonzeroBitCount
    }

    let levels = Self.populationLevelCount(leafWords: leafWords)
    let populationBase = Self.populationBase(forLeafWords: leafWords, trackingSet: trackingSet)
    var node = leaf
    var level = 0
    while level < levels {
      let siblingStart = node - (node & 63)
      var sibling = siblingStart
      while sibling < node {
        let index = populationBase + Self.populationLevelOffset(leafWords: leafWords, level: level)
          + sibling
        total += Int(unsafe summary[index])
        sibling += 1
      }
      node /= 64
      level += 1
    }
    return total
  }

  /// Index of the zero-based `rank`th set bit, or nil when the bitmap has at
  /// most `rank` bits set. The descent chooses one child at every population
  /// tree level and scans at most the fixed 64-way fanout plus the 64 bits of
  /// the selected leaf, so sparse or dense selection cost does not scan the
  /// bitmap.
  @_semantics("tarwin.context.any")
  public func select(_ rank: Int) -> Int? {
    select(rank, trackingSet: true)
  }

  /// Explicitly named form of `select(_:)` for set bits.
  @_semantics("tarwin.context.any")
  public func selectSet(_ rank: Int) -> Int? {
    select(rank, trackingSet: true)
  }

  /// Index of the zero-based `rank`th clear bit, or nil when the bitmap has
  /// at most `rank` clear bits. Its range, cost and exactness contract are
  /// those of `select(_:)`.
  @_semantics("tarwin.context.any")
  public func selectClear(_ rank: Int) -> Int? {
    select(rank, trackingSet: false)
  }

  /// Select the zero-based `rank`th bit of one polarity by descending exact
  /// subtree populations. The final leaf scan resolves the bit inside the one
  /// leaf its ancestors selected.
  // Invariant: the root-count admission proves `rank` is inside the exact
  // population maintained by mutation. Every child index is bounded by that
  // level's width before use, so a consistent tree cannot index outside the
  // pinned summary; the final leaf counter proves the selected word contains
  // the remaining bit.
  @_semantics("tarwin.context.any")
  private func select(_ rank: Int, trackingSet: Bool) -> Int? {
    let leafWords = unsafe words.count
    guard leafWords != 0, rank >= 0, rank < count(trackingSet: trackingSet) else { return nil }
    let levels = Self.populationLevelCount(leafWords: leafWords)
    let populationBase = Self.populationBase(forLeafWords: leafWords, trackingSet: trackingSet)
    var remaining = rank
    var node = 0
    var level = levels - 1
    while level > 0 {
      let childLevel = level - 1
      let childWidth = Self.populationLevelWidth(leafWords: leafWords, level: childLevel)
      let childOffset = Self.populationLevelOffset(leafWords: leafWords, level: childLevel)
      let firstChild = node * 64
      let end = min(firstChild + 64, childWidth)
      var child = firstChild
      var chosen = -1
      while child < end {
        let childCount = Int(unsafe summary[populationBase + childOffset + child])
        if remaining < childCount {
          chosen = child
          break
        }
        remaining -= childCount
        child += 1
      }
      guard chosen >= 0 else { return nil }
      node = chosen
      level = childLevel
    }

    guard node < leafWords else { return nil }
    let leafWord = unsafe words[node]
    let matches = trackingSet ? leafWord : ~leafWord
    for offset in 0..<64 where matches & (UInt64(1) << UInt64(offset)) != 0 {
      if remaining == 0 { return node * 64 + offset }
      remaining -= 1
    }
    return nil
  }

  /// Publish `childNonzero` for `childIndex` through one summary tree. The
  /// tree starts at `treeBase` in `summary`; level zero summarizes the leaf
  /// words. Every update walks only one word per 64-way level.
  // Invariant: `leaf` is in range of `words`; width/offset arithmetic is the
  // same arithmetic that sized `summary`, so every formed index is inside it.
  @_semantics("tarwin.context.any")
  private mutating func updateTree(treeBase: Int, leaf: Int, childNonzero: Bool) {
    let leafWords = unsafe words.count
    let levels = Self.levelCount(leafWords: leafWords)
    var childIndex = leaf
    var nonzero = childNonzero
    var level = 0
    while level < levels {
      let wordIndex = childIndex / 64
      let bit = UInt64(1) << UInt64(childIndex & 63)
      let index = treeBase + Self.levelOffset(leafWords: leafWords, level: level) + wordIndex
      if nonzero {
        unsafe summary[index] |= bit
      } else {
        unsafe summary[index] &= ~bit
      }
      nonzero = unsafe summary[index] != 0
      childIndex = wordIndex
      level += 1
    }
  }

  /// Whether one leaf word contains the state tracked by one selection tree.
  /// Every bit of a leaf is addressable because capacity is word-granular, so
  /// a clear-present leaf is exactly a word that is not `UInt64.max`.
  @_semantics("tarwin.context.any")
  private static func leafHasSelectionState(_ word: UInt64, trackingSet: Bool) -> Bool {
    trackingSet ? word != 0 : word != UInt64.max
  }

  /// Rebuild one bit-packed selection tree from the authoritative leaf words.
  /// Level zero records whether each leaf has the tracked state; every higher
  /// bit records whether the corresponding child summary word is nonzero.
  // Invariant: Every level width and offset is the same arithmetic that
  // sized `summary`; child scans stop at the level's width before indexing,
  // and leaf reads stay inside the pinned leaf buffer.
  @_semantics("tarwin.context.any")
  private mutating func rebuildSelectionTree(treeBase: Int, trackingSet: Bool) {
    let leafWords = unsafe words.count
    let levels = Self.levelCount(leafWords: leafWords)
    var level = 0
    while level < levels {
      let width = Self.levelWidth(leafWords: leafWords, level: level)
      let offset = Self.levelOffset(leafWords: leafWords, level: level)
      var wordIndex = 0
      while wordIndex < width {
        var bits: UInt64 = 0
        let firstChild = wordIndex * 64
        if level == 0 {
          let end = min(firstChild + 64, leafWords)
          var child = firstChild
          while child < end {
            let leafWord = unsafe words[child]
            if Self.leafHasSelectionState(leafWord, trackingSet: trackingSet) {
              bits |= UInt64(1) << UInt64(child & 63)
            }
            child += 1
          }
        } else {
          let childWidth = Self.levelWidth(leafWords: leafWords, level: level - 1)
          let childOffset = Self.levelOffset(leafWords: leafWords, level: level - 1)
          let end = min(firstChild + 64, childWidth)
          var child = firstChild
          while child < end {
            if unsafe summary[treeBase + childOffset + child] != 0 {
              bits |= UInt64(1) << UInt64(child & 63)
            }
            child += 1
          }
        }
        unsafe summary[treeBase + offset + wordIndex] = bits
        wordIndex += 1
      }
      level += 1
    }
  }

  /// Rebuild one machine-word population tree from the authoritative leaves.
  /// Level zero is one exact population counter per leaf word; every higher
  /// counter sums up to 64 counters of the level below it.
  // Invariant: Every population width and offset is the same arithmetic that
  // reserved the population tree inside `summary`; child scans stop at the
  // level's width and leaf reads stay inside the pinned leaf buffer.
  @_semantics("tarwin.context.any")
  private mutating func rebuildPopulationTree(trackingSet: Bool) {
    let leafWords = unsafe words.count
    let levels = Self.populationLevelCount(leafWords: leafWords)
    let populationBase = Self.populationBase(forLeafWords: leafWords, trackingSet: trackingSet)
    var level = 0
    while level < levels {
      let width = Self.populationLevelWidth(leafWords: leafWords, level: level)
      let offset = Self.populationLevelOffset(leafWords: leafWords, level: level)
      var node = 0
      while node < width {
        var count = 0
        if level == 0 {
          let leafWord = unsafe words[node]
          count = (trackingSet ? leafWord : ~leafWord).nonzeroBitCount
        } else {
          let childWidth = Self.populationLevelWidth(leafWords: leafWords, level: level - 1)
          let childOffset = Self.populationLevelOffset(leafWords: leafWords, level: level - 1)
          let firstChild = node * 64
          let end = min(firstChild + 64, childWidth)
          var child = firstChild
          while child < end {
            count += Int(unsafe summary[populationBase + childOffset + child])
            child += 1
          }
        }
        unsafe summary[populationBase + offset + node] = UInt64(count)
        node += 1
      }
      level += 1
    }
  }

  /// Rebuild every summary tree from the current authoritative leaf words.
  ///
  /// The normal mutation paths maintain the trees incrementally in tree
  /// height. This operation is deliberately linear in the pinned leaf width
  /// and is for initialization, controlled deserialization or debug recovery
  /// of an already serialized bitmap, not for hot allocation paths. Because
  /// the bitmap is single-owner synchronization-wise, no concurrent mutation
  /// may be in flight; external serialization is the same ownership invariant
  /// every mutation already relies on.
  // Invariant: Both buffers were range-validated at formation. All reads and
  // writes below use indices produced by the same layout arithmetic that
  // sized them, and spare summary words are first returned to zero.
  @_semantics("tarwin.context.any")
  public mutating func rebuildSummaryFromLeaves() {
    for i in unsafe summary.indices { unsafe summary[i] = 0 }
    let leafWords = unsafe words.count
    guard leafWords != 0 else { return }
    let selectionTreeWords = Self.treeWords(forLeafWords: leafWords)
    rebuildSelectionTree(treeBase: 0, trackingSet: true)
    rebuildSelectionTree(treeBase: selectionTreeWords, trackingSet: false)
    rebuildPopulationTree(trackingSet: true)
    rebuildPopulationTree(trackingSet: false)
  }

  /// Validate both selection trees and both population trees against the
  /// authoritative leaf words. This quiescent diagnostic scans the leaf and
  /// summary storage, so it belongs in invariant tests, debug checkpoints and
  /// controlled initialization rather than a hot path. True means every tree
  /// lane is exactly the state the leaves contain; spare summary capacity is
  /// outside the logical format and is not part of the comparison.
  // Invariant: Every index is produced by the fixed layout arithmetic whose
  // total size formation checked against `summary`; leaf indices are bounded
  // by `words.count`. The validator only reads both pinned buffers.
  @_semantics("tarwin.context.any")
  public func validate() -> Bool {
    let leafWords = unsafe words.count
    let selectionTreeWords = Self.treeWords(forLeafWords: leafWords)
    let selectionLevels = Self.levelCount(leafWords: leafWords)
    for tree in 0..<2 {
      let trackingSet = tree == 0
      let treeBase = trackingSet ? 0 : selectionTreeWords
      var level = 0
      while level < selectionLevels {
        let width = Self.levelWidth(leafWords: leafWords, level: level)
        let offset = Self.levelOffset(leafWords: leafWords, level: level)
        var wordIndex = 0
        while wordIndex < width {
          var expected: UInt64 = 0
          let firstChild = wordIndex * 64
          if level == 0 {
            let end = min(firstChild + 64, leafWords)
            var child = firstChild
            while child < end {
              let leafWord = unsafe words[child]
              if Self.leafHasSelectionState(leafWord, trackingSet: trackingSet) {
                expected |= UInt64(1) << UInt64(child & 63)
              }
              child += 1
            }
          } else {
            let childWidth = Self.levelWidth(leafWords: leafWords, level: level - 1)
            let childOffset = Self.levelOffset(leafWords: leafWords, level: level - 1)
            let end = min(firstChild + 64, childWidth)
            var child = firstChild
            while child < end {
              if unsafe summary[treeBase + childOffset + child] != 0 {
                expected |= UInt64(1) << UInt64(child & 63)
              }
              child += 1
            }
          }
          guard unsafe summary[treeBase + offset + wordIndex] == expected else { return false }
          wordIndex += 1
        }
        level += 1
      }
    }

    let populationLevels = Self.populationLevelCount(leafWords: leafWords)
    for polarity in 0..<2 {
      let trackingSet = polarity == 0
      let populationBase = Self.populationBase(forLeafWords: leafWords, trackingSet: trackingSet)
      var level = 0
      while level < populationLevels {
        let width = Self.populationLevelWidth(leafWords: leafWords, level: level)
        let offset = Self.populationLevelOffset(leafWords: leafWords, level: level)
        var node = 0
        while node < width {
          var expected = 0
          if level == 0 {
            let leafWord = unsafe words[node]
            expected = (trackingSet ? leafWord : ~leafWord).nonzeroBitCount
          } else {
            let childWidth = Self.populationLevelWidth(leafWords: leafWords, level: level - 1)
            let childOffset = Self.populationLevelOffset(leafWords: leafWords, level: level - 1)
            let firstChild = node * 64
            let end = min(firstChild + 64, childWidth)
            var child = firstChild
            while child < end {
              expected += Int(unsafe summary[populationBase + childOffset + child])
              child += 1
            }
          }
          guard unsafe summary[populationBase + offset + node] == UInt64(expected) else {
            return false
          }
          node += 1
        }
        level += 1
      }
    }
    return true
  }

  /// Add `delta` to the leaf counter and every ancestor counter. The same
  /// population delta applies to each enclosing subtree, so repair walks one
  /// counter per level and never scans children or leaf storage.
  // Invariant: `leaf` is in range; every formed index follows the population
  // sizing arithmetic that reserved the tree inside `summary`.
  @_semantics("tarwin.context.any")
  private mutating func updatePopulation(leaf: Int, delta: Int, trackingSet: Bool) {
    guard delta != 0 else { return }
    let leafWords = unsafe words.count
    let levels = Self.populationLevelCount(leafWords: leafWords)
    let base = Self.populationBase(forLeafWords: leafWords, trackingSet: trackingSet)
    var node = leaf
    var level = 0
    while level < levels {
      let index = base + Self.populationLevelOffset(leafWords: leafWords, level: level) + node
      if delta > 0 {
        unsafe summary[index] += UInt64(delta)
      } else {
        unsafe summary[index] -= UInt64(-delta)
      }
      node /= 64
      level += 1
    }
  }

  /// Update both selection trees and both population trees after a leaf
  /// mutation whose exact set-population delta is already known. Because all
  /// capacity bits are valid, the clear population delta is exactly its
  /// negation.
  // Invariant: `leaf` is in range; the four fixed tree bases are disjoint by
  // the sizing rule, and each repair stays inside its own tree.
  @_semantics("tarwin.context.any")
  private mutating func updateSummary(leaf: Int, populationDelta: Int) {
    let leafWords = unsafe words.count
    guard leafWords != 0 else { return }
    let tree = Self.treeWords(forLeafWords: leafWords)
    let leafWord = unsafe words[leaf]
    updateTree(treeBase: 0, leaf: leaf, childNonzero: leafWord != 0)
    updateTree(treeBase: tree, leaf: leaf, childNonzero: leafWord != UInt64.max)
    updatePopulation(leaf: leaf, delta: populationDelta, trackingSet: true)
    updatePopulation(leaf: leaf, delta: -populationDelta, trackingSet: false)
  }

  /// Set one bit. Out-of-capacity indices are refused; setting an already
  /// set bit is exact, succeeds and changes no population counter.
  // Invariant: `bit / 64` indexes `words` after the capacity check; the leaf
  // and all summary trees are mutated only inside the pinned buffers, and
  // the delta is computed from the one leaf before and after mutation.
  @_semantics("tarwin.context.any")
  public mutating func set(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    let leaf = bit / 64
    let mask = UInt64(1) << UInt64(bit & 63)
    let old = unsafe words[leaf]
    let new = old | mask
    unsafe words[leaf] = new
    updateSummary(
      leaf: leaf, populationDelta: new.nonzeroBitCount - old.nonzeroBitCount)
    return true
  }

  /// Clear one bit. Out-of-capacity indices are refused; clearing an already
  /// clear bit is exact, succeeds and changes no population counter.
  // Invariant: `bit / 64` indexes `words` after the capacity check; the leaf
  // and all summary trees are mutated only inside the pinned buffers, and
  // the delta is computed from the one leaf before and after mutation.
  @_semantics("tarwin.context.any")
  public mutating func clear(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    let leaf = bit / 64
    let mask = UInt64(1) << UInt64(bit & 63)
    let old = unsafe words[leaf]
    let new = old & ~mask
    unsafe words[leaf] = new
    updateSummary(
      leaf: leaf, populationDelta: new.nonzeroBitCount - old.nonzeroBitCount)
    return true
  }

  /// Bits of `wordIndex` belonging to the half-open run starting at `start`
  /// and lasting `length` bits. Capacity is word granular, so every leaf bit
  /// is valid; malformed and out-of-capacity extents are refused before this
  /// helper is used.
  // Invariant: `start` and `length` already satisfy
  // `length <= capacity - start`; every shift count is therefore below 64 by
  // construction, except the full-width case handled without shifting.
  @_semantics("tarwin.context.any")
  private func runMask(wordIndex: Int, start: Int, length: Int) -> UInt64 {
    let wordStart = wordIndex * 64
    let lower = max(start, wordStart)
    let upper = min(start + length, wordStart + 64)
    guard lower < upper else { return 0 }
    let width = upper - lower
    let lowMask = width == 64 ? UInt64.max : (UInt64(1) << UInt64(width)) - 1
    return lowMask << UInt64(lower - wordStart)
  }

  /// Whether every bit of an in-capacity extent is clear in the authoritative
  /// leaves. The bitmap is serialized externally, so checking the whole
  /// extent before mutation is exact; no rollback pass is needed.
  // Invariant: the caller already proved the half-open extent is inside
  // `capacity`; division by 64 then indexes only pinned leaf words.
  @_semantics("tarwin.context.any")
  private func extentIsClear(start: Int, length: Int) -> Bool {
    var wordIndex = start / 64
    let lastWord = (start + length - 1) / 64
    while wordIndex <= lastWord {
      if unsafe words[wordIndex] & runMask(wordIndex: wordIndex, start: start, length: length) != 0 {
        return false
      }
      wordIndex += 1
    }
    return true
  }

  /// Apply one already validated run mutation and repair every tree from the
  /// exact leaf populations before and after each word's mutation. Cost
  /// follows the extent's leaf-word count plus one bounded tree path per
  /// word, never the width of unrelated bitmap storage.
  // Invariant: as `extentIsClear`; `words` and `summary` are externally
  // serialized pinned storage, and each leaf index is derived from the
  // validated extent.
  @_semantics("tarwin.context.any")
  private mutating func mutateValidatedRun(start: Int, length: Int, setting: Bool) {
    var wordIndex = start / 64
    let lastWord = (start + length - 1) / 64
    while wordIndex <= lastWord {
      let mask = runMask(wordIndex: wordIndex, start: start, length: length)
      if mask != 0 {
        let old = unsafe words[wordIndex]
        let new = setting ? old | mask : old & ~mask
        unsafe words[wordIndex] = new
        updateSummary(
          leaf: wordIndex,
          populationDelta: new.nonzeroBitCount - old.nonzeroBitCount)
      }
      wordIndex += 1
    }
  }

  /// Claim exactly the contiguous extent beginning at `start`. True means
  /// every bit was clear and is now set; false means the extent is malformed
  /// or at least one bit was already set, in which case no bit is mutated.
  /// Because the bitmap is single-owner synchronization-wise, the preflight
  /// scan is exact ownership evidence rather than the optimistic scan of the
  /// processor-shared atomic form.
  ///
  /// This operation does not search for free space. Its cost follows the
  /// number of leaf words in the extent plus their bounded summary-repair
  /// paths, not the width of the bitmap.
  // Invariant: the subtraction in the extent check cannot wrap because both
  // inputs are checked nonnegative first. Preflight and mutation both use
  // only leaf indexes derived from that proof.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func claimRun(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= capacity - start,
      extentIsClear(start: start, length: length)
    else { return false }
    mutateValidatedRun(start: start, length: length, setting: true)
    return true
  }

  /// Clear every bit of an in-capacity contiguous extent and return whether
  /// its geometry is valid. The caller must already own the bits when this is
  /// used as an allocator release operation; the bitmap deliberately has no
  /// separate owner table. Clearing an already clear bit is an exact no-op.
  /// Every changed leaf repairs both selection trees and both population
  /// trees before the operation returns.
  // Invariant: the subtraction in the extent check cannot wrap because both
  // inputs are checked nonnegative first; mutation uses only leaf indexes
  // derived from that proof.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func clearRun(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= capacity - start else { return false }
    mutateValidatedRun(start: start, length: length, setting: false)
    return true
  }

  /// Mutable evidence carried by one in-order contiguous-run scan. The scan
  /// is private to one operation and never published; `candidate` is the
  /// first aligned start proved inside the clear fragment visited so far.
  private struct ClearRunScan {
    var consecutive = 0
    var runStart = 0
    var candidate: Int?
  }

  /// First aligned start inside one clear run, or nil when the run cannot
  /// hold `length` bits at a multiple of `alignment`. `runEnd` is exclusive.
  /// Bit index zero is aligned for every valid alignment, so an alignment
  /// wider than the bitmap is exact rather than malformed in itself.
  // Invariant: inputs are nonnegative and `alignment` is the nonzero power
  // of two validated by the public entry; the rounding addition is refused
  // before it can overflow Int.
  @_semantics("tarwin.context.any")
  private static func alignedRunCandidate(
    runStart: Int, runEnd: Int, length: Int, alignment: Int
  ) -> Int? {
    guard runEnd - runStart >= length else { return nil }
    let remainder = runStart & (alignment - 1)
    var start = runStart
    if remainder != 0 {
      let advance = alignment - remainder
      guard runStart <= Int.max - advance else { return nil }
      start = runStart + advance
    }
    return start <= runEnd - length ? start : nil
  }

  /// Fold one authoritative leaf bit into the in-order run scan. A set bit
  /// is a hard boundary for every contiguous extent; a clear bit extends the
  /// current fragment. Alignment can move the candidate later inside one
  /// fragment, so the aligned-start calculation is repeated as it grows.
  // Invariant: `position` is a valid bit index supplied by leaf scanning;
  // length and alignment were validated before the scan started.
  @_semantics("tarwin.context.any")
  private static func foldClearRunBit(
    position: Int, clear: Bool, length: Int, alignment: Int, scan: inout ClearRunScan
  ) {
    guard clear else {
      scan.consecutive = 0
      return
    }
    if scan.consecutive == 0 { scan.runStart = position }
    scan.consecutive += 1
    guard scan.consecutive >= length, scan.candidate == nil else { return }
    scan.candidate = alignedRunCandidate(
      runStart: scan.runStart, runEnd: position + 1, length: length, alignment: alignment)
  }

  /// Scan one authoritative leaf word for the next contiguous-run candidate.
  /// Scan state is deliberately carried across leaf and population-subtree
  /// boundaries because a run can cross them; a later set bit or empty
  /// subtree resets it.
  // Invariant: `leaf` is range-checked before the pinned word is read. Every
  // position passed to the folder is inside this word-granular capacity.
  @_semantics("tarwin.context.any")
  private func scanLeafForClearRun(
    leaf: Int, length: Int, alignment: Int, scan: inout ClearRunScan
  ) -> Bool {
    guard leaf >= 0, leaf < (unsafe words.count) else { return false }
    let value = unsafe words[leaf]
    for offset in 0..<64 {
      Self.foldClearRunBit(
        position: leaf * 64 + offset,
        clear: value & (UInt64(1) << UInt64(offset)) == 0,
        length: length, alignment: alignment, scan: &scan)
      if scan.candidate != nil { return true }
    }
    return false
  }

  /// Read one clear-population counter. Level zero has one counter per leaf
  /// word; every higher counter covers a fixed 64-way subtree.
  // Invariant: every formed index follows the population layout arithmetic
  // whose total size formation checked against `summary`.
  @_semantics("tarwin.context.any")
  private func clearPopulation(level: Int, node: Int) -> UInt64? {
    let leafWords = unsafe words.count
    guard node >= 0, node < Self.populationLevelWidth(leafWords: leafWords, level: level)
    else { return nil }
    let index = Self.populationBase(forLeafWords: leafWords, trackingSet: false)
      + Self.populationLevelOffset(leafWords: leafWords, level: level) + node
    return unsafe summary[index]
  }

  /// Leaf words covered by one population node at `level`. Level zero covers
  /// one leaf directly, level one covers 64 and so on.
  @_semantics("tarwin.context.any")
  private static func populationLaneWeight(level: Int) -> Int {
    var result = 1
    for _ in 0..<level { result *= 64 }
    return result
  }

  /// Descend the exact clear-population tree in leaf-index order until the
  /// first aligned contiguous-run candidate is found. A zero-population
  /// subtree is entirely set in this serialized representation, so skipping
  /// it is also a hard boundary for the scan's cross-subtree run state.
  ///
  /// The recursion depth is bounded by the fixed 64-way population tree.
  /// Even a bitmap large enough to consume every practical machine-word
  /// index needs fewer than twenty levels; ordinary machine bitmaps need only
  /// a few.
  // Invariant: `clearPopulation` validates every node against the fixed
  // level width before use. Child order is leaf-index order, preserving
  // lowest-first selection.
  @_semantics("tarwin.context.any")
  @_semantics("tarwin.recursion.bound.20")
  private func scanClearRunNode(
    level: Int, node: Int, nodeStart: Int, weight: Int,
    length: Int, alignment: Int, scan: inout ClearRunScan
  ) -> Bool {
    guard weight > 0, let population = clearPopulation(level: level, node: node)
    else { return false }
    if population == 0 {
      scan.consecutive = 0
      return false
    }
    if level == 0 {
      return scanLeafForClearRun(
        leaf: node, length: length, alignment: alignment, scan: &scan)
    }

    let childWeight = weight / 64
    guard childWeight > 0 else { return false }
    let leafWords = unsafe words.count
    let firstChild = node * 64
    let childWidth = Self.populationLevelWidth(leafWords: leafWords, level: level - 1)
    guard firstChild < childWidth else { return false }
    let childCount = min(64, childWidth - firstChild)
    for slot in 0..<childCount {
      let childStart = nodeStart + slot * childWeight
      if childStart >= leafWords { break }
      if scanClearRunNode(
        level: level - 1, node: firstChild + slot, nodeStart: childStart,
        weight: childWeight, length: length, alignment: alignment, scan: &scan)
      {
        return true
      }
    }
    return false
  }

  /// First contiguous run of `length` clear bits whose first bit index is a
  /// multiple of `alignment`, or nil when no such extent exists. Alignment is
  /// in bit-index units, must be nonzero and must be a power of two. The scan
  /// uses the exact clear-population tree to skip fully allocated subtrees;
  /// its cost follows candidate position and clear-run fragmentation rather
  /// than pretending contiguity is encoded in population counters. A
  /// maximally fragmented failed scan can still be linear in bitmap width.
  // Invariant: malformed lengths and alignments are refused before scanning.
  // The root population node is node zero of the highest fixed level; scan
  // state is local to this call and every leaf or summary access remains in
  // pinned storage.
  @_semantics("tarwin.context.any")
  public func firstClearRun(length: Int, alignment: Int) -> Int? {
    guard length > 0, length <= capacity, alignment > 0,
      alignment & (alignment - 1) == 0
    else { return nil }
    let leafWords = unsafe words.count
    guard leafWords != 0 else { return nil }
    let levels = Self.populationLevelCount(leafWords: leafWords)
    var scan = ClearRunScan()
    _ = scanClearRunNode(
      level: levels - 1, node: 0, nodeStart: 0,
      weight: Self.populationLaneWeight(level: levels - 1),
      length: length, alignment: alignment, scan: &scan)
    return scan.candidate
  }

  /// First contiguous run of `length` clear bits with no alignment
  /// requirement beyond bit-index alignment one.
  // Invariant: one is a valid power-of-two alignment, so the generalized
  // operation performs the validated tree-guided scan.
  @_semantics("tarwin.context.any")
  public func firstClearRun(length: Int) -> Int? {
    firstClearRun(length: length, alignment: 1)
  }

  /// Claim the first contiguous run of `length` clear bits whose first bit
  /// index is a multiple of `alignment`. Success returns the exact lowest
  /// aligned start visible in the serialized bitmap and sets every bit of
  /// the extent once. Failure mutates nothing. The scan and mutation are
  /// exact because callers serialize the single-owner bitmap externally.
  // Invariant: `firstClearRun` performs geometry validation and the scan;
  // `claimRun` revalidates the whole extent before mutation and performs the
  // bounded summary repair.
  @_semantics("tarwin.context.any")
  public mutating func claimFirstClearRun(length: Int, alignment: Int) -> Int? {
    guard let start = firstClearRun(length: length, alignment: alignment),
      claimRun(start: start, length: length)
    else { return nil }
    return start
  }

  /// Claim the first contiguous run of `length` clear bits with alignment
  /// one.
  // Invariant: one is a valid power-of-two alignment, so the generalized
  // operation performs the validated scan and exact mutation.
  @_semantics("tarwin.context.any")
  public mutating func claimFirstClearRun(length: Int) -> Int? {
    claimFirstClearRun(length: length, alignment: 1)
  }

  /// Clear every leaf and summary bit.
  // Invariant: Indexes both pinned buffers only with their own indices.
  @_semantics("tarwin.context.any")
  public mutating func clearAll() {
    for i in unsafe words.indices { unsafe words[i] = 0 }
    rebuildSummaryFromLeaves()
  }

  /// Select the first leaf word with the state the tree at `treeBase`
  /// tracks, then the first set bit in that leaf. Nil means no leaf has the
  /// state. The walk is root-to-leaf and never scans clear sibling subtrees.
  // Invariant: Every level index is one the sizing arithmetic made in
  // `summary`; a selected child is checked against that level's width before
  // it is used, so corrupt spare summary storage cannot index outside it.
  @_semantics("tarwin.context.any")
  private func firstLeaf(treeBase: Int) -> Int? {
    let leafWords = unsafe words.count
    let levels = Self.levelCount(leafWords: leafWords)
    guard levels != 0 else { return nil }
    let top = levels - 1
    let topIndex = treeBase + Self.levelOffset(leafWords: leafWords, level: top)
    let topWord = unsafe summary[topIndex]
    guard topWord != 0 else { return nil }

    if levels == 1 {
      let leaf = topWord.trailingZeroBitCount
      guard leaf < leafWords else { return nil }
      return leaf
    }

    var index = topWord.trailingZeroBitCount
    var level = top - 1
    while true {
      guard index < Self.levelWidth(leafWords: leafWords, level: level) else { return nil }
      let wordIndex = treeBase + Self.levelOffset(leafWords: leafWords, level: level) + index
      let word = unsafe summary[wordIndex]
      guard word != 0 else { return nil }
      index = index * 64 + word.trailingZeroBitCount
      if level == 0 { break }
      level -= 1
    }
    guard index < leafWords else { return nil }
    return index
  }

  /// First set bit in index order, or nil when the bitmap is empty.
  // Invariant: the selected leaf is in `words`; its bit index is the leaf's
  // architectural trailing-zero count.
  @_semantics("tarwin.context.any")
  public func firstSet() -> Int? {
    guard let leaf = firstLeaf(treeBase: 0) else { return nil }
    let word = unsafe words[leaf]
    guard word != 0 else { return nil }
    return leaf * 64 + word.trailingZeroBitCount
  }

  /// First clear bit in index order, or nil when the bitmap is full.
  // Invariant: the selected leaf is in `words`; inversion is of its exact
  // 64-bit contents and cannot name a bit beyond capacity.
  @_semantics("tarwin.context.any")
  public func firstClear() -> Int? {
    let leafWords = unsafe words.count
    guard leafWords != 0 else { return nil }
    guard let leaf = firstLeaf(treeBase: Self.treeWords(forLeafWords: leafWords)) else {
      return nil
    }
    let inverse = unsafe ~words[leaf]
    guard inverse != 0 else { return nil }
    return leaf * 64 + inverse.trailingZeroBitCount
  }
}
