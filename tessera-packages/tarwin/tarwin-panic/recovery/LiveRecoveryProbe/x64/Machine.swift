import TarwinPanicRecovery

// QEMU's q35 machine, x64: RAM from 0, the first serial port a 16550A at
// the ports 0x3f8 to 0x3fd on a 1.8432 MHz clock, and the chipset's reset
// control for the reset. The machine has one serial port and it is the
// link, so the probe has no output of its own.

// RAM is laid out from 16 MiB: low memory is firmware's, the probe's own
// image is below it, and no buffer the composition makes is ever a null
// pointer.
var machineRAMBase: UInt { 0x100_0000 }

/// The RAM the composition may read as physical memory. A q35 machine
/// given 1 GiB has RAM from 0 to 1 GiB, so the range from the 16 MiB
/// layout origin to the machine's end is 1 GiB less those 16 MiB.
var machineMemoryBase: UInt { machineRAMBase }
var machineMemoryBytes: UInt { 0x3f00_0000 }

@_extern(c, "probe_read8")
func probeRead8(_ address: UInt) -> UInt8
@_extern(c, "probe_write8")
func probeWrite8(_ address: UInt, _ value: UInt8)
@_extern(c, "probe_in8")
func probeIn8(_ port: UInt32) -> UInt8
@_extern(c, "probe_out8")
func probeOut8(_ port: UInt32, _ value: UInt8)
@_extern(c, "probe_reset")
func probeReset()

/// Reset the machine.
func machineReset() -> Never {
  probeReset()
  while true {}
}

/// The serial port's registers are ports, not memory: byte-wide, one port
/// apart, as the 16550's register numbers lay them out.
struct MachineRegisters: SerialRegisterIO {
  mutating func read(_ offset: UInt32) -> UInt32 { UInt32(probeIn8(0x3f8 + offset)) }
  mutating func write(_ offset: UInt32, _ value: UInt32) {
    probeOut8(0x3f8 + offset, UInt8(truncatingIfNeeded: value))
  }
}

typealias MachinePort = NS16550Port<MachineRegisters>

func machinePort() -> MachinePort? {
  NS16550Port(
    io: MachineRegisters(), speed: SerialLineSpeed(clockHertz: 1_843_200, bitsPerSecond: 115_200))
}

func machineNote(_ text: StaticString) {}
