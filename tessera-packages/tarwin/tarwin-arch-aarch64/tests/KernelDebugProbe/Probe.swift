// A small kernel that debugs itself on QEMU (Tarwin section 28.5; decision
// AA-066), through the real vectors, trap frame and debug registers.
//
// It resets the CPU's debug state, then: takes a BRK placed in kernel code
// and resumes after it; steps four kernel instructions one at a time,
// seeing each one's effect; stops at a hardware breakpoint before the
// instruction runs, steps over it and stops there again on the next call;
// stops at watchpoints before stores and loads of exactly the watched
// bytes and nowhere else; and finds none of it happens while debug
// exceptions are masked or after the state is reset.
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
@_extern(c, "probe_sums_address") func sumsAddress() -> UInt64
@_extern(c, "probe_break_then_sums_address") func breakThenSumsAddress() -> UInt64
@_extern(c, "probe_watched_address") func watchedAddress() -> UInt64
@_extern(c, "probe_debug_locks_set") func setDebugLocks()
@_extern(c, "probe_debug_unmask") func unmaskDebug()
@_extern(c, "probe_debug_mask") func maskDebug()
@_extern(c, "probe_sums") func sums(_ value: UInt64) -> UInt64
@_extern(c, "probe_break_then_sums") func breakThenSums(_ value: UInt64) -> UInt64
@_extern(c, "probe_load64") func load64(_ address: UInt64) -> UInt64
@_extern(c, "probe_store64") func store64(_ address: UInt64, _ value: UInt64)
@_extern(c, "probe_store8") func store8(_ address: UInt64, _ value: UInt64)

let placedBreak: UInt16 = 0x5a5
let stepBit: UInt32 = 1 << 21
let debugMaskBit: UInt32 = 1 << 9

// Debugger state. One CPU runs this image; the handler writes these with
// exceptions masked and the boot thread reads them.
nonisolated(unsafe) var session: ArmKernelDebugSet? = nil
/// Instructions still to step after a placed BRK.
nonisolated(unsafe) var stepsAfterBreak = 0
nonisolated(unsafe) var stepsLeft = 0
/// A step that only carries execution past a matched instruction.
nonisolated(unsafe) var steppingOver = false
nonisolated(unsafe) var maskedBeforeStep = false

nonisolated(unsafe) var breaks: UInt64 = 0
nonisolated(unsafe) var steps: UInt64 = 0
nonisolated(unsafe) var stepLinks = InlineArray<8, UInt64>(repeating: 0)
nonisolated(unsafe) var stepValues = InlineArray<8, UInt64>(repeating: 0)
nonisolated(unsafe) var breakpointHits: UInt64 = 0
nonisolated(unsafe) var breakpointLink: UInt64 = 0
nonisolated(unsafe) var breakpointValue: UInt64 = 0
nonisolated(unsafe) var watchpointHits: UInt64 = 0
nonisolated(unsafe) var watchpointStore = false
nonisolated(unsafe) var watchpointAddress: UInt64 = 0
nonisolated(unsafe) var watchpointMemory: UInt64 = 0
nonisolated(unsafe) var watchedWord: UInt64 = 0

// Invariant: `address` is inside one of the blocks Boot.S reserves.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

/// Arrange for the stopped code to run one instruction and trap.
func armStep(_ frame: inout ArmTrapFrame) {
  let state = UInt32(truncatingIfNeeded: frame.savedProgramState)
  maskedBeforeStep = state & debugMaskBit != 0
  guard frame.setDebuggerProgramState((state | stepBit) & ~debugMaskBit) else { fail(0x28) }
}

/// Put back the debug mask the stopped code had before its step.
func finishStep(_ frame: inout ArmTrapFrame) {
  let state = UInt32(truncatingIfNeeded: frame.savedProgramState)
  guard state & stepBit == 0 else { fail(0x29) }
  if maskedBeforeStep {
    guard frame.setDebuggerProgramState(state | debugMaskBit) else { fail(0x2a) }
  }
}

/// Step the matched instruction with nothing programmed, so that it runs.
func stepOver(_ frame: inout ArmTrapFrame, features: ArmDebugFeatures) {
  steppingOver = true
  ArmKernelDebugUnit.apply(ArmKernelDebugSet(features: features), stepping: true)
  armStep(&frame)
}

@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frameAddress: UInt64, _ slotNumber: UInt64) {
  guard let slot = ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slotNumber)),
    let base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(frameAddress))
  else { fail(0x20) }
  // Invariant: the vector entry passes its own complete trap allocation,
  // which nothing else touches until this handler returns.
  let bytes = unsafe UnsafeMutableRawBufferPointer(
    start: base, count: ArmTrapLayout.allocationSize)
  guard case .some(var frame) = unsafe ArmTrapFrame(bytes: bytes) else { fail(0x21) }
  guard frame.isKernelException,
    let trap = armKernelDebugTrap(slot: slot, syndrome: frame.exceptionSyndrome),
    let current = session
  else { fail(0x22) }

  switch trap {
  case .breakInstruction(let immediate):
    guard immediate == placedBreak else { fail(0x23) }
    breaks &+= 1
    guard frame.setDebuggerProgramCounter(frame.exceptionLink + 4) else { fail(0x24) }
    if stepsAfterBreak > 0 {
      stepsLeft = stepsAfterBreak
      ArmKernelDebugUnit.setStepping(true)
      armStep(&frame)
    }
  case .step:
    if steppingOver {
      steppingOver = false
      ArmKernelDebugUnit.apply(current, stepping: false)
      finishStep(&frame)
      return
    }
    guard stepsLeft > 0, steps < 8 else { fail(0x25) }
    stepLinks[Int(steps)] = frame.exceptionLink
    stepValues[Int(steps)] = frame.integerRegister(0) ?? 0
    steps &+= 1
    stepsLeft -= 1
    if stepsLeft > 0 {
      let state = UInt32(truncatingIfNeeded: frame.savedProgramState)
      guard state & stepBit == 0, frame.setDebuggerProgramState(state | stepBit) else {
        fail(0x26)
      }
    } else {
      ArmKernelDebugUnit.setStepping(false)
      finishStep(&frame)
    }
  case .breakpoint:
    breakpointHits &+= 1
    breakpointLink = frame.exceptionLink
    breakpointValue = frame.integerRegister(0) ?? 0
    stepOver(&frame, features: current.features)
  case .watchpoint(let isStore, let isCacheMaintenance):
    guard !isCacheMaintenance, let address = frame.faultAddress else { fail(0x27) }
    watchpointHits &+= 1
    watchpointStore = isStore
    watchpointAddress = address
    watchpointMemory = load(watchedWord, 0)
    stepOver(&frame, features: current.features)
  }
}

let monitorActivity: UInt64 = 1 | 1 << 13 | 1 << 15

func debugStateIsIdle(_ features: ArmDebugFeatures) -> Bool {
  guard ArmKernelDebugUnit.monitorControl() & monitorActivity == 0 else { return false }
  for slot in 0..<features.breakpointCount
  where ArmKernelDebugUnit.breakpointRegisters(slot).control & 1 != 0 {
    return false
  }
  for slot in 0..<features.watchpointCount
  where ArmKernelDebugUnit.watchpointRegisters(slot).control & 1 != 0 {
    return false
  }
  return true
}

@_cdecl("probe_main")
func main() -> UInt64 {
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

  // A known debug state, however a power-down state left it: both locks
  // are set explicitly so reset proves it clears them in the needed order.
  var machineDebug = ArmDebugProcessorSetFeatures()
  machineDebug.insert(ArmKernelDebugUnit.features())
  guard let features = machineDebug.sessionFeatures,
    features.breakpointCount >= 2, features.watchpointCount >= 2
  else { return 0x02 }
  setDebugLocks()
  ArmKernelDebugUnit.reset()
  guard debugStateIsIdle(features) else { return 0x03 }
  var set = ArmKernelDebugSet(features: features)
  session = set
  unmaskDebug()

  // A placed BRK: taken, classified, resumed after it.
  guard breakThenSums(0) == 15, breaks == 1, steps == 0 else { return 0x04 }

  // The same BRK, then four instructions stepped one at a time.
  stepsAfterBreak = 4
  guard breakThenSums(0x100) == 0x10f, breaks == 2, steps == 4 else { return 0x05 }
  stepsAfterBreak = 0
  let first = sumsAddress()
  var expected: UInt64 = 0x100
  for index in 0..<4 {
    expected += UInt64(1) << UInt64(index)
    guard stepLinks[index] == first + UInt64(index + 1) * 4 else { return 0x06 }
    guard stepValues[index] == expected else { return 0x07 }
  }
  // The step ended: code runs freely again and the monitor is idle.
  guard sums(0) == 15, steps == 4, debugStateIsIdle(features) else { return 0x08 }

  // A hardware breakpoint on the third instruction: stops before it runs,
  // is stepped over, and stops there again on the next call.
  guard let breakpoint = ArmKernelBreakpoint(address: first + 8), set.insert(breakpoint)
  else { return 0x09 }
  session = set
  ArmKernelDebugUnit.apply(set, stepping: false)
  guard sums(0x200) == 0x20f, breakpointHits == 1, breakpointLink == first + 8,
    breakpointValue == 0x203
  else { return 0x0a }
  guard sums(0x300) == 0x30f, breakpointHits == 2, breakpointValue == 0x303 else { return 0x0b }
  // Masked debug exceptions: the same code runs without stopping.
  maskDebug()
  guard sums(0x400) == 0x40f, breakpointHits == 2 else { return 0x0c }
  unmaskDebug()
  guard set.remove(breakpoint) else { return 0x0d }
  session = set
  ArmKernelDebugUnit.apply(set, stepping: false)
  guard sums(0x500) == 0x50f, breakpointHits == 2, debugStateIsIdle(features) else {
    return 0x0e
  }

  // A store watchpoint on two bytes inside a doubleword.
  let watched = watchedAddress()
  watchedWord = watched
  store64(watched, 0x1111_1111_1111_1111)
  guard let narrow = ArmKernelWatchpoint(address: watched + 4, length: 2, access: .store),
    set.insert(narrow)
  else { return 0x10 }
  session = set
  ArmKernelDebugUnit.apply(set, stepping: false)
  // Loads, and stores beside the watched bytes, do not stop.
  guard load64(watched) == 0x1111_1111_1111_1111, watchpointHits == 0 else { return 0x11 }
  store8(watched + 3, 0x22)
  store8(watched + 6, 0x33)
  store64(watched + 8, 0x4444)
  guard watchpointHits == 0 else { return 0x12 }
  // A store to a watched byte stops before the byte changes, then happens.
  let before = load64(watched)
  store8(watched + 5, 0x55)
  guard watchpointHits == 1, watchpointStore, watchpointMemory == before,
    narrow.mayHaveReported(watchpointAddress, accessBytes: 1)
  else { return 0x13 }
  guard load64(watched) == (before & ~(0xff << 40)) | (0x55 << 40) else { return 0x14 }
  // A doubleword store that includes the watched bytes stops too.
  store64(watched, 0x6666_6666_6666_6666)
  guard watchpointHits == 2, watchpointStore,
    narrow.mayHaveReported(watchpointAddress, accessBytes: 8),
    load64(watched) == 0x6666_6666_6666_6666, watchpointHits == 2
  else { return 0x15 }
  guard set.remove(narrow) else { return 0x16 }

  // A block watchpoint for any access: 64 bytes, loads and stores inside
  // stop, the bytes just outside do not.
  guard let block = ArmKernelWatchpoint(address: watched + 64, length: 64, access: .any),
    set.insert(block)
  else { return 0x17 }
  session = set
  ArmKernelDebugUnit.apply(set, stepping: false)
  store64(watched + 56, 1)
  store64(watched + 128, 2)
  guard load64(watched + 56) == 1, load64(watched + 128) == 2, watchpointHits == 2 else {
    return 0x18
  }
  watchedWord = watched + 120
  guard load64(watched + 120) == 0, watchpointHits == 3, !watchpointStore,
    block.mayHaveReported(watchpointAddress, accessBytes: 8)
  else { return 0x19 }
  store64(watched + 64, 7)
  guard watchpointHits == 4, watchpointStore else { return 0x1a }
  // Masked: no stop. The access happens.
  maskDebug()
  store64(watched + 64, 8)
  guard watchpointHits == 4 else { return 0x1b }
  unmaskDebug()
  guard load64(watched + 64) == 8, watchpointHits == 5 else { return 0x1c }

  // Reset: nothing is programmed and nothing stops.
  ArmKernelDebugUnit.reset()
  guard debugStateIsIdle(features) else { return 0x1d }
  store64(watched + 64, 9)
  guard sums(0) == 15, load64(watched + 64) == 9, watchpointHits == 5, breakpointHits == 2,
    steps == 4, breaks == 2
  else { return 0x1e }
  return 0
}
