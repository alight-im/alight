// PCIe Advanced Error Reporting capability discovery (DeviceKit.md section
// 10.1). Enumeration owns the capability-list scan and this decode; the PCI
// family must not rediscover a mutable chain when an error interrupt arrives.
// The error-policy bit sets themselves are consumed by DeviceKit, while the
// architectural valid-bit masks live here so enumeration and sampling reject
// exactly the same malformed device evidence.

/// The Architected correctable and uncorrectable AER bits admitted by the
/// current Driver API contract. Reserved or undefined bits are never ignored:
/// they make the register malformed rather than becoming a guessed error.
public enum PciAdvancedErrorArchitecture {
  public static let correctableValidBits: UInt32 = 0x0000_f1c1
  public static let uncorrectableValidBits: UInt32 = 0xffff_f030

  /// Uncorrectable errors whose first-error record carries a TLP header log
  /// whenever one is available. Completion Timeout is deliberately absent:
  /// the architecture logs it only when the Advanced Error Capabilities and
  /// Control dword says the function has completion-timeout logging.
  public static let tlpLoggedUncorrectableBits: UInt32 =
    (1 << 12) | (1 << 26) | (1 << 19) | (1 << 20) | (1 << 15) | (1 << 16)
      | (1 << 21) | (1 << 23) | (1 << 24) | (1 << 27) | (1 << 31) | (1 << 25)
      | (1 << 18) | (1 << 28) | (1 << 29) | (1 << 30)

  public static func correctableBitsAreValid(_ rawValue: UInt32) -> Bool {
    rawValue & ~correctableValidBits == 0
  }

  public static func uncorrectableBitsAreValid(_ rawValue: UInt32) -> Bool {
    rawValue & ~uncorrectableValidBits == 0
  }

  /// Whether the captured raw uncorrectable status means the Header Log
  /// registers hold first-error TLP evidence. Raw status is used rather than
  /// the unmasked driver-visible subset because masking controls reporting,
  /// not hardware logging ownership.
  public static func tlpIsLogged(
    uncorrectableStatus: UInt32, capabilities: PciAdvancedErrorCapabilities
  ) -> Bool {
    if uncorrectableStatus & tlpLoggedUncorrectableBits != 0 { return true }
    return uncorrectableStatus & PciUncorrectableErrors.completionTimeout.rawValue != 0
      && capabilities.completionTimeoutLogCapable
  }
}

public enum PciAdvancedErrorDiscoveryRejection: Error, Equatable, Sendable {
  /// A dword the fixed register layout requires did not complete.
  case malformedConfigurationRead
  /// The extended-capability chain itself cannot be trusted.
  case malformedExtendedCapabilityList
  /// The chain revisits a capability or exceeds the architected bound.
  case capabilityListCycle
  /// One function presented AER twice. Which instance hardware error
  /// delivery obeys would be ambiguous, so the evidence is unusable.
  case duplicateCapabilities
  /// The capability header/version, register shape or reserved bits are not
  /// the exact version-one endpoint evidence this implementation mediates.
  case malformedAdvancedErrorCapability
}

/// The location of one validated PCIe Advanced Error Reporting capability.
/// `offset` names the extended-capability header. The version-one register
/// map is validated to fit through the fourth TLP Prefix Log dword at
/// offset + 0x47 before this value exists.
public struct PciAdvancedErrorCapabilityFacts: Equatable, Sendable {
  public let offset: UInt32
  /// Whether trusted enumeration classified this function as a Root Port or
  /// Root Complex Event Collector whose AER block carries root-error
  /// command/status/source registers. Endpoint facts never gain the flag
  /// merely because the same offsets happen to exist in configuration space.
  public let rootErrorRegisters: Bool

  public init?(offset: UInt32, rootErrorRegisters: Bool = false) {
    let lastStart: UInt32 = 0xfb8
    guard offset >= 0x100, offset <= lastStart, offset & 3 == 0 else { return nil }
    self.offset = offset
    self.rootErrorRegisters = rootErrorRegisters
  }

  public var uncorrectableStatusOffset: UInt32 { offset + 4 }
  public var uncorrectableMaskOffset: UInt32 { offset + 8 }
  public var uncorrectableSeverityOffset: UInt32 { offset + 12 }
  public var correctableStatusOffset: UInt32 { offset + 16 }
  public var correctableMaskOffset: UInt32 { offset + 20 }
  public var advancedCapabilitiesOffset: UInt32 { offset + 24 }
  public var headerLogOffset: UInt32 { offset + 28 }
  /// The first TLP Prefix Log dword. The four registers occupy offset +
  /// 0x38 through offset + 0x47, after Error Source Identification in the
  /// fixed version-one register map; they are read only when the captured
  /// capabilities dword's dynamic presence bit validates them, so the bytes
  /// are never trusted for a function whose logged TLP carried no prefix.
  public var tlpPrefixLogOffset: UInt32 { offset + 56 }
}

/// The validated AER discovery result of one function. A valid chain with no
/// AER capability is exact empty evidence rather than indistinguishable
/// absence: conventional functions and malformed chains have no value here.
public struct PciAdvancedErrorConfigurationFacts: Equatable, Sendable {
  public let capability: PciAdvancedErrorCapabilityFacts?

  public init(capability: PciAdvancedErrorCapabilityFacts?) {
    self.capability = capability
  }

  /// Decode AER entries in an already validated extended-capability list.
  /// `read` is a synchronous mediated little-endian dword read; nil means no
  /// completion. Every status, mask, severity and capabilities/control
  /// register needed by error service is read once during the same enumeration serialization, and
  /// all reserved bits must be zero. The dynamic values are deliberately not
  /// retained: error service rereads them under the PCI family's serialized
  /// configuration access when an event arrives.
  public static func decode(
    capabilities: PciConfigSecurityCapabilityList,
    read: (UInt32) -> UInt32?
  ) -> Result<PciAdvancedErrorConfigurationFacts, PciAdvancedErrorDiscoveryRejection> {
    var discovered: PciAdvancedErrorCapabilityFacts?
    for index in 0..<capabilities.count {
      let capability = capabilities[index]
      guard capability.kind == .advancedError else { continue }
      guard discovered == nil else { return .failure(.duplicateCapabilities) }
      guard let header = read(capability.offset) else {
        return .failure(.malformedConfigurationRead)
      }
      // Version one is the only register contract this implementation can
      // mediate exactly. A later version is not approximated by older rules.
      guard header & 0xffff == 0x0001, (header >> 16) & 0xf == 1,
        let facts = PciAdvancedErrorCapabilityFacts(
          offset: capability.offset,
          rootErrorRegisters: capability.protectsRootErrorRegisters)
      else { return .failure(.malformedAdvancedErrorCapability) }

      guard let uncorrectableStatus = read(facts.uncorrectableStatusOffset),
        let uncorrectableMask = read(facts.uncorrectableMaskOffset),
        let uncorrectableSeverity = read(facts.uncorrectableSeverityOffset),
        let correctableStatus = read(facts.correctableStatusOffset),
        let correctableMask = read(facts.correctableMaskOffset),
        let capabilities = read(facts.advancedCapabilitiesOffset)
      else { return .failure(.malformedConfigurationRead) }
      guard PciAdvancedErrorArchitecture.uncorrectableBitsAreValid(uncorrectableStatus),
        PciAdvancedErrorArchitecture.uncorrectableBitsAreValid(uncorrectableMask),
        PciAdvancedErrorArchitecture.uncorrectableBitsAreValid(uncorrectableSeverity),
        PciAdvancedErrorArchitecture.correctableBitsAreValid(correctableStatus),
        PciAdvancedErrorArchitecture.correctableBitsAreValid(correctableMask),
        PciAdvancedErrorCapabilities(rawValue: capabilities) != nil
      else { return .failure(.malformedAdvancedErrorCapability) }
      discovered = facts
    }
    return .success(PciAdvancedErrorConfigurationFacts(capability: discovered))
  }

  /// Walk the extended-capability list and decode AER. Machine enumeration
  /// normally uses `decode` after the single security-capability scan; this
  /// standalone form is for callers that do not already carry that scan.
  public static func discover(
    read: (UInt32) -> UInt32?, rootErrorRegisters: Bool = false
  ) -> Result<PciAdvancedErrorConfigurationFacts, PciAdvancedErrorDiscoveryRejection> {
    let scan = PciConfigWriteFilter.scanSecurityCapabilities(
      read: { offset, width in
        width == 4 ? read(offset) : nil
      }, rootErrorRegisters: rootErrorRegisters)
    switch scan {
    case .success(let capabilities):
      return decode(capabilities: capabilities, read: read)
    case .failure(.malformedConfigurationRead):
      return .failure(.malformedConfigurationRead)
    case .failure(.malformedExtendedCapabilityList):
      return .failure(.malformedExtendedCapabilityList)
    case .failure(.capabilityListCycle):
      return .failure(.capabilityListCycle)
    case .failure(.duplicateCapabilities):
      return .failure(.duplicateCapabilities)
    }
  }
}
