import TarwinIPCKernel
import TarwinMM
import TarwinObject

/// What the ring pins need from the kernel that composes them: its memory
/// serialization. Pins and releases reach one value of this protocol from
/// concurrent threads, so an implementation's synchronization must cover the
/// operations themselves; the composition serialization covers only the
/// memory-manager state inside `body`.
public protocol PortRingMemoryGate {
  /// Run `body` inside the memory composition's serialization and answer
  /// what it answers. Called from `Port.create`'s thread with no lock held,
  /// so it may wait for the serialization and `body` for backing storage.
  func withMemory(_ body: (borrowing MemoryComposition) -> PortRingPin) -> PortRingPin
  /// Run `body` inside the same serialization from the memory worker and
  /// answer how many released pins it drained. The worker may wait for the
  /// serialization; `body` unmaps and settles window translations before it
  /// unpins their frames, exactly as `PortRingPins.drain` specifies.
  func withMemoryDrain(_ body: (borrowing MemoryComposition) -> Int) -> Int
  /// A pin was released and waits for `PortRingPins.drain` in the memory
  /// worker. Any context: it wakes the worker and does nothing else.
  @_semantics("tarwin.context.any") func memoryNeedsDrain()
}

extension PortRingMemoryGate {
  /// Run `body` as one memory-worker drain and carry its exact batch
  /// evidence out through the gate's count-shaped serialization operation.
  /// The operation is synchronous by the protocol's contract, so the local
  /// batch is complete when the count-shaped call returns; no closure or
  /// batch storage escapes the serialization.
  // Invariant: `body` runs inside `withMemoryDrain` exactly once; the local
  // is written only on that serialized edge and read after it.
  @_semantics("tarwin.context.sleepable")
  func withMemoryDrainBatch(
    _ body: (borrowing MemoryComposition) -> PortRingDrainBatch
  ) -> PortRingDrainBatch {
    var batch = PortRingDrainBatch.empty
    _ = withMemoryDrain { memory in
      batch = body(memory)
      return batch.pins
    }
    return batch
  }
}

/// The memory manager's side of a ring-backed port (Tarwin §10.5 rule 1):
/// what a kernel's `PortCallMachine` forwards `pinPortRing` and
/// `unpinPortRing` to.
@safe
public struct MemoryPortRings<Gate: PortRingMemoryGate> {
  public let pins: PortRingPins
  public let gate: Gate

  /// Whether a release is waiting for the memory worker. Any context, as
  /// `PortRingPins.needsDrain`: the kernel's worker-wake edge may poll it,
  /// but must evaluate it again after a drain because releases are
  /// concurrent with the worker.
  public var needsDrain: Bool {
    @_semantics("tarwin.context.any") get { pins.needsDrain }
  }

  @_semantics("tarwin.context.any")
  public init(pins: PortRingPins, gate: Gate) {
    self.pins = pins
    self.gate = gate
  }

  /// `PortCallMachine.pinPortRing`.
  // Invariant: the header is the Memory object the call holds a reference
  // to; only its koid is read.
  @_semantics("tarwin.context.sleepable")
  public func pin(memory: UnsafePointer<ObjectHeader>, offset: UInt64, length: UInt64)
    -> PortRingPin
  {
    let koid = unsafe memory.pointee.koid
    let pins = self.pins
    return gate.withMemory {
      pins.pin(koid: koid, offset: offset, length: length, memory: $0)
    }
  }

  /// `PortCallMachine.unpinPortRing`.
  @_semantics("tarwin.context.any")
  public func unpin(_ pin: UInt64) {
    if pins.release(pin) { gate.memoryNeedsDrain() }
  }

  /// The memory worker's half of `unpin`: drain every released pin inside
  /// the same memory serialization that pinned it. The returned count is
  /// exact evidence for the worker's loop; zero means no release was pending
  /// in the list snapshot the serialization split off. A release can arrive
  /// after the worker observed the list but before this serialization begins,
  /// so callers that need quiescence evaluate `pins.needsDrain` again after
  /// the drain rather than treating zero as a stable snapshot.
  @_semantics("tarwin.context.sleepable")
  public func drain() -> Int {
    gate.withMemoryDrain { memory in pins.drain(memory: memory) }
  }

  /// Drain released pins within `pinLimit` and `pageLimit` in one entry
  /// into the memory serialization; a nonpositive limit enters none and
  /// answers the empty batch with the pin table's current list evidence. The
  /// batch evidence is exact: how many pins and object pages left the kernel
  /// window and whether the released list was still nonempty afterwards.
  /// Entries left by the budgets remain
  /// mapped and pinned, so a worker may stop at its budgets without creating
  /// a use-after-unpin window or losing the release. The first entry of a
  /// nonempty batch can exceed `pageLimit` by itself, exactly as
  /// `PortRingPins.drain` documents, because otherwise that ring could never
  /// drain; every later entry is admitted only within the budget.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public func drainBatch(pinLimit: Int, pageLimit: Int) -> PortRingDrainBatch {
    guard pinLimit > 0, pageLimit > 0 else {
      return PortRingDrainBatch(pins: 0, pages: 0, remaining: pins.needsDrain)
    }
    return gate.withMemoryDrainBatch { memory in
      pins.drain(memory: memory, pinLimit: pinLimit, pageLimit: pageLimit)
    }
  }

  /// `drainBatch(pinLimit:pageLimit:)` bounded only in pins.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public func drainBatch(limit: Int) -> PortRingDrainBatch {
    drainBatch(pinLimit: limit, pageLimit: .max)
  }

  /// One bounded memory-worker pass. The pass drains batches until either
  /// budget is spent or no release is observed, then answers the exact work
  /// done and whether released pins were still pending. It never loops
  /// without a bound: a burst of concurrent port destruction cannot keep the
  /// memory composition's serialization forever merely by adding releases.
  /// `pageBudget` bounds the translation-unmapping work of every entry after
  /// the first of a batch; the one progress-preserving oversized first entry
  /// is explicit in the returned page count.
  ///
  /// A zero budget enters no serialization and performs no drain. A pass can
  /// also split off an empty batch while a release is between its state
  /// compare-exchange and its list push. The release completes the push before
  /// it performs the worker wake, so the worker's ordinary sleep/wake
  /// serialization is the ordering edge that makes a later pass observe it;
  /// `pending` remains only the exact list observation described on
  /// `PortRingDrainPass`, never a proof about that in-progress release.
  @_semantics("tarwin.context.sleepable")
  public func drainPass(pinBudget: Int, pageBudget: Int = .max) -> PortRingDrainPass {
    var pinsDrained = 0
    var pagesDrained = 0
    var batches = 0
    while pinsDrained < pinBudget, pagesDrained < pageBudget, needsDrain {
      let batch = drainBatch(
        pinLimit: pinBudget - pinsDrained, pageLimit: pageBudget - pagesDrained)
      batches += 1
      guard batch.pins != 0 else { break }
      pinsDrained += batch.pins
      pagesDrained += batch.pages
      if !batch.remaining { break }
    }
    return PortRingDrainPass(
      pins: pinsDrained, pages: pagesDrained, batches: batches, pending: needsDrain)
  }
}

/// A ring-memory composition crosses threads by design: ports release their
/// pins wherever they are destroyed while the memory worker drains the same
/// pin table. `PortRingPins` supplies the atomic pin-table discipline and the
/// gate contract above supplies the implementation's own synchronization, so
/// sharing the value carries no additional mutable state.
extension MemoryPortRings: @unchecked Sendable {}
