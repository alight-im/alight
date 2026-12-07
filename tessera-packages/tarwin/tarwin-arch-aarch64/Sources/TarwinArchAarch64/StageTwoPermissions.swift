/// FEAT_S2PIE and FEAT_S2POE stage-two permission machinery.
///
/// Direct stage-two descriptors carry their host access permission in HAP and
/// XN bits. Permission indirection replaces those bits with a four-bit base
/// index scattered across the leaf and interprets that index through sixteen
/// four-bit entries of S2PIR_EL2. Permission overlay additionally names one of
/// sixteen overlay indices in leaf bits [62:59] and masks the base permission
/// through the corresponding four-bit entry of S2POR_EL1. Neither register is
/// hypervisor policy state invented by Tarwin: S2PIR_EL2 is host-controlled
/// machine permission state, while S2POR_EL1 is lower-exception-level state
/// whose lifetime and virtualization belong to the hypervisor composition.
///
/// This file owns only exact encodings and architectural flattening. It does
/// not decide whether a VM is allowed to use overlay state, how S2POR_EL1 is
/// switched, or when altered permission state requires invalidation.
public struct ArmStage2PermissionSet: Equatable, Sendable {
  public let read: Bool
  public let write: Bool
  public let userExecute: Bool
  public let privilegedExecute: Bool

  @_semantics("tarwin.context.any")
  public init(read: Bool, write: Bool, userExecute: Bool, privilegedExecute: Bool) {
    self.read = read
    self.write = write
    self.userExecute = userExecute
    self.privilegedExecute = privilegedExecute
  }

  public static let none = Self(read: false, write: false, userExecute: false, privilegedExecute: false)

  /// The architectural mask of two permission labels. Overlay can remove a
  /// permission but can never add one absent from the base label.
  @_semantics("tarwin.context.any")
  public func masking(_ overlay: Self) -> Self {
    Self(
      read: read && overlay.read,
      write: write && overlay.write,
      userExecute: userExecute && overlay.userExecute,
      privilegedExecute: privilegedExecute && overlay.privilegedExecute)
  }

  /// Whether this exact permission set admits `operation`.
  /// `.instructionFetch` is the legacy unified query and requires execution
  /// at both lower exception levels; the two level-specific operations are
  /// the architectural form needed once overlay state can split them.
  @_semantics("tarwin.context.any")
  public func permits(_ operation: ArmStage2AccessOperation) -> Bool {
    switch operation {
    case .read: return read
    case .write: return write
    case .instructionFetch: return userExecute && privilegedExecute
    case .userInstructionFetch: return userExecute
    case .privilegedInstructionFetch: return privilegedExecute
    }
  }
}

/// The architectural four-bit stage-two permission labels. Labels zero and
/// eight through fifteen are the ordinary access shapes Tarwin uses. Labels
/// two, three, six and seven are memory-read-only forms whose behavior depends
/// on additional MRO architecture and translation-level qualification; labels
/// one and five are reserved. Tarwin preserves every encoding exactly but does
/// not flatten MRO or reserved labels into ordinary permissions.
public enum ArmStage2PermissionValue: UInt8, Equatable, Sendable {
  case noAccess = 0
  case reserved1 = 1
  case memoryReadOnly = 2
  case memoryReadOnlyTL1 = 3
  case writeOnly = 4
  case reserved5 = 5
  case memoryReadOnlyTL0 = 6
  case memoryReadOnlyTL01 = 7
  case readOnly = 8
  case readOnlyUserExecute = 9
  case readOnlyPrivilegedExecute = 10
  case readOnlyExecute = 11
  case readWrite = 12
  case readWriteUserExecute = 13
  case readWritePrivilegedExecute = 14
  case readWriteExecute = 15

  /// Ordinary access permission represented by this label, or nil when the
  /// label is reserved or belongs to the MRO-qualified mechanism Tarwin has
  /// not admitted. Returning nil is fail-closed evidence, never permission to
  /// continue with a guessed access shape.
  @_semantics("tarwin.context.any")
  public var ordinaryPermissions: ArmStage2PermissionSet? {
    switch self {
    case .noAccess, .reserved1, .reserved5,
      .memoryReadOnly, .memoryReadOnlyTL1, .memoryReadOnlyTL0, .memoryReadOnlyTL01:
      return self == .noAccess ? ArmStage2PermissionSet.none : nil
    case .writeOnly:
      return ArmStage2PermissionSet(read: false, write: true, userExecute: false, privilegedExecute: false)
    case .readOnly:
      return ArmStage2PermissionSet(read: true, write: false, userExecute: false, privilegedExecute: false)
    case .readOnlyUserExecute:
      return ArmStage2PermissionSet(read: true, write: false, userExecute: true, privilegedExecute: false)
    case .readOnlyPrivilegedExecute:
      return ArmStage2PermissionSet(read: true, write: false, userExecute: false, privilegedExecute: true)
    case .readOnlyExecute:
      return ArmStage2PermissionSet(read: true, write: false, userExecute: true, privilegedExecute: true)
    case .readWrite:
      return ArmStage2PermissionSet(read: true, write: true, userExecute: false, privilegedExecute: false)
    case .readWriteUserExecute:
      return ArmStage2PermissionSet(read: true, write: true, userExecute: true, privilegedExecute: false)
    case .readWritePrivilegedExecute:
      return ArmStage2PermissionSet(read: true, write: true, userExecute: false, privilegedExecute: true)
    case .readWriteExecute:
      return ArmStage2PermissionSet(read: true, write: true, userExecute: true, privilegedExecute: true)
    }
  }
}

/// Tarwin's fixed base-permission indices. The indices are descriptor values,
/// not architectural permission labels: S2PIR_EL2 maps each to the exact label
/// below. Index zero is no-access so a reserved or incorrectly cleared leaf
/// cannot become ordinary memory; the remaining indices cover every host stage
/// two access shape without introducing writable-executable memory.
public enum ArmStage2BasePermissionIndex: UInt8, Equatable, Sendable {
  case noAccess = 0
  case readOnly = 1
  case readWrite = 2
  case readExecute = 3
  case writeOnly = 4

  /// Architectural label stored for this index in Tarwin's canonical S2PIR.
  @_semantics("tarwin.context.any")
  public var permissionValue: ArmStage2PermissionValue {
    switch self {
    case .noAccess: .noAccess
    case .readOnly: .readOnly
    case .readWrite: .readWrite
    case .readExecute: .readOnlyExecute
    case .writeOnly: .writeOnly
    }
  }

  /// Tarwin's direct-access equivalent before any overlay mask. Nil means the
  /// base intentionally grants no access and therefore has no direct-access
  /// shape.
  @_semantics("tarwin.context.any")
  public var access: ArmStage2Access? {
    switch self {
    case .noAccess: nil
    case .readOnly: .readOnly
    case .readWrite: .readWrite
    case .readExecute: .readExecute
    case .writeOnly: .writeOnly
    }
  }
}

/// Exact encoding helpers for S2PIR_EL2, S2POR_EL1 and the scattered index
/// fields of an indirect-permission stage-two leaf.
public enum ArmStage2PermissionEncoding {
  /// Both permission registers have sixteen independent four-bit entries.
  public static let indexCount: UInt8 = 16

  /// Tarwin's canonical host S2PIR_EL2. Indices zero through four map to no
  /// access, RO, RW, RO+uX+pX and WO respectively; every other index maps to
  /// no access. Fixing the register makes a malformed index fail closed and
  /// keeps the host W^X policy independent of hypervisor-supplied data.
  public static let canonicalBaseRegister: UInt64 =
    UInt64(ArmStage2PermissionValue.readOnly.rawValue) << 4
    | UInt64(ArmStage2PermissionValue.readWrite.rawValue) << 8
    | UInt64(ArmStage2PermissionValue.readOnlyExecute.rawValue) << 12
    | UInt64(ArmStage2PermissionValue.writeOnly.rawValue) << 16

  /// The permission label of `index` in a 64-bit indirection register. Every
  /// four-bit value is representable because reserved and MRO labels are part
  /// of the architectural enumeration; whether they may be flattened is a
  /// separate question.
  @_semantics("tarwin.context.any")
  public static func permission(in registerValue: UInt64, index: UInt8) -> ArmStage2PermissionValue? {
    guard index < indexCount else { return nil }
    return ArmStage2PermissionValue(
      rawValue: UInt8((registerValue >> (UInt64(index) * 4)) & 0xf))
  }

  /// Replace one four-bit entry of a permission register. Nil refuses an
  /// index outside the architectural range.
  @_semantics("tarwin.context.any")
  public static func register(
    _ current: UInt64, replacingIndex index: UInt8, with permission: ArmStage2PermissionValue
  ) -> UInt64? {
    guard index < indexCount else { return nil }
    let shift = UInt64(index) * 4
    return current & ~(UInt64(0xf) << shift) | UInt64(permission.rawValue) << shift
  }

  /// The scattered PIIndex bits of an indirect-permission stage-two leaf.
  /// Bit zero is descriptor bit 6, bit one descriptor bit 51, bit two bit 53
  /// and bit three bit 54. These positions overlap HAP/DBM/XN of the direct
  /// encoding, which is why one descriptor must never be decoded as both.
  @_semantics("tarwin.context.any")
  public static func baseIndexBits(_ index: UInt8) -> UInt64? {
    guard index < indexCount else { return nil }
    let value = UInt64(index)
    return (value & 1) << 6
      | ((value >> 1) & 1) << 51
      | ((value >> 2) & 1) << 53
      | ((value >> 3) & 1) << 54
  }

  /// Extract the scattered PIIndex without validating the rest of a leaf.
  @_semantics("tarwin.context.any")
  public static func baseIndex(ofLeaf leaf: UInt64) -> UInt8 {
    let low = (leaf >> 6) & 1
    let middle = ((leaf >> 51) & 1) << 1
    let high = (((leaf >> 53) & 1) << 2) | (((leaf >> 54) & 1) << 3)
    return UInt8(low | middle | high)
  }

  /// Replace only the scattered PIIndex bits of `leaf`.
  @_semantics("tarwin.context.any")
  public static func leaf(_ leaf: UInt64, replacingBaseIndex index: UInt8) -> UInt64? {
    guard let bits = baseIndexBits(index) else { return nil }
    let mask = (UInt64(1) << 6) | (UInt64(1) << 51) | (UInt64(3) << 53)
    return leaf & ~mask | bits
  }

  /// POIndex bits of `index` in leaf bits [62:59].
  @_semantics("tarwin.context.any")
  public static func overlayIndexBits(_ index: UInt8) -> UInt64? {
    guard index < indexCount else { return nil }
    return UInt64(index) << 59
  }

  /// Extract the POIndex without validating the rest of a leaf.
  @_semantics("tarwin.context.any")
  public static func overlayIndex(ofLeaf leaf: UInt64) -> UInt8 {
    UInt8((leaf >> 59) & 0xf)
  }

  /// Replace only the POIndex bits of `leaf`.
  @_semantics("tarwin.context.any")
  public static func leaf(_ leaf: UInt64, replacingOverlayIndex index: UInt8) -> UInt64? {
    guard let bits = overlayIndexBits(index) else { return nil }
    return leaf & ~(UInt64(0xf) << 59) | bits
  }

  /// Flatten a base label and optional overlay label exactly as a permission
  /// mask. Nil means either label is reserved or MRO-qualified evidence that
  /// Tarwin has not admitted; composition must not guess a weaker or stronger
  /// ordinary permission in its place.
  @_semantics("tarwin.context.any")
  public static func flattenedPermissions(
    base: ArmStage2PermissionValue, overlay: ArmStage2PermissionValue? = nil
  ) -> ArmStage2PermissionSet? {
    guard let basePermissions = base.ordinaryPermissions else { return nil }
    guard let overlay else { return basePermissions }
    guard let overlayPermissions = overlay.ordinaryPermissions else { return nil }
    return basePermissions.masking(overlayPermissions)
  }
}

/// Runtime register evidence needed to interpret indirect-permission leaves.
/// Tarwin fixes S2PIR_EL2 to `canonicalBaseRegister`; a composition carrying
/// any other host permission table is outside this package's canonical memory
/// contract. S2POR_EL1 is supplied by the hypervisor only when VTCR_EL2.S2POE
/// is enabled for the VM being interpreted.
public struct ArmStage2IndirectPermissionState: Equatable, Sendable {
  public let baseRegister: UInt64
  public let overlayRegister: UInt64?

  @_semantics("tarwin.context.any")
  public init?(baseRegister: UInt64, overlayRegister: UInt64? = nil) {
    guard baseRegister == ArmStage2PermissionEncoding.canonicalBaseRegister else { return nil }
    self.baseRegister = baseRegister
    self.overlayRegister = overlayRegister
  }

  /// Flatten the effective permission of one base and overlay index pair.
  /// A nil overlay register with overlay interpretation enabled is refused by
  /// the walker before this helper is consulted.
  @_semantics("tarwin.context.any")
  public func permissions(baseIndex: UInt8, overlayIndex: UInt8, overlayEnabled: Bool) -> ArmStage2PermissionSet? {
    guard
      let base = ArmStage2PermissionEncoding.permission(in: baseRegister, index: baseIndex)
    else { return nil }
    if overlayEnabled {
      guard let register = overlayRegister,
        let overlay = ArmStage2PermissionEncoding.permission(in: register, index: overlayIndex)
      else { return nil }
      return ArmStage2PermissionEncoding.flattenedPermissions(base: base, overlay: overlay)
    }
    return ArmStage2PermissionEncoding.flattenedPermissions(base: base)
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_read_s2pir")
  @_semantics("tarwin.context.any")
  private func readS2PIR() -> UInt64
  @_extern(c, "tarwin_aarch64_write_s2pir")
  @_semantics("tarwin.context.any")
  private func writeS2PIR(_ value: UInt64)
  @_extern(c, "tarwin_aarch64_read_s2por")
  @_semantics("tarwin.context.any")
  private func readS2POR() -> UInt64
  @_extern(c, "tarwin_aarch64_write_s2por")
  @_semantics("tarwin.context.any")
  private func writeS2POR(_ value: UInt64)

  /// Current raw S2PIR_EL2 state. The caller must already have machine-wide
  /// FEAT_S2PIE evidence; on hardware without the feature this register access
  /// is undefined rather than a recoverable false result.
  @_semantics("tarwin.context.any")
  public func armReadStage2BasePermissionRegister() -> UInt64 { readS2PIR() }

  /// Publish Tarwin's canonical S2PIR_EL2 and prove it by readback. The write
  /// carries the architectural instruction synchronization barrier in assembly.
  /// False means hardware did not retain exact canonical state and the CPU is
  /// unsuitable for indirect stage-two permissions.
  @_semantics("tarwin.context.any")
  public func armPublishCanonicalStage2BasePermissions(
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard machineWideFeatures.contains(.stage2PermissionIndirection) else { return false }
    let canonical = ArmStage2PermissionEncoding.canonicalBaseRegister
    writeS2PIR(canonical)
    return readS2PIR() == canonical
  }

  /// Current raw S2POR_EL1 state. This is lower-exception-level architectural
  /// state, not host policy: the hypervisor owns save, restore, admission and
  /// initialization for every VM that may use FEAT_S2POE.
  @_semantics("tarwin.context.any")
  public func armReadStage2OverlayPermissionRegister() -> UInt64 { readS2POR() }

  /// Write exact S2POR_EL1 state for a composition-proven VM context. The
  /// primitive deliberately performs no policy interpretation or invalidation;
  /// changing overlay state can alter permissions of already translated guest
  /// memory, so lifetime and TLB maintenance remain hypervisor composition.
  @_semantics("tarwin.context.any")
  public func armWriteStage2OverlayPermissionRegister(
    _ value: UInt64, machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard machineWideFeatures.contains(.stage2PermissionOverlay) else { return false }
    writeS2POR(value)
    return readS2POR() == value
  }
#endif
