// A small kernel that proves the x64 kernel floating-point bracket (Tarwin
// sections 8.1 rule 2 and 12.10 rule 2), on QEMU.
//
// The boot thread stands for a thread whose vector registers, x87 stack,
// MXCSR and x87 control word hold user state. It opens the bracket of level
// 0 on an `X64KernelFloatingPointLane`, runs kernel vector code under a
// control state of its own while the local APIC timer interrupts it, and
// closes the bracket. Every interrupt's handler opens the bracket of level
// 1 around vector code of its own. Brackets are also nested by call, and
// levels the lane has no frame for are refused. The evidence: kernel code
// always starts from the reset control state; each `leave` puts back, bit
// for bit, what its `enter` found; and at the end the user state is exactly
// what it was.
//
// The lane's frames are made from the XCR0 the image runs under: Boot.S
// enables the AVX-512 components on a machine that has them, and the vector
// code then uses all of ZMM0 to ZMM31 and the mask registers.
//
// This file is compiled for general-purpose registers only, as kernel code
// is, so nothing in it can touch a vector register by itself.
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
@_extern(c, "probe_stack_top") func stackTop() -> UInt64
@_extern(c, "probe_gdt_address") func gdtAddress() -> UInt64
@_extern(c, "probe_tss_address") func tssAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_pointer_address") func pointerAddress() -> UInt64
@_extern(c, "probe_lane_address") func laneAddress() -> UInt64
@_extern(c, "probe_scratch_address") func scratchAddress() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_wide_vectors") func wideVectors() -> UInt64
@_extern(c, "probe_vector_load")
func vectorLoad(_ seed: UInt64, _ control: UInt64, _ x87Control: UInt64)
@_extern(c, "probe_vector_check") func vectorCheck(_ seed: UInt64) -> UInt64
@_extern(c, "probe_mxcsr") func liveControl() -> UInt64
@_extern(c, "probe_x87_control") func liveX87Control() -> UInt64
@_extern(c, "probe_x87_status") func liveX87Status() -> UInt64
@_extern(c, "probe_vector_soak")
func vectorSoak(
  _ seed: UInt64, _ control: UInt64, _ x87Control: UInt64, _ iterations: UInt64
) -> UInt64
// The port's mask-exact save, used here only to photograph the live state.
@_extern(c, "tarwin_x64_xsave_mask") func photograph(_ storage: UInt64, _ mask: UInt64)

let timerVector: UInt8 = 0x40
let spuriousVector: UInt8 = 0xff
/// Timer counts between interrupts, at the timer's undivided rate.
let period: UInt64 = 50_000

let stackBytes: UInt64 = 32768
let laneFrames = 4
let reservedFrameBytes = 4096  // FRAME_BYTES of Boot.S

// The control state kernel floating-point code starts from: MXCSR with
// every exception masked and nothing else, the x87 control word FNINIT
// leaves, and an empty x87 stack without flags.
let resetControl: UInt64 = 0x1f80
let resetX87Control: UInt64 = 0x037f

// MXCSR: exception flags, denormals-are-zero, the masks, rounding mode and
// flush-to-zero. x87 control word: the masks, precision and rounding.
let userSeed: UInt64 = 0x7e7e_0000_0000_1000
let userControl: UInt64 = 0xffff
let userX87Control: UInt64 = 0x0c7f
let kernelSeed: UInt64 = 0x1111_0000_0000_2000
let kernelControl: UInt64 = 0x3f81
let kernelX87Control: UInt64 = 0x077f
let handlerSeed: UInt64 = 0x2222_0000_0000_3000
let handlerControl: UInt64 = 0x5fca
let handlerX87Control: UInt64 = 0x0b7f
let innerSeed: UInt64 = 0x3333_0000_0000_4000
let innermostSeed: UInt64 = 0x4444_0000_0000_5000

// Kernel state. One CPU runs this image; the handler writes these with
// interrupts masked and the boot thread reads them.
nonisolated(unsafe) var handlerLane: X64KernelFloatingPointLane? = nil
nonisolated(unsafe) var ticks: UInt64 = 0
nonisolated(unsafe) var handlerBrackets: UInt64 = 0
nonisolated(unsafe) var handlerLevel = -1

// Invariant: `address` is one of the 8-byte-aligned blocks Boot.S reserves
// and `offset` a word offset inside it.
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

func runsOnStack(top: UInt64) -> Bool {
  let sp = stackPointer()
  return sp < top && sp >= top - stackBytes
}

/// The live registers of the lane's components copied to scratch frame
/// `index`, which holds nothing else.
func snapshot(_ index: UInt64, _ state: X64KernelFloatingPointState) -> UInt64 {
  let address = scratchAddress() + index * UInt64(reservedFrameBytes)
  var offset = 0
  while offset < reservedFrameBytes {
    store(address, offset, 0)
    offset += 8
  }
  photograph(address, state.mask)
  return address
}

func sameFrames(_ first: UInt64, _ second: UInt64) -> Bool {
  var offset = 0
  while offset < reservedFrameBytes {
    if load(first, offset) != load(second, offset) { return false }
    offset += 8
  }
  return true
}

/// Whether kernel floating-point code would start from the reset state.
func atDefaults() -> Bool {
  liveControl() == resetControl && liveX87Control() == resetX87Control && liveX87Status() == 0
}

/// The timer's handler, on the per-CPU exception stack. Whatever kernel
/// code it interrupted, and wherever in it, the vector registers after its
/// own bracket are those before it.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  guard runsOnStack(top: exceptionStackTop()) else { fail(0x30) }
  guard vector == UInt64(timerVector) else {
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
  ticks &+= 1
  x64EndOfInterrupt()
  guard handlerLevel >= 0, let lane = handlerLane else { fail(0x32) }

  let before = snapshot(0, lane.state)
  guard unsafe lane.enter(depth: handlerLevel) else { fail(0x33) }
  guard atDefaults() else { fail(0x34) }
  guard vectorSoak(handlerSeed, handlerControl, handlerX87Control, 4) == 0 else { fail(0x35) }
  guard unsafe lane.leave(depth: handlerLevel) else { fail(0x36) }
  guard sameFrames(before, snapshot(1, lane.state)) else { fail(0x37) }
  handlerBrackets &+= 1
  startTimer()
}

/// No interrupt of this image asks for thread work.
@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) {
  fail(0x38)
}

/// Whether the live registers are what `vectorLoad` left.
func holds(_ seed: UInt64, _ control: UInt64, _ x87Control: UInt64) -> Bool {
  vectorCheck(seed) == 0 && liveControl() == control && liveX87Control() == x87Control
}

/// The frame a bracket needs under the XCR0 this image runs under, from the
/// processor's own description of its AVX-512 components.
func machineState() -> X64KernelFloatingPointState? {
  let xcr0 = x64ReadXCR0()
  guard x64XCR0AVX512Enabled(xcr0) else {
    return X64KernelFloatingPointState(xcr0: xcr0, avx512: nil)
  }
  var sizes: (UInt64, UInt64, UInt64) = (0, 0, 0)
  var offsets: (UInt64, UInt64, UInt64) = (0, 0, 0)
  let scratch = scratchAddress()
  let words = unsafe UnsafeMutableBufferPointer<UInt32>(
    start: UnsafeMutablePointer<UInt32>(bitPattern: UInt(scratch)), count: 4)
  // Leaf 0xD subleaves 5, 6 and 7: the mask registers, the upper halves of
  // ZMM0 to ZMM15, and ZMM16 to ZMM31.
  guard unsafe x64ReadCPUID(leaf: 0xd, subleaf: 5, into: words) else { return nil }
  sizes.0 = unsafe UInt64(words[0])
  offsets.0 = unsafe UInt64(words[1])
  guard unsafe x64ReadCPUID(leaf: 0xd, subleaf: 6, into: words) else { return nil }
  sizes.1 = unsafe UInt64(words[0])
  offsets.1 = unsafe UInt64(words[1])
  guard unsafe x64ReadCPUID(leaf: 0xd, subleaf: 7, into: words) else { return nil }
  sizes.2 = unsafe UInt64(words[0])
  offsets.2 = unsafe UInt64(words[1])
  guard
    let layout = X64AVX512StorageLayout(
      opmaskSize: sizes.0, opmaskOffset: offsets.0, zmmHi256Size: sizes.1,
      zmmHi256Offset: offsets.1, hi16ZMMSize: sizes.2, hi16ZMMOffset: offsets.2)
  else { return nil }
  return X64KernelFloatingPointState(xcr0: xcr0, avx512: layout)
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
    x64ConfigureSyscall(entry: syscallEntryAddress()),
    unsafe x64PublishThreadStack(
      top: stackTop(), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 0x05 }

  // The local APIC in x2APIC mode and its timer, one shot per `period`.
  guard x64EnableX2APIC() else { return 0x06 }
  guard let timer = x64LVTimerEntry(vector: timerVector, mode: .oneShot, masked: false),
    x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false)
  else { return 0x07 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  x64WriteMSR(X64X2APICMSR.timerDivide, 0xb)  // divide by one
  x64WriteMSR(X64X2APICMSR.lvtTimer, timer)

  // The lane, with the frame this machine's enabled vector state needs.
  guard let state = machineState(),
    x64XCR0AVX512Enabled(x64ReadXCR0()) == (wideVectors() != 0),
    state.frameBytes <= reservedFrameBytes,
    let lane = X64KernelFloatingPointLane(
      storage: laneAddress(), count: laneFrames * reservedFrameBytes, frames: laneFrames,
      state: state)
  else { return 0x09 }
  handlerLane = lane
  // The frames are not handed over clean: a bracket must not depend on
  // what its memory held before.
  var dirty = 0
  while dirty < laneFrames * reservedFrameBytes {
    store(laneAddress(), dirty, 0xa5a5_a5a5_a5a5_a5a5)
    dirty += 8
  }

  // The state of the thread that entered the kernel.
  vectorLoad(userSeed, userControl, userX87Control)
  x64UnmaskInterrupts()

  // Level 0. The bracket leaves the interrupt flag as it found it, and
  // kernel code starts from the reset control state, not the user's.
  guard unsafe lane.enter(depth: 0) else { return 0x10 }
  guard x64InterruptsUnmasked() else { return 0x11 }
  guard atDefaults() else { return 0x12 }

  // Kernel vector code, interrupted by handlers that run vector code of
  // their own at level 1.
  handlerLevel = 1
  startTimer()
  var rounds: UInt64 = 0
  while handlerBrackets < 16 {
    guard vectorSoak(kernelSeed, kernelControl, kernelX87Control, 2_000) == 0 else {
      return 0x13
    }
    rounds &+= 1
    if rounds > 200_000 { return 0x14 }
  }
  let masked = x64MaskInterrupts()
  stopTimer()
  handlerLevel = -1
  guard ticks == handlerBrackets,
    load(perCPU, X64PerCPULayout.exceptionNesting) == 0,
    load(perCPU, X64PerCPULayout.threadWork) == 0,
    runsOnStack(top: stackTop())
  else { return 0x15 }
  guard holds(kernelSeed, kernelControl, kernelX87Control) else { return 0x16 }

  // A caller that has interrupts masked keeps them masked.
  guard unsafe lane.enter(depth: 1) else { return 0x17 }
  guard !x64InterruptsUnmasked() else { return 0x18 }
  guard atDefaults() else { return 0x19 }
  // Brackets nested by call: each level's state comes back at its end.
  vectorLoad(innerSeed, handlerControl, handlerX87Control)
  guard unsafe lane.enter(depth: 2) else { return 0x1a }
  guard atDefaults() else { return 0x1b }
  vectorLoad(innermostSeed, userControl, userX87Control)
  // A level the lane has no frame for is refused and changes nothing.
  guard unsafe !lane.enter(depth: laneFrames), unsafe !lane.leave(depth: laneFrames),
    unsafe !lane.enter(depth: -1), holds(innermostSeed, userControl, userX87Control)
  else { return 0x1c }
  guard unsafe lane.leave(depth: 2) else { return 0x1d }
  guard holds(innerSeed, handlerControl, handlerX87Control) else { return 0x1e }
  guard unsafe lane.leave(depth: 1) else { return 0x1f }
  guard holds(kernelSeed, kernelControl, kernelX87Control) else { return 0x20 }
  guard !x64InterruptsUnmasked() else { return 0x21 }

  // The end of the outermost bracket: nothing of the kernel's is left, and
  // the thread's state is what entered.
  guard unsafe lane.leave(depth: 0) else { return 0x22 }
  guard holds(userSeed, userControl, userX87Control) else { return 0x23 }
  guard masked & x64InterruptFlag != 0 else { return 0x24 }
  return 0
}
