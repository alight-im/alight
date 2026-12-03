import TarwinPanicRecovery

// QEMU's `virt` machine, rv64: RAM from 2 GiB, a 16550A at 0x1000_0000 with
// byte-wide registers one byte apart on a 3.6864 MHz clock, and the test
// device for the reset. The machine has one serial port and it is the link,
// so the probe has no output of its own.

var machineRAMBase: UInt { 0x8000_0000 }

/// The RAM the composition may read as physical memory.
var machineMemoryBase: UInt { machineRAMBase }
var machineMemoryBytes: UInt { 0x3000_0000 }

@_extern(c, "probe_read8")
func probeRead8(_ address: UInt) -> UInt8
@_extern(c, "probe_write8")
func probeWrite8(_ address: UInt, _ value: UInt8)
@_extern(c, "probe_reset")
func probeReset()

/// Reset the machine.
func machineReset() -> Never {
  probeReset()
  while true {}
}

struct MachineRegisters: SerialRegisterIO {
  mutating func read(_ offset: UInt32) -> UInt32 {
    UInt32(probeRead8(0x1000_0000 + UInt(offset)))
  }
  mutating func write(_ offset: UInt32, _ value: UInt32) {
    probeWrite8(0x1000_0000 + UInt(offset), UInt8(truncatingIfNeeded: value))
  }
}

typealias MachinePort = NS16550Port<MachineRegisters>

func machinePort() -> MachinePort? {
  NS16550Port(
    io: MachineRegisters(), speed: SerialLineSpeed(clockHertz: 3_686_400, bitsPerSecond: 115_200))
}

func machineNote(_ text: StaticString) {}
