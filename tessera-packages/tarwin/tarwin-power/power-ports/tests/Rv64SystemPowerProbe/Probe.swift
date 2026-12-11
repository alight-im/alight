// Runs TarwinPowerPorts' rv64 terminal-power port against a machine
// boundary that really receives the SBI ECALLs (this directory's
// machine-mode SRST stand-in).
//
// The probe first proves the port's pre-effect answer: firmware refusal and
// malformed firmware returns both come back false, while the exact reset
// types and reasons reaching machine mode are visible through the firmware
// facts channel. It then arms firmware's accepting mode and performs one
// terminal request. The stand-in, not the probe, validates and reports that
// accepted request: shutdown prints RV64-POWER-OFF-ACCEPTED and cold reboot
// prints RV64-POWER-RESET-ACCEPTED. Reaching Swift again after either call
// is a failure because SBI system reset never returns when accepted.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import TarwinPowerPorts

@_extern(c, "probe_firmware_facts") func firmwareFacts(_ which: UInt64) -> UInt64
@_extern(c, "probe_firmware_set_mode") func firmwareSetMode(_ mode: UInt64)

let factCalls: UInt64 = 0
let factBadOperands: UInt64 = 1
let factLastType: UInt64 = 2
let factLastReason: UInt64 = 3

let modeRefuse: UInt64 = 0
let modeMalformed: UInt64 = 1
let modeAccept: UInt64 = 2

let resetShutdown: UInt64 = 0
let resetColdReboot: UInt64 = 1
let reasonNone: UInt64 = 0

@_cdecl("probe_main")
public func probeMain() -> UInt64 {
  firmwareSetMode(modeRefuse)
  guard let port = RvSystemPowerPort() else { return 2 }

  // A defined firmware refusal is still before effect. The calls also prove
  // the request mapping: power-off is SRST shutdown and restart is cold
  // reboot, both with the no-reason payload.
  guard !port.powerOff(),
    firmwareFacts(factCalls) == 1,
    firmwareFacts(factLastType) == resetShutdown,
    firmwareFacts(factLastReason) == reasonNone
  else { return 3 }
  guard !port.restart(),
    firmwareFacts(factCalls) == 2,
    firmwareFacts(factLastType) == resetColdReboot,
    firmwareFacts(factLastReason) == reasonNone
  else { return 4 }

  // Success or a positive word is malformed terminal firmware evidence, not
  // a partial transition and never a successful return from this port.
  firmwareSetMode(modeMalformed)
  guard !port.powerOff(),
    firmwareFacts(factCalls) == 3,
    firmwareFacts(factLastType) == resetShutdown
  else { return 5 }
  guard !port.restart(),
    firmwareFacts(factCalls) == 4,
    firmwareFacts(factLastType) == resetColdReboot,
    firmwareFacts(factLastReason) == reasonNone,
    firmwareFacts(factBadOperands) == 0
  else { return 6 }

  firmwareSetMode(modeAccept)
  #if TERMINAL_RESTART
    _ = port.restart()
  #else
    _ = port.powerOff()
  #endif
  return 7
}
