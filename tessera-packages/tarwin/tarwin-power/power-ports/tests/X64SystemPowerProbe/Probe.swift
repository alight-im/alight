// Runs TarwinPowerPorts' x64 terminal-power port on QEMU's q35 ACPI
// machine, with the hardware-reduced sleeping-state port exercised in
// passive memory and serial-port scratch registers before the terminal
// write. QEMU's firmware facts are fixed by the machine model: PM1a
// control is system-I/O port 0x604 with a 16-bit control register, its _S5
// package carries sleep type zero, and the FADT reset register is port
// 0xcf9 with reset value 0x0f.
//
// The probe first proves pre-effect answers: absent mechanisms return false
// and malformed control or reset-register evidence cannot even construct a
// terminal method. It then executes the port's system-memory access forms
// against the probe's pinned zeroed memory. Those writes are terminal ACPI
// requests in form but passive memory in effect, letting the probe inspect
// exact bytes, bit preservation and pre-write mapping refusal, including a
// five-level-only address on this four-level machine. Finally it
// performs one validated system-I/O terminal write through the production
// port, in ACPI's byte or word PM1 access form for the two power-off images.
// ACPI has no successful return contract: true means the
// point-of-no-return write was issued, while QEMU power-off or reset is the
// machine boundary. Reaching Swift again after the platform has had time to
// act is failure.
//
// Failure numbers are printed by Boot.S as two letters ('a' is 0): the high
// and low four bits of the number.
import TarwinArchX64
import TarwinPowerPorts

@_extern(c, "probe_scratch_address") private func scratchAddress() -> UInt64
@_extern(c, "probe_scratch_physical_address") private func scratchPhysicalAddress() -> UInt64

private func waitForTerminalMachineEffect() -> UInt64 {
  var spins: UInt64 = 0
  while spins < 100_000 {
    _ = x64PortRead8(0x604)
    spins += 1
  }
  return 5
}

private func write16LE(_ memory: UnsafeMutablePointer<UInt8>, at offset: Int, _ value: UInt16) {
  unsafe memory[offset] = UInt8(truncatingIfNeeded: value)
  unsafe memory[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
}

private func read16LE(_ memory: UnsafeMutablePointer<UInt8>, at offset: Int) -> UInt16 {
  let low = unsafe memory[offset]
  let high = unsafe memory[offset + 1]
  return UInt16(low) | UInt16(high) << 8
}

/// Exercise the memory-mapped legacy and hardware-reduced power-off forms in
/// passive RAM. The exact byte patterns follow the same sleep-control rules
/// as real machine registers, but because the storage is ordinary probe
/// memory the writes do not remove power and can be inspected before the
/// final system-I/O terminal write.
private func exerciseMemoryPowerOff(
  _ memory: UnsafeMutablePointer<UInt8>, physical: UInt64, virtual: UInt64
) -> UInt64 {
  var offset = 0
  while offset < 96 {
    unsafe memory[offset] = 0
    offset += 1
  }

  // Word access reads both partitioned controls, ORs their implemented bits,
  // replaces only SLP_TYP/SLP_EN and writes PM1a before PM1b. PM1a uses
  // ACPI's undefined-access word fallback and PM1b its explicit word form.
  // The starting words prove unrelated bits survive.
  write16LE(memory, at: 0, 0x0001)
  write16LE(memory, at: 16, 0x0200)
  guard
    let wordA = x64ACPILegacyControlAccess(
      space: 0, bitWidth: 16, bitOffset: 0, accessSize: 0,
      address: physical, mappedAddress: virtual),
    let wordB = x64ACPILegacyControlAccess(
      space: 0, bitWidth: 16, bitOffset: 0, accessSize: 2,
      address: physical + 16, mappedAddress: virtual + 16),
    let wordMethod = X64ACPILegacyPowerOff(
      pm1a: wordA, pm1b: wordB, controlLength: 2, sleepTypeA: 5, sleepTypeB: 6)
  else { return 4 }
  let wordPort = X64SystemPowerPort(powerOff: .legacy(wordMethod), la57: false)
  guard wordPort.powerOff() else { return 8 }
  guard read16LE(memory, at: 0) == 0x3601, read16LE(memory, at: 16) == 0x3a01
  else { return 8 }

  // ACPI's byte form touches only the second byte of each little-endian
  // control word because SLP_TYP and SLP_EN live there. The low byte must be
  // left exactly alone rather than read or written for artificial alignment.
  unsafe memory[32] = 0xaa
  unsafe memory[33] = 0x01
  unsafe memory[48] = 0x55
  unsafe memory[49] = 0x02
  guard
    let byteA = x64ACPILegacyControlAccess(
      space: 0, bitWidth: 16, bitOffset: 0, accessSize: 1,
      address: physical + 32, mappedAddress: virtual + 32),
    let byteB = x64ACPILegacyControlAccess(
      space: 0, bitWidth: 16, bitOffset: 0, accessSize: 1,
      address: physical + 48, mappedAddress: virtual + 48),
    let byteMethod = X64ACPILegacyPowerOff(
      pm1a: byteA, pm1b: byteB, controlLength: 2, sleepTypeA: 1, sleepTypeB: 2)
  else { return 4 }
  let bytePort = X64SystemPowerPort(powerOff: .legacy(byteMethod), la57: false)
  guard bytePort.powerOff() else { return 8 }
  guard unsafe memory[32] == 0xaa, unsafe memory[33] == 0x27,
    unsafe memory[48] == 0x55, unsafe memory[49] == 0x2b
  else { return 8 }

  // Hardware-reduced sleep control is a single byte with no read/modify
  // cycle: sleep type three is bits four through two and bit five enables it.
  guard
    let reducedRegister = X64ACPISleepControlRegister(
      space: 0, bitWidth: 8, bitOffset: 0, address: physical + 64),
    let reduced = X64ACPIHardwareReducedPowerOff(register: reducedRegister, sleepType: 3)
  else { return 4 }
  let reducedPort = X64SystemPowerPort(
    powerOff: .hardwareReduced(reduced), sleepControlMappedAddress: virtual + 64,
    la57: false)
  guard reducedPort.powerOff() else { return 9 }
  guard unsafe memory[64] == 0x2c else { return 9 }

  // A system-memory mechanism whose physical and virtual in-page offsets
  // differ must refuse before the first MMIO store. Ordinary memory makes the
  // no-write half of that refusal directly observable.
  guard
    let invalidRegister = X64ACPISleepControlRegister(
      space: 0, bitWidth: 8, bitOffset: 0, address: physical + 80),
    let invalidReduced = X64ACPIHardwareReducedPowerOff(
      register: invalidRegister, sleepType: 2)
  else { return 4 }
  unsafe memory[80] = 0x66
  let invalidPort = X64SystemPowerPort(
    powerOff: .hardwareReduced(invalidReduced), sleepControlMappedAddress: virtual + 81,
    la57: false)
  guard !invalidPort.powerOff(), unsafe memory[80] == 0x66 else { return 10 }

  // Discovery-time evidence validation does not know the machine's paging
  // mode. The port therefore revalidates every partition immediately before
  // the terminal sequence. Here PM1a has the valid four-level high-half
  // mapping while PM1b's address is canonical only in five-level paging;
  // PM1a's bytes must remain untouched because the bad second partition is
  // discovered before the first machine write.
  let la57OnlyPartitionMapping = UInt64(0xff80) << 48
    | ((physical + 88) & 0xfff)
  let invalidPartitionA = X64ACPILegacyControlAccess.memory(
    physical: physical + 72, mapped: virtual + 72, accessBytes: 2)
  let invalidPartitionB = X64ACPILegacyControlAccess.memory(
    physical: physical + 88, mapped: la57OnlyPartitionMapping, accessBytes: 2)
  guard
    let invalidPartitionMethod = X64ACPILegacyPowerOff(
      pm1a: invalidPartitionA, pm1b: invalidPartitionB,
      controlLength: 2, sleepTypeA: 4, sleepTypeB: 4)
  else { return 4 }
  let invalidPartitionPort = X64SystemPowerPort(
    powerOff: .legacy(invalidPartitionMethod), la57: false)
  guard !invalidPartitionPort.powerOff(), unsafe memory[72] == 0,
    unsafe memory[73] == 0
  else { return 13 }

  // The hardware-reduced sleeping-state port uses the register pair rather
  // than the control register alone. In passive memory the preparation and
  // after-consumption clear are visible as the exact write-one-to-clear
  // request byte; the probe itself then changes the passive byte to model
  // the status values the readback classifies.
  guard
    let sleepControl = X64ACPISleepControlRegister(
      space: 0, bitWidth: 8, bitOffset: 0, address: physical + 128),
    let sleepStatus = X64ACPISleepControlRegister(
      space: 0, bitWidth: 8, bitOffset: 0, address: physical + 144),
    let sleepRegisters = X64ACPIHardwareReducedSleepRegisters(
      control: sleepControl, controlMappedAddress: virtual + 128,
      status: sleepStatus, statusMappedAddress: virtual + 144),
    let sleepEntry = X64ACPIHardwareReducedSleepEntry(
      registers: sleepRegisters, sleepType: 3)
  else { return 4 }
  unsafe memory[128] = 0
  unsafe memory[144] = 0
  let sleepPort = X64ACPIHardwareReducedSleepPort(entry: sleepEntry, la57: false)
  guard sleepPort.prepare(), unsafe memory[144] == 0x80 else { return 15 }
  guard let sleepByte = sleepPort.enter(), sleepByte == 0x2c,
    unsafe memory[128] == 0x2c
  else { return 15 }
  unsafe memory[144] = 0x80
  guard sleepPort.wakeOutcome() == .slept else { return 16 }
  unsafe memory[144] = 0
  guard sleepPort.wakeOutcome() == .notSlept else { return 16 }
  guard sleepPort.clearWakeStatus(), unsafe memory[144] == 0x80 else { return 16 }

  // Entry preflights the status half as well as the control half. Here the
  // status mapping is canonical only in five-level paging on this four-level
  // machine, so the control byte must remain untouched and the outcome must
  // be absent evidence rather than a passive zero byte.
  guard
    let preflightControl = X64ACPISleepControlRegister(
      space: 0, bitWidth: 8, bitOffset: 0, address: physical + 160),
    let preflightStatus = X64ACPISleepControlRegister(
      space: 0, bitWidth: 8, bitOffset: 0, address: physical + 176)
  else { return 4 }
  let la57OnlySleepStatusMapping = UInt64(0xff80) << 48
    | ((physical + 176) & 0xfff)
  guard
    let preflightRegisters = X64ACPIHardwareReducedSleepRegisters(
      control: preflightControl, controlMappedAddress: virtual + 160,
      status: preflightStatus, statusMappedAddress: la57OnlySleepStatusMapping),
    let preflightEntry = X64ACPIHardwareReducedSleepEntry(
      registers: preflightRegisters, sleepType: 2)
  else { return 4 }
  unsafe memory[160] = 0
  unsafe memory[176] = 0
  let preflightPort = X64ACPIHardwareReducedSleepPort(entry: preflightEntry, la57: false)
  guard preflightPort.enter() == nil, unsafe memory[160] == 0,
    preflightPort.wakeOutcome() == .noEvidence,
    !preflightPort.prepare(), unsafe memory[176] == 0
  else { return 17 }
  return 0
}

/// Exercise the hardware-reduced sleeping-state port's system-I/O access
/// path through the scratch registers of the probe's two 16550 serial ports.
/// The scratch register is a plain byte store, not ACPI sleep hardware: this
/// proves the production port's exact IN/OUT boundary and readback arithmetic
/// without claiming a sleeping-state machine effect.
private func exerciseIOHardwareReducedSleep() -> UInt64 {
  guard
    let control = X64ACPISleepControlRegister(
      space: 1, bitWidth: 8, bitOffset: 0, address: 0x3ff),
    let status = X64ACPISleepControlRegister(
      space: 1, bitWidth: 8, bitOffset: 0, address: 0x2ff),
    let registers = X64ACPIHardwareReducedSleepRegisters(
      control: control, status: status),
    let entry = X64ACPIHardwareReducedSleepEntry(registers: registers, sleepType: 1)
  else { return 4 }

  x64PortWrite8(0x3ff, 0)
  x64PortWrite8(0x2ff, 0)
  let port = X64ACPIHardwareReducedSleepPort(entry: entry, la57: false)
  guard port.prepare(), x64PortRead8(0x2ff) == 0x80 else { return 18 }
  guard let byte = port.enter(), byte == 0x24, x64PortRead8(0x3ff) == 0x24
  else { return 18 }
  // The preparation byte remains readable in the plain scratch register, so
  // the outcome is positive sleep evidence by the bit arithmetic. Model the
  // clear alternative explicitly before the port's exact constant clear.
  guard port.wakeOutcome() == .slept else { return 19 }
  x64PortWrite8(0x2ff, 0)
  guard port.wakeOutcome() == .notSlept else { return 19 }
  guard port.clearWakeStatus(), x64PortRead8(0x2ff) == 0x80 else { return 19 }
  return 0
}

/// Exercise a memory-mapped FADT reset register in passive RAM before the
/// final q35 system-I/O reset. The mapped write is exact, and a mismatched
/// mapping must refuse without even its first byte store.
private func exerciseMemoryReset(
  _ memory: UnsafeMutablePointer<UInt8>, physical: UInt64, virtual: UInt64
) -> UInt64 {
  var offset = 96
  while offset < 128 {
    unsafe memory[offset] = 0
    offset += 1
  }

  guard let reset = X64ACPIResetRegister(
    space: 0, bitWidth: 8, bitOffset: 0, address: physical + 96, value: 0x5a
  ) else { return 4 }
  let port = X64SystemPowerPort(
    reset: reset, resetMappedAddress: virtual + 96, la57: false)
  guard port.restart() else { return 11 }
  guard unsafe memory[96] == 0x5a else { return 11 }

  guard let invalidReset = X64ACPIResetRegister(
    space: 0, bitWidth: 8, bitOffset: 0, address: physical + 112, value: 0x33
  ) else { return 4 }
  unsafe memory[112] = 0x66
  let invalidPort = X64SystemPowerPort(
    reset: invalidReset, resetMappedAddress: virtual + 113, la57: false)
  guard !invalidPort.restart(), unsafe memory[112] == 0x66 else { return 12 }

  // A five-level canonical address is not a valid mapping on this four-level
  // machine merely because its in-page offset matches. The reset path
  // validates that paging-mode composition fact before issuing the byte
  // store, so the passive byte remains zero.
  let la57OnlyResetMapping = UInt64(0xff80) << 48
    | ((physical + 104) & 0xfff)
  guard let la57MappedReset = X64ACPIResetRegister(
    space: 0, bitWidth: 8, bitOffset: 0, address: physical + 104, value: 0x44
  ) else { return 4 }
  let la57MappedPort = X64SystemPowerPort(
    reset: la57MappedReset, resetMappedAddress: la57OnlyResetMapping, la57: false)
  guard !la57MappedPort.restart(), unsafe memory[104] == 0 else { return 14 }
  return 0
}

@_cdecl("probe_main")
public func probeMain() -> UInt64 {
  let virtual = scratchAddress()
  let physical = scratchPhysicalAddress()
  guard let memory = unsafe UnsafeMutablePointer<UInt8>(bitPattern: UInt(virtual)),
    UInt(bitPattern: memory) & 0x3f == 0, physical != 0,
    (physical & 0xfff) == (virtual & 0xfff), physical & 0x3f == 0
  else { return 1 }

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
    let memoryResult = exerciseMemoryReset(memory, physical: physical, virtual: virtual)
    guard memoryResult == 0 else { return memoryResult }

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
    let memoryResult = exerciseMemoryPowerOff(memory, physical: physical, virtual: virtual)
    guard memoryResult == 0 else { return memoryResult }
    let ioSleepResult = exerciseIOHardwareReducedSleep()
    guard ioSleepResult == 0 else { return ioSleepResult }

    #if TERMINAL_BYTE
      let finalAccessBytes: UInt8 = 1
    #else
      let finalAccessBytes: UInt8 = 2
    #endif
    guard
      let finalAccess = x64ACPILegacyControlAccess(
        space: 1, bitWidth: 16, bitOffset: 0, accessSize: finalAccessBytes,
        address: 0x604, mappedAddress: 0),
      let method = X64ACPILegacyPowerOff(
        pm1a: finalAccess, pm1b: nil, controlLength: 2, sleepTypeA: 0, sleepTypeB: 0)
    else { return 4 }
    let port = X64SystemPowerPort(powerOff: .legacy(method), la57: false)
    guard !port.restart() else { return 6 }
    // The ordered PM1a write uses the machine's exact S5 type in the image's
    // ACPI byte or word access form. ACPI cannot answer success, so the true
    // answer only means that write was issued; power removal by QEMU is the
    // terminal machine evidence.
    guard port.powerOff() else { return 7 }
    return waitForTerminalMachineEffect()
  #endif
}
