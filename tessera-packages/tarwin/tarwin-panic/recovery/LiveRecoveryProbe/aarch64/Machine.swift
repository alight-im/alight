import TarwinPanicRecovery

// QEMU's `virt` machine, aarch64: RAM from 1 GiB, a PL011 at 0x0900_0000 on
// a 24 MHz clock, PSCI through the hypervisor call for the reset.

var machineRAMBase: UInt { 0x4000_0000 }

/// The RAM the composition may read as physical memory.
var machineMemoryBase: UInt { machineRAMBase }
var machineMemoryBytes: UInt { 0x3000_0000 }

@_extern(c, "probe_read32")
func probeRead32(_ address: UInt) -> UInt32
@_extern(c, "probe_write32")
func probeWrite32(_ address: UInt, _ value: UInt32)
@_extern(c, "probe_put")
func probePut(_ character: UInt8)
@_extern(c, "probe_reset")
func probeReset()

/// Reset the machine.
func machineReset() -> Never {
  probeReset()
  while true {}
}

struct MachineRegisters: SerialRegisterIO {
  mutating func read(_ offset: UInt32) -> UInt32 { probeRead32(0x0900_0000 + UInt(offset)) }
  mutating func write(_ offset: UInt32, _ value: UInt32) {
    probeWrite32(0x0900_0000 + UInt(offset), value)
  }
}

typealias MachinePort = PL011Port<MachineRegisters>

func machinePort() -> MachinePort? {
  PL011Port(
    io: MachineRegisters(), speed: SerialLineSpeed(clockHertz: 24_000_000, bitsPerSecond: 115_200))
}

/// A note on the harness's own output (semihosting), never on the link.
func machineNote(_ text: StaticString) {
  text.withUTF8Buffer { for byte in $0 { probePut(byte) } }
  probePut(0x0a)
}
