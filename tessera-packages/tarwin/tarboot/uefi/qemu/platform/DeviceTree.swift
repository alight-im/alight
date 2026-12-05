// The machine description the platform stand-in publishes as a flattened
// device tree (decision BO-098): the QEMU virt machine's memory, processors
// with their topology and caches, GICv3 interrupt controller with its
// maintenance interrupt, SMMUv3, PCIe host bridge, timer, performance monitor,
// real-time clock, GPIO power key, platform bus with its virtio-mmio
// transports, flash banks, PSCI, console UART and firmware configuration
// device, so a kernel composition that reads
// its interrupt controller, processors and PCI translation evidence from the
// device tree finds the machine it is really running on. What varies with
// the machine's configuration — the installed memory, the processors, the
// GIC and the SMMU — is read from the machine's own SMBIOS memory devices,
// ACPI MADT, IORT and memory map; what is fixed in the machine's design
// carries the same values QEMU's own device tree statement of `virt`
// carries.
//
// Everything here is byte work over caller-owned memory: no allocation, no
// runtime, so the same source compiles into the freestanding application
// and into the host check (check-tree.sh).

/// A big-endian 32-bit store.
func be32(_ at: UnsafeMutableRawPointer, _ value: UInt32) {
  at.storeBytes(of: UInt8(truncatingIfNeeded: value >> 24), as: UInt8.self)
  at.storeBytes(of: UInt8(truncatingIfNeeded: value >> 16), toByteOffset: 1, as: UInt8.self)
  at.storeBytes(of: UInt8(truncatingIfNeeded: value >> 8), toByteOffset: 2, as: UInt8.self)
  at.storeBytes(of: UInt8(truncatingIfNeeded: value), toByteOffset: 3, as: UInt8.self)
}

func put64be(_ at: UnsafeMutableRawPointer, _ value: UInt64) {
  be32(at, UInt32(truncatingIfNeeded: value >> 32))
  be32(at.advanced(by: 4), UInt32(truncatingIfNeeded: value))
}

/// Writes `text` without its terminator, returning the bytes written.
func putBytes(_ at: UnsafeMutableRawPointer, _ text: StaticString) -> Int {
  let count = text.utf8CodeUnitCount
  for index in 0..<count {
    at.storeBytes(of: text.utf8Start[index], toByteOffset: index, as: UInt8.self)
  }
  return count
}

/// Decimal digits of `value` written into `at` (room for 20 digits); the
/// digit count is returned.
func putDecimal(_ at: UnsafeMutableRawPointer, _ value: UInt64) -> Int {
  var digits = InlineArray<20, UInt8>(repeating: 0)
  var number = value
  var count = 0
  if number == 0 {
    at.storeBytes(of: 0x30, as: UInt8.self)
    return 1
  }
  while number != 0 {
    digits[count] = 0x30 + UInt8(number % 10)
    number /= 10
    count += 1
  }
  for index in 0..<count {
    at.storeBytes(of: digits[count - 1 - index], toByteOffset: index, as: UInt8.self)
  }
  return count
}

/// Lowercase hexadecimal of the low 32 bits of `value` written into `at`
/// (room for 8 digits); the digit count is returned.
func putHex(_ at: UnsafeMutableRawPointer, _ value: UInt64) -> Int {
  var digits = InlineArray<8, UInt8>(repeating: 0)
  var number = UInt32(truncatingIfNeeded: value)
  var count = 0
  if number == 0 {
    at.storeBytes(of: 0x30, as: UInt8.self)
    return 1
  }
  while number != 0 {
    let digit = UInt8(number & 0xf)
    digits[count] = digit < 10 ? 0x30 + digit : 0x61 &+ digit &- 10
    number >>= 4
    count += 1
  }
  for index in 0..<count {
    at.storeBytes(of: digits[count - 1 - index], toByteOffset: index, as: UInt8.self)
  }
  return count
}

/// An FDT writer: the structure block grows forwards in `structure`, the
/// strings block forwards in `strings`. Both buffers are caller-owned and
/// never overrun; overflow is a hard failure because a truncated tree is
/// malformed input, not a description of anything.
struct TreeWriter {
  let structure: UnsafeMutableRawPointer
  let structureCapacity: Int
  let strings: UnsafeMutableRawPointer
  let stringsCapacity: Int
  var structureLength = 0
  var stringsLength = 0
  var failed = false

  mutating func token(_ value: UInt32) {
    guard structureLength + 4 <= structureCapacity else { failed = true; return }
    be32(structure.advanced(by: structureLength), value)
    structureLength += 4
  }

  mutating func alignStructure() {
    while structureLength & 3 != 0 { structureLength += 1 }
  }

  /// Offset of `name` in the strings block, appending it when not present.
  mutating func nameOffset(_ name: StaticString) -> UInt32 {
    let count = name.utf8CodeUnitCount
    var at = 0
    while at + count < stringsLength {
      var same = true
      for index in 0..<count
      where strings.load(fromByteOffset: at + index, as: UInt8.self) != name.utf8Start[index] {
        same = false
      }
      if same, strings.load(fromByteOffset: at + count, as: UInt8.self) == 0 {
        return UInt32(at)
      }
      at += 1
    }
    guard stringsLength + count + 1 <= stringsCapacity else { failed = true; return 0 }
    for index in 0..<count {
      strings.storeBytes(of: name.utf8Start[index], toByteOffset: stringsLength + index, as: UInt8.self)
    }
    strings.storeBytes(of: 0, toByteOffset: stringsLength + count, as: UInt8.self)
    let start = stringsLength
    stringsLength += count + 1
    return UInt32(start)
  }

  mutating func beginNode(_ name: StaticString) {
    token(1)
    guard !failed, structureLength + name.utf8CodeUnitCount + 8 <= structureCapacity else {
      failed = true
      return
    }
    let written = putBytes(structure.advanced(by: structureLength), name)
    structureLength += written + 1  // the terminator byte
    alignStructure()
  }

  /// A node name of a static part and a decimal index, with no separator.
  mutating func beginNodeNumbered(_ name: StaticString, index: UInt64) {
    token(1)
    guard !failed, structureLength + name.utf8CodeUnitCount + 28 <= structureCapacity else {
      failed = true
      return
    }
    let written = putBytes(structure.advanced(by: structureLength), name)
    let digits = putDecimal(structure.advanced(by: structureLength + written), index)
    structureLength += written + digits + 1
    alignStructure()
  }

  /// A node name of a static part, `@` and the hexadecimal unit address.
  mutating func beginNodeAt(_ name: StaticString, unit: UInt64) {
    token(1)
    guard !failed, structureLength + name.utf8CodeUnitCount + 16 <= structureCapacity else {
      failed = true
      return
    }
    let written = putBytes(structure.advanced(by: structureLength), name)
    structure.storeBytes(of: 0x40, toByteOffset: structureLength + written, as: UInt8.self)
    let digits = putHex(structure.advanced(by: structureLength + written + 1), unit)
    structureLength += written + 1 + digits + 1
    alignStructure()
  }

  mutating func endNode() {
    token(2)
  }

  mutating func beginProperty(_ name: StaticString, length: Int) -> Int {
    token(3)
    guard structureLength + 8 + length <= structureCapacity else { failed = true; return 0 }
    be32(structure.advanced(by: structureLength), UInt32(length))
    be32(structure.advanced(by: structureLength + 4), nameOffset(name))
    structureLength += 8
    return structureLength
  }

  mutating func endProperty(length: Int) {
    structureLength += length
    alignStructure()
  }

  mutating func property(_ name: StaticString, _ text: StaticString) {
    let count = text.utf8CodeUnitCount + 1
    let at = beginProperty(name, length: count)
    guard !failed else { return }
    _ = putBytes(structure.advanced(by: at), text)
    structure.storeBytes(of: 0, toByteOffset: at + count - 1, as: UInt8.self)
    endProperty(length: count)
  }

  mutating func propertyCell(_ name: StaticString, _ value: UInt32) {
    let at = beginProperty(name, length: 4)
    guard !failed else { return }
    be32(structure.advanced(by: at), value)
    endProperty(length: 4)
  }

  mutating func propertyEmpty(_ name: StaticString) {
    _ = beginProperty(name, length: 0)
    endProperty(length: 0)
  }

  /// Two NUL-terminated strings in sequence.
  mutating func propertyList2(_ name: StaticString, _ a: StaticString, _ b: StaticString) {
    let la = a.utf8CodeUnitCount + 1
    let lb = b.utf8CodeUnitCount + 1
    let length = la + lb
    let at = beginProperty(name, length: length)
    guard !failed else { return }
    _ = putBytes(structure.advanced(by: at), a)
    _ = putBytes(structure.advanced(by: at + la), b)
    endProperty(length: length)
  }

  /// A string-list property: each string NUL-terminated in sequence.
  mutating func propertyList3(
    _ name: StaticString, _ a: StaticString, _ b: StaticString, _ c: StaticString
  ) {
    let la = a.utf8CodeUnitCount + 1
    let lb = b.utf8CodeUnitCount + 1
    let lc = c.utf8CodeUnitCount + 1
    let length = la + lb + lc
    let at = beginProperty(name, length: length)
    guard !failed else { return }
    _ = putBytes(structure.advanced(by: at), a)
    _ = putBytes(structure.advanced(by: at + la), b)
    _ = putBytes(structure.advanced(by: at + la + lb), c)
    endProperty(length: length)
  }

  /// Four NUL-terminated strings in sequence.
  mutating func propertyList4(
    _ name: StaticString, _ a: StaticString, _ b: StaticString,
    _ c: StaticString, _ d: StaticString
  ) {
    let la = a.utf8CodeUnitCount + 1
    let lb = b.utf8CodeUnitCount + 1
    let lc = c.utf8CodeUnitCount + 1
    let ld = d.utf8CodeUnitCount + 1
    let length = la + lb + lc + ld
    let at = beginProperty(name, length: length)
    guard !failed else { return }
    _ = putBytes(structure.advanced(by: at), a)
    _ = putBytes(structure.advanced(by: at + la), b)
    _ = putBytes(structure.advanced(by: at + la + lb), c)
    _ = putBytes(structure.advanced(by: at + la + lb + lc), d)
    endProperty(length: length)
  }

  /// One interrupt specifier: kind, number and trigger cells.
  mutating func interrupt(_ name: StaticString, kind: UInt32, number: UInt32, trigger: UInt32) {
    let at = beginProperty(name, length: 12)
    guard !failed else { return }
    be32(structure.advanced(by: at), kind)
    be32(structure.advanced(by: at + 4), number)
    be32(structure.advanced(by: at + 8), trigger)
    endProperty(length: 12)
  }

  /// A 16-byte `reg` of one entry in the root bus's two-cell form.
  mutating func reg64(_ name: StaticString, base: UInt64, bytes: UInt64) {
    let at = beginProperty(name, length: 16)
    guard !failed else { return }
    put64be(structure.advanced(by: at), base)
    put64be(structure.advanced(by: at + 8), bytes)
    endProperty(length: 16)
  }

  mutating func finish() {
    token(9)
  }
}

// MARK: - SMBIOS memory evidence

func byteAt(_ table: UnsafeRawPointer, _ at: Int) -> UInt64 {
  UInt64(table.load(fromByteOffset: at, as: UInt8.self))
}

func little16(_ table: UnsafeRawPointer, _ at: Int) -> UInt64 {
  byteAt(table, at) | (byteAt(table, at + 1) << 8)
}

func little32(_ table: UnsafeRawPointer, _ at: Int) -> UInt64 {
  little16(table, at) | (little16(table, at + 2) << 16)
}

func little64(_ table: UnsafeRawPointer, _ at: Int) -> UInt64 {
  little32(table, at) | (little32(table, at + 4) << 32)
}

/// Volatile bytes one SMBIOS memory device (type 17) of `length` formatted
/// bytes at `at` provides. An empty socket, an unknown size and a part that
/// is storage rather than memory provide none.
func smbiosMemoryDeviceSize(_ table: UnsafeRawPointer, at: Int, length: Int) -> UInt64 {
  guard length >= 0x0e else { return 0 }
  // Memory type 0x1f is a logical non-volatile device; technologies 5 to 7
  // are memory only by the volatile size they state.
  if length >= 0x13, table.load(fromByteOffset: at + 0x12, as: UInt8.self) == 0x1f { return 0 }
  if length >= 0x29, (5...7).contains(table.load(fromByteOffset: at + 0x28, as: UInt8.self)) {
    guard length >= 0x3c else { return 0 }
    let volatile = little64(table, at + 0x34)
    return volatile == UInt64.max ? 0 : volatile
  }
  let size = little16(table, at + 0x0c)
  switch size {
  case 0, 0xffff: return 0
  case 0x7fff:
    guard length >= 0x20 else { return 0 }
    return (little32(table, at + 0x1c) & 0x7fff_ffff) << 20
  default:
    return size & 0x8000 != 0 ? (size & 0x7fff) << 10 : size << 20
  }
}

/// Bytes of memory the memory devices of an SMBIOS structure table state,
/// or nil when the table is damaged or holds no memory device. The table is
/// read up to its end-of-table structure or its stated end.
func smbiosMemoryDeviceBytes(_ table: UnsafeRawPointer, bytes: Int) -> UInt64? {
  var at = 0
  var total: UInt64 = 0
  var devices = false
  while at < bytes {
    guard bytes - at >= 4 else { return nil }
    let type = table.load(fromByteOffset: at, as: UInt8.self)
    let length = Int(table.load(fromByteOffset: at + 1, as: UInt8.self))
    guard length >= 4, length <= bytes - at else { return nil }
    if type == 127 { break }
    if type == 17 {
      devices = true
      let (sum, overflow) = total.addingReportingOverflow(
        smbiosMemoryDeviceSize(table, at: at, length: length))
      total = overflow ? UInt64.max : sum
    }
    // The strings behind the formatted area end with two zero bytes.
    var next = at + length
    while true {
      guard bytes - next >= 2 else { return nil }
      if table.load(fromByteOffset: next, as: UInt8.self) == 0,
        table.load(fromByteOffset: next + 1, as: UInt8.self) == 0
      { break }
      next += 1
    }
    at = next + 2
  }
  return devices ? total : nil
}

/// Where an SMBIOS entry point says its structure table is. The 64-bit
/// entry point is read first by the caller; either form must checksum
/// exactly before its address is used. A table larger than one MiB is not
/// QEMU's machine description and is refused rather than scanned.
func smbiosStructureTable(_ entry: UnsafeRawPointer) -> (address: UInt64, length: UInt64)? {
  func sums(_ from: Int, _ count: Int) -> Bool {
    var sum: UInt8 = 0
    for index in 0..<count { sum &+= entry.load(fromByteOffset: from + index, as: UInt8.self) }
    return sum == 0
  }
  var result: (address: UInt64, length: UInt64)?
  if entry.load(as: UInt8.self) == 0x5f, entry.load(fromByteOffset: 1, as: UInt8.self) == 0x53,
    entry.load(fromByteOffset: 2, as: UInt8.self) == 0x4d,
    entry.load(fromByteOffset: 3, as: UInt8.self) == 0x33,
    entry.load(fromByteOffset: 4, as: UInt8.self) == 0x5f
  {
    let length = Int(entry.load(fromByteOffset: 6, as: UInt8.self))
    guard length >= 0x18, length <= 0x20, sums(0, length) else { return nil }
    result = (little64(entry, 0x10), little32(entry, 0x0c))
  } else if entry.load(as: UInt8.self) == 0x5f, entry.load(fromByteOffset: 1, as: UInt8.self) == 0x53,
    entry.load(fromByteOffset: 2, as: UInt8.self) == 0x4d,
    entry.load(fromByteOffset: 3, as: UInt8.self) == 0x5f
  {
    let length = Int(entry.load(fromByteOffset: 5, as: UInt8.self))
    guard length >= 0x1e, length <= 0x1f, sums(0, length),
      entry.load(fromByteOffset: 0x10, as: UInt8.self) == 0x5f,
      entry.load(fromByteOffset: 0x11, as: UInt8.self) == 0x44,
      entry.load(fromByteOffset: 0x12, as: UInt8.self) == 0x4d,
      entry.load(fromByteOffset: 0x13, as: UInt8.self) == 0x49,
      entry.load(fromByteOffset: 0x14, as: UInt8.self) == 0x5f,
      sums(0x10, 0x0f)
    else { return nil }
    result = (little32(entry, 0x18), little16(entry, 0x16))
  }
  guard let result, result.address != 0, result.length != 0,
    result.length <= 1_048_576, result.length <= UInt64.max - result.address
  else { return nil }
  return result
}

// MARK: - ACPI evidence

/// Facts collected from the machine's ACPI MADT.
struct MachineInterruptFacts {
  var processorCount = 0
  var distributor: UInt64 = 0
  var redistributorBase: UInt64 = 0
  var redistributorBytes: UInt64 = 0
  var translationService: UInt64 = 0

  init() {}
}

/// Reads the enabled processors' MPIDR values and the machine's GIC facts
/// out of a MADT (`table` at its first byte, `bytes` its stated length or
/// more). Writes at most `capacity` MPIDR values to `processors` and
/// returns the facts; anything absent is zero. Entry layouts follow ACPI's
/// interrupt controller structure definitions: GICC type 11 with flags at
/// offset 12 (bit 0 enabled) and MPIDR at 68, GICD type 12 with its base
/// at 8, GICR type 14 with the region base at 4 and length at 12, ITS type
/// 15 with its base at 8.
func readMADT(
  _ table: UnsafeRawPointer, bytes: Int,
  processors: UnsafeMutablePointer<UInt64>, capacity: Int
) -> MachineInterruptFacts {
  var facts = MachineInterruptFacts()
  guard bytes >= 44 else { return facts }
  var cursor = 44
  while cursor + 2 <= bytes {
    let type = table.load(fromByteOffset: cursor, as: UInt8.self)
    let length = Int(table.load(fromByteOffset: cursor + 1, as: UInt8.self))
    guard length >= 2, cursor + length <= bytes else { break }
    if type == 11, length >= 76 {
      let flags = table.loadUnaligned(fromByteOffset: cursor + 12, as: UInt32.self)
      // Enabled, or online-capable without being enabled (ACPI 6.5: the two
      // exclude each other); both are processors the machine states.
      let usable = flags & 1 != 0 || (flags & 8 != 0 && flags & 1 == 0)
      if usable {
        if facts.processorCount < capacity {
          processors[facts.processorCount] = table.loadUnaligned(
            fromByteOffset: cursor + 68, as: UInt64.self)
        }
        // Past capacity the count still rises, so the caller fails closed
        // rather than publish a tree missing processors.
        facts.processorCount += 1
      }
    } else if type == 12, length >= 24, facts.distributor == 0 {
      facts.distributor = table.loadUnaligned(fromByteOffset: cursor + 8, as: UInt64.self)
    } else if type == 14, length >= 16, facts.redistributorBase == 0 {
      facts.redistributorBase = table.loadUnaligned(fromByteOffset: cursor + 4, as: UInt64.self)
      facts.redistributorBytes = UInt64(
        table.loadUnaligned(fromByteOffset: cursor + 12, as: UInt32.self))
    } else if type == 15, length >= 20, facts.translationService == 0 {
      facts.translationService = table.loadUnaligned(fromByteOffset: cursor + 8, as: UInt64.self)
    }
    cursor += length
  }
  return facts
}

/// The machine's RAM size for the memory node: QEMU `virt` RAM is one
/// contiguous block at 0x4000_0000, so the size is the highest end of any
/// conventional-memory descriptor minus that base. `descriptors` is the
/// memory map's first descriptor, `mapBytes` the bytes the call filled and
/// `stride` the descriptor size it reported. Zero when no conventional
/// memory covers the base.
func machineMemoryBytes(
  _ descriptors: UnsafeRawPointer, mapBytes: Int, stride: Int
) -> UInt64 {
  let base: UInt64 = 0x4000_0000
  guard stride >= 40, mapBytes >= stride else { return 0 }
  var end: UInt64 = 0
  var covered = false
  var cursor = 0
  while cursor + stride <= mapBytes {
    let entry = descriptors.advanced(by: cursor)
    let type = entry.loadUnaligned(as: UInt32.self)
    let start = entry.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
    let pages = entry.loadUnaligned(fromByteOffset: 24, as: UInt64.self)
    if type == 7, pages != 0 {
      let limit = start &+ (pages &<< 12)
      if limit > end { end = limit }
      if start <= base, limit > base { covered = true }
    }
    cursor += stride
  }
  guard covered, end > base else { return 0 }
  return end - base
}

/// Facts collected from the machine's ACPI IORT about its SMMUv3. The
/// interrupt numbers are the IORT's GSIVs; the device tree carries them in
/// its event, PRI, command-sync and error order.
struct MachineSmmuv3Facts {
  var base: UInt64 = 0
  var event: UInt32 = 0
  var pri: UInt32 = 0
  var sync: UInt32 = 0
  var gerr: UInt32 = 0

  init() {}
}

/// Reads the one SMMUv3 node of an IORT (`table` at its first byte, `bytes`
/// its stated length or more). Returns nil when the node array is malformed,
/// has no SMMUv3 or has more than one: publishing only one of several would
/// make the PCI translation map false. The node layout is the fixed 68-byte
/// SMMUv3 format, before any ID mappings it carries.
func readIORTSmmuv3(_ table: UnsafeRawPointer, bytes: Int) -> MachineSmmuv3Facts? {
  guard bytes >= 48 else { return nil }
  let count = Int(table.loadUnaligned(fromByteOffset: 36, as: UInt32.self))
  var cursor = Int(table.loadUnaligned(fromByteOffset: 40, as: UInt32.self))
  guard cursor >= 48 else { return nil }
  var found: MachineSmmuv3Facts?
  for _ in 0..<count {
    guard cursor + 16 <= bytes else { return nil }
    let type = table.load(fromByteOffset: cursor, as: UInt8.self)
    let length = Int(table.loadUnaligned(fromByteOffset: cursor + 1, as: UInt16.self))
    guard length >= 16, cursor + length <= bytes else { return nil }
    if type == 4 {
      // The tree has one machine-wide translation unit. Multiple SMMUs are
      // outside the fixed QEMU machine this evidence describes; publishing
      // only one would make the translation map false.
      guard length >= 68, found == nil else { return nil }
      var facts = MachineSmmuv3Facts()
      facts.base = table.loadUnaligned(fromByteOffset: cursor + 16, as: UInt64.self)
      facts.event = table.loadUnaligned(fromByteOffset: cursor + 44, as: UInt32.self)
      facts.pri = table.loadUnaligned(fromByteOffset: cursor + 48, as: UInt32.self)
      facts.gerr = table.loadUnaligned(fromByteOffset: cursor + 52, as: UInt32.self)
      facts.sync = table.loadUnaligned(fromByteOffset: cursor + 56, as: UInt32.self)
      guard facts.base != 0, facts.event != 0, facts.pri != 0,
        facts.sync != 0, facts.gerr != 0
      else { return nil }
      found = facts
    }
    cursor += length
  }
  return found
}

// MARK: - The tree

/// Writes the machine's flattened device tree into `output` (zero-filled by
/// the caller, `capacity` bytes; 32 KiB holds the most processors the caller
/// admits) using `strings` as scratch for the strings block (1 KiB serves
/// every machine). Returns the tree's length, or zero when the buffers do not
/// hold it or the facts are not a machine: memory, at least one processor, a
/// GIC with its translation service and the machine's SMMU are required.
/// QEMU's phandle allocation is reproduced: the fixed clock is 0x8000, the
/// processors count downward from there, and the interrupt controller,
/// translation service, SMMU and GPIO controller follow. The root references
/// the controller and the PCI host the translation service and SMMU.
func buildMachineTree(
  output: UnsafeMutableRawPointer, capacity: Int,
  strings: UnsafeMutableRawPointer, stringsCapacity: Int,
  memoryBase: UInt64, memoryBytes: UInt64,
  processors: UnsafePointer<UInt64>, processorCount: Int,
  facts: MachineInterruptFacts, smmu: MachineSmmuv3Facts
) -> Int {
  guard memoryBase != 0, memoryBytes != 0, processorCount > 0,
    facts.distributor != 0, facts.redistributorBase != 0, facts.redistributorBytes != 0,
    facts.translationService != 0, smmu.base != 0
  else { return 0 }
  // QEMU numbers the fixed clock first, then the processor nodes in
  // reverse order, then the interrupt controller, translation service,
  // SMMU and GPIO controller. These are arbitrary identifiers, but using
  // the same allocation keeps the machine statement exact and keeps them
  // clear of small integers other properties carry as ordinary numbers.
  let clockPhandle: UInt32 = 0x8000
  let intcPhandle = clockPhandle + UInt32(processorCount) + 1
  let itsPhandle = intcPhandle + 1
  let smmuPhandle = intcPhandle + 2
  let gpioPhandle = intcPhandle + 3

  // The 40-byte header and the 16 bytes of an empty memory reserve map
  // precede the structure block, which is written in place.
  let structureAt = 56
  var writer = TreeWriter(
    structure: output.advanced(by: structureAt), structureCapacity: capacity - structureAt,
    strings: strings, stringsCapacity: stringsCapacity)

  writer.beginNode("")
  writer.propertyCell("#address-cells", 2)
  writer.propertyCell("#size-cells", 2)
  writer.propertyCell("interrupt-parent", intcPhandle)
  writer.property("compatible", "linux,dummy-virt")
  writer.property("model", "linux,dummy-virt")
  writer.propertyEmpty("dma-coherent")

  // memory@<base>: the RAM block the memory map states.
  writer.beginNodeAt("memory", unit: memoryBase)
  writer.property("device_type", "memory")
  let at = writer.beginProperty("reg", length: 16)
  guard !writer.failed else { return 0 }
  put64be(writer.structure.advanced(by: at), memoryBase)
  put64be(writer.structure.advanced(by: at + 8), memoryBytes)
  writer.endProperty(length: 16)
  writer.endNode()

  // cpus: one node per MADT-enabled processor, as QEMU states them. The
  // machine `run.sh` starts uses QEMU's `max` processor, whose device-tree
  // statement is the cortex-a57 description below; its cpu-map is the flat
  // socket/cluster topology `virt` gives the machine's symmetric processors.
  writer.beginNode("cpus")
  writer.propertyCell("#address-cells", 1)
  writer.propertyCell("#size-cells", 0)
  writer.beginNode("cpu-map")
  writer.beginNode("socket0")
  writer.beginNode("cluster0")
  for index in 0..<processorCount {
    writer.beginNodeNumbered("core", index: UInt64(index))
    writer.propertyCell("cpu", clockPhandle + UInt32(processorCount - index))
    writer.endNode()
  }
  writer.endNode()
  writer.endNode()
  writer.endNode()
  for index in 0..<processorCount {
    let mpidr = processors[index]
    writer.beginNodeAt("cpu", unit: mpidr & 0xffff_ffff)
    writer.property("device_type", "cpu")
    writer.property("compatible", "arm,cortex-a57")
    writer.property("enable-method", "psci")
    writer.propertyCell("reg", UInt32(truncatingIfNeeded: mpidr))
    writer.propertyCell("phandle", clockPhandle + UInt32(processorCount - index))
    writer.propertyCell("next-level-cache", 0)
    writer.propertyCell("i-cache-sets", 0x100)
    writer.propertyCell("i-cache-size", 0x1_0000)
    writer.propertyCell("i-cache-block-size", 0x40)
    writer.propertyCell("d-cache-sets", 0x100)
    writer.propertyCell("d-cache-size", 0x1_0000)
    writer.propertyCell("d-cache-block-size", 0x40)
    writer.endNode()
  }
  writer.endNode()

  // PSCI as QEMU declares it for the machine: the secure monitor conduit
  // and the 64-bit v1.0 function identifiers of an AArch64 processor.
  writer.beginNode("psci")
  writer.propertyList3("compatible", "arm,psci-1.0", "arm,psci-0.2", "arm,psci")
  writer.property("method", "smc")
  writer.propertyCell("cpu_suspend", 0xc400_0001)
  writer.propertyCell("cpu_off", 0x8400_0002)
  writer.propertyCell("cpu_on", 0xc400_0003)
  writer.propertyCell("migrate", 0xc400_0005)
  writer.endNode()

  // The GICv3 the MADT states, with its redistributor region and, when the
  // machine has one, the interrupt translation service as its child.
  writer.beginNodeAt("intc", unit: facts.distributor)
  writer.property("compatible", "arm,gic-v3")
  writer.propertyEmpty("interrupt-controller")
  writer.propertyCell("#interrupt-cells", 3)
  writer.propertyCell("#address-cells", 2)
  writer.propertyCell("#size-cells", 2)
  writer.propertyCell("#redistributor-regions", 1)
  writer.propertyCell("phandle", intcPhandle)
  writer.propertyEmpty("ranges")
  // The virtual-interface maintenance interrupt every processor shares:
  // PPI 9, level-triggered high, as QEMU states it for this machine.
  writer.interrupt("interrupts", kind: 1, number: 9, trigger: 4)
  let reg = writer.beginProperty("reg", length: 32)
  guard !writer.failed else { return 0 }
  put64be(writer.structure.advanced(by: reg), facts.distributor)
  put64be(writer.structure.advanced(by: reg + 8), 0x1_0000)
  put64be(writer.structure.advanced(by: reg + 16), facts.redistributorBase)
  put64be(writer.structure.advanced(by: reg + 24), facts.redistributorBytes)
  writer.endProperty(length: 32)
  if facts.translationService != 0 {
    writer.beginNodeAt("its", unit: facts.translationService)
    writer.property("compatible", "arm,gic-v3-its")
    writer.propertyEmpty("msi-controller")
    writer.propertyCell("phandle", itsPhandle)
    writer.propertyCell("#msi-cells", 1)
    let itsReg = writer.beginProperty("reg", length: 16)
    guard !writer.failed else { return 0 }
    put64be(writer.structure.advanced(by: itsReg), facts.translationService)
    put64be(writer.structure.advanced(by: itsReg + 8), 0x2_0000)
    writer.endProperty(length: 16)
    writer.endNode()
  }
  writer.endNode()

  // The architectural timer: PPI specifiers in the binding's order
  // (secure EL1, non-secure EL1, virtual, EL2 physical and EL2 virtual),
  // level-triggered high, matching what QEMU's own statement of the `max`
  // processor carries.
  writer.beginNode("timer")
  writer.propertyList2("compatible", "arm,armv8-timer", "arm,armv7-timer")
  writer.propertyEmpty("always-on")
  let timerInts = writer.beginProperty("interrupts", length: 60)
  guard !writer.failed else { return 0 }
  for index in 0..<5 {
    let number: UInt32
    if index == 0 { number = 13 }
    else if index == 1 { number = 14 }
    else if index == 2 { number = 11 }
    else if index == 3 { number = 10 }
    else { number = 12 }
    let cell = writer.structure.advanced(by: timerInts + index * 12)
    be32(cell, 1)
    be32(cell.advanced(by: 4), number)
    be32(cell.advanced(by: 8), 4)
  }
  writer.endProperty(length: 60)
  writer.endNode()

  // The performance monitor the machine's processors share: PPI 7,
  // level-triggered high, as QEMU states it for this machine.
  writer.beginNode("pmu")
  writer.property("compatible", "arm,armv8-pmuv3")
  writer.interrupt("interrupts", kind: 1, number: 7, trigger: 4)
  writer.endNode()

  // The machine-wide SMMUv3. Its interrupt ordering in the tree is the
  // binding's event, PRI, command-sync and error order; QEMU's contiguous
  // GSIVs make those numbers 74 through 77 on `virt`.
  writer.beginNodeAt("smmuv3", unit: smmu.base)
  writer.property("compatible", "arm,smmu-v3")
  let smmuReg = writer.beginProperty("reg", length: 16)
  guard !writer.failed else { return 0 }
  put64be(writer.structure.advanced(by: smmuReg), smmu.base)
  put64be(writer.structure.advanced(by: smmuReg + 8), 0x2_0000)
  writer.endProperty(length: 16)
  let smmuInts = writer.beginProperty("interrupts", length: 48)
  guard !writer.failed else { return 0 }
  for index in 0..<4 {
    let number: UInt32
    if index == 0 { number = smmu.event }
    else if index == 1 { number = smmu.pri }
    else if index == 2 { number = smmu.sync }
    else { number = smmu.gerr }
    let cell = writer.structure.advanced(by: smmuInts + index * 12)
    be32(cell, 0)
    be32(cell.advanced(by: 4), number)
    be32(cell.advanced(by: 8), 1)
  }
  writer.endProperty(length: 48)
  writer.propertyList4("interrupt-names", "eventq", "priq", "cmdq-sync", "gerror")
  writer.propertyEmpty("dma-coherent")
  writer.propertyCell("#iommu-cells", 1)
  writer.propertyCell("phandle", smmuPhandle)
  writer.endNode()

  // The GPEX PCIe host bridge. Its node name is the low MMIO base, while
  // `reg` names the high ECAM window: this is the fixed layout of QEMU's
  // 64-bit `virt` machine. The interrupt map is the standard four-slot
  // swizzle; parent interrupt entries carry the interrupt controller's two
  // unit-address cells before its three interrupt cells.
  writer.beginNodeAt("pcie", unit: 0x1000_0000)
  writer.property("compatible", "pci-host-ecam-generic")
  writer.property("device_type", "pci")
  writer.propertyCell("#address-cells", 3)
  writer.propertyCell("#size-cells", 2)
  writer.propertyCell("linux,pci-domain", 0)
  // bus-range is two cells: first bus zero, last bus 255.
  do {
    let at = writer.beginProperty("bus-range", length: 8)
    guard !writer.failed else { return 0 }
    be32(writer.structure.advanced(by: at), 0)
    be32(writer.structure.advanced(by: at + 4), 255)
    writer.endProperty(length: 8)
  }
  writer.propertyEmpty("dma-coherent")
  let msi = writer.beginProperty("msi-map", length: 16)
  guard !writer.failed else { return 0 }
  for index in 0..<4 {
    let value: UInt32 = index == 1 ? itsPhandle : index == 3 ? 0x1_0000 : 0
    be32(writer.structure.advanced(by: msi + index * 4), value)
  }
  writer.endProperty(length: 16)
  let ecam = writer.beginProperty("reg", length: 16)
  guard !writer.failed else { return 0 }
  put64be(writer.structure.advanced(by: ecam), 0x40_1000_0000)
  put64be(writer.structure.advanced(by: ecam + 8), 0x1000_0000)
  writer.endProperty(length: 16)

  let ranges = writer.beginProperty("ranges", length: 84)
  guard !writer.failed else { return 0 }
  let rangeCells: InlineArray<21, UInt32> = [
    0x0100_0000, 0, 0, 0, 0x3eff_0000, 0, 0x1_0000,
    0x0200_0000, 0, 0x1000_0000, 0, 0x1000_0000, 0, 0x2eff_0000,
    0x0300_0000, 0x80, 0, 0x80, 0, 0x80, 0,
  ]
  for index in 0..<21 {
    be32(writer.structure.advanced(by: ranges + index * 4), rangeCells[index])
  }
  writer.endProperty(length: 84)
  writer.propertyCell("#interrupt-cells", 1)

  let mask = writer.beginProperty("interrupt-map-mask", length: 16)
  guard !writer.failed else { return 0 }
  be32(writer.structure.advanced(by: mask), 0x1800)
  be32(writer.structure.advanced(by: mask + 4), 0)
  be32(writer.structure.advanced(by: mask + 8), 0)
  be32(writer.structure.advanced(by: mask + 12), 7)
  writer.endProperty(length: 16)
  let interruptMap = writer.beginProperty("interrupt-map", length: 640)
  guard !writer.failed else { return 0 }
  var interruptAt = interruptMap
  for slot in 0..<4 {
    for pin in 0..<4 {
      let irq = UInt32(3 + ((pin + slot) & 3))
      let values: InlineArray<10, UInt32> = [
        UInt32(slot * 0x800), 0, 0, UInt32(pin + 1), intcPhandle,
        0, 0, 0, irq, 4,
      ]
      for index in 0..<10 {
        be32(writer.structure.advanced(by: interruptAt + index * 4), values[index])
      }
      interruptAt += 40
    }
  }
  writer.endProperty(length: 640)
  let iommu = writer.beginProperty("iommu-map", length: 16)
  guard !writer.failed else { return 0 }
  for index in 0..<4 {
    let value: UInt32 = index == 1 ? smmuPhandle : index == 3 ? 0x1_0000 : 0
    be32(writer.structure.advanced(by: iommu + index * 4), value)
  }
  writer.endProperty(length: 16)
  writer.endNode()

  // The machine's console UART and firmware configuration device, at the
  // addresses the `virt` design fixes for them.
  writer.beginNodeAt("pl011", unit: 0x900_0000)
  writer.propertyList2("compatible", "arm,pl011", "arm,primecell")
  writer.reg64("reg", base: 0x900_0000, bytes: 0x1000)
  writer.interrupt("interrupts", kind: 0, number: 1, trigger: 4)
  writer.propertyList2("clock-names", "uartclk", "apb_pclk")
  do {
    let at = writer.beginProperty("clocks", length: 8)
    guard !writer.failed else { return 0 }
    be32(writer.structure.advanced(by: at), clockPhandle)
    be32(writer.structure.advanced(by: at + 4), clockPhandle)
    writer.endProperty(length: 8)
  }
  writer.endNode()

  // The real-time clock and the GPIO the power key is wired to, at the
  // addresses the `virt` design fixes for them; both run on the machine's
  // 24 MHz peripheral clock.
  writer.beginNodeAt("pl031", unit: 0x901_0000)
  writer.propertyList2("compatible", "arm,pl031", "arm,primecell")
  writer.reg64("reg", base: 0x901_0000, bytes: 0x1000)
  writer.interrupt("interrupts", kind: 0, number: 2, trigger: 4)
  writer.property("clock-names", "apb_pclk")
  writer.propertyCell("clocks", clockPhandle)
  writer.endNode()

  writer.beginNodeAt("pl061", unit: 0x903_0000)
  writer.propertyList2("compatible", "arm,pl061", "arm,primecell")
  writer.reg64("reg", base: 0x903_0000, bytes: 0x1000)
  writer.interrupt("interrupts", kind: 0, number: 7, trigger: 4)
  writer.propertyEmpty("gpio-controller")
  writer.propertyCell("#gpio-cells", 2)
  writer.property("clock-names", "apb_pclk")
  writer.propertyCell("clocks", clockPhandle)
  writer.propertyCell("phandle", gpioPhandle)
  writer.endNode()

  // The machine's power key: GPIO line 3 of the pl061, as QEMU wires it.
  writer.beginNode("gpio-keys")
  writer.property("compatible", "gpio-keys")
  writer.beginNode("poweroff")
  writer.property("label", "GPIO Key Poweroff")
  do {
    let at = writer.beginProperty("gpios", length: 12)
    guard !writer.failed else { return 0 }
    be32(writer.structure.advanced(by: at), gpioPhandle)
    be32(writer.structure.advanced(by: at + 4), 3)
    be32(writer.structure.advanced(by: at + 8), 0)
    writer.endProperty(length: 12)
  }
  writer.propertyCell("linux,code", 0x74)
  writer.endNode()
  writer.endNode()

  writer.beginNodeAt("fw-cfg", unit: 0x902_0000)
  writer.property("compatible", "qemu,fw-cfg-mmio")
  writer.propertyEmpty("dma-coherent")
  writer.reg64("reg", base: 0x902_0000, bytes: 0x18)
  writer.endNode()

  // The platform bus and the machine's thirty-two virtio-mmio transports,
  // each with its edge-triggered interrupt as QEMU wires them. A transport
  // no device is attached to is still part of the machine.
  writer.beginNodeAt("platform-bus", unit: 0xc00_0000)
  writer.propertyList2("compatible", "qemu,platform", "simple-bus")
  writer.propertyCell("#address-cells", 1)
  writer.propertyCell("#size-cells", 1)
  writer.propertyCell("interrupt-parent", intcPhandle)
  do {
    let at = writer.beginProperty("ranges", length: 16)
    guard !writer.failed else { return 0 }
    be32(writer.structure.advanced(by: at), 0)
    be32(writer.structure.advanced(by: at + 4), 0)
    be32(writer.structure.advanced(by: at + 8), 0x0c00_0000)
    be32(writer.structure.advanced(by: at + 12), 0x200_0000)
    writer.endProperty(length: 16)
  }
  writer.endNode()

  for slot: UInt64 in 0..<32 {
    writer.beginNodeAt("virtio_mmio", unit: 0xa00_0000 + slot * 0x200)
    writer.property("compatible", "virtio,mmio")
    writer.propertyEmpty("dma-coherent")
    writer.reg64("reg", base: 0xa00_0000 + slot * 0x200, bytes: 0x200)
    writer.interrupt("interrupts", kind: 0, number: UInt32(16 + slot), trigger: 1)
    writer.endNode()
  }

  // The two fixed flash banks firmware is booted from.
  writer.beginNodeAt("flash", unit: 0)
  writer.property("compatible", "cfi-flash")
  writer.propertyCell("bank-width", 4)
  do {
    let at = writer.beginProperty("reg", length: 32)
    guard !writer.failed else { return 0 }
    put64be(writer.structure.advanced(by: at), 0)
    put64be(writer.structure.advanced(by: at + 8), 0x400_0000)
    put64be(writer.structure.advanced(by: at + 16), 0x400_0000)
    put64be(writer.structure.advanced(by: at + 24), 0x400_0000)
    writer.endProperty(length: 32)
  }
  writer.endNode()

  // The 24 MHz fixed peripheral clock the primecell devices run on.
  writer.beginNode("apb-pclk")
  writer.property("compatible", "fixed-clock")
  writer.propertyCell("#clock-cells", 0)
  writer.propertyCell("clock-frequency", 0x016e_3600)
  writer.property("clock-output-names", "clk24mhz")
  writer.propertyCell("phandle", clockPhandle)
  writer.endNode()

  // The console aliases firmware would have chosen for the machine's one
  // UART. QEMU also puts entropy and address-randomness seeds in `chosen`;
  // those are generated afresh by the machine on every boot and are not
  // fixed facts this stand-in may fabricate.
  writer.beginNode("aliases")
  writer.property("serial0", "/pl011@9000000")
  writer.endNode()
  writer.beginNode("chosen")
  writer.property("stdout-path", "/pl011@9000000")
  writer.endNode()

  writer.endNode()  // the root
  writer.finish()
  guard !writer.failed else { return 0 }

  let stringsAt = structureAt + writer.structureLength
  let total = stringsAt + writer.stringsLength
  guard total <= capacity else { return 0 }
  for index in 0..<writer.stringsLength {
    output.storeBytes(
      of: strings.load(fromByteOffset: index, as: UInt8.self),
      toByteOffset: stringsAt + index, as: UInt8.self)
  }
  be32(output, 0xd00d_feed)
  be32(output.advanced(by: 4), UInt32(total))
  be32(output.advanced(by: 8), UInt32(structureAt))
  be32(output.advanced(by: 12), UInt32(stringsAt))
  be32(output.advanced(by: 16), 40)
  be32(output.advanced(by: 20), 17)
  be32(output.advanced(by: 24), 16)
  be32(output.advanced(by: 28), 0)
  be32(output.advanced(by: 32), UInt32(writer.stringsLength))
  be32(output.advanced(by: 36), UInt32(writer.structureLength))
  return total
}
