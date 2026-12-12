/// A fixed bitmap whose words are atomic machine words. It is the kernel
/// standard-library form for allocation maps, CPU masks and object-present
/// bits shared between processors: every bit mutation is one atomic
/// read-modify-write, no waiter or node storage appears, and the caller keeps
/// the backing words pinned for the bitset's lifetime.
///
/// The type is a shared atomic view rather than a synchronized owner. It is
/// correct for concurrent bit claims, publication bits and clearing when each
/// bit's meaning is independent or the surrounding protocol supplies the rest
/// of the state machine. Contiguous allocation supports exact extents,
/// lowest-first extents and power-of-two-aligned lowest-first extents; every
/// successful form is all-or-nothing for the run's ownership even though
/// other processors can transiently observe partial claim or rollback bits.
/// It does not make multiword masks atomic as one unit;
/// use a sequence lock, lock or bespoke atomic protocol when a multiword
/// transition must be observed atomically. Its first-set and first-clear
/// scans are linear in the pinned word count; `KernelAtomicSummaryBitset` is
/// the scalable shared-selection form when that width is significant.
@safe
public struct KernelAtomicBitset: ~Copyable, @unchecked Sendable {
  private let words: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  public let bitCount: Int

  /// Atomic words needed to represent `bitCount` bits.
  @_semantics("tarwin.context.any")
  public static func wordCount(forBitCount bitCount: Int) -> Int {
    guard bitCount > 0 else { return 0 }
    return (bitCount - 1) / 64 + 1
  }

  /// Take already initialized atomic words as the bitmap's backing storage.
  /// Exactly `bitCount` low bits are addressable; bits outside that count are
  /// never valid even when the final word has spare bits. The storage must be
  /// pinned, naturally aligned by the atomic words themselves and initialized
  /// before any processor uses the view.
  // Invariant: The caller of this `@unsafe` initializer vouches that `words`
  // is pinned initialized atomic storage for the bitset's lifetime. This
  // initializer reads only its count and base address.
  @_semantics("tarwin.context.any")
  @unsafe public init?(words: UnsafeMutableBufferPointer<KernelAtomicUInt64>, bitCount: Int) {
    guard bitCount > 0, Self.wordCount(forBitCount: bitCount) <= words.count else { return nil }
    unsafe self.words = words
    self.bitCount = bitCount
  }

  /// Initialize zeroed atomic bitmap words in raw pinned storage. The caller
  /// owns the storage and must deinitialize the returned words exactly once
  /// before reusing it. This helper performs format-only initialization; it
  /// does not make overlapping pre-existing bitsets safe.
  // Invariant: The caller of this `@unsafe` function vouches that `storage`
  // is unaliased raw memory. Alignment and capacity are checked before any
  // atomic word is initialized, and writes are confined to the returned word
  // count.
  @_semantics("tarwin.context.any")
  @unsafe public static func initializeWords(
    _ storage: UnsafeMutableRawBufferPointer, bitCount: Int
  ) -> UnsafeMutableBufferPointer<KernelAtomicUInt64>? {
    let count = wordCount(forBitCount: bitCount)
    guard count != 0, let base = storage.baseAddress,
      UInt(bitPattern: base) & UInt(MemoryLayout<UInt64>.alignment - 1) == 0,
      storage.count / MemoryLayout<UInt64>.size >= count
    else { return nil }
    let words = unsafe storage.bindMemory(to: KernelAtomicUInt64.self)
    guard let wordBase = words.baseAddress else { return nil }
    for index in 0..<count {
      unsafe wordBase.advanced(by: index).initialize(to: KernelAtomicUInt64(0))
    }
    return unsafe UnsafeMutableBufferPointer(start: wordBase, count: count)
  }

  /// Deinitialize words made by `initializeWords`. Every processor must have
  /// stopped using every bitset view over them first.
  // Invariant: The caller of this `@unsafe` function vouches that `words`
  // came from `initializeWords` and no bitset view still uses them.
  @_semantics("tarwin.context.any")
  @unsafe public static func deinitializeWords(
    _ words: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  ) {
    guard let base = words.baseAddress else { return }
    unsafe base.deinitialize(count: words.count)
  }

  /// Number of addressable bits. Unlike a word-rounded bitmap, a bit index
  /// equal to or above this count is never inside the bitmap.
  @_semantics("tarwin.context.any")
  public var capacity: Int { bitCount }

  // Invariant: `bit` is checked against `bitCount`, which the initializer
  // checked against `words.count * 64`; therefore `bit / 64` is inside the
  // pinned initialized atomic-word buffer.
  @_semantics("tarwin.context.any")
  private borrowing func location(
    _ bit: Int
  ) -> (word: UnsafeMutablePointer<KernelAtomicUInt64>, mask: UInt64)? {
    guard bit >= 0, bit < bitCount, let base = unsafe words.baseAddress else { return nil }
    return (unsafe base.advanced(by: bit / 64), UInt64(1) << UInt64(bit & 63))
  }

  /// Mask of the valid bits in `wordIndex`, including removal of spare bits
  /// in a final partial word during scans.
  @_semantics("tarwin.context.any")
  private func validMask(wordIndex: Int) -> UInt64 {
    let remainder = bitCount & 63
    guard remainder != 0, wordIndex == Self.wordCount(forBitCount: bitCount) - 1 else {
      return UInt64.max
    }
    return (UInt64(1) << UInt64(remainder)) - 1
  }

  /// Test one bit with relaxed ordering. Use only when another ordered edge
  /// already proves the bit's meaning.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; the word itself is accessed only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func containsRelaxed(_ bit: Int) -> Bool {
    guard let location = unsafe location(bit) else { return false }
    return unsafe location.word.pointee.loadRelaxed() & location.mask != 0
  }

  /// Test one bit with acquire ordering, observing what its publication made
  /// visible when the bit is set.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; the word itself is accessed only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func containsAcquire(_ bit: Int) -> Bool {
    guard let location = unsafe location(bit) else { return false }
    return unsafe location.word.pointee.loadAcquire() & location.mask != 0
  }

  /// Test one bit in the architecture's total seq-cst order.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; the word itself is accessed only atomically.
  @_semantics("tarwin.context.any")
  public borrowing func containsSeqCst(_ bit: Int) -> Bool {
    guard let location = unsafe location(bit) else { return false }
    return unsafe location.word.pointee.loadSeqCst() & location.mask != 0
  }

  /// Atomically set one bit with relaxed ordering and return whether it was
  /// already set; nil means the index is outside the bitmap.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetRelaxed(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseOrRelaxed(location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// Atomically set one bit with acquire ordering and return whether it was
  /// already set; nil means the index is outside the bitmap.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetAcquire(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseOrAcquire(location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// Atomically set one bit with release ordering and return whether it was
  /// already set; nil means the index is outside the bitmap. A transition
  /// from clear to set can publish state initialized before the operation.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetRelease(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseOrRelease(location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// Atomically set one bit with acq_rel ordering and return whether it was
  /// already set; nil means the index is outside the bitmap.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetAcqRel(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseOrAcqRel(location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// Atomically set one bit in the architecture's total seq-cst order and
  /// return whether it was already set; nil means the index is outside the
  /// bitmap.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndSetSeqCst(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseOrSeqCst(location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// Atomically clear one bit with relaxed ordering and return whether it
  /// was set before the operation; nil means the index is outside the bitmap.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearRelaxed(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseAndRelaxed(~location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// Atomically clear one bit with acquire ordering and return whether it
  /// was set before the operation; nil means the index is outside the bitmap.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearAcquire(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseAndAcquire(~location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// Atomically clear one bit with release ordering and return whether it
  /// was set before the operation; nil means the index is outside the bitmap.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearRelease(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseAndRelease(~location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// Atomically clear one bit with acq_rel ordering and return whether it
  /// was set before the operation; nil means the index is outside the bitmap.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearAcqRel(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseAndAcqRel(~location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// Atomically clear one bit in the architecture's total seq-cst order and
  /// return whether it was set before the operation; nil means the index is
  /// outside the bitmap.
  // Invariant: `location` range-checks the bit before forming the word
  // pointer; mutation is one atomic read-modify-write on that word.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func testAndClearSeqCst(_ bit: Int) -> Bool? {
    guard let location = unsafe location(bit) else { return nil }
    let old = unsafe location.word.pointee.bitwiseAndSeqCst(~location.mask).oldValue
    return unsafe old & location.mask != 0
  }

  /// First set bit in index order observed with acquire ordering, or nil
  /// when no valid bit is set. This is a linear scan of atomic words and is
  /// a snapshot of independent bits, not an atomic multiword bitmap value.
  // Invariant: Word indexes are formed below `wordCount`, which the backing
  // initializer proved is inside `words`; every load is atomic.
  @_semantics("tarwin.context.any")
  public borrowing func firstSetAcquire() -> Int? {
    let count = Self.wordCount(forBitCount: bitCount)
    guard let base = unsafe words.baseAddress else { return nil }
    for wordIndex in 0..<count {
      let word = unsafe base.advanced(by: wordIndex).pointee.loadAcquire() & validMask(wordIndex: wordIndex)
      if word != 0 { return wordIndex * 64 + word.trailingZeroBitCount }
    }
    return nil
  }

  /// First clear bit in index order observed with acquire ordering, or nil
  /// when the bitmap is full. This is a linear scan of atomic words and is a
  /// snapshot of independent bits, not an atomic multiword bitmap value.
  // Invariant: Word indexes are formed below `wordCount`, which the backing
  // initializer proved is inside `words`; every load is atomic.
  @_semantics("tarwin.context.any")
  public borrowing func firstClearAcquire() -> Int? {
    let count = Self.wordCount(forBitCount: bitCount)
    guard let base = unsafe words.baseAddress else { return nil }
    for wordIndex in 0..<count {
      let valid = validMask(wordIndex: wordIndex)
      let inverse = unsafe ~base.advanced(by: wordIndex).pointee.loadAcquire() & valid
      if inverse != 0 { return wordIndex * 64 + inverse.trailingZeroBitCount }
    }
    return nil
  }

  /// Bits of `wordIndex` belonging to the half-open run starting at `start`
  /// and lasting `length` bits. Bits beyond `bitCount` are never part of the
  /// mask even when the final word has spare lanes.
  // Invariant: All arithmetic is on indexes already bounded by `bitCount` at
  // the public entry; the shift counts are reduced below 64 by construction
  // before use.
  @_semantics("tarwin.context.any")
  private func runMask(wordIndex: Int, start: Int, length: Int) -> UInt64 {
    let wordStart = wordIndex * 64
    let wordEnd = wordStart + min(64, bitCount - wordStart)
    let runEnd = start + length
    let lower = max(start, wordStart)
    let upper = min(runEnd, wordEnd)
    guard lower < upper else { return 0 }
    let width = upper - lower
    let lowMask = width == 64 ? UInt64.max : (UInt64(1) << UInt64(width)) - 1
    return lowMask << UInt64(lower - wordStart)
  }

  /// First aligned start inside one clear run, or nil when the run cannot
  /// hold `length` bits at a multiple of `alignment`. `runEnd` is exclusive.
  /// The bit index zero is aligned for every valid alignment, so an alignment
  /// wider than the bitmap is still exact rather than invalid in itself.
  // Invariant: All inputs are nonnegative, `runEnd >= runStart`, and the
  // power-of-two alignment was validated by the caller. The rounding addition
  // is explicitly refused before it can overflow Int.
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

  /// Locate a clear run in a per-word snapshot. The snapshot is not one
  /// atomic multiword value; the claiming half of the operation validates
  /// every word again with compare-exchange. This scan exists only to choose
  /// the first candidate in index order. With an alignment above one it is
  /// the first start in index order that is a multiple of that power of two
  /// and begins a sufficiently long clear run.
  // Invariant: Word indexes are formed below `wordCount`, which the backing
  // initializer proved is inside `words`; every load is atomic. `runStart`
  // and the exclusive end passed to `alignedRunCandidate` are bit positions
  // already formed below or equal to `bitCount`, so their subtraction cannot
  // wrap.
  @_semantics("tarwin.context.any")
  private borrowing func firstClearRunCandidate(length: Int, alignment: Int) -> Int? {
    let count = Self.wordCount(forBitCount: bitCount)
    guard let base = unsafe words.baseAddress else { return nil }
    var consecutive = 0
    var runStart = 0
    for wordIndex in 0..<count {
      let free = unsafe ~base.advanced(by: wordIndex).pointee.loadAcquire()
        & validMask(wordIndex: wordIndex)
      let bitsInWord = min(64, bitCount - wordIndex * 64)
      for offset in 0..<bitsInWord {
        let position = wordIndex * 64 + offset
        if free & (UInt64(1) << UInt64(offset)) != 0 {
          if consecutive == 0 { runStart = position }
          consecutive += 1
          if consecutive >= length,
            let candidate = Self.alignedRunCandidate(
              runStart: runStart, runEnd: position + 1, length: length, alignment: alignment)
          {
            return candidate
          }
        } else {
          consecutive = 0
        }
      }
    }
    return nil
  }

  /// Clear exactly the run bits in successfully claimed words before
  /// `failedWordIndex`. Because the claiming compare-exchanges proved those
  /// bits clear before setting them, no competing claimant can own one of
  /// them; clearing the same mask therefore rolls back only this claim's
  /// transitions. Bits outside the mask may change concurrently and are not
  /// touched.
  // Invariant: Every index is derived from a run already bounded by
  // `bitCount`; each rollback mutation is one atomic read-modify-write.
  @_semantics("tarwin.context.any")
  private borrowing func rollbackRun(start: Int, length: Int, before failedWordIndex: Int) {
    guard let base = unsafe words.baseAddress else { return }
    var wordIndex = start / 64
    while wordIndex < failedWordIndex {
      let mask = runMask(wordIndex: wordIndex, start: start, length: length)
      if mask != 0 {
        _ = unsafe base.advanced(by: wordIndex).pointee.bitwiseAndAcqRel(~mask)
      }
      wordIndex += 1
    }
  }

  /// Claim every bit of a run already chosen inside the bitmap. True means
  /// the caller owns the whole extent exactly once. False means either an
  /// overlapping bit was already owned or contention made the run unavailable;
  /// every word this operation had claimed before discovering that failure is
  /// rolled back first, so no partial ownership escapes with the false result.
  ///
  /// The run is not one multiword atomic publication and other processors can
  /// transiently observe a partial claim or rollback. As with first-fit
  /// claiming this is correct for allocation maps whose bits mean only
  /// “unavailable”, not for multiword state publication.
  // Invariant: The public entry checks the closed extent against `bitCount`
  // before this helper runs. Every word-local mask is masked to valid bits,
  // every claim is an atomic compare-exchange, and rollback receives the first
  // unclaimed word index so it cannot clear another owner's bit.
  @_semantics("tarwin.context.any")
  private borrowing func claimValidatedRun(start: Int, length: Int) -> Bool {
    guard let base = unsafe words.baseAddress else { return false }
    let firstWord = start / 64
    let lastWord = (start + length - 1) / 64
    var wordIndex = firstWord
    var failed = false
    while wordIndex <= lastWord {
      let mask = runMask(wordIndex: wordIndex, start: start, length: length)
      let word = unsafe base.advanced(by: wordIndex)
      while true {
        let old = unsafe word.pointee.loadAcquire()
        if old & mask != 0 {
          failed = true
          break
        }
        if unsafe word.pointee.compareExchangeAcqRel(expected: old, desired: old | mask).exchanged {
          break
        }
      }
      if failed { break }
      wordIndex += 1
    }
    if !failed { return true }
    rollbackRun(start: start, length: length, before: wordIndex)
    return false
  }

  /// Claim exactly the contiguous extent beginning at `start`. This is the
  /// reservation form for memory or device resources whose placement is fixed
  /// by external evidence; use the first-fit forms when placement is the
  /// allocator's choice. A false answer transfers no ownership: every bit this
  /// operation claimed is restored and bits owned by others are never touched.
  // Invariant: The subtraction in the extent check cannot wrap because both
  // inputs are checked nonnegative first. `claimValidatedRun` performs every
  // atomic mutation and rollback under the extent proof.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func claimRun(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= bitCount - start else { return false }
    return claimValidatedRun(start: start, length: length)
  }

  /// Claim the first contiguous run of `length` clear bits whose first bit
  /// is a multiple of `alignment`. The alignment must be a nonzero power of
  /// two in bit-index units; alignment one is the ordinary first-fit form.
  /// A successful claimant owns every bit of the returned run exactly once:
  /// no overlapping claimant can win any of those bits because each word
  /// transition is compare-exchanged from a value in which the whole
  /// word-local part of the run is clear. Contention after some words have
  /// been claimed rolls those words back before retrying, so failure and
  /// retry never leak ownership.
  ///
  /// The run is not one multiword atomic publication and other processors can
  /// transiently observe a partially claimed or partially rolled-back run.
  /// This is correct for allocation maps whose bits mean only “unavailable”;
  /// do not use the bits as a multiword state publication. Selection scans
  /// are linear in the bitmap width and contention retries are unbounded in
  /// the usual compare-exchange sense. Use a partitioned or externally
  /// serialized allocator when a bounded multiword transaction is required.
  // Invariant: Word indexes are derived from a run first checked against
  // `bitCount`; `runMask` removes spare final-word bits and every mutation is
  // an atomic compare-exchange or rollback read-modify-write. The alignment
  // power-of-two proof is established before candidate scanning relies on it.
  @_semantics("tarwin.context.any")
  public borrowing func claimFirstClearRun(length: Int, alignment: Int) -> Int? {
    guard length > 0, length <= bitCount, alignment > 0,
      alignment & (alignment - 1) == 0
    else { return nil }
    while true {
      guard let start = firstClearRunCandidate(length: length, alignment: alignment) else {
        return nil
      }
      if claimValidatedRun(start: start, length: length) { return start }
    }
  }

  /// Claim the first contiguous run of `length` clear bits. This is the
  /// alignment-one form of `claimFirstClearRun(length:alignment:)`; its
  /// ownership and publication boundaries are exactly those documented there.
  // Invariant: One is a valid power-of-two alignment, so the generalized
  // operation performs the validated scan, atomic claims and rollback.
  @_semantics("tarwin.context.any")
  public borrowing func claimFirstClearRun(length: Int) -> Int? {
    claimFirstClearRun(length: length, alignment: 1)
  }

  /// Clear an owned contiguous run with release ordering on every affected
  /// word and return whether the extent is inside the bitmap. The caller must
  /// own the bits; the primitive deliberately has no owner table. Like the
  /// claiming operation this is exact independence for every bit, not one
  /// multiword atomic transition.
  // Invariant: `start` and `length` are bounds-checked before use; every
  // word-local mask is masked to valid bits and mutated atomically.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func clearRunRelease(start: Int, length: Int) -> Bool {
    guard start >= 0, length > 0, length <= bitCount - start,
      let base = unsafe words.baseAddress
    else { return false }
    var wordIndex = start / 64
    let lastWord = (start + length - 1) / 64
    while wordIndex <= lastWord {
      let mask = runMask(wordIndex: wordIndex, start: start, length: length)
      _ = unsafe base.advanced(by: wordIndex).pointee.bitwiseAndRelease(~mask)
      wordIndex += 1
    }
    return true
  }

  /// Claim the first clear bit with one compare-exchange per contention
  /// retry. The successful claimant receives the bit exactly once; concurrent
  /// claimants cannot receive the same transition because only the transition
  /// from clear to set wins the word's atomic race. Nil means every valid bit
  /// was already set at the scan that observed it.
  ///
  /// The scan is linear in the fixed word count. Use
  /// `KernelAtomicSummaryBitset` where shared-processor selection must be
  /// independent of bitmap width, or a partitioned allocator where ownership
  /// can be split before allocation.
  // Invariant: Word indexes are formed below `wordCount`, which the backing
  // initializer proved is inside `words`; every word access is atomic, and a
  // claimed index is masked to the valid bits of its word.
  @_semantics("tarwin.context.any")
  public borrowing func claimFirstClear() -> Int? {
    let count = Self.wordCount(forBitCount: bitCount)
    guard let base = unsafe words.baseAddress else { return nil }
    for wordIndex in 0..<count {
      let word = unsafe base.advanced(by: wordIndex)
      let valid = validMask(wordIndex: wordIndex)
      while true {
        let old = unsafe word.pointee.loadAcquire()
        let clear = ~old & valid
        if clear == 0 { break }
        let offset = clear.trailingZeroBitCount
        let desired = old | (UInt64(1) << UInt64(offset))
        if unsafe word.pointee.compareExchangeAcqRel(expected: old, desired: desired).exchanged {
          return wordIndex * 64 + offset
        }
      }
    }
    return nil
  }
}
