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

  /// Whether firmware assigns this requester-shaped source identifier to an
  /// interrupt controller or timer of the segment. The lookup is binary over
  /// the sorted exclusion rows.
  func excludes(_ requester: UInt16) -> Bool {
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
        return true
      }
    }
    return false
  }

  /// Translate one segment-local requester. Lookup is binary over the
  /// sorted endpoint and exclusion tables. A duplicate endpoint scope is an
  /// ambiguity of exactly that requester; distinct requesters keep their own
  /// validated coverage rather than inheriting the failure.
  public func translation(for requester: UInt16) -> FirmwareVtdTranslation {
    if excludes(requester) { return .untranslated }
    if includesAllEndpoints { return .covered(unit: offset) }

    var low = 0
    var high = endpointRequesters.count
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
/// `firmwareVtd`: any number of DRHD structures, direct endpoint scopes or
/// INCLUDE_PCI_ALL, interrupt-source scopes, no reserved-memory requests and
/// no unknown structures. A table outside that shape is representable
/// malformed evidence rather than an absence of evidence, so machine
/// enumeration can keep listing devices while refusing their slots.
public struct FirmwareVtdSet: Equatable, Sendable {
  /// Every validated unit, sorted by segment and table offset. Translation
  /// itself uses the parallel sorted indexes below, so multiple units do not
  /// turn lookup into a scan of the table's unit population.
  public let units: [FirmwareVtdUnit]
  /// False when the table failed structural validation anywhere. No row of
  /// it is then trustworthy, however plausible it looked.
  public let valid: Bool

  /// `(segment, requester)` keys of every direct endpoint scope, sorted.
  /// Duplicates are retained because they are exact ambiguity evidence.
  private let coverageKeys: [UInt64]
  /// Table-relative unit offsets parallel to `coverageKeys`.
  private let coverageUnits: [UInt64]
  /// Segments with an INCLUDE_PCI_ALL unit, sorted, with parallel unit offsets.
  private let includeAllSegments: [UInt16]
  private let includeAllUnits: [UInt64]
  /// `(segment, requester)` keys firmware assigns to interrupt sources.
  private let exclusionKeys: [UInt64]

  private init(
    units: [FirmwareVtdUnit], valid: Bool, coverageKeys: [UInt64] = [],
    coverageUnits: [UInt64] = [], includeAllSegments: [UInt16] = [],
    includeAllUnits: [UInt64] = [], exclusionKeys: [UInt64] = []
  ) {
    self.units = units
    self.valid = valid
    self.coverageKeys = coverageKeys
    self.coverageUnits = coverageUnits
    self.includeAllSegments = includeAllSegments
    self.includeAllUnits = includeAllUnits
    self.exclusionKeys = exclusionKeys
  }

  private static func key(segment: UInt16, requester: UInt16) -> UInt64 {
    UInt64(segment) << 16 | UInt64(requester)
  }

  private static func lowerBound(_ values: [UInt64], _ value: UInt64) -> Int {
    var low = 0
    var high = values.count
    while low < high {
      let middle = (low + high) / 2
      if values[middle] < value {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low
  }

  private static func lowerBound(_ values: [UInt16], _ value: UInt16) -> Int {
    var low = 0
    var high = values.count
    while low < high {
      let middle = (low + high) / 2
      if values[middle] < value {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low
  }

  /// The coverage of one segment-local requester. A structurally malformed
  /// table answers `malformed` for every requester; a valid table that does
  /// not describe the segment or requester answers `untranslated`. Coverage
  /// from two scopes or units, whether direct or INCLUDE_PCI_ALL, is
  /// ambiguous rather than a first-match answer. Lookup is binary over the
  /// sorted direct, include-all and exclusion indexes.
  public func translation(segment: UInt16, requester: UInt16) -> FirmwareVtdTranslation {
    guard valid else { return .malformed }
    let key = Self.key(segment: segment, requester: requester)
    let exclusion = Self.lowerBound(exclusionKeys, key)
    if exclusion < exclusionKeys.count, exclusionKeys[exclusion] == key {
      return .untranslated
    }

    var directCount = 0
    var directUnit: UInt64 = 0
    var index = Self.lowerBound(coverageKeys, key)
    while index < coverageKeys.count, coverageKeys[index] == key {
      directCount += 1
      directUnit = coverageUnits[index]
      index += 1
    }
    if directCount > 1 { return .malformed }

    var includeAllCount = 0
    var includeAllUnit: UInt64 = 0
    index = Self.lowerBound(includeAllSegments, segment)
    while index < includeAllSegments.count, includeAllSegments[index] == segment {
      includeAllCount += 1
      includeAllUnit = includeAllUnits[index]
      index += 1
    }
    if includeAllCount > 1 || (directCount == 1 && includeAllCount == 1) {
      return .malformed
    }
    if directCount == 1 { return .covered(unit: directUnit) }
    if includeAllCount == 1 { return .covered(unit: includeAllUnit) }
    return .untranslated
  }

  /// Parse and validate the complete table once. The parse does not consult
  /// the platform reservation callback of the per-requester reader: whether
  /// the register page is reserved is machine integration evidence, while
  /// this value is firmware translation evidence.
  public init<S: ByteSource>(table: S) {
    guard let parsed = parseDmarTable(table) else {
      self = FirmwareVtdSet(units: [], valid: false)
      return
    }
    let units = parsed.units.map { unit in
      var endpoints = unit.endpointRequesters
      var excluded = unit.interruptScopes.map(\.requester)
      endpoints.sort()
      excluded.sort()
      return FirmwareVtdUnit(
        offset: unit.offset, segment: unit.segment, registers: unit.registers,
        addressBits: unit.addressBits, includesAllEndpoints: unit.includesAllEndpoints,
        endpointRequesters: endpoints, excludedRequesters: excluded)
    }
    let sortedUnits = units.sorted { left, right in
      if left.segment != right.segment { return left.segment < right.segment }
      return left.offset < right.offset
    }

    var coverage: [(key: UInt64, unit: UInt64)] = []
    var includeAll: [(segment: UInt16, unit: UInt64)] = []
    var exclusions: [UInt64] = []
    for unit in sortedUnits {
      for endpoint in unit.endpointRequesters {
        coverage.append((Self.key(segment: unit.segment, requester: endpoint), unit.offset))
      }
      if unit.includesAllEndpoints { includeAll.append((unit.segment, unit.offset)) }
      for excluded in unit.excludedRequesters {
        exclusions.append(Self.key(segment: unit.segment, requester: excluded))
      }
    }
    coverage.sort { left, right in left.key < right.key }
    includeAll.sort { left, right in
      if left.segment != right.segment { return left.segment < right.segment }
      return left.unit < right.unit
    }
    exclusions.sort()
    self = FirmwareVtdSet(
      units: sortedUnits, valid: true,
      coverageKeys: coverage.map { $0.key }, coverageUnits: coverage.map { $0.unit },
      includeAllSegments: includeAll.map { $0.segment },
      includeAllUnits: includeAll.map { $0.unit }, exclusionKeys: exclusions)
  }
}
