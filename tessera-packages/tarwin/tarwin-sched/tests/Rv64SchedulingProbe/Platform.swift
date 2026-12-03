// The rv64 boundary of the scheduling probe
// (`../SchedulingProbe/Scenario.swift`): one hart of QEMU's virt machine in
// S-mode, with the time counter and the supervisor timer compare (Sstc) as
// the one-shot timer.
import KCore
import TarwinArchRv64
import TarwinSched
import TarwinTime

@_extern(c, "probe_unexpected") func reportUnexpected(_ cause: UInt64, _ pc: UInt64)
@_extern(c, "probe_trap_entry_address") func trapEntryAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_exception_shadow_top") func exceptionShadowTop() -> UInt64
@_extern(c, "probe_thread_entry_address") func threadEntryAddress() -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_shadow_stack_pointer") func shadowStackPointer(_ index: UInt64) -> UInt64
/// The timebase frequency of the machine's device tree.
@_extern(c, "probe_timebase_frequency") func timebaseFrequency() -> UInt64
// TarwinTime's counter veneer (`tarwin-time/tools/RvTimer.swift`).
@_extern(c, "tarwin_rv_ticks") func platformCounterTicks() -> UInt64

let passMessage: StaticString = "RV64-SCHEDULING\n"

/// The hart's timer rate, set once by `main` before any thread exists.
nonisolated(unsafe) var hartHz: UInt32 = 0

func platformCounterFrequency() -> UInt64 { UInt64(hartHz) }
func platformMaskInterrupts() -> UInt64 { rv64MaskInterrupts() }
func platformRestoreInterrupts(_ mask: UInt64) { rv64RestoreInterrupts(mask) }
func platformEnableInterrupts() { rv64UnmaskInterrupts() }
func platformWaitForInterrupt() { rv64WaitForInterrupt() }

func platformSetDeadline(_ deadline: UInt64?) -> Bool {
  unsafe setRvSstcDeadline(deadline, clock: clocks.pointee, hartHz: hartHz)
}

func platformPrepare(_ thread: UInt64) -> Bool {
  unsafe initializeRv64MachineContext(
    contextAddress(thread), stackTop: threadStackTop(thread), entry: threadEntryAddress(),
    argument: thread, shadowSP: shadowStackPointer(thread))
  return true
}

func platformSwitch(from: UInt64, to: UInt64) {
  guard unsafe rv64PublishThreadStackTop(stackTop(to)) else { fail(0x1d) }
  unsafe switchRv64MachineContext(save: contextAddress(from), restore: contextAddress(to))
}

// Invariant: `frame` is the trap frame the entry assembly made and `offset`
// a word offset of `Rv64TrapLayout` inside it.
func load(_ frame: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(frame) + UInt(offset))!.pointee
}

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it silences the timer and asks for thread work.
@_cdecl("tarwin_rv64_exception_dispatch")
func dispatch(_ frame: UInt64) {
  let cause = load(frame, Rv64TrapLayout.scause)
  guard cause == RvTrapCause.supervisorTimerInterrupt.rawValue else {
    reportUnexpected(cause, load(frame, Rv64TrapLayout.sepc))
    while true {}
  }
  guard setRvSstcCompare(nil, hartHz: hartHz) else { fail(0x20) }
  timerInterrupt()
  unsafe rv64RequestThreadWork()
}

/// Runs on the interrupted thread's kernel stack with interrupts masked.
@_cdecl("tarwin_rv64_thread_work")
func architectureThreadWork(_ frame: UInt64) {
  guard unsafe rv64TakeThreadWork(), !rv64InterruptsUnmasked() else { fail(0x21) }
  threadWork()
}

/// The boot thread: bring the hart and its timer interrupt up, then run the
/// probe.
@_cdecl("probe_main")
func main() -> UInt64 {
  let perCPU = perCPUAddress()
  // Invariant: Boot.S reserves the 128-byte per-CPU block at this address.
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeRv64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(), kernelSSP: exceptionShadowTop() - 8),
    unsafe installRv64PerCPUBase(perCPU)
  else { return 0x01 }
  guard unsafe installRv64TrapVector(address: trapEntryAddress()),
    unsafe rv64PublishThreadStackTop(bootStackTop()),
    // The boot thread's own supervisor shadow stack; the trap path takes the
    // per-CPU one only for an entry from user mode.
    rv64WriteShadowStackPointer(shadowStackPointer(0))
  else { return 0x02 }

  // The rate is the device tree's; a rate that does not fit the hart's
  // timer is refused, not rounded.
  let frequency = timebaseFrequency()
  guard frequency != 0, frequency <= UInt64(UInt32.max) else { return 0x03 }
  hartHz = UInt32(frequency)
  guard setRvSstcCompare(nil, hartHz: hartHz) else { return 0x04 }

  // The idle context is initialized too: a switch refuses to save into a
  // context that does not record this hart's vector length. Its entry is
  // never used; the first switch overwrites it.
  unsafe initializeRv64MachineContext(
    contextAddress(0), stackTop: bootStackTop(), entry: threadEntryAddress(), argument: 0,
    shadowSP: shadowStackPointer(0))
  return runProbe()
}
