// What the instruction-meter probe's firmware does for a trap it keeps in
// machine mode (Monitor.S): the SBI calls. The PMU extension is answered
// over the hart's real counter registers, exactly the machine-mode half of
// the architecture's counter contract: a configuration is an event
// selector with mode-inhibit bits in mhpmeventX, a start writes
// mhpmcounterX and lifts the counter's inhibit bit. Counting and mode
// inhibition are the hart's, never emulated here. Logical counter n is
// hpmcounter n+3, the reference
// firmware's order. Anything not recognised is refused, so a change to
// what Entry.S emits fails the probe instead of being skipped.

@_extern(c, "monitor_write_event") func writeEvent(_ index: UInt64, _ value: UInt64)
@_extern(c, "monitor_read_event") func readEvent(_ index: UInt64) -> UInt64
@_extern(c, "monitor_write_counter") func writeCounter(_ index: UInt64, _ value: UInt64)
@_extern(c, "monitor_read_counter") func readCounter(_ index: UInt64) -> UInt64
@_extern(c, "monitor_read_inhibit") func readInhibit() -> UInt64
@_extern(c, "monitor_write_inhibit") func writeInhibit(_ value: UInt64)
@_extern(c, "monitor_read_mip") func readMIP() -> UInt64
@_extern(c, "monitor_put") func put(_ character: UInt64)
@_extern(c, "monitor_power_off") func powerOff()

/// hpmcounter3 through hpmcounter31.
let counterCount: UInt64 = 29
let lcofip: UInt64 = 1 << 13

let success: UInt64 = 0
let notSupported = UInt64(bitPattern: -2)
let invalidParameter = UInt64(bitPattern: -3)
let alreadyStarted = UInt64(bitPattern: -7)
let alreadyStopped = UInt64(bitPattern: -8)

/// The mhpmevent word of a configuration: the zero-extended event index of
/// the platform's simple encoding, with the mode-inhibit bits the SBI
/// flags name (VU, VS, U, S and M inhibit are bits 3...7 of the flags and
/// 58...62 of the register, in the same order).
func eventWord(_ flags: UInt64, _ event: UInt64) -> UInt64 {
  event | (flags & 0xf8) << 55
}

/// Whether the events this machine can count include `event`: hardware
/// general events 1 (CPU cycles), 2 (retired instructions) and 10
/// (reference cycles). event_idx type zero means the index is the code.
/// The mode-inhibit bits are written into the real mhpmevent register;
/// whether the hart implements them exactly is precisely what the probe
/// measures, never something this firmware emulates.
func counts(_ event: UInt64) -> Bool {
  guard event >> 16 == 0 else { return false }
  let code = event & 0xffff
  return code == 1 || code == 2 || code == 10
}

func started(_ index: UInt64) -> Bool {
  readInhibit() & (UInt64(1) << (index + 3)) == 0
}

func setInhibit(_ index: UInt64, _ inhibit: Bool) {
  let bit = UInt64(1) << (index + 3)
  let old = readInhibit()
  writeInhibit(inhibit ? old | bit : old & ~bit)
}

/// Start one configured counter. The overflow bit reopens here — the
/// event word is rewritten with OF clear — but only when no overflow
/// interrupt is still pending: clearing it earlier would lose an interrupt
/// software has not acknowledged, which is why the architecture requires
/// LCOFIP to be cleared before the restart.
func start(_ pmu: UnsafeMutablePointer<UInt64>, _ index: UInt64, flags: UInt64, initial: UInt64) -> UInt64 {
  guard pmu[Int(index)] != 0 else { return invalidParameter }
  guard !started(index) else { return alreadyStarted }
  if flags & 1 != 0 { writeCounter(index, initial) }
  if readMIP() & lcofip == 0 { writeEvent(index, pmu[Int(index)]) }
  setInhibit(index, false)
  return success
}

func pmuCall(
  _ frame: UnsafeMutablePointer<UInt64>, _ pmu: UnsafeMutablePointer<UInt64>
) {
  let base = frame[10]
  let mask = frame[11]
  let flags = frame[12]
  switch frame[16] {
  case 0:
    frame[11] = counterCount
    frame[10] = success
  case 1:
    // counter_get_info: the CSR number, one less than the 64-bit width and
    // the hardware type (zero). Logical counter n is hpmcounter n+3.
    guard base < counterCount else {
      frame[10] = invalidParameter
      return
    }
    frame[11] = (0xc03 + base) | 63 << 12
    frame[10] = success
  case 2:
    // counter_config_matching: the first unconfigured, unstarted counter
    // in the set that can count the event. Reserved flag bits and nonzero
    // event data are invalid; an event no counter can count is simply not
    // supported. The skip-match bit takes the first counter of the set
    // without looking at the event.
    guard flags & ~UInt64(0xff) == 0, frame[14] == 0 else {
      frame[10] = invalidParameter
      return
    }
    guard mask != 0 else {
      frame[10] = invalidParameter
      return
    }
    // Every counter the set names must exist.
    var check: UInt64 = 0
    while check < 64 {
      if mask & (UInt64(1) << check) != 0, base + check >= counterCount {
        frame[10] = invalidParameter
        return
      }
      check += 1
    }
    let skipMatch = flags & 1 != 0
    guard skipMatch || counts(frame[13]) else {
      frame[10] = notSupported
      return
    }
    var bit: UInt64 = 0
    while bit < 64 {
      if mask & (UInt64(1) << bit) != 0 {
        let index = base + bit
        if index < counterCount, pmu[Int(index)] == 0, !started(index) {
          let word = eventWord(flags, frame[13])
          pmu[Int(index)] = word
          writeEvent(index, word)
          if flags & 2 != 0 { writeCounter(index, 0) }
          if flags & 4 != 0 { _ = start(pmu, index, flags: 0, initial: 0) }
          frame[11] = index
          frame[10] = success
          return
        }
      }
      bit += 1
    }
    frame[10] = notSupported
  case 3:
    // counter_start: every counter of the set, or the first error.
    guard flags & ~UInt64(3) == 0, mask != 0 else {
      frame[10] = invalidParameter
      return
    }
    var bit: UInt64 = 0
    var error = success
    while bit < 64 {
      if mask & (UInt64(1) << bit) != 0 {
        let index = base + bit
        guard index < counterCount else {
          error = invalidParameter
          break
        }
        error = start(pmu, index, flags: flags, initial: frame[14])
        guard error == success else { break }
      }
      bit += 1
    }
    frame[10] = error
  case 4:
    // counter_stop: stopReset forgets the counter's event mapping.
    guard flags & ~UInt64(1) == 0, mask != 0 else {
      frame[10] = invalidParameter
      return
    }
    var bit: UInt64 = 0
    var error = success
    while bit < 64 {
      if mask & (UInt64(1) << bit) != 0 {
        let index = base + bit
        guard index < counterCount else {
          error = invalidParameter
          break
        }
        guard started(index) else {
          error = alreadyStopped
          break
        }
        setInhibit(index, true)
        if flags & 1 != 0 {
          pmu[Int(index)] = 0
          writeEvent(index, 0)
        }
      }
      bit += 1
    }
    frame[10] = error
  default:
    frame[10] = notSupported
  }
}

/// An environment call from the supervisor.
func call(
  _ frame: UnsafeMutablePointer<UInt64>, _ pmu: UnsafeMutablePointer<UInt64>
) -> Int64 {
  let pmuExtension: UInt64 = 0x504d55
  switch (frame[17], frame[16]) {
  case (1, _):
    put(frame[10])
    frame[10] = 0
  case (0x5352_5354, _):
    powerOff()
  case (0x10, 3):
    frame[11] = frame[10] == pmuExtension ? 1 : 0
    frame[10] = 0
  case (pmuExtension, _):
    pmuCall(frame, pmu)
  default:
    frame[10] = notSupported
  }
  return 4
}

/// Returns how far the trapped program counter advances, or a negative
/// number for a trap this firmware does not perform.
@_cdecl("monitor_handle")
public func monitorHandle(
  _ frame: UnsafeMutablePointer<UInt64>, _ cause: UInt64, _ programCounter: UInt64,
  _ value: UInt64, _ pmu: UnsafeMutablePointer<UInt64>
) -> Int64 {
  switch cause {
  case 9:
    return call(frame, pmu)
  default:
    return -1
  }
}
