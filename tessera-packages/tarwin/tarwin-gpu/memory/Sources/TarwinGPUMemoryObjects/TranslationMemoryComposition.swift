import TarwinGPU
import TarwinKMetal

/// Why one GPU address-space translation could not be joined to the memory
/// lifetime ledger. These are exact composition failures, never client wire
/// errors; the translation itself remains owned by `GpuAddressSpace`.
public enum GpuKMetalTranslationMemoryRefusal: Equatable {
  /// The allocation ticket is stale or retiring, or its accountant record is
  /// not the charged allocation named by the translation.
  case memoryLifetime
  /// The translation names another allocation, extent, backing proof,
  /// process, context, device or device-slot epoch, or the exact translation
  /// is not present in the address space.
  case wrongComposition
  /// Fixed external-use storage is exhausted.
  case referenceCapacity
}

/// One memory-lifetime lease of an admitted GPU translation. The lease is
/// evidence that the charged allocation cannot retire while this exact
/// virtual range may still resolve for the device. It is not translation
/// authority: insertion, overlap, geometry, access and invalidation ordering
/// remain `GpuAddressSpace`'s contract.
public struct GpuKMetalTranslationLease: Equatable {
  public let translation: GpuTranslation
  public let allocation: KMetalMemoryAllocationTicket
  public let process: UInt64
  public let context: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let use: KMetalMemoryUseTicket
}

/// The result of joining one address-space translation to memory lifetime
/// accounting.
public enum GpuKMetalTranslationMemoryPublication: Equatable {
  case published(GpuKMetalTranslationLease)
  case refused(GpuKMetalTranslationMemoryRefusal)

  public var lease: GpuKMetalTranslationLease? {
    guard case .published(let lease) = self else { return nil }
    return lease
  }
}

public enum GpuKMetalTranslationMemoryComposition {
  private static func backingMatches(
    _ backing: GpuKMetalMemoryBackingComposition, translation: GpuTranslation
  ) -> Bool {
    switch (backing, translation.backing) {
    case (.system(let proof), .system(let binding)):
      return binding == proof.binding
    case (.system(let proof), .processMapping(let memory, _, let bytes)):
      return memory == proof.binding.memory && bytes == proof.binding.bytes
    case (.deviceLocal(let proof), .deviceLocal(let base, let bytes)):
      return base == proof.base && bytes == proof.bytes
    default:
      return false
    }
  }

  private static func accessCovered(
    _ backing: GpuKMetalMemoryBackingComposition, access: GpuTranslationAccess
  ) -> Bool {
    guard case .system(let proof) = backing else { return true }
    return (!access.read || proof.translationAccess.read)
      && (!access.write || proof.translationAccess.write)
      && (!access.execute || proof.translationAccess.execute)
  }

  /// Join one translation already inserted in `space` to the memory
  /// lifetime ledger. The admission/backing pair must be the same trusted
  /// composition that justified the allocation charge; the translation must
  /// be the exact payload `space.lookup` returns for its base and byte
  /// count. System-memory translations may use either the DMA/IOMMU backing
  /// proof or a shared-virtual process-mapping proof of the same Memory
  /// object and charged byte count. Device-local translations must name the
  /// same aperture extent. Access may narrow the trusted translation access
  /// but never widen it.
  ///
  /// Publication starts exactly one `.gpuTranslation` use. If publication is
  /// refused after the address-space insertion, the caller's larger map
  /// operation must remove that unused translation through the normal
  /// invalidation path before exposing success or reusing the backing.
  public static func publishTranslationMemory(
    admission: GpuKMetalMemoryAllocationAdmission,
    backing: GpuKMetalMemoryBackingComposition,
    space: borrowing GpuAddressSpace,
    translation: GpuTranslation,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalTranslationMemoryPublication {
    guard let description = accountant.resolve(admission.ticket), !description.retiring
    else { return .refused(.memoryLifetime) }
    guard translation.allocation == backing.allocation,
      translation.allocationOffset < backing.bytes,
      translation.bytes <= backing.bytes - translation.allocationOffset,
      backingMatches(backing, translation: translation),
      accessCovered(backing, access: translation.access),
      admission.charge.process == space.process.id,
      backing.device == space.device,
      backing.slotEpoch == space.slotEpoch,
      description.allocation == backing.allocation,
      description.process == space.process.id,
      description.bytes == backing.bytes,
      description.backing == backing.memoryBacking,
      space.lookup(gpuAddress: translation.gpuAddress, bytes: translation.bytes) == translation
    else { return .refused(.wrongComposition) }
    guard let use = accountant.beginUse(admission.ticket, kind: .gpuTranslation)
    else { return .refused(.referenceCapacity) }
    return .published(
      GpuKMetalTranslationLease(
        translation: translation, allocation: admission.ticket,
        process: space.process.id, context: space.context, device: space.device,
        slotEpoch: space.slotEpoch, use: use))
  }

  /// Consume the memory lease after invalidation succeeded and the exact
  /// translation was removed from its address space. The live-table check is
  /// mandatory: ending the allocation reference while the same translation
  /// still resolves would let charged backing retire underneath a device.
  public static func endTranslationLease(
    _ lease: GpuKMetalTranslationLease,
    space: borrowing GpuAddressSpace,
    accountant: inout KMetalMemoryAccountant
  ) -> Bool {
    guard lease.process == space.process.id, lease.context == space.context,
      lease.device == space.device, lease.slotEpoch == space.slotEpoch,
      space.lookup(
        gpuAddress: lease.translation.gpuAddress, bytes: lease.translation.bytes) == nil,
      let use = accountant.resolveUse(lease.use),
      use.allocation == lease.allocation, use.kind == .gpuTranslation
    else { return false }
    return accountant.endUse(lease.use)
  }
}
