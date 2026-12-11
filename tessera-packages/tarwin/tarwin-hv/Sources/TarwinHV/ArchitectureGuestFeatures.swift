// §23.3 "CPU feature set" on aarch64 and rv64. These are stable train-ABI
// group encodings of the optional user-visible processor capabilities a
// virtual machine may be given. Machine control features that §23.3 already
// names independently — GICv4.1 direct injection, nested virtualization and
// confidential-computing hardware — are deliberately not optional bits here.
//
// The host intersection is supplied in the same encoding. Admission has two
// distinct outcomes: an unknown group or an incomplete dependency closure is
// invalid input, while a well-formed group absent from the machine-wide host
// intersection is unsupported feature evidence.

/// Optional aarch64 CPU features selectable for one guest.
///
/// A group means the complete architectural contract Tarwin exposes for that
/// feature, including its lazy register state where one exists. It is never a
/// partial marketing bit: a guest created without SVE2 or SME2 cannot enable
/// or observe the corresponding vector/matrix state, and a guest without MTE
/// cannot use tag-checking controls even if the host machine has them.
public struct ArmGuestFeatures: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// FEAT_MTE2: architectural memory tagging and synchronous/asynchronous
  /// tag checking.
  public static let mte2 = Self(rawValue: 1 << 0)
  /// FEAT_MTE3's asymmetric checking modes. This is a revision extension of
  /// memory tagging, never representable without `mte2`.
  public static let mte3 = Self(rawValue: 1 << 1)
  /// FEAT_GCS guarded control stacks, including their lazy user control
  /// state.
  public static let guardedControlStack = Self(rawValue: 1 << 2)
  /// FEAT_FPAC faulting pointer-authentication-check behavior.
  public static let fpac = Self(rawValue: 1 << 3)
  /// FEAT_EPAN enhanced Privileged Access Never behavior.
  public static let epan = Self(rawValue: 1 << 4)
  /// FEAT_LPA2 in the complete stage-one/stage-two pair. The group occupies
  /// the architecture discovery word's stage-one bit 6 and stage-two bit 7;
  /// a hypervisor cannot truthfully expose only half of the pair because
  /// guest stage-one output is itself input to stage two.
  public static let lpa2 = Self(rawValue: (1 << 6) | (1 << 7))
  /// FEAT_SVE2 and its complete scalable-vector register state.
  public static let sve2 = Self(rawValue: 1 << 10)
  /// FEAT_SME2 in Tarwin's exposed profile: streaming vector state, ZA and
  /// ZT0. SME execution is built on the scalable-vector state, so the group
  /// is incomplete without `sve2`.
  public static let sme2 = Self(rawValue: 1 << 11)

  /// Bits 5, 8 and 9 of the architecture discovery word are GICv4.1, NV2 and
  /// confidential-computing evidence. They are independent machine-control
  /// admission inputs and intentionally absent from this guest CPU closure.
  public static let all = Self(rawValue: 0xcdf)

  /// Decode a create word, or nil when it names no implemented group or a
  /// group without the architectural state it depends on.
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

  /// Validate and intersect a guest create word with machine-wide evidence.
  public static func admit(word: UInt64, host: ArmGuestFeatures) -> Result<ArmGuestFeatures, HvError> {
    guard let features = ArmGuestFeatures(word: word) else { return .failure(.invalid) }
    return host.contains(features) ? .success(features) : .failure(.featureUnavailable)
  }
}

/// Optional rv64 CPU features selectable for one guest.
///
/// RVA23's mandatory closure, the H extension, Sstc, Svpbmt, Svinval,
/// Svnapot, Sv48, Zicfiss/Zicfilp and AIA are admission requirements of the
/// host itself, not optional guest feature bits. This word names only the
/// capabilities section 5.1 leaves optional or implementation-dependent.
public struct RVGuestFeatures: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// Sv57 virtual-address translation in addition to mandatory Sv48.
  public static let sv57 = Self(rawValue: 1 << 0)
  /// Smmtt memory-tracking table support. Confidential use additionally
  /// needs the independent confidential-guest and attestation evidence of
  /// machine creation; this bit is only CPU translation capability.
  public static let smmtt = Self(rawValue: 1 << 1)
  /// Zkr architectural entropy exposed to the guest.
  public static let hardwareEntropy = Self(rawValue: 1 << 2)
  /// The complete rv64.zvk vector-crypto closure over the mandatory vector
  /// extension. The vector register state itself belongs to mandatory RVV
  /// and is present whether or not this optional crypto group is offered.
  public static let vectorCrypto = Self(rawValue: 1 << 3)
  /// Svvptc coherent page-table update visibility.
  public static let svvptc = Self(rawValue: 1 << 4)

  public static let all = Self(rawValue: 0x1f)

  /// Decode a create word. There are no dependency relations among the rv64
  /// groups beyond the mandatory host profile: vector crypto is defined as a
  /// closure over RVV precisely so this bit cannot mean a partial encoding.
  public init?(word: UInt64) {
    let value = Self(rawValue: word)
    guard Self.all.contains(value) else { return nil }
    self = value
  }

  /// Validate and intersect a guest create word with machine-wide evidence.
  public static func admit(word: UInt64, host: RVGuestFeatures) -> Result<RVGuestFeatures, HvError> {
    guard let features = RVGuestFeatures(word: word) else { return .failure(.invalid) }
    return host.contains(features) ? .success(features) : .failure(.featureUnavailable)
  }
}

/// Whether `word` is a well-formed feature-set encoding for `architecture`.
/// This validates the word's own dependency closure only; host availability
/// remains the machine-wide intersection checked by `admitGuest`.
public func validGuestCPUFeatureWord(
  _ architecture: GuestArchitecture, word: UInt64
) -> Bool {
  switch architecture {
  case .aarch64: ArmGuestFeatures(word: word) != nil
  case .x64: X64GuestFeatures(word: word) != nil
  case .rv64: RVGuestFeatures(word: word) != nil
  }
}
