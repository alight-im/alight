import GuestPlatform
import GuestSuite
import KCore
import TarwinSched
import TarwinTime

// `sched.preemption-critical-section`: the §12.9 bound on the time
// preemption stays off, measured on the machine's own clock by the
// instrument the kernel's tracing build uses.
//
// Every processor of the machine composes what a kernel processor has: a run
// queue (`SchedulerHeart`) behind kcore's interrupt-masking ticket lock, a
// timer queue behind another, and per-CPU critical sections around its
// utilization sample and kernel floating-point brackets. The locks are built
// over `PreemptionAccountedMask`, so each hold opens or extends that
// processor's preemption-off window and the scheduler's own monitor judges
// the window when it closes. One more run queue is shared by all processors
// behind one lock, as a remote wake-up takes another processor's queue lock,
// so the time a processor spins for a contended lock with preemption already
// off is inside its window.
//
// The window lengths are real time on the machine the case runs on. Scheduler
// time (who is owed the processor) is a clock the case advances.

/// The guest runs every case with ordinary interrupts masked, so the mask's
/// prior state is always "masked" and restoring it changes nothing.
private struct GuestMask: PreemptionMaskSource, KernelInterruptMask {
  func maskInterrupts() -> Bool { true }
  func restoreInterrupts(_ token: Bool) {}
}

/// Preemption-off windows of one processor.
private struct ProcessorTrace {
  static let histogramEdges: InlineArray<7, UInt64> = [
    250, 500, 1_000, 2_500, 5_000, 10_000, 20_000,
  ]
  static let recordCapacity = 96

  var monitor = PreemptionBudgetMonitor()
  var windows: UInt64 = 0
  var spinlockWindows: UInt64 = 0
  var perCPUWindows: UInt64 = 0
  var violations: UInt64 = 0
  var worst: UInt64 = 0
  var total: UInt64 = 0
  /// Windows no longer than each edge and longer than the one before; the
  /// last bucket holds the windows over the bound.
  var histogram = InlineArray<8, UInt64>(repeating: 0)
  var operations: UInt64 = 0
  var refusals: UInt64 = 0
  /// The first windows in order and then every window longer than all
  /// before it, so the trace shows both the ordinary and the worst.
  let record: UnsafeMutablePointer<PreemptionWindow>
  var recorded = 0

  init(record: UnsafeMutablePointer<PreemptionWindow>) { self.record = record }

  mutating func closed(_ window: PreemptionWindow) {
    let length = window.length
    windows &+= 1
    total &+= length
    switch window.kind {
    case .spinlock: spinlockWindows &+= 1
    case .perCPU: perCPUWindows &+= 1
    }
    if window.status != .withinBudget { violations &+= 1 }
    var bucket = 0
    while bucket < 7, length > Self.histogramEdges[bucket] { bucket &+= 1 }
    histogram[bucket] &+= 1
    let longest = length > worst
    if longest { worst = length }
    if recorded < Self.recordCapacity / 2 || (longest && recorded < Self.recordCapacity) {
      (record + recorded).initialize(to: window)
      recorded &+= 1
    }
  }
}

private struct ProcessorAccounting: PreemptionAccounting {
  let trace: UnsafeMutablePointer<ProcessorTrace>
  func now() -> UInt64 { guestBootNanoseconds() }
  func withMonitor<Result>(_ body: (inout PreemptionBudgetMonitor) -> Result) -> Result {
    body(&trace.pointee.monitor)
  }
  func closed(_ window: PreemptionWindow) { trace.pointee.closed(window) }
}

/// The accounted mask as the interrupt mask kcore's locks take.
private struct TracedMask: KernelInterruptMask {
  let accounted: PreemptionAccountedMask<GuestMask, ProcessorAccounting>
  init(_ trace: UnsafeMutablePointer<ProcessorTrace>) {
    accounted = PreemptionAccountedMask(
      base: GuestMask(), accounting: ProcessorAccounting(trace: trace))
  }
  func maskInterrupts() -> Bool { accounted.maskInterrupts() }
  func restoreInterrupts(_ token: Bool) { accounted.restoreInterrupts(token) }
}

private typealias Heart = SchedulerHeart<RecordingMachine>
/// The run queue every processor takes turns on. Each processor's scheduler
/// time advances at its own pace, and a run queue refuses time that runs
/// backwards, so the shared queue keeps its own: the latest instant any
/// processor brought to it, read and advanced under its lock.
private struct SharedQueue: ~Copyable {
  var heart: Heart
  var clock: UInt64 = 0

  mutating func time(_ now: UInt64) -> UInt64 {
    if now > clock { clock = now }
    return clock
  }
}

private typealias TracedLock = InterruptMaskingTicketSpinLock<TracedMask>

/// Threads each processor's run queue holds, past the inline tier so the
/// extended tier's paths are the ones measured.
private let residentThreads = 1_024
private let timerSlots = 1_024
private let rounds = 1_500
/// Threads each processor owns on the shared run queue.
private let sharedThreadsEach = 8
/// Scheduler time between rounds.
private let roundNanoseconds: UInt64 = 250_000
/// Expirations one hold of the timer lock delivers, as interrupt delivery
/// drains a fixed batch per hold.
private let expirationBatch = 8

private func classOf(_ thread: UInt64) -> UInt8 {
  switch thread % 5 {
  case 0: return SchedClass.background
  case 1: return SchedClass.utility
  case 2: return SchedClass.normal
  case 3: return SchedClass.initiated
  default: return SchedClass.interactive
  }
}

/// One processor's share of the run: its own run queue and timer queue, and
/// its turns on the shared run queue.
private func processorRun(
  trace: UnsafeMutablePointer<ProcessorTrace>,
  queueStorage: UnsafeMutableBufferPointer<SchedulerQueueSlot>,
  timerStorage: UnsafeMutableBufferPointer<TimerSlot>,
  processor: Int,
  shared: UnsafeMutablePointer<SharedQueue>?,
  sharedLock: borrowing InterruptMaskingTicketSpinLock<GuestMask>
) {
  let mask = TracedMask(trace)
  let queueLock = TracedLock(mask: mask)
  let timerLock = TracedLock(mask: mask)
  var heart = Heart(
    now: 0, identity: UInt64(processor) &+ 1, machine: RecordingMachine(),
    extending: queueStorage)
  guard
    var timers = OneShotTimers(
      storage: timerStorage, identity: UInt64(processor) &+ 1, domain: .monotonic,
      wakesSystem: false)
  else {
    trace.pointee.refusals &+= 1
    return
  }
  var operations: UInt64 = 0
  var refusals: UInt64 = 0
  var now = roundNanoseconds
  func time(_ at: UInt64) -> SystemTime { SystemTime(monotonic: at, boot: at, utc: nil) }

  // Thread creation and first wake-up, one hold each.
  var thread: UInt64 = 1
  while thread <= UInt64(residentThreads) {
    let created = queueLock.withCritical(pause: guestRelax) {
      heart.create(id: thread, qos: classOf(thread), priority: Int(thread % 32) &- 16)
    }
    let woke = queueLock.withCritical(pause: guestRelax) { heart.wake(thread, now: now) != nil }
    operations &+= 2
    if !created || !woke { refusals &+= 1 }
    thread &+= 1
  }
  let sharedBase = UInt64(processor &* sharedThreadsEach)
  if let shared {
    var index: UInt64 = 1
    while index <= UInt64(sharedThreadsEach) {
      let token = mask.maskInterrupts()
      let created = sharedLock.withCritical(pause: guestRelax) {
        shared.pointee.heart.create(id: sharedBase &+ index, qos: classOf(index))
      }
      mask.restoreInterrupts(token)
      operations &+= 1
      if !created { refusals &+= 1 }
      index &+= 1
    }
  }

  var round = 0
  var armed: UInt64 = 0
  while round < rounds {
    now &+= roundNanoseconds
    // The timer interrupt: account the incumbent and pick again.
    queueLock.withCritical(pause: guestRelax) { _ = heart.dispatch(now: now) }
    // The incumbent blocks, and a wake-up brings it back.
    let blocked: UInt64 = queueLock.withCritical(pause: guestRelax) {
      let running = heart.running
      return heart.blockRunning(now: now) == nil ? 0 : running
    }
    if blocked == 0 { refusals &+= 1 }
    let woke = queueLock.withCritical(pause: guestRelax) { heart.wake(blocked, now: now) != nil }
    if !woke { refusals &+= 1 }
    // A thread changes class.
    let moved = UInt64(round % residentThreads) &+ 1
    let reclassed = queueLock.withCritical(pause: guestRelax) {
      heart.reclassify(moved, qos: classOf(moved &+ UInt64(round)), now: now)
    }
    if !reclassed { refusals &+= 1 }
    // The next one-shot instant the processor's timer is programmed for.
    queueLock.withCritical(pause: guestRelax) { _ = heart.nextSliceEnd(now: now) }
    // Per-CPU sections: the utilization sample and a kernel floating-point
    // bracket, which a lock hold inside extends rather than restarts.
    var token = mask.accounted.enterPerCPUSection()
    _ = heart.utilizationSample(now: now)
    mask.accounted.leavePerCPUSection(token)
    token = mask.accounted.enterPerCPUSection()
    let entered = heart.enterKernelFloatingPoint()
    queueLock.withCritical(pause: guestRelax) { _ = heart.nextSliceEnd(now: now) }
    let left = heart.leaveKernelFloatingPoint(now: now) != nil
    mask.accounted.leavePerCPUSection(token)
    if !entered || !left { refusals &+= 1 }
    operations &+= 7

    // Timers: arm two, and deliver what came due in bounded batches.
    var arming = 0
    while arming < 2 {
      armed &+= 1
      let cookie = armed
      let key = timerLock.withCritical(pause: guestRelax) {
        timers.arm(
          deadline: now &+ (cookie % 64) &* roundNanoseconds, at: time(now),
          tolerance: .strict, cookie: cookie)
      }
      if key == nil { refusals &+= 1 }
      operations &+= 1
      arming &+= 1
    }
    var more = true
    while more {
      more = timerLock.withCritical(pause: guestRelax) {
        var taken = 0
        while taken < expirationBatch {
          guard timers.takeExpiration(at: time(now)) != nil else { return false }
          taken &+= 1
        }
        return true
      }
      operations &+= 1
    }

    // A remote wake-up and block on the run queue every processor shares.
    if let shared {
      let target = sharedBase &+ UInt64(round % sharedThreadsEach) &+ 1
      var token = mask.maskInterrupts()
      let woke = sharedLock.withCritical(pause: guestRelax) {
        shared.pointee.heart.wake(target, now: shared.pointee.time(now)) != nil
      }
      mask.restoreInterrupts(token)
      token = mask.maskInterrupts()
      let slept = sharedLock.withCritical(pause: guestRelax) {
        shared.pointee.heart.block(target, now: shared.pointee.time(now)) != nil
      }
      mask.restoreInterrupts(token)
      if !woke || !slept { refusals &+= 1 }
      operations &+= 2
    }
    round &+= 1
  }

  // Thread exit, one hold each.
  thread = 1
  while thread <= UInt64(residentThreads) {
    let removed = queueLock.withCritical(pause: guestRelax) {
      heart.remove(thread, now: now) != nil
    }
    operations &+= 1
    if !removed { refusals &+= 1 }
    thread &+= 1
  }
  if let shared {
    var index: UInt64 = 1
    while index <= UInt64(sharedThreadsEach) {
      let token = mask.maskInterrupts()
      let removed = sharedLock.withCritical(pause: guestRelax) {
        shared.pointee.heart.remove(sharedBase &+ index, now: shared.pointee.time(now)) != nil
      }
      mask.restoreInterrupts(token)
      operations &+= 1
      if !removed { refusals &+= 1 }
      index &+= 1
    }
  }
  if !heart.machine.consistent || heart.running != 0 { refusals &+= 1 }
  trace.pointee.operations = operations
  trace.pointee.refusals &+= refusals
}

/// The smallest step the machine's clock was seen to take.
private func clockResolution() -> UInt64 {
  var smallest = UInt64.max
  var trial = 0
  while trial < 16 {
    let start = guestBootNanoseconds()
    var next = start
    var spins = 0
    while next == start, spins < 1_000_000 {
      next = guestBootNanoseconds()
      spins &+= 1
    }
    if next > start, next &- start < smallest { smallest = next &- start }
    trial &+= 1
  }
  return smallest == .max ? 0 : smallest
}

private func microseconds(_ capture: inout Capture, _ nanoseconds: UInt64) {
  capture.decimal(nanoseconds / 1_000)
  capture.byte(46)
  let fraction = nanoseconds % 1_000
  capture.byte(UInt8(truncatingIfNeeded: fraction / 100) &+ 48)
  capture.byte(UInt8(truncatingIfNeeded: fraction / 10 % 10) &+ 48)
  capture.byte(UInt8(truncatingIfNeeded: fraction % 10) &+ 48)
}

private func field(_ capture: inout Capture, _ name: StaticString, _ value: UInt64) {
  capture.byte(9)
  capture.text(name)
  capture.byte(9)
  capture.decimal(value)
}

private func preemptionCriticalSection(_ context: inout CaseContext) {
  let clock = guestLowPowerPrepare()
  let processors = context.actors < 1 ? 1 : context.actors
  let limit = PreemptionCriticalSection.limitNS

  let traces = UnsafeMutablePointer<ProcessorTrace>.allocate(capacity: processors)
  let records = UnsafeMutablePointer<PreemptionWindow>.allocate(
    capacity: processors &* ProcessorTrace.recordCapacity)
  var processor = 0
  while processor < processors {
    (traces + processor).initialize(
      to: ProcessorTrace(record: records + processor &* ProcessorTrace.recordCapacity))
    processor &+= 1
  }
  // What the run itself allocates is back before anything is written.
  let heap = HeapMark()
  let queueStorage = UnsafeMutableBufferPointer<SchedulerQueueSlot>.allocate(
    capacity: processors &* (residentThreads &- 64))
  let timerStorage = UnsafeMutableBufferPointer<TimerSlot>.allocate(
    capacity: processors &* timerSlots)
  timerStorage.initialize(repeating: TimerSlot())
  let shared: UnsafeMutablePointer<SharedQueue>?
  if processors > 1 {
    let pointer = UnsafeMutablePointer<SharedQueue>.allocate(capacity: 1)
    pointer.initialize(
      to: SharedQueue(heart: Heart(now: 0, identity: 1_000, machine: RecordingMachine())))
    shared = pointer
  } else {
    shared = nil
  }
  let sharedLock = InterruptMaskingTicketSpinLock(mask: GuestMask())

  let resolution = clock ? clockResolution() : 0
  let began = guestBootNanoseconds()
  if clock {
    guestConcurrently(actors: processors) { index in
      let queueBase = index &* (residentThreads &- 64)
      processorRun(
        trace: traces + index,
        queueStorage: UnsafeMutableBufferPointer(
          rebasing: queueStorage[queueBase..<queueBase &+ residentThreads &- 64]),
        timerStorage: UnsafeMutableBufferPointer(
          rebasing: timerStorage[index &* timerSlots..<(index &+ 1) &* timerSlots]),
        processor: index, shared: shared, sharedLock: sharedLock)
    }
  }
  let elapsed = guestBootNanoseconds() &- began

  var samples: UInt64 = 0
  var worst: UInt64 = 0
  var violations: UInt64 = 0
  var refusals: UInt64 = 0
  var open = false
  var kinds = true
  processor = 0
  while processor < processors {
    let trace = traces[processor]
    samples &+= trace.windows
    violations &+= trace.violations
    refusals &+= trace.refusals
    if trace.worst > worst { worst = trace.worst }
    if trace.monitor.openedAt != nil { open = true }
    if trace.spinlockWindows == 0 || trace.perCPUWindows == 0 { kinds = false }
    processor &+= 1
  }
  let sharedSettled = shared.map {
    $0.pointee.heart.machine.consistent && $0.pointee.heart.running == 0
  } ?? true
  if let shared {
    shared.deinitialize(count: 1)
    shared.deallocate()
  }
  timerStorage.deallocate()
  queueStorage.deallocate()
  let restored = heap.restored

  context.capture.text("tarwin-trace-bound-health\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  context.capture.row("measurement", "preemption-disabled-critical-section-maximum")
  context.capture.row("unit", "microseconds")
  context.capture.row("bound", limit / 1_000)
  context.capture.row("samples", samples)
  context.capture.text("worst\t")
  microseconds(&context.capture, worst)
  context.capture.byte(10)
  context.capture.row("violations", violations)
  context.capture.text("end\ttarwin-trace-bound-health\n")

  // The raw trace: per-processor totals, the distribution of window lengths
  // and the recorded windows, all in nanoseconds of the machine's clock.
  context.capture.note("processors", UInt64(processors))
  context.capture.note("clock-step-ns", resolution)
  context.capture.note("elapsed-ns", elapsed)
  processor = 0
  while processor < processors {
    let trace = traces[processor]
    context.capture.text("processor\t")
    context.capture.decimal(UInt64(processor))
    field(&context.capture, "windows", trace.windows)
    field(&context.capture, "spinlock", trace.spinlockWindows)
    field(&context.capture, "per-cpu", trace.perCPUWindows)
    field(&context.capture, "operations", trace.operations)
    field(&context.capture, "worst-ns", trace.worst)
    field(&context.capture, "mean-ns", trace.windows == 0 ? 0 : trace.total / trace.windows)
    field(&context.capture, "violations", trace.violations)
    context.capture.byte(10)
    var bucket = 0
    while bucket < 8 {
      context.capture.text("histogram\t")
      context.capture.decimal(UInt64(processor))
      if bucket < 7 {
        field(&context.capture, "at-most-ns", ProcessorTrace.histogramEdges[bucket])
      } else {
        field(&context.capture, "over-ns", limit)
      }
      field(&context.capture, "windows", trace.histogram[bucket])
      context.capture.byte(10)
      bucket &+= 1
    }
    var index = 0
    while index < trace.recorded {
      let window = trace.record[index]
      context.capture.text("window\t")
      context.capture.decimal(UInt64(processor))
      context.capture.byte(9)
      context.capture.text(window.kind == .spinlock ? "spinlock" : "per-cpu")
      field(&context.capture, "entered-ns", window.enteredAt)
      field(&context.capture, "exited-ns", window.exitedAt)
      field(&context.capture, "length-ns", window.length)
      context.capture.byte(10)
      index &+= 1
    }
    processor &+= 1
  }

  context.expect(clock, "the machine has a monotonic clock to measure with")
  context.expect(samples > 0, "preemption-off windows were traced")
  context.expect(kinds, "every processor traced spin-lock holds and per-CPU sections")
  context.expect(!open, "every window that opened was closed")
  context.expect(refusals == 0, "every scheduler and timer operation inside a window succeeded")
  context.expect(sharedSettled, "the shared run queue stayed consistent under contention")
  context.expect(violations == 0, "no preemption-off window exceeded the bound")
  context.expect(worst <= limit, "the longest preemption-off window is within the bound")

  context.expect(restored, "the heap returned to its starting state")
  records.deallocate()
  traces.deallocate()
}

func preemptionBoundCases() -> [GuestCase] {
  [GuestCase("sched.preemption-critical-section") { context in preemptionCriticalSection(&context) }]
}
