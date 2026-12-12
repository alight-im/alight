/// Optional CPU feature groups selectable for one rv64 guest.
///
/// RVA23's mandatory closure, the H extension, Sstc, Svpbmt, Svinval,
/// Svnapot, Sv48, Zicfiss/Zicfilp and AIA are host admission requirements,
/// not optional guest bits. This word names only capabilities whose exposure
/// is optional or implementation-dependent. Each group is the complete
/// architectural contract Tarwin exposes for that capability, never a
/// partial marketing bit.
public struct RV64GuestFeatures: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// Sv57 virtual-address translation in addition to mandatory Sv48.
  public static let sv57 = Self(rawValue: 1 << 0)
  /// Smmtt memory-tracking table support. Confidential use additionally
  /// needs independent confidential-guest and attestation evidence; this bit
  /// is only CPU translation capability.
  public static let smmtt = Self(rawValue: 1 << 1)
  /// Zkr architectural entropy exposed to the guest.
  public static let hardwareEntropy = Self(rawValue: 1 << 2)
  /// The complete rv64.zvk vector-crypto closure over the mandatory vector
  /// extension. Vector register state itself belongs to mandatory RVV and is
  /// present whether or not this optional crypto group is offered.
  public static let vectorCrypto = Self(rawValue: 1 << 3)
  /// Svvptc coherent page-table update visibility.
  public static let svvptc = Self(rawValue: 1 << 4)

  public static let all = Self(rawValue: 0x1f)

  /// Decode a create word. There are no dependency relations among the rv64
  /// groups beyond the mandatory host profile: vector crypto is defined as a
  /// closure over RVV precisely so this bit cannot mean a partial encoding.
  @_semantics("tarwin.context.any")
  public init?(word: UInt64) {
    let value = Self(rawValue: word)
    guard Self.all.contains(value) else { return nil }
    self = value
  }
}

/// The exact machine-creation admission answer for one rv64 feature word.
public enum RV64GuestFeatureAdmission: Equatable, Sendable {
  /// The word is coherent and every requested group exists on the host.
  case admitted(RV64GuestFeatures)
  /// The word names a nonexistent group.
  case invalid
  /// The word is coherent but asks for a group the host does not have.
  case featureUnavailable
}

extension RV64GuestFeatures {
  /// Validate and intersect a guest create word with machine-wide evidence.
  @_semantics("tarwin.context.any")
  public static func admit(word: UInt64, host: RV64GuestFeatures) -> RV64GuestFeatureAdmission {
    guard let features = RV64GuestFeatures(word: word) else { return .invalid }
    return host.contains(features) ? .admitted(features) : .featureUnavailable
  }

  /// System-state validation capabilities for a virtual machine whose create
  /// word admitted exactly this feature contract. Sv57 exposure is feature
  /// policy and therefore comes from this value; address width, ASID width
  /// and the hypervisor's counter-overflow delegation remain independent
  /// machine facts. Bits outside the implemented create-word closure are
  /// malformed evidence and produce nil rather than a projection that would
  /// silently discard them.
  @_semantics("tarwin.context.any")
  public func systemCapabilities(
    guestPhysicalBits: UInt8, asidBits: UInt8,
    counterOverflowDelegated: Bool
  ) -> Rv64GuestSystemCapabilities? {
    guard RV64GuestFeatures(word: rawValue) != nil else { return nil }
    return Rv64GuestSystemCapabilities(
      guestPhysicalBits: guestPhysicalBits, asidBits: asidBits,
      sv57: contains(.sv57), counterOverflowDelegated: counterOverflowDelegated)
  }
}

/// Machine-wide rv64 evidence needed before a coherent CPU feature word can
/// become a guest. rv64.base includes RVV, so even the empty optional feature
/// word requires one uniform decoded vector-unit shape: register set seven's
/// size and validation both depend on it and migration may not invent one.
public struct RV64GuestFeatureMachineEvidence: Equatable, Sendable {
  /// Host intersection in the same group encoding as the create word.
  public let hostFeatures: RV64GuestFeatures
  /// Uniform machine vector-unit shape, or nil when evidence is absent or
  /// heterogeneous.
  public let vectorUnit: Rv64GuestVectorCapabilities?

  @_semantics("tarwin.context.any")
  public init(hostFeatures: RV64GuestFeatures, vectorUnit: Rv64GuestVectorCapabilities?) {
    self.hostFeatures = hostFeatures
    self.vectorUnit = vectorUnit
  }

  /// Validate a create word against the host intersection and mandatory
  /// vector-unit shape evidence. Malformed input remains invalid even when
  /// machine evidence is missing.
  @_semantics("tarwin.context.any")
  public func admit(word: UInt64) -> RV64GuestFeatureAdmission {
    let admission = RV64GuestFeatures.admit(word: word, host: hostFeatures)
    guard case .admitted(let features) = admission else { return admission }
    guard vectorUnit != nil else { return .featureUnavailable }
    return .admitted(features)
  }
}

/// One hart's rv64 guest-feature discovery evidence. The optional feature
/// word must be a coherent closed encoding. Vector-unit evidence may be
/// absent; when present its exact width/element shape is architectural state
/// evidence rather than an independent optional operation.
public struct RV64GuestProcessorFeatureEvidence: Equatable, Sendable {
  public let features: RV64GuestFeatures
  public let vectorUnit: Rv64GuestVectorCapabilities?

  @_semantics("tarwin.context.any")
  public init?(word: UInt64, vectorUnit: Rv64GuestVectorCapabilities?) {
    guard let features = RV64GuestFeatures(word: word) else { return nil }
    self.features = features
    self.vectorUnit = vectorUnit
  }
}

extension RV64GuestFeatureMachineEvidence {
  /// Compose the machine-wide rv64 feature evidence of every hart a vCPU may
  /// run on. Feature groups intersect by conjunction. The vector unit
  /// survives only as one identical non-nil configuration on every hart: its
  /// width is the width of migrating architectural state, so heterogeneous
  /// evidence has no weaker safe machine-wide answer. Empty evidence has no
  /// machine answer.
  @_semantics("tarwin.context.any")
  public static func compose(
    processors: UnsafeBufferPointer<RV64GuestProcessorFeatureEvidence>
  ) -> RV64GuestFeatureMachineEvidence? {
    guard processors.count != 0 else { return nil }
    var featureBits = unsafe processors[0].features.rawValue
    let firstVectorUnit = unsafe processors[0].vectorUnit
    var vectorUnitUniform = true
    var index = 1
    while index < processors.count {
      let processor = unsafe processors[index]
      featureBits &= processor.features.rawValue
      vectorUnitUniform = vectorUnitUniform && processor.vectorUnit == firstVectorUnit
      index += 1
    }
    return RV64GuestFeatureMachineEvidence(
      hostFeatures: RV64GuestFeatures(rawValue: featureBits),
      vectorUnit: vectorUnitUniform ? firstVectorUnit : nil)
  }
}

extension RV64GuestFeatures {
  /// The guest-offerable feature groups of one hart's decoded optional
  /// feature evidence. Each group is present only when the hart evidence
  /// carries its complete architectural contract: Sv57 translation, the
  /// memory-tracking table, architectural entropy, the full vector-crypto
  /// closure and coherent page-table update visibility. Evidence outside
  /// this closure — hardware access/dirty update, resource-control
  /// identifiers and extended software page-table bits — is machine-control
  /// or kernel-implementation evidence, never a guest feature group.
  @_semantics("tarwin.context.any")
  public static func host(
    _ features: RvOptionalProcessorFeatures
  ) -> RV64GuestFeatures {
    var word = RV64GuestFeatures(rawValue: 0)
    if features.contains(.sv57) { word.insert(.sv57) }
    if features.contains(.smmtt) { word.insert(.smmtt) }
    if features.contains(.hardwareEntropy) { word.insert(.hardwareEntropy) }
    if features.contains(.vectorCrypto) { word.insert(.vectorCrypto) }
    if features.contains(.svvptc) { word.insert(.svvptc) }
    return word
  }

  /// The discovery evidence of one hart from its decoded optional features
  /// and its vector-unit shape. There are no dependency relations among the
  /// rv64 groups, so the derivation is exact whenever the input evidence is.
  /// Vector-unit evidence remains a separate input because it is machine
  /// state evidence, not an instruction-discovery bit.
  @_semantics("tarwin.context.any")
  public static func processorEvidence(
    host features: RvOptionalProcessorFeatures,
    vectorUnit: Rv64GuestVectorCapabilities?
  ) -> RV64GuestProcessorFeatureEvidence? {
    RV64GuestProcessorFeatureEvidence(
      word: host(features).rawValue, vectorUnit: vectorUnit)
  }
}
