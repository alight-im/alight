// Proves Tarwin's rv64 hard-lockup counter source (Tarwin section 30.2
// rule 2) live on QEMU: a hardware performance counter found, configured,
// started, claimed and re-armed entirely through the production code of
// `HardLockupSource.swift`, with the overflow interrupt delivered by the
// hardware through the real SBI PMU firmware interface.
//
// The probe checks, in order:
//
// 1. discovery through SBI PMU finds an hpmcounter the period fits, over
//    real machine-mode firmware programming real counter registers;
// 2. a claim with nothing pending is `anotherOverflow` and writes nothing;
// 3. once armed, the counter overflows within the period and the hart
//    takes the local counter-overflow interrupt: sip.LCOFIP and the
//    counter's scountovf bit are set when the handler is entered, and the
//    claim is a heartbeat — the pending bit is cleared in the order
//    Sscofpmf requires and the next whole period is loaded;
// 4. the counter overflows again: the restart reopened the overflow bit,
//    so heartbeats repeat;
// 5. after disarm no further heartbeat arrives; an overflow already
//    pending when the counter stopped is reported `anotherOverflow`
//    (ALREADY_STOPPED is ownership evidence the source is disarmed), never
//    a heartbeat.
//
// The harness vector (Boot.S) is the probe's own, not the kernel's trap
// entry: what is measured here is the counter and its interrupt, not trap
// routing. A nonzero result of `probe_main`, or the argument of
// `probe_fail`, is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchRv64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ cause: UInt64, _ pc: UInt64)
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64

let patience: UInt64 = 400_000_000
let counterOverflowCause = (UInt64(1) << 63) | 13

/// The words the handler and the main flow share; each is a kcore atomic.
enum Word: UInt64 {
  case heartbeats, anotherOverflows, traps, failedRestarts
  case logical, hpm, width, period, event
  case evidenceSIP, evidenceOVF
}

// Invariant: Boot.S reserves sixteen zeroed 8-byte-aligned words at
// `probe_words`, never used as anything but `KernelAtomicUInt64`, whose
// layout is one such word; `Word` has fewer than sixteen cases.
func word(_ which: Word) -> UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: UInt(wordsAddress() + which.rawValue * 8))!
}
func read(_ which: Word) -> UInt64 { unsafe word(which).pointee.loadAcquire() }
func write(_ which: Word, _ value: UInt64) { unsafe word(which).pointee.storeRelease(value) }
func count(_ which: Word) { _ = unsafe word(which).pointee.wrappingAddSeqCst(1) }

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    rv64SpinPause()
  }
  return true
}

/// The source under test, reconstructed in the trap handler from the words
/// the main flow published before arming: the counter's logical index, hpm
/// number, width, the period and the event.
func publishedSource() -> Rv64HardLockupSource? {
  let info = Rv64PMUCounterInfo(
    rawValue: (0xc00 + read(.hpm)) | (read(.width) - 1) << 12)
  guard let counter = Rv64LockupCounter(logicalIndex: read(.logical), info: info),
    let event = Rv64LockupCounterEvent(rawValue: UInt8(read(.event))),
    let source = Rv64HardLockupSource(counter: counter, event: event, period: read(.period))
  else { return nil }
  return source
}

/// Runs on the harness vector with supervisor interrupts off.
@_cdecl("probe_trap")
func trap(_ cause: UInt64, _ pc: UInt64) {
  count(.traps)
  guard cause == counterOverflowCause else {
    reportUnexpected(cause, pc)
    while true {}
  }
  guard let source = publishedSource() else { fail(0x20) }
  var machine = Rv64LocalPerformanceMachine()
  let pendingBefore = machine.readInterruptPending()
  let overflowBefore = machine.readSCounterOverflow()
  switch source.claim(&machine) {
  case .heartbeat:
    // The first heartbeat carries the ownership evidence: the interrupt
    // was pending and the overflow bit was the watchdog counter's own.
    if read(.heartbeats) == 0 {
      write(.evidenceSIP, pendingBefore)
      write(.evidenceOVF, overflowBefore)
    }
    count(.heartbeats)
  case .anotherOverflow:
    // Only a stale overflow of the disarmed watchdog counter reaches this
    // in the probe: nothing else is ever configured. The claim rightly
    // leaves the machine untouched, so the harness clears the pending bit
    // itself — the counter is stopped, no overflow can reassert it, and
    // the probe's remaining spins would otherwise starve behind a
    // continuously re-taken interrupt.
    machine.clearCounterOverflowPending()
    count(.anotherOverflows)
  case .heartbeatWithoutRestart:
    count(.failedRestarts)
  }
}

@_cdecl("probe_main")
func main() -> UInt64 {
  var machine = Rv64LocalPerformanceMachine()
  // A period of 2048 counts: long enough that a handful of instructions
  // separate two overflows, short enough that five periods pass well inside
  // the spin bounds at any counting rate the machine offers.
  guard
    let source = Rv64HardLockupSource.configure(
      nanoseconds: 2048, countsPerSecond: 1_000_000_000, machine: &machine)
  else { return 0x10 }
  guard source.counter.hpmIndex >= 3, source.counter.width >= 32 else { return 0x11 }

  // A claim with nothing pending neither claims nor writes.
  guard source.claim(&machine) == .anotherOverflow else { return 0x12 }

  // Publish the source before the first interrupt can arrive.
  write(.logical, source.counter.logicalIndex)
  write(.hpm, UInt64(source.counter.hpmIndex))
  write(.width, UInt64(source.counter.width))
  write(.period, source.period)
  write(.event, UInt64(source.event.rawValue))

  guard source.arm(&machine) else { return 0x13 }
  rv64UnmaskInterrupts()

  // 3. The first overflow is a heartbeat with the ownership evidence.
  guard spinUntil(patience, { read(.heartbeats) == 1 }) else { return 0x14 }
  guard read(.failedRestarts) == 0 else { return 0x15 }
  guard read(.evidenceSIP) & Rv64InterruptEnable.counterOverflow != 0 else { return 0x16 }
  guard read(.evidenceOVF) & source.counter.overflowMask != 0 else { return 0x17 }

  // 4. The restart reopened the overflow bit: heartbeats repeat.
  guard spinUntil(patience, { read(.heartbeats) >= 2 }) else { return 0x18 }
  guard read(.failedRestarts) == 0 else { return 0x19 }

  // 5. Disarmed, the source produces no further heartbeat. An overflow
  // already pending when the counter stopped may still interrupt once;
  // the claim then reports anotherOverflow because the counter is already
  // stopped, which is counted, not failed. The window is many periods.
  source.disarm(&machine)
  _ = spinUntil(20_000_000, { false })
  guard read(.heartbeats) == 2 else { return 0x1a }
  guard read(.failedRestarts) == 0 else { return 0x1b }
  return 0
}
