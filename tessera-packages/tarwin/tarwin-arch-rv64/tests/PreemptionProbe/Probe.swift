// A small kernel that proves Tarwin's rv64 trap path can preempt (Tarwin
// sections 8.3, 12.9 and 18), on QEMU.
//
// One hart runs four threads round-robin: the boot thread, two kernel
// threads and a user thread. The supervisor timer (stimecmp) interrupts,
// programmed with the package's Swift code. The dispatcher runs on the
// per-CPU exception stack and only requests thread work; the exit path then
// moves the frame to the interrupted thread's own kernel stack and
// `tarwin_rv64_thread_work` switches threads there. A system call sleeps the
// same way, in the middle of its handler. The threads never yield by
// themselves: every one of them finishing, with every register it held
// intact, is the evidence.
//
// Before any thread exists, the boot thread runs the real user-copy loops
// across a translated user hole. Their load and store page faults enter this
// trap path, decode through rvMemoryFault as exact kernel-copy accesses,
// resume at the assembly fixups and return failure with sstatus.SUM closed.
// It then checks that a kcore interrupt-masking spin lock over sstatus.SIE
// holds a due timer interrupt off for the whole critical section and no
// longer, and that kernel code with interrupts off is not given thread work.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchRv64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ cause: UInt64, _ pc: UInt64)
@_extern(c, "probe_trap_entry_address") func trapEntryAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_exception_shadow_top") func exceptionShadowTop() -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_user_words_address") func userWordsAddress() -> UInt64
@_extern(c, "probe_copy_fault_words_address") func copyFaultWordsAddress() -> UInt64
@_extern(c, "probe_copy_buffers_address") func copyBuffersAddress() -> UInt64
@_extern(c, "probe_user_copy_buffers_address") func userCopyBuffersAddress() -> UInt64
@_extern(c, "probe_user_mapped_bytes") func userMappedBytes() -> UInt64
@_extern(c, "tarwin_rv64_read_sstatus") func readSStatus() -> UInt64
@_extern(c, "probe_user_code_address") func userCodeAddress() -> UInt64
@_extern(c, "probe_user_stack_top") func userStackTop() -> UInt64
@_extern(c, "probe_worker_address") func workerAddress() -> UInt64
@_extern(c, "probe_user_thread_address") func userThreadAddress() -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ index: UInt64) -> UInt64
@_extern(c, "probe_shadow_stack_pointer") func shadowStackPointer(_ index: UInt64) -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_kernel_trap") func kernelTrap()
@_extern(c, "probe_register_soak")
func registerSoak(_ counter: UInt64, _ seed: UInt64, _ iterations: UInt64) -> UInt64

let timerCause = RvTrapCause.supervisorTimerInterrupt.rawValue
let breakpointCause: UInt64 = 3
let userCallCause: UInt64 = Rv64TrapLayout.ecallFromU
let loadPageFaultCause = RvTrapCause.loadPageFault.rawValue
let storePageFaultCause = RvTrapCause.storePageFault.rawValue
let userAliasBase: UInt64 = 0x1_0000_0000

let stackBytes: UInt64 = 32768
let userThread: UInt64 = 3
let soakIterations: UInt64 = 400_000
let userSystemCalls: UInt64 = 48
let userCountPerSystemCall: UInt64 = 20_000  // USER_COUNT of Boot.S
let tickLimit: UInt64 = 400_000
/// Time-counter counts between preemptions.
let period: UInt64 = 2_000

// Kernel state. One hart runs this image and every write below is made with
// interrupts off or by the only code that owns the word.
nonisolated(unsafe) var ticks: UInt64 = 0
nonisolated(unsafe) var scheduling = false
nonisolated(unsafe) var current: UInt64 = 0
nonisolated(unsafe) var deadline: UInt64 = .max
nonisolated(unsafe) var kernelPreemptions: UInt64 = 0
nonisolated(unsafe) var userPreemptions: UInt64 = 0
nonisolated(unsafe) var systemCalls: UInt64 = 0
nonisolated(unsafe) var userDone = false
nonisolated(unsafe) var kernelTrapWork: UInt64 = 0
nonisolated(unsafe) var copyFaultTraps: UInt64 = 0
nonisolated(unsafe) var firstCopyFaultAddress: UInt64 = 0
nonisolated(unsafe) var secondCopyFaultAddress: UInt64 = 0

/// Words shared with the assembly loops: word `index` is thread `index`'s
/// counter and word `4 + index` its result (1 passed, 2 failed).
// Invariant: Boot.S reserves eight zeroed 8-byte-aligned words at
// `probe_words` and every caller passes an index below eight.
func word(_ index: UInt64) -> UnsafeMutablePointer<UInt64> {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(wordsAddress() + index * 8))!
}

// Invariant: `address` is an 8-byte-aligned block Boot.S reserves, or a trap
// frame the entry assembly made, and `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

/// One timer interrupt `period` counts from now. It stays pending until the
/// comparator is written again.
func startTimer() {
  deadline = rv64TimeCounter() &+ period
  rv64WriteSupervisorTimeCompare(deadline)
}
func stopTimer() {
  deadline = .max
  rv64WriteSupervisorTimeCompare(.max)
}
func timerIsDue() -> Bool { rv64TimeCounter() >= deadline }

/// Whether the caller runs on the stack whose top is `top`.
func runsOnStack(top: UInt64) -> Bool {
  let sp = stackPointer()
  return sp < top && sp >= top - stackBytes
}

/// The populated access/fixup boundary, decoded through the package's exact
/// stream contract on every use. Word storage stays owned by Boot.S.
func currentCopyFaults() -> RvExpectedUserCopyFaults? {
  guard let base = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(copyFaultWordsAddress()))
  else { return nil }
  let words = unsafe UnsafeBufferPointer(
    start: base, count: RvExpectedUserCopyFaults.populatedWordCount)
  return RvExpectedUserCopyFaults(populatedWords: words)
}

/// Ask the linked assembly for every access/fixup address before the first
/// copy may fault.
func populateCopyFaultTable() -> Bool {
  guard let base = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(copyFaultWordsAddress()))
  else { return false }
  let words = unsafe UnsafeMutableBufferPointer(
    start: base, count: RvExpectedUserCopyFaults.populatedWordCount)
  return unsafe rvPopulateExpectedUserCopyFaults(into: words) && currentCopyFaults() != nil
}

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it asks for thread work and returns.
@_cdecl("tarwin_rv64_exception_dispatch")
func dispatch(_ frame: UInt64) {
  guard runsOnStack(top: exceptionStackTop()) else { fail(0x20) }
  let fromUser = load(frame, Rv64TrapLayout.fromUser) != 0
  let cause = load(frame, Rv64TrapLayout.scause)
  switch cause {
  case timerCause:
    ticks &+= 1
    stopTimer()
    if scheduling { unsafe rv64RequestThreadWork() }
  case userCallCause:
    guard fromUser else { fail(0x22) }
    store(frame, Rv64TrapLayout.sepc, load(frame, Rv64TrapLayout.sepc) &+ 4)
    unsafe rv64RequestThreadWork()
  case breakpointCause:
    guard !fromUser, !scheduling else { fail(0x24) }
    store(frame, Rv64TrapLayout.sepc, load(frame, Rv64TrapLayout.sepc) &+ 4)
    unsafe rv64RequestThreadWork()
  case loadPageFaultCause, storePageFaultCause:
    guard !fromUser, let copyFaults = currentCopyFaults(),
      let fault = rvMemoryFault(
        cause: RvTrapCause(rawValue: cause), trapValue: load(frame, Rv64TrapLayout.stval),
        exceptionPC: load(frame, Rv64TrapLayout.sepc), fromUser: fromUser,
        copyFaults: copyFaults, leaf: nil),
      fault.origin == .kernelUserCopy, fault.copyFixup != 0
    else {
      reportUnexpected(cause, load(frame, Rv64TrapLayout.sepc))
      while true {}
    }
    if copyFaultTraps == 0 {
      firstCopyFaultAddress = fault.address
    } else if copyFaultTraps == 1 {
      secondCopyFaultAddress = fault.address
    }
    copyFaultTraps &+= 1
    store(frame, Rv64TrapLayout.sepc, fault.copyFixup)
  default:
    reportUnexpected(cause, load(frame, Rv64TrapLayout.sepc))
    while true {}
  }
}

/// Give the hart to the next thread. The caller is on its own kernel stack
/// with interrupts off; it continues when the others have had their turn.
func yield() {
  let from = current
  let to = (from + 1) & 3
  current = to
  guard unsafe rv64PublishThreadStackTop(threadStackTop(to)) else { fail(0x30) }
  startTimer()
  // The user thread is a process of its own job and the kernel threads have
  // none, so a switch to or from it is the section 25.8 boundary and takes
  // the predictor overwrite this hart's control block names; switches among
  // kernel threads take the plain form.
  unsafe switchRv64MachineContextBetweenJobs(
    save: contextAddress(from), restore: contextAddress(to),
    fromJob: from == userThread ? 2 : 1, toJob: to == userThread ? 2 : 1)
}

/// Runs on the interrupted thread's kernel stack, off the exception stack.
@_cdecl("tarwin_rv64_thread_work")
func threadWork(_ frame: UInt64) {
  let thread = current
  let top = threadStackTop(thread)
  guard unsafe rv64TakeThreadWork() else { fail(0x31) }
  guard !rv64InterruptsUnmasked(), runsOnStack(top: top), frame < top, frame >= top - stackBytes
  else { fail(0x32) }
  guard load(perCPUAddress(), Rv64PerCPULayout.exceptionNesting) == 0 else { fail(0x33) }
  let fromUser = load(frame, Rv64TrapLayout.fromUser) != 0
  let userFrame = (top - UInt64(Rv64TrapLayout.allocationSize)) & ~15
  let interruptible = load(frame, Rv64TrapLayout.sstatus) & Rv64SStatus.spie != 0
  switch load(frame, Rv64TrapLayout.scause) {
  case timerCause where !fromUser:
    // Kernel code was interrupted: the frame is below what it had pushed.
    guard thread != userThread || userDone, frame < load(frame, Rv64TrapLayout.sp), interruptible
    else { fail(0x34) }
    kernelPreemptions &+= 1
    yield()
  case timerCause:
    guard thread == userThread, frame == userFrame else { fail(0x35) }
    userPreemptions &+= 1
    yield()
  case userCallCause:
    guard thread == userThread, frame == userFrame else { fail(0x36) }
    switch load(frame, Rv64TrapLayout.a7) {
    case 7:
      let argument = load(frame, Rv64TrapLayout.a0)
      systemCalls &+= 1
      // Sleep in the middle of the system call: every other thread runs,
      // and takes interrupts on the exception stack, before it completes.
      yield()
      guard current == userThread, runsOnStack(top: top) else { fail(0x37) }
      store(frame, Rv64TrapLayout.a0, argument &+ 1)
    case 9:
      userDone = true
      while true { yield() }
    default:
      fail(0x38)
    }
  case breakpointCause:
    guard !scheduling, !fromUser, frame < load(frame, Rv64TrapLayout.sp), interruptible
    else { fail(0x3a) }
    kernelTrapWork &+= 1
  default:
    fail(0x39)
  }
}

/// Entry of the two kernel threads: count with every register held, and
/// never give the hart up.
@_cdecl("probe_worker")
func worker(_ index: UInt64) -> Never {
  // A thread starts with what its first switch had masked; this one runs
  // with interrupts on.
  rv64UnmaskInterrupts()
  let mismatch = registerSoak(wordsAddress() + index * 8, 0x5a5a_0000 + index, soakIterations)
  word(4 + index).pointee = mismatch == 0 ? 1 : 2
  while true { rv64WaitForInterrupt() }
}

/// Entry of the user thread: build its first frame at the top of its kernel
/// stack and enter user mode.
@_cdecl("probe_user_thread")
func enterUser(_ index: UInt64) -> Never {
  let top = threadStackTop(index)
  let frame = (top - UInt64(Rv64TrapLayout.allocationSize)) & ~15
  for offset in stride(from: 0, to: Rv64TrapLayout.size, by: 8) { store(frame, offset, 0) }
  store(frame, Rv64TrapLayout.a0, userWordsAddress() + index * 8)
  store(frame, Rv64TrapLayout.a1, 0x7e7e_0000)
  store(frame, Rv64TrapLayout.a2, userSystemCalls)
  store(frame, Rv64TrapLayout.sp, userStackTop())
  store(frame, Rv64TrapLayout.sepc, userCodeAddress())
  store(
    frame, Rv64TrapLayout.sstatus,
    Rv64SStatus.spie | Rv64SStatus.fsInitial | Rv64SStatus.vectorInitial | Rv64SStatus.uxl64)
  store(frame, Rv64TrapLayout.fromUser, 1)
  // The user thread makes no call, so its shadow stack is never read.
  store(frame, Rv64TrapLayout.userSSP, userStackTop() - 8192)
  unsafe enterRv64UserFrame(frame: frame, exceptionTop: exceptionStackTop())
}

func copyPattern(_ index: Int) -> UInt64 { 0x5a5a_5a00 + UInt64(index) * 0x101 }

func rawMutableBuffer(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer? {
  guard let base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(address)) else { return nil }
  return unsafe UnsafeMutableRawBufferPointer(start: base, count: count)
}

func rawBuffer(_ address: UInt64, _ count: Int) -> UnsafeRawBufferPointer? {
  guard let base = unsafe UnsafeRawPointer(bitPattern: UInt(address)) else { return nil }
  return unsafe UnsafeRawBufferPointer(start: base, count: count)
}

/// Exercise the real copy loops through Sv48 user translations before any
/// thread starts. Valid aliases copy exactly; copies crossing the end of the
/// user alias fault in the middle, enter the production trap object, decode
/// as kernel user-copy faults through `rvMemoryFault`, resume at the exact
/// fixup and return failure with sstatus.SUM closed again.
func checkUserCopyFaultRecovery() -> UInt64 {
  let kernel = copyBuffersAddress()
  let user = userCopyBuffersAddress()
  let mapped = userMappedBytes()
  guard mapped == 16 * 1024 * 1024, user >= userAliasBase,
    user + 128 <= userAliasBase + mapped
  else { return 0x40 }
  // The process range is larger than the populated translation span, exactly
  // as a user address space with unmapped holes is. Validation is therefore
  // not what makes these copies fail; the walker and fault fixup are.
  let userRange = userAliasBase..<(userAliasBase + 3 * mapped)
  for index in 0..<16 { store(kernel, index * 8, copyPattern(index)) }

  guard let copyIn = rawMutableBuffer(kernel + 64, 32),
    unsafe rvCopyFromUser(userSource: user, range: userRange, into: copyIn)
  else { return 0x41 }
  for index in 0..<4 where load(kernel + 64, index * 8) != copyPattern(index) { return 0x42 }

  guard let copyOutSource = rawBuffer(kernel + 64, 32),
    unsafe rvCopyToUser(userDestination: user + 32, range: userRange, from: copyOutSource)
  else { return 0x43 }
  for index in 0..<4 where load(kernel, (index + 4) * 8) != copyPattern(index) { return 0x44 }

  let mappedEnd = userAliasBase + mapped
  let edge = mappedEnd - 4
  var traps = copyFaultTraps
  guard let faultDestination = rawMutableBuffer(kernel + 100, 16),
    unsafe !rvCopyFromUser(userSource: edge, range: userRange, into: faultDestination),
    copyFaultTraps == traps + 1, firstCopyFaultAddress == mappedEnd,
    readSStatus() & Rv64TrapLayout.sstatusSUM == 0
  else { return 0x45 }

  traps = copyFaultTraps
  guard let faultSource = rawBuffer(kernel + 4, 16),
    unsafe !rvCopyToUser(userDestination: edge, range: userRange, from: faultSource),
    copyFaultTraps == traps + 1, secondCopyFaultAddress == mappedEnd,
    readSStatus() & Rv64TrapLayout.sstatusSUM == 0
  else { return 0x46 }
  return 0
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    rv64SpinPause()
  }
  return true
}

@_cdecl("probe_main")
func main() -> UInt64 {
  // This hart's control block and trap vector.
  let perCPU = perCPUAddress()
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeRv64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(), kernelSSP: exceptionShadowTop() - 8),
    unsafe installRv64PerCPUBase(perCPU)
  else { return 0x01 }
  guard unsafe installRv64TrapVector(address: trapEntryAddress()),
    unsafe rv64PublishThreadStackTop(threadStackTop(0)),
    // The boot thread's own supervisor shadow stack; the trap path takes the
    // per-CPU one only for an entry from user mode.
    rv64WriteShadowStackPointer(shadowStackPointer(0))
  else { return 0x02 }
  guard populateCopyFaultTable() else { return 0x03 }
  let copyFaultResult = checkUserCopyFaultRecovery()
  guard copyFaultResult == 0 else { return copyFaultResult }
  stopTimer()
  rv64EnableInterruptSources(Rv64InterruptEnable.timer)

  // A due interrupt waits for the end of a kcore critical section, and only
  // for that.
  rv64UnmaskInterrupts()
  let lock = InterruptMaskingSpinLock(mask: Rv64InterruptEnableMask())
  let token = lock.lock(pause: { rv64SpinPause() })
  startTimer()
  guard spinUntil(100_000_000, { timerIsDue() }) else { return 0x09 }
  _ = spinUntil(10_000, { false })
  guard ticks == 0 else { return 0x0a }
  lock.unlock(token)
  guard spinUntil(1_000_000, { ticks == 1 }) else { return 0x0b }
  guard load(perCPU, Rv64PerCPULayout.exceptionNesting) == 0,
    load(perCPU, Rv64PerCPULayout.threadWork) == 0
  else { return 0x0c }

  // Kernel code that has interrupts off is in a section that must not be
  // preempted: an exception it takes returns to it without thread work, and
  // the request waits for an exception that returns to code that can be.
  let masked = rv64MaskInterrupts()
  kernelTrap()
  guard kernelTrapWork == 0, load(perCPU, Rv64PerCPULayout.threadWork) == 1,
    runsOnStack(top: threadStackTop(0)), !rv64InterruptsUnmasked()
  else { return 0x16 }
  rv64RestoreInterrupts(masked)
  kernelTrap()
  guard kernelTrapWork == 1, load(perCPU, Rv64PerCPULayout.threadWork) == 0,
    runsOnStack(top: threadStackTop(0)), rv64InterruptsUnmasked()
  else { return 0x17 }

  // Three more threads; from here every tick switches to the next one.
  _ = rv64MaskInterrupts()
  // The boot thread's context is initialized too: a switch refuses to save
  // into a context that does not record this hart's vector length. Its
  // entry is never used; the first switch overwrites it.
  for index in UInt64(0)...3 {
    unsafe initializeRv64MachineContext(
      contextAddress(index), stackTop: threadStackTop(index),
      entry: index == userThread ? userThreadAddress() : workerAddress(), argument: index,
      shadowSP: shadowStackPointer(index))
  }
  scheduling = true
  startTimer()
  rv64RestoreInterrupts(masked)

  while !(word(5).pointee == 1 && word(6).pointee == 1 && userDone) {
    if word(5).pointee == 2 || word(6).pointee == 2 { return 0x0e }
    if ticks > tickLimit { return 0x0f }
    rv64SpinPause()
  }

  _ = rv64MaskInterrupts()
  scheduling = false
  stopTimer()
  guard word(1).pointee == soakIterations, word(2).pointee == soakIterations,
    word(3).pointee == userSystemCalls * userCountPerSystemCall
  else { return 0x10 }
  guard systemCalls == userSystemCalls else { return 0x11 }
  guard kernelPreemptions != 0 else { return 0x12 }
  guard userPreemptions != 0 else { return 0x13 }
  guard current == 0, runsOnStack(top: threadStackTop(0)) else { return 0x14 }
  guard load(perCPU, Rv64PerCPULayout.exceptionNesting) == 0 else { return 0x15 }
  // Every user entry and every switch across the job boundary above ran
  // under the form a hart gets before its admission is published, and the
  // word is still that one.
  guard
    load(perCPU, Rv64PerCPULayout.speculation) == RvEntrySpeculationControl.unidentified.rawValue
  else { return 0x18 }
  return 0
}
