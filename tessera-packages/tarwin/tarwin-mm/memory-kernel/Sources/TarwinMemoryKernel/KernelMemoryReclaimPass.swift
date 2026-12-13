import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim

// The measured pressure pass wired to the kernel memory space in depth.
// tarwin-mm's legacy `reclaimStep` answers which single mechanism produced
// memory in one step; TarwinMMVirtReclaim's measured pass is the section
// 13.10.3 ladder itself: pass-count aging, exact availability, planning,
// revocation-first rung execution, escalation evidence and the shared-epoch
// recompression/evacuation quantum. This file is the kernel composition of
// that pass over the real object space, translation tables and compressed
// pool, so the pressure thread's one reclaim port is the measured pass
// rather than a mechanism rotation beside it.

/// Pinned ownership the kernel composition supplies for the measured
/// pressure-maintenance pass. Every pointer names storage the caller keeps
/// allocated and initialized for the life of the kernel and reaches through
/// nothing outside the memory owner's serialization, exactly as the pinned
/// backing providers require.
///
/// `directory` is the compressed-pool directory the provider accounting edge
/// (`compressedPoolDirectoryAccounting`) mirrors every pool segment's
/// maintained totals into after mutation; `poolSegment` is the primary
/// segment's record index in the directory and `poolIdentity` its stable
/// `CompressedSegment` identity. When backing providers carry a compressed
/// pool population, the pool access closure resolves the directory's index
/// through that fixed ownership table. Otherwise the legacy one-segment
/// composition admits exactly `poolSegment` after checking `poolIdentity`
/// and refuses any other index rather than aliasing foreign compressed
/// storage. A multi-segment composition must use the population form of
/// `compressedPoolDirectoryAccounting`; the single-identity adapter is exact
/// only for the legacy one-segment composition and otherwise drops every
/// nonprimary segment's absolute totals.
///
/// `state` is the pass's own aging clock and maintenance continuation. It is
/// pinned because epoch ownership and victim continuation span steps, and it
/// is never advanced outside the serialized pass: no caller can inject an
/// aging epoch that would run after availability was already measured.
///
/// `director` must be the same director ownership the composition's fault
/// paths publish translations through. The pass revokes the exact relations
/// publication registered; a director over different share or handoff storage
/// would make reclamation believe translations were gone while consumers
/// still walked them.
///
/// `backingScratch` is per-page backing snapshot storage for the largest
/// volatile object the pass may select, as the virt purge batch requires.
/// `swapFileGovernor` and `extendSwapFile` are the optional TRFS-backed
/// swap-file ownership of decision RC-009: when both are present the swap
/// rung measures occupancy and grows the file before victim conversion;
/// supplying only one is incomplete composition and the pass ignores the
/// pair exactly as the virt contract states. `swapPublisher` is the matching
/// optional backing edge for those governed or fixed files: when present it
/// commits each encrypted frame to durable slot backing before object-owner
/// adoption, replacing only the pinned memory-image write mechanism.
@safe
public struct KernelMemoryReclaimOwnership {
  public let directory: UnsafeMutablePointer<CompressedPoolDirectory>
  public let poolSegment: Int
  public let poolIdentity: UInt64
  public let backingScratch: UnsafeMutableBufferPointer<MemoryBackingIdentity?>
  public let state: UnsafeMutablePointer<VirtPressureMaintenanceState>
  public let director: UnsafePointer<VirtFaultDirector>
  public let swapFileGovernor: UnsafeMutablePointer<SwapFileGovernor>?
  public let extendSwapFile: ((UInt64, UInt64) -> Bool)?
  /// Optional backing-specific publication edge. Nil uses the pinned
  /// memory-image swap frame writer; non-nil must encrypt, authenticate and
  /// durably commit the input frame to its answered slot before returning,
  /// which is the form sector-backed swap files such as TRFS require because
  /// their staging storage is reused by the next frame.
  public let swapPublisher: SwapSlotPublisher?

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while the
  // pass is wired (the initializer's contract). It is kept as given.
  public init(
    directory: UnsafeMutablePointer<CompressedPoolDirectory>,
    poolSegment: Int,
    poolIdentity: UInt64,
    backingScratch: UnsafeMutableBufferPointer<MemoryBackingIdentity?>,
    state: UnsafeMutablePointer<VirtPressureMaintenanceState>,
    director: UnsafePointer<VirtFaultDirector>,
    swapFileGovernor: UnsafeMutablePointer<SwapFileGovernor>? = nil,
    extendSwapFile: ((UInt64, UInt64) -> Bool)? = nil,
    swapPublisher: SwapSlotPublisher? = nil
  ) {
    unsafe self.directory = directory  // Invariant: the storage passed in is the caller's: initialized for its whole count, kept allocated and reached through nothing else while this structure is used.
    self.poolSegment = poolSegment
    self.poolIdentity = poolIdentity
    unsafe self.backingScratch = backingScratch  // Invariant: the storage passed in is the caller's: initialized for its whole count, kept allocated and reached through nothing else while this structure is used.
    unsafe self.state = state  // Invariant: the storage passed in is the caller's: initialized for its whole count, kept allocated and reached through nothing else while this structure is used.
    unsafe self.director = director  // Invariant: the storage passed in is the caller's: initialized for its whole count, kept allocated and reached through nothing else while this structure is used.
    unsafe self.swapFileGovernor = swapFileGovernor  // Invariant: the storage passed in is the caller's: initialized for its whole count, kept allocated and reached through nothing else while this structure is used.
    self.extendSwapFile = extendSwapFile
    unsafe self.swapPublisher = swapPublisher  // Invariant: the storage passed in is the caller's: initialized for its whole count, kept allocated and reached through nothing else while this structure is used.
  }
}

/// The pressure-thread-readable summary of one measured pass, copied out of
/// the virt report so the step's sendable evidence never borrows the
/// serialized pass state. Production counts are pages each rung freed,
/// compressed or wrote out inside the pass's own bounded assignments.
public struct KernelMemoryMeasuredPassReport: Equatable, Sendable {
  /// Whether the pass clock opened an epoch and the pool-wide aging join
  /// ran before availability was measured.
  public let ranAgingEpoch: Bool
  /// The planner's page goal for this pass; zero is an idle pass.
  public let goal: UInt64
  public let purged: UInt64
  public let evicted: UInt64
  public let compressed: UInt64
  public let swapped: UInt64
  /// Free pages measured after the bounded work.
  public let freePagesAfter: UInt64
  /// Whether conversion continuation or victim-shard evacuation continuation
  /// is owed to a later step. Either keeps the pressure thread from resting
  /// because the work is bounded maintenance, not a new deficit.
  public let recompressionContinuationPending: Bool
  public let evacuationContinuationPending: Bool

  public init(
    ranAgingEpoch: Bool, goal: UInt64, purged: UInt64, evicted: UInt64,
    compressed: UInt64, swapped: UInt64, freePagesAfter: UInt64,
    recompressionContinuationPending: Bool, evacuationContinuationPending: Bool
  ) {
    self.ranAgingEpoch = ranAgingEpoch
    self.goal = goal
    self.purged = purged
    self.evicted = evicted
    self.compressed = compressed
    self.swapped = swapped
    self.freePagesAfter = freePagesAfter
    self.recompressionContinuationPending = recompressionContinuationPending
    self.evacuationContinuationPending = evacuationContinuationPending
  }

  /// Total pages the pass produced across every rung.
  public var produced: UInt64 { purged + evicted + compressed + swapped }

  /// The ladder's first productive mechanism in this pass, in the
  /// specification's cost order, or nil when the pass produced nothing.
  /// This is evidence for the pressure service's escalation logic, never a
  /// re-ordering: the pass itself already executed every rung it planned.
  public var firstProductiveMechanism: ReclaimMechanism? {
    if purged != 0 { return .purgeVolatile }
    if evicted != 0 { return .evictCleanFile }
    if compressed != 0 { return .compress }
    if swapped != 0 { return .swap }
    return nil
  }
}

/// Whether the next advance of `clock` at this free-page count opens an
/// aging epoch. `AgingClock` keeps its started bit private, but epoch zero is
/// exact evidence for it: the first advance is the only one that does not use
/// the phase cadence and it raises the epoch to one before returning, so no
/// started clock can still report epoch zero.
private func virtPressurePassOpensAgingEpoch(
  clock: AgingClock, freePages: UInt64, watermarks: ReclaimWatermarks
) -> Bool {
  if clock.epoch == 0 { return true }
  let stride = epochStride(freePages: freePages, watermarks: watermarks)
  return clock.phase == UInt8.max || clock.phase + 1 >= stride
}

extension KernelMemorySpace {
  /// Execute one measured pressure-maintenance pass over this memory space
  /// (Tarwin section 13.10.3, decision RC-023): pass-count aging, exact
  /// availability, the ordered purge/evict/compress/swap ladder with
  /// revocation-first backing transfer through the fault director, and the
  /// shared-epoch recompression/evacuation maintenance quantum, all inside
  /// this space's memory serialization. Compressed-pool accounting is
  /// republished before that serialization ends because the pass executor
  /// mutates pool and object storage directly rather than through the
  /// composition's per-operation publication hooks.
  ///
  /// `ownership` is the composition's pinned pass ownership; its director
  /// must be the one the composition's fault paths publish through.
  /// `watermarks` are the machine's free-page reclaim watermarks the
  /// pass-count aging clock and the planner share. `thresholds` carries the
  /// exact coldness boundaries: resident pages at or below `cold` compress,
  /// compressed blocks at or below `coldest` swap.
  ///
  /// The pass is bounded in every mechanism and never sleeps, allocates or
  /// re-enters the memory owner. Free memory is measured live inside the
  /// serialization both before and after the work, so the escalation
  /// evidence is the memory owner's own count rather than a stale reading
  /// taken outside the lock.
  ///
  /// `collectAgingEvidence` brings processor-walked access bits into the
  /// memory owner. It runs inside this same serialization and only when the
  /// pass clock is about to open an aging epoch: between epochs the scan is
  /// not needed at all, while at an epoch a false answer refuses the pass
  /// before aging, reclamation or maintenance rather than aging hot memory
  /// blind. Because the clock, free-page count, collection and aging share
  /// one serialization, a memory
  /// allocation cannot move the machine across a watermark between the scan
  /// decision and the epoch it feeds.
  ///
  /// Nil means the composition owns no backing, the caller is not a thread
  /// that may sleep, or missing access evidence blocked an aging epoch;
  /// none of those is reclamation exhaustion.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock; `ownership` storage is the caller's for
  // the life of the kernel by its own contract.
  @_semantics("tarwin.context.sleepable")
  public func virtPressureMaintenancePass<T: KernelAddressTranslations>(
    ownership: borrowing KernelMemoryReclaimOwnership,
    watermarks: ReclaimWatermarks,
    swapEnabled: Bool,
    thresholds: ColdnessThresholds,
    collectAgingEvidence: () -> Bool = { true },
    translations: T,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> VirtPressureMaintenanceReport? {
    let report: VirtPressureMaintenanceReport?? = serialized {
      guard let providers = unsafe composition.pointee.backingProviders else { return nil }  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
      let freePages = compositionFreeOrdinaryPages()
      if virtPressurePassOpensAgingEpoch(
        clock: unsafe ownership.state.pointee.clock, freePages: freePages, watermarks: watermarks),  // Invariant: ownership.state is the pinned ownership state of the live composition, alive for the pass.
        !collectAgingEvidence()
      {
        return nil
      }
      let pageSize = UInt64(unsafe composition.pointee.objects.pageSize)  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
      var cursor = VirtTranslationRevocationCursor()
      let executed = unsafe executeVirtPressureMaintenancePass(  // Invariant: every raw pointer passed names composition state alive for the serialized pass, and the pass mutates only through them.
        state: &ownership.state.pointee,
        freePages: freePages,
        watermarks: watermarks,
        swapEnabled: swapEnabled,
        space: unsafe composition.pointee.objects,  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
        directory: &ownership.directory.pointee,
        thresholds: thresholds,
        frameScratch: providers.frameScratch,
        compressedScratch: providers.compressedScratch,
        nonceScratch: providers.nonceScratch,
        table: &providers.matchTable.pointee,
        ledger: &providers.swapLedger.pointee,
        key: providers.swapKey.pointee,
        swapOutput: providers.swapOutput,
        purgePool: &providers.compressedPool.pointee,
        purgePoolSegment: ownership.poolSegment,
        backingScratch: ownership.backingScratch,
        unpinFilePage: providers.unpinFilePage,
        withPoolSegment: { index, body in
          // The directory's choice is only an index; ownership is the
          // composition's pinned population table. Multi-segment wiring
          // resolves that index to exactly the segment whose identity will
          // issue and later validate the compressed blocks. Legacy wiring
          // keeps the original single segment and rejects every other index
          // rather than aliasing storage the composition does not own.
          if let population = providers.compressedPools,
            let segment = unsafe population.pool(atDirectoryIndex: index)
          {
            unsafe body(&segment.pointee)  // Invariant: population lookup returns composition-pinned segment storage alive for the serialized pass.
            return true
          }
          guard index == ownership.poolSegment,
            unsafe providers.compressedPool.pointee.identity == ownership.poolIdentity  // Invariant: the compressed pool is composition-pinned storage, alive for the kernel lifetime; the identity and body access its live words.
          else { return false }
          unsafe body(&providers.compressedPool.pointee)  // Invariant: the compressed pool is composition-pinned storage, alive for the kernel lifetime; the identity and body access its live words.
          return true
        },
        director: ownership.director.pointee,
        revocationCursor: &cursor,
        invalidate: { entry in
          switch entry.consumer.kind {
          case .cpu:
            guard let slot = slot(ofAddressSpace: entry.consumer.addressSpace) else { return false }
            // Reclamation removes the whole translation. Consume any exact
            // write evidence first; dropping the leaf cannot carry that fact
            // onward to the object whose backing is being compressed, swapped
            // or evicted.
            guard translations.consumeDirtyEvidence(
              slot: slot, base: entry.virtualAddress, size: pageSize,
              objects: unsafe composition.pointee.objects, addressSpace: spaces[slot])  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
            else {
              syncTranslationTableMemory(slot: slot, translations: translations)
              return false
            }
            let done = translations.remove(
              slot: slot, base: entry.virtualAddress, size: pageSize)
            syncTranslationTableMemory(slot: slot, translations: translations)
            return done
          case .devicePageRequest, .deviceTranslatedAccess:
            return invalidateDevice(
              entry.consumer.device, entry.consumer.pasid,
              entry.virtualAddress, pageSize)
          }
        },
        recompressionWorkspace: &providers.zstdWorkspace.pointee,
        swapFileGovernor: ownership.swapFileGovernor,
        extendSwapFile: ownership.extendSwapFile,
        swapPublisher: ownership.swapPublisher,
        compressedPools: providers.compressedPools,
        measureFreePages: { compositionFreeOrdinaryPages() })
      // The pass executor mutates the pool and object space directly. Its
      // compression, purge and swap mechanisms cannot use the composition
      // methods whose deferred accounting hook would publish the result, so
      // publish the exact maintained totals before this same memory-owner
      // serialization ends.
      unsafe composition.pointee.republishCompressedPoolAccounting()  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
      return executed
    }
    return report ?? nil
  }

  /// Free ordinary pages of the object space, inside `serialized`. Kept as a
  /// method rather than a closure body so the pass's measure edge captures
  /// only the borrowing self, never the noncopyable composition value.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.any")
  private func compositionFreeOrdinaryPages() -> UInt64 {
    unsafe UInt64(composition.pointee.objects.freeOrdinaryPages())
  }
}
