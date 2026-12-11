// Runs TarwinPowerPorts' x64 terminal-power port on QEMU's q35 ACPI
// machine. QEMU's firmware facts are fixed by the machine model: PM1a
// control is system-I/O port 0x604 with a 16-bit control register, its _S5
// package carries sleep type zero, and the FADT reset register is port
// 0xcf9 with reset value 0x0f.
//
// The probe first proves pre-effect answers: absent mechanisms return false
// and malformed control or reset-register evidence cannot even construct a
// terminal method. It then performs one validated terminal write through the
// production port. ACPI has no successful return contract: true means the
// point-of-no-return write was issued, while QEMU power-off or reset is the
// machine boundary. Reaching Swift again after the platform has had time to
// act is failure.
//
// Failure numbers are printed by Boot.S as two letters ('a' is 0): the high
// and low four bits of the number.
import TarwinArchX64
import TarwinPowerPorts

private func waitForTerminalMachineEffect() -> UInt64 {
  var spins: UInt64 = 0
  while spins < 100_000 {
    _ = x64PortRead8(0x604)
    spins += 1
  }
  return 5
}

@_cdecl("probe_main")
public func probeMain() -> UInt64 {
  // No admitted mechanism is a pre-effect refusal on both paths.
  let absent = X64SystemPowerPort(la57: false)
  guard !absent.powerOff(), !absent.restart() else { return 2 }

  // Malformed firmware evidence is not repaired or partially used.
  if X64ACPILegacyPowerOff(
    pm1aPort: 0, pm1bPort: nil, controlLength: 2, sleepTypeA: 0, sleepTypeB: 0
  ) != nil { return 3 }
  if X64ACPILegacyPowerOff(
    pm1aPort: 0x604, pm1bPort: nil, controlLength: 1, sleepTypeA: 0, sleepTypeB: 0
  ) != nil { return 3 }
  if X64ACPILegacyPowerOff(
    pm1aPort: 0x604, pm1bPort: nil, controlLength: 2, sleepTypeA: 8, sleepTypeB: 0
  ) != nil { return 3 }
  if X64ACPIResetRegister(
    space: 1, bitWidth: 16, bitOffset: 0, address: 0xcf9, value: 0x0f
  ) != nil { return 3 }
  if X64ACPIResetRegister(
    space: 1, bitWidth: 8, bitOffset: 1, address: 0xcf9, value: 0x0f
  ) != nil { return 3 }

  #if TERMINAL_RESTART
    guard let reset = X64ACPIResetRegister(
      space: 1, bitWidth: 8, bitOffset: 0, address: 0xcf9, value: 0x0f
    ) else { return 4 }
    let port = X64SystemPowerPort(reset: reset, la57: false)
    guard !port.powerOff() else { return 6 }
    // The issued 0xcf9 write is the architectural point of no return. QEMU's
    // reset is the machine evidence; `-no-reboot` makes that evidence end
    // the virtual machine rather than boot it again.
    guard port.restart() else { return 7 }
    return waitForTerminalMachineEffect()
  #else
    guard let method = X64ACPILegacyPowerOff(
      pm1aPort: 0x604, pm1bPort: nil, controlLength: 2, sleepTypeA: 0, sleepTypeB: 0
    ) else { return 4 }
    let port = X64SystemPowerPort(powerOff: .legacy(method), la57: false)
    guard !port.restart() else { return 6 }
    // The ordered PM1a write uses the machine's exact S5 type. ACPI cannot
    // answer success, so the true answer only means that write was issued;
    // power removal by QEMU is the terminal machine evidence.
    guard port.powerOff() else { return 7 }
    return waitForTerminalMachineEffect()
  #endif
}
