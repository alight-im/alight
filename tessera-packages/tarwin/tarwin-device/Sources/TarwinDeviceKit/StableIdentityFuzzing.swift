// Stable node identity fuzz oracle (DeviceKit.md sections 5.1, 9.1 and
// 20.4). Deterministic records boundary-encode salt shape, evidence lengths,
// parent identity and content. The oracle independently transcribes rejection
// ordering and canonical material encoding, then compares the complete typed
// result with production derivation.

/// The deterministic stable-identity oracle. Persistent salt storage,
/// canonical bus-path production, registry insertion and publication
/// authority are composition evidence; this target owns exact identity
/// validation, material shape and derivation output.
public struct DeviceKitStableIdentityFuzzTarget: Sendable {
  private static let recordBytes = 80

  public init() {}

  private enum Invariant {
    static let saltShapeMismatch: UInt64 = 1
    static let hardwareMismatch: UInt64 = 2
    static let childMismatch: UInt64 = 3
    static let publicationMismatch: UInt64 = 4
  }

  private enum Coverage {
    static let hardwareOperation: UInt64 = 0x10_0000
    static let childOperation: UInt64 = 0x20_0000
    static let publicationOperation: UInt64 = 0x30_0000
    static let invalidSalt: UInt64 = 0x1_0000
    static let rejected: UInt64 = 0x2_0000
    static let derived: UInt64 = 0x3_0000
  }

  private enum Coding {
    static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
      guard index >= 0, index < input.count else { return 0 }
      return input[index]
    }

    static func uint16(_ input: [UInt8], at index: Int) -> UInt16 {
      UInt16(byte(input, at: index)) | UInt16(byte(input, at: index + 1)) << 8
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

  private struct Evidence {
    let salt: DeviceSalt?
    let saltConsistent: Bool
    let primary: [UInt8]
    let serial: [UInt8]
    let parent: StableNodeID
  }

  // MARK: Input decoding

  private static func boundaryLength(selector: UInt8, raw: UInt16, maximum: Int) -> Int {
    switch selector & 0x0f {
    case 0: return 0
    case 1: return 1
    case 2: return maximum - 1
    case 3: return maximum
    case 4: return maximum + 1
    case 5: return min(2, maximum + 1)
    case 6: return maximum / 2
    default: return Int(raw) % (maximum + 2)
    }
  }

  private static func evidenceBytes(count: Int, seed: UInt8, invert: Bool) -> [UInt8] {
    guard count > 0 else { return [] }
    var output: [UInt8] = []
    output.reserveCapacity(count)
    for index in 0..<count {
      var byte = seed &+ UInt8(truncatingIfNeeded: index &* 31) &+ UInt8(truncatingIfNeeded: index >> 3)
      if invert { byte = ~byte }
      output.append(byte)
    }
    return output
  }

  private static func decodeParent(input: [UInt8], base: Int) -> StableNodeID {
    let selector = Coding.byte(input, at: base + 6) % 6
    let high: UInt64
    let low: UInt64
    switch selector {
    case 0:
      high = 0
      low = 0
    case 1:
      high = Coding.uint64(input, at: base + 8)
      low = Coding.uint64(input, at: base + 16)
    case 2:
      high = UInt64.max
      low = UInt64.max
    case 3:
      high = 1
      low = 0
    case 4:
      high = 0
      low = 1
    default:
      high = Coding.uint64(input, at: base + 8) ^ 0x9e37_79b9_7f4a_7c15
      low = Coding.uint64(input, at: base + 16) ^ 0xbf58_476d_1ce4_e5b9
    }
    return StableNodeID(high: high, low: low)
  }

  private static func decodeEvidence(input: [UInt8], base: Int, childEvidence: Bool) -> Evidence {
    let saltLength = boundaryLength(
      selector: Coding.byte(input, at: base + 1),
      raw: Coding.uint16(input, at: base + 24), maximum: 32)
    let nonzeroSalt = Coding.byte(input, at: base + 2) & 1 != 0
    let saltBytes: [UInt8]
    if nonzeroSalt {
      saltBytes = evidenceBytes(count: saltLength, seed: 0x5a, invert: false)
    } else {
      saltBytes = [UInt8](repeating: 0, count: saltLength)
    }
    let salt = DeviceSalt(saltBytes)
    let saltConsistent = (salt != nil)
      == (saltBytes.count == 32 && saltBytes.contains(where: { $0 != 0 }))

    let primaryMaximum = childEvidence
      ? StableNodeIdentityLimits.busLocalAddressBytes : StableNodeIdentityLimits.busPathBytes
    let primaryLength = boundaryLength(
      selector: Coding.byte(input, at: base + 3),
      raw: Coding.uint16(input, at: base + 26), maximum: primaryMaximum)
    let serialLength = boundaryLength(
      selector: Coding.byte(input, at: base + 4),
      raw: Coding.uint16(input, at: base + 28), maximum: StableNodeIdentityLimits.serialBytes)
    let contentSeed = Coding.byte(input, at: base + 5)
    return Evidence(
      salt: salt,
      saltConsistent: saltConsistent,
      primary: evidenceBytes(
        count: primaryLength, seed: contentSeed, invert: contentSeed & 1 != 0),
      serial: evidenceBytes(
        count: serialLength, seed: contentSeed &+ 17, invert: contentSeed & 2 != 0),
      parent: decodeParent(input: input, base: base))
  }

  // MARK: Independent canonical derivation

  private static func appendUInt16LE(_ value: Int, into output: inout [UInt8]) {
    output.append(UInt8(truncatingIfNeeded: value))
    output.append(UInt8(truncatingIfNeeded: value >> 8))
  }

  private static func appendUInt64LE(_ value: UInt64, into output: inout [UInt8]) {
    for shift in stride(from: 0, through: 56, by: 8) {
      output.append(UInt8(truncatingIfNeeded: value >> shift))
    }
  }

  private static func appendEvidence(_ bytes: [UInt8], into output: inout [UInt8]) {
    appendUInt16LE(bytes.count, into: &output)
    output.append(contentsOf: bytes)
  }

  private static func oracleIdentity(
    context: String, material: [UInt8]
  ) -> Result<StableNodeID, StableNodeIdentityRejection> {
    guard
      let digest = stableIdentityDeriveBlake3Key(
        context: Array(context.utf8), material: material)
    else { return .failure(.zeroDerivedIdentity) }
    let high = UInt64(digest.w0) | UInt64(digest.w1) << 32
    let low = UInt64(digest.w2) | UInt64(digest.w3) << 32
    guard high != 0 || low != 0 else { return .failure(.zeroDerivedIdentity) }
    return .success(StableNodeID(high: high, low: low))
  }

  /// Independent hardware derivation transcription: path emptiness, path
  /// bound and serial bound fail in specification order before any digest is
  /// formed; the material is salt, counted path and counted serial.
  private static func oracleHardware(
    busPath: [UInt8], serial: [UInt8], salt: DeviceSalt
  ) -> Result<StableNodeID, StableNodeIdentityRejection> {
    guard !busPath.isEmpty else { return .failure(.emptyBusPath) }
    guard busPath.count <= StableNodeIdentityLimits.busPathBytes else {
      return .failure(.oversizedBusPath)
    }
    guard serial.count <= StableNodeIdentityLimits.serialBytes else {
      return .failure(.oversizedSerial)
    }
    var material: [UInt8] = []
    material.append(contentsOf: salt.bytes)
    appendEvidence(busPath, into: &material)
    appendEvidence(serial, into: &material)
    return oracleIdentity(
      context: "Tessera DeviceKit stable hardware node identity 26.11", material: material)
  }

  /// Independent child derivation transcription: zero parent, empty address,
  /// address bound and serial bound fail in specification order; the material
  /// is salt, exact parent words, counted address and counted serial.
  private static func oracleChild(
    parent: StableNodeID, address: [UInt8], serial: [UInt8], salt: DeviceSalt
  ) -> Result<StableNodeID, StableNodeIdentityRejection> {
    guard !parent.isZero else { return .failure(.zeroParentStableID) }
    guard !address.isEmpty else { return .failure(.emptyBusLocalAddress) }
    guard address.count <= StableNodeIdentityLimits.busLocalAddressBytes else {
      return .failure(.oversizedBusLocalAddress)
    }
    guard serial.count <= StableNodeIdentityLimits.serialBytes else {
      return .failure(.oversizedSerial)
    }
    var material: [UInt8] = []
    material.append(contentsOf: salt.bytes)
    appendUInt64LE(parent.high, into: &material)
    appendUInt64LE(parent.low, into: &material)
    appendEvidence(address, into: &material)
    appendEvidence(serial, into: &material)
    return oracleIdentity(
      context: "Tessera DeviceKit stable child node identity 26.11", material: material)
  }

  private static func derivationSucceeded(
    _ result: Result<StableNodeID, StableNodeIdentityRejection>
  ) -> Bool {
    if case .success = result { return true }
    return false
  }

  // MARK: Operations

  private static func executeHardware(
    evidence: Evidence, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    guard evidence.saltConsistent else {
      return Coding.violation(Invariant.saltShapeMismatch)
    }
    guard let salt = evidence.salt else {
      coverage.insert(Coverage.hardwareOperation | Coverage.invalidSalt)
      return nil
    }
    let actual = deriveHardwareStableNodeID(
      busPath: evidence.primary, serial: evidence.serial, salt: salt)
    let expected = oracleHardware(busPath: evidence.primary, serial: evidence.serial, salt: salt)
    guard actual == expected else { return Coding.violation(Invariant.hardwareMismatch) }
    coverage.insert(
      Coverage.hardwareOperation
        | (Self.derivationSucceeded(expected) ? Coverage.derived : Coverage.rejected))
    return nil
  }

  private static func executeChild(
    evidence: Evidence, publication: Bool, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    guard evidence.saltConsistent else {
      return Coding.violation(Invariant.saltShapeMismatch)
    }
    guard let salt = evidence.salt else {
      coverage.insert(
        (publication ? Coverage.publicationOperation : Coverage.childOperation)
          | Coverage.invalidSalt)
      return nil
    }
    let expected = oracleChild(
      parent: evidence.parent, address: evidence.primary, serial: evidence.serial, salt: salt)
    if publication {
      let description = NodeDescriptionInput(
        name: "published-child", busLocalAddress: evidence.primary,
        serial: evidence.serial, properties: [:])
      let actual = derivePublishedStableNodeID(
        parent: evidence.parent, description: description, salt: salt)
      guard actual == expected else {
        return Coding.violation(Invariant.publicationMismatch)
      }
    } else {
      let actual = deriveChildStableNodeID(
        parent: evidence.parent, busLocalAddress: evidence.primary,
        serial: evidence.serial, salt: salt)
      guard actual == expected else { return Coding.violation(Invariant.childMismatch) }
    }
    coverage.insert(
      (publication ? Coverage.publicationOperation : Coverage.childOperation)
        | (Self.derivationSucceeded(expected) ? Coverage.derived : Coverage.rejected))
    return nil
  }

  /// Execute one input. Every record and evidence field consumes cooperative
  /// budget before use; incomplete execution is reported rather than passing
  /// partial work.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let operation = Coding.byte(input, at: base) % 3
      let evidence = Self.decodeEvidence(
        input: input, base: base, childEvidence: operation != 0)
      for _ in 0..<3 {
        guard budget.consume() else { return .incomplete }
      }
      let outcome: DeviceKitFuzzOutcome?
      switch operation {
      case 0:
        outcome = Self.executeHardware(evidence: evidence, coverage: &coverage)
      case 1:
        outcome = Self.executeChild(evidence: evidence, publication: false, coverage: &coverage)
      default:
        outcome = Self.executeChild(evidence: evidence, publication: true, coverage: &coverage)
      }
      if let outcome { return outcome }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one stable-identity campaign closure.
public func executeDeviceKitStableIdentityFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitStableIdentityFuzzTarget().execute(input: input, budget: &budget)
}
