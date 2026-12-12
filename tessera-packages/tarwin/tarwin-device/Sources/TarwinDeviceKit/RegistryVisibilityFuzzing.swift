// Registry-visibility family-protocol fuzz oracle (DeviceKit.md sections
// 5.4 and 18.4, campaign boundary section 20.4). Inputs are deterministic
// 64-byte records describing a small registry population, one authenticated
// viewer, an application property-publication policy and, for query records,
// one registry query. The oracle independently transcribes the authority
// table and projection rule and compares the complete output, so hidden
// properties or families cannot become existence oracles through malformed
// input.
//
// The bytes are oracle input, never a DeviceKit wire format. Integer fields
// are little endian. Boundary selectors make exact match, one-off mismatch,
// absent consent and wrong-principal evidence ordinary nearby mutations.

private enum RegistryVisibilityFuzzCoding {
  static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
    index < input.count ? input[index] : 0
  }

  static func uint32(_ input: [UInt8], at index: Int) -> UInt32 {
    UInt32(byte(input, at: index))
      | UInt32(byte(input, at: index + 1)) << 8
      | UInt32(byte(input, at: index + 2)) << 16
      | UInt32(byte(input, at: index + 3)) << 24
  }

  /// Boundary-select one nonzero small identity. Zero, one, just below and
  /// just above the fixture modulus, and ordinary residues are all direct
  /// one-byte mutations.
  static func identity(_ raw: UInt64, modulus: UInt64) -> UInt64 {
    switch raw & 0x0f {
    case 0: return 0
    case 1: return 1
    case 2: return modulus == 0 ? 0 : modulus - 1
    case 3: return modulus
    case 4: return modulus == UInt64.max ? UInt64.max : modulus + 1
    case 5: return UInt64.max
    default: return raw % (modulus + 2)
    }
  }

  static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
    .violation(.invariant(invariant))
  }
}

/// Family-protocol fuzz oracle for registry authority and visibility. Every
/// record is independent; state is rebuilt inside one input execution and
/// never depends on campaign iteration history.
public struct DeviceKitRegistryVisibilityFuzzTarget: Sendable {
  private typealias Coding = RegistryVisibilityFuzzCoding

  private static let recordBytes = 64
  private static let keys = ["usb.vendor", "usb.product", "usb.serial", "pci.vendor"]
  private static let families = [
    "UsbDevice", "Serial", "Gpu", "I2C", "Block", "NetworkInterface", "Display",
    "Audio", "Battery", "Unknown",
  ]
  private static let services: [SystemServiceIdentity] = [
    .mosaicDisplay, .audio, .sensor, .camera, .bluetooth, .wireless, .telephony,
    .power, .security, .location, .nfc, .ranging, .haptics, .update, .print,
  ]
  private static let states: [NodeState] = [
    .discovered, .matching, .starting, .running, .suspended, .restarting, .failed,
    .removed,
  ]

  private enum Invariant {
    static let projectionMismatch: UInt64 = 1
    static let batchMismatch: UInt64 = 2
    static let findMismatch: UInt64 = 3
    static let invisibleNodeLeaked: UInt64 = 4
    static let applicationProjectionShape: UInt64 = 5
  }

  private struct FixtureNode {
    let info: NodeInfo
    let usbVendor: UInt64
    let usbProduct: UInt64
  }

  public init() {}

  private static func serviceRequired(by family: String) -> SystemServiceIdentity? {
    switch family {
    case "Display": return .mosaicDisplay
    case "Audio": return .audio
    case "Battery": return .power
    default: return nil
    }
  }

  /// Independent transcription of the section 18.4 authority table for the
  /// fixture families. Unknown families fail closed even when the bytes name
  /// a powerful principal.
  private static func oracleAllows(
    family: String, node: NodeInfo, principal: FamilyClientPrincipal
  ) -> Bool {
    switch family {
    case "Block", "NetworkInterface":
      guard case .kernel = principal else { return false }
      return true

    case "Display", "Audio", "Battery":
      guard case .systemService(let actual) = principal,
        let required = serviceRequired(by: family)
      else { return false }
      return actual == required

    case "Gpu":
      guard case .kmetal(let entitlementSatisfied) = principal else { return false }
      return entitlementSatisfied

    case "I2C":
      guard case .driver(let declaredUse) = principal else { return false }
      return declaredUse

    case "UsbDevice":
      switch principal {
      case .driver(let declaredUse):
        return declaredUse
      case .application(let grants, let consent):
        guard consent, let vendor = node.properties["usb.vendor"]?.numeric,
          let product = node.properties["usb.product"]?.numeric
        else { return false }
        return grants.contains(DeviceAccessGrant(vendor: vendor, product: product))
      default:
        return false
      }

    case "Serial":
      guard case .application(let grants, let consent) = principal, consent,
        let vendor = node.properties["usb.vendor"]?.numeric,
        let product = node.properties["usb.product"]?.numeric
      else { return false }
      return grants.contains(DeviceAccessGrant(vendor: vendor, product: product))

    default:
      return false
    }
  }

  private static func oracleProject(
    node: NodeInfo, viewer: RegistryViewer,
    publicationMask: UInt16
  ) -> NodeInfo? {
    switch viewer {
    case .system:
      return node
    case .familyClient(let principal):
      let visible = node.families.filter { oracleAllows(family: $0, node: node, principal: principal) }
      guard !visible.isEmpty else { return nil }
      guard case .application = principal else { return node }
      var projected = node
      projected.families = visible
      var properties: [String: PropertyValue] = [:]
      for family in visible {
        for (key, value) in node.properties where publishes(mask: publicationMask, family: family, key: key) {
          properties[key] = value
        }
      }
      projected.properties = properties
      return projected
    }
  }

  private static func publishes(mask: UInt16, family: String, key: String) -> Bool {
    guard let familyIndex = families.firstIndex(of: family), familyIndex < 4,
      let keyIndex = keys.firstIndex(of: key)
    else { return false }
    return mask & (UInt16(1) << UInt16(familyIndex * 4 + keyIndex)) != 0
  }

  private static func decodeFamilies(selector: UInt8, mask: UInt16) -> [String] {
    var result = [families[Int(selector) % families.count]]
    for index in families.indices where mask & (UInt16(1) << UInt16(index)) != 0 {
      let family = families[index]
      if !result.contains(family) { result.append(family) }
    }
    return result
  }

  private static func decodeNode(
    input: [UInt8], base: Int, position: Int
  ) -> FixtureNode {
    let vendorRaw = Coding.uint32(input, at: base + 16 + position * 4)
    let productRaw = Coding.uint32(input, at: base + 28 + position * 4)
    let vendor = Coding.identity(UInt64(vendorRaw), modulus: 0x1000)
    let product = Coding.identity(UInt64(productRaw), modulus: 0x100)
    let familyMask = UInt16(Coding.byte(input, at: base + 40 + position * 2))
      | UInt16(Coding.byte(input, at: base + 41 + position * 2)) << 8
    let families = decodeFamilies(
      selector: Coding.byte(input, at: base + 4 + position), mask: familyMask)
    let state = states[Int(Coding.byte(input, at: base + 7 + position)) % states.count]
    let power = NodePowerState(rawValue: Coding.byte(input, at: base + 10 + position) % 4) ?? .off
    let serialByte = Coding.byte(input, at: base + 46 + position)
    let properties: [String: PropertyValue] = [
      "usb.vendor": .u64(vendor),
      "usb.product": .u64(product),
      "usb.serial": .string("serial-\(serialByte)"),
      "pci.vendor": .u64(UInt64(position + 1) << 32 | vendor),
    ]
    let id = UInt64(position + 1)
    return FixtureNode(
      info: NodeInfo(
        id: id, stableID: StableNodeID(high: 0x52_56, low: id), name: "node\(position)",
        provider: UInt64(position), families: families, properties: properties,
        state: state, powerState: power, driver: nil),
      usbVendor: vendor, usbProduct: product)
  }

  private static func decodePopulation(input: [UInt8], base: Int) -> [FixtureNode] {
    let count = Int(Coding.byte(input, at: base + 3) % 3) + 1
    return (0..<count).map { decodeNode(input: input, base: base, position: $0) }
  }

  private static func decodeViewer(
    input: [UInt8], base: Int, first: FixtureNode
  ) -> RegistryViewer {
    let kind = Coding.byte(input, at: base + 1) % 8
    let flag = Coding.byte(input, at: base + 2) & 1 != 0
    let service = services[Int(Coding.byte(input, at: base + 15)) % services.count]
    switch kind {
    case 0:
      return .system
    case 1:
      return .familyClient(.kernel)
    case 2:
      return .familyClient(.systemService(service))
    case 3:
      return .familyClient(.kmetal(entitlementSatisfied: flag))
    case 4:
      return .familyClient(.driver(declaredUse: flag))
    default:
      let grantMode = Coding.byte(input, at: base + 56) % 5
      var grants = Set<DeviceAccessGrant>()
      switch grantMode {
      case 1, 3:
        grants.insert(DeviceAccessGrant(vendor: first.usbVendor, product: first.usbProduct))
      case 2:
        grants.insert(
          DeviceAccessGrant(vendor: first.usbVendor, product: first.usbProduct &+ 1))
      case 4:
        grants.insert(DeviceAccessGrant(vendor: first.usbVendor &+ 1, product: first.usbProduct))
      default:
        break
      }
      if grantMode == 3 {
        grants.insert(DeviceAccessGrant(vendor: 0xffff, product: 0xffff))
      }
      return .familyClient(
        .application(grants: grants, userConsent: flag && kind != 7))
    }
  }

  private static func decodeQuery(
    input: [UInt8], base: Int, population: [FixtureNode]
  ) -> RegistryQuery {
    let first = population[0].info
    var families: [String] = []
    let familyMode = Coding.byte(input, at: base + 57) % 4
    if familyMode == 1 || familyMode == 3, let family = first.families.first {
      families.append(family)
    }
    if familyMode == 2 || familyMode == 3 {
      families.append("AbsentFamily")
    }

    var properties: [(String, PropertyValue)] = []
    let propertyMode = Coding.byte(input, at: base + 58) % 5
    if propertyMode != 0 {
      let keyIndex = Int(Coding.byte(input, at: base + 59)) % keys.count
      let key = keys[keyIndex]
      if var value = first.properties[key] {
        if propertyMode == 2 || propertyMode == 4 {
          value = mutated(value)
        }
        properties.append((key, value))
      }
      if propertyMode >= 3 {
        properties.append(("hidden.never.present", .bool(true)))
      }
    }

    var queryStates: [NodeState] = []
    switch Coding.byte(input, at: base + 60) % 4 {
    case 1:
      queryStates = [first.state]
    case 2:
      queryStates = states.filter { $0 != first.state }.map { $0 }
    case 3:
      queryStates = [
        first.state,
        states[((states.firstIndex(of: first.state) ?? 0) + 1) % states.count],
      ]
    default:
      break
    }
    return RegistryQuery(families: families, properties: properties, states: queryStates)
  }

  private static func mutated(_ value: PropertyValue) -> PropertyValue {
    switch value {
    case .bool(let x): return .bool(!x)
    case .i64(let x): return .i64(x &+ 1)
    case .u64(let x): return .u64(x &+ 1)
    case .f64(let x): return .f64(x + 1)
    case .string(let x): return .string(x + "!")
    case .bytes(let x): return .bytes(x + [0])
    case .array(let x): return .array(x + [.bool(false)])
    case .dictionary(var x):
      x["mutated"] = .bool(true)
      return .dictionary(x)
    }
  }

  private static func oracleFind(
    population: [FixtureNode], query: RegistryQuery, viewer: RegistryViewer,
    publicationMask: UInt16
  ) -> [NodeInfo] {
    population.compactMap {
      oracleProject(node: $0.info, viewer: viewer, publicationMask: publicationMask)
    }.filter { node in
      for family in query.families where !node.families.contains(family) { return false }
      for (key, value) in query.properties where node.properties[key] != value { return false }
      if !query.states.isEmpty && !query.states.contains(node.state) { return false }
      return true
    }
  }

  private static func publicationPolicy(mask: UInt16) -> (String, String) -> Bool {
    { family, key in publishes(mask: mask, family: family, key: key) }
  }

  private static func viewerIsApplication(_ viewer: RegistryViewer) -> Bool {
    guard case .familyClient(let principal) = viewer else { return false }
    guard case .application = principal else { return false }
    return true
  }

  private static func addCoverage(
    _ coverage: inout Set<UInt64>, operation: UInt8, viewer: RegistryViewer,
    population: [FixtureNode], projected: [NodeInfo]
  ) {
    coverage.insert(UInt64(operation) << 8)
    switch viewer {
    case .system:
      coverage.insert(0x1_0000)
    case .familyClient(.kernel):
      coverage.insert(0x2_0000)
    case .familyClient(.systemService(let service)):
      coverage.insert(0x3_0000 | UInt64(services.firstIndex(of: service) ?? 0))
    case .familyClient(.kmetal(let entitled)):
      coverage.insert(entitled ? 0x4_0001 : 0x4_0000)
    case .familyClient(.driver(let declared)):
      coverage.insert(declared ? 0x5_0001 : 0x5_0000)
    case .familyClient(.application(_, let consent)):
      coverage.insert(consent ? 0x6_0001 : 0x6_0000)
    }
    coverage.insert(0x10_0000 | UInt64(population.count))
    coverage.insert(0x20_0000 | UInt64(projected.count))
    if projected.count != population.count { coverage.insert(0x30_0000) }
  }

  /// Execute one input. Each record consumes budget before being interpreted;
  /// a record whose population or query cannot be examined inside the budget
  /// is incomplete rather than partial evidence.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let operation = Coding.byte(input, at: base) % 3
      let publicationMask = UInt16(Coding.byte(input, at: base + 61))
        | UInt16(Coding.byte(input, at: base + 62)) << 8
      let population = Self.decodePopulation(input: input, base: base)
      for _ in population {
        guard budget.consume() else { return .incomplete }
      }
      guard let first = population.first else { return .incomplete }
      let viewer = Self.decodeViewer(input: input, base: base, first: first)
      let nodes = population.map(\.info)

      switch operation {
      case 0:
        let actual = RegistryVisibility.project(
          node: first.info, for: viewer,
          publishesApplicationProperty: Self.publicationPolicy(mask: publicationMask))
        let expected = Self.oracleProject(
          node: first.info, viewer: viewer, publicationMask: publicationMask)
        guard actual == expected else {
          return Coding.violation(Invariant.projectionMismatch)
        }
        if let projected = actual, Self.viewerIsApplication(viewer) {
          guard Set(projected.families).isSubset(of: Set(first.info.families)),
            Set(projected.properties.keys).isSubset(of: Set(first.info.properties.keys))
          else { return Coding.violation(Invariant.applicationProjectionShape) }
        }
        Self.addCoverage(
          &coverage, operation: operation, viewer: viewer, population: population,
          projected: actual.map { [$0] } ?? [])

      case 1:
        let actual = RegistryVisibility.project(
          nodes: nodes, for: viewer,
          publishesApplicationProperty: Self.publicationPolicy(mask: publicationMask))
        let expected = population.compactMap {
          Self.oracleProject(node: $0.info, viewer: viewer, publicationMask: publicationMask)
        }
        guard actual == expected else { return Coding.violation(Invariant.batchMismatch) }
        guard actual.map(\.id) == expected.map(\.id) else {
          return Coding.violation(Invariant.invisibleNodeLeaked)
        }
        Self.addCoverage(
          &coverage, operation: operation, viewer: viewer, population: population,
          projected: actual)

      default:
        let query = Self.decodeQuery(input: input, base: base, population: population)
        let actual = RegistryVisibility.find(
          in: nodes, query: query, viewer: viewer,
          publishesApplicationProperty: Self.publicationPolicy(mask: publicationMask))
        let expected = Self.oracleFind(
          population: population, query: query, viewer: viewer,
          publicationMask: publicationMask)
        guard actual == expected else { return Coding.violation(Invariant.findMismatch) }
        Self.addCoverage(
          &coverage, operation: operation, viewer: viewer, population: population,
          projected: actual)
        coverage.insert(0x40_0000 | UInt64(query.families.count) << 4 | UInt64(query.properties.count))
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one registry-visibility campaign closure.
public func executeDeviceKitRegistryVisibilityFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitRegistryVisibilityFuzzTarget().execute(input: input, budget: &budget)
}
