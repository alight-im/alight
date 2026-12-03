// A small kernel that idles an x64 CPU without a wake word (Tarwin sections
// 12.7 and 26.1; decision AX-056) and reads and writes system I/O ports,
// on QEMU.
//
// One CPU, the local APIC timer in x2APIC mode as the wake source, the
// package's exception path taking the interrupt. The probe checks that:
//
// - the ports read and write the width named: the serial port's scratch
//   register, the firmware configuration device's signature and the PCI
//   configuration address register;
// - a halt wait is refused with interrupts unmasked, and nothing waits;
// - a halt wait ends with the timer interrupt, handled before the call
//   returns, interrupts masked again on return, with and without the
//   buffer overwrite;
// - a halt wait entered with the interrupt already pending returns with it
//   handled;
// - a debug trap that arrives exactly on the HLT, after the STI before it,
//   resumes past the HLT: with no interrupt source armed the call returns
//   all the same (and likewise on the MWAIT that takes its interrupt, on a
//   processor model that has MONITOR);
// - a port wait is refused with interrupts unmasked, and returns with a
//   pending interrupt still pending and taken when the caller unmasks
//   (QEMU has no processor idle port, so the CPU does not stop there);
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
@_extern(c, "probe_note_monitor") func noteMonitor()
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
@_extern(c, "probe_halt_address") func haltAddress() -> UInt64
@_extern(c, "probe_halt_resume_address") func haltResumeAddress() -> UInt64
@_extern(c, "probe_monitor_taken_address") func monitorTakenAddress() -> UInt64
@_extern(c, "probe_monitor_resume_address") func monitorResumeAddress() -> UInt64
@_extern(c, "probe_stepped_halt_wait") func steppedHaltWait(_ flags: UInt64) -> UInt64
@_extern(c, "probe_stepped_monitor_wait")
func steppedMonitorWait(_ hint: UInt64, _ flags: UInt64, _ word: UInt64, _ expected: UInt64)
  -> UInt64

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

// The debug traps of a stepped wait: how many were taken, how many of them
// on a wait instruction itself (the entry must have moved every one), and
// how many resumed just past one.
nonisolated(unsafe) var steps: UInt64 = 0
nonisolated(unsafe) var stepsOnWait: UInt64 = 0
nonisolated(unsafe) var stepsPastWait: UInt64 = 0

@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  switch vector {
  case UInt64(timerVector):
    ticks &+= 1
    x64EndOfInterrupt()
  case 1:
    // A single-step trap: the frame's RIP is the instruction that runs
    // next.
    steps &+= 1
    let rip = load(frame, X64TrapLayout.rip)
    if rip == haltAddress() || rip == monitorTakenAddress() { stepsOnWait &+= 1 }
    if rip == haltResumeAddress() || rip == monitorResumeAddress() {
      stepsPastWait &+= 1
      // The routine is past its wait: stop stepping.
      store(frame, X64TrapLayout.rflags, load(frame, X64TrapLayout.rflags) & ~0x100)
    }
    if steps > 10_000 { fail(0x3e) }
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

/// One halt wait that the timer ends. Returns a failure offset, or 0.
func timedHalt(clearBuffers: Bool) -> UInt64 {
  guard !x64InterruptsUnmasked() else { return 1 }
  let before = ticks
  startTimer()
  // A wait may end for no reason; only the interrupt lets the loop finish.
  var waits = 0
  while ticks == before {
    guard x64HaltWait(clearBuffers: clearBuffers) == .woke else { return 2 }
    waits += 1
    if waits > 1_000 { return 3 }
  }
  // The handler ran inside the wait, once, and interrupts are masked again.
  guard !x64InterruptsUnmasked(), ticks == before + 1, timerIsDue() else { return 4 }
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

  // Without the x2APIC whose timer ends the waits the processor model
  // cannot run the probe.
  var leaf1 = (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
  // Invariant: the tuple is four contiguous aligned UInt32 on this frame.
  withUnsafeMutableBytes(of: &leaf1) { raw in
    _ = unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: raw.bindMemory(to: UInt32.self))
  }
  guard leaf1.2 & (1 << 21) != 0 else {
    reportAbsent()
    while true {}
  }

  // System I/O ports. The serial port's scratch register holds a byte; the
  // firmware configuration device answers its signature a byte at a time
  // after a 16-bit selector; the PCI configuration address register holds
  // 32 bits, and the vendor of the host bridge it then names is not all
  // ones, at both widths.
  x64PortWrite8(0x3ff, 0x5a)
  guard x64PortRead8(0x3ff) == 0x5a else { return 0x40 }
  x64PortWrite8(0x3ff, 0xa5)
  guard x64PortRead8(0x3ff) == 0xa5 else { return 0x41 }
  guard x64PortWrite16(0x510, 0) else { return 0x42 }
  guard x64PortRead8(0x511) == 0x51, x64PortRead8(0x511) == 0x45,
    x64PortRead8(0x511) == 0x4d, x64PortRead8(0x511) == 0x55
  else { return 0x43 }
  guard x64PortWrite32(0xcf8, 0x8000_0000), x64PortRead32(0xcf8) == 0x8000_0000
  else { return 0x44 }
  guard let identity = x64PortRead32(0xcfc), let vendor = x64PortRead16(0xcfc),
    vendor != 0xffff, UInt16(truncatingIfNeeded: identity) == vendor,
    x64PortRead8(0xcfc) == UInt8(truncatingIfNeeded: vendor)
  else { return 0x45 }
  guard x64PortWrite32(0xcf8, 0) else { return 0x46 }
  // An access that would run past the last port is not made.
  guard x64PortRead16(0xffff) == nil, x64PortRead32(0xfffd) == nil,
    !x64PortWrite16(0xffff, 0), !x64PortWrite32(0xfffe, 0)
  else { return 0x47 }

  // The local APIC in x2APIC mode and its timer, one shot.
  guard x64EnableX2APIC() else { return 0x06 }
  guard let timer = x64LVTimerEntry(vector: timerVector, mode: .oneShot, masked: false),
    x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false)
  else { return 0x07 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  x64WriteMSR(X64X2APICMSR.timerDivide, 0xb)  // divide by one
  x64WriteMSR(X64X2APICMSR.lvtTimer, timer)

  // Refusals: interrupts unmasked. Refused means nothing waited: the
  // timer is still to fire.
  guard let port = X64PortIdleState(port: 0x614, settlePort: 0x608) else { return 0x09 }
  x64UnmaskInterrupts()
  startTimer()
  guard x64HaltWait() == .refused, x64PortWait(port) == .refused, ticks == 0 else { return 0x0b }
  guard spinUntil(100_000_000, { ticks == 1 }) else { return 0x0c }
  _ = x64MaskInterrupts()

  // Halt waits the timer ends.
  var result = timedHalt(clearBuffers: false)
  guard result == 0 else { return 0x10 + result }
  result = timedHalt(clearBuffers: true)
  guard result == 0 else { return 0x18 + result }

  // The interrupt is pending before the wait: it ends the halt at once and
  // is handled inside the call.
  var before = ticks
  startTimer()
  guard spinUntil(100_000_000, { timerIsDue() }), ticks == before else { return 0x20 }
  guard x64HaltWait() == .woke, ticks == before + 1, !x64InterruptsUnmasked() else { return 0x21 }

  // A trap exactly on the wait instruction. Nothing is armed that could
  // end a halt: only resuming past it returns.
  stopTimer()
  before = ticks
  guard steppedHaltWait(0) == 2 else { return 0x22 }
  guard stepsPastWait == 1, stepsOnWait == 0, steps > 1, ticks == before,
    !x64InterruptsUnmasked()
  else { return 0x23 }
  let capabilities = x64ProbeMonitorWait()
  if capabilities.usable {
    let block = wakeBlockAddress()
    // Invariant: Boot.S reserves 1024 bytes for the wake block, aligned to
    // 256, which nothing else uses.
    guard capabilities.wakeBlockBytes <= 256,
      let word = unsafe X64IdleWakeWord(
        storage: UnsafeMutableRawPointer(bitPattern: UInt(block))!,
        bytes: capabilities.wakeBlockBytes, capabilities: capabilities)
    else { return 0x24 }
    steps = 0
    stepsPastWait = 0
    // C1, interrupts taken inside the wait (flag bit 2), the word unmoved.
    guard steppedMonitorWait(0, 4, block, word.load()) == 2 else { return 0x25 }
    guard stepsPastWait == 1, stepsOnWait == 0, steps > 1, ticks == before,
      !x64InterruptsUnmasked()
    else { return 0x26 }
    noteMonitor()
  }

  // A port wait holds the interrupt pending: it returns with the handler
  // not yet run, and the interrupt is taken when the caller unmasks.
  before = ticks
  startTimer()
  guard spinUntil(100_000_000, { timerIsDue() }) else { return 0x28 }
  guard x64PortWait(port) == .woke, x64PortWait(port, clearBuffers: true) == .woke,
    ticks == before, !x64InterruptsUnmasked()
  else { return 0x29 }
  x64UnmaskInterrupts()
  guard spinUntil(1_000_000, { ticks == before + 1 }) else { return 0x2a }
  _ = x64MaskInterrupts()
  stopTimer()
  guard load(perCPU, X64PerCPULayout.exceptionNesting) == 0 else { return 0x30 }
  return 0
}
