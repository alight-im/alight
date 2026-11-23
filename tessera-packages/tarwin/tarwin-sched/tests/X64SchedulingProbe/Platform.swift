// The x64 boundary of the scheduling probe
// (`../SchedulingProbe/Scenario.swift`): one CPU of QEMU's q35 machine, with
// the time-stamp counter and the local APIC in x2APIC mode, its timer in
// TSC-deadline mode, as the one-shot timer. The counter's rate is what the
// machine reports, corroborated against the power-management timer
// (`tarwin-time/tests/X64CounterRate.swift`).
//
// That timer exists only under hardware virtualization, where time is the
// host's and a busy host takes the processor away for milliseconds. The
// probe's clock therefore leaves out the time KVM reports as stolen from
// this CPU, so the figures are about the scheduler and not about the host.
import KCore
import TarwinArchX64
import TarwinSched
import TarwinTime

@_extern(c, "probe_unexpected") func reportUnexpected(_ vector: UInt64, _ rip: UInt64)
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_percpu_address") func perCPUAddress() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_thread_entry_address") func threadEntryAddress() -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_gdt_address") func gdtAddress() -> UInt64
@_extern(c, "probe_tss_address") func tssAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_pointer_address") func pointerAddress() -> UInt64
@_extern(c, "probe_steal_physical_address") func stealPhysicalAddress() -> UInt64
@_extern(c, "probe_stolen_ns") func stolenNS() -> UInt64
// TarwinTime's counter veneer (`tarwin-time/tools/X64Timer.swift`).
@_extern(c, "tarwin_x64_tsc_ticks") func rawTicks() -> UInt64

let passMessage: StaticString = "X64-SCHEDULING\n"
let timerVector: UInt8 = 0x40
let spuriousVector: UInt8 = 0xff
// KVM's paravirtual interface: the leaf "KVMKVMKVM" announces, its feature
// leaf, and the stolen-time feature and register.
let kvmFeatureLeaf: UInt32 = 0x4000_0001
let kvmStealTimeFeature: UInt32 = 1 << 5
let kvmStealTimeMSR: UInt32 = 0x4b56_4d03

/// The counter's corroborated rate, set once by `main` before any thread
/// exists.
nonisolated(unsafe) var counterHz: UInt64 = 0

/// The deadline the timer is armed for and what had been stolen when it was
/// armed. Written with interrupts masked.
nonisolated(unsafe) var armed: UInt64? = nil
nonisolated(unsafe) var armedStolen: UInt64 = 0

/// The time-stamp counter and, in its ticks, how much of it passed while the
/// host kept this CPU off the processor: a pair with no such pause between
/// its two halves.
func sample() -> (raw: UInt64, stolen: UInt64) {
  while true {
    let before = stolenNS()
    let raw = rawTicks()
    guard stolenNS() == before else { continue }
    guard let stolen = deadlineTicks(before, frequency: counterHz), stolen <= raw else {
      fail(0x1e)
    }
    return (raw, stolen)
  }
}

/// The probe's counter: the time-stamp counter less what the host took. It
/// advances only while this CPU runs or idles.
func platformCounterTicks() -> UInt64 {
  let now = sample()
  return now.raw - now.stolen
}

func platformCounterFrequency() -> UInt64 { counterHz }
func platformMaskInterrupts() -> UInt64 { x64MaskInterrupts() }
func platformRestoreInterrupts(_ mask: UInt64) { x64RestoreInterrupts(mask) }
func platformEnableInterrupts() { x64UnmaskInterrupts() }
func platformWaitForInterrupt() { x64WaitForInterrupt() }

/// The processor's timer compares against the time-stamp counter itself, so
/// the compare value is the probe's plus what has been stolen so far. Time
/// stolen later makes the timer fire early; `dispatch` arms it again.
func platformSetDeadline(_ deadline: UInt64?) -> Bool {
  armed = nil
  guard let deadline else { return setX64TscCompare(nil) }
  let now = sample()
  guard
    let target = unsafe clocks.pointee.compareValue(
      forMonotonic: deadline, counter: now.raw - now.stolen),
    target <= .max - now.stolen
  else {
    // A deadline the counter cannot express leaves the timer off.
    _ = setX64TscCompare(nil)
    return false
  }
  guard setX64TscCompare(target + now.stolen) else { return false }
  armed = deadline
  armedStolen = now.stolen
  return true
}

func platformPrepare(_ thread: UInt64) -> Bool {
  unsafe initializeX64MachineContext(
    storage: contextAddress(thread), stackTop: threadStackTop(thread),
    entry: threadEntryAddress(), argument: thread, shadowToken: 0)
}

func platformSwitch(from: UInt64, to: UInt64) {
  // Invariant: Boot.S reserves the task-state segment at this address.
  guard
    unsafe x64PublishThreadStack(
      top: stackTop(to), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tssAddress()))!)
  else { fail(0x1d) }
  unsafe switchX64MachineContext(save: contextAddress(from), restore: contextAddress(to))
}

// Invariant: `address` is an 8-byte-aligned block Boot.S reserves, or a trap
// frame the entry assembly made, and `offset` a word offset inside it.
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

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it silences the timer and asks for thread work.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  guard vector == UInt64(timerVector) else {
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
  x64EndOfInterrupt()
  // The timer fired on the time-stamp counter. If the host took time from
  // this CPU since it was armed, the probe's clock may not have reached the
  // deadline yet: that is not a timer interrupt of the machine under test.
  let now = sample()
  if let deadline = armed, now.stolen != armedStolen {
    guard let time = unsafe clocks.pointee.read(counter: now.raw - now.stolen) else { fail(0x1f) }
    if time.monotonic < deadline {
      guard platformSetDeadline(deadline) else { fail(0x20) }
      return
    }
  }
  armed = nil
  guard setX64TscCompare(nil) else { fail(0x20) }
  timerInterrupt()
  unsafe x64RequestThreadWork()
}

/// Runs on the interrupted thread's kernel stack with interrupts masked.
@_cdecl("tarwin_x64_thread_work")
func architectureThreadWork(_ frame: UInt64, _ vector: UInt64) {
  guard unsafe x64TakeThreadWork(), !x64InterruptsUnmasked() else { fail(0x21) }
  threadWork()
}

/// The boot thread: bring the CPU, its timer interrupt and its clock up,
/// then run the probe.
@_cdecl("probe_main")
func main() -> UInt64 {
  // This CPU's control block and descriptor tables.
  let perCPU = perCPUAddress()
  let tss = tssAddress()
  // Invariant: Boot.S reserves the 128-byte per-CPU block at this address.
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(perCPU)), count: 16)
  guard
    unsafe initializeX64PerCPUControlBlock(
      words, exceptionStackTop: exceptionStackTop(), syscallStackTop: bootStackTop(),
      speculation: .none),
    x64InstallPerCPUBase(perCPU, bytes: 128)
  else { return 0x01 }
  let exceptionTop = exceptionStackTop()
  guard
    x64WriteTSS(
      into: bytes(tss, 104), rsp0: bootStackTop(),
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
      tssSelector: X64GDTLayout.tssSelector),
    // Reloading GS with a selector cleared its base.
    x64InstallPerCPUBase(perCPU, bytes: 128)
  else { return 0x03 }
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
    unsafe x64PublishThreadStack(
      top: bootStackTop(), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 0x05 }

  // Section 5.1: x2APIC and TSC-deadline mode are mandatory. Nothing is
  // programmed on a CPU that lacks one of them.
  let features = cpuid(1, 0, 2)
  guard features & (1 << 21) != 0, features & (1 << 24) != 0 else { return 0x06 }
  // The rate is the machine's own report, held to a second reference.
  guard let reported = advertisedHz() else { return 0x07 }
  enablePowerTimer()
  var reference = PowerTimerClock()
  guard let rate = corroborate(reported, &reference) else { return 0x0b }
  counterHz = rate.frequency

  // The local APIC in x2APIC mode, its timer taking TSC deadlines.
  guard x64EnableX2APIC(),
    let timer = x64LVTimerEntry(vector: timerVector, mode: .tscDeadline, masked: false),
    // No I/O APIC interrupt is in use here, so nothing depends on whether
    // this APIC broadcasts its EOIs; not every model can suppress that.
    x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false)
  else { return 0x0c }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  x64WriteMSR(X64X2APICMSR.lvtTimer, timer)
  guard setX64TscCompare(nil) else { return 0x0d }

  // Under hardware virtualization the counter also runs while the host has
  // this CPU off the processor, which is not time the scheduler under test
  // had. KVM keeps a record of it for a guest that asks.
  guard cpuid(1, 0, 2) & (1 << 31) != 0, cpuid(0x4000_0000, 0, 0) >= kvmFeatureLeaf,
    cpuid(0x4000_0000, 0, 1) == 0x4b4d_564b, cpuid(0x4000_0000, 0, 2) == 0x564b_4d56,
    cpuid(0x4000_0000, 0, 3) == 0x4d, cpuid(kvmFeatureLeaf, 0, 0) & kvmStealTimeFeature != 0
  else { return 0x0e }
  x64WriteMSR(kvmStealTimeMSR, stealPhysicalAddress() | 1)
  return runProbe()
}
