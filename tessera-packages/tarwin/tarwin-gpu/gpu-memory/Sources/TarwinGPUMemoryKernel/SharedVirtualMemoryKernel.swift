import TarwinGPUMemory
import TarwinMemoryKernel
import TarwinMM
import TarwinMMVirt

/// Field-for-field conversion between the layer-one GPU shared-virtual
/// publication vocabulary and the memory kernel's directed-publication
/// vocabulary. The two layers deliberately keep separate types so
/// `gpu-memory` remains below `memory-kernel`; this bridge is the first
/// layer where both names are visible. Conversion is fail closed: a CPU
/// consumer is malformed for a device publication and unknown permission
/// encodings can never be manufactured because both permissions are
/// enumerated exhaustively.
public enum GpuSharedVirtualMemoryPublicationConversion {
  @_semantics("tarwin.context.any")
  public static func consumer(_ consumer: VirtConsumer) -> GpuSharedVirtualConsumer? {
    guard consumer.valid else { return nil }
    let kind: GpuSharedVirtualConsumerKind
    switch consumer.kind {
    case .cpu: return nil
    case .devicePageRequest: kind = .devicePageRequest
    case .deviceTranslatedAccess: kind = .deviceTranslatedAccess
    }
    return GpuSharedVirtualConsumer(
      kind: kind, addressSpace: consumer.addressSpace,
      device: consumer.device, pasid: consumer.pasid)
  }

  @_semantics("tarwin.context.any")
  public static func consumer(_ consumer: GpuSharedVirtualConsumer) -> VirtConsumer? {
    guard consumer.valid else { return nil }
    switch consumer.kind {
    case .devicePageRequest:
      return .devicePageRequest(
        device: consumer.device, pasid: consumer.pasid,
        addressSpace: consumer.addressSpace)
    case .deviceTranslatedAccess:
      return .deviceTranslatedAccess(
        device: consumer.device, pasid: consumer.pasid,
        addressSpace: consumer.addressSpace)
    }
  }

  @_semantics("tarwin.context.any")
  public static func permission(
    _ permission: VirtPublicationPermission
  ) -> GpuSharedVirtualPublicationPermission {
    switch permission {
    case .readOnly: return .readOnly
    case .writable: return .writable
    case .executable: return .executable
    }
  }

  @_semantics("tarwin.context.any")
  public static func permission(
    _ permission: GpuSharedVirtualPublicationPermission
  ) -> VirtPublicationPermission {
    switch permission {
    case .readOnly: return .readOnly
    case .writable: return .writable
    case .executable: return .executable
    }
  }

  @_semantics("tarwin.context.any")
  public static func publication(
    _ publication: DirectedDevicePublication
  ) -> GpuSharedVirtualDevicePublication? {
    guard let consumer = consumer(publication.consumer) else { return nil }
    return GpuSharedVirtualDevicePublication(
      consumer: consumer, pageBase: publication.pageBase, object: publication.object,
      objectPage: publication.objectPage, permission: permission(publication.permission),
      cachePolicy: publication.cachePolicy, largePage: publication.largePage)
  }

  @_semantics("tarwin.context.any")
  public static func proof(
    _ proof: GpuSharedVirtualDevicePublicationProof
  ) -> DirectedDevicePublicationProof? {
    guard let consumer = consumer(proof.consumer) else { return nil }
    return DirectedDevicePublicationProof(
      consumer: consumer, pageBase: proof.pageBase,
      permission: permission(proof.permission))
  }
}

/// The allocation-free device-owner operation used by one kernel composition.
///
/// Implementations are static so a machine can name the operation as a thin,
/// noncapturing function in freestanding Embedded Swift. A normal production
/// implementation dispatches through the kernel's pinned
/// `GpuSharedVirtualPublication` table for the publication's device group. It
/// still performs the joint operation required by layer one: prepare the PRI
/// response or ATS translation, run the memory owner's shared-table closure
/// exactly once, complete the device operation only after that edit succeeds,
/// and return proof naming the same facts.
public protocol GpuSharedVirtualPublicationOperation {
  @_semantics("tarwin.context.any")
  static func publish(
    _ publication: GpuSharedVirtualDevicePublication,
    publishSharedTable: () -> Bool
  ) -> GpuSharedVirtualDevicePublicationProof?
}

/// Static conversion bridge named by a concrete kernel machine. Because the
/// operation is a type-level composition fact rather than a captured closure,
/// passing this method to the memory kernel does not allocate a closure
/// context in an embedded image. Conversion failure and malformed device proof
/// both refuse before they can publish mismatched evidence.
public enum GpuSharedVirtualMemoryPublicationBridge<
  Operation: GpuSharedVirtualPublicationOperation
> {
  @_semantics("tarwin.context.any")
  public static func publish(
    _ publication: DirectedDevicePublication,
    publishSharedTable: () -> Bool
  ) -> DirectedDevicePublicationProof? {
    guard
      let gpuPublication = GpuSharedVirtualMemoryPublicationConversion.publication(publication),
      let gpuProof = Operation.publish(gpuPublication, publishSharedTable: publishSharedTable),
      let proof = GpuSharedVirtualMemoryPublicationConversion.proof(gpuProof)
    else { return nil }
    return proof
  }
}

/// Production machine boundary joining GPU shared-virtual device faults to
/// the kernel's directed memory owner.
///
/// `gpu-memory` intentionally models PRI/ATS service without depending on
/// `memory-kernel`; this protocol is the composition layer a kernel machine
/// adopts when it owns both sides. Its pinned memory space, translations,
/// fault director and pressure owner are exactly the objects already named
/// by `MemoryCallMachine`/`MemoryPressureHost`. The implementation preserves
/// the directed fault's serialization and publication transaction: namespace
/// conversion happens around the same call, never as a detached retry or a
/// second backing restoration path.
///
/// The device publication operation is a static composition fact, not a
/// per-request closure capture. This adapter converts publication and proof
/// values field-for-field but does not manufacture device state, alter the
/// readahead context, or reinterpret malformed CPU-consumer proof as device
/// evidence.
public protocol GpuSharedVirtualMemoryKernelMachine: MemoryPressureHost {
  /// The composition's allocation-free PRI/ATS publication operation. In a
  /// kernel image this is normally a type whose static implementation
  /// dispatches through the machine's pinned `GpuSharedVirtualPublication`
  /// table; it is never a closure boxed around mutable driver state.
  associatedtype GpuSharedVirtualPublisher: GpuSharedVirtualPublicationOperation

  /// The kernel's pinned memory space. It must be the same object whose
  /// object space, user address spaces and backing providers the fault
  /// director coordinates; another memory space would publish translations
  /// the director did not approve.
  var gpuSharedVirtualMemorySpace: UnsafePointer<KernelMemorySpace<MemoryLock>> { get }
}

/// The complete production boundary a kernel machine adopts for shared-virtual
/// GPU memory over `memory-kernel`: the layer-one PRI/ATS verdict, namespace,
/// epoch, process-table and invalidation hooks of gpu-memory, plus this
/// target's directed memory-owner implementation. A concrete machine supplies
/// only the pinned spaces/tables, machine facts and static publication
/// operation required by the composed protocols; it does not reimplement fault
/// publication or reclamation retry.
public typealias GpuSharedVirtualMemoryKernelServiceMachine =
  GpuSharedVirtualFaultServiceMachine & GpuSharedVirtualMemoryKernelMachine

extension GpuSharedVirtualMemoryKernelMachine {
  /// Service one non-sleeping PRI/ATS request through the kernel memory
  /// owner's directed publication path. Nil means this kernel has no fault
  /// director; the GPU layer then fails the device request rather than using
  /// a legacy undirected translation owner.
  @_semantics("tarwin.context.sleepable")
  public func serviceSharedVirtualDeviceFault(
    _ request: DevicePageRequest,
    fileReadAhead: FileReadAheadContext?,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> GpuSharedVirtualFaultAttempt? {
    guard let director = virtFaultDirector else { return nil }
    guard
      let attempt = unsafe gpuSharedVirtualMemorySpace.pointee.directedDeviceFault(  // Invariant: the machine pins its memory space for the kernel lifetime; directed service uses it inside that object's own serialization.
        request, translations: translations, director: unsafe director.pointee,  // Invariant: the machine contract pins the fault director for the memory-call lifetime.
        publishDevice: GpuSharedVirtualMemoryPublicationBridge<GpuSharedVirtualPublisher>.publish,
        fileReadAhead: fileReadAhead, invalidateDevice: invalidateDevice)
    else { return nil }
    return GpuSharedVirtualFaultAttempt(
      resolution: attempt.resolution, waitForMemory: attempt.waitForMemory)
  }

  /// Service one device request that may wait for reclamation. The memory
  /// kernel owns the wait loop and its exact-once publication discipline;
  /// this layer only supplies the pressure owner and converts the joint
  /// publication vocabulary on each fresh attempt.
  @_semantics("tarwin.context.sleepable")
  public func serviceSharedVirtualDeviceFaultWaitingForMemory(
    _ request: DevicePageRequest,
    fileReadAhead: FileReadAheadContext?,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> ObjectFaultResolution? {
    guard let director = virtFaultDirector,
      let pressure = memoryPressureForFreeMemoryObservation
    else { return nil }
    return unsafe gpuSharedVirtualMemorySpace.pointee.directedDeviceFaultWaitingForMemory(  // Invariant: the memory and pressure storage is machine-pinned for the kernel lifetime and belongs to the same memory composition.
      request, translations: translations, director: unsafe director.pointee,  // Invariant: the machine contract pins the fault director for the memory-call lifetime.
      publishDevice: GpuSharedVirtualMemoryPublicationBridge<GpuSharedVirtualPublisher>.publish,
      pressure: pressure, host: self,
      fileReadAhead: fileReadAhead, invalidateDevice: invalidateDevice)
  }
}
