// A small two-CPU kernel that proves Tarwin's x64 kernel IPIs (Tarwin
// section 18.3) on QEMU.
//
// Each CPU installs its own control block, descriptor tables and local APIC
// in x2APIC mode with the package's Swift code. The boot CPU then checks:
//
// 1. a reschedule IPI reaches the CPU named and no other;
// 2. a kcore remote call (KC-024) runs on the other CPU, and its routine can
//    send an IPI back;
// 3. three calls posted while the target holds a kcore interrupt-masking
//    lock ask for one interrupt, which stays pending until the lock is
//    released and then runs all three oldest first;
// 4. a reschedule IPI waits for the end of such a critical section, and
//    only for that;
// 5. stop, an NMI, goes through the mask that holds a reschedule back, to
//    every CPU but the sender, and the stopped CPU takes nothing afterwards.
//
// Each CPU's block at GS base is an `X64PerCPUSection` block (Tarwin
// section 8.4): the entry assembly's control words, then two variables the
// probe declares through the section. Every interrupt checks, through the
// running CPU's base, that the block is its own and counts itself there;
// the boot CPU reads both CPUs' counts at the end.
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
@_extern(c, "probe_stop") func stopThisCPU()
@_extern(c, "probe_install_trampoline") func installTrampoline() -> UInt64
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_cpu_block_address") func cpuBlockAddress(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_queue_address") func queueAddress() -> UInt64
@_extern(c, "probe_calls_address") func callsAddress() -> UInt64
@_extern(c, "probe_native_slots_address") func nativeSlotsAddress() -> UInt64
@_extern(c, "probe_native_recovery_address") func nativeRecoveryAddress() -> UInt64
@_extern(c, "probe_native_state_address") func nativeStateAddress() -> UInt64
@_extern(c, "probe_trigger_invalid_opcode") func triggerInvalidOpcode()
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64

let nmiVector: UInt64 = 2
let spuriousVector: UInt8 = 0xff
let stackBytes: UInt64 = 32768
let patience: UInt64 = 200_000_000

// Offsets inside a CPU's block (Boot.S, probe_cpu_block_address). The
// architecture's cache-line control publication is 128 bytes; the two words
// this probe declares through the section round its replicated block to 192.
// Descriptor tables start after that stride rather than overlaying the
// per-CPU variables.
let perCPUBlockStride = 192
let gdtOffset = UInt64(perCPUBlockStride)
let tssOffset: UInt64 = 256
let pointerOffset: UInt64 = 384

/// The words both CPUs share; each is a kcore atomic.
enum Word: UInt64 {
  case online, reschedulesOnBoot, reschedulesOnSecondary, stopsOnBoot
  case command, holding, release, pending
  case callsRun, callOrder, callCPUs
  case stopRequested, stopEvidence, reschedulesAtStop
  case nativeTrap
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

/// Which of the two fixed kernel IPIs this CPU's local APIC holds pending:
/// bit 0 the remote call, bit 1 the reschedule. Both vectors are in the
/// last of the eight interrupt-request registers, x2APIC registers 0x820
/// to 0x827, 32 vectors each.
func pendingKernelIPIs() -> UInt64 {
  let requests = x64MSR(0x827)
  var pending: UInt64 = 0
  if let vector = X64KernelIPI.remoteCall.vector, requests >> UInt64(vector & 31) & 1 != 0 {
    pending |= 1
  }
  if let vector = X64KernelIPI.reschedule.vector, requests >> UInt64(vector & 31) & 1 != 0 {
    pending |= 2
  }
  return pending
}

/// The probe's per-CPU section: the same value on both CPUs, since the
/// declarations are made in the same order.
struct ProbePerCPU {
  var section: X64PerCPUSection
  /// The CPU number plus one, written by the CPU when it installs its block.
  let owner: PerCPUVariableOffset<UInt64>
  /// Interrupts this CPU's dispatcher took.
  let interruptsTaken: PerCPUVariableOffset<UInt64>
}
func probePerCPU() -> ProbePerCPU {
  guard var section = X64PerCPUSection(), let owner = section.declare(UInt64.self),
    let interruptsTaken = section.declare(UInt64.self),
    // The fixed layout above leaves exactly this stride before the GDT.
    let stride = section.blockStride, stride == perCPUBlockStride
  else { fail(0x04) }
  return ProbePerCPU(section: section, owner: owner, interruptsTaken: interruptsTaken)
}

/// What every CPU does for itself: its control block, descriptor tables and
/// local APIC. Returns zero, or the step that failed.
func bringUpThisCPU(_ cpu: UInt64) -> UInt64 {
  let block = cpuBlockAddress(cpu)
  let tss = block + tssOffset
  let gdt = block + gdtOffset
  let pointer = block + pointerOffset
  let exceptionTop = exceptionStackTop(cpu)
  // Invariant: Boot.S reserves and zeroes `perCPUBlockStride` bytes at the
  // start of each CPU's block; each CPU initializes and installs only its
  // own, before its IDT exists, and with interrupts off reads its own
  // instance.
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
  // The pseudo-descriptor LGDT reads: a 16-bit limit, then the base.
  unsafe bytes(pointer, 10).storeBytes(
    of: UInt16(X64GDTLayout.byteCount - 1), toByteOffset: 0, as: UInt16.self)
  unsafe bytes(pointer, 10).storeBytes(of: gdt, toByteOffset: 2, as: UInt64.self)
  guard
    unsafe x64InstallSegmentation(
      gdtPointer: UnsafeRawBufferPointer(bytes(pointer, 10)),
      tssSelector: X64GDTLayout.tssSelector),
    // Reloading GS with a selector cleared its base.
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
  // No I/O APIC interrupt is in use here, so nothing depends on whether
  // this APIC broadcasts its EOIs; not every model can suppress that.
  guard x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false) else { return 7 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)

  // Native-probe publication is exact CPU-local evidence: the dense number
  // is this CPU's logical index, malformed tables change nothing, and the
  // exported helper reads only this CPU's precomputed slot through GS base.
  guard unsafe x64CurrentLogicalProcessor() == cpu else { return 8 }
  let slots = nativeSlotsAddress()
  guard unsafe !x64PublishProbeFrameTable(base: slots + 4, slots: 2),
    unsafe !x64PublishProbeFrameTable(base: slots, slots: 0),
    unsafe !x64PublishProbeFrameTable(base: slots, slots: cpu),
    unsafe x64PublishProbeFrameTable(base: slots, slots: 2)
  else { return 8 }
  let slot = slots + cpu * X64NativeProbe.frameSlotBytes
  // Invariant: Boot.S reserves exactly two aligned zeroed pointer slots at
  // `probe_native_slots`; each CPU writes only the slot its dense number
  // indexes, as the probe dispatcher does for its helper frame word.
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(slot))!.pointee = slot
  guard unsafe x64ProbeCurrentFrame() == UnsafeMutableRawPointer(bitPattern: UInt(slot))
  else { return 9 }
  unsafe x64UnpublishProbeFrameTable()
  guard unsafe x64ProbeCurrentFrame() == nil else { return 10 }
  return 0
}

/// Run one synchronous kernel trap through the same architectural frame a
/// native-probe trap uses. Reaching the instruction after the trigger proves
/// the recovery landing pad preserved the interrupted stack; its memory
/// evidence proves the first argument register was replaced exactly.
func proveNativeTrapRecovery() -> UInt64 {
  let state = nativeStateAddress()
  store(state, 0, 0)
  store(state, 8, 0)
  write(.nativeTrap, 1)
  triggerInvalidOpcode()
  write(.nativeTrap, 0)
  guard load(state, 0) == state, load(state, 8) == 1 else { return 0x90 }
  return 0
}

/// Runs on the receiving CPU's exception stack with interrupts off.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  let cpu = thisCPU()
  let top = exceptionStackTop(cpu)
  let sp = stackPointer()
  guard cpu < 2, sp < top, sp >= top - stackBytes else { fail(0x20) }
  // Invariant: this runs with interrupts off on the CPU whose block
  // `bringUpThisCPU` installed, so both pointers are this CPU's instances.
  let perCPU = probePerCPU()
  guard let owner = unsafe x64PerCPUVariable(perCPU.owner, in: perCPU.section),
    let taken = unsafe x64PerCPUVariable(perCPU.interruptsTaken, in: perCPU.section),
    unsafe owner.pointee == cpu + 1
  else { fail(0x27) }
  unsafe taken.pointee &+= 1
  if vector == UInt64(X64ExceptionVector.invalidOpcode.rawValue), read(.nativeTrap) == 1 {
    // The probe-owned invalid opcode must both classify as native-probe
    // recovery and perform the frame mutation; the interrupted instruction
    // stream resumes only if the mutation preserves its exact machine state.
    guard var trap = unsafe X64TrapFrame(bytes: bytes(frame, X64TrapLayout.allocationSize))
    else { fail(0x28) }
    let state = nativeStateAddress()
    guard
      let recovery = X64ProbeTrapRecovery(
        programCounter: nativeRecoveryAddress(), argument: state),
      case .nativeProbeTrap(let dispatched) = trap.disposition(
        copyFaults: .empty, probeRecovery: recovery),
      dispatched == recovery,
      trap.resumeKernelTrap(recovery)
    else { fail(0x29) }
    return
  }
  if vector == nmiVector {
    // Stop carries no vector: the sender published the request first.
    guard read(.stopRequested) == 1 else { fail(0x21) }
    guard cpu == 1 else {
      count(.stopsOnBoot)
      return
    }
    // What the stop interrupted: the lock held, interrupts off.
    let masked = load(frame, X64TrapLayout.rflags) & x64InterruptFlag == 0
    write(.reschedulesAtStop, read(.reschedulesOnSecondary))
    write(.stopEvidence, 1 | read(.holding) << 1 | (masked ? 4 : 0) | pendingKernelIPIs() << 3)
    stopThisCPU()
    fail(0x25)
  }
  guard let ipi = X64KernelIPI(acknowledgedVector: vector) else {
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
  switch ipi {
  case .reschedule:
    count(cpu == 0 ? .reschedulesOnBoot : .reschedulesOnSecondary)
    x64EndOfInterrupt()
  case .remoteCall:
    guard cpu == 1 else { fail(0x22) }
    // Ended first: a post during the drain below finds the queue empty and
    // its IPI must be a new interrupt.
    x64EndOfInterrupt()
    _ = unsafe secondaryQueue().pointee.drain { routine, argument in
      write(.callOrder, read(.callOrder) << 4 | argument)
      write(.callCPUs, read(.callCPUs) << 4 | (thisCPU() + 1))
      if routine == 2 {
        guard x64SendKernelIPI(.reschedule, to: 0) else { fail(0x23) }
      }
      count(.callsRun)
    }
  case .stop:
    fail(0x24)
  }
}

/// No probe step requests thread work.
@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x26) }

/// CPU 1, on its own stack, from Boot.S.
@_cdecl("probe_secondary_main")
func secondaryMain() {
  let step = bringUpThisCPU(1)
  guard step == 0 else { fail(0x80 + step) }
  x64UnmaskInterrupts()
  let lock = InterruptMaskingSpinLock(mask: X64InterruptFlagMask())
  write(.online, 1)
  while true {
    if read(.command) == 1 {
      let token = lock.lock(pause: { x64SpinPause() })
      write(.pending, 0)
      write(.holding, 1)
      // Interrupts are off here, so what arrives stays in the request
      // register; say so for the boot CPU, which cannot read it.
      guard
        spinUntil(
          patience,
          {
            write(.pending, pendingKernelIPIs())
            return read(.release) == 1
          })
      else { fail(0x88) }
      write(.release, 0)
      write(.command, 0)
      write(.holding, 0)
      lock.unlock(token)
    }
    x64SpinPause()
  }
}

@_cdecl("probe_main")
func main() -> UInt64 {
  let step = bringUpThisCPU(0)
  guard step == 0 else { return 0x10 + step }
  x64UnmaskInterrupts()
  let nativeTrapStep = proveNativeTrapRecovery()
  guard nativeTrapStep == 0 else { return nativeTrapStep }

  // CPU 1's queue and the requests exist before it can be interrupted.
  // Invariant: the storage is reserved, zeroed and so far unused (see
  // `secondaryQueue` and `call`).
  unsafe secondaryQueue().initialize(to: KernelRemoteCallQueue())
  for index in 0..<4 { unsafe call(index).initialize(to: KernelRemoteCall()) }

  // Start CPU 1: INIT, then the startup IPI, a second one if the first was
  // not taken.
  guard let start = X64StartupIPIs(trampolinePhysical: installTrampoline(), destination: 1)
  else { return 0x30 }
  x64SendInterruptCommand(start.initAssertCommand)
  _ = spinUntil(1_000_000, { false })
  x64SendInterruptCommand(start.startupCommand)
  if !spinUntil(10_000_000, { read(.online) == 1 }) {
    x64SendInterruptCommand(start.startupCommand)
    guard spinUntil(patience, { read(.online) == 1 }) else { return 0x31 }
  }

  // 1. Reschedule reaches the CPU named and no other.
  guard x64SendKernelIPI(.reschedule, to: 1) else { return 0x40 }
  guard spinUntil(patience, { read(.reschedulesOnSecondary) == 1 }) else { return 0x41 }
  guard read(.reschedulesOnBoot) == 0 else { return 0x42 }

  // 2. A remote call runs on CPU 1 and its routine can send an IPI back.
  let queue = secondaryQueue()
  guard unsafe queue.pointee.post(call(0), routine: 2, argument: 7) == .queued(interruptTarget: true)
  else { return 0x50 }
  guard x64SendKernelIPI(.remoteCall, to: 1) else { return 0x51 }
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
      guard x64SendKernelIPI(.remoteCall, to: 1) else { return 0x62 }
    }
  }
  guard spinUntil(patience, { read(.pending) == 1 }) else { return 0x63 }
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
  guard x64SendKernelIPI(.reschedule, to: 1) else { return 0x71 }
  guard spinUntil(patience, { read(.pending) == 2 }) else { return 0x72 }
  _ = spinUntil(100_000, { false })
  guard read(.reschedulesOnSecondary) == 1, read(.pending) == 2 else { return 0x73 }
  write(.release, 1)
  guard spinUntil(patience, { read(.reschedulesOnSecondary) == 2 }) else { return 0x74 }
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x75 }

  // 5. Stop goes through the mask that holds a reschedule back, to every
  // CPU but the sender, and the stopped CPU takes nothing afterwards.
  write(.command, 1)
  guard spinUntil(patience, { read(.holding) == 1 }) else { return 0x78 }
  guard x64SendKernelIPI(.reschedule, to: 1) else { return 0x79 }
  guard spinUntil(patience, { read(.pending) == 2 }) else { return 0x7a }
  write(.stopRequested, 1)
  guard x64BroadcastStop() else { return 0x7b }
  guard spinUntil(patience, { read(.stopEvidence) != 0 }) else { return 0x7c }
  // Stopped inside the critical section, interrupts off, with the
  // reschedule that was already pending still pending.
  guard read(.stopEvidence) == 1 | 2 | 4 | 2 << 3, read(.reschedulesAtStop) == 2
  else { return 0x7d }
  _ = spinUntil(10_000_000, { false })
  guard read(.stopsOnBoot) == 0, read(.reschedulesOnBoot) == 1,
    read(.reschedulesOnSecondary) == 2, read(.holding) == 1
  else { return 0x7e }

  // 6. Each CPU counted its interrupts in its own block: the boot CPU the
  // one reschedule, CPU 1 its two reschedules, the two remote-call
  // interrupts and the stop. CPU 1 is stopped, so its block is read at rest.
  // Invariant: both blocks were initialized by their CPUs above; CPU 1 no
  // longer runs and this CPU masks interrupts around the reads.
  let perCPU = probePerCPU()
  let layout = perCPU.section.layout
  let token = x64MaskInterrupts()
  defer { x64RestoreInterrupts(token) }
  guard let ownTaken = unsafe x64PerCPUVariable(perCPU.interruptsTaken, in: perCPU.section),
    let bootTaken = unsafe perCPU.interruptsTaken.slot(
      inBlockBase: cpuBlockAddress(0), section: layout),
    let secondaryTaken = unsafe perCPU.interruptsTaken.slot(
      inBlockBase: cpuBlockAddress(1), section: layout),
    let bootOwner = unsafe perCPU.owner.slot(inBlockBase: cpuBlockAddress(0), section: layout),
    let secondaryOwner = unsafe perCPU.owner.slot(inBlockBase: cpuBlockAddress(1), section: layout),
    unsafe ownTaken == bootTaken, unsafe bootTaken != secondaryTaken
  else { return 0x05 }
  guard unsafe bootOwner.pointee == 1, unsafe secondaryOwner.pointee == 2 else { return 0x06 }
  guard unsafe bootTaken.pointee == read(.reschedulesOnBoot) + read(.stopsOnBoot),
    unsafe bootTaken.pointee == 1
  else { return 0x07 }
  guard unsafe secondaryTaken.pointee == read(.reschedulesOnSecondary) + 2 + 1 else { return 0x08 }
  return 0
}
