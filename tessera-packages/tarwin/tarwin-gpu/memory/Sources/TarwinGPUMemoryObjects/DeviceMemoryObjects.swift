import TarwinGPU
import TarwinMM
import TarwinObject

/// Non-owning proof that one charged device-local allocation was bound to
/// the exact physical Memory object registered over the trusted aperture.
/// Only `GpuDeviceMemoryObjects.bind` can create this value. It is proof of
/// the composition at its epoch, not ownership: CPU aliases, GPU
/// translations, queue use and device execution references still drain
/// through their owners before the allocation is unbound or the object
/// destroyed.
public struct GpuDeviceMemoryObjectProof: Equatable {
  public let allocation: UInt64
  public let memory: UInt64
  public let memoryObject: MemoryObjectHandle
  public let base: UInt64
  public let bytes: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let cpuVisible: Bool

  fileprivate init(
    allocation: UInt64, memory: UInt64, memoryObject: MemoryObjectHandle,
    base: UInt64, bytes: UInt64, device: UInt64, slotEpoch: UInt64,
    cpuVisible: Bool
  ) {
    self.allocation = allocation
    self.memory = memory
    self.memoryObject = memoryObject
    self.base = base
    self.bytes = bytes
    self.device = device
    self.slotEpoch = slotEpoch
    self.cpuVisible = cpuVisible
  }
}

/// Construction and exact validation of the physical Memory objects that
/// describe device-local GPU memory to the kernel (Tarwin §22.1 rule 1).
///
/// The object is a Memory object of kind `.physical` with use `.mmioRange`:
/// the memory manager owns the same lifetime, pinning and translation rules
/// as for every other physical aperture, while `DeviceMemoryTable` owns the
/// GPU-specific nonoverlap and resizable-BAR admission. Neither side trusts
/// a driver-supplied size or object identity after creation.
public enum GpuDeviceMemoryObjects {
  /// Register one aperture span and create its physical Memory object as one
  /// operation. The returned handle is not yet publishable by itself: the
  /// kernel composition still mints its Memory kernel object and publishes
  /// the koid binding in the same serialized operation. If that later step
  /// fails, the composition destroys this handle and unregisters the exact
  /// span before making the aperture available to another allocation.
  public static func createRegistered(
    objects: borrowing MemoryObjectSpace,
    table: inout DeviceMemoryTable,
    base: UInt64, bytes: UInt64, cpuVisible: Bool
  ) -> MemoryObjectHandle? {
    let pageBytes = UInt64(objects.pageSize)
    guard bytes != 0, bytes % pageBytes == 0,
      table.register(base: base, bytes: bytes, cpuVisible: cpuVisible)
    else { return nil }
    let pages = bytes / pageBytes
    guard pages <= UInt64(Int.max), let object = objects.create(
      kind: .physical, pages: Int(pages), physicalBase: base, physicalUse: .mmioRange)
    else {
      _ = table.unregister(base: base, bytes: bytes)
      return nil
    }
    return object
  }

  /// Whether `memoryObject` is the exact physical object of `base...base +
  /// bytes`, with `header` its published Memory kernel object in
  /// `composition`. This is deliberately independent of allocation state so
  /// object admission and terminal object destruction use the same test.
  // Invariant: `header` is a live object header the caller holds for this
  // call; only immutable identity fields are read.
  public static func exactPhysicalObject(
    _ memoryObject: MemoryObjectHandle,
    memory header: UnsafePointer<ObjectHeader>,
    composition: borrowing MemoryComposition,
    base: UInt64, bytes: UInt64
  ) -> Bool {
    guard bytes != 0, unsafe header.pointee.kind == TarwinKind.memory,
      unsafe header.pointee.koid != 0,
      composition.object(forKoid: unsafe header.pointee.koid) == memoryObject,
      let info = composition.objects.info(memoryObject),
      info.kind == .physical, info.physicalBase == base,
      composition.objects.physicalUse(memoryObject) == .mmioRange,
      composition.objects.isDeviceMemory(memoryObject)
    else { return false }
    let pageBytes = UInt64(composition.objects.pageSize)
    guard base % pageBytes == 0, bytes % pageBytes == 0 else { return false }
    let (objectBytes, overflow) = UInt64(info.pages).multipliedReportingOverflow(by: pageBytes)
    return !overflow && objectBytes == bytes
  }

  /// Bind a charged allocation to its exact registered physical object.
  /// The object facts are reread from the memory composition and the range
  /// facts from the aperture table; `DeviceMemoryTable.bindAllocation` then
  /// performs the allocation uniqueness and context-device checks in the
  /// GPU package. False changes no allocation binding.
  // Invariant: `header` is a live Memory object header the caller holds for
  // this call.
  public static func bind(
    allocation: inout GpuAllocation,
    memoryObject: MemoryObjectHandle,
    memory header: UnsafePointer<ObjectHeader>,
    composition: borrowing MemoryComposition,
    table: inout DeviceMemoryTable,
    base: UInt64, slotEpoch: UInt64
  ) -> GpuDeviceMemoryObjectProof? {
    guard allocation.backing == .deviceLocal, allocation.chargedProcess != nil,
      slotEpoch != 0,
      unsafe exactPhysicalObject(
        memoryObject, memory: header, composition: composition,
        base: base, bytes: allocation.bytes),
      let registered = table.lookup(base: base, bytes: allocation.bytes),
      unsafe table.bindAllocation(&allocation, base: base, memoryObject: header)
    else { return nil }
    return GpuDeviceMemoryObjectProof(
      allocation: allocation.id, memory: unsafe header.pointee.koid,
      memoryObject: memoryObject, base: base, bytes: allocation.bytes,
      device: table.device, slotEpoch: slotEpoch, cpuVisible: registered.cpuVisible)
  }

  /// Revalidate a proof before using it for another CPU or GPU exposure.
  /// This catches object destruction, rebinding of the memory koid, aperture
  /// removal and epoch/device mismatch. Final admission still belongs to
  /// `GpuAddressSpace.mapDeviceLocal` or `DeviceMemoryTable.mapCpu`, whose
  /// internal records prove the live allocation binding itself.
  // Invariant: `header` is a live Memory object header the caller holds for
  // this call.
  public static func validate(
    _ proof: GpuDeviceMemoryObjectProof,
    allocation: borrowing GpuAllocation,
    memory header: UnsafePointer<ObjectHeader>,
    composition: borrowing MemoryComposition,
    table: borrowing DeviceMemoryTable,
    device: UInt64, slotEpoch: UInt64
  ) -> Bool {
    guard proof.device == device, proof.slotEpoch == slotEpoch,
      proof.device == table.device, allocation.id == proof.allocation,
      allocation.backing == .deviceLocal, allocation.chargedProcess != nil,
      allocation.bytes == proof.bytes,
      unsafe header.pointee.kind == TarwinKind.memory,
      unsafe header.pointee.koid == proof.memory,
      unsafe exactPhysicalObject(
        proof.memoryObject, memory: header, composition: composition,
        base: proof.base, bytes: proof.bytes),
      let registered = table.lookup(base: proof.base, bytes: proof.bytes),
      registered.cpuVisible == proof.cpuVisible
    else { return false }
    return true
  }

  /// Publish one never-executable CPU alias of a CPU-visible registered
  /// object after revalidating its exact physical-memory composition. The
  /// platform callback owns reservation, device-memory cache attributes,
  /// NX enforcement and cleanup of partial installation. Each successful
  /// alias remains a drain reference until `DeviceMemoryTable.unmapCpu`.
  // Invariant: `header` is a live Memory object header the caller holds for
  // this call.
  public static func mapCpu(
    _ proof: GpuDeviceMemoryObjectProof,
    allocation: borrowing GpuAllocation,
    memory header: UnsafePointer<ObjectHeader>,
    composition: borrowing MemoryComposition,
    table: inout DeviceMemoryTable,
    process: ProcessKey, context: UInt64,
    device: UInt64, slotEpoch: UInt64,
    access: GpuDeviceCpuAccess,
    installNeverExecutableDeviceMemory: (GpuDeviceCpuMapping) -> Bool
  ) -> GpuDeviceCpuMapping? {
    guard proof.cpuVisible,
      unsafe validate(
        proof, allocation: allocation, memory: header, composition: composition,
        table: table, device: device, slotEpoch: slotEpoch)
    else { return nil }
    return table.mapCpu(
      allocation: allocation, memoryBase: proof.base, memoryBytes: proof.bytes,
      process: process, context: context, slotEpoch: slotEpoch,
      access: access, installNeverExecutableDeviceMemory: installNeverExecutableDeviceMemory)
  }

  /// Terminal unbinding of the allocation/object pair. The proof and object
  /// composition are revalidated first; `DeviceMemoryTable` additionally
  /// requires every CPU alias and the caller's device execution references
  /// to have drained. False leaves the binding in force, so neither the
  /// allocation charge nor the physical pages may be retired.
  // Invariant: `header` is a live Memory object header the caller holds for
  // this call.
  public static func unbind(
    _ proof: GpuDeviceMemoryObjectProof,
    allocation: inout GpuAllocation,
    memory header: UnsafePointer<ObjectHeader>,
    composition: borrowing MemoryComposition,
    table: inout DeviceMemoryTable,
    deviceReferencesDrained: (UInt64) -> Bool
  ) -> Bool {
    guard unsafe validate(
      proof, allocation: allocation, memory: header, composition: composition,
      table: table, device: table.device, slotEpoch: proof.slotEpoch)
    else { return false }
    return table.unbindAllocation(
      &allocation, deviceReferencesDrained: deviceReferencesDrained)
  }
}

extension GpuAddressSpace {
  /// Publish a device-local translation after revalidating the exact
  /// physical Memory object composition and translating KMetal's buffer
  /// access mask into GPU translation rights. `mapDeviceLocal` remains the
  /// final authority for the registered allocation binding and the
  /// nonoverlapping GPU range.
  // Invariant: `header` is a live Memory object header the caller holds for
  // this call.
  public mutating func mapDeviceLocalMemory(
    allocation: borrowing GpuAllocation,
    proof: GpuDeviceMemoryObjectProof,
    memory header: UnsafePointer<ObjectHeader>,
    composition: borrowing MemoryComposition,
    table: borrowing DeviceMemoryTable,
    allocationOffset: UInt64, bytes: UInt64,
    gpuAddress: UInt64, objectAccess: UInt64
  ) -> GpuTranslation? {
    guard let access = KMetalBufferAccessProof(objectAccess: objectAccess),
      unsafe GpuDeviceMemoryObjects.validate(
        proof, allocation: allocation, memory: header, composition: composition,
        table: table, device: device, slotEpoch: slotEpoch)
    else { return nil }
    return mapDeviceLocal(
      allocation: allocation, memoryBase: proof.base, memoryBytes: proof.bytes,
      table: table, allocationOffset: allocationOffset, bytes: bytes,
      gpuAddress: gpuAddress, access: access.translationAccess)
  }
}
