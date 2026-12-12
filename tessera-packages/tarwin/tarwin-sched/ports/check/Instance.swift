import TarwinSched
import TarwinSchedPorts
import TarwinTime

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
import TarwinArchAarch64
#endif
#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
import TarwinArchRv64
#endif
#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
import TarwinArchX64
#endif

// `KernelFloatingPointMachine` is generic over its inner machine and
// bracket lane, so compiling TarwinSchedPorts alone proves nothing about
// the specialized code a kernel receives. This module instantiates the
// composition over fixed storage-free types and, on each target, over the
// production architecture lane. It is not linked or run.

struct CheckMachine: SchedulerMachine {
  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

struct CheckBracket: SchedulerKernelFloatingPointBracket {
  var kernelFloatingPointFrames: Int { SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth }
  func enterKernelBracket(depth: Int) -> Bool { true }
  func leaveKernelBracket(depth: Int) -> Bool { true }
}

struct EmptyCheckBracket: SchedulerKernelFloatingPointBracket {
  var kernelFloatingPointFrames: Int { 0 }
  func enterKernelBracket(depth: Int) -> Bool { false }
  func leaveKernelBracket(depth: Int) -> Bool { false }
}

struct CheckIdleWakeAlarm: SchedulerIdleWakeAlarm {
  mutating func enteringIdle(on cpu: Int, wakeAt: UInt64) -> Bool { true }
  mutating func leftIdle(on cpu: Int) -> Bool { true }
}

struct CheckIdleWakeHardware: SchedulerIdleWakeHardware {
  mutating func armIdleWake(deadline: UInt64, target cpu: Int) -> Bool { true }
  mutating func cancelIdleWake() {}
  mutating func idleWakeNow() -> UInt64 { 0 }
}

/// Instantiate the fixed-memory Monotonic alarm adapter used by physical
/// idle compositions. The buffers and pinned clock are composition inputs;
/// this function is compile evidence only and is never linked or run.
@_semantics("tarwin.context.any")
@unsafe public func checkMonotonicIdleWakeAlarmInstance(
  deadlines: UnsafeMutableBufferPointer<UInt64>,
  cpus: UnsafeMutableBufferPointer<Int>,
  clocks: UnsafePointer<SystemClocks>
) -> UInt64 {
  guard
    var alarm = unsafe SchedulerMonotonicIdleWakeAlarm(
      cpuCount: 1, hardware: CheckIdleWakeHardware(),
      deadlines: deadlines, cpus: cpus, clocks: clocks)
  else { return 0 }
  var seen = alarm.enteringIdle(on: 0, wakeAt: 1) ? 1 : 0
  if alarm.leftIdle(on: 0) { seen &+= 2 }
  return UInt64(seen)
}

@_semantics("tarwin.context.any")
func exercise<Bracket: SchedulerKernelFloatingPointBracket>(
  _ bracket: Bracket, validDepths: Bool
) -> UInt64 {
  guard var machine = KernelFloatingPointMachine(machine: CheckMachine(), bracket: bracket)
  else { return validDepths ? 0 : 1 }
  machine.save(thread: 1)
  machine.restore(thread: 2)
  machine.saveUserFPForKernel(thread: 2, depth: 0)
  machine.restoreUserFPForKernel(thread: 2, depth: 0)
  machine.enterIdle()
  machine.enterIdle(state: 1)
  machine.endCPUAccounting(executing: 2, charging: 2)
  machine.beginCPUAccounting(executing: 2, charging: 2)
  machine.saveExtendedVectors(thread: 2, mask: 1)
  machine.restoreExtendedVectors(thread: 2, mask: 1)
  _ = machine.enableExtendedVector(.sve, thread: 2, mask: 1)
  machine.releaseExtendedVectors(thread: 2)
  machine.schedulerEvent(.wakeUp(cpu: 1, thread: 2, at: 3))
  machine.schedulerMeasure(.wakeToRunning(cpu: 1, thread: 2, qos: 3, wokenAt: 3, selectedAt: 4))
  machine.settleEnergy()
  machine.frequencyChanged()
  return machine.bracketRefused ? 0 : 2
}

/// Instantiate every forwarded scheduler-machine operation in the generic
/// adapter. The zero-frame lane must refuse composition; the full-depth
/// lane must compose and forward.
@_semantics("tarwin.context.any")
public func checkKernelFloatingPointMachineInstance() -> UInt64 {
  var seen = exercise(CheckBracket(), validDepths: true)
  if KernelFloatingPointMachine(machine: CheckMachine(), bracket: EmptyCheckBracket()) == nil {
    seen &+= 4
  }
  return seen
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate the adapter over the production aarch64 lane. The pinned
/// address is not dereferenced by compilation; the function is compile
/// evidence only and is never linked or run.
@_semantics("tarwin.context.any")
public func checkArmKernelFloatingPointProductionInstance() -> UInt64 {
  guard let bytes = ArmKernelFloatingPointLane.bytes(
    frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth),
    let lane = ArmKernelFloatingPointLane(
      storage: 0x8000, count: bytes,
      frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth)
  else { return 0 }
  return exercise(lane, validDepths: true)
}
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate the adapter over the production x64 lane, with the ordinary
/// XSAVE state. AVX-512 changes only lane geometry, which the lane type
/// owns; the scheduler forwarding boundary is the same.
@_semantics("tarwin.context.any")
public func checkX64KernelFloatingPointProductionInstance() -> UInt64 {
  let state = X64KernelFloatingPointState.ordinary
  guard let bytes = X64KernelFloatingPointLane.bytes(
    frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth, state: state),
    let lane = X64KernelFloatingPointLane(
      storage: 0x8000, count: bytes,
      frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth, state: state)
  else { return 0 }
  return exercise(lane, validDepths: true)
}
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate the adapter over the production rv64 lane. rv64 vector
/// width is machine evidence, so this uses the minimum architectural
/// 128-bit register length purely as a compile-time instantiation shape.
@_semantics("tarwin.context.any")
public func checkRv64KernelFloatingPointProductionInstance() -> UInt64 {
  guard let bytes = Rv64KernelFloatingPointLane.bytes(
    frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth, vlenb: 16),
    let lane = Rv64KernelFloatingPointLane(
      storage: 0x8000, count: bytes,
      frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth, vlenb: 16)
  else { return 0 }
  return exercise(lane, validDepths: true)
}
#endif

/// Instantiate whole-machine lazy-vector memory composition. The inputs are
/// deliberately caller-supplied: this function is compile evidence only and
/// is never linked or run, while the specialized body proves the fixed,
/// allocation-free validation, overlap rejection, descriptor population and
/// bank-construction path for the target profile.
@_semantics("tarwin.context.any")
@unsafe public func checkLazyVectorCompositionInstance(
  inputs: UnsafeBufferPointer<LazyVectorUnitBootStorage>
) -> UInt64 {
  switch unsafe LazyVectorComposition.build(units: inputs) {
  case let .success(composition):
    let areas = composition.areas
    var mask = areas.ownedUnitMask(thread: 1)
    mask &+= UInt8(composition.sveSlots & 0xff)
    mask &+= UInt8(composition.smeSlots & 0xff)
    mask &+= UInt8(composition.amxSlots & 0xff)
    return UInt64(mask)
  case .failure:
    return 0
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate validated scheduler-to-PSCI table composition. This is
/// compile evidence only; the buffers are composition inputs and the
/// function is never linked or run.
@_semantics("tarwin.context.any")
@unsafe public func checkArmSchedulerIdleTableInstance(
  entries: UnsafeBufferPointer<ArmSchedulerIdleState>,
  output: UnsafeMutableBufferPointer<IdleState>
) -> UInt64 {
  guard let table = unsafe ArmSchedulerIdleTable(entries: entries, into: output) else { return 0 }
  return UInt64(table.idleStates.count)
}

/// Instantiate the production aarch64 firmware-idle lane, including its WFI
/// fallback paths and exact PSCI outcome mapping.
@_semantics("tarwin.context.any")
public func checkArmSchedulerIdleLaneInstance(
  table: ArmSchedulerIdleTable, client: ArmPSCIClient, context: ArmSuspendContext,
  plan: IdleGovernorPlan
) -> UInt64 {
  let lane = ArmSchedulerIdleLane(table: table, client: client, context: context)
  var alarm = CheckIdleWakeAlarm()
  _ = lane.enter(plan: plan, cpu: 0, wakeAlarm: &alarm)
  switch lane.enter(plan: plan) {
  case .architecturalWait: return 1
  case .firmwareWoke: return 2
  case .timerUnsafeFallback: return 3
  case .firmwareRefusedFallback: return 4
  case .firmwareFailureFallback: return 5
  case .malformedFallback: return 6
  }
}

/// Instantiate the fixed whole-machine aarch64 idle composition. The
/// parallel table and context arrays are composition input; this proves
/// lane assembly, unalarmed entry and independent-alarm entry without
/// linking or executing the firmware wait.
@_semantics("tarwin.context.any")
@unsafe public func checkArmKernelIdleCompositionInstance(
  tables: UnsafeBufferPointer<ArmSchedulerIdleTable>, client: ArmPSCIClient,
  contexts: UnsafeBufferPointer<ArmSuspendContext>, plan: IdleGovernorPlan
) -> UInt64 {
  guard let composition = unsafe ArmKernelIdleComposition(
    tables: tables, client: client, contexts: contexts)
  else { return 0 }
  var seen = composition.context(on: 0) != nil ? 1 : 0
  if composition.table(on: 0) != nil { seen &+= 2 }
  if composition.lane(on: 0) != nil { seen &+= 4 }
  if composition.enter(plan: plan, on: 0) != nil { seen &+= 8 }
  var alarm = CheckIdleWakeAlarm()
  if composition.enter(plan: plan, on: 0, wakeAlarm: &alarm) != nil { seen &+= 16 }
  return UInt64(seen)
}
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate validated scheduler-to-x64 table composition, including the
/// exact MONITOR/MWAIT CPUID admission rules.
@_semantics("tarwin.context.any")
@unsafe public func checkX64SchedulerIdleTableInstance(
  entries: UnsafeBufferPointer<X64SchedulerIdleState>,
  output: UnsafeMutableBufferPointer<IdleState>, capabilities: X64MonitorWaitCapabilities
) -> UInt64 {
  guard let table = unsafe X64SchedulerIdleTable(
    entries: entries, into: output, capabilities: capabilities)
  else { return 0 }
  return UInt64(table.idleStates.count)
}

/// Instantiate the production x64 idle lane, including HLT fallback,
/// MONITOR/MWAIT wake-word use, ACPI port entry and timer-retention refusal.
@_semantics("tarwin.context.any")
public func checkX64SchedulerIdleLaneInstance(
  table: X64SchedulerIdleTable, capabilities: X64MonitorWaitCapabilities,
  retention: X64IdleRetention, plan: IdleGovernorPlan
) -> UInt64 {
  let lane = unsafe X64SchedulerIdleLane(
    table: table, capabilities: capabilities, retention: retention, wakeWord: nil)
  lane.prepareWait()
  var alarm = CheckIdleWakeAlarm()
  _ = lane.enter(plan: plan, cpu: 0, wakeAlarm: &alarm)
  switch lane.enter(plan: plan) {
  case .haltWoke: return 1
  case .monitorWoke: return 2
  case .portWoke: return 3
  case .monitorRefusedFallback: return 4
  case .portRefusedFallback: return 5
  case .timerUnsafeFallback: return 6
  case .missingStateFallback: return 7
  }
}

/// Instantiate fixed per-CPU MONITOR/MWAIT wake-block construction. The
/// storage and output arrays are composition inputs; the function is compile
/// evidence only and is never linked or run.
@_semantics("tarwin.context.any")
@unsafe public func checkX64KernelIdleWakeWordsInstance(
  capabilities: UnsafeBufferPointer<X64MonitorWaitCapabilities>,
  storage: UnsafeMutableRawBufferPointer,
  words: UnsafeMutableBufferPointer<X64IdleWakeWord?>
) -> UInt64 {
  if unsafe x64BuildKernelIdleWakeWords(
    capabilities: capabilities, storage: storage, into: words)
  { return 1 }
  return 0
}

/// Instantiate the fixed whole-machine x64 idle composition. The parallel
/// pinned arrays are composition inputs; this proves the specialized prepare,
/// publication, unalarmed entry and independent-alarm entry paths without
/// linking or executing the waits.
@_semantics("tarwin.context.any")
@unsafe public func checkX64KernelIdleCompositionInstance(
  tables: UnsafeBufferPointer<X64SchedulerIdleTable>,
  wakeWords: UnsafeBufferPointer<X64IdleWakeWord?>,
  observations: UnsafeMutableBufferPointer<X64SchedulerIdleObservation>,
  capabilities: UnsafeBufferPointer<X64MonitorWaitCapabilities>,
  retention: X64IdleRetention, plan: IdleGovernorPlan
) -> UInt64 {
  guard let composition = unsafe X64KernelIdleComposition(
    tables: tables, wakeWords: wakeWords, observations: observations,
    capabilities: capabilities, retention: retention)
  else { return 0 }
  composition.prepareWait(on: 0)
  var seen = composition.signalWork(on: 0) ? 1 : 0
  if composition.capabilities(on: 0) != nil { seen &+= 2 }
  if composition.table(on: 0) != nil { seen &+= 4 }
  if composition.enter(plan: plan, on: 0) != nil { seen &+= 8 }
  var alarm = CheckIdleWakeAlarm()
  if composition.enter(plan: plan, on: 0, wakeAlarm: &alarm) != nil { seen &+= 16 }
  return UInt64(seen)
}

#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate validated scheduler-to-SBI table composition.
@_semantics("tarwin.context.any")
@unsafe public func checkRvSchedulerIdleTableInstance(
  entries: UnsafeBufferPointer<RvSchedulerIdleState>,
  output: UnsafeMutableBufferPointer<IdleState>
) -> UInt64 {
  guard let table = unsafe RvSchedulerIdleTable(entries: entries, into: output) else { return 0 }
  return UInt64(table.idleStates.count)
}

/// Instantiate the production rv64 firmware-idle lane, including its WFI
/// fallback paths and exact hart-suspend outcome mapping.
@_semantics("tarwin.context.any")
public func checkRvSchedulerIdleLaneInstance(
  table: RvSchedulerIdleTable, context: RvSuspendContext, plan: IdleGovernorPlan
) -> UInt64 {
  let lane = RvSchedulerIdleLane(table: table, context: context)
  var alarm = CheckIdleWakeAlarm()
  _ = lane.enter(plan: plan, cpu: 0, wakeAlarm: &alarm)
  switch lane.enter(plan: plan) {
  case .architecturalWait: return 1
  case .firmwareWoke: return 2
  case .timerUnsafeFallback: return 3
  case .firmwareRefusedFallback: return 4
  case .firmwareFailureFallback: return 5
  case .malformedFallback: return 6
  }
}

/// Instantiate the fixed whole-machine rv64 idle composition. The parallel
/// table and context arrays are composition input; this proves lane
/// assembly, unalarmed entry and independent-alarm entry without linking or
/// executing the firmware wait.
@_semantics("tarwin.context.any")
@unsafe public func checkRvKernelIdleCompositionInstance(
  tables: UnsafeBufferPointer<RvSchedulerIdleTable>,
  contexts: UnsafeBufferPointer<RvSuspendContext>, plan: IdleGovernorPlan
) -> UInt64 {
  guard let composition = unsafe RvKernelIdleComposition(
    tables: tables, contexts: contexts)
  else { return 0 }
  var seen = composition.context(on: 0) != nil ? 1 : 0
  if composition.table(on: 0) != nil { seen &+= 2 }
  if composition.lane(on: 0) != nil { seen &+= 4 }
  if composition.enter(plan: plan, on: 0) != nil { seen &+= 8 }
  var alarm = CheckIdleWakeAlarm()
  if composition.enter(plan: plan, on: 0, wakeAlarm: &alarm) != nil { seen &+= 16 }
  return UInt64(seen)
}
#endif

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate complete aarch64 paravirtual lane-set validation and
/// admission over the production `dmb sy` ordering port. The pinned inputs
/// are composition memory; this function is compile evidence only and is
/// never linked or run.
@_semantics("tarwin.context.any")
@unsafe public func checkArmParavirtualSchedulerLaneSetInstance(
  lanes: UnsafeBufferPointer<ParavirtualStealLane>,
  state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>,
  visited: UnsafeMutableBufferPointer<UInt64>
) -> UInt64 {
  var binding = unsafe ArmParavirtualSchedulerCPUAccountingBinding(state: state)
  _ = binding.isBound(1)
  switch unsafe admitArmParavirtualSchedulerLaneSet(
    lanes: lanes, into: state, at: 0, visited: visited)
  {
  case .admitted: return 1
  case .invalid: return 2
  case .chargeRefused: return 3
  }
}
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate complete x64 paravirtual lane-set validation and admission
/// over the production `lfence` ordering port. Compile evidence only.
@_semantics("tarwin.context.any")
@unsafe public func checkX64ParavirtualSchedulerLaneSetInstance(
  lanes: UnsafeBufferPointer<ParavirtualStealLane>,
  state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>,
  visited: UnsafeMutableBufferPointer<UInt64>
) -> UInt64 {
  var binding = unsafe X64ParavirtualSchedulerCPUAccountingBinding(state: state)
  _ = binding.isBound(1)
  switch unsafe admitX64ParavirtualSchedulerLaneSet(
    lanes: lanes, into: state, at: 0, visited: visited)
  {
  case .admitted: return 1
  case .invalid: return 2
  case .chargeRefused: return 3
  }
}
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate complete rv64 paravirtual lane-set validation and admission
/// over the production `fence rw,rw` ordering port. Compile evidence only.
@_semantics("tarwin.context.any")
@unsafe public func checkRv64ParavirtualSchedulerLaneSetInstance(
  lanes: UnsafeBufferPointer<ParavirtualStealLane>,
  state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>,
  visited: UnsafeMutableBufferPointer<UInt64>
) -> UInt64 {
  var binding = unsafe Rv64ParavirtualSchedulerCPUAccountingBinding(state: state)
  _ = binding.isBound(1)
  switch unsafe admitRv64ParavirtualSchedulerLaneSet(
    lanes: lanes, into: state, at: 0, visited: visited)
  {
  case .admitted: return 1
  case .invalid: return 2
  case .chargeRefused: return 3
  }
}
#endif
