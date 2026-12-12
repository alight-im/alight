import TarwinGPU
import TarwinObject

/// The production machine-composition boundary for the device-local memory
/// footprint hooks (Tarwin.md sections 22.1 rule 2 and 13.13, decisions
/// GP-054 and GP-059).
///
/// A composing kernel already owns one pinned ``KernelGpuFootprints`` ledger
/// and the lifecycle edge that publishes a process's complete external terms.
/// Conforming the kernel machine to this protocol makes those exact objects
/// the implementation of `DeviceMemoryCallMachine.chargeDeviceMemory` and
/// `releaseDeviceMemory`, rather than requiring every kernel image to restate
/// their atomic status and termination rules beside the device-memory space.
///
/// The publisher is deliberately still machine-supplied because lifecycle's
/// atomic preflight belongs to the kernel image. ``KernelGpuExternalFootprints``
/// is the fixed owner-term aggregation edge a composition can place between
/// this ledger and that image-owned lifecycle sink. This boundary guarantees
/// that the GPU owner always enters its publisher through the one ledger
/// which knows the complete GPU term, and that process termination reaches
/// both the ledger and the publisher's aggregation state.
public protocol GpuDeviceMemoryServiceMachine: DeviceMemoryCallMachine {
  associatedtype GpuDeviceMemoryPublisher: GpuFootprintPublisher

  /// The kernel composition's pinned GPU footprint ledger. It must outlive
  /// every call-machine value that supplies it.
  var gpuDeviceMemoryFootprints: UnsafePointer<KernelGpuFootprints> { get }

  /// The lifecycle publication edge the ledger uses for this machine. A copy
  /// of a stateless machine edge is sufficient; if the edge carries state,
  /// that state remains owned and serialized by the kernel composition.
  var gpuDeviceMemoryPublisher: GpuDeviceMemoryPublisher { get }
}

extension GpuDeviceMemoryServiceMachine {
  /// Add GPU memory to a client's footprint through the composition's one
  /// ledger. The result is exactly the ledger/publisher outcome: a refused
  /// publication commits neither the GPU term nor the footprint publication,
  /// and a dead or unknown client is `.clientExiting` rather than a driver
  /// or handle-shape error.
  @_semantics("tarwin.context.any")
  public func chargeDeviceMemory(
    client: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> DeviceMemoryCharge {
    unsafe gpuDeviceMemoryFootprints.pointee.charge(
      client: client, bytes: bytes, publisher: gpuDeviceMemoryPublisher)
  }

  /// Release exactly what a successful charge added. Termination already
  /// removed the process's job membership and ledger record, so a late
  /// device-memory teardown release is deliberately harmless there; it must
  /// never debit another process or a recycled lifecycle member.
  @_semantics("tarwin.context.any")
  public func releaseDeviceMemory(client: UnsafePointer<ObjectHeader>, bytes: UInt64) {
    unsafe gpuDeviceMemoryFootprints.pointee.release(
      client: client, bytes: bytes, publisher: gpuDeviceMemoryPublisher)
  }

  /// Drop the client's GPU footprint record when its process terminates.
  /// A composing `CallMachine.terminated` calls this before or beside the
  /// cross-space ``KernelGpuLifecycle`` withdrawal; this helper does not
  /// itself withdraw mappings, because their drain can require retries after
  /// termination.
  @_semantics("tarwin.context.any")
  public func gpuDeviceMemoryProcessTerminated(_ client: UnsafePointer<ObjectHeader>) {
    unsafe gpuDeviceMemoryFootprints.pointee.terminated(client)
    unsafe gpuDeviceMemoryPublisher.gpuFootprintPublicationTerminated(client)
  }
}

/// The doorbell-translation evidence of a native user address space on the
/// instruction sets Tarwin supports (Tarwin.md section 22.3, decisions GP-044
/// and GP-045).
///
/// None of the supported native stage-one formats has a kernel-controlled
/// store-only user leaf, while all have uncached device attributes and
/// never-execute control. A kernel machine whose processes use those native
/// translations can inherit this witness instead of copying the three booleans;
/// a future or non-native translation format must not conform to this protocol
/// unless its format has exactly the same enforcement facts.
public protocol GpuNativeDoorbellServiceMachine: DoorbellCallMachine {}

extension GpuNativeDoorbellServiceMachine {
  /// Native stage-one translation facts. Trapped paravirtual doorbells are
  /// therefore grantable through device-model enforcement, while ordinary
  /// memory-mapped device pages remain refused for native clients.
  @_semantics("tarwin.context.any")
  public var doorbellTranslation: DoorbellTranslationFacts { .nativeStageOne }
}
