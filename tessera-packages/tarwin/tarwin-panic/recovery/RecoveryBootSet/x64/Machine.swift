import TarwinBoot
import TarwinPanicRecovery

// QEMU's q35 machine, x64, as `tarboot` hands it over: RAM from zero, the
// first serial port a 16550A at I/O ports 0x3f8 to 0x3fd on a 1.8432 MHz
// clock, and the chipset reset-control port for the reset. Entry.S maps the
// low physical address space at its physical addresses before the kernel
// moves to its upper-half base.
//
// x64 has no device tree in which the harness can reserve the recovery
// device's memory. The run gives q35 an NVDIMM instead: firmware keeps it
// out of the ordinary memory tarboot allocates from, and the handoff memory
// map names it reserved write-back memory. Configuration finds that memory
// here, rather than guessing an address that could collide with the loader
// or kernel.

/// The byte range the recovery layout needs: the work area ends just above
/// 513 MiB from the device memory's base; the harness gives it more.
var requiredRecoveryMemoryBytes: UInt64 { 0x2040_0000 }
var lowPhysicalMemoryBytes: UInt64 { 0x4_0000_0000 }
var writeBackMemoryAttribute: UInt32 { 0x8 }

@_extern(c, "recovery_set_device_base")
func recoverySetDeviceBase(_ base: UInt)
@_extern(c, "recovery_device_base")
func recoveryDeviceBase() -> UInt

/// Where the device's parts are laid out, discovered from the memory map.
var machineRAMBase: UInt { recoveryDeviceBase() }

/// The RAM the composition may read as physical memory. The q35 recovery
/// machine is given 2 GiB, contiguous below the device memory.
var machineMemoryBase: UInt { 0 }
var machineMemoryBytes: UInt { 0x8000_0000 }

@_extern(c, "recovery_read8")
func recoveryRead8(_ address: UInt) -> UInt8
@_extern(c, "recovery_write8")
func recoveryWrite8(_ address: UInt, _ value: UInt8)
@_extern(c, "recovery_in8")
func recoveryIn8(_ port: UInt32) -> UInt8
@_extern(c, "recovery_out8")
func recoveryOut8(_ port: UInt32, _ value: UInt8)
@_extern(c, "recovery_reset")
func recoveryReset()

func memoryWord(_ address: UInt) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    value |= UInt64(recoveryRead8(address + UInt(index))) << UInt64(index * 8)
  }
  return value
}

/// Find the recovery memory in the Appendix A memory map. Kind 1 is
/// reserved memory; write-back caching distinguishes the machine's memory
/// device from MMIO and ordinary firmware reservations. The map is the one tarboot
/// serialized, so its entries are sorted, valid and already admitted.
func configureMachine(info: BootInfo) -> Bool {
  guard info.mapCount < 4096 else { return false }
  var index: UInt64 = 0
  while index < info.mapCount {
    let entry = UInt(info.mapAddress) + UInt(index) * 32
    let base = memoryWord(entry)
    let length = memoryWord(entry + 8)
    let typeAndAttributes = memoryWord(entry + 16)
    let kind = UInt32(truncatingIfNeeded: typeAndAttributes)
    let attributes = UInt32(truncatingIfNeeded: typeAndAttributes >> 32)
    if kind == 1, attributes & writeBackMemoryAttribute != 0,
      length >= requiredRecoveryMemoryBytes, length <= lowPhysicalMemoryBytes,
      base <= lowPhysicalMemoryBytes - length
    {
      recoverySetDeviceBase(UInt(base))
      return true
    }
    index += 1
  }
  return false
}

/// Reset the machine.
func machineReset() -> Never {
  recoveryReset()
  while true {}
}

/// The serial port's registers are ports, not memory: byte-wide, one port
/// apart, as the 16550's register numbers lay them out.
struct MachineRegisters: SerialRegisterIO {
  mutating func read(_ offset: UInt32) -> UInt32 { UInt32(recoveryIn8(0x3f8 + offset)) }
  mutating func write(_ offset: UInt32, _ value: UInt32) {
    recoveryOut8(0x3f8 + offset, UInt8(truncatingIfNeeded: value))
  }
}

typealias MachinePort = NS16550Port<MachineRegisters>

func machinePort() -> MachinePort? {
  NS16550Port(
    io: MachineRegisters(), speed: SerialLineSpeed(clockHertz: 1_843_200, bitsPerSecond: 115_200))
}

/// The recovery kernel says nothing outside its log: the serial line is the
/// host's.
func machineNote(_ text: StaticString) {}
