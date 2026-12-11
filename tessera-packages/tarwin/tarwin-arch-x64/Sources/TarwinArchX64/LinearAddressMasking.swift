/// x64 Linear Address Masking (LAM), an optional §5.1 architectural
/// accelerator for user-address metadata. The mode travels in CR3 with the
/// address-space root, so it is address-space state rather than a machine-wide
/// CR4 control. CPUID.7.1:EAX[26] is the hardware evidence; enabling one of
/// these modes in any root remains composition policy and requires that
/// evidence on every CPU that can run the address space.
public enum X64LinearAddressMaskingMode: UInt8, Equatable, Sendable {
  /// Every linear-address bit participates in canonicality and translation.
  case disabled = 0
  /// CR3[61]: user bits 62...57 are metadata and are masked before use.
  case user57 = 1
  /// CR3[62]: user bits 62...48 are metadata and are masked before use.
  case user48 = 2

  /// Both architectural CR3 mode bits. They are mutually exclusive values,
  /// not independent enables.
  public static let cr3ModeMask: UInt64 = (UInt64(1) << 61) | (UInt64(1) << 62)

  /// The exact CR3[62:61] encoding of this mode.
  @_semantics("tarwin.context.any")
  public var cr3Bits: UInt64 {
    switch self {
    case .disabled: return 0
    case .user57: return UInt64(1) << 61
    case .user48: return UInt64(1) << 62
    }
  }

  /// Decode CR3[62:61]. The all-ones encoding is architecturally reserved;
  /// exposing it as a mode would let malformed state become a third policy.
  @_semantics("tarwin.context.any")
  public init?(cr3Value value: UInt64) {
    switch value & Self.cr3ModeMask {
    case 0: self = .disabled
    case UInt64(1) << 61: self = .user57
    case UInt64(1) << 62: self = .user48
    default: return nil
    }
  }

  /// Number of metadata bits the mode removes from a user linear address.
  @_semantics("tarwin.context.any")
  public var metadataBitCount: UInt8 {
    switch self {
    case .disabled: return 0
    case .user57: return 6
    case .user48: return 15
    }
  }

  /// Bit number of the lowest metadata bit, or zero when masking is disabled.
  @_semantics("tarwin.context.any")
  private var metadataLowBit: UInt8 {
    switch self {
    case .disabled: return 0
    case .user57: return 57
    case .user48: return 48
    }
  }

  /// Metadata bits in their architectural positions. Bit 63 is never LAM
  /// metadata: it remains part of the canonical upper-half distinction.
  @_semantics("tarwin.context.any")
  public var metadataMask: UInt64 {
    switch self {
    case .disabled: return 0
    case .user57: return UInt64(0x3f) << 57
    case .user48: return UInt64(0x7fff) << 48
    }
  }

  /// AND mask that removes exactly this mode's metadata bits.
  @_semantics("tarwin.context.any")
  public var untagMask: UInt64 { ~metadataMask }

  /// Return `address` with the architectural metadata bits removed. Other
  /// high bits are deliberately unchanged: canonicality remains the caller's
  /// paging-mode question, and bit 63 must not become metadata by accident.
  @_semantics("tarwin.context.any")
  public func untagged(_ address: UInt64) -> UInt64 {
    address & untagMask
  }

  /// Extract metadata as a small integer whose bit zero is the mode's lowest
  /// metadata bit. The architectural position is encoding, not the value user
  /// memory management normally wants to compare.
  @_semantics("tarwin.context.any")
  public func metadata(in address: UInt64) -> UInt64 {
    guard self != .disabled else { return 0 }
    return (address & metadataMask) >> UInt64(metadataLowBit)
  }

  /// Replace the metadata bits of `address` with `metadata`, whose unused
  /// high bits must be zero. The untagged portion, including bit 63, is
  /// preserved exactly. Nil means the value does not fit this mode or masking
  /// is disabled with nonzero metadata.
  @_semantics("tarwin.context.any")
  public func applyingMetadata(_ metadata: UInt64, to address: UInt64) -> UInt64? {
    let width = metadataBitCount
    if width == 0 { return metadata == 0 ? address : nil }
    guard metadata < UInt64(1) << UInt64(width) else { return nil }
    return (address & untagMask) | (metadata << UInt64(metadataLowBit))
  }
}

/// Whether CPUID.7.1:EAX enumerates Linear Address Masking.
@_semantics("tarwin.context.any")
public func x64LinearAddressMaskingSupported(cpuid7Subleaf1EAX: UInt64) -> Bool {
  cpuid7Subleaf1EAX & (UInt64(1) << 26) != 0
}

/// Canonicalize a possibly tagged x64 user address for software validation.
/// Hardware masks LAM metadata before translation; kernel software that
/// validates or uses the address must make the same architectural distinction
/// rather than treating metadata as address bits. The result is nil when the
/// untagged form is outside Tarwin's canonical user half for `la57`.
@_semantics("tarwin.context.any")
public func x64LamUntaggedUserAddress(
  _ address: UInt64, la57: Bool, mode: X64LinearAddressMaskingMode
) -> UInt64? {
  let untagged = mode.untagged(address)
  guard x64CanonicalUserAddress(untagged, la57: la57) else { return nil }
  return untagged
}

/// Whether `address` names the canonical user half after this mode's masking.
/// This is the user-address counterpart of the hardware canonicality check;
/// it does not prove that memory is mapped or that the current CR3 selects
/// the same mode.
@_semantics("tarwin.context.any")
public func x64LamUserAddressCanonical(
  _ address: UInt64, la57: Bool, mode: X64LinearAddressMaskingMode
) -> Bool {
  x64LamUntaggedUserAddress(address, la57: la57, mode: mode) != nil
}
