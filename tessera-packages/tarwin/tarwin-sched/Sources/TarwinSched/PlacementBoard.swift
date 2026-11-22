import Synchronization

/// One cache line's worth of the placement board. A CPU's own cell is
/// written only by that CPU's run queue, and the padding keeps any two cells'
/// words a line apart, so publishing a load change never bounces a line
/// another CPU publishes on.
public struct SchedulerPlacementCell: ~Copyable {
  let word: Atomic<UInt64>
  private let padding: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
    (0, 0, 0, 0, 0, 0, 0)

  @_semantics("tarwin.context.any")
  public init() { word = Atomic(0) }
}

/// The published placement state of every CPU: what wake-up placement
/// (section 12.8) reads instead of visiting each CPU's run queue.
///
/// Each run queue publishes its own runnable load and whether a thread is
/// executing whenever either changes, into its own cell. Three bitmaps index
/// the cells by board slot: the slots with no runnable thread, the slots with
/// a runnable thread that is not executing (work an idle CPU could pull), and
/// the slots whose CPU is online. A one-word summary for each of the first two
/// names the bitmap words that hold such a slot, so finding the first unloaded
/// or waiting online slot of a slot range reads a bounded number of words
/// however many CPUs the machine has.
///
/// Every word is atomic. A reader that holds no queue lock sees a value that
/// was true at some recent instant; placement treats it as a ranking hint and
/// takes every admission decision from the queue itself.
///
/// The board is a handle on caller-pinned cells: copies name the same cells.
/// The cells outlive every run queue attached to the board.
@safe
public struct SchedulerPlacementBoard: @unchecked Sendable {
  /// Bit set in a published cell while a thread executes on the CPU.
  @_semantics("tarwin.context.any")
  static var runningBit: UInt64 { 1 << 63 }

  /// The most CPUs one board indexes: one summary word names 64 bitmap words.
  @_semantics("tarwin.context.any")
  public static var maximumCPUs: Int { 4_096 }

  private let cells: UnsafeMutablePointer<SchedulerPlacementCell>
  public let cpuCount: Int
  private let bitmapWords: Int

  /// Cells a board for `cpus` CPUs occupies, or nil beyond `maximumCPUs`.
  @_semantics("tarwin.context.any")
  public static func cellCount(cpus: Int) -> Int? {
    guard cpus > 0, cpus <= maximumCPUs else { return nil }
    return cpus + 3 * ((cpus + 63) >> 6) + 2
  }

  /// Lay a board for `cpus` CPUs over `storage`. Every slot starts online
  /// and unloaded with nothing running, which is the state of a run queue
  /// that has not been given a thread.
  // Invariant: The caller passes a buffer valid for its count and keeps it
  // pinned for the lifetime of the board and of every queue attached to it.
  // The count is checked against `cellCount` before any cell is initialized,
  // and every index is below that count.
  @_semantics("tarwin.context.any")
  public init?(storage: UnsafeMutableBufferPointer<SchedulerPlacementCell>, cpus: Int) {
    guard let needed = Self.cellCount(cpus: cpus), storage.count >= needed,
      let base = storage.baseAddress
    else { return nil }
    for i in 0..<needed { unsafe (base + i).initialize(to: SchedulerPlacementCell()) }
    unsafe cells = unsafe base
    cpuCount = cpus
    bitmapWords = (cpus + 63) >> 6
    for word in 0..<bitmapWords {
      let bits = word == bitmapWords - 1 && cpus & 63 != 0
        ? (UInt64(1) << UInt64(cpus & 63)) - 1 : UInt64.max
      unsafe cells[cpus + word].word.store(bits, ordering: .relaxed)
      unsafe cells[cpus + bitmapWords + word].word.store(bits, ordering: .relaxed)
    }
    let summary = bitmapWords == 64 ? UInt64.max : (UInt64(1) << UInt64(bitmapWords)) - 1
    unsafe cells[cpus + 3 * bitmapWords].word.store(summary, ordering: .sequentiallyConsistent)
  }

  /// The two indexes a run queue maintains over its slot.
  enum Index {
    case unloaded
    case waiting
  }

  // Invariant: `word` is below `bitmapWords`, so the index is one of the
  // bitmap cells the initializer laid out for `index`.
  @_semantics("tarwin.context.any")
  private func indexWord(
    _ index: Index, _ word: Int
  ) -> UnsafeMutablePointer<SchedulerPlacementCell> {
    switch index {
    case .unloaded: unsafe cells + (cpuCount + word)
    case .waiting: unsafe cells + (cpuCount + 2 * bitmapWords + word)
    }
  }

  // Invariant: The two summary cells are the last ones the initializer laid
  // out.
  @_semantics("tarwin.context.any")
  private func indexSummary(_ index: Index) -> UnsafeMutablePointer<SchedulerPlacementCell> {
    switch index {
    case .unloaded: unsafe cells + (cpuCount + 3 * bitmapWords)
    case .waiting: unsafe cells + (cpuCount + 3 * bitmapWords + 1)
    }
  }

  /// Put `slot` in `index` or take it out, keeping the index's summary.
  // Invariant: The caller checked `slot` against `cpuCount`, so the bitmap
  // word index derived from it is below `bitmapWords`.
  @_semantics("tarwin.context.any")
  private func setIndexed(_ index: Index, slot: Int, _ member: Bool) {
    let word = slot >> 6
    let bit = UInt64(1) << UInt64(slot & 63)
    let wordBit = UInt64(1) << UInt64(word)
    if member {
      // Bit first, summary second: a reader that sees the summary bit finds
      // the slot; one that misses it sees the old state a moment longer.
      _ = unsafe indexWord(index, word).pointee.word.bitwiseOr(
        bit, ordering: .sequentiallyConsistent)
      _ = unsafe indexSummary(index).pointee.word.bitwiseOr(
        wordBit, ordering: .sequentiallyConsistent)
    } else {
      let remaining = unsafe indexWord(index, word).pointee.word.bitwiseAnd(
        ~bit, ordering: .sequentiallyConsistent
      ).newValue
      if remaining == 0 {
        _ = unsafe indexSummary(index).pointee.word.bitwiseAnd(
          ~wordBit, ordering: .sequentiallyConsistent)
        // Another CPU of this word may have entered the index between the
        // two steps and had its summary bit cleared here: put it back. A
        // summary bit over an empty word only costs a reader one extra word.
        if unsafe indexWord(index, word).pointee.word.load(ordering: .sequentiallyConsistent) != 0 {
          _ = unsafe indexSummary(index).pointee.word.bitwiseOr(
            wordBit, ordering: .sequentiallyConsistent)
        }
      }
    }
  }

  /// Whether a published word describes a queue with a runnable thread that
  /// is not the executing one.
  @_semantics("tarwin.context.any")
  private static func hasWaiting(_ value: UInt64) -> Bool {
    (value & ~runningBit) > (value & runningBit != 0 ? 1 : 0)
  }

  /// Return `slot` to the state of a queue with no thread, whatever an
  /// earlier queue left published there. A run queue calls this once when it
  /// is attached, before its first `publish`.
  // Invariant: `slot` is checked against `cpuCount` before its cell is used.
  @_semantics("tarwin.context.any")
  func claim(slot: Int) {
    guard slot >= 0, slot < cpuCount else { return }
    unsafe cells[slot].word.store(0, ordering: .releasing)
    setIndexed(.unloaded, slot: slot, true)
    setIndexed(.waiting, slot: slot, false)
  }

  // Invariant: `word` is below `bitmapWords`, so the index is one of the
  // online-bitmap cells the initializer laid out.
  @_semantics("tarwin.context.any")
  private func onlineWord(_ word: Int) -> UnsafeMutablePointer<SchedulerPlacementCell> {
    unsafe cells + (cpuCount + bitmapWords + word)
  }

  /// Publish one CPU's runnable load and whether a thread executes there.
  /// Only that CPU's run queue calls this, under its own lock, so the cell and
  /// its bitmap bits have one writer. Returns the published word; the queue
  /// keeps it and skips the call while nothing changed.
  // Invariant: `slot` is checked against `cpuCount`; the bitmap word index
  // derived from it is below `bitmapWords`.
  @_semantics("tarwin.context.any")
  func publish(slot: Int, load: UInt32, running: Bool, previous: UInt64) -> UInt64 {
    let value = UInt64(load) | (running ? Self.runningBit : 0)
    guard slot >= 0, slot < cpuCount, value != previous else { return previous }
    unsafe cells[slot].word.store(value, ordering: .releasing)
    let wasUnloaded = previous & ~Self.runningBit == 0
    if wasUnloaded != (load == 0) { setIndexed(.unloaded, slot: slot, load == 0) }
    let waiting = Self.hasWaiting(value)
    if Self.hasWaiting(previous) != waiting { setIndexed(.waiting, slot: slot, waiting) }
    return value
  }

  /// The runnable load last published for `slot`.
  // Invariant: `slot` is checked against `cpuCount` before its cell is read.
  @_semantics("tarwin.context.any")
  public func load(slot: Int) -> UInt32 {
    guard slot >= 0, slot < cpuCount else { return 0 }
    return UInt32(truncatingIfNeeded: unsafe cells[slot].word.load(ordering: .acquiring))
  }

  /// Whether `slot` last published an executing thread.
  // Invariant: `slot` is checked against `cpuCount` before its cell is read.
  @_semantics("tarwin.context.any")
  public func isRunning(slot: Int) -> Bool {
    guard slot >= 0, slot < cpuCount else { return false }
    return unsafe cells[slot].word.load(ordering: .acquiring) & Self.runningBit != 0
  }

  /// Record a CPU going offline or coming back. The hotplug path calls this;
  /// an offline slot is never offered by `firstUnloadedOnline`.
  // Invariant: `slot` is checked against `cpuCount`; the bitmap word index
  // derived from it is below `bitmapWords`.
  @_semantics("tarwin.context.any")
  public func setOnline(slot: Int, _ online: Bool) {
    guard slot >= 0, slot < cpuCount else { return }
    let bit = UInt64(1) << UInt64(slot & 63)
    if online {
      _ = unsafe onlineWord(slot >> 6).pointee.word.bitwiseOr(bit, ordering: .sequentiallyConsistent)
    } else {
      _ = unsafe onlineWord(slot >> 6).pointee.word.bitwiseAnd(~bit, ordering: .sequentiallyConsistent)
    }
  }

  // Invariant: `slot` is checked against `cpuCount`; the bitmap word index
  // derived from it is below `bitmapWords`.
  @_semantics("tarwin.context.any")
  public func isOnline(slot: Int) -> Bool {
    guard slot >= 0, slot < cpuCount else { return false }
    return unsafe onlineWord(slot >> 6).pointee.word.load(ordering: .acquiring)
      & (UInt64(1) << UInt64(slot & 63)) != 0
  }

  /// The lowest online slot in `start..<end` with no runnable thread. The
  /// summary word skips every bitmap word without an unloaded slot, so the
  /// cost is bounded by the board's fixed word count, not by the CPUs between
  /// `start` and the answer.
  @_semantics("tarwin.context.any")
  public func firstUnloadedOnline(from start: Int, below end: Int) -> Int? {
    firstOnline(.unloaded, from: start, below: end)
  }

  /// The lowest online slot in `start..<end` with a runnable thread that is
  /// not executing, at the same bounded cost as `firstUnloadedOnline`.
  @_semantics("tarwin.context.any")
  public func firstWaitingOnline(from start: Int, below end: Int) -> Int? {
    firstOnline(.waiting, from: start, below: end)
  }

  // Invariant: `start` and `end` are clamped to `0...cpuCount`, so every word
  // index is below `bitmapWords`.
  @_semantics("tarwin.context.any")
  private func firstOnline(_ index: Index, from start: Int, below end: Int) -> Int? {
    let end = min(end, cpuCount)
    guard start >= 0, start < end else { return nil }
    let lastWord = (end - 1) >> 6
    var word = start >> 6
    var mask = UInt64.max << UInt64(start & 63)
    while true {
      var bits = unsafe indexWord(index, word).pointee.word.load(ordering: .acquiring)
        & onlineWord(word).pointee.word.load(ordering: .acquiring) & mask
      if word == lastWord, end & 63 != 0 { bits &= (UInt64(1) << UInt64(end & 63)) - 1 }
      if bits != 0 { return word << 6 + bits.trailingZeroBitCount }
      guard word < lastWord, word < 63 else { return nil }
      let later = unsafe indexSummary(index).pointee.word.load(ordering: .acquiring)
        & (UInt64.max << UInt64(word + 1))
      guard later != 0 else { return nil }
      word = later.trailingZeroBitCount
      guard word <= lastWord else { return nil }
      mask = .max
    }
  }
}
