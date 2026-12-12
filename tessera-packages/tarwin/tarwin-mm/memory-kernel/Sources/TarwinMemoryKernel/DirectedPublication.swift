import TarwinMM
import TarwinMMVirt

/// Facts the SVA device/IOMMU owner needs for one joint device publication.
/// The shared process page table entry and the PRI/ATS response are one
/// publication operation: answering the device before the table edit would
/// let it walk a missing entry, while editing the table and then silently
/// dropping the answer would strand the device fault.
public struct DirectedDevicePublication {
  public let consumer: VirtConsumer
  public let pageBase: UInt64
  public let object: MemoryObjectHandle
  public let objectPage: Int
  public let permission: VirtPublicationPermission
  public let cachePolicy: MemoryCachePolicy
  public let largePage: LargePagePromotionProof?

  public init(
    consumer: VirtConsumer, pageBase: UInt64, object: MemoryObjectHandle,
    objectPage: Int, permission: VirtPublicationPermission,
    cachePolicy: MemoryCachePolicy, largePage: LargePagePromotionProof?
  ) {
    self.consumer = consumer
    self.pageBase = pageBase
    self.object = object
    self.objectPage = objectPage
    self.permission = permission
    self.cachePolicy = cachePolicy
    self.largePage = largePage
  }
}

/// Exact completion evidence returned by the device/IOMMU owner after the
/// joint publication is live. Anything that does not echo the faulting
/// consumer, page and permission is malformed evidence and is refused.
public struct DirectedDevicePublicationProof: Equatable, Sendable {
  public let consumer: VirtConsumer
  public let pageBase: UInt64
  public let permission: VirtPublicationPermission

  public init(
    consumer: VirtConsumer, pageBase: UInt64,
    permission: VirtPublicationPermission
  ) {
    self.consumer = consumer
    self.pageBase = pageBase
    self.permission = permission
  }
}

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
      unsafe composition.pointee.objects.info(object) != nil  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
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
  /// - `translations` must be the raw shared-table translation owner, not
  ///   `VirtTranslationReverseIndex`. The director owns reverse-index
  ///   reservation and commit for directed publication; wrapping it again
  ///   would account one translation twice. The reverse-index decorator
  ///   remains correct for legacy undirected `settle` publication and for
  ///   range revocation maintenance.
  /// - `backing` must be the final backing identity returned in the
  ///   transaction's publish step. It is revalidated against the memory
  ///   owner's current object entry before any table edit.
  /// - `publication.cachePolicy` is fault-plan history, not authority. The
  ///   serialized object's live policy is re-read immediately before the
  ///   table edit or joint device answer, so backing work that re-enters
  ///   after a cache-policy mutation cannot republish the old attribute.
  /// - A CPU consumer invokes the shared-table publication closure directly.
  ///   A device consumer must supply `publishDevice`, whose owner performs
  ///   the shared-table edit and PRI/ATS answer as one joint operation and
  ///   returns exact completion evidence. Without that evidence the device
  ///   relation fails closed rather than being approximated.
  /// - The call runs inside `serialized`, satisfying the director's
  ///   publication critical-section rule: unmap/protect teardown cannot
  ///   interleave between the table edit and `finishPublication`.
  ///
  /// Large-page evidence in the director plan is a validated span, not a
  /// reusable ownership proof: backing I/O may have run between lookup and
  /// publication. This bridge therefore re-proves the same extent through the
  /// serialized memory owner immediately before publication and hands the
  /// fresh `LargePagePromotionProof` to the translation owner. A span whose
  /// population, contiguity or mapping uniformity changed in between remains
  /// base-page publication rather than widening stale authority.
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
    director: borrowing VirtFaultDirector,
    publishDevice: ((DirectedDevicePublication, () -> Bool) -> DirectedDevicePublicationProof?)? = nil
  ) -> VirtFaultStep? {
    serialized {
      var published = false
      if (consumer.kind == .cpu || publishDevice != nil),
        let slot = slot(ofAddressSpace: consumer.addressSpace),
        let object = reacquireObject(forBacking: backing),
        backing.page >= 0,
        let current = unsafe composition.pointee.objects.backingIdentity(  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
          of: object, page: backing.page)
      {
        let currentIdentity = virtBackingIdentity(
          of: current, object: object, page: backing.page)
        if currentIdentity == backing,
          currentIdentity.object == backing.object,
          currentIdentity.objectGeneration == backing.objectGeneration,
          currentIdentity.page == backing.page,
          let objectInfo = unsafe composition.pointee.objects.info(object)  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
        {
          // Cache policy is object metadata at the publication instant, not
          // immutable fault-plan history. A policy mutation revokes every
          // existing consumer, but it cannot cancel an already in-flight
          // backing operation whose publication re-enters after that
          // mutation. Re-reading the serialized object's live policy here is
          // what prevents that operation from republishing the pre-mutation
          // caching attribute with otherwise current backing.
          let liveCachePolicy = objectInfo.cachePolicy
          let writable = publication.permission == .writable
          let executable = publication.permission == .executable
          // The plan's span is only a hint because backing resolution may
          // itself have populated the final missing page. Re-run the memory
          // owner's sampled candidate scan and exact contiguous-frame proof
          // after that mutation, in the same serialized critical section as
          // publication. A hint widened by the operation is therefore still
          // promoted, while any span invalidated by intervening ownership
          // state fails closed to base pages.
          var largePage: LargePagePromotionProof? = nil
          if let info = spaces[slot].lookup(pageBase, write: writable, execute: executable) {
            largePage = unsafe spaces[slot].largePageForFault(  // Invariant: the slot was validated against the live space table, so the access is of a live address space.
              space: composition.pointee.objects, info: info, address: pageBase, probes: nil)
          }
          // A device write is not guaranteed to update the processor leaf's
          // access/dirty evidence even when the IOMMU walks the same tables.
          // Granting a writable PRI/ATS translation is therefore itself the
          // write observation. CPU publications still use the machine's exact
          // dirty-tracked first-write evidence where the format has it.
          if consumer.kind != .cpu && writable {
            // The shared-table publication may be a large translation. Its
            // device write authority covers every base page of that grain,
            // while the fault itself names only one.
            var firstPage = backing.page
            var pageCount = 1
            if let large = largePage, pageBase >= large.base {
              let pageBytes = UInt64(unsafe composition.pointee.objects.pageSize)  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
              firstPage -= Int((pageBase - large.base) / pageBytes)
              pageCount = Int(large.size / pageBytes)
            }
            var devicePage = firstPage
            let devicePageEnd = firstPage + pageCount
            while devicePage < devicePageEnd {
              guard unsafe composition.pointee.objects.noteWrite(object, page: devicePage)  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
              else {
                return director.finishPublication(
                  transaction, published: false, pageBase: pageBase,
                  consumer: consumer, permission: publication.permission)
              }
              devicePage += 1
            }
          }
          let compositionPointer = unsafe composition  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
          let publishSharedTable = {
            let outcome = PageFaultOutcome.publish(
              PageFaultPublication(
                pageBase: pageBase, object: object, objectPage: backing.page,
                writable: writable, executable: executable,
                cachePolicy: liveCachePolicy, largePage: largePage))
            let settlement = translations.settleReporting(
              slot: slot, outcome, objects: unsafe compositionPointer.pointee.objects)  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
            return settlement.disposition == .resume && settlement.publicationPresent
          }
          if consumer.kind == .cpu {
            published = publishSharedTable()
          } else if let publishDevice {
            let devicePublication = DirectedDevicePublication(
              consumer: consumer, pageBase: pageBase, object: object,
              objectPage: backing.page, permission: publication.permission,
              cachePolicy: liveCachePolicy, largePage: largePage)
            // Completion evidence is meaningful only of the joint operation
            // it proves: the shared-table closure must have run exactly once
            // and succeeded, with the proof echoing the same consumer, page
            // and permission. A proof returned without the table edit — or
            // after a failed or repeated edit — is malformed evidence, never
            // a partial publication the director may commit.
            var sharedPublishCalls = 0
            var sharedPublishSucceeded = false
            let countedPublishSharedTable = {
              sharedPublishCalls += 1
              if publishSharedTable() {
                sharedPublishSucceeded = true
                return true
              }
              return false
            }
            if let proof = publishDevice(devicePublication, countedPublishSharedTable) {
              published = sharedPublishCalls == 1 && sharedPublishSucceeded
                && proof.consumer == consumer && proof.pageBase == pageBase
                && proof.permission == publication.permission
            }
          }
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
