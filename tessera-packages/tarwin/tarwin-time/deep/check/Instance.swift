import TarwinTime
import TarwinTimeDeep

// Instantiate the tickless composition and every architecture timer binding
// with heap allocation disabled. The architectural externs are not linked or
// run here; this file is where the Embedded compiler proves the generic
// composition and the target-specific branches.

@_extern(c, "deep_check_counter") func deepCheckCounter() -> UInt64
@_extern(c, "deep_check_program") func deepCheckProgram(_ counter: UInt64) -> Bool
@_extern(c, "deep_check_cancel") func deepCheckCancel()

struct DeepCheckHardware: DeepDeadlineTimerHardware {
  mutating func readCounter() -> UInt64 { deepCheckCounter() }
  mutating func programDeadline(_ counter: UInt64) -> Bool { deepCheckProgram(counter) }
  mutating func cancelDeadline() { deepCheckCancel() }
}

@safe
struct DeepCheckParavirtualPort: DeepParavirtualX64Port {
  let clockLane: X64ParavirtualClockLane
  let hypervisor: ParavirtualHypervisor

  func readRawCounter() -> UInt64 { deepCheckCounter() }
  func memoryBarrier() {}
}

// Instantiate the guest-side paravirtual registration/discovery compositions
// with heap allocation disabled. The architecture hypercall/MSR operations are
// represented by pure closures here; the compile proves the package-boundary
// validation, outcome matching and closure passes allocate nothing.
public func checkParavirtualRegistrationInstance() -> UInt64 {
  let hypervisor = ParavirtualHypervisor(
    tarwin: true, clock: true, stealTime: true, kick: true, yield: true,
    stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
  var seen = UInt64(1)
  let arm = ArmStealTimeDiscovery.invokeForCurrentCPU(
    cpu: 0, cpuCount: 1, intermediatePhysicalBits: 41, hypervisor: hypervisor
  ) { _, _ in [0x8000, 0, 0, 0] }
  if case .bound = arm { seen += 2 }
  let snapshot = ParavirtualCounterSnapshot(
    scale: ParavirtualClockSample(
      tscTimestamp: 1_000, systemTime: 5_000, multiplier: 1 << 31, shift: 1,
      stable: true),
    counter: 1_100, systemTime: 5_100, machineStable: true)
  if snapshot.counterDeadline(systemTime: 5_300)?.counter == 1_300 { seen += 32 }
  if ParavirtualSystemClockBootstrap(snapshot: snapshot) != nil { seen += 64 }
  if let record = unsafe UnsafeRawPointer(bitPattern: 4_096),
    let lane = unsafe X64ParavirtualClockLane(cpu: 0, cpuCount: 1, record: record)
  {
    let port = DeepCheckParavirtualPort(clockLane: lane, hypervisor: hypervisor)
    if var adapter = unsafe DeepParavirtualX64TimerHardware(
      port: port, architectural: DeepCheckHardware())
    {
      seen &+= adapter.readCounter() & 1
      if adapter.programDeadline(5_300) { seen += 128 }
      adapter.cancelDeadline()
    }
    #if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
      if var concrete = unsafe DeepParavirtualX64TimerHardware<
        DeepX64ParavirtualPort, DeepX64TscDeadlineHardware
      >(clockLane: lane, hypervisor: hypervisor) {
        seen &+= concrete.readCounter() & 1
        if concrete.programDeadline(5_300) { seen += 256 }
        concrete.cancelDeadline()
      }
    #endif
  }
  if let system = X64ParavirtualRegistration.systemTime(
    address: 0x9000, physicalBits: 48, hypervisor: hypervisor)
  {
    var readback = UInt64(0)
    let outcome = X64ParavirtualRegistrationExecution.invokeSystemTime(
      system,
      writeMSR: { _, value in
        readback = value
        return true
      },
      readMSR: { _ in readback })
    if outcome == .completed { seen += 4 }
  }
  if let record = unsafe UnsafeRawPointer(bitPattern: 4_096) {
    var clockReadback = UInt64(0)
    let clockLane = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0x9000, physicalBits: 48, record: record,
      hypervisor: hypervisor,
      translate: { _ in 0x9000 },
      writeMSR: { _, value in
        clockReadback = value
        return true
      },
      readMSR: { _ in clockReadback })
    if case .bound(let boundClock) = clockLane, boundClock.cpu == 0 { seen += 16_384 }
    var clockDisabled = UInt64(1)
    if ParavirtualClockLanes.teardownX64SystemTimeForCurrentCPU(
      cpu: 0, cpuCount: 1,
      writeMSR: { _, value in
        clockDisabled = value
        return true
      },
      readMSR: { _ in clockDisabled }) == .completed
    {
      seen += 32_768
    }
  }
  if let steal = X64ParavirtualRegistration.stealTime(
    address: 0xa000, physicalBits: 48, hypervisor: hypervisor)
  {
    var readback = UInt64(0)
    let outcome = X64ParavirtualRegistrationExecution.invokeStealTime(
      steal,
      writeMSR: { _, value in
        readback = value
        return true
      },
      readMSR: { _ in readback })
    if outcome == .completed { seen += 8 }
  }
  let rv = Rv64StealTimeRegistration.invoke(
    address: 0x8000, physicalBits: 41, hypervisor: hypervisor
  ) { _, _, _, _, _ in (0, 0) }
  if rv == .completed { seen += 16 }
  if let record = unsafe UnsafeRawPointer(bitPattern: 4_096) {
    var stealReadback = UInt64(0)
    let lane = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0xa000, physicalBits: 48, record: record,
      hypervisor: hypervisor,
      translate: { pointer in
        unsafe (pointer == record) ? 0xa000 : nil
      },
      writeMSR: { _, value in
        stealReadback = value
        return true
      },
      readMSR: { _ in stealReadback })
    if case .bound(let bound) = lane, bound.cpu == 0 { seen += 512 }
    let rvLane = unsafe ParavirtualStealLanes.rv64ForCurrentCPU(
      cpu: 0, cpuCount: 1, address: 0x8000, physicalBits: 41, record: record,
      hypervisor: hypervisor,
      translate: { pointer in
        unsafe (pointer == record) ? 0x8000 : nil
      },
      ecall: { _, _, _, _, _ in (0, 0) })
    if case .bound = rvLane { seen += 1_024 }
    let armLane = unsafe ParavirtualStealLanes.armForCurrentCPU(
      cpu: 0, cpuCount: 1, intermediatePhysicalBits: 41, hypervisor: hypervisor,
      hvc: { _, _ in [0x8000, 0, 0, 0] },
      mapRecord: { _ in unsafe record })
    if case .bound(let boundArm) = armLane, boundArm.cpu == 0 {
      seen += 2_048
    }
    var disabled = UInt64(1)
    if ParavirtualStealLanes.teardownX64ForCurrentCPU(
      cpu: 0, cpuCount: 1,
      writeMSR: { _, value in
        disabled = value
        return true
      },
      readMSR: { _ in disabled }) == .completed
    {
      seen += 4_096
    }
    let rvTeardown = ParavirtualStealLanes.teardownRv64ForCurrentCPU(
      cpu: 0, cpuCount: 1
    ) { _, _, _, _, _ in (0, 0) }
    if rvTeardown == .completed {
      seen += 8_192
    }
  }
  return seen
}

// Instantiate the paravirtual machine clock-start and secondary-admission
// compositions with heap allocation disabled. The records are never read
// here; the compile proves the deep package boundary's outcome matching,
// closure passes and exact arithmetic allocate nothing.
public func checkParavirtualClockStartInstance() -> UInt64 {
  let hypervisor = ParavirtualHypervisor(
    tarwin: true, clock: true, stealTime: true, kick: true, yield: true,
    stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
  var seen = UInt64(1)
  if let system = unsafe UnsafeRawPointer(bitPattern: 4_096),
    let wall = unsafe UnsafeRawPointer(bitPattern: 8_192),
    let lane = unsafe X64ParavirtualClockLane(cpu: 0, cpuCount: 1, record: system),
    let wallBinding = unsafe X64ParavirtualWallClockBinding(record: wall)
  {
    switch deepParavirtualClockStart(
      lane: lane, wallClock: wallBinding, hypervisor: hypervisor,
      counter: { 1_250 }, barrier: {})
    {
    case .success(let start):
      seen &+= start.originCounter & 1
      seen += start.utcSeeded ? 2 : 0
    case .failure(let failure):
      if failure == .noClockEvidence { seen += 4 }
    }
    switch deepParavirtualClockStart(
      lane: lane, hypervisor: hypervisor, counter: { 1_250 }, barrier: {})
    {
    case .success(let start): seen &+= start.frequency & 1
    case .failure: seen += 8
    }
    switch deepParavirtualAdmitSecondary(
      lane: lane, hypervisor: hypervisor, counter: { 1_250 }, barrier: {})
    {
    case .admitted(let snapshot): seen &+= snapshot.counter & 1
    case .noClockEvidence, .scaleUnreadable, .machineUnstable:
      seen += 16
    }
  }
  return seen
}

// Invariant: `memory` is pinned backing for `slotCount` deadline slots,
// exclusively held for the center this compile-time instance represents.

// Instantiate the paravirtual CPU charge counter and fixed machine table in
// the same no-allocation profile. The caller supplies pinned slot backing;
// the record pointer is never dereferenced by this compile-only composition
// unless the function is called with a real registered record.
public func checkParavirtualCPUChargeInstance(
  slotMemory: UnsafeMutablePointer<ParavirtualCPUChargeSlot>, slotCount: Int
) -> UInt64 {
  var seen = UInt64(1)
  let slots = unsafe UnsafeMutableBufferPointer(start: slotMemory, count: slotCount)
  for index in slots.indices {
    unsafe slots.initializeElement(at: index, to: ParavirtualCPUChargeSlot())
  }
  guard var machine = unsafe ParavirtualCPUChargeMachine(storage: slots),
    let record = unsafe UnsafeRawPointer(bitPattern: 4_096),
    let lane = unsafe ParavirtualStealLane(
      cpu: 0, cpuCount: UInt64(slotCount), format: .x64, record: record)
  else { return 0 }
  if machine.admit(cpu: 0, lane: lane, at: 0, barrier: {}) == .admitted { seen &+= 2 }
  switch machine.account(
    cpu: 0, occupancy: .thread, at: 1_000, barrier: {})
  {
  case .outcome(.advanced(let sample)):
    seen &+= sample.chargeable & 1
  case .outcome(.unavailable):
    seen &+= 4
  case .outcome(.monotonicRegressed), .outcome(.stealRegressed),
    .outcome(.chargeExhausted), .outcome(.corrupted):
    seen &+= 8
  case .invalidCPU:
    seen &+= 16
  case .unadmitted:
    seen &+= 32
  }
  if machine.activeThreadSample(cpu: 0, at: 1_000, barrier: {}) != nil { seen &+= 64 }

  // The scheduler boundary join and coherent process/thread samplers are
  // instantiated here as well. One stack-held accounting lane is enough: the
  // compile proves ownership, closure capture and no-allocation code shape,
  // while tests supply real registered records and multi-lane behavior.
  var accountingLane = CPUTimeLane()
  withUnsafeMutablePointer(to: &accountingLane) { lanePointer in
    let processLanes = unsafe UnsafeMutableBufferPointer(start: lanePointer, count: 1)
    if var process = ProcessCPUTime(
      id: 90, frequency: ParavirtualCPUChargeLane.frequency, lanes: processLanes),
      var thread = ThreadCPUTime(id: 91, process: 90)
    {
      if case .begun(_, let run) = machine.beginThreadAccounting(
        process: &process, thread: &thread, cpu: 0, at: 1_000, barrier: {})
      {
        if case .ended = machine.endThreadAccounting(
          process: &process, thread: &thread, run: run, at: 1_100, barrier: {})
        {
          seen &+= 128
        }
      }
      if machine.sampleThreadCPUTime(
        process: process, thread: thread, at: 1_100, barrier: {}) != nil
      {
        seen &+= 256
      }
      if machine.sampleProcessCPUAccounting(
        process: process, at: 1_100, barrier: {}) != nil
      {
        seen &+= 512
      }
    }
  }
  return seen &+ (machine.sample(cpu: 0) ?? 0)
}

public func checkDeepTimekeepingInstance(
  _ memory: UnsafeMutableRawPointer, _ slotCount: Int, _ clocks: UnsafePointer<SystemClocks>
) -> UInt64 {
  let start = unsafe memory.bindMemory(to: DeepDeadlineSlot.self, capacity: slotCount)
  let slots = unsafe UnsafeMutableBufferPointer(start: start, count: slotCount)
  for index in slots.indices { unsafe slots.initializeElement(at: index, to: DeepDeadlineSlot()) }
  guard let center = unsafe DeepDeadlineCenter(storage: slots, identity: 1) else { return 0 }
  let clock = unsafe clocks.pointee
  var hardware = DeepCheckHardware()
  var cpu = DeepTicklessCPU()
  var seen: UInt64 = 1
  switch cpu.replan(clock: clock, center: center, hardware: &hardware) {
  case .idle(let cancelled, let uncertain):
    seen += cancelled ? 2 : 0
    seen += uncertain ? 4 : 0
  case .fireNow:
    seen += 8
  case .armed(let counter, let changed, let uncertain):
    seen += counter & 1
    seen += changed ? 16 : 0
    seen += uncertain ? 32 : 0
  case .unavailable(let boot):
    seen += boot & 1
  case .clockUnreadable:
    seen += 64
  case .programmingRefused(let counter):
    seen += counter & 1
  }
  cpu.noteComparatorFired()
  cpu.noteHardwareLost()
  if cpu.disarm(hardware: &hardware) { seen += 128 }

  #if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
    var physical = DeepArmPhysicalDeadlineHardware()
    seen &+= physical.readCounter() & 1
    if physical.programDeadline(seen) { seen += 256 }
    physical.cancelDeadline()
    if case .success(let epoch) = proveArmVirtualCounterZeroOffset(
      cpu: 0, currentCPU: { 0 }, readOffset: { 0 })
    {
      var virtual = DeepArmVirtualDeadlineHardware(counterProof: epoch)
      seen &+= virtual.readCounter() & 1
      if virtual.programDeadline(seen) { seen += 512 }
      virtual.cancelDeadline()
    }
  #elseif arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
    var tsc = DeepX64TscDeadlineHardware()
    seen &+= tsc.readCounter() & 1
    if tsc.programDeadline(max(seen, 1)) { seen += 256 }
    tsc.cancelDeadline()
  #elseif arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
    var probeCompare = UInt64(0)
    if case .success(let capability) = proveRvSstcCapability(
      hart: 0, currentHart: { 0 },
      readCompare: { probeCompare },
      writeCompare: { value in probeCompare = value; return true })
    {
      if var sstc = DeepRvSstcDeadlineHardware(
        capability: capability, hartHz: 10_000_000, clockFrequency: 10_000_000)
      {
        seen &+= sstc.readCounter() & 1
        if sstc.programDeadline(seen) { seen += 256 }
        sstc.cancelDeadline()
      }
    }
  #endif
  if center.count == 0 { seen += 1_024 }
  return seen
}

// Instantiate the lane and UTC-queue interrupt-safe mutation-and-replan
// composition with heap allocation disabled. `memory` carries, in order,
// `slotCount` Monotonic timer slots, `slotCount` Boot timer slots,
// `slotCount` center slots (at least three live registrations),
// `slotCount` UTC timer slots, `slotCount` ThreadCpu timer slots and
// `slotCount` ProcessCpu timer slots. This function is where the Embedded
// compiler proves the generic masking composition and its closure
// passes allocate nothing.
// Invariant: `memory` is pinned backing for the six regions, exclusively
// held for the lane and queues this compile-time instance represents.
public func checkDeepTimerLaneInterruptInstance(
  _ memory: UnsafeMutableRawPointer, _ slotCount: Int, _ clocks: UnsafePointer<SystemClocks>
) -> UInt64 {
  let timerStride = MemoryLayout<TimerSlot>.stride
  let centerStride = MemoryLayout<DeepDeadlineSlot>.stride
  let monotonicBase = unsafe memory.bindMemory(to: TimerSlot.self, capacity: slotCount)
  let monotonicSlots = unsafe UnsafeMutableBufferPointer(start: monotonicBase, count: slotCount)
  let bootBase = unsafe (memory + timerStride * slotCount).bindMemory(to: TimerSlot.self, capacity: slotCount)
  let bootSlots = unsafe UnsafeMutableBufferPointer(start: bootBase, count: slotCount)
  let centerBase = unsafe (memory + timerStride * slotCount * 2)
    .bindMemory(to: DeepDeadlineSlot.self, capacity: slotCount)
  let centerSlots = unsafe UnsafeMutableBufferPointer(start: centerBase, count: slotCount)
  let utcBase = unsafe (memory + timerStride * slotCount * 2 + centerStride * slotCount)
    .bindMemory(to: TimerSlot.self, capacity: slotCount)
  let utcSlots = unsafe UnsafeMutableBufferPointer(start: utcBase, count: slotCount)
  let threadCPUBase = unsafe (memory + timerStride * slotCount * 3 + centerStride * slotCount)
    .bindMemory(to: TimerSlot.self, capacity: slotCount)
  let threadCPUSlots = unsafe UnsafeMutableBufferPointer(start: threadCPUBase, count: slotCount)
  let processCPUBase = unsafe (memory + timerStride * slotCount * 4 + centerStride * slotCount)
    .bindMemory(to: TimerSlot.self, capacity: slotCount)
  let processCPUSlots = unsafe UnsafeMutableBufferPointer(start: processCPUBase, count: slotCount)
  for index in monotonicSlots.indices { unsafe monotonicSlots.initializeElement(at: index, to: TimerSlot()) }
  for index in bootSlots.indices { unsafe bootSlots.initializeElement(at: index, to: TimerSlot()) }
  for index in centerSlots.indices { unsafe centerSlots.initializeElement(at: index, to: DeepDeadlineSlot()) }
  for index in utcSlots.indices { unsafe utcSlots.initializeElement(at: index, to: TimerSlot()) }
  for index in threadCPUSlots.indices {
    unsafe threadCPUSlots.initializeElement(at: index, to: TimerSlot())
  }
  for index in processCPUSlots.indices {
    unsafe processCPUSlots.initializeElement(at: index, to: TimerSlot())
  }
  guard let identities = DeepTimerLaneIdentities(monotonicQueue: 1, bootQueue: 2, center: 3),
    var lane = unsafe DeepTimerLane(
      monotonicStorage: monotonicSlots, bootStorage: bootSlots,
      centerStorage: centerSlots, identities: identities, wakesSystem: true),
    var queue = unsafe DeepUTCTimerQueue(storage: utcSlots, identity: 4, wakesSystem: true),
    var threadCPUQueue = unsafe DeepThreadCPUTimerQueue(
      storage: threadCPUSlots, identity: 5, thread: 6),
    var processCPUQueue = unsafe DeepProcessCPUTimerQueue(
      storage: processCPUSlots, identity: 7, process: 8)
  else { return 0 }
  let clock = unsafe clocks.pointee
  var hardware = DeepCheckHardware()
  var seen: UInt64 = 1
  let mask = { UInt64(1) }
  let restore = { (_: UInt64) in }
  let armed = lane.armAndReplanInterrupts(
    on: .monotonic, deadline: 1_000, clock: clock, counter: 0,
    hardware: &hardware, tolerance: .strict, cookie: 7,
    mask: mask, restore: restore)
  if armed.mutation != nil { seen += 2 }
  if armed.comparator != nil { seen += 4 }
  if let key = lane.registerDeadlineSource(token: 5, domain: .boot) {
    let utc = queue.armAndReplanInterrupts(
      into: &lane, key: key, deadlineUTC: 2_000, clock: clock, counter: 0,
      hardware: &hardware, tolerance: .strict, cookie: 8,
      mask: mask, restore: restore)
    if utc.mutation != nil { seen += 8 }
    if let timer = utc.mutation {
      let cancelled = queue.cancelAndReplanInterrupts(
        into: &lane, key: key, timer, clock: clock, counter: 0,
        hardware: &hardware, mask: mask, restore: restore)
      if cancelled.mutation { seen += 16 }
    }
    if let laneTimer = armed.mutation {
      let laneCancelled = lane.cancelAndReplanInterrupts(
        laneTimer, clock: clock, counter: 0, hardware: &hardware,
        mask: mask, restore: restore)
      if laneCancelled.mutation { seen += 32 }
    }
  }
  if let cpuSource = lane.registerDeadlineSource(token: 9, domain: .monotonic) {
    let now = SystemTime(monotonic: 0, boot: 0, utc: nil)
    if threadCPUQueue.arm(
      deadline: 1_000, consumedCPUTime: 100, at: now, tolerance: .strict, cookie: 9) != nil {
      let threadPublication = threadCPUQueue.publishAccountingAndReplanInterrupts(
        into: &lane, key: cpuSource, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardware, mask: mask, restore: restore)
      if threadPublication.mutation { seen += 64 }
    }
    let processSample = ProcessCPUAccountingSample(nanoseconds: 100, activeConsumers: 1)
    if processCPUQueue.arm(
      deadline: 1_000, sample: processSample, at: now, tolerance: .strict, cookie: 10) != nil {
      let processPublication = processCPUQueue.publishAccountingAndReplanInterrupts(
        into: &lane, key: cpuSource, sample: processSample,
        at: now, clock: clock, hardware: &hardware, mask: mask, restore: restore)
      if processPublication.mutation { seen += 128 }
    }
  }
  _ = lane.replanComparatorInterrupts(
    clock: clock, hardware: &hardware, mask: mask, restore: restore)
  _ = lane.refreshPublicationsInterrupts(clock: clock, counter: 0, mask: mask, restore: restore)
  _ = lane.disarmComparatorInterrupts(hardware: &hardware, mask: mask, restore: restore)
  return seen
}

// Instantiate the machine clock-refresh rendezvous with heap allocation
// disabled. `memory` carries, in order, `cpuCount` mailbox states, `cpuCount`
// mailbox references, `cpuCount` coordinator scratch indexes and `cpuCount`
// input target indexes. This compile-time instance proves the ticket state
// machine, exact target capture and completion scan allocate nothing.
// Invariant: `memory` is pinned backing for the four regions, exclusively
// held for the rendezvous this compile-time instance represents.
public func checkDeepClockRefreshRendezvousInstance(
  _ memory: UnsafeMutableRawPointer, _ cpuCount: Int
) -> UInt64 {
  let stateStride = MemoryLayout<DeepClockRefreshCpuState>.stride
  let referenceStride = MemoryLayout<DeepClockRefreshCpuReference>.stride
  let intStride = MemoryLayout<Int>.stride
  let stateBase = unsafe memory.bindMemory(to: DeepClockRefreshCpuState.self, capacity: cpuCount)
  let states = unsafe UnsafeMutableBufferPointer(start: stateBase, count: cpuCount)
  let referenceBase = unsafe (memory + stateStride * cpuCount)
    .bindMemory(to: DeepClockRefreshCpuReference.self, capacity: cpuCount)
  let references = unsafe UnsafeMutableBufferPointer(start: referenceBase, count: cpuCount)
  let scratchBase = unsafe (memory + stateStride * cpuCount + referenceStride * cpuCount)
    .bindMemory(to: Int.self, capacity: cpuCount)
  let scratch = unsafe UnsafeMutableBufferPointer(start: scratchBase, count: cpuCount)
  let targetBase = unsafe (
    memory + stateStride * cpuCount + referenceStride * cpuCount + intStride * cpuCount
  ).bindMemory(to: Int.self, capacity: cpuCount)
  let targets = unsafe UnsafeMutableBufferPointer(start: targetBase, count: cpuCount)
  for index in states.indices {
    unsafe states.initializeElement(at: index, to: DeepClockRefreshCpuState())
    unsafe references.initializeElement(
      at: index, to: DeepClockRefreshCpuReference(UnsafePointer(stateBase + index)))
    unsafe scratch.initializeElement(at: index, to: 0)
    unsafe targets.initializeElement(at: index, to: index)
  }
  guard cpuCount != 0,
    let rendezvous = unsafe DeepClockRefreshRendezvous(
      cpus: UnsafeBufferPointer(start: references.baseAddress, count: references.count),
      targetScratch: scratch)
  else { return 0 }
  var seen: UInt64 = 1
  var kicks: UInt64 = 0
  let start = unsafe rendezvous.beginAfterPublication(
    initiatingCpu: 0,
    targets: UnsafeBufferPointer(start: targets.baseAddress, count: targets.count),
    publish: { true },
    refreshLocal: { ticket in
      seen &+= ticket & 1
      return true
    },
    kick: { _, ticket in
      kicks &+= ticket & 1
      return true
    })
  switch start {
  case .complete(let ticket), .pending(let ticket): seen &+= ticket & 1
  case .busy: seen &+= 2
  case .invalid: seen &+= 4
  case .rejected: seen &+= 8
  case .failed: seen &+= 16
  }
  if case .pending = start {
    switch rendezvous.abandon() {
    case .idle: seen &+= 128
    case .complete(let ticket): seen &+= ticket & 1
    case .abandoned(ticket: let ticket, unacknowledged: let unacknowledged):
      seen &+= (ticket & 1) &+ UInt64(unacknowledged & 1)
    }
    let repair = unsafe rendezvous.beginAfterPublication(
      initiatingCpu: 0,
      targets: UnsafeBufferPointer(start: targets.baseAddress, count: targets.count),
      publish: { true },
      refreshLocal: { ticket in
        seen &+= ticket & 1
        return true
      },
      kick: { _, ticket in
        kicks &+= ticket & 1
        return true
      })
    switch repair {
    case .complete(let ticket), .pending(let ticket): seen &+= ticket & 1
    case .busy: seen &+= 256
    case .invalid: seen &+= 512
    case .rejected: seen &+= 1_024
    case .failed: seen &+= 2_048
    }
  }
  for cpu in 1..<cpuCount {
    if let ticket = rendezvous.requestedRefresh(on: cpu),
      rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
    {
      seen &+= 32
    }
  }
  switch rendezvous.completion() {
  case .idle: seen &+= 64
  case .pending(let ticket), .complete(let ticket): seen &+= ticket & 1
  }
  let irreversible = unsafe rendezvous.beginIrreversibleAfterPublication(
    initiatingCpu: 0,
    targets: UnsafeBufferPointer(start: targets.baseAddress, count: targets.count),
    publish: { true },
    refreshLocal: { ticket in
      seen &+= ticket & 1
    },
    kick: { _, ticket in
      kicks &+= ticket & 1
      return true
    })
  switch irreversible {
  case .complete(let ticket), .pending(let ticket):
    seen &+= ticket & 1
  case .deliveryRefused(ticket: let ticket, cpu: let cpu):
    seen &+= (ticket & 1) &+ UInt64(cpu & 1)
  case .busy:
    seen &+= 4
  case .invalid:
    seen &+= 8
  case .rejected:
    seen &+= 16
  case .exhausted:
    seen &+= 32
  }
  switch rendezvous.retryDelivery(kick: { _, ticket in
    kicks &+= ticket & 1
    return true
  }) {
  case .idle:
    seen &+= 64
  case .pending(let ticket), .complete(let ticket):
    seen &+= ticket & 1
  case .deliveryRefused(ticket: let ticket, cpu: let cpu):
    seen &+= (ticket & 1) &+ UInt64(cpu & 1)
  }
  return seen &+ kicks
}

// Invariant: `slotMemory` is pinned backing for `slotCount` admission slots,
// exclusively held for the machine admission table this compile-time
// instance represents.

// Instantiate the bare-metal machine clock-epoch admission composition in
// the same no-allocation profile: sequencer ownership, the rendezvous
// outcome mapping, table recording and proof reconstruction must compile
// without heap traffic because CPU-online runs before the allocator and in
// the kernel composition's fixed storage.
public func checkClockAdmissionInstance(
  slotMemory: UnsafeMutablePointer<DeepClockAdmissionSlot>, slotCount: Int
) -> UInt64 {
  var seen = UInt64(1)
  let slots = unsafe UnsafeMutableBufferPointer(start: slotMemory, count: slotCount)
  for index in slots.indices {
    unsafe slots.initializeElement(at: index, to: DeepClockAdmissionSlot())
  }
  guard slotCount > 1,
    let table = unsafe DeepMachineClockAdmission(
      storage: slots, frequency: 1_000_000_000, bootCPU: 0),
    var sequencer = DeepCounterRoundSequencer()
  else { return 0 }
  let bootProof = deepBootClockCPUProof(cpu: 0, frequency: 1_000_000_000)
  if bootProof.evidence == .clockDefinition { seen &+= 2 }
  let exchange = CounterExchange()
  // The compile-time instance never runs the rendezvous; a zero-frequency
  // outcome exercises the outcome mapping without needing a peer.
  let refused = deepAdmitSecondaryClockCPU(
    cpu: 1, frequency: 0, exchange: exchange, sequencer: &sequencer,
    counter: { 1_250 }, waiting: { false })
  if refused == .invalidFrequency { seen &+= 4 }
  if sequencer.nextFirstRound == 1 { seen &+= 8 }
  if table.record(cpu: 1, outcome: .outsideBracket) == nil { seen &+= 16 }
  if table.state(forCPU: 1) == DeepClockAdmissionSlot.refusedOutsideBracket { seen &+= 32 }
  if table.proof(forCPU: 0)?.evidence == .clockDefinition { seen &+= 64 }
  if table.record(cpu: 1, outcome: .noAnswer) == nil { seen &+= 128 }
  var selection = DeepClockAdmissionSelection(written: 0, admitted: 0)
  var output = -1
  withUnsafeMutablePointer(to: &output) { pointer in
    // One-element output exercises exact selection evidence without heap
    // traffic: the boot CPU fills it and the complete admitted count agrees.
    let buffer = unsafe UnsafeMutableBufferPointer(start: pointer, count: 1)
    selection = table.admittedCPUs(into: buffer)
  }
  if selection.written == 1 && selection.admitted == 1 && !selection.truncated && output == 0 {
    seen &+= 1_024
  }
  if sequencer.allocate() == 1 { seen &+= 256 }
  if sequencer.allocate() == 3 { seen &+= 512 }
  return seen
}
