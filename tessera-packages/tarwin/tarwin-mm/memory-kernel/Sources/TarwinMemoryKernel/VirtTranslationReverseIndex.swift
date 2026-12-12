import KCore
import TarwinMM
import TarwinMMVirt
import TarwinSync

/// A `KernelAddressTranslations` decorator that keeps the exact CPU-consumer
/// relations of `TarwinMMVirt`'s reverse translation index true of the
/// translations it publishes and revokes (Tarwin section 13.5, MM-245).
///
/// Publication capacity is reserved before the wrapped translation owner may
/// publish and is committed only after the publication succeeds. Range
/// removal drops page-granular relations after the wrapped owner's
/// invalidation is complete; scoped permission revocation keeps the relation
/// but withdraws the same authority in the index. Relations are indexed by
/// the generation-qualified address-space name of the pinned memory space,
/// the same identity CPU/device fault requests and shared-virtual bindings
/// use; slot reuse cannot make two generations share one consumer.
///
/// The wrapped owner must implement the scoped revocation requirements with
/// their protocol meaning (`KernelTranslationSpace` does). Wrapping an owner
/// that uses the compatibility removal defaults would make the index report
/// a translation the tables no longer hold, so such an owner is outside this
/// decorator's contract.
///
/// Every method is called inside `KernelMemorySpace.serialized`, exactly as
/// the wrapped translation owner's methods are. Storage is caller-owned and
/// pinned; nothing here allocates.
@safe
public struct VirtTranslationReverseIndex<
  Base: KernelAddressTranslations, Lock: KernelSleepLockBackend
>: KernelAddressTranslations, @unchecked Sendable {
  private let wrapped: Base
  private let memory: UnsafePointer<KernelMemorySpace<Lock>>
  private let indexes: MemorySlab<VirtShareIndex>

  /// `indexStorage` is one uninitialized slot. `records` and `state` are the
  /// reverse index's fixed storage, initialized by this constructor. `memory`
  /// is the pinned memory space whose slot generations name CPU consumers.
  /// All storage outlives every use of the decorator.
  // Invariant: the caller's storage promise above, taken once; the one index
  // value is written into uninitialized storage and then reached only through
  // this decorator under the memory owner's serialization.
  @_semantics("tarwin.context.any")
  public init?(
    wrapping wrapped: Base,
    memory: UnsafePointer<KernelMemorySpace<Lock>>,
    records: UnsafeMutableBufferPointer<VirtShareRecord>,
    state: UnsafeMutablePointer<VirtShareIndexState>,
    indexStorage: UnsafeMutableBufferPointer<VirtShareIndex>
  ) {
    guard let indexes = unsafe MemorySlab(indexStorage), indexes.count == 1 else { return nil }
    unsafe indexes.initialize(
      0, to: VirtShareIndex(records: records, state: state))
    self.wrapped = wrapped
    unsafe self.memory = memory
    self.indexes = indexes
  }

  /// Continue the reverse index over storage the fault director already
  /// initialized and owns as its revocation authority. The director and this
  /// translation decorator are two veneers of the same fixed records under
  /// the memory lock: publication commits through this decorator exactly
  /// where compression, copy-on-write, purge, eviction and swap revocation
  /// enumerate through the director. Initializing a second independent index
  /// would make those mechanisms drain zero consumers while live
  /// translations remained reachable.
  ///
  /// `records` and `state` must first have been passed to the resetting
  /// `VirtShareIndex` initializer consumed by the director, and every use of
  /// both veneers must remain inside the same serialized memory-owner
  /// critical section.
  // Invariant: the caller's shared-storage and serialization promise above,
  // taken once; the veneer is written into uninitialized storage and then
  // reached only through this decorator under the memory owner's serialization.
  @_semantics("tarwin.context.any")
  public init?(
    wrapping wrapped: Base,
    memory: UnsafePointer<KernelMemorySpace<Lock>>,
    continuingShareRecords records: UnsafeMutableBufferPointer<VirtShareRecord>,
    state: UnsafeMutablePointer<VirtShareIndexState>,
    indexStorage: UnsafeMutableBufferPointer<VirtShareIndex>
  ) {
    guard let indexes = unsafe MemorySlab(indexStorage), indexes.count == 1 else { return nil }
    unsafe indexes.initialize(
      0, to: VirtShareIndex(continuing: records, state: state))
    self.wrapped = wrapped
    unsafe self.memory = memory
    self.indexes = indexes
  }

  private func consumer(for slot: Int) -> VirtConsumer {
    guard let name = unsafe memory.pointee.addressSpaceName(slot: slot) else {  // Invariant: memory is the pinned kernel memory space, alive for the kernel lifetime; the access is of its live state.
      return VirtConsumer.cpu(addressSpace: 0)
    }
    return .cpu(addressSpace: name)
  }

  /// Borrow the composed reverse index for exact coordination queries. The
  /// closure runs in the caller's serialization and must not store the
  /// borrow beyond return.
  @_semantics("tarwin.context.any")
  public func withShareIndex<R>(_ body: (borrowing VirtShareIndex) -> R) -> R {
    body(indexes[0])
  }

  /// The exact live relation of one CPU translation, primarily evidence for
  /// composition tests and for a fault director being attached by the same
  /// serialized memory owner.
  @_semantics("tarwin.context.any")
  public func shareEntry(
    slot: Int, identity: VirtBackingIdentity, virtualAddress: UInt64
  ) -> VirtShareEntry? {
    indexes[0].lookup(
      identity, consumer: consumer(for: slot), virtualAddress: virtualAddress)
  }

  @_semantics("tarwin.context.any")
  public func remove(slot: Int, base: UInt64, size: UInt64) -> Bool {
    guard wrapped.remove(slot: slot, base: base, size: size) else { return false }
    _ = indexes[0].removeAll(
      consumer: consumer(for: slot), virtualBase: base, virtualSize: size,
      scope: .allConsumers
    ) { _ in }
    return true
  }

  @_semantics("tarwin.context.any")
  public func consumeDirtyEvidence(
    slot: Int, base: UInt64, size: UInt64, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace
  ) -> Bool {
    wrapped.consumeDirtyEvidence(
      slot: slot, base: base, size: size, objects: objects, addressSpace: addressSpace)
  }

  @_semantics("tarwin.context.any")
  public func revokeWrite(slot: Int, base: UInt64, size: UInt64) -> Bool {
    guard wrapped.revokeWrite(slot: slot, base: base, size: size) else { return false }
    _ = indexes[0].revokePermissionsAll(
      consumer: consumer(for: slot), virtualBase: base, virtualSize: size,
      scope: .writableConsumers)
    return true
  }

  @_semantics("tarwin.context.any")
  public func revokeExecute(slot: Int, base: UInt64, size: UInt64) -> Bool {
    guard wrapped.revokeExecute(slot: slot, base: base, size: size) else { return false }
    _ = indexes[0].revokePermissionsAll(
      consumer: consumer(for: slot), virtualBase: base, virtualSize: size,
      scope: .executeConsumers)
    return true
  }

  @_semantics("tarwin.context.any")
  public func revokeWriteOrExecute(slot: Int, base: UInt64, size: UInt64) -> Bool {
    guard wrapped.revokeWriteOrExecute(slot: slot, base: base, size: size) else { return false }
    _ = indexes[0].revokePermissionsAll(
      consumer: consumer(for: slot), virtualBase: base, virtualSize: size,
      scope: .writableOrExecuteConsumers)
    return true
  }

  @_semantics("tarwin.context.any")
  public func settle(
    slot: Int, _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace
  ) -> PageFaultDisposition {
    settleReporting(slot: slot, outcome, objects: objects).disposition
  }

  @_semantics("tarwin.context.any")
  public func settleReporting(
    slot: Int, _ outcome: PageFaultOutcome, objects: borrowing MemoryObjectSpace
  ) -> PageFaultSettlement {
    var reservation: VirtShareHandle? = nil
    var publicationIdentity = VirtBackingIdentity.inactive
    var publicationAddress: UInt64 = 0
    var publicationWrite = false
    var publicationExecute = false

    if case .publish(let publication) = outcome {
      guard let backing = objects.backingIdentity(
        of: publication.object, page: publication.objectPage)
      else {
        return PageFaultSettlement(disposition: .tablesRefused, publicationPresent: false)
      }
      let identity = virtBackingIdentity(
        of: backing, object: publication.object, page: publication.objectPage)
      guard identity.valid else {
        return PageFaultSettlement(disposition: .tablesRefused, publicationPresent: false)
      }
      publicationIdentity = identity
      publicationAddress = publication.pageBase
      publicationWrite = publication.writable
      publicationExecute = publication.executable
      let consumer = consumer(for: slot)
      if indexes[0].lookup(
        identity, consumer: consumer, virtualAddress: publication.pageBase) == nil
      {
        guard let reserved = indexes[0].reservePublication(
          identity, consumer: consumer, virtualAddress: publication.pageBase,
          write: publication.writable, execute: publication.executable)
        else {
          return PageFaultSettlement(disposition: .tablesRefused, publicationPresent: false)
        }
        reservation = reserved
      }
    }

    let settlement = wrapped.settleReporting(slot: slot, outcome, objects: objects)
    let disposition = settlement.disposition
    guard let reserved = reservation else {
      if disposition == .resume, settlement.publicationPresent, publicationIdentity.valid,
        let existing = indexes[0].lookup(
          publicationIdentity, consumer: consumer(for: slot), virtualAddress: publicationAddress)
      {
        // A translation already present can have been upgraded by the table
        // publication. The relation names the published authority exactly.
        _ = indexes[0].setPermissions(
          existing.handle, write: publicationWrite, execute: publicationExecute)
      }
      return PageFaultSettlement(
        disposition: disposition, publicationPresent: settlement.publicationPresent)
    }
    guard disposition == .resume, settlement.publicationPresent else {
      // `.resume` may mean the backing changed before a table entry existed
      // and the access will simply fault again. That is correct trap behavior,
      // but committing reverse-index capacity here would invent a consumer
      // relation for a translation the tables do not contain.
      _ = indexes[0].cancelPublicationReservation(reserved)
      return PageFaultSettlement(
        disposition: disposition, publicationPresent: settlement.publicationPresent)
    }
    guard indexes[0].commitPublication(reserved) else {
      return PageFaultSettlement(
        disposition: .tablesRefused, publicationPresent: settlement.publicationPresent)
    }
    return PageFaultSettlement(
      disposition: disposition, publicationPresent: settlement.publicationPresent)
  }

  @_semantics("tarwin.context.any")
  public func consumeAccessDirtyFault(
    slot: Int, fault: PageFault, objects: borrowing MemoryObjectSpace,
    addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult {
    wrapped.consumeAccessDirtyFault(
      slot: slot, fault: fault, objects: objects, addressSpace: addressSpace)
  }

  @_semantics("tarwin.context.any")
  public func collectAccessed(
    slot: Int, objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult {
    wrapped.collectAccessed(slot: slot, objects: objects, addressSpace: addressSpace)
  }

  @_semantics("tarwin.context.any")
  public func collectEvidence(
    slot: Int, objects: borrowing MemoryObjectSpace, addressSpace: borrowing UserAddressSpace
  ) -> TranslationEditResult {
    wrapped.collectEvidence(slot: slot, objects: objects, addressSpace: addressSpace)
  }

  @_semantics("tarwin.context.any")
  public func tableBytes(slot: Int) -> UInt64 {
    wrapped.tableBytes(slot: slot)
  }

  @_semantics("tarwin.context.any")
  public func addressSpaceEnded(slot: Int) {
    wrapped.addressSpaceEnded(slot: slot)
    _ = indexes[0].removeAll(consumer: consumer(for: slot))
  }
}
