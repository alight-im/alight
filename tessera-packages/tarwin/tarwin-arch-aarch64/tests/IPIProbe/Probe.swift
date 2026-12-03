// A small two-CPU kernel that proves Tarwin's interprocessor interrupts
// (Tarwin section 18.3: rescheduling, remote function calls and stopping
// CPUs), on QEMU.
//
// The boot CPU programs the GICv3 with the package's Swift code, makes the
// kernel IPIs deliverable to itself and starts CPU 1 through PSCI and
// `tarwin_aarch64_secondary_entry`. CPU 1 does the same for its own
// redistributor and CPU interface and then waits for work. The boot CPU then
// checks, in order:
//
// 1. a reschedule IPI reaches CPU 1 and only CPU 1;
// 2. a remote call posted to CPU 1's kcore `KernelRemoteCallQueue` runs on
//    CPU 1, which answers with a reschedule IPI to the boot CPU;
// 3. three remote calls posted back to back need one IPI and run oldest
//    first;
// 4. while CPU 1 holds a kcore interrupt-masking spin lock, a reschedule
//    IPI stays pending in its redistributor and arrives when the lock is
//    released;
// 5. while CPU 1 holds that lock again with a reschedule IPI pending, a
//    broadcast stop IPI is delivered through the mask, CPU 1 turns itself
//    off, and the boot CPU does not receive its own broadcast.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number. Numbers from 0x80 are CPU 1's.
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
@_extern(c, "probe_queue_address") func queueAddress() -> UInt64
@_extern(c, "probe_calls_address") func callsAddress() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "tarwin_aarch64_mmio_load32") func mmioLoad32(_ address: UInt64) -> UInt32
@_extern(c, "tarwin_psci_smc")
func firmwareCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

// Power control. Tarwin's `ArmPSCIClient` admits PSCI 1.1 or later; where
// the emulator's firmware is older (QEMU before 7.0 implements PSCI 0.2) the
// harness makes the same three calls, whose numbers and results PSCI 0.2
// already defines, through the package's conduit. Power control is how the
// probe gets a second CPU and observes it off, not what it proves.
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

// QEMU's virt machine: the distributor and the CPUs' redistributors, one
// 128 KiB pair of frames each.
let distributorBase: UInt64 = 0x0800_0000
let redistributorBase: UInt64 = 0x080a_0000
let redistributorStride: UInt64 = 0x2_0000
let pendingSet0: UInt64 = 0x1_0200

let stackBytes: UInt64 = 32768
let secondaryContext: UInt64 = 0x51
let patience: UInt64 = 200_000_000

/// The words both CPUs share; each is a kcore atomic.
enum Word: UInt64 {
  case online, reschedulesOnBoot, reschedulesOnSecondary, stopsOnBoot
  case command, holding, release
  case callsRun, callOrder, callCPUs
  case stopEvidence, reschedulesAtStop
}

// Invariant: Boot.S reserves sixteen zeroed 8-byte-aligned words at
// `probe_words`, never used as anything but `KernelAtomicUInt64`, whose
// layout is one such word; `Word` has fewer than sixteen cases.
func word(_ which: Word) -> UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: UInt(wordsAddress() + which.rawValue * 8))!
}
func read(_ which: Word) -> UInt64 { unsafe word(which).pointee.loadAcquire() }
func write(_ which: Word, _ value: UInt64) { unsafe word(which).pointee.storeRelease(value) }
func count(_ which: Word) { _ = unsafe word(which).pointee.wrappingAddSeqCst(1) }

// Invariant: Boot.S reserves 64 zeroed 64-byte-aligned bytes at
// `probe_queue`, initialized as CPU 1's queue by the boot CPU before CPU 1
// starts and never moved.
func secondaryQueue() -> UnsafeMutablePointer<KernelRemoteCallQueue> {
  unsafe UnsafeMutablePointer<KernelRemoteCallQueue>(bitPattern: UInt(queueAddress()))!
}

// Invariant: Boot.S reserves 512 zeroed bytes at `probe_calls`, room for
// the four requests the boot CPU initializes there; callers pass an index
// below four.
func call(_ index: Int) -> UnsafeMutablePointer<KernelRemoteCall> {
  unsafe UnsafeMutablePointer<KernelRemoteCall>(bitPattern: UInt(callsAddress()))! + index
}

// Invariant: `address` is a 16-byte-aligned block Boot.S reserves and
// `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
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

func policy(_ space: ArmGICPrioritySpace) -> ArmGICPseudoNMIPolicy? {
  ArmGICPseudoNMIPolicy(
    space: space, watchdogPriority: 0x20, profilingPriority: 0x30, ordinaryPriority: 0xa0,
    maskOrdinaryInterruptsPMR: 0x40, interruptsOnPMR: 0xf0)
}

func thisCPU() -> UInt64 { armProcessorAffinity() & 0xff }
func affinity(_ cpu: UInt64) -> ArmGICAffinity { ArmGICAffinity(mpidr: cpu) }

/// What every CPU does for itself: its control block, vectors, redistributor
/// and CPU interface, then the kernel IPIs. Returns the policy, or nil with
/// the step that failed in `step`.
func bringUpThisCPU(_ cpu: UInt64, threadStackTop: UInt64, step: inout UInt64)
  -> ArmGICPseudoNMIPolicy?
{
  let perCPU = perCPUBlocksAddress() + cpu * 64
  store(
    perCPU, ArmPerCPUExceptionLayout.exceptionStackTop,
    exceptionStacksAddress() + (cpu + 1) * stackBytes)
  step = 1
  guard armInstallPerCPUBase(perCPU),
    unsafe armPublishThreadStackTop(threadStackTop),
    unsafe installArmExceptionVectors(table: vectorsAddress())
  else { return nil }
  step = 2
  guard let redistributor = ArmGICRedistributorMMIO(
    rdBase: redistributorBase + cpu * redistributorStride)
  else { return nil }
  redistributor.wakeWrite()
  guard spinUntil(1_000_000, { redistributor.wakeReadComplete() }) else { return nil }
  // The priority width is readable only once the system-register interface
  // is on, so the first initialization uses the four-bit space every
  // implementation has.
  step = 3
  guard let coarse = ArmGICPrioritySpace(implementedBits: 4), let first = policy(coarse),
    ArmGICCPUInterface.initializeForTarwin(policy: first),
    let space = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
    let policy = policy(space), ArmGICCPUInterface.initializeForTarwin(policy: policy)
  else { return nil }
  step = 4
  guard redistributor.installKernelIPIs(policy: policy, registerWritePolls: 1_000_000)
  else { return nil }
  step = 5
  return policy
}

/// Runs on the receiving CPU's exception stack with IRQs masked.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frame: UInt64, _ slot: UInt64) {
  let cpu = thisCPU()
  let top = exceptionStacksAddress() + (cpu + 1) * stackBytes
  let sp = stackPointer()
  guard sp < top, sp >= top - stackBytes else { fail(0x20) }
  guard ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) == .currentSPxIRQ,
    let interrupt = ArmGICGroup1InterruptIO.acknowledge(),
    let ipi = ArmKernelIPI(acknowledged: interrupt)
  else { fail(0x21) }
  switch ipi {
  case .reschedule:
    count(cpu == 0 ? .reschedulesOnBoot : .reschedulesOnSecondary)
    ArmGICGroup1InterruptIO.finish(interrupt)
  case .remoteCall:
    guard cpu == 1 else { fail(0x22) }
    // Finished first: a post during the drain below finds the queue empty
    // and its IPI must be a new interrupt.
    ArmGICGroup1InterruptIO.finish(interrupt)
    _ = unsafe secondaryQueue().pointee.drain { routine, argument in
      write(.callOrder, read(.callOrder) << 4 | argument)
      write(.callCPUs, read(.callCPUs) << 4 | (thisCPU() + 1))
      if routine == 2 {
        guard armSendKernelIPI(.reschedule, to: affinity(0), rangeSelectorsSupported: false)
        else { fail(0x23) }
      }
      count(.callsRun)
    }
  case .stop:
    guard cpu == 1 else {
      count(.stopsOnBoot)
      ArmGICGroup1InterruptIO.finish(interrupt)
      return
    }
    // What the stop interrupted: the lock held, the priority mask up.
    let masked = ArmGICCPUInterface.readPriorityMask() == 0x40
    write(.reschedulesAtStop, read(.reschedulesOnSecondary))
    write(.stopEvidence, 1 | read(.holding) << 1 | (masked ? 4 : 0))
    ArmGICGroup1InterruptIO.finish(interrupt)
    powerOffThisCPU()
    fail(0x25)
  }
}

/// No probe step requests thread work.
@_cdecl("tarwin_aarch64_thread_work")
func threadWork(_ frame: UInt64, _ slot: UInt64) { fail(0x26) }

/// CPU 1, on its own stack, from `tarwin_aarch64_secondary_entry`.
@_cdecl("probe_secondary_main")
func secondaryMain(_ context: UInt64, _ mpidr: UInt64, _ handoff: UInt64) {
  guard context == secondaryContext, mpidr & 0xff_ffff == 1, handoff == handoffAddress(),
    thisCPU() == 1
  else { fail(0x80) }
  var step: UInt64 = 0
  guard let policy = bringUpThisCPU(1, threadStackTop: secondaryStackTop(), step: &step)
  else { fail(0x80 + step) }
  armRestoreArchitectedExceptionMask(0)
  let lock = InterruptMaskingSpinLock(mask: ArmGICOrdinaryInterruptMask(policy: policy))
  write(.online, 1)
  while true {
    if read(.command) == 1 {
      let token = lock.lock(pause: { armSpinPause() })
      write(.holding, 1)
      guard spinUntil(patience, { read(.release) == 1 }) else { fail(0x88) }
      write(.release, 0)
      write(.command, 0)
      write(.holding, 0)
      lock.unlock(token)
    }
    armSpinPause()
  }
}

func secondaryPendingSGIs() -> UInt32 {
  mmioLoad32(redistributorBase + redistributorStride + pendingSet0) & 0xffff
}

@_cdecl("probe_main")
func main() -> UInt64 {
  guard thisCPU() == 0 else { return 0x01 }
  guard let distributor = ArmGICDistributorMMIO(base: distributorBase) else { return 0x02 }
  distributor.write32(.control, ArmGICDistributorControl.tarwinBase)
  guard distributor.waitForRegisterWriteComplete(),
    distributor.read32(.control) & ArmGICDistributorControl.tarwinBase
      == ArmGICDistributorControl.tarwinBase
  else { return 0x03 }
  var step: UInt64 = 0
  guard bringUpThisCPU(0, threadStackTop: bootStackTop(), step: &step) != nil
  else { return 0x10 + step }
  armRestoreArchitectedExceptionMask(0)

  // CPU 1's queue and the requests exist before it can be interrupted.
  // Invariant: the storage is reserved, zeroed and so far unused (see
  // `secondaryQueue` and `call`).
  unsafe secondaryQueue().initialize(to: KernelRemoteCallQueue())
  for index in 0..<4 { unsafe call(index).initialize(to: KernelRemoteCall()) }

  // Start CPU 1.
  let handoff = handoffAddress()
  store(handoff, ArmSecondaryEntryLayout.stackTop, secondaryStackTop())
  store(handoff, ArmSecondaryEntryLayout.context, secondaryContext)
  store(handoff, ArmSecondaryEntryLayout.keys, keysAddress())
  store(handoff, ArmSecondaryEntryLayout.reserved1, 0)
  guard secondaryPowerState() == 1,
    startSecondary(entry: secondaryEntryAddress(), handoff: handoff)
  else { return 0x30 }
  guard spinUntil(patience, { read(.online) == 1 }) else { return 0x31 }
  guard secondaryPowerState() == 0 else { return 0x32 }

  // 1. Reschedule reaches the CPU named and no other.
  guard armSendKernelIPI(.reschedule, to: affinity(1), rangeSelectorsSupported: false)
  else { return 0x40 }
  guard spinUntil(patience, { read(.reschedulesOnSecondary) == 1 }) else { return 0x41 }
  guard read(.reschedulesOnBoot) == 0 else { return 0x42 }

  // 2. A remote call runs on CPU 1 and its routine can send an IPI back.
  let queue = secondaryQueue()
  guard unsafe queue.pointee.post(call(0), routine: 2, argument: 7) == .queued(interruptTarget: true)
  else { return 0x50 }
  guard armSendKernelIPI(.remoteCall, to: affinity(1), rangeSelectorsSupported: false)
  else { return 0x51 }
  guard spinUntil(patience, { unsafe call(0).pointee.isIdle() }) else { return 0x52 }
  guard read(.callsRun) == 1, read(.callOrder) == 7, read(.callCPUs) == 2 else { return 0x53 }
  guard spinUntil(patience, { read(.reschedulesOnBoot) == 1 }) else { return 0x54 }
  guard read(.reschedulesOnSecondary) == 1 else { return 0x55 }

  // 3. Three calls posted back to back: CPU 1 cannot take the interrupt
  // while it holds the lock, so exactly the first post asks for one, and one
  // interrupt runs all three oldest first.
  write(.callOrder, 0)
  write(.callCPUs, 0)
  write(.command, 1)
  guard spinUntil(patience, { read(.holding) == 1 }) else { return 0x60 }
  for index in 1...3 {
    let posted = unsafe queue.pointee.post(call(index), routine: 1, argument: UInt64(index))
    guard posted == .queued(interruptTarget: index == 1) else { return 0x61 }
    if index == 1 {
      guard armSendKernelIPI(.remoteCall, to: affinity(1), rangeSelectorsSupported: false)
      else { return 0x62 }
    }
  }
  let remoteCallBit: UInt32 = 1 << UInt32(ArmKernelIPI.remoteCall.interruptID)
  guard spinUntil(patience, { secondaryPendingSGIs() == remoteCallBit }) else { return 0x63 }
  guard read(.callsRun) == 1, unsafe !call(1).pointee.isIdle() else { return 0x64 }
  write(.release, 1)
  guard spinUntil(patience, { unsafe call(3).pointee.isIdle() }) else { return 0x65 }
  guard read(.callsRun) == 4, read(.callOrder) == 0x123, read(.callCPUs) == 0x222,
    unsafe call(1).pointee.isIdle(), unsafe call(2).pointee.isIdle(),
    unsafe queue.pointee.isEmpty()
  else { return 0x66 }
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x67 }

  // 4. A reschedule IPI waits for the end of a critical section on the
  // target, and only for that.
  write(.command, 1)
  guard spinUntil(patience, { read(.holding) == 1 }) else { return 0x70 }
  guard armSendKernelIPI(.reschedule, to: affinity(1), rangeSelectorsSupported: false)
  else { return 0x71 }
  let rescheduleBit: UInt32 = 1 << UInt32(ArmKernelIPI.reschedule.interruptID)
  guard spinUntil(patience, { secondaryPendingSGIs() == rescheduleBit }) else { return 0x72 }
  _ = spinUntil(100_000, { false })
  guard read(.reschedulesOnSecondary) == 1, secondaryPendingSGIs() == rescheduleBit
  else { return 0x73 }
  write(.release, 1)
  guard spinUntil(patience, { read(.reschedulesOnSecondary) == 2 }) else { return 0x74 }
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x75 }

  // 5. Stop goes through the mask that holds a reschedule back, to every
  // CPU but the sender, and the stopped CPU is off afterwards.
  write(.command, 1)
  guard spinUntil(patience, { read(.holding) == 1 }) else { return 0x78 }
  guard armSendKernelIPI(.reschedule, to: affinity(1), rangeSelectorsSupported: false)
  else { return 0x79 }
  guard spinUntil(patience, { secondaryPendingSGIs() == rescheduleBit }) else { return 0x7a }
  armBroadcastStopIPI()
  guard spinUntil(patience, { read(.stopEvidence) != 0 }) else { return 0x7b }
  // Stopped inside the critical section, priority mask up, and before the
  // reschedule that was already pending.
  guard read(.stopEvidence) == 7, read(.reschedulesAtStop) == 2 else { return 0x7c }
  guard spinUntil(10_000_000, { secondaryPowerState() == 1 })
  else { return 0x7d }
  _ = spinUntil(100_000, { false })
  guard read(.stopsOnBoot) == 0, read(.reschedulesOnBoot) == 1,
    read(.reschedulesOnSecondary) == 2, read(.holding) == 1
  else { return 0x7e }
  return 0
}
