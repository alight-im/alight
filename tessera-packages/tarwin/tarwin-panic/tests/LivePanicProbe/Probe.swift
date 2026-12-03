// Runs Tarwin's panic sequence, lockup detectors and hardware watchdog on a
// four-CPU machine with a real interrupt controller, timer and watchdog
// (QEMU's sbsa-ref), across warm resets, with the intervals of section 30.2
// and the train's watchdog policy.
//
// The panic runs through the linked kernel's entries (`TarwinPanicEntry`):
// this file defines the `tarwin_panic_platform_*` symbols for the machine,
// its interrupt handler calls `tarwinPanic` and `tarwin_panic_stop`, and the
// stack protector's runtime (tarwin-security) reaches
// `tarwin_stack_check_failed` through `__stack_chk_fail`.
//
// The machine is booted five times; a ledger in RAM that survives the warm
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
//   3. That record is checked. Then CPU 1 writes past a buffer in a frame
//      compiled with the stack protector: the frame's guard check fails
//      before it returns, and the failure is a memory-corruption panic
//      raised by running code, not from an interrupt.
//   4. That record is checked. Then every CPU stops with interrupts masked:
//      nothing can detect it, nothing services the watchdog, and the
//      watchdog resets the machine.
//   5. No panic record exists and the reset came one watchdog timeout after
//      the last service.
//
// What stands in for the rest of the kernel: each CPU's loop is its
// "scheduler" (it stamps the heartbeat and counts a dispatch per pass), CPU
// 0's loop is also the watchdog thread and the logger and trace services
// (it takes whatever the kernel log ring and the per-CPU trace rings hold),
// and the stack guard is drawn from the counter (the machine has no entropy
// source). The kernel log and the trace rings are tarwin-trace's own: each
// scheduling pass and each timer interrupt is a trace event, and a record's
// log and trace tails are read from those rings on the stopped machine.
// A failed check prints `FAIL <n>` and exits nonzero.
import KCore
import ProtectedFrame
import TarwinPanic
import TarwinPanicEntry
import TarwinSecurity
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
  /// Write past a stack buffer in a protected frame.
  case overrun = 4
}

struct Machine: ~Copyable {
  let detector: LockupDetector
  let log: KernelLog
  let trace: KernelTraceRings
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
/// The panic's cause as one kernel log record, the last of a record's log
/// tail. It is composed beside the log ring, so the record holds the cause
/// whether or not the ring could take another entry.
var causeRecord: UnsafeMutablePointer<UInt8> {
  UnsafeMutablePointer<UInt8>(bitPattern: UInt(arena + 0x6000)).unsafelyUnwrapped
}
let logStorage = arena + 0x10_0000
let traceStorage = arena + 0x20_0000
let ringRecords: UInt64 = 64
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

/// The section 35 diagnostic a panic code names, through its spelling.
func diagnostic(_ code: PanicCode) -> TarwinDiagnostic? {
  var low: UInt64 = 0
  var high: UInt64 = 0
  code.spell { index, value in
    if index < 8 { low |= UInt64(value) << UInt64(index * 8) } else {
      high |= UInt64(value) << UInt64((index - 8) * 8)
    }
  }
  return parseTarwinDiagnosticCode(
    length: 12,
    byte: { UInt8(truncatingIfNeeded: $0 < 8 ? low >> ($0 * 8) : high >> (($0 - 8) * 8)) })
}

/// The stopped machine as the record writer reads it: the entries' capture
/// area, the kernel log's tail followed by the cause's record, and the
/// trace rings' tail.
///
/// A CPU stopped inside a log write or a trace emission (the panicking CPU's
/// interrupt can arrive there) has begun to overwrite the oldest record of a
/// full ring without publishing the new one. That record is neither the old
/// one nor the new one, so a tail as long as its ring is taken without its
/// oldest log record, or its oldest trace row.
struct Snapshots: PanicSnapshots {
  let ringLogBytes: UInt64
  let logSkipped: UInt64
  let trace: KernelTraceTail
  let traceSkipped: UInt64
  init() {
    let logBytes = machine.pointee.log.tailBytes
    logSkipped =
      logBytes == machine.pointee.log.capacity * KernelLogWireLayout.recordBytes
      ? KernelLogWireLayout.recordBytes : 0
    ringLogBytes = logBytes - logSkipped
    trace = machine.pointee.trace.tail()
    let row = machine.pointee.trace.cpuCount * PanicTraceTailLayout.itemBytes
    traceSkipped = trace.byteCount == machine.pointee.trace.capacity * row ? row : 0
  }

  var cpuCount: UInt32 { withPanicState { _, area in area.cpuCount } ?? 0 }
  func registerByteCount(cpu: UInt32) -> UInt32 {
    withPanicState { _, area in area.recordRegisterByteCount(cpu: cpu) } ?? 0
  }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    withPanicState { _, area in area.recordRegisterByte(cpu: cpu, offset: offset) } ?? 0
  }
  func frameCount(cpu: UInt32) -> UInt16 {
    withPanicState { _, area in UInt16(area.frameCount(cpu: cpu)) } ?? 0
  }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 {
    withPanicState { _, area in area.frame(cpu: cpu, index: UInt32(index)) } ?? 0
  }
  var logBytes: UInt64 { ringLogBytes + KernelLogWireLayout.recordBytes }
  var traceBytes: UInt64 { trace.byteCount - traceSkipped }
  func logByte(_ offset: UInt64) -> UInt8 {
    if offset < ringLogBytes { return machine.pointee.log.tailByte(logSkipped + offset) }
    let within = offset - ringLogBytes
    return within < KernelLogWireLayout.recordBytes ? causeRecord[Int(within)] : 0
  }
  func traceByte(_ offset: UInt64) -> UInt8 { trace.byte(traceSkipped + offset) }
}

// What the panic entries link against (`TarwinPanicEntry`).

@_cdecl("tarwin_panic_platform_cpu")
func platformCPU() -> UInt32 { UInt32((stackPointer() - stacksBase()) / 65536) }
@_cdecl("tarwin_panic_platform_mask_interrupts")
func platformMaskInterrupts() { maskAll() }
@_cdecl("tarwin_panic_platform_monotonic_now")
func platformMonotonicNow() -> UInt64 { now() }
@_cdecl("tarwin_panic_platform_relax")
func platformRelax() { relax() }
@_cdecl("tarwin_panic_platform_is_online")
func platformIsOnline(_ cpu: UInt32) -> Bool { cpu < cpuCount }

/// Registers and backtrace of the calling CPU: from the interrupted context
/// its handler saved, or, for a panic raised by running code, from the CPU
/// as it is here.
@_cdecl("tarwin_panic_platform_capture")
func platformCapture(_ cpu: UInt32, _ context: UnsafeRawPointer?) {
  if let context {
    capture(cpu, context.assumingMemoryBound(to: UInt64.self))
  } else {
    withUnsafeTemporaryAllocation(of: UInt64.self, capacity: Int(registerBytes / 8)) { frame in
      let registers = frame.baseAddress.unsafelyUnwrapped
      snapshot(registers)
      capture(cpu, registers)
    }
  }
}
func capture(_ cpu: UInt32, _ frame: UnsafePointer<UInt64>) {
  var offset: UInt32 = 0
  while offset < registerBytes {
    let value = frame[Int(offset / 8)]
    _ = tarwinPanicCaptureRegisterByte(
      cpu, offset, UInt8(truncatingIfNeeded: value >> UInt64(offset % 8 * 8)))
    offset += 1
  }
  guard let stack = stackBounds(cpu) else { return }
  _ = walkFrames(
    pc: frame[32], framePointer: frame[29], stack: stack, layout: .atFramePointer,
    limit: Int(frameLimit), read: { word($0).pointee },
    emit: { tarwinPanicCaptureFrame(cpu, $0) })
}

@_cdecl("tarwin_panic_platform_extend_watchdog")
func platformExtendWatchdog() { write32(watchdogRefresh, 0) }

@_cdecl("tarwin_panic_platform_publish")
func platformPublish(_ cause: UnsafePointer<UInt8>, _ count: Int) {
  guard let decoded = PanicCauseEncoding.decode(byteCount: count, { cause[$0] }) else { return }
  // What a reader of the log sees: the code, the program counter and the
  // address. A log ring that is full, or that this CPU was writing when it
  // failed, loses it.
  if let code = diagnostic(decoded.cause.code),
    let report = TarwinDiagnosticReport(
      code, subject: decoded.cause.pc, detail: decoded.cause.address)
  {
    _ = machine.pointee.log.report(
      report, cpu: UInt64(platformCPU()), at: { decoded.time })
  }
}

/// Composes the log record that ends the panic record's log tail: the whole
/// encoded cause, as a `.panic` record at the panic's time. It is written
/// beside the ring, not into it, so a full ring or one this CPU was writing
/// cannot lose it; and once the other CPUs have stopped, since nothing but
/// the record needs it.
func composeCauseRecord(_ cause: UnsafePointer<UInt8>, _ count: Int, time: UInt64) -> Bool {
  guard var writer = KernelLogProducer(capacity: ringRecords) else { return false }
  let result = writer.recordBytes(
    .panic, .fault, filter: KernelLogFilter(defaultLevel: .trace),
    monotonic: { time }, length: UInt64(count), readByte: { cause[Int($0)] },
    tail: { 0 }, writeByte: { _, index, value in causeRecord[Int(index)] = value },
    publish: { _ in })
  if case .stored = result { return true }
  return false
}

@_cdecl("tarwin_panic_platform_request_stop")
func platformRequestStop(_ cpu: UInt32) { sendSGI(1 << 40 | stopInterrupt << 24) }
@_cdecl("tarwin_panic_platform_force_stop")
func platformForceStop(_ cpu: UInt32) { sendSGI(nmiInterrupt << 24 | 1 << UInt64(cpu)) }

@_cdecl("tarwin_panic_platform_write_record")
func platformWriteRecord(_ cause: UnsafePointer<UInt8>, _ count: Int) -> UInt8 {
  guard let decoded = PanicCauseEncoding.decode(byteCount: count, { cause[$0] }),
    let diagnostic = diagnostic(decoded.cause.code),
    composeCauseRecord(cause, count, time: decoded.time)
  else { return 0 }
  let result = capturePanic(
    diagnostic, Snapshots(), capacity: recordCapacity,
    put: { byte(recordRegion + $0).pointee = $1 }, persist: {}, mirrorCommitted: { _ in false })
  switch result {
  case .unavailable: return 0
  case .ramOnly: return 1
  case .ramAndFirmware: return 2
  }
}

@_cdecl("tarwin_panic_platform_write_kernel_dump")
func platformWriteKernelDump() -> Bool { false }
@_cdecl("tarwin_panic_platform_reset")
func platformReset() { write32(embeddedController, 2) }
@_cdecl("tarwin_panic_platform_halt")
func platformHalt() { park() }

// MARK: Interrupts

@_cdecl("probe_interrupt")
func interrupt(_ frame: UnsafePointer<UInt64>) {
  let cpu = currentCPU(frame)
  let id = acknowledge() & 0xff_ffff
  switch id {
  case timerInterrupt:
    timerArm(counterHertz() / (second / tick))
    let time = now()
    _ = machine.pointee.trace.emit(
      .interrupt, cpu: UInt64(cpu), at: { time }, event: { .interrupt(number: id, phase: .entry) })
    if case .panic(let report) = machine.pointee.detector.timerInterrupt(cpu: cpu, now: time) {
      tarwinPanic(report.cause, context: UnsafeRawPointer(frame))
    }
    endInterrupt(id)
  case stopInterrupt, nmiInterrupt:
    // Returns only when no panic is behind the request.
    tarwinPanicStop(id == stopInterrupt ? 1 : 2, UnsafeRawPointer(frame))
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
  let cause = checkPanicRecord(
    .lockupDetected, owner: observer, forced: kind == .hard ? stalled : nil,
    unscheduled: kind == .soft ? stalled : nil, base: base)
  let expected = PanicCause.lockup(
    kind, cpu: stalled, detectedBy: observer, stalledNanoseconds: cause.detail)
  require(cause == expected, base + 5)
  return cause.detail
}

/// Check the record the previous boot left and collect it: its section 35
/// code, and every CPU accounted for the way it was stopped (`owner` ran the
/// panic, `forced` answered only the pseudo-NMI from inside its stall, the
/// rest took the stop interrupt), the log tail and the trace tail
/// (`unscheduled` took interrupts without scheduling). Returns the cause the
/// record's log holds.
func checkPanicRecord(
  _ code: TarwinDiagnostic, owner: UInt32, forced: UInt32?, unscheduled: UInt32? = nil,
  base: UInt64
) -> PanicCause {
  let get: (UInt64) -> UInt8 = { byte(recordRegion + $0).pointee }
  let length = panicSize(recordCapacity, get)
  require(length > 0, base + 1)
  require(panicRecordCause(recordCapacity, get) == code, base + 2)

  // The log tail, newest entry last: what the kernel log ring held (the
  // boot's entry, then the panic's report), then the whole cause.
  guard let (log, logLength) = section(3, 0, length: length) else { fail(base + 3) }
  func logByte(_ offset: UInt64) -> UInt8 { byte(recordRegion + log + offset).pointee }
  guard let last = panicLogTailEntry(length: logLength, fromNewest: 0, byte: logByte),
    last.category == .panic,
    let decoded = PanicCauseEncoding.decode(byteCount: Int(last.length), { last.bytes[$0] })
  else { fail(base + 4) }
  require(logLength == 3 * KernelLogWireLayout.recordBytes, base + 70)
  require(last.monotonicNanos == decoded.time, base + 71)
  guard let report = panicLogTailEntry(length: logLength, fromNewest: 1, byte: logByte)?
    .diagnosticReport
  else { fail(base + 72) }
  require(
    report.diagnostic == code && report.subject == decoded.cause.pc
      && report.detail == decoded.cause.address, base + 73)
  guard let booted = panicLogTailEntry(length: logLength, fromNewest: 2, byte: logByte),
    booted.category == .boot, booted.monotonicNanos < decoded.time
  else { fail(base + 74) }

  // The trace tail: every CPU's ring had wrapped, so there is a row per
  // ring record but the oldest, each row one item per CPU. The service had
  // taken almost all of them before the panic; they are in the tail all the
  // same.
  guard let (trace, traceLength) = section(4, 0, length: length) else { fail(base + 75) }
  func traceByte(_ offset: UInt64) -> UInt8 { byte(recordRegion + trace + offset).pointee }
  require(
    traceLength == (ringRecords - 1) * UInt64(cpuCount) * PanicTraceTailLayout.itemBytes,
    base + 76)
  var newest = InlineArray<4, UInt64>(repeating: 0)
  var switches = InlineArray<4, UInt64>(repeating: 0)
  var traced: UInt32 = 0
  while traced < cpuCount {
    var age: UInt64 = 0
    var later: UInt64 = .max
    while age < ringRecords - 1 {
      guard
        let item = panicTraceTailItem(
          length: traceLength, fromNewest: age * UInt64(cpuCount) + UInt64(cpuCount - 1 - traced),
          byte: traceByte), item.cpu == traced
      else { fail(base + 77) }
      // A ring's times never go backwards.
      require(item.record.monotonicNanos <= later, base + 78)
      later = item.record.monotonicNanos
      if age == 0 { newest[Int(traced)] = later }
      switch item.record.kind {
      case .contextSwitch:
        require(item.record.subject == UInt64(traced) + 1, base + 79)
        switches[Int(traced)] += 1
      case .interrupt: require(item.record.subject == timerInterrupt, base + 80)
      default: fail(base + 81)
      }
      age += 1
    }
    traced += 1
  }
  require(newest[Int(owner)] <= decoded.time, base + 82)
  traced = 0
  while traced < cpuCount {
    if traced == forced {
      // Its last event is its last interrupt before the stall: the trace
      // shows the silence the detector measured.
      require(
        newest[Int(traced)] + LockupThresholds.specified.hardNanoseconds
          <= newest[Int(owner)] + 4 * tick, base + 83)
    } else {
      // Every other CPU was running when the panic began, and went on until
      // the stop request reached it: its trace does not end before the
      // owner's does.
      require(newest[Int(traced)] + 4 * tick >= newest[Int(owner)], base + 84)
    }
    // A CPU that takes interrupts without scheduling has only interrupts
    // left in its ring; every other CPU was dispatching until it stopped.
    require((switches[Int(traced)] == 0) == (traced == unscheduled), base + 85)
    traced += 1
  }

  var cpu: UInt32 = 0
  while cpu < cpuCount {
    guard let (registers, registersLength) = section(1, cpu, length: length),
      let (frames, framesLength) = section(2, cpu, length: length)
    else { fail(base + 6) }
    require(registersLength == UInt64(4 + 1 + registerBytes), base + 7)
    let status = byte(recordRegion + registers + 4).pointee
    let source: PanicStopSource
    if cpu == owner {
      source = .panicking
    } else if cpu == forced {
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
    if cpu == forced {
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
  return decoded.cause
}

// MARK: CPUs

/// The logger and trace services: take everything the kernel published, so
/// no ring fills.
func serviceRings() {
  guard let log = KernelLogRingView(mapping: machine.pointee.log.ringRegion) else { fail(120) }
  log.releaseTail(log.head())
  var cpu: UInt64 = 0
  while cpu < UInt64(cpuCount) {
    guard let region = machine.pointee.trace.ringRegion(cpu: cpu),
      let ring = KernelTraceRingView(mapping: region)
    else { fail(121) }
    ring.releaseTail(ring.head())
    cpu += 1
  }
}

func runCPU(_ cpu: UInt32) {
  while true {
    switch machine.pointee.command(cpu) {
    case .schedule:
      let time = now()
      machine.pointee.detector.noteScheduled(cpu: cpu, now: time)
      _ = machine.pointee.dispatches.wrappingAddRelease(1)
      // The pass is a dispatch: the idle thread gives way to the CPU's own.
      _ = machine.pointee.trace.emit(
        .contextSwitch, cpu: UInt64(cpu), at: { time },
        event: { .contextSwitch(previousThread: 0, nextThread: UInt64(cpu) + 1) })
    case .stall: stall()
    case .spin: break
    case .overrun:
      // Eight bytes past the frame's 64-byte buffer. The frame's guard
      // check fails before it returns; coming back here would mean the
      // overrun went unnoticed.
      _ = protectedFrame(72)
      fail(110)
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
    let cause = checkPanicRecord(.kernelMemoryCorruption, owner: 1, forced: nil, base: 400)
    require(cause == .stackGuard(cpu: 1), 405)
    say("stack guard: CPU 1's overrun frame panicked before returning; record survived the reset\n")
  case 5:
    // The last boot stopped scheduling. It left no record, and it ended one
    // watchdog timeout after the last service.
    require(panicSize(recordCapacity, { byte(recordRegion + $0).pointee }) == 0, 501)
    let lastService = word(ledger + 16).pointee
    let timeout = WatchdogPolicy.standard.timeoutNanoseconds
    require(bootTime >= lastService &+ timeout && bootTime < lastService &+ timeout + second, 502)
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

  // The kernel's stack guard, before any protected frame runs. A frame
  // that stays inside its buffer returns.
  require(
    installKernelStackGuard(drawEntropy: { counter() &* 0x9e37_79b9_7f4a_7c15 ^ bootTime }), 114)
  require(kernelStackGuardStorage != 0, 115)
  require(protectedFrame(64) == 0x41, 116)

  // The machine's shared state, in pinned memory: the panic entries' state
  // and capture area, and the lockup detector.
  guard
    let bytes = panicEntryBytesRequired(
      cpuCount: cpuCount, registerCapacity: registerBytes, frameCapacity: frameLimit),
    bytes <= 0x3000,
    installPanicEntry(
      storage: UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(bitPattern: UInt(arena + 0x1000)), count: bytes),
      cpuCount: cpuCount, registerCapacity: registerBytes, frameCapacity: frameLimit,
      image: .release),
    let detector = LockupDetector(
      slots: UnsafeMutableBufferPointer(
        start: UnsafeMutablePointer<LockupSlot>(bitPattern: UInt(arena + 0x4000)),
        count: Int(cpuCount)),
      bitmap: UnsafeMutableBufferPointer(
        start: UnsafeMutablePointer<KernelAtomicUInt64>(bitPattern: UInt(arena + 0x5000)),
        count: LockupDetector.bitmapWords(cpuCount: cpuCount)),
      cpuCount: cpuCount, image: .release)
  else { fail(102) }
  // The kernel log and the per-CPU trace rings, with the two event classes
  // this kernel has turned on.
  guard let logBytes = KernelLog.storageBytes(capacity: ringRecords),
    let traceBytes = KernelTraceRings.storageBytes(
      cpus: UInt64(cpuCount), capacity: ringRecords),
    logBytes <= traceStorage - logStorage, traceBytes <= ledger - traceStorage,
    let log = KernelLog(
      storage: UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(bitPattern: UInt(logStorage)), count: Int(logBytes)),
      capacity: ringRecords, filter: KernelLogFilter(defaultLevel: .info)),
    let trace = KernelTraceRings(
      storage: UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(bitPattern: UInt(traceStorage)), count: Int(traceBytes)),
      cpus: UInt64(cpuCount), capacity: ringRecords)
  else { fail(117) }
  machine.initialize(to: Machine(detector: detector, log: log, trace: trace))
  require(
    machine.pointee.trace.gate.set(.contextSwitch, enabled: true)
      && machine.pointee.trace.gate.set(.interrupt, enabled: true), 118)
  require(
    machine.pointee.log.log(.boot, .notice, cpu: 0, at: { bootTime }, "live panic probe")
      == .stored, 119)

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
    serviceRings()
    let time = now()
    let dispatches = machine.pointee.dispatches.loadAcquire()
    let outcome = withPanicState { panic, _ in
      servicer.service(now: time, dispatches: dispatches, panic: panic)
    }
    switch outcome {
    case nil: fail(113)
    case .serviced:
      services += 1
      lastService = time
    case .failed: fail(106)
    case .notDue, .noSchedulingProgress, .inactive: break
    }
    if let since = staged {
      // The failure must end this boot well before this.
      require(time - since < 40 * second, 107)
      if stage == 4 && machine.pointee.online.loadAcquire() == 1 {
        // Every other CPU has stopped; this one, which runs the watchdog
        // thread, is the last. From here nothing runs that could notice.
        setLedger(stage: 5, time: lastService)
        hang()
      }
    } else if time - phaseStart >= healthy {
      let interval = WatchdogPolicy.standard.serviceIntervalNanoseconds
      require(services + 1 >= healthy / interval && services <= healthy / interval + 1, 108)
      require(!tarwinPanicInProgress(), 109)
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
      case 3:
        setLedger(stage: 4, time: time)
        machine.pointee.setCommand(1, .overrun)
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
