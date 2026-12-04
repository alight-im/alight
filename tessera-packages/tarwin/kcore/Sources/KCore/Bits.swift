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
}

/// Number of 64-bit words one summary-tree level has when its child level
/// has `children` words. Level zero of a summary tree summarizes the bitmap's
/// leaf words; each bit of a summary word says whether the corresponding
/// child word has the tracked state.
@_semantics("tarwin.context.any")
private func fixedSummaryWidth(children: Int) -> Int {
  children <= 0 ? 0 : (children + 63) / 64
}

/// A fixed bitmap with two 64-ary summary trees over caller-owned words.
/// One tree tracks leaf words that contain a set bit; the other tracks leaf
/// words that contain a clear bit. Bit mutation and root-to-leaf selection
/// therefore cost O(log64(capacity)) fixed memory operations rather than a
/// scan of the bitmap. Storage is pinned by the caller and nothing allocates
/// implicitly.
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

  /// Summary words both trees need for a bitmap of `leafWords` 64-bit words.
  @_semantics("tarwin.context.any")
  public static func summaryWords(forLeafWords leafWords: Int) -> Int {
    treeWords(forLeafWords: leafWords) * 2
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
    rebuildEmptySummary()
  }

  // Invariant: `bit` is checked against `capacity`; division by 64 therefore
  // indexes `words`.
  @_semantics("tarwin.context.any")
  public func contains(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    return unsafe words[bit / 64] & (UInt64(1) << UInt64(bit & 63)) != 0
  }

  /// Number of set bits. This is a reporting operation, deliberately linear
  /// in pinned storage; allocation and selection never use it.
  // Invariant: Indexes `words` only with members of `words.indices`.
  @_semantics("tarwin.context.any")
  public func count() -> Int {
    var total = 0
    for i in unsafe words.indices { total += unsafe words[i].nonzeroBitCount }
    return total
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

  /// Build both trees for an all-clear bitmap. The set-present tree is
  /// empty; every leaf is present in the clear-present tree. Each level is
  /// constructed once from the level below it, so initialization is linear in
  /// the pinned storage rather than a mutation of every bit.
  // Invariant: Every level width and offset is the same arithmetic that
  // sized `summary`; child scans stop at the level's width before indexing.
  @_semantics("tarwin.context.any")
  private mutating func rebuildEmptySummary() {
    for i in unsafe summary.indices { unsafe summary[i] = 0 }
    let leafWords = unsafe words.count
    guard leafWords != 0 else { return }
    let levels = Self.levelCount(leafWords: leafWords)
    let base = Self.treeWords(forLeafWords: leafWords)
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
            bits |= UInt64(1) << UInt64(child & 63)
            child += 1
          }
        } else {
          let childWidth = Self.levelWidth(leafWords: leafWords, level: level - 1)
          let childOffset = Self.levelOffset(leafWords: leafWords, level: level - 1)
          let end = min(firstChild + 64, childWidth)
          var child = firstChild
          while child < end {
            if unsafe summary[base + childOffset + child] != 0 {
              bits |= UInt64(1) << UInt64(child & 63)
            }
            child += 1
          }
        }
        unsafe summary[base + offset + wordIndex] = bits
        wordIndex += 1
      }
      level += 1
    }
  }

  /// Update both trees after a leaf mutation.
  // Invariant: `leaf` is in range; the two fixed tree bases are disjoint by
  // the sizing rule, and `updateTree` stays inside its own tree.
  @_semantics("tarwin.context.any")
  private mutating func updateSummary(leaf: Int) {
    let leafWords = unsafe words.count
    guard leafWords != 0 else { return }
    let tree = Self.treeWords(forLeafWords: leafWords)
    let leafWord = unsafe words[leaf]
    updateTree(treeBase: 0, leaf: leaf, childNonzero: leafWord != 0)
    updateTree(treeBase: tree, leaf: leaf, childNonzero: leafWord != UInt64.max)
  }

  /// Set one bit. Out-of-capacity indices are refused; setting an already
  /// set bit is exact and succeeds.
  // Invariant: `bit / 64` indexes `words` after the capacity check; the leaf
  // and both summary trees are mutated only inside the pinned buffers.
  @_semantics("tarwin.context.any")
  public mutating func set(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    let leaf = bit / 64
    unsafe words[leaf] |= UInt64(1) << UInt64(bit & 63)
    updateSummary(leaf: leaf)
    return true
  }

  /// Clear one bit. Out-of-capacity indices are refused; clearing an already
  /// clear bit is exact and succeeds.
  // Invariant: `bit / 64` indexes `words` after the capacity check; the leaf
  // and both summary trees are mutated only inside the pinned buffers.
  @_semantics("tarwin.context.any")
  public mutating func clear(_ bit: Int) -> Bool {
    guard bit >= 0, bit < capacity else { return false }
    let leaf = bit / 64
    unsafe words[leaf] &= ~(UInt64(1) << UInt64(bit & 63))
    updateSummary(leaf: leaf)
    return true
  }

  /// Clear every leaf and summary bit.
  // Invariant: Indexes both pinned buffers only with their own indices.
  @_semantics("tarwin.context.any")
  public mutating func clearAll() {
    for i in unsafe words.indices { unsafe words[i] = 0 }
    rebuildEmptySummary()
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
