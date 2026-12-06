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
struct HostTargetClock: SchedulerTargetClock {
  mutating func monotonicNow() -> UInt64 { HostContext.current.world.ticks() }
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
  var deadline: UInt64?
  var stopped = false
  var deadlinesSet = 0
}

final class HostWorld: @unchecked Sendable {
  typealias Scheduler = KernelScheduler<HostPlatform>

  let cpus: Int
  let threadLimit: Int
  let jobs: [UInt64: UInt64]
  let origin = DispatchTime.now().uptimeNanoseconds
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
  private var requests: [(cluster: UInt32, hz: UInt64)] = []
  private var pendingFrequencyWrites: [UInt64?]
  private var frequencyWrites: [(cpu: Int, hz: UInt64)] = []
  private var ceiling = UInt64.max
  private var intervalDemand = UInt32(0)
  private var intervalExits: [UInt64] = []
  private var vectorEnables: [(unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8)] = []
  private var measures: [SchedulerMeasure] = []
  private var enabledVectorUnits = UInt8.max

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
  var frequencyRequests: [(cluster: UInt32, hz: UInt64)] {
    power.lock()
    defer { power.unlock() }
    return requests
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
  /// would. The owning processor's next scheduler pass applies and observes
  /// it; none is consumed before then.
  func setPendingFrequencyWrite(on cpu: Int, hz: UInt64) {
    power.lock()
    pendingFrequencyWrites[cpu] = hz
    power.unlock()
  }

  func takePendingFrequencyWrite(on cpu: Int) -> UInt64? {
    power.lock()
    defer { power.unlock() }
    guard cpu >= 0, cpu < pendingFrequencyWrites.count else { return nil }
    let pending = pendingFrequencyWrites[cpu]
    pendingFrequencyWrites[cpu] = nil
    return pending
  }

  func noteFrequencyWrite(cpu: Int, hz: UInt64) {
    power.lock()
    frequencyWrites.append((cpu, hz))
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
    cores: [UInt32]? = nil, vulnerableToSiblingLeak: [Bool]? = nil,
    jobs: [UInt64: UInt64] = [:]
  ) {
    self.cpus = cpus
    self.threadLimit = threadLimit
    self.jobs = jobs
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
    pendingFrequencyWrites = [UInt64?](repeating: nil, count: cpus)
    records = .allocate(capacity: threadLimit + 1)
    unsafe records.initialize(repeating: KernelSchedulerThread(), count: threadLimit + 1)
    clocks = .allocate(capacity: 1)
    unsafe clocks.initialize(to: SystemClocks(frequency: 1_000_000_000, counter: 0)!)
    let bytes = Scheduler.storageBytes(
      cpus: cpus, threadsPerCPU: threadLimit, timerSlots: timerSlots)!
    memory = .allocate(byteCount: bytes, alignment: 64)
    let described = (0..<cpus).map { cpu in
      KernelSchedulerCPU(
        cluster: clusters?[cpu] ?? 0, features: .max, capacity: 1_000, energy: 1,
        efficiency: efficiencies?[cpu] ?? false,
        core: cores?[cpu] ?? UInt32(cpu), vulnerableToSiblingLeak: vulnerableToSiblingLeak?[cpu] ?? false)
    }
    scheduler = described.withUnsafeBufferPointer { described in
      unsafe Scheduler.compose(
        in: memory, cpus: described, clocks: UnsafePointer(clocks),
        threadsPerCPU: threadLimit, timerSlots: timerSlots, now: 0, policy: policy,
        machine: { cpu in
          SchedulerTargetMachine(
            machine: HostMachine(), clock: HostTargetClock(), meter: meters[cpu])
        })
    }!
    idle = (0..<cpus).map { HostContext(world: self, cpu: $0) }
  }

  func ticks() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds - origin + lateness.load(ordering: .relaxed)
  }

  /// Time the machine loses inside the scheduler: the next lookup of a
  /// thread's record takes this long, as a processor stolen by a hypervisor
  /// or stopped by firmware would make it.
  let stall = Atomic<UInt64>(0)
  /// Time the next processor lookup takes. The scheduler's preemption window
  /// opens before this lookup, so the time belongs to the measured window.
  let cpuLookupStall = Atomic<UInt64>(0)
  private let lateness = Atomic<UInt64>(0)
  func takeStall() {
    let lost = stall.exchange(0, ordering: .relaxed)
    if lost != 0 { lateness.add(lost, ordering: .relaxed) }
  }
  func takeCPULookupStall() {
    let lost = cpuLookupStall.exchange(0, ordering: .relaxed)
    if lost != 0 { lateness.add(lost, ordering: .relaxed) }
  }
  /// Make the machine lose time where the caller is, as a hypervisor or
  /// firmware stop would, without taking any scheduler lock first.
  func loseTime(_ lost: UInt64) {
    if lost != 0 { lateness.add(lost, ordering: .relaxed) }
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
      var timer = false
      if let deadline = processor.deadline, ticks() >= deadline {
        // The entry silences the timer.
        processor.deadline = nil
        timer = true
      }
      processor.wake.unlock()
      guard reschedule || timer else { return }
      context.masked = true
      if timer { scheduler.timerInterrupt() }
      if reschedule { scheduler.rescheduleInterrupt() }
      scheduler.interruptThreadWork()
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

  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {
    let context = HostContext.current
    let next = context.world.context(of: to, on: cpu)
    next.cpu = cpu
    next.turn.signal()
    if context.exiting { Thread.exit() }
    context.turn.wait()
  }

  static func sendReschedule(to cpu: Int) -> Bool {
    let processor = HostContext.current.world.processors[cpu]
    processor.wake.lock()
    processor.reschedule = true
    processor.wake.signal()
    processor.wake.unlock()
    return true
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
    while !processor.reschedule {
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

  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 {
    HostContext.current.world.workIntervalDemandPpb
  }

  static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    HostContext.current.world.noteRequest(cluster: cluster, hz: hz)
    return now
  }

  static func applyPendingFrequency(on cpu: Int) -> UInt64? {
    HostContext.current.world.takePendingFrequencyWrite(on: cpu)
  }

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    let world = HostContext.current.world
    world.takeStall()
    guard thread >= 1, thread <= UInt64(world.threadLimit) else { return nil }
    return unsafe world.records + Int(thread)
  }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: HostContext.current.world.jobs[thread] ?? 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: UInt64(HostContext.current.world.cpus) * 1_000_000_000, entitled: true)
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
