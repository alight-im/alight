// A small two-hart kernel that proves rv64 kernel-debug execution on every
// hart of the machine (Tarwin sections 5.1 and 28.5), on QEMU.
//
// Hart 1 starts through SBI HSM into the package's own
// `tarwin_rv64_secondary_entry`, installs its own control block, trap
// vector and stacks, and then both harts execute the two architectural
// environment-break encodings through the production trap-entry object.
// Every trap is classified by the package's `rv64KernelDebugTrap` on the
// hart that took it, resumed after its exact instruction length and given
// a recognizable return value through the debugger register-write path.
// rv64 has no supervisor-accessible per-hart debug registers — machine
// mode owns the trigger CSRs — so the architecture port's replication
// evidence is that the same session of planted breaks stops each hart
// through its own exception machinery and attributes there.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high
// and low four bits of the number. Numbers from 0x80 are hart 1's.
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
@_extern(c, "probe_boot_block_address") func bootBlockAddress() -> UInt64
@_extern(c, "probe_secondary_start_address") func secondaryStartAddress() -> UInt64
@_extern(c, "probe_secondary_entry_address") func secondaryEntryAddress() -> UInt64
@_extern(c, "probe_physical") func physical(_ address: UInt64) -> UInt64
@_extern(c, "probe_standard_break_address") func standardBreakAddress() -> UInt64
@_extern(c, "probe_compressed_break_address") func compressedBreakAddress() -> UInt64
@_extern(c, "probe_standard_break") func standardBreak() -> UInt64
@_extern(c, "probe_compressed_break") func compressedBreak() -> UInt64

let stackBytes: UInt64 = 32768
let patience: UInt64 = 200_000_000
let standardMagic: UInt64 = 0xdeb0_0000_0000_0004
let compressedMagic: UInt64 = 0xdeb0_0000_0000_0002

/// The words both harts share; each is a kcore atomic. The per-hart pairs
/// are indexed by hart: slot `firstOfPair + hart`.
enum Word: UInt64 {
  case online, command, commandResult
  case standardHits0, standardHits1, compressedHits0, compressedHits1
  case standardPC0, standardPC1, compressedPC0, compressedPC1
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
func indexedWord(_ firstOfPair: Word, _ hart: UInt64) -> Word {
  Word(rawValue: firstOfPair.rawValue + hart)!
}
func readIndexed(_ firstOfPair: Word, _ hart: UInt64) -> UInt64 {
  read(indexedWord(firstOfPair, hart))
}
func writeIndexed(_ firstOfPair: Word, _ hart: UInt64, _ value: UInt64) {
  write(indexedWord(firstOfPair, hart), value)
}
func countIndexed(_ firstOfPair: Word, _ hart: UInt64) {
  _ = unsafe word(indexedWord(firstOfPair, hart)).pointee.wrappingAddSeqCst(1)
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

// Instruction bytes are loaded one at a time: a compressed break is only
// two-byte aligned, so forming one four-byte load at sepc could itself
// fault on an implementation that does not support misaligned word accesses.
// Invariant: `pc` is a kernel-text address the trap evidence just executed;
// the dispatcher reads four bytes only to decode the first instruction.
func instructionWord(at pc: UInt64) -> UInt32 {
  let bytes = unsafe UnsafePointer<UInt8>(bitPattern: UInt(pc))!
  return UInt32(unsafe bytes[0])
    | UInt32(unsafe bytes[1]) << 8
    | UInt32(unsafe bytes[2]) << 16
    | UInt32(unsafe bytes[3]) << 24
}

/// The probe's per-CPU section (Tarwin section 8.4): the entry assembly's
/// control words, then one owner variable. The same value on both harts,
/// since the declarations are made in the same order.
struct ProbePerCPU {
  var section: RvPerCPUSection
  let owner: PerCPUVariableOffset<UInt64>
}
func probePerCPU() -> ProbePerCPU {
  guard var section = RvPerCPUSection(), let owner = section.declare(UInt64.self),
    let stride = section.blockStride, stride <= 256
  else { fail(0x04) }
  return ProbePerCPU(section: section, owner: owner)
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

/// What every hart does for itself: trap vector and stack facts. No
/// interrupt source is enabled in this probe; breaks are synchronous.
/// Returns zero, or the step that failed.
func bringUpThisHart(_ hart: UInt64) -> UInt64 {
  guard thisHart() == hart else { return 1 }
  guard unsafe installRv64TrapVector(address: trapEntryAddress()),
    unsafe rv64PublishThreadStackTop(threadStackTop(hart)),
    rv64WriteShadowStackPointer(shadowStackPointer(hart))
  else { return 2 }
  return 0
}

/// The composition's exception dispatcher, on either hart. It runs on the
/// trapping hart's exception stack in the frame the production entry object
/// built there.
@_cdecl("tarwin_rv64_exception_dispatch")
func dispatch(_ frameAddress: UInt64) {
  guard var frame = unsafe Rv64TrapFrame(base: frameAddress) else { fail(0x30) }
  let hart = thisHart()
  guard hart < 2 else { fail(0x36) }
  let cause = frame.cause
  let pc = frame.loadWord(Rv64TrapLayout.sepc)
  guard cause == .breakpoint else {
    reportUnexpected(cause.rawValue, pc)
    while true {}
  }
  guard
    let trap = rv64KernelDebugTrap(
      cause: cause,
      fromUser: frame.isUser,
      exceptionPC: pc,
      trapValue: frame.trapValue,
      instruction: instructionWord(at: pc))
  else { fail(0x31) }
  switch trap {
  case .breakInstruction(let instruction):
    let length = UInt64(instruction.instructionBytes)
    guard pc <= UInt64.max - length,
      frame.setDebuggerProgramCounter(pc + length, sv57: false)
    else { fail(0x32) }
    if instruction == .standard {
      guard pc == standardBreakAddress(),
        frame.setDebuggerRegister(10, standardMagic, sv57: false)
      else { fail(0x33) }
      countIndexed(.standardHits0, hart)
      writeIndexed(.standardPC0, hart, pc)
    } else {
      guard pc == compressedBreakAddress(),
        frame.setDebuggerRegister(10, compressedMagic, sv57: false)
      else { fail(0x34) }
      countIndexed(.compressedHits0, hart)
      writeIndexed(.compressedPC0, hart, pc)
    }
  case .trigger:
    // This probe never programs a machine-mode trigger, so trigger
    // evidence here means the architectural instruction did not decode as
    // itself.
    fail(0x35)
  }
}

/// No trap of this image asks for thread work.
@_cdecl("tarwin_rv64_thread_work")
func threadWork(_ frame: UInt64) { fail(0x38) }

/// Hart 1, on its own stack, from `tarwin_rv64_secondary_entry`.
@_cdecl("probe_secondary_main")
func secondaryMain(_ hart: UInt64) {
  guard hart == 1, !rv64InterruptsUnmasked() else { fail(0x80) }
  let step = bringUpThisHart(1)
  guard step == 0 else { fail(0x80 + step) }
  write(.online, 1)
  while true {
    switch read(.command) {
    case 1:
      write(.commandResult, standardBreak())
      write(.command, 0)
    case 2:
      write(.commandResult, compressedBreak())
      write(.command, 0)
    case 3:
      write(.command, 0)
      _ = stopThisRvHart()
      fail(0x88)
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
  guard spinUntil(patience, { rvHartIsStopped(1) }) else { return 0x31 }
  guard
    startStoppedRvHart(
      1, bootHart: 0, physicalEntry: physical(secondaryEntryAddress()),
      opaque: physical(bootBlockAddress()))
  else { return 0x33 }
  guard spinUntil(patience, { read(.online) == 1 }) else { return 0x34 }

  // 1. The remote hart executes both encodings first. Each stops it through
  // its own vector and control block, classifies as its own instruction,
  // resumes after its exact length and returns the dispatcher's value; no
  // hit attributes to the boot hart.
  write(.command, 1)
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x40 }
  guard read(.commandResult) == standardMagic else { return 0x41 }
  write(.command, 2)
  guard spinUntil(patience, { read(.command) == 0 }) else { return 0x42 }
  guard read(.commandResult) == compressedMagic else { return 0x43 }
  guard readIndexed(.standardHits0, 1) == 1, readIndexed(.compressedHits0, 1) == 1,
    readIndexed(.standardHits0, 0) == 0, readIndexed(.compressedHits0, 0) == 0
  else { return 0x44 }
  guard readIndexed(.standardPC0, 1) == standardBreakAddress(),
    readIndexed(.compressedPC0, 1) == compressedBreakAddress()
  else { return 0x45 }

  // 2. The same session on the boot hart, with the same attribution.
  guard standardBreak() == standardMagic, compressedBreak() == compressedMagic
  else { return 0x50 }
  guard readIndexed(.standardHits0, 0) == 1, readIndexed(.compressedHits0, 0) == 1,
    readIndexed(.standardHits0, 1) == 1, readIndexed(.compressedHits0, 1) == 1
  else { return 0x51 }
  guard readIndexed(.standardPC0, 0) == standardBreakAddress(),
    readIndexed(.compressedPC0, 0) == compressedBreakAddress()
  else { return 0x52 }

  // 3. Hart 1 returns to the firmware through the architectural stop.
  write(.command, 3)
  guard spinUntil(patience, { read(.command) == 0 }),
    spinUntil(patience, { rvHartIsStopped(1) })
  else { return 0x60 }
  // No hit arrived anywhere while the hart stopped.
  guard readIndexed(.standardHits0, 0) == 1, readIndexed(.compressedHits0, 0) == 1,
    readIndexed(.standardHits0, 1) == 1, readIndexed(.compressedHits0, 1) == 1
  else { return 0x61 }
  return 0
}
