// A small kernel that enters the idle states of an x64 CPU through
// `X64HaltIdlePort` (Tarwin sections 12.7 and 26.1; decisions PW-095 and
// PW-096), on QEMU.
//
// One CPU, the interval timer through the legacy interrupt controller as
// the wake source, Boot.S taking the interrupt. The probe checks that:
//
// - with interrupts unmasked nothing waits: the architectural wait reports
//   a wake and a port read is refused;
// - a wake sent after the idle loop looked ends the pass without a wait and
//   asks for no interrupt;
// - HLT ends with the timer interrupt, handled before the call returns,
//   interrupts masked again on return, with and without the buffer
//   overwrite, and a waker asking in between is told to send an interrupt;
// - an interrupt already pending when the CPU decides to wait ends HLT at
//   once instead of being slept through;
// - a processor-control port read, with and without a settle port, takes no
//   interrupt: the one pending stays pending until the caller unmasks;
// - states the port does not have are rejected;
// - the idle entry path (`CPUIdleStateSet.enterIdle`) withdraws the state
//   the CPU cannot enter, tries the next one down and counts each stay;
// - the registers a caller holds across a call survive every wait.
//
// QEMU has no processor-control port that stops its CPU, so the read here
// returns at once: what the probe shows of a port read is everything
// around the stop, not the stop.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import TarwinArchX64
import TarwinPower
import TarwinPowerPorts

@_extern(c, "probe_timer_start") func startTimer(_ count: UInt64)
@_extern(c, "probe_timer_pending") func timerPending() -> UInt64
@_extern(c, "probe_ticks_now") func ticks() -> UInt64
@_extern(c, "probe_now") func now() -> UInt64
@_extern(c, "probe_wake_address") func wakeAddress() -> UInt64
@_extern(c, "probe_tables_address") func tablesAddress() -> UInt64

/// Timer input periods until the wake, about 17 ms: long against the
/// instructions between starting the timer and waiting.
let period: UInt64 = 20_000
/// A port whose read does nothing on a PC (the diagnostic port), standing
/// in for a processor-control port, and an adjacent legacy DMA page port
/// whose read likewise has no effect, standing in for a settle port. The
/// architecture's validated state does not let the four-byte settle read
/// overlap the one-byte state read.
let quietPort: UInt16 = 0x80
let quietSettlePort: UInt16 = 0x81

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    x64SpinPause()
  }
  return true
}

/// One architectural wait that the timer ends. Returns a failure offset, or 0.
func timedHalt(_ wake: X64IdleInterruptWake, clearBuffers: Bool) -> UInt64 {
  guard !x64InterruptsUnmasked() else { return 1 }
  let before = ticks()
  startTimer(period)
  // A halt may end for no reason of ours; only the interrupt lets the loop
  // finish.
  var waits = 0
  while ticks() == before {
    let port = X64HaltIdlePort(wake: wake, expected: wake.load(), clearBuffers: clearBuffers)
    guard port.enter(.architectural) == .stayed(contextLost: false) else { return 2 }
    waits += 1
    if waits > 1_000 { return 3 }
  }
  guard !x64InterruptsUnmasked(), ticks() == before &+ 1, !wake.needsInterrupt else { return 4 }
  return 0
}

/// Let the timer's interrupt become pending with interrupts masked.
func pendTimer() -> Bool {
  startTimer(period)
  return spinUntil(2_000_000_000) { timerPending() != 0 }
}

/// Take the pending timer interrupt and mask again.
func takeTimer(after before: UInt64) -> Bool {
  x64UnmaskInterrupts()
  let taken = spinUntil(1_000_000) { ticks() != before }
  _ = x64MaskInterrupts()
  return taken && ticks() == before &+ 1
}

/// One port read with the timer interrupt pending. Returns a failure
/// offset, or 0.
func portRead(_ wake: X64IdleInterruptWake, settle: UInt16?, clearBuffers: Bool) -> UInt64 {
  guard let policy = X64PortReadIdle(settlePort: settle) else { return 1 }
  let before = ticks()
  guard pendTimer() else { return 2 }
  let port = X64HaltIdlePort(
    wake: wake, expected: wake.load(), clearBuffers: clearBuffers, portReads: policy)
  guard port.admits(.portRead(quietPort)),
    port.enter(.portRead(quietPort)) == .stayed(contextLost: false)
  else { return 3 }
  // Nothing was taken: the interrupt is the caller's to take.
  guard !x64InterruptsUnmasked(), ticks() == before, timerPending() != 0, !wake.needsInterrupt
  else { return 4 }
  guard takeTimer(after: before) else { return 5 }
  return 0
}

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  // Invariant: Boot.S reserves 64 writable bytes, 64-byte aligned, at the
  // wake address and uses them for nothing else.
  let wakeBase = UInt(wakeAddress())
  guard let storage = unsafe UnsafeMutableRawPointer(bitPattern: wakeBase),
    unsafe X64IdleInterruptWake(storage: storage + 1, bytes: 32) == nil,
    unsafe X64IdleInterruptWake(storage: storage, bytes: 8) == nil,
    let wake = unsafe X64IdleInterruptWake(storage: storage, bytes: 64)
  else { return 0x01 }
  guard let policy = X64PortReadIdle(settlePort: nil), X64PortReadIdle(settlePort: 0) == nil
  else { return 0x02 }

  // With interrupts unmasked nothing waits. No timer is running: a wait
  // here would never end.
  x64UnmaskInterrupts()
  let open = X64HaltIdlePort(
    wake: wake, expected: wake.load(), clearBuffers: false, portReads: policy)
  let openHalt = open.enter(.architectural)
  let openRead = open.enter(.portRead(quietPort))
  _ = x64MaskInterrupts()
  guard openHalt == .woken, openRead == .refused, !wake.needsInterrupt else { return 0x10 }

  // A wake sent after the loop looked: no wait, and no interrupt asked for
  // because the CPU was not waiting.
  let looked = wake.load()
  guard !wake.signal(), wake.load() != looked else { return 0x20 }
  let late = X64HaltIdlePort(wake: wake, expected: looked, clearBuffers: false, portReads: policy)
  guard late.enter(.architectural) == .woken, late.enter(.portRead(quietPort)) == .woken,
    !wake.needsInterrupt, !x64InterruptsUnmasked(), ticks() == 0
  else { return 0x21 }

  // States this port does not have.
  let plain = X64HaltIdlePort(wake: wake, expected: wake.load(), clearBuffers: false)
  guard !plain.admits(.portRead(quietPort)), plain.enter(.portRead(quietPort)) == .rejected,
    !late.admits(.portRead(0)), late.enter(.portRead(0)) == .rejected,
    !late.admits(.monitorWait(0)), late.enter(.monitorWait(0)) == .rejected,
    !late.admits(.firmwareCall(1)), late.enter(.firmwareCall(1)) == .rejected,
    plain.admits(.architectural)
  else { return 0x28 }

  // A settle read that overlaps the state read is not a validated
  // port-read state: the port neither advertises nor enters it.
  guard let overlapping = X64PortReadIdle(settlePort: quietPort) else { return 0x29 }
  let overlap = X64HaltIdlePort(
    wake: wake, expected: wake.load(), clearBuffers: false, portReads: overlapping)
  guard !overlap.admits(.portRead(quietPort)),
    overlap.enter(.portRead(quietPort)) == .rejected
  else { return 0x2a }

  // HLT that the timer ends.
  var result = timedHalt(wake, clearBuffers: false)
  guard result == 0 else { return 0x30 + result }
  result = timedHalt(wake, clearBuffers: true)
  guard result == 0 else { return 0x38 + result }

  // An interrupt pending before the CPU decides to wait ends HLT at once.
  // Were it slept through, nothing else would end the wait.
  let before = ticks()
  guard pendTimer(), ticks() == before else { return 0x40 }
  let pending = X64HaltIdlePort(wake: wake, expected: wake.load(), clearBuffers: false)
  guard pending.enter(.architectural) == .stayed(contextLost: false) else { return 0x41 }
  guard ticks() == before &+ 1, !x64InterruptsUnmasked(), timerPending() == 0 else { return 0x42 }

  // Port reads.
  result = portRead(wake, settle: nil, clearBuffers: false)
  guard result == 0 else { return 0x50 + result }
  result = portRead(wake, settle: quietSettlePort, clearBuffers: false)
  guard result == 0 else { return 0x58 + result }
  result = portRead(wake, settle: quietSettlePort, clearBuffers: true)
  guard result == 0 else { return 0x60 + result }

  return entryPath(wake, policy)
}

/// The idle entry path over the port: a CPU whose firmware tables list C1,
/// a port-read state and an MWAIT state it does not have.
func entryPath(_ wake: X64IdleInterruptWake, _ policy: X64PortReadIdle) -> UInt64 {
  // Invariant: Boot.S reserves 4096 zeroed writable bytes, 64-byte aligned,
  // at the tables address; the four quarters used here do not overlap and
  // the guard proves three states fit in the first.
  let base = UInt(tablesAddress())
  guard MemoryLayout<CPUIdleState>.stride * 3 <= 1024,
    MemoryLayout<CPUIdleRange>.stride <= 1024,
    let stateMemory = unsafe UnsafeMutableRawPointer(bitPattern: base),
    let c1 = CPUIdleState(
      cState: .architectural, type: 1, latencyUS: 1, residencyFactor: 2, timerAlwaysRuns: true),
    let c2 = CPUIdleState(
      cState: .portRead(quietPort), type: 2, latencyUS: 40, residencyFactor: 2,
      timerAlwaysRuns: true),
    let c3 = CPUIdleState(
      cState: .monitorWait(0x20), type: 3, latencyUS: 400, residencyFactor: 2,
      timerAlwaysRuns: true),
    let range = CPUIdleRange(start: 0, count: 3)
  else { return 0x70 }
  let states = unsafe stateMemory.bindMemory(to: CPUIdleState.self, capacity: 3)
  unsafe states.initialize(to: c1)
  unsafe (states + 1).initialize(to: c2)
  unsafe (states + 2).initialize(to: c3)
  let ranges = unsafe (stateMemory + 1024).bindMemory(to: CPUIdleRange.self, capacity: 1)
  unsafe ranges.initialize(to: range)
  guard
    let set = unsafe CPUIdleStateSet(
      states: UnsafeBufferPointer(start: states, count: 3),
      ranges: UnsafeBufferPointer(start: ranges, count: 1)),
    let bookBytes = IdleResidencyBook.byteCount(cpuCount: 1, widestCount: 3), bookBytes <= 1024,
    let book = unsafe IdleResidencyBook(
      initializing: UnsafeMutableRawBufferPointer(start: stateMemory + 2048, count: 1024),
      cpuCount: 1, widestCount: 3),
    let withdrawals = unsafe IdleStateWithdrawals(
      initializing: UnsafeMutableRawBufferPointer(start: stateMemory + 3072, count: 1024),
      cpuCount: 1)
  else { return 0x71 }

  // Boot: the MWAIT state goes before any idle pass finds out.
  let boot = X64HaltIdlePort(
    wake: wake, expected: wake.load(), clearBuffers: false, portReads: policy)
  guard set.withdrawUnenterable(cpu: 0, port: boot, withdrawals: withdrawals) == 1,
    withdrawals.isWithdrawn(cpu: 0, state: 2), !withdrawals.isWithdrawn(cpu: 0, state: 1)
  else { return 0x72 }

  // The governor asks for the deepest state: the port read is what the CPU
  // enters, with the interrupt left pending.
  var before = ticks()
  guard pendTimer() else { return 0x73 }
  let deep = X64HaltIdlePort(
    wake: wake, expected: wake.load(), clearBuffers: false, portReads: policy)
  guard
    let read = set.enterIdle(
      cpu: 0, index: 2, port: deep, book: book, withdrawals: withdrawals, bootNow: now),
    read.state == 1, read.stay == .stayed(contextLost: false), !read.waitedInstead,
    !read.withdrew, ticks() == before, takeTimer(after: before)
  else { return 0x74 }

  // The shallowest state is HLT, which the timer ends.
  before = ticks()
  startTimer(period)
  var passes: UInt64 = 0
  while ticks() == before {
    let shallow = X64HaltIdlePort(
      wake: wake, expected: wake.load(), clearBuffers: false, portReads: policy)
    guard
      let halt = set.enterIdle(
        cpu: 0, index: 0, port: shallow, book: book, withdrawals: withdrawals, bootNow: now),
      halt.state == 0, halt.stay == .stayed(contextLost: false), !halt.waitedInstead
    else { return 0x75 }
    passes += 1
    if passes > 1_000 { return 0x76 }
  }

  // Each stay was counted against the state the CPU was in.
  guard let halted = book.residency(cpu: 0, state: 0),
    let held = book.residency(cpu: 0, state: 1), let never = book.residency(cpu: 0, state: 2),
    halted.entries == passes, halted.nanoseconds != 0, held.entries == 1, never.entries == 0,
    !x64InterruptsUnmasked()
  else { return 0x77 }
  return 0
}
