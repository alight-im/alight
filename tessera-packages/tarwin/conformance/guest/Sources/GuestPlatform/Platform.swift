// The three QEMU machines the conformance guest runs on, reduced to what the
// transcript contract needs: one serial port, the firmware-configuration
// device and machine power-off. Everything else a suite needs it obtains from
// the kernel packages under test.

import _Volatile

// Device registers are read and written through volatile accesses: an
// ordinary load is something the optimizer may repeat, merge or drop, and a
// register read is an event on the device.
@inline(__always) func mmioRead8(_ address: UInt) -> UInt8 {
  VolatileMappedRegister<UInt8>(unsafeBitPattern: address).load()
}

@inline(__always) func mmioWrite8(_ address: UInt, _ value: UInt8) {
  VolatileMappedRegister<UInt8>(unsafeBitPattern: address).store(value)
}

@inline(__always) func mmioWrite16(_ address: UInt, _ value: UInt16) {
  VolatileMappedRegister<UInt16>(unsafeBitPattern: address).store(value)
}

@inline(__always) func mmioRead32(_ address: UInt) -> UInt32 {
  VolatileMappedRegister<UInt32>(unsafeBitPattern: address).load()
}

@inline(__always) func mmioWrite32(_ address: UInt, _ value: UInt32) {
  VolatileMappedRegister<UInt32>(unsafeBitPattern: address).store(value)
}

#if arch(arm64)
  public let guestArchitecture: StaticString = "aarch64"
  private let uartBase: UInt = 0x0900_0000  // PL011
  private let firmwareConfigurationBase: UInt = 0x0902_0000

  @_silgen_name("guest_psci")
  private func psci(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

  public func guestSerialWrite(_ byte: UInt8) {
    while mmioRead32(uartBase &+ 0x18) & (1 << 5) != 0 {}
    mmioWrite8(uartBase, byte)
  }

  public func guestSerialDrain() {
    while mmioRead32(uartBase &+ 0x18) & (1 << 3) != 0 {}
  }

  public func guestPowerOff() -> Never {
    _ = psci(0x8400_0008, 0, 0, 0)  // PSCI SYSTEM_OFF
    while true {}
  }
#elseif arch(riscv64)
  public let guestArchitecture: StaticString = "rv64"
  private let uartBase: UInt = 0x1000_0000  // NS16550A
  private let firmwareConfigurationBase: UInt = 0x1010_0000

  @_silgen_name("guest_sbi")
  private func sbi(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ function: UInt64, _ ext: UInt64) -> Int64

  public func guestSerialWrite(_ byte: UInt8) {
    while mmioRead8(uartBase &+ 5) & 0x20 == 0 {}
    mmioWrite8(uartBase, byte)
  }

  public func guestSerialDrain() {
    while mmioRead8(uartBase &+ 5) & 0x40 == 0 {}
  }

  public func guestPowerOff() -> Never {
    _ = sbi(0, 0, 0, 0, 0x5352_5354)  // System Reset extension: shutdown
    _ = sbi(0, 0, 0, 0, 8)  // legacy shutdown for firmware without it
    while true {}
  }
#elseif arch(x86_64)
  public let guestArchitecture: StaticString = "x64"

  @_silgen_name("guest_out8") private func out8(_ port: UInt32, _ value: UInt32)
  @_silgen_name("guest_out16") private func out16(_ port: UInt32, _ value: UInt32)
  @_silgen_name("guest_in8") private func in8(_ port: UInt32) -> UInt32

  public func guestSerialWrite(_ byte: UInt8) {
    while in8(0x3fd) & 0x20 == 0 {}
    out8(0x3f8, UInt32(byte))
  }

  public func guestSerialDrain() {
    while in8(0x3fd) & 0x40 == 0 {}
  }

  public func guestPowerOff() -> Never {
    out16(0x604, 0x2000)  // q35 ACPI PM1a control: S5
    while true {}
  }
#endif

// QEMU's firmware-configuration device: a selector register and a byte-stream
// data register. The selector is big-endian on the memory-mapped device and
// little-endian on x64's I/O ports.
private func firmwareSelect(_ key: UInt16) {
  #if arch(x86_64)
    out16(0x510, UInt32(key))
  #else
    mmioWrite16(firmwareConfigurationBase &+ 8, key.byteSwapped)
  #endif
}

private func firmwareByte() -> UInt8 {
  #if arch(x86_64)
    return UInt8(truncatingIfNeeded: in8(0x511))
  #else
    return mmioRead8(firmwareConfigurationBase)
  #endif
}

private func firmwareBigEndian32() -> UInt32 {
  var value: UInt32 = 0
  for _ in 0..<4 { value = value << 8 | UInt32(firmwareByte()) }
  return value
}

/// Reads the named firmware-configuration file, or nil when the machine has
/// none by that name or it is larger than `maximum`.
public func guestFirmwareFile(_ name: StaticString, maximum: Int) -> [UInt8]? {
  firmwareSelect(0x19)  // file directory
  let count = firmwareBigEndian32()
  var found: (size: UInt32, key: UInt16)?
  var entry: UInt32 = 0
  while entry < count {
    let size = firmwareBigEndian32()
    let key = UInt16(firmwareByte()) << 8 | UInt16(firmwareByte())
    _ = firmwareByte()
    _ = firmwareByte()
    var matches = true
    var ended = false
    var index = 0
    while index < 56 {
      let byte = firmwareByte()
      if !ended {
        if index < name.utf8CodeUnitCount {
          if byte != name.utf8Start[index] { matches = false }
        } else if byte != 0 {
          matches = false
        } else {
          ended = true
        }
      }
      index &+= 1
    }
    if matches && ended && found == nil { found = (size, key) }
    entry &+= 1
  }
  guard let found, Int(found.size) <= maximum else { return nil }
  firmwareSelect(found.key)
  var bytes = [UInt8]()
  bytes.reserveCapacity(Int(found.size))
  for _ in 0..<found.size { bytes.append(firmwareByte()) }
  return bytes
}

// MARK: - Machine shape

private func bigEndian32(_ address: UInt) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<4 as Range<UInt> { value = value << 8 | UInt32(mmioRead8(address &+ index)) }
  return value
}

private func bigEndian64(_ address: UInt) -> UInt64 {
  UInt64(bigEndian32(address)) << 32 | UInt64(bigEndian32(address &+ 4))
}

/// The first RAM range a flattened device tree's `/memory` node describes, for
/// the two-cell address and size layout both QEMU `virt` machines use.
private func deviceTreeMemory(_ tree: UInt) -> (base: UInt64, size: UInt64)? {
  guard bigEndian32(tree) == 0xd00d_feed else { return nil }
  let structure = tree &+ UInt(bigEndian32(tree &+ 8))
  let strings = tree &+ UInt(bigEndian32(tree &+ 12))
  let structureSize = UInt(bigEndian32(tree &+ 36))
  var cursor = structure
  var depth = 0
  var inMemory = false
  while cursor < structure &+ structureSize {
    let token = bigEndian32(cursor)
    cursor &+= 4
    switch token {
    case 1:  // begin node: name, NUL-terminated, padded to four bytes
      depth &+= 1
      let name = cursor
      var length: UInt = 0
      while mmioRead8(name &+ length) != 0 { length &+= 1 }
      cursor = (name &+ length &+ 4) & ~3
      if depth == 2 {
        let prefix: StaticString = "memory"
        var same = length >= 6
        var index = 0
        while same, index < 6 {
          if mmioRead8(name &+ UInt(index)) != prefix.utf8Start[index] { same = false }
          index &+= 1
        }
        inMemory = same && (length == 6 || mmioRead8(name &+ 6) == 0x40)
      }
    case 2:
      if depth == 2 { inMemory = false }
      depth &-= 1
    case 3:
      let length = UInt(bigEndian32(cursor))
      let nameOffset = UInt(bigEndian32(cursor &+ 4))
      let value = cursor &+ 8
      cursor = (value &+ length &+ 3) & ~3
      if inMemory, depth == 2, length >= 16,
        mmioRead8(strings &+ nameOffset) == 0x72, mmioRead8(strings &+ nameOffset &+ 1) == 0x65,
        mmioRead8(strings &+ nameOffset &+ 2) == 0x67, mmioRead8(strings &+ nameOffset &+ 3) == 0
      {
        return (bigEndian64(value), bigEndian64(value &+ 8))
      }
    case 4: continue
    default: return nil
    }
  }
  return nil
}

/// The first cell of the first property called `name` anywhere in a
/// flattened device tree.
func deviceTreeCell(_ tree: UInt, named name: StaticString) -> UInt32? {
  guard bigEndian32(tree) == 0xd00d_feed else { return nil }
  let structure = tree &+ UInt(bigEndian32(tree &+ 8))
  let strings = tree &+ UInt(bigEndian32(tree &+ 12))
  let structureSize = UInt(bigEndian32(tree &+ 36))
  var cursor = structure
  while cursor < structure &+ structureSize {
    let token = bigEndian32(cursor)
    cursor &+= 4
    switch token {
    case 1:
      while mmioRead8(cursor) != 0 { cursor &+= 1 }
      cursor = (cursor &+ 4) & ~3
    case 2, 4: continue
    case 3:
      let length = UInt(bigEndian32(cursor))
      let label = strings &+ UInt(bigEndian32(cursor &+ 4))
      let value = cursor &+ 8
      cursor = (value &+ length &+ 3) & ~3
      var same = length >= 4
      var index = 0
      while same, index <= name.utf8CodeUnitCount {
        let expected = index < name.utf8CodeUnitCount ? name.utf8Start[index] : 0
        if mmioRead8(label &+ UInt(index)) != expected { same = false }
        index &+= 1
      }
      if same { return bigEndian32(value) }
    default: return nil
    }
  }
  return nil
}

/// The device tree the firmware handed the entry stub, kept for the machine
/// properties a suite reads later.
nonisolated(unsafe) var guestDeviceTree: UInt = 0

private func firmwareLittleEndian(_ key: UInt16, bytes: Int) -> UInt64 {
  firmwareSelect(key)
  var value: UInt64 = 0
  for index in 0..<bytes { value |= UInt64(firmwareByte()) << UInt64(index &* 8) }
  return value
}

/// What `guestMemoryEnd` found, for the cases that bound an address by RAM.
nonisolated(unsafe) var guestMemoryLimit: UInt = 0

/// One past the last byte of RAM usable from `imageEnd`, or nil when the
/// machine does not describe its memory. `bootArgument` is the device-tree
/// address the firmware handed the entry stub, where the architecture has one.
public func guestMemoryEnd(bootArgument: UInt) -> UInt? {
  #if arch(x86_64)
    // q35 places RAM above the entry stub's 4 GiB identity map beyond the
    // PCI hole; the guest uses only what lies under the hole.
    let size = firmwareLittleEndian(0x03, bytes: 8)
    guard size != 0 else { return nil }
    guestMemoryLimit = UInt(size < 0x8000_0000 ? size : 0x8000_0000)
    return guestMemoryLimit
  #else
    #if arch(arm64)
      let tree: UInt = 0x4000_0000  // QEMU places the tree at the base of RAM for an ELF kernel
    #else
      let tree = bootArgument
    #endif
    guestDeviceTree = tree
    guard let memory = deviceTreeMemory(tree) else { return nil }
    guestMemoryLimit = UInt(memory.base &+ memory.size)
    return guestMemoryLimit
  #endif
}

/// CPUs the machine was started with.
public func guestProcessorCount() -> Int {
  Int(firmwareLittleEndian(0x05, bytes: 2))
}
