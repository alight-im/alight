import TarwinMM
import TarwinMMVirt

// Fault publication composition in depth. `VirtFaultDirector` proves when a
// backing operation may become a translation, while `KernelAddressTranslations`
// owns the only store that can actually write processor page tables. Until
// this bridge the two surfaces met only in tests: the director could finish a
// backing epoch and reserve its reverse-index relation, but production memory
// ownership still fell back to the legacy whole-fault `pageFault` entry. The
// bridge keeps the ownership split exact. It reacquires the generation-
// qualified object named by backing evidence, validates that the serialized
// memory owner still names the same backing storage, asks the translation
// owner to publish the one faulting page, and answers `finishPublication` in
// the same memory-owner critical section. Translation publication and reverse
// index publication therefore cannot interleave with unmap, protect,
// compression, swap or teardown.

extension KernelMemorySpace {
  /// Reacquire the exact memory object named by backing-coordination
  /// evidence, or nil when the evidence is compatibility-only, malformed or
  /// stale. The generation is validated against the live object record; the
  /// evidence is never a resurrection capability.
  @_semantics("tarwin.context.any")
  public func reacquireObject(
    forBacking identity: VirtBackingIdentity
  ) -> MemoryObjectHandle? {
    guard identity.objectGeneration != 0,
      let object = MemoryObjectHandle(
        coordinationObject: identity.object, generation: identity.objectGeneration),
      unsafe composition.pointee.objects.info(object) != nil
    else { return nil }
    return object
  }

  /// Publish one director-approved faulting page through the kernel's real
  /// translation owner and finish the director transaction in the same
  /// serialized memory-owner critical section.
  ///
  /// This is the production edge of the section 13.5 fault director. It is
  /// deliberately narrower than the legacy whole-fault service: backing
  /// classification, demand-zero/COW/file/compressed/swap restoration and
  /// revocation draining have already happened through `VirtFaultDirector`;
  /// here only the exact `.publish` step is converted into the memory
  /// owner's `PageFaultPublication` and the table owner's exact publication
  /// evidence is returned to the director.
  ///
  /// Correctness requirements:
  ///
  /// - `translations` must be the raw CPU translation owner, not
  ///   `VirtTranslationReverseIndex`. The director owns reverse-index
  ///   reservation and commit for directed publication; wrapping it again
  ///   would account one translation twice. The reverse-index decorator
  ///   remains correct for legacy undirected `settle` publication and for
  ///   range revocation maintenance.
  /// - `backing` must be the final backing identity returned in the
  ///   transaction's publish step. It is revalidated against the memory
  ///   owner's current object entry before any table edit.
  /// - `consumer` must be the CPU consumer of the fault. Device page-request
  ///   publication belongs to the IOMMU owner and is refused here rather
  ///   than being approximated through processor tables.
  /// - The call runs inside `serialized`, satisfying the director's
  ///   publication critical-section rule: unmap/protect teardown cannot
  ///   interleave between the table edit and `finishPublication`.
  ///
  /// Large-page promotion is intentionally conservative in this first
  /// composition edge: publication is page-granular unless a future bridge
  /// carries the memory owner's `LargePagePromotionProof`. That costs a
  /// repeat fault for an extent that could have promoted; it never publishes
  /// broader authority than the exact backing proof established.
  ///
  /// Nil means the caller is not serialized-owner capable. Stale or malformed
  /// evidence is still answered to the director as failed publication so the
  /// transaction cannot strand fixed backing-admission storage; the returned
  /// step is exactly the director's transaction advance.
  @_semantics("tarwin.context.sleepable")
  public func settleDirectedPublication<Translations: KernelAddressTranslations>(
    transaction: VirtFaultTransactionHandle,
    backing: VirtBackingIdentity,
    publication: VirtPublication,
    pageBase: UInt64,
    consumer: VirtConsumer,
    translations: Translations,
    director: borrowing VirtFaultDirector
  ) -> VirtFaultStep? {
    serialized {
      var published = false
      if consumer.kind == .cpu,
        let slot = slot(ofAddressSpace: consumer.addressSpace),
        let object = reacquireObject(forBacking: backing),
        backing.page >= 0,
        let current = unsafe composition.pointee.objects.backingIdentity(
          of: object, page: backing.page)
      {
        let currentIdentity = virtBackingIdentity(
          of: current, object: object, page: backing.page)
        if currentIdentity == backing,
          currentIdentity.object == backing.object,
          currentIdentity.objectGeneration == backing.objectGeneration,
          currentIdentity.page == backing.page
        {
          let writable = publication.permission == .writable
          let executable = publication.permission == .executable
          let outcome = PageFaultOutcome.publish(
            PageFaultPublication(
              pageBase: pageBase, object: object, objectPage: backing.page,
              writable: writable, executable: executable,
              cachePolicy: publication.cachePolicy, largePage: nil))
          let settlement = translations.settleReporting(
            slot: slot, outcome, objects: unsafe composition.pointee.objects)
          published = settlement.disposition == .resume && settlement.publicationPresent
        }
      }
      // Even malformed, stale or non-CPU evidence must answer the director:
      // false is the fail-closed publication outcome, while silence would
      // strand the transaction and its backing admission in fixed storage.
      return director.finishPublication(
        transaction, published: published, pageBase: pageBase,
        consumer: consumer, permission: publication.permission)
    } ?? nil
  }
}
