/// Fixed boot storage for the scheduler's section 12.11 target meters.
///
/// A kernel composition needs one independently written meter for every CPU
/// and one further meter into which rare diagnostics readout can aggregate.
/// This handle lays exactly those meters over caller-pinned words. Meter
/// storage starts on a 64-byte boundary, and a meter's byte extent is a
/// whole number of 64-byte lines, so a hot write on one CPU never shares a
/// cache line with another CPU's meter. The aggregate follows the same
/// layout and is disjoint from every CPU meter, as
/// `KernelScheduler.collectTargetMeasuresLocked` requires.
///
/// Construction initializes every meter once. Access constructs only the
/// small handle over storage that is already initialized; it never zeroes or
/// reallocates measurement memory. Copies of this composition and of the
/// meter handles name the same pinned words. The caller keeps the storage
/// pinned for as long as any scheduler CPU or diagnostics reader can use it.
@safe
public struct SchedulerTargetMeterComposition: @unchecked Sendable {
  /// Alignment the per-CPU isolation layout depends on.
  @_semantics("tarwin.context.any")
  public static var cacheLineBytes: Int { 64 }

  /// Processors with independent meters. The aggregate is not counted here.
  public let cpuCount: Int

  private let words: UnsafeMutableBufferPointer<UInt64>

  /// Words needed for `cpuCount` per-CPU meters plus the aggregate meter, or
  /// nil when the processor count cannot form exact fixed storage.
  @_semantics("tarwin.context.any")
  public static func storageWords(cpuCount: Int) -> Int? {
    guard cpuCount > 0, cpuCount <= SchedulerPlacementBoard.maximumCPUs else { return nil }
    let (meterCount, countOverflow) = cpuCount.addingReportingOverflow(1)
    let (words, wordOverflow) = meterCount.multipliedReportingOverflow(
      by: SchedulerTargetMeter.storageWords)
    guard !countOverflow, !wordOverflow else { return nil }
    return words
  }

  /// Initialize the complete meter set in `storage`. Every meter is zeroed
  /// exactly once here. Nil when the processor count, storage extent or base
  /// alignment cannot prove the cache-line isolation above; validation is
  /// completed before any meter word is written.
  // Invariant: the caller of this `@unsafe` initializer pins `storage`, and
  // lets no one else write it, for the lifetime of every handle this
  // composition vends. Only the first
  // `Self.storageWords(cpuCount:)` words are part of the composition; any
  // larger tail remains the caller's padding.
  @_semantics("tarwin.context.any")
  @unsafe public init?(cpuCount: Int, storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let needed = Self.storageWords(cpuCount: cpuCount), storage.count >= needed,
      let base = storage.baseAddress,
      UInt(bitPattern: base) & UInt(Self.cacheLineBytes - 1) == 0,
      (SchedulerTargetMeter.storageWords * MemoryLayout<UInt64>.stride)
        % Self.cacheLineBytes == 0
    else { return nil }

    for index in 0...cpuCount {
      let start = unsafe base.advanced(by: index * SchedulerTargetMeter.storageWords)
      let meterStorage = unsafe UnsafeMutableBufferPointer(
        start: start, count: SchedulerTargetMeter.storageWords)
      guard unsafe SchedulerTargetMeter(storage: meterStorage) != nil else { return nil }
    }

    self.cpuCount = cpuCount
    unsafe words = unsafe storage
  }

  // Invariant: `index` is validated by the caller against `cpuCount` for a
  // CPU meter, or equals `cpuCount` for the aggregate. The stride and total
  // extent were validated by the initializer.
  @_semantics("tarwin.context.any")
  private func storage(of index: Int) -> UnsafeMutableBufferPointer<UInt64> {
    let start = unsafe words.baseAddress!.advanced(by: index * SchedulerTargetMeter.storageWords)
    return unsafe UnsafeMutableBufferPointer(
      start: start, count: SchedulerTargetMeter.storageWords)
  }

  /// The pinned meter of one CPU, or nil outside the composed processor set.
  /// Repeated calls borrow the same initialized words rather than resetting
  /// them.
  @_semantics("tarwin.context.any")
  public func meter(on cpu: Int) -> SchedulerTargetMeter? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe SchedulerTargetMeter(borrowing: storage(of: cpu))
  }

  /// The separate pinned meter into which diagnostics may fold every CPU's
  /// measurements. It is never one of the CPU meters.
  public var aggregate: SchedulerTargetMeter {
    @_semantics("tarwin.context.any")
    get {
      // The initializer validated every index through `cpuCount`; borrowing
      // only forms the handle over that fixed extent.
      return unsafe SchedulerTargetMeter(borrowing: storage(of: cpuCount))
    }
  }
}
