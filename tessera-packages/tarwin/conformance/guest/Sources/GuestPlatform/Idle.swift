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

  // The `virt` machine's PL031 real-time clock: a device whose match
  // interrupt is a shared peripheral interrupt of the distributor.
  private let alarmDevice: UInt = 0x0901_0000
  private let alarmInterrupt: UInt = 34

  private func devicePrepare() -> Bool {
    // The PrimeCell identification of a PL031.
    guard mmioRead32(alarmDevice &+ 0xfe0) & 0xff == 0x31,
      mmioRead32(alarmDevice &+ 0xfe4) & 0xff == 0x10
    else { return false }
    mmioWrite32(alarmDevice &+ 0x0c, 1)  // counting
    guestWakeDeviceQuiet()
    let word = alarmInterrupt / 32 &* 4
    let bit: UInt32 = 1 << UInt32(alarmInterrupt % 32)
    mmioWrite32(distributor &+ 0x180 &+ word, bit)
    mmioWrite32(distributor &+ 0x80 &+ word, mmioRead32(distributor &+ 0x80 &+ word) | bit)
    mmioWrite8(distributor &+ 0x400 &+ alarmInterrupt, 0x80)
    // Level-sensitive, delivered to this processor.
    let configuration = distributor &+ 0xc00 &+ alarmInterrupt / 16 &* 4
    mmioWrite32(
      configuration, mmioRead32(configuration) & ~(2 << UInt32(alarmInterrupt % 16 &* 2)))
    let affinity = processorAffinity() & 0xff_00ff_ffff
    mmioWrite32(distributor &+ 0x6000 &+ alarmInterrupt &* 8, UInt32(truncatingIfNeeded: affinity))
    mmioWrite32(
      distributor &+ 0x6004 &+ alarmInterrupt &* 8, UInt32(truncatingIfNeeded: affinity >> 32))
    return true
  }

  public func guestWakeDeviceAlarm(after interval: UInt64) -> UInt64 {
    guestWakeDeviceQuiet()
    // The clock matches whole seconds, and the current second may be about
    // to end: one more second keeps the match from coming early.
    var seconds: UInt64 = 0
    if interval != 0 { seconds = (interval &+ 999_999_999) / 1_000_000_000 &+ 1 }
    let now = guestBootNanoseconds()
    mmioWrite32(alarmDevice &+ 4, mmioRead32(alarmDevice) &+ UInt32(truncatingIfNeeded: seconds))
    mmioWrite32(alarmDevice &+ 0x10, 1)
    return now &+ seconds &* 1_000_000_000
  }

  public func guestWakeDeviceRaised() -> Bool { mmioRead32(alarmDevice &+ 0x14) & 1 != 0 }

  public func guestWakeDeviceQuiet() {
    mmioWrite32(alarmDevice &+ 0x10, 0)
    mmioWrite32(alarmDevice &+ 0x1c, 1)
  }

  public func guestWakeDeviceLineEnable() {
    mmioWrite32(
      distributor &+ 0x100 &+ alarmInterrupt / 32 &* 4, 1 << UInt32(alarmInterrupt % 32))
  }

  public func guestWakeDeviceLineDisable() {
    mmioWrite32(
      distributor &+ 0x180 &+ alarmInterrupt / 32 &* 4, 1 << UInt32(alarmInterrupt % 32))
  }

  public func guestWakeInterruptTake() -> GuestWakeInterrupt {
    let taken = interruptTake() & 0xff_ffff
    guard taken < 1020 else { return .none }
    var what = GuestWakeInterrupt.other
    // Both lines are level-sensitive: lower them before ending the interrupt.
    if taken == wakeTimerInterrupt {
      wakeTimerOff()
      what = .timer
    } else if taken == UInt64(alarmInterrupt) {
      guestWakeDeviceQuiet()
      what = .device
    }
    interruptEnd(taken)
    return what
  }

  @_silgen_name("guest_psci")
  private func psci(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

  // PSCI 0.2 and later always have CPU_SUSPEND; from 1.0 PSCI_FEATURES says
  // which power-state format it takes. State 0 is a standby state in both.
  private func firmwareIdleState() -> GuestFirmwareIdle? {
    let version = Int32(truncatingIfNeeded: psci(0x8400_0000, 0, 0, 0))
    guard version >= 2 else { return nil }
    guard version >= 0x1_0000 else { return GuestFirmwareIdle(parameter: 0, extendedFormat: false) }
    let features = Int32(truncatingIfNeeded: psci(0x8400_000a, 0xc400_0001, 0, 0))
    guard features >= 0 else { return nil }
    return GuestFirmwareIdle(parameter: 0, extendedFormat: features & 2 != 0)
  }

  private func firmwareIdleWait(_ parameter: UInt32) -> Bool {
    Int32(truncatingIfNeeded: psci(0xc400_0001, UInt64(parameter), 0, 0)) == 0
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

  // The `virt` machine's Goldfish real-time clock: a device whose alarm is
  // an external interrupt through the platform-level interrupt controller.
  private let alarmDevice: UInt = 0x10_1000
  private let controller: UInt = 0x0c00_0000
  private let alarmInterrupt: UInt = 11
  private let supervisorExternal: UInt64 = 1 << 9

  nonisolated(unsafe) private var alarmProgrammed = false

  /// The boot hart's supervisor context of the interrupt controller.
  private var controllerContext: UInt { bootProcessorIdentifier &* 2 &+ 1 }
  private var lineEnableWord: UInt {
    controller &+ 0x2000 &+ controllerContext &* 0x80 &+ alarmInterrupt / 32 &* 4
  }
  private var claimRegister: UInt { controller &+ 0x20_0004 &+ controllerContext &* 0x1000 }
  private var lineBit: UInt32 { 1 << UInt32(alarmInterrupt % 32) }

  private func devicePrepare() -> Bool {
    // A clock that reads zero is not there.
    guard mmioRead32(alarmDevice) | mmioRead32(alarmDevice &+ 4) != 0 else { return false }
    mmioWrite32(lineEnableWord, mmioRead32(lineEnableWord) & ~lineBit)
    mmioWrite32(controller &+ alarmInterrupt &* 4, 1)
    mmioWrite32(claimRegister &- 4, 0)  // admit every priority
    guestWakeDeviceQuiet()
    return true
  }

  public func guestWakeDeviceAlarm(after interval: UInt64) -> UInt64 {
    guestWakeDeviceQuiet()
    let now = guestBootNanoseconds()
    // Reading the low word latches the high one.
    let low = UInt64(mmioRead32(alarmDevice))
    let alarm = (UInt64(mmioRead32(alarmDevice &+ 4)) << 32 | low) &+ interval
    mmioWrite32(alarmDevice &+ 0x10, 1)
    alarmProgrammed = true
    // Writing the low word sets the alarm.
    mmioWrite32(alarmDevice &+ 0x0c, UInt32(truncatingIfNeeded: alarm >> 32))
    mmioWrite32(alarmDevice &+ 0x08, UInt32(truncatingIfNeeded: alarm))
    return now &+ interval
  }

  /// The alarm has gone off when one was set and none is running any more.
  public func guestWakeDeviceRaised() -> Bool {
    alarmProgrammed && mmioRead32(alarmDevice &+ 0x18) == 0
  }

  private func deviceLower() {
    mmioWrite32(alarmDevice &+ 0x10, 0)
    mmioWrite32(alarmDevice &+ 0x14, 1)
    mmioWrite32(alarmDevice &+ 0x1c, 1)
    alarmProgrammed = false
  }

  public func guestWakeDeviceQuiet() {
    deviceLower()
    // A controller that latched the line while it was not enabled still
    // holds the interrupt: claim it so a later enable starts clean.
    let pending = controller &+ 0x1000 &+ alarmInterrupt / 32 &* 4
    guard mmioRead32(pending) & lineBit != 0 else { return }
    let enabled = mmioRead32(lineEnableWord)
    mmioWrite32(lineEnableWord, enabled | lineBit)
    let claimed = mmioRead32(claimRegister)
    if claimed != 0 { mmioWrite32(claimRegister, claimed) }
    mmioWrite32(lineEnableWord, enabled)
  }

  public func guestWakeDeviceLineEnable() {
    mmioWrite32(lineEnableWord, mmioRead32(lineEnableWord) | lineBit)
    lineReevaluate()
    interruptEnableSet(supervisorExternal)
  }

  public func guestWakeDeviceLineDisable() {
    interruptEnableClear(supervisorExternal)
    mmioWrite32(lineEnableWord, mmioRead32(lineEnableWord) & ~lineBit)
    lineReevaluate()
  }

  /// Makes the controller decide the context's external interrupt again.
  /// A line that is already pending when its enable bit changes must reach
  /// the processor at once; QEMU's controller before 7.0 only looks again
  /// when a priority or threshold is written, so the threshold is written
  /// with the value it has.
  private func lineReevaluate() {
    mmioWrite32(claimRegister &- 4, mmioRead32(claimRegister &- 4))
  }

  public func guestWakeInterruptTake() -> GuestWakeInterrupt {
    let pending = interruptPending()
    if pending & supervisorTimer != 0 {
      guestWakeAlarmCancel()
      return .timer
    }
    guard pending & supervisorExternal != 0 else { return .none }
    let claimed = mmioRead32(claimRegister)
    guard claimed != 0 else { return .none }
    // The line is level-sensitive: lower it before completing the claim.
    if claimed == UInt32(alarmInterrupt) { deviceLower() }
    mmioWrite32(claimRegister, claimed)
    return claimed == UInt32(alarmInterrupt) ? .device : .other
  }

  @_silgen_name("guest_sbi_value")
  private func sbiValue(_ a: UInt64, _ function: UInt64, _ ext: UInt64) -> Int64

  // Hart suspend is in the hart state management extension from SBI 0.3.
  // Type 0 is the default retentive suspend.
  private func firmwareIdleState() -> GuestFirmwareIdle? {
    let version = sbiValue(0, 0, 0x10)
    guard version >= 0, version & 0x7fff_ffff >= 3, sbiValue(0x48_534d, 3, 0x10) > 0 else {
      return nil
    }
    return GuestFirmwareIdle(parameter: 0, extendedFormat: false)
  }

  private func firmwareIdleWait(_ parameter: UInt32) -> Bool {
    sbi(UInt64(parameter), 0, 0, 3, 0x48_534d) == 0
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

  // The second comparator of the machine's timer block, as a device: its
  // interrupt is a level-triggered line into the I/O APIC, on whichever input
  // the block says it can drive.
  private let inputController: UInt = 0xfec0_0000
  private let deviceVector: UInt32 = 0xe2
  private let comparator: UInt = hpet &+ 0x120
  private let comparatorStatus: UInt32 = 1 << 1

  nonisolated(unsafe) private var deviceInput: UInt32 = 0

  private func inputRead(_ index: UInt32) -> UInt32 {
    mmioWrite32(inputController, index)
    return mmioRead32(inputController &+ 0x10)
  }

  private func inputWrite(_ index: UInt32, _ value: UInt32) {
    mmioWrite32(inputController, index)
    mmioWrite32(inputController &+ 0x10, value)
  }

  /// The comparator's configuration: level-triggered, on the chosen input.
  private var comparatorRoute: UInt32 { 1 << 1 | deviceInput << 9 }

  private func devicePrepare() -> Bool {
    guard mmioRead32(hpet) >> 8 & 0x1f >= 1 else { return false }
    // Inputs 16 and up belong to no legacy device.
    let routes = mmioRead32(comparator &+ 4)
    let inputs = inputRead(1) >> 16 & 0xff
    var input: UInt32 = 16
    while input < 32, routes & 1 << input == 0 || input > inputs { input &+= 1 }
    guard input < 32 else { return false }
    deviceInput = input
    gate(deviceVector)
    guestWakeDeviceQuiet()
    inputWrite(0x11 &+ input &* 2, apicRead(0x20) & 0xff00_0000)
    inputWrite(0x10 &+ input &* 2, 1 << 16 | 1 << 15 | deviceVector)
    return true
  }

  public func guestWakeDeviceAlarm(after interval: UInt64) -> UInt64 {
    let counter = VolatileMappedRegister<UInt64>(unsafeBitPattern: hpet &+ 0xf0)
    // The comparator matches on equality only, so it has to be ahead of the
    // counter when it is enabled: the shortest lead stands in for "at once",
    // and a lead the counter overtook before the enable is doubled and set
    // again.
    var lead = interval < 50_000 ? 50_000 : interval
    while true {
      guestWakeDeviceQuiet()
      let now = guestBootNanoseconds()
      // One more tick than the lead holds, so the match is never early.
      let match = counter.load() &+ scale(lead, 1_000_000, period) &+ 1
      mmioWrite32(comparator &+ 8, UInt32(truncatingIfNeeded: match))
      mmioWrite32(comparator &+ 12, UInt32(truncatingIfNeeded: match >> 32))
      mmioWrite32(comparator, comparatorRoute | 1 << 2)
      if counter.load() < match || guestWakeDeviceRaised() { return now &+ lead }
      lead &*= 2
    }
  }

  public func guestWakeDeviceRaised() -> Bool { mmioRead32(hpet &+ 0x20) & comparatorStatus != 0 }

  public func guestWakeDeviceQuiet() {
    mmioWrite32(hpet &+ 0x20, comparatorStatus)
    mmioWrite32(comparator, comparatorRoute)
    mmioWrite32(hpet &+ 0x20, comparatorStatus)
  }

  public func guestWakeDeviceLineEnable() {
    inputWrite(0x10 &+ deviceInput &* 2, 1 << 15 | deviceVector)
  }

  public func guestWakeDeviceLineDisable() {
    inputWrite(0x10 &+ deviceInput &* 2, 1 << 16 | 1 << 15 | deviceVector)
    // A request that reached the local APIC before the mask is still there:
    // take it and end it.
    while bit(0x200, deviceVector) {
      idleWait()
      _ = consume(deviceVector)
    }
    _ = consume(deviceVector)
  }

  public func guestWakeInterruptTake() -> GuestWakeInterrupt {
    let serviced = bit(0x100, deviceVector) || bit(0x100, wakeTimerVector)
    if !serviced, bit(0x200, deviceVector) || bit(0x200, wakeTimerVector) {
      // Requested and not yet taken: the processor takes it in the window.
      idleWait()
    }
    if bit(0x100, deviceVector) {
      // The line is level-triggered: lower it before ending the interrupt.
      guestWakeDeviceQuiet()
      apicWrite(0xb0, 0)
      return .device
    }
    if consume(wakeTimerVector) {
      apicWrite(0x380, 0)
      return .timer
    }
    return .none
  }

  // The machine's firmware offers no idle state; HLT is the only one.
  private func firmwareIdleState() -> GuestFirmwareIdle? { nil }

  private func firmwareIdleWait(_ parameter: UInt32) -> Bool { false }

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

/// What ended a low-power wait on the boot processor.
public enum GuestWakeInterrupt: Equatable {
  /// Nothing the processor can name.
  case none
  /// The wake timer.
  case timer
  /// The wake-capable device's interrupt line.
  case device
  /// Some other interrupt, taken and ended.
  case other
}

nonisolated(unsafe) private var prepared = false
nonisolated(unsafe) private var devicePrepared = false

/// Readies the machine's wake-capable device, an alarm whose interrupt
/// reaches the boot processor through the interrupt controller like any
/// device's: the PL031 clock through the GICv3 on aarch64, the Goldfish clock
/// through the PLIC on rv64, the timer block's second comparator through the
/// I/O APIC on x64. Its line stays disabled at the controller until
/// `guestWakeDeviceLineEnable`. False when the machine has no such device.
///
/// `guestWakeDeviceAlarm(after:)` makes the device raise its line no earlier
/// than the interval from now (at once for zero) and returns the Boot time by
/// which it will have; `guestWakeDeviceRaised` says whether it has, without
/// the processor taking anything; `guestWakeDeviceQuiet` lowers the line.
/// `guestWakeInterruptTake` takes and ends whatever interrupt is pending on
/// the calling processor and names it.
public func guestWakeDevicePrepare() -> Bool {
  guard guestLowPowerPrepare() else { return false }
  if !devicePrepared { devicePrepared = devicePrepare() }
  return devicePrepared
}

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

/// An idle state the machine's firmware enters for a processor: the
/// parameter of PSCI `CPU_SUSPEND` on aarch64 (and whether power states use
/// the extended format), the suspend type of SBI `hart_suspend` on rv64.
public struct GuestFirmwareIdle {
  public let parameter: UInt32
  public let extendedFormat: Bool
}

/// The firmware's retention idle state, or nil on a machine whose firmware
/// has none.
public func guestFirmwareIdle() -> GuestFirmwareIdle? { firmwareIdleState() }

/// One wait in a firmware idle state. Like `guestIdleWait` it returns for any
/// enabled interrupt. False when firmware refused the state.
public func guestFirmwareIdleWait(_ parameter: UInt32) -> Bool { firmwareIdleWait(parameter) }

// MARK: - The other processors

/// The firmware idle state parked processors wait in, plus one; zero for the
/// processor's own wait.
private let parkState = KernelAtomicUInt32(0)
private let parkRefusals = KernelAtomicUInt32(0)

/// Chooses the state processors park in from now on: a firmware idle state's
/// parameter, or nil for the processor's own wait.
public func guestParkState(firmware parameter: UInt32?) {
  parkState.storeRelease(parameter.map { $0 &+ 1 } ?? 0)
}

/// Waits by parked processors that firmware refused.
public func guestParkRefusals() -> Int { Int(parkRefusals.loadAcquire()) }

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
    let state = parkState.loadAcquire()
    if state == 0 {
      idleWait()
    } else if !firmwareIdleWait(state &- 1) {
      _ = parkRefusals.wrappingAddRelease(1)
      idleWait()
    }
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
