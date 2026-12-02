/// FEAT_S1POE stage-one permission-overlay encoding. The mechanism is a
/// mask over a leaf's own permissions: the leaf names one of eight overlay
/// indices in bits 62...60, TCR2_EL2.POE enables the EL2 overlay and each
/// four-bit field of POR_EL2 says what that index may do on this CPU.
public enum ArmPermissionOverlay: Sendable {
  /// TCR2_EL2 bit 3, POE. E0POE is bit 2 and belongs to the user-half
  /// overlay, not to kernel protected data.
  public static let translationControlEnable: UInt64 = 1 << 3

  /// Bits 62...60 of a stage-one leaf name one of eight overlay indices.
  /// Index zero is ordinary memory's default and is therefore never suitable
  /// as a protected-data key.
  public static let indexCount: UInt8 = 8

  /// The architected three-bit permission values in a POR field. The upper
  /// bit of the four-bit field is reserved. Because the overlay masks the
  /// leaf rather than replacing its permissions, read-write-execute is the
  /// unrestricted value; it adds no permission the leaf does not already have.
  public static let noPermission: UInt64 = 0
  public static let readPermission: UInt64 = 1
  public static let executePermission: UInt64 = 2
  public static let readExecutePermission: UInt64 = 3
  public static let writePermission: UInt64 = 4
  public static let readWritePermission: UInt64 = 5
  public static let writeExecutePermission: UInt64 = 6
  public static let unrestrictedPermission: UInt64 = 7

  /// The POIndex bits of `index`, or nil outside the architectural range.
  @_semantics("tarwin.context.any")
  public static func indexBits(_ index: UInt8) -> UInt64? {
    guard index < indexCount else { return nil }
    return UInt64(index) << 60
  }

  /// `leaf` with its POIndex replaced by `index`. Every other descriptor
  /// bit is preserved exactly. Publishing the leaf, including proving that it
  /// is a leaf of the regime and level the caller intends, remains the memory
  /// manager's validated write through its protection gate.
  @_semantics("tarwin.context.any")
  public static func leaf(_ leaf: UInt64, index: UInt8) -> UInt64? {
    guard let bits = indexBits(index) else { return nil }
    return leaf & ~(UInt64(7) << 60) | bits
  }

  /// The POIndex a leaf carries.
  @_semantics("tarwin.context.any")
  public static func index(ofLeaf leaf: UInt64) -> UInt8 {
    UInt8((leaf >> 60) & 7)
  }

  /// Whether `permission` is one of the architected three-bit POE values.
  @_semantics("tarwin.context.any")
  public static func permissionValid(_ permission: UInt64) -> Bool {
    permission <= unrestrictedPermission
  }

  /// A POR_EL2 value with only `index`'s permission replaced. Nil refuses an
  /// index or permission outside the architectural encoding.
  @_semantics("tarwin.context.any")
  public static func permissionRegister(
    _ current: UInt64, index: UInt8, permission: UInt64
  ) -> UInt64? {
    guard index < indexCount, permissionValid(permission) else { return nil }
    let shift = UInt64(index) * 4
    return current & ~(UInt64(0xf) << shift) | permission << shift
  }

  /// The raw four-bit permission field `por` gives `index`.
  @_semantics("tarwin.context.any")
  public static func permission(in por: UInt64, index: UInt8) -> UInt64? {
    guard index < indexCount else { return nil }
    return por >> (UInt64(index) * 4) & 0xf
  }

  /// TCR2_EL2 with POE enabled and every other control preserved.
  @_semantics("tarwin.context.any")
  public static func translationControlEnablingOverlay(_ current: UInt64) -> UInt64 {
    current | translationControlEnable
  }

  /// Whether TCR2_EL2 has POE enabled.
  @_semantics("tarwin.context.any")
  public static func translationControlHasOverlay(_ current: UInt64) -> Bool {
    current & translationControlEnable != 0
  }
}
