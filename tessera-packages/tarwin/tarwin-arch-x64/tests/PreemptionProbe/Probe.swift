// A small kernel that proves Tarwin's x64 exception path can preempt
// (Tarwin sections 8.3, 12.9 and 18), on QEMU.
//
// One CPU runs four threads round-robin: the boot thread, two kernel threads
// and a user thread. The local APIC timer interrupts in x2APIC mode,
// programmed with the package's Swift code. The dispatcher runs on the
// per-CPU exception stack and only requests thread work; the exit path then
// moves the frame to the interrupted thread's own kernel stack and
// `tarwin_x64_thread_work` switches threads there. A system call sleeps the
// same way, in the middle of its handler. The threads never yield by
// themselves: every one of them finishing, with every register it held
// intact, is the evidence.
//
// Before any thread exists, the boot thread checks that a kcore
// interrupt-masking spin lock over RFLAGS.IF holds a due timer interrupt off
// for the whole critical section and no longer, and that kernel code with
// interrupts off is not given thread work.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ vector: UInt64, _ rip: UInt64)
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_syscall_entry_address") func syscallEntryAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_user_words_address") func userWordsAddress() -> UInt64
@_extern(c, "probe_user_code_address") func userCodeAddress() -> UInt64
@_extern(c, "probe_user_stack_top") func userStackTop() -> UInt64
@_extern(c, "probe_worker_address") func workerAddress() -> UInt64
@_extern(c, "probe_user_thread_address") func userThreadAddress() -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ index: UInt64) -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_gdt_address") func gdtAddress() -> UInt64
@_extern(c, "probe_tss_address") func tssAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_pointer_address") func pointerAddress() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_kernel_trap") func kernelTrap()
@_extern(c, "probe_register_soak")
func registerSoak(_ counter: UInt64, _ seed: UInt64, _ iterations: UInt64) -> UInt64

let timerVector: UInt8 = 0x40
let trapVector: UInt64 = 0x41
let spuriousVector: UInt8 = 0xff

let stackBytes: UInt64 = 32768
let userThread: UInt64 = 3
let soakIterations: UInt64 = 4_000_000
let userSystemCalls: UInt64 = 48
let userCountPerSystemCall: UInt64 = 200_000  // USER_COUNT of Boot.S
let tickLimit: UInt64 = 400_000
/// Timer counts between preemptions, at the timer's undivided rate.
let period: UInt64 = 50_000

// Kernel state. One CPU runs this image and every write below is made with
// interrupts off or by the only code that owns the word.
nonisolated(unsafe) var ticks: UInt64 = 0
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

// Invariant: `address` is an 8-byte-aligned block Boot.S reserves, or a trap
// frame the entry assembly made, and `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

// Invariant: Boot.S reserves `count` writable bytes at `address`.
func bytes(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer {
  unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: count)
}

func startTimer() { x64WriteMSR(X64X2APICMSR.timerInitialCount, period) }
func stopTimer() { x64WriteMSR(X64X2APICMSR.timerInitialCount, 0) }
func timerIsDue() -> Bool { x64MSR(X64X2APICMSR.timerCurrentCount) == 0 }

/// Whether the caller runs on the stack whose top is `top`.
func runsOnStack(top: UInt64) -> Bool {
  let sp = stackPointer()
  return sp < top && sp >= top - stackBytes
}

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it asks for thread work and returns.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  guard runsOnStack(top: exceptionStackTop()) else { fail(0x20) }
  let fromUser = load(frame, X64TrapLayout.fromUser) != 0
  switch vector {
  case UInt64(timerVector):
    ticks &+= 1
    x64EndOfInterrupt()
    if scheduling { unsafe x64RequestThreadWork() }
  case UInt64(X64TrapLayout.syscallVector):
    guard fromUser else { fail(0x22) }
    unsafe x64RequestThreadWork()
  case trapVector:
    guard !fromUser, !scheduling else { fail(0x24) }
    unsafe x64RequestThreadWork()
  default:
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
}

/// Give the CPU to the next thread. The caller is on its own kernel stack
/// with interrupts off; it continues when the others have had their turn.
func yield() {
  let from = current
  let to = (from + 1) & 3
  current = to
  guard
    unsafe x64PublishThreadStack(
      top: threadStackTop(to), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tssAddress()))!)
  else { fail(0x30) }
  startTimer()
  unsafe switchX64MachineContext(save: contextAddress(from), restore: contextAddress(to))
}

/// Runs on the interrupted thread's kernel stack, off the exception stack.
@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) {
  let thread = current
  let top = threadStackTop(thread)
  guard unsafe x64TakeThreadWork() else { fail(0x31) }
  guard !x64InterruptsUnmasked(), runsOnStack(top: top), frame < top, frame >= top - stackBytes
  else { fail(0x32) }
  guard load(perCPUAddress(), X64PerCPULayout.exceptionNesting) == 0 else { fail(0x33) }
  let fromUser = load(frame, X64TrapLayout.fromUser) != 0
  let userFrame = (top - UInt64(X64TrapLayout.allocationSize)) & ~63
  switch vector {
  case UInt64(timerVector) where !fromUser:
    // Kernel code was interrupted: the frame is below what it had pushed.
    guard thread != userThread || userDone, frame < load(frame, X64TrapLayout.rsp),
      load(frame, X64TrapLayout.rflags) & x64InterruptFlag != 0
    else { fail(0x34) }
    kernelPreemptions &+= 1
    yield()
  case UInt64(timerVector):
    guard thread == userThread, frame == userFrame else { fail(0x35) }
    userPreemptions &+= 1
    yield()
  case UInt64(X64TrapLayout.syscallVector):
    guard thread == userThread, frame == userFrame else { fail(0x36) }
    switch load(frame, X64TrapLayout.rax) {
    case 7:
      let argument = load(frame, X64TrapLayout.rdi)
      systemCalls &+= 1
      // Sleep in the middle of the system call: every other thread runs,
      // and takes interrupts on the exception stack, before it completes.
      yield()
      guard current == userThread, runsOnStack(top: top) else { fail(0x37) }
      store(frame, X64TrapLayout.rax, argument &+ 1)
    case 9:
      userDone = true
      while true { yield() }
    default:
      fail(0x38)
    }
  case trapVector:
    guard !scheduling, !fromUser, frame < load(frame, X64TrapLayout.rsp),
      load(frame, X64TrapLayout.rflags) & x64InterruptFlag != 0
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
  x64UnmaskInterrupts()
  let mismatch = registerSoak(wordsAddress() + index * 8, 0x5a5a_0000 + index, soakIterations)
  word(4 + index).pointee = mismatch == 0 ? 1 : 2
  while true { x64WaitForInterrupt() }
}

/// Entry of the user thread: build its first frame at the top of its kernel
/// stack and enter privilege level 3.
@_cdecl("probe_user_thread")
func enterUser(_ index: UInt64) -> Never {
  let top = threadStackTop(index)
  let frame = (top - UInt64(X64TrapLayout.allocationSize)) & ~63
  // The frame's XSAVE image stays zero: an initial vector state.
  store(frame, X64TrapLayout.rdi, userWordsAddress() + index * 8)
  store(frame, X64TrapLayout.rsi, 0x7e7e_0000)
  store(frame, X64TrapLayout.rdx, userSystemCalls)
  store(frame, X64TrapLayout.rsp, userStackTop())
  store(frame, X64TrapLayout.rip, userCodeAddress())
  store(frame, X64TrapLayout.rflags, 0x2 | x64InterruptFlag)
  store(frame, X64TrapLayout.cs, X64SegmentLayout.userCode)
  store(frame, X64TrapLayout.ss, X64SegmentLayout.userData)
  store(frame, X64TrapLayout.fromUser, 1)
  // Without CET the user shadow-stack pointer is not installed anywhere; the
  // thread has no thread control block, so FS base names its stack.
  unsafe enterX64UserFrame(
    frame: frame, kernelStackTop: top, fsBase: userStackTop() - 4096,
    userShadowStackPointer: userStackTop() - 8192, la57: false)
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    x64SpinPause()
  }
  return true
}

@_cdecl("probe_main")
func main() -> UInt64 {
  // This CPU's control block, descriptor tables and system-call entry.
  let perCPU = perCPUAddress()
  let tss = tssAddress()
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeX64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(), syscallStackTop: threadStackTop(0),
      speculation: .none),
    x64InstallPerCPUBase(perCPU, bytes: 128)
  else { return 0x01 }
  let exceptionTop = exceptionStackTop()
  guard
    x64WriteTSS(
      into: bytes(tss, 104), rsp0: threadStackTop(0),
      ist: (
        exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop,
        exceptionTop
      )),
    x64WriteGDT(into: bytes(gdtAddress(), X64GDTLayout.byteCount), tssBase: tss)
  else { return 0x02 }
  let pointer = pointerAddress()
  // The pseudo-descriptor LGDT reads: a 16-bit limit, then the base.
  unsafe bytes(pointer, 10).storeBytes(
    of: UInt16(X64GDTLayout.byteCount - 1), toByteOffset: 0, as: UInt16.self)
  unsafe bytes(pointer, 10).storeBytes(of: gdtAddress(), toByteOffset: 2, as: UInt64.self)
  guard
    unsafe x64InstallSegmentation(
      gdtPointer: UnsafeRawBufferPointer(bytes(pointer, 10)),
      tssSelector: X64GDTLayout.tssSelector)
  else { return 0x03 }
  // Reloading GS with a selector cleared its base.
  guard x64InstallPerCPUBase(perCPU, bytes: 128) else { return 0x03 }
  let idt = idtAddress()
  for vector in 0..<256 {
    guard
      let gate = X64InterruptDescriptor(offset: vectorStubsAddress() + UInt64(vector) * 16)
    else { return 0x04 }
    store(idt, vector * 16, gate.low)
    store(idt, vector * 16 + 8, gate.high)
  }
  guard x64WriteIDTPointer(into: bytes(pointer, 10), base: idt, entries: 256),
    unsafe x64InstallIDT(pointer: UnsafeRawBufferPointer(bytes(pointer, 10))),
    x64ConfigureSyscall(entry: syscallEntryAddress()),
    unsafe x64PublishThreadStack(
      top: threadStackTop(0), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 0x05 }

  // The local APIC in x2APIC mode and its timer, one shot per `period`.
  guard x64EnableX2APIC() else { return 0x06 }
  guard let timer = x64LVTimerEntry(vector: timerVector, mode: .oneShot, masked: false),
    // No I/O APIC interrupt is in use here, so nothing depends on whether
    // this APIC broadcasts its EOIs; not every model can suppress that.
    x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false)
  else { return 0x07 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  x64WriteMSR(X64X2APICMSR.timerDivide, 0xb)  // divide by one
  x64WriteMSR(X64X2APICMSR.lvtTimer, timer)

  // A due interrupt waits for the end of a kcore critical section, and only
  // for that.
  x64UnmaskInterrupts()
  let lock = InterruptMaskingSpinLock(mask: X64InterruptFlagMask())
  let token = lock.lock(pause: { x64SpinPause() })
  startTimer()
  guard spinUntil(100_000_000, { timerIsDue() }) else { return 0x09 }
  _ = spinUntil(10_000, { false })
  guard ticks == 0 else { return 0x0a }
  lock.unlock(token)
  guard spinUntil(1_000_000, { ticks == 1 }) else { return 0x0b }
  guard load(perCPU, X64PerCPULayout.exceptionNesting) == 0,
    load(perCPU, X64PerCPULayout.threadWork) == 0
  else { return 0x0c }

  // Kernel code that has interrupts off is in a section that must not be
  // preempted: an exception it takes returns to it without thread work, and
  // the request waits for an exception that returns to code that can be.
  let masked = x64MaskInterrupts()
  kernelTrap()
  guard kernelTrapWork == 0, load(perCPU, X64PerCPULayout.threadWork) == 1,
    runsOnStack(top: threadStackTop(0)), !x64InterruptsUnmasked()
  else { return 0x16 }
  x64RestoreInterrupts(masked)
  kernelTrap()
  guard kernelTrapWork == 1, load(perCPU, X64PerCPULayout.threadWork) == 0,
    runsOnStack(top: threadStackTop(0)), x64InterruptsUnmasked()
  else { return 0x17 }

  // Three more threads; from here every tick switches to the next one.
  _ = x64MaskInterrupts()
  for index in UInt64(1)...3 {
    guard
      unsafe initializeX64MachineContext(
        storage: contextAddress(index), stackTop: threadStackTop(index),
        entry: index == userThread ? userThreadAddress() : workerAddress(), argument: index,
        shadowToken: 0)
    else { return 0x0d }
  }
  scheduling = true
  startTimer()
  x64RestoreInterrupts(masked)

  while !(word(5).pointee == 1 && word(6).pointee == 1 && userDone) {
    if word(5).pointee == 2 || word(6).pointee == 2 { return 0x0e }
    if ticks > tickLimit { return 0x0f }
    x64SpinPause()
  }

  _ = x64MaskInterrupts()
  scheduling = false
  stopTimer()
  guard word(1).pointee == soakIterations, word(2).pointee == soakIterations,
    word(3).pointee == userSystemCalls * userCountPerSystemCall
  else { return 0x10 }
  guard systemCalls == userSystemCalls else { return 0x11 }
  guard kernelPreemptions != 0 else { return 0x12 }
  guard userPreemptions != 0 else { return 0x13 }
  guard current == 0, runsOnStack(top: threadStackTop(0)) else { return 0x14 }
  guard load(perCPU, X64PerCPULayout.exceptionNesting) == 0 else { return 0x15 }
  return 0
}
