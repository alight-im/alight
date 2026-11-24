import KCore

/// The table identifies a remapping unit, not an isolation group or slot.
/// Its register window must also be reserved by the trusted platform
/// memory map.
public struct FirmwareAmdVi: Equatable {
  public let registers: DeviceRange
  /// The unit forwards address-translation-cache traffic (PCIe ATS).
  public let ats: Bool
  /// The device-table index the requester's transactions arrive under:
  /// itself, or the alias the firmware names for it.
  public let requester: UInt16
}

/// An interrupt source that is not a PCI function and that the firmware's
/// remapping table names by its own number: an I/O APIC by its identifier,
/// an HPET block by its number (Tarwin §18.1).
public enum FirmwareInterruptSource: Equatable, Sendable {
  case ioApic(UInt8)
  case timer(UInt8)
}

/// The unit that checks the interrupts of `source` and the device-table
/// index they arrive under (Tarwin §18.1): where its `AmdViInterruptTable`
/// is attached. Nil unless exactly one special-device entry of the segment
/// names the source; the table is otherwise held to what `firmwareAmdVi`
/// accepts. The entry's pass-through settings are not honoured: the kernel
/// remaps every interrupt of the source or blocks it.
public func firmwareAmdViInterruptSource<S: ByteSource>(
  _ table: S, segment: UInt16, source: FirmwareInterruptSource,
  reservedRegisters: (DeviceRange) -> Bool
) -> FirmwareAmdVi? {
  amdVi(table, segment: segment, requester: nil, source: source, reservedRegisters)
}

/// Conservative subset of the ACPI IVRS: the one unit of the selected
/// segment whose device entries cover the requester. Unity-mapped memory
/// blocks (IVMD), device settings that pass interrupts or system
/// management through, and unknown entries are rejected rather than
/// driving a device without the firmware's complete constraints. The
/// source must be the complete immutable table selected by the ACPI root.
public func firmwareAmdVi<S: ByteSource>(
  _ table: S, segment: UInt16, requester: UInt16,
  reservedRegisters: (DeviceRange) -> Bool
) -> FirmwareAmdVi? {
  amdVi(table, segment: segment, requester: requester, source: nil, reservedRegisters)
}

// One walk for both questions: `requester` a PCI function, or `source` an
// interrupt controller or timer; exactly one is given.
private func amdVi<S: ByteSource>(
  _ table: S, segment: UInt16, requester: UInt16?, source: FirmwareInterruptSource?,
  _ reservedRegisters: (DeviceRange) -> Bool
) -> FirmwareAmdVi? {
  let variety: UInt8
  let handle: UInt8
  switch source {
  case .ioApic(let id): (variety, handle) = (1, id)
  case .timer(let number): (variety, handle) = (2, number)
  case nil: (variety, handle) = (0, 0)
  }
  let length = table.byteCount()
  guard length >= 48, length <= 1 << 20 else { return nil }
  func le(_ at: UInt64, _ size: UInt64) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<size { value |= UInt64(table.byteAt(at + i)) << (8 * i) }
    return value
  }
  guard le(0, 4) == 0x5352_5649, le(4, 4) == length else { return nil }
  var checksum: UInt8 = 0
  for i in 0..<length { checksum &+= table.byteAt(i) }
  guard checksum == 0 else { return nil }
  var at: UInt64 = 48
  var found: FirmwareAmdVi?
  // A unit may be described by a legacy block and an extended one; the
  // highest type the kernel understands wins, and they must agree.
  var foundType: UInt8 = 0
  while at < length {
    guard length - at >= 4 else { return nil }
    let type = table.byteAt(at)
    let size = le(at + 2, 2)
    guard size >= 4, size <= length - at else { return nil }
    let end = at + size
    switch type {
    case 0x10, 0x11, 0x40:
      let header: UInt64 = type == 0x10 ? 24 : 40
      guard size >= header else { return nil }
      let base = le(at + 8, 8)
      guard base != 0, base & 0x3fff == 0, base >> 52 == 0 else { return nil }
      if le(at + 16, 2) == UInt64(segment) {
        var entry = at + header
        var covered = false
        var alias = requester ?? 0
        var range: (first: UInt16, alias: UInt16?)?
        while entry < end {
          let kind = table.byteAt(entry)
          let width: UInt64
          if kind < 0x40 {
            width = 4
          } else if kind < 0x80 {
            width = 8
          } else if kind == 0xf0 {
            guard end - entry >= 22 else { return nil }
            width = 22 + UInt64(table.byteAt(entry + 21))
          } else {
            return nil
          }
          guard end - entry >= width else { return nil }
          let id = UInt16(le(entry + 1, 2))
          let setting = table.byteAt(entry + 3)
          switch kind {
          case 0: break
          case 1:
            guard setting == 0 else { return nil }
            if requester != nil { covered = true }
          case 2, 0x42, 0x46:
            if id == requester {
              guard setting == 0, !covered else { return nil }
              covered = true
              if kind == 0x42 { alias = UInt16(le(entry + 5, 2)) }
            }
          case 3, 0x43, 0x47:
            guard range == nil, setting == 0 else { return nil }
            range = (id, kind == 0x43 ? UInt16(le(entry + 5, 2)) : nil)
          case 4:
            guard let open = range, id >= open.first else { return nil }
            if let requester, requester >= open.first, requester <= id {
              guard !covered else { return nil }
              covered = true
              if let named = open.alias { alias = named }
            }
            range = nil
          case 0x48, 0xf0:
            // An interrupt controller, timer or ACPI device: not a
            // requester a slot can name.
            if kind == 0x48 {
              let named = UInt16(le(entry + 5, 2))
              if named == requester { return nil }
              if source != nil, table.byteAt(entry + 7) == variety,
                table.byteAt(entry + 4) == handle
              {
                guard !covered else { return nil }
                covered = true
                alias = named
              }
            }
          default: return nil
          }
          entry += width
        }
        guard range == nil else { return nil }
        if covered {
          let unit = FirmwareAmdVi(
            registers: DeviceRange(base: base, length: 0x4000),
            ats: table.byteAt(at + 1) & (1 << 4) != 0, requester: alias)
          if let found {
            guard found == unit else { return nil }
          }
          if type >= foundType {
            found = unit
            foundType = type
          }
        }
      }
    // Unity-mapped ranges: the firmware expects devices to keep reaching
    // memory the kernel has not granted.
    case 0x20, 0x21, 0x22: return nil
    default: return nil
    }
    at = end
  }
  guard let found, reservedRegisters(found.registers) else { return nil }
  return found
}
