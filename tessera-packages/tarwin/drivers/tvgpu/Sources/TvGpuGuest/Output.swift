/// Trusted description of one compositor-owned output mode. The mode number
/// is the compositor's exact mode identity, not a connector property or a
/// client-supplied value. Version 1 presentation uses the same dimension
/// bound as its surfaces; refresh, timings and connector policy remain outside
/// the paravirtual pixel contract.
public struct TvGpuOutputMode: Equatable, Sendable {
  public let identity: UInt64
  public let width: UInt32
  public let height: UInt32

  public init?(identity: UInt64, width: UInt32, height: UInt32) {
    guard identity != 0, width != 0, height != 0, width <= 16_384, height <= 16_384
    else { return nil }
    self.identity = identity
    self.width = width
    self.height = height
  }
}

/// Caller-owned fixed registration for one private backbuffer slot. The
/// backing identity names the compositor-owned texture or memory object for
/// one output generation; it is never sent to a client as authority. Slot
/// links and state are output-manager private.
public struct TvGpuOutputBackbuffer {
  var backing: UInt64 = 0
  fileprivate var assignedGeneration: UInt64 = 0
  fileprivate var assignedMode: TvGpuOutputMode?
  fileprivate var acquisition: UInt64 = 0
  fileprivate var state: UInt8 = 0

  public init() {}

  fileprivate var pristine: Bool {
    backing == 0 && assignedGeneration == 0 && assignedMode == nil
      && acquisition == 0 && state == 0
  }
}

/// Exact one-use ownership evidence for an acquired backbuffer. This proof is
/// compositor-local transport between the output manager and the compositor's
/// frame builder; it is not a wire capability and cannot survive reuse of the
/// slot because the acquisition number changes.
public struct TvGpuOutputBackbufferProof: Equatable, Sendable {
  public let compositor: UInt64
  public let slot: Int
  public let backing: UInt64
  public let outputGeneration: UInt64
  public let acquisition: UInt64
  public let mode: TvGpuOutputMode

  fileprivate init(
    compositor: UInt64, slot: Int, backing: UInt64, outputGeneration: UInt64,
    acquisition: UInt64, mode: TvGpuOutputMode
  ) {
    self.compositor = compositor
    self.slot = slot
    self.backing = backing
    self.outputGeneration = outputGeneration
    self.acquisition = acquisition
    self.mode = mode
  }
}

private let tvGpuOutputFree: UInt8 = 0
private let tvGpuOutputAcquired: UInt8 = 1
private let tvGpuOutputCopyComplete: UInt8 = 2
private let tvGpuOutputScanning: UInt8 = 3

/// Serialized owner of one display output's private backbuffer pool.
///
/// The manager enforces the ownership order required by MosaicDisplay: a
/// backbuffer is acquired only while it is not scanned out, copy completion is
/// distinct from scanout latch, a successful latch atomically retires the
/// replaced scanout use, and a mode-change generation cannot be latched by a
/// backbuffer acquired for the old generation. The platform still owns the
/// physical or paravirtual scanout latch itself; `latch` is called only when
/// that trusted latch operation is known atomic, and `releaseScanout` only
/// when unplug or output removal has drained the remaining scanout reference.
///
/// All operations are direct-index or fixed-metadata updates. Registration is
/// the only operation that checks the caller-selected pool for a duplicate
/// backing; it is pool setup, not a frame operation. No output generation or
/// completed frame history is scanned or retained.
public struct TvGpuOutput: ~Copyable {
  public let compositor: UInt64
  public private(set) var mode: TvGpuOutputMode
  public private(set) var generation: UInt64
  private let slots: UnsafeMutableBufferPointer<TvGpuOutputBackbuffer>
  private var scanningSlot: Int = -1
  public private(set) var inputMapLive = false
  public private(set) var removed = false

  /// `generation` is trusted nonzero generation state supplied by the
  /// compositor owner. It must not repeat across a restart that reuses the
  /// same compositor identity; the pool cannot derive that continuity from
  /// caller-owned storage without mistaking dirty bytes for valid state.
  public init?(
    compositor: UInt64, mode: TvGpuOutputMode, generation initialGeneration: UInt64,
    storage: UnsafeMutableBufferPointer<TvGpuOutputBackbuffer>
  ) {
    guard compositor != 0, initialGeneration != 0, !storage.isEmpty else { return nil }
    for slot in storage where !slot.pristine { return nil }
    self.compositor = compositor
    self.mode = mode
    generation = initialGeneration
    slots = storage
  }

  /// Register a distinct private backing object for the current output
  /// generation. Initial registration and re-registration after a mode change
  /// both require an empty, drained slot. Registration never makes backing
  /// writable by the compositor; only `acquire` does.
  public mutating func register(slot index: Int, backing: UInt64) -> Bool {
    guard !removed, backing != 0, slots.indices.contains(index),
      slots[index].backing == 0, slots[index].state == tvGpuOutputFree
    else { return false }
    for slot in slots where slot.backing == backing { return false }
    slots[index].backing = backing
    slots[index].assignedGeneration = generation
    slots[index].assignedMode = mode
    // The acquisition nonce is slot-generation history and is deliberately
    // not reset by unregister/register cycles; resetting it could resurrect a
    // copied proof from an earlier use of the same backing and slot.
    slots[index].state = tvGpuOutputFree
    return true
  }

  /// Remove a free backing registration after positive drain evidence. A
  /// scanned, acquired or copy-complete slot cannot be unregistered, and a
  /// false drain answer changes nothing. This is registration teardown, not
  /// the per-frame release path.
  public mutating func unregister(
    slot index: Int, backing: UInt64, referencesDrained: Bool
  ) -> Bool {
    guard referencesDrained, slots.indices.contains(index),
      slots[index].backing == backing, slots[index].state == tvGpuOutputFree,
      scanningSlot != index
    else { return false }
    slots[index].backing = 0
    slots[index].assignedGeneration = 0
    slots[index].assignedMode = nil
    return true
  }

  private func proofMatches(_ proof: TvGpuOutputBackbufferProof, _ index: Int) -> Bool {
    proof.compositor == compositor && slots.indices.contains(index) && proof.slot == index
      && slots[index].backing == proof.backing
      && slots[index].assignedGeneration == proof.outputGeneration
      && slots[index].assignedMode == proof.mode
      && slots[index].acquisition == proof.acquisition
  }

  /// Acquire one registered, non-scanning backbuffer for the live generation.
  /// The returned acquisition number makes every prior proof for the same slot
  /// stale, including one copied before failure or generation retirement.
  public mutating func acquire(slot index: Int, backing: UInt64)
    -> TvGpuOutputBackbufferProof?
  {
    guard !removed, slots.indices.contains(index),
      slots[index].backing == backing,
      slots[index].assignedGeneration == generation,
      slots[index].state == tvGpuOutputFree,
      slots[index].acquisition != .max
    else { return nil }
    slots[index].acquisition += 1
    slots[index].state = tvGpuOutputAcquired
    return TvGpuOutputBackbufferProof(
      compositor: compositor, slot: index, backing: backing,
      outputGeneration: generation, acquisition: slots[index].acquisition, mode: mode)
  }

  /// Mark the compositor copy into this backbuffer complete. Completion means
  /// the copy into scanout storage finished; it is deliberately not scanout
  /// latch and does not make the frame's input map live.
  public mutating func completeCopy(_ proof: TvGpuOutputBackbufferProof) -> Bool {
    guard proofMatches(proof, proof.slot), slots[proof.slot].state == tvGpuOutputAcquired
    else { return false }
    slots[proof.slot].state = tvGpuOutputCopyComplete
    return true
  }

  /// Release an acquired or copy-complete backbuffer that will not be
  /// latched. The caller supplies positive evidence that GPU, CPU and scanout
  /// references to the backing are gone. Without that evidence the slot stays
  /// unusable rather than letting a later frame overwrite uncertain backing.
  public mutating func releaseUnlatched(
    _ proof: TvGpuOutputBackbufferProof, referencesDrained: Bool
  ) -> Bool {
    guard referencesDrained, proofMatches(proof, proof.slot),
      slots[proof.slot].state == tvGpuOutputAcquired
        || slots[proof.slot].state == tvGpuOutputCopyComplete
    else { return false }
    slots[proof.slot].state = tvGpuOutputFree
    return true
  }

  /// Atomically latch this completed backbuffer as the visible scanout image.
  /// The trusted platform latch replaces at most one prior scanout use. That
  /// replaced use ends at the same instant and its slot becomes writable only
  /// then; no frame can overwrite backing while it remains scanned. An old
  /// output generation can finish draining but can never become the new input
  /// map after a mode change.
  public mutating func latch(_ proof: TvGpuOutputBackbufferProof) -> Bool {
    guard !removed, proofMatches(proof, proof.slot),
      proof.outputGeneration == generation,
      slots[proof.slot].state == tvGpuOutputCopyComplete
    else { return false }
    if scanningSlot >= 0, scanningSlot != proof.slot {
      slots[scanningSlot].state = tvGpuOutputFree
    }
    slots[proof.slot].state = tvGpuOutputScanning
    scanningSlot = proof.slot
    inputMapLive = true
    return true
  }

  /// The backing currently used for scanout, when one is latched. This is
  /// diagnostic compositor state, not authority for another frame.
  public var scanningBacking: UInt64? {
    guard scanningSlot >= 0, slots[scanningSlot].state == tvGpuOutputScanning
    else { return nil }
    return slots[scanningSlot].backing
  }

  /// Hot unplug, output removal before replacement, or a scanout path going
  /// dark calls this after the platform reports the final scanout reference
  /// drained. The backing registration remains owned by the pool, but the
  /// input map is immediately dead because no latched output remains.
  public mutating func releaseScanout() -> Bool {
    guard scanningSlot >= 0, slots[scanningSlot].state == tvGpuOutputScanning
    else { return false }
    slots[scanningSlot].state = tvGpuOutputFree
    scanningSlot = -1
    inputMapLive = false
    return true
  }

  /// Mode changes and compositor restart retire the current output generation
  /// and its input map without overwriting in-flight ownership state. Old
  /// acquired/copy-complete slots may drain exactly once, but cannot latch or
  /// be acquired again; old scanout remains busy until replacement or explicit
  /// scanout drain. Returns the new nonzero generation, or nil if the
  /// monotonic generation would wrap.
  public mutating func retireGeneration(for newMode: TvGpuOutputMode) -> UInt64? {
    guard !removed, generation != .max else { return nil }
    generation += 1
    mode = newMode
    inputMapLive = false
    return generation
  }

  /// Terminal compositor/output removal. Existing scanout ownership must
  /// still drain through `releaseScanout`, but no new acquisition, latch or
  /// registration is possible even after that drain.
  public mutating func remove() {
    removed = true
    inputMapLive = false
  }
}
