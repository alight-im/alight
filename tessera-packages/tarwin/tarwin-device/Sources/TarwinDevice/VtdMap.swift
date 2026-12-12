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
  /// The architectural register window selected by the DRHD size byte. The
  /// trusted platform memory map owns reserving it before the unit is
  /// programmed.
  public let registers: DeviceRange
  /// The width of the physical addresses the unit accepts.
  public let addressBits: UInt8
  /// Whether firmware's INCLUDE_PCI_ALL row covers the ordinary endpoints of
  /// the segment not explicitly reported under another unit. The resolver
  /// still excludes identifiers firmware assigns to interrupt sources.
  public let includesAllEndpoints: Bool
  public let endpointRequesters: [UInt16]
  /// Symbolic endpoint and sub-hierarchy scopes whose paths must be matched
  /// against the exact topology of the requester being translated.
  public let pciPathScopes: [FirmwareVtdPciScope]
  public let excludedRequesters: [UInt16]

  public init(
    offset: UInt64, segment: UInt16, registers: DeviceRange, addressBits: UInt8,
    includesAllEndpoints: Bool, endpointRequesters: [UInt16],
    pciPathScopes: [FirmwareVtdPciScope] = [], excludedRequesters: [UInt16]
  ) {
    self.offset = offset
    self.segment = segment
    self.registers = registers
    self.addressBits = addressBits
    self.includesAllEndpoints = includesAllEndpoints
    self.endpointRequesters = endpointRequesters
    self.pciPathScopes = pciPathScopes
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
  /// sorted endpoint and exclusion tables. A duplicate endpoint scope or a
  /// bridge-path scope overlapping another explicit claim is an ambiguity of
  /// exactly that requester; distinct requesters keep their own validated coverage
  /// rather than inheriting the failure. `topologyPath` must be the exact
  /// root-to-target path enumeration knows for `requester` when path scopes
  /// are present. Without it a path scope grants nothing.
  public func translation(
    for requester: UInt16, topologyPath: FirmwareVtdPciTopologyPath? = nil
  ) -> FirmwareVtdTranslation {
    if excludes(requester) { return .untranslated }
    var explicitClaims = 0

    var directEndpointAllowed = true
    if let topologyPath, topologyPath.targetIsBridge { directEndpointAllowed = false }
    var low = 0
    var high = directEndpointAllowed ? endpointRequesters.count : 0
    while low < high {
      let middle = (low + high) / 2
      let value = endpointRequesters[middle]
      if requester < value {
        high = middle
      } else if requester > value {
        low = middle + 1
      } else {
        explicitClaims += 1
        let duplicateBefore = middle > 0 && endpointRequesters[middle - 1] == requester
        let duplicateAfter = middle + 1 < endpointRequesters.count
          && endpointRequesters[middle + 1] == requester
        if duplicateBefore || duplicateAfter { explicitClaims += 1 }
        break
      }
    }
    if let topologyPath {
      let lowMatches = topologyPath.deviceFunctionSteps.last == UInt8(requester & 0xff)
      let rootBusMatches = topologyPath.deviceFunctionSteps.count != 1
        || topologyPath.startBus == UInt8(requester >> 8)
      if lowMatches, rootBusMatches {
        for scope in pciPathScopes where scope.covers(topologyPath) { explicitClaims += 1 }
      }
    }
    if explicitClaims > 1 { return .malformed }
    if explicitClaims == 1 { return .covered(unit: offset) }
    if includesAllEndpoints { return .covered(unit: offset) }
    return .untranslated
  }
}

/// The validated, indexed DMA coverage of one complete immutable ACPI DMAR.
/// The accepted shape is deliberately the same conservative subset as
/// `firmwareVtd`: any number of DRHD structures, direct or exact-path PCI
/// endpoint scopes, PCI sub-hierarchy scopes or INCLUDE_PCI_ALL,
/// root-integrated interrupt-source scopes, no reserved-memory requests and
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
  /// Table-wide interrupt-remapping and platform DMA-control flags, nil when
  /// the table is malformed. These are evidence only: the DMA-remapping
  /// opt-out bit makes a table malformed for Tarwin rather than disabling
  /// isolation.
  public let platform: FirmwareVtdPlatformFacts?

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
  /// `(segment, start bus, first device/function step)` keys of symbolic PCI
  /// path scopes, sorted. The parallel scope rows retain the complete path,
  /// so lookup visits only scopes sharing the target path's first step.
  private let pathKeys: [UInt64]
  private let pathUnits: [UInt64]
  private let pathScopes: [FirmwareVtdPciScope]

  private init(
    units: [FirmwareVtdUnit], valid: Bool, platform: FirmwareVtdPlatformFacts? = nil,
    coverageKeys: [UInt64] = [],
    coverageUnits: [UInt64] = [], includeAllSegments: [UInt16] = [],
    includeAllUnits: [UInt64] = [], exclusionKeys: [UInt64] = [],
    pathKeys: [UInt64] = [], pathUnits: [UInt64] = [],
    pathScopes: [FirmwareVtdPciScope] = []
  ) {
    self.units = units
    self.valid = valid
    self.platform = platform
    self.coverageKeys = coverageKeys
    self.coverageUnits = coverageUnits
    self.includeAllSegments = includeAllSegments
    self.includeAllUnits = includeAllUnits
    self.exclusionKeys = exclusionKeys
    self.pathKeys = pathKeys
    self.pathUnits = pathUnits
    self.pathScopes = pathScopes
  }

  private static func key(segment: UInt16, requester: UInt16) -> UInt64 {
    UInt64(segment) << 16 | UInt64(requester)
  }

  private static func pathKey(segment: UInt16, startBus: UInt8, firstStep: UInt8) -> UInt64 {
    UInt64(segment) << 16 | UInt64(startBus) << 8 | UInt64(firstStep)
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
  /// from two explicit scopes or units, whether direct or a matching bridge
  /// path, is ambiguous rather than a first-match answer. Exactly one
  /// explicit claim takes precedence over INCLUDE_PCI_ALL because the
  /// architecture defines the catch-all row as residual coverage. Lookup is
  /// binary over the sorted direct, include-all, path-root and exclusion
  /// indexes. `topologyPath` must be the exact root-to-target path of
  /// `requester`; without one a table containing bridge-path scopes grants
  /// no PCI coverage for that segment, because the reader cannot prove
  /// whether the requester is inside or outside such a scope.
  public func translation(
    segment: UInt16, requester: UInt16,
    topologyPath: FirmwareVtdPciTopologyPath? = nil
  ) -> FirmwareVtdTranslation {
    guard valid else { return .malformed }
    let key = Self.key(segment: segment, requester: requester)
    let exclusion = Self.lowerBound(exclusionKeys, key)
    if exclusion < exclusionKeys.count, exclusionKeys[exclusion] == key {
      return .untranslated
    }

    let segmentFirst = UInt64(segment) << 16
    let segmentEnd = segmentFirst + 0x1_0000
    let firstPath = Self.lowerBound(pathKeys, segmentFirst)
    if topologyPath == nil, firstPath < pathKeys.count, pathKeys[firstPath] < segmentEnd {
      return .untranslated
    }

    var explicitClaims = 0
    var explicitUnit: UInt64 = 0
    var index = Self.lowerBound(coverageKeys, key)
    if topologyPath?.targetIsBridge != true {
      while index < coverageKeys.count, coverageKeys[index] == key {
        explicitClaims += 1
        explicitUnit = coverageUnits[index]
        index += 1
      }
    }

    if let topologyPath, let firstStep = topologyPath.deviceFunctionSteps.first {
      // The caller supplies requester and path as one pair. Downstream bus
      // numbers can be rebalanced, but the final device/function step of the
      // path is always the low requester byte; a one-step root-complex path
      // also fixes the bus byte. A mismatched pair is no evidence at all.
      let lowMatches = topologyPath.deviceFunctionSteps.last == UInt8(requester & 0xff)
      let rootBusMatches = topologyPath.deviceFunctionSteps.count != 1
        || topologyPath.startBus == UInt8(requester >> 8)
      if lowMatches, rootBusMatches {
        let pathKey = Self.pathKey(
          segment: segment, startBus: topologyPath.startBus, firstStep: firstStep)
        index = Self.lowerBound(pathKeys, pathKey)
        while index < pathKeys.count, pathKeys[index] == pathKey {
          if pathScopes[index].covers(topologyPath) {
            explicitClaims += 1
            explicitUnit = pathUnits[index]
          }
          index += 1
        }
      }
    }

    // Explicit endpoint and path rows name the unit that owns the device.
    // INCLUDE_PCI_ALL is architecturally residual coverage: it excludes every
    // device reported under another unit, so exactly one explicit claim wins
    // rather than becoming ambiguity merely because a catch-all unit exists.
    if explicitClaims > 1 { return .malformed }
    if explicitClaims == 1 { return .covered(unit: explicitUnit) }

    var includeAllCount = 0
    var includeAllUnit: UInt64 = 0
    index = Self.lowerBound(includeAllSegments, segment)
    while index < includeAllSegments.count, includeAllSegments[index] == segment {
      includeAllCount += 1
      includeAllUnit = includeAllUnits[index]
      index += 1
    }
    if includeAllCount > 1 { return .malformed }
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
        endpointRequesters: endpoints, pciPathScopes: unit.pciPathScopes,
        excludedRequesters: excluded)
    }
    let sortedUnits = units.sorted { left, right in
      if left.segment != right.segment { return left.segment < right.segment }
      return left.offset < right.offset
    }

    var coverage: [(key: UInt64, unit: UInt64)] = []
    var includeAll: [(segment: UInt16, unit: UInt64)] = []
    var exclusions: [UInt64] = []
    var paths: [(key: UInt64, unit: UInt64, scope: FirmwareVtdPciScope)] = []
    for unit in sortedUnits {
      for endpoint in unit.endpointRequesters {
        coverage.append((Self.key(segment: unit.segment, requester: endpoint), unit.offset))
      }
      if unit.includesAllEndpoints { includeAll.append((unit.segment, unit.offset)) }
      for excluded in unit.excludedRequesters {
        exclusions.append(Self.key(segment: unit.segment, requester: excluded))
      }
      for scope in unit.pciPathScopes {
        paths.append(
          (
            Self.pathKey(
              segment: unit.segment, startBus: scope.startBus,
              firstStep: scope.deviceFunctionSteps[0]), unit.offset, scope))
      }
    }
    coverage.sort { left, right in left.key < right.key }
    paths.sort { left, right in left.key < right.key }
    includeAll.sort { left, right in
      if left.segment != right.segment { return left.segment < right.segment }
      return left.unit < right.unit
    }
    exclusions.sort()
    self = FirmwareVtdSet(
      units: sortedUnits, valid: true, platform: parsed.platform,
      coverageKeys: coverage.map { $0.key }, coverageUnits: coverage.map { $0.unit },
      includeAllSegments: includeAll.map { $0.segment },
      includeAllUnits: includeAll.map { $0.unit }, exclusionKeys: exclusions,
      pathKeys: paths.map { $0.key }, pathUnits: paths.map { $0.unit },
      pathScopes: paths.map { $0.scope })
  }
}
