import Foundation
import Synchronization
import TarwinSched
import TarwinSchedKernel
import TarwinTime

// A kernel's processors and threads on the host, to run `KernelScheduler` as
// a kernel does. Every processor's idle context and every scheduler thread is
// a host thread; exactly the context a processor is on runs, the others wait
// on their semaphores, and a register switch is a hand-over between two of
// them. Processors run in parallel, so the scheduler lock is contended for
// real. Interrupts are taken where a context enables them or polls.

struct HostMachine: SchedulerMachine {
  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    guard let context = Thread.current.threadDictionary["context"] as? HostContext else {
      return false
    }
    return context.world.noteVectorEnable(unit, thread: thread, mask: mask)
  }

  mutating func schedulerMeasure(_ measure: SchedulerMeasure) {
    guard let context = Thread.current.threadDictionary["context"] as? HostContext else { return }
    context.world.noteSchedulerMeasure(measure)
  }

  mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    guard let context = Thread.current.threadDictionary["context"] as? HostContext else { return }
    context.world.noteFrequencyWrite(cpu: cpu, hz: hz)
  }
}

/// The target meter's clock in the host world. The world's scheduler threads
/// are one to a process here: no two share an address space, which is the
/// answer a composition with no multi-threaded process gives.
/// The host clock's state, shared by every target meter so one can be read
/// before any processor context exists.
final class HostClockSource: @unchecked Sendable {
  let origin = DispatchTime.now().uptimeNanoseconds
  let lateness = Atomic<UInt64>(0)

  func ticks() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds - origin + lateness.load(ordering: .relaxed)
  }

  func add(lateness lost: UInt64) {
    if lost != 0 { lateness.add(lost, ordering: .relaxed) }
  }
}

struct HostTargetClock: SchedulerTargetClock {
  let source: HostClockSource

  init() { source = HostClockSource() }
  init(source: HostClockSource) { self.source = source }

  mutating func monotonicNow() -> UInt64 { source.ticks() }
  mutating func sharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { false }
}

/// One context: a thread, or a processor's idle context.
final class HostContext: @unchecked Sendable {
  let world: HostWorld
  let turn = DispatchSemaphore(value: 0)
  /// Written by the context that hands the processor over, before it
  /// signals `turn`.
  var cpu: Int
  var masked = true
  var exiting = false

  init(world: HostWorld, cpu: Int) {
    self.world = world
    self.cpu = cpu
  }

  static var current: HostContext {
    Thread.current.threadDictionary["context"] as! HostContext
  }
  func adopt() { Thread.current.threadDictionary["context"] = self }
}

final class HostProcessor: @unchecked Sendable {
  let wake = NSCondition()
  var reschedule = false
  var remoteCall = false
  var deadline: UInt64?
  var stopped = false
  var deadlinesSet = 0
}

/// The two ordered halves of publishing scheduler work to an idle remote
/// processor in the host platform.
enum HostRescheduleEvent: Equatable, Sendable {
  case workPublished
  case interruptSent
}

final class HostWorld: @unchecked Sendable {
  typealias Scheduler = KernelScheduler<HostPlatform>

  let cpus: Int
  let cpuClusters: [UInt32]
  let threadLimit: Int
  let jobs: [UInt64: UInt64]
  let jobParents: [UInt64: UInt64]
  let jobLimits: [UInt64: UInt64]
  let clockSource: HostClockSource
  let processors: [HostProcessor]
  let records: UnsafeMutablePointer<KernelSchedulerThread>
  let clocks: UnsafeMutablePointer<SystemClocks>
  private let memory: UnsafeMutableRawBufferPointer
  private let guardContexts = NSLock()
  private var idle: [HostContext] = []
  private var threads: [UInt64: HostContext] = [:]
  private(set) var scheduler: Scheduler!
  /// Signalled by the test's threads when they have their result.
  let done = DispatchSemaphore(value: 0)

  /// What the platform's power hooks answer and what they were given.
  private let power = NSLock()
  let idleStates: UnsafeMutableBufferPointer<IdleState>
  let idleLatency: IdleLatencyPolicy
  let frequencyPoints: UnsafeMutableBufferPointer<FrequencyPoint>
  /// Storage and handles of the section 12.11 meter of each processor.
  let targetStorage: UnsafeMutableBufferPointer<UInt64>
  let targetMeters: [SchedulerTargetMeter]
  private var plans: [(cpu: Int, plan: IdleGovernorPlan)] = []
  private var idleEvents: [(cpu: Int, prepared: Bool)] = []
  private var rescheduleEventLog: [(cpu: Int, event: HostRescheduleEvent)] = []
  private var deepQuiescenceLog: [Int] = []
  /// The architecture boundary's remote-call drain, installed once by a test
  /// composition before it posts through the queue transport.
  var remoteCallDrain: ((Int) -> Void)?
  private var requests: [(cluster: UInt32, hz: UInt64)] = []
  private var refusesFrequencyRequests = false
  private var frequencyLatency = UInt64(0)
  private var pendingFrequencyWrites: [[UInt64]]
  private var frequencyWrites: [(cpu: Int, hz: UInt64)] = []
  private var ceiling = UInt64.max
  private var intervalDemand = UInt32(0)
  private var intervalExits: [UInt64] = []
  private var vectorEnables: [(unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8)] = []
  private var measures: [SchedulerMeasure] = []
  private var wakeCeilings: [UInt64] = []
  private var switches: [(from: UInt64, to: UInt64, cpu: Int)] = []
  private var enabledVectorUnits = UInt8.max
  /// The platform fixture's positive sleep-queue ownership answer. Tests
  /// install false when proving pre-mutation or post-arm refusal behavior.
  var sleepTimerQueueOwnershipValid = true

  /// The job-side realtime reservation ledger the kernel composition is
  /// required to keep in lockstep with scheduler admissions. It is separate
  /// from the power model's lock because the transaction intentionally spans
  /// the scheduler mutation itself.
  private let realtime = NSLock()
  private var realtimeUsedByJob: [UInt64: UInt64] = [:]
  private var realtimeHeldByThread: [UInt64: UInt64] = [:]
  private var realtimeCommits: [(thread: UInt64, old: UInt64, new: UInt64)] = []

  private func realtimeLimit(for job: UInt64) -> UInt64 {
    jobLimits[job] ?? UInt64(cpus) * 1_000_000_000
  }

  /// Aggregate charge of `job`, including every descendant job's threads in
  /// the fixture's static job tree.
  func realtimeUsed(job: UInt64) -> UInt64 {
    realtime.lock()
    defer { realtime.unlock() }
    return realtimeUsedByJob[job] ?? 0
  }

  /// Exact commits the job side published, useful for proving that a refused
  /// scheduler mutation published none.
  var realtimeCommitLog: [(thread: UInt64, old: UInt64, new: UInt64)] {
    realtime.lock()
    defer { realtime.unlock() }
    return realtimeCommits
  }

  /// Ancestry path from `job` through the root in the fixture's static job
  /// tree. The tree is a test input and intentionally small; malformed input
  /// stops at a repeated job rather than turning a test defect into a hang.
  private func realtimePath(to job: UInt64) -> [UInt64] {
    var path: [UInt64] = []
    var cursor: UInt64? = job
    while let job = cursor, !path.contains(job) {
      path.append(job)
      cursor = jobParents[job]
    }
    return path
  }

  /// Remaining realtime room after replacing `old`, tightened by every cap
  /// on the job's ancestry. This is the portable ledger's `terms` contract:
  /// the returned pair has nothing used because the room itself is already
  /// the tightest remaining allowance.
  private func realtimeTerms(job: UInt64, replacing old: UInt64) -> UInt64? {
    var room = UInt64.max
    for job in realtimePath(to: job) {
      let used = realtimeUsedByJob[job] ?? 0
      guard used >= old else { return nil }
      let net = used - old
      let limit = realtimeLimit(for: job)
      room = min(room, net > limit ? 0 : limit - net)
    }
    return room
  }

  func realtimePlacement(thread: UInt64, job: UInt64) -> (used: UInt64, limit: UInt64) {
    realtime.lock()
    defer { realtime.unlock() }
    let held = realtimeHeldByThread[thread] ?? 0
    return (0, realtimeTerms(job: job, replacing: held) ?? 0)
  }

  /// Validate, execute and commit a scheduler/job reservation mutation as
  /// one serialized transaction. Validation checks that the scheduler's
  /// claimed old reservation is exactly what the job side holds; any drift is
  /// refusal evidence rather than a correction.
  func transactRealtime(
    thread: UInt64, old: UInt64, new: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome? {
    realtime.lock()
    defer { realtime.unlock() }
    let job = jobs[thread] ?? 1
    guard realtimeHeldByThread[thread] ?? 0 == old,
      let room = realtimeTerms(job: job, replacing: old), new <= room
    else { return nil }
    let result = mutation()
    if result.commit {
      realtimeHeldByThread[thread] = new == 0 ? nil : new
      for job in realtimePath(to: job) {
        realtimeUsedByJob[job] = (realtimeUsedByJob[job] ?? 0) - old + new
      }
      realtimeCommits.append((thread, old, new))
    }
    return result.outcome
  }

  /// The first-use enable calls the machine model received.
  var vectorEnableCalls: [(unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8)] {
    power.lock()
    defer { power.unlock() }
    return vectorEnables
  }

  /// Restrict the lazy units this machine model has, as a processor without
  /// one does. Set before the threads that use it run.
  func setEnabledVectorUnits(_ mask: UInt8) {
    power.lock()
    enabledVectorUnits = mask
    power.unlock()
  }

  var schedulerMeasures: [SchedulerMeasure] {
    power.lock()
    defer { power.unlock() }
    return measures
  }

  func clearSchedulerMeasures() {
    power.lock()
    measures.removeAll()
    power.unlock()
  }

  func noteSchedulerMeasure(_ measure: SchedulerMeasure) {
    power.lock()
    measures.append(measure)
    power.unlock()
  }

  /// Exact register hand-overs the host machine performed, in machine order.
  var contextSwitches: [(from: UInt64, to: UInt64, cpu: Int)] {
    power.lock()
    defer { power.unlock() }
    return switches
  }

  func noteContextSwitch(from: UInt64, to: UInt64, cpu: Int) {
    power.lock()
    switches.append((from, to, cpu))
    power.unlock()
  }

  /// Record a first-use enable and answer as the machine model's units do.
  func noteVectorEnable(_ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8) -> Bool {
    power.lock()
    vectorEnables.append((unit, thread, mask))
    let enabled = enabledVectorUnits & unit.bit != 0
    power.unlock()
    return enabled
  }

  var workIntervalExits: [UInt64] {
    power.lock()
    defer { power.unlock() }
    return intervalExits
  }
  func noteWorkIntervalExit(_ thread: UInt64) {
    power.lock()
    intervalExits.append(thread)
    power.unlock()
  }

  var idlePlans: [(cpu: Int, plan: IdleGovernorPlan)] {
    power.lock()
    defer { power.unlock() }
    return plans
  }
  var idleEventOrder: [(cpu: Int, prepared: Bool)] {
    power.lock()
    defer { power.unlock() }
    return idleEvents
  }
  func noteIdlePreparation(on cpu: Int) {
    power.lock()
    idleEvents.append((cpu, true))
    power.unlock()
  }
  func noteIdle(_ plan: IdleGovernorPlan, on cpu: Int) {
    power.lock()
    plans.append((cpu, plan))
    idleEvents.append((cpu, false))
    power.unlock()
  }
  /// Exact architecture-private publication and reschedule-interrupt edges,
  /// in the order the platform performed them.
  var rescheduleEvents: [(cpu: Int, event: HostRescheduleEvent)] {
    power.lock()
    defer { power.unlock() }
    return rescheduleEventLog
  }


  /// Owner-local deep-comparator quiescence operations the host machine ran.
  var deepQuiescences: [Int] {
    power.lock()
    defer { power.unlock() }
    return deepQuiescenceLog
  }

  func noteDeepQuiescence(on cpu: Int) {
    power.lock()
    deepQuiescenceLog.append(cpu)
    power.unlock()
  }

  func noteThreadWorkPublication(on cpu: Int) {
    power.lock()
    rescheduleEventLog.append((cpu, .workPublished))
    power.unlock()
  }

  func noteRescheduleInterrupt(to cpu: Int) {
    power.lock()
    rescheduleEventLog.append((cpu, .interruptSent))
    power.unlock()
  }

  var frequencyRequests: [(cluster: UInt32, hz: UInt64)] {
    power.lock()
    defer { power.unlock() }
    return requests
  }
  /// Whether the frequency hardware model refuses every new request. The
  /// request is still recorded: refusal is hardware evidence, not a missing
  /// scheduler write.
  var frequencyHardwareRefusing: Bool {
    get {
      power.lock()
      defer { power.unlock() }
      return refusesFrequencyRequests
    }
    set {
      power.lock()
      refusesFrequencyRequests = newValue
      power.unlock()
    }
  }
  /// The frequency transition latency the hardware model reports for an
  /// accepted request. Zero is the synchronous model most tests use.
  var frequencyTransitionLatencyNS: UInt64 {
    get {
      power.lock()
      defer { power.unlock() }
      return frequencyLatency
    }
    set {
      power.lock()
      frequencyLatency = newValue
      power.unlock()
    }
  }
  /// The effective time an accepted request reports, saturating only when
  /// nanosecond time itself cannot represent the hardware's answer.
  func frequencyEffectiveAt(now: UInt64) -> UInt64 {
    let latency = frequencyTransitionLatencyNS
    let (effective, overflow) = now.addingReportingOverflow(latency)
    return overflow ? .max : effective
  }
  func noteRequest(cluster: UInt32, hz: UInt64) {
    power.lock()
    requests.append((cluster, hz))
    power.unlock()
  }

  /// The exact accepted-frequency evidence this world's machines received,
  /// in processor order of arrival.
  var exactFrequencyWrites: [(cpu: Int, hz: UInt64)] {
    power.lock()
    defer { power.unlock() }
    return frequencyWrites
  }

  /// Install a pending coordinated-frequency write as the platform hardware
  /// would. Writes queue in publication order: the owning processor's next
  /// scheduler pass applies and observes every one it crossed, and none is
  /// consumed before then.
  func setPendingFrequencyWrite(on cpu: Int, hz: UInt64) {
    power.lock()
    pendingFrequencyWrites[cpu].append(hz)
    power.unlock()
  }

  func takePendingFrequencyWrite(on cpu: Int) -> UInt64? {
    power.lock()
    defer { power.unlock() }
    guard cpu >= 0, cpu < pendingFrequencyWrites.count,
      !pendingFrequencyWrites[cpu].isEmpty
    else { return nil }
    return pendingFrequencyWrites[cpu].removeFirst()
  }

  /// Take every queued boundary in hardware order. This is the reporting
  /// hook a real coordinated actuator implements when one catch-up pass
  /// crosses several published writes.
  func takePendingFrequencyWrites(on cpu: Int) -> [UInt64] {
    power.lock()
    defer { power.unlock() }
    guard cpu >= 0, cpu < pendingFrequencyWrites.count else { return [] }
    let pending = pendingFrequencyWrites[cpu]
    pendingFrequencyWrites[cpu].removeAll()
    return pending
  }

  func noteFrequencyWrite(cpu: Int, hz: UInt64) {
    power.lock()
    frequencyWrites.append((cpu, hz))
    power.unlock()
  }
  /// The complete ceilings wake-energy evaluation was asked to use, in
  /// invocation order. The host platform has no normalized performance-state
  /// table; recording the input is what proves the scheduler computed the
  /// effective ceiling before the evaluation.
  var wakeEnergyCeilings: [UInt64] {
    power.lock()
    defer { power.unlock() }
    return wakeCeilings
  }
  func noteWakeEnergyCeiling(_ ceiling: UInt64) {
    power.lock()
    wakeCeilings.append(ceiling)
    power.unlock()
  }

  var thermalCeilingHz: UInt64 {
    get {
      power.lock()
      defer { power.unlock() }
      return ceiling
    }
    set {
      power.lock()
      ceiling = newValue
      power.unlock()
    }
  }

  /// The frequency demand the work-interval object owner composed into this
  /// platform reports for the cluster now.
  var workIntervalDemandPpb: UInt32 {
    get {
      power.lock()
      defer { power.unlock() }
      return intervalDemand
    }
    set {
      power.lock()
      intervalDemand = newValue
      power.unlock()
    }
  }

  /// What the kernel does when the deadline of a direct operation passes.
  /// Set before the threads that use it run.
  var directExpired: (@Sendable (UInt64, inout KernelDirectCPU<HostPlatform>) -> Void)?

  init(
    cpus: Int, clusters: [UInt32]? = nil, threadLimit: Int = 64, timerSlots: Int = 64,
    policy: KernelSchedulerPolicy = KernelSchedulerPolicy(), idleStates: [IdleState] = [],
    idleLatency: IdleLatencyPolicy = IdleLatencyPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0),
    frequencyPoints: [FrequencyPoint] = [], efficiencies: [Bool]? = nil,
    capacities: [UInt32]? = nil, energies: [UInt32]? = nil,
    cores: [UInt32]? = nil, vulnerableToSiblingLeak: [Bool]? = nil,
    jobs: [UInt64: UInt64] = [:], jobParents: [UInt64: UInt64] = [:],
    jobLimits: [UInt64: UInt64] = [:], activateFrequencyAtBoot: Bool = false
  ) {
    let clockSource = HostClockSource()
    self.clockSource = clockSource
    self.cpus = cpus
    cpuClusters = (0..<cpus).map { clusters?[$0] ?? 0 }
    self.threadLimit = threadLimit
    self.jobs = jobs
    self.jobParents = jobParents
    self.jobLimits = jobLimits
    self.idleStates = .allocate(capacity: idleStates.count)
    _ = unsafe self.idleStates.initialize(from: idleStates)
    self.idleLatency = idleLatency
    self.frequencyPoints = .allocate(capacity: frequencyPoints.count)
    _ = unsafe self.frequencyPoints.initialize(from: frequencyPoints)
    targetStorage = .allocate(capacity: cpus * SchedulerTargetMeter.storageWords)
    var meters: [SchedulerTargetMeter] = []
    for cpu in 0..<cpus {
      let start = unsafe targetStorage.baseAddress! + cpu * SchedulerTargetMeter.storageWords
      let storage = unsafe UnsafeMutableBufferPointer(
        start: start, count: SchedulerTargetMeter.storageWords)
      meters.append(SchedulerTargetMeter(storage: storage)!)
    }
    targetMeters = meters
    processors = (0..<cpus).map { _ in HostProcessor() }
    pendingFrequencyWrites = [[UInt64]](repeating: [], count: cpus)
    records = .allocate(capacity: threadLimit + 1)
    unsafe records.initialize(repeating: KernelSchedulerThread(), count: threadLimit + 1)
    clocks = .allocate(capacity: 1)
    unsafe clocks.initialize(to: SystemClocks(frequency: 1_000_000_000, counter: 0)!)
    let bytes = Scheduler.storageBytes(
      cpus: cpus, threadsPerCPU: threadLimit, timerSlots: timerSlots)!
    memory = .allocate(byteCount: bytes, alignment: 64)
    let described = (0..<cpus).map { cpu in
      KernelSchedulerCPU(
        cluster: clusters?[cpu] ?? 0, features: .max,
        capacity: capacities?[cpu] ?? 1_000, energy: energies?[cpu] ?? 1,
        efficiency: efficiencies?[cpu] ?? false,
        core: cores?[cpu] ?? UInt32(cpu), vulnerableToSiblingLeak: vulnerableToSiblingLeak?[cpu] ?? false)
    }
    scheduler = described.withUnsafeBufferPointer { described in
      unsafe Scheduler.compose(
        in: memory, cpus: described, clocks: UnsafePointer(clocks),
        threadsPerCPU: threadLimit, timerSlots: timerSlots, now: 0, policy: policy,
        machine: { cpu in
          SchedulerTargetMachine(
            machine: HostMachine(), clock: HostTargetClock(source: clockSource), meter: meters[cpu])
        })
    }!
    idle = (0..<cpus).map { HostContext(world: self, cpu: $0) }
    if activateFrequencyAtBoot {
      // Boot activation is platform work on the boot processor before the
      // scheduler is published. Give it that processor's context, then leave
      // the host test thread exactly as it was.
      let previous = Thread.current.threadDictionary["context"] as? HostContext
      idle[0].adopt()
      scheduler.activateFrequencyAtBoot(now: 0)
      if let previous {
        previous.adopt()
      } else {
        Thread.current.threadDictionary.removeObject(forKey: "context")
      }
    }
  }

  func ticks() -> UInt64 {
    clockSource.ticks()
  }

  /// Time the machine loses inside the scheduler: the next lookup of a
  /// thread's record takes this long, as a processor stolen by a hypervisor
  /// or stopped by firmware would make it.
  let stall = Atomic<UInt64>(0)
  /// Time the next processor lookup takes. The scheduler's preemption window
  /// opens before this lookup, so the time belongs to the measured window.
  let cpuLookupStall = Atomic<UInt64>(0)
  func takeStall() {
    let lost = stall.exchange(0, ordering: .relaxed)
    clockSource.add(lateness: lost)
  }
  func takeCPULookupStall() {
    let lost = cpuLookupStall.exchange(0, ordering: .relaxed)
    clockSource.add(lateness: lost)
  }
  /// Make the machine lose time where the caller is, as a hypervisor or
  /// firmware stop would, without taking any scheduler lock first.
  func loseTime(_ lost: UInt64) {
    clockSource.add(lateness: lost)
  }

  /// The windows the scheduler reported as over the bound of section 12.9.
  private var overBudget: [PreemptionWindow] = []
  var windowsOverBudget: [PreemptionWindow] {
    power.lock()
    defer { power.unlock() }
    return overBudget
  }
  func noteWindow(_ window: PreemptionWindow) {
    guard window.status == .exceeded else { return }
    power.lock()
    overBudget.append(window)
    power.unlock()
  }
  var countedOverBudget: UInt64 {
    (0..<cpus).reduce(0) { $0 + scheduler.processorCounts($1)!.disabledWindowsOverBudget }
  }

  func context(of thread: UInt64, on cpu: Int) -> HostContext {
    if thread == 0 { return idle[cpu] }
    guardContexts.lock()
    defer { guardContexts.unlock() }
    return threads[thread]!
  }

  /// Start every processor. The first creates thread 1 running `main` and
  /// then, like the others, has nothing of its own to do.
  func boot(_ main: @escaping @Sendable (HostWorld) -> Void) {
    for cpu in 0..<cpus {
      let context = idle[cpu]
      let host = Thread { [self] in
        context.adopt()
        if cpu == 0 { precondition(spawn(1, qos: SchedClass.interactive, main)) }
        scheduler.idle()
      }
      host.stackSize = 1 << 20
      host.start()
    }
  }

  private func host(_ thread: UInt64, _ body: @escaping @Sendable (HostWorld) -> Void) {
    let context = HostContext(world: self, cpu: 0)
    guardContexts.lock()
    threads[thread] = context
    guardContexts.unlock()
    let host = Thread { [self] in
      context.adopt()
      context.turn.wait()
      scheduler.threadStarted()
      body(self)
      context.exiting = true
      _ = scheduler.remove(thread)
      fatalError("a removed thread ran on")
    }
    host.stackSize = 1 << 20
    host.start()
  }

  /// Create a thread without making it runnable. Called from a context.
  @discardableResult
  func spawnSuspended(
    _ thread: UInt64, qos: UInt8, _ body: @escaping @Sendable (HostWorld) -> Void
  ) -> Bool {
    guard scheduler.create(thread: thread, qos: qos) else { return false }
    host(thread, body)
    return true
  }

  /// Create a thread and make it runnable. Called from a context.
  @discardableResult
  func spawn(_ thread: UInt64, qos: UInt8, _ body: @escaping @Sendable (HostWorld) -> Void) -> Bool {
    guard spawnSuspended(thread, qos: qos, body) else { return false }
    return scheduler.wake(thread)
  }

  /// Take the interrupts pending on the caller's processor, as hardware
  /// does when they are enabled.
  func deliver() {
    while true {
      let context = HostContext.current
      guard !context.masked else { return }
      let processor = processors[context.cpu]
      processor.wake.lock()
      let reschedule = processor.reschedule
      processor.reschedule = false
      let remoteCall = processor.remoteCall
      processor.remoteCall = false
      var timer = false
      if let deadline = processor.deadline, ticks() >= deadline {
        // The entry silences the timer.
        processor.deadline = nil
        timer = true
      }
      processor.wake.unlock()
      guard reschedule || timer || remoteCall else { return }
      context.masked = true
      if timer || reschedule {
        if timer { scheduler.timerInterrupt() }
        if reschedule { scheduler.rescheduleInterrupt() }
        scheduler.interruptThreadWork()
      }
      if remoteCall { remoteCallDrain?(context.cpu) }
      context.masked = false
    }
  }

  /// A preemption point of a thread that computes.
  func poll() {
    deliver()
    sched_yield()
  }

  /// Compute until `condition` holds; false when it does not within
  /// `seconds`.
  func spin(seconds: Double = 20, until condition: () -> Bool) -> Bool {
    let end = ticks() + UInt64(seconds * 1e9)
    while !condition() {
      if ticks() > end { return false }
      poll()
    }
    return true
  }

  var timerInterrupts: UInt64 {
    (0..<cpus).reduce(0) { $0 + scheduler.processorCounts($1)!.timerInterrupts }
  }

  /// Comparator programming calls the platform has received. Each sleeping
  /// thread's successful arm ends in one settlement and therefore one call,
  /// which lets timing tests prove a timer really entered the queue rather
  /// than inferring that from wall-clock progress on a loaded host.
  var timerDeadlinePrograms: UInt64 {
    var total: UInt64 = 0
    for processor in processors {
      processor.wake.lock()
      total += UInt64(processor.deadlinesSet)
      processor.wake.unlock()
    }
    return total
  }

  /// Wait for the test's threads, then stop the idle processors.
  func finish(seconds: Int = 60) -> Bool {
    let finished = done.wait(timeout: .now() + .seconds(seconds)) == .success
    for processor in processors {
      processor.wake.lock()
      processor.stopped = true
      processor.wake.broadcast()
      processor.wake.unlock()
    }
    return finished
  }
}

enum HostPlatform: KernelSchedulerPlatform {
  typealias Machine = SchedulerTargetMachine<HostMachine, HostTargetClock>

  static func counterTicks() -> UInt64 { HostContext.current.world.ticks() }

  static func maskInterrupts() -> UInt64 {
    let context = HostContext.current
    let was: UInt64 = context.masked ? 1 : 0
    context.masked = true
    return was
  }

  static func restoreInterrupts(_ state: UInt64) {
    if state == 0 { enableInterrupts() }
  }

  static func enableInterrupts() {
    let context = HostContext.current
    context.masked = false
    context.world.deliver()
  }

  static func currentCPU() -> Int {
    let context = HostContext.current
    context.world.takeCPULookupStall()
    return context.cpu
  }

  static func setDeadline(_ monotonic: UInt64?) -> Bool {
    let context = HostContext.current
    let processor = context.world.processors[context.cpu]
    processor.wake.lock()
    processor.deadline = monotonic
    processor.deadlinesSet += 1
    processor.wake.unlock()
    return true
  }

  static func sleepTimerQueueMutationOwned(
    on cpu: Int, queue: borrowing OneShotTimers
  ) -> Bool {
    HostContext.current.world.sleepTimerQueueOwnershipValid
      && queue.queueIdentity == kernelSchedulerSleepQueueIdentity(on: cpu)
      && queue.timerDomain == .monotonic && !queue.acceptsWakeSources
  }

  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {
    let context = HostContext.current
    context.world.noteContextSwitch(from: from, to: to, cpu: cpu)
    let next = context.world.context(of: to, on: cpu)
    next.cpu = cpu
    next.turn.signal()
    if context.exiting { Thread.exit() }
    context.turn.wait()
  }

  static func publishThreadWork(to cpu: Int) {
    HostContext.current.world.noteThreadWorkPublication(on: cpu)
  }

  static func sendReschedule(to cpu: Int) -> Bool {
    let world = HostContext.current.world
    world.noteRescheduleInterrupt(to: cpu)
    let processor = world.processors[cpu]
    processor.wake.lock()
    processor.reschedule = true
    processor.wake.signal()
    processor.wake.unlock()
    return true
  }

  static func sendRemoteCall(to cpu: Int) -> Bool {
    let world = HostContext.current.world
    guard cpu >= 0, cpu < world.cpus else { return false }
    let processor = world.processors[cpu]
    processor.wake.lock()
    processor.remoteCall = true
    processor.wake.signal()
    processor.wake.unlock()
    return true
  }

  static func quiesceDeepTimerComparatorOnOwner(_ cpu: Int) {
    let context = HostContext.current
    guard context.cpu == cpu else { fault(.machineCompositionInvalid) }
    context.world.noteDeepQuiescence(on: cpu)
    guard setDeadline(nil) else { fault(.timerRefused) }
  }

  static func directWaitExpired(_ thread: UInt64, on queue: inout KernelDirectCPU<HostPlatform>) {
    HostContext.current.world.directExpired?(thread, &queue)
  }

  static func spinHint() { sched_yield() }

  static func waitForInterrupt() {
    let context = HostContext.current
    let world = context.world
    let processor = world.processors[context.cpu]
    processor.wake.lock()
    while !processor.reschedule && !processor.remoteCall {
      if processor.stopped {
        processor.wake.unlock()
        Thread.exit()
      }
      guard let deadline = processor.deadline else {
        processor.wake.wait()
        continue
      }
      let now = world.ticks()
      if now >= deadline { break }
      _ = processor.wake.wait(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1e9))
    }
    processor.wake.unlock()
  }

  static func idleStates(on cpu: Int) -> UnsafeBufferPointer<IdleState> {
    unsafe UnsafeBufferPointer(HostContext.current.world.idleStates)
  }

  static var idleLatencyPolicy: IdleLatencyPolicy { HostContext.current.world.idleLatency }

  static func prepareIdleWait(on cpu: Int) {
    HostContext.current.world.noteIdlePreparation(on: cpu)
  }

  static func waitForInterrupt(plan: IdleGovernorPlan) {
    let context = HostContext.current
    context.world.noteIdle(plan, on: context.cpu)
    waitForInterrupt()
  }

  static func frequencyDomain(cluster: UInt32) -> KernelFrequencyDomain? {
    let points = unsafe HostContext.current.world.frequencyPoints
    guard !points.isEmpty else { return nil }
    return unsafe KernelFrequencyDomain(
      points: UnsafeBufferPointer(points),
      boost: FrequencyBoostPolicy(
        background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)!)
  }

  static func thermalCeilingHz(cluster: UInt32) -> UInt64 {
    HostContext.current.world.thermalCeilingHz
  }

  static func wakeEnergyEvaluation(
    cpu: Int, demandPpb: UInt32,
    thermalCeilingHzForCluster: (UInt32) -> UInt64
  ) -> SchedulerWakeEnergyEvaluation? {
    let world = HostContext.current.world
    let cluster = cpu >= 0 && cpu < world.cpuClusters.count ? world.cpuClusters[cpu] : 0
    world.noteWakeEnergyCeiling(thermalCeilingHzForCluster(cluster))
    return nil
  }

  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 {
    HostContext.current.world.workIntervalDemandPpb
  }

  static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    let context = HostContext.current
    context.world.noteRequest(cluster: cluster, hz: hz)
    guard !context.world.frequencyHardwareRefusing else { return nil }
    // This host model accepts the write synchronously on the requesting
    // CPU. Exact hardware evidence is therefore pending for that CPU even
    // though the coordinated cluster may deliver the frequency later.
    context.world.setPendingFrequencyWrite(on: context.cpu, hz: hz)
    return context.world.frequencyEffectiveAt(now: now)
  }

  static func applyPendingFrequency(on cpu: Int) -> UInt64? {
    HostContext.current.world.takePendingFrequencyWrite(on: cpu)
  }

  static func applyPendingFrequency(on cpu: Int, report: (UInt64) -> Void) {
    for hz in HostContext.current.world.takePendingFrequencyWrites(on: cpu) {
      report(hz)
    }
  }

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    let world = HostContext.current.world
    world.takeStall()
    guard thread >= 1, thread <= UInt64(world.threadLimit) else { return nil }
    return unsafe world.records + Int(thread)
  }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    let world = HostContext.current.world
    let job = world.jobs[thread] ?? 1
    let reservation = world.realtimePlacement(thread: thread, job: job)
    return SchedulerThreadPlacement(
      job: job, requiredFeatures: 0, demand: 0, jobUsedPpb: reservation.used,
      jobLimitPpb: reservation.limit, entitled: true)
  }

  static func transactDeadlineReservation(
    thread: UInt64, oldPpb: UInt64, newPpb: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome? {
    HostContext.current.world.transactRealtime(
      thread: thread, old: oldPpb, new: newPpb, mutation: mutation)
  }

  static func workIntervalThreadExited(_ thread: UInt64) {
    HostContext.current.world.noteWorkIntervalExit(thread)
  }

  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {
    HostContext.current.world.noteWindow(window)
  }

  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? {
    let world = HostContext.current.world
    guard cpu >= 0, cpu < world.cpus else { return nil }
    return world.targetMeters[cpu]
  }

  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("scheduler fault \(fault)")
  }
}
