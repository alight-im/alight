// Runs Tarwin's panic sequence, lockup detectors and hardware watchdog on a
// four-CPU machine with a real interrupt controller, timer and watchdog
// (QEMU's sbsa-ref), across warm resets, with the intervals of section 30.2
// and the train's watchdog policy.
//
// The machine is booted four times; a ledger in RAM that survives the warm
// resets says which boot this is.
//
//   1. Every CPU schedules for 60 s, twice the watchdog's timeout: the
//      watchdog thread's services reach the device and no detector fires.
//      Then CPU 2 stops taking interrupts. Its neighbour's timer interrupt
//      finds the hard lockup, panics, stops the others (CPU 2 only by
//      pseudo-NMI), writes the section 28.4 record and resets the machine.
//   2. The record is found, validated and read back, then collected. CPU 3
//      stops scheduling but keeps taking interrupts: its own timer interrupt
//      finds the soft lockup and panics.
//   3. That record is checked. Then every CPU stops with interrupts masked:
//      nothing can detect it, nothing services the watchdog, and the
//      watchdog resets the machine.
//   4. No panic record exists and the reset came one watchdog timeout after
//      the last service.
//
// What stands in for the rest of the kernel: each CPU's loop is its
// "scheduler" (it stamps the heartbeat and counts a dispatch per pass), CPU
// 0's loop is also the watchdog thread, and the log tail holds only the
// encoded panic cause. A failed check prints `FAIL <n>` and exits nonzero.
import KCore
import TarwinPanic
import TarwinTrace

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

// The sbsa-ref machine.
let cpuCount: UInt32 = 4
let distributor: UInt64 = 0x4006_0000
let redistributors: UInt64 = 0x4008_0000
let embeddedController: UInt64 = 0x5000_0000
let watchdogRefresh: UInt64 = 0x5001_0000
let watchdogControl: UInt64 = 0x5001_1000
let ram: UInt64 = 0x100_0000_0000

// RAM the image does not occupy. The arena is rebuilt on every boot; the
// ledger and the panic record region are what a warm reset must preserve.
let arena = ram + 0x100_0000
let ledger = ram + 0x200_0000
let recordRegion = ram + 0x300_0000
let recordCapacity: UInt64 = 1 << 20

let stopInterrupt: UInt64 = 1
let nmiInterrupt: UInt64 = 2
let timerInterrupt: UInt64 = 29
let normalPriority: UInt32 = 0xa0
let nmiPriority: UInt32 = 0x20
/// Admits every priority in use.
let openMask: UInt64 = 0xf0

let registerBytes: UInt32 = 34 * 8
let frameLimit: UInt32 = 32
let second: UInt64 = 1_000_000_000
let tick: UInt64 = 10_000_000

enum Command: UInt32 {
  case schedule = 0
  /// Stop taking interrupts (all but the pseudo-NMI).
  case stall = 1
  /// Take interrupts but never schedule.
  case spin = 2
  /// Stop with every interrupt masked.
  case hang = 3
}

struct Machine: ~Copyable {
  let panic = PanicState()
  let area: PanicCaptureArea
  let detector: LockupDetector
  let dispatches = KernelAtomicUInt64(0)
  let online = KernelAtomicUInt32(0)
  let command0 = KernelAtomicUInt32(0)
  let command1 = KernelAtomicUInt32(0)
  let command2 = KernelAtomicUInt32(0)
  let command3 = KernelAtomicUInt32(0)

  borrowing func setCommand(_ cpu: UInt32, _ command: Command) {
    switch cpu {
    case 0: command0.storeRelease(command.rawValue)
    case 1: command1.storeRelease(command.rawValue)
    case 2: command2.storeRelease(command.rawValue)
    default: command3.storeRelease(command.rawValue)
    }
  }
  borrowing func command(_ cpu: UInt32) -> Command {
    let raw: UInt32
    switch cpu {
    case 0: raw = command0.loadAcquire()
    case 1: raw = command1.loadAcquire()
    case 2: raw = command2.loadAcquire()
    default: raw = command3.loadAcquire()
    }
    return Command(rawValue: raw) ?? .schedule
  }
}

var machine: UnsafeMutablePointer<Machine> {
  UnsafeMutablePointer<Machine>(bitPattern: UInt(arena)).unsafelyUnwrapped
}
var logTail: UnsafeMutablePointer<UInt8> {
  UnsafeMutablePointer<UInt8>(bitPattern: UInt(arena + 0x6000)).unsafelyUnwrapped
}
func word(_ address: UInt64) -> UnsafeMutablePointer<UInt64> {
  UnsafeMutablePointer<UInt64>(bitPattern: UInt(address)).unsafelyUnwrapped
}
func byte(_ address: UInt64) -> UnsafeMutablePointer<UInt8> {
  UnsafeMutablePointer<UInt8>(bitPattern: UInt(address)).unsafelyUnwrapped
}

// MARK: Output

func say(_ text: StaticString) {
  var index = 0
  while index < text.utf8CodeUnitCount {
    putc(text.utf8Start[index])
    index += 1
  }
}
func say(_ value: UInt64) {
  var divisor: UInt64 = 10_000_000_000_000_000_000
  var started = false
  while divisor > 0 {
    let digit = value / divisor % 10
    if digit != 0 || started || divisor == 1 {
      putc(UInt8(48 + digit))
      started = true
    }
    divisor /= 10
  }
}
func fail(_ number: UInt64) -> Never {
  maskAll()
  say("FAIL ")
  say(number)
  say("\n")
  exit(1)
  while true { park() }
}
func require(_ condition: Bool, _ number: UInt64) {
  if !condition { fail(number) }
}

// MARK: Time

/// Monotonic nanoseconds, read from the counter.
func now() -> UInt64 {
  let ticks = counter()
  let hertz = counterHertz()
  return ticks / hertz * second + ticks % hertz * second / hertz
}

// MARK: The ledger

let ledgerMagic: UInt64 = 0x5457_504e_4c44_4752
func ledgerStage() -> UInt64 {
  let stage = word(ledger + 8).pointee
  guard word(ledger).pointee == ledgerMagic, word(ledger + 24).pointee == ~stage else { return 1 }
  return stage
}
func setLedger(stage: UInt64, time: UInt64) {
  word(ledger).pointee = ledgerMagic
  word(ledger + 16).pointee = time
  word(ledger + 8).pointee = stage
  word(ledger + 24).pointee = ~stage
}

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
  write32(sgi + 0x100, 1 << stopInterrupt | 1 << nmiInterrupt | 1 << timerInterrupt)
  interfaceEnable(openMask)
}

// MARK: Watchdog registers

struct Registers: WatchdogRegisterIO {
  mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt32 { read32(address) }
  mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt32) {
    write32(address, value)
  }
}

// MARK: The panic platform

func stackBounds(_ cpu: UInt32) -> StackBounds? {
  let low = stacksBase() + UInt64(cpu) * 65536
  return StackBounds(low: low, high: low + 65536)
}

struct Snapshots: PanicSnapshots {
  var cpuCount: UInt32 { machine.pointee.area.cpuCount }
  func registerByteCount(cpu: UInt32) -> UInt32 {
    machine.pointee.area.recordRegisterByteCount(cpu: cpu)
  }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    machine.pointee.area.recordRegisterByte(cpu: cpu, offset: offset)
  }
  func frameCount(cpu: UInt32) -> UInt16 { UInt16(machine.pointee.area.frameCount(cpu: cpu)) }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 {
    machine.pointee.area.frame(cpu: cpu, index: UInt32(index))
  }
  var logBytes: UInt64 { UInt64(PanicCauseEncoding.byteCount) }
  var traceBytes: UInt64 { 0 }
  func logByte(_ offset: UInt64) -> UInt8 { logTail[Int(offset)] }
  func traceByte(_ offset: UInt64) -> UInt8 { 0 }
}

struct Platform: PanicPlatform {
  /// The interrupted context this CPU's handler saved.
  let frame: UnsafePointer<UInt64>

  mutating func maskInterrupts() { maskAll() }
  mutating func monotonicNow() -> UInt64 { now() }
  mutating func relax() { LivePanicProbe.relax() }
  func isOnline(_ cpu: UInt32) -> Bool { cpu < cpuCount }

  mutating func capture(cpu: UInt32, into area: borrowing PanicCaptureArea) {
    var offset: UInt32 = 0
    while offset < registerBytes {
      let value = frame[Int(offset / 8)]
      _ = area.putRegisterByte(
        cpu: cpu, offset: offset, UInt8(truncatingIfNeeded: value >> UInt64(offset % 8 * 8)))
      offset += 1
    }
    guard let stack = stackBounds(cpu) else { return }
    _ = walkFrames(
      pc: frame[32], framePointer: frame[29], stack: stack, layout: .atFramePointer,
      limit: Int(frameLimit), read: { word($0).pointee },
      emit: { area.appendFrame(cpu: cpu, $0) })
  }

  mutating func extendWatchdog() { write32(watchdogRefresh, 0) }

  mutating func publish(_ cause: PanicCause, time: UInt64) {
    PanicCauseEncoding.encode(cause, time: time) { logTail[$0] = $1 }
  }

  mutating func requestStop(excluding cpu: UInt32) { sendSGI(1 << 40 | stopInterrupt << 24) }
  mutating func forceStop(_ cpu: UInt32) { sendSGI(nmiInterrupt << 24 | 1 << UInt64(cpu)) }

  mutating func writeRecord(_ cause: PanicCause, from area: borrowing PanicCaptureArea)
    -> PanicRecordOutcome
  {
    var low: UInt64 = 0
    var high: UInt64 = 0
    cause.code.spell { index, value in
      if index < 8 { low |= UInt64(value) << UInt64(index * 8) } else {
        high |= UInt64(value) << UInt64((index - 8) * 8)
      }
    }
    guard
      let diagnostic = parseTarwinDiagnosticCode(
        length: 12,
        byte: { UInt8(truncatingIfNeeded: $0 < 8 ? low >> ($0 * 8) : high >> (($0 - 8) * 8)) })
    else { return .unavailable }
    let result = capturePanic(
      diagnostic, Snapshots(), capacity: recordCapacity,
      put: { byte(recordRegion + $0).pointee = $1 }, persist: {}, mirrorCommitted: { _ in false })
    switch result {
    case .unavailable: return .unavailable
    case .ramOnly: return .ramOnly
    case .ramAndFirmware: return .ramAndFirmware
    }
  }

  mutating func writeKernelDump() -> Bool { false }
  mutating func reset() { write32(embeddedController, 2) }
}

// MARK: Interrupts

@_cdecl("probe_interrupt")
func interrupt(_ frame: UnsafePointer<UInt64>) {
  let cpu = currentCPU(frame)
  let id = acknowledge() & 0xff_ffff
  var platform = Platform(frame: frame)
  switch id {
  case timerInterrupt:
    timerArm(counterHertz() / (second / tick))
    let time = now()
    if case .panic(let report) = machine.pointee.detector.timerInterrupt(cpu: cpu, now: time) {
      _ = machine.pointee.panic.run(
        report.cause, cpu: cpu, image: .release, area: machine.pointee.area, platform: &platform)
      park()
    }
    endInterrupt(id)
  case stopInterrupt, nmiInterrupt:
    if machine.pointee.panic.handleStop(
      cpu: cpu, source: id == stopInterrupt ? .interrupt : .nonMaskable,
      area: machine.pointee.area, platform: &platform)
    {
      park()
    }
    endInterrupt(id)
  default:
    break
  }
}

/// The CPU whose stack holds `frame`.
func currentCPU(_ frame: UnsafePointer<UInt64>) -> UInt32 {
  UInt32((UInt64(UInt(bitPattern: frame)) - stacksBase()) / 65536)
}

// MARK: Reading a record back

/// Offset and length of the payload of the `index`th section of `kind`.
func section(_ kind: UInt8, _ index: UInt32, length: UInt64) -> (UInt64, UInt64)? {
  var at = PanicLayout.header
  var seen: UInt32 = 0
  while at + 5 <= length {
    var size: UInt64 = 0
    var i: UInt64 = 0
    while i < 4 {
      size |= UInt64(byte(recordRegion + at + 1 + i).pointee) << (i * 8)
      i += 1
    }
    if byte(recordRegion + at).pointee == kind {
      if seen == index { return (at + 5, size) }
      seen += 1
    }
    at += 5 + size
  }
  return nil
}
func recordWord(_ offset: UInt64) -> UInt64 {
  var value: UInt64 = 0
  var i: UInt64 = 0
  while i < 8 {
    value |= UInt64(byte(recordRegion + offset + i).pointee) << (i * 8)
    i += 1
  }
  return value
}

/// Check the record the previous boot left: the lockup `kind` of `stalled`
/// found by `observer`, with every CPU accounted for the way it was stopped.
/// Returns the stall the detector measured.
func checkRecord(kind: LockupKind, stalled: UInt32, observer: UInt32, base: UInt64) -> UInt64 {
  let get: (UInt64) -> UInt8 = { byte(recordRegion + $0).pointee }
  let length = panicSize(recordCapacity, get)
  require(length > 0, base + 1)
  require(panicRecordCause(recordCapacity, get) == .lockupDetected, base + 2)

  guard let (log, logLength) = section(3, 0, length: length) else { fail(base + 3) }
  guard
    let decoded = PanicCauseEncoding.decode(
      byteCount: Int(logLength), { byte(recordRegion + log + UInt64($0)).pointee })
  else { fail(base + 4) }
  let expected = PanicCause.lockup(
    kind, cpu: stalled, detectedBy: observer, stalledNanoseconds: decoded.cause.detail)
  require(decoded.cause == expected, base + 5)

  var cpu: UInt32 = 0
  while cpu < cpuCount {
    guard let (registers, registersLength) = section(1, cpu, length: length),
      let (frames, framesLength) = section(2, cpu, length: length)
    else { fail(base + 6) }
    require(registersLength == UInt64(4 + 1 + registerBytes), base + 7)
    let status = byte(recordRegion + registers + 4).pointee
    let source: PanicStopSource
    if cpu == observer {
      source = .panicking
    } else if cpu == stalled && kind == .hard {
      source = .nonMaskable
    } else {
      source = .interrupt
    }
    require(status == source.rawValue, base + 10 + UInt64(cpu))
    // The stack pointer in the registers is inside that CPU's stack, and
    // the backtrace starts at the interrupted program counter.
    let sp = recordWord(registers + 5 + 31 * 8)
    guard let stack = stackBounds(cpu) else { fail(base + 8) }
    require(sp > stack.low && sp <= stack.high, base + 20 + UInt64(cpu))
    require(framesLength >= 4 + 8, base + 30 + UInt64(cpu))
    let pc = recordWord(registers + 5 + 32 * 8)
    require(recordWord(frames + 4) == pc, base + 40 + UInt64(cpu))
    if cpu == stalled && kind == .hard {
      // The CPU that had masked interrupts was caught inside its stall,
      // with the mark it left in x19, and its backtrace reaches its caller.
      require(pc >= stallStart() && pc < stallEnd(), base + 50)
      require(recordWord(registers + 5 + 19 * 8) == 0x5441_5257_4e49_0002, base + 51)
      require(framesLength >= 4 + 16, base + 52)
      let caller = recordWord(frames + 12)
      let inStall = caller >= stallStart() && caller < stallEnd()
      require(caller > ram && caller < stacksBase() && !inStall, base + 53)
    }
    cpu += 1
  }

  // Boot-time collection takes the record and clears the region.
  var archived: UInt64 = 0
  require(
    collectPanic(
      recordCapacity, get, beginArchive: { $0 == length },
      archiveByte: { _, _ in
        archived += 1
        return true
      }, finishArchive: { archived == length },
      { byte(recordRegion + $0).pointee = $1 }, {}), base + 60)
  require(panicSize(recordCapacity, get) == 0, base + 61)
  return decoded.cause.detail
}

// MARK: CPUs

func runCPU(_ cpu: UInt32) {
  while true {
    switch machine.pointee.command(cpu) {
    case .schedule:
      machine.pointee.detector.noteScheduled(cpu: cpu, now: now())
      _ = machine.pointee.dispatches.wrappingAddRelease(1)
    case .stall: stall()
    case .spin: break
    case .hang:
      _ = machine.pointee.online.wrappingSubAcqRel(1)
      hang()
    }
    if cpu == 0 { return }
    waitForInterrupt()
  }
}

func bringOnline(_ cpu: UInt32) {
  enableInterruptsOnThisCPU(cpu)
  machine.pointee.detector.cpuOnline(cpu, now: now())
  _ = machine.pointee.online.wrappingAddRelease(1)
  timerArm(counterHertz() / (second / tick))
  unmaskInterrupts()
}

@_cdecl("probe_secondary")
func secondary(_ cpu: UInt32) {
  bringOnline(cpu)
  runCPU(cpu)
}

@_cdecl("probe_primary")
func primary() {
  let bootTime = now()
  let stage = ledgerStage()

  // What the previous boot left, before anything is rebuilt.
  switch stage {
  case 2:
    let stalled = checkRecord(kind: .hard, stalled: 2, observer: 1, base: 200)
    let limit = LockupThresholds.specified.hardNanoseconds
    require(stalled >= limit && stalled < limit + 4 * tick, 290)
    say("hard lockup: CPU 2 stalled ")
    say(stalled / 1_000_000)
    say(" ms, found by CPU 1; stopped by pseudo-NMI; record survived the reset\n")
  case 3:
    let stalled = checkRecord(kind: .soft, stalled: 3, observer: 3, base: 300)
    let limit = LockupThresholds.specified.softNanoseconds
    require(stalled >= limit && stalled < limit + 4 * tick, 390)
    say("soft lockup: CPU 3 did not schedule for ")
    say(stalled / 1_000_000)
    say(" ms; record survived the reset\n")
  case 4:
    // The last boot stopped scheduling. It left no record, and it ended one
    // watchdog timeout after the last service.
    require(panicSize(recordCapacity, { byte(recordRegion + $0).pointee }) == 0, 401)
    let lastService = word(ledger + 16).pointee
    let timeout = WatchdogPolicy.standard.timeoutNanoseconds
    require(bootTime >= lastService &+ timeout && bootTime < lastService &+ timeout + second, 402)
    say("watchdog: machine reset ")
    say((bootTime - lastService) / 1_000_000)
    say(" ms after the last service, no panic record\n")
    setLedger(stage: 0, time: 0)
    say("TARWIN-PANIC-LIVE\n")
    exit(0)
    park()
  default:
    require(panicSize(recordCapacity, { byte(recordRegion + $0).pointee }) == 0, 101)
  }

  // The machine's shared state, in pinned memory.
  guard
    let capture = PanicCaptureArea.bytesRequired(
      cpuCount: cpuCount, registerCapacity: registerBytes, frameCapacity: frameLimit),
    let area = PanicCaptureArea(
      storage: UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(bitPattern: UInt(arena + 0x1000)), count: capture),
      cpuCount: cpuCount, registerCapacity: registerBytes, frameCapacity: frameLimit),
    let detector = LockupDetector(
      slots: UnsafeMutableBufferPointer(
        start: UnsafeMutablePointer<LockupSlot>(bitPattern: UInt(arena + 0x4000)),
        count: Int(cpuCount)),
      bitmap: UnsafeMutableBufferPointer(
        start: UnsafeMutablePointer<KernelAtomicUInt64>(bitPattern: UInt(arena + 0x5000)),
        count: LockupDetector.bitmapWords(cpuCount: cpuCount)),
      cpuCount: cpuCount, image: .release)
  else { fail(102) }
  machine.initialize(to: Machine(area: area, detector: detector))

  // Group 0 with affinity routing.
  write32(distributor, 1 << 4 | 1 << 5)
  write32(distributor, 1 << 4 | 1 << 5 | 1)

  guard
    let hardware = GenericWatchdog(
      io: Registers(), controlFrame: watchdogControl, refreshFrame: watchdogRefresh,
      counterHertz: UInt32(truncatingIfNeeded: counterHertz()))
  else { fail(103) }
  guard var servicer = WatchdogServicer(hardware: hardware) else { fail(104) }

  releaseSecondaries()
  bringOnline(0)
  while machine.pointee.online.loadAcquire() < cpuCount { relax() }
  require(servicer.arm(now: now(), dispatches: machine.pointee.dispatches.loadAcquire()), 105)

  // Healthy for `healthy`, then the failure this boot stages.
  let healthy = stage == 1 ? 60 * second : 2 * second
  let phaseStart = now()
  var services: UInt64 = 0
  var lastService = phaseStart
  var staged: UInt64? = nil
  while true {
    runCPU(0)
    let time = now()
    switch servicer.service(
      now: time, dispatches: machine.pointee.dispatches.loadAcquire(), panic: machine.pointee.panic)
    {
    case .serviced:
      services += 1
      lastService = time
    case .failed: fail(106)
    case .notDue, .noSchedulingProgress, .inactive: break
    }
    if let since = staged {
      // The failure must end this boot well before this.
      require(time - since < 40 * second, 107)
      if stage == 3 && machine.pointee.online.loadAcquire() == 1 {
        // Every other CPU has stopped; this one, which runs the watchdog
        // thread, is the last. From here nothing runs that could notice.
        setLedger(stage: 4, time: lastService)
        hang()
      }
    } else if time - phaseStart >= healthy {
      let interval = WatchdogPolicy.standard.serviceIntervalNanoseconds
      require(services + 1 >= healthy / interval && services <= healthy / interval + 1, 108)
      require(!machine.pointee.panic.isPanicking, 109)
      if stage == 1 {
        say("healthy for 60 s: ")
        say(services)
        say(" watchdog services, no lockup\n")
      }
      staged = time
      switch stage {
      case 1:
        setLedger(stage: 2, time: time)
        machine.pointee.setCommand(2, .stall)
      case 2:
        setLedger(stage: 3, time: time)
        machine.pointee.setCommand(3, .spin)
      default:
        var cpu: UInt32 = 1
        while cpu < cpuCount {
          machine.pointee.setCommand(cpu, .hang)
          cpu += 1
        }
      }
    }
    waitForInterrupt()
  }
}
