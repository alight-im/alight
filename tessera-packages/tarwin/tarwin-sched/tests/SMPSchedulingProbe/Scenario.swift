// A small multiprocessor kernel that runs real threads under Tarwin's
// scheduler on QEMU (Tarwin sections 12 and 17.2). This file is the part
// every architecture shares; `<ISA>SMPSchedulingProbe/Platform.swift` is the
// architecture boundary under it, and its Boot.S the reset code and the
// memory. `../SchedulingProbe` is the same idea on one processor.
//
// Every processor has its own run queue (`SchedulerHeart`), its own timer
// queue and its own one-shot timer. `SchedulerSMPCoordinator` decides where a
// thread wakes, what an idle processor pulls and what periodic balancing
// moves (section 12.8), over the placement board the run queues publish
// their load on and the cluster's deadline ledger (section 12.3).
//
// One lock, the scheduler composition lock, serializes all of it. It is
// taken with interrupts masked and held across the register switch: the
// thread that resumes releases it, so a thread's registers are saved before
// another processor can restore them. A processor learns that another one
// changed its run queue from the reschedule interrupt, and until it has
// taken it, it may still be on a thread its run queue no longer has
// running. Three rules follow, and the probe holds itself to them:
//
// - a thread that enters the scheduler first lets its processor catch up
//   with its run queue (`enter`);
// - a thread whose registers are still live on a processor is not moved to
//   another one: the move is refused and tried again later;
// - every change to another processor's run queue is followed by a
//   reschedule interrupt to it, which also reprograms its timer.
//
// The controller thread sets up each situation, sleeps on a timer while it
// plays out, and then reads what happened:
//
// - every processor comes up and reaches its idle loop;
// - threads woken while processors are idle land on different processors,
//   each has a whole processor, and no timer interrupt arrives on a
//   processor that runs one thread (sections 12.7, 12.8 and 17.2);
// - with more threads than processors none is idle, and a processor that
//   becomes idle pulls a waiting thread (section 12.8);
// - a UserInteractive thread runs at once on every wake-up while Default
//   threads occupy every processor (section 12.2);
// - with processors offline their threads share the rest, and periodic
//   balancing spreads them once the processors are back (section 12.8);
// - a deadline thread is released ahead of every other class on whichever
//   processor it wakes on, two deadline threads that together need more
//   than one processor both get their budget, and admission is against the
//   cluster: reservations past 90% of its processors are refused
//   (section 12.3).
//
// The longest time a processor spent with interrupts masked for the
// scheduler lock is reported through `PreemptionBudgetMonitor`
// (section 12.9). Like every figure printed, it is instruction-counted time
// on an emulator (QEMU's `-icount`), not a measurement on a reference
// device, so the 20 microsecond bound is reported against and not enforced.
//
// The argument of `probe_fail` is a failure number, printed by Boot.S as two
// letters ('a' is 0): the high and low four bits of the number.
//
// What a Platform.swift provides:
//
// - `platformCounterTicks()` and `platformCounterFrequency()`;
// - `platformMaskInterrupts()`, `platformRestoreInterrupts(_:)` and
//   `platformEnableInterrupts()`;
// - `platformCurrentCPU()`: the processor the caller is on, valid while
//   interrupts are masked;
// - `platformSetDeadline(_:)`: program this processor's timer for a
//   Monotonic time, or turn it off;
// - `platformPrepare(_:)`: make a thread's first context;
// - `platformSwitch(from:to:on:)`: publish the incoming thread's kernel
//   stack and switch registers; thread zero is the processor's idle context;
// - `platformStartCPU(_:)`: start a processor, which arrives in
//   `runSecondary`;
// - `platformSendReschedule(to:)`: the reschedule interrupt;
// - `platformSpinHint()`, `platformWaitForInterrupt()` and `passMessage`;
// - the architecture's exception entry points, which call
//   `timerInterrupt()` or `rescheduleInterrupt()` on the exception stack and
//   `threadWork()` on the thread's own.
import KCore
import TarwinSched
import TarwinTime

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_write") func write(_ text: UInt64)
@_extern(c, "probe_exit") func exitProbe()
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_text_address") func textAddress() -> UInt64
@_extern(c, "probe_arena_address") func arenaAddress() -> UInt64
@_extern(c, "probe_arena_bytes") func arenaBytes() -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ index: UInt64) -> UInt64
@_extern(c, "probe_idle_stack_top") func idleStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64

let millisecond: UInt64 = 1_000_000
let stackBytes: UInt64 = 32768
let idleStackBytes: UInt64 = 262144
let threadLimit: UInt64 = 16
let timerSlots = 16
let cpuCount = 4
/// One whole processor, in parts per billion of reserved time.
let processorPpb: UInt64 = 1_000_000_000
/// Every thread belongs to one job, which caps nothing.
let job: UInt64 = 1
let jobLimitPpb = UInt64(cpuCount) * processorPpb

/// What a thread does when it runs.
enum Mode {
  /// Count and never give the processor up.
  static let spin: UInt64 = 1
  /// Sleep until each release, work, and stop after the last one.
  static let periodic: UInt64 = 2
}

/// A word of a thread's record, shared between the thread, the scheduler's
/// machine boundary and the controller.
enum Field {
  static let mode = 0
  static let counter = 1
  /// Monotonic time of the thread's latest wake-up.
  static let wokenAt = 2
  static let latencyMax = 3
  static let latencySum = 4
  static let wakeUps = 5
  /// Longest distance from a release time to the thread running.
  static let jitterMax = 6
  static let jitterSum = 7
  static let period = 8
  static let work = 9
  static let releasesLeft = 10
  static let finished = 11
  /// Wake-ups after which the scheduler had already chosen the thread.
  static let ranAtOnce = 12
  /// The processor whose run queue holds the thread.
  static let resident = 13
  /// Times the thread changed run queue.
  static let migrations = 14
  /// One bit for each processor the thread was put on.
  static let ranOn = 15
}

// Invariant: Boot.S reserves sixteen zeroed 8-byte-aligned words for each of
// sixteen threads at `probe_words`; every caller passes a thread below
// sixteen and a `Field`.
func word(_ thread: UInt64, _ field: Int) -> UnsafeMutablePointer<UInt64> {
  unsafe UnsafeMutablePointer<UInt64>(
    bitPattern: UInt(wordsAddress() + thread * 128) + UInt(field) * 8)!
}

/// The architecture boundary of one processor's run queue. The registers
/// themselves are switched by `settle` once the scheduler operation is
/// complete; this records what the scheduler asked for and holds it to the
/// order a machine relies on.
struct ProbeMachine: SchedulerMachine {
  var live: UInt64 = 0
  var consistent = true
  var switches: UInt64 = 0
  var accounted: UInt64 = 0

  mutating func save(thread: UInt64) {
    if live != thread { consistent = false }
    live = 0
  }
  mutating func restore(thread: UInt64) {
    if live != 0 { consistent = false }
    live = thread
  }
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) { consistent = false }
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) { consistent = false }
  mutating func enterIdle() {
    if live != 0 { consistent = false }
  }
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    if accounted != executing || charging != executing { consistent = false }
    accounted = 0
  }
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    if accounted != 0 || charging != executing { consistent = false }
    accounted = executing
  }
  mutating func schedulerEvent(_ event: SchedulerEvent) {
    switch event {
    case .wakeUp(_, let thread, let at):
      guard thread < threadLimit else { return }
      word(thread, Field.wokenAt).pointee = at
    case .contextSwitch(let cpu, _, _, let to, _, _):
      switches &+= 1
      if to != 0, to < threadLimit, cpu < UInt64(cpuCount) {
        word(to, Field.ranOn).pointee |= 1 << cpu
      }
    case .migration(let thread, let from, let to, _):
      guard thread < threadLimit else { return }
      if from == to || word(thread, Field.resident).pointee != from { consistent = false }
      word(thread, Field.resident).pointee = to
      word(thread, Field.migrations).pointee &+= 1
    }
  }
}

typealias Heart = SchedulerHeart<ProbeMachine>
typealias Coordinator = SchedulerSMPCoordinator<ProbeMachine>

/// What one processor keeps for itself. Only that processor writes it, with
/// interrupts masked; `onProcessor` is also read by the others under the
/// scheduler lock.
struct ProcessorState {
  /// The thread whose stack the processor is on; zero is its idle context.
  var onProcessor: UInt64 = 0
  var timerInterrupts: UInt64 = 0
  var rescheduleInterrupts: UInt64 = 0
  /// Monotonic time at which the processor reached its idle loop.
  var readyAt: UInt64 = 0
  /// Threads this processor pulled when it became idle.
  var pulls: UInt64 = 0
  /// Section 12.9: the window in which this processor cannot be preempted.
  var budget = PreemptionBudgetMonitor()
  var disabledSince: UInt64 = 0
  var longestDisabled: UInt64 = 0
  var disabledWindows: UInt64 = 0
  var disabledWindowsOverBudget: UInt64 = 0
}

// Kernel state, carved out of the arena Boot.S reserves by the boot
// processor before any other processor or thread exists. The addresses never
// change afterwards.
nonisolated(unsafe) var arenaUsed: UInt64 = 0
nonisolated(unsafe) var clocksAddress: UInt = 0
nonisolated(unsafe) var lockAddress: UInt = 0
nonisolated(unsafe) var statesAddress: UInt = 0
nonisolated(unsafe) var heartsAddress: UInt = 0
nonisolated(unsafe) var timersAddress: UInt = 0
nonisolated(unsafe) var environmentsAddress: UInt = 0
nonisolated(unsafe) var coordinatorAddress: UInt = 0
nonisolated(unsafe) var ledgerAddress: UInt = 0
/// Reschedule interrupts sent; written under the scheduler lock.
nonisolated(unsafe) var reschedulesSent: UInt64 = 0
/// Moves refused because the thread's registers were still on a processor.
nonisolated(unsafe) var liveFrameRefusals: UInt64 = 0

// Invariant: Boot.S reserves `probe_arena_bytes()` zeroed bytes at
// `probe_arena_address()`. Each reservation is aligned for its type and
// checked against the end of the arena, and nothing is ever returned to it,
// so no two reservations overlap.
func reserve<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutablePointer<T> {
  let alignment = UInt64(MemoryLayout<T>.alignment)
  let start = (arenaAddress() + arenaUsed + alignment - 1) & ~(alignment - 1)
  let end = start + UInt64(MemoryLayout<T>.stride * count)
  guard end <= arenaAddress() + arenaBytes() else { fail(0x10) }
  arenaUsed = end - arenaAddress()
  return unsafe UnsafeMutablePointer<T>(bitPattern: UInt(start))!
}

// Invariant: `runProbe` reserves and initializes each of these before it
// starts another processor or a thread, and nothing frees them. A `cpu`
// passed is below `cpuCount`. The clock is never written again; the
// per-processor state is written by its processor alone; everything else is
// used under the scheduler lock.
var clocks: UnsafeMutablePointer<SystemClocks> {
  unsafe UnsafeMutablePointer<SystemClocks>(bitPattern: clocksAddress)!
}
var schedulerLock: UnsafeMutablePointer<RawSpinLock> {
  unsafe UnsafeMutablePointer<RawSpinLock>(bitPattern: lockAddress)!
}
func state(_ cpu: Int) -> UnsafeMutablePointer<ProcessorState> {
  unsafe UnsafeMutablePointer<ProcessorState>(bitPattern: statesAddress)! + cpu
}
func heart(_ cpu: Int) -> UnsafeMutablePointer<Heart> {
  unsafe UnsafeMutablePointer<Heart>(bitPattern: heartsAddress)! + cpu
}
func timers(_ cpu: Int) -> UnsafeMutablePointer<OneShotTimers> {
  unsafe UnsafeMutablePointer<OneShotTimers>(bitPattern: timersAddress)! + cpu
}
var environments: UnsafeMutableBufferPointer<SchedulerCPUEnvironment> {
  unsafe UnsafeMutableBufferPointer(
    start: UnsafeMutablePointer<SchedulerCPUEnvironment>(bitPattern: environmentsAddress),
    count: cpuCount)
}
var coordinator: UnsafeMutablePointer<Coordinator> {
  unsafe UnsafeMutablePointer<Coordinator>(bitPattern: coordinatorAddress)!
}
var ledger: UnsafeMutablePointer<DeadlineClusterLedger> {
  unsafe UnsafeMutablePointer<DeadlineClusterLedger>(bitPattern: ledgerAddress)!
}

func time(at counter: UInt64) -> SystemTime {
  guard let time = unsafe clocks.pointee.read(counter: counter) else { fail(0x18) }
  return time
}

func monotonic() -> UInt64 { time(at: platformCounterTicks()).monotonic }

// MARK: The scheduler lock

/// Mask interrupts and take the scheduler lock. The result is the interrupt
/// state to restore.
func lockScheduler() -> UInt64 {
  let mask = platformMaskInterrupts()
  let cpu = platformCurrentCPU()
  let now = monotonic()
  guard unsafe state(cpu).pointee.budget.enter(.spinlock, at: now) else { fail(0x11) }
  unsafe state(cpu).pointee.disabledSince = now
  unsafe schedulerLock.pointee.lock(pause: platformSpinHint)
  return mask
}

/// Release the scheduler lock on the processor the caller is on now, which
/// after a switch is not always the one it took the lock on. Interrupts stay
/// masked.
func releaseScheduler() {
  let cpu = platformCurrentCPU()
  let now = monotonic()
  guard case .closed(let status) = unsafe state(cpu).pointee.budget.exit(.spinlock, at: now),
    status != .nonMonotonicClock
  else { fail(0x12) }
  let held = unsafe now &- state(cpu).pointee.disabledSince
  if unsafe held > state(cpu).pointee.longestDisabled {
    unsafe state(cpu).pointee.longestDisabled = held
  }
  unsafe state(cpu).pointee.disabledWindows &+= 1
  if status == .exceeded { unsafe state(cpu).pointee.disabledWindowsOverBudget &+= 1 }
  unsafe schedulerLock.pointee.unlock()
}

/// Take the scheduler lock as a thread about to ask something of the
/// scheduler. Another processor may have changed this one's run queue and
/// the reschedule interrupt not have arrived yet; the processor catches up
/// first, so the caller continues only as the thread its run queue has
/// running.
func enter() -> UInt64 {
  let mask = lockScheduler()
  while true {
    let cpu = platformCurrentCPU()
    if unsafe state(cpu).pointee.onProcessor == heart(cpu).pointee.running { return mask }
    settle(cpu)
  }
}

func leave(_ mask: UInt64) {
  releaseScheduler()
  platformRestoreInterrupts(mask)
}

// MARK: Completing a scheduler operation

/// Complete a scheduler operation on this processor: program its timer for
/// the earlier of its run queue's next event and its timer queue's next
/// wake, or leave it off when neither needs it, and put the thread its run
/// queue chose on it. The caller holds the scheduler lock, and continues,
/// still holding it but perhaps on another processor, when the scheduler
/// chooses it again. True when the processor ran something else meanwhile.
@discardableResult
func settle(_ cpu: Int, startedAt: UInt64? = nil) -> Bool {
  let counter = platformCounterTicks()
  let now = time(at: counter)
  let plan = unsafe combinedWakeProgramming(
    schedulerSliceEnd: heart(cpu).pointee.nextSliceEnd(now: now.monotonic),
    timerWake: timers(cpu).pointee.nextWake(
      clock: clocks.pointee, counter: counter, preparingSleep: false),
    at: now)
  switch plan {
  case .none:
    guard platformSetDeadline(nil) else { fail(0x19) }
  case .atMonotonic(let deadline):
    guard platformSetDeadline(deadline) else { fail(0x1a) }
  case .unavailable:
    fail(0x1b)
  }
  let from = unsafe state(cpu).pointee.onProcessor
  let to = unsafe heart(cpu).pointee.running
  guard unsafe heart(cpu).pointee.machine.live == to else { fail(0x1c) }
  if let startedAt {
    let spent = platformCounterTicks() &- startedAt
    if spent > longestThreadWorkTicks { longestThreadWorkTicks = spent }
  }
  if from == to { return false }
  unsafe state(cpu).pointee.onProcessor = to
  platformSwitch(from: from, to: to, on: cpu)
  return true
}

/// Longest stretch, in counter ticks, from the start of interrupt thread work
/// to the switch it ends in; written under the scheduler lock.
nonisolated(unsafe) var longestThreadWorkTicks: UInt64 = 0

/// Tell `cpu` that its run queue changed. The caller holds the scheduler
/// lock on processor `here`.
func notify(_ cpu: Int, from here: Int) {
  guard cpu != here else { return }
  guard platformSendReschedule(to: cpu) else { fail(0x1e) }
  reschedulesSent &+= 1
}

/// Whether `thread`, resident on `from`, may change run queue: not while
/// its registers are still on that processor.
func frameMayMove(_ thread: UInt64, _ from: Int, _ to: Int) -> Bool {
  if unsafe state(from).pointee.onProcessor == thread {
    liveFrameRefusals &+= 1
    return false
  }
  return true
}

func placement(_ thread: UInt64, _ migration: BootstrapCPU.Migration) -> SchedulerThreadPlacement {
  SchedulerThreadPlacement(
    job: job, requiredFeatures: 0, demand: 0, jobUsedPpb: 0, jobLimitPpb: jobLimitPpb,
    entitled: true)
}

/// Wake a sleeping thread wherever section 12.8 puts it. The caller holds
/// the scheduler lock on processor `here`.
func wakeThread(_ thread: UInt64, now: UInt64, from here: Int) {
  let resident = Int(word(thread, Field.resident).pointee)
  let outcome = unsafe coordinator.pointee.wake(
    thread: thread, resident: resident, now: now, job: job, requiredFeatures: 0, demand: 0,
    jobUsedPpb: 0, jobLimitPpb: jobLimitPpb, entitled: true,
    environments: UnsafeBufferPointer(environments), ledger: &ledger.pointee,
    migrateMachineFrame: frameMayMove)
  let cpu: Int
  switch outcome {
  case .woke(let target, _):
    guard target == resident else { fail(0x24) }
    cpu = target
  case .migrated(let from, let to, _):
    guard from == resident, word(thread, Field.resident).pointee == UInt64(to) else { fail(0x25) }
    cpu = to
  case .rejected:
    fail(0x26)
  }
  if unsafe heart(cpu).pointee.running == thread { word(thread, Field.ranAtOnce).pointee &+= 1 }
  notify(cpu, from: here)
}

/// The timer interrupt, on the per-CPU exception stack. Threads may not be
/// switched there: the architecture's entry silences the timer, calls this
/// and asks for thread work.
func timerInterrupt() {
  unsafe state(platformCurrentCPU()).pointee.timerInterrupts &+= 1
}

/// The reschedule interrupt, on the per-CPU exception stack; the
/// architecture's entry asks for thread work.
func rescheduleInterrupt() {
  unsafe state(platformCurrentCPU()).pointee.rescheduleInterrupts &+= 1
}

/// Runs on the interrupted thread's kernel stack with interrupts masked:
/// wake the threads whose timers are due, let the scheduler choose, switch.
func threadWork() {
  let counter = platformCounterTicks()
  _ = lockScheduler()
  let cpu = platformCurrentCPU()
  let current = unsafe state(cpu).pointee.onProcessor
  let top = current == 0 ? idleStackTop(UInt64(cpu)) : threadStackTop(current)
  let bytes = current == 0 ? idleStackBytes : stackBytes
  let sp = stackPointer()
  guard sp < top, sp >= top - bytes else { fail(0x22) }
  let now = time(at: platformCounterTicks())
  while let due = unsafe timers(cpu).pointee.takeExpiration(at: now) {
    wakeThread(due.cookie, now: now.monotonic, from: cpu)
  }
  unsafe heart(cpu).pointee.dispatch(now: now.monotonic)
  settle(cpu, startedAt: counter)
  releaseScheduler()
}

/// What a processor does when it has no thread: pull one that waits on
/// another processor, and otherwise sleep until an interrupt. The caller
/// holds no lock and has interrupts masked.
func idle(_ cpu: Int) -> Never {
  _ = lockScheduler()
  while true {
    var again = false
    if unsafe heart(cpu).pointee.running == 0, unsafe environments[cpu].online {
      let outcome = unsafe coordinator.pointee.pullIntoIdleCPU(
        cpu, now: monotonic(), environments: UnsafeBufferPointer(environments),
        ledger: &ledger.pointee, placement: placement, migrateMachineFrame: frameMayMove)
      switch outcome {
      case .migrated(let thread, _, let to, _):
        guard to == cpu, word(thread, Field.resident).pointee == UInt64(cpu) else { fail(0x27) }
        unsafe state(cpu).pointee.pulls &+= 1
      case .rejected(.machineFrameMigrationFailed):
        // The thread is still on the processor that was told to give it up.
        again = true
      case .rejected:
        break
      }
    }
    // Having run threads and become idle again, look for work again.
    if settle(cpu) { continue }
    releaseScheduler()
    if !again { platformWaitForInterrupt() }
    platformEnableInterrupts()
    platformSpinHint()
    _ = lockScheduler()
  }
}

// MARK: What a thread may ask for

/// Sleep until `deadline` on the Monotonic clock.
func sleep(_ thread: UInt64, until deadline: UInt64, _ tolerance: TimerTolerance) {
  let mask = enter()
  let cpu = platformCurrentCPU()
  let now = time(at: platformCounterTicks())
  if deadline > now.monotonic {
    guard
      unsafe timers(cpu).pointee.arm(
        deadline: deadline, at: now, tolerance: tolerance, cookie: thread) != nil,
      unsafe heart(cpu).pointee.blockRunning(now: now.monotonic) != nil
    else { fail(0x28) }
    settle(cpu)
  }
  leave(mask)
}

/// Sleep until another thread wakes this one.
func park() {
  let mask = enter()
  let cpu = platformCurrentCPU()
  guard unsafe heart(cpu).pointee.blockRunning(now: monotonic()) != nil else { fail(0x29) }
  settle(cpu)
  leave(mask)
}

func busy(for duration: UInt64) {
  let end = monotonic() &+ duration
  while monotonic() < end { platformSpinHint() }
}

func worker(_ thread: UInt64) -> Never {
  var release = monotonic()
  while true {
    switch word(thread, Field.mode).pointee {
    case Mode.spin:
      word(thread, Field.counter).pointee &+= 1
      platformSpinHint()
    case Mode.periodic:
      guard word(thread, Field.releasesLeft).pointee != 0 else {
        word(thread, Field.finished).pointee = 1
        park()
        release = monotonic()
        continue
      }
      release &+= word(thread, Field.period).pointee
      sleep(thread, until: release, .strict)
      let now = monotonic()
      guard now >= release else { fail(0x2a) }
      let jitter = now &- release
      let latency = now &- word(thread, Field.wokenAt).pointee
      if jitter > word(thread, Field.jitterMax).pointee { word(thread, Field.jitterMax).pointee = jitter }
      word(thread, Field.jitterSum).pointee &+= jitter
      if latency > word(thread, Field.latencyMax).pointee {
        word(thread, Field.latencyMax).pointee = latency
      }
      word(thread, Field.latencySum).pointee &+= latency
      word(thread, Field.wakeUps).pointee &+= 1
      busy(for: word(thread, Field.work).pointee)
      word(thread, Field.counter).pointee &+= 1
      word(thread, Field.releasesLeft).pointee &-= 1
    default:
      fail(0x2b)
    }
  }
}

// MARK: What the controller does

func prepare(_ thread: UInt64, mode: UInt64, on cpu: Int) {
  word(thread, Field.mode).pointee = mode
  word(thread, Field.resident).pointee = UInt64(cpu)
  guard platformPrepare(thread) else { fail(0x30) }
}

func start(_ thread: UInt64, qos: UInt8, mode: UInt64) {
  let mask = enter()
  let cpu = platformCurrentCPU()
  prepare(thread, mode: mode, on: cpu)
  guard unsafe heart(cpu).pointee.create(id: thread, qos: qos) else { fail(0x31) }
  wakeThread(thread, now: monotonic(), from: cpu)
  settle(cpu)
  leave(mask)
}

func startDeadline(_ thread: UInt64, budget: UInt64, period: UInt64, mode: UInt64) {
  let mask = enter()
  let cpu = platformCurrentCPU()
  prepare(thread, mode: mode, on: cpu)
  guard
    case .admitted = unsafe coordinator.pointee.createDeadline(
      thread: thread, cpu: cpu, budget: budget, period: period, deadline: period,
      jobUsedPpb: 0, jobLimitPpb: jobLimitPpb, entitled: true, ledger: &ledger.pointee)
  else { fail(0x32) }
  wakeThread(thread, now: monotonic(), from: cpu)
  settle(cpu)
  leave(mask)
}

/// Take a runnable thread off the run queue where it stands, and wait until
/// its processor has let go of it.
func stop(_ thread: UInt64) {
  let mask = enter()
  let cpu = platformCurrentCPU()
  let resident = Int(word(thread, Field.resident).pointee)
  guard unsafe heart(resident).pointee.block(thread, now: monotonic()) != nil else { fail(0x33) }
  notify(resident, from: cpu)
  settle(cpu)
  leave(mask)
  while unsafe state(resident).pointee.onProcessor == thread { platformSpinHint() }
}

func resume(_ thread: UInt64) {
  let mask = enter()
  let cpu = platformCurrentCPU()
  wakeThread(thread, now: monotonic(), from: cpu)
  settle(cpu)
  leave(mask)
}

func service(_ thread: UInt64) -> UInt64 {
  let mask = enter()
  let resident = Int(word(thread, Field.resident).pointee)
  guard let service = unsafe heart(resident).pointee.serviceTime(thread, now: monotonic()) else {
    fail(0x35)
  }
  leave(mask)
  return service
}

/// Take a processor out of placement, or put it back.
func setOnline(_ cpu: Int, _ online: Bool) {
  let mask = enter()
  unsafe environments[cpu] = SchedulerCPUEnvironment(
    online: online, thermalHeadroom: true, runningSiblingJob: 0)
  unsafe coordinator.pointee.setOnline(cpu: cpu, online)
  leave(mask)
}

/// One round of periodic balancing in the cluster. True when a thread moved.
func balance() -> Bool {
  let mask = enter()
  let cpu = platformCurrentCPU()
  var moved = false
  let outcome = unsafe coordinator.pointee.balanceCluster(
    0, now: monotonic(), environments: UnsafeBufferPointer(environments),
    ledger: &ledger.pointee, placement: placement, migrateMachineFrame: frameMayMove)
  if case .migrated(let thread, let from, let to, _) = outcome {
    guard word(thread, Field.resident).pointee == UInt64(to) else { fail(0x36) }
    notify(from, from: cpu)
    notify(to, from: cpu)
    moved = true
  }
  settle(cpu)
  leave(mask)
  return moved
}

func rest(_ duration: UInt64) { sleep(1, until: monotonic() &+ duration, .strict) }

func resident(_ thread: UInt64) -> Int { Int(word(thread, Field.resident).pointee) }

func timerInterrupts() -> UInt64 {
  var total: UInt64 = 0
  for cpu in 0..<cpuCount { total &+= unsafe state(cpu).pointee.timerInterrupts }
  return total
}

/// The Default threads of the probe.
let firstSpinner: UInt64 = 2
let lastSpinner: UInt64 = 6

/// Service of every thread from `first` to `last` but `skipping`, added up.
func totalService(_ first: UInt64, _ last: UInt64, skipping: UInt64 = 0) -> UInt64 {
  var total: UInt64 = 0
  var thread = first
  while thread <= last {
    if thread != skipping { total &+= service(thread) }
    thread &+= 1
  }
  return total
}

/// The share of a processor each thread from `first` to `last` but
/// `skipping` gets while the controller sleeps for `window`, in percent of
/// the time that passed. Fails with `code` unless each is at least `least`;
/// the result is the least.
func shares(
  _ first: UInt64, _ last: UInt64, skipping: UInt64 = 0, window: UInt64, least: UInt64,
  code: UInt64
) -> UInt64 {
  var before: (UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0)
  guard last &- first < 5 else { fail(code) }
  let began = monotonic()
  // Invariant: the tuple is five words and `last - first` is below five, so
  // every offset used here and below is inside it.
  withUnsafeMutableBytes(of: &before) { bytes in
    var thread = first
    while thread <= last {
      if thread != skipping {
        unsafe bytes.storeBytes(
          of: service(thread), toByteOffset: Int(thread - first) * 8, as: UInt64.self)
      }
      thread &+= 1
    }
  }
  rest(window)
  let elapsed = monotonic() &- began
  var lowest = UInt64.max
  withUnsafeBytes(of: &before) { bytes in
    var thread = first
    while thread <= last {
      if thread != skipping {
        let earlier = unsafe bytes.load(fromByteOffset: Int(thread - first) * 8, as: UInt64.self)
        let share = (service(thread) &- earlier) * 100 / elapsed
        guard share >= least else { fail(code) }
        if share < lowest { lowest = share }
      }
      thread &+= 1
    }
  }
  return lowest
}

func pulls() -> UInt64 {
  var total: UInt64 = 0
  for cpu in 0..<cpuCount { total &+= unsafe state(cpu).pointee.pulls }
  return total
}

/// Write `name=value` on a line.
// Invariant: Boot.S reserves 128 bytes at `probe_text`; a name is at most 64
// bytes and a value at most 20 digits, so with '=', the newline and the NUL
// every index stays below 128.
func note(_ name: StaticString, _ value: UInt64) {
  let text = unsafe UnsafeMutablePointer<UInt8>(bitPattern: UInt(textAddress()))!
  var length = 0
  while length < name.utf8CodeUnitCount, length < 64 {
    unsafe text[length] = unsafe name.utf8Start[length]
    length &+= 1
  }
  unsafe text[length] = 0x3d
  length &+= 1
  var divisor: UInt64 = 10_000_000_000_000_000_000
  var started = false
  while divisor != 0 {
    let digit = value / divisor % 10
    if digit != 0 || started || divisor == 1 {
      unsafe text[length] = 0x30 &+ UInt8(truncatingIfNeeded: digit)
      length &+= 1
      started = true
    }
    divisor /= 10
  }
  unsafe text[length] = 0x0a
  unsafe text[length &+ 1] = 0
  write(textAddress())
}

func controller() -> Never {
  let frequency = platformCounterFrequency()

  // Every processor reached its idle loop before the controller existed.
  do {
    var cpu = 1
    while cpu < cpuCount {
      guard unsafe state(cpu).pointee.readyAt != 0 else { fail(0x40) }
      cpu &+= 1
    }
    note("processors", UInt64(cpuCount))
  }

  // Wake placement and ticklessness (sections 12.8, 12.7 rule 2 and 17.2
  // rule 3): three Default threads that never yield, woken while processors
  // are idle, land on three processors; each has one to itself, and the
  // only timer interrupt in the whole machine is the one that ends the
  // controller's sleep.
  do {
    start(2, qos: SchedClass.normal, mode: Mode.spin)
    start(3, qos: SchedClass.normal, mode: Mode.spin)
    start(4, qos: SchedClass.normal, mode: Mode.spin)
    guard resident(2) != resident(3), resident(2) != resident(4), resident(3) != resident(4)
    else { fail(0x41) }
    let before = timerInterrupts()
    let lowest = shares(2, 4, window: 200 * millisecond, least: 97, code: 0x42)
    guard timerInterrupts() == before &+ 1 else { fail(0x43) }
    guard word(2, Field.counter).pointee != 0, word(3, Field.counter).pointee != 0,
      word(4, Field.counter).pointee != 0
    else { fail(0x44) }
    note("placement.spread.share.least.percent", lowest)
    note("tickless.lone.timer-interrupts", 0)
  }

  // More threads than processors (section 12.8): with five, no processor is
  // idle, so together they get four processors' worth. When one that had a
  // processor to itself stops, that processor pulls the thread that was
  // waiting, and the four left have a processor each.
  var parked: UInt64 = 0
  do {
    start(5, qos: SchedClass.normal, mode: Mode.spin)
    start(6, qos: SchedClass.normal, mode: Mode.spin)
    let before = totalService(firstSpinner, lastSpinner)
    let began = monotonic()
    rest(200 * millisecond)
    let elapsed = monotonic() &- began
    let total = totalService(firstSpinner, lastSpinner) &- before
    guard total * 100 >= elapsed * UInt64(cpuCount) * 96 else { fail(0x45) }
    note("overload.service.total.percent", total * 100 / elapsed)

    // A thread alone on its processor: no other of the five is resident
    // there.
    var thread = firstSpinner
    while thread <= lastSpinner, parked == 0 {
      var shared = false
      var other = firstSpinner
      while other <= lastSpinner {
        if other != thread, resident(other) == resident(thread) { shared = true }
        other &+= 1
      }
      if !shared { parked = thread }
      thread &+= 1
    }
    guard parked != 0 else { fail(0x46) }
    let pullsBefore = pulls()
    stop(parked)
    let lowest = shares(
      firstSpinner, lastSpinner, skipping: parked, window: 200 * millisecond, least: 95,
      code: 0x47)
    guard pulls() > pullsBefore else { fail(0x48) }
    note("idle-pull.pulls", pulls())
    note("idle-pull.share.least.percent", lowest)
  }

  // Precedence across processors (section 12.2 rule 1): with a Default
  // thread that never yields on every processor, a UserInteractive thread
  // has a processor at once on every wake-up, wherever it wakes.
  do {
    let releases: UInt64 = 40
    word(7, Field.period).pointee = 5 * millisecond
    word(7, Field.work).pointee = millisecond / 2
    word(7, Field.releasesLeft).pointee = releases
    start(7, qos: SchedClass.interactive, mode: Mode.periodic)
    rest(releases * 5 * millisecond + 20 * millisecond)
    guard word(7, Field.finished).pointee == 1, word(7, Field.wakeUps).pointee == releases,
      word(7, Field.ranAtOnce).pointee == releases &+ 1
    else { fail(0x49) }
    guard word(7, Field.latencyMax).pointee < millisecond else { fail(0x4a) }
    note("wake.interactive.latency.max.ns", word(7, Field.latencyMax).pointee)
    note("wake.interactive.latency.mean.ns", word(7, Field.latencySum).pointee / releases)
    note("wake.interactive.migrations", word(7, Field.migrations).pointee)
  }

  // Periodic balancing (section 12.8): with two processors out of
  // placement, the four Default threads wake on the other two and share
  // them. Back in placement, the two processors sleep on, having nothing to
  // tell them work is waiting elsewhere; periodic balancing moves threads
  // to them, and every thread has a processor again.
  do {
    func each(_ body: (UInt64) -> Void) {
      var thread = firstSpinner
      while thread <= lastSpinner {
        if thread != parked { body(thread) }
        thread &+= 1
      }
    }
    each { stop($0) }
    // The controller's own processor stays, with the next one.
    let mask = platformMaskInterrupts()
    let home = platformCurrentCPU()
    platformRestoreInterrupts(mask)
    let away = ((home + 2) % cpuCount, (home + 3) % cpuCount)
    setOnline(away.0, false)
    setOnline(away.1, false)
    each {
      resume($0)
      guard resident($0) != away.0, resident($0) != away.1 else { fail(0x4b) }
    }
    let before = totalService(firstSpinner, lastSpinner, skipping: parked)
    let began = monotonic()
    rest(200 * millisecond)
    let elapsed = monotonic() &- began
    let total = totalService(firstSpinner, lastSpinner, skipping: parked) &- before
    each { guard resident($0) != away.0, resident($0) != away.1 else { fail(0x4c) } }
    // Two processors' worth, and no more.
    guard total * 100 >= elapsed * 2 * 96, total * 100 <= elapsed * 2 * 101 else { fail(0x4d) }
    note("offline.service.total.percent", total * 100 / elapsed)

    setOnline(away.0, true)
    setOnline(away.1, true)
    // One round moves one thread. The controller is itself load on its
    // processor while it balances, so the rounds end when both processors
    // have work, not when nothing is left to move.
    func reached() -> Bool {
      let held = enter()
      let both = unsafe heart(away.0).pointee.runnableLoad != 0
        && heart(away.1).pointee.runnableLoad != 0
      leave(held)
      return both
    }
    var moves: UInt64 = 0
    while moves < 8, !reached(), balance() { moves &+= 1 }
    guard moves >= 2, reached() else { fail(0x4e) }
    note("balance.moves", moves)
    let lowest = shares(
      firstSpinner, lastSpinner, skipping: parked, window: 200 * millisecond, least: 95,
      code: 0x4f)
    note("balance.share.least.percent", lowest)
    each { stop($0) }
  }

  // Deadline class across processors (section 12.3 rule 2): with a
  // UserInteractive thread that never yields on every processor, every
  // release of a deadline thread runs ahead of them.
  do {
    start(8, qos: SchedClass.interactive, mode: Mode.spin)
    start(9, qos: SchedClass.interactive, mode: Mode.spin)
    start(10, qos: SchedClass.interactive, mode: Mode.spin)
    start(11, qos: SchedClass.interactive, mode: Mode.spin)
    let releases: UInt64 = 30
    word(12, Field.period).pointee = 10 * millisecond
    word(12, Field.work).pointee = millisecond
    word(12, Field.releasesLeft).pointee = releases
    startDeadline(12, budget: 2 * millisecond, period: 10 * millisecond, mode: Mode.periodic)
    rest(releases * 10 * millisecond + 30 * millisecond)
    guard word(12, Field.finished).pointee == 1, word(12, Field.wakeUps).pointee == releases,
      word(12, Field.ranAtOnce).pointee == releases &+ 1
    else { fail(0x50) }
    guard word(12, Field.jitterMax).pointee < millisecond else { fail(0x51) }
    note("deadline.release.jitter.max.ns", word(12, Field.jitterMax).pointee)
    note("deadline.release.jitter.mean.ns", word(12, Field.jitterSum).pointee / releases)
  }

  // Budgets across processors (section 12.3 rule 2): two deadline threads
  // that never stop reserve 60% of a processor each, more than one
  // processor between them, and each still gets its budget.
  do {
    startDeadline(13, budget: 6 * millisecond, period: 10 * millisecond, mode: Mode.spin)
    startDeadline(14, budget: 6 * millisecond, period: 10 * millisecond, mode: Mode.spin)
    let lowest = shares(13, 14, window: 300 * millisecond, least: 59, code: 0x52)
    note("deadline.budget.share.least.percent", lowest)
  }

  // Admission (section 12.3 rule 1) is against the cluster, four
  // processors here. Threads 12, 13 and 14 hold 20%, 60% and 60%. Two
  // reservations of 80% and one of 60% more reach 90% of the cluster and
  // are admitted, all on one processor's run queue; anything further is
  // refused on every processor. Removing them gives the capacity back.
  do {
    let mask = enter()
    let cpu = platformCurrentCPU()
    let held = unsafe ledger.pointee.usedPpb(of: 0) ?? 0
    func admit(_ thread: UInt64, on cpu: Int, tenths: UInt64) -> Bool {
      if case .admitted = unsafe coordinator.pointee.createDeadline(
        thread: thread, cpu: cpu, budget: tenths * millisecond, period: 10 * millisecond,
        deadline: 10 * millisecond, jobUsedPpb: 0, jobLimitPpb: jobLimitPpb, entitled: true,
        ledger: &ledger.pointee)
      {
        return true
      }
      return false
    }
    guard held == processorPpb / 10 * 14 else { fail(0x53) }
    guard admit(16, on: cpu, tenths: 8), admit(17, on: cpu, tenths: 8),
      admit(18, on: cpu, tenths: 6)
    else { fail(0x54) }
    var refused = true
    for other in 0..<cpuCount where admit(19, on: other, tenths: 1) { refused = false }
    guard refused else { fail(0x55) }
    let now = monotonic()
    var removed = true
    var thread: UInt64 = 16
    while thread <= 18 {
      if case .removed = unsafe coordinator.pointee.removeThread(
        thread, resident: cpu, now: now, ledger: &ledger.pointee)
      {
      } else {
        removed = false
      }
      thread &+= 1
    }
    guard removed, unsafe ledger.pointee.usedPpb(of: 0) == held, admit(19, on: cpu, tenths: 1)
    else { fail(0x56) }
    guard
      case .removed = unsafe coordinator.pointee.removeThread(
        19, resident: cpu, now: now, ledger: &ledger.pointee)
    else { fail(0x57) }
    settle(cpu)
    leave(mask)
    note("deadline.admission.cluster.held.ppb", held)
  }

  // What the run recorded about itself.
  var consistent = true
  var switches: UInt64 = 0
  var reschedules: UInt64 = 0
  var longestDisabled: UInt64 = 0
  var windows: UInt64 = 0
  var overBudget: UInt64 = 0
  let mask = enter()
  for cpu in 0..<cpuCount {
    if unsafe !heart(cpu).pointee.machine.consistent { consistent = false }
    switches &+= unsafe heart(cpu).pointee.machine.switches
    reschedules &+= unsafe state(cpu).pointee.rescheduleInterrupts
    windows &+= unsafe state(cpu).pointee.disabledWindows
    overBudget &+= unsafe state(cpu).pointee.disabledWindowsOverBudget
    if unsafe state(cpu).pointee.longestDisabled > longestDisabled {
      longestDisabled = unsafe state(cpu).pointee.longestDisabled
    }
  }
  let sent = reschedulesSent
  let refusals = liveFrameRefusals
  let workTicks = longestThreadWorkTicks
  leave(mask)
  guard consistent else { fail(0x58) }
  // Every reschedule interrupt sent was taken, bar those still on their way.
  guard reschedules != 0, reschedules <= sent, sent &- reschedules <= UInt64(cpuCount) else {
    fail(0x59)
  }
  let work = counterDuration(workTicks, frequency: frequency)
  guard work.valid else { fail(0x5a) }
  note("interrupt.thread-work.longest.ns", work.ns)
  note("preemption.disabled.longest.ns", longestDisabled)
  note("preemption.disabled.windows", windows)
  note("preemption.disabled.windows.over-20us", overBudget)
  note("reschedule-interrupts", reschedules)
  note("migrations.refused.live-frame", refusals)
  note("timer-interrupts", timerInterrupts())
  note("switches", switches)
  unsafe write(UInt64(UInt(bitPattern: UnsafeRawPointer(passMessage.utf8Start))))
  exitProbe()
  while true {}
}

/// Entry of every thread. A thread starts holding the scheduler lock its
/// first switch was made under, with interrupts masked.
@_cdecl("probe_thread_entry")
func threadEntry(_ thread: UInt64) -> Never {
  releaseScheduler()
  platformEnableInterrupts()
  if thread == 1 { controller() }
  worker(thread)
}

/// A processor other than the boot processor, once the architecture has
/// brought it and its interrupts up, with interrupts masked.
func runSecondary(_ cpu: Int) -> Never {
  unsafe state(cpu).pointee.readyAt = monotonic()
  idle(cpu)
}

/// The boot processor, once the architecture has brought it and its
/// interrupts up: build the kernel state, start the other processors and
/// the controller, and become this processor's idle context. A result is a
/// failure number.
func runProbe() -> UInt64 {
  let origin = platformCounterTicks()
  guard let clock = SystemClocks(frequency: platformCounterFrequency(), counter: origin) else {
    return 0x08
  }
  // Invariant: each pointer below is a fresh arena reservation of the count
  // initialized, used by nothing else yet; the memory is never freed.
  let clockStorage = reserve(SystemClocks.self, 1)
  unsafe clockStorage.initialize(to: clock)
  clocksAddress = UInt(bitPattern: clockStorage)
  let lockStorage = reserve(RawSpinLock.self, 1)
  unsafe lockStorage.initialize(to: RawSpinLock())
  lockAddress = UInt(bitPattern: lockStorage)
  let stateStorage = reserve(ProcessorState.self, cpuCount)
  let heartStorage = reserve(Heart.self, cpuCount)
  let timerStorage = reserve(OneShotTimers.self, cpuCount)
  let environmentStorage = reserve(SchedulerCPUEnvironment.self, cpuCount)
  let references = reserve(SchedulerCPUReference<ProbeMachine>.self, cpuCount)
  guard let cellCount = SchedulerPlacementBoard.cellCount(cpus: cpuCount) else { return 0x09 }
  let cells = reserve(SchedulerPlacementCell.self, cellCount)
  guard
    let board = unsafe SchedulerPlacementBoard(
      storage: UnsafeMutableBufferPointer(start: cells, count: cellCount), cpus: cpuCount)
  else { return 0x09 }
  for cpu in 0..<cpuCount {
    unsafe (stateStorage + cpu).initialize(to: ProcessorState())
    unsafe (heartStorage + cpu).initialize(
      to: Heart(now: 0, identity: UInt64(cpu), machine: ProbeMachine()))
    unsafe (heartStorage + cpu).pointee.attachPlacementBoard(board, slot: cpu)
    let slots = reserve(TimerSlot.self, timerSlots)
    guard
      let queue = unsafe OneShotTimers(
        storage: UnsafeMutableBufferPointer(start: slots, count: timerSlots),
        identity: UInt64(cpu) + 1, domain: .monotonic, wakesSystem: false)
    else { return 0x0a }
    unsafe (timerStorage + cpu).initialize(to: queue)
    unsafe (environmentStorage + cpu).initialize(
      to: SchedulerCPUEnvironment(online: true, thermalHeadroom: true, runningSiblingJob: 0))
    // One cluster of equal processors.
    unsafe (references + cpu).initialize(
      to: SchedulerCPUReference(
        heart: heartStorage + cpu, cluster: 0, features: .max, capacity: 1_000, energy: 1,
        efficiency: false, isolatedSiblings: false))
  }
  statesAddress = UInt(bitPattern: stateStorage)
  heartsAddress = UInt(bitPattern: heartStorage)
  timersAddress = UInt(bitPattern: timerStorage)
  environmentsAddress = UInt(bitPattern: environmentStorage)
  let coordinatorStorage = reserve(Coordinator.self, 1)
  // In place: the coordinator is larger than a kernel stack.
  guard
    unsafe Coordinator.compose(
      at: coordinatorStorage, cpus: UnsafeBufferPointer(start: references, count: cpuCount),
      board: board)
  else { return 0x0b }
  coordinatorAddress = UInt(bitPattern: coordinatorStorage)
  let ledgerSlots = reserve(DeadlineClusterSlot.self, 1)
  let ledgerStorage = reserve(DeadlineClusterLedger.self, 1)
  unsafe ledgerStorage.initialize(
    to: DeadlineClusterLedger(storage: UnsafeMutableBufferPointer(start: ledgerSlots, count: 1)))
  ledgerAddress = UInt(bitPattern: ledgerStorage)
  guard unsafe ledger.pointee.addCluster(0, capacityPpb: UInt64(cpuCount) * processorPpb) else {
    return 0x0c
  }

  // The other processors, one at a time, each to its idle loop.
  for cpu in 1..<cpuCount {
    guard platformStartCPU(cpu) else { return 0x0d }
    var spins: UInt64 = 0
    while unsafe state(cpu).pointee.readyAt == 0 {
      spins &+= 1
      if spins > 100_000_000 { return 0x0e }
      platformSpinHint()
    }
  }

  _ = lockScheduler()
  prepare(1, mode: 0, on: 0)
  guard unsafe heart(0).pointee.create(id: 1, qos: SchedClass.interactive) else { return 0x0f }
  wakeThread(1, now: monotonic(), from: 0)
  releaseScheduler()
  // The controller runs from here; this context continues whenever this
  // processor has nothing to run.
  idle(0)
}
