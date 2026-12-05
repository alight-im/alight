// FEAT_S1POE permission-overlay encoding for the protected-data gate
// (Tarwin.md section 25.2.1). The portable values are architectural wire
// format: the leaf's POIndex field, TCR2_EL2.POE and the four-bit permission
// fields of POR_EL2. The architecture port performs the register accesses;
// keeping the encoding here lets it be tested on the host and shared by the
// composition that marks the protected pages' leaves.

public enum ArmStage1PermissionOverlay {
  /// TCR2_EL2 bit 3, POE. E0POE is bit 2 and is never enabled for kernel
  /// protected data, whose translations are in the kernel half.
  public static let translationControlEnable: UInt64 = 1 << 3

  /// POIndex is the leaf's bits 62...60, so a stage-one translation names
  /// one of eight overlay entries. Index zero is the default of ordinary
  /// memory and is never available to the gate.
  public static let indexCount: UInt8 = 8

  /// POR permission encodings used by the gate. Protected data remains
  /// readable while closed and becomes readable and writable while open;
  /// execution is never added by the overlay. The overlay masks the leaf's
  /// permissions, so an index that must not restrict its memory at all —
  /// every index but the gate's, starting with ordinary memory's index
  /// zero — reads, writes and executes.
  public static let closedPermission: UInt64 = 1  // POE_R
  public static let openPermission: UInt64 = 5  // POE_RW
  public static let unrestrictedPermission: UInt64 = 7  // POE_RWX

  /// The POIndex bits of `index`, or nil outside the architectural range.
  public static func indexBits(_ index: UInt8) -> UInt64? {
    guard index < indexCount else { return nil }
    return UInt64(index) << 60
  }

  /// `leaf` with its POIndex replaced by `index`. Every other descriptor
  /// bit is preserved; nil refuses an index the field cannot name. This is
  /// a leaf transformation only: publishing the leaf remains the memory
  /// manager's validated write through the gate.
  public static func leaf(_ leaf: UInt64, index: UInt8) -> UInt64? {
    guard let bits = indexBits(index) else { return nil }
    return leaf & ~(UInt64(7) << 60) | bits
  }

  /// The POIndex a leaf carries.
  public static func index(ofLeaf leaf: UInt64) -> UInt8 {
    UInt8((leaf >> 60) & 7)
  }

  /// Whether `permission` is one of the architected POE values (zero
  /// through seven; the upper bit of each four-bit field is reserved).
  public static func permissionValid(_ permission: UInt64) -> Bool {
    permission <= 7
  }

  /// A POR_EL2 value with only `index`'s permission replaced. Nil when the
  /// index or permission is outside the architectural encoding.
  public static func permissionRegister(
    _ current: UInt64, index: UInt8, permission: UInt64
  ) -> UInt64? {
    guard index < indexCount, permissionValid(permission) else { return nil }
    let shift = UInt64(index) * 4
    return current & ~(UInt64(0xf) << shift) | permission << shift
  }

  /// The permission `por` gives `index`.
  public static func permission(in por: UInt64, index: UInt8) -> UInt64? {
    guard index < indexCount else { return nil }
    return por >> (UInt64(index) * 4) & 0xf
  }

  /// TCR2_EL2 with POE enabled and every other control preserved.
  public static func translationControlEnablingOverlay(_ current: UInt64) -> UInt64 {
    current | translationControlEnable
  }

  public static func translationControlHasOverlay(_ current: UInt64) -> Bool {
    current & translationControlEnable != 0
  }
}
