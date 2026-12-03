// A small kernel that enters Tarwin's x64 idle states with MONITOR and MWAIT
// (Tarwin sections 12.7 and 26.1; decision AX-053), on QEMU.
//
// One CPU, the local APIC timer in x2APIC mode as the wake source, the
// package's exception path taking the interrupt. The probe checks that:
//
// - a wake block that is misplaced, misaligned or short is not accepted;
// - the wait is refused with interrupts unmasked, for a hint the CPU does
//   not enumerate, and nothing waits when it is;
// - a wake word that moved on before the wait ends it without waiting;
// - a wait with interrupts taken ends with the timer interrupt, handled
//   before the call returns, interrupts masked again on return, with and
//   without the buffer overwrite;
// - where the emulated CPU can do it (see `run.sh`), a wait that holds the
//   interrupt pending returns with the handler not yet run, and the
//   interrupt is taken when the caller unmasks;
// - the registers a caller holds across a call survive each wait.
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
@_extern(c, "probe_absent") func reportAbsent()
@_extern(c, "probe_unexpected") func reportUnexpected(_ vector: UInt64, _ rip: UInt64)
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_stack_top") func stackTop() -> UInt64
@_extern(c, "probe_wake_block_address") func wakeBlockAddress() -> UInt64
@_extern(c, "probe_gdt_address") func gdtAddress() -> UInt64
@_extern(c, "probe_tss_address") func tssAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_pointer_address") func pointerAddress() -> UInt64
/// Nonzero when `run.sh` started the image with the held-pending waits on.
@_extern(c, "probe_held_pending_enabled") func heldPendingEnabled() -> UInt64

let timerVector: UInt8 = 0x40
let spuriousVector: UInt8 = 0xff
/// Timer counts until the wake, at the timer's undivided rate: long against
/// the instructions between arming it and waiting.
let period: UInt64 = 20_000_000

// One CPU runs this image; the handler is the only other writer.
nonisolated(unsafe) var ticks: UInt64 = 0

// Invariant: `address` is an 8-byte-aligned block Boot.S reserves and
// `offset` a word offset inside it.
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

@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  switch vector {
  case UInt64(timerVector):
    ticks &+= 1
    x64EndOfInterrupt()
  default:
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
}

@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x2f) }

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    x64SpinPause()
  }
  return true
}

/// One wait that the timer ends. Returns a failure offset, or 0.
func timedWait(
  _ capabilities: X64MonitorWaitCapabilities, _ word: X64IdleWakeWord,
  delivery: X64IdleInterruptDelivery, clearBuffers: Bool
) -> UInt64 {
  guard !x64InterruptsUnmasked() else { return 1 }
  let before = ticks
  let expected = word.load()
  startTimer()
  // A wait may end for no reason; only the interrupt lets the loop finish.
  var waits = 0
  while !timerIsDue() {
    guard
      x64MonitorWait(
        .c1, capabilities: capabilities, word: word, expected: expected, delivery: delivery,
        clearBuffers: clearBuffers) == .woke
    else { return 2 }
    waits += 1
    if waits > 1_000 { return 3 }
  }
  guard waits != 0, !x64InterruptsUnmasked(), word.load() == expected else { return 4 }
  switch delivery {
  case .taken:
    // The handler ran inside the wait.
    guard ticks == before + 1 else { return 5 }
  case .heldPending:
    // Nothing ran: the interrupt waits for the caller.
    guard ticks == before else { return 6 }
    x64UnmaskInterrupts()
    guard spinUntil(1_000_000, { ticks == before + 1 }) else { return 7 }
    _ = x64MaskInterrupts()
  }
  return 0
}

@_cdecl("probe_main")
func main() -> UInt64 {
  // This CPU's control block, descriptor tables and interrupt entry.
  let perCPU = perCPUAddress()
  let tss = tssAddress()
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeX64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(), syscallStackTop: stackTop(),
      speculation: .none),
    x64InstallPerCPUBase(perCPU, bytes: 128)
  else { return 0x01 }
  let exceptionTop = exceptionStackTop()
  guard
    x64WriteTSS(
      into: bytes(tss, 104), rsp0: stackTop(),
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
    unsafe x64PublishThreadStack(
      top: stackTop(), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 0x05 }

  // Without MONITOR and MWAIT, or without the x2APIC whose timer ends the
  // waits, the processor model cannot run the probe.
  let capabilities = x64ProbeMonitorWait()
  var leaf1 = (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
  // Invariant: the tuple is four contiguous aligned UInt32 on this frame.
  withUnsafeMutableBytes(of: &leaf1) { raw in
    _ = unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: raw.bindMemory(to: UInt32.self))
  }
  guard capabilities.usable, leaf1.2 & (1 << 21) != 0 else {
    reportAbsent()
    while true {}
  }

  // The local APIC in x2APIC mode and its timer, one shot.
  guard x64EnableX2APIC() else { return 0x06 }
  guard let timer = x64LVTimerEntry(vector: timerVector, mode: .oneShot, masked: false),
    x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false)
  else { return 0x07 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  x64WriteMSR(X64X2APICMSR.timerDivide, 0xb)  // divide by one
  x64WriteMSR(X64X2APICMSR.lvtTimer, timer)

  // The wake block: whole monitored lines in the kernel half.
  let block = wakeBlockAddress()
  let blockBytes = capabilities.wakeBlockBytes
  guard blockBytes <= 256 else { return 0x08 }
  func wakeWord(_ address: UInt64, _ count: Int) -> X64IdleWakeWord? {
    // Invariant: every address passed is inside the 1024 bytes Boot.S
    // reserves for the wake block or its lower-half alias, which nothing
    // else uses.
    unsafe X64IdleWakeWord(
      storage: UnsafeMutableRawPointer(bitPattern: UInt(address))!, bytes: count,
      capabilities: capabilities)
  }
  guard wakeWord(block + 8, blockBytes) == nil,
    wakeWord(block, blockBytes - 8) == nil,
    // The same memory through the lower half is not kernel memory.
    wakeWord(block - 0xffff_8000_0000_0000, blockBytes) == nil
  else { return 0x09 }
  store(block, 0, 0x55)
  guard let word = wakeWord(block, blockBytes), word.load() == 0 else { return 0x0a }

  // Refusals: interrupts unmasked, and a hint no CPU enumerates (leaf 5
  // counts at most a few sub-states of C0, never a sixteenth).
  x64UnmaskInterrupts()
  startTimer()
  let unmasked = x64MonitorWait(.c1, capabilities: capabilities, word: word, expected: 0)
  let unmaskedTaken = x64MonitorWait(
    .c1, capabilities: capabilities, word: word, expected: 0, delivery: .taken)
  // Refused means nothing waited: the timer is still to fire.
  guard unmasked == .refused, unmaskedTaken == .refused, ticks == 0 else { return 0x0b }
  guard spinUntil(100_000_000, { ticks == 1 }) else { return 0x0c }
  _ = x64MaskInterrupts()
  guard let absent = X64IdleHint(cState: 0, subState: 15),
    x64MonitorWait(absent, capabilities: capabilities, word: word, expected: 0, delivery: .taken)
      == .refused
  else { return 0x0d }

  // A wake sent before the wait: nothing waits, with no interrupt due.
  let seen = word.load()
  guard word.signal() == seen + 1, word.load() == seen + 1 else { return 0x0e }
  guard
    x64MonitorWait(.c1, capabilities: capabilities, word: word, expected: seen, delivery: .taken)
      == .signalled, ticks == 1, !x64InterruptsUnmasked()
  else { return 0x0f }

  // Waits the timer ends.
  var result = timedWait(capabilities, word, delivery: .taken, clearBuffers: false)
  guard result == 0 else { return 0x10 + result }
  result = timedWait(capabilities, word, delivery: .taken, clearBuffers: true)
  guard result == 0 else { return 0x18 + result }
  if heldPendingEnabled() != 0 {
    guard capabilities.interruptBreak else { return 0x20 }
    result = timedWait(capabilities, word, delivery: .heldPending, clearBuffers: false)
    guard result == 0 else { return 0x20 + result }
    result = timedWait(capabilities, word, delivery: .heldPending, clearBuffers: true)
    guard result == 0 else { return 0x28 + result }
  }
  stopTimer()
  guard load(perCPU, X64PerCPULayout.exceptionNesting) == 0 else { return 0x30 }
  return 0
}
