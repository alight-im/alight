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

struct DeepCheckFirmwareMemory: FirmwareTableMemory {
  mutating func byte(at physical: UInt64) -> UInt8? { nil }
}

struct DeepCheckPlatformBus: PlatformTimerBus {
  mutating func readCounter() -> UInt64? { deepCheckCounter() }
  mutating func port32(_ port: UInt64) -> UInt32? { nil }
  mutating func register32(_ physical: UInt64) -> UInt32? { nil }
  mutating func setRegister32(_ physical: UInt64, _ value: UInt32) -> Bool { false }
  mutating func relax() {}
}

struct DeepCheckCalibrationHardware: CalibrationHardware {
  mutating func readCounter() -> UInt64? { deepCheckCounter() }
  mutating func readReference() -> UInt64? { nil }
  mutating func wait(nanoseconds: UInt64) {}
}

func deepCheckX64FrequencyLeaf(_ leaf: UInt32) -> X64CpuidLeaf {
  switch leaf {
  case 0: return (0x16, 0, 0, 0)
  case 0x15: return (1, 125, 8_000_000, 0)
  default: return (0, 0, 0, 0)
  }
}

/// Instantiate the complete x64 CPUID/ACPI clock-start composition with
/// heap allocation disabled. The zero ACPI root is deliberate: execution
/// takes the exact-report path, while the compiler instantiates the same
/// generic calibration, firmware-memory, platform-bus and clock-start code a
/// kernel uses with real firmware.
public func checkX64ClockStartInstance() -> UInt64 {
  var memory = DeepCheckFirmwareMemory()
  var bus = DeepCheckPlatformBus()
  guard case .success(let start) = deepX64ClockStart(
    cpu: 0, currentCPU: { 0 },
    cpuid: deepCheckX64FrequencyLeaf, acpiRootPointer: 0,
    memory: &memory, bus: &bus)
  else { return 0 }
  return start.frequency == 1_000_000_000 && start.evidence == .reported && start.cpu == 0 ? 1 : 0
}

/// Instantiate the aarch64 zero-offset/calibration/epoch composition with
/// heap allocation disabled. The privileged register operations are pure
/// closures here; the compile proves the evidence ordering and generic
/// calibration handoff allocate nothing.
public func checkAarch64ClockStartInstance() -> UInt64 {
  var hardware = DeepCheckCalibrationHardware()
  switch deepAarch64ClockStart(
    cpu: 0, currentCPU: { 0 },
    readFrequency: { 1_000_000_000 }, readOffset: { 0 },
    writeZeroOffset: { true }, reference: nil, hardware: &hardware)
  {
  case .success(let start):
    return start.virtualCounter.cpu == 0 && start.evidence == .reported ? 1 : 0
  case .failure:
    return 0
  }
}

/// Instantiate the rv64 flattened-device-tree/calibration/epoch composition
/// with heap allocation disabled. A zero tree exercises architectural absence
/// at run time while the compiler still instantiates the complete structural
/// reader, calibration handoff and clock-start code for a real tree.
public func checkRv64ClockStartInstance() -> UInt64 {
  var memory = DeepCheckFirmwareMemory()
  var hardware = DeepCheckCalibrationHardware()
  switch deepRv64ClockStart(
    cpu: 0, currentCPU: { 0 },
    deviceTree: 0, memory: &memory, reference: nil, hardware: &hardware)
  {
  case .failure(.calibration(.noFrequency)): return 1
  case .failure, .success: return 0
  }
}

func deepCheckX64TscDeadlineCapability() -> X64TscDeadlineCapabilityProof? {
  guard case .success(let proof) = proveX64TscDeadlineCapability(
    cpu: 0, currentCPU: { 0 },
    cpuid: { leaf in
      switch leaf {
      case 1: return (0, 0, (1 << 21) | (1 << 24), 0)
      case 0x8000_0000: return (0x8000_0007, 0, 0, 0)
      case 0x8000_0007: return (0, 0, 0, 1 << 8)
      default: return (0, 0, 0, 0)
      }
    },
    readAPICBase: { UInt64((1 << 10) | (1 << 11)) })
  else { return nil }
  return proof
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
      if let capability = deepCheckX64TscDeadlineCapability(),
        var concrete = unsafe DeepParavirtualX64TimerHardware<
          DeepX64ParavirtualPort, DeepX64TscDeadlineHardware
        >(clockLane: lane, hypervisor: hypervisor, capability: capability)
      {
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

    var admissionSlot = DeepClockAdmissionSlot()
    unsafe withUnsafeMutablePointer(to: &admissionSlot) { pointer in
      let storage = unsafe UnsafeMutableBufferPointer(start: pointer, count: 1)
      if let table = unsafe DeepMachineClockAdmission(
        storage: storage, frequency: ParavirtualSyntheticClock.frequency, bootCPU: 0)
      {
        let joined = deepParavirtualAdmitSecondary(
          into: table, lane: lane, hypervisor: hypervisor,
          counter: { 1_250 }, barrier: {})
        if case .admitted = joined.outcome, joined.recording == .alreadyAdmitted {
          seen += 32
        }
      }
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
  unsafe withUnsafeMutablePointer(to: &accountingLane) { lanePointer in
    let processLanes = unsafe UnsafeMutableBufferPointer(start: lanePointer, count: 1)
    if var process = unsafe ProcessCPUTime(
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
    if let capability = deepCheckX64TscDeadlineCapability() {
      var tsc = DeepX64TscDeadlineHardware(capability: capability)
      seen &+= tsc.readCounter() & 1
      if tsc.programDeadline(max(seen, 1)) { seen += 256 }
      tsc.cancelDeadline()
    }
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
  if let key = lane.registerDeadlineSource(token: 4, domain: .boot) {
    let utc = queue.armAndReplanInterrupts(
      into: &lane, key: key, deadlineUTC: 2_000, clock: clock, counter: 0,
      hardware: &hardware, tolerance: .strict, cookie: 8,
      mask: mask, restore: restore)
    if utc.mutation != nil { seen += 8 }
    var laneCookies = 0
    lane.forEachActiveCookie { _, _ in laneCookies += 1 }
    if laneCookies == 1 { seen += 1_024 }
    var utcCookies = 0
    queue.forEachActiveCookie { _ in utcCookies += 1 }
    if utcCookies == 1 { seen += 2_048 }
    var sleep = SystemSleepTimers()
    if queue.includeSleepTimers(
      in: &sleep, registeredIn: lane, key: key, clock: clock, counter: 0)
    {
      seen += 4_096
    }
    if queue.systemSleepAdmission(registeredIn: lane, key: key) != nil { seen += 8_192 }
    if queue.nextWakeForSystemSleep(registeredIn: lane, key: key, clock: clock, counter: 0) != nil {
      seen += 16_384
    }
    if let timer = utc.mutation {
      if queue.setWakeSourceAndReplanInterrupts(
        into: &lane, key: key, timer, true, clock: clock, counter: 0,
        hardware: &hardware, mask: mask, restore: restore).mutation
      {
        seen += 256
      }
      let cancelled = queue.cancelAndReplanInterrupts(
        into: &lane, key: key, timer, clock: clock, counter: 0,
        hardware: &hardware, mask: mask, restore: restore)
      if cancelled.mutation { seen += 16 }
    }
    if let laneTimer = armed.mutation {
      if lane.setWakeSourceAndReplanInterrupts(
        laneTimer, true, clock: clock, counter: 0, hardware: &hardware,
        mask: mask, restore: restore).mutation
      {
        seen += 512
      }
      let laneCancelled = lane.cancelAndReplanInterrupts(
        laneTimer, clock: clock, counter: 0, hardware: &hardware,
        mask: mask, restore: restore)
      if laneCancelled.mutation { seen += 32 }
    }
  }
  if let threadCPUSource = lane.registerDeadlineSource(token: 5, domain: .monotonic),
    let processCPUSource = lane.registerDeadlineSource(token: 7, domain: .monotonic)
  {
    let now = SystemTime(monotonic: 0, boot: 0, utc: nil)
    if threadCPUQueue.arm(
      deadline: 1_000, consumedCPUTime: 100, at: now, tolerance: .strict, cookie: 9) != nil {
      let threadPublication = threadCPUQueue.publishAccountingAndReplanInterrupts(
        into: &lane, key: threadCPUSource, consumedCPUTime: 100,
        at: now, clock: clock, hardware: &hardware, mask: mask, restore: restore)
      if threadPublication.mutation { seen += 64 }
    }
    let processSample = ProcessCPUAccountingSample(nanoseconds: 100, activeConsumers: 1)
    if processCPUQueue.arm(
      deadline: 1_000, sample: processSample, at: now, tolerance: .strict, cookie: 10) != nil {
      let processPublication = processCPUQueue.publishAccountingAndReplanInterrupts(
        into: &lane, key: processCPUSource, sample: processSample,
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

// Instantiate the typed UTC clock-transition composition with heap allocation
// disabled. `memory` begins with one 16 KiB-aligned time page, followed by
// `slotCount` Monotonic timer slots, `slotCount` Boot timer slots,
// `slotCount` center slots and `slotCount` UTC timer slots, followed by one
// clock-admission slot, one refresh mailbox state, one mailbox reference and
// one Int each of coordinator scratch and explicit target input. The compile
// proves the typed projection closure, lane/machine awake transitions, resume
// compositions and interrupt-safe passes allocate nothing.
// Invariant: `memory` is 16 KiB-aligned pinned backing for those regions,
// exclusively held for the clock, lane, queue, admission table and rendezvous
// this instance represents.
public func checkUTCClockTransitionInstance(
  _ memory: UnsafeMutableRawPointer, _ slotCount: Int
) -> UInt64 {
  guard slotCount >= 2, ((unsafe UInt(bitPattern: memory)) & 16_383) == 0 else { return 0 }
  let page = unsafe UnsafeMutableRawBufferPointer(start: memory, count: 16_384)
  let timerStride = MemoryLayout<TimerSlot>.stride
  let centerStride = MemoryLayout<DeepDeadlineSlot>.stride
  var cursor = unsafe memory + 16_384
  let monotonicSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let bootSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let centerSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: DeepDeadlineSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + centerStride * slotCount
  let utcSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let admissionStride = MemoryLayout<DeepClockAdmissionSlot>.stride
  let stateStride = MemoryLayout<DeepClockRefreshCpuState>.stride
  let referenceStride = MemoryLayout<DeepClockRefreshCpuReference>.stride
  let intStride = MemoryLayout<Int>.stride
  let admissionSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: DeepClockAdmissionSlot.self, capacity: 1), count: 1)
  unsafe cursor = unsafe cursor + admissionStride
  let stateBase = unsafe cursor.bindMemory(to: DeepClockRefreshCpuState.self, capacity: 1)
  let states = unsafe UnsafeMutableBufferPointer(start: stateBase, count: 1)
  unsafe cursor = unsafe cursor + stateStride
  let referenceBase = unsafe cursor.bindMemory(
    to: DeepClockRefreshCpuReference.self, capacity: 1)
  let references = unsafe UnsafeMutableBufferPointer(start: referenceBase, count: 1)
  unsafe cursor = unsafe cursor + referenceStride
  let scratchBase = unsafe cursor.bindMemory(to: Int.self, capacity: 1)
  let scratch = unsafe UnsafeMutableBufferPointer(start: scratchBase, count: 1)
  unsafe cursor = unsafe cursor + intStride
  let targetBase = unsafe cursor.bindMemory(to: Int.self, capacity: 1)
  let targets = unsafe UnsafeMutableBufferPointer(start: targetBase, count: 1)
  for index in 0..<slotCount {
    unsafe monotonicSlots.initializeElement(at: index, to: TimerSlot())
    unsafe bootSlots.initializeElement(at: index, to: TimerSlot())
    unsafe centerSlots.initializeElement(at: index, to: DeepDeadlineSlot())
    unsafe utcSlots.initializeElement(at: index, to: TimerSlot())
  }
  unsafe admissionSlots.initializeElement(at: 0, to: DeepClockAdmissionSlot())
  unsafe states.initializeElement(at: 0, to: DeepClockRefreshCpuState())
  unsafe references.initializeElement(
    at: 0, to: DeepClockRefreshCpuReference(UnsafePointer(stateBase)))
  unsafe scratch.initializeElement(at: 0, to: 0)
  unsafe targets.initializeElement(at: 0, to: 0)
  guard let start = DeepClockStart(
      calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
      reference: nil, originCounter: 0),
    var clock = unsafe DeepTimePageClock(
      freshPage: page, start: start, clockResource: 7, powerResource: 9,
      verificationCounter: { 0 }),
    let identities = DeepTimerLaneIdentities(monotonicQueue: 101, bootQueue: 102, center: 103),
    var lane = unsafe DeepTimerLane(
      monotonicStorage: monotonicSlots, bootStorage: bootSlots,
      centerStorage: centerSlots, identities: identities, wakesSystem: true),
    var queue = unsafe DeepUTCTimerQueue(storage: utcSlots, identity: 104, wakesSystem: true),
    let key = lane.registerDeadlineSource(token: 104, domain: .boot),
    let admission = unsafe DeepMachineClockAdmission(
      storage: admissionSlots, frequency: 1_000_000_000, bootCPU: 0),
    let rendezvous = DeepClockRefreshRendezvous(
      cpus: UnsafeBufferPointer(start: references.baseAddress, count: references.count),
      targetScratch: scratch)
  else { return 0 }

  var hardware = DeepCheckHardware()
  var seen = UInt64(1)
  let stepped = queue.stepUTCAndRefreshLaneInterrupts(
    to: 10_000, clock: &clock, into: &lane, key: key,
    hardware: &hardware, authorizedBy: 7,
    mask: { 91 }, restore: { _ in })
  if case .applied = stepped { seen &+= 2 }
  if case .suspended = deepSuspendClockAndLane(
    clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 9)
  {
    seen &+= 4
  }
  let resumed = queue.resumeClockAndRefreshLaneInterrupts(
    sleptNS: 10, clock: &clock, into: &lane, key: key,
    hardware: &hardware, authorizedBy: 9,
    mask: { 92 }, restore: { _ in })
  if case .resumed = resumed { seen &+= 8 }
  let explicitMachineStep = unsafe queue.stepUTCAndRefreshMachineInterrupts(
    to: 10_010, clock: &clock, into: &lane, key: key,
    hardware: &hardware, authorizedBy: 7, rendezvous: rendezvous,
    initiatingCpu: 0,
    targets: UnsafeBufferPointer(start: targets.baseAddress, count: targets.count),
    kick: { _, _ in true }, mask: { 93 }, restore: { _ in })
  if case .complete = explicitMachineStep { seen &+= 16 }
  let epochMachineStep = unsafe queue.stepUTCAndRefreshMachineEpochInterrupts(
    to: 10_020, clock: &clock, into: &lane, key: key,
    hardware: &hardware, authorizedBy: 7,
    admission: admission, rendezvous: rendezvous, initiatingCpu: 0,
    kick: { _, _ in true }, mask: { 94 }, restore: { _ in })
  if case .complete = epochMachineStep { seen &+= 32 }
  if case .suspended = deepSuspendClockAndLane(
    clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 9)
  {
    seen &+= 64
  }
  let machineResume = unsafe queue.resumeClockAndRefreshMachineEpochInterrupts(
    sleptNS: 10, clock: &clock, into: &lane, key: key,
    hardware: &hardware, authorizedBy: 9,
    admission: admission, rendezvous: rendezvous, initiatingCpu: 0,
    kick: { _, _ in true }, mask: { 95 }, restore: { _ in })
  if case .complete = machineResume { seen &+= 128 }
  return seen
}

// Instantiate the typed system-clock clock-refresh binding with heap
// allocation disabled. `memory` begins with one 16 KiB-aligned time page,
// followed by `slotCount` Monotonic timer slots, `slotCount` Boot timer
// slots, `slotCount` center slots and `slotCount` external Monotonic queue
// slots, followed by one refresh mailbox state, one mailbox reference, one
// Int of coordinator scratch and one timer-expiration output slot. The
// compile proves the typed projection closure, lane refresh, target-service,
// queue mutation, remote-evidence and bounded-drain passes allocate nothing.
// Invariant: `memory` is 16 KiB-aligned pinned backing for those regions,
// exclusively held for the clock, lane, queue and rendezvous this instance
// represents.
public func checkSystemClockRefreshInstance(
  _ memory: UnsafeMutableRawPointer, _ slotCount: Int
) -> UInt64 {
  guard slotCount >= 2, ((unsafe UInt(bitPattern: memory)) & 16_383) == 0 else { return 0 }
  let page = unsafe UnsafeMutableRawBufferPointer(start: memory, count: 16_384)
  let timerStride = MemoryLayout<TimerSlot>.stride
  let centerStride = MemoryLayout<DeepDeadlineSlot>.stride
  var cursor = unsafe memory + 16_384
  let monotonicSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let bootSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let centerSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: DeepDeadlineSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + centerStride * slotCount
  let queueSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let stateStride = MemoryLayout<DeepClockRefreshCpuState>.stride
  let referenceStride = MemoryLayout<DeepClockRefreshCpuReference>.stride
  let intStride = MemoryLayout<Int>.stride
  let expirationStride = MemoryLayout<TimerExpiration>.stride
  let stateBase = unsafe cursor.bindMemory(to: DeepClockRefreshCpuState.self, capacity: 1)
  unsafe cursor = unsafe cursor + stateStride
  let referenceBase = unsafe cursor.bindMemory(
    to: DeepClockRefreshCpuReference.self, capacity: 1)
  unsafe cursor = unsafe cursor + referenceStride
  let scratchBase = unsafe cursor.bindMemory(to: Int.self, capacity: 1)
  let scratch = unsafe UnsafeMutableBufferPointer(start: scratchBase, count: 1)
  unsafe cursor = unsafe cursor + intStride
  let expirationBase = unsafe cursor.bindMemory(to: TimerExpiration.self, capacity: 1)
  let expirations = unsafe UnsafeMutableBufferPointer(start: expirationBase, count: 1)
  unsafe cursor = unsafe cursor + expirationStride
  for index in 0..<slotCount {
    unsafe monotonicSlots.initializeElement(at: index, to: TimerSlot())
    unsafe bootSlots.initializeElement(at: index, to: TimerSlot())
    unsafe centerSlots.initializeElement(at: index, to: DeepDeadlineSlot())
    unsafe queueSlots.initializeElement(at: index, to: TimerSlot())
  }
  let states = unsafe UnsafeMutableBufferPointer(start: stateBase, count: 1)
  let references = unsafe UnsafeMutableBufferPointer(start: referenceBase, count: 1)
  unsafe states.initializeElement(at: 0, to: DeepClockRefreshCpuState())
  unsafe references.initializeElement(
    at: 0, to: DeepClockRefreshCpuReference(UnsafePointer(stateBase)))
  unsafe scratch.initializeElement(at: 0, to: 0)
  unsafe expirations.initializeElement(
    at: 0, to: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false))
  guard let start = DeepClockStart(
      calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
      reference: nil, originCounter: 0),
    var clock = unsafe DeepTimePageClock(
      freshPage: page, start: start, clockResource: 7, powerResource: 9,
      verificationCounter: { 0 }),
    let identities = DeepTimerLaneIdentities(monotonicQueue: 101, bootQueue: 102, center: 103),
    var lane = unsafe DeepTimerLane(
      monotonicStorage: monotonicSlots, bootStorage: bootSlots,
      centerStorage: centerSlots, identities: identities, wakesSystem: true),
    var queue = unsafe OneShotTimers(
      storage: queueSlots, identity: 105, domain: .monotonic, wakesSystem: true),
    let key = lane.registerDeadlineSource(token: 105, domain: .monotonic),
    let binding = DeepSystemClockRefreshBinding(
      domain: .monotonic, key: key, queueIdentity: 105),
    let mutationClock = SystemClocks(frequency: 1_000_000_000, counter: 0)
  else { return 0 }
  var hardware = DeepCheckHardware()
  var seen: UInt64 = 1
  if binding.refreshLaneAfterClockPublicationInterrupts(
    queue: queue, clock: clock, into: &lane, hardware: &hardware,
    mask: { 91 }, restore: { _ in }) != nil
  {
    seen &+= 2
  }
  guard let rendezvous = DeepClockRefreshRendezvous(
    cpus: UnsafeBufferPointer(start: references.baseAddress, count: references.count),
    targetScratch: scratch)
  else { return 0 }
  let outcome = binding.serveClockRefreshInterrupts(
    queue: queue, on: 0, clock: clock, into: &lane, hardware: &hardware,
    rendezvous: rendezvous, mask: { 92 }, restore: { _ in })
  if case .none = outcome { seen &+= 4 }
  let resumeOutcome = binding.serveClockResumeRefreshInterrupts(
    queue: queue, on: 0, clock: clock, into: &lane, hardware: &hardware,
    rendezvous: rendezvous, mask: { 93 }, restore: { _ in })
  if case .none = resumeOutcome { seen &+= 8 }

  let armed = binding.armAndReplanInterrupts(
    queue: &queue, into: &lane, deadline: 100, clock: mutationClock, counter: 0,
    hardware: &hardware, tolerance: .strict, cookie: 201,
    mask: { 94 }, restore: { _ in })
  if armed.mutation != nil { seen &+= 16 }
  if let timer = armed.mutation {
    if binding.rearmAndReplanInterrupts(
      queue: &queue, into: &lane, timer, deadline: 120, clock: mutationClock,
      counter: 0, hardware: &hardware, tolerance: .strict,
      mask: { 95 }, restore: { _ in }).mutation
    {
      seen &+= 32
    }
    if binding.rearmPeriodicAndReplanInterrupts(
      queue: &queue, into: &lane, timer, first: 140, period: 20,
      clock: mutationClock, counter: 0, hardware: &hardware, tolerance: .strict,
      mask: { 96 }, restore: { _ in }).mutation
    {
      seen &+= 64
    }
    if binding.setWakeSourceAndReplanInterrupts(
      queue: &queue, into: &lane, timer, true, clock: mutationClock,
      counter: 0, hardware: &hardware, mask: { 98 }, restore: { _ in }).mutation
    {
      seen &+= 32_768
    }
    if binding.cancelAndReplanInterrupts(
      queue: &queue, into: &lane, timer, clock: mutationClock, counter: 0,
      hardware: &hardware, mask: { 97 }, restore: { _ in }).mutation
    {
      seen &+= 128
    }
  }
  let remotePeriodic = binding.armPeriodicAndRemoteNeed(
    queue: &queue, into: &lane, first: 180, period: 30, clock: mutationClock,
    counter: 0, tolerance: .strict, cookie: 202)
  if remotePeriodic.need != nil { seen &+= 256 }
  if let remoteTimer = remotePeriodic.mutation {
    if binding.rearmAndRemoteNeed(
      queue: &queue, into: &lane, remoteTimer, deadline: 190,
      clock: mutationClock, counter: 0, tolerance: .strict).need != nil
    {
      seen &+= 512
    }
    if binding.rearmPeriodicAndRemoteNeed(
      queue: &queue, into: &lane, remoteTimer, first: 200, period: 40,
      clock: mutationClock, counter: 0, tolerance: .strict).need != nil
    {
      seen &+= 1_024
    }
    if binding.setWakeSourceAndRemoteNeed(
      queue: &queue, into: &lane, remoteTimer, true,
      clock: mutationClock, counter: 0).need != nil
    {
      seen &+= 2_048
    }
    if binding.cancelAndRemoteNeed(
      queue: &queue, into: &lane, remoteTimer,
      clock: mutationClock, counter: 0).need != nil
    {
      seen &+= 4_096
    }
  }
  let periodic = binding.armPeriodicAndReplan(
    queue: &queue, into: &lane, first: 220, period: 20, clock: mutationClock,
    counter: 0, hardware: &hardware, tolerance: .strict, cookie: 203)
  if periodic.mutation != nil { seen &+= 8_192 }
  if unsafe binding.takeExpirationBatchAndPublish(
    queue: &queue, into: &lane, clock: mutationClock, counter: 1_000,
    output: expirations) != nil
  {
    seen &+= 16_384
  }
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
  if table.record(cpu: 1, outcome: .admitted(bootProof)) == .proofCPUMismatch {
    seen &+= 4_096
  }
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
  unsafe withUnsafeMutablePointer(to: &output) { pointer in
    // One-element output exercises exact selection evidence without heap
    // traffic: the boot CPU fills it and the complete admitted count agrees.
    let buffer = unsafe UnsafeMutableBufferPointer(start: pointer, count: 1)
    selection = unsafe table.admittedCPUs(into: buffer)
  }
  if selection.written == 1 && selection.admitted == 1 && !selection.truncated && output == 0 {
    seen &+= 1_024
  }
  if table.refreshParticipation(forCPU: 0) == .participating { seen &+= 2_048 }
  if table.withholdRefreshParticipant(cpu: 0) == .withheld,
    table.refreshParticipation(forCPU: 0) == .withheld,
    table.proof(forCPU: 0)?.evidence == .clockDefinition
  {
    seen &+= 4_096
  }
  var participantSelection = DeepClockRefreshParticipantSelection(written: 1, participants: 1)
  unsafe withUnsafeMutablePointer(to: &output) { pointer in
    let buffer = unsafe UnsafeMutableBufferPointer(start: pointer, count: 1)
    participantSelection = unsafe table.refreshParticipantCPUs(into: buffer)
  }
  if participantSelection.written == 0 && participantSelection.participants == 0 {
    seen &+= 8_192
  }
  if sequencer.allocate() == 1 { seen &+= 256 }
  if sequencer.allocate() == 3 { seen &+= 512 }
  return seen
}

/// Instantiate machine-clock binding with heap allocation disabled. The
/// caller's memory is one 16 KiB-aligned time page followed by `slotCount`
/// admission slots; this object never runs here, so the compile rather than
/// a host allocation is what proves the fixed-storage composition.
// Invariant: `memory` is pinned backing large enough for that page and slot
// region, exclusively held for the machine epoch this instance represents.
public func checkMachineClockInstance(
  _ memory: UnsafeMutableRawPointer, _ slotCount: Int
) -> UInt64 {
  guard slotCount > 0, ((unsafe UInt(bitPattern: memory)) & 16_383) == 0 else { return 0 }
  let page = unsafe UnsafeMutableRawBufferPointer(start: memory, count: 16_384)
  let slotBase = unsafe (memory + 16_384).bindMemory(
    to: DeepClockAdmissionSlot.self, capacity: slotCount)
  let slots = unsafe UnsafeMutableBufferPointer(start: slotBase, count: slotCount)
  for index in slots.indices {
    unsafe slots.initializeElement(at: index, to: DeepClockAdmissionSlot())
  }
  guard let clockStart = DeepClockStart(
    calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
    reference: nil, originCounter: 0)
  else { return 0 }
  let start = DeepX64ClockStart(clock: clockStart, cpu: 0)
  guard let machine = unsafe DeepMachineClock(
    freshPage: page, x64Start: start, admissionStorage: slots,
    bootCPU: 0, clockResource: 7, powerResource: 9,
    verificationCounter: { 0 })
  else { return 0 }
  var seen = UInt64(1)
  if machine.admission.proof(forCPU: 0)?.evidence == .clockDefinition { seen &+= 2 }
  if machine.time.read(counter: { 0 }) != nil { seen &+= 4 }
  return seen
}

// Instantiate the two-phase CPU-offline evacuation composition with heap
// allocation disabled. `memory` carries, in order, `slotCount` source
// Monotonic slots, source Boot slots, destination Monotonic slots,
// destination Boot slots, source center slots, destination center slots, two
// admission slots and `slotCount` migration entries. The compile-time
// instance does not run the machine operation; it proves the generic proof,
// preflight, migration, external-closure, comparator and participation
// composition allocates nothing.
// Invariant: `memory` is pinned backing for those regions, exclusively held
// for the lanes, admission table and migration output this instance
// represents; `pageClock` is a pinned valid deep time-page clock.
public func checkCPUOfflineInstance(
  _ memory: UnsafeMutableRawPointer, _ slotCount: Int,
  pageClock: borrowing DeepTimePageClock
) -> UInt64 {
  let timerStride = MemoryLayout<TimerSlot>.stride
  let centerStride = MemoryLayout<DeepDeadlineSlot>.stride
  let admissionStride = MemoryLayout<DeepClockAdmissionSlot>.stride
  let entryStride = MemoryLayout<DeepTimerMigrationEntry>.stride
  let sourceMonotonicBase = unsafe memory.bindMemory(to: TimerSlot.self, capacity: slotCount)
  let sourceMonotonic = unsafe UnsafeMutableBufferPointer(start: sourceMonotonicBase, count: slotCount)
  let sourceBootBase = unsafe (memory + timerStride * slotCount)
    .bindMemory(to: TimerSlot.self, capacity: slotCount)
  let sourceBoot = unsafe UnsafeMutableBufferPointer(start: sourceBootBase, count: slotCount)
  let destinationMonotonicBase = unsafe (memory + timerStride * slotCount * 2)
    .bindMemory(to: TimerSlot.self, capacity: slotCount)
  let destinationMonotonic = unsafe UnsafeMutableBufferPointer(
    start: destinationMonotonicBase, count: slotCount)
  let destinationBootBase = unsafe (memory + timerStride * slotCount * 3)
    .bindMemory(to: TimerSlot.self, capacity: slotCount)
  let destinationBoot = unsafe UnsafeMutableBufferPointer(start: destinationBootBase, count: slotCount)
  let sourceCenterBase = unsafe (memory + timerStride * slotCount * 4)
    .bindMemory(to: DeepDeadlineSlot.self, capacity: slotCount)
  let sourceCenter = unsafe UnsafeMutableBufferPointer(start: sourceCenterBase, count: slotCount)
  let destinationCenterBase = unsafe (
    memory + timerStride * slotCount * 4 + centerStride * slotCount
  ).bindMemory(to: DeepDeadlineSlot.self, capacity: slotCount)
  let destinationCenter = unsafe UnsafeMutableBufferPointer(
    start: destinationCenterBase, count: slotCount)
  let admissionBase = unsafe (
    memory + timerStride * slotCount * 4 + centerStride * slotCount * 2
  ).bindMemory(to: DeepClockAdmissionSlot.self, capacity: 2)
  let admissionSlots = unsafe UnsafeMutableBufferPointer(start: admissionBase, count: 2)
  let entryBase = unsafe (
    memory + timerStride * slotCount * 4 + centerStride * slotCount * 2 + admissionStride * 2
  ).bindMemory(to: DeepTimerMigrationEntry.self, capacity: slotCount)
  let entries = unsafe UnsafeMutableBufferPointer(start: entryBase, count: slotCount)

  for index in sourceMonotonic.indices {
    unsafe sourceMonotonic.initializeElement(at: index, to: TimerSlot())
    unsafe sourceBoot.initializeElement(at: index, to: TimerSlot())
    unsafe destinationMonotonic.initializeElement(at: index, to: TimerSlot())
    unsafe destinationBoot.initializeElement(at: index, to: TimerSlot())
    unsafe sourceCenter.initializeElement(at: index, to: DeepDeadlineSlot())
    unsafe destinationCenter.initializeElement(at: index, to: DeepDeadlineSlot())
  }
  for index in admissionSlots.indices {
    unsafe admissionSlots.initializeElement(at: index, to: DeepClockAdmissionSlot())
  }
  guard slotCount >= 2,
    let sourceIdentities = DeepTimerLaneIdentities(monotonicQueue: 11, bootQueue: 22, center: 33),
    let destinationIdentities = DeepTimerLaneIdentities(monotonicQueue: 44, bootQueue: 55, center: 66),
    var source = unsafe DeepTimerLane(
      monotonicStorage: sourceMonotonic, bootStorage: sourceBoot,
      centerStorage: sourceCenter, identities: sourceIdentities, wakesSystem: true),
    var destination = unsafe DeepTimerLane(
      monotonicStorage: destinationMonotonic, bootStorage: destinationBoot,
      centerStorage: destinationCenter, identities: destinationIdentities,
      wakesSystem: true),
    let admission = unsafe DeepMachineClockAdmission(
      storage: admissionSlots, frequency: 1_000_000_000, bootCPU: 0)
  else { return 0 }

  var seen = UInt64(1)
  var sourceHardware = DeepCheckHardware()
  var destinationHardware = DeepCheckHardware()
  let quiesce = deepQuiesceTimerLaneForCPUOffline(
    cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)
  guard case .quiesced(let proof) = quiesce else { return 0 }
  if proof.cpu == 0 && proof.identities == sourceIdentities { seen &+= 2 }
  // The destination has deliberately not been admitted in this compile-time
  // instance. The call still instantiates the complete generic operation;
  // execution would stop at exact destination evidence before mutation.
  let outcome = unsafe deepEvacuateOfflineTimerLaneInterrupts(
    proof: proof, source: &source, destination: &destination,
    admission: admission, destinationCPU: 1,
    clock: pageClock,
    destinationHardware: &destinationHardware,
    output: entries,
    mask: { 91 },
    restore: { _ in })
  if outcome == .destinationCPUUnproven { seen &+= 4 }
  if destination.canAcceptAllTimersForCPUOffline(from: source) { seen &+= 8 }
  return seen
}

// Instantiate the typed external-owner CPU-offline adapters with heap
// allocation disabled. `memory` carries lane storage, deadline-center slots,
// independent ThreadCpu, ProcessCpu and Monotonic queue storage, and both
// migration evidence buffers. The operation is small but real: it registers
// lane sources, arms one timer in every external queue, preflights and
// evacuates complete ownership without allocator traffic.
// Invariant: `memory` is pinned backing for those regions, exclusively held
// for the duration of the instance and large enough for `slotCount` entries
// in every region; `slotCount` must be at least two.
public func checkCPUOfflineExternalAdapterInstance(
  _ memory: UnsafeMutableRawPointer, _ slotCount: Int
) -> UInt64 {
  guard slotCount >= 2 else { return 0 }
  let timerStride = MemoryLayout<TimerSlot>.stride
  let centerStride = MemoryLayout<DeepDeadlineSlot>.stride
  let laneEntryStride = MemoryLayout<DeepTimerMigrationEntry>.stride
  let cpuEntryStride = MemoryLayout<DeepCPUTimerMigrationEntry>.stride
  var cursor = unsafe memory

  let sourceMonotonic = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let sourceBoot = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let destinationMonotonic = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let destinationBoot = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let sourceCenter = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: DeepDeadlineSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + centerStride * slotCount
  let destinationCenter = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: DeepDeadlineSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + centerStride * slotCount
  let threadSourceSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let threadDestinationSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let processSourceSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let processDestinationSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let systemSourceSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let systemDestinationSlots = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: TimerSlot.self, capacity: slotCount), count: slotCount)
  unsafe cursor = unsafe cursor + timerStride * slotCount
  let laneEntries = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: DeepTimerMigrationEntry.self, capacity: slotCount),
    count: slotCount)
  unsafe cursor = unsafe cursor + laneEntryStride * slotCount
  let cpuEntries = unsafe UnsafeMutableBufferPointer(
    start: cursor.bindMemory(to: DeepCPUTimerMigrationEntry.self, capacity: slotCount),
    count: slotCount)
  unsafe cursor = unsafe cursor + cpuEntryStride * slotCount

  for index in 0..<slotCount {
    unsafe sourceMonotonic.initializeElement(at: index, to: TimerSlot())
    unsafe sourceBoot.initializeElement(at: index, to: TimerSlot())
    unsafe destinationMonotonic.initializeElement(at: index, to: TimerSlot())
    unsafe destinationBoot.initializeElement(at: index, to: TimerSlot())
    unsafe sourceCenter.initializeElement(at: index, to: DeepDeadlineSlot())
    unsafe destinationCenter.initializeElement(at: index, to: DeepDeadlineSlot())
    unsafe threadSourceSlots.initializeElement(at: index, to: TimerSlot())
    unsafe threadDestinationSlots.initializeElement(at: index, to: TimerSlot())
    unsafe processSourceSlots.initializeElement(at: index, to: TimerSlot())
    unsafe processDestinationSlots.initializeElement(at: index, to: TimerSlot())
    unsafe systemSourceSlots.initializeElement(at: index, to: TimerSlot())
    unsafe systemDestinationSlots.initializeElement(at: index, to: TimerSlot())
  }

  guard let sourceIdentities = DeepTimerLaneIdentities(
    monotonicQueue: 211, bootQueue: 222, center: 233),
    let destinationIdentities = DeepTimerLaneIdentities(
      monotonicQueue: 244, bootQueue: 255, center: 266),
    var sourceLane = unsafe DeepTimerLane(
      monotonicStorage: sourceMonotonic, bootStorage: sourceBoot,
      centerStorage: sourceCenter, identities: sourceIdentities, wakesSystem: true),
    var destinationLane = unsafe DeepTimerLane(
      monotonicStorage: destinationMonotonic, bootStorage: destinationBoot,
      centerStorage: destinationCenter, identities: destinationIdentities,
      wakesSystem: true),
    var threadSource = unsafe DeepThreadCPUTimerQueue(
      storage: threadSourceSlots, identity: 301, thread: 601),
    var threadDestination = unsafe DeepThreadCPUTimerQueue(
      storage: threadDestinationSlots, identity: 302, thread: 601),
    var processSource = unsafe DeepProcessCPUTimerQueue(
      storage: processSourceSlots, identity: 303, process: 701),
    var processDestination = unsafe DeepProcessCPUTimerQueue(
      storage: processDestinationSlots, identity: 304, process: 701),
    var systemSource = unsafe OneShotTimers(
      storage: systemSourceSlots, identity: 305, domain: .monotonic,
      wakesSystem: true),
    var systemDestination = unsafe OneShotTimers(
      storage: systemDestinationSlots, identity: 306, domain: .monotonic,
      wakesSystem: true),
    let clocks = SystemClocks(frequency: 1_000_000_000, counter: 0),
    let now = clocks.read(counter: 0)
  else { return 0 }

  guard let threadSourceKey = sourceLane.registerDeadlineSource(token: 301, domain: .monotonic),
    let threadDestinationKey = destinationLane.registerDeadlineSource(
      token: 302, domain: .monotonic),
    let processSourceKey = sourceLane.registerDeadlineSource(token: 303, domain: .monotonic),
    let processDestinationKey = destinationLane.registerDeadlineSource(
      token: 304, domain: .monotonic),
    let systemSourceKey = sourceLane.registerDeadlineSource(token: 305, domain: .monotonic),
    let systemDestinationKey = destinationLane.registerDeadlineSource(
      token: 306, domain: .monotonic),
    threadSource.arm(
      deadline: 100, consumedCPUTime: 0, at: now,
      tolerance: .strict, cookie: 901) != nil,
    processSource.arm(
      deadline: 100,
      sample: ProcessCPUAccountingSample(nanoseconds: 0, activeConsumers: 1),
      at: now, tolerance: .strict, cookie: 902) != nil,
    systemSource.arm(
      deadline: 100, at: now, tolerance: .strict, cookie: 903) != nil
  else { return 0 }

  var seen = UInt64(1)
  guard let systemMigrationPlan = DeepSystemClockMigrationPlan(
    domain: .monotonic, sourceKey: systemSourceKey, destinationKey: systemDestinationKey,
    sourceQueueIdentity: 305, destinationQueueIdentity: 306)
  else { return 0 }
  if systemMigrationPlan.validate(
    sourceQueue: systemSource, destinationQueue: systemDestination,
    sourceLane: sourceLane, destinationLane: destinationLane)
  {
    seen &+= 256
  }
  var systemMigrationHardware = DeepCheckHardware()
  let systemMigration = unsafe systemMigrationPlan.migrateAndReplanInterrupts(
    sourceQueue: &systemSource, destinationQueue: &systemDestination,
    sourceLane: &sourceLane, destinationLane: &destinationLane,
    clock: clocks, counter: 0, hardware: &systemMigrationHardware,
    output: laneEntries,
    mask: { 1 }, restore: { _ in })
  if systemMigration.mutation.moved == 1 && systemMigration.comparator != nil {
    seen &+= 512
  }
  guard let systemSourceMigrationPlan = DeepSystemClockMigrationPlan(
    domain: .monotonic, sourceKey: systemDestinationKey, destinationKey: systemSourceKey,
    sourceQueueIdentity: 306, destinationQueueIdentity: 305)
  else { return 0 }
  let systemSourceMigration = unsafe systemSourceMigrationPlan.migrateAndReplanSourceInterrupts(
    sourceQueue: &systemDestination, destinationQueue: &systemSource,
    sourceLane: &destinationLane, destinationLane: &sourceLane,
    clock: clocks, counter: 0, hardware: &systemMigrationHardware,
    output: laneEntries,
    mask: { 2 }, restore: { _ in })
  if systemSourceMigration.batch.moved == 1 && systemSourceMigration.destinationNeed != nil {
    seen &+= 1_024
  }
  guard let threadPlan = DeepThreadCPUOfflineEvacuationPlan(
    sourceKey: threadSourceKey, destinationKey: threadDestinationKey,
    sourceQueueIdentity: 301, destinationQueueIdentity: 302)
  else { return 0 }
  if unsafe threadPlan.preflight(
    sourceQueue: threadSource, destinationQueue: threadDestination,
    sourceLane: sourceLane, destinationLane: destinationLane,
    output: cpuEntries) == .ready
  {
    seen &+= 2
  }
  if unsafe threadPlan.evacuate(
    sourceQueue: &threadSource, destinationQueue: &threadDestination,
    sourceLane: &sourceLane, destinationLane: &destinationLane,
    clock: clocks, counter: 0, consumedCPUTime: 20,
    output: cpuEntries).complete
  {
    seen &+= 4
  }

  guard let processPlan = DeepProcessCPUOfflineEvacuationPlan(
    sourceKey: processSourceKey, destinationKey: processDestinationKey,
    sourceQueueIdentity: 303, destinationQueueIdentity: 304)
  else { return 0 }
  if unsafe processPlan.preflight(
    sourceQueue: processSource, destinationQueue: processDestination,
    sourceLane: sourceLane, destinationLane: destinationLane,
    output: cpuEntries) == .ready
  {
    seen &+= 8
  }
  if unsafe processPlan.evacuate(
    sourceQueue: &processSource, destinationQueue: &processDestination,
    sourceLane: &sourceLane, destinationLane: &destinationLane,
    clock: clocks, counter: 0,
    sample: ProcessCPUAccountingSample(nanoseconds: 20, activeConsumers: 1),
    output: cpuEntries).complete
  {
    seen &+= 16
  }

  guard let systemPlan = DeepSystemClockOfflineEvacuationPlan(
    domain: .monotonic, sourceKey: systemSourceKey, destinationKey: systemDestinationKey,
    sourceQueueIdentity: 305, destinationQueueIdentity: 306)
  else { return 0 }
  if unsafe systemPlan.preflight(
    sourceQueue: systemSource, destinationQueue: systemDestination,
    sourceLane: sourceLane, destinationLane: destinationLane,
    output: laneEntries) == .ready
  {
    seen &+= 32
  }
  if unsafe systemPlan.evacuate(
    sourceQueue: &systemSource, destinationQueue: &systemDestination,
    sourceLane: &sourceLane, destinationLane: &destinationLane,
    clock: clocks, counter: 0,
    output: laneEntries).complete
  {
    seen &+= 64
  }
  if threadSource.count == 0 && threadDestination.count == 1
    && processSource.count == 0 && processDestination.count == 1
    && systemSource.count == 0 && systemDestination.count == 1
  {
    seen &+= 128
  }
  return seen
}
