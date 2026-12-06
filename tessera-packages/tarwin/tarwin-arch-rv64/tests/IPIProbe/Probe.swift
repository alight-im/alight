// A small two-hart kernel that proves Tarwin's rv64 kernel IPIs (Tarwin
// section 18.3) and secondary-hart start and stop (section 6.7) on QEMU.
//
// Hart 0 starts hart 1 through SBI HSM into the package's own
// `tarwin_rv64_secondary_entry` with a boot block the package serializes.
// Each hart installs its control block, trap vector and the kernel IPIs in
// its supervisor interrupt file with the package's Swift code. Hart 0 then
// checks:
//
// 1. a reschedule IPI reaches the hart named and no other;
// 2. a kcore remote call (KC-024) runs on the other hart, and its routine
//    can send an IPI back;
// 3. three calls posted while the target holds a kcore interrupt-masking
//    lock over sstatus.SIE ask for one interrupt, which stays pending until
//    the lock is released and then runs all three oldest first;
// 4. a reschedule IPI waits for the end of a section held under the
//    ordinary mask (`Rv64OrdinaryInterruptMask`), and only for that;
//    bring-up also proves dense logical-processor publication and the
//    native-probe current-frame slot through each hart's real tp block;
// 5. a hart waiting in the Zawrs protocol wakes when the wake word is
//    signalled;
// 6. stop goes through that mask while the reschedule it holds back stays
//    pending, reaches only the hart named, and the stopped hart is the
//    firmware's again and takes nothing afterwards.
//
// Each hart's block at tp is an `RvPerCPUSection` block (Tarwin section
// 8.4): the entry assembly's control words, then two variables the probe
// declares through the section. Every trap checks, through the running
// hart's base, that the block is its own and counts the interrupts it
// claims there; hart 0 reads both harts' counts at the end.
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
@_extern(c, "probe_percpu_address") func perCPUAddress(_ hart: UInt64) -> UInt64
@_extern(c, "probe_this_hart") func thisHart() -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop(_ hart: UInt64) -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop(_ hart: UInt64) -> UInt64
@_extern(c, "probe_shadow_stack_pointer") func shadowStackPointer(_ index: UInt64) -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_wake_word_address") func wakeWordAddress() -> UInt64
@_extern(c, "probe_queue_address") func queueAddress() -> UInt64
@_extern(c, "probe_calls_address") func callsAddress() -> UInt64
@_extern(c, "probe_boot_block_address") func bootBlockAddress() -> UInt64
@_extern(c, "probe_native_slots_address") func nativeSlotsAddress() -> UInt64
@_extern(c, "probe_secondary_start_address") func secondaryStartAddress() -> UInt64
@_extern(c, "probe_secondary_entry_address") func secondaryEntryAddress() -> UInt64
@_extern(c, "probe_physical") func physical(_ address: UInt64) -> UInt64
@_extern(c, "probe_device_address") func deviceAddress(_ physical: UInt64) -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64

let externalCause = RvTrapCause.supervisorExternalInterrupt.rawValue
let stackBytes: UInt64 = 32768
let patience: UInt64 = 200_000_000
/// The machine's supervisor interrupt files: one page a hart, from here.
let interruptFilesBase: UInt64 = 0x2800_0000

/// The words both harts share; each is a kcore atomic.
enum Word: UInt64 {
  case online, reschedulesOnBoot, reschedulesOnSecondary, stopsOnBoot
  case command, holding, release, pending
  case callsRun, callOrder, callCPUs
  case stopEvidence, reschedulesAtStop
  case waitReady, waitOutcome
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

// The reservation line both harts use for the Zawrs evidence. Boot.S
// reserves the whole aligned 64-byte block and nothing else uses it.
func wakeWord(zeroing: Bool = false) -> Rv64IdleWakeWord? {
  guard let storage = UnsafeMutableRawPointer(bitPattern: UInt(wakeWordAddress()))
  else { return nil }
  return zeroing
    ? unsafe Rv64IdleWakeWord(storage: storage, bytes: Rv64IdleWakeWord.blockBytes)
    : unsafe Rv64IdleWakeWord(existing: storage, bytes: Rv64IdleWakeWord.blockBytes)
}

// Invariant: Boot.S reserves 64 zeroed 64-byte-aligned bytes at
// `probe_queue`, initialized as hart 1's queue by hart 0 before hart 1
// starts and never moved.
func secondaryQueue() -> UnsafeMutablePointer<KernelRemoteCallQueue> {
  unsafe UnsafeMutablePointer<KernelRemoteCallQueue>(bitPattern: UInt(queueAddress()))!
}

// Invariant: Boot.S reserves 512 zeroed bytes at `probe_calls`, room for
// the four requests hart 0 initializes there; callers pass an index below
// four.
func call(_ index: Int) -> UnsafeMutablePointer<KernelRemoteCall> {
  unsafe UnsafeMutablePointer<KernelRemoteCall>(bitPattern: UInt(callsAddress()))! + index
}

// Invariant: `address` is a trap frame the entry assembly made and `offset`
// a word offset inside it.
func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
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

/// The kernel address of a hart's supervisor interrupt file, from the
/// platform's layout: no guest files, one hart-index bit, one group.
func interruptFile(_ hart: UInt64) -> UInt64 {
  guard
    let file = RvIMSIC.interruptFileAddress(
      base: interruptFilesBase, guestIndexBits: 0, hartIndexBits: 1, groupIndexBits: 0,
      groupIndexShift: 24, hartIndex: UInt32(hart))
  else { fail(0x27) }
  return deviceAddress(file)
}

/// The kernel IPIs this hart's file holds pending, as bits of eip0.
func pendingKernelIPIs() -> UInt64 {
  (rvIMSICReadIndirect(select: RvIMSIC.pendingSelectBase) ?? 0) & RvKernelIPI.registerMask
}

func bit(_ ipi: RvKernelIPI) -> UInt64 { 1 << UInt64(ipi.identity) }

/// The probe's per-CPU section (Tarwin section 8.4): the entry assembly's
/// control words, then two variables the probe declares through the
/// section. The same value on both harts, since the declarations are made
/// in the same order.
struct ProbePerCPU {
  var section: RvPerCPUSection
  /// The hart number plus one, written when the hart's block is made.
  let owner: PerCPUVariableOffset<UInt64>
  /// Interrupts this hart claimed from its interrupt file.
  let interruptsTaken: PerCPUVariableOffset<UInt64>
}
func probePerCPU() -> ProbePerCPU {
  guard var section = RvPerCPUSection(), let owner = section.declare(UInt64.self),
    let interruptsTaken = section.declare(UInt64.self),
    // Boot.S reserves 256 bytes for each hart's block.
    let stride = section.blockStride, stride <= 256
  else { fail(0x04) }
  return ProbePerCPU(section: section, owner: owner, interruptsTaken: interruptsTaken)
}

/// A hart's block, made by hart 0 for both: hart 1 is entered with tp
/// already naming its own.
// Invariant: Boot.S reserves and zeroes room for two blocks at
// `probe_percpu`; hart 0 writes both before hart 1 starts and before either
// installs a trap vector.
func makeControlBlock(_ hart: UInt64) -> Bool {
  let perCPU = probePerCPU()
  let block = perCPUAddress(hart)
  guard
    unsafe perCPU.section.initializeBlock(
      base: block,
      control: RvPerCPUControl(
        exceptionStackTop: exceptionStackTop(hart), kernelSSP: shadowStackPointer(2 + hart),
        speculation: .unidentified, processor: hart)),
    let owner = unsafe perCPU.owner.slot(inBlockBase: block, section: perCPU.section.layout)
  else { return false }
  unsafe owner.pointee = hart + 1
  return true
}

/// What every hart does for itself. Returns zero, or the step that failed.
func bringUpThisHart(_ hart: UInt64) -> UInt64 {
  guard thisHart() == hart else { return 1 }
  guard unsafe installRv64TrapVector(address: trapEntryAddress()),
    unsafe rv64PublishThreadStackTop(threadStackTop(hart)),
    rv64WriteShadowStackPointer(shadowStackPointer(hart))
  else { return 2 }
  guard rvInstallKernelIPIs() else { return 3 }
  guard pendingKernelIPIs() == 0 else { return 4 }

  // Native-probe publication is exact hart-local evidence: the dense number
  // is this hart's logical index, malformed tables change nothing, and the
  // exported helper reads only this hart's precomputed slot through tp.
  guard unsafe rvCurrentLogicalProcessor() == hart else { return 5 }
  let slots = nativeSlotsAddress()
  guard unsafe !rvPublishProbeFrameTable(base: slots + 4, slots: 2),
    unsafe !rvPublishProbeFrameTable(base: slots, slots: 0),
    unsafe rvPublishProbeFrameTable(base: slots, slots: 2)
  else { return 6 }
  let slot = slots + hart * RvNativeProbe.frameSlotBytes
  // Invariant: Boot.S reserves exactly two aligned zeroed pointer slots at
  // `probe_native_slots`; each hart writes only the slot its dense number
  // indexes, as the probe dispatcher does for its helper frame word.
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(slot))!.pointee = slot
  let frame = unsafe rvProbeCurrentFrame()
  guard frame == UnsafeMutableRawPointer(bitPattern: UInt(slot)) else { return 7 }

  rv64EnableInterruptSources(Rv64InterruptEnable.external)
  return 0
}

/// Runs on the receiving hart's exception stack with interrupts off.
@_cdecl("tarwin_rv64_exception_dispatch")
func dispatch(_ frame: UInt64) {
  let hart = thisHart()
  let top = exceptionStackTop(hart)
  let sp = stackPointer()
  guard hart < 2, sp < top, sp >= top - stackBytes else { fail(0x20) }
  let cause = load(frame, Rv64TrapLayout.scause)
  guard cause == externalCause else {
    reportUnexpected(cause, load(frame, Rv64TrapLayout.sepc))
    while true {}
  }
  // Invariant: this runs with interrupts off on the hart whose block tp
  // names, so both pointers are this hart's instances.
  let perCPU = probePerCPU()
  guard let owner = unsafe rvPerCPUVariable(perCPU.owner, in: perCPU.section),
    let taken = unsafe rvPerCPUVariable(perCPU.interruptsTaken, in: perCPU.section),
    unsafe owner.pointee == hart + 1
  else { fail(0x28) }
  var claimed = 0
  while let identity = rvClaimExternalInterrupt() {
    claimed += 1
    unsafe taken.pointee &+= 1
    guard let ipi = RvKernelIPI(acknowledged: identity) else { fail(0x21) }
    switch ipi {
    case .reschedule:
      count(hart == 0 ? .reschedulesOnBoot : .reschedulesOnSecondary)
    case .remoteCall:
      guard hart == 1 else { fail(0x22) }
      // Already claimed: a post during the drain below finds the queue
      // empty and its IPI is a new interrupt.
      _ = unsafe secondaryQueue().pointee.drain { routine, argument in
        write(.callOrder, read(.callOrder) << 4 | argument)
        write(.callCPUs, read(.callCPUs) << 4 | (thisHart() + 1))
        if routine == 2 {
          guard rvSendKernelIPI(.reschedule, mappedFileAddress: interruptFile(0))
          else { fail(0x23) }
        }
        count(.callsRun)
      }
    case .stop:
      guard hart == 1 else {
        count(.stopsOnBoot)
        continue
      }
      // What the stop interrupted: the section held under the ordinary
      // mask, which leaves sstatus.SIE set, with the reschedule it holds
      // back still pending.
      let interruptible = load(frame, Rv64TrapLayout.sstatus) & Rv64SStatus.spie != 0
      let threshold = rvIMSICReadIndirect(select: RvIMSIC.thresholdSelect) ?? 0
      write(.reschedulesAtStop, read(.reschedulesOnSecondary))
      write(
        .stopEvidence,
        1 | read(.holding) << 1 | (interruptible ? 4 : 0)
          | (threshold == RvKernelIPI.ordinaryMaskThreshold ? 8 : 0) | pendingKernelIPIs() << 4)
      _ = stopThisRvHart()
      fail(0x25)
    }
  }
  // An external interrupt is taken only when the file has one to claim.
  guard claimed != 0 else { fail(0x24) }
}

/// No probe step requests thread work.
@_cdecl("tarwin_rv64_thread_work")
func threadWork(_ frame: UInt64) { fail(0x26) }

/// Hold `lock` until hart 0 says to release it, publishing what this hart's
/// file holds pending meanwhile: hart 0 cannot read another hart's file.
func hold<Mask: KernelInterruptMask>(_ lock: borrowing InterruptMaskingSpinLock<Mask>) {
  let token = lock.lock(pause: { rv64SpinPause() })
  write(.pending, 0)
  write(.holding, 1)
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

/// Wait, with interrupts masked, until hart 0 advances the wake word. WRS
/// may complete early for any implementation reason, so the correct caller
/// loop reloads the generation and re-enters until the architectural memory
/// evidence is present. A timeout in QEMU, not a local bounded spin, is the
/// refusal evidence for a wait whose store never reaches it.
func waitForStoreWake() {
  let token = rv64MaskInterrupts()
  write(.holding, 1)
  guard let word = wakeWord() else { fail(0x94) }
  let expected = word.load()
  write(.waitReady, 1)
  while true {
    switch word.wait(expected: expected) {
    case .refused:
      fail(0x95)
    case .signalled:
      write(.waitOutcome, 1)
      write(.holding, 0)
      rv64RestoreInterrupts(token)
      write(.command, 0)
      return
    case .woke:
      let generation = word.load()
      if generation != expected {
        write(.waitOutcome, 1)
        write(.holding, 0)
        rv64RestoreInterrupts(token)
        write(.command, 0)
        return
      }
    }
  }
}

/// Hart 1, on its own stack, from `tarwin_rv64_secondary_entry`.
@_cdecl("probe_secondary_main")
func secondaryMain(_ hart: UInt64) {
  guard hart == 1, !rv64InterruptsUnmasked(), stackPointer() <= threadStackTop(1),
    stackPointer() > threadStackTop(1) - stackBytes
  else { fail(0x80) }
  let step = bringUpThisHart(1)
  guard step == 0 else { fail(0x80 + step) }
  rv64UnmaskInterrupts()
  let short = InterruptMaskingSpinLock(mask: Rv64InterruptEnableMask())
  let long = InterruptMaskingSpinLock(mask: Rv64OrdinaryInterruptMask())
  write(.online, 1)
  while true {
    switch read(.command) {
    case 1:
      hold(short)
    case 2:
      hold(long)
      // The ordinary mask leaves sstatus.SIE as it found it.
      guard rv64InterruptsUnmasked() else { fail(0x89) }
    case 3:
      waitForStoreWake()
    default:
      break
    }
    rv64SpinPause()
  }
}

@_cdecl("probe_main")
func main() -> UInt64 {
  guard makeControlBlock(0), makeControlBlock(1),
    unsafe installRv64PerCPUBase(perCPUAddress(0))
  else { return 0x10 }
  let step = bringUpThisHart(0)
  guard step == 0 else { return 0x10 + step }
  rv64UnmaskInterrupts()

  // Hart 1's queue and the requests exist before it can be interrupted.
  // Invariant: the storage is reserved, zeroed and so far unused (see
  // `secondaryQueue` and `call`).
  unsafe secondaryQueue().initialize(to: KernelRemoteCallQueue())
  for index in 0..<4 { unsafe call(index).initialize(to: KernelRemoteCall()) }

  // Start hart 1 where the kernel starts a secondary: the physical address
  // of the entry, with the boot block's physical address as its argument.
  // Invariant: Boot.S reserves 64 zeroed 64-byte-aligned bytes at
  // `probe_boot_block`, written here before hart 1 can read them.
  let block = unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(bootBlockAddress())),
    count: RvSecondaryBootBlock.bytes)
  guard
    unsafe RvSecondaryBootBlock.encode(
      into: block, satpValue: rv64Satp(), stackTop: threadStackTop(1),
      perCPUBase: perCPUAddress(1), entry: secondaryStartAddress(), expectedVLENB: 0,
      sv57: false)
  else { return 0x30 }
  // Firmware reports the hart stopped once it has parked it.
  guard spinUntil(patience, { rvHartIsStopped(1) }) else { return 0x31 }
  guard !rvHartIsStopped(0), rvHartStatus(2) == nil else { return 0x32 }
  // Initialize the idle wake word once before either hart can wait on it.
  // Hart 1 adopts the layout proof without rezeroing it.
  guard let word = wakeWord(zeroing: true) else { return 0x37 }
  guard
    startStoppedRvHart(
      1, bootHart: 0, physicalEntry: physical(secondaryEntryAddress()),
      opaque: physical(bootBlockAddress()))
  else { return 0x33 }
  guard spinUntil(patience, { read(.online) == 1 }) else { return 0x34 }
  guard rvHartStatus(1) == RvHartState.started.rawValue else { return 0x35 }
  // A started hart is not started again.
  guard
    !startStoppedRvHart(
      1, bootHart: 0, physicalEntry: physical(secondaryEntryAddress()),
      opaque: physical(bootBlockAddress()))
  else { return 0x36 }

  // 1. Reschedule reaches the hart named and no other.
  guard rvSendKernelIPI(.reschedule, mappedFileAddress: interruptFile(1)) else { return 0x40 }
  guard spinUntil(patience, { read(.reschedulesOnSecondary) == 1 }) else { return 0x41 }
  guard read(.reschedulesOnBoot) == 0 else { return 0x42 }

  // 2. A remote call runs on hart 1 and its routine can send an IPI back.
  let queue = secondaryQueue()
  guard unsafe queue.pointee.post(call(0), routine: 2, argument: 7) == .queued(interruptTarget: true)
  else { return 0x50 }
  guard rvSendKernelIPI(.remoteCall, mappedFileAddress: interruptFile(1)) else { return 0x51 }
  guard spinUntil(patience, { unsafe call(0).pointee.isIdle() }) else { return 0x52 }
  guard read(.callsRun) == 1, read(.callOrder) == 7, read(.callCPUs) == 2 else { return 0x53 }
  guard spinUntil(patience, { read(.reschedulesOnBoot) == 1 }) else { return 0x54 }
  guard read(.reschedulesOnSecondary) == 1 else { return 0x55 }

  // 3. Three calls posted back to back: hart 1 cannot take the interrupt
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
      guard rvSendKernelIPI(.remoteCall, mappedFileAddress: interruptFile(1)) else { return 0x62 }
    }
  }
  guard spinUntil(patience, { read(.pending) == bit(.remoteCall) }) else { return 0x63 }
  guard read(.callsRun) == 1, unsafe !call(1).pointee.isIdle() else { return 0x64 }
  write(.release, 1)
  guard spinUntil(patience, { unsafe call(3).pointee.isIdle() }) else { return 0x65 }
  guard read(.callsRun) == 4, read(.callOrder) == 0x123, read(.callCPUs) == 0x222,
    unsafe call(1).pointee.isIdle(), unsafe call(2).pointee.isIdle(),
    unsafe queue.pointee.isEmpty()
  else { return 0x66 }
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x67 }

  // 4. A reschedule IPI waits for the end of a section held under the
  // ordinary mask, and only for that.
  write(.command, 2)
  guard spinUntil(patience, { read(.holding) == 1 }) else { return 0x70 }
  guard rvSendKernelIPI(.reschedule, mappedFileAddress: interruptFile(1)) else { return 0x71 }
  guard spinUntil(patience, { read(.pending) == bit(.reschedule) }) else { return 0x72 }
  _ = spinUntil(100_000, { false })
  guard read(.reschedulesOnSecondary) == 1, read(.pending) == bit(.reschedule) else { return 0x73 }
  write(.release, 1)
  guard spinUntil(patience, { read(.reschedulesOnSecondary) == 2 }) else { return 0x74 }
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x75 }

  // 5. A store to a wake word reaches a hart waiting on its reservation.
  // The waiter re-enters after implementation-defined early completions, so
  // completion is evidence that the signalling store became visible through
  // the exact Zawrs protocol rather than a claim that the architecture can
  // never wake spuriously.
  let initialGeneration = word.load()
  write(.waitReady, 0)
  write(.waitOutcome, 0)
  write(.command, 3)
  guard spinUntil(patience, { read(.waitReady) == 1 }) else { return 0x97 }
  _ = spinUntil(100_000, { false })
  guard read(.waitOutcome) == 0 else { return 0x98 }
  let newGeneration = word.signal()
  guard newGeneration == initialGeneration &+ 1 else { return 0x99 }
  guard spinUntil(patience, { read(.waitOutcome) == 1 }) else { return 0x9a }
  guard word.load() == newGeneration else { return 0x9b }
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x9c }

  // 6. Stop goes through the mask that holds a reschedule back, to the hart
  // named, and the stopped hart takes nothing afterwards.
  write(.command, 2)
  guard spinUntil(patience, { read(.holding) == 1 }) else { return 0x78 }
  guard rvSendKernelIPI(.reschedule, mappedFileAddress: interruptFile(1)) else { return 0x79 }
  guard spinUntil(patience, { read(.pending) == bit(.reschedule) }) else { return 0x7a }
  guard rvSendKernelIPI(.stop, mappedFileAddress: interruptFile(1)) else { return 0x7b }
  guard spinUntil(patience, { read(.stopEvidence) != 0 }) else { return 0x7c }
  // Stopped inside the section, sstatus.SIE set, the threshold at the
  // ordinary mask, with the reschedule that was pending still pending.
  guard read(.stopEvidence) == 1 | 2 | 4 | 8 | bit(.reschedule) << 4,
    read(.reschedulesAtStop) == 2
  else { return 0x7d }
  // The hart is the firmware's again.
  guard spinUntil(patience, { rvHartIsStopped(1) }) else { return 0x7e }
  guard rvSendKernelIPI(.reschedule, mappedFileAddress: interruptFile(1)) else { return 0x7f }
  _ = spinUntil(10_000_000, { false })
  guard read(.stopsOnBoot) == 0, read(.reschedulesOnBoot) == 1,
    read(.reschedulesOnSecondary) == 2, read(.holding) == 1, rvHartIsStopped(1)
  else { return 0x90 }

  // 7. Each hart counted the interrupts it claimed in its own block: the
  // boot hart the one reschedule, hart 1 its two reschedules, the two
  // remote-call interrupts and the stop. Hart 1 is stopped, so its block is
  // read at rest.
  // Invariant: both blocks were made above; hart 1 no longer runs and this
  // hart masks interrupts around the reads.
  let perCPU = probePerCPU()
  let layout = perCPU.section.layout
  let token = rv64MaskInterrupts()
  defer { rv64RestoreInterrupts(token) }
  guard let ownTaken = unsafe rvPerCPUVariable(perCPU.interruptsTaken, in: perCPU.section),
    let bootTaken = unsafe perCPU.interruptsTaken.slot(
      inBlockBase: perCPUAddress(0), section: layout),
    let secondaryTaken = unsafe perCPU.interruptsTaken.slot(
      inBlockBase: perCPUAddress(1), section: layout),
    unsafe ownTaken == bootTaken, unsafe bootTaken != secondaryTaken
  else { return 0x91 }
  guard unsafe bootTaken.pointee == read(.reschedulesOnBoot) + read(.stopsOnBoot),
    unsafe bootTaken.pointee == 1
  else { return 0x92 }
  guard unsafe secondaryTaken.pointee == read(.reschedulesOnSecondary) + 2 + 1 else { return 0x93 }
  return 0
}
