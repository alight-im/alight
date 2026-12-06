// The live panic probe's machine: QEMU's q35. Four CPUs in long mode, their
// local APICs (a periodic timer, a stop interrupt and the NMI), the time
// stamp counter as the clock, and the chipset's TCO watchdog, driven through
// a Watchdog Action Table as `ChipsetWatchdog` drives any chipset's. Boot.S
// beside this file is the CPU entry, the interrupt frame and the port and
// register accessors.
//
// The probe is the machine's firmware, so what firmware does for a kernel
// is done here and is not kernel functionality: placing the chipset's
// power-management and configuration registers, measuring the counter's
// rate, starting the other CPUs, and writing the Watchdog Action Table that
// describes the TCO watchdog (QEMU supplies none).
import KCore
import TarwinPanic
import TarwinPanicEntry

@_extern(c, "probe_read32") func read32(_ address: UInt64) -> UInt32
@_extern(c, "probe_write32") func write32(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_in8") func in8(_ port: UInt32) -> UInt32
@_extern(c, "probe_in16") func in16(_ port: UInt32) -> UInt32
@_extern(c, "probe_in32") func in32(_ port: UInt32) -> UInt32
@_extern(c, "probe_out8") func out8(_ port: UInt32, _ value: UInt32)
@_extern(c, "probe_out16") func out16(_ port: UInt32, _ value: UInt32)
@_extern(c, "probe_out32") func out32(_ port: UInt32, _ value: UInt32)
@_extern(c, "probe_counter") func counter() -> UInt64
@_extern(c, "probe_mask_all") func maskAll()
@_extern(c, "probe_unmask") func unmaskInterrupts()
@_extern(c, "probe_relax") func relax()
@_extern(c, "probe_wait") func waitForInterrupt()
@_extern(c, "probe_putc") func putc(_ byte: UInt8)
@_extern(c, "probe_exit") func exit(_ status: UInt64)
@_extern(c, "probe_park") func park()
@_extern(c, "probe_stall") func stall()
@_extern(c, "probe_hang") func hang()
@_extern(c, "probe_stall_start_address") func stallStart() -> UInt64
@_extern(c, "probe_stall_end_address") func stallEnd() -> UInt64
@_extern(c, "probe_stacks_address") func stacksBase() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64
@_extern(c, "probe_snapshot") func snapshot(_ frame: UnsafeMutablePointer<UInt64>)

// The q35 machine.
let cpuCount: UInt32 = 4
let ram: UInt64 = 0
let localAPIC: UInt64 = 0xfee0_0000
let eventTimer: UInt64 = 0xfed0_0000
/// Where this firmware places the chipset's power-management ports and its
/// configuration registers.
let powerManagement: UInt32 = 0x600
let chipsetConfiguration: UInt64 = 0xfed1_c000
let watchdogPorts = UInt64(powerManagement) + 0x60

let timerVector: UInt32 = 0x40
let stopVector: UInt32 = 0x41
let timerInterruptNumber = UInt64(timerVector)

/// The interrupt frame of Boot.S: RAX, RBX, RCX, RDX, RSI, RDI, RBP,
/// R8-R15, RIP, CS, RFLAGS, RSP, SS.
let registerBytes: UInt32 = 20 * 8
let frameFP = 6
let framePC = 15
let frameSP = 18
/// The register `probe_stall` marks, and its mark.
let frameMark = 1
let stallMark: UInt64 = 0x5441_5257_4e49_0002
let forcedStopName: StaticString = "NMI"
let frameLayout: FrameRecordLayout = .atFramePointer
/// How long after its last service the watchdog resets the machine.
var watchdogResetNanoseconds: UInt64 { WatchdogPolicy.standard.timeoutNanoseconds }

/// Whether the watchdog still says so after it has reset the machine. The
/// chipset keeps the second-timeout status across the reset until it is
/// written back.
let watchdogKeepsResetIndication = true

// What this boot measured, kept in the arena, which the image does not
// occupy: the counter's rate and the local APIC timer's counts per tick.
let measuredHertz = arena + 0x6000
let measuredTimerCounts = arena + 0x6008
let actionTable = arena + 0x7000
let actionStorage = arena + 0x8000

func counterHertz() -> UInt64 { word(measuredHertz).pointee }

// MARK: What firmware does

func configure(_ offset: UInt32, _ value: UInt32) {
  // The chipset's LPC bridge: bus 0, device 31, function 0.
  out32(0xcf8, 0x8000_0000 | 31 << 11 | offset)
  out32(0xcfc, value)
}

/// Place the chipset's registers, then measure the time stamp counter and
/// the local APIC timer against the event timer, whose period it states.
func prepareMachine() {
  configure(0x40, powerManagement | 1)
  configure(0x44, 0x80)
  configure(0xf0, UInt32(chipsetConfiguration) | 1)
  // No system-management interrupts: nothing here would handle one.
  out32(powerManagement + 0x30, 0)

  let femtoseconds = UInt64(read32(eventTimer + 4))
  guard femtoseconds > 0 else { fail(130) }
  write32(eventTimer + 0x10, read32(eventTimer + 0x10) | 1)
  // 50 ms of the event timer.
  let span = 50_000_000_000_000 / femtoseconds
  write32(localAPIC + 0x3e0, 0xb)  // count the bus clock undivided
  write32(localAPIC + 0x320, 0x1_0000)
  let start = read32(eventTimer + 0xf0)
  let counterStart = counter()
  write32(localAPIC + 0x380, 0xffff_ffff)
  var elapsed: UInt32 = 0
  while UInt64(elapsed) < span { elapsed = read32(eventTimer + 0xf0) &- start }
  let counted = counter() - counterStart
  let timerCounted = UInt64(0xffff_ffff - read32(localAPIC + 0x390))
  write32(localAPIC + 0x380, 0)
  let nanoseconds = UInt64(elapsed) * femtoseconds / 1_000_000
  guard nanoseconds > 0 else { fail(131) }
  word(measuredHertz).pointee = counted * second / nanoseconds
  word(measuredTimerCounts).pointee = timerCounted * tick / nanoseconds
  guard counterHertz() >= 1_000_000, word(measuredTimerCounts).pointee > 0 else { fail(132) }
}

func spin(nanoseconds: UInt64) {
  let start = now()
  while now() - start < nanoseconds { relax() }
}

/// Start the other CPUs: INIT, then the startup interrupt twice, naming the
/// page Boot.S copied its trampoline to.
func releaseSecondaries() {
  write32(localAPIC + 0x310, 0)
  write32(localAPIC + 0x300, 0xc_4500)
  spin(nanoseconds: 10_000_000)
  var round = 0
  while round < 2 {
    write32(localAPIC + 0x300, 0xc_4600 | 0x08)
    spin(nanoseconds: 200_000)
    round += 1
  }
}

// MARK: Interrupt controller

func enableInterruptController() {}

/// The local APIC of the calling CPU: enabled, every priority admitted, the
/// external pins and the error interrupt masked.
func enableInterruptsOnThisCPU(_ cpu: UInt32) {
  write32(localAPIC + 0x80, 0)
  write32(localAPIC + 0x350, 0x1_0000)
  write32(localAPIC + 0x360, 0x1_0000)
  write32(localAPIC + 0x370, 0x1_0000)
  write32(localAPIC + 0xf0, 0x1ff)
}

/// A periodic interrupt every tick.
func startTimer() {
  write32(localAPIC + 0x3e0, 0xb)
  write32(localAPIC + 0x320, 1 << 17 | timerVector)
  write32(localAPIC + 0x380, UInt32(truncatingIfNeeded: word(measuredTimerCounts).pointee))
}

func send(_ cpu: UInt32, _ command: UInt32) {
  while read32(localAPIC + 0x300) & 1 << 12 != 0 { relax() }
  write32(localAPIC + 0x310, cpu << 24)
  write32(localAPIC + 0x300, command)
}
/// The maskable stop request goes to every other CPU at once.
func requestStop(_ cpu: UInt32) { send(0, 3 << 18 | stopVector) }
/// Delivery mode NMI: taken whatever the CPU's interrupt flag says.
func forceStop(_ cpu: UInt32) { send(cpu, 4 << 8) }
/// The chipset's reset control: a full reset of the machine.
func resetMachine() { out8(0xcf9, 0x06) }

// MARK: The watchdog

struct Registers: WatchdogRegisterIO {
  mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt32 {
    if space == 0 { return read32(address) }
    let port = UInt32(truncatingIfNeeded: address)
    switch width {
    case 1: return in8(port)
    case 2: return in16(port)
    default: return in32(port)
    }
  }
  mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt32) {
    if space == 0 { return write32(address, value) }
    let port = UInt32(truncatingIfNeeded: address)
    switch width {
    case 1: out8(port, value)
    case 2: out16(port, value)
    default: out32(port, value)
    }
  }
}

/// The Watchdog Action Table for the chipset's TCO watchdog, as a firmware
/// for this chipset writes it. The TCO timer counts 0.6 s units and resets
/// the machine the second time it runs out, so one count of the table is
/// 1.2 s. Returns the table's length.
func writeActionTable() -> Int {
  let reload = watchdogPorts  // TCO_RLD
  let secondStatus = watchdogPorts + 6  // TCO2_STS, bit 1: second timeout
  let control = watchdogPorts + 8  // TCO1_CNT, bit 11: halt
  let initial = watchdogPorts + 0x12  // TCO_TMR
  let noReboot = chipsetConfiguration + 0x3410  // GCS, bit 5
  var length = 68
  func put32(_ offset: Int, _ value: UInt32) {
    var index = 0
    while index < 4 {
      byte(actionTable + UInt64(offset + index)).pointee = UInt8(
        truncatingIfNeeded: value >> UInt32(index * 8))
      index += 1
    }
  }
  func entry(
    _ action: UInt8, _ instruction: UInt8, space: UInt8, bits: UInt8, shift: UInt8,
    _ address: UInt64, value: UInt32, mask: UInt32
  ) {
    let base = actionTable + UInt64(length)
    byte(base).pointee = action
    byte(base + 1).pointee = instruction
    byte(base + 4).pointee = space
    byte(base + 5).pointee = bits
    byte(base + 6).pointee = shift
    byte(base + 7).pointee = bits == 16 ? 2 : 3
    put32(length + 8, UInt32(truncatingIfNeeded: address))
    put32(length + 12, UInt32(truncatingIfNeeded: address >> 32))
    put32(length + 16, value)
    put32(length + 20, mask)
    length += 24
  }
  var index: UInt64 = 0
  while index < 0x400 {
    byte(actionTable + index).pointee = 0
    index += 1
  }
  // Instructions: 0 read and compare, 1 read the count, 2 write a value,
  // 3 write the count; 0x80 keeps the register's other bits.
  entry(0x01, 0x02, space: 1, bits: 16, shift: 0, reload, value: 1, mask: 0x3ff)
  entry(0x04, 0x01, space: 1, bits: 16, shift: 0, reload, value: 0, mask: 0x3ff)
  entry(0x05, 0x01, space: 1, bits: 16, shift: 0, initial, value: 0, mask: 0x3ff)
  entry(0x06, 0x83, space: 1, bits: 16, shift: 0, initial, value: 0, mask: 0x3ff)
  entry(0x08, 0x00, space: 1, bits: 16, shift: 11, control, value: 0, mask: 1)
  entry(0x09, 0x82, space: 1, bits: 16, shift: 11, control, value: 0, mask: 1)
  entry(0x0a, 0x00, space: 1, bits: 16, shift: 11, control, value: 1, mask: 1)
  entry(0x0b, 0x82, space: 1, bits: 16, shift: 11, control, value: 1, mask: 1)
  entry(0x10, 0x00, space: 0, bits: 32, shift: 5, noReboot, value: 0, mask: 1)
  entry(0x11, 0x82, space: 0, bits: 32, shift: 5, noReboot, value: 0, mask: 1)
  entry(0x20, 0x00, space: 1, bits: 16, shift: 1, secondStatus, value: 1, mask: 1)
  entry(0x21, 0x02, space: 1, bits: 16, shift: 1, secondStatus, value: 1, mask: 1)

  put32(0, 0x5441_4457)  // "WDAT"
  put32(4, UInt32(length))
  byte(actionTable + 8).pointee = 1
  put32(36, 0x20)
  put32(40, 0x00ff_ffff)  // not a PCI device
  put32(48, 1200)  // milliseconds a count
  put32(52, 0x3ff)
  put32(56, 2)
  byte(actionTable + 60).pointee = 0x81  // enabled; stopped in sleep states
  put32(64, UInt32((length - 68) / 24))
  var sum: UInt8 = 0
  var at = 0
  while at < length {
    sum &+= byte(actionTable + UInt64(at)).pointee
    at += 1
  }
  byte(actionTable + 9).pointee = 0 &- sum
  return length
}

/// The chipset watchdog, from the table.
func makeWatchdog() -> ChipsetWatchdog<Registers>? {
  let length = writeActionTable()
  let storage = UnsafeMutableBufferPointer<WatchdogInstruction>(
    start: UnsafeMutablePointer<WatchdogInstruction>(bitPattern: UInt(actionStorage)), count: 16)
  switch ChipsetWatchdog.make(
    io: Registers(), storage: storage, length: length,
    byte: { byte(actionTable + UInt64($0)).pointee })
  {
  case .success(let watchdog): return watchdog
  case .failure: return nil
  }
}
func extendWatchdog() { out16(UInt32(watchdogPorts), 1) }

// The linked watchdog entries' hardware boundary. Parsing the table again
// for one operation changes no hardware state; the table itself is the
// firmware description this probe wrote before the kernel booted.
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
  guard var hardware = makeWatchdog(), let indication = hardware.takeWatchdogResetIndication()
  else { return 2 }
  return indication ? 1 : 0
}

// MARK: Interrupts

/// `kind`: 0 the timer, 1 the stop interrupt, 2 the NMI.
@_cdecl("probe_interrupt")
func interrupt(_ frame: UnsafePointer<UInt64>, _ kind: UInt32) {
  switch kind {
  case 0:
    timerTick(currentCPU(frame), frame)
    write32(localAPIC + 0xb0, 0)
  case 1:
    // Returns only when no panic is behind the request.
    tarwinPanicStop(1, UnsafeRawPointer(frame))
    write32(localAPIC + 0xb0, 0)
  default:
    tarwinPanicStop(2, UnsafeRawPointer(frame))
  }
}
