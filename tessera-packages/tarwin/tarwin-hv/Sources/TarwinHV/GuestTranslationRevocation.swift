import TarwinMM

/// Hypervisor-side composition of tarwin-mm's ticketed translation
/// shootdown machinery.
///
/// One value belongs to one guest translation-context identity: an x64 VPID
/// or EPT context identity chosen by the machine owner, an aarch64 VMID, or
/// an rv64 G-stage ASID. The numeric meaning of that identity is deliberately
/// not interpreted here. What this type guarantees is narrower and therefore
/// portable: the extent passed to the architecture invalidation operations is
/// exactly the detached guest extent, only CPUs resident in this context are
/// targets, polling uses the same coordinator generation that `begin` created,
/// and backing memory is unpinned only after exact completion evidence.
///
/// The value is non-copyable because the underlying revocation composition is
/// a pinned-coordinator lifetime boundary. Copying it would not duplicate the
/// coordinator, but it would make ownership of the context identity ambiguous
/// in callers.
public struct GuestTranslationRevocation: ~Copyable {
  private let revocation: MemoryTranslationRevocation
  /// Architecture stage-two page granularity used to validate revoked extents.
  public let pageSize: UInt64

  // Invariant: `coordinator` names pinned storage whose lifetime covers this
  // value and whose CPU mailboxes are supplied by the machine owner. This is
  // the same caller-owned-memory boundary as `MemoryTranslationRevocation`.
  public init?(
    coordinator: UnsafePointer<TranslationShootdown>, contextID: UInt16, pageSize: UInt64
  ) {
    guard pageSize != 0, pageSize & (pageSize - 1) == 0 else { return nil }
    unsafe revocation = MemoryTranslationRevocation(
      coordinator: coordinator, contextID: contextID)
    self.pageSize = pageSize
  }

  /// The context identity this revocation composition targets. Architecture
  /// owners use it when constructing their residency snapshot; it is never
  /// treated as a global ASID/VPID/VMID namespace by this portable type.
  public var contextID: UInt16 { revocation.contextID }

  /// Poll the coordinator's active generation. The result is forwarded rather
  /// than cached: completion is an edge in tarwin-mm's coordinator, and a
  /// hypervisor-side copy could otherwise outlive its evidence.
  public borrowing func completion() -> TranslationShootdownCompletion {
    revocation.completion()
  }

  /// Invalidate every cached translation of this context identity.
  ///
  /// This is the lifecycle operation used before a VMID, VPID/EPT context or
  /// G-stage ASID may be reused for a different virtual machine. Unlike
  /// `retirePages` it owns no backing extent: the caller's allocator keeps the
  /// identifier quarantined from `.pending` until `completion()` reports the
  /// same odd ticket complete. The invalidation closures receive only the
  /// shootdown ticket because the architectural scope is the whole context;
  /// they return true only after the required instruction and barrier sequence.
  /// `sendIpi` means delivery was accepted, never that invalidation completed.
  public borrowing func invalidateContext(
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    residentContext: (Int) -> UInt16?,
    broadcastInvalidate: (UInt64) -> Bool,
    localInvalidate: (UInt64) -> Bool,
    sendIpi: (Int, UInt64) -> Bool
  ) -> TranslationShootdownStart {
    revocation.beginContext(
      initiatingCpu: initiatingCpu, broadcastAvailable: broadcastAvailable,
      residentContext: residentContext,
      broadcastInvalidate: { _, _, ticket in broadcastInvalidate(ticket) },
      localInvalidate: { _, _, ticket in localInvalidate(ticket) },
      sendIpi: { cpu, _, _, ticket in sendIpi(cpu, ticket) })
  }

  /// Retire one mapped guest extent asynchronously.
  ///
  /// `detach` removes the extent's stage-two translation before the first
  /// invalidation operation. `residentContext` is the machine owner's exact
  /// CPU-residency snapshot for this context, taken under the ordering that
  /// prevents a CPU from entering the context after the snapshot without
  /// either becoming a target or invalidating first. `broadcastInvalidate`
  /// and `localInvalidate` receive `(base, size, ticket)` and return true only
  /// after the architecture instruction and barrier sequence is complete.
  /// `sendIpi` receives `(cpu, base, size, ticket)`; true means delivery was
  /// accepted, never that the target has invalidated.
  ///
  /// The returned state is the extent lifecycle state. In particular `.busy`
  /// means the shared coordinator still owns another generation and this
  /// extent remains detached but not yet shot down; `.pending` means this
  /// extent's ticket is in flight; `.complete` is the only result after which
  /// the backing pin has been released.
  public borrowing func retirePages(
    _ extent: inout GuestExtent,
    initiatingCpu: Int,
    broadcastAvailable: Bool,
    residentContext: (Int) -> UInt16?,
    detach: (UInt64, UInt64) -> Bool,
    broadcastInvalidate: (UInt64, UInt64, UInt64) -> Bool,
    localInvalidate: (UInt64, UInt64, UInt64) -> Bool,
    sendIpi: (Int, UInt64, UInt64, UInt64) -> Bool,
    unpin: (UInt64) -> Void
  ) -> GuestExtentRetireProgress {
    extent.retireAsync(
      detach: detach,
      begin: { base, size in
        revocation.beginPages(
          base: base, size: size, pageSize: pageSize,
          initiatingCpu: initiatingCpu, broadcastAvailable: broadcastAvailable,
          residentContext: residentContext,
          broadcastInvalidate: broadcastInvalidate,
          localInvalidate: localInvalidate,
          sendIpi: sendIpi)
      },
      completion: { revocation.completion() },
      unpin: unpin)
  }
}
