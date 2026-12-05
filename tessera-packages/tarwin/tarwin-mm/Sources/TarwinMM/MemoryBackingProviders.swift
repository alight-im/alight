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

/// Caller-owned backing-provider wiring for one serialized memory
/// composition. Every pointer and buffer must remain pinned and exclusively
/// owned by that composition for the composition's lifetime. The providers
/// are intentionally grouped here because object lifetime, copy, resize,
/// commit, read/write, decommit, reclamation and background compaction all
/// need the same compressed/swap/pager ownership; passing a different subset
/// at each operation would let backing references escape their owner.
@safe
public struct MemoryBackingProviders {
  public let compressedPool: UnsafeMutablePointer<CompressedSegment>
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
    upgradeFilePage: FilePageUpgrade? = nil
  ) {
    // Invariant: the caller keeps this storage allocated while the providers
    // are used; it is only stored here.
    unsafe self.compressedPool = compressedPool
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
  }
}

extension MemoryComposition {
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func backingRead(
    _ providers: MemoryBackingProviders, _ object: MemoryObjectHandle, offset: Int,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe objects.read(
      object, offset: offset, into: output, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage)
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
      swapLedger: &providers.swapLedger.pointee)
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
      swapLedger: &providers.swapLedger.pointee)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func resizeObject(_ object: MemoryObjectHandle, pages: Int) -> Bool {
    guard let providers = backingProviders else { return objects.resize(object, pages: pages) }
    return unsafe objects.resize(
      object, pages: pages, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee, unpinFilePage: providers.unpinFilePage)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func destroyObject(_ object: MemoryObjectHandle) -> Bool {
    guard let providers = backingProviders else { return objects.destroy(object) }
    return unsafe objects.destroy(
      object, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee, unpinFilePage: providers.unpinFilePage)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func commitObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let providers = backingProviders else { return objects.commit(object, pageRange: pageRange) }
    return unsafe objects.commit(
      object, pageRange: pageRange, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage)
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
    return unsafe objects.write(
      object, offset: offset, from: input, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func decommitObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let providers = backingProviders else { return objects.decommit(object, pageRange: pageRange) }
    if let pinFilePage = providers.pinFilePage, let unpinFilePage = providers.unpinFilePage,
      let upgradeFilePage = providers.upgradeFilePage
    {
      return unsafe objects.decommit(
        object, pageRange: pageRange, compressedPool: &providers.compressedPool.pointee,
        swapLedger: &providers.swapLedger.pointee, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
    }
    return unsafe objects.decommit(
      object, pageRange: pageRange, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee)
  }

  /// Resolve one object fault through the composition's complete backing
  /// ownership. nil means backing ownership was never wired; unlike
  /// ObjectFaultResolution.exception it describes a composition error rather
  /// than a caller fault.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func resolveFault(
    _ object: MemoryObjectHandle, page: Int, writable: Bool,
    fileReadAhead: FileReadAheadContext? = nil
  ) -> ObjectFaultResolution? {
    guard let providers = backingProviders else { return nil }
    return unsafe objects.resolveFault(
      object, page: page, writable: writable, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
      fileReadAhead: fileReadAhead)
  }

  /// Pin pages for device access after restoring and privately materializing
  /// any compressed, swapped or file backing through composition ownership.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public func pinObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let providers = backingProviders else { return objects.pin(object, pageRange: pageRange) }
    return unsafe objects.pin(
      object, pageRange: pageRange, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage)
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
    return unsafe objects.recompressCompressedPage(
      object, page: page, pool: &providers.compressedPool.pointee,
      scratch: providers.frameScratch, table: &providers.matchTable.pointee,
      workspace: &providers.zstdWorkspace.pointee)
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
    unsafe providers.compressedPool.pointee.ageCompressedBlocks()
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
    guard let candidate = unsafe objects.zstdRecompressionCandidate(
      pool: providers.compressedPool.pointee, coldThreshold: coldThreshold)
    else { return .noCandidate }
    return unsafe objects.recompressCompressedPage(
      candidate.handle, page: candidate.page, pool: &providers.compressedPool.pointee,
      scratch: providers.frameScratch, table: &providers.matchTable.pointee,
      workspace: &providers.zstdWorkspace.pointee)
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
      unpinFilePage: providers.unpinFilePage, revokeTranslations: revokeTranslations)
  }
}
