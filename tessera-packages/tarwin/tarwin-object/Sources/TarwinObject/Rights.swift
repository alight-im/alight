/// LibTessera §3.3 generic rights bits as UInt64 masks.
public enum TarwinRights {
  public static let duplicate: UInt64 = 1 << 0
  public static let transfer: UInt64 = 1 << 1
  public static let read: UInt64 = 1 << 2
  public static let write: UInt64 = 1 << 3
  public static let map: UInt64 = 1 << 4
  public static let execute: UInt64 = 1 << 5
  public static let signal: UInt64 = 1 << 6
  public static let wait: UInt64 = 1 << 7
  public static let inspect: UInt64 = 1 << 8
  public static let manage: UInt64 = 1 << 9
  public static let setProperty: UInt64 = 1 << 10
  public static let enumerate: UInt64 = 1 << 11
  public static let create: UInt64 = 1 << 12
  public static let delete: UInt64 = 1 << 13
  public static let traverse: UInt64 = 1 << 14
  public static let grant: UInt64 = 1 << 15
  public static let same: UInt64 = .max
  public static let genericMask: UInt64 = 0xffff
  public static let validMask: UInt64 = 0xffff_ffff
  public static let defaultCreated: UInt64 =
    duplicate | transfer | read | write | signal | wait | inspect | manage | setProperty
}

/// The object-kind-aware part of the LibTessera §3.3 creation-rights rule.
///
/// `TarwinRights.defaultCreated` is the generic base mask. Some kinds have
/// natural extras: Memory adds Map, and a Node adds the independent filesystem
/// rights when the creating process is entitled to them. Other kinds have an
/// explicit type-specific creation contract that replaces the generic mask:
/// Thread, Process and WorkInterval are spelled out below. Entitlement is
/// deliberately an input rather than inferred here: the object layer owns the
/// exact vocabulary, while process entitlement evidence belongs to the
/// creation call path. Presence is the exception in the other direction and
/// can never carry Duplicate or Transfer regardless of the base creation mask.
public enum TarwinObjectRights {
  /// The exact natural extras named by §3.3 for one object kind. For Node
  /// this is the vocabulary available when entitled, not evidence that the
  /// creating process is entitled.
  @_semantics("tarwin.context.any")
  public static func naturalCreatedExtras(kind: UInt32) -> UInt64 {
    switch kind {
    case TarwinKind.memory:
      return TarwinRights.map
    case TarwinKind.node:
      return TarwinRights.enumerate | TarwinRights.create | TarwinRights.delete
        | TarwinRights.traverse
    default:
      return 0
    }
  }

  /// The exact initial rights of a `Thread.spawn` capability. This is a
  /// type-specific replacement for the §3.3 default mask, not a narrowing of
  /// it: the specification names exactly Wait | Inspect | Manage |
  /// SetProperty | Duplicate and explains that Transfer is absent because
  /// threads never cross processes. Read, Write and Signal are absent for the
  /// same reason: they are simply not part of the thread creation grant.
  public static let threadCreated: UInt64 =
    TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage
    | TarwinRights.setProperty | TarwinRights.duplicate

  /// The exact process capability the Launcher receives from `Process.create`.
  /// Transfer is present only so the Launcher can pass the child to its
  /// parent; it is not evidence that a process may hold or use arbitrary
  /// memory-like Read, Write or Signal authority through the process object.
  public static let processCreated: UInt64 =
    TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage
    | TarwinRights.duplicate | TarwinRights.transfer

  /// The exact process capability a parent receives from `Launch.complete`.
  /// The launched process is the same object, but the transferred capability
  /// arrives without Transfer: a parent may manage and duplicate its child
  /// handle, not forward that capability onward as a transferable object.
  public static let processLaunched: UInt64 = processCreated & ~TarwinRights.transfer

  /// The exact object ceiling of a process execution object. It contains the
  /// caller-visible creation vocabulary plus SetProperty, which the kernel's
  /// borrowed `Process.current` handle uses even though that bit is not part
  /// of the Launcher-visible creation grant. It still excludes memory-like
  /// Read and Write, Signal and every unrelated type-specific bit.
  public static let processObjectCeiling: UInt64 = processCreated | TarwinRights.setProperty

  /// The exact borrowed capability installed for `Process.current`. It is
  /// closeable locally but nontransferable, and it carries only the inspection
  /// and property authority the current-process operations need.
  public static let processCurrent: UInt64 = TarwinRights.inspect | TarwinRights.setProperty

  /// The exact borrowed capability installed for `Thread.current`. Unlike the
  /// process-current name it is permanent, and it adds Manage because the
  /// current-thread operations include lifecycle and scheduling control.
  public static let threadCurrent: UInt64 =
    TarwinRights.inspect | TarwinRights.setProperty | TarwinRights.manage

  /// The exact job capability returned by `Job.create`. Jobs have no
  /// type-specific exception in §3.3, so this is the generic default creation
  /// vocabulary exactly; naming it keeps the production construction path on
  /// the object layer's creation-rights vocabulary instead of a second raw
  /// copy of the base mask.
  public static let jobCreated: UInt64 = TarwinRights.defaultCreated

  /// The exact WorkInterval capability returned by creation. Write declares
  /// the interval's active deadline and Manage changes membership; Duplicate
  /// and Transfer are ordinary handle propagation and Inspect is the read-side
  /// object capability. The interval object is not waitable and carries no
  /// memory, signal or property authority.
  public static let workIntervalCreated: UInt64 =
    TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.write
    | TarwinRights.manage | TarwinRights.inspect

  /// Compute the default rights of a caller-created object of `kind`.
  /// `nodeFilesystemRightsAllowed` is the creation path's already-enforced
  /// entitlement evidence for the four Node filesystem extras; it is ignored
  /// for every other kind. Presence rights always exclude duplication and
  /// transfer so the specified unshareable capability cannot exist even by
  /// default construction. Thread, Process and WorkInterval creation are
  /// explicit exceptions whose type-specific call contracts replace the
  /// generic mask; Job names the generic contract explicitly so production
  /// construction uses one central vocabulary.
  @_semantics("tarwin.context.any")
  public static func defaultCreatedRights(
    kind: UInt32, nodeFilesystemRightsAllowed: Bool
  ) -> UInt64 {
    if kind == TarwinKind.thread { return threadCreated }
    if kind == TarwinKind.process { return processCreated }
    if kind == TarwinKind.job { return jobCreated }
    if kind == TarwinKind.workInterval { return workIntervalCreated }
    var rights = TarwinRights.defaultCreated
    if kind == TarwinKind.memory { rights |= TarwinRights.map }
    if kind == TarwinKind.node && nodeFilesystemRightsAllowed {
      rights |= naturalCreatedExtras(kind: kind)
    }
    if kind == TarwinKind.presence {
      rights &= ~(TarwinRights.duplicate | TarwinRights.transfer)
    }
    return rights
  }

  /// Validate the object-independent part of a maximum-rights word. Bits
  /// 32...63 are reserved for every kind, and Presence may never carry
  /// Duplicate or Transfer. Type-specific bits 16...31 are passed through
  /// here because their meanings are owned by the individual object type's
  /// operation surface.
  @_semantics("tarwin.context.any")
  public static func maximumRightsValid(kind: UInt32, rights: UInt64) -> Bool {
    guard rights & ~TarwinRights.validMask == 0 else { return false }
    if kind == TarwinKind.presence {
      return rights & (TarwinRights.duplicate | TarwinRights.transfer) == 0
    }
    return true
  }
}

/// LibTessera §3.4 signal bits as UInt32 masks.
public enum TarwinSignal {
  public static let readable: UInt32 = 1 << 0
  public static let writable: UInt32 = 1 << 1
  public static let peerClosed: UInt32 = 1 << 2
  public static let signaled: UInt32 = 1 << 3
  public static let terminated: UInt32 = 1 << 4
  public static let error: UInt32 = 1 << 5
  public static let overrun: UInt32 = 1 << 6
  public static let user0: UInt32 = 1 << 24
  public static let userMask: UInt32 = 0xff00_0000
}
