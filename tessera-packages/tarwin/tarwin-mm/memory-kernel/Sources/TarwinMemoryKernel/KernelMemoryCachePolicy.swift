import TarwinMM
import TarwinMMCalls
import TarwinMMVirt
import TarwinObject

// The memory space's own cache-policy mutation for composition-owned
// objects (decision MM-250). `Memory.setCachePolicy` is a call a driver
// makes on a handle it owns; the kernel subsystems that publish device or
// DMA memory into address spaces — the device-memory composition wiring a
// PCI function's MMIO object, or the RAM owner separating a framebuffer
// before publication — own no such call, yet section 13.3's caching
// contract is the same whoever asks: every consumer of the backing domain
// is withdrawn from every processor and every bound device before the
// attribute mutates, because mixed caching attributes of one frame are the
// coherence failure the operation exists to prevent. This file is that
// path. Editing the object record directly would leave a processor or
// device caching the frame under the old attribute with no fault to ever
// republish it, so this is the one path composition code may take.

extension LiveSpaceCallContext {
  /// Object-scoped revocation for the composition-direct call paths, routed
  /// to the memory space's real frame-sharer revocation edge exactly as the
  /// caller-backed `KernelMemoryContext` routes it. Without this override
  /// the protocol's validation-only default would answer success while no
  /// processor or device translation left any table — correct only in a
  /// composition that publishes nothing, never in a live one.
  // Invariant: `space` is the pinned kernel memory space, alive for the
  // kernel lifetime; the access is of its live state under the memory lock.
  func revokeTranslations(
    _ revocation: TranslationRevocation, of object: MemoryObjectHandle,
    offset: UInt64, length: UInt64
  ) -> Bool {
    let page = UInt64(memory.objects.pageSize)
    guard length != 0, offset <= UInt64.max - length, offset % page == 0, length % page == 0,
      (offset + length) / page <= UInt64(Int.max)
    else { return false }
    return unsafe space.pointee.revokeTranslations(
      revocation, of: object, pageRange: Int(offset / page)..<Int((offset + length) / page),
      translations: machine.translations,
      director: machine.virtFaultDirector,
      invalidateDevice: { device, pasid, base, size in
        machine.invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
      })
  }

  // Invariant: As for the object-scoped revocation above.
  func revokeWritableTranslations(
    of object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> Bool {
    revokeTranslations(.write, of: object, offset: offset, length: length)
  }
}

extension KernelMemorySpace {
  /// Change the caching attribute of the exact backing domain `object`
  /// names (decision MM-250), for a kernel subsystem that owns the object
  /// and no Memory call of its own — the device-memory composition applying
  /// the MMIO caching a published object must carry, or withdrawing every
  /// consumer before RAM backing changes how it may be cached. The contract
  /// is `Memory.setCachePolicy`'s own (Tarwin sections 13.3 and 19.3),
  /// minus the caller checks a composition has no use for: there is no
  /// handle to validate and no driver entitlement to require, because the
  /// composition is the authority the entitlement gates. Everything
  /// behavioral stands: the attribute word is the call layer's own (0
  /// write-back, 1 write-combining, 2 uncached, 3 device), uncached and
  /// device attributes mutate only memory a device owns — RAM cannot become
  /// uncached through the composition any more than it can through a call —
  /// and every consumer of the whole backing domain leaves every processor
  /// and every bound device before the attribute changes, through every
  /// object that shares those frames, exactly as copy-on-write separation
  /// and backing migration withdraw them. A shared window names its backing
  /// object here, not merely the window's pages. When the machine carries a
  /// virt fault director the directed reverse-index consumers are retired
  /// with the table edits in the same serialization, so no in-flight fault
  /// republishes a translation of the old attribute.
  ///
  /// Refusal is before any mutation: an invalid attribute word, uncached or
  /// device asked of memory that is not a device's, an object the object
  /// space cannot resolve a backing domain for, or a translation owner or
  /// device that refused the revocation — in the revocation case
  /// translations already withdrawn stay withdrawn, which only costs their
  /// owners a fault, but the attribute is unchanged and a later fault
  /// republishes exactly the old policy. Success republishes nothing:
  /// publication is the fault path's, and the next fault carries the live
  /// attribute because fault resolution reads it from the object rather
  /// than from a mapping-time snapshot.
  ///
  /// The result is nil when the caller is not a thread that may sleep and
  /// false for every refusal above; true means the whole backing domain
  /// carries the new attribute and no consumer of the old one remains.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract.
  @_semantics("tarwin.context.sleepable")
  public static func setObjectCachePolicy<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    object: MemoryObjectHandle, policy: UInt64, machine: M
  ) -> Bool? {
    return unsafe space.pointee.serialized {
      guard policy <= 3 else { return false }
      let cachePolicy: MemoryCachePolicy
      switch policy {
      case 0: cachePolicy = .writeBack
      case 1: cachePolicy = .writeCombining
      case 2: cachePolicy = .uncached
      default: cachePolicy = .device
      }
      // Invariant: as for the function; the object space answers both
      // questions of its live state under the memory lock.
      let deviceMemory = unsafe space.pointee.memory.objects.isDeviceMemory(object)
      guard policy < 2 || deviceMemory,
        let domain = unsafe space.pointee.memory.objects.cachePolicyDomain(object)
      else { return false }
      // The revocation domain is the whole backing object in pages, exactly
      // as the call layer computes it: mixed caching attributes of one
      // frame are forbidden, so a partial withdrawal would be no withdrawal
      // at all. A zero-length domain has no consumer to withdraw.
      if domain.pages != 0 {
        guard
          unsafe space.pointee.revokeTranslations(
            .all, of: domain.object, pageRange: 0..<domain.pages,
            translations: machine.translations,
            director: machine.virtFaultDirector,
            invalidateDevice: { device, pasid, base, size in
              machine.invalidateDeviceTranslations(
                device: device, pasid: pasid, base: base, size: size)
            })
        else { return false }
      }
      return unsafe space.pointee.memory.objects.setCachePolicy(object, policy: cachePolicy)
    }
  }
}
