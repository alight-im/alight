// Family registration and driver connection fuzz oracle (DeviceKit.md
// sections 4.3, 8.6, 9.1, 18.1, 18.4 and 20.4). Deterministic records
// boundary-encode family spellings, exact node authority, removal state,
// catalog membership, manifest offers/uses, endpoint grants and target-node
// evidence. Both authority decisions are compared with independent
// transcriptions of their fail-closed validation order.

/// The deterministic family registration/connection oracle. Endpoint object
/// creation, RIDL implementation validation, caller authentication and
/// registry transport are composition evidence; this target owns exact
/// authority ordering, catalog and manifest facts, per-node grants and target
/// endpoint availability.
public struct DeviceKitFamilyRegistrationFuzzTarget: Sendable {
  /// One deterministic scenario. Bytes 0...15 select all authority facts;
  /// bytes 16...31 are integer evidence for ordinary node identities.
  /// Missing bytes decode as zero.
  private static let recordBytes = 32

  public init() {}

  private enum Invariant {
    static let registrationMismatch: UInt64 = 1
    static let connectionMismatch: UInt64 = 2
  }

  private enum Coverage {
    static let registrationAccepted: UInt64 = 0x1_0000
    static let registrationRejected: UInt64 = 0x2_0000
    static let connectionAccepted: UInt64 = 0x4_0000
    static let connectionRejected: UInt64 = 0x8_0000
    static let malformedFamily: UInt64 = 0x10_0000
    static let foreignNode: UInt64 = 0x20_0000
    static let removedEvidence: UInt64 = 0x40_0000
    static let catalogOrManifestGap: UInt64 = 0x80_0000
  }

  private enum Coding {
    static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
      guard index >= 0, index < input.count else { return 0 }
      return input[index]
    }

    static func uint64(_ input: [UInt8], at index: Int) -> UInt64 {
      var value: UInt64 = 0
      for offset in 0..<8 {
        value |= UInt64(byte(input, at: index + offset)) << UInt64(offset * 8)
      }
      return value
    }

    static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
      .violation(.invariant(invariant))
    }
  }

  // MARK: Input decoding

  private static func family(_ selector: UInt8) -> String {
    switch selector % 8 {
    case 0: return "I2C"
    case 1: return "UsbDevice"
    case 2: return "Serial"
    case 3: return "Block"
    case 4: return "Gpu"
    case 5: return "Display"
    case 6: return "UnregisteredFamily"
    default: return ""
    }
  }

  private static func node(_ selector: UInt8, salt: UInt64) -> UInt64 {
    switch selector % 8 {
    case 0: return 1
    case 1: return 2
    case 2: return 0
    case 3: return UInt64.max
    case 4: return 3
    case 5: return 0xffff_ffff
    case 6: return 7
    default: return salt % 16
    }
  }

  private static func authority(
    node: UInt64, mode: UInt8
  ) -> PublicationAuthority {
    var bound = Set<UInt64>()
    var published = Set<UInt64>()
    if mode & 1 != 0 { bound.insert(node) }
    if mode & 2 != 0 { published.insert(node) }
    return PublicationAuthority(boundNodes: bound, publishedNodes: published)
  }

  private static func target(
    present: Bool, family: String, includeFamily: Bool,
    id: UInt64, state: NodeState
  ) -> NodeInfo? {
    guard present else { return nil }
    return NodeInfo(
      id: id, stableID: StableNodeID(high: 0xfeed, low: id), name: "target",
      provider: 0, families: includeFamily ? [family] : [], properties: [:],
      state: state, powerState: .on, driver: nil)
  }

  private static func targetState(_ selector: UInt8) -> NodeState {
    switch selector % 8 {
    case 0: return .running
    case 1: return .discovered
    case 2: return .matching
    case 3: return .starting
    case 4: return .suspended
    case 5: return .restarting
    case 6: return .failed
    default: return .removed
    }
  }

  // MARK: Independent authority transcriptions

  private static func oracleRegister(
    family: String,
    node: UInt64,
    authority: PublicationAuthority,
    nodeStateRemoved: Bool,
    apiFamilies: Set<String>,
    offeredFamilies: Set<String>,
    existingFamilies: Set<String>
  ) -> FamilyRegistrationRejection? {
    guard !family.isEmpty else { return .malformedFamily }
    guard authority.boundNodes.contains(node) || authority.publishedNodes.contains(node) else {
      return .notNodeDriver
    }
    guard !nodeStateRemoved else { return .nodeRemoved }
    guard apiFamilies.contains(family) else { return .unknownFamily }
    guard offeredFamilies.contains(family) else { return .undeclaredFamily }
    guard !existingFamilies.contains(family) else { return .duplicateEndpoint }
    return nil
  }

  private static func oracleConnect(
    family: String,
    consumerNode: UInt64,
    target: NodeInfo?,
    apiFamilies: Set<String>,
    usedFamilies: Set<String>,
    endpointGrants: Set<DriverFamilyEndpointGrant>
  ) -> DriverFamilyConnectionRejection? {
    guard !family.isEmpty else { return .malformedFamily }
    guard consumerNode != 0 else { return .zeroConsumerNode }
    guard apiFamilies.contains(family) else { return .unknownFamily }
    guard FamilyAuthority.admitsDriverUse(family) else { return .familyNotDriverAccessible }
    guard usedFamilies.contains(family) else { return .undeclaredUse }
    guard endpointGrants.contains(DriverFamilyEndpointGrant(node: consumerNode, family: family))
    else { return .endpointNotGranted }
    guard let target, target.id != 0 else { return .unknownTargetNode }
    guard target.state != .removed else { return .targetNodeRemoved }
    guard target.families.contains(family) else { return .endpointUnavailable }
    return nil
  }

  // MARK: Execution

  private static func executeRegistration(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let salt = Coding.uint64(input, at: base + 16)
    let family = Self.family(Coding.byte(input, at: base))
    let node = Self.node(Coding.byte(input, at: base + 1), salt: salt)
    let authority = Self.authority(node: node, mode: Coding.byte(input, at: base + 2) & 3)
    let bits = Coding.byte(input, at: base + 3)
    let removed = bits & 1 != 0
    var api = Set<String>()
    var offered = Set<String>()
    var existing = Set<String>()
    if bits & 2 != 0 { api.insert(family) }
    if bits & 4 != 0 { offered.insert(family) }
    if bits & 8 != 0 { existing.insert(family) }

    let actual = evaluateRegisterFamily(
      family: family, node: node, authority: authority, nodeStateRemoved: removed,
      apiFamilies: api, offeredFamilies: offered, existingFamilies: existing)
    let oracle = Self.oracleRegister(
      family: family, node: node, authority: authority, nodeStateRemoved: removed,
      apiFamilies: api, offeredFamilies: offered, existingFamilies: existing)
    guard actual == oracle else { return Coding.violation(Invariant.registrationMismatch) }

    if actual == nil { coverage.insert(Coverage.registrationAccepted) }
    if actual != nil { coverage.insert(Coverage.registrationRejected) }
    if family.isEmpty { coverage.insert(Coverage.malformedFamily) }
    if actual == .notNodeDriver { coverage.insert(Coverage.foreignNode) }
    if removed { coverage.insert(Coverage.removedEvidence) }
    if actual == .unknownFamily || actual == .undeclaredFamily {
      coverage.insert(Coverage.catalogOrManifestGap)
    }
    return nil
  }

  private static func executeConnection(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let salt = Coding.uint64(input, at: base + 24)
    let family = Self.family(Coding.byte(input, at: base + 4))
    let consumer = Self.node(Coding.byte(input, at: base + 5), salt: salt)
    let bits = Coding.byte(input, at: base + 6)
    var api = Set<String>()
    var used = Set<String>()
    var grants = Set<DriverFamilyEndpointGrant>()
    if bits & 1 != 0 { api.insert(family) }
    if bits & 2 != 0 { used.insert(family) }
    if bits & 4 != 0 {
      grants.insert(DriverFamilyEndpointGrant(node: consumer, family: family))
    } else if bits & 0x40 != 0 {
      // Foreign near-miss grants are ordinary input. They must not become
      // authority for either another node or another family spelling.
      grants.insert(DriverFamilyEndpointGrant(node: consumer &+ 1, family: family))
      grants.insert(DriverFamilyEndpointGrant(node: consumer, family: family + "!"))
    }

    let targetID = Self.node(Coding.byte(input, at: base + 7) >> 4, salt: salt &+ 1)
    let state = Self.targetState(Coding.byte(input, at: base + 7))
    let target = Self.target(
      present: bits & 8 != 0, family: family, includeFamily: bits & 16 != 0,
      id: targetID, state: state)

    let actual = evaluateDriverConnectFamily(
      family: family, consumerNode: consumer, target: target,
      apiFamilies: api, usedFamilies: used, endpointGrants: grants)
    let oracle = Self.oracleConnect(
      family: family, consumerNode: consumer, target: target,
      apiFamilies: api, usedFamilies: used, endpointGrants: grants)
    guard actual == oracle else { return Coding.violation(Invariant.connectionMismatch) }

    if actual == nil { coverage.insert(Coverage.connectionAccepted) }
    if actual != nil { coverage.insert(Coverage.connectionRejected) }
    if family.isEmpty { coverage.insert(Coverage.malformedFamily) }
    if consumer == 0 || targetID == 0 { coverage.insert(Coverage.foreignNode) }
    if state == .removed { coverage.insert(Coverage.removedEvidence) }
    if actual == .unknownFamily || actual == .familyNotDriverAccessible
      || actual == .undeclaredUse || actual == .endpointNotGranted
    {
      coverage.insert(Coverage.catalogOrManifestGap)
    }
    return nil
  }

  /// Execute one input. Every record and both authority operations consume
  /// cooperative budget before use; incomplete execution is reported rather
  /// than passing partial work.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      guard budget.consume() else { return .incomplete }
      if let outcome = Self.executeRegistration(input: input, base: base, coverage: &coverage) {
        return outcome
      }
      guard budget.consume() else { return .incomplete }
      if let outcome = Self.executeConnection(input: input, base: base, coverage: &coverage) {
        return outcome
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one family registration campaign closure.
public func executeDeviceKitFamilyRegistrationFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitFamilyRegistrationFuzzTarget().execute(input: input, budget: &budget)
}
