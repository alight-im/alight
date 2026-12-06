// The live panic probe's machine: QEMU's RISC-V virt. Four harts running
// the probe in supervisor mode, the core-local interruptor behind the
// firmware of Boot.S (the supervisor timer, the stop request as the
// supervisor software interrupt, and the forced stop as a trap taken
// whatever the supervisor's interrupt enable says), the machine's time
// register as the clock, and a 6300ESB watchdog on the PCI bus, driven
// through a Watchdog Action Table as `ChipsetWatchdog` drives any
// chipset's. Boot.S beside this file is that firmware, the supervisor's
// interrupt frame and the register accessors.
//
// The probe is the machine's firmware, so what firmware does for a kernel
// is done here and is not kernel functionality: placing the watchdog's
// registers on the PCI bus and writing the Watchdog Action Table that
// describes it (QEMU supplies none).
import KCore
import TarwinPanic
import TarwinPanicEntry

@_extern(c, "probe_read8") func read8(_ address: UInt64) -> UInt32
@_extern(c, "probe_read16") func read16(_ address: UInt64) -> UInt32
@_extern(c, "probe_read32") func read32(_ address: UInt64) -> UInt32
@_extern(c, "probe_write8") func write8(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_write16") func write16(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_write32") func write32(_ address: UInt64, _ value: UInt32)
@_extern(c, "probe_counter") func counter() -> UInt64
@_extern(c, "probe_timer_arm") func timerArm(_ deadline: UInt64)
@_extern(c, "probe_post") func post(_ hart: UInt64, _ requests: UInt64)
@_extern(c, "probe_clear_software") func clearSoftwareInterrupt()
@_extern(c, "probe_enable_sources") func enableSources()
@_extern(c, "probe_mask_all") func maskAll()
@_extern(c, "probe_unmask") func unmaskInterrupts()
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

// The virt machine.
let cpuCount: UInt32 = 4
let ram: UInt64 = 0x8000_0000
let testDevice: UInt64 = 0x10_0000
/// The PCI host's configuration space; the watchdog is device 1 of bus 0.
let watchdogConfiguration: UInt64 = 0x3000_0000 + 1 << 15
/// Where this firmware places the watchdog's registers, in the host's
/// memory window.
let watchdogRegisters: UInt64 = 0x4000_0000
/// The time register counts at the rate the machine's device tree states.
func counterHertz() -> UInt64 { 10_000_000 }

let interruptCause: UInt64 = 1 << 63
let stopCause = interruptCause | 1
let timerCause = interruptCause | 5
/// The cause Boot.S gives a forced stop.
let forcedStopCause = interruptCause | 32
let timerInterruptNumber: UInt64 = 5

/// The interrupt frame of Boot.S: the program counter, x1-x31, sstatus and
/// scause.
let registerBytes: UInt32 = 34 * 8
let framePC = 0
let frameSP = 2
let frameFP = 8
/// The register `probe_stall` marks (s1), and its mark.
let frameMark = 9
let stallMark: UInt64 = 0x5441_5257_4e49_0002
let forcedStopName: StaticString = "pseudo-NMI"
let frameLayout: FrameRecordLayout = .belowFramePointer

// MARK: What firmware does

/// Place the watchdog's registers and let it answer there.
func prepareMachine() {
  guard read32(watchdogConfiguration) == 0x25ab_8086 else { fail(130) }
  write32(watchdogConfiguration + 0x10, UInt32(watchdogRegisters))
  write16(watchdogConfiguration + 4, read16(watchdogConfiguration + 4) | 2)
  guard read16(watchdogConfiguration + 4) & 2 != 0 else { fail(131) }
}

// MARK: Interrupts

func enableInterruptController() {}
func enableInterruptsOnThisCPU(_ cpu: UInt32) { enableSources() }

/// An interrupt a tick from now; each one sets the next.
func startTimer() { timerArm(counter() + counterHertz() / (second / tick)) }

/// The maskable stop request goes to every other hart.
func requestStop(_ cpu: UInt32) {
  var other: UInt32 = 0
  while other < cpuCount {
    if other != cpu { post(UInt64(other), 1) }
    other += 1
  }
}
func forceStop(_ cpu: UInt32) { post(UInt64(cpu), 2) }
func resetMachine() { write32(testDevice, 0x7777) }

@_cdecl("probe_interrupt")
func interrupt(_ frame: UnsafePointer<UInt64>, _ cause: UInt64) {
  switch cause {
  case timerCause:
    startTimer()
    timerTick(currentCPU(frame), frame)
  case stopCause:
    clearSoftwareInterrupt()
    // Returns only when no panic is behind the request.
    tarwinPanicStop(1, UnsafeRawPointer(frame))
  case forcedStopCause:
    tarwinPanicStop(2, UnsafeRawPointer(frame))
  default:
    fail(140)
  }
}

// MARK: The watchdog

struct Registers: WatchdogRegisterIO {
  mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt32 {
    switch width {
    case 1: return read8(address)
    case 2: return read16(address)
    default: return read32(address)
    }
  }
  mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt32) {
    switch width {
    case 1: write8(address, value)
    case 2: write16(address, value)
    default: write32(address, value)
    }
  }
}

let actionTable = arena + 0x7000
let actionStorage = arena + 0x8000

/// The watchdog counts two stages one after the other, each from its own
/// preload register, and resets the machine when the second runs out. The
/// table loads both with the count, so one count is two of the device's
/// periods of 32,768 PCI clocks, which the table can only state as 2 ms.
let watchdogCountNanoseconds: UInt64 = 2 * 32768 * 30

/// How long after its last service the watchdog resets the machine: the
/// count the driver chose for the policy's timeout, at the length a count
/// has on this machine rather than the table's whole milliseconds.
var watchdogResetNanoseconds: UInt64 {
  let period: UInt64 = 2_000_000
  let timeout = WatchdogPolicy.standard.timeoutNanoseconds
  return (timeout + period - 1) / period * watchdogCountNanoseconds
}

/// Whether the watchdog still says so after it has reset the machine. The
/// 6300ESB keeps its timed-out bit across the reset until it is written
/// back.
let watchdogKeepsResetIndication = true

/// The Watchdog Action Table for the 6300ESB, as a firmware for a board
/// that carries one writes it. A register write is taken only after the
/// two unlock values have been written to the reload register, so every
/// action is that sequence and then its write. Returns the table's length.
func writeActionTable() -> Int {
  let preload1 = watchdogRegisters  // first stage
  let preload2 = watchdogRegisters + 4  // second stage
  let reload = watchdogRegisters + 0xc  // bit 8 reload, bit 9 timed out
  let configuration = watchdogConfiguration + 0x60  // bit 5: no reset
  let lock = watchdogConfiguration + 0x68  // bit 1: enabled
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
    _ action: UInt8, _ instruction: UInt8, bits: UInt8, shift: UInt8 = 0, _ address: UInt64,
    value: UInt32, mask: UInt32
  ) {
    let base = actionTable + UInt64(length)
    byte(base).pointee = action
    byte(base + 1).pointee = instruction
    byte(base + 4).pointee = 0  // system memory
    byte(base + 5).pointee = bits
    byte(base + 6).pointee = shift
    byte(base + 7).pointee = bits == 8 ? 1 : bits == 16 ? 2 : 3
    put32(length + 8, UInt32(truncatingIfNeeded: address))
    put32(length + 12, UInt32(truncatingIfNeeded: address >> 32))
    put32(length + 16, value)
    put32(length + 20, mask)
    length += 24
  }
  func unlock(_ action: UInt8) {
    entry(action, 0x02, bits: 16, reload, value: 0x80, mask: 0xffff)
    entry(action, 0x02, bits: 16, reload, value: 0x86, mask: 0xffff)
  }
  var index: UInt64 = 0
  while index < 0x400 {
    byte(actionTable + index).pointee = 0
    index += 1
  }
  // Instructions: 0 read and compare, 2 write a value, 3 write the count.
  unlock(0x01)
  entry(0x01, 0x02, bits: 16, reload, value: 0x100, mask: 0xffff)
  unlock(0x06)
  entry(0x06, 0x03, bits: 32, preload1, value: 0, mask: 0xf_ffff)
  unlock(0x06)
  entry(0x06, 0x03, bits: 32, preload2, value: 0, mask: 0xf_ffff)
  entry(0x09, 0x02, bits: 8, shift: 1, lock, value: 1, mask: 1)
  entry(0x0b, 0x02, bits: 8, shift: 1, lock, value: 0, mask: 1)
  // Expiry resets the machine, the count is the slow one, no interrupt
  // comes from the first stage.
  entry(0x11, 0x02, bits: 16, configuration, value: 0x0003, mask: 0xffff)
  entry(0x20, 0x00, bits: 16, shift: 9, reload, value: 1, mask: 1)
  unlock(0x21)
  entry(0x21, 0x02, bits: 16, reload, value: 0x200, mask: 0xffff)

  put32(0, 0x5441_4457)  // "WDAT"
  put32(4, UInt32(length))
  byte(actionTable + 8).pointee = 1
  put32(36, 0x20)
  put32(40, 0x0100_0000)  // PCI segment 0, bus 0, device 1, function 0
  put32(48, 2)  // milliseconds a count
  put32(52, 0xf_ffff)
  put32(56, 1)
  byte(actionTable + 60).pointee = 0x01  // enabled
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
    start: UnsafeMutablePointer<WatchdogInstruction>(bitPattern: UInt(actionStorage)), count: 32)
  switch ChipsetWatchdog.make(
    io: Registers(), storage: storage, length: length,
    byte: { byte(actionTable + UInt64($0)).pointee })
  {
  case .success(let watchdog): return watchdog
  case .failure: return nil
  }
}
func extendWatchdog() {
  write16(watchdogRegisters + 0xc, 0x80)
  write16(watchdogRegisters + 0xc, 0x86)
  write16(watchdogRegisters + 0xc, 0x100)
}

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
