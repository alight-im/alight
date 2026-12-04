import KCore

// The static ACPI tables as the kernel reads them at the memory stage
// (Tarwin §6.7): bytes of physical memory reached through the direct map,
// indexed by physical address. Every length and checksum is validated
// before what it covers is read; a malformed table is absent, never
// guessed at. Nothing here allocates or blocks.

/// One validated table of the firmware's ACPI set.
public struct ACPITable: Equatable, Sendable {
  /// Physical address of the table's first byte.
  public let physical: UInt64
  /// The table's length in bytes as its header states it, proven within
  /// the byte source the caller supplied.
  public let length: UInt64
  /// Whether the table's own checksum holds. A root directory whose
  /// checksum fails has no children; a child's checksum failure makes the
  /// child absent.
  @_semantics("tarwin.context.any")
  public init(physical: UInt64, length: UInt64) {
    self.physical = physical
    self.length = length
  }
}

/// Whether the `width` bytes of `bytes` starting at `at` sum to zero mod
/// 256, the ACPI checksum contract. The caller proved `at + width` within
/// the source.
@_semantics("tarwin.context.any")
private func checksumHolds<S: ByteSource>(_ bytes: S, at: UInt64, width: UInt64) -> Bool {
  var sum: UInt8 = 0
  var index: UInt64 = 0
  while index < width {
    sum &+= bytes.byteAt(at + index)
    index += 1
  }
  return sum == 0
}

/// The root system description table the RSDP at physical address `rsdp`
/// names, validated. `isXSDT` is true when the root is the extended table
/// with 8-byte entries (revision 2 or later), false for the ACPI 1.0 root
/// with 4-byte entries. Nil when the pointer's own bytes do not validate:
/// the signature, both checksums and the length are the only evidence, and
/// a table reached through bad evidence is no table at all.
@_semantics("tarwin.context.any")
public func acpiRootTable<S: ByteSource>(
  rsdp: UInt64, in bytes: S
) -> (table: UInt64, isXSDT: Bool)? {
  // The first part of the descriptor is 20 bytes; a revision-2 descriptor
  // is at least 36. Everything past the source reads as nothing.
  guard rsdp & 15 == 0, rsdp <= bytes.byteCount(), bytes.byteCount() - rsdp >= 20
  else { return nil }
  let signature = little(bytes, at: rsdp, bytes: 8)
  guard signature == 0x2052_5450_2044_5352  // "RSD PTR " little-endian
  else { return nil }
  guard checksumHolds(bytes, at: rsdp, width: 20) else { return nil }
  let revision = bytes.byteAt(rsdp + 15)
  if revision < 2 {
    let rsdt = little(bytes, at: rsdp + 16, bytes: 4)
    guard rsdt != 0, rsdt & 3 == 0, rsdt < bytes.byteCount() else { return nil }
    return (rsdt, false)
  }
  // The extended fields start at byte 20; nothing may be read past the
  // source, so the longer descriptor is proven before it is read.
  guard bytes.byteCount() - rsdp >= 36 else { return nil }
  let width = little(bytes, at: rsdp + 20, bytes: 4)
  guard width >= 36, width <= bytes.byteCount() - rsdp,
    checksumHolds(bytes, at: rsdp, width: width)
  else { return nil }
  let xsdt = little(bytes, at: rsdp + 24, bytes: 8)
  guard xsdt != 0, xsdt & 3 == 0, xsdt < bytes.byteCount() else { return nil }
  return (xsdt, true)
}

/// Whether the standard 36-byte header at physical address `at` is a table
/// of `width` validated bytes: length within the source and the checksum
/// over the whole table. Returns the length, or nil.
@_semantics("tarwin.context.any")
private func tableLength<S: ByteSource>(_ bytes: S, at: UInt64) -> UInt64? {
  guard at <= bytes.byteCount(), bytes.byteCount() - at >= 36 else { return nil }
  let length = little(bytes, at: at + 4, bytes: 4)
  guard length >= 36, length <= bytes.byteCount() - at,
    checksumHolds(bytes, at: at, width: length)
  else { return nil }
  return length
}

/// The first table of signature `signature` (the four ASCII bytes in
/// little-endian order, as `little` reads them) in the root directory
/// `root` validates, proven: the directory's own header and checksum
/// first, then the child's. A directory that does not validate has no
/// children; an entry of zero is skipped, as firmware uses one for a
/// table it does not provide.
@_semantics("tarwin.context.any")
public func acpiChildTable<S: ByteSource>(
  root: UInt64, isXSDT: Bool, signature: UInt32, in bytes: S
) -> ACPITable? {
  guard let length = tableLength(bytes, at: root) else { return nil }
  let entryBytes: UInt64 = isXSDT ? 8 : 4
  let expected: UInt64 = isXSDT ? 0x5444_5358 : 0x5444_5352  // XSDT / RSDT
  guard little(bytes, at: root, bytes: 4) == expected else { return nil }
  var at = root + 36
  let end = root + length
  while at + entryBytes <= end {
    let child = little(bytes, at: at, bytes: entryBytes)
    at += entryBytes
    guard child != 0, child <= bytes.byteCount(), bytes.byteCount() - child >= 36
    else { continue }
    guard little(bytes, at: child, bytes: 4) == UInt64(signature) else { continue }
    guard let childLength = tableLength(bytes, at: child) else { continue }
    return ACPITable(physical: child, length: childLength)
  }
  return nil
}

/// The firmware's multiple-APIC table (signature `APIC`), the processor
/// inventory of §6.7's x64 enumeration, or nil when the pointer, the root
/// directory or the table itself does not validate. Convenience over the
/// two walks above, so the composition reads exactly one chain.
@_semantics("tarwin.context.any")
public func acpiMADT<S: ByteSource>(rsdp: UInt64, in bytes: S) -> ACPITable? {
  guard let root = acpiRootTable(rsdp: rsdp, in: bytes) else { return nil }
  return acpiChildTable(root: root.table, isXSDT: root.isXSDT, signature: 0x4349_5041, in: bytes)
}

/// The validated multiprocessor wakeup mailbox of the MADT (ACPI's type
/// 0x10 subtable). Firmware owns one 4 KiB aligned, 4 KiB memory-resident
/// mailbox in ACPI NVS memory; the composition proves that memory-map kind
/// before writing it. `resetVector` is kept as evidence for a later soft
/// reboot composition: version 1 permits the mailbox to be rearmed through
/// it when nonzero, but the boot-time start uses the mailbox once per
/// processor and never needs it.
public struct ACPIWakeupMailbox: Equatable, Sendable {
  public let physical: UInt64
  public let resetVector: UInt64

  @_semantics("tarwin.context.any")
  public init(physical: UInt64, resetVector: UInt64) {
    self.physical = physical
    self.resetVector = resetVector
  }
}

/// The multiprocessor wakeup mailbox the validated MADT `table` publishes,
/// or nil when it publishes none this kernel may use. Only exactly the ACPI
/// 6.6 shape is evidence: subtable length 24, mailbox version 1, reserved
/// word zero, and a nonzero 4 KiB-aligned mailbox whose whole page lies in
/// the byte source. Malformed type-0x10 evidence refuses the mechanism
/// rather than letting a later bytes-compatible entry be guessed at.
@_semantics("tarwin.context.any")
public func acpiWakeupMailbox<S: ByteSource>(
  madt table: ACPITable, in bytes: S
) -> ACPIWakeupMailbox? {
  guard table.length >= 44, table.physical <= bytes.byteCount(),
    table.length <= bytes.byteCount() - table.physical
  else { return nil }
  var at = table.physical + 44  // system-description header, address and flags
  let end = table.physical + table.length
  while at + 2 <= end {
    let type = bytes.byteAt(at)
    let width = UInt64(bytes.byteAt(at + 1))
    guard width >= 2, width <= end - at else { return nil }
    if type == 0x10 {
      guard width == 24,
        little(bytes, at: at + 2, bytes: 2) == 1,  // mailbox version
        little(bytes, at: at + 4, bytes: 4) == 0  // reserved
      else { return nil }
      let physical = little(bytes, at: at + 8, bytes: 8)
      guard physical != 0, physical & 4095 == 0,
        physical <= bytes.byteCount(), bytes.byteCount() - physical >= 4096
      else { return nil }
      return ACPIWakeupMailbox(
        physical: physical, resetVector: little(bytes, at: at + 16, bytes: 8))
    }
    at += width
  }
  return nil
}

/// The address space of the FADT reset register.
public enum ACPIResetSpace: UInt8, Equatable, Sendable {
  case systemMemory = 0
  case systemIO = 1
}

/// The validated FADT reset register: one byte written to one system-memory
/// or system-I/O address performs the platform reset.
public struct ACPIResetRegister: Equatable, Sendable {
  public let space: ACPIResetSpace
  public let address: UInt64
  public let value: UInt8

  @_semantics("tarwin.context.any")
  public init(space: ACPIResetSpace, address: UInt64, value: UInt8) {
    self.space = space
    self.address = address
    self.value = value
  }
}

/// The firmware's reset register, from the fixed ACPI description table
/// (signature `FACP`). Nil unless the table validates, is long enough to
/// hold the reset fields, states that the register is present, and gives
/// exactly the byte-wide register ACPI defines in system memory or system
/// I/O. Other address spaces (notably PCI configuration space) are absent
/// to this kernel rather than interpreted.
@_semantics("tarwin.context.any")
public func acpiResetRegister<S: ByteSource>(rsdp: UInt64, in bytes: S) -> ACPIResetRegister? {
  guard let root = acpiRootTable(rsdp: rsdp, in: bytes),
    let table = acpiChildTable(
      root: root.table, isXSDT: root.isXSDT, signature: 0x5043_4146, in: bytes),  // FACP
    table.length >= 129, bytes.byteAt(table.physical + 8) >= 2
  else { return nil }
  let flags = little(bytes, at: table.physical + 112, bytes: 4)
  guard flags & (1 << 10) != 0 else { return nil }
  let space: ACPIResetSpace
  switch bytes.byteAt(table.physical + 116) {
  case 0: space = .systemMemory
  case 1: space = .systemIO
  default: return nil
  }
  guard bytes.byteAt(table.physical + 117) == 8,  // bit width
    bytes.byteAt(table.physical + 118) == 0,  // bit offset
    bytes.byteAt(table.physical + 119) == 1  // byte access
  else { return nil }
  let address = little(bytes, at: table.physical + 120, bytes: 8)
  switch space {
  case .systemIO: if address > 0xffff { return nil }
  case .systemMemory: break
  }
  return ACPIResetRegister(space: space, address: address, value: bytes.byteAt(table.physical + 128))
}
