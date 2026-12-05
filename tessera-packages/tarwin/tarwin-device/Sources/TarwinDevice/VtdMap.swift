import KCore

// Indexed whole-table ACPI DMAR coverage (Tarwin.md section 19.1). The
// per-requester reader answers one function by scanning the conservative
// table shape; machine enumeration asks the same question of every function
// of a host, so the immutable table is validated and indexed here once. A
// structurally invalid table is evidence that no requester can be trusted,
// while a valid table keeps absence of coverage distinct from firmware's
// ambiguous duplication of one endpoint scope.

/// The result of translating one PCI requester through one segment's
/// validated VT-d coverage.
public enum FirmwareVtdTranslation: Equatable, Sendable {
  /// The requester is translated by the unit whose table-relative start is
  /// `unit`. Legacy VT-d translation keeps the requester identifier itself,
  /// so coverage creates no firmware alias beyond the machine's PCI evidence.
  case covered(unit: UInt64)
  /// The table makes no coverage claim for this requester. It must never
  /// receive a slot, but the failure is confined to its own hardware group.
  case untranslated
  /// The table, or the requester's own coverage in it, is malformed. No
  /// translation may be guessed.
  case malformed
}

/// One validated DMA remapping hardware unit of the conservative DMAR
/// shape accepted by this kernel. `endpointRequesters` is sorted; duplicate
/// entries are retained so translation of exactly that requester can fail as
/// ambiguous without falsely condemning distinct requesters. `excludedRequesters`
/// is the sorted set of requester identifiers firmware assigns to interrupt
/// controllers or timers: those identifiers are never PCI slot coverage even
/// when the unit claims every PCI endpoint.
public struct FirmwareVtdUnit: Equatable, Sendable {
  /// The unit's table-relative structure offset and identity inside this table.
  public let offset: UInt64
  public let segment: UInt16
  /// The architectural register page. The trusted platform memory map owns
  /// reserving it before the unit is programmed.
  public let registers: DeviceRange
  /// The width of the physical addresses the unit accepts.
  public let addressBits: UInt8
  /// Whether the unit covers every PCI requester of the segment except the
  /// identifiers firmware uses for non-PCI interrupt sources.
  public let includesAllEndpoints: Bool
  public let endpointRequesters: [UInt16]
  public let excludedRequesters: [UInt16]

  public init(
    offset: UInt64, segment: UInt16, registers: DeviceRange, addressBits: UInt8,
    includesAllEndpoints: Bool, endpointRequesters: [UInt16], excludedRequesters: [UInt16]
  ) {
    self.offset = offset
    self.segment = segment
    self.registers = registers
    self.addressBits = addressBits
    self.includesAllEndpoints = includesAllEndpoints
    self.endpointRequesters = endpointRequesters
    self.excludedRequesters = excludedRequesters
  }

  /// Translate one segment-local requester. Lookup is binary over the
  /// sorted endpoint and exclusion tables. A duplicate endpoint scope is an
  /// ambiguity of exactly that requester; distinct requesters keep their own
  /// validated coverage rather than inheriting the failure.
  public func translation(for requester: UInt16) -> FirmwareVtdTranslation {
    var low = 0
    var high = excludedRequesters.count
    while low < high {
      let middle = (low + high) / 2
      let value = excludedRequesters[middle]
      if requester < value {
        high = middle
      } else if requester > value {
        low = middle + 1
      } else {
        return .untranslated
      }
    }
    if includesAllEndpoints { return .covered(unit: offset) }

    low = 0
    high = endpointRequesters.count
    while low < high {
      let middle = (low + high) / 2
      let value = endpointRequesters[middle]
      if requester < value {
        high = middle
      } else if requester > value {
        low = middle + 1
      } else {
        let duplicateBefore = middle > 0 && endpointRequesters[middle - 1] == requester
        let duplicateAfter = middle + 1 < endpointRequesters.count
          && endpointRequesters[middle + 1] == requester
        if duplicateBefore || duplicateAfter { return .malformed }
        return .covered(unit: offset)
      }
    }
    return .untranslated
  }
}

/// The validated, indexed DMA coverage of one complete immutable ACPI DMAR.
/// The accepted shape is deliberately the same conservative subset as
/// `firmwareVtd`: one DRHD structure occupying the table after the fixed
/// header, direct endpoint scopes or INCLUDE_PCI_ALL, interrupt-source
/// scopes, no reserved-memory requests and no unknown structures. A table
/// outside that shape is representable malformed evidence rather than an
/// absence of evidence, so machine enumeration can keep listing devices
/// while refusing their slots.
public struct FirmwareVtdSet: Equatable, Sendable {
  /// Every validated unit, sorted by segment. The conservative table shape
  /// currently contains exactly one DRHD; the lookup is indexed so the
  /// representation does not change when that constraint is widened.
  public let units: [FirmwareVtdUnit]
  /// False when the table failed structural validation anywhere. No row of
  /// it is then trustworthy, however plausible it looked.
  public let valid: Bool

  private init(units: [FirmwareVtdUnit], valid: Bool) {
    self.units = units
    self.valid = valid
  }

  /// The coverage of one segment-local requester. A structurally malformed
  /// table answers `malformed` for every requester; a valid table that does
  /// not describe the segment or requester answers `untranslated`.
  public func translation(segment: UInt16, requester: UInt16) -> FirmwareVtdTranslation {
    guard valid else { return .malformed }
    var low = 0
    var high = units.count
    while low < high {
      let middle = (low + high) / 2
      let unit = units[middle]
      if segment < unit.segment {
        high = middle
      } else if segment > unit.segment {
        low = middle + 1
      } else {
        return unit.translation(for: requester)
      }
    }
    return .untranslated
  }

  /// Parse and validate the complete table once. The parse does not consult
  /// the platform reservation callback of the per-requester reader: whether
  /// the register page is reserved is machine integration evidence, while
  /// this value is firmware translation evidence.
  public init<S: ByteSource>(table: S) {
    func invalid() -> FirmwareVtdSet { FirmwareVtdSet(units: [], valid: false) }
    let length = table.byteCount()
    guard length >= 64, length <= 65_536 else { self = invalid(); return }
    func le(_ at: UInt64, _ size: UInt64) -> UInt64 {
      var value: UInt64 = 0
      for i in 0..<size { value |= UInt64(table.byteAt(at + i)) << (8 * i) }
      return value
    }
    guard le(0, 4) == 0x5241_4d44, le(4, 4) == length, table.byteAt(8) == 1,
      (38...51).contains(table.byteAt(36)), table.byteAt(37) == 0
    else {
      self = invalid(); return
    }
    var checksum: UInt8 = 0
    for i in 0..<length { checksum &+= table.byteAt(i) }
    guard checksum == 0 else { self = invalid(); return }
    for i: UInt64 in 38..<48 where table.byteAt(i) != 0 { self = invalid(); return }
    guard le(48, 2) == 0, le(50, 2) == length - 48, le(52, 2) <= 1,
      le(54, 2) <= UInt64(UInt16.max)
    else {
      self = invalid(); return
    }
    let includesAll = table.byteAt(52) == 1
    let bits = table.byteAt(36) + 1
    let base = le(56, 8)
    guard base != 0, base & 0xfff == 0, base >> bits == 0 else {
      self = invalid(); return
    }

    var endpoints: [UInt16] = []
    var excluded: [UInt16] = []
    var at: UInt64 = 64
    var structurallyValid = true
    while at < length, structurallyValid {
      guard length - at >= 8, table.byteAt(at + 1) == 8,
        le(at + 2, 2) == 0, table.byteAt(at + 6) < 32, table.byteAt(at + 7) < 8
      else {
        structurallyValid = false
        break
      }
      let id = UInt16(table.byteAt(at + 5)) << 8 | UInt16(table.byteAt(at + 6)) << 3
        | UInt16(table.byteAt(at + 7))
      switch table.byteAt(at) {
      case 1:
        guard !includesAll, table.byteAt(at + 4) == 0 else {
          structurallyValid = false
          break
        }
        endpoints.append(id)
      case 3, 4:
        excluded.append(id)
      default:
        structurallyValid = false
      }
      at += 8
    }
    guard structurallyValid else { self = invalid(); return }
    endpoints.sort()
    excluded.sort()
    self = FirmwareVtdSet(
      units: [
        FirmwareVtdUnit(
          offset: 48, segment: UInt16(le(54, 2)), registers: DeviceRange(base: base, length: 4096),
          addressBits: bits, includesAllEndpoints: includesAll, endpointRequesters: endpoints,
          excludedRequesters: excluded)
      ], valid: true)
  }
}
