// A small two-CPU kernel that proves one aarch64 kernel-debug session can be
// replicated to every online CPU (Tarwin sections 5.1 and 28.5; decisions
// AA-066 and AA-067), on QEMU.
//
// CPU 1 starts through PSCI and `tarwin_aarch64_secondary_entry`, installs
// its own per-CPU block and exception stack, resets its own debug unit and
// publishes its ID_AA64DFR0 evidence.  The boot CPU intersects the two
// feature decodes with `ArmDebugProcessorSetFeatures`, makes one
// `ArmKernelDebugSet` from the synthetic machine-wide resources, and runs
// the same breakpoint and watchpoint first on CPU 1 and then on itself.
// Every trap is taken through the real vectors and trap frame on the CPU
// that executed the matching instruction or access.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.  Numbers from 0x80 are CPU 1's.
import KCore
import TarwinArchAarch64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_vectors_address") func vectorsAddress() -> UInt64
@_extern(c, "probe_secondary_entry_address") func secondaryEntryAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUBlocksAddress() -> UInt64
@_extern(c, "probe_exception_stacks_address") func exceptionStacksAddress() -> UInt64
@_extern(c, "probe_boot_stack_top") func bootStackTop() -> UInt64
@_extern(c, "probe_secondary_stack_top") func secondaryStackTop() -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_handoff_address") func handoffAddress() -> UInt64
@_extern(c, "probe_keys_address") func keysAddress() -> UInt64
@_extern(c, "probe_breakpoint_instruction_address") func breakpointInstructionAddress() -> UInt64
@_extern(c, "probe_watched_address") func watchedAddress() -> UInt64
@_extern(c, "probe_debug_unmask") func unmaskDebug()
@_extern(c, "probe_target") func target() -> UInt64
@_extern(c, "probe_watch_store") func watchStore(_ address: UInt64, _ value: UInt64)
@_extern(c, "tarwin_psci_smc")
func firmwareCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

let stackBytes: UInt64 = 32768
let secondaryContext: UInt64 = 0x51
let patience: UInt64 = 200_000_000
let stepBit: UInt32 = 1 << 21
let debugMaskBit: UInt32 = 1 << 9

// Power control.  QEMU 6.2's PSCI is 0.2, older than Tarwin's admitted PSCI
// 1.1; the harness uses the same architectural CPU_ON, AFFINITY_INFO and
// CPU_OFF calls through the package conduit when the package client refuses
// the older firmware.  Power control starts and stops the second CPU; it is
// not what the probe proves.
func startSecondary(entry: UInt64, handoff: UInt64) -> Bool {
  if let firmware = ArmPSCIClient() {
    return firmware.startCPU(affinity: 1, bootAffinity: 0, physicalEntry: entry, context: handoff)
  }
  return firmwareCall(0xc400_0003, 1, entry, handoff) == 0
}
/// 0 on, 1 off, as AFFINITY_INFO reports them.
func secondaryPowerState() -> UInt64 {
  if let firmware = ArmPSCIClient() {
    switch firmware.affinityState(affinity: 1) {
    case .state(.on): return 0
    case .state(.off): return 1
    default: return 2
    }
  }
  return firmwareCall(0xc400_0004, 1, 0, 0)
}
func powerOffThisCPU() {
  if let firmware = ArmPSCIClient() {
    _ = unsafe firmware.stopCurrentCPU()
  } else {
    _ = firmwareCall(0x8400_0002, 0, 0, 0)
  }
}

/// The words both CPUs share; each is a kcore atomic.
enum Word: UInt64 {
  case online, secondaryFeatures, command, commandArgument, secondaryStatus, commandResult
  case breakHits0, breakHits1, breakLink0, breakLink1, breakValue0, breakValue1
  case stepHits0, stepHits1
  case watchHits0, watchHits1, watchAddress0, watchAddress1, watchBefore0, watchBefore1
}

// Invariant: Boot.S reserves twenty-four zeroed 8-byte-aligned words at
// `probe_words`, never used as anything but `KernelAtomicUInt64`, whose
// layout is one such word; `Word` has fewer than twenty-four cases.
func word(_ which: Word) -> UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: UInt(wordsAddress() + which.rawValue * 8))!
}
func read(_ which: Word) -> UInt64 { unsafe word(which).pointee.loadAcquire() }
func write(_ which: Word, _ value: UInt64) { unsafe word(which).pointee.storeRelease(value) }
func indexedWord(_ firstOfPair: Word, _ cpu: UInt64) -> Word {
  Word(rawValue: firstOfPair.rawValue + cpu)!
}
func readIndexed(_ firstOfPair: Word, _ cpu: UInt64) -> UInt64 {
  read(indexedWord(firstOfPair, cpu))
}
func writeIndexed(_ firstOfPair: Word, _ cpu: UInt64, _ value: UInt64) {
  write(indexedWord(firstOfPair, cpu), value)
}
func countIndexed(_ firstOfPair: Word, _ cpu: UInt64) {
  _ = unsafe word(indexedWord(firstOfPair, cpu)).pointee.wrappingAddSeqCst(1)
}

// Invariant: `address` is inside one of the blocks Boot.S reserves.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}
func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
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

func thisCPU() -> UInt64 { armProcessorAffinity() & 0xff }

func exceptionStackTop(cpu: UInt64) -> UInt64 {
  exceptionStacksAddress() + (cpu + 1) * stackBytes
}

/// Install this CPU's complete control block and vector table. The block is
/// zeroed Boot.S storage; translation is off in this probe, so its virtual
/// and physical addresses are the same.
func installThisCPU(_ cpu: UInt64, threadStackTop: UInt64) -> Bool {
  let block = perCPUBlocksAddress() + cpu * 128
  guard let section = ArmPerCPUSection(), let stride = section.blockStride, stride <= 128,
    unsafe section.initializeBlock(
      base: block,
      control: ArmPerCPUControl(
        exceptionStackTop: exceptionStackTop(cpu: cpu), speculation: .none,
        threadStackTop: threadStackTop, processor: cpu)),
    armInstallPerCPUBase(block)
  else { return false }
  return unsafe installArmExceptionVectors(table: vectorsAddress())
}

// Debugger state.  The boot CPU writes `session` once before it issues the
// first command; both CPUs only read it afterwards.  Only one CPU executes
// the target at a time, and its exception handler owns the step-over state
// with exceptions architecturally masked on entry.
nonisolated(unsafe) var session: ArmKernelDebugSet? = nil
nonisolated(unsafe) var steppingOver = false
nonisolated(unsafe) var steppingCPU: UInt64 = 0
nonisolated(unsafe) var maskedBeforeStep = false

/// Arrange for the stopped code to run one instruction and trap.
func armStep(_ frame: inout ArmTrapFrame) {
  let state = UInt32(truncatingIfNeeded: frame.savedProgramState)
  maskedBeforeStep = state & debugMaskBit != 0
  guard frame.setDebuggerProgramState((state | stepBit) & ~debugMaskBit) else { fail(0x28) }
}

/// Put back the debug mask the stopped code had before its step.
func finishStep(_ frame: inout ArmTrapFrame) {
  let state = UInt32(truncatingIfNeeded: frame.savedProgramState)
  guard state & stepBit == 0 else { fail(0x29) }
  if maskedBeforeStep {
    guard frame.setDebuggerProgramState(state | debugMaskBit) else { fail(0x2a) }
  }
}

/// Step the matched instruction or access with nothing programmed, so that
/// it runs once instead of immediately matching again.
func stepOver(_ frame: inout ArmTrapFrame, features: ArmDebugFeatures, cpu: UInt64) {
  steppingOver = true
  steppingCPU = cpu
  ArmKernelDebugUnit.apply(ArmKernelDebugSet(features: features), stepping: true)
  armStep(&frame)
}

@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frameAddress: UInt64, _ slotNumber: UInt64) {
  guard let slot = ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slotNumber)),
    let base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(frameAddress))
  else { fail(0x20) }
  // Invariant: the vector entry passes its own complete trap allocation,
  // which nothing else touches until this handler returns.
  let bytes = unsafe UnsafeMutableRawBufferPointer(
    start: base, count: ArmTrapLayout.allocationSize)
  guard case .some(var frame) = unsafe ArmTrapFrame(bytes: bytes) else { fail(0x21) }
  let cpu = thisCPU()
  guard cpu < 2, frame.isKernelException,
    let trap = armKernelDebugTrap(slot: slot, syndrome: frame.exceptionSyndrome),
    let current = session
  else { fail(0x22) }

  switch trap {
  case .step:
    guard steppingOver, steppingCPU == cpu else { fail(0x23) }
    steppingOver = false
    countIndexed(.stepHits0, cpu)
    ArmKernelDebugUnit.setStepping(false)
    finishStep(&frame)
  case .breakpoint:
    countIndexed(.breakHits0, cpu)
    writeIndexed(.breakLink0, cpu, frame.exceptionLink)
    writeIndexed(.breakValue0, cpu, frame.integerRegister(0) ?? 0)
    stepOver(&frame, features: current.features, cpu: cpu)
  case .watchpoint(let isStore, let isCacheMaintenance):
    guard !isCacheMaintenance, let address = frame.faultAddress else { fail(0x24) }
    countIndexed(.watchHits0, cpu)
    writeIndexed(.watchAddress0, cpu, address)
    writeIndexed(.watchBefore0, cpu, load(watchedAddress(), 0))
    if !isStore { writeIndexed(.watchBefore0, cpu, UInt64.max) }
    stepOver(&frame, features: current.features, cpu: cpu)
  case .breakInstruction:
    fail(0x25)
  }
}

/// CPU 1, on its own stack, from `tarwin_aarch64_secondary_entry`.
@_cdecl("probe_secondary_main")
func secondaryMain(_ context: UInt64, _ mpidr: UInt64, _ handoff: UInt64) {
  guard context == secondaryContext, mpidr & 0xff_ffff == 1, handoff == handoffAddress(),
    thisCPU() == 1, installThisCPU(1, threadStackTop: secondaryStackTop())
  else { fail(0x80) }

  write(.secondaryFeatures, ArmKernelDebugUnit.features().rawValue)
  ArmKernelDebugUnit.reset()
  unmaskDebug()
  write(.online, 1)

  while true {
    let command = read(.command)
    if command == 1 || command == 2 {
      guard let set = session else { fail(0x81) }
      ArmKernelDebugUnit.apply(set, stepping: false)
      if command == 1 {
        write(.commandResult, target())
      } else {
        watchStore(watchedAddress(), read(.commandArgument))
        write(.commandResult, load(watchedAddress(), 0))
      }
      write(.command, 0)
      write(.secondaryStatus, command)
    } else if command == 3 {
      write(.command, 0)
      write(.secondaryStatus, 3)
      powerOffThisCPU()
      fail(0x82)
    }
    armSpinPause()
  }
}

func validateBreakpoint(cpu: UInt64, hits: UInt64) -> Bool {
  readIndexed(.breakHits0, cpu) == hits
    && readIndexed(.stepHits0, cpu) == hits
    && readIndexed(.breakLink0, cpu) == breakpointInstructionAddress()
    && readIndexed(.breakValue0, cpu) == 0x30
}

@_cdecl("probe_main")
func main() -> UInt64 {
  guard thisCPU() == 0 else { return 0x01 }
  guard installThisCPU(0, threadStackTop: bootStackTop()) else { return 0x02 }
  let bootFeatures = ArmKernelDebugUnit.features()
  ArmKernelDebugUnit.reset()
  unmaskDebug()

  // Start CPU 1 with the production secondary-entry handoff.
  let handoff = handoffAddress()
  store(handoff, ArmSecondaryEntryLayout.stackTop, secondaryStackTop())
  store(handoff, ArmSecondaryEntryLayout.context, secondaryContext)
  store(handoff, ArmSecondaryEntryLayout.keys, keysAddress())
  store(handoff, ArmSecondaryEntryLayout.reserved1, 0)
  guard ArmSecondaryEntryLayout.validate(
    handoffPhysical: handoff, stackTopPhysical: secondaryStackTop(),
    keysPhysical: keysAddress(), format: .bits48),
    secondaryPowerState() == 1,
    startSecondary(entry: secondaryEntryAddress(), handoff: handoff)
  else { return 0x03 }
  guard spinUntil(patience, { read(.online) == 1 }) else { return 0x04 }
  guard secondaryPowerState() == 0 else { return 0x05 }

  // Machine-wide resources are the intersection of the two CPUs' debug
  // architectures.  The breakpoint and watchpoint slots used below exist on
  // both because the session uses the synthetic features of AA-067.
  var machineDebug = ArmDebugProcessorSetFeatures()
  machineDebug.insert(bootFeatures)
  machineDebug.insert(ArmDebugFeatures(rawValue: read(.secondaryFeatures)))
  guard let features = machineDebug.sessionFeatures,
    features.breakpointCount >= 1, features.watchpointCount >= 1
  else { return 0x06 }

  var set = ArmKernelDebugSet(features: features)
  guard let breakpoint = ArmKernelBreakpoint(address: breakpointInstructionAddress()),
    let watchpoint = ArmKernelWatchpoint(address: watchedAddress(), length: 8, access: .store),
    set.insert(breakpoint), set.insert(watchpoint)
  else { return 0x07 }
  session = set

  // First the remote CPU executes the breakpoint under the replicated set.
  write(.commandArgument, 0)
  write(.secondaryStatus, 0)
  write(.command, 1)
  guard spinUntil(patience, { read(.secondaryStatus) == 1 }) else { return 0x08 }
  guard read(.commandResult) == 0x33, validateBreakpoint(cpu: 1, hits: 1) else { return 0x09 }
  guard readIndexed(.breakHits0, 0) == 0, readIndexed(.stepHits0, 0) == 0 else { return 0x0a }

  // Then the same set and slot values execute on the boot CPU.
  ArmKernelDebugUnit.apply(set, stepping: false)
  guard target() == 0x33, validateBreakpoint(cpu: 0, hits: 1) else { return 0x0b }

  // The watchpoint is replicated in the same way.  CPU 1's trap must happen
  // before its store: the handler records the old bytes, and the access is
  // completed by the step-over path.
  store(watchedAddress(), 0, 0x1111_1111_1111_1111)
  write(.commandArgument, 0x2222_2222_2222_2222)
  write(.secondaryStatus, 0)
  write(.command, 2)
  guard spinUntil(patience, { read(.secondaryStatus) == 2 }) else { return 0x0c }
  guard read(.commandResult) == 0x2222_2222_2222_2222,
    readIndexed(.watchHits0, 1) == 1,
    readIndexed(.watchBefore0, 1) == 0x1111_1111_1111_1111,
    watchpoint.mayHaveReported(readIndexed(.watchAddress0, 1), accessBytes: 8),
    readIndexed(.watchHits0, 0) == 0
  else { return 0x0d }

  store(watchedAddress(), 0, 0x3333_3333_3333_3333)
  ArmKernelDebugUnit.apply(set, stepping: false)
  watchStore(watchedAddress(), 0x4444_4444_4444_4444)
  guard load(watchedAddress(), 0) == 0x4444_4444_4444_4444,
    readIndexed(.watchHits0, 0) == 1,
    readIndexed(.watchBefore0, 0) == 0x3333_3333_3333_3333,
    watchpoint.mayHaveReported(readIndexed(.watchAddress0, 0), accessBytes: 8)
  else { return 0x0e }

  // Reset this CPU, ask CPU 1 off, and prove the stop is architectural.
  ArmKernelDebugUnit.reset()
  write(.secondaryStatus, 0)
  write(.command, 3)
  guard spinUntil(patience, { read(.secondaryStatus) == 3 }),
    spinUntil(10_000_000, { secondaryPowerState() == 1 })
  else { return 0x0f }
  return 0
}
