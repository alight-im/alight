import Synchronization

/// The kernel instantiates one source at boot. Exhaustion fails closed.
public struct KoidSource: ~Copyable, Sendable {
  private let last: Atomic<UInt64>
  @_semantics("tarwin.context.any")
  public init() { last = Atomic(0) }
  @_semantics("tarwin.context.any")
  init(after value: UInt64) { last = Atomic(value) }
  @_semantics("tarwin.context.any")
  public borrowing func issue() -> UInt64? {
    var observed = last.load(ordering: .relaxed)
    while observed != .max {
      let next = observed + 1
      let update = last.compareExchange(expected: observed, desired: next, ordering: .relaxed)
      if update.exchanged { return next }
      observed = update.original
    }
    return nil
  }

}

public enum ReleaseAction { case stillLive, destroy, alreadyReleased }

/// Hold a live reference or a read epoch before touching the header. Only
/// the final releaser cancels operations and queues storage for reclamation.
public struct ObjectHeader: ~Copyable, Sendable {
  public let koid: UInt64
  public let ownerJob: UInt64
  public let kind: UInt32
  public let maximumRights: UInt64
  private let references = Atomic<UInt64>(1)
  // Counts capability-handle references wherever they currently reside: in a
  // process table or in transit through the kernel. Kernel references and
  // non-closeable borrowed names are outside this count. Kill-on-close policy
  // is triggered by the one-to-zero transition, never by object destruction.
  private let handleReferences = Atomic<UInt64>(0)
  private let signalBits = Atomic<UInt32>(0)
  private let nameLock = Atomic<UInt32>(0)
  private let nameVersion = Atomic<UInt64>(0)
  private let nameLength = Atomic<UInt64>(0)
  private let nameWord0 = Atomic<UInt64>(0)
  private let nameWord1 = Atomic<UInt64>(0)
  private let nameWord2 = Atomic<UInt64>(0)
  private let nameWord3 = Atomic<UInt64>(0)
  private let nameWord4 = Atomic<UInt64>(0)
  private let nameWord5 = Atomic<UInt64>(0)
  private let nameWord6 = Atomic<UInt64>(0)
  private let nameWord7 = Atomic<UInt64>(0)

  @_semantics("tarwin.context.any")
  public init?(source: borrowing KoidSource, ownerJob: UInt64, kind: UInt32, maximumRights: UInt64)
  {
    guard objectKindAllocated(kind), maximumRights >> 32 == 0,
      kind != TarwinKind.presence || maximumRights & (TarwinRights.duplicate | TarwinRights.transfer) == 0,
      let koid = source.issue()
    else { return nil }
    self.koid = koid
    self.ownerJob = ownerJob
    self.kind = kind
    self.maximumRights = maximumRights
  }

  @_semantics("tarwin.context.any")
  public borrowing func retainIfLive() -> Bool {
    var seen = references.load(ordering: .relaxed)
    while seen != 0 && seen != .max {
      let update = references.compareExchange(
        expected: seen, desired: seen + 1, ordering: .acquiring)
      if update.exchanged { return true }
      seen = update.original
    }
    return false
  }

  @_semantics("tarwin.context.any")
  public borrowing func release() -> ReleaseAction {
    var seen = references.load(ordering: .relaxed)
    while seen != 0 {
      let update = references.compareExchange(
        expected: seen, desired: seen - 1, ordering: .acquiringAndReleasing)
      if update.exchanged { return seen == 1 ? .destroy : .stillLive }
      seen = update.original
    }
    return .alreadyReleased
  }

  /// Add one closeable handle capability. The caller already holds the object
  /// reference that will accompany it. Saturation fails closed rather than
  /// wrapping a capability count.
  @_semantics("tarwin.context.any")
  public borrowing func retainHandle() -> Bool {
    var seen = handleReferences.load(ordering: .relaxed)
    while seen != .max {
      let update = handleReferences.compareExchange(
        expected: seen, desired: seen + 1, ordering: .acquiring)
      if update.exchanged { return true }
      seen = update.original
    }
    return false
  }

  /// Drop one closeable handle capability. True exactly once, for the
  /// one-to-zero transition at which job kill-on-close policy must fire.
  @_semantics("tarwin.context.any")
  public borrowing func releaseHandle() -> Bool {
    var seen = handleReferences.load(ordering: .relaxed)
    while seen != 0 {
      let update = handleReferences.compareExchange(
        expected: seen, desired: seen - 1, ordering: .acquiringAndReleasing)
      if update.exchanged { return seen == 1 }
      seen = update.original
    }
    return false
  }

  public var handleReferenceCount: UInt64 {
    @_semantics("tarwin.context.any") get { handleReferences.load(ordering: .acquiring) }
  }
  public var signals: UInt32 {
    @_semantics("tarwin.context.any") get { signalBits.load(ordering: .acquiring) }
  }
  var released: Bool {
    @_semantics("tarwin.context.any") get { references.load(ordering: .acquiring) == 0 }
  }

  /// Call under the object's observer lock so changes and FIFO observer
  /// delivery are ordered together. Masks are validated by the operation.
  @_semantics("tarwin.context.any")
  public borrowing func updateSignals(clear: UInt32, set: UInt32) -> UInt32 {
    var old = signalBits.load(ordering: .relaxed)
    while true {
      let new = (old & ~clear) | set
      let update = signalBits.compareExchange(
        expected: old, desired: new, ordering: .acquiringAndReleasing)
      if update.exchanged { return new }
      old = update.original
    }
  }

  /// Store a validated diagnostic name (at most 64 bytes). The seqlock keeps
  /// concurrent tooling readers data-race-free while writers are serialized.
  // Invariant: `raw` covers the 64 bytes of `words` and `i` stays below 64;
  // `bytes` is read only below its count.
  @_semantics("tarwin.context.any")
  public borrowing func setDiagnosticName(_ bytes: UnsafeRawBufferPointer) {
    precondition(bytes.count <= 64)
    while !nameLock.compareExchange(expected: 0, desired: 1, ordering: .acquiring).exchanged {}
    var words: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
      (0, 0, 0, 0, 0, 0, 0, 0)
    withUnsafeMutableBytes(of: &words) { raw in
      for i in 0..<64 { unsafe raw[i] = i < bytes.count ? bytes[i] : 0 }
    }
    nameVersion.wrappingAdd(1, ordering: .releasing)
    nameWord0.store(words.0, ordering: .releasing)
    nameWord1.store(words.1, ordering: .releasing)
    nameWord2.store(words.2, ordering: .releasing)
    nameWord3.store(words.3, ordering: .releasing)
    nameWord4.store(words.4, ordering: .releasing)
    nameWord5.store(words.5, ordering: .releasing)
    nameWord6.store(words.6, ordering: .releasing)
    nameWord7.store(words.7, ordering: .releasing)
    nameLength.store(UInt64(bytes.count), ordering: .releasing)
    nameVersion.wrappingAdd(1, ordering: .releasing)
    nameLock.store(0, ordering: .releasing)
  }

  /// Copy a consistent diagnostic-name snapshot. Returns the full name size;
  /// when larger than dest, only dest.count bytes are copied.
  // Invariant: `count` is at most `dest.count` and at most the 64 bytes of
  // `words`.
  @_semantics("tarwin.context.any")
  public borrowing func copyDiagnosticName(into dest: UnsafeMutableRawBufferPointer) -> UInt64 {
    while true {
      let first = nameVersion.load(ordering: .acquiring)
      if first & 1 != 0 { continue }
      let length = nameLength.load(ordering: .acquiring)
      let words = (
        nameWord0.load(ordering: .acquiring), nameWord1.load(ordering: .acquiring),
        nameWord2.load(ordering: .acquiring), nameWord3.load(ordering: .acquiring),
        nameWord4.load(ordering: .acquiring), nameWord5.load(ordering: .acquiring),
        nameWord6.load(ordering: .acquiring), nameWord7.load(ordering: .acquiring)
      )
      if nameVersion.load(ordering: .acquiring) != first { continue }
      let count = min(dest.count, Int(length))
      withUnsafeBytes(of: words) { raw in
        for i in 0..<count { unsafe dest[i] = raw[i] }
      }
      return length
    }
  }

}
