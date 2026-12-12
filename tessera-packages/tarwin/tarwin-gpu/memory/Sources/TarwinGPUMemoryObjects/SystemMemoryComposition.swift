import TarwinDevice
import TarwinGPU
import TarwinMM
import TarwinObject

/// Why the exact system-memory composition of Tarwin §22.7 rule 6 was not
/// admitted. The cases are semantic, not wire errors; the caller serializes
/// object, memory-manager, DMA and slot lifetimes before asking.
public enum GpuSystemMemoryCompositionRefusal: Equatable, Sendable {
  /// The Memory header is not a memory object, or the DmaBuffer/IOMMU
  /// headers are not the object kinds they claim to be.
  case objectKind
  /// The memory koid is not bound in the memory composition, or not to the
  /// exact object handle supplied by the composition layer.
  case memoryBinding
  /// The object is physical device or firmware memory rather than RAM that
  /// may be pinned for ordinary DMA.
  case notSystemMemory
  /// Byte count, alignment, offset, identity or device epoch facts do not
  /// form one exact composition.
  case shape
  /// The DMA direction does not cover the translation access; executable
  /// fetches count as device reads.
  case direction
  /// The allocation is not a live charged system-memory allocation.
  case charge
}

/// Non-owning proof that one charged allocation, one exact Memory object,
/// one DmaBuffer, one IOMMU domain, one device and one slot epoch validate
/// as a single composition. The proof carries no client-supplied size: the
/// memory-manager object's own page geometry supplies `memoryBytes`.
///
/// The proof is a snapshot, not a reference. It must be discarded when any
/// object, the DMA mapping, the device slot or the memory composition is
/// retired. Only this module can construct one; a driver can copy it but
/// cannot invent the binding it represents.
public struct GpuSystemMemoryCompositionProof: Equatable {
  public let binding: GpuSystemMemoryBinding
  public let memoryObject: MemoryObjectHandle
  public let memoryBytes: UInt64
  public let translationAccess: GpuTranslationAccess
  public let device: UInt64
  public let slotEpoch: UInt64

  fileprivate init(
    binding: GpuSystemMemoryBinding, memoryObject: MemoryObjectHandle,
    memoryBytes: UInt64, translationAccess: GpuTranslationAccess,
    device: UInt64, slotEpoch: UInt64
  ) {
    self.binding = binding
    self.memoryObject = memoryObject
    self.memoryBytes = memoryBytes
    self.translationAccess = translationAccess
    self.device = device
    self.slotEpoch = slotEpoch
  }
}

public enum GpuSystemMemoryCompositionValidation: Equatable {
  case valid(GpuSystemMemoryCompositionProof)
  case refused(GpuSystemMemoryCompositionRefusal)

  public var proof: GpuSystemMemoryCompositionProof? {
    guard case .valid(let proof) = self else { return nil }
    return proof
  }
}

public enum GpuSystemMemoryComposition {
  /// Validate the exact Memory/DmaBuffer/IOMMU composition before exposing
  /// the range to a GPU. `memoryObject` is the memory manager's handle for
  /// the object whose kernel header is `memory`; supplying both closes the
  /// otherwise easy mistake of checking the size of one object and the koid
  /// of another. `facts` must be the device registry's trusted facts for a
  /// live DMA mapping, never bytes copied from a client or shared ring.
  ///
  /// `slotEpoch` is the current slot epoch read under the same slot lifetime
  /// as `facts`. It is carried in the proof so a later GPU address-space
  /// publication compares it with that space's epoch rather than silently
  /// accepting a mapping authenticated under a reset device.
  // Invariant: the headers are live kernel object headers held by the
  // caller for this call; only their immutable kind and koid fields are read.
  public static func validate(
    allocation: borrowing GpuAllocation,
    memoryObject: MemoryObjectHandle,
    memory: UnsafePointer<ObjectHeader>,
    buffer: UnsafePointer<ObjectHeader>,
    domain: UnsafePointer<ObjectHeader>,
    facts: GpuSystemMemoryMappingFacts,
    expectedDevice: UInt64, slotEpoch: UInt64,
    requiredAccess: GpuTranslationAccess,
    composition: borrowing MemoryComposition
  ) -> GpuSystemMemoryCompositionValidation {
    guard unsafe memory.pointee.kind == TarwinKind.memory,
      unsafe buffer.pointee.kind == TarwinKind.dmaBuffer,
      unsafe domain.pointee.kind == TarwinKind.iommuDomain
    else { return .refused(.objectKind) }
    guard allocation.backing == .system, allocation.chargedProcess != nil
    else { return .refused(.charge) }
    let memoryKoid = unsafe memory.pointee.koid
    guard memoryKoid != 0, composition.object(forKoid: memoryKoid) == memoryObject
    else { return .refused(.memoryBinding) }
    // A shared window carries no physical-memory metadata of its own. Judge
    // the backing object it writes through to, exactly as the device-memory
    // query does, so a view cannot launder firmware or MMIO memory into an
    // ordinary DMA composition.
    guard let backing = composition.objects.cachePolicyDomain(memoryObject)?.object,
      composition.objects.physicalUse(backing) == nil,
      !composition.objects.isDeviceMemory(memoryObject),
      let objectInfo = composition.objects.info(memoryObject)
    else { return .refused(.notSystemMemory) }

    let pageBytes = UInt64(composition.objects.pageSize)
    let (memoryBytes, byteOverflow) = UInt64(objectInfo.pages)
      .multipliedReportingOverflow(by: pageBytes)
    guard !byteOverflow, memoryBytes != 0, expectedDevice != 0, slotEpoch != 0,
      facts.device == expectedDevice,
      facts.offset % pageBytes == 0, facts.bytes % pageBytes == 0,
      facts.offset < memoryBytes, facts.bytes <= memoryBytes - facts.offset
    else { return .refused(.shape) }
    guard KMetalBufferAccessProof.dmaCovers(facts.access, translation: requiredAccess)
    else { return .refused(.direction) }
    guard let binding = unsafe allocation.validateSystemBinding(
      memory: memory, memoryBytes: memoryBytes,
      buffer: buffer, domain: domain, facts: facts)
    else { return .refused(.shape) }
    return .valid(
      GpuSystemMemoryCompositionProof(
        binding: binding, memoryObject: memoryObject, memoryBytes: memoryBytes,
        translationAccess: requiredAccess, device: expectedDevice, slotEpoch: slotEpoch))
  }
}

extension GpuAddressSpace {
  /// Publish a system-memory translation with the memory-manager facts read
  /// from the exact object, not repeated by the driver. `objectAccess` is
  /// the KMetal buffer access mask for this translation; it is converted to
  /// GPU translation rights and checked against the DMA direction before
  /// `mapSystem` admits the nonoverlapping GPU range.
  // Invariant: the headers are live kernel object headers held by the
  // caller for this call.
  public mutating func mapSystemMemory(
    allocation: borrowing GpuAllocation,
    memoryObject: MemoryObjectHandle,
    memory: UnsafePointer<ObjectHeader>,
    buffer: UnsafePointer<ObjectHeader>,
    domain: UnsafePointer<ObjectHeader>,
    facts: GpuSystemMemoryMappingFacts,
    composition: borrowing MemoryComposition,
    allocationOffset: UInt64, bytes: UInt64,
    gpuAddress: UInt64, objectAccess: UInt64
  ) -> GpuTranslation? {
    guard let access = KMetalBufferAccessProof(objectAccess: objectAccess) else { return nil }
    guard case .valid(let proof) = unsafe GpuSystemMemoryComposition.validate(
      allocation: allocation, memoryObject: memoryObject, memory: memory,
      buffer: buffer, domain: domain, facts: facts,
      expectedDevice: device, slotEpoch: slotEpoch,
      requiredAccess: access.translationAccess, composition: composition)
    else { return nil }
    return unsafe mapSystem(
      allocation: allocation, memory: memory, memoryBytes: proof.memoryBytes,
      buffer: buffer, domain: domain, facts: facts,
      allocationOffset: allocationOffset, bytes: bytes,
      gpuAddress: gpuAddress, access: proof.translationAccess)
  }
}
