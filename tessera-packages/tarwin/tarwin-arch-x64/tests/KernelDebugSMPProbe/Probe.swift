// A small two-CPU kernel that proves one x64 kernel-debug session can be
// replicated to every online CPU (Tarwin sections 5.1 and 28.5): the same
// `X64KernelDebugSet` image is programmed on CPU 1 and on the boot CPU
// through the production register boundary, and one execution breakpoint
// and one write watchpoint report on whichever CPU executed the matching
// instruction or access, through the real vector entries and trap frame.
//
// x64 debug registers are per-CPU and architecturally identical on every
// CPU, so replication is the whole machine-wide operation: there is no
// feature count to intersect. The evidence is that both CPUs run the same
// register image, the events attribute to the CPU that caused them and to
// the right slot, the execution-breakpoint fault resumes its target after
// the handler lifts the session's breakpoint, and the watchpoint trap
// completes its store exactly once per CPU.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number. Numbers from 0x80 are CPU 1's.
import KCore
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ vector: UInt64, _ rip: UInt64)
@_extern(c, "probe_stop") func stopThisCPU()
@_extern(c, "probe_install_trampoline") func installTrampoline() -> UInt64
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_cpu_block_address") func cpuBlockAddress(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_breakpoint_target_address") func breakpointTargetAddress() -> UInt64
@_extern(c, "probe_watched_address") func watchedAddress() -> UInt64
@_extern(c, "probe_debug_target") func debugTarget() -> UInt64

let stackBytes: UInt64 = 32768
let patience: UInt64 = 200_000_000
let spuriousVector: UInt8 = 0xff

// Offsets inside a CPU's block (Boot.S, probe_cpu_block_address). The
// architecture's cache-line control publication is 128 bytes; this probe's
// owner word rounds the replicated section to 192, so tables start after it.
let perCPUBlockStride = 192
let gdtOffset = UInt64(perCPUBlockStride)
let tssOffset: UInt64 = 256
let pointerOffset: UInt64 = 384

/// The words both CPUs share; each is a kcore atomic. The per-CPU pairs are
/// indexed by CPU: slot `firstOfPair + cpu`.
enum Word: UInt64 {
  case online, command, commandResult, sessionReady
  case breakHits0, breakHits1, breakRIP0, breakRIP1, breakSlots0, breakSlots1
  case watchHits0, watchHits1, watchRIP0, watchRIP1, watchSlots0, watchSlots1
  case registersEvidence0, registersEvidence1, unexpectedEvents
}

// Invariant: Boot.S reserves twenty-four zeroed 8-byte-aligned words at
// `probe_words`, never used as anything but `KernelAtomicUInt64`, whose
// layout is one such word; `Word` has fewer than twenty-four cases.
func word(_ which: Word) -> UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: UInt(wordsAddress() + which.rawValue * 8))!
}
func read(_ which: Word) -> UInt64 { unsafe word(which).pointee.loadAcquire() }
func write(_ which: Word, _ value: UInt64) { unsafe word(which).pointee.storeRelease(value) }
func indexedWord(_ firstOfPair: Word, _ cpu: UInt64) -> Word {
  Word(rawValue: firstOfPair.rawValue + cpu)!
}
func readIndexed(_ firstOfPair: Word, _ cpu: UInt64) -> UInt64 {
  read(indexedWord(firstOfPair, cpu))
}
func writeIndexed(_ firstOfPair: Word, _ cpu: UInt64, _ value: UInt64) {
  write(indexedWord(firstOfPair, cpu), value)
}
func countIndexed(_ firstOfPair: Word, _ cpu: UInt64) {
  _ = unsafe word(indexedWord(firstOfPair, cpu)).pointee.wrappingAddSeqCst(1)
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

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    x64SpinPause()
  }
  return true
}

func thisCPU() -> UInt64 { UInt64(x64LocalAPICID()) }

/// The probe's per-CPU section: one owner variable, as in the IPI probe.
struct ProbePerCPU {
  var section: X64PerCPUSection
  let owner: PerCPUVariableOffset<UInt64>
}
func probePerCPU() -> ProbePerCPU {
  guard var section = X64PerCPUSection(), let owner = section.declare(UInt64.self),
    let stride = section.blockStride, stride == perCPUBlockStride
  else { fail(0x04) }
  return ProbePerCPU(section: section, owner: owner)
}

/// What every CPU does for itself: control block, descriptor tables, IDT,
/// local APIC. Modelled on the IPI probe's bring-up. Returns zero, or the
/// step that failed.
func bringUpThisCPU(_ cpu: UInt64) -> UInt64 {
  let block = cpuBlockAddress(cpu)
  let tss = block + tssOffset
  let gdt = block + gdtOffset
  let pointer = block + pointerOffset
  let exceptionTop = exceptionStackTop(cpu)
  // Invariant: Boot.S reserves and zeroes `perCPUBlockStride` bytes at the
  // start of each CPU's block; each CPU initializes and installs only its own,
  // before its IDT exists, and with interrupts off reads its own instance.
  let perCPU = probePerCPU()
  guard
    unsafe perCPU.section.initializeBlock(
      base: block,
      control: X64PerCPUControl(
        exceptionStackTop: exceptionTop, syscallStackTop: threadStackTop(cpu),
        speculation: .none, processor: UInt64(cpu))),
    x64InstallPerCPUBase(block, section: perCPU.section),
    let owner = unsafe x64PerCPUVariable(perCPU.owner, in: perCPU.section)
  else { return 1 }
  unsafe owner.pointee = cpu + 1
  guard
    x64WriteTSS(
      into: bytes(tss, 104), rsp0: threadStackTop(cpu),
      ist: (
        exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop,
        exceptionTop
      )),
    x64WriteGDT(into: bytes(gdt, X64GDTLayout.byteCount), tssBase: tss)
  else { return 2 }
  unsafe bytes(pointer, 10).storeBytes(
    of: UInt16(X64GDTLayout.byteCount - 1), toByteOffset: 0, as: UInt16.self)
  unsafe bytes(pointer, 10).storeBytes(of: gdt, toByteOffset: 2, as: UInt64.self)
  guard
    unsafe x64InstallSegmentation(
      gdtPointer: UnsafeRawBufferPointer(bytes(pointer, 10)),
      tssSelector: X64GDTLayout.tssSelector),
    x64InstallPerCPUBase(block, section: perCPU.section)
  else { return 3 }
  // One IDT for both CPUs, written by the boot CPU before the other starts.
  let idt = idtAddress()
  if cpu == 0 {
    for vector in 0..<256 {
      guard
        let gate = X64InterruptDescriptor(offset: vectorStubsAddress() + UInt64(vector) * 16)
      else { return 4 }
      store(idt, vector * 16, gate.low)
      store(idt, vector * 16 + 8, gate.high)
    }
  }
  guard x64WriteIDTPointer(into: bytes(pointer, 10), base: idt, entries: 256),
    unsafe x64InstallIDT(pointer: UnsafeRawBufferPointer(bytes(pointer, 10))),
    unsafe x64PublishThreadStack(
      top: threadStackTop(cpu), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 5 }
  guard x64EnableX2APIC(), thisCPU() == cpu else { return 6 }
  guard x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false) else { return 7 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  X64KernelDebugUnit.reset()
  return 0
}

// Debugger state. The boot CPU publishes the session before CPU 1 starts;
// both CPUs only read it afterwards. Each CPU's debug registers are its
// own, so applying the image inside the exception handler reprograms only
// the CPU that trapped.
nonisolated(unsafe) var fullSession = X64KernelDebugSet()
nonisolated(unsafe) var watchpointOnlySession = X64KernelDebugSet()
nonisolated(unsafe) var emptySession = X64KernelDebugSet()

/// Runs on the trapping CPU's exception stack with interrupts off.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  let cpu = thisCPU()
  guard cpu < 2 else { fail(0x20) }
  guard vector == 1 || vector == 3 else {
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
  let evidence = X64KernelDebugUnit.statusAndControl()
  guard
    let trap = x64KernelDebugTrap(
      vector: vector, fromUser: load(frame, X64TrapLayout.fromUser) == 1,
      dr6: evidence.status, dr7: evidence.control)
  else { fail(0x21) }
  let rip = load(frame, X64TrapLayout.rip)
  switch trap {
  case .breakInstruction:
    // No INT3 is placed in this probe.
    fail(0x22)
  case .debugException(let status):
    guard !status.unknown, status.hasDebuggerEvidence, !status.stepping,
      !status.generalDetect
    else { fail(0x23) }
    if status.breakpointSlots != 0 {
      // The execution breakpoint is a fault: the target has not run. Lift
      // the session to its watchpoint-only image so resuming the frame
      // executes the target instead of matching again.
      guard rip == breakpointTargetAddress(), status.watchpointSlots == 0
      else { fail(0x24) }
      countIndexed(.breakHits0, cpu)
      writeIndexed(.breakRIP0, cpu, rip)
      writeIndexed(.breakSlots0, cpu, UInt64(status.breakpointSlots))
      X64KernelDebugUnit.apply(watchpointOnlySession)
    } else if status.watchpointSlots != 0 {
      // The write watchpoint is a trap: the access has completed. Nothing
      // is left programming this CPU afterwards.
      countIndexed(.watchHits0, cpu)
      writeIndexed(.watchRIP0, cpu, rip)
      writeIndexed(.watchSlots0, cpu, UInt64(status.watchpointSlots))
      X64KernelDebugUnit.apply(emptySession)
    } else {
      fail(0x25)
    }
    X64KernelDebugUnit.clearStatus()
  }
}

/// No probe step requests thread work.
@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x26) }

/// Apply the session's full image to this CPU and run the breakpoint and
/// watchpoint against it. Returns the target's answer.
func exerciseOnThisCPU() -> UInt64 {
  X64KernelDebugUnit.apply(fullSession)
  let answer = debugTarget()
  store(watchedAddress(), 0, 0x4444_4444_4444_4444)
  return answer
}

/// The read-back evidence of this CPU's programmed registers: both slot
/// values exact, then the control register whole. Returns zero when the
/// CPU's registers hold the session image.
func registerEvidenceOnThisCPU(expectedControl: UInt64) -> UInt64 {
  let first = X64KernelDebugUnit.registers(0)
  let second = X64KernelDebugUnit.registers(1)
  guard first.value == breakpointTargetAddress(),
    second.value == watchedAddress()
  else { return 1 }
  // DR7 reads back reserved bits outside the session's own enables and
  // RW/LEN fields; the comparison covers exactly the eight enable bits and
  // the four four-bit control fields.
  let control = X64KernelDebugUnit.statusAndControl().control
  guard control & 0xffff_00ff == expectedControl & 0xffff_00ff else { return 2 }
  return 0
}

/// CPU 1, on its own stack, from Boot.S.
@_cdecl("probe_secondary_main")
func secondaryMain() {
  let step = bringUpThisCPU(1)
  guard step == 0 else { fail(0x80 + step) }
  write(.online, 1)
  while true {
    let command = read(.command)
    if command == 1 {
      // Execute the breakpoint and the watched store under the replicated
      // session image, then hold still for the boot CPU's validation.
      let answer = exerciseOnThisCPU()
      write(.commandResult, answer)
      write(.command, 0)
    } else if command == 2 {
      // Program the full image without exercising it and read it back:
      // the replication evidence is that this CPU's registers hold exactly
      // the session the boot CPU built.
      X64KernelDebugUnit.apply(fullSession)
      write(.commandResult, registerEvidenceOnThisCPU(expectedControl: read(.sessionReady)))
      X64KernelDebugUnit.reset()
      write(.command, 0)
    } else if command == 3 {
      // Reset, then execute the target once more: no hit may report.
      X64KernelDebugUnit.reset()
      write(.commandResult, debugTarget())
      write(.command, 0)
    }
    x64SpinPause()
  }
}

@_cdecl("probe_main")
func main() -> UInt64 {
  let step = bringUpThisCPU(0)
  guard step == 0 else { return 0x10 + step }

  // One session for the machine: slot 0 the execution breakpoint, slot 1
  // the write watchpoint, built before CPU 1 can read it.
  guard let breakpoint = X64KernelBreakpoint(address: breakpointTargetAddress()),
    let watchpoint = X64KernelWatchpoint(address: watchedAddress(), length: 8, access: .store)
  else { return 0x30 }
  var set = X64KernelDebugSet()
  guard set.insert(breakpoint), set.insert(watchpoint) else { return 0x31 }
  fullSession = set
  // The watchpoint-only image is the same session with the breakpoint
  // removed, so the watchpoint keeps its slot and the DR6/DR7 attribution
  // is identical on both CPUs.
  var watchOnly = set
  guard watchOnly.remove(breakpoint) else { return 0x32 }
  watchpointOnlySession = watchOnly
  emptySession = X64KernelDebugSet()
  write(.sessionReady, set.debugControl)

  // Start CPU 1 with the harness trampoline through the package's IPI
  // commands, as the IPI probe does.
  guard let start = X64StartupIPIs(trampolinePhysical: installTrampoline(), destination: 1)
  else { return 0x33 }
  x64SendInterruptCommand(start.initAssertCommand)
  _ = spinUntil(1_000_000, { false })
  x64SendInterruptCommand(start.startupCommand)
  if !spinUntil(10_000_000, { read(.online) == 1 }) {
    x64SendInterruptCommand(start.startupCommand)
    guard spinUntil(patience, { read(.online) == 1 }) else { return 0x34 }
  }

  // 1. CPU 1 programs the replicated image and executes both matches. Its
  // hits attribute to CPU 1 only, to slot 0 and slot 1, at the breakpoint
  // address itself, and the target still answers 0x33 because the handler's
  // resumption executed it once.
  write(.command, 1)
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x40 }
  guard read(.commandResult) == 0x33 else { return 0x41 }
  guard readIndexed(.breakHits0, 1) == 1, readIndexed(.watchHits0, 1) == 1,
    readIndexed(.breakHits0, 0) == 0, readIndexed(.watchHits0, 0) == 0
  else { return 0x42 }
  guard readIndexed(.breakRIP0, 1) == breakpointTargetAddress() else { return 0x43 }
  guard readIndexed(.breakSlots0, 1) == 1, readIndexed(.watchSlots0, 1) == 2 else { return 0x44 }
  guard load(watchedAddress(), 0) == 0x4444_4444_4444_4444 else { return 0x45 }

  // 2. CPU 1 programs the full image once more and reads it back: the
  // replicated registers hold exactly the session's slot values and control.
  write(.command, 2)
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x46 }
  guard read(.commandResult) == 0 else { return 0x47 }

  // 3. The same image on the boot CPU: one breakpoint hit and one
  // watchpoint hit on CPU 0 only, with the same slot attribution.
  store(watchedAddress(), 0, 0x1111_1111_1111_1111)
  let answer = exerciseOnThisCPU()
  guard answer == 0x33 else { return 0x50 }
  guard readIndexed(.breakHits0, 0) == 1, readIndexed(.watchHits0, 0) == 1,
    readIndexed(.breakHits0, 1) == 1, readIndexed(.watchHits0, 1) == 1
  else { return 0x51 }
  guard readIndexed(.breakRIP0, 0) == breakpointTargetAddress() else { return 0x52 }
  guard readIndexed(.breakSlots0, 0) == 1, readIndexed(.watchSlots0, 0) == 2 else { return 0x53 }
  guard load(watchedAddress(), 0) == 0x4444_4444_4444_4444 else { return 0x54 }
  // The boot CPU's handler left it with the empty image too: programming
  // the full image again must read back exactly on this CPU as well.
  X64KernelDebugUnit.apply(fullSession)
  guard registerEvidenceOnThisCPU(expectedControl: read(.sessionReady)) == 0 else { return 0x55 }
  X64KernelDebugUnit.reset()

  // 4. Reset both CPUs; the target executes once more on each without a
  // single further hit.
  write(.command, 3)
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x60 }
  guard read(.commandResult) == 0x33, debugTarget() == 0x33 else { return 0x61 }
  guard readIndexed(.breakHits0, 0) == 1, readIndexed(.breakHits0, 1) == 1,
    readIndexed(.watchHits0, 0) == 1, readIndexed(.watchHits0, 1) == 1
  else { return 0x62 }
  return 0
}
