import TarwinBoot
import TarwinPanicRecovery

// QEMU's `virt` machine, rv64, as `tarboot` hands it over: RAM from 2 GiB,
// a 16550A at 0x1000_0000 with byte-wide registers one byte apart on a
// 3.6864 MHz clock, SBI firmware below the kernel for the reset. Entry.S
// maps the devices and 8 GiB of RAM at their physical addresses.

/// On the SoC machines the device-tree overlay reserves the harness memory,
/// so the base is a constant of the composition and configuration cannot fail.
func configureMachine(info: BootInfo) -> Bool { true }

/// Where the harness put the device's parts: 1 GiB into RAM, a range the
/// device tree reserves, so `tarboot` places nothing there.
var machineRAMBase: UInt { 0xC000_0000 }

/// The RAM the composition may read as physical memory.
var machineMemoryBase: UInt { 0x8000_0000 }
var machineMemoryBytes: UInt { 0x2_0000_0000 }

@_extern(c, "recovery_read8")
func recoveryRead8(_ address: UInt) -> UInt8
@_extern(c, "recovery_write8")
func recoveryWrite8(_ address: UInt, _ value: UInt8)
@_extern(c, "recovery_reset")
func recoveryReset()

/// Reset the machine.
func machineReset() -> Never {
  recoveryReset()
  while true {}
}

struct MachineRegisters: SerialRegisterIO {
  mutating func read(_ offset: UInt32) -> UInt32 {
    UInt32(recoveryRead8(0x1000_0000 + UInt(offset)))
  }
  mutating func write(_ offset: UInt32, _ value: UInt32) {
    recoveryWrite8(0x1000_0000 + UInt(offset), UInt8(truncatingIfNeeded: value))
  }
}

typealias MachinePort = NS16550Port<MachineRegisters>

func machinePort() -> MachinePort? {
  NS16550Port(
    io: MachineRegisters(), speed: SerialLineSpeed(clockHertz: 3_686_400, bitsPerSecond: 115_200))
}

/// The recovery kernel says nothing outside its log: the serial line is the
/// host's.
func machineNote(_ text: StaticString) {}
