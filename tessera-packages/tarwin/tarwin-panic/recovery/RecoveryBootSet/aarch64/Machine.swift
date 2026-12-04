import TarwinBoot
import TarwinPanicRecovery

// QEMU's `virt` machine, aarch64, as `tarboot` hands it over: RAM from
// 1 GiB, a PL011 at 0x0900_0000 on a 24 MHz clock, PSCI through the secure
// monitor call for the reset. Entry.S maps the devices and 8 GiB of RAM at
// their physical addresses.

/// On the SoC machines the device-tree overlay reserves the harness memory,
/// so the base is a constant of the composition and configuration cannot fail.
func configureMachine(info: BootInfo) -> Bool { true }

/// Where the harness put the device's parts: 1 GiB into RAM, a range the
/// device tree reserves, so `tarboot` places nothing there.
var machineRAMBase: UInt { 0x8000_0000 }

/// The RAM the composition may read as physical memory.
var machineMemoryBase: UInt { 0x4000_0000 }
var machineMemoryBytes: UInt { 0x2_0000_0000 }

@_extern(c, "recovery_read32")
func recoveryRead32(_ address: UInt) -> UInt32
@_extern(c, "recovery_write32")
func recoveryWrite32(_ address: UInt, _ value: UInt32)
@_extern(c, "recovery_reset")
func recoveryReset()

/// Reset the machine.
func machineReset() -> Never {
  recoveryReset()
  while true {}
}

struct MachineRegisters: SerialRegisterIO {
  mutating func read(_ offset: UInt32) -> UInt32 { recoveryRead32(0x0900_0000 + UInt(offset)) }
  mutating func write(_ offset: UInt32, _ value: UInt32) {
    recoveryWrite32(0x0900_0000 + UInt(offset), value)
  }
}

typealias MachinePort = PL011Port<MachineRegisters>

func machinePort() -> MachinePort? {
  PL011Port(
    io: MachineRegisters(), speed: SerialLineSpeed(clockHertz: 24_000_000, bitsPerSecond: 115_200))
}

/// The recovery kernel says nothing outside its log: the serial line is the
/// host's.
func machineNote(_ text: StaticString) {}
