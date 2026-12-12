/// Optional CPU feature groups selectable for one aarch64 guest.
///
/// A group is the complete architectural contract Tarwin exposes for that
/// feature, including lazy register state where one exists. It is never a
/// partial discovery bit: a guest created without SVE2 or SME2 cannot enable
/// or observe the corresponding vector/matrix state, and a guest without MTE
/// cannot use tag-checking controls even when the host implements them.
/// GICv4.1 direct injection, nested virtualization and confidential-
/// computing hardware are independent machine-control admission inputs and
/// deliberately do not appear in this closure.
public struct ArmGuestFeatures: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// FEAT_MTE2: architectural memory tagging and synchronous/asynchronous
  /// tag checking.
  public static let mte2 = Self(rawValue: 1 << 0)
  /// FEAT_MTE3's asymmetric checking modes. This revision extension is never
  /// representable without `mte2`.
  public static let mte3 = Self(rawValue: 1 << 1)
  /// FEAT_GCS guarded control stacks, including their lazy user control
  /// state.
  public static let guardedControlStack = Self(rawValue: 1 << 2)
  /// FEAT_FPAC faulting pointer-authentication-check behavior.
  public static let fpac = Self(rawValue: 1 << 3)
  /// FEAT_EPAN enhanced Privileged Access Never behavior.
  public static let epan = Self(rawValue: 1 << 4)
  /// FEAT_LPA2 in the complete stage-one/stage-two pair. The architecture
  /// discovery word uses bits 6 and 7 for the pair because guest stage-one
  /// output is itself input to stage two; exposing half would be untrue
  /// machine evidence.
  public static let lpa2 = Self(rawValue: (1 << 6) | (1 << 7))
  /// FEAT_SVE2 and its complete scalable-vector register state.
  public static let sve2 = Self(rawValue: 1 << 10)
  /// FEAT_SME2 in Tarwin's exposed profile: streaming vector state, ZA and
  /// ZT0. SME execution is built on the scalable-vector state, so the group
  /// is incomplete without `sve2`.
  public static let sme2 = Self(rawValue: 1 << 11)

  /// Every implemented optional guest CPU group. Discovery bits 5, 8 and 9
  /// are machine-control evidence outside this feature closure.
  public static let all = Self(rawValue: 0xcdf)

  /// Decode a create word, or nil when it names no implemented group or a
  /// group without the architectural state it depends on.
  @_semantics("tarwin.context.any")
  public init?(word: UInt64) {
    let value = Self(rawValue: word)
    let lpa2Bits = value.rawValue & Self.lpa2.rawValue
    guard Self.all.contains(value),
      !value.contains(.mte3) || value.contains(.mte2),
      !value.contains(.sme2) || value.contains(.sve2),
      lpa2Bits == 0 || lpa2Bits == Self.lpa2.rawValue
    else { return nil }
    self = value
  }
}

/// The exact machine-creation admission answer for one aarch64 feature word.
public enum ArmGuestFeatureAdmission: Equatable, Sendable {
  /// The word is coherent and every requested group exists on the host.
  case admitted(ArmGuestFeatures)
  /// The word names a nonexistent group or misses a dependency.
  case invalid
  /// The word is coherent but asks for a group the host does not have.
  case featureUnavailable
}

extension ArmGuestFeatures {
  /// Validate and intersect a guest create word with machine-wide evidence.
  /// Malformed dependency closure is distinct from well-formed but absent
  /// hardware evidence.
  @_semantics("tarwin.context.any")
  public static func admit(word: UInt64, host: ArmGuestFeatures) -> ArmGuestFeatureAdmission {
    guard let features = ArmGuestFeatures(word: word) else { return .invalid }
    return host.contains(features) ? .admitted(features) : .featureUnavailable
  }

  /// Projection of this admitted guest contract into the optional-feature
  /// vocabulary used by EL1 system-state validation. Nil means the value was
  /// constructed outside the coherent create-word closure, for example MTE3
  /// without MTE2; malformed evidence is never partially projected. Machine-
  /// control features such as direct injection, nested virtualization and
  /// confidential computing are deliberately absent because they are not
  /// guest CPU feature groups.
  @_semantics("tarwin.context.any")
  public var systemStateFeatures: ArmOptionalProcessorFeatures? {
    guard ArmGuestFeatures(word: rawValue) != nil else { return nil }
    var features = ArmOptionalProcessorFeatures(rawValue: 0)
    if contains(.mte2) { features.insert(.mte2) }
    if contains(.mte3) { features.insert(.mte3) }
    if contains(.guardedControlStack) { features.insert(.gcs) }
    if contains(.fpac) { features.insert(.fpac) }
    if contains(.epan) { features.insert(.epan) }
    if contains(.lpa2) {
      features.insert(.lpa2Stage1)
      features.insert(.lpa2Stage2)
    }
    if contains(.sve2) { features.insert(.sve2) }
    if contains(.sme2) { features.insert(.sme2) }
    return features
  }

  /// System-state validation capabilities for a virtual machine whose create
  /// word admitted exactly this feature contract. Widths are separate virtual
  /// machine facts; no machine width or machine-wide host bit is invented
  /// here. The result is nil when either those facts or this feature closure
  /// is malformed.
  @_semantics("tarwin.context.any")
  public func systemCapabilities(
    guestPhysicalBits: UInt8, asidBits: UInt8
  ) -> ArmGuestSystemCapabilities? {
    guard let features = systemStateFeatures else { return nil }
    return ArmGuestSystemCapabilities(
      guestPhysicalBits: guestPhysicalBits, asidBits: asidBits, features: features)
  }
}

/// Machine-wide aarch64 evidence needed before a coherent CPU feature word
/// can become a guest. Vector feature bits are never partial instruction
/// evidence: SVE2 and SME2 include their lazy register state, so a surviving
/// feature bit without coherent machine-wide length evidence cannot be
/// admitted. Length evidence that is malformed but belongs to an unrequested
/// feature does not poison the rest of the word.
public struct ArmGuestFeatureMachineEvidence: Equatable, Sendable {
  /// Host intersection in the same group encoding as the create word.
  public let hostFeatures: ArmGuestFeatures
  /// Maximum uniform implemented non-streaming SVE length, or zero without
  /// coherent machine-wide evidence.
  public let sveVectorLengthBits: UInt16
  /// Maximum uniform implemented SME streaming length, or zero without
  /// coherent machine-wide evidence.
  public let smeStreamingVectorLengthBits: UInt16

  @_semantics("tarwin.context.any")
  public init(
    hostFeatures: ArmGuestFeatures, sveVectorLengthBits: UInt16,
    smeStreamingVectorLengthBits: UInt16
  ) {
    self.hostFeatures = hostFeatures
    self.sveVectorLengthBits = sveVectorLengthBits
    self.smeStreamingVectorLengthBits = smeStreamingVectorLengthBits
  }

  /// Validate a create word against the host intersection and the exact
  /// lazy-state evidence its requested groups imply.
  @_semantics("tarwin.context.any")
  public func admit(word: UInt64) -> ArmGuestFeatureAdmission {
    let admission = ArmGuestFeatures.admit(word: word, host: hostFeatures)
    guard case .admitted(let features) = admission else { return admission }
    if features.contains(.sve2),
      ArmScalableVectorLength.encoding(forBits: sveVectorLengthBits) == nil
    {
      return .featureUnavailable
    }
    if features.contains(.sme2),
      ArmScalableVectorLength.encoding(forBits: smeStreamingVectorLengthBits) == nil
    {
      return .featureUnavailable
    }
    return .admitted(features)
  }
}

/// One processor's aarch64 guest-feature discovery evidence. `word` must
/// already be a coherent closed group encoding; machine composition then
/// uses conjunction, which preserves every dependency closure exactly.
public struct ArmGuestProcessorFeatureEvidence: Equatable, Sendable {
  public let features: ArmGuestFeatures
  public let sveVectorLengthBits: UInt16
  public let smeStreamingVectorLengthBits: UInt16

  @_semantics("tarwin.context.any")
  public init?(
    word: UInt64, sveVectorLengthBits: UInt16, smeStreamingVectorLengthBits: UInt16
  ) {
    guard let features = ArmGuestFeatures(word: word) else { return nil }
    self.features = features
    self.sveVectorLengthBits = sveVectorLengthBits
    self.smeStreamingVectorLengthBits = smeStreamingVectorLengthBits
  }
}

extension ArmGuestFeatureMachineEvidence {
  /// Compose the machine-wide aarch64 feature evidence of every processor a
  /// vCPU may run on. Feature groups intersect by conjunction. Vector lengths
  /// are minima of exact architectural maximum lengths; malformed per-
  /// processor length evidence contributes zero because no machine-wide
  /// maximum can be proven from it. Empty evidence has no machine answer.
  @_semantics("tarwin.context.any")
  public static func compose(
    processors: UnsafeBufferPointer<ArmGuestProcessorFeatureEvidence>
  ) -> ArmGuestFeatureMachineEvidence? {
    guard processors.count != 0 else { return nil }
    var featureBits = unsafe processors[0].features.rawValue
    var sveLength = ArmScalableVectorLength.encoding(
      forBits: unsafe processors[0].sveVectorLengthBits) != nil
      ? unsafe processors[0].sveVectorLengthBits : 0
    var smeLength = ArmScalableVectorLength.encoding(
      forBits: unsafe processors[0].smeStreamingVectorLengthBits) != nil
      ? unsafe processors[0].smeStreamingVectorLengthBits : 0
    var index = 1
    while index < processors.count {
      let processor = unsafe processors[index]
      featureBits &= processor.features.rawValue
      let processorSVE = ArmScalableVectorLength.encoding(
        forBits: processor.sveVectorLengthBits) != nil ? processor.sveVectorLengthBits : 0
      let processorSME = ArmScalableVectorLength.encoding(
        forBits: processor.smeStreamingVectorLengthBits) != nil
        ? processor.smeStreamingVectorLengthBits : 0
      sveLength = processorSVE < sveLength ? processorSVE : sveLength
      smeLength = processorSME < smeLength ? processorSME : smeLength
      index += 1
    }
    return ArmGuestFeatureMachineEvidence(
      hostFeatures: ArmGuestFeatures(rawValue: featureBits),
      sveVectorLengthBits: sveLength, smeStreamingVectorLengthBits: smeLength)
  }
}

extension ArmGuestFeatures {
  /// The guest-offerable feature groups of one processor's decoded optional
  /// feature evidence. This is the exact correspondence between the
  /// discovery word the feature registers produce and the machine-creation
  /// word: each group is present only when the processor evidence carries
  /// its complete architectural contract, and dependent groups are dropped
  /// rather than repaired when their dependency is absent, so the answer is
  /// always a coherent closed encoding. Evidence outside this closure —
  /// GICv4.1 direct injection, nested virtualization, confidential-computing
  /// support, translation-control and permission-overlay machinery — is
  /// machine-control admission, never a guest feature group.
  @_semantics("tarwin.context.any")
  public static func host(
    _ features: ArmOptionalProcessorFeatures
  ) -> ArmGuestFeatures {
    var word = ArmGuestFeatures(rawValue: 0)
    if features.contains(.mte2) { word.insert(.mte2) }
    if features.contains(.mte2), features.contains(.mte3) { word.insert(.mte3) }
    if features.contains(.gcs) { word.insert(.guardedControlStack) }
    if features.contains(.fpac) { word.insert(.fpac) }
    if features.contains(.epan) { word.insert(.epan) }
    // FEAT_LPA2 is the guest contract exactly as the stage-one/stage-two
    // pair: half a pair is untrue machine evidence and admits nothing.
    if features.lpa2 { word.insert(.lpa2) }
    if features.contains(.sve2) { word.insert(.sve2) }
    if features.contains(.sve2), features.contains(.sme2) { word.insert(.sme2) }
    return word
  }

  /// The discovery evidence of one processor from its decoded feature
  /// registers and its implemented vector lengths. The feature groups come
  /// from `host(_:)`; the lengths are exact per-processor facts whose
  /// machine-wide composition is the minimum of `compose`. Lengths that do
  /// not encode as one architectural maximum are retained exactly here and
  /// contribute zero there, so malformed local evidence cannot masquerade
  /// as a small but implementable machine-wide length.
  @_semantics("tarwin.context.any")
  public static func processorEvidence(
    host features: ArmOptionalProcessorFeatures,
    sveVectorLengthBits: UInt16, smeStreamingVectorLengthBits: UInt16
  ) -> ArmGuestProcessorFeatureEvidence? {
    ArmGuestProcessorFeatureEvidence(
      word: host(features).rawValue,
      sveVectorLengthBits: sveVectorLengthBits,
      smeStreamingVectorLengthBits: smeStreamingVectorLengthBits)
  }
}
