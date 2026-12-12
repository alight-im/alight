// A small multiprocessor kernel that runs real threads under Tarwin's
// scheduler on QEMU (Tarwin sections 12 and 17.2). This file is the part
// every architecture shares; `<ISA>SMPSchedulingProbe/Platform.swift` is the
// architecture boundary under it, and its Boot.S the reset code and the
// memory. `../SchedulingProbe` is the same idea on one processor.
//
// The scheduler is the kernel's: `KernelScheduler` of `../../sched-kernel`
// (`TarwinSchedKernel`), which keeps every processor's run queue, timer
// queue and one-shot timer, the placement coordinator and the cluster's
// deadline ledger behind the scheduler lock. The probe is that module's
// platform (`ProbePlatform`): the counter, the interrupt mask, the timer,
// the register switch and the reschedule interrupt of the architecture
// under it, and one scheduler record a thread. Nothing here decides
// anything about scheduling; the probe starts threads, asks the scheduler
// what a kernel asks of it, and checks what the threads then got.
//
// The controller thread sets up each situation, sleeps on a timer while it
// plays out, and then reads what happened:
//
// - every processor comes up and reaches its idle loop;
// - the idle governor chooses the deepest synthetic state an empty
//   processor can pay for, the medium state a sleeping Normal thread's
//   wake-latency tolerance keeps, and only the zero-latency state while an
//   interactive thread is resident (section 12.7 rule 2);
// - threads woken while processors are idle land on different processors,
//   each has a whole processor, and no timer interrupt arrives on a
//   processor that runs one thread (sections 12.7, 12.8 and 17.2);
// - with more threads than processors none is idle, and a processor that
//   becomes idle pulls a waiting thread (section 12.8);
// - two Normal threads whose required synthetic ISA feature only one
//   processor has stay on that processor even while every other processor
//   is idle, and direct runnable-to-runnable switches between them prove
//   same-processor preemption rather than mere machine-wide progress
//   (sections 12.2, 12.6 rule 3 and 12.8);
// - mutating one such confined thread's relative priority and requested
//   slice while both stay live redistributes their weighted sharing in the
//   exact direction of the mutation in both directions and back, an
//   out-of-range priority or slice is refused atomically with the last
//   accepted distribution undisturbed, and the longest slice keeps the
//   even split the equal weights install (section 12.2);
// - a synchronous-IPC server runs on its caller's interactive scheduling
//   context while the machine-accounting boundary and the process-energy run
//   book keep the donated service charged to that caller, not to the server's
//   own account, and priority inheritance raises a Background owner
//   through a full machine of Default work until the wait ends (sections
//   12.2 rule 3, 12.5 and 16.4);
// - a UserInteractive thread runs at once on every wake-up while Default
//   threads occupy every processor (section 12.2);
// - with processors offline their threads share the rest, and periodic
//   balancing spreads them once the processors are back (section 12.8);
// - evacuating a processor for hot-plug moves every sleeping resident to
//   the surviving processor and moves its armed sleep timer with it, so the
//   deadline arrives neither early nor from the evacuated queue; the empty
//   processor then disarms its own comparator before its deep scheduler
//   registration withdraws and restores as a new generation whose first sleep
//   deadline fires on the returning processor (sections 12.8, 17.2 and 18.3);
// - on a vulnerable physical core, hardware threads never execute threads of
//   different jobs at once, a foreign-job hold still receives whole-slice
//   turns, and it receives the core once the conflicting thread is gone
//   (section 25.8);
// - a Background member of a work interval receives no processor behind a
//   full machine of Default work until the interval's boost raises it, and
//   completing the interval clears that boost again (section 12.4);
// - a thermal-pressure reaction that caps Background work to a tenth of
//   every window cuts a Background spinner from a whole processor to that
//   allowance without starving it, the windows renewing its service while
//   an uncapped Default thread keeps its whole processor beside it, the
//   reaction with no policy restores the whole processor when the zone
//   cools, and the propagated decision of a machine-wide evaluation
//   enforces and lifts the same cap through its own entry (section 26.4
//   rule 1);
// - a deadline thread is released ahead of every other class on whichever
//   processor it wakes on, two deadline threads that together need more
//   than one processor both get their budget, and admission is against the
//   cluster: reservations past 90% of its processors are refused
//   (section 12.3);
// - a thread asleep to a deadline that another thread wakes first is told
//   so, and a thread removed from the scheduler is gone from its run queue
//   (section 17.2);
// - the cluster's frequency pass asks its synthetic hardware for the exact
//   operating point the saturated demand selects, an active work interval's
//   completion history reaches the pass as an independent demand floor, a
//   thermal ceiling moves the request to the fastest point it keeps or to
//   the slowest one with the cap unmet, a refused request is retried by the
//   re-armed periodic pass, every accepted write is drained as an exact
//   per-CPU process-energy boundary, the committed epochs on either side
//   carry exactly the certified power of the frequency being left, and the
//   controlled process account retires only once no CPU is bound to it
//   (sections 12.4, 12.7 rule 1, 26.4 rule 1 and 26.5);
// - a thermal-pressure report drives the platform's response ladder in
//   section 26.4 rule 1's protection order: frequency first, the class caps
//   of the enforced rung second. A report whose frequency step the hardware
//   accepts at once is enforced at the measured rung; one whose corrective
//   request is refused escalates enforcement to the stricter rung without
//   changing the measured pressure, the next periodic pass lifts that
//   escalation once an accepted point inside the measured rung's ceiling is
//   in force, and a cooling report returns the cluster to an unconstrained
//   nominal reaction.
//
// The longest time a processor spent with interrupts masked for the
// scheduler lock is reported through `PreemptionBudgetMonitor`
// (section 12.9). Like every figure printed, it is instruction-counted time
// on an emulator (QEMU's `-icount`), not a measurement on a reference
// device, so the 20 microsecond bound is reported against and not enforced.
//
// The argument of `probe_fail` is a failure number, printed by Boot.S as two
// letters ('a' is 0): the high and low four bits of the number. Distinct
// checks in this shared scenario use distinct numbers, so the exit word
// identifies the failed evidence before the log is consulted.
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
import TarwinSchedEnergy
import TarwinSchedKernel
import TarwinTime
import TarwinTimeDeep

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
/// Threads the scheduler may be told of. Those from `threadLimit` on have a
/// scheduler record and nothing else: they are admitted and removed, never
/// woken.
let recordLimit: UInt64 = 20
let timerSlots = 16
let cpuCount = 4
/// One whole processor, in parts per billion of reserved time.
let wholeProcessorPpb: UInt64 = 1_000_000_000
/// Every thread belongs to one job, which caps nothing. During the
/// isolated-core scenario one marked thread belongs to a second job.
let job: UInt64 = 1
let jobLimitPpb = UInt64(cpuCount) * wholeProcessorPpb
let foreignCoreThread: UInt64 = 3
nonisolated(unsafe) var foreignCoreJobEnabled: UInt64 = 0
/// The job each logical processor last switched to, indexed by processor.
/// Scheduler events are serialized by the scheduler lock, so this is the
/// exact sibling-execution overlap evidence of the isolated-core scenario.
nonisolated(unsafe) var coreRunningJobs = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var coreOverlapViolations: UInt64 = 0

// Same-processor preemption evidence. Bit 62 is a synthetic feature of this
// probe alone: the boot processor publishes it only on the processor opposite
// itself, and while the scenario is installed exactly threads 8 and 9 require
// it. Placement therefore has to keep both spinning threads on that one
// processor even though the rest of the machine is idle. This uses section
// 12.6 rule 3's hard ISA eligibility rather than a pinning interface.
let preemptionFirstThread: UInt64 = 8
let preemptionSecondThread: UInt64 = 9
let preemptionFeatureBit: UInt64 = 1 << 62
nonisolated(unsafe) var preemptionProbeCPU: UInt64 = 0
nonisolated(unsafe) var preemptionPairEnabled: UInt64 = 0
nonisolated(unsafe) var preemptionPairSwitches: UInt64 = 0

func preemptionRequiredFeatures(for thread: UInt64) -> UInt64 {
  if preemptionPairEnabled != 0,
    thread == preemptionFirstThread || thread == preemptionSecondThread
  {
    return preemptionFeatureBit
  }
  return 0
}

// Synchronous-IPC donation evidence (sections 12.5 and 16.4). The server
// thread publishes one receiver token; the controller publishes the loan it
// receives before its direct operation yields the processor. While the
// scenario is installed the machine boundary treats a server executing with
// the controller charging as the only legitimate non-idle accounting pair
// whose two threads differ, and counts those boundaries as direct evidence.
let donationService: UInt64 = 23
let donationCallerThread: UInt64 = 1
let donationServerThread: UInt64 = 2
nonisolated(unsafe) var donationReceiver: BootstrapCPU.Receiver? = nil
nonisolated(unsafe) var donationLoan: BootstrapCPU.Donation? = nil
nonisolated(unsafe) var donationProbeEnabled: UInt64 = 0
nonisolated(unsafe) var donationAccountingPairs: UInt64 = 0

/// Hot-plug evacuation scans every resident in one pass. Sixteen words are
/// the coordinator's thread limit; narrower scans can report a transient
/// timer-owner fault before that owner's thread slot has been visited.
nonisolated(unsafe) var evacuationScanWords = InlineArray<16, UInt64>(repeating: 0)

// The probe's synthetic frequency hardware (sections 12.7 rule 1 and 26.4
// rule 1). Three operating points exist only once the controller installs
// them near the end of the run, so no earlier scenario carries frequency
// passes; a zero ceiling word is no ceiling. Every word is written under
// the scheduler lock or before any processor can read it, like the other
// probe state.
let frequencyLowHz: UInt64 = 500_000_000
let frequencyMidHz: UInt64 = 1_000_000_000
let frequencyHighHz: UInt64 = 2_000_000_000
nonisolated(unsafe) var frequencyPointsAddress: UInt = 0
nonisolated(unsafe) var frequencyDomainEnabled: UInt64 = 0
nonisolated(unsafe) var frequencyCeilingHz: UInt64 = 0
nonisolated(unsafe) var frequencyRequests: UInt64 = 0
nonisolated(unsafe) var frequencyRefusals: UInt64 = 0
nonisolated(unsafe) var frequencyLastHz: UInt64 = 0
nonisolated(unsafe) var frequencyRefuseNext: UInt64 = 0
nonisolated(unsafe) var frequencyWorkIntervalPpb: UInt64 = 0

// Process-energy accounting evidence (section 26.5). The synthetic machine
// starts at its fastest certified point. Accepted cluster writes are exact
// per-CPU boundaries: the requester records one pending boundary for every
// CPU, and each CPU drains its own ordered queue inside the scheduler-lock
// serialization before any thread can resume there. Thirty-two slots a CPU are
// far beyond the bounded number of scenario writes; overflow is malformed
// probe composition, not a dropped accounting boundary.
nonisolated(unsafe) var frequencyCurrentHz: UInt64 = frequencyHighHz
let frequencyPendingSlotsPerCPU = 32
nonisolated(unsafe) var frequencyPending = InlineArray<128, UInt64>(repeating: 0)
nonisolated(unsafe) var frequencyPendingHeads = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var frequencyPendingTails = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var frequencyBoundariesEnqueued: UInt64 = 0
nonisolated(unsafe) var frequencyBoundariesDrained: UInt64 = 0
nonisolated(unsafe) var energyRunBookAddress: UInt = 0
nonisolated(unsafe) var energyModelAddress: UInt = 0
nonisolated(unsafe) var energyCallerAccount: SchedulerEnergyAccount? = nil
nonisolated(unsafe) var energyServerAccount: SchedulerEnergyAccount? = nil
nonisolated(unsafe) var energyFrequencyAccount: SchedulerEnergyAccount? = nil
nonisolated(unsafe) var energyFrequencyProbeEnabled: UInt64 = 0
let energyFrequencyThread: UInt64 = 15
let energyLowPowerMicrowatts: UInt64 = 100_000
let energyMidPowerMicrowatts: UInt64 = 180_000
let energyHighPowerMicrowatts: UInt64 = 300_000

// One pinned periodic work group for the boost scenario. Its member storage
// holds the boosted thread; the object itself is initialized in place in the
// arena because it cannot be copied once its storage is pinned.
nonisolated(unsafe) var workIntervalAddress: UInt = 0

// The probe's synthetic idle-state table and what each processor's idle
// loop was last asked to enter (section 12.7 rule 2). The shallow state
// costs no wake latency, the medium state two milliseconds and the deep
// state twenty. The class tolerances put Normal between the medium and
// deep totals and UserInteractive below the medium one, so a resident
// sleeper's class alone decides the observable choice. `.max` in a state
// word is no governed state. Each word has one writer, the processor it
// names; the controller reads it only after giving that processor time to
// publish it.
let idleShallowState: UInt64 = 0
let idleMediumState: UInt64 = 1
let idleDeepState: UInt64 = 2
let idleNormalTolerance: UInt64 = 10 * millisecond
let idleInteractiveTolerance: UInt64 = millisecond
nonisolated(unsafe) var idleStatesAddress: UInt = 0
nonisolated(unsafe) var idlePlans = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var idleLastState = InlineArray<4, UInt64>(repeating: UInt64.max)
nonisolated(unsafe) var idleLastPredictionNS = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var idleLastToleranceNS = InlineArray<4, UInt64>(repeating: 0)

func corePlacementJob(_ thread: UInt64) -> UInt64 {
  thread == foreignCoreThread && foreignCoreJobEnabled != 0 ? job + 1 : job
}

/// What a thread does when it runs.
enum Mode {
  /// Count and never give the processor up.
  static let spin: UInt64 = 1
  /// Sleep until each release, work, and stop after the last one.
  static let periodic: UInt64 = 2
  /// Sleep to a deadline far away, record how the sleep ended, and stop.
  static let nap: UInt64 = 3
  /// Park as a synchronous-service receiver, serve one call, reply, and stop.
  static let donationServer: UInt64 = 4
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
  /// Wake-ups whose own dispatch chose the thread.
  static let ranAtOnce = 12
  /// The processor whose run queue holds the thread, as the scheduler's
  /// migration events have it.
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

/// The processor an event names, as the index the probe counts by.
func eventProcessor(_ identity: UInt64) -> UInt64? {
  guard let index = KernelScheduler<ProbePlatform>.processorIndex(ofEventCPU: identity),
    index < cpuCount
  else { return nil }
  return UInt64(index)
}

/// The architecture boundary of one processor's run queue. The registers
/// themselves are switched by `ProbePlatform.switchThread` once the
/// scheduler operation is complete; this records what the scheduler asked
/// for and holds it to the order a machine relies on.
struct ProbeMachine: SchedulerMachine {
  var live: UInt64 = 0
  var consistent = true
  var switches: UInt64 = 0
  var accountedExecuting: UInt64 = 0
  var accountedCharging: UInt64 = 0
  /// The machine model's lazy-vector traffic. Only the controller first-uses
  /// SVE, so every nonzero extended-vector mask is exactly that one bit of
  /// thread 1; anything else is a scheduler contract violation.
  var vectorEnables: UInt64 = 0
  var vectorSaves: UInt64 = 0
  var vectorRestores: UInt64 = 0
  /// The thread this run queue woke last and when, until its next switch.
  var woken: UInt64 = 0
  var wokenAt: UInt64 = 0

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
  /// A split accounting pair is exact evidence of synchronous-IPC donation
  /// while that scenario is installed, and impossible at every other time
  /// in this probe: ordinary execution is charged to the thread executing.
  mutating func checkCPUAccounting(executing: UInt64, charging: UInt64) {
    if executing == charging { return }
    guard donationProbeEnabled != 0, executing == donationServerThread,
      charging == donationCallerThread
    else {
      consistent = false
      return
    }
    donationAccountingPairs &+= 1
  }

  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    if accountedExecuting != executing || accountedCharging != charging {
      consistent = false
    } else {
      checkCPUAccounting(executing: executing, charging: charging)
    }
    accountedExecuting = 0
    accountedCharging = 0
  }
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    if accountedExecuting != 0 || accountedCharging != 0 {
      consistent = false
    } else {
      checkCPUAccounting(executing: executing, charging: charging)
    }
    accountedExecuting = executing
    accountedCharging = charging
  }
  mutating func saveExtendedVectors(thread: UInt64, mask: UInt8) {
    guard thread == 1, mask == ExtendedVectorUnit.sve.bit else {
      consistent = false
      return
    }
    vectorSaves &+= 1
  }
  mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    guard mask != 0 else { return }
    guard thread == 1, mask == ExtendedVectorUnit.sve.bit else {
      consistent = false
      return
    }
    vectorRestores &+= 1
  }
  mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    guard unit == .sve, thread == 1, mask == ExtendedVectorUnit.sve.bit else {
      consistent = false
      return false
    }
    vectorEnables &+= 1
    return true
  }
  mutating func schedulerEvent(_ event: SchedulerEvent) {
    switch event {
    case .wakeUp(_, let thread, let at):
      guard thread < threadLimit else { return }
      word(thread, Field.wokenAt).pointee = at
      woken = thread
      wokenAt = at
    case .contextSwitch(let cpu, let from, let fromRunnable, let to, _, let at):
      switches &+= 1
      // A wake-up is followed by its dispatch at the same instant: a switch
      // to the woken thread then is the wake-up's own.
      if to != 0, to == woken, at == wokenAt { word(to, Field.ranAtOnce).pointee &+= 1 }
      woken = 0
      let processor = eventProcessor(cpu)
      if preemptionPairEnabled != 0 {
        let pairFrom = from == preemptionFirstThread || from == preemptionSecondThread
        let pairTo = to == preemptionFirstThread || to == preemptionSecondThread
        if pairFrom || pairTo {
          if let confined = processor, confined == preemptionProbeCPU {
            // Neither worker ever yields or blocks in its spinning phase, so
            // a direct switch from one to the other with the outgoing thread
            // still runnable is the same-processor preemption being proved.
            if pairFrom, pairTo, fromRunnable { preemptionPairSwitches &+= 1 }
          } else {
            consistent = false
          }
        }
      }
      if let index = processor {
        let cpuIndex = Int(index)
        let incomingJob = to == 0 ? 0 : corePlacementJob(to)
        coreRunningJobs[cpuIndex] = incomingJob
        if incomingJob != 0 {
          for other in 0..<cpuCount where other != cpuIndex && other / 2 == cpuIndex / 2 {
            let siblingJob = coreRunningJobs[other]
            if siblingJob != 0, siblingJob != incomingJob { coreOverlapViolations &+= 1 }
          }
        }
        if to != 0, to < threadLimit { word(to, Field.ranOn).pointee |= 1 << index }
      }
    case .migration(let thread, let from, let to, _):
      guard thread < threadLimit else { return }
      guard let from = eventProcessor(from), let to = eventProcessor(to) else {
        consistent = false
        return
      }
      if from == to || word(thread, Field.resident).pointee != from { consistent = false }
      word(thread, Field.resident).pointee = to
      word(thread, Field.migrations).pointee &+= 1
    }
  }
}


/// The target clock of this probe's one kernel process. The scheduler lock
/// is already held when a metering machine asks the time.
struct ProbeTargetClock: SchedulerTargetClock {
  mutating func monotonicNow() -> UInt64 { monotonic() }
  mutating func sharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { true }
}

// Kernel state, carved out of the arena Boot.S reserves by the boot
// processor before any other processor or thread exists. The addresses never
// change afterwards.
nonisolated(unsafe) var arenaUsed: UInt64 = 0
nonisolated(unsafe) var clocksAddress: UInt = 0
nonisolated(unsafe) var schedulerAddress: UInt = 0
nonisolated(unsafe) var recordsAddress: UInt = 0
nonisolated(unsafe) var readyAddress: UInt = 0
nonisolated(unsafe) var targetMeterCompositionAddress: UInt = 0
nonisolated(unsafe) var deepLanesAddress: UInt = 0
nonisolated(unsafe) var deepSchedulerSourcesAddress: UInt = 0
nonisolated(unsafe) var deepSleepTimerSourcesAddress: UInt = 0
nonisolated(unsafe) var deepRemoteCallsAddress: UInt = 0

/// Fixed lane geometry of the probe's deep deadline centers. Four timer
/// slots a queue and four center sources are exactly the lane's two own
/// queues plus the scheduler execution and sleep-queue projections.
let deepLaneTimerSlots = 4
let deepLaneCenterSlots = 4

// Invariant: `runProbe` reserves and initializes exactly three idle states
// at `idleStatesAddress` before the scheduler exists, and nothing frees or
// moves them.
func probeIdleStates() -> UnsafeBufferPointer<IdleState> {
  guard idleStatesAddress != 0 else { return unsafe UnsafeBufferPointer(start: nil, count: 0) }
  let states = unsafe UnsafeMutablePointer<IdleState>(bitPattern: idleStatesAddress)!
  return unsafe UnsafeBufferPointer(start: states, count: 3)
}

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

// Invariant: as `reserve`; this form is for a composition whose cache-line
// layout is stricter than the alignment of its element type.
func reserveAlignedBytes(_ bytes: Int, alignment: UInt64) -> UnsafeMutableRawPointer {
  guard bytes > 0, alignment != 0, alignment & (alignment - 1) == 0 else { fail(0x11) }
  let mask = alignment - 1
  let start = (arenaAddress() + arenaUsed + mask) & ~mask
  let end = start + UInt64(bytes)
  guard end <= arenaAddress() + arenaBytes() else { fail(0x12) }
  arenaUsed = end - arenaAddress()
  return unsafe UnsafeMutableRawPointer(bitPattern: UInt(start))!
}

// Invariant: `runProbe` reserves and initializes each of these before it
// starts another processor or a thread, and nothing frees them. The clock
// and the scheduler's value are never written again. A thread's record is
// the scheduler's, read here only under the scheduler lock; a processor's
// ready word is written once, by that processor.
var clocks: UnsafeMutablePointer<SystemClocks> {
  unsafe UnsafeMutablePointer<SystemClocks>(bitPattern: clocksAddress)!
}
var scheduler: KernelScheduler<ProbePlatform> {
  unsafe UnsafeMutablePointer<KernelScheduler<ProbePlatform>>(bitPattern: schedulerAddress)!
    .pointee
}
func readyAt(_ cpu: Int) -> UnsafeMutablePointer<UInt64> {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: readyAddress)! + cpu
}

// Invariant: `runProbe` reserves and initializes the complete target-meter
// composition before the scheduler exists, and nothing frees or moves either
// the composition value or the meter words it borrows.
func probeTargetMeterComposition() -> SchedulerTargetMeterComposition? {
  guard targetMeterCompositionAddress != 0 else { return nil }
  return unsafe UnsafeMutablePointer<SchedulerTargetMeterComposition>(
    bitPattern: targetMeterCompositionAddress)!.pointee
}

// Invariant: `runProbe` reserves and initializes one deep lane and one
// scheduler registration for every processor before the scheduler exists,
// and nothing frees or moves them. `cpu` is checked against that count.
func probeDeepLane(on cpu: Int) -> UnsafeMutablePointer<DeepTimerLane>? {
  guard cpu >= 0, cpu < cpuCount, deepLanesAddress != 0 else { return nil }
  return unsafe UnsafeMutablePointer<DeepTimerLane>(bitPattern: deepLanesAddress)! + cpu
}

// Invariant: as `probeDeepLane`; the keys were initialized beside the lanes.
func probeDeepSchedulerSource(on cpu: Int) -> DeepDeadlineKey? {
  guard cpu >= 0, cpu < cpuCount, deepSchedulerSourcesAddress != 0 else { return nil }
  return unsafe (UnsafeMutablePointer<DeepDeadlineKey>(bitPattern: deepSchedulerSourcesAddress)! + cpu).pointee
}

// Invariant: as `probeDeepSchedulerSource`; the exact queue-projection keys
// were initialized beside the execution keys.
func probeDeepSleepTimerSource(on cpu: Int) -> DeepDeadlineKey? {
  guard cpu >= 0, cpu < cpuCount, deepSleepTimerSourcesAddress != 0 else { return nil }
  return unsafe (UnsafeMutablePointer<DeepDeadlineKey>(bitPattern: deepSleepTimerSourcesAddress)! + cpu).pointee
}

/// Replace one processor's exact sleep-queue key after hotplug restoration.
// Invariant: as `probeSetDeepSchedulerSource`.
func probeSetDeepSleepTimerSource(on cpu: Int, _ source: DeepDeadlineKey) -> Bool {
  guard cpu >= 0, cpu < cpuCount, deepSleepTimerSourcesAddress != 0 else { return false }
  unsafe (UnsafeMutablePointer<DeepDeadlineKey>(bitPattern: deepSleepTimerSourcesAddress)! + cpu).pointee = source
  return true
}

/// Replace one processor's scheduler-source key after hotplug restoration.
/// Registration generations are withdrawal evidence: the probe keeps exactly
/// the key the lane last positively registered, never a side copy that could
/// publish through dead ownership.
// Invariant: as `probeDeepSchedulerSource`; restoration is serialized by the
// scheduler lock whose operation produced the replacement binding.
func probeSetDeepSchedulerSource(on cpu: Int, _ source: DeepDeadlineKey) -> Bool {
  guard cpu >= 0, cpu < cpuCount, deepSchedulerSourcesAddress != 0 else { return false }
  unsafe (UnsafeMutablePointer<DeepDeadlineKey>(bitPattern: deepSchedulerSourcesAddress)! + cpu).pointee = source
  return true
}

/// The probe architecture's counter/compare pair as deep-timer hardware.
/// The deep planner hands this adapter absolute counter values; the
/// architecture-owned compare operation beneath it keeps the architecture's
/// exact arming rule.
struct ProbeDeepHardware: DeepDeadlineTimerHardware {
  mutating func readCounter() -> UInt64 { platformCounterTicks() }
  mutating func programDeadline(_ counter: UInt64) -> Bool { platformProgramCompare(counter) }
  mutating func cancelDeadline() { platformDisarmCompare() }
}

/// The probe's pinned production remote-call composition. The composition
/// owns the queue/call validation and routine dispatch; the architecture
/// boundary only sends the remote-call interrupt and drains the current CPU.
typealias ProbeDeepRemoteCalls = KernelSchedulerDeepTimerRemoteCalls<ProbePlatform>

// Invariant: `runProbe` reserves and initializes one composition value whose
// queue and call storage covers every processor before any secondary
// processor starts, and nothing frees or moves any of the storage.
func probeDeepRemoteCalls() -> UnsafeMutablePointer<ProbeDeepRemoteCalls>? {
  guard deepRemoteCallsAddress != 0 else { return nil }
  return unsafe UnsafeMutablePointer<ProbeDeepRemoteCalls>(bitPattern: deepRemoteCallsAddress)!
}

/// Drain this processor's remote-call queue. Retiring the quiescence call is
/// the exact acknowledgement after which no stale deadline interrupt can race
/// the foreign center withdrawal. The drain runs on the exception stack
/// because the owner operation is one bounded hardware write and never
/// switches threads.
func remoteCallInterrupt() {
  let cpu = platformCurrentCPU()
  guard cpu >= 0, cpu < cpuCount, let remoteCalls = probeDeepRemoteCalls()
  else { fail(0xfc) }
  guard unsafe remoteCalls.pointee.interrupt(on: cpu) != 0 else { fail(0xfe) }
}

/// The rv64 harness multiplexes remote calls and rescheduling onto one
/// software interrupt. Drain only when the queue positively has work; a post
/// that arrives after this empty observation sees the queue empty and sends
/// its own interrupt, so no call is lost.
func remoteCallInterruptIfQueued() {
  let cpu = platformCurrentCPU()
  guard cpu >= 0, cpu < cpuCount, let remoteCalls = probeDeepRemoteCalls(),
    unsafe remoteCalls.pointee.hasPendingCalls(on: cpu) == true
  else { return }
  remoteCallInterrupt()
}

/// Ask an evacuated processor to disarm its own deep comparator and wait
/// for exact call retirement. `KernelRemoteCall`'s release retirement gives
/// the controller every write the owner made before the center withdrawal;
/// the bounded wait is exact hotplug evidence rather than a sleeps-until
/// heuristic. False means the outgoing processor did not become quiescent
/// and withdrawal must not proceed.
func probeQuiesceDeepComparator(on cpu: Int) -> Bool {
  guard cpu >= 0, cpu < cpuCount, let remoteCalls = probeDeepRemoteCalls()
  else { return false }
  // The architectures use one dedicated remote-call interrupt. Only the
  // poster the queue itself names as owing transport may send it, but that
  // poster retries a refused bounded send inside the same twenty-millisecond
  // hotplug budget rather than stranding the pinned call. A waiter behind
  // `.busy` still cannot duplicate the earlier poster's architectural
  // interrupt evidence.
  let outcome = unsafe remoteCalls.pointee.waitForQuiescence(
    on: cpu, interruptPolicy: .firstEmptyOnly, timeoutTicks: 20 * millisecond,
    now: { monotonic() },
    send: { target in
      unsafe remoteCalls.pointee.sendQuiescenceInterrupt(on: target)
    },
    spin: { platformSpinHint() })
  return outcome == .quiesced
}

// Invariant: `runProbe` reserves and initializes exactly one work interval
// and one member word before the scheduler exists, and nothing frees or moves
// them.
func probeWorkInterval() -> UnsafeMutablePointer<WorkInterval> {
  guard workIntervalAddress != 0 else { fail(0x8e) }
  return unsafe UnsafeMutablePointer<WorkInterval>(bitPattern: workIntervalAddress)!
}

// Invariant: `runProbe` reserves, validates and initializes the run book and
// model before composing the scheduler, and nothing frees or moves them.
func probeEnergyRunBook() -> SchedulerEnergyRunBook? {
  guard energyRunBookAddress != 0 else { return nil }
  return unsafe UnsafeMutablePointer<SchedulerEnergyRunBook>(bitPattern: energyRunBookAddress)!
    .pointee
}

// Invariant: as `probeEnergyRunBook`; the model's point and range tables are
// arena storage reserved beside it.
func probeEnergyModel() -> SchedulerCPUEnergyAccountingModel? {
  guard energyModelAddress != 0 else { return nil }
  return unsafe UnsafeMutablePointer<SchedulerCPUEnergyAccountingModel>(
    bitPattern: energyModelAddress)!.pointee
}

/// Record one accepted cluster frequency write as a pending exact boundary
/// of every CPU. The scheduler lock serializes the writer and every drain;
/// the fixed per-CPU order is therefore the hardware order. A full queue is
/// impossible in this bounded scenario and is refused as probe corruption
/// rather than silently losing an accounting epoch.
func probeRecordFrequencyBoundary(_ hz: UInt64) {
  for cpu in 0..<cpuCount {
    let tail = frequencyPendingTails[cpu]
    let next = (tail &+ 1) % UInt64(frequencyPendingSlotsPerCPU)
    guard next != frequencyPendingHeads[cpu] else { fail(0xe5) }
    frequencyPending[cpu * frequencyPendingSlotsPerCPU + Int(tail)] = hz
    frequencyPendingTails[cpu] = next
    frequencyBoundariesEnqueued &+= 1
  }
}

/// Take the oldest accepted-write boundary one CPU has not yet applied. Nil
/// means none is pending. The caller is that CPU under the scheduler lock.
func probeTakeFrequencyBoundary(on cpu: Int) -> UInt64? {
  guard cpu >= 0, cpu < cpuCount else { return nil }
  let head = frequencyPendingHeads[cpu]
  guard head != frequencyPendingTails[cpu] else { return nil }
  let hz = frequencyPending[cpu * frequencyPendingSlotsPerCPU + Int(head)]
  frequencyPendingHeads[cpu] = (head &+ 1) % UInt64(frequencyPendingSlotsPerCPU)
  frequencyBoundariesDrained &+= 1
  return hz
}

/// Drain the calling CPU's accepted-frequency queue by taking the scheduler
/// lock, then drain one energy account before releasing it. `enter` itself
/// applies every pending boundary of its owning CPU before any run-queue or
/// thread work can be reached. The controlled frequency scenario uses this
/// form because its accounted thread is confined to this one CPU and is never
/// running while the controller measures.
func probeDrainOwnFrequencyBoundaries(account slot: Int) -> SchedulerEnergyAccountDelta? {
  guard let energyRuns = probeEnergyRunBook() else { return nil }
  let mask = scheduler.enter()
  let energy = energyRuns.drainAccount(slot: slot)
  scheduler.leave(mask)
  return energy
}

/// Give every processor the scheduler-lock entry through which it drains its
/// own accepted-frequency queue, wait until none is pending, and drain one
/// energy account inside that same serialization. Holding the machine-wide
/// scheduler lock through the drain prevents another dispatch boundary from
/// interleaving after the empty-queue observation; the scenario using the
/// returned epoch separately confines the account so no new-rate run can
/// already have committed.
/// `notify` is used rather than the architecture's raw interrupt so the
/// probe's final sent/interrupt accounting remains exact. The wait is
/// bounded: a missing catch-up is failed frequency evidence, not a reason to
/// hang the probe.
func probeDrainFrequencyBoundaries(account slot: Int) -> SchedulerEnergyAccountDelta? {
  guard let energyRuns = probeEnergyRunBook() else { return nil }
  let notifyMask = scheduler.enter()
  let here = platformCurrentCPU()
  for cpu in 0..<cpuCount where cpu != here {
    scheduler.notify(cpu, from: here)
  }
  scheduler.leave(notifyMask)

  let end = monotonic() &+ 50 * millisecond
  while true {
    let mask = scheduler.enter()
    var pending: UInt64 = 0
    for cpu in 0..<cpuCount {
      if frequencyPendingHeads[cpu] != frequencyPendingTails[cpu] { pending &+= 1 }
    }
    if pending == 0 {
      let energy = energyRuns.drainAccount(slot: slot)
      scheduler.leave(mask)
      return energy
    }
    scheduler.leave(mask)
    guard monotonic() < end else { fail(0xec) }
    platformSpinHint()
  }
}

/// Exact arithmetic evidence of one committed energy epoch. The synthetic
/// machine's frequency table is complete, so every nanosecond committed in
/// the epoch must be modelled and its microjoule/femtojoule pair must equal
/// runtime times the one certified rate. `leastNS` is only a progress bound:
/// the exact equality, not a tolerance, is the energy evidence.
func probeCheckEnergyRate(
  _ energy: SchedulerEnergyAccountDelta, powerMicrowatts: UInt64, leastNS: UInt64,
  failure: UInt64
) {
  let femtojoules = energy.microjoules * 1_000_000_000 &+ energy.femtojoules
  guard energy.runtimeNs >= leastNS, energy.unmodelledNs == 0,
    femtojoules == energy.runtimeNs &* powerMicrowatts
  else { fail(failure) }
}

/// The process-account view of the donation scenario. Thread identity is
/// deliberately the charged subject, not the machine frame: while the
/// donation probe is installed the caller and receiver have separate live
/// accounts, so a server running on the caller's donated context must add
/// energy to the caller's account and none to its own.
struct ProbeEnergyBinding: SchedulerEnergyDispatchBinding {
  @_semantics("tarwin.context.any")
  mutating func monotonicNow() -> UInt64 {
    guard let time = unsafe clocks.pointee.read(counter: platformCounterTicks())
    else { fail(0xe6) }
    return time.monotonic
  }

  @_semantics("tarwin.context.any")
  mutating func energyAccount(thread: UInt64) -> SchedulerEnergyAccount? {
    if donationProbeEnabled != 0 {
      if thread == donationCallerThread { return energyCallerAccount }
      if thread == donationServerThread { return energyServerAccount }
    }
    if energyFrequencyProbeEnabled != 0, thread == energyFrequencyThread {
      return energyFrequencyAccount
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  mutating func frequencyHz(cpu: Int) -> UInt64 {
    guard cpu >= 0, cpu < cpuCount else { return 0 }
    return frequencyCurrentHz
  }
}

/// What `KernelScheduler` stands on in this probe: the architecture's
/// `platform…` functions and one record a thread.
enum ProbePlatform: KernelSchedulerPlatform {
  // Exact process-energy accounting sits inside the target meter for the
  // same reason as in the hosted composition: the meter's switch endpoint is
  // complete only once the incoming thread's accounting run has opened.
  typealias EnergyMachine = SchedulerEnergyAccountingMachine<ProbeMachine, ProbeEnergyBinding>
  typealias Machine = SchedulerTargetMachine<EnergyMachine, ProbeTargetClock>

  static func counterTicks() -> UInt64 { platformCounterTicks() }
  static func maskInterrupts() -> UInt64 { platformMaskInterrupts() }
  static func restoreInterrupts(_ state: UInt64) { platformRestoreInterrupts(state) }
  static func enableInterrupts() { platformEnableInterrupts() }
  static func currentCPU() -> Int { platformCurrentCPU() }
  static func setDeadline(_ monotonic: UInt64?) -> Bool { platformSetDeadline(monotonic) }

  /// Program the processor's architectural comparator through its deep
  /// deadline center. The scheduler publishes only its own coalesced source;
  /// the lane-owned timer queues and any other subsystem source keep their
  /// independent registrations in the same center. This is the composition
  /// production kernels use, rather than folding every wake into one source
  /// behind the scheduler's back.
  static func programWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult {
    guard let lane = probeDeepLane(on: cpu),
      let executionKey = probeDeepSchedulerSource(on: cpu),
      let sleepKey = probeDeepSleepTimerSource(on: cpu),
      let sources = KernelSchedulerDeepDeadlineSources(
        cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
        lane: lane.pointee)
    else { fault(.machineCompositionInvalid) }
    var hardware = ProbeDeepHardware()
    return unsafe programKernelSchedulerWakeSources(
      lane: &lane.pointee, sources: sources, schedulerWake: schedulerWake,
      clock: clocks.pointee, hardware: &hardware)
  }

  /// Publish the scheduler source inside a split comparator interrupt. The
  /// interrupt's finish operation owns the one architectural comparator
  /// program, so this path computes the same idle evidence from center state
  /// without touching hardware.
  static func publishWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult {
    guard let lane = probeDeepLane(on: cpu),
      let executionKey = probeDeepSchedulerSource(on: cpu),
      let sleepKey = probeDeepSleepTimerSource(on: cpu),
      let sources = KernelSchedulerDeepDeadlineSources(
        cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
        lane: lane.pointee)
    else { fault(.machineCompositionInvalid) }
    var hardware = ProbeDeepHardware()
    return unsafe publishKernelSchedulerWakeSourcesResult(
      lane: &lane.pointee, sources: sources, schedulerWake: schedulerWake,
      clock: clocks.pointee, counter: hardware.readCounter()) ?? .refused
  }

  /// Validate the exact queue/registration ownership pair before any sleep
  /// timer mutation. The sleep projection uses the generic system-clock
  /// equality rule; the separately routed execution projection keeps the
  /// scheduler-specific high-bit token relation.
  static func sleepTimerQueueMutationOwned(
    on cpu: Int, queue: borrowing OneShotTimers
  ) -> Bool {
    guard let lane = probeDeepLane(on: cpu),
      let executionKey = probeDeepSchedulerSource(on: cpu),
      let sleepKey = probeDeepSleepTimerSource(on: cpu),
      let sources = KernelSchedulerDeepDeadlineSources(
        cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
        lane: lane.pointee)
    else { return false }
    return sources.ownsSleepQueue(queue, in: lane.pointee)
  }

  /// Arm through the probe lane's exact system-clock mutation boundary.
  static func armSleepTimerAndRepair(
    on cpu: Int, queue: inout OneShotTimers,
    deadline: UInt64, tolerance: TimerTolerance, slack: UInt64?, cookie: UInt64,
    clock: SystemClocks, counter: UInt64
  ) -> TimerKey? {
    guard let lane = probeDeepLane(on: cpu),
      let key = probeDeepSleepTimerSource(on: cpu),
      let binding = kernelSchedulerSleepTimerDeadlineBinding(
        cpu: cpu, key: key, lane: lane.pointee),
      platformCurrentCPU() == cpu,
      queue.queueIdentity == binding.queueIdentity,
      queue.timerDomain == .monotonic
    else { return nil }
    var hardware = ProbeDeepHardware()
    let armed = binding.armAndReplan(
      queue: &queue, into: &lane.pointee,
      deadline: deadline, clock: clock, counter: counter, hardware: &hardware,
      tolerance: tolerance, slack: slack, cookie: cookie)
    return armed.mutation
  }

  /// Cancel through the probe lane, using exact remote evidence when the
  /// queue owner is another processor.
  static func cancelSleepTimerAndRemoteNeed(
    on cpu: Int, queue: inout OneShotTimers, _ key: TimerKey,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>? {
    guard let lane = probeDeepLane(on: cpu),
      let source = probeDeepSleepTimerSource(on: cpu),
      let binding = kernelSchedulerSleepTimerDeadlineBinding(
        cpu: cpu, key: source, lane: lane.pointee),
      queue.queueIdentity == binding.queueIdentity,
      queue.timerDomain == .monotonic
    else { return nil }
    if platformCurrentCPU() == cpu {
      var hardware = ProbeDeepHardware()
      let cancelled = binding.cancelAndReplan(
        queue: &queue, into: &lane.pointee, key,
        clock: clock, counter: counter, hardware: &hardware)
      return DeepTimerRemoteResult(mutation: cancelled.mutation, need: nil)
    }
    return binding.cancelAndRemoteNeed(
      queue: &queue, into: &lane.pointee, key, clock: clock, counter: counter)
  }

  /// Drain exact expirations and republish the probe lane projection without
  /// writing the comparator reserved for the finish pass.
  static func drainSleepTimerExpirationsAndPublish(
    on cpu: Int, queue: inout OneShotTimers,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int? {
    guard let lane = probeDeepLane(on: cpu),
      let key = probeDeepSleepTimerSource(on: cpu),
      let binding = kernelSchedulerSleepTimerDeadlineBinding(
        cpu: cpu, key: key, lane: lane.pointee),
      platformCurrentCPU() == cpu,
      queue.queueIdentity == binding.queueIdentity,
      queue.timerDomain == .monotonic
    else { return nil }
    return unsafe binding.takeExpirationBatchAndPublish(
      queue: &queue, into: &lane.pointee,
      clock: clock, counter: counter, output: output)
  }

  /// Migrate exact sleep-timer ownership through the typed system-clock
  /// adapter. Both exact queue projections are republished before the probe
  /// sends the destination owner the scheduler interrupt that makes it consume
  /// any earlier comparator evidence.
  static func migrateSleepTimerQueueBatch(
    from sourceCPU: Int, to destinationCPU: Int,
    sourceQueue: inout OneShotTimers, destinationQueue: inout OneShotTimers,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepSystemClockMigrationRemote {
    guard let sourceLane = probeDeepLane(on: sourceCPU),
      let destinationLane = probeDeepLane(on: destinationCPU)
    else {
      return DeepSystemClockMigrationRemote(
        batch: DeepTimerMigrationBatch(
          moved: 0, remaining: sourceQueue.count, refused: true),
        sourceNeed: nil, destinationNeed: nil)
    }
    guard let sourceKey = probeDeepSleepTimerSource(on: sourceCPU),
      let destinationKey = probeDeepSleepTimerSource(on: destinationCPU),
      let sourceIdentity = kernelSchedulerSleepQueueIdentity(on: sourceCPU),
      let destinationIdentity = kernelSchedulerSleepQueueIdentity(on: destinationCPU),
      let plan = DeepSystemClockMigrationPlan(
        domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
        sourceQueueIdentity: sourceIdentity, destinationQueueIdentity: destinationIdentity)
    else {
      if destinationCPU == platformCurrentCPU() {
        var hardware = ProbeDeepHardware()
        _ = unsafe destinationLane.pointee.replanComparator(clock: clock, hardware: &hardware)
      }
      return DeepSystemClockMigrationRemote(
        batch: DeepTimerMigrationBatch(
          moved: 0, remaining: sourceQueue.count, refused: true),
        sourceNeed: nil, destinationNeed: nil)
    }
    let remote = unsafe plan.migrateAndRemoteNeed(
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      sourceLane: &sourceLane.pointee, destinationLane: &destinationLane.pointee,
      clock: clock, counter: counter, output: output)
    if destinationCPU == platformCurrentCPU() {
      var hardware = ProbeDeepHardware()
      _ = unsafe destinationLane.pointee.replanComparator(clock: clock, hardware: &hardware)
    }
    return remote
  }

  /// Withdraw an evacuated processor's scheduler registration on the lane
  /// owner. The scheduler lock already masks interrupts and serializes every
  /// scheduler-source publication in this probe, so the deep operation owns
  /// the one comparator repair it performs.
  static func withdrawEvacuatedDeepTimerSchedulerOnOwner(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation, clock: SystemClocks
  ) -> DeepTimerReplanResult<Bool>? {
    guard let lane = probeDeepLane(on: cpu),
      let executionKey = probeDeepSchedulerSource(on: cpu),
      let sleepKey = probeDeepSleepTimerSource(on: cpu),
      let sources = KernelSchedulerDeepDeadlineSources(
        cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
        lane: lane.pointee)
    else { return nil }
    var hardware = ProbeDeepHardware()
    return unsafe withdrawEvacuatedKernelSchedulerDeadlineSourcesAndReplan(
      lane: &lane.pointee, sources: sources, evacuation: evacuation,
      clock: clock, hardware: &hardware)
  }

  /// Foreign-CPU scheduler-source withdrawal. The probe cannot write the
  /// outgoing processor's comparator from the hotplug controller, so exact
  /// center evidence is the operation's answer; restoration below is what
  /// discards comparator belief before the lane is used again.
  static func withdrawEvacuatedDeepTimerSchedulerFromRemote(
    _ cpu: Int, evacuation: KernelSchedulerEvacuation,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool>? {
    guard let lane = probeDeepLane(on: cpu),
      let executionKey = probeDeepSchedulerSource(on: cpu),
      let sleepKey = probeDeepSleepTimerSource(on: cpu),
      let sources = KernelSchedulerDeepDeadlineSources(
        cpu: cpu, executionKey: executionKey, sleepTimerKey: sleepKey,
        lane: lane.pointee)
    else { return nil }
    return unsafe withdrawEvacuatedKernelSchedulerDeadlineSourcesAndRemoteNeed(
      lane: &lane.pointee, sources: sources, evacuation: evacuation,
      clock: clock, counter: counter)
  }

  /// Restore the processor's scheduler registration after its offline
  /// transition. The architectural compare may not have survived the power
  /// transition; restoration therefore always discards comparator belief,
  /// and the replacement generation becomes the only key later scheduler
  /// publications may use.
  static func restoreDeepTimerScheduler(on cpu: Int) -> KernelSchedulerDeepDeadlineBinding? {
    guard let lane = probeDeepLane(on: cpu) else { return nil }
    guard let restored = unsafe restoreKernelSchedulerDeadlineSourcesAfterHardwareLoss(
      lane: &lane.pointee, cpu: cpu)
    else { return nil }
    guard probeSetDeepSchedulerSource(on: cpu, restored.execution.key),
      probeSetDeepSleepTimerSource(on: cpu, restored.sleepTimer.key)
    else {
      fault(.machineCompositionInvalid)
    }
    return restored.execution
  }

  static func sendRemoteCall(to cpu: Int) -> Bool { platformSendRemoteCall(to: cpu) }

  /// Owner-local comparator quiescence for the production remote-call
  /// composition. The architecture routes this only to `cpu`, and checking
  /// that fact here keeps a misrouted interrupt from disarming the wrong
  /// processor while looking like positive hotplug evidence.
  static func quiesceDeepTimerComparatorOnOwner(_ cpu: Int) {
    guard cpu == platformCurrentCPU(), let lane = probeDeepLane(on: cpu)
    else { fault(.machineCompositionInvalid) }
    var hardware = ProbeDeepHardware()
    _ = unsafe lane.pointee.disarmComparator(hardware: &hardware)
  }

  static func sendReschedule(to cpu: Int) -> Bool { platformSendReschedule(to: cpu) }
  static func spinHint() { platformSpinHint() }
  static func waitForInterrupt() { platformWaitForInterrupt() }

  /// Let the architecture arm whatever wake evidence must move before the
  /// scheduler decides that no work remains. Architectures without such a
  /// mechanism leave this hook empty.
  static func prepareIdleWait(on cpu: Int) { platformPrepareIdleWait(on: cpu) }

  /// Publish architecture-private work evidence before the reschedule
  /// interrupt, exactly as `KernelScheduler.notify` orders the two. HLT, WFI
  /// and the other interrupt-only waits need no publication.
  static func publishThreadWork(to cpu: Int) { platformPublishThreadWork(to: cpu) }

  static func idleStates(on cpu: Int) -> UnsafeBufferPointer<IdleState> {
    guard cpu >= 0, cpu < cpuCount else { return unsafe UnsafeBufferPointer(start: nil, count: 0) }
    return platformIdleStates(on: cpu)
  }

  static var idleLatencyPolicy: IdleLatencyPolicy {
    IdleLatencyPolicy(
      background: 100 * millisecond, utility: 50 * millisecond,
      normal: idleNormalTolerance, initiated: 5 * millisecond,
      interactive: idleInteractiveTolerance, deadline: 500_000)
  }

  /// Record the governor's exact decision, then use the architecture's
  /// wait. x64 enters the state it can compose from MONITOR/MWAIT; the
  /// interrupt-only architectures keep their architectural wait. What is
  /// under test here is which state the scheduler chose and why.
  static func waitForInterrupt(plan: IdleGovernorPlan) {
    let cpu = platformCurrentCPU()
    if cpu >= 0, cpu < cpuCount {
      idlePlans[cpu] &+= 1
      if let state = plan.state {
        idleLastState[cpu] = UInt64(state)
      } else {
        idleLastState[cpu] = .max
      }
      idleLastPredictionNS[cpu] = plan.predictedIdleNS
      idleLastToleranceNS[cpu] = plan.wakeLatencyToleranceNS
    }
    platformEnterIdle(plan: plan)
  }

  /// The scheduler switches registers only to the thread its run queue's
  /// machine boundary was last told to restore.
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {
    guard scheduler.withRunQueue(cpu, { $0.machine.machine.machine.live == to }) == true else { fail(0x1c) }
    platformSwitch(from: from, to: to, on: cpu)
  }

  /// The per-processor meter the target machine writes, as section 12.11's
  /// readout asks for it. The handle is a copy of the one the machine has:
  /// both name the same pinned words.
  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return probeTargetMeterComposition()?.meter(on: cpu)
  }

  // Invariant: `runProbe` reserves and initializes `recordLimit` records at
  // `recordsAddress` before the scheduler exists, and nothing frees or moves
  // them; the thread is checked against that count.
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread != 0, thread < recordLimit else { return nil }
    return unsafe UnsafeMutablePointer<KernelSchedulerThread>(bitPattern: recordsAddress)!
      + Int(thread)
  }

  /// Placement facts a kernel thread object would supply. Besides the
  /// isolated-core job bit, the preemption scenario's two threads carry a
  /// hard synthetic ISA requirement while it is installed; wake placement,
  /// idle pull, balancing and evacuation all read the same fact.
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: corePlacementJob(thread), requiredFeatures: preemptionRequiredFeatures(for: thread),
      demand: 0, jobUsedPpb: 0, jobLimitPpb: jobLimitPpb, entitled: true)
  }

  /// The synthetic operating points of the probe's one cluster, once the
  /// controller has installed them: half a gigahertz at a quarter of the
  /// cluster's capacity, one at half and two at all of it. Nil before then,
  /// so the passes of the earlier scenarios have nothing to govern.
  // Invariant: `runProbe` reserves and initializes exactly three points at
  // `frequencyPointsAddress` before the scheduler exists, and nothing frees
  // or moves them.
  static func frequencyDomain(cluster: UInt32) -> KernelFrequencyDomain? {
    guard frequencyDomainEnabled != 0, cluster == 0, frequencyPointsAddress != 0 else {
      return nil
    }
    guard
      let boost = FrequencyBoostPolicy(
        background: 0, utility: 40_000_000, normal: 100_000_000, initiated: 200_000_000,
        interactive: 400_000_000, deadline: 800_000_000)
    else { fail(0x63) }
    let points = unsafe UnsafeMutablePointer<FrequencyPoint>(bitPattern: frequencyPointsAddress)!
    return unsafe KernelFrequencyDomain(
      points: UnsafeBufferPointer(start: points, count: 3), boost: boost)
  }

  /// The ceiling the scenario last installed; zero means none.
  static func thermalCeilingHz(cluster: UInt32) -> UInt64 {
    frequencyCeilingHz == 0 ? .max : frequencyCeilingHz
  }

  /// Drain this CPU's exact accepted frequency writes in hardware order.
  /// The requester cannot charge another CPU's run-book slot, so the shared
  /// request is first published as one pending boundary per CPU and each CPU
  /// applies its own queue inside its next serialized scheduler entry.
  static func applyPendingFrequency(on cpu: Int, report: (UInt64) -> Void) {
    while let hz = probeTakeFrequencyBoundary(on: cpu) { report(hz) }
  }

  /// The probe's one interval object as the work-interval frequency input
  /// of its one cluster. This hook runs under the scheduler lock from the
  /// frequency pass itself, so it reads residency through the coordinator
  /// rather than taking the lock again.
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 {
    guard cluster == 0, workIntervalAddress != 0 else { return 0 }
    let demand = scheduler.withCoordinator { coordinator, _ in
      unsafe coordinator.workIntervalFrequencyDemand(
        cluster: cluster, interval: probeWorkInterval().pointee, now: now) ?? 0
    }
    frequencyWorkIntervalPpb = UInt64(demand)
    return demand
  }

  /// The synthetic frequency hardware: it accepts every request at once and
  /// remembers what it was asked for, except once when the scenario arms a
  /// refusal.
  static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    guard cluster == 0 else { return nil }
    if frequencyRefuseNext != 0 {
      frequencyRefuseNext = 0
      frequencyRefusals &+= 1
      return nil
    }
    frequencyRequests &+= 1
    frequencyLastHz = hz
    frequencyCurrentHz = hz
    probeRecordFrequencyBoundary(hz)
    return now
  }

  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fail(0x60 &+ UInt64(fault.rawValue))
  }
}

func monotonic() -> UInt64 { scheduler.monotonic() }

// MARK: Interrupts

/// The timer interrupt, on the per-CPU exception stack. Threads may not be
/// switched there: the architecture's entry silences the timer, calls this
/// and asks for thread work.
func timerInterrupt() {
  // The architecture's entry already consumed the one-shot compare. Tell
  // the lane before the scheduler replans it, or the center could believe
  // the fired program is still armed and skip a required rewrite.
  let cpu = platformCurrentCPU()
  if let lane = probeDeepLane(on: cpu) { unsafe lane.pointee.noteComparatorFired() }
  scheduler.timerInterrupt()
}

/// The reschedule interrupt, on the per-CPU exception stack; the
/// architecture's entry asks for thread work.
func rescheduleInterrupt() { scheduler.rescheduleInterrupt() }

/// Runs on the interrupted thread's kernel stack with interrupts masked. The
/// probe checks that it is that stack, the stack of the thread the scheduler
/// has on this processor, before the scheduler does its work on it.
func threadWork() {
  let cpu = platformCurrentCPU()
  guard let counts = scheduler.processorCounts(cpu) else { fail(0x23) }
  let current = counts.onProcessor
  let top = current == 0 ? idleStackTop(UInt64(cpu)) : threadStackTop(current)
  let bytes = current == 0 ? idleStackBytes : stackBytes
  let sp = stackPointer()
  guard sp < top, sp >= top - bytes else { fail(0x22) }
  scheduler.interruptThreadWork()
}

// MARK: What a thread may ask for

/// Sleep until `deadline` on the Monotonic clock.
func sleep(until deadline: UInt64, _ tolerance: TimerTolerance) {
  guard scheduler.sleep(until: deadline, tolerance: tolerance) != .refused else { fail(0x28) }
}

/// Sleep until another thread wakes this one.
func park() {
  guard scheduler.park() else { fail(0x29) }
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
      sleep(until: release, .strict)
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
    case Mode.nap:
      // No period is ten seconds, past the end of the probe: only a wake-up
      // ends that sleep. A nonzero period is the evacuation scenario's exact
      // deadline distance, with the absolute deadline published before the
      // thread gives its processor up.
      let period = word(thread, Field.period).pointee
      let distance = period == 0 ? 10_000 * millisecond : period
      let deadline = monotonic() &+ distance
      word(thread, Field.work).pointee = deadline
      let end = scheduler.sleep(until: deadline, tolerance: .strict)
      word(thread, Field.finished).pointee = end == .woken ? 1 : 2
      park()
    case Mode.donationServer:
      let waited = scheduler.direct { queue in
        donationReceiver = queue.waitForService(donationService, now: 0)
        word(thread, Field.work).pointee = UInt64(queue.cpu)
      }
      guard donationReceiver != nil, waited?.1 == .resumed else { fail(0xb0) }

      // Control returns here only because a call lent this server its
      // caller's scheduling context. The machine thread is the server; the
      // scheduled and charged context is the caller's interactive one.
      let cpu = Int(word(thread, Field.work).pointee)
      let servingMask = scheduler.enter()
      let serving = scheduler.withRunQueue(cpu) { queue in
        (queue.running, queue.runningEffectiveClass(now: monotonic()) ?? UInt8.max)
      } ?? (0, UInt8.max)
      scheduler.leave(servingMask)
      word(thread, Field.jitterMax).pointee = serving.0
      word(thread, Field.latencyMax).pointee = UInt64(serving.1)
      guard serving.0 == thread, serving.1 == SchedClass.interactive else { fail(0xb1) }
      busy(for: 5 * millisecond)

      let replied = scheduler.direct { queue -> Bool in
        guard let loan = donationLoan else { return false }
        return queue.reply(loan, now: 0) { true }
      }
      guard replied?.0 == true, replied?.1 == .resumed else { fail(0xb2) }

      // Once the reply has returned the loan, the server's own Background
      // context is what runs it again.
      let ownMask = scheduler.enter()
      let own = scheduler.withRunQueue(cpu) { queue in
        (queue.running, queue.runningEffectiveClass(now: monotonic()) ?? UInt8.max)
      } ?? (0, UInt8.max)
      scheduler.leave(ownMask)
      word(thread, Field.latencySum).pointee = UInt64(own.1)
      guard own.0 == thread, own.1 == SchedClass.background else { fail(0xb3) }
      word(thread, Field.finished).pointee = 1
      park()
    default:
      fail(0x2b)
    }
  }
}


// MARK: What the controller does

/// The processor whose run queue holds a thread. The scheduler's record and
/// its migration events agree on it.
func resident(_ thread: UInt64) -> Int {
  guard let record = unsafe ProbePlatform.record(of: thread), thread < threadLimit else {
    fail(0x24)
  }
  let mask = scheduler.enter()
  let recorded = unsafe record.pointee.resident
  let seen = word(thread, Field.resident).pointee
  scheduler.leave(mask)
  guard seen == UInt64(recorded) else { fail(0x25) }
  return recorded
}

/// Give a thread the scheduler has just created, and so still has asleep on
/// processor `cpu`, its first context, and wake it.
func launch(_ thread: UInt64, on cpu: Int) {
  word(thread, Field.resident).pointee = UInt64(cpu)
  guard platformPrepare(thread) else { fail(0x30) }
  guard scheduler.wake(thread) else { fail(0x26) }
}

func start(_ thread: UInt64, qos: UInt8, mode: UInt64) {
  word(thread, Field.mode).pointee = mode
  guard scheduler.create(thread: thread, qos: qos), let cpu = scheduler.resident(of: thread)
  else { fail(0x31) }
  launch(thread, on: cpu)
}

func startDeadline(_ thread: UInt64, budget: UInt64, period: UInt64, mode: UInt64) {
  word(thread, Field.mode).pointee = mode
  guard
    case .admitted(let cpu) = scheduler.createDeadline(
      thread: thread, budget: budget, period: period, deadline: period)
  else { fail(0x32) }
  launch(thread, on: cpu)
}

/// Reset the probe-private record of a removed thread before its number is
/// reused. Scheduler state is reset by creation; these words are not, and
/// wake/migration counters are exact evidence in later scenarios.
func clearWords(_ thread: UInt64) {
  var field = 0
  while field < 16 {
    word(thread, field).pointee = 0
    field &+= 1
  }
}

/// Take a runnable thread off the run queue where it stands, and wait until
/// its processor has let go of it.
func stop(_ thread: UInt64) {
  guard scheduler.block(thread) else { fail(0x33) }
}

func resume(_ thread: UInt64) {
  guard scheduler.wake(thread) else { fail(0x34) }
}

func service(_ thread: UInt64) -> UInt64 {
  guard let service = scheduler.serviceTime(thread) else { fail(0x35) }
  return service
}

/// Take a processor out of placement, or put it back.
func setOnline(_ cpu: Int, _ online: Bool) {
  guard scheduler.setOnline(cpu, online) else { fail(0x36) }
}

/// One round of periodic balancing in the cluster. True when a thread moved.
func balance() -> Bool { scheduler.balance(cluster: 0) }

func rest(_ duration: UInt64) { sleep(until: monotonic() &+ duration, .strict) }

func timerInterrupts() -> UInt64 {
  var total: UInt64 = 0
  for cpu in 0..<cpuCount { total &+= scheduler.processorCounts(cpu)?.timerInterrupts ?? 0 }
  return total
}

/// Reserved time the cluster's ledger holds.
func reservedPpb() -> UInt64 {
  let mask = scheduler.enter()
  let held = scheduler.withCoordinator { _, ledger in ledger.usedPpb(of: 0) }
  scheduler.leave(mask)
  guard let held else { fail(0x37) }
  return held
}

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

/// Percent of the elapsed window each confined-pair worker was charged
/// while the controller slept, first then second. The pair shares one
/// processor, so the exact split of their sum is the EEVDF weight evidence
/// the live-mutation scenario reads; the controller's own wake-up is not
/// charged to either worker.
func pairShares(_ window: UInt64) -> (UInt64, UInt64) {
  let firstBefore = service(preemptionFirstThread)
  let secondBefore = service(preemptionSecondThread)
  let began = monotonic()
  rest(window)
  let elapsed = monotonic() &- began
  let first = (service(preemptionFirstThread) &- firstBefore) * 100 / elapsed
  let second = (service(preemptionSecondThread) &- secondBefore) * 100 / elapsed
  return (first, second)
}

func pulls() -> UInt64 {
  var total: UInt64 = 0
  for cpu in 0..<cpuCount { total &+= scheduler.processorCounts(cpu)?.pulls ?? 0 }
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

  // Lazy extended-vector state across migration (section 12.10 rule 3).
  // The first use is admitted on the controller's first processor. Leaving
  // only the next processor in placement and sleeping makes the wake migrate
  // the controller there; the repeated trap answer must then be
  // `.alreadyEnabled`, not another first use, and that processor's machine
  // must restore the one SVE mask bit.
  let vectorHome = platformCurrentCPU()
  let vectorTarget = (vectorHome + 1) % cpuCount
  guard scheduler.extendedVectorFirstUse(.sve, thread: 1) == .enabled else { fail(0x70) }
  for cpu in 0..<cpuCount { setOnline(cpu, cpu == vectorTarget) }
  rest(5 * millisecond)
  for cpu in 0..<cpuCount { setOnline(cpu, true) }
  guard resident(1) == vectorTarget else { fail(0x71) }
  guard scheduler.extendedVectorFirstUse(.sve, thread: 1) == .alreadyEnabled else { fail(0x72) }
  guard scheduler.extendedVectorFirstUse(.sve, thread: 2) == .notRunning else { fail(0x73) }

  // Every processor reached its idle loop before the controller existed.
  do {
    var cpu = 1
    while cpu < cpuCount {
      guard unsafe readyAt(cpu).pointee != 0 else { fail(0x40) }
      cpu &+= 1
    }
    note("processors", UInt64(cpuCount))
  }

  // Idle-state selection (section 12.7 rule 2): an empty processor has no
  // wake-latency constraint and no programmed wake, so it takes the deep
  // state. A sleeping Normal resident rules the deep state's twenty
  // milliseconds of entry plus exit latency out but keeps the medium one's
  // two; a sleeping UserInteractive resident rules even that out. The
  // sleeper's own far deadline is also the prediction evidence: it is
  // finite and far beyond the deep state's target residency, so the class
  // tolerance alone distinguishes the choices.
  do {
    rest(5 * millisecond)
    let home = platformCurrentCPU()
    var empty = -1
    for cpu in 0..<cpuCount where cpu != home {
      guard idlePlans[cpu] != 0, idleLastState[cpu] == idleDeepState,
        idleLastPredictionNS[cpu] == .max, idleLastToleranceNS[cpu] == .max
      else { fail(0x80) }
      if empty < 0 { empty = cpu }
    }
    guard empty >= 0 else { fail(0x81) }
    note("idle.empty.state", idleDeepState)
    note("idle.empty.predicted.ns", .max)

    // Placement is made exact rather than incidental: while the wake is
    // placed only the next processor is online, then every processor is
    // restored before the controller itself sleeps.
    let normalCPU = (home + 1) % cpuCount
    for cpu in 0..<cpuCount { setOnline(cpu, cpu == normalCPU) }
    start(2, qos: SchedClass.normal, mode: Mode.nap)
    for cpu in 0..<cpuCount { setOnline(cpu, true) }
    guard resident(2) == normalCPU else { fail(0x87) }
    rest(5 * millisecond)
    guard scheduler.processorCounts(normalCPU)?.onProcessor == 0,
      idleLastState[normalCPU] == idleMediumState,
      idleLastToleranceNS[normalCPU] == idleNormalTolerance,
      idleLastPredictionNS[normalCPU] != .max,
      idleLastPredictionNS[normalCPU] <= 10_000 * millisecond
    else { fail(0x82) }
    note("idle.normal.state", idleMediumState)
    note("idle.normal.predicted.ns", idleLastPredictionNS[normalCPU])
    guard case .removed = scheduler.remove(2) else { fail(0x83) }

    let interactiveCPU = (home + 2) % cpuCount
    for cpu in 0..<cpuCount { setOnline(cpu, cpu == interactiveCPU) }
    start(3, qos: SchedClass.interactive, mode: Mode.nap)
    for cpu in 0..<cpuCount { setOnline(cpu, true) }
    guard resident(3) == interactiveCPU else { fail(0x88) }
    rest(5 * millisecond)
    guard scheduler.processorCounts(interactiveCPU)?.onProcessor == 0,
      idleLastState[interactiveCPU] == idleShallowState,
      idleLastToleranceNS[interactiveCPU] == idleInteractiveTolerance,
      idleLastPredictionNS[interactiveCPU] != .max,
      idleLastPredictionNS[interactiveCPU] <= 10_000 * millisecond
    else { fail(0x84) }
    // The remaining processor never held the controller or either sleeper;
    // it is still taking the deep state while the interactive resident
    // holds its own processor to the shallow one.
    let untouched = (home + 3) % cpuCount
    guard idleLastState[untouched] == idleDeepState else { fail(0x85) }
    note("idle.interactive.state", idleShallowState)
    note("idle.interactive.predicted.ns", idleLastPredictionNS[interactiveCPU])
    note("idle.plans", idlePlans[interactiveCPU])
    guard case .removed = scheduler.remove(3) else { fail(0x86) }
  }

  // Same-processor preemption (sections 12.2, 12.6 rule 3 and 12.8): the
  // two spinning workers require the synthetic feature only
  // `preemptionProbeCPU` publishes. With the rest of the machine idle, any
  // incorrect pull or migration would take the waiting worker away; instead
  // both must remain there, each must receive a substantial minority of the
  // window, and the event stream must contain direct switches from one to
  // the other with the outgoing worker still runnable. Because Mode.spin
  // never yields or blocks, those switches can only be preemption.
  do {
    let target = Int(preemptionProbeCPU)
    let targetBit = UInt64(1) << UInt64(target)
    preemptionPairSwitches = 0
    preemptionPairEnabled = 1
    start(preemptionFirstThread, qos: SchedClass.normal, mode: Mode.spin)
    start(preemptionSecondThread, qos: SchedClass.normal, mode: Mode.spin)
    guard resident(preemptionFirstThread) == target,
      resident(preemptionSecondThread) == target,
      let countsBefore = scheduler.processorCounts(target)
    else { fail(0xa2) }

    let switchesBefore = preemptionPairSwitches
    let firstServiceBefore = service(preemptionFirstThread)
    let secondServiceBefore = service(preemptionSecondThread)
    let began = monotonic()
    rest(120 * millisecond)
    let elapsed = monotonic() &- began
    let firstService = service(preemptionFirstThread) &- firstServiceBefore
    let secondService = service(preemptionSecondThread) &- secondServiceBefore
    let firstShare = firstService * 100 / elapsed
    let secondShare = secondService * 100 / elapsed
    guard firstShare >= 35, secondShare >= 35 else { fail(0xa4) }
    guard resident(preemptionFirstThread) == target,
      resident(preemptionSecondThread) == target,
      word(preemptionFirstThread, Field.ranOn).pointee == targetBit,
      word(preemptionSecondThread, Field.ranOn).pointee == targetBit
    else { fail(0xa3) }
    let pairSwitches = preemptionPairSwitches &- switchesBefore
    guard let countsAfter = scheduler.processorCounts(target) else { fail(0xa5) }
    let timerInterrupts = countsAfter.timerInterrupts &- countsBefore.timerInterrupts
    guard pairSwitches >= 4, timerInterrupts >= 2 else { fail(0xe4) }
    let leastShare = min(firstShare, secondShare)
    note("preemption.same-cpu.switches", pairSwitches)
    note("preemption.same-cpu.timer-interrupts", timerInterrupts)
    note("preemption.same-cpu.share.least.percent", leastShare)

    // Hand both workers a completed periodic shape. Their next quantum end
    // parks them cooperatively, after which removal cannot wait behind the
    // controller even if it is itself resident on the confined processor.
    word(preemptionFirstThread, Field.releasesLeft).pointee = 0
    word(preemptionFirstThread, Field.mode).pointee = Mode.periodic
    word(preemptionSecondThread, Field.releasesLeft).pointee = 0
    word(preemptionSecondThread, Field.mode).pointee = Mode.periodic
    var waited: UInt64 = 0
    while word(preemptionFirstThread, Field.finished).pointee == 0 ||
      word(preemptionSecondThread, Field.finished).pointee == 0
    {
      guard waited < 20 else { fail(0xa6) }
      rest(millisecond)
      waited &+= 1
    }
    preemptionPairEnabled = 0
    guard case .removed = scheduler.remove(preemptionFirstThread) else { fail(0xa7) }
    guard case .removed = scheduler.remove(preemptionSecondThread) else { fail(0xa8) }
    clearWords(preemptionFirstThread)
    clearWords(preemptionSecondThread)
  }

  // Live priority-and-slice mutation (section 12.2): the same confined
  // pair, recreated rather than reweighted by removal, proves that
  // `setPriorityAndSlice` redistributes weighted sharing on real contended
  // preemption while both threads stay live on their processor. At the
  // equal default weights the split is even; raising the first worker to
  // the highest relative priority moves the split toward it, lowering it
  // below the second worker's weight inverts the split, and restoring the
  // default returns the even distribution. A mutation whose priority or
  // slice is outside the section's ranges is refused atomically: the
  // distribution measured afterward is still the one the last accepted
  // mutation installed, so the refused call rewrote no service state. A
  // slice-only mutation is accepted, and the even split at the longest
  // slice is the evidence that the slice request does not distort the
  // weighting. Every mutation crosses processors: the controller issues it
  // while the pair spins on the confined processor.
  do {
    let target = Int(preemptionProbeCPU)
    preemptionPairEnabled = 1
    start(preemptionFirstThread, qos: SchedClass.normal, mode: Mode.spin)
    start(preemptionSecondThread, qos: SchedClass.normal, mode: Mode.spin)
    guard resident(preemptionFirstThread) == target,
      resident(preemptionSecondThread) == target
    else { fail(0x13) }

    let baseline = pairShares(120 * millisecond)
    guard baseline.0 >= 35, baseline.1 >= 35 else { fail(0x14) }
    note("mutation.baseline.first.percent", baseline.0)
    note("mutation.baseline.second.percent", baseline.1)

    // Weight 32 against 17: the raised worker must take the larger share
    // without starving the other.
    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: 15, slice: 3_000_000)
    else { fail(0x15) }
    let raised = pairShares(120 * millisecond)
    guard raised.0 >= 55, raised.1 >= 20, raised.0 > raised.1 &+ 15 else { fail(0x16) }
    note("mutation.raised.first.percent", raised.0)
    note("mutation.raised.second.percent", raised.1)

    // Weight 9 against 17: the same thread, lowered live, must now take
    // the smaller share.
    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: -8, slice: 3_000_000)
    else { fail(0x17) }
    let lowered = pairShares(120 * millisecond)
    guard lowered.1 >= 55, lowered.0 >= 20, lowered.1 > lowered.0 &+ 15 else { fail(0x18) }
    note("mutation.lowered.first.percent", lowered.0)
    note("mutation.lowered.second.percent", lowered.1)

    // Out-of-range parameters are refused atomically. Priority 16 and the
    // twenty-five-millisecond slice are both outside section 12.2's
    // ranges; the split afterward is still the lowered one, so neither
    // refusal rewrote the weight the last accepted mutation installed.
    guard case .rejected = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: 16, slice: 3_000_000)
    else { fail(0x19) }
    guard case .rejected = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: -8, slice: 25_000_000)
    else { fail(0x1a) }
    let kept = pairShares(120 * millisecond)
    guard kept.1 > kept.0 &+ 15, kept.0 >= 20 else { fail(0x1b) }
    note("mutation.refused.first.percent", kept.0)
    note("mutation.refused.second.percent", kept.1)

    // Restoring the default weight returns the even split, and a slice-only
    // mutation to the longest request is accepted without distorting it.
    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: 0, slice: 3_000_000)
    else { fail(0x38) }
    let restored = pairShares(120 * millisecond)
    guard restored.0 >= 35, restored.1 >= 35 else { fail(0x39) }
    note("mutation.restored.first.percent", restored.0)
    note("mutation.restored.second.percent", restored.1)

    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: 0, slice: 20_000_000)
    else { fail(0x3a) }
    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionSecondThread, priority: 0, slice: 20_000_000)
    else { fail(0x3b) }
    let longSlice = pairShares(120 * millisecond)
    guard longSlice.0 >= 35, longSlice.1 >= 35 else { fail(0x3c) }
    note("mutation.longslice.first.percent", longSlice.0)
    note("mutation.longslice.second.percent", longSlice.1)

    // Park both workers cooperatively and remove them, as the preemption
    // scenario does.
    word(preemptionFirstThread, Field.releasesLeft).pointee = 0
    word(preemptionFirstThread, Field.mode).pointee = Mode.periodic
    word(preemptionSecondThread, Field.releasesLeft).pointee = 0
    word(preemptionSecondThread, Field.mode).pointee = Mode.periodic
    var waited: UInt64 = 0
    while word(preemptionFirstThread, Field.finished).pointee == 0 ||
      word(preemptionSecondThread, Field.finished).pointee == 0
    {
      guard waited < 20 else { fail(0x3d) }
      rest(millisecond)
      waited &+= 1
    }
    preemptionPairEnabled = 0
    guard case .removed = scheduler.remove(preemptionFirstThread) else { fail(0x3e) }
    guard case .removed = scheduler.remove(preemptionSecondThread) else { fail(0x3f) }
    clearWords(preemptionFirstThread)
    clearWords(preemptionSecondThread)
  }

  // Live priority-and-slice mutation (section 12.2): the same confined
  // pair, recreated rather than reweighted by removal, proves that
  // `setPriorityAndSlice` redistributes weighted sharing on real contended
  // preemption while both threads stay live on their processor. At the
  // equal default weights the split is even; raising the first worker to
  // the highest relative priority moves the split toward it, lowering it
  // below the second worker's weight inverts the split, and restoring the
  // default returns the even distribution. A mutation whose priority or
  // slice is outside the section's ranges is refused atomically: the
  // distribution measured afterward is still the one the last accepted
  // mutation installed, so the refused call rewrote no service state. A
  // slice-only mutation is accepted, and the even split at the longest
  // slice is the evidence that the slice request does not distort the
  // weighting. Every mutation crosses processors: the controller issues it
  // while the pair spins on the confined processor.
  do {
    let target = Int(preemptionProbeCPU)
    preemptionPairEnabled = 1
    start(preemptionFirstThread, qos: SchedClass.normal, mode: Mode.spin)
    start(preemptionSecondThread, qos: SchedClass.normal, mode: Mode.spin)
    guard resident(preemptionFirstThread) == target,
      resident(preemptionSecondThread) == target
    else { fail(0x13) }

    let baseline = pairShares(120 * millisecond)
    guard baseline.0 >= 35, baseline.1 >= 35 else { fail(0x14) }
    note("mutation.baseline.first.percent", baseline.0)
    note("mutation.baseline.second.percent", baseline.1)

    // Weight 32 against 17: the raised worker must take the larger share
    // without starving the other.
    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: 15, slice: 3_000_000)
    else { fail(0x15) }
    let raised = pairShares(120 * millisecond)
    guard raised.0 >= 55, raised.1 >= 20, raised.0 > raised.1 &+ 15 else { fail(0x16) }
    note("mutation.raised.first.percent", raised.0)
    note("mutation.raised.second.percent", raised.1)

    // Weight 9 against 17: the same thread, lowered live, must now take
    // the smaller share.
    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: -8, slice: 3_000_000)
    else { fail(0x17) }
    let lowered = pairShares(120 * millisecond)
    guard lowered.1 >= 55, lowered.0 >= 20, lowered.1 > lowered.0 &+ 15 else { fail(0x18) }
    note("mutation.lowered.first.percent", lowered.0)
    note("mutation.lowered.second.percent", lowered.1)

    // Out-of-range parameters are refused atomically. Priority 16 and the
    // twenty-five-millisecond slice are both outside section 12.2's
    // ranges; the split afterward is still the lowered one, so neither
    // refusal rewrote the weight the last accepted mutation installed.
    guard case .rejected = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: 16, slice: 3_000_000)
    else { fail(0x19) }
    guard case .rejected = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: -8, slice: 25_000_000)
    else { fail(0x1a) }
    let kept = pairShares(120 * millisecond)
    guard kept.1 > kept.0 &+ 15, kept.0 >= 20 else { fail(0x1b) }
    note("mutation.refused.first.percent", kept.0)
    note("mutation.refused.second.percent", kept.1)

    // Restoring the default weight returns the even split, and a slice-only
    // mutation to the longest request is accepted without distorting it.
    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: 0, slice: 3_000_000)
    else { fail(0x38) }
    let restored = pairShares(120 * millisecond)
    guard restored.0 >= 35, restored.1 >= 35 else { fail(0x39) }
    note("mutation.restored.first.percent", restored.0)
    note("mutation.restored.second.percent", restored.1)

    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionFirstThread, priority: 0, slice: 20_000_000)
    else { fail(0x3a) }
    guard case .reclassified = scheduler.setPriorityAndSlice(
      preemptionSecondThread, priority: 0, slice: 20_000_000)
    else { fail(0x3b) }
    let longSlice = pairShares(120 * millisecond)
    guard longSlice.0 >= 35, longSlice.1 >= 35 else { fail(0x3c) }
    note("mutation.longslice.first.percent", longSlice.0)
    note("mutation.longslice.second.percent", longSlice.1)

    // Park both workers cooperatively and remove them, as the preemption
    // scenario does.
    word(preemptionFirstThread, Field.releasesLeft).pointee = 0
    word(preemptionFirstThread, Field.mode).pointee = Mode.periodic
    word(preemptionSecondThread, Field.releasesLeft).pointee = 0
    word(preemptionSecondThread, Field.mode).pointee = Mode.periodic
    var waited: UInt64 = 0
    while word(preemptionFirstThread, Field.finished).pointee == 0 ||
      word(preemptionSecondThread, Field.finished).pointee == 0
    {
      guard waited < 20 else { fail(0x3d) }
      rest(millisecond)
      waited &+= 1
    }
    preemptionPairEnabled = 0
    guard case .removed = scheduler.remove(preemptionFirstThread) else { fail(0x3e) }
    guard case .removed = scheduler.remove(preemptionSecondThread) else { fail(0x3f) }
    clearWords(preemptionFirstThread)
    clearWords(preemptionSecondThread)
  }

  // Synchronous-IPC donation (sections 12.5 and 16.4): leave only the
  // controller's processor in placement so the caller and receiver are one
  // run queue's direct-operation pair. The Background server parks as a
  // receiver, the interactive controller calls it, and the server observes
  // itself executing as machine thread while the run queue's effective class
  // is the caller's. Its work is then charged to the caller's service total,
  // not to the server's, and the machine boundary sees exactly the split
  // executing/charging pair. The reply returns the loan and the server runs
  // again in its own Background class.
  do {
    let interrupts = platformMaskInterrupts()
    let donationCPU = platformCurrentCPU()
    platformRestoreInterrupts(interrupts)
    for cpu in 0..<cpuCount { setOnline(cpu, cpu == donationCPU) }

    donationReceiver = nil
    donationLoan = nil
    donationAccountingPairs = 0
    start(donationServerThread, qos: SchedClass.background, mode: Mode.donationServer)
    var waited: UInt64 = 0
    while donationReceiver == nil {
      guard waited < 20 else { fail(0xb4) }
      rest(millisecond)
      waited &+= 1
    }
    guard resident(donationServerThread) == donationCPU else { fail(0xb5) }

    let callerBefore = service(donationCallerThread)
    let serverBefore = service(donationServerThread)
    guard let energyRuns = probeEnergyRunBook(),
      let callerEnergyZero = energyRuns.drainAccount(slot: 0),
      let serverEnergyZero = energyRuns.drainAccount(slot: 1),
      callerEnergyZero.runtimeNs == 0, callerEnergyZero.unmodelledNs == 0,
      callerEnergyZero.microjoules == 0, callerEnergyZero.femtojoules == 0,
      serverEnergyZero.runtimeNs == 0, serverEnergyZero.unmodelledNs == 0,
      serverEnergyZero.microjoules == 0, serverEnergyZero.femtojoules == 0
    else { fail(0xf2) }
    donationProbeEnabled = 1
    let called = scheduler.direct { queue -> Bool in
      guard let receiver = donationReceiver else { return false }
      donationLoan = queue.call(donationService, waiting: receiver, now: 0) { true }
      return donationLoan != nil
    }
    // Settle while the caller's current accounting interval is still the one
    // that resumed after the donated run, then drain both live accounts. The
    // split executing/charging pair must therefore appear in the caller's
    // process-energy account even though the machine frame was the server's.
    // The server may legitimately owe its own account a few post-reply
    // instructions, but never the multi-millisecond donated service.
    guard scheduler.settleEnergy(),
      let callerEnergy = energyRuns.drainAccount(slot: 0),
      let serverEnergy = energyRuns.drainAccount(slot: 1)
    else { fail(0xf3) }
    donationProbeEnabled = 0
    guard called?.0 == true, called?.1 == .resumed, donationLoan != nil else { fail(0xb6) }

    let energyFemtojoules = callerEnergy.microjoules * 1_000_000_000 &+ callerEnergy.femtojoules
    let modelledFemtojoules = callerEnergy.runtimeNs &* energyHighPowerMicrowatts
    let serverEnergyFemtojoules = serverEnergy.microjoules * 1_000_000_000 &+ serverEnergy.femtojoules
    let serverModelledFemtojoules = serverEnergy.runtimeNs &* energyHighPowerMicrowatts
    guard callerEnergy.runtimeNs >= 4 * millisecond, callerEnergy.unmodelledNs == 0,
      energyFemtojoules == modelledFemtojoules,
      serverEnergy.runtimeNs < millisecond, serverEnergy.unmodelledNs == 0,
      serverEnergyFemtojoules == serverModelledFemtojoules
    else { fail(0xf3) }
    note("donation.energy.caller.runtime.ns", callerEnergy.runtimeNs)
    note("donation.energy.caller.microjoules", callerEnergy.microjoules)
    note("donation.energy.server.runtime.ns", serverEnergy.runtimeNs)

    let donated = service(donationCallerThread) &- callerBefore
    let serverCharged = service(donationServerThread) &- serverBefore
    guard donated >= 4 * millisecond, serverCharged == 0, donationAccountingPairs >= 2
    else { fail(0xb7) }
    note("donation.charged.caller.ns", donated)
    note("donation.charged.server.ns", serverCharged)
    note("donation.accounting.boundaries", donationAccountingPairs)

    waited = 0
    while word(donationServerThread, Field.finished).pointee == 0 {
      guard waited < 20 else { fail(0xb8) }
      rest(millisecond)
      waited &+= 1
    }
    guard word(donationServerThread, Field.jitterMax).pointee == donationServerThread,
      word(donationServerThread, Field.latencyMax).pointee == UInt64(SchedClass.interactive),
      word(donationServerThread, Field.latencySum).pointee == UInt64(SchedClass.background)
    else { fail(0xb9) }
    note("donation.serving.class", UInt64(SchedClass.interactive))
    note("donation.returned.class", UInt64(SchedClass.background))

    guard case .removed = scheduler.remove(donationServerThread) else { fail(0xba) }
    clearWords(donationServerThread)
    donationReceiver = nil
    donationLoan = nil
    for cpu in 0..<cpuCount { setOnline(cpu, true) }
  }

  // Wait propagation across processors (section 12.2 rule 3): five Default
  // threads that never yield overfill the four processors, so a Background
  // owner receives no processor time even while the controller sleeps on
  // its own resident processor. An interactive waiter's edge to that owner
  // raises the owner through the strict class boundary and it receives
  // nearly a whole processor; ending the wait cascades back down and the
  // boundary closes again.
  do {
    var spinner = firstSpinner
    while spinner <= lastSpinner {
      clearWords(spinner)
      start(spinner, qos: SchedClass.normal, mode: Mode.spin)
      spinner &+= 1
    }
    clearWords(7)
    start(7, qos: SchedClass.background, mode: Mode.spin)
    clearWords(8)
    start(8, qos: SchedClass.interactive, mode: Mode.nap)
    rest(20 * millisecond)

    let unboostedBefore = service(7)
    var began = monotonic()
    rest(40 * millisecond)
    var elapsed = monotonic() &- began
    let unboosted = service(7) &- unboostedBefore
    guard unboosted == 0 else { fail(0xc0) }
    note("inheritance.unboosted.service.ns", unboosted)

    scheduler.withPropagation { graph, own, inherit in
      guard let waiterClass = own(8), let ownerClass = own(7),
        waiterClass == SchedClass.interactive, ownerClass == SchedClass.background,
        let propagated = graph.begin(
          .mutex, waiter: 8, owner: 7,
          waiterClass: waiterClass, ownerClass: ownerClass),
        propagated == SchedClass.interactive,
        graph.forEachPropagationUpdate(from: 7, baseClass: own, body: inherit)
      else { fail(0xc1) }
    }
    rest(5 * millisecond)
    let boostedBefore = service(7)
    began = monotonic()
    rest(40 * millisecond)
    elapsed = monotonic() &- began
    let boosted = service(7) &- boostedBefore
    guard boosted * 100 >= elapsed * 75 else { fail(0xc2) }
    note("inheritance.boosted.share.percent", boosted * 100 / elapsed)

    scheduler.withPropagation { graph, own, inherit in
      guard graph.end(.mutex, waiter: 8, owner: 7),
        graph.forEachPropagationUpdate(from: 7, baseClass: own, body: inherit)
      else { fail(0xc3) }
    }
    // Remote processors first take the reschedule interrupt the cascade
    // requested; the strict class boundary is required only after that.
    rest(5 * millisecond)
    let clearedBefore = service(7)
    began = monotonic()
    rest(40 * millisecond)
    elapsed = monotonic() &- began
    let cleared = service(7) &- clearedBefore
    guard cleared == 0 else { fail(0xc4) }
    note("inheritance.cleared.service.ns", cleared)

    guard case .removed = scheduler.remove(8) else { fail(0xc5) }
    clearWords(8)
    stop(7)
    guard case .removed = scheduler.remove(7) else { fail(0xc6) }
    clearWords(7)
    spinner = firstSpinner
    while spinner <= lastSpinner {
      stop(spinner)
      guard case .removed = scheduler.remove(spinner) else { fail(0xc7) }
      clearWords(spinner)
      spinner &+= 1
    }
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

  // A sleep that something else ends (section 17.2, `KernelSleepEnd`): a
  // thread asleep to a deadline far away is woken by the controller, is
  // told it was woken and not that its deadline came, and takes its timer
  // back, so that when it is then removed the scheduler has nothing of it
  // left: it cannot be woken or removed again.
  do {
    start(15, qos: SchedClass.interactive, mode: Mode.nap)
    rest(5 * millisecond)
    guard word(15, Field.finished).pointee == 0 else { fail(0x5b) }
    resume(15)
    rest(5 * millisecond)
    guard word(15, Field.finished).pointee == 1 else { fail(0x5c) }
    guard case .removed = scheduler.remove(15) else { fail(0x5d) }
    guard !scheduler.wake(15) else { fail(0x5e) }
    if case .removed = scheduler.remove(15) { fail(0x5f) }
    note("sleep.woken-before-deadline", 1)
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
      let held = scheduler.enter()
      let first = scheduler.withRunQueue(away.0) { $0.runnableLoad } ?? 0
      let second = scheduler.withRunQueue(away.1) { $0.runnableLoad } ?? 0
      scheduler.leave(held)
      return first != 0 && second != 0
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

  // Evacuation for processor hot-plug (sections 12.8 and 17.2): force one
  // sleeping thread onto a processor that is not the controller's, leave only
  // one survivor in placement and evacuate the target. Every blocked spinner
  // already resident there moves too, the sleeper's armed timer follows it
  // rather than being cancelled and armed again, and the original deadline
  // then arrives on the survivor: it does not fire early and it is not lost
  // with the evacuated queue.
  do {
    let mask = platformMaskInterrupts()
    let home = platformCurrentCPU()
    platformRestoreInterrupts(mask)
    let target = (home + 1) % cpuCount
    let survivor = (home + 2) % cpuCount

    var residentsOnTarget = 0
    var counted = firstSpinner
    while counted <= 7 {
      if resident(counted) == target { residentsOnTarget += 1 }
      counted &+= 1
    }

    // The controller never sleeps while only its own processor is offline,
    // so forcing placement cannot make the controller itself a resident of
    // the processor being evacuated. Thread 15 ran earlier in this probe:
    // creation resets its scheduler record, not these private words.
    for cpu in 0..<cpuCount { setOnline(cpu, cpu == target) }
    word(15, Field.period).pointee = 120 * millisecond
    word(15, Field.work).pointee = 0
    word(15, Field.finished).pointee = 0
    start(15, qos: SchedClass.normal, mode: Mode.nap)
    guard resident(15) == target else { fail(0x96) }
    let publishEnd = monotonic() &+ 50 * millisecond
    while word(15, Field.work).pointee == 0 {
      guard monotonic() < publishEnd else { fail(0x97) }
      platformSpinHint()
    }
    let deadline = word(15, Field.work).pointee
    guard deadline > monotonic() &+ 40 * millisecond else { fail(0x98) }
    setOnline(survivor, true)

    var evacuationProgress = KernelSchedulerEvacuationProgress(cpu: target)
    withUnsafeMutablePointer(to: &evacuationScanWords) { scan in
      let scanStart = unsafe UnsafeMutableRawPointer(scan).assumingMemoryBound(to: UInt64.self)
      let threads = unsafe UnsafeMutableBufferPointer(start: scanStart, count: 16)
      guard let driven = scheduler.evacuateOfflineBounded(
        target, threads: threads, maximumPasses: 64)
      else { fail(0x99) }
      evacuationProgress = driven
    }
    guard evacuationProgress.evacuation.firstFailure == nil,
      evacuationProgress.evacuation.firstTimerFailure == 0
    else { fail(0x9a) }
    let evacuation = evacuationProgress.evacuation
    let evacuationPasses = evacuationProgress.passes
    guard evacuationPasses < 64, evacuationProgress.continuation == .complete,
      evacuationProgress.processorEmpty,
      evacuation.migratedThreads == residentsOnTarget + 1,
      evacuation.migratedTimers == 1,
      evacuation.remainingThreads == 0, evacuation.remainingTimers == 0,
      resident(15) == survivor
    else { fail(0x9b) }
    note("evacuation.migrated.threads", UInt64(evacuation.migratedThreads))
    note("evacuation.migrated.timers", UInt64(evacuation.migratedTimers))
    note("evacuation.passes", UInt64(evacuationPasses))

    // Once the report proves the processor empty, the outgoing processor
    // itself disarms its architectural comparator. Only after that exact
    // owner acknowledgement may the foreign hotplug controller withdraw the
    // scheduler's deadline-center registration before the power transition.
    // The controller is not the lane owner here, so the exact evidence is
    // the foreign-CPU mutation result. The old generation must be dead before
    // any later sleep is allowed to use the lane again.
    guard let lane = probeDeepLane(on: target),
      let evacuatedSource = probeDeepSchedulerSource(on: target),
      let evacuatedBinding = KernelSchedulerDeepDeadlineBinding(
        cpu: target, key: evacuatedSource, lane: lane.pointee)
    else { fail(0xf5) }
    guard probeQuiesceDeepComparator(on: target) else { fail(0xfb) }
    note("evacuation.deep-quiesced", 1)
    guard let withdrawal = scheduler.withdrawEvacuatedOfflineDeepDeadline(
      target, evacuation: evacuation)
    else { fail(0xf6) }
    guard case .remote(let remoteWithdrawal) = withdrawal, remoteWithdrawal.mutation,
      let withdrawalNeed = remoteWithdrawal.need, !withdrawalNeed.requiresKick
    else { fail(0xf7) }
    guard !evacuatedBinding.isValid(in: lane.pointee) else { fail(0xf8) }
    note("evacuation.deep-withdrawn", 1)

    guard let survivorTimerInterrupts = scheduler.processorCounts(survivor)?.timerInterrupts
    else { fail(0xa0) }

    // Busy-wait on the controller's offline home processor: the survivor
    // stays free to take the timer interrupt and run the sleeper exactly at
    // its deadline. Finishing with value two is `.deadline`, never `.woken`.
    // Nothing else arms a timer on the survivor in this scenario, so the one
    // timer interrupt is direct evidence that the armed timer arrived there;
    // a deadline delivered by the comparator still armed on the evacuated
    // processor could not produce it.
    while monotonic() < deadline {
      guard word(15, Field.finished).pointee == 0 else { fail(0x9c) }
      platformSpinHint()
    }
    let lateEnd = deadline &+ 20 * millisecond
    while word(15, Field.finished).pointee == 0 {
      guard monotonic() < lateEnd else { fail(0x9d) }
      platformSpinHint()
    }
    guard word(15, Field.finished).pointee == 2 else { fail(0x9e) }
    guard scheduler.processorCounts(survivor)?.timerInterrupts == survivorTimerInterrupts &+ 1
    else { fail(0xa1) }
    note("evacuation.survivor.timer-interrupts", 1)
    note("evacuation.deadline.late.ns", monotonic() &- deadline)

    // Restore the lane as the processor returns. Restoration must retire the
    // withdrawn generation and publish a new one; merely keeping the old key
    // would let a registration whose power-transition comparator state is
    // unknown carry later sleep deadlines.
    let restoration = scheduler.restoreOfflineDeepDeadlineAndPlacement(target)
    guard case .restored(let restored) = restoration else { fail(0xf9) }
    guard restored.key != evacuatedSource, restored.isValid(in: lane.pointee),
      probeDeepSchedulerSource(on: target) == restored.key,
      scheduler.processorEnvironment(target)?.online == true
    else { fail(0xfa) }
    note("evacuation.deep-restored", 1)

    for cpu in 0..<cpuCount { setOnline(cpu, true) }
    guard case .removed = scheduler.remove(15) else { fail(0x9f) }

    // The restored registration is not only center metadata: force a new
    // sleeper onto the returning processor and require its exact deadline to
    // arrive there. This exercises the replacement key in the ordinary
    // programWake path after the hardware-loss discard.
    for cpu in 0..<cpuCount { setOnline(cpu, cpu == target) }
    word(15, Field.period).pointee = 60 * millisecond
    word(15, Field.work).pointee = 0
    word(15, Field.finished).pointee = 0
    start(15, qos: SchedClass.normal, mode: Mode.nap)
    guard resident(15) == target else { fail(0xaa) }
    let restorePublishEnd = monotonic() &+ 50 * millisecond
    while word(15, Field.work).pointee == 0 {
      guard monotonic() < restorePublishEnd else { fail(0xab) }
      platformSpinHint()
    }
    let restoredDeadline = word(15, Field.work).pointee
    guard restoredDeadline > monotonic() &+ 20 * millisecond else { fail(0xac) }
    guard let targetTimerInterrupts = scheduler.processorCounts(target)?.timerInterrupts
    else { fail(0xad) }
    while monotonic() < restoredDeadline {
      guard word(15, Field.finished).pointee == 0 else { fail(0xae) }
      platformSpinHint()
    }
    let restoredLateEnd = restoredDeadline &+ 20 * millisecond
    while word(15, Field.finished).pointee == 0 {
      guard monotonic() < restoredLateEnd else { fail(0xaf) }
      platformSpinHint()
    }
    guard word(15, Field.finished).pointee == 2,
      scheduler.processorCounts(target)?.timerInterrupts == targetTimerInterrupts &+ 1
    else { fail(0xbb) }
    note("evacuation.restored.timer-interrupts", 1)
    note("evacuation.restored.deadline.late.ns", monotonic() &- restoredDeadline)
    for cpu in 0..<cpuCount { setOnline(cpu, true) }
    guard case .removed = scheduler.remove(15) else { fail(0x9f) }
  }

  // Core scheduling on a vulnerable machine (section 25.8): confine the
  // machine to the controller's physical core, run a same-job thread there,
  // then admit a foreign-job thread to the other hardware thread. The two
  // may alternate the core at slice boundaries but must never execute on its
  // two hardware threads at once. Once the same-job thread is blocked, the
  // foreign thread receives the core rather than staying trapped behind a
  // hold that no longer exists.
  do {
    let mask = platformMaskInterrupts()
    let home = platformCurrentCPU()
    platformRestoreInterrupts(mask)
    let pair = home & ~1
    let awayPair = pair == 0 ? 2 : 0
    setOnline(awayPair, false)
    setOnline(awayPair + 1, false)

    foreignCoreJobEnabled = 1
    resume(2)
    guard resident(2) == pair || resident(2) == pair + 1 else { fail(0x75) }
    rest(20 * millisecond)
    resume(foreignCoreThread)
    guard resident(foreignCoreThread) == pair || resident(foreignCoreThread) == pair + 1
    else { fail(0x76) }

    var foreignBefore = service(foreignCoreThread)
    var began = monotonic()
    rest(40 * millisecond)
    var elapsed = monotonic() &- began
    let contested = service(foreignCoreThread) &- foreignBefore
    // Equal-class holds alternate whole slices, so the foreign thread makes
    // progress but cannot use the whole core while thread 2 is runnable.
    guard contested != 0, contested * 100 <= elapsed * 70 else { fail(0x77) }
    let contestedPercent = contested * 100 / elapsed

    stop(2)
    foreignBefore = service(foreignCoreThread)
    began = monotonic()
    rest(40 * millisecond)
    elapsed = monotonic() &- began
    let alone = service(foreignCoreThread) &- foreignBefore
    guard alone * 100 >= elapsed * 85 else { fail(0x78) }
    let alonePercent = alone * 100 / elapsed

    stop(foreignCoreThread)
    foreignCoreJobEnabled = 0
    setOnline(awayPair, true)
    setOnline(awayPair + 1, true)
    note("isolated.foreign.contested.percent", contestedPercent)
    note("isolated.foreign.alone.percent", alonePercent)
  }

  // A work interval's boost across processors (section 12.4): five Default
  // threads that never yield keep every processor ahead of the Background
  // member, so the member receives no processor time. Once its active
  // interval cannot finish its estimated remaining work in its remaining
  // window, applying the group boost raises it ahead of those threads and it
  // receives nearly a whole processor; completing the interval and applying
  // the group again clears the boost and the strict class boundary returns.
  do {
    for thread in firstSpinner...lastSpinner { resume(thread) }
    rest(20 * millisecond)
    guard case .reclassified = scheduler.reclassify(7, qos: SchedClass.background)
    else { fail(0x89) }
    word(7, Field.mode).pointee = Mode.spin
    resume(7)

    let interval = probeWorkInterval()
    let historyMask = scheduler.enter()
    guard unsafe interval.pointee.join(7, by: 1) else { fail(0x8a) }
    let historyStart = monotonic()
    guard let historyEpoch = unsafe interval.pointee.begin(
      by: 1, start: historyStart, deadline: historyStart &+ 10 * millisecond),
      unsafe interval.pointee.charge(
        7, epoch: historyEpoch, from: historyStart, to: historyStart &+ 4 * millisecond,
        capacity: 1_000),
      unsafe interval.pointee.complete(
        by: 1, epoch: historyEpoch, now: historyStart &+ 4 * millisecond)
    else { fail(0x8b) }
    scheduler.leave(historyMask)

    rest(20 * millisecond)
    let unboostedBefore = service(7)
    var began = monotonic()
    rest(40 * millisecond)
    var elapsed = monotonic() &- began
    guard service(7) &- unboostedBefore == 0 else { fail(0x8c) }
    note("workinterval.unboosted.service.ns", 0)

    let activeMask = scheduler.enter()
    let activeStart = monotonic()
    guard let activeEpoch = unsafe interval.pointee.begin(
      by: 1, start: activeStart, deadline: activeStart &+ 4 * millisecond)
    else { fail(0x8d) }
    scheduler.leave(activeMask)
    guard unsafe scheduler.applyWorkIntervalBoosts(interval.pointee, now: monotonic())
    else { fail(0x8f) }

    let boostedBefore = service(7)
    began = monotonic()
    rest(40 * millisecond)
    elapsed = monotonic() &- began
    let boosted = service(7) &- boostedBefore
    guard boosted * 100 >= elapsed * 80 else { fail(0x90) }
    note("workinterval.boosted.share.percent", boosted * 100 / elapsed)

    let completeMask = scheduler.enter()
    guard unsafe interval.pointee.complete(by: 1, epoch: activeEpoch, now: monotonic())
    else { fail(0x91) }
    scheduler.leave(completeMask)
    guard unsafe scheduler.applyWorkIntervalBoosts(interval.pointee, now: monotonic())
    else { fail(0x92) }

    // The boost bit is cleared under the scheduler lock here; a remote
    // processor takes its reschedule interrupt after that. Give it that
    // interrupt before requiring the strict class boundary again.
    rest(5 * millisecond)
    let clearedBefore = service(7)
    began = monotonic()
    rest(40 * millisecond)
    elapsed = monotonic() &- began
    guard service(7) &- clearedBefore == 0 else { fail(0x93) }
    note("workinterval.completed.service.ns", 0)

    stop(7)
    for thread in firstSpinner...lastSpinner { stop(thread) }
  }

  // Thermal class caps across processors (section 26.4 rule 1): three
  // Default spinners and the Background thread have a processor each, so
  // the Background thread first receives a whole processor. A pressure
  // reaction whose policy allows Background work a tenth of every
  // ten-millisecond window cuts it to that allowance without starving it —
  // the windows renew, so service continues at the capped rate — and the
  // reaction with no policy, the zone having cooled, returns the whole
  // processor to it. The platform publishes no operating points yet, so
  // the reaction's frequency step is absent and the class caps are its
  // enforceable half, exactly the composition a platform without frequency
  // hardware runs.
  do {
    resume(2)
    resume(3)
    resume(4)
    word(7, Field.mode).pointee = Mode.spin
    resume(7)
    rest(20 * millisecond)

    let freeBefore = service(7)
    var began = monotonic()
    rest(40 * millisecond)
    var elapsed = monotonic() &- began
    let free = service(7) &- freeBefore
    guard free * 100 >= elapsed * 75 else { fail(0xc8) }
    note("thermal.uncapped.share.percent", free * 100 / elapsed)

    let policy = ThermalThrottlePolicy(windowNS: 10 * millisecond, backgroundCapPpb: 100_000_000)
    guard let reaction = scheduler.applyThermalReaction(cluster: 0, policy: policy),
      reaction.frequency == nil, reaction.throttle.complete,
      reaction.throttle.applied == cpuCount
    else { fail(0xc9) }

    // The reschedule interrupts the installation sent are taken first; the
    // measurement below is steady state, several whole windows long.
    rest(5 * millisecond)
    let cappedBefore = service(7)
    let defaultBefore = service(2)
    began = monotonic()
    rest(40 * millisecond)
    elapsed = monotonic() &- began
    let capped = service(7) &- cappedBefore
    let uncappedDefault = service(2) &- defaultBefore
    // A tenth of four windows is four milliseconds of forty. Zero service
    // would be starvation or a window that never renews; anything near the
    // free share is the cap not enforced. The cap is class-directed, not a
    // machine-wide pause: the Default spinner beside it keeps its whole
    // processor throughout.
    guard capped != 0, capped * 100 <= elapsed * 30 else { fail(0xca) }
    guard uncappedDefault * 100 >= elapsed * 85 else { fail(0xcd) }
    note("thermal.capped.share.percent", capped * 100 / elapsed)
    note("thermal.capped.default-share.percent", uncappedDefault * 100 / elapsed)

    guard let lifted = scheduler.applyThermalReaction(cluster: 0, policy: nil),
      lifted.throttle.complete
    else { fail(0xcb) }
    rest(5 * millisecond)
    let liftedBefore = service(7)
    began = monotonic()
    rest(40 * millisecond)
    elapsed = monotonic() &- began
    let restored = service(7) &- liftedBefore
    guard restored * 100 >= elapsed * 75 else { fail(0xcc) }
    note("thermal.restored.share.percent", restored * 100 / elapsed)

    // The propagated decision of a machine-wide thermal evaluation takes
    // the same enforcement through its own entry: the cap returns, and the
    // lifted decision clears it again.
    guard let propagated = scheduler.enforcePropagatedThermalDecision(
      cluster: 0, throttle: policy, thermalHeadroom: false),
      propagated.complete
    else { fail(0xce) }
    rest(5 * millisecond)
    let propagatedBefore = service(7)
    began = monotonic()
    rest(40 * millisecond)
    elapsed = monotonic() &- began
    let propagatedCapped = service(7) &- propagatedBefore
    guard propagatedCapped != 0, propagatedCapped * 100 <= elapsed * 30 else { fail(0xcf) }
    note("thermal.propagated.share.percent", propagatedCapped * 100 / elapsed)

    guard let clearedPropagation = scheduler.enforcePropagatedThermalDecision(
      cluster: 0, throttle: nil, thermalHeadroom: true),
      clearedPropagation.complete
    else { fail(0xd0) }
    rest(5 * millisecond)
    let clearedBefore = service(7)
    began = monotonic()
    rest(40 * millisecond)
    elapsed = monotonic() &- began
    let clearedService = service(7) &- clearedBefore
    guard clearedService * 100 >= elapsed * 75 else { fail(0xd1) }
    note("thermal.propagated.restored.percent", clearedService * 100 / elapsed)

    stop(7)
    stop(2)
    stop(3)
    stop(4)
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
  // are admitted, on whichever run queue the controller is at; anything
  // further is refused on every processor. Removing them gives the
  // capacity back.
  do {
    func admit(_ thread: UInt64, tenths: UInt64) -> Bool {
      if case .admitted = scheduler.createDeadline(
        thread: thread, budget: tenths * millisecond, period: 10 * millisecond,
        deadline: 10 * millisecond)
      {
        return true
      }
      return false
    }
    func remove(_ thread: UInt64) -> Bool {
      if case .removed = scheduler.remove(thread) { return true }
      return false
    }
    let held = reservedPpb()
    guard held == wholeProcessorPpb / 10 * 14 else { fail(0x53) }
    guard admit(16, tenths: 8), admit(17, tenths: 8), admit(18, tenths: 6) else { fail(0x54) }
    var refused = true
    let mask = scheduler.enter()
    for other in 0..<cpuCount {
      let outcome = scheduler.withCoordinator { coordinator, ledger in
        coordinator.createDeadline(
          thread: 19, cpu: other, budget: millisecond, period: 10 * millisecond,
          deadline: 10 * millisecond, jobUsedPpb: 0, jobLimitPpb: jobLimitPpb, entitled: true,
          ledger: &ledger)
      }
      if case .admitted = outcome { refused = false }
    }
    scheduler.leave(mask)
    guard refused, !admit(19, tenths: 1) else { fail(0x55) }
    guard remove(16), remove(17), remove(18), reservedPpb() == held, admit(19, tenths: 1)
    else { fail(0x56) }
    guard remove(19), reservedPpb() == held else { fail(0x57) }
    note("deadline.admission.cluster.held.ppb", held)
  }

  // Frequency selection and its thermal ceiling (sections 12.7 rule 1 and
  // 26.4 rule 1): the platform publishes its three operating points now.
  // Interactive spinners still occupy every processor, so the demand is a
  // whole cluster and only the fastest point meets it. A ceiling under it
  // moves the request to the fastest point the ceiling keeps; a ceiling
  // under every point sends the cluster to its slowest point with the cap
  // unmet, so thermal policy restricts work next. A hardware refusal
  // records nothing, and the periodic pass the reaction re-arms asks again.
  do {
    // The interval's EWMA estimate is three milliseconds after the boost
    // scenario above. A six-millimetre window therefore places a demand of
    // half the reference processor on the cluster even before any work is
    // charged to this interval.
    let interval = probeWorkInterval()
    let intervalMask = scheduler.enter()
    let intervalStart = monotonic()
    guard let frequencyEpoch = unsafe interval.pointee.begin(
      by: 1, start: intervalStart, deadline: intervalStart &+ 6 * millisecond)
    else { fail(0xe0) }
    scheduler.leave(intervalMask)

    frequencyDomainEnabled = 1
    guard let uncapped = scheduler.applyThermalReaction(cluster: 0, policy: nil),
      let first = uncapped.frequency, first.selected,
      case .requested = first.outcome, frequencyLastHz == frequencyHighHz,
      frequencyWorkIntervalPpb != 0
    else { fail(0x7a) }
    note("frequency.uncapped.requested.hz", frequencyLastHz)
    note("frequency.workinterval.demand.ppb", frequencyWorkIntervalPpb)

    let completeFrequencyMask = scheduler.enter()
    guard unsafe interval.pointee.complete(
      by: 1, epoch: frequencyEpoch, now: monotonic())
    else { fail(0xe1) }
    scheduler.leave(completeFrequencyMask)

    frequencyCeilingHz = frequencyMidHz
    guard let capped = scheduler.applyThermalReaction(cluster: 0, policy: nil),
      let second = capped.frequency, second.selected,
      case .requested = second.outcome, frequencyLastHz == frequencyMidHz
    else { fail(0x7b) }
    note("frequency.ceiling-kept.requested.hz", frequencyLastHz)

    frequencyCeilingHz = frequencyLowHz - 1
    guard let starved = scheduler.applyThermalReaction(cluster: 0, policy: nil),
      let third = starved.frequency, third.ceilingUnmet,
      case .requested = third.outcome, frequencyLastHz == frequencyLowHz
    else { fail(0x7c) }
    note("frequency.ceiling-unmet.requested.hz", frequencyLastHz)

    frequencyCeilingHz = 0
    frequencyRefuseNext = 1
    let requestsBefore = frequencyRequests
    guard let retried = scheduler.applyThermalReaction(cluster: 0, policy: nil),
      let fourth = retried.frequency, case .refused = fourth.outcome,
      frequencyRefusals == 1, frequencyRequests == requestsBefore
    else { fail(0x7d) }
    // The refusal re-armed the cluster's pass. With every processor busy
    // there is always a carrier, so within a handful of periods the
    // hardware is asked for the fastest point again and accepts.
    rest(50 * millisecond)
    guard frequencyRequests > requestsBefore, frequencyLastHz == frequencyHighHz
    else { fail(0x7e) }
    note("frequency.retried.requested.hz", frequencyLastHz)
    note("frequency.requests", frequencyRequests)
    note("frequency.refusals", frequencyRefusals)
  }

  // Process energy across exact frequency boundaries (section 26.5). One
  // dedicated interactive spinner is the whole synthetic process account and
  // only the controller's processor is left in placement, so the account can
  // run nowhere else. That isolation is what makes the epochs exact: every
  // frequency decision below is made by the controller while it is running,
  // hence while the accounted spinner is not; the spinner's old-rate interval
  // has already closed at the dispatch that resumed the controller, and no
  // new-rate interval can open before the drained measurement completes. The
  // two spinning deadline threads are only blocked while this scenario runs,
  // since deadline work would otherwise take the one remaining processor.
  do {
    stop(13)
    stop(14)
    let energyMask = platformMaskInterrupts()
    let energyCPU = platformCurrentCPU()
    for cpu in 0..<cpuCount { setOnline(cpu, cpu == energyCPU) }
    platformRestoreInterrupts(energyMask)
    energyFrequencyProbeEnabled = 1
    clearWords(energyFrequencyThread)
    start(energyFrequencyThread, qos: SchedClass.interactive, mode: Mode.spin)
    guard resident(energyFrequencyThread) == energyCPU else { fail(0xf0) }

    // The cluster must begin at its fastest certified point. Whether this
    // pass holds that point or asks for it again after the setup's load
    // changes is immaterial; either is positive high-frequency evidence.
    frequencyCeilingHz = 0
    guard let energyFrequencyReset = scheduler.applyThermalReaction(cluster: 0, policy: nil),
      let resetStep = energyFrequencyReset.frequency, resetStep.point == 2,
      frequencyLastHz == frequencyHighHz
    else { fail(0xf0) }
    _ = probeDrainOwnFrequencyBoundaries(account: 0)
    guard let energyRuns = probeEnergyRunBook() else { fail(0xed) }
    let initialEnergyMask = scheduler.enter()
    let discardedFrequencyEnergy = energyRuns.drainAccount(slot: 2)
    scheduler.leave(initialEnergyMask)
    guard discardedFrequencyEnergy != nil else { fail(0xed) }

    rest(20 * millisecond)
    frequencyCeilingHz = frequencyMidHz
    guard let energyToMid = scheduler.applyThermalReaction(cluster: 0, policy: nil),
      let midStep = energyToMid.frequency,
      case .requested = midStep.outcome, frequencyLastHz == frequencyMidHz
    else { fail(0xed) }
    guard let highEnergy = probeDrainOwnFrequencyBoundaries(account: 2) else { fail(0xed) }
    probeCheckEnergyRate(
      highEnergy, powerMicrowatts: energyHighPowerMicrowatts, leastNS: 2 * millisecond,
      failure: 0xed)
    note("energy.frequency.high.runtime.ns", highEnergy.runtimeNs)
    note("energy.frequency.high.microjoules", highEnergy.microjoules)

    rest(20 * millisecond)
    frequencyCeilingHz = frequencyLowHz - 1
    guard let energyToLow = scheduler.applyThermalReaction(cluster: 0, policy: nil),
      let lowStep = energyToLow.frequency,
      case .requested = lowStep.outcome, frequencyLastHz == frequencyLowHz
    else { fail(0xee) }
    guard let midEnergy = probeDrainOwnFrequencyBoundaries(account: 2) else { fail(0xee) }
    probeCheckEnergyRate(
      midEnergy, powerMicrowatts: energyMidPowerMicrowatts, leastNS: 2 * millisecond,
      failure: 0xee)
    note("energy.frequency.mid.runtime.ns", midEnergy.runtimeNs)
    note("energy.frequency.mid.microjoules", midEnergy.microjoules)

    rest(20 * millisecond)
    frequencyCeilingHz = 0
    guard let energyToHigh = scheduler.applyThermalReaction(cluster: 0, policy: nil),
      let highStep = energyToHigh.frequency,
      case .requested = highStep.outcome, frequencyLastHz == frequencyHighHz
    else { fail(0xef) }
    guard let lowEnergy = probeDrainOwnFrequencyBoundaries(account: 2) else { fail(0xef) }
    probeCheckEnergyRate(
      lowEnergy, powerMicrowatts: energyLowPowerMicrowatts, leastNS: 2 * millisecond,
      failure: 0xef)
    note("energy.frequency.low.runtime.ns", lowEnergy.runtimeNs)
    note("energy.frequency.low.microjoules", lowEnergy.microjoules)

    stop(energyFrequencyThread)
    guard case .removed = scheduler.remove(energyFrequencyThread),
      energyRuns.runningCPUs(slot: 2) == 0, energyRuns.retireAccount(slot: 2)
    else { fail(0xf4) }
    clearWords(energyFrequencyThread)
    energyFrequencyProbeEnabled = 0
    for cpu in 0..<cpuCount { setOnline(cpu, true) }
    resume(13)
    resume(14)
  }

  // The pressure-driven thermal ladder (section 26.4 rule 1). The platform's
  // ladder caps the cluster's frequency to a fraction of its strongest
  // point — three quarters at Fair, under a half at Serious, a quarter at
  // Critical — and restricts the lower classes further at every stricter
  // rung, Background the most. The machine is still saturated, so every
  // frequency selection is the greatest capacity the rung's ceiling keeps.
  do {
    guard
      let ladder = ThermalResponseLadder(
        nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
        fair: ThermalResponseStep(
          frequencyCeilingPpb: 750_000_000, backgroundCapPpb: 400_000_000,
          utilityCapPpb: 600_000_000),
        serious: ThermalResponseStep(
          frequencyCeilingPpb: 450_000_000, backgroundCapPpb: 200_000_000,
          utilityCapPpb: 400_000_000, initiatedCapPpb: 800_000_000),
        critical: ThermalResponseStep(
          frequencyCeilingPpb: 250_000_000, backgroundCapPpb: 50_000_000,
          utilityCapPpb: 200_000_000, initiatedCapPpb: 500_000_000))
    else { fail(0xd2) }

    // A report whose corrective frequency step the hardware accepts at once
    // is enforced at the measured rung: nine hundred megahertz is the
    // Serious ceiling of this table, a ceiling the fastest point exceeds,
    // so the cluster is asked for the slow point — the only one the ceiling
    // keeps — and the accepted request is positive enforcement evidence in
    // the same serialized reaction. Enforcement never rises above the
    // measurement, and the class caps of the measured rung are the ones
    // installed.
    guard
      let serious = scheduler.applyThermalPressure(
        cluster: 0, pressure: .serious, ladder: ladder, throttleWindowNS: 10 * millisecond),
      serious.reaction.level == .serious, serious.reaction.measuredLevel == .serious,
      !serious.reaction.escalated, serious.reaction.frequencyEnforced,
      serious.effectiveFrequencyCeilingHz == 900_000_000,
      serious.frequency.point == 0, case .requested = serious.frequency.outcome,
      serious.throttle.complete
    else { fail(0xd3) }
    note("thermal.pressure.enforced.ceiling.hz", serious.effectiveFrequencyCeilingHz)

    // Cooling back to nominal asks for the fastest point again and lifts
    // every cap: the reaction is the unconstrained absence of pressure, so
    // its placement headroom is positive once the accepted fastest point is
    // the enforcement evidence.
    guard
      let cooled = scheduler.applyThermalPressure(
        cluster: 0, pressure: .nominal, ladder: ladder, throttleWindowNS: 10 * millisecond),
      cooled.reaction.level == .nominal, cooled.reaction.measuredLevel == .nominal,
      !cooled.reaction.escalated, cooled.reaction.frequencyEnforced,
      cooled.reaction.throttlePolicy == nil, cooled.reaction.placementHeadroom,
      cooled.frequency.point == 2, cooled.throttle.complete
    else { fail(0xd4) }

    // A Fair report whose corrective request the hardware refuses cannot
    // prove its frequency half: the point in force is still the fastest,
    // above even the Fair ceiling, so enforcement escalates to Serious and
    // asks again at the stricter ceiling. The measured pressure remains
    // Fair — processes observe the sensor-derived state, not the temporary
    // enforcement — while the enforced rung, its lower ceiling and its
    // stricter class caps are Serious. The retry the escalation's second
    // pass makes is accepted, so enforcement stops there rather than
    // reaching Critical.
    let pressureRefusalsBefore = frequencyRefusals
    frequencyRefuseNext = 1
    guard
      let escalated = scheduler.applyThermalPressure(
        cluster: 0, pressure: .fair, ladder: ladder, throttleWindowNS: 10 * millisecond),
      escalated.reaction.measuredLevel == .fair, escalated.reaction.level == .serious,
      escalated.reaction.escalated, escalated.reaction.frequencyEnforced,
      escalated.effectiveFrequencyCeilingHz == 900_000_000,
      escalated.frequency.point == 0, case .requested = escalated.frequency.outcome,
      frequencyRefusals == pressureRefusalsBefore &+ 1,
      escalated.throttle.complete
    else { fail(0xd5) }
    note("thermal.pressure.escalated.ceiling.hz", escalated.effectiveFrequencyCeilingHz)

    // The escalation is persistent enforcement, not a new measurement. The
    // accepted slow point is already inside the measured Fair rung's
    // ceiling, so the next periodic cluster pass finds positive frequency
    // evidence, lifts the enforcement back to the measured rung and is free
    // to raise the operating point to the middle one — the greatest
    // capacity Fair keeps. Nothing but that lift can move the cluster above
    // the nine hundred megahertz the escalated enforcement imposed.
    rest(50 * millisecond)
    guard frequencyLastHz == frequencyMidHz else { fail(0xd6) }
    note("thermal.pressure.lifted.requested.hz", frequencyLastHz)

    // The cooling report of the recovery ends the reaction: fastest point,
    // no caps, positive headroom. Reports that cannot name a reaction — a
    // cluster the machine does not have, a missing enforcement window —
    // change nothing.
    guard
      let recovered = scheduler.applyThermalPressure(
        cluster: 0, pressure: .nominal, ladder: ladder, throttleWindowNS: 10 * millisecond),
      recovered.reaction.level == .nominal, recovered.reaction.placementHeadroom,
      recovered.frequency.point == 2, recovered.throttle.complete
    else { fail(0xd7) }
    guard
      scheduler.applyThermalPressure(
        cluster: 1, pressure: .fair, ladder: ladder, throttleWindowNS: 10 * millisecond) == nil,
      scheduler.applyThermalPressure(
        cluster: 0, pressure: .fair, ladder: ladder, throttleWindowNS: 0) == nil
    else { fail(0xd8) }
  }

  // No accepted frequency write may remain merely queued once every CPU has
  // been given its serialized catch-up. The drained account is already
  // closed; this final drain is the machine-wide boundary-completion proof.
  _ = probeDrainFrequencyBoundaries(account: 0)

  // What the run recorded about itself.
  var consistent = true
  var switches: UInt64 = 0
  var reschedules: UInt64 = 0
  var longestDisabled: UInt64 = 0
  var windows: UInt64 = 0
  var overBudget: UInt64 = 0
  var vectorEnables: UInt64 = 0
  var vectorSaves: UInt64 = 0
  var vectorRestores: UInt64 = 0
  var vectorSavesAtHome: UInt64 = 0
  var vectorRestoresAtTarget: UInt64 = 0
  var energyAccountingFailed = false
  let mask = scheduler.enter()
  for cpu in 0..<cpuCount {
    guard let machine = scheduler.withRunQueue(cpu, {
      let inner = $0.machine.machine.machine
      return (
        inner.consistent, inner.switches, inner.vectorEnables, inner.vectorSaves,
        inner.vectorRestores, $0.machine.machine.energyAccountingFailed
      )
    }),
      let counts = scheduler.processorCounts(cpu)
    else { fail(0x58) }
    if !machine.0 { consistent = false }
    switches &+= machine.1
    vectorEnables &+= machine.2
    vectorSaves &+= machine.3
    vectorRestores &+= machine.4
    if machine.5 { energyAccountingFailed = true }
    if cpu == vectorHome { vectorSavesAtHome = machine.3 }
    if cpu == vectorTarget { vectorRestoresAtTarget = machine.4 }
    reschedules &+= counts.rescheduleInterrupts
    windows &+= counts.disabledWindows
    overBudget &+= counts.disabledWindowsOverBudget
    if counts.longestDisabled > longestDisabled { longestDisabled = counts.longestDisabled }
  }
  let sent = scheduler.counters.reschedulesSent
  let refusals = scheduler.counters.liveFrameRefusals
  let workTicks = scheduler.counters.longestThreadWorkTicks
  // Section 12.11's system readout, folded from the four per-processor
  // meters under the same lock that writes them. This probe has one kernel
  // process, so every measured thread switch is a within-process switch.
  guard let targetComposition = probeTargetMeterComposition() else { fail(0xa9) }
  let aggregateTargets = targetComposition.aggregate
  guard scheduler.collectTargetMeasuresLocked(into: aggregateTargets) == cpuCount else {
    fail(0x61)
  }
  let measuredTargets = aggregateTargets.report()
  scheduler.leave(mask)
  guard consistent else { fail(0xe2) }
  guard coreOverlapViolations == 0 else { fail(0xe3) }
  // Every accepted frequency write had to enter the per-CPU boundary queues,
  // the final catch-up had to drain exactly all of them in order, and no CPU
  // may have refused a malformed accounting epoch.
  guard frequencyBoundariesEnqueued != 0, frequencyBoundariesDrained != 0,
    frequencyBoundariesDrained == frequencyBoundariesEnqueued, !energyAccountingFailed
  else { fail(0xeb) }
  note("energy.frequency-boundaries.enqueued", frequencyBoundariesEnqueued)
  note("energy.frequency-boundaries.drained", frequencyBoundariesDrained)
  note("isolated.cross-job.overlaps", coreOverlapViolations)
  // Every reschedule interrupt sent was taken, bar those still on their way.
  guard reschedules != 0, reschedules <= sent, sent &- reschedules <= UInt64(cpuCount) else {
    fail(0x59)
  }
  let work = counterDuration(workTicks, frequency: frequency)
  guard work.valid else { fail(0x5a) }
  guard let targetWake99 = measuredTargets.interactiveWake99,
    let targetRelease999 = measuredTargets.deadlineRelease999,
    let targetSwitchMean = measuredTargets.switchWithinProcessMean,
    measuredTargets.switchesBetweenProcesses == 0
  else { fail(0x62) }
  // Exactly one machine enable; the outgoing processor saved the controller's
  // SVE state for the migration and the destination restored it there.
  guard vectorEnables == 1, vectorSavesAtHome != 0, vectorRestoresAtTarget != 0
  else { fail(0x74) }
  note("vector.first-use.enables", vectorEnables)
  note("vector.sve.saves", vectorSaves)
  note("vector.sve.restores", vectorRestores)
  note("vector.migration.restores-on-target", vectorRestoresAtTarget)
  platformNoteKernelIdle()
  note("meter.processors", UInt64(cpuCount))
  note("meter.wake.interactive.samples", measuredTargets.interactiveWakeSamples)
  note("meter.wake.interactive.p99.ns", targetWake99)
  note("meter.release.deadline.samples", measuredTargets.deadlineReleaseSamples)
  note("meter.release.deadline.p999.ns", targetRelease999)
  note("meter.switch.within.samples", measuredTargets.switchesWithinProcess)
  note("meter.switch.within.mean.ns", targetSwitchMean)
  note("meter.switch.between.samples", measuredTargets.switchesBetweenProcesses)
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
  scheduler.threadStarted()
  if thread == 1 { controller() }
  worker(thread)
}

/// A processor other than the boot processor, once the architecture has
/// brought it and its interrupts up, with interrupts masked.
func runSecondary(_ cpu: Int) -> Never {
  unsafe readyAt(cpu).pointee = monotonic()
  scheduler.idle()
}

/// The boot processor, once the architecture has brought it and its
/// interrupts up: compose the scheduler, start the other processors and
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
  let records = reserve(KernelSchedulerThread.self, Int(recordLimit))
  unsafe records.initialize(repeating: KernelSchedulerThread(), count: Int(recordLimit))
  recordsAddress = UInt(bitPattern: records)
  let ready = reserve(UInt64.self, cpuCount)
  unsafe ready.initialize(repeating: 0, count: cpuCount)
  readyAddress = UInt(bitPattern: ready)
  // One cache-line-isolated target meter per processor, plus one aggregate
  // the controller reads at the end. The composition initializes the meter
  // words once; machine and platform handles borrow them without resetting.
  guard let meterWordCount = SchedulerTargetMeterComposition.storageWords(cpuCount: cpuCount)
  else { return 0x0c }
  let meterBacking = reserveAlignedBytes(
    meterWordCount * MemoryLayout<UInt64>.stride,
    alignment: UInt64(SchedulerTargetMeterComposition.cacheLineBytes))
  let meterWordBase = unsafe meterBacking.bindMemory(to: UInt64.self, capacity: meterWordCount)
  let meterWords = unsafe UnsafeMutableBufferPointer(start: meterWordBase, count: meterWordCount)
  guard let targetComposition = unsafe SchedulerTargetMeterComposition(
    cpuCount: cpuCount, storage: meterWords)
  else { return 0x0c }
  let targetCompositionStorage = reserve(SchedulerTargetMeterComposition.self, 1)
  unsafe targetCompositionStorage.initialize(to: targetComposition)
  targetMeterCompositionAddress = UInt(bitPattern: targetCompositionStorage)
  // The synthetic idle states and operating points the governor scenarios
  // publish. They are reserved before the scheduler exists so the platform
  // can hand out pinned buffers as soon as it is asked.
  let idleStates = reserve(IdleState.self, 3)
  unsafe idleStates.initialize(to: IdleState(power: 100, entryLatency: 0, exitLatency: 0, targetResidency: 0))
  unsafe (idleStates + 1).initialize(
    to: IdleState(power: 40, entryLatency: millisecond, exitLatency: millisecond, targetResidency: 4 * millisecond))
  unsafe (idleStates + 2).initialize(
    to: IdleState(power: 5, entryLatency: 10 * millisecond, exitLatency: 10 * millisecond, targetResidency: 30 * millisecond))
  idleStatesAddress = UInt(bitPattern: idleStates)
  platformInitializeKernelIdle()
  let frequencyPoints = reserve(FrequencyPoint.self, 3)
  unsafe frequencyPoints.initialize(to: FrequencyPoint(hz: frequencyLowHz, capacity: 250_000_000, energy: 300))
  unsafe (frequencyPoints + 1).initialize(to: FrequencyPoint(hz: frequencyMidHz, capacity: 500_000_000, energy: 500))
  unsafe (frequencyPoints + 2).initialize(to: FrequencyPoint(hz: frequencyHighHz, capacity: 1_000_000_000, energy: 800))
  frequencyPointsAddress = UInt(bitPattern: frequencyPoints)

  // The certified CPU-energy model of the same synthetic operating points.
  // The machine is homogeneous, so every CPU's range honestly names the same
  // immutable table; time at any absent frequency would be explicit
  // unmodelled evidence rather than an interpolation. Three live account
  // slots are enough for the synchronous-IPC caller and server and the
  // controlled frequency spinner used below.
  guard
    let energyLow = SchedulerCPUEnergyPoint(
      frequencyHz: frequencyLowHz, powerMicrowatts: UInt32(energyLowPowerMicrowatts)),
    let energyMid = SchedulerCPUEnergyPoint(
      frequencyHz: frequencyMidHz, powerMicrowatts: UInt32(energyMidPowerMicrowatts)),
    let energyHigh = SchedulerCPUEnergyPoint(
      frequencyHz: frequencyHighHz, powerMicrowatts: UInt32(energyHighPowerMicrowatts))
  else { return 0xe7 }
  let energyPoints = reserve(SchedulerCPUEnergyPoint.self, 3)
  unsafe energyPoints.initialize(to: energyLow)
  unsafe (energyPoints + 1).initialize(to: energyMid)
  unsafe (energyPoints + 2).initialize(to: energyHigh)
  let energyRanges = reserve(SchedulerCPUEnergyRange.self, cpuCount)
  for cpu in 0..<cpuCount {
    unsafe (energyRanges + cpu).initialize(to: SchedulerCPUEnergyRange(offset: 0, count: 3))
  }
  guard
    let energyModel = unsafe SchedulerCPUEnergyAccountingModel(
      points: UnsafeBufferPointer(start: energyPoints, count: 3),
      ranges: UnsafeBufferPointer(start: energyRanges, count: cpuCount))
  else { return 0xe8 }
  let energyModelStorage = reserve(SchedulerCPUEnergyAccountingModel.self, 1)
  unsafe energyModelStorage.initialize(to: energyModel)
  energyModelAddress = UInt(bitPattern: energyModelStorage)
  guard let energyBookBytes = SchedulerEnergyRunBook.byteCount(accountCount: 3, cpuCount: cpuCount)
  else { return 0xe9 }
  let energyBookMemory = reserveAlignedBytes(energyBookBytes, alignment: 64)
  guard
    let energyRuns = SchedulerEnergyRunBook(
      id: 1, memory: unsafe UnsafeMutableRawBufferPointer(start: energyBookMemory, count: energyBookBytes),
      accountCount: 3, cpuCount: cpuCount)
  else { return 0xe9 }
  let energyRunBookStorage = reserve(SchedulerEnergyRunBook.self, 1)
  unsafe energyRunBookStorage.initialize(to: energyRuns)
  energyRunBookAddress = UInt(bitPattern: energyRunBookStorage)
  guard
    let callerAccount = energyRuns.openAccount(slot: 0, generation: 1),
    let serverAccount = energyRuns.openAccount(slot: 1, generation: 1),
    let frequencyAccount = energyRuns.openAccount(slot: 2, generation: 1)
  else { return 0xe9 }
  energyCallerAccount = callerAccount
  energyServerAccount = serverAccount
  energyFrequencyAccount = frequencyAccount

  // The work interval the controller uses below. One member word is enough:
  // the scenario measures the boost of one Background member under a full
  // machine of Normal work.
  let workIntervalMembers = reserve(UInt64.self, 1)
  let workIntervalStorage = reserve(WorkInterval.self, 1)
  guard
    var workInterval = unsafe WorkInterval(
      owner: 1, referenceCapacity: 1_000,
      members: UnsafeMutableBufferPointer(start: workIntervalMembers, count: 1))
  else { return 0x94 }
  unsafe workIntervalStorage.initialize(to: consume workInterval)
  workIntervalAddress = UInt(bitPattern: workIntervalStorage)

  // One deep deadline center per processor. The lane-owned Monotonic and
  // Boot queues are present even though this probe's timers are the
  // scheduler's own sleeps: their registrations make the center the same
  // shape a production kernel composes, and the scheduler source is only
  // one source among them.
  let deepMonotonicSlots = reserve(TimerSlot.self, cpuCount * deepLaneTimerSlots)
  unsafe deepMonotonicSlots.initialize(repeating: TimerSlot(), count: cpuCount * deepLaneTimerSlots)
  let deepBootSlots = reserve(TimerSlot.self, cpuCount * deepLaneTimerSlots)
  unsafe deepBootSlots.initialize(repeating: TimerSlot(), count: cpuCount * deepLaneTimerSlots)
  let deepCenterSlots = reserve(DeepDeadlineSlot.self, cpuCount * deepLaneCenterSlots)
  unsafe deepCenterSlots.initialize(repeating: DeepDeadlineSlot(), count: cpuCount * deepLaneCenterSlots)
  let deepLanes = reserve(DeepTimerLane.self, cpuCount)
  let deepSources = reserve(DeepDeadlineKey.self, cpuCount)
  let deepSleepSources = reserve(DeepDeadlineKey.self, cpuCount)
  let remoteCallQueues = reserve(KernelRemoteCallQueue.self, cpuCount)
  let quiesceCalls = reserve(KernelRemoteCall.self, cpuCount)
  guard
    let deepRemoteCalls = unsafe ProbeDeepRemoteCalls(
      initializingQueues: UnsafeMutableBufferPointer(start: remoteCallQueues, count: cpuCount),
      quiesceCalls: UnsafeMutableBufferPointer(start: quiesceCalls, count: cpuCount))
  else { return 0x95 }
  let deepRemoteCallStorage = reserve(ProbeDeepRemoteCalls.self, 1)
  unsafe deepRemoteCallStorage.initialize(to: consume deepRemoteCalls)
  deepRemoteCallsAddress = UInt(bitPattern: deepRemoteCallStorage)
  for cpu in 0..<cpuCount {
    let monotonicStorage = unsafe UnsafeMutableBufferPointer(
      start: deepMonotonicSlots + cpu * deepLaneTimerSlots, count: deepLaneTimerSlots)
    let bootStorage = unsafe UnsafeMutableBufferPointer(
      start: deepBootSlots + cpu * deepLaneTimerSlots, count: deepLaneTimerSlots)
    let centerStorage = unsafe UnsafeMutableBufferPointer(
      start: deepCenterSlots + cpu * deepLaneCenterSlots, count: deepLaneCenterSlots)
    let identityBase = UInt64(cpu + 1) * 4
    guard
      let identities = DeepTimerLaneIdentities(
        monotonicQueue: identityBase, bootQueue: identityBase &+ 1,
        center: identityBase &+ 2),
      var lane = unsafe DeepTimerLane(
        monotonicStorage: monotonicStorage, bootStorage: bootStorage,
        centerStorage: centerStorage, identities: identities, wakesSystem: false),
      let source = registerKernelSchedulerDeadlineSource(lane: &lane, cpu: cpu),
      let sleepSource = registerKernelSchedulerSleepTimerDeadlineSource(lane: &lane, cpu: cpu)
    else { return 0x95 }
    unsafe (deepLanes + cpu).initialize(to: consume lane)
    unsafe (deepSources + cpu).initialize(to: source.key)
    unsafe (deepSleepSources + cpu).initialize(to: sleepSource.key)
  }
  deepLanesAddress = UInt(bitPattern: deepLanes)
  deepSchedulerSourcesAddress = UInt(bitPattern: deepSources)
  deepSleepTimerSourcesAddress = UInt(bitPattern: deepSleepSources)

  // One cluster of processors with identical capacity, energy and core
  // pairing. The one synthetic asymmetry is the preemption probe's feature
  // bit, present only opposite the boot processor; no ordinary thread
  // requires it, so it does not perturb the other scenarios.
  preemptionProbeCPU = UInt64((platformCurrentCPU() + 2) % cpuCount)
  let described = reserve(KernelSchedulerCPU.self, cpuCount)
  for cpu in 0..<cpuCount {
    var features = UInt64.max ^ preemptionFeatureBit
    if cpu == Int(preemptionProbeCPU) { features = UInt64.max }
    unsafe (described + cpu).initialize(
      to: KernelSchedulerCPU(
        cluster: 0, features: features, capacity: 1_000, energy: 1, efficiency: false,
        core: UInt32(cpu / 2), vulnerableToSiblingLeak: true))
  }
  guard
    let bytes = KernelScheduler<ProbePlatform>.storageBytes(
      cpus: cpuCount, threadsPerCPU: Int(recordLimit), timerSlots: timerSlots)
  else { return 0x09 }
  let memory = reserve(UInt64.self, (bytes + 7) / 8)
  guard let composedTargetComposition = probeTargetMeterComposition()
  else { return 0x0c }
  guard
    let composed = unsafe KernelScheduler<ProbePlatform>.compose(
      in: UnsafeMutableRawBufferPointer(start: memory, count: bytes),
      cpus: UnsafeBufferPointer(start: described, count: cpuCount),
      clocks: UnsafePointer(clockStorage), threadsPerCPU: Int(recordLimit),
      timerSlots: timerSlots, now: 0,
      machine: { cpu in
        guard let energyRuns = probeEnergyRunBook(), let energyModel = probeEnergyModel()
        else { fail(0xf1) }
        let energyMachine = ProbePlatform.EnergyMachine(
          machine: ProbeMachine(), binding: ProbeEnergyBinding(), runs: energyRuns,
          model: energyModel, cpu: cpu)
        return SchedulerTargetMachine(
          machine: energyMachine, clock: ProbeTargetClock(),
          meter: composedTargetComposition.meter(on: cpu))
      })
  else { return 0x0b }
  let schedulerStorage = reserve(KernelScheduler<ProbePlatform>.self, 1)
  unsafe schedulerStorage.initialize(to: composed)
  schedulerAddress = UInt(bitPattern: schedulerStorage)

  // The other processors, one at a time, each to its idle loop.
  for cpu in 1..<cpuCount {
    guard platformStartCPU(cpu) else { return 0x0d }
    var spins: UInt64 = 0
    while unsafe readyAt(cpu).pointee == 0 {
      spins &+= 1
      if spins > 100_000_000 { return 0x0e }
      platformSpinHint()
    }
  }

  // Every CPU has published the architectural idle evidence it probed on
  // itself; finish whatever whole-machine idle composition the architecture
  // can make before the controller begins the governor scenarios.
  platformFinishKernelIdle()

  // The controller. Waking it puts it on a processor: when that is this
  // one, the wake returns only once this processor has nothing to run.
  guard scheduler.create(thread: 1, qos: SchedClass.interactive),
    let home = scheduler.resident(of: 1)
  else { return 0x0f }
  launch(1, on: home)
  // This context continues whenever this processor has nothing to run.
  scheduler.idle()
}
