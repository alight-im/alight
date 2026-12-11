import Synchronization

/// Result of an unconditional epoch-protected word publication.
public enum EpochPublicationResult: Equatable, Sendable {
  /// The new word was published. `previous` is the word that became
  /// unreachable to new readers in the same serialized writer edge; when it
  /// was nonzero its retirement node has been queued with the reclaimer.
  case published(previous: UInt64)
  /// The desired word was already current. Nothing was published and nothing
  /// was retired, because retiring the live word would reclaim storage still
  /// reachable by every new reader.
  case unchanged
  /// The current nonzero word had no retirement node. The publication edge
  /// was not performed, so the current word and all reclamation ownership are
  /// unchanged.
  case retirementUnavailable
}

/// Result of a conditional epoch-protected word publication.
public enum EpochConditionalPublicationResult: Equatable, Sendable {
  /// The expected word was current and the replacement was published. Its
  /// nonzero predecessor was queued for epoch reclamation.
  case published(previous: UInt64)
  /// The writer gate found a word other than the caller's expectation. No
  /// publication or retirement happened. `current` is that exact serialized
  /// word, not a later unlocked sample.
  case notCurrent(current: UInt64)
  /// The expectation matched, but the replacement was the same word. Nothing
  /// was published or retired.
  case unchanged
  /// The expectation matched, but the current nonzero word had no retirement
  /// node. The publication edge was not performed.
  case retirementUnavailable
}

/// One word-sized, epoch-protected publication cell.
///
/// The cell is the synchronization edge for a read-mostly object reference,
/// table-entry pointer, index/generation pair or other word-sized capability
/// representation. Zero is the empty value and carries no storage. Nonzero
/// words name caller-owned storage whose intrusive `EpochRetired` link can be
/// supplied when that word is replaced. Writers are serialized by the cell's
/// fixed gate; readers take no gate and enter the supplying reclaimer's epoch
/// domain around the load and every use of storage the word names.
///
/// Publication ordering is deliberate: initialize or otherwise prepare the
/// new storage, then publish its word with a release edge. Readers load it
/// with acquire ordering inside `withRead`. Once a replacement is visible,
/// the old word is unreachable to new readers and may be retired. Retirement
/// occurs after the writer gate is released rather than inside it; the delay
/// cannot make reclamation early, because the grace period starts only when
/// retirement is queued. It also keeps the publication writer edge and the
/// reclaimer chain edge independent for lock ordering. State-moving forms
/// accept one caller-shaped relaxation hint and forward it to both independent
/// gates; it shapes only lost short-gate retries, never epoch waiting, reader
/// access, retirement-node lookup or reclaim handback.
///
/// The same `EpochReclaimer` must be supplied to every operation on one cell.
/// The primitive cannot own a noncopyable reclaimer reference; compositions
/// normally place the cell beside the reclaimer in one owner so that coupling
/// is structural. Retirement-node lookup runs while the writer gate is held,
/// so it must be bounded, non-sleeping, non-faulting and non-allocating.
// Invariant: retirement-node pointers are capabilities transferred unchanged
// from the owning caller to `EpochReclaimer`; this type never dereferences
// them, and the reclaimer's own boundary owns every link access. The caller
// promises that a successful lookup names the predecessor's embedded live
// retirement node and that the node is exclusively transferrable.
@safe
public struct KernelEpochPublication: ~Copyable, Sendable {
  private let current = Atomic<UInt64>(0)
  private let writerGate = KernelSpinLock(class: .epochReclaim)

  /// Initialize an empty or already populated cell. Use zero for empty. An
  /// initial nonzero word is adoption evidence only: this initializer cannot
  /// know its retirement node and does not retire anything.
  @_semantics("tarwin.context.any")
  public init(initial: UInt64 = 0) {
    current.store(initial, ordering: .releasing)
  }

  /// Load the publication inside the epoch that protects its storage. The
  /// body must copy out every word it needs and must not access the named
  /// storage after the scope ends. Returning the word itself is permitted as
  /// evidence, but does not extend the storage lifetime beyond the epoch.
  @_semantics("tarwin.context.any")
  public borrowing func withRead<R: ~Copyable>(
    in reclaimer: borrowing EpochReclaimer,
    slot: Int,
    _ body: (UInt64) -> R
  ) -> R {
    reclaimer.domain.withRead(slot: slot) {
      body(current.load(ordering: .acquiring))
    }
  }

  /// Instantaneous diagnostic word. This is intentionally not a lifetime
  /// pin: storage named by a nonzero value may already have been replaced and
  /// retired. Use `withRead` for access.
  @_semantics("tarwin.context.any")
  public borrowing func diagnosticValue() -> UInt64 {
    current.load(ordering: .relaxed)
  }

  /// Internal writer-edge preparation. Keeping this separate from the public
  /// conditional result means unconditional publication has no impossible
  /// `.notCurrent` case to erase or reinterpret.
  @safe
  private enum PublicationPreparation {
    case publish(previous: UInt64, retire: UnsafeMutablePointer<EpochRetired>?)
    case notCurrent(current: UInt64)
    case unchanged
    case retirementUnavailable
  }

  /// Shared serialized writer edge. The caller holds `writerGate`; the result
  /// describes whether a replacement must be published and whether the old
  /// nonzero word has a retirement node.
  @_semantics("tarwin.context.any")
  private borrowing func preparePublication(
    value: UInt64,
    expect: UInt64?,
    retirementNode: (UInt64) -> UnsafeMutablePointer<EpochRetired>?
  ) -> PublicationPreparation {
    let previous = current.load(ordering: .relaxed)
    if let expect, previous != expect {
      return .notCurrent(current: previous)
    }
    if previous == value {
      return .unchanged
    }
    var retired: UnsafeMutablePointer<EpochRetired>?
    if previous != 0 {
      guard let node = unsafe retirementNode(previous) else {
        return .retirementUnavailable
      }
      unsafe retired = node
    }
    current.store(value, ordering: .releasing)
    return unsafe PublicationPreparation.publish(previous: previous, retire: retired)
  }

  /// Publish `value` unconditionally. If the replaced nonzero word has a
  /// retirement node, that node is queued with `reclaimer` after the release
  /// publication and after the writer gate is released. `pause` shapes only
  /// contention on the writer and reclamation gates. Returning
  /// `.retirementUnavailable` means the cell still contains its exact prior
  /// word: validation is performed before mutation, so failure is atomic.
  ///
  /// `retirementNode` is consulted only for the exact nonzero predecessor and
  /// only inside the serialized writer edge. It must return the intrusive
  /// link embedded in that predecessor's storage. The reclaimer owns the node
  /// after a successful publication until `advance` hands it back.
  @_semantics("tarwin.context.any")
  public borrowing func publish(
    pause: () -> Void = {},
    in reclaimer: borrowing EpochReclaimer,
    value: UInt64,
    retirementNode: (UInt64) -> UnsafeMutablePointer<EpochRetired>?
  ) -> EpochPublicationResult {
    writerGate.lock(pause: pause)
    let prepared = unsafe preparePublication(value: value, expect: nil, retirementNode: retirementNode)
    writerGate.unlock()
    switch prepared {
    case .publish(let previous, let retire):
      if let node = unsafe retire { unsafe reclaimer.retire(node, pause: pause) }
      return .published(previous: previous)
    case .unchanged:
      return .unchanged
    case .retirementUnavailable, .notCurrent:
      // Unconditional publication cannot produce conditional evidence.
      return .retirementUnavailable
    }
  }

  /// Publish `value` only when `expected` is still the serialized current
  /// word. This is the exact removal/replacement form for compositions whose
  /// writer has already observed a value inside an epoch: a concurrent writer
  /// cannot be hidden between that observation and this mutation because all
  /// writers serialize on the same gate.
  @_semantics("tarwin.context.any")
  public borrowing func publishIfCurrent(
    pause: () -> Void = {},
    in reclaimer: borrowing EpochReclaimer,
    expected: UInt64,
    value: UInt64,
    retirementNode: (UInt64) -> UnsafeMutablePointer<EpochRetired>?
  ) -> EpochConditionalPublicationResult {
    writerGate.lock(pause: pause)
    let prepared = unsafe preparePublication(
      value: value, expect: expected, retirementNode: retirementNode)
    writerGate.unlock()
    switch prepared {
    case .publish(let previous, let retire):
      if let node = unsafe retire { unsafe reclaimer.retire(node, pause: pause) }
      return .published(previous: previous)
    case .notCurrent(let current):
      return .notCurrent(current: current)
    case .unchanged:
      return .unchanged
    case .retirementUnavailable:
      return .retirementUnavailable
    }
  }

  /// Interrupt-safe unconditional publication. The writer gate uses the
  /// caller's exact mask/restore pair. Retirement is a separate masked
  /// reclaimer edge after publication; keeping the first mask across both
  /// would invent a nesting contract between two independently useful
  /// reclamation critical sections without improving safety.
  @_semantics("tarwin.context.any")
  public borrowing func publishInterrupts(
    pause: () -> Void = {},
    in reclaimer: borrowing EpochReclaimer,
    value: UInt64,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    retirementNode: (UInt64) -> UnsafeMutablePointer<EpochRetired>?
  ) -> EpochPublicationResult {
    let ticket = writerGate.lockInterrupts(mask: mask, pause: pause)
    let prepared = unsafe preparePublication(value: value, expect: nil, retirementNode: retirementNode)
    writerGate.unlockInterrupts(ticket, restore: restore)
    switch prepared {
    case .publish(let previous, let retire):
      if let node = unsafe retire {
        unsafe reclaimer.retireInterrupts(node, pause: pause, mask: mask, restore: restore)
      }
      return .published(previous: previous)
    case .unchanged:
      return .unchanged
    case .retirementUnavailable, .notCurrent:
      return .retirementUnavailable
    }
  }

  /// Interrupt-safe conditional publication, with the same exact serialized
  /// expectation and atomic failure behavior as `publishIfCurrent`.
  @_semantics("tarwin.context.any")
  public borrowing func publishIfCurrentInterrupts(
    pause: () -> Void = {},
    in reclaimer: borrowing EpochReclaimer,
    expected: UInt64,
    value: UInt64,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    retirementNode: (UInt64) -> UnsafeMutablePointer<EpochRetired>?
  ) -> EpochConditionalPublicationResult {
    let ticket = writerGate.lockInterrupts(mask: mask, pause: pause)
    let prepared = unsafe preparePublication(
      value: value, expect: expected, retirementNode: retirementNode)
    writerGate.unlockInterrupts(ticket, restore: restore)
    switch prepared {
    case .publish(let previous, let retire):
      if let node = unsafe retire {
        unsafe reclaimer.retireInterrupts(node, pause: pause, mask: mask, restore: restore)
      }
      return .published(previous: previous)
    case .notCurrent(let current):
      return .notCurrent(current: current)
    case .unchanged:
      return .unchanged
    case .retirementUnavailable:
      return .retirementUnavailable
    }
  }
}
