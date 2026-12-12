import KCore
import TarwinSched
import TarwinSchedEnergy
import TarwinSchedKernel
import TarwinTime
import TarwinTimeDeep

// `KernelScheduler` is generic over its platform, so compiling the module
// alone proves nothing about the code a kernel gets. This instantiates
// every operation over a platform whose boundary is external symbols, which
// `check-embedded.sh` compiles with heap allocation disabled. It is not
// linked or run.

struct CheckMachine: SchedulerMachine {
  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

@_extern(c, "check_counter") func checkCounter() -> UInt64
@_extern(c, "check_mask") func checkMask() -> UInt64
@_extern(c, "check_restore") func checkRestore(_ state: UInt64)
@_extern(c, "check_cpu") func checkCPU() -> Int
@_extern(c, "check_deadline") func checkDeadline(_ set: Bool, _ deadline: UInt64) -> Bool
@_extern(c, "check_switch") func checkSwitch(_ from: UInt64, _ to: UInt64, _ cpu: Int)
@_extern(c, "check_reschedule") func checkReschedule(_ cpu: Int) -> Bool
@_extern(c, "check_remote_call") func checkRemoteCall(_ cpu: Int) -> Bool
@_extern(c, "check_pause") func checkPause()
@_extern(c, "check_record") func checkRecord(_ thread: UInt64) -> UnsafeMutableRawPointer?
@_extern(c, "check_reservation_validate") func checkReservationValidate(
  _ thread: UInt64, _ old: UInt64, _ new: UInt64
) -> Bool
@_extern(c, "check_reservation_commit") func checkReservationCommit(
  _ thread: UInt64, _ old: UInt64, _ new: UInt64
)
@_extern(c, "check_fault") func checkFault(_ fault: UInt8)

enum CheckPlatform: KernelSchedulerPlatform {
  typealias Machine = CheckMachine
  static func counterTicks() -> UInt64 { checkCounter() }
  static func maskInterrupts() -> UInt64 { checkMask() }
  static func restoreInterrupts(_ state: UInt64) { checkRestore(state) }
  static func enableInterrupts() { checkRestore(0) }
  static func currentCPU() -> Int { checkCPU() }
  static func setDeadline(_ monotonic: UInt64?) -> Bool {
    checkDeadline(monotonic != nil, monotonic ?? 0)
  }
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) { checkSwitch(from, to, cpu) }
  static func sendReschedule(to cpu: Int) -> Bool { checkReschedule(cpu) }
  static func sendRemoteCall(to cpu: Int) -> Bool { checkRemoteCall(cpu) }
  static func quiesceDeepTimerComparatorOnOwner(_ cpu: Int) {
    _ = checkDeadline(false, 0)
  }
  static func spinHint() { checkPause() }
  static func waitForInterrupt() { checkPause() }
  // Invariant: The external boundary returns the address of the thread's
  // scheduler record, or nothing.
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    unsafe checkRecord(thread)?.assumingMemoryBound(to: KernelSchedulerThread.self)
  }
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0, jobLimitPpb: 0, entitled: false)
  }

  // The validation and commit symbols are the external job owner's serialized
  // transaction in a real kernel. This instance is never linked or run; it
  // exists so the embedded compiler instantiates the closure-crossing path a
  // real platform must be able to compile without allocation.
  static func transactDeadlineReservation(
    thread: UInt64, oldPpb: UInt64, newPpb: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome? {
    guard checkReservationValidate(thread, oldPpb, newPpb) else { return nil }
    let result = mutation()
    if result.commit { checkReservationCommit(thread, oldPpb, newPpb) }
    return result.outcome
  }

  static func fault(_ fault: KernelSchedulerFault) -> Never {
    checkFault(fault.rawValue)
    while true { checkPause() }
  }
}

struct CheckDeepHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  mutating func readCounter() -> UInt64 { counter }
  mutating func programDeadline(_ counter: UInt64) -> Bool { checkDeadline(true, counter) }
  mutating func cancelDeadline() { _ = checkDeadline(false, 0) }
}

// Instantiate the deep timer composition over the same external hardware
// boundary; kernels using a deadline center cannot leave this generic helper
// uncompiled until link time.
public func checkDeepSchedulerWakeInstance(
  _ lane: UnsafeMutablePointer<DeepTimerLane>, _ source: DeepDeadlineKey,
  _ wake: SchedulerWakeProgramming, _ clocks: UnsafePointer<SystemClocks>
) -> UInt64 {
  var hardware = CheckDeepHardware()
  switch unsafe programKernelSchedulerWake(
    lane: &lane.pointee, source: source, schedulerWake: wake,
    clock: clocks.pointee, hardware: &hardware)
  {
  case .programmed(let deadline): return deadline ?? 0
  case .unavailable: return UInt64.max - 1
  case .refused: return UInt64.max
  }
}

// Instantiate the split comparator-interrupt boundary over the same fixed
// output storage contract a kernel interrupt entry uses.
public func checkDeepSchedulerInterruptInstance(
  _ lane: UnsafeMutablePointer<DeepTimerLane>, _ source: DeepDeadlineKey,
  _ clocks: UnsafePointer<SystemClocks>, _ output: UnsafeMutablePointer<DeepTimerExpiration>,
  _ outputCount: Int
) -> UInt64 {
  var hardware = CheckDeepHardware()
  let expirations = unsafe UnsafeMutableBufferPointer(start: output, count: outputCount)
  guard
    let begin = unsafe beginKernelSchedulerComparatorInterrupt(
      lane: &lane.pointee, schedulerSource: source, clock: clocks.pointee,
      hardware: &hardware, into: expirations)
  else { return .max }
  var seen = UInt64(begin.batch.drained)
  if begin.schedulerWorkDue {
    seen &+= 1
    if unsafe publishKernelSchedulerWake(
      lane: &lane.pointee, source: source, schedulerWake: .none)
    {
      seen &+= 1
    }
  }
  let end = unsafe finishKernelSchedulerComparatorInterrupt(
    lane: &lane.pointee, clock: clocks.pointee, hardware: &hardware)
  switch end.update {
  case .idle(let cancelled, let uncertain):
    if cancelled { seen &+= 1 }
    if uncertain { seen &+= 2 }
  case .fireNow:
    seen &+= 4
  case .armed(let counter, let changed, let uncertain):
    seen &+= counter
    if changed { seen &+= 1 }
    if uncertain { seen &+= 2 }
  case .unavailable, .clockUnreadable:
    seen &+= 8
  case .programmingRefused:
    seen &+= 16
  }
  return seen
}

// Instantiate the pinned per-CPU remote-call queues a hotplug composition
// uses for owner-local deep-comparator quiescence. The external send and
// disarm hooks are compile-only stand-ins; what matters is that posting,
// bounded transport retry, retirement polling and owner interrupt dispatch
// are all allocation-free freestanding code on every target.
public func checkDeepTimerRemoteCallInstance(
  _ queueMemory: UnsafeMutablePointer<KernelRemoteCallQueue>,
  _ callMemory: UnsafeMutablePointer<KernelRemoteCall>, _ cpuCount: Int
) -> UInt64 {
  let queues = unsafe UnsafeMutableBufferPointer(start: queueMemory, count: cpuCount)
  let calls = unsafe UnsafeMutableBufferPointer(start: callMemory, count: cpuCount)
  guard cpuCount > 0,
    let remoteCalls = unsafe KernelSchedulerDeepTimerRemoteCalls<CheckPlatform>(
      initializingQueues: queues, quiesceCalls: calls)
  else { return 0 }
  var seen = UInt64(remoteCalls.cpuCount)
  if remoteCalls.hasPendingCalls(on: 0) == false { seen &+= 1 }
  if remoteCalls.postQuiescence(on: -1) == .unavailable { seen &+= 2 }
  switch remoteCalls.postQuiescence(on: 0) {
  case .queued(let interruptTarget):
    seen &+= interruptTarget ? 4 : 8
  case .busy:
    seen &+= 16
  case .unavailable:
    seen &+= 32
  }
  if remoteCalls.sendQuiescenceInterrupt(on: 0) { seen &+= 64 }
  if remoteCalls.quiesced(on: 0) { seen &+= 128 }
  seen &+= UInt64(remoteCalls.interrupt(on: 0))
  var waitTicks = UInt64(0)
  var waitSent = false
  switch remoteCalls.waitForQuiescence(
    on: 0, interruptPolicy: .firstEmptyOnly, timeoutTicks: 1,
    now: { waitTicks },
    send: { _ in
      waitSent = true
      return true
    },
    spin: { waitTicks &+= 1 })
  {
  case .quiesced: seen &+= 256
  case .unavailable: seen &+= 512
  case .transportRefused: seen &+= 1_024
  case .expired: seen &+= 2_048
  }
  if waitSent { seen &+= 4_096 }
  return seen
}

// Instantiate the scheduler source-registration helper itself; a composition
// uses it once per CPU while laying out its lane.
public func checkDeepSchedulerSourceRegistration(
  _ lane: UnsafeMutablePointer<DeepTimerLane>, _ token: UInt64
) -> UInt64 {
  unsafe registerKernelSchedulerDeadlineSource(lane: &lane.pointee, token: token) != nil ? 1 : 0
}

// Instantiate the identity-carrying registration, validation and publication
// forms. The value is compile evidence only; the bit pattern merely keeps the
// result dependent on every operation.
public func checkDeepSchedulerIdentityBindingInstance(
  _ lane: UnsafeMutablePointer<DeepTimerLane>, _ cpu: Int,
  _ clocks: UnsafePointer<SystemClocks>
) -> UInt64 {
  guard let binding = unsafe registerKernelSchedulerDeadlineSource(lane: &lane.pointee, cpu: cpu)
  else { return 0 }
  var seen = binding.token
  if unsafe binding.isValid(in: lane.pointee) { seen &+= 1 }
  var hardware = CheckDeepHardware()
  if unsafe publishKernelSchedulerWake(
    lane: &lane.pointee, binding: binding, schedulerWake: .atMonotonic(40))
  {
    seen &+= 2
  }
  switch unsafe programKernelSchedulerWake(
    lane: &lane.pointee, binding: binding, schedulerWake: .none,
    clock: clocks.pointee, hardware: &hardware)
  {
  case .programmed(let deadline): seen &+= deadline ?? 4
  case .unavailable: seen &+= 8
  case .refused: seen &+= 16
  }
  if let revalidated = unsafe KernelSchedulerDeepDeadlineBinding(
    cpu: cpu, key: binding.key, lane: lane.pointee),
    revalidated.token == kernelSchedulerDeepDeadlineToken(on: cpu)
  {
    seen &+= 32
  }
  let remote = unsafe publishKernelSchedulerWakeAndRemoteNeed(
    lane: &lane.pointee, binding: binding, schedulerWake: .atMonotonic(80),
    clock: clocks.pointee, counter: checkCounter())
  if remote.mutation { seen &+= 64 }
  if let need = remote.need {
    if need.uncertain { seen &+= 128 }
    switch need.action {
    case .none: break
    case .program(let counter): seen &+= counter
    case .reprogramEarlier(let counter, let programmed): seen &+= counter &+ programmed
    case .drainNow: seen &+= 256
    case .conversionUnavailable(let boot): seen &+= boot
    case .clockUnreadable: seen &+= 512
    }
  }
  var incompleteEvacuation = KernelSchedulerEvacuation()
  incompleteEvacuation.scanIncomplete = true
  let gatedRefusal = unsafe withdrawEvacuatedKernelSchedulerDeadlineSourceAndReplan(
    lane: &lane.pointee, binding: binding, evacuation: incompleteEvacuation,
    clock: clocks.pointee, hardware: &hardware)
  if gatedRefusal.mutation { seen &+= 1_024 }
  if kernelSchedulerEvacuationEmptiedProcessor(incompleteEvacuation) { seen &+= 2_048 }
  var evacuationProgress = KernelSchedulerEvacuationProgress(cpu: cpu)
  var drainedPass = KernelSchedulerEvacuation()
  drainedPass.migratedTimers = 1
  drainedPass.remainingTimers = 2
  if evacuationProgress.absorbPass(drainedPass) == .timerDrainRequired { seen &+= 65_536 }
  let emptyPass = KernelSchedulerEvacuation()
  if evacuationProgress.absorbPass(emptyPass) == .complete,
    evacuationProgress.processorEmpty
  {
    seen &+= 131_072
  }
  let withdrawn = unsafe withdrawKernelSchedulerDeadlineSourceAndReplanInterrupts(
    lane: &lane.pointee, binding: binding, clock: clocks.pointee, hardware: &hardware,
    mask: { checkMask() }, restore: { checkRestore($0) })
  if withdrawn.mutation { seen &+= 4_096 }
  if withdrawn.comparator != nil { seen &+= 8_192 }
  if let replacement = unsafe restoreKernelSchedulerDeadlineSourceAfterHardwareLoss(
    lane: &lane.pointee, cpu: cpu)
  {
    let emptyEvacuation = KernelSchedulerEvacuation()
    let remoteWithdrawal = unsafe withdrawEvacuatedKernelSchedulerDeadlineSourceAndRemoteNeed(
      lane: &lane.pointee, binding: replacement, evacuation: emptyEvacuation,
      clock: clocks.pointee, counter: checkCounter())
    if remoteWithdrawal.mutation { seen &+= 16_384 }
    if remoteWithdrawal.need?.requiresKick == true { seen &+= 32_768 }
  }
  return seen
}

// Instantiate the production two-source scheduler deep composition. The
// execution and exact sleep-queue registrations must remain separate in
// freestanding code so typed system-clock ownership is not erased by the
// direct-comparator convenience path.
public func checkDeepSchedulerSplitSourcesInstance(
  _ lane: UnsafeMutablePointer<DeepTimerLane>, _ cpu: Int,
  _ clocks: UnsafePointer<SystemClocks>, _ queue: UnsafeMutablePointer<OneShotTimers>,
  _ output: UnsafeMutablePointer<DeepTimerExpiration>,
  _ outputCount: Int
) -> UInt64 {
  guard let execution = unsafe registerKernelSchedulerDeadlineSource(lane: &lane.pointee, cpu: cpu),
    let sleepTimer = unsafe registerKernelSchedulerSleepTimerDeadlineSource(
      lane: &lane.pointee, cpu: cpu)
  else { return 0 }
  let sources = KernelSchedulerDeepDeadlineSources(
    execution: execution, sleepTimer: sleepTimer)
  var seen = execution.token &+ sleepTimer.queueIdentity
  if unsafe sources.isValid(in: lane.pointee) { seen &+= 1 }
  let wake = KernelSchedulerWakeSources(
    execution: .atMonotonic(80), sleepTimers: .atMonotonic(120))
  if wake.combined == .atMonotonic(80) { seen &+= 2 }
  var hardware = CheckDeepHardware()
  switch unsafe programKernelSchedulerWakeSources(
    lane: &lane.pointee, sources: sources, schedulerWake: wake,
    clock: clocks.pointee, hardware: &hardware)
  {
  case .programmed(let deadline): seen &+= deadline ?? 4
  case .unavailable: seen &+= 8
  case .refused: seen &+= 16
  }
  let expirations = unsafe UnsafeMutableBufferPointer(start: output, count: outputCount)
  if let begin = unsafe beginKernelSchedulerComparatorInterrupt(
    lane: &lane.pointee, sources: sources, clock: clocks.pointee,
    hardware: &hardware, into: expirations)
  {
    seen &+= UInt64(begin.batch.drained)
    if begin.schedulerWorkDue { seen &+= 32 }
  }
  if unsafe publishKernelSchedulerWakeSources(
    lane: &lane.pointee, sources: sources,
    schedulerWake: KernelSchedulerWakeSources(execution: .none, sleepTimers: .none))
  {
    seen &+= 64
  }
  let end = unsafe finishKernelSchedulerComparatorInterrupt(
    lane: &lane.pointee, clock: clocks.pointee, hardware: &hardware)
  switch end.wake {
  case .programmed(let deadline): seen &+= deadline ?? 128
  case .unavailable: seen &+= 256
  case .refused: seen &+= 512
  }

  let armed = unsafe sleepTimer.armAndReplan(
    queue: &queue.pointee, into: &lane.pointee,
    deadline: 100, clock: clocks.pointee, counter: 0, hardware: &hardware,
    tolerance: .strict, cookie: 1)
  if let timer = armed.mutation {
    seen &+= 1_024
    let cancelled = unsafe sleepTimer.cancelAndRemoteNeed(
      queue: &queue.pointee, into: &lane.pointee,
      timer, clock: clocks.pointee, counter: 0)
    if cancelled.mutation { seen &+= 2_048 }
    if cancelled.need?.requiresKick ?? false { seen &+= 4_096 }
  }
  var timerExpiration = TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)
  let drained = unsafe withUnsafeMutablePointer(to: &timerExpiration) { expirationPointer in
    let expirations = UnsafeMutableBufferPointer(start: expirationPointer, count: 1)
    return unsafe sleepTimer.takeExpirationBatchAndPublish(
      queue: &queue.pointee, into: &lane.pointee,
      clock: clocks.pointee, counter: 0, output: expirations)
  }
  if drained != nil { seen &+= 8_192 }
  return seen
}

// Instantiate bounded exact sleep-queue ownership transfer and its fixed
// key-remap evidence. Hotplug uses the same storage shape whether the
// platform composes direct comparators or typed deep system-clock migration.
public func checkSleepTimerMigrationInstance(
  _ sourceQueue: UnsafeMutablePointer<OneShotTimers>,
  _ destinationQueue: UnsafeMutablePointer<OneShotTimers>,
  _ output: UnsafeMutablePointer<DeepTimerMigrationEntry>, _ outputCount: Int
) -> UInt64 {
  let entries = unsafe UnsafeMutableBufferPointer(start: output, count: outputCount)
  let migration = unsafe migrateKernelSchedulerSleepTimerQueueBatchDirect(
    from: 0, to: 1, sourceQueue: &sourceQueue.pointee,
    destinationQueue: &destinationQueue.pointee, output: entries)
  var seen = UInt64(migration.batch.moved)
  seen &+= UInt64(migration.batch.remaining) &<< 8
  if migration.batch.refused { seen &+= 1 << 16 }
  if migration.sourceNeed == nil { seen &+= 1 << 17 }
  if migration.destinationNeed == nil { seen &+= 1 << 18 }
  if outputCount != 0 {
    seen &+= unsafe output.pointee.cookie
    if unsafe output.pointee.domain == .monotonic { seen &+= 1 << 19 }
  }
  return seen
}

// Instantiate the scheduler-owned typed system-clock migration policy. This
// is the form hosted and target platform adapters share, so the embedded
// compiler must prove both the destination-owner comparator repair branch
// and foreign-owner evidence branch without allocation or runtime support.
public func checkDeepSleepTimerMigrationInstance(
  _ sourceLane: UnsafeMutablePointer<DeepTimerLane>,
  _ destinationLane: UnsafeMutablePointer<DeepTimerLane>,
  _ sourceQueue: UnsafeMutablePointer<OneShotTimers>,
  _ destinationQueue: UnsafeMutablePointer<OneShotTimers>,
  _ output: UnsafeMutablePointer<DeepTimerMigrationEntry>, _ outputCount: Int,
  _ executingCPU: Int, _ clocks: UnsafePointer<SystemClocks>
) -> UInt64 {
  guard let source = unsafe registerKernelSchedulerSleepTimerDeadlineSource(
    lane: &sourceLane.pointee, cpu: 0),
    let destination = unsafe registerKernelSchedulerSleepTimerDeadlineSource(
      lane: &destinationLane.pointee, cpu: 1)
  else { return 0 }
  var hardware = CheckDeepHardware()
  let entries = unsafe UnsafeMutableBufferPointer(start: output, count: outputCount)
  let migration = unsafe migrateKernelSchedulerSleepTimerQueueBatch(
    from: 0, to: 1, sourceQueue: &sourceQueue.pointee,
    destinationQueue: &destinationQueue.pointee,
    sourceLane: &sourceLane.pointee, destinationLane: &destinationLane.pointee,
    sourceKey: source.key, destinationKey: destination.key,
    executingCPU: executingCPU, clock: clocks.pointee, counter: checkCounter(),
    hardware: &hardware, output: entries)
  var seen = UInt64(migration.batch.moved)
  seen &+= UInt64(migration.batch.remaining) &<< 8
  if migration.batch.refused { seen &+= 1 << 16 }
  if migration.sourceNeed?.requiresKick == true { seen &+= 1 << 17 }
  if migration.destinationNeed?.requiresKick == true { seen &+= 1 << 18 }
  return seen
}

// Instantiate the pinned energy-boot composition and every accessor a kernel
// boot uses. All storage is caller supplied exactly as in the kernel; the
// function is compiled, never run, so nil and zero are only a control-flow
// witness for the embedded compiler.
// Invariant: The caller passes buffers under `KernelEnergyBootComposition`'s
// count and pinning contract; they are passed on unchanged.
public func checkEnergyBootCompositionInstance(
  _ machine: UnsafePointer<KernelSchedulerCPU>,
  _ energy: UnsafePointer<EnergyPlacementCPU>,
  _ states: UnsafePointer<CPUPerformanceState>, _ stateCount: Int,
  _ domains: UnsafePointer<ClusterFrequencyDomain>, _ domainCount: Int,
  _ points: UnsafePointer<FrequencyPoint>, _ pointCount: Int,
  _ boost: FrequencyBoostPolicy,
  _ output: UnsafeMutablePointer<KernelSchedulerCPU>,
  _ keys: UnsafeMutablePointer<EnergyPlacementClassKey>,
  _ classOf: UnsafeMutablePointer<UInt16>,
  _ members: UnsafeMutablePointer<UInt16>,
  _ offsets: UnsafeMutablePointer<UInt32>,
  _ counts: UnsafeMutablePointer<UInt32>,
  _ representatives: UnsafeMutablePointer<UInt16>, _ cpuCount: Int
) -> UInt64 {
  let machineBuffer = unsafe UnsafeBufferPointer(start: machine, count: cpuCount)
  let energyBuffer = unsafe UnsafeBufferPointer(start: energy, count: cpuCount)
  let stateBuffer = unsafe UnsafeBufferPointer(start: states, count: stateCount)
  let domainBuffer = unsafe UnsafeBufferPointer(start: domains, count: domainCount)
  let pointBuffer = unsafe UnsafeBufferPointer(start: points, count: pointCount)
  let outputBuffer = unsafe UnsafeMutableBufferPointer(start: output, count: cpuCount)
  let keyBuffer = unsafe UnsafeMutableBufferPointer(start: keys, count: cpuCount)
  let classBuffer = unsafe UnsafeMutableBufferPointer(start: classOf, count: cpuCount)
  let memberBuffer = unsafe UnsafeMutableBufferPointer(start: members, count: cpuCount)
  let offsetBuffer = unsafe UnsafeMutableBufferPointer(start: offsets, count: cpuCount)
  let countBuffer = unsafe UnsafeMutableBufferPointer(start: counts, count: cpuCount)
  let representativeBuffer = unsafe UnsafeMutableBufferPointer(start: representatives, count: cpuCount)
  guard let composition = unsafe KernelEnergyBootComposition(
    machineCPUs: machineBuffer, energyCPUs: energyBuffer, states: stateBuffer,
    domains: domainBuffer, points: pointBuffer, boost: boost,
    schedulerCPUStorage: outputBuffer, classificationKeys: keyBuffer,
    classOfCPU: classBuffer, members: memberBuffer, memberOffsets: offsetBuffer,
    memberCounts: countBuffer, representativeOfClass: representativeBuffer)
  else { return 0 }

  var seen = UInt64(composition.placementClasses.cpuCount)
  seen &+= UInt64(composition.placementClasses.classCount)
  if let classID = composition.placementClasses.placementClass(ofCPU: 0) {
    seen &+= UInt64(classID)
    if let representative = composition.placementClasses.representative(ofClass: classID) {
      seen &+= UInt64(representative)
    }
    if let slice = unsafe composition.placementClasses.members(ofClass: classID) {
      seen &+= UInt64(slice.count)
    }
  }
  if unsafe composition.placementClasses.matchesSchedulerCPUs(composition.schedulerCPUs) {
    seen &+= 1
  }
  if let classified = composition.placementClasses.schedulerCPU(
    unsafe machineBuffer[0], at: 0)
  {
    seen &+= UInt64(classified.energyPlacementClass)
  }
  if let domain = composition.tables.frequencyDomain(cluster: 0) {
    seen &+= UInt64(unsafe domain.points.count)
  }
  if let evaluation = composition.tables.wakeEvaluation(
    cpu: 0, demandPpb: 0, thermalCeilingHz: { _ in .max })
  {
    seen &+= UInt64(evaluation.machineCapacityPpb)
  }
  return seen
}

// Instantiate the kernel-port energy machine factory over the check platform.
// This is where a real kernel proves the generic composition can be compiled
// freestanding with no hidden allocation: the clock, account run book memory,
// model storage and inner machine boundary are all caller pinned.
// Invariant: The caller passes clock, model and run-book storage under the
// contracts of `SystemClocks`, `SchedulerCPUEnergyAccountingModel` and
// `SchedulerEnergyRunBook`; the function only forwards those pinned storage
// facts and never takes ownership.
public func checkKernelEnergyMachineInstance(
  _ clocks: UnsafePointer<SystemClocks>,
  _ energyMemory: UnsafeMutableRawPointer, _ energyBytes: Int,
  _ accountCount: Int, _ cpuCount: Int,
  _ energyPoints: UnsafePointer<SchedulerCPUEnergyPoint>, _ pointCount: Int,
  _ energyRanges: UnsafePointer<SchedulerCPUEnergyRange>
) -> UInt64 {
  let pointBuffer = unsafe UnsafeBufferPointer(start: energyPoints, count: pointCount)
  let rangeBuffer = unsafe UnsafeBufferPointer(start: energyRanges, count: cpuCount)
  guard let model = unsafe SchedulerCPUEnergyAccountingModel(
    points: pointBuffer, ranges: rangeBuffer),
    let needed = SchedulerEnergyRunBook.byteCount(
      accountCount: accountCount, cpuCount: cpuCount),
    energyBytes >= needed,
    let runs = unsafe SchedulerEnergyRunBook(
      id: 1,
      memory: UnsafeMutableRawBufferPointer(start: energyMemory, count: needed),
      accountCount: accountCount, cpuCount: cpuCount)
  else { return 0 }

  var machine = unsafe makeKernelSchedulerEnergyMachine(
    platform: CheckPlatform.self, machine: CheckMachine(), cpu: 0,
    clocks: clocks, runs: runs, model: model)
  machine.beginCPUAccounting(executing: 1, charging: 1)
  machine.frequencyWriteAccepted(cpu: 0, hz: 1)
  machine.settleEnergy()
  machine.endCPUAccounting(executing: 1, charging: 1)
  return machine.energyAccountingFailed ? 0 : 1
}

// Instantiate scheduler-lock-serialized battery-owner sampling in the same
// freestanding profile. A real composition gives the scheduler and owner the
// same run book; this compile witness keeps construction independent because
// the functions are never linked or run, while still proving the generic
// portal, owner mutation and lock-held page closure need no heap allocation.
// Invariant: all memory and pinned tables follow `KernelScheduler.compose`,
// `SchedulerEnergyRunBook` and `SchedulerEnergyAccountOwner`; the function is
// compile evidence only and does not run.
public func checkKernelEnergyOwnerPortalInstance(
  _ schedulerMemory: UnsafeMutableRawPointer, _ schedulerBytes: Int,
  _ cpus: UnsafePointer<KernelSchedulerCPU>, _ cpuCount: Int,
  _ clocks: UnsafePointer<SystemClocks>,
  _ energyMemory: UnsafeMutableRawPointer, _ energyBytes: Int,
  _ ownerAccounts: UnsafeMutablePointer<SchedulerEnergyOwnerAccountSlot>, _ accountCount: Int
) -> UInt64 {
  guard let scheduler = unsafe KernelScheduler<CheckPlatform>.compose(
    in: UnsafeMutableRawBufferPointer(start: schedulerMemory, count: schedulerBytes),
    cpus: UnsafeBufferPointer(start: cpus, count: cpuCount), clocks: clocks,
    threadsPerCPU: 4, timerSlots: 2, now: 0, machine: { _ in CheckMachine() }),
    let needed = SchedulerEnergyRunBook.byteCount(accountCount: accountCount, cpuCount: cpuCount),
    energyBytes >= needed,
    let runs = unsafe SchedulerEnergyRunBook(
      id: 7, memory: UnsafeMutableRawBufferPointer(start: energyMemory, count: needed),
      accountCount: accountCount, cpuCount: cpuCount)
  else { return 0 }
  let accounts = unsafe UnsafeMutableBufferPointer(start: ownerAccounts, count: accountCount)
  let counters = unsafe UnsafeMutableBufferPointer<SchedulerEnergyCounterSlot>(start: nil, count: 0)
  guard var owner = unsafe SchedulerEnergyAccountOwner(
    id: 7, accounts: accounts, counters: counters, runs: runs),
    let account = owner.openProcess(at: 0)
  else { return 0 }
  var seen = UInt64(owner.activeAccountCount)
  if let sample = scheduler.sampleEnergyAccount(account, from: &owner) {
    seen &+= sample.usage.runtimeNs &+ (sample.unavailable ? 1 : 0)
  }
  if let end = scheduler.energyAccountPage(from: &owner, after: 0, limit: 1, yield: { report in
    seen &+= UInt64(report.processSlot) &+ report.usage.runtimeNs
  }) {
    seen &+= end
  }
  if let final = owner.close(account) { seen &+= final.runtimeNs }
  return seen
}

// Invariant: The caller passes memory, processor descriptions and a clock
// under `KernelScheduler.compose`'s contract; they are passed on unchanged.
public func checkSchedulerInstance(
  _ memory: UnsafeMutableRawPointer, _ bytes: Int,
  _ cpus: UnsafePointer<KernelSchedulerCPU>, _ count: Int, _ clocks: UnsafePointer<SystemClocks>,
  _ meterMemory: UnsafeMutableRawPointer, _ meterBytes: Int
) -> UInt64 {
  guard
    let scheduler = unsafe KernelScheduler<CheckPlatform>.compose(
      in: UnsafeMutableRawBufferPointer(start: memory, count: bytes),
      cpus: UnsafeBufferPointer(start: cpus, count: count), clocks: clocks,
      threadsPerCPU: 4_096, timerSlots: 256, now: 0, machine: { _ in CheckMachine() })
  else { return 0 }
  let meterWordCount = meterBytes / MemoryLayout<UInt64>.stride
  let meterStorage = unsafe UnsafeMutableBufferPointer(
    start: unsafe meterMemory.assumingMemoryBound(to: UInt64.self), count: meterWordCount)
  guard meterWordCount >= SchedulerTargetMeter.storageWords,
    let aggregateMeter = unsafe SchedulerTargetMeter(storage: meterStorage)
  else { return 0 }
  var seen: UInt64 = 0
  // Fixed frequency topology is activated before the scheduler is shared;
  // compiling this call is what keeps the boot scan itself allocation-free.
  scheduler.activateFrequencyAtBoot(now: 0)
  if scheduler.create(thread: 1, qos: SchedClass.normal) { seen += 1 }
  if case .admitted = scheduler.createDeadline(
    thread: 2, budget: 1_000_000, period: 10_000_000, deadline: 10_000_000)
  {
    seen += 1
  }
  if scheduler.wake(1) { seen += 1 }
  scheduler.yield()
  if scheduler.park() { seen += 1 }
  if scheduler.sleep(until: 1, tolerance: .strict) == .deadline { seen += 1 }
  if scheduler.sleep(until: 1) == .deadline { seen += 1 }
  if scheduler.block(1) { seen += 1 }
  if scheduler.stopAtUserReturn(1) { seen += 1 }
  if scheduler.isStoppedAtUserReturn(1) == true { seen += 1 }
  if scheduler.releaseFromUserReturnStop(1) { seen += 1 }
  if scheduler.isStoppedAtUserReturn(1) == false { seen += 1 }
  if case .reclassified = scheduler.reclassify(1, qos: SchedClass.background) { seen += 1 }
  if case .reclassified = scheduler.reclassifyDeadline(
    1, budget: 1_000_000, period: 10_000_000, deadline: 10_000_000)
  {
    seen += 1
  }
  if case .reclassified = scheduler.setPriorityAndSlice(1, priority: 0, slice: 1_000_000) {
    seen += 1
  }
  if scheduler.extendedVectorFirstUse(.sve, thread: 1) == .enabled { seen += 1 }
  seen += scheduler.serviceTime(1) ?? 0
  seen += UInt64(scheduler.resident(of: 1) ?? 0)
  if scheduler.setOnline(0, true) { seen += 1 }
  var scan: UInt64 = 0
  withUnsafeMutablePointer(to: &scan) { start in
    let threads = unsafe UnsafeMutableBufferPointer(start: start, count: 1)
    if scheduler.setOnline(0, false),
      let evacuation = unsafe scheduler.evacuateOffline(0, threads: threads)
    {
      seen += UInt64(evacuation.migratedThreads)
      seen += UInt64(evacuation.migratedTimers)
      if let withdrawal = scheduler.withdrawEvacuatedOfflineDeepDeadline(
        0, evacuation: evacuation)
      {
        seen += withdrawal.mutation ? 2 : 1
      }
      if scheduler.restoreOfflineDeepDeadline(0) != nil { seen += 1 }
      switch scheduler.restoreOfflineDeepDeadlineAndPlacement(0) {
      case .invalidCPU: seen += 4
      case .processorOnline: seen += 8
      case .deepRegistrationUnavailable: seen += 16
      case .restored(let sources): seen += sources.execution.token &+ 32
      }
    }
    _ = scheduler.setOnline(0, true)
  }
  if scheduler.setThermalHeadroom(0, true) { seen += 1 }
  if scheduler.balance(cluster: 0) { seen += 1 }
  var member: UInt64 = 0
  withUnsafeMutablePointer(to: &member) { start in
    let members = unsafe UnsafeMutableBufferPointer(start: start, count: 1)
    if var interval = unsafe WorkInterval(owner: 1, referenceCapacity: 1, members: members) {
      if interval.join(1, by: 1) { seen += 1 }
      let mask = scheduler.enter()
      if scheduler.applyWorkIntervalBoostsLocked(interval, now: 0) { seen += 1 }
      if scheduler.wakeLocked(1, now: 0, from: 0, workInterval: interval) { seen += 1 }
      if scheduler.clearWorkIntervalBoostLocked(1, now: 0) { seen += 1 }
      scheduler.leave(mask)
      if scheduler.applyWorkIntervalBoosts(interval, now: 0) { seen += 1 }
      if scheduler.wake(1, workInterval: interval) { seen += 1 }
      if scheduler.clearWorkIntervalBoost(1, now: 0) { seen += 1 }
    }
  }
  if case .removed = scheduler.remove(1) { seen += 1 }
  if scheduler.reviewFrequency(clusterOf: 0) { seen += 1 }
  if scheduler.frequencyChanged() { seen += 1 }
  if scheduler.settleEnergy() { seen += 1 }
  if scheduler.processorEnvironment(0) != nil { seen += 1 }
  let boundaryMask = scheduler.enter()
  scheduler.drainFrequencyBoundariesLocked(on: 0)
  if scheduler.frequencyChangedLocked() { seen += 1 }
  if scheduler.settleEnergyLocked() { seen += 1 }
  if scheduler.wakeLocked(1, now: 0, from: 0) { seen += 1 }
  scheduler.notify(0, from: 0)
  if scheduler.settle(0) { seen += 1 }
  scheduler.leave(boundaryMask)
  if scheduler.enforcePropagatedThermalDecision(
    cluster: 0, throttle: nil, thermalHeadroom: true) != nil
  {
    seen += 1
  }
  let propagatedMask = scheduler.enter()
  if scheduler.enforcePropagatedThermalDecisionLocked(
    cluster: 0, throttle: nil, thermalHeadroom: true) != nil
  {
    seen += 1
  }
  scheduler.leave(propagatedMask)
  if scheduler.applyThermalReaction(
    cluster: 0, policy: ThermalThrottlePolicy(windowNS: 1_000_000, backgroundCapPpb: 0)) != nil
  {
    seen += 1
  }
  guard
    let checkLadder = ThermalResponseLadder(
      nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
      fair: ThermalResponseStep(frequencyCeilingPpb: 750_000_000),
      serious: ThermalResponseStep(
        frequencyCeilingPpb: 500_000_000, backgroundCapPpb: 100_000_000,
        utilityCapPpb: 100_000_000),
      critical: ThermalResponseStep(
        frequencyCeilingPpb: 250_000_000, backgroundCapPpb: 100_000_000,
        utilityCapPpb: 100_000_000, initiatedCapPpb: 500_000_000))
  else { return 0 }
  if scheduler.applyThermalPressure(
    cluster: 0, pressure: .serious, ladder: checkLadder, throttleWindowNS: 1_000_000) != nil
  {
    seen += 1
  }
  let thermalMask = scheduler.enter()
  if scheduler.applyThermalPressureLocked(
    cluster: 0, pressure: .nominal, ladder: checkLadder, throttleWindowNS: 1_000_000) != nil
  {
    seen += 1
  }
  scheduler.leave(thermalMask)
  seen += scheduler.clusterCounts(of: 0)?.passes ?? 0
  seen += UInt64(scheduler.clusterCount)
  seen += UInt64(scheduler.collectTargetMeasures(into: aggregateMeter))
  if scheduler.targetReport(on: 0) != nil { seen += 1 }
  let measurementMask = scheduler.enter()
  seen += UInt64(scheduler.collectTargetMeasuresLocked(into: aggregateMeter))
  if scheduler.targetReportLocked(on: 0) != nil { seen += 1 }
  scheduler.leave(measurementMask)
  seen += scheduler.counters.reschedulesSent
  seen += scheduler.processorCounts(0)?.pulls ?? 0
  seen += UInt64(scheduler.withRunQueue(0) { $0.capacity } ?? 0)
  seen += UInt64(scheduler.withCoordinator { coordinator, _ in coordinator.publishedLoad(cpu: 0) })
  var parked: BootstrapCPU.Receiver?
  if let (_, end) = scheduler.direct(deadline: 1, { queue in
    parked = queue.waitForService(1, now: 0)
    seen += queue.running
  }), end == .deadline {
    seen += 1
  }
  if let parked, let (loan, _) = scheduler.direct({ queue in
    queue.call(1, waiting: parked, now: 0) { true }
  }), let loan {
    _ = scheduler.direct { queue in
      if queue.reply(loan, now: 0, deliver: { true }) { seen += 1 }
      if case .parked(let again) = queue.replyAndWait(loan, now: 0, deliver: { true }) {
        seen += again.thread
      }
      if queue.revoke(loan, now: 0, end: .cancelled) { seen += 1 }
      if queue.withdraw(parked, now: 0) { seen += 1 }
    }
  }
  scheduler.withPropagation { graph, own, inherit in
    if let waiter = own(1), let owner = own(2),
      graph.begin(.ipc, waiter: 1, owner: 2, waiterClass: waiter, ownerClass: owner) != nil
    {
      seen += 1
    }
    if graph.forEachPropagationUpdate(from: 2, baseClass: own, body: inherit) { seen += 1 }
    if graph.end(.ipc, waiter: 1, owner: 2) { seen += 1 }
  }
  scheduler.timerInterrupt()
  scheduler.rescheduleInterrupt()
  scheduler.interruptThreadWork()
  scheduler.splitComparatorInterruptThreadWork()
  scheduler.threadStarted()
  if seen == .max { scheduler.idle() }
  return seen
}
