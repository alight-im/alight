import KCore

/// The table identifies a remapping unit, not an isolation group or slot.
/// Its register window must also be reserved by the trusted platform memory map.
public struct FirmwareVtd: Equatable {
  public let registers: DeviceRange
  public let addressBits: UInt8
}

/// The unit that checks the interrupts of an I/O APIC or HPET block, and the
/// source identifier its requests carry: what the source's
/// `VtdInterruptRemapping` entries verify (Tarwin §18.1).
public struct FirmwareVtdInterruptSource: Equatable {
  public let unit: FirmwareVtd
  public let requester: UInt16
}

/// One device scope that names an interrupt controller or timer. `kind` is
/// the ACPI device-scope type (3 for an I/O APIC, 4 for an HPET), `number`
/// its enumeration identifier and `requester` the source identifier its
/// interrupt requests carry.
struct DmarInterruptScope {
  let kind: UInt8
  let number: UInt8
  let requester: UInt16
}

/// The validated conservative coverage of one DMA remapping hardware unit.
/// Endpoint rows are kept in table order here; indexed representations sort
/// them themselves, while the per-requester reader only needs membership.
struct DmarUnitDescription {
  let offset: UInt64
  let segment: UInt16
  let registers: DeviceRange
  let addressBits: UInt8
  let includesAllEndpoints: Bool
  let endpointRequesters: [UInt16]
  let interruptScopes: [DmarInterruptScope]
}

struct DmarTableDescription {
  let units: [DmarUnitDescription]
}

/// Parse the complete immutable DMAR selected by the ACPI root. The accepted
/// coverage remains deliberately conservative: direct endpoint device scopes
/// with exactly one path step (or INCLUDE_PCI_ALL), I/O APIC and HPET scopes,
/// any number of DRHD structures, and no RMRR, ATSR, bridge-path, namespace
/// or unknown structures. Structural boundaries are nevertheless the real
/// ACPI remapping-structure boundaries, so one malformed or trailing row
/// invalidates the table rather than being mistaken for another unit.
func parseDmarTable<S: ByteSource>(_ table: S) -> DmarTableDescription? {
  let length = table.byteCount()
  guard length >= 64, length <= 65_536 else { return nil }
  func le(_ at: UInt64, _ size: UInt64) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<size { value |= UInt64(table.byteAt(at + i)) << (8 * i) }
    return value
  }
  guard le(0, 4) == 0x5241_4d44, le(4, 4) == length, table.byteAt(8) == 1,
    (38...51).contains(table.byteAt(36)), table.byteAt(37) == 0
  else { return nil }
  var checksum: UInt8 = 0
  for i in 0..<length { checksum &+= table.byteAt(i) }
  guard checksum == 0 else { return nil }
  for i: UInt64 in 38..<48 where table.byteAt(i) != 0 { return nil }

  let bits = table.byteAt(36) + 1
  var units: [DmarUnitDescription] = []
  var registerBases: [UInt64] = []
  var at: UInt64 = 48
  while at < length {
    guard length - at >= 4 else { return nil }
    let structureLength = le(at + 2, 2)
    guard structureLength >= 4, structureLength <= length - at else { return nil }
    guard le(at, 2) == 0 else { return nil }
    // DRHD: flags, one reserved byte, segment, register base, then scopes.
    guard structureLength >= 16, table.byteAt(at + 5) == 0,
      table.byteAt(at + 4) <= 1
    else { return nil }
    let includesAll = table.byteAt(at + 4) == 1
    let segment = UInt16(le(at + 6, 2))
    let base = le(at + 8, 8)
    guard base != 0, base & 4095 == 0, base >> bits == 0,
      !registerBases.contains(base)
    else { return nil }
    registerBases.append(base)

    var endpoints: [UInt16] = []
    var interruptScopes: [DmarInterruptScope] = []
    var scopeAt = at + 16
    let end = at + structureLength
    while scopeAt < end {
      guard end - scopeAt >= 8 else { return nil }
      let scopeLength = UInt64(table.byteAt(scopeAt + 1))
      // PCI sub-hierarchy and ACPI namespace scopes can require topology or
      // namespace evidence this conservative translation boundary does not
      // have. Multi-step paths have length greater than eight for the same
      // reason and remain refused rather than flattened to a requester guess.
      guard scopeLength == 8, scopeLength <= end - scopeAt,
        le(scopeAt + 2, 2) == 0, table.byteAt(scopeAt + 6) < 32,
        table.byteAt(scopeAt + 7) < 8
      else { return nil }
      let requester = UInt16(table.byteAt(scopeAt + 5)) << 8
        | UInt16(table.byteAt(scopeAt + 6)) << 3 | UInt16(table.byteAt(scopeAt + 7))
      switch table.byteAt(scopeAt) {
      case 1:
        guard !includesAll, table.byteAt(scopeAt + 4) == 0 else { return nil }
        endpoints.append(requester)
      case 3, 4:
        interruptScopes.append(
          DmarInterruptScope(
            kind: table.byteAt(scopeAt), number: table.byteAt(scopeAt + 4),
            requester: requester))
      default:
        return nil
      }
      scopeAt += scopeLength
    }
    units.append(
      DmarUnitDescription(
        offset: at, segment: segment, registers: DeviceRange(base: base, length: 4096),
        addressBits: bits, includesAllEndpoints: includesAll,
        endpointRequesters: endpoints, interruptScopes: interruptScopes))
    at += structureLength
  }
  guard !units.isEmpty else { return nil }
  return DmarTableDescription(units: units)
}

/// Nil unless exactly one scope of the table names `source`; the table is
/// otherwise held to what `firmwareVtd` accepts.
public func firmwareVtdInterruptSource<S: ByteSource>(
  _ table: S, segment: UInt16, source: FirmwareInterruptSource,
  reservedRegisters: (DeviceRange) -> Bool
) -> FirmwareVtdInterruptSource? {
  guard
    let found = vtd(table, segment: segment, requester: nil, source: source, reservedRegisters)
  else { return nil }
  return FirmwareVtdInterruptSource(unit: found.unit, requester: found.requester)
}

/// Conservative legacy subset: DRHD units and direct endpoint scopes (or
/// INCLUDE_PCI_ALL). Reject RMRR and extra/unknown structures rather than
/// drive a device without the firmware's complete translation constraints.
/// The source must be the complete immutable table selected by the ACPI root.
public func firmwareVtd<S: ByteSource>(
  _ table: S, segment: UInt16, requester: UInt16,
  reservedRegisters: (DeviceRange) -> Bool
) -> FirmwareVtd? {
  vtd(table, segment: segment, requester: requester, source: nil, reservedRegisters)?.unit
}

// One pass over the parsed units for both questions: `requester` a PCI
// function, or `source` an interrupt controller or timer; exactly one is
// given. Coverage from two units is ambiguity, never a first-match answer.
private func vtd<S: ByteSource>(
  _ table: S, segment: UInt16, requester: UInt16?, source: FirmwareInterruptSource?,
  _ reservedRegisters: (DeviceRange) -> Bool
) -> (unit: FirmwareVtd, requester: UInt16)? {
  let scope: UInt8
  let number: UInt8
  switch source {
  case .ioApic(let id): (scope, number) = (3, id)
  case .timer(let id): (scope, number) = (4, id)
  case nil: (scope, number) = (0, 0)
  }
  guard let parsed = parseDmarTable(table) else { return nil }
  var excluded = false
  var matched: (unit: DmarUnitDescription, requester: UInt16)?
  for unit in parsed.units where unit.segment == segment {
    if let requester {
      if unit.interruptScopes.contains(where: { $0.requester == requester }) {
        excluded = true
      }
      var covered = unit.includesAllEndpoints
      for endpoint in unit.endpointRequesters where endpoint == requester {
        if covered { return nil }
        covered = true
      }
      if covered {
        guard matched == nil else { return nil }
        matched = (unit, requester)
      }
    } else {
      for interrupt in unit.interruptScopes
      where interrupt.kind == scope && interrupt.number == number {
        guard matched == nil else { return nil }
        matched = (unit, interrupt.requester)
      }
    }
  }
  guard !excluded, let found = matched, reservedRegisters(found.unit.registers)
  else { return nil }
  return (
    FirmwareVtd(registers: found.unit.registers, addressBits: found.unit.addressBits),
    found.requester
  )
}
