import TarwinFirmware

// ACPI 6.5 platform-wide `_OSC` negotiation (§6.2.11). The system-bus object
// is the machine's one negotiation point for several power interfaces: processor
// performance control, low-power idle coordination, thermal sampling,
// processor aggregation, generic event devices and battery charge limiting.
// The primitive keeps firmware's acknowledgement arithmetic exact instead
// of letting each consumer guess feature support from the bits it asked for.

/// Capabilities DWORD1 of the platform-wide `_OSC` interface.
///
/// This is a bit set rather than a boolean inventory because the interface
/// itself is a mask and negotiation is bitwise intersection. Only the bits
/// ACPI has assigned are valid input; gaps remain reserved and are rejected
/// before firmware is invoked.
public struct AcpiPlatformOscSupport: Equatable, Sendable {
  public let bits: UInt32

  public init(bits: UInt32) { self.bits = bits }

  public static let processorAggregatorDevice = AcpiPlatformOscSupport(bits: 0x0000_0001)
  public static let ppcOSTProcessing = AcpiPlatformOscSupport(bits: 0x0000_0002)
  public static let powerResourceD3 = AcpiPlatformOscSupport(bits: 0x0000_0004)
  public static let insertionEjectionOSTProcessing = AcpiPlatformOscSupport(bits: 0x0000_0008)
  public static let platformErrorInterfaces = AcpiPlatformOscSupport(bits: 0x0000_0010)
  public static let collaborativePerformance = AcpiPlatformOscSupport(bits: 0x0000_0020)
  public static let collaborativePerformance2 = AcpiPlatformOscSupport(bits: 0x0000_0040)
  public static let platformCoordinatedLowPowerIdle = AcpiPlatformOscSupport(bits: 0x0000_0080)
  public static let osInitiatedLowPowerIdle = AcpiPlatformOscSupport(bits: 0x0000_0100)
  public static let fastThermalSampling = AcpiPlatformOscSupport(bits: 0x0000_0200)
  public static let over16PStates = AcpiPlatformOscSupport(bits: 0x0000_0400)
  public static let genericEventDevices = AcpiPlatformOscSupport(bits: 0x0000_0800)
  public static let diverseCPPCHighestPerformanceOptimization = AcpiPlatformOscSupport(bits: 0x0000_1000)
  public static let interruptResourceSource = AcpiPlatformOscSupport(bits: 0x0000_2000)
  public static let flexibleCollaborativeRegisters = AcpiPlatformOscSupport(bits: 0x0000_4000)
  public static let ghesAssist = AcpiPlatformOscSupport(bits: 0x0000_8000)
  public static let multiplePCCChannelsForCPPC = AcpiPlatformOscSupport(bits: 0x0001_0000)
  public static let genericInitiator = AcpiPlatformOscSupport(bits: 0x0002_0000)
  public static let nativeUSB4 = AcpiPlatformOscSupport(bits: 0x0004_0000)
  public static let batteryChargeLimiting = AcpiPlatformOscSupport(bits: 0x0008_0000)
  public static let pciBarTargetGAS = AcpiPlatformOscSupport(bits: 0x0010_0000)
  public static let platformRuntimeMechanism = AcpiPlatformOscSupport(bits: 0x0020_0000)
  public static let fixedHardwareOperationRegions = AcpiPlatformOscSupport(bits: 0x0040_0000)

  /// Every bit assigned by revision one of the platform-wide interface. Bits
  /// zero through twenty-two are contiguous assignments; bit twenty-three and
  /// every higher bit are reserved input.
  public static let assigned = AcpiPlatformOscSupport(bits: 0x007f_ffff)

  public func union(_ other: AcpiPlatformOscSupport) -> AcpiPlatformOscSupport {
    AcpiPlatformOscSupport(bits: bits | other.bits)
  }
  public func intersection(_ other: AcpiPlatformOscSupport) -> AcpiPlatformOscSupport {
    AcpiPlatformOscSupport(bits: bits & other.bits)
  }
  public func contains(_ other: AcpiPlatformOscSupport) -> Bool {
    other.bits != 0 && bits & other.bits == other.bits
  }
  public var isEmpty: Bool { bits == 0 }
}

/// The exact returned DWORDs of one platform-wide `_OSC` invocation.
public struct AcpiPlatformOscAnswer: Equatable, Sendable {
  public let statusBits: UInt32
  public let returnedSupportBits: UInt32

  public init(statusBits: UInt32, returnedSupportBits: UInt32) {
    self.statusBits = statusBits
    self.returnedSupportBits = returnedSupportBits
  }

  public var returnedSupport: AcpiPlatformOscSupport {
    AcpiPlatformOscSupport(bits: returnedSupportBits)
  }
  public var oscFailed: Bool { statusBits & 2 != 0 }
  public var unrecognizedUUID: Bool { statusBits & 4 != 0 }
  public var unrecognizedRevision: Bool { statusBits & 8 != 0 }
  public var capabilitiesMasked: Bool { statusBits & 0x10 != 0 }

  /// A request, UUID or revision failure means firmware did not process the
  /// offer. A capabilities-masked answer is not fatal: in the query form it
  /// is the normal way the platform reports partial acknowledgement, and in
  /// the control form the returned mask still states exactly what was
  /// acknowledged.
  var didNotProcess: Bool { statusBits & 0x0e != 0 }
}

/// How one platform-wide negotiation ended, with every firmware answer
/// preserved exactly in invocation order. `control` is nil when the query
/// sequence was not processed or acknowledged none of the requested support.
/// `granted` is the final intersection of the converged query offer with the
/// control answer; it is zero when no feature may be used.
/// Capabilities-masked status alone does not erase a partial acknowledgement.
public struct AcpiPlatformOscNegotiation: Equatable, Sendable {
  public let queries: [AcpiPlatformOscAnswer]
  public let control: AcpiPlatformOscAnswer?
  public let granted: AcpiPlatformOscSupport

  public init(
    queries: [AcpiPlatformOscAnswer], control: AcpiPlatformOscAnswer?,
    granted: AcpiPlatformOscSupport
  ) {
    self.queries = queries
    self.control = control
    self.granted = granted
  }
}

public enum AcpiPlatformOscFailure: Error, Equatable, Sendable {
  case absent
  case evaluation
  case malformed
  case invalidInput
}

// ACPI's `ToUUID` byte order for
// 0811B06E-4A27-44F9-8D60-3CBBC22E7B48.
private let acpiPlatformOscUUID: [UInt8] = [
  0x6e, 0xb0, 0x11, 0x08, 0x27, 0x4a, 0xf9, 0x44,
  0x8d, 0x60, 0x3c, 0xbb, 0xc2, 0x2e, 0x7b, 0x48,
]

func acpiOscDwordBytes(_ first: UInt32, _ second: UInt32) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(8)
  for value in [first, second] {
    for shift in [UInt32(0), 8, 16, 24] {
      bytes.append(UInt8(truncatingIfNeeded: value >> shift))
    }
  }
  return bytes
}

func acpiOscDword(_ bytes: [UInt8], at offset: Int) -> UInt32 {
  UInt32(bytes[offset])
    | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16
    | UInt32(bytes[offset + 3]) << 24
}

private func acpiPlatformOscValue<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, systemBus node: AcpiNodeID,
  arguments: [AcpiValue]
) -> Result<AcpiValue, AcpiPlatformOscFailure> {
  guard let object = acpi.ownObject(node, acpiName("_OSC")) else { return .failure(.absent) }
  guard case .success(let value) = acpi.evaluate(object, arguments),
    let plain = acpi.plain(value)
  else { return .failure(.evaluation) }
  return .success(plain)
}

/// Invoke revision-one platform-wide `_OSC` once.
///
/// The invocation always sends the platform-wide UUID, revision one, count
/// two and exactly two capability DWORDs. DWORD0 carries only the query bit;
/// DWORD1 carries `support`. The answer must be exactly the same two-DWORD
/// buffer. Only ACPI's four standard low status bits and the assigned
/// revision-one support bits are valid in the answer. Reserved or unassigned
/// input support never reaches firmware.
public func acpiPlatformOsc<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, systemBus node: AcpiNodeID,
  query: Bool, support: AcpiPlatformOscSupport
) -> Result<AcpiPlatformOscAnswer, AcpiPlatformOscFailure> {
  guard support.bits != 0, support.bits & ~AcpiPlatformOscSupport.assigned.bits == 0 else {
    return .failure(.invalidInput)
  }
  let capabilities = acpiOscDwordBytes(query ? 1 : 0, support.bits)
  switch acpiPlatformOscValue(
    &acpi, systemBus: node,
    arguments: [
      .buffer(AcpiBytes(acpiPlatformOscUUID)), .integer(1), .integer(2),
      .buffer(AcpiBytes(capabilities)),
    ])
  {
  case .failure(let failure): return .failure(failure)
  case .success(let value):
    guard case .buffer(let buffer) = value, buffer.bytes.count == 8 else {
      return .failure(.malformed)
    }
    let status = acpiOscDword(buffer.bytes, at: 0)
    let returned = acpiOscDword(buffer.bytes, at: 4)
    guard status & ~UInt32(0x1e) == 0,
      returned & ~AcpiPlatformOscSupport.assigned.bits == 0
    else { return .failure(.malformed) }
    return .success(
      AcpiPlatformOscAnswer(statusBits: status, returnedSupportBits: returned))
  }
}

/// Perform the platform-wide query-and-control negotiation for one support
/// offer.
///
/// Each query answer is intersected with the current offer and the reduced
/// offer is queried again until it exactly matches firmware's
/// acknowledgement. That is the substantive form of ACPI's recommendation to
/// query until capabilities are no longer masked; because an intersection can
/// only lose bits, even contradictory firmware cannot make the sequence
/// unbounded. Only the converged offer is used in the control invocation, so
/// the machine never claims a feature firmware did not acknowledge. The final
/// grant is the control answer intersected with that same control offer.
/// Request, UUID or revision failures are fail-closed and no feature is
/// granted; capabilities masking is not, because partial acknowledgement is
/// the interface's exact answer shape. This serialization is a cold-boot
/// firmware operation and the caller owns when it is safe for AML to run.
public func acpiPlatformOscNegotiate<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, systemBus node: AcpiNodeID,
  support: AcpiPlatformOscSupport
) -> Result<AcpiPlatformOscNegotiation, AcpiPlatformOscFailure> {
  var offer = support
  var queries: [AcpiPlatformOscAnswer] = []
  while true {
    let answer: AcpiPlatformOscAnswer
    switch acpiPlatformOsc(&acpi, systemBus: node, query: true, support: offer) {
    case .failure(let failure): return .failure(failure)
    case .success(let value): answer = value
    }
    queries.append(answer)
    guard !answer.didNotProcess else {
      return .success(
        AcpiPlatformOscNegotiation(
          queries: queries, control: nil, granted: AcpiPlatformOscSupport(bits: 0)))
    }
    let acknowledged = offer.intersection(answer.returnedSupport)
    guard !acknowledged.isEmpty else {
      return .success(
        AcpiPlatformOscNegotiation(
          queries: queries, control: nil, granted: AcpiPlatformOscSupport(bits: 0)))
    }
    if acknowledged == offer { break }
    offer = acknowledged
  }

  let control: AcpiPlatformOscAnswer
  switch acpiPlatformOsc(&acpi, systemBus: node, query: false, support: offer) {
  case .failure(let failure): return .failure(failure)
  case .success(let answer): control = answer
  }
  let granted = control.didNotProcess
    ? AcpiPlatformOscSupport(bits: 0)
    : offer.intersection(control.returnedSupport)
  return .success(
    AcpiPlatformOscNegotiation(queries: queries, control: control, granted: granted))
}

/// The control persistence of one machine's platform-wide `_OSC` sequence.
///
/// ACPI requires control once granted to remain requested on every later
/// `_OSC` negotiation in the same boot; there is no relinquish operation.
/// Notify-driven renegotiation and wake from S4 therefore cannot be a fresh
/// negotiation of only the newly interesting bits. This small value type is
/// composition-owned but keeps that wire rule impossible to miss: each call
/// offers the union of the caller's currently desired support and every bit
/// already granted, while `grantedControl` accumulates every grant. The exact
/// per-negotiation query/control answers remain in the returned value.
public struct AcpiPlatformOscNegotiationState: Equatable, Sendable {
  public private(set) var grantedControl: AcpiPlatformOscSupport

  public init() { grantedControl = AcpiPlatformOscSupport(bits: 0) }

  /// Negotiate `support`, preserving every control bit already granted in
  /// this sequence. Empty `support` is valid once control exists because it
  /// is the exact renegotiation of the prior grant after S4 or a capability
  /// change notification. Reserved input is rejected before firmware runs.
  public mutating func negotiate<Host: AcpiHost>(
    _ acpi: inout AcpiInterpreter<Host>, systemBus node: AcpiNodeID,
    support: AcpiPlatformOscSupport
  ) -> Result<AcpiPlatformOscNegotiation, AcpiPlatformOscFailure> {
    guard support.bits & ~AcpiPlatformOscSupport.assigned.bits == 0 else {
      return .failure(.invalidInput)
    }
    let offer = support.union(grantedControl)
    guard !offer.isEmpty else { return .failure(.invalidInput) }
    switch acpiPlatformOscNegotiate(&acpi, systemBus: node, support: offer) {
    case .failure(let failure): return .failure(failure)
    case .success(let negotiation):
      grantedControl = grantedControl.union(negotiation.granted)
      return .success(negotiation)
    }
  }
}

/// The system-bus notification that affects platform-wide `_OSC` control.
public enum AcpiPlatformOscNotification: Equatable, Sendable {
  /// Notify 0x08: feature-control availability changed and OSPM is to
  /// re-evaluate `_OSC` through its persistent negotiation sequence.
  case renegotiate
  /// Any other notification value carries no platform-wide `_OSC` meaning.
  case unsupported(UInt64)
}

/// Classify one system-bus Notify value for platform-wide `_OSC` without
/// turning unknown firmware input into a renegotiation.
public func acpiPlatformOscNotification(_ value: UInt64) -> AcpiPlatformOscNotification {
  value == 8 ? .renegotiate : .unsupported(value)
}
