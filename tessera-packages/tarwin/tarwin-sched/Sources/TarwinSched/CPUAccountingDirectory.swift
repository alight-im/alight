import TarwinTime

/// Caller-pinned binding record for one accounting subject. The pointers are
/// kernel object storage owned by the caller; the directory never copies,
/// allocates or extends their lifetime. Every member is private to the
/// directory, which reaches the slots only through the pinned buffer its
/// `@unsafe` initializer was vouched for, so the record type itself offers
/// no unsafe operation.
@safe
public struct CPUAccountingBindingSlot {
  fileprivate var thread: UInt64 = 0
  fileprivate var process: UInt64 = 0
  fileprivate var threadClock: UnsafeMutablePointer<ThreadCPUTime>?
  fileprivate var processClock: UnsafeMutablePointer<ProcessCPUTime>?
  fileprivate var open = false
  fileprivate var active = false
  fileprivate var bucketNext = -1

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Fixed-storage production implementation of the scheduler CPU-accounting
/// binding. Lookup is an exact-match hash over kernel-owned thread KOIDs, so
/// dispatch cost does not grow with the machine's maximum thread population.
///
/// The composition registers each thread's caller-owned `ThreadCPUTime` and
/// its process's caller-owned `ProcessCPUTime` when those objects are made,
/// and unbinds the thread only after its final accounting run has closed. The
/// buffers are pinned, exclusively this directory's and non-aliased. The
/// bucket count must be a power of two at least the slot count; invalid index
/// geometry makes insertion fail closed rather than degrading into a scan.
@safe
public struct FixedCPUAccountingBinding: SchedulerCPUAccountingBinding, ~Copyable {
  private let slots: UnsafeMutableBufferPointer<CPUAccountingBindingSlot>
  private let buckets: UnsafeMutableBufferPointer<Int>
  private let indexesUsable: Bool
  private var freeHead = -1
  public private(set) var liveCount = 0

  // Invariant: The caller of this `@unsafe` initializer vouches that both
  // buffers are pinned, exclusive to this directory and non-aliased for the
  // directory's lifetime. Every element is initialized through its own
  // buffer indices.
  @_semantics("tarwin.context.any")
  @unsafe public init(
    storage: UnsafeMutableBufferPointer<CPUAccountingBindingSlot>,
    index: UnsafeMutableBufferPointer<Int>
  ) {
    unsafe slots = unsafe storage
    unsafe buckets = unsafe index
    indexesUsable = !storage.isEmpty && index.count >= storage.count
      && index.count > 0 && (index.count & (index.count - 1)) == 0
    for i in index.indices { unsafe index[i] = -1 }
    for i in storage.indices {
      unsafe storage[i] = CPUAccountingBindingSlot()
      unsafe storage[i].bucketNext = i + 1 == storage.count ? -1 : i + 1
    }
    if !storage.isEmpty { freeHead = 0 }
  }

  @_semantics("tarwin.context.any")
  private static func bucket(for thread: UInt64, count: Int) -> Int {
    Int(mixedKernelThreadID(thread) & UInt64(count - 1))
  }

  // Invariant: `slots` and `buckets` are the initializer's storage. Every
  // bucket head and link is -1 or an index this type stored in `slots`, and
  // bucket selection is masked by the power-of-two index count.
  @_semantics("tarwin.context.any")
  private func slotIndex(for thread: UInt64) -> Int? {
    guard indexesUsable else { return nil }
    var index = unsafe buckets[Self.bucket(for: thread, count: buckets.count)]
    while index != -1 {
      let slot = unsafe slots[index]
      if slot.active && slot.thread == thread { return index }
      index = slot.bucketNext
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  public func isBound(_ thread: UInt64) -> Bool {
    slotIndex(for: thread) != nil
  }

  // Invariant: `slots` and `buckets` are the initializer's storage; `index`
  // is a live slot found through the bucket chain being unlinked.
  @_semantics("tarwin.context.any")
  private mutating func unlink(_ index: Int, thread: UInt64) {
    let bucket = unsafe Self.bucket(for: thread, count: buckets.count)
    var previous = -1
    var current = unsafe buckets[bucket]
    while current != -1 {
      if current == index {
        if previous == -1 {
          unsafe buckets[bucket] = unsafe slots[current].bucketNext
        } else {
          unsafe slots[previous].bucketNext = unsafe slots[current].bucketNext
        }
        return
      }
      previous = current
      current = unsafe slots[current].bucketNext
    }
  }

  /// Register one accounting subject. The caller vouches that both clock
  /// objects remain pinned and exclusively owned by the kernel object graph
  /// until `unbind` succeeds. Binding refuses wrong clock identities,
  /// duplicates, malformed index storage and a full table.
  // Invariant: Stores the caller's pinned clock pointers only after their
  // visible subject identities agree with the binding key.
  @_semantics("tarwin.context.any")
  @unsafe @discardableResult
  public mutating func bind(
    thread: UInt64, process: UInt64,
    threadClock: UnsafeMutablePointer<ThreadCPUTime>,
    processClock: UnsafeMutablePointer<ProcessCPUTime>
  ) -> Bool {
    guard indexesUsable, thread != 0, process != 0, freeHead != -1,
      unsafe threadClock.pointee.id == thread,
      unsafe threadClock.pointee.process == process,
      unsafe processClock.pointee.id == process,
      slotIndex(for: thread) == nil
    else { return false }
    let index = freeHead
    freeHead = unsafe slots[index].bucketNext
    unsafe slots[index] = CPUAccountingBindingSlot()
    unsafe slots[index].thread = thread
    unsafe slots[index].process = process
    unsafe slots[index].threadClock = threadClock
    unsafe slots[index].processClock = processClock
    unsafe slots[index].active = true
    let bucket = unsafe Self.bucket(for: thread, count: buckets.count)
    unsafe slots[index].bucketNext = unsafe buckets[bucket]
    unsafe buckets[bucket] = index
    liveCount += 1
    return true
  }

  /// Remove an inactive binding. An open run keeps the binding present: the
  /// object graph must first finish or fatally latch that accounting run, so
  /// the clock pointers can never be reused under a live token.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func unbind(thread: UInt64) -> Bool {
    guard let index = slotIndex(for: thread), unsafe !slots[index].open else { return false }
    unlink(index, thread: thread)
    unsafe slots[index] = CPUAccountingBindingSlot()
    unsafe slots[index].bucketNext = freeHead
    freeHead = index
    liveCount -= 1
    return true
  }

  // Invariant: `slots` is the initializer's pinned storage. The slot was
  // inserted under `indexesUsable`, its clock pointers came from a successful
  // `@unsafe bind`, and at most one run is open for its thread.
  @_semantics("tarwin.context.any")
  public mutating func begin(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? {
    guard let index = slotIndex(for: thread), unsafe !slots[index].open,
      let threadClock = unsafe slots[index].threadClock,
      let processClock = unsafe slots[index].processClock
    else { return nil }
    guard let run = unsafe processClock.pointee.begin(
      &threadClock.pointee, on: cpu, counter: counter)
    else { return nil }
    unsafe slots[index].open = true
    return run
  }

  // Invariant: `run` is the opaque token returned by `begin`; its public
  // subject selects the binding, while the process clock's own process,
  // thread, lane and epoch checks decide whether the token is genuine.
  @_semantics("tarwin.context.any")
  public mutating func end(_ run: CPUTimeRun, counter: UInt64) -> Bool {
    guard let index = slotIndex(for: run.thread), unsafe slots[index].open,
      let threadClock = unsafe slots[index].threadClock,
      let processClock = unsafe slots[index].processClock
    else { return false }
    guard unsafe processClock.pointee.end(run, thread: &threadClock.pointee, counter: counter)
    else { return false }
    unsafe slots[index].open = false
    return true
  }

  /// Paravirtual form of `begin`, shared with the fixed scheduler binding so
  /// lookup, duplicate-open validation and clock ownership cannot diverge.
  /// `monotonic` is the serialized scheduler boundary instant used by the
  /// steal-time charge cursor, not a raw architectural counter. Nil means the
  /// thread is not bound or already has an open run; the time package's own
  /// outcome distinguishes charge-cursor refusal from process-clock refusal.
  // Invariant: as `begin`; the charge machine is serialized by the same
  // scheduler lock as this directory, and its post-boundary cursor is the
  // only counter sample given to the pinned process clock.
  @_semantics("tarwin.context.any")
  mutating func beginParavirtual(
    thread: UInt64, cpu: Int, at monotonic: UInt64,
    chargeMachine: inout ParavirtualCPUChargeMachine, barrier: () -> Void
  ) -> ParavirtualCPUThreadBegin? {
    guard let index = slotIndex(for: thread), unsafe !slots[index].open,
      let threadClock = unsafe slots[index].threadClock,
      let processClock = unsafe slots[index].processClock
    else { return nil }
    let outcome = unsafe chargeMachine.beginThreadAccounting(
      process: &processClock.pointee, thread: &threadClock.pointee,
      cpu: cpu, at: monotonic, barrier: barrier)
    if case .begun(_, let run) = outcome {
      unsafe slots[index].open = true
      _ = run
    }
    return outcome
  }

  /// Paravirtual form of `end`. A charge refusal or process-clock refusal
  /// leaves `open` set because no process run was closed; that is deliberate
  /// terminal accounting evidence, not a token leak that a later unrelated
  /// boundary may silently reuse. Only `.ended` closes the directory's open
  /// half after `ProcessCPUTime.end` has accepted the exact run token.
  // Invariant: as `end`; `run.cpu` selects the charge lane whose serialized
  // thread-occupancy interval this boundary closes.
  @_semantics("tarwin.context.any")
  mutating func endParavirtual(
    _ run: CPUTimeRun, at monotonic: UInt64,
    chargeMachine: inout ParavirtualCPUChargeMachine, barrier: () -> Void
  ) -> ParavirtualCPUThreadEnd? {
    guard let index = slotIndex(for: run.thread), unsafe slots[index].open,
      let threadClock = unsafe slots[index].threadClock,
      let processClock = unsafe slots[index].processClock
    else { return nil }
    let outcome = unsafe chargeMachine.endThreadAccounting(
      process: &processClock.pointee, thread: &threadClock.pointee,
      run: run, at: monotonic, barrier: barrier)
    if case .ended = outcome { unsafe slots[index].open = false }
    return outcome
  }
}
