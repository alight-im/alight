// Low-power idle on the three QEMU machines, for the power cases: a Boot
// clock that keeps counting while the machine idles, one wake alarm on the
// boot processor, the processor's own wait-for-interrupt state, and parking
// the other processors in that state until an inter-processor interrupt
// resumes them.
//
// The guest never takes an interrupt as an exception on aarch64 or rv64: the
// wait returns when an enabled interrupt is pending, and the processor that
// woke reads which one from the interrupt controller. x64 has no such wait,
// so there the interrupt is taken by a vector that returns at once and the
// processor reads the local APIC's in-service register afterwards.

import KCore
import _Volatile

@_silgen_name("guest_idle_wait") private func idleWait()

/// `value × multiplier ÷ divisor` without a wide product, for divisors and
/// multipliers below 2^32.
private func scale(_ value: UInt64, _ multiplier: UInt64, _ divisor: UInt64) -> UInt64 {
  (value / divisor) &* multiplier &+ (value % divisor) &* multiplier / divisor
}

#if arch(arm64)
  @_silgen_name("guest_counter") private func counter() -> UInt64
  @_silgen_name("guest_counter_frequency") private func counterFrequency() -> UInt64
  @_silgen_name("guest_wake_timer_set") private func wakeTimerSet(_ compare: UInt64)
  @_silgen_name("guest_wake_timer_off") private func wakeTimerOff()
  @_silgen_name("guest_interrupt_interface_enable") private func interfaceEnable()
  @_silgen_name("guest_interrupt_take") private func interruptTake() -> UInt64
  @_silgen_name("guest_interrupt_end") private func interruptEnd(_ interrupt: UInt64)
  @_silgen_name("guest_interrupt_send") private func interruptSend(_ target: UInt64)
  @_silgen_name("guest_processor_affinity") private func processorAffinity() -> UInt64

  // The `virt` machine's GICv3.
  private let distributor: UInt = 0x0800_0000
  private let redistributors: UInt = 0x080a_0000
  /// The EL2 physical timer's private interrupt.
  private let wakeTimerInterrupt: UInt64 = 26
  /// The software-generated interrupt that resumes a parked processor.
  private let resumeInterrupt: UInt64 = 0

  nonisolated(unsafe) private var frequency: UInt64 = 0

  /// Wakes this processor's redistributor, enables `interrupt` there as a
  /// group 1 interrupt and turns the CPU interface on.
  private func interruptControllerEnable(_ interrupt: UInt64) -> Bool {
    let affinity = processorAffinity()
    let own = UInt32(truncatingIfNeeded: (affinity >> 32 & 0xff) << 24 | affinity & 0xff_ffff)
    var frame = redistributors
    var remaining = 512
    while true {
      let type = mmioRead32(frame &+ 8)
      if mmioRead32(frame &+ 12) == own { break }
      // The last frame of the region says so.
      if type & (1 << 4) != 0 || remaining == 0 { return false }
      frame &+= type & (1 << 1) != 0 ? 0x4_0000 : 0x2_0000
      remaining &-= 1
    }
    // Affinity routing and group 1, on a distributor with one security state.
    mmioWrite32(distributor, mmioRead32(distributor) | 0x12)
    mmioWrite32(frame &+ 0x14, mmioRead32(frame &+ 0x14) & ~2)
    var spins = 10_000_000
    while mmioRead32(frame &+ 0x14) & 4 != 0 {
      if spins == 0 { return false }
      spins &-= 1
    }
    let privateFrame = frame &+ 0x1_0000
    mmioWrite32(privateFrame &+ 0x80, mmioRead32(privateFrame &+ 0x80) | 1 << UInt32(interrupt))
    mmioWrite8(privateFrame &+ 0x400 &+ UInt(interrupt), 0x80)
    mmioWrite32(privateFrame &+ 0x100, 1 << UInt32(interrupt))
    interfaceEnable()
    return true
  }

  /// Acknowledges and ends whatever is pending, and says whether it was
  /// `interrupt`. `quiet` runs between the two for the wanted interrupt, to
  /// lower a level-sensitive line before it is ended.
  private func interruptConsume(_ interrupt: UInt64, quiet: () -> Void) -> Bool {
    let taken = interruptTake() & 0xff_ffff
    guard taken < 1020 else { return false }
    if taken == interrupt { quiet() }
    interruptEnd(taken)
    return taken == interrupt
  }

  private func bootPrepare() -> Bool {
    frequency = counterFrequency()
    guard frequency != 0, frequency < 1 << 32 else { return false }
    wakeTimerOff()
    return interruptControllerEnable(wakeTimerInterrupt)
  }

  public func guestBootNanoseconds() -> UInt64 { scale(counter(), 1_000_000_000, frequency) }

  public func guestWakeAlarmProgram(atBoot instant: UInt64) {
    wakeTimerSet(scale(instant, frequency, 1_000_000_000) &+ 1)
  }

  public func guestWakeAlarmTake() -> Bool {
    interruptConsume(wakeTimerInterrupt) { wakeTimerOff() }
  }

  public func guestWakeAlarmCancel() {
    // The line is level-sensitive: with the timer off nothing stays pending.
    wakeTimerOff()
  }

  private func secondaryPrepare() -> Bool { interruptControllerEnable(resumeInterrupt) }

  private func secondaryDrain() { _ = interruptConsume(resumeInterrupt) {} }

  private func resume(_ processor: UInt64) {
    // Affinity levels 1 to 3 in place, level 0 as a bit of the target list.
    let upper = (processor >> 8 & 0xff) << 16 | (processor >> 16 & 0xff) << 32
    interruptSend(upper | (processor >> 32 & 0xff) << 48 | resumeInterrupt << 24 | 1 << (processor & 0xf))
  }
#elseif arch(riscv64)
  @_silgen_name("guest_sbi")
  private func sbi(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ function: UInt64, _ ext: UInt64) -> Int64
  @_silgen_name("guest_counter") private func counter() -> UInt64
  @_silgen_name("guest_interrupt_enable_set") private func interruptEnableSet(_ bits: UInt64)
  @_silgen_name("guest_interrupt_enable_clear") private func interruptEnableClear(_ bits: UInt64)
  @_silgen_name("guest_interrupt_pending") private func interruptPending() -> UInt64
  @_silgen_name("guest_interrupt_pending_clear") private func interruptPendingClear(_ bits: UInt64)

  private let supervisorSoftware: UInt64 = 1 << 1
  private let supervisorTimer: UInt64 = 1 << 5
  private let timeExtension: UInt64 = 0x5449_4d45
  private let interruptExtension: UInt64 = 0x73_5049

  nonisolated(unsafe) private var frequency: UInt64 = 0

  private func bootPrepare() -> Bool {
    guard let cell = deviceTreeCell(guestDeviceTree, named: "timebase-frequency"), cell != 0
    else { return false }
    frequency = UInt64(cell)
    // The firmware must hold the timer: without it nothing ends the idle.
    return sbi(.max, 0, 0, 0, timeExtension) == 0
  }

  public func guestBootNanoseconds() -> UInt64 { scale(counter(), 1_000_000_000, frequency) }

  public func guestWakeAlarmProgram(atBoot instant: UInt64) {
    _ = sbi(scale(instant, frequency, 1_000_000_000) &+ 1, 0, 0, 0, timeExtension)
    interruptEnableSet(supervisorTimer)
  }

  public func guestWakeAlarmTake() -> Bool {
    guard interruptPending() & supervisorTimer != 0 else { return false }
    guestWakeAlarmCancel()
    return true
  }

  public func guestWakeAlarmCancel() {
    // A compare value never reached clears the pending timer interrupt.
    _ = sbi(.max, 0, 0, 0, timeExtension)
    interruptEnableClear(supervisorTimer)
  }

  private func secondaryPrepare() -> Bool {
    interruptEnableSet(supervisorSoftware)
    return true
  }

  private func secondaryDrain() {
    if interruptPending() & supervisorSoftware != 0 { interruptPendingClear(supervisorSoftware) }
  }

  private func resume(_ processor: UInt64) {
    _ = sbi(1, processor, 0, 0, interruptExtension)
  }
#elseif arch(x86_64)
  @_silgen_name("guest_wake_vector") nonisolated(unsafe) private var wakeVector: UInt8
  @_silgen_name("guest_idt") nonisolated(unsafe) private var interruptTable: UInt8
  @_silgen_name("guest_out8") private func out8(_ port: UInt32, _ value: UInt32)

  private let apic: UInt = 0xfee0_0000
  private let hpet: UInt = 0xfed0_0000
  private let wakeTimerVector: UInt32 = 0xe0
  private let resumeVector: UInt32 = 0xe1
  private let spuriousVector: UInt32 = 0xff

  /// HPET counter period in femtoseconds, and the local APIC timer's rate as
  /// `timerTicks` per `timerSpan` nanoseconds.
  nonisolated(unsafe) private var period: UInt64 = 0
  nonisolated(unsafe) private var timerTicks: UInt64 = 0
  nonisolated(unsafe) private var timerSpan: UInt64 = 0

  private func apicRead(_ offset: UInt) -> UInt32 { mmioRead32(apic &+ offset) }
  private func apicWrite(_ offset: UInt, _ value: UInt32) { mmioWrite32(apic &+ offset, value) }

  private func bit(_ register: UInt, _ vector: UInt32) -> Bool {
    apicRead(register &+ UInt(vector / 32) &* 0x10) & 1 << (vector % 32) != 0
  }

  /// Ends `vector` when this processor has taken it.
  private func consume(_ vector: UInt32) -> Bool {
    guard bit(0x100, vector) else { return false }  // in service
    apicWrite(0xb0, 0)
    return true
  }

  private func localEnable() {
    apicWrite(0x80, 0)  // admit every priority
    apicWrite(0xf0, 0x100 | spuriousVector)
  }

  private func gate(_ vector: UInt32) {
    let handler = withUnsafeMutablePointer(to: &wakeVector) { UInt64(UInt(bitPattern: $0)) }
    let entry =
      withUnsafeMutablePointer(to: &interruptTable) { UInt(bitPattern: $0) } &+ UInt(vector) &* 16
    mmioWrite32(entry, UInt32(handler & 0xffff) | 8 << 16)
    mmioWrite32(entry &+ 4, 0x8e00 | UInt32(handler >> 16 & 0xffff) << 16)
    mmioWrite32(entry &+ 8, UInt32(truncatingIfNeeded: handler >> 32))
    mmioWrite32(entry &+ 12, 0)
  }

  private func bootPrepare() -> Bool {
    let capabilities = mmioRead32(hpet)
    period = UInt64(mmioRead32(hpet &+ 4))
    // No timer block answers with all ones; the period is at most 100 ns.
    guard capabilities != .max, capabilities & (1 << 13) != 0, period != 0,
      period <= 100_000_000
    else { return false }
    mmioWrite32(hpet &+ 0x10, mmioRead32(hpet &+ 0x10) | 1)
    // The legacy interrupt controllers come out of reset delivering the
    // interval timer on an exception's vector: only the local APIC's
    // interrupts may end a halt here.
    out8(0x21, 0xff)
    out8(0xa1, 0xff)
    gate(wakeTimerVector)
    gate(resumeVector)
    gate(spuriousVector)
    localEnable()
    // The local APIC timer's rate is not described anywhere the guest can
    // read, so measure it against the HPET with the timer's interrupt masked.
    apicWrite(0x3e0, 0xb)  // divide by one
    apicWrite(0x320, 1 << 16 | wakeTimerVector)
    let begin = guestBootNanoseconds()
    apicWrite(0x380, .max)
    var now = begin
    while now &- begin < 5_000_000 { now = guestBootNanoseconds() }
    timerTicks = UInt64(UInt32.max &- apicRead(0x390))
    timerSpan = now &- begin
    apicWrite(0x380, 0)
    return timerTicks != 0 && timerTicks < 1 << 32
  }

  public func guestBootNanoseconds() -> UInt64 {
    let ticks = VolatileMappedRegister<UInt64>(unsafeBitPattern: hpet &+ 0xf0).load()
    return ticks &* (period / 1_000_000) &+ scale(ticks, period % 1_000_000, 1_000_000)
  }

  public func guestWakeAlarmProgram(atBoot instant: UInt64) {
    let now = guestBootNanoseconds()
    var ticks: UInt64 = 1
    if instant > now {
      // One more tick than the interval holds, so the alarm is never early.
      let wanted = scale(instant &- now, timerTicks, timerSpan) &+ 2
      ticks = wanted < UInt64(UInt32.max) ? wanted : UInt64(UInt32.max)
    }
    apicWrite(0x320, wakeTimerVector)  // one-shot, unmasked
    apicWrite(0x380, UInt32(ticks))
  }

  public func guestWakeAlarmTake() -> Bool {
    guard consume(wakeTimerVector) else { return false }
    apicWrite(0x380, 0)
    return true
  }

  public func guestWakeAlarmCancel() {
    apicWrite(0x380, 0)
    apicWrite(0x320, 1 << 16 | wakeTimerVector)
    // An expiry that raced the stop is still requested: take it and end it.
    while bit(0x200, wakeTimerVector) {
      idleWait()
      _ = consume(wakeTimerVector)
    }
    _ = consume(wakeTimerVector)
  }

  private func secondaryPrepare() -> Bool {
    localEnable()
    return true
  }

  private func secondaryDrain() { _ = consume(resumeVector) }

  private func resume(_ processor: UInt64) {
    apicWrite(0x310, UInt32(truncatingIfNeeded: processor) << 24)
    apicWrite(0x300, resumeVector)
    while apicRead(0x300) & (1 << 12) != 0 { guestRelax() }
  }
#endif

// MARK: - The boot processor

nonisolated(unsafe) private var prepared = false

/// Readies the Boot clock and the wake alarm on the calling processor, which
/// becomes the one that idles last and wakes first. False when the machine
/// lacks what either needs.
public func guestLowPowerPrepare() -> Bool {
  if !prepared { prepared = bootPrepare() }
  return prepared
}

/// One wait in the processor's low-power state. It returns for any enabled
/// interrupt, so the caller checks what woke it.
public func guestIdleWait() { idleWait() }

// MARK: - The other processors

private let parkRequested = KernelAtomicUInt32(0)
private let parked = KernelAtomicUInt32(0)

/// Where a started processor with no work parks when asked. It stays in the
/// low-power wait until the request is withdrawn, however often it is woken.
func secondaryParkPoint(_ ready: inout Bool) {
  guard parkRequested.loadAcquire() != 0 else { return }
  if !ready {
    guard secondaryPrepare() else { return }
    ready = true
  }
  _ = parked.wrappingAddRelease(1)
  while parkRequested.loadAcquire() != 0 {
    idleWait()
    secondaryDrain()
  }
  _ = parked.wrappingAddRelease(.max)
}

/// Processors now parked in the low-power wait.
public func guestParkedProcessors() -> Int { Int(parked.loadAcquire()) }

/// Parks every started processor but the caller. False leaves all of them
/// running: a processor that could not park was busy or cannot be woken.
public func guestParkProcessors() -> Bool {
  let wanted = UInt32(startedProcessors.count)
  parkRequested.storeRelease(1)
  var spins = 100_000_000
  while parked.loadAcquire() != wanted {
    if spins == 0 {
      guestResumeProcessors()
      return false
    }
    spins &-= 1
    guestRelax()
  }
  return true
}

/// Resumes the parked processors and returns when all of them are running.
public func guestResumeProcessors() {
  parkRequested.storeRelease(0)
  while parked.loadAcquire() != 0 {
    for processor in startedProcessors { resume(processor) }
    var spins = 100_000
    while parked.loadAcquire() != 0, spins != 0 {
      spins &-= 1
      guestRelax()
    }
  }
}
