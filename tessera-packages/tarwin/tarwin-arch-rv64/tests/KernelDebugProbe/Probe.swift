// A small kernel that proves rv64 kernel-debug trap classification and
// debugger frame mutation on QEMU (Tarwin §28.5).
//
// The boot thread installs the production trap vector and executes the two
// architectural environment-break encodings. The production exception-entry
// object builds each frame; this composition dispatcher classifies it with
// `rv64KernelDebugTrap`, resumes after the break through
// `setDebuggerProgramCounter`, and writes a recognizable return value
// through `setDebuggerRegister`. The evidence is therefore the real entry
// path plus the architecture package's debugger model, not a private copy of
// either one.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchRv64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
@_extern(c, "probe_unexpected") func reportUnexpected(_ cause: UInt64, _ pc: UInt64)
@_extern(c, "probe_trap_entry_address") func trapEntryAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_exception_shadow_top") func exceptionShadowTop() -> UInt64
@_extern(c, "probe_stack_top") func stackTop() -> UInt64
@_extern(c, "probe_standard_break_address") func standardBreakAddress() -> UInt64
@_extern(c, "probe_compressed_break_address") func compressedBreakAddress() -> UInt64
@_extern(c, "probe_standard_break") func standardBreak() -> UInt64
@_extern(c, "probe_compressed_break") func compressedBreak() -> UInt64

let standardMagic: UInt64 = 0xdeb0_0000_0000_0004
let compressedMagic: UInt64 = 0xdeb0_0000_0000_0002

nonisolated(unsafe) var standardHits: UInt64 = 0
nonisolated(unsafe) var compressedHits: UInt64 = 0

func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

// Instruction bytes are loaded one at a time: a compressed break is only
// two-byte aligned, so forming one four-byte load at sepc could itself fault
// on an implementation that does not support misaligned word accesses.
// Invariant: `pc` is a kernel-text address the trap evidence just executed;
// the dispatcher reads four bytes only to decode the first instruction.
func instructionWord(at pc: UInt64) -> UInt32 {
  let bytes = unsafe UnsafePointer<UInt8>(bitPattern: UInt(pc))!
  return UInt32(unsafe bytes[0])
    | UInt32(unsafe bytes[1]) << 8
    | UInt32(unsafe bytes[2]) << 16
    | UInt32(unsafe bytes[3]) << 24
}

/// The composition's exception dispatcher. It runs on the per-CPU exception
/// stack in the frame the production entry object built.
@_cdecl("tarwin_rv64_exception_dispatch")
func dispatch(_ frameAddress: UInt64) {
  guard var frame = unsafe Rv64TrapFrame(base: frameAddress) else { fail(0x30) }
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
      standardHits &+= 1
    } else {
      guard pc == compressedBreakAddress(),
        frame.setDebuggerRegister(10, compressedMagic, sv57: false)
      else { fail(0x34) }
      compressedHits &+= 1
    }
  case .trigger:
    // This probe never programs a machine-mode trigger, so trigger evidence
    // here means the architectural instruction did not decode as itself.
    fail(0x35)
  }
}

/// No trap of this image asks for thread work.
@_cdecl("tarwin_rv64_thread_work")
func threadWork(_ frame: UInt64) {
  fail(0x38)
}

@_cdecl("probe_main")
func main() -> UInt64 {
  let perCPU = perCPUAddress()
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeRv64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(), kernelSSP: exceptionShadowTop() - 8),
    unsafe installRv64PerCPUBase(perCPU)
  else { return 0x01 }
  guard unsafe installRv64TrapVector(address: trapEntryAddress()),
    unsafe rv64PublishThreadStackTop(stackTop())
  else { return 0x02 }

  guard standardBreak() == standardMagic else { return 0x10 }
  guard compressedBreak() == compressedMagic else { return 0x11 }
  guard standardHits == 1, compressedHits == 1,
    load(perCPU, Rv64PerCPULayout.exceptionNesting) == 0,
    load(perCPU, Rv64PerCPULayout.threadWork) == 0
  else { return 0x12 }
  return 0
}
