/// The centralized signal-vocabulary model of LibTessera §3.4.
///
/// Signal publication itself remains kind-independent object machinery, but
/// the set of bits an observer may meaningfully wait for is not. Bits 0...15
/// are defined per object kind, bits 16...23 are reserved, and bits 24...31
/// are user signals valid only on Event and EventPair. Keeping that table in
/// one place prevents each object implementation from developing its own
/// slightly different mask, which would split a normative userspace contract
/// across object kinds.
///
/// The table is deliberately exact rather than permissive. A kind absent from
/// §3.4's per-type list has no defined signal bits here. Timer uses
/// `SIGNALED` because the bit definition explicitly names Timer even though
/// the compact per-type sentence omits it; treating the bit as invalid on a
/// Timer would make the specified fired state unobservable. Interrupt is a
/// Tarwin-private kind with the same bit because Tarwin §18.2/TW-045 makes
/// the object's `SIGNALED` word its only interrupt-completion vocabulary.
/// Watch's `OVERRUN` and WakeLock's revocation `PEER_CLOSED` are likewise
/// included from the sections that define those objects, not invented as
/// generic readiness.
public enum TarwinObjectSignals {
  /// Every signal bit defined for observers of `kind`, including user bits
  /// where the kind has them. Reserved bits 16...23 are never included.
  @_semantics("tarwin.context.any")
  public static func definedMask(kind: UInt32) -> UInt32 {
    switch kind {
    case TarwinKind.port:
      return TarwinSignal.readable
    case TarwinKind.event, TarwinKind.eventPair:
      return TarwinSignal.signaled | TarwinSignal.peerClosed | TarwinSignal.userMask
    case TarwinKind.timer, TarwinKind.fence, TarwinKind.interrupt:
      return TarwinSignal.signaled
    case TarwinKind.channel:
      return TarwinSignal.readable | TarwinSignal.writable | TarwinSignal.peerClosed
    case TarwinKind.thread, TarwinKind.process, TarwinKind.job:
      return TarwinSignal.terminated
    case TarwinKind.watch:
      return TarwinSignal.readable | TarwinSignal.peerClosed | TarwinSignal.overrun
    case TarwinKind.wakeLock:
      return TarwinSignal.peerClosed
    case TarwinKind.endpoint:
      return TarwinSignal.readable | TarwinSignal.writable | TarwinSignal.peerClosed
        | TarwinSignal.error
    case TarwinKind.stream:
      return TarwinSignal.readable | TarwinSignal.writable | TarwinSignal.error
        | TarwinSignal.overrun
    default:
      return 0
    }
  }

  /// True when every bit in `signals` is defined for observers of this exact
  /// object kind. A zero mask is valid vocabulary for asynchronous observers:
  /// it can never be satisfied by publication, but it is still an armed
  /// operation with exact cancellation and destruction edges. Synchronous
  /// `Object.wait` rejects zero at the generic call layer because such a
  /// blocked thread could never be woken by the mask.
  @_semantics("tarwin.context.any")
  public static func waitMaskValid(kind: UInt32, signals: UInt32) -> Bool {
    signals & ~definedMask(kind: kind) == 0
  }

  /// The mask userspace may pass to `Object.signal` for this exact kind.
  /// LibTessera restricts that operation to user bits and `SIGNALED`, and the
  /// handle type to Event or EventPair; no other object kind has a manually
  /// signalable mask.
  @_semantics("tarwin.context.any")
  public static func manuallySignalableMask(kind: UInt32) -> UInt32 {
    guard kind == TarwinKind.event || kind == TarwinKind.eventPair else { return 0 }
    return TarwinSignal.signaled | TarwinSignal.userMask
  }

  /// Validate one complete `Object.signal` update for a kind already resolved
  /// as the object the handle names. A non-Event kind is invalid even for a
  /// zero-mask no-op because the operation itself does not exist there.
  /// Overlap between `clear` and `set` is not malformed: the signal word
  /// update itself defines the ordering of the two halves.
  @_semantics("tarwin.context.any")
  public static func signalUpdateValid(kind: UInt32, set: UInt32, clear: UInt32) -> Bool {
    let manual = manuallySignalableMask(kind: kind)
    return manual != 0 && (set | clear) & ~manual == 0
  }
}
