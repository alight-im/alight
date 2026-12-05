// A small kernel that enters the idle states of an x64 CPU through
// `X64IdlePort` (Tarwin sections 12.7 and 26.1; decisions PW-095 and
// PW-096), on QEMU.
//
// One CPU, the local APIC timer in x2APIC mode as the wake source, the
// architecture package's exception path taking the interrupt where the
// processor model needs MWAIT to take it. The probe checks that:
//
// - a wake block that is misplaced, misaligned or short is not accepted;
// - the port refuses nothing it cannot enter, rejects firmware, port-read
//   and unenumerated MONITOR/MWAIT states, and waits for nothing with
//   interrupts unmasked;
// - a wake word that moved on before the wait ends the pass without
//   waiting;
// - architectural and table-described MWAIT entries end with the timer
//   interrupt. On a processor without the interrupt-break extension the
//   handler runs before the port returns; with it the handler stays
//   pending until the caller unmasks, as the port's delivery decision
//   requires;
// - the idle entry path (`CPUIdleStateSet.enterIdle`) withdraws the state
//   the CPU cannot enter, tries the table-described MWAIT state and counts
//   every stay;
// - the registers a caller holds across a call survive each wait.
//
// QEMU's emulated CPU enumerates the interrupt-break extension but raises
// #GP when MWAIT uses it, so `run.sh` uses that delivery only under
// hardware virtualization on a host processor that has it. The emulated
// run still uses the production port with its delivery constrained to the
// form the processor really executes.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchX64
import TarwinPower
import TarwinPowerPorts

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
@_extern(c, "probe_tables_address") func tablesAddress() -> UInt64
@_extern(c, "probe_gdt_address") func gdtAddress() -> UInt64
@_extern(c, "probe_tss_address") func tssAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_pointer_address") func pointerAddress() -> UInt64
/// Nonzero when `run.sh` started the image with the held-pending waits on.
@_extern(c, "probe_held_pending_enabled") func heldPendingEnabled() -> UInt64
@_extern(c, "probe_now") func now() -> UInt64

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

/// Finish the one-shot timer interrupt according to the delivery the port
/// used. Returns whether exactly that interrupt was accounted for.
func finishTimer(before: UInt64, capabilities: X64MonitorWaitCapabilities) -> Bool {
  switch x64IdleDelivery(capabilities) {
  case .taken:
    return ticks == before + 1
  case .heldPending:
    guard ticks == before else { return false }
    x64UnmaskInterrupts()
    let taken = spinUntil(1_000_000, { ticks == before + 1 })
    _ = x64MaskInterrupts()
    return taken && ticks == before + 1
  }
}

/// One entry through the production port that the timer ends. Returns a
/// failure offset, or 0.
func timedWait(
  _ capabilities: X64MonitorWaitCapabilities, _ word: X64IdleWakeWord,
  entry: IdleEntry, clearBuffers: Bool
) -> UInt64 {
  guard !x64InterruptsUnmasked() else { return 1 }
  let before = ticks
  let expected = word.load()
  startTimer()
  // A wait may end for no reason; only the interrupt lets the loop finish.
  var waits = 0
  while !timerIsDue() {
    guard
      let port = X64IdlePort(
        capabilities: capabilities, word: word, expected: expected,
        clearBuffers: clearBuffers),
      port.enter(entry) == .stayed(contextLost: false)
    else { return 2 }
    waits += 1
    if waits > 1_000 { return 3 }
  }
  guard waits != 0, !x64InterruptsUnmasked(), word.load() == expected else { return 4 }
  guard finishTimer(before: before, capabilities: capabilities) else { return 5 }
  return 0
}

/// The idle entry path over the port: a CPU whose firmware tables list the
/// architectural state, an MWAIT state and a deeper MWAIT state this CPU
/// does not enumerate.
func entryPath(_ capabilities: X64MonitorWaitCapabilities, _ word: X64IdleWakeWord) -> UInt64 {
  // Invariant: Boot.S reserves 4096 zeroed writable bytes, 64-byte aligned,
  // at the tables address; the four quarters used here do not overlap and
  // the guard proves three states fit in the first.
  let base = UInt(tablesAddress())
  guard MemoryLayout<CPUIdleState>.stride * 3 <= 1024,
    MemoryLayout<CPUIdleRange>.stride <= 1024,
    let stateMemory = unsafe UnsafeMutableRawPointer(bitPattern: base),
    let architectural = CPUIdleState(
      cState: .architectural, type: 1, latencyUS: 1, residencyFactor: 2,
      timerAlwaysRuns: true),
    let monitorWait = CPUIdleState(
      cState: .monitorWait(0), type: 2, latencyUS: 20, residencyFactor: 2,
      timerAlwaysRuns: true),
    let unenumerated = CPUIdleState(
      cState: .monitorWait(0xff), type: 3, latencyUS: 400, residencyFactor: 2,
      timerAlwaysRuns: true),
    let range = CPUIdleRange(start: 0, count: 3)
  else { return 0x70 }
  let states = unsafe stateMemory.bindMemory(to: CPUIdleState.self, capacity: 3)
  unsafe states.initialize(to: architectural)
  unsafe (states + 1).initialize(to: monitorWait)
  unsafe (states + 2).initialize(to: unenumerated)
  let ranges = unsafe (stateMemory + 1024).bindMemory(to: CPUIdleRange.self, capacity: 1)
  unsafe ranges.initialize(to: range)
  guard
    let set = unsafe CPUIdleStateSet(
      states: UnsafeBufferPointer(start: states, count: 3),
      ranges: UnsafeBufferPointer(start: ranges, count: 1)),
    let bookBytes = IdleResidencyBook.byteCount(cpuCount: 1, widestCount: 3), bookBytes <= 1024,
    let book = unsafe IdleResidencyBook(
      initializing: UnsafeMutableRawBufferPointer(start: stateMemory + 2048, count: 1024),
      cpuCount: 1, widestCount: 3),
    let withdrawals = unsafe IdleStateWithdrawals(
      initializing: UnsafeMutableRawBufferPointer(start: stateMemory + 3072, count: 1024),
      cpuCount: 1)
  else { return 0x71 }

  // Boot: the unenumerated deep state goes before any idle pass finds out.
  guard
    let boot = X64IdlePort(
      capabilities: capabilities, word: word, expected: word.load(), clearBuffers: false),
    set.withdrawUnenterable(cpu: 0, port: boot, withdrawals: withdrawals) == 1,
    withdrawals.isWithdrawn(cpu: 0, state: 2), !withdrawals.isWithdrawn(cpu: 0, state: 1)
  else { return 0x72 }

  // The governor asks for the deepest state: the table's MWAIT entry is
  // what the CPU enters, and every spuriously ended wait is counted too.
  let before = ticks
  startTimer()
  var passes: UInt64 = 0
  while !timerIsDue() {
    guard
      let port = X64IdlePort(
        capabilities: capabilities, word: word, expected: word.load(), clearBuffers: false),
      let entered = set.enterIdle(
        cpu: 0, index: 2, port: port, book: book, withdrawals: withdrawals, bootNow: now),
      entered.state == 1, entered.stay == .stayed(contextLost: false),
      !entered.waitedInstead, !entered.withdrew
    else { return 0x73 }
    passes += 1
    if passes > 1_000 { return 0x74 }
  }
  guard finishTimer(before: before, capabilities: capabilities) else { return 0x75 }

  // Each stay was counted against the MWAIT state the CPU was in; the
  // withdrawn deep state has none.
  guard let shallow = book.residency(cpu: 0, state: 0),
    let waited = book.residency(cpu: 0, state: 1),
    let never = book.residency(cpu: 0, state: 2),
    shallow.entries == 0, waited.entries == passes, never.entries == 0,
    !x64InterruptsUnmasked()
  else { return 0x76 }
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
  let probed = x64ProbeMonitorWait()
  var leaf1 = (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
  // Invariant: the tuple is four contiguous aligned UInt32 on this frame.
  withUnsafeMutableBytes(of: &leaf1) { raw in
    _ = unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: raw.bindMemory(to: UInt32.self))
  }
  guard probed.usable, leaf1.2 & (1 << 21) != 0 else {
    reportAbsent()
    while true {}
  }

  // QEMU enumerates the interrupt-break extension in TCG but does not
  // execute it. Use the extension only when the runner proved the image is
  // on hardware that has it; otherwise describe the same CPU with the
  // delivery MWAIT really executes here. Every other enumerated fact is
  // unchanged.
  let heldPending = heldPendingEnabled() != 0
  guard !heldPending || probed.interruptBreak else { return 0x06 }
  let capabilities = X64MonitorWaitCapabilities(
    cpuid1ECX: probed.present ? 1 << 3 : 0,
    leaf5: (
      eax: probed.smallestLine, ebx: probed.largestLine,
      ecx: heldPending ? 3 : 1, edx: probed.subStates
    ))

  // The local APIC in x2APIC mode and its timer, one shot.
  guard x64EnableX2APIC() else { return 0x07 }
  guard let timer = x64LVTimerEntry(vector: timerVector, mode: .oneShot, masked: false),
    x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false)
  else { return 0x08 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  x64WriteMSR(X64X2APICMSR.timerDivide, 0xb)  // divide by one
  x64WriteMSR(X64X2APICMSR.lvtTimer, timer)

  // The wake block: whole monitored lines in the kernel half.
  let block = wakeBlockAddress()
  let blockBytes = capabilities.wakeBlockBytes
  guard blockBytes <= 256 else { return 0x09 }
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
  else { return 0x0a }
  store(block, 0, 0x55)
  guard let word = wakeWord(block, blockBytes), word.load() == 0 else { return 0x0b }

  guard
    let open = X64IdlePort(
      capabilities: capabilities, word: word, expected: word.load(), clearBuffers: false),
    open.admits(.architectural), open.admits(.monitorWait(0)),
    !open.admits(.monitorWait(0xff)), !open.admits(.portRead(0x80)),
    !open.admits(.firmwareCall(0)),
    open.enter(.portRead(0x80)) == .rejected,
    open.enter(.firmwareCall(0)) == .rejected,
    open.enter(.monitorWait(0xff)) == .rejected
  else { return 0x0c }

  // With interrupts unmasked nothing waits. No timer is running: a wait
  // here would never end.
  x64UnmaskInterrupts()
  let openArchitectural = open.enter(.architectural)
  let openMonitorWait = open.enter(.monitorWait(0))
  _ = x64MaskInterrupts()
  guard openArchitectural == .woken, openMonitorWait == .refused, ticks == 0 else { return 0x0d }

  // A wake sent after the idle loop looked: no wait in either kind of
  // MWAIT entry, and no interrupt is due.
  let seen = word.load()
  guard word.signal() == seen + 1, word.load() == seen + 1 else { return 0x0e }
  guard
    let late = X64IdlePort(
      capabilities: capabilities, word: word, expected: seen, clearBuffers: false),
    late.enter(.architectural) == .woken, late.enter(.monitorWait(0)) == .woken,
    ticks == 0, !x64InterruptsUnmasked()
  else { return 0x0f }

  // Architectural C1 and the same state as a firmware table describes it,
  // each through the production port and each ended by the real timer.
  var result = timedWait(
    capabilities, word, entry: .architectural, clearBuffers: false)
  guard result == 0 else { return 0x10 + result }
  result = timedWait(
    capabilities, word, entry: .monitorWait(0), clearBuffers: false)
  guard result == 0 else { return 0x18 + result }
  result = timedWait(
    capabilities, word, entry: .architectural, clearBuffers: true)
  guard result == 0 else { return 0x20 + result }

  result = entryPath(capabilities, word)
  guard result == 0 else { return result }
  stopTimer()
  guard load(perCPU, X64PerCPULayout.exceptionNesting) == 0 else { return 0x30 }
  return 0
}
