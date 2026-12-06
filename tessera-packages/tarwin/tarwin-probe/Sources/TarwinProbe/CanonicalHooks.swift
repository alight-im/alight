// §27.3 kernel-wide probe hook registration. Hook identifiers are dense and
// train-private (PR-031), so a kernel must not leave the order of the six
// hooks every train has to boot folklore. This type is the canonical order
// evidence shared by the kernel composition, observation adapters and signed
// probe fixtures.

/// The identifiers of the six hook points every kernel registers before any
/// tracepoint, exported-function or network-filter hook. Registration order is
/// fixed as scheduler, system-call entry, system-call exit, block event, file
/// event and audit. Because `ProbeHookDirectory` assigns dense identifiers in
/// registration order, a fresh directory gives these hooks identifiers one
/// through six in that order. The numeric values remain train-private layout
/// facts, not a stable cross-train ABI.
public struct ProbeCanonicalHookSet: Equatable, Sendable {
  /// The number of kernel-wide hooks in the canonical boot registration.
  public static let count: UInt64 = 6

  /// The dense identifier set produced by canonical registration in a fresh
  /// directory. This value is useful to compile-service fixtures and boot
  /// code that need the exact train-local facts without registering hooks;
  /// it remains train-private rather than a cross-train ABI promise.
  public static let kernelWide = ProbeCanonicalHookSet(
    scheduler: 1, systemCallEntry: 2, systemCallExit: 3, block: 4, file: 5,
    audit: 6)

  public let scheduler: UInt64
  public let systemCallEntry: UInt64
  public let systemCallExit: UInt64
  public let block: UInt64
  public let file: UInt64
  public let audit: UInt64

  // Internal because an unvalidated set is not evidence. Outside this module
  // values come from `kernelWide`, `register(into:)` or `adopt(from:)`.
  init(
    scheduler: UInt64, systemCallEntry: UInt64, systemCallExit: UInt64,
    block: UInt64, file: UInt64, audit: UInt64
  ) {
    self.scheduler = scheduler
    self.systemCallEntry = systemCallEntry
    self.systemCallExit = systemCallExit
    self.block = block
    self.file = file
    self.audit = audit
  }

  /// The canonical hook family at dense zero-based ordinal `ordinal`, for
  /// boot code that registers in a loop. Nil outside the six kernel-wide
  /// hooks. Keeping the order in one function prevents registration and
  /// adoption from becoming two independently edited lists.
  public static func hook(at ordinal: UInt64) -> ProbeHook? {
    switch ordinal {
    case 0: return .scheduler
    case 1: return .sysEnter
    case 2: return .sysExit
    case 3: return .block
    case 4: return .fileEvent
    case 5: return .audit
    default: return nil
    }
  }

  /// Register the complete kernel-wide set in `directory`, which must be
  /// fresh and have capacity for at least the six canonical points. Nil means
  /// the directory was already partially populated or too small; because a
  /// fresh directory with sufficient capacity cannot fail half way, no hook
  /// identifier is consumed by a refused call.
  ///
  /// Additional tracepoint, function-entry/exit and filter hook points are
  /// registered only after this operation, so their train-private identifiers
  /// never shift the kernel-wide set.
  public static func register(into directory: inout ProbeHookDirectory) -> ProbeCanonicalHookSet? {
    guard directory.count == 0, directory.capacity >= count else { return nil }
    var scheduler: UInt64 = 0
    var systemCallEntry: UInt64 = 0
    var systemCallExit: UInt64 = 0
    var block: UInt64 = 0
    var file: UInt64 = 0
    var audit: UInt64 = 0
    var ordinal: UInt64 = 0
    while ordinal < count {
      guard let hook = hook(at: ordinal), let identifier = directory.register(hook),
        identifier == ordinal + 1
      else { return nil }
      switch ordinal {
      case 0: scheduler = identifier
      case 1: systemCallEntry = identifier
      case 2: systemCallExit = identifier
      case 3: block = identifier
      case 4: file = identifier
      case 5: audit = identifier
      default: return nil
      }
      ordinal += 1
    }
    guard scheduler != 0, systemCallEntry != 0, systemCallExit != 0,
      block != 0, file != 0, audit != 0
    else { return nil }
    return ProbeCanonicalHookSet(
      scheduler: scheduler, systemCallEntry: systemCallEntry,
      systemCallExit: systemCallExit, block: block, file: file, audit: audit)
  }

  /// Adopt a directory whose first six registrations are already the
  /// canonical set. Nil when the directory is short, when any of those six
  /// families differs or when an identifier is missing. Registrations after
  /// the first six are additional kernel-specific hook points and do not
  /// affect adoption.
  public static func adopt(from directory: borrowing ProbeHookDirectory) -> ProbeCanonicalHookSet? {
    guard directory.count >= count else { return nil }
    var ordinal: UInt64 = 0
    while ordinal < count {
      guard let hook = hook(at: ordinal), directory.hook(ordinal + 1) == hook
      else { return nil }
      ordinal += 1
    }
    return kernelWide
  }
}
