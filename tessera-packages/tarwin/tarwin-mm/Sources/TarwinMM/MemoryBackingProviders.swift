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
    self.compressedPool = compressedPool
    self.swapLedger = swapLedger
    self.swapKey = swapKey
    self.frameScratch = frameScratch
    self.compressedScratch = compressedScratch
    self.nonceScratch = nonceScratch
    self.swapInput = swapInput
    self.swapOutput = swapOutput
    self.matchTable = matchTable
    self.zstdWorkspace = zstdWorkspace
    self.pinFilePage = pinFilePage
    self.unpinFilePage = unpinFilePage
    self.upgradeFilePage = upgradeFilePage
  }
}

extension MemoryComposition {
  private func backingRead(
    _ providers: MemoryBackingProviders, _ object: MemoryObjectHandle, offset: Int,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    objects.read(
      object, offset: offset, into: output, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage)
  }

  public func cloneObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    guard let providers = backingProviders else { return objects.clone(object) }
    return objects.clone(
      object, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee)
  }

  public func sliceObjectCopyOnWrite(
    _ object: MemoryObjectHandle, offset: Int, count: Int
  ) -> MemoryObjectHandle? {
    guard let providers = backingProviders else {
      return objects.sliceCopyOnWrite(object, offset: offset, count: count)
    }
    return objects.sliceCopyOnWrite(
      object, offset: offset, count: count,
      compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee)
  }

  public func resizeObject(_ object: MemoryObjectHandle, pages: Int) -> Bool {
    guard let providers = backingProviders else { return objects.resize(object, pages: pages) }
    return objects.resize(
      object, pages: pages, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee, unpinFilePage: providers.unpinFilePage)
  }

  public func destroyObject(_ object: MemoryObjectHandle) -> Bool {
    guard let providers = backingProviders else { return objects.destroy(object) }
    return objects.destroy(
      object, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee, unpinFilePage: providers.unpinFilePage)
  }

  public func commitObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let providers = backingProviders else { return objects.commit(object, pageRange: pageRange) }
    return objects.commit(
      object, pageRange: pageRange, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage)
  }

  public func readObject(
    _ object: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let providers = backingProviders else { return objects.read(object, offset: offset, into: output) }
    return backingRead(providers, object, offset: offset, into: output)
  }

  public func writeObject(
    _ object: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer
  ) -> Bool {
    guard let providers = backingProviders else { return objects.write(object, offset: offset, from: input) }
    return objects.write(
      object, offset: offset, from: input, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage)
  }

  public func decommitObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let providers = backingProviders else { return objects.decommit(object, pageRange: pageRange) }
    if let pinFilePage = providers.pinFilePage, let unpinFilePage = providers.unpinFilePage,
      let upgradeFilePage = providers.upgradeFilePage
    {
      return objects.decommit(
        object, pageRange: pageRange, compressedPool: &providers.compressedPool.pointee,
        swapLedger: &providers.swapLedger.pointee, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
    }
    return objects.decommit(
      object, pageRange: pageRange, compressedPool: &providers.compressedPool.pointee,
      swapLedger: &providers.swapLedger.pointee)
  }

  /// Resolve one object fault through the composition's complete backing
  /// ownership. nil means backing ownership was never wired; unlike
  /// ObjectFaultResolution.exception it describes a composition error rather
  /// than a caller fault.
  public func resolveFault(
    _ object: MemoryObjectHandle, page: Int, writable: Bool,
    fileReadAhead: FileReadAheadContext? = nil
  ) -> ObjectFaultResolution? {
    guard let providers = backingProviders else { return nil }
    return objects.resolveFault(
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
  public func pinObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let providers = backingProviders else { return objects.pin(object, pageRange: pageRange) }
    return objects.pin(
      object, pageRange: pageRange, frameScratch: providers.frameScratch,
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
      nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
      unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage)
  }

  /// Select the coldest lz4-compressed page eligible for background zstd
  /// recompression through the composition's owned compressed pool.
  public func zstdRecompressionCandidate(
    coldThreshold: UInt8
  ) -> (handle: MemoryObjectHandle, page: Int)? {
    guard let providers = backingProviders else { return nil }
    return objects.zstdRecompressionCandidate(
      pool: providers.compressedPool.pointee, coldThreshold: coldThreshold)
  }

  /// Recompress one compressed page through the composition's complete
  /// backing ownership, reusing its pinned per-worker match table.
  public func recompressCompressedPage(
    _ object: MemoryObjectHandle, page: Int
  ) -> Bool {
    guard let providers = backingProviders else { return false }
    return objects.recompressCompressedPage(
      object, page: page, pool: &providers.compressedPool.pointee,
      scratch: providers.frameScratch, table: &providers.matchTable.pointee,
      workspace: &providers.zstdWorkspace.pointee)
  }

  /// Advance the shared coldness epoch for both sides of compressed-memory
  /// reclamation: resident compression candidates and blocks already in the
  /// compressed pool. The operation is one bounded aging step; scheduling
  /// that step remains the kernel thread owner's work. False means backing
  /// ownership was never wired.
  public func ageMemoryColdness() -> Bool {
    guard let providers = backingProviders else { return false }
    objects.ageResidentPages()
    providers.compressedPool.pointee.ageCompressedBlocks()
    return true
  }

  /// Perform one bounded §13.6 background-compactor step through the exact
  /// compressed-pool, scratch and match-table ownership of this composition.
  /// A step recompresses at most one cold LZ4 block with zstd level 1, so the
  /// compactor never holds serialized memory state for work proportional to
  /// the compressed pool or object history.
  public func backgroundCompactionStep(coldThreshold: UInt8) -> BackgroundCompactionOutcome {
    guard let providers = backingProviders else { return .noComposition }
    guard let candidate = objects.zstdRecompressionCandidate(
      pool: providers.compressedPool.pointee, coldThreshold: coldThreshold)
    else { return .noCandidate }
    return objects.recompressCompressedPage(
      candidate.handle, page: candidate.page, pool: &providers.compressedPool.pointee,
      scratch: providers.frameScratch, table: &providers.matchTable.pointee,
      workspace: &providers.zstdWorkspace.pointee)
      ? .recompressed : .failed
  }

  /// One pressure-reclamation step using the composition's providers. nil
  /// means backing ownership was never wired; the caller must not interpret
  /// that as reclamation exhaustion.
  public func reclaimStep(
    device: SwapDeviceClass, coldThreshold: UInt8
  ) -> ReclaimMechanism? {
    guard let providers = backingProviders else { return nil }
    return objects.reclaimStep(
      compressedPool: &providers.compressedPool.pointee,
      ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
      device: device, coldThreshold: coldThreshold,
      frameScratch: providers.frameScratch,
      compressedScratch: providers.compressedScratch,
      swapOutput: providers.swapOutput,
      nonceScratch: providers.nonceScratch,
      table: &providers.matchTable.pointee,
      unpinFilePage: providers.unpinFilePage)
  }
}
