import TarwinDevice

// PCI family admission and error-policy fuzz oracle (DeviceKit.md section
// 20.4). Inputs are scripts of fixed-size operation records for the pure
// section 10.1 decisions the resizable-BAR/L1.2/SR-IOV oracle does not
// carry: shared-virtual-addressing feature admission (DV-062) and Advanced
// Error Reporting sample classification (DV-046). Trusted platform and
// enumeration facts are fixtures of the bytes themselves because both are
// decision inputs here; nothing in these decisions trusts device-mutable
// state, so every field is hostile input. The encodings are oracle inputs,
// never PCI wire formats.
//
// Integer fields are little endian. As in the other oracles, low nibbles
// select exact boundary evidence so one-byte mutations move directly across
// lower bounds, upper bounds, overflow and ordinary values rather than
// waiting for random bytes to assemble those edges.

private enum PciAdmissionFuzzCoding {
  static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
    index < input.count ? input[index] : 0
  }

  static func uint32(_ input: [UInt8], at index: Int) -> UInt32 {
    UInt32(byte(input, at: index))
      | UInt32(byte(input, at: index + 1)) << 8
      | UInt32(byte(input, at: index + 2)) << 16
      | UInt32(byte(input, at: index + 3)) << 24
  }

  static func uint64(_ input: [UInt8], at index: Int) -> UInt64 {
    var value: UInt64 = 0
    for offset in 0..<8 {
      value |= UInt64(byte(input, at: index + offset)) << UInt64(offset * 8)
    }
    return value
  }

  /// Map one raw integer into exact boundary evidence and ordinary values,
  /// saturating rather than trapping on the multiplicative cases.
  static func edge64(_ raw: UInt64, minimum: UInt64, maximum: UInt64) -> UInt64 {
    return switch raw & 0x0f {
    case 0: 0
    case 1: 1
    case 2: minimum == 0 ? 0 : minimum - 1
    case 3: minimum
    case 4: minimum == UInt64.max ? UInt64.max : minimum + 1
    case 5: maximum == 0 ? 0 : maximum - 1
    case 6: maximum
    case 7: maximum == UInt64.max ? UInt64.max : maximum + 1
    case 8: UInt64.max
    case 9: maximum > UInt64.max / 2 ? UInt64.max : maximum * 2
    default: raw % (maximum >= UInt64.max - 1 ? UInt64.max : maximum + 2)
    }
  }

  /// Boundary-select a small width whose valid range is 1...20. Truncation
  /// of the saturating cases is deterministic hostile evidence, never a
  /// trapped oracle.
  static func width(_ raw: UInt8) -> UInt8 {
    UInt8(truncatingIfNeeded: edge64(UInt64(raw), minimum: 1, maximum: 20))
  }

  /// Boundary-select a 32-bit capacity or allocation. Zero, one, the
  /// fixture ceiling, just past it and ordinary values are all one-byte
  /// mutations of each other.
  static func count32(_ raw: UInt32, ceiling: UInt32) -> UInt32 {
    UInt32(truncatingIfNeeded: edge64(UInt64(raw), minimum: 0, maximum: UInt64(ceiling)))
  }

  /// Select whether one raw dword enters the decision as well-formed
  /// evidence masked to its valid bits or as hostile unmasked bytes. The
  /// unmasked form is ordinary fuzz behavior: malformed register evidence
  /// must fail closed, never crash or be reinterpreted.
  static func dword(_ raw: UInt32, validBits: UInt32, hostile: Bool) -> UInt32 {
    hostile ? raw : raw & validBits
  }

  static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
    .violation(.invariant(invariant))
  }
}

/// Family-protocol fuzz oracle for shared-virtual-addressing admission. One
/// input is a sequence of 64-byte records; byte zero modulo two selects the
/// operation, SVA feature admission or AER sample classification. A short
/// final record is zero padded. Every record consumes cooperative budget
/// before it is interpreted.
public struct DeviceKitPciSvaErrorFuzzTarget: Sendable {
  private typealias Coding = PciAdmissionFuzzCoding

  private enum Invariant {
    static let svaCapabilityShapeMismatch: UInt64 = 1
    static let svaPlatformShapeMismatch: UInt64 = 2
    static let svaDecisionMismatch: UInt64 = 3
    static let svaEnablementMismatch: UInt64 = 4
    static let aerSampleShapeMismatch: UInt64 = 5
    static let aerActionMismatch: UInt64 = 6
    static let aerEventMismatch: UInt64 = 7
  }

  private enum DecisionCoverage {
    static let svaBase: UInt64 = 0x63_0000
    static let aerBase: UInt64 = 0x64_0000
  }

  private static let recordBytes = 64
  /// The fixture ceiling for page-request capacity and allocation evidence.
  /// Real functions advertise small capacities; the boundary cases still
  /// reach zero, one and overflow-scale values through the selector.
  private static let pageRequestCeiling: UInt32 = 65_536

  public init() {}

  // MARK: SVA feature admission

  /// Independent transcription of the construction validity of each
  /// capability and platform input, decided directly from the bytes.
  private static func expectedPriValid(_ capacity: UInt32) -> Bool {
    capacity != 0
  }

  private static func expectedPasidValid(_ width: UInt8) -> Bool {
    width >= 1 && width <= 20
  }

  private static func expectedPlatformValid(_ width: UInt8) -> Bool {
    width <= 20
  }

  /// Independent transcription of DV-062's admission rule. The defect list
  /// is built as a table of independently evaluated conditions in canonical
  /// defect order rather than by re-running the production decision's own
  /// control flow.
  private static func expectedSvaDecision(
    familyNeedsSva: Bool,
    atsPresent: Bool, priCapacity: UInt32?, pasidWidth: UInt8?,
    platform: PciSvaPlatformSupport,
    requestedOutstandingPageRequests: UInt32
  ) -> PciSvaFeatureDecision {
    guard familyNeedsSva else { return .notRequired }
    var defects: [PciSvaUnavailability] = []
    if !atsPresent { defects.append(.missingAts) }
    if !platform.supportsAts { defects.append(.atsUnsupportedByPlatform) }
    if priCapacity == nil { defects.append(.missingPri) }
    if !platform.supportsPri { defects.append(.priUnsupportedByPlatform) }
    if pasidWidth == nil { defects.append(.missingPasid) }
    if platform.pasidWidthBits == 0 { defects.append(.pasidUnsupportedByPlatform) }
    if platform.acsBlocksTranslation { defects.append(.acsBlocksTranslation) }
    if requestedOutstandingPageRequests == 0 {
      defects.append(.invalidPageRequestAllocation)
    } else if let capacity = priCapacity,
      requestedOutstandingPageRequests > capacity
    {
      defects.append(.invalidPageRequestAllocation)
    }
    guard defects.isEmpty, let width = pasidWidth else {
      return .unavailable(defects)
    }
    let selectedWidth = min(width, platform.pasidWidthBits)
    guard let enablement = PciSvaEnablement(
      pasidWidthBits: selectedWidth,
      outstandingPageRequests: requestedOutstandingPageRequests)
    else { return .unavailable([.invalidPageRequestAllocation]) }
    return .enable(enablement)
  }

  /// Behavioral verification of an enabled decision's exact contents: the
  /// widest common width, the exact requested nonzero allocation within
  /// capacity and the architected step orders of DV-062.
  private static func enablementIsExact(
    _ enablement: PciSvaEnablement,
    deviceWidth: UInt8, platformWidth: UInt8,
    requestedOutstandingPageRequests: UInt32, priCapacity: UInt32
  ) -> Bool {
    guard enablement.pasidWidthBits == min(deviceWidth, platformWidth),
      enablement.outstandingPageRequests == requestedOutstandingPageRequests,
      requestedOutstandingPageRequests != 0,
      requestedOutstandingPageRequests <= priCapacity
    else { return false }
    guard enablement.enableSteps == [
      .programPasidWidth, .enablePasid, .allocatePageRequests,
      .enablePageRequests, .enableAddressTranslation,
    ] else { return false }
    return enablement.disableSteps == [
      .disableAddressTranslation, .disablePageRequests,
      .releasePageRequestAllocation, .disablePasid,
    ]
  }

  private static func executeSvaAdmission(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let flags = Coding.byte(input, at: base + 1)
    let familyNeedsSva = flags & 1 != 0
    let atsPresent = flags & 2 != 0
    let priPresent = flags & 4 != 0
    let pasidPresent = flags & 8 != 0
    let priCapacity = Coding.count32(
      Coding.uint32(input, at: base + 4), ceiling: pageRequestCeiling)
    let pasidWidth = Coding.width(Coding.byte(input, at: base + 8))
    let platformWidth = Coding.width(Coding.byte(input, at: base + 9))
    let requested = Coding.count32(
      Coding.uint32(input, at: base + 12), ceiling: pageRequestCeiling)

    // Construction shape: the capability and capability-reduction types
    // admit exactly the independently transcribed valid evidence.
    let pri = PciPriCapability(outstandingPageRequestCapacity: priCapacity)
    guard (pri != nil) == expectedPriValid(priCapacity) else {
      return Coding.violation(Invariant.svaCapabilityShapeMismatch)
    }
    let pasid = PciPasidCapability(maximumWidthBits: pasidWidth)
    guard (pasid != nil) == expectedPasidValid(pasidWidth) else {
      return Coding.violation(Invariant.svaCapabilityShapeMismatch)
    }
    let platform = PciSvaPlatformSupport(
      supportsAts: flags & 16 != 0, supportsPri: flags & 32 != 0,
      pasidWidthBits: platformWidth, acsBlocksTranslation: flags & 64 != 0)
    guard (platform != nil) == expectedPlatformValid(platformWidth) else {
      return Coding.violation(Invariant.svaPlatformShapeMismatch)
    }
    coverage.insert(
      DecisionCoverage.svaBase | (pri != nil ? 1 : 2) | (pasid != nil ? 4 : 8)
        | (platform != nil ? 0x10 : 0x20))
    guard let platform else { return nil }

    let capabilities = PciSvaCapabilities(
      ats: atsPresent ? PciAtsCapability() : nil,
      pri: priPresent ? pri : nil,
      pasid: pasidPresent ? pasid : nil)
    let actual = pciSvaFeatureDecision(
      familyNeedsSva: familyNeedsSva, capabilities: capabilities,
      platform: platform, requestedOutstandingPageRequests: requested)
    // The oracle transcription reasons about the capability the bytes
    // encode: presence flags decide absence, and a present-but-malformed
    // capability is absent for admission because neither zero-width PASID
    // nor zero-capacity PRI can carry shared-address traffic.
    let effectivePri = priPresent ? pri : nil
    let effectivePasid = pasidPresent ? pasid : nil
    let expected = expectedSvaDecision(
      familyNeedsSva: familyNeedsSva,
      atsPresent: atsPresent,
      priCapacity: effectivePri?.outstandingPageRequestCapacity,
      pasidWidth: effectivePasid?.maximumWidthBits,
      platform: platform, requestedOutstandingPageRequests: requested)
    guard actual == expected else {
      return Coding.violation(Invariant.svaDecisionMismatch)
    }
    switch actual {
    case .notRequired:
      coverage.insert(DecisionCoverage.svaBase | 0x100)
    case .unavailable(let defects):
      coverage.insert(DecisionCoverage.svaBase | 0x200)
      // Canonical ordering is part of the refusal contract: every defect
      // appears at most once and in the enum's declaration order.
      var rank: [PciSvaUnavailability: Int] = [:]
      for (position, defect) in [
        PciSvaUnavailability.missingAts, .atsUnsupportedByPlatform,
        .missingPri, .priUnsupportedByPlatform, .missingPasid,
        .pasidUnsupportedByPlatform, .acsBlocksTranslation,
        .invalidPageRequestAllocation,
      ].enumerated() {
        rank[defect] = position
      }
      var previous = -1
      for defect in defects {
        guard let position = rank[defect], position > previous else {
          return Coding.violation(Invariant.svaDecisionMismatch)
        }
        previous = position
      }
    case .enable(let enablement):
      coverage.insert(DecisionCoverage.svaBase | 0x300)
      guard let deviceWidth = pasid?.maximumWidthBits,
        let capacity = pri?.outstandingPageRequestCapacity,
        enablementIsExact(
          enablement, deviceWidth: deviceWidth,
          platformWidth: platform.pasidWidthBits,
          requestedOutstandingPageRequests: requested, priCapacity: capacity)
      else { return Coding.violation(Invariant.svaEnablementMismatch) }
    }
    return nil
  }

  // MARK: AER sample classification

  /// Independent transcription of the sample's construction validity. The
  /// fixed register evidence must carry only architected bits, the
  /// capabilities dword must carry no reserved bits and no enable bit
  /// without its capability, a TLP log exists only where the architecture
  /// logs one, and a prefix log belongs only to a logged TLP whose captured
  /// presence bit is set.
  private static func expectedSampleValid(
    correctableStatus: UInt32, correctableMask: UInt32,
    uncorrectableStatus: UInt32, uncorrectableMask: UInt32,
    uncorrectableSeverity: UInt32,
    capabilities: PciAdvancedErrorCapabilities?,
    hasTlpLog: Bool, hasPrefixLog: Bool
  ) -> Bool {
    guard correctableStatus & ~PciCorrectableErrors.validBits == 0,
      correctableMask & ~PciCorrectableErrors.validBits == 0,
      uncorrectableStatus & ~PciUncorrectableErrors.validBits == 0,
      uncorrectableMask & ~PciUncorrectableErrors.validBits == 0,
      uncorrectableSeverity & ~PciUncorrectableErrors.validBits == 0
    else { return false }
    if hasTlpLog {
      guard let capabilities,
        PciAdvancedErrorArchitecture.tlpIsLogged(
          uncorrectableStatus: uncorrectableStatus, capabilities: capabilities)
      else { return false }
    }
    if hasPrefixLog {
      guard hasTlpLog, let capabilities, capabilities.tlpPrefixLogPresent
      else { return false }
    }
    return true
  }

  /// Independent transcription of the section 10.1 classification: masking
  /// suppresses reporting, severity decides fatal, fatal wins recovery, and
  /// an empty signalled set produces no actions at all.
  private static func expectedActions(
    sample: PciAdvancedErrorSample
  ) -> [PciAdvancedErrorAction] {
    let correctable = sample.correctableStatus.rawValue & ~sample.correctableMask.rawValue
    let signalled = sample.uncorrectableStatus.rawValue & ~sample.uncorrectableMask.rawValue
    let fatal = signalled & sample.uncorrectableSeverity.rawValue
    let nonfatal = signalled & ~fatal
    guard correctable != 0 || signalled != 0 else { return [] }
    let event = PciAdvancedErrorEvent(
      correctable: PciCorrectableErrors(rawValue: correctable),
      nonfatalUncorrectable: PciUncorrectableErrors(rawValue: nonfatal),
      fatalUncorrectable: PciUncorrectableErrors(rawValue: fatal),
      firstError: sample.firstError,
      tlpLog: sample.tlpLog, tlpPrefixLog: sample.tlpPrefixLog)
    if fatal != 0 { return [.deliverEvent(event), .restartDriver] }
    if nonfatal != 0 { return [.deliverEvent(event), .requestDriverRecovery] }
    return [.deliverEvent(event)]
  }

  private static func executeAerClassification(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    // Byte three's low bits select per-register hostility: a clear bit
    // masks the dword down to well-formed evidence while a set bit passes
    // the hostile bytes through, so reserved-bit rejection is an ordinary
    // nearby mutation of valid evidence.
    let hostility = Coding.byte(input, at: base + 3)
    let correctableStatus = Coding.dword(
      Coding.uint32(input, at: base + 4),
      validBits: PciCorrectableErrors.validBits, hostile: hostility & 1 != 0)
    let correctableMask = Coding.dword(
      Coding.uint32(input, at: base + 8),
      validBits: PciCorrectableErrors.validBits, hostile: hostility & 2 != 0)
    let uncorrectableStatus = Coding.dword(
      Coding.uint32(input, at: base + 12),
      validBits: PciUncorrectableErrors.validBits, hostile: hostility & 4 != 0)
    let uncorrectableMask = Coding.dword(
      Coding.uint32(input, at: base + 16),
      validBits: PciUncorrectableErrors.validBits, hostile: hostility & 8 != 0)
    let uncorrectableSeverity = Coding.dword(
      Coding.uint32(input, at: base + 20),
      validBits: PciUncorrectableErrors.validBits, hostile: hostility & 16 != 0)
    let capabilitiesRaw = Coding.dword(
      Coding.uint32(input, at: base + 24),
      validBits: PciAdvancedErrorCapabilities.validBits, hostile: hostility & 32 != 0)
    let logFlags = Coding.byte(input, at: base + 28)
    let hasTlpLog = logFlags & 1 != 0
    let hasPrefixLog = logFlags & 2 != 0
    let hasCapabilities = logFlags & 4 != 0

    let capabilities = hasCapabilities
      ? PciAdvancedErrorCapabilities(rawValue: capabilitiesRaw) : nil
    // Capabilities construction itself is fail-closed evidence: reserved
    // bits and enable-without-capability contradictions are malformed. The
    // oracle's expectation is decided from the raw dword directly.
    let expectedCapabilitiesValid = capabilitiesRaw
      & ~PciAdvancedErrorCapabilities.validBits == 0
      && (capabilitiesRaw & PciAdvancedErrorCapabilities.ecrcGenerationEnableBit == 0
        || capabilitiesRaw & PciAdvancedErrorCapabilities.ecrcGenerationCapableBit != 0)
      && (capabilitiesRaw & PciAdvancedErrorCapabilities.ecrcCheckEnableBit == 0
        || capabilitiesRaw & PciAdvancedErrorCapabilities.ecrcCheckCapableBit != 0)
      && (capabilitiesRaw & PciAdvancedErrorCapabilities.multipleHeaderRecordingEnableBit == 0
        || capabilitiesRaw & PciAdvancedErrorCapabilities.multipleHeaderRecordingCapableBit != 0)
    if hasCapabilities {
      guard (capabilities != nil) == expectedCapabilitiesValid else {
        return Coding.violation(Invariant.aerSampleShapeMismatch)
      }
    }

    let tlpLog = hasTlpLog
      ? PciAdvancedErrorTlpLog(
        word0: Coding.uint32(input, at: base + 32),
        word1: Coding.uint32(input, at: base + 36),
        word2: Coding.uint32(input, at: base + 40),
        word3: Coding.uint32(input, at: base + 44))
      : nil
    let prefixLog = hasPrefixLog
      ? PciAdvancedErrorTlpPrefixLog(
        word0: Coding.uint32(input, at: base + 48),
        word1: Coding.uint32(input, at: base + 52),
        word2: Coding.uint32(input, at: base + 56),
        word3: Coding.uint32(input, at: base + 60))
      : nil

    let sample = PciAdvancedErrorSample(
      correctableStatus: correctableStatus, correctableMask: correctableMask,
      uncorrectableStatus: uncorrectableStatus, uncorrectableMask: uncorrectableMask,
      uncorrectableSeverity: uncorrectableSeverity,
      capabilities: capabilities, tlpLog: tlpLog, tlpPrefixLog: prefixLog)
    let expectedValid = expectedSampleValid(
      correctableStatus: correctableStatus, correctableMask: correctableMask,
      uncorrectableStatus: uncorrectableStatus, uncorrectableMask: uncorrectableMask,
      uncorrectableSeverity: uncorrectableSeverity,
      capabilities: capabilities, hasTlpLog: hasTlpLog, hasPrefixLog: hasPrefixLog)
    guard (sample != nil) == expectedValid else {
      return Coding.violation(Invariant.aerSampleShapeMismatch)
    }
    coverage.insert(DecisionCoverage.aerBase | (expectedValid ? 1 : 2))
    guard let sample else { return nil }

    // First-error evidence is architectural only while the pointer names a
    // bit still set in the captured status; verify the derived property
    // against that rule rather than trusting the event to carry it.
    if let capabilities {
      let pointerBit = UInt32(1) << capabilities.firstErrorPointer
      let expectedFirst = uncorrectableStatus & pointerBit != 0
        ? PciUncorrectableErrors(rawValue: pointerBit) : nil
      guard sample.firstError == expectedFirst else {
        return Coding.violation(Invariant.aerEventMismatch)
      }
    } else if sample.firstError != nil {
      return Coding.violation(Invariant.aerEventMismatch)
    }

    let actual = pciAdvancedErrorActions(sample: sample)
    let expected = expectedActions(sample: sample)
    guard actual == expected else {
      return Coding.violation(Invariant.aerActionMismatch)
    }
    guard let event = actual.first, case .deliverEvent(let delivered) = event else {
      // An empty action list is exact behavior for a fully masked or empty
      // signalled set; the equality check above has already pinned which.
      coverage.insert(DecisionCoverage.aerBase | 0x10)
      return nil
    }
    guard delivered.correctable.rawValue
      == sample.correctableStatus.rawValue & ~sample.correctableMask.rawValue,
      delivered.tlpLog == sample.tlpLog,
      delivered.tlpPrefixLog == sample.tlpPrefixLog,
      delivered.firstError == sample.firstError
    else { return Coding.violation(Invariant.aerEventMismatch) }
    switch actual.last {
    case .restartDriver:
      coverage.insert(DecisionCoverage.aerBase | 0x40)
    case .requestDriverRecovery:
      coverage.insert(DecisionCoverage.aerBase | 0x30)
    default:
      coverage.insert(DecisionCoverage.aerBase | 0x20)
    }
    return nil
  }

  /// Execute one input. Every record consumes budget before work, so
  /// truncated execution is incomplete rather than a pass over only part
  /// of the hostile input.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let failure: DeviceKitFuzzOutcome?
      switch Coding.byte(input, at: base) % 2 {
      case 0:
        failure = Self.executeSvaAdmission(input: input, base: base, coverage: &coverage)
      default:
        failure = Self.executeAerClassification(input: input, base: base, coverage: &coverage)
      }
      if let failure { return failure }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one PCI SVA/error campaign closure. State
/// is constructed inside the call so reproduction never depends on campaign
/// iteration history.
public func executeDeviceKitPciSvaErrorFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitPciSvaErrorFuzzTarget().execute(input: input, budget: &budget)
}
