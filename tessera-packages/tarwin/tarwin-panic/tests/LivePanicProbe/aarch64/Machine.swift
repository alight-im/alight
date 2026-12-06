// The live panic probe's machine: QEMU's sbsa-ref. Four CPUs at EL3, a
// GICv3 whose priorities give the pseudo-NMI, the secure physical timer and
// the Arm generic watchdog. Boot.S beside this file is the CPU entry, the
// interrupt frame and the register accessors.
import KCore
import TarwinPanic
import TarwinPanicEntry

@_extern(c, "probe_read32") func read32(_ address: UInt64) -> UInt32
@_extern(c, "probe_write32") func write32(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_counter") func counter() -> UInt64
@_extern(c, "probe_counter_hertz") func counterHertz() -> UInt64
@_extern(c, "probe_timer_arm") func timerArm(_ ticks: UInt64)
@_extern(c, "probe_interface_enable") func interfaceEnable(_ priorityMask: UInt64)
@_extern(c, "probe_acknowledge") func acknowledge() -> UInt64
@_extern(c, "probe_end_interrupt") func endInterrupt(_ id: UInt64)
@_extern(c, "probe_send_sgi") func sendSGI(_ value: UInt64)
@_extern(c, "probe_mask_all") func maskAll()
@_extern(c, "probe_unmask_fiq") func unmaskInterrupts()
@_extern(c, "probe_relax") func relax()
@_extern(c, "probe_wait") func waitForInterrupt()
@_extern(c, "probe_putc") func putc(_ byte: UInt8)
@_extern(c, "probe_exit") func exit(_ status: UInt64)
@_extern(c, "probe_park") func park()
@_extern(c, "probe_stall") func stall()
@_extern(c, "probe_hang") func hang()
@_extern(c, "probe_release_secondaries") func releaseSecondaries()
@_extern(c, "probe_stall_start_address") func stallStart() -> UInt64
@_extern(c, "probe_stall_end_address") func stallEnd() -> UInt64
@_extern(c, "probe_stacks_address") func stacksBase() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_snapshot") func snapshot(_ frame: UnsafeMutablePointer<UInt64>)

// The sbsa-ref machine.
let cpuCount: UInt32 = 4
let distributor: UInt64 = 0x4006_0000
let redistributors: UInt64 = 0x4008_0000
let embeddedController: UInt64 = 0x5000_0000
let watchdogRefresh: UInt64 = 0x5001_0000
let watchdogControl: UInt64 = 0x5001_1000
let ram: UInt64 = 0x100_0000_0000

let stopInterrupt: UInt64 = 1
let nmiInterrupt: UInt64 = 2
let timerInterruptNumber: UInt64 = 29
let normalPriority: UInt32 = 0xa0
let nmiPriority: UInt32 = 0x20
/// Admits every priority in use.
let openMask: UInt64 = 0xf0

/// The interrupt frame of Boot.S: x0-x30, SP, PC and PSTATE.
let registerBytes: UInt32 = 34 * 8
let frameFP = 29
let frameSP = 31
let framePC = 32
/// The register `probe_stall` marks, and its mark.
let frameMark = 19
let stallMark: UInt64 = 0x5441_5257_4e49_0002
let forcedStopName: StaticString = "pseudo-NMI"
let frameLayout: FrameRecordLayout = .atFramePointer
/// How long after its last service the watchdog resets the machine.
var watchdogResetNanoseconds: UInt64 { WatchdogPolicy.standard.timeoutNanoseconds }

/// Whether the watchdog still says so after it has reset the machine. This
/// machine's reset clears the control frame, expiry signals included, as a
/// watchdog in the reset domain it resets does.
let watchdogKeepsResetIndication = false

func prepareMachine() {}

// MARK: Interrupt controller

func enableInterruptsOnThisCPU(_ cpu: UInt32) {
  let frame = redistributors + UInt64(cpu) * 0x2_0000
  write32(frame + 0x14, read32(frame + 0x14) & ~2)
  while read32(frame + 0x14) & 4 != 0 { relax() }
  let sgi = frame + 0x1_0000
  write32(sgi + 0x80, 0)  // every private interrupt in group 0
  write32(sgi + 0xd00, 0)
  write32(sgi + 0x400, normalPriority << 8 | nmiPriority << 16)
  write32(sgi + 0x400 + 28, normalPriority << 8)
  write32(sgi + 0x100, 1 << stopInterrupt | 1 << nmiInterrupt | 1 << timerInterruptNumber)
  interfaceEnable(openMask)
}

/// Group 0 with affinity routing.
func enableInterruptController() {
  write32(distributor, 1 << 4 | 1 << 5)
  write32(distributor, 1 << 4 | 1 << 5 | 1)
}

func startTimer() { timerArm(counterHertz() / (second / tick)) }

/// The maskable stop request goes to every other CPU at once.
func requestStop(_ cpu: UInt32) { sendSGI(1 << 40 | stopInterrupt << 24) }
func forceStop(_ cpu: UInt32) { sendSGI(nmiInterrupt << 24 | 1 << UInt64(cpu)) }
func resetMachine() { write32(embeddedController, 2) }

// MARK: The watchdog

struct Registers: WatchdogRegisterIO {
  mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt32 { read32(address) }
  mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt32) {
    write32(address, value)
  }
}

/// The Arm generic watchdog.
func makeWatchdog() -> GenericWatchdog<Registers>? {
  GenericWatchdog(
    io: Registers(), controlFrame: watchdogControl, refreshFrame: watchdogRefresh,
    counterHertz: UInt32(truncatingIfNeeded: counterHertz()))
}
func extendWatchdog() { write32(watchdogRefresh, 0) }

// The linked watchdog entries' hardware boundary. The driver is a value
// over the same registers, so making it anew for one operation loses no
// hardware state.
@_cdecl("tarwin_watchdog_platform_maximum_timeout")
func watchdogPlatformMaximumTimeout() -> UInt64 {
  guard let hardware = makeWatchdog() else { return 0 }
  return hardware.maximumTimeoutNanoseconds
}
@_cdecl("tarwin_watchdog_platform_start")
func watchdogPlatformStart(_ timeout: UInt64) -> Bool {
  guard var hardware = makeWatchdog() else { return false }
  return hardware.start(timeoutNanoseconds: timeout)
}
@_cdecl("tarwin_watchdog_platform_service")
func watchdogPlatformService() -> Bool {
  guard var hardware = makeWatchdog() else { return false }
  return hardware.service()
}
@_cdecl("tarwin_watchdog_platform_stop")
func watchdogPlatformStop() -> Bool {
  guard var hardware = makeWatchdog() else { return false }
  return hardware.stop()
}
@_cdecl("tarwin_watchdog_platform_take_reset_indication")
func watchdogPlatformTakeResetIndication() -> UInt8 {
  guard var hardware = makeWatchdog() else { return 2 }
  return hardware.takeWatchdogResetIndication() ? 1 : 0
}

// MARK: Interrupts

@_cdecl("probe_interrupt")
func interrupt(_ frame: UnsafePointer<UInt64>) {
  let cpu = currentCPU(frame)
  let id = acknowledge() & 0xff_ffff
  switch id {
  case timerInterruptNumber:
    startTimer()
    timerTick(cpu, frame)
    endInterrupt(id)
  case stopInterrupt, nmiInterrupt:
    // Returns only when no panic is behind the request.
    tarwinPanicStop(id == stopInterrupt ? 1 : 2, UnsafeRawPointer(frame))
    endInterrupt(id)
  default:
    break
  }
}

