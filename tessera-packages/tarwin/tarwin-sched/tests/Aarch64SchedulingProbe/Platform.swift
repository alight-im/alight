// The aarch64 boundary of the scheduling probe
// (`../SchedulingProbe/Scenario.swift`): QEMU's virt machine at EL2 in the
// host regime, the generic interrupt controller and the EL2 physical timer.
import KCore
import TarwinArchAarch64
import TarwinSched
import TarwinTime

@_extern(c, "probe_vectors_address") func vectorsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_thread_entry_address") func threadEntryAddress() -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_shadow_stack_top") func shadowStackTop(_ index: UInt64) -> UInt64
// TarwinTime's counter veneer (`tarwin-time/tools/ArmCounter.swift`).
@_extern(c, "tarwin_clock_physical_ticks") func platformCounterTicks() -> UInt64

// QEMU's virt machine: the distributor, CPU 0's redistributor and the
// EL2 physical timer's private interrupt.
let distributorBase: UInt64 = 0x0800_0000
let redistributorBase: UInt64 = 0x080a_0000
let timerInterruptNumber: UInt32 = 26

let passMessage: StaticString = "AARCH64-SCHEDULING\n"

func platformCounterFrequency() -> UInt64 { armCounterFrequency() }
func platformMaskInterrupts() -> UInt64 { armMaskArchitectedExceptions() }
func platformRestoreInterrupts(_ mask: UInt64) { armRestoreArchitectedExceptionMask(mask) }
func platformEnableInterrupts() { armRestoreArchitectedExceptionMask(0) }
func platformWaitForInterrupt() { armWaitForInterrupt() }

func platformSetDeadline(_ deadline: UInt64?) -> Bool {
  unsafe setArmPhysicalDeadline(deadline, clock: clocks.pointee)
}

func platformPrepare(_ thread: UInt64) -> Bool {
  unsafe initializeArmMachineContext(
    storage: contextAddress(thread), stackTop: threadStackTop(thread),
    entry: threadEntryAddress(), argument: thread, shadowStackPointer: shadowStackTop(thread))
}

func platformSwitch(from: UInt64, to: UInt64) {
  guard unsafe armPublishThreadStackTop(stackTop(to)) else { fail(0x1d) }
  unsafe switchArmMachineContext(save: contextAddress(from), restore: contextAddress(to))
}

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it silences the timer and asks for thread work.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frame: UInt64, _ slot: UInt64) {
  guard ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) == .currentSPxIRQ,
    let interrupt = ArmGICGroup1InterruptIO.acknowledge(), interrupt == timerInterruptNumber,
    setArmPhysicalCompare(nil)
  else { fail(0x20) }
  timerInterrupt()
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

/// The boot thread: bring the processor and its timer interrupt up, then
/// run the probe.
@_cdecl("probe_main")
func main() -> UInt64 {
  let perCPU = perCPUAddress()
  // Invariant: Boot.S reserves the 64-byte per-CPU block at this address.
  unsafe UnsafeMutablePointer<UInt64>(
    bitPattern: UInt(perCPU) + UInt(ArmPerCPUExceptionLayout.exceptionStackTop))!.pointee =
    exceptionStackTop()
  guard armInstallPerCPUBase(perCPU),
    unsafe armPublishThreadStackTop(bootStackTop()),
    unsafe installArmExceptionVectors(table: vectorsAddress())
  else { return 0x01 }

  // The interrupt controller: distributor, this CPU's redistributor, then
  // the CPU interface. The priority width is readable only once the
  // system-register interface is on, so the first initialization uses the
  // four-bit space every implementation has.
  guard let distributor = ArmGICDistributorMMIO(base: distributorBase),
    let redistributor = ArmGICRedistributorMMIO(rdBase: redistributorBase)
  else { return 0x02 }
  distributor.write32(.control, ArmGICDistributorControl.tarwinBase)
  guard distributor.waitForRegisterWriteComplete(),
    distributor.read32(.control) & ArmGICDistributorControl.tarwinBase
      == ArmGICDistributorControl.tarwinBase
  else { return 0x03 }
  redistributor.wakeWrite()
  guard spinUntil(1_000_000, { redistributor.wakeReadComplete() }) else { return 0x04 }
  func policy(_ space: ArmGICPrioritySpace) -> ArmGICPseudoNMIPolicy? {
    ArmGICPseudoNMIPolicy(
      space: space, watchdogPriority: 0x20, profilingPriority: 0x30, ordinaryPriority: 0xa0,
      maskOrdinaryInterruptsPMR: 0x40, interruptsOnPMR: 0xf0)
  }
  guard let coarse = ArmGICPrioritySpace(implementedBits: 4), let first = policy(coarse),
    ArmGICCPUInterface.initializeForTarwin(policy: first)
  else { return 0x05 }
  guard let space = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
    let policy = policy(space), ArmGICCPUInterface.initializeForTarwin(policy: policy)
  else { return 0x06 }
  // The timer interrupt resets to Group 0, which would arrive as FIQ.
  guard redistributor.assignPrivateToGroup1(timerInterruptNumber),
    redistributor.writePrivatePriority(timerInterruptNumber, policy.ordinaryPriority),
    redistributor.setPrivateEnabled(timerInterruptNumber, enabled: true)
  else { return 0x07 }
  distributor.synchronize()

  return runProbe()
}
