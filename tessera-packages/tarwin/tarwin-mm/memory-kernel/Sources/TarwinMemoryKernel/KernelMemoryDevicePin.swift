import TarwinMM
import TarwinMMVirt

/// The exact outcome of admitting and pinning one Memory-object range for
/// device access (Tarwin sections 13.3 and 19.4). Success is `.pinned` only
/// after the whole range is pinned and every frame answer has been written.
/// Every other case is a refusal before one caller output element changes;
/// backing restoration, revocation and pinning are still atomic as the
/// method contract states.
public enum KernelMemoryDevicePinResult: Equatable, Sendable {
  /// The complete range is pinned and its exact frame answer was published.
  case pinned
  /// The memory lock cannot be entered in the caller's context.
  case unsleepable
  /// The range shape itself is empty or negative in origin, or the output
  /// count is not exactly its page count. No object was examined.
  case invalidRequest
  /// The object handle is stale or names no live memory object.
  case staleObject
  /// The nonempty range is not wholly inside the live object.
  case rangeOutsideObject
  /// The ultimate backing is device MMIO. DMA memory must be RAM owned by a
  /// Memory object; an MMIO descriptor is not a backing store a device ring
  /// may be programmed with.
  case deviceMemory
  /// The ultimate backing is a firmware table. Firmware memory is not RAM
  /// backing DMA may write, directly or through a shared window.
  case firmwareMemory
  /// The object, its backing owner or one page in the range does not permit
  /// writing. DMA memory is pinned for a device that may write whatever the
  /// mapping's direction bit says, so sealed and read-only backing is never
  /// admitted.
  case unwritable
  /// Withdrawing the old frame's processor or device translations before
  /// copy-on-write separation was refused. No pin was made.
  case revocationRefused
  /// Compressed, swapped, file or copy-on-write backing could not be
  /// restored and pinned, or the backing domain itself cannot be resolved.
  case backingUnavailable
  /// The pin succeeded but a page still had no publishable frame. The whole
  /// pin was rolled back before this answer rather than giving a device
  /// partial ownership.
  case frameUnavailable
}

extension KernelMemorySpace {
  /// Validate, pin and publish the device-DMA frame set of `pageRange` of
  /// `object` in one serialized memory-owner operation.
  ///
  /// This is the memory owner's admission edge for Tarwin section 19.4
  /// rule 2. DMA memory is ordinary writable RAM backing: direct physical
  /// objects and shared windows whose ultimate backing is device MMIO or a
  /// firmware table are refused even though they have stable physical
  /// addresses, because those descriptors name another owner's memory rather
  /// than Memory-object storage a device may write. The object's present
  /// geometry, backing classification and write authority are all read in
  /// the same serialization as the pin, so a resize, seal or shared-window
  /// change cannot slip between admission and pinning.
  ///
  /// After admission the pin contract is `pinObject`'s own: compressed,
  /// swapped and file backing is restored or upgraded for writing, every
  /// copy-on-write page first loses the old frame's translations through
  /// every processor and bound device, and success publishes exactly one
  /// frame answer per page. `output` must have exactly the page count. A
  /// `.frame` location is an object-space frame index whose physical base is
  /// the platform owner's; a `.lease` location is already the cache frame's
  /// physical byte address.
  ///
  /// Every refusal writes no output element and leaves no pin behind. In
  /// particular `.revocationRefused` means a table or device invalidation
  /// refused before copy-on-write separation, `.backingUnavailable` means
  /// backing restoration or pin acquisition failed, and `.frameUnavailable`
  /// means the complete frame proof failed after pinning and the pin was
  /// rolled back in the same serialization. The caller releases `.pinned`
  /// ownership through `unpinObject` exactly once, only after the device's
  /// translations and writes are drained. `firstTouchCPU` supplies the
  /// admitting thread's current processor for topology placement of backing
  /// materialized or restored by the pin. When `pressure` is present, the
  /// completed serialized admission attempt is sampled for a free-memory
  /// threshold crossing because restoration for pinning is backing allocation
  /// even when a later refusal publishes no frame.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock. `output` is caller-pinned storage valid
  // for its whole count and not aliased with the object bytes being pinned; a
  // non-nil `pressure` is pinned for the kernel lifetime by the composition.
  @_semantics("tarwin.context.sleepable")
  public func pinObjectForDevice<T: KernelAddressTranslations>(
    _ object: MemoryObjectHandle, pageRange: Range<Int>,
    into output: UnsafeMutableBufferPointer<TranslationFrame>,
    translations: T,
    director: UnsafePointer<VirtFaultDirector>? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>? = nil,
    firstTouchCPU: Int? = nil
  ) -> KernelMemoryDevicePinResult {
    guard pageRange.lowerBound >= 0, pageRange.lowerBound < pageRange.upperBound,
      output.count == pageRange.upperBound - pageRange.lowerBound
    else { return .invalidRequest }

    let admitted: KernelMemoryDevicePinResult? = serialized {
      guard let info = unsafe composition.pointee.objects.info(object)  // Invariant: composition is the pinned kernel memory composition, alive for the kernel lifetime, and the access is of its own live state.
      else { return .staleObject }
      guard pageRange.upperBound <= info.pages else { return .rangeOutsideObject }

      guard let domain = unsafe composition.pointee.objects.cachePolicyDomain(object)  // Invariant: as above; the cache-policy domain resolves the ultimate backing owner of a shared window.
      else { return .backingUnavailable }
      let backingUse = unsafe composition.pointee.objects.physicalUse(domain.object)  // Invariant: as above; the domain object is the backing owner resolved in this serialization.
      if backingUse == .mmioRange { return .deviceMemory }
      if backingUse == .firmwareTable { return .firmwareMemory }
      guard unsafe composition.pointee.objects.permitsWriting(object, pageRange: pageRange)  // Invariant: as above; the range was proved inside the object in this same serialization.
      else { return .unwritable }

      var page = pageRange.lowerBound
      while page < pageRange.upperBound {
        if unsafe composition.pointee.objects.faultBacking(object, page: page) == .copyOnWrite,  // Invariant: as above.
          !(unsafe revokeTranslations(
            .all, of: object, pageRange: page..<page + 1, translations: translations,
            director: director, invalidateDevice: invalidateDevice))
        {
          return .revocationRefused
        }
        page += 1
      }

      var allocationNode: Int? = nil
      if let firstTouchCPU {
        allocationNode = unsafe composition.pointee.objects.allocationNode(forCPU: firstTouchCPU)  // Invariant: as above; topology is immutable composition state read under the memory lock.
      }
      // Materializing demand-zero backing and restoring compressed, swapped
      // or file backing for the pin are first touch by the thread performing
      // device admission. Device DMA is not itself NUMA first-touch evidence,
      // but the zero fill and restoration copies this thread executes are.
      let pinAcquired = unsafe composition.pointee.objects.withAllocationNode(allocationNode) {
        unsafe composition.pointee.pinObject(object, pageRange: pageRange)  // Invariant: as above; the pin is of live object state under the memory lock.
      }
      guard pinAcquired else { return .backingUnavailable }

      // Prove the whole frame set before writing one caller element. Once
      // the pin exists its frames cannot leave under this serialization, so
      // the second pass cannot observe a page the first pass did not prove.
      page = pageRange.lowerBound
      while page < pageRange.upperBound {
        guard unsafe composition.pointee.objects.translationFrame(object, page: page) != nil  // Invariant: as above.
        else {
          _ = unsafe composition.pointee.objects.unpin(object, pageRange: pageRange)  // Invariant: as above; rollback is exactly the pin acquired above.
          return .frameUnavailable
        }
        page += 1
      }
      page = pageRange.lowerBound
      while page < pageRange.upperBound {
        if let frame = unsafe composition.pointee.objects.translationFrame(object, page: page) {  // Invariant: as above.
          unsafe output[page - pageRange.lowerBound] = frame  // Invariant: the output count was validated as exactly the page count, so this index is inside the caller-pinned buffer.
        }
        page += 1
      }
      return .pinned
    }
    // Restoration for pinning allocates ordinary backing even when a later
    // pin or frame proof refuses. Sampling every completed serialized attempt
    // keeps device-DMA admission on the same free-memory threshold baseline
    // as caller writes, faults and composition lifecycle operations.
    if admitted != nil, let pressure = unsafe pressure {
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: `pressure` is the composition's pinned pressure object, alive for the kernel lifetime; the sample itself serializes with memory ownership.
    }
    return admitted ?? .unsleepable
  }
}
