// A small kernel that proves Tarwin's aarch64 exception path can preempt
// (Tarwin sections 8.3, 12.9 and 18), on QEMU.
//
// One CPU runs four threads round-robin: the boot thread, two kernel threads
// and a user thread. The EL2 physical timer interrupts through the GICv3,
// programmed with the package's Swift code. The dispatcher runs on the
// per-CPU exception stack and only requests thread work; the exit path then
// moves the frame to the interrupted thread's own kernel stack and
// `tarwin_aarch64_thread_work` switches threads there. A system call sleeps
// the same way, in the middle of its handler. The threads never yield by
// themselves: every one of them finishing, with every register it held
// intact, is the evidence.
//
// Before any thread exists, the boot thread checks that a kcore
// interrupt-masking spin lock over the GIC priority mask holds a due timer
// interrupt off for the whole critical section and no longer.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchAarch64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_vectors_address") func vectorsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_user_frame_address") func userFrameAddress() -> UInt64
@_extern(c, "probe_user_code_address") func userCodeAddress() -> UInt64
@_extern(c, "probe_user_stack_top") func userStackTop() -> UInt64
@_extern(c, "probe_worker_address") func workerAddress() -> UInt64
@_extern(c, "probe_user_thread_address") func userThreadAddress() -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ index: UInt64) -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_shadow_stack_top") func shadowStackTop(_ index: UInt64) -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_kernel_trap") func kernelTrap()
@_extern(c, "probe_register_soak")
func registerSoak(_ counter: UInt64, _ seed: UInt64, _ iterations: UInt64) -> UInt64

// QEMU's virt machine: the distributor, CPU 0's redistributor and the
// EL2 physical timer's private interrupt.
let distributorBase: UInt64 = 0x0800_0000
let redistributorBase: UInt64 = 0x080a_0000
let timerInterrupt: UInt32 = 26

let stackBytes: UInt64 = 32768
let userThread: UInt64 = 3
let soakIterations: UInt64 = 400_000
let userSystemCalls: UInt64 = 48
let userCountPerSystemCall: UInt64 = 20_000
let tickLimit: UInt64 = 60_000

// Kernel state. One CPU runs this image and every write below is made with
// interrupts masked or by the only code that owns the word.
nonisolated(unsafe) var ticks: UInt64 = 0
nonisolated(unsafe) var period: UInt64 = 0
nonisolated(unsafe) var scheduling = false
nonisolated(unsafe) var current: UInt64 = 0
nonisolated(unsafe) var kernelPreemptions: UInt64 = 0
nonisolated(unsafe) var userPreemptions: UInt64 = 0
nonisolated(unsafe) var systemCalls: UInt64 = 0
nonisolated(unsafe) var userDone = false
nonisolated(unsafe) var kernelTrapWork: UInt64 = 0

/// Words shared with the assembly loops: word `index` is thread `index`'s
/// counter and word `4 + index` its result (1 passed, 2 failed).
// Invariant: Boot.S reserves eight zeroed 8-byte-aligned words at
// `probe_words` and every caller passes an index below eight.
func word(_ index: UInt64) -> UnsafeMutablePointer<UInt64> {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(wordsAddress() + index * 8))!
}

// Invariant: `address` is a 16-byte-aligned block Boot.S reserves and
// `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

func startTimer() {
  armWriteEL2PhysicalTimerValue(period)
  armWriteEL2PhysicalTimerControl(ArmEL2PhysicalTimerControl(enable: true, interruptMasked: false))
}

func stopTimer() {
  armWriteEL2PhysicalTimerControl(ArmEL2PhysicalTimerControl(enable: false, interruptMasked: true))
}

func timerIsDue() -> Bool {
  ArmEL2PhysicalTimerControl(rawValue: armEL2PhysicalTimerControl())?.interruptIsAsserted == true
}

/// Whether the caller runs on the stack whose top is `top`.
func runsOnStack(top: UInt64) -> Bool {
  let sp = stackPointer()
  return sp < top && sp >= top - stackBytes
}

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it asks for thread work and returns.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frame: UInt64, _ slot: UInt64) {
  guard runsOnStack(top: exceptionStackTop()) else { fail(0x20) }
  switch ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) {
  case .currentSPxIRQ, .lowerA64IRQ:
    guard let interrupt = ArmGICGroup1InterruptIO.acknowledge(), interrupt == timerInterrupt
    else { fail(0x21) }
    stopTimer()
    ticks &+= 1
    ArmGICGroup1InterruptIO.finish(interrupt)
    if scheduling { unsafe armRequestThreadWork() }
  case .lowerA64Sync:
    let syndrome = ArmExceptionSyndrome(rawValue: load(frame, ArmTrapLayout.esr))
    guard syndrome.exceptionClass == .svc64 else { fail(0x22) }
    unsafe armRequestThreadWork()
  case .currentSPxSync:
    let syndrome = ArmExceptionSyndrome(rawValue: load(frame, ArmTrapLayout.esr))
    guard syndrome.exceptionClass == .svc64, syndrome.immediate16 == 0x55, !scheduling else {
      fail(0x24)
    }
    unsafe armRequestThreadWork()
  default:
    fail(0x23)
  }
}

/// Give the CPU to the next thread. The caller is on its own kernel stack
/// with interrupts masked; it continues when the others have had their turn.
func yield() {
  let from = current
  let to = (from + 1) & 3
  current = to
  guard unsafe armPublishThreadStackTop(threadStackTop(to)) else { fail(0x30) }
  startTimer()
  unsafe switchArmMachineContext(save: contextAddress(from), restore: contextAddress(to))
}

/// Runs on the interrupted thread's kernel stack, off the exception stack.
@_cdecl("tarwin_aarch64_thread_work")
func threadWork(_ frame: UInt64, _ slot: UInt64) {
  let thread = current
  let top = threadStackTop(thread)
  guard unsafe armTakeThreadWork() else { fail(0x31) }
  guard runsOnStack(top: top), frame < top, frame >= top - stackBytes else { fail(0x32) }
  guard load(perCPUAddress(), ArmPerCPUExceptionLayout.exceptionNesting) == 0 else { fail(0x33) }
  let userFrame = top - UInt64(ArmTrapLayout.allocationSize)
  switch ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) {
  case .currentSPxIRQ:
    // Kernel code was interrupted: the frame is below what it had pushed.
    guard thread != userThread || userDone, frame < load(frame, ArmTrapLayout.sp) else {
      fail(0x34)
    }
    kernelPreemptions &+= 1
    yield()
  case .lowerA64IRQ:
    guard thread == userThread, frame == userFrame else { fail(0x35) }
    userPreemptions &+= 1
    yield()
  case .lowerA64Sync:
    guard thread == userThread, frame == userFrame else { fail(0x36) }
    switch load(frame, 8 * 8) {
    case 7:
      let argument = load(frame, 0)
      systemCalls &+= 1
      // Sleep in the middle of the system call: every other thread runs,
      // and takes interrupts on the exception stack, before it completes.
      yield()
      guard current == userThread, runsOnStack(top: top) else { fail(0x37) }
      store(frame, 0, argument &+ 1)
    case 9:
      userDone = true
      while true { yield() }
    default:
      fail(0x38)
    }
  case .currentSPxSync:
    guard !scheduling, frame < load(frame, ArmTrapLayout.sp),
      load(frame, ArmTrapLayout.spsr) & 0x80 == 0
    else { fail(0x3a) }
    kernelTrapWork &+= 1
  default:
    fail(0x39)
  }
}

/// Entry of the two kernel threads: count with every register held, and
/// never give the CPU up.
@_cdecl("probe_worker")
func worker(_ index: UInt64) -> Never {
  // A thread starts with what its first switch had masked; this one runs
  // with interrupts on.
  armRestoreArchitectedExceptionMask(0)
  let mismatch = registerSoak(wordsAddress() + index * 8, 0x5a5a_0000 + index, soakIterations)
  word(4 + index).pointee = mismatch == 0 ? 1 : 2
  while true { armWaitForInterrupt() }
}

/// Entry of the user thread: build its first frame and enter EL0.
@_cdecl("probe_user_thread")
func enterUser(_ index: UInt64) -> Never {
  let frame = userFrameAddress()
  store(frame, 0, wordsAddress() + index * 8)
  store(frame, 8, 0x7e7e_0000)
  store(frame, 16, userSystemCalls)
  store(frame, ArmTrapLayout.sp, userStackTop())
  store(frame, ArmTrapLayout.elr, userCodeAddress())
  store(frame, ArmTrapLayout.spsr, 0)  // EL0, every interrupt unmasked
  unsafe enterArmUserFrame(frame: frame, kernelStackTop: threadStackTop(index))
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

@_cdecl("probe_main")
func main() -> UInt64 {
  // This CPU's control block and vectors.
  let perCPU = perCPUAddress()
  guard let section = ArmPerCPUSection(), let stride = section.blockStride, stride <= 128,
    unsafe section.initializeBlock(
      base: perCPU,
      control: ArmPerCPUControl(
        exceptionStackTop: exceptionStackTop(), speculation: .none,
        threadStackTop: threadStackTop(0), processor: 0)),
    armInstallPerCPUBase(perCPU),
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
  guard redistributor.assignPrivateToGroup1(timerInterrupt),
    redistributor.writePrivatePriority(timerInterrupt, policy.ordinaryPriority),
    redistributor.setPrivateEnabled(timerInterrupt, enabled: true)
  else { return 0x07 }
  distributor.synchronize()
  period = armCounterFrequency() / 1000
  guard period != 0 else { return 0x08 }

  // A due interrupt waits for the end of a kcore critical section, and only
  // for that.
  armRestoreArchitectedExceptionMask(0)
  let lock = InterruptMaskingSpinLock(mask: ArmGICOrdinaryInterruptMask(policy: policy))
  let token = lock.lock(pause: { armSpinPause() })
  startTimer()
  guard spinUntil(100_000_000, { timerIsDue() }) else { return 0x09 }
  _ = spinUntil(10_000, { false })
  guard ticks == 0 else { return 0x0a }
  lock.unlock(token)
  guard spinUntil(1_000_000, { ticks == 1 }) else { return 0x0b }
  guard load(perCPU, ArmPerCPUExceptionLayout.exceptionNesting) == 0,
    load(perCPU, ArmPerCPUExceptionLayout.threadWork) == 0
  else { return 0x0c }

  // Kernel code that has IRQs masked is in a section that must not be
  // preempted: an exception it takes returns to it without thread work, and
  // the request waits for an exception that returns to code that can be.
  let masked = armMaskArchitectedExceptions()
  kernelTrap()
  guard kernelTrapWork == 0, load(perCPU, ArmPerCPUExceptionLayout.threadWork) == 1,
    runsOnStack(top: threadStackTop(0))
  else { return 0x16 }
  armRestoreArchitectedExceptionMask(masked)
  kernelTrap()
  guard kernelTrapWork == 1, load(perCPU, ArmPerCPUExceptionLayout.threadWork) == 0,
    runsOnStack(top: threadStackTop(0))
  else { return 0x17 }

  // Three more threads; from here every tick switches to the next one.
  _ = armMaskArchitectedExceptions()
  for index in UInt64(1)...3 {
    guard
      unsafe initializeArmMachineContext(
        storage: contextAddress(index), stackTop: threadStackTop(index),
        entry: index == userThread ? userThreadAddress() : workerAddress(), argument: index,
        shadowStackPointer: shadowStackTop(index))
    else { return 0x0d }
  }
  scheduling = true
  startTimer()
  armRestoreArchitectedExceptionMask(masked)

  while !(word(5).pointee == 1 && word(6).pointee == 1 && userDone) {
    if word(5).pointee == 2 || word(6).pointee == 2 { return 0x0e }
    if ticks > tickLimit { return 0x0f }
    armSpinPause()
  }

  _ = armMaskArchitectedExceptions()
  scheduling = false
  stopTimer()
  guard word(1).pointee == soakIterations, word(2).pointee == soakIterations,
    word(3).pointee == userSystemCalls * userCountPerSystemCall
  else { return 0x10 }
  guard systemCalls == userSystemCalls else { return 0x11 }
  guard kernelPreemptions != 0 else { return 0x12 }
  guard userPreemptions != 0 else { return 0x13 }
  guard current == 0, runsOnStack(top: threadStackTop(0)) else { return 0x14 }
  guard load(perCPU, ArmPerCPUExceptionLayout.exceptionNesting) == 0 else { return 0x15 }
  return 0
}
