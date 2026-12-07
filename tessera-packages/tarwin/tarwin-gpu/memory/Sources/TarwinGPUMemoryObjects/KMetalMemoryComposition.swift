import TarwinGPU
import TarwinKMetal
import TarwinMM
import TarwinObject

/// Trusted memory-residence evidence for one verified firmware image. The
/// memory proof itself is produced by the driver composition's memory owner;
/// `backing` states where those frozen bytes are resident for pressure
/// accounting, and `device` is the trusted registry device identity of the
/// adapter slot epoch in the proof. Neither fact is restated from client or
/// firmware memory.
public struct GpuKMetalFirmwareImageBacking: Equatable {
  public let memory: KMetalFirmwareMemoryProof
  public let backing: GpuBacking
  public let device: UInt64

  public init?(memory: KMetalFirmwareMemoryProof, backing: GpuBacking, device: UInt64) {
    guard device != 0, memory.allocation != 0, memory.translation != 0,
      memory.bytes != 0, memory.access == KMetalBufferAccess.deviceRead,
      memory.slotEpoch != 0, memory.frozen,
      memory.offset <= UInt64.max - memory.bytes,
      memory.address <= UInt64.max - memory.bytes
    else { return nil }
    self.memory = memory
    self.backing = backing
    self.device = device
  }

  public var allocation: UInt64 { memory.allocation }
  public var bytes: UInt64 { memory.bytes }
  public var slotEpoch: UInt64 { memory.slotEpoch }

  /// The accountant backing class of the same residence fact.
  public var memoryBacking: KMetalMemoryBacking {
    switch backing {
    case .system: return .system
    case .deviceLocal: return .deviceLocal
    case .firmwareResident: return .firmwareResident
    }
  }
}

/// The exact backing composition one charged allocation proved for one
/// device epoch. Keeping the proof beside the memory-accountant admission is
/// what prevents a driver from charging one Memory object and publishing a
/// buffer or firmware image over another object's bytes.
public enum GpuKMetalMemoryBackingComposition: Equatable {
  case system(GpuSystemMemoryCompositionProof)
  case deviceLocal(GpuDeviceMemoryObjectProof)
  case firmwareImage(GpuKMetalFirmwareImageBacking)

  /// Unique allocation identity the backing proof names.
  public var allocation: UInt64 {
    switch self {
    case .system(let proof): return proof.binding.allocation
    case .deviceLocal(let proof): return proof.allocation
    case .firmwareImage(let proof): return proof.allocation
    }
  }

  /// Exact charged byte count of the backing proof.
  public var bytes: UInt64 {
    switch self {
    case .system(let proof): return proof.binding.bytes
    case .deviceLocal(let proof): return proof.bytes
    case .firmwareImage(let proof): return proof.bytes
    }
  }

  /// Trusted device identity of the composition.
  public var device: UInt64 {
    switch self {
    case .system(let proof): return proof.device
    case .deviceLocal(let proof): return proof.device
    case .firmwareImage(let proof): return proof.device
    }
  }

  /// Trusted device-slot epoch of the composition.
  public var slotEpoch: UInt64 {
    switch self {
    case .system(let proof): return proof.slotEpoch
    case .deviceLocal(let proof): return proof.slotEpoch
    case .firmwareImage(let proof): return proof.slotEpoch
    }
  }

  /// The accountant's backing class of the same bytes.
  public var memoryBacking: KMetalMemoryBacking {
    switch self {
    case .system: return .system
    case .deviceLocal: return .deviceLocal
    case .firmwareImage(let proof): return proof.memoryBacking
    }
  }
}

/// Why one memory composition could not enter the KMetal driver memory
/// ledger. These are exact composition failures, not client wire errors.
public enum GpuKMetalMemoryAdmissionRefusal: Equatable {
  /// The allocation is not live charged memory, or its backing class,
  /// identity or byte count differs from the proof.
  case allocationMismatch
  /// The proof is not of the accountant's device epoch or cannot form a
  /// nonzero charge proof.
  case compositionMismatch
  /// The accountant refused the unique allocation, for example because the
  /// allocation identity is already admitted, a backing capacity is full or
  /// fixed storage is exhausted.
  case accountantRefused
}

/// The result of admitting one exact charged allocation into a
/// `KMetalMemoryAccountant`.
public enum GpuKMetalMemoryAdmissionResult: Equatable {
  case admitted(GpuKMetalMemoryAllocationAdmission)
  case refused(GpuKMetalMemoryAdmissionRefusal)

  public var admission: GpuKMetalMemoryAllocationAdmission? {
    guard case .admitted(let admission) = self else { return nil }
    return admission
  }
}

/// One allocation admitted into the driver memory ledger together with the
/// exact kernel backing composition that justified its charge. Object
/// publication resolves against this pair rather than against a numeric
/// allocation identity alone.
public struct GpuKMetalMemoryAllocationAdmission: Equatable {
  public let ticket: KMetalMemoryAllocationTicket
  public let charge: KMetalMemoryChargeProof
  public let backing: GpuKMetalMemoryBackingComposition

  internal init(
    ticket: KMetalMemoryAllocationTicket, charge: KMetalMemoryChargeProof,
    backing: GpuKMetalMemoryBackingComposition
  ) {
    self.ticket = ticket
    self.charge = charge
    self.backing = backing
  }
}

/// Why memory-backed buffer publication was refused.
public enum GpuKMetalBufferPublicationRefusal: Equatable {
  /// The allocation ticket is stale or retiring, or the accountant record
  /// does not match the exact backing composition.
  case memoryLifetime
  /// The allocation admission belongs to another process, adapter, device
  /// epoch or backing proof.
  case wrongComposition
  /// The KMetal object rights do not validate as the same translation access
  /// the memory composition proved.
  case accessMismatch
  /// Fixed memory-accountant reference storage was full.
  case referenceCapacity
  /// The buffer table, address allocator or family translation refused the
  /// object. Every memory-accountant reference taken by this operation was
  /// rolled back exactly.
  case objectRefused
}

/// The result of publishing one memory-backed KMetal buffer.
public enum GpuKMetalBufferPublication: Equatable {
  case published(GpuKMetalBufferLease)
  case refused(GpuKMetalBufferPublicationRefusal)

  public var lease: GpuKMetalBufferLease? {
    guard case .published(let lease) = self else { return nil }
    return lease
  }
}

/// Exact object and memory lifetime of one published memory-backed buffer.
/// The buffer table owns client-object lifetime; the accountant tickets own
/// the fact that this object aliases the unique allocation and depends on
/// its device translation or DMA composition. Ending the lease is explicit
/// after object and translation drain, never implicit in buffer close.
public struct GpuKMetalBufferLease: Equatable {
  public let buffer: KMetalBuffer
  public let translation: KMetalBufferTranslation
  public let allocation: KMetalMemoryAllocationTicket
  public let alias: KMetalMemoryAliasTicket
  public let dmaTranslation: KMetalMemoryUseTicket?
  public let gpuTranslation: KMetalMemoryUseTicket

  internal init(
    buffer: KMetalBuffer, translation: KMetalBufferTranslation,
    allocation: KMetalMemoryAllocationTicket, alias: KMetalMemoryAliasTicket,
    dmaTranslation: KMetalMemoryUseTicket?, gpuTranslation: KMetalMemoryUseTicket
  ) {
    self.buffer = buffer
    self.translation = translation
    self.allocation = allocation
    self.alias = alias
    self.dmaTranslation = dmaTranslation
    self.gpuTranslation = gpuTranslation
  }
}

/// Why CPU publication of a device-local object was refused. Mapping and
/// memory-reference admission are one serialized operation: a refusal after
/// either side's validation leaves neither a CPU alias nor a pressure-ledger
/// reference behind.
public enum GpuKMetalCpuMappingRefusal: Equatable {
  /// The allocation ticket is stale or retiring.
  case memoryLifetime
  /// The admission, charged process, adapter, context, device epoch or exact
  /// device-local backing proof are not one composition.
  case wrongComposition
  /// The memory accountant had no fixed reference slot or its protection
  /// rules refused the requested CPU exposure.
  case referenceCapacity
  /// The registered device-memory table or platform mapping installation
  /// refused the alias after all composition checks passed.
  case mappingRefused
}

/// The result of publishing one CPU alias of device-local memory.
public enum GpuKMetalCpuMappingPublication: Equatable {
  case published(GpuKMetalDeviceCpuMappingLease)
  case refused(GpuKMetalCpuMappingRefusal)

  public var lease: GpuKMetalDeviceCpuMappingLease? {
    guard case .published(let lease) = self else { return nil }
    return lease
  }
}

/// Exact paired lifetime of one CPU alias. The memory table's alias ticket
/// makes the platform unmap exact, while the accountant use ticket blocks
/// process-charge retirement until that synchronized unmap has completed.
/// Neither ticket is sufficient alone: one names the view in the aperture
/// table and the other names its external-memory lifetime class.
public struct GpuKMetalDeviceCpuMappingLease: Equatable {
  public let mapping: GpuDeviceCpuMapping
  public let allocation: KMetalMemoryAllocationTicket
  public let use: KMetalMemoryUseTicket

  internal init(
    mapping: GpuDeviceCpuMapping, allocation: KMetalMemoryAllocationTicket,
    use: KMetalMemoryUseTicket
  ) {
    self.mapping = mapping
    self.allocation = allocation
    self.use = use
  }
}

/// What terminal unbinding and charge retirement of one device-local
/// allocation came to. The ordering is semantic: physical-object unbinding
/// precedes the kernel charge-release question, and neither is attempted
/// while accountant aliases or external uses remain.
public enum GpuKMetalDeviceLocalUnbindResult: Equatable {
  /// The aperture binding was removed and the unique allocation left the
  /// pressure ledger after the kernel charge release succeeded.
  case released
  /// The aperture binding was removed, but positive kernel charge-release
  /// evidence is still outstanding. The allocation remains counted and is
  /// closed to new references.
  case chargeDraining
  /// Object aliases, CPU mappings, translations or execution references are
  /// still live; neither unbinding nor retirement mutation began.
  case referencesOutstanding
  /// The admission and proof are not the same live device-local allocation
  /// in this accountant.
  case wrongComposition
  /// The memory table refused unbinding, for example because its own exact
  /// object composition or device-drain evidence failed. Nothing was retired.
  case unbindRefused
}

/// What completing the process-charge retirement of an already unbound
/// device-local allocation came to. This is a distinct result because the
/// aperture operation has already happened: there is no unbind left to retry,
/// only exact drain and kernel charge-release evidence.
public enum GpuKMetalDeviceLocalChargeCompletion: Equatable {
  /// The kernel charge release succeeded and the allocation left the
  /// pressure ledger.
  case released
  /// The allocation remains counted and closed to new references because
  /// positive kernel charge-release evidence is still outstanding.
  case chargeDraining
  /// An object alias or external memory use appeared or remained before
  /// completion; nothing was released.
  case referencesOutstanding
  /// The allocation still carries a device-memory aperture binding, so
  /// charge completion would invert the required teardown order.
  case stillBound
  /// The admission, proof, allocation and accountant record are not one
  /// exact live composition.
  case wrongComposition
}

/// Composition between Tarwin's exact GPU memory proofs and KMetal's driver
/// memory and buffer tables (Tarwin.md section 22.7 rules 1, 2 and 6).
///
/// The kernel-side validators in this package prove which Memory object,
/// DMA mapping, IOMMU domain, aperture registration, allocation charge,
/// device and slot epoch form one composition. `KMetalMemoryAccountant`
/// proves unique byte charging and drain. `KMetalBufferTable` proves local
/// object lifetime and address ownership. This boundary joins those proofs
/// in one serialized driver operation so none of them is restated from
/// client or driver-supplied memory.
public enum GpuKMetalMemoryComposition {
  /// Construct the accountant charge proof of one exact backing composition.
  /// The allocation must be live-charged, the backing kind must match, and
  /// the allocation identity and byte count must be exactly those validated
  /// against the memory object or aperture. `adapter` is the device
  /// registry's trusted adapter/device/epoch triple: this is the point where
  /// the kernel device identity in the memory proof is bound to the driver
  /// adapter identity used by contexts and pressure accounting. `charge` is
  /// the caller's nonzero kernel footprint-reservation evidence for that
  /// same allocation; this function binds evidence but does not itself
  /// charge or release memory.
  public static func chargeProof(
    allocation: borrowing GpuAllocation,
    backing: GpuKMetalMemoryBackingComposition,
    adapter: GpuAdapterFacts, charge: UInt64, protected: Bool = false
  ) -> KMetalMemoryChargeProof? {
    guard let process = allocation.chargedProcess, !adapter.replacing,
      backing.allocation == allocation.id, backing.bytes == allocation.bytes,
      backing.device == adapter.device, backing.slotEpoch == adapter.slotEpoch
    else { return nil }
    switch backing {
    case .system:
      guard allocation.backing == .system else { return nil }
    case .deviceLocal:
      guard allocation.backing == .deviceLocal else { return nil }
    case .firmwareImage(let proof):
      guard allocation.backing == proof.backing else { return nil }
    }
    return KMetalMemoryChargeProof(
      allocation: allocation.id, process: process.id, adapter: adapter.adapter,
      epoch: adapter.slotEpoch, charge: charge, bytes: allocation.bytes,
      backing: backing.memoryBacking, protected: protected)
  }

  /// Admit one exact charged allocation into the driver memory ledger. The
  /// trusted adapter facts must be the accountant's adapter and epoch, the
  /// backing proof's device and slot epoch, and not a slot already being
  /// replaced. Admission is the single operation
  /// that binds those otherwise distinct kernel-device and driver-adapter
  /// identities; later context validation can therefore compare the adapter
  /// and epoch without restating device identity from client or driver data.
  /// Failure publishes nothing.
  public static func admit(
    allocation: borrowing GpuAllocation,
    backing: GpuKMetalMemoryBackingComposition,
    adapter: GpuAdapterFacts,
    accountant: inout KMetalMemoryAccountant,
    charge: UInt64, protected: Bool = false
  ) -> GpuKMetalMemoryAdmissionResult {
    guard backing.allocation == allocation.id, backing.bytes == allocation.bytes,
      allocation.chargedProcess != nil
    else { return .refused(.allocationMismatch) }
    switch backing {
    case .system:
      guard allocation.backing == .system else { return .refused(.allocationMismatch) }
    case .deviceLocal:
      guard allocation.backing == .deviceLocal else { return .refused(.allocationMismatch) }
    case .firmwareImage(let proof):
      guard allocation.backing == proof.backing else { return .refused(.allocationMismatch) }
    }
    guard !adapter.replacing,
      adapter.adapter == accountant.adapter,
      adapter.slotEpoch == accountant.epoch,
      backing.device == adapter.device, backing.slotEpoch == adapter.slotEpoch,
      let proof = chargeProof(
        allocation: allocation, backing: backing, adapter: adapter,
        charge: charge, protected: protected)
    else { return .refused(.compositionMismatch) }
    guard let ticket = accountant.admit(proof) else { return .refused(.accountantRefused) }
    return .admitted(
      GpuKMetalMemoryAllocationAdmission(ticket: ticket, charge: proof, backing: backing))
  }

  private static func admissionMatches(
    _ admission: GpuKMetalMemoryAllocationAdmission,
    backing: GpuKMetalMemoryBackingComposition,
    context: borrowing KMetalContext,
    description: KMetalMemoryAllocationDescription
  ) -> Bool {
    admission.backing == backing
      && admission.charge.adapter == context.adapter
      && admission.charge.epoch == context.epoch
      && admission.charge.process == context.process
      && backing.slotEpoch == context.epoch
      && backing.device != 0
      && description.allocation == backing.allocation
      && description.bytes == backing.bytes
      && description.backing == backing.memoryBacking
      && description.process == context.process
  }

  private static func finishLeaseRollback(
    _ alias: KMetalMemoryAliasTicket?,
    _ dma: KMetalMemoryUseTicket?,
    _ gpu: KMetalMemoryUseTicket?,
    accountant: inout KMetalMemoryAccountant
  ) {
    if let gpu { _ = accountant.endUse(gpu) }
    if let dma { _ = accountant.endUse(dma) }
    if let alias { _ = accountant.endAlias(alias) }
  }

  private static func publishBuffer(
    admission: GpuKMetalMemoryAllocationAdmission,
    backing: GpuKMetalMemoryBackingComposition,
    context: borrowing KMetalContext,
    space: inout KMetalAddressAllocator,
    buffers: inout KMetalBufferTable,
    accountant: inout KMetalMemoryAccountant,
    binding: UInt64, objectAccess: UInt64,
    requiresDmaReference: Bool,
    installTranslation: (KMetalBufferTranslation) -> Bool
  ) -> GpuKMetalBufferPublication {
    guard let description = accountant.resolve(admission.ticket), !description.retiring
    else { return .refused(.memoryLifetime) }
    guard admissionMatches(
      admission, backing: backing, context: context, description: description)
    else { return .refused(.wrongComposition) }
    guard let access = KMetalBufferAccessProof(objectAccess: objectAccess)
    else { return .refused(.accessMismatch) }
    if case .system(let proof) = backing {
      guard proof.translationAccess == access.translationAccess
      else { return .refused(.accessMismatch) }
    }
    guard let alias = accountant.beginAlias(admission.ticket)
    else { return .refused(.referenceCapacity) }
    var dma: KMetalMemoryUseTicket?
    if requiresDmaReference {
      guard let ticket = accountant.beginUse(admission.ticket, kind: .dmaTranslation)
      else {
        finishLeaseRollback(alias, nil, nil, accountant: &accountant)
        return .refused(.referenceCapacity)
      }
      dma = ticket
    }
    guard let gpu = accountant.beginUse(admission.ticket, kind: .gpuTranslation)
    else {
      finishLeaseRollback(alias, dma, nil, accountant: &accountant)
      return .refused(.referenceCapacity)
    }
    guard let buffer = buffers.create(
      context: context, space: &space, binding: binding, bytes: backing.bytes,
      access: objectAccess, installTranslation: installTranslation)
    else {
      finishLeaseRollback(alias, dma, gpu, accountant: &accountant)
      return .refused(.objectRefused)
    }
    guard let description = buffers.resolve(buffer, context: context)
    else {
      // `create` is specified not to publish after its family install closure
      // succeeds, so failure to resolve immediately afterward is driver-table
      // corruption rather than a client-visible answer. Roll back the memory
      // references this operation took and report object refusal.
      finishLeaseRollback(alias, dma, gpu, accountant: &accountant)
      return .refused(.objectRefused)
    }
    let translation = KMetalBufferTranslation(
      binding: description.binding, address: description.address,
      bytes: description.bytes, access: description.access)
    return .published(
      GpuKMetalBufferLease(
        buffer: buffer, translation: translation, allocation: admission.ticket,
        alias: alias, dmaTranslation: dma, gpuTranslation: gpu))
  }

  /// Publish a system-memory buffer whose exact Memory/DmaBuffer/IOMMU
  /// composition was already validated. The publication takes one object
  /// alias, one DMA-translation reference and one GPU-translation reference
  /// before the buffer can resolve. If the buffer table or family install
  /// refuses, all three are rolled back before the refusal is returned.
  public static func publishSystemBuffer(
    admission: GpuKMetalMemoryAllocationAdmission,
    proof: GpuSystemMemoryCompositionProof,
    context: borrowing KMetalContext,
    space: inout KMetalAddressAllocator,
    buffers: inout KMetalBufferTable,
    accountant: inout KMetalMemoryAccountant,
    binding: UInt64, objectAccess: UInt64,
    installTranslation: (KMetalBufferTranslation) -> Bool
  ) -> GpuKMetalBufferPublication {
    publishBuffer(
      admission: admission, backing: .system(proof), context: context,
      space: &space, buffers: &buffers, accountant: &accountant,
      binding: binding, objectAccess: objectAccess, requiresDmaReference: true,
      installTranslation: installTranslation)
  }

  /// Publish a device-local buffer whose exact physical Memory object was
  /// registered over the trusted aperture. Device-local memory has no DMA
  /// mapping reference; its object alias and GPU translation are still exact
  /// memory lifetime references. `requiresCpuVisible` is true only for uses
  /// such as device-local user-queue rings whose contract requires a CPU
  /// alias through the resizable-BAR window.
  public static func publishDeviceLocalBuffer(
    admission: GpuKMetalMemoryAllocationAdmission,
    proof: GpuDeviceMemoryObjectProof,
    context: borrowing KMetalContext,
    space: inout KMetalAddressAllocator,
    buffers: inout KMetalBufferTable,
    accountant: inout KMetalMemoryAccountant,
    binding: UInt64, objectAccess: UInt64,
    requiresCpuVisible: Bool = false,
    installTranslation: (KMetalBufferTranslation) -> Bool
  ) -> GpuKMetalBufferPublication {
    guard !requiresCpuVisible || proof.cpuVisible else { return .refused(.wrongComposition) }
    return publishBuffer(
      admission: admission, backing: .deviceLocal(proof), context: context,
      space: &space, buffers: &buffers, accountant: &accountant,
      binding: binding, objectAccess: objectAccess, requiresDmaReference: false,
      installTranslation: installTranslation)
  }

  /// Publish one never-executable CPU alias of a CPU-visible device-local
  /// allocation and account that alias as a charge-retirement reference in
  /// the same serialized operation. `process` must be the live process key
  /// whose identity the context already authenticates; the raw numeric
  /// identity is never trusted by itself. `protectedPath` is positive
  /// platform evidence that a readable mapping of protected memory remains
  /// inside the protected content path. Write-only CPU mappings pass
  /// `cpuReadable: false` to the accountant because they cannot disclose the
  /// payload to the CPU.
  ///
  /// The operation validates the admitted allocation against the exact
  /// aperture proof before taking the accountant reference. If the memory
  /// table or platform mapping installation then refuses, the reference is
  /// ended before the refusal returns. Success pairs the table-generated
  /// CPU-alias ticket with the accountant generation ticket in one lease;
  /// charge retirement cannot complete until ``endDeviceCpuMappingLease``
  /// consumes both after synchronized unmap.
  // Invariant: `header` is a live Memory object header the caller holds for
  // this call.
  public static func publishDeviceLocalCpuMapping(
    admission: GpuKMetalMemoryAllocationAdmission,
    proof: GpuDeviceMemoryObjectProof,
    allocation: borrowing GpuAllocation,
    memory header: UnsafePointer<ObjectHeader>,
    composition: borrowing MemoryComposition,
    table: inout DeviceMemoryTable,
    accountant: inout KMetalMemoryAccountant,
    process: ProcessKey,
    context: borrowing KMetalContext,
    access: GpuDeviceCpuAccess,
    protectedPath: Bool = false,
    installNeverExecutableDeviceMemory: (GpuDeviceCpuMapping) -> Bool
  ) -> GpuKMetalCpuMappingPublication {
    guard let description = accountant.resolve(admission.ticket), !description.retiring
    else { return .refused(.memoryLifetime) }
    let backing = GpuKMetalMemoryBackingComposition.deviceLocal(proof)
    guard process.id == context.process,
      admissionMatches(
        admission, backing: backing, context: context, description: description)
    else { return .refused(.wrongComposition) }
    guard let use = accountant.beginUse(
      admission.ticket, kind: .cpuMapping,
      protectedPath: protectedPath, cpuReadable: access.read)
    else { return .refused(.referenceCapacity) }
    guard let mapping = unsafe GpuDeviceMemoryObjects.mapCpu(
      proof, allocation: allocation, memory: header,
      composition: composition, table: &table,
      process: process, context: context.id,
      device: proof.device, slotEpoch: proof.slotEpoch,
      access: access,
      installNeverExecutableDeviceMemory: installNeverExecutableDeviceMemory)
    else {
      _ = accountant.endUse(use)
      return .refused(.mappingRefused)
    }
    return .published(
      GpuKMetalDeviceCpuMappingLease(
        mapping: mapping, allocation: admission.ticket, use: use))
  }

  /// End one CPU-alias lease after the platform has invalidated and
  /// synchronized the mapping. The accountant generation is validated before
  /// the aperture table mutates anything, and the table consumes its exact
  /// alias before the memory reference ends. A stale lease therefore unmaps
  /// nothing, while a valid but unfinished platform unmap keeps both sides
  /// live and keeps the allocation charged.
  public static func endDeviceCpuMappingLease(
    _ lease: GpuKMetalDeviceCpuMappingLease,
    table: inout DeviceMemoryTable,
    accountant: inout KMetalMemoryAccountant,
    unmapAndSynchronize: (GpuDeviceCpuMapping) -> Bool
  ) -> Bool {
    guard accountant.contains(lease.use) else { return false }
    guard table.unmapCpu(lease.mapping, unmapAndSynchronize: unmapAndSynchronize)
    else { return false }
    return accountant.endUse(lease.use)
  }

  /// Terminally unbind one device-local allocation and retire its pressure
  /// charge in drain order. Every object alias and external use represented
  /// in the accountant must already be gone; this includes buffer
  /// translations, CPU aliases published through this composition, scanout,
  /// execution, firmware and compositor references. Only then is the exact
  /// physical Memory object unbound from the aperture. The kernel charge
  /// release is asked after that unbind, never before it, because a live
  /// aperture binding is itself a device-visible use of the physical bytes.
  ///
  /// A false `chargeReleased` answer is not destructive: the aperture binding
  /// stays removed, the allocation becomes retiring and remains honestly
  /// counted, and a later retirement retry can consume the positive evidence.
  /// A false `deviceReferencesDrained` or table validation answer happens
  /// before either mutation, so the binding and charge remain paired.
  // Invariant: `header` is a live Memory object header the caller holds for
  // this call.
  public static func unbindDeviceLocalAllocation(
    admission: GpuKMetalMemoryAllocationAdmission,
    proof: GpuDeviceMemoryObjectProof,
    allocation: inout GpuAllocation,
    memory header: UnsafePointer<ObjectHeader>,
    composition: borrowing MemoryComposition,
    table: inout DeviceMemoryTable,
    accountant: inout KMetalMemoryAccountant,
    deviceReferencesDrained: (UInt64) -> Bool,
    chargeReleased: () -> Bool
  ) -> GpuKMetalDeviceLocalUnbindResult {
    guard let description = accountant.resolve(admission.ticket),
      admission.backing == .deviceLocal(proof),
      description.allocation == proof.allocation,
      description.bytes == proof.bytes,
      description.backing == .deviceLocal
    else { return .wrongComposition }
    guard description.aliasCount == 0, description.useCount == 0
    else { return .referencesOutstanding }
    guard unsafe GpuDeviceMemoryObjects.unbind(
      proof, allocation: &allocation, memory: header,
      composition: composition, table: &table,
      deviceReferencesDrained: deviceReferencesDrained)
    else { return .unbindRefused }
    switch accountant.retire(admission.ticket, chargeReleased: chargeReleased) {
    case .released: return .released
    case .draining, .refused: return .chargeDraining
    }
  }

  /// Complete charge retirement after ``unbindDeviceLocalAllocation`` removed
  /// the aperture binding but positive kernel charge-release evidence was not
  /// yet available. The allocation owner's authoritative unbound state is the
  /// ordering proof: the proof carried by `admission` can exist only after
  /// `DeviceMemoryTable.bindAllocation` bound this exact allocation, and only
  /// its exact `unbindAllocation` can return those binding fields to nil. The
  /// aperture registration itself is deliberately not requeried here. It may
  /// have been unregistered or reused after the successful unbind while the
  /// process charge remained outstanding, and either state is irrelevant to
  /// the one remaining obligation — the kernel footprint charge of this allocation.
  ///
  /// `chargeReleased` is polled only after the admission, proof, process
  /// composition, accountant generation, backing class, byte count,
  /// zero-reference state and authoritative unbound state all validate. A
  /// positive answer may itself be evidence that the kernel footprint release
  /// already retired the allocation owner, so this operation must not require
  /// the allocation's optional live charged-process projection to remain
  /// present; the owner's terminal charged-process identity, admission and
  /// accountant must still agree exactly. A false answer keeps the allocation
  /// retiring, counted and closed to new references; a later positive answer
  /// releases exactly those bytes once. The operation resolves the accountant
  /// ticket through the same indexed generation path as every
  /// other retirement operation, so its cost does not scan allocations or
  /// retired history.
  public static func completeDeviceLocalChargeRetirement(
    admission: GpuKMetalMemoryAllocationAdmission,
    proof: GpuDeviceMemoryObjectProof,
    allocation: borrowing GpuAllocation,
    accountant: inout KMetalMemoryAccountant,
    chargeReleased: () -> Bool
  ) -> GpuKMetalDeviceLocalChargeCompletion {
    guard let description = accountant.resolve(admission.ticket),
      let process = allocation.chargedProcessIdentity,
      admission.backing == .deviceLocal(proof),
      admission.charge.allocation == proof.allocation,
      admission.charge.process == process.id,
      admission.charge.epoch == proof.slotEpoch,
      admission.charge.bytes == proof.bytes,
      admission.charge.backing == .deviceLocal,
      allocation.id == proof.allocation,
      allocation.bytes == proof.bytes,
      allocation.backing == .deviceLocal,
      description.allocation == proof.allocation,
      description.process == process.id,
      description.bytes == proof.bytes,
      description.backing == .deviceLocal
    else { return .wrongComposition }
    guard !allocation.hasDeviceMemoryBinding else { return .stillBound }
    guard description.aliasCount == 0, description.useCount == 0
    else { return .referencesOutstanding }
    switch accountant.retire(admission.ticket, chargeReleased: chargeReleased) {
    case .released: return .released
    case .draining: return .chargeDraining
    case .refused: return .wrongComposition
    }
  }

  /// End the memory lifetime lease of one drained buffer object. The caller
  /// must already have closed the client object and proved that family
  /// execution, device translation and DMA lifetime no longer depend on the
  /// lease. All tickets are validated before any is ended, so a stale or
  /// foreign ticket finishes nothing and cannot half-consume the lease.
  public static func endBufferLease(
    _ lease: GpuKMetalBufferLease,
    accountant: inout KMetalMemoryAccountant
  ) -> Bool {
    guard accountant.contains(lease.alias), accountant.contains(lease.gpuTranslation)
    else { return false }
    if let dma = lease.dmaTranslation {
      guard accountant.contains(dma) else { return false }
    }
    guard accountant.endUse(lease.gpuTranslation) else { return false }
    if let dma = lease.dmaTranslation {
      guard accountant.endUse(dma) else { return false }
    }
    return accountant.endAlias(lease.alias)
  }
}
