/// Result of one bounded background-compaction step. `noCandidate` is idle
/// work, not failure: no compressed block is both cold enough and still in
/// the reclaim-path LZ4 representation. `failed` means a selected candidate
/// could not be recompressed atomically; its original compressed backing is
/// unchanged.
public enum BackgroundCompactionOutcome: UInt8, Equatable, Sendable {
  case noComposition = 0
  case noCandidate = 1
  case recompressed = 2
  case failed = 3
}

/// Publish one compressed pool's maintained absolute accounting after a
/// backing mutation. Arguments are the stable segment identity, live
/// compressed bytes and live compressed-block cardinality. The callback runs
/// inside the memory owner's serialization and must be bounded; it is for
/// fixed directory or watermark accounting, never for allocation, I/O or a
/// scan of compressed-block history.
public typealias CompressedPoolAccounting = (
  _ segment: UInt64, _ liveBytes: UInt64, _ liveBlocks: UInt64
) -> Void

/// Caller-owned backing-provider wiring for one serialized memory
/// composition. Every pointer and buffer must remain pinned and exclusively
/// owned by that composition for the composition's lifetime. The providers
/// are intentionally grouped here because object lifetime, copy, resize,
/// commit, read/write, decommit, reclamation and background compaction all
/// need the same compressed/swap/pager ownership; passing a different subset
/// at each operation would let backing references escape their owner.
@safe
public struct MemoryBackingProviders {
  /// The first compressed segment wired into the composition. It remains
  /// the producer used by the legacy bounded reclamation step and the
  /// fallback for single-segment compositions.
  public let compressedPool: UnsafeMutablePointer<CompressedSegment>
  /// The complete fixed compressed-pool population when the composition
  /// owns more than one segment. Every record is pinned for the same
  /// lifetime as `compressedPool`, and the primary segment itself must be
  /// present exactly once; object operations route an existing compressed
  /// reference by the identity embedded in that reference, while reclaim
  /// execution joins the directory index to the same segment. Nil is exactly
  /// the legacy one-segment composition.
  public let compressedPools: CompressedPoolReferences?
  public let swapLedger: UnsafeMutablePointer<SwapLedger>
  public let swapKey: UnsafePointer<BootSwapKey>
  public let frameScratch: UnsafeMutableBufferPointer<UInt8>
  public let compressedScratch: UnsafeMutableBufferPointer<UInt8>
  public let nonceScratch: UnsafeMutableBufferPointer<UInt8>
  public let swapInput: SwapFrameSource
  public let swapOutput: SwapFrameSink
  public let matchTable: UnsafeMutablePointer<PageMatchTable>
  /// Pinned working storage of the background zstd encoder. Like the match
  /// table it serves one compression at a time under the pool lock, and it
  /// keeps the encoder's tables off the compactor's kernel stack.
  public let zstdWorkspace: UnsafeMutablePointer<ZstdWorkspace>
  public let pinFilePage: FilePagePin?
  public let unpinFilePage: FilePageUnpin?
  public let upgradeFilePage: FilePageUpgrade?
  /// Whether user translations of this composition carry machine write
  /// evidence for writable ordinary data. When true, object fault resolution
  /// does not conservatively mark file leases or frames dirty merely because
  /// a write fault resolved: the publication path either reports an untracked
  /// writable publication itself or leaves first-write evidence to the
  /// dirty-tracked leaf and the evidence scan. This is a composition-wide
  /// contract; enabling it without the translation owner's scan would strand
  /// hardware evidence, so it is deliberately part of the provider wiring.
  public let writableTranslationsTrackDirty: Bool
  /// Optional serialized accounting consumer. It is invoked only after an
  /// operation that can add, move, restore or drop compressed backing, with
  /// the segment's own maintained totals. Keeping this edge at the provider
  /// boundary prevents faults, writes and object destruction from silently
  /// desynchronizing a pool directory that only compression maintenance
  /// updates.
  public let compressedPoolAccounting: CompressedPoolAccounting?

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(
    compressedPool: UnsafeMutablePointer<CompressedSegment>,
    swapLedger: UnsafeMutablePointer<SwapLedger>,
    swapKey: UnsafePointer<BootSwapKey>,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    swapInput: @escaping SwapFrameSource,
    swapOutput: @escaping SwapFrameSink,
    matchTable: UnsafeMutablePointer<PageMatchTable>,
    zstdWorkspace: UnsafeMutablePointer<ZstdWorkspace>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    writableTranslationsTrackDirty: Bool = false,
    compressedPoolAccounting: CompressedPoolAccounting? = nil,
    compressedPools: CompressedPoolReferences? = nil
  ) {
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.compressedPool = compressedPool
    if let compressedPools {
      let primaryIdentity = unsafe compressedPool.pointee.identity  // Invariant: provider wiring pins the primary segment for the composition lifetime.
      let populationPrimary = unsafe compressedPools.pool(forIdentity: primaryIdentity)
      precondition(
        unsafe populationPrimary == compressedPool,  // Invariant: both pointers are caller-pinned composition segment storage being compared only for exact identity.
        "compressed pool population must contain the primary segment")
    }
    self.compressedPools = compressedPools
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.swapLedger = swapLedger
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.swapKey = swapKey
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.frameScratch = frameScratch
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.compressedScratch = compressedScratch
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.nonceScratch = nonceScratch
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.swapInput = swapInput
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.swapOutput = swapOutput
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.matchTable = matchTable
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.zstdWorkspace = zstdWorkspace
    self.pinFilePage = pinFilePage
    self.unpinFilePage = unpinFilePage
    self.upgradeFilePage = upgradeFilePage
    self.writableTranslationsTrackDirty = writableTranslationsTrackDirty
    self.compressedPoolAccounting = compressedPoolAccounting
  }
}

extension MemoryComposition {
  /// Republish the compressed pool's maintained totals after a mutation
  /// window. There is deliberately no dirty bit: publication is absolute and
  /// bounded by the fixed compressed-segment population, never by compressed
  /// blocks or memory history. Repeating unchanged evidence is harmless while
  /// trying to infer dirtiness per operation would recreate the fragile
  /// accounting edge this hook exists to close.
  private func noteCompressedPoolAccounting(_ providers: MemoryBackingProviders) {
    guard let accounting = providers.compressedPoolAccounting else { return }
    let primary = unsafe providers.compressedPool  // Invariant: the compressed pool is composition-owned storage pinned for the composition's life, so the pointer is valid whenever this runs.
    let primaryIdentity = unsafe primary.pointee.identity  // Invariant: the pool storage outlives the composition; reading its maintained counters races with mutation windows only as torn evidence the accounting contract permits.
    accounting(
      primaryIdentity,
      UInt64(unsafe primary.pointee.usedBytes),  // Invariant: same pool lifetime; the read is of the composition's own pinned accounting words.
      UInt64(unsafe primary.pointee.liveBlockCount))  // Invariant: same pool lifetime; the read is of the composition's own pinned accounting words.
    guard let population = providers.compressedPools else { return }
    // The walk is over the fixed compressed-pool segment population, never
    // over compressed blocks or memory history. Publishing every absolute
    // record keeps multi-segment directory accounting synchronized after
    // operations whose compressed references routed away from the primary.
    for index in population.indices {
      guard let reference = population.reference(index) else { continue }
      let segment = unsafe reference.segment  // Invariant: population wiring pins this segment for the composition lifetime.
      let identity = unsafe segment.pointee.identity  // Invariant: population wiring pins this segment for the composition lifetime.
      if identity == primaryIdentity { continue }
      accounting(
        identity,
        UInt64(unsafe segment.pointee.usedBytes),  // Invariant: same population-segment lifetime; the read is of maintained accounting words.
        UInt64(unsafe segment.pointee.liveBlockCount))  // Invariant: same population-segment lifetime; the read is of maintained accounting words.
    }
  }

  /// Exact compressed-segment ownership for one block identity. The primary
  /// is checked first so a one-segment composition pays no population walk;
  /// otherwise the fixed population table is scanned. Nil means the reference
  /// does not belong to this composition and must fail closed rather than be
  /// presented to storage that cannot validate it.
  private func compressedPool(
    forIdentity identity: UInt64, providers: MemoryBackingProviders
  ) -> UnsafeMutablePointer<CompressedSegment>? {
    let primary = unsafe providers.compressedPool  // Invariant: provider wiring pins the primary segment for the composition lifetime.
    if unsafe primary.pointee.identity == identity { return unsafe primary }  // Invariant: same pinned primary lifetime.
    return unsafe providers.compressedPools?.pool(forIdentity: identity)
  }

  /// Republish maintained compressed-pool totals for callers whose exact
  /// ownership composition reaches the object or address-space layer directly.
  /// The publication is absolute and bounded by the fixed compressed-segment
  /// population; callers do not need to know whether a particular fault,
  /// unmap or teardown fragment changed the pool. nil backing ownership has
  /// no compressed pool to publish.
  public func republishCompressedPoolAccounting() {
    guard let providers = backingProviders else { return }
    noteCompressedPoolAccounting(providers)
  }
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func backingRead(
    _ providers: MemoryBackingProviders, _ object: MemoryObjectHandle, offset: Int,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.read(
      object, offset: offset, into: output, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
      compressedPools: providers.compressedPools)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func cloneObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    guard let providers = backingProviders else { return objects.clone(object) }
    return unsafe objects.clone(
      object, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee,
      compressedPools: providers.compressedPools)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func sliceObjectCopyOnWrite(
    _ object: MemoryObjectHandle, offset: Int, count: Int
  ) -> MemoryObjectHandle? {
    guard let providers = backingProviders else {
      return objects.sliceCopyOnWrite(object, offset: offset, count: count)
    }
    return unsafe objects.sliceCopyOnWrite(
      object, offset: offset, count: count,
      compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee,
      compressedPools: providers.compressedPools)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func resizeObject(_ object: MemoryObjectHandle, pages: Int) -> Bool {
    guard let providers = backingProviders else { return objects.resize(object, pages: pages) }
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.resize(
      object, pages: pages, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee, unpinFilePage: providers.unpinFilePage,
      compressedPools: providers.compressedPools)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func destroyObject(_ object: MemoryObjectHandle) -> Bool {
    guard let providers = backingProviders else { return objects.destroy(object) }
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.destroy(
      object, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee, unpinFilePage: providers.unpinFilePage,
      compressedPools: providers.compressedPools)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func commitObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let providers = backingProviders else { return objects.commit(object, pageRange: pageRange) }
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.commit(
      object, pageRange: pageRange, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
      compressedPools: providers.compressedPools)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func readObject(
    _ object: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let providers = backingProviders else { return unsafe objects.read(object, offset: offset, into: output) }
    return unsafe backingRead(providers, object, offset: offset, into: output)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func writeObject(
    _ object: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer
  ) -> Bool {
    guard let providers = backingProviders else { return unsafe objects.write(object, offset: offset, from: input) }
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.write(
      object, offset: offset, from: input, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
      compressedPools: providers.compressedPools)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func decommitObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let providers = backingProviders else { return objects.decommit(object, pageRange: pageRange) }
    defer { noteCompressedPoolAccounting(providers) }
    if let pinFilePage = providers.pinFilePage, let unpinFilePage = providers.unpinFilePage,
      let upgradeFilePage = providers.upgradeFilePage
    {
      return unsafe objects.decommit(
        object, pageRange: pageRange, compressedPool: &providers.compressedPool.pointee,
        swapLedger: &providers.swapLedger.pointee, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage,
        compressedPools: providers.compressedPools)
    }
    return unsafe objects.decommit(
      object, pageRange: pageRange, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee,
      compressedPools: providers.compressedPools)
  }

  /// Resolve one object fault through the composition's complete backing
  /// ownership. `placement` is the transparent large-page extent evidence of
  /// the faulting mapping and constrains any replacement frame allocation;
  /// it is not a widening of the faulted page's ownership operation. nil
  /// means backing ownership was never wired; unlike
  /// ObjectFaultResolution.exception it describes a composition error rather
  /// than a caller fault.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func resolveFault(
    _ object: MemoryObjectHandle, page: Int, writable: Bool,
    fileReadAhead: FileReadAheadContext? = nil,
    placement: LargePagePlacement? = nil
  ) -> ObjectFaultResolution? {
    guard let providers = backingProviders else { return nil }
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.resolveFault(
      object, page: page, writable: writable, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
      fileReadAhead: fileReadAhead, placement: placement,
      writableTranslationsTrackDirty: providers.writableTranslationsTrackDirty,
      compressedPools: providers.compressedPools)
  }

  /// Copy object bytes after validating their logical allocation tags,
  /// restoring any compressed, swapped or file backing through the complete
  /// backing ownership first. No byte is copied when restoration or any
  /// touched granule's tag validation fails.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func readTaggedObject(
    _ object: MemoryObjectHandle, offset: Int, tag: UInt8,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let providers = backingProviders else {
      return unsafe objects.readTagged(object, offset: offset, tag: tag, into: output)
    }
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.readTagged(
      object, offset: offset, tag: tag, into: output, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
      compressedPools: providers.compressedPools)
  }

  /// Copy into object bytes after validating their logical allocation tags,
  /// restoring and privately materializing backing as needed before the
  /// first byte is written. No byte is written when permission, backing
  /// restoration or tag validation fails.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func writeTaggedObject(
    _ object: MemoryObjectHandle, offset: Int, tag: UInt8,
    from input: UnsafeRawBufferPointer
  ) -> Bool {
    guard let providers = backingProviders else {
      return unsafe objects.writeTagged(object, offset: offset, tag: tag, from: input)
    }
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.writeTagged(
      object, offset: offset, tag: tag, from: input, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
      compressedPools: providers.compressedPools)
  }

  /// Pin pages for device access after restoring and privately materializing
  /// any compressed, swapped or file backing through composition ownership.
  /// DMA may write, so shared file leases are upgraded and private file
  /// backing copied before the pin becomes visible.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func pinObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let providers = backingProviders else { return objects.pin(object, pageRange: pageRange) }
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.pin(
      object, pageRange: pageRange, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
      compressedPools: providers.compressedPools)
  }

  /// Select the coldest lz4-compressed page eligible for background zstd
  /// recompression through the composition's owned compressed pool.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func zstdRecompressionCandidate(
    coldThreshold: UInt8
  ) -> (handle: MemoryObjectHandle, page: Int)? {
    guard let providers = backingProviders else { return nil }
    if let population = providers.compressedPools {
      return objects.zstdRecompressionCandidateAcrossPool(
        pool: unsafe providers.compressedPool.pointee, compressedPools: population,
        coldThreshold: coldThreshold)
    }
    return unsafe objects.zstdRecompressionCandidate(
      pool: providers.compressedPool.pointee, coldThreshold: coldThreshold)
  }

  /// Recompress one compressed page through the composition's complete
  /// backing ownership, reusing its pinned per-worker match table.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func recompressCompressedPage(
    _ object: MemoryObjectHandle, page: Int
  ) -> Bool {
    guard let providers = backingProviders else { return false }
    defer { noteCompressedPoolAccounting(providers) }
    guard let backing = objects.backingIdentity(of: object, page: page),
      backing.storage == .compressedBlock,
      let compressed = backing.compressed,
      let segment = unsafe compressedPool(forIdentity: compressed.segmentIdentity, providers: providers)
    else { return false }
    return unsafe objects.recompressCompressedPage(
      object, page: page, pool: &segment.pointee,
      scratch: providers.frameScratch, table: &providers.matchTable.pointee,
      workspace: &providers.zstdWorkspace.pointee)  // Invariant: exact identity routing names composition-pinned segment storage for this serialized recompression.
  }

  /// Advance the shared coldness epoch for both sides of compressed-memory
  /// reclamation: resident compression candidates and blocks already in the
  /// compressed pool. The operation is one bounded aging step; scheduling
  /// that step remains the kernel thread owner's work. False means backing
  /// ownership was never wired.
  // Invariant: the pointer names a record its supplier keeps allocated and
  // initialized for as long as this value is used (the supplier's contract);
  // it is reached only for the duration of this call.
  public func ageMemoryColdness() -> Bool {
    guard let providers = backingProviders else { return false }
    objects.ageResidentPages()
    let primary = unsafe providers.compressedPool  // Invariant: provider wiring pins the primary segment for the composition lifetime.
    let primaryIdentity = unsafe primary.pointee.identity  // Invariant: same pinned primary lifetime.
    unsafe primary.pointee.ageCompressedBlocks()
    guard let population = providers.compressedPools else { return true }
    // Aging every fixed pool segment in the same memory-owner epoch keeps
    // coldness comparable across segments. The walk is over pool records,
    // never compressed blocks or unrelated memory.
    for index in population.indices {
      guard let reference = population.reference(index) else { continue }
      let segment = unsafe reference.segment  // Invariant: population wiring pins this segment for the composition lifetime.
      let identity = unsafe segment.pointee.identity  // Invariant: population wiring pins the segment for the composition lifetime.
      if identity != primaryIdentity {
        unsafe segment.pointee.ageCompressedBlocks()
      }
    }
    return true
  }

  /// Perform one bounded §13.6 background-compactor step through the exact
  /// compressed-pool, scratch and match-table ownership of this composition.
  /// A step recompresses at most one cold LZ4 block with zstd level 1, so the
  /// compactor never holds serialized memory state for work proportional to
  /// the compressed pool or object history.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func backgroundCompactionStep(coldThreshold: UInt8) -> BackgroundCompactionOutcome {
    guard let providers = backingProviders else { return .noComposition }
    defer { noteCompressedPoolAccounting(providers) }
    guard let candidate = zstdRecompressionCandidate(coldThreshold: coldThreshold),
      let backing = objects.backingIdentity(of: candidate.handle, page: candidate.page),
      backing.storage == .compressedBlock,
      let compressed = backing.compressed,
      let segment = unsafe compressedPool(forIdentity: compressed.segmentIdentity, providers: providers)
    else { return .noCandidate }
    return unsafe objects.recompressCompressedPage(
      candidate.handle, page: candidate.page, pool: &segment.pointee,
      scratch: providers.frameScratch, table: &providers.matchTable.pointee,
      workspace: &providers.zstdWorkspace.pointee)  // Invariant: exact identity routing names composition-pinned segment storage for this serialized recompression.
      ? .recompressed : .failed
  }

  /// One pressure-reclamation step using the composition's providers. nil
  /// means backing ownership was never wired; the caller must not interpret
  /// that as reclamation exhaustion.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func reclaimStep(
    device: SwapDeviceClass, coldThreshold: UInt8
  ) -> ReclaimMechanism? {
    reclaimStep(
      device: device, compressionColdThreshold: coldThreshold, swapColdThreshold: coldThreshold,
      revokeTranslations: { _, _ in true })
  }

  /// One pressure-reclamation step with the exact age boundaries of resident
  /// compression and compressed-block swap. The two are separate because a
  /// merely cold page enters the compressed pool, while only a coldest
  /// compressed segment is written to swap.
  // Invariant: as for the uniform-threshold step above.
  public func reclaimStep(
    device: SwapDeviceClass, compressionColdThreshold: UInt8, swapColdThreshold: UInt8
  ) -> ReclaimMechanism? {
    reclaimStep(
      device: device, compressionColdThreshold: compressionColdThreshold,
      swapColdThreshold: swapColdThreshold, revokeTranslations: { _, _ in true })
  }

  /// The step of a kernel whose pages are published in translation tables:
  /// `revokeTranslations` takes the translations of a page, in every address
  /// space, before its frame is taken (section 13.6). A page it refuses is
  /// passed over.
  // Invariant: as for the step above.
  public func reclaimStep(
    device: SwapDeviceClass, coldThreshold: UInt8, revokeTranslations: PageTranslationRevoke
  ) -> ReclaimMechanism? {
    reclaimStep(
      device: device, compressionColdThreshold: coldThreshold, swapColdThreshold: coldThreshold,
      revokeTranslations: revokeTranslations)
  }

  /// The translating kernel's step with distinct compression and swap
  /// coldness boundaries.
  // Invariant: as for the step above.
  public func reclaimStep(
    device: SwapDeviceClass, compressionColdThreshold: UInt8, swapColdThreshold: UInt8,
    revokeTranslations: PageTranslationRevoke
  ) -> ReclaimMechanism? {
    guard let providers = backingProviders else { return nil }
    defer { noteCompressedPoolAccounting(providers) }
    return unsafe objects.reclaimStep(
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      device: device, compressionColdThreshold: compressionColdThreshold,
      swapColdThreshold: swapColdThreshold,
      frameScratch: providers.frameScratch,
      compressedScratch: providers.compressedScratch,
      swapOutput: providers.swapOutput,
      nonceScratch: providers.nonceScratch,
      table: &providers.matchTable.pointee,
      compressedPools: providers.compressedPools,
      unpinFilePage: providers.unpinFilePage, revokeTranslations: revokeTranslations)
  }
}
