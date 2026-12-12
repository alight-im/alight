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

/// The PCI endpoint or sub-hierarchy a DMAR device scope names. Steps are
/// the root-to-target `{device, function}` pairs of the ACPI path, packed as
/// the low eight bits of a requester (`device << 3 | function`). Bus numbers
/// deliberately do not appear after the first step: downstream bus numbers
/// are software-assigned and may be rebalanced, so the device/function chain
/// is the stable topology evidence the scope names.
public enum FirmwareVtdPciScopeKind: UInt8, Equatable, Sendable {
  case endpoint = 1
  case subhierarchy = 2
}

/// The root-to-function topology evidence enumeration knows for one PCI
/// requester. `deviceFunctionSteps` is ordered host bridge outward and uses
/// the same packed `device << 3 | function` form as the firmware path.
public struct FirmwareVtdPciTopologyPath: Equatable, Sendable {
  public let startBus: UInt8
  public let deviceFunctionSteps: [UInt8]
  /// Whether the function at the end of the path has a PCI-to-PCI bridge
  /// header. Firmware scope types make that fact meaningful: an endpoint
  /// path must end at an endpoint, while a sub-hierarchy path must end at
  /// the bridge whose downstream hierarchy it names.
  public let targetIsBridge: Bool

  public init?(startBus: UInt8, deviceFunctionSteps: [UInt8], targetIsBridge: Bool) {
    // A device-scope length byte can express at most 124 path steps.
    guard !deviceFunctionSteps.isEmpty, deviceFunctionSteps.count <= 124 else { return nil }
    self.startBus = startBus
    self.deviceFunctionSteps = deviceFunctionSteps
    self.targetIsBridge = targetIsBridge
  }
}

public struct FirmwareVtdPciScope: Equatable, Sendable {
  public let kind: FirmwareVtdPciScopeKind
  public let startBus: UInt8
  public let deviceFunctionSteps: [UInt8]

  init?(kind: FirmwareVtdPciScopeKind, startBus: UInt8, deviceFunctionSteps: [UInt8]) {
    guard !deviceFunctionSteps.isEmpty, deviceFunctionSteps.count <= 124 else { return nil }
    self.kind = kind
    self.startBus = startBus
    self.deviceFunctionSteps = deviceFunctionSteps
  }

  /// Whether this scope covers the enumerated target path. An endpoint scope
  /// is exact; a sub-hierarchy scope covers its bridge and everything below
  /// that bridge, as Intel VT-d section 8.3.1 specifies.
  func covers(_ topology: FirmwareVtdPciTopologyPath) -> Bool {
    guard topology.startBus == startBus else { return false }
    switch kind {
    case .endpoint:
      guard !topology.targetIsBridge else { return false }
      return topology.deviceFunctionSteps == deviceFunctionSteps
    case .subhierarchy:
      guard topology.deviceFunctionSteps.count >= deviceFunctionSteps.count else { return false }
      if topology.deviceFunctionSteps.count == deviceFunctionSteps.count,
        !topology.targetIsBridge
      {
        return false
      }
      for index in deviceFunctionSteps.indices {
        if topology.deviceFunctionSteps[index] != deviceFunctionSteps[index] { return false }
      }
      return true
    }
  }
}

/// Table-wide DMAR flags that affect platform composition. They are facts,
/// not permission: Tarwin never honors firmware's DMA-remapping opt-out, so
/// a table carrying that bit is malformed for this kernel rather than a
/// machine without isolation.
public struct FirmwareVtdPlatformFacts: Equatable, Sendable {
  public let interruptRemapping: Bool
  public let x2apicOptOut: Bool
  public let dmaControlPlatformOptIn: Bool

  public init(
    interruptRemapping: Bool, x2apicOptOut: Bool, dmaControlPlatformOptIn: Bool
  ) {
    self.interruptRemapping = interruptRemapping
    self.x2apicOptOut = x2apicOptOut
    self.dmaControlPlatformOptIn = dmaControlPlatformOptIn
  }
}

/// The validated coverage of one DMA remapping hardware unit. Direct
/// single-step endpoint rows are kept in table order here; indexed
/// representations sort them themselves. PCI scopes whose coverage depends
/// on bridge topology stay symbolic until machine enumeration supplies the
/// exact root-to-target path of the function being translated.
struct DmarUnitDescription {
  let offset: UInt64
  let segment: UInt16
  let registers: DeviceRange
  let addressBits: UInt8
  let includesAllEndpoints: Bool
  let endpointRequesters: [UInt16]
  let pciPathScopes: [FirmwareVtdPciScope]
  let interruptScopes: [DmarInterruptScope]
}

struct DmarTableDescription {
  let platform: FirmwareVtdPlatformFacts
  let units: [DmarUnitDescription]
}

/// Parse the complete immutable DMAR selected by the ACPI root. The accepted
/// coverage remains deliberately conservative: PCI endpoint and sub-hierarchy
/// scopes with exact device paths (or INCLUDE_PCI_ALL), I/O APIC and HPET
/// scopes, any number of DRHD structures, and no RMRR, ATSR, namespace or
/// unknown structures. Structural boundaries are nevertheless the real ACPI
/// remapping-structure boundaries, so one malformed or trailing row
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
    (38...51).contains(table.byteAt(36))
  else { return nil }
  let platformFlags = table.byteAt(37)
  // Bits 0...2 are architected facts this kernel can carry. Bit 3 asks for
  // DMA remapping to be left off, which Tarwin's mandatory-isolation
  // boundary cannot honor, and bits 4...7 are reserved. X2APIC opt-out is
  // meaningful only when interrupt remapping exists.
  guard platformFlags & 0xf8 == 0,
    platformFlags & 0x2 == 0 || platformFlags & 0x1 != 0
  else { return nil }
  let platform = FirmwareVtdPlatformFacts(
    interruptRemapping: platformFlags & 0x1 != 0,
    x2apicOptOut: platformFlags & 0x2 != 0,
    dmaControlPlatformOptIn: platformFlags & 0x4 != 0)
  var checksum: UInt8 = 0
  for i in 0..<length { checksum &+= table.byteAt(i) }
  guard checksum == 0 else { return nil }
  for i: UInt64 in 38..<48 where table.byteAt(i) != 0 { return nil }

  let bits = table.byteAt(36) + 1
  var units: [DmarUnitDescription] = []
  var registerWindows: [DeviceRange] = []
  var includeAllSegments = [UInt64](repeating: 0, count: 1024)
  var at: UInt64 = 48
  while at < length {
    guard length - at >= 4 else { return nil }
    let structureLength = le(at + 2, 2)
    guard structureLength >= 4, structureLength <= length - at else { return nil }
    guard le(at, 2) == 0 else { return nil }
    // DRHD: flags, the register-set size byte, segment, register base,
    // then scopes. Size N means 2^(N + 12) bytes and the base is aligned to
    // that whole register set; the upper nibble is reserved.
    guard structureLength >= 16, table.byteAt(at + 5) & 0xf0 == 0,
      table.byteAt(at + 4) <= 1
    else { return nil }
    let includesAll = table.byteAt(at + 4) == 1
    let segment = UInt16(le(at + 6, 2))
    // Once a segment has an INCLUDE_PCI_ALL unit, no later DRHD may describe
    // that segment. The architecture orders the catch-all row after every
    // more specific unit so ownership cannot depend on scan order.
    let includeAllWord = Int(segment / 64)
    let includeAllBit = UInt64(1) << UInt64(segment % 64)
    guard includeAllSegments[includeAllWord] & includeAllBit == 0 else { return nil }
    if includesAll { includeAllSegments[includeAllWord] |= includeAllBit }
    let base = le(at + 8, 8)
    let registerBytes = UInt64(1) << (UInt64(table.byteAt(at + 5) & 0x0f) + 12)
    let physicalLimit = UInt64(1) << UInt64(bits)
    let registerWindow = DeviceRange(base: base, length: registerBytes)
    guard registerWindow.valid(), base != 0, base < physicalLimit,
      registerBytes <= physicalLimit - base,
      base & (registerBytes - 1) == 0,
      !registerWindows.contains(where: { $0.overlaps(registerWindow) })
    else { return nil }
    registerWindows.append(registerWindow)

    var endpoints: [UInt16] = []
    var pciPathScopes: [FirmwareVtdPciScope] = []
    var interruptScopes: [DmarInterruptScope] = []
    var scopeAt = at + 16
    let end = at + structureLength
    while scopeAt < end {
      guard end - scopeAt >= 8 else { return nil }
      let scopeLength = UInt64(table.byteAt(scopeAt + 1))
      // Device scopes are 6 + 2N bytes for N positive path steps. Flags and
      // the reserved byte are zero outside SIDP structures, and ACPI
      // namespace scopes remain outside this translation boundary.
      guard scopeLength >= 8, scopeLength <= end - scopeAt, scopeLength & 1 == 0,
        le(scopeAt + 2, 2) == 0
      else { return nil }
      let pathSteps = Int((scopeLength - 6) / 2)
      var steps: [UInt8] = []
      steps.reserveCapacity(pathSteps)
      var pathIsPci = true
      for step in 0..<pathSteps {
        let device = table.byteAt(scopeAt + 6 + UInt64(step * 2))
        let function = table.byteAt(scopeAt + 7 + UInt64(step * 2))
        guard device < 32, function < 8 else {
          pathIsPci = false
          break
        }
        steps.append(device << 3 | function)
      }
      guard pathIsPci else { return nil }
      let requester = UInt16(table.byteAt(scopeAt + 5)) << 8 | UInt16(steps[0])
      switch table.byteAt(scopeAt) {
      case 1:
        guard !includesAll, table.byteAt(scopeAt + 4) == 0,
          let scope = FirmwareVtdPciScope(
            kind: .endpoint, startBus: table.byteAt(scopeAt + 5), deviceFunctionSteps: steps)
        else { return nil }
        if pathSteps == 1 {
          endpoints.append(requester)
        } else {
          pciPathScopes.append(scope)
        }
      case 2:
        guard !includesAll, table.byteAt(scopeAt + 4) == 0,
          let scope = FirmwareVtdPciScope(
            kind: .subhierarchy, startBus: table.byteAt(scopeAt + 5),
            deviceFunctionSteps: steps)
        else { return nil }
        pciPathScopes.append(scope)
      case 3, 4:
        // Interrupt controllers and timers use the whole sixteen-bit source
        // identifier directly. This conservative boundary continues to admit
        // only their root-complex-integrated one-step form.
        guard pathSteps == 1 else { return nil }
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
        offset: at, segment: segment,
        registers: registerWindow,
        addressBits: bits, includesAllEndpoints: includesAll,
        endpointRequesters: endpoints, pciPathScopes: pciPathScopes,
        interruptScopes: interruptScopes))
    at += structureLength
  }
  guard !units.isEmpty else { return nil }
  return DmarTableDescription(platform: platform, units: units)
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

/// Table-wide platform flags of a valid conservative DMAR. Nil is the same
/// structural refusal as the translation readers: composition never uses a
/// partial table's flags.
public func firmwareVtdPlatformFacts<S: ByteSource>(_ table: S)
  -> FirmwareVtdPlatformFacts?
{
  parseDmarTable(table)?.platform
}

/// Conservative legacy subset: DRHD units and PCI endpoint or sub-hierarchy
/// scopes (or INCLUDE_PCI_ALL). Reject RMRR and extra/unknown structures
/// rather than drive a device without the firmware's complete translation
/// constraints. The source must be the complete immutable table selected by
/// the ACPI root. This topologyless form cannot resolve bridge paths: when
/// the table contains one it fails closed rather than guessing whether the
/// requester is inside or outside that scope.
public func firmwareVtd<S: ByteSource>(
  _ table: S, segment: UInt16, requester: UInt16,
  reservedRegisters: (DeviceRange) -> Bool
) -> FirmwareVtd? {
  vtd(table, segment: segment, requester: requester, source: nil, reservedRegisters)?.unit
}

/// The same translation with the exact root-to-target device/function path
/// enumeration knows for `requester`. The path is topology evidence, not a
/// permission input: endpoint scopes must equal it exactly and end at an
/// endpoint, while a sub-hierarchy scope names a bridge and covers that
/// bridge plus every function below it. Exactly one explicit endpoint or
/// path claim takes precedence over residual INCLUDE_PCI_ALL coverage.
public func firmwareVtd<S: ByteSource>(
  _ table: S, segment: UInt16, requester: UInt16,
  topologyPath: FirmwareVtdPciTopologyPath?,
  reservedRegisters: (DeviceRange) -> Bool
) -> FirmwareVtd? {
  vtd(
    table, segment: segment, requester: requester, source: nil,
    topologyPath: topologyPath, reservedRegisters)?.unit
}

// One pass over the parsed units for both questions: `requester` a PCI
// function, or `source` an interrupt controller or timer; exactly one is
// given. Duplicate explicit ownership is ambiguity, while the architecture's
// INCLUDE_PCI_ALL row is residual coverage behind exactly one explicit row.
private func vtd<S: ByteSource>(
  _ table: S, segment: UInt16, requester: UInt16?, source: FirmwareInterruptSource?,
  topologyPath: FirmwareVtdPciTopologyPath? = nil,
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
  if requester != nil, topologyPath == nil,
    parsed.units.contains(where: { $0.segment == segment && !$0.pciPathScopes.isEmpty })
  {
    // A topologyless reader cannot know whether the requester lies below a
    // scoped bridge. Refusing every PCI answer for the segment is
    // conservative; machine enumeration uses the topology-carrying form.
    return nil
  }
  var excluded = false
  var explicitMatch: (unit: DmarUnitDescription, requester: UInt16)?
  var includeAllMatch: (unit: DmarUnitDescription, requester: UInt16)?
  var includeAllCount = 0
  for unit in parsed.units where unit.segment == segment {
    if let requester {
      if unit.interruptScopes.contains(where: { $0.requester == requester }) {
        excluded = true
      }
      var explicitClaims = 0
      if topologyPath?.targetIsBridge != true {
        for endpoint in unit.endpointRequesters where endpoint == requester {
          explicitClaims += 1
        }
      }
      if let topologyPath {
        let lowMatches = topologyPath.deviceFunctionSteps.last == UInt8(requester & 0xff)
        let rootBusMatches = topologyPath.deviceFunctionSteps.count != 1
          || topologyPath.startBus == UInt8(requester >> 8)
        if lowMatches, rootBusMatches {
          for pathScope in unit.pciPathScopes where pathScope.covers(topologyPath) {
            explicitClaims += 1
          }
        }
      }
      // Duplicated explicit rows genuinely duplicate ownership. INCLUDE_PCI_ALL
      // is not a competing explicit row: the architecture defines it as every
      // ordinary PCI device except devices reported under other units.
      guard explicitClaims <= 1 else { return nil }
      if explicitClaims == 1 {
        guard explicitMatch == nil else { return nil }
        explicitMatch = (unit, requester)
      }
      if unit.includesAllEndpoints {
        includeAllCount += 1
        includeAllMatch = (unit, requester)
      }
    } else {
      for interrupt in unit.interruptScopes
      where interrupt.kind == scope && interrupt.number == number {
        guard explicitMatch == nil else { return nil }
        explicitMatch = (unit, interrupt.requester)
      }
    }
  }
  guard !excluded else { return nil }
  let found: (unit: DmarUnitDescription, requester: UInt16)?
  if explicitMatch != nil {
    found = explicitMatch
  } else if includeAllCount == 1 {
    found = includeAllMatch
  } else {
    found = nil
  }
  guard let found, reservedRegisters(found.unit.registers) else { return nil }
  return (
    FirmwareVtd(registers: found.unit.registers, addressBits: found.unit.addressBits),
    found.requester
  )
}
