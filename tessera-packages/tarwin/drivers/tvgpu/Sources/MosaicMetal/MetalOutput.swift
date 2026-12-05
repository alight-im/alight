#if canImport(Metal)
  import Metal
  import TvGpuGuest

  /// Exact one-use ownership evidence for an acquired hosted Metal
  /// backbuffer. The acquisition number makes every prior proof for the same
  /// slot stale, including one copied before failure or generation
  /// retirement. This proof is compositor-local transport between the output
  /// manager and the frame builder, never wire authority.
  public struct MosaicMetalOutputProof: Equatable {
    public let compositor: UInt64
    public let slot: Int
    public let backing: UInt64
    public let outputGeneration: UInt64
    public let acquisition: UInt64
    public let mode: TvGpuOutputMode
  }

  private let mosaicMetalOutputFree: UInt8 = 0
  private let mosaicMetalOutputAcquired: UInt8 = 1
  private let mosaicMetalOutputCopyComplete: UInt8 = 2
  private let mosaicMetalOutputScanning: UInt8 = 3

  /// Serialized compositor owner of one hosted output's private Metal
  /// backbuffer pool. This is the hosted-Metal binding of the portable
  /// output-generation contract: acquisition excludes scanout, copy
  /// completion is distinct from latch, a successful atomic latch retires the
  /// replaced scanout use at the same instant, and a retired generation can
  /// drain but never latch or acquire again. The trusted host scanout latch
  /// itself remains platform evidence; `latch` is called only when that
  /// operation is known atomic, and `releaseScanout` only after the platform
  /// reports the final scanout reference drained. No frame history is scanned
  /// or retained: every frame operation is direct-indexed by slot.
  public final class MosaicMetalOutput {
    public let compositor: UInt64
    public private(set) var mode: TvGpuOutputMode
    public private(set) var generation: UInt64
    public private(set) var inputMapLive = false
    public private(set) var removed = false

    private struct Slot {
      var backing: UInt64 = 0
      var texture: (any MTLTexture)?
      var assignedGeneration: UInt64 = 0
      var assignedMode: TvGpuOutputMode?
      var acquisition: UInt64 = 0
      var state: UInt8 = mosaicMetalOutputFree
      var composition: MosaicComposition?
    }

    private var slots: [Slot]
    private var scanningSlot = -1

    /// `generation` is trusted nonzero generation state supplied by the
    /// compositor owner; it must not repeat across a restart that reuses the
    /// same compositor identity. `poolSize` fixes the slot count for the
    /// output's lifetime.
    public init?(
      compositor: UInt64, mode: TvGpuOutputMode, generation: UInt64, poolSize: Int
    ) {
      guard compositor != 0, generation != 0, poolSize > 0, poolSize <= 8
      else { return nil }
      self.compositor = compositor
      self.mode = mode
      self.generation = generation
      slots = [Slot](repeating: Slot(), count: poolSize)
    }

    private func compatible(_ texture: any MTLTexture) -> Bool {
      texture.pixelFormat == .bgra8Unorm && texture.textureType == .type2D
        && !texture.isFramebufferOnly && texture.storageMode != .memoryless
        && texture.usage.contains(.renderTarget)
        && texture.width == Int(mode.width) && texture.height == Int(mode.height)
    }

    /// Register a distinct private backing texture for the current output
    /// generation. The texture must exactly match the live mode's extent and
    /// the composition backbuffer rules so a later `MosaicComposition.begin`
    /// cannot fail for backing-shape reasons. Neither the backing identity
    /// nor the texture object may alias another live registration: a scanned
    /// or copying backing can never become a second slot's target.
    @discardableResult
    public func register(slot index: Int, backing: UInt64, texture: any MTLTexture) -> Bool {
      guard !removed, backing != 0, slots.indices.contains(index),
        slots[index].backing == 0, slots[index].state == mosaicMetalOutputFree,
        compatible(texture)
      else { return false }
      for slot in slots {
        if slot.backing == backing { return false }
        if let other = slot.texture, other === texture { return false }
      }
      slots[index].backing = backing
      slots[index].texture = texture
      slots[index].assignedGeneration = generation
      slots[index].assignedMode = mode
      slots[index].state = mosaicMetalOutputFree
      return true
    }

    /// Remove a free backing registration after positive drain evidence. A
    /// scanned, acquired or copy-complete slot cannot be unregistered, and a
    /// false drain answer changes nothing.
    @discardableResult
    public func unregister(slot index: Int, backing: UInt64, referencesDrained: Bool) -> Bool {
      guard referencesDrained, slots.indices.contains(index),
        slots[index].backing == backing, slots[index].state == mosaicMetalOutputFree,
        scanningSlot != index
      else { return false }
      slots[index].backing = 0
      slots[index].texture = nil
      slots[index].assignedGeneration = 0
      slots[index].assignedMode = nil
      return true
    }

    private func proofMatches(_ proof: MosaicMetalOutputProof) -> Bool {
      guard proof.compositor == compositor, slots.indices.contains(proof.slot)
      else { return false }
      let slot = slots[proof.slot]
      return slot.backing == proof.backing && slot.assignedGeneration == proof.outputGeneration
        && slot.assignedMode == proof.mode && slot.acquisition == proof.acquisition
    }

    /// Acquire one registered, non-scanning backbuffer of the live
    /// generation. The returned proof's acquisition number is never reset by
    /// unregister/register cycles, so a copied proof cannot survive reuse of
    /// the slot.
    public func acquire(slot index: Int, backing: UInt64) -> MosaicMetalOutputProof? {
      guard !removed, slots.indices.contains(index),
        slots[index].backing == backing,
        slots[index].assignedGeneration == generation,
        slots[index].state == mosaicMetalOutputFree,
        slots[index].acquisition != .max
      else { return nil }
      slots[index].acquisition += 1
      slots[index].state = mosaicMetalOutputAcquired
      return MosaicMetalOutputProof(
        compositor: compositor, slot: index, backing: backing,
        outputGeneration: generation, acquisition: slots[index].acquisition, mode: mode)
    }

    /// Begin the compositor copy into an acquired backbuffer. Admission
    /// failure submits nothing and leaves the acquisition alive for retry or
    /// exact drain; the composition is bound to the slot only while its copy
    /// is in flight or latched.
    public func beginComposition(
      _ proof: MosaicMetalOutputProof, queue: any MTLCommandQueue, layers: [MosaicLayer]
    ) -> MosaicComposition? {
      guard proofMatches(proof), slots[proof.slot].state == mosaicMetalOutputAcquired,
        slots[proof.slot].composition == nil, let target = slots[proof.slot].texture,
        let composition = MosaicComposition.begin(
          by: compositor, backbuffer: target, queue: queue, layers: layers)
      else { return nil }
      slots[proof.slot].composition = composition
      return composition
    }

    /// Drive one in-flight composition toward copy completion. nil means the
    /// copy has not finished; a returned receipt array is the exact GPU
    /// completion evidence and transitions the slot to copy-complete unless
    /// the copy failed. A failed copy leaves the slot acquired: the backing's
    /// state is uncertain, so reuse still requires positive drain evidence
    /// through `releaseUnlatched` rather than silent overwrite.
    public func poll(_ proof: MosaicMetalOutputProof) -> [MosaicReceipt]? {
      guard proofMatches(proof), slots[proof.slot].state == mosaicMetalOutputAcquired,
        let composition = slots[proof.slot].composition,
        let receipts = composition.collect()
      else { return nil }
      if !composition.copyFailed {
        slots[proof.slot].state = mosaicMetalOutputCopyComplete
      }
      return receipts
    }

    /// Release an acquired or copy-complete backbuffer that will not be
    /// latched. Positive drain evidence is required: without it the slot
    /// stays busy rather than letting a later frame overwrite uncertain
    /// backing. A live composition is retired with the release.
    @discardableResult
    public func releaseUnlatched(
      _ proof: MosaicMetalOutputProof, referencesDrained: Bool
    ) -> Bool {
      guard referencesDrained, proofMatches(proof),
        slots[proof.slot].state == mosaicMetalOutputAcquired
          || slots[proof.slot].state == mosaicMetalOutputCopyComplete
      else { return false }
      slots[proof.slot].composition?.retire()
      slots[proof.slot].composition = nil
      slots[proof.slot].state = mosaicMetalOutputFree
      return true
    }

    /// Atomically latch this completed backbuffer as the visible scanout
    /// image. The replaced scanout use ends at the same instant: its slot
    /// becomes writable only then, its hit map dies with the replacement, and
    /// the new composition's input map becomes live in the same operation.
    /// An old output generation can finish draining but can never latch.
    @discardableResult
    public func latch(_ proof: MosaicMetalOutputProof) -> Bool {
      guard !removed, proofMatches(proof), proof.outputGeneration == generation,
        slots[proof.slot].state == mosaicMetalOutputCopyComplete,
        let composition = slots[proof.slot].composition,
        composition.latch(by: compositor)
      else { return false }
      if scanningSlot >= 0, scanningSlot != proof.slot {
        slots[scanningSlot].composition?.retire()
        slots[scanningSlot].composition = nil
        slots[scanningSlot].state = mosaicMetalOutputFree
      }
      slots[proof.slot].state = mosaicMetalOutputScanning
      scanningSlot = proof.slot
      inputMapLive = true
      return true
    }

    /// The backing currently used for scanout, when one is latched.
    public var scanningBacking: UInt64? {
      guard scanningSlot >= 0, slots[scanningSlot].state == mosaicMetalOutputScanning
      else { return nil }
      return slots[scanningSlot].backing
    }

    /// Input hit-test against the latched generation's composition. Input
    /// originates at the trusted seat router, which must check live surface
    /// and input grants again before delivery; this map is geometry, not
    /// authority.
    public func hit(x: UInt32, y: UInt32) -> MosaicHit? {
      guard inputMapLive, !removed, scanningSlot >= 0,
        slots[scanningSlot].state == mosaicMetalOutputScanning
      else { return nil }
      return slots[scanningSlot].composition?.hit(x: x, y: y)
    }

    /// Hot unplug or output removal calls this after the platform reports
    /// the final scanout reference drained. The registration remains owned by
    /// the pool, but the input map is immediately dead.
    @discardableResult
    public func releaseScanout() -> Bool {
      guard scanningSlot >= 0, slots[scanningSlot].state == mosaicMetalOutputScanning
      else { return false }
      slots[scanningSlot].composition?.retire()
      slots[scanningSlot].composition = nil
      slots[scanningSlot].state = mosaicMetalOutputFree
      scanningSlot = -1
      inputMapLive = false
      return true
    }

    /// Mode changes and compositor restart retire the current generation and
    /// its input map without overwriting in-flight ownership state. Returns
    /// the new nonzero generation, or nil if the monotonic generation would
    /// wrap.
    @discardableResult
    public func retireGeneration(for newMode: TvGpuOutputMode) -> UInt64? {
      guard !removed, generation != .max else { return nil }
      generation += 1
      mode = newMode
      inputMapLive = false
      return generation
    }

    /// Terminal compositor/output removal. Scanout ownership must still
    /// drain through `releaseScanout`, but no new acquisition, latch or
    /// registration is possible even after that drain.
    public func remove() {
      removed = true
      inputMapLive = false
    }
  }
#endif
