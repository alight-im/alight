// The aarch64 boundary of the multiprocessor scheduling probe
// (`../SMPSchedulingProbe/Scenario.swift`): QEMU's virt machine at EL2 in the
// host regime, four processors started through PSCI, the generic interrupt
// controller with one redistributor a processor, each processor's EL2
// physical timer, and the kernel's reschedule and remote-call interrupts
// between them.
import KCore
import TarwinArchAarch64
import TarwinSched
import TarwinTime

@_extern(c, "probe_vectors_address") func vectorsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_thread_entry_address") func threadEntryAddress() -> UInt64
@_extern(c, "probe_secondary_entry_address") func secondaryEntryAddress() -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_shadow_stack_top") func shadowStackTop(_ index: UInt64) -> UInt64
// The architecture's PSCI call veneer (`Entry.S`).
@_extern(c, "tarwin_psci_smc")
func psciCall(_ function: UInt64, _ first: UInt64, _ second: UInt64, _ third: UInt64) -> UInt64
// TarwinTime's counter veneer (`tarwin-time/tools/ArmCounter.swift`).
@_extern(c, "tarwin_clock_physical_ticks") func platformCounterTicks() -> UInt64

// QEMU's virt machine: the distributor, the redistributors (one 128 KiB
// frame pair a processor, in processor order) and the EL2 physical timer's
// private interrupt. A processor's affinity is its number.
let distributorBase: UInt64 = 0x0800_0000
let redistributorBase: UInt64 = 0x080a_0000
let redistributorStride: UInt64 = 0x2_0000
let timerInterruptNumber: UInt32 = 26
/// Offset of the processor's number in its per-CPU block, past the words the
/// architecture's exception entry owns.
let processorNumberOffset: UInt = 64

let passMessage: StaticString = "AARCH64-SMP-SCHEDULING\n"

func platformCounterFrequency() -> UInt64 { armCounterFrequency() }
func platformMaskInterrupts() -> UInt64 { armMaskArchitectedExceptions() }
func platformRestoreInterrupts(_ mask: UInt64) { armRestoreArchitectedExceptionMask(mask) }
func platformEnableInterrupts() { armRestoreArchitectedExceptionMask(0) }
func platformWaitForInterrupt() { armWaitForInterrupt() }
func platformSpinHint() { armSpinPause() }

// WFI ends on the reschedule interrupt itself, so this probe's aarch64
// boundary needs no architecture-private wake word or whole-machine idle
// composition. The shared scenario still runs the same hook sequence.
func platformInitializeKernelIdle() {}
func platformFinishKernelIdle() {}
func platformNoteKernelIdle() {}
func platformPrepareIdleWait(on cpu: Int) {}
func platformPublishThreadWork(to cpu: Int) {}
func platformIdleStates(on cpu: Int) -> UnsafeBufferPointer<IdleState> { probeIdleStates() }
func platformEnterIdle(plan: IdleGovernorPlan) { platformWaitForInterrupt() }

// Invariant: `bringUp` installs the processor's per-CPU block, 128 bytes
// reserved by Boot.S, before anything asks, and stores the number at this
// offset; the block is never moved.
func platformCurrentCPU() -> Int {
  Int(unsafe UnsafePointer<UInt64>(bitPattern: UInt(armPerCPUBase()) + processorNumberOffset)!.pointee)
}

func platformSetDeadline(_ deadline: UInt64?) -> Bool {
  unsafe setArmPhysicalDeadline(deadline, clock: clocks.pointee)
}

func platformProgramCompare(_ word: UInt64) -> Bool {
  unsafe setArmPhysicalCompare(word)
}

func platformDisarmCompare() {
  guard unsafe setArmPhysicalCompare(nil) else { fail(0x1e) }
}

func platformPrepare(_ thread: UInt64) -> Bool {
  unsafe initializeArmMachineContext(
    storage: contextAddress(thread), stackTop: threadStackTop(thread),
    entry: threadEntryAddress(), argument: thread, shadowStackPointer: shadowStackTop(thread))
}

/// The context a processor saves into or restores from: a thread's own, or
/// the processor's idle context for thread zero.
func context(_ thread: UInt64, on cpu: Int) -> UInt64 {
  contextAddress(thread == 0 ? threadLimit + UInt64(cpu) : thread)
}

func platformSwitch(from: UInt64, to: UInt64, on cpu: Int) {
  let top = to == 0 ? idleStackTop(UInt64(cpu)) : threadStackTop(to)
  guard unsafe armPublishThreadStackTop(top) else { fail(0x1d) }
  unsafe switchArmMachineContext(save: context(from, on: cpu), restore: context(to, on: cpu))
}

/// Start a processor that is off. This is harness, like the semihosting
/// exit: the kernel's own PSCI client (`startOffArmSMCCPU`) accepts firmware
/// from PSCI 1.1 on, and the probe also has to run on emulators whose
/// firmware interface is older. CPU_ON has been the same call since PSCI
/// 0.2: the processor's affinity, where it starts and a word passed to it.
func platformStartCPU(_ cpu: Int) -> Bool {
  let cpuOn: UInt64 = 0xc400_0003
  return psciCall(cpuOn, UInt64(cpu), secondaryEntryAddress(), UInt64(cpu)) == 0
}

func platformSendReschedule(to cpu: Int) -> Bool {
  guard let affinity = ArmGICAffinity(aff0: UInt8(truncatingIfNeeded: cpu), aff1: 0, aff2: 0, aff3: 0)
  else { return false }
  return armSendKernelIPI(.reschedule, to: affinity, rangeSelectorsSupported: false)
}

func platformSendRemoteCall(to cpu: Int) -> Bool {
  guard let affinity = ArmGICAffinity(aff0: UInt8(truncatingIfNeeded: cpu), aff1: 0, aff2: 0, aff3: 0)
  else { return false }
  return armSendKernelIPI(.remoteCall, to: affinity, rangeSelectorsSupported: false)
}

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it records the interrupt, silencing the timer when it is the timer's,
/// and asks for thread work.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frame: UInt64, _ slot: UInt64) {
  guard ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) == .currentSPxIRQ,
    let interrupt = ArmGICGroup1InterruptIO.acknowledge()
  else { fail(0x20) }
  if interrupt == timerInterruptNumber {
    guard setArmPhysicalCompare(nil) else { fail(0x20) }
    timerInterrupt()
  } else if ArmKernelIPI(acknowledged: interrupt) == .reschedule {
    rescheduleInterrupt()
  } else if ArmKernelIPI(acknowledged: interrupt) == .remoteCall {
    // Finish first: a call posted while the queue drains must observe an
    // empty queue and raise a new remote-call interrupt.
    ArmGICGroup1InterruptIO.finish(interrupt)
    remoteCallInterrupt()
    return
  } else {
    fail(0x1f)
  }
  ArmGICGroup1InterruptIO.finish(interrupt)
  unsafe armRequestThreadWork()
}

/// Runs on the interrupted thread's kernel stack with interrupts masked.
@_cdecl("tarwin_aarch64_thread_work")
func architectureThreadWork(_ frame: UInt64, _ slot: UInt64) {
  guard unsafe armTakeThreadWork() else { fail(0x21) }
  threadWork()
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

func priorities(_ space: ArmGICPrioritySpace) -> ArmGICPseudoNMIPolicy? {
  ArmGICPseudoNMIPolicy(
    space: space, watchdogPriority: 0x20, profilingPriority: 0x30, ordinaryPriority: 0xa0,
    maskOrdinaryInterruptsPMR: 0x40, interruptsOnPMR: 0xf0)
}

/// Bring up what a processor owns: its per-CPU block and exception vectors,
/// its redistributor and CPU interface, its timer interrupt and the kernel's
/// interprocessor interrupts. Zero, or a failure number.
func bringUp(_ cpu: Int) -> UInt64 {
  let perCPU = perCPUAddress(UInt64(cpu))
  // Invariant: Boot.S reserves this processor's 128-byte per-CPU block at
  // this address, and only this processor writes it.
  unsafe UnsafeMutablePointer<UInt64>(
    bitPattern: UInt(perCPU) + UInt(ArmPerCPUExceptionLayout.exceptionStackTop))!.pointee =
    exceptionStackTop(UInt64(cpu))
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU) + processorNumberOffset)!.pointee =
    UInt64(cpu)
  guard ArmPerCPUExceptionLayout.minimumSize <= Int(processorNumberOffset),
    armInstallPerCPUBase(perCPU),
    unsafe armPublishThreadStackTop(idleStackTop(UInt64(cpu))),
    unsafe installArmExceptionVectors(table: vectorsAddress())
  else { return 0x01 }

  // The redistributor, then the CPU interface. The priority width is
  // readable only once the system-register interface is on, so the first
  // initialization uses the four-bit space every implementation has.
  guard
    let redistributor = ArmGICRedistributorMMIO(
      rdBase: redistributorBase + UInt64(cpu) * redistributorStride)
  else { return 0x02 }
  redistributor.wakeWrite()
  guard spinUntil(1_000_000, { redistributor.wakeReadComplete() }) else { return 0x04 }
  guard let coarse = ArmGICPrioritySpace(implementedBits: 4), let first = priorities(coarse),
    ArmGICCPUInterface.initializeForTarwin(policy: first)
  else { return 0x05 }
  guard let space = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
    let policy = priorities(space), ArmGICCPUInterface.initializeForTarwin(policy: policy)
  else { return 0x06 }
  // The timer interrupt resets to Group 0, which would arrive as FIQ.
  guard redistributor.installKernelIPIs(policy: policy, registerWritePolls: 1_000_000),
    redistributor.assignPrivateToGroup1(timerInterruptNumber),
    redistributor.writePrivatePriority(timerInterruptNumber, policy.ordinaryPriority),
    redistributor.setPrivateEnabled(timerInterruptNumber, enabled: true)
  else { return 0x07 }
  return 0
}

/// The boot processor: turn the distributor on, bring this processor up,
/// then run the probe, which starts the others.
@_cdecl("probe_main")
func main() -> UInt64 {
  guard let distributor = ArmGICDistributorMMIO(base: distributorBase) else { return 0x02 }
  distributor.write32(.control, ArmGICDistributorControl.tarwinBase)
  guard distributor.waitForRegisterWriteComplete(),
    distributor.read32(.control) & ArmGICDistributorControl.tarwinBase
      == ArmGICDistributorControl.tarwinBase
  else { return 0x03 }
  let failure = bringUp(0)
  guard failure == 0 else { return failure }
  distributor.synchronize()
  return runProbe()
}

/// A processor the boot processor started, on its own idle stack.
@_cdecl("probe_secondary_main")
func secondaryMain(_ cpu: UInt64) -> UInt64 {
  guard cpu != 0, cpu < UInt64(cpuCount) else { return 0x13 }
  let failure = bringUp(Int(cpu))
  guard failure == 0 else { return failure &+ 0x80 }
  runSecondary(Int(cpu))
}
