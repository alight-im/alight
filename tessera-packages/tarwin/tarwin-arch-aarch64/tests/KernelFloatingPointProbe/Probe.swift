// A small kernel that proves the aarch64 kernel floating-point bracket
// (Tarwin sections 8.1 rule 2 and 12.10 rule 2), on QEMU.
//
// The boot thread stands for a thread whose vector registers, FPCR and FPSR
// hold user state. It opens the bracket of level 0 on an
// `ArmKernelFloatingPointLane`, runs kernel vector code under a control
// state of its own while the EL2 physical timer interrupts it, and closes
// the bracket. Every interrupt's handler opens the bracket of level 1 around
// vector code of its own. Brackets are also nested by call, and levels the
// lane has no frame for are refused. The evidence: kernel code always starts
// from the reset control state; each `leave` puts back, bit for bit, what
// its `enter` found; and at the end the user state is exactly what it was.
//
// This file is compiled for general-purpose registers only, as kernel code
// is, so nothing in it can touch a vector register by itself.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchAarch64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_vectors_address") func vectorsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_stack_top") func stackTop() -> UInt64
@_extern(c, "probe_lane_address") func laneAddress() -> UInt64
@_extern(c, "probe_scratch_address") func scratchAddress() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_vector_load")
func vectorLoad(_ seed: UInt64, _ control: UInt64, _ status: UInt64)
@_extern(c, "probe_vector_check") func vectorCheck(_ seed: UInt64) -> UInt64
@_extern(c, "probe_fpcr") func liveControl() -> UInt64
@_extern(c, "probe_fpsr") func liveStatus() -> UInt64
@_extern(c, "probe_vector_soak")
func vectorSoak(_ seed: UInt64, _ control: UInt64, _ status: UInt64, _ iterations: UInt64) -> UInt64

// QEMU's virt machine: the distributor, CPU 0's redistributor and the
// EL2 physical timer's private interrupt.
let distributorBase: UInt64 = 0x0800_0000
let redistributorBase: UInt64 = 0x080a_0000
let timerInterrupt: UInt32 = 26

let stackBytes: UInt64 = 32768
let laneFrames = 4
let frameBytes = UInt64(ArmKernelFloatingPointLayout.size)

// FPCR: round toward zero; flush to zero; default NaN with round toward
// minus infinity. FPSR: cumulative exception flags.
let userSeed: UInt64 = 0x7e7e_0000_0000_1000
let userControl: UInt64 = 3 << 22
let userStatus: UInt64 = 0x1f
let kernelSeed: UInt64 = 0x1111_0000_0000_2000
let kernelControl: UInt64 = 1 << 24
let kernelStatus: UInt64 = 0x01
let handlerSeed: UInt64 = 0x2222_0000_0000_3000
let handlerControl: UInt64 = (1 << 25) | (2 << 22)
let handlerStatus: UInt64 = 0x0a
let innerSeed: UInt64 = 0x3333_0000_0000_4000
let innermostSeed: UInt64 = 0x4444_0000_0000_5000

// Kernel state. One CPU runs this image; the handler writes these with
// interrupts masked and the boot thread reads them.
nonisolated(unsafe) var handlerLane: ArmKernelFloatingPointLane? = nil
nonisolated(unsafe) var period: UInt64 = 0
nonisolated(unsafe) var ticks: UInt64 = 0
nonisolated(unsafe) var handlerBrackets: UInt64 = 0
nonisolated(unsafe) var handlerLevel = -1

// Invariant: `address` is one of the 16-byte-aligned blocks Boot.S reserves
// and `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

func startTimer() {
  armWriteEL2PhysicalTimerValue(period)
  armWriteEL2PhysicalTimerControl(ArmEL2PhysicalTimerControl(enable: true, interruptMasked: false))
}

func stopTimer() {
  armWriteEL2PhysicalTimerControl(ArmEL2PhysicalTimerControl(enable: false, interruptMasked: true))
}

func runsOnStack(top: UInt64) -> Bool {
  let sp = stackPointer()
  return sp < top && sp >= top - stackBytes
}

/// The live registers copied to scratch frame `index`.
func snapshot(_ index: UInt64) -> UInt64 {
  let address = scratchAddress() + index * frameBytes
  guard unsafe saveArmKernelFloatingPointState(storage: address, count: Int(frameBytes)) else {
    fail(0x40)
  }
  return address
}

func sameFrames(_ first: UInt64, _ second: UInt64) -> Bool {
  var offset = 0
  while offset < Int(frameBytes) {
    if load(first, offset) != load(second, offset) { return false }
    offset += 8
  }
  return true
}

/// The timer's handler, on the per-CPU exception stack. Whatever kernel
/// code it interrupted, and wherever in it, the vector registers after its
/// own bracket are those before it.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frame: UInt64, _ slot: UInt64) {
  guard runsOnStack(top: exceptionStackTop()) else { fail(0x30) }
  guard ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) == .currentSPxIRQ,
    let interrupt = ArmGICGroup1InterruptIO.acknowledge(), interrupt == timerInterrupt
  else { fail(0x31) }
  stopTimer()
  ticks &+= 1
  ArmGICGroup1InterruptIO.finish(interrupt)
  guard handlerLevel >= 0, let lane = handlerLane else { fail(0x32) }

  let before = snapshot(0)
  guard unsafe lane.enter(depth: handlerLevel) else { fail(0x33) }
  guard liveControl() == 0, liveStatus() == 0 else { fail(0x34) }
  guard vectorSoak(handlerSeed, handlerControl, handlerStatus, 4) == 0 else { fail(0x35) }
  guard unsafe lane.leave(depth: handlerLevel) else { fail(0x36) }
  guard sameFrames(before, snapshot(1)) else { fail(0x37) }
  handlerBrackets &+= 1
  startTimer()
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    armSpinPause()
  }
  return true
}

/// Whether the live registers are what `vectorLoad` left.
func holds(_ seed: UInt64, _ control: UInt64, _ status: UInt64) -> Bool {
  vectorCheck(seed) == 0 && liveControl() == control && liveStatus() == status
}

@_cdecl("probe_main")
func main() -> UInt64 {
  // This CPU's control block and vectors.
  let perCPU = perCPUAddress()
  guard let section = ArmPerCPUSection(), let stride = section.blockStride, stride <= 128,
    unsafe section.initializeBlock(
      base: perCPU,
      control: ArmPerCPUControl(
        exceptionStackTop: exceptionStackTop(), speculation: .none,
        threadStackTop: stackTop(), processor: 0)),
    armInstallPerCPUBase(perCPU),
    unsafe installArmExceptionVectors(table: vectorsAddress())
  else { return 0x01 }

  // The interrupt controller and the timer interrupt, as a kernel sets
  // them up.
  guard let distributor = ArmGICDistributorMMIO(base: distributorBase),
    let redistributor = ArmGICRedistributorMMIO(rdBase: redistributorBase)
  else { return 0x02 }
  distributor.write32(.control, ArmGICDistributorControl.tarwinBase)
  guard distributor.waitForRegisterWriteComplete(),
    distributor.read32(.control) & ArmGICDistributorControl.tarwinBase
      == ArmGICDistributorControl.tarwinBase
  else { return 0x03 }
  redistributor.wakeWrite()
  guard spinUntil(1_000_000, { redistributor.wakeReadComplete() }) else { return 0x04 }
  func policy(_ space: ArmGICPrioritySpace) -> ArmGICPseudoNMIPolicy? {
    ArmGICPseudoNMIPolicy(
      space: space, watchdogPriority: 0x20, profilingPriority: 0x30, ordinaryPriority: 0xa0,
      maskOrdinaryInterruptsPMR: 0x40, interruptsOnPMR: 0xf0)
  }
  guard let coarse = ArmGICPrioritySpace(implementedBits: 4), let first = policy(coarse),
    ArmGICCPUInterface.initializeForTarwin(policy: first)
  else { return 0x05 }
  guard let space = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
    let policy = policy(space), ArmGICCPUInterface.initializeForTarwin(policy: policy)
  else { return 0x06 }
  guard redistributor.assignPrivateToGroup1(timerInterrupt),
    redistributor.writePrivatePriority(timerInterrupt, policy.ordinaryPriority),
    redistributor.setPrivateEnabled(timerInterrupt, enabled: true)
  else { return 0x07 }
  distributor.synchronize()
  period = armCounterFrequency() / 4000
  guard period != 0 else { return 0x08 }

  guard
    let lane = ArmKernelFloatingPointLane(
      storage: laneAddress(), count: laneFrames * Int(frameBytes), frames: laneFrames)
  else { return 0x09 }
  handlerLane = lane

  // The state of the thread that entered the kernel.
  vectorLoad(userSeed, userControl, userStatus)
  armRestoreArchitectedExceptionMask(0)

  // Level 0. The bracket leaves the interrupt mask as it found it, and
  // kernel code starts from the reset control state, not the user's.
  guard unsafe lane.enter(depth: 0) else { return 0x10 }
  guard armArchitectedExceptionMask() & 0x3c0 == 0 else { return 0x11 }
  guard liveControl() == 0, liveStatus() == 0 else { return 0x12 }

  // Kernel vector code, interrupted by handlers that run vector code of
  // their own at level 1.
  handlerLevel = 1
  startTimer()
  var rounds: UInt64 = 0
  while handlerBrackets < 16 {
    guard vectorSoak(kernelSeed, kernelControl, kernelStatus, 2_000) == 0 else { return 0x13 }
    rounds &+= 1
    if rounds > 200_000 { return 0x14 }
  }
  let masked = armMaskArchitectedExceptions()
  stopTimer()
  handlerLevel = -1
  guard ticks == handlerBrackets,
    load(perCPU, ArmPerCPUExceptionLayout.exceptionNesting) == 0,
    runsOnStack(top: stackTop())
  else { return 0x15 }
  guard holds(kernelSeed, kernelControl, kernelStatus) else { return 0x16 }

  // A caller that has interrupts masked keeps them masked.
  guard unsafe lane.enter(depth: 1) else { return 0x17 }
  guard armArchitectedExceptionMask() & 0x3c0 == 0x3c0 else { return 0x18 }
  guard liveControl() == 0, liveStatus() == 0 else { return 0x19 }
  // Brackets nested by call: each level's state comes back at its end.
  vectorLoad(innerSeed, handlerControl, handlerStatus)
  guard unsafe lane.enter(depth: 2) else { return 0x1a }
  guard liveControl() == 0, liveStatus() == 0 else { return 0x1b }
  vectorLoad(innermostSeed, userControl, userStatus)
  // A level the lane has no frame for is refused and changes nothing.
  guard unsafe !lane.enter(depth: laneFrames), unsafe !lane.leave(depth: laneFrames),
    unsafe !lane.enter(depth: -1), holds(innermostSeed, userControl, userStatus)
  else { return 0x1c }
  guard unsafe lane.leave(depth: 2) else { return 0x1d }
  guard holds(innerSeed, handlerControl, handlerStatus) else { return 0x1e }
  guard unsafe lane.leave(depth: 1) else { return 0x1f }
  guard holds(kernelSeed, kernelControl, kernelStatus) else { return 0x20 }
  guard armArchitectedExceptionMask() & 0x3c0 == 0x3c0 else { return 0x21 }

  // The end of the outermost bracket: nothing of the kernel's is left, and
  // the thread's state is what entered.
  guard unsafe lane.leave(depth: 0) else { return 0x22 }
  guard holds(userSeed, userControl, userStatus) else { return 0x23 }
  armRestoreArchitectedExceptionMask(masked)
  return 0
}
