// A small kernel that proves the rv64 kernel floating-point bracket (Tarwin
// sections 8.1 rule 2 and 12.10 rule 2), on QEMU.
//
// The boot thread stands for a thread whose floating-point and vector
// registers, fcsr and vector control state hold user state. It opens the
// bracket of level 0 on an `Rv64KernelFloatingPointLane`, runs kernel
// floating-point code under a control state of its own while the supervisor
// timer interrupts it, and closes the bracket. Every interrupt's handler
// opens the bracket of level 1 around code of its own that replaces every
// register. Brackets are also nested by call, and levels the lane has no
// frame for are refused. The evidence: kernel code always starts from the
// reset control state; each `leave` puts back, bit for bit, what its
// `enter` found; and at the end the user state is exactly what it was.
//
// This file is compiled for integer registers only, as kernel code is, so
// nothing in it can touch a floating-point or vector register by itself.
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
@_extern(c, "probe_stack_top") func stackTop() -> UInt64
@_extern(c, "probe_shadow_top") func shadowTop() -> UInt64
@_extern(c, "probe_lane_address") func laneAddress() -> UInt64
@_extern(c, "probe_scratch_address") func scratchAddress() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_vector_load")
func vectorLoad(_ seed: UInt64, _ control: UInt64, _ vectorControl: UInt64)
@_extern(c, "probe_vector_check") func vectorCheck(_ seed: UInt64) -> UInt64
@_extern(c, "probe_fcsr") func liveControl() -> UInt64
@_extern(c, "probe_vcsr") func liveVectorControl() -> UInt64
@_extern(c, "probe_vstart") func liveVectorStart() -> UInt64
@_extern(c, "probe_vector_soak")
func vectorSoak(
  _ seed: UInt64, _ control: UInt64, _ vectorControl: UInt64, _ iterations: UInt64
) -> UInt64

let timerCause = RvTrapCause.supervisorTimerInterrupt.rawValue
/// Time-counter counts between interrupts.
let period: UInt64 = 2_000

let stackBytes: UInt64 = 32768
let laneFrames = 4
let reservedFrameBytes = 8192  // FRAME_BYTES of Boot.S

// fcsr: rounding mode and accrued exceptions. vcsr: fixed-point rounding
// mode and saturation. Bits 12 to 14 of a seed are the vector length the
// state carries.
let userSeed: UInt64 = 0x7e7e_0000_0000_1000
let userControl: UInt64 = 0x9f
let userVectorControl: UInt64 = 7
let kernelSeed: UInt64 = 0x1111_0000_0000_2000
let kernelControl: UInt64 = 0x21
let kernelVectorControl: UInt64 = 2
let handlerSeed: UInt64 = 0x2222_0000_0000_3000
let handlerControl: UInt64 = 0x4a
let handlerVectorControl: UInt64 = 5
let innerSeed: UInt64 = 0x3333_0000_0000_4000
let innermostSeed: UInt64 = 0x4444_0000_0000_5000

// Kernel state. One hart runs this image; the handler writes these with
// interrupts masked and the boot thread reads them.
nonisolated(unsafe) var handlerLane: Rv64KernelFloatingPointLane? = nil
nonisolated(unsafe) var frameBytes = 0
nonisolated(unsafe) var ticks: UInt64 = 0
nonisolated(unsafe) var handlerBrackets: UInt64 = 0
nonisolated(unsafe) var handlerLevel = -1

// Invariant: `address` is one of the 8-byte-aligned blocks Boot.S reserves,
// or a trap frame the entry assembly made, and `offset` a word offset
// inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

/// One timer interrupt `period` counts from now. It stays pending until the
/// comparator is written again.
func startTimer() { rv64WriteSupervisorTimeCompare(rv64TimeCounter() &+ period) }
func stopTimer() { rv64WriteSupervisorTimeCompare(.max) }

func runsOnStack(top: UInt64) -> Bool {
  let sp = stackPointer()
  return sp < top && sp >= top - stackBytes
}

/// The live registers copied to scratch frame `index`.
func snapshot(_ index: UInt64, _ vlenb: UInt64) -> UInt64 {
  let address = scratchAddress() + index * UInt64(reservedFrameBytes)
  guard
    unsafe saveRv64KernelFloatingPointState(
      storage: address, count: reservedFrameBytes, vlenb: vlenb)
  else { fail(0x40) }
  return address
}

func sameFrames(_ first: UInt64, _ second: UInt64) -> Bool {
  var offset = 0
  while offset < frameBytes {
    if load(first, offset) != load(second, offset) { return false }
    offset += 8
  }
  return true
}

/// Whether kernel floating-point code would start from the reset state.
func atDefaults() -> Bool {
  liveControl() == 0 && liveVectorControl() == 0 && liveVectorStart() == 0
}

/// The timer's handler, on the per-CPU exception stack. Whatever kernel
/// code it interrupted, and wherever in it, the registers after its own
/// bracket are those before it.
@_cdecl("tarwin_rv64_exception_dispatch")
func dispatch(_ frame: UInt64) {
  guard runsOnStack(top: exceptionStackTop()) else { fail(0x30) }
  let cause = load(frame, Rv64TrapLayout.scause)
  guard cause == timerCause else {
    reportUnexpected(cause, load(frame, Rv64TrapLayout.sepc))
    while true {}
  }
  stopTimer()
  ticks &+= 1
  guard handlerLevel >= 0, let lane = handlerLane else { fail(0x32) }

  let before = snapshot(0, lane.vlenb)
  guard unsafe lane.enter(depth: handlerLevel) else { fail(0x33) }
  guard atDefaults() else { fail(0x34) }
  guard vectorSoak(handlerSeed, handlerControl, handlerVectorControl, 4) == 0 else {
    fail(0x35)
  }
  guard unsafe lane.leave(depth: handlerLevel) else { fail(0x36) }
  guard sameFrames(before, snapshot(1, lane.vlenb)) else { fail(0x37) }
  handlerBrackets &+= 1
  startTimer()
}

/// No interrupt of this image asks for thread work.
@_cdecl("tarwin_rv64_thread_work")
func threadWork(_ frame: UInt64) {
  fail(0x38)
}

/// Whether the live registers are what `vectorLoad` left.
func holds(_ seed: UInt64, _ control: UInt64, _ vectorControl: UInt64) -> Bool {
  vectorCheck(seed) == 0 && liveControl() == control && liveVectorControl() == vectorControl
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
    unsafe rv64PublishThreadStackTop(stackTop()),
    rv64WriteShadowStackPointer(shadowTop() - 8)
  else { return 0x02 }
  stopTimer()
  rv64EnableInterruptSources(Rv64InterruptEnable.timer)

  // The lane, with frames of this hart's vector width.
  let vlenb = rv64VectorLengthBytes()
  guard let stride = Rv64KernelFloatingPointLane.frameBytes(vlenb: vlenb),
    stride <= reservedFrameBytes,
    let lane = Rv64KernelFloatingPointLane(
      storage: laneAddress(), count: laneFrames * reservedFrameBytes, frames: laneFrames,
      vlenb: vlenb)
  else { return 0x09 }
  frameBytes = stride
  handlerLane = lane

  // The state of the thread that entered the kernel.
  vectorLoad(userSeed, userControl, userVectorControl)
  rv64UnmaskInterrupts()

  // Level 0. The bracket leaves the interrupt enable as it found it, and
  // kernel code starts from the reset control state, not the user's.
  guard unsafe lane.enter(depth: 0) else { return 0x10 }
  guard rv64InterruptsUnmasked() else { return 0x11 }
  guard atDefaults() else { return 0x12 }

  // Kernel floating-point code, interrupted by handlers that run code of
  // their own at level 1.
  handlerLevel = 1
  startTimer()
  var rounds: UInt64 = 0
  while handlerBrackets < 16 {
    guard vectorSoak(kernelSeed, kernelControl, kernelVectorControl, 200) == 0 else {
      return 0x13
    }
    rounds &+= 1
    if rounds > 200_000 { return 0x14 }
  }
  let masked = rv64MaskInterrupts()
  stopTimer()
  handlerLevel = -1
  guard ticks == handlerBrackets,
    load(perCPU, Rv64PerCPULayout.exceptionNesting) == 0,
    load(perCPU, Rv64PerCPULayout.threadWork) == 0,
    runsOnStack(top: stackTop())
  else { return 0x15 }
  guard holds(kernelSeed, kernelControl, kernelVectorControl) else { return 0x16 }

  // A caller that has interrupts masked keeps them masked.
  guard unsafe lane.enter(depth: 1) else { return 0x17 }
  guard !rv64InterruptsUnmasked() else { return 0x18 }
  guard atDefaults() else { return 0x19 }
  // Brackets nested by call: each level's state comes back at its end.
  vectorLoad(innerSeed, handlerControl, handlerVectorControl)
  guard unsafe lane.enter(depth: 2) else { return 0x1a }
  guard atDefaults() else { return 0x1b }
  vectorLoad(innermostSeed, userControl, userVectorControl)
  // A level the lane has no frame for is refused and changes nothing.
  guard unsafe !lane.enter(depth: laneFrames), unsafe !lane.leave(depth: laneFrames),
    unsafe !lane.enter(depth: -1), holds(innermostSeed, userControl, userVectorControl)
  else { return 0x1c }
  guard unsafe lane.leave(depth: 2) else { return 0x1d }
  guard holds(innerSeed, handlerControl, handlerVectorControl) else { return 0x1e }
  guard unsafe lane.leave(depth: 1) else { return 0x1f }
  guard holds(kernelSeed, kernelControl, kernelVectorControl) else { return 0x20 }
  guard !rv64InterruptsUnmasked() else { return 0x21 }

  // The end of the outermost bracket: nothing of the kernel's is left, and
  // the thread's state is what entered.
  guard unsafe lane.leave(depth: 0) else { return 0x22 }
  guard holds(userSeed, userControl, userVectorControl) else { return 0x23 }
  rv64RestoreInterrupts(masked)
  return 0
}
