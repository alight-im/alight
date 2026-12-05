// Execute the production x64 ACPI reset-register primitive on QEMU's q35
// machine. The harness itself finds and checksums the firmware RSDP, root
// table and FADT in identity-mapped memory, then feeds the FADT's exact
// reset register to the production primitive. The probe first proves the
// system-I/O entry point refuses a system-memory register without reaching
// the machine, then prints its positive-evidence marker immediately before
// the terminal write. With QEMU run by `-no-reboot`, a clean VM exit after
// that marker is the architectural evidence that the write was accepted;
// any return is a failure of the primitive or platform.

import TarwinArchX64

@_extern(c, "probe_write")
func write(_ text: UnsafePointer<UInt8>)
@_extern(c, "probe_skip")
func reportSkip()

func printLine(_ text: StaticString) {
  write(text.utf8Start)
}

func skip(_ text: StaticString) -> Never {
  printLine(text)
  reportSkip()
  while true {}
}

// Invariant: the boot assembly identity-maps the first 128 MiB, so every
// physical table address QEMU exposes inside the guest memory is also the
// same virtual address here.
func byte(_ address: UInt64) -> UInt8 {
  unsafe UnsafePointer<UInt8>(bitPattern: UInt(address))!.pointee
}

func little16(_ address: UInt64) -> UInt16 {
  let pointer = unsafe UnsafeRawPointer(bitPattern: UInt(address))!
  return unsafe UInt16(littleEndian: pointer.loadUnaligned(as: UInt16.self))
}

func little32(_ address: UInt64) -> UInt32 {
  let pointer = unsafe UnsafeRawPointer(bitPattern: UInt(address))!
  return unsafe UInt32(littleEndian: pointer.loadUnaligned(as: UInt32.self))
}

func little64(_ address: UInt64) -> UInt64 {
  let pointer = unsafe UnsafeRawPointer(bitPattern: UInt(address))!
  return unsafe UInt64(littleEndian: pointer.loadUnaligned(as: UInt64.self))
}

func bytesAre(
  _ address: UInt64, _ first: UInt8, _ second: UInt8, _ third: UInt8, _ fourth: UInt8
) -> Bool {
  byte(address) == first && byte(address + 1) == second
    && byte(address + 2) == third && byte(address + 3) == fourth
}

func checksum(_ address: UInt64, length: Int) -> Bool {
  var sum: UInt8 = 0
  var index = 0
  while index < length {
    sum &+= byte(address + UInt64(index))
    index += 1
  }
  return sum == 0
}

struct RSDP {
  let revision: UInt8
  let rsdt: UInt64
  let xsdt: UInt64
}

/// Find a checksum-valid root-system-description pointer in one aligned
/// firmware-memory range. A coincidental signature with a bad checksum is
/// not firmware evidence and the scan continues past it.
func discoverRSDPInRange(_ first: UInt64, _ end: UInt64) -> RSDP? {
  var address = first
  while address < end {
    // "RSD PTR ".
    if byte(address) == 0x52, byte(address + 1) == 0x53,
      byte(address + 2) == 0x44, byte(address + 3) == 0x20,
      byte(address + 4) == 0x50, byte(address + 5) == 0x54,
      byte(address + 6) == 0x52, byte(address + 7) == 0x20
    {
      let revision = byte(address + 15)
      var length = 20
      if revision >= 2 {
        let extended = Int(little32(address + 20))
        guard extended >= 36, extended <= 1024 else {
          address += 16
          continue
        }
        length = extended
      }
      // Revision 0/1 uses the original 20-byte checksum. Revision 2 and
      // later keep that checksum exact as well as the extended one over
      // the whole structure; neither may be compensated by the other.
      if checksum(address, length: 20), checksum(address, length: length) {
        return RSDP(
          revision: revision,
          rsdt: UInt64(little32(address + 16)),
          xsdt: revision >= 2 ? little64(address + 24) : 0
        )
      }
    }
    address += 16
  }
  return nil
}

/// ACPI's architectural discovery order: the first KiB of the extended BIOS
/// data area named by the BIOS data area, then the legacy read-only area.
func discoverRSDP() -> RSDP? {
  let ebdaSegment = UInt64(little16(0x40e))
  if ebdaSegment != 0 {
    let ebda = ebdaSegment << 4
    if ebda >= 0x4000, ebda + 1024 <= 0xa0000,
      let found = discoverRSDPInRange(ebda, ebda + 1024)
    {
      return found
    }
  }
  return discoverRSDPInRange(0xe0000, 0x100000)
}

/// Length of a checksum-valid ACPI table at `address`, bounded to the
/// small firmware tables this harness can meaningfully scan.
func validTableLength(_ address: UInt64) -> Int? {
  guard address >= 0x1000, address < 0x08000000 else { return nil }
  let length32 = little32(address + 4)
  guard length32 >= 36, length32 <= 65536 else { return nil }
  let length = Int(length32)
  guard checksum(address, length: length) else { return nil }
  return length
}

/// Find the checksum-valid FADT through the root table revision the RSDP
/// names. Entries that are absent or malformed are ignored; a malformed
/// FACP itself remains absence of evidence rather than a guessed table.
func findFADT(_ rsdp: RSDP) -> (address: UInt64, length: Int)? {
  let useXSDT = rsdp.revision >= 2 && rsdp.xsdt != 0
  let root = useXSDT ? rsdp.xsdt : rsdp.rsdt
  guard let rootLength = validTableLength(root) else { return nil }
  if useXSDT {
    // "XSDT".
    guard bytesAre(root, 0x58, 0x53, 0x44, 0x54) else { return nil }
  } else {
    // "RSDT".
    guard bytesAre(root, 0x52, 0x53, 0x44, 0x54) else { return nil }
  }

  let stride = useXSDT ? 8 : 4
  var offset = 36
  while offset + stride <= rootLength {
    let entryAddress = root + UInt64(offset)
    let table = useXSDT ? little64(entryAddress) : UInt64(little32(entryAddress))
    if let length = validTableLength(table),
      // "FACP".
      bytesAre(table, 0x46, 0x41, 0x43, 0x50)
    {
      return (table, length)
    }
    offset += stride
  }
  return nil
}

/// The FADT's architecturally described reset register. Offset 112 is the
/// flags word whose bit 10 says the register exists; the twelve-byte generic
/// address starts at offset 116 and the reset value is byte 128.
func fadtResetRegister(_ fadt: UInt64, length: Int) -> X64ACPIResetRegister? {
  guard length > 128, little32(fadt + 112) & 0x400 != 0 else { return nil }
  let gas = fadt + 116
  return X64ACPIResetRegister(
    space: byte(gas), bitWidth: byte(gas + 1), bitOffset: byte(gas + 2),
    address: little64(gas + 4), value: byte(fadt + 128)
  )
}

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  guard let rsdp = discoverRSDP() else {
    skip("X64-SYSTEM-RESET-ABSENT rsdp\n")
  }
  guard let fadt = findFADT(rsdp) else {
    skip("X64-SYSTEM-RESET-ABSENT fadt\n")
  }
  guard let reset = fadtResetRegister(fadt.address, length: fadt.length) else {
    skip("X64-SYSTEM-RESET-ABSENT register\n")
  }
  guard reset.space == .systemIO else {
    skip("X64-SYSTEM-RESET-ABSENT system-io-register\n")
  }

  guard let memoryRegister = X64ACPIResetRegister(
    space: 0, bitWidth: 8, bitOffset: 0, address: 0x1000, value: 6
  ) else {
    printLine("X64-SYSTEM-RESET-FAIL memory-register-construction\n")
    return 1
  }
  guard x64ACPIResetSystemIO(memoryRegister) == .refused else {
    printLine("X64-SYSTEM-RESET-FAIL wrong-space-write\n")
    return 2
  }
  guard x64ACPIResetWriteValid(reset) else {
    printLine("X64-SYSTEM-RESET-FAIL register-validation\n")
    return 3
  }

  printLine("X64-SYSTEM-RESET\n")
  switch x64ACPIResetSystemIO(reset) {
  case .issued:
    printLine("X64-SYSTEM-RESET-FAIL returned-after-write\n")
    return 4
  case .refused:
    printLine("X64-SYSTEM-RESET-FAIL refused\n")
    return 5
  }
}
