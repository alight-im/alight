/// FEAT_S1POE stage-one permission-overlay encoding. The mechanism is a
/// mask over a leaf's own permissions: the leaf names one of eight overlay
/// indices in bits 62...60, TCR2_EL2.POE enables the EL2 overlay and each
/// four-bit field of POR_EL2 says what that index may do on this CPU.
public enum ArmPermissionOverlay: Sendable {
  /// TCR2_EL2 bit 3, POE, for the kernel half.
  public static let translationControlEnable: UInt64 = 1 << 3
  /// TCR2_EL2 bit 2, E0POE, for the user half. Enabling it is composition
  /// policy; the architecture preserves POR_EL0 whenever the feature exists
  /// because the register itself is user-writable architectural state.
  public static let userTranslationControlEnable: UInt64 = 1 << 2

  /// The deterministic first-user value of POR_EL0. Index zero names every
  /// ordinary leaf and must be unrestricted; nonzero indices start closed so
  /// a process cannot accidentally access overlay-indexed memory before it
  /// deliberately publishes permission for that index.
  public static let userInitialRegister: UInt64 = unrestrictedPermission

  /// The boot value of POR_EL2 on a machine whose translation configuration
  /// enables the kernel overlay. Like the user register, index zero names
  /// every ordinary kernel leaf and must be unrestricted, and the nonzero
  /// indices start closed: a protected page becomes writable on this CPU only
  /// when the gated writer deliberately opens its index, and an index the
  /// composition never uses stays closed for the life of the boot.
  ///
  /// Ordering is architectural and mandatory: a CPU writes this register
  /// before it first sets TCR2_EL2.POE, because the register's reset state is
  /// not ownership evidence and a closed index zero would fault ordinary
  /// memory the moment the overlay enabled. The same order applies on every
  /// resume path that reprograms the pair.
  public static let kernelInitialRegister: UInt64 = unrestrictedPermission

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

  /// TCR2_EL2 with E0POE enabled and every other control preserved.
  @_semantics("tarwin.context.any")
  public static func translationControlEnablingUserOverlay(_ current: UInt64) -> UInt64 {
    current | userTranslationControlEnable
  }

  /// Whether TCR2_EL2 has E0POE enabled.
  @_semantics("tarwin.context.any")
  public static func translationControlHasUserOverlay(_ current: UInt64) -> Bool {
    current & userTranslationControlEnable != 0
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Publish live user POR_EL0 state to this CPU's exception entry.
  ///
  /// FEAT_S1POE makes POR_EL0 user-writable architectural state whether or
  /// not the composition enables overlay-indexed translation through
  /// TCR2_EL2.E0POE. Before publication the entry keeps the frame word zero;
  /// after it every lower-level frame captures and restores the interrupted
  /// thread's register. This function deliberately writes neither POR_EL0 nor
  /// TCR2_EL2: the running thread's register value and the translation
  /// mechanism are separate composition state.
  ///
  /// Publication is a bring-up transition, not a thread operation. False means
  /// the machine-wide feature intersection lacks FEAT_S1POE, no per-CPU control
  /// block is installed, or this CPU is inside an exception frame captured
  /// before the gate.
  // Invariant: The caller of this `@unsafe` function vouches that TPIDR_EL1
  // holds this CPU's installed block, whose first variable is the control
  // words (`ArmPerCPUSection.control`, byte zero of every block), pinned
  // private kernel memory, and that the thread cannot move to another CPU
  // between the read of the base and the store (it runs before scheduling
  // or with migration disabled). The control block is sixteen-byte aligned,
  // so the variable is inside the block and aligned.
  @_semantics("tarwin.context.any")
  @unsafe public func armPublishUserPermissionOverlayState(
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard
      let control = unsafe UnsafeMutablePointer<ArmPerCPUControl>(
        bitPattern: UInt(armPerCPUBase()))
    else { return false }
    let current = unsafe control.pointee.userGCS
    let nesting = unsafe control.pointee.exceptionNesting
    guard
      let publication = ArmPerCPUControl.userPermissionOverlayPublicationWord(
        current: current, machineWideFeatures: machineWideFeatures,
        exceptionNesting: nesting)
    else { return false }
    unsafe control.pointee.userGCS = publication
    return true
  }
#endif
