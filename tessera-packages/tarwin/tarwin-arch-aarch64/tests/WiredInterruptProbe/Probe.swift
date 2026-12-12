// A small kernel that proves wired shared-peripheral interrupts on Tarwin's
// aarch64 GICv3 (Tarwin sections 18.1 and 18.2) on QEMU's virt machine.
//
// Two unused SPIs are installed through the production wired-route type as
// edge interrupts and are driven through the architecture's software-pending
// binding-test path. The probe checks exact priority order and that an edge
// injected while the route is masked is neither delivered nor dropped: it is
// delivered by the completion-style unmask. The PL031 real-time clock's SPI
// is then installed as a level-high wire, its real alarm interrupt is taken
// through the production exception entry, the device line is serviced, and
// the controller mask/unmask state is checked around completion.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number printed by Boot.S as two letters ('a' is 0): the high and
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
@_extern(c, "probe_boot_stack_top") func bootStackTop() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "tarwin_aarch64_mmio_load32") func mmioLoad32(_ address: UInt64) -> UInt32
@_extern(c, "tarwin_aarch64_mmio_store32") func mmioStore32(_ address: UInt64, _ value: UInt32)
@_extern(c, "tarwin_aarch64_mmio_sync") func mmioSync()

// QEMU's virt machine.
let distributorBase: UInt64 = 0x0800_0000
let redistributorBase: UInt64 = 0x080a_0000
let pl031Base: UInt64 = 0x0901_0000

let stackBytes: UInt64 = 32768
let patience: UInt64 = 100_000_000
let lowEdgeInterrupt: UInt32 = 96
let highEdgeInterrupt: UInt32 = 97
let rtcInterrupt: UInt32 = 34
let highEdgePriority: UInt8 = 0x80

// PL031 registers.
let rtcMatch: UInt64 = 0x004
let rtcControl: UInt64 = 0x00c
let rtcInterruptMask: UInt64 = 0x010
let rtcRawStatus: UInt64 = 0x014
let rtcMaskedStatus: UInt64 = 0x018
let rtcInterruptClear: UInt64 = 0x01c

nonisolated(unsafe) var externalTraps: UInt64 = 0
nonisolated(unsafe) var claimCount: UInt64 = 0
nonisolated(unsafe) var claimOrder: UInt64 = 0
nonisolated(unsafe) var lowCount: UInt64 = 0
nonisolated(unsafe) var highCount: UInt64 = 0
nonisolated(unsafe) var rtcCount: UInt64 = 0
nonisolated(unsafe) var distributorTyperRaw: UInt32 = 0
nonisolated(unsafe) var priorityWidth: UInt8 = 0

// Invariant: `address` is inside the zeroed per-CPU block Boot.S reserves,
// aligned for the access.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}
func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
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
func settle() { _ = spinUntil(300_000, { false }) }

func resetEvidence() {
  externalTraps = 0
  claimCount = 0
  claimOrder = 0
  lowCount = 0
  highCount = 0
  rtcCount = 0
}

func distributor() -> ArmGICDistributorMMIO {
  guard let distributor = ArmGICDistributorMMIO(base: distributorBase) else { fail(0x01) }
  return distributor
}

func prioritySpace() -> ArmGICPrioritySpace {
  guard let space = ArmGICPrioritySpace(implementedBits: priorityWidth) else { fail(0x02) }
  return space
}

func ordinaryPolicy() -> ArmGICPseudoNMIPolicy {
  guard let policy = armGICTarwinPseudoNMIPolicy(space: prioritySpace()) else { fail(0x03) }
  return policy
}

func route(_ interrupt: UInt32, trigger: ArmGICTrigger, priority: UInt8) -> ArmGICWiredSPI {
  guard let route = ArmGICWiredSPI(
    interruptID: interrupt, trigger: trigger, priority: priority,
    distributorTyper: ArmGICDistributorTyper(rawValue: distributorTyperRaw),
    prioritySpace: prioritySpace())
  else { fail(0x04) }
  return route
}
func lowEdgeRoute() -> ArmGICWiredSPI {
  route(lowEdgeInterrupt, trigger: .edge, priority: ordinaryPolicy().ordinaryPriority)
}
func highEdgeRoute() -> ArmGICWiredSPI {
  route(highEdgeInterrupt, trigger: .edge, priority: highEdgePriority)
}
func rtcRoute() -> ArmGICWiredSPI {
  route(rtcInterrupt, trigger: .level, priority: ordinaryPolicy().ordinaryPriority)
}

func wiredPending(_ interrupt: UInt32) -> Bool {
  let distributor = distributor()
  return distributor.wiredSPIPending(interrupt) ?? false
}
func wiredEnabled(_ interrupt: UInt32) -> Bool {
  let distributor = distributor()
  return distributor.wiredSPIEnabled(interrupt) ?? true
}

func appendClaim(_ interrupt: UInt32) {
  let index = claimCount
  claimCount &+= 1
  if index < 8 {
    claimOrder |= UInt64(interrupt & 0xff) << (index * 8)
  }
  externalTraps &+= 1
}

func rtcWrite(_ offset: UInt64, _ value: UInt32) {
  mmioStore32(pl031Base + offset, value)
}
func rtcRead(_ offset: UInt64) -> UInt32 {
  mmioLoad32(pl031Base + offset)
}

/// Stop the clock's line. This is the device-service half of its level
/// interrupt, performed only after the controller mask is closed.
func serviceRTC() -> Bool {
  guard rtcRead(rtcMaskedStatus) & 1 != 0 else { return false }
  rtcWrite(rtcInterruptMask, 0)
  rtcWrite(rtcInterruptClear, 1)
  mmioSync()
  return rtcRead(rtcRawStatus) & 1 == 0
}

/// Arm the next one-second match. QEMU's PL031 is a real register model: the
// raw status rises when the counter reaches the match value and drives the
// wired level while the device's interrupt mask admits it.
func armRTCAlarm() {
  rtcWrite(rtcInterruptMask, 0)
  rtcWrite(rtcInterruptClear, 1)
  rtcWrite(rtcControl, 1)
  let now = mmioLoad32(pl031Base)
  rtcWrite(rtcMatch, now &+ 1)
  rtcWrite(rtcInterruptClear, 1)
  mmioSync()
  rtcWrite(rtcInterruptMask, 1)
  mmioSync()
}

func runsOnExceptionStack() -> Bool {
  let top = exceptionStackTop()
  let sp = stackPointer()
  return sp < top && sp >= top - stackBytes
}

/// Composition-owned dispatch using the production acknowledge/mask/finish
/// architecture path. Delivery evidence is bytes in `claimOrder`; servicing
/// the RTC is deliberately after controller masking and before completion.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frame: UInt64, _ slot: UInt64) {
  guard runsOnExceptionStack(),
    ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) == .currentSPxIRQ,
    let interrupt = ArmGICGroup1InterruptIO.acknowledge()
  else { fail(0x20) }
  let distributor = distributor()
  switch interrupt {
  case lowEdgeInterrupt:
    lowCount &+= 1
    appendClaim(interrupt)
    lowEdgeRoute().mask(on: distributor)
  case highEdgeInterrupt:
    highCount &+= 1
    appendClaim(interrupt)
    highEdgeRoute().mask(on: distributor)
  case rtcInterrupt:
    rtcCount &+= 1
    appendClaim(interrupt)
    rtcRoute().mask(on: distributor)
    guard serviceRTC() else { fail(0x24) }
  default:
    fail(0x25)
  }
  ArmGICGroup1InterruptIO.finish(interrupt)
}

/// No probe step requests thread work.
@_cdecl("tarwin_aarch64_thread_work")
func threadWork(_ frame: UInt64, _ slot: UInt64) { fail(0x26) }

/// An edge pending behind a masked route is held in the distributor. The
/// completion-style unmask must not clear it.
func checkEdgeMasking() -> UInt64 {
  resetEvidence()
  let route = lowEdgeRoute()
  let distributor = distributor()
  route.unmask(on: distributor)
  guard distributor.setWiredSPIPending(lowEdgeInterrupt, pending: true)
  else { return 0x40 }
  guard spinUntil(patience, { lowCount == 1 }) else { return 0x41 }
  guard claimCount == 1, claimOrder == UInt64(lowEdgeInterrupt), !wiredEnabled(lowEdgeInterrupt)
  else { return 0x42 }

  guard distributor.setWiredSPIPending(lowEdgeInterrupt, pending: true) else { return 0x43 }
  settle()
  guard lowCount == 1, claimCount == 1, wiredPending(lowEdgeInterrupt) else { return 0x44 }
  route.unmask(on: distributor)
  guard spinUntil(patience, { lowCount == 2 }) else { return 0x46 }
  guard claimCount == 2,
    claimOrder == UInt64(lowEdgeInterrupt) | UInt64(lowEdgeInterrupt) << 8,
    !wiredPending(lowEdgeInterrupt)
  else { return 0x47 }
  return 0
}

/// The numerically lower-priority interrupt is injected first. When both are
/// pending behind Tarwin's ordinary-interrupt priority gate, the numerically
/// lower priority byte wins, not injection order.
func checkPriorityOrder() -> UInt64 {
  resetEvidence()
  let distributor = distributor()
  let low = lowEdgeRoute()
  let high = highEdgeRoute()
  let mask = ArmGICOrdinaryInterruptMask(policy: ordinaryPolicy())
  let token = mask.maskInterrupts()
  low.unmask(on: distributor)
  high.unmask(on: distributor)
  guard distributor.setWiredSPIPending(lowEdgeInterrupt, pending: true),
    distributor.setWiredSPIPending(highEdgeInterrupt, pending: true)
  else {
    mask.restoreInterrupts(token)
    return 0x50
  }
  guard spinUntil(patience, {
    wiredPending(lowEdgeInterrupt) && wiredPending(highEdgeInterrupt)
  }) else {
    mask.restoreInterrupts(token)
    return 0x51
  }
  settle()
  guard lowCount == 0, highCount == 0 else {
    mask.restoreInterrupts(token)
    return 0x52
  }
  mask.restoreInterrupts(token)

  guard spinUntil(patience, { claimCount == 2 }) else { return 0x53 }
  let expected = UInt64(highEdgeInterrupt) | UInt64(lowEdgeInterrupt) << 8
  guard lowCount == 1, highCount == 1, claimOrder == expected,
    !wiredPending(lowEdgeInterrupt), !wiredPending(highEdgeInterrupt)
  else { return 0x54 }
  return 0
}

/// The PL031 is a real wired device on the machine: its alarm raises SPI 34
/// as a level, dispatch masks that wire before device service, servicing
/// lowers the line, and the completion-style unmask reopens exactly that
/// controller enable.
func checkRTCLevelWire() -> UInt64 {
  resetEvidence()
  let route = rtcRoute()
  let distributor = distributor()
  rtcWrite(rtcInterruptMask, 0)
  rtcWrite(rtcInterruptClear, 1)
  mmioSync()
  route.unmask(on: distributor)
  armRTCAlarm()
  guard spinUntil(patience, { rtcCount == 1 }) else { return 0x61 }
  guard claimCount == 1, claimOrder == UInt64(rtcInterrupt) else { return 0x62 }
  guard !wiredEnabled(rtcInterrupt), rtcRead(rtcRawStatus) & 1 == 0 else { return 0x63 }
  guard spinUntil(patience, { !wiredPending(rtcInterrupt) }) else { return 0x64 }
  route.unmask(on: distributor)
  guard wiredEnabled(rtcInterrupt) else { return 0x65 }
  settle()
  guard rtcCount == 1, claimCount == 1 else { return 0x66 }
  route.mask(on: distributor)
  return 0
}

@_cdecl("probe_main")
func main() -> UInt64 {
  let perCPU = perCPUAddress()
  guard let section = ArmPerCPUSection(), let stride = section.blockStride, stride <= 128,
    unsafe section.initializeBlock(
      base: perCPU,
      control: ArmPerCPUControl(
        exceptionStackTop: exceptionStackTop(), speculation: .none,
        threadStackTop: bootStackTop(), processor: 0)),
    armInstallPerCPUBase(perCPU),
    unsafe installArmExceptionVectors(table: vectorsAddress())
  else { return 0x01 }

  let distributor = distributor()
  guard let redistributor = ArmGICRedistributorMMIO(rdBase: redistributorBase)
  else { return 0x02 }
  distributor.write32(.control, ArmGICDistributorControl.tarwinBase)
  var controlPolls: UInt32 = 1_000_000
  while !distributor.waitForRegisterWriteComplete() {
    guard controlPolls != 0 else { return 0x03 }
    controlPolls -= 1
    armSpinPause()
  }
  guard distributor.read32(.control) & ArmGICDistributorControl.tarwinBase
    == ArmGICDistributorControl.tarwinBase
  else { return 0x04 }
  redistributor.wakeWrite()
  var wakePolls: UInt32 = 1_000_000
  while !redistributor.wakeReadComplete() {
    guard wakePolls != 0 else { return 0x05 }
    wakePolls -= 1
    armSpinPause()
  }

  // Learn the CPU interface's implemented priority width through the same
  // two-stage initialization the other execution probes use: first a value
  // canonical in every implementation, then the machine's exact width.
  guard let coarseSpace = ArmGICPrioritySpace(implementedBits: 4),
    let coarsePolicy = armGICTarwinPseudoNMIPolicy(space: coarseSpace),
    ArmGICCPUInterface.initializeForTarwin(policy: coarsePolicy),
    let exactSpace = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
    let exactPolicy = armGICTarwinPseudoNMIPolicy(space: exactSpace),
    ArmGICCPUInterface.initializeForTarwin(policy: exactPolicy)
  else { return 0x06 }
  priorityWidth = exactSpace.implementedBits
  distributorTyperRaw = distributor.read32(.typer)

  let affinity = ArmGICAffinity(mpidr: armProcessorAffinity())
  let low = lowEdgeRoute()
  let high = highEdgeRoute()
  let rtc = rtcRoute()
  guard low.installMasked(
    on: distributor, affinity: affinity, mode: .oneTarget, registerWritePolls: 1_000_000),
    high.installMasked(
      on: distributor, affinity: affinity, mode: .oneTarget, registerWritePolls: 1_000_000),
    rtc.installMasked(
      on: distributor, affinity: affinity, mode: .oneTarget, registerWritePolls: 1_000_000)
  else { return 0x07 }

  armRestoreArchitectedExceptionMask(0)
  settle()
  guard claimCount == 0 else { return 0x08 }

  var result = checkEdgeMasking()
  guard result == 0 else { return result }
  result = checkPriorityOrder()
  guard result == 0 else { return result }
  result = checkRTCLevelWire()
  guard result == 0 else { return result }

  _ = armMaskArchitectedExceptions()
  let lowFinal = lowEdgeRoute()
  let highFinal = highEdgeRoute()
  lowFinal.mask(on: distributor)
  highFinal.mask(on: distributor)
  rtc.mask(on: distributor)
  guard load(perCPU, ArmPerCPUExceptionLayout.exceptionNesting) == 0,
    load(perCPU, ArmPerCPUExceptionLayout.threadWork) == 0
  else { return 0x80 }
  return 0
}
