// Runs TarwinPowerPorts' aarch64 terminal-power port against a machine
// boundary that really receives the secure-monitor calls (Boot.S's EL3 PSCI
// stand-in).
//
// The probe first proves the port's pre-effect answer: firmware refusal and
// malformed firmware returns both come back false, while the exact function
// numbers and zero operands reaching EL3 are visible in the firmware state.
// It then arms firmware's accepting mode and performs one terminal request.
// The stand-in, not the probe, validates and reports that accepted request:
// SYSTEM_OFF prints AARCH64-POWER-OFF-ACCEPTED and SYSTEM_RESET prints
// AARCH64-POWER-RESET-ACCEPTED. Reaching Swift again after either call is a
// failure because PSCI terminal operations never return when accepted.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import TarwinArchAarch64
import TarwinPowerPorts

@_extern(c, "probe_firmware_state_address") func firmwareStateAddress() -> UInt64

let modeOffset = 0
let callsOffset = 1
let badOperandsOffset = 2
let lastFIDOffset = 3

let modeRefuse: UInt64 = 0
let modeMalformed: UInt64 = 1
let modeAccept: UInt64 = 2

let psciSystemOff: UInt64 = 0x8400_0008
let psciSystemReset: UInt64 = 0x8400_0009

@_cdecl("probe_main")
public func probeMain() -> UInt64 {
  guard let state = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(firmwareStateAddress()))
  else { return 1 }

  state[modeOffset] = modeRefuse
  guard let client = ArmPSCIClient() else { return 2 }
  let port = ArmSystemPowerPort(client: client)

  // A defined firmware refusal is still before effect. The calls also prove
  // the request mapping: power-off is SYSTEM_OFF and restart is the original
  // architectural SYSTEM_RESET, both with every operand zero.
  guard !port.powerOff(),
    state[callsOffset] == 1,
    state[lastFIDOffset] == psciSystemOff
  else { return 3 }
  guard !port.restart(),
    state[callsOffset] == 2,
    state[lastFIDOffset] == psciSystemReset
  else { return 4 }

  // Success or a positive word is malformed terminal firmware evidence, not
  // a partial transition and never a successful return from this port.
  state[modeOffset] = modeMalformed
  guard !port.powerOff(),
    state[callsOffset] == 3,
    state[lastFIDOffset] == psciSystemOff
  else { return 5 }
  guard !port.restart(),
    state[callsOffset] == 4,
    state[lastFIDOffset] == psciSystemReset,
    state[badOperandsOffset] == 0
  else { return 6 }

  state[modeOffset] = modeAccept
  #if TERMINAL_RESTART
    _ = port.restart()
  #else
    _ = port.powerOff()
  #endif
  return 7
}
