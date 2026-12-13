// Match-override family-protocol fuzz oracle (DeviceKit.md sections 6.5 and
// 20.4). Inputs are deterministic 64-byte records describing one complete
// replacement policy. The oracle independently transcribes validation order
// and override application, then compares both with the implementation so a
// malformed replacement cannot partially pass as valid policy and a pin,
// exclusion or generic preference cannot silently change meaning.
//
// The bytes are oracle input, never a policy-store or manager wire format.
// Descriptor modes make duplicate, conflicting, empty, oversized and
// over-capacity evidence ordinary nearby mutations instead of rare deep
// searches.

private enum MatchOverrideFuzzCoding {
  static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
    index < input.count ? input[index] : 0
  }

  static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
    .violation(.invariant(invariant))
  }
}

/// Family-protocol fuzz oracle for section 6.5 match-override decisions.
/// Every record is independent; no validation or candidate state survives
/// between inputs or campaign iterations.
public struct DeviceKitMatchOverrideFuzzTarget: Sendable {
  private typealias Coding = MatchOverrideFuzzCoding

  private static let recordBytes = 64
  private static let descriptorBytes = 6
  private static let descriptorCount = 6

  private enum Invariant {
    static let validationMismatch: UInt64 = 1
    static let validPolicyMismatch: UInt64 = 2
    static let applicationMismatch: UInt64 = 3
    static let pinShapeMismatch: UInt64 = 4
    static let fixtureShapeMismatch: UInt64 = 5
  }

  private enum Coverage {
    static let valid: UInt64 = 0x1_0000
    static let rejected: UInt64 = 0x2_0000
    static let pin: UInt64 = 0x3_0000
    static let exclusion: UInt64 = 0x4_0000
    static let preferGeneric: UInt64 = 0x5_0000
    static let emptyPolicy: UInt64 = 0x6_0000
  }

  public init() {}

  private static func identity(
    packageSelector: UInt8, driverSelector: UInt8, malformed: UInt8
  ) -> (package: String, driver: String) {
    func part(_ selector: UInt8, _ role: String) -> String {
      switch selector % 6 {
      case 0: return "vendor-" + role
      case 1: return "generic-" + role
      case 2: return "bad-" + role
      case 3: return "other-" + role
      case 4: return "missing-" + role
      default: return String(repeating: role == "package" ? "p" : "d", count: 129)
      }
    }
    var package = part(packageSelector, "package")
    var driver = part(driverSelector, "driver")
    switch malformed % 8 {
    case 1:
      package = ""
    case 2:
      driver = ""
    case 3:
      package = String(repeating: "p", count: 129)
    case 4:
      driver = String(repeating: "d", count: 129)
    default:
      break
    }
    return (package, driver)
  }

  /// Decode one policy in application order. Explicit descriptor mutations
  /// copy a prior entry or manufacture a pin/exclusion conflict, while the
  /// small valid identity pool also lets ordinary mutations reach those same
  /// states without depending on one scripted bit pattern.
  private static func decodeOverrides(input: [UInt8], base: Int) -> [MatchOverride] {
    let count = Int(Coding.byte(input, at: base) % 20)
    var overrides: [MatchOverride] = []
    overrides.reserveCapacity(count)
    for index in 0..<count {
      let descriptor = base + 8 + (index % descriptorCount) * descriptorBytes
      let mode = Coding.byte(input, at: descriptor + 3) % 8
      if mode == 1, index > 0 {
        overrides.append(overrides[index - 1])
        continue
      }
      if mode == 2, let pin = overrides.firstPinIdentity {
        overrides.append(.exclude(package: pin.package, driver: pin.driver))
        continue
      }
      let identity = identity(
        packageSelector: Coding.byte(input, at: descriptor),
        driverSelector: Coding.byte(input, at: descriptor + 1),
        malformed: Coding.byte(input, at: descriptor + 4))
      switch Coding.byte(input, at: descriptor + 2) % 3 {
      case 0:
        overrides.append(.pin(package: identity.package, driver: identity.driver))
      case 1:
        overrides.append(.exclude(package: identity.package, driver: identity.driver))
      default:
        overrides.append(.preferGeneric)
      }
    }
    return overrides
  }

  /// Independent transcription of `validateMatchOverrides`, including the
  /// order in which rejection evidence is found. The count bound is checked
  /// before entry contents, exact repetition before identity shape, the first
  /// extra pin at its own entry, and pin/exclusion conflict only after the
  /// complete replacement has been scanned.
  private static func oracleValidate(_ overrides: [MatchOverride]) -> MatchOverrideRejection? {
    guard overrides.count <= 16 else { return .tooManyOverrides }
    var pin: (package: String, driver: String)?
    var exclusions: [(package: String, driver: String)] = []
    for index in overrides.indices {
      let override = overrides[index]
      for prior in overrides[..<index] where prior == override { return .duplicateOverride }
      switch override {
      case .pin(let package, let driver):
        guard !package.isEmpty, !driver.isEmpty,
          package.utf8.count <= 128, driver.utf8.count <= 128
        else { return .malformedIdentity }
        guard pin == nil else { return .multiplePins }
        pin = (package, driver)
      case .exclude(let package, let driver):
        guard !package.isEmpty, !driver.isEmpty,
          package.utf8.count <= 128, driver.utf8.count <= 128
        else { return .malformedIdentity }
        exclusions.append((package, driver))
      case .preferGeneric:
        break
      }
    }
    if let pin {
      for exclusion in exclusions
      where exclusion.package == pin.package && exclusion.driver == pin.driver {
        return .conflictingPinAndExclusion
      }
    }
    return nil
  }

  private static func dictionary(vendor: Bool) -> MatchDictionary? {
    MatchDictionary(
      forms: [(vendor ? "pci.vendor" : "pci.class", .scalar(.u64(1)))], score: 100)
  }

  private static func candidate(
    package: String, driver: String, vendor: Bool, apiMonth: UInt16
  ) -> MatchCandidate? {
    guard let dictionary = dictionary(vendor: vendor),
      let api = DriverAPIVersion(year: 26, month: apiMonth)
    else { return nil }
    return MatchCandidate(
      package: package, driver: driver, dictionary: dictionary, driverAPI: api)
  }

  /// A fixed already-ranked candidate population. Vendor and generic shape is
  /// what override application consumes; matching and scoring happen before
  /// this boundary and are not part of the oracle input.
  private static func candidates() -> [MatchCandidate]? {
    let shapes = [
      ("vendor-package", "vendor-driver", true, UInt16(12)),
      ("generic-package", "generic-driver", false, UInt16(11)),
      ("bad-package", "bad-driver", true, UInt16(12)),
      ("other-package", "other-driver", false, UInt16(11)),
      ("extra-package", "extra-driver", true, UInt16(11)),
    ]
    var result: [MatchCandidate] = []
    for (package, driver, vendor, month) in shapes {
      guard let candidate = candidate(
        package: package, driver: driver, vendor: vendor, apiMonth: month)
      else { return nil }
      result.append(candidate)
    }
    return result
  }

  /// Independent transcription of section 6.5 application over an already
  /// ranked list: remove every exact exclusion, let one pin select exactly
  /// its driver with no fallback, otherwise stably partition generic entries
  /// ahead of vendor entries only when `preferGeneric` is present.
  private static func oracleApply(
    _ candidates: [MatchCandidate], overrides: [MatchOverride]
  ) -> [MatchCandidate] {
    var result = candidates.filter { candidate in
      !overrides.contains { override in
        if case .exclude(let package, let driver) = override {
          return candidate.package == package && candidate.driver == driver
        }
        return false
      }
    }
    for override in overrides {
      if case .pin(let package, let driver) = override {
        return result.filter { $0.package == package && $0.driver == driver }
      }
    }
    if overrides.contains(.preferGeneric) {
      let generic = result.filter { !$0.dictionary.constrainsVendor }
      let vendor = result.filter { $0.dictionary.constrainsVendor }
      result = generic + vendor
    }
    return result
  }

  private static func rejectionEdge(_ rejection: MatchOverrideRejection) -> UInt64 {
    switch rejection {
    case .unknownNode: return 1
    case .tooManyOverrides: return 2
    case .malformedIdentity: return 3
    case .duplicateOverride: return 4
    case .multiplePins: return 5
    case .conflictingPinAndExclusion: return 6
    }
  }

  /// Execute one input. Every record and decoded override consumes budget;
  /// the candidate population is fixed, so cost follows policy entries rather
  /// than campaign history.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let overrides = Self.decodeOverrides(input: input, base: base)
      for _ in overrides {
        guard budget.consume() else { return .incomplete }
      }
      let actualRejection = validateMatchOverrides(overrides)
      let expectedRejection = Self.oracleValidate(overrides)
      guard actualRejection == expectedRejection else {
        return Coding.violation(Invariant.validationMismatch)
      }
      if overrides.isEmpty { coverage.insert(Coverage.emptyPolicy) }
      if overrides.containsPin { coverage.insert(Coverage.pin) }
      if overrides.containsExclusion { coverage.insert(Coverage.exclusion) }
      if overrides.contains(.preferGeneric) { coverage.insert(Coverage.preferGeneric) }

      if let rejection = actualRejection {
        coverage.insert(Coverage.rejected | Self.rejectionEdge(rejection) << 4)
        continue
      }
      coverage.insert(Coverage.valid)
      guard overrides.count <= 16, !overrides.hasMalformedIdentity else {
        return Coding.violation(Invariant.validPolicyMismatch)
      }

      guard let candidates = Self.candidates() else {
        return Coding.violation(Invariant.fixtureShapeMismatch)
      }
      for _ in candidates {
        guard budget.consume() else { return .incomplete }
      }
      let actual = applyOverrides(candidates, overrides: overrides)
      let expected = Self.oracleApply(candidates, overrides: overrides)
      guard actual == expected else {
        return Coding.violation(Invariant.applicationMismatch)
      }
      if let pin = overrides.firstPinIdentity {
        guard actual.allSatisfy({ $0.package == pin.package && $0.driver == pin.driver }) else {
          return Coding.violation(Invariant.pinShapeMismatch)
        }
      }
      coverage.insert(0x7_0000 | UInt64(actual.count))
    }
    return .completed(coverage: coverage.sorted())
  }
}

private extension Array where Element == MatchOverride {
  var firstPinIdentity: (package: String, driver: String)? {
    for override in self {
      if case .pin(let package, let driver) = override { return (package, driver) }
    }
    return nil
  }

  var containsPin: Bool { firstPinIdentity != nil }

  var containsExclusion: Bool {
    contains { override in
      if case .exclude = override { return true }
      return false
    }
  }

  var hasMalformedIdentity: Bool {
    contains { override in
      switch override {
      case .pin(let package, let driver), .exclude(let package, let driver):
        return package.isEmpty || driver.isEmpty || package.utf8.count > 128
          || driver.utf8.count > 128
      case .preferGeneric:
        return false
      }
    }
  }
}

/// Convenience target binding for one match-override campaign closure.
public func executeDeviceKitMatchOverrideFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitMatchOverrideFuzzTarget().execute(input: input, budget: &budget)
}
