import TarwinGPU
import TarwinKMetal

/// Why memory-backed publication of one sparse-region binding was refused.
/// These are exact composition failures, not client wire errors.
public enum GpuKMetalSparseMemoryRefusal: Equatable {
  /// The allocation ticket is stale or retiring, or the accountant record
  /// does not resolve.
  case memoryLifetime
  /// The sparse binding is not the exact live allocation, backing object,
  /// process, context, device, slot epoch, region extent and translation
  /// access admitted into the memory ledger.
  case wrongComposition
  /// The memory accountant had no fixed reference slot for the GPU
  /// translation lifetime the binding needs.
  case referenceCapacity
}

/// The result of publishing one sparse binding's memory lifetime.
public enum GpuKMetalSparseMemoryPublication: Equatable {
  case published(GpuKMetalSparseBindingLease)
  case refused(GpuKMetalSparseMemoryRefusal)

  public var lease: GpuKMetalSparseBindingLease? {
    guard case .published(let lease) = self else { return nil }
    return lease
  }
}

/// Exact memory lifetime of one installed sparse-region binding. Binding a
/// region neither creates an alias nor charges bytes again, but once the
/// device can observe the region the whole charged allocation needs one
/// external GPU-translation reference until the platform proves execution
/// drain and device/IOMMU invalidation. The reference is per binding rather
/// than per allocation: two regions may share one allocation and either one
/// may drain first, while overlapping or duplicate bindings still cannot
/// silently share their drain evidence.
public struct GpuKMetalSparseBindingLease: Equatable {
  public let binding: GpuSparseBinding
  public let allocation: KMetalMemoryAllocationTicket
  public let process: UInt64
  public let context: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let translation: KMetalMemoryUseTicket

  internal init(
    binding: GpuSparseBinding, allocation: KMetalMemoryAllocationTicket,
    process: UInt64, context: UInt64, device: UInt64, slotEpoch: UInt64,
    translation: KMetalMemoryUseTicket
  ) {
    self.binding = binding
    self.allocation = allocation
    self.process = process
    self.context = context
    self.device = device
    self.slotEpoch = slotEpoch
    self.translation = translation
  }
}

extension GpuKMetalMemoryComposition {
  private static func sparseRangeValid(
    binding: GpuSparseBinding,
    allocationBytes: UInt64
  ) -> Bool {
    binding.regionBytes != 0
      && binding.allocationOffset <= allocationBytes
      && binding.regionBytes <= allocationBytes - binding.allocationOffset
  }

  private static func alignedSparseBacking(
    base: UInt64, allocationOffset: UInt64, regionBytes: UInt64
  ) -> Bool {
    guard base <= UInt64.max - allocationOffset else { return false }
    return (base + allocationOffset) % regionBytes == 0
  }

  /// Publish the external memory lifetime of one sparse binding candidate.
  /// The intended composition calls this inside the residency installation
  /// callback after the platform reports the candidate atomically visible
  /// and before that callback returns success. If publication is refused,
  /// the same callback must remove the device-visible installation and
  /// return false; the binding must never be published without this
  /// reference. Conversely, when publication succeeds the caller retains the
  /// lease beside the driver/platform binding state until invalidation.
  ///
  /// The candidate is validated byte for byte against the memory-accountant
  /// admission and the residency generation: process, context, device, slot
  /// epoch, unique allocation, backing object, exact backing composition,
  /// fixed region extent, backing alignment and DMA access. System memory
  /// uses the same `GpuSystemMemoryBinding` value that the admission proved;
  /// device-local memory uses the same registered aperture object extent.
  /// A reference-capacity or composition failure begins no use.
  public static func publishSparseBindingMemory(
    admission: GpuKMetalMemoryAllocationAdmission,
    binding: GpuSparseBinding,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalSparseMemoryPublication {
    guard let description = accountant.resolve(admission.ticket), !description.retiring
    else { return .refused(.memoryLifetime) }
    guard description.allocation == binding.allocation,
      description.bytes == admission.backing.bytes,
      description.process == admission.charge.process,
      binding.process.id == admission.charge.process,
      binding.device == admission.backing.device,
      binding.slotEpoch == admission.charge.epoch,
      sparseRangeValid(binding: binding, allocationBytes: description.bytes)
    else { return .refused(.wrongComposition) }

    switch (admission.backing, binding.backing) {
    case (.system(let proof), .system(let system)):
      guard system == proof.binding,
        description.backing == .system,
        proof.device == binding.device,
        proof.slotEpoch == binding.slotEpoch,
        alignedSparseBacking(
          base: system.offset, allocationOffset: binding.allocationOffset,
          regionBytes: binding.regionBytes),
        alignedSparseBacking(
          base: system.ioAddress, allocationOffset: binding.allocationOffset,
          regionBytes: binding.regionBytes)
      else { return .refused(.wrongComposition) }
      let deviceReads = system.access == .deviceRead || system.access == .both
      let deviceWrites = system.access == .deviceWrite || system.access == .both
      guard (!(binding.access.read || binding.access.execute) || deviceReads),
        (!binding.access.write || deviceWrites)
      else { return .refused(.wrongComposition) }

    case (.deviceLocal(let proof), .deviceLocal(let base, let bytes)):
      guard description.backing == .deviceLocal,
        proof.device == binding.device,
        proof.slotEpoch == binding.slotEpoch,
        base == proof.base, bytes == proof.bytes,
        alignedSparseBacking(
          base: base, allocationOffset: binding.allocationOffset,
          regionBytes: binding.regionBytes)
      else { return .refused(.wrongComposition) }

    default:
      return .refused(.wrongComposition)
    }

    guard let translation = accountant.beginUse(admission.ticket, kind: .gpuTranslation)
    else { return .refused(.referenceCapacity) }
    return .published(
      GpuKMetalSparseBindingLease(
        binding: binding, allocation: admission.ticket,
        process: binding.process.id, context: binding.context,
        device: binding.device, slotEpoch: binding.slotEpoch,
        translation: translation))
  }

  /// End one sparse binding's external memory lifetime. The caller invokes
  /// this only after the exact platform invalidation for `binding` has
  /// succeeded, normally inside or immediately after the successful
  /// residency unbind/drain invalidation callback. The candidate binding and
  /// the use ticket's allocation and GPU-translation kind are validated
  /// before anything is consumed. False consumes nothing, so a failed or
  /// foreign invalidation cannot retire memory another binding or execution
  /// may still reference.
  public static func endSparseBindingLease(
    _ lease: GpuKMetalSparseBindingLease,
    binding: GpuSparseBinding,
    accountant: inout KMetalMemoryAccountant
  ) -> Bool {
    guard binding == lease.binding,
      let translation = accountant.resolveUse(lease.translation),
      translation.allocation == lease.allocation,
      translation.kind == .gpuTranslation
    else { return false }
    return accountant.endUse(lease.translation)
  }
}
