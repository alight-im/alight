// The supervisor binary interface of the multiprocessor scheduling probe's
// firmware (Monitor.S): the calls the probe and the kernel's hart-start
// client make, for four harts.

@_extern(c, "monitor_hart") func currentHart() -> UInt64
@_extern(c, "monitor_put") func put(_ character: UInt64)
@_extern(c, "monitor_set_software_interrupt")
func setSoftwareInterrupt(_ hart: UInt64, _ value: UInt64)
@_extern(c, "monitor_raise_supervisor_software") func raiseSupervisorSoftware()
@_extern(c, "monitor_wait") func wait()
@_extern(c, "monitor_exchange") func exchange(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "monitor_read") func read(_ address: UInt64) -> UInt64
@_extern(c, "monitor_hart_words_address") func hartWordsAddress() -> UInt64

let harts: UInt64 = 4

enum HartWord {
  static let entry: UInt64 = 0
  static let opaque: UInt64 = 8
  static let started: UInt64 = 16
  static let interruptOnItsWay: UInt64 = 24
}

func hartWord(_ hart: UInt64, _ word: UInt64) -> UInt64 { hartWordsAddress() + hart * 32 + word }

enum Extension {
  static let consolePut: UInt64 = 1
  static let base: UInt64 = 0x10
  static let hartState: UInt64 = 0x48534d
  static let interprocessorInterrupt: UInt64 = 0x735049
  static let systemReset: UInt64 = 0x5352_5354
  /// Firmware-specific: give the emulator's turn to the next hart.
  static let yield: UInt64 = 0x0a00_0001
}

enum CallResult {
  static let unknown: UInt64 = 0
  static let answered: UInt64 = 1
  static let reset: UInt64 = 2
}

let invalidParameter = UInt64(bitPattern: -3)
let alreadyAvailable = UInt64(bitPattern: -6)

/// Take this hart's machine software interrupt: it is the supervisor's
/// interprocessor interrupt when another hart said one was on its way, and
/// otherwise only ended a wait.
@_cdecl("monitor_deliver")
public func deliver() {
  let hart = currentHart()
  setSoftwareInterrupt(hart, 0)
  if exchange(hartWord(hart, HartWord.interruptOnItsWay), 0) != 0 { raiseSupervisorSoftware() }
}

/// A supervisor call. `frame` holds the caller's registers by number; the
/// answer goes in a0 and a1.
@_cdecl("monitor_call")
public func call(_ frame: UnsafeMutablePointer<UInt64>) -> UInt64 {
  let function = frame[16]
  let first = frame[10]
  var error: UInt64 = 0
  var value: UInt64 = 0
  switch frame[17] {
  case Extension.consolePut:
    put(first)
  case Extension.systemReset:
    return CallResult.reset
  case Extension.base:
    // Probe extension.
    guard function == 3 else { return CallResult.unknown }
    value = first == Extension.hartState || first == Extension.interprocessorInterrupt ? 1 : 0
  case Extension.hartState:
    switch function {
    case 0:
      if first >= harts {
        error = invalidParameter
      } else if first == currentHart() || exchange(hartWord(first, HartWord.started), 1) != 0 {
        error = alreadyAvailable
      } else {
        // The entry is what the stopped hart waits for, so it is written last.
        _ = exchange(hartWord(first, HartWord.opaque), frame[12])
        _ = exchange(hartWord(first, HartWord.entry), frame[11])
        setSoftwareInterrupt(first, 1)
      }
    case 2:
      if first >= harts {
        error = invalidParameter
      } else if first != currentHart(), read(hartWord(first, HartWord.started)) == 0 {
        // Stopped.
        value = 1
      }
    default:
      return CallResult.unknown
    }
  case Extension.interprocessorInterrupt:
    guard function == 0 else { return CallResult.unknown }
    let base = frame[11]
    if base >= harts {
      error = invalidParameter
    } else {
      var hart = base
      while hart < harts {
        if hart - base < 64, first >> (hart - base) & 1 != 0 {
          _ = exchange(hartWord(hart, HartWord.interruptOnItsWay), 1)
          setSoftwareInterrupt(hart, 1)
        }
        hart += 1
      }
    }
  case Extension.yield:
    // A wait that an interrupt already pending ends at once; the emulator
    // runs its other harts before it comes back to this one.
    setSoftwareInterrupt(currentHart(), 1)
    wait()
    deliver()
  default:
    return CallResult.unknown
  }
  frame[10] = error
  if frame[17] != Extension.consolePut { frame[11] = value }
  return CallResult.answered
}
