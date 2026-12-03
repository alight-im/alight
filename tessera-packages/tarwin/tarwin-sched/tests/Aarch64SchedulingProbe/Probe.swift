// A small kernel that runs real threads under Tarwin's scheduler on QEMU
// (Tarwin sections 12 and 17.2).
//
// One CPU runs kernel threads that never give the processor up by
// themselves. `SchedulerHeart` decides who runs; the EL2 physical timer,
// programmed through `TarwinTime` from the scheduler's next event and the
// timer queue's next wake, is the only thing that interrupts them; the
// architecture's exception path moves each interrupt onto the interrupted
// thread's own kernel stack, where the switch is made. Nothing here advances
// a clock by hand: every figure is read from the machine's counter.
//
// The controller thread sets up each situation, sleeps on a timer while it
// plays out, and then reads what happened:
//
// - with one runnable thread, and with none, no timer interrupt arrives
//   until a timer is due (sections 12.7 and 17.2);
// - equal threads of a class share the processor equally and weighted ones
//   in proportion to their weights (section 12.2);
// - a thread of a higher class runs as soon as it wakes, and a starved
//   lower class still gets its quantum (section 12.2);
// - a deadline thread is released ahead of every other class, a deadline
//   thread that exhausts its budget shares the processor as UserInteractive,
//   and a reservation past 90% is refused (section 12.3);
// - two threads that only yield hand the processor back and forth.
//
// The figures printed are instruction-counted time on an emulator (QEMU's
// `-icount`), not the section 12.11 measurements on reference devices.
//
// The argument of `probe_fail` is a failure number, printed by Boot.S as two
// letters ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchAarch64
import TarwinSched
import TarwinTime

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_write") func write(_ text: UInt64)
@_extern(c, "probe_exit") func exitProbe()
@_extern(c, "probe_vectors_address") func vectorsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_boot_stack_top") func bootStackTop() -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_text_address") func textAddress() -> UInt64
@_extern(c, "probe_timer_storage_address") func timerStorageAddress() -> UInt64
@_extern(c, "probe_thread_entry_address") func threadEntryAddress() -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ index: UInt64) -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_shadow_stack_top") func shadowStackTop(_ index: UInt64) -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
// TarwinTime's counter veneer (`tarwin-time/tools/ArmCounter.swift`).
@_extern(c, "tarwin_clock_physical_ticks") func counterTicks() -> UInt64

// QEMU's virt machine: the distributor, CPU 0's redistributor and the
// EL2 physical timer's private interrupt.
let distributorBase: UInt64 = 0x0800_0000
let redistributorBase: UInt64 = 0x080a_0000
let timerInterrupt: UInt32 = 26

let millisecond: UInt64 = 1_000_000
let stackBytes: UInt64 = 32768
let threadLimit: UInt64 = 16
let timerSlots = 16

/// What a thread does when it runs.
enum Mode {
  /// Count and never give the processor up.
  static let spin: UInt64 = 1
  /// Sleep until each release, work, and stop after the last one.
  static let periodic: UInt64 = 2
  /// Count and yield.
  static let yield: UInt64 = 3
}

/// A word of a thread's record, shared between the thread, the scheduler's
/// machine boundary and the controller.
enum Field {
  static let mode = 0
  static let counter = 1
  /// Monotonic time of the thread's latest wake-up.
  static let wokenAt = 2
  /// Monotonic time since which the thread has been runnable and off the
  /// processor; zero while it runs or sleeps.
  static let waitingSince = 3
  static let longestWait = 4
  /// Times the thread left the processor while still runnable.
  static let preemptions = 5
  static let latencyMax = 6
  static let latencySum = 7
  static let wakeUps = 8
  /// Longest distance from a release time to the thread running.
  static let jitterMax = 9
  static let jitterSum = 10
  static let period = 11
  static let work = 12
  static let releasesLeft = 13
  static let finished = 14
  /// Wake-ups after which the scheduler had already chosen the thread.
  static let ranAtOnce = 15
}

// Invariant: Boot.S reserves sixteen zeroed 8-byte-aligned words for each of
// sixteen threads at `probe_words`; every caller passes a thread below
// sixteen and a `Field`.
func word(_ thread: UInt64, _ field: Int) -> UnsafeMutablePointer<UInt64> {
  unsafe UnsafeMutablePointer<UInt64>(
    bitPattern: UInt(wordsAddress() + thread * 128) + UInt(field) * 8)!
}

/// The architecture boundary of the processor. The registers themselves are
/// switched by `settle` once the scheduler operation is complete, so the run
/// queue is never left mid-operation on a stack that is not running; this
/// records what the scheduler asked for and holds it to the order a machine
/// relies on.
struct ProbeMachine: SchedulerMachine {
  var live: UInt64 = 0
  var consistent = true
  var switches: UInt64 = 0
  var idleEntries: UInt64 = 0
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
    idleEntries &+= 1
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
      word(thread, Field.waitingSince).pointee = at
    case .contextSwitch(_, let from, let fromRunnable, let to, _, let at):
      switches &+= 1
      if from != 0, from < threadLimit, fromRunnable {
        word(from, Field.waitingSince).pointee = at
        word(from, Field.preemptions).pointee &+= 1
      }
      if to != 0, to < threadLimit {
        let since = word(to, Field.waitingSince).pointee
        if since != 0, at &- since > word(to, Field.longestWait).pointee {
          word(to, Field.longestWait).pointee = at &- since
        }
        word(to, Field.waitingSince).pointee = 0
      }
    case .migration:
      consistent = false
    }
  }
}

typealias Heart = SchedulerHeart<ProbeMachine>

// Kernel state. One CPU runs this image and every use below is made with
// interrupts masked.
nonisolated(unsafe) var heartAddress: UInt = 0
nonisolated(unsafe) var timersAddress: UInt = 0
nonisolated(unsafe) var clocksAddress: UInt = 0
/// The thread whose stack the processor is on; zero is the idle context.
nonisolated(unsafe) var onProcessor: UInt64 = 0
nonisolated(unsafe) var interrupts: UInt64 = 0
/// Longest stretch, in counter ticks, from the start of interrupt thread work
/// to the switch it ends in.
nonisolated(unsafe) var longestThreadWorkTicks: UInt64 = 0

// Invariant: `main` stores the addresses of its own run queue, timer queue
// and clock before any thread exists and never returns, so each is live and
// pinned; one CPU uses them with interrupts masked.
var heart: UnsafeMutablePointer<Heart> { unsafe UnsafeMutablePointer<Heart>(bitPattern: heartAddress)! }
var timers: UnsafeMutablePointer<OneShotTimers> {
  unsafe UnsafeMutablePointer<OneShotTimers>(bitPattern: timersAddress)!
}
var clocks: UnsafeMutablePointer<SystemClocks> {
  unsafe UnsafeMutablePointer<SystemClocks>(bitPattern: clocksAddress)!
}

func time(at counter: UInt64) -> SystemTime {
  guard let time = unsafe clocks.pointee.read(counter: counter) else { fail(0x18) }
  return time
}

func monotonic() -> UInt64 { time(at: counterTicks()).monotonic }

func stackTop(_ thread: UInt64) -> UInt64 { thread == 0 ? bootStackTop() : threadStackTop(thread) }

/// Complete a scheduler operation: program the processor's one timer for the
/// earlier of the scheduler's next event and the timer queue's next wake, or
/// leave it off when neither needs it, and put the thread the scheduler chose
/// on the processor. The caller has interrupts masked and continues when the
/// scheduler chooses it again.
func settle(startedAt: UInt64? = nil) {
  let counter = counterTicks()
  let now = time(at: counter)
  let plan = unsafe combinedWakeProgramming(
    schedulerSliceEnd: heart.pointee.nextSliceEnd(now: now.monotonic),
    timerWake: timers.pointee.nextWake(clock: clocks.pointee, counter: counter, preparingSleep: false),
    at: now)
  switch plan {
  case .none:
    guard unsafe setArmPhysicalDeadline(nil, clock: clocks.pointee) else { fail(0x19) }
  case .atMonotonic(let deadline):
    guard unsafe setArmPhysicalDeadline(deadline, clock: clocks.pointee) else { fail(0x1a) }
  case .unavailable:
    fail(0x1b)
  }
  let from = onProcessor
  let to = unsafe heart.pointee.running
  guard unsafe heart.pointee.machine.live == to else { fail(0x1c) }
  if let startedAt {
    let spent = counterTicks() &- startedAt
    if spent > longestThreadWorkTicks { longestThreadWorkTicks = spent }
  }
  if from == to { return }
  onProcessor = to
  guard unsafe armPublishThreadStackTop(stackTop(to)) else { fail(0x1d) }
  unsafe switchArmMachineContext(save: contextAddress(from), restore: contextAddress(to))
}

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it silences the timer and asks for thread work.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frame: UInt64, _ slot: UInt64) {
  guard ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) == .currentSPxIRQ,
    let interrupt = ArmGICGroup1InterruptIO.acknowledge(), interrupt == timerInterrupt,
    setArmPhysicalCompare(nil)
  else { fail(0x20) }
  interrupts &+= 1
  ArmGICGroup1InterruptIO.finish(interrupt)
  unsafe armRequestThreadWork()
}

/// Runs on the interrupted thread's kernel stack with interrupts masked:
/// wake the threads whose timers are due, let the scheduler choose, switch.
@_cdecl("tarwin_aarch64_thread_work")
func threadWork(_ frame: UInt64, _ slot: UInt64) {
  guard unsafe armTakeThreadWork() else { fail(0x21) }
  let top = stackTop(onProcessor)
  let sp = stackPointer()
  let bytes = onProcessor == 0 ? 131072 : stackBytes
  guard sp < top, sp >= top - bytes else { fail(0x22) }
  let counter = counterTicks()
  let now = time(at: counter)
  while let due = unsafe timers.pointee.takeExpiration(at: now) {
    guard unsafe heart.pointee.wake(due.cookie, now: now.monotonic) != nil else { fail(0x23) }
    if unsafe heart.pointee.running == due.cookie {
      word(due.cookie, Field.ranAtOnce).pointee &+= 1
    }
  }
  unsafe heart.pointee.dispatch(now: now.monotonic)
  settle(startedAt: counter)
}

// MARK: What a thread may ask for

/// Sleep until `deadline` on the Monotonic clock.
func sleep(_ thread: UInt64, until deadline: UInt64, _ tolerance: TimerTolerance) {
  let mask = armMaskArchitectedExceptions()
  let now = time(at: counterTicks())
  if deadline > now.monotonic {
    guard
      unsafe timers.pointee.arm(deadline: deadline, at: now, tolerance: tolerance, cookie: thread)
        != nil,
      unsafe heart.pointee.blockRunning(now: now.monotonic) != nil
    else { fail(0x28) }
    settle()
  }
  armRestoreArchitectedExceptionMask(mask)
}

/// Sleep until another thread wakes this one.
func park() {
  let mask = armMaskArchitectedExceptions()
  guard unsafe heart.pointee.blockRunning(now: monotonic()) != nil else { fail(0x29) }
  settle()
  armRestoreArchitectedExceptionMask(mask)
}

func yield() {
  let mask = armMaskArchitectedExceptions()
  unsafe heart.pointee.dispatch(now: monotonic(), yield: true)
  settle()
  armRestoreArchitectedExceptionMask(mask)
}

func busy(for duration: UInt64) {
  let end = monotonic() &+ duration
  while monotonic() < end {}
}

func worker(_ thread: UInt64) -> Never {
  var release = monotonic()
  while true {
    switch word(thread, Field.mode).pointee {
    case Mode.spin:
      word(thread, Field.counter).pointee &+= 1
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
    case Mode.yield:
      word(thread, Field.counter).pointee &+= 1
      yield()
    default:
      fail(0x2b)
    }
  }
}

// MARK: What the controller does

func prepare(_ thread: UInt64, mode: UInt64) {
  word(thread, Field.mode).pointee = mode
  guard
    unsafe initializeArmMachineContext(
      storage: contextAddress(thread), stackTop: threadStackTop(thread),
      entry: threadEntryAddress(), argument: thread, shadowStackPointer: shadowStackTop(thread))
  else { fail(0x30) }
}

func start(_ thread: UInt64, qos: UInt8, priority: Int = 0, mode: UInt64) {
  let mask = armMaskArchitectedExceptions()
  prepare(thread, mode: mode)
  let now = monotonic()
  guard unsafe heart.pointee.create(id: thread, qos: qos, priority: priority),
    unsafe heart.pointee.wake(thread, now: now) != nil
  else { fail(0x31) }
  settle()
  armRestoreArchitectedExceptionMask(mask)
}

func startDeadline(_ thread: UInt64, budget: UInt64, period: UInt64, mode: UInt64) {
  let mask = armMaskArchitectedExceptions()
  prepare(thread, mode: mode)
  let now = monotonic()
  guard
    unsafe heart.pointee.createDeadline(
      id: thread, budget: budget, period: period, deadline: period, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true),
    unsafe heart.pointee.wake(thread, now: now) != nil
  else { fail(0x32) }
  settle()
  armRestoreArchitectedExceptionMask(mask)
}

/// Take a runnable thread off the run queue where it stands.
func stop(_ thread: UInt64) {
  let mask = armMaskArchitectedExceptions()
  guard unsafe heart.pointee.block(thread, now: monotonic()) != nil else { fail(0x33) }
  settle()
  armRestoreArchitectedExceptionMask(mask)
}

func resume(_ thread: UInt64) {
  let mask = armMaskArchitectedExceptions()
  guard unsafe heart.pointee.wake(thread, now: monotonic()) != nil else { fail(0x34) }
  settle()
  armRestoreArchitectedExceptionMask(mask)
}

func service(_ thread: UInt64) -> UInt64 {
  let mask = armMaskArchitectedExceptions()
  guard let service = unsafe heart.pointee.serviceTime(thread, now: monotonic()) else { fail(0x35) }
  armRestoreArchitectedExceptionMask(mask)
  return service
}

func rest(_ duration: UInt64) { sleep(1, until: monotonic() &+ duration, .strict) }

func spread(_ a: UInt64, _ b: UInt64) -> UInt64 { a > b ? a &- b : b &- a }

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
  let frequency = armCounterFrequency()

  // Tickless (sections 12.7 rule 2 and 17.2 rule 3): alone on the processor,
  // no timer interrupt; asleep with the processor idle, only the one the
  // timer is due at.
  do {
    let before = interrupts
    busy(for: 20 * millisecond)
    guard interrupts == before else { fail(0x40) }
    let idleBefore = unsafe heart.pointee.machine.idleEntries
    let deadline = monotonic() &+ 20 * millisecond
    sleep(1, until: deadline, .strict)
    guard monotonic() >= deadline, interrupts == before &+ 1,
      unsafe heart.pointee.machine.idleEntries == idleBefore &+ 1
    else { fail(0x41) }
    note("tickless.alone.interrupts", 0)
    note("tickless.idle.interrupts", 1)
  }

  // Fairness (section 12.2 rule 2): two equal Default threads that never
  // yield end with equal service and equal work.
  do {
    let window = 300 * millisecond
    start(2, qos: SchedClass.normal, mode: Mode.spin)
    start(3, qos: SchedClass.normal, mode: Mode.spin)
    let before = interrupts
    rest(window)
    let a = service(2), b = service(3)
    let workA = word(2, Field.counter).pointee, workB = word(3, Field.counter).pointee
    guard a &+ b >= window / 10 * 9, spread(a, b) * 20 <= a &+ b else { fail(0x42) }
    guard workA != 0, workB != 0, spread(workA, workB) * 10 <= workA &+ workB else { fail(0x43) }
    guard word(2, Field.preemptions).pointee != 0, word(3, Field.preemptions).pointee != 0,
      interrupts > before &+ 2
    else { fail(0x44) }
    note("fairness.equal.service.a.ns", a)
    note("fairness.equal.service.b.ns", b)
    note("fairness.equal.preemptions", word(2, Field.preemptions).pointee &+ word(3, Field.preemptions).pointee)
    stop(2)
    stop(3)
  }

  // Weights (section 12.2 rule 2): relative priority +15 against -1 is
  // weight 32 against 16, so twice the service.
  do {
    start(4, qos: SchedClass.normal, priority: 15, mode: Mode.spin)
    start(5, qos: SchedClass.normal, priority: -1, mode: Mode.spin)
    rest(300 * millisecond)
    let heavy = service(4), light = service(5)
    guard light != 0, heavy * 10 >= light * 18, heavy * 10 <= light * 22 else { fail(0x45) }
    note("fairness.weighted.service.heavy.ns", heavy)
    note("fairness.weighted.service.light.ns", light)
    stop(4)
    stop(5)
  }

  // Precedence (section 12.2 rule 1): against two Default threads that never
  // yield, a UserInteractive thread has the processor at once on every
  // wake-up.
  do {
    resume(2)
    resume(3)
    let releases: UInt64 = 40
    word(6, Field.period).pointee = 5 * millisecond
    word(6, Field.work).pointee = millisecond / 2
    word(6, Field.releasesLeft).pointee = releases
    start(6, qos: SchedClass.interactive, mode: Mode.periodic)
    rest(releases * 5 * millisecond + 20 * millisecond)
    guard word(6, Field.finished).pointee == 1, word(6, Field.wakeUps).pointee == releases,
      word(6, Field.ranAtOnce).pointee == releases
    else { fail(0x46) }
    // Never behind a Default thread's slice.
    guard word(6, Field.latencyMax).pointee < millisecond else { fail(0x47) }
    note("wake.interactive.latency.max.ns", word(6, Field.latencyMax).pointee)
    note("wake.interactive.latency.mean.ns", word(6, Field.latencySum).pointee / releases)
    stop(3)
  }

  // Starvation bound (section 12.2 rule 1): under a UserInteractive thread
  // that never yields, the Default thread still runs, having waited its
  // bound and no longer than the bound and the quantum in progress.
  do {
    let window = 550 * millisecond
    word(2, Field.longestWait).pointee = 0
    let defaultBefore = service(2)
    start(7, qos: SchedClass.interactive, mode: Mode.spin)
    let interactiveBefore = service(7)
    rest(window)
    let starved = service(2) &- defaultBefore, interactive = service(7) &- interactiveBefore
    let wait = word(2, Field.longestWait).pointee
    guard starved != 0, interactive >= window / 10 * 8 else { fail(0x48) }
    guard wait >= 100 * millisecond, wait <= 110 * millisecond else { fail(0x49) }
    note("starvation.default.longest-wait.ns", wait)
    note("starvation.default.service.ns", starved)
    stop(2)
  }

  // Deadline class (section 12.3 rule 2): with the UserInteractive thread
  // still spinning, every release of a deadline thread runs ahead of it.
  do {
    let releases: UInt64 = 30
    word(8, Field.period).pointee = 10 * millisecond
    word(8, Field.work).pointee = millisecond
    word(8, Field.releasesLeft).pointee = releases
    startDeadline(8, budget: 2 * millisecond, period: 10 * millisecond, mode: Mode.periodic)
    rest(releases * 10 * millisecond + 30 * millisecond)
    guard word(8, Field.finished).pointee == 1, word(8, Field.wakeUps).pointee == releases,
      word(8, Field.ranAtOnce).pointee == releases
    else { fail(0x4a) }
    guard word(8, Field.jitterMax).pointee < millisecond else { fail(0x4b) }
    note("deadline.release.jitter.max.ns", word(8, Field.jitterMax).pointee)
    note("deadline.release.jitter.mean.ns", word(8, Field.jitterSum).pointee / releases)
  }

  // Budget (section 12.3 rule 2): a deadline thread that never stops gets
  // its budget ahead of the UserInteractive thread every period and shares
  // the rest with it as UserInteractive, so it ends ahead without starving
  // the other.
  do {
    let window = 400 * millisecond
    let interactiveBefore = service(7)
    startDeadline(9, budget: 2 * millisecond, period: 20 * millisecond, mode: Mode.spin)
    rest(window)
    let reserved = service(9), interactive = service(7) &- interactiveBefore
    guard reserved > interactive, interactive * 10 >= window * 3 else { fail(0x4c) }
    note("deadline.budget.service.reserved.ns", reserved)
    note("deadline.budget.service.interactive.ns", interactive)

    // Admission (section 12.3 rule 1): threads 8 and 9 hold 20% and 10%.
    // Sixty percent more reaches 90% and is admitted; anything further is
    // refused.
    let mask = armMaskArchitectedExceptions()
    let admitted = unsafe heart.pointee.createDeadline(
      id: 10, budget: 6 * millisecond, period: 10 * millisecond, deadline: 10 * millisecond,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true)
    let refused = unsafe !heart.pointee.createDeadline(
      id: 12, budget: millisecond, period: 100 * millisecond, deadline: 100 * millisecond,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true)
    guard admitted, refused, unsafe heart.pointee.remove(10, now: monotonic()) != nil else {
      fail(0x4d)
    }
    settle()
    armRestoreArchitectedExceptionMask(mask)
    stop(9)
    stop(7)
  }

  // Yield: two UserInteractive threads that only yield hand the processor
  // back and forth. A yield closes the request in progress; the other
  // thread runs whenever it is eligible, which is nearly every time.
  do {
    let rounds: UInt64 = 1000
    start(11, qos: SchedClass.interactive, mode: Mode.yield)
    let switchesBefore = unsafe heart.pointee.machine.switches
    let workBefore = word(11, Field.counter).pointee
    let started = counterTicks()
    var round: UInt64 = 0
    while round < rounds {
      yield()
      round &+= 1
    }
    let ticks = counterTicks() &- started
    let switches = unsafe heart.pointee.machine.switches &- switchesBefore
    let turns = word(11, Field.counter).pointee &- workBefore
    guard switches >= rounds, turns * 2 >= rounds else { fail(0x4e) }
    let elapsed = counterDuration(ticks, frequency: frequency)
    guard elapsed.valid else { fail(0x4f) }
    note("yield.switches", switches)
    note("yield.turns.other", turns)
    note("yield.switch.mean.ns", elapsed.ns / switches)
    stop(11)
  }

  guard unsafe heart.pointee.machine.consistent else { fail(0x50) }
  let work = counterDuration(longestThreadWorkTicks, frequency: frequency)
  guard work.valid else { fail(0x51) }
  note("interrupt.thread-work.longest.ns", work.ns)
  note("interrupts", interrupts)
  note("switches", unsafe heart.pointee.machine.switches)
  unsafe write(UInt64(UInt(bitPattern: UnsafeRawPointer(passMessage.utf8Start))))
  exitProbe()
  while true {}
}

let passMessage: StaticString = "AARCH64-SCHEDULING\n"

/// Entry of every thread. A thread starts with what its first switch had
/// masked; from here it runs with interrupts on.
@_cdecl("probe_thread_entry")
func threadEntry(_ thread: UInt64) -> Never {
  armRestoreArchitectedExceptionMask(0)
  if thread == 1 { controller() }
  worker(thread)
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    armSpinPause()
  }
  return true
}

/// The boot thread: bring the processor up, start the controller and become
/// the idle context.
@_cdecl("probe_main")
func main() -> UInt64 {
  let perCPU = perCPUAddress()
  // Invariant: Boot.S reserves the 64-byte per-CPU block at this address.
  unsafe UnsafeMutablePointer<UInt64>(
    bitPattern: UInt(perCPU) + UInt(ArmPerCPUExceptionLayout.exceptionStackTop))!.pointee =
    exceptionStackTop()
  guard armInstallPerCPUBase(perCPU),
    unsafe armPublishThreadStackTop(bootStackTop()),
    unsafe installArmExceptionVectors(table: vectorsAddress())
  else { return 0x01 }

  // The interrupt controller: distributor, this CPU's redistributor, then
  // the CPU interface. The priority width is readable only once the
  // system-register interface is on, so the first initialization uses the
  // four-bit space every implementation has.
  guard let distributor = ArmGICDistributorMMIO(base: distributorBase),
    let redistributor = ArmGICRedistributorMMIO(rdBase: redistributorBase)
  else { return 0x02 }
  distributor.write32(.control, ArmGICDistributorControl.tarwinBase)
  guard distributor.waitForRegisterWriteComplete(),
    distributor.read32(.control) & ArmGICDistributorControl.tarwinBase
      == ArmGICDistributorControl.tarwinBase
  else { return 0x03 }
  redistributor.wakeWrite()
  guard spinUntil(1_000_000, { redistributor.wakeReadComplete() }) else { return 0x04 }
  func policy(_ space: ArmGICPrioritySpace) -> ArmGICPseudoNMIPolicy? {
    ArmGICPseudoNMIPolicy(
      space: space, watchdogPriority: 0x20, profilingPriority: 0x30, ordinaryPriority: 0xa0,
      maskOrdinaryInterruptsPMR: 0x40, interruptsOnPMR: 0xf0)
  }
  guard let coarse = ArmGICPrioritySpace(implementedBits: 4), let first = policy(coarse),
    ArmGICCPUInterface.initializeForTarwin(policy: first)
  else { return 0x05 }
  guard let space = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
    let policy = policy(space), ArmGICCPUInterface.initializeForTarwin(policy: policy)
  else { return 0x06 }
  // The timer interrupt resets to Group 0, which would arrive as FIQ.
  guard redistributor.assignPrivateToGroup1(timerInterrupt),
    redistributor.writePrivatePriority(timerInterrupt, policy.ordinaryPriority),
    redistributor.setPrivateEnabled(timerInterrupt, enabled: true)
  else { return 0x07 }
  distributor.synchronize()

  // The clock, the timer queue and the run queue live in this frame, which
  // is never left.
  let origin = counterTicks()
  guard var clock = SystemClocks(frequency: armCounterFrequency(), counter: origin) else {
    return 0x08
  }
  // Invariant: Boot.S reserves 4096 zeroed bytes at `probe_timer_storage`,
  // more than sixteen timer slots, used by this queue alone.
  let slots = unsafe UnsafeMutableBufferPointer<TimerSlot>(
    start: UnsafeMutablePointer<TimerSlot>(bitPattern: UInt(timerStorageAddress())),
    count: timerSlots)
  guard MemoryLayout<TimerSlot>.stride * timerSlots <= 4096,
    var queue = unsafe OneShotTimers(
      storage: slots, identity: 1, domain: .monotonic, wakesSystem: false)
  else { return 0x09 }
  var run = Heart(now: 0, identity: 0, machine: ProbeMachine())
  // Invariant: the three are locals of this frame, which never returns.
  withUnsafeMutablePointer(to: &clock) { clocksAddress = UInt(bitPattern: $0) }
  withUnsafeMutablePointer(to: &queue) { timersAddress = UInt(bitPattern: $0) }
  withUnsafeMutablePointer(to: &run) { heartAddress = UInt(bitPattern: $0) }

  prepare(1, mode: 0)
  guard unsafe heart.pointee.create(id: 1, qos: SchedClass.interactive),
    unsafe heart.pointee.wake(1, now: monotonic()) != nil
  else { return 0x0a }
  // The controller runs from here; this context continues when nothing is
  // runnable.
  settle()
  armRestoreArchitectedExceptionMask(0)
  while true { armWaitForInterrupt() }
}
