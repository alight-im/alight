// The rv64 boundary of the multiprocessor scheduling probe
// (`../SMPSchedulingProbe/Scenario.swift`): four harts of QEMU's virt
// machine in S-mode, started through the firmware's hart state management,
// each with the time counter and its supervisor timer compare (Sstc) as the
// one-shot timer, and the supervisor software interrupt that carries the
// kernel's reschedule and remote-call work between them.
import KCore
import TarwinArchRv64
import TarwinSched
import TarwinTime

@_extern(c, "probe_unexpected") func reportUnexpected(_ cause: UInt64, _ pc: UInt64)
@_extern(c, "probe_trap_entry_address") func trapEntryAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_thread_entry_address") func threadEntryAddress() -> UInt64
@_extern(c, "probe_secondary_entry_address") func secondaryEntryAddress() -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_shadow_stack_pointer") func shadowStackPointer(_ index: UInt64) -> UInt64
@_extern(c, "probe_current_cpu") func currentCPU() -> UInt64
@_extern(c, "probe_send_interrupt") func sendInterrupt(_ hart: UInt64) -> UInt64
@_extern(c, "probe_clear_software_interrupt") func clearSoftwareInterrupt()
@_extern(c, "probe_yield") func yieldEmulatorTurn()
/// The timebase frequency of the machine's device tree.
@_extern(c, "probe_timebase_frequency") func timebaseFrequency() -> UInt64
// TarwinTime's counter veneer (`tarwin-time/tools/RvTimer.swift`).
@_extern(c, "tarwin_rv_ticks") func platformCounterTicks() -> UInt64

let passMessage: StaticString = "RV64-SMP-SCHEDULING\n"

/// Every hart's timer rate, set once by `main` before any other hart or
/// thread exists.
nonisolated(unsafe) var hartHz: UInt32 = 0

func platformCounterFrequency() -> UInt64 { UInt64(hartHz) }
func platformMaskInterrupts() -> UInt64 { rv64MaskInterrupts() }
func platformRestoreInterrupts(_ mask: UInt64) { rv64RestoreInterrupts(mask) }
func platformEnableInterrupts() { rv64UnmaskInterrupts() }
func platformWaitForInterrupt() { rv64WaitForInterrupt() }
/// The architecture's spin hint does not make this emulator change hart, so
/// the firmware is asked to.
func platformSpinHint() { yieldEmulatorTurn() }
func platformCurrentCPU() -> Int { Int(currentCPU()) }

// WFI ends on the reschedule interrupt itself, so this probe's rv64
// boundary needs no architecture-private wake word or whole-machine idle
// composition. The shared scenario still runs the same hook sequence.
func platformInitializeKernelIdle() {}
func platformFinishKernelIdle() {}
func platformNoteKernelIdle() {}
func platformPrepareIdleWait(on cpu: Int) {}
func platformPublishThreadWork(to cpu: Int) {}
func platformIdleStates(on cpu: Int) -> UnsafeBufferPointer<IdleState> { probeIdleStates() }
func platformEnterIdle(plan: IdleGovernorPlan) { platformWaitForInterrupt() }

func platformSetDeadline(_ deadline: UInt64?) -> Bool {
  unsafe setRvSstcDeadline(deadline, clock: clocks.pointee, hartHz: hartHz)
}

func platformProgramCompare(_ word: UInt64) -> Bool {
  unsafe setRvSstcCompare(word, hartHz: hartHz)
}

func platformDisarmCompare() {
  guard unsafe setRvSstcCompare(nil, hartHz: hartHz) else { fail(0x1e) }
}

/// The shadow stack a processor idles on, and the one it takes traps from
/// user mode on.
func idleShadowStack(_ cpu: Int) -> UInt64 { shadowStackPointer(threadLimit + UInt64(cpu)) }
func exceptionShadowStack(_ cpu: Int) -> UInt64 {
  shadowStackPointer(threadLimit + UInt64(cpuCount) + UInt64(cpu))
}

func platformPrepare(_ thread: UInt64) -> Bool {
  unsafe initializeRv64MachineContext(
    contextAddress(thread), stackTop: threadStackTop(thread), entry: threadEntryAddress(),
    argument: thread, shadowSP: shadowStackPointer(thread))
  return true
}

/// The context a processor saves into or restores from: a thread's own, or
/// the processor's idle context for thread zero.
func context(_ thread: UInt64, on cpu: Int) -> UInt64 {
  contextAddress(thread == 0 ? threadLimit + UInt64(cpu) : thread)
}

func platformSwitch(from: UInt64, to: UInt64, on cpu: Int) {
  let top = to == 0 ? idleStackTop(UInt64(cpu)) : threadStackTop(to)
  guard unsafe rv64PublishThreadStackTop(top) else { fail(0x1d) }
  unsafe switchRv64MachineContext(save: context(from, on: cpu), restore: context(to, on: cpu))
}

/// Start a hart that is stopped, with the kernel's own client of the
/// firmware. A processor's number is its hart's.
func platformStartCPU(_ cpu: Int) -> Bool {
  startStoppedRvHart(
    UInt64(cpu), bootHart: 0, physicalEntry: secondaryEntryAddress(), opaque: UInt64(cpu))
}

/// The reschedule interrupt. This is harness: the kernel's interprocessor
/// interrupts are messages to a hart's interrupt file, which this emulator
/// does not have, so the firmware raises the supervisor software interrupt.
func platformSendReschedule(to cpu: Int) -> Bool { sendInterrupt(UInt64(cpu)) == 0 }

/// The harness has no message-signalled interrupt file, so the same software
/// interrupt carries remote-call availability; the receiver drains the queue
/// before doing the reschedule pass that interrupt also represents.
func platformSendRemoteCall(to cpu: Int) -> Bool { sendInterrupt(UInt64(cpu)) == 0 }

// Invariant: `frame` is the trap frame the entry assembly made and `offset`
// a word offset of `Rv64TrapLayout` inside it.
func load(_ frame: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(frame) + UInt(offset))!.pointee
}

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it records the interrupt, silencing the timer when it is the timer's,
/// and asks for thread work.
@_cdecl("tarwin_rv64_exception_dispatch")
func dispatch(_ frame: UInt64) {
  let cause = load(frame, Rv64TrapLayout.scause)
  if cause == RvTrapCause.supervisorTimerInterrupt.rawValue {
    guard setRvSstcCompare(nil, hartHz: hartHz) else { fail(0x20) }
    timerInterrupt()
  } else if cause == RvTrapCause.supervisorSoftwareInterrupt.rawValue {
    clearSoftwareInterrupt()
    remoteCallInterruptIfQueued()
    rescheduleInterrupt()
  } else {
    reportUnexpected(cause, load(frame, Rv64TrapLayout.sepc))
    while true {}
  }
  unsafe rv64RequestThreadWork()
}

/// Runs on the interrupted thread's kernel stack with interrupts masked.
@_cdecl("tarwin_rv64_thread_work")
func architectureThreadWork(_ frame: UInt64) {
  guard unsafe rv64TakeThreadWork(), !rv64InterruptsUnmasked() else { fail(0x21) }
  threadWork()
}

/// Bring up what a hart owns: its per-CPU block and trap vector, its timer
/// and the software interrupt, and its idle context. Zero, or a failure
/// number.
func bringUp(_ cpu: Int) -> UInt64 {
  let perCPU = perCPUAddress(UInt64(cpu))
  // Invariant: Boot.S reserves this processor's 128-byte per-CPU block at
  // this address, and only this processor writes it.
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeRv64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(UInt64(cpu)),
      kernelSSP: exceptionShadowStack(cpu)),
    unsafe installRv64PerCPUBase(perCPU), platformCurrentCPU() == cpu
  else { return 0x01 }
  guard unsafe installRv64TrapVector(address: trapEntryAddress()),
    unsafe rv64PublishThreadStackTop(idleStackTop(UInt64(cpu))),
    // The idle context's own supervisor shadow stack; the trap path takes
    // the per-CPU one only for an entry from user mode.
    rv64WriteShadowStackPointer(idleShadowStack(cpu))
  else { return 0x02 }
  guard setRvSstcCompare(nil, hartHz: hartHz) else { return 0x04 }
  clearSoftwareInterrupt()
  rv64EnableInterruptSources(Rv64InterruptEnable.software)

  // The idle context is initialized too: a switch refuses to save into a
  // context that does not record this hart's vector length. Its entry is
  // never used; the first switch overwrites it.
  unsafe initializeRv64MachineContext(
    contextAddress(threadLimit + UInt64(cpu)), stackTop: idleStackTop(UInt64(cpu)),
    entry: threadEntryAddress(), argument: 0, shadowSP: idleShadowStack(cpu))
  return 0
}

/// The boot hart: read the timer rate, bring this hart up, then run the
/// probe, which starts the others.
@_cdecl("probe_main")
func main() -> UInt64 {
  // The rate is the device tree's; a rate that does not fit the hart's
  // timer is refused, not rounded.
  let frequency = timebaseFrequency()
  guard frequency != 0, frequency <= UInt64(UInt32.max) else { return 0x03 }
  hartHz = UInt32(frequency)
  let failure = bringUp(0)
  guard failure == 0 else { return failure }
  return runProbe()
}

/// A hart the boot hart started, on its own idle stack.
@_cdecl("probe_secondary_main")
func secondaryMain(_ cpu: UInt64) -> UInt64 {
  guard cpu != 0, cpu < UInt64(cpuCount) else { return 0x13 }
  let failure = bringUp(Int(cpu))
  guard failure == 0 else { return failure &+ 0x80 }
  runSecondary(Int(cpu))
}
