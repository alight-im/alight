import TRFS
import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim

// Production file-pager provider wiring for the memory owner (Tarwin
// sections 13.3 and 20.3). `TrfsFilePager` is deliberately a small handle to
// caller-pinned pager state rather than an owner of that state; these values
// copy exactly that handle wiring into the escaping closure shapes of
// `MemoryBackingProviders` without copying the pager, its slabs, its store or
// the frames behind either one.

/// Pinned wiring of a TRFS file pager for the memory manager's file-backing
/// provider closures. The state copies no pager storage: it names the
/// caller-pinned `TrfsPagerState` whose page and lease slabs, mounted-volume
/// store, frame allocator and serialization the composition already owns.
/// Forming it does not extend any of those lifetimes.
@safe
public struct KernelTrfsFilePagerProviderState<Store: TrfsPageStore> {
  private let pager: UnsafeMutablePointer<TrfsPagerState<Store>>

  // Invariant: pager names one pinned initialized pager state for every use
  // of this value and of every provider closure made from it. The memory
  // owner's backing operations and the pager owner serialize every use;
  // shutdown of the pager begins only after the last provider use finished.
  @unsafe public init(pager: UnsafeMutablePointer<TrfsPagerState<Store>>) {
    unsafe self.pager = pager
  }

  /// Pin one file-cache page lease exactly through the production pager.
  /// The memory manager owns validation of the object identity and lease
  /// lifetime; this method supplies no independent caching or coherence
  /// decision.
  // Invariant: as the initializer.
  @unsafe public func pin(
    object: UInt64,
    offset: UInt64,
    validBytes: UInt64,
    pageSize: UInt64,
    write: Bool
  ) -> FilePageLease {
    var pager = unsafe TrfsFilePager<Store>(state: self.pager)
    return pager.pinFilePage(
      object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
  }

  /// Release one lease exactly through the production pager. `dirty` is the
  /// memory manager's evidence that the frame was written while leased;
  /// writeback remains the pager's ordinary ownership rule.
  // Invariant: as the initializer.
  @unsafe public func unpin(token: UInt64, dirty: Bool) {
    var pager = unsafe TrfsFilePager<Store>(state: self.pager)
    pager.unpinFilePage(token, dirty: dirty)
  }

  /// Atomically upgrade one sole read lease to the pager's exclusive
  /// writable lease. Release-plus-repin is never substituted because it
  /// would drop the frame stability proof before translation revocation.
  // Invariant: as the initializer.
  @unsafe public func upgrade(token: UInt64) -> FilePageLease {
    var pager = unsafe TrfsFilePager<Store>(state: self.pager)
    return pager.upgradeFilePage(token)
  }
}

/// The three escaping file-pager provider closures one memory backing table
/// retains. They share one pinned pager state and no independent state of
/// their own.
@safe
public struct KernelTrfsFilePagerProviders {
  public let pin: FilePagePin
  public let unpin: FilePageUnpin
  public let upgrade: FilePageUpgrade

  init(pin: @escaping FilePagePin, unpin: @escaping FilePageUnpin,
    upgrade: @escaping FilePageUpgrade)
  {
    self.pin = pin
    self.unpin = unpin
    self.upgrade = upgrade
  }
}

/// Make the escaping `FilePagePin` a memory backing table can retain. The
/// closure captures the small provider state value, not the pager slabs,
/// store or mounted volumes behind its pointer; those remain composition
/// pinned under the state's invariant.
// Invariant: as `KernelTrfsFilePagerProviderState.init`.
@unsafe public func kernelTrfsFilePagePin<Store: TrfsPageStore>(
  state: KernelTrfsFilePagerProviderState<Store>
) -> FilePagePin {
  { object, offset, validBytes, pageSize, write in
    unsafe state.pin(
      object: object, offset: offset, validBytes: validBytes,
      pageSize: pageSize, write: write)
  }
}

/// Make the escaping `FilePageUnpin` a memory backing table can retain.
// Invariant: as `KernelTrfsFilePagerProviderState.init`.
@unsafe public func kernelTrfsFilePageUnpin<Store: TrfsPageStore>(
  state: KernelTrfsFilePagerProviderState<Store>
) -> FilePageUnpin {
  { token, dirty in unsafe state.unpin(token: token, dirty: dirty) }
}

/// Make the escaping `FilePageUpgrade` a memory backing table can retain.
// Invariant: as `KernelTrfsFilePagerProviderState.init`.
@unsafe public func kernelTrfsFilePageUpgrade<Store: TrfsPageStore>(
  state: KernelTrfsFilePagerProviderState<Store>
) -> FilePageUpgrade {
  { token in unsafe state.upgrade(token: token) }
}

/// Make all three provider closures from one pinned pager state. Using this
/// constructor is the production wiring because the three operations then
/// name the same cache: a fault's pin, a write fault's atomic upgrade and a
/// later eviction or object-lifetime unpin cannot accidentally be attached
/// to different pager incarnations.
// Invariant: as `KernelTrfsFilePagerProviderState.init`.
@unsafe public func kernelTrfsFilePagerProviders<Store: TrfsPageStore>(
  state: KernelTrfsFilePagerProviderState<Store>
) -> KernelTrfsFilePagerProviders {
  KernelTrfsFilePagerProviders(
    pin: unsafe kernelTrfsFilePagePin(state: state),
    unpin: unsafe kernelTrfsFilePageUnpin(state: state),
    upgrade: unsafe kernelTrfsFilePageUpgrade(state: state))
}

/// Execute the bounded clean-file eviction rung with release wired to the
/// production TRFS pager. Candidate indexing, scoped translation revocation,
/// rotation and stopping remain tarwin-mm's exact mechanism; this adapter
/// only prevents a composition from splitting the memory owner's lease
/// ownership from the pager that supplied it.
// Invariant: the provider-state invariant holds and the memory object
// space, pager state and revocation port are serialized for the batch.
public func executeKernelTrfsCleanFileEvictionBatch<Store: TrfsPageStore>(
  space: borrowing MemoryObjectSpace,
  pages: UInt64,
  pager: KernelTrfsFilePagerProviderState<Store>,
  revokeTranslations: PageTranslationRevoke
) -> CleanFileEvictionBatchReport {
  executeCleanFileEvictionBatch(
    space: space, pages: pages,
    unpinFilePage: { token, dirty in unsafe pager.unpin(token: token, dirty: dirty) },
    revokeTranslations: revokeTranslations)
}

/// Execute clean-file eviction beneath the virtual-memory backing-transfer
/// machine with release wired to the production TRFS pager. Every selected
/// lease first proves its consumers revoked in bounded quanta, an incomplete
/// fan-out transfer is cancelled before the quantum returns, the object
/// entry stops naming the lease, and only the completed backing epoch may
/// release that lease back to TRFS's cache. The pager is never asked to
/// release a live memory-object lease, while the memory owner never keeps a
/// lease whose cache frame the pager was allowed to reuse.
// Invariant: as `executeKernelTrfsCleanFileEvictionBatch`; director and
// cursor are the caller's serialized virtual-memory coordination state for
// the same operation and `invalidate` is its translation invalidation port.
public func executeVirtKernelTrfsCleanFileEvictionBatch<Store: TrfsPageStore>(
  space: borrowing MemoryObjectSpace,
  pages: UInt64,
  pager: KernelTrfsFilePagerProviderState<Store>,
  director: borrowing VirtFaultDirector,
  revocationCursor: inout VirtTranslationRevocationCursor,
  invalidate: (VirtShareEntry) -> Bool
) -> VirtCleanFileEvictionBatchReport {
  executeVirtCleanFileEvictionBatch(
    space: space, pages: pages,
    unpinFilePage: { token, dirty in unsafe pager.unpin(token: token, dirty: dirty) },
    director: director, revocationCursor: &revocationCursor,
    invalidate: invalidate)
}
